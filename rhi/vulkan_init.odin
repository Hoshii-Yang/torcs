// Vulkan device, queue, descriptor, and render-pass initialization.
package rhi

import vk "vendor:vulkan"
import "core:dynlib"
import "core:fmt"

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
	// Phase 13: sampler anisotropy feature + MSAA clamp.
	feats: vk.PhysicalDeviceFeatures
	vk.GetPhysicalDeviceFeatures(st.phys, ([^]vk.PhysicalDeviceFeatures)(&feats))
	props: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(st.phys, ([^]vk.PhysicalDeviceProperties)(&props))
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
		vk_bind_shadow_view(st, st.textures[ds.id].view, 1)
		vk_bind_shadow_view(st, st.textures[ds.id].view, 2)
		st.shadow_bound_id = ds.id
		st.shadow_far_bound_id = ds.id
	}
	// Default env binding: 1x1 white (reflections strength 0 until a
	// session binds its baked env map).
	if wt.id != 0 {
		vk_bind_env_view(st, st.textures[wt.id].view)
		st.env_bound_id = wt.id
	}

	dev.create_buffer = vk_create_buffer
	dev.destroy_buffer = vk_destroy_buffer
	dev.create_texture_rgba = vk_create_texture
	dev.create_shadow_map = vk_create_shadow_map
	dev.destroy_texture = vk_destroy_texture
	dev.create_program = vk_create_program
	dev.create_program_kind = vk_create_program_kind
	dev.create_program_spirv = vk_create_program_spirv
	dev.destroy_program = vk_destroy_program
	dev.begin_frame = vk_begin_frame
	dev.begin_shadow_pass = vk_begin_shadow_pass
	dev.create_render_target = vk_create_render_target
	dev.begin_rt_pass = vk_begin_rt_pass
	dev.end_rt_pass = vk_end_rt_pass
	dev.set_viewport_rect = vk_set_viewport_rect
	dev.generate_mips = vk_generate_mips
	dev.begin_main_pass = vk_begin_main_pass
	dev.end_frame = vk_flush_frame
	dev.set_frame_uniforms = vk_set_frame_uniforms
	dev.set_shadow_texture = vk_set_shadow_texture
	dev.set_shadow_far_texture = vk_set_shadow_far_texture
	dev.set_env_texture = vk_set_env_texture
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
	// Phase 13 MSAA: 0 = MS colour (discarded), 1 = MS depth,
	// 2 = resolve target. Without MSAA: 0 = colour, 1 = depth.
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
	frame_bindings := [4]vk.DescriptorSetLayoutBinding{
		{binding = 0, descriptorType = .UNIFORM_BUFFER, descriptorCount = 1,
			stageFlags = {.VERTEX, .FRAGMENT}},
		{binding = 1, descriptorType = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1,
			stageFlags = {.FRAGMENT}},
		{binding = 2, descriptorType = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1,
			stageFlags = {.FRAGMENT}},
		{binding = 3, descriptorType = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1,
			stageFlags = {.FRAGMENT}},
	}
	frame_layout_info := vk.DescriptorSetLayoutCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 4,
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

// Generic color RT render passes (lazy-created on first create_render_target):
// color RGBA8 + depth D32, color ends in SHADER_READ_ONLY_OPTIMAL so it can
// be sampled, depth is discarded (CLEAR each pass). Two variants: clear
// (initial UNDEFINED, loadOp CLEAR) and load (initial SHADER_READ_ONLY,
// loadOp LOAD) for atlas amortization.
@(private)
vk_make_rt_render_pass :: proc(st: ^Vk_State, load_color: bool) -> (vk.RenderPass, bool) {
	attachments := [2]vk.AttachmentDescription{
		{
			format = .R8G8B8A8_UNORM, samples = {._1},
			loadOp = load_color ? .LOAD : .CLEAR,
			storeOp = .STORE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = load_color ? .SHADER_READ_ONLY_OPTIMAL : .UNDEFINED,
			finalLayout = .SHADER_READ_ONLY_OPTIMAL,
		},
		{
			format = .D32_SFLOAT, samples = {._1},
			loadOp = .CLEAR, storeOp = .DONT_CARE,
			stencilLoadOp = .DONT_CARE, stencilStoreOp = .DONT_CARE,
			initialLayout = .UNDEFINED,
			finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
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
	deps := [2]vk.SubpassDependency{
		{ // prior color/depth writes -> this pass's attachment writes
			srcSubpass = vk.SUBPASS_EXTERNAL, dstSubpass = 0,
			srcStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS},
			dstStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS},
			srcAccessMask = {.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE},
			dstAccessMask = {.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE},
		},
		{ // color writes -> later fragment sampling / mip blits
			srcSubpass = 0, dstSubpass = vk.SUBPASS_EXTERNAL,
			srcStageMask = {.COLOR_ATTACHMENT_OUTPUT},
			dstStageMask = {.FRAGMENT_SHADER},
			srcAccessMask = {.COLOR_ATTACHMENT_WRITE},
			dstAccessMask = {.SHADER_READ},
		},
	}
	rp_info := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 2,
		pAttachments = &attachments[0],
		subpassCount = 1,
		pSubpasses = &subpass,
		dependencyCount = 2,
		pDependencies = &deps[0],
	}
	rp: vk.RenderPass
	if !vk_check(vk.CreateRenderPass(st.device, &rp_info, nil, &rp), "vkCreateRenderPass(rt)") {
		return 0, false
	}
	return rp, true
}

@(private)
vk_ensure_rt_render_passes :: proc(st: ^Vk_State) -> bool {
	if st.rt_render_pass_clear == 0 {
		rp, ok := vk_make_rt_render_pass(st, false)
		if !ok { return false }
		st.rt_render_pass_clear = rp
	}
	if st.rt_render_pass_load == 0 {
		rp, ok := vk_make_rt_render_pass(st, true)
		if !ok { return false }
		st.rt_render_pass_load = rp
	}
	return true
}

// Bind a shadow texture view into both frame sets (binding 1). Only
// called when the bound id changes; the caller guarantees the previous
// frames using the old view have completed or the view outlives them
// (session resources are destroyed after a device-idle backend switch,
// and within a session the map never changes).
@(private)
vk_bind_shadow_view :: proc(st: ^Vk_State, view: vk.ImageView, binding: u32) {
	for slot in 0 ..< 2 {
		img_info := vk.DescriptorImageInfo{
			sampler = st.shadow_sampler,
			imageView = view,
			imageLayout = .SHADER_READ_ONLY_OPTIMAL,
		}
		write := vk.WriteDescriptorSet{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = st.frame_set[slot],
			dstBinding = binding,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &img_info,
		}
		vk.UpdateDescriptorSets(st.device, 1, &write, 0, nil)
	}
}

// Bind the baked env map view into both frame sets (binding 3), with
// the diffuse sampler (mip chain for roughness sampling).
@(private)
vk_bind_env_view :: proc(st: ^Vk_State, view: vk.ImageView) {
	for slot in 0 ..< 2 {
		img_info := vk.DescriptorImageInfo{
			sampler = st.sampler,
			imageView = view,
			imageLayout = .SHADER_READ_ONLY_OPTIMAL,
		}
		write := vk.WriteDescriptorSet{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = st.frame_set[slot],
			dstBinding = 3,
			descriptorCount = 1,
			descriptorType = .COMBINED_IMAGE_SAMPLER,
			pImageInfo = &img_info,
		}
		vk.UpdateDescriptorSets(st.device, 1, &write, 0, nil)
	}
}
