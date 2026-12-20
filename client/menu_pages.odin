package main

// Menu pages: info cards, previews, draw_main_menu (split from menu.odin, behaviour unchanged).

import "core:fmt"
import "core:math"
import "../content"
import "../track"
import "../rhi"
import "../vehicle"

menu_car_info :: proc(m: ^Menu_State, cat: ^content.Catalog) -> string {
	if m.car_info_for == m.sel_car && m.car_info != "" { return m.car_info }
	delete(m.car_info)
	m.car_info_for = m.sel_car
	ci := &cat.cars[m.sel_car]
	v, err := vehicle.load_file(ci.xml_path)
	if err != .None || v == nil {
		m.car_hp, m.car_mass, m.car_len = 0, 0, 0
		m.car_info = fmt.aprintf("%s  %s", ci.category, ci.id)
		return m.car_info
	}
	defer vehicle.destroy(v)
	max_tq, max_pw := 0.0, 0.0
	for p in v.engine.curve {
		max_tq = max(max_tq, p.torque)
		max_pw = max(max_pw, p.torque * p.rads)
	}
	drive := "RWD"
	if v.drivetrain_type == .FWD { drive = "FWD" }
	if v.drivetrain_type == .Four_WD { drive = "4WD" }
	m.car_hp = max_pw / 745.7
	m.car_mass = v.mass
	m.car_len = v.overall_length
	m.car_info = fmt.aprintf("%.0f HP  %.0f NM  %.0f KG  %s  %d GEARS",
		m.car_hp, max_tq, v.mass, drive, v.gear_max)
	return m.car_info
}

// Load + cache the selected track's centreline outline and length
// (cheap static preview: no scene load, XML parse only, on change).
menu_track_info :: proc(m: ^Menu_State, cat: ^content.Catalog) {
	if m.track_info_for == m.sel_track { return }
	m.track_info_for = m.sel_track
	m.track_outline_n = 0
	m.track_length, m.track_turns, m.track_width = 0, 0, 0
	m.track_bbox = {0, 0}
	tr, err := track.load_file(cat.tracks[m.sel_track].xml_path)
	if err != .None || tr == nil { return }
	defer track.destroy(tr)
	m.track_length = tr.total_length
	m.track_width = tr.width
	for seg in tr.segments {
		if seg.type != .Straight { m.track_turns += 1 }
	}
	// Centreline points from integrated pieces (curves stay round),
	// strided to at most ~400 points.
	stride := max(len(tr.pieces) / 400, 1)
	min_x, min_y := f32(1e9), f32(1e9)
	max_x, max_y := f32(-1e9), f32(-1e9)
	for i := 0; i < len(tr.pieces); i += stride {
		p := tr.pieces[i].start_pos
		if m.track_outline_n < len(m.track_outline) {
			m.track_outline[m.track_outline_n] = {f32(p.x), f32(p.y)}
			m.track_outline_n += 1
		}
		min_x = min(min_x, f32(p.x)); max_x = max(max_x, f32(p.x))
		min_y = min(min_y, f32(p.y)); max_y = max(max_y, f32(p.y))
	}
	for &p in m.track_outline[:m.track_outline_n] { p.x -= min_x; p.y -= min_y }
	m.track_bbox = {max(max_x - min_x, 1), max(max_y - min_y, 1)}
}

// Draw the cached outline into box (x0,y0)-(x1,y1) NDC, true shape
// at the 16:9 design aspect, GT-blue line + white start marker.
menu_draw_track_preview :: proc(m: ^Menu_State, x0, y0, x1, y1: f32) {
	if m.track_outline_n < 2 { return }
	box_w, box_h := x1 - x0, y1 - y0
	scale_y := min(box_h / m.track_bbox.y, box_w / (m.track_bbox.x * 9.0 / 16.0))
	scale_x := scale_y * 9.0 / 16.0
	ox := x0 + (box_w - m.track_bbox.x * scale_x) / 2
	oy := y0 + (box_h - m.track_bbox.y * scale_y) / 2
	prev := [2]f32{ox + m.track_outline[0].x * scale_x,
		oy + m.track_outline[0].y * scale_y}
	first := prev
	for p in m.track_outline[1:m.track_outline_n] {
		cur := [2]f32{ox + p.x * scale_x, oy + p.y * scale_y}
		menu_line(m, prev.x, prev.y, cur.x, cur.y, 0.012, GT_BLUE)
		prev = cur
	}
	menu_line(m, prev.x, prev.y, first.x, first.y, 0.012, GT_BLUE)
	menu_quad(m, first.x - 0.012, first.y - 0.012,
		first.x + 0.012, first.y + 0.012, MENU_WHITE)
}

// Stylised GT-blue side silhouette (cheap static car preview) with
// wheels, ground line; box (x0,y0)-(x1,y1) NDC.
menu_draw_car_preview :: proc(m: ^Menu_State, x0, y0, x1, y1: f32) {
	w, h := x1 - x0, y1 - y0
	// body outline, x 0..1 nose-left, y 0..1
	shape := [?][2]f32{{0.02, 0.20}, {0.05, 0.40}, {0.20, 0.48},
		{0.36, 0.80}, {0.57, 0.84}, {0.73, 0.56}, {0.93, 0.50},
		{0.98, 0.32}, {0.98, 0.18}, {0.86, 0.18}, {0.70, 0.18},
		{0.30, 0.18}, {0.14, 0.18}}
	hub := [2]f32{x0 + 0.5 * w, y0 + 0.38 * h}
	for i in 0 ..< len(shape) {
		a := shape[i]
		b := shape[(i + 1) % len(shape)]
		menu_tri(m, hub,
			{x0 + a.x * w, y0 + a.y * h},
			{x0 + b.x * w, y0 + b.y * h}, GT_BLUE)
	}
	// glasshouse
	menu_tri(m, {x0 + 0.40 * w, y0 + 0.52 * h},
		{x0 + 0.47 * w, y0 + 0.76 * h}, {x0 + 0.56 * w, y0 + 0.76 * h},
		MENU_ACCENT_LIGHT)
	menu_tri(m, {x0 + 0.40 * w, y0 + 0.52 * h},
		{x0 + 0.56 * w, y0 + 0.76 * h}, {x0 + 0.68 * w, y0 + 0.52 * h},
		MENU_ACCENT_LIGHT)
	// wheels: octagon discs (ry compensates 16:9 NDC anisotropy)
	for wx in ([?]f32{0.22, 0.78}) {
		cx, cy := x0 + wx * w, y0 + 0.16 * h
		rx, ry := 0.055 * w, 0.16 * h
		for i in 0 ..< 8 {
			a0 := f32(i) * 0.7853982
			a1 := f32(i + 1) * 0.7853982
			menu_tri(m, {cx, cy},
				{cx + rx * math.cos(a0), cy + ry * math.sin(a0)},
				{cx + rx * math.cos(a1), cy + ry * math.sin(a1)},
				{0.05, 0.06, 0.09})
		}
		menu_quad(m, cx - rx * 0.35, cy - ry * 0.35,
			cx + rx * 0.35, cy + ry * 0.35, MENU_GREY)
	}
	menu_line(m, x0, y0 + 0.01 * h, x1, y0 + 0.01 * h, 0.006, MENU_DIM)
}

// Label + GT-blue bar (frac clamped 0..1) for car spec preview.
menu_spec_bar :: proc(m: ^Menu_State, label: string, frac: f32, y: f32) {
	hud_text_bold(&m.verts, &m.indices, label, 0.22, y, 0.045, MENU_GREY)
	menu_quad(m, 0.44, y - 0.045, 0.92, y - 0.005, MENU_STRIPE)
	menu_quad(m, 0.44, y - 0.045, 0.44 + 0.48 * clamp(frac, 0, 1),
		y - 0.005, GT_BLUE)
}

draw_main_menu :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program,
	m: ^Menu_State, cat: ^content.Catalog, cfg: ^Client_Config, win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
	m.anim += 1
	m.dirty = true // selection pulse/shimmer: rebuild menu mesh per frame
	if m.dirty || !m.mesh_ok || m.mesh_w != win_w || m.mesh_h != win_h {
		menu_build(m, cat, cfg)
		if m.mesh_ok {
			dev.destroy_buffer(dev, &m.mesh.vbuf)
			dev.destroy_buffer(dev, &m.mesh.ibuf)
		}
		m.mesh = upload_mesh(dev, m.verts[:], m.indices[:])
		m.mesh_ok = true
		m.mesh_w, m.mesh_h = win_w, win_h
		m.dirty = false
	}
	ident := mat_identity()
	dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {0, 0, 0, rhi.draw_flags(false, false, false)})
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, m.mesh.vbuf, m.mesh.ibuf, m.mesh.index_count, nil)
}
