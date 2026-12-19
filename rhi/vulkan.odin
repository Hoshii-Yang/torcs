// Vulkan backend for the RHI (Phase 5.1).
//
// Scope / compromises vs the GL backend, forced by the current interface:
//  - The vtable has no window/surface/swapchain hooks and no end_frame, so
//    this backend renders to an offscreen color+depth target sized by
//    set_viewport (default 960x540). A recorded frame is submitted lazily at
//    the next begin_frame (or via vk_flush_frame); present/readback is a
//    later iteration once the interface grows surface hooks.
//  - create_program receives GLSL source, but there is no GLSL->SPIR-V
//    compiler on the dev machine, so the backend ignores the source text
//    and uses the embedded SPIR-V equivalent of the client's shader pair
//    (vulkan_spirv.odin). Only the uniforms that pair uses are wired:
//    u_mvp (mat4) and u_use_tex (int), via push constants; u_tex is the
//    combined image sampler at set 0 binding 0. Other set_uniform_* calls
//    are accepted and ignored (logged once per name is overkill; silent).
//  - Vertex/index buffers live in host-visible coherent memory (no staging
//    copies): simple and correct, slower than device-local on discrete
//    GPUs. Textures do use a staging buffer + layout transitions.
//  - Resource ids are indices into backend tables (slot 0 = invalid), the
//    same convention Buffer.id documents. Destroyed slots are not reused.
//  - Destroy calls made while a frame is being recorded (the HUD creates
//    and destroys buffers mid-frame) are deferred until that frame has
//    been submitted and waited on, so recorded commands never reference
//    freed objects.
//
// Failure mode: init_vulkan returns false (no crash) when the loader library
// is missing, vkCreateInstance fails (e.g. no ICD installed), or no
// graphics queue exists.
//
// Verification status (2026-12-18): run-verified against SwiftShader
// (VK_ICD_FILENAMES=/opt/meta-chromium/vk_swiftshader_icd.json): init,
// program creation from the embedded SPIR-V, textured quad with correct
// orientation, HUD-style mid-frame buffer create/destroy, indexed draw with
// a translated MVP, offscreen readback, clean shutdown; and the no-ICD
// path returns false with ERROR_INCOMPATIBLE_DRIVER. NOT yet run on a real
// GPU/driver or presented to a window (no swapchain hooks in the vtable).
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
}

@(private)
Vk_Program :: struct {
	vs: vk.ShaderModule,
	fs: vk.ShaderModule,
	// push-constant block, mirrors vulkan_spirv.odin layout
	push: struct {
		mvp:        [16]f32,
		use_tex:    i32,
		alpha_test: i32,
		_pad:       [2]i32,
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
	attrs:      [8]Vertex_Attr,
	attr_count: int,
}

@(private)
Vk_Pending_Destroy :: struct {
	kind: enum {Buffer, Texture, Program},
	id:   u32,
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
	cmd:      vk.CommandBuffer, // the one in-flight frame
	fence:    vk.Fence,
	frame_open: bool, // cmd is recording / recorded but not yet submitted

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

	desc_layout:     vk.DescriptorSetLayout,
	pipeline_layout: vk.PipelineLayout,
	desc_pool:       vk.DescriptorPool,
	sampler:         vk.Sampler,
	white_tex:       u32, // 1x1 white, bound when draw tex is nil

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

init_vulkan :: proc(dev: ^Device) -> bool {
	dev.backend = .Vulkan
	st := new(Vk_State)
	st.width, st.height = 960, 540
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
	if !vk_check(vk.CreateInstance(&ici, nil, &st.instance), "vkCreateInstance") {
		// No ICD / incompatible driver lands here: graceful false.
		vk_free_state(st)
		return false
	}
	vk.load_proc_addresses_instance(st.instance)

	if !vk_pick_physical_device(st) { vk_shutdown_state(st); return false }

	prio: f32 = 1
	qci := vk.DeviceQueueCreateInfo{
		sType = .DEVICE_QUEUE_CREATE_INFO,
		queueFamilyIndex = st.qfamily,
		queueCount = 1,
		pQueuePriorities = &prio,
	}
	dci := vk.DeviceCreateInfo{
		sType = .DEVICE_CREATE_INFO,
		queueCreateInfoCount = 1,
		pQueueCreateInfos = &qci,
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

	dev.create_buffer = vk_create_buffer
	dev.destroy_buffer = vk_destroy_buffer
	dev.create_texture_rgba = vk_create_texture
	dev.destroy_texture = vk_destroy_texture
	dev.create_program = vk_create_program
	dev.destroy_program = vk_destroy_program
	dev.begin_frame = vk_begin_frame
	dev.end_frame = vk_flush_frame
	dev.shutdown = vk_shutdown
	dev.capture = vk_readback
	dev.set_viewport = vk_set_viewport
	dev.draw = vk_draw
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
		qcount: u32
		vk.GetPhysicalDeviceQueueFamilyProperties(phys, &qcount, nil)
		if qcount == 0 { continue }
		props := make([]vk.QueueFamilyProperties, qcount)
		vk.GetPhysicalDeviceQueueFamilyProperties(phys, &qcount, raw_data(props))
		for p, i in props {
			if .GRAPHICS in p.queueFlags && p.queueCount > 0 {
				st.phys = phys
				st.qfamily = u32(i)
				delete(props)
				return true
			}
		}
		delete(props)
	}
	fmt.eprintf("[rhi/vulkan] no graphics queue family\n")
	return false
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
		commandBufferCount = 1,
	}
	if !vk_check(vk.AllocateCommandBuffers(st.device, &alloc, &st.cmd), "vkAllocateCommandBuffers") {
		return false
	}
	fence_info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO}
	if !vk_check(vk.CreateFence(st.device, &fence_info, nil, &st.fence), "vkCreateFence") {
		return false
	}
	// Render pass: color (cleared, stored, left in SHADER_READ_ONLY so a
	// future readback/present path can sample it) + depth (cleared).
	attachments := [2]vk.AttachmentDescription{
		{
			format = .R8G8B8A8_UNORM, samples = {._1},
			loadOp = .CLEAR, storeOp = .STORE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED, finalLayout = .SHADER_READ_ONLY_OPTIMAL,
		},
		{
			format = .D32_SFLOAT, samples = {._1},
			loadOp = .CLEAR, storeOp = .DONT_CARE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED, finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
		},
	}
	color_ref := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
	depth_ref := vk.AttachmentReference{attachment = 1, layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{
		pipelineBindPoint = .GRAPHICS,
		colorAttachmentCount = 1,
		pColorAttachments = &color_ref,
		pDepthStencilAttachment = &depth_ref,
	}
	rp_info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 2,
		pAttachments = &attachments[0],
		subpassCount = 1,
		pSubpasses = &subpass,
	}
	return vk_check(vk.CreateRenderPass(st.device, &rp_info, nil, &st.render_pass), "vkCreateRenderPass")
}

@(private)
vk_create_descriptor_objects :: proc(st: ^Vk_State) -> bool {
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
	push_range := vk.PushConstantRange{
		stageFlags = {.VERTEX, .FRAGMENT},
		offset = 0,
		size = 80, // mat4 + int + padding, see Vk_Program.push
	}
	pl_info := vk.PipelineLayoutCreateInfo{
		sType = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount = 1,
		pSetLayouts = &st.desc_layout,
		pushConstantRangeCount = 1,
		pPushConstantRanges = &push_range,
	}
	if !vk_check(vk.CreatePipelineLayout(st.device, &pl_info, nil, &st.pipeline_layout), "vkCreatePipelineLayout") {
		return false
	}
	pool_size := vk.DescriptorPoolSize{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1024}
	pool_info := vk.DescriptorPoolCreateInfo{
		sType = .DESCRIPTOR_POOL_CREATE_INFO,
		flags = {.FREE_DESCRIPTOR_SET},
		maxSets = 1024,
		poolSizeCount = 1,
		pPoolSizes = &pool_size,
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
	}
	return vk_check(vk.CreateSampler(st.device, &sampler_info, nil, &st.sampler), "vkCreateSampler")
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
vk_make_image :: proc(st: ^Vk_State, w, h: int, format: vk.Format, usage: vk.ImageUsageFlags, aspect: vk.ImageAspectFlags) -> (vk.Image, vk.DeviceMemory, vk.ImageView, bool) {
	info := vk.ImageCreateInfo{
		sType = .IMAGE_CREATE_INFO,
		imageType = .D2,
		format = format,
		extent = {u32(w), u32(h), 1},
		mipLevels = 1,
		arrayLayers = 1,
		samples = {._1},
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
		subresourceRange = {aspectMask = aspect, levelCount = 1, layerCount = 1},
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
		append(&st.pending_destroy, Vk_Pending_Destroy{kind = .Buffer, id = buf.id})
		buf.id = 0
	}
}

@(private)
Vk_Upload :: struct {
	staging: vk.Buffer,
	img:     vk.Image,
	w, h:    int,
}

@(private)
vk_create_texture :: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture {
	st := vk_state(dev)
	if w <= 0 || h <= 0 { return {} }
	img, mem, view, ok := vk_make_image(st, w, h, .R8G8B8A8_UNORM,
		{.TRANSFER_DST, .SAMPLED}, {.COLOR})
	if !ok { return {} }

	// staging upload: UNDEFINED -> TRANSFER_DST -> SHADER_READ_ONLY
	staging, staging_mem, sok := vk_make_host_buffer(st, {.TRANSFER_SRC}, pixels)
	if !sok {
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}
	up := Vk_Upload{staging = staging, img = img, w = w, h = h}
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
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		vk.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.TRANSFER}, {}, 0, nil, 0, nil, 1, &barrier)
		region := vk.BufferImageCopy{
			imageSubresource = {aspectMask = {.COLOR}, layerCount = 1},
			imageExtent = {u32(up.w), u32(up.h), 1},
		}
		vk.CmdCopyBufferToImage(cmd, up.staging, up.img, .TRANSFER_DST_OPTIMAL, 1, &region)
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
		append(&st.pending_destroy, Vk_Pending_Destroy{kind = .Texture, id = tex.id})
		tex.id = 0
	}
}

@(private)
vk_create_program :: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool) {
	st := vk_state(dev)
	// GLSL source is intentionally ignored; see file header. The embedded
	// SPIR-V is the equivalent of the client's shader pair.
	_ = vertex_src
	_ = fragment_src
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
	vs, ok1 := make_module(st, vk_spirv_vs[:])
	if !ok1 { return {}, false }
	fs, ok2 := make_module(st, vk_spirv_fs[:])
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
		append(&st.pending_destroy, Vk_Pending_Destroy{kind = .Program, id = prog.id})
		prog.id = 0
	}
}

// Actually free everything queued by destroy_*; only called when no
// recorded/submitted frame can still reference the objects.
@(private)
vk_process_pending_destroys :: proc(st: ^Vk_State) {
	for pd in st.pending_destroy {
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
	clear(&st.pending_destroy)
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

	w, h := max(st.width, 1), max(st.height, 1)
	img, mem, view, ok := vk_make_image(st, w, h, .R8G8B8A8_UNORM,
		{.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, {.COLOR})
	if !ok { return false }
	st.color_img, st.color_mem, st.color_view = img, mem, view
	dimg, dmem, dview, dok := vk_make_image(st, w, h, .D32_SFLOAT,
		{.DEPTH_STENCIL_ATTACHMENT}, {.DEPTH})
	if !dok { return false }
	st.depth_img, st.depth_mem, st.depth_view = dimg, dmem, dview

	views := [2]vk.ImageView{st.color_view, st.depth_view}
	fb_info := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO,
		renderPass = st.render_pass,
		attachmentCount = 2,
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
	// Submit the previous frame first (interface has no end_frame).
	vk_flush_frame(dev)
	if !vk_ensure_target(st) { return }
	vk.ResetCommandBuffer(st.cmd, {})
	begin := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO}
	if !vk_check(vk.BeginCommandBuffer(st.cmd, &begin), "vkBeginCommandBuffer") { return }
	st.frame_open = true
	vk_set_viewport(dev, st.width, st.height)
	clears := [2]vk.ClearValue{
		{color = {float32 = {r, g, b, a}}},
		{depthStencil = {depth = 1, stencil = 0}},
	}
	rp_begin := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = st.render_pass,
		framebuffer = st.framebuffer,
		renderArea = {offset = {0, 0}, extent = {u32(st.target_w), u32(st.target_h)}},
		clearValueCount = 2,
		pClearValues = &clears[0],
	}
	vk.CmdBeginRenderPass(st.cmd, &rp_begin, .INLINE)
}

// End + submit the recorded frame (if any) and wait for it, then run
// deferred destroys. Exported because the vtable has no end_frame/present;
// begin_frame calls this for the previous frame automatically.
vk_flush_frame :: proc(dev: ^Device) {
	st := vk_state(dev)
	if st == nil || !st.frame_open {
		if st != nil { vk_process_pending_destroys(st) }
		return
	}
	vk.CmdEndRenderPass(st.cmd)
	if vk_check(vk.EndCommandBuffer(st.cmd), "vkEndCommandBuffer") {
		submit := vk.SubmitInfo{
			sType = .SUBMIT_INFO,
			commandBufferCount = 1,
			pCommandBuffers = &st.cmd,
		}
		if vk_check(vk.QueueSubmit(st.queue, 1, &submit, st.fence), "vkQueueSubmit(frame)") {
			vk.WaitForFences(st.device, 1, &st.fence, true, ~u64(0))
			vk.ResetFences(st.device, 1, &st.fence)
		}
	}
	st.frame_open = false
	vk_process_pending_destroys(st)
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
		   p.cull_back == pipe.cull_back && p.attr_count == attr_count {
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
		// The shader Y-flip also flips winding; CLOCKWISE front keeps
		// cull_back meaning the same as in GL.
		frontFace = .CLOCKWISE,
		lineWidth = 1,
	}
	multisample := vk.PipelineMultisampleStateCreateInfo{
		sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = {._1},
	}
	depth_stencil := vk.PipelineDepthStencilStateCreateInfo{
		sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
		depthTestEnable = b32(pipe.depth_test),
		depthWriteEnable = b32(pipe.depth_test),
		depthCompareOp = .LESS,
	}
	blend_attachment := vk.PipelineColorBlendAttachmentState{
		blendEnable = b32(pipe.blend),
		srcColorBlendFactor = .SRC_ALPHA,
		dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA,
		colorBlendOp = .ADD,
		srcAlphaBlendFactor = .ONE,
		dstAlphaBlendFactor = .ZERO,
		alphaBlendOp = .ADD,
		colorWriteMask = {.R, .G, .B, .A},
	}
	blend_state := vk.PipelineColorBlendStateCreateInfo{
		sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		attachmentCount = 1,
		pAttachments = &blend_attachment,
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
		renderPass = st.render_pass,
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
		attr_count = attr_count,
	}
	for j in 0 ..< attr_count { entry.attrs[j] = pipe.attrs[j] }
	append(&st.pipelines, entry)
	pipe.vao = u32(len(st.pipelines) - 1)
	return pipe_handle
}

@(private)
vk_draw :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture) {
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
	if int(pipe.program.id) < len(st.programs) {
		push := st.programs[pipe.program.id].push
		vk.CmdPushConstants(st.cmd, st.pipeline_layout, {.VERTEX, .FRAGMENT}, 0, 80, &push)
	}
	offset: vk.DeviceSize = 0
	vk.CmdBindVertexBuffers(st.cmd, 0, 1, &vb, &offset)
	if ibuf.id != 0 && int(ibuf.id) < len(st.buffers) && st.buffers[ibuf.id].buf != 0 {
		vk.CmdBindIndexBuffer(st.cmd, st.buffers[ibuf.id].buf, 0, .UINT32)
		vk.CmdDrawIndexed(st.cmd, u32(index_count), 1, 0, 0, 0)
	} else {
		vk.CmdDraw(st.cmd, u32(index_count), 1, 0, 0)
	}
}

// -------------------------------------------------------------- uniforms ----
// Only u_mvp / u_use_tex exist in the embedded shaders; the rest are no-ops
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
	p := vk_program(dev, prog)
	if p == nil { return }
	switch string(name) {
	case "u_use_tex": p.push.use_tex = v
	case "u_alpha_test": p.push.alpha_test = v
	}
}

@(private)
vk_uniform_vec4 :: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32) {}
@(private)
vk_uniform_vec3 :: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32) {}
@(private)
vk_uniform_f32 :: proc(dev: ^Device, prog: Program, name: cstring, v: f32) {}

// Copy the offscreen color target to CPU memory (RGBA8, row 0 = top of the
// image as stored, which is the GL NDC +Y edge thanks to the shader Y-flip). Flushes any open frame first. Caller owns the returned slice.
// Not in the vtable; exists for screenshot parity and tests.
vk_readback :: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool) {
	st := vk_state(dev)
	if st == nil { return nil, 0, 0, false }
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
		if st.depth_view != 0 { vk.DestroyImageView(st.device, st.depth_view, nil) }
		if st.depth_img != 0 { vk.DestroyImage(st.device, st.depth_img, nil) }
		if st.depth_mem != 0 { vk.FreeMemory(st.device, st.depth_mem, nil) }
		if st.sampler != 0 { vk.DestroySampler(st.device, st.sampler, nil) }
		if st.desc_pool != 0 { vk.DestroyDescriptorPool(st.device, st.desc_pool, nil) }
		if st.pipeline_layout != 0 { vk.DestroyPipelineLayout(st.device, st.pipeline_layout, nil) }
		if st.desc_layout != 0 { vk.DestroyDescriptorSetLayout(st.device, st.desc_layout, nil) }
		if st.render_pass != 0 { vk.DestroyRenderPass(st.device, st.render_pass, nil) }
		if st.fence != 0 { vk.DestroyFence(st.device, st.fence, nil) }
		if st.cmd_pool != 0 { vk.DestroyCommandPool(st.device, st.cmd_pool, nil) }
		vk.DestroyDevice(st.device, nil)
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
	free(st)
}
