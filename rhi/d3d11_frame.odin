#+build windows
// Direct3D 11 frame passes, pipeline cache, draw, uniforms, and readback.
package rhi

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import mem_pkg "core:mem"

// ---------------------------------------------------------------- frame ----

@(private)
d3d_set_viewport :: proc(dev: ^Device, w, h: int) {
	st := d3d_state(dev)
	st.width, st.height = w, h
}

@(private)
d3d_begin_frame :: proc(dev: ^Device, r, g, b, a: f32) {
	st := d3d_state(dev)
	st.clear = {r, g, b, a}
	_ = d3d_ensure_target(st)
}

@(private)
d3d_begin_shadow_pass :: proc(dev: ^Device, shadow_tex: ^Texture) {
	st := d3d_state(dev)
	if shadow_tex == nil || shadow_tex.id == 0 ||
	   int(shadow_tex.id) >= len(st.textures) { return }
	tex := &st.textures[shadow_tex.id]
	if tex.dsv == nil { return }
	// Unbind the shadow SRV first (same resource as the depth target).
	nil_srv: ^d3d11.IShaderResourceView
	st.ctx.PSSetShaderResources(st.ctx, 1, 1, &nil_srv)
	st.ctx.PSSetShaderResources(st.ctx, 2, 1, &nil_srv)
	st.ctx.OMSetRenderTargets(st.ctx, 0, nil, tex.dsv)
	st.ctx.ClearDepthStencilView(st.ctx, tex.dsv, {.DEPTH}, 1, 0)
	viewport := d3d11.VIEWPORT{
		TopLeftX = 0, TopLeftY = 0,
		Width = f32(shadow_tex.width), Height = f32(shadow_tex.height),
		MinDepth = 0, MaxDepth = 1,
	}
	st.ctx.RSSetViewports(st.ctx, 1, &viewport)
}

@(private)
d3d_begin_main_pass :: proc(dev: ^Device) {
	st := d3d_state(dev)
	if !d3d_ensure_target(st) { return }
	rtv := st.rtv
	st.ctx.OMSetRenderTargets(st.ctx, 1, &rtv, st.dsv)
	st.ctx.ClearRenderTargetView(st.ctx, st.rtv, &st.clear)
	st.ctx.ClearDepthStencilView(st.ctx, st.dsv, {.DEPTH}, 1, 0)
	viewport := d3d11.VIEWPORT{
		TopLeftX = 0, TopLeftY = 0,
		Width = f32(st.target_w), Height = f32(st.target_h),
		MinDepth = 0, MaxDepth = 1,
	}
	st.ctx.RSSetViewports(st.ctx, 1, &viewport)
}

@(private)
d3d_set_frame_uniforms :: proc(dev: ^Device, fu: ^Frame_Uniforms) {
	st := d3d_state(dev)
	st.frame_uniforms = fu^
	st.frame_dirty = true
}

// Phase 13: recreate diffuse sampler with anisotropy (bound per draw).
@(private)
d3d_set_anisotropy :: proc(dev: ^Device, level: f32) {
	st := d3d_state(dev)
	desc := d3d11.SAMPLER_DESC{
		Filter = level > 1 ? .ANISOTROPIC : .MIN_MAG_MIP_LINEAR,
		AddressU = .WRAP, AddressV = .WRAP, AddressW = .WRAP,
		MaxAnisotropy = u32(clamp(level, 1, 16)),
		MaxLOD = 3.4028235e38,
	}
	new_sampler: ^d3d11.ISamplerState
	if d3d_check(st.device.CreateSamplerState(st.device, &desc, &new_sampler), "CreateSamplerState(aniso)") {
		d3d_release(st.sampler)
		st.sampler = new_sampler
	}
}

@(private)
d3d_set_shadow_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	st.shadow_tex_id = tex != nil ? tex.id : 0
}

@(private)
d3d_set_shadow_far_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	st.shadow_far_tex_id = tex != nil ? tex.id : 0
}

@(private)
d3d_set_env_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	st.env_tex_id = tex != nil ? tex.id : 0
}

// ----------------------------------------------------------------- draw ----

@(private)
d3d_attr_format :: proc(components: int) -> dxgi.FORMAT {
	switch components {
	case 1: return .R32_FLOAT
	case 2: return .R32G32_FLOAT
	case 3: return .R32G32B32_FLOAT
	case: return .R32G32B32A32_FLOAT
	}
}

@(private)
d3d_semantic :: proc(location: int) -> (cstring, u32) {
	switch location {
	case 0: return "POSITION", 0
	case 1: return "COLOR", 0
	case 2: return "TEXCOORD", 0
	case 3: return "NORMAL", 0
	case: return "TEXCOORD", u32(location - 2)
	}
}

@(private)
d3d_get_pipeline :: proc(st: ^D3D_State, pipe: ^Pipeline) -> ^D3D_Pipeline {
	attr_count := min(len(pipe.attrs), 8)
	for &p, i in st.pipelines {
		if i == 0 { continue }
		if p.program_id == pipe.program.id && p.stride == pipe.stride &&
		   p.depth_test == pipe.depth_test && p.blend_on == pipe.blend &&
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
				return &p
			}
		}
	}
	if int(pipe.program.id) >= len(st.programs) { return nil }
	prog := &st.programs[pipe.program.id]
	if prog.vs == nil { return nil }

	elems: [8]d3d11.INPUT_ELEMENT_DESC
	for j in 0 ..< attr_count {
		a := pipe.attrs[j]
		name, index := d3d_semantic(a.location)
		elems[j] = {
			SemanticName = name,
			SemanticIndex = index,
			Format = d3d_attr_format(a.components),
			InputSlot = 0,
			AlignedByteOffset = u32(a.offset),
			InputSlotClass = .VERTEX_DATA,
		}
	}
	entry := D3D_Pipeline{
		program_id = pipe.program.id,
		stride = pipe.stride,
		depth_test = pipe.depth_test,
		blend_on = pipe.blend,
		cull_back = pipe.cull_back,
		depth_write_disable = pipe.depth_write_disable,
		depth_lequal = pipe.depth_lequal,
		no_color_write = pipe.no_color_write,
		shadow_pass = pipe.shadow_pass,
		depth_bias = pipe.depth_bias,
		attr_count = attr_count,
	}
	for j in 0 ..< attr_count { entry.attrs[j] = pipe.attrs[j] }

	if !d3d_check(st.device.CreateInputLayout(st.device, &elems[0], u32(attr_count),
		raw_data(prog.vs_code), len(prog.vs_code), &entry.layout), "CreateInputLayout") {
		return nil
	}
	raster_desc := d3d11.RASTERIZER_DESC{
		FillMode = .SOLID,
		CullMode = pipe.cull_back ? .BACK : .NONE,
		FrontCounterClockwise = true, // match GL winding
		DepthClipEnable = true,
		DepthBias = i32(pipe.depth_bias),
		SlopeScaledDepthBias = pipe.depth_bias,
	}
	if !d3d_check(st.device.CreateRasterizerState(st.device, &raster_desc, &entry.raster), "CreateRasterizerState") {
		d3d_release(entry.layout); return nil
	}
	stencil_op := d3d11.DEPTH_STENCILOP_DESC{
		StencilFailOp = .KEEP, StencilDepthFailOp = .KEEP,
		StencilPassOp = .KEEP, StencilFunc = .ALWAYS,
	}
	depth_desc := d3d11.DEPTH_STENCIL_DESC{
		DepthEnable = d3d11.BOOL(pipe.depth_test),
		DepthWriteMask = (pipe.depth_test && !pipe.depth_write_disable) ? .ALL : .ZERO,
		DepthFunc = pipe.depth_lequal ? .LESS_EQUAL : .LESS,
		FrontFace = stencil_op,
		BackFace = stencil_op,
	}
	if !d3d_check(st.device.CreateDepthStencilState(st.device, &depth_desc, &entry.depth), "CreateDepthStencilState") {
		d3d_release(entry.layout); d3d_release(entry.raster); return nil
	}
	blend_desc: d3d11.BLEND_DESC
	blend_desc.RenderTarget[0] = {
		BlendEnable = d3d11.BOOL(pipe.blend),
		SrcBlend = .SRC_ALPHA,
		DestBlend = .INV_SRC_ALPHA,
		BlendOp = .ADD,
		SrcBlendAlpha = .ONE,
		DestBlendAlpha = .ZERO,
		BlendOpAlpha = .ADD,
		RenderTargetWriteMask = pipe.no_color_write ? 0 : 0x0F,
	}
	if !d3d_check(st.device.CreateBlendState(st.device, &blend_desc, &entry.blend), "CreateBlendState") {
		d3d_release(entry.layout); d3d_release(entry.raster); d3d_release(entry.depth)
		return nil
	}
	append(&st.pipelines, entry)
	pipe.vao = u32(len(st.pipelines) - 1)
	return &st.pipelines[len(st.pipelines) - 1]
}

@(private)
d3d_draw :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture) {
	d3d_draw_range(dev, pipe, vbuf, ibuf, 0, index_count, tex)
}

@(private)
d3d_draw_range :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_offset, index_count: int, tex: ^Texture) {
	st := d3d_state(dev)
	if index_count <= 0 { return }
	if int(vbuf.id) >= len(st.buffers) || st.buffers[vbuf.id].buf == nil { return }
	entry := d3d_get_pipeline(st, pipe)
	if entry == nil { return }
	prog := &st.programs[pipe.program.id]
	ctx := st.ctx

	ctx.IASetInputLayout(ctx, entry.layout)
	ctx.IASetPrimitiveTopology(ctx, .TRIANGLELIST)
	vb := st.buffers[vbuf.id].buf
	stride := u32(pipe.stride)
	offset: u32 = 0
	ctx.IASetVertexBuffers(ctx, 0, 1, &vb, &stride, &offset)
	ctx.RSSetState(ctx, entry.raster)
	ctx.OMSetDepthStencilState(ctx, entry.depth, 0)
	ctx.OMSetBlendState(ctx, entry.blend, nil, 0xFFFFFFFF)
	ctx.VSSetShader(ctx, prog.vs, nil, 0)
	ctx.PSSetShader(ctx, prog.ps, nil, 0)

	// Upload this program's uniforms into the shared dynamic cbuffer.
	mapped: d3d11.MAPPED_SUBRESOURCE
	if d3d_check(ctx.Map(ctx, cast(^d3d11.IResource)st.cbuffer, 0, .WRITE_DISCARD, {}, &mapped), "Map(cbuffer)") {
		mem_pkg.copy(mapped.pData, &prog.push, size_of(prog.push))
		ctx.Unmap(ctx, cast(^d3d11.IResource)st.cbuffer, 0)
	}
	cb := st.cbuffer
	ctx.VSSetConstantBuffers(ctx, 0, 1, &cb)
	ctx.PSSetConstantBuffers(ctx, 0, 1, &cb)
	if st.frame_dirty {
		mapped2: d3d11.MAPPED_SUBRESOURCE
		if d3d_check(ctx.Map(ctx, cast(^d3d11.IResource)st.frame_cbuffer, 0, .WRITE_DISCARD, {}, &mapped2), "Map(frame cbuffer)") {
			mem_pkg.copy(mapped2.pData, &st.frame_uniforms, size_of(Frame_Uniforms))
			ctx.Unmap(ctx, cast(^d3d11.IResource)st.frame_cbuffer, 0)
		}
		st.frame_dirty = false
	}
	frame_cb := st.frame_cbuffer
	ctx.VSSetConstantBuffers(ctx, 1, 1, &frame_cb)
	ctx.PSSetConstantBuffers(ctx, 1, 1, &frame_cb)

	tex_id := st.white_tex
	if tex != nil && tex.id != 0 { tex_id = tex.id }
	if int(tex_id) < len(st.textures) && st.textures[tex_id].srv != nil {
		srv := st.textures[tex_id].srv
		ctx.PSSetShaderResources(ctx, 0, 1, &srv)
	}
	sampler := st.sampler
	ctx.PSSetSamplers(ctx, 0, 1, &sampler)
	if st.shadow_tex_id != 0 && int(st.shadow_tex_id) < len(st.textures) &&
	   st.textures[st.shadow_tex_id].srv != nil && !pipe.shadow_pass {
		shadow_srv := st.textures[st.shadow_tex_id].srv
		ctx.PSSetShaderResources(ctx, 1, 1, &shadow_srv)
	}
	if st.shadow_far_tex_id != 0 && int(st.shadow_far_tex_id) < len(st.textures) &&
	   st.textures[st.shadow_far_tex_id].srv != nil && !pipe.shadow_pass {
		far_srv := st.textures[st.shadow_far_tex_id].srv
		ctx.PSSetShaderResources(ctx, 2, 1, &far_srv)
	}
	shadow_sampler := st.shadow_sampler
	ctx.PSSetSamplers(ctx, 1, 1, &shadow_sampler)
	ctx.PSSetSamplers(ctx, 2, 1, &shadow_sampler)
	env_id := st.env_tex_id != 0 ? st.env_tex_id : st.white_tex
	if int(env_id) < len(st.textures) && st.textures[env_id].srv != nil &&
	   !pipe.shadow_pass {
		env_srv := st.textures[env_id].srv
		ctx.PSSetShaderResources(ctx, 3, 1, &env_srv)
	}
	ctx.PSSetSamplers(ctx, 3, 1, &sampler)

	if ibuf.id != 0 && int(ibuf.id) < len(st.buffers) && st.buffers[ibuf.id].buf != nil {
		ctx.IASetIndexBuffer(ctx, st.buffers[ibuf.id].buf, .R32_UINT, 0)
		ctx.DrawIndexed(ctx, u32(index_count), u32(index_offset), 0)
	} else {
		ctx.Draw(ctx, u32(index_count), u32(index_offset))
	}
}

// -------------------------------------------------------------- uniforms ----

@(private)
d3d_program :: proc(dev: ^Device, prog: Program) -> ^D3D_Program {
	st := d3d_state(dev)
	if prog.id == 0 || int(prog.id) >= len(st.programs) { return nil }
	return &st.programs[prog.id]
}

@(private)
d3d_uniform_mat4 :: proc(dev: ^Device, prog: Program, name: cstring, m: ^[16]f32) {
	if string(name) != "u_mvp" { return }
	if p := d3d_program(dev, prog); p != nil { p.push.mvp = m^ }
}

@(private)
d3d_uniform_i32 :: proc(dev: ^Device, prog: Program, name: cstring, v: i32) {
	p := d3d_program(dev, prog)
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
d3d_uniform_vec4 :: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32) {
	p := d3d_program(dev, prog)
	if p == nil { return }
	switch string(name) {
	case "u_model_pos_yaw": p.push.model_pos_yaw = v
	case "u_mat_amb": p.push.mat_amb = v
	case "u_mat_emis_flags": p.push.mat_emis_flags = v
	case "u_mat_spec": p.push.mat_spec = v
	}
}
@(private)
d3d_uniform_vec3 :: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32) {}
@(private)
d3d_uniform_f32 :: proc(dev: ^Device, prog: Program, name: cstring, v: f32) {}

// Offscreen target: nothing to present yet (swapchain is a later
// iteration); end_frame exists so the client loop is backend-agnostic.
@(private)
d3d_end_frame :: proc(dev: ^Device) {}

// -------------------------------------------------------------- readback ----

// Copy the offscreen target to CPU memory (RGBA8, row 0 = top = GL NDC +Y
// edge, same convention as vk_readback). Caller owns the returned slice.
d3d11_readback :: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool) {
	st := d3d_state(dev)
	if st == nil || st.rt_tex == nil { return nil, 0, 0, false }
	w, h = st.target_w, st.target_h
	desc := d3d11.TEXTURE2D_DESC{
		Width = u32(w), Height = u32(h), MipLevels = 1, ArraySize = 1,
		Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage = .STAGING,
		CPUAccessFlags = {.READ},
	}
	staging: ^d3d11.ITexture2D
	if !d3d_check(st.device.CreateTexture2D(st.device, &desc, nil, &staging), "CreateTexture2D(staging)") {
		return nil, 0, 0, false
	}
	defer d3d_release(staging)
	st.ctx.CopyResource(st.ctx, cast(^d3d11.IResource)staging, cast(^d3d11.IResource)st.rt_tex)
	mapped: d3d11.MAPPED_SUBRESOURCE
	if !d3d_check(st.ctx.Map(st.ctx, cast(^d3d11.IResource)staging, 0, .READ, {}, &mapped), "Map(staging)") {
		return nil, 0, 0, false
	}
	defer st.ctx.Unmap(st.ctx, cast(^d3d11.IResource)staging, 0)
	pixels = make([]u8, w * h * 4)
	for y in 0 ..< h {
		src := ([^]byte)(mapped.pData)[y * int(mapped.RowPitch):][:w * 4]
		copy(pixels[y * w * 4:][:w * 4], src)
	}
	return pixels, w, h, true
}

