package main

import "core:fmt"
import "../content"
import "../rhi"
import "core:strings"

// Minimal stroke font (segments on a 3x5 grid) for HUD digits/letters.
Glyph :: struct { segs: [8][4]f32, n: int }

glyph :: proc(ch: rune) -> Glyph {
	switch ch {
	case '0': return Glyph{segs = {{0,0,3,0},{3,0,3,5},{3,5,0,5},{0,5,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case '1': return Glyph{segs = {{1,0,2,5},{2,5,2,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case '2': return Glyph{segs = {{0,5,3,5},{3,5,3,3},{3,3,0,0},{0,0,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case '3': return Glyph{segs = {{0,5,3,5},{3,5,3,0},{0,0,3,0},{1,3,3,3},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case '4': return Glyph{segs = {{0,5,0,3},{0,3,3,3},{3,5,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case '5': return Glyph{segs = {{3,5,0,5},{0,5,0,3},{0,3,3,3},{3,3,3,0},{3,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case '6': return Glyph{segs = {{3,5,0,3},{0,3,0,0},{0,0,3,0},{3,0,3,3},{3,3,0,3},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case '7': return Glyph{segs = {{0,5,3,5},{3,5,1,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case '8': return Glyph{segs = {{0,0,3,0},{3,0,3,5},{3,5,0,5},{0,5,0,0},{0,3,3,3},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case '9': return Glyph{segs = {{0,0,3,2},{3,2,3,5},{3,5,0,5},{0,5,0,2},{0,2,3,2},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case '.': return Glyph{segs = {{1,0,2,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 1}
	case ':': return Glyph{segs = {{1,4,2,4},{1,1,2,1},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case '-': return Glyph{segs = {{0,3,3,3},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 1}
	case '/': return Glyph{segs = {{0,0,3,5},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 1}
	case 'K': return Glyph{segs = {{0,0,0,5},{3,5,0,2},{1,3,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'M': return Glyph{segs = {{0,0,0,5},{0,5,2,2},{2,2,3,5},{3,5,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case 'H': return Glyph{segs = {{0,0,0,5},{3,0,3,5},{0,3,3,3},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'R': return Glyph{segs = {{0,0,0,5},{0,5,3,5},{3,5,3,3},{3,3,0,3},{1,3,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case 'P': return Glyph{segs = {{0,0,0,5},{0,5,3,5},{3,5,3,3},{3,3,0,3},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case 'L': return Glyph{segs = {{0,5,0,0},{0,0,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case 'A': return Glyph{segs = {{0,0,2,5},{2,5,3,0},{1,2,3,2},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'S': return Glyph{segs = {{3,5,0,5},{0,5,0,3},{0,3,3,3},{3,3,3,0},{3,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case 'T': return Glyph{segs = {{0,5,3,5},{2,5,2,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case 'B': return Glyph{segs = {{0,0,0,5},{0,5,3,5},{3,5,3,3},{3,3,0,3},{3,3,3,0},{3,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 6}
	case 'E': return Glyph{segs = {{3,5,0,5},{0,5,0,0},{0,0,3,0},{0,3,2,3},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case 'G': return Glyph{segs = {{3,5,0,5},{0,5,0,0},{0,0,3,0},{3,0,3,2},{3,2,2,2},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case 'N': return Glyph{segs = {{0,0,0,5},{0,5,3,0},{3,0,3,5},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'D': return Glyph{segs = {{0,0,0,5},{0,5,2,5},{2,5,3,3},{3,3,2,0},{2,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case 'U': return Glyph{segs = {{0,5,0,0},{0,0,3,0},{3,0,3,5},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'V': return Glyph{segs = {{0,5,2,0},{2,0,3,5},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case 'C': return Glyph{segs = {{3,5,0,5},{0,5,0,0},{0,0,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'O': return Glyph{segs = {{0,0,3,0},{3,0,3,5},{3,5,0,5},{0,5,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case 'I': return Glyph{segs = {{1,5,2,5},{2,5,2,0},{1,0,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'F': return Glyph{segs = {{3,5,0,5},{0,5,0,0},{0,3,2,3},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'W': return Glyph{segs = {{0,5,1,0},{1,0,2,3},{2,3,3,0},{3,0,3,5},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 4}
	case 'J': return Glyph{segs = {{3,5,3,1},{3,1,1,0},{1,0,0,1},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'Q': return Glyph{segs = {{0,0,3,0},{3,0,3,5},{3,5,0,5},{0,5,0,0},{2,2,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 5}
	case 'X': return Glyph{segs = {{0,5,3,0},{3,5,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case 'Y': return Glyph{segs = {{0,5,2,3},{3,5,2,3},{2,3,2,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case 'Z': return Glyph{segs = {{0,5,3,5},{3,5,0,0},{0,0,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 3}
	case '>': return Glyph{segs = {{0,5,3,2},{3,2,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case '<': return Glyph{segs = {{3,5,0,2},{0,2,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case '+': return Glyph{segs = {{0,2,3,2},{2,5,2,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case '(': return Glyph{segs = {{3,5,1,3},{1,3,3,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	case ')': return Glyph{segs = {{0,5,2,3},{2,3,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0},{0,0,0,0}}, n = 2}
	}
	return Glyph{}
}

// UI scaling (layout/design unchanged, authored in NDC for 16:9):
// glyph width is corrected by aspect so text keeps its proportions at
// any resolution; narrower-than-16:9 windows shrink glyph height by the
// same factor so fixed NDC anchors/columns never overflow sideways.
// At 16:9 (960x540, 1280x720, 1920x1080, ...) both factors are 1 and
// output is identical to the unscaled layout.
hud_x_corr: f32 = 1   // multiplies glyph x extents/advance
hud_y_shrink: f32 = 1 // multiplies glyph height

hud_set_viewport :: proc(win_w, win_h: int) {
	aspect := f32(max(win_w, 1)) / f32(max(win_h, 1))
	hud_x_corr = (16.0 / 9.0) / aspect
	hud_y_shrink = min(1, 1 / hud_x_corr)
}

// Append HUD text as quads in NDC. x,y = top-left, scale = glyph height in NDC.
hud_text :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32, text: string, x, y, scale0: f32, color: [3]f32) {
	scale := scale0 * hud_y_shrink
	xscale := scale0 * hud_x_corr * hud_y_shrink
	cx := x
	thick := scale * 0.09
	for ch0 in text {
		ch := ch0
		if ch >= 'a' && ch <= 'z' { ch -= 32 }
		if ch == ' ' { cx += xscale * 0.55; continue }
		g := glyph(ch)
		for seg in g.segs[:g.n] {
			x1 := cx + seg[0] / 3 * xscale * 0.62
			y1 := y - (5 - seg[1]) / 5 * scale
			x2 := cx + seg[2] / 3 * xscale * 0.62
			y2 := y - (5 - seg[3]) / 5 * scale
			dx, dy := x2 - x1, y2 - y1
			l := max(abs(dx), abs(dy))
			if l == 0 { continue }
			px, py := -dy / l * thick / 2, dx / l * thick / 2
			base := u32(len(verts))
			append(verts,
				Vertex{{x1-px, y1-py, 0}, color, {0,0}, {}},
				Vertex{{x1+px, y1+py, 0}, color, {0,0}, {}},
				Vertex{{x2+px, y2+py, 0}, color, {0,0}, {}},
				Vertex{{x2-px, y2-py, 0}, color, {0,0}, {}})
			append(indices, base, base+1, base+2, base, base+2, base+3)
		}
		cx += xscale * 0.78
	}
}

draw_hud :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program, speed_kmh, rpm: f64, gear: int, lap, best: f64, paused: bool, win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts)
	defer delete(indices)
	white := [3]f32{1, 1, 1}
	yellow := [3]f32{1, 0.85, 0.2}
	hud_text(&verts, &indices, fmt.tprintf("%3.0f KM/H", speed_kmh), 0.28, -0.72, 0.09, white)
	gear_str := gear < 0 ? "R" : gear == 0 ? "N" : fmt.tprintf("%d", gear)
	hud_text(&verts, &indices, gear_str, 0.88, -0.72, 0.13, yellow)
	hud_text(&verts, &indices, fmt.tprintf("RPM %4.0f", rpm), 0.40, -0.86, 0.07, white)
	if lap > 0 {
		hud_text(&verts, &indices, fmt.tprintf("LAP %.1f", lap), -0.95, 0.95, 0.07, white)
	}
	if best > 0 {
		hud_text(&verts, &indices, fmt.tprintf("BEST %.1f", best), -0.95, 0.84, 0.07, yellow)
	}
	if paused {
		hud_text(&verts, &indices, "PAUSED", -0.18, 0.1, 0.12, yellow)
	}
	if len(verts) == 0 { return }
	mesh := upload_mesh(dev, verts[:], indices[:])
	defer {
		dev.destroy_buffer(dev, &mesh.vbuf)
		dev.destroy_buffer(dev, &mesh.ibuf)
	}
	ident := mat_identity()
	dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {0, 0, 0, rhi.draw_flags(false, false, false)})
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
}

MENU_ROWS :: 14

// Two-column content menu: tracks | cars, grouped by category (catalog
// order), scrolling window follows the selection.
draw_menu :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program,
	cat: ^content.Catalog, sel_track, sel_car, col: int, backend_name: string,
	win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts)
	defer delete(indices)
	white := [3]f32{1, 1, 1}
	yellow := [3]f32{1, 0.85, 0.2}
	grey := [3]f32{0.75, 0.8, 0.85}
	// dim backdrop panel
	base := u32(len(verts))
	append(&verts,
		Vertex{{-1, -1, 0}, {0.05, 0.07, 0.12}, {0, 0}, {}},
		Vertex{{1, -1, 0}, {0.05, 0.07, 0.12}, {0, 0}, {}},
		Vertex{{1, 1, 0}, {0.05, 0.07, 0.12}, {0, 0}, {}},
		Vertex{{-1, 1, 0}, {0.05, 0.07, 0.12}, {0, 0}, {}})
	append(&indices, base, base+1, base+2, base, base+2, base+3)

	hud_text(&verts, &indices, "TORCS-ODIN", -0.30, 0.97, 0.11, yellow)
	hud_text(&verts, &indices, fmt.tprintf("TRACKS %d", len(cat.tracks)), -0.97, 0.82, 0.055, col == 0 ? yellow : grey)
	hud_text(&verts, &indices, fmt.tprintf("CARS %d", len(cat.cars)), 0.03, 0.82, 0.055, col == 1 ? yellow : grey)

	draw_column :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		labels: []string, sel: int, x: f32, active: bool) {
		white := [3]f32{1, 1, 1}
		yellow := [3]f32{1, 0.85, 0.2}
		grey := [3]f32{0.75, 0.8, 0.85}
		start := clamp(sel - MENU_ROWS / 2, 0, max(len(labels) - MENU_ROWS, 0))
		for row in 0 ..< MENU_ROWS {
			idx := start + row
			if idx >= len(labels) { break }
			y := 0.72 - f32(row) * 0.085
			is_sel := idx == sel
			color := is_sel ? yellow : (active ? white : grey)
			prefix := is_sel ? "> " : "  "
			text := labels[idx]
			if len(text) > 21 { text = text[:21] }
			hud_text(verts, indices, strings.concatenate({prefix, text}, context.temp_allocator),
				x, y, 0.052, color)
		}
		if start > 0 {
			hud_text(verts, indices, "...", x, 0.72 + 0.055, 0.04, grey)
		}
		if start + MENU_ROWS < len(labels) {
			hud_text(verts, indices, "...", x, 0.72 - f32(MENU_ROWS) * 0.085, 0.04, grey)
		}
	}

	track_labels := make([]string, len(cat.tracks), context.temp_allocator)
	for t, i in cat.tracks {
		track_labels[i] = strings.concatenate({t.category, " ", t.name}, context.temp_allocator)
	}
	car_labels := make([]string, len(cat.cars), context.temp_allocator)
	for c, i in cat.cars {
		car_labels[i] = strings.concatenate({c.category, " ", c.name}, context.temp_allocator)
	}
	draw_column(&verts, &indices, track_labels, sel_track, -0.97, col == 0)
	draw_column(&verts, &indices, car_labels, sel_car, 0.03, col == 1)

	sel_t := cat.tracks[sel_track]
	sel_c := cat.cars[sel_car]
	// 45 chars at scale 0.055 from x=-0.97 stays inside NDC at 16:9;
	// long track+car names are truncated instead of overflowing.
	sel_line := fmt.tprintf("%s + %s", sel_t.name, sel_c.name)
	if len(sel_line) > 45 { sel_line = sel_line[:45] }
	hud_text(&verts, &indices, sel_line, -0.97, -0.56, 0.055, yellow)
	hud_text(&verts, &indices, "TAB COLUMN  UP/DN SELECT  PGUP/PGDN PAGE", -0.97, -0.68, 0.045, white)
	hud_text(&verts, &indices, "ENTER START  WASD DRIVE  QE GEAR  M MENU", -0.97, -0.79, 0.045, white)
	hud_text(&verts, &indices,
		fmt.tprintf("R RESET  P PAUSE  B BACKEND (%s)  ESC QUIT", backend_name),
		-0.97, -0.90, 0.045, white)

	mesh := upload_mesh(dev, verts[:], indices[:])
	defer {
		dev.destroy_buffer(dev, &mesh.vbuf)
		dev.destroy_buffer(dev, &mesh.ibuf)
	}
	ident := mat_identity()
	dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {0, 0, 0, rhi.draw_flags(false, false, false)})
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
}
