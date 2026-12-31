// Client entry: SDL3 window + RHI backend (OpenGL 4.6 default, Vulkan,
// D3D11 on Windows). Content (tracks/cars) comes from the catalog scan
// (data/ full set + base assets); the menu lists everything installed and
// Enter loads the selection for real. B toggles GL <-> Vulkan at runtime.
//
// Usage: client [--menu] [--track <id|name|path.xml>] [--car <id|name|path.xml>]
//               [--backend gl|vulkan|d3d11] [--autopilot] [--frames N]
//               [--screenshot out.ppm] [--topdown]
//               [--scene on|off]  official ACC scene vs procedural ribbon (T toggles)
//               [--lighting on|off] [--shadows on|off|low|high]
//               [--sun az,el] [--time day|dusk] (night disabled this release)
//               [--weather clear|overcast|fog]  (L toggles lighting;
//                               time/weather persist in settings.cfg)
//               [--res WxH]  windowed size (default 960x540)
//               [--fullscreen]  start fullscreen (F11 toggles at runtime)
//               [--backend-test]  scripted switch+resize+fullscreen check
//               [--bench]  autopilot benchmark: per-phase frame stats
//               [--physics-thread on|off]  500Hz physics thread (default on)
//               [--hot-reload|--dev]  hot reload game.so + graphics.cfg
//                               + shaders (default off)
//               [--graphics-cfg path]  tuning cfg (default graphics.cfg)
//               [--hot-reload]  load driving logic from build/game.so and
//                               reload it on change (default off)
//               [--game-lib path]  game library path (default build/game.so)
//               [--touch-ui on|off|auto]  virtual touch buttons (default auto)
//               [--touch-hold gas,left] [--touch-tap x,y] [--touch-hover x,y]
//                               scripted touch injection (acceptance)
//               [--render-scale 0.5..1]  3D resolution scale, UI native
//               [--preset low|medium|high|ultra]  quality bundle
//                               (low = LOW SPEC 720p + dynamic res)
//               [--dynamic-res on|off] [--dyn-target-ms 8..100]
//                               frame-time EMA steps render_scale
//               [--list]   (print catalog and exit)
package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import sdl "vendor:sdl3"
import "../content"
import "../race"
import "../rhi"
import "../sim"

Loading_Ctx :: struct { app: ^App_State, title: string }

// Presents staged loading frames on the main thread instead of a black screen;
// loading_draw failures are silently ignored.
loading_progress :: proc(user: rawptr, stage: string, frac: f32) {
	ctx := (^Loading_Ctx)(user)
	app := ctx.app
	pw, ph: c.int
	if sdl.GetWindowSizeInPixels(app.rend.window, &pw, &ph) && pw > 0 && ph > 0 {
		app.win_w, app.win_h = int(pw), int(ph)
	}
	diag_log("loading %.0f%% %s", frac * 100, stage)
	text := stage
	if ctx.title != "" { text = fmt.tprintf("%s - %s", ctx.title, stage) }
	loading_draw(&app.rend.dev, &app.rend.pipe, app.rend.prog, &app.menu,
		app.win_w, app.win_h, text, frac)
}

make_loading_ctx :: proc(app: ^App_State, track_idx, car_idx: int) -> Loading_Ctx {
	title := fmt.tprintf("%s + %s", app.cat.tracks[track_idx].name, app.cat.cars[car_idx].name)
	if len(title) > 26 { title = title[:26] }
	return Loading_Ctx{app = app, title = title}
}

open_pause :: proc(app: ^App_State) {
	app.pause_open = true
	app.paused = true
	app.pause_cursor = 0
	app.menu.dirty = true
}

apply_pause_action :: proc(app: ^App_State, action: Pause_Action) {
	if action != .None { fmt.printf("[pause] action %v\n", action) }
	switch action {
	case .None:
	case .Resume:
		app.pause_open = false
		app.paused = false
		app.accum = 0
	case .Restart:
		if app.cfg.physics_thread { phys_thread_request(&app.pt, 0, true) } else { session_reset(&app.sess) }
		app.pause_open = false
		app.paused = false
		app.accum = 0
	case .Settings:
		app.pause_open = false
		app.show_menu = true
		app.menu.page = .Settings
		app.paused = true
		app.menu.dirty = true
	case .Quit_To_Menu:
		app.pause_open = false
		app.show_menu = true
		app.menu.page = .Home
		app.paused = true
		app.menu.dirty = true
	}
}


main :: proc() {
	app: App_State
	diag_log("main entry")
	app.cfg = parse_args(os.args)
	diag_log("parse_args done: backend=%v shadows=%d msaa=%d aniso=%.1f preset=%q render_scale=%.2f",
		app.cfg.backend, app.cfg.lighting.shadow_size, app.cfg.lighting.msaa,
		app.cfg.lighting.aniso, app.cfg.lighting.preset, app.cfg.lighting.render_scale)
	app.cat = content.scan()
	defer content.destroy(app.cat)
	fmt.printf("[client] catalog: %d tracks, %d cars\n", len(app.cat.tracks), len(app.cat.cars))
	diag_log("catalog: %d tracks %d cars sel_track_key=%q sel_car_key=%q",
		len(app.cat.tracks), len(app.cat.cars), app.cfg.track_key, app.cfg.car_key)
	if app.cfg.list_only {
		for t in app.cat.tracks { fmt.printf("track %-12s %-28s %s\n", t.category, t.id, t.name) }
		for c in app.cat.cars { fmt.printf("car   %-14s %-28s %s\n", c.category, c.id, c.name) }
		return
	}
	if len(app.cat.tracks) == 0 || len(app.cat.cars) == 0 {
		fmt.eprintln("[client] no content found; run tools/fetch_content.py")
		os.exit(1)
	}
	app.sel_track = index_of_track(app.cat, app.cfg.track_key)
	app.sel_car = index_of_car(app.cat, app.cfg.car_key)
	if app.sel_track < 0 {
		fmt.eprintf("[client] unknown track %q, using %s\n", app.cfg.track_key, app.cat.tracks[0].id)
		app.sel_track = 0
	}
	if app.sel_car < 0 {
		fmt.eprintf("[client] unknown car %q, using %s\n", app.cfg.car_key, app.cat.cars[0].id)
		app.sel_car = 0
	}

	diag_log("SDL_Init VIDEO...")
	if !sdl.Init(sdl.INIT_VIDEO) {
		fmt.eprintf("SDL_Init failed: %s\n", sdl.GetError())
		os.exit(1)
	}
	defer sdl.Quit()

	app.win_w, app.win_h = app.cfg.win_w, app.cfg.win_h
	app.windowed_w, app.windowed_h = app.win_w, app.win_h
	app.fullscreen = app.cfg.fullscreen
	app.backend = app.cfg.backend
	diag_log("SDL_Init ok, create_renderer %v %dx%d fullscreen=%v",
		app.backend, app.win_w, app.win_h, app.fullscreen)
	rend_ok: bool
	app.rend, rend_ok = create_renderer(app.backend, app.win_w, app.win_h, app.fullscreen, app.cfg.lighting.aniso, app.cfg.lighting.msaa)
	diag_log("create_renderer ok=%v", rend_ok)
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if !rend_ok {
			diag_log("FATAL: Vulkan renderer failed on Android; GL fallback disabled (no desktop GL 4.6). SDL error: %s", sdl.GetError())
			os.exit(1)
		}
	}
	if !rend_ok && app.backend != .OpenGL46 {
		fmt.eprintf("[client] backend %s unavailable, falling back to gl\n",
			rhi.backend_name(app.backend))
		app.backend = .OpenGL46
		app.rend, rend_ok = create_renderer(app.backend, app.win_w, app.win_h, app.fullscreen, app.cfg.lighting.aniso, app.cfg.lighting.msaa)
	}
	if !rend_ok { os.exit(1) }

	load_ctx := make_loading_ctx(&app, app.sel_track, app.sel_car)
	loading_progress(&load_ctx, "LOADING...", 0.05)

	_ = sdl.InitSubSystem(sdl.INIT_GAMEPAD)
	app.pad_cfg = pad_config_load()
	app.gamepad = pad_open_first()
	app.pad_kind = pad_kind_of(app.gamepad)
	if app.gamepad != nil {
		fmt.printf("[client] gamepad: %s [%s]\n",
			sdl.GetGamepadName(app.gamepad), pad_kind_name(app.pad_kind))
		pad_set_display(app.pad_kind, string(sdl.GetGamepadName(app.gamepad)))
	} else {
		pad_set_display(.None, "")
	}
	defer if app.gamepad != nil { sdl.CloseGamepad(app.gamepad) }
	defer delete(pad_display)
	defer delete(perf.frame_ms)

	load_t0 := sdl.GetTicks()
	diag_log("session_load start: track=%s car=%s",
		app.cat.tracks[app.sel_track].id, app.cat.cars[app.sel_car].id)
	if !session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.sel_track], &app.cat.cars[app.sel_car], &app.cfg.lighting, loading_progress, &load_ctx) {
		os.exit(1)
	}
	diag_log("session_load ok in %d ms", sdl.GetTicks() - load_t0)
	app.loaded_track, app.loaded_car = app.sel_track, app.sel_car
	free_all(context.temp_allocator)

	perf.load_ms = sdl.GetTicks() - load_t0
	// Alpha 1.0.3: graphics.cfg applies at startup always (touch_ui /
	// render_scale must work without --dev); live mtime polling
	// stays a --hot-reload/--dev behaviour.
	skip_graphics := app.cfg.cli_graphics
	if app.cfg.touch_from_settings { skip_graphics += {.Touch_UI} }
	if app.cfg.render_scale_from_settings { skip_graphics += {.Render_Scale} }
	// alpha2 Phase3: night/fog overlay fields beat graphics.cfg
	// (explicit CLI flags still win inside the overlay).
	skip_graphics += scene_overlay_fields(&app.cfg.lighting)
	graphics_watcher_init(&app.gw, app.cfg.graphics_cfg, &app.cfg.lighting, skip_graphics)
	// session_load already ran lighting_apply_track + env bake;
	// layer night/fog on top and rebake so reflections match.
	loading_progress(&load_ctx, "BAKING LIGHTING...", 0.98)
	app_apply_scene_env(&app)
	fmt.printf("[client] scene time=%s weather=%s\n",
		app.applied_preset == "" ? "track" : app.applied_preset, app.applied_weather)
	// alpha2 Phase5 dynamic resolution (base = starting scale;
	// steps down under frame-time pressure, UI stays native).
	app.dyn = Dyn_Res{base_scale = app.cfg.lighting.render_scale}
	if app.cfg.dyn_res {
		fmt.printf("[client] dynamic-res on, target %.1f ms, base scale %.2f\n",
			dyn_res_target_ms(&app.cfg), app.dyn.base_scale)
	}
	if !app.cfg.hot_reload { app.gw.enabled = false }
	if app.cfg.hot_reload {
		shader_watcher_init(&app.sw, app.backend)
	}
	defer graphics_watcher_shutdown(&app.gw)
	if app.cfg.hot_reload {
		if !hotreload_init(&app.hr, app.cfg.game_lib_path) { os.exit(1) }
	}
	defer hotreload_shutdown(&app.hr)
	if app.cfg.acceptance != "" { acceptance_init(&app.accept, app.cfg.acceptance) }
	defer acceptance_shutdown(&app.accept)
	app.accept_busy = false // a batch is being served (for .done)
	if app.cfg.physics_thread { phys_thread_start(&app.pt, &app.sess) }
	defer phys_thread_stop(&app.pt)
	app.show_menu = app.cfg.show_menu
	app.use_scene = app.cfg.use_scene
	app.paused = app.show_menu
	diag_log("graphics watcher + env rebake done, menu_init...")
	menu_init(&app.menu, app.cat, app.sel_track, app.sel_car)
	diag_log("menu_init ok, entering main loop")
	switch app.cfg.menu_page {
	case "tracks": app.menu.page = .Tracks
	case "cars": app.menu.page = .Cars
	case "settings": app.menu.page = .Settings
	}
	content_dl_set_catalog(len(app.cat.tracks), len(app.cat.cars))
	defer content_dl_shutdown()
	if app.cfg.content_dl_demo >= 0 {
		content_dl_demo(app.cfg.content_dl_demo)
		app.menu.settings_cursor = 17
	} else if app.cfg.content_download {
		app.menu.settings_cursor = 17
		content_dl_start()
	}
	defer delete(app.script_keys)
	if app.cfg.menu_script != "" {
		for tok in strings_split(app.cfg.menu_script) {
			switch tok {
			case "up": append(&app.script_keys, sdl.K_UP)
			case "down": append(&app.script_keys, sdl.K_DOWN)
			case "left": append(&app.script_keys, sdl.K_LEFT)
			case "right": append(&app.script_keys, sdl.K_RIGHT)
			case "enter": append(&app.script_keys, sdl.K_RETURN)
			case "esc": append(&app.script_keys, sdl.K_ESCAPE)
			case "p": append(&app.script_keys, sdl.K_P)
			case "m": append(&app.script_keys, sdl.K_M)
			case "tab": append(&app.script_keys, sdl.K_TAB)
			case "pgdn": append(&app.script_keys, sdl.K_PAGEDOWN)
			case "pgup": append(&app.script_keys, sdl.K_PAGEUP)
			}
		}
	}
	app.touch_seen_finger = false // alpha 1.0.4 auto mode latch
	app.win_pts_w, app.win_pts_h = app.win_w, app.win_h // window size in points (mouse coords)
	app.frame_ms_total = 0.0
	app.fps_ema = 0.0 // alpha 1.0.2 dashboard FPS (real frame rate)
	app.delta_val = 0.0
	app.delta_ok = false
	app.accum = 0.0
	app.last_ticks = sdl.GetTicks()
	app.frame = 0
	app.running = true
	for app.running {
		menu_action := app_poll_events(&app)
		app_apply_scripted_input(&app, &menu_action)
		if app.show_menu || app.pause_open { touch_reset(&app.touch) }
		app_poll_gamepad(&app, &menu_action)
		if content_dl_poll() { app_rescan_catalog(&app) }
		app.sel_track, app.sel_car = app.menu.sel_track, app.menu.sel_car
		app_handle_menu_action(&app, menu_action)
		if !app.running { break }
		if app.cfg.backend_test {
			run_backend_test_step(app.frame, &app.rend, &app.sess, &app.pt, app.cat, app.loaded_track, app.loaded_car,
				app.cfg.physics_thread, &app.windowed_w, &app.windowed_h, &app.fullscreen, &app.cfg.lighting, &app.running)
		}
		if !app.running { break }
		{
			pw, ph: c.int
			// Keep the saved windowed size in sync with manual resizes
			// so F11/backend-switch restore what the user last had.
			if sdl.GetWindowSize(app.rend.window, &pw, &ph) && pw > 0 && ph > 0 {
				app.win_pts_w, app.win_pts_h = int(pw), int(ph)
				if !app.fullscreen { app.windowed_w, app.windowed_h = int(pw), int(ph) }
			}
			if sdl.GetWindowSizeInPixels(app.rend.window, &pw, &ph) && pw > 0 && ph > 0 {
				app.win_w, app.win_h = int(pw), int(ph)
			}
		}
		graphics_watcher_poll(&app.gw, &app.cfg.lighting, app.cfg.cli_graphics)
		shader_watcher_poll(&app.sw, &app.rend)
		accept_shot := ""
		if app.accept.enabled {
			if !app.accept.frozen && app.frame >= app.cfg.accept_freeze {
				app.paused = true
				acceptance_mark_frozen(&app.accept, app.frame)
			}
			shot, quit := acceptance_serve(&app.accept, &app.rend.dev, &app.sess, &app.cfg, &app.gw)
			if quit { app.running = false; break }
			accept_shot = shot
			if accept_shot != "" { app.accept_busy = true }
			if app.accept_busy && len(app.accept.queue) == 0 && accept_shot == "" {
				acceptance_publish_done(&app.accept)
				app.accept_busy = false
			}
			if app.accept.frozen && accept_shot == "" && len(app.accept.queue) == 0 {
				// Idle: pause rendering, just listen (50ms poll).
				sdl.Delay(50)
				app.last_ticks = sdl.GetTicks()
				free_all(context.temp_allocator)
				continue
			}
		}
		// alpha2 Phase3: scene preset changed under us (acceptance
		// time/weather, session reload sentinel) -> overlay + rebake.
		if app.cfg.lighting.preset != app.applied_preset ||
		   app.cfg.lighting.weather != app.applied_weather {
			app_apply_scene_env(&app)
			fmt.printf("[client] scene time=%s weather=%s\n",
				app.applied_preset == "" ? "track" : app.applied_preset,
				app.applied_weather)
		}
		hotreload_poll(&app.hr)
		tuning := hotreload_tuning(&app.hr)
		if app.cfg.hot_reload {
			if app.cfg.physics_thread {
				phys_thread_set_tuning(&app.pt, tuning)
			} else {
				app.sess.driver.tuning = tuning
			}
		}
		frame_start := sdl.GetTicks()
		timings: Frame_Timings
		timings.t_frame0 = perf_now()
		timings.t_phys0 = timings.t_frame0
		now := frame_start
		dt_frame := f64(now - app.last_ticks) / 1000
		app.last_ticks = now
		if dt_frame > 0.001 && dt_frame < 1 {
			app.fps_ema = app.fps_ema == 0 ? 1 / dt_frame :
				app.fps_ema * 0.95 + (1 / dt_frame) * 0.05
		}
		if app.cfg.autopilot { dt_frame = 1.0 / 30 }
		if dt_frame > 0.1 { dt_frame = 0.1 }

		// Physics: exact step count from the accumulator, executed on
		// the physics thread (or inline with --physics-thread off).
		// Rendering reads the snapshot rst, never the live car.
		rst: sim.Car_State
		rlt: race.Lap_Timer
		rlast_s: f64
		frame_col := 0
		max_susp_v: f64 = 0
		cur_reset_seq: u32 = app.seen_reset_seq
		audio_throttle := 0.0
		app.sess.auto_gear = app.cfg.auto_gear
		if !app.paused {
			app.accum += dt_frame
			n_steps := int(app.accum / sim.DT_500HZ)
			app.accum -= f64(n_steps) * sim.DT_500HZ
			ctrl_tmpl: sim.Control
			if !app.cfg.autopilot {
				ctrl_tmpl = read_manual_control(&app.pad_state, &app.pad_cfg, app.last_speed_ms, dt_frame, &app.kbd_steer)
				if touch_ui_active(app.cfg.lighting.touch_ui, app.touch_seen_finger) {
					touch_update(&app.touch, dt_frame)
					ctrl_tmpl = merge_touch_control(ctrl_tmpl,
						touch_control(&app.touch))
				}
				audio_throttle = ctrl_tmpl.throttle
			} else {
				audio_throttle = 0.8
			}
			if app.cfg.physics_thread {
				posted := phys_thread_post(&app.pt, n_steps, app.cfg.autopilot, ctrl_tmpl)
				// Bench/autopilot: wait for exact catch-up so the
				// rendered frame sequence is deterministic. Live
				// driving reads the latest snapshot (<=1 frame lag).
				snap := phys_thread_snapshot(&app.pt, app.cfg.autopilot ? posted : -1)
				rst = snap.st
				rlt = snap.lt
				rlast_s = snap.last_s
				frame_col = snap.frame_collision
				max_susp_v = snap.max_susp_v
				cur_reset_seq = snap.reset_seq
			} else {
				frame_col, max_susp_v = step_physics_inline(&app.sess, n_steps, app.cfg.autopilot, ctrl_tmpl)
				rst = app.sess.car.st
				rlt = app.sess.lt
				rlast_s = app.sess.binding.last_s
				cur_reset_seq = app.sess.reset_seq
			}
		} else if app.cfg.physics_thread {
			snap := phys_thread_snapshot(&app.pt)
			rst = snap.st
			rlt = snap.lt
			rlast_s = snap.last_s
			cur_reset_seq = snap.reset_seq
		} else {
			rst = app.sess.car.st
			rlt = app.sess.lt
			rlast_s = app.sess.binding.last_s
			cur_reset_seq = app.sess.reset_seq
		}
		if cur_reset_seq != app.seen_reset_seq {
			chase_cam_reset(&app.sess.cam)
			skidmarks_reset(&app.sess.skids)
			app.kbd_steer = 0
			app.seen_reset_seq = cur_reset_seq
		}
		if app.cfg.hot_reload {
			hr_speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
			fmt.printf("[hotreload] frame=%d ver=%d target_speed_scale=%.2f steer_gain=%.2f throttle_gain=%.2f speed_kmh=%.1f pos=%.1f,%.1f time=%.2f\n",
				app.frame, app.hr.version, app.hr.params.target_speed_scale, app.hr.params.steer_gain,
				app.hr.params.throttle_gain, hr_speed_kmh, rst.pos.x, rst.pos.y, rst.time)
		}
		app.last_speed_ms = math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y)
		if app.paused { app.kbd_steer = 0 }
		// Gamepad rumble (no camera shake): low-freq for wall impacts /
		// heavy curb bumps, high-freq for tire slip and rough off-track.
		if app.gamepad != nil {
			low: f32 = 0
			high: f32 = 0
			if !app.paused && !app.show_menu {
				if frame_col != 0 {
					low = max(low, f32(0.85))
					high = max(high, f32(0.60))
				}
				if max_susp_v > 0.35 {
					bump := clamp(f32((max_susp_v - 0.35) / 2.2), 0, 1)
					low = max(low, bump * 0.65)
				}
				for i in 0 ..< 4 {
					w := rst.wheels[i]
					skid := skid_wheel_intensity(&w, app.last_speed_ms)
					high = max(high, skid * 0.55)
					if app.last_speed_ms > 3.0 && w.surface.k_roll_res > 0.025 {
						rough := clamp(f32(app.last_speed_ms / 35.0), 0.15, 0.55)
						high = max(high, rough)
						low = max(low, rough * 0.5)
					}
				}
			}
			if low > 0 || high > 0 {
				_ = sdl.RumbleGamepad(app.gamepad,
					u16(clamp(low, 0, 1) * 65535),
					u16(clamp(high, 0, 1) * 65535), 80)
				app.rumble_active = true
			} else if app.rumble_active {
				_ = sdl.RumbleGamepad(app.gamepad, 0, 0, 0)
				app.rumble_active = false
			}
		}
		timings.t_phys1 = perf_now()

		{
			cur_lap_t := rlt.started ? rst.time - rlt.lap_start : 0
			app.delta_val, app.delta_ok = race.delta_update(&app.delta_trk,
				rlast_s, app.sess.tr.total_length, cur_lap_t,
				rlt.lap, rlt.last_lap, rlt.best_lap)
		}
		rp := Render_Params{
			win_w          = app.win_w,
			win_h          = app.win_h,
			topdown        = app.cfg.topdown,
			camera_mode    = app.cfg.camera_mode,
			use_scene      = app.use_scene,
			scene_both     = app.cfg.scene_both,
			paused         = app.paused && !app.accept.enabled,
			show_menu      = app.show_menu,
			pause_open     = app.pause_open,
			pause_cursor   = app.pause_cursor,
			sel_track      = app.sel_track,
			sel_car        = app.sel_car,
			menu           = &app.menu,
			cfg            = &app.cfg,
			audio_throttle = audio_throttle,
			fps = app.fps_ema,
			delta = app.delta_val,
			delta_valid = app.delta_ok,
			screenshot     = accept_shot != "" ? accept_shot : app.cfg.screenshot,
			record_dir     = app.cfg.record_dir,
			take_shot      = accept_shot != "" ||
				(app.cfg.screenshot != "" && app.frame == app.cfg.frames_limit - 1),
			touch          = &app.touch,
			touch_active   = touch_ui_active(app.cfg.lighting.touch_ui, app.touch_seen_finger),
			frame          = app.frame,
			dt             = f32(dt_frame),
		}
		rhi.diag_hook = proc(msg: string) { diag_log("%s", msg) }
		rhi.diag_enabled = app.frame < 2
		if app.frame == 0 { diag_log("first frame render...") }
		render_frame(&app.rend, &app.sess, app.cat, &app.cfg.lighting, &rst, &rlt, rlast_s, rp, &timings)
		if app.frame == 0 { diag_log("first frame presented OK") }
		if app.frame == 60 { diag_log("frame 60 reached, boot survived") }
		perf_record_frame(&perf, app.frame, timings, &app.sess)
		if app.cfg.dyn_res && !app.paused && !app.show_menu {
			ms := perf_ms(timings.t_frame0, timings.t_present1)
			if dyn_res_update(&app.dyn, &app.cfg, ms) {
				fmt.printf("[client] dynamic-res scale %.2f (ema %.1f ms, target %.1f)\n",
					app.cfg.lighting.render_scale, app.dyn.ema_ms,
					dyn_res_target_ms(&app.cfg))
			}
		}

		app.frame_ms_total += f64(sdl.GetTicks() - frame_start)
		app.frame += 1
		free_all(context.temp_allocator)
		if app.cfg.frames_limit >= 0 && app.frame >= app.cfg.frames_limit { app.running = false }
	}
	perf_print_report(&perf, app.cat.tracks[app.loaded_track].id, app.rend.backend)
	fmt.printf("[client] rendered %d frames on %s, avg frame %.2f ms, scene draws %d, shadow draws %d, scene tris drawn %d/%d\n",
		app.frame, rhi.backend_name(app.rend.backend),
		app.frame > 0 ? app.frame_ms_total / f64(app.frame) : 0,
		app.sess.stat_draws, app.sess.stat_shadow_draws, app.sess.stat_tris, app.sess.scene_tris)
	phys_thread_stop(&app.pt)
	menu_destroy(&app.rend.dev, &app.menu)
	session_destroy(&app.rend.dev, &app.sess)
	destroy_renderer(&app.rend)
}
