// Vulkan pipelines, draw commands, uniforms, and readback capture.
package rhi

import vk "vendor:vulkan"
import "core:fmt"
import mem_pkg "core:mem"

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
		   p.rt_pass == pipe.rt_pass &&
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
	if pipe.rt_pass && !vk_ensure_rt_render_passes(st) { return 0 }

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
		// Shadow depth and color RT passes always use 1 sample.
		rasterizationSamples = {vk_sample_flag(pipe.shadow_pass || pipe.rt_pass ? 1 : st.msaa)},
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
		renderPass = pipe.shadow_pass ? st.shadow_render_pass :
			(pipe.rt_pass ? st.rt_render_pass_clear : st.render_pass),
		subpass = 0,
	}
	diag(fmt.tprintf("vk_get_pipeline: creating prog=%d shadow=%v rt=%v blend=%v cull=%v depth=%v stride=%d", pipe.program.id, pipe.shadow_pass, pipe.rt_pass, pipe.blend, pipe.cull_back, pipe.depth_test, pipe.stride))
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
		rt_pass = pipe.rt_pass,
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
	// Never leave set 0 unbound (shadow maps have set=0; some drivers
	// crash sampling an unbound set): fall back to the white texture.
	if int(tex_id) >= len(st.textures) || st.textures[tex_id].set == 0 {
		tex_id = st.white_tex
	}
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
	if diag_enabled {
		diag(fmt.tprintf("draw: prog=%d tex=%d vbuf=%d ibuf=%d idx=%d+%d", pipe.program.id, tex_id, vbuf.id, ibuf.id, index_offset, index_count))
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

