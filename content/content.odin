// Package content discovers installed Speed Dreams tracks and cars.
//
// Content roots (searched in order, first hit wins per directory name):
//   data/                                       full set, tools/fetch_content.py
//   reference/speed-dreams-data/data/           base assets (Jarama, Cavallo)
//
// Layout inside a root mirrors upstream:
//   tracks/<category>/<dir>/<dir>.xml
//   cars/models/<dir>/<dir>.xml   (+ <dir>.acc model, textures, engine wav)
//
// Display name / car category are read from the params XML header
// (Header/name for tracks, params name + Car/category for cars); a file
// that fails to parse still lists, with the directory name as fallback,
// so the sweep tool can report it instead of it silently vanishing.
package content

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strings"

import "../params"

@(private)
ROOTS_DATA := [?]string{"data", "reference/speed-dreams-data/data"}
ROOTS := ROOTS_DATA[:]

Track_Info :: struct {
	id:         string, // directory name, e.g. "corkscrew"; owned
	name:       string, // display name; owned
	category:   string, // circuit/road/speedway/dirt/...; owned
	dir:        string, // content directory; owned
	xml_path:   string, // owned
	scene_path: string, // main .acc/.ac scene file, "" if none; owned
}

Car_Info :: struct {
	id:        string, // directory name, e.g. "sc-cavallo-360"; owned
	name:      string, // display name; owned
	category:  string, // Supercars/36GP/...; owned
	dir:       string, // owned
	xml_path:  string, // owned
	acc_path:  string, // model (.acc, else .ac, else template's); "" if none; owned
	skin_path: string, // <dir>/<id>.png body skin if present, else ""; owned
}

Catalog :: struct {
	tracks:    [dynamic]Track_Info,
	cars:      [dynamic]Car_Info,
	allocator: runtime.Allocator,
}

// scan builds the catalog from the given roots (default ROOTS).
// Sorted by (category, name) for menu display.
scan :: proc(roots: []string = nil, allocator := context.allocator) -> ^Catalog {
	roots := roots
	if roots == nil { roots = ROOTS }
	cat := new(Catalog, allocator)
	cat.allocator = allocator
	cat.tracks = make([dynamic]Track_Info, allocator)
	cat.cars = make([dynamic]Car_Info, allocator)

	for root in roots {
		scan_tracks(cat, root)
		scan_cars(cat, root)
	}
	slice.sort_by(cat.tracks[:], proc(a, b: Track_Info) -> bool {
		if a.category != b.category { return a.category < b.category }
		return a.name < b.name
	})
	slice.sort_by(cat.cars[:], proc(a, b: Car_Info) -> bool {
		if a.category != b.category { return a.category < b.category }
		return a.name < b.name
	})
	return cat
}

destroy :: proc(cat: ^Catalog) {
	if cat == nil { return }
	a := cat.allocator
	for t in cat.tracks {
		delete(t.id, a); delete(t.name, a); delete(t.category, a)
		delete(t.dir, a); delete(t.xml_path, a); delete(t.scene_path, a)
	}
	for c in cat.cars {
		delete(c.id, a); delete(c.name, a); delete(c.category, a)
		delete(c.dir, a); delete(c.xml_path, a); delete(c.acc_path, a)
		delete(c.skin_path, a)
	}
	delete(cat.tracks)
	delete(cat.cars)
	free(cat, a)
}

// find_track resolves an id ("corkscrew"), display name, or xml path.
find_track :: proc(cat: ^Catalog, key: string) -> ^Track_Info {
	for &t in cat.tracks {
		if t.id == key || t.name == key || t.xml_path == key { return &t }
	}
	lower := strings.to_lower(key, context.temp_allocator)
	for &t in cat.tracks {
		if strings.to_lower(t.id, context.temp_allocator) == lower { return &t }
	}
	return nil
}

find_car :: proc(cat: ^Catalog, key: string) -> ^Car_Info {
	for &c in cat.cars {
		if c.id == key || c.name == key || c.xml_path == key { return &c }
	}
	lower := strings.to_lower(key, context.temp_allocator)
	for &c in cat.cars {
		if strings.to_lower(c.id, context.temp_allocator) == lower { return &c }
	}
	return nil
}

@(private)
list_dirs :: proc(path: string, allocator: runtime.Allocator) -> []string {
	entries, err := os.read_all_directory_by_path(path, allocator)
	if err != nil { return nil }
	defer {
		for e in entries { os.file_info_delete(e, allocator) }
		delete(entries, allocator)
	}
	names := make([dynamic]string, allocator)
	for e in entries {
		if e.type == .Directory {
			append(&names, strings.clone(e.name, allocator))
		}
	}
	slice.sort(names[:])
	return names[:]
}

@(private)
free_names :: proc(names: []string, allocator: runtime.Allocator) {
	for n in names { delete(n, allocator) }
	delete(names, allocator)
}

// pick_xml finds the params XML in a content dir: <dir>.xml preferred,
// else the first .xml that is not a .prj.xml project file.
@(private)
pick_file :: proc(dir, id, ext: string, allocator: runtime.Allocator) -> string {
	preferred := strings.concatenate({dir, "/", id, ext}, allocator)
	if os.exists(preferred) { return preferred }
	delete(preferred, allocator)
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil { return "" }
	defer {
		for e in entries { os.file_info_delete(e, allocator) }
		delete(entries, allocator)
	}
	best := ""
	for e in entries {
		if e.type != .Regular { continue }
		if !strings.has_suffix(e.name, ext) { continue }
		if strings.has_suffix(e.name, ".prj.xml") { continue }
		if best == "" || e.name < best {
			delete(best, allocator)
			best = strings.clone(e.name, allocator)
		}
	}
	if best == "" { return "" }
	defer delete(best, allocator)
	return strings.concatenate({dir, "/", best}, allocator)
}

// pick_scene finds the track's main scene file: <id>.acc preferred,
// then <id>.ac, then a case-insensitive match of either (Derby1 ships
// derby1.acc), then the largest .ac that is not a source/collision/
// shadow auxiliary (*-src, *-trk, *-msh, *-shad, *-relief).
@(private)
pick_scene :: proc(dir, id: string, allocator: runtime.Allocator) -> string {
	for ext in ([?]string{".acc", ".ac"}) {
		preferred := strings.concatenate({dir, "/", id, ext}, allocator)
		if os.exists(preferred) { return preferred }
		delete(preferred, allocator)
	}
	entries, err := os.read_all_directory_by_path(dir, allocator)
	if err != nil { return "" }
	defer {
		for e in entries { os.file_info_delete(e, allocator) }
		delete(entries, allocator)
	}
	lower_id := strings.to_lower(id, context.temp_allocator)
	best := ""
	best_size: i64 = -1
	for e in entries {
		if e.type != .Regular { continue }
		lower := strings.to_lower(e.name, context.temp_allocator)
		if lower == strings.concatenate({lower_id, ".acc"}, context.temp_allocator) ||
		   lower == strings.concatenate({lower_id, ".ac"}, context.temp_allocator) {
			return strings.concatenate({dir, "/", e.name}, allocator)
		}
		if !strings.has_suffix(lower, ".ac") { continue }
		aux := false
		for suf in ([?]string{"-src.ac", "-trk.ac", "-msh.ac", "-shad.ac", "-relief.ac",
			"-trk-src.ac", "-msh-src.ac", "-shad-src.ac", "-obj-1-src.ac"}) {
			if strings.has_suffix(lower, suf) { aux = true; break }
		}
		if aux { continue }
		if e.size > best_size {
			best_size = e.size
			best = e.name
		}
	}
	if best == "" { return "" }
	return strings.concatenate({dir, "/", best}, allocator)
}

@(private)
scan_tracks :: proc(cat: ^Catalog, root: string) {
	a := cat.allocator
	tracks_root := strings.concatenate({root, "/tracks"}, context.temp_allocator)
	categories := list_dirs(tracks_root, a)
	defer free_names(categories, a)
	for category in categories {
		if category == "categories" { continue }
		cat_dir := strings.concatenate({tracks_root, "/", category}, context.temp_allocator)
		dirs := list_dirs(cat_dir, a)
		defer free_names(dirs, a)
		for id in dirs {
			dup := false
			for t in cat.tracks { if t.id == id { dup = true; break } }
			if dup { continue }
			dir := strings.concatenate({cat_dir, "/", id}, a)
			xml := pick_file(dir, id, ".xml", a)
			if xml == "" {
				delete(dir, a)
				continue
			}
			name := strings.clone(id, a)
			if node, err := params.parse_file(xml, a); err == .None {
				if n := params.get_str(node, "Header/name", ""); n != "" {
					delete(name, a)
					name = strings.clone(n, a)
				}
				params.destroy(node, a)
			}
			append(&cat.tracks, Track_Info{
				id = strings.clone(id, a),
				name = name,
				category = strings.clone(category, a),
				dir = dir,
				xml_path = xml,
				scene_path = pick_scene(dir, id, a),
			})
		}
	}
}

// pick_car_model resolves a car's body model (fix3):
//   1. own directory: <id>.acc preferred, any .acc, then .ac
//      (preview-murasama-coffee / ref-boxer-gt3-rs-2010 ship .ac only)
//   2. template cars with no own model (mp5-fmc-drift/speedy): the
//      XML Graphic Objects/template names a sibling directory and
//      Graphic Objects/Ranges/1/car the model file inside it.
@(private)
pick_car_model :: proc(models_root, dir, id, template, range_car: string,
	allocator: runtime.Allocator) -> string {
	if p := pick_file(dir, id, ".acc", allocator); p != "" { return p }
	if p := pick_file(dir, id, ".ac", allocator); p != "" { return p }
	if template == "" || strings.contains(template, "/") ||
	   strings.contains(template, "\\") || strings.contains(template, "..") {
		return ""
	}
	sibling := strings.concatenate({models_root, "/", template}, context.temp_allocator)
	if range_car != "" && !strings.contains(range_car, "..") {
		candidate := strings.concatenate({sibling, "/", range_car}, allocator)
		if os.exists(candidate) { return candidate }
		delete(candidate, allocator)
	}
	if p := pick_file(sibling, template, ".acc", allocator); p != "" { return p }
	return pick_file(sibling, template, ".ac", allocator)
}

@(private)
scan_cars :: proc(cat: ^Catalog, root: string) {
	a := cat.allocator
	models_root := strings.concatenate({root, "/cars/models"}, context.temp_allocator)
	dirs := list_dirs(models_root, a)
	defer free_names(dirs, a)
	for id in dirs {
		dup := false
		for c in cat.cars { if c.id == id { dup = true; break } }
		if dup { continue }
		dir := strings.concatenate({models_root, "/", id}, a)
		xml := pick_file(dir, id, ".xml", a)
		if xml == "" {
			delete(dir, a)
			continue
		}
		name := strings.clone(id, a)
		category := strings.clone("misc", a)
		template := ""
		range_car := ""
		if node, err := params.parse_file(xml, a); err == .None {
			if node.name != "" {
				delete(name, a)
				name = strings.clone(node.name, a)
			}
			if c := params.get_str(node, "Car/category", ""); c != "" {
				delete(category, a)
				category = strings.clone(c, a)
			}
			// Template-car model mapping (fix3); temp copies, the
			// params tree is destroyed below.
			template = strings.clone(
				params.get_str(node, "Graphic Objects/template", ""),
				context.temp_allocator)
			range_car = strings.clone(
				params.get_str(node, "Graphic Objects/Ranges/1/car", ""),
				context.temp_allocator)
			params.destroy(node, a)
		}
		// Body skin in the car's own directory (fix3): template
		// cars borrow the template's model but wear their own
		// <id>.png; .ac cars name a generic first texture.
		skin_path := strings.concatenate({dir, "/", id, ".png"}, a)
		if !os.exists(skin_path) {
			delete(skin_path, a)
			skin_path = ""
		}
		append(&cat.cars, Car_Info{
			id = strings.clone(id, a),
			name = name,
			category = category,
			dir = dir,
			xml_path = xml,
			acc_path = pick_car_model(models_root, dir, id,
				template, range_car, a),
			skin_path = skin_path,
		})
	}
}
