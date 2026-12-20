package main

// menu_build: per-page vertex layout for all themes (split from menu.odin, behaviour unchanged).

import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"
import "../content"

menu_build :: proc(m: ^Menu_State, cat: ^content.Catalog, cfg: ^Client_Config) {
	clear(&m.verts)
	clear(&m.indices)
	menu_apply_theme(cfg.menu_theme)
	sel_color := menu_sel_color(m)
	// Backdrop per theme: XMB gradient+bands+waves, RGUI checker,
	// Metro flat.
	if cfg.menu_theme == 1 {
		menu_quad(m, -1, -1, 1, 1, {0, 0, 0})
		for gy in 0 ..< 18 {
			for gx in 0 ..< 32 {
				if (gx + gy) % 2 == 0 { continue }
				menu_quad(m, -1 + f32(gx) * 0.0625, -1 + f32(gy) * 0.111,
					-1 + f32(gx + 1) * 0.0625, -1 + f32(gy + 1) * 0.111,
					{0.05, 0.05, 0.05})
			}
		}
		// RGUI green pixel frame around the whole screen.
		menu_quad(m, -1, 0.985, 1, 1, GT_BLUE)
		menu_quad(m, -1, -1, 1, -0.985, GT_BLUE)
		menu_quad(m, -1, -1, -0.992, 1, GT_BLUE)
		menu_quad(m, 0.992, -1, 1, 1, GT_BLUE)
	} else if cfg.menu_theme == 2 {
		menu_quad(m, -1, -1, 1, 1, {0.04, 0.04, 0.06})
	} else {
		menu_grad_quad(m, -1, -1, 1, 1, {0.015, 0.03, 0.07},
			{0.06, 0.12, 0.26})
		for i in 0 ..< 3 {
			bx := 0.25 + f32(i) * 0.28
			c := menu_lerp_color({0.05, 0.10, 0.22}, {0.10, 0.22, 0.45},
				f32(i) / 2)
			menu_tri(m, {bx, -1}, {bx + 0.55, 1}, {bx + 0.75, 1}, c)
			menu_tri(m, {bx, -1}, {bx + 0.75, 1}, {bx + 0.20, -1}, c)
		}
		shx := -1.4 + f32(m.anim % 360) / 360 * 2.8
		menu_tri(m, {shx, -1}, {shx + 0.5, 1}, {shx + 0.62, 1},
			{0.08, 0.16, 0.34})
		menu_tri(m, {shx, -1}, {shx + 0.62, 1}, {shx + 0.12, -1},
			{0.08, 0.16, 0.34})
		// XMB waves: two drifting sine ribbons
		for wave in 0 ..< 2 {
			base_y := -0.25 + f32(wave) * 0.35
			col := wave == 0 ? [3]f32{0.12, 0.30, 0.65} :
				[3]f32{0.08, 0.20, 0.48}
			prev_x, prev_y := f32(-1), base_y
			for i in 1 ..= 40 {
				x := -1 + f32(i) * 0.05
				y := base_y + 0.10 * math.sin(x * 2.2 +
					f32(m.anim) * 0.02 + f32(wave) * 1.7)
				menu_line(m, prev_x, prev_y, x, y, 0.008, col)
				prev_x, prev_y = x, y
			}
		}
	}
	now := time.now()
	hh, mm, _ := time.clock_from_time(now)
	if cfg.menu_theme == 1 {
		// RGUI header: plain green pixel text, double pixel frame,
		// no logo block / gradient bars (retro terminal).
		menu_quad(m, -0.985, 0.965, 0.985, 0.972, GT_BLUE)
		menu_quad(m, -0.985, -0.972, 0.985, -0.965, GT_BLUE)
		menu_quad(m, -0.985, -0.972, -0.978, 0.972, GT_BLUE)
		menu_quad(m, 0.978, -0.972, 0.985, 0.972, GT_BLUE)
		hud_text(&m.verts, &m.indices, "TORCS-ODIN", -0.94, 0.93, 0.055,
			MENU_ACCENT_LIGHT)
		hud_text(&m.verts, &m.indices,
			fmt.tprintf("%s  %02d:%02d  RGUI", MENU_VERSION, hh, mm),
			0.16, 0.93, 0.042, GT_BLUE)
		menu_quad(m, -0.94, 0.845, 0.94, 0.852, GT_BLUE)
	} else {
		menu_grad_quad(m, -1, 0.78, 1, 1, MENU_PANEL_BOT, MENU_PANEL_TOP)
		menu_grad_quad(m, -1, 0.755, 1, 0.78, GT_BLUE, MENU_ACCENT_LIGHT)
		menu_grad_quad(m, -1, -1, 1, -0.88, MENU_PANEL_BOT, MENU_PANEL_TOP)
		menu_quad(m, -1, -0.885, 1, -0.88, GT_BLUE)
		menu_tri(m, {-1, 0.78}, {-0.18, 0.78}, {-0.30, 1}, GT_BLUE)
		menu_tri(m, {-1, 0.78}, {-0.30, 1}, {-1, 1}, GT_BLUE)
		hud_text_bold(&m.verts, &m.indices, "TORCS-ODIN", -0.955, 0.945, 0.10,
			{0.02, 0.05, 0.12})
		hud_text_bold(&m.verts, &m.indices, "TORCS-ODIN", -0.96, 0.95, 0.10, MENU_WHITE)
		hud_text_bold(&m.verts, &m.indices, MENU_VERSION, 0.46, 0.95, 0.05,
			MENU_ACCENT_LIGHT)
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("%02d:%02d  %s", hh, mm, menu_theme_name(cfg.menu_theme)),
			0.46, 0.875, 0.038, MENU_DIM)
	}
	sel_t := cat.tracks[m.sel_track]
	sel_c := cat.cars[m.sel_car]

	switch m.page {
	case .Home:
		if cfg.menu_theme == 2 {
			// Metro: big flat tiles, white labels, accent = selected
			menu_track_info(m, cat)
			_ = menu_car_info(m, cat)
			tile_cols := [?][3]f32{{0.0, 0.47, 0.84}, {0.10, 0.55, 0.75},
				{0.15, 0.40, 0.80}, {0.25, 0.25, 0.30}, {0.35, 0.12, 0.16}}
			for item, i in HOME_ITEMS {
				x0, y0, x1, y1 := menu_home_rect(2, i)
				col := tile_cols[i]
				if i == m.home_cursor {
					col = menu_lerp_color(col, MENU_WHITE, 0.18 + 0.12 * menu_pulse(m))
				}
				menu_quad(m, x0, y0, x1, y1, col)
				if i == m.home_cursor {
					menu_quad(m, x0, y1 - 0.015, x1, y1, MENU_WHITE)
				}
				hud_text_bold(&m.verts, &m.indices, item, x0 + 0.04,
					y1 - 0.06, i == 0 ? 0.052 : 0.048, MENU_WHITE)
				tile_icons := [?]string{">", "O", "=", "*", "X"}
				if i > 0 { hud_text_bold(&m.verts, &m.indices, tile_icons[i],
					x1 - 0.10, y0 + 0.13, 0.075,
					menu_lerp_color(col, MENU_WHITE, 0.55)) }
				if i == 0 {
					menu_draw_car_preview(m, x0 + 0.05, y0 + 0.22,
						x1 - 0.05, y0 + 0.48)
					line := fmt.tprintf("%s + %s", sel_t.name, sel_c.name)
					if len(line) > 26 { line = line[:26] }
					hud_text_bold(&m.verts, &m.indices, line, x0 + 0.04,
						y0 + 0.14, 0.042, MENU_WHITE)
				}
				if i == 1 && m.track_length > 0 {
					hud_text_bold(&m.verts, &m.indices,
						fmt.tprintf("%.2f KM", m.track_length / 1000),
						x0 + 0.04, y0 + 0.10, 0.045, MENU_WHITE)
				}
				if i == 2 {
					hud_text_bold(&m.verts, &m.indices,
						fmt.tprintf("%.0f HP", m.car_hp),
						x0 + 0.04, y0 + 0.10, 0.045, MENU_WHITE)
				}
			}
			// Info tile row filling the lower half: track / car /
			// scene state (same data as the XMB preview card).
			info_tiles := [3]struct{label, value: string}{
				{"TRACK", fmt.tprintf("%.2f KM %d TURNS",
					m.track_length / 1000, m.track_turns)},
				{"CAR", fmt.tprintf("%.0f HP %.0f KG", m.car_hp, m.car_mass)},
				{"SCENE", fmt.tprintf("%s %s", menu_time_name(cfg.lighting.preset),
					menu_weather_name(cfg.lighting.weather))},
			}
			for tile, ti in info_tiles {
				tx0 := -0.97 + f32(ti) * 0.655
				menu_quad(m, tx0, -0.52, tx0 + 0.625, -0.16,
					ti == 2 ? [3]f32{0.10, 0.30, 0.45} : [3]f32{0.13, 0.13, 0.16})
				hud_text_bold(&m.verts, &m.indices, tile.label,
					tx0 + 0.04, -0.22, 0.042, MENU_DIM)
				hud_text_bold(&m.verts, &m.indices, tile.value,
					tx0 + 0.04, -0.34, 0.048, MENU_WHITE)
			}
			hud_text_bold(&m.verts, &m.indices, "METRO", -0.97, -0.64, 0.045,
				MENU_DIM)
		} else if cfg.menu_theme == 1 {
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
						{0.02, 0.14, 0.04})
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
		} else {
			if cfg.menu_theme == 0 {
				// XMB horizontal icon flow (selected enlarged +
				// label), vertical submenu panel below.
				menu_xmb_icon_flow(m, m.home_cursor, 0.70)
			}
			// left menu panel + right selection preview card
			menu_panel(m, -0.97, -0.62, -0.06, 0.56)
			for item, i in HOME_ITEMS {
				y := 0.48 - f32(i) * 0.16
				if i == m.home_cursor {
					menu_grad_quad(m, -0.94, y - 0.11, -0.09, y + 0.035,
						GT_BLUE, sel_color)
					menu_quad(m, -0.94, y - 0.11, -0.925, y + 0.035, MENU_WHITE)
					slide := menu_pulse(m) * 0.02
					hud_text_bold(&m.verts, &m.indices, ">",
						-0.90 + slide, y, 0.085, MENU_WHITE)
				} else if i % 2 == 0 {
					menu_quad(m, -0.94, y - 0.11, -0.09, y + 0.035,
						MENU_STRIPE)
				}
				if cfg.menu_theme == 0 {
					// XMB icon column (selected icon enlarged)
					icons := [?]string{">", "O", "=", "*", "X"}
					isz := i == m.home_cursor ? f32(0.075) : f32(0.05)
					menu_quad(m, -0.90, y - 0.085, -0.82, y + 0.02,
						i == m.home_cursor ? MENU_WHITE : MENU_BORDER)
					hud_text_bold(&m.verts, &m.indices, icons[i],
						-0.885, y - 0.005, isz,
						i == m.home_cursor ? GT_BLUE : MENU_WHITE)
				}
				hud_text_bold(&m.verts, &m.indices, item, -0.79, y, 0.056,
					i == m.home_cursor ? MENU_WHITE : MENU_GREY)
			}
			hud_text_bold(&m.verts, &m.indices, "SELECTED", -0.94, -0.42, 0.04,
				MENU_ACCENT_LIGHT)
			line := fmt.tprintf("%s + %s", sel_t.name, sel_c.name)
			if len(line) > 30 { line = line[:30] }
			hud_text_bold(&m.verts, &m.indices, line, -0.94, -0.52, 0.045, MENU_GREY)
			// preview card: track outline over car silhouette
			menu_panel(m, 0.02, -0.62, 0.97, 0.56)
			menu_track_info(m, cat)
			_ = menu_car_info(m, cat)
			tname := sel_t.name
			if len(tname) > 22 { tname = tname[:22] }
			hud_text_bold(&m.verts, &m.indices, tname, 0.08, 0.54, 0.055, MENU_WHITE)
			if m.track_length > 0 {
				hud_text_bold(&m.verts, &m.indices,
					fmt.tprintf("%.2f KM  %d TURNS", m.track_length / 1000,
						m.track_turns), 0.08, 0.44, 0.042, MENU_ACCENT_LIGHT)
			}
			menu_quad(m, 0.06, 0.02, 0.93, 0.38, MENU_PREVIEW_BG)
			menu_draw_track_preview(m, 0.09, 0.05, 0.90, 0.35)
			cname := sel_c.name
			if len(cname) > 22 { cname = cname[:22] }
			hud_text_bold(&m.verts, &m.indices, cname, 0.08, -0.08, 0.055, MENU_WHITE)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("%.0f HP  %.0f KG", m.car_hp, m.car_mass),
				0.08, -0.18, 0.042, MENU_ACCENT_LIGHT)
			menu_quad(m, 0.06, -0.58, 0.93, -0.24, MENU_PREVIEW_BG)
			menu_draw_car_preview(m, 0.10, -0.55, 0.89, -0.27)
		}
	case .Tracks, .Cars:
		tracks := m.page == .Tracks
		cats := tracks ? m.track_cats : m.car_cats
		sel_cat := tracks ? m.track_cat : m.car_cat
		labels := tracks ? m.track_labels : m.car_labels
		sel := tracks ? m.sel_track : m.sel_car
		list := menu_filtered(m, cat, tracks)
		title := tracks ? "TRACK SELECT" : "CAR SELECT"
		if cfg.menu_theme == 1 {
			hud_text(&m.verts, &m.indices, title, -0.70, 0.735, 0.055,
				MENU_ACCENT_LIGHT)
			menu_quad(m, -0.70, 0.645, 0.94, 0.652, GT_BLUE)
		} else {
			hud_text_bold(&m.verts, &m.indices, title, -0.70, 0.735, 0.070,
				MENU_WHITE)
			menu_quad(m, -0.70, 0.60, -0.10, 0.61, GT_BLUE)
		}
		cat_name := sel_cat < 0 ? "ALL" : cats[sel_cat]
		hud_text_bold(&m.verts, &m.indices,
			fmt.tprintf("< %s >", strings.to_upper(cat_name, context.temp_allocator)),
			0.28, 0.735, 0.055, MENU_ACCENT_LIGHT)
		if cfg.menu_theme == 0 {
			menu_panel(m, -0.99, -0.62, 0.13, 0.55)
		} else if cfg.menu_theme == 2 {
			menu_quad(m, -0.99, -0.62, 0.13, 0.55, {0.07, 0.07, 0.09})
		} // RGUI: no panel, plain list on checkerboard
		pos := 0
		for v, i in list { if v == sel { pos = i; break } }
		start := clamp(pos - MENU_ROWS / 2, 0, max(len(list) - MENU_ROWS, 0))
		for row in 0 ..< MENU_ROWS {
			if start + row >= len(list) { break }
			idx := list[start + row]
			y := 0.52 - f32(row) * 0.078
			if cfg.menu_theme == 1 {
				if idx == sel {
					menu_quad(m, -0.98, y - 0.058, 0.10, y + 0.014,
						{0.02, 0.14, 0.04})
					hud_text(&m.verts, &m.indices, ">", -0.97, y,
						0.052, MENU_ACCENT_LIGHT)
				}
			} else if cfg.menu_theme == 2 {
				col := idx == sel ? GT_BLUE :
					(row % 2 == 0 ? [3]f32{0.13, 0.13, 0.16} :
					[3]f32{0.09, 0.09, 0.11})
				menu_quad(m, -0.97, y - 0.058, 0.09, y + 0.014, col)
				if idx == sel {
					menu_quad(m, -0.97, y + 0.008, 0.09, y + 0.014,
						MENU_WHITE)
				}
			} else if idx == sel {
				menu_grad_quad(m, -0.98, y - 0.062, 0.10, y + 0.018,
					GT_BLUE, sel_color)
				menu_quad(m, -0.98, y - 0.062, -0.965, y + 0.018, MENU_WHITE)
			} else if row % 2 == 0 {
				menu_quad(m, -0.98, y - 0.062, 0.10, y + 0.018,
					MENU_STRIPE)
			}
			text := labels[idx]
			if len(text) > 26 { text = text[:26] }
			if cfg.menu_theme == 1 {
				hud_text(&m.verts, &m.indices, text, -0.90, y, 0.048,
					idx == sel ? MENU_ACCENT_LIGHT : MENU_WHITE)
			} else {
				hud_text_bold(&m.verts, &m.indices, text, -0.94, y, 0.052,
					idx == sel ? MENU_WHITE : MENU_GREY)
			}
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
		// info card (right): XMB panel / Metro solid tile / RGUI plain
		if cfg.menu_theme == 0 {
			menu_panel(m, 0.16, -0.62, 0.97, 0.52)
			menu_grad_quad(m, 0.16, 0.47, 0.97, 0.52, GT_BLUE, sel_color)
		} else if cfg.menu_theme == 2 {
			menu_quad(m, 0.16, -0.62, 0.97, 0.52, {0.10, 0.10, 0.13})
			menu_quad(m, 0.16, 0.47, 0.97, 0.52, GT_BLUE)
		} else {
			menu_quad(m, 0.16, 0.47, 0.97, 0.477, GT_BLUE)
		}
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
			menu_quad(m, 0.20, 0.02, 0.93, 0.32, MENU_PREVIEW_BG)
			for gi in 1 ..< 4 {
				gx := 0.20 + f32(gi) * 0.1825
				menu_quad(m, gx, 0.02, gx + 0.002, 0.32, MENU_BORDER)
			}
			menu_draw_car_preview(m, 0.24, 0.05, 0.89, 0.29)
			hud_text_bold(&m.verts, &m.indices, info, 0.22, -0.06, 0.040, MENU_WHITE)
			menu_spec_bar(m, "POWER", f32(m.car_hp / 700), -0.18)
			menu_spec_bar(m, "WEIGHT", f32(m.car_mass / 2000), -0.30)
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("CLASS %s  LEN %.1fM",
					strings.to_upper(sel_c.category, context.temp_allocator),
					m.car_len),
				0.22, -0.44, 0.040, MENU_GREY)
			track_short := sel_t.name
			if len(track_short) > 10 { track_short = track_short[:10] }
			hud_text_bold(&m.verts, &m.indices,
				fmt.tprintf("ID %s  TRACK %s", sel_c.id, track_short),
				0.22, -0.55, 0.036, MENU_DIM)
		}
		if tracks {
			// Time/weather chips (reserved UI; parameters are the
			// settings rows, J-line extends TIME_OPTIONS).
			for chip in 0 ..< 2 {
				cx0 := chip == 0 ? f32(0.16) : f32(0.58)
				if cfg.menu_theme == 0 {
					menu_panel(m, cx0, -0.82, cx0 + 0.39, -0.66)
				} else if cfg.menu_theme == 2 {
					menu_quad(m, cx0, -0.82, cx0 + 0.39, -0.66,
						chip == 0 ? GT_BLUE : [3]f32{0.13, 0.13, 0.16})
				} // RGUI: plain text chips, no box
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
		if cfg.menu_theme == 1 {
			hud_text(&m.verts, &m.indices, "SETTINGS", -0.70, 0.735,
				0.055, MENU_ACCENT_LIGHT)
			menu_quad(m, -0.70, 0.645, 0.94, 0.652, GT_BLUE)
		} else {
			hud_text_bold(&m.verts, &m.indices, "SETTINGS", -0.70, 0.735,
				0.070, MENU_WHITE)
			menu_quad(m, -0.70, 0.60, -0.20, 0.61, GT_BLUE)
			hud_text_bold(&m.verts, &m.indices,
				cfg.menu_theme == 2 ? "TAP TILE TWICE = CHANGE" :
				"QUALITY + SWITCHES",
				0.42, 0.735, 0.040, MENU_ACCENT_LIGHT)
		}
		if cfg.menu_theme == 2 {
			// Metro settings: 3-col solid tile grid, big values.
			tile_cols := [?][3]f32{{0.0, 0.47, 0.84}, {0.10, 0.55, 0.75},
				{0.15, 0.40, 0.80}, {0.25, 0.25, 0.30}}
			for row in 0 ..< SETTINGS_ROWS {
				x0, y0, x1, y1 := menu_settings_rect(2, row)
				col := tile_cols[row % len(tile_cols)]
				if row == 16 { col = {0.05, 0.55, 0.35} }
				if row == m.settings_cursor {
					col = menu_lerp_color(col, MENU_WHITE,
						0.20 + 0.10 * menu_pulse(m))
					menu_quad(m, x0 - 0.008, y0 - 0.008, x1 + 0.008,
						y1 + 0.008, MENU_WHITE)
				}
				menu_quad(m, x0, y0, x1, y1, col)
				hud_text_bold(&m.verts, &m.indices,
					settings_row_label(row), x0 + 0.035, y1 - 0.030,
					0.030, menu_lerp_color(col, MENU_WHITE, 0.65))
				val := settings_row_value(cfg, row)
				hud_text_bold(&m.verts, &m.indices, val, x0 + 0.035,
					y1 - 0.075, len(val) > 14 ? 0.030 : 0.040, MENU_WHITE)
			}
		} else {
			// XMB panel list / RGUI plain terminal list (same rows).
			if cfg.menu_theme == 0 {
				menu_panel(m, -0.99, -0.62, 0.99, 0.58)
			}
			for row in 0 ..< SETTINGS_ROWS {
				y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
				sel_r := row == m.settings_cursor
				if cfg.menu_theme == 1 {
					if sel_r {
						menu_quad(m, -0.98, y - 0.040, 0.98, y + 0.012,
							{0.02, 0.14, 0.04})
						hud_text(&m.verts, &m.indices, ">", -0.97, y,
							0.046, MENU_ACCENT_LIGHT)
					}
					hud_text(&m.verts, &m.indices,
						settings_row_label(row), -0.90, y, 0.027,
						sel_r ? MENU_ACCENT_LIGHT : MENU_WHITE)
					val := settings_row_value(cfg, row)
					text := (row == 15 || row == 16) ? val :
						fmt.tprintf("< %s >", val)
					hud_text(&m.verts, &m.indices, text, 0.30, y,
						len(text) > 18 ? 0.023 : 0.027, GT_BLUE)
				} else {
					if sel_r {
						menu_grad_quad(m, -0.98, y - 0.052, 0.98,
							y + 0.014, GT_BLUE, sel_color)
						menu_quad(m, -0.98, y - 0.052, -0.965,
							y + 0.014, MENU_WHITE)
					} else if row % 2 == 0 {
						menu_quad(m, -0.98, y - 0.052, 0.98,
							y + 0.014, MENU_STRIPE)
					}
					if row == 3 {
						menu_quad(m, -0.955, y - 0.05, -0.945,
							y + 0.005, MENU_ACCENT_LIGHT)
					}
					hud_text_bold(&m.verts, &m.indices,
						settings_row_label(row), -0.92, y, 0.027,
						sel_r ? MENU_WHITE : MENU_GREY)
					chip := MENU_STRIPE
					if sel_r {
						chip = menu_lerp_color(MENU_PANEL_TOP, GT_BLUE, 0.45)
					}
					menu_quad(m, 0.26, y - 0.048, 0.80, y + 0.010, chip)
					val := settings_row_value(cfg, row)
					if row == 15 {
						hud_text_bold(&m.verts, &m.indices, val, 0.30, y,
							len(val) > 16 ? 0.027 : 0.027, MENU_WHITE)
					} else if row == 16 {
						hud_text_bold(&m.verts, &m.indices, val, 0.30, y,
							0.027, MENU_WHITE)
					} else {
						hud_text_bold(&m.verts, &m.indices,
							fmt.tprintf("< %s >", val), 0.30, y, 0.027,
							MENU_WHITE)
					}
				}
			}
		}
		// Content-download progress under the rows/tiles.
		detail_col := MENU_ACCENT_LIGHT
		if content_dl.state == .Failed { detail_col = {0.92, 0.38, 0.32} }
		detail_y := cfg.menu_theme == 2 ? f32(-0.72) : f32(-0.498)
		bar_y0 := cfg.menu_theme == 2 ? f32(-0.82) : f32(-0.594)
		bar_y1 := cfg.menu_theme == 2 ? f32(-0.785) : f32(-0.562)
		if cfg.menu_theme == 1 {
			hud_text(&m.verts, &m.indices, content_dl_detail(),
				-0.92, detail_y, 0.036, detail_col)
		} else {
			hud_text_bold(&m.verts, &m.indices, content_dl_detail(),
				-0.92, detail_y, 0.036, detail_col)
		}
		menu_quad(m, -0.92, bar_y0, 0.92, bar_y1, MENU_STRIPE)
		frac := clamp(content_dl.percent / 100, 0, 1)
		if content_dl.state == .Done { frac = 1 }
		if frac > 0 {
			bar_col := sel_color
			if content_dl.state == .Failed { bar_col = {0.85, 0.25, 0.20} }
			if cfg.menu_theme == 1 {
				menu_quad(m, -0.92, bar_y0, -0.92 + 1.84 * frac, bar_y1,
					GT_BLUE)
			} else {
				menu_grad_quad(m, -0.92, bar_y0, -0.92 + 1.84 * frac,
					bar_y1, GT_BLUE, bar_col)
			}
		}
		menu_quad(m, -0.92, bar_y1, 0.92, bar_y1 + 0.004, MENU_BORDER)
		if cfg.menu_theme != 1 {
			hud_text_bold(&m.verts, &m.indices, "SAVED TO SETTINGS.CFG",
				-0.94, -0.78, 0.040, MENU_DIM)
		}
	}
	menu_draw_back(m, cfg.menu_theme)
	if cfg.menu_theme == 1 {
		// RGUI footer: green description line + plain key hints.
		menu_quad(m, -0.94, -0.845, 0.94, -0.838, GT_BLUE)
		hud_text(&m.verts, &m.indices, menu_rgui_description(m, cat),
			-0.94, -0.878, 0.036, MENU_ACCENT_LIGHT)
		hud_text(&m.verts, &m.indices,
			"UP/DN SELECT   LEFT/RIGHT CHANGE   ENTER OK   ESC BACK",
			-0.94, -0.928, 0.034, GT_BLUE)
		hud_text(&m.verts, &m.indices, MENU_VERSION, 0.70, -0.928, 0.032,
			MENU_DIM)
		return
	}
	// footer hint bar: key chips + hints
	hints := [?][2]string{{"UP/DN", "SELECT"}, {"WHEEL", "SCROLL"},
		{"LEFT/RIGHT", "CHANGE"}, {"ENTER", "OK"}, {"ESC", "BACK"}}
	hx := f32(-0.96)
	for h in hints {
		kw := f32(len(h[0])) * 0.024 + 0.02
		menu_quad(m, hx, -0.975, hx + kw, -0.905,
			menu_lerp_color({0, 0, 0}, GT_BLUE, 0.55))
		hud_text_bold(&m.verts, &m.indices, h[0], hx + 0.01, -0.918, 0.030,
			MENU_WHITE)
		hx += kw + 0.012
		hud_text_bold(&m.verts, &m.indices, h[1], hx, -0.918, 0.030, MENU_GREY)
		hx += f32(len(h[1])) * 0.024 + 0.032
	}
	hud_text_bold(&m.verts, &m.indices, MENU_VERSION, 0.74, -0.918, 0.030,
		MENU_DIM)
}
