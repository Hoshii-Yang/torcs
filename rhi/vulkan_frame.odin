// Vulkan frame lifecycle: begin_frame, shadow/main passes, submit and present.
package rhi

import vk "vendor:vulkan"
import "core:fmt"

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
	diag("begin_frame_windowed: wait fence")
	vk.WaitForFences(st.device, 1, &frame.fence, true, ~u64(0))
	vk_process_pending_destroys(st, st.frame_index)
	diag("begin_frame_windowed: acquire")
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
	diag(fmt.tprintf("begin_frame_windowed: acquired image %d, cmd begin ok", st.image_index))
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
	diag("begin_shadow_pass: begun")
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
	diag("begin_main_pass: render pass begun")
}

// ---------------------------------------------------------- color RT pass ----

// Generic color render-target pass. Ends an open shadow pass first.
// clear=false uses the LOAD render pass (atlas cell amortization).
@(private)
vk_begin_rt_pass :: proc(dev: ^Device, tex: ^Texture, clear: bool, r, g, b, a: f32) {
	st := vk_state(dev)
	if !st.frame_open || tex == nil || tex.id == 0 { return }
	if int(tex.id) >= len(st.textures) { return }
	vt := st.textures[tex.id]
	if !vt.is_rt { return }
	if st.pass_open {
		vk.CmdEndRenderPass(st.cmd)
		st.pass_open = false
	}
	rp := clear ? st.rt_render_pass_clear : st.rt_render_pass_load
	fb := clear ? vt.fb_clear : vt.fb_load
	if rp == 0 || fb == 0 { return }
	clears := [2]vk.ClearValue{
		{color = {float32 = {r, g, b, a}}},
		{depthStencil = {depth = 1, stencil = 0}},
	}
	rp_begin := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = rp,
		framebuffer = fb,
		renderArea = {offset = {0, 0}, extent = {u32(vt.w), u32(vt.h)}},
		clearValueCount = 2,
		pClearValues = &clears[0],
	}
	vk.CmdBeginRenderPass(st.cmd, &rp_begin, .INLINE)
	viewport := vk.Viewport{x = 0, y = 0, width = f32(vt.w), height = f32(vt.h),
		minDepth = 0, maxDepth = 1}
	vk.CmdSetViewport(st.cmd, 0, 1, &viewport)
	scissor := vk.Rect2D{offset = {0, 0}, extent = {u32(vt.w), u32(vt.h)}}
	vk.CmdSetScissor(st.cmd, 0, 1, &scissor)
	st.pass_open = true
}

@(private)
vk_end_rt_pass :: proc(dev: ^Device) {
	st := vk_state(dev)
	if st == nil { return }
	if st.pass_open {
		vk.CmdEndRenderPass(st.cmd)
		st.pass_open = false
	}
}

// Viewport+scissor sub-rect for atlas cells. y is top-origin, which is
// Vulkan's native framebuffer convention (no flip needed).
@(private)
vk_set_viewport_rect :: proc(dev: ^Device, x, y, w, h: int) {
	st := vk_state(dev)
	if st == nil || !st.frame_open || w <= 0 || h <= 0 { return }
	viewport := vk.Viewport{x = f32(x), y = f32(y), width = f32(w), height = f32(h),
		minDepth = 0, maxDepth = 1}
	vk.CmdSetViewport(st.cmd, 0, 1, &viewport)
	scissor := vk.Rect2D{offset = {i32(x), i32(y)}, extent = {u32(w), u32(h)}}
	vk.CmdSetScissor(st.cmd, 0, 1, &scissor)
}

@(private)
vk_image_barrier_level :: proc(cmd: vk.CommandBuffer, img: vk.Image,
	level: u32, old_layout, new_layout: vk.ImageLayout,
	src_stage, dst_stage: vk.PipelineStageFlags,
	src_access, dst_access: vk.AccessFlags) {
	barrier := vk.ImageMemoryBarrier{
		sType = .IMAGE_MEMORY_BARRIER,
		srcAccessMask = src_access,
		dstAccessMask = dst_access,
		oldLayout = old_layout,
		newLayout = new_layout,
		srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
		image = img,
		subresourceRange = {aspectMask = {.COLOR}, baseMipLevel = level,
			levelCount = 1, layerCount = 1},
	}
	vk.CmdPipelineBarrier(cmd, src_stage, dst_stage, {}, 0, nil, 0, nil, 1, &barrier)
}

// Mip chain for a RT texture, recorded after end_rt_pass in the current
// command buffer. Level 0 starts in SHADER_READ_ONLY_OPTIMAL (RT pass
// finalLayout) and every level starts SHADER_READ_ONLY from creation;
// each level is blitted from the previous one and left SHADER_READ_ONLY.
@(private)
vk_generate_mips :: proc(dev: ^Device, tex: ^Texture) {
	st := vk_state(dev)
	if st == nil || tex == nil || tex.id == 0 { return }
	if int(tex.id) >= len(st.textures) { return }
	t := st.textures[tex.id]
	if !t.is_rt || t.mip_levels <= 1 { return }
	if !st.frame_open { return }
	levels := t.mip_levels
	// Source scope: wait for color attachment writes (the RT pass) and any
	// prior fragment/transfer activity before starting the blit chain.
	src_stage: vk.PipelineStageFlags = {.COLOR_ATTACHMENT_OUTPUT, .FRAGMENT_SHADER, .TRANSFER}
	src_access: vk.AccessFlags = {.COLOR_ATTACHMENT_WRITE, .SHADER_READ,
		.TRANSFER_WRITE, .TRANSFER_READ}
	mip_w, mip_h := t.w, t.h
	for level in 1 ..< levels {
		prev := u32(level - 1)
		cur := u32(level)
		// level-1: SHADER_READ_ONLY -> TRANSFER_SRC
		vk_image_barrier_level(st.cmd, t.img, prev,
			.SHADER_READ_ONLY_OPTIMAL, .TRANSFER_SRC_OPTIMAL,
			src_stage, {.TRANSFER}, src_access, {.TRANSFER_READ})
		// level i: SHADER_READ_ONLY -> TRANSFER_DST
		vk_image_barrier_level(st.cmd, t.img, cur,
			.SHADER_READ_ONLY_OPTIMAL, .TRANSFER_DST_OPTIMAL,
			src_stage, {.TRANSFER}, src_access, {.TRANSFER_WRITE})
		next_w := max(mip_w / 2, 1)
		next_h := max(mip_h / 2, 1)
		blit := vk.ImageBlit{
			srcSubresource = {aspectMask = {.COLOR}, mipLevel = prev, layerCount = 1},
			srcOffsets = {{0, 0, 0}, {i32(mip_w), i32(mip_h), 1}},
			dstSubresource = {aspectMask = {.COLOR}, mipLevel = cur, layerCount = 1},
			dstOffsets = {{0, 0, 0}, {i32(next_w), i32(next_h), 1}},
		}
		vk.CmdBlitImage(st.cmd, t.img, .TRANSFER_SRC_OPTIMAL,
			t.img, .TRANSFER_DST_OPTIMAL, 1, &blit, .LINEAR)
		// level-1: TRANSFER_SRC -> SHADER_READ_ONLY
		vk_image_barrier_level(st.cmd, t.img, prev,
			.TRANSFER_SRC_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL,
			{.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_READ}, {.SHADER_READ})
		// level i: TRANSFER_DST -> SHADER_READ_ONLY (also makes the next
		// iteration start from SHADER_READ_ONLY and readies the last level).
		vk_image_barrier_level(st.cmd, t.img, cur,
			.TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL,
			{.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		mip_w, mip_h = next_w, next_h
	}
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
	diag("submit: EndCommandBuffer")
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
	diag("submit: QueueSubmit")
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
		diag("submit: QueuePresentKHR")
		res := vk.QueuePresentKHR(st.queue, &present)
		diag(fmt.tprintf("submit: present result %v", res))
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

