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
	if !session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.sel_track], &app.cat.cars[app.sel_car], &app.cfg.lighting) {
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
	scene_apply_overlay(&app.cfg.lighting, app.cfg.cli_graphics)
	session_rebake_env(&app.rend.dev, &app.sess, &app.cfg.lighting)
	app.applied_preset, app.applied_weather = app.cfg.lighting.preset, app.cfg.lighting.weather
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
		menu_action := Menu_Action.None
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { app.running = false }
			// Gamepad hotplug: adopt the first pad that appears,
			// drop + rescan when ours is unplugged.
			if ev.type == .GAMEPAD_ADDED && app.gamepad == nil {
				app.gamepad = sdl.OpenGamepad(ev.gdevice.which)
				if app.gamepad != nil {
					app.pad_kind = pad_kind_of(app.gamepad)
					app.pad_tracker = {}
					fmt.printf("[client] gamepad connected: %s [%s]\n",
						sdl.GetGamepadName(app.gamepad), pad_kind_name(app.pad_kind))
					pad_set_display(app.pad_kind,
						string(sdl.GetGamepadName(app.gamepad)))
					app.menu.dirty = true
				}
			}
			if ev.type == .GAMEPAD_REMOVED && app.gamepad != nil &&
			   sdl.GetGamepadID(app.gamepad) == ev.gdevice.which {
				fmt.printf("[client] gamepad disconnected: %s\n",
					sdl.GetGamepadName(app.gamepad))
				sdl.CloseGamepad(app.gamepad)
				app.gamepad = pad_open_first()
				app.pad_kind = pad_kind_of(app.gamepad)
				app.pad_tracker = {}
				if app.gamepad != nil {
					pad_set_display(app.pad_kind,
						string(sdl.GetGamepadName(app.gamepad)))
				} else {
					pad_set_display(.None, "")
				}
				app.menu.dirty = true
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
					app.touch_seen_finger = true
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 1
				case .FINGER_MOTION:
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 2
				case .FINGER_UP:
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 3
				case .FINGER_CANCELED:
					tid = i64(ev.tfinger.fingerID)
					tx, ty = ev.tfinger.x, ev.tfinger.y
					kind = 4 // cancel: end drag/hold, never tap
				case .MOUSE_BUTTON_DOWN:
					if ev.button.button == sdl.BUTTON_LEFT {
						tid = TOUCH_MOUSE_ID
						tx = ev.button.x / f32(max(app.win_pts_w, 1))
						ty = ev.button.y / f32(max(app.win_pts_h, 1))
						kind = 1
					}
				case .MOUSE_BUTTON_UP:
					if ev.button.button == sdl.BUTTON_LEFT {
						tid = TOUCH_MOUSE_ID
						tx = ev.button.x / f32(max(app.win_pts_w, 1))
						ty = ev.button.y / f32(max(app.win_pts_h, 1))
						kind = 3
					}
				case .MOUSE_MOTION:
					tx = ev.motion.x / f32(max(app.win_pts_w, 1))
					ty = ev.motion.y / f32(max(app.win_pts_h, 1))
					if app.show_menu && app.menu.drag_active &&
					   app.menu.drag_id == TOUCH_MOUSE_ID {
						// Mouse drag-scroll: motion feeds the
						// drag, not hover row selection.
						tid = TOUCH_MOUSE_ID
						kind = 2
					} else if app.show_menu {
						menu_touch_hover(&app.menu, app.cat, tx, ty)
					} else if touch_find(&app.touch, TOUCH_MOUSE_ID) != nil {
						tid = TOUCH_MOUSE_ID
						kind = 2
					}
				case:
				}
				if kind != 0 {
					if app.show_menu {
						// Drag/swipe state machine: tap fires
						// on release if it never became a drag.
						switch kind {
						case 1: menu_drag_down(&app.menu, tid, tx, ty)
						case 2: menu_drag_motion(&app.menu, app.cat, tid, tx, ty)
						case 3:
							menu_action = menu_drag_up(&app.menu, app.cat, &app.cfg, tid, tx, ty)
						case 4: menu_drag_cancel(&app.menu, tid)
						}
					} else if touch_ui_active(app.cfg.lighting.touch_ui, app.touch_seen_finger) {
						layout := touch_layout(app.cfg.lighting.touch_scale)
						switch kind {
						case 1:
							tev := touch_down(&app.touch, tid, tx, ty, &layout)
							fmt.printf("[touch] down id=%d %.2f,%.2f event=%v\n", tid, tx, ty, tev)
							switch tev {
							case .Gear_Up:
								if app.cfg.physics_thread { phys_thread_request(&app.pt, 1, false) } else { app.sess.gear = min(app.sess.gear + 1, app.sess.gear_max) }
							case .Gear_Down:
								if app.cfg.physics_thread { phys_thread_request(&app.pt, -1, false) } else { app.sess.gear = max(app.sess.gear - 1, -1) }
							case .Pause:
								if touch_pause_action(app.paused) == .Open_Menu {
									app.show_menu = true; app.paused = true; app.menu.page = .Home; app.menu.dirty = true
								} else {
									app.paused = true
								}
							case .None:
							}
						case 2:
							touch_motion(&app.touch, tid, tx, ty, &layout)
						case 3, 4:
							touch_up(&app.touch, tid)
						}
					}
					continue
				}
			}
			if ev.type == .MOUSE_WHEEL && app.show_menu {
				// SDL: y > 0 = wheel up (FLIPPED = natural scroll).
				dy := ev.wheel.y
				if ev.wheel.direction == .FLIPPED { dy = -dy }
				menu_wheel(&app.menu, app.cat, dy)
				continue
			}
			if ev.type != .KEY_DOWN { continue }
			key := ev.key.key
			if key == sdl.K_F11 {
				app.fullscreen = toggle_fullscreen(app.rend.window, app.fullscreen,
					&app.windowed_w, &app.windowed_h)
				continue
			}
			if app.show_menu {
				if key == sdl.K_B && app.menu.page == .Home {
					target := app.rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					app.cfg.backend = target
					menu_action = .Settings_Renderer
				} else {
					menu_action = menu_handle_key(&app.menu, app.cat, &app.cfg, key)
				}
			} else {
				switch key {
				case sdl.K_ESCAPE: app.show_menu = true; app.paused = true; app.menu.page = .Home; app.menu.dirty = true
				case sdl.K_P: app.paused = !app.paused
				case sdl.K_M: app.show_menu = true; app.paused = true; app.menu.page = .Home; app.menu.dirty = true
				case sdl.K_T: app.use_scene = !app.use_scene
				case sdl.K_L: app.cfg.lighting.enabled = !app.cfg.lighting.enabled
				case sdl.K_B:
					target := app.rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					phys_thread_stop(&app.pt)
					sw_ok := switch_backend(&app.rend, &app.sess, app.cat, app.loaded_track, app.loaded_car, target, app.windowed_w, app.windowed_h, app.fullscreen, &app.cfg.lighting)
					if app.cfg.physics_thread && sw_ok { phys_thread_start(&app.pt, &app.sess) }
					if !sw_ok { app.running = false }
				case sdl.K_R:
					if app.cfg.physics_thread { phys_thread_request(&app.pt, 0, true) } else { session_reset(&app.sess) }
				case sdl.K_E:
					if app.cfg.physics_thread { phys_thread_request(&app.pt, 1, false) } else { app.sess.gear = min(app.sess.gear + 1, app.sess.gear_max) }
				case sdl.K_Q:
					if app.cfg.physics_thread { phys_thread_request(&app.pt, -1, false) } else { app.sess.gear = max(app.sess.gear - 1, -1) }
				}
			}
		}

		// Scripted menu keys (headless flow verification): one key
		// every 5 frames starting at frame 5.
		if app.show_menu && len(app.script_keys) > 0 && app.frame >= 5 && (app.frame - 5) % 5 == 0 {
			idx := (app.frame - 5) / 5
			if idx < len(app.script_keys) {
				menu_action = menu_handle_key(&app.menu, app.cat, &app.cfg, app.script_keys[idx])
				fmt.printf("[menu] script key %d -> action %v page %v\n", idx, menu_action, app.menu.page)
			}
		}
		// Scripted touch injection (headless acceptance): hold
		// virtual fingers on named buttons / tap / hover once.
		if app.frame == 5 && (app.cfg.touch_hold != "" || app.cfg.touch_tap != "" ||
		   app.cfg.touch_hover != "") {
			layout := touch_layout(app.cfg.lighting.touch_scale)
			if app.cfg.touch_hover != "" {
				if hx, hy, ok := parse_touch_xy(app.cfg.touch_hover); ok {
					if app.show_menu { menu_touch_hover(&app.menu, app.cat, hx, hy) }
					fmt.printf("[touch] script hover %.2f,%.2f\n", hx, hy)
				}
			}
			if app.cfg.touch_tap != "" {
				if hx, hy, ok := parse_touch_xy(app.cfg.touch_tap); ok {
					if app.show_menu {
						menu_action = menu_touch_tap(&app.menu, app.cat, &app.cfg, hx, hy)
					} else {
						_ = touch_down(&app.touch, 200, hx, hy, &layout)
					}
					fmt.printf("[touch] script tap %.2f,%.2f action=%v\n", hx, hy, menu_action)
				}
			}
			fid: i64 = 100
			for tok in strings_split(app.cfg.touch_hold) {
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
					tev := touch_down(&app.touch, fid,
						(r.x0 + r.x1) / 2, (r.y0 + r.y1) / 2, &layout)
					fmt.printf("[touch] script hold %s event=%v\n", tok, tev)
					fid += 1
				}
			}
		}
		if app.show_menu { touch_reset(&app.touch) }
		// Gamepad poll every frame (menu + driving share the edge
		// tracker, input_gamepad.odin): menu = dpad/stick/face
		// keys; driving = gear/camera/pause/reset edges, analog
		// steer/pedals read later via pad_state.
		app.pad_state = pad_read(app.gamepad, app.pad_kind)
		pad_pressed := pad_poll_edges(&app.pad_tracker, &app.pad_state)
		if app.show_menu {
			for b in Pad_Button {
				if b in pad_pressed {
					if key := pad_menu_key(b); key != 0 {
						menu_action = menu_handle_key(&app.menu, app.cat, &app.cfg, key)
					}
				}
			}
			if key := pad_menu_stick_key(&app.pad_tracker); key != 0 {
				menu_action = menu_handle_key(&app.menu, app.cat, &app.cfg, key)
			}
		} else if !app.cfg.autopilot {
			evs := pad_drive_events(pad_pressed)
			if .Gear_Up in evs {
				if app.cfg.physics_thread { phys_thread_request(&app.pt, 1, false) } else { app.sess.gear = min(app.sess.gear + 1, app.sess.gear_max) }
			}
			if .Gear_Down in evs {
				if app.cfg.physics_thread { phys_thread_request(&app.pt, -1, false) } else { app.sess.gear = max(app.sess.gear - 1, -1) }
			}
			if .Camera in evs {
				// close -> far -> topdown -> close
				if app.cfg.topdown {
					app.cfg.topdown = false; app.cfg.camera_close = true
				} else if app.cfg.camera_close {
					app.cfg.camera_close = false
				} else {
					app.cfg.topdown = true
				}
				fmt.printf("[pad] camera %s\n", app.cfg.topdown ? "topdown" :
					app.cfg.camera_close ? "close" : "far")
			}
			if .Reset in evs {
				if app.cfg.physics_thread { phys_thread_request(&app.pt, 0, true) } else { session_reset(&app.sess) }
			}
			if .Pause_Menu in evs {
				app.show_menu = true; app.paused = true
				app.menu.page = .Home; app.menu.dirty = true
			}
		}
		if content_dl_poll() {
			// Download finished: rescan so the new tracks/cars are
			// selectable immediately (no restart), preserving the
			// current selection + loaded session by id.
			sel_t_id := app.cat.tracks[app.menu.sel_track].id
			sel_c_id := app.cat.cars[app.menu.sel_car].id
			load_t_id := app.cat.tracks[app.loaded_track].id
			load_c_id := app.cat.cars[app.loaded_car].id
			new_cat := content.scan()
			if len(new_cat.tracks) > 0 && len(new_cat.cars) > 0 {
				content.destroy(app.cat)
				app.cat = new_cat
				for t, i in app.cat.tracks {
					if t.id == sel_t_id { app.menu.sel_track = i }
					if t.id == load_t_id { app.loaded_track = i }
				}
				for c, i in app.cat.cars {
					if c.id == sel_c_id { app.menu.sel_car = i }
					if c.id == load_c_id { app.loaded_car = i }
				}
				page, cursor := app.menu.page, app.menu.settings_cursor
				st, sc := app.menu.sel_track, app.menu.sel_car
				menu_destroy(&app.rend.dev, &app.menu)
				menu_init(&app.menu, app.cat, st, sc)
				app.menu.page = page
				app.menu.settings_cursor = cursor
				content_dl_set_catalog(len(app.cat.tracks), len(app.cat.cars))
				fmt.printf("[content] catalog rescanned: %d tracks %d cars\n",
					len(app.cat.tracks), len(app.cat.cars))
			} else {
				content.destroy(new_cat)
			}
			app.menu.dirty = true
		}
		app.sel_track, app.sel_car = app.menu.sel_track, app.menu.sel_car
		switch menu_action {
		case .None:
		case .Quit:
			app.running = false
		case .Content_Download:
			content_dl_start() // no-op while already running
			app.menu.dirty = true
		case .Start:
			phys_thread_stop(&app.pt)
			if session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.sel_track], &app.cat.cars[app.sel_car], &app.cfg.lighting) {
				app.loaded_track, app.loaded_car = app.sel_track, app.sel_car
				app.cfg.track_key = app.cat.tracks[app.sel_track].id
				app.cfg.car_key = app.cat.cars[app.sel_car].id
				settings_save(&app.cfg)
				if app.cfg.physics_thread { phys_thread_start(&app.pt, &app.sess) }
				app.show_menu = false
				app.paused = false
				app.accum = 0
				fmt.printf("[menu] start %s + %s\n", app.cfg.track_key, app.cfg.car_key)
			} else if session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.loaded_track], &app.cat.cars[app.loaded_car], &app.cfg.lighting) {
				if app.cfg.physics_thread { phys_thread_start(&app.pt, &app.sess) }
			} else {
				app.running = false
			}
		case .Settings_Light:
			lighting_apply_track(&app.cfg.lighting, app.sess.tr)
			scene_apply_overlay(&app.cfg.lighting, app.cfg.cli_graphics)
			session_rebake_env(&app.rend.dev, &app.sess, &app.cfg.lighting)
			app.applied_preset, app.applied_weather =
				app.cfg.lighting.preset, app.cfg.lighting.weather
			app.menu.dirty = true
		case .Settings_Reload:
			phys_thread_stop(&app.pt)
			if session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.loaded_track], &app.cat.cars[app.loaded_car], &app.cfg.lighting) {
				if app.cfg.physics_thread { phys_thread_start(&app.pt, &app.sess) }
			} else {
				app.running = false
			}
			app.menu.dirty = true
		case .Settings_LowSpec:
			// 720p window first, then renderer recreate below.
			if app.fullscreen {
				app.fullscreen = toggle_fullscreen(app.rend.window, app.fullscreen,
					&app.windowed_w, &app.windowed_h)
			}
			sdl.SetWindowSize(app.rend.window, i32(app.cfg.win_w), i32(app.cfg.win_h))
			app.windowed_w, app.windowed_h = app.cfg.win_w, app.cfg.win_h
			fallthrough
		case .Settings_Renderer:
			phys_thread_stop(&app.pt)
			app.menu.mesh_ok = false // old device buffers die with it
			sw_ok := switch_backend(&app.rend, &app.sess, app.cat, app.loaded_track, app.loaded_car,
				app.cfg.backend, app.windowed_w, app.windowed_h, app.fullscreen, &app.cfg.lighting, true)
			app.cfg.backend = app.rend.backend
			if app.cfg.physics_thread && sw_ok { phys_thread_start(&app.pt, &app.sess) }
			if !sw_ok { app.running = false }
			app.menu.dirty = true
		case .Settings_Window:
			if app.cfg.fullscreen != app.fullscreen {
				app.fullscreen = toggle_fullscreen(app.rend.window, app.fullscreen, &app.windowed_w, &app.windowed_h)
			}
			if !app.fullscreen {
				sdl.SetWindowSize(app.rend.window, i32(app.cfg.win_w), i32(app.cfg.win_h))
				app.windowed_w, app.windowed_h = app.cfg.win_w, app.cfg.win_h
			}
			app.menu.dirty = true
		}
		// Session reloads above re-ran lighting_apply_track,
		// wiping the night/fog overlay: force re-apply below.
		if menu_action == .Start || menu_action == .Settings_Reload ||
		   menu_action == .Settings_LowSpec ||
		   menu_action == .Settings_Renderer {
			app.applied_preset = "\x00force"
		}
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
			scene_apply_overlay(&app.cfg.lighting, app.cfg.cli_graphics)
			session_rebake_env(&app.rend.dev, &app.sess, &app.cfg.lighting)
			app.applied_preset, app.applied_weather =
				app.cfg.lighting.preset, app.cfg.lighting.weather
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
		audio_throttle := 0.0
		if !app.paused {
			app.accum += dt_frame
			n_steps := int(app.accum / sim.DT_500HZ)
			app.accum -= f64(n_steps) * sim.DT_500HZ
			ctrl_tmpl: sim.Control
			if !app.cfg.autopilot {
				ctrl_tmpl = read_manual_control(&app.pad_state, &app.pad_cfg)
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
			} else {
				step_physics_inline(&app.sess, n_steps, app.cfg.autopilot, ctrl_tmpl)
				rst = app.sess.car.st
				rlt = app.sess.lt
				rlast_s = app.sess.binding.last_s
			}
		} else if app.cfg.physics_thread {
			snap := phys_thread_snapshot(&app.pt)
			rst = snap.st
			rlt = snap.lt
			rlast_s = snap.last_s
		} else {
			rst = app.sess.car.st
			rlt = app.sess.lt
			rlast_s = app.sess.binding.last_s
		}
		if app.cfg.hot_reload {
			hr_speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
			fmt.printf("[hotreload] frame=%d ver=%d target_speed_scale=%.2f steer_gain=%.2f throttle_gain=%.2f speed_kmh=%.1f pos=%.1f,%.1f time=%.2f\n",
				app.frame, app.hr.version, app.hr.params.target_speed_scale, app.hr.params.steer_gain,
				app.hr.params.throttle_gain, hr_speed_kmh, rst.pos.x, rst.pos.y, rst.time)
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
			camera_close   = app.cfg.camera_close,
			use_scene      = app.use_scene,
			scene_both     = app.cfg.scene_both,
			paused         = app.paused && !app.accept.enabled,
			show_menu      = app.show_menu,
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

