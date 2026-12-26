package main

// Menu themes (XMB/RGUI/Metro paradigms) + draw primitives (split from menu.odin, behaviour unchanged).

import "core:math"
import "../content"

// ---- drawing ----

GT_BLUE := [3]f32{0.10, 0.35, 0.85}
MENU_WHITE := [3]f32{1, 1, 1}
MENU_GREY := [3]f32{0.70, 0.76, 0.84}
MENU_DIM := [3]f32{0.45, 0.52, 0.62}

// Menu themes (menu_themes skill): 0 XMB default, 1 RGUI, 2 Metro.
// Palette globals are set per build from cfg.menu_theme; GT_BLUE is
// the accent every preview/panel already references.
MENU_ACCENT_LIGHT := [3]f32{0.25, 0.58, 1.0}
MENU_PANEL_BOT := [3]f32{0.035, 0.055, 0.10}
MENU_PANEL_TOP := [3]f32{0.07, 0.11, 0.20}
MENU_BORDER := [3]f32{0.16, 0.30, 0.55}
MENU_STRIPE := [3]f32{0.045, 0.07, 0.13}
MENU_THEME_CUR := 0
MENU_PREVIEW_BG := [3]f32{0.03, 0.06, 0.12}

menu_theme_name :: proc(theme: int) -> string {
	switch theme {
	case 1: return "RGUI"
	case 2: return "METRO"
	case: return "XMB"
	}
}

menu_theme_key :: proc(theme: int) -> string {
	switch theme {
	case 1: return "rgui"
	case 2: return "metro"
	case: return "xmb"
	}
}

menu_apply_theme :: proc(theme: int) {
	MENU_THEME_CUR = theme
	switch theme {
	case 1: // RGUI: green on black
		GT_BLUE = {0.10, 0.85, 0.25}
		MENU_ACCENT_LIGHT = {0.45, 1.0, 0.55}
		MENU_GREY = {0.85, 0.90, 0.85}
		MENU_DIM = {0.35, 0.75, 0.40}
		MENU_PANEL_BOT = {0.0, 0.0, 0.0}
		MENU_PANEL_TOP = {0.02, 0.05, 0.02}
		MENU_BORDER = {0.10, 0.85, 0.25}
		MENU_STRIPE = {0.03, 0.08, 0.03}
		MENU_PREVIEW_BG = {0.01, 0.04, 0.01}
	case 2: // Metro: flat WP blue tiles on near-black
		GT_BLUE = {0.0, 0.47, 0.84}
		MENU_ACCENT_LIGHT = {0.20, 0.65, 1.0}
		MENU_GREY = {0.92, 0.92, 0.94}
		MENU_DIM = {0.60, 0.62, 0.66}
		MENU_PANEL_BOT = {0.05, 0.05, 0.07}
		MENU_PANEL_TOP = {0.05, 0.05, 0.07}
		MENU_BORDER = {0.05, 0.05, 0.07}
		MENU_STRIPE = {0.09, 0.09, 0.11}
		MENU_PREVIEW_BG = {0.08, 0.08, 0.10}
	case: // XMB: GT blue gradient (default)
		GT_BLUE = {0.10, 0.35, 0.85}
		MENU_ACCENT_LIGHT = {0.25, 0.58, 1.0}
		MENU_GREY = {0.70, 0.76, 0.84}
		MENU_DIM = {0.45, 0.52, 0.62}
		MENU_PANEL_BOT = {0.035, 0.055, 0.10}
		MENU_PANEL_TOP = {0.07, 0.11, 0.20}
		MENU_BORDER = {0.16, 0.30, 0.55}
		MENU_STRIPE = {0.045, 0.07, 0.13}
		MENU_PREVIEW_BG = {0.03, 0.06, 0.12}
	}
}

// Home item hit rect (NDC x0,y0,x1,y1) per theme; touch.odin and
// menu_build share this so hover/tap cannot drift from drawing.
menu_home_rect :: proc(theme, i: int) -> (f32, f32, f32, f32) {
	if theme == 2 { // Metro tiles
		switch i {
		case 0: return -0.97, -0.05, -0.28, 0.58
		case 1: return -0.24, 0.28, 0.34, 0.58
		case 2: return 0.38, 0.28, 0.97, 0.58
		case 3: return -0.24, -0.05, 0.34, 0.24
		case 4: return 0.38, -0.05, 0.97, 0.24
		}
	}
	top := 0.48 - f32(i) * 0.16
	return -0.94, top - 0.11, -0.09, top + 0.035
}

menu_quad :: proc(m: ^Menu_State, x0, y0, x1, y1: f32, color: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x0, y0, 0}, color, {0, 0}, {}},
		Vertex{{x1, y0, 0}, color, {0, 0}, {}},
		Vertex{{x1, y1, 0}, color, {0, 0}, {}},
		Vertex{{x0, y1, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

// Vertical-gradient quad (vertex colours): GT-blue backdrop layers.
menu_grad_quad :: proc(m: ^Menu_State, x0, y0, x1, y1: f32,
		c_bot, c_top: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x0, y0, 0}, c_bot, {0, 0}, {}},
		Vertex{{x1, y0, 0}, c_bot, {0, 0}, {}},
		Vertex{{x1, y1, 0}, c_top, {0, 0}, {}},
		Vertex{{x0, y1, 0}, c_top, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

menu_lerp_color :: proc(a, b: [3]f32, t: f32) -> [3]f32 {
	return {a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
		a.z + (b.z - a.z) * t}
}

// Selection pulse 0..1 (anim frames); selected bars breathe
// between GT blue and a lighter sky blue, chevron slides.
menu_pulse :: proc(m: ^Menu_State) -> f32 {
	return 0.5 + 0.5 * math.sin(f32(m.anim) * 0.11)
}

menu_sel_color :: proc(m: ^Menu_State) -> [3]f32 {
	return menu_lerp_color(GT_BLUE, MENU_ACCENT_LIGHT, menu_pulse(m))
}

// Panel: gradient fill + 1px-ish border + GT corner accents.
menu_panel :: proc(m: ^Menu_State, x0, y0, x1, y1: f32) {
	menu_grad_quad(m, x0, y0, x1, y1, MENU_PANEL_BOT, MENU_PANEL_TOP)
	border := MENU_BORDER
	menu_quad(m, x0, y1 - 0.004, x1, y1, border)
	menu_quad(m, x0, y0, x1, y0 + 0.004, border)
	menu_quad(m, x0, y0, x0 + 0.003, y1, border)
	menu_quad(m, x1 - 0.003, y0, x1, y1, border)
	// corner accents (top-left / bottom-right L ticks)
	menu_quad(m, x0, y1 - 0.012, x0 + 0.07, y1, GT_BLUE)
	menu_quad(m, x0, y1 - 0.07, x0 + 0.006, y1, GT_BLUE)
	menu_quad(m, x1 - 0.07, y0, x1, y0 + 0.012, GT_BLUE)
	menu_quad(m, x1 - 0.006, y0, x1, y0 + 0.07, GT_BLUE)
}

// Thick segment quad (preview outlines / silhouette edges).
menu_line :: proc(m: ^Menu_State, x1, y1, x2, y2, thick: f32, color: [3]f32) {
	dx, dy := x2 - x1, y2 - y1
	l := max(abs(dx), abs(dy))
	if l == 0 { return }
	px, py := -dy / l * thick / 2, dx / l * thick / 2
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{x1 - px, y1 - py, 0}, color, {0, 0}, {}},
		Vertex{{x1 + px, y1 + py, 0}, color, {0, 0}, {}},
		Vertex{{x2 + px, y2 + py, 0}, color, {0, 0}, {}},
		Vertex{{x2 - px, y2 - py, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2, base, base + 2, base + 3)
}

menu_tri :: proc(m: ^Menu_State, a, b, c: [2]f32, color: [3]f32) {
	base := u32(len(m.verts))
	append(&m.verts,
		Vertex{{a.x, a.y, 0}, color, {0, 0}, {}},
		Vertex{{b.x, b.y, 0}, color, {0, 0}, {}},
		Vertex{{c.x, c.y, 0}, color, {0, 0}, {}})
	append(&m.indices, base, base + 1, base + 2)
}

// ---- theme paradigms (2026-12-20: true paradigm, not recolour) ----
// XMB: blue gradient + wave ribbons, horizontal icon flow (selected
// enlarged), vertical submenu under it. RGUI: retro terminal - black
// checkerboard, green pixel frame, plain pixel text, ">" cursor,
// green description line at the bottom, no panels/gradients/chips.
// Metro: solid tile grid, big flat labels. All share Menu_State;
// only layout/rendering branches on cfg.menu_theme.

MENU_ICONS := [?]string{">", "O", "=", "*", "X"}

// Settings row hit/draw rect per theme (touch.odin shares this).
menu_settings_rect :: proc(theme, row: int) -> (f32, f32, f32, f32) {
	if theme == 2 {
		col := row % 3
		r := row / 3
		x0 := -0.97 + f32(col) * 0.655
		y1 := 0.55 - f32(r) * 0.155
		return x0, y1 - 0.130, x0 + 0.625, y1
	}
	y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
	return -0.98, y - 0.040, 0.98, y + 0.012
}

// Download detail/bar/footer text Y below the settings rows/tiles.
// Kept clear of row 23 (text bottom -0.548, rect bottom -0.561, XMB
// selection quad bottom -0.573; Metro tile bottom -0.665) and the
// -0.88 footer accent line; menu_build and menu_test share it.
menu_settings_download_layout :: proc(theme: int) -> (detail_y, bar_y0, bar_y1, saved_y: f32) {
	if theme == 2 {
		return -0.69, -0.772, -0.738, -0.80
	}
	return -0.582, -0.666, -0.632, -0.80
}

// Touch/mouse BACK button on every sub-page (top-left, all themes;
// touch.odin shares the rect). Keyboard/gamepad ESC/B unchanged.
menu_back_rect :: proc() -> (f32, f32, f32, f32) {
	return -0.97, 0.685, -0.74, 0.765
}

menu_draw_back :: proc(m: ^Menu_State, theme: int) {
	if m.page == .Home { return }
	x0, y0, x1, y1 := menu_back_rect()
	switch theme {
	case 1: // RGUI: green pixel box, plain text
		if m.back_hover { menu_quad(m, x0, y0, x1, y1, {0.02, 0.14, 0.04}) }
		col := m.back_hover ? MENU_ACCENT_LIGHT : GT_BLUE
		menu_quad(m, x0, y1 - 0.006, x1, y1, col)
		menu_quad(m, x0, y0, x1, y0 + 0.006, col)
		menu_quad(m, x0, y0, x0 + 0.005, y1, col)
		menu_quad(m, x1 - 0.005, y0, x1, y1, col)
		hud_text(&m.verts, &m.indices, "< BACK", x0 + 0.035, y1 - 0.022,
			0.042, col)
	case 2: // Metro: solid tile, big flat label
		col := m.back_hover ? MENU_ACCENT_LIGHT : GT_BLUE
		menu_quad(m, x0, y0, x1, y1, col)
		hud_text_bold(&m.verts, &m.indices, "< BACK", x0 + 0.03,
			y1 - 0.02, 0.045, MENU_WHITE)
	case: // XMB: blue gradient pill with white edge
		menu_grad_quad(m, x0, y0, x1, y1, GT_BLUE,
			m.back_hover ? MENU_ACCENT_LIGHT : MENU_BORDER)
		menu_quad(m, x0, y0, x0 + 0.008, y1, MENU_WHITE)
		hud_text_bold(&m.verts, &m.indices, "< BACK", x0 + 0.035,
			y1 - 0.02, 0.045, MENU_WHITE)
	}
}

// XMB horizontal icon flow: categories left-to-right, selected
// enlarged + lit with its label under it (PS3 XMB paradigm).
menu_xmb_icon_flow :: proc(m: ^Menu_State, selected: int, cy: f32) {
	for icon, i in MENU_ICONS {
		cx := -0.72 + f32(i) * 0.36
		sel_i := i == selected
		half := sel_i ? f32(0.075) : f32(0.045)
		if sel_i {
			menu_quad(m, cx - half - 0.012, cy - half * 0.75 - 0.01,
				cx + half + 0.012, cy + half * 0.75 + 0.01,
				MENU_ACCENT_LIGHT)
		}
		menu_quad(m, cx - half, cy - half * 0.75,
			cx + half, cy + half * 0.75,
			sel_i ? MENU_WHITE : MENU_BORDER)
		hud_text_bold(&m.verts, &m.indices, icon,
			cx - half * 0.45, cy + half * 0.45,
			sel_i ? 0.075 : 0.05,
			sel_i ? GT_BLUE : MENU_WHITE)
		if sel_i {
			hud_text_bold(&m.verts, &m.indices, HOME_ITEMS[i],
				cx - 0.16, cy - half * 0.75 - 0.042, 0.032, MENU_WHITE)
		}
	}
}

// RGUI bottom description line text for the current selection.
menu_rgui_description :: proc(m: ^Menu_State, cat: ^content.Catalog) -> string {
	switch m.page {
	case .Home:
		switch m.home_cursor {
		case 0: return "START THE RACE WITH THE SELECTED TRACK AND CAR."
		case 1: return "CHOOSE A TRACK. LEFT/RIGHT: CATEGORY, T: TIME, W: WEATHER."
		case 2: return "CHOOSE A CAR. LEFT/RIGHT: CATEGORY."
		case 3: return "GRAPHICS, MENU THEME AND CONTENT DOWNLOAD."
		case 4: return "EXIT TORCS-ODIN."
		}
	case .Tracks:
		return "UP/DN: TRACK  LEFT/RIGHT: CATEGORY  T: DAY/DUSK  W: WEATHER"
	case .Cars:
		return "UP/DN: CAR  LEFT/RIGHT: CATEGORY  ENTER: CONFIRM"
	case .Settings:
		switch m.settings_cursor {
		case 0: return "RENDERER BACKEND. GL IS THE SAFE DEFAULT."
		case 1: return "WINDOW RESOLUTION."
		case 2: return "BORDERLESS FULLSCREEN TOGGLE. F11 ALSO WORKS."
		case 3: return "QUALITY PRESET BUNDLE. LOW SPEC = IGPU 720P30."
		case 4: return "SHADOW MAP SIZE. OFF IS FASTEST."
		case 5: return "MULTISAMPLE ANTIALIASING."
		case 6: return "ANISOTROPIC TEXTURE FILTERING."
		case 7: return "3D RENDER SCALE. UI STAYS NATIVE."
		case 8: return "TIME OF DAY: DAY OR DUSK."
		case 9: return "WEATHER: CLEAR, OVERCAST OR FOG."
		case 10: return "CAR PAINT ENVIRONMENT REFLECTIONS."
		case 11: return "DYNAMIC REFLECTIONS. NEXT FRAME LIVE."
		case 12: return "CONTACT SHADOW UNDER THE CAR."
		case 13: return "SUN GLOW / BLOOM."
		case 14: return "ON-SCREEN TOUCH CONTROLS."
		case 15: return "MENU THEME: XMB, RGUI OR METRO."
		case 16: return "DETECTED GAMEPAD TYPE (READ ONLY)."
		case 17: return "DOWNLOAD 75 TRACKS + 93 CARS. SHA256, RESUMABLE."
		case 18: return "REFLECTION STRENGTH. LEFT/RIGHT TUNE LIVE."
		case 19: return "ROAD REFLECTION. GT4 MATTE = LOW."
		case 20: return "CONTACT SHADOW UNDER THE CAR."
		case 21: return "EXPOSURE. GT4 MUTED = LOWER."
		case 22: return "COLOUR SATURATION. GT4 = DESATURATED."
		}
	}
	return ""
}
