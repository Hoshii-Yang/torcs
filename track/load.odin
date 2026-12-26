package track

import "base:runtime"
import "core:math"
import "core:strings"

import "../params"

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
	cur_grade := 0.0
	grade_known := false
	cur_z_left := 0.0
	cur_z_right := 0.0
	cur_z_end_left := 0.0
	cur_z_end_right := 0.0
	cur_banking := 0.0
	cur_tangent_end := 0.0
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
		// Elevation, replicating upstream track3.cpp: grade carries over
		// from the previous segment; presence is checked with params.has
		// (grade 0 is meaningful and must not be confused with missing).
		if params.has(node, "grade") {
			cur_grade = params.get_num(node, "grade", 0)
			grade_known = true
		}
		zsl := params.get_num(node, "z start left", cur_z_left)
		zsr := params.get_num(node, "z start right", cur_z_right)
		zel := params.get_num(node, "z end left", cur_z_end_left)
		zer := params.get_num(node, "z end right", cur_z_end_right)
		has_zsl := params.has(node, "z start left")
		has_zsr := params.has(node, "z start right")
		has_zel_end := params.has(node, "z end left")
		has_zer_end := params.has(node, "z end right")

		// z_start priority: explicit "z start" > explicit left/right average
		// > carried centreline z (cur_z). The last fallback matters for the
		// first segment (or any segment without start elevation fields).
		if params.has(node, "z start") {
			seg.z_start = params.get_num(node, "z start", cur_z)
			zsl = seg.z_start
			zsr = seg.z_start
		} else if has_zsl || has_zsr {
			seg.z_start = (zsl + zsr) / 2
		} else {
			seg.z_start = cur_z
			zsl = seg.z_start
			zsr = seg.z_start
		}
		seg.z_start_left = zsl
		seg.z_start_right = zsr

		// z_end priority: explicit "z end" > grade-derived z_start+length*grade
		// > average of carried z end left/right. Without an explicit z end,
		// missing left/right fields take z_end itself so grade-encoded tracks
		// do not keep stale/zero side elevations.
		if params.has(node, "z end") {
			seg.z_end = params.get_num(node, "z end", seg.z_start)
		} else if grade_known {
			seg.z_end = seg.z_start + seg.length * cur_grade
		} else {
			seg.z_end = (zel + zer) / 2
		}
		if params.has(node, "z end") {
			zel = seg.z_end
			zer = seg.z_end
		} else {
			if !has_zel_end {
				zel = seg.z_end
			}
			if !has_zer_end {
				zer = seg.z_end
			}
		}
		seg.z_end_left = zel
		seg.z_end_right = zer
		// Banking priority: explicit "banking start/end" > cross-slope derived
		// from explicit left/right z fields (atan2(z_left-z_right, width)) >
		// carried banking. Deriving ONLY when this segment has explicit side
		// elevation fields avoids overwriting carried banking with 0 on
		// grade-encoded segments whose left/right elevations equal z_start/z_end.
		if params.has(node, "banking start") {
			seg.banking_start = params.get_num(node, "banking start", cur_banking)
		} else if has_zsl || has_zsr {
			seg.banking_start = math.atan2(seg.z_start_left - seg.z_start_right, tr.width)
		} else {
			seg.banking_start = cur_banking
		}
		if params.has(node, "banking end") {
			seg.banking_end = params.get_num(node, "banking end", seg.banking_start)
		} else if has_zel_end || has_zer_end {
			seg.banking_end = math.atan2(seg.z_end_left - seg.z_end_right, tr.width)
		} else {
			seg.banking_end = seg.banking_start
		}
		if s := params.get_str(node, "surface", ""); len(s) > 0 {
			cur_surface = s
		}
		seg.surface_name = strings.clone(cur_surface, allocator)
		seg.profil_steps_length = params.get_num(node, "profil steps length", tr.profil_steps_length)

		// Longitudinal profile (upstream track3.cpp:961-1000): default is
		// "spline". For a spline the start tangent carries the previous
		// segment's end tangent (stgtl = etgtl); explicit centre tangents win,
		// otherwise left/right variants are combined (see read_profil_tangent).
		seg.profil_spline = params.get_str(node, "profil", "spline") == "spline"
		if seg.profil_spline {
			seg.tangent_start = read_profil_tangent(node, "profil start tangent", cur_tangent_end)
			seg.tangent_end = read_profil_tangent(node, "profil end tangent", cur_tangent_end)
		} else {
			slope := seg.length > 0 ? (seg.z_end - seg.z_start) / seg.length : 0
			seg.tangent_start = slope
			seg.tangent_end = slope
		}

		seg.left_side = read_strip_or(node, "Left Side", tr.left_side, allocator)
		seg.left_border = read_strip_or(node, "Left Border", tr.left_border, allocator)
		seg.left_barrier = read_strip_or(node, "Left Barrier", tr.left_barrier, allocator)
		seg.right_side = read_strip_or(node, "Right Side", tr.right_side, allocator)
		seg.right_border = read_strip_or(node, "Right Border", tr.right_border, allocator)
		seg.right_barrier = read_strip_or(node, "Right Barrier", tr.right_barrier, allocator)

		append(&tr.segments, seg)
		cur_z = seg.z_end
		cur_z_left = seg.z_end_left
		cur_z_right = seg.z_end_right
		cur_z_end_left = zel
		cur_z_end_right = zer
		cur_banking = seg.banking_end
		cur_tangent_end = seg.tangent_end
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

// read_profil_tangent resolves one profile tangent (dz/ds ratio) in priority
// order: explicit centre value > left/right values (average when both exist;
// when only one side is given we use that side alone rather than averaging
// with `carry`, which would halve an explicit one-sided slope) > `carry`.
@(private)
read_profil_tangent :: proc(node: ^params.Node, base: string, carry: f64) -> f64 {
	if params.has(node, base) {
		return params.get_num(node, base, carry)
	}
	lk := strings.concatenate({base, " left"}, context.temp_allocator)
	rk := strings.concatenate({base, " right"}, context.temp_allocator)
	has_l := params.has(node, lk)
	has_r := params.has(node, rk)
	if has_l && has_r {
		return (params.get_num(node, lk, carry) + params.get_num(node, rk, carry)) / 2
	} else if has_l {
		return params.get_num(node, lk, carry)
	} else if has_r {
		return params.get_num(node, rk, carry)
	}
	return carry
}

// track_spline is upstream TrackSpline (trackutil.cpp:78): cubic Hermite on
// parameter t in [0, 1] with end values p0, p1 and end tangents T0 = t0*dLen,
// T1 = t1*dLen (i.e. tangent slopes already multiplied by segment length).
@(private)
track_spline :: proc(p0, p1, t0, t1, t: f64) -> f64 {
	t2 := t * t
	t3 := t * t2
	h1 := 3 * t2 - 2 * t3
	h0 := 1 - h1
	h2 := t3 - 2 * t2 + t
	h3 := t3 - t2
	return h0 * p0 + h1 * p1 + h2 * t0 + h3 * t1
}

// track_spline_dzds returns dz/ds of the segment Hermite at parameter frac:
// (dTrackSpline/dfrac) / seg.length. For a linear profile (tangent = mean
// slope) both the spline and its derivative reduce to the straight line.
@(private)
track_spline_dzds :: proc(seg: ^Segment, frac: f64) -> f64 {
	if seg.length <= 0 {
		return 0
	}
	t2 := frac * frac
	// Derivatives of h0 = 1-(3t^2-2t^3), h2 = t^3-2t^2+t, h3 = t^3-t^2.
	dh1 := 6 * frac - 6 * t2
	dh0 := -dh1
	dh2 := 3 * t2 - 4 * frac + 1
	dh3 := 3 * t2 - 2 * frac
	t1 := seg.tangent_start * seg.length
	t2_tan := seg.tangent_end * seg.length
	return (dh0 * seg.z_start + dh1 * seg.z_end + dh2 * t1 + dh3 * t2_tan) / seg.length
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
					z_start       = track_spline(seg.z_start, seg.z_end, seg.tangent_start * seg.length, seg.tangent_end * seg.length, frac0),
					z_end         = track_spline(seg.z_start, seg.z_end, seg.tangent_start * seg.length, seg.tangent_end * seg.length, frac1),
					dz_start      = track_spline_dzds(&seg, frac0),
					dz_end        = track_spline_dzds(&seg, frac1),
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
					z_start       = track_spline(seg.z_start, seg.z_end, seg.tangent_start * seg.length, seg.tangent_end * seg.length, frac0),
					z_end         = track_spline(seg.z_start, seg.z_end, seg.tangent_start * seg.length, seg.tangent_end * seg.length, frac1),
					dz_start      = track_spline_dzds(&seg, frac0),
					dz_end        = track_spline_dzds(&seg, frac1),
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
