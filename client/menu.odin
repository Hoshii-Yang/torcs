package main

// Alpha main menu (1.0.0): GT-blue home / track / car / settings
// pages over a static dark backdrop (frozen scene behind a panel).
// Keyboard + gamepad. Settings persist to settings.cfg; CLI flags
// override the file (applied in parse_args order).
//
// Allocation discipline (cleanup P2-1): labels are built once at
// menu_init, vertex/index buffers keep capacity across frames, and
// the GPU mesh is rebuilt only when the menu is dirty (page/cursor/
// settings change), not every frame.


import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import "../content"
import "../rhi"

MENU_VERSION :: "ALPHA 1.6.1"
SETTINGS_PATH :: "settings.cfg"

Menu_Page :: enum { Home, Tracks, Cars, Settings }

Menu_Action :: enum {
	None,
	Start,          // load selection and drive
	Quit,
	Settings_Light, // reflections/bloom/time/weather: rebake env
	Settings_Reload, // shadows: session reload
	Settings_Renderer, // backend/msaa/aniso: recreate renderer
	Settings_Window, // resolution/fullscreen
	Settings_LowSpec, // LOW SPEC preset: 720p window + renderer
	Content_Download, // settings row 16: fetch full content set
}

Menu_State :: struct {
	page:           Menu_Page,
	home_cursor:    int, // 0 start 1 tracks 2 cars 3 settings 4 quit
	settings_cursor: int,
	sel_track:      int,
	sel_car:        int,
	track_cat:      int, // index into track_cats, -1 = all
	car_cat:        int,
	track_cats:     []string, // owned clones, sorted unique
	car_cats:       []string,
	track_labels:   []string, // owned, built once
	car_labels:     []string,
	car_info:       string, // owned cached info card line(s)
	car_info_for:   int,
	car_hp:         f64, // cached with car_info (preview bars)
	car_mass:       f64,
	car_len:        f64,
	track_info_for: int, // cached track preview (outline/length)
	track_length:   f64, // m
	track_turns:    int,
	track_width:    f64, // m
	track_outline:  [512][2]f32, // centreline pts, m rel. bbox min
	track_outline_n: int,
	track_bbox:     [2]f32, // m
	dirty:          bool,
	back_hover:     bool, // pointer over BACK button (sub-pages)
	// Menu drag/swipe (touch.odin menu_drag_*): one pointer at a
	// time; tap fires on release only if it never became a drag.
	drag_active:    bool,
	drag_id:        i64,
	drag_start_x:   f32, // normalized
	drag_start_y:   f32, // normalized, y down
	drag_last_y:    f32,
	drag_rows:      f32, // fractional rows accumulated, + = sel fwd
	drag_moved:     bool,
	// Settings slider drag (rows 18-22): row grabbed on pointer
	// down (-1 = none), value at grab for relative drag + cancel
	// rollback, whether the drag actually changed the value.
	slider_row:       int,
	slider_start_val: f32,
	slider_changed:   bool,
	anim:           int, // frame counter: selection pulse
	verts:          [dynamic]Vertex,
	indices:        [dynamic]u32,
	mesh:           Mesh,
	mesh_ok:        bool,
	mesh_w, mesh_h: int,
}

HOME_ITEMS := [?]string{"START DRIVING", "TRACK SELECT", "CAR SELECT", "SETTINGS", "QUIT"}

PAUSE_ITEMS :: [4]string{"RESUME", "RESTART", "SETTINGS", "QUIT TO MENU"}
Pause_Action :: enum { None, Resume, Restart, Settings, Quit_To_Menu }

// NDC rect shared by draw_pause_menu and pause_item_at. Fits inside
// the panel between title rule (~0.20) and footnotes (-0.34/-0.40).
pause_item_rect :: proc(i: int) -> (x0, y0, x1, y1: f32) {
	y1 = 0.18 - f32(i) * 0.12
	return -0.30, y1 - 0.10, 0.30, y1
}

// Normalized coords (0..1, y down, same as touch tx/ty).
pause_item_at :: proc(nx, ny: f32) -> int {
	x, y := menu_ndc(nx, ny)
	for i in 0 ..< len(PAUSE_ITEMS) {
		x0, y0, x1, y1 := pause_item_rect(i)
		if x >= x0 && x <= x1 && y >= y0 && y <= y1 { return i }
	}
	return -1
}

pause_handle_key :: proc(cursor: ^int, key: sdl.Keycode) -> Pause_Action {
	switch key {
	case sdl.K_UP: cursor^ = (cursor^ + 3) %% 4
	case sdl.K_DOWN: cursor^ = (cursor^ + 1) %% 4
	case sdl.K_RETURN:
		switch cursor^ {
		case 0: return .Resume
		case 1: return .Restart
		case 2: return .Settings
		case 3: return .Quit_To_Menu
		}
	case sdl.K_ESCAPE, sdl.K_P: return .Resume
	}
	return .None
}
SETTINGS_ROWS :: 24
SETTINGS_TOP :: 0.560
SETTINGS_STEP :: 0.047

menu_init :: proc(m: ^Menu_State, cat: ^content.Catalog, sel_track, sel_car: int) {
	m.page = .Home
	m.sel_track = sel_track
	m.sel_car = sel_car
	m.track_cat = -1
	m.car_cat = -1
	m.slider_row = -1
	m.car_info_for = -1
	m.track_info_for = -1
	m.dirty = true
	m.track_labels = make([]string, len(cat.tracks))
	for t, i in cat.tracks {
		m.track_labels[i] = strings.concatenate({t.category, " ", t.name})
	}
	m.car_labels = make([]string, len(cat.cars))
	for c, i in cat.cars {
		m.car_labels[i] = strings.concatenate({c.category, " ", c.name})
	}
	m.track_cats = menu_categories(cat, true)
	m.car_cats = menu_categories(cat, false)
}

menu_destroy :: proc(dev: ^rhi.Device, m: ^Menu_State) {
	for s in m.track_labels { delete(s) }
	for s in m.car_labels { delete(s) }
	for s in m.track_cats { delete(s) }
	for s in m.car_cats { delete(s) }
	delete(m.track_labels); delete(m.car_labels)
	delete(m.track_cats); delete(m.car_cats)
	delete(m.car_info)
	delete(m.verts); delete(m.indices)
	if m.mesh_ok {
		dev.destroy_buffer(dev, &m.mesh.vbuf)
		dev.destroy_buffer(dev, &m.mesh.ibuf)
	}
	m^ = {}
}

menu_categories :: proc(cat: ^content.Catalog, tracks: bool) -> []string {
	out: [dynamic]string
	n := tracks ? len(cat.tracks) : len(cat.cars)
	for i in 0 ..< n {
		c := tracks ? cat.tracks[i].category : cat.cars[i].category
		found := false
		for e in out { if e == c { found = true; break } }
		if !found { append(&out, strings.clone(c)) }
	}
	return out[:]
}

// Filtered catalog indices for the current category (-1 = all).
// Temp-allocated; called on input/draw-dirty only, not per frame.
menu_filtered :: proc(m: ^Menu_State, cat: ^content.Catalog, tracks: bool) -> []int {
	cats := tracks ? m.track_cats : m.car_cats
	sel_cat := tracks ? m.track_cat : m.car_cat
	n := tracks ? len(cat.tracks) : len(cat.cars)
	out := make([dynamic]int, context.temp_allocator)
	for i in 0 ..< n {
		c := tracks ? cat.tracks[i].category : cat.cars[i].category
		if sel_cat < 0 || c == cats[sel_cat] { append(&out, i) }
	}
	return out[:]
}

menu_move_list :: proc(m: ^Menu_State, cat: ^content.Catalog, tracks: bool, delta: int) {
	list := menu_filtered(m, cat, tracks)
	if len(list) == 0 { return }
	sel := tracks ? m.sel_track : m.sel_car
	pos := 0
	for v, i in list { if v == sel { pos = i; break } }
	pos = clamp(pos + delta, 0, len(list) - 1)
	if tracks { m.sel_track = list[pos] } else { m.sel_car = list[pos] }
	m.dirty = true
}

menu_cycle_category :: proc(m: ^Menu_State, cat: ^content.Catalog, tracks: bool, delta: int) {
	cats := tracks ? m.track_cats : m.car_cats
	cur := tracks ? m.track_cat : m.car_cat
	// cycle through -1 (ALL) .. len-1
	cur += delta
	if cur >= len(cats) { cur = -1 }
	if cur < -1 { cur = len(cats) - 1 }
	if tracks { m.track_cat = cur } else { m.car_cat = cur }
	// snap selection into the filter
	list := menu_filtered(m, cat, tracks)
	if len(list) > 0 {
		sel := tracks ? m.sel_track : m.sel_car
		found_in := false
		for v in list { if v == sel { found_in = true; break } }
		if !found_in {
			if tracks { m.sel_track = list[0] } else { m.sel_car = list[0] }
		}
	}
	m.dirty = true
}

// ---- settings model ----

RES_OPTIONS := [?][2]int{{960, 540}, {1280, 720}, {1600, 900}, {1920, 1080}, {2560, 1440}}
// Night cut for this release (user 2026-12-20): TIME is DAY/DUSK
// only. DAY = "" (track daytime env, the tuned default look);
// night rendering code stays in lighting/scene overlay, just
// unreachable from UI/CLI/settings/acceptance.
TIME_OPTIONS := [?]string{"", "dusk"}
WEATHER_OPTIONS := [?]string{"clear", "overcast", "fog"}

// Display names: TIME <DAY/DUSK> WEATHER <CLEAR/OVERCAST/FOG>.
// Anything not dusk displays DAY (legacy night/morning/noon/track
// canonicalise to "" at load, cli.odin scene_time_canonical).
menu_time_name :: proc(preset: string) -> string {
	return preset == "dusk" ? "DUSK" : "DAY"
}

menu_weather_name :: proc(weather: string) -> string {
	switch weather {
	case "overcast": return "OVERCAST"
	case "fog": return "FOG"
	}
	return "CLEAR"
}

settings_row_label :: proc(row: int) -> string {
	switch row {
	case 0: return "BACKEND"
	case 1: return "RESOLUTION"
	case 2: return "FULLSCREEN"
	case 3: return "QUALITY"
	case 4: return "SHADOWS"
	case 5: return "MSAA"
	case 6: return "ANISOTROPY"
	case 7: return "RENDER SCALE"
	case 8: return "TIME OF DAY"
	case 9: return "WEATHER"
	case 10: return "REFLECTIONS"
	case 11: return "DYN REFL"
	case 12: return "CONTACT AO"
	case 13: return "SUN GLOW"
	case 14: return "TOUCH UI"
	case 15: return "MENU THEME"
	case 16: return "GAMEPAD"
	case 17: return "CONTENT DOWNLOAD"
	case 18: return "REFLECTION"
	case 19: return "ROAD REFL"
	case 20: return "SHADOW"
	case 21: return "EXPOSURE"
	case 22: return "SATURATION"
	case 23: return "AUTO GEAR"
	}
	return ""
}

settings_row_value :: proc(cfg: ^Client_Config, row: int) -> string {
	l := &cfg.lighting
	switch row {
	case 0: return rhi.backend_name(cfg.backend)
	case 1: return fmt.tprintf("%dx%d", cfg.win_w, cfg.win_h)
	case 2: return cfg.fullscreen ? "ON" : "OFF"
	case 3: return quality_preset_name(cfg)
	case 4:
		switch l.shadow_size {
		case 0: return "OFF"
		case 1024: return "LOW"
		case 1536: return "MEDIUM"
		case: return "HIGH"
		}
	case 5: return l.msaa <= 1 ? "OFF" : fmt.tprintf("%dX", l.msaa)
	case 6: return l.aniso <= 1 ? "OFF" : fmt.tprintf("%.0fX", l.aniso)
	case 7: return fmt.tprintf("%.0f%%", l.render_scale * 100)
	case 8: return menu_time_name(l.preset)
	case 9: return menu_weather_name(l.weather)
	case 10: return l.reflections > 0 ? "ON" : "OFF"
	case 11: return l.dyn_refl ? "ON" : "OFF"
	case 12: return l.blob_shadow ? "ON" : "OFF"
	case 13: return l.bloom > 0 ? "ON" : "OFF"
	case 14: return touch_ui_mode_name(l.touch_ui)
	case 15: return menu_theme_name(cfg.menu_theme)
	case 16: return pad_display == "" ? "NONE" : pad_display
	case 17: return content_dl_value()
	case 18: return slider_value(l.reflections, 0, 1)
	case 19: return slider_value(l.road_reflection, 0, 1)
	case 20: return slider_value(l.blob_alpha, 0, 1.2)
	case 21: return slider_value(l.exposure, 0.5, 1.3)
	case 22: return slider_value(l.saturation, 0.5, 1.3)
	case 23: return cfg.auto_gear ? "ON" : "OFF"
	}
	return ""
}

// GT4 tune sliders (rows 18-22): 10-cell bar + percent of range,
// left/right steps 5% of range, persisted to settings.cfg and
// applied live (per-frame uniform read, no reload). Same values
// are hot-reloadable in graphics.cfg for fine tuning.
slider_value :: proc(v, lo, hi: f32) -> string {
	t := clamp((v - lo) / (hi - lo), 0, 1)
	cells := int(t * 10 + 0.5)
	bar := ""
	for i in 0 ..< 10 { bar = fmt.tprintf("%s%s", bar, i < cells ? "#" : "-") }
	return fmt.tprintf("%s %.0f%%", bar, t * 100)
}

slider_step :: proc(v: ^f32, lo, hi: f32, delta: int) {
	v^ = clamp(v^ + f32(delta) * (hi - lo) * 0.05, lo, hi)
}

// Single row -> field/range map for the slider rows, shared by
// keyboard stepping (settings_adjust) and touch drag (touch.odin)
// so the two input paths cannot drift. ok=false for other rows.
settings_slider :: proc(cfg: ^Client_Config, row: int) -> (v: ^f32, lo, hi: f32, ok: bool) {
	l := &cfg.lighting
	switch row {
	case 18: return &l.reflections, 0, 1, true
	case 19: return &l.road_reflection, 0, 1, true
	case 20: return &l.blob_alpha, 0, 1.2, true
	case 21: return &l.exposure, 0.5, 1.3, true
	case 22: return &l.saturation, 0.5, 1.3, true
	}
	return nil, 0, 0, false
}

cycle_int :: proc(cur: int, options: []int, delta: int) -> int {
	pos := 0
	for v, i in options { if v == cur { pos = i; break } }
	pos = (pos + delta) %% len(options)
	return options[pos]
}

// ---- quality presets ----
// One-row bundle over the individual switches below it (shadows /
// MSAA / anisotropy / render scale / reflections / contact AO / sun
// glow). HIGH matches the shipping defaults (950M-friendly); editing
// any component row makes the preset read CUSTOM. F-line env-light
// tuning (env_ibl etc.) is deliberately not part of the bundle.
Quality_Preset :: struct {
	name:         string,
	shadow_size:  int,
	msaa:         int,
	aniso:        f32,
	render_scale: f32,
	reflections:  f32,
	bloom:        f32,
	contact_ao:   bool,
	dyn_refl:     bool,
	dyn_refl_face: int,
	dyn_refl_rate: f32,
}

QUALITY_PRESETS := [?]Quality_Preset{
	{"LOW SPEC", 1024, 0, 1, 0.5, 0, 0, false, false, 128, 0.5}, // iGPU 720p30: see apply
	// reflections 0.68 = B+ default (星 2026-12-25): presets must not
	// stomp the calibrated paint reflection back to the old 0.45.
	{"MEDIUM", 1024, 2, 4, 0.85, 0.68, 0.30, true, true, 128, 0.5},
	{"HIGH", 1024, 4, 8, 1, 0.68, 0.30, true, true, 256, 1},
	{"ULTRA", 2048, 8, 16, 1, 0.68, 0.30, true, true, 256, 2},
}

quality_preset_index :: proc(cfg: ^Client_Config) -> int {
	l := &cfg.lighting
	for p, i in QUALITY_PRESETS {
		if l.shadow_size == p.shadow_size && l.msaa == p.msaa &&
		   abs(l.aniso - p.aniso) < 0.01 &&
		   abs(l.render_scale - p.render_scale) < 0.01 &&
		   (l.reflections > 0) == (p.reflections > 0) &&
		   (l.bloom > 0) == (p.bloom > 0) &&
		   l.blob_shadow == p.contact_ao &&
		   l.dyn_refl == p.dyn_refl {
			return i
		}
	}
	return -1 // CUSTOM
}

quality_preset_name :: proc(cfg: ^Client_Config) -> string {
	i := quality_preset_index(cfg)
	return i < 0 ? "CUSTOM" : QUALITY_PRESETS[i].name
}

quality_preset_apply :: proc(cfg: ^Client_Config, i: int) {
	p := QUALITY_PRESETS[i]
	l := &cfg.lighting
	l.shadow_size = p.shadow_size
	l.msaa = p.msaa
	l.aniso = p.aniso
	l.render_scale = p.render_scale
	l.reflections = p.reflections
	l.bloom = p.bloom
	l.blob_shadow = p.contact_ao
	l.dyn_refl = p.dyn_refl
	l.dyn_refl_face = p.dyn_refl_face
	l.dyn_refl_rate = p.dyn_refl_rate
	if i == 0 {
		// LOW SPEC one-click (iGPU 720p30): 1280x720 window +
		// render_scale 0.5 + texture aniso off + low shadows +
		// MSAA/reflections/bloom/AO off (bundle above).
		cfg.win_w, cfg.win_h = 1280, 720
		cfg.fullscreen = false
	}
}

settings_adjust :: proc(cfg: ^Client_Config, row, delta: int) -> Menu_Action {
	l := &cfg.lighting
	switch row {
	case 0:
		opts := [?]rhi.Backend{.OpenGL46, .Vulkan}
		pos := 0
		for v, i in opts { if v == cfg.backend { pos = i; break } }
		cfg.backend = opts[(pos + delta) %% len(opts)]
		return .Settings_Renderer
	case 1:
		pos := 0
		for v, i in RES_OPTIONS { if v[0] == cfg.win_w && v[1] == cfg.win_h { pos = i; break } }
		pos = (pos + delta) %% len(RES_OPTIONS)
		cfg.win_w, cfg.win_h = RES_OPTIONS[pos][0], RES_OPTIONS[pos][1]
		return .Settings_Window
	case 2:
		cfg.fullscreen = !cfg.fullscreen
		return .Settings_Window
	case 3:
		// From CUSTOM, +1 lands on HIGH and -1 on LOW SPEC.
		cur := quality_preset_index(cfg)
		if cur < 0 { cur = delta > 0 ? 1 : 0 }
		next := (cur + delta) %% len(QUALITY_PRESETS)
		quality_preset_apply(cfg, next)
		// Renderer recreate also reloads the session (shadow map,
		// env rebake), covering every bundled switch. LOW SPEC
		// also resizes the window to 720p.
		return next == 0 ? .Settings_LowSpec : .Settings_Renderer
	case 4:
		l.shadow_size = cycle_int(l.shadow_size, []int{0, 1024, 1536, 2048}, delta)
		return .Settings_Reload
	case 5:
		l.msaa = cycle_int(l.msaa, []int{0, 2, 4, 8}, delta)
		return .Settings_Renderer
	case 6:
		cur := int(l.aniso)
		l.aniso = f32(cycle_int(cur, []int{1, 4, 8, 16}, delta))
		return .Settings_Renderer
	case 7:
		// Per-frame read in render_frame; no reload needed.
		opts := [?]f32{0.5, 0.65, 0.75, 0.85, 1}
		pos := len(opts) - 1
		for v, i in opts { if abs(v - l.render_scale) < 0.01 { pos = i; break } }
		l.render_scale = opts[(pos + delta) %% len(opts)]
		return .None
	case 8:
		pos := 0
		for v, i in TIME_OPTIONS { if v == l.preset { pos = i; break } }
		l.preset = TIME_OPTIONS[(pos + delta) %% len(TIME_OPTIONS)]
		return .Settings_Light
	case 9:
		pos := 0
		for v, i in WEATHER_OPTIONS { if v == l.weather { pos = i; break } }
		l.weather = WEATHER_OPTIONS[(pos + delta) %% len(WEATHER_OPTIONS)]
		return .Settings_Light
	case 10:
		l.reflections = l.reflections > 0 ? 0 : 0.68
		return .Settings_Light
	case 11:
		l.dyn_refl = !l.dyn_refl
		return .None // dynamic RT rebuilds next frame, no env rebake
	case 12:
		// Contact AO = blob shadow under the car (per-frame read).
		// Baked scene AO stays always-on (vertex colours at load).
		l.blob_shadow = !l.blob_shadow
		return .None
	case 13:
		l.bloom = l.bloom > 0 ? 0 : 0.30
		return .Settings_Light
	case 14:
		// OFF -> AUTO -> ON cycle; takes effect next frame
		// (input + draw read the mode every frame), no reload.
		cur := int(l.touch_ui + 0.5)
		order := [?]int{0, 2, 1}
		pos := 0
		for v, i in order { if v == cur { pos = i; break } }
		l.touch_ui = f32(order[(pos + delta) %% len(order)])
		return .None
	case 15:
		cfg.menu_theme = 1
		return .None
	case 16:
		return .None // GAMEPAD row is read-only (detected type)
	case 18, 19, 20, 21, 22:
		if v, lo, hi, ok := settings_slider(cfg, row); ok {
			slider_step(v, lo, hi, delta)
		}
		return .None
	case 23:
		cfg.auto_gear = !cfg.auto_gear
		return .None
	case 17:
		// Any direction / Enter starts (or resumes) the content
		// download; main spawns the fetcher, progress renders
		// under the settings rows (content_download.odin).
		return .Content_Download
	}
	return .None
}

// Persist settings (key=value, same style as graphics.cfg).
settings_save :: proc(cfg: ^Client_Config, path: string = SETTINGS_PATH) {
	l := &cfg.lighting
	text := fmt.tprintf(
		"# torcs-odin settings (alpha main menu); CLI flags override\n" +
		"backend=%s\nres=%dx%d\nfullscreen=%s\nshadows=%d\nmsaa=%d\naniso=%.0f\n" +
		"time=%s\nweather=%s\nreflections=%.2f\nbloom=%.2f\nrender_scale=%.2f\ncontact_ao=%s\ntouch_ui=%s\nmenu_theme=%s\ntrack=%s\ncar=%s\n" +
		"road_reflection=%.2f\nblob_alpha=%.2f\nexposure=%.2f\nsaturation=%.2f\n" +
		"dyn_refl=%s\ndyn_refl_face=%d\ndyn_refl_rate=%.2f\nauto_gear=%s\n",
		rhi.backend_name(cfg.backend), cfg.win_w, cfg.win_h,
		cfg.fullscreen ? "on" : "off", l.shadow_size, l.msaa, l.aniso,
		l.preset, l.weather == "" ? "clear" : l.weather,
		l.reflections, l.bloom, l.render_scale,
		l.blob_shadow ? "on" : "off",
		l.touch_ui > 1.5 ? "auto" : l.touch_ui > 0.5 ? "on" : "off",
		menu_theme_key(cfg.menu_theme),
		cfg.track_key, cfg.car_key,
		l.road_reflection, l.blob_alpha, l.exposure, l.saturation,
		l.dyn_refl ? "on" : "off", l.dyn_refl_face, l.dyn_refl_rate,
		cfg.auto_gear ? "on" : "off")
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, text)
	fmt.sbprintf(&b, "dynamic_res=%s\n", cfg.dyn_res ? "on" : "off")
	if cfg.dyn_target_ms > 0 {
		fmt.sbprintf(&b, "dyn_target_ms=%.1f\n", cfg.dyn_target_ms)
	}
	switch quality_preset_index(cfg) {
	case 0: strings.write_string(&b, "preset=low\n")
	case 1: strings.write_string(&b, "preset=medium\n")
	case 2: strings.write_string(&b, "preset=high\n")
	case 3: strings.write_string(&b, "preset=ultra\n")
	}
	if data, err := os.read_entire_file(path, context.temp_allocator); err == nil {
		for raw in strings.split_lines(string(data), context.temp_allocator) {
			line := strings.trim_space(raw)
			if line == "" || strings.has_prefix(line, "#") { continue }
			eq := strings.index_byte(line, '=')
			if eq < 0 { continue }
			switch strings.trim_space(line[:eq]) {
			case "backend", "res", "fullscreen", "shadows", "msaa", "aniso",
			     "time", "weather", "reflections", "bloom", "render_scale",
			     "contact_ao", "touch_ui", "menu_theme", "track", "car",
			     "road_reflection", "blob_alpha", "exposure", "saturation",
			     "dyn_refl", "dyn_refl_face", "dyn_refl_rate", "auto_gear",
			     "preset", "dynamic_res", "dyn_target_ms":
				continue
			}
			strings.write_string(&b, line)
			strings.write_byte(&b, '\n')
		}
	}
	tmp_path := fmt.tprintf("%s.tmp", path)
	if err := os.write_entire_file(tmp_path, transmute([]byte)strings.to_string(b)); err != nil {
		fmt.eprintf("[menu] settings save failed: %v\n", err)
		return
	}
	if err := os.rename(tmp_path, path); err != nil {
		// Windows os.rename fails if destination exists: remove old file and retry.
		_ = os.remove(path)
		if err2 := os.rename(tmp_path, path); err2 != nil {
			fmt.eprintf("[menu] settings rename failed: %v\n", err2)
		}
	}
}

// Apply settings.cfg over defaults; called before CLI parsing so
// explicit flags win. Missing file = defaults, silently.
settings_load :: proc(cfg: ^Client_Config, path: string = SETTINGS_PATH) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return }
	settings_apply_text(cfg, string(data))
	fmt.printf("[menu] settings loaded from %s\n", path)
}

// Parse key=value settings text over cfg; empty track/car keep defaults.
settings_apply_text :: proc(cfg: ^Client_Config, text: string) {
	l := &cfg.lighting
	for line in strings.split_lines(text, context.temp_allocator) {
		line := strings.trim_space(line)
		if line == "" || strings.has_prefix(line, "#") { continue }
		eq := strings.index_byte(line, '=')
		if eq < 0 { continue }
		key := strings.trim_space(line[:eq])
		val := strings.trim_space(line[eq + 1:])
		switch key {
		case "backend":
			switch val {
			case "gl": cfg.backend = .OpenGL46
			case "vulkan": cfg.backend = .Vulkan
			case "d3d11": cfg.backend = .D3D11
			}
		case "res":
			if w, h, ok := parse_res(val); ok { cfg.win_w, cfg.win_h = w, h }
		case "fullscreen": cfg.fullscreen = val == "on"
		case "shadows":
			if v, ok := strconv.parse_int(val); ok { l.shadow_size = clamp(v, 0, 2048) } else { fmt.eprintf("settings: invalid %s=%s\n", key, val) }
		case "msaa":
			if v, ok := strconv.parse_int(val); ok { l.msaa = clamp(v, 0, 8) } else { fmt.eprintf("settings: invalid %s=%s\n", key, val) }
		case "aniso":
			if v, ok := strconv.parse_f32(val); ok { l.aniso = clamp(v, 1, 16) } else { fmt.eprintf("settings: invalid %s=%s\n", key, val) }
		case "time":
			// Legacy night/morning/noon/track fall back to DAY.
			if v, ok := scene_time_canonical(val); ok {
				l.preset = strings.clone(v)
			}
		case "weather":
			for v in WEATHER_OPTIONS { if v == val { l.weather = strings.clone(val) } }
		case "reflections":
			if v, ok := strconv.parse_f32(val); ok { l.reflections = clamp(v, 0, 2) } else { fmt.eprintf("settings: invalid %s=%s\n", key, val) }
		case "bloom":
			if v, ok := strconv.parse_f32(val); ok { l.bloom = clamp(v, 0, 2) } else { fmt.eprintf("settings: invalid %s=%s\n", key, val) }
		case "render_scale":
			cfg.render_scale_from_settings = true
			v, _ := strconv.parse_f32(val)
			l.render_scale = clamp(v, 0.5, 1)
		case "contact_ao": l.blob_shadow = val == "on"
		case "touch_ui":
			cfg.touch_from_settings = true
			switch val {
			case "on", "1": l.touch_ui = 1
			case "auto", "2": l.touch_ui = 2
			case "off", "0": l.touch_ui = 0
			}
		case "menu_theme":
			cfg.menu_theme = 1
		case "road_reflection":
			v, _ := strconv.parse_f32(val); l.road_reflection = clamp(v, 0, 1)
		case "blob_alpha":
			v, _ := strconv.parse_f32(val); l.blob_alpha = clamp(v, 0, 1.2)
		case "exposure":
			v, _ := strconv.parse_f32(val); l.exposure = clamp(v, 0.5, 1.3)
		case "saturation":
			v, _ := strconv.parse_f32(val); l.saturation = clamp(v, 0.5, 1.3)
		case "dyn_refl": l.dyn_refl = val == "on"
		case "dyn_refl_face":
			v, _ := strconv.parse_int(val)
			l.dyn_refl_face = clamp(v, 64, 512)
		case "dyn_refl_rate":
			v, _ := strconv.parse_f32(val)
			l.dyn_refl_rate = clamp(v, 0.125, 4)
		case "track":
			if val != "" { cfg.track_key = strings.clone(val) }
		case "car":
			if val != "" { cfg.car_key = strings.clone(val) }
		case "auto_gear": cfg.auto_gear = val == "on"
		}
	}
}
