package main

import "core:os"
import "core:strings"
import "core:testing"
import "../content"
import "../sim"

// Per-test temp path passed explicitly to menu_touch_tap (tests run on
// 4 threads, so no shared global override) to never touch settings.cfg.
temp_settings_file :: proc(t: ^testing.T) -> string {
	f, err := os.create_temp_file("", "torcs-menu-test-*.cfg")
	testing.expect(t, err == nil)
	if err != nil { return "" }
	path := strings.clone(os.name(f))
	os.close(f)
	return path
}

remove_temp_settings_file :: proc(path: string) {
	if path != "" {
		os.remove(path)
		delete(path)
	}
}

@(test)
test_touch_layout_hit :: proc(t: ^testing.T) {
	l := touch_layout(1)
	// Button centres hit themselves; screen centre hits nothing.
	for bi := int(Touch_Button.Steer_Left);
	    bi <= int(Touch_Button.Pause); bi += 1 {
		b := Touch_Button(bi)
		r := l.rects[b]
		testing.expect(t, touch_hit(&l, (r.x0 + r.x1) / 2,
			(r.y0 + r.y1) / 2) == b)
		testing.expect(t, r.x0 >= 0 && r.x1 <= 1 &&
			r.y0 >= 0 && r.y1 <= 1)
	}
	testing.expect(t, touch_hit(&l, 0.5, 0.5) == .None)
	// Steer left is left of steer right; gas right of brake;
	// pause top-right; gear above gas.
	testing.expect(t, l.rects[.Steer_Left].x1 <
		l.rects[.Steer_Right].x0)
	testing.expect(t, l.rects[.Brake].x1 < l.rects[.Gas].x0)
	testing.expect(t, l.rects[.Pause].y1 < 0.2 &&
		l.rects[.Pause].x0 > 0.55)
	testing.expect(t, l.rects[.Gear_Up].y1 <= l.rects[.Gas].y0)
	// Scale grows buttons but stays on screen.
	big := touch_layout(1.6)
	testing.expect(t, big.rects[.Gas].x1 - big.rects[.Gas].x0 >
		l.rects[.Gas].x1 - l.rects[.Gas].x0)
	testing.expect(t, big.rects[.Steer_Right].x1 <= 1)
}

@(test)
test_touch_multifinger_control :: proc(t: ^testing.T) {
	l := touch_layout(1)
	st: Touch_State
	gas := l.rects[.Gas]
	left := l.rects[.Steer_Left]
	// Two fingers: gas + steer left at once.
	testing.expect(t, touch_down(&st, 1,
		(gas.x0 + gas.x1) / 2, (gas.y0 + gas.y1) / 2, &l) == .None)
	testing.expect(t, touch_down(&st, 2,
		(left.x0 + left.x1) / 2, (left.y0 + left.y1) / 2, &l) == .None)
	// Duplicate down for same id is ignored.
	_ = touch_down(&st, 1, 0.5, 0.5, &l)
	ctrl := touch_control(&st)
	testing.expect(t, ctrl.throttle == 1 && ctrl.brake == 0)
	// Steering ramps, not instant.
	touch_update(&st, 0.1)
	testing.expect(t, st.steer_value > 0.3 && st.steer_value < 0.4)
	for _ in 0 ..< 10 { touch_update(&st, 0.1) }
	testing.expect(t, st.steer_value == 1)
	// Slide gas finger onto brake: hold follows.
	brake := l.rects[.Brake]
	touch_motion(&st, 1, (brake.x0 + brake.x1) / 2,
		(brake.y0 + brake.y1) / 2, &l)
	ctrl = touch_control(&st)
	testing.expect(t, ctrl.throttle == 0 && ctrl.brake == 1)
	// Slide off all buttons releases.
	touch_motion(&st, 1, 0.5, 0.5, &l)
	testing.expect(t, touch_control(&st).brake == 0)
	// Lift steer: value recentres at release rate.
	touch_up(&st, 2)
	touch_update(&st, 0.1)
	testing.expect(t, st.steer_value == 0.5)
	for _ in 0 ..< 10 { touch_update(&st, 0.1) }
	testing.expect(t, st.steer_value == 0)
	// Unknown id up/motion are harmless.
	touch_up(&st, 99)
	touch_motion(&st, 99, 0.5, 0.5, &l)
}

@(test)
test_touch_edge_buttons :: proc(t: ^testing.T) {
	l := touch_layout(1)
	st: Touch_State
	up := l.rects[.Gear_Up]
	pause := l.rects[.Pause]
	testing.expect(t, touch_down(&st, 1,
		(up.x0 + up.x1) / 2, (up.y0 + up.y1) / 2, &l) == .Gear_Up)
	// Sliding onto gear/pause must not retrigger.
	gas := l.rects[.Gas]
	_ = touch_down(&st, 2, (gas.x0 + gas.x1) / 2,
		(gas.y0 + gas.y1) / 2, &l)
	touch_motion(&st, 2, (pause.x0 + pause.x1) / 2,
		(pause.y0 + pause.y1) / 2, &l)
	testing.expect(t, !touch_held(&st, .Gas))
	testing.expect(t, touch_down(&st, 3,
		(pause.x0 + pause.x1) / 2, (pause.y0 + pause.y1) / 2,
		&l) == .Pause)
	testing.expect(t, touch_pause_action(false) == .Pause)
	testing.expect(t, touch_pause_action(true) == .Open_Menu)
	// Finger table full: extra downs ignored, no crash.
	for i in 0 ..< TOUCH_MAX_FINGERS + 5 {
		_ = touch_down(&st, i64(100 + i), 0.5, 0.5, &l)
	}
}

@(test)
test_touch_hold_hysteresis :: proc(t: ^testing.T) {
	l := touch_layout(1)
	st: Touch_State
	left := l.rects[.Steer_Left]
	right := l.rects[.Steer_Right]
	gas := l.rects[.Gas]
	brake := l.rects[.Brake]
	// Hold LEFT, drift into the LEFT/RIGHT gap: still steering.
	_ = touch_down(&st, 1, (left.x0 + left.x1) / 2,
		(left.y0 + left.y1) / 2, &l)
	touch_motion(&st, 1, (left.x1 + right.x0) / 2,
		(left.y0 + left.y1) / 2, &l)
	testing.expect(t, touch_held(&st, .Steer_Left))
	// Drift above the button within the y margin: still held.
	touch_motion(&st, 1, (left.x0 + left.x1) / 2,
		left.y0 - TOUCH_HOLD_MARGIN_Y / 2, &l)
	testing.expect(t, touch_held(&st, .Steer_Left))
	// Drift clearly away: released.
	touch_motion(&st, 1, (left.x0 + left.x1) / 2,
		left.y0 - TOUCH_HOLD_MARGIN_Y - 0.05, &l)
	testing.expect(t, !touch_held(&st, .Steer_Left))
	// From the gap, sliding into RIGHT switches at once.
	_ = touch_down(&st, 2, (left.x0 + left.x1) / 2,
		(left.y0 + left.y1) / 2, &l)
	touch_motion(&st, 2, (left.x1 + right.x0) / 2,
		(left.y0 + left.y1) / 2, &l)
	testing.expect(t, touch_held(&st, .Steer_Left))
	touch_motion(&st, 2, (right.x0 + right.x1) / 2,
		(right.y0 + right.y1) / 2, &l)
	testing.expect(t, touch_held(&st, .Steer_Right) &&
		!touch_held(&st, .Steer_Left))
	// Hold GAS, drift into the GAS/gear gap above it: throttle
	// stays on; drift into the BRAKE/GAS gap: still GAS, then
	// entering BRAKE switches.
	_ = touch_down(&st, 3, (gas.x0 + gas.x1) / 2,
		(gas.y0 + gas.y1) / 2, &l)
	touch_motion(&st, 3, (gas.x0 + gas.x1) / 2, gas.y0 - 0.01, &l)
	testing.expect(t, touch_control(&st).throttle == 1)
	touch_motion(&st, 3, (brake.x1 + gas.x0) / 2,
		(gas.y0 + gas.y1) / 2, &l)
	testing.expect(t, touch_control(&st).throttle == 1 &&
		touch_control(&st).brake == 0)
	touch_motion(&st, 3, (brake.x0 + brake.x1) / 2,
		(brake.y0 + brake.y1) / 2, &l)
	testing.expect(t, touch_control(&st).throttle == 0 &&
		touch_control(&st).brake == 1)
	// A finger that started on empty screen gains no hysteresis:
	// passing through a gap acquires nothing.
	touch_up(&st, 2)
	touch_up(&st, 3)
	_ = touch_down(&st, 4, 0.5, 0.5, &l)
	touch_motion(&st, 4, (left.x1 + right.x0) / 2,
		(left.y0 + left.y1) / 2, &l)
	testing.expect(t, !touch_held(&st, .Steer_Left) &&
		!touch_held(&st, .Steer_Right))
}

@(test)
test_touch_merge_rule :: proc(t: ^testing.T) {
	base := sim.Control{steer = -0.3, throttle = 0.4, brake = 0}
	tc := sim.Control{steer = 0.8, throttle = 1, brake = 0.5}
	m := merge_touch_control(base, tc)
	testing.expect(t, m.throttle == 1 && m.brake == 0.5 &&
		m.steer == 0.8) // pedals max, steer larger magnitude
	m2 := merge_touch_control(
		sim.Control{steer = 1}, sim.Control{steer = -0.2})
	testing.expect(t, m2.steer == 1) // keyboard full lock wins
	m3 := merge_touch_control(sim.Control{}, sim.Control{})
	testing.expect(t, m3.steer == 0 && m3.throttle == 0)
}

@(test)
test_touch_graphics_params :: proc(t: ^testing.T) {
	base: Graphics_Params
	base.render_scale = 1
	p, ok := graphics_params_parse(
		"touch_ui = 1\ntouch_scale = 1.3\ntouch_alpha = 0.5\nrender_scale = 0.5\n",
		base)
	testing.expect(t, ok && p.touch_ui == 1 && p.touch_scale == 1.3 &&
		p.touch_alpha == 0.5 && p.render_scale == 0.5)
	// Out-of-range values clamp instead of breaking the frame.
	p2, ok2 := graphics_params_parse("render_scale = 0.1\ntouch_scale = 9\n", base)
	testing.expect(t, ok2 && p2.render_scale == 0.5 &&
		p2.touch_scale == 1.6)
}

@(test)
test_menu_touch_hit :: proc(t: ^testing.T) {
	tmp_path := temp_settings_file(t)
	defer remove_temp_settings_file(tmp_path)
	// Minimal catalog: menu_touch only reads counts/categories
	// through menu_filtered on list pages.
	cat: content.Catalog
	m: Menu_State
	m.page = .Home
	cfg: Client_Config
	// Hover over TRACK SELECT (item 1, NDC x -0.5 y 0.28 -> 0.25,0.36)
	// highlights it without activating.
	menu_touch_hover(&m, &cat, 0.25, 0.36)
	testing.expect(t, m.home_cursor == 1 && m.page == .Home)
	// Tap SETTINGS (item 3, NDC x -0.5 y -0.04 -> 0.25,0.52) opens it.
	act := menu_touch_tap(&m, &cat, &cfg, 0.25, 0.52, tmp_path)
	testing.expect(t, act == .None && m.page == .Settings &&
		m.home_cursor == 3)
	// Settings: tap row 2 (NDC y 0.466 -> ny 0.267, 22-row
	// geometry) selects only; tap again right half adjusts (+1).
	_ = menu_touch_tap(&m, &cat, &cfg, 0.5, 0.267, tmp_path)
	testing.expect(t, m.settings_cursor == 2)
	act = menu_touch_tap(&m, &cat, &cfg, 0.75, 0.267, tmp_path)
	testing.expect(t, act == .Settings_Window)
	// Persisted to the temp file, not the real settings.cfg.
	if data, err := os.read_entire_file(tmp_path, context.temp_allocator); err == nil {
		testing.expect(t, strings.contains(string(data), "auto_gear=off"))
	} else {
		testing.expect(t, false)
	}
	// CONTENT DOWNLOAD row 17 (NDC y -0.239 -> ny 0.619): tap
	// selects, tap again triggers the download action.
	_ = menu_touch_tap(&m, &cat, &cfg, 0.5, 0.619, tmp_path)
	testing.expect(t, m.settings_cursor == 17)
	act = menu_touch_tap(&m, &cat, &cfg, 0.75, 0.619, tmp_path)
	testing.expect(t, act == .Content_Download)
	// Footer tap goes back home.
	_ = menu_touch_tap(&m, &cat, &cfg, 0.5, 0.97, tmp_path)
	testing.expect(t, m.page == .Home)
	// Tap outside items does nothing.
	act = menu_touch_tap(&m, &cat, &cfg, 0.5, 0.05, tmp_path)
	testing.expect(t, act == .None && m.page == .Home)
}

@(test)
test_touch_ui_mode :: proc(t: ^testing.T) {
	// off/on ignore the finger latch; auto needs a real finger.
	testing.expect(t, !touch_ui_active(TOUCH_UI_OFF, true))
	testing.expect(t, touch_ui_active(TOUCH_UI_ON, false))
	testing.expect(t, !touch_ui_active(TOUCH_UI_AUTO, false))
	testing.expect(t, touch_ui_active(TOUCH_UI_AUTO, true))
	testing.expect(t, touch_ui_mode_name(0) == "OFF" &&
		touch_ui_mode_name(1) == "ON" &&
		touch_ui_mode_name(2) == "AUTO")
	// Settings row cycles OFF -> AUTO -> ON -> OFF (and back).
	cfg: Client_Config
	cfg.lighting.touch_ui = TOUCH_UI_OFF
	_ = settings_adjust(&cfg, 14, 1)
	testing.expect(t, cfg.lighting.touch_ui == TOUCH_UI_AUTO)
	_ = settings_adjust(&cfg, 14, 1)
	testing.expect(t, cfg.lighting.touch_ui == TOUCH_UI_ON)
	_ = settings_adjust(&cfg, 14, 1)
	testing.expect(t, cfg.lighting.touch_ui == TOUCH_UI_OFF)
	_ = settings_adjust(&cfg, 14, -1)
	testing.expect(t, cfg.lighting.touch_ui == TOUCH_UI_ON)
	testing.expect(t, settings_row_label(14) == "TOUCH UI" &&
		settings_row_value(&cfg, 14) == "ON")
	// graphics.cfg accepts the auto value.
	base := graphics_params_from_lighting(&cfg.lighting)
	p, ok := graphics_params_parse("touch_ui = 2\n", base)
	testing.expect(t, ok && p.touch_ui == 2)
}

@(test)
test_menu_back_button :: proc(t: ^testing.T) {
	tmp_path := temp_settings_file(t)
	defer remove_temp_settings_file(tmp_path)
	cat: content.Catalog
	cfg: Client_Config
	// BACK rect centre NDC (-0.855, 0.725) -> normalized.
	bx0, by0, bx1, by1 := menu_back_rect()
	nx := ((bx0 + bx1) / 2 + 1) / 2
	ny := (1 - (by0 + by1) / 2) / 2
	for theme in 0 ..< 3 {
		cfg.menu_theme = theme
		for page in ([?]Menu_Page{.Tracks, .Cars, .Settings}) {
			m: Menu_State
			m.page = page
			_ = menu_touch_tap(&m, &cat, &cfg, nx, ny, tmp_path)
			testing.expect(t, m.page == .Home)
		}
	}
	// Metro settings tile hit: row 16 tile centre selects, tap
	// again on right half triggers CONTENT DOWNLOAD.
	cfg.menu_theme = 2
	m: Menu_State
	m.page = .Settings
	x0, y0, x1, y1 := menu_settings_rect(2, 17)
	tnx := ((x0 + x1) / 2 + 1) / 2
	tny := (1 - (y0 + y1) / 2) / 2
	_ = menu_touch_tap(&m, &cat, &cfg, tnx, tny, tmp_path)
	testing.expect(t, m.settings_cursor == 17)
	act := menu_touch_tap(&m, &cat, &cfg, tnx + 0.05, tny, tmp_path)
	testing.expect(t, act == .Content_Download)
}

@(test)
test_menu_drag_swipe_scroll :: proc(t: ^testing.T) {
	cat: content.Catalog
	for i in 0 ..< 30 {
		append(&cat.tracks, content.Track_Info{
			name = "T", category = "circuit"})
	}
	defer delete(cat.tracks)
	cfg: Client_Config
	m: Menu_State
	m.page = .Tracks
	m.track_cat = -1
	// Swipe up 5 rows (5 * 0.039) in small steps: sel 0 -> 5.
	menu_drag_down(&m, &cfg, 1, 0.25, 0.60)
	for i in 1 ..= 10 {
		menu_drag_motion(&m, &cat, &cfg, 1, 0.25,
			0.60 - f32(i) * 0.0195)
	}
	testing.expect(t, m.sel_track == 5)
	// Release after a drag must not tap/confirm (page stays).
	act := menu_drag_up(&m, &cat, &cfg, 1, 0.25, 0.405)
	testing.expect(t, act == .None && m.page == .Tracks &&
		m.sel_track == 5)
	// Swipe down 2 rows: sel 5 -> 3.
	menu_drag_down(&m, &cfg, 1, 0.25, 0.40)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.25, 0.40 + 2 * MENU_DRAG_ROW_H)
	_ = menu_drag_up(&m, &cat, &cfg, 1, 0.25, 0.478)
	testing.expect(t, m.sel_track == 3)
	// Huge swipes clamp at the last row, never wrap/panic.
	for _ in 0 ..< 3 {
		menu_drag_down(&m, &cfg, 1, 0.25, 0.90)
		menu_drag_motion(&m, &cat, &cfg, 1, 0.25, 0.0)
		_ = menu_drag_up(&m, &cat, &cfg, 1, 0.25, 0.0)
	}
	testing.expect(t, m.sel_track == 29)
	// Second finger cannot hijack an active drag.
	m.sel_track = 0
	menu_drag_down(&m, &cfg, 1, 0.25, 0.60)
	menu_drag_down(&m, &cfg, 2, 0.25, 0.60)
	menu_drag_motion(&m, &cat, &cfg, 2, 0.25, 0.20)
	testing.expect(t, m.sel_track == 0)
	_ = menu_drag_up(&m, &cat, &cfg, 2, 0.25, 0.20)
	testing.expect(t, m.drag_active) // first finger still owns it
	menu_drag_cancel(&m, &cfg, 1)
	testing.expect(t, !m.drag_active && m.page == .Tracks)
}

@(test)
test_menu_drag_tap_still_works :: proc(t: ^testing.T) {
	cat: content.Catalog
	cfg: Client_Config
	m: Menu_State
	m.page = .Home
	// Sub-threshold wiggle + release = tap (SETTINGS opens).
	menu_drag_down(&m, &cfg, 1, 0.25, 0.52)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.25, 0.53)
	act := menu_drag_up(&m, &cat, &cfg, 1, 0.25, 0.52)
	testing.expect(t, act == .None && m.page == .Settings)
	// A real drag on a non-list page suppresses the tap.
	m.page = .Home
	menu_drag_down(&m, &cfg, 1, 0.25, 0.52)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.25, 0.30)
	act = menu_drag_up(&m, &cat, &cfg, 1, 0.25, 0.30)
	testing.expect(t, act == .None && m.page == .Home)
	// Cancel never taps.
	menu_drag_down(&m, &cfg, 1, 0.25, 0.52)
	menu_drag_cancel(&m, &cfg, 1)
	testing.expect(t, m.page == .Home && !m.drag_active)
}

@(test)
test_menu_slider_drag :: proc(t: ^testing.T) {
	cat: content.Catalog
	cfg: Client_Config
	cfg.lighting = lighting_defaults() // reflections 0.68 (B+)
	tmp_path := temp_settings_file(t)
	defer remove_temp_settings_file(tmp_path)
	m: Menu_State
	m.page = .Settings
	m.slider_row = -1
	// Row 18 (REFLECTION) centre, list theme: nx 0.5, ny 0.65.
	// Grab selects the row but changes nothing yet.
	menu_drag_down(&m, &cfg, 1, 0.5, 0.65)
	testing.expect(t, m.slider_row == 18 && m.settings_cursor == 18)
	testing.expect(t, abs(cfg.lighting.reflections - 0.68) < 0.001)
	// Drag right 0.196 of screen = 20% of the 0.98-wide row
	// = +0.20 of the 0..1 range, live during the drag.
	menu_drag_motion(&m, &cat, &cfg, 1, 0.696, 0.65)
	testing.expect(t, abs(cfg.lighting.reflections - 0.88) < 0.01)
	// Release persists and does not also tap (+5% step).
	act := menu_drag_up(&m, &cat, &cfg, 1, 0.696, 0.65, tmp_path)
	testing.expect(t, act == .None)
	testing.expect(t, abs(cfg.lighting.reflections - 0.88) < 0.01)
	data, err := os.read_entire_file(tmp_path, context.temp_allocator)
	testing.expect(t, err == nil &&
		strings.contains(string(data), "reflections=0.88"))
	// Sub-threshold wiggle + release on the selected row is
	// still a tap: right half steps +5% (0.88 -> 0.93).
	menu_drag_down(&m, &cfg, 1, 0.5, 0.65)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.51, 0.65)
	_ = menu_drag_up(&m, &cat, &cfg, 1, 0.51, 0.65, tmp_path)
	testing.expect(t, abs(cfg.lighting.reflections - 0.93) < 0.01)
	// Cancel rolls a half-dragged slider back to the grab value.
	menu_drag_down(&m, &cfg, 1, 0.5, 0.65)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.1, 0.65)
	testing.expect(t, cfg.lighting.reflections < 0.6)
	menu_drag_cancel(&m, &cfg, 1)
	testing.expect(t, abs(cfg.lighting.reflections - 0.93) < 0.01)
	testing.expect(t, !m.drag_active && m.slider_row == -1)
	// Second finger cannot hijack a slider drag.
	menu_drag_down(&m, &cfg, 1, 0.5, 0.65)
	menu_drag_down(&m, &cfg, 2, 0.5, 0.65)
	menu_drag_motion(&m, &cat, &cfg, 2, 0.9, 0.65)
	testing.expect(t, abs(cfg.lighting.reflections - 0.93) < 0.01)
	_ = menu_drag_up(&m, &cat, &cfg, 2, 0.9, 0.65, tmp_path)
	testing.expect(t, m.drag_active)
	menu_drag_cancel(&m, &cfg, 1)
	// Horizontal drag on a non-slider row changes no value
	// (row 10 centre ny ~0.462; release tap just selects it).
	menu_drag_down(&m, &cfg, 1, 0.5, 0.462)
	testing.expect(t, m.slider_row == -1)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.9, 0.462)
	_ = menu_drag_up(&m, &cat, &cfg, 1, 0.9, 0.462, tmp_path)
	testing.expect(t, abs(cfg.lighting.reflections - 0.93) < 0.01)
	testing.expect(t, m.settings_cursor == 10)
	// Metro tile: narrower row, same relative mapping (tile
	// width 0.3125 normalized; +0.156 travel = +50% of range).
	cfg.menu_theme = 2
	cfg.lighting.reflections = 0.2
	menu_drag_down(&m, &cfg, 1, 0.171, 0.7225)
	testing.expect(t, m.slider_row == 18)
	menu_drag_motion(&m, &cat, &cfg, 1, 0.171 + 0.156, 0.7225)
	testing.expect(t, abs(cfg.lighting.reflections - 0.7) < 0.02)
	_ = menu_drag_up(&m, &cat, &cfg, 1, 0.327, 0.7225, tmp_path)
}
