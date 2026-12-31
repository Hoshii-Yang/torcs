package main

// menu_build: per-page vertex layout for the RGUI theme (split from menu.odin).

import "core:fmt"
import "core:strings"
import "core:time"
import "../content"

menu_rgui_backdrop :: proc(m: ^Menu_State) {
	// RGUI backdrop: checker + blue-violet pixel frame.
	menu_quad(m, -1, -1, 1, 1, {0.03, 0.02, 0.09})
	for gy in 0 ..< 18 {
		for gx in 0 ..< 32 {
			if (gx + gy) % 2 == 0 { continue }
			menu_quad(m, -1 + f32(gx) * 0.0625, -1 + f32(gy) * 0.111,
				-1 + f32(gx + 1) * 0.0625, -1 + f32(gy + 1) * 0.111,
				{0.07, 0.05, 0.16})
		}
	}
	// RGUI blue-violet pixel frame around the whole screen.
	menu_quad(m, -1, 0.985, 1, 1, GT_BLUE)
	menu_quad(m, -1, -1, 1, -0.985, GT_BLUE)
	menu_quad(m, -1, -1, -0.992, 1, GT_BLUE)
	menu_quad(m, 0.992, -1, 1, 1, GT_BLUE)
	menu_quad(m, -0.985, 0.965, 0.985, 0.972, GT_BLUE)
	menu_quad(m, -0.985, -0.972, 0.985, -0.965, GT_BLUE)
	menu_quad(m, -0.985, -0.972, -0.978, 0.972, GT_BLUE)
	menu_quad(m, 0.978, -0.972, 0.985, 0.972, GT_BLUE)
}

menu_build :: proc(m: ^Menu_State, cat: ^content.Catalog, cfg: ^Client_Config) {
	clear(&m.verts)
	clear(&m.indices)
	menu_apply_theme(cfg.menu_theme)
	sel_color := menu_sel_color(m)
	menu_rgui_backdrop(m)
	now := time.now()
	hh, mm, _ := time.clock_from_time(now)
	// RGUI header: plain blue-violet pixel text, double pixel frame,
	// no logo block / gradient bars (retro terminal).
	hud_text(&m.verts, &m.indices, "TORCS-ODIN", -0.94, 0.93, 0.055,
		MENU_ACCENT_LIGHT)
	hud_text(&m.verts, &m.indices,
		fmt.tprintf("%s  %02d:%02d  RGUI", MENU_VERSION, hh, mm),
		0.16, 0.93, 0.042, GT_BLUE)
	menu_quad(m, -0.94, 0.845, 0.94, 0.852, GT_BLUE)
	sel_t := cat.tracks[m.sel_track]
	sel_c := cat.cars[m.sel_car]

	switch m.page {
	case .Home:
		// RGUI home: plain pixel list, ">" cursor, no panel or
		// preview card; selection summary as terminal text.
		hud_text(&m.verts, &m.indices, "MAIN MENU", -0.88, 0.72,
			0.05, MENU_ACCENT_LIGHT)
		menu_quad(m, -0.88, 0.645, 0.88, 0.652, GT_BLUE)
		for item, i in HOME_ITEMS {
			y := 0.50 - f32(i) * 0.17
			sel_i := i == m.home_cursor
			if sel_i {
				menu_quad(m, -0.90, y - 0.085, 0.30, y + 0.035,
					{0.12, 0.08, 0.30})
				hud_text(&m.verts, &m.indices, ">", -0.88, y,
					0.06, MENU_ACCENT_LIGHT)
			}
			hud_text(&m.verts, &m.indices, item, -0.78, y, 0.055,
				sel_i ? MENU_ACCENT_LIGHT : MENU_WHITE)
		}
		line := fmt.tprintf("TRACK: %s", sel_t.name)
		if len(line) > 34 { line = line[:34] }
		hud_text(&m.verts, &m.indices, line, 0.34, 0.50, 0.038, MENU_WHITE)
		line = fmt.tprintf("CAR:   %s", sel_c.name)
		if len(line) > 34 { line = line[:34] }
		hud_text(&m.verts, &m.indices, line, 0.34, 0.40, 0.038, MENU_WHITE)
		hud_text(&m.verts, &m.indices,
			fmt.tprintf("TIME: %s / %s",
				menu_time_name(cfg.lighting.preset),
				menu_weather_name(cfg.lighting.weather)),
			0.34, 0.30, 0.036, GT_BLUE)
		hud_text(&m.verts, &m.indices,
			fmt.tprintf("CONTENT: %dT / %dC",
				len(cat.tracks), len(cat.cars)),
			0.34, 0.20, 0.036, GT_BLUE)
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		cats := tracks ? m.track_cats : m.car_cats
		sel_cat := tracks ? m.track_cat : m.car_cat
		labels := tracks ? m.track_labels : m.car_labels
		sel := tracks ? m.sel_track : m.sel_car
		list := menu_filtered(m, cat, tracks)
		title := tracks ? "TRACK SELECT" : "CAR SELECT"
		hud_text(&m.verts, &m.indices, title, -0.70, 0.735, 0.055,
			MENU_ACCENT_LIGHT)
		menu_quad(m, -0.70, 0.645, 0.94, 0.652, GT_BLUE)
		cat_name := sel_cat < 0 ? "ALL" : cats[sel_cat]
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("< %s >", strings.to_upper(cat_name, context.temp_allocator)),
			0.28, 0.735, 0.055, MENU_ACCENT_LIGHT)
		// RGUI: no panel, plain list on checkerboard
		pos := 0
		for v, i in list { if v == sel { pos = i; break } }
		start := clamp(pos - MENU_ROWS / 2, 0, max(len(list) - MENU_ROWS, 0))
		for row in 0 ..< MENU_ROWS {
			if start + row >= len(list) { break }
			idx := list[start + row]
			y := 0.52 - f32(row) * 0.078
			if idx == sel {
				menu_quad(m, -0.98, y - 0.058, 0.10, y + 0.014,
					{0.12, 0.08, 0.30})
				hud_text(&m.verts, &m.indices, ">", -0.97, y,
					0.052, MENU_ACCENT_LIGHT)
			}
			text := labels[idx]
			if len(text) > 26 { text = text[:26] }
			hud_text(&m.verts, &m.indices, text, -0.90, y, 0.048,
				idx == sel ? MENU_ACCENT_LIGHT : MENU_WHITE)
		}
		// scrollbar: track + thumb for the visible window
		if len(list) > MENU_ROWS {
			menu_quad(m, 0.105, -0.58, 0.12, 0.52, MENU_STRIPE)
			frac := f32(MENU_ROWS) / f32(len(list))
			thumb_h := 1.10 * frac
			thumb_y := 0.52 - thumb_h -
				(1.10 - thumb_h) * f32(start) / f32(len(list) - MENU_ROWS)
			menu_quad(m, 0.105, thumb_y, 0.12, thumb_y + thumb_h, sel_color)
		}
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("%d/%d", pos + 1, len(list)), -0.94, -0.72, 0.05,
			MENU_ACCENT_LIGHT)
		hud_text_bold(&m.verts, &m.indices, "PGUP/PGDN SCROLL",
			-0.55, -0.72, 0.038, MENU_DIM)
		// info card (right): RGUI top rule
		menu_quad(m, 0.16, 0.47, 0.97, 0.477, GT_BLUE)
		if tracks {
			menu_track_info(m, cat)
			name := sel_t.name
			if len(name) > 20 { name = name[:20] }
			hud_text_bold(&m.verts, &m.indices, name, 0.22, 0.42, 0.06, MENU_WHITE)
			menu_quad(m, 0.20, -0.04, 0.93, 0.32, MENU_PREVIEW_BG)
			// preview grid
			for gi in 1 ..< 4 {
				gx := 0.20 + f32(gi) * 0.1825
				menu_quad(m, gx, -0.04, gx + 0.002, 0.32, MENU_BORDER)
				gy := -0.04 + f32(gi) * 0.09
				menu_quad(m, 0.20, gy, 0.93, gy + 0.003, MENU_BORDER)
			}
			menu_draw_track_preview(m, 0.23, -0.01, 0.90, 0.29)
			if m.track_length > 0 {
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("LENGTH %.2f KM", m.track_length / 1000),
					0.22, -0.14, 0.055, MENU_WHITE)
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("TURNS %d  WIDTH %.0fM", m.track_turns, m.track_width),
					0.22, -0.26, 0.05, MENU_GREY)
			} else {
				hud_text_bold(&m.verts, &m.indices, "LENGTH --", 0.22, -0.14, 0.055, MENU_GREY)
			}
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s", strings.to_upper(sel_t.category, context.temp_allocator)),
				0.22, -0.38, 0.05, MENU_GREY)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("ID %s  SCENE %s", sel_t.id,
					sel_t.scene_path != "" ? "YES" : "NO"),
				0.22, -0.50, 0.042, MENU_DIM)
		} else {
			name := sel_c.name
			if len(name) > 20 { name = name[:20] }
			hud_text_bold(&m.verts, &m.indices, name, 0.22, 0.42, 0.06, MENU_WHITE)
			info := menu_car_info(m, cat)
			hud_text_bold(&m.verts, &m.indices, info, 0.22, 0.24, 0.040, MENU_WHITE)
			menu_spec_bar(m, "POWER", f32(m.car_hp / 700), 0.08)
			menu_spec_bar(m, "WEIGHT", f32(m.car_mass / 2000), -0.08)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s  LEN %.1fM",
					strings.to_upper(sel_c.category, context.temp_allocator),
					m.car_len),
				0.22, -0.26, 0.050, MENU_GREY)
			track_short := sel_t.name
			if len(track_short) > 10 { track_short = track_short[:10] }
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("ID %s  TRACK %s", sel_c.id, track_short),
				0.22, -0.40, 0.042, MENU_DIM)
		}
		if tracks {
			// Time/weather chips (reserved UI; parameters are the
			// settings rows, J-line extends TIME_OPTIONS).
			for chip in 0 ..< 2 {
				cx0 := chip == 0 ? f32(0.16) : f32(0.58)
				// RGUI: plain text chips, no box
				label := chip == 0 ? "TIME" : "WEATHER"
				val := settings_row_value(cfg, chip == 0 ? 8 : 9)
				hud_text_bold(&m.verts, &m.indices, label, cx0 + 0.03,
					-0.688, 0.038, MENU_DIM)
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("< %s >", val), cx0 + 0.03, -0.762, 0.042,
					MENU_WHITE)
			}
		}
	case .Settings:
		hud_text(&m.verts, &m.indices, "SETTINGS", -0.70, 0.735,
			0.055, MENU_ACCENT_LIGHT)
		menu_quad(m, -0.70, 0.645, 0.94, 0.652, GT_BLUE)
		// RGUI plain terminal list.
		for row in 0 ..< SETTINGS_ROWS {
			y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
			sel_r := row == m.settings_cursor
			if sel_r {
				menu_quad(m, -0.98, y - 0.040, 0.98, y + 0.012,
					{0.12, 0.08, 0.30})
				hud_text(&m.verts, &m.indices, ">", -0.97, y,
					0.046, MENU_ACCENT_LIGHT)
			}
			hud_text(&m.verts, &m.indices,
				settings_row_label(row), -0.90, y, 0.027,
				sel_r ? MENU_ACCENT_LIGHT : MENU_WHITE)
			val := settings_row_value(cfg, row)
			text := (row == 16 || row == 17) ? val :
				fmt.tprintf("< %s >", val)
			hud_text(&m.verts, &m.indices, text, 0.30, y,
				len(text) > 18 ? 0.023 : 0.027, GT_BLUE)
		}
		// Content-download progress under the rows/tiles.
		detail_col := MENU_ACCENT_LIGHT
		if content_dl.state == .Failed { detail_col = {0.92, 0.38, 0.32} }
		detail_y, bar_y0, bar_y1, _ := menu_settings_download_layout(cfg.menu_theme)
		hud_text(&m.verts, &m.indices, content_dl_detail(),
			-0.92, detail_y, 0.036, detail_col)
		menu_quad(m, -0.92, bar_y0, 0.92, bar_y1, MENU_STRIPE)
		frac := clamp(content_dl.percent / 100, 0, 1)
		if content_dl.state == .Done { frac = 1 }
		if frac > 0 {
			menu_quad(m, -0.92, bar_y0, -0.92 + 1.84 * frac, bar_y1,
				GT_BLUE)
		}
		menu_quad(m, -0.92, bar_y1, 0.92, bar_y1 + 0.004, MENU_BORDER)
	}
	menu_draw_back(m, cfg.menu_theme)
	// RGUI footer: blue-violet description line + plain key hints.
	menu_quad(m, -0.94, -0.845, 0.94, -0.838, GT_BLUE)
	hud_text(&m.verts, &m.indices, menu_rgui_description(m, cat),
		-0.94, -0.878, 0.036, MENU_ACCENT_LIGHT)
	hud_text(&m.verts, &m.indices,
		"UP/DN SELECT   LEFT/RIGHT CHANGE   ENTER OK   ESC BACK",
		-0.94, -0.928, 0.034, GT_BLUE)
	hud_text(&m.verts, &m.indices, MENU_VERSION, 0.70, -0.928, 0.032,
		MENU_DIM)
}
