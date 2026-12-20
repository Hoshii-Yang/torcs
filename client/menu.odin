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
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import sdl "vendor:sdl3"
import "../content"
import "../track"
import "../rhi"
import "../vehicle"

MENU_VERSION :: "ALPHA 2.0.0"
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
	anim:           int, // frame counter: selection pulse
	verts:          [dynamic]Vertex,
	indices:        [dynamic]u32,
	mesh:           Mesh,
	mesh_ok:        bool,
	mesh_w, mesh_h: int,
}

HOME_ITEMS := [?]string{"START DRIVING", "TRACK SELECT", "CAR SELECT", "SETTINGS", "QUIT"}
SETTINGS_ROWS :: 17
SETTINGS_TOP :: 0.535
SETTINGS_STEP :: 0.060

menu_init :: proc(m: ^Menu_State, cat: ^content.Catalog, sel_track, sel_car: int) {
	m.page = .Home
	m.sel_track = sel_track
	m.sel_car = sel_car
	m.track_cat = -1
	m.car_cat = -1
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
	case 11: return "CONTACT AO"
	case 12: return "SUN GLOW"
	case 13: return "TOUCH UI"
	case 14: return "MENU THEME"
	case 15: return "GAMEPAD"
	case 16: return "CONTENT DOWNLOAD"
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
	case 11: return l.blob_shadow ? "ON" : "OFF"
	case 12: return l.bloom > 0 ? "ON" : "OFF"
	case 13: return touch_ui_mode_name(l.touch_ui)
	case 14: return menu_theme_name(cfg.menu_theme)
	case 15: return pad_display == "" ? "NONE" : pad_display
	case 16: return content_dl_value()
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
	{"LOW SPEC", 1024, 0, 1, 0.5, 0, 0, false}, // iGPU 720p30: see apply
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
	case 14:
		cfg.menu_theme = (cfg.menu_theme + delta) %% 3
		return .None // next menu rebuild picks the theme up
	case 15:
		return .None // GAMEPAD row is read-only (detected type)
	case 16:
		// Any direction / Enter starts (or resumes) the content
		// download; main spawns the fetcher, progress renders
		// under the settings rows (content_download.odin).
		return .Content_Download
	}
	return .None
}

// Persist settings (key=value, same style as graphics.cfg).
settings_save :: proc(cfg: ^Client_Config) {
	l := &cfg.lighting
	text := fmt.tprintf(
		"# torcs-odin settings (alpha main menu); CLI flags override\n" +
		"backend=%s\nres=%dx%d\nfullscreen=%s\nshadows=%d\nmsaa=%d\naniso=%.0f\n" +
		"time=%s\nweather=%s\nreflections=%.2f\nbloom=%.2f\nrender_scale=%.2f\ncontact_ao=%s\ntouch_ui=%s\nmenu_theme=%s\ntrack=%s\ncar=%s\n",
		rhi.backend_name(cfg.backend), cfg.win_w, cfg.win_h,
		cfg.fullscreen ? "on" : "off", l.shadow_size, l.msaa, l.aniso,
		l.preset, l.weather == "" ? "clear" : l.weather,
		l.reflections, l.bloom, l.render_scale,
		l.blob_shadow ? "on" : "off",
		l.touch_ui > 1.5 ? "auto" : l.touch_ui > 0.5 ? "on" : "off",
		menu_theme_key(cfg.menu_theme),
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
		case "time":
			// Legacy night/morning/noon/track fall back to DAY.
			if v, ok := scene_time_canonical(val); ok {
				l.preset = strings.clone(v)
			}
		case "weather":
			for v in WEATHER_OPTIONS { if v == val { l.weather = strings.clone(val) } }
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
		case "menu_theme":
			switch val {
			case "rgui": cfg.menu_theme = 1
			case "metro": cfg.menu_theme = 2
			case: cfg.menu_theme = 0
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
		case sdl.K_DOWN, sdl.K_RIGHT: m.home_cursor = (m.home_cursor + 1) %% len(HOME_ITEMS)
		case sdl.K_UP, sdl.K_LEFT: m.home_cursor = (m.home_cursor - 1) %% len(HOME_ITEMS)
		case sdl.K_RETURN, sdl.K_KP_ENTER:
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
		case sdl.K_T:
			// Track page time-of-day chip (J-line presets ride
			// TIME_OPTIONS/settings row 8; UI only here).
			if tracks {
				act := settings_adjust(cfg, 8, 1)
				settings_save(cfg)
				return act
			}
		case sdl.K_W:
			if tracks {
				act := settings_adjust(cfg, 9, 1)
				settings_save(cfg)
				return act
			}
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

// Menu themes (menu_themes skill): 0 XMB default, 1 RGUI, 2 Metro.
// Palette globals are set per build from cfg.menu_theme; GT_BLUE is
// the accent every preview/panel already references.
MENU_ACCENT_LIGHT := [3]f32{0.25, 0.58, 1.0}
MENU_PANEL_BOT := [3]f32{0.035, 0.055, 0.10}
MENU_PANEL_TOP := [3]f32{0.07, 0.11, 0.20}
MENU_BORDER := [3]f32{0.16, 0.30, 0.55}
MENU_STRIPE := [3]f32{0.045, 0.07, 0.13}
MENU_THEME_CUR := 0
MENU_PREVIEW_BG := [3]f32{0.03, 0.06, 0.12}

menu_theme_name :: proc(theme: int) -> string {
	switch theme {
	case 1: return "RGUI"
	case 2: return "METRO"
	case: return "XMB"
	}
}

menu_theme_key :: proc(theme: int) -> string {
	switch theme {
	case 1: return "rgui"
	case 2: return "metro"
	case: return "xmb"
	}
}

menu_apply_theme :: proc(theme: int) {
	MENU_THEME_CUR = theme
	switch theme {
	case 1: // RGUI: green on black
		GT_BLUE = {0.10, 0.85, 0.25}
		MENU_ACCENT_LIGHT = {0.45, 1.0, 0.55}
		MENU_GREY = {0.85, 0.90, 0.85}
		MENU_DIM = {0.35, 0.75, 0.40}
		MENU_PANEL_BOT = {0.0, 0.0, 0.0}
		MENU_PANEL_TOP = {0.02, 0.05, 0.02}
		MENU_BORDER = {0.10, 0.85, 0.25}
		MENU_STRIPE = {0.03, 0.08, 0.03}
		MENU_PREVIEW_BG = {0.01, 0.04, 0.01}
	case 2: // Metro: flat WP blue tiles on near-black
		GT_BLUE = {0.0, 0.47, 0.84}
		MENU_ACCENT_LIGHT = {0.20, 0.65, 1.0}
		MENU_GREY = {0.92, 0.92, 0.94}
		MENU_DIM = {0.60, 0.62, 0.66}
		MENU_PANEL_BOT = {0.05, 0.05, 0.07}
		MENU_PANEL_TOP = {0.05, 0.05, 0.07}
		MENU_BORDER = {0.05, 0.05, 0.07}
		MENU_STRIPE = {0.09, 0.09, 0.11}
		MENU_PREVIEW_BG = {0.08, 0.08, 0.10}
	case: // XMB: GT blue gradient (default)
		GT_BLUE = {0.10, 0.35, 0.85}
		MENU_ACCENT_LIGHT = {0.25, 0.58, 1.0}
		MENU_GREY = {0.70, 0.76, 0.84}
		MENU_DIM = {0.45, 0.52, 0.62}
		MENU_PANEL_BOT = {0.035, 0.055, 0.10}
		MENU_PANEL_TOP = {0.07, 0.11, 0.20}
		MENU_BORDER = {0.16, 0.30, 0.55}
		MENU_STRIPE = {0.045, 0.07, 0.13}
		MENU_PREVIEW_BG = {0.03, 0.06, 0.12}
	}
}

// Home item hit rect (NDC x0,y0,x1,y1) per theme; touch.odin and
// menu_build share this so hover/tap cannot drift from drawing.
menu_home_rect :: proc(theme, i: int) -> (f32, f32, f32, f32) {
	if theme == 2 { // Metro tiles
		switch i {
		case 0: return -0.97, -0.05, -0.28, 0.58
		case 1: return -0.24, 0.28, 0.34, 0.58
		case 2: return 0.38, 0.28, 0.97, 0.58
		case 3: return -0.24, -0.05, 0.34, 0.24
		case 4: return 0.38, -0.05, 0.97, 0.24
		}
	}
	top := 0.48 - f32(i) * 0.16
	return -0.94, top - 0.11, -0.09, top + 0.035
}

menu_quad :: proc(m: ^Menu_State, x0, y0, x1, y1: f32, color: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x0, y0, 0}, color, {0, 0}, {}},
		Vertex{{x1, y0, 0}, color, {0, 0}, {}},
		Vertex{{x1, y1, 0}, color, {0, 0}, {}},
		Vertex{{x0, y1, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

// Vertical-gradient quad (vertex colours): GT-blue backdrop layers.
menu_grad_quad :: proc(m: ^Menu_State, x0, y0, x1, y1: f32,
		c_bot, c_top: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x0, y0, 0}, c_bot, {0, 0}, {}},
		Vertex{{x1, y0, 0}, c_bot, {0, 0}, {}},
		Vertex{{x1, y1, 0}, c_top, {0, 0}, {}},
		Vertex{{x0, y1, 0}, c_top, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

menu_lerp_color :: proc(a, b: [3]f32, t: f32) -> [3]f32 {
	return {a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
		a.z + (b.z - a.z) * t}
}

// Selection pulse 0..1 (anim frames); selected bars breathe
// between GT blue and a lighter sky blue, chevron slides.
menu_pulse :: proc(m: ^Menu_State) -> f32 {
	return 0.5 + 0.5 * math.sin(f32(m.anim) * 0.11)
}

menu_sel_color :: proc(m: ^Menu_State) -> [3]f32 {
	return menu_lerp_color(GT_BLUE, MENU_ACCENT_LIGHT, menu_pulse(m))
}

// Panel: gradient fill + 1px-ish border + GT corner accents.
menu_panel :: proc(m: ^Menu_State, x0, y0, x1, y1: f32) {
	menu_grad_quad(m, x0, y0, x1, y1, MENU_PANEL_BOT, MENU_PANEL_TOP)
	border := MENU_BORDER
	menu_quad(m, x0, y1 - 0.004, x1, y1, border)
	menu_quad(m, x0, y0, x1, y0 + 0.004, border)
	menu_quad(m, x0, y0, x0 + 0.003, y1, border)
	menu_quad(m, x1 - 0.003, y0, x1, y1, border)
	// corner accents (top-left / bottom-right L ticks)
	menu_quad(m, x0, y1 - 0.012, x0 + 0.07, y1, GT_BLUE)
	menu_quad(m, x0, y1 - 0.07, x0 + 0.006, y1, GT_BLUE)
	menu_quad(m, x1 - 0.07, y0, x1, y0 + 0.012, GT_BLUE)
	menu_quad(m, x1 - 0.006, y0, x1, y0 + 0.07, GT_BLUE)
}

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

// Thick segment quad (preview outlines / silhouette edges).
menu_line :: proc(m: ^Menu_State, x1, y1, x2, y2, thick: f32, color: [3]f32) {
	dx, dy := x2 - x1, y2 - y1
	l := max(abs(dx), abs(dy))
	if l == 0 { return }
	px, py := -dy / l * thick / 2, dx / l * thick / 2
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x1 - px, y1 - py, 0}, color, {0, 0}, {}},
		Vertex{{x1 + px, y1 + py, 0}, color, {0, 0}, {}},
		Vertex{{x2 + px, y2 + py, 0}, color, {0, 0}, {}},
		Vertex{{x2 - px, y2 - py, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

menu_tri :: proc(m: ^Menu_State, a, b, c: [2]f32, color: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{a.x, a.y, 0}, color, {0, 0}, {}},
		Vertex{{b.x, b.y, 0}, color, {0, 0}, {}},
		Vertex{{c.x, c.y, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2)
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


// ---- theme paradigms (2026-12-20: true paradigm, not recolour) ----
// XMB: blue gradient + wave ribbons, horizontal icon flow (selected
// enlarged), vertical submenu under it. RGUI: retro terminal - black
// checkerboard, green pixel frame, plain pixel text, ">" cursor,
// green description line at the bottom, no panels/gradients/chips.
// Metro: solid tile grid, big flat labels. All share Menu_State;
// only layout/rendering branches on cfg.menu_theme.

MENU_ICONS := [?]string{">", "O", "=", "*", "X"}

// Settings row hit/draw rect per theme (touch.odin shares this).
menu_settings_rect :: proc(theme, row: int) -> (f32, f32, f32, f32) {
	if theme == 2 {
		col := row % 3
		r := row / 3
		x0 := -0.97 + f32(col) * 0.655
		y1 := 0.55 - f32(r) * 0.182
		return x0, y1 - 0.155, x0 + 0.625, y1
	}
	y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
	return -0.98, y - 0.052, 0.98, y + 0.014
}

// Touch/mouse BACK button on every sub-page (top-left, all themes;
// touch.odin shares the rect). Keyboard/gamepad ESC/B unchanged.
menu_back_rect :: proc() -> (f32, f32, f32, f32) {
	return -0.97, 0.685, -0.74, 0.765
}

menu_draw_back :: proc(m: ^Menu_State, theme: int) {
	if m.page == .Home { return }
	x0, y0, x1, y1 := menu_back_rect()
	switch theme {
	case 1: // RGUI: green pixel box, plain text
		if m.back_hover { menu_quad(m, x0, y0, x1, y1, {0.02, 0.14, 0.04}) }
		col := m.back_hover ? MENU_ACCENT_LIGHT : GT_BLUE
		menu_quad(m, x0, y1 - 0.006, x1, y1, col)
		menu_quad(m, x0, y0, x1, y0 + 0.006, col)
		menu_quad(m, x0, y0, x0 + 0.005, y1, col)
		menu_quad(m, x1 - 0.005, y0, x1, y1, col)
		hud_text(&m.verts, &m.indices, "< BACK", x0 + 0.035, y1 - 0.022,
			0.042, col)
	case 2: // Metro: solid tile, big flat label
		col := m.back_hover ? MENU_ACCENT_LIGHT : GT_BLUE
		menu_quad(m, x0, y0, x1, y1, col)
		hud_text_bold(&m.verts, &m.indices, "< BACK", x0 + 0.03,
			y1 - 0.02, 0.045, MENU_WHITE)
	case: // XMB: blue gradient pill with white edge
		menu_grad_quad(m, x0, y0, x1, y1, GT_BLUE,
			m.back_hover ? MENU_ACCENT_LIGHT : MENU_BORDER)
		menu_quad(m, x0, y0, x0 + 0.008, y1, MENU_WHITE)
		hud_text_bold(&m.verts, &m.indices, "< BACK", x0 + 0.035,
			y1 - 0.02, 0.045, MENU_WHITE)
	}
}

// XMB horizontal icon flow: categories left-to-right, selected
// enlarged + lit with its label under it (PS3 XMB paradigm).
menu_xmb_icon_flow :: proc(m: ^Menu_State, selected: int, cy: f32) {
	for icon, i in MENU_ICONS {
		cx := -0.72 + f32(i) * 0.36
		sel_i := i == selected
		half := sel_i ? f32(0.075) : f32(0.045)
		if sel_i {
			menu_quad(m, cx - half - 0.012, cy - half * 0.75 - 0.01,
				cx + half + 0.012, cy + half * 0.75 + 0.01,
				MENU_ACCENT_LIGHT)
		}
		menu_quad(m, cx - half, cy - half * 0.75,
			cx + half, cy + half * 0.75,
			sel_i ? MENU_WHITE : MENU_BORDER)
		hud_text_bold(&m.verts, &m.indices, icon,
			cx - half * 0.45, cy + half * 0.45,
			sel_i ? 0.075 : 0.05,
			sel_i ? GT_BLUE : MENU_WHITE)
		if sel_i {
			hud_text_bold(&m.verts, &m.indices, HOME_ITEMS[i],
				cx - 0.16, cy - half * 0.75 - 0.055, 0.036, MENU_WHITE)
		}
	}
}

// RGUI bottom description line text for the current selection.
menu_rgui_description :: proc(m: ^Menu_State, cat: ^content.Catalog) -> string {
	switch m.page {
	case .Home:
		switch m.home_cursor {
		case 0: return "START THE RACE WITH THE SELECTED TRACK AND CAR."
		case 1: return "CHOOSE A TRACK. LEFT/RIGHT: CATEGORY, T: TIME, W: WEATHER."
		case 2: return "CHOOSE A CAR. LEFT/RIGHT: CATEGORY."
		case 3: return "GRAPHICS, MENU THEME AND CONTENT DOWNLOAD."
		case 4: return "EXIT TORCS-ODIN."
		}
	case .Tracks:
		return "UP/DN: TRACK  LEFT/RIGHT: CATEGORY  T: DAY/DUSK  W: WEATHER"
	case .Cars:
		return "UP/DN: CAR  LEFT/RIGHT: CATEGORY  ENTER: CONFIRM"
	case .Settings:
		switch m.settings_cursor {
		case 0: return "RENDERER BACKEND. GL IS THE SAFE DEFAULT."
		case 1: return "WINDOW RESOLUTION."
		case 2: return "BORDERLESS FULLSCREEN TOGGLE. F11 ALSO WORKS."
		case 3: return "QUALITY PRESET BUNDLE. LOW SPEC = IGPU 720P30."
		case 4: return "SHADOW MAP SIZE. OFF IS FASTEST."
		case 5: return "MULTISAMPLE ANTIALIASING."
		case 6: return "ANISOTROPIC TEXTURE FILTERING."
		case 7: return "3D RENDER SCALE. UI STAYS NATIVE."
		case 8: return "TIME OF DAY: DAY OR DUSK."
		case 9: return "WEATHER: CLEAR, OVERCAST OR FOG."
		case 10: return "CAR PAINT ENVIRONMENT REFLECTIONS."
		case 11: return "CONTACT SHADOW UNDER THE CAR."
		case 12: return "SUN GLOW / BLOOM."
		case 13: return "ON-SCREEN TOUCH CONTROLS."
		case 14: return "MENU THEME: XMB, RGUI OR METRO."
		case 15: return "DETECTED GAMEPAD TYPE (READ ONLY)."
		case 16: return "DOWNLOAD 75 TRACKS + 93 CARS. SHA256, RESUMABLE."
		}
	}
	return ""
}

menu_build :: proc(m: ^Menu_State, cat: ^content.Catalog, cfg: ^Client_Config) {
	clear(&m.verts)
	clear(&m.indices)
	menu_apply_theme(cfg.menu_theme)
	sel_color := menu_sel_color(m)
	// Backdrop per theme: XMB gradient+bands+waves, RGUI checker,
	// Metro flat.
	if cfg.menu_theme == 1 {
		menu_quad(m, -1, -1, 1, 1, {0, 0, 0})
		for gy in 0 ..< 18 {
			for gx in 0 ..< 32 {
				if (gx + gy) % 2 == 0 { continue }
				menu_quad(m, -1 + f32(gx) * 0.0625, -1 + f32(gy) * 0.111,
					-1 + f32(gx + 1) * 0.0625, -1 + f32(gy + 1) * 0.111,
					{0.05, 0.05, 0.05})
			}
		}
		// RGUI green pixel frame around the whole screen.
		menu_quad(m, -1, 0.985, 1, 1, GT_BLUE)
		menu_quad(m, -1, -1, 1, -0.985, GT_BLUE)
		menu_quad(m, -1, -1, -0.992, 1, GT_BLUE)
		menu_quad(m, 0.992, -1, 1, 1, GT_BLUE)
	} else if cfg.menu_theme == 2 {
		menu_quad(m, -1, -1, 1, 1, {0.04, 0.04, 0.06})
	} else {
		menu_grad_quad(m, -1, -1, 1, 1, {0.015, 0.03, 0.07},
			{0.06, 0.12, 0.26})
		for i in 0 ..< 3 {
			bx := 0.25 + f32(i) * 0.28
			c := menu_lerp_color({0.05, 0.10, 0.22}, {0.10, 0.22, 0.45},
				f32(i) / 2)
			menu_tri(m, {bx, -1}, {bx + 0.55, 1}, {bx + 0.75, 1}, c)
			menu_tri(m, {bx, -1}, {bx + 0.75, 1}, {bx + 0.20, -1}, c)
		}
		shx := -1.4 + f32(m.anim % 360) / 360 * 2.8
		menu_tri(m, {shx, -1}, {shx + 0.5, 1}, {shx + 0.62, 1},
			{0.08, 0.16, 0.34})
		menu_tri(m, {shx, -1}, {shx + 0.62, 1}, {shx + 0.12, -1},
			{0.08, 0.16, 0.34})
		// XMB waves: two drifting sine ribbons
		for wave in 0 ..< 2 {
			base_y := -0.25 + f32(wave) * 0.35
			col := wave == 0 ? [3]f32{0.12, 0.30, 0.65} :
				[3]f32{0.08, 0.20, 0.48}
			prev_x, prev_y := f32(-1), base_y
			for i in 1 ..= 40 {
				x := -1 + f32(i) * 0.05
				y := base_y + 0.10 * math.sin(x * 2.2 +
					f32(m.anim) * 0.02 + f32(wave) * 1.7)
				menu_line(m, prev_x, prev_y, x, y, 0.008, col)
				prev_x, prev_y = x, y
			}
		}
	}
	now := time.now()
	hh, mm, _ := time.clock_from_time(now)
	if cfg.menu_theme == 1 {
		// RGUI header: plain green pixel text, double pixel frame,
		// no logo block / gradient bars (retro terminal).
		menu_quad(m, -0.985, 0.965, 0.985, 0.972, GT_BLUE)
		menu_quad(m, -0.985, -0.972, 0.985, -0.965, GT_BLUE)
		menu_quad(m, -0.985, -0.972, -0.978, 0.972, GT_BLUE)
		menu_quad(m, 0.978, -0.972, 0.985, 0.972, GT_BLUE)
		hud_text(&m.verts, &m.indices, "TORCS-ODIN", -0.94, 0.93, 0.055,
			MENU_ACCENT_LIGHT)
		hud_text(&m.verts, &m.indices,
			fmt.tprintf("%s  %02d:%02d  RGUI", MENU_VERSION, hh, mm),
			0.42, 0.93, 0.042, GT_BLUE)
		menu_quad(m, -0.94, 0.845, 0.94, 0.852, GT_BLUE)
	} else {
		menu_grad_quad(m, -1, 0.78, 1, 1, MENU_PANEL_BOT, MENU_PANEL_TOP)
		menu_grad_quad(m, -1, 0.755, 1, 0.78, GT_BLUE, MENU_ACCENT_LIGHT)
		menu_grad_quad(m, -1, -1, 1, -0.88, MENU_PANEL_BOT, MENU_PANEL_TOP)
		menu_quad(m, -1, -0.885, 1, -0.88, GT_BLUE)
		menu_tri(m, {-1, 0.78}, {-0.18, 0.78}, {-0.30, 1}, GT_BLUE)
		menu_tri(m, {-1, 0.78}, {-0.30, 1}, {-1, 1}, GT_BLUE)
		hud_text_bold(&m.verts, &m.indices, "TORCS-ODIN", -0.955, 0.945, 0.10,
			{0.02, 0.05, 0.12})
		hud_text_bold(&m.verts, &m.indices, "TORCS-ODIN", -0.96, 0.95, 0.10, MENU_WHITE)
		hud_text_bold(&m.verts, &m.indices, MENU_VERSION, 0.46, 0.95, 0.05,
			MENU_ACCENT_LIGHT)
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("%02d:%02d  %s", hh, mm, menu_theme_name(cfg.menu_theme)),
			0.46, 0.875, 0.038, MENU_DIM)
	}
	sel_t := cat.tracks[m.sel_track]
	sel_c := cat.cars[m.sel_car]

	switch m.page {
	case .Home:
		if cfg.menu_theme == 2 {
			// Metro: big flat tiles, white labels, accent = selected
			menu_track_info(m, cat)
			_ = menu_car_info(m, cat)
			tile_cols := [?][3]f32{{0.0, 0.47, 0.84}, {0.10, 0.55, 0.75},
				{0.15, 0.40, 0.80}, {0.25, 0.25, 0.30}, {0.35, 0.12, 0.16}}
			for item, i in HOME_ITEMS {
				x0, y0, x1, y1 := menu_home_rect(2, i)
				col := tile_cols[i]
				if i == m.home_cursor {
					col = menu_lerp_color(col, MENU_WHITE, 0.18 + 0.12 * menu_pulse(m))
				}
				menu_quad(m, x0, y0, x1, y1, col)
				if i == m.home_cursor {
					menu_quad(m, x0, y1 - 0.015, x1, y1, MENU_WHITE)
				}
				hud_text_bold(&m.verts, &m.indices, item, x0 + 0.04,
					y1 - 0.06, i == 0 ? 0.052 : 0.048, MENU_WHITE)
				tile_icons := [?]string{">", "O", "=", "*", "X"}
				if i > 0 { hud_text_bold(&m.verts, &m.indices, tile_icons[i],
					x1 - 0.10, y0 + 0.13, 0.075,
					menu_lerp_color(col, MENU_WHITE, 0.55)) }
				if i == 0 {
					menu_draw_car_preview(m, x0 + 0.05, y0 + 0.22,
						x1 - 0.05, y0 + 0.48)
					line := fmt.tprintf("%s + %s", sel_t.name, sel_c.name)
					if len(line) > 26 { line = line[:26] }
					hud_text_bold(&m.verts, &m.indices, line, x0 + 0.04,
						y0 + 0.14, 0.042, MENU_WHITE)
				}
				if i == 1 && m.track_length > 0 {
					hud_text_bold(&m.verts, &m.indices,
						fmt.tprintf("%.2f KM", m.track_length / 1000),
						x0 + 0.04, y0 + 0.10, 0.045, MENU_WHITE)
				}
				if i == 2 {
					hud_text_bold(&m.verts, &m.indices,
						fmt.tprintf("%.0f HP", m.car_hp),
						x0 + 0.04, y0 + 0.10, 0.045, MENU_WHITE)
				}
			}
			// Info tile row filling the lower half: track / car /
			// scene state (same data as the XMB preview card).
			info_tiles := [3]struct{label, value: string}{
				{"TRACK", fmt.tprintf("%.2f KM %d TURNS",
					m.track_length / 1000, m.track_turns)},
				{"CAR", fmt.tprintf("%.0f HP %.0f KG", m.car_hp, m.car_mass)},
				{"SCENE", fmt.tprintf("%s %s", menu_time_name(cfg.lighting.preset),
					menu_weather_name(cfg.lighting.weather))},
			}
			for tile, ti in info_tiles {
				tx0 := -0.97 + f32(ti) * 0.655
				menu_quad(m, tx0, -0.52, tx0 + 0.625, -0.16,
					ti == 2 ? [3]f32{0.10, 0.30, 0.45} : [3]f32{0.13, 0.13, 0.16})
				hud_text_bold(&m.verts, &m.indices, tile.label,
					tx0 + 0.04, -0.22, 0.042, MENU_DIM)
				hud_text_bold(&m.verts, &m.indices, tile.value,
					tx0 + 0.04, -0.34, 0.048, MENU_WHITE)
			}
			hud_text_bold(&m.verts, &m.indices, "METRO", -0.97, -0.64, 0.045,
				MENU_DIM)
		} else if cfg.menu_theme == 1 {
			// RGUI home: plain pixel list, ">" cursor, no panel or
			// preview card; selection summary as terminal text.
			hud_text(&m.verts, &m.indices, "MAIN MENU", -0.88, 0.72,
				0.05, MENU_ACCENT_LIGHT)
			menu_quad(m, -0.88, 0.645, 0.88, 0.652, GT_BLUE)
			for item, i in HOME_ITEMS {
				y := 0.50 - f32(i) * 0.17
				sel_i := i == m.home_cursor
				if sel_i {
					menu_quad(m, -0.90, y - 0.085, 0.30, y + 0.035,
						{0.02, 0.14, 0.04})
					hud_text(&m.verts, &m.indices, ">", -0.88, y,
						0.06, MENU_ACCENT_LIGHT)
				}
				hud_text(&m.verts, &m.indices, item, -0.78, y, 0.055,
					sel_i ? MENU_ACCENT_LIGHT : MENU_WHITE)
			}
			line := fmt.tprintf("TRACK: %s", sel_t.name)
			if len(line) > 34 { line = line[:34] }
			hud_text(&m.verts, &m.indices, line, 0.38, 0.50, 0.042, MENU_WHITE)
			line = fmt.tprintf("CAR:   %s", sel_c.name)
			if len(line) > 34 { line = line[:34] }
			hud_text(&m.verts, &m.indices, line, 0.38, 0.40, 0.042, MENU_WHITE)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("TIME:  %s   WEATHER: %s",
					menu_time_name(cfg.lighting.preset),
					menu_weather_name(cfg.lighting.weather)),
				0.38, 0.30, 0.042, GT_BLUE)
			hud_text(&m.verts, &m.indices,
				fmt.tprintf("CONTENT: %d TRACKS / %d CARS",
					len(cat.tracks), len(cat.cars)),
				0.38, 0.20, 0.042, GT_BLUE)
		} else {
			if cfg.menu_theme == 0 {
				// XMB horizontal icon flow (selected enlarged +
				// label), vertical submenu panel below.
				menu_xmb_icon_flow(m, m.home_cursor, 0.665)
			}
			// left menu panel + right selection preview card
			menu_panel(m, -0.97, -0.62, -0.06, 0.62)
			for item, i in HOME_ITEMS {
				y := 0.48 - f32(i) * 0.16
				if i == m.home_cursor {
					menu_grad_quad(m, -0.94, y - 0.11, -0.09, y + 0.035,
						GT_BLUE, sel_color)
					menu_quad(m, -0.94, y - 0.11, -0.925, y + 0.035, MENU_WHITE)
					slide := menu_pulse(m) * 0.02
					hud_text_bold(&m.verts, &m.indices, ">",
						-0.90 + slide, y, 0.085, MENU_WHITE)
				} else if i % 2 == 0 {
					menu_quad(m, -0.94, y - 0.11, -0.09, y + 0.035,
						MENU_STRIPE)
				}
				if cfg.menu_theme == 0 {
					// XMB icon column (selected icon enlarged)
					icons := [?]string{">", "O", "=", "*", "X"}
					isz := i == m.home_cursor ? f32(0.075) : f32(0.05)
					menu_quad(m, -0.90, y - 0.085, -0.82, y + 0.02,
						i == m.home_cursor ? MENU_WHITE : MENU_BORDER)
					hud_text_bold(&m.verts, &m.indices, icons[i],
						-0.885, y - 0.005, isz,
						i == m.home_cursor ? GT_BLUE : MENU_WHITE)
				}
				hud_text_bold(&m.verts, &m.indices, item, -0.79, y, 0.056,
					i == m.home_cursor ? MENU_WHITE : MENU_GREY)
			}
			hud_text_bold(&m.verts, &m.indices, "SELECTED", -0.94, -0.42, 0.04,
				MENU_ACCENT_LIGHT)
			line := fmt.tprintf("%s + %s", sel_t.name, sel_c.name)
			if len(line) > 30 { line = line[:30] }
			hud_text_bold(&m.verts, &m.indices, line, -0.94, -0.52, 0.045, MENU_GREY)
			// preview card: track outline over car silhouette
			menu_panel(m, 0.02, -0.62, 0.97, 0.62)
			menu_track_info(m, cat)
			_ = menu_car_info(m, cat)
			tname := sel_t.name
			if len(tname) > 22 { tname = tname[:22] }
			hud_text_bold(&m.verts, &m.indices, tname, 0.08, 0.54, 0.055, MENU_WHITE)
			if m.track_length > 0 {
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("%.2f KM  %d TURNS", m.track_length / 1000,
						m.track_turns), 0.08, 0.44, 0.042, MENU_ACCENT_LIGHT)
			}
			menu_quad(m, 0.06, 0.02, 0.93, 0.38, MENU_PREVIEW_BG)
			menu_draw_track_preview(m, 0.09, 0.05, 0.90, 0.35)
			cname := sel_c.name
			if len(cname) > 22 { cname = cname[:22] }
			hud_text_bold(&m.verts, &m.indices, cname, 0.08, -0.08, 0.055, MENU_WHITE)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("%.0f HP  %.0f KG", m.car_hp, m.car_mass),
				0.08, -0.18, 0.042, MENU_ACCENT_LIGHT)
			menu_quad(m, 0.06, -0.58, 0.93, -0.24, MENU_PREVIEW_BG)
			menu_draw_car_preview(m, 0.10, -0.55, 0.89, -0.27)
		}
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		cats := tracks ? m.track_cats : m.car_cats
		sel_cat := tracks ? m.track_cat : m.car_cat
		labels := tracks ? m.track_labels : m.car_labels
		sel := tracks ? m.sel_track : m.sel_car
		list := menu_filtered(m, cat, tracks)
		title := tracks ? "TRACK SELECT" : "CAR SELECT"
		if cfg.menu_theme == 1 {
			hud_text(&m.verts, &m.indices, title, -0.70, 0.735, 0.055,
				MENU_ACCENT_LIGHT)
			menu_quad(m, -0.70, 0.645, 0.94, 0.652, GT_BLUE)
		} else {
			hud_text_bold(&m.verts, &m.indices, title, -0.70, 0.735, 0.070,
				MENU_WHITE)
			menu_quad(m, -0.70, 0.60, -0.10, 0.61, GT_BLUE)
		}
		cat_name := sel_cat < 0 ? "ALL" : cats[sel_cat]
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("< %s >", strings.to_upper(cat_name, context.temp_allocator)),
			0.28, 0.735, 0.055, MENU_ACCENT_LIGHT)
		if cfg.menu_theme == 0 {
			menu_panel(m, -0.99, -0.62, 0.13, 0.55)
		} else if cfg.menu_theme == 2 {
			menu_quad(m, -0.99, -0.62, 0.13, 0.55, {0.07, 0.07, 0.09})
		} // RGUI: no panel, plain list on checkerboard
		pos := 0
		for v, i in list { if v == sel { pos = i; break } }
		start := clamp(pos - MENU_ROWS / 2, 0, max(len(list) - MENU_ROWS, 0))
		for row in 0 ..< MENU_ROWS {
			if start + row >= len(list) { break }
			idx := list[start + row]
			y := 0.52 - f32(row) * 0.078
			if cfg.menu_theme == 1 {
				if idx == sel {
					menu_quad(m, -0.98, y - 0.058, 0.10, y + 0.014,
						{0.02, 0.14, 0.04})
					hud_text(&m.verts, &m.indices, ">", -0.97, y,
						0.052, MENU_ACCENT_LIGHT)
				}
			} else if cfg.menu_theme == 2 {
				col := idx == sel ? GT_BLUE :
					(row % 2 == 0 ? [3]f32{0.13, 0.13, 0.16} :
					[3]f32{0.09, 0.09, 0.11})
				menu_quad(m, -0.97, y - 0.058, 0.09, y + 0.014, col)
				if idx == sel {
					menu_quad(m, -0.97, y + 0.008, 0.09, y + 0.014,
						MENU_WHITE)
				}
			} else if idx == sel {
				menu_grad_quad(m, -0.98, y - 0.062, 0.10, y + 0.018,
					GT_BLUE, sel_color)
				menu_quad(m, -0.98, y - 0.062, -0.965, y + 0.018, MENU_WHITE)
			} else if row % 2 == 0 {
				menu_quad(m, -0.98, y - 0.062, 0.10, y + 0.018,
					MENU_STRIPE)
			}
			text := labels[idx]
			if len(text) > 26 { text = text[:26] }
			if cfg.menu_theme == 1 {
				hud_text(&m.verts, &m.indices, text, -0.90, y, 0.048,
					idx == sel ? MENU_ACCENT_LIGHT : MENU_WHITE)
			} else {
				hud_text_bold(&m.verts, &m.indices, text, -0.94, y, 0.052,
					idx == sel ? MENU_WHITE : MENU_GREY)
			}
		}
		// scrollbar: track + thumb for the visible window
		if len(list) > MENU_ROWS {
			menu_quad(m, 0.105, -0.58, 0.12, 0.52, MENU_STRIPE)
			frac := f32(MENU_ROWS) / f32(len(list))
			thumb_h := 1.10 * frac
			thumb_y := 0.52 - thumb_h -
				(1.10 - thumb_h) * f32(start) / f32(len(list) - MENU_ROWS)
			menu_quad(m, 0.105, thumb_y, 0.12, thumb_y + thumb_h, sel_color)
		}
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("%d/%d", pos + 1, len(list)), -0.94, -0.72, 0.05,
			MENU_ACCENT_LIGHT)
		hud_text_bold(&m.verts, &m.indices, "PGUP/PGDN SCROLL",
			-0.55, -0.72, 0.038, MENU_DIM)
		// info card (right): XMB panel / Metro solid tile / RGUI plain
		if cfg.menu_theme == 0 {
			menu_panel(m, 0.16, -0.62, 0.97, 0.52)
			menu_grad_quad(m, 0.16, 0.47, 0.97, 0.52, GT_BLUE, sel_color)
		} else if cfg.menu_theme == 2 {
			menu_quad(m, 0.16, -0.62, 0.97, 0.52, {0.10, 0.10, 0.13})
			menu_quad(m, 0.16, 0.47, 0.97, 0.52, GT_BLUE)
		} else {
			menu_quad(m, 0.16, 0.47, 0.97, 0.477, GT_BLUE)
		}
		if tracks {
			menu_track_info(m, cat)
			name := sel_t.name
			if len(name) > 20 { name = name[:20] }
			hud_text_bold(&m.verts, &m.indices, name, 0.22, 0.42, 0.06, MENU_WHITE)
			menu_quad(m, 0.20, -0.04, 0.93, 0.32, MENU_PREVIEW_BG)
			// preview grid
			for gi in 1 ..< 4 {
				gx := 0.20 + f32(gi) * 0.1825
				menu_quad(m, gx, -0.04, gx + 0.002, 0.32, MENU_BORDER)
				gy := -0.04 + f32(gi) * 0.09
				menu_quad(m, 0.20, gy, 0.93, gy + 0.003, MENU_BORDER)
			}
			menu_draw_track_preview(m, 0.23, -0.01, 0.90, 0.29)
			if m.track_length > 0 {
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("LENGTH %.2f KM", m.track_length / 1000),
					0.22, -0.14, 0.055, MENU_WHITE)
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("TURNS %d  WIDTH %.0fM", m.track_turns, m.track_width),
					0.22, -0.26, 0.05, MENU_GREY)
			} else {
				hud_text_bold(&m.verts, &m.indices, "LENGTH --", 0.22, -0.14, 0.055, MENU_GREY)
			}
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s", strings.to_upper(sel_t.category, context.temp_allocator)),
				0.22, -0.38, 0.05, MENU_GREY)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("ID %s  SCENE %s", sel_t.id,
					sel_t.scene_path != "" ? "YES" : "NO"),
				0.22, -0.50, 0.042, MENU_DIM)
		} else {
			name := sel_c.name
			if len(name) > 20 { name = name[:20] }
			hud_text_bold(&m.verts, &m.indices, name, 0.22, 0.42, 0.06, MENU_WHITE)
			info := menu_car_info(m, cat)
			menu_quad(m, 0.20, 0.02, 0.93, 0.32, MENU_PREVIEW_BG)
			for gi in 1 ..< 4 {
				gx := 0.20 + f32(gi) * 0.1825
				menu_quad(m, gx, 0.02, gx + 0.002, 0.32, MENU_BORDER)
			}
			menu_draw_car_preview(m, 0.24, 0.05, 0.89, 0.29)
			hud_text_bold(&m.verts, &m.indices, info, 0.22, -0.06, 0.040, MENU_WHITE)
			menu_spec_bar(m, "POWER", f32(m.car_hp / 700), -0.18)
			menu_spec_bar(m, "WEIGHT", f32(m.car_mass / 2000), -0.30)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s  LEN %.1fM",
					strings.to_upper(sel_c.category, context.temp_allocator),
					m.car_len),
				0.22, -0.44, 0.040, MENU_GREY)
			track_short := sel_t.name
			if len(track_short) > 10 { track_short = track_short[:10] }
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("ID %s  TRACK %s", sel_c.id, track_short),
				0.22, -0.55, 0.036, MENU_DIM)
		}
		if tracks {
			// Time/weather chips (reserved UI; parameters are the
			// settings rows, J-line extends TIME_OPTIONS).
			for chip in 0 ..< 2 {
				cx0 := chip == 0 ? f32(0.16) : f32(0.58)
				if cfg.menu_theme == 0 {
					menu_panel(m, cx0, -0.82, cx0 + 0.39, -0.66)
				} else if cfg.menu_theme == 2 {
					menu_quad(m, cx0, -0.82, cx0 + 0.39, -0.66,
						chip == 0 ? GT_BLUE : [3]f32{0.13, 0.13, 0.16})
				} // RGUI: plain text chips, no box
				label := chip == 0 ? "TIME" : "WEATHER"
				val := settings_row_value(cfg, chip == 0 ? 8 : 9)
				hud_text_bold(&m.verts, &m.indices, label, cx0 + 0.03,
					-0.688, 0.038, MENU_DIM)
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("< %s >", val), cx0 + 0.03, -0.762, 0.042,
					MENU_WHITE)
			}
		}
	case .Settings:
		if cfg.menu_theme == 1 {
			hud_text(&m.verts, &m.indices, "SETTINGS", -0.70, 0.735,
				0.055, MENU_ACCENT_LIGHT)
			menu_quad(m, -0.70, 0.645, 0.94, 0.652, GT_BLUE)
		} else {
			hud_text_bold(&m.verts, &m.indices, "SETTINGS", -0.70, 0.735,
				0.070, MENU_WHITE)
			menu_quad(m, -0.70, 0.60, -0.20, 0.61, GT_BLUE)
			hud_text_bold(&m.verts, &m.indices,
				cfg.menu_theme == 2 ? "TAP TILE, TAP AGAIN TO CHANGE" :
				"QUALITY + SWITCHES",
				0.30, 0.735, 0.040, MENU_ACCENT_LIGHT)
		}
		if cfg.menu_theme == 2 {
			// Metro settings: 3-col solid tile grid, big values.
			tile_cols := [?][3]f32{{0.0, 0.47, 0.84}, {0.10, 0.55, 0.75},
				{0.15, 0.40, 0.80}, {0.25, 0.25, 0.30}}
			for row in 0 ..< SETTINGS_ROWS {
				x0, y0, x1, y1 := menu_settings_rect(2, row)
				col := tile_cols[row % len(tile_cols)]
				if row == 16 { col = {0.05, 0.55, 0.35} }
				if row == m.settings_cursor {
					col = menu_lerp_color(col, MENU_WHITE,
						0.20 + 0.10 * menu_pulse(m))
					menu_quad(m, x0 - 0.008, y0 - 0.008, x1 + 0.008,
						y1 + 0.008, MENU_WHITE)
				}
				menu_quad(m, x0, y0, x1, y1, col)
				hud_text_bold(&m.verts, &m.indices,
					settings_row_label(row), x0 + 0.035, y1 - 0.035,
					0.036, menu_lerp_color(col, MENU_WHITE, 0.65))
				val := settings_row_value(cfg, row)
				hud_text_bold(&m.verts, &m.indices, val, x0 + 0.035,
					y1 - 0.105, len(val) > 14 ? 0.038 : 0.052, MENU_WHITE)
			}
		} else {
			// XMB panel list / RGUI plain terminal list (same rows).
			if cfg.menu_theme == 0 {
				menu_panel(m, -0.99, -0.62, 0.99, 0.58)
			}
			for row in 0 ..< SETTINGS_ROWS {
				y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
				sel_r := row == m.settings_cursor
				if cfg.menu_theme == 1 {
					if sel_r {
						menu_quad(m, -0.98, y - 0.052, 0.98, y + 0.014,
							{0.02, 0.14, 0.04})
						hud_text(&m.verts, &m.indices, ">", -0.97, y,
							0.046, MENU_ACCENT_LIGHT)
					}
					hud_text(&m.verts, &m.indices,
						settings_row_label(row), -0.90, y, 0.044,
						sel_r ? MENU_ACCENT_LIGHT : MENU_WHITE)
					val := settings_row_value(cfg, row)
					text := (row == 15 || row == 16) ? val :
						fmt.tprintf("< %s >", val)
					hud_text(&m.verts, &m.indices, text, 0.30, y,
						len(text) > 18 ? 0.034 : 0.044, GT_BLUE)
				} else {
					if sel_r {
						menu_grad_quad(m, -0.98, y - 0.052, 0.98,
							y + 0.014, GT_BLUE, sel_color)
						menu_quad(m, -0.98, y - 0.052, -0.965,
							y + 0.014, MENU_WHITE)
					} else if row % 2 == 0 {
						menu_quad(m, -0.98, y - 0.052, 0.98,
							y + 0.014, MENU_STRIPE)
					}
					if row == 3 {
						menu_quad(m, -0.955, y - 0.05, -0.945,
							y + 0.005, MENU_ACCENT_LIGHT)
					}
					hud_text_bold(&m.verts, &m.indices,
						settings_row_label(row), -0.92, y, 0.044,
						sel_r ? MENU_WHITE : MENU_GREY)
					chip := MENU_STRIPE
					if sel_r {
						chip = menu_lerp_color(MENU_PANEL_TOP, GT_BLUE, 0.45)
					}
					menu_quad(m, 0.26, y - 0.048, 0.80, y + 0.010, chip)
					val := settings_row_value(cfg, row)
					if row == 15 {
						hud_text_bold(&m.verts, &m.indices, val, 0.30, y,
							len(val) > 16 ? 0.034 : 0.044, MENU_WHITE)
					} else if row == 16 {
						hud_text_bold(&m.verts, &m.indices, val, 0.30, y,
							0.044, MENU_WHITE)
					} else {
						hud_text_bold(&m.verts, &m.indices,
							fmt.tprintf("< %s >", val), 0.30, y, 0.044,
							MENU_WHITE)
					}
				}
			}
		}
		// Content-download progress under the rows/tiles.
		detail_col := MENU_ACCENT_LIGHT
		if content_dl.state == .Failed { detail_col = {0.92, 0.38, 0.32} }
		detail_y := cfg.menu_theme == 2 ? f32(-0.60) : f32(-0.498)
		bar_y0 := cfg.menu_theme == 2 ? f32(-0.70) : f32(-0.594)
		bar_y1 := cfg.menu_theme == 2 ? f32(-0.665) : f32(-0.562)
		if cfg.menu_theme == 1 {
			hud_text(&m.verts, &m.indices, content_dl_detail(),
				-0.92, detail_y, 0.036, detail_col)
		} else {
			hud_text_bold(&m.verts, &m.indices, content_dl_detail(),
				-0.92, detail_y, 0.036, detail_col)
		}
		menu_quad(m, -0.92, bar_y0, 0.92, bar_y1, MENU_STRIPE)
		frac := clamp(content_dl.percent / 100, 0, 1)
		if content_dl.state == .Done { frac = 1 }
		if frac > 0 {
			bar_col := sel_color
			if content_dl.state == .Failed { bar_col = {0.85, 0.25, 0.20} }
			if cfg.menu_theme == 1 {
				menu_quad(m, -0.92, bar_y0, -0.92 + 1.84 * frac, bar_y1,
					GT_BLUE)
			} else {
				menu_grad_quad(m, -0.92, bar_y0, -0.92 + 1.84 * frac,
					bar_y1, GT_BLUE, bar_col)
			}
		}
		menu_quad(m, -0.92, bar_y1, 0.92, bar_y1 + 0.004, MENU_BORDER)
		if cfg.menu_theme != 1 {
			hud_text_bold(&m.verts, &m.indices, "SAVED TO SETTINGS.CFG",
				-0.94, -0.78, 0.040, MENU_DIM)
		}
	}
	menu_draw_back(m, cfg.menu_theme)
	if cfg.menu_theme == 1 {
		// RGUI footer: green description line + plain key hints.
		menu_quad(m, -0.94, -0.845, 0.94, -0.838, GT_BLUE)
		hud_text(&m.verts, &m.indices, menu_rgui_description(m, cat),
			-0.94, -0.885, 0.038, MENU_ACCENT_LIGHT)
		hud_text(&m.verts, &m.indices,
			"UP/DN SELECT   LEFT/RIGHT CHANGE   ENTER OK   ESC BACK",
			-0.94, -0.945, 0.036, GT_BLUE)
		hud_text(&m.verts, &m.indices, MENU_VERSION, 0.74, -0.945, 0.036,
			MENU_DIM)
		return
	}
	// footer hint bar: key chips + hints
	hints := [?][2]string{{"UP/DN", "SELECT"}, {"WHEEL", "SCROLL"},
		{"LEFT/RIGHT", "CHANGE"}, {"ENTER", "OK"}, {"ESC", "BACK"}}
	hx := f32(-0.96)
	for h in hints {
		kw := f32(len(h[0])) * 0.024 + 0.02
		menu_quad(m, hx, -0.975, hx + kw, -0.905,
			menu_lerp_color({0, 0, 0}, GT_BLUE, 0.55))
		hud_text_bold(&m.verts, &m.indices, h[0], hx + 0.01, -0.918, 0.030,
			MENU_WHITE)
		hx += kw + 0.012
		hud_text_bold(&m.verts, &m.indices, h[1], hx, -0.918, 0.030, MENU_GREY)
		hx += f32(len(h[1])) * 0.024 + 0.032
	}
	hud_text_bold(&m.verts, &m.indices, MENU_VERSION, 0.74, -0.918, 0.030,
		MENU_DIM)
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
