// Client entry: SDL3 window + RHI backend (OpenGL 4.6 default, Vulkan,
// D3D11 on Windows). Content (tracks/cars) comes from the catalog scan
// (data/ full set + base assets); the menu lists everything installed and
// Enter loads the selection for real. B toggles GL <-> Vulkan at runtime.
//
// Usage: client [--menu] [--track <id|name|path.xml>] [--car <id|name|path.xml>]
//               [--backend gl|vulkan|d3d11] [--autopilot] [--frames N]
//               [--screenshot out.ppm] [--topdown]
//               [--scene on|off]  official ACC scene vs procedural ribbon (T toggles)
//               [--lighting on|off] [--shadows on|off|low|high]
//               [--sun az,el] [--time noon|morning|dusk]  (L toggles lighting)
//               [--res WxH]  windowed size (default 960x540)
//               [--fullscreen]  start fullscreen (F11 toggles at runtime)
//               [--backend-test]  scripted switch+resize+fullscreen check
//               [--bench]  autopilot benchmark: per-phase frame stats
//               [--physics-thread on|off]  500Hz physics thread (default on)
//               [--hot-reload]  load driving logic from build/game.so and
//                               reload it on change (default off)
//               [--game-lib path]  game library path (default build/game.so)
//               [--list]   (print catalog and exit)
package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import sdl "vendor:sdl3"
import stbi "vendor:stb/image"
import "../assets"
import "../content"
import "../race"
import "../rhi"
import "../sim"
import "../track"
import "../vehicle"

BASE_TRACK_DIR :: "reference/speed-dreams-data/data/tracks/circuit/jarama"
BASE_CAR_DIR :: "reference/speed-dreams-data/data/cars/models/sc-cavallo-360"
SHARED_TEX_DIR :: "reference/speed-dreams-data/data/data/textures"

// Phase 11 benchmark instrumentation (backend only).
Perf :: struct {
	enabled: bool,
	warmup: int,
	frame_ms: [dynamic]f64,
	phys_ms, shadow_ms, main_ms, hud_ms, present_ms: f64,
	draws, shadow_draws, tris: int,
	samples: int,
	load_ms: u64,
}
perf: Perf
perf_now :: proc() -> u64 { return sdl.GetPerformanceCounter() }
perf_ms :: proc(a, b: u64) -> f64 {
	return f64(b - a) * 1000 / f64(sdl.GetPerformanceFrequency())
}

// One loaded track+car combination with its GPU resources.
Session :: struct {
	tr:          ^track.Track,
	veh:         ^vehicle.Vehicle_Params,
	params:      sim.Car_Params,
	gear_max:    int,
	track_parts: [3]Track_Part,
	track_tex:   [3]rhi.Texture,
	scene_chunks: []Scene_Chunk,
	scene_groups: []Scene_Group,
	vis_keys: [dynamic]Vis_Key,
	scene_tex:    []rhi.Texture,
	scene_ok:     bool,
	scene_tris:   int,
	stat_draws:   int, // scene draw calls last frame
	stat_tris:    int, // scene triangles drawn last frame
	car_mesh:    Mesh,
	car_tex:     rhi.Texture,
	sky_mesh:    Mesh,
	sky_tex:     rhi.Texture, // background-sky.png panorama, id 0 = gradient
	shadow_tex:  rhi.Texture, // shadow map, id 0 = shadows unavailable
	stat_shadow_draws: int,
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
	for &grp in s.scene_groups {
		dev.destroy_buffer(dev, &grp.mesh.vbuf)
		dev.destroy_buffer(dev, &grp.mesh.ibuf)
	}
	delete(s.scene_groups)
	delete(s.scene_chunks)
	delete(s.vis_keys)
	for &tex in s.scene_tex {
		if tex.id != 0 { dev.destroy_texture(dev, &tex) }
	}
	delete(s.scene_tex)
	dev.destroy_buffer(dev, &s.car_mesh.vbuf)
	dev.destroy_buffer(dev, &s.car_mesh.ibuf)
	if s.car_tex.id != 0 { dev.destroy_texture(dev, &s.car_tex) }
	dev.destroy_buffer(dev, &s.sky_mesh.vbuf)
	dev.destroy_buffer(dev, &s.sky_mesh.ibuf)
	if s.sky_tex.id != 0 { dev.destroy_texture(dev, &s.sky_tex) }
	if s.shadow_tex.id != 0 { dev.destroy_texture(dev, &s.shadow_tex) }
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

// Load one texture file (stb formats, plus SGI .rgb via assets).
// Returns texture and whether any texel is (semi-)transparent.
load_texture_file :: proc(dev: ^rhi.Device, path: string) -> (rhi.Texture, bool) {
	if strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".rgb") {
		w, h, pixels, ok := assets.load_sgi_rgba(path)
		if !ok {
			fmt.eprintf("[client] SGI texture load failed: %s\n", path)
			return {}, false
		}
		defer delete(pixels)
		return dev.create_texture_rgba(dev, w, h, pixels), has_transparency(pixels)
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	w, h, comp: c.int
	pixels := stbi.load(cpath, &w, &h, &comp, 4)
	if pixels == nil {
		fmt.eprintf("[client] texture load failed: %s\n", path)
		return {}, false
	}
	defer stbi.image_free(pixels)
	slice := pixels[:w*h*4]
	return dev.create_texture_rgba(dev, int(w), int(h), slice), has_transparency(slice)
}

has_transparency :: proc(pixels: []u8) -> bool {
	for i := 3; i < len(pixels); i += 4 {
		if pixels[i] < 250 { return true }
	}
	return false
}

// Directory listing as lower-case name -> full path (temp allocator).
dir_listing :: proc(dir: string) -> map[string]string {
	listing := make(map[string]string, context.temp_allocator)
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if err != nil { return listing }
	for e in entries {
		if e.type == .Regular {
			listing[strings.to_lower(e.name, context.temp_allocator)] =
				strings.concatenate({dir, "/", e.name}, context.temp_allocator)
		}
	}
	return listing
}

// Resolve a scene texture reference: track dir first, then the shared
// texture dir; basename fallback for subdir references; extension
// swaps (.rgb <-> .png/.jpg) for legacy names. "" when unresolved.
resolve_texture :: proc(name: string, track_listing, shared_listing: map[string]string) -> string {
	base := name
	if idx := strings.last_index(name, "/"); idx >= 0 { base = name[idx+1:] }
	if idx := strings.last_index(base, "\\"); idx >= 0 { base = base[idx+1:] }
	candidates: [dynamic]string
	append(&candidates, base)
	if dot := strings.last_index(base, "."); dot > 0 {
		stem := base[:dot]
		for ext in ([?]string{".png", ".jpg", ".rgb", ".jpeg"}) {
			append(&candidates, strings.concatenate({stem, ext}, context.temp_allocator))
		}
	}
	for cand in candidates {
		lower := strings.to_lower(cand, context.temp_allocator)
		if path, found := track_listing[lower]; found { return path }
	}
	for cand in candidates {
		lower := strings.to_lower(cand, context.temp_allocator)
		if path, found := shared_listing[lower]; found { return path }
	}
	return ""
}

// Parse the track's official ACC/AC scene and upload chunked batches.
// Failure leaves scene_ok=false and the client falls back to ribbon.
session_load_scene :: proc(dev: ^rhi.Device, s: ^Session, ti: ^content.Track_Info) {
	if ti.scene_path == "" {
		fmt.eprintf("[client] no scene file for %s, ribbon fallback\n", ti.id)
		return
	}
	t0 := sdl.GetTicks()
	scene, ok := assets.load_scene(ti.scene_path)
	if !ok {
		fmt.eprintf("[client] scene parse failed: %s, ribbon fallback\n", ti.scene_path)
		assets.destroy_scene(&scene)
		return
	}
	defer assets.destroy_scene(&scene)
	track_listing := dir_listing(ti.dir)
	shared_listing := dir_listing(SHARED_TEX_DIR)
	// Collect unique texture names, resolve paths, decode in parallel
	// (Phase 11), upload on this thread.
	uniq_names: [dynamic]string
	uniq_paths: [dynamic]string
	defer delete(uniq_names)
	defer delete(uniq_paths)
	name_to_uniq := make(map[string]int, context.temp_allocator)
	batch_uniq := make([]int, len(scene.batches), context.temp_allocator)
	missing := 0
	for batch, bi in scene.batches {
		batch_uniq[bi] = -1
		if batch.texture == "" { continue }
		if idx, found := name_to_uniq[batch.texture]; found {
			batch_uniq[bi] = idx
			continue
		}
		path := resolve_texture(batch.texture, track_listing, shared_listing)
		if path == "" {
			name_to_uniq[batch.texture] = -1
			missing += 1
			continue
		}
		append(&uniq_names, batch.texture)
		append(&uniq_paths, path)
		name_to_uniq[batch.texture] = len(uniq_names) - 1
		batch_uniq[bi] = len(uniq_names) - 1
	}
	t_decode := sdl.GetTicks()
	decoded := decode_textures_parallel(uniq_paths[:])
	decode_ms := sdl.GetTicks() - t_decode
	defer delete(decoded)
	textures: [dynamic]rhi.Texture
	uniq_tex := make([]int, len(uniq_names), context.temp_allocator)
	uniq_alpha := make([]bool, len(uniq_names), context.temp_allocator)
	tex_vram := 0 // bytes incl. mip chain estimate (x4/3)
	for d, i in decoded {
		uniq_tex[i] = -1
		if !d.ok {
			fmt.eprintf("[client] texture decode failed: %s\n", uniq_paths[i])
			missing += 1
			continue
		}
		tex := dev.create_texture_rgba(dev, d.w, d.h, d.pixels)
		delete(d.pixels)
		if tex.id == 0 {
			missing += 1
			continue
		}
		append(&textures, tex)
		uniq_tex[i] = len(textures) - 1
		uniq_alpha[i] = d.alpha
		tex_vram += d.w * d.h * 4 * 4 / 3
	}
	batch_tex := make([]int, len(scene.batches), context.temp_allocator)
	batch_alpha := make([]bool, len(scene.batches), context.temp_allocator)
	for _, bi in scene.batches {
		batch_tex[bi] = -1
		if batch_uniq[bi] >= 0 {
			batch_tex[bi] = uniq_tex[batch_uniq[bi]]
			batch_alpha[bi] = uniq_alpha[batch_uniq[bi]]
		}
	}
	fmt.printf("[client] scene textures: %d unique, decode %d ms (parallel), vram ~%.1f MB\n",
		len(uniq_names), decode_ms, f64(tex_vram) / 1048576)
	odx, ody, odz := track.scene_offset(s.tr)
	offset, residual := assets.refine_scene_offset(&scene, s.tr, {f32(odx), f32(ody), f32(odz)})
	fmt.printf("[client] scene offset (%.2f, %.2f, %.2f) refined (%.2f, %.2f), analytic inlier frac %.2f\n",
		odx, ody, odz, offset.x, offset.y, residual)
	s.scene_chunks, s.scene_groups = build_scene_chunks(dev, &scene, batch_tex, batch_alpha, offset)
	s.scene_tex = textures[:]
	s.scene_ok = len(s.scene_chunks) > 0
	s.scene_tris = scene.triangles
	fmt.printf("[client] scene %s: %d objects, %d tris, %d batches -> %d chunks/%d groups, %d textures (%d missing), %d ms, bounds x[%.0f,%.0f] y[%.0f,%.0f] z[%.0f,%.0f]\n",
		ti.id, scene.objects, scene.triangles, len(scene.batches),
		len(s.scene_chunks), len(s.scene_groups), len(s.scene_tex), missing, sdl.GetTicks() - t0,
		scene.bounds_min.x, scene.bounds_max.x, scene.bounds_min.y, scene.bounds_max.y,
		scene.bounds_min.z, scene.bounds_max.z)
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

session_load :: proc(dev: ^rhi.Device, s: ^Session, ti: ^content.Track_Info, ci: ^content.Car_Info, lighting: ^Lighting) -> bool {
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
	session_load_scene(dev, s, ti)
	s.car_mesh, s.car_tex = build_car(dev, ci, veh)
	sky_v_top: f32 = 0
	sky_path := strings.concatenate({ti.dir, "/background-sky.png"})
	if os.exists(sky_path) {
		s.sky_tex, sky_v_top = load_sky_texture(dev, sky_path)
	} else {
		delete(sky_path)
	}
	s.sky_mesh = build_sky_dome(dev, sky_v_top)
	if lighting.shadow_size > 0 && dev.create_shadow_map != nil {
		s.shadow_tex = dev.create_shadow_map(dev, lighting.shadow_size)
		if s.shadow_tex.id == 0 {
			fmt.eprintf("[client] shadow map creation failed, shadows off\n")
		}
	}
	lighting_apply_track(lighting, tr)
	fmt.printf("[client] sun dir (%.2f, %.2f, %.2f) ambient (%.2f, %.2f, %.2f) sky_tex %v shadow %d\n",
		lighting.sun_dir.x, lighting.sun_dir.y, lighting.sun_dir.z,
		lighting.ambient.x, lighting.ambient.y, lighting.ambient.z,
		s.sky_tex.id != 0, s.shadow_tex.width)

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
	fmt.printf("[client] track geometry bounds x[%.0f,%.0f] y[%.0f,%.0f]\n", min_x, max_x, min_y, max_y)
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

// Runtime backend switch: tear down session GPU resources + renderer,
// recreate on the target backend, reload the same track/car and restore
// race state (car, lap timer, gear, launch, driver). Falls back to the
// old backend if the target cannot initialise.
// win_w/win_h are the windowed size (restored when leaving fullscreen);
// fullscreen state is carried over to the recreated window.
switch_backend :: proc(rend: ^Renderer, sess: ^Session, cat: ^content.Catalog,
	sel_track, sel_car: int, target: rhi.Backend, win_w, win_h: int,
	fullscreen: bool, lighting: ^Lighting) -> bool {
	if target == rend.backend { return true }
	saved_car := sess.car
	saved_lt := sess.lt
	saved_gear := sess.gear
	saved_launch := sess.launch
	saved_driver := sess.driver
	saved_last_s := sess.binding.last_s
	old := rend.backend
	session_destroy(&rend.dev, sess)
	destroy_renderer(rend)
	new_rend, ok := create_renderer(target, win_w, win_h, fullscreen, lighting.aniso, lighting.msaa)
	if !ok {
		fmt.eprintf("[client] switch to %s failed, restoring %s\n",
			rhi.backend_name(target), rhi.backend_name(old))
		new_rend, ok = create_renderer(old, win_w, win_h, fullscreen, lighting.aniso, lighting.msaa)
		if !ok { return false }
	}
	rend^ = new_rend
	if !session_load(&rend.dev, sess, &cat.tracks[sel_track], &cat.cars[sel_car], lighting) {
		return false
	}
	sess.car = saved_car
	sess.lt = saved_lt
	sess.gear = saved_gear
	sess.launch = saved_launch
	sess.driver = saved_driver
	sess.binding.last_s = saved_last_s
	fmt.printf("[client] backend %s -> %s (pos %.1f,%.1f time %.2f preserved)\n",
		rhi.backend_name(old), rhi.backend_name(rend.backend),
		sess.car.st.pos.x, sess.car.st.pos.y, sess.car.st.time)
	return true
}

// Toggle SDL3 borderless fullscreen. Entering saves the current windowed
// size; leaving restores it explicitly. Returns the new state (unchanged
// on SDL failure). Viewport/swapchain follow via the per-frame
// GetWindowSizeInPixels poll, same path as a manual resize.
toggle_fullscreen :: proc(window: ^sdl.Window, fullscreen: bool,
	windowed_w, windowed_h: ^int) -> bool {
	if !fullscreen {
		w, h: c.int
		if sdl.GetWindowSize(window, &w, &h) && w > 0 && h > 0 {
			windowed_w^, windowed_h^ = int(w), int(h)
		}
		if !sdl.SetWindowFullscreen(window, true) {
			fmt.eprintf("[client] SetWindowFullscreen(true) failed: %s\n", sdl.GetError())
			return false
		}
		fmt.printf("[client] fullscreen on (windowed %dx%d saved)\n", windowed_w^, windowed_h^)
		return true
	}
	if !sdl.SetWindowFullscreen(window, false) {
		fmt.eprintf("[client] SetWindowFullscreen(false) failed: %s\n", sdl.GetError())
		return true
	}
	sdl.SetWindowSize(window, c.int(windowed_w^), c.int(windowed_h^))
	fmt.printf("[client] fullscreen off (restored %dx%d)\n", windowed_w^, windowed_h^)
	return false
}

// Parse "--res WxH" (also accepts 'X'). ok=false for anything malformed
// or outside 320x240..7680x4320; caller keeps the previous/default size.
parse_res :: proc(text: string) -> (w, h: int, ok: bool) {
	parts := strings.split(text, "x", context.temp_allocator)
	if len(parts) != 2 {
		parts = strings.split(text, "X", context.temp_allocator)
	}
	if len(parts) != 2 { return 0, 0, false }
	pw, wok := strconv.parse_int(strings.trim_space(parts[0]))
	ph, hok := strconv.parse_int(strings.trim_space(parts[1]))
	if !wok || !hok { return 0, 0, false }
	if pw < 320 || pw > 7680 || ph < 240 || ph > 4320 { return 0, 0, false }
	return pw, ph, true
}

main :: proc() {
	frames_limit := -1
	screenshot := ""
	topdown := false
	autopilot := false
	show_menu := false
	list_only := false
	use_scene := true
	scene_both := false // debug: draw ribbon over scene
	track_key := "jarama"
	car_key := "sc-cavallo-360"
	backend := rhi.Backend.OpenGL46
	backend_test := false
	win_w, win_h := 960, 540 // windowed size; --res overrides
	fullscreen := false
	bench := false
	physics_thread := true
	hot_reload := false
	game_lib_path := "build/game.so"
	lighting := lighting_defaults()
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
		case "--backend":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "gl": backend = .OpenGL46
				case "vulkan": backend = .Vulkan
				case "d3d11": backend = .D3D11
				case:
					fmt.eprintf("[client] unknown backend %q (gl|vulkan|d3d11), using gl\n", args[i+1])
				}
				i += 1
			}
		case "--res":
			if i + 1 < len(args) {
				if w, h, ok := parse_res(args[i+1]); ok {
					win_w, win_h = w, h
				} else {
					fmt.eprintf("[client] invalid --res %q (want WxH, 320x240..7680x4320), using %dx%d\n",
						args[i+1], win_w, win_h)
				}
				i += 1
			} else {
				fmt.eprintf("[client] --res needs a WxH value, using %dx%d\n", win_w, win_h)
			}
		case "--fullscreen": fullscreen = true
		case "--backend-test": backend_test = true
		case "--bench": bench = true
		case "--physics-thread":
			if i + 1 < len(args) { physics_thread = args[i+1] != "off"; i += 1 }
		case "--hot-reload": hot_reload = true
		case "--game-lib":
			if i + 1 < len(args) { game_lib_path = args[i+1]; i += 1 }
		case "--lighting":
			if i + 1 < len(args) { lighting.enabled = args[i+1] != "off"; i += 1 }
		case "--shadows":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "off": lighting.shadow_size = 0
				case "low": lighting.shadow_size = 1024
				case "medium": lighting.shadow_size = 1536
				case "high", "on": lighting.shadow_size = 2048
				}
				i += 1
			}
		case "--sun":
			if i + 1 < len(args) {
				parts := strings.split(args[i+1], ",", context.temp_allocator)
				if len(parts) == 2 {
					lighting.sun_az_deg, _ = strconv.parse_f32(parts[0])
					lighting.sun_el_deg, _ = strconv.parse_f32(parts[1])
					lighting.sun_override = true
				}
				i += 1
			}
		case "--aniso":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "off": lighting.aniso = 1
				case "4": lighting.aniso = 4
				case "8": lighting.aniso = 8
				case "16": lighting.aniso = 16
				case: fmt.eprintf("[client] unknown --aniso %q (off|4|8|16)\n", args[i+1])
				}
				i += 1
			}
		case "--msaa":
			if i + 1 < len(args) {
				switch args[i+1] {
				case "off": lighting.msaa = 0
				case "2": lighting.msaa = 2
				case "4": lighting.msaa = 4
				case "8": lighting.msaa = 8
				case: fmt.eprintf("[client] unknown --msaa %q (off|2|4|8)\n", args[i+1])
				}
				i += 1
			}
		case "--tonemap":
			if i + 1 < len(args) { lighting.tonemap = args[i+1] != "off"; i += 1 }
		case "--exposure":
			if i + 1 < len(args) { lighting.exposure, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--temperature":
			if i + 1 < len(args) { lighting.temperature, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--height-fog":
			if i + 1 < len(args) { lighting.height_fog, _ = strconv.parse_f32(args[i+1]); i += 1 }
		case "--time":
			if i + 1 < len(args) { lighting.preset = args[i+1]; i += 1 }
		case "--scene":
			if i + 1 < len(args) {
				use_scene = args[i+1] != "off"
				scene_both = args[i+1] == "both"
				i += 1
			}
		}
	}

	if bench {
		autopilot = true
		perf.enabled = true
		perf.warmup = 60
		if frames_limit < 0 { frames_limit = 300 }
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

	windowed_w, windowed_h := win_w, win_h
	rend, rend_ok := create_renderer(backend, win_w, win_h, fullscreen, lighting.aniso, lighting.msaa)
	if !rend_ok && backend != .OpenGL46 {
		fmt.eprintf("[client] backend %s unavailable, falling back to gl\n",
			rhi.backend_name(backend))
		backend = .OpenGL46
		rend, rend_ok = create_renderer(backend, win_w, win_h, fullscreen, lighting.aniso, lighting.msaa)
	}
	if !rend_ok { os.exit(1) }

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

	sess: Session
	load_t0 := sdl.GetTicks()
	if !session_load(&rend.dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car], &lighting) {
		os.exit(1)
	}

	perf.load_ms = sdl.GetTicks() - load_t0
	hr: Hot_Reload
	if hot_reload {
		if !hotreload_init(&hr, game_lib_path) { os.exit(1) }
	}
	defer hotreload_shutdown(&hr)
	pt: Phys_Thread
	if physics_thread { phys_thread_start(&pt, &sess) }
	defer phys_thread_stop(&pt)
	paused := show_menu
	menu_col := 0 // 0 = tracks, 1 = cars
	frame_ms_total := 0.0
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
			if key == sdl.K_F11 {
				fullscreen = toggle_fullscreen(rend.window, fullscreen,
					&windowed_w, &windowed_h)
				continue
			}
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
				case sdl.K_B:
					target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					phys_thread_stop(&pt)
					sw_ok := switch_backend(&rend, &sess, cat, sel_track, sel_car, target, windowed_w, windowed_h, fullscreen, &lighting)
					if physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
					if !sw_ok { running = false }
				case sdl.K_RETURN, sdl.K_KP_ENTER:
					phys_thread_stop(&pt)
					if session_load(&rend.dev, &sess, &cat.tracks[sel_track], &cat.cars[sel_car], &lighting) {
						if physics_thread { phys_thread_start(&pt, &sess) }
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
				case sdl.K_T: use_scene = !use_scene
				case sdl.K_L: lighting.enabled = !lighting.enabled
				case sdl.K_B:
					target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
					phys_thread_stop(&pt)
					sw_ok := switch_backend(&rend, &sess, cat, sel_track, sel_car, target, windowed_w, windowed_h, fullscreen, &lighting)
					if physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
					if !sw_ok { running = false }
				case sdl.K_R:
					if physics_thread { phys_thread_request(&pt, 0, true) } else { session_reset(&sess) }
				case sdl.K_E:
					if physics_thread { phys_thread_request(&pt, 1, false) } else { sess.gear = min(sess.gear + 1, sess.gear_max) }
				case sdl.K_Q:
					if physics_thread { phys_thread_request(&pt, -1, false) } else { sess.gear = max(sess.gear - 1, -1) }
				}
			}
		}
		if backend_test {
			// Scripted verification: resize, switch GL->Vulkan->GL.
			switch frame {
			case 30:
				sdl.SetWindowSize(rend.window, 800, 450)
				fmt.println("[client] backend-test: resize 800x450")
			case 60:
				target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
				fmt.printf("[client] backend-test: switch at frame 60 (pos %.1f,%.1f time %.2f)\n",
					sess.car.st.pos.x, sess.car.st.pos.y, sess.car.st.time)
				phys_thread_stop(&pt)
				sw_ok := switch_backend(&rend, &sess, cat, sel_track, sel_car, target, windowed_w, windowed_h, fullscreen, &lighting)
				if physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
				if !sw_ok { running = false }
			case 90:
				sdl.SetWindowSize(rend.window, 960, 540)
				fmt.println("[client] backend-test: resize 960x540")
			case 120:
				target := rend.backend == .Vulkan ? rhi.Backend.OpenGL46 : rhi.Backend.Vulkan
				fmt.printf("[client] backend-test: switch back at frame 120 (pos %.1f,%.1f time %.2f)\n",
					sess.car.st.pos.x, sess.car.st.pos.y, sess.car.st.time)
				phys_thread_stop(&pt)
				sw_ok := switch_backend(&rend, &sess, cat, sel_track, sel_car, target, windowed_w, windowed_h, fullscreen, &lighting)
				if physics_thread && sw_ok { phys_thread_start(&pt, &sess) }
				if !sw_ok { running = false }
			case 150:
				fmt.println("[client] backend-test: fullscreen on")
				fullscreen = toggle_fullscreen(rend.window, fullscreen,
					&windowed_w, &windowed_h)
			case 180:
				fmt.println("[client] backend-test: fullscreen off")
				fullscreen = toggle_fullscreen(rend.window, fullscreen,
					&windowed_w, &windowed_h)
			}
		}
		{
			pw, ph: c.int
			// Keep the saved windowed size in sync with manual resizes
			// so F11/backend-switch restore what the user last had.
			if !fullscreen && sdl.GetWindowSize(rend.window, &pw, &ph) &&
				pw > 0 && ph > 0 {
				windowed_w, windowed_h = int(pw), int(ph)
			}
			if sdl.GetWindowSizeInPixels(rend.window, &pw, &ph) && pw > 0 && ph > 0 {
				win_w, win_h = int(pw), int(ph)
			}
		}
		hotreload_poll(&hr)
		tuning := hotreload_tuning(&hr)
		if hot_reload {
			if physics_thread {
				phys_thread_set_tuning(&pt, tuning)
			} else {
				sess.driver.tuning = tuning
			}
		}
		frame_start := sdl.GetTicks()
		t_frame0 := perf_now()
		t_phys0 := t_frame0
		now := frame_start
		dt_frame := f64(now - last_ticks) / 1000
		last_ticks = now
		if autopilot { dt_frame = 1.0 / 30 }
		if dt_frame > 0.1 { dt_frame = 0.1 }
		// Physics: exact step count from the accumulator, executed on
		// the physics thread (or inline with --physics-thread off).
		// Rendering reads the snapshot rst, never the live car.
		rst: sim.Car_State
		rlt: race.Lap_Timer
		if !paused {
			accum += dt_frame
			n_steps := int(accum / sim.DT_500HZ)
			accum -= f64(n_steps) * sim.DT_500HZ
			ctrl_tmpl: sim.Control
			if !autopilot {
				keys := sdl.GetKeyboardState(nil)
				if keys[sdl.Scancode.W] || keys[sdl.Scancode.UP] { ctrl_tmpl.throttle = 1 }
				if keys[sdl.Scancode.S] || keys[sdl.Scancode.DOWN] { ctrl_tmpl.brake = 1 }
				if keys[sdl.Scancode.A] || keys[sdl.Scancode.LEFT] { ctrl_tmpl.steer = 1 }
				if keys[sdl.Scancode.D] || keys[sdl.Scancode.RIGHT] { ctrl_tmpl.steer = -1 }
				if keys[sdl.Scancode.SPACE] { ctrl_tmpl.ebrake = 1 }
				if gamepad != nil {
					ax := f64(sdl.GetGamepadAxis(gamepad, .LEFTX)) / 32768
					if abs(ax) > 0.08 { ctrl_tmpl.steer = -ax }
					rt := f64(sdl.GetGamepadAxis(gamepad, .RIGHT_TRIGGER)) / 32768
					lt2 := f64(sdl.GetGamepadAxis(gamepad, .LEFT_TRIGGER)) / 32768
					if rt > 0.02 { ctrl_tmpl.throttle = rt }
					if lt2 > 0.02 { ctrl_tmpl.brake = lt2 }
				}
			}
			if physics_thread {
				posted := phys_thread_post(&pt, n_steps, autopilot, ctrl_tmpl)
				// Bench/autopilot: wait for exact catch-up so the
				// rendered frame sequence is deterministic. Live
				// driving reads the latest snapshot (<=1 frame lag).
				snap := phys_thread_snapshot(&pt, autopilot ? posted : -1)
				rst = snap.st
				rlt = snap.lt
			} else {
				for _ in 0 ..< n_steps {
					ctrl: sim.Control
					if autopilot {
						ctrl = race.driver_control(&sess.driver, sess.tr, &sess.car)
					} else {
						ctrl = ctrl_tmpl
						ctrl.gear = sess.gear
					}
					if sess.launch < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
					else if sess.launch < 600 { ctrl.clutch = 1 - f64(sess.launch - 100) / 500 }
					sess.launch += 1
					sim.step(&sess.car, ctrl, sim.DT_500HZ)
				}
				if n_steps > 0 {
					q := track.query(sess.tr, sess.car.st.pos.x, sess.car.st.pos.y, sess.binding.last_s)
					race.lap_update(&sess.lt, q.s, sess.tr.total_length, sess.car.st.time)
				}
				rst = sess.car.st
				rlt = sess.lt
			}
		} else if physics_thread {
			snap := phys_thread_snapshot(&pt)
			rst = snap.st
			rlt = snap.lt
		} else {
			rst = sess.car.st
			rlt = sess.lt
		}
		if hot_reload {
			hr_speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
			fmt.printf("[hotreload] frame=%d ver=%d target_speed_scale=%.2f steer_gain=%.2f throttle_gain=%.2f speed_kmh=%.1f pos=%.1f,%.1f time=%.2f\n",
				frame, hr.version, hr.params.target_speed_scale, hr.params.steer_gain,
				hr.params.throttle_gain, hr_speed_kmh, rst.pos.x, rst.pos.y, rst.time)
		}
		t_phys1 := perf_now()
		dev := &rend.dev
		dev.set_viewport(dev, win_w, win_h)
		clear := lighting.enabled ? lighting.fog_color : [3]f32{0.45, 0.65, 0.85}
		dev.begin_frame(dev, clear.x, clear.y, clear.z, 1)

		proj := mat_perspective(math.to_radians(f32(60)), f32(win_w)/f32(max(win_h, 1)), 0.1, 6000)
		view: Mat4
		eye: [3]f32
		if topdown {
			eye = {sess.bounds_cx, sess.bounds_cy, sess.bounds_span * 0.75}
			view = mat_look_at(eye, {sess.bounds_cx, sess.bounds_cy, 0}, {0, 1, 0})
		} else {
			h := f32(rst.yaw)
			eye = {f32(rst.pos.x) - math.cos(h)*13, f32(rst.pos.y) - math.sin(h)*13, f32(rst.pos.z) + 5.5}
			tgt := [3]f32{f32(rst.pos.x) + math.cos(h)*18, f32(rst.pos.y) + math.sin(h)*18, f32(rst.pos.z) + 1}
			view = mat_look_at(eye, tgt, {0, 0, 1})
		}
		vp := mat_mul(proj, view)
		draw_scene := use_scene && sess.scene_ok
		lit := lighting.enabled
		shadows_on := lit && sess.shadow_tex.id != 0
		car_pos := [3]f32{f32(rst.pos.x), f32(rst.pos.y), f32(rst.pos.z)}
		light_vp := shadow_light_vp(&lighting, car_pos, f32(rst.yaw))
		fu := lighting_frame_uniforms(&lighting, light_vp, eye, shadows_on)
		dev.set_frame_uniforms(dev, &fu)
		if shadows_on {
			dev.set_shadow_texture(dev, &sess.shadow_tex)
		} else {
			dev.set_shadow_texture(dev, nil)
		}
		sess.stat_draws = 0
		sess.stat_tris = 0
		sess.stat_shadow_draws = 0
		model := mat_translate_rotz(car_pos.x, car_pos.y, car_pos.z, f32(rst.yaw))

		if shadows_on {
			// Shadow pass: casters into the depth map (alpha-test
			// discard in the depth shader for trees/fences).
			dev.begin_shadow_pass(dev, &sess.shadow_tex)
			dev.set_uniform_mat4(dev, rend.shadow_prog, "u_mvp", &light_vp)
			dev.set_uniform_vec4(dev, rend.shadow_prog, "u_model_pos_yaw", {})
			if draw_scene {
				planes := frustum_planes(light_vp)
				collect_visible(sess.scene_chunks, planes, car_pos, false, true, &sess.vis_keys)
				for vk in sess.vis_keys {
					chunk := &sess.scene_chunks[vk.idx]
					p := chunk.double_side ? &rend.pipe_shadow : &rend.pipe_shadow_cull
					set_material(dev, rend.shadow_prog, chunk.mat_amb, chunk.mat_emis,
						chunk.mat_spec, chunk.mat_shi,
						rhi.draw_flags(chunk.tex >= 0, chunk.alpha_test, false))
					tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
					grp := &sess.scene_groups[chunk.group]
					dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
						chunk.index_offset, chunk.index_count, tex)
					sess.stat_shadow_draws += 1
				}
			}
			car_light_mvp := mat_mul(light_vp, model)
			dev.set_uniform_mat4(dev, rend.shadow_prog, "u_mvp", &car_light_mvp)
			set_material(dev, rend.shadow_prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
				DEFAULT_MAT_SPEC, 60,
				rhi.draw_flags(sess.car_tex.id != 0, false, false))
			dev.draw(dev, &rend.pipe_shadow, sess.car_mesh.vbuf, sess.car_mesh.ibuf,
				sess.car_mesh.index_count, &sess.car_tex)
			sess.stat_shadow_draws += 1
		}
		t_shadow1 := perf_now()
		dev.begin_main_pass(dev)

		if lit {
			// Sky dome: rotation-only view, far plane, no depth write.
			sky_view := view
			sky_view[12] = 0; sky_view[13] = 0; sky_view[14] = 0
			sky_mvp := mat_mul(proj, sky_view)
			dev.set_uniform_mat4(dev, rend.sky_prog, "u_mvp", &sky_mvp)
			dev.set_uniform_vec4(dev, rend.sky_prog, "u_model_pos_yaw", {})
			// Preset skies (dusk/morning/noon) use the gradient so the
			// panorama's baked daytime does not fight the sun.
			use_pano := sess.sky_tex.id != 0 && lighting.preset == ""
			set_material(dev, rend.sky_prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
				DEFAULT_MAT_SPEC, 1, rhi.draw_flags(use_pano, false, false))
			dev.draw(dev, &rend.pipe_sky, sess.sky_mesh.vbuf, sess.sky_mesh.ibuf,
				sess.sky_mesh.index_count, use_pano ? &sess.sky_tex : nil)
		}

		dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &vp)
		dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw", {})
		if draw_scene {
			planes := frustum_planes(vp)
			collect_visible(sess.scene_chunks, planes, eye, false, false, &sess.vis_keys)
			for vk in sess.vis_keys {
				chunk := &sess.scene_chunks[vk.idx]
				p := chunk.double_side ? &rend.pipe : &rend.pipe_cull
				set_material(dev, rend.prog, chunk.mat_amb, chunk.mat_emis,
					chunk.mat_spec, chunk.mat_shi,
					rhi.draw_flags(chunk.tex >= 0, chunk.alpha_test, lit))
				tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
				grp := &sess.scene_groups[chunk.group]
				dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
					chunk.index_offset, chunk.index_count, tex)
				sess.stat_draws += 1
				sess.stat_tris += chunk.tris
			}
		}
		if !draw_scene || scene_both {
			for part, i in sess.track_parts {
				set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
					DEFAULT_MAT_SPEC, 30,
					rhi.draw_flags(sess.track_tex[i].id != 0, false, lit))
				dev.draw(dev, &rend.pipe, part.mesh.vbuf, part.mesh.ibuf, part.mesh.index_count, &sess.track_tex[i])
			}
		}
		mvp := mat_mul(vp, model)
		dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &mvp)
		dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
			{car_pos.x, car_pos.y, car_pos.z, f32(rst.yaw)})
		set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
			DEFAULT_MAT_SPEC, 60,
			rhi.draw_flags(sess.car_tex.id != 0, false, lit))
		dev.draw(dev, &rend.pipe, sess.car_mesh.vbuf, sess.car_mesh.ibuf, sess.car_mesh.index_count, &sess.car_tex)
		if draw_scene {
			// Translucent scene batches last (glass, water).
			dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &vp)
			dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw", {})
			planes := frustum_planes(vp)
			collect_visible(sess.scene_chunks, planes, eye, true, false, &sess.vis_keys)
			for vk in sess.vis_keys {
				chunk := &sess.scene_chunks[vk.idx]
				p := chunk.double_side ? &rend.pipe_blend : &rend.pipe_blend_cull
				set_material(dev, rend.prog, chunk.mat_amb, chunk.mat_emis,
					chunk.mat_spec, chunk.mat_shi,
					rhi.draw_flags(chunk.tex >= 0, false, lit))
				tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
				grp := &sess.scene_groups[chunk.group]
				dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
					chunk.index_offset, chunk.index_count, tex)
				sess.stat_draws += 1
				sess.stat_tris += chunk.tris
			}
		}

		t_main1 := perf_now()
		speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
		cur_lap := rlt.started ? rst.time - rlt.lap_start : 0
		draw_hud(dev, &rend.pipe, rend.prog, speed_kmh, rst.engine.rads / race.RPM,
			rst.trans.gear, cur_lap, rlt.best_lap, paused && !show_menu, win_w, win_h)
		audio_update(&sess.audio, rst.engine.rads / race.RPM, autopilot ? 0.8 : 0.3)
		if show_menu {
			draw_menu(dev, &rend.pipe, rend.prog, cat, sel_track, sel_car, menu_col, rhi.backend_name(rend.backend), win_w, win_h)
		}

		if screenshot != "" && frame == frames_limit - 1 {
			save_ppm(dev, screenshot)
			q := track.query(sess.tr, rst.pos.x, rst.pos.y, sess.binding.last_s)
			fmt.printf("[client] screenshot saved: %s (speed %.0f km/h, pos %.1f,%.1f, s %.1f, lateral %.2f)\n",
				screenshot, speed_kmh, rst.pos.x, rst.pos.y, q.s, q.lateral)
		}
		t_hud1 := perf_now()
		dev.end_frame(dev)
		t_present1 := perf_now()
		if perf.enabled && frame >= perf.warmup {
			append(&perf.frame_ms, perf_ms(t_frame0, t_present1))
			perf.phys_ms += perf_ms(t_phys0, t_phys1)
			perf.shadow_ms += perf_ms(t_phys1, t_shadow1)
			perf.main_ms += perf_ms(t_shadow1, t_main1)
			perf.hud_ms += perf_ms(t_main1, t_hud1)
			perf.present_ms += perf_ms(t_hud1, t_present1)
			perf.draws += sess.stat_draws
			perf.shadow_draws += sess.stat_shadow_draws
			perf.tris += sess.stat_tris
			perf.samples += 1
		}
		frame_ms_total += f64(sdl.GetTicks() - frame_start)
		frame += 1
		if frames_limit >= 0 && frame >= frames_limit { running = false }
	}
	if perf.enabled && perf.samples > 0 {
		// insertion sort copy for p95 (samples <= few thousand)
		sorted := make([]f64, len(perf.frame_ms))
		copy(sorted, perf.frame_ms[:])
		for i in 1 ..< len(sorted) {
			v := sorted[i]; j := i - 1
			for j >= 0 && sorted[j] > v { sorted[j + 1] = sorted[j]; j -= 1 }
			sorted[j + 1] = v
		}
		sum := 0.0
		for v in sorted { sum += v }
		n := f64(perf.samples)
		fmt.printf("BENCH track=%s backend=%s frames=%d warmup=%d frame_mean=%.2f frame_p95=%.2f phys=%.2f shadow=%.2f main=%.2f hud=%.2f present=%.2f draws=%.1f shadow_draws=%.1f tris=%.0f load_ms=%d\n",
			cat.tracks[sel_track].id, rhi.backend_name(rend.backend), perf.samples, perf.warmup,
			sum / n, sorted[min(len(sorted) - 1, int(0.95 * f64(len(sorted))))],
			perf.phys_ms / n, perf.shadow_ms / n, perf.main_ms / n, perf.hud_ms / n,
			perf.present_ms / n, f64(perf.draws) / n, f64(perf.shadow_draws) / n,
			f64(perf.tris) / n, perf.load_ms)
		delete(sorted)
	}
	fmt.printf("[client] rendered %d frames on %s, avg frame %.2f ms, scene draws %d, shadow draws %d, scene tris drawn %d/%d\n",
		frame, rhi.backend_name(rend.backend),
		frame > 0 ? frame_ms_total / f64(frame) : 0,
		sess.stat_draws, sess.stat_shadow_draws, sess.stat_tris, sess.scene_tris)
	session_destroy(&rend.dev, &sess)
	destroy_renderer(&rend)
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

// Screenshot via the RHI capture contract (RGBA8, row 0 = top), written
// as binary PPM. Backend-agnostic: GL ReadPixels / Vulkan readback.
save_ppm :: proc(dev: ^rhi.Device, path: string) {
	pixels, w, h, ok := dev.capture(dev)
	if !ok {
		fmt.eprintf("[client] capture failed, no screenshot\n")
		return
	}
	defer delete(pixels)
	f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
	if err != nil { return }
	defer os.close(f)
	fmt.fprintf(f, "P6\n%d %d\n255\n", w, h)
	rgb := make([]u8, w * 3)
	defer delete(rgb)
	for y in 0 ..< h {
		for x in 0 ..< w {
			copy(rgb[x * 3:][:3], pixels[(y * w + x) * 4:][:3])
		}
		os.write(f, rgb)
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
				verts[i] = Vertex{{v.pos.x, -v.pos.z, v.pos.y}, {1, 1, 1}, {v.uv.x, 1 - v.uv.y}, norm3({v.normal.x, -v.normal.z, v.normal.y})}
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

// Sky panorama loader: also finds the first non-black row (some
// tracks' background-sky.png has a black band at the top, e.g.
// nordschleife) so the dome UVs start below it.
load_sky_texture :: proc(dev: ^rhi.Device, path: string) -> (rhi.Texture, f32) {
	defer delete(path)
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	w, h, comp: c.int
	pixels := stbi.load(cpath, &w, &h, &comp, 4)
	if pixels == nil {
		fmt.eprintf("[client] texture load failed: %s\n", path)
		return {}, 0
	}
	defer stbi.image_free(pixels)
	v_top: f32 = 0
	for row in 0 ..< int(h) {
		sum := 0
		for x in 0 ..< int(w) {
			i := (row * int(w) + x) * 4
			sum += int(pixels[i]) + int(pixels[i + 1]) + int(pixels[i + 2])
		}
		if sum / max(int(w), 1) > 36 { // mean channel > 12
			v_top = f32(row) / f32(h)
			break
		}
	}
	return dev.create_texture_rgba(dev, int(w), int(h), pixels[:w*h*4]), v_top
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
