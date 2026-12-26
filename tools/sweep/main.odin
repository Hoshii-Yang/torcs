// tools/sweep — headless compatibility sweep over all installed content.
//
// Every track: parse + geometry expansion (segments, total length,
// closure error). Every car: params mapping + conversion to sim
// Car_Params + sanity checks (mass, gears, torque curve, wheels).
// Prints one line per item and a summary; exit code 1 if any hard
// failure. Warnings (suspicious but loadable) do not fail the sweep.
//
// Usage: sweep [--tracks|--cars|--scenes]
package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "core:time"

import "../../assets"
import "../../content"
import "../../sim"
import "../../track"
import "../../vehicle"

main :: proc() {
	only := ""
	if len(os.args) > 1 { only = os.args[1] }
	cat := content.scan()
	defer content.destroy(cat)
	fmt.printf("catalog: %d tracks, %d cars\n", len(cat.tracks), len(cat.cars))

	fail := 0
	if only == "--scenes" {
		fail += sweep_scenes(cat)
	} else if only != "--cars" {
		ok, warn := 0, 0
		for t in cat.tracks {
			tr, err := track.load_file(t.xml_path)
			if err != .None {
				fmt.printf("TRACK FAIL %-28s %-10s %v\n", t.id, t.category, err)
				fail += 1
				continue
			}
			note := ""
			if tr.closure_error > 1.0 { note = "WARN closure>1m"; warn += 1 }
			if tr.total_length < 100 { note = "WARN length<100m"; warn += 1 }
			z_min, z_max := 0.0, 0.0
			for seg, i in tr.segments {
				if i == 0 {
					z_min, z_max = min(seg.z_start, seg.z_end), max(seg.z_start, seg.z_end)
				} else {
					z_min = min(z_min, seg.z_start, seg.z_end)
					z_max = max(z_max, seg.z_start, seg.z_end)
				}
			}
			fmt.printf("TRACK ok   %-28s %-10s %4d seg %9.1f m closure %.4f m zspan %.2f m %s\n",
				t.id, t.category, len(tr.segments), tr.total_length, tr.closure_error, z_max - z_min, note)
			track.destroy(tr)
			ok += 1
		}
		fmt.printf("tracks: %d ok, %d warn, %d fail\n", ok, warn, len(cat.tracks) - ok)
	}
	if only != "--tracks" && only != "--scenes" {
		ok, warn := 0, 0
		car_fail := 0
		for c in cat.cars {
			v, err := vehicle.load_file(c.xml_path)
			if err != .None {
				fmt.printf("CAR FAIL %-28s %-14s %v\n", c.id, c.category, err)
				car_fail += 1
				continue
			}
			p := sim.from_vehicle(v)
			peak_tq := 0.0
			for i in 0 ..< p.engine.curve_nb_pts {
				peak_tq = max(peak_tq, p.engine.curve_tq[i])
			}
			notes: [dynamic]string
			defer delete(notes)
			if len(v.engine.curve) == 0 { append(&notes, "no-torque-curve") }
			if v.gear_max < 1 { append(&notes, "no-forward-gears") }
			if v.mass < 100 || v.mass > 5000 { append(&notes, "odd-mass") }
			if peak_tq <= 0 { append(&notes, "no-torque") }
			if p.engine.revs_max < 100 { append(&notes, "low-revs-max") }
			for i in 0 ..< 4 {
				if p.wheels[i].tire_width <= 0 || p.wheels[i].mu <= 0 {
					append(&notes, "odd-wheel")
					break
				}
			}
			if c.acc_path == "" { append(&notes, "no-acc-model") }
			hard := v.gear_max < 1 || peak_tq <= 0 || math.is_nan(p.mass)
			if len(notes) > 0 { warn += 1 }
			fmt.printf("CAR %s %-28s %-14s %6.0f kg %d gears peak %5.0f Nm @ %.0f rpm %v\n",
				hard ? "FAIL" : "ok  ", c.id, c.category, p.mass, v.gear_max,
				peak_tq, p.engine.revs_max * 60 / (2 * math.PI), notes[:])
			if hard { car_fail += 1 } else { ok += 1 }
			vehicle.destroy(v)
		}
		fmt.printf("cars: %d ok, %d warn, %d fail\n", ok, warn, car_fail)
		fail += car_fail
	}
	if fail > 0 { os.exit(1) }
}

SHARED_TEX_DIR :: "reference/speed-dreams-data/data/data/textures"

// Recursive listing (fix3, mirrors client/session.odin): keys are
// lower-case basenames and paths relative to `dir`, so subdir
// references like longjour's LowPolyCars/*.png resolve.
dir_listing :: proc(dir: string) -> map[string]bool {
	listing := make(map[string]bool, context.temp_allocator)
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
			rel := e.name
			if item.rel != "" {
				rel = strings.concatenate({item.rel, "/", e.name}, context.temp_allocator)
			}
			#partial switch e.type {
			case .Regular:
				listing[strings.to_lower(rel, context.temp_allocator)] = true
				listing[strings.to_lower(e.name, context.temp_allocator)] = true
			case .Directory:
				if item.depth < 4 {
					full := strings.concatenate({item.path, "/", e.name},
						context.temp_allocator)
					append(&queue, Queue_Item{full, rel, item.depth + 1})
				}
			}
		}
	}
	return listing
}

// Curated donor textures (fix3): keep in sync with
// client/session.odin DONOR_TEXTURES. Donor path is relative to
// the tracks root (<root>/tracks).
Donor_Texture :: struct { track, texture, donor: string }
DONOR_TEXTURES := [?]Donor_Texture{
	{"Summer-Olsen", "dt4-tree02_n.png", "dirt/Snow-Olsen/dt4-tree02_n.png"},
	{"Summer-Olsen", "snowroadside.png", "dirt/Snow-Olsen/snowroadside.png"},
	{"trackfest", "pdkka13.png", "circuit/Imula/PDKKA13.png"},
	{"atlanta", "gspatree.png", "circuit/espie/GSPAtree.png"},
}

donor_texture_exists :: proc(track_id, track_dir, base_lower: string) -> bool {
	for d in DONOR_TEXTURES {
		if d.track != track_id || d.texture != base_lower { continue }
		slash1 := strings.last_index(track_dir, "/")
		if slash1 <= 0 { return false }
		slash2 := strings.last_index(track_dir[:slash1], "/")
		if slash2 < 0 { return false }
		path := strings.concatenate({track_dir[:slash2], "/", d.donor},
			context.temp_allocator)
		return os.exists(path)
	}
	return false
}

texture_resolves :: proc(name, track_id, track_dir: string,
	track_listing, shared_listing: map[string]bool) -> bool {
	rel, _ := strings.replace_all(name, "\\", "/", context.temp_allocator)
	for strings.has_prefix(rel, "./") { rel = rel[2:] }
	base := rel
	if idx := strings.last_index(rel, "/"); idx >= 0 { base = rel[idx+1:] }
	candidates: [dynamic]string
	defer delete(candidates)
	append(&candidates, rel)
	if dot := strings.last_index(rel, "."); dot > 0 {
		for ext in ([?]string{".png", ".jpg", ".rgb", ".jpeg"}) {
			append(&candidates, strings.concatenate({rel[:dot], ext}, context.temp_allocator))
		}
	}
	if base != rel {
		append(&candidates, base)
		if dot := strings.last_index(base, "."); dot > 0 {
			for ext in ([?]string{".png", ".jpg", ".rgb", ".jpeg"}) {
				append(&candidates, strings.concatenate({base[:dot], ext}, context.temp_allocator))
			}
		}
	}
	for cand in candidates {
		lower := strings.to_lower(cand, context.temp_allocator)
		if track_listing[lower] || shared_listing[lower] { return true }
	}
	return donor_texture_exists(track_id, track_dir,
		strings.to_lower(base, context.temp_allocator))
}

// sweep_scenes parses every track's ACC/AC scene headlessly: triangle /
// batch / texture counts, missing textures, alignment inlier fraction
// before/after refinement, parse+align time.
sweep_scenes :: proc(cat: ^content.Catalog) -> int {
	shared_listing := dir_listing(SHARED_TEX_DIR)
	ok, warn, fail := 0, 0, 0
	total_tris := 0
	for t in cat.tracks {
		if t.scene_path == "" {
			fmt.printf("SCENE FAIL %-28s %-10s no scene file\n", t.id, t.category)
			fail += 1
			continue
		}
		tr, terr := track.load_file(t.xml_path)
		if terr != .None {
			fmt.printf("SCENE FAIL %-28s %-10s track xml %v\n", t.id, t.category, terr)
			fail += 1
			continue
		}
		t0 := time.tick_now()
		scene, sok := assets.load_scene(t.scene_path)
		if !sok {
			fmt.printf("SCENE FAIL %-28s %-10s parse failed (%s)\n", t.id, t.category, t.scene_path)
			assets.destroy_scene(&scene)
			track.destroy(tr)
			fail += 1
			continue
		}
		track_listing := dir_listing(t.dir)
		tex_seen := make(map[string]bool, context.temp_allocator)
		missing := 0
		for batch in scene.batches {
			if batch.texture == "" || tex_seen[batch.texture] { continue }
			tex_seen[batch.texture] = true
			if !texture_resolves(batch.texture, t.id, t.dir, track_listing, shared_listing) {
				missing += 1
			}
		}
		odx, ody, odz := track.scene_offset(tr)
		offset, inlier_frac := assets.refine_scene_offset(&scene, tr, {f32(odx), f32(ody), f32(odz)})
		delta := math.sqrt(f64((offset.x - f32(odx)) * (offset.x - f32(odx)) +
			(offset.y - f32(ody)) * (offset.y - f32(ody))))
		ms := time.duration_milliseconds(time.tick_since(t0))
		note := ""
		if missing > 0 { note = "WARN missing-tex"; warn += 1 }
		// inlier_frac < 0 means align n/a (no road-feature vertices,
		// analytic offset accepted); not a warning.
		if inlier_frac >= 0 && inlier_frac < 0.5 && delta < 1 { note = "WARN align?"; warn += 1 }
		align_str := inlier_frac < 0 ? " n/a" : fmt.tprintf("%.2f", inlier_frac)
		fmt.printf("SCENE ok   %-28s %-10s %7d tris %4d batches %3d tex %2d missing align %s delta %5.1f m %6.0f ms %s\n",
			t.id, t.category, scene.triangles, len(scene.batches), len(tex_seen),
			missing, align_str, delta, ms, note)
		total_tris += scene.triangles
		assets.destroy_scene(&scene)
		track.destroy(tr)
		ok += 1
	}
	fmt.printf("scenes: %d ok, %d warn, %d fail, %d total tris\n", ok, warn, fail, total_tris)
	return fail
}
