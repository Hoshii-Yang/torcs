package main

// Ring-buffered 3D tire skidmarks driven by sim wheel slip (sx/sa) and
// drawn in a single batched pass with rend.pipe_blob + rhi.FLAG_UI (no
// shader changes required).

import "core:math"
import "../rhi"
import "../sim"

SKID_MAX_SEGS :: 512

Skid_Seg :: struct {
	v:         [4][3]f32,
	intensity: f32,
}

Skidmarks :: struct {
	segs:       [SKID_MAX_SEGS]Skid_Seg,
	head:       int,
	count:      int,
	prev:       [4][3]f32,
	prev_valid: [4]bool,
}

skidmarks_reset :: proc(sk: ^Skidmarks) {
	sk^ = {}
}

// Compute 0..1 tire slip intensity for one wheel from longitudinal slip
// (w.sx) and lateral slip angle (w.sa), gated on ground contact and speed.
skid_wheel_intensity :: proc(w: ^sim.Wheel_State, speed_ms: f64) -> f32 {
	if speed_ms < 2.0 || w.forces.z < 50.0 || (w.state & sim.SUSP_EXT) != 0 {
		return 0
	}
	lat := math.sin(w.sa)
	slip := math.sqrt(w.sx * w.sx + lat * lat)
	return clamp(f32((slip - 0.18) / 0.55), 0, 1)
}

// Update skidmark ring buffer for the current snapshot and return the peak
// 0..1 slip intensity across all four wheels (also drives tire screech audio
// and gamepad high-frequency rumble).
skidmarks_update :: proc(sk: ^Skidmarks, rst: ^sim.Car_State, params: ^sim.Car_Params) -> f32 {
	speed := math.sqrt(rst.vel_local.x * rst.vel_local.x + rst.vel_local.y * rst.vel_local.y)
	max_skid: f32 = 0
	for i in 0 ..< 4 {
		w := rst.wheels[i]
		inten := skid_wheel_intensity(&w, speed)
		if inten > max_skid { max_skid = inten }
		if inten <= 0.08 {
			sk.prev_valid[i] = false
			continue
		}
		cur := [3]f32{f32(w.pos.x), f32(w.pos.y), f32(w.z_road) + 0.025}
		if !sk.prev_valid[i] {
			sk.prev[i] = cur
			sk.prev_valid[i] = true
			continue
		}
		dx := cur.x - sk.prev[i].x
		dy := cur.y - sk.prev[i].y
		dist := math.sqrt(dx * dx + dy * dy)
		if dist < 0.14 { continue }
		if dist > 4.0 {
			// Teleported / reset / huge frame gap: start a fresh strip.
			sk.prev[i] = cur
			continue
		}
		// Right-hand perpendicular in XY plane, scaled to half tire width.
		hw := max(f32(params.wheels[i].tire_width) * 0.45, 0.08)
		rx := -dy / dist * hw
		ry :=  dx / dist * hw
		p0 := sk.prev[i]
		p1 := cur
		sk.segs[sk.head] = Skid_Seg{
			v = {
				{p0.x - rx, p0.y - ry, p0.z},
				{p0.x + rx, p0.y + ry, p0.z},
				{p1.x + rx, p1.y + ry, p1.z},
				{p1.x - rx, p1.y - ry, p1.z},
			},
			intensity = inten,
		}
		sk.head = (sk.head + 1) % SKID_MAX_SEGS
		if sk.count < SKID_MAX_SEGS { sk.count += 1 }
		sk.prev[i] = cur
	}
	return max_skid
}

skidmarks_draw :: proc(sk: ^Skidmarks, rend: ^Renderer, vp: Mat4) {
	if sk.count == 0 { return }
	@(static) verts: [dynamic]Vertex
	@(static) indices: [dynamic]u32
	clear(&verts)
	clear(&indices)

	start := (sk.head - sk.count + SKID_MAX_SEGS) % SKID_MAX_SEGS
	for k in 0 ..< sk.count {
		seg := sk.segs[(start + k) % SKID_MAX_SEGS]
		// Darker charcoal for heavier slip.
		shade := 0.14 - 0.10 * seg.intensity
		col := [3]f32{shade, shade, shade + 0.01}
		base := u32(len(verts))
		append(&verts,
			Vertex{seg.v[0], col, {0, 0}, {0, 0, 1}},
			Vertex{seg.v[1], col, {1, 0}, {0, 0, 1}},
			Vertex{seg.v[2], col, {1, 1}, {0, 0, 1}},
			Vertex{seg.v[3], col, {0, 1}, {0, 0, 1}},
		)
		append(&indices, base, base + 1, base + 2, base, base + 2, base + 3)
	}
	if len(verts) == 0 { return }

	dev := &rend.dev
	mesh := upload_mesh(dev, verts[:], indices[:])
	vp_copy := vp
	dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &vp_copy)
	dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw", {})
	dev.set_uniform_vec4(dev, rend.prog, "u_mat_amb", {0.55, 0, 0, 1})
	dev.set_uniform_vec4(dev, rend.prog, "u_mat_emis_flags", {0, 0, 0, rhi.FLAG_UI})
	dev.draw(dev, &rend.pipe_blob, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
	dev.destroy_buffer(dev, &mesh.vbuf)
	dev.destroy_buffer(dev, &mesh.ibuf)
}
