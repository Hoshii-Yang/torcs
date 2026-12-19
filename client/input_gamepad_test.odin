package main

// Gamepad mapping tests (H line): classification of DualShock 4 /
// DualSense / Xbox 360 XInput by SDL type, USB ids and name; the
// positional mapping table for both families; dead-zone/sensitivity
// math; menu edge + stick repeat; driving edge events; input.cfg
// parsing; and an SDL virtual-joystick end-to-end check (no real
// pad needed) proving axes/buttons flow through SDL's gamepad
// mapping into pad_read/pad_control.

import "core:fmt"
import "core:strings"
import "core:testing"
import sdl "vendor:sdl3"

near :: proc(t: ^testing.T, got, want: f64, what: string) {
	testing.expectf(t, abs(got - want) < 1e-9,
		"%s: got %v want %v", what, got, want)
}

@(test)
test_pad_classify :: proc(t: ^testing.T) {
	// SDL real type is authoritative.
	testing.expect(t, pad_classify(.PS4, 0, 0, "") == .DualShock4)
	testing.expect(t, pad_classify(.PS5, 0, 0, "") == .DualSense)
	testing.expect(t, pad_classify(.XBOX360, 0, 0, "") == .Xbox360)
	testing.expect(t, pad_classify(.XBOXONE, 0, 0, "") == .Xbox_One)
	// USB id fallback (Sony / Microsoft).
	testing.expect(t, pad_classify(.STANDARD, 0x054c, 0x05c4, "") == .DualShock4) // DS4 v1
	testing.expect(t, pad_classify(.STANDARD, 0x054c, 0x09cc, "") == .DualShock4) // DS4 v2
	testing.expect(t, pad_classify(.UNKNOWN, 0x054c, 0x0ce6, "") == .DualSense)
	testing.expect(t, pad_classify(.UNKNOWN, 0x054c, 0x0df2, "") == .DualSense) // Edge
	testing.expect(t, pad_classify(.STANDARD, 0x045e, 0x028e, "") == .Xbox360) // wired
	testing.expect(t, pad_classify(.STANDARD, 0x045e, 0x0719, "") == .Xbox360) // receiver
	testing.expect(t, pad_classify(.STANDARD, 0x045e, 0x02dd, "") == .Xbox_One)
	// Name fallback (Bluetooth / clones).
	testing.expect(t, pad_classify(.UNKNOWN, 0, 0, "Sony DualSense Wireless Controller") == .DualSense)
	testing.expect(t, pad_classify(.UNKNOWN, 0, 0, "DualShock 4 Wireless Controller") == .DualShock4)
	testing.expect(t, pad_classify(.UNKNOWN, 0, 0, "Xbox 360 Controller") == .Xbox360)
	testing.expect(t, pad_classify(.UNKNOWN, 0, 0, "Generic XInput Pad") == .Xbox360)
	testing.expect(t, pad_classify(.UNKNOWN, 0, 0, "Some Pad") == .Generic)
}

@(test)
test_pad_button_labels :: proc(t: ^testing.T) {
	// Face buttons: Cross/Circle/Square/Triangle vs A/B/X/Y, same
	// positions (south/east/west/north) on both families.
	testing.expect(t, pad_button_label(.DualShock4, .South) == "CROSS")
	testing.expect(t, pad_button_label(.DualSense, .East) == "CIRCLE")
	testing.expect(t, pad_button_label(.DualShock4, .West) == "SQUARE")
	testing.expect(t, pad_button_label(.DualSense, .North) == "TRIANGLE")
	testing.expect(t, pad_button_label(.Xbox360, .South) == "A")
	testing.expect(t, pad_button_label(.Xbox360, .East) == "B")
	testing.expect(t, pad_button_label(.Xbox360, .West) == "X")
	testing.expect(t, pad_button_label(.Xbox360, .North) == "Y")
	testing.expect(t, pad_button_label(.DualShock4, .Left_Shoulder) == "L1")
	testing.expect(t, pad_button_label(.DualSense, .Right_Shoulder) == "R1")
	testing.expect(t, pad_button_label(.Xbox360, .Left_Shoulder) == "LB")
	testing.expect(t, pad_button_label(.Xbox360, .Right_Shoulder) == "RB")
	testing.expect(t, pad_button_label(.DualShock4, .Start) == "OPTIONS")
	testing.expect(t, pad_button_label(.Xbox360, .Start) == "START")
	// SDL positional table covers dpad + touchpad.
	testing.expect(t, PAD_SDL_BUTTONS[.Dpad_Up] == .DPAD_UP)
	testing.expect(t, PAD_SDL_BUTTONS[.Touchpad] == .TOUCHPAD)
}

@(test)
test_pad_deadzone_and_pedals :: proc(t: ^testing.T) {
	cfg := pad_config_defaults()
	near(t, pad_apply_deadzone(0.05, cfg.deadzone), 0, "inside dz")
	near(t, pad_apply_deadzone(1, cfg.deadzone), 1, "full still 1")
	near(t, pad_apply_deadzone(-1, cfg.deadzone), -1, "full left -1")
	mid := pad_apply_deadzone(0.54, 0.08) // (0.54-.08)/.92 = 0.5
	near(t, mid, 0.5, "rescaled mid")
	near(t, pad_apply_trigger(0.01, 0.02, 1), 0, "trigger inside dz")
	near(t, pad_apply_trigger(1, 0.02, 1), 1, "trigger full")
	near(t, pad_apply_trigger(0.51, 0.02, 2), 1, "pedal sens clamps")
}

@(test)
test_pad_control_mapping :: proc(t: ^testing.T) {
	cfg := pad_config_defaults()
	// Analog: stick right = steer right (negative), R2 throttle,
	// L2 brake -- same snapshot for DS4 and X360 kinds.
	for kind in ([?]Pad_Kind{.DualShock4, .DualSense, .Xbox360}) {
		st := Pad_State{connected = true, kind = kind,
			left_x = 1, right_trigger = 0.51, left_trigger = 0.51}
		ctrl := pad_control(&st, &cfg)
		near(t, ctrl.steer, -1, "stick right steers right")
		near(t, ctrl.throttle, 0.5, "R2/RT half throttle")
		near(t, ctrl.brake, 0.5, "L2/LT half brake")
		st.left_x = -1
		near(t, pad_control(&st, &cfg).steer, 1, "stick left steers left")
	}
	// Sensitivity + curve shape the steer output.
	cfg.steer_sensitivity = 0.5
	st := Pad_State{connected = true, left_x = 1}
	near(t, pad_control(&st, &cfg).steer, -0.5, "steer sensitivity")
	cfg = pad_config_defaults()
	cfg.steer_curve = 2
	st.left_x = 0.54 // rescaled 0.5, squared 0.25
	near(t, pad_control(&st, &cfg).steer, -0.25, "steer curve")
	cfg = pad_config_defaults()
	// Digital: dpad steer, Cross/A throttle, Circle/B ebrake,
	// Square/X clutch; right stick Y alt pedals.
	st = Pad_State{connected = true, buttons = {.Dpad_Left, .South, .East, .West}}
	ctrl := pad_control(&st, &cfg)
	near(t, ctrl.steer, 1, "dpad left")
	near(t, ctrl.throttle, 1, "south throttle")
	near(t, ctrl.ebrake, 1, "east ebrake")
	near(t, ctrl.clutch, 1, "west clutch")
	st = Pad_State{connected = true, right_y = -1}
	near(t, pad_control(&st, &cfg).throttle, 1, "right stick up throttle")
	st.right_y = 1
	near(t, pad_control(&st, &cfg).brake, 1, "right stick down brake")
	// Disconnected pad contributes nothing; merge keeps keyboard.
	st = Pad_State{}
	near(t, pad_control(&st, &cfg).throttle, 0, "disconnected")
	merged := pad_merge_control({steer = 0.3, throttle = 0.2},
		{steer = -0.9, brake = 0.7})
	near(t, merged.steer, -0.9, "merge larger steer")
	near(t, merged.throttle, 0.2, "merge keeps keyboard throttle")
	near(t, merged.brake, 0.7, "merge pad brake")
}

@(test)
test_pad_menu_and_drive_edges :: proc(t: ^testing.T) {
	// Menu table: dpad, confirm/back, tab flip, shoulder paging.
	testing.expect(t, pad_menu_key(.Dpad_Up) == sdl.K_UP)
	testing.expect(t, pad_menu_key(.Dpad_Down) == sdl.K_DOWN)
	testing.expect(t, pad_menu_key(.Dpad_Left) == sdl.K_LEFT)
	testing.expect(t, pad_menu_key(.Dpad_Right) == sdl.K_RIGHT)
	testing.expect(t, pad_menu_key(.South) == sdl.K_RETURN) // Cross/A
	testing.expect(t, pad_menu_key(.East) == sdl.K_ESCAPE)  // Circle/B
	testing.expect(t, pad_menu_key(.North) == sdl.K_TAB)    // Triangle/Y
	testing.expect(t, pad_menu_key(.Left_Shoulder) == sdl.K_PAGEUP)
	testing.expect(t, pad_menu_key(.Right_Shoulder) == sdl.K_PAGEDOWN)
	testing.expect(t, pad_menu_key(.Start) == sdl.K_RETURN)
	testing.expect(t, pad_menu_key(.West) == sdl.K_T)      // Square/X: TIME chip
	testing.expect(t, pad_menu_key(.Left_Stick) == sdl.K_W) // L3: WEATHER chip
	// Driving events: shoulders/dpad shift, Triangle/Y camera,
	// Options/Start pause, Share/Back reset.
	ev := pad_drive_events({.Right_Shoulder})
	testing.expect(t, .Gear_Up in ev && .Gear_Down not_in ev)
	ev = pad_drive_events({.Left_Shoulder, .North, .Start, .Back})
	testing.expect(t, .Gear_Down in ev && .Camera in ev &&
		.Pause_Menu in ev && .Reset in ev)
	ev = pad_drive_events({.Dpad_Up, .Touchpad})
	testing.expect(t, .Gear_Up in ev && .Pause_Menu in ev)
	// Edge tracker: held button fires once; release + press refires.
	tr: Pad_Tracker
	st := Pad_State{connected = true, buttons = {.South}}
	testing.expect(t, .South in pad_poll_edges(&tr, &st))
	testing.expect(t, pad_poll_edges(&tr, &st) == {})
	st.buttons = {}
	_ = pad_poll_edges(&tr, &st)
	st.buttons = {.South}
	testing.expect(t, .South in pad_poll_edges(&tr, &st))
	// Stick menu repeat: immediate fire, delay, then repeats;
	// neutral resets.
	tr = {}
	st = Pad_State{connected = true, left_y = 0.9}
	_ = pad_poll_edges(&tr, &st)
	testing.expect(t, pad_menu_stick_key(&tr) == sdl.K_DOWN)
	fires := 0
	for _ in 0 ..< PAD_MENU_REPEAT_DELAY + PAD_MENU_REPEAT_RATE * 2 {
		_ = pad_poll_edges(&tr, &st)
		if pad_menu_stick_key(&tr) == sdl.K_DOWN { fires += 1 }
	}
	testing.expectf(t, fires >= 2, "stick repeats, got %d", fires)
	st.left_y = 0
	_ = pad_poll_edges(&tr, &st)
	testing.expect(t, pad_menu_stick_key(&tr) == 0)
	st.left_x = -0.9
	_ = pad_poll_edges(&tr, &st)
	testing.expect(t, pad_menu_stick_key(&tr) == sdl.K_LEFT)
}

@(test)
test_pad_config_parse :: proc(t: ^testing.T) {
	cfg := pad_config_defaults()
	pad_config_parse(
		"# comment\npad_deadzone = 0.15\npad_steer_sensitivity=1.4\n" +
		"pad_steer_curve = bogus\nunknown_key = 9\n" +
		"pad_trigger_deadzone = 0.9\npad_pedal_sensitivity = 99\n", &cfg)
	near(t, cfg.deadzone, 0.15, "cfg deadzone")
	near(t, cfg.steer_sensitivity, 1.4, "cfg sensitivity")
	near(t, cfg.steer_curve, 1, "malformed keeps default")
	near(t, cfg.trigger_deadzone, 0.4, "cfg clamped high")
	near(t, cfg.pedal_sensitivity, 2.5, "cfg pedal clamped")
}

// SDL virtual gamepad: attach a virtual joystick wearing a
// DualShock 4 USB identity, give SDL a standard mapping for it,
// drive axes/buttons virtually, and read back through pad_read.
// Skips (with a log) only if SDL gamepad init is unavailable in
// the test environment.
@(test)
test_pad_virtual_gamepad :: proc(t: ^testing.T) {
	if !sdl.InitSubSystem(sdl.INIT_GAMEPAD) {
		fmt.printf("[pad-test] SDL gamepad init unavailable: %s (skip)\n",
			sdl.GetError())
		return
	}
	defer sdl.QuitSubSystem(sdl.INIT_GAMEPAD)
	desc := sdl.VirtualJoystickDesc{
		version = u32(size_of(sdl.VirtualJoystickDesc)), // SDL_INIT_INTERFACE
		type = u16(sdl.JoystickType.GAMEPAD),
		vendor_id = 0x054c, product_id = 0x09cc, // DualShock 4 v2
		naxes = 6, nbuttons = 15, nhats = 1,
		name = "Virtual DualShock 4",
	}
	id := sdl.AttachVirtualJoystick(desc)
	if id == 0 {
		fmt.printf("[pad-test] AttachVirtualJoystick failed: %s (skip)\n",
			sdl.GetError())
		return
	}
	defer sdl.DetachVirtualJoystick(id)
	// Standard mapping: buttons a/b/x/y = Cross/Circle/Square/
	// Triangle positions, shoulders, back/start, sticks, dpad hat,
	// axes left/right sticks + triggers.
	guid := sdl.GetJoystickGUIDForID(id)
	guid_buf: [64]byte
	sdl.GUIDToString(guid, cast([^]byte)&guid_buf, 64)
	mapping := fmt.tprintf(
		"%s,Virtual DualShock 4,a:b0,b:b1,x:b2,y:b3,leftshoulder:b4," +
		"rightshoulder:b5,back:b6,start:b7,leftstick:b8,rightstick:b9," +
		"dpup:h0.1,dpdown:h0.4,dpleft:h0.8,dpright:h0.2," +
		"leftx:a0,lefty:a1,rightx:a2,righty:a3,lefttrigger:a4," +
		"righttrigger:a5,platform:Linux,",
		strings.trim_right(string(guid_buf[:]), "\x00"))
	testing.expect(t, sdl.SetGamepadMapping(id, strings.clone_to_cstring(mapping, context.temp_allocator)),
		"virtual pad mapping accepted")
	testing.expect(t, sdl.IsGamepad(id), "virtual pad is a gamepad")
	gp := sdl.OpenGamepad(id)
	testing.expect(t, gp != nil, "virtual pad opens")
	if gp == nil { return }
	defer sdl.CloseGamepad(gp)
	kind := pad_kind_of(gp)
	testing.expectf(t, kind == .DualShock4,
		"virtual DS4 classified, got %v (name %s)", kind,
		sdl.GetGamepadName(gp))
	joy := sdl.GetGamepadJoystick(gp)
	// Full right stick X, half R2, Cross + R1 pressed, dpad up.
	// Trigger raw axes rest at -32768 (SDL maps -32768..32767 to
	// 0..1), so half R2 is raw 0 and idle L2 is raw -32768.
	sdl.SetJoystickVirtualAxis(joy, 0, 32767)
	sdl.SetJoystickVirtualAxis(joy, 4, -32768)
	sdl.SetJoystickVirtualAxis(joy, 5, 0)
	sdl.SetJoystickVirtualButton(joy, 0, true) // Cross/South
	sdl.SetJoystickVirtualButton(joy, 5, true) // R1
	sdl.SetJoystickVirtualHat(joy, 0, sdl.HAT_UP)
	sdl.UpdateGamepads()
	st := pad_read(gp, kind)
	testing.expect(t, st.connected)
	testing.expectf(t, st.left_x > 0.99, "left_x full, got %v", st.left_x)
	testing.expectf(t, st.right_trigger > 0.49 && st.right_trigger < 0.51,
		"R2 half, got %v", st.right_trigger)
	testing.expect(t, .South in st.buttons && .Right_Shoulder in st.buttons &&
		.Dpad_Up in st.buttons, "virtual buttons mapped")
	cfg := pad_config_defaults()
	ctrl := pad_control(&st, &cfg)
	testing.expectf(t, ctrl.steer < -0.99,
		"virtual steer right, got %v", ctrl.steer)
	near(t, ctrl.throttle, 1, "virtual Cross throttle")
	testing.expect(t, .Gear_Up in pad_drive_events({.Right_Shoulder}))
}
