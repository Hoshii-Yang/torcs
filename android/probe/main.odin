/*
T-Odin-RCS Android probe (iteration 1): NativeActivity + Vulkan clear screen.

Proves the Android path end to end without touching client/rhi/sim:
  Odin -target:linux_arm64 -subtarget:android -> libtorcsprobe.so
  ANativeActivity (core:sys/android/native_app_glue, org.odin_lang.OdinActivity)
  VK_KHR_android_surface swapchain, render-pass clear, FIFO present.
Clear colour cycles over time; touching the screen shifts the hue.
Logs go to logcat under the tag "TorcsProbe".

Build/package: android/build_apk.sh (see docs/ANDROID_REPORT.md).
*/
package main

import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import "core:strings"
import "core:sys/android"
import glue "core:sys/android/native_app_glue"
import "core:time"
import vk "vendor:vulkan"

// Link the system Vulkan loader (libvulkan.so, API 24+). Everything else is
// loaded through vkGetInstanceProcAddr, same as rhi/vulkan_init.odin.
foreign import vulkan_lib "system:vulkan"

foreign vulkan_lib {
	vkGetInstanceProcAddr :: proc "system" (instance: vk.Instance, name: cstring) -> vk.ProcVoidFunction ---
}

State :: struct {
	// Vulkan core (created once, on first INIT_WINDOW)
	instance:     vk.Instance,
	phys:         vk.PhysicalDevice,
	device:       vk.Device,
	queue:        vk.Queue,
	queue_family: u32,
	cmd_pool:     vk.CommandPool,
	cmd:          vk.CommandBuffer,
	image_avail:  vk.Semaphore,
	render_done:  vk.Semaphore,
	in_flight:    vk.Fence,

	// Per-window (recreated on INIT_WINDOW / resize / OUT_OF_DATE)
	surface:      vk.SurfaceKHR,
	swapchain:    vk.SwapchainKHR,
	format:       vk.Format,
	extent:       vk.Extent2D,
	images:       []vk.Image,
	views:        []vk.ImageView,
	render_pass:  vk.RenderPass,
	framebuffers: []vk.Framebuffer,
	need_recreate: bool,

	frame:        u64,
	hue_offset:   f32,
	fps_start:    time.Tick,
	fps_frames:   u64,
}

main :: proc() {
	context.logger = log.create_console_logger(ident = "TorcsProbe")
	fmt.println("T-Odin-RCS android probe starting, args:", os.args)

	if greeting, err := os.read_entire_file("/android_asset/hello.txt", context.allocator); err == nil {
		log.infof("assets/hello.txt says %q", strings.trim_space(string(greeting)))
		delete(greeting)
	} else {
		log.warnf("could not read assets/hello.txt: %v", err)
	}

	state: State
	app := glue.app()
	app.userData = &state
	app.onAppCmd = on_app_cmd
	app.onInputEvent = on_input_event

	for app.destroyRequested == 0 {
		timeout: i32 = state.swapchain != {} ? 0 : -1
		source: ^glue.android_poll_source
		if android.ALooper_pollOnce(timeout, nil, nil, (^rawptr)(&source)) >= 0 && source != nil {
			source.process(app, source)
		}
		if state.swapchain != {} {
			if state.need_recreate {
				recreate_swapchain(&state, app.window)
			} else {
				draw_frame(&state)
			}
		}
	}
	destroy_window(&state)
	log.info("probe main returns")
}

on_app_cmd :: proc(app: ^glue.android_app, cmd: i32) {
	state := (^State)(app.userData)
	switch cmd {
	case glue.APP_CMD_INIT_WINDOW:
		log.infof("INIT_WINDOW %dx%d", android.ANativeWindow_getWidth(app.window), android.ANativeWindow_getHeight(app.window))
		if !init_window(state, app.window) {
			log.error("init_window failed")
		}
	case glue.APP_CMD_TERM_WINDOW:
		log.info("TERM_WINDOW")
		destroy_window(state)
	case glue.APP_CMD_WINDOW_RESIZED, glue.APP_CMD_WINDOW_REDRAW_NEEDED, glue.APP_CMD_CONFIG_CHANGED:
		if state.swapchain != {} {
			state.need_recreate = true
		}
	case glue.APP_CMD_DESTROY:
		log.info("DESTROY")
	}
}

on_input_event :: proc(app: ^glue.android_app, event: ^android.AInputEvent) -> i32 {
	if android.AInputEvent_getType(event) != .MOTION || app.window == nil {
		return 0
	}
	#partial switch android.AMotionEvent_getAction(event).action {
	case .DOWN, .MOVE:
		width := f32(android.ANativeWindow_getWidth(app.window))
		state := (^State)(app.userData)
		state.hue_offset = clamp(android.AMotionEvent_getX(event, 0) / width, 0, 1) * math.TAU
	}
	return 1
}

check :: proc(res: vk.Result, what: string) -> bool {
	if res != .SUCCESS {
		log.errorf("%s failed: %v", what, res)
		return false
	}
	return true
}

init_window :: proc(s: ^State, window: ^android.ANativeWindow) -> bool {
	sci := vk.AndroidSurfaceCreateInfoKHR{
		sType = .ANDROID_SURFACE_CREATE_INFO_KHR,
		window = window,
	}
	// Order: instance -> surface -> device (device pick needs present check).
	if s.instance == nil {
		if !init_instance_only(s) {
			return false
		}
	}
	if !check(vk.CreateAndroidSurfaceKHR(s.instance, &sci, nil, &s.surface), "vkCreateAndroidSurfaceKHR") {
		return false
	}
	if s.device == nil {
		if !init_device(s) {
			return false
		}
	}
	return create_swapchain(s, window)
}

init_instance_only :: proc(s: ^State) -> bool {
	vk.load_proc_addresses_global(rawptr(vkGetInstanceProcAddr))
	if vk.CreateInstance == nil {
		log.error("vkCreateInstance not found in libvulkan.so")
		return false
	}
	if vk.EnumerateInstanceVersion != nil {
		ver: u32
		if vk.EnumerateInstanceVersion(&ver) == .SUCCESS {
			log.infof("Vulkan instance version %d.%d.%d", ver >> 22, (ver >> 12) & 0x3ff, ver & 0xfff)
		}
	}
	app_info := vk.ApplicationInfo{
		sType = .APPLICATION_INFO,
		pApplicationName = "T-Odin-RCS Probe",
		applicationVersion = vk.MAKE_VERSION(0, 1, 0),
		pEngineName = "T-Odin-RCS",
		engineVersion = vk.MAKE_VERSION(0, 1, 0),
		apiVersion = vk.API_VERSION_1_0,
	}
	exts := [?]cstring{vk.KHR_SURFACE_EXTENSION_NAME, vk.KHR_ANDROID_SURFACE_EXTENSION_NAME}
	ici := vk.InstanceCreateInfo{
		sType = .INSTANCE_CREATE_INFO,
		pApplicationInfo = &app_info,
		enabledExtensionCount = u32(len(exts)),
		ppEnabledExtensionNames = raw_data(exts[:]),
	}
	if !check(vk.CreateInstance(&ici, nil, &s.instance), "vkCreateInstance") {
		return false
	}
	vk.load_proc_addresses_instance(s.instance)
	return true
}

init_device :: proc(s: ^State) -> bool {
	count: u32
	if !check(vk.EnumeratePhysicalDevices(s.instance, &count, nil), "vkEnumeratePhysicalDevices") || count == 0 {
		log.error("no Vulkan physical devices")
		return false
	}
	devices := make([]vk.PhysicalDevice, count)
	defer delete(devices)
	vk.EnumeratePhysicalDevices(s.instance, &count, raw_data(devices))

	for phys in devices {
		qcount: u32
		vk.GetPhysicalDeviceQueueFamilyProperties(phys, &qcount, nil)
		props := make([]vk.QueueFamilyProperties, qcount)
		vk.GetPhysicalDeviceQueueFamilyProperties(phys, &qcount, raw_data(props))
		for p, i in props {
			if .GRAPHICS not_in p.queueFlags {
				continue
			}
			supported: b32
			vk.GetPhysicalDeviceSurfaceSupportKHR(phys, u32(i), s.surface, &supported)
			if supported {
				s.phys = phys
				s.queue_family = u32(i)
				break
			}
		}
		delete(props)
		if s.phys != nil {
			break
		}
	}
	if s.phys == nil {
		log.error("no graphics+present queue family")
		return false
	}
	dev_props: vk.PhysicalDeviceProperties
	vk.GetPhysicalDeviceProperties(s.phys, &dev_props)
	log.infof("GPU: %s (api %d.%d.%d, queue family %d)",
		cstring(raw_data(dev_props.deviceName[:])),
		dev_props.apiVersion >> 22, (dev_props.apiVersion >> 12) & 0x3ff, dev_props.apiVersion & 0xfff,
		s.queue_family)

	priority: f32 = 1.0
	qci := vk.DeviceQueueCreateInfo{
		sType = .DEVICE_QUEUE_CREATE_INFO,
		queueFamilyIndex = s.queue_family,
		queueCount = 1,
		pQueuePriorities = &priority,
	}
	dev_exts := [?]cstring{vk.KHR_SWAPCHAIN_EXTENSION_NAME}
	dci := vk.DeviceCreateInfo{
		sType = .DEVICE_CREATE_INFO,
		queueCreateInfoCount = 1,
		pQueueCreateInfos = &qci,
		enabledExtensionCount = u32(len(dev_exts)),
		ppEnabledExtensionNames = raw_data(dev_exts[:]),
	}
	if !check(vk.CreateDevice(s.phys, &dci, nil, &s.device), "vkCreateDevice") {
		return false
	}
	vk.load_proc_addresses_device(s.device)
	vk.GetDeviceQueue(s.device, s.queue_family, 0, &s.queue)

	pool_info := vk.CommandPoolCreateInfo{
		sType = .COMMAND_POOL_CREATE_INFO,
		flags = {.RESET_COMMAND_BUFFER},
		queueFamilyIndex = s.queue_family,
	}
	if !check(vk.CreateCommandPool(s.device, &pool_info, nil, &s.cmd_pool), "vkCreateCommandPool") {
		return false
	}
	alloc_info := vk.CommandBufferAllocateInfo{
		sType = .COMMAND_BUFFER_ALLOCATE_INFO,
		commandPool = s.cmd_pool,
		level = .PRIMARY,
		commandBufferCount = 1,
	}
	if !check(vk.AllocateCommandBuffers(s.device, &alloc_info, &s.cmd), "vkAllocateCommandBuffers") {
		return false
	}
	sem_info := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	fence_info := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO, flags = {.SIGNALED}}
	if !check(vk.CreateSemaphore(s.device, &sem_info, nil, &s.image_avail), "vkCreateSemaphore") ||
	   !check(vk.CreateSemaphore(s.device, &sem_info, nil, &s.render_done), "vkCreateSemaphore") ||
	   !check(vk.CreateFence(s.device, &fence_info, nil, &s.in_flight), "vkCreateFence") {
		return false
	}
	return true
}

create_swapchain :: proc(s: ^State, window: ^android.ANativeWindow) -> bool {
	caps: vk.SurfaceCapabilitiesKHR
	if !check(vk.GetPhysicalDeviceSurfaceCapabilitiesKHR(s.phys, s.surface, &caps), "vkGetPhysicalDeviceSurfaceCapabilitiesKHR") {
		return false
	}

	fmt_count: u32
	vk.GetPhysicalDeviceSurfaceFormatsKHR(s.phys, s.surface, &fmt_count, nil)
	formats := make([]vk.SurfaceFormatKHR, fmt_count)
	defer delete(formats)
	vk.GetPhysicalDeviceSurfaceFormatsKHR(s.phys, s.surface, &fmt_count, raw_data(formats))
	chosen := formats[0]
	for f in formats {
		if (f.format == .B8G8R8A8_UNORM || f.format == .R8G8B8A8_UNORM) && f.colorSpace == .SRGB_NONLINEAR {
			chosen = f
			break
		}
	}
	s.format = chosen.format

	extent := caps.currentExtent
	if extent.width == 0xFFFF_FFFF {
		extent = {
			width = clamp(u32(android.ANativeWindow_getWidth(window)), caps.minImageExtent.width, caps.maxImageExtent.width),
			height = clamp(u32(android.ANativeWindow_getHeight(window)), caps.minImageExtent.height, caps.maxImageExtent.height),
		}
	}
	s.extent = extent

	image_count := caps.minImageCount + 1
	if caps.maxImageCount > 0 {
		image_count = min(image_count, caps.maxImageCount)
	}

	sci := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR,
		surface = s.surface,
		minImageCount = image_count,
		imageFormat = chosen.format,
		imageColorSpace = chosen.colorSpace,
		imageExtent = extent,
		imageArrayLayers = 1,
		imageUsage = {.COLOR_ATTACHMENT},
		imageSharingMode = .EXCLUSIVE,
		preTransform = caps.currentTransform,
		compositeAlpha = {.OPAQUE},
		presentMode = .FIFO,
		clipped = true,
	}
	if !check(vk.CreateSwapchainKHR(s.device, &sci, nil, &s.swapchain), "vkCreateSwapchainKHR") {
		return false
	}

	img_count: u32
	vk.GetSwapchainImagesKHR(s.device, s.swapchain, &img_count, nil)
	s.images = make([]vk.Image, img_count)
	vk.GetSwapchainImagesKHR(s.device, s.swapchain, &img_count, raw_data(s.images))

	attachment := vk.AttachmentDescription{
		format = s.format,
		samples = {._1},
		loadOp = .CLEAR,
		storeOp = .STORE,
		stencilLoadOp = .DONT_CARE,
		stencilStoreOp = .DONT_CARE,
		initialLayout = .UNDEFINED,
		finalLayout = .PRESENT_SRC_KHR,
	}
	color_ref := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
	subpass := vk.SubpassDescription{
		pipelineBindPoint = .GRAPHICS,
		colorAttachmentCount = 1,
		pColorAttachments = &color_ref,
	}
	rpci := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 1,
		pAttachments = &attachment,
		subpassCount = 1,
		pSubpasses = &subpass,
	}
	if !check(vk.CreateRenderPass(s.device, &rpci, nil, &s.render_pass), "vkCreateRenderPass") {
		return false
	}

	s.views = make([]vk.ImageView, img_count)
	s.framebuffers = make([]vk.Framebuffer, img_count)
	for i in 0 ..< int(img_count) {
		vci := vk.ImageViewCreateInfo{
			sType = .IMAGE_VIEW_CREATE_INFO,
			image = s.images[i],
			viewType = .D2,
			format = s.format,
			components = {.IDENTITY, .IDENTITY, .IDENTITY, .IDENTITY},
			subresourceRange = {aspectMask = {.COLOR}, levelCount = 1, layerCount = 1},
		}
		if !check(vk.CreateImageView(s.device, &vci, nil, &s.views[i]), "vkCreateImageView") {
			return false
		}
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = s.render_pass,
			attachmentCount = 1,
			pAttachments = &s.views[i],
			width = extent.width,
			height = extent.height,
			layers = 1,
		}
		if !check(vk.CreateFramebuffer(s.device, &fci, nil, &s.framebuffers[i]), "vkCreateFramebuffer") {
			return false
		}
	}
	log.infof("swapchain %dx%d format %v images %d", extent.width, extent.height, s.format, img_count)
	s.need_recreate = false
	return true
}

destroy_swapchain :: proc(s: ^State) {
	if s.device == nil {
		return
	}
	vk.DeviceWaitIdle(s.device)
	for fb in s.framebuffers {
		vk.DestroyFramebuffer(s.device, fb, nil)
	}
	for v in s.views {
		vk.DestroyImageView(s.device, v, nil)
	}
	if s.render_pass != {} {
		vk.DestroyRenderPass(s.device, s.render_pass, nil)
		s.render_pass = {}
	}
	if s.swapchain != {} {
		vk.DestroySwapchainKHR(s.device, s.swapchain, nil)
		s.swapchain = {}
	}
	delete(s.images)
	delete(s.views)
	delete(s.framebuffers)
	s.images = nil
	s.views = nil
	s.framebuffers = nil
}

recreate_swapchain :: proc(s: ^State, window: ^android.ANativeWindow) {
	if window == nil {
		s.need_recreate = false
		return
	}
	destroy_swapchain(s)
	if !create_swapchain(s, window) {
		log.error("swapchain recreate failed; will retry on next window event")
	}
}

destroy_window :: proc(s: ^State) {
	destroy_swapchain(s)
	if s.surface != {} && s.instance != nil {
		vk.DestroySurfaceKHR(s.instance, s.surface, nil)
		s.surface = {}
	}
}

draw_frame :: proc(s: ^State) {
	vk.WaitForFences(s.device, 1, &s.in_flight, true, max(u64))

	image_index: u32
	res := vk.AcquireNextImageKHR(s.device, s.swapchain, max(u64), s.image_avail, {}, &image_index)
	if res == .ERROR_OUT_OF_DATE_KHR {
		s.need_recreate = true
		return
	}
	if res != .SUCCESS && res != .SUBOPTIMAL_KHR {
		log.errorf("vkAcquireNextImageKHR: %v", res)
		return
	}
	vk.ResetFences(s.device, 1, &s.in_flight)
	vk.ResetCommandBuffer(s.cmd, {})

	begin := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
	vk.BeginCommandBuffer(s.cmd, &begin)

	// Animated clear colour so a human can see the loop is alive.
	t := f32(s.frame) * 0.01 + s.hue_offset
	clear := vk.ClearValue{color = {float32 = {
		0.5 + 0.5 * math.sin(t),
		0.5 + 0.5 * math.sin(t + 2.094),
		0.5 + 0.5 * math.sin(t + 4.189),
		1.0,
	}}}
	rp_begin := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = s.render_pass,
		framebuffer = s.framebuffers[image_index],
		renderArea = {extent = s.extent},
		clearValueCount = 1,
		pClearValues = &clear,
	}
	vk.CmdBeginRenderPass(s.cmd, &rp_begin, .INLINE)
	vk.CmdEndRenderPass(s.cmd)
	vk.EndCommandBuffer(s.cmd)

	wait_stage := vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
	submit := vk.SubmitInfo{
		sType = .SUBMIT_INFO,
		waitSemaphoreCount = 1,
		pWaitSemaphores = &s.image_avail,
		pWaitDstStageMask = &wait_stage,
		commandBufferCount = 1,
		pCommandBuffers = &s.cmd,
		signalSemaphoreCount = 1,
		pSignalSemaphores = &s.render_done,
	}
	if !check(vk.QueueSubmit(s.queue, 1, &submit, s.in_flight), "vkQueueSubmit") {
		return
	}
	present := vk.PresentInfoKHR{
		sType = .PRESENT_INFO_KHR,
		waitSemaphoreCount = 1,
		pWaitSemaphores = &s.render_done,
		swapchainCount = 1,
		pSwapchains = &s.swapchain,
		pImageIndices = &image_index,
	}
	res = vk.QueuePresentKHR(s.queue, &present)
	if res == .ERROR_OUT_OF_DATE_KHR || res == .SUBOPTIMAL_KHR {
		s.need_recreate = true
	} else if res != .SUCCESS {
		log.errorf("vkQueuePresentKHR: %v", res)
	}

	s.frame += 1
	s.fps_frames += 1
	if s.fps_frames >= 240 {
		elapsed := time.duration_seconds(time.tick_since(s.fps_start))
		if elapsed > 0 {
			log.infof("frame %d, %.1f fps", s.frame, f64(s.fps_frames) / elapsed)
		}
		s.fps_start = time.tick_now()
		s.fps_frames = 0
	}
}
