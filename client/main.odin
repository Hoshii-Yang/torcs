// Client entry: SDL3 window + OpenGL 4.6 via RHI, renders the track mesh
// and a placeholder car. Usage: client [--frames N] [--screenshot out.ppm]
// [--topdown] [--track path.xml]
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import sdl "vendor:sdl3"
import gl "vendor:OpenGL"
import "../rhi"
import "../track"
import "../assets"
import "../race"
import "../sim"
import stbi "vendor:stb/image"
import "core:c"
import "core:strings"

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

main :: proc() {
	frames_limit := -1
	screenshot := ""
	topdown := false
	autopilot := false
	show_menu := false
	track_path := "reference/speed-dreams-data/data/tracks/circuit/jarama/jarama.xml"
	args := os.args
	for i := 1; i < len(args); i += 1 {
		switch args[i] {
		case "--frames":
			if i + 1 < len(args) { frames_limit, _ = strconv.parse_int(args[i+1]); i += 1 }
		case "--screenshot":
			if i + 1 < len(args) { screenshot = args[i+1]; i += 1 }
		case "--topdown":
			topdown = true
		case "--autopilot":
			autopilot = true
		case "--menu":
			show_menu = true
		case "--track":
			if i + 1 < len(args) { track_path = args[i+1]; i += 1 }
		}
	}

	tr, terr := track.load_file(track_path)
	if terr != .None {
		fmt.eprintf("track load failed: %v (%s)\n", terr, track_path)
		os.exit(1)
	}
	fmt.printf("[client] track %s: %d segments, %.1f m, closure %.4f m\n",
		tr.name, len(tr.segments), tr.total_length, tr.closure_error)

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
		// Retry lower versions (e.g. Mesa llvmpipe caps at 4.5).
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

	audio: Audio
	audio_init(&audio, "reference/speed-dreams-data/data/cars/models/sc-cavallo-360/360.wav")
	defer audio_shutdown(&audio)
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

	track_parts := build_track_parts(&dev, tr)
	track_tex: [3]rhi.Texture
	{
		dir := "reference/speed-dreams-data/data/tracks/circuit/jarama/"
		for part, i in track_parts {
			track_tex[i] = load_texture(&dev, strings.concatenate({dir, part.texture_name}))
		}
	}
	car_mesh, car_tex := build_car(&dev)
	use_tex := car_tex.id != 0

	// Track bounds for topdown camera.
	min_x, min_y := f32(1e9), f32(1e9)
	max_x, max_y := f32(-1e9), f32(-1e9)
	for seg in tr.segments {
		for p in ([?]track.Vec2{seg.start_pos, seg.end_pos}) {
			min_x = min(min_x, f32(p.x)); max_x = max(max_x, f32(p.x))
			min_y = min(min_y, f32(p.y)); max_y = max(max_y, f32(p.y))
		}
	}
	cx, cy := (min_x + max_x) / 2, (min_y + max_y) / 2
	span := max(max_x - min_x, max_y - min_y)

	start := track.point_at(tr, 0, 0)
	car: sim.Car
	sim.car_init(&car, sim.cavallo_360_params(), start.pos.x, start.pos.y, start.heading)
	binding := race.Track_Binding{tr = tr}
	race.bind(&binding, &car)
	driver := race.Test_Driver{gear = 1}
	gear := 1
	paused := show_menu
	menu_sel := 0
	accum := 0.0
	last_ticks := sdl.GetTicks()
	lt: race.Lap_Timer
	launch_steps := 0
	frame := 0
	running := true
	for running {
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { running = false }
			if ev.type == .KEY_DOWN {
				switch ev.key.key {
				case sdl.K_ESCAPE: running = false
				case sdl.K_P: paused = !paused
				case sdl.K_RETURN: if show_menu { show_menu = false; paused = false }
				case sdl.K_DOWN: menu_sel = min(menu_sel + 1, 1)
				case sdl.K_UP: menu_sel = max(menu_sel - 1, 0)
				case sdl.K_R:
					sim.car_init(&car, sim.cavallo_360_params(), start.pos.x, start.pos.y, start.heading)
					race.bind(&binding, &car)
					gear = 1; driver.gear = 1; launch_steps = 0; lt = {}
				case sdl.K_E: gear = min(gear + 1, 6)
				case sdl.K_Q: gear = max(gear - 1, -1)
				}
			}
		}
		// --- physics fixed-step accumulator (500 Hz) ---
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
					ctrl = race.driver_control(&driver, tr, &car)
				} else {
					if keys[sdl.Scancode.W] || keys[sdl.Scancode.UP] { ctrl.throttle = 1 }
					if keys[sdl.Scancode.S] || keys[sdl.Scancode.DOWN] { ctrl.brake = 1 }
					if keys[sdl.Scancode.A] || keys[sdl.Scancode.LEFT] { ctrl.steer = 1 }
					if keys[sdl.Scancode.D] || keys[sdl.Scancode.RIGHT] { ctrl.steer = -1 }
					if keys[sdl.Scancode.SPACE] { ctrl.ebrake = 1 }
					ctrl.gear = gear
					if gamepad != nil {
						ax := f64(sdl.GetGamepadAxis(gamepad, .LEFTX)) / 32768
						if abs(ax) > 0.08 { ctrl.steer = -ax }
						rt := f64(sdl.GetGamepadAxis(gamepad, .RIGHT_TRIGGER)) / 32768
						lt2 := f64(sdl.GetGamepadAxis(gamepad, .LEFT_TRIGGER)) / 32768
						if rt > 0.02 { ctrl.throttle = rt }
						if lt2 > 0.02 { ctrl.brake = lt2 }
					}
				}
				if launch_steps < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
				else if launch_steps < 600 { ctrl.clutch = 1 - f64(launch_steps - 100) / 500 }
				launch_steps += 1
				sim.step(&car, ctrl, sim.DT_500HZ)
			}
			q := track.query(tr, car.st.pos.x, car.st.pos.y, binding.last_s)
			race.lap_update(&lt, q.s, tr.total_length, car.st.time)
		}
		dev.set_viewport(&dev, W, H)
		dev.begin_frame(&dev, 0.45, 0.65, 0.85, 1)

		proj := mat_perspective(math.to_radians(f32(60)), f32(W)/f32(H), 0.1, 4000)
		view: Mat4
		if topdown {
			view = mat_look_at({cx, cy, span * 0.75}, {cx, cy, 0}, {0, 1, 0})
		} else {
			h := f32(car.st.yaw)
			eye := [3]f32{f32(car.st.pos.x) - math.cos(h)*13, f32(car.st.pos.y) - math.sin(h)*13, f32(car.st.pos.z) + 5.5}
			tgt := [3]f32{f32(car.st.pos.x) + math.cos(h)*18, f32(car.st.pos.y) + math.sin(h)*18, f32(car.st.pos.z) + 1}
			view = mat_look_at(eye, tgt, {0, 0, 1})
		}
		vp := mat_mul(proj, view)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &vp)
		for part, i in track_parts {
			dev.set_uniform_i32(&dev, prog, "u_use_tex", track_tex[i].id != 0 ? 1 : 0)
			dev.draw(&dev, &pipe, part.mesh.vbuf, part.mesh.ibuf, part.mesh.index_count, &track_tex[i])
		}

		model := mat_translate_rotz(f32(car.st.pos.x), f32(car.st.pos.y), f32(car.st.pos.z), f32(car.st.yaw))
		mvp := mat_mul(vp, model)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &mvp)
		dev.set_uniform_i32(&dev, prog, "u_use_tex", use_tex ? 1 : 0)
		dev.draw(&dev, &pipe, car_mesh.vbuf, car_mesh.ibuf, car_mesh.index_count, &car_tex)

		speed_kmh := math.sqrt(car.st.vel_local.x*car.st.vel_local.x + car.st.vel_local.y*car.st.vel_local.y) * 3.6
		cur_lap := lt.started ? car.st.time - lt.lap_start : 0
		draw_hud(&dev, &pipe, prog, speed_kmh, car.st.engine.rads / race.RPM, car.st.trans.gear, cur_lap, lt.best_lap, paused && !show_menu)
		audio_update(&audio, car.st.engine.rads / race.RPM, autopilot ? 0.8 : 0.3)
		if show_menu {
			draw_menu(&dev, &pipe, prog, menu_sel)
		}

		if screenshot != "" && frame == frames_limit - 1 {
			save_ppm(screenshot, W, H)
			fmt.printf("[client] screenshot saved: %s\n", screenshot)
		}
		sdl.GL_SwapWindow(window)
		frame += 1
		if frames_limit >= 0 && frame >= frames_limit { running = false }
	}
	fmt.printf("[client] rendered %d frames\n", frame)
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

// Load the official ACC car model + PNG texture; fall back to a box.
build_car :: proc(dev: ^rhi.Device) -> (Mesh, rhi.Texture) {
	dir := "reference/speed-dreams-data/data/cars/models/sc-cavallo-360/"
	acc, ok := assets.load_acc("reference/speed-dreams-data/data/cars/models/sc-cavallo-360/sc-cavallo-360.acc")
	if !ok {
		fmt.eprintln("[client] ACC load failed, using box")
		return build_box(dev, 4.4, 1.9, 1.2, {0.8, 0.1, 0.1}), {}
	}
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
	fmt.printf("[client] ACC car: %d verts, texture %s\n", len(verts), acc.texture)

	tex: rhi.Texture
	if acc.texture != "" {
		tex = load_texture(dev, strings.concatenate({dir, acc.texture}))
	}
	return mesh, tex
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
	fmt.printf("[client] texture %s %dx%d\n", path, w, h)
	return dev.create_texture_rgba(dev, int(w), int(h), pixels[:w*h*4])
}
