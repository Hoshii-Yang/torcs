package assets

import "core:strings"
import "core:testing"

import "../params"
import "../track"

// Synthetic square track (100 m straights, r=50 corners, width 10)
// shared by the align tests.
@(private)
align_test_track :: proc(t: ^testing.T) -> ^track.Track {
	xml := `<params name="square"><section name="Main Track">` +
		`<attnum name="width" val="10"/>` +
		`<section name="Track Segments">` +
		`<section name="s1"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="c1"><attstr name="type" val="lft"/><attnum name="arc" val="90" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`<section name="s2"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="c2"><attstr name="type" val="lft"/><attnum name="arc" val="90" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`<section name="s3"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="c3"><attstr name="type" val="lft"/><attnum name="arc" val="90" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`<section name="s4"><attstr name="type" val="str"/><attnum name="lg" val="100"/></section>` +
		`<section name="c4"><attstr name="type" val="lft"/><attnum name="arc" val="90" unit="deg"/><attnum name="radius" val="50"/></section>` +
		`</section></section></params>`
	root, perr := params.parse(xml)
	testing.expect(t, perr == .None, "parse square xml")
	defer params.destroy(root)
	tr, err := track.load(root)
	testing.expect(t, err == .None, "load square track")
	return tr
}

// Scene whose single batch traces both track edges, shifted so the
// true offset is `truth` (scene = world - truth). z_jitter alternates
// vertex z by +/- that many metres (dz residual spread).
@(private)
align_test_scene :: proc(tr: ^track.Track, texture: string, truth: [3]f32, z_jitter: f32 = 0) -> Scene {
	scene: Scene
	batch: Scene_Batch
	batch.texture = strings.clone(texture)
	hw := tr.width / 2
	steps := int(tr.total_length / 2)
	for i in 0..<steps {
		for lat, li in ([?]f64{-hw, hw}) {
			p := track.point_at(tr, f64(i) * 2, lat)
			z := f32(p.z) - truth.z
			if z_jitter != 0 {
				z += (i + li) % 2 == 0 ? z_jitter : -z_jitter
			}
			append(&batch.vertices, Scene_Vertex{pos = {
				f32(p.pos.x) - truth.x, f32(p.pos.y) - truth.y, z}})
		}
	}
	append(&scene.batches, batch)
	scene.bounds_min = {-1000, -1000, -1000}
	scene.bounds_max = {1000, 1000, 1000}
	return scene
}

@(private)
expect_offset_near :: proc(t: ^testing.T, got, want: [3]f32, tol: f32, what: string) {
	testing.expectf(t,
		abs(got.x - want.x) <= tol && abs(got.y - want.y) <= tol && abs(got.z - want.z) <= tol,
		"%s: got %v want %v", what, got, want)
}

@(test)
test_align_layer1_analytic :: proc(t: ^testing.T) {
	tr := align_test_track(t)
	defer track.destroy(tr)
	truth := [3]f32{30, -40, 2}
	scene := align_test_scene(tr, "asphalt.png", truth)
	defer destroy_scene(&scene)
	got, frac := refine_scene_offset(&scene, tr, truth)
	expect_offset_near(t, got, truth, 1, "layer1 analytic")
	testing.expectf(t, frac > 0.9, "inlier frac %v", frac)
}

@(test)
test_align_bbox_seed_far_scene :: proc(t: ^testing.T) {
	// Scene ~700 m from the analytic frame (dirt-4): only the
	// bounding-box seeds can find it.
	tr := align_test_track(t)
	defer track.destroy(tr)
	truth := [3]f32{-120, -710, 0}
	scene := align_test_scene(tr, "road-snow01.png", truth)
	defer destroy_scene(&scene)
	got, frac := refine_scene_offset(&scene, tr, {0, 0, 0})
	expect_offset_near(t, got, truth, 2, "bbox seed")
	testing.expectf(t, frac < 0.1, "analytic frac should be ~0, got %v", frac)
}

@(test)
test_align_layer2_dirt_texture :: proc(t: ^testing.T) {
	// Driving surface textured as dirt only (dirt-5/garguree/dirt-1).
	tr := align_test_track(t)
	defer track.destroy(tr)
	truth := [3]f32{25, 60, 1}
	scene := align_test_scene(tr, "tr-dirt.png", truth)
	defer destroy_scene(&scene)
	got, frac := refine_scene_offset(&scene, tr, truth)
	expect_offset_near(t, got, truth, 1, "layer2 dirt")
	testing.expectf(t, frac > 0.9, "inlier frac %v", frac)
}

@(test)
test_align_dz_iqr_guard :: proc(t: ^testing.T) {
	// Layer-2 registration with wildly disagreeing z residuals:
	// xy still aligns, dz is rejected, analytic z kept.
	tr := align_test_track(t)
	defer track.destroy(tr)
	truth := [3]f32{25, 60, 5}
	scene := align_test_scene(tr, "newdirt.png", truth, z_jitter = 10)
	defer destroy_scene(&scene)
	analytic := [3]f32{truth.x, truth.y, 0}
	got, _ := refine_scene_offset(&scene, tr, analytic)
	testing.expectf(t, abs(got.x - truth.x) <= 1 && abs(got.y - truth.y) <= 1,
		"xy should align, got %v", got)
	testing.expectf(t, got.z == analytic.z,
		"dz should be rejected keeping analytic z, got %v", got)
}

@(test)
test_align_no_feature_symmetric_bounds :: proc(t: ^testing.T) {
	// Garage: no road-feature vertices, scene bounds symmetric
	// around the track at the analytic offset -> align n/a (-1).
	tr := align_test_track(t)
	defer track.destroy(tr)
	// Track edge bbox of the square: x in [-5,155], y in [-5,155]
	// approx; build bounds with 50 m margins at offset (0,0) using
	// the actual sample extremes refine_scene_offset will see.
	hw := tr.width / 2
	mn := [2]f32{1e9, 1e9}
	mx := [2]f32{-1e9, -1e9}
	steps := int(tr.total_length / 10)
	for i in 0..<steps {
		for lat in ([?]f64{-hw, hw}) {
			p := track.point_at(tr, f64(i) * 10, lat).pos
			mn.x = min(mn.x, f32(p.x)); mn.y = min(mn.y, f32(p.y))
			mx.x = max(mx.x, f32(p.x)); mx.y = max(mx.y, f32(p.y))
		}
	}
	scene: Scene
	batch: Scene_Batch
	batch.texture = strings.clone("flooring.png")
	append(&batch.vertices, Scene_Vertex{pos = {0, 0, 0}})
	append(&scene.batches, batch)
	scene.bounds_min = {mn.x - 50, mn.y - 50, 0}
	scene.bounds_max = {mx.x + 51, mx.y + 51, 15}
	got, frac := refine_scene_offset(&scene, tr, {0, 0, 0})
	testing.expectf(t, frac == -1, "expected align n/a (-1), got %v", frac)
	testing.expect(t, got == [3]f32{0, 0, 0}, "analytic offset kept")
	// Asymmetric bounds: not accepted, plain failure frac 0.
	scene.bounds_max.x += 200
	_, frac2 := refine_scene_offset(&scene, tr, {0, 0, 0})
	testing.expectf(t, frac2 == 0, "expected failure frac 0, got %v", frac2)
	destroy_scene(&scene)
}
