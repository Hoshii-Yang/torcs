package track

import "core:math"

// if the file does not define it.
surface :: proc(tr: ^Track, name: string) -> Surface {
	for surf in tr.surfaces {
		if surf.name == name {
			return surf
		}
	}
	out := DEFAULT_SURFACE
	out.name = name
	return out
}

// ---------------------------------------------------------------------------
// Spatial queries
// ---------------------------------------------------------------------------

Query_Result :: struct {
	segment_index: int,
	s:             f64, // distance along centreline, [0, total_length)
	lateral:       f64, // signed offset from centreline, + = left
	distance:      f64, // Euclidean distance to the centreline point
	pos:           Vec2, // closest centreline point
	heading:       f64, // centreline heading there, rad
	z:             f64, // surface elevation at (lateral), m
	slope:         f64, // longitudinal dz/ds along centreline
	banking:       f64, // rad
	surface_name:  string, // surface under the query point (borrowed)
	friction:      f64,
	rolling_resistance: f64,
}

// query finds the closest centreline point to (x, y) analytically over all
// pieces, and resolves the surface under the point from the lateral offset
// (asphalt / border / side / barrier strips of that segment).
// query_hint: if hint_s >= 0, only search pieces near that s (physics
// hot path); falls back to full search if nothing close is found.
query :: proc(tr: ^Track, x, y: f64, hint_s: f64 = -1) -> Query_Result {
	p := Vec2{x, y}
	best: Query_Result
	best.distance = math.INF_F64
	best.segment_index = -1

	np := len(tr.pieces)
	lo, hi := 0, np
	if hint_s >= 0 && np > 0 {
		// binary search piece containing hint_s
		hs := math.mod(hint_s, tr.total_length)
		if hs < 0 { hs += tr.total_length }
		a, b := 0, np - 1
		for a < b {
			mid := (a + b) / 2
			if tr.pieces[mid].s_start + tr.pieces[mid].length < hs { a = mid + 1 } else { b = mid }
		}
		lo = a - 16
		hi = a + 16
	}
	for idx in lo..<hi {
		piece := tr.pieces[((idx % np) + np) % np]
		closest: Vec2
		heading: f64
		frac: f64 // 0..1 along the piece (for s, z, banking)
		if piece.radius <= 0 {
			dir := Vec2{math.cos(piece.start_heading), math.sin(piece.start_heading)}
			t := dot(p - piece.start_pos, dir)
			t = clamp(t, 0, piece.arc_length)
			closest = piece.start_pos + dir * t
			heading = piece.start_heading
			frac = piece.arc_length > 0 ? t / piece.arc_length : 0
		} else {
			to_p := p - piece.center
			dist_c := length(to_p)
			// Angle of the piece start as seen from the centre, and the
			// signed angle from there to the query point.
			start_radial := piece.start_pos - piece.center
			a0 := math.atan2(start_radial.y, start_radial.x)
			ap := math.atan2(to_p.y, to_p.x)
			rel := wrap_angle(ap - a0) * piece.sign // >=0 inside the sweep
			if rel >= 0 && rel <= piece.sweep && dist_c > 0 {
				closest = piece.center + to_p * (piece.radius / dist_c)
				heading = piece.start_heading + piece.sign * rel
				frac = piece.sweep > 0 ? rel / piece.sweep : 0
			} else {
				// Clamp to the nearer arc endpoint.
				end_heading := piece.start_heading + piece.sign * piece.sweep
				end_pos := piece.center - left_normal(end_heading) * (piece.sign * piece.radius)
				if dist2(p, piece.start_pos) <= dist2(p, end_pos) {
					closest = piece.start_pos
					heading = piece.start_heading
					frac = 0
				} else {
					closest = end_pos
					heading = end_heading
					frac = 1
				}
			}
		}
		d := length(p - closest)
		if d < best.distance {
			best.distance = d
			best.segment_index = piece.segment_index
			best.s = piece.s_start + frac * piece.length
			best.pos = closest
			best.heading = heading
			best.lateral = dot(p - closest, left_normal(heading))
			// Upstream track3.cpp semantics: spline z is sampled at piece
			// boundaries (expand_geometry); inside a piece z is linear.
			best.banking = lerp(piece.banking_start, piece.banking_end, frac)
			best.z = lerp(piece.z_start, piece.z_end, frac) + math.tan(best.banking) * best.lateral
			best.slope = lerp(piece.dz_start, piece.dz_end, frac)
		}
	}

	if hint_s >= 0 && (best.segment_index < 0 || best.distance > 40) {
		return query(tr, x, y)
	}
	if best.segment_index >= 0 {
		seg := &tr.segments[best.segment_index]
		best.surface_name = surface_at(tr, seg, best.lateral)
		surf := surface(tr, best.surface_name)
		best.friction = surf.friction
		best.rolling_resistance = surf.rolling_resistance
		if best.s >= tr.total_length {
			best.s -= tr.total_length
		}
	}
	return best
}

// surface_at resolves which strip a lateral offset falls on.
surface_at :: proc(tr: ^Track, seg: ^Segment, lateral: f64) -> string {
	half_w := tr.width / 2
	a := math.abs(lateral)
	if a <= half_w {
		return seg.surface_name
	}
	border := lateral > 0 ? seg.left_border : seg.right_border
	side := lateral > 0 ? seg.left_side : seg.right_side
	barrier := lateral > 0 ? seg.left_barrier : seg.right_barrier
	if a <= half_w + border.width && len(border.surface_name) > 0 {
		return border.surface_name
	}
	if a <= half_w + border.width + side.width && len(side.surface_name) > 0 {
		return side.surface_name
	}
	if len(barrier.surface_name) > 0 {
		return barrier.surface_name
	}
	if len(side.surface_name) > 0 {
		return side.surface_name
	}
	return seg.surface_name
}

// Point_At is the centreline frame at a given s (wrapped into the lap).
Point_At :: struct {
	pos:           Vec2,
	heading:       f64,
	z:             f64,
	slope:         f64,
	banking:       f64,
	segment_index: int,
}

// point_at returns the centreline position/heading/elevation at distance s
// along the track (s wraps around the lap), offset laterally by `lateral`
// metres (+ = left).
point_at :: proc(tr: ^Track, s_in: f64, lateral: f64 = 0) -> Point_At {
	s := math.mod(s_in, tr.total_length)
	if s < 0 {
		s += tr.total_length
	}
	// Binary search the piece containing s (pieces are s-sorted and
	// sequential); fall back to the linear scan if it does not contain
	// s, preserving the original semantics exactly.
	start_idx := 0
	if np := len(tr.pieces); np > 0 {
		a, b := 0, np - 1
		for a < b {
			mid := (a + b + 1) / 2
			if tr.pieces[mid].s_start <= s { a = mid } else { b = mid - 1 }
		}
		if s <= tr.pieces[a].s_start + tr.pieces[a].length {
			start_idx = a
			// Boundary s belongs to the earlier piece in the linear
			// scan (frac=1 there vs frac=0 here, segment differs).
			if a > 0 && s == tr.pieces[a].s_start &&
				s <= tr.pieces[a - 1].s_start + tr.pieces[a - 1].length {
				start_idx = a - 1
			}
		}
	}
	for piece in tr.pieces[start_idx:] {
		if s < piece.s_start || s > piece.s_start + piece.length {
			continue
		}
		frac := piece.length > 0 ? (s - piece.s_start) / piece.length : 0
		pos: Vec2
		heading: f64
		if piece.radius <= 0 {
			dir := Vec2{math.cos(piece.start_heading), math.sin(piece.start_heading)}
			pos = piece.start_pos + dir * (frac * piece.arc_length)
			heading = piece.start_heading
		} else {
			heading = piece.start_heading + piece.sign * frac * piece.sweep
			pos = piece.center - left_normal(heading) * (piece.sign * piece.radius)
		}
		pos += left_normal(heading) * lateral
		banking := lerp(piece.banking_start, piece.banking_end, frac)
		return Point_At{
			pos           = pos,
			heading       = heading,
			z             = lerp(piece.z_start, piece.z_end, frac) + math.tan(banking) * lateral,
			slope         = lerp(piece.dz_start, piece.dz_end, frac),
			banking       = banking,
			segment_index = piece.segment_index,
		}
	}
	// s == total_length exactly (mod edge): start of lap.
	first := tr.pieces[0]
	return Point_At{
		pos           = first.start_pos + left_normal(first.start_heading) * lateral,
		heading       = first.start_heading,
		z             = first.z_start + math.tan(first.banking_start) * lateral,
		slope         = first.dz_start,
		banking       = first.banking_start,
		segment_index = first.segment_index,
	}
}

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

left_normal :: proc(heading: f64) -> Vec2 {
	return Vec2{-math.sin(heading), math.cos(heading)}
}

@(private)
dot :: proc(a, b: Vec2) -> f64 {
	return a.x * b.x + a.y * b.y
}

@(private)
length :: proc(a: Vec2) -> f64 {
	return math.sqrt(dot(a, a))
}

@(private)
dist2 :: proc(a, b: Vec2) -> f64 {
	d := a - b
	return dot(d, d)
}

@(private)
lerp :: proc(a, b, t: f64) -> f64 {
	return a + (b - a) * t
}

wrap_angle :: proc(a: f64) -> f64 {
	r := math.mod(a + math.PI, 2 * math.PI)
	if r < 0 {
		r += 2 * math.PI
	}
	return r - math.PI
}

// scene_offset returns the translation that maps official ACC/AC scene
// coordinates into this track's world frame (centreline start at the
// origin, heading +x). Upstream trackv1 builds geometry with the right
// edge starting at the origin, then shifts every vertex by
// (-xmin, -ymin, -zmin) so coordinates are positive; trackgen writes
// the scene in that shifted frame. Replicating the upstream min
// computation (segment end edges; curves sampled 36x along the arc)
// gives: world = scene + (xmin, ymin, zmin) in centreline terms.
scene_offset :: proc(tr: ^Track) -> (dx, dy, dz: f64) {
	hw := tr.width / 2
	xmin, ymin := 0.0, -hw // initial right/left edge at (0,-hw)/(0,+hw)
	zmin := 0.0
	for seg in tr.segments {
		zmin = min(zmin, seg.z_start, seg.z_end)
		if seg.type == .Straight {
			for p in ([?]Vec2{seg.end_left, seg.end_right}) {
				xmin = min(xmin, p.x)
				ymin = min(ymin, p.y)
			}
		} else {
			for j in 0..<36 {
				s := seg.s_start + seg.length * f64(j + 1) / 36
				for lat in ([?]f64{-hw, hw}) {
					p := point_at(tr, s, lat).pos
					xmin = min(xmin, p.x)
					ymin = min(ymin, p.y)
				}
			}
		}
	}
	return xmin, ymin, zmin
}
