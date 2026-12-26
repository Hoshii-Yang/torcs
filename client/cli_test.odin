package main

import "core:testing"

@(test)
test_parse_args_default_menu :: proc(t: ^testing.T) {
	cfg := parse_args([]string{"client"})
	testing.expect(t, cfg.show_menu)
	testing.expect(t, cfg.menu_page == "")
	// Repo settings.cfg has empty track=/car=; they must not stomp defaults.
	testing.expect_value(t, cfg.track_key, "ardennen-spa")
	testing.expect_value(t, cfg.car_key, "fun-racer")

	cfg_frames := parse_args([]string{"client", "--frames", "30"})
	testing.expect(t, cfg_frames.show_menu)
}

@(test)
test_parse_args_track_car_cli_override :: proc(t: ^testing.T) {
	cfg := parse_args([]string{"client", "--track", "aalborg", "--car", "srw-kanagawa-gtr"})
	testing.expect_value(t, cfg.track_key, "aalborg")
	testing.expect_value(t, cfg.car_key, "srw-kanagawa-gtr")
}

@(test)
test_settings_track_car_empty_keeps_default :: proc(t: ^testing.T) {
	cfg := Client_Config{track_key = "ardennen-spa", car_key = "fun-racer"}
	// Pure text input: no filesystem / cwd dependence.
	settings_apply_text(&cfg, "track=\ncar=  \n")
	testing.expect_value(t, cfg.track_key, "ardennen-spa")
	testing.expect_value(t, cfg.car_key, "fun-racer")

	// Non-empty saved selection still wins.
	settings_apply_text(&cfg, "track=aalborg\ncar=srw-kanagawa-gtr\n")
	testing.expect_value(t, cfg.track_key, "aalborg")
	testing.expect_value(t, cfg.car_key, "srw-kanagawa-gtr")
}

@(test)
test_parse_args_automation_skips_menu :: proc(t: ^testing.T) {
	cases := [][]string{
		{"client", "--autopilot"},
		{"client", "--bench"},
		{"client", "--screenshot", "/tmp/shot.ppm"},
		{"client", "--record-dir", "/tmp/rec"},
		{"client", "--acceptance", "/tmp/accept.cmd"},
		{"client", "--backend-test"},
		{"client", "--list"},
		{"client", "--topdown"},
		{"client", "--touch-hold", "gas"},
	}
	for args in cases {
		cfg := parse_args(args)
		testing.expectf(t, !cfg.show_menu, "expected menu off for %v", args)
	}
}

@(test)
test_parse_args_explicit_menu_wins :: proc(t: ^testing.T) {
	cfg := parse_args([]string{"client", "--menu-script", "down,enter", "--screenshot", "/tmp/menu.ppm", "--frames", "30"})
	testing.expect(t, cfg.show_menu)

	cfg_menu := parse_args([]string{"client", "--autopilot", "--menu"})
	testing.expect(t, cfg_menu.show_menu)
}
