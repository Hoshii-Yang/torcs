// Session lifecycle: loading/destroying a track+car combination, scene
// textures and chunks, car model, sky dome, shadow map, audio, and
// runtime backend switching with race-state preservation.
package main

import "core:c"
import "core:fmt"
import "core:math"
import "core:os"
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
	wheel_mesh:  [2]Mesh, // separate 3D wheels (front/rear), 0.2.3_81
	wheel_tex:   [2]rhi.Texture,
	has_wheels:  bool, // wheel0.acc present: body model excludes wheels
	car_len:     f32,
	car_wid:     f32,
	car_hgt:     f32,
	car_tex:     rhi.Texture,
	sky_mesh:    Mesh,
	sky_tex:     rhi.Texture, // background-sky.png panorama, id 0 = gradient
	shadow_tex:  rhi.Texture, // near cascade shadow map, id 0 = off
	shadow_far_tex: rhi.Texture, // far cascade (Phase 14 CSM)
	env_tex:     rhi.Texture, // Phase 15 baked equirect env map
	dynenv:      DynEnv, // dynamic reflection RTs (atlas + equirect)
	sky_pixels:  Sky_Pixels, // retained pano pixels for env rebake
	stat_dyn_draws: int, // dynenv face-pass draws last frame
	stat_shadow_draws: int,
	audio:       Audio,
	car:         sim.Car,
	binding:     race.Track_Binding,
	driver:      race.Test_Driver,
	gear:        int,
	auto_gear:   bool, // mirrors cfg.auto_gear each frame
	auto_st:     Auto_Gear_State,
	last_ctrl:   sim.Control, // alpha 1.0.2 dashboard pedals/steer
	lt:          race.Lap_Timer,
	launch:      int,
	start:       track.Point_At,
	bounds_cx:   f32,
	bounds_cy:   f32,
	bounds_span: f32,
	track_label: string, // owned
	car_label:   string, // owned
	car_category: string, // owned; taillight gate (0.2.3)
	cam:           Chase_Cam,
	skids:         Skidmarks,
	minimap_pts:    [][2]f32, // normalized [-0.5, 0.5] track centerline for HUD
	minimap_cx:     f32,
	minimap_cy:     f32,
	minimap_scale:  f32,
	minimap_closed: bool,
	reset_seq:      u32, // incremented on session_reset; main thread resets cam/skids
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
	for &wm in s.wheel_mesh {
		dev.destroy_buffer(dev, &wm.vbuf)
		dev.destroy_buffer(dev, &wm.ibuf)
	}
	for &wt in s.wheel_tex {
		if wt.id != 0 { dev.destroy_texture(dev, &wt) }
	}
	if s.car_tex.id != 0 { dev.destroy_texture(dev, &s.car_tex) }
	dev.destroy_buffer(dev, &s.sky_mesh.vbuf)
	dev.destroy_buffer(dev, &s.sky_mesh.ibuf)
	if s.sky_tex.id != 0 { dev.destroy_texture(dev, &s.sky_tex) }
	if s.shadow_tex.id != 0 { dev.destroy_texture(dev, &s.shadow_tex) }
	if s.shadow_far_tex.id != 0 { dev.destroy_texture(dev, &s.shadow_far_tex) }
	if s.env_tex.id != 0 { dev.destroy_texture(dev, &s.env_tex) }
	if s.dynenv.atlas.id != 0 { dev.destroy_texture(dev, &s.dynenv.atlas) }
	if s.dynenv.equirect.id != 0 { dev.destroy_texture(dev, &s.dynenv.equirect) }
	delete(s.sky_pixels.pixels)
	track.destroy(s.tr)
	vehicle.destroy(s.veh)
	delete(s.track_label)
	delete(s.car_label)
	delete(s.car_category)
	delete(s.minimap_pts)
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

has_transparency :: proc(pixels: []u8) -> bool {
	for i := 3; i < len(pixels); i += 4 {
		if pixels[i] < 250 { return true }
	}
	return false
}

// Directory listing as lower-case name -> full path (temp allocator).
// Recursive (fix3): some tracks keep textures in subdirectories and
// reference them by relative path (longjour: LowPolyCars/*.png, 14
// textures). Keys are both the basename and the path relative to
// `dir`; shallower files win the basename key (breadth-first), so a
// top-level texture is never shadowed by a same-named subdir file.
dir_listing :: proc(dir: string) -> map[string]string {
	listing := make(map[string]string, context.temp_allocator)
	// BFS queue of (full dir, relative prefix, depth).
	Queue_Item :: struct { path, rel: string, depth: int }
	queue: [dynamic]Queue_Item
	defer delete(queue)
	append(&queue, Queue_Item{dir, "", 0})
	for len(queue) > 0 {
		item := queue[0]
		ordered_remove(&queue, 0)
		entries, err := os.read_all_directory_by_path(item.path, context.temp_allocator)
		if err != nil { continue }
		for e in entries {
			full := strings.concatenate({item.path, "/", e.name}, context.temp_allocator)
			rel := e.name
			if item.rel != "" {
				rel = strings.concatenate({item.rel, "/", e.name}, context.temp_allocator)
			}
			#partial switch e.type {
			case .Regular:
				rel_key := strings.to_lower(rel, context.temp_allocator)
				listing[rel_key] = full
				base_key := strings.to_lower(e.name, context.temp_allocator)
				if _, found := listing[base_key]; !found {
					listing[base_key] = full
				}
			case .Directory:
				if item.depth < 4 {
					append(&queue, Queue_Item{full, rel, item.depth + 1})
				}
			}
		}
	}
	return listing
}

// Curated donor textures (fix3): a few tracks reference textures that
// only ship with a sibling track. Keyed by track id + lower-case
// texture basename; value is the donor path relative to the tracks
// root (<root>/tracks), so it works under both content roots.
// Keep in sync with tools/sweep/main.odin.
Donor_Texture :: struct { track, texture, donor: string }
DONOR_TEXTURES := [?]Donor_Texture{
	{"Summer-Olsen", "dt4-tree02_n.png", "dirt/Snow-Olsen/dt4-tree02_n.png"},
	{"Summer-Olsen", "snowroadside.png", "dirt/Snow-Olsen/snowroadside.png"},
	{"trackfest", "pdkka13.png", "circuit/Imula/PDKKA13.png"},
	{"atlanta", "gspatree.png", "circuit/espie/GSPAtree.png"},
}

// Donor fallback path for a texture missing from the track itself:
// strip <category>/<id> off the track dir to get the tracks root.
donor_texture_path :: proc(track_id, track_dir, base_lower: string) -> string {
	for d in DONOR_TEXTURES {
		if d.track != track_id || d.texture != base_lower { continue }
		// track_dir = <tracks_root>/<category>/<id>
		slash1 := strings.last_index(track_dir, "/")
		if slash1 <= 0 { return "" }
		slash2 := strings.last_index(track_dir[:slash1], "/")
		if slash2 < 0 { return "" }
		path := strings.concatenate({track_dir[:slash2], "/", d.donor},
			context.temp_allocator)
		if os.exists(path) { return path }
		return ""
	}
	return ""
}

// Resolve a scene texture reference: relative path as referenced
// (subdir textures) first, then basename, track dir before the
// shared texture dir; extension swaps (.rgb <-> .png/.jpg) for
// legacy names; curated donor track last. "" when unresolved.
resolve_texture :: proc(name, track_id, track_dir: string,
	track_listing, shared_listing: map[string]string) -> string {
	rel, _ := strings.replace_all(name, "\\", "/", context.temp_allocator)
	for strings.has_prefix(rel, "./") { rel = rel[2:] }
	base := rel
	if idx := strings.last_index(rel, "/"); idx >= 0 { base = rel[idx+1:] }
	candidates: [dynamic]string
	defer delete(candidates)
	append(&candidates, rel)
	if dot := strings.last_index(rel, "."); dot > 0 {
		stem := rel[:dot]
		for ext in ([?]string{".png", ".jpg", ".rgb", ".jpeg"}) {
			append(&candidates, strings.concatenate({stem, ext}, context.temp_allocator))
		}
	}
	if base != rel {
		append(&candidates, base)
		if dot := strings.last_index(base, "."); dot > 0 {
			stem := base[:dot]
			for ext in ([?]string{".png", ".jpg", ".rgb", ".jpeg"}) {
				append(&candidates, strings.concatenate({stem, ext}, context.temp_allocator))
			}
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
	return donor_texture_path(track_id, track_dir,
		strings.to_lower(base, context.temp_allocator))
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
		path := resolve_texture(batch.texture, ti.id, ti.dir, track_listing, shared_listing)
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
	batch_kind := make([]f32, len(scene.batches), context.temp_allocator)
	for batch, bi in scene.batches {
		batch_kind[bi] = material_kind_flag(batch.texture)
	}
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
	s.scene_chunks, s.scene_groups = build_scene_chunks(dev, &scene, batch_tex, batch_alpha, batch_kind, offset)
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

// Optional stage progress callback for loading screens; nil = zero behavior change.
Load_Progress :: proc(user: rawptr, stage: string, frac: f32)

load_progress :: proc(progress: Load_Progress, user: rawptr, stage: string, frac: f32) {
	if progress != nil { progress(user, stage, frac) }
}

session_load :: proc(dev: ^rhi.Device, s: ^Session, ti: ^content.Track_Info, ci: ^content.Car_Info, lighting: ^Lighting, progress: Load_Progress = nil, progress_user: rawptr = nil) -> bool {
	diag_log("session_load: destroy old")
	session_destroy(dev, s)
	diag_log("session_load: load track xml %s", ti.xml_path)
	load_progress(progress, progress_user, "LOADING TRACK...", 0.15)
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
	s.car_category = strings.clone(ci.category)
	fmt.printf("[client] track %s (%s): %d segments, %.1f m, closure %.4f m\n",
		ti.name, ti.category, len(tr.segments), tr.total_length, tr.closure_error)
	fmt.printf("[client] car %s (%s): %.0f kg, %d gears\n",
		ci.name, ci.category, s.params.mass, s.gear_max)

	diag_log("session_load: build_track_parts")
	load_progress(progress, progress_user, "BUILDING TRACK...", 0.30)
	s.track_parts = build_track_parts(dev, tr)
	diag_log("session_load: load_track_textures")
	load_progress(progress, progress_user, "LOADING TEXTURES...", 0.45)
	s.track_tex = load_track_textures(dev, &s.track_parts, ti.dir)
	diag_log("session_load: load_scene (ACC)")
	load_progress(progress, progress_user, "LOADING SCENE...", 0.60)
	session_load_scene(dev, s, ti)
	diag_log("session_load: scene done, build_car")
	load_progress(progress, progress_user, "LOADING CAR...", 0.75)
	s.car_len = f32(max(veh.body_length, 2))
	s.car_wid = f32(max(veh.body_width, 1))
	s.car_hgt = f32(max(veh.body_height, 0.5))
	s.car_mesh, s.car_tex = build_car(dev, ci, veh)
	diag_log("session_load: build_wheels")
	s.wheel_mesh, s.wheel_tex, s.has_wheels = build_wheels(dev, ci)
	diag_log("session_load: sky")
	load_progress(progress, progress_user, "LOADING SKY...", 0.85)
	sky_v_top: f32 = 0
	sky_pixels: Sky_Pixels
	sky_path := strings.concatenate({ti.dir, "/background-sky.png"})
	if os.exists(sky_path) {
		s.sky_tex, sky_v_top, sky_pixels = load_sky_texture(dev, sky_path)
	} else {
		delete(sky_path)
	}
	s.sky_pixels = sky_pixels // retained for acceptance env rebake
	s.sky_mesh = build_sky_dome(dev, sky_v_top)
	diag_log("session_load: shadow map size=%d", lighting.shadow_size)
	if lighting.shadow_size > 0 && dev.create_shadow_map != nil {
		s.shadow_tex = dev.create_shadow_map(dev, lighting.shadow_size)
		if lighting.cascades && s.shadow_tex.id != 0 {
			s.shadow_far_tex = dev.create_shadow_map(dev, max(512, lighting.shadow_size / 2))
		}
		if s.shadow_tex.id == 0 {
			fmt.eprintf("[client] shadow map creation failed, shadows off\n")
		}
	}
	lighting_apply_track(lighting, tr)
	// Phase 15: bake the static env map once per session (GT-style,
	// no realtime reflection rendering). Regenerated on every
	// session load, so track/preset/backend switches stay correct.
	diag_log("session_load: env bake")
	load_progress(progress, progress_user, "BAKING LIGHTING...", 0.92)
	s.env_tex = build_env_map(dev, lighting,
		sky_pixels.w > 0 ? &sky_pixels : nil)
	fmt.printf("[client] sun dir (%.2f, %.2f, %.2f) ambient (%.2f, %.2f, %.2f) sky_tex %v shadow %d\n",
		lighting.sun_dir.x, lighting.sun_dir.y, lighting.sun_dir.z,
		lighting.ambient.x, lighting.ambient.y, lighting.ambient.z,
		s.sky_tex.id != 0, s.shadow_tex.width)

	diag_log("session_load: audio init")
	load_progress(progress, progress_user, "LOADING AUDIO...", 0.97)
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
	// Pre-sample normalized track centerline once for the HUD minimap.
	if tr.total_length > 1 && s.bounds_span > 1 {
		MINIMAP_N :: 180
		s.minimap_pts = make([][2]f32, MINIMAP_N)
		s.minimap_cx = s.bounds_cx
		s.minimap_cy = s.bounds_cy
		s.minimap_scale = 1.0 / s.bounds_span
		s.minimap_closed = tr.closure_error < 25
		denom := s.minimap_closed ? f64(MINIMAP_N) : f64(MINIMAP_N - 1)
		for i in 0 ..< MINIMAP_N {
			pt := track.point_at(tr, tr.total_length * f64(i) / denom, 0)
			s.minimap_pts[i] = {
				(f32(pt.pos.x) - s.minimap_cx) * s.minimap_scale,
				(f32(pt.pos.y) - s.minimap_cy) * s.minimap_scale,
			}
		}
	}
	diag_log("session_load: reset")
	session_reset(s)
	diag_log("session_load: return true")
	return true
}

// Rebake the env map in place (acceptance time/weather switches
// without reloading the scene or resetting the car).
session_rebake_env :: proc(dev: ^rhi.Device, s: ^Session, lighting: ^Lighting) {
	if s.env_tex.id != 0 { dev.destroy_texture(dev, &s.env_tex) }
	s.env_tex = build_env_map(dev, lighting,
		s.sky_pixels.w > 0 ? &s.sky_pixels : nil)
}

session_reset :: proc(s: ^Session) {
	s.start = track.point_at(s.tr, 0, 0)
	sim.car_init(&s.car, s.params, s.start.pos.x, s.start.pos.y, s.start.heading)
	s.binding = race.Track_Binding{tr = s.tr}
	race.bind(&s.binding, &s.car)
	s.driver = race.Test_Driver{gear = 1}
	s.gear = 1
	s.auto_st = {}
	s.lt = {}
	s.launch = 0
	s.reset_seq += 1
}

// Runtime backend switch: tear down session GPU resources + renderer,
// recreate on the target backend, reload the same track/car and restore
// race state (car, lap timer, gear, launch, driver). Falls back to the
// old backend if the target cannot initialise.
// win_w/win_h are the windowed size (restored when leaving fullscreen);
// fullscreen state is carried over to the recreated window.
switch_backend :: proc(rend: ^Renderer, sess: ^Session, cat: ^content.Catalog,
	sel_track, sel_car: int, target: rhi.Backend, win_w, win_h: int,
	fullscreen: bool, lighting: ^Lighting, force: bool = false,
	progress: Load_Progress = nil, progress_user: rawptr = nil) -> bool {
	if target == rend.backend && !force { return true }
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
	if !session_load(&rend.dev, sess, &cat.tracks[sel_track], &cat.cars[sel_car], lighting, progress, progress_user) {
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
			// Texture (fix3): own <id>.png skin first (template
			// cars borrow the model but not the paint; .ac cars
			// name a generic first texture), else the model's
			// texture next to the model file (template sibling
			// dir), else in the car's own directory.
			tex_path := ""
			if ci.skin_path != "" {
				tex_path = strings.clone(ci.skin_path)
			} else if acc.texture != "" {
				model_dir := ci.dir
				if slash := strings.last_index(ci.acc_path, "/"); slash > 0 {
					model_dir = ci.acc_path[:slash]
				}
				tex_path = strings.concatenate({model_dir, "/", acc.texture})
				if !os.exists(tex_path) && model_dir != ci.dir {
					delete(tex_path)
					tex_path = strings.concatenate({ci.dir, "/", acc.texture})
				}
			}
			fmt.printf("[client] ACC car %s: %d verts, model %s, texture %s\n",
				ci.id, len(verts), ci.acc_path, tex_path)
			tex: rhi.Texture
			if tex_path != "" {
				tex = load_texture(dev, tex_path) // takes ownership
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

// Separate 3D wheel models (0.2.3_81): 44 cars ship wheel0.acc
// (front) / wheelr0.acc (rear) and their body model excludes the
// wheels; we never loaded them, so those cars drove wheel-less.
// Near-unit model: circle radius 0.5 in file x/y, axle file z;
// scaled per wheel at render (diameter x tire width),
// upstream-style. The file-z (axle) extent is NOT conventional
// unit size and not centred (e.g. 36gp-silber-w25b wheel0:
// z -0.557..0.614, span 1.17): keep it as authored, do not
// normalise it to 1 or recentre it, or hub offset/width break.
// Procedural unit 3D wheel fallback (radius 0.5 in XZ, width [-0.5, 0.5]
// along Y, +Y = outward hub face with 5-spoke silver rim so spin and
// front-wheel steering read clearly even without external wheel0.acc).
build_procedural_wheel :: proc(dev: ^rhi.Device) -> Mesh {
	N :: 30 // divisible by 5 spokes (6 segments per spoke)
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts)
	defer delete(indices)

	add_quad :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		p0, p1, p2, p3, n0, n1, n2, n3, col: [3]f32) {
		base := u32(len(verts))
		append(verts,
			Vertex{p0, col, {0, 0}, n0},
			Vertex{p1, col, {1, 0}, n1},
			Vertex{p2, col, {1, 1}, n2},
			Vertex{p3, col, {0, 1}, n3})
		append(indices, base, base + 1, base + 2, base, base + 2, base + 3)
	}

	add_tri :: proc(verts: ^[dynamic]Vertex, indices: ^[dynamic]u32,
		p0, p1, p2, n, col: [3]f32) {
		base := u32(len(verts))
		append(verts,
			Vertex{p0, col, {0, 0}, n},
			Vertex{p1, col, {1, 0}, n},
			Vertex{p2, col, {0.5, 1}, n})
		append(indices, base, base + 1, base + 2)
	}

	r_tread  :: f32(0.50)
	r_should :: f32(0.46)
	r_rim_o  :: f32(0.32)
	r_rim_i  :: f32(0.28)
	r_hub    :: f32(0.10)
	y_tread  :: f32(0.42)
	y_side   :: f32(0.50)
	y_rim    :: f32(0.44)
	y_cavity :: f32(0.35)
	y_hub    :: f32(0.46)

	col_tread_a :: [3]f32{0.13, 0.13, 0.14}
	col_tread_b :: [3]f32{0.17, 0.17, 0.19}
	col_side    :: [3]f32{0.18, 0.18, 0.20}
	col_rim     :: [3]f32{0.82, 0.84, 0.88}
	col_spoke   :: [3]f32{0.76, 0.78, 0.83}
	col_cavity  :: [3]f32{0.09, 0.09, 0.11}
	col_hub     :: [3]f32{0.34, 0.36, 0.40}
	col_inner   :: [3]f32{0.12, 0.12, 0.14}

	for i in 0 ..< N {
		a0 := f32(i) * (2 * math.PI / f32(N))
		a1 := f32(i + 1) * (2 * math.PI / f32(N))
		c0, s0 := math.cos(a0), math.sin(a0)
		c1, s1 := math.cos(a1), math.sin(a1)
		n0 := [3]f32{c0, 0, s0}
		n1 := [3]f32{c1, 0, s1}

		// 1. Main tread band (subtle alternating blocks so spin reads)
		tcol := (i / 3) % 2 == 0 ? col_tread_a : col_tread_b
		add_quad(&verts, &indices,
			{c0 * r_tread, -y_tread, s0 * r_tread},
			{c0 * r_tread,  y_tread, s0 * r_tread},
			{c1 * r_tread,  y_tread, s1 * r_tread},
			{c1 * r_tread, -y_tread, s1 * r_tread},
			n0, n0, n1, n1, tcol)

		// 2. Outer (+Y) and inner (-Y) shoulder bevels
		n0_o := norm3({c0, 0.5, s0})
		n1_o := norm3({c1, 0.5, s1})
		add_quad(&verts, &indices,
			{c0 * r_tread,  y_tread, s0 * r_tread},
			{c0 * r_should, y_side,  s0 * r_should},
			{c1 * r_should, y_side,  s1 * r_should},
			{c1 * r_tread,  y_tread, s1 * r_tread},
			n0, n0_o, n1_o, n1, col_side)

		n0_i := norm3({c0, -0.5, s0})
		n1_i := norm3({c1, -0.5, s1})
		add_quad(&verts, &indices,
			{c0 * r_should, -y_side,  s0 * r_should},
			{c0 * r_tread,  -y_tread, s0 * r_tread},
			{c1 * r_tread,  -y_tread, s1 * r_tread},
			{c1 * r_should, -y_side,  s1 * r_should},
			n0_i, n0, n1, n1_i, col_inner)

		// 3. Outer (+Y) tire sidewall
		ny_pos := [3]f32{0, 1, 0}
		add_quad(&verts, &indices,
			{c0 * r_should, y_side, s0 * r_should},
			{c0 * r_rim_o,  y_side, s0 * r_rim_o},
			{c1 * r_rim_o,  y_side, s1 * r_rim_o},
			{c1 * r_should, y_side, s1 * r_should},
			ny_pos, ny_pos, ny_pos, ny_pos, col_side)

		// 4. Outer metallic rim lip (recessed slightly inward)
		add_quad(&verts, &indices,
			{c0 * r_rim_o, y_side, s0 * r_rim_o},
			{c0 * r_rim_i, y_rim,  s0 * r_rim_i},
			{c1 * r_rim_i, y_rim,  s1 * r_rim_i},
			{c1 * r_rim_o, y_side, s1 * r_rim_o},
			ny_pos, ny_pos, ny_pos, ny_pos, col_rim)

		// 5. Outer 5-spoke face (2 bright spoke segs + 4 dark recessed segs)
		is_spoke := (i % 6) < 2
		y_face := is_spoke ? y_rim : y_cavity
		fcol := is_spoke ? col_spoke : col_cavity
		add_quad(&verts, &indices,
			{c0 * r_rim_i, y_face, s0 * r_rim_i},
			{c0 * r_hub,   y_face, s0 * r_hub},
			{c1 * r_hub,   y_face, s1 * r_hub},
			{c1 * r_rim_i, y_face, s1 * r_rim_i},
			ny_pos, ny_pos, ny_pos, ny_pos, fcol)

		// 6. Outer center hub cap
		add_tri(&verts, &indices,
			{0, y_hub, 0},
			{c1 * r_hub, y_rim, s1 * r_hub},
			{c0 * r_hub, y_rim, s0 * r_hub},
			ny_pos, col_hub)

		// 7. Inner (-Y) cap
		ny_neg := [3]f32{0, -1, 0}
		add_tri(&verts, &indices,
			{0, -y_side, 0},
			{c0 * r_should, -y_side, s0 * r_should},
			{c1 * r_should, -y_side, s1 * r_should},
			ny_neg, col_inner)
	}
	return upload_mesh(dev, verts[:], indices[:])
}

build_wheels :: proc(dev: ^rhi.Device, ci: ^content.Car_Info) -> ([2]Mesh, [2]rhi.Texture, bool) {
	mesh: [2]Mesh
	tex: [2]rhi.Texture
	model_dir := ci.dir
	if ci.acc_path != "" {
		if slash := strings.last_index(ci.acc_path, "/"); slash > 0 {
			model_dir = ci.acc_path[:slash]
		}
	}
	names := [2]string{"wheel0.acc", "wheelr0.acc"}
	found_acc := true
	for name, i in names {
		// Try car dir first, then template model_dir (same fallback as build_car).
		acc: assets.Acc_Mesh
		ok := false
		tex_dir := ci.dir
		cand_dirs := [2]string{ci.dir, model_dir}
		for dir, di in cand_dirs {
			if di == 1 && dir == ci.dir { continue }
			path := strings.concatenate({dir, "/", name})
			acc, ok = assets.load_acc(path)
			delete(path)
			if !ok && i == 1 {
				path = strings.concatenate({dir, "/wheel0.acc"})
				acc, ok = assets.load_acc(path)
				delete(path)
			}
			if ok { tex_dir = dir; break }
		}
		if !ok {
			found_acc = false
			break
		}
		defer assets.destroy_acc(&acc)
		verts := make([]Vertex, len(acc.vertices))
		defer delete(verts)
		for v, j in acc.vertices {
			verts[j] = Vertex{{v.pos.x, -v.pos.z, v.pos.y}, {1, 1, 1},
				{v.uv.x, 1 - v.uv.y},
				norm3({v.normal.x, -v.normal.z, v.normal.y})}
		}
		indices := make([]u32, len(verts))
		defer delete(indices)
		for j in 0..<len(indices) { indices[j] = u32(j) }
		mesh[i] = upload_mesh(dev, verts, indices)
		if acc.texture != "" {
			tex[i] = load_texture(dev,
				strings.concatenate({tex_dir, "/", acc.texture}))
		}
		fmt.printf("[client] wheel model %s: %d verts, texture %s\n",
			name, len(verts), acc.texture)
	}
	if found_acc && mesh[0].index_count > 0 {
		return mesh, tex, true
	}
	// Clean up any partial front mesh/tex before falling back to procedural wheels.
	for &wm in mesh {
		dev.destroy_buffer(dev, &wm.vbuf)
		dev.destroy_buffer(dev, &wm.ibuf)
		wm = {}
	}
	for &wt in tex {
		if wt.id != 0 { dev.destroy_texture(dev, &wt) }
	}
	// Independent GPU meshes for front/rear so session_destroy never double-frees.
	mesh[0] = build_procedural_wheel(dev)
	mesh[1] = build_procedural_wheel(dev)
	fmt.printf("[client] procedural 3D wheels built for %s (%d indices)\n",
		ci.id, mesh[0].index_count)
	return mesh, tex, mesh[0].index_count > 0
}

// Sky panorama loader: also finds the first non-black row (some
// tracks' background-sky.png has a black band at the top, e.g.
// nordschleife) so the dome UVs start below it.
load_sky_texture :: proc(dev: ^rhi.Device, path: string) -> (rhi.Texture, f32, Sky_Pixels) {
	defer delete(path)
	cpath := strings.clone_to_cstring(path)
	defer delete(cpath)
	w, h, comp: c.int
	pixels := stbi.load(cpath, &w, &h, &comp, 4)
	if pixels == nil {
		fmt.eprintf("[client] texture load failed: %s\n", path)
		return {}, 0, {}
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
	// Owned copy for env-map baking (caller frees after build_env_map).
	owned := make([]u8, int(w) * int(h) * 4)
	copy(owned, pixels[:w*h*4])
	return dev.create_texture_rgba(dev, int(w), int(h), pixels[:w*h*4]),
		v_top, Sky_Pixels{pixels = owned, w = int(w), h = int(h),
		v_top = v_top}
}

// Ownership: takes ownership of `path` (deleted here); callers pass a clone.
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
