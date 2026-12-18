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

	prog, ok := dev.create_program(&dev, VS, FS)
	if !ok { os.exit(1) }
	attrs := []rhi.Vertex_Attr{{0, 3, 0}, {1, 3, 12}, {2, 2, 24}}
	pipe := rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex), depth_test = true}

	track_mesh := build_track_mesh(&dev, tr)
	car_mesh := build_box(&dev, 4.4, 1.9, 1.2, {0.8, 0.1, 0.1})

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
	frame := 0
	running := true
	for running {
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { running = false }
			if ev.type == .KEY_DOWN && ev.key.key == sdl.K_ESCAPE { running = false }
		}
		dev.set_viewport(&dev, W, H)
		dev.begin_frame(&dev, 0.45, 0.65, 0.85, 1)

		proj := mat_perspective(math.to_radians(f32(60)), f32(W)/f32(H), 0.1, 4000)
		view: Mat4
		if topdown {
			view = mat_look_at({cx, cy, span * 0.75}, {cx, cy, 0}, {0, 1, 0})
		} else {
			h := f32(start.heading)
			eye := [3]f32{f32(start.pos.x) - math.cos(h)*14, f32(start.pos.y) - math.sin(h)*14, f32(start.z) + 6}
			tgt := [3]f32{f32(start.pos.x) + math.cos(h)*20, f32(start.pos.y) + math.sin(h)*20, f32(start.z) + 1}
			view = mat_look_at(eye, tgt, {0, 0, 1})
		}
		vp := mat_mul(proj, view)
		dev.set_uniform_i32(&dev, prog, "u_use_tex", 0)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &vp)
		dev.draw(&dev, &pipe, track_mesh.vbuf, track_mesh.ibuf, track_mesh.index_count, nil)

		model := mat_translate_rotz(f32(start.pos.x), f32(start.pos.y), f32(start.z), f32(start.heading))
		mvp := mat_mul(vp, model)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &mvp)
		dev.draw(&dev, &pipe, car_mesh.vbuf, car_mesh.ibuf, car_mesh.index_count, nil)

		if screenshot != "" && frame == 2 {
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
