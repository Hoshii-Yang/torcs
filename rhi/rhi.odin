// RHI: backend-agnostic rendering interface.
// Backends: OpenGL 4.6 (gl46.odin, windowed via caller's GL context),
// Vulkan (vulkan.odin, SDL surface + swapchain when given window info,
// offscreen target otherwise), D3D11 (d3d11.odin, Windows only, offscreen
// render target until its swapchain iteration; d3d11_stub.odin elsewhere).
//
// Frame contract: set_viewport(w, h) -> begin_frame(clear) ->
// [begin_shadow_pass(shadow_tex) -> caster draws ->] begin_main_pass ->
// draws -> end_frame (submit + present). capture() may be called instead
// of / before end_frame to read the frame back as RGBA8 (row 0 = top of
// the image); on Vulkan it finishes and presents the frame itself, so the
// following end_frame is a safe no-op. shutdown() releases the device;
// all resources must be destroyed first.
//
// Programs come in four kinds (create_program_kind): Client (lit/unlit
// scene+HUD), Sky (panorama/gradient dome), Shadow_Depth (depth-only
// casters), Env_Convert (face atlas -> equirect env map). Per-draw
// uniforms are set by name (u_mvp, u_model_pos_yaw,
// u_mat_amb, u_mat_emis_flags, u_mat_spec; flags packed in
// u_mat_emis_flags.w: bit0 use_tex, bit1 alpha_test, bit2 lit).
// Per-frame lighting state is one Frame_Uniforms block
// (set_frame_uniforms). The shadow map sampled by the Client program is
// bound with set_shadow_texture (nil = none; shader then needs
// sun_dir.w == 0). Shader sources live in rhi/shaders/ (GL and Vulkan
// twins with identical math).
package rhi

// Platform present callback for backends whose swap lives outside the RHI
// (GL: SDL_GL_SwapWindow). user is caller-owned.
Swap_Proc :: proc(user: rawptr)

// Diagnostic hook (2026-12-26 first-frame crash hunt): client sets
// diag_hook + diag_enabled for the first frames; backends log steps.
diag_hook: proc(msg: string)
diag_enabled: bool

diag :: proc(msg: string) {
	if diag_enabled && diag_hook != nil { diag_hook(msg) }
}

Backend :: enum {
	OpenGL46,
	Vulkan,
	D3D11,
}

Program_Kind :: enum {
	Client,
	Sky,
	Shadow_Depth,
	Env_Convert,
}

Buffer_Kind :: enum {
	Vertex,
	Index,
}

Buffer :: struct {
	id:    u32, // backend handle (GL name / index into backend table)
	count: int, // element count (vertices or indices)
}

Texture :: struct {
	id:     u32,
	width:  int,
	height: int,
}

Program :: struct {
	id: u32,
}

Vertex_Attr :: struct {
	location: int,
	components: int, // 1..4 floats
	offset:   int, // bytes
}

Pipeline :: struct {
	program:    Program,
	attrs:      []Vertex_Attr,
	stride:     int, // bytes per vertex
	depth_test: bool,
	blend:      bool,
	cull_back:  bool,
	// Phase 9 extensions (zero values = legacy behaviour):
	depth_write_disable: bool, // sky dome
	depth_lequal:        bool, // sky dome far-plane trick
	no_color_write:      bool, // shadow casters
	shadow_pass:         bool, // pipeline targets the shadow render pass
	// pipeline targets a color render-target pass; samples=1
	rt_pass:             bool,
	depth_bias:          f32,  // polygon offset factor+units (shadow acne)
	// backend-private state (GL VAO / Vulkan pipeline cache slot)
	vao: u32,
}

// Per-frame lighting block, std140 layout (mat4 + vec4s, 400 bytes).
// sun_dir.xyz points TOWARD the sun; w = shadow sampling enabled.
// sun_color.rgb is the diffuse light colour, w = shadow strength 0..1.
// ambient.rgb ambient light, w = fog enabled. fog_params =
// (start m, end m, shadow texel size 1/size, shadow depth bias).
Frame_Uniforms :: struct {
	light_vp:    [16]f32,
	sun_dir:     [4]f32,
	sun_color:   [4]f32,
	ambient:     [4]f32,
	fog_color:   [4]f32,
	fog_params:  [4]f32,
	cam_pos:     [4]f32,
	sky_horizon: [4]f32,
	sky_zenith:  [4]f32,
	// Phase 13 colour grade: x tonemap on, y exposure, z temperature
	// (-1 cool..1 warm), w height-fog density (0 = distance fog only).
	grade:       [4]f32,
	// Phase 14 dual-cascade CSM + analytic sun glow (bloom):
	// light_vp_far = far cascade (radius ~170m), cascade =
	// (near split end m, blend width m, far texel 1/size, bloom 0..1).
	light_vp_far: [16]f32,
	cascade:      [4]f32,
	// Phase 15 GT-style baked reflections: env = (strength 0 = off,
	// max env mip lod, sky saturation, unused). The static equirect env map
	// itself is bound with set_env_texture.
	env:          [4]f32,
	// Phase 17 frontend (1214 plan): x material-grade strength
	// (0 = off), y car-material boost, z overcast weather factor,
	// w blob-shadow strength.
	frontend:     [4]f32,
	// 0.2.0 hot-reloadable graphics tuning (graphics.cfg):
	// tune = (car env weight, fresnel mix, glass factor,
	// car saturation scale); tune2 = (blob scale, blob alpha
	// scale, blob offset scale, unused). Defaults reproduce
	// the pre-0.2.0 hard-coded shader constants exactly.
	tune:         [4]f32,
	tune2:        [4]f32,
	// 0.2.1 RR3 stage B metallic paint (graphics.cfg):
	// tune3 = (paint flake strength, clearcoat strength,
	// env mip sharpness for car paint, unused).
	tune3:        [4]f32,
	// alpha 1.0.8 environment light (graphics.cfg): tune4 =
	// (IBL diffuse strength, road reflection scale,
	// scene specular scale, unused).
	tune4:        [4]f32,
	// alpha 1.0.9 procedural cloud layer (graphics.cfg): sky_cloud =
	// (cover 0..1, opacity, scale, softness). Appended at the end so
	// every earlier offset is unchanged for the other programs.
	sky_cloud:    [4]f32,
	// GT4 muted pass: tune5 = (scene reflection scale, grade
	// saturation, unused, unused). Appended; offsets unchanged.
	tune5:        [4]f32,
}

Device :: struct {
	backend: Backend,
	// Backend-private state (Vulkan/D3D11 keep their device objects and
	// resource tables here; GL keeps a small state struct).
	impl: rawptr,
	// vtable filled by backend init
	create_buffer:  proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer,
	destroy_buffer: proc(dev: ^Device, buf: ^Buffer),
	create_texture_rgba: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture,
	// Depth texture usable as shadow render target + sampled map.
	// Returns id 0 when unsupported (D3D11 stub path).
	create_shadow_map: proc(dev: ^Device, size: int) -> Texture,
	destroy_texture: proc(dev: ^Device, tex: ^Texture),
	create_program: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool),
	create_program_kind: proc(dev: ^Device, kind: Program_Kind) -> (Program, bool),
	// 0.2.0 shader hot reload (nil when backend lacks the path):
	// Vulkan from SPIR-V words, D3D11 from HLSL source text.
	create_program_spirv: proc(dev: ^Device, vs_words, fs_words: []u32) -> (Program, bool),
	create_program_hlsl: proc(dev: ^Device, kind: Program_Kind, source: string) -> (Program, bool),
	destroy_program: proc(dev: ^Device, prog: ^Program),
	begin_frame: proc(dev: ^Device, clear_r, clear_g, clear_b, clear_a: f32),
	// Record casters into the shadow map (between begin_frame and
	// begin_main_pass). Draws use Shadow_Depth pipelines.
	begin_shadow_pass: proc(dev: ^Device, shadow_tex: ^Texture),
	// Generic color render target (nil = unsupported, caller falls back;
	// same convention as set_render_scale): RGBA8 color (sampleable) +
	// D32 depth. mip_levels >= 1. Returns id 0 on failure. The returned
	// Texture is sampleable like a normal texture; contents are undefined
	// after creation but its layout is sampleable (Vulkan starts in
	// SHADER_READ_ONLY_OPTIMAL).
	create_render_target: proc(dev: ^Device, w, h, mip_levels: int) -> Texture,
	// Begin a color RT pass (between begin_frame and begin_main_pass; an
	// open shadow pass is ended first). clear=true clears color to
	// (r,g,b,a); clear=false keeps old color (atlas amortization). Depth
	// is always cleared. Viewport/scissor cover the full RT. Draws use
	// pipelines with rt_pass = true. nil = unsupported.
	begin_rt_pass: proc(dev: ^Device, tex: ^Texture, clear: bool, r, g, b, a: f32),
	// End the color RT pass; the texture becomes sampleable afterwards.
	// nil = unsupported.
	end_rt_pass: proc(dev: ^Device),
	// Set a viewport+scissor sub-rect (face-atlas cells). y is measured
	// from the top edge (row 0 = top); backends convert to their origin.
	// nil = unsupported.
	set_viewport_rect: proc(dev: ^Device, x, y, w, h: int),
	// Generate the mip chain of a RT texture after end_rt_pass
	// (mip_levels=1 is a no-op). nil = unsupported.
	generate_mips: proc(dev: ^Device, tex: ^Texture),
	begin_main_pass: proc(dev: ^Device),
	// Alpha 1.0.3 render scale (nil = unsupported, caller warns):
	// set_render_scale(0.5..1) makes begin_main_pass render the 3D
	// scene into a scaled offscreen target; begin_ui_pass then
	// composites it (linear upscale) to the native framebuffer so
	// HUD/menu/touch UI drawn afterwards stay native resolution.
	// Scale 1 (default) = direct rendering, begin_ui_pass no-op.
	// Implemented on GL; Vulkan/D3D11 leave these nil for now
	// (needs a LOAD render pass + blit + MSAA-resolve interplay,
	// unverifiable while the local Vulkan ICD is broken).
	set_render_scale: proc(dev: ^Device, scale: f32),
	begin_ui_pass:    proc(dev: ^Device),
	end_frame: proc(dev: ^Device), // submit + present (see frame contract)
	shutdown: proc(dev: ^Device),
	// RGBA8 readback of the current frame, row 0 = top; caller deletes.
	capture: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool),
	set_viewport: proc(dev: ^Device, w, h: int),
	draw: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture),
	// Phase 11: draw a sub-range of a merged index buffer (batching).
	draw_range: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_offset, index_count: int, tex: ^Texture),
	set_frame_uniforms: proc(dev: ^Device, fu: ^Frame_Uniforms),
	set_shadow_texture: proc(dev: ^Device, tex: ^Texture),
	// Phase 14: far cascade shadow map (nil = single cascade).
	set_shadow_far_texture: proc(dev: ^Device, tex: ^Texture),
	// Phase 15: static equirect environment map for baked reflections
	// (nil = none; shader then needs env.x == 0).
	set_env_texture: proc(dev: ^Device, tex: ^Texture),
	// Phase 13: anisotropic filtering level for diffuse textures
	// (1 = off). Call before creating textures; clamped to device max.
	set_anisotropy: proc(dev: ^Device, level: f32),
	set_uniform_mat4: proc(dev: ^Device, prog: Program, name: cstring, m: ^[16]f32),
	set_uniform_vec4: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32),
	set_uniform_vec3: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32),
	set_uniform_f32: proc(dev: ^Device, prog: Program, name: cstring, v: f32),
	set_uniform_i32: proc(dev: ^Device, prog: Program, name: cstring, v: i32),
}

// Backend constructors live with their backends:
//   init_gl46   (gl46.odin)
//   init_vulkan (vulkan.odin)    -- false when no Vulkan loader/ICD/device
//   init_d3d11  (d3d11.odin on Windows, d3d11_stub.odin elsewhere)

backend_name :: proc(b: Backend) -> string {
	switch b {
	case .OpenGL46: return "gl"
	case .Vulkan: return "vulkan"
	case .D3D11: return "d3d11"
	}
	return "?"
}

// Packed per-draw flags for u_mat_emis_flags.w. Extra material-kind
// bits (Phase 17) are OR-ed in by the caller as f32 values.
FLAG_BLOB :: 8
FLAG_CAR :: 16
FLAG_GRASS :: 32
FLAG_ASPHALT :: 64
FLAG_GUARDRAIL :: 128
FLAG_GLOW :: 256
FLAG_CURB :: 512
FLAG_CAR_GLASS :: 1024 // 0.1.1 translucent glass blend pass
FLAG_UI :: 2048 // alpha 1.0.2 dashboard panel: vertex colour, alpha = u_mat_amb.x

draw_flags :: proc(use_tex, alpha_test, lit: bool) -> f32 {
	f := 0
	if use_tex { f |= 1 }
	if alpha_test { f |= 2 }
	if lit { f |= 4 }
	return f32(f)
}
