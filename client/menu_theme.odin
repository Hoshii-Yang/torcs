package main

// Menu theme (RGUI) + draw primitives (split from menu.odin, behaviour unchanged).

import "core:math"
import "../content"

// ---- drawing ----

GT_BLUE := [3]f32{0.45, 0.35, 1.00}
MENU_WHITE := [3]f32{1, 1, 1}
MENU_GREY := [3]f32{0.82, 0.84, 0.95}
MENU_DIM := [3]f32{0.55, 0.50, 0.80}

// Menu theme: 1 RGUI only.
// Palette globals are set per build from cfg.menu_theme; GT_BLUE is
// the accent every preview/panel already references.
MENU_ACCENT_LIGHT := [3]f32{0.65, 0.75, 1.00}
MENU_PANEL_BOT := [3]f32{0.04, 0.02, 0.10}
MENU_PANEL_TOP := [3]f32{0.10, 0.06, 0.22}
MENU_BORDER := [3]f32{0.45, 0.35, 1.00}
MENU_STRIPE := [3]f32{0.08, 0.05, 0.18}
MENU_THEME_CUR := 1
MENU_PREVIEW_BG := [3]f32{0.05, 0.03, 0.14}

menu_theme_name :: proc(theme: int) -> string {
	return "RGUI"
}

menu_theme_key :: proc(theme: int) -> string {
	return "rgui"
}

menu_apply_theme :: proc(theme: int) {
	MENU_THEME_CUR = theme
	GT_BLUE = {0.45, 0.35, 1.00}
	MENU_ACCENT_LIGHT = {0.65, 0.75, 1.00}
	MENU_GREY = {0.82, 0.84, 0.95}
	MENU_DIM = {0.55, 0.50, 0.80}
	MENU_PANEL_BOT = {0.04, 0.02, 0.10}
	MENU_PANEL_TOP = {0.10, 0.06, 0.22}
	MENU_BORDER = {0.45, 0.35, 1.00}
	MENU_STRIPE = {0.08, 0.05, 0.18}
	MENU_PREVIEW_BG = {0.05, 0.03, 0.14}
}

// Home item hit rect (NDC x0,y0,x1,y1) for RGUI; touch.odin and
// menu_build share this so hover/tap cannot drift from drawing.
menu_home_rect :: proc(theme, i: int) -> (f32, f32, f32, f32) {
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

// Thick segment quad (preview outlines).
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

// ---- RGUI theme ----
// RGUI: retro terminal - black checkerboard, blue-violet pixel frame,
// plain pixel text, ">" cursor, blue-violet description line at the
// bottom, no panels/gradients/chips. Shares Menu_State.

// Settings row hit/draw rect for RGUI (touch.odin shares this).
menu_settings_rect :: proc(theme, row: int) -> (f32, f32, f32, f32) {
	y := SETTINGS_TOP - f32(row) * SETTINGS_STEP
	return -0.98, y - 0.040, 0.98, y + 0.012
}

// Download detail/bar/footer text Y below the settings rows.
// Kept clear of row 23 (rect bottom -0.561) and the -0.88 footer
// accent line; menu_build and menu_test share it.
menu_settings_download_layout :: proc(theme: int) -> (detail_y, bar_y0, bar_y1, saved_y: f32) {
	return -0.582, -0.666, -0.632, -0.80
}

// Touch/mouse BACK button on every sub-page (top-left;
// touch.odin shares the rect). Keyboard/gamepad ESC/B unchanged.
menu_back_rect :: proc() -> (f32, f32, f32, f32) {
	return -0.97, 0.685, -0.74, 0.765
}

menu_draw_back :: proc(m: ^Menu_State, theme: int) {
	if m.page == .Home { return }
	x0, y0, x1, y1 := menu_back_rect()
	// RGUI: blue-violet pixel box, plain text
	if m.back_hover { menu_quad(m, x0, y0, x1, y1, {0.12, 0.08, 0.30}) }
	col := m.back_hover ? MENU_ACCENT_LIGHT : GT_BLUE
	menu_quad(m, x0, y1 - 0.006, x1, y1, col)
	menu_quad(m, x0, y0, x1, y0 + 0.006, col)
	menu_quad(m, x0, y0, x0 + 0.005, y1, col)
	menu_quad(m, x1 - 0.005, y0, x1, y1, col)
	hud_text(&m.verts, &m.indices, "< BACK", x0 + 0.035, y1 - 0.022,
		0.042, col)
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
		case 15: return "MENU THEME: RGUI."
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
