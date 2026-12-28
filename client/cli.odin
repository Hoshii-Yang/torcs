// CLI flag parsing and Phase 11 benchmark instrumentation.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import "../rhi"

Client_Config :: struct {
	frames_limit:   int,
	screenshot:     string,
	record_dir:     string,
	topdown:        bool,
	autopilot:      bool,
	auto_gear:      bool, // --auto-gear on|off, settings.cfg auto_gear
	show_menu:      bool,
	menu_page:      string, // --menu-page home|tracks|cars|settings
	menu_script:    string, // --menu-script down,enter,... (test injection)
	list_only:      bool,
	use_scene:      bool,
	scene_both:     bool, // debug: draw ribbon over scene
	track_key:      string,
	car_key:        string,
	backend:        rhi.Backend,
	backend_test:   bool,
	win_w:          int,
	win_h:          int,
	fullscreen:     bool,
	bench:          bool,
	physics_thread: bool,
	hot_reload:     bool,
	dev:            bool, // --dev = hot reload (game+cfg+shaders)
	graphics_cfg:   string,
	cli_graphics:   bit_set[Graphics_Field],
	camera_close:   bool,
	camera_mode:    Camera_Mode,
	game_lib_path:  string,
	acceptance:     string, // --acceptance cmdfile (resident mode)
	accept_freeze:  int, // autopilot frames before freezing
	touch_hold:     string, // --touch-hold gas,left (scripted fingers)
	touch_tap:      string, // --touch-tap x,y normalized (menu test)
	touch_hover:    string, // --touch-hover x,y normalized (menu test)
	touch_from_settings: bool, // settings.cfg touch_ui beats graphics.cfg
	render_scale_from_settings: bool, // settings.cfg render_scale beats graphics.cfg
	menu_theme:     int, // 0 XMB (default) 1 RGUI 2 Metro
	content_download: bool, // --content-download: start fetch at boot
	content_dl_demo: f32, // --content-download-demo PCT (-1 off)
	dyn_res:        bool, // alpha2 Phase5 dynamic resolution
	dyn_explicit:   bool, // --dynamic-res / settings set it (preset low must not stomp)
	dyn_target_ms:  f32, // 0 = auto (low preset 33.3, else 16.7)
	lighting:       Lighting,
}

// Phase 11 benchmark instrumentation (backend only).
Perf :: struct {
	enabled: bool,
	warmup: int,
	frame_ms: [dynamic]f64,
	phys_ms, shadow_ms, main_ms, hud_ms, present_ms: f64,
	draws, dyn_draws, shadow_draws, tris: int,
	samples: int,
	load_ms: u64,
}

Frame_Timings :: struct {
	t_frame0:   u64,
	t_phys0:    u64,
	t_phys1:    u64,
	t_shadow1:  u64,
	t_main1:    u64,
	t_hud1:     u64,
	t_present1: u64,
}

perf: Perf

perf_now :: proc() -> u64 { return sdl.GetPerformanceCounter() }

perf_ms :: proc(a, b: u64) -> f64 {
	return f64(b - a) * 1000 / f64(sdl.GetPerformanceFrequency())
}

perf_record_frame :: proc(p: ^Perf, frame: int, t: Frame_Timings, sess: ^Session) {
	if !p.enabled || frame < p.warmup { return }
	append(&p.frame_ms, perf_ms(t.t_frame0, t.t_present1))
	p.phys_ms += perf_ms(t.t_phys0, t.t_phys1)
	p.shadow_ms += perf_ms(t.t_phys1, t.t_shadow1)
	p.main_ms += perf_ms(t.t_shadow1, t.t_main1)
	p.hud_ms += perf_ms(t.t_main1, t.t_hud1)
	p.present_ms += perf_ms(t.t_hud1, t.t_present1)
	p.draws += sess.stat_draws
	p.dyn_draws += sess.stat_dyn_draws
	p.shadow_draws += sess.stat_shadow_draws
	p.tris += sess.stat_tris
	p.samples += 1
}

perf_print_report :: proc(p: ^Perf, track_id: string, backend: rhi.Backend) {
	if !p.enabled || p.samples == 0 { return }
	// insertion sort copy for p95 (samples <= few thousand)
	sorted := make([]f64, len(p.frame_ms))
	defer delete(sorted)
	copy(sorted, p.frame_ms[:])
	for i in 1 ..< len(sorted) {
		v := sorted[i]; j := i - 1
		for j >= 0 && sorted[j] > v { sorted[j + 1] = sorted[j]; j -= 1 }
		sorted[j + 1] = v
	}
	sum := 0.0
	for v in sorted { sum += v }
	n := f64(p.samples)
	fmt.printf("BENCH track=%s backend=%s frames=%d warmup=%d frame_mean=%.2f frame_p95=%.2f phys=%.2f shadow=%.2f main=%.2f hud=%.2f present=%.2f draws=%.1f dyn_draws=%.1f shadow_draws=%.1f tris=%.0f load_ms=%d\n",
		track_id, rhi.backend_name(backend), p.samples, p.warmup,
		sum / n, sorted[min(len(sorted) - 1, int(0.95 * f64(len(sorted))))],
		p.phys_ms / n, p.shadow_ms / n, p.main_ms / n, p.hud_ms / n,
		p.present_ms / n, f64(p.draws) / n, f64(p.dyn_draws) / n,
		f64(p.shadow_draws) / n, f64(p.tris) / n, p.load_ms)
}

// Parse "--res WxH" (also accepts 'X'). ok=false for anything malformed
// or outside 320x240..7680x4320; caller keeps the previous/default size.
parse_res :: proc(text: string) -> (w, h: int, ok: bool) {
	parts := strings.split(text, "x", context.temp_allocator)
	if len(parts) != 2 {
		parts = strings.split(text, "X", context.temp_allocator)
	}
	if len(parts) != 2 { return 0, 0, false }
	pw, wok := strconv.parse_int(strings.trim_space(parts[0]))
	ph, hok := strconv.parse_int(strings.trim_space(parts[1]))
	if !wok || !hok { return 0, 0, false }
	if pw < 320 || pw > 7680 || ph < 240 || ph > 4320 { return 0, 0, false }
	return pw, ph, true
}

parse_args :: proc(args: []string) -> Client_Config {
	cfg := Client_Config{
		frames_limit   = -1,
		use_scene      = true,
		track_key      = "ardennen-spa",
		car_key        = "fun-racer",
		backend        = .OpenGL46,
		win_w          = 960,
		win_h          = 540,
		physics_thread = true,
		game_lib_path  = "build/game.so",
		graphics_cfg   = "graphics.cfg",
		accept_freeze  = 60,
		content_dl_demo = -1,
		auto_gear      = true,
		show_menu      = true,
		// 0.1.1: close GT4 chase framing is the default (user kept
		// the frontend-close composition); --camera far restores 8.5m.
		camera_close   = true,
		lighting       = lighting_defaults(),
	}
	settings_load(&cfg) // file first, CLI flags below override
	// alpha2 Phase3: canonicalise persisted time/weather
	// (settings.cfg may hold day/night/fog or stale values).
	if v, ok := scene_time_canonical(cfg.lighting.preset); ok {
		cfg.lighting.preset = v
	} else {
		fmt.eprintf("[client] unknown settings time %q, using day\n", cfg.lighting.preset)
		cfg.lighting.preset = ""
	}
	if v, ok := scene_weather_canonical(cfg.lighting.weather); ok {
		cfg.lighting.weather = v
	} else {
		fmt.eprintf("[client] unknown settings weather %q, using clear\n", cfg.lighting.weather)
		cfg.lighting.weather = "clear"
	}
	settings_scene_extras(&cfg) // preset=/dynamic_res= keys
	menu_explicit := false
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--frames":
			if i + 1 < len(args) { cfg.frames_limit, _ = strconv.parse_int(args[i+1]); i += 1 }
		case "--screenshot":
			if i + 1 < len(args) { cfg.screenshot = args[i+1]; i += 1 }
		case "--record-dir":
			if i + 1 < len(args) { cfg.record_dir = args[i+1]; i += 1 }
		case "--topdown": camera_set_mode(&cfg, .Topdown)
		case "--autopilot": cfg.autopilot = true
		case "--auto-gear":
			if i + 1 < len(args) { cfg.auto_gear = args[i+1] != "off"; i += 1 }
		case "--menu": cfg.show_menu = true; menu_explicit = true
		case "--menu-page":
			cfg.show_menu = true; menu_explicit = true
			if i + 1 < len(args) { cfg.menu_page = args[i+1]; i += 1 }
		case "--menu-theme":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "xmb": cfg.menu_theme = 0
				case "rgui": cfg.menu_theme = 1
				case "metro": cfg.menu_theme = 2
				case: fmt.eprintf("[client] unknown --menu-theme %q (xmb|rgui|metro)\n", args[i+1])
				}
				i += 1
			}
		case "--content-download":
			cfg.content_download = true
			cfg.show_menu = true
			menu_explicit = true
			cfg.menu_page = "settings"
		case "--content-download-demo":
			cfg.show_menu = true
			menu_explicit = true
			if cfg.menu_page == "" { cfg.menu_page = "settings" }
			cfg.content_dl_demo = 42
			if i + 1 < len(args) {
				if v, vok := strconv.parse_f32(args[i+1]); vok {
					cfg.content_dl_demo = clamp(v, 0, 100)
					i += 1
				}
			}
		case "--menu-script":
			cfg.show_menu = true
			menu_explicit = true
			if i + 1 < len(args) { cfg.menu_script = args[i+1]; i += 1 }
		case "--list": cfg.list_only = true
		case "--track":
			if i + 1 < len(args) { cfg.track_key = args[i+1]; i += 1 }
		case "--car":
			if i + 1 < len(args) { cfg.car_key = args[i+1]; i += 1 }
		case "--backend":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "gl": cfg.backend = .OpenGL46
				case "vulkan": cfg.backend = .Vulkan
				case "d3d11": cfg.backend = .D3D11
				case:
					fmt.eprintf("[client] unknown backend %q (gl|vulkan|d3d11), using gl\n", args[i+1])
				}
				i += 1
			}
		case "--res":
			if i + 1 < len(args) {
				if w, h, ok := parse_res(args[i+1]); ok {
					cfg.win_w, cfg.win_h = w, h
				} else {
					fmt.eprintf("[client] invalid --res %q (want WxH, 320x240..7680x4320), using %dx%d\n",
						args[i+1], cfg.win_w, cfg.win_h)
				}
				i += 1
			} else {
				fmt.eprintf("[client] --res needs a WxH value, using %dx%d\n", cfg.win_w, cfg.win_h)
			}
		case "--fullscreen": cfg.fullscreen = true
		case "--backend-test": cfg.backend_test = true
		case "--bench": cfg.bench = true
		case "--physics-thread":
			if i + 1 < len(args) { cfg.physics_thread = args[i+1] != "off"; i += 1 }
		case "--hot-reload": cfg.hot_reload = true
		case "--dev": cfg.dev = true; cfg.hot_reload = true
		case "--graphics-cfg":
			if i + 1 < len(args) { cfg.graphics_cfg = args[i+1]; i += 1 }
		case "--game-lib":
			if i + 1 < len(args) { cfg.game_lib_path = args[i+1]; i += 1 }
		case "--acceptance":
			if i + 1 < len(args) { cfg.acceptance = args[i+1]; i += 1 }
		case "--accept-freeze":
			if i + 1 < len(args) { cfg.accept_freeze, _ = strconv.parse_int(args[i+1]); i += 1 }
		case "--lighting":
			if i + 1 < len(args) { cfg.lighting.enabled = args[i+1] != "off"; i += 1 }
		case "--shadows":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "off": cfg.lighting.shadow_size = 0
				case "low": cfg.lighting.shadow_size = 1024
				case "medium": cfg.lighting.shadow_size = 1536
				case "high", "on": cfg.lighting.shadow_size = 2048
				}
				i += 1
			}
		case "--sun":
			if i + 1 < len(args) {
				parts := strings.split(args[i+1], ",", context.temp_allocator)
				if len(parts) == 2 {
					cfg.lighting.sun_az_deg, _ = strconv.parse_f32(parts[0])
					cfg.lighting.sun_el_deg, _ = strconv.parse_f32(parts[1])
					cfg.lighting.sun_override = true
				}
				i += 1
			}
		case "--aniso":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "off": cfg.lighting.aniso = 1
				case "4": cfg.lighting.aniso = 4
				case "8": cfg.lighting.aniso = 8
				case "16": cfg.lighting.aniso = 16
				case: fmt.eprintf("[client] unknown --aniso %q (off|4|8|16)\n", args[i+1])
				}
				i += 1
			}
		case "--msaa":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "off": cfg.lighting.msaa = 0
				case "2": cfg.lighting.msaa = 2
				case "4": cfg.lighting.msaa = 4
				case "8": cfg.lighting.msaa = 8
				case: fmt.eprintf("[client] unknown --msaa %q (off|2|4|8)\n", args[i+1])
				}
				i += 1
			}
		case "--tonemap":
			if i + 1 < len(args) { cfg.lighting.tonemap = args[i+1] != "off"; i += 1 }
		case "--exposure": cfg.cli_graphics += {.Exposure}
			if i + 1 < len(args) { cfg.lighting.exposure, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--temperature": cfg.cli_graphics += {.Temperature}
			if i + 1 < len(args) { cfg.lighting.temperature, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--height-fog": cfg.cli_graphics += {.Height_Fog}
			if i + 1 < len(args) { cfg.lighting.height_fog, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--bloom": cfg.cli_graphics += {.Bloom}
			if i + 1 < len(args) {
				if args[i+1] == "off" { cfg.lighting.bloom = 0 } else if args[i+1] == "on" { cfg.lighting.bloom = 0.30 } else { cfg.lighting.bloom, _ = strconv.parse_f32(args[i+1]) }
				i += 1
			}
		case "--cascades":
			if i + 1 < len(args) { cfg.lighting.cascades = args[i+1] != "off"; i += 1 }
		case "--reflections": cfg.cli_graphics += {.Reflections}
			if i + 1 < len(args) {
				if args[i+1] == "off" { cfg.lighting.reflections = 0 } else if args[i+1] == "on" { cfg.lighting.reflections = 0.45 } else { cfg.lighting.reflections, _ = strconv.parse_f32(args[i+1]) }
				i += 1
			}
		case "--dyn-refl": cfg.cli_graphics += {.Dyn_Refl}
			if i + 1 < len(args) {
				switch args[i+1] {
				case "on": cfg.lighting.dyn_refl = true
				case "off": cfg.lighting.dyn_refl = false
				case: fmt.eprintf("[client] unknown --dyn-refl %q (on|off), keeping %s\n", args[i+1], cfg.lighting.dyn_refl ? "on" : "off")
				}
				i += 1
			}
		case "--dyn-refl-face": cfg.cli_graphics += {.Dyn_Refl_Face}
			if i + 1 < len(args) {
				if v, vok := strconv.parse_int(args[i+1]); vok {
					cfg.lighting.dyn_refl_face = clamp(v, 64, 512)
				} else {
					fmt.eprintf("[client] invalid --dyn-refl-face %q, keeping %d\n", args[i+1], cfg.lighting.dyn_refl_face)
				}
				i += 1
			}
		case "--dyn-refl-rate": cfg.cli_graphics += {.Dyn_Refl_Rate}
			if i + 1 < len(args) {
				if v, vok := strconv.parse_f32(args[i+1]); vok {
					cfg.lighting.dyn_refl_rate = clamp(v, 0.125, 4)
				} else {
					fmt.eprintf("[client] invalid --dyn-refl-rate %q, keeping %.2f\n", args[i+1], cfg.lighting.dyn_refl_rate)
				}
				i += 1
			}
		case "--dyn-refl-dist": cfg.cli_graphics += {.Dyn_Refl_Dist}
			if i + 1 < len(args) {
				if v, vok := strconv.parse_f32(args[i+1]); vok {
					cfg.lighting.dyn_refl_dist = clamp(v, 100, 2000)
				} else {
					fmt.eprintf("[client] invalid --dyn-refl-dist %q, keeping %.0f\n", args[i+1], cfg.lighting.dyn_refl_dist)
				}
				i += 1
			}
		case "--dyn-refl-exposure": cfg.cli_graphics += {.Dyn_Refl_Exposure}
			if i + 1 < len(args) {
				if v, vok := strconv.parse_f32(args[i+1]); vok {
					cfg.lighting.dyn_refl_exposure = clamp(v, 0.25, 4)
				} else {
					fmt.eprintf("[client] invalid --dyn-refl-exposure %q, keeping %.2f\n", args[i+1], cfg.lighting.dyn_refl_exposure)
				}
				i += 1
			}
		case "--sky-saturation": cfg.cli_graphics += {.Sky_Saturation}
			if i + 1 < len(args) { cfg.lighting.sky_saturation, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--blob-shadow":
			if i + 1 < len(args) { cfg.lighting.blob_shadow = args[i+1] != "off"; i += 1 }
		case "--shadow-strength": cfg.cli_graphics += {.Shadow_Strength}
			if i + 1 < len(args) { cfg.lighting.shadow_strength, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--material-grade": cfg.cli_graphics += {.Material_Grade}
			if i + 1 < len(args) {
				if args[i+1] == "off" { cfg.lighting.material_grade = 0 } else if args[i+1] == "on" { cfg.lighting.material_grade = 1 } else { cfg.lighting.material_grade, _ = strconv.parse_f32(args[i+1]) }
				i += 1
			}
		case "--weather":
			if i + 1 < len(args) {
				if v, ok := scene_weather_canonical(args[i+1]); ok {
					cfg.lighting.weather = v
				} else {
					fmt.eprintf("[client] unknown --weather %q (clear|overcast|fog), keeping %s\n",
						args[i+1], cfg.lighting.weather)
				}
				i += 1
			}
		case "--camera":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "far", "chase": camera_set_mode(&cfg, .Far)
				case "hood":         camera_set_mode(&cfg, .Hood)
				case "bumper":       camera_set_mode(&cfg, .Bumper)
				case "topdown":      camera_set_mode(&cfg, .Topdown)
				case:                camera_set_mode(&cfg, .Close)
				}
				i += 1
			}
		case "--time":
			if i + 1 < len(args) {
				if args[i+1] == "night" || args[i+1] == "morning" {
					fmt.eprintf("[client] --time %s disabled this release, using day\n",
						args[i+1])
				}
				if v, ok := scene_time_canonical(args[i+1]); ok {
					cfg.lighting.preset = v
				} else {
					fmt.eprintf("[client] unknown --time %q (day|dusk), keeping %q\n",
						args[i+1], cfg.lighting.preset)
				}
				i += 1
			}
		case "--touch-ui": cfg.cli_graphics += {.Touch_UI}
			if i + 1 < len(args) {
				cfg.lighting.touch_ui = args[i+1] == "off" ? 0 :
					args[i+1] == "auto" ? 2 : 1
				i += 1
			}
		case "--touch-scale": cfg.cli_graphics += {.Touch_Scale}
			if i + 1 < len(args) { cfg.lighting.touch_scale, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--touch-alpha": cfg.cli_graphics += {.Touch_Alpha}
			if i + 1 < len(args) { cfg.lighting.touch_alpha, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--render-scale": cfg.cli_graphics += {.Render_Scale}
			if i + 1 < len(args) {
				v, vok := strconv.parse_f32(args[i+1])
				if vok && v >= 0.5 && v <= 1 { cfg.lighting.render_scale = v } else {
					fmt.eprintf("[client] invalid --render-scale %q (want 0.5..1), using %.2f\n", args[i+1], cfg.lighting.render_scale)
				}
				i += 1
			}
		case "--touch-hold":
			cfg.lighting.touch_ui = 1; cfg.cli_graphics += {.Touch_UI}
			if i + 1 < len(args) { cfg.touch_hold = args[i+1]; i += 1 }
		case "--touch-tap":
			cfg.lighting.touch_ui = 1; cfg.cli_graphics += {.Touch_UI}
			if i + 1 < len(args) { cfg.touch_tap = args[i+1]; i += 1 }
		case "--touch-hover":
			cfg.lighting.touch_ui = 1; cfg.cli_graphics += {.Touch_UI}
			if i + 1 < len(args) { cfg.touch_hover = args[i+1]; i += 1 }
		case "--preset":
			if i + 1 < len(args) {
				if !preset_apply_cli(&cfg, args[i+1]) {
					fmt.eprintf("[client] unknown --preset %q (low|medium|high|ultra)\n", args[i+1])
				}
				i += 1
			}
		case "--dynamic-res":
			if i + 1 < len(args) {
				cfg.dyn_res = args[i+1] == "on"
				cfg.dyn_explicit = true
				i += 1
			}
		case "--dyn-target-ms":
			if i + 1 < len(args) {
				if v, vok := strconv.parse_f32(args[i+1]); vok && v >= 8 && v <= 100 {
					cfg.dyn_target_ms = v
				} else {
					fmt.eprintf("[client] invalid --dyn-target-ms %q (want 8..100)\n", args[i+1])
				}
				i += 1
			}
		case "--scene":
			if i + 1 < len(args) {
				cfg.use_scene = args[i+1] != "off"
				cfg.scene_both = args[i+1] == "both"
				i += 1
			}
		}
	}
	if cfg.acceptance != "" {
		// Resident acceptance: deterministic autopilot to the
		// freeze frame, hot channels live, no frame limit.
		cfg.autopilot = true
		cfg.hot_reload = true
		cfg.frames_limit = -1
	}
	if cfg.bench {
		cfg.autopilot = true
		perf.enabled = true
		perf.warmup = 60
		if cfg.frames_limit < 0 { cfg.frames_limit = 300 }
	}
	// Normal launch opens on the main menu; automation paths skip it
	// unless an explicit menu flag (--menu, --menu-script, ...) was given.
	if !menu_explicit {
		if cfg.autopilot || cfg.bench || cfg.screenshot != "" ||
		   cfg.record_dir != "" || cfg.acceptance != "" ||
		   cfg.backend_test || cfg.list_only || cfg.topdown ||
		   cfg.touch_hold != "" {
			cfg.show_menu = false
		}
	}
	return cfg
}

// ---- alpha2 Phase3 scene presets (time x weather) ----
// Canonical values stored in Lighting.preset / .weather and
// persisted verbatim by settings_save: preset "" (track) |
// morning | noon | dusk | night; weather clear | overcast | fog.
// "day" is an alias for noon (plan wording DAY/DUSK/NIGHT,
// CLEAR/OVERCAST/FOG). Day/dusk/overcast parameter tables live in
// lighting_apply_track (lighting.odin); night/fog are applied as
// an overlay in main after every lighting_apply_track +
// session_load, because lighting.odin has no night/fog branch yet
// (coordination: fold scene_apply_overlay into lighting_apply_track
// when the lighting line next touches that file, then delete the
// main-side re-apply + extra env rebake).
scene_time_canonical :: proc(s: string) -> (string, bool) {
	switch s {
	case "dusk": return "dusk", true
	case "", "track", "day", "noon", "morning", "night":
		return "", true // DAY (night/morning disabled -> fallback)
	}
	return "", false
}

scene_weather_canonical :: proc(s: string) -> (string, bool) {
	switch s {
	case "", "clear": return "clear", true
	case "overcast", "fog": return s, true
	}
	return "", false
}

// Graphics fields the night/fog overlay owns; main adds these to
// the graphics.cfg skip set so the cfg file cannot stomp the
// scene preset at startup. Explicit CLI flags still win:
// scene_apply_overlay receives cfg.cli_graphics and leaves those
// fields alone.
scene_overlay_fields :: proc(l: ^Lighting) -> bit_set[Graphics_Field] {
	if l.preset != "night" && l.weather != "fog" { return {} }
	return {.Exposure, .Temperature, .Height_Fog, .Bloom,
		.Shadow_Strength, .Sky_Saturation, .Taillight_Glow,
		.Env_IBL, .Road_Reflection, .Cloud_Cover, .Cloud_Opacity,
		.Material_Grade, .Scene_Specular}
}

// Night / fog parameter table over the existing Lighting fields
// (no new uniforms). Headlight cone: NOT supported by the current
// shaders (no headlight uniform/pass in client*.frag; only the
// taillight glow sprite + red emissive heuristic), so night boosts
// taillight_glow and relies on moonlight ambient; a cone needs a
// shader-side uniform (car pos/yaw + cone falloff on road) from
// the shader line. Fog raises road_reflection (wet sheen).
scene_apply_overlay :: proc(l: ^Lighting, cli_skip: bit_set[Graphics_Field]) {
	set :: proc(cli_skip: bit_set[Graphics_Field], f: Graphics_Field,
			dst: ^f32, v: f32) {
		if f not_in cli_skip { dst^ = v }
	}
	if l.preset == "night" {
		l.sun_dir = norm3({-0.35, -0.45, 0.82}) // moonlight
		l.sun_color = {0.06, 0.08, 0.14}
		l.ambient = {0.030, 0.035, 0.060}
		l.fog_color = {0.030, 0.045, 0.090}
		l.sky_horizon = {0.060, 0.085, 0.160}
		l.sky_zenith = {0.008, 0.016, 0.050}
		l.fog_start, l.fog_end = 240, 1700
		set(cli_skip, .Shadow_Strength, &l.shadow_strength, 0.35)
		set(cli_skip, .Exposure, &l.exposure, 0.90)
		set(cli_skip, .Temperature, &l.temperature, -0.35)
		set(cli_skip, .Bloom, &l.bloom, 0.25)
		set(cli_skip, .Sky_Saturation, &l.sky_saturation, 1.0)
		set(cli_skip, .Cloud_Cover, &l.cloud_cover, 0.15)
		set(cli_skip, .Cloud_Opacity, &l.cloud_opacity, 0.25)
		set(cli_skip, .Taillight_Glow, &l.taillight_glow, 1.8)
		set(cli_skip, .Env_IBL, &l.env_ibl, 0.08)
		set(cli_skip, .Road_Reflection, &l.road_reflection, 0.35)
		set(cli_skip, .Material_Grade, &l.material_grade, 0.35)
		set(cli_skip, .Scene_Specular, &l.scene_specular, 0.3)
	}
	if l.weather == "fog" {
		if l.preset == "night" {
			l.sun_color = {0.05, 0.06, 0.10}
			l.ambient = {0.07, 0.08, 0.11}
			l.fog_color = {0.050, 0.060, 0.090}
			l.sky_horizon = l.fog_color
			l.sky_zenith = {0.030, 0.040, 0.070}
		} else {
			l.sun_color = {0.42, 0.44, 0.45}
			l.ambient = {0.36, 0.38, 0.38}
			l.fog_color = {0.62, 0.66, 0.68}
			l.sky_horizon = {0.70, 0.73, 0.74}
			l.sky_zenith = {0.52, 0.57, 0.62}
			set(cli_skip, .Exposure, &l.exposure, 0.92)
			set(cli_skip, .Temperature, &l.temperature, -0.10)
		}
		l.fog_start, l.fog_end = 40, 520
		set(cli_skip, .Height_Fog, &l.height_fog, 0.9)
		set(cli_skip, .Shadow_Strength, &l.shadow_strength, 0.45)
		set(cli_skip, .Bloom, &l.bloom, 0.10)
		set(cli_skip, .Cloud_Cover, &l.cloud_cover, 0.85)
		set(cli_skip, .Cloud_Opacity, &l.cloud_opacity, 0.95)
		set(cli_skip, .Env_IBL, &l.env_ibl, 0.35)
		set(cli_skip, .Road_Reflection, &l.road_reflection, 0.9) // fog wet sheen, GT4-muted
	}
}

// ---- alpha2 Phase5 quality preset CLI/settings + dynamic res ----
// The preset bundle itself is menu.odin QUALITY_PRESETS (LOW SPEC
// render_scale 0.5/MSAA off/aniso off/low shadows/reflections+
// bloom+contact AO off/720p window; MEDIUM/HIGH/ULTRA above it).
// --preset reuses quality_preset_apply so menu and CLI can never
// drift. Persistence: settings_save writes the component fields
// (shadows/msaa/aniso/render_scale/reflections/bloom/contact_ao/
// res), so the preset re-derives via quality_preset_index on the
// next load; settings_save also writes preset= (when non-CUSTOM),
// dynamic_res=/dyn_target_ms= and preserves unknown keys.
preset_apply_cli :: proc(cfg: ^Client_Config, name: string) -> bool {
	idx := -1
	switch name {
	case "low", "low-spec", "lowspec": idx = 0
	case "medium": idx = 1
	case "high": idx = 2
	case "ultra": idx = 3
	}
	if idx < 0 { return false }
	quality_preset_apply(cfg, idx)
	// Bundle fields beat graphics.cfg + settings render_scale.
	cfg.cli_graphics += {.Render_Scale, .Reflections, .Bloom}
	cfg.render_scale_from_settings = false
	if idx == 0 && !cfg.dyn_explicit { cfg.dyn_res = true }
	fmt.printf("[client] preset %s (render_scale %.2f, dyn_res %s)\n",
		QUALITY_PRESETS[idx].name, cfg.lighting.render_scale,
		cfg.dyn_res ? "on" : "off")
	return true
}

// settings.cfg keys menu.odin does not know yet: preset=,
// dynamic_res=on|off, dyn_target_ms=. Applied after settings_load
// (so preset bundle beats component keys) and before CLI flags.
settings_scene_extras :: proc(cfg: ^Client_Config) {
	data, err := os.read_entire_file(SETTINGS_PATH, context.temp_allocator)
	if err != nil { return }
	for line in strings.split_lines(string(data), context.temp_allocator) {
		line := strings.trim_space(line)
		eq := strings.index_byte(line, '=')
		if eq < 0 { continue }
		key := strings.trim_space(line[:eq])
		val := strings.trim_space(line[eq + 1:])
		switch key {
		case "preset":
			if val != "" && !preset_apply_cli(cfg, val) {
				fmt.eprintf("[client] unknown settings preset %q ignored\n", val)
			}
		case "dynamic_res":
			cfg.dyn_res = val == "on"
			cfg.dyn_explicit = true
		case "reflections":
			cfg.cli_graphics += {.Reflections}
		case "road_reflection":
			cfg.cli_graphics += {.Road_Reflection}
		case "blob_alpha":
			cfg.cli_graphics += {.Blob_Alpha}
		case "exposure":
			cfg.cli_graphics += {.Exposure}
		case "saturation":
			cfg.cli_graphics += {.Saturation}
		case "dyn_target_ms":
			if v, vok := strconv.parse_f32(val); vok && v >= 8 && v <= 100 {
				cfg.dyn_target_ms = v
			}
		}
	}
}

// Dynamic resolution state (main loop): frame-time EMA, step
// render_scale by 0.05 within [0.5, base]. UI stays native
// (render_frame reads lighting.render_scale per frame for the 3D
// pass only). Hysteresis + cooldown stop oscillation; stepping
// back up needs much more headroom than stepping down.
Dyn_Res :: struct {
	ema_ms:     f64,
	base_scale: f32,
	frames:     int,
	cooldown:   int,
}

dyn_res_target_ms :: proc(cfg: ^Client_Config) -> f64 {
	if cfg.dyn_target_ms > 0 { return f64(cfg.dyn_target_ms) }
	// Auto: LOW SPEC aims 30fps (plan red line), others 60fps.
	return quality_preset_index(cfg) == 0 ? 33.3 : 16.7
}

// Returns true when render_scale changed (caller logs).
dyn_res_update :: proc(d: ^Dyn_Res, cfg: ^Client_Config,
		frame_ms: f64) -> bool {
	if frame_ms <= 0 || frame_ms > 1000 { return false }
	d.frames += 1
	d.ema_ms = d.ema_ms == 0 ? frame_ms :
		d.ema_ms * 0.92 + frame_ms * 0.08
	if d.frames < 45 { return false } // warmup: load/shader compile
	if d.cooldown > 0 { d.cooldown -= 1; return false }
	target := dyn_res_target_ms(cfg)
	l := &cfg.lighting
	round2 :: proc(v: f32) -> f32 { return f32(int(v * 100 + 0.5)) / 100 }
	if d.ema_ms > target * 1.15 && l.render_scale > 0.5 {
		l.render_scale = round2(max(0.5, l.render_scale - 0.05))
		d.cooldown = 45
		return true
	}
	if d.ema_ms < target * 0.65 && l.render_scale < d.base_scale {
		l.render_scale = round2(min(d.base_scale, l.render_scale + 0.05))
		d.cooldown = 90
		return true
	}
	return false
}
