package assets

import "core:testing"

@(test)
test_parse_scene_acc :: proc(t: ^testing.T) {
	// ACC style: strip (0x14), double-sided fan (0x20), multi texture
	// lines (only base kept), loc, translucent material, line surf.
	text := `AC3Db
MATERIAL "white" rgb 1 1 1 amb 1 1 1 emis 0 0 0 spec 0 0 0 shi 50 trans 0
MATERIAL "glass" rgb 0.2 0.4 0.6 amb 0 0 0 emis 0 0 0 spec 0 0 0 shi 50 trans 0.5
OBJECT world
kids 3
OBJECT poly
name "road"
texture "asphalt.png" base
texture "shadow.jpg" tiled
texture empty_texture_no_mapping skids
numvert 4
0 0 0 0 1 0
10 0 0 0 1 0
0 0 -5 0 1 0
10 0 -5 0 1 0
numsurf 1
SURF 0x14
mat 0
refs 4
0 0 0 9 9
1 1 0 9 9
2 0 1 9 9
3 1 1 9 9
kids 0
OBJECT poly
name "tree"
texture "tree.png" base
loc 100 2 -50
numvert 4
-1 0 0 0 0 1
1 0 0 0 0 1
1 3 0 0 0 1
-1 3 0 0 0 1
numsurf 2
SURF 0x20
mat 1
refs 4
0 0 0
1 1 0
2 1 1
3 0 1
SURF 0x12
mat 0
refs 2
0 0 0
1 1 0
kids 0
`
	scene, ok := parse_scene(text)
	defer destroy_scene(&scene)
	testing.expect(t, ok, "parse ok")
	testing.expect_value(t, scene.objects, 2)
	testing.expect_value(t, scene.surfaces, 3)
	testing.expect_value(t, scene.triangles, 4) // strip 2 + fan 2, line skipped
	testing.expect_value(t, len(scene.batches), 2)
	road := scene.batches[0]
	testing.expect_value(t, road.texture, "asphalt.png")
	testing.expect(t, !road.double_side && !road.blend, "road opaque single")
	testing.expect_value(t, len(road.vertices), 6)
	// world transform (x, -z, y): scene (0,0,-5) -> world (0,5,0)
	testing.expect_value(t, road.vertices[2].pos, [3]f32{0, 5, 0})
	tree := scene.batches[1]
	testing.expect_value(t, tree.texture, "tree.png")
	testing.expect(t, tree.double_side && tree.blend, "tree double+blend")
	// loc applied before transform: (-1+100, -0-(-50)... z+loc.z=-50 -> y=50, y+loc.y=2 -> z=2
	testing.expect_value(t, tree.vertices[0].pos, [3]f32{99, 50, 2})
	testing.expect_value(t, tree.vertices[0].color, [3]f32{0.2, 0.4, 0.6})
	testing.expect(t, scene.bounds_max.x >= 101, "bounds include tree")
}

@(test)
test_parse_scene_ac_legacy :: proc(t: ^testing.T) {
	// Plain AC: 3-float verts, texture without suffix, fan surf 0x10.
	text := `AC3Db
MATERIAL "" rgb 0.4 0.4 0.4 amb 0.8 0.8 0.8 emis 0.4 0.4 0.4 spec 0.5 0.5 0.5 shi 50 trans 0
OBJECT world
kids 1
OBJECT poly
name "tk"
texture "tr-asphalt.png"
numvert 3
0 1 0
10 1 0
10 1 -5
numsurf 1
SURF 0x10
mat 0
refs 3
0 0 1
1 1 1
2 1 0
kids 0
`
	scene, ok := parse_scene(text)
	defer destroy_scene(&scene)
	testing.expect(t, ok, "parse ok")
	testing.expect_value(t, scene.triangles, 1)
	testing.expect_value(t, len(scene.batches), 1)
	testing.expect_value(t, scene.batches[0].texture, "tr-asphalt.png")
	testing.expect_value(t, scene.batches[0].vertices[0].pos, [3]f32{0, 0, 1})
	testing.expect_value(t, scene.batches[0].vertices[0].color, [3]f32{0.4, 0.4, 0.4})
}

@(test)
test_parse_scene_garbage :: proc(t: ^testing.T) {
	scene, ok := parse_scene("not a model\n")
	defer destroy_scene(&scene)
	testing.expect(t, !ok, "garbage rejected")
}

// Phase 9: material amb/emis/spec/shi parsed and keyed into batches.
@(test)
test_scene_material_lighting :: proc(t: ^testing.T) {
	text := "AC3Db\n" +
		"MATERIAL \"trees\" rgb 0.50 0.50 0.50 amb 0.50 0.50 0.50 emis 0.70 0.70 0.70 spec 0.00 0.00 0.00 shi 120 trans 0\n" +
		"MATERIAL \"road\" rgb 1 1 1 amb 1 1 1 emis 0.15 0.15 0.15 spec 0.05 0.05 0.05 shi 50 trans 0\n" +
		"OBJECT world\nkids 1\nOBJECT poly\ntexture \"tree.png\" base\n" +
		"numvert 3\n0 0 0 0 1 0\n1 0 0 0 1 0\n0 0 1 0 1 0\n" +
		"numsurf 1\nSURF 0x10\nmat 0\nrefs 3\n0 0 0\n1 1 0\n2 1 1\n" +
		"OBJECT poly\ntexture \"tree.png\" base\n" +
		"numvert 3\n0 0 0 0 1 0\n1 0 0 0 1 0\n0 0 1 0 1 0\n" +
		"numsurf 1\nSURF 0x10\nmat 1\nrefs 3\n0 0 0\n1 1 0\n2 1 1\nkids 0\n"
	scene, ok := parse_scene(text)
	defer destroy_scene(&scene)
	testing.expect(t, ok, "parse ok")
	// Same texture, different materials -> two batches.
	testing.expect_value(t, len(scene.batches), 2)
	testing.expect_value(t, scene.batches[0].mat_emis, [3]f32{0.7, 0.7, 0.7})
	testing.expect_value(t, scene.batches[0].mat_shi, f32(120))
	testing.expect_value(t, scene.batches[1].mat_amb, [3]f32{1, 1, 1})
	testing.expect_value(t, scene.batches[1].mat_spec, [3]f32{0.05, 0.05, 0.05})
}
