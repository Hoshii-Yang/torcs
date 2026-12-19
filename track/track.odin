// Package track loads a Speed Dreams / TORCS circuit definition (params XML)
// into segments, expands the centreline geometry, and answers spatial
// queries (nearest segment, distance along track, lateral offset, surface).
//
// Geometry expansion replicates upstream trackv1/track3.cpp, which matters
// for real data: a curve segment has a start `radius` and an optional
// `end radius`; its length is (radius+end_radius)/2 * arc, and it is
// integrated in sub-steps of about `profil steps length` metres (Main Track
// default, per-segment override), the radius varying linearly across the
// sub-steps with the sub-step length rescaled so the total swept angle is
// exactly `arc`. Integrating Jarama any other way (constant radius, or the
// average radius) misses closure by 24-38 m; the upstream scheme closes to
// under a millimetre.
//
// Conventions: x east, y north, heading in radians CCW from +x, lateral
// offset positive to the LEFT of the direction of travel, s = distance along
// the centreline from the start of the first segment. The first segment
// starts at the origin heading +x. Elevation z and banking are interpolated
// linearly within a segment (upstream uses a spline profil with tangents;
// that refinement belongs to rendering/physics, not the data layer).
package track

import "base:runtime"
import "core:math"
import "core:strings"

import "../params"

Vec2 :: [2]f64

Segment_Type :: enum {
	Straight,
	Left,
	Right,
}

// Side_Strip is one of Left/Right Side, Border or Barrier.
Side_Strip :: struct {
	present:      bool,
	width:        f64, // m
	height:       f64, // m (border/barrier)
	surface_name: string, // owned by Track
	style:        string, // "curb", "plan", "wall", "fence", ...; owned by Track
}

Surface :: struct {
	name:               string, // owned by Track
	friction:           f64,
	rolling_resistance: f64,
	roughness:          f64, // m
	bump_size:          f64, // m
	damage:             f64,
	rebound:            f64,
	texture_name:       string, // owned by Track
}

// Upstream AddTrackSurface defaults for a surface not defined in the file
// (e.g. ones that would come from the &default-surfaces; entity).
DEFAULT_SURFACE :: Surface {
	friction           = 0.8,
	rolling_resistance = 0.001,
	roughness          = 0,
	bump_size          = 0,
	damage             = 10,
	rebound            = 1,
}

Segment :: struct {
	name:         string, // owned by Track
	type:         Segment_Type,
	length:       f64, // m, along centreline (upstream definition)
	arc:          f64, // rad, curves only (0 for straights)
	radius:       f64, // m, start radius, curves only
	end_radius:   f64, // m, = radius if not specified
	z_start:      f64, // m, centreline elevation
	z_end:        f64,
	banking_start: f64, // rad
	banking_end:   f64, // rad
	surface_name: string, // owned by Track; inherited if not specified
	profil_steps_length: f64, // m, sub-step length used for geometry

	left_side, left_border, left_barrier:    Side_Strip,
	right_side, right_border, right_barrier: Side_Strip,

	// Filled by geometry expansion:
	s_start:       f64, // distance along track at segment start
	start_pos:     Vec2,
	end_pos:       Vec2,
	start_heading: f64, // rad
	end_heading:   f64, // rad
	// Asphalt edge points (centreline +/- width/2 along the left normal):
	start_left, start_right: Vec2,
	end_left, end_right:     Vec2,
}

// Piece is one integrated sub-step of a segment: a straight run or a
// constant-radius arc. Spatial queries are analytic over pieces.
Piece :: struct {
	segment_index: int,
	s_start:       f64, // s at piece start (upstream length accounting)
	length:        f64, // s extent of the piece
	start_pos:     Vec2,
	start_heading: f64,
	z_start:       f64,
	z_end:         f64,
	banking_start: f64,
	banking_end:   f64,
	// Curve only (radius > 0):
	center: Vec2,
	radius: f64,
	sign:   f64, // +1 left turn, -1 right turn
	sweep:  f64, // rad, positive
	arc_length: f64, // geometric length of the piece (radius*sweep or straight length)
}

// Environment is the track XML "Graphic" section lighting setup
// (upstream grtrack): background/ambient/diffuse/specular colours and
// the sun light position. Defaults match a generic clear day when the
// section or a field is absent. light_pos is a direction source in
// world coordinates (x east, y north, z up); only its direction is
// used by the client.
Environment :: struct {
	background: [3]f64,
	ambient:    [3]f64,
	diffuse:    [3]f64,
	specular:   [3]f64,
	light_pos:  [3]f64,
	has_light:  bool, // Graphic/light position present in the file
}

DEFAULT_ENVIRONMENT :: Environment {
	background = {0.45, 0.65, 0.85},
	ambient    = {0.25, 0.25, 0.25},
	diffuse    = {1, 1, 1},
	specular   = {0.3, 0.3, 0.3},
	light_pos  = {0.5, -0.5, 1},
}

Track :: struct {
	name:         string, // Header/name, owned
	category:     string, // owned
	env:          Environment,
	width:        f64, // Main Track width, m
	surface_name: string, // Main Track surface, owned
	profil_steps_length: f64, // Main Track default sub-step length, m

	// Main Track default strips (segments inherit/override these).
	left_side, left_border, left_barrier:    Side_Strip,
	right_side, right_border, right_barrier: Side_Strip,

	surfaces: [dynamic]Surface,
	segments: [dynamic]Segment,
	pieces:   [dynamic]Piece,

	total_length:         f64, // m
	closure_error:        f64, // m, distance from last segment end back to origin
	closure_heading_error: f64, // rad, wrapped to [-pi, pi]

	allocator: runtime.Allocator,
}

Error :: enum {
	None,
	No_Main_Track,
	No_Segments,
	File_Error,
	Parse_Error,
}

// load_file parses a track XML file and expands its geometry.
load_file :: proc(path: string, allocator := context.allocator) -> (^Track, Error) {
	root, perr := params.parse_file(path, allocator)
	if perr != .None {
		return nil, .File_Error
	}
	defer params.destroy(root, allocator)
	return load(root, allocator)
}

// load builds a Track from a parsed params tree (which the caller still
// owns; all strings are cloned).
load :: proc(root: ^params.Node, allocator := context.allocator) -> (^Track, Error) {
	main := params.get_section(root, "Main Track")
	if main == nil {
		return nil, .No_Main_Track
	}
	seg_list := params.get_section(main, "Track Segments")
	if seg_list == nil {
		// Legacy TORCS dirt tracks name the list "segments".
		seg_list = params.get_section(main, "segments")
	}
	if seg_list == nil {
		return nil, .No_Segments
	}

	tr := new(Track, allocator)
	tr.allocator = allocator
	tr.surfaces = make([dynamic]Surface, allocator)
	tr.segments = make([dynamic]Segment, allocator)
	tr.pieces = make([dynamic]Piece, allocator)

	tr.name = strings.clone(params.get_str(root, "Header/name", root.name), allocator)
	tr.category = strings.clone(params.get_str(root, "Header/category", ""), allocator)
	tr.env = read_environment(root)
	tr.width = params.get_num(main, "width", 10)
	tr.surface_name = strings.clone(params.get_str(main, "surface", "asphalt"), allocator)
	tr.profil_steps_length = params.get_num(main, "profil steps length", 0)

	// Surfaces table (locally defined ones; entity-included defaults are
	// absent by design and fall back to DEFAULT_SURFACE on lookup).
	if surfs := params.get_section(root, "Surfaces"); surfs != nil {
		kids := params.sections(surfs, allocator)
		defer delete(kids, allocator)
		for s in kids {
			append(&tr.surfaces, Surface{
				name               = strings.clone(s.name, allocator),
				friction           = params.get_num(s, "friction", DEFAULT_SURFACE.friction),
				rolling_resistance = params.get_num(s, "rolling resistance", DEFAULT_SURFACE.rolling_resistance),
				roughness          = params.get_num(s, "roughness", 0),
				bump_size          = params.get_num(s, "bump size", 0),
				// The data spells it "dammage" (upstream TRK_ATT_DAMMAGE too).
				damage             = params.get_num(s, "dammage", params.get_num(s, "damage", DEFAULT_SURFACE.damage)),
				rebound            = params.get_num(s, "rebound", DEFAULT_SURFACE.rebound),
				texture_name       = strings.clone(params.get_str(s, "texture name", ""), allocator),
			})
		}
	}

	// Main Track default strips.
	tr.left_side = read_strip(main, "Left Side", allocator)
	tr.left_border = read_strip(main, "Left Border", allocator)
	tr.left_barrier = read_strip(main, "Left Barrier", allocator)
	tr.right_side = read_strip(main, "Right Side", allocator)
	tr.right_border = read_strip(main, "Right Border", allocator)
	tr.right_barrier = read_strip(main, "Right Barrier", allocator)

	// Segments. Surface, elevation and banking carry over from the previous
	// segment when not specified (upstream behaviour).
	kids := params.sections(seg_list, allocator)
	defer delete(kids, allocator)
	if len(kids) == 0 {
		destroy(tr)
		return nil, .No_Segments
	}
	cur_surface := tr.surface_name
	cur_z := 0.0
	cur_banking := 0.0
	for node in kids {
		seg: Segment
		seg.name = strings.clone(node.name, allocator)
		switch params.get_str(node, "type", "str") {
		case "lft":
			seg.type = .Left
		case "rgt":
			seg.type = .Right
		case:
			seg.type = .Straight
		}
		if seg.type == .Straight {
			seg.length = params.get_num(node, "lg", 0)
		} else {
			seg.arc = params.get_num(node, "arc", 0) // deg in XML -> rad
			seg.radius = params.get_num(node, "radius", 0)
			seg.end_radius = params.get_num(node, "end radius", seg.radius)
			seg.length = (seg.radius + seg.end_radius) / 2 * seg.arc
		}
		seg.z_start = params.get_num(node, "z start", cur_z)
		seg.z_end = params.get_num(node, "z end", seg.z_start)
		seg.banking_start = params.get_num(node, "banking start", cur_banking)
		seg.banking_end = params.get_num(node, "banking end", seg.banking_start)
		if s := params.get_str(node, "surface", ""); len(s) > 0 {
			cur_surface = s
		}
		seg.surface_name = strings.clone(cur_surface, allocator)
		seg.profil_steps_length = params.get_num(node, "profil steps length", tr.profil_steps_length)

		seg.left_side = read_strip_or(node, "Left Side", tr.left_side, allocator)
		seg.left_border = read_strip_or(node, "Left Border", tr.left_border, allocator)
		seg.left_barrier = read_strip_or(node, "Left Barrier", tr.left_barrier, allocator)
		seg.right_side = read_strip_or(node, "Right Side", tr.right_side, allocator)
		seg.right_border = read_strip_or(node, "Right Border", tr.right_border, allocator)
		seg.right_barrier = read_strip_or(node, "Right Barrier", tr.right_barrier, allocator)

		append(&tr.segments, seg)
		cur_z = seg.z_end
		cur_banking = seg.banking_end
	}

	expand_geometry(tr)
	return tr, .None
}

@(private)
// read_environment parses the Graphic section; every field falls back
// to DEFAULT_ENVIRONMENT independently.
read_environment :: proc(root: ^params.Node) -> Environment {
	env := DEFAULT_ENVIRONMENT
	g := params.get_section(root, "Graphic")
	if g == nil { return env }
	rgb :: proc(g: ^params.Node, prefix: string, def: [3]f64) -> [3]f64 {
		return {
			params.get_num(g, strings.concatenate({prefix, " R"}, context.temp_allocator), def.x),
			params.get_num(g, strings.concatenate({prefix, " G"}, context.temp_allocator), def.y),
			params.get_num(g, strings.concatenate({prefix, " B"}, context.temp_allocator), def.z),
		}
	}
	env.background = rgb(g, "background color", env.background)
	env.ambient = rgb(g, "ambient color", env.ambient)
	env.diffuse = rgb(g, "diffuse color", env.diffuse)
	env.specular = rgb(g, "specular color", env.specular)
	if params.has(g, "light position x") || params.has(g, "light position z") {
		env.light_pos = {
			params.get_num(g, "light position x", 0),
			params.get_num(g, "light position y", 0),
			params.get_num(g, "light position z", 0),
		}
		env.has_light = env.light_pos != {0, 0, 0}
	}
	return env
}

read_strip :: proc(parent: ^params.Node, name: string, allocator: runtime.Allocator) -> Side_Strip {
	node := params.get_section(parent, name)
	if node == nil {
		return {}
	}
	return Side_Strip{
		present      = true,
		width        = params.get_num(node, "width", 0),
		height       = params.get_num(node, "height", 0),
		surface_name = strings.clone(params.get_str(node, "surface", ""), allocator),
		style        = strings.clone(params.get_str(node, "style", ""), allocator),
	}
}

@(private)
clone_strip :: proc(s: Side_Strip, allocator: runtime.Allocator) -> Side_Strip {
	out := s
	out.surface_name = strings.clone(s.surface_name, allocator)
	out.style = strings.clone(s.style, allocator)
	return out
}

// read_strip_or reads a segment strip, inheriting the Main Track default
// (field by field) when the segment does not specify it.
@(private)
read_strip_or :: proc(
	parent: ^params.Node,
	name: string,
	fallback: Side_Strip,
	allocator: runtime.Allocator,
) -> Side_Strip {
	node := params.get_section(parent, name)
	if node == nil {
		return clone_strip(fallback, allocator)
	}
	out := clone_strip(fallback, allocator)
	out.present = true
	out.width = params.get_num(node, "width", out.width)
	out.height = params.get_num(node, "height", out.height)
	if s := params.get_str(node, "surface", ""); len(s) > 0 {
		delete(out.surface_name, allocator)
		out.surface_name = strings.clone(s, allocator)
	}
	if s := params.get_str(node, "style", ""); len(s) > 0 {
		delete(out.style, allocator)
		out.style = strings.clone(s, allocator)
	}
	return out
}

// expand_geometry integrates the centreline segment by segment, replicating
// the upstream sub-step scheme (see package comment).
@(private)
expand_geometry :: proc(tr: ^Track) {
	pos := Vec2{0, 0}
	heading := 0.0
	s := 0.0
	half_w := tr.width / 2

	for &seg, seg_index in tr.segments {
		seg.s_start = s
		seg.start_pos = pos
		seg.start_heading = heading
		ln := left_normal(heading)
		seg.start_left = pos + ln * half_w
		seg.start_right = pos - ln * half_w

		// Sub-step count, upstream style.
		steps := 1
		if seg.profil_steps_length > 0 && seg.length > 0 {
			steps = int(seg.length / seg.profil_steps_length) + 1
		}
		if steps < 1 {
			steps = 1
		}
		piece_s_len := seg.length / f64(steps)

		if seg.type == .Straight {
			dir := Vec2{math.cos(heading), math.sin(heading)}
			for i in 0 ..< steps {
				frac0 := f64(i) / f64(steps)
				frac1 := f64(i + 1) / f64(steps)
				append(&tr.pieces, Piece{
					segment_index = seg_index,
					s_start       = s + piece_s_len * f64(i),
					length        = piece_s_len,
					start_pos     = pos,
					start_heading = heading,
					z_start       = lerp(seg.z_start, seg.z_end, frac0),
					z_end         = lerp(seg.z_start, seg.z_end, frac1),
					banking_start = lerp(seg.banking_start, seg.banking_end, frac0),
					banking_end   = lerp(seg.banking_start, seg.banking_end, frac1),
					arc_length    = piece_s_len,
				})
				pos += dir * piece_s_len
			}
		} else {
			sign: f64 = seg.type == .Left ? 1 : -1
			cur_length := seg.length / f64(steps)
			dradius := (seg.end_radius - seg.radius) / f64(steps)
			if seg.end_radius != seg.radius && steps != 1 {
				dradius = (seg.end_radius - seg.radius) / f64(steps - 1)
				tmp_angle := 0.0
				tmp_radius := seg.radius
				for _ in 0 ..< steps {
					tmp_angle += cur_length / tmp_radius
					tmp_radius += dradius
				}
				if tmp_angle != 0 {
					cur_length *= seg.arc / tmp_angle
				}
			}
			radius := seg.radius
			for i in 0 ..< steps {
				sweep := dradius != 0 ? cur_length / radius : seg.arc / f64(steps)
				center := pos + left_normal(heading) * (sign * radius)
				frac0 := f64(i) / f64(steps)
				frac1 := f64(i + 1) / f64(steps)
				append(&tr.pieces, Piece{
					segment_index = seg_index,
					s_start       = s + piece_s_len * f64(i),
					length        = piece_s_len,
					start_pos     = pos,
					start_heading = heading,
					z_start       = lerp(seg.z_start, seg.z_end, frac0),
					z_end         = lerp(seg.z_start, seg.z_end, frac1),
					banking_start = lerp(seg.banking_start, seg.banking_end, frac0),
					banking_end   = lerp(seg.banking_start, seg.banking_end, frac1),
					center        = center,
					radius        = radius,
					sign          = sign,
					sweep         = sweep,
					arc_length    = radius * sweep,
				})
				heading += sign * sweep
				pos = center - left_normal(heading) * (sign * radius)
				radius += dradius
			}
		}

		s += seg.length
		seg.end_pos = pos
		seg.end_heading = heading
		ln = left_normal(heading)
		seg.end_left = pos + ln * half_w
		seg.end_right = pos - ln * half_w
	}

	tr.total_length = s
	tr.closure_error = math.sqrt(pos.x * pos.x + pos.y * pos.y)
	tr.closure_heading_error = wrap_angle(heading)
}

// destroy frees a Track.
destroy :: proc(tr: ^Track) {
	if tr == nil {
		return
	}
	allocator := tr.allocator
	delete(tr.name, allocator)
	delete(tr.category, allocator)
	delete(tr.surface_name, allocator)
	free_strip(tr.left_side, allocator)
	free_strip(tr.left_border, allocator)
	free_strip(tr.left_barrier, allocator)
	free_strip(tr.right_side, allocator)
	free_strip(tr.right_border, allocator)
	free_strip(tr.right_barrier, allocator)
	for surf in tr.surfaces {
		delete(surf.name, allocator)
		delete(surf.texture_name, allocator)
	}
	delete(tr.surfaces)
	for &seg in tr.segments {
		delete(seg.name, allocator)
		delete(seg.surface_name, allocator)
		free_strip(seg.left_side, allocator)
		free_strip(seg.left_border, allocator)
		free_strip(seg.left_barrier, allocator)
		free_strip(seg.right_side, allocator)
		free_strip(seg.right_border, allocator)
		free_strip(seg.right_barrier, allocator)
	}
	delete(tr.segments)
	delete(tr.pieces)
	free(tr, allocator)
}

@(private)
free_strip :: proc(s: Side_Strip, allocator: runtime.Allocator) {
	delete(s.surface_name, allocator)
	delete(s.style, allocator)
}

// surface returns the named surface, or DEFAULT_SURFACE (with the name set)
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
	z:             f64, // centreline elevation there, m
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
			best.z = lerp(piece.z_start, piece.z_end, frac)
			best.banking = lerp(piece.banking_start, piece.banking_end, frac)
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
		return Point_At{
			pos           = pos,
			heading       = heading,
			z             = lerp(piece.z_start, piece.z_end, frac),
			banking       = lerp(piece.banking_start, piece.banking_end, frac),
			segment_index = piece.segment_index,
		}
	}
	// s == total_length exactly (mod edge): start of lap.
	first := tr.pieces[0]
	return Point_At{
		pos           = first.start_pos + left_normal(first.start_heading) * lateral,
		heading       = first.start_heading,
		z             = first.z_start,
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
