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
