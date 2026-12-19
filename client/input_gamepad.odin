package main

// Gamepad input layer (H line): DualShock 4 / DualSense (PS5) and
// XInput Xbox 360 (plus Xbox One / generic SDL gamepads) through
// SDL3's standardized gamepad mapping, so both families land on the
// same positional layout (SOUTH = Cross/A, EAST = Circle/B,
// WEST = Square/X, NORTH = Triangle/Y, shoulders = L1/R1/L2/R2 or
// LB/RB/LT/RT). The mapping/edge/dead-zone logic is pure (no SDL
// state) and unit-tested in input_gamepad_test.odin, including an
// SDL virtual-joystick end-to-end check; only pad_read /
// pad_open_first / pad_kind_of touch SDL.
//
// Driving map (both families, positional):
//   left stick X / dpad L-R   steer (analog, dead-zone rescaled)
//   R2/RT                     throttle (analog)
//   L2/LT                     brake (analog)
//   right stick Y             throttle (up) / brake (down) analog alt
//   SOUTH  Cross/A            throttle (digital fallback)
//   EAST   Circle/B           handbrake
//   WEST   Square/X           clutch
//   NORTH  Triangle/Y         camera cycle close -> far -> topdown
//   R1/RB, dpad up            gear up
//   L1/LB, dpad down          gear down
//   START  Options/Menu       pause menu
//   BACK   Share/View         reset car
//   GUIDE, touchpad (PS)      pause menu
//   right-stick click         camera cycle (alt)
// Menu map: dpad + left stick (repeat), SOUTH confirm, EAST back,
// NORTH = TAB (track/car page flip), L1/R1 = page up/down in lists,
// WEST = T / L3 = W (track-page TIME / WEATHER chips),
// START confirm, BACK back.
//
// Tuning lives in input.cfg (own file: settings.cfg is rewritten
// wholesale by the menu settings save, so pad keys would be lost
// there): pad_deadzone, pad_trigger_deadzone, pad_steer_sensitivity,
// pad_steer_curve, pad_pedal_sensitivity. All clamped on load.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import "../sim"

INPUT_CFG_PATH :: "input.cfg"

Pad_Kind :: enum {
	None,
	DualShock4, // PS4
	DualSense,  // PS5
	Xbox360,    // XInput 360
	Xbox_One,
	Generic,
}

pad_kind_name :: proc(kind: Pad_Kind) -> string {
	switch kind {
	case .None: return "NONE"
	case .DualShock4: return "DUALSHOCK 4 (PS4)"
	case .DualSense: return "DUALSENSE (PS5)"
	case .Xbox360: return "XBOX 360 (XINPUT)"
	case .Xbox_One: return "XBOX ONE"
	case .Generic: return "GENERIC GAMEPAD"
	}
	return "GENERIC GAMEPAD"
}

// Positional buttons, mirroring SDL GamepadButton order for the
// subset we use (index into PAD_SDL_BUTTONS).
Pad_Button :: enum {
	South, East, West, North,
	Back, Guide, Start,
	Left_Stick, Right_Stick,
	Left_Shoulder, Right_Shoulder,
	Dpad_Up, Dpad_Down, Dpad_Left, Dpad_Right,
	Touchpad,
}

PAD_SDL_BUTTONS := [Pad_Button]sdl.GamepadButton{
	.South = .SOUTH, .East = .EAST, .West = .WEST, .North = .NORTH,
	.Back = .BACK, .Guide = .GUIDE, .Start = .START,
	.Left_Stick = .LEFT_STICK, .Right_Stick = .RIGHT_STICK,
	.Left_Shoulder = .LEFT_SHOULDER, .Right_Shoulder = .RIGHT_SHOULDER,
	.Dpad_Up = .DPAD_UP, .Dpad_Down = .DPAD_DOWN,
	.Dpad_Left = .DPAD_LEFT, .Dpad_Right = .DPAD_RIGHT,
	.Touchpad = .TOUCHPAD,
}

// Human label per family: Cross/Circle/Square/Triangle + L1/R1/L2/R2
// on PlayStation pads, A/B/X/Y + LB/RB/LT/RT on Xbox pads.
pad_button_label :: proc(kind: Pad_Kind, b: Pad_Button) -> string {
	ps := kind == .DualShock4 || kind == .DualSense
	switch b {
	case .South: return ps ? "CROSS" : "A"
	case .East: return ps ? "CIRCLE" : "B"
	case .West: return ps ? "SQUARE" : "X"
	case .North: return ps ? "TRIANGLE" : "Y"
	case .Left_Shoulder: return ps ? "L1" : "LB"
	case .Right_Shoulder: return ps ? "R1" : "RB"
	case .Back: return kind == .DualSense ? "CREATE" : ps ? "SHARE" : "BACK"
	case .Start: return ps ? "OPTIONS" : "START"
	case .Guide: return ps ? "PS" : "GUIDE"
	case .Left_Stick: return ps ? "L3" : "LS"
	case .Right_Stick: return ps ? "R3" : "RS"
	case .Dpad_Up: return "DPAD UP"
	case .Dpad_Down: return "DPAD DOWN"
	case .Dpad_Left: return "DPAD LEFT"
	case .Dpad_Right: return "DPAD RIGHT"
	case .Touchpad: return "TOUCHPAD"
	}
	return ""
}

// Classify a pad. SDL's real type is authoritative when known
// (PS4/PS5/XBOX360/...); vendor/product and name are fallbacks for
// pads SDL reports as STANDARD/UNKNOWN (e.g. some Bluetooth DS4s
// and XInput clones). Pure: unit-tested with real USB ids.
pad_classify :: proc(sdl_type: sdl.GamepadType, vendor, product: u16,
	name: string) -> Pad_Kind {
	switch sdl_type {
	case .PS4: return .DualShock4
	case .PS5: return .DualSense
	case .XBOX360: return .Xbox360
	case .XBOXONE: return .Xbox_One
	case .UNKNOWN, .STANDARD, .PS3, .NINTENDO_SWITCH_PRO,
	     .NINTENDO_SWITCH_JOYCON_LEFT, .NINTENDO_SWITCH_JOYCON_RIGHT,
	     .NINTENDO_SWITCH_JOYCON_PAIR, .GAMECUBE, .STEAM, .COUNT:
	}
	// Sony 0x054c: DS4 v1 0x05c4, DS4 v2 0x09cc, DS4 USB dongle
	// 0x0ba0, DualSense 0x0ce6, DualSense Edge 0x0df2.
	if vendor == 0x054c {
		switch product {
		case 0x05c4, 0x09cc, 0x0ba0: return .DualShock4
		case 0x0ce6, 0x0df2: return .DualSense
		}
	}
	// Microsoft 0x045e: Xbox 360 wired 0x028e, wireless receiver
	// 0x0719, Xbox One 0x02d1/0x02dd/0x02e3, Series 0x0b12.
	if vendor == 0x045e {
		switch product {
		case 0x028e, 0x0719, 0x028f, 0x02a1: return .Xbox360
		case 0x02d1, 0x02dd, 0x02e3, 0x0b12: return .Xbox_One
		}
	}
	lower := strings.to_lower(name, context.temp_allocator)
	switch {
	case strings.contains(lower, "dualsense"):
		return .DualSense
	case strings.contains(lower, "dualshock 4"),
	     strings.contains(lower, "dualshock4"):
		return .DualShock4
	case strings.contains(lower, "xbox 360"),
	     strings.contains(lower, "x-box 360"):
		return .Xbox360
	case strings.contains(lower, "xbox one"),
	     strings.contains(lower, "xbox series"):
		return .Xbox_One
	case strings.contains(lower, "xinput"):
		return .Xbox360
	}
	return .Generic
}

// One frame of pad state, normalized: sticks -1..1 (y down, SDL
// convention), triggers 0..1.
Pad_State :: struct {
	connected: bool,
	kind:      Pad_Kind,
	left_x, left_y:   f64,
	right_x, right_y: f64,
	left_trigger:     f64, // L2/LT brake
	right_trigger:    f64, // R2/RT throttle
	buttons:   bit_set[Pad_Button],
}

Pad_Config :: struct {
	deadzone:          f64, // stick radial-ish axial dead zone 0..0.4
	trigger_deadzone:  f64, // 0..0.4
	steer_sensitivity: f64, // 0.2..2.5 multiplier after curve
	steer_curve:       f64, // 0.5..3 exponent (1 = linear)
	pedal_sensitivity: f64, // 0.2..2.5 for triggers/right stick
}

pad_config_defaults :: proc() -> Pad_Config {
	return {deadzone = 0.08, trigger_deadzone = 0.02,
		steer_sensitivity = 1, steer_curve = 1, pedal_sensitivity = 1}
}

pad_config_clamp :: proc(c: ^Pad_Config) {
	c.deadzone = clamp(c.deadzone, 0, 0.4)
	c.trigger_deadzone = clamp(c.trigger_deadzone, 0, 0.4)
	c.steer_sensitivity = clamp(c.steer_sensitivity, 0.2, 2.5)
	c.steer_curve = clamp(c.steer_curve, 0.5, 3)
	c.pedal_sensitivity = clamp(c.pedal_sensitivity, 0.2, 2.5)
}

// Parse input.cfg text (key=value, # comments, unknown keys ignored,
// malformed values keep the previous/default value). Pure.
pad_config_parse :: proc(text: string, cfg: ^Pad_Config) {
	for line in strings.split_lines(text, context.temp_allocator) {
		line := strings.trim_space(line)
		if line == "" || strings.has_prefix(line, "#") { continue }
		eq := strings.index_byte(line, '=')
		if eq < 0 { continue }
		key := strings.trim_space(line[:eq])
		val, ok := strconv.parse_f64(strings.trim_space(line[eq + 1:]))
		if !ok { continue }
		switch key {
		case "pad_deadzone": cfg.deadzone = val
		case "pad_trigger_deadzone": cfg.trigger_deadzone = val
		case "pad_steer_sensitivity": cfg.steer_sensitivity = val
		case "pad_steer_curve": cfg.steer_curve = val
		case "pad_pedal_sensitivity": cfg.pedal_sensitivity = val
		}
	}
	pad_config_clamp(cfg)
}

pad_config_load :: proc(path := INPUT_CFG_PATH) -> Pad_Config {
	cfg := pad_config_defaults()
	if data, err := os.read_entire_file(path, context.temp_allocator);
	   err == nil {
		pad_config_parse(string(data), &cfg)
		fmt.printf("[pad] %s: deadzone=%.2f trigger_dz=%.2f steer_sens=%.2f curve=%.2f pedal_sens=%.2f\n",
			path, cfg.deadzone, cfg.trigger_deadzone,
			cfg.steer_sensitivity, cfg.steer_curve, cfg.pedal_sensitivity)
	}
	return cfg
}

// Axial dead zone with rescaling so output still spans 0..1.
pad_apply_deadzone :: proc(v, deadzone: f64) -> f64 {
	a := abs(v)
	if a <= deadzone { return 0 }
	return math.copy_sign((a - deadzone) / (1 - deadzone), v)
}

pad_apply_trigger :: proc(v, deadzone, sensitivity: f64) -> f64 {
	if v <= deadzone { return 0 }
	return clamp((v - deadzone) / (1 - deadzone) * sensitivity, 0, 1)
}

// Analog driving control from a pad snapshot (header map). Steer
// sign: sim positive = left, stick right = positive x, so negate.
pad_control :: proc(st: ^Pad_State, cfg: ^Pad_Config) -> sim.Control {
	ctrl: sim.Control
	if !st.connected { return ctrl }
	sx := pad_apply_deadzone(clamp(st.left_x, -1, 1), cfg.deadzone)
	if sx != 0 {
		curved := math.copy_sign(math.pow(abs(sx), cfg.steer_curve), sx)
		ctrl.steer = clamp(-curved * cfg.steer_sensitivity, -1, 1)
	}
	if .Dpad_Left in st.buttons { ctrl.steer = 1 }
	if .Dpad_Right in st.buttons { ctrl.steer = -1 }
	ctrl.throttle = pad_apply_trigger(st.right_trigger,
		cfg.trigger_deadzone, cfg.pedal_sensitivity)
	ctrl.brake = pad_apply_trigger(st.left_trigger,
		cfg.trigger_deadzone, cfg.pedal_sensitivity)
	// Right stick Y alt pedals: up = throttle, down = brake.
	ry := pad_apply_deadzone(clamp(st.right_y, -1, 1), cfg.deadzone)
	if ry < 0 {
		ctrl.throttle = max(ctrl.throttle,
			clamp(-ry * cfg.pedal_sensitivity, 0, 1))
	} else if ry > 0 {
		ctrl.brake = max(ctrl.brake,
			clamp(ry * cfg.pedal_sensitivity, 0, 1))
	}
	if .South in st.buttons { ctrl.throttle = 1 }
	if .East in st.buttons { ctrl.ebrake = 1 }
	if .West in st.buttons { ctrl.clutch = 1 }
	return ctrl
}

// Merge pad into keyboard control: pedals/ebrake/clutch take the
// max, steering takes the larger magnitude (same rule as touch).
pad_merge_control :: proc(base, pad: sim.Control) -> sim.Control {
	out := base
	out.throttle = max(base.throttle, pad.throttle)
	out.brake = max(base.brake, pad.brake)
	out.ebrake = max(base.ebrake, pad.ebrake)
	out.clutch = max(base.clutch, pad.clutch)
	if abs(pad.steer) > abs(base.steer) { out.steer = pad.steer }
	return out
}

// Edge tracker shared by menu + driving so a button held across a
// mode switch does not fire a stale edge on the other side. Poll
// once per frame regardless of mode; interpret `pressed` per mode.
Pad_Tracker :: struct {
	prev:          bit_set[Pad_Button],
	stick_dir:     int, // -1 up, 0 neutral, 1 down (menu repeat)
	stick_x_dir:   int, // -1 left, 0 neutral, 1 right
	repeat_frames: int, // frames until next stick repeat
	stick_fired:   bool, // first tilt fired; next wait is the delay
}

PAD_MENU_STICK_THRESHOLD :: 0.6
PAD_MENU_REPEAT_DELAY :: 16 // frames before first repeat (~0.27s)
PAD_MENU_REPEAT_RATE :: 6   // frames between repeats (~0.1s)

// Returns buttons newly pressed this frame. Stick repeat state is
// advanced here; read it via pad_menu_stick_key after polling.
pad_poll_edges :: proc(tr: ^Pad_Tracker, st: ^Pad_State) -> bit_set[Pad_Button] {
	pressed := st.buttons - tr.prev
	tr.prev = st.buttons
	dir := 0
	if st.left_y > PAD_MENU_STICK_THRESHOLD { dir = 1 }
	if st.left_y < -PAD_MENU_STICK_THRESHOLD { dir = -1 }
	xdir := 0
	if st.left_x > PAD_MENU_STICK_THRESHOLD { xdir = 1 }
	if st.left_x < -PAD_MENU_STICK_THRESHOLD { xdir = -1 }
	if dir != tr.stick_dir || xdir != tr.stick_x_dir {
		tr.stick_dir, tr.stick_x_dir = dir, xdir
		tr.repeat_frames = 0 // fire immediately on a fresh tilt
		tr.stick_fired = false
	} else if tr.repeat_frames > 0 {
		tr.repeat_frames -= 1
	}
	return pressed
}

// Menu key from the left stick this frame (0 = none), with
// initial-delay + repeat. Call only in menu mode, after
// pad_poll_edges; consumes the repeat slot when it fires.
pad_menu_stick_key :: proc(tr: ^Pad_Tracker) -> sdl.Keycode {
	if tr.stick_dir == 0 && tr.stick_x_dir == 0 { return 0 }
	if tr.repeat_frames > 0 { return 0 }
	// First fire after a fresh tilt gets the long delay, then rate.
	tr.repeat_frames = tr.stick_fired ? PAD_MENU_REPEAT_RATE : PAD_MENU_REPEAT_DELAY
	tr.stick_fired = true
	if tr.stick_dir != 0 {
		return tr.stick_dir > 0 ? sdl.K_DOWN : sdl.K_UP
	}
	return tr.stick_x_dir > 0 ? sdl.K_RIGHT : sdl.K_LEFT
}

// Menu key for a newly pressed button (0 = not a menu button).
pad_menu_key :: proc(b: Pad_Button) -> sdl.Keycode {
	switch b {
	case .Dpad_Up: return sdl.K_UP
	case .Dpad_Down: return sdl.K_DOWN
	case .Dpad_Left: return sdl.K_LEFT
	case .Dpad_Right: return sdl.K_RIGHT
	case .South, .Start: return sdl.K_RETURN
	case .East, .Back: return sdl.K_ESCAPE
	case .North: return sdl.K_TAB
	case .Left_Shoulder: return sdl.K_PAGEUP
	case .Right_Shoulder: return sdl.K_PAGEDOWN
	case .West: return sdl.K_T // Square/X: TIME chip (track page)
	case .Left_Stick: return sdl.K_W // L3: WEATHER chip (track page)
	case .Guide, .Right_Stick, .Touchpad:
	}
	return 0
}

Pad_Drive_Event :: enum {
	Gear_Up, Gear_Down, Camera, Pause_Menu, Reset,
}

// Driving edge events from newly pressed buttons (header map).
pad_drive_events :: proc(pressed: bit_set[Pad_Button]) -> bit_set[Pad_Drive_Event] {
	ev: bit_set[Pad_Drive_Event]
	if .Right_Shoulder in pressed || .Dpad_Up in pressed {
		ev += {.Gear_Up}
	}
	if .Left_Shoulder in pressed || .Dpad_Down in pressed {
		ev += {.Gear_Down}
	}
	if .North in pressed || .Right_Stick in pressed {
		ev += {.Camera}
	}
	if .Start in pressed || .Guide in pressed || .Touchpad in pressed {
		ev += {.Pause_Menu}
	}
	if .Back in pressed { ev += {.Reset} }
	return ev
}

// ---- SDL side ----

// Settings-page display line, updated on connect/disconnect by
// main (menu.odin only reads it). Owned clone or "".
pad_display: string

pad_set_display :: proc(kind: Pad_Kind, name: string) {
	delete(pad_display)
	if kind == .None {
		pad_display = strings.clone("NONE")
	} else if name != "" {
		pad_display = fmt.aprintf("%s - %s", pad_kind_name(kind), name)
		if len(pad_display) > 34 { pad_display = pad_display[:34] }
	} else {
		pad_display = strings.clone(pad_kind_name(kind))
	}
}

pad_kind_of :: proc(gamepad: ^sdl.Gamepad) -> Pad_Kind {
	if gamepad == nil { return .None }
	// Real type distinguishes PS4/PS5/X360 even when a mapping
	// remaps the pad to a standard layout.
	return pad_classify(sdl.GetRealGamepadType(gamepad),
		u16(sdl.GetGamepadVendor(gamepad)),
		u16(sdl.GetGamepadProduct(gamepad)),
		string(sdl.GetGamepadName(gamepad)))
}

// Open the first connected gamepad (hotplug re-scan uses this too).
pad_open_first :: proc() -> ^sdl.Gamepad {
	count: i32
	ids := sdl.GetGamepads(&count)
	if ids == nil { return nil }
	defer sdl.free(ids)
	for i in 0 ..< count {
		if gp := sdl.OpenGamepad(ids[i]); gp != nil { return gp }
	}
	return nil
}

pad_read :: proc(gamepad: ^sdl.Gamepad, kind: Pad_Kind) -> Pad_State {
	st := Pad_State{kind = kind}
	if gamepad == nil { return st }
	st.connected = true
	st.left_x = f64(sdl.GetGamepadAxis(gamepad, .LEFTX)) / 32768
	st.left_y = f64(sdl.GetGamepadAxis(gamepad, .LEFTY)) / 32768
	st.right_x = f64(sdl.GetGamepadAxis(gamepad, .RIGHTX)) / 32768
	st.right_y = f64(sdl.GetGamepadAxis(gamepad, .RIGHTY)) / 32768
	st.left_trigger = f64(sdl.GetGamepadAxis(gamepad, .LEFT_TRIGGER)) / 32768
	st.right_trigger = f64(sdl.GetGamepadAxis(gamepad, .RIGHT_TRIGGER)) / 32768
	for b in Pad_Button {
		if sdl.GetGamepadButton(gamepad, PAD_SDL_BUTTONS[b]) {
			st.buttons += {b}
		}
	}
	return st
}
