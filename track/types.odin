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
// starts at the origin heading +x. Elevation z follows a cubic Hermite spline
// across each segment when `profil` is "spline" (using segment start/end
// tangents dz/ds, upstream TrackSpline), or a straight line when `profil` is
// "linear". Matching upstream track3.cpp sub-step semantics, the spline is
// evaluated only at piece boundaries (load.odin expand_geometry) and piece z
// is linearly interpolated within each piece (query.odin). Banking is also
// interpolated linearly.
package track

import "base:runtime"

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
	roughness:          f64, // m; SimuV2.1 data completeness, physics does not use it yet
	bump_size:          f64, // m; ditto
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
	// Left/right edge elevations at segment start/end, m.
	// Also used to derive banking when banking fields are absent.
	z_start_left:  f64,
	z_start_right: f64,
	z_end_left:    f64,
	z_end_right:   f64,
	banking_start: f64, // rad
	banking_end:   f64, // rad
	surface_name: string, // owned by Track; inherited if not specified
	profil_steps_length: f64, // m, sub-step length used for geometry
	profil_spline: bool, // true = cubic Hermite spline, false = linear profile
	tangent_start: f64, // centreline dz/ds at segment start (dimensionless slope)
	tangent_end:   f64, // centreline dz/ds at segment end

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
	// Segment spline dz/ds slopes at piece start/end (not the piece chord
	// slope). Interpolated for Query_Result/Point_At slope and road normals;
	// point elevation queries use linear interpolation between z_start/z_end.
	dz_start:      f64,
	dz_end:        f64,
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

