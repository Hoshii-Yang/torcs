package content

import "core:os"
import "core:testing"

@(test)
test_scan_fake_tree :: proc(t: ^testing.T) {
	root :: "/tmp/torcs-odin-content-test"
	os.remove_all(root)
	defer os.remove_all(root)
	mk :: proc(path: string) { _ = os.make_directory_all(path) }
	wr :: proc(path, data: string) { _ = os.write_entire_file(path, transmute([]byte)data) }
	mk(root + "/tracks/circuit/alpha")
	wr(root + "/tracks/circuit/alpha/alpha.xml",
		`<params name="alpha"><section name="Header"><attstr name="name" val="Alpha Ring"/></section></params>`)
	wr(root + "/tracks/circuit/alpha/alpha.acc", "AC3Db")
	wr(root + "/tracks/circuit/alpha/alpha-src.ac", "AC3Db bigger source file padding padding")
	mk(root + "/tracks/road/beta")
	wr(root + "/tracks/road/beta/beta.prj.xml", `<params name="x"/>`)
	wr(root + "/tracks/road/beta/beta.xml", `<params name="beta"/>`)
	wr(root + "/tracks/road/beta/BETA.ac", "AC3Db")
	mk(root + "/cars/models/car-one")
	wr(root + "/cars/models/car-one/car-one.xml",
		`<params name="Car One"><section name="Car"><attstr name="category" val="36GP"/></section></params>`)
	wr(root + "/cars/models/car-one/car-one.acc", "AC3Db")
	mk(root + "/cars/models/no-xml")
	// fix3: template car (no own model, borrows sibling's via
	// Graphic Objects/template + Ranges/1/car, wears own skin)
	mk(root + "/cars/models/tmpl-base")
	wr(root + "/cars/models/tmpl-base/tmpl-base.xml", `<params name="Base"/>`)
	wr(root + "/cars/models/tmpl-base/tmpl-base.acc", "AC3Db")
	mk(root + "/cars/models/tmpl-skin")
	wr(root + "/cars/models/tmpl-skin/tmpl-skin.xml",
		`<params name="Skin"><section name="Graphic Objects">` +
		`<attstr name="template" val="tmpl-base"/>` +
		`<section name="Ranges"><section name="1">` +
		`<attstr name="car" val="tmpl-base.acc"/>` +
		`</section></section></section></params>`)
	wr(root + "/cars/models/tmpl-skin/tmpl-skin.png", "png")
	// fix3: .ac-only car (no .acc anywhere in its directory)
	mk(root + "/cars/models/ac-car")
	wr(root + "/cars/models/ac-car/ac-car.xml", `<params name="AC Car"/>`)
	wr(root + "/cars/models/ac-car/ac-car.ac", "AC3Db")
	wr(root + "/cars/models/ac-car/ac-car.png", "png")
	wr(root + "/cars/models/car-one/car-one.png", "png")

	cat := scan([]string{root, root}) // duplicate root must dedupe
	defer destroy(cat)
	testing.expect(t, len(cat.tracks) == 2, "two tracks")
	testing.expect(t, len(cat.cars) == 4, "four cars")
	testing.expect(t, cat.tracks[0].category == "circuit" && cat.tracks[0].name == "Alpha Ring", "track name/category")
	testing.expect(t, cat.cars[0].category == "36GP" && cat.cars[0].acc_path != "", "car category/acc")
	testing.expect(t, find_track(cat, "BETA") != nil, "case-insensitive find")
	testing.expect(t, cat.tracks[0].scene_path == root + "/tracks/circuit/alpha/alpha.acc", "scene .acc preferred over -src.ac")
	testing.expect(t, cat.tracks[1].scene_path == root + "/tracks/road/beta/BETA.ac", "scene case-insensitive match")
	testing.expect(t, find_car(cat, "Car One") != nil, "find by display name")
	testing.expect(t, find_car(cat, "nope") == nil, "missing car")
	skin := find_car(cat, "tmpl-skin")
	testing.expect(t, skin != nil &&
		skin.acc_path == root + "/cars/models/tmpl-base/tmpl-base.acc",
		"template car borrows sibling model")
	testing.expect(t, skin != nil &&
		skin.skin_path == root + "/cars/models/tmpl-skin/tmpl-skin.png",
		"template car own skin")
	ac := find_car(cat, "ac-car")
	testing.expect(t, ac != nil &&
		ac.acc_path == root + "/cars/models/ac-car/ac-car.ac",
		".ac model fallback")
	testing.expect(t, ac != nil &&
		ac.skin_path == root + "/cars/models/ac-car/ac-car.png",
		".ac car skin")
	one := find_car(cat, "car-one")
	testing.expect(t, one != nil &&
		one.skin_path == root + "/cars/models/car-one/car-one.png",
		"plain car skin")
}
