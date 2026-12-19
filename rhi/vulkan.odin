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
//    Destroyed slots are not reused. Destroy calls are deferred until the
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
import mem_pkg "core:mem"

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
	is_shadow: bool, // depth map: no set0 descriptor, sampled via set1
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
	swap_msaa_imgs:  [dynamic]vk.Image, // Phase 13 MSAA colour per image
	swap_msaa_mems:  [dynamic]vk.DeviceMemory,
	swap_msaa_views: [dynamic]vk.ImageView,
	msaa: int, // effective MSAA samples after device clamp (1 = off)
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
	msaa_img:     vk.Image, // Phase 13 offscreen MSAA colour
	msaa_mem:     vk.DeviceMemory,
	msaa_view:    vk.ImageView,

	desc_layout:     vk.DescriptorSetLayout, // set 0: diffuse sampler
	frame_layout:    vk.DescriptorSetLayout, // set 1: frame UBO + shadow
	pipeline_layout: vk.PipelineLayout,
	desc_pool:       vk.DescriptorPool,
	sampler:         vk.Sampler,
	aniso_max:       f32, // Phase 13 device limit (0 = unsupported)
	aniso_level:     f32, // requested level, applied at sampler creation
	retired_samplers: [dynamic]vk.Sampler, // replaced by set_anisotropy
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
	default_shadow:  u32, // 1x1 depth, bound when no shadow map set
	// shadow render pass + cached framebuffer for the current map
	shadow_render_pass: vk.RenderPass,
	shadow_fb:       vk.Framebuffer,
	shadow_fb_tex:   u32,
	// frame contract state
	clear:           [4]f32,
	pass_open:       bool, // a render pass (shadow or main) is recording
	main_fb:         vk.Framebuffer,
	main_w, main_h:  int,

	buffers:   [dynamic]Vk_Buffer,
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

// ---------------------------------------------------------------- init ----

@(private)
vk_sample_flag :: proc(n: int) -> vk.SampleCountFlag {
	switch n {
	case 2: return ._2
	case 4: return ._4
	case 8: return ._8
	case 16: return ._16
	}
	return ._1
}

init_vulkan :: proc(dev: ^Device, window: ^Vulkan_Window_Info = nil, msaa: int = 0) -> bool {
	dev.backend = .Vulkan
	st := new(Vk_State)
	st.msaa = msaa
	if window != nil && window.msaa > 0 { st.msaa = window.msaa }
	st.width, st.height = 960, 540
	if window != nil { st.window = window^ }
	// slot 0 of every table is the invalid id
	append(&st.buffers, Vk_Buffer{})
	append(&st.textures, Vk_Texture{})
	append(&st.programs, Vk_Program{})
	append(&st.pipelines, Vk_Pipeline{})

	if !vk_load_loader(st) { vk_free_state(st); return false }

	app := vk.ApplicationInfo{
		sType = .APPLICATION_INFO,
		pApplicationName = "torcs-odin",
		applicationVersion = vk.MAKE_VERSION(0, 1, 0),
		pEngineName = "rhi",
		engineVersion = vk.MAKE_VERSION(0, 1, 0),
		apiVersion = vk.API_VERSION_1_0, // nothing newer is required
	}
	ici := vk.InstanceCreateInfo{sType = .INSTANCE_CREATE_INFO, pApplicationInfo = &app}
	if window != nil && len(window.instance_extensions) > 0 {
		ici.enabledExtensionCount = u32(len(window.instance_extensions))
		ici.ppEnabledExtensionNames = raw_data(window.instance_extensions)
	}
	if !vk_check(vk.CreateInstance(&ici, nil, &st.instance), "vkCreateInstance") {
		// No ICD / incompatible driver lands here: graceful false.
		vk_free_state(st)
		return false
	}
	vk.load_proc_addresses_instance(st.instance)

	if window != nil {
		if window.create_surface == nil {
			fmt.eprintf("[rhi/vulkan] window info without create_surface\n")
			vk_shutdown_state(st); return false
		}
		surface := window.create_surface(window.user, rawptr(st.instance))
		if surface == nil {
			fmt.eprintf("[rhi/vulkan] surface creation failed\n")
			vk_shutdown_state(st); return false
		}
		st.surface = vk.SurfaceKHR(uintptr(surface))
	}

	if !vk_pick_physical_device(st) { vk_shutdown_state(st); return false }
	if st.surface != 0 && !vk_choose_surface_format(st) {
		vk_shutdown_state(st); return false
	}

	prio: f32 = 1
	qci := vk.DeviceQueueCreateInfo{
		sType = .DEVICE_QUEUE_CREATE_INFO,
		queueFamilyIndex = st.qfamily,
		queueCount = 1,
		pQueuePriorities = &prio,
	}
	swapchain_ext := [?]cstring{"VK_KHR_swapchain"}
	// Phase 13: enable sampler anisotropy when the device offers it.
	feats: vk.PhysicalDeviceFeatures
	vk.GetPhysicalDeviceFeatures(st.phys, ([^]vk.PhysicalDeviceFeatures)(&feats))
	props: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(st.phys, ([^]vk.PhysicalDeviceProperties)(&props))
	// Phase 13: clamp MSAA to framebuffer sample-count support.
	if st.msaa > 1 {
		counts := props.limits.framebufferColorSampleCounts &
			props.limits.framebufferDepthSampleCounts
		for st.msaa > 1 && !(vk_sample_flag(st.msaa) in counts) { st.msaa /= 2 }
	} else { st.msaa = 1 }
	if feats.samplerAnisotropy {
		st.aniso_max = props.limits.maxSamplerAnisotropy
	} else {
		feats = {}
	}
	dci := vk.DeviceCreateInfo{
		sType = .DEVICE_CREATE_INFO,
		queueCreateInfoCount = 1,
		pQueueCreateInfos = &qci,
		pEnabledFeatures = &feats,
	}
	if st.surface != 0 {
		dci.enabledExtensionCount = 1
		dci.ppEnabledExtensionNames = &swapchain_ext[0]
	}
	if !vk_check(vk.CreateDevice(st.phys, &dci, nil, &st.device), "vkCreateDevice") {
		vk_shutdown_state(st); return false
	}
	vk.load_proc_addresses_device(st.device)
	vk.GetDeviceQueue(st.device, st.qfamily, 0, &st.queue)
	vk.GetPhysicalDeviceMemoryProperties(st.phys, ([^]vk.PhysicalDeviceMemoryProperties)(&st.mem_props))

	if !vk_create_frame_objects(st) { vk_shutdown_state(st); return false }
	if !vk_create_descriptor_objects(st) { vk_shutdown_state(st); return false }

	dev.impl = st
	// 1x1 white texture so draws without a texture still have a valid set.
	white := [4]u8{255, 255, 255, 255}
	wt := vk_create_texture(dev, 1, 1, white[:])
	st.white_tex = wt.id
	// Default 1x1 shadow map so frame sets always have a valid binding 1.
	ds := vk_create_shadow_map(dev, 1)
	st.default_shadow = ds.id
	if ds.id != 0 {
		vk_bind_shadow_view(st, st.textures[ds.id].view)
		st.shadow_bound_id = ds.id
	}

	dev.create_buffer = vk_create_buffer
	dev.destroy_buffer = vk_destroy_buffer
	dev.create_texture_rgba = vk_create_texture
	dev.create_shadow_map = vk_create_shadow_map
	dev.destroy_texture = vk_destroy_texture
	dev.create_program = vk_create_program
	dev.create_program_kind = vk_create_program_kind
	dev.destroy_program = vk_destroy_program
	dev.begin_frame = vk_begin_frame
	dev.begin_shadow_pass = vk_begin_shadow_pass
	dev.begin_main_pass = vk_begin_main_pass
	dev.end_frame = vk_flush_frame
	dev.set_frame_uniforms = vk_set_frame_uniforms
	dev.set_shadow_texture = vk_set_shadow_texture
	dev.set_anisotropy = vk_set_anisotropy
	dev.shutdown = vk_shutdown
	dev.capture = vk_readback
	dev.set_viewport = vk_set_viewport
	dev.draw = vk_draw
	dev.draw_range = vk_draw_range
	dev.set_uniform_mat4 = vk_uniform_mat4
	dev.set_uniform_vec4 = vk_uniform_vec4
	dev.set_uniform_vec3 = vk_uniform_vec3
	dev.set_uniform_f32 = vk_uniform_f32
	dev.set_uniform_i32 = vk_uniform_i32
	return true
}

@(private)
vk_load_loader :: proc(st: ^Vk_State) -> bool {
	when ODIN_OS == .Windows {
		names := []string{"vulkan-1.dll"}
	} else when ODIN_OS == .Darwin {
		names := []string{"libvulkan.1.dylib", "libMoltenVK.dylib"}
	} else {
		names := []string{"libvulkan.so.1", "libvulkan.so"}
	}
	for name in names {
		if lib, ok := dynlib.load_library(name); ok {
			st.lib = lib
			break
		}
	}
	if st.lib == nil {
		fmt.eprintf("[rhi/vulkan] Vulkan loader library not found\n")
		return false
	}
	sym, found := dynlib.symbol_address(st.lib, "vkGetInstanceProcAddr")
	if !found {
		fmt.eprintf("[rhi/vulkan] vkGetInstanceProcAddr not in loader\n")
		return false
	}
	vk.GetInstanceProcAddr = vk.ProcGetInstanceProcAddr(sym)
	vk.CreateInstance = vk.ProcCreateInstance(vk.GetInstanceProcAddr(nil, "vkCreateInstance"))
	if vk.CreateInstance == nil {
		fmt.eprintf("[rhi/vulkan] vkCreateInstance not available\n")
		return false
	}
	return true
}

@(private)
vk_pick_physical_device :: proc(st: ^Vk_State) -> bool {
	count: u32
	if !vk_check(vk.EnumeratePhysicalDevices(st.instance, &count, nil), "vkEnumeratePhysicalDevices") || count == 0 {
		fmt.eprintf("[rhi/vulkan] no physical devices (no ICD?)\n")
		return false
	}
	devices := make([]vk.PhysicalDevice, count)
	defer delete(devices)
	if !vk_check(vk.EnumeratePhysicalDevices(st.instance, &count, raw_data(devices)), "vkEnumeratePhysicalDevices") {
		return false
	}
	for phys in devices {
		if st.surface != 0 && !vk_has_swapchain_extension(phys) { continue }
		qcount: u32
		vk.GetPhysicalDeviceQueueFamilyProperties(phys, &qcount, nil)
		if qcount == 0 { continue }
		props := make([]vk.QueueFamilyProperties, qcount)
		vk.GetPhysicalDeviceQueueFamilyProperties(phys, &qcount, raw_data(props))
		for p, i in props {
			if .GRAPHICS not_in p.queueFlags || p.queueCount == 0 { continue }
			if st.surface != 0 {
				supported: b32
				res := vk.GetPhysicalDeviceSurfaceSupportKHR(phys, u32(i), st.surface, &supported)
				if res != .SUCCESS || !supported { continue }
			}
			st.phys = phys
			st.qfamily = u32(i)
			delete(props)
			return true
		}
		delete(props)
	}
	fmt.eprintf("[rhi/vulkan] no graphics%s queue family\n",
		st.surface != 0 ? "+present" : "")
	return false
}

@(private)
vk_has_swapchain_extension :: proc(phys: vk.PhysicalDevice) -> bool {
	count: u32
	if vk.EnumerateDeviceExtensionProperties(phys, nil, &count, nil) != .SUCCESS {
		return false
	}
	props := make([]vk.ExtensionProperties, count)
	defer delete(props)
	if vk.EnumerateDeviceExtensionProperties(phys, nil, &count, raw_data(props)) != .SUCCESS {
		return false
	}
	for &p in props {
		name := cstring(&p.extensionName[0])
		if string(name) == "VK_KHR_swapchain" { return true }
	}
	return false
}

// Prefer UNORM (not SRGB) so colours match the GL backend's RGBA8 target;
// RGBA before BGRA so capture needs no channel swap when available.
@(private)
vk_choose_surface_format :: proc(st: ^Vk_State) -> bool {
	count: u32
	if !vk_check(vk.GetPhysicalDeviceSurfaceFormatsKHR(st.phys, st.surface, &count, nil),
		"vkGetPhysicalDeviceSurfaceFormatsKHR") || count == 0 {
		return false
	}
	formats := make([]vk.SurfaceFormatKHR, count)
	defer delete(formats)
	if !vk_check(vk.GetPhysicalDeviceSurfaceFormatsKHR(st.phys, st.surface, &count,
		raw_data(formats)), "vkGetPhysicalDeviceSurfaceFormatsKHR") {
		return false
	}
	st.surface_format = formats[0]
	for want in ([?]vk.Format{.R8G8B8A8_UNORM, .B8G8R8A8_UNORM}) {
		found := false
		for f in formats {
			if f.format == want && f.colorSpace == .SRGB_NONLINEAR {
				st.surface_format = f
				found = true
				break
			}
		}
		if found { break }
	}
	// Present mode: MAILBOX when available, else FIFO (always supported).
	st.present_mode = .FIFO
	mcount: u32
	if vk.GetPhysicalDeviceSurfacePresentModesKHR(st.phys, st.surface, &mcount, nil) == .SUCCESS && mcount > 0 {
		modes := make([]vk.PresentModeKHR, mcount)
		defer delete(modes)
		if vk.GetPhysicalDeviceSurfacePresentModesKHR(st.phys, st.surface, &mcount,
			raw_data(modes)) == .SUCCESS {
			for m in modes {
				if m == .MAILBOX { st.present_mode = .MAILBOX }
			}
		}
	}
	fmt.printf("[rhi/vulkan] surface format %v, present mode %v\n",
		st.surface_format.format, st.present_mode)
	return true
}

@(private)
vk_create_frame_objects :: proc(st: ^Vk_State) -> bool {
	pool_info := vk.CommandPoolCreateInfo{
		sType = .COMMAND_POOL_CREATE_INFO,
		flags = {.RESET_COMMAND_BUFFER},
		queueFamilyIndex = st.qfamily,
	}
	if !vk_check(vk.CreateCommandPool(st.device, &pool_info, nil, &st.cmd_pool), "vkCreateCommandPool") {
		return false
	}
	alloc := vk.CommandBufferAllocateInfo{
		sType = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool = st.cmd_pool,
		level = .PRIMARY,
		commandBufferCount = 2,
	}
	cmds: [2]vk.CommandBuffer
	if !vk_check(vk.AllocateCommandBuffers(st.device, &alloc, &cmds[0]), "vkAllocateCommandBuffers") {
		return false
	}
	for i in 0 ..< 2 {
		st.frames[i].cmd = cmds[i]
		// Fences start signaled so the first wait per slot passes.
		fence_info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO, flags = {.SIGNALED}}
		if !vk_check(vk.CreateFence(st.device, &fence_info, nil, &st.frames[i].fence), "vkCreateFence") {
			return false
		}
		sem_info := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
		if !vk_check(vk.CreateSemaphore(st.device, &sem_info, nil, &st.frames[i].image_available),
			"vkCreateSemaphore") {
			return false
		}
	}
	st.cmd = st.frames[0].cmd
	// Render pass: color (cleared, stored; left in PRESENT_SRC for the
	// swapchain or SHADER_READ_ONLY for offscreen readback) + depth.
	color_format := st.surface != 0 ? st.surface_format.format : vk.Format.R8G8B8A8_UNORM
	final_layout := st.surface != 0 ? vk.ImageLayout.PRESENT_SRC_KHR : vk.ImageLayout.SHADER_READ_ONLY_OPTIMAL
	// Phase 13 MSAA: attachment 0 = multisample colour (discarded),
	// 1 = multisample depth, 2 = resolve target (swapchain/offscreen).
	// Without MSAA: 0 = colour, 1 = depth (legacy layout).
	samples := vk_sample_flag(st.msaa)
	attachments := [3]vk.AttachmentDescription{
		{
			format = color_format, samples = {samples},
			loadOp = .CLEAR,
			storeOp = st.msaa > 1 ? .DONT_CARE : .STORE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED,
			finalLayout = st.msaa > 1 ? .COLOR_ATTACHMENT_OPTIMAL : final_layout,
		},
		{
			format = .D32_SFLOAT, samples = {samples},
			loadOp = .CLEAR, storeOp = .DONT_CARE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED, finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
		},
		{
			format = color_format, samples = {._1},
			loadOp = .DONT_CARE, storeOp = .STORE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED, finalLayout = final_layout,
		},
	}
	color_ref := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
	depth_ref := vk.AttachmentReference{attachment = 1, layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL}
	resolve_ref := vk.AttachmentReference{attachment = 2, layout = .COLOR_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{
		pipelineBindPoint = .GRAPHICS,
		colorAttachmentCount = 1,
		pColorAttachments = &color_ref,
		pResolveAttachments = st.msaa > 1 ? &resolve_ref : nil,
		pDepthStencilAttachment = &depth_ref,
	}
	// Acquire-semaphore wait stage is COLOR_ATTACHMENT_OUTPUT; the
	// external dependency makes the layout transition wait for it.
	dependency := vk.SubpassDependency{
		srcSubpass = vk.SUBPASS_EXTERNAL,
		dstSubpass = 0,
		srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
		dstStageMask = {.COLOR_ATTACHMENT_OUTPUT},
		dstAccessMask = {.COLOR_ATTACHMENT_WRITE},
	}
	rp_info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = st.msaa > 1 ? 3 : 2,
		pAttachments = &attachments[0],
		subpassCount = 1,
		pSubpasses = &subpass,
		dependencyCount = 1,
		pDependencies = &dependency,
	}
	return vk_check(vk.CreateRenderPass(st.device, &rp_info, nil, &st.render_pass), "vkCreateRenderPass")
}

@(private)
vk_create_descriptor_objects :: proc(st: ^Vk_State) -> bool {
	// Set 0: diffuse combined image sampler (per texture).
	binding := vk.DescriptorSetLayoutBinding{
		binding = 0,
		descriptorType = .COMBINED_IMAGE_SAMPLER,
		descriptorCount = 1,
		stageFlags = {.FRAGMENT},
	}
	layout_info := vk.DescriptorSetLayoutCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 1,
		pBindings = &binding,
	}
	if !vk_check(vk.CreateDescriptorSetLayout(st.device, &layout_info, nil, &st.desc_layout), "vkCreateDescriptorSetLayout") {
		return false
	}
	// Set 1: frame UBO (binding 0) + shadow map sampler (binding 1).
	frame_bindings := [2]vk.DescriptorSetLayoutBinding{
		{binding = 0, descriptorType = .UNIFORM_BUFFER, descriptorCount = 1,
			stageFlags = {.VERTEX, .FRAGMENT}},
		{binding = 1, descriptorType = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1,
			stageFlags = {.FRAGMENT}},
	}
	frame_layout_info := vk.DescriptorSetLayoutCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 2,
		pBindings = &frame_bindings[0],
	}
	if !vk_check(vk.CreateDescriptorSetLayout(st.device, &frame_layout_info, nil, &st.frame_layout),
		"vkCreateDescriptorSetLayout(frame)") {
		return false
	}
	push_range := vk.PushConstantRange{
		stageFlags = {.VERTEX, .FRAGMENT},
		offset = 0,
		size = 128, // mvp + model_pos_yaw + material, see Vk_Program.push
	}
	set_layouts := [2]vk.DescriptorSetLayout{st.desc_layout, st.frame_layout}
	pl_info := vk.PipelineLayoutCreateInfo{
		sType = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount = 2,
		pSetLayouts = &set_layouts[0],
		pushConstantRangeCount = 1,
		pPushConstantRanges = &push_range,
	}
	if !vk_check(vk.CreatePipelineLayout(st.device, &pl_info, nil, &st.pipeline_layout), "vkCreatePipelineLayout") {
		return false
	}
	pool_sizes := [2]vk.DescriptorPoolSize{
		{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1024},
		{type = .UNIFORM_BUFFER, descriptorCount = 4},
	}
	pool_info := vk.DescriptorPoolCreateInfo{
		sType = .DESCRIPTOR_POOL_CREATE_INFO,
		flags = {.FREE_DESCRIPTOR_SET},
		maxSets = 1026,
		poolSizeCount = 2,
		pPoolSizes = &pool_sizes[0],
	}
	if !vk_check(vk.CreateDescriptorPool(st.device, &pool_info, nil, &st.desc_pool), "vkCreateDescriptorPool") {
		return false
	}
	sampler_info := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO,
		magFilter = .LINEAR, minFilter = .LINEAR,
		mipmapMode = .LINEAR,
		addressModeU = .REPEAT, addressModeV = .REPEAT, addressModeW = .REPEAT,
		maxLod = vk.LOD_CLAMP_NONE,
		anisotropyEnable = st.aniso_level > 1 && st.aniso_max > 1,
		maxAnisotropy = min(max(st.aniso_level, 1), max(st.aniso_max, 1)),
	}
	if !vk_check(vk.CreateSampler(st.device, &sampler_info, nil, &st.sampler), "vkCreateSampler") {
		return false
	}
	shadow_sampler_info := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO,
		magFilter = .LINEAR, minFilter = .LINEAR,
		mipmapMode = .NEAREST,
		addressModeU = .CLAMP_TO_BORDER, addressModeV = .CLAMP_TO_BORDER,
		addressModeW = .CLAMP_TO_BORDER,
		borderColor = .FLOAT_OPAQUE_WHITE, // depth 1 = lit outside the map
		maxLod = 0,
	}
	if !vk_check(vk.CreateSampler(st.device, &shadow_sampler_info, nil, &st.shadow_sampler),
		"vkCreateSampler(shadow)") {
		return false
	}
	// Shadow render pass: depth only, left in SHADER_READ_ONLY for the
	// main pass to sample in the same command buffer.
	attachment := vk.AttachmentDescription{
		format = .D32_SFLOAT, samples = {._1},
		loadOp = .CLEAR, storeOp = .STORE,
		stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
		initialLayout = .UNDEFINED, finalLayout = .SHADER_READ_ONLY_OPTIMAL,
	}
	depth_ref := vk.AttachmentReference{attachment = 0, layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{
		pipelineBindPoint = .GRAPHICS,
		pDepthStencilAttachment = &depth_ref,
	}
	deps := [2]vk.SubpassDependency{
		{ // previous frame's sampling -> this pass's depth writes
			srcSubpass = vk.SUBPASS_EXTERNAL, dstSubpass = 0,
			srcStageMask = {.FRAGMENT_SHADER},
			dstStageMask = {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS},
			srcAccessMask = {.SHADER_READ},
			dstAccessMask = {.DEPTH_STENCIL_ATTACHMENT_WRITE},
		},
		{ // depth writes -> main pass sampling
			srcSubpass = 0, dstSubpass = vk.SUBPASS_EXTERNAL,
			srcStageMask = {.LATE_FRAGMENT_TESTS},
			dstStageMask = {.FRAGMENT_SHADER},
			srcAccessMask = {.DEPTH_STENCIL_ATTACHMENT_WRITE},
			dstAccessMask = {.SHADER_READ},
		},
	}
	rp_info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 1,
		pAttachments = &attachment,
		subpassCount = 1,
		pSubpasses = &subpass,
		dependencyCount = 2,
		pDependencies = &deps[0],
	}
	if !vk_check(vk.CreateRenderPass(st.device, &rp_info, nil, &st.shadow_render_pass),
		"vkCreateRenderPass(shadow)") {
		return false
	}
	// Per-slot frame UBOs (persistently mapped, host coherent) + sets.
	// Binding 1 starts on the default 1x1 shadow map, created by the
	// caller right after init (vk_finish_init) because texture creation
	// needs the descriptor pool.
	for slot in 0 ..< 2 {
		zeros := make([]byte, size_of(Frame_Uniforms))
		buf, mem, ok := vk_make_host_buffer(st, {.UNIFORM_BUFFER}, zeros)
		delete(zeros)
		if !ok { return false }
		st.frame_ubo[slot] = buf
		st.frame_ubo_mem[slot] = mem
		ptr: rawptr
		if !vk_check(vk.MapMemory(st.device, mem, 0,
			vk.DeviceSize(size_of(Frame_Uniforms)), {}, &ptr), "vkMapMemory(frame ubo)") {
			return false
		}
		st.frame_ubo_ptr[slot] = ptr
		alloc := vk.DescriptorSetAllocateInfo{
			sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
			descriptorPool = st.desc_pool,
			descriptorSetCount = 1,
			pSetLayouts = &st.frame_layout,
		}
		if !vk_check(vk.AllocateDescriptorSets(st.device, &alloc, &st.frame_set[slot]),
			"vkAllocateDescriptorSets(frame)") {
			return false
		}
		buf_info := vk.DescriptorBufferInfo{
			buffer = buf, offset = 0, range = vk.DeviceSize(size_of(Frame_Uniforms)),
		}
		write := vk.WriteDescriptorSet{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = st.frame_set[slot],
			dstBinding = 0,
			descriptorCount = 1,
			descriptorType = .UNIFORM_BUFFER,
			pBufferInfo = &buf_info,
		}
		vk.UpdateDescriptorSets(st.device, 1, &write, 0, nil)
	}
	return true
}

// Bind a shadow texture view into both frame sets (binding 1). Only
// called when the bound id changes; the caller guarantees the previous
// frames using the old view have completed or the view outlives them
// (session resources are destroyed after a device-idle backend switch,
// and within a session the map never changes).
@(private)
vk_bind_shadow_view :: proc(st: ^Vk_State, view: vk.ImageView) {
	for slot in 0 ..< 2 {
		img_info := vk.DescriptorImageInfo{
			sampler = st.shadow_sampler,
			imageView = view,
			imageLayout = .SHADER_READ_ONLY_OPTIMAL,
		}
		write := vk.WriteDescriptorSet{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = st.frame_set[slot],
			dstBinding = 1,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &img_info,
		}
		vk.UpdateDescriptorSets(st.device, 1, &write, 0, nil)
	}
}

// ------------------------------------------------------------- memory ----

@(private)
vk_find_memory_type :: proc(st: ^Vk_State, type_bits: u32, want: vk.MemoryPropertyFlags) -> (u32, bool) {
	for i in 0 ..< st.mem_props.memoryTypeCount {
		if type_bits & (1 << i) != 0 &&
		   st.mem_props.memoryTypes[i].propertyFlags & want == want {
			return i, true
		}
	}
	return 0, false
}

@(private)
vk_alloc_memory :: proc(st: ^Vk_State, req: vk.MemoryRequirements, want: vk.MemoryPropertyFlags) -> (vk.DeviceMemory, bool) {
	idx, ok := vk_find_memory_type(st, req.memoryTypeBits, want)
	if !ok {
		fmt.eprintf("[rhi/vulkan] no memory type for bits %x want %v\n", req.memoryTypeBits, want)
		return 0, false
	}
	info := vk.MemoryAllocateInfo{
		sType = .MEMORY_ALLOCATE_INFO,
		allocationSize = req.size,
		memoryTypeIndex = idx,
	}
	mem: vk.DeviceMemory
	if !vk_check(vk.AllocateMemory(st.device, &info, nil, &mem), "vkAllocateMemory") {
		return 0, false
	}
	return mem, true
}

// Host-visible buffer with data copied in (vertex/index/staging).
@(private)
vk_make_host_buffer :: proc(st: ^Vk_State, usage: vk.BufferUsageFlags, data: []byte) -> (vk.Buffer, vk.DeviceMemory, bool) {
	size := max(len(data), 4) // Vulkan buffers must be non-empty
	info := vk.BufferCreateInfo{
		sType = .BUFFER_CREATE_INFO,
		size = vk.DeviceSize(size),
		usage = usage,
		sharingMode = .EXCLUSIVE,
	}
	buf: vk.Buffer
	if !vk_check(vk.CreateBuffer(st.device, &info, nil, &buf), "vkCreateBuffer") {
		return 0, 0, false
	}
	req: vk.MemoryRequirements
	vk.GetBufferMemoryRequirements(st.device, buf, ([^]vk.MemoryRequirements)(&req))
	mem, ok := vk_alloc_memory(st, req, {.HOST_VISIBLE, .HOST_COHERENT})
	if !ok { vk.DestroyBuffer(st.device, buf, nil); return 0, 0, false }
	if !vk_check(vk.BindBufferMemory(st.device, buf, mem, 0), "vkBindBufferMemory") {
		vk.DestroyBuffer(st.device, buf, nil); vk.FreeMemory(st.device, mem, nil)
		return 0, 0, false
	}
	if len(data) > 0 {
		dst: rawptr
		if !vk_check(vk.MapMemory(st.device, mem, 0, vk.DeviceSize(len(data)), {}, &dst), "vkMapMemory") {
			vk.DestroyBuffer(st.device, buf, nil); vk.FreeMemory(st.device, mem, nil)
			return 0, 0, false
		}
		mem_pkg.copy(dst, raw_data(data), len(data))
		vk.UnmapMemory(st.device, mem)
	}
	return buf, mem, true
}

@(private)
vk_make_image :: proc(st: ^Vk_State, w, h: int, format: vk.Format, usage: vk.ImageUsageFlags, aspect: vk.ImageAspectFlags, mip_levels: int = 1, samples: int = 1) -> (vk.Image, vk.DeviceMemory, vk.ImageView, bool) {
	info := vk.ImageCreateInfo{
		sType = .IMAGE_CREATE_INFO,
		imageType = .D2,
		format = format,
		extent = {u32(w), u32(h), 1},
		mipLevels = u32(mip_levels),
		arrayLayers = 1,
		samples = {vk_sample_flag(samples)},
		tiling = .OPTIMAL,
		usage = usage,
		sharingMode = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	img: vk.Image
	if !vk_check(vk.CreateImage(st.device, &info, nil, &img), "vkCreateImage") {
		return 0, 0, 0, false
	}
	req: vk.MemoryRequirements
	vk.GetImageMemoryRequirements(st.device, img, ([^]vk.MemoryRequirements)(&req))
	mem, ok := vk_alloc_memory(st, req, {.DEVICE_LOCAL})
	if !ok { vk.DestroyImage(st.device, img, nil); return 0, 0, 0, false }
	if !vk_check(vk.BindImageMemory(st.device, img, mem, 0), "vkBindImageMemory") {
		vk.DestroyImage(st.device, img, nil); vk.FreeMemory(st.device, mem, nil)
		return 0, 0, 0, false
	}
	view_info := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = img,
		viewType = .D2,
		format = format,
		subresourceRange = {aspectMask = aspect, levelCount = u32(mip_levels), layerCount = 1},
	}
	view: vk.ImageView
	if !vk_check(vk.CreateImageView(st.device, &view_info, nil, &view), "vkCreateImageView") {
		vk.DestroyImage(st.device, img, nil); vk.FreeMemory(st.device, mem, nil)
		return 0, 0, 0, false
	}
	return img, mem, view, true
}

// One-time command buffer submit + wait, for texture uploads. Safe to call
// while a frame is being recorded: the upload submission reaches the queue
// before the frame's, so the data is ready when the frame executes.
@(private)
vk_one_time_submit :: proc(st: ^Vk_State, record: proc(st: ^Vk_State, cmd: vk.CommandBuffer, user: rawptr), user: rawptr) -> bool {
	alloc := vk.CommandBufferAllocateInfo{
		sType = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool = st.cmd_pool,
		level = .PRIMARY,
		commandBufferCount = 1,
	}
	cmd: vk.CommandBuffer
	if !vk_check(vk.AllocateCommandBuffers(st.device, &alloc, &cmd), "vkAllocateCommandBuffers(upload)") {
		return false
	}
	defer vk.FreeCommandBuffers(st.device, st.cmd_pool, 1, &cmd)
	begin := vk.CommandBufferBeginInfo{
		sType = .COMMAND_BUFFER_BEGIN_INFO,
		flags = {.ONE_TIME_SUBMIT},
	}
	if !vk_check(vk.BeginCommandBuffer(cmd, &begin), "vkBeginCommandBuffer(upload)") {
		return false
	}
	record(st, cmd, user)
	if !vk_check(vk.EndCommandBuffer(cmd), "vkEndCommandBuffer(upload)") {
		return false
	}
	submit := vk.SubmitInfo{
		sType = .SUBMIT_INFO,
		commandBufferCount = 1,
		pCommandBuffers = &cmd,
	}
	if !vk_check(vk.QueueSubmit(st.queue, 1, &submit, 0), "vkQueueSubmit(upload)") {
		return false
	}
	return vk_check(vk.QueueWaitIdle(st.queue), "vkQueueWaitIdle(upload)")
}

// ------------------------------------------------------------ resources ----

@(private)
vk_create_buffer :: proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer {
	st := vk_state(dev)
	usage: vk.BufferUsageFlags = kind == .Vertex ? {.VERTEX_BUFFER} : {.INDEX_BUFFER}
	buf, mem, ok := vk_make_host_buffer(st, usage, data)
	if !ok { return {} }
	append(&st.buffers, Vk_Buffer{buf = buf, mem = mem})
	return Buffer{
		id = u32(len(st.buffers) - 1),
		count = elem_size > 0 ? len(data) / elem_size : 0,
	}
}

@(private)
vk_destroy_buffer :: proc(dev: ^Device, buf: ^Buffer) {
	st := vk_state(dev)
	if buf.id != 0 {
		append(&st.pending_destroy, Vk_Pending_Destroy{kind = .Buffer, id = buf.id, slot = st.frame_index})
		buf.id = 0
	}
}

@(private)
Vk_Upload :: struct {
	staging: vk.Buffer,
	img:     vk.Image,
	w, h:    int,
	levels:  int,
}

@(private)
vk_create_texture :: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture {
	st := vk_state(dev)
	if w <= 0 || h <= 0 { return {} }
	levels := 1
	for dim := max(w, h); dim > 1; dim /= 2 { levels += 1 }
	img, mem, view, ok := vk_make_image(st, w, h, .R8G8B8A8_UNORM,
		{.TRANSFER_SRC, .TRANSFER_DST, .SAMPLED}, {.COLOR}, levels)
	if !ok { return {} }

	// staging upload: UNDEFINED -> TRANSFER_DST -> SHADER_READ_ONLY
	staging, staging_mem, sok := vk_make_host_buffer(st, {.TRANSFER_SRC}, pixels)
	if !sok {
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}
	up := Vk_Upload{staging = staging, img = img, w = w, h = h, levels = levels}
	uploaded := vk_one_time_submit(st, proc(st: ^Vk_State, cmd: vk.CommandBuffer, user: rawptr) {
		up := (^Vk_Upload)(user)
		barrier := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER,
			srcAccessMask = {},
			dstAccessMask = {.TRANSFER_WRITE},
			oldLayout = .UNDEFINED,
			newLayout = .TRANSFER_DST_OPTIMAL,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			image = up.img,
			subresourceRange = {aspectMask = {.COLOR},
				levelCount = u32(up.levels), layerCount = 1},
		}
		vk.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &barrier)
		region := vk.BufferImageCopy{
			imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {u32(up.w), u32(up.h), 1},
		}
		vk.CmdCopyBufferToImage(cmd, up.staging, up.img, .TRANSFER_DST_OPTIMAL, 1, &region)
		// Generate the mip chain by blitting level i-1 -> i, moving each
		// finished level to SHADER_READ_ONLY (matches GL GenerateMipmap).
		mip_w, mip_h := up.w, up.h
		for level in 1 ..< up.levels {
			barrier.subresourceRange.baseMipLevel = u32(level - 1)
			barrier.subresourceRange.levelCount = 1
			barrier.srcAccessMask = {.TRANSFER_WRITE}
			barrier.dstAccessMask = {.TRANSFER_READ}
			barrier.oldLayout = .TRANSFER_DST_OPTIMAL
			barrier.newLayout = .TRANSFER_SRC_OPTIMAL
			vk.CmdPipelineBarrier(cmd, {.TRANSFER}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &barrier)
			next_w := max(mip_w / 2, 1)
			next_h := max(mip_h / 2, 1)
			blit := vk.ImageBlit{
				srcSubresource = {aspectMask = {.COLOR},
					mipLevel = u32(level - 1), layerCount = 1},
				srcOffsets = {{0, 0, 0}, {i32(mip_w), i32(mip_h), 1}},
				dstSubresource = {aspectMask = {.COLOR},
					mipLevel = u32(level), layerCount = 1},
				dstOffsets = {{0, 0, 0}, {i32(next_w), i32(next_h), 1}},
			}
			vk.CmdBlitImage(cmd, up.img, .TRANSFER_SRC_OPTIMAL,
				up.img, .TRANSFER_DST_OPTIMAL, 1, &blit, .LINEAR)
			barrier.srcAccessMask = {.TRANSFER_READ}
			barrier.dstAccessMask = {.SHADER_READ}
			barrier.oldLayout = .TRANSFER_SRC_OPTIMAL
			barrier.newLayout = .SHADER_READ_ONLY_OPTIMAL
			vk.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &barrier)
			mip_w, mip_h = next_w, next_h
		}
		barrier.subresourceRange.baseMipLevel = u32(up.levels - 1)
		barrier.subresourceRange.levelCount = 1
		barrier.srcAccessMask = {.TRANSFER_WRITE}
		barrier.dstAccessMask = {.SHADER_READ}
		barrier.oldLayout = .TRANSFER_DST_OPTIMAL
		barrier.newLayout = .SHADER_READ_ONLY_OPTIMAL
		vk.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &barrier)
	}, &up)
	vk.DestroyBuffer(st.device, staging, nil)
	vk.FreeMemory(st.device, staging_mem, nil)
	if !uploaded {
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}

	// descriptor set for this texture, allocated once
	set: vk.DescriptorSet
	alloc := vk.DescriptorSetAllocateInfo{
		sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool = st.desc_pool,
		descriptorSetCount = 1,
		pSetLayouts = &st.desc_layout,
	}
	if !vk_check(vk.AllocateDescriptorSets(st.device, &alloc, &set), "vkAllocateDescriptorSets") {
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}
	img_info := vk.DescriptorImageInfo{
		sampler = st.sampler,
		imageView = view,
		imageLayout = .SHADER_READ_ONLY_OPTIMAL,
	}
	write := vk.WriteDescriptorSet{
		sType = .WRITE_DESCRIPTOR_SET,
		dstSet = set,
		dstBinding = 0,
		descriptorCount = 1,
		descriptorType = .COMBINED_IMAGE_SAMPLER,
		pImageInfo = &img_info,
	}
	vk.UpdateDescriptorSets(st.device, 1, &write, 0, nil)

	append(&st.textures, Vk_Texture{img = img, mem = mem, view = view, set = set})
	return Texture{id = u32(len(st.textures) - 1), width = w, height = h}
}

@(private)
vk_destroy_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := vk_state(dev)
	if tex.id != 0 {
		append(&st.pending_destroy, Vk_Pending_Destroy{kind = .Texture, id = tex.id, slot = st.frame_index})
		tex.id = 0
	}
}

// Depth texture for shadow mapping (sampled manually, no compare mode).
// Layout ends in SHADER_READ_ONLY; the shadow render pass transitions
// UNDEFINED -> attachment -> SHADER_READ_ONLY each frame.
@(private)
vk_create_shadow_map :: proc(dev: ^Device, size: int) -> Texture {
	st := vk_state(dev)
	if size <= 0 { return {} }
	img, mem, view, ok := vk_make_image(st, size, size, .D32_SFLOAT,
		{.DEPTH_STENCIL_ATTACHMENT, .SAMPLED}, {.DEPTH})
	if !ok { return {} }
	// Initial transition so the first sampling (before any shadow pass
	// writes it) reads a defined layout.
	transitioned := vk_one_time_submit(st, proc(st: ^Vk_State, cmd: vk.CommandBuffer, user: rawptr) {
		img := (^vk.Image)(user)^
		barrier := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER,
			srcAccessMask = {},
			dstAccessMask = {.SHADER_READ},
			oldLayout = .UNDEFINED,
			newLayout = .SHADER_READ_ONLY_OPTIMAL,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			image = img,
			subresourceRange = {aspectMask = {.DEPTH}, levelCount = 1, layerCount = 1},
		}
		vk.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.FRAGMENT_SHADER},
			{}, 0, nil, 0, nil, 1, &barrier)
	}, &img)
	if !transitioned {
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}
	append(&st.textures, Vk_Texture{img = img, mem = mem, view = view, is_shadow = true})
	return Texture{id = u32(len(st.textures) - 1), width = size, height = size}
}

// Phase 13: recreate the diffuse sampler with anisotropy. Existing
// texture descriptors keep the retired sampler (kept alive until
// shutdown); call before loading session textures for full effect.
@(private)
vk_set_anisotropy :: proc(dev: ^Device, level: f32) {
	st := vk_state(dev)
	st.aniso_level = level
	info := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO,
		magFilter = .LINEAR, minFilter = .LINEAR,
		mipmapMode = .LINEAR,
		addressModeU = .REPEAT, addressModeV = .REPEAT, addressModeW = .REPEAT,
		maxLod = vk.LOD_CLAMP_NONE,
		anisotropyEnable = level > 1 && st.aniso_max > 1,
		maxAnisotropy = min(max(level, 1), max(st.aniso_max, 1)),
	}
	new_sampler: vk.Sampler
	if vk_check(vk.CreateSampler(st.device, &info, nil, &new_sampler), "vkCreateSampler(aniso)") {
		append(&st.retired_samplers, st.sampler)
		st.sampler = new_sampler
	}
}

@(private)
vk_set_shadow_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := vk_state(dev)
	id := tex != nil && tex.id != 0 ? tex.id : st.default_shadow
	if id == st.shadow_bound_id || id == 0 { return }
	if int(id) < len(st.textures) && st.textures[id].view != 0 {
		vk_bind_shadow_view(st, st.textures[id].view)
		st.shadow_bound_id = id
	}
}

@(private)
vk_set_frame_uniforms :: proc(dev: ^Device, fu: ^Frame_Uniforms) {
	st := vk_state(dev)
	st.frame_uniforms = fu^
	st.frame_dirty = true
}

@(private)
vk_create_program :: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool) {
	_ = vertex_src
	_ = fragment_src
	return vk_create_program_kind(dev, .Client)
}

@(private)
vk_create_program_kind :: proc(dev: ^Device, kind: Program_Kind) -> (Program, bool) {
	st := vk_state(dev)
	// Embedded SPIR-V compiled from rhi/shaders/; see file header.
	make_module :: proc(st: ^Vk_State, code: []u32) -> (vk.ShaderModule, bool) {
		info := vk.ShaderModuleCreateInfo{
			sType = .SHADER_MODULE_CREATE_INFO,
			codeSize = len(code) * size_of(u32),
			pCode = raw_data(code),
		}
		mod: vk.ShaderModule
		if !vk_check(vk.CreateShaderModule(st.device, &info, nil, &mod), "vkCreateShaderModule") {
			return 0, false
		}
		return mod, true
	}
	vs_code, fs_code: []u32
	switch kind {
	case .Client: vs_code, fs_code = vk_spirv_vs[:], vk_spirv_fs[:]
	case .Sky: vs_code, fs_code = vk_spirv_sky_vs[:], vk_spirv_sky_fs[:]
	case .Shadow_Depth: vs_code, fs_code = vk_spirv_shadow_vs[:], vk_spirv_shadow_fs[:]
	}
	vs, ok1 := make_module(st, vs_code)
	if !ok1 { return {}, false }
	fs, ok2 := make_module(st, fs_code)
	if !ok2 { vk.DestroyShaderModule(st.device, vs, nil); return {}, false }
	prog := Vk_Program{vs = vs, fs = fs}
	prog.push.mvp = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}
	append(&st.programs, prog)
	return Program{id = u32(len(st.programs) - 1)}, true
}

@(private)
vk_destroy_program :: proc(dev: ^Device, prog: ^Program) {
	st := vk_state(dev)
	if prog.id != 0 {
		append(&st.pending_destroy, Vk_Pending_Destroy{kind = .Program, id = prog.id, slot = st.frame_index})
		prog.id = 0
	}
}

// Actually free queued destroy_* entries for one frame slot (or all when
// slot < 0); only called when that slot's fence has been waited, so no
// recorded/submitted frame can still reference the objects.
@(private)
vk_process_pending_destroys :: proc(st: ^Vk_State, slot: int = -1) {
	remaining: [dynamic]Vk_Pending_Destroy
	for pd in st.pending_destroy {
		if slot >= 0 && pd.slot != slot {
			append(&remaining, pd)
			continue
		}
		switch pd.kind {
		case .Buffer:
			if int(pd.id) < len(st.buffers) {
				b := &st.buffers[pd.id]
				if b.buf != 0 { vk.DestroyBuffer(st.device, b.buf, nil) }
				if b.mem != 0 { vk.FreeMemory(st.device, b.mem, nil) }
				b^ = {}
			}
		case .Texture:
			if int(pd.id) < len(st.textures) {
				t := &st.textures[pd.id]
				if t.set != 0 {
					set := t.set
					vk.FreeDescriptorSets(st.device, st.desc_pool, 1, &set)
				}
				if t.view != 0 { vk.DestroyImageView(st.device, t.view, nil) }
				if t.img != 0 { vk.DestroyImage(st.device, t.img, nil) }
				if t.mem != 0 { vk.FreeMemory(st.device, t.mem, nil) }
				t^ = {}
			}
		case .Program:
			if int(pd.id) < len(st.programs) {
				p := &st.programs[pd.id]
				if p.vs != 0 { vk.DestroyShaderModule(st.device, p.vs, nil) }
				if p.fs != 0 { vk.DestroyShaderModule(st.device, p.fs, nil) }
				p^ = {}
			}
		}
	}
	delete(st.pending_destroy)
	st.pending_destroy = remaining
}

// ------------------------------------------------------------- swapchain ----

@(private)
vk_destroy_swapchain :: proc(st: ^Vk_State) {
	for fb in st.swap_framebuffers {
		if fb != 0 { vk.DestroyFramebuffer(st.device, fb, nil) }
	}
	clear(&st.swap_framebuffers)
	for view in st.swap_views {
		if view != 0 { vk.DestroyImageView(st.device, view, nil) }
	}
	clear(&st.swap_views)
	for i in 0 ..< len(st.swap_depth_imgs) {
		if st.swap_depth_views[i] != 0 { vk.DestroyImageView(st.device, st.swap_depth_views[i], nil) }
		if st.swap_depth_imgs[i] != 0 { vk.DestroyImage(st.device, st.swap_depth_imgs[i], nil) }
		if st.swap_depth_mems[i] != 0 { vk.FreeMemory(st.device, st.swap_depth_mems[i], nil) }
	}
	clear(&st.swap_depth_imgs)
	clear(&st.swap_depth_mems)
	clear(&st.swap_depth_views)
	for i in 0 ..< len(st.swap_msaa_imgs) {
		if st.swap_msaa_views[i] != 0 { vk.DestroyImageView(st.device, st.swap_msaa_views[i], nil) }
		if st.swap_msaa_imgs[i] != 0 { vk.DestroyImage(st.device, st.swap_msaa_imgs[i], nil) }
		if st.swap_msaa_mems[i] != 0 { vk.FreeMemory(st.device, st.swap_msaa_mems[i], nil) }
	}
	clear(&st.swap_msaa_imgs)
	clear(&st.swap_msaa_mems)
	clear(&st.swap_msaa_views)
	for sem in st.render_finished {
		if sem != 0 { vk.DestroySemaphore(st.device, sem, nil) }
	}
	clear(&st.render_finished)
	clear(&st.swap_images)
	if st.swapchain != 0 {
		vk.DestroySwapchainKHR(st.device, st.swapchain, nil)
		st.swapchain = 0
	}
	st.swap_w, st.swap_h = 0, 0
}

// (Re)create the swapchain at the requested size (clamped to surface
// limits). Caller guarantees the device is idle.
@(private)
vk_create_swapchain :: proc(st: ^Vk_State) -> bool {
	caps: vk.SurfaceCapabilitiesKHR
	if !vk_check(vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(st.phys, st.surface,
		([^]vk.SurfaceCapabilitiesKHR)(&caps)), "vkGetPhysicalDeviceSurfaceCapabilitiesKHR") {
		return false
	}
	extent := caps.currentExtent
	if extent.width == ~u32(0) {
		extent.width = clamp(u32(max(st.width, 1)), caps.minImageExtent.width, caps.maxImageExtent.width)
		extent.height = clamp(u32(max(st.height, 1)), caps.minImageExtent.height, caps.maxImageExtent.height)
	}
	if extent.width == 0 || extent.height == 0 {
		// Minimized window: retry next frame.
		st.swapchain_dirty = true
		return false
	}
	image_count := caps.minImageCount + 1
	if caps.maxImageCount > 0 {
		image_count = min(image_count, caps.maxImageCount)
	}
	usage: vk.ImageUsageFlags = {.COLOR_ATTACHMENT}
	st.capture_supported = .TRANSFER_SRC in caps.supportedUsageFlags
	if st.capture_supported { usage += {.TRANSFER_SRC} }
	info := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR,
		surface = st.surface,
		minImageCount = image_count,
		imageFormat = st.surface_format.format,
		imageColorSpace = st.surface_format.colorSpace,
		imageExtent = extent,
		imageArrayLayers = 1,
		imageUsage = usage,
		imageSharingMode = .EXCLUSIVE,
		preTransform = caps.currentTransform,
		compositeAlpha = {.OPAQUE},
		presentMode = st.present_mode,
		clipped = true,
		oldSwapchain = st.swapchain,
	}
	new_swapchain: vk.SwapchainKHR
	if !vk_check(vk.CreateSwapchainKHR(st.device, &info, nil, &new_swapchain),
		"vkCreateSwapchainKHR") {
		return false
	}
	// Old swapchain resources die with the old handle (device is idle).
	old := st.swapchain
	st.swapchain = 0
	vk_destroy_swapchain(st)
	if old != 0 { vk.DestroySwapchainKHR(st.device, old, nil) }
	st.swapchain = new_swapchain
	st.swap_w, st.swap_h = int(extent.width), int(extent.height)
	st.swapchain_dirty = false

	count: u32
	if !vk_check(vk.GetSwapchainImagesKHR(st.device, st.swapchain, &count, nil),
		"vkGetSwapchainImagesKHR") || count == 0 {
		return false
	}
	images := make([]vk.Image, count)
	defer delete(images)
	if !vk_check(vk.GetSwapchainImagesKHR(st.device, st.swapchain, &count,
		raw_data(images)), "vkGetSwapchainImagesKHR") {
		return false
	}
	for img in images {
		append(&st.swap_images, img)
		view_info := vk.ImageViewCreateInfo{
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = img,
			viewType = .D2,
			format = st.surface_format.format,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		view: vk.ImageView
		if !vk_check(vk.CreateImageView(st.device, &view_info, nil, &view),
			"vkCreateImageView(swapchain)") {
			return false
		}
		append(&st.swap_views, view)
		dimg, dmem, dview, dok := vk_make_image(st, st.swap_w, st.swap_h, .D32_SFLOAT,
			{.DEPTH_STENCIL_ATTACHMENT}, {.DEPTH}, 1, st.msaa)
		if !dok { return false }
		append(&st.swap_depth_imgs, dimg)
		append(&st.swap_depth_mems, dmem)
		append(&st.swap_depth_views, dview)
		views := [3]vk.ImageView{view, dview, view}
		if st.msaa > 1 {
			mimg, mmem, mview, mok := vk_make_image(st, st.swap_w, st.swap_h,
				st.surface_format.format, {.COLOR_ATTACHMENT}, {.COLOR}, 1, st.msaa)
			if !mok { return false }
			append(&st.swap_msaa_imgs, mimg)
			append(&st.swap_msaa_mems, mmem)
			append(&st.swap_msaa_views, mview)
			views = {mview, dview, view}
		}
		fb_info := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = st.render_pass,
			attachmentCount = st.msaa > 1 ? 3 : 2,
			pAttachments = &views[0],
			width = extent.width,
			height = extent.height,
			layers = 1,
		}
		fb: vk.Framebuffer
		if !vk_check(vk.CreateFramebuffer(st.device, &fb_info, nil, &fb),
			"vkCreateFramebuffer(swapchain)") {
			return false
		}
		append(&st.swap_framebuffers, fb)
		sem_info := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
		sem: vk.Semaphore
		if !vk_check(vk.CreateSemaphore(st.device, &sem_info, nil, &sem),
			"vkCreateSemaphore(render_finished)") {
			return false
		}
		append(&st.render_finished, sem)
	}
	fmt.printf("[rhi/vulkan] swapchain %dx%d, %d images\n", st.swap_w, st.swap_h, count)
	return true
}

// ---------------------------------------------------------------- frame ----

@(private)
vk_ensure_target :: proc(st: ^Vk_State) -> bool {
	if st.framebuffer != 0 && st.target_w == st.width && st.target_h == st.height {
		return true
	}
	// (Re)create at the requested size. Caller guarantees no frame is open.
	if st.framebuffer != 0 { vk.DestroyFramebuffer(st.device, st.framebuffer, nil); st.framebuffer = 0 }
	if st.color_view != 0 { vk.DestroyImageView(st.device, st.color_view, nil); st.color_view = 0 }
	if st.color_img != 0 { vk.DestroyImage(st.device, st.color_img, nil); st.color_img = 0 }
	if st.color_mem != 0 { vk.FreeMemory(st.device, st.color_mem, nil); st.color_mem = 0 }
	if st.depth_view != 0 { vk.DestroyImageView(st.device, st.depth_view, nil); st.depth_view = 0 }
	if st.depth_img != 0 { vk.DestroyImage(st.device, st.depth_img, nil); st.depth_img = 0 }
	if st.depth_mem != 0 { vk.FreeMemory(st.device, st.depth_mem, nil); st.depth_mem = 0 }
	if st.msaa_view != 0 { vk.DestroyImageView(st.device, st.msaa_view, nil); st.msaa_view = 0 }
	if st.msaa_img != 0 { vk.DestroyImage(st.device, st.msaa_img, nil); st.msaa_img = 0 }
	if st.msaa_mem != 0 { vk.FreeMemory(st.device, st.msaa_mem, nil); st.msaa_mem = 0 }

	w, h := max(st.width, 1), max(st.height, 1)
	img, mem, view, ok := vk_make_image(st, w, h, .R8G8B8A8_UNORM,
		{.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, {.COLOR})
	if !ok { return false }
	st.color_img, st.color_mem, st.color_view = img, mem, view
	dimg, dmem, dview, dok := vk_make_image(st, w, h, .D32_SFLOAT,
		{.DEPTH_STENCIL_ATTACHMENT}, {.DEPTH}, 1, st.msaa)
	if !dok { return false }
	st.depth_img, st.depth_mem, st.depth_view = dimg, dmem, dview
	views := [3]vk.ImageView{st.color_view, st.depth_view, st.color_view}
	if st.msaa > 1 {
		mimg, mmem, mview, mok := vk_make_image(st, w, h, .R8G8B8A8_UNORM,
			{.COLOR_ATTACHMENT}, {.COLOR}, 1, st.msaa)
		if !mok { return false }
		st.msaa_img, st.msaa_mem, st.msaa_view = mimg, mmem, mview
		views = {mview, st.depth_view, st.color_view}
	}
	fb_info := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO,
		renderPass = st.render_pass,
		attachmentCount = st.msaa > 1 ? 3 : 2,
		pAttachments = &views[0],
		width = u32(w),
		height = u32(h),
		layers = 1,
	}
	if !vk_check(vk.CreateFramebuffer(st.device, &fb_info, nil, &st.framebuffer), "vkCreateFramebuffer") {
		return false
	}
	st.target_w, st.target_h = w, h
	return true
}

@(private)
vk_set_viewport :: proc(dev: ^Device, w, h: int) {
	st := vk_state(dev)
	st.width, st.height = w, h
	// If a frame is recording, apply as dynamic state too.
	if st.frame_open {
		// Y flip to GL NDC happens in the vertex shader (see SPIR-V notes).
		viewport := vk.Viewport{x = 0, y = 0, width = f32(w), height = f32(h), minDepth = 0, maxDepth = 1}
		vk.CmdSetViewport(st.cmd, 0, 1, &viewport)
		scissor := vk.Rect2D{offset = {0, 0}, extent = {u32(max(w, 0)), u32(max(h, 0))}}
		vk.CmdSetScissor(st.cmd, 0, 1, &scissor)
	}
}

@(private)
vk_begin_frame :: proc(dev: ^Device, r, g, b, a: f32) {
	st := vk_state(dev)
	if st.frame_open { vk_flush_frame(dev) } // caller skipped end_frame
	st.clear = {r, g, b, a}
	st.pass_open = false
	if st.surface != 0 {
		vk_begin_frame_windowed(dev, r, g, b, a)
		return
	}
	// Offscreen: single slot, submit+wait in end_frame.
	st.frame_index = 0
	st.cmd = st.frames[0].cmd
	if !vk_ensure_target(st) { return }
	vk.WaitForFences(st.device, 1, &st.frames[0].fence, true, ~u64(0))
	vk.ResetFences(st.device, 1, &st.frames[0].fence)
	vk.ResetCommandBuffer(st.cmd, {})
	begin := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO}
	if !vk_check(vk.BeginCommandBuffer(st.cmd, &begin), "vkBeginCommandBuffer") {
		empty := vk.SubmitInfo{sType = .SUBMIT_INFO}
		vk.QueueSubmit(st.queue, 1, &empty, st.frames[0].fence)
		return
	}
	st.frame_open = true
	st.main_fb = st.framebuffer
	st.main_w, st.main_h = st.target_w, st.target_h
	vk_set_viewport(dev, st.width, st.height)
}

@(private)
vk_begin_render_pass :: proc(st: ^Vk_State, fb: vk.Framebuffer, w, h: int, r, g, b, a: f32) {
	clears := [3]vk.ClearValue{
		{color = {float32 = {r, g, b, a}}},
		{depthStencil = {depth = 1, stencil = 0}},
		{color = {float32 = {r, g, b, a}}},
	}
	rp_begin := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = st.render_pass,
		framebuffer = fb,
		renderArea = {offset = {0, 0}, extent = {u32(w), u32(h)}},
		clearValueCount = st.msaa > 1 ? 3 : 2,
		pClearValues = &clears[0],
	}
	vk.CmdBeginRenderPass(st.cmd, &rp_begin, .INLINE)
}

@(private)
vk_begin_frame_windowed :: proc(dev: ^Device, r, g, b, a: f32) {
	st := vk_state(dev)
	// Recreate on resize request / OUT_OF_DATE / first frame.
	if st.swapchain == 0 || st.swapchain_dirty ||
	   st.width != st.swap_w || st.height != st.swap_h {
		vk.DeviceWaitIdle(st.device)
		vk_process_pending_destroys(st)
		if !vk_create_swapchain(st) { return }
	}
	frame := &st.frames[st.frame_index]
	vk.WaitForFences(st.device, 1, &frame.fence, true, ~u64(0))
	vk_process_pending_destroys(st, st.frame_index)
	res := vk.AcquireNextImageKHR(st.device, st.swapchain, ~u64(0),
		frame.image_available, 0, &st.image_index)
	if res == .ERROR_OUT_OF_DATE_KHR {
		vk.DeviceWaitIdle(st.device)
		vk_process_pending_destroys(st)
		if !vk_create_swapchain(st) { return }
		res = vk.AcquireNextImageKHR(st.device, st.swapchain, ~u64(0),
			frame.image_available, 0, &st.image_index)
	}
	if res != .SUCCESS && res != .SUBOPTIMAL_KHR {
		fmt.eprintf("[rhi/vulkan] vkAcquireNextImageKHR failed: %v\n", res)
		return
	}
	if res == .SUBOPTIMAL_KHR { st.swapchain_dirty = true }
	vk.ResetFences(st.device, 1, &frame.fence)
	st.cmd = frame.cmd
	vk.ResetCommandBuffer(st.cmd, {})
	begin := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO}
	if !vk_check(vk.BeginCommandBuffer(st.cmd, &begin), "vkBeginCommandBuffer") {
		// Fence was reset but nothing will signal it; re-signal via empty
		// submit so the next wait does not hang.
		empty := vk.SubmitInfo{sType = .SUBMIT_INFO}
		vk.QueueSubmit(st.queue, 1, &empty, frame.fence)
		return
	}
	st.frame_open = true
	st.main_fb = st.swap_framebuffers[st.image_index]
	st.main_w, st.main_h = st.swap_w, st.swap_h
	vk_set_viewport(dev, st.swap_w, st.swap_h)
}

// Shadow pass: depth-only render pass into the shadow map. Must be
// recorded between begin_frame and begin_main_pass.
@(private)
vk_begin_shadow_pass :: proc(dev: ^Device, shadow_tex: ^Texture) {
	st := vk_state(dev)
	if !st.frame_open || shadow_tex == nil || shadow_tex.id == 0 { return }
	if int(shadow_tex.id) >= len(st.textures) { return }
	tex := &st.textures[shadow_tex.id]
	if st.shadow_fb == 0 || st.shadow_fb_tex != shadow_tex.id {
		if st.shadow_fb != 0 { vk.DestroyFramebuffer(st.device, st.shadow_fb, nil) }
		fb_info := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = st.shadow_render_pass,
			attachmentCount = 1,
			pAttachments = &tex.view,
			width = u32(shadow_tex.width),
			height = u32(shadow_tex.height),
			layers = 1,
		}
		if !vk_check(vk.CreateFramebuffer(st.device, &fb_info, nil, &st.shadow_fb),
			"vkCreateFramebuffer(shadow)") {
			st.shadow_fb = 0
			return
		}
		st.shadow_fb_tex = shadow_tex.id
	}
	viewport := vk.Viewport{x = 0, y = 0,
		width = f32(shadow_tex.width), height = f32(shadow_tex.height),
		minDepth = 0, maxDepth = 1}
	vk.CmdSetViewport(st.cmd, 0, 1, &viewport)
	scissor := vk.Rect2D{extent = {u32(shadow_tex.width), u32(shadow_tex.height)}}
	vk.CmdSetScissor(st.cmd, 0, 1, &scissor)
	clear := vk.ClearValue{depthStencil = {depth = 1, stencil = 0}}
	rp_begin := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = st.shadow_render_pass,
		framebuffer = st.shadow_fb,
		renderArea = {extent = {u32(shadow_tex.width), u32(shadow_tex.height)}},
		clearValueCount = 1,
		pClearValues = &clear,
	}
	vk.CmdBeginRenderPass(st.cmd, &rp_begin, .INLINE)
	st.pass_open = true
}

@(private)
vk_begin_main_pass :: proc(dev: ^Device) {
	st := vk_state(dev)
	if !st.frame_open { return }
	if st.pass_open {
		vk.CmdEndRenderPass(st.cmd)
		st.pass_open = false
	}
	vk_set_viewport(dev, st.main_w, st.main_h)
	vk_begin_render_pass(st, st.main_fb, st.main_w, st.main_h,
		st.clear.r, st.clear.g, st.clear.b, st.clear.a)
	st.pass_open = true
}

// end_frame: submit + present (windowed) or submit + wait (offscreen).
// Also called by capture/shutdown to finish an open frame.
vk_flush_frame :: proc(dev: ^Device) {
	st := vk_state(dev)
	if st == nil { return }
	if !st.frame_open {
		if st.surface == 0 { vk_process_pending_destroys(st) }
		return
	}
	if st.pass_open {
		vk.CmdEndRenderPass(st.cmd)
		st.pass_open = false
	}
	vk_submit_and_present(st, nil)
}

// Submit the recorded frame; when capture_staging is non-nil the caller
// already recorded a copy into it after the render pass (windowed
// capture) and wants the fence waited before reading it back.
@(private)
vk_submit_and_present :: proc(st: ^Vk_State, capture_staging: ^vk.Buffer) {
	frame := &st.frames[st.frame_index]
	if !vk_check(vk.EndCommandBuffer(st.cmd), "vkEndCommandBuffer") {
		st.frame_open = false
		return
	}
	wait_stage := vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
	submit := vk.SubmitInfo{
		sType = .SUBMIT_INFO,
		commandBufferCount = 1,
		pCommandBuffers = &st.cmd,
	}
	if st.surface != 0 {
		submit.waitSemaphoreCount = 1
		submit.pWaitSemaphores = &frame.image_available
		submit.pWaitDstStageMask = &wait_stage
		submit.signalSemaphoreCount = 1
		submit.pSignalSemaphores = &st.render_finished[st.image_index]
	}
	if !vk_check(vk.QueueSubmit(st.queue, 1, &submit, frame.fence),
		"vkQueueSubmit(frame)") {
		st.frame_open = false
		return
	}
	st.frame_open = false
	if st.surface != 0 {
		present := vk.PresentInfoKHR{
			sType = .PRESENT_INFO_KHR,
			waitSemaphoreCount = 1,
			pWaitSemaphores = &st.render_finished[st.image_index],
			swapchainCount = 1,
			pSwapchains = &st.swapchain,
			pImageIndices = &st.image_index,
		}
		res := vk.QueuePresentKHR(st.queue, &present)
		if res == .ERROR_OUT_OF_DATE_KHR || res == .SUBOPTIMAL_KHR {
			st.swapchain_dirty = true
		} else if res != .SUCCESS {
			fmt.eprintf("[rhi/vulkan] vkQueuePresentKHR failed: %v\n", res)
		}
		st.frame_index = 1 - st.frame_index
		if capture_staging != nil {
			// Capture needs the pixels now; wait this slot's fence.
			vk.WaitForFences(st.device, 1, &frame.fence, true, ~u64(0))
		}
	} else {
		// Offscreen: wait so capture/destroys are safe, keep fence
		// signaled for the next begin_frame wait-free path.
		vk.WaitForFences(st.device, 1, &frame.fence, true, ~u64(0))
		vk_process_pending_destroys(st)
	}
}

// ----------------------------------------------------------------- draw ----

@(private)
vk_attr_format :: proc(components: int) -> vk.Format {
	switch components {
	case 1: return .R32_SFLOAT
	case 2: return .R32G32_SFLOAT
	case 3: return .R32G32B32_SFLOAT
	case: return .R32G32B32A32_SFLOAT
	}
}

@(private)
vk_get_pipeline :: proc(st: ^Vk_State, pipe: ^Pipeline) -> vk.Pipeline {
	// Cache keyed by (program, stride, flags, attrs); pipe.vao remembers the
	// slot like the GL backend remembers its VAO, but the HUD rebuilds a
	// Pipeline copy with vao=0 every frame, so the key lookup matters.
	attr_count := min(len(pipe.attrs), 8)
	for p, i in st.pipelines {
		if i == 0 { continue }
		if p.program_id == pipe.program.id && p.stride == pipe.stride &&
		   p.depth_test == pipe.depth_test && p.blend == pipe.blend &&
		   p.cull_back == pipe.cull_back && p.attr_count == attr_count &&
		   p.depth_write_disable == pipe.depth_write_disable &&
		   p.depth_lequal == pipe.depth_lequal &&
		   p.no_color_write == pipe.no_color_write &&
		   p.shadow_pass == pipe.shadow_pass &&
		   p.depth_bias == pipe.depth_bias {
			match := true
			for j in 0 ..< attr_count {
				if p.attrs[j] != pipe.attrs[j] { match = false; break }
			}
			if match {
				pipe.vao = u32(i)
				return p.pipe
			}
		}
	}
	if int(pipe.program.id) >= len(st.programs) { return 0 }
	prog := &st.programs[pipe.program.id]
	if prog.vs == 0 { return 0 }

	stages := [2]vk.PipelineShaderStageCreateInfo{
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = prog.vs, pName = "main"},
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.FRAGMENT}, module = prog.fs, pName = "main"},
	}
	binding := vk.VertexInputBindingDescription{binding = 0, stride = u32(pipe.stride), inputRate = .VERTEX}
	attr_descs: [8]vk.VertexInputAttributeDescription
	for j in 0 ..< attr_count {
		a := pipe.attrs[j]
		attr_descs[j] = {
			location = u32(a.location),
			binding = 0,
			format = vk_attr_format(a.components),
			offset = u32(a.offset),
		}
	}
	vertex_input := vk.PipelineVertexInputStateCreateInfo{
		sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		vertexBindingDescriptionCount = 1,
		pVertexBindingDescriptions = &binding,
		vertexAttributeDescriptionCount = u32(attr_count),
		pVertexAttributeDescriptions = &attr_descs[0],
	}
	input_assembly := vk.PipelineInputAssemblyStateCreateInfo{
		sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
		topology = .TRIANGLE_LIST,
	}
	viewport_state := vk.PipelineViewportStateCreateInfo{
		sType = .PIPELINE_VIEWPORT_STATE_CREATE_INFO,
		viewportCount = 1,
		scissorCount = 1,
	}
	raster := vk.PipelineRasterizationStateCreateInfo{
		sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		polygonMode = .FILL,
		cullMode = pipe.cull_back ? {.BACK} : {},
		// Empirically COUNTER_CLOCKWISE matches GL cull_back for this
		// content (CLOCKWISE culled the ground; verified by screenshot
		// comparison in Phase 8.4).
		frontFace = .COUNTER_CLOCKWISE,
		lineWidth = 1,
		depthBiasEnable = b32(pipe.depth_bias != 0),
		depthBiasConstantFactor = pipe.depth_bias,
		depthBiasSlopeFactor = pipe.depth_bias,
	}
	multisample := vk.PipelineMultisampleStateCreateInfo{
		sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = {vk_sample_flag(pipe.shadow_pass ? 1 : st.msaa)},
	}
	depth_stencil := vk.PipelineDepthStencilStateCreateInfo{
		sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
		depthTestEnable = b32(pipe.depth_test),
		depthWriteEnable = b32(pipe.depth_test && !pipe.depth_write_disable),
		depthCompareOp = pipe.depth_lequal ? .LESS_OR_EQUAL : .LESS,
	}
	blend_attachment := vk.PipelineColorBlendAttachmentState{
		blendEnable = b32(pipe.blend),
		srcColorBlendFactor = .SRC_ALPHA,
		dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA,
		colorBlendOp = .ADD,
		srcAlphaBlendFactor = .ONE,
		dstAlphaBlendFactor = .ZERO,
		alphaBlendOp = .ADD,
		colorWriteMask = pipe.no_color_write ? {} : {.R, .G, .B, .A},
	}
	// Shadow render pass has no color attachments.
	blend_state := vk.PipelineColorBlendStateCreateInfo{
		sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		attachmentCount = pipe.shadow_pass ? 0 : 1,
		pAttachments = pipe.shadow_pass ? nil : &blend_attachment,
	}
	dynamic_states := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dynamic_state := vk.PipelineDynamicStateCreateInfo{
		sType = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = 2,
		pDynamicStates = &dynamic_states[0],
	}
	info := vk.GraphicsPipelineCreateInfo{
		sType = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount = 2,
		pStages = &stages[0],
		pVertexInputState = &vertex_input,
		pInputAssemblyState = &input_assembly,
		pViewportState = &viewport_state,
		pRasterizationState = &raster,
		pMultisampleState = &multisample,
		pDepthStencilState = &depth_stencil,
		pColorBlendState = &blend_state,
		pDynamicState = &dynamic_state,
		layout = st.pipeline_layout,
		renderPass = pipe.shadow_pass ? st.shadow_render_pass : st.render_pass,
		subpass = 0,
	}
	pipe_handle: vk.Pipeline
	if !vk_check(vk.CreateGraphicsPipelines(st.device, 0, 1, &info, nil, &pipe_handle), "vkCreateGraphicsPipelines") {
		return 0
	}
	entry := Vk_Pipeline{
		pipe = pipe_handle,
		program_id = pipe.program.id,
		stride = pipe.stride,
		depth_test = pipe.depth_test,
		blend = pipe.blend,
		cull_back = pipe.cull_back,
		depth_write_disable = pipe.depth_write_disable,
		depth_lequal = pipe.depth_lequal,
		no_color_write = pipe.no_color_write,
		shadow_pass = pipe.shadow_pass,
		depth_bias = pipe.depth_bias,
		attr_count = attr_count,
	}
	for j in 0 ..< attr_count { entry.attrs[j] = pipe.attrs[j] }
	append(&st.pipelines, entry)
	pipe.vao = u32(len(st.pipelines) - 1)
	return pipe_handle
}

@(private)
vk_draw :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture) {
	vk_draw_range(dev, pipe, vbuf, ibuf, 0, index_count, tex)
}

@(private)
vk_draw_range :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_offset, index_count: int, tex: ^Texture) {
	st := vk_state(dev)
	if !st.frame_open || index_count <= 0 { return }
	if int(vbuf.id) >= len(st.buffers) { return }
	vb := st.buffers[vbuf.id].buf
	if vb == 0 { return }
	pipeline := vk_get_pipeline(st, pipe)
	if pipeline == 0 { return }
	vk.CmdBindPipeline(st.cmd, .GRAPHICS, pipeline)

	tex_id := st.white_tex
	if tex != nil && tex.id != 0 { tex_id = tex.id }
	if int(tex_id) < len(st.textures) && st.textures[tex_id].set != 0 {
		set := st.textures[tex_id].set
		vk.CmdBindDescriptorSets(st.cmd, .GRAPHICS, st.pipeline_layout, 0, 1, &set, 0, nil)
	}
	// Frame set (lighting UBO + shadow map) for this frame slot; the
	// slot's fence was waited in begin_frame, so rewriting its UBO is
	// safe. Offscreen mode always uses slot 0.
	if st.frame_dirty {
		mem_pkg.copy(st.frame_ubo_ptr[st.frame_index], &st.frame_uniforms,
			size_of(Frame_Uniforms))
		st.frame_dirty = false
	}
	frame_set := st.frame_set[st.frame_index]
	vk.CmdBindDescriptorSets(st.cmd, .GRAPHICS, st.pipeline_layout, 1, 1, &frame_set, 0, nil)
	if int(pipe.program.id) < len(st.programs) {
		push := st.programs[pipe.program.id].push
		vk.CmdPushConstants(st.cmd, st.pipeline_layout, {.VERTEX, .FRAGMENT}, 0, 128, &push)
	}
	offset: vk.DeviceSize = 0
	vk.CmdBindVertexBuffers(st.cmd, 0, 1, &vb, &offset)
	if ibuf.id != 0 && int(ibuf.id) < len(st.buffers) && st.buffers[ibuf.id].buf != 0 {
		vk.CmdBindIndexBuffer(st.cmd, st.buffers[ibuf.id].buf, 0, .UINT32)
		vk.CmdDrawIndexed(st.cmd, u32(index_count), 1, u32(index_offset), 0, 0)
	} else {
		vk.CmdDraw(st.cmd, u32(index_count), 1, u32(index_offset), 0)
	}
}

// -------------------------------------------------------------- uniforms ----
// Per-draw names map into push constants; frame state goes via UBO.
// (the GL backend would also no-op unknown names via location -1).

@(private)
vk_program :: proc(dev: ^Device, prog: Program) -> ^Vk_Program {
	st := vk_state(dev)
	if prog.id == 0 || int(prog.id) >= len(st.programs) { return nil }
	return &st.programs[prog.id]
}

@(private)
vk_uniform_mat4 :: proc(dev: ^Device, prog: Program, name: cstring, m: ^[16]f32) {
	if string(name) != "u_mvp" { return }
	if p := vk_program(dev, prog); p != nil { p.push.mvp = m^ }
}

@(private)
vk_uniform_i32 :: proc(dev: ^Device, prog: Program, name: cstring, v: i32) {
	// Legacy flag names map into the packed flags float.
	p := vk_program(dev, prog)
	if p == nil { return }
	flags := int(p.push.mat_emis_flags.w + 0.5)
	switch string(name) {
	case "u_use_tex": flags = v != 0 ? flags | 1 : flags &~ 1
	case "u_alpha_test": flags = v != 0 ? flags | 2 : flags &~ 2
	case "u_lit": flags = v != 0 ? flags | 4 : flags &~ 4
	}
	p.push.mat_emis_flags.w = f32(flags)
}

@(private)
vk_uniform_vec4 :: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32) {
	p := vk_program(dev, prog)
	if p == nil { return }
	switch string(name) {
	case "u_model_pos_yaw": p.push.model_pos_yaw = v
	case "u_mat_amb": p.push.mat_amb = v
	case "u_mat_emis_flags": p.push.mat_emis_flags = v
	case "u_mat_spec": p.push.mat_spec = v
	}
}
@(private)
vk_uniform_vec3 :: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32) {}
@(private)
vk_uniform_f32 :: proc(dev: ^Device, prog: Program, name: cstring, v: f32) {}

// Windowed capture: record a copy of the acquired swapchain image into a
// staging buffer after the render pass, then submit+present as usual and
// wait the slot fence before mapping. Finishes the frame (the following
// end_frame is a no-op). Converts BGRA swapchains to RGBA.
@(private)
vk_capture_windowed :: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool) {
	st := vk_state(dev)
	if !st.frame_open {
		fmt.eprintf("[rhi/vulkan] capture with no open frame\n")
		return nil, 0, 0, false
	}
	if !st.capture_supported {
		fmt.eprintf("[rhi/vulkan] swapchain lacks TRANSFER_SRC, capture unsupported\n")
		vk_flush_frame(dev)
		return nil, 0, 0, false
	}
	w, h = st.swap_w, st.swap_h
	zeros := make([]byte, w * h * 4)
	defer delete(zeros)
	staging, staging_mem, sok := vk_make_host_buffer(st, {.TRANSFER_DST}, zeros)
	if !sok {
		vk_flush_frame(dev)
		return nil, 0, 0, false
	}
	defer {
		vk.DestroyBuffer(st.device, staging, nil)
		vk.FreeMemory(st.device, staging_mem, nil)
	}
	if st.pass_open {
		vk.CmdEndRenderPass(st.cmd)
		st.pass_open = false
	}
	img := st.swap_images[st.image_index]
	barrier := vk.ImageMemoryBarrier{
		sType = .IMAGE_MEMORY_BARRIER,
		srcAccessMask = {.COLOR_ATTACHMENT_WRITE},
		dstAccessMask = {.TRANSFER_READ},
		oldLayout = .PRESENT_SRC_KHR,
		newLayout = .TRANSFER_SRC_OPTIMAL,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image = img,
		subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
	}
	vk.CmdPipelineBarrier(st.cmd, {.COLOR_ATTACHMENT_OUTPUT}, {.TRANSFER},
		{}, 0, nil, 0, nil, 1, &barrier)
	region := vk.BufferImageCopy{
		imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
		imageExtent = {u32(w), u32(h), 1},
	}
	vk.CmdCopyImageToBuffer(st.cmd, img, .TRANSFER_SRC_OPTIMAL, staging, 1, &region)
	barrier.srcAccessMask = {.TRANSFER_READ}
	barrier.dstAccessMask = {}
	barrier.oldLayout = .TRANSFER_SRC_OPTIMAL
	barrier.newLayout = .PRESENT_SRC_KHR
	vk.CmdPipelineBarrier(st.cmd, {.TRANSFER}, {.BOTTOM_OF_PIPE},
		{}, 0, nil, 0, nil, 1, &barrier)
	vk_submit_and_present(st, &staging)
	src: rawptr
	if !vk_check(vk.MapMemory(st.device, staging_mem, 0, vk.DeviceSize(w * h * 4),
		{}, &src), "vkMapMemory(capture)") {
		return nil, 0, 0, false
	}
	pixels = make([]u8, w * h * 4)
	mem_pkg.copy(raw_data(pixels), src, w * h * 4)
	vk.UnmapMemory(st.device, staging_mem)
	if st.surface_format.format == .B8G8R8A8_UNORM ||
	   st.surface_format.format == .B8G8R8A8_SRGB {
		for i := 0; i < len(pixels); i += 4 {
			pixels[i], pixels[i + 2] = pixels[i + 2], pixels[i]
		}
	}
	return pixels, w, h, true
}

// Copy the offscreen color target to CPU memory (RGBA8, row 0 = top of the
// image as stored, which is the GL NDC +Y edge thanks to the shader Y-flip). Flushes any open frame first. Caller owns the returned slice.
// Not in the vtable; exists for screenshot parity and tests.
vk_readback :: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool) {
	st := vk_state(dev)
	if st == nil { return nil, 0, 0, false }
	if st.surface != 0 { return vk_capture_windowed(dev) }
	vk_flush_frame(dev)
	if st.framebuffer == 0 { return nil, 0, 0, false }
	w, h = st.target_w, st.target_h
	zeros := make([]byte, w * h * 4)
	defer delete(zeros)
	staging, staging_mem, sok := vk_make_host_buffer(st, {.TRANSFER_DST}, zeros)
	if !sok { return nil, 0, 0, false }
	defer {
		vk.DestroyBuffer(st.device, staging, nil)
		vk.FreeMemory(st.device, staging_mem, nil)
	}
	up := Vk_Upload{staging = staging, img = st.color_img, w = w, h = h}
	copied := vk_one_time_submit(st, proc(st: ^Vk_State, cmd: vk.CommandBuffer, user: rawptr) {
		up := (^Vk_Upload)(user)
		barrier := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER,
			srcAccessMask = {.SHADER_READ},
			dstAccessMask = {.TRANSFER_READ},
			oldLayout = .SHADER_READ_ONLY_OPTIMAL,
			newLayout = .TRANSFER_SRC_OPTIMAL,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			image = up.img,
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		vk.CmdPipelineBarrier(cmd, {.FRAGMENT_SHADER}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &barrier)
		region := vk.BufferImageCopy{
			imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {u32(up.w), u32(up.h), 1},
		}
		vk.CmdCopyImageToBuffer(cmd, up.img, .TRANSFER_SRC_OPTIMAL, up.staging, 1, &region)
		barrier.srcAccessMask = {.TRANSFER_READ}
		barrier.dstAccessMask = {.SHADER_READ}
		barrier.oldLayout = .TRANSFER_SRC_OPTIMAL
		barrier.newLayout = .SHADER_READ_ONLY_OPTIMAL
		vk.CmdPipelineBarrier(cmd, {.TRANSFER}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &barrier)
	}, &up)
	if !copied { return nil, 0, 0, false }
	src: rawptr
	if !vk_check(vk.MapMemory(st.device, staging_mem, 0, vk.DeviceSize(w * h * 4), {}, &src), "vkMapMemory(readback)") {
		return nil, 0, 0, false
	}
	pixels = make([]u8, w * h * 4)
	mem_pkg.copy(raw_data(pixels), src, w * h * 4)
	vk.UnmapMemory(st.device, staging_mem)
	return pixels, w, h, true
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
		for t in st.textures[1:] {
			if t.view != 0 { vk.DestroyImageView(st.device, t.view, nil) }
			if t.img != 0 { vk.DestroyImage(st.device, t.img, nil) }
			if t.mem != 0 { vk.FreeMemory(st.device, t.mem, nil) }
		}
		for p in st.programs[1:] {
			if p.vs != 0 { vk.DestroyShaderModule(st.device, p.vs, nil) }
			if p.fs != 0 { vk.DestroyShaderModule(st.device, p.fs, nil) }
		}
		if st.framebuffer != 0 { vk.DestroyFramebuffer(st.device, st.framebuffer, nil) }
		if st.color_view != 0 { vk.DestroyImageView(st.device, st.color_view, nil) }
		if st.color_img != 0 { vk.DestroyImage(st.device, st.color_img, nil) }
		if st.color_mem != 0 { vk.FreeMemory(st.device, st.color_mem, nil) }
		if st.msaa_view != 0 { vk.DestroyImageView(st.device, st.msaa_view, nil) }
		if st.msaa_img != 0 { vk.DestroyImage(st.device, st.msaa_img, nil) }
		if st.msaa_mem != 0 { vk.FreeMemory(st.device, st.msaa_mem, nil) }
		if st.depth_view != 0 { vk.DestroyImageView(st.device, st.depth_view, nil) }
		if st.depth_img != 0 { vk.DestroyImage(st.device, st.depth_img, nil) }
		if st.depth_mem != 0 { vk.FreeMemory(st.device, st.depth_mem, nil) }
		if st.shadow_fb != 0 { vk.DestroyFramebuffer(st.device, st.shadow_fb, nil) }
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
vk_free_state :: proc(st: ^Vk_State) {
	if st.lib != nil { dynlib.unload_library(st.lib) }
	delete(st.buffers)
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
	delete(st.render_finished)
	free(st)
}
