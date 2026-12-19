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
import "../vehicle"

MENU_VERSION :: "ALPHA 1.0.4"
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
	dirty:          bool,
	verts:          [dynamic]Vertex,
	indices:        [dynamic]u32,
	mesh:           Mesh,
	mesh_ok:        bool,
	mesh_w, mesh_h: int,
}

HOME_ITEMS := [?]string{"START DRIVING", "TRACK SELECT", "CAR SELECT", "SETTINGS", "QUIT"}
SETTINGS_ROWS :: 14
SETTINGS_TOP :: 0.52
SETTINGS_STEP :: 0.082

menu_init :: proc(m: ^Menu_State, cat: ^content.Catalog, sel_track, sel_car: int) {
	m.page = .Home
	m.sel_track = sel_track
	m.sel_car = sel_car
	m.track_cat = -1
	m.car_cat = -1
	m.car_info_for = -1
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
TIME_OPTIONS := [?]string{"", "morning", "noon", "dusk"}
WEATHER_OPTIONS := [?]string{"clear", "overcast"}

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
	case 11: return "CONTACT AO"
	case 12: return "SUN GLOW"
	case 13: return "TOUCH UI"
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
	case 8: return l.preset == "" ? "TRACK" : strings.to_upper(l.preset, context.temp_allocator)
	case 9: return l.weather == "overcast" ? "OVERCAST" : "CLEAR"
	case 10: return l.reflections > 0 ? "ON" : "OFF"
	case 11: return l.blob_shadow ? "ON" : "OFF"
	case 12: return l.bloom > 0 ? "ON" : "OFF"
	case 13: return touch_ui_mode_name(l.touch_ui)
	}
	return ""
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
}

QUALITY_PRESETS := [?]Quality_Preset{
	{"LOW", 0, 0, 1, 0.75, 0, 0, false},
	{"MEDIUM", 1024, 2, 4, 0.85, 0.7, 0.55, true},
	{"HIGH", 1024, 4, 8, 1, 0.7, 0.55, true},
	{"ULTRA", 2048, 8, 16, 1, 0.7, 0.55, true},
}

quality_preset_index :: proc(cfg: ^Client_Config) -> int {
	l := &cfg.lighting
	for p, i in QUALITY_PRESETS {
		if l.shadow_size == p.shadow_size && l.msaa == p.msaa &&
		   abs(l.aniso - p.aniso) < 0.01 &&
		   abs(l.render_scale - p.render_scale) < 0.01 &&
		   (l.reflections > 0) == (p.reflections > 0) &&
		   (l.bloom > 0) == (p.bloom > 0) &&
		   l.blob_shadow == p.contact_ao {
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
}

settings_adjust :: proc(cfg: ^Client_Config, row, delta: int) -> Menu_Action {
	l := &cfg.lighting
	switch row {
	case 0:
		opts := [?]rhi.Backend{.OpenGL46, .Vulkan, .D3D11}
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
		// From CUSTOM, +1 lands on HIGH and -1 on LOW.
		cur := quality_preset_index(cfg)
		if cur < 0 { cur = delta > 0 ? 1 : 0 }
		quality_preset_apply(cfg, (cur + delta) %% len(QUALITY_PRESETS))
		// Renderer recreate also reloads the session (shadow map,
		// env rebake), covering every bundled switch.
		return .Settings_Renderer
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
		l.weather = l.weather == "overcast" ? "clear" : "overcast"
		return .Settings_Light
	case 10:
		l.reflections = l.reflections > 0 ? 0 : 0.7
		return .Settings_Light
	case 11:
		// Contact AO = blob shadow under the car (per-frame read).
		// Baked scene AO stays always-on (vertex colours at load).
		l.blob_shadow = !l.blob_shadow
		return .None
	case 12:
		l.bloom = l.bloom > 0 ? 0 : 0.55
		return .Settings_Light
	case 13:
		// OFF -> AUTO -> ON cycle; takes effect next frame
		// (input + draw read the mode every frame), no reload.
		cur := int(l.touch_ui + 0.5)
		order := [?]int{0, 2, 1}
		pos := 0
		for v, i in order { if v == cur { pos = i; break } }
		l.touch_ui = f32(order[(pos + delta) %% len(order)])
		return .None
	}
	return .None
}

// Persist settings (key=value, same style as graphics.cfg).
settings_save :: proc(cfg: ^Client_Config) {
	l := &cfg.lighting
	text := fmt.tprintf(
		"# torcs-odin settings (alpha main menu); CLI flags override\n" +
		"backend=%s\nres=%dx%d\nfullscreen=%s\nshadows=%d\nmsaa=%d\naniso=%.0f\n" +
		"time=%s\nweather=%s\nreflections=%.2f\nbloom=%.2f\nrender_scale=%.2f\ncontact_ao=%s\ntouch_ui=%s\ntrack=%s\ncar=%s\n",
		rhi.backend_name(cfg.backend), cfg.win_w, cfg.win_h,
		cfg.fullscreen ? "on" : "off", l.shadow_size, l.msaa, l.aniso,
		l.preset, l.weather == "" ? "clear" : l.weather,
		l.reflections, l.bloom, l.render_scale,
		l.blob_shadow ? "on" : "off",
		l.touch_ui > 1.5 ? "auto" : l.touch_ui > 0.5 ? "on" : "off",
		cfg.track_key, cfg.car_key)
	if err := os.write_entire_file(SETTINGS_PATH, transmute([]byte)text); err != nil {
		fmt.eprintf("[menu] settings save failed: %v\n", err)
	}
}

// Apply settings.cfg over defaults; called before CLI parsing so
// explicit flags win. Missing file = defaults, silently.
settings_load :: proc(cfg: ^Client_Config) {
	data, err := os.read_entire_file(SETTINGS_PATH, context.temp_allocator)
	if err != nil { return }
	l := &cfg.lighting
	for line in strings.split_lines(string(data), context.temp_allocator) {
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
		case "shadows": l.shadow_size, _ = strconv.parse_int(val)
		case "msaa": l.msaa, _ = strconv.parse_int(val)
		case "aniso":
			v, _ := strconv.parse_f32(val); l.aniso = v
		case "time": l.preset = strings.clone(val)
		case "weather": l.weather = strings.clone(val)
		case "reflections": l.reflections, _ = strconv.parse_f32(val)
		case "bloom": l.bloom, _ = strconv.parse_f32(val)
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
		case "track": cfg.track_key = strings.clone(val)
		case "car": cfg.car_key = strings.clone(val)
		}
	}
	fmt.printf("[menu] settings loaded from %s\n", SETTINGS_PATH)
}

// ---- input ----

// One menu key (keyboard keycode or gamepad mapped to keycode).
menu_handle_key :: proc(m: ^Menu_State, cat: ^content.Catalog,
	cfg: ^Client_Config, key: sdl.Keycode) -> Menu_Action {
	m.dirty = true
	switch m.page {
	case .Home:
		switch key {
		case sdl.K_DOWN: m.home_cursor = (m.home_cursor + 1) %% len(HOME_ITEMS)
		case sdl.K_UP: m.home_cursor = (m.home_cursor - 1) %% len(HOME_ITEMS)
		case sdl.K_RETURN, sdl.K_KP_ENTER, sdl.K_RIGHT:
			switch m.home_cursor {
			case 0: return .Start
			case 1: m.page = .Tracks
			case 2: m.page = .Cars
			case 3: m.page = .Settings
			case 4: return .Quit
			}
		case sdl.K_ESCAPE: return .Quit
		}
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		switch key {
		case sdl.K_DOWN: menu_move_list(m, cat, tracks, 1)
		case sdl.K_UP: menu_move_list(m, cat, tracks, -1)
		case sdl.K_PAGEDOWN: menu_move_list(m, cat, tracks, MENU_ROWS)
		case sdl.K_PAGEUP: menu_move_list(m, cat, tracks, -MENU_ROWS)
		case sdl.K_HOME: menu_move_list(m, cat, tracks, -100000)
		case sdl.K_END: menu_move_list(m, cat, tracks, 100000)
		case sdl.K_LEFT: menu_cycle_category(m, cat, tracks, -1)
		case sdl.K_RIGHT: menu_cycle_category(m, cat, tracks, 1)
		case sdl.K_TAB:
			m.page = tracks ? .Cars : .Tracks
		case sdl.K_RETURN, sdl.K_KP_ENTER:
			m.page = .Home
		case sdl.K_ESCAPE, sdl.K_BACKSPACE:
			m.page = .Home
		}
	case .Settings:
		switch key {
		case sdl.K_DOWN: m.settings_cursor = (m.settings_cursor + 1) %% SETTINGS_ROWS
		case sdl.K_UP: m.settings_cursor = (m.settings_cursor - 1) %% SETTINGS_ROWS
		case sdl.K_LEFT:
			act := settings_adjust(cfg, m.settings_cursor, -1)
			settings_save(cfg)
			return act
		case sdl.K_RIGHT, sdl.K_RETURN, sdl.K_KP_ENTER:
			act := settings_adjust(cfg, m.settings_cursor, 1)
			settings_save(cfg)
			return act
		case sdl.K_ESCAPE, sdl.K_BACKSPACE:
			m.page = .Home
		}
	}
	return .None
}

// Mouse wheel (desktop): notches scroll the list 3 rows, or move
// the home/settings cursor. Hover/click already ride the touch
// path (menu_touch_hover/tap in touch.odin, mouse = finger id).
// delta > 0 = wheel up. Returns no action: wheel never activates.
menu_wheel :: proc(m: ^Menu_State, cat: ^content.Catalog, delta: f32) {
	if delta == 0 { return }
	steps := int(delta > 0 ? delta + 0.5 : delta - 0.5)
	if steps == 0 { steps = delta > 0 ? 1 : -1 }
	m.dirty = true
	switch m.page {
	case .Home:
		m.home_cursor = clamp(m.home_cursor - steps, 0, len(HOME_ITEMS) - 1)
	case .Settings:
		m.settings_cursor = clamp(m.settings_cursor - steps, 0, SETTINGS_ROWS - 1)
	case .Tracks, .Cars:
		menu_move_list(m, cat, m.page == .Tracks, -steps * 3)
	}
}

// ---- drawing ----

GT_BLUE := [3]f32{0.10, 0.35, 0.85}
MENU_WHITE := [3]f32{1, 1, 1}
MENU_GREY := [3]f32{0.70, 0.76, 0.84}
MENU_DIM := [3]f32{0.45, 0.52, 0.62}

menu_quad :: proc(m: ^Menu_State, x0, y0, x1, y1: f32, color: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x0, y0, 0}, color, {0, 0}, {}},
		Vertex{{x1, y0, 0}, color, {0, 0}, {}},
		Vertex{{x1, y1, 0}, color, {0, 0}, {}},
		Vertex{{x0, y1, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

menu_car_info :: proc(m: ^Menu_State, cat: ^content.Catalog) -> string {
	if m.car_info_for == m.sel_car && m.car_info != "" { return m.car_info }
	delete(m.car_info)
	m.car_info_for = m.sel_car
	ci := &cat.cars[m.sel_car]
	v, err := vehicle.load_file(ci.xml_path)
	if err != .None || v == nil {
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
	m.car_info = fmt.aprintf("%.0f HP  %.0f NM  %.0f KG  %s  %d GEARS",
		max_pw / 745.7, max_tq, v.mass, drive, v.gear_max)
	return m.car_info
}

menu_build :: proc(m: ^Menu_State, cat: ^content.Catalog, cfg: ^Client_Config) {
	clear(&m.verts)
	clear(&m.indices)
	// static backdrop: deep blue-grey panel + GT-blue header stripe
	menu_quad(m, -1, -1, 1, 1, {0.04, 0.06, 0.11})
	menu_quad(m, -1, 0.78, 1, 1, {0.05, 0.10, 0.22})
	menu_quad(m, -1, 0.755, 1, 0.78, GT_BLUE)
	menu_quad(m, -1, -1, 1, -0.88, {0.03, 0.05, 0.09})
	hud_text(&m.verts, &m.indices, "TORCS-ODIN", -0.96, 0.95, 0.10, MENU_WHITE)
	hud_text(&m.verts, &m.indices, MENU_VERSION, 0.46, 0.95, 0.05, GT_BLUE)
	sel_t := cat.tracks[m.sel_track]
	sel_c := cat.cars[m.sel_car]

	switch m.page {
	case .Home:
		for item, i in HOME_ITEMS {
			y := 0.52 - f32(i) * 0.17
			if i == m.home_cursor {
				menu_quad(m, -0.72, y - 0.115, 0.72, y + 0.035, GT_BLUE)
				hud_text(&m.verts, &m.indices, ">", -0.66, y, 0.085, MENU_WHITE)
			}
			hud_text(&m.verts, &m.indices, item, -0.52, y, 0.085,
				i == m.home_cursor ? MENU_WHITE : MENU_GREY)
		}
		line := fmt.tprintf("%s + %s", sel_t.name, sel_c.name)
		if len(line) > 44 { line = line[:44] }
		hud_text(&m.verts, &m.indices, line, -0.96, -0.70, 0.05, MENU_GREY)
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		cats := tracks ? m.track_cats : m.car_cats
		sel_cat := tracks ? m.track_cat : m.car_cat
		labels := tracks ? m.track_labels : m.car_labels
		sel := tracks ? m.sel_track : m.sel_car
		list := menu_filtered(m, cat, tracks)
		title := tracks ? "TRACK SELECT" : "CAR SELECT"
		hud_text(&m.verts, &m.indices, title, -0.96, 0.68, 0.075, MENU_WHITE)
		cat_name := sel_cat < 0 ? "ALL" : cats[sel_cat]
		hud_text(&m.verts, &m.indices,
			fmt.tprintf("< %s >", strings.to_upper(cat_name, context.temp_allocator)),
			0.28, 0.68, 0.06, GT_BLUE)
		pos := 0
		for v, i in list { if v == sel { pos = i; break } }
		start := clamp(pos - MENU_ROWS / 2, 0, max(len(list) - MENU_ROWS, 0))
		for row in 0 ..< MENU_ROWS {
			if start + row >= len(list) { break }
			idx := list[start + row]
			y := 0.52 - f32(row) * 0.078
			if idx == sel {
				menu_quad(m, -0.98, y - 0.062, 0.10, y + 0.018, GT_BLUE)
			}
			text := labels[idx]
			if len(text) > 26 { text = text[:26] }
			hud_text(&m.verts, &m.indices, text, -0.94, y, 0.052,
				idx == sel ? MENU_WHITE : MENU_GREY)
		}
		hud_text(&m.verts, &m.indices,
			fmt.tprintf("%d/%d", pos + 1, len(list)), -0.94, -0.66, 0.05, MENU_DIM)
		// info card (right)
		menu_quad(m, 0.16, -0.62, 0.97, 0.52, {0.06, 0.09, 0.16})
		menu_quad(m, 0.16, 0.47, 0.97, 0.52, GT_BLUE)
		if tracks {
			name := sel_t.name
			if len(name) > 20 { name = name[:20] }
			hud_text(&m.verts, &m.indices, name, 0.22, 0.38, 0.065, MENU_WHITE)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s", strings.to_upper(sel_t.category, context.temp_allocator)),
				0.22, 0.22, 0.05, MENU_GREY)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("ID %s", sel_t.id), 0.22, 0.10, 0.045, MENU_DIM)
			hud_text(&m.verts, &m.indices,
				sel_t.scene_path != "" ? "SCENE YES" : "SCENE NO",
				0.22, -0.02, 0.05, MENU_GREY)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("CAR %s", sel_c.name), 0.22, -0.20, 0.045, MENU_DIM)
		} else {
			name := sel_c.name
			if len(name) > 20 { name = name[:20] }
			hud_text(&m.verts, &m.indices, name, 0.22, 0.38, 0.065, MENU_WHITE)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s", sel_c.category), 0.22, 0.22, 0.05, MENU_GREY)
			info := menu_car_info(m, cat)
			hud_text(&m.verts, &m.indices, info, 0.22, 0.08, 0.045, MENU_WHITE)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("ID %s", sel_c.id), 0.22, -0.06, 0.04, MENU_DIM)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("TRACK %s", sel_t.name), 0.22, -0.20, 0.045, MENU_DIM)
		}
	case .Settings:
		hud_text(&m.verts, &m.indices, "SETTINGS", -0.96, 0.68, 0.075, MENU_WHITE)
		for row in 0 ..< SETTINGS_ROWS {
			y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
			if row == m.settings_cursor {
				menu_quad(m, -0.98, y - 0.064, 0.98, y + 0.018, GT_BLUE)
			}
			hud_text(&m.verts, &m.indices, settings_row_label(row), -0.94, y, 0.052,
				row == m.settings_cursor ? MENU_WHITE : MENU_GREY)
			val := settings_row_value(cfg, row)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("< %s >", val), 0.30, y, 0.052, MENU_WHITE)
		}
		hud_text(&m.verts, &m.indices, "SAVED TO SETTINGS.CFG", -0.94, -0.66, 0.045, MENU_DIM)
	}
	hud_text(&m.verts, &m.indices,
		"UP/DN/WHEEL SELECT  LEFT/RIGHT CHANGE  ENTER OK  ESC BACK",
		-0.96, -0.93, 0.04, MENU_DIM)
}

draw_main_menu :: proc(dev: ^rhi.Device, pipe: ^rhi.Pipeline, prog: rhi.Program,
	m: ^Menu_State, cat: ^content.Catalog, cfg: ^Client_Config, win_w, win_h: int) {
	hud_set_viewport(win_w, win_h)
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
