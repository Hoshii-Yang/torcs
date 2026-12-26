// Vulkan memory allocation, buffer/texture/shadow resources, and deferred destroys.
package rhi

import vk "vendor:vulkan"
import "core:fmt"
import mem_pkg "core:mem"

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
	id: u32
	if len(st.free_buffer_slots) > 0 {
		id = pop(&st.free_buffer_slots)
		st.buffers[id] = Vk_Buffer{buf = buf, mem = mem}
	} else {
		append(&st.buffers, Vk_Buffer{buf = buf, mem = mem})
		id = u32(len(st.buffers) - 1)
	}
	return Buffer{
		id = id,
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
	append(&st.textures, Vk_Texture{img = img, mem = mem, view = view})
	return Texture{id = u32(len(st.textures) - 1), width = size, height = size}
}

@(private)
Vk_Rt_Init :: struct {
	img:    vk.Image,
	levels: int,
}

// Generic RGBA8 color render target + D32 depth. Color is sampleable and
// starts in SHADER_READ_ONLY_OPTIMAL (all mip levels), with a descriptor
// set like vk_create_texture so draws can sample it. Depth is discarded
// between passes.
@(private)
vk_create_render_target :: proc(dev: ^Device, w, h, mip_levels: int) -> Texture {
	st := vk_state(dev)
	if w <= 0 || h <= 0 || mip_levels < 1 { return {} }
	max_levels := 1
	for dim := max(w, h); dim > 1; dim /= 2 { max_levels += 1 }
	levels := min(mip_levels, max_levels)
	if !vk_ensure_rt_render_passes(st) { return {} }

	img, mem, view, ok := vk_make_image(st, w, h, .R8G8B8A8_UNORM,
		{.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC, .TRANSFER_DST}, {.COLOR}, levels)
	if !ok { return {} }
	dimg, dmem, dview, dok := vk_make_image(st, w, h, .D32_SFLOAT,
		{.DEPTH_STENCIL_ATTACHMENT}, {.DEPTH})
	if !dok {
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}

	// Initial transition of every color level so the layout is sampleable
	// before the first pass (depth is transitioned by the render pass).
	ri := Vk_Rt_Init{img = img, levels = levels}
	transitioned := vk_one_time_submit(st, proc(st: ^Vk_State, cmd: vk.CommandBuffer, user: rawptr) {
		ri := (^Vk_Rt_Init)(user)
		barrier := vk.ImageMemoryBarrier{
			sType = .IMAGE_MEMORY_BARRIER,
			srcAccessMask = {},
			dstAccessMask = {.SHADER_READ},
			oldLayout = .UNDEFINED,
			newLayout = .SHADER_READ_ONLY_OPTIMAL,
			srcQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			dstQueueFamilyIndex = vk.QUEUE_FAMILY_IGNORED,
			image = ri.img,
			subresourceRange = {aspectMask = {.COLOR},
				levelCount = u32(ri.levels), layerCount = 1},
		}
		vk.CmdPipelineBarrier(cmd, {.TOP_OF_PIPE}, {.FRAGMENT_SHADER},
			{}, 0, nil, 0, nil, 1, &barrier)
	}, &ri)
	if !transitioned {
		vk.DestroyImageView(st.device, dview, nil)
		vk.DestroyImage(st.device, dimg, nil)
		vk.FreeMemory(st.device, dmem, nil)
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}

	// Clear and load framebuffers (same attachments, different render pass).
	views := [2]vk.ImageView{view, dview}
	rps := [2]vk.RenderPass{st.rt_render_pass_clear, st.rt_render_pass_load}
	fbs: [2]vk.Framebuffer
	fb_ok := true
	for rp, i in rps {
		fb_info := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = rp,
			attachmentCount = 2,
			pAttachments = &views[0],
			width = u32(w),
			height = u32(h),
			layers = 1,
		}
		if !vk_check(vk.CreateFramebuffer(st.device, &fb_info, nil, &fbs[i]),
			"vkCreateFramebuffer(rt)") {
			fb_ok = false
			break
		}
	}
	if !fb_ok {
		for fb in fbs { if fb != 0 { vk.DestroyFramebuffer(st.device, fb, nil) } }
		vk.DestroyImageView(st.device, dview, nil)
		vk.DestroyImage(st.device, dimg, nil)
		vk.FreeMemory(st.device, dmem, nil)
		vk.DestroyImageView(st.device, view, nil)
		vk.DestroyImage(st.device, img, nil)
		vk.FreeMemory(st.device, mem, nil)
		return {}
	}

	// Descriptor set so the RT can be sampled as a normal diffuse/set-0
	// texture (set 0 binding 0, same layout as vk_create_texture).
	set: vk.DescriptorSet
	alloc := vk.DescriptorSetAllocateInfo{
		sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool = st.desc_pool,
		descriptorSetCount = 1,
		pSetLayouts = &st.desc_layout,
	}
	if !vk_check(vk.AllocateDescriptorSets(st.device, &alloc, &set), "vkAllocateDescriptorSets(rt)") {
		for fb in fbs { if fb != 0 { vk.DestroyFramebuffer(st.device, fb, nil) } }
		vk.DestroyImageView(st.device, dview, nil)
		vk.DestroyImage(st.device, dimg, nil)
		vk.FreeMemory(st.device, dmem, nil)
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

	append(&st.textures, Vk_Texture{
		img = img, mem = mem, view = view, set = set,
		is_rt = true, mip_levels = levels, w = w, h = h,
		depth_img = dimg, depth_mem = dmem, depth_view = dview,
		fb_clear = fbs[0], fb_load = fbs[1],
	})
	return Texture{id = u32(len(st.textures) - 1), width = w, height = h}
}

// Phase 13: recreate diffuse sampler with anisotropy; existing
// descriptors keep the retired sampler until shutdown.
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
		vk_bind_shadow_view(st, st.textures[id].view, 1)
		st.shadow_bound_id = id
	}
}

@(private)
vk_set_env_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := vk_state(dev)
	id := tex != nil && tex.id != 0 ? tex.id : st.white_tex
	if id == st.env_bound_id || id == 0 { return }
	if int(id) < len(st.textures) && st.textures[id].view != 0 {
		vk_bind_env_view(st, st.textures[id].view)
		st.env_bound_id = id
	}
}

@(private)
vk_set_shadow_far_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := vk_state(dev)
	id := tex != nil && tex.id != 0 ? tex.id : st.default_shadow
	if id == st.shadow_far_bound_id || id == 0 { return }
	if int(id) < len(st.textures) && st.textures[id].view != 0 {
		vk_bind_shadow_view(st, st.textures[id].view, 2)
		st.shadow_far_bound_id = id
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
	case .Env_Convert: vs_code, fs_code = vk_spirv_env_convert_vs[:], vk_spirv_env_convert_fs[:]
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

// 0.2.0 shader hot reload: build a program from freshly compiled
// SPIR-V words (client runs glslang on the GLSL twins). Pipeline
// cache keys on program id, so the new id gets fresh pipelines;
// the old program is destroyed through the pending queue.
@(private)
vk_create_program_spirv :: proc(dev: ^Device, vs_words, fs_words: []u32) -> (Program, bool) {
	st := vk_state(dev)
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
	vs, ok1 := make_module(st, vs_words)
	if !ok1 { return {}, false }
	fs, ok2 := make_module(st, fs_words)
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
				append(&st.free_buffer_slots, pd.id)
			}
		case .Texture:
			if int(pd.id) < len(st.textures) {
				t := &st.textures[pd.id]
				if t.set != 0 {
					set := t.set
					vk.FreeDescriptorSets(st.device, st.desc_pool, 1, &set)
				}
				vk_destroy_texture_resources(st, t)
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

