package main

import "core:fmt"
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
	pos:   [3]f32,
	color: [3]f32,
	uv:    [2]f32,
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
		append(verts, Vertex{{f32(p0.pos.x), f32(p0.pos.y), f32(p0.z)}, color, {0, f32(s/10)}})
		append(verts, Vertex{{f32(p1.pos.x), f32(p1.pos.y), f32(p1.z)}, color, {1, f32(s/10)}})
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
build_box :: proc(dev: ^rhi.Device, sx, sy, sz: f32, c: [3]f32) -> Mesh {
	x, y, z := sx/2, sy/2, sz/2
	verts := [?]Vertex{
		{{-x,-y,0}, c, {0,0}}, {{x,-y,0}, c, {1,0}}, {{x,y,0}, c, {1,1}}, {{-x,y,0}, c, {0,1}},
		{{-x,-y,z}, c, {0,0}}, {{x,-y,z}, c, {1,0}}, {{x,y,z}, c, {1,1}}, {{-x,y,z}, c, {0,1}},
	}
	indices := [?]u32{0,1,2, 0,2,3, 4,6,5, 4,7,6, 0,4,1, 1,4,5, 1,5,2, 2,5,6, 2,6,3, 3,6,7, 3,7,0, 0,7,4}
	return upload_mesh(dev, verts[:], indices[:])
}

mat_translate_rotz :: proc(x, y, z, heading: f32) -> Mat4 {
	c, s := math.cos(heading), math.sin(heading)
	r := mat_identity()
	r[0] = c; r[1] = s
	r[4] = -s; r[5] = c
	r[12] = x; r[13] = y; r[14] = z
	return r
}

// --- Official track scene (ACC/AC) rendering -------------------------------

// One spatially-chunked piece of a scene batch: static VBO + AABB for
// frustum culling. tex indexes the session texture list (-1 = none).
Scene_Chunk :: struct {
	mesh:        Mesh,
	tex:         int,
	alpha_test:  bool,
	double_side: bool,
	blend:       bool,
	bounds_min:  [3]f32,
	bounds_max:  [3]f32,
	tris:        int,
}

SCENE_CELL :: 500.0 // metres; chunk grid for frustum culling

// Build chunks from parsed scene batches. batch_tex/batch_alpha are
// parallel to scene.batches (texture index or -1, alpha-test flag).
// offset maps scene coordinates into the track world frame
// (track.scene_offset).
build_scene_chunks :: proc(dev: ^rhi.Device, scene: ^assets.Scene,
	batch_tex: []int, batch_alpha: []bool, offset: [3]f32) -> []Scene_Chunk {
	Accum :: struct {
		verts: [dynamic]Vertex,
		chunk: Scene_Chunk,
	}
	Key :: struct { batch, cx, cy: int }
	accums: [dynamic]Accum
	index := make(map[Key]int, context.temp_allocator)
	for batch, bi in scene.batches {
		textured := batch_tex[bi] >= 0
		for t := 0; t + 2 < len(batch.vertices); t += 3 {
			tri := batch.vertices[t:t+3]
			cx := int(math.floor(f64((tri[0].pos.x + tri[1].pos.x + tri[2].pos.x) / 3 + offset.x) / SCENE_CELL))
			cy := int(math.floor(f64((tri[0].pos.y + tri[1].pos.y + tri[2].pos.y) / 3 + offset.y) / SCENE_CELL))
			key := Key{bi, cx, cy}
			ai, found := index[key]
			if !found {
				append(&accums, Accum{chunk = Scene_Chunk{
					tex = batch_tex[bi],
					alpha_test = batch_alpha[bi],
					double_side = batch.double_side,
					blend = batch.blend,
					bounds_min = {1e9, 1e9, 1e9},
					bounds_max = {-1e9, -1e9, -1e9},
				}})
				ai = len(accums) - 1
				index[key] = ai
			}
			acc := &accums[ai]
			for v in tri {
				color := textured ? [3]f32{1, 1, 1} : v.color
				pos := [3]f32{v.pos.x + offset.x, v.pos.y + offset.y, v.pos.z + offset.z}
				append(&acc.verts, Vertex{pos, color, {v.uv.x, 1 - v.uv.y}})
				for ax in 0..<3 {
					acc.chunk.bounds_min[ax] = min(acc.chunk.bounds_min[ax], pos[ax])
					acc.chunk.bounds_max[ax] = max(acc.chunk.bounds_max[ax], pos[ax])
				}
			}
			acc.chunk.tris += 1
		}
	}
	chunks := make([]Scene_Chunk, len(accums))
	for &acc, i in accums {
		indices := make([]u32, len(acc.verts), context.temp_allocator)
		for j in 0..<len(indices) { indices[j] = u32(j) }
		acc.chunk.mesh = upload_mesh(dev, acc.verts[:], indices)
		chunks[i] = acc.chunk
		delete(acc.verts)
	}
	delete(accums)
	return chunks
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

// refine_scene_offset nudges the analytic scene offset (track.scene_offset)
// so the scene road surface actually sits under the physics centreline.
// Some shipped scenes were generated from slightly different track data
// than the XML beside them (Jarama is ~20 m off in y), and parallel
// track sections fool nearest-neighbour medians, so this does a coarse
// grid search over translations scoring how many centreline edge
// samples land within 2.5 m of an asphalt-textured scene vertex,
// then a fine pass. Returns the refined offset and the inlier
// fraction at the analytic offset.
refine_scene_offset :: proc(scene: ^assets.Scene, tr: ^track.Track, offset: [3]f32) -> ([3]f32, f32) {
	road: [dynamic][2]f32
	defer delete(road)
	for batch in scene.batches {
		tex := strings.to_lower(batch.texture, context.temp_allocator)
		if !strings.contains(tex, "asphalt") && !strings.contains(tex, "road") {
			continue
		}
		for v in batch.vertices {
			append(&road, [2]f32{v.pos.x, v.pos.y})
		}
	}
	if len(road) < 100 { return offset, 0 }
	Cell :: [2]int
	grid := make(map[Cell][dynamic]int, context.temp_allocator)
	for p, i in road {
		cell := Cell{int(math.floor(f64(p.x) / 10)), int(math.floor(f64(p.y) / 10))}
		arr := grid[cell]
		append(&arr, i)
		grid[cell] = arr
	}
	// Centreline edge samples in world coordinates.
	samples: [dynamic][2]f32
	defer delete(samples)
	hw := tr.width / 2
	steps := int(tr.total_length / 5)
	for i in 0..<steps {
		s := f64(i) * 5
		for lat in ([?]f64{-hw, hw}) {
			p := track.point_at(tr, s, lat).pos
			append(&samples, [2]f32{f32(p.x), f32(p.y)})
		}
	}
	score :: proc(samples: [][2]f32, road: [][2]f32, grid: map[[2]int][dynamic]int, off: [2]f32) -> int {
		inliers := 0
		for p in samples {
			q := [2]f32{p.x - off.x, p.y - off.y} // scene coordinates
			cx := int(math.floor(f64(q.x) / 10))
			cy := int(math.floor(f64(q.y) / 10))
			found := false
			for gx in cx-1..=cx+1 {
				for gy in cy-1..=cy+1 {
					for idx in grid[[2]int{gx, gy}] {
						dx := road[idx].x - q.x
						dy := road[idx].y - q.y
						if dx*dx + dy*dy < 2.5 * 2.5 { found = true; break }
					}
					if found { break }
				}
				if found { break }
			}
			if found { inliers += 1 }
		}
		return inliers
	}
	base := [2]f32{offset.x, offset.y}
	base_score := score(samples[:], road[:], grid, base)
	best := base
	best_score := base_score
	// Coarse then fine grid search around the analytic offset.
	for pass in 0..<2 {
		range: f32 = pass == 0 ? 40 : 2
		step: f32 = pass == 0 ? 2 : 0.25
		centre := best
		for dx := -range; dx <= range; dx += step {
			for dy := -range; dy <= range; dy += step {
				cand := [2]f32{centre.x + dx, centre.y + dy}
				sc := score(samples[:], road[:], grid, cand)
				if sc > best_score {
					best_score = sc
					best = cand
				}
			}
		}
	}
	fmt.printf("[scene] align inliers %d -> %d of %d edge samples\n",
		base_score, best_score, len(samples))
	return {best.x, best.y, offset.z},
		len(samples) > 0 ? f32(base_score) / f32(len(samples)) : 0
}
