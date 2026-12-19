#+build windows
// Direct3D 11 backend for the RHI (Phase 5.2). Windows only; other targets
// get d3d11_stub.odin.
//
// Same compromises as the Vulkan backend (see vulkan.odin header), forced by
// the current interface:
//  - No window/swapchain hooks in the vtable, so rendering goes to an
//    offscreen color+depth target sized by set_viewport (default 960x540).
//    d3d11_readback copies it to CPU memory. Present is a later iteration.
//  - create_program receives GLSL source; D3D11 cannot compile GLSL, so the
//    source text is ignored and the embedded HLSL equivalent of the
//    client's shader pair is compiled at runtime with D3DCompile
//    (d3dcompiler_47). Only u_mvp (mat4) / u_use_tex / u_alpha_test and
//    the u_tex texture are wired, via one constant buffer shared by VS/PS.
//    Clip z is remapped GL [-1,1] -> D3D [0,1] in the VS; no Y flip (D3D
//    NDC is Y-up like GL) and no uv flip (uv(0,0) reads upload row 0 in
//    both GL and D3D11).
//  - Textures have a single mip level (GL backend generates mips).
//  - Resource ids are indices into backend tables (slot 0 = invalid),
//    destroyed slots are not reused. Destroy = COM Release immediately;
//    the D3D11 runtime defers actual GPU-side destruction, so the HUD's
//    mid-frame create/destroy pattern is safe without a pending queue.
//
// Verification status (2026-12-18): cross-compiled from Linux with
// `odin build -target:windows_amd64` (see Phase 5 report); NOT run on
// Windows yet. First Windows run should exercise init + one textured frame
// + d3d11_readback before trusting it.
package rhi

import d3d11 "vendor:directx/d3d11"
import dxgi "vendor:directx/dxgi"
import d3dc "vendor:directx/d3d_compiler"
import "core:fmt"
import mem_pkg "core:mem"

@(private)
D3D_Buffer :: struct {
	buf: ^d3d11.IBuffer,
}

@(private)
D3D_Texture :: struct {
	tex: ^d3d11.ITexture2D,
	srv: ^d3d11.IShaderResourceView,
}

@(private)
D3D_Program :: struct {
	vs:       ^d3d11.IVertexShader,
	ps:       ^d3d11.IPixelShader,
	vs_code:  []byte, // kept for input-layout creation
	push: struct {
		mvp:        [16]f32,
		use_tex:    i32,
		alpha_test: i32,
		_pad:       [2]i32,
	},
}

@(private)
D3D_Pipeline :: struct {
	layout:     ^d3d11.IInputLayout,
	raster:     ^d3d11.IRasterizerState,
	depth:      ^d3d11.IDepthStencilState,
	blend:      ^d3d11.IBlendState,
	program_id: u32,
	stride:     int,
	depth_test: bool,
	blend_on:   bool,
	cull_back:  bool,
	attrs:      [8]Vertex_Attr,
	attr_count: int,
}

@(private)
D3D_State :: struct {
	device: ^d3d11.IDevice,
	ctx:    ^d3d11.IDeviceContext,

	width, height:     int, // requested via set_viewport
	target_w, target_h: int,
	rt_tex:  ^d3d11.ITexture2D,
	rtv:     ^d3d11.IRenderTargetView,
	ds_tex:  ^d3d11.ITexture2D,
	dsv:     ^d3d11.IDepthStencilView,

	sampler:   ^d3d11.ISamplerState,
	cbuffer:   ^d3d11.IBuffer, // dynamic, 80 bytes, shared VS/PS slot 0
	white_tex: u32,

	buffers:   [dynamic]D3D_Buffer,
	textures:  [dynamic]D3D_Texture,
	programs:  [dynamic]D3D_Program,
	pipelines: [dynamic]D3D_Pipeline,
}

@(private)
d3d_state :: proc(dev: ^Device) -> ^D3D_State {
	return (^D3D_State)(dev.impl)
}

@(private)
d3d_check :: proc(hr: d3d11.HRESULT, what: string) -> bool {
	if hr < 0 {
		fmt.eprintf("[rhi/d3d11] %s failed: HRESULT 0x%08x\n", what, u32(hr))
		return false
	}
	return true
}

@(private)
d3d_release :: proc(obj: ^$T) {
	if obj != nil {
		obj.Release(cast(^d3d11.IUnknown)obj)
	}
}

// HLSL equivalent of the client's GLSL pair. Semantic mapping must match
// d3d_semantic() below: location 0=POSITION, 1=COLOR, 2=TEXCOORD0.
@(private)
D3D_HLSL: string : `
cbuffer Push : register(b0) {
	float4x4 u_mvp;
	int u_use_tex;
	int u_alpha_test;
	int2 _pad;
};
Texture2D u_tex : register(t0);
SamplerState u_samp : register(s0);

struct VSIn {
	float3 pos   : POSITION;
	float3 color : COLOR;
	float2 uv    : TEXCOORD0;
};
struct VSOut {
	float4 pos   : SV_Position;
	float3 color : COLOR;
	float2 uv    : TEXCOORD0;
};

VSOut vs_main(VSIn i) {
	VSOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	clip.z = 0.5 * clip.z + 0.5 * clip.w; // GL [-1,1] -> D3D [0,1]
	o.pos = clip;
	o.color = i.color;
	o.uv = i.uv;
	return o;
}

float4 ps_main(VSOut i) : SV_Target {
	float3 c = i.color;
	float a = 1.0;
	if (u_use_tex != 0) {
		float4 t = u_tex.Sample(u_samp, i.uv);
		if (u_alpha_test != 0 && t.a < 0.5) discard;
		c *= t.rgb;
		a = t.a;
	}
	return float4(c, a);
}
`

// ---------------------------------------------------------------- init ----

init_d3d11 :: proc(dev: ^Device) -> bool {
	dev.backend = .D3D11
	st := new(D3D_State)
	st.width, st.height = 960, 540
	append(&st.buffers, D3D_Buffer{})
	append(&st.textures, D3D_Texture{})
	append(&st.programs, D3D_Program{})
	append(&st.pipelines, D3D_Pipeline{})

	levels := [?]d3d11.FEATURE_LEVEL{._11_1, ._11_0, ._10_1, ._10_0}
	fl: d3d11.FEATURE_LEVEL
	hr := d3d11.CreateDevice(nil, .HARDWARE, nil, {}, &levels[0], len(levels),
		d3d11.SDK_VERSION, &st.device, &fl, &st.ctx)
	if hr < 0 {
		// No hardware device (VM/remote): WARP software rasterizer.
		hr = d3d11.CreateDevice(nil, .WARP, nil, {}, &levels[0], len(levels),
			d3d11.SDK_VERSION, &st.device, &fl, &st.ctx)
	}
	if !d3d_check(hr, "D3D11CreateDevice") {
		d3d_free_state(st)
		return false
	}

	sampler_desc := d3d11.SAMPLER_DESC{
		Filter = .MIN_MAG_MIP_LINEAR,
		AddressU = .WRAP, AddressV = .WRAP, AddressW = .WRAP,
		MaxLOD = 3.4028235e38, // FLT_MAX
	}
	if !d3d_check(st.device.CreateSamplerState(st.device, &sampler_desc, &st.sampler), "CreateSamplerState") {
		d3d_shutdown_state(st); return false
	}
	cb_desc := d3d11.BUFFER_DESC{
		ByteWidth = 80,
		Usage = .DYNAMIC,
		BindFlags = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if !d3d_check(st.device.CreateBuffer(st.device, &cb_desc, nil, &st.cbuffer), "CreateBuffer(cbuffer)") {
		d3d_shutdown_state(st); return false
	}
	if !d3d_ensure_target(st) {
		d3d_shutdown_state(st); return false
	}

	dev.impl = st
	white := [4]u8{255, 255, 255, 255}
	st.white_tex = d3d_create_texture(dev, 1, 1, white[:]).id

	dev.create_buffer = d3d_create_buffer
	dev.destroy_buffer = d3d_destroy_buffer
	dev.create_texture_rgba = d3d_create_texture
	dev.destroy_texture = d3d_destroy_texture
	dev.create_program = d3d_create_program
	dev.destroy_program = d3d_destroy_program
	dev.begin_frame = d3d_begin_frame
	dev.end_frame = d3d_end_frame
	dev.shutdown = d3d11_shutdown
	dev.capture = d3d11_readback
	dev.set_viewport = d3d_set_viewport
	dev.draw = d3d_draw
	dev.set_uniform_mat4 = d3d_uniform_mat4
	dev.set_uniform_vec4 = d3d_uniform_vec4
	dev.set_uniform_vec3 = d3d_uniform_vec3
	dev.set_uniform_f32 = d3d_uniform_f32
	dev.set_uniform_i32 = d3d_uniform_i32
	return true
}

@(private)
d3d_ensure_target :: proc(st: ^D3D_State) -> bool {
	if st.rtv != nil && st.target_w == st.width && st.target_h == st.height {
		return true
	}
	d3d_release(st.rtv); st.rtv = nil
	d3d_release(st.rt_tex); st.rt_tex = nil
	d3d_release(st.dsv); st.dsv = nil
	d3d_release(st.ds_tex); st.ds_tex = nil
	w, h := u32(max(st.width, 1)), u32(max(st.height, 1))

	rt_desc := d3d11.TEXTURE2D_DESC{
		Width = w, Height = h, MipLevels = 1, ArraySize = 1,
		Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.RENDER_TARGET, .SHADER_RESOURCE},
	}
	if !d3d_check(st.device.CreateTexture2D(st.device, &rt_desc, nil, &st.rt_tex), "CreateTexture2D(rt)") {
		return false
	}
	if !d3d_check(st.device.CreateRenderTargetView(st.device,
		cast(^d3d11.IResource)st.rt_tex, nil, &st.rtv), "CreateRenderTargetView") {
		return false
	}
	ds_desc := d3d11.TEXTURE2D_DESC{
		Width = w, Height = h, MipLevels = 1, ArraySize = 1,
		Format = .D32_FLOAT,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.DEPTH_STENCIL},
	}
	if !d3d_check(st.device.CreateTexture2D(st.device, &ds_desc, nil, &st.ds_tex), "CreateTexture2D(ds)") {
		return false
	}
	if !d3d_check(st.device.CreateDepthStencilView(st.device,
		cast(^d3d11.IResource)st.ds_tex, nil, &st.dsv), "CreateDepthStencilView") {
		return false
	}
	st.target_w, st.target_h = int(w), int(h)
	return true
}

// ------------------------------------------------------------ resources ----

@(private)
d3d_create_buffer :: proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer {
	st := d3d_state(dev)
	desc := d3d11.BUFFER_DESC{
		ByteWidth = u32(max(len(data), 4)),
		Usage = len(data) > 0 ? .IMMUTABLE : .DEFAULT,
		BindFlags = kind == .Vertex ? {.VERTEX_BUFFER} : {.INDEX_BUFFER},
	}
	init: ^d3d11.SUBRESOURCE_DATA
	init_data: d3d11.SUBRESOURCE_DATA
	if len(data) > 0 {
		init_data = {pSysMem = raw_data(data)}
		init = &init_data
	}
	buf: ^d3d11.IBuffer
	if !d3d_check(st.device.CreateBuffer(st.device, &desc, init, &buf), "CreateBuffer") {
		return {}
	}
	append(&st.buffers, D3D_Buffer{buf = buf})
	return Buffer{
		id = u32(len(st.buffers) - 1),
		count = elem_size > 0 ? len(data) / elem_size : 0,
	}
}

@(private)
d3d_destroy_buffer :: proc(dev: ^Device, buf: ^Buffer) {
	st := d3d_state(dev)
	if buf.id != 0 && int(buf.id) < len(st.buffers) {
		d3d_release(st.buffers[buf.id].buf)
		st.buffers[buf.id] = {}
		buf.id = 0
	}
}

@(private)
d3d_create_texture :: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture {
	st := d3d_state(dev)
	if w <= 0 || h <= 0 { return {} }
	desc := d3d11.TEXTURE2D_DESC{
		Width = u32(w), Height = u32(h), MipLevels = 1, ArraySize = 1,
		Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.SHADER_RESOURCE},
	}
	init := d3d11.SUBRESOURCE_DATA{
		pSysMem = raw_data(pixels),
		SysMemPitch = u32(w * 4),
	}
	tex: ^d3d11.ITexture2D
	if !d3d_check(st.device.CreateTexture2D(st.device, &desc, &init, &tex), "CreateTexture2D") {
		return {}
	}
	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format = .R8G8B8A8_UNORM,
		ViewDimension = .TEXTURE2D,
		Texture2D = {MostDetailedMip = 0, MipLevels = 1},
	}
	srv: ^d3d11.IShaderResourceView
	if !d3d_check(st.device.CreateShaderResourceView(st.device,
		cast(^d3d11.IResource)tex, &srv_desc, &srv), "CreateShaderResourceView") {
		d3d_release(tex)
		return {}
	}
	append(&st.textures, D3D_Texture{tex = tex, srv = srv})
	return Texture{id = u32(len(st.textures) - 1), width = w, height = h}
}

@(private)
d3d_destroy_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	if tex.id != 0 && int(tex.id) < len(st.textures) {
		d3d_release(st.textures[tex.id].srv)
		d3d_release(st.textures[tex.id].tex)
		st.textures[tex.id] = {}
		tex.id = 0
	}
}

@(private)
d3d_compile :: proc(entry, target: cstring) -> ([]byte, bool) {
	code: ^d3dc.ID3DBlob
	errors: ^d3dc.ID3DBlob
	// Column-major matrix packing so the client's GL-style column-major
	// mat4 bytes can be uploaded verbatim (see D3D_HLSL mul order).
	flags := transmute(u32)d3dc.D3DCOMPILE{.PACK_MATRIX_COLUMN_MAJOR}
	hr := d3dc.Compile(rawptr(raw_data(D3D_HLSL)), len(D3D_HLSL), "rhi.hlsl", nil, nil,
		entry, target, flags, 0, &code, &errors)
	if errors != nil {
		msg := ([^]byte)(errors.GetBufferPointer(errors))[:errors.GetBufferSize(errors)]
		fmt.eprintf("[rhi/d3d11] D3DCompile(%s): %s\n", entry, string(msg))
		d3d_release(errors)
	}
	if !d3d_check(hr, "D3DCompile") || code == nil {
		return nil, false
	}
	defer d3d_release(code)
	src := ([^]byte)(code.GetBufferPointer(code))[:code.GetBufferSize(code)]
	out := make([]byte, len(src))
	copy(out, src)
	return out, true
}

@(private)
d3d_create_program :: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool) {
	st := d3d_state(dev)
	// GLSL source intentionally ignored; see file header.
	_ = vertex_src
	_ = fragment_src
	vs_code, ok1 := d3d_compile("vs_main", "vs_4_0")
	if !ok1 { return {}, false }
	ps_code, ok2 := d3d_compile("ps_main", "ps_4_0")
	if !ok2 { delete(vs_code); return {}, false }
	defer delete(ps_code)

	prog: D3D_Program
	prog.vs_code = vs_code
	if !d3d_check(st.device.CreateVertexShader(st.device, raw_data(vs_code),
		len(vs_code), nil, &prog.vs), "CreateVertexShader") {
		delete(vs_code); return {}, false
	}
	if !d3d_check(st.device.CreatePixelShader(st.device, raw_data(ps_code),
		len(ps_code), nil, &prog.ps), "CreatePixelShader") {
		d3d_release(prog.vs); delete(vs_code); return {}, false
	}
	prog.push.mvp = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}
	append(&st.programs, prog)
	return Program{id = u32(len(st.programs) - 1)}, true
}

@(private)
d3d_destroy_program :: proc(dev: ^Device, prog: ^Program) {
	st := d3d_state(dev)
	if prog.id != 0 && int(prog.id) < len(st.programs) {
		p := &st.programs[prog.id]
		d3d_release(p.vs)
		d3d_release(p.ps)
		delete(p.vs_code)
		p^ = {}
		prog.id = 0
	}
}

// ---------------------------------------------------------------- frame ----

@(private)
d3d_set_viewport :: proc(dev: ^Device, w, h: int) {
	st := d3d_state(dev)
	st.width, st.height = w, h
}

@(private)
d3d_begin_frame :: proc(dev: ^Device, r, g, b, a: f32) {
	st := d3d_state(dev)
	if !d3d_ensure_target(st) { return }
	rtv := st.rtv
	st.ctx.OMSetRenderTargets(st.ctx, 1, &rtv, st.dsv)
	clear := [4]f32{r, g, b, a}
	st.ctx.ClearRenderTargetView(st.ctx, st.rtv, &clear)
	st.ctx.ClearDepthStencilView(st.ctx, st.dsv, {.DEPTH}, 1, 0)
	viewport := d3d11.VIEWPORT{
		TopLeftX = 0, TopLeftY = 0,
		Width = f32(st.target_w), Height = f32(st.target_h),
		MinDepth = 0, MaxDepth = 1,
	}
	st.ctx.RSSetViewports(st.ctx, 1, &viewport)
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
	case: return "TEXCOORD", u32(max(location - 2, 0))
	}
}

@(private)
d3d_get_pipeline :: proc(st: ^D3D_State, pipe: ^Pipeline) -> ^D3D_Pipeline {
	attr_count := min(len(pipe.attrs), 8)
	for &p, i in st.pipelines {
		if i == 0 { continue }
		if p.program_id == pipe.program.id && p.stride == pipe.stride &&
		   p.depth_test == pipe.depth_test && p.blend_on == pipe.blend &&
		   p.cull_back == pipe.cull_back && p.attr_count == attr_count {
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
		DepthWriteMask = pipe.depth_test ? .ALL : .ZERO,
		DepthFunc = .LESS,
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
		RenderTargetWriteMask = 0x0F, // RGBA; binding has no flag set type here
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

	tex_id := st.white_tex
	if tex != nil && tex.id != 0 { tex_id = tex.id }
	if int(tex_id) < len(st.textures) && st.textures[tex_id].srv != nil {
		srv := st.textures[tex_id].srv
		ctx.PSSetShaderResources(ctx, 0, 1, &srv)
	}
	sampler := st.sampler
	ctx.PSSetSamplers(ctx, 0, 1, &sampler)

	if ibuf.id != 0 && int(ibuf.id) < len(st.buffers) && st.buffers[ibuf.id].buf != nil {
		ctx.IASetIndexBuffer(ctx, st.buffers[ibuf.id].buf, .R32_UINT, 0)
		ctx.DrawIndexed(ctx, u32(index_count), 0, 0)
	} else {
		ctx.Draw(ctx, u32(index_count), 0)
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
	switch string(name) {
	case "u_use_tex": p.push.use_tex = v
	case "u_alpha_test": p.push.alpha_test = v
	}
}

@(private)
d3d_uniform_vec4 :: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32) {}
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

// -------------------------------------------------------------- shutdown ----

d3d11_shutdown :: proc(dev: ^Device) {
	st := d3d_state(dev)
	if st == nil { return }
	d3d_shutdown_state(st)
	dev.impl = nil
}

@(private)
d3d_shutdown_state :: proc(st: ^D3D_State) {
	for p in st.pipelines[1:] {
		d3d_release(p.layout)
		d3d_release(p.raster)
		d3d_release(p.depth)
		d3d_release(p.blend)
	}
	for b in st.buffers[1:] { d3d_release(b.buf) }
	for t in st.textures[1:] {
		d3d_release(t.srv)
		d3d_release(t.tex)
	}
	for &p in st.programs[1:] {
		d3d_release(p.vs)
		d3d_release(p.ps)
		delete(p.vs_code)
	}
	d3d_release(st.cbuffer)
	d3d_release(st.sampler)
	d3d_release(st.rtv)
	d3d_release(st.rt_tex)
	d3d_release(st.dsv)
	d3d_release(st.ds_tex)
	d3d_release(st.ctx)
	d3d_release(st.device)
	d3d_free_state(st)
}

@(private)
d3d_free_state :: proc(st: ^D3D_State) {
	delete(st.buffers)
	delete(st.textures)
	delete(st.programs)
	delete(st.pipelines)
	free(st)
}
