package main

import "core:testing"
import sdl "vendor:sdl3"
import "../content"

@(test)
test_menu_wheel :: proc(t: ^testing.T) {
	cat: content.Catalog
	for _ in 0 ..< 20 {
		append(&cat.tracks, content.Track_Info{category = "circuit"})
	}
	defer delete(cat.tracks)
	m: Menu_State
	m.page = .Home
	menu_wheel(&m, &cat, -1) // wheel down
	testing.expect(t, m.home_cursor == 1)
	menu_wheel(&m, &cat, 1)
	testing.expect(t, m.home_cursor == 0)
	m.page = .Tracks
	m.track_cat = -1
	menu_wheel(&m, &cat, -1)
	testing.expect(t, m.sel_track == 3) // 3 rows per notch
	menu_wheel(&m, &cat, -100)
	testing.expect(t, m.sel_track == 19) // clamped at end
	menu_wheel(&m, &cat, 1)
	testing.expect(t, m.sel_track == 16)
	m.page = .Settings
	menu_wheel(&m, &cat, -2)
	testing.expect(t, m.settings_cursor == 2)
}

@(test)
test_quality_preset :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	// Default lighting keeps dyn_refl off, so it no longer matches a
	// preset (HIGH has dyn_refl on).
	testing.expect(t, !cfg.lighting.dyn_refl)
	testing.expect(t, quality_preset_index(&cfg) == -1 &&
		quality_preset_name(&cfg) == "CUSTOM")
	testing.expect(t, settings_row_label(3) == "QUALITY")
	// +1 from CUSTOM -> HIGH bundle, action recreates renderer.
	act := settings_adjust(&cfg, 3, 1)
	testing.expect(t, act == .Settings_Renderer)
	testing.expect(t, quality_preset_name(&cfg) == "HIGH")
	testing.expect(t, cfg.lighting.shadow_size == 1024 &&
		cfg.lighting.msaa == 4 && cfg.lighting.aniso == 8)
	testing.expect(t, cfg.lighting.dyn_refl &&
		cfg.lighting.dyn_refl_face == 256 &&
		abs(cfg.lighting.dyn_refl_rate - 1) < 0.001)
	// +1 -> ULTRA.
	act = settings_adjust(&cfg, 3, 1)
	testing.expect(t, act == .Settings_Renderer &&
		quality_preset_name(&cfg) == "ULTRA")
	testing.expect(t, cfg.lighting.shadow_size == 2048 &&
		cfg.lighting.msaa == 8 && cfg.lighting.aniso == 16)
	testing.expect(t, cfg.lighting.dyn_refl &&
		cfg.lighting.dyn_refl_face == 256 &&
		abs(cfg.lighting.dyn_refl_rate - 2) < 0.001)
	// Presets keep the B+ reflection default (0.68), never the old 0.45.
	testing.expect(t, abs(cfg.lighting.reflections - 0.68) < 0.001)
	// Editing a component row drops to CUSTOM.
	_ = settings_adjust(&cfg, 5, -1) // MSAA 8 -> 4
	testing.expect(t, quality_preset_name(&cfg) == "CUSTOM")
	// From CUSTOM, +1 lands back on HIGH.
	_ = settings_adjust(&cfg, 3, 1)
	testing.expect(t, quality_preset_name(&cfg) == "HIGH")
	testing.expect(t, cfg.lighting.dyn_refl &&
		cfg.lighting.dyn_refl_face == 256 &&
		abs(cfg.lighting.dyn_refl_rate - 1) < 0.001)
	// -1 -> MEDIUM, -1 -> LOW SPEC (iGPU 720p30 one-click).
	_ = settings_adjust(&cfg, 3, -1)
	testing.expect(t, quality_preset_name(&cfg) == "MEDIUM")
	testing.expect(t, abs(cfg.lighting.reflections - 0.68) < 0.001)
	testing.expect(t, cfg.lighting.dyn_refl &&
		cfg.lighting.dyn_refl_face == 128 &&
		abs(cfg.lighting.dyn_refl_rate - 0.5) < 0.001)
	act = settings_adjust(&cfg, 3, -1)
	testing.expect(t, act == .Settings_LowSpec)
	testing.expect(t, quality_preset_name(&cfg) == "LOW SPEC")
	testing.expect(t, !cfg.lighting.blob_shadow &&
		cfg.lighting.reflections == 0 && cfg.lighting.msaa == 0 &&
		cfg.lighting.aniso == 1 && cfg.lighting.shadow_size == 1024 &&
		abs(cfg.lighting.render_scale - 0.5) < 0.01 &&
		cfg.win_w == 1280 && cfg.win_h == 720 && !cfg.fullscreen)
	testing.expect(t, !cfg.lighting.dyn_refl &&
		cfg.lighting.dyn_refl_face == 128 &&
		abs(cfg.lighting.dyn_refl_rate - 0.5) < 0.001)
}

@(test)
test_settings_ao_render_rows :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	testing.expect(t, settings_row_label(12) == "CONTACT AO")
	testing.expect(t, settings_row_value(&cfg, 12) == "ON")
	act := settings_adjust(&cfg, 12, 1)
	testing.expect(t, act == .None && !cfg.lighting.blob_shadow)
	// DYN REFL row sits right after REFLECTIONS and toggles live.
	testing.expect(t, settings_row_label(11) == "DYN REFL" &&
		settings_row_value(&cfg, 11) == "OFF")
	act = settings_adjust(&cfg, 11, 1)
	testing.expect(t, act == .None && cfg.lighting.dyn_refl &&
		settings_row_value(&cfg, 11) == "ON")
	_ = settings_adjust(&cfg, 11, 1)
	testing.expect(t, !cfg.lighting.dyn_refl &&
		settings_row_value(&cfg, 11) == "OFF")
	testing.expect(t, settings_row_label(7) == "RENDER SCALE")
	testing.expect(t, settings_row_value(&cfg, 7) == "100%")
	act = settings_adjust(&cfg, 7, -1)
	testing.expect(t, act == .None &&
		abs(cfg.lighting.render_scale - 0.85) < 0.01)
	testing.expect(t, settings_row_label(10) == "REFLECTIONS" &&
		settings_row_label(4) == "SHADOWS")
}

@(test)
test_menu_theme_row :: proc(t: ^testing.T) {
	cfg := parse_args([]string{"client"})
	testing.expect(t, cfg.menu_theme == 1 &&
		menu_theme_name(cfg.menu_theme) == "RGUI")
	testing.expect(t, menu_theme_name(0) == "RGUI" &&
		menu_theme_name(2) == "RGUI")
	testing.expect(t, settings_row_label(15) == "MENU THEME")
	testing.expect(t, settings_adjust(&cfg, 15, 1) == .None &&
		cfg.menu_theme == 1 && settings_row_value(&cfg, 15) == "RGUI")
	testing.expect(t, settings_adjust(&cfg, 15, -1) == .None &&
		cfg.menu_theme == 1 && settings_row_value(&cfg, 15) == "RGUI")
	testing.expect(t, menu_theme_key(cfg.menu_theme) == "rgui" &&
		menu_theme_key(0) == "rgui" && menu_theme_key(2) == "rgui")
	settings_apply_text(&cfg, "menu_theme=xmb\n")
	testing.expect(t, cfg.menu_theme == 1)
	settings_apply_text(&cfg, "menu_theme=metro\n")
	testing.expect(t, cfg.menu_theme == 1)
	testing.expect(t, parse_args([]string{"client", "--menu-theme", "metro"}).menu_theme == 1)
	testing.expect(t, parse_args([]string{"client", "--menu-theme", "bogus"}).menu_theme == 1)
	// RGUI home row rects are inside the screen.
	for i in 0 ..< 5 {
		x0, y0, x1, y1 := menu_home_rect(1, i)
		testing.expect(t, x0 >= -1 && x1 <= 1 && y0 >= -1 && y1 <= 1 &&
			x1 > x0 && y1 > y0)
	}
}

@(test)
test_track_car_info_together :: proc(t: ^testing.T) {
	cat := content.scan()
	defer content.destroy(cat)
	m: Menu_State
	m.track_info_for = -1
	m.car_info_for = -1
	for i in 0 ..< len(cat.tracks) {
		if cat.tracks[i].id == "aalborg" { m.sel_track = i }
	}
	for i in 0 ..< len(cat.cars) {
		if cat.cars[i].id == "sc-cavallo-360" { m.sel_car = i }
	}
	menu_track_info(&m, cat)
	_ = menu_car_info(&m, cat)
	testing.expect(t, m.track_length > 0 && m.car_hp > 0)
	testing.expect(t, m.track_outline_n > 10)
	delete(m.car_info)
}

@(test)
test_time_weather_rows :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	// TIME cycles DAY -> DUSK -> DAY only (night cut 2026-12-20,
	// code retained; legacy values canonicalise to DAY).
	testing.expect(t, settings_row_value(&cfg, 8) == "DAY")
	act := settings_adjust(&cfg, 8, 1)
	testing.expect(t, act == .Settings_Light &&
		cfg.lighting.preset == "dusk" &&
		settings_row_value(&cfg, 8) == "DUSK")
	_ = settings_adjust(&cfg, 8, 1)
	testing.expect(t, cfg.lighting.preset == "" &&
		settings_row_value(&cfg, 8) == "DAY")
	_ = settings_adjust(&cfg, 8, -1)
	testing.expect(t, settings_row_value(&cfg, 8) == "DUSK")
	for legacy in ([?]string{"night", "morning", "noon", "track", "day", ""}) {
		v, ok := scene_time_canonical(legacy)
		testing.expect(t, ok && v == "")
	}
	v, ok := scene_time_canonical("dusk")
	testing.expect(t, ok && v == "dusk")
	_, ok = scene_time_canonical("bogus")
	testing.expect(t, !ok)
	// WEATHER cycles CLEAR -> OVERCAST -> FOG -> CLEAR.
	testing.expect(t, settings_row_value(&cfg, 9) == "CLEAR")
	_ = settings_adjust(&cfg, 9, 1)
	testing.expect(t, settings_row_value(&cfg, 9) == "OVERCAST")
	_ = settings_adjust(&cfg, 9, 1)
	testing.expect(t, cfg.lighting.weather == "fog" &&
		settings_row_value(&cfg, 9) == "FOG")
	_ = settings_adjust(&cfg, 9, 1)
	testing.expect(t, settings_row_value(&cfg, 9) == "CLEAR")
	_ = settings_adjust(&cfg, 9, -1)
	testing.expect(t, settings_row_value(&cfg, 9) == "FOG")
}

@(test)
test_gamepad_settings_row :: proc(t: ^testing.T) {
	cfg: Client_Config
	testing.expect(t, SETTINGS_ROWS == 24 &&
		settings_row_label(16) == "GAMEPAD")
	testing.expect(t, settings_row_value(&cfg, 16) == "NONE")
	// Read-only: adjusting changes nothing, no reload action.
	testing.expect(t, settings_adjust(&cfg, 16, 1) == .None)
	// Last row still fits above the footer accent line (-0.88).
	y := SETTINGS_TOP - f32(SETTINGS_ROWS - 1) * SETTINGS_STEP
	testing.expect(t, y - 0.064 > -0.88)
}

@(test)
test_settings_rows_clear_download_status :: proc(t: ^testing.T) {
	detail_y, bar_y0, bar_y1, saved_y := menu_settings_download_layout(1)
	_, row_y0, _, _ := menu_settings_rect(1, SETTINGS_ROWS - 1)
	// Detail text (height 0.036) clears the last row's touch rect,
	// its selected background, and the progress bar below it.
	testing.expect(t, detail_y < row_y0 - 0.01)
	testing.expect(t, detail_y - 0.036 > bar_y1)
	testing.expect(t, bar_y0 < bar_y1)
	sel_bottom := (SETTINGS_TOP - f32(SETTINGS_ROWS - 1) * SETTINGS_STEP) - 0.052
	testing.expect(t, detail_y < sel_bottom)
	// Footer hint sits between bar and footer accent (-0.88).
	testing.expect(t, bar_y0 > saved_y)
	testing.expect(t, saved_y - 0.040 > -0.88)
}

@(test)
test_auto_gear_settings_row :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.auto_gear = true
	testing.expect(t, settings_row_label(23) == "AUTO GEAR")
	testing.expect(t, settings_row_value(&cfg, 23) == "ON")
	testing.expect(t, settings_adjust(&cfg, 23, 1) == .None)
	testing.expect(t, !cfg.auto_gear && settings_row_value(&cfg, 23) == "OFF")
	testing.expect(t, settings_adjust(&cfg, 23, -1) == .None)
	testing.expect(t, cfg.auto_gear)
}

@(test)
test_content_download_row :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	testing.expect(t, SETTINGS_ROWS == 24)
	testing.expect(t, settings_row_label(17) == "CONTENT DOWNLOAD")
	// Any direction triggers the download action.
	testing.expect(t, settings_adjust(&cfg, 17, 1) == .Content_Download)
	testing.expect(t, settings_adjust(&cfg, 17, -1) == .Content_Download)
	// Idle, small catalog -> offer the full set.
	content_dl = {}
	content_dl_set_catalog(1, 1)
	testing.expect(t, settings_row_value(&cfg, 17) == "GET 75T+93C")
	content_dl_set_catalog(75, 93)
	testing.expect(t, settings_row_value(&cfg, 17) == "READY 75T 93C")
	// Demo mid-download: percent chip + detail with speed/ETA/items.
	content_dl_demo(42)
	testing.expect(t, settings_row_value(&cfg, 17) == "42%")
	detail := content_dl_detail()
	testing.expect(t, len(detail) > 20)
	testing.expect(t, content_fmt_eta(161) == "02:41")
	testing.expect(t, content_fmt_eta(-1) == "--:--")
	testing.expect(t, content_fmt_eta(3661) == "1:01:01")
	delete(content_dl.current)
	content_dl = {}
}

@(test)
test_content_progress_json :: proc(t: ^testing.T) {
	text := `{"state": "running", "percent": 42.5, "done_bytes": 1444656477, "total_bytes": 3439643994, "done_items": 69, "total_items": 166, "current": "tracks:nordschleife", "speed_bps": 18500000, "eta_s": 108, "failed": 0, "message": ""}`
	v, ok := content_json_num(text, "percent")
	testing.expect(t, ok && abs(v - 42.5) < 0.001)
	v, ok = content_json_num(text, "total_bytes")
	testing.expect(t, ok && i64(v) == 3439643994)
	testing.expect(t, content_json_str(text, "current") ==
		"tracks:nordschleife")
	testing.expect(t, content_json_str(text, "state") == "running")
	_, ok = content_json_num(text, "nope")
	testing.expect(t, !ok)
}

@(test)
test_gt4_tune_sliders :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	testing.expect(t, settings_row_label(18) == "REFLECTION")
	testing.expect(t, settings_row_label(22) == "SATURATION")
	before := cfg.lighting.road_reflection
	testing.expect(t, settings_adjust(&cfg, 19, 1) == .None)
	testing.expect(t, cfg.lighting.road_reflection > before)
	// Clamps at range ends, never wraps.
	for _ in 0 ..< 40 { _ = settings_adjust(&cfg, 19, 1) }
	testing.expect(t, cfg.lighting.road_reflection == 1)
	for _ in 0 ..< 40 { _ = settings_adjust(&cfg, 21, -1) }
	testing.expect(t, cfg.lighting.exposure == 0.5)
	testing.expect(t, len(settings_row_value(&cfg, 18)) > 10)
}

@(test)
test_loading_build :: proc(t: ^testing.T) {
	m: Menu_State
	defer delete(m.verts)
	defer delete(m.indices)
	loading_build(&m, "LOADING TRACK...", 0.5)
	testing.expect(t, len(m.verts) > 0)
	testing.expect(t, len(m.indices) > 0)
	testing.expect(t, len(m.indices) % 3 == 0)
	loading_build(&m, "", -1)
	testing.expect(t, len(m.verts) > 0)
	loading_build(&m, "X", 2)
	testing.expect(t, len(m.verts) > 0)
}

@(test)
test_pause_logic :: proc(t: ^testing.T) {
	cursor := 0
	testing.expect(t, pause_handle_key(&cursor, sdl.K_UP) == .None && cursor == 3)
	testing.expect(t, pause_handle_key(&cursor, sdl.K_DOWN) == .None && cursor == 0)
	testing.expect(t, pause_handle_key(&cursor, sdl.K_DOWN) == .None && cursor == 1)
	testing.expect(t, pause_handle_key(&cursor, sdl.K_UP) == .None && cursor == 0)

	want := [4]Pause_Action{.Resume, .Restart, .Settings, .Quit_To_Menu}
	for w, i in want {
		c := i
		testing.expect(t, pause_handle_key(&c, sdl.K_RETURN) == w && c == i)
	}
	c1, c2 := 2, 2
	testing.expect(t, pause_handle_key(&c1, sdl.K_ESCAPE) == .Resume && c1 == 2)
	testing.expect(t, pause_handle_key(&c2, sdl.K_P) == .Resume && c2 == 2)
	c3 := 1
	testing.expect(t, pause_handle_key(&c3, sdl.K_X) == .None && c3 == 1)

	for i in 0 ..< len(PAUSE_ITEMS) {
		x0, y0, x1, y1 := pause_item_rect(i)
		cx, cy := (x0 + x1) / 2, (y0 + y1) / 2
		testing.expect(t, pause_item_at((cx + 1) / 2, (1 - cy) / 2) == i)
	}
	testing.expect(t, pause_item_at(0.05, 0.5) == -1)
	testing.expect(t, pause_item_at(0.5, 0.95) == -1)
	testing.expect(t, pause_item_at(0.5, 0.05) == -1)
	testing.expect(t, pause_item_at(0.95, 0.5) == -1)
}
