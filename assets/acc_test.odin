package assets

import "core:testing"

@(test)
test_load_cavallo :: proc(t: ^testing.T) {
	path := #directory + "/../reference/speed-dreams-data/data/cars/models/sc-cavallo-360/sc-cavallo-360.acc"
	mesh, ok := load_acc(path)
	defer destroy_acc(&mesh)
	testing.expect(t, ok, "acc load failed")
	testing.expect(t, len(mesh.vertices) > 1000, "expected >1000 expanded vertices")
	testing.expect(t, len(mesh.vertices) % 3 == 0, "triangle soup")
	testing.expect_value(t, mesh.texture, "sc-cavallo-360.png")
	// bounds sanity: car roughly 4-5m long, <2.2m wide, <1.6m tall in some axis order
	min_v := mesh.vertices[0].pos
	max_v := mesh.vertices[0].pos
	for v in mesh.vertices {
		for a in 0..<3 {
			min_v[a] = min(min_v[a], v.pos[a])
			max_v[a] = max(max_v[a], v.pos[a])
		}
	}
	ext := [3]f32{max_v.x-min_v.x, max_v.y-min_v.y, max_v.z-min_v.z}
	testing.expect(t, ext.x > 3 && ext.x < 6, "length extent")
	testing.expect(t, ext.y > 0.5 && ext.y < 2, "height extent")
	testing.expect(t, ext.z > 1 && ext.z < 2.5, "width extent")
}
