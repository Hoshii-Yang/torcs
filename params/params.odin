// Package params parses the Speed Dreams / TORCS "params" XML subset:
//
//	<params name="...">
//	  <section name="Main Track">
//	    <attnum name="width" unit="m" val="12.0"/>
//	    <attstr name="surface" val="ja-asphalt"/>
//	    <attbool name="..." val="true"/>
//	    <section name="Left Side"> ... </section>
//	  </section>
//	</params>
//
// Semantics mirror upstream GfParm (reference/speed-dreams-2.3.0/src/libs/tgf/params.cpp):
// numeric values are converted to SI at parse time using the `unit` attribute
// (deg -> rad, rpm -> rad/s, mm/in -> m, kPa -> Pa, % -> fraction, C -> K,
// compound units like "kg.m2", "kN/m", "deg/s" handled component-wise).
// The raw (as-written) value is kept alongside for auditing against the XML.
//
// The parser is deliberately tolerant, like the data requires: comments,
// processing instructions, DOCTYPE with an internal subset (ENTITY
// declarations), unresolved entity references in content (e.g.
// &default-surfaces;), unknown elements/attributes, mismatched or missing
// closing tags and missing values are all skipped or defaulted, never fatal.
// Only a document with no element at all is an error.
package params

import "core:os"
import "base:runtime"
import "core:strconv"
import "core:strings"

Kind :: enum {
	Section, // <params>, <section>, or any unknown container element
	Num,     // <attnum>
	Str,     // <attstr>
	Bool,    // <attbool>
}

Node :: struct {
	kind:     Kind,
	name:     string, // `name` attribute ("" if absent); owned
	val_num:  f64,    // SI-converted value (Num)
	val_raw:  f64,    // value exactly as written in the XML (Num)
	unit:     string, // `unit` attribute as written; owned, may be ""
	val_str:  string, // Str value (entity-decoded); owned
	val_bool: bool,   // Bool value
	min, max: f64,    // optional min/max attributes, SI-converted
	has_min:  bool,
	has_max:  bool,
	children: [dynamic]^Node,
	parent:   ^Node,
}

Error :: enum {
	None,
	Empty_Document, // no element found at all
	File_Error,     // could not read the file
}

// parse parses params XML from memory. The returned tree is owned by the
// caller and must be released with destroy(). All strings in the tree are
// cloned with `allocator`, so `data` may be freed afterwards.
parse :: proc(data: string, allocator := context.allocator) -> (^Node, Error) {
	p := Parser{src = data, allocator = allocator}
	root := parse_document(&p)
	if root == nil {
		return nil, .Empty_Document
	}
	return root, .None
}

// parse_file reads and parses a params XML file.
parse_file :: proc(path: string, allocator := context.allocator) -> (^Node, Error) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil {
		return nil, .File_Error
	}
	defer delete(data, allocator)
	return parse(string(data), allocator)
}

// destroy frees a tree returned by parse/parse_file.
destroy :: proc(node: ^Node, allocator := context.allocator) {
	if node == nil {
		return
	}
	for child in node.children {
		destroy(child, allocator)
	}
	delete(node.children)
	delete(node.name, allocator)
	delete(node.unit, allocator)
	delete(node.val_str, allocator)
	free(node, allocator)
}

// ---------------------------------------------------------------------------
// Queries. A path is '/'-separated child names, e.g. "Main Track/width" or
// "Engine/data points/3/Tq". The empty path refers to the node itself.
// Missing nodes, wrong kinds and unparsable values yield the caller's default
// (this is the GfParmGetNum/GetStr contract, and how missing/unknown fields
// in old TORCS files are tolerated).
// ---------------------------------------------------------------------------

// find returns the node at `path` below `root`, or nil.
find :: proc(root: ^Node, path: string) -> ^Node {
	if root == nil {
		return nil
	}
	cur := root
	rest := path
	for len(rest) > 0 {
		part: string
		if i := strings.index_byte(rest, '/'); i >= 0 {
			part = rest[:i]
			rest = rest[i + 1:]
		} else {
			part = rest
			rest = ""
		}
		if len(part) == 0 {
			continue
		}
		cur = child(cur, part)
		if cur == nil {
			return nil
		}
	}
	return cur
}

// child returns the first direct child with the given name, or nil.
child :: proc(node: ^Node, name: string) -> ^Node {
	if node == nil {
		return nil
	}
	for c in node.children {
		if c.name == name {
			return c
		}
	}
	return nil
}

// has reports whether a node exists at `path`.
has :: proc(root: ^Node, path: string) -> bool {
	return find(root, path) != nil
}

// get_section returns the section node at `path`, or nil.
get_section :: proc(root: ^Node, path: string) -> ^Node {
	n := find(root, path)
	if n != nil && n.kind == .Section {
		return n
	}
	return nil
}

// sections returns the direct child sections of `node` in document order.
// The returned slice is allocated with `allocator`; the caller deletes it
// (the nodes themselves belong to the tree).
sections :: proc(node: ^Node, allocator := context.allocator) -> []^Node {
	out := make([dynamic]^Node, allocator)
	if node != nil {
		for c in node.children {
			if c.kind == .Section {
				append(&out, c)
			}
		}
	}
	return out[:]
}

// get_num returns the SI-converted numeric value at `path`
// (deg -> rad, rpm -> rad/s, mm -> m, ...), or `default`.
get_num :: proc(root: ^Node, path: string, default: f64 = 0) -> f64 {
	n := find(root, path)
	if n != nil && n.kind == .Num {
		return n.val_num
	}
	return default
}

// get_num_raw returns the numeric value exactly as written in the XML
// (before SI unit conversion), or `default`.
get_num_raw :: proc(root: ^Node, path: string, default: f64 = 0) -> f64 {
	n := find(root, path)
	if n != nil && n.kind == .Num {
		return n.val_raw
	}
	return default
}

// get_str returns the string value at `path`, or `default`.
// Numeric/bool nodes yield `default`.
get_str :: proc(root: ^Node, path: string, default: string = "") -> string {
	n := find(root, path)
	if n != nil && n.kind == .Str {
		return n.val_str
	}
	return default
}

// get_bool returns the boolean value at `path`, or `default`.
// Accepts attbool nodes, attstr values like "yes"/"true", and attnum != 0,
// matching how the data files spell booleans in the wild.
get_bool :: proc(root: ^Node, path: string, default: bool = false) -> bool {
	n := find(root, path)
	if n == nil {
		return default
	}
	switch n.kind {
	case .Bool:
		return n.val_bool
	case .Str:
		if v, ok := parse_bool_str(n.val_str); ok {
			return v
		}
	case .Num:
		return n.val_num != 0
	case .Section:
	}
	return default
}

// unit_to_si converts `val` expressed in `unit` to SI, replicating upstream
// GfParmUnit2SI/evalUnit (params.cpp), including compound units separated by
// '.', '/' and the trailing '2' square marker (e.g. "kg.m2", "kN/m/s",
// "cm2"). Unknown units are treated as already-SI (coefficient 1).
unit_to_si :: proc(unit: string, val: f64) -> f64 {
	if len(unit) == 0 {
		return val
	}
	dest := val
	inv := false
	start := 0
	i := 0
	for i <= len(unit) {
		if i == len(unit) || unit[i] == '.' || unit[i] == '/' || unit[i] == '2' {
			comp := unit[start:i]
			dest = eval_unit(comp, dest, inv)
			if i < len(unit) && unit[i] == '2' {
				// "m2": the component applies twice (upstream behaviour).
				dest = eval_unit(comp, dest, inv)
			}
			if i < len(unit) && unit[i] == '/' {
				inv = true
			}
			start = i + 1
		}
		i += 1
	}
	return dest
}

@(private)
eval_unit :: proc(unit: string, dest_in: f64, invert: bool) -> f64 {
	dest := dest_in
	coeff: f64 = 1
	switch unit {
	case "", "m", "N", "kg", "s", "rad", "Pa", "K", "l", "litre":
		return dest
	case "deg":
		coeff = 0.017453292519943295 // pi/180 -> rad
	case "lbs", "lb":
		coeff = 0.45359237 // -> kg
	case "%", "percent":
		coeff = 0.01
	case "mm":
		coeff = 0.001 // -> m
	case "rpm", "RPM":
		coeff = 0.104719755 // -> rad/s (upstream constant)
	case "kPa":
		coeff = 1000 // -> Pa
	case "feet", "ft":
		coeff = 0.304801 // -> m (upstream constant)
	case "km":
		coeff = 1000 // -> m
	case "cm":
		coeff = 0.01 // -> m
	case "in", "inch", "inches":
		coeff = 0.0254 // -> m
	case "psi", "PSI":
		coeff = 6894.76 // -> Pa
	case "mph":
		coeff = 0.44704 // -> m/s
	case "MPa":
		coeff = 1_000_000 // -> Pa
	case "h", "hour", "hours":
		coeff = 3600 // -> s
	case "day", "days":
		coeff = 24 * 3600 // -> s
	case "slug", "slugs":
		coeff = 14.59484546 // -> kg
	case "kN":
		coeff = 1000 // -> N
	case "cc":
		coeff = 0.001 // -> l
	case "C":
		if invert {
			dest -= 273.15
		} else {
			dest += 273.15 // -> K
		}
		return dest
	case:
		return dest // unknown unit: already SI
	}
	if invert {
		dest /= coeff
	} else {
		dest *= coeff
	}
	return dest
}

@(private)
parse_bool_str :: proc(s: string) -> (bool, bool) {
	switch strings.to_lower(strings.trim_space(s), context.temp_allocator) {
	case "true", "yes", "on", "1":
		return true, true
	case "false", "no", "off", "0":
		return false, true
	}
	return false, false
}

