package main

import "core:math"
import "core:mem"
import "core:strings"
import "../assets"
import "../rhi"
import "../track"

Mat4 :: [16]f32

mat_identity :: proc() -> Mat4 {
	return {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}
}

mat_mul :: proc(a, b: Mat4) -> Mat4 {
	r: Mat4
	for c in 0..<4 {
		for row in 0..<4 {
			s: f32 = 0
			for k in 0..<4 { s += a[k*4+row] * b[c*4+k] }
			r[c*4+row] = s
		}
	}
	return r
}

mat_perspective :: proc(fov_y_rad, aspect, near, far: f32) -> Mat4 {
	f := 1 / math.tan(fov_y_rad / 2)
	r: Mat4
	r[0] = f / aspect
	r[5] = f
	r[10] = (far + near) / (near - far)
	r[11] = -1
	r[14] = 2 * far * near / (near - far)
	return r
}

// World: x east, y north (track plane), z up. Camera looks from eye to target.
mat_look_at :: proc(eye, target, up: [3]f32) -> Mat4 {
	f := norm3(sub3(target, eye))
	s := norm3(cross3(f, up))
	u := cross3(s, f)
	r := mat_identity()
	r[0] = s.x; r[4] = s.y; r[8] = s.z
	r[1] = u.x; r[5] = u.y; r[9] = u.z
	r[2] = -f.x; r[6] = -f.y; r[10] = -f.z
	r[12] = -dot3(s, eye)
	r[13] = -dot3(u, eye)
	r[14] = dot3(f, eye)
	return r
}

sub3 :: proc(a, b: [3]f32) -> [3]f32 { return {a.x-b.x, a.y-b.y, a.z-b.z} }
dot3 :: proc(a, b: [3]f32) -> f32 { return a.x*b.x + a.y*b.y + a.z*b.z }
cross3 :: proc(a, b: [3]f32) -> [3]f32 {
	return {a.y*b.z - a.z*b.y, a.z*b.x - a.x*b.z, a.x*b.y - a.y*b.x}
}
norm3 :: proc(a: [3]f32) -> [3]f32 {
	l := math.sqrt(dot3(a, a))
	if l == 0 { return {0, 0, 1} }
	return {a.x/l, a.y/l, a.z/l}
}

Vertex :: struct {
	pos:    [3]f32,
	color:  [3]f32,
	uv:     [2]f32,
	normal: [3]f32, // world/model space; zero = unlit-only (HUD)
}

Mesh :: struct {
	vbuf: rhi.Buffer,
	ibuf: rhi.Buffer,
	index_count: int,
}

upload_mesh :: proc(dev: ^rhi.Device, verts: []Vertex, indices: []u32) -> Mesh {
	vb := dev.create_buffer(dev, .Vertex, mem.slice_data_cast([]byte, verts), size_of(Vertex))
	ib := dev.create_buffer(dev, .Index, mem.slice_data_cast([]byte, indices), 4)
	return Mesh{vbuf = vb, ibuf = ib, index_count = len(indices)}
}

// Ribbon mesh along the track centreline between lateral offsets, coloured
// per-vertex. Samples point_at every `step` metres.
build_ribbon :: proc(tr: ^track.Track, lat0, lat1: f64, color: [3]f32, step: f64, verts: ^[dynamic]Vertex, indices: ^[dynamic]u32) {
	n := int(tr.total_length / step)
	base := u32(len(verts))
	for i in 0..=n {
		s := f64(i) * step
		if s > tr.total_length { s = tr.total_length }
		p0 := track.point_at(tr, s, lat0)
		p1 := track.point_at(tr, s, lat1)
		append(verts, Vertex{{f32(p0.pos.x), f32(p0.pos.y), f32(p0.z)}, color, {0, f32(s/10)}, {0, 0, 1}})
		append(verts, Vertex{{f32(p1.pos.x), f32(p1.pos.y), f32(p1.z)}, color, {1, f32(s/10)}, {0, 0, 1}})
	}
	for i in 0..<n {
		a := base + u32(i*2)
		append(indices, a, a+1, a+2, a+1, a+3, a+2)
	}
}

Track_Part :: struct {
	mesh: Mesh,
	texture_name: string,
}

build_track_parts :: proc(dev: ^rhi.Device, tr: ^track.Track) -> [3]Track_Part {
	hw := tr.width / 2
	parts: [3]Track_Part
	{
		verts: [dynamic]Vertex; indices: [dynamic]u32
		defer delete(verts); defer delete(indices)
		build_ribbon(tr, -hw, hw, {1,1,1}, 4, &verts, &indices)
		parts[0] = {upload_mesh(dev, verts[:], indices[:]), "ja-asphalt.png"}
	}
	{
		verts: [dynamic]Vertex; indices: [dynamic]u32
		defer delete(verts); defer delete(indices)
		build_ribbon(tr, hw, hw + 0.5, {1,1,1}, 4, &verts, &indices)
		build_ribbon(tr, -hw - 0.5, -hw, {1,1,1}, 4, &verts, &indices)
		parts[1] = {upload_mesh(dev, verts[:], indices[:]), "tr-curb-l-by.png"}
	}
	{
		verts: [dynamic]Vertex; indices: [dynamic]u32
		defer delete(verts); defer delete(indices)
		build_ribbon(tr, hw + 0.5, hw + 16, {1,1,1}, 4, &verts, &indices)
		build_ribbon(tr, -hw - 16, -hw - 0.5, {1,1,1}, 4, &verts, &indices)
		parts[2] = {upload_mesh(dev, verts[:], indices[:]), "ja-grass.png"}
	}
	return parts
}

// Simple box (placeholder car), centred at origin, size sx,sy,sz, colour c.
// 24 verts with face normals so it shades correctly.
build_box :: proc(dev: ^rhi.Device, sx, sy, sz: f32, c: [3]f32) -> Mesh {
	x, y, z := sx/2, sy/2, sz/2
	// faces: +z top, -z bottom, +x front, -x back, +y left, -y right
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts); defer delete(indices)
	quad :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		a, b, cc, d: [3]f32, n, c: [3]f32) {
		base := u32(len(verts))
		append(verts,
			Vertex{a, c, {0,0}, n}, Vertex{b, c, {1,0}, n},
			Vertex{cc, c, {1,1}, n}, Vertex{d, c, {0,1}, n})
		append(indices, base, base+1, base+2, base, base+2, base+3)
	}
	quad(&verts, &indices, {-x,-y,z}, {x,-y,z}, {x,y,z}, {-x,y,z}, {0,0,1}, c)
	quad(&verts, &indices, {-x,y,0}, {x,y,0}, {x,-y,0}, {-x,-y,0}, {0,0,-1}, c)
	quad(&verts, &indices, {x,-y,0}, {x,y,0}, {x,y,z}, {x,-y,z}, {1,0,0}, c)
	quad(&verts, &indices, {-x,y,0}, {-x,-y,0}, {-x,-y,z}, {-x,y,z}, {-1,0,0}, c)
	quad(&verts, &indices, {x,y,0}, {-x,y,0}, {-x,y,z}, {x,y,z}, {0,1,0}, c)
	quad(&verts, &indices, {-x,-y,0}, {x,-y,0}, {x,-y,z}, {-x,-y,z}, {0,-1,0}, c)
	return upload_mesh(dev, verts[:], indices[:])
}

// Orthographic projection (GL NDC), for the shadow camera.
mat_ortho :: proc(l, r, b, t, n, f: f32) -> Mat4 {
	m := mat_identity()
	m[0] = 2 / (r - l)
	m[5] = 2 / (t - b)
	m[10] = -2 / (f - n)
	m[12] = -(r + l) / (r - l)
	m[13] = -(t + b) / (t - b)
	m[14] = -(f + n) / (f - n)
	return m
}

mat_translate_rotz :: proc(x, y, z, heading: f32) -> Mat4 {
	c, s := math.cos(heading), math.sin(heading)
	r := mat_identity()
	r[0] = c; r[1] = s
	r[4] = -s; r[5] = c
	r[12] = x; r[13] = y; r[14] = z
	return r
}

// Car body/wheel model matrix, pivoting at the GC (pos = car_pos in world,
// gc_z = stat_gc.z) while model-space origin sits gc_z below the GC.
// Model coords: x forward, y left, z up. Sign derivation from sim/car.odin:115
// (wheel model-origin height term -x*sin(pitch) + y*sin(roll)):
//   pitch > 0 -> nose (+x) drops: RotY(+pitch) maps +x -> (cos p, 0, -sin p),
//     column-major m[0]=c, m[2]=-s, m[8]=s, m[10]=c (same as wheel spin).
//   roll > 0 -> left side (+y) rises: RotX(+roll) maps +y -> (0, cos r, sin r),
//     column-major m[5]=c, m[6]=s, m[9]=-s, m[10]=c (same as wheel camber).
// model = T(pos) * RotZ(yaw) * RotY(pitch) * RotX(roll) * T(0, 0, -gc_z):
// first drop model origin to GC, apply roll/pitch in car frame then yaw, place at GC.
// With pitch == roll == 0 this reduces exactly to
// mat_translate_rotz(pos.x, pos.y, pos.z - gc_z, yaw).
mat_car_model :: proc(pos: [3]f32, yaw, pitch, roll, gc_z: f32) -> Mat4 {
	rz := mat_translate_rotz(0, 0, 0, yaw)

	ry := mat_identity() // RotY(pitch)
	cp, sp := math.cos(pitch), math.sin(pitch)
	ry[0] = cp; ry[2] = -sp; ry[8] = sp; ry[10] = cp

	rx := mat_identity() // RotX(roll)
	cr, sr := math.cos(roll), math.sin(roll)
	rx[5] = cr; rx[6] = sr; rx[9] = -sr; rx[10] = cr

	t_pos := mat_identity()
	t_pos[12] = pos.x; t_pos[13] = pos.y; t_pos[14] = pos.z
	t_gc := mat_identity()
	t_gc[14] = -gc_z

	return mat_mul(t_pos, mat_mul(rz, mat_mul(ry, mat_mul(rx, t_gc))))
}

// --- Official track scene (ACC/AC) rendering -------------------------------

// One spatially-chunked piece of a scene batch. Phase 11: geometry is
// merged into per-material-group big buffers (Scene_Group); a chunk is
// just an index range + AABB/centre/radius for culling. tex indexes the
// session texture list (-1 = none).
Scene_Chunk :: struct {
	group:        int,
	index_offset: int,
	index_count:  int,
	tex:          int,
	alpha_test:   bool,
	double_side:  bool,
	blend:        bool,
	mat_amb:      [3]f32,
	mat_emis:     [3]f32,
	mat_spec:     [3]f32,
	mat_shi:      f32,
	kind_flag:    f32, // Phase 17 material kind (rhi FLAG_*)
	bounds_min:   [3]f32,
	bounds_max:   [3]f32,
	center:       [3]f32,
	radius:       f32,
	tris:         int,
}

Scene_Group :: struct {
	mesh: Mesh,
}

// Chunk grid for frustum culling, adaptive by scene size (bench-tuned:
// small scenes gain from finer cells, huge ones drown in draw calls).
scene_cell :: proc(triangles: int) -> f64 {
	return triangles < 80_000 ? 200.0 : 500.0
}

// Phase 17 material-kind classification from the batch texture name
// (1214 stage 1.2/3.3): drives the shader grade for grass (olive),
// asphalt (darken + stains) and guardrail/metal (gradient highlight).
material_kind_flag :: proc(tex_name: string) -> f32 {
	n := strings.to_lower(tex_name, context.temp_allocator)
	has :: proc(s, sub: string) -> bool { return strings.contains(s, sub) }
	if has(n, "curb") { return 512 } // FLAG_CURB
	if has(n, "grass") { return 32 } // FLAG_GRASS
	if has(n, "asphalt") || has(n, "road") || has(n, "tarmac") ||
		has(n, "raceline") { return 64 } // FLAG_ASPHALT
	if has(n, "barrier") || has(n, "bar-") || has(n, "metal") ||
		has(n, "steel") || has(n, "rail") { return 128 } // FLAG_GUARDRAIL
	return 0
}

// Build merged groups + chunks from parsed scene batches.
// batch_tex/batch_alpha are parallel to scene.batches. offset maps
// scene coordinates into the track world frame (track.scene_offset).
// Triangles are staged per chunk, then appended to their material
// group in chunk order so every chunk is one contiguous index range.
build_scene_chunks :: proc(dev: ^rhi.Device, scene: ^assets.Scene,
	batch_tex: []int, batch_alpha: []bool, batch_kind: []f32,
	offset: [3]f32) -> ([]Scene_Chunk, []Scene_Group) {
	cell := scene_cell(scene.triangles)
	GKey :: struct {
		tex: int, alpha, dbl, blend: bool,
		amb, emis, spec: [3]f32, shi: f32,
	}
	Accum :: struct {
		verts: [dynamic]Vertex,
		chunk: Scene_Chunk,
	}
	Key :: struct { batch, cx, cy: int }
	accums: [dynamic]Accum
	index := make(map[Key]int, context.temp_allocator)
	group_index := make(map[GKey]int, context.temp_allocator)
	group_count := 0
	for batch, bi in scene.batches {
		gk := GKey{batch_tex[bi], batch_alpha[bi], batch.double_side,
			batch.blend, batch.mat_amb, batch.mat_emis, batch.mat_spec,
			batch.mat_shi}
		gi, gfound := group_index[gk]
		if !gfound {
			gi = group_count
			group_count += 1
			group_index[gk] = gi
		}
		for t := 0; t + 2 < len(batch.vertices); t += 3 {
			tri := batch.vertices[t:t+3]
			cx := int(math.floor(f64((tri[0].pos.x + tri[1].pos.x + tri[2].pos.x) / 3 + offset.x) / cell))
			cy := int(math.floor(f64((tri[0].pos.y + tri[1].pos.y + tri[2].pos.y) / 3 + offset.y) / cell))
			key := Key{bi, cx, cy}
			ai, found := index[key]
			if !found {
				append(&accums, Accum{chunk = Scene_Chunk{
					group = gi,
					tex = batch_tex[bi],
					alpha_test = batch_alpha[bi],
					double_side = batch.double_side,
					blend = batch.blend,
					mat_amb = batch.mat_amb,
					mat_emis = batch.mat_emis,
					mat_spec = batch.mat_spec,
					mat_shi = batch.mat_shi,
					kind_flag = batch_kind[bi],
					bounds_min = {1e9, 1e9, 1e9},
					bounds_max = {-1e9, -1e9, -1e9},
				}})
				ai = len(accums) - 1
				index[key] = ai
			}
			acc := &accums[ai]
			face_n := norm3(cross3(sub3(tri[1].pos, tri[0].pos), sub3(tri[2].pos, tri[0].pos)))
			// Phase 17 baked AO (1214 stage 2.2): vertical-ish
			// triangles (guardrail/wall/tent/stand bases) darken
			// toward their lowest vertex over ~1.2 m. Baked into
			// vertex colour at load; original data untouched.
			tri_min_z := min(tri[0].pos.z, min(tri[1].pos.z, tri[2].pos.z))
			tri_max_z := max(tri[0].pos.z, max(tri[1].pos.z, tri[2].pos.z))
			bake_ao := abs(face_n.z) < 0.65 && tri_max_z - tri_min_z > 0.25
			for v in tri {
				pos := [3]f32{v.pos.x + offset.x, v.pos.y + offset.y, v.pos.z + offset.z}
				n := v.normal
				if dot3(n, n) < 0.25 { n = face_n } else { n = norm3(n) }
				col := v.color
				if bake_ao {
					t := clamp((v.pos.z - tri_min_z) / 1.2, 0, 1)
					ao := 0.62 + 0.38 * t * t * (3 - 2 * t)
					col = {col.x * ao, col.y * ao, col.z * ao}
				}
				append(&acc.verts, Vertex{pos, col, {v.uv.x, 1 - v.uv.y}, n})
				for ax in 0..<3 {
					acc.chunk.bounds_min[ax] = min(acc.chunk.bounds_min[ax], pos[ax])
					acc.chunk.bounds_max[ax] = max(acc.chunk.bounds_max[ax], pos[ax])
				}
			}
			acc.chunk.tris += 1
		}
	}
	// Merge staged chunks into group buffers (chunk order).
	Group_Accum :: struct {
		verts: [dynamic]Vertex,
		indices: [dynamic]u32,
	}
	groups := make([]Group_Accum, group_count)
	chunks := make([]Scene_Chunk, len(accums))
	for &acc, i in accums {
		grp := &groups[acc.chunk.group]
		base := u32(len(grp.verts))
		acc.chunk.index_offset = len(grp.indices)
		acc.chunk.index_count = len(acc.verts)
		for v, vi in acc.verts {
			append(&grp.verts, v)
			append(&grp.indices, base + u32(vi))
		}
		c := acc.chunk
		c.center = {(c.bounds_min.x + c.bounds_max.x) / 2,
			(c.bounds_min.y + c.bounds_max.y) / 2,
			(c.bounds_min.z + c.bounds_max.z) / 2}
		d := sub3(c.bounds_max, c.bounds_min)
		c.radius = 0.5 * math.sqrt(dot3(d, d))
		chunks[i] = c
		delete(acc.verts)
	}
	delete(accums)
	out_groups := make([]Scene_Group, group_count)
	for &g, i in groups {
		out_groups[i] = Scene_Group{mesh = upload_mesh(dev, g.verts[:], g.indices[:])}
		delete(g.verts)
		delete(g.indices)
	}
	delete(groups)
	return chunks, out_groups
}

// Frustum planes from a column-major view-projection matrix
// (Gribb-Hartmann), each plane (a,b,c,d) with inside = a.x+b.y+c.z+d >= 0.
frustum_planes :: proc(vp: Mat4) -> [6][4]f32 {
	row :: proc(m: Mat4, i: int) -> [4]f32 { return {m[i], m[4+i], m[8+i], m[12+i]} }
	r0, r1, r2, r3 := row(vp, 0), row(vp, 1), row(vp, 2), row(vp, 3)
	add :: proc(a, b: [4]f32, s: f32) -> [4]f32 {
		return {a.x + s*b.x, a.y + s*b.y, a.z + s*b.z, a.w + s*b.w}
	}
	return {add(r3, r0, 1), add(r3, r0, -1), add(r3, r1, 1), add(r3, r1, -1),
		add(r3, r2, 1), add(r3, r2, -1)}
}

aabb_visible :: proc(planes: [6][4]f32, mn, mx: [3]f32) -> bool {
	for p in planes {
		// p-vertex: the corner farthest along the plane normal
		x := p.x >= 0 ? mx.x : mn.x
		y := p.y >= 0 ? mx.y : mn.y
		z := p.z >= 0 ? mx.z : mn.z
		if p.x*x + p.y*y + p.z*z + p.w < 0 { return false }
	}
	return true
}

// --- Phase 11 visible-set collection: cull + sort ---------------------
// Opaque/shadow: sort by material group (state changes) then front to
// back (early-z). Blend: back to front. Small chunks are distance
// culled in the main pass; shadow casters beyond the shadow radius
// (36 m ortho + margin) are skipped.
Vis_Key :: struct {
	key: u64,
	idx: int,
}

collect_visible :: proc(chunks: []Scene_Chunk, planes: [6][4]f32,
	eye: [3]f32, blend: bool, shadow: bool, out: ^[dynamic]Vis_Key,
	shadow_dist: f32 = 58) {
	clear(out)
	for &chunk, i in chunks {
		if chunk.blend != blend { continue }
		if shadow && chunk.blend { continue }
		d := sub3(chunk.center, eye)
		dist := math.sqrt(dot3(d, d))
		if shadow {
			if dist > shadow_dist + chunk.radius { continue }
		} else {
			if chunk.radius < 8 && dist > 900 { continue }
			if chunk.radius < 20 && dist > 1700 { continue }
		}
		if !aabb_visible(planes, chunk.bounds_min, chunk.bounds_max) { continue }
		dist_q := u64(min(dist / 4, 1_000_000))
		key: u64
		if blend && !shadow {
			key = (1_000_000 - dist_q) << 20 | u64(i)
		} else {
			key = u64(chunk.group) << 40 | dist_q << 20 | u64(i)
		}
		append(out, Vis_Key{key, i})
	}
	// Insertion sort: visible sets are a few hundred, nearly sorted
	// frame to frame.
	for i in 1 ..< len(out) {
		v := out[i]
		j := i - 1
		for j >= 0 && out[j].key > v.key {
			out[j + 1] = out[j]
			j -= 1
		}
		out[j + 1] = v
	}
}
