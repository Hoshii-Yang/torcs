package main

// Alpha 1.0.2 CMRT-style dashboard (AC Content Manager Race
// Telemetry reference): translucent black panels, white stroke
// digits, coloured RPM segment bar. Layout, bottom-right main
// (gear/speed/RPM), bottom-left pedals+steer, top-right timing
// with delta, top-left track/car/FPS. Tunables live in
// graphics.cfg (dashboard/dashboard_scale/dashboard_alpha) and
// hot-reload with the rest of Graphics_Params.

import "core:fmt"
import "core:math"
import "../rhi"

Dashboard_Data :: struct {
	speed_kmh:  f64,
	rpm:        f64,
	rpm_redline: f64, // 0 = unknown, bar falls back to 8000
	gear:       int,
	throttle:   f64, // 0..1
	brake:      f64, // 0..1
	steer_norm: f64, // -1..1, positive = left
	lap:        int, // completed laps
	lap_cur:    f64, // elapsed this lap, 0 = not started
	lap_last:   f64,
	lap_best:   f64,
	delta:      f64,
	delta_valid: bool,
	track_name: string,
	car_name:   string,
	fps:        f64,
	time:       f64, // sim time, redline blink phase
	paused:     bool,
	touch_layout: bool, // alpha 1.0.4: buttons own the bottom corners
	scale:       f32,
	alpha:       f32,
	minimap_pts:    [][2]f32,
	minimap_closed: bool,
	car_map_x:   f32,
	car_map_y:   f32,
	car_yaw:     f32,
}

DASH_WHITE :: [3]f32{1, 1, 1}
DASH_GREY :: [3]f32{0.62, 0.65, 0.70}
DASH_PANEL :: [3]f32{0.015, 0.02, 0.03}
DASH_GREEN :: [3]f32{0.15, 0.90, 0.35}
DASH_RED :: [3]f32{0.95, 0.20, 0.15}
DASH_YELLOW :: [3]f32{1.0, 0.80, 0.15}
DASH_ORANGE :: [3]f32{1.0, 0.45, 0.10}
DASH_BLUE :: [3]f32{0.30, 0.58, 1.0}
DASH_DARK :: [3]f32{0.16, 0.17, 0.19}

// Rect in NDC: x = left, y = top, w/h positive (right/down).
dash_rect :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		x, y, w, h: f32, color: [3]f32) {
	base := u32(len(verts))
	append(verts,
		Vertex{{x, y - h, 0}, color, {0, 0}, {}},
		Vertex{{x + w, y - h, 0}, color, {0, 0}, {}},
		Vertex{{x + w, y, 0}, color, {0, 0}, {}},
		Vertex{{x, y, 0}, color, {0, 0}, {}})
	append(indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

// 2D line segment expanded to a quad in NDC space (thickness in NDC units).
dash_line :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		x0, y0, x1, y1, half_w_x, half_w_y: f32, color: [3]f32) {
	if half_w_x <= 0 || half_w_y <= 0 { return }
	// Compute perpendicular in isotropic (aspect-corrected) space so
	// horizontal, vertical, and diagonal segments share uniform width.
	ux := (x1 - x0) / half_w_x
	uy := (y1 - y0) / half_w_y
	l := math.sqrt(ux * ux + uy * uy)
	if l < 1e-6 { return }
	nx := -uy / l * half_w_x
	ny :=  ux / l * half_w_y
	base := u32(len(verts))
	append(verts,
		Vertex{{x0 - nx, y0 - ny, 0}, color, {0, 0}, {}},
		Vertex{{x0 + nx, y0 + ny, 0}, color, {0, 0}, {}},
		Vertex{{x1 + nx, y1 + ny, 0}, color, {0, 0}, {}},
		Vertex{{x1 - nx, y1 - ny, 0}, color, {0, 0}, {}})
	append(indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

dash_tri :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		p0, p1, p2: [2]f32, color: [3]f32) {
	base := u32(len(verts))
	append(verts,
		Vertex{{p0.x, p0.y, 0}, color, {0, 0}, {}},
		Vertex{{p1.x, p1.y, 0}, color, {0, 0}, {}},
		Vertex{{p2.x, p2.y, 0}, color, {0, 0}, {}})
	append(indices, base, base + 1, base + 2)
}

// Width hud_text will occupy (mirrors its advance rules).
dash_text_width :: proc(text: string, scale: f32) -> f32 {
	xscale := scale * hud_x_corr * hud_y_shrink
	w: f32 = 0
	for ch in text {
		w += (ch == ' ' ? 0.55 : 0.78) * xscale
	}
	return w
}

dash_text_right :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		text: string, right_x, y, scale: f32, color: [3]f32) {
	hud_text(verts, indices, text,
		right_x - dash_text_width(text, scale), y, scale, color)
}

dash_truncate :: proc(s: string, n: int) -> string {
	if len(s) <= n { return s }
	return s[:n]
}

// mm:ss.mmm, "--:--.---" when unset.
dash_lap_time :: proc(t: f64) -> string {
	if t <= 0 { return "--:--.---" }
	m := int(t) / 60
	sec := t - f64(m * 60)
	return fmt.tprintf("%d:%06.3f", m, sec)
}

draw_dashboard :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline,
		prog: rhi.Program, d: Dashboard_Data, win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
	@(static) panels: [dynamic]Vertex
	@(static) panel_idx: [dynamic]u32
	@(static) verts: [dynamic]Vertex
	@(static) indices: [dynamic]u32
	clear(&panels); clear(&panel_idx)
	clear(&verts); clear(&indices)

	k := clamp(d.scale, 0.5, 2)
	xw := hud_x_corr * hud_y_shrink // design-unit -> NDC x
	yh := hud_y_shrink             // design-unit -> NDC y

	redline := d.rpm_redline > 1000 ? d.rpm_redline : 8000
	rpm_frac := clamp(f32(d.rpm / redline), 0, 1)
	blink := rpm_frac > 0.93 && int(d.time * 5) % 2 == 0

	// ---- main: RPM bar / gear / speed ----
	// Touch layout (alpha 1.0.4): pedals/gear buttons own the
	// bottom-right, so the panel shrinks and moves to right-middle
	// (below the timing panel, above GEAR +/-).
	{
		kk := d.touch_layout ? k * 0.8 : k
		w, h := 0.56 * xw * kk, 0.34 * yh * kk
		x, y := f32(0.97) - w, f32(-0.97) + h // left, top
		if d.touch_layout { y = 0.50 }
		k = kk
		if blink { // red border flash at the limiter
			dash_rect(&panels, &panel_idx, x - 0.008, y + 0.008,
				w + 0.016, h + 0.016, DASH_RED)
		}
		dash_rect(&panels, &panel_idx, x, y, w, h, DASH_PANEL)
		pad := 0.025 * xw * k
		// RPM segment bar
		bar_y := y - 0.025 * yh * k
		bar_h := 0.045 * yh * k
		bar_w := w - 2 * pad
		segs :: 28
		seg_gap := 0.004 * xw * k
		seg_w := (bar_w - seg_gap * (segs - 1)) / segs
		lit := int(rpm_frac * segs + 0.5)
		for i in 0 ..< segs {
			frac := f32(i) / segs
			col := DASH_DARK
			if i < lit {
				switch {
				case blink: col = DASH_RED
				case frac < 0.70: col = DASH_GREEN
				case frac < 0.85: col = DASH_YELLOW
				case frac < 0.95: col = DASH_ORANGE
				case: col = DASH_RED
				}
			}
			dash_rect(&verts, &indices,
				x + pad + f32(i) * (seg_w + seg_gap), bar_y,
				seg_w, bar_h, col)
		}
		// Gear (left, big) + speed (right, big)
		big := 0.16 * k
		row_y := bar_y - bar_h - 0.02 * yh * k
		gear_str := d.gear < 0 ? "R" : d.gear == 0 ? "N" :
			fmt.tprintf("%d", d.gear)
		gear_col := blink ? DASH_RED : DASH_YELLOW
		hud_text(&verts, &indices, gear_str, x + pad, row_y, big, gear_col)
		speed_str := fmt.tprintf("%3.0f", d.speed_kmh)
		dash_text_right(&verts, &indices, speed_str, x + w - pad,
			row_y, big, DASH_WHITE)
		// Bottom row: RPM number + KM/H
		small := 0.045 * k
		bot_y := y - h + 0.065 * yh * k
		hud_text(&verts, &indices, fmt.tprintf("RPM %4.0f", d.rpm),
			x + pad, bot_y, small, DASH_GREY)
		dash_text_right(&verts, &indices, "KM/H", x + w - pad,
			bot_y, small, DASH_GREY)
	}

	k = clamp(d.scale, 0.5, 2)
	// ---- bottom-left: pedals + steer ----
	// Touch layout: steer buttons own bottom-left and the buttons
	// themselves are the pedal feedback, so only a compact steer
	// bar remains, above the steer buttons.
	if d.touch_layout {
		w, h := 0.42 * xw * k, 0.11 * yh * k
		x, y := f32(-0.97), f32(-0.38)
		dash_rect(&panels, &panel_idx, x, y, w, h, DASH_PANEL)
		pad := 0.025 * xw * k
		sx, sw := x + pad, w - 2 * pad
		sy, sh := y - 0.035 * yh * k, 0.028 * yh * k
		dash_rect(&verts, &indices, sx, sy, sw, sh, DASH_DARK)
		dash_rect(&verts, &indices, sx + sw / 2 - 0.002, sy + 0.008,
			0.004, sh + 0.016, DASH_GREY)
		mx := sx + sw * (0.5 - clamp(f32(d.steer_norm), -1, 1) * 0.5)
		dash_rect(&verts, &indices, mx - 0.008 * xw * k, sy + 0.012,
			0.016 * xw * k, sh + 0.024, DASH_BLUE)
		hud_text(&verts, &indices, "STEER", sx,
			sy - sh - 0.028 * yh * k, 0.033 * k, DASH_GREY)
	} else {
		w, h := 0.42 * xw * k, 0.30 * yh * k
		x, y := f32(-0.97), f32(-0.97) + h
		dash_rect(&panels, &panel_idx, x, y, w, h, DASH_PANEL)
		pad := 0.025 * xw * k
		bar_w := 0.05 * xw * k
		bar_h := 0.19 * yh * k
		bar_y := y - 0.025 * yh * k
		for pedal, i in ([2]struct{ v: f64, col: [3]f32, label: string }{
			{d.throttle, DASH_GREEN, "THR"},
			{d.brake, DASH_RED, "BRK"},
		}) {
			bx := x + pad + f32(i) * (bar_w + 0.045 * xw * k)
			dash_rect(&verts, &indices, bx, bar_y, bar_w, bar_h, DASH_DARK)
			fh := bar_h * clamp(f32(pedal.v), 0, 1)
			if fh > 0 {
				dash_rect(&verts, &indices, bx, bar_y - bar_h + fh,
					bar_w, fh, pedal.col)
			}
			hud_text(&verts, &indices, pedal.label, bx,
				bar_y - bar_h - 0.015 * yh * k, 0.033 * k, DASH_GREY)
		}
		// Steer: horizontal track, centre tick, marker.
		sx := x + pad + 2 * bar_w + 0.075 * xw * k
		sw := x + w - pad - sx
		sy := bar_y - 0.05 * yh * k
		sh := 0.028 * yh * k
		dash_rect(&verts, &indices, sx, sy, sw, sh, DASH_DARK)
		dash_rect(&verts, &indices, sx + sw / 2 - 0.002, sy + 0.008,
			0.004, sh + 0.016, DASH_GREY)
		mx := sx + sw * (0.5 - clamp(f32(d.steer_norm), -1, 1) * 0.5)
		dash_rect(&verts, &indices, mx - 0.008 * xw * k, sy + 0.012,
			0.016 * xw * k, sh + 0.024, DASH_BLUE)
		hud_text(&verts, &indices, "STEER", sx,
			sy - sh - 0.03 * yh * k, 0.04 * k, DASH_GREY)
	}

	// ---- top-right: timing + delta ----
	{
		w, h := 0.52 * xw * k, 0.42 * yh * k
		x, y := f32(0.97) - w, f32(0.97)
		dash_rect(&panels, &panel_idx, x, y, w, h, DASH_PANEL)
		pad := 0.025 * xw * k
		row := 0.044 * k
		ry := y - 0.02 * yh * k
		line :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
				label, value: string, x, w, pad, ry, row: f32,
				col: [3]f32) {
			hud_text(verts, indices, label, x + pad, ry, row, DASH_GREY)
			dash_text_right(verts, indices, value, x + w - pad, ry,
				row, col)
		}
		line(&verts, &indices, "LAP",
			fmt.tprintf("%d", d.lap + 1), x, w, pad, ry, row, DASH_WHITE)
		ry -= 0.072 * yh * k
		line(&verts, &indices, "CUR", dash_lap_time(d.lap_cur),
			x, w, pad, ry, row, DASH_WHITE)
		ry -= 0.072 * yh * k
		line(&verts, &indices, "LAST", dash_lap_time(d.lap_last),
			x, w, pad, ry, row, DASH_GREY)
		ry -= 0.072 * yh * k
		line(&verts, &indices, "BEST", dash_lap_time(d.lap_best),
			x, w, pad, ry, row, DASH_YELLOW)
		ry -= 0.072 * yh * k
		delta_str := "--.---"
		delta_col := DASH_GREY
		if d.delta_valid {
			delta_str = fmt.tprintf("%+.3f", d.delta)
			delta_col = d.delta <= 0 ? DASH_GREEN : DASH_RED
		}
		line(&verts, &indices, "DELTA", delta_str,
			x, w, pad, ry, row, delta_col)
		// Delta bar: centre zero, +-2s full scale.
		by := ry - 0.055 * yh * k
		bh := 0.026 * yh * k
		bw := w - 2 * pad
		dash_rect(&verts, &indices, x + pad, by, bw, bh, DASH_DARK)
		dash_rect(&verts, &indices, x + pad + bw / 2 - 0.002,
			by + 0.006, 0.004, bh + 0.012, DASH_GREY)
		if d.delta_valid {
			frac := clamp(f32(d.delta) / 2, -1, 1)
			fw := abs(frac) * bw / 2
			fx := frac < 0 ? x + pad + bw / 2 - fw : x + pad + bw / 2
			if fw > 0 {
				dash_rect(&verts, &indices, fx, by, fw, bh, delta_col)
			}
		}
	}

	// ---- top-left: track / car / FPS ----
	{
		w, h := 0.52 * xw * k, 0.17 * yh * k
		x, y := f32(-0.97), f32(0.97)
		dash_rect(&panels, &panel_idx, x, y, w, h, DASH_PANEL)
		pad := 0.025 * xw * k
		hud_text(&verts, &indices, dash_truncate(d.track_name, 20),
			x + pad, y - 0.02 * yh * k, 0.055 * k, DASH_WHITE)
		hud_text(&verts, &indices, dash_truncate(d.car_name, 18),
			x + pad, y - 0.095 * yh * k, 0.045 * k, DASH_GREY)
		dash_text_right(&verts, &indices,
			fmt.tprintf("%.0f FPS", d.fps), x + w - pad,
			y - 0.02 * yh * k, 0.045 * k, DASH_BLUE)
	}

	// ---- top-left (below track/car panel): track minimap ----
	if len(d.minimap_pts) >= 2 {
		mw, mh := 0.36 * xw * k, 0.36 * yh * k
		mx, my := f32(-0.97), f32(0.97) - 0.19 * yh * k
		dash_rect(&panels, &panel_idx, mx, my, mw, mh, DASH_PANEL)
		cx := mx + mw * 0.5
		cy := my - mh * 0.5
		sx := mw * 0.80
		sy := mh * 0.80
		hwx := 0.0045 * xw * k
		hwy := 0.0045 * yh * k
		n := len(d.minimap_pts)
		seg_count := d.minimap_closed ? n : n - 1
		for i in 0 ..< seg_count {
			p0 := d.minimap_pts[i]
			p1 := d.minimap_pts[(i + 1) % n]
			dash_line(&verts, &indices,
				cx + p0.x * sx, cy + p0.y * sy,
				cx + p1.x * sx, cy + p1.y * sy,
				hwx, hwy, DASH_GREY)
		}
		// Start/finish dot
		sf := d.minimap_pts[0]
		dr_x, dr_y := 0.009 * xw * k, 0.009 * yh * k
		dash_rect(&verts, &indices,
			cx + sf.x * sx - dr_x * 0.5, cy + sf.y * sy + dr_y * 0.5,
			dr_x, dr_y, DASH_WHITE)
		// Player heading arrow
		px := cx + clamp(d.car_map_x, -0.55, 0.55) * sx
		py := cy + clamp(d.car_map_y, -0.55, 0.55) * sy
		c, sn := math.cos(d.car_yaw), math.sin(d.car_yaw)
		fwd_x, fwd_y := c * 0.022 * xw * k, sn * 0.022 * yh * k
		rgt_x, rgt_y := -sn * 0.013 * xw * k, c * 0.013 * yh * k
		dash_tri(&verts, &indices,
			{px + fwd_x, py + fwd_y},
			{px - fwd_x * 0.65 + rgt_x, py - fwd_y * 0.65 + rgt_y},
			{px - fwd_x * 0.65 - rgt_x, py - fwd_y * 0.65 - rgt_y},
			DASH_RED)
	}

	if d.paused {
		hud_text(&verts, &indices, "PAUSED", -0.18, 0.1, 0.12, DASH_YELLOW)
	}

	ident := mat_identity()
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})
	// Panels first (translucent), then bars/text opaque on top.
	if len(panels) > 0 {
		mesh := upload_mesh(dev, panels[:], panel_idx[:])
		dev.set_uniform_vec4(dev, prog, "u_mat_amb",
			{clamp(d.alpha, 0, 1), 0, 0, 1})
		dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags",
			{0, 0, 0, rhi.FLAG_UI})
		pipe2 := pipe^
		pipe2.depth_test = false
		pipe2.blend = true
		pipe2.vao = 0
		dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
		dev.destroy_buffer(dev, &mesh.vbuf)
		dev.destroy_buffer(dev, &mesh.ibuf)
	}
	if len(verts) > 0 {
		mesh := upload_mesh(dev, verts[:], indices[:])
		dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags",
			{0, 0, 0, rhi.draw_flags(false, false, false)})
		pipe2 := pipe^
		pipe2.depth_test = false
		pipe2.vao = 0
		dev.draw(dev, &pipe2, mesh.vbuf, mesh.ibuf, mesh.index_count, nil)
		dev.destroy_buffer(dev, &mesh.vbuf)
		dev.destroy_buffer(dev, &mesh.ibuf)
	}
}
