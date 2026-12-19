// Client entry: SDL3 window + OpenGL 4.6 via RHI. Content (tracks/cars)
// comes from the catalog scan (data/ full set + base assets); the menu
// lists everything installed and Enter loads the selection for real.
//
// Usage: client [--menu] [--track <id|name|path.xml>] [--car <id|name|path.xml>]
//               [--autopilot] [--frames N] [--screenshot out.ppm] [--topdown]
//               [--list]   (print catalog and exit)
package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import gl "vendor:OpenGL"
import stbi "vendor:stb/image"
import "../assets"
import "../content"
import "../race"
import "../rhi"
import "../sim"
import "../track"
import "../vehicle"

VS :: `#version 450 core
layout(location=0) in vec3 pos;
layout(location=1) in vec3 color;
layout(location=2) in vec2 uv;
uniform mat4 u_mvp;
out vec3 v_color;
out vec2 v_uv;
void main() {
	v_color = color;
	v_uv = uv;
	gl_Position = u_mvp * vec4(pos, 1.0);
}
`

FS :: `#version 450 core
in vec3 v_color;
in vec2 v_uv;
uniform sampler2D u_tex;
uniform int u_use_tex;
out vec4 frag;
void main() {
	vec3 c = v_color;
	if (u_use_tex != 0) c *= texture(u_tex, v_uv).rgb;
	frag = vec4(c, 1.0);
}
`

BASE_TRACK_DIR :: "reference/speed-dreams-data/data/tracks/circuit/jarama"
BASE_CAR_DIR :: "reference/speed-dreams-data/data/cars/models/sc-cavallo-360"

// One loaded track+car combination with its GPU resources.
Session :: struct {
	tr:          ^track.Track,
	veh:         ^vehicle.Vehicle_Params,
	params:      sim.Car_Params,
	gear_max:    int,
	track_parts: [3]Track_Part,
	track_tex:   [3]rhi.Texture,
	car_mesh:    Mesh,
	car_tex:     rhi.Texture,
	audio:       Audio,
	car:         sim.Car,
	binding:     race.Track_Binding,
	driver:      race.Test_Driver,
	gear:        int,
	lt:          race.Lap_Timer,
	launch:      int,
	start:       track.Point_At,
	bounds_cx:   f32,
	bounds_cy:   f32,
	bounds_span: f32,
	track_label: string, // owned
	car_label:   string, // owned
}

session_destroy :: proc(dev: ^rhi.Device, s: ^Session) {
	if s.tr == nil { return }
	audio_shutdown(&s.audio)
	for &part in s.track_parts {
		dev.destroy_buffer(dev, &part.mesh.vbuf)
		dev.destroy_buffer(dev, &part.mesh.ibuf)
	}
	for &tex in s.track_tex {
		if tex.id != 0 { dev.destroy_texture(dev, &tex) }
	}
	dev.destroy_buffer(dev, &s.car_mesh.vbuf)
	dev.destroy_buffer(dev, &s.car_mesh.ibuf)
	if s.car_tex.id != 0 { dev.destroy_texture(dev, &s.car_tex) }
	track.destroy(s.tr)
	vehicle.destroy(s.veh)
	delete(s.track_label)
	delete(s.car_label)
	s^ = {}
}

// Generic track surface textures: try the track's own directory first,
// then the base Jarama textures, else plain colour (texture id 0).
load_track_textures :: proc(dev: ^rhi.Device, parts: ^[3]Track_Part, track_dir: string) -> [3]rhi.Texture {
	tex: [3]rhi.Texture
	for part, i in parts {
		candidates := [?]string{
			strings.concatenate({track_dir, "/", part.texture_name}, context.temp_allocator),
			strings.concatenate({BASE_TRACK_DIR, "/", part.texture_name}, context.temp_allocator),
		}
		for cand in candidates {
			if os.exists(cand) {
				tex[i] = load_texture(dev, strings.clone(cand))
				if tex[i].id != 0 { break }
			}
		}
	}
	return tex
}

// First .wav in the car directory (engine sample), else base sample.
find_engine_wav :: proc(car_dir: string) -> string {
	entries, err := os.read_all_directory_by_path(car_dir, context.temp_allocator)
	if err == nil {
		best := ""
		for e in entries {
			if e.type == .Regular && strings.has_suffix(strings.to_lower(e.name, context.temp_allocator), ".wav") {
				if best == "" || e.name < best { best = e.name }
			}
		}
		if best != "" {
			return strings.concatenate({car_dir, "/", best})
		}
	}
	base := BASE_CAR_DIR + "/360.wav"
	return os.exists(base) ? strings.clone(base) : ""
}

session_load :: proc(dev: ^rhi.Device, s: ^Session, ti: ^content.Track_Info, ci: ^content.Car_Info) -> bool {
	session_destroy(dev, s)
	tr, terr := track.load_file(ti.xml_path)
	if terr != .None {
		fmt.eprintf("[client] track load failed: %v (%s)\n", terr, ti.xml_path)
		return false
	}
	veh, verr := vehicle.load_file(ci.xml_path)
	if verr != .None {
		fmt.eprintf("[client] car load failed: %v (%s)\n", verr, ci.xml_path)
		track.destroy(tr)
		return false
	}
	s.tr = tr
	s.veh = veh
	s.params = sim.from_vehicle(veh)
	s.gear_max = max(veh.gear_max, 1)
	s.track_label = strings.clone(ti.name)
	s.car_label = strings.clone(ci.name)
	fmt.printf("[client] track %s (%s): %d segments, %.1f m, closure %.4f m\n",
		ti.name, ti.category, len(tr.segments), tr.total_length, tr.closure_error)
	fmt.printf("[client] car %s (%s): %.0f kg, %d gears\n",
		ci.name, ci.category, s.params.mass, s.gear_max)

	s.track_parts = build_track_parts(dev, tr)
	s.track_tex = load_track_textures(dev, &s.track_parts, ti.dir)
	s.car_mesh, s.car_tex = build_car(dev, ci, veh)

	wav := find_engine_wav(ci.dir)
	if wav != "" {
		cwav := strings.clone_to_cstring(wav)
		audio_init(&s.audio, cwav)
		delete(cwav)
		delete(wav)
	}

	min_x, min_y := f32(1e9), f32(1e9)
	max_x, max_y := f32(-1e9), f32(-1e9)
	for seg in tr.segments {
		for p in ([?]track.Vec2{seg.start_pos, seg.end_pos}) {
			min_x = min(min_x, f32(p.x)); max_x = max(max_x, f32(p.x))
			min_y = min(min_y, f32(p.y)); max_y = max(max_y, f32(p.y))
		}
	}
	s.bounds_cx = (min_x + max_x) / 2
	s.bounds_cy = (min_y + max_y) / 2
	s.bounds_span = max(max_x - min_x, max_y - min_y)
	session_reset(s)
	return true
}

session_reset :: proc(s: ^Session) {
	s.start = track.point_at(s.tr, 0, 0)
	sim.car_init(&s.car, s.params, s.start.pos.x, s.start.pos.y, s.start.heading)
	s.binding = race.Track_Binding{tr = s.tr}
	race.bind(&s.binding, &s.car)
	s.driver = race.Test_Driver{gear = 1}
	s.gear = 1
	s.lt = {}
	s.launch = 0
}

main :: proc() {
	frames_limit := -1
	screenshot := ""
	topdown := false
	autopilot := false
	show_menu := false
	list_only := false
	track_key := "jarama"
	car_key := "sc-cavallo-360"
	args := os.args
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--frames":
			if i + 1 < len(args) { frames_limit, _ = strconv.parse_int(args[i+1]); i += 1 }
		case "--screenshot":
			if i + 1 < len(args) { screenshot = args[i+1]; i += 1 }
		case "--topdown": topdown = true
		case "--autopilot": autopilot = true
		case "--menu": show_menu = true
		case "--list": list_only = true
		case "--track":
			if i + 1 < len(args) { track_key = args[i+1]; i += 1 }
		case "--car":
			if i + 1 < len(args) { car_key = args[i+1]; i += 1 }
		}
	}

	cat := content.scan()
	defer content.destroy(cat)
	fmt.printf("[client] catalog: %d tracks, %d cars\n", len(cat.tracks), len(cat.cars))
	if list_only {
		for t in cat.tracks { fmt.printf("track %-12s %-28s %s\n", t.category, t.id, t.name) }
		for c in cat.cars { fmt.printf("car   %-14s %-28s %s\n", c.category, c.id, c.name) }
		return
	}
	if len(cat.tracks) == 0 || len(cat.cars) == 0 {
		fmt.eprintln("[client] no content found; run tools/fetch_content.py")
		os.exit(1)
	}
	sel_track := index_of_track(cat, track_key)
	sel_car := index_of_car(cat, car_key)
	if sel_track < 0 {
		fmt.eprintf("[client] unknown track %q, using %s\n", track_key, cat.tracks[0].id)
		sel_track = 0
	}
	if sel_car < 0 {
		fmt.eprintf("[client] unknown car %q, using %s\n", car_key, cat.cars[0].id)
		sel_car = 0
	}

	if !sdl.Init(sdl.INIT_VIDEO) {
		fmt.eprintf("SDL_Init failed: %s\n", sdl.GetError())
		os.exit(1)
	}
	defer sdl.Quit()
	sdl.GL_SetAttribute(sdl.GL_CONTEXT_MAJOR_VERSION, 4)
	sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, 6)
	sdl.GL_SetAttribute(sdl.GL_CONTEXT_PROFILE_MASK, i32(transmute(u32)sdl.GL_CONTEXT_PROFILE_CORE))
	sdl.GL_SetAttribute(sdl.GLAttr.DOUBLEBUFFER, 1)
	sdl.GL_SetAttribute(sdl.GLAttr.DEPTH_SIZE, 24)

	W, H :: 960, 540
	window := sdl.CreateWindow("TORCS-Odin", W, H, sdl.WINDOW_OPENGL)
	if window == nil {
		fmt.eprintf("CreateWindow failed: %s\n", sdl.GetError())
		os.exit(1)
	}
	defer sdl.DestroyWindow(window)
	ctx := sdl.GL_CreateContext(window)
	if ctx == nil {
		for minor in ([?]i32{5, 3}) {
			fmt.eprintf("[client] GL context failed (%s), retrying 4.%d\n", sdl.GetError(), minor)
			sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, minor)
			ctx = sdl.GL_CreateContext(window)
			if ctx != nil { break }
		}
	}
	if ctx == nil {
		fmt.eprintf("GL_CreateContext failed: %s\n", sdl.GetError())
		os.exit(1)
	}
	defer sdl.GL_DestroyContext(ctx)

	dev: rhi.Device
	rhi.init_gl46(&dev, proc(p: rawptr, name: cstring) {
		(^rawptr)(p)^ = rawptr(sdl.GL_GetProcAddress(name))
	})
	fmt.printf("[client] GL version: %s\n", rhi.gl_version_string())

	_ = sdl.InitSubSystem(sdl.INIT_GAMEPAD)
	gamepad: ^sdl.Gamepad
	{
		count: i32
		ids := sdl.GetGamepads(&count)
		if count > 0 && ids != nil {
			gamepad = sdl.OpenGamepad(ids[0])
			fmt.printf("[client] gamepad: %s\n", sdl.GetGamepadName(gamepad))
		}
	}

	prog, ok := dev.create_program(&dev, VS, FS)
	if !ok { os.exit(1) }
	attrs := []rhi.Vertex_Attr{{0, 3, 0}, {1, 3, 12}, {2, 2, 24}}
	pipe := rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex), depth_test = true}

	sess: Session
	defer session_destroy(&dev, &sess)
	if !session_load(&dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car]) {
		os.exit(1)
	}

	paused := show_menu
	menu_col := 0 // 0 = tracks, 1 = cars
	accum := 0.0
	last_ticks := sdl.GetTicks()
	frame := 0
	running := true
	for running {
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { running = false }
			if ev.type != .KEY_DOWN { continue }
			key := ev.key.key
			if show_menu {
				switch key {
				case sdl.K_ESCAPE: running = false
				case sdl.K_TAB, sdl.K_LEFT, sdl.K_RIGHT: menu_col = 1 - menu_col
				case sdl.K_DOWN: menu_move(&sel_track, &sel_car, menu_col, 1, cat)
				case sdl.K_UP: menu_move(&sel_track, &sel_car, menu_col, -1, cat)
				case sdl.K_PAGEDOWN: menu_move(&sel_track, &sel_car, menu_col, MENU_ROWS, cat)
				case sdl.K_PAGEUP: menu_move(&sel_track, &sel_car, menu_col, -MENU_ROWS, cat)
				case sdl.K_HOME: menu_move(&sel_track, &sel_car, menu_col, -100000, cat)
				case sdl.K_END: menu_move(&sel_track, &sel_car, menu_col, 100000, cat)
				case sdl.K_RETURN, sdl.K_KP_ENTER:
					if session_load(&dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car]) {
						show_menu = false
						paused = false
						accum = 0
					}
				}
			} else {
				switch key {
				case sdl.K_ESCAPE: running = false
				case sdl.K_P: paused = !paused
				case sdl.K_M: show_menu = true; paused = true
				case sdl.K_R: session_reset(&sess)
				case sdl.K_E: sess.gear = min(sess.gear + 1, sess.gear_max)
				case sdl.K_Q: sess.gear = max(sess.gear - 1, -1)
				}
			}
		}
		now := sdl.GetTicks()
		dt_frame := f64(now - last_ticks) / 1000
		last_ticks = now
		if autopilot { dt_frame = 1.0 / 30 }
		if dt_frame > 0.1 { dt_frame = 0.1 }
		if !paused {
			accum += dt_frame
			keys := sdl.GetKeyboardState(nil)
			for accum >= sim.DT_500HZ {
				accum -= sim.DT_500HZ
				ctrl: sim.Control
				if autopilot {
					ctrl = race.driver_control(&sess.driver, sess.tr, &sess.car)
				} else {
					if keys[sdl.Scancode.W] || keys[sdl.Scancode.UP] { ctrl.throttle = 1 }
					if keys[sdl.Scancode.S] || keys[sdl.Scancode.DOWN] { ctrl.brake = 1 }
					if keys[sdl.Scancode.A] || keys[sdl.Scancode.LEFT] { ctrl.steer = 1 }
					if keys[sdl.Scancode.D] || keys[sdl.Scancode.RIGHT] { ctrl.steer = -1 }
					if keys[sdl.Scancode.SPACE] { ctrl.ebrake = 1 }
					ctrl.gear = sess.gear
					if gamepad != nil {
						ax := f64(sdl.GetGamepadAxis(gamepad, .LEFTX)) / 32768
						if abs(ax) > 0.08 { ctrl.steer = -ax }
						rt := f64(sdl.GetGamepadAxis(gamepad, .RIGHT_TRIGGER)) / 32768
						lt2 := f64(sdl.GetGamepadAxis(gamepad, .LEFT_TRIGGER)) / 32768
						if rt > 0.02 { ctrl.throttle = rt }
						if lt2 > 0.02 { ctrl.brake = lt2 }
					}
				}
				if sess.launch < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
				else if sess.launch < 600 { ctrl.clutch = 1 - f64(sess.launch - 100) / 500 }
				sess.launch += 1
				sim.step(&sess.car, ctrl, sim.DT_500HZ)
			}
			q := track.query(sess.tr, sess.car.st.pos.x, sess.car.st.pos.y, sess.binding.last_s)
			race.lap_update(&sess.lt, q.s, sess.tr.total_length, sess.car.st.time)
		}
		dev.set_viewport(&dev, W, H)
		dev.begin_frame(&dev, 0.45, 0.65, 0.85, 1)

		proj := mat_perspective(math.to_radians(f32(60)), f32(W)/f32(H), 0.1, 6000)
		view: Mat4
		if topdown {
			view = mat_look_at({sess.bounds_cx, sess.bounds_cy, sess.bounds_span * 0.75},
				{sess.bounds_cx, sess.bounds_cy, 0}, {0, 1, 0})
		} else {
			h := f32(sess.car.st.yaw)
			eye := [3]f32{f32(sess.car.st.pos.x) - math.cos(h)*13, f32(sess.car.st.pos.y) - math.sin(h)*13, f32(sess.car.st.pos.z) + 5.5}
			tgt := [3]f32{f32(sess.car.st.pos.x) + math.cos(h)*18, f32(sess.car.st.pos.y) + math.sin(h)*18, f32(sess.car.st.pos.z) + 1}
			view = mat_look_at(eye, tgt, {0, 0, 1})
		}
		vp := mat_mul(proj, view)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &vp)
		for part, i in sess.track_parts {
			dev.set_uniform_i32(&dev, prog, "u_use_tex", sess.track_tex[i].id != 0 ? 1 : 0)
			dev.draw(&dev, &pipe, part.mesh.vbuf, part.mesh.ibuf, part.mesh.index_count, &sess.track_tex[i])
		}
		model := mat_translate_rotz(f32(sess.car.st.pos.x), f32(sess.car.st.pos.y), f32(sess.car.st.pos.z), f32(sess.car.st.yaw))
		mvp := mat_mul(vp, model)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &mvp)
		dev.set_uniform_i32(&dev, prog, "u_use_tex", sess.car_tex.id != 0 ? 1 : 0)
		dev.draw(&dev, &pipe, sess.car_mesh.vbuf, sess.car_mesh.ibuf, sess.car_mesh.index_count, &sess.car_tex)

		speed_kmh := math.sqrt(sess.car.st.vel_local.x*sess.car.st.vel_local.x + sess.car.st.vel_local.y*sess.car.st.vel_local.y) * 3.6
		cur_lap := sess.lt.started ? sess.car.st.time - sess.lt.lap_start : 0
		draw_hud(&dev, &pipe, prog, speed_kmh, sess.car.st.engine.rads / race.RPM,
			sess.car.st.trans.gear, cur_lap, sess.lt.best_lap, paused && !show_menu)
		audio_update(&sess.audio, sess.car.st.engine.rads / race.RPM, autopilot ? 0.8 : 0.3)
		if show_menu {
			draw_menu(&dev, &pipe, prog, cat, sel_track, sel_car, menu_col)
		}

		if screenshot != "" && frame == frames_limit - 1 {
			save_ppm(screenshot, W, H)
			fmt.printf("[client] screenshot saved: %s (speed %.0f km/h)\n", screenshot, speed_kmh)
		}
		sdl.GL_SwapWindow(window)
		frame += 1
		if frames_limit >= 0 && frame >= frames_limit { running = false }
	}
	fmt.printf("[client] rendered %d frames\n", frame)
}

index_of_track :: proc(cat: ^content.Catalog, key: string) -> int {
	if t := content.find_track(cat, key); t != nil {
		for &x, i in cat.tracks { if &x == t { return i } }
	}
	// Raw path fallback: synthesise is overkill; caller reports unknown.
	return -1
}

index_of_car :: proc(cat: ^content.Catalog, key: string) -> int {
	if c := content.find_car(cat, key); c != nil {
		for &x, i in cat.cars { if &x == c { return i } }
	}
	return -1
}

menu_move :: proc(sel_track, sel_car: ^int, col, delta: int, cat: ^content.Catalog) {
	if col == 0 {
		sel_track^ = clamp(sel_track^ + delta, 0, len(cat.tracks) - 1)
	} else {
		sel_car^ = clamp(sel_car^ + delta, 0, len(cat.cars) - 1)
	}
}

save_ppm :: proc(path: string, w, h: int) {
	pixels := make([]u8, w * h * 3)
	defer delete(pixels)
	gl.ReadPixels(0, 0, i32(w), i32(h), gl.RGB, gl.UNSIGNED_BYTE, raw_data(pixels))
	f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
	if err != nil { return }
	defer os.close(f)
	fmt.fprintf(f, "P6\n%d %d\n255\n", w, h)
	row := w * 3
	for y := h - 1; y >= 0; y -= 1 {
		os.write(f, pixels[y * row:(y + 1) * row])
	}
}

// Load the selected car's ACC model + texture; fall back to a sized box.
build_car :: proc(dev: ^rhi.Device, ci: ^content.Car_Info, veh: ^vehicle.Vehicle_Params) -> (Mesh, rhi.Texture) {
	if ci.acc_path != "" {
		if acc, ok := assets.load_acc(ci.acc_path); ok {
			defer assets.destroy_acc(&acc)
			verts := make([]Vertex, len(acc.vertices))
			defer delete(verts)
			for v, i in acc.vertices {
				// model: x forward, y up, z lateral -> world local: x fwd, y left, z up
				verts[i] = Vertex{{v.pos.x, -v.pos.z, v.pos.y}, {1, 1, 1}, {v.uv.x, 1 - v.uv.y}}
			}
			indices := make([]u32, len(verts))
			defer delete(indices)
			for i in 0..<len(indices) { indices[i] = u32(i) }
			mesh := upload_mesh(dev, verts, indices)
			fmt.printf("[client] ACC car %s: %d verts, texture %s\n", ci.id, len(verts), acc.texture)
			tex: rhi.Texture
			if acc.texture != "" {
				tex = load_texture(dev, strings.concatenate({ci.dir, "/", acc.texture}))
			}
			return mesh, tex
		}
		fmt.eprintf("[client] ACC load failed for %s, using box\n", ci.id)
	}
	l := f32(max(veh.body_length, 2))
	w := f32(max(veh.body_width, 1))
	h := f32(max(veh.body_height, 0.5))
	return build_box(dev, l, w, h, {0.8, 0.1, 0.1}), {}
}

load_texture :: proc(dev: ^rhi.Device, path: string) -> rhi.Texture {
	defer delete(path)
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	w, h, comp: c.int
	pixels := stbi.load(cpath, &w, &h, &comp, 4)
	if pixels == nil {
		fmt.eprintf("[client] texture load failed: %s\n", path)
		return {}
	}
	defer stbi.image_free(pixels)
	return dev.create_texture_rgba(dev, int(w), int(h), pixels[:w*h*4])
}
