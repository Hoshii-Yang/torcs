// Vulkan backend probe: offscreen pixel assertions (alpha-test, blend,
// texture orientation) and, with --windowed, swapchain present + resize.
// Run with SwiftShader: VK_ICD_FILENAMES=/opt/meta-chromium/vk_swiftshader_icd.json
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "../../rhi"

Vertex :: struct {
	pos:    [3]f32,
	color:  [3]f32,
	uv:     [2]f32,
	normal: [3]f32,
}

failures := 0

check :: proc(name: string, cond: bool, detail: string = "") {
	if cond {
		fmt.printf("PASS %s %s\n", name, detail)
	} else {
		fmt.printf("FAIL %s %s\n", name, detail)
		failures += 1
	}
}

near :: proc(v: u8, want: int, tol: int = 12) -> bool {
	return abs(int(v) - want) <= tol
}

pixel :: proc(pixels: []u8, w, x, y: int) -> [4]u8 {
	i := (y * w + x) * 4
	return {pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3]}
}

main :: proc() {
	windowed := false
	for arg in os.args[1:] {
		if arg == "--windowed" { windowed = true }
	}
	if windowed {
		run_windowed()
	} else {
		run_offscreen()
	}
	if failures > 0 {
		fmt.printf("vkprobe: %d failures\n", failures)
		os.exit(1)
	}
	fmt.println("vkprobe: all passed")
}

run_offscreen :: proc() {
	dev: rhi.Device
	if !rhi.init_vulkan(&dev) {
		fmt.println("FAIL init_vulkan (no ICD? set VK_ICD_FILENAMES)")
		failures += 1
		return
	}
	defer dev.shutdown(&dev)
	prog, ok := dev.create_program(&dev, "", "")
	check("create_program", ok)
	if !ok { return }
	defer dev.destroy_program(&dev, &prog)

	// Full-screen quad, identity MVP. Vertex y=+1 is screen top after the
	// shader Y-flip; uv.y=0 at top so texture row 0 lands on top.
	verts := [?]Vertex{
		{{-1, 1, 0}, {1, 1, 1}, {0, 0}, {0, 0, 1}},
		{{1, 1, 0}, {1, 1, 1}, {1, 0}, {0, 0, 1}},
		{{1, -1, 0}, {1, 1, 1}, {1, 1}, {0, 0, 1}},
		{{-1, -1, 0}, {1, 1, 1}, {0, 1}, {0, 0, 1}},
	}
	indices := [?]u32{0, 1, 2, 0, 2, 3}
	vbuf := dev.create_buffer(&dev, .Vertex, mem.slice_to_bytes(verts[:]), size_of(Vertex))
	ibuf := dev.create_buffer(&dev, .Index, mem.slice_to_bytes(indices[:]), size_of(u32))
	defer dev.destroy_buffer(&dev, &vbuf)
	defer dev.destroy_buffer(&dev, &ibuf)

	// 2x2 texture: left column red alpha 0, right column red alpha 255.
	tex_pixels := [?]u8{
		255, 0, 0, 0,   255, 0, 0, 255,
		255, 0, 0, 0,   255, 0, 0, 255,
	}
	tex := dev.create_texture_rgba(&dev, 2, 2, tex_pixels[:])
	defer dev.destroy_texture(&dev, &tex)
	check("create_texture", tex.id != 0)

	attrs := []rhi.Vertex_Attr{{0, 3, 0}, {1, 3, 12}, {2, 2, 24}, {3, 3, 32}}
	pipe := rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex), depth_test = false}
	pipe_blend := pipe
	pipe_blend.blend = true
	ident := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}

	// Case 1: alpha-test on -> left half discarded (clear blue shows),
	// right half red.
	dev.set_viewport(&dev, 64, 64)
	dev.begin_frame(&dev, 0, 0, 1, 1)
	dev.begin_main_pass(&dev)
	dev.set_uniform_mat4(&dev, prog, "u_mvp", &ident)
	dev.set_uniform_i32(&dev, prog, "u_use_tex", 1)
	dev.set_uniform_i32(&dev, prog, "u_alpha_test", 1)
	dev.draw(&dev, &pipe, vbuf, ibuf, 6, &tex)
	pixels, w, h, cok := dev.capture(&dev)
	check("capture alpha-test", cok && w == 64 && h == 64)
	if cok {
		left := pixel(pixels, w, 8, 32)
		right := pixel(pixels, w, 56, 32)
		check("alpha-test discards transparent texels",
			near(left.b, 255) && near(left.r, 0), fmt.tprintf("left=%v", left))
		check("alpha-test keeps opaque texels",
			near(right.r, 255) && near(right.b, 0), fmt.tprintf("right=%v", right))
		delete(pixels)
	}
	dev.end_frame(&dev) // safe no-op after capture

	// Case 2: blend, alpha-test off, uniform green alpha 128 over blue.
	green := [?]u8{0, 255, 0, 128, 0, 255, 0, 128, 0, 255, 0, 128, 0, 255, 0, 128}
	gtex := dev.create_texture_rgba(&dev, 2, 2, green[:])
	defer dev.destroy_texture(&dev, &gtex)
	dev.set_viewport(&dev, 64, 64)
	dev.begin_frame(&dev, 0, 0, 1, 1)
	dev.begin_main_pass(&dev)
	dev.set_uniform_i32(&dev, prog, "u_alpha_test", 0)
	dev.draw(&dev, &pipe_blend, vbuf, ibuf, 6, &gtex)
	pixels2, w2, _, cok2 := dev.capture(&dev)
	check("capture blend", cok2)
	if cok2 {
		mid := pixel(pixels2, w2, 32, 32)
		check("blend mixes texel alpha",
			near(mid.g, 128, 16) && near(mid.b, 127, 16) && near(mid.r, 0),
			fmt.tprintf("mid=%v", mid))
		delete(pixels2)
	}
	dev.end_frame(&dev)

	// Case 3: no texture, vertex colour path + resize of offscreen target.
	dev.set_viewport(&dev, 32, 16)
	dev.begin_frame(&dev, 0.25, 0.5, 0.75, 1)
	dev.begin_main_pass(&dev)
	dev.set_uniform_i32(&dev, prog, "u_use_tex", 0)
	dev.draw(&dev, &pipe, vbuf, ibuf, 6, nil)
	pixels3, w3, h3, cok3 := dev.capture(&dev)
	check("capture resized target", cok3 && w3 == 32 && h3 == 16)
	if cok3 {
		mid := pixel(pixels3, w3, 16, 8)
		check("vertex colour white quad",
			near(mid.r, 255) && near(mid.g, 255) && near(mid.b, 255),
			fmt.tprintf("mid=%v", mid))
		delete(pixels3)
	}
	dev.end_frame(&dev)

	// Case 4 (Phase 9): lit ground + shadow map. Sun straight overhead,
	// occluder quad covers the left half in the shadow pass only, so the
	// left half of the ground is shadowed (ambient only) and the right
	// half fully lit. Ortho identity-ish projection, world z up.
	{
		shadow_prog, sok := dev.create_program_kind(&dev, .Shadow_Depth)
		check("create shadow program", sok)
		sky_prog, kyok := dev.create_program_kind(&dev, .Sky)
		check("create sky program", kyok)
		shadow_tex := dev.create_shadow_map(&dev, 256)
		check("create shadow map", shadow_tex.id != 0)
		defer dev.destroy_texture(&dev, &shadow_tex)
		defer dev.destroy_program(&dev, &shadow_prog)
		defer dev.destroy_program(&dev, &sky_prog)

		// CCW in xy (front face toward +z camera/sun).
		ground := [?]Vertex{
			{{-2, -2, 0}, {1, 1, 1}, {0, 1}, {0, 0, 1}},
			{{2, -2, 0}, {1, 1, 1}, {1, 1}, {0, 0, 1}},
			{{2, 2, 0}, {1, 1, 1}, {1, 0}, {0, 0, 1}},
			{{-2, 2, 0}, {1, 1, 1}, {0, 0}, {0, 0, 1}},
		}
		occluder := [?]Vertex{
			{{-2, -2, 1}, {1, 1, 1}, {0, 1}, {0, 0, 1}},
			{{0, -2, 1}, {1, 1, 1}, {1, 1}, {0, 0, 1}},
			{{0, 2, 1}, {1, 1, 1}, {1, 0}, {0, 0, 1}},
			{{-2, 2, 1}, {1, 1, 1}, {0, 0}, {0, 0, 1}},
		}
		gbuf := dev.create_buffer(&dev, .Vertex, mem.slice_to_bytes(ground[:]), size_of(Vertex))
		obuf := dev.create_buffer(&dev, .Vertex, mem.slice_to_bytes(occluder[:]), size_of(Vertex))
		defer dev.destroy_buffer(&dev, &gbuf)
		defer dev.destroy_buffer(&dev, &obuf)

		// ortho(-2,2,-2,2,-5,5) column-major
		ortho := [16]f32{0.5,0,0,0, 0,0.5,0,0, 0,0,-0.2,0, 0,0,0,1}
		fu := rhi.Frame_Uniforms{
			light_vp = ortho,
			sun_dir = {0, 0, 1, 1},
			sun_color = {1, 1, 1, 0.8},
			ambient = {0.2, 0.2, 0.2, 0},
			fog_params = {350, 2600, 1.0 / 256, 0.0015},
			cam_pos = {0, 0, 10, 1},
			sky_horizon = {1, 0, 0, 1},
			sky_zenith = {0, 0, 1, 1},
		}
		dev.set_frame_uniforms(&dev, &fu)
		dev.set_shadow_texture(&dev, &shadow_tex)

		pipe_shadow := rhi.Pipeline{program = shadow_prog, attrs = attrs,
			stride = size_of(Vertex), depth_test = true,
			no_color_write = true, shadow_pass = true, depth_bias = 2}
		pipe_lit := rhi.Pipeline{program = prog, attrs = attrs,
			stride = size_of(Vertex), depth_test = true}

		dev.set_viewport(&dev, 64, 64)
		dev.begin_frame(&dev, 0, 0, 0, 1)
		dev.begin_shadow_pass(&dev, &shadow_tex)
		dev.set_uniform_mat4(&dev, shadow_prog, "u_mvp", &ortho)
		dev.set_uniform_vec4(&dev, shadow_prog, "u_mat_emis_flags",
			{0, 0, 0, rhi.draw_flags(false, false, false)})
		dev.draw(&dev, &pipe_shadow, obuf, ibuf, 6, nil)
		dev.begin_main_pass(&dev)
		dev.set_uniform_mat4(&dev, prog, "u_mvp", &ortho)
		dev.set_uniform_vec4(&dev, prog, "u_model_pos_yaw", {})
		dev.set_uniform_vec4(&dev, prog, "u_mat_amb", {1, 1, 1, 50})
		dev.set_uniform_vec4(&dev, prog, "u_mat_emis_flags",
			{0, 0, 0, rhi.draw_flags(false, false, true)})
		dev.set_uniform_vec4(&dev, prog, "u_mat_spec", {})
		dev.draw(&dev, &pipe_lit, gbuf, ibuf, 6, nil)
		pixels4, w4, _, cok4 := dev.capture(&dev)
		check("capture lit+shadow", cok4)
		if cok4 {
			left := pixel(pixels4, w4, 16, 32)
			right := pixel(pixels4, w4, 48, 32)
			// shadowed: 0.2 ambient + 0.2 diffuse*(1-0.8) = 0.36 -> ~92
			// lit: 0.2 + 1.0 = 1.2 -> clamped 255
			check("shadowed half is dark", near(left.r, 92, 24),
				fmt.tprintf("left=%v", left))
			check("lit half is bright", near(right.r, 255, 8),
				fmt.tprintf("right=%v", right))
			delete(pixels4)
		}
		dev.end_frame(&dev)
		dev.set_shadow_texture(&dev, nil)

		// Case 5: sky gradient (horizon red, zenith blue).
		pipe_sky := rhi.Pipeline{program = sky_prog, attrs = attrs,
			stride = size_of(Vertex), depth_test = true,
			depth_write_disable = true, depth_lequal = true}
		dev.set_viewport(&dev, 64, 64)
		dev.begin_frame(&dev, 0, 0, 0, 1)
		dev.begin_main_pass(&dev)
		sky_verts := [?]Vertex{
			{{-1, 1, 1}, {1, 1, 1}, {0, 0}, {}},
			{{1, 1, 1}, {1, 1, 1}, {1, 0}, {}},
			{{1, -1, -1}, {1, 1, 1}, {1, 1}, {}},
			{{-1, -1, -1}, {1, 1, 1}, {0, 1}, {}},
		}
		skybuf := dev.create_buffer(&dev, .Vertex, mem.slice_to_bytes(sky_verts[:]), size_of(Vertex))
		defer dev.destroy_buffer(&dev, &skybuf)
		dev.set_uniform_mat4(&dev, sky_prog, "u_mvp", &ident)
		dev.set_uniform_vec4(&dev, sky_prog, "u_mat_emis_flags",
			{0, 0, 0, rhi.draw_flags(false, false, false)})
		dev.draw(&dev, &pipe_sky, skybuf, ibuf, 6, nil)
		pixels5, w5, _, cok5 := dev.capture(&dev)
		check("capture sky gradient", cok5)
		if cok5 {
			top := pixel(pixels5, w5, 32, 4)
			bottom := pixel(pixels5, w5, 32, 60)
			check("sky zenith blue on top", top.b > top.r + 40,
				fmt.tprintf("top=%v", top))
			check("sky horizon red at bottom", bottom.r > bottom.b + 40,
				fmt.tprintf("bottom=%v", bottom))
			delete(pixels5)
		}
		dev.end_frame(&dev)
	}
}
