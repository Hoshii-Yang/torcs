package main

import "core:testing"
import "core:fmt"
import "core:os"
import "core:strings"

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
test_settings_clamp_bounds :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	settings_apply_text(&cfg, "shadows=65536\nmsaa=99\naniso=99\nreflections=99\nbloom=-5\n")
	testing.expect(t, cfg.lighting.shadow_size == 2048)
	testing.expect(t, cfg.lighting.msaa == 8)
	testing.expect(t, cfg.lighting.aniso == 16)
	testing.expect(t, cfg.lighting.reflections == 2)
	testing.expect(t, cfg.lighting.bloom == 0)
}

@(test)
test_settings_parse_failure_keeps_old :: proc(t: ^testing.T) {
	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	settings_apply_text(&cfg, "shadows=1024\nreflections=0.75\n")
	settings_apply_text(&cfg, "shadows=abc\nreflections=xyz\n")
	testing.expect(t, cfg.lighting.shadow_size == 1024)
	testing.expect(t, cfg.lighting.reflections == 0.75)
}

@(test)
test_settings_roundtrip_preserves_keys_atomic :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/torcs-odin-settings-%d.cfg", os.get_pid())
	tmp_path := fmt.tprintf("%s.tmp", path)
	defer os.remove(path)
	initial := "preset=low\ndynamic_res=on\ndyn_target_ms=25.0\ncustom_key=hello\n"
	testing.expect(t, os.write_entire_file(path, transmute([]byte)initial) == nil)

	cfg: Client_Config
	cfg.lighting = lighting_defaults()
	cfg.dyn_res = true
	cfg.dyn_target_ms = 25
	cfg.lighting.shadow_size = 1024
	cfg.lighting.msaa = 4
	cfg.lighting.aniso = 8
	cfg.lighting.reflections = 1.25
	cfg.lighting.bloom = 0.5
	settings_save(&cfg, path)

	testing.expect(t, !os.exists(tmp_path))
	data, err := os.read_entire_file(path, context.temp_allocator)
	testing.expect(t, err == nil)
	text := string(data)
	testing.expect(t, strings.contains(text, "dynamic_res=on\n"))
	testing.expect(t, strings.contains(text, "dyn_target_ms=25.0\n"))
	testing.expect(t, strings.contains(text, "custom_key=hello\n"))
	testing.expect(t, strings.count(text, "dynamic_res=") == 1)

	loaded: Client_Config
	loaded.lighting = lighting_defaults()
	settings_apply_text(&loaded, text)
	testing.expect(t, loaded.lighting.shadow_size == cfg.lighting.shadow_size)
	testing.expect(t, loaded.lighting.msaa == cfg.lighting.msaa)
	testing.expect(t, loaded.lighting.aniso == cfg.lighting.aniso)
	testing.expect(t, loaded.lighting.reflections == cfg.lighting.reflections)
	testing.expect(t, loaded.lighting.bloom == cfg.lighting.bloom)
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
