package main

import "core:fmt"
import sdl "vendor:sdl3"
import "../content"
import "../rhi"

// Layer night/fog overlay on top of track lighting and rebake env cubemap.
app_apply_scene_env :: proc(app: ^App_State) {
	scene_apply_overlay(&app.cfg.lighting, app.cfg.cli_graphics)
	session_rebake_env(&app.rend.dev, &app.sess, &app.cfg.lighting)
	app.applied_preset, app.applied_weather =
		app.cfg.lighting.preset, app.cfg.lighting.weather
}

app_switch_backend :: proc(app: ^App_State, target: rhi.Backend, recreate_same := false) -> bool {
	phys_thread_stop(&app.pt)
	app.menu.mesh_ok = false // old device buffers die with it
	load_ctx := make_loading_ctx(app, app.loaded_track, app.loaded_car)
	loading_progress(&load_ctx, "RELOADING...", 0.05)
	sw_ok := switch_backend(&app.rend, &app.sess, app.cat, app.loaded_track, app.loaded_car,
		target, app.windowed_w, app.windowed_h, app.fullscreen, &app.cfg.lighting, recreate_same, loading_progress, &load_ctx)
	if sw_ok { app.cfg.backend = app.rend.backend }
	if app.cfg.physics_thread && sw_ok { phys_thread_start(&app.pt, &app.sess) }
	if !sw_ok { app.running = false }
	return sw_ok
}

// Download finished: rescan so new tracks/cars are selectable immediately
// (no restart), preserving the current selection + loaded session by id.
app_rescan_catalog :: proc(app: ^App_State) {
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

app_handle_menu_action :: proc(app: ^App_State, menu_action: Menu_Action) {
	switch menu_action {
	case .None:
	case .Quit:
		app.running = false
	case .Content_Download:
		content_dl_start() // no-op while already running
		app.menu.dirty = true
	case .Start:
		phys_thread_stop(&app.pt)
		load_ctx := make_loading_ctx(app, app.sel_track, app.sel_car)
		loading_progress(&load_ctx, "LOADING...", 0.05)
		if session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.sel_track], &app.cat.cars[app.sel_car], &app.cfg.lighting, loading_progress, &load_ctx) {
			app.loaded_track, app.loaded_car = app.sel_track, app.sel_car
			app.cfg.track_key = app.cat.tracks[app.sel_track].id
			app.cfg.car_key = app.cat.cars[app.sel_car].id
			settings_save(&app.cfg)
			if app.cfg.physics_thread { phys_thread_start(&app.pt, &app.sess) }
			app.show_menu = false
			app.paused = false
			app.accum = 0
			fmt.printf("[menu] start %s + %s\n", app.cfg.track_key, app.cfg.car_key)
		} else {
			load_ctx = make_loading_ctx(app, app.loaded_track, app.loaded_car)
			loading_progress(&load_ctx, "LOADING...", 0.05)
			if session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.loaded_track], &app.cat.cars[app.loaded_car], &app.cfg.lighting, loading_progress, &load_ctx) {
				if app.cfg.physics_thread { phys_thread_start(&app.pt, &app.sess) }
			} else {
				app.running = false
			}
		}
	case .Settings_Light:
		lighting_apply_track(&app.cfg.lighting, app.sess.tr)
		app_apply_scene_env(app)
		app.menu.dirty = true
	case .Settings_Reload:
		phys_thread_stop(&app.pt)
		load_ctx := make_loading_ctx(app, app.loaded_track, app.loaded_car)
		loading_progress(&load_ctx, "RELOADING...", 0.05)
		if session_load(&app.rend.dev, &app.sess, &app.cat.tracks[app.loaded_track], &app.cat.cars[app.loaded_car], &app.cfg.lighting, loading_progress, &load_ctx) {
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
		app.menu.mesh_ok = false // old device buffers die with it
		app_switch_backend(app, app.cfg.backend, true)
		app.cfg.backend = app.rend.backend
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
}
