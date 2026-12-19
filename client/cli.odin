// CLI flag parsing and Phase 11 benchmark instrumentation.
package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import "../rhi"

Client_Config :: struct {
	frames_limit:   int,
	screenshot:     string,
	topdown:        bool,
	autopilot:      bool,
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
	game_lib_path:  string,
	acceptance:     string, // --acceptance cmdfile (resident mode)
	accept_freeze:  int, // autopilot frames before freezing
	touch_hold:     string, // --touch-hold gas,left (scripted fingers)
	touch_tap:      string, // --touch-tap x,y normalized (menu test)
	touch_hover:    string, // --touch-hover x,y normalized (menu test)
	touch_from_settings: bool, // settings.cfg touch_ui beats graphics.cfg
	render_scale_from_settings: bool, // settings.cfg render_scale beats graphics.cfg
	menu_theme:     int, // 0 XMB (default) 1 RGUI 2 Metro
	lighting:       Lighting,
}

// Phase 11 benchmark instrumentation (backend only).
Perf :: struct {
	enabled: bool,
	warmup: int,
	frame_ms: [dynamic]f64,
	phys_ms, shadow_ms, main_ms, hud_ms, present_ms: f64,
	draws, shadow_draws, tris: int,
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
	fmt.printf("BENCH track=%s backend=%s frames=%d warmup=%d frame_mean=%.2f frame_p95=%.2f phys=%.2f shadow=%.2f main=%.2f hud=%.2f present=%.2f draws=%.1f shadow_draws=%.1f tris=%.0f load_ms=%d\n",
		track_id, rhi.backend_name(backend), p.samples, p.warmup,
		sum / n, sorted[min(len(sorted) - 1, int(0.95 * f64(len(sorted))))],
		p.phys_ms / n, p.shadow_ms / n, p.main_ms / n, p.hud_ms / n,
		p.present_ms / n, f64(p.draws) / n, f64(p.shadow_draws) / n,
		f64(p.tris) / n, p.load_ms)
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
		track_key      = "jarama",
		car_key        = "sc-cavallo-360",
		backend        = .OpenGL46,
		win_w          = 960,
		win_h          = 540,
		physics_thread = true,
		game_lib_path  = "build/game.so",
		graphics_cfg   = "graphics.cfg",
		accept_freeze  = 60,
		// 0.1.1: close GT4 chase framing is the default (user kept
		// the frontend-close composition); --camera far restores 8.5m.
		camera_close   = true,
		lighting       = lighting_defaults(),
	}
	settings_load(&cfg) // file first, CLI flags below override
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--frames":
			if i + 1 < len(args) { cfg.frames_limit, _ = strconv.parse_int(args[i+1]); i += 1 }
		case "--screenshot":
			if i + 1 < len(args) { cfg.screenshot = args[i+1]; i += 1 }
		case "--topdown": cfg.topdown = true
		case "--autopilot": cfg.autopilot = true
		case "--menu": cfg.show_menu = true
		case "--menu-page":
			cfg.show_menu = true
			if i + 1 < len(args) { cfg.menu_page = args[i+1]; i += 1 }
		case "--menu-script":
			cfg.show_menu = true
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
				if args[i+1] == "off" { cfg.lighting.bloom = 0 } else if args[i+1] == "on" { cfg.lighting.bloom = 0.55 } else { cfg.lighting.bloom, _ = strconv.parse_f32(args[i+1]) }
				i += 1
			}
		case "--cascades":
			if i + 1 < len(args) { cfg.lighting.cascades = args[i+1] != "off"; i += 1 }
		case "--reflections": cfg.cli_graphics += {.Reflections}
			if i + 1 < len(args) {
				if args[i+1] == "off" { cfg.lighting.reflections = 0 } else if args[i+1] == "on" { cfg.lighting.reflections = 0.7 } else { cfg.lighting.reflections, _ = strconv.parse_f32(args[i+1]) }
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
				if args[i+1] == "overcast" || args[i+1] == "clear" { cfg.lighting.weather = args[i+1] } else { fmt.eprintf("[client] unknown --weather %q (clear|overcast)\n", args[i+1]) }
				i += 1
			}
		case "--camera":
			if i + 1 < len(args) { cfg.camera_close = args[i+1] != "far" && args[i+1] != "chase"; i += 1 }
		case "--time":
			if i + 1 < len(args) { cfg.lighting.preset = args[i+1]; i += 1 }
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
		cfg.show_menu = false
		cfg.frames_limit = -1
	}
	if cfg.bench {
		cfg.autopilot = true
		perf.enabled = true
		perf.warmup = 60
		if cfg.frames_limit < 0 { cfg.frames_limit = 300 }
	}
	return cfg
}
