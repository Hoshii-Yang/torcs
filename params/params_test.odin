package params

import "core:math"
import "core:testing"

// Real data lives in reference/ (not part of the repo). #directory is this
// package's directory, so the path works regardless of the test runner's CWD.
JARAMA_XML :: #directory + "/../reference/speed-dreams-data/data/tracks/circuit/jarama/jarama.xml"
CAVALLO_XML :: #directory + "/../reference/speed-dreams-data/data/cars/models/sc-cavallo-360/sc-cavallo-360.xml"

@(private)
expect_approx :: proc(t: ^testing.T, got, want, tol: f64, what: string) {
	testing.expectf(t, math.abs(got - want) <= tol, "%s: got %v, want %v (tol %v)", what, got, want, tol)
}

@(test)
test_parse_basic_subset :: proc(t: ^testing.T) {
	root, err := parse(`
<?xml version="1.0" encoding="UTF-8"?>
<!-- a comment -->
<!DOCTYPE params SYSTEM "params.dtd" [
<!ENTITY default-surfaces SYSTEM "surfaces.xml">
]>
<params name="demo" type="param">
  <section name="Main Track">
    <attnum name="width" unit="m" val="12.0"/>
    <attstr name="surface" val="asphalt"/>
    <attbool name="closed" val="true"/>
    <section name="Left Side">
      <attnum name="width" unit="m" val="4.0"/>
    </section>
  </section>
</params>`)
	testing.expect_value(t, err, Error.None)
	defer destroy(root)
	testing.expect_value(t, root.name, "demo")
	expect_approx(t, get_num(root, "Main Track/width", -1), 12.0, 1e-12, "width")
	expect_approx(t, get_num(root, "Main Track/Left Side/width", -1), 4.0, 1e-12, "left width")
	testing.expect_value(t, get_str(root, "Main Track/surface", "?"), "asphalt")
	testing.expect_value(t, get_bool(root, "Main Track/closed", false), true)
	testing.expect(t, get_section(root, "Main Track") != nil)
	testing.expect(t, get_section(root, "Main Track/width") == nil) // leaf, not section
	kids := sections(get_section(root, "Main Track"))
	defer delete(kids)
	testing.expect_value(t, len(kids), 1)
	testing.expect_value(t, kids[0].name, "Left Side")
}

@(test)
test_defaults_and_unknown_fields :: proc(t: ^testing.T) {
	// Old TORCS-style file: unknown elements/attributes, missing values,
	// entity reference in content, unquoted/single-quoted attributes.
	root, err := parse(`
<params name="old">
  <section name="Car" unknown-attr="x">
    &some-entity;
    <attnum name="mass" unit="kg" val="1000"/>
    <attnum name="no value"/>
    <attstr name='category' val='test &amp; tune'/>
    <attbool name="flag" val="yes"/>
    <weird-element name="mystery"><attnum name="deep" val="42"/></weird-element>
  </section>
</params>`)
	testing.expect_value(t, err, Error.None)
	defer destroy(root)
	expect_approx(t, get_num(root, "Car/mass", -1), 1000, 1e-12, "mass")
	// Missing path / wrong kind -> caller default (1.2).
	expect_approx(t, get_num(root, "Car/does not exist", 7.5), 7.5, 0, "missing num default")
	expect_approx(t, get_num(root, "Nope/nope", 7.5), 7.5, 0, "missing section default")
	testing.expect_value(t, get_str(root, "Car/mass", "dflt"), "dflt")
	testing.expect_value(t, get_str(root, "Car/category", "?"), "test & tune") // entity decoded
	testing.expect_value(t, get_bool(root, "Car/flag", false), true)
	testing.expect_value(t, get_bool(root, "Car/missing", true), true)
	// Unknown element is preserved as a container, not dropped or fatal.
	expect_approx(t, get_num(root, "Car/mystery/deep", -1), 42, 1e-12, "unknown element child")
	// attnum without val parses as 0 rather than crashing.
	expect_approx(t, get_num(root, "Car/no value", -1), 0, 0, "missing val")
	testing.expect(t, has(root, "Car/mass"))
	testing.expect(t, !has(root, "Car/absent"))
}

@(test)
test_unit_conversion_si :: proc(t: ^testing.T) {
	// Upstream GfParmUnit2SI semantics.
	expect_approx(t, unit_to_si("deg", 180), math.PI, 1e-12, "deg->rad")
	expect_approx(t, unit_to_si("rpm", 9000), 9000 * 0.104719755, 1e-9, "rpm->rad/s")
	expect_approx(t, unit_to_si("mm", 225), 0.225, 1e-12, "mm->m")
	expect_approx(t, unit_to_si("in", 19), 0.4826, 1e-12, "in->m")
	expect_approx(t, unit_to_si("kPa", 18000), 18_000_000, 1e-6, "kPa->Pa")
	expect_approx(t, unit_to_si("%", 35), 0.35, 1e-12, "%->fraction")
	expect_approx(t, unit_to_si("C", 80), 353.15, 1e-9, "C->K")
	expect_approx(t, unit_to_si("kg.m2", 0.1423), 0.1423, 1e-12, "kg.m2 unchanged")
	expect_approx(t, unit_to_si("kN/m", 67), 67000, 1e-9, "kN/m->N/m")
	expect_approx(t, unit_to_si("kN/m/s", 7), 7000, 1e-9, "kN/m/s")
	expect_approx(t, unit_to_si("cm2", 49.13), 0.004913, 1e-12, "cm2->m2")
	expect_approx(t, unit_to_si("deg/s", 120), 120 * math.PI / 180, 1e-12, "deg/s->rad/s")
	expect_approx(t, unit_to_si("m2", 1.95), 1.95, 1e-12, "m2 unchanged")
	expect_approx(t, unit_to_si("furlong", 3), 3, 0, "unknown unit = SI")
	expect_approx(t, unit_to_si("", 3), 3, 0, "no unit = SI")
}

@(test)
test_malformed_input_never_crashes :: proc(t: ^testing.T) {
	inputs := []string{
		"",
		"   \n\t ",
		"not xml at all",
		"<params><section name=\"A\"><attnum name=\"x\" val=\"1\"/>", // unclosed
		"<params></wrong></params>",
		"<params><section name=A><attnum name=x val=.5/></section></params>",
		"<!-- only a comment -->",
		"<params name=\"x\"><attnum name=\"y\" val=\"12abc\"/></params>",
		"\xef\xbb\xbf<params name=\"bom\"/>",
	}
	for input in inputs {
		root, err := parse(input)
		if err == .None {
			destroy(root)
		}
	}
	// Spot-check the recoverable ones.
	root, err := parse("<params><section name=A><attnum name=x val=.5/></section></params>")
	testing.expect_value(t, err, Error.None)
	defer destroy(root)
	expect_approx(t, get_num(root, "A/x", -1), 0.5, 1e-12, "unquoted .5")
}

@(test)
test_parse_real_jarama :: proc(t: ^testing.T) {
	root, err := parse_file(JARAMA_XML)
	testing.expect_value(t, err, Error.None)
	defer destroy(root)
	testing.expect_value(t, root.name, "jarama")
	testing.expect_value(t, get_str(root, "Header/name", "?"), "Jarama")
	expect_approx(t, get_num(root, "Main Track/width", -1), 12.0, 1e-12, "jarama width")
	testing.expect_value(t, get_str(root, "Main Track/surface", "?"), "ja-asphalt")
	// &default-surfaces; entity is skipped; locally defined surfaces parse.
	surfs := sections(get_section(root, "Surfaces"))
	defer delete(surfs)
	testing.expectf(t, len(surfs) >= 14, "expected >=14 local surfaces, got %d", len(surfs))
	expect_approx(t, get_num(root, "Surfaces/ja-asphalt/friction", -1), 1.2, 1e-12, "asphalt friction")
	segs := sections(get_section(root, "Main Track/Track Segments"))
	defer delete(segs)
	testing.expect_value(t, len(segs), 64)
	testing.expect_value(t, get_str(segs[0], "type", "?"), "str")
}

@(test)
test_parse_real_cavallo :: proc(t: ^testing.T) {
	root, err := parse_file(CAVALLO_XML)
	testing.expect_value(t, err, Error.None)
	defer destroy(root)
	testing.expect_value(t, root.name, "Cavallo 360")
	expect_approx(t, get_num(root, "Car/mass", -1), 1360.0, 1e-9, "mass kg")
	// revs maxi is 9000 rpm in the XML; get_num gives rad/s, raw gives 9000.
	expect_approx(t, get_num_raw(root, "Engine/revs maxi", -1), 9000, 1e-9, "revs maxi raw rpm")
	expect_approx(t, get_num(root, "Engine/revs maxi", -1), 9000 * 0.104719755, 1e-6, "revs maxi rad/s")
	pts := sections(get_section(root, "Engine/data points"))
	defer delete(pts)
	testing.expect_value(t, len(pts), 11)
	testing.expect_value(t, get_str(root, "Drivetrain/type", "?"), "RWD")
	// attstr boolean spelling used by the data ("true"/"false" as attstr).
	testing.expect_value(t, get_bool(root, "Engine/turbo", true), false)
}
