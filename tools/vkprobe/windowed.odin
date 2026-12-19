package main

import "core:c"
import "core:fmt"
import "core:mem"
import sdl "vendor:sdl3"
import vk "vendor:vulkan"
import "../../rhi"

// Windowed probe: SDL Vulkan surface + swapchain present for 60 frames,
// a mid-run resize, and a capture pixel assertion. Needs a display
// (Xvfb works) and a Vulkan ICD (SwiftShader).
run_windowed :: proc() {
	if !sdl.Init(sdl.INIT_VIDEO) {
		fmt.printf("FAIL SDL_Init: %s\n", sdl.GetError())
		failures += 1
		return
	}
	defer sdl.Quit()
	window := sdl.CreateWindow("vkprobe", 320, 240, sdl.WINDOW_VULKAN | sdl.WINDOW_RESIZABLE)
	if window == nil {
		fmt.printf("FAIL CreateWindow: %s\n", sdl.GetError())
		failures += 1
		return
	}
	defer sdl.DestroyWindow(window)

	ext_count: u32
	exts := sdl.Vulkan_GetInstanceExtensions(&ext_count)
	extensions := exts[:ext_count]
	info := rhi.Vulkan_Window_Info{
		instance_extensions = extensions,
		create_surface = proc(user: rawptr, instance: rawptr) -> rawptr {
			surface: vk.SurfaceKHR
			if !sdl.Vulkan_CreateSurface((^sdl.Window)(user),
				vk.Instance(instance), nil, &surface) {
				fmt.printf("[vkprobe] Vulkan_CreateSurface: %s\n", sdl.GetError())
				return nil
			}
			return rawptr(uintptr(surface))
		},
		destroy_surface = proc(user: rawptr, instance: rawptr, surface: rawptr) {
			sdl.Vulkan_DestroySurface(vk.Instance(instance),
				vk.SurfaceKHR(uintptr(surface)), nil)
		},
		user = rawptr(window),
	}
	dev: rhi.Device
	if !rhi.init_vulkan(&dev, &info) {
		fmt.println("FAIL init_vulkan windowed")
		failures += 1
		return
	}
	defer dev.shutdown(&dev)
	prog, ok := dev.create_program(&dev, "", "")
	check("windowed create_program", ok)
	if !ok { return }
	defer dev.destroy_program(&dev, &prog)

	verts := [?]Vertex{
		{{-1, 1, 0}, {1, 0, 0}, {0, 0}, {0, 0, 1}},
		{{1, 1, 0}, {0, 1, 0}, {1, 0}, {0, 0, 1}},
		{{1, -1, 0}, {0, 0, 1}, {1, 1}, {0, 0, 1}},
		{{-1, -1, 0}, {1, 1, 0}, {0, 1}, {0, 0, 1}},
	}
	indices := [?]u32{0, 1, 2, 0, 2, 3}
	vbuf := dev.create_buffer(&dev, .Vertex, mem.slice_to_bytes(verts[:]), size_of(Vertex))
	ibuf := dev.create_buffer(&dev, .Index, mem.slice_to_bytes(indices[:]), size_of(u32))
	defer dev.destroy_buffer(&dev, &vbuf)
	defer dev.destroy_buffer(&dev, &ibuf)
	attrs := []rhi.Vertex_Attr{{0, 3, 0}, {1, 3, 12}, {2, 2, 24}, {3, 3, 32}}
	pipe := rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex), depth_test = false}
	ident := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}

	frames := 0
	captured := false
	for frame in 0 ..< 90 {
		ev: sdl.Event
		for sdl.PollEvent(&ev) {
			_ = ev
		}
		if frame == 30 {
			sdl.SetWindowSize(window, 480, 300)
			fmt.println("[vkprobe] resized window to 480x300")
		}
		w, h: c.int
		sdl.GetWindowSizeInPixels(window, &w, &h)
		dev.set_viewport(&dev, int(w), int(h))
		dev.begin_frame(&dev, 0.1, 0.2, 0.3, 1)
		dev.begin_main_pass(&dev)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &ident)
		dev.set_uniform_i32(&dev, prog, "u_use_tex", 0)
		dev.draw(&dev, &pipe, vbuf, ibuf, 6, nil)
		if frame == 60 {
			pixels, cw, ch, cok := dev.capture(&dev)
			check("windowed capture", cok, fmt.tprintf("%dx%d", cw, ch))
			if cok {
				mid := pixel(pixels, cw, cw / 2, ch / 2)
				// Centre lies on the TL(red)-BR(blue) diagonal: ~(0.5,0,0.5).
				check("windowed capture pixels",
					near(mid.r, 128, 40) && near(mid.g, 0, 40) && near(mid.b, 128, 40),
					fmt.tprintf("mid=%v", mid))
				delete(pixels)
				captured = true
			}
		}
		dev.end_frame(&dev)
		frames += 1
	}
	check("windowed presented 90 frames", frames == 90)
	check("windowed capture done", captured)
}
