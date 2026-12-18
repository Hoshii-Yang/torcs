// RHI: backend-agnostic rendering interface.
// Backends: OpenGL 4.6 (implemented), Vulkan / D3D11 (interface reserved,
// implemented in later iterations per IMPLEMENT_PLAN Phase 5).
package rhi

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
	// vtable filled by backend init
	create_buffer:  proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer,
	destroy_buffer: proc(dev: ^Device, buf: ^Buffer),
	create_texture_rgba: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture,
	destroy_texture: proc(dev: ^Device, tex: ^Texture),
	create_program: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool),
	destroy_program: proc(dev: ^Device, prog: ^Program),
	begin_frame: proc(dev: ^Device, clear_r, clear_g, clear_b, clear_a: f32),
	set_viewport: proc(dev: ^Device, w, h: int),
	draw: proc(dev: ^Device, pipe: ^Pipeline, vbuf: Buffer, ibuf: Buffer, index_count: int, tex: ^Texture),
	set_uniform_mat4: proc(dev: ^Device, prog: Program, name: cstring, m: ^[16]f32),
	set_uniform_vec4: proc(dev: ^Device, prog: Program, name: cstring, v: [4]f32),
	set_uniform_vec3: proc(dev: ^Device, prog: Program, name: cstring, v: [3]f32),
	set_uniform_f32: proc(dev: ^Device, prog: Program, name: cstring, v: f32),
	set_uniform_i32: proc(dev: ^Device, prog: Program, name: cstring, v: i32),
}

// Reserved backend constructors (Phase 5). Return ok=false until implemented.
init_vulkan :: proc(dev: ^Device) -> bool {
	dev.backend = .Vulkan
	return false
}

init_d3d11 :: proc(dev: ^Device) -> bool {
	dev.backend = .D3D11
	return false
}
