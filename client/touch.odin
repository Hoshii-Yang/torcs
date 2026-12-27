package main

// Touch input layer (alpha 1.0.3, shared desktop/mobile): a pure
// multi-finger state machine fed by SDL FINGER_* events on mobile
// and by mouse-button events on desktop (same code path, mouse is
// finger id TOUCH_MOUSE_ID). No SDL types here so the state machine
// is unit-testable (touch_test.odin).
//
// Layout (normalized 0..1, x right, y DOWN = SDL finger coords;
// touch_scale multiplies button sizes around their screen-edge
// anchors, clamped to stay on screen):
//   bottom-left : steer LEFT / RIGHT big buttons. Buttons chosen
//                 over a slider: predictable with a second thumb on
//                 the pedals, no calibration/dead-zone tuning; the
//                 binary target is ramp-smoothed (touch_update) so
//                 it does not feel like a keyboard tap. A slider
//                 can be added later behind the same output.
//   bottom-right: BRAKE (left) / GAS (right, taller) big buttons.
//   mid-right   : GEAR - / GEAR + (edge-triggered on finger down).
//   top-right   : pause/menu button (edge-triggered).
//
// Merge rule with keyboard/gamepad (merge_touch_control): pedals
// and ebrake take the max of both sources; steering takes whichever
// source has the larger magnitude (touch ramp vs stick/key), so
// neither fights the other and releasing one hands over cleanly.

import "core:fmt"
import sdl "vendor:sdl3"
import "../content"
import "../rhi"
import "../sim"

TOUCH_MOUSE_ID :: i64(-1) // desktop mouse-as-finger
TOUCH_MAX_FINGERS :: 10

Touch_Button :: enum {
	None,
	Steer_Left,
	Steer_Right,
	Brake,
	Gas,
	Gear_Down,
	Gear_Up,
	Pause,
}

// Edge events returned by touch_down (hold buttons return None and
// are read back through touch_control every frame).
Touch_Event :: enum {
	None,
	Gear_Down,
	Gear_Up,
	Pause,
}

Touch_Rect :: struct { x0, y0, x1, y1: f32 } // normalized, y down

Touch_Layout :: struct {
	rects: [Touch_Button]Touch_Rect,
}

touch_layout :: proc(scale: f32) -> Touch_Layout {
	s := clamp(scale, 0.6, 1.6)
	l: Touch_Layout
	// Steer: anchored bottom-left, grows right/up with scale.
	sw, sh := 0.125 * s, 0.20 * s
	l.rects[.Steer_Left] = {0.015, 1 - 0.02 - sh, 0.015 + sw, 0.98}
	l.rects[.Steer_Right] = {0.015 + sw + 0.015, 1 - 0.02 - sh,
		0.015 + 2 * sw + 0.015, 0.98}
	// Pedals: anchored bottom-right; GAS taller than BRAKE.
	pw := 0.125 * s
	l.rects[.Gas] = {0.985 - pw, 1 - 0.02 - 0.30 * s, 0.985, 0.98}
	l.rects[.Brake] = {0.985 - 2 * pw - 0.015, 1 - 0.02 - 0.24 * s,
		0.985 - pw - 0.015, 0.98}
	// Gear -/+ above the pedals.
	gw, gh := 0.11 * s, 0.13 * s
	gy1 := 1 - 0.02 - 0.30 * s - 0.02
	l.rects[.Gear_Up] = {0.985 - gw, gy1 - gh, 0.985, gy1}
	l.rects[.Gear_Down] = {0.985 - 2 * gw - 0.015, gy1 - gh,
		0.985 - gw - 0.015, gy1}
	// Pause/menu top-right, left of the dashboard timing panel
	// (which owns the extreme corner) so both stay readable.
	l.rects[.Pause] = {0.695 - 0.085 * s, 0.02, 0.695, 0.02 + 0.11 * s}
	return l
}

// Touch UI mode (alpha 1.0.4), stored in Lighting.touch_ui /
// graphics.cfg touch_ui / settings.cfg touch_ui: 0 = off,
// 1 = on, 2 = auto (buttons appear after the first real SDL
// finger touch; desktop mouse does not trigger auto, so desktop
// stays clean until the user opts in via settings/CLI).
TOUCH_UI_OFF :: f32(0)
TOUCH_UI_ON :: f32(1)
TOUCH_UI_AUTO :: f32(2)

touch_ui_active :: proc(mode: f32, seen_finger: bool) -> bool {
	if mode > 1.5 { return seen_finger }
	return mode > 0.5
}

touch_ui_mode_name :: proc(mode: f32) -> string {
	if mode > 1.5 { return "AUTO" }
	return mode > 0.5 ? "ON" : "OFF"
}

touch_hit :: proc(l: ^Touch_Layout, x, y: f32) -> Touch_Button {
	// Later buttons win overlaps at large scale (pause/gear first
	// in practice: iterate in reverse declaration order).
	for bi := int(Touch_Button.Pause); bi > int(Touch_Button.None); bi -= 1 {
		b := Touch_Button(bi)
		r := l.rects[b]
		if x >= r.x0 && x <= r.x1 && y >= r.y0 && y <= r.y1 {
			return b
		}
	}
	return .None
}

Touch_Finger :: struct {
	active: bool,
	id:     i64,
	x, y:   f32,
	btn:    Touch_Button, // current hold button (None = free finger)
}

Touch_State :: struct {
	fingers:     [TOUCH_MAX_FINGERS]Touch_Finger,
	steer_value: f64, // ramp-smoothed -1..1, positive = left
}

touch_find :: proc(st: ^Touch_State, id: i64) -> ^Touch_Finger {
	for &f in st.fingers {
		if f.active && f.id == id { return &f }
	}
	return nil
}

touch_held :: proc(st: ^Touch_State, btn: Touch_Button) -> bool {
	for f in st.fingers {
		if f.active && f.btn == btn { return true }
	}
	return false
}

// Finger down at normalized (x, y). Gear/pause fire once here and
// do not become hold buttons (sliding onto them later must not
// retrigger); steer/pedals become the finger's hold button.
touch_down :: proc(st: ^Touch_State, id: i64, x, y: f32,
		l: ^Touch_Layout) -> Touch_Event {
	if touch_find(st, id) != nil { return .None } // duplicate down
	slot: ^Touch_Finger
	for &f in st.fingers {
		if !f.active { slot = &f; break }
	}
	if slot == nil { return .None } // table full: ignore extra finger
	btn := touch_hit(l, x, y)
	slot^ = {active = true, id = id, x = x, y = y}
	switch btn {
	case .Gear_Up: return .Gear_Up
	case .Gear_Down: return .Gear_Down
	case .Pause: return .Pause
	case .Steer_Left, .Steer_Right, .Brake, .Gas:
		slot.btn = btn
	case .None:
	}
	return .None
}

// Hold hysteresis (alpha1.7.0): a held button keeps the finger
// while it drifts within this margin outside the rect -- the gaps
// between LEFT/RIGHT and BRAKE/GAS are 0.015 wide and GAS sits
// 0.02 below the gear keys, so a thumb wandering into a gap used
// to cut the throttle / recentre the steering mid-corner. x/y
// margins differ because normalized coords stretch over a ~2.2:1
// landscape screen; physically they are about equal (~7mm on a
// 6.7" phone). Entering another hold button still switches at
// once, entering an edge button still releases without firing.
TOUCH_HOLD_MARGIN_X :: f32(0.025)
TOUCH_HOLD_MARGIN_Y :: f32(0.05)

// Finger moved: hold buttons follow the finger (slide GAS<->BRAKE
// or LEFT<->RIGHT without lifting); edge buttons never trigger here.
touch_motion :: proc(st: ^Touch_State, id: i64, x, y: f32,
		l: ^Touch_Layout) {
	f := touch_find(st, id)
	if f == nil { return }
	f.x, f.y = x, y
	btn := touch_hit(l, x, y)
	switch btn {
	case .Steer_Left, .Steer_Right, .Brake, .Gas:
		f.btn = btn
	case .Gear_Down, .Gear_Up, .Pause:
		// Sliding onto an edge button releases the hold (and
		// never retriggers it).
		f.btn = .None
	case .None:
		// Keep the hold while the finger is still within the
		// hysteresis margin of the held button; release only
		// once it has clearly left.
		if f.btn != .None {
			r := l.rects[f.btn]
			if x < r.x0 - TOUCH_HOLD_MARGIN_X ||
			   x > r.x1 + TOUCH_HOLD_MARGIN_X ||
			   y < r.y0 - TOUCH_HOLD_MARGIN_Y ||
			   y > r.y1 + TOUCH_HOLD_MARGIN_Y {
				f.btn = .None
			}
		}
	}
}

touch_up :: proc(st: ^Touch_State, id: i64) {
	if f := touch_find(st, id); f != nil { f^ = {} }
}

touch_reset :: proc(st: ^Touch_State) { st^ = {} }

// Advance the steering ramp toward the held-button target.
// Attack ~3.5/s (full lock in ~0.29s), release ~5/s (centres fast
// when both thumbs lift). dt in seconds, clamped by caller.
touch_update :: proc(st: ^Touch_State, dt: f64) {
	target := 0.0
	if touch_held(st, .Steer_Left) { target += 1 }
	if touch_held(st, .Steer_Right) { target -= 1 }
	rate := target == 0 ? 5.0 : 3.5
	step := rate * clamp(dt, 0, 0.1)
	if st.steer_value < target {
		st.steer_value = min(st.steer_value + step, target)
	} else if st.steer_value > target {
		st.steer_value = max(st.steer_value - step, target)
	}
}

touch_control :: proc(st: ^Touch_State) -> sim.Control {
	return {
		steer = st.steer_value,
		throttle = touch_held(st, .Gas) ? 1 : 0,
		brake = touch_held(st, .Brake) ? 1 : 0,
	}
}

// Merge touch into the keyboard/gamepad control (rule in header).
merge_touch_control :: proc(base: sim.Control,
		tc: sim.Control) -> sim.Control {
	out := base
	out.throttle = max(base.throttle, tc.throttle)
	out.brake = max(base.brake, tc.brake)
	out.ebrake = max(base.ebrake, tc.ebrake)
	if abs(tc.steer) > abs(base.steer) { out.steer = tc.steer }
	return out
}

// Pause button semantics: first tap pauses, tap while paused opens
// the menu (resume there via START, existing menu behaviour).
Touch_Pause_Action :: enum { Pause, Open_Menu }

touch_pause_action :: proc(paused: bool) -> Touch_Pause_Action {
	return paused ? .Open_Menu : .Pause
}

// ---- drawing ----
// Translucent panels (FLAG_UI, alpha = touch_alpha, pressed =
// brighter + more opaque) with stroke-font labels, native
// resolution (drawn after begin_ui_pass). Normalized rect -> NDC:
// x_ndc = 2x-1, y_ndc = 1-2y (top edge = y0).

touch_button_label :: proc(b: Touch_Button) -> string {
	switch b {
	case .Steer_Left: return "<"
	case .Steer_Right: return ">"
	case .Brake: return "BRAKE"
	case .Gas: return "GAS"
	case .Gear_Down: return "GEAR -"
	case .Gear_Up: return "GEAR +"
	case .Pause: return "II"
	case .None: return ""
	}
	return ""
}

draw_touch_ui :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline,
		prog: rhi.Program, st: ^Touch_State, scale, alpha: f32,
		win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
	@(static) panels: [dynamic]Vertex
	@(static) panel_idx: [dynamic]u32
	@(static) verts: [dynamic]Vertex
	@(static) indices: [dynamic]u32
	clear(&panels); clear(&panel_idx)
	clear(&verts); clear(&indices)
	l := touch_layout(scale)
	for bi := int(Touch_Button.Steer_Left); bi <= int(Touch_Button.Pause); bi += 1 {
		b := Touch_Button(bi)
		r := l.rects[b]
		pressed := touch_held(st, b)
		x := 2 * r.x0 - 1
		y := 1 - 2 * r.y0 // top
		w := 2 * (r.x1 - r.x0)
		h := 2 * (r.y1 - r.y0)
		col := pressed ? [3]f32{0.10, 0.35, 0.85} : [3]f32{0.02, 0.03, 0.05}
		if b == .Gas && pressed { col = {0.10, 0.55, 0.20} }
		if b == .Brake && pressed { col = {0.65, 0.12, 0.08} }
		dash_rect(&panels, &panel_idx, x, y, w, h, col)
		// Border ticks so the button reads over bright scenery.
		bc := pressed ? [3]f32{1, 1, 1} : [3]f32{0.55, 0.62, 0.72}
		t: f32 = 0.006
		dash_rect(&verts, &indices, x, y, w, t, bc)
		dash_rect(&verts, &indices, x, y - h + t, w, t, bc)
		dash_rect(&verts, &indices, x, y, t, h, bc)
		dash_rect(&verts, &indices, x + w - t, y, t, h, bc)
		label := touch_button_label(b)
		ts: f32 = b == .Steer_Left || b == .Steer_Right ? 0.11 :
			b == .Pause ? 0.07 :
			b == .Gear_Down || b == .Gear_Up ? 0.038 : 0.05
		tw := dash_text_width(label, ts)
		hud_text(&verts, &indices, label,
			x + (w - tw) / 2, y - h / 2 + ts * hud_y_shrink / 2,
			ts, pressed ? [3]f32{1, 1, 1} : [3]f32{0.85, 0.90, 0.96})
	}
	ident := mat_identity()
	dev.set_uniform_mat4(dev, prog, "u_mvp", &ident)
	dev.set_uniform_vec4(dev, prog, "u_model_pos_yaw", {})
	if len(panels) > 0 {
		mesh := upload_mesh(dev, panels[:], panel_idx[:])
		dev.set_uniform_vec4(dev, prog, "u_mat_amb",
			{clamp(alpha, 0, 1), 0, 0, 1})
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

// ---- menu touch ----
// Hit regions mirror menu_build's NDC layout (menu.odin): home item
// i quad x[-0.94,-0.09] y[0.48-0.16i-0.11, +0.035]; list row r quad
// x[-0.98,0.10] y[0.52-0.078r-0.062, +0.018] with the same visible
// window (start) computation; settings row r quad x[-0.98,0.98]
// y[SETTINGS_TOP-SETTINGS_STEP*r-0.052, +0.014] (menu.odin);
//// category label around (0.28,0.68);
// footer bar y<-0.88 = back. Semantics: home tap = activate;
// list/settings tap = select/highlight, tap the selected row again
// = confirm (list) / adjust +1 right half, -1 left half (settings);
// info-card top/bottom half = page up/down; category tap cycles.

menu_ndc :: proc(nx, ny: f32) -> (f32, f32) {
	return 2 * nx - 1, 1 - 2 * ny
}

// Desktop mouse hover: move the highlight without activating.
menu_touch_hover :: proc(m: ^Menu_State, cat: ^content.Catalog,
		nx, ny: f32) {
	x, y := menu_ndc(nx, ny)
	// BACK button hover (sub-pages, top-left, all themes).
	if m.page != .Home {
		bx0, by0, bx1, by1 := menu_back_rect()
		hover := x >= bx0 && x <= bx1 && y >= by0 && y <= by1
		if hover != m.back_hover { m.back_hover = hover; m.dirty = true }
		if hover { return }
	}
	switch m.page {
	case .Home:
		for i in 0 ..< len(HOME_ITEMS) {
			x0, y0, x1, y1 := menu_home_rect(MENU_THEME_CUR, i)
			if x >= x0 && x <= x1 && y >= y0 && y <= y1 {
				if m.home_cursor != i { m.home_cursor = i; m.dirty = true }
				return
			}
		}
	case .Settings:
		for row in 0 ..< SETTINGS_ROWS {
			x0, y0, x1, y1 := menu_settings_rect(MENU_THEME_CUR, row)
			if x >= x0 && x <= x1 && y >= y0 && y <= y1 {
				if m.settings_cursor != row {
					m.settings_cursor = row; m.dirty = true
				}
				return
			}
		}
	case .Tracks, .Cars:
		// Hover selects the row under the pointer (same as tap).
		_ = menu_touch_tap_list(m, cat, x, y, false)
	}
}

menu_touch_tap_list :: proc(m: ^Menu_State, cat: ^content.Catalog,
		x, y: f32, activate: bool) -> bool {
	tracks := m.page == .Tracks
	list := menu_filtered(m, cat, tracks)
	if len(list) == 0 { return false }
	sel := tracks ? m.sel_track : m.sel_car
	pos := 0
	for v, i in list { if v == sel { pos = i; break } }
	start := clamp(pos - MENU_ROWS / 2, 0, max(len(list) - MENU_ROWS, 0))
	for row in 0 ..< MENU_ROWS {
		if start + row >= len(list) { break }
		top := 0.52 - f32(row) * 0.078
		if x >= -0.98 && x <= 0.10 && y <= top + 0.018 &&
		   y >= top - 0.062 {
			idx := list[start + row]
			if tracks { m.sel_track = idx } else { m.sel_car = idx }
			m.dirty = true
			return idx == sel // was already selected
		}
	}
	return false
}

// One tap (finger down / mouse click) in the menu. Returns the
// same Menu_Action menu_handle_key would, reusing it where the
// semantics line up so keyboard/gamepad/touch cannot drift.
menu_touch_tap :: proc(m: ^Menu_State, cat: ^content.Catalog,
		cfg: ^Client_Config, nx, ny: f32,
		path: string = SETTINGS_PATH) -> Menu_Action {
	x, y := menu_ndc(nx, ny)
	m.dirty = true
	// BACK button (top-left, all sub-pages/themes) = ESC.
	if m.page != .Home {
		bx0, by0, bx1, by1 := menu_back_rect()
		if x >= bx0 && x <= bx1 && y >= by0 && y <= by1 {
			m.back_hover = false
			fmt.printf("[touch] menu BACK tap\n")
			return menu_handle_key(m, cat, cfg, sdl.K_ESCAPE, path)
		}
	}
	// Footer bar = back on sub-pages.
	if y < -0.88 && m.page != .Home {
		return menu_handle_key(m, cat, cfg, sdl.K_ESCAPE, path)
	}
	switch m.page {
	case .Home:
		for i in 0 ..< len(HOME_ITEMS) {
			x0, y0, x1, y1 := menu_home_rect(cfg.menu_theme, i)
			if x >= x0 && x <= x1 && y >= y0 && y <= y1 {
				m.home_cursor = i
				fmt.printf("[touch] menu home tap %d %s\n", i, HOME_ITEMS[i])
				return menu_handle_key(m, cat, cfg, sdl.K_RETURN, path)
			}
		}
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		// Category label "< CAT >" around x 0.28..0.95, y 0.60..0.72:
		// left third cycles -1, rest +1.
		if y >= 0.62 && y <= 0.78 && x >= 0.20 {
			delta := x < 0.45 ? -1 : 1
			menu_cycle_category(m, cat, tracks, delta)
			return .None
		}
		// Time/weather chips under the info card (tracks only).
		if tracks && y >= -0.82 && y <= -0.66 && x >= 0.16 {
			row := x < 0.58 ? 8 : 9
			mid := row == 8 ? f32(0.355) : f32(0.775)
			act := settings_adjust(cfg, row, x < mid ? -1 : 1)
			settings_save(cfg, path)
			return act
		}
		// Info card (x 0.16..0.97, y -0.62..0.52): page up/down.
		if x >= 0.16 && x <= 0.97 && y >= -0.62 && y <= 0.52 {
			return menu_handle_key(m, cat, cfg,
				y > -0.05 ? sdl.K_PAGEUP : sdl.K_PAGEDOWN, path)
		}
		was_selected := menu_touch_tap_list(m, cat, x, y, true)
		if was_selected {
			// Second tap on the selected row confirms (back home).
			return menu_handle_key(m, cat, cfg, sdl.K_RETURN, path)
		}
	case .Settings:
		for row in 0 ..< SETTINGS_ROWS {
			x0, y0, x1, y1 := menu_settings_rect(cfg.menu_theme, row)
			if x >= x0 && x <= x1 && y >= y0 && y <= y1 {
				if m.settings_cursor != row {
					m.settings_cursor = row
					return .None
				}
				// Tap again: left half -1, right half +1 (tile
				// centre in Metro, screen centre in list themes).
				mid := cfg.menu_theme == 2 ? (x0 + x1) / 2 : 0
				return menu_handle_key(m, cat, cfg,
					x < mid ? sdl.K_LEFT : sdl.K_RIGHT, path)
			}
		}
	}
	return .None
}

// ---- menu drag / swipe scroll / slider drag ----
// Pointer down records a potential drag instead of tapping at
// once: on Tracks/Cars a vertical swipe scrolls the list (finger
// up = selection forward, one row per 0.039 normalized height =
// the 0.078 NDC row step in menu_touch_tap_list); on Settings a
// horizontal drag starting on a slider row (18-22) adjusts its
// value; on other pages a drag just suppresses the tap. Release
// without dragging runs the original menu_touch_tap, so tap
// semantics are unchanged apart from firing on release (mobile
// convention) -- and a swipe starting on the already-selected
// row no longer confirms it before the finger moves. Only the
// first pointer drags; extra fingers are ignored until it lifts
// (anti-mistouch).
MENU_DRAG_THRESHOLD :: f32(0.02) // ~half a list row
MENU_DRAG_ROW_H :: f32(0.039)

menu_drag_down :: proc(m: ^Menu_State, cfg: ^Client_Config,
		id: i64, nx, ny: f32) {
	if m.drag_active { return }
	m.drag_active = true
	m.drag_id = id
	m.drag_start_x = nx
	m.drag_start_y = ny
	m.drag_last_y = ny
	m.drag_rows = 0
	m.drag_moved = false
	m.slider_row = -1
	m.slider_changed = false
	// Grab a settings slider row: select it now (so the value
	// being dragged is the highlighted one) but change nothing
	// until the finger actually travels -- a plain tap keeps
	// its select / +-5% semantics via menu_touch_tap on release.
	if m.page == .Settings {
		x, y := menu_ndc(nx, ny)
		for row in 0 ..< SETTINGS_ROWS {
			x0, y0, x1, y1 := menu_settings_rect(cfg.menu_theme, row)
			if x >= x0 && x <= x1 && y >= y0 && y <= y1 {
				if v, _, _, ok := settings_slider(cfg, row); ok {
					m.slider_row = row
					m.slider_start_val = v^
					if m.settings_cursor != row {
						m.settings_cursor = row
						m.dirty = true
					}
				}
				break
			}
		}
	}
}

menu_drag_motion :: proc(m: ^Menu_State, cat: ^content.Catalog,
		cfg: ^Client_Config, id: i64, nx, ny: f32) {
	if !m.drag_active || id != m.drag_id { return }
	dy := ny - m.drag_last_y
	m.drag_last_y = ny
	if !m.drag_moved {
		// A slider grab also becomes a drag on horizontal travel;
		// list pages stay vertical-only so a sideways wiggle
		// there still counts as a tap.
		horiz := m.slider_row >= 0 &&
			abs(nx - m.drag_start_x) >= MENU_DRAG_THRESHOLD
		if abs(ny - m.drag_start_y) < MENU_DRAG_THRESHOLD && !horiz {
			return
		}
		m.drag_moved = true
		dy = ny - m.drag_start_y // count the threshold travel too
	}
	if m.slider_row >= 0 {
		// Relative drag: one row width of finger travel = the
		// full value range, offset from the grab value so the
		// value never jumps to the finger (which would also
		// hide the bar under the fingertip). Live per-frame
		// uniform read, no reload; saved on release.
		if v, lo, hi, ok := settings_slider(cfg, m.slider_row); ok {
			x0, _, x1, _ := menu_settings_rect(cfg.menu_theme,
				m.slider_row)
			row_w := max((x1 - x0) / 2, 0.01) // NDC -> normalized
			nv := clamp(m.slider_start_val +
				(nx - m.drag_start_x) / row_w * (hi - lo), lo, hi)
			if nv != v^ {
				v^ = nv
				m.slider_changed = true
				m.dirty = true
			}
		}
		return
	}
	if m.page != .Tracks && m.page != .Cars { return }
	m.drag_rows += -dy / MENU_DRAG_ROW_H
	// Epsilon: an exact N-row swipe lands at N-1e-7 in f32 and
	// must still count as N rows.
	whole := int(m.drag_rows +
		(m.drag_rows >= 0 ? f32(0.001) : f32(-0.001)))
	if whole != 0 {
		m.drag_rows -= f32(whole)
		menu_move_list(m, cat, m.page == .Tracks, whole)
	}
}

// Release: tap only if this pointer never became a drag. A
// slider drag persists on release and never also taps (+-5%).
menu_drag_up :: proc(m: ^Menu_State, cat: ^content.Catalog,
		cfg: ^Client_Config, id: i64, nx, ny: f32,
		path: string = SETTINGS_PATH) -> Menu_Action {
	if !m.drag_active || id != m.drag_id { return .None }
	moved := m.drag_moved
	changed := m.slider_changed
	m.drag_active = false
	m.drag_moved = false
	m.slider_row = -1
	m.slider_changed = false
	if moved {
		if changed { settings_save(cfg, path) }
		return .None
	}
	return menu_touch_tap(m, cat, cfg, nx, ny, path)
}

// Cancel (finger canceled / pointer lost): end drag, never tap,
// and roll a half-dragged slider back to its grab value.
menu_drag_cancel :: proc(m: ^Menu_State, cfg: ^Client_Config, id: i64) {
	if m.drag_active && id == m.drag_id {
		if m.slider_changed {
			if v, _, _, ok := settings_slider(cfg, m.slider_row); ok {
				v^ = m.slider_start_val
				m.dirty = true
			}
		}
		m.drag_active = false
		m.drag_moved = false
		m.slider_row = -1
		m.slider_changed = false
	}
}
