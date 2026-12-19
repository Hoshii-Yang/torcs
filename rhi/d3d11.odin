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
//    destroyed buffer slots are recycled on destroy. Destroy = COM Release immediately;
//    the D3D11 runtime defers actual GPU-side destruction, so the HUD's
//    mid-frame create/destroy pattern is safe without a pending queue.
//
// Verification status (2026-12-18): cross-compiled from Linux with
// `odin build -target:windows_amd64` (see Phase 5 report); NOT run on
// Windows yet. First Windows run should exercise init + one textured frame
// + d3d11_readback before trusting it.
package rhi

import d3d11 "vendor:directx/d3d11"
import "core:fmt"

@(private)
D3D_Buffer :: struct {
	buf: ^d3d11.IBuffer,
}

@(private)
D3D_Texture :: struct {
	tex:       ^d3d11.ITexture2D,
	srv:       ^d3d11.IShaderResourceView,
	dsv:       ^d3d11.IDepthStencilView, // shadow maps only
}

@(private)
D3D_Program :: struct {
	vs:       ^d3d11.IVertexShader,
	ps:       ^d3d11.IPixelShader,
	vs_code:  []byte, // kept for input-layout creation
	push: struct {
		mvp:            [16]f32,
		model_pos_yaw:  [4]f32,
		mat_amb:        [4]f32,
		mat_emis_flags: [4]f32,
		mat_spec:       [4]f32,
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
	depth_write_disable: bool,
	depth_lequal:        bool,
	no_color_write:      bool,
	shadow_pass:         bool,
	depth_bias:          f32,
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

	sampler:        ^d3d11.ISamplerState,
	shadow_sampler: ^d3d11.ISamplerState,
	cbuffer:        ^d3d11.IBuffer, // dynamic 128B push, VS/PS b0
	frame_cbuffer:  ^d3d11.IBuffer, // dynamic 400B Frame_Uniforms, VS/PS b1
	frame_uniforms: Frame_Uniforms,
	frame_dirty:    bool,
	shadow_tex_id:  u32,
	shadow_far_tex_id: u32,
	env_tex_id:     u32, // baked env map, PS t3
	clear:          [4]f32,
	white_tex: u32,

	buffers:   [dynamic]D3D_Buffer,
	free_buffer_slots: [dynamic]u32,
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
	shadow_sampler_desc := d3d11.SAMPLER_DESC{
		Filter = .MIN_MAG_MIP_LINEAR,
		AddressU = .BORDER, AddressV = .BORDER, AddressW = .BORDER,
		BorderColor = {1, 1, 1, 1}, // outside the map = lit
		MaxLOD = 3.4028235e38,
	}
	if !d3d_check(st.device.CreateSamplerState(st.device, &shadow_sampler_desc, &st.shadow_sampler), "CreateSamplerState(shadow)") {
		d3d_shutdown_state(st); return false
	}
	cb_desc := d3d11.BUFFER_DESC{
		ByteWidth = 128,
		Usage = .DYNAMIC,
		BindFlags = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if !d3d_check(st.device.CreateBuffer(st.device, &cb_desc, nil, &st.cbuffer), "CreateBuffer(cbuffer)") {
		d3d_shutdown_state(st); return false
	}
	frame_cb_desc := d3d11.BUFFER_DESC{
		ByteWidth = 400, // size_of(Frame_Uniforms) incl. sky_cloud
		Usage = .DYNAMIC,
		BindFlags = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if !d3d_check(st.device.CreateBuffer(st.device, &frame_cb_desc, nil, &st.frame_cbuffer), "CreateBuffer(frame cbuffer)") {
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
	dev.create_shadow_map = d3d_create_shadow_map
	dev.destroy_texture = d3d_destroy_texture
	dev.create_program = d3d_create_program
	dev.create_program_kind = d3d_create_program_kind
	dev.create_program_hlsl = d3d_create_program_hlsl
	dev.destroy_program = d3d_destroy_program
	dev.begin_frame = d3d_begin_frame
	dev.begin_shadow_pass = d3d_begin_shadow_pass
	dev.begin_main_pass = d3d_begin_main_pass
	dev.set_frame_uniforms = d3d_set_frame_uniforms
	dev.set_shadow_texture = d3d_set_shadow_texture
	dev.set_shadow_far_texture = d3d_set_shadow_far_texture
	dev.set_env_texture = d3d_set_env_texture
	dev.set_anisotropy = d3d_set_anisotropy
	dev.end_frame = d3d_end_frame
	dev.shutdown = d3d11_shutdown
	dev.capture = d3d11_readback
	dev.set_viewport = d3d_set_viewport
	dev.draw = d3d_draw
	dev.draw_range = d3d_draw_range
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
		d3d_release(t.dsv) // shadow maps only, nil otherwise
		d3d_release(t.tex)
	}
	for &p in st.programs[1:] {
		d3d_release(p.vs)
		d3d_release(p.ps)
		delete(p.vs_code)
	}
	d3d_release(st.cbuffer)
	d3d_release(st.frame_cbuffer)
	d3d_release(st.sampler)
	d3d_release(st.shadow_sampler)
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
	delete(st.free_buffer_slots)
	delete(st.textures)
	delete(st.programs)
	delete(st.pipelines)
	free(st)
}
