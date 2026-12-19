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
//               [--sun az,el] [--time noon|morning|dusk]  (L toggles lighting)
//               [--res WxH]  windowed size (default 960x540)
//               [--fullscreen]  start fullscreen (F11 toggles at runtime)
//               [--backend-test]  scripted switch+resize+fullscreen check
//               [--bench]  autopilot benchmark: per-phase frame stats
//               [--physics-thread on|off]  500Hz physics thread (default on)
//               [--hot-reload]  load driving logic from build/game.so and
//                               reload it on change (default off)
//               [--game-lib path]  game library path (default build/game.so)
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
import "../track"

// Toggle SDL3 borderless fullscreen. Entering saves the current windowed
// size; leaving restores it explicitly. Returns the new state (unchanged
// on SDL failure). Viewport/swapchain follow via the per-frame
// GetWindowSizeInPixels poll, same path as a manual resize.
toggle_fullscreen :: proc(window: ^sdl.Window, fullscreen: bool,
	windowed_w, windowed_h: ^int) -> bool {
	if !fullscreen {
		w, h: c.int
		if sdl.GetWindowSize(window, &w, &h) && w > 0 && h > 0 {
			windowed_w^, windowed_h^ = int(w), int(h)
		}
		if !sdl.SetWindowFullscreen(window, true) {
			fmt.eprintf("[client] SetWindowFullscreen(true) failed: %s\n", sdl.GetError())
			return false
		}
		fmt.printf("[client] fullscreen on (windowed %dx%d saved)\n", windowed_w^, windowed_h^)
		return true
	}
	if !sdl.SetWindowFullscreen(window, false) {
		fmt.eprintf("[client] SetWindowFullscreen(false) failed: %s\n", sdl.GetError())
		return true
	}
	sdl.SetWindowSize(window, c.int(windowed_w^), c.int(windowed_h^))
	fmt.printf("[client] fullscreen off (restored %dx%d)\n", windowed_w^, windowed_h^)
	return false
}

read_manual_control :: proc(gamepad: ^sdl.Gamepad) -> sim.Control {
	ctrl: sim.Control
	keys := sdl.GetKeyboardState(nil)
	if keys[sdl.Scancode.W] || keys[sdl.Scancode.UP] { ctrl.throttle = 1 }
	if keys[sdl.Scancode.S] || keys[sdl.Scancode.DOWN] { ctrl.brake = 1 }
	if keys[sdl.Scancode.A] || keys[sdl.Scancode.LEFT] { ctrl.steer = 1 }
	if keys[sdl.Scancode.D] || keys[sdl.Scancode.RIGHT] { ctrl.steer = -1 }
	if keys[sdl.Scancode.SPACE] { ctrl.ebrake = 1 }
	if gamepad != nil {
		ax := f64(sdl.GetGamepadAxis(gamepad, .LEFTX)) / 32768
		if abs(ax) > 0.08 { ctrl.steer = -ax }
		rt := f64(sdl.GetGamepadAxis(gamepad, .RIGHT_TRIGGER)) / 32768
		lt2 := f64(sdl.GetGamepadAxis(gamepad, .LEFT_TRIGGER)) / 32768
		if rt > 0.02 { ctrl.throttle = rt }
		if lt2 > 0.02 { ctrl.brake = lt2 }
	}
	return ctrl
}

step_physics_inline :: proc(sess: ^Session, n_steps: int, autopilot: bool, ctrl_tmpl: sim.Control) {
	for _ in 0 ..< n_steps {
		ctrl: sim.Control
		if autopilot {
			ctrl = race.driver_control(&sess.driver, sess.tr, &sess.car)
		} else {
			ctrl = ctrl_tmpl
			ctrl.gear = sess.gear
		}
		if sess.launch < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
		else if sess.launch < 600 { ctrl.clutch = 1 - f64(sess.launch - 100) / 500 }
		sess.launch += 1
		sim.step(&sess.car, ctrl, sim.DT_500HZ)
	}
	if n_steps > 0 {
		q := track.query(sess.tr, sess.car.st.pos.x, sess.car.st.pos.y, sess.binding.last_s)
		race.lap_update(&sess.lt, q.s, sess.tr.total_length, sess.car.st.time)
	}
}

run_backend_test_step :: proc(frame: int, rend: ^Renderer, sess: ^Session, pt: ^Phys_Thread,
	cat: ^content.Catalog, loaded_track, loaded_car: int, physics_thread: bool,
	windowed_w, windowed_h: ^int, fullscreen: ^bool, lighting: ^Lighting, running: ^bool) {
	// Scripted verification: resize, switch GL->Vulkan->GL, fullscreen.
	switch frame {
	case 30:
		sdl.SetWindowSize(rend.window, 800, 450)
		fmt.println("[client] backend-test: resize 800x450")
	case 60:
		target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
		phys_thread_stop(pt)
		fmt.printf("[client] backend-test: switch at frame 60 (pos %.1f,%.1f time %.2f)\n",
			sess.car.st.pos.x, sess.car.st.pos.y, sess.car.st.time)
		sw_ok := switch_backend(rend, sess, cat, loaded_track, loaded_car, target, windowed_w^, windowed_h^, fullscreen^, lighting)
		if physics_thread && sw_ok { phys_thread_start(pt, sess) }
		if !sw_ok { running^ = false }
	case 90:
		sdl.SetWindowSize(rend.window, 960, 540)
		fmt.println("[client] backend-test: resize 960x540")
	case 120:
		target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
		phys_thread_stop(pt)
		fmt.printf("[client] backend-test: switch back at frame 120 (pos %.1f,%.1f time %.2f)\n",
			sess.car.st.pos.x, sess.car.st.pos.y, sess.car.st.time)
		sw_ok := switch_backend(rend, sess, cat, loaded_track, loaded_car, target, windowed_w^, windowed_h^, fullscreen^, lighting)
		if physics_thread && sw_ok { phys_thread_start(pt, sess) }
		if !sw_ok { running^ = false }
	case 150:
		fmt.println("[client] backend-test: fullscreen on")
		fullscreen^ = toggle_fullscreen(rend.window, fullscreen^, windowed_w, windowed_h)
	case 180:
		fmt.println("[client] backend-test: fullscreen off")
		fullscreen^ = toggle_fullscreen(rend.window, fullscreen^, windowed_w, windowed_h)
	}
}

main :: proc() {
	cfg := parse_args(os.args)
	cat := content.scan()
	defer content.destroy(cat)
	fmt.printf("[client] catalog: %d tracks, %d cars\n", len(cat.tracks), len(cat.cars))
	if cfg.list_only {
		for t in cat.tracks { fmt.printf("track %-12s %-28s %s\n", t.category, t.id, t.name) }
		for c in cat.cars { fmt.printf("car   %-14s %-28s %s\n", c.category, c.id, c.name) }
		return
	}
	if len(cat.tracks) == 0 || len(cat.cars) == 0 {
		fmt.eprintln("[client] no content found; run tools/fetch_content.py")
		os.exit(1)
	}
	sel_track := index_of_track(cat, cfg.track_key)
	sel_car := index_of_car(cat, cfg.car_key)
	if sel_track < 0 {
		fmt.eprintf("[client] unknown track %q, using %s\n", cfg.track_key, cat.tracks[0].id)
		sel_track = 0
	}
	if sel_car < 0 {
		fmt.eprintf("[client] unknown car %q, using %s\n", cfg.car_key, cat.cars[0].id)
		sel_car = 0
	}

	if !sdl.Init(sdl.INIT_VIDEO) {
		fmt.eprintf("SDL_Init failed: %s\n", sdl.GetError())
		os.exit(1)
	}
	defer sdl.Quit()

	win_w, win_h := cfg.win_w, cfg.win_h
	windowed_w, windowed_h := win_w, win_h
	fullscreen := cfg.fullscreen
	backend := cfg.backend
	rend, rend_ok := create_renderer(backend, win_w, win_h, fullscreen, cfg.lighting.aniso, cfg.lighting.msaa)
	if !rend_ok && backend != .OpenGL46 {
		fmt.eprintf("[client] backend %s unavailable, falling back to gl\n",
			rhi.backend_name(backend))
		backend = .OpenGL46
		rend, rend_ok = create_renderer(backend, win_w, win_h, fullscreen, cfg.lighting.aniso, cfg.lighting.msaa)
	}
	if !rend_ok { os.exit(1) }

	_ = sdl.InitSubSystem(sdl.INIT_GAMEPAD)
	gamepad: ^sdl.Gamepad
	{
		count: i32
		ids := sdl.GetGamepads(&count)
		if ids != nil {
			defer sdl.free(ids)
			if count > 0 {
				gamepad = sdl.OpenGamepad(ids[0])
				if gamepad != nil {
					fmt.printf("[client] gamepad: %s\n", sdl.GetGamepadName(gamepad))
				}
			}
		}
	}
	defer if gamepad != nil { sdl.CloseGamepad(gamepad) }
	defer delete(perf.frame_ms)

	sess: Session
	load_t0 := sdl.GetTicks()
	if !session_load(&rend.dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car], &cfg.lighting) {
		os.exit(1)
	}
	loaded_track, loaded_car := sel_track, sel_car
	free_all(context.temp_allocator)

	perf.load_ms = sdl.GetTicks() - load_t0
	hr: Hot_Reload
	if cfg.hot_reload {
		if !hotreload_init(&hr, cfg.game_lib_path) { os.exit(1) }
	}
	defer hotreload_shutdown(&hr)
	pt: Phys_Thread
	if cfg.physics_thread { phys_thread_start(&pt, &sess) }
	defer phys_thread_stop(&pt)
	show_menu := cfg.show_menu
	use_scene := cfg.use_scene
	paused := show_menu
	menu_col := 0 // 0 = tracks, 1 = cars
	frame_ms_total := 0.0
	accum := 0.0
	last_ticks := sdl.GetTicks()
	frame := 0
	running := true
	for running {
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { running = false }
			if ev.type != .KEY_DOWN { continue }
			key := ev.key.key
			if key == sdl.K_F11 {
				fullscreen = toggle_fullscreen(rend.window, fullscreen,
					&windowed_w, &windowed_h)
				continue
			}
			if show_menu {
				switch key {
				case sdl.K_ESCAPE: running = false
				case sdl.K_TAB, sdl.K_LEFT, sdl.K_RIGHT: menu_col = 1 - menu_col
				case sdl.K_DOWN: menu_move(&sel_track, &sel_car, menu_col, 1, cat)
				case sdl.K_UP: menu_move(&sel_track, &sel_car, menu_col, -1, cat)
				case sdl.K_PAGEDOWN: menu_move(&sel_track, &sel_car, menu_col, MENU_ROWS, cat)
				case sdl.K_PAGEUP: menu_move(&sel_track, &sel_car, menu_col, -MENU_ROWS, cat)
				case sdl.K_HOME: menu_move(&sel_track, &sel_car, menu_col, -100000, cat)
				case sdl.K_END: menu_move(&sel_track, &sel_car, menu_col, 100000, cat)
				case sdl.K_B:
					target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					phys_thread_stop(&pt)
					sw_ok := switch_backend(&rend, &sess, cat, loaded_track, loaded_car, target, windowed_w, windowed_h, fullscreen, &cfg.lighting)
					if cfg.physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
					if !sw_ok { running = false }
				case sdl.K_RETURN, sdl.K_KP_ENTER:
					phys_thread_stop(&pt)
					if session_load(&rend.dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car], &cfg.lighting) {
						loaded_track, loaded_car = sel_track, sel_car
						if cfg.physics_thread { phys_thread_start(&pt, &sess) }
						show_menu = false
						paused = false
						accum = 0
					} else if session_load(&rend.dev, &sess, &cat.tracks[loaded_track], &cat.cars[loaded_car], &cfg.lighting) {
						if cfg.physics_thread { phys_thread_start(&pt, &sess) }
					} else {
						running = false
					}
				}
			} else {
				switch key {
				case sdl.K_ESCAPE: running = false
				case sdl.K_P: paused = !paused
				case sdl.K_M: show_menu = true; paused = true
				case sdl.K_T: use_scene = !use_scene
				case sdl.K_L: cfg.lighting.enabled = !cfg.lighting.enabled
				case sdl.K_B:
					target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					phys_thread_stop(&pt)
					sw_ok := switch_backend(&rend, &sess, cat, loaded_track, loaded_car, target, windowed_w, windowed_h, fullscreen, &cfg.lighting)
					if cfg.physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
					if !sw_ok { running = false }
				case sdl.K_R:
					if cfg.physics_thread { phys_thread_request(&pt, 0, true) } else { session_reset(&sess) }
				case sdl.K_E:
					if cfg.physics_thread { phys_thread_request(&pt, 1, false) } else { sess.gear = min(sess.gear + 1, sess.gear_max) }
				case sdl.K_Q:
					if cfg.physics_thread { phys_thread_request(&pt, -1, false) } else { sess.gear = max(sess.gear - 1, -1) }
				}
			}
		}
		if cfg.backend_test {
			run_backend_test_step(frame, &rend, &sess, &pt, cat, loaded_track, loaded_car,
				cfg.physics_thread, &windowed_w, &windowed_h, &fullscreen, &cfg.lighting, &running)
		}
		if !running { break }
		{
			pw, ph: c.int
			// Keep the saved windowed size in sync with manual resizes
			// so F11/backend-switch restore what the user last had.
			if !fullscreen && sdl.GetWindowSize(rend.window, &pw, &ph) &&
				pw > 0 && ph > 0 {
				windowed_w, windowed_h = int(pw), int(ph)
			}
			if sdl.GetWindowSizeInPixels(rend.window, &pw, &ph) && pw > 0 && ph > 0 {
				win_w, win_h = int(pw), int(ph)
			}
		}
		hotreload_poll(&hr)
		tuning := hotreload_tuning(&hr)
		if cfg.hot_reload {
			if cfg.physics_thread {
				phys_thread_set_tuning(&pt, tuning)
			} else {
				sess.driver.tuning = tuning
			}
		}
		frame_start := sdl.GetTicks()
		timings: Frame_Timings
		timings.t_frame0 = perf_now()
		timings.t_phys0 = timings.t_frame0
		now := frame_start
		dt_frame := f64(now - last_ticks) / 1000
		last_ticks = now
		if cfg.autopilot { dt_frame = 1.0 / 30 }
		if dt_frame > 0.1 { dt_frame = 0.1 }

		// Physics: exact step count from the accumulator, executed on
		// the physics thread (or inline with --physics-thread off).
		// Rendering reads the snapshot rst, never the live car.
		rst: sim.Car_State
		rlt: race.Lap_Timer
		rlast_s: f64
		audio_throttle := 0.0
		if !paused {
			accum += dt_frame
			n_steps := int(accum / sim.DT_500HZ)
			accum -= f64(n_steps) * sim.DT_500HZ
			ctrl_tmpl: sim.Control
			if !cfg.autopilot {
				ctrl_tmpl = read_manual_control(gamepad)
				audio_throttle = ctrl_tmpl.throttle
			} else {
				audio_throttle = 0.8
			}
			if cfg.physics_thread {
				posted := phys_thread_post(&pt, n_steps, cfg.autopilot, ctrl_tmpl)
				// Bench/autopilot: wait for exact catch-up so the
				// rendered frame sequence is deterministic. Live
				// driving reads the latest snapshot (<=1 frame lag).
				snap := phys_thread_snapshot(&pt, cfg.autopilot ? posted : -1)
				rst = snap.st
				rlt = snap.lt
				rlast_s = snap.last_s
			} else {
				step_physics_inline(&sess, n_steps, cfg.autopilot, ctrl_tmpl)
				rst = sess.car.st
				rlt = sess.lt
				rlast_s = sess.binding.last_s
			}
		} else if cfg.physics_thread {
			snap := phys_thread_snapshot(&pt)
			rst = snap.st
			rlt = snap.lt
			rlast_s = snap.last_s
		} else {
			rst = sess.car.st
			rlt = sess.lt
			rlast_s = sess.binding.last_s
		}
		if cfg.hot_reload {
			hr_speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
			fmt.printf("[hotreload] frame=%d ver=%d target_speed_scale=%.2f steer_gain=%.2f throttle_gain=%.2f speed_kmh=%.1f pos=%.1f,%.1f time=%.2f\n",
				frame, hr.version, hr.params.target_speed_scale, hr.params.steer_gain,
				hr.params.throttle_gain, hr_speed_kmh, rst.pos.x, rst.pos.y, rst.time)
		}
		timings.t_phys1 = perf_now()

		rp := Render_Params{
			win_w          = win_w,
			win_h          = win_h,
			topdown        = cfg.topdown,
			camera_close   = cfg.camera_close,
			use_scene      = use_scene,
			scene_both     = cfg.scene_both,
			paused         = paused,
			show_menu      = show_menu,
			sel_track      = sel_track,
			sel_car        = sel_car,
			menu_col       = menu_col,
			audio_throttle = audio_throttle,
			screenshot     = cfg.screenshot,
			take_shot      = cfg.screenshot != "" && frame == cfg.frames_limit - 1,
		}
		render_frame(&rend, &sess, cat, &cfg.lighting, &rst, &rlt, rlast_s, rp, &timings)
		perf_record_frame(&perf, frame, timings, &sess)

		frame_ms_total += f64(sdl.GetTicks() - frame_start)
		frame += 1
		free_all(context.temp_allocator)
		if cfg.frames_limit >= 0 && frame >= cfg.frames_limit { running = false }
	}
	perf_print_report(&perf, cat.tracks[loaded_track].id, rend.backend)
	fmt.printf("[client] rendered %d frames on %s, avg frame %.2f ms, scene draws %d, shadow draws %d, scene tris drawn %d/%d\n",
		frame, rhi.backend_name(rend.backend),
		frame > 0 ? frame_ms_total / f64(frame) : 0,
		sess.stat_draws, sess.stat_shadow_draws, sess.stat_tris, sess.scene_tris)
	phys_thread_stop(&pt)
	session_destroy(&rend.dev, &sess)
	destroy_renderer(&rend)
}

index_of_track :: proc(cat: ^content.Catalog, key: string) -> int {
	if t := content.find_track(cat, key); t != nil {
		for &x, i in cat.tracks { if &x == t { return i } }
	}
	// Raw path fallback: synthesise is overkill; caller reports unknown.
	return -1
}

index_of_car :: proc(cat: ^content.Catalog, key: string) -> int {
	if c := content.find_car(cat, key); c != nil {
		for &x, i in cat.cars { if &x == c { return i } }
	}
	return -1
}

menu_move :: proc(sel_track, sel_car: ^int, col, delta: int, cat: ^content.Catalog) {
	if col == 0 {
		sel_track^ = clamp(sel_track^ + delta, 0, len(cat.tracks) - 1)
	} else {
		sel_car^ = clamp(sel_car^ + delta, 0, len(cat.cars) - 1)
	}
}
