// Client entry: SDL3 window + OpenGL 4.6 via RHI.
// Usage: client [--frames N] [--screenshot out.ppm]
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:mem"
import sdl "vendor:sdl3"
import gl "vendor:OpenGL"
import "../rhi"

VS :: `#version 450 core
layout(location=0) in vec3 pos;
layout(location=1) in vec3 color;
out vec3 v_color;
void main() {
	v_color = color;
	gl_Position = vec4(pos, 1.0);
}
`

FS :: `#version 450 core
in vec3 v_color;
out vec4 frag;
void main() { frag = vec4(v_color, 1.0); }
`

main :: proc() {
	frames_limit := -1
	screenshot := ""
	args := os.args
	for i := 1; i < len(args); i += 1 {
		if args[i] == "--frames" && i + 1 < len(args) {
			frames_limit = strconv.atoi(args[i + 1]); i += 1
		} else if args[i] == "--screenshot" && i + 1 < len(args) {
			screenshot = args[i + 1]; i += 1
		}
	}

	if !sdl.Init(sdl.INIT_VIDEO) {
		fmt.eprintf("SDL_Init failed: %s\n", sdl.GetError())
		os.exit(1)
	}
	defer sdl.Quit()

	sdl.GL_SetAttribute(sdl.GL_CONTEXT_MAJOR_VERSION, 4)
	sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, 6)
	// note: context creation below retries lower versions if 4.6 unavailable (e.g. llvmpipe)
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
		for minor in ([?]i32{5, 3, 0}) {
			fmt.eprintf("[client] GL 4.%d context failed (%s), retrying lower\n", minor + 1, sdl.GetError())
			sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, minor)
			if minor == 0 { sdl.GL_SetAttribute(sdl.GL_CONTEXT_MAJOR_VERSION, 3); sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, 3) }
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

	verts := [?]f32{
		-0.6, -0.5, 0, 1, 0, 0,
		 0.6, -0.5, 0, 0, 1, 0,
		 0.0,  0.6, 0, 0, 0, 1,
	}
	vbuf := dev.create_buffer(&dev, .Vertex, mem.slice_data_cast([]byte, verts[:]), 24)
	attrs := []rhi.Vertex_Attr{{0, 3, 0}, {1, 3, 12}}
	pipe := rhi.Pipeline{program = prog, attrs = attrs, stride = 24, depth_test = true}

	frame := 0
	running := true
	for running {
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			if ev.type == .QUIT { running = false }
			if ev.type == .KEY_DOWN && ev.key.key == sdl.K_ESCAPE { running = false }
		}
		dev.set_viewport(&dev, W, H)
		dev.begin_frame(&dev, 0.08, 0.10, 0.16, 1)
		dev.draw(&dev, &pipe, vbuf, {}, 3, nil)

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
	// flip vertically
	row := w * 3
	for y := h - 1; y >= 0; y -= 1 {
		os.write(f, pixels[y * row:(y + 1) * row])
	}
}
