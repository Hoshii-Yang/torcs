// Loader for TORCS/Speed Dreams .acc models (AC3D text + TORCS
// extension; SURF low nibble 4 = triangle strip, 0 = fan, 0x20 =
// double-sided). Vertices carry position+normal;
// surface refs carry vertex index + up to 4 UV sets (base/tiled/skids/shad),
// we keep the first UV set. Model space: x forward?, y up, z lateral as
// authored; caller transforms to world (x east, y north, z up).
package assets

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"

Acc_Vertex :: struct {
	pos:    [3]f32,
	normal: [3]f32,
	uv:     [2]f32,
}

Acc_Mesh :: struct {
	vertices: [dynamic]Acc_Vertex, // expanded triangles (non-indexed)
	texture:  string, // first texture name seen, owned
	objects:  int,
}

load_acc :: proc(path: string, allocator := context.allocator) -> (mesh: Acc_Mesh, ok: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil { return {}, false }
	defer delete(data, allocator)
	return parse_acc(string(data), allocator)
}

parse_acc :: proc(text: string, allocator := context.allocator) -> (mesh: Acc_Mesh, ok: bool) {
	mesh.vertices = make([dynamic]Acc_Vertex, allocator)
	lines := strings.split_lines(text, allocator)
	defer delete(lines, allocator)
	if len(lines) == 0 || !strings.has_prefix(lines[0], "AC3D") { return mesh, false }

	verts: [dynamic][6]f32
	defer delete(verts)
	refs: [dynamic]Acc_Vertex // reused per SURF (clear, not realloc)
	defer delete(refs)
	i := 1
	for i < len(lines) {
		line := strings.trim_space(lines[i])
		i += 1
		switch {
		case strings.has_prefix(line, "OBJECT"):
			mesh.objects += 1
			clear(&verts)
		case strings.has_prefix(line, "texture "):
			if mesh.texture == "" {
				// texture "name.png" base
				if q1 := strings.index(line, "\""); q1 >= 0 {
					rest := line[q1+1:]
					if q2 := strings.index(rest, "\""); q2 >= 0 {
						mesh.texture = strings.clone(rest[:q2], allocator)
					}
				}
			}
		case strings.has_prefix(line, "numvert "):
			n, _ := strconv.parse_int(strings.trim_space(line[len("numvert "):]))
			clear(&verts)
			for k in 0..<n {
				if i >= len(lines) { break }
				f := fields(lines[i]); i += 1
				v: [6]f32
				for j in 0..<min(6, len(f)) {
					x, _ := strconv.parse_f32(f[j])
					v[j] = x
				}
				append(&verts, v)
				delete(f)
			}
		case strings.has_prefix(line, "SURF "):
			flags_str := strings.trim_space(line[len("SURF "):])
			flags, _ := strconv.parse_int(flags_str, 0)
			// next lines: mat N / refs N / ref lines
			clear(&refs)
			for i < len(lines) {
				l2 := strings.trim_space(lines[i]); i += 1
				if strings.has_prefix(l2, "refs ") {
					n, _ := strconv.parse_int(strings.trim_space(l2[len("refs "):]))
					for k in 0..<n {
						if i >= len(lines) { break }
						f := fields(lines[i]); i += 1
						if len(f) >= 1 {
							idx, _ := strconv.parse_int(f[0])
							if idx >= 0 && idx < len(verts) {
								v := verts[idx]
								uv: [2]f32
								if len(f) >= 3 {
									uv.x, _ = strconv.parse_f32(f[1])
									uv.y, _ = strconv.parse_f32(f[2])
								}
								append(&refs, Acc_Vertex{{v[0], v[1], v[2]}, {v[3], v[4], v[5]}, uv})
							}
						}
						delete(f)
					}
					break
				}
			}
			is_strip := flags & 0x0F == 4
			if is_strip {
				for k in 2..<len(refs) {
					if k % 2 == 0 {
						append_tri(&mesh, refs[k-2], refs[k-1], refs[k])
					} else {
						append_tri(&mesh, refs[k-1], refs[k-2], refs[k])
					}
				}
			} else {
				// polygon fan
				for k in 2..<len(refs) {
					append_tri(&mesh, refs[0], refs[k-1], refs[k])
				}
			}
		}
	}
	return mesh, len(mesh.vertices) > 0
}

// append_tri appends one expanded triangle. Plain .ac files carry
// no per-vertex normals (numvert lines have 3 fields, not 6), which
// left zero normals and flat-black lighting (fix3: the two .ac-only
// cars); zero-normal vertices get the face normal instead. Authored
// .acc normals are kept untouched.
@(private)
append_tri :: proc(mesh: ^Acc_Mesh, a, b, c: Acc_Vertex) {
	a, b, c := a, b, c
	zero :: proc(n: [3]f32) -> bool { return n.x == 0 && n.y == 0 && n.z == 0 }
	if zero(a.normal) || zero(b.normal) || zero(c.normal) {
		u := [3]f32{b.pos.x - a.pos.x, b.pos.y - a.pos.y, b.pos.z - a.pos.z}
		v := [3]f32{c.pos.x - a.pos.x, c.pos.y - a.pos.y, c.pos.z - a.pos.z}
		n := [3]f32{u.y * v.z - u.z * v.y,
		             u.z * v.x - u.x * v.z,
		             u.x * v.y - u.y * v.x}
		len2 := n.x * n.x + n.y * n.y + n.z * n.z
		if len2 > 0 {
			inv := 1 / math.sqrt(len2)
			n = {n.x * inv, n.y * inv, n.z * inv}
			if zero(a.normal) { a.normal = n }
			if zero(b.normal) { b.normal = n }
			if zero(c.normal) { c.normal = n }
		}
	}
	append(&mesh.vertices, a, b, c)
}


fields :: proc(line: string) -> []string {
	return strings.fields(line)
}

destroy_acc :: proc(mesh: ^Acc_Mesh, allocator := context.allocator) {
	delete(mesh.vertices)
	if mesh.texture != "" { delete(mesh.texture, allocator) }
	mesh^ = {}
}
