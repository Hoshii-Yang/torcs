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
