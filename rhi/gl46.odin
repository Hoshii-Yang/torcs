// OpenGL 4.6 backend for the RHI. Requires a current GL 4.6 core context;
// call init_gl46 with the platform proc-address loader (e.g. SDL3
// GL_GetProcAddress). Shader sources are embedded from rhi/shaders/
// (*_gl.vert/.frag); the Vulkan twins carry identical math.
package rhi

import gl "vendor:OpenGL"
import "core:fmt"
import "core:strings"

GL_CLIENT_VS :: #load("shaders/client_gl.vert", string)
GL_CLIENT_FS :: #load("shaders/client_gl.frag", string)
GL_SKY_VS :: #load("shaders/sky_gl.vert", string)
GL_SKY_FS :: #load("shaders/sky_gl.frag", string)
GL_SHADOW_VS :: #load("shaders/shadow_gl.vert", string)
GL_SHADOW_FS :: #load("shaders/shadow_gl.frag", string)
GL_ENV_CONVERT_VS :: #load("shaders/env_convert_gl.vert", string)
GL_ENV_CONVERT_FS :: #load("shaders/env_convert_gl.frag", string)

@(private)
Gl_Rt :: struct {
	tex_id:     u32,
	fbo:        u32,
	depth_rb:   u32,
	w, h:       int,
	mip_levels: int,
}

@(private)
Gl_State :: struct {
	swap_proc: Swap_Proc,
	swap_user: rawptr,
	width, height: int, // last set_viewport, for capture
	clear: [4]f32,
	frame: Frame_Uniforms,
	shadow_tex_id: u32, // bound on texture unit 1 when nonzero
	shadow_far_tex_id: u32, // far cascade, texture unit 2
	cur_tex2: u32,
	env_tex_id: u32, // baked env map, texture unit 3
	cur_tex3: u32,
	shadow_fbo: u32,
	in_shadow_pass: bool,
	// Frame-uniform locations cached per program (GetUniformLocation
	// per draw is measurable on software GL).
	loc_cache: [16]struct { prog: u32, locs: [20]i32 },
	loc_cache_n: int,
	// Phase 11 state cache: avoid redundant GL calls per draw.
	uloc_cache: [64]struct { prog: u32, name: cstring, loc: i32 },
	uloc_n: int,
	cur_prog: u32,
	cur_tex0: u32,
	cur_tex1: u32,
	cur_vao: u32,
	state_valid: bool,
	cur_depth_test, cur_depth_lequal, cur_depth_mask: bool,
	cur_no_color, cur_blend, cur_cull: bool,
	cur_bias: f32,
	// VAO cache keyed by (vbuf, ibuf); attribs are uniform across the
	// client pipelines (same layout), stride stored for safety.
	vao_cache: [dynamic]struct { vbuf, ibuf, vao: u32, stride: int },
	aniso: f32, // Phase 13 diffuse anisotropy (0/1 = off)
	// Alpha 1.0.3 render scale: offscreen RT + composite quad.
	render_scale: f32, // 0.5..1, 1 = direct
	rt_fbo, rt_tex, rt_depth: u32,
	rt_w, rt_h: int,
	in_rt: bool,
	blit_prog, blit_vao, blit_vbo: u32,
	// Generic color render targets (dynamic FBO + depth renderbuffer per
	// texture id); cur_fb_h is the active target height (top-origin y
	// conversion in set_viewport_rect).
	rt_targets: [dynamic]Gl_Rt,
	cur_fb_h: int,
	in_rt_pass: bool,
}

init_gl46 :: proc(dev: ^Device, set_proc_address: gl.Set_Proc_Address_Type,
	swap_proc: Swap_Proc = nil, swap_user: rawptr = nil) -> bool {
	gl.load_up_to(4, 6, set_proc_address)
	dev.backend = .OpenGL46
	st := new(Gl_State)
	st.swap_proc = swap_proc
	st.swap_user = swap_user
	st.render_scale = 1
	dev.impl = st
	dev.create_buffer = gl_create_buffer
	dev.destroy_buffer = gl_destroy_buffer
	dev.create_texture_rgba = gl_create_texture
	dev.create_shadow_map = gl_create_shadow_map
	dev.destroy_texture = gl_destroy_texture
	dev.create_program = gl_create_program
	dev.create_program_kind = gl_create_program_kind
	dev.destroy_program = gl_destroy_program
	dev.begin_frame = gl_begin_frame
	dev.begin_shadow_pass = gl_begin_shadow_pass
	dev.create_render_target = gl_create_render_target
	dev.begin_rt_pass = gl_begin_rt_pass
	dev.end_rt_pass = gl_end_rt_pass
	dev.set_viewport_rect = gl_set_viewport_rect
	dev.generate_mips = gl_generate_mips
	dev.begin_main_pass = gl_begin_main_pass
	dev.set_render_scale = gl_set_render_scale
	dev.begin_ui_pass = gl_begin_ui_pass
	dev.end_frame = gl_end_frame
	dev.shutdown = gl_shutdown
	dev.capture = gl_capture
	dev.set_viewport = gl_set_viewport
	dev.draw = gl_draw
	dev.draw_range = gl_draw_range
	dev.set_frame_uniforms = gl_set_frame_uniforms
	dev.set_shadow_texture = gl_set_shadow_texture
	dev.set_shadow_far_texture = gl_set_shadow_far_texture
	dev.set_env_texture = gl_set_env_texture
	dev.set_anisotropy = gl_set_anisotropy
	dev.set_uniform_mat4 = gl_uniform_mat4
	dev.set_uniform_vec4 = gl_uniform_vec4
	dev.set_uniform_vec3 = gl_uniform_vec3
	dev.set_uniform_f32 = gl_uniform_f32
	dev.set_uniform_i32 = gl_uniform_i32
	return true
}

gl_version_string :: proc() -> string {
	return string(gl.GetString(gl.VERSION))
}

@(private)
gl_state :: proc(dev: ^Device) -> ^Gl_State {
	return (^Gl_State)(dev.impl)
}

@(private)
gl_use_program :: proc(st: ^Gl_State, prog: u32) {
	if st.cur_prog != prog {
		gl.UseProgram(prog)
		st.cur_prog = prog
	}
}

@(private)
gl_uniform_loc :: proc(st: ^Gl_State, prog: u32, name: cstring) -> i32 {
	for i in 0 ..< st.uloc_n {
		if st.uloc_cache[i].prog == prog && st.uloc_cache[i].name == name {
			return st.uloc_cache[i].loc
		}
	}
	loc := gl.GetUniformLocation(prog, name)
	if st.uloc_n < len(st.uloc_cache) {
		st.uloc_cache[st.uloc_n] = {prog, name, loc}
		st.uloc_n += 1
	}
	return loc
}

@(private)
gl_create_buffer :: proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer {
	// Unbind VAO first: binding ELEMENT_ARRAY_BUFFER would otherwise
	// overwrite the bound VAO's captured index buffer.
	st := gl_state(dev)
	if st.cur_vao != 0 { gl.BindVertexArray(0); st.cur_vao = 0 }
	id: u32
	gl.GenBuffers(1, &id)
	target: u32 = kind == .Vertex ? gl.ARRAY_BUFFER : gl.ELEMENT_ARRAY_BUFFER
	gl.BindBuffer(target, id)
	gl.BufferData(target, len(data), raw_data(data), gl.STATIC_DRAW)
	gl.BindBuffer(target, 0)
	return Buffer{id = id, count = elem_size > 0 ? len(data) / elem_size : 0}
}

@(private)
gl_destroy_buffer :: proc(dev: ^Device, buf: ^Buffer) {
	if buf.id != 0 {
		st := gl_state(dev)
		// Drop VAOs referencing this buffer (ids may be reused).
		for i := len(st.vao_cache) - 1; i >= 0; i -= 1 {
			e := st.vao_cache[i]
			if e.vbuf == buf.id || e.ibuf == buf.id {
				vao := e.vao
				gl.DeleteVertexArrays(1, &vao)
				if st.cur_vao == vao { st.cur_vao = 0 }
				ordered_remove(&st.vao_cache, i)
			}
		}
		gl.DeleteBuffers(1, &buf.id)
		buf.id = 0
	}
}

@(private)
gl_create_texture :: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture {
	id: u32
	gl.GenTextures(1, &id)
	gl.BindTexture(gl.TEXTURE_2D, id)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR_MIPMAP_LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT)
	if st := gl_state(dev); st.aniso > 1 {
		max_aniso: f32 = 1
		gl.GetFloatv(gl.MAX_TEXTURE_MAX_ANISOTROPY, &max_aniso)
		gl.TexParameterf(gl.TEXTURE_2D, gl.TEXTURE_MAX_ANISOTROPY, min(st.aniso, max_aniso))
	}
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, i32(w), i32(h), 0, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
	gl.GenerateMipmap(gl.TEXTURE_2D)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	gl_state(dev).cur_tex0 = 0 // creation bound unit 0
	return Texture{id = id, width = w, height = h}
}

// Depth texture for shadow mapping: sampled manually (compare mode NONE,
// depth in .r), clamp-to-border with border depth 1 (outside = lit).
@(private)
gl_create_shadow_map :: proc(dev: ^Device, size: int) -> Texture {
	id: u32
	gl.GenTextures(1, &id)
	gl.BindTexture(gl.TEXTURE_2D, id)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_BORDER)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_BORDER)
	border := [4]f32{1, 1, 1, 1}
	gl.TexParameterfv(gl.TEXTURE_2D, gl.TEXTURE_BORDER_COLOR, &border[0])
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_COMPARE_MODE, gl.NONE)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.DEPTH_COMPONENT32F, i32(size), i32(size),
		0, gl.DEPTH_COMPONENT, gl.FLOAT, nil)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	gl_state(dev).cur_tex0 = 0
	return Texture{id = id, width = size, height = size}
}

@(private)
gl_destroy_texture :: proc(dev: ^Device, tex: ^Texture) {
	if tex.id != 0 {
		st := gl_state(dev)
		if st.cur_tex0 == tex.id { st.cur_tex0 = 0 }
		if st.cur_tex1 == tex.id { st.cur_tex1 = 0 }
		if st.shadow_tex_id == tex.id { st.shadow_tex_id = 0 }
		if st.shadow_far_tex_id == tex.id { st.shadow_far_tex_id = 0 }
		if st.env_tex_id == tex.id { st.env_tex_id = 0 }
		// Free any RT FBO/depth renderbuffer attached to this texture.
		for i in 0 ..< len(st.rt_targets) {
			if st.rt_targets[i].tex_id == tex.id {
				if st.rt_targets[i].fbo != 0 {
					gl.DeleteFramebuffers(1, &st.rt_targets[i].fbo)
				}
				if st.rt_targets[i].depth_rb != 0 {
					gl.DeleteRenderbuffers(1, &st.rt_targets[i].depth_rb)
				}
				ordered_remove(&st.rt_targets, i)
				break
			}
		}
		gl.DeleteTextures(1, &tex.id)
		tex.id = 0
	}
}

// Generic RGBA8 color render target + 32-bit depth renderbuffer. Mutable
// mip storage allocated per level (glTexImage2D), LINEAR mip sampling,
// REPEAT wrap (equirect horizontal wrap).
@(private)
gl_create_render_target :: proc(dev: ^Device, w, h, mip_levels: int) -> Texture {
	if w <= 0 || h <= 0 || mip_levels < 1 { return {} }
	max_levels := 1
	for dim := max(w, h); dim > 1; dim /= 2 { max_levels += 1 }
	levels := min(mip_levels, max_levels)

	st := gl_state(dev)
	id: u32
	gl.GenTextures(1, &id)
	gl.BindTexture(gl.TEXTURE_2D, id)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER,
		levels > 1 ? gl.LINEAR_MIPMAP_LINEAR : gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.REPEAT)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.REPEAT)
	lw, lh := w, h
	for level in 0 ..< levels {
		gl.TexImage2D(gl.TEXTURE_2D, i32(level), gl.RGBA8, i32(lw), i32(lh),
			0, gl.RGBA, gl.UNSIGNED_BYTE, nil)
		lw = max(lw / 2, 1)
		lh = max(lh / 2, 1)
	}

	depth_rb: u32
	gl.GenRenderbuffers(1, &depth_rb)
	gl.BindRenderbuffer(gl.RENDERBUFFER, depth_rb)
	gl.RenderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT32F,
		i32(w), i32(h))

	fbo: u32
	gl.GenFramebuffers(1, &fbo)
	gl.BindFramebuffer(gl.FRAMEBUFFER, fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0,
		gl.TEXTURE_2D, id, 0)
	gl.FramebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT,
		gl.RENDERBUFFER, depth_rb)
	gl.DrawBuffer(gl.COLOR_ATTACHMENT0)
	gl.ReadBuffer(gl.COLOR_ATTACHMENT0)
	ok := gl.CheckFramebufferStatus(gl.FRAMEBUFFER) ==
		gl.FRAMEBUFFER_COMPLETE
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	gl.BindRenderbuffer(gl.RENDERBUFFER, 0)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	st.cur_tex0 = 0
	if !ok {
		fmt.eprintf("[rhi/gl] render-target FBO incomplete (%dx%d)\n", w, h)
		gl.DeleteFramebuffers(1, &fbo)
		gl.DeleteRenderbuffers(1, &depth_rb)
		gl.DeleteTextures(1, &id)
		return {}
	}
	append(&st.rt_targets, Gl_Rt{tex_id = id, fbo = fbo,
		depth_rb = depth_rb, w = w, h = h, mip_levels = levels})
	return Texture{id = id, width = w, height = h}
}

@(private)
compile_shader :: proc(kind: u32, src: string) -> (u32, bool) {
	sh := gl.CreateShader(kind)
	csrc := strings.clone_to_cstring(src)
	defer delete(csrc)
	gl.ShaderSource(sh, 1, &csrc, nil)
	gl.CompileShader(sh)
	status: i32
	gl.GetShaderiv(sh, gl.COMPILE_STATUS, &status)
	if status == 0 {
		log: [2048]byte
		length: i32
		gl.GetShaderInfoLog(sh, 2048, &length, &log[0])
		fmt.eprintf("[rhi/gl46] shader compile error: %s\n", string(log[:length]))
		gl.DeleteShader(sh)
		return 0, false
	}
	return sh, true
}

@(private)
gl_create_program :: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool) {
	vs, ok1 := compile_shader(gl.VERTEX_SHADER, vertex_src)
	if !ok1 { return {}, false }
	defer gl.DeleteShader(vs)
	fs, ok2 := compile_shader(gl.FRAGMENT_SHADER, fragment_src)
	if !ok2 { return {}, false }
	defer gl.DeleteShader(fs)
	prog := gl.CreateProgram()
	gl.AttachShader(prog, vs)
	gl.AttachShader(prog, fs)
	gl.LinkProgram(prog)
	status: i32
	gl.GetProgramiv(prog, gl.LINK_STATUS, &status)
	if status == 0 {
		log: [2048]byte
		length: i32
		gl.GetProgramInfoLog(prog, 2048, &length, &log[0])
		fmt.eprintf("[rhi/gl46] program link error: %s\n", string(log[:length]))
		gl.DeleteProgram(prog)
		return {}, false
	}
	// Sampler units are fixed: u_tex = 0, u_shadow = 1.
	gl.UseProgram(prog)
	gl_state(dev).cur_prog = prog
	if loc := gl.GetUniformLocation(prog, "u_tex"); loc >= 0 { gl.Uniform1i(loc, 0) }
	if loc := gl.GetUniformLocation(prog, "u_shadow"); loc >= 0 { gl.Uniform1i(loc, 1) }
	if loc := gl.GetUniformLocation(prog, "u_shadow_far"); loc >= 0 { gl.Uniform1i(loc, 2) }
	if loc := gl.GetUniformLocation(prog, "u_env"); loc >= 0 { gl.Uniform1i(loc, 3) }
	return Program{id = prog}, true
}

@(private)
gl_create_program_kind :: proc(dev: ^Device, kind: Program_Kind) -> (Program, bool) {
	switch kind {
	case .Client: return gl_create_program(dev, GL_CLIENT_VS, GL_CLIENT_FS)
	case .Sky: return gl_create_program(dev, GL_SKY_VS, GL_SKY_FS)
	case .Shadow_Depth: return gl_create_program(dev, GL_SHADOW_VS, GL_SHADOW_FS)
	case .Env_Convert: return gl_create_program(dev, GL_ENV_CONVERT_VS, GL_ENV_CONVERT_FS)
	}
	return {}, false
}

@(private)
gl_destroy_program :: proc(dev: ^Device, prog: ^Program) {
	if prog.id != 0 {
		st := gl_state(dev)
		if st.cur_prog == prog.id { st.cur_prog = 0 }
		for i := st.uloc_n - 1; i >= 0; i -= 1 {
			if st.uloc_cache[i].prog == prog.id {
				st.uloc_n -= 1
				st.uloc_cache[i] = st.uloc_cache[st.uloc_n]
			}
		}
		for i := st.loc_cache_n - 1; i >= 0; i -= 1 {
			if st.loc_cache[i].prog == prog.id {
				st.loc_cache_n -= 1
				st.loc_cache[i] = st.loc_cache[st.loc_cache_n]
			}
		}
		gl.DeleteProgram(prog.id)
		prog.id = 0
	}
}

@(private)
gl_begin_frame :: proc(dev: ^Device, r, g, b, a: f32) {
	st := gl_state(dev)
	st.clear = {r, g, b, a}
	st.in_shadow_pass = false
	st.in_rt_pass = false
	st.cur_fb_h = st.height
	gl.Disable(gl.SCISSOR_TEST)
}

@(private)
gl_begin_shadow_pass :: proc(dev: ^Device, shadow_tex: ^Texture) {
	st := gl_state(dev)
	if st.shadow_fbo == 0 {
		gl.GenFramebuffers(1, &st.shadow_fbo)
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, st.shadow_fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT,
		gl.TEXTURE_2D, shadow_tex.id, 0)
	gl.DrawBuffer(gl.NONE)
	gl.ReadBuffer(gl.NONE)
	gl.Disable(gl.SCISSOR_TEST)
	gl.Viewport(0, 0, i32(shadow_tex.width), i32(shadow_tex.height))
	gl.ClearDepth(1)
	gl.Clear(gl.DEPTH_BUFFER_BIT)
	st.in_shadow_pass = true
	st.in_rt_pass = false
}

// ---- generic color render target (face atlas / equirect) ----

@(private)
gl_rt_find :: proc(st: ^Gl_State, tex_id: u32) -> int {
	for e, i in st.rt_targets {
		if e.tex_id == tex_id { return i }
	}
	return -1
}

@(private)
gl_begin_rt_pass :: proc(dev: ^Device, tex: ^Texture, clear: bool, r, g, b, a: f32) {
	st := gl_state(dev)
	if st == nil || tex == nil || tex.id == 0 { return }
	idx := gl_rt_find(st, tex.id)
	if idx < 0 { return }
	rt := st.rt_targets[idx]
	// Opening a RT ends any shadow pass (GL shadow pass is only FBO state).
	st.in_shadow_pass = false
	gl.BindFramebuffer(gl.FRAMEBUFFER, rt.fbo)
	gl.DrawBuffer(gl.COLOR_ATTACHMENT0)
	gl.ReadBuffer(gl.COLOR_ATTACHMENT0)
	gl.Viewport(0, 0, i32(rt.w), i32(rt.h))
	gl.Scissor(0, 0, i32(rt.w), i32(rt.h))
	gl.Disable(gl.SCISSOR_TEST)
	st.cur_fb_h = rt.h
	st.in_rt_pass = true
	// Depth is always cleared; glClear honors both masks.
	gl.DepthMask(true)
	st.cur_depth_mask = true
	if clear {
		gl.ColorMask(true, true, true, true)
		st.cur_no_color = false
		gl.ClearColor(r, g, b, a)
	}
	gl.ClearDepth(1)
	if clear {
		gl.Clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT)
	} else {
		gl.Clear(gl.DEPTH_BUFFER_BIT)
	}
}

@(private)
gl_end_rt_pass :: proc(dev: ^Device) {
	st := gl_state(dev)
	if st == nil { return }
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	gl.Disable(gl.SCISSOR_TEST)
	gl.Viewport(0, 0, i32(st.width), i32(st.height))
	st.cur_fb_h = st.height
	st.in_rt_pass = false
}

// y is measured from the top edge (row 0 = top); GL's origin is bottom-left.
@(private)
gl_set_viewport_rect :: proc(dev: ^Device, x, y, w, h: int) {
	st := gl_state(dev)
	if st == nil { return }
	fb_h := st.cur_fb_h > 0 ? st.cur_fb_h : st.height
	gy := fb_h - y - h
	gl.Viewport(i32(x), i32(gy), i32(w), i32(h))
	gl.Scissor(i32(x), i32(gy), i32(w), i32(h))
	gl.Enable(gl.SCISSOR_TEST)
}

@(private)
gl_generate_mips :: proc(dev: ^Device, tex: ^Texture) {
	st := gl_state(dev)
	if st == nil || tex == nil || tex.id == 0 { return }
	idx := gl_rt_find(st, tex.id)
	if idx < 0 || st.rt_targets[idx].mip_levels <= 1 { return }
	// Preserve the texture-unit-0 binding cache around the bind.
	old := st.cur_tex0
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, tex.id)
	gl.GenerateMipmap(gl.TEXTURE_2D)
	gl.BindTexture(gl.TEXTURE_2D, old)
}

@(private)
gl_begin_main_pass :: proc(dev: ^Device) {
	st := gl_state(dev)
	if st.render_scale < 0.999 && st.width > 0 && st.height > 0 &&
	   gl_ensure_rt(st) {
		gl.BindFramebuffer(gl.FRAMEBUFFER, st.rt_fbo)
		gl.Viewport(0, 0, i32(st.rt_w), i32(st.rt_h))
		st.in_rt = true
		st.cur_fb_h = st.rt_h
	} else {
		gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
		gl.Viewport(0, 0, i32(st.width), i32(st.height))
		st.in_rt = false
		st.cur_fb_h = st.height
	}
	gl.Disable(gl.SCISSOR_TEST)
	gl.ClearColor(st.clear.r, st.clear.g, st.clear.b, st.clear.a)
	gl.ClearDepth(1)
	gl.Clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT)
	st.in_shadow_pass = false
	st.in_rt_pass = false
}


// ---- alpha 1.0.3 render scale (offscreen RT + composite) ----

@(private)
gl_set_render_scale :: proc(dev: ^Device, scale: f32) {
	st := gl_state(dev)
	if st != nil { st.render_scale = clamp(scale, 0.5, 1) }
}

@(private)
gl_destroy_rt :: proc(st: ^Gl_State) {
	if st.rt_fbo != 0 { gl.DeleteFramebuffers(1, &st.rt_fbo); st.rt_fbo = 0 }
	if st.rt_tex != 0 { gl.DeleteTextures(1, &st.rt_tex); st.rt_tex = 0 }
	if st.rt_depth != 0 {
		gl.DeleteRenderbuffers(1, &st.rt_depth); st.rt_depth = 0
	}
	st.rt_w, st.rt_h = 0, 0
}

// (Re)create the scaled colour+depth target when size changes.
// Returns false (caller renders direct) if the FBO is incomplete.
@(private)
gl_ensure_rt :: proc(st: ^Gl_State) -> bool {
	w := max(int(f32(st.width) * st.render_scale + 0.5), 1)
	h := max(int(f32(st.height) * st.render_scale + 0.5), 1)
	if st.rt_fbo != 0 && st.rt_w == w && st.rt_h == h { return true }
	gl_destroy_rt(st)
	gl.GenTextures(1, &st.rt_tex)
	gl.BindTexture(gl.TEXTURE_2D, st.rt_tex)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE)
	gl.TexParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE)
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, i32(w), i32(h), 0,
		gl.RGBA, gl.UNSIGNED_BYTE, nil)
	gl.GenRenderbuffers(1, &st.rt_depth)
	gl.BindRenderbuffer(gl.RENDERBUFFER, st.rt_depth)
	gl.RenderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT24,
		i32(w), i32(h))
	gl.GenFramebuffers(1, &st.rt_fbo)
	gl.BindFramebuffer(gl.FRAMEBUFFER, st.rt_fbo)
	gl.FramebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0,
		gl.TEXTURE_2D, st.rt_tex, 0)
	gl.FramebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT,
		gl.RENDERBUFFER, st.rt_depth)
	ok := gl.CheckFramebufferStatus(gl.FRAMEBUFFER) ==
		gl.FRAMEBUFFER_COMPLETE
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	st.cur_tex0 = 0
	if !ok {
		fmt.eprintf("[rhi/gl] render-scale FBO incomplete, direct\n")
		gl_destroy_rt(st)
		st.render_scale = 1
		return false
	}
	st.rt_w, st.rt_h = w, h
	fmt.printf("[rhi/gl] render-scale RT %dx%d (scale %.2f of %dx%d)\n",
		w, h, st.render_scale, st.width, st.height)
	return true
}

GL_BLIT_VS :: "#version 450 core\nlayout(location=0) in vec2 pos;\nlayout(location=1) in vec2 uv;\nout vec2 v_uv;\nvoid main(){ v_uv=uv; gl_Position=vec4(pos,0.0,1.0); }\n"
GL_BLIT_FS :: "#version 450 core\nuniform sampler2D u_tex;\nin vec2 v_uv;\nout vec4 frag;\nvoid main(){ frag=texture(u_tex,v_uv); }\n"

// Composite the scaled 3D target to the native framebuffer
// (linear upscale via a fullscreen quad; works into an MSAA
// default framebuffer, unlike a raw blit). UI draws after this.
@(private)
gl_begin_ui_pass :: proc(dev: ^Device) {
	st := gl_state(dev)
	if st == nil || !st.in_rt { return }
	st.in_rt = false
	if st.blit_prog == 0 {
		vs, _ := compile_shader(gl.VERTEX_SHADER, GL_BLIT_VS)
		fs, _ := compile_shader(gl.FRAGMENT_SHADER, GL_BLIT_FS)
		st.blit_prog = gl.CreateProgram()
		gl.AttachShader(st.blit_prog, vs)
		gl.AttachShader(st.blit_prog, fs)
		gl.LinkProgram(st.blit_prog)
		gl.DeleteShader(vs)
		gl.DeleteShader(fs)
		verts := [24]f32{-1, -1, 0, 0, 1, -1, 1, 0, 1, 1, 1, 1,
			-1, -1, 0, 0, 1, 1, 1, 1, -1, 1, 0, 1}
		gl.GenVertexArrays(1, &st.blit_vao)
		gl.BindVertexArray(st.blit_vao)
		gl.GenBuffers(1, &st.blit_vbo)
		gl.BindBuffer(gl.ARRAY_BUFFER, st.blit_vbo)
		gl.BufferData(gl.ARRAY_BUFFER, size_of(verts), &verts[0],
			gl.STATIC_DRAW)
		gl.EnableVertexAttribArray(0)
		gl.VertexAttribPointer(0, 2, gl.FLOAT, gl.FALSE, 16, uintptr(0))
		gl.EnableVertexAttribArray(1)
		gl.VertexAttribPointer(1, 2, gl.FLOAT, gl.FALSE, 16, uintptr(8))
		gl.BindVertexArray(0)
	}
	gl.BindFramebuffer(gl.FRAMEBUFFER, 0)
	gl.Viewport(0, 0, i32(st.width), i32(st.height))
	gl.Disable(gl.DEPTH_TEST)
	gl.Disable(gl.BLEND)
	gl.Disable(gl.CULL_FACE)
	gl.UseProgram(st.blit_prog)
	gl.ActiveTexture(gl.TEXTURE0)
	gl.BindTexture(gl.TEXTURE_2D, st.rt_tex)
	gl.Uniform1i(gl.GetUniformLocation(st.blit_prog, "u_tex"), 0)
	gl.BindVertexArray(st.blit_vao)
	gl.DrawArrays(gl.TRIANGLES, 0, 6)
	gl.BindVertexArray(0)
	// Invalidate the draw state cache: program/texture/VAO and
	// fixed-function state no longer match what gl_draw cached.
	st.cur_prog = 0
	st.cur_tex0 = 0
	st.cur_vao = 0
	st.state_valid = false
}

@(private)
gl_end_frame :: proc(dev: ^Device) {
	st := gl_state(dev)
	if st != nil && st.swap_proc != nil { st.swap_proc(st.swap_user) }
}

@(private)
gl_shutdown :: proc(dev: ^Device) {
	st := gl_state(dev)
	if st != nil {
		for e in st.vao_cache { vao := e.vao; gl.DeleteVertexArrays(1, &vao) }
		delete(st.vao_cache)
		if st.shadow_fbo != 0 { gl.DeleteFramebuffers(1, &st.shadow_fbo) }
		for rt in st.rt_targets {
			if rt.fbo != 0 { f := rt.fbo; gl.DeleteFramebuffers(1, &f) }
			if rt.depth_rb != 0 {
				rb := rt.depth_rb
				gl.DeleteRenderbuffers(1, &rb)
			}
		}
		delete(st.rt_targets)
		gl_destroy_rt(st)
		if st.blit_prog != 0 { gl.DeleteProgram(st.blit_prog) }
		if st.blit_vao != 0 { gl.DeleteVertexArrays(1, &st.blit_vao) }
		if st.blit_vbo != 0 { gl.DeleteBuffers(1, &st.blit_vbo) }
		free(st)
		dev.impl = nil
	}
}

// ReadPixels returns bottom row first; flip to the capture contract
// (row 0 = top). Must be called before end_frame (back buffer).
@(private)
gl_capture :: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool) {
	st := gl_state(dev)
	if st == nil || st.width <= 0 || st.height <= 0 { return nil, 0, 0, false }
	w, h = st.width, st.height
	raw := make([]u8, w * h * 4)
	gl.ReadPixels(0, 0, i32(w), i32(h), gl.RGBA, gl.UNSIGNED_BYTE, raw_data(raw))
	pixels = make([]u8, w * h * 4)
	row := w * 4
	for y in 0 ..< h {
		copy(pixels[y * row:(y + 1) * row], raw[(h - 1 - y) * row:(h - y) * row])
	}
	delete(raw)
	return pixels, w, h, true
}

@(private)
gl_set_viewport :: proc(dev: ^Device, w, h: int) {
	st := gl_state(dev)
	if st != nil {
		st.width, st.height = w, h
	}
	if st == nil || !st.in_shadow_pass {
		gl.Viewport(0, 0, i32(w), i32(h))
	}
}

@(private)
gl_set_frame_uniforms :: proc(dev: ^Device, fu: ^Frame_Uniforms) {
	gl_state(dev).frame = fu^
}

@(private)
gl_set_shadow_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := gl_state(dev)
	st.shadow_tex_id = tex != nil ? tex.id : 0
}

@(private)
gl_set_shadow_far_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := gl_state(dev)
	st.shadow_far_tex_id = tex != nil ? tex.id : 0
}

@(private)
gl_set_env_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := gl_state(dev)
	st.env_tex_id = tex != nil ? tex.id : 0
}

@(private)
gl_set_anisotropy :: proc(dev: ^Device, level: f32) {
	gl_state(dev).aniso = level
}

// Apply the frame block to the currently bound program (unknown uniform
// names resolve to -1 and are skipped, e.g. sky/shadow programs).
@(private)
gl_apply_frame_uniforms :: proc(st: ^Gl_State, prog: u32) {
	f := &st.frame
	names := [20]cstring{"u_light_vp", "u_sun_dir", "u_sun_color", "u_ambient",
		"u_fog_color", "u_fog_params", "u_cam_pos", "u_sky_horizon", "u_sky_zenith", "u_grade",
		"u_light_vp_far", "u_cascade", "u_env_params", "u_frontend", "u_tune", "u_tune2", "u_tune3", "u_tune4", "u_sky_cloud", "u_tune5"}
	locs: ^[20]i32
	for i in 0 ..< st.loc_cache_n {
		if st.loc_cache[i].prog == prog { locs = &st.loc_cache[i].locs; break }
	}
	if locs == nil {
		if st.loc_cache_n >= len(st.loc_cache) { return }
		entry := &st.loc_cache[st.loc_cache_n]
		st.loc_cache_n += 1
		entry.prog = prog
		for name, i in names { entry.locs[i] = gl.GetUniformLocation(prog, name) }
		locs = &entry.locs
	}
	if locs[0] >= 0 { gl.UniformMatrix4fv(locs[0], 1, false, &f.light_vp[0]) }
	if locs[10] >= 0 { gl.UniformMatrix4fv(locs[10], 1, false, &f.light_vp_far[0]) }
	if locs[11] >= 0 { gl.Uniform4f(locs[11], f.cascade.x, f.cascade.y, f.cascade.z, f.cascade.w) }
	if locs[12] >= 0 { gl.Uniform4f(locs[12], f.env.x, f.env.y, f.env.z, f.env.w) }
	if locs[13] >= 0 { gl.Uniform4f(locs[13], f.frontend.x, f.frontend.y, f.frontend.z, f.frontend.w) }
	if locs[14] >= 0 { gl.Uniform4f(locs[14], f.tune.x, f.tune.y, f.tune.z, f.tune.w) }
	if locs[15] >= 0 { gl.Uniform4f(locs[15], f.tune2.x, f.tune2.y, f.tune2.z, f.tune2.w) }
	if locs[16] >= 0 { gl.Uniform4f(locs[16], f.tune3.x, f.tune3.y, f.tune3.z, f.tune3.w) }
	if locs[17] >= 0 { gl.Uniform4f(locs[17], f.tune4.x, f.tune4.y, f.tune4.z, f.tune4.w) }
	if locs[18] >= 0 { gl.Uniform4f(locs[18], f.sky_cloud.x, f.sky_cloud.y, f.sky_cloud.z, f.sky_cloud.w) }
	if locs[19] >= 0 { gl.Uniform4f(locs[19], f.tune5.x, f.tune5.y, f.tune5.z, f.tune5.w) }
	vecs := [9][4]f32{f.sun_dir, f.sun_color, f.ambient, f.fog_color,
		f.fog_params, f.cam_pos, f.sky_horizon, f.sky_zenith, f.grade}
	for v, i in vecs {
		if locs[i + 1] >= 0 { gl.Uniform4f(locs[i + 1], v.x, v.y, v.z, v.w) }
	}
}

@(private)
gl_draw :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture) {
	gl_draw_range(dev, pipe, vbuf, ibuf, 0, index_count, tex)
}

@(private)
gl_draw_range :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_offset, index_count: int, tex: ^Texture) {
	st := gl_state(dev)
	// VAO cache: attribs+element buffer captured once per buffer pair.
	vao: u32 = 0
	for e in st.vao_cache {
		if e.vbuf == vbuf.id && e.ibuf == ibuf.id && e.stride == pipe.stride {
			vao = e.vao
			break
		}
	}
	if vao == 0 {
		gl.GenVertexArrays(1, &vao)
		gl.BindVertexArray(vao)
		gl.BindBuffer(gl.ARRAY_BUFFER, vbuf.id)
		for attr in pipe.attrs {
			gl.EnableVertexAttribArray(u32(attr.location))
			gl.VertexAttribPointer(u32(attr.location), i32(attr.components), gl.FLOAT, false, i32(pipe.stride), uintptr(attr.offset))
		}
		if ibuf.id != 0 { gl.BindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibuf.id) }
		append(&st.vao_cache, struct { vbuf, ibuf, vao: u32, stride: int }{vbuf.id, ibuf.id, vao, pipe.stride})
		st.cur_vao = vao
	} else if st.cur_vao != vao {
		gl.BindVertexArray(vao)
		st.cur_vao = vao
	}
	gl_use_program(st, pipe.program.id)
	gl_apply_frame_uniforms(st, pipe.program.id)
	depth_mask := !pipe.depth_write_disable
	if !st.state_valid || st.cur_depth_test != pipe.depth_test ||
		st.cur_depth_lequal != pipe.depth_lequal {
		if pipe.depth_test {
			gl.Enable(gl.DEPTH_TEST)
			gl.DepthFunc(pipe.depth_lequal ? gl.LEQUAL : gl.LESS)
		} else {
			gl.Disable(gl.DEPTH_TEST)
		}
		st.cur_depth_test = pipe.depth_test
		st.cur_depth_lequal = pipe.depth_lequal
	}
	if !st.state_valid || st.cur_depth_mask != depth_mask {
		gl.DepthMask(depth_mask)
		st.cur_depth_mask = depth_mask
	}
	if !st.state_valid || st.cur_no_color != pipe.no_color_write {
		gl.ColorMask(!pipe.no_color_write, !pipe.no_color_write,
			!pipe.no_color_write, !pipe.no_color_write)
		st.cur_no_color = pipe.no_color_write
	}
	if !st.state_valid || st.cur_bias != pipe.depth_bias {
		if pipe.depth_bias != 0 {
			gl.Enable(gl.POLYGON_OFFSET_FILL)
			gl.PolygonOffset(pipe.depth_bias, pipe.depth_bias * 4)
		} else {
			gl.Disable(gl.POLYGON_OFFSET_FILL)
		}
		st.cur_bias = pipe.depth_bias
	}
	if !st.state_valid || st.cur_blend != pipe.blend {
		if pipe.blend {
			gl.Enable(gl.BLEND)
			gl.BlendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA)
		} else {
			gl.Disable(gl.BLEND)
		}
		st.cur_blend = pipe.blend
	}
	if !st.state_valid || st.cur_cull != pipe.cull_back {
		if pipe.cull_back {
			gl.Enable(gl.CULL_FACE)
			gl.CullFace(gl.BACK)
		} else {
			gl.Disable(gl.CULL_FACE)
		}
		st.cur_cull = pipe.cull_back
	}
	st.state_valid = true
	if tex != nil && tex.id != 0 && st.cur_tex0 != tex.id {
		gl.ActiveTexture(gl.TEXTURE0)
		gl.BindTexture(gl.TEXTURE_2D, tex.id)
		st.cur_tex0 = tex.id
	}
	if st.shadow_tex_id != 0 && !st.in_shadow_pass && st.cur_tex1 != st.shadow_tex_id {
		gl.ActiveTexture(gl.TEXTURE1)
		gl.BindTexture(gl.TEXTURE_2D, st.shadow_tex_id)
		gl.ActiveTexture(gl.TEXTURE0)
		st.cur_tex1 = st.shadow_tex_id
	}
	if st.shadow_far_tex_id != 0 && !st.in_shadow_pass && st.cur_tex2 != st.shadow_far_tex_id {
		gl.ActiveTexture(gl.TEXTURE2)
		gl.BindTexture(gl.TEXTURE_2D, st.shadow_far_tex_id)
		gl.ActiveTexture(gl.TEXTURE0)
		st.cur_tex2 = st.shadow_far_tex_id
	}
	if st.env_tex_id != 0 && !st.in_shadow_pass && st.cur_tex3 != st.env_tex_id {
		gl.ActiveTexture(gl.TEXTURE3)
		gl.BindTexture(gl.TEXTURE_2D, st.env_tex_id)
		gl.ActiveTexture(gl.TEXTURE0)
		st.cur_tex3 = st.env_tex_id
	}
	if ibuf.id != 0 {
		gl.DrawElements(gl.TRIANGLES, i32(index_count), gl.UNSIGNED_INT, rawptr(uintptr(index_offset * 4)))
	} else {
		gl.DrawArrays(gl.TRIANGLES, i32(index_offset), i32(index_count))
	}
}

@(private)
gl_uniform_mat4 :: proc(dev: ^Device, prog: Program, name: cstring, m: ^[16]f32) {
	st := gl_state(dev)
	gl_use_program(st, prog.id)
	loc := gl_uniform_loc(st, prog.id, name)
	if loc >= 0 { gl.UniformMatrix4fv(loc, 1, false, &m[0]) }
}

@(private)
gl_uniform_vec4 :: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32) {
	st := gl_state(dev)
	gl_use_program(st, prog.id)
	loc := gl_uniform_loc(st, prog.id, name)
	if loc >= 0 { gl.Uniform4f(loc, v.x, v.y, v.z, v.w) }
}

@(private)
gl_uniform_vec3 :: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32) {
	st := gl_state(dev)
	gl_use_program(st, prog.id)
	loc := gl_uniform_loc(st, prog.id, name)
	if loc >= 0 { gl.Uniform3f(loc, v.x, v.y, v.z) }
}

@(private)
gl_uniform_f32 :: proc(dev: ^Device, prog: Program, name: cstring, v: f32) {
	st := gl_state(dev)
	gl_use_program(st, prog.id)
	loc := gl_uniform_loc(st, prog.id, name)
	if loc >= 0 { gl.Uniform1f(loc, v) }
}

@(private)
gl_uniform_i32 :: proc(dev: ^Device, prog: Program, name: cstring, v: i32) {
	st := gl_state(dev)
	gl_use_program(st, prog.id)
	loc := gl_uniform_loc(st, prog.id, name)
	if loc >= 0 { gl.Uniform1i(loc, v) }
}
