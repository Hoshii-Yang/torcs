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

// fix3: plain .ac vertices have no normals (3 fields); zero normals
// must be replaced by the face normal, authored normals kept.
@(test)
test_parse_ac_zero_normals :: proc(t: ^testing.T) {
	text := "AC3Db\n" +
		"OBJECT poly\n" +
		"texture \"generic.png\"\n" +
		"numvert 3\n" +
		"0 0 0\n" +
		"1 0 0\n" +
		"0 1 0\n" +
		"numsurf 1\n" +
		"SURF 0X0\n" +
		"mat 0\n" +
		"refs 3\n" +
		"0 0 0\n" +
		"1 1 0\n" +
		"2 0 1\n"
	mesh, ok := parse_acc(text)
	defer destroy_acc(&mesh)
	testing.expect(t, ok, "ac parse failed")
	testing.expect_value(t, len(mesh.vertices), 3)
	for v in mesh.vertices {
		testing.expect_value(t, v.normal, [3]f32{0, 0, 1})
	}
	testing.expect_value(t, mesh.texture, "generic.png")
}

@(test)
test_parse_acc_authored_normals_kept :: proc(t: ^testing.T) {
	// Mixed: vertex 0 authored (0,0,-1), 1/2 zero -> face normal.
	// Strip winding (flags low nibble 4) with 3 refs = one tri.
	text := "AC3Db\n" +
		"OBJECT poly\n" +
		"numvert 3\n" +
		"0 0 0 0 0 -1\n" +
		"0 1 0 0 0 0\n" +
		"1 0 0 0 0 0\n" +
		"numsurf 1\n" +
		"SURF 0x24\n" +
		"mat 0\n" +
		"refs 3\n" +
		"0 0 0\n" +
		"1 0 1\n" +
		"2 1 0\n"
	mesh, ok := parse_acc(text)
	defer destroy_acc(&mesh)
	testing.expect(t, ok, "acc parse failed")
	testing.expect_value(t, len(mesh.vertices), 3)
	testing.expect_value(t, mesh.vertices[0].normal, [3]f32{0, 0, -1})
	// face (0,0,0)->(0,1,0)->(1,0,0): cross = (0,0,-1)
	testing.expect_value(t, mesh.vertices[1].normal, [3]f32{0, 0, -1})
	testing.expect_value(t, mesh.vertices[2].normal, [3]f32{0, 0, -1})
}
