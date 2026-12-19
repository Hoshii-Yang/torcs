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
	mk(root + "/tracks/road/beta")
	wr(root + "/tracks/road/beta/beta.prj.xml", `<params name="x"/>`)
	wr(root + "/tracks/road/beta/beta.xml", `<params name="beta"/>`)
	mk(root + "/cars/models/car-one")
	wr(root + "/cars/models/car-one/car-one.xml",
		`<params name="Car One"><section name="Car"><attstr name="category" val="36GP"/></section></params>`)
	wr(root + "/cars/models/car-one/car-one.acc", "AC3Db")
	mk(root + "/cars/models/no-xml")

	cat := scan([]string{root, root}) // duplicate root must dedupe
	defer destroy(cat)
	testing.expect(t, len(cat.tracks) == 2, "two tracks")
	testing.expect(t, len(cat.cars) == 1, "one car")
	testing.expect(t, cat.tracks[0].category == "circuit" && cat.tracks[0].name == "Alpha Ring", "track name/category")
	testing.expect(t, cat.cars[0].category == "36GP" && cat.cars[0].acc_path != "", "car category/acc")
	testing.expect(t, find_track(cat, "BETA") != nil, "case-insensitive find")
	testing.expect(t, find_car(cat, "Car One") != nil, "find by display name")
	testing.expect(t, find_car(cat, "nope") == nil, "missing car")
}
