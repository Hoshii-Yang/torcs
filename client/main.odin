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
import "core:strconv"
import "core:strings"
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

// Keyboard + gamepad (input_gamepad.odin: DualShock 4/DualSense/
// Xbox 360 XInput positional map, input.cfg dead zone/sensitivity).
read_manual_control :: proc(pad: ^Pad_State, pad_cfg: ^Pad_Config) -> sim.Control {
	ctrl: sim.Control
	keys := sdl.GetKeyboardState(nil)
	if keys[sdl.Scancode.W] || keys[sdl.Scancode.UP] { ctrl.throttle = 1 }
	if keys[sdl.Scancode.S] || keys[sdl.Scancode.DOWN] { ctrl.brake = 1 }
	if keys[sdl.Scancode.A] || keys[sdl.Scancode.LEFT] { ctrl.steer = 1 }
	if keys[sdl.Scancode.D] || keys[sdl.Scancode.RIGHT] { ctrl.steer = -1 }
	if keys[sdl.Scancode.SPACE] { ctrl.ebrake = 1 }
	return pad_merge_control(ctrl, pad_control(pad, pad_cfg))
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
		sess.last_ctrl = ctrl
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
	pad_cfg := pad_config_load()
	gamepad := pad_open_first()
	pad_kind := pad_kind_of(gamepad)
	pad_state: Pad_State
	pad_tracker: Pad_Tracker
	if gamepad != nil {
		fmt.printf("[client] gamepad: %s [%s]\n",
			sdl.GetGamepadName(gamepad), pad_kind_name(pad_kind))
		pad_set_display(pad_kind, string(sdl.GetGamepadName(gamepad)))
	} else {
		pad_set_display(.None, "")
	}
	defer if gamepad != nil { sdl.CloseGamepad(gamepad) }
	defer delete(pad_display)
	defer delete(perf.frame_ms)

	sess: Session
	load_t0 := sdl.GetTicks()
	if !session_load(&rend.dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car], &cfg.lighting) {
		os.exit(1)
	}
	loaded_track, loaded_car := sel_track, sel_car
	free_all(context.temp_allocator)

	perf.load_ms = sdl.GetTicks() - load_t0
	gw: Graphics_Watcher
	sw: Shader_Watcher
	// Alpha 1.0.3: graphics.cfg applies at startup always (touch_ui /
	// render_scale must work without --dev); live mtime polling
	// stays a --hot-reload/--dev behaviour.
	skip_graphics := cfg.cli_graphics
	if cfg.touch_from_settings { skip_graphics += {.Touch_UI} }
	if cfg.render_scale_from_settings { skip_graphics += {.Render_Scale} }
	// alpha2 Phase3: night/fog overlay fields beat graphics.cfg
	// (explicit CLI flags still win inside the overlay).
	skip_graphics += scene_overlay_fields(&cfg.lighting)
	graphics_watcher_init(&gw, cfg.graphics_cfg, &cfg.lighting, skip_graphics)
	// session_load already ran lighting_apply_track + env bake;
	// layer night/fog on top and rebake so reflections match.
	scene_apply_overlay(&cfg.lighting, cfg.cli_graphics)
	session_rebake_env(&rend.dev, &sess, &cfg.lighting)
	applied_preset, applied_weather := cfg.lighting.preset, cfg.lighting.weather
	fmt.printf("[client] scene time=%s weather=%s\n",
		applied_preset == "" ? "track" : applied_preset, applied_weather)
	// alpha2 Phase5 dynamic resolution (base = starting scale;
	// steps down under frame-time pressure, UI stays native).
	dyn := Dyn_Res{base_scale = cfg.lighting.render_scale}
	if cfg.dyn_res {
		fmt.printf("[client] dynamic-res on, target %.1f ms, base scale %.2f\n",
			dyn_res_target_ms(&cfg), dyn.base_scale)
	}
	if !cfg.hot_reload { gw.enabled = false }
	if cfg.hot_reload {
		shader_watcher_init(&sw, backend)
	}
	defer graphics_watcher_shutdown(&gw)
	hr: Hot_Reload
	if cfg.hot_reload {
		if !hotreload_init(&hr, cfg.game_lib_path) { os.exit(1) }
	}
	defer hotreload_shutdown(&hr)
	accept: Acceptance
	if cfg.acceptance != "" { acceptance_init(&accept, cfg.acceptance) }
	defer acceptance_shutdown(&accept)
	accept_busy := false // a batch is being served (for .done)
	pt: Phys_Thread
	if cfg.physics_thread { phys_thread_start(&pt, &sess) }
	defer phys_thread_stop(&pt)
	show_menu := cfg.show_menu
	use_scene := cfg.use_scene
	paused := show_menu
	menu: Menu_State
	menu_init(&menu, cat, sel_track, sel_car)
	switch cfg.menu_page {
	case "tracks": menu.page = .Tracks
	case "cars": menu.page = .Cars
	case "settings": menu.page = .Settings
	}
	content_dl_set_catalog(len(cat.tracks), len(cat.cars))
	if cfg.content_dl_demo >= 0 {
		content_dl_demo(cfg.content_dl_demo)
		menu.settings_cursor = 16
	} else if cfg.content_download {
		menu.settings_cursor = 16
		content_dl_start()
	}
	script_keys: [dynamic]sdl.Keycode
	defer delete(script_keys)
	if cfg.menu_script != "" {
		for tok in strings_split(cfg.menu_script) {
			switch tok {
			case "up": append(&script_keys, sdl.K_UP)
			case "down": append(&script_keys, sdl.K_DOWN)
			case "left": append(&script_keys, sdl.K_LEFT)
			case "right": append(&script_keys, sdl.K_RIGHT)
			case "enter": append(&script_keys, sdl.K_RETURN)
			case "esc": append(&script_keys, sdl.K_ESCAPE)
			case "tab": append(&script_keys, sdl.K_TAB)
			case "pgdn": append(&script_keys, sdl.K_PAGEDOWN)
			case "pgup": append(&script_keys, sdl.K_PAGEUP)
			}
		}
	}
	touch: Touch_State // alpha 1.0.3 virtual buttons
	touch_seen_finger := false // alpha 1.0.4 auto mode latch
	win_pts_w, win_pts_h := win_w, win_h // window size in points (mouse coords)
	frame_ms_total := 0.0
	fps_ema := 0.0 // alpha 1.0.2 dashboard FPS (real frame rate)
	delta_trk: race.Delta_Tracker
	delta_val := 0.0
	delta_ok := false
	accum := 0.0
	last_ticks := sdl.GetTicks()
	frame := 0
	running := true
	for running {
		menu_action := Menu_Action.None
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { running = false }
			// Gamepad hotplug: adopt the first pad that appears,
			// drop + rescan when ours is unplugged.
			if ev.type == .GAMEPAD_ADDED && gamepad == nil {
				gamepad = sdl.OpenGamepad(ev.gdevice.which)
				if gamepad != nil {
					pad_kind = pad_kind_of(gamepad)
					pad_tracker = {}
					fmt.printf("[client] gamepad connected: %s [%s]\n",
						sdl.GetGamepadName(gamepad), pad_kind_name(pad_kind))
					pad_set_display(pad_kind,
						string(sdl.GetGamepadName(gamepad)))
					menu.dirty = true
				}
			}
			if ev.type == .GAMEPAD_REMOVED && gamepad != nil &&
			   sdl.GetGamepadID(gamepad) == ev.gdevice.which {
				fmt.printf("[client] gamepad disconnected: %s\n",
					sdl.GetGamepadName(gamepad))
				sdl.CloseGamepad(gamepad)
				gamepad = pad_open_first()
				pad_kind = pad_kind_of(gamepad)
				pad_tracker = {}
				if gamepad != nil {
					pad_set_display(pad_kind,
						string(sdl.GetGamepadName(gamepad)))
				} else {
					pad_set_display(.None, "")
				}
				menu.dirty = true
			}
			// Alpha 1.0.3 touch: SDL fingers (mobile, normalized
			// coords) and desktop mouse (points -> normalized)
			// feed the same state machine; in the menu a tap/hover
			// hits menu items instead of driving buttons.
			{
				tid: i64 = -2
				tx, ty: f32
				kind := 0 // 1 down, 2 motion, 3 up
				#partial switch ev.type {
				case .FINGER_DOWN:
					touch_seen_finger = true
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 1
				case .FINGER_MOTION:
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 2
				case .FINGER_UP, .FINGER_CANCELED:
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 3
				case .MOUSE_BUTTON_DOWN:
					if ev.button.button == sdl.BUTTON_LEFT {
						tid = TOUCH_MOUSE_ID
						tx = ev.button.x / f32(max(win_pts_w, 1))
						ty = ev.button.y / f32(max(win_pts_h, 1))
						kind = 1
					}
				case .MOUSE_BUTTON_UP:
					if ev.button.button == sdl.BUTTON_LEFT {
						tid = TOUCH_MOUSE_ID
						tx = ev.button.x / f32(max(win_pts_w, 1))
						ty = ev.button.y / f32(max(win_pts_h, 1))
						kind = 3
					}
				case .MOUSE_MOTION:
					tx = ev.motion.x / f32(max(win_pts_w, 1))
					ty = ev.motion.y / f32(max(win_pts_h, 1))
					if show_menu {
						menu_touch_hover(&menu, cat, tx, ty)
					} else if touch_find(&touch, TOUCH_MOUSE_ID) != nil {
						tid = TOUCH_MOUSE_ID
						kind = 2
					}
				case:
				}
				if kind != 0 {
					if show_menu {
						if kind == 1 {
							menu_action = menu_touch_tap(&menu, cat, &cfg, tx, ty)
						}
					} else if touch_ui_active(cfg.lighting.touch_ui, touch_seen_finger) {
						layout := touch_layout(cfg.lighting.touch_scale)
						switch kind {
						case 1:
							tev := touch_down(&touch, tid, tx, ty, &layout)
							fmt.printf("[touch] down id=%d %.2f,%.2f event=%v\n", tid, tx, ty, tev)
							switch tev {
							case .Gear_Up:
								if cfg.physics_thread { phys_thread_request(&pt, 1, false) } else { sess.gear = min(sess.gear + 1, sess.gear_max) }
							case .Gear_Down:
								if cfg.physics_thread { phys_thread_request(&pt, -1, false) } else { sess.gear = max(sess.gear - 1, -1) }
							case .Pause:
								if touch_pause_action(paused) == .Open_Menu {
									show_menu = true; paused = true; menu.page = .Home; menu.dirty = true
								} else {
									paused = true
								}
							case .None:
							}
						case 2:
							touch_motion(&touch, tid, tx, ty, &layout)
						case 3:
							touch_up(&touch, tid)
						}
					}
					continue
				}
			}
			if ev.type == .MOUSE_WHEEL && show_menu {
				// SDL: y > 0 = wheel up (FLIPPED = natural scroll).
				dy := ev.wheel.y
				if ev.wheel.direction == .FLIPPED { dy = -dy }
				menu_wheel(&menu, cat, dy)
				continue
			}
			if ev.type != .KEY_DOWN { continue }
			key := ev.key.key
			if key == sdl.K_F11 {
				fullscreen = toggle_fullscreen(rend.window, fullscreen,
					&windowed_w, &windowed_h)
				continue
			}
			if show_menu {
				if key == sdl.K_B && menu.page == .Home {
					target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					cfg.backend = target
					menu_action = .Settings_Renderer
				} else {
					menu_action = menu_handle_key(&menu, cat, &cfg, key)
				}
			} else {
				switch key {
				case sdl.K_ESCAPE: show_menu = true; paused = true; menu.page = .Home; menu.dirty = true
				case sdl.K_P: paused = !paused
				case sdl.K_M: show_menu = true; paused = true; menu.page = .Home; menu.dirty = true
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

		// Scripted menu keys (headless flow verification): one key
		// every 5 frames starting at frame 5.
		if show_menu && len(script_keys) > 0 && frame >= 5 && (frame - 5) % 5 == 0 {
			idx := (frame - 5) / 5
			if idx < len(script_keys) {
				menu_action = menu_handle_key(&menu, cat, &cfg, script_keys[idx])
				fmt.printf("[menu] script key %d -> action %v page %v\n", idx, menu_action, menu.page)
			}
		}
		// Scripted touch injection (headless acceptance): hold
		// virtual fingers on named buttons / tap / hover once.
		if frame == 5 && (cfg.touch_hold != "" || cfg.touch_tap != "" ||
		   cfg.touch_hover != "") {
			layout := touch_layout(cfg.lighting.touch_scale)
			if cfg.touch_hover != "" {
				if hx, hy, ok := parse_touch_xy(cfg.touch_hover); ok {
					if show_menu { menu_touch_hover(&menu, cat, hx, hy) }
					fmt.printf("[touch] script hover %.2f,%.2f\n", hx, hy)
				}
			}
			if cfg.touch_tap != "" {
				if hx, hy, ok := parse_touch_xy(cfg.touch_tap); ok {
					if show_menu {
						menu_action = menu_touch_tap(&menu, cat, &cfg, hx, hy)
					} else {
						_ = touch_down(&touch, 200, hx, hy, &layout)
					}
					fmt.printf("[touch] script tap %.2f,%.2f action=%v\n", hx, hy, menu_action)
				}
			}
			fid: i64 = 100
			for tok in strings_split(cfg.touch_hold) {
				btn := Touch_Button.None
				switch tok {
				case "gas": btn = .Gas
				case "brake": btn = .Brake
				case "left": btn = .Steer_Left
				case "right": btn = .Steer_Right
				case "gear+": btn = .Gear_Up
				case "gear-": btn = .Gear_Down
				case "pause": btn = .Pause
				}
				if btn != .None {
					r := layout.rects[btn]
					tev := touch_down(&touch, fid,
						(r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2, &layout)
					fmt.printf("[touch] script hold %s event=%v\n", tok, tev)
					fid += 1
				}
			}
		}
		if show_menu { touch_reset(&touch) }
		// Gamepad poll every frame (menu + driving share the edge
		// tracker, input_gamepad.odin): menu = dpad/stick/face
		// keys; driving = gear/camera/pause/reset edges, analog
		// steer/pedals read later via pad_state.
		pad_state = pad_read(gamepad, pad_kind)
		pad_pressed := pad_poll_edges(&pad_tracker, &pad_state)
		if show_menu {
			for b in Pad_Button {
				if b in pad_pressed {
					if key := pad_menu_key(b); key != 0 {
						menu_action = menu_handle_key(&menu, cat, &cfg, key)
					}
				}
			}
			if key := pad_menu_stick_key(&pad_tracker); key != 0 {
				menu_action = menu_handle_key(&menu, cat, &cfg, key)
			}
		} else if !cfg.autopilot {
			evs := pad_drive_events(pad_pressed)
			if .Gear_Up in evs {
				if cfg.physics_thread { phys_thread_request(&pt, 1, false) } else { sess.gear = min(sess.gear + 1, sess.gear_max) }
			}
			if .Gear_Down in evs {
				if cfg.physics_thread { phys_thread_request(&pt, -1, false) } else { sess.gear = max(sess.gear - 1, -1) }
			}
			if .Camera in evs {
				// close -> far -> topdown -> close
				if cfg.topdown {
					cfg.topdown = false; cfg.camera_close = true
				} else if cfg.camera_close {
					cfg.camera_close = false
				} else {
					cfg.topdown = true
				}
				fmt.printf("[pad] camera %s\n", cfg.topdown ? "topdown" :
					cfg.camera_close ? "close" : "far")
			}
			if .Reset in evs {
				if cfg.physics_thread { phys_thread_request(&pt, 0, true) } else { session_reset(&sess) }
			}
			if .Pause_Menu in evs {
				show_menu = true; paused = true
				menu.page = .Home; menu.dirty = true
			}
		}
		if content_dl_poll() {
			// Download finished: rescan so the new tracks/cars are
			// selectable immediately (no restart), preserving the
			// current selection + loaded session by id.
			sel_t_id := cat.tracks[menu.sel_track].id
			sel_c_id := cat.cars[menu.sel_car].id
			load_t_id := cat.tracks[loaded_track].id
			load_c_id := cat.cars[loaded_car].id
			new_cat := content.scan()
			if len(new_cat.tracks) > 0 && len(new_cat.cars) > 0 {
				content.destroy(cat)
				cat = new_cat
				for t, i in cat.tracks {
					if t.id == sel_t_id { menu.sel_track = i }
					if t.id == load_t_id { loaded_track = i }
				}
				for c, i in cat.cars {
					if c.id == sel_c_id { menu.sel_car = i }
					if c.id == load_c_id { loaded_car = i }
				}
				page, cursor := menu.page, menu.settings_cursor
				st, sc := menu.sel_track, menu.sel_car
				menu_destroy(&rend.dev, &menu)
				menu_init(&menu, cat, st, sc)
				menu.page = page
				menu.settings_cursor = cursor
				content_dl_set_catalog(len(cat.tracks), len(cat.cars))
				fmt.printf("[content] catalog rescanned: %d tracks %d cars\n",
					len(cat.tracks), len(cat.cars))
			} else {
				content.destroy(new_cat)
			}
			menu.dirty = true
		}
		sel_track, sel_car = menu.sel_track, menu.sel_car
		switch menu_action {
		case .None:
		case .Quit:
			running = false
		case .Content_Download:
			content_dl_start() // no-op while already running
			menu.dirty = true
		case .Start:
			phys_thread_stop(&pt)
			if session_load(&rend.dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car], &cfg.lighting) {
				loaded_track, loaded_car = sel_track, sel_car
				cfg.track_key = cat.tracks[sel_track].id
				cfg.car_key = cat.cars[sel_car].id
				settings_save(&cfg)
				if cfg.physics_thread { phys_thread_start(&pt, &sess) }
				show_menu = false
				paused = false
				accum = 0
				fmt.printf("[menu] start %s + %s\n", cfg.track_key, cfg.car_key)
			} else if session_load(&rend.dev, &sess, &cat.tracks[loaded_track], &cat.cars[loaded_car], &cfg.lighting) {
				if cfg.physics_thread { phys_thread_start(&pt, &sess) }
			} else {
				running = false
			}
		case .Settings_Light:
			lighting_apply_track(&cfg.lighting, sess.tr)
			scene_apply_overlay(&cfg.lighting, cfg.cli_graphics)
			session_rebake_env(&rend.dev, &sess, &cfg.lighting)
			applied_preset, applied_weather =
				cfg.lighting.preset, cfg.lighting.weather
			menu.dirty = true
		case .Settings_Reload:
			phys_thread_stop(&pt)
			if session_load(&rend.dev, &sess, &cat.tracks[loaded_track], &cat.cars[loaded_car], &cfg.lighting) {
				if cfg.physics_thread { phys_thread_start(&pt, &sess) }
			} else {
				running = false
			}
			menu.dirty = true
		case .Settings_LowSpec:
			// 720p window first, then renderer recreate below.
			if fullscreen {
				fullscreen = toggle_fullscreen(rend.window, fullscreen,
					&windowed_w, &windowed_h)
			}
			sdl.SetWindowSize(rend.window, i32(cfg.win_w), i32(cfg.win_h))
			windowed_w, windowed_h = cfg.win_w, cfg.win_h
			fallthrough
		case .Settings_Renderer:
			phys_thread_stop(&pt)
			menu.mesh_ok = false // old device buffers die with it
			sw_ok := switch_backend(&rend, &sess, cat, loaded_track, loaded_car,
				cfg.backend, windowed_w, windowed_h, fullscreen, &cfg.lighting, true)
			cfg.backend = rend.backend
			if cfg.physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
			if !sw_ok { running = false }
			menu.dirty = true
		case .Settings_Window:
			if cfg.fullscreen != fullscreen {
				fullscreen = toggle_fullscreen(rend.window, fullscreen, &windowed_w, &windowed_h)
			}
			if !fullscreen {
				sdl.SetWindowSize(rend.window, i32(cfg.win_w), i32(cfg.win_h))
				windowed_w, windowed_h = cfg.win_w, cfg.win_h
			}
			menu.dirty = true
		}
		// Session reloads above re-ran lighting_apply_track,
		// wiping the night/fog overlay: force re-apply below.
		if menu_action == .Start || menu_action == .Settings_Reload ||
		   menu_action == .Settings_LowSpec ||
		   menu_action == .Settings_Renderer {
			applied_preset = "\x00force"
		}
		if !running { break }
		if cfg.backend_test {
			run_backend_test_step(frame, &rend, &sess, &pt, cat, loaded_track, loaded_car,
				cfg.physics_thread, &windowed_w, &windowed_h, &fullscreen, &cfg.lighting, &running)
		}
		if !running { break }
		{
			pw, ph: c.int
			// Keep the saved windowed size in sync with manual resizes
			// so F11/backend-switch restore what the user last had.
			if sdl.GetWindowSize(rend.window, &pw, &ph) && pw > 0 && ph > 0 {
				win_pts_w, win_pts_h = int(pw), int(ph)
				if !fullscreen { windowed_w, windowed_h = int(pw), int(ph) }
			}
			if sdl.GetWindowSizeInPixels(rend.window, &pw, &ph) && pw > 0 && ph > 0 {
				win_w, win_h = int(pw), int(ph)
			}
		}
		graphics_watcher_poll(&gw, &cfg.lighting, cfg.cli_graphics)
		shader_watcher_poll(&sw, &rend)
		accept_shot := ""
		if accept.enabled {
			if !accept.frozen && frame >= cfg.accept_freeze {
				paused = true
				acceptance_mark_frozen(&accept, frame)
			}
			shot, quit := acceptance_serve(&accept, &rend.dev, &sess, &cfg, &gw)
			if quit { running = false; break }
			accept_shot = shot
			if accept_shot != "" { accept_busy = true }
			if accept_busy && len(accept.queue) == 0 && accept_shot == "" {
				acceptance_publish_done(&accept)
				accept_busy = false
			}
			if accept.frozen && accept_shot == "" && len(accept.queue) == 0 {
				// Idle: pause rendering, just listen (50ms poll).
				sdl.Delay(50)
				last_ticks = sdl.GetTicks()
				free_all(context.temp_allocator)
				continue
			}
		}
		// alpha2 Phase3: scene preset changed under us (acceptance
		// time/weather, session reload sentinel) -> overlay + rebake.
		if cfg.lighting.preset != applied_preset ||
		   cfg.lighting.weather != applied_weather {
			scene_apply_overlay(&cfg.lighting, cfg.cli_graphics)
			session_rebake_env(&rend.dev, &sess, &cfg.lighting)
			applied_preset, applied_weather =
				cfg.lighting.preset, cfg.lighting.weather
			fmt.printf("[client] scene time=%s weather=%s\n",
				applied_preset == "" ? "track" : applied_preset,
				applied_weather)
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
		if dt_frame > 0.001 && dt_frame < 1 {
			fps_ema = fps_ema == 0 ? 1 / dt_frame :
				fps_ema * 0.95 + (1 / dt_frame) * 0.05
		}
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
				ctrl_tmpl = read_manual_control(&pad_state, &pad_cfg)
				if touch_ui_active(cfg.lighting.touch_ui, touch_seen_finger) {
					touch_update(&touch, dt_frame)
					ctrl_tmpl = merge_touch_control(ctrl_tmpl,
						touch_control(&touch))
				}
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

		{
			cur_lap_t := rlt.started ? rst.time - rlt.lap_start : 0
			delta_val, delta_ok = race.delta_update(&delta_trk,
				rlast_s, sess.tr.total_length, cur_lap_t,
				rlt.lap, rlt.last_lap, rlt.best_lap)
		}
		rp := Render_Params{
			win_w          = win_w,
			win_h          = win_h,
			topdown        = cfg.topdown,
			camera_close   = cfg.camera_close,
			use_scene      = use_scene,
			scene_both     = cfg.scene_both,
			paused         = paused && !accept.enabled,
			show_menu      = show_menu,
			sel_track      = sel_track,
			sel_car        = sel_car,
			menu           = &menu,
			cfg            = &cfg,
			audio_throttle = audio_throttle,
			fps = fps_ema,
			delta = delta_val,
			delta_valid = delta_ok,
			screenshot     = accept_shot != "" ? accept_shot : cfg.screenshot,
			take_shot      = accept_shot != "" ||
				(cfg.screenshot != "" && frame == cfg.frames_limit - 1),
			touch          = &touch,
			touch_active   = touch_ui_active(cfg.lighting.touch_ui, touch_seen_finger),
		}
		render_frame(&rend, &sess, cat, &cfg.lighting, &rst, &rlt, rlast_s, rp, &timings)
		perf_record_frame(&perf, frame, timings, &sess)
		if cfg.dyn_res && !paused && !show_menu {
			ms := perf_ms(timings.t_frame0, timings.t_present1)
			if dyn_res_update(&dyn, &cfg, ms) {
				fmt.printf("[client] dynamic-res scale %.2f (ema %.1f ms, target %.1f)\n",
					cfg.lighting.render_scale, dyn.ema_ms,
					dyn_res_target_ms(&cfg))
			}
		}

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
	menu_destroy(&rend.dev, &menu)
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

strings_split :: proc(text: string) -> []string {
	return strings.split(text, ",", context.temp_allocator)
}

// "--touch-tap x,y" normalized coords (0..1, y down).
parse_touch_xy :: proc(text: string) -> (f32, f32, bool) {
	parts := strings_split(text)
	if len(parts) != 2 { return 0, 0, false }
	x, ok1 := strconv.parse_f32(parts[0])
	y, ok2 := strconv.parse_f32(parts[1])
	return x, y, ok1 && ok2
}
