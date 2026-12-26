package track

import "core:fmt"
import "core:math"
import "core:testing"

import "../params"

// Real data in reference/; #directory makes this CWD-independent.
JARAMA_XML :: #directory + "/../reference/speed-dreams-data/data/tracks/circuit/jarama/jarama.xml"

@(private)
expect_approx :: proc(t: ^testing.T, got, want, tol: f64, what: string) {
	testing.expectf(t, math.abs(got - want) <= tol, "%s: got %v, want %v (tol %v)", what, got, want, tol)
}

@(private)
must_parse :: proc(t: ^testing.T, xml: string) -> ^params.Node {
	root, err := params.parse(xml)
	testing.expect_value(t, err, params.Error.None)
	return root
}

@(private)
destroy_params :: proc(root: ^params.Node) {
	params.destroy(root)
}

@(private)
load_jarama :: proc(t: ^testing.T) -> ^Track {
	tr, err := load_file(JARAMA_XML)
	testing.expect_value(t, err, Error.None)
	return tr
}

// 1.3: parse Jarama — segments, total length, surfaces, strips.
@(test)
test_jarama_parse :: proc(t: ^testing.T) {
	tr := load_jarama(t)
	defer destroy(tr)

	testing.expect_value(t, tr.name, "Jarama")
	expect_approx(t, tr.width, 12.0, 1e-12, "width")
	testing.expect_value(t, tr.surface_name, "ja-asphalt")
	testing.expect_value(t, len(tr.segments), 64)

	str, lft, rgt := 0, 0, 0
	for seg in tr.segments {
		switch seg.type {
		case .Straight:
			str += 1
			testing.expectf(t, seg.length > 0, "straight %s has no length", seg.name)
		case .Left:
			lft += 1
			testing.expectf(t, seg.radius > 0 && seg.arc > 0, "left %s radius/arc", seg.name)
		case .Right:
			rgt += 1
			testing.expectf(t, seg.radius > 0 && seg.arc > 0, "right %s radius/arc", seg.name)
		}
	}
	testing.expect_value(t, str, 36)
	testing.expect_value(t, lft, 12)
	testing.expect_value(t, rgt, 16)

	// Real Jarama is ~3.85 km; the XML centreline sums to 3857.3 m.
	fmt.printf("jarama: %d segments, total length %.3f m\n", len(tr.segments), tr.total_length)
	testing.expectf(
		t,
		tr.total_length > 3800 && tr.total_length < 3920,
		"total length %v outside expected range",
		tr.total_length,
	)
	expect_approx(t, tr.total_length, 3857.303, 0.01, "total length exact")

	// Surfaces table + friction lookup, incl. unknown-surface default.
	testing.expectf(t, len(tr.surfaces) >= 14, "surfaces: %d", len(tr.surfaces))
	expect_approx(t, surface(tr, "ja-asphalt").friction, 1.2, 1e-12, "ja-asphalt friction")
	expect_approx(t, surface(tr, "ja-asphalt").rolling_resistance, 0.01, 1e-12, "ja-asphalt rr")
	expect_approx(t, surface(tr, "ja-grass").friction, 0.4, 1e-12, "ja-grass friction")
	expect_approx(t, surface(tr, "no-such-surface").friction, 0.8, 1e-12, "default friction")

	// First segment ("meta", start/finish straight) with its strips.
	seg0 := tr.segments[0]
	testing.expect_value(t, seg0.name, "meta")
	testing.expect_value(t, seg0.type, Segment_Type.Straight)
	expect_approx(t, seg0.length, 10.56, 1e-9, "meta length")
	testing.expect_value(t, seg0.surface_name, "ja-asphalt-finish")
	expect_approx(t, seg0.left_side.width, 10.0, 1e-12, "meta left side width")
	testing.expect_value(t, seg0.left_side.surface_name, "ja-grass")
	testing.expect(t, seg0.left_border.present && seg0.right_barrier.present)

	// A variable-radius curve: Nuvolari, radius 434 -> end radius 501.21.
	nuv := tr.segments[2]
	testing.expect_value(t, nuv.name, "Nuvolari")
	testing.expect_value(t, nuv.type, Segment_Type.Left)
	expect_approx(t, nuv.radius, 434.0, 1e-9, "Nuvolari radius")
	expect_approx(t, nuv.end_radius, 501.2139580587274, 1e-9, "Nuvolari end radius")
	expect_approx(t, nuv.arc, 5.00294483293526 * math.PI / 180, 1e-12, "Nuvolari arc rad")

	// Banking is stored in radians (5 deg in the XML).
	found_banking := false
	for seg in tr.segments {
		if math.abs(seg.banking_start - 5 * math.PI / 180) < 1e-12 {
			found_banking = true
		}
	}
	testing.expect(t, found_banking, "expected a segment with 5deg banking")
}

// 1.4: geometry expansion closes the loop.
@(test)
test_jarama_geometry_closure :: proc(t: ^testing.T) {
	tr := load_jarama(t)
	defer destroy(tr)

	fmt.printf(
		"jarama: closure error %.6f m, heading error %.3e rad, %d pieces\n",
		tr.closure_error,
		tr.closure_heading_error,
		len(tr.pieces),
	)
	// With the upstream sub-step integration the data closes to <1 mm.
	// (Constant-radius integration would miss by ~24 m, average-radius ~38 m.)
	testing.expectf(t, tr.closure_error < 0.01, "closure error %v m", tr.closure_error)
	testing.expectf(
		t,
		math.abs(tr.closure_heading_error) < 1e-3,
		"heading closure %v rad",
		tr.closure_heading_error,
	)

	// Segments chain end-to-start, s is contiguous and monotonic.
	for i in 1 ..< len(tr.segments) {
		prev, cur := tr.segments[i - 1], tr.segments[i]
		expect_approx(t, cur.s_start, prev.s_start + prev.length, 1e-9, "s contiguity")
		dx := cur.start_pos.x - prev.end_pos.x
		dy := cur.start_pos.y - prev.end_pos.y
		testing.expectf(t, math.sqrt(dx * dx + dy * dy) < 1e-9, "segment %d chain gap", i)
	}
	// First segment starts at origin heading +x; edges are width/2 away.
	seg0 := tr.segments[0]
	expect_approx(t, seg0.start_pos.x, 0, 1e-12, "origin x")
	expect_approx(t, seg0.start_pos.y, 0, 1e-12, "origin y")
	expect_approx(t, seg0.start_left.y, 6.0, 1e-9, "left edge +6")
	expect_approx(t, seg0.start_right.y, -6.0, 1e-9, "right edge -6")
	// Elevation range sanity (Jarama climbs to ~25 m in this data).
	zmax := 0.0
	for seg in tr.segments {
		zmax = max(zmax, seg.z_start, seg.z_end)
	}
	testing.expectf(t, zmax > 20 && zmax < 30, "zmax %v", zmax)
}

// 1.5: spatial query on and off the centreline.
@(test)
test_jarama_spatial_query :: proc(t: ^testing.T) {
	tr := load_jarama(t)
	defer destroy(tr)

	// Centreline points at increasing s: offset ~0, s recovered, monotonic.
	prev_s := -1.0
	for s in ([]f64{0, 100, 500, 1000, 1500, 2000, 2500, 3000, 3500, 3800}) {
		pt := point_at(tr, s)
		q := query(tr, pt.pos.x, pt.pos.y)
		testing.expectf(t, math.abs(q.lateral) < 0.01, "s=%v lateral %v", s, q.lateral)
		testing.expectf(t, math.abs(q.s - s) < 0.5, "s=%v recovered %v", s, q.s)
		testing.expectf(t, q.s > prev_s, "s not monotonic at %v", s)
		prev_s = q.s
		// On the asphalt: friction of the segment surface (1.2 here).
		expect_approx(t, q.friction, 1.2, 1e-9, "centreline friction")
	}

	// Lateral offsets: +3 m left stays on asphalt, +20 m left is off in the
	// side/barrier strip with lower friction; sign flips on the right.
	pt := point_at(tr, 1000, 3)
	q := query(tr, pt.pos.x, pt.pos.y)
	expect_approx(t, q.lateral, 3.0, 0.05, "lateral +3")
	expect_approx(t, q.friction, 1.2, 1e-9, "lateral +3 friction")

	pt = point_at(tr, 1000, -3)
	q = query(tr, pt.pos.x, pt.pos.y)
	expect_approx(t, q.lateral, -3.0, 0.05, "lateral -3")

	pt = point_at(tr, 1000, 20)
	q = query(tr, pt.pos.x, pt.pos.y)
	expect_approx(t, q.lateral, 20.0, 0.1, "lateral +20")
	testing.expectf(t, q.friction < 1.2, "off-track friction %v should drop", q.friction)
	fmt.printf("jarama query s=1000 lat=+20: surface=%s friction=%.2f\n", q.surface_name, q.friction)

	// Query far away still returns the nearest segment, no crash.
	q = query(tr, 10000, 10000)
	testing.expect(t, q.segment_index >= 0 && q.distance > 1000)
}

// Synthetic square track: exact geometry + query expectations, and
// missing-field tolerance (no Surfaces, no strips, inherited z/banking).
@(test)
test_synthetic_square_track :: proc(t: ^testing.T) {
	xml := `
<params name="square">
  <section name="Header"><attstr name="name" val="Square"/></section>
  <section name="Main Track">
    <attnum name="width" unit="m" val="10"/>
    <attstr name="surface" val="asphalt"/>
    <section name="Track Segments">
      <section name="s1"><attstr name="type" val="str"/><attnum name="lg" unit="m" val="100"/></section>
      <section name="c1"><attstr name="type" val="lft"/><attnum name="arc" unit="deg" val="90"/><attnum name="radius" unit="m" val="50"/></section>
      <section name="s2"><attstr name="type" val="str"/><attnum name="lg" unit="m" val="100"/></section>
      <section name="c2"><attstr name="type" val="lft"/><attnum name="arc" unit="deg" val="90"/><attnum name="radius" unit="m" val="50"/></section>
      <section name="s3"><attstr name="type" val="str"/><attnum name="lg" unit="m" val="100"/></section>
      <section name="c3"><attstr name="type" val="lft"/><attnum name="arc" unit="deg" val="90"/><attnum name="radius" unit="m" val="50"/></section>
      <section name="s4"><attstr name="type" val="str"/><attnum name="lg" unit="m" val="100"/></section>
      <section name="c4"><attstr name="type" val="lft"/><attnum name="arc" unit="deg" val="90"/><attnum name="radius" unit="m" val="50"/></section>
    </section>
  </section>
</params>`
	// Parse via params directly to exercise load().
	root := must_parse(t, xml)
	defer destroy_params(root)
	tr, err := load(root)
	testing.expect_value(t, err, Error.None)
	defer destroy(tr)

	expect_approx(t, tr.total_length, 400 + 2 * math.PI * 50, 1e-9, "square length")
	testing.expectf(t, tr.closure_error < 1e-9, "square closure %v", tr.closure_error)
	// After s1+c1 we are at (150, 50) heading +y.
	seg := tr.segments[2]
	expect_approx(t, seg.start_pos.x, 150, 1e-9, "s2 start x")
	expect_approx(t, seg.start_pos.y, 50, 1e-9, "s2 start y")
	expect_approx(t, seg.start_heading, math.PI / 2, 1e-12, "s2 heading")

	// Point on first straight, 2 m left of centreline.
	q := query(tr, 40, 2)
	testing.expect_value(t, q.segment_index, 0)
	expect_approx(t, q.s, 40, 1e-9, "query s")
	expect_approx(t, q.lateral, 2, 1e-9, "query lateral")
	expect_approx(t, q.friction, 0.8, 1e-12, "undefined surface default friction")
	// Point at the centre of the first corner arc's circle offset outward:
	// centre (100,50), point at 45deg on radius 55 -> lateral -5 (right/outside
	// of a left turn), s = 100 + 50*pi/4.
	px := 100 + 55 * math.cos(-math.PI / 4)
	py := 50 + 55 * math.sin(-math.PI / 4)
	q = query(tr, px, py)
	testing.expect_value(t, q.segment_index, 1)
	expect_approx(t, q.lateral, -5, 0.01, "corner lateral")
	expect_approx(t, q.s, 100 + 50 * math.PI / 4, 0.05, "corner s")
}

@(test)
test_legacy_segments_section :: proc(t: ^testing.T) {
	// Old TORCS dirt tracks use <section name="segments"> instead of
	// "Track Segments" (dirt-2, mixed-1, ... in the full content set).
	xml := `<params name="legacy"><section name="Main Track">` +
		`<attnum name="width" val="10"/>` +
		`<section name="segments">` +
		`<section name="s1"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="t1"><attstr name="type" val="lft"/><attnum name="arc" val="180" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`<section name="s2"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="t2"><attstr name="type" val="lft"/><attnum name="arc" val="180" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`</section></section></params>`
	root, perr := params.parse(xml)
	testing.expect(t, perr == .None, "parse legacy xml")
	defer params.destroy(root)
	tr, err := load(root)
	testing.expect(t, err == .None, "legacy segments load")
	if err == .None {
		defer destroy(tr)
		testing.expect(t, len(tr.segments) == 4, "4 segments")
		testing.expect(t, tr.closure_error < 0.01, "oval closes")
	}
}

// 9.0: Graphic section environment (sun/ambient/diffuse/background).
@(test)
test_environment_parse :: proc(t: ^testing.T) {
	tr := load_jarama(t)
	defer destroy(tr)
	// Jarama.xml Graphic: bg 0.5/0.5/0.55, amb 0.2, diffuse 1,
	// specular 0.1, light position 4400/-9000/3000.
	expect_approx(t, tr.env.background.z, 0.55, 1e-12, "bg B")
	expect_approx(t, tr.env.ambient.x, 0.2, 1e-12, "ambient R")
	expect_approx(t, tr.env.diffuse.y, 1, 1e-12, "diffuse G")
	expect_approx(t, tr.env.specular.x, 0.1, 1e-12, "specular R")
	testing.expect(t, tr.env.has_light, "jarama has light position")
	expect_approx(t, tr.env.light_pos.x, 4400, 1e-9, "light x")
	expect_approx(t, tr.env.light_pos.y, -9000, 1e-9, "light y")
	expect_approx(t, tr.env.light_pos.z, 3000, 1e-9, "light z")

	// No Graphic section: defaults, no light.
	xml := `<params name="bare"><section name="Main Track">` +
		`<section name="Track Segments">` +
		`<section name="s1"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="t1"><attstr name="type" val="lft"/><attnum name="arc" val="180" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`<section name="s2"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="t2"><attstr name="type" val="lft"/><attnum name="arc" val="180" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`</section></section></params>`
	root := must_parse(t, xml)
	defer destroy_params(root)
	tr2, err := load(root)
	testing.expect_value(t, err, Error.None)
	defer destroy(tr2)
	testing.expect(t, !tr2.env.has_light, "bare track has no light")
	expect_approx(t, tr2.env.ambient.x, DEFAULT_ENVIRONMENT.ambient.x, 1e-12, "default ambient")
}

@(private)
check_track_elevation :: proc(
	t: ^testing.T,
	path: string,
	want_span, span_tol: f64,
) {
	tr, err := load_file(path)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	defer destroy(tr)

	zmin := max(f64)
	zmax := min(f64)
	for seg in tr.segments {
		zmin = min(zmin, seg.z_start, seg.z_end, seg.z_start_left, seg.z_start_right, seg.z_end_left, seg.z_end_right)
		zmax = max(zmax, seg.z_start, seg.z_end, seg.z_start_left, seg.z_start_right, seg.z_end_left, seg.z_end_right)
	}
	span := zmax - zmin
	fmt.printf("%s: zmin=%.4f zmax=%.4f span=%.4f last_z_end=%.4f\n", tr.name, zmin, zmax, span, tr.segments[len(tr.segments) - 1].z_end)
	expect_approx(t, span, want_span, span_tol, "z span")
}

@(test)
test_grade_elevation_aalborg :: proc(t: ^testing.T) {
	path :: #directory + "/../data/tracks/circuit/aalborg/aalborg.xml"
	tr, err := load_file(path)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	defer destroy(tr)

	zmin := max(f64)
	zmax := min(f64)
	for seg in tr.segments {
		zmin = min(zmin, seg.z_start, seg.z_end)
		zmax = max(zmax, seg.z_start, seg.z_end)
	}
	span := zmax - zmin
	fmt.printf("aalborg: zmin=%.4f zmax=%.4f span=%.4f last_z_end=%.4f\n", zmin, zmax, span, tr.segments[len(tr.segments) - 1].z_end)
	expect_approx(t, span, 11.52, 0.05, "aalborg z span")
	expect_approx(t, tr.segments[len(tr.segments) - 1].z_end, 0, 0.05, "aalborg last z_end")
}

@(test)
test_grade_elevation_corkscrew :: proc(t: ^testing.T) {
	path :: #directory + "/../data/tracks/circuit/corkscrew/corkscrew.xml"
	check_track_elevation(t, path, 48.74, 0.1)
}

@(test)
test_elevation_spa :: proc(t: ^testing.T) {
	path :: #directory + "/../data/tracks/circuit/ardennen-spa/ardennen-spa.xml"
	tr, err := load_file(path)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	defer destroy(tr)

	zmin := max(f64)
	zmax := min(f64)
	for seg in tr.segments {
		zmin = min(zmin, seg.z_start, seg.z_end)
		zmax = max(zmax, seg.z_start, seg.z_end)
	}
	span := zmax - zmin
	fmt.printf("spa: zmin=%.4f zmax=%.4f span=%.4f first_z_start=%.4f\n", zmin, zmax, span, tr.segments[0].z_start)
	expect_approx(t, span, 103, 0.01, "spa z span")
	expect_approx(t, tr.segments[0].z_start, 50.82, 0.01, "spa first z_start")
}

// Profil spline elevation: Aalborg segment 0 ("10") has lg=120, z start=0,
// grade=-3% (z_end=-3.6), profil="spline", profil end tangent=-4% (-0.04),
// no start tangent -> carried initial cur_tangent_end = 0.
@(test)
test_profil_spline_aalborg :: proc(t: ^testing.T) {
	path :: #directory + "/../data/tracks/circuit/aalborg/aalborg.xml"
	tr, err := load_file(path)
	testing.expect_value(t, err, Error.None)
	if err != .None {
		return
	}
	defer destroy(tr)

	seg0 := tr.segments[0]
	testing.expect(t, seg0.profil_spline, "aalborg seg 10 profil spline")
	expect_approx(t, seg0.tangent_start, 0, 1e-12, "seg10 tangent_start")
	expect_approx(t, seg0.tangent_end, -0.04, 1e-12, "seg10 tangent_end")
	expect_approx(t, seg0.z_start, 0, 1e-12, "seg10 z_start")
	expect_approx(t, seg0.z_end, -3.6, 1e-12, "seg10 z_end")

	// New semantics: spline is evaluated at piece boundaries and lerped inside
	// a piece. steps = int(120/9)+1 = 14 -> piece_s_len = 120/14, so s=60 lands
	// on the boundary between piece 6 (end) and piece 7 (start). point_at picks
	// the earlier piece 6 (frac ~ 1) and query returns either piece's shared
	// endpoint, both of which equal lerp(z_start, z_end, frac) = piece.z_end.
	// That piece.z_end is the segment Hermite at t = 7/14 = 0.5:
	// t2=0.25, t3=0.125 -> h1=0.5, h0=0.5, h2=0.125, h3=-0.125;
	// T1 = 0*120 = 0, T2 = -0.04*120 = -4.8 ->
	// z = 0.5*0 + 0.5*(-3.6) + 0.125*0 + (-0.125)*(-4.8) = -1.8 + 0.6 = -1.2.
	linear_mid := seg0.z_start + (seg0.z_end - seg0.z_start) * 0.5 // -1.8
	expect_approx(t, linear_mid, -1.8, 1e-12, "linear midpoint")

	s_mid := seg0.s_start + seg0.length * 0.5
	pa := point_at(tr, s_mid)
	expect_approx(t, pa.z, -1.2, 1e-6, "point_at boundary midpoint z")
	testing.expectf(t, math.abs(pa.z - linear_mid) > 0.5, "spline mid %v should differ from linear %v", pa.z, linear_mid)

	q := query(tr, pa.pos.x, pa.pos.y)
	expect_approx(t, q.z, -1.2, 1e-6, "query boundary midpoint z")

	// Inside piece 7 (s from 60 to 120/14*8, local frac 0.5 at s=60+30/7):
	// elevation is the linear midpoint of the piece's spline endpoints, not
	// the segment Hermite value at t = 0.5625.
	piece7 := tr.pieces[7]
	p7_mid := piece7.s_start + piece7.length * 0.5
	expected_p7_mid := lerp(piece7.z_start, piece7.z_end, 0.5)
	expect_approx(t, point_at(tr, p7_mid).z, expected_p7_mid, 1e-9, "piece7 interior lerp (point_at)")
	q7 := query(tr, point_at(tr, p7_mid).pos.x, point_at(tr, p7_mid).pos.y)
	expect_approx(t, q7.z, expected_p7_mid, 1e-6, "piece7 interior lerp (query)")

	// Piece endpoint slopes equal the segment Hermite derivative dz/ds.
	// At t=0.5: dz/dfrac = (6t-6t^2)(p1-p0) + (3t^2-4t+1)T1 + (3t^2-2t)T2
	// = 1.5*(-3.6) + 0*0 + (-0.25)*(-4.8) = -5.4 + 1.2 = -4.2 -> /120 = -0.035.
	found_mid_piece := false
	for piece in tr.pieces {
		if math.abs(piece.s_start + piece.length - s_mid) < 1e-9 {
			expect_approx(t, piece.dz_end, -0.035, 1e-9, "midpiece end slope")
		}
		if math.abs(piece.s_start - s_mid) < 1e-9 {
			found_mid_piece = true
			expect_approx(t, piece.z_start, -1.2, 1e-9, "midpiece z_start")
			expect_approx(t, piece.dz_start, -0.035, 1e-9, "midpiece start slope")
		}
	}
	testing.expect(t, found_mid_piece, "s=60 is a piece start")
}

// Linear profile reduces to linear z; explicit centre tangents beat left/right
// variants, which average (or use the single present side) over carry.
@(test)
test_profil_linear_and_tangents :: proc(t: ^testing.T) {
	xml := `<params name="profil"><section name="Main Track">` +
		`<attnum name="width" val="10"/>` +
		`<section name="Track Segments">` +
		`<section name="s1"><attstr name="type" val="str"/><attnum name="lg" val="100"/>` +
		`<attnum name="z start" val="10"/><attnum name="grade" unit="%" val="10"/>` +
		`<attstr name="profil" val="linear"/></section>` +
		`<section name="s2"><attstr name="type" val="str"/><attnum name="lg" val="100"/>` +
		`<attstr name="profil" val="spline"/>` +
		`<attnum name="profil start tangent left" unit="%" val="-10"/>` +
		`<attnum name="profil start tangent right" unit="%" val="-30"/></section>` +
		`<section name="s3"><attstr name="type" val="str"/><attnum name="lg" val="100"/>` +
		`<attstr name="profil" val="spline"/>` +
		`<attnum name="profil start tangent" unit="%" val="5"/>` +
		`<attnum name="profil start tangent left" unit="%" val="-20"/>` +
		`<attnum name="profil end tangent right" unit="%" val="-8"/></section>` +
		`</section></section></params>`
	root := must_parse(t, xml)
	defer destroy_params(root)
	tr, err := load(root)
	testing.expect_value(t, err, Error.None)
	defer destroy(tr)

	s1 := tr.segments[0]
	testing.expect(t, !s1.profil_spline, "s1 linear")
	expect_approx(t, s1.z_end, 20, 1e-12, "s1 z_end")
	expect_approx(t, s1.tangent_start, 0.1, 1e-12, "s1 tangent_start")
	expect_approx(t, s1.tangent_end, 0.1, 1e-12, "s1 tangent_end")
	expect_approx(t, point_at(tr, 50).z, 15, 1e-9, "linear midpoint = lerp")
	expect_approx(t, query(tr, 50, 0).z, 15, 1e-9, "linear query midpoint = lerp")

	// s2 spline: start tangent averages left/right (-0.1 + -0.3)/2 = -0.2;
	// end tangent missing -> carried previous end tangent (s1: 0.1).
	s2 := tr.segments[1]
	testing.expect(t, s2.profil_spline, "s2 spline")
	expect_approx(t, s2.tangent_start, -0.2, 1e-12, "s2 avg lr start tangent")
	expect_approx(t, s2.tangent_end, 0.1, 1e-12, "s2 carried end tangent")

	// s3: explicit centre start tangent (0.05) overrides left variant (-0.2);
	// missing left of end tangent -> single present right value (-0.08).
	s3 := tr.segments[2]
	expect_approx(t, s3.tangent_start, 0.05, 1e-12, "s3 explicit centre start")
	expect_approx(t, s3.tangent_end, -0.08, 1e-12, "s3 single right end")
}

@(test)
test_banking_lateral_z_and_slope :: proc(t: ^testing.T) {
	// b1: explicit banking 10 deg, linear grade 5%.
	// b2: banking omitted, derived from explicit left/right z difference
	// (z left - z right = 0.8 m over width 10 m -> tan(b) = 0.08).
	// b3: grade segment without side z fields or banking -> carries b2 banking.
	xml := `<params name="banked"><section name="Main Track">` +
		`<attnum name="width" val="10"/>` +
		`<section name="Track Segments">` +
		`<section name="b1"><attstr name="type" val="str"/><attnum name="lg" val="100"/>` +
		`<attnum name="grade" unit="%" val="5"/><attnum name="banking start" unit="deg" val="10"/>` +
		`<attnum name="banking end" unit="deg" val="10"/><attstr name="profil" val="linear"/></section>` +
		`<section name="b2"><attstr name="type" val="str"/><attnum name="lg" val="100"/>` +
		`<attnum name="z start left" val="5.4"/><attnum name="z start right" val="4.6"/>` +
		`<attnum name="z end left" val="5.4"/><attnum name="z end right" val="4.6"/>` +
		`<attstr name="profil" val="linear"/></section>` +
		`<section name="b3"><attstr name="type" val="str"/><attnum name="lg" val="100"/>` +
		`<attnum name="grade" unit="%" val="5"/><attstr name="profil" val="linear"/></section>` +
		`</section></section></params>`
	root := must_parse(t, xml)
	defer destroy_params(root)
	tr, err := load(root)
	testing.expect_value(t, err, Error.None)
	defer destroy(tr)

	tan10 := math.tan(10 * math.PI / 180)
	expect_approx(t, tr.segments[2].banking_start, math.atan2(0.8, 10), 1e-12, "b3 carried derived banking")

	for s in ([]f64{25, 75}) {
		pl := point_at(tr, s, 2)
		pr := point_at(tr, s, -2)
		expect_approx(t, pl.z - pr.z, tan10 * 4, 1e-9, "point_at left-right z diff")

		ql := query(tr, pl.pos.x, pl.pos.y)
		qr := query(tr, pr.pos.x, pr.pos.y)
		fmt.printf("banked s=%v: point_at dz=%.15f, query dz=%.15f, expected=%.15f\n", s, pl.z - pr.z, ql.z - qr.z, tan10 * 4)
		expect_approx(t, ql.z - qr.z, tan10 * 4, 1e-9, "query left-right z diff")
		expect_approx(t, pl.slope, 0.05, 1e-12, "point_at slope")
		expect_approx(t, ql.slope, 0.05, 1e-12, "query slope")
	}

	// Derived banking on b2: tan(b) = 0.08 -> left-right diff at +/-2 m is 0.32.
	pl2 := point_at(tr, 150, 2)
	pr2 := point_at(tr, 150, -2)
	expect_approx(t, pl2.z - pr2.z, 0.08 * 4, 1e-9, "derived banking point_at diff")
	ql2 := query(tr, pl2.pos.x, pl2.pos.y)
	qr2 := query(tr, pr2.pos.x, pr2.pos.y)
	expect_approx(t, ql2.z - qr2.z, 0.08 * 4, 1e-9, "derived banking query diff")
}
