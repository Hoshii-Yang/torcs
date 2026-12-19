// RHI: backend-agnostic rendering interface.
// Backends: OpenGL 4.6 (gl46.odin, windowed via caller's GL context),
// Vulkan (vulkan.odin, SDL surface + swapchain when given window info,
// offscreen target otherwise), D3D11 (d3d11.odin, Windows only, offscreen
// render target until its swapchain iteration; d3d11_stub.odin elsewhere).
//
// Frame contract: set_viewport(w, h) -> begin_frame(clear) -> draws ->
// end_frame (submit + present). capture() may be called instead of /
// before end_frame to read the frame back as RGBA8 (row 0 = top of the
// image); on Vulkan it finishes and presents the frame itself, so the
// following end_frame is a safe no-op. shutdown() releases the device;
// all resources must be destroyed first.
package rhi

// Platform present callback for backends whose swap lives outside the RHI
// (GL: SDL_GL_SwapWindow). user is caller-owned.
Swap_Proc :: proc(user: rawptr)

Backend :: enum {
	OpenGL46,
	Vulkan,
	D3D11,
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
	// backend-private state (GL VAO etc.)
	vao: u32,
}

Device :: struct {
	backend: Backend,
	// Backend-private state (Vulkan/D3D11 keep their device objects and
	// resource tables here; GL is stateless and leaves it nil).
	impl: rawptr,
	// vtable filled by backend init
	create_buffer:  proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer,
	destroy_buffer: proc(dev: ^Device, buf: ^Buffer),
	create_texture_rgba: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture,
	destroy_texture: proc(dev: ^Device, tex: ^Texture),
	create_program: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool),
	destroy_program: proc(dev: ^Device, prog: ^Program),
	begin_frame: proc(dev: ^Device, clear_r, clear_g, clear_b, clear_a: f32),
	end_frame: proc(dev: ^Device), // submit + present (see frame contract)
	shutdown: proc(dev: ^Device),
	// RGBA8 readback of the current frame, row 0 = top; caller deletes.
	capture: proc(dev: ^Device) -> (pixels: []u8, w, h: int, ok: bool),
	set_viewport: proc(dev: ^Device, w, h: int),
	draw: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture),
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
