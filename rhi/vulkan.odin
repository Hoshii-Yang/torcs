// Vulkan backend for the RHI (Phase 5.1, windowed in Phase 8.3).
//
// Two modes:
//  - Windowed (init_vulkan with Vulkan_Window_Info): SDL surface +
//    swapchain, depth per swapchain image, two frames in flight
//    (per-frame command buffer/fence/acquire semaphore, per-image
//    render-finished semaphore), resize/OUT_OF_DATE swapchain recreation,
//    capture copies the swapchain image before present.
//  - Offscreen (no window info): renders to a color+depth target sized by
//    set_viewport; capture reads it back. Used by tools/vkprobe.
//
// Scope / compromises vs the GL backend:
//  - create_program receives GLSL source but ignores the text and uses
//    the embedded SPIR-V compiled from rhi/shaders/ by glslang
//    (vulkan_spirv.odin, tools/spirv/gen_spirv.py). create_program_kind
//    picks Client/Sky/Shadow_Depth. Per-draw uniforms are push constants
//    (128B: mvp, model_pos_yaw, material amb/emis+flags/spec); per-frame
//    lighting is a UBO at set 1 binding 0 (one per frame slot,
//    host-visible), shadow map sampler set 1 binding 1, diffuse texture
//    set 0 binding 0. Other set_uniform_* calls are accepted/ignored.
//  - Vertex/index buffers live in host-visible coherent memory (no staging
//    copies): simple and correct, slower than device-local on discrete
//    GPUs. Textures use a staging buffer + layout transitions, uploaded
//    with a one-time submit + queue wait (session-load time only).
//  - Resource ids are indices into backend tables (slot 0 = invalid).
//    Destroyed buffer slots are recycled once their frame fence completes. Destroy calls are deferred until the
//    frame slot that used them has completed (fence waited), so recorded
//    or in-flight commands never reference freed objects.
//
// Failure mode: init_vulkan returns false (no crash) when the loader
// library is missing, vkCreateInstance fails (e.g. no ICD installed), the
// surface cannot be created, or no graphics+present queue exists.
//
// Verification status: run-verified against SwiftShader
// (VK_ICD_FILENAMES=/opt/meta-chromium/vk_swiftshader_icd.json) offscreen
// (tools/vkprobe pixel assertions) and windowed under Xvfb (swapchain
// present, resize, capture; client autopilot screenshots). NOT yet run on
// a real GPU/driver; no validation layer on this machine.
package rhi

import vk "vendor:vulkan"
import "core:dynlib"
import "core:fmt"

@(private)
Vk_Buffer :: struct {
	buf: vk.Buffer,
	mem: vk.DeviceMemory,
}

@(private)
Vk_Texture :: struct {
	img:  vk.Image,
	mem:  vk.DeviceMemory,
	view: vk.ImageView,
	set:  vk.DescriptorSet, // bound once at creation (sampler + view)
	// Generic color render target extras (is_rt).
	is_rt:      bool,
	mip_levels: int,
	w, h:       int,
	depth_img:  vk.Image,
	depth_mem:  vk.DeviceMemory,
	depth_view: vk.ImageView,
	fb_clear:   vk.Framebuffer, // rt_render_pass_clear framebuffer
	fb_load:    vk.Framebuffer, // rt_render_pass_load framebuffer
}

@(private)
Vk_Program :: struct {
	vs: vk.ShaderModule,
	fs: vk.ShaderModule,
	// push-constant block, mirrors vulkan_spirv.odin layout (128B)
	push: struct {
		mvp:            [16]f32,
		model_pos_yaw:  [4]f32,
		mat_amb:        [4]f32,
		mat_emis_flags: [4]f32,
		mat_spec:       [4]f32,
	},
}

@(private)
Vk_Pipeline :: struct {
	pipe:       vk.Pipeline,
	program_id: u32,
	stride:     int,
	depth_test: bool,
	blend:      bool,
	cull_back:  bool,
	depth_write_disable: bool,
	depth_lequal: bool,
	no_color_write: bool,
	shadow_pass: bool,
	rt_pass: bool,
	depth_bias: f32,
	attrs:      [8]Vertex_Attr,
	attr_count: int,
}

@(private)
Vk_Pending_Destroy :: struct {
	kind: enum {Buffer, Texture, Program},
	id:   u32,
	slot: int, // frame slot that last used it; freed after its fence waits
}

// Window integration supplied by the caller (SDL3 in the client): instance
// extensions required by the platform surface, plus surface create/destroy
// callbacks so the RHI stays windowing-library agnostic. The extensions
// slice is only read during init_vulkan; callbacks/user must outlive the
// device (destroy_surface is called from shutdown).
Vulkan_Window_Info :: struct {
	instance_extensions: []cstring,
	create_surface:  proc(user: rawptr, instance: rawptr) -> rawptr, // VkSurfaceKHR, nil on failure
	destroy_surface: proc(user: rawptr, instance: rawptr, surface: rawptr),
	user: rawptr,
	msaa: int, // Phase 13 requested MSAA samples (0/1 = off)
}

@(private)
Vk_Frame :: struct {
	cmd:             vk.CommandBuffer,
	fence:           vk.Fence, // signaled when this slot's submit completes
	image_available: vk.Semaphore,
}

@(private)
Vk_State :: struct {
	lib:      dynlib.Library,
	instance: vk.Instance,
	phys:     vk.PhysicalDevice,
	device:   vk.Device,
	queue:    vk.Queue,
	qfamily:  u32,
	mem_props: vk.PhysicalDeviceMemoryProperties,

	cmd_pool: vk.CommandPool,
	cmd:      vk.CommandBuffer, // current frame slot's command buffer
	frames:   [2]Vk_Frame,
	frame_index: int, // slot being recorded / next to record
	frame_open: bool, // cmd is recording / recorded but not yet submitted

	// windowed mode (surface == 0 means offscreen)
	window:         Vulkan_Window_Info,
	surface:        vk.SurfaceKHR,
	surface_format: vk.SurfaceFormatKHR,
	present_mode:   vk.PresentModeKHR,
	swapchain:      vk.SwapchainKHR,
	swap_images:    [dynamic]vk.Image,
	swap_views:     [dynamic]vk.ImageView,
	swap_framebuffers: [dynamic]vk.Framebuffer,
	swap_depth_imgs:  [dynamic]vk.Image,
	swap_depth_mems:  [dynamic]vk.DeviceMemory,
	swap_depth_views: [dynamic]vk.ImageView,
	swap_msaa_imgs:  [dynamic]vk.Image,
	swap_msaa_mems:  [dynamic]vk.DeviceMemory,
	swap_msaa_views: [dynamic]vk.ImageView,
	msaa: int, // effective MSAA after device clamp (1 = off)
	render_finished:  [dynamic]vk.Semaphore, // per swapchain image
	swap_w, swap_h: int,
	swapchain_dirty: bool, // recreate before next frame
	image_index:    u32, // acquired image for the open frame
	capture_supported: bool, // swapchain usage allows TRANSFER_SRC

	// offscreen target
	width, height:   int, // requested via set_viewport
	target_w, target_h: int, // actual allocated size
	render_pass:  vk.RenderPass,
	color_img:    vk.Image,
	color_mem:    vk.DeviceMemory,
	color_view:   vk.ImageView,
	depth_img:    vk.Image,
	depth_mem:    vk.DeviceMemory,
	depth_view:   vk.ImageView,
	framebuffer:  vk.Framebuffer,
	msaa_img:     vk.Image,
	msaa_mem:     vk.DeviceMemory,
	msaa_view:    vk.ImageView,

	desc_layout:     vk.DescriptorSetLayout, // set 0: diffuse sampler
	frame_layout:    vk.DescriptorSetLayout, // set 1: frame UBO + shadow
	pipeline_layout: vk.PipelineLayout,
	desc_pool:       vk.DescriptorPool,
	sampler:         vk.Sampler,
	aniso_max:       f32,
	aniso_level:     f32,
	retired_samplers: [dynamic]vk.Sampler,
	shadow_sampler:  vk.Sampler, // clamp-to-border, border depth 1
	white_tex:       u32, // 1x1 white, bound when draw tex is nil
	// per-frame-slot lighting UBO + descriptor set (set 1)
	frame_ubo:       [2]vk.Buffer,
	frame_ubo_mem:   [2]vk.DeviceMemory,
	frame_ubo_ptr:   [2]rawptr, // persistently mapped
	frame_set:       [2]vk.DescriptorSet,
	frame_uniforms:  Frame_Uniforms,
	frame_dirty:     bool,
	shadow_bound_id: u32, // texture id currently in frame sets binding 1
	shadow_far_bound_id: u32, // far cascade, binding 2
	env_bound_id: u32, // baked env map, binding 3
	default_shadow:  u32, // 1x1 depth, bound when no shadow map set
	// shadow render pass + cached framebuffer for the current map
	shadow_render_pass: vk.RenderPass,
	shadow_fb:       vk.Framebuffer,
	shadow_fb_tex:   u32,
	// generic color RT render passes (lazy: created on first render target)
	rt_render_pass_clear: vk.RenderPass,
	rt_render_pass_load:  vk.RenderPass,
	// frame contract state
	clear:           [4]f32,
	pass_open:       bool, // a render pass (shadow or main) is recording
	main_fb:         vk.Framebuffer,
	main_w, main_h:  int,

	buffers:   [dynamic]Vk_Buffer,
	free_buffer_slots: [dynamic]u32,
	textures:  [dynamic]Vk_Texture,
	programs:  [dynamic]Vk_Program,
	pipelines: [dynamic]Vk_Pipeline,
	pending_destroy: [dynamic]Vk_Pending_Destroy,
}

@(private)
vk_state :: proc(dev: ^Device) -> ^Vk_State {
	return (^Vk_State)(dev.impl)
}

@(private)
vk_check :: proc(res: vk.Result, what: string) -> bool {
	if res != .SUCCESS {
		fmt.eprintf("[rhi/vulkan] %s failed: %v\n", what, res)
		return false
	}
	return true
}


// -------------------------------------------------------------- shutdown ----

// Full teardown; not in the vtable (GL has none either), provided for tests
// and future client shutdown paths.
vk_shutdown :: proc(dev: ^Device) {
	st := vk_state(dev)
	if st == nil { return }
	vk_flush_frame(dev)
	vk_shutdown_state(st)
	dev.impl = nil
}

@(private)
vk_shutdown_state :: proc(st: ^Vk_State) {
	if st.device != nil {
		vk.DeviceWaitIdle(st.device)
		vk_process_pending_destroys(st)
		for p in st.pipelines[1:] {
			if p.pipe != 0 { vk.DestroyPipeline(st.device, p.pipe, nil) }
		}
		for b in st.buffers[1:] {
			if b.buf != 0 { vk.DestroyBuffer(st.device, b.buf, nil) }
			if b.mem != 0 { vk.FreeMemory(st.device, b.mem, nil) }
		}
		for &t in st.textures[1:] {
			vk_destroy_texture_resources(st, &t)
		}
		for p in st.programs[1:] {
			if p.vs != 0 { vk.DestroyShaderModule(st.device, p.vs, nil) }
			if p.fs != 0 { vk.DestroyShaderModule(st.device, p.fs, nil) }
		}
		if st.framebuffer != 0 { vk.DestroyFramebuffer(st.device, st.framebuffer, nil) }
		if st.msaa_view != 0 { vk.DestroyImageView(st.device, st.msaa_view, nil) }
		if st.msaa_img != 0 { vk.DestroyImage(st.device, st.msaa_img, nil) }
		if st.msaa_mem != 0 { vk.FreeMemory(st.device, st.msaa_mem, nil) }
		if st.color_view != 0 { vk.DestroyImageView(st.device, st.color_view, nil) }
		if st.color_img != 0 { vk.DestroyImage(st.device, st.color_img, nil) }
		if st.color_mem != 0 { vk.FreeMemory(st.device, st.color_mem, nil) }
		if st.depth_view != 0 { vk.DestroyImageView(st.device, st.depth_view, nil) }
		if st.depth_img != 0 { vk.DestroyImage(st.device, st.depth_img, nil) }
		if st.depth_mem != 0 { vk.FreeMemory(st.device, st.depth_mem, nil) }
		if st.shadow_fb != 0 { vk.DestroyFramebuffer(st.device, st.shadow_fb, nil) }
		if st.rt_render_pass_clear != 0 {
			vk.DestroyRenderPass(st.device, st.rt_render_pass_clear, nil)
		}
		if st.rt_render_pass_load != 0 {
			vk.DestroyRenderPass(st.device, st.rt_render_pass_load, nil)
		}
		for slot in 0 ..< 2 {
			if st.frame_ubo_ptr[slot] != nil {
				vk.UnmapMemory(st.device, st.frame_ubo_mem[slot])
			}
			if st.frame_ubo[slot] != 0 { vk.DestroyBuffer(st.device, st.frame_ubo[slot], nil) }
			if st.frame_ubo_mem[slot] != 0 { vk.FreeMemory(st.device, st.frame_ubo_mem[slot], nil) }
		}
		if st.sampler != 0 { vk.DestroySampler(st.device, st.sampler, nil) }
		for s in st.retired_samplers { if s != 0 { vk.DestroySampler(st.device, s, nil) } }
		delete(st.retired_samplers)
		if st.shadow_sampler != 0 { vk.DestroySampler(st.device, st.shadow_sampler, nil) }
		if st.desc_pool != 0 { vk.DestroyDescriptorPool(st.device, st.desc_pool, nil) }
		if st.pipeline_layout != 0 { vk.DestroyPipelineLayout(st.device, st.pipeline_layout, nil) }
		if st.desc_layout != 0 { vk.DestroyDescriptorSetLayout(st.device, st.desc_layout, nil) }
		if st.frame_layout != 0 { vk.DestroyDescriptorSetLayout(st.device, st.frame_layout, nil) }
		vk_destroy_swapchain(st)
		if st.render_pass != 0 { vk.DestroyRenderPass(st.device, st.render_pass, nil) }
		if st.shadow_render_pass != 0 { vk.DestroyRenderPass(st.device, st.shadow_render_pass, nil) }
		for frame in st.frames {
			if frame.fence != 0 { vk.DestroyFence(st.device, frame.fence, nil) }
			if frame.image_available != 0 {
				vk.DestroySemaphore(st.device, frame.image_available, nil)
			}
		}
		if st.cmd_pool != 0 { vk.DestroyCommandPool(st.device, st.cmd_pool, nil) }
		vk.DestroyDevice(st.device, nil)
	}
	if st.surface != 0 && st.window.destroy_surface != nil {
		st.window.destroy_surface(st.window.user, rawptr(st.instance),
			rawptr(uintptr(st.surface)))
		st.surface = 0
	}
	if st.instance != nil { vk.DestroyInstance(st.instance, nil) }
	vk_free_state(st)
}

@(private)
vk_destroy_texture_resources :: proc(st: ^Vk_State, t: ^Vk_Texture) {
	if t.fb_clear != 0 { vk.DestroyFramebuffer(st.device, t.fb_clear, nil) }
	if t.fb_load != 0 { vk.DestroyFramebuffer(st.device, t.fb_load, nil) }
	if t.depth_view != 0 { vk.DestroyImageView(st.device, t.depth_view, nil) }
	if t.depth_img != 0 { vk.DestroyImage(st.device, t.depth_img, nil) }
	if t.depth_mem != 0 { vk.FreeMemory(st.device, t.depth_mem, nil) }
	if t.view != 0 { vk.DestroyImageView(st.device, t.view, nil) }
	if t.img != 0 { vk.DestroyImage(st.device, t.img, nil) }
	if t.mem != 0 { vk.FreeMemory(st.device, t.mem, nil) }
	t^ = {}
}

@(private)
vk_free_state :: proc(st: ^Vk_State) {
	if st.lib != nil { dynlib.unload_library(st.lib) }
	delete(st.buffers)
	delete(st.free_buffer_slots)
	delete(st.textures)
	delete(st.programs)
	delete(st.pipelines)
	delete(st.pending_destroy)
	delete(st.swap_images)
	delete(st.swap_views)
	delete(st.swap_framebuffers)
	delete(st.swap_depth_imgs)
	delete(st.swap_depth_mems)
	delete(st.swap_depth_views)
	delete(st.swap_msaa_imgs)
	delete(st.swap_msaa_mems)
	delete(st.swap_msaa_views)
	delete(st.render_finished)
	free(st)
}
