// OpenGL 4.6 backend for the RHI. Requires a current GL 4.6 core context;
// call init_gl46 with the platform proc-address loader (e.g. SDL3 GL_GetProcAddress).
package rhi

import gl "vendor:OpenGL"
import "core:fmt"
import "core:strings"

@(private)
Gl_State :: struct {
	swap_proc: Swap_Proc,
	swap_user: rawptr,
	width, height: int, // last set_viewport, for capture
}

init_gl46 :: proc(dev: ^Device, set_proc_address: gl.Set_Proc_Address_Type,
	swap_proc: Swap_Proc = nil, swap_user: rawptr = nil) -> bool {
	gl.load_up_to(4, 6, set_proc_address)
	dev.backend = .OpenGL46
	st := new(Gl_State)
	st.swap_proc = swap_proc
	st.swap_user = swap_user
	dev.impl = st
	dev.create_buffer = gl_create_buffer
	dev.destroy_buffer = gl_destroy_buffer
	dev.create_texture_rgba = gl_create_texture
	dev.destroy_texture = gl_destroy_texture
	dev.create_program = gl_create_program
	dev.destroy_program = gl_destroy_program
	dev.begin_frame = gl_begin_frame
	dev.end_frame = gl_end_frame
	dev.shutdown = gl_shutdown
	dev.capture = gl_capture
	dev.set_viewport = gl_set_viewport
	dev.draw = gl_draw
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
gl_create_buffer :: proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer {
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
	gl.TexImage2D(gl.TEXTURE_2D, 0, gl.RGBA8, i32(w), i32(h), 0, gl.RGBA, gl.UNSIGNED_BYTE, raw_data(pixels))
	gl.GenerateMipmap(gl.TEXTURE_2D)
	gl.BindTexture(gl.TEXTURE_2D, 0)
	return Texture{id = id, width = w, height = h}
}

@(private)
gl_destroy_texture :: proc(dev: ^Device, tex: ^Texture) {
	if tex.id != 0 {
		gl.DeleteTextures(1, &tex.id)
		tex.id = 0
	}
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
	return Program{id = prog}, true
}

@(private)
gl_destroy_program :: proc(dev: ^Device, prog: ^Program) {
	if prog.id != 0 {
		gl.DeleteProgram(prog.id)
		prog.id = 0
	}
}

@(private)
gl_begin_frame :: proc(dev: ^Device, r, g, b, a: f32) {
	gl.ClearColor(r, g, b, a)
	gl.Clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT)
}

@(private)
gl_end_frame :: proc(dev: ^Device) {
	st := (^Gl_State)(dev.impl)
	if st != nil && st.swap_proc != nil { st.swap_proc(st.swap_user) }
}

@(private)
gl_shutdown :: proc(dev: ^Device) {
	if dev.impl != nil {
		free((^Gl_State)(dev.impl))
		dev.impl = nil
	}
}

// ReadPixels returns bottom row first; flip to the capture contract
// (row 0 = top). Must be called before end_frame (back buffer).
@(private)
gl_capture :: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool) {
	st := (^Gl_State)(dev.impl)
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
	if st := (^Gl_State)(dev.impl); st != nil {
		st.width, st.height = w, h
	}
	gl.Viewport(0, 0, i32(w), i32(h))
}

@(private)
gl_draw :: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture) {
	if pipe.vao == 0 {
		gl.GenVertexArrays(1, &pipe.vao)
	}
	gl.BindVertexArray(pipe.vao)
	gl.UseProgram(pipe.program.id)
	if pipe.depth_test { gl.Enable(gl.DEPTH_TEST) } else { gl.Disable(gl.DEPTH_TEST) }
	if pipe.blend {
		gl.Enable(gl.BLEND)
		gl.BlendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA)
	} else {
		gl.Disable(gl.BLEND)
	}
	if pipe.cull_back {
		gl.Enable(gl.CULL_FACE)
		gl.CullFace(gl.BACK)
	} else {
		gl.Disable(gl.CULL_FACE)
	}
	gl.BindBuffer(gl.ARRAY_BUFFER, vbuf.id)
	for attr in pipe.attrs {
		gl.EnableVertexAttribArray(u32(attr.location))
		gl.VertexAttribPointer(u32(attr.location), i32(attr.components), gl.FLOAT, false, i32(pipe.stride), uintptr(attr.offset))
	}
	if tex != nil && tex.id != 0 {
		gl.ActiveTexture(gl.TEXTURE0)
		gl.BindTexture(gl.TEXTURE_2D, tex.id)
	}
	if ibuf.id != 0 {
		gl.BindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibuf.id)
		gl.DrawElements(gl.TRIANGLES, i32(index_count), gl.UNSIGNED_INT, nil)
	} else {
		gl.DrawArrays(gl.TRIANGLES, 0, i32(index_count))
	}
	gl.BindVertexArray(0)
}

@(private)
gl_uniform_mat4 :: proc(dev: ^Device, prog: Program, name: cstring, m: ^[16]f32) {
	gl.UseProgram(prog.id)
	loc := gl.GetUniformLocation(prog.id, name)
	if loc >= 0 { gl.UniformMatrix4fv(loc, 1, false, &m[0]) }
}

@(private)
gl_uniform_vec4 :: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32) {
	gl.UseProgram(prog.id)
	loc := gl.GetUniformLocation(prog.id, name)
	if loc >= 0 { gl.Uniform4f(loc, v.x, v.y, v.z, v.w) }
}

@(private)
gl_uniform_vec3 :: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32) {
	gl.UseProgram(prog.id)
	loc := gl.GetUniformLocation(prog.id, name)
	if loc >= 0 { gl.Uniform3f(loc, v.x, v.y, v.z) }
}

@(private)
gl_uniform_f32 :: proc(dev: ^Device, prog: Program, name: cstring, v: f32) {
	gl.UseProgram(prog.id)
	loc := gl.GetUniformLocation(prog.id, name)
	if loc >= 0 { gl.Uniform1f(loc, v) }
}

@(private)
gl_uniform_i32 :: proc(dev: ^Device, prog: Program, name: cstring, v: i32) {
	gl.UseProgram(prog.id)
	loc := gl.GetUniformLocation(prog.id, name)
	if loc >= 0 { gl.Uniform1i(loc, v) }
}
