package main

// App_State: long-lived client state that used to be ~45 locals in
// main() (split 2026-12-20, behaviour unchanged). main() owns one
// App_State on the stack; helpers below were moved verbatim from
// main.odin. Field order follows init order in main().

import "core:c"
import "core:fmt"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import "../content"
import "../race"
import "../rhi"
import "../sim"
import "../track"

App_State :: struct {
	cfg:              Client_Config,
	cat:              ^content.Catalog,
	sel_track:        int,
	sel_car:          int,
	win_w:            int,
	win_h:            int,
	windowed_w:       int,
	windowed_h:       int,
	fullscreen:       bool,
	backend:          rhi.Backend,
	rend:             Renderer,
	pad_cfg:          Pad_Config,
	gamepad:          ^sdl.Gamepad,
	pad_kind:         Pad_Kind,
	pad_state:        Pad_State,
	pad_tracker:      Pad_Tracker,
	kbd_steer:        f64,
	last_speed_ms:    f64,
	rumble_active:    bool,
	seen_reset_seq:   u32,
	sess:             Session,
	loaded_track:     int,
	loaded_car:       int,
	gw:               Graphics_Watcher,
	sw:               Shader_Watcher,
	applied_preset:   string,
	applied_weather:  string,
	dyn:              Dyn_Res,
	hr:               Hot_Reload,
	accept:           Acceptance,
	accept_busy:      bool,
	pt:               Phys_Thread,
	show_menu:        bool,
	use_scene:        bool,
	paused:           bool,
	pause_open:       bool,
	pause_cursor:     int, // 0 resume 1 restart 2 settings 3 quit to menu
	menu:             Menu_State,
	script_keys:      [dynamic]sdl.Keycode,
	touch:            Touch_State,
	touch_seen_finger: bool,
	win_pts_w:        int,
	win_pts_h:        int,
	frame_ms_total:   f64,
	fps_ema:          f64,
	delta_trk:        race.Delta_Tracker,
	delta_val:        f64,
	delta_ok:         bool,
	accum:            f64,
	last_ticks:       u64,
	frame:            int,
	running:          bool,
}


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
// Keyboard steering applies a smooth ramp and speed-sensitive authority
// clamp so highway driving stays controllable; analog gamepad stick is
// merged directly without keyboard damping.
// Pure keyboard steering step: speed-sensitive authority clamp + smooth ramp.
kbd_steer_step :: proc(raw_steer, speed_ms, dt, cur: f64) -> f64 {
	speed_scale := clamp(1.0 - max(speed_ms - 12.0, 0.0) / 70.0, 0.35, 1.0)
	target := raw_steer * speed_scale
	rate: f64 = raw_steer == 0 || (raw_steer * cur < 0) ? 8.5 : 5.5
	step := rate * clamp(dt, 0.0, 0.1)
	diff := target - cur
	if diff > step { return cur + step }
	if diff < -step { return cur - step }
	return target
}

read_manual_control :: proc(pad: ^Pad_State, pad_cfg: ^Pad_Config,
	speed_ms: f64, dt: f64, kbd_steer: ^f64) -> sim.Control {
	ctrl: sim.Control
	keys := sdl.GetKeyboardState(nil)
	if keys[sdl.Scancode.W] || keys[sdl.Scancode.UP] { ctrl.throttle = 1 }
	if keys[sdl.Scancode.S] || keys[sdl.Scancode.DOWN] { ctrl.brake = 1 }
	raw_steer: f64 = 0
	if keys[sdl.Scancode.A] || keys[sdl.Scancode.LEFT] { raw_steer += 1 }
	if keys[sdl.Scancode.D] || keys[sdl.Scancode.RIGHT] { raw_steer -= 1 }
	if keys[sdl.Scancode.SPACE] { ctrl.ebrake = 1 }

	kbd_steer^ = kbd_steer_step(raw_steer, speed_ms, dt, kbd_steer^)
	ctrl.steer = kbd_steer^
	return pad_merge_control(ctrl, pad_control(pad, pad_cfg))
}

step_physics_inline :: proc(sess: ^Session, n_steps: int, autopilot: bool, ctrl_tmpl: sim.Control) -> (frame_col: int, max_susp_v: f64) {
	for _ in 0 ..< n_steps {
		ctrl: sim.Control
		if autopilot {
			ctrl = race.driver_control(&sess.driver, sess.tr, &sess.car)
		} else {
			ctrl = player_gear_step(sess, ctrl_tmpl, sess.auto_gear)
		}
		if sess.launch < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
		else if sess.launch < 600 { ctrl.clutch = 1 - f64(sess.launch - 100) / 500 }
		sess.launch += 1
		sess.last_ctrl = ctrl
		sim.step(&sess.car, ctrl, sim.DT_500HZ)
		frame_col |= sess.car.st.collision
		for w in sess.car.st.wheels {
			sv := abs(w.susp.v)
			if sv > max_susp_v { max_susp_v = sv }
		}
	}
	if n_steps > 0 {
		q := track.query(sess.tr, sess.car.st.pos.x, sess.car.st.pos.y, sess.binding.last_s)
		race.lap_update(&sess.lt, q.s, sess.tr.total_length, sess.car.st.time)
	}
	return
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
