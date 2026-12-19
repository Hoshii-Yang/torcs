package assets

import "core:fmt"
import "core:math"
import "core:strings"

import "../track"

// refine_scene_offset nudges the analytic scene offset (track.scene_offset)
// so the scene road surface actually sits under the physics centreline.
// Some shipped scenes were generated from slightly different track data
// than the XML beside them (Jarama is ~20 m off in y), and parallel
// track sections fool nearest-neighbour medians, so this does a coarse
// grid search over translations scoring how many centreline edge
// samples land within 2.5 m of an asphalt-textured scene vertex,
// then a fine pass. Returns the refined offset and the inlier
// fraction at the analytic offset.
refine_scene_offset :: proc(scene: ^Scene, tr: ^track.Track, offset: [3]f32) -> ([3]f32, f32) {
	road: [dynamic][2]f32
	defer delete(road)
	for batch in scene.batches {
		tex := strings.to_lower(batch.texture, context.temp_allocator)
		if !strings.contains(tex, "asphalt") && !strings.contains(tex, "road") &&
		   !strings.contains(tex, "concrete") {
			continue
		}
		for v in batch.vertices {
			append(&road, [2]f32{v.pos.x, v.pos.y})
		}
	}
	if len(road) < 100 { return offset, 0 }
	// Occupancy grid over road vertices, 2.5 m cells; a sample is an
	// inlier when its cell or a neighbour holds a road vertex.
	mn := road[0]
	mx := road[0]
	for p in road {
		mn.x = min(mn.x, p.x); mn.y = min(mn.y, p.y)
		mx.x = max(mx.x, p.x); mx.y = max(mx.y, p.y)
	}
	CELL :: 2.5
	gw := int((mx.x - mn.x) / CELL) + 3
	gh := int((mx.y - mn.y) / CELL) + 3
	grid := make([]bool, gw * gh, context.temp_allocator)
	for p in road {
		gx := int((p.x - mn.x) / CELL) + 1
		gy := int((p.y - mn.y) / CELL) + 1
		grid[gy * gw + gx] = true
	}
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
	score :: proc(samples: [][2]f32, grid: []bool, gw, gh: int, mn: [2]f32, off: [2]f32) -> int {
		inliers := 0
		for p in samples {
			qx := p.x - off.x - mn.x // scene coordinates rel. grid origin
			qy := p.y - off.y - mn.y
			gx := int(qx / 2.5) + 1
			gy := int(qy / 2.5) + 1
			if gx < 1 || gy < 1 || gx >= gw - 1 || gy >= gh - 1 { continue }
			found := false
			for dy in -1..=1 {
				for dx in -1..=1 {
					if grid[(gy + dy) * gw + gx + dx] { found = true; break }
				}
				if found { break }
			}
			if found { inliers += 1 }
		}
		return inliers
	}
	base := [2]f32{offset.x, offset.y}
	base_score := score(samples[:], grid, gw, gh, mn, base)
	best := base
	best_score := base_score
	// Coarse-to-fine grid search around the analytic offset. Some
	// scenes sit >50 m from the analytic frame (Corkscrew).
	passes := [3]struct{range, step: f32}{{80, 4}, {4, 0.5}, {0.5, 0.125}}
	for pass in passes {
		centre := best
		for dx := -pass.range; dx <= pass.range; dx += pass.step {
			for dy := -pass.range; dy <= pass.range; dy += pass.step {
				cand := [2]f32{centre.x + dx, centre.y + dy}
				sc := score(samples[:], grid, gw, gh, mn, cand)
				if sc > best_score {
					best_score = sc
					best = cand
				}
			}
		}
	}
	fmt.printf("[scene] align inliers %d -> %d of %d edge samples\n",
		base_score, best_score, len(samples))
	return {best.x, best.y, offset.z},
		len(samples) > 0 ? f32(base_score) / f32(len(samples)) : 0
}
