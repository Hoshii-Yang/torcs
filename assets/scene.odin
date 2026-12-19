// Track scene loader for TORCS/Speed Dreams .acc/.ac files.
//
// A track directory holds one main scene file (<id>.acc, or <id>.ac for
// legacy TORCS tracks) containing the whole environment: road surface,
// terrain, buildings, grandstands, trees, barriers. ACC is AC3D text
// plus the TORCS extension (6-float vertices with normals, up to 4 UV
// sets per ref, `texture "x" base|tiled|skids|shad` lines -- only the
// base map is kept). Plain AC has 3-float vertices and one UV set.
//
// SURF flags (upstream grloadac.cpp): low nibble is the primitive type
// (0 = triangle fan, 4 = triangle strip, 1/2 = lines, skipped),
// 0x10 = shaded, 0x20 = double-sided (disable back-face culling).
//
// Output vertices are expanded triangles in world coordinates
// (x east, y north, z up; scene space is x, y-up, z, so the transform
// is (x, -z, y), same as car models), grouped into batches by
// (texture, double-sided, translucent) so the client can merge each
// batch into one static buffer. Material rgb is carried per-vertex;
// translucent materials (trans > 0) form blend batches.
package assets

import "core:os"
import "core:strconv"
import "core:strings"

Scene_Vertex :: struct {
	pos:    [3]f32, // world: x east, y north, z up
	normal: [3]f32, // world, zero when the file has no normals
	uv:     [2]f32, // raw AC3D uv (origin bottom-left)
	color:  [3]f32, // material rgb
}

Scene_Batch :: struct {
	texture:     string, // base texture name, "" = untextured; owned
	double_side: bool,
	blend:       bool, // material trans > 0
	// ACC material lighting coefficients (Phase 9): batches are keyed
	// by material too, so these are uniform per batch.
	mat_rgb:     [3]f32,
	mat_amb:     [3]f32,
	mat_emis:    [3]f32,
	mat_spec:    [3]f32,
	mat_shi:     f32,
	vertices:    [dynamic]Scene_Vertex, // expanded triangles
	bounds_min:  [3]f32,
	bounds_max:  [3]f32,
}

Scene :: struct {
	batches:    [dynamic]Scene_Batch,
	objects:    int, // OBJECT poly count
	surfaces:   int, // SURF count (including skipped line types)
	triangles:  int,
	bounds_min: [3]f32,
	bounds_max: [3]f32,
}

@(private)
Scene_Material :: struct {
	rgb:   [3]f32,
	amb:   [3]f32,
	emis:  [3]f32,
	spec:  [3]f32,
	shi:   f32,
	trans: f32,
}

DEFAULT_MATERIAL :: Scene_Material {
	rgb = {1, 1, 1}, amb = {0.6, 0.6, 0.6}, spec = {0.05, 0.05, 0.05}, shi = 50,
}

load_scene :: proc(path: string, allocator := context.allocator) -> (scene: Scene, ok: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil { return {}, false }
	defer delete(data, allocator)
	return parse_scene(string(data), allocator)
}

parse_scene :: proc(text: string, allocator := context.allocator) -> (scene: Scene, ok: bool) {
	scene.batches = make([dynamic]Scene_Batch, allocator)
	scene.bounds_min = {1e9, 1e9, 1e9}
	scene.bounds_max = {-1e9, -1e9, -1e9}
	lines := strings.split_lines(text, allocator)
	defer delete(lines, allocator)
	if len(lines) == 0 || !strings.has_prefix(lines[0], "AC3D") { return scene, false }

	materials: [dynamic]Scene_Material
	defer delete(materials)
	batch_index := make(map[string]int, allocator)
	defer {
		for k in batch_index { delete(k, allocator) }
		delete(batch_index)
	}

	// Per-object state, reset on OBJECT.
	verts: [dynamic][6]f32 // pos + normal in scene space
	defer delete(verts)
	obj_texture := ""
	obj_loc: [3]f32
	texrep := [2]f32{1, 1}
	texoff: [2]f32

	refs: [dynamic]Scene_Vertex
	defer delete(refs)

	i := 1
	for i < len(lines) {
		line := strings.trim_space(lines[i])
		i += 1
		switch {
		case strings.has_prefix(line, "MATERIAL "):
			append(&materials, parse_material(line))
		case strings.has_prefix(line, "OBJECT"):
			if strings.has_prefix(line, "OBJECT poly") { scene.objects += 1 }
			clear(&verts)
			obj_texture = ""
			obj_loc = {}
			texrep = {1, 1}
			texoff = {}
		case strings.has_prefix(line, "texture "):
			// texture "name.png" base|tiled|skids|shad, or plain
			// texture "name.png" in AC files. Keep only base/plain.
			if name, keep := parse_texture_line(line); keep {
				obj_texture = name
			}
		case strings.has_prefix(line, "loc "):
			f := scan_floats(line[len("loc "):], 3)
			obj_loc = {f[0], f[1], f[2]}
		case strings.has_prefix(line, "texrep "):
			f := scan_floats(line[len("texrep "):], 2)
			texrep = {f[0], f[1]}
		case strings.has_prefix(line, "texoff "):
			f := scan_floats(line[len("texoff "):], 2)
			texoff = {f[0], f[1]}
		case strings.has_prefix(line, "numvert "):
			n := strconv.parse_int(strings.trim_space(line[len("numvert "):])) or_else 0
			clear(&verts)
			reserve(&verts, n)
			for k in 0..<n {
				if i >= len(lines) { break }
				f := scan_floats(lines[i], 6)
				i += 1
				append(&verts, [6]f32{f[0], f[1], f[2], f[3], f[4], f[5]})
			}
		case strings.has_prefix(line, "SURF "):
			scene.surfaces += 1
			flags, _ := strconv.parse_int(strings.trim_space(line[len("SURF "):]), 0)
			mat_idx := 0
			clear(&refs)
			for i < len(lines) {
				l2 := strings.trim_space(lines[i]); i += 1
				if strings.has_prefix(l2, "mat ") {
					mat_idx = strconv.parse_int(strings.trim_space(l2[len("mat "):])) or_else 0
				} else if strings.has_prefix(l2, "refs ") {
					n := strconv.parse_int(strings.trim_space(l2[len("refs "):])) or_else 0
					reserve(&refs, n)
					for k in 0..<n {
						if i >= len(lines) { break }
						idx, u, v := scan_ref(lines[i])
						i += 1
						if idx < 0 || idx >= len(verts) { continue }
						sv := verts[idx]
						append(&refs, Scene_Vertex{
							pos = {sv[0] + obj_loc.x, -(sv[2] + obj_loc.z), sv[1] + obj_loc.y},
							normal = {sv[3], -sv[5], sv[4]},
							uv = {u * texrep.x + texoff.x, v * texrep.y + texoff.y},
						})
					}
					break
				}
			}
			prim := flags & 0x0F
			if (prim != 0 && prim != 4) || len(refs) < 3 { continue }
			mat := DEFAULT_MATERIAL
			if mat_idx >= 0 && mat_idx < len(materials) { mat = materials[mat_idx] }
			batch := scene_batch(&scene, &batch_index, obj_texture,
				flags & 0x20 != 0, mat, allocator)
			emit :: proc(batch: ^Scene_Batch, scene: ^Scene, a, b, c: Scene_Vertex, rgb: [3]f32) {
				for v in ([3]Scene_Vertex{a, b, c}) {
					v := v
					v.color = rgb
					append(&batch.vertices, v)
					for ax in 0..<3 {
						batch.bounds_min[ax] = min(batch.bounds_min[ax], v.pos[ax])
						batch.bounds_max[ax] = max(batch.bounds_max[ax], v.pos[ax])
						scene.bounds_min[ax] = min(scene.bounds_min[ax], v.pos[ax])
						scene.bounds_max[ax] = max(scene.bounds_max[ax], v.pos[ax])
					}
				}
				scene.triangles += 1
			}
			if prim == 4 { // triangle strip
				for k in 2..<len(refs) {
					if k % 2 == 0 {
						emit(batch, &scene, refs[k-2], refs[k-1], refs[k], mat.rgb)
					} else {
						emit(batch, &scene, refs[k-1], refs[k-2], refs[k], mat.rgb)
					}
				}
			} else { // triangle fan
				for k in 2..<len(refs) {
					emit(batch, &scene, refs[0], refs[k-1], refs[k], mat.rgb)
				}
			}
		}
	}
	return scene, scene.triangles > 0
}

@(private)
scene_batch :: proc(scene: ^Scene, index: ^map[string]int, texture: string,
	double_side: bool, mat: Scene_Material, allocator := context.allocator) -> ^Scene_Batch {
	blend := mat.trans > 0.01
	// Material coefficients join the key (rounded to 1/256 steps via
	// the raw bytes) so per-batch lighting uniforms stay exact.
	mat_key := transmute([size_of(Scene_Material)]byte)mat
	key := strings.concatenate({texture, double_side ? "|d" : "|s", blend ? "|b" : "|o",
		string(mat_key[:])}, context.temp_allocator)
	if idx, found := index[key]; found {
		return &scene.batches[idx]
	}
	append(&scene.batches, Scene_Batch{
		texture = strings.clone(texture, allocator),
		double_side = double_side,
		blend = blend,
		mat_rgb = mat.rgb,
		mat_amb = mat.amb,
		mat_emis = mat.emis,
		mat_spec = mat.spec,
		mat_shi = mat.shi,
		vertices = make([dynamic]Scene_Vertex, allocator),
		bounds_min = {1e9, 1e9, 1e9},
		bounds_max = {-1e9, -1e9, -1e9},
	})
	index[strings.clone(key, allocator)] = len(scene.batches) - 1
	return &scene.batches[len(scene.batches) - 1]
}

@(private)
parse_material :: proc(line: string) -> Scene_Material {
	// MATERIAL "name" rgb r g b amb .. emis .. spec .. shi n trans t
	mat := DEFAULT_MATERIAL
	if idx := strings.index(line, " rgb "); idx >= 0 {
		f := scan_floats(line[idx + 5:], 3)
		mat.rgb = {f[0], f[1], f[2]}
	}
	if idx := strings.index(line, " amb "); idx >= 0 {
		f := scan_floats(line[idx + 5:], 3)
		mat.amb = {f[0], f[1], f[2]}
	}
	if idx := strings.index(line, " emis "); idx >= 0 {
		f := scan_floats(line[idx + 6:], 3)
		mat.emis = {f[0], f[1], f[2]}
	}
	if idx := strings.index(line, " spec "); idx >= 0 {
		f := scan_floats(line[idx + 6:], 3)
		mat.spec = {f[0], f[1], f[2]}
	}
	if idx := strings.index(line, " shi "); idx >= 0 {
		f := scan_floats(line[idx + 5:], 1)
		mat.shi = f[0]
	}
	if idx := strings.index(line, " trans "); idx >= 0 {
		f := scan_floats(line[idx + 7:], 1)
		mat.trans = f[0]
	}
	return mat
}

@(private)
parse_texture_line :: proc(line: string) -> (name: string, keep: bool) {
	q1 := strings.index(line, "\"")
	if q1 < 0 { return "", false } // texture empty_texture_no_mapping ...
	rest := line[q1+1:]
	q2 := strings.index(rest, "\"")
	if q2 < 0 { return "", false }
	suffix := strings.trim_space(rest[q2+1:])
	if suffix != "" && suffix != "base" { return "", false }
	name = rest[:q2]
	if name == "" || name == "(null)" { return "", false }
	return name, true
}

// scan_floats parses up to `want` whitespace-separated floats without
// allocating; missing/garbage fields stay 0.
@(private)
scan_floats :: proc(s: string, want: int) -> [6]f32 {
	out: [6]f32
	n := 0
	i := 0
	for n < want && i < len(s) {
		for i < len(s) && (s[i] == ' ' || s[i] == '\t') { i += 1 }
		if i >= len(s) { break }
		start := i
		for i < len(s) && s[i] != ' ' && s[i] != '\t' { i += 1 }
		out[n], _ = strconv.parse_f32(s[start:i])
		n += 1
	}
	return out
}

// scan_ref parses "idx u v [extra uv sets...]".
@(private)
scan_ref :: proc(s: string) -> (idx: int, u, v: f32) {
	f := scan_floats(s, 3)
	return int(f[0]), f[1], f[2]
}

destroy_scene :: proc(scene: ^Scene, allocator := context.allocator) {
	for &b in scene.batches {
		delete(b.vertices)
		if b.texture != "" { delete(b.texture, allocator) }
	}
	delete(scene.batches)
	scene^ = {}
}
