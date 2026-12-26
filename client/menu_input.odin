package main

// Menu input: keyboard/gamepad key handling + mouse wheel (split from menu.odin, behaviour unchanged).

import sdl "vendor:sdl3"
import "../content"

// ---- input ----

// One menu key (keyboard keycode or gamepad mapped to keycode).
menu_handle_key :: proc(m: ^Menu_State, cat: ^content.Catalog,
	cfg: ^Client_Config, key: sdl.Keycode,
	path: string = SETTINGS_PATH) -> Menu_Action {
	m.dirty = true
	switch m.page {
	case .Home:
		switch key {
		case sdl.K_DOWN, sdl.K_RIGHT: m.home_cursor = (m.home_cursor + 1) %% len(HOME_ITEMS)
		case sdl.K_UP, sdl.K_LEFT: m.home_cursor = (m.home_cursor - 1) %% len(HOME_ITEMS)
		case sdl.K_RETURN, sdl.K_KP_ENTER:
			switch m.home_cursor {
			case 0: return .Start
			case 1: m.page = .Tracks
			case 2: m.page = .Cars
			case 3: m.page = .Settings
			case 4: return .Quit
			}
		case sdl.K_ESCAPE: return .Quit
		}
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		switch key {
		case sdl.K_DOWN: menu_move_list(m, cat, tracks, 1)
		case sdl.K_UP: menu_move_list(m, cat, tracks, -1)
		case sdl.K_PAGEDOWN: menu_move_list(m, cat, tracks, MENU_ROWS)
		case sdl.K_PAGEUP: menu_move_list(m, cat, tracks, -MENU_ROWS)
		case sdl.K_HOME: menu_move_list(m, cat, tracks, -100000)
		case sdl.K_END: menu_move_list(m, cat, tracks, 100000)
		case sdl.K_LEFT: menu_cycle_category(m, cat, tracks, -1)
		case sdl.K_RIGHT: menu_cycle_category(m, cat, tracks, 1)
		case sdl.K_T:
			// Track page time-of-day chip (J-line presets ride
			// TIME_OPTIONS/settings row 8; UI only here).
			if tracks {
				act := settings_adjust(cfg, 8, 1)
				settings_save(cfg, path)
				return act
			}
		case sdl.K_W:
			if tracks {
				act := settings_adjust(cfg, 9, 1)
				settings_save(cfg, path)
				return act
			}
		case sdl.K_TAB:
			m.page = tracks ? .Cars : .Tracks
		case sdl.K_RETURN, sdl.K_KP_ENTER:
			m.page = .Home
		case sdl.K_ESCAPE, sdl.K_BACKSPACE:
			m.page = .Home
		}
	case .Settings:
		switch key {
		case sdl.K_DOWN: m.settings_cursor = (m.settings_cursor + 1) %% SETTINGS_ROWS
		case sdl.K_UP: m.settings_cursor = (m.settings_cursor - 1) %% SETTINGS_ROWS
		case sdl.K_LEFT:
			act := settings_adjust(cfg, m.settings_cursor, -1)
			settings_save(cfg, path)
			return act
		case sdl.K_RIGHT, sdl.K_RETURN, sdl.K_KP_ENTER:
			act := settings_adjust(cfg, m.settings_cursor, 1)
			settings_save(cfg, path)
			return act
		case sdl.K_ESCAPE, sdl.K_BACKSPACE:
			m.page = .Home
		}
	}
	return .None
}

// Mouse wheel (desktop): notches scroll the list 3 rows, or move
// the home/settings cursor. Hover/click already ride the touch
// path (menu_touch_hover/tap in touch.odin, mouse = finger id).
// delta > 0 = wheel up. Returns no action: wheel never activates.
menu_wheel :: proc(m: ^Menu_State, cat: ^content.Catalog, delta: f32) {
	if delta == 0 { return }
	steps := int(delta > 0 ? delta + 0.5 : delta - 0.5)
	if steps == 0 { steps = delta > 0 ? 1 : -1 }
	m.dirty = true
	switch m.page {
	case .Home:
		m.home_cursor = clamp(m.home_cursor - steps, 0, len(HOME_ITEMS) - 1)
	case .Settings:
		m.settings_cursor = clamp(m.settings_cursor - steps, 0, SETTINGS_ROWS - 1)
	case .Tracks, .Cars:
		menu_move_list(m, cat, m.page == .Tracks, -steps * 3)
	}
}
