package main

import "core:fmt"
import sdl "vendor:sdl3"
import "../rhi"

app_shift_gear :: proc(app: ^App_State, delta: int) {
	if app.cfg.physics_thread {
		phys_thread_request(&app.pt, delta, false)
	} else {
		session_shift_gear(&app.sess, delta)
	}
}

app_reset_session :: proc(app: ^App_State) {
	if app.cfg.physics_thread {
		phys_thread_request(&app.pt, 0, true)
	} else {
		session_reset(&app.sess)
	}
}

// Gamepad hotplug: adopt the first pad that appears,
// drop + rescan when ours is unplugged.
app_handle_gamepad_hotplug :: proc(app: ^App_State, ev: ^sdl.Event) {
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
}

// Drain SDL events for one frame and return any triggered menu action.
app_poll_events :: proc(app: ^App_State) -> Menu_Action {
	menu_action := Menu_Action.None
	ev: sdl.Event
	for sdl.PollEvent(&ev) {
		if ev.type == .QUIT { app.running = false }
		app_handle_gamepad_hotplug(app, &ev)
		// Alpha 1.0.3 touch: SDL fingers (mobile, normalized
		// coords) and desktop mouse (points -> normalized)
		// feed the same state machine; in the menu a tap/hover
		// hits menu items instead of driving buttons.
		{
			tid: i64 = -2
			tx, ty: f32
			kind := 0 // 1 down, 2 motion, 3 up, 4 cancel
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
				} else if app.pause_open {
					if i := pause_item_at(tx, ty); i >= 0 { app.pause_cursor = i }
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
					case 1: menu_drag_down(&app.menu, &app.cfg, tid, tx, ty)
					case 2: menu_drag_motion(&app.menu, app.cat, &app.cfg, tid, tx, ty)
					case 3:
						menu_action = menu_drag_up(&app.menu, app.cat, &app.cfg, tid, tx, ty)
					case 4: menu_drag_cancel(&app.menu, &app.cfg, tid)
					}
				} else if app.pause_open {
					if kind == 3 {
						if i := pause_item_at(tx, ty); i >= 0 {
							app.pause_cursor = i
							apply_pause_action(app, Pause_Action(i + 1))
						}
					}
				} else if touch_ui_active(app.cfg.lighting.touch_ui, app.touch_seen_finger) {
					layout := touch_layout(app.cfg.lighting.touch_scale)
					switch kind {
					case 1:
						tev := touch_down(&app.touch, tid, tx, ty, &layout)
						fmt.printf("[touch] down id=%d %.2f,%.2f event=%v\n", tid, tx, ty, tev)
						switch tev {
						case .Gear_Up:
							app_shift_gear(app, 1)
						case .Gear_Down:
							app_shift_gear(app, -1)
						case .Pause:
							open_pause(app)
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
		if app.pause_open {
			apply_pause_action(app, pause_handle_key(&app.pause_cursor, key))
		} else if app.show_menu {
			if key == sdl.K_B && app.menu.page == .Home {
				target := app.rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
				app.cfg.backend = target
				menu_action = .Settings_Renderer
			} else {
				menu_action = menu_handle_key(&app.menu, app.cat, &app.cfg, key)
			}
		} else {
			switch key {
			case sdl.K_ESCAPE: open_pause(app)
			case sdl.K_P: app.paused = !app.paused
			case sdl.K_M: app.show_menu = true; app.paused = true; app.pause_open = false; app.menu.page = .Home; app.menu.dirty = true
			case sdl.K_T: app.use_scene = !app.use_scene
			case sdl.K_L: app.cfg.lighting.enabled = !app.cfg.lighting.enabled
			case sdl.K_C:
				m := camera_cycle(&app.cfg)
				fmt.printf("[client] camera %s\n", camera_mode_name(m))
			case sdl.K_B:
				target := app.rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
				app_switch_backend(app, target)
			case sdl.K_R: app_reset_session(app)
			case sdl.K_E: app_shift_gear(app, 1)
			case sdl.K_Q: app_shift_gear(app, -1)
			}
		}
	}
	return menu_action
}

// Scripted menu keys and touch injection for headless flow verification.
app_apply_scripted_input :: proc(app: ^App_State, menu_action: ^Menu_Action) {
	// One menu key every 5 frames starting at frame 5.
	if len(app.script_keys) > 0 && app.frame >= 5 && (app.frame - 5) % 5 == 0 {
		idx := (app.frame - 5) / 5
		if idx < len(app.script_keys) {
			skey := app.script_keys[idx]
			if app.show_menu {
				menu_action^ = menu_handle_key(&app.menu, app.cat, &app.cfg, skey)
				fmt.printf("[menu] script key %d -> action %v page %v\n", idx, menu_action^, app.menu.page)
			} else if app.pause_open {
				pact := pause_handle_key(&app.pause_cursor, skey)
				apply_pause_action(app, pact)
				fmt.printf("[menu] script key %d (pause) -> action %v cursor %d\n", idx, pact, app.pause_cursor)
			} else if skey == sdl.K_ESCAPE {
				open_pause(app)
				fmt.printf("[menu] script key %d (race) -> pause open\n", idx)
			}
		}
	}
	// Hold virtual fingers on named buttons / tap / hover once.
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
				if app.pause_open {
					if i := pause_item_at(hx, hy); i >= 0 {
						app.pause_cursor = i
						apply_pause_action(app, Pause_Action(i + 1))
					}
				} else if app.show_menu {
					menu_action^ = menu_touch_tap(&app.menu, app.cat, &app.cfg, hx, hy)
				} else {
					if touch_down(&app.touch, 200, hx, hy, &layout) == .Pause { open_pause(app) }
				}
				fmt.printf("[touch] script tap %.2f,%.2f action=%v\n", hx, hy, menu_action^)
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
				if tev == .Pause { open_pause(app) }
				fmt.printf("[touch] script hold %s event=%v\n", tok, tev)
				fid += 1
			}
		}
	}
}

// Gamepad poll every frame (menu + driving share the edge tracker,
// input_gamepad.odin): menu = dpad/stick/face keys; driving = gear /
// camera / pause / reset edges, analog steer/pedals read later via pad_state.
app_poll_gamepad :: proc(app: ^App_State, menu_action: ^Menu_Action) {
	app.pad_state = pad_read(app.gamepad, app.pad_kind)
	pad_pressed := pad_poll_edges(&app.pad_tracker, &app.pad_state)
	if app.show_menu {
		for b in Pad_Button {
			if b in pad_pressed {
				if key := pad_menu_key(b); key != 0 {
					menu_action^ = menu_handle_key(&app.menu, app.cat, &app.cfg, key)
				}
			}
		}
		if key := pad_menu_stick_key(&app.pad_tracker); key != 0 {
			menu_action^ = menu_handle_key(&app.menu, app.cat, &app.cfg, key)
		}
	} else if app.pause_open {
		if .Pause_Menu in pad_drive_events(pad_pressed) {
			apply_pause_action(app, .Resume)
		} else {
			for b in Pad_Button {
				if b in pad_pressed {
					if key := pad_menu_key(b); key != 0 {
						apply_pause_action(app, pause_handle_key(&app.pause_cursor, key))
					}
				}
			}
		}
	} else if !app.cfg.autopilot {
		evs := pad_drive_events(pad_pressed)
		if .Gear_Up in evs { app_shift_gear(app, 1) }
		if .Gear_Down in evs { app_shift_gear(app, -1) }
		if .Camera in evs {
			m := camera_cycle(&app.cfg)
			fmt.printf("[pad] camera %s\n", camera_mode_name(m))
		}
		if .Reset in evs { app_reset_session(app) }
		if .Pause_Menu in evs {
			open_pause(app)
		}
	}
}
