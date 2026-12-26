// Vulkan windowed swapchain creation, recreation, and teardown.
package rhi

import vk "vendor:vulkan"
import "core:fmt"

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
	diag(fmt.tprintf("vk_create_swapchain: caps extent=%dx%d min=%dx%d max=%dx%d transform=%v alpha=%v usage=%v images=%d..%d", caps.currentExtent.width, caps.currentExtent.height, caps.minImageExtent.width, caps.minImageExtent.height, caps.maxImageExtent.width, caps.maxImageExtent.height, caps.currentTransform, caps.supportedCompositeAlpha, caps.supportedUsageFlags, caps.minImageCount, caps.maxImageCount))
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
		compositeAlpha = .OPAQUE in caps.supportedCompositeAlpha ? {.OPAQUE} :
			.INHERIT in caps.supportedCompositeAlpha ? {.INHERIT} :
			.PRE_MULTIPLIED in caps.supportedCompositeAlpha ? {.PRE_MULTIPLIED} : {.POST_MULTIPLIED},
		presentMode = st.present_mode,
		clipped = true,
		oldSwapchain = st.swapchain,
	}
	diag(fmt.tprintf("vk_create_swapchain: creating %dx%d count=%d format=%v present=%v", extent.width, extent.height, image_count, st.surface_format.format, st.present_mode))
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
	diag(fmt.tprintf("vk_create_swapchain: done %dx%d %d images", st.swap_w, st.swap_h, count))
	fmt.printf("[rhi/vulkan] swapchain %dx%d, %d images\n", st.swap_w, st.swap_h, count)
	return true
}

