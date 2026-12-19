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
	tex:       ^d3d11.ITexture2D,
	srv:       ^d3d11.IShaderResourceView,
	dsv:       ^d3d11.IDepthStencilView, // shadow maps only
	is_shadow: bool,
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
	frame_cbuffer:  ^d3d11.IBuffer, // dynamic 208B Frame_Uniforms, VS/PS b1
	frame_uniforms: Frame_Uniforms,
	frame_dirty:    bool,
	shadow_tex_id:  u32,
	clear:          [4]f32,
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

// HLSL equivalents of the GLSL shader trio (rhi/shaders/*.vert/.frag),
// same math: packed flags in u_mat_emis_flags.w (1=use_tex, 2=alpha_test,
// 4=lit), frame lighting in b1, shadow map t1 with manual 3x3 PCF.
// Semantic mapping must match d3d_semantic(): 0=POSITION, 1=COLOR,
// 2=TEXCOORD0, 3=NORMAL. NOT YET RUN on Windows (no swapchain yet);
// HLSL compiles at runtime via d3dcompiler_47 on first use there.
@(private)
D3D_HLSL: string : `
cbuffer Push : register(b0) {
	float4x4 u_mvp;
	float4 u_model_pos_yaw;
	float4 u_mat_amb;
	float4 u_mat_emis_flags;
	float4 u_mat_spec;
};
cbuffer Frame : register(b1) {
	float4x4 u_light_vp;
	float4 u_sun_dir;
	float4 u_sun_color;
	float4 u_ambient;
	float4 u_fog_color;
	float4 u_fog_params;
	float4 u_cam_pos;
	float4 u_sky_horizon;
	float4 u_sky_zenith;
	float4 u_grade;
};
Texture2D u_tex : register(t0);
SamplerState u_samp : register(s0);
Texture2D u_shadow : register(t1);
SamplerState u_shadow_samp : register(s1);

struct VSIn {
	float3 pos    : POSITION;
	float3 color  : COLOR;
	float2 uv     : TEXCOORD0;
	float3 normal : NORMAL;
};
struct VSOut {
	float4 pos    : SV_Position;
	float3 color  : COLOR;
	float2 uv     : TEXCOORD0;
	float3 normal : NORMAL;
	float3 world  : TEXCOORD1;
};

float3 rot_yaw(float3 v) {
	float c = cos(u_model_pos_yaw.w);
	float s = sin(u_model_pos_yaw.w);
	return float3(c * v.x - s * v.y, s * v.x + c * v.y, v.z);
}

VSOut vs_main(VSIn i) {
	VSOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	clip.z = 0.5 * clip.z + 0.5 * clip.w; // GL [-1,1] -> D3D [0,1]
	o.pos = clip;
	o.color = i.color;
	o.uv = i.uv;
	o.normal = rot_yaw(i.normal);
	o.world = rot_yaw(i.pos) + u_model_pos_yaw.xyz;
	return o;
}

float shadow_factor(float3 world, float3 n) {
	if (u_sun_dir.w < 0.5) return 1.0;
	float3 p = world + n * 0.05;
	float4 lp = mul(u_light_vp, float4(p, 1.0));
	float3 proj = lp.xyz / lp.w;
	float2 suv = float2(proj.x * 0.5 + 0.5, 0.5 - proj.y * 0.5);
	float depth = proj.z * 0.5 + 0.5;
	if (suv.x < 0.0 || suv.x > 1.0 || suv.y < 0.0 || suv.y > 1.0 ||
	    depth < 0.0 || depth > 1.0) return 1.0;
	float texel = u_fog_params.z;
	float bias = u_fog_params.w;
	float lit = 0.0;
	[unroll] for (int dy = -1; dy <= 1; dy++) {
		[unroll] for (int dx = -1; dx <= 1; dx++) {
			float d = u_shadow.Sample(u_shadow_samp,
				suv + float2(dx, dy) * texel).r;
			lit += (depth - bias <= d) ? 1.0 : 0.0;
		}
	}
	lit /= 9.0;
	return lerp(1.0 - u_sun_color.w, 1.0, lit);
}

float4 ps_main(VSOut i, bool front : SV_IsFrontFace) : SV_Target {
	int flags = int(u_mat_emis_flags.w + 0.5);
	bool use_tex = (flags & 1) != 0;
	bool alpha_test = (flags & 2) != 0;
	bool lit = (flags & 4) != 0;
	float4 texel = float4(1, 1, 1, 1);
	if (use_tex) {
		texel = u_tex.Sample(u_samp, i.uv);
		if (alpha_test && texel.a < 0.5) discard;
	}
	float3 albedo = use_tex ? texel.rgb : i.color;
	float3 c;
	if (lit) {
		float3 n = normalize(i.normal);
		if (!front) n = -n;
		float3 l = normalize(u_sun_dir.xyz);
		float ndl = max(dot(n, l), 0.0);
		float shadow = shadow_factor(i.world, n);
		float3 diffuse_rgb = use_tex ? float3(1, 1, 1) : i.color;
		c = albedo * (u_mat_emis_flags.xyz + u_mat_amb.xyz * u_ambient.xyz)
		  + albedo * diffuse_rgb * u_sun_color.xyz * (ndl * shadow);
		if (u_mat_spec.w > 0.0 && ndl > 0.0) {
			float3 v = normalize(u_cam_pos.xyz - i.world);
			float3 h = normalize(l + v);
			float spec = pow(max(dot(n, h), 0.0), max(u_mat_amb.w, 1.0));
			c += u_mat_spec.xyz * u_sun_color.xyz * spec * shadow;
		}
	} else {
		c = albedo;
	}
	if (u_ambient.w > 0.5) {
		float dist = length(u_cam_pos.xyz - i.world);
		float f = clamp((dist - u_fog_params.x) /
			max(u_fog_params.y - u_fog_params.x, 1.0), 0.0, 1.0);
		float hf = exp(-max(i.world.z - u_cam_pos.z, 0.0) / 40.0);
		f = clamp(f * (1.0 + u_grade.w * hf), 0.0, 1.0);
		c = lerp(c, u_fog_color.xyz, f);
	}
	if (lit && u_grade.x > 0.5) {
		c *= max(u_grade.y, 0.01);
		c *= float3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
		c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	}
	return float4(c, texel.a);
}

// Sky dome: pos is a direction; clip z = w pins to the far plane.
struct SkyOut {
	float4 pos   : SV_Position;
	float3 dir   : TEXCOORD0;
	float2 uv    : TEXCOORD1;
};
SkyOut vs_sky(VSIn i) {
	SkyOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	o.pos = float4(clip.xy, clip.w, clip.w);
	o.dir = i.pos;
	o.uv = i.uv;
	return o;
}
float4 ps_sky(SkyOut i) : SV_Target {
	int flags = int(u_mat_emis_flags.w + 0.5);
	if ((flags & 1) != 0) {
		return float4(u_tex.Sample(u_samp, i.uv).rgb, 1.0);
	}
	float h = clamp(normalize(i.dir).z, 0.0, 1.0);
	float t = pow(h, 0.55);
	float3 c = lerp(u_sky_horizon.xyz, u_sky_zenith.xyz, t);
	if (u_grade.x > 0.5) {
		c *= max(u_grade.y, 0.01);
		c *= float3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
		c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	}
	return float4(c, 1.0);
}

// Shadow depth pass: alpha-test discard only.
VSOut vs_shadow(VSIn i) {
	VSOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	clip.z = 0.5 * clip.z + 0.5 * clip.w;
	o.pos = clip;
	o.color = i.color;
	o.uv = i.uv;
	o.normal = i.normal;
	o.world = i.pos;
	return o;
}
float4 ps_shadow(VSOut i) : SV_Target {
	int flags = int(u_mat_emis_flags.w + 0.5);
	if ((flags & 1) != 0 && (flags & 2) != 0) {
		if (u_tex.Sample(u_samp, i.uv).a < 0.5) discard;
	}
	return float4(0, 0, 0, 1);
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
		ByteWidth = 208,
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
	dev.destroy_program = d3d_destroy_program
	dev.begin_frame = d3d_begin_frame
	dev.begin_shadow_pass = d3d_begin_shadow_pass
	dev.begin_main_pass = d3d_begin_main_pass
	dev.set_frame_uniforms = d3d_set_frame_uniforms
	dev.set_shadow_texture = d3d_set_shadow_texture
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

// Depth texture usable as both depth target (DSV) and shader resource
// (SRV R32_FLOAT over R32_TYPELESS), sampled manually for PCF.
@(private)
d3d_create_shadow_map :: proc(dev: ^Device, size: int) -> Texture {
	st := d3d_state(dev)
	if size <= 0 { return {} }
	desc := d3d11.TEXTURE2D_DESC{
		Width = u32(size), Height = u32(size), MipLevels = 1, ArraySize = 1,
		Format = .R32_TYPELESS,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.DEPTH_STENCIL, .SHADER_RESOURCE},
	}
	tex: ^d3d11.ITexture2D
	if !d3d_check(st.device.CreateTexture2D(st.device, &desc, nil, &tex), "CreateTexture2D(shadow)") {
		return {}
	}
	dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC{
		Format = .D32_FLOAT,
		ViewDimension = .TEXTURE2D,
	}
	dsv: ^d3d11.IDepthStencilView
	if !d3d_check(st.device.CreateDepthStencilView(st.device,
		cast(^d3d11.IResource)tex, &dsv_desc, &dsv), "CreateDepthStencilView(shadow)") {
		d3d_release(tex); return {}
	}
	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format = .R32_FLOAT,
		ViewDimension = .TEXTURE2D,
		Texture2D = {MostDetailedMip = 0, MipLevels = 1},
	}
	srv: ^d3d11.IShaderResourceView
	if !d3d_check(st.device.CreateShaderResourceView(st.device,
		cast(^d3d11.IResource)tex, &srv_desc, &srv), "CreateShaderResourceView(shadow)") {
		d3d_release(dsv); d3d_release(tex); return {}
	}
	append(&st.textures, D3D_Texture{tex = tex, srv = srv, dsv = dsv, is_shadow = true})
	return Texture{id = u32(len(st.textures) - 1), width = size, height = size}
}

@(private)
d3d_destroy_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	if tex.id != 0 && int(tex.id) < len(st.textures) {
		d3d_release(st.textures[tex.id].srv)
		d3d_release(st.textures[tex.id].dsv)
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
	// GLSL source intentionally ignored; see file header.
	_ = vertex_src
	_ = fragment_src
	return d3d_create_program_kind(dev, .Client)
}

@(private)
d3d_create_program_kind :: proc(dev: ^Device, kind: Program_Kind) -> (Program, bool) {
	st := d3d_state(dev)
	vs_entry: cstring = "vs_main"
	ps_entry: cstring = "ps_main"
	switch kind {
	case .Client:
	case .Sky: vs_entry, ps_entry = "vs_sky", "ps_sky"
	case .Shadow_Depth: vs_entry, ps_entry = "vs_shadow", "ps_shadow"
	}
	vs_code, ok1 := d3d_compile(vs_entry, "vs_4_0")
	if !ok1 { return {}, false }
	ps_code, ok2 := d3d_compile(ps_entry, "ps_4_0")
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
		if st.sampler != nil { st.sampler.Release(st.sampler) }
		st.sampler = new_sampler
	}
}

@(private)
d3d_set_shadow_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	st.shadow_tex_id = tex != nil ? tex.id : 0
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
	shadow_sampler := st.shadow_sampler
	ctx.PSSetSamplers(ctx, 1, 1, &shadow_sampler)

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
	delete(st.textures)
	delete(st.programs)
	delete(st.pipelines)
	free(st)
}
