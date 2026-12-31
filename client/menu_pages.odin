package main

// Menu pages: info cards, previews, draw_main_menu (split from menu.odin, behaviour unchanged).

import "core:fmt"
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

draw_pause_menu :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program,
	m: ^Menu_State, cursor, win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
	menu_apply_theme(1)
	ident := mat_identity()
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})

	// Pass 1: translucent dim over the frozen race scene (FLAG_UI alpha).
	clear(&m.verts)
	clear(&m.indices)
	menu_quad(m, -1, -1, 1, 1, MENU_PANEL_BOT)
	{
		mesh := upload_mesh(dev, m.verts[:], m.indices[:])
		dev.set_uniform_vec4(dev, prog, "u_mat_amb", {0.62, 0, 0, 1})
		dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {0, 0, 0, rhi.FLAG_UI})
		pipe2 := pipe^
		pipe2.depth_test = false
		pipe2.blend = true
		pipe2.vao = 0
		dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
		dev.destroy_buffer(dev, &mesh.vbuf)
		dev.destroy_buffer(dev, &mesh.ibuf)
	}

	// Pass 2: opaque panel (temp mesh; m.mesh cache untouched).
	clear(&m.verts)
	clear(&m.indices)
	menu_quad(m, -0.34, -0.44, 0.34, 0.44, MENU_PANEL_TOP)
	menu_line(m, -0.34, -0.44, 0.34, -0.44, 0.008, GT_BLUE)
	menu_line(m, -0.34, 0.44, 0.34, 0.44, 0.008, GT_BLUE)
	menu_line(m, -0.34, -0.44, -0.34, 0.44, 0.008, GT_BLUE)
	menu_line(m, 0.34, -0.44, 0.34, 0.44, 0.008, GT_BLUE)
	ts: f32 = 0.085
	hud_text_bold(&m.verts, &m.indices, "PAUSED",
		-dash_text_width("PAUSED", ts) / 2, 0.30, ts, MENU_ACCENT_LIGHT)
	menu_line(m, -0.30, 0.215, 0.30, 0.215, 0.006, GT_BLUE)
	for label, i in PAUSE_ITEMS {
		x0, y0, x1, y1 := pause_item_rect(i)
		sel := i == cursor
		col := sel ? MENU_ACCENT_LIGHT : MENU_GREY
		if sel { menu_quad(m, x0, y0, x1, y1, {0.12, 0.08, 0.30}) }
		ty := (y0 + y1) / 2 + 0.055 * hud_y_shrink / 2
		if sel { hud_text_bold(&m.verts, &m.indices, ">", x0 + 0.015, ty, 0.055, col) }
		hud_text_bold(&m.verts, &m.indices, label, x0 + 0.065, ty, 0.055, col)
	}
	f1 := "NOTE: START FROM SETTINGS RELOADS THE RACE"
	f2 := "UP/DN SELECT  ENTER OK  ESC RESUME"
	hud_text_bold(&m.verts, &m.indices, f1, -dash_text_width(f1, 0.021) / 2, -0.34, 0.021, MENU_DIM)
	hud_text_bold(&m.verts, &m.indices, f2, -dash_text_width(f2, 0.026) / 2, -0.40, 0.026, MENU_DIM)

	mesh := upload_mesh(dev, m.verts[:], m.indices[:])
	dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {0, 0, 0, rhi.draw_flags(false, false, false)})
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
	dev.destroy_buffer(dev, &mesh.vbuf)
	dev.destroy_buffer(dev, &mesh.ibuf)
}

loading_build :: proc(m: ^Menu_State, stage: string, frac: f32) {
	clear(&m.verts)
	clear(&m.indices)
	menu_apply_theme(1)
	menu_rgui_backdrop(m)
	center_text :: proc(m: ^Menu_State, text: string, y, scale: f32, col: [3]f32, bold := false) {
		x := -f32(len(text)) * 0.78 * scale / 2
		if bold {
			hud_text_bold(&m.verts, &m.indices, text, x, y, scale, col)
		} else {
			hud_text(&m.verts, &m.indices, text, x, y, scale, col)
		}
	}
	center_text(m, "TORCS-ODIN", 0.38, 0.11, MENU_ACCENT_LIGHT, true)
	center_text(m, MENU_VERSION, 0.22, 0.045, GT_BLUE)
	if stage != "" {
		center_text(m, stage, -0.02, 0.05, MENU_GREY)
	}
	f := clamp(frac, 0, 1)
	menu_quad(m, -0.24, -0.16, 0.24, -0.11, MENU_STRIPE)
	if f > 0 {
		menu_quad(m, -0.24, -0.16, -0.24 + 0.48 * f, -0.11, GT_BLUE)
	}
	menu_quad(m, -0.24, -0.11, 0.24, -0.106, MENU_BORDER)
	center_text(m, fmt.tprintf("%d%%", int(f * 100 + 0.5)), -0.24, 0.04, GT_BLUE)
	center_text(m, "TIP: ESC OPENS MENU IN RACE", -0.88, 0.036, MENU_DIM)
}

loading_draw :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program,
	m: ^Menu_State, win_w, win_h: int, stage: string, frac: f32) {
	if dev == nil || pipe == nil || m == nil || win_w <= 0 || win_h <= 0 { return }
	hud_set_viewport(win_w, win_h)
	loading_build(m, stage, frac)
	if m.mesh_ok {
		dev.destroy_buffer(dev, &m.mesh.vbuf)
		dev.destroy_buffer(dev, &m.mesh.ibuf)
	}
	m.mesh = upload_mesh(dev, m.verts[:], m.indices[:])
	m.mesh_ok = true
	m.mesh_w, m.mesh_h = win_w, win_h
	m.dirty = true // force menu rebuild on return to menu

	dev.set_viewport(dev, win_w, win_h)
	if dev.set_render_scale != nil {
		// loading renders at full resolution; render_frame resets scale per lighting
		dev.set_render_scale(dev, 1)
	}
	dev.begin_frame(dev, MENU_PANEL_BOT.x, MENU_PANEL_BOT.y, MENU_PANEL_BOT.z, 1)
	dev.begin_main_pass(dev)
	ident := mat_identity()
	dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {0, 0, 0, rhi.draw_flags(false, false, false)})
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, m.mesh.vbuf, m.mesh.ibuf, m.mesh.index_count, nil)
	dev.end_frame(dev)
}
