package main

import "core:fmt"
import "../rhi"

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
	}
	return Glyph{}
}

// Append HUD text as quads in NDC. x,y = top-left, scale = glyph height in NDC.
hud_text :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32, text: string, x, y, scale: f32, color: [3]f32) {
	cx := x
	thick := scale * 0.09
	for ch in text {
		if ch == ' ' { cx += scale * 0.55; continue }
		g := glyph(ch)
		for seg in g.segs[:g.n] {
			x1 := cx + seg[0] / 3 * scale * 0.62
			y1 := y - (5 - seg[1]) / 5 * scale
			x2 := cx + seg[2] / 3 * scale * 0.62
			y2 := y - (5 - seg[3]) / 5 * scale
			dx, dy := x2 - x1, y2 - y1
			l := max(abs(dx), abs(dy))
			if l == 0 { continue }
			px, py := -dy / l * thick / 2, dx / l * thick / 2
			base := u32(len(verts))
			append(verts,
				Vertex{{x1-px, y1-py, 0}, color, {0,0}},
				Vertex{{x1+px, y1+py, 0}, color, {0,0}},
				Vertex{{x2+px, y2+py, 0}, color, {0,0}},
				Vertex{{x2-px, y2-py, 0}, color, {0,0}})
			append(indices, base, base+1, base+2, base, base+2, base+3)
		}
		cx += scale * 0.78
	}
}

draw_hud :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program, speed_kmh, rpm: f64, gear: int, lap, best: f64, paused: bool) {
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
	dev.set_uniform_i32(dev, prog, "u_use_tex", 0)
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
}

draw_menu :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program, sel: int) {
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts)
	defer delete(indices)
	white := [3]f32{1, 1, 1}
	yellow := [3]f32{1, 0.85, 0.2}
	hud_text(&verts, &indices, "TORCS-ODIN", -0.45, 0.75, 0.16, yellow)
	hud_text(&verts, &indices, sel == 0 ? "> TRACK JARAMA" : "  TRACK JARAMA", -0.55, 0.35, 0.09, sel == 0 ? yellow : white)
	hud_text(&verts, &indices, sel == 1 ? "> CAR CAVALLO 360" : "  CAR CAVALLO 360", -0.55, 0.18, 0.09, sel == 1 ? yellow : white)
	hud_text(&verts, &indices, "ENTER START  WASD DRIVE  QE GEAR", -0.75, -0.25, 0.06, white)
	hud_text(&verts, &indices, "R RESET  P PAUSE  ESC QUIT", -0.75, -0.38, 0.06, white)
	mesh := upload_mesh(dev, verts[:], indices[:])
	defer {
		dev.destroy_buffer(dev, &mesh.vbuf)
		dev.destroy_buffer(dev, &mesh.ibuf)
	}
	ident := mat_identity()
	dev.set_uniform_i32(dev, prog, "u_use_tex", 0)
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	pipe2 := pipe^
	pipe2.depth_test = false
	pipe2.vao = 0
	dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
}
