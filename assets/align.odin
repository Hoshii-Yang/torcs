package assets

import "core:fmt"
import "core:strings"

import "../track"

// refine_scene_offset nudges the analytic scene offset (track.scene_offset)
// so the scene road surface actually sits under the physics centreline.
// Some shipped scenes were generated from slightly different track data
// than the XML beside them (Jarama is ~20 m off in y), and parallel
// track sections fool nearest-neighbour medians, so this does a coarse
// grid search over translations scoring how many centreline edge
// samples land within 2.5 m of a road-textured scene vertex, then a
// fine pass. Returns the refined offset and the inlier fraction at the
// analytic offset (-1 when alignment is not applicable, see below).
//
// Fallbacks, only reached when the plain search fails (<30% inliers),
// so tracks that already align keep bit-identical results:
//   - extra search seeds aligning the road-vertex bounding box (min
//     corner, then centre) to the centreline bounding box, for scenes
//     hundreds of metres from the analytic frame (dirt-4);
//   - a second texture layer adding dirt/mud/snow surfaces, for dirt
//     tracks whose driving surface carries no asphalt/road/concrete
//     texture (dirt-5 tr-dirt, garguree newdirt, dirt-1 dt1-dirt);
//   - scenes with no road-feature vertices at all (garage) accept the
//     analytic offset when the scene bounds sit symmetrically around
//     the track, and report align n/a instead of a bogus 0.00.

@(private)
ALIGN_CELL :: 2.5

@(private)
Align_Grid :: struct {
	road:       [dynamic][3]f32, // owned by caller
	mn, mx:     [3]f32, // road vertex bounds
	gw, gh:     int,
	grid:       []bool, // temp allocator
	cell_verts: map[[2]int][dynamic]int, // temp allocator
}

// collect_align_verts gathers scene vertices whose texture names a
// driving surface. Layer 1 is the original asphalt/road/concrete set;
// layer 2 additionally accepts dirt/mud/snow.
@(private)
collect_align_verts :: proc(scene: ^Scene, layer2: bool) -> [dynamic][3]f32 {
	road: [dynamic][3]f32
	for batch in scene.batches {
		tex := strings.to_lower(batch.texture, context.temp_allocator)
		hit := strings.contains(tex, "asphalt") || strings.contains(tex, "road") ||
			strings.contains(tex, "concrete")
		if !hit && layer2 {
			hit = strings.contains(tex, "dirt") || strings.contains(tex, "mud") ||
				strings.contains(tex, "snow")
		}
		if !hit { continue }
		for v in batch.vertices {
			append(&road, v.pos)
		}
	}
	return road
}

@(private)
build_align_grid :: proc(road: [dynamic][3]f32) -> Align_Grid {
	g: Align_Grid
	g.road = road
	g.mn = road[0]
	g.mx = road[0]
	for p in road {
		g.mn.x = min(g.mn.x, p.x); g.mn.y = min(g.mn.y, p.y)
		g.mx.x = max(g.mx.x, p.x); g.mx.y = max(g.mx.y, p.y)
	}
	// Occupancy grid over road vertices, 2.5 m cells; a sample is an
	// inlier when its cell or a neighbour holds a road vertex.
	g.gw = int((g.mx.x - g.mn.x) / ALIGN_CELL) + 3
	g.gh = int((g.mx.y - g.mn.y) / ALIGN_CELL) + 3
	g.grid = make([]bool, g.gw * g.gh, context.temp_allocator)
	for p in road {
		gx := int((p.x - g.mn.x) / ALIGN_CELL) + 1
		gy := int((p.y - g.mn.y) / ALIGN_CELL) + 1
		g.grid[gy * g.gw + gx] = true
	}
	g.cell_verts = make(map[[2]int][dynamic]int, context.temp_allocator)
	for p, i in road {
		cell := [2]int{int((p.x - g.mn.x) / ALIGN_CELL) + 1, int((p.y - g.mn.y) / ALIGN_CELL) + 1}
		arr := g.cell_verts[cell]
		arr.allocator = context.temp_allocator // inner arrays share the map's temp lifetime, else they leak per load
		append(&arr, i)
		g.cell_verts[cell] = arr
	}
	return g
}

@(private)
align_score :: proc(g: ^Align_Grid, samples: [][2]f32, off: [2]f32) -> int {
	inliers := 0
	for p in samples {
		qx := p.x - off.x - g.mn.x // scene coordinates rel. grid origin
		qy := p.y - off.y - g.mn.y
		gx := int(qx / ALIGN_CELL) + 1
		gy := int(qy / ALIGN_CELL) + 1
		if gx < 1 || gy < 1 || gx >= g.gw - 1 || gy >= g.gh - 1 { continue }
		found := false
		for dy in -1..=1 {
			for dx in -1..=1 {
				if g.grid[(gy + dy) * g.gw + gx + dx] { found = true; break }
			}
			if found { break }
		}
		if found { inliers += 1 }
	}
	return inliers
}

// align_search runs the coarse-to-fine grid search around one seed
// offset. Some scenes sit >50 m from the analytic frame (Corkscrew).
@(private)
align_search :: proc(g: ^Align_Grid, samples: [][2]f32, seed: [2]f32) -> ([2]f32, int) {
	best := seed
	best_score := align_score(g, samples, seed)
	passes := [3]struct{range, step: f32}{{80, 4}, {4, 0.5}, {0.5, 0.125}}
	for pass in passes {
		centre := best
		for dx := -pass.range; dx <= pass.range; dx += pass.step {
			for dy := -pass.range; dy <= pass.range; dy += pass.step {
				cand := [2]f32{centre.x + dx, centre.y + dy}
				sc := align_score(g, samples, cand)
				if sc > best_score {
					best_score = sc
					best = cand
				}
			}
		}
	}
	return best, best_score
}

refine_scene_offset :: proc(scene: ^Scene, tr: ^track.Track, offset: [3]f32) -> ([3]f32, f32) {
	// Centreline edge samples in world coordinates.
	samples: [dynamic][2]f32
	defer delete(samples)
	hw := tr.width / 2
	steps := int(tr.total_length / 10)
	for i in 0..<steps {
		s := f64(i) * 10
		for lat in ([?]f64{-hw, hw}) {
			p := track.point_at(tr, s, lat).pos
			append(&samples, [2]f32{f32(p.x), f32(p.y)})
		}
	}
	if len(samples) == 0 { return offset, 0 }
	smn := samples[0]
	smx := samples[0]
	for p in samples {
		smn.x = min(smn.x, p.x); smn.y = min(smn.y, p.y)
		smx.x = max(smx.x, p.x); smx.y = max(smx.y, p.y)
	}
	base := [2]f32{offset.x, offset.y}
	feature_verts := 0
	fallback_frac: f32 = 0
	prev_verts := -1
	for layer in 1..=2 {
		road := collect_align_verts(scene, layer == 2)
		feature_verts = max(feature_verts, len(road))
		if len(road) < 100 || len(road) == prev_verts {
			// Too few feature vertices, or layer 2 added nothing.
			delete(road)
			continue
		}
		prev_verts = len(road)
		g := build_align_grid(road)
		base_score := align_score(&g, samples[:], base)
		if layer == 1 || fallback_frac == 0 {
			fallback_frac = f32(base_score) / f32(len(samples))
		}
		best, best_score := align_search(&g, samples[:], base)
		seed_name := "analytic"
		if best_score * 10 < len(samples) * 3 {
			// Analytic frame is nowhere near the scene: retry from
			// bounding-box seeds (road-vertex bbox aligned to the
			// centreline bbox, min corner then centre).
			seeds := [2]struct{name: string, off: [2]f32}{
				{"bbox-min", {smn.x - g.mn.x, smn.y - g.mn.y}},
				{"bbox-centre", {(smn.x + smx.x) / 2 - (g.mn.x + g.mx.x) / 2,
					(smn.y + smx.y) / 2 - (g.mn.y + g.mx.y) / 2}},
			}
			for seed in seeds {
				cand, sc := align_search(&g, samples[:], seed.off)
				if sc > best_score {
					best, best_score, seed_name = cand, sc, seed.name
				}
			}
		}
		fmt.printf("[scene] align inliers %d -> %d of %d edge samples (layer %d, %s seed)\n",
			base_score, best_score, len(samples), layer, seed_name)
		if best_score * 10 < len(samples) * 3 {
			delete(road)
			continue
		}
		// Z registration: median (track elevation - road vertex
		// elevation) over centreline samples with a road vertex
		// nearby in xy. On layer 2 the dz is rejected when residuals
		// disagree wildly (IQR > 3 m: graded scenes like dirt-1,
		// where a single dz would sink part of the scene) and
		// analytic z is kept. The guard is scoped to layer 2:
		// layer-1 tracks also show large IQR (scene z does not
		// follow track grade; grade elevation is separate work),
		// but their median dz is the validated status quo (dirt-4
		// via bbox seed needs its -7.8 m) and must not change.
		dzs: [dynamic]f32
		for i in 0..<steps {
			for lat in ([?]f64{-hw, hw}) {
				p := track.point_at(tr, f64(i) * 10, lat)
				qx := f32(p.pos.x) - best.x
				qy := f32(p.pos.y) - best.y
				gx := int((qx - g.mn.x) / ALIGN_CELL) + 1
				gy := int((qy - g.mn.y) / ALIGN_CELL) + 1
				best_d2: f32 = 6.25
				best_z: f32 = 0
				found := false
				for dy in -1..=1 {
					for dx in -1..=1 {
						for idx in g.cell_verts[[2]int{gx + dx, gy + dy}] {
							ddx := road[idx].x - qx
							ddy := road[idx].y - qy
							d2 := ddx*ddx + ddy*ddy
							if d2 < best_d2 {
								best_d2 = d2
								best_z = road[idx].z
								found = true
							}
						}
					}
				}
				if found {
					append(&dzs, f32(p.z) - (best_z + offset.z))
				}
			}
		}
		dz: f32 = 0
		iqr: f32 = 0
		if len(dzs) >= 20 {
			// median/quartiles via insertion sort of a copy
			sorted := make([]f32, len(dzs), context.temp_allocator)
			copy(sorted, dzs[:])
			for a in 1..<len(sorted) {
				v := sorted[a]
				b := a - 1
				for b >= 0 && sorted[b] > v {
					sorted[b + 1] = sorted[b]
					b -= 1
				}
				sorted[b + 1] = v
			}
			dz = sorted[len(sorted) / 2]
			iqr = sorted[len(sorted) * 3 / 4] - sorted[len(sorted) / 4]
			if abs(dz) > 20 { dz = 0 } // implausible; keep analytic z
			if layer == 2 && iqr > 3 {
				fmt.printf("[scene] align dz rejected (median %.2f m), residual IQR %.2f m > 3 m, keeping analytic z\n", dz, iqr)
				dz = 0
			}
		}
		fmt.printf("[scene] align dz %.2f m from %d samples (IQR %.2f m)\n", dz, len(dzs), iqr)
		delete(dzs)
		delete(road)
		return {best.x, best.y, offset.z + dz},
			f32(base_score) / f32(len(samples))
	}
	if feature_verts < 100 {
		// No road-feature vertices to register against (garage).
		// Accept the analytic offset when the scene bounds sit
		// symmetrically around the track; align is n/a, not failed.
		lx := smn.x - (scene.bounds_min.x + offset.x)
		rx := (scene.bounds_max.x + offset.x) - smx.x
		ly := smn.y - (scene.bounds_min.y + offset.y)
		ry := (scene.bounds_max.y + offset.y) - smx.y
		tol_x := max(f32(2), 0.01 * (scene.bounds_max.x - scene.bounds_min.x))
		tol_y := max(f32(2), 0.01 * (scene.bounds_max.y - scene.bounds_min.y))
		if lx >= -1 && rx >= -1 && ly >= -1 && ry >= -1 &&
		   abs(lx - rx) <= tol_x && abs(ly - ry) <= tol_y {
			fmt.printf("[scene] align n/a: no road-feature vertices, bbox margins symmetric (%.1f/%.1f, %.1f/%.1f m), keeping analytic offset\n",
				lx, rx, ly, ry)
			return offset, -1
		}
	}
	// Registration failed (scene in an unexpected frame); keep the
	// analytic offset rather than garbage.
	fmt.printf("[scene] align rejected, keeping analytic offset\n")
	return offset, fallback_frac
}
