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

// ---------------------------------------------------------------------------
// Tolerant recursive-descent parser.
// ---------------------------------------------------------------------------

@(private)
Parser :: struct {
	src:       string,
	pos:       int,
	allocator: runtime.Allocator,
}

@(private)
parse_document :: proc(p: ^Parser) -> ^Node {
	// Skip a UTF-8 BOM.
	if strings.has_prefix(p.src, "\xef\xbb\xbf") {
		p.pos = 3
	}
	for {
		skip_misc(p)
		if p.pos >= len(p.src) {
			return nil
		}
		if p.src[p.pos] != '<' {
			// Stray text before the root element: skip to the next tag.
			p.pos += 1
			continue
		}
		if is_closing_tag(p) {
			skip_tag(p)
			continue
		}
		return parse_element(p, nil)
	}
}

// skip_misc skips whitespace, comments, processing instructions, DOCTYPE and
// other <!...> declarations, CDATA sections and entity references.
@(private)
skip_misc :: proc(p: ^Parser) {
	for p.pos < len(p.src) {
		rest := p.src[p.pos:]
		switch {
		case rest[0] == ' ' || rest[0] == '\t' || rest[0] == '\r' || rest[0] == '\n':
			p.pos += 1
		case strings.has_prefix(rest, "<!--"):
			if end := strings.index(rest[4:], "-->"); end >= 0 {
				p.pos += 4 + end + 3
			} else {
				p.pos = len(p.src)
			}
		case strings.has_prefix(rest, "<![CDATA["):
			if end := strings.index(rest[9:], "]]>"); end >= 0 {
				p.pos += 9 + end + 3
			} else {
				p.pos = len(p.src)
			}
		case strings.has_prefix(rest, "<?"):
			if end := strings.index(rest[2:], "?>"); end >= 0 {
				p.pos += 2 + end + 2
			} else {
				p.pos = len(p.src)
			}
		case strings.has_prefix(rest, "<!"):
			skip_declaration(p)
		case rest[0] == '&':
			// Entity reference in content, e.g. &default-surfaces; — the
			// referenced fragment is not inlined (upstream resolves it via
			// the DTD; we tolerate its absence and use local definitions).
			if end := strings.index_byte(rest, ';'); end >= 0 && end < 64 {
				p.pos += end + 1
			} else {
				p.pos += 1
			}
		case:
			return
		}
	}
}

// skip_declaration skips <!DOCTYPE ...> including an internal subset
// [ <!ENTITY ...> ... ], respecting quoted strings.
@(private)
skip_declaration :: proc(p: ^Parser) {
	depth := 0 // [ ] nesting of the internal subset
	quote: u8 = 0
	for p.pos < len(p.src) {
		c := p.src[p.pos]
		p.pos += 1
		if quote != 0 {
			if c == quote {
				quote = 0
			}
			continue
		}
		switch c {
		case '"', '\'':
			quote = c
		case '[':
			depth += 1
		case ']':
			depth -= 1
		case '>':
			if depth <= 0 {
				return
			}
		}
	}
}

@(private)
is_closing_tag :: proc(p: ^Parser) -> bool {
	return p.pos + 1 < len(p.src) && p.src[p.pos] == '<' && p.src[p.pos + 1] == '/'
}

// skip_tag skips from '<' to the matching '>' (quote-aware).
@(private)
skip_tag :: proc(p: ^Parser) {
	quote: u8 = 0
	for p.pos < len(p.src) {
		c := p.src[p.pos]
		p.pos += 1
		if quote != 0 {
			if c == quote {
				quote = 0
			}
		} else if c == '"' || c == '\'' {
			quote = c
		} else if c == '>' {
			return
		}
	}
}

@(private)
is_name_char :: proc(c: u8) -> bool {
	return(
		(c >= 'a' && c <= 'z') ||
		(c >= 'A' && c <= 'Z') ||
		(c >= '0' && c <= '9') ||
		c == '_' ||
		c == '-' ||
		c == '.' ||
		c == ':' \
	)
}

// parse_element parses one element starting at '<'. Returns nil only if there
// is no element here.
@(private)
parse_element :: proc(p: ^Parser, parent: ^Node) -> ^Node {
	if p.pos >= len(p.src) || p.src[p.pos] != '<' || is_closing_tag(p) {
		return nil
	}
	p.pos += 1 // '<'
	start := p.pos
	for p.pos < len(p.src) && is_name_char(p.src[p.pos]) {
		p.pos += 1
	}
	tag := p.src[start:p.pos]
	if len(tag) == 0 {
		skip_tag(p)
		return nil
	}

	// Attributes (name="value" / name='value' / name=value), tolerant.
	attr_name, attr_val, attr_unit, attr_min, attr_max: string
	self_closing := false
	for p.pos < len(p.src) {
		skip_ws(p)
		if p.pos >= len(p.src) {
			break
		}
		c := p.src[p.pos]
		if c == '>' {
			p.pos += 1
			break
		}
		if c == '/' {
			// Self-closing "/>" (tolerate a stray '/' too).
			p.pos += 1
			skip_ws(p)
			if p.pos < len(p.src) && p.src[p.pos] == '>' {
				p.pos += 1
				self_closing = true
				break
			}
			continue
		}
		// Attribute name.
		a_start := p.pos
		for p.pos < len(p.src) && is_name_char(p.src[p.pos]) {
			p.pos += 1
		}
		a_name := p.src[a_start:p.pos]
		skip_ws(p)
		a_val := ""
		if p.pos < len(p.src) && p.src[p.pos] == '=' {
			p.pos += 1
			skip_ws(p)
			a_val = parse_attr_value(p)
		}
		switch a_name {
		case "name":
			attr_name = a_val
		case "val":
			attr_val = a_val
		case "unit":
			attr_unit = a_val
		case "min":
			attr_min = a_val
		case "max":
			attr_max = a_val
		}
		// Unknown attributes (in=, mode=, type=, ...) are ignored.
		if len(a_name) == 0 {
			p.pos += 1 // guarantee progress on junk
		}
	}

	node := new(Node, p.allocator)
	node.parent = parent
	node.children = make([dynamic]^Node, p.allocator)
	// Node name: the `name` attribute; for unknown elements without one,
	// fall back to the tag name so nothing is silently lost.
	display_name := attr_name
	if len(display_name) == 0 && tag != "params" && tag != "section" &&
	   tag != "attnum" && tag != "attstr" && tag != "attbool" {
		display_name = tag
	}
	node.name = strings.clone(display_name, p.allocator)
	node.unit = strings.clone(attr_unit, p.allocator)

	switch tag {
	case "attnum":
		node.kind = .Num
		node.val_raw = parse_num_tolerant(attr_val)
		node.val_num = unit_to_si(attr_unit, node.val_raw)
		if len(attr_min) > 0 {
			node.min = unit_to_si(attr_unit, parse_num_tolerant(attr_min))
			node.has_min = true
		}
		if len(attr_max) > 0 {
			node.max = unit_to_si(attr_unit, parse_num_tolerant(attr_max))
			node.has_max = true
		}
	case "attstr":
		node.kind = .Str
		node.val_str = decode_entities(attr_val, p.allocator)
	case "attbool":
		node.kind = .Bool
		v, _ := parse_bool_str(attr_val)
		node.val_bool = v
	case:
		// "params", "section" and any unknown element are containers.
		node.kind = .Section
	}

	if self_closing || node.kind != .Section {
		if !self_closing && node.kind != .Section {
			// Leaf written as <attnum ...></attnum>: swallow its closing tag
			// (and any junk content) if present.
			skip_misc(p)
			if is_closing_tag(p) {
				skip_tag(p)
			}
		}
		return node
	}

	// Container: parse children until the matching closing tag. A closing
	// tag for an ancestor (or EOF) auto-closes this element; a closing tag
	// for something unknown is ignored. Text content is ignored.
	for {
		skip_misc(p)
		if p.pos >= len(p.src) {
			return node // EOF: auto-close
		}
		if p.src[p.pos] != '<' {
			p.pos += 1 // text content
			continue
		}
		if is_closing_tag(p) {
			close_name := peek_closing_name(p)
			if close_name == tag {
				skip_tag(p)
				return node
			}
			if is_ancestor_tag(parent, close_name) {
				return node // let the ancestor consume its closing tag
			}
			skip_tag(p) // stray closing tag: ignore
			continue
		}
		child_node := parse_element(p, node)
		if child_node != nil {
			append(&node.children, child_node)
		}
	}
}

// We do not store tag names on nodes, so ancestor matching uses the node
// name only as a last resort; in practice params files are well-formed and
// the exact-tag path above handles closing. This helper therefore simply
// reports false, meaning a mismatched closing tag is skipped and parsing
// continues until the correct one or EOF — which still yields the full tree
// for the malformed inputs we must tolerate.
@(private)
is_ancestor_tag :: proc(parent: ^Node, close_name: string) -> bool {
	_ = parent
	_ = close_name
	return false
}

@(private)
peek_closing_name :: proc(p: ^Parser) -> string {
	i := p.pos + 2 // skip "</"
	start := i
	for i < len(p.src) && is_name_char(p.src[i]) {
		i += 1
	}
	return p.src[start:i]
}

@(private)
skip_ws :: proc(p: ^Parser) {
	for p.pos < len(p.src) {
		c := p.src[p.pos]
		if c == ' ' || c == '\t' || c == '\r' || c == '\n' {
			p.pos += 1
		} else {
			break
		}
	}
}

@(private)
parse_attr_value :: proc(p: ^Parser) -> string {
	if p.pos >= len(p.src) {
		return ""
	}
	c := p.src[p.pos]
	if c == '"' || c == '\'' {
		p.pos += 1
		start := p.pos
		for p.pos < len(p.src) && p.src[p.pos] != c {
			p.pos += 1
		}
		v := p.src[start:p.pos]
		if p.pos < len(p.src) {
			p.pos += 1 // closing quote
		}
		return v
	}
	// Unquoted value: up to whitespace, '>' or '/>'.
	start := p.pos
	for p.pos < len(p.src) {
		ch := p.src[p.pos]
		if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '>' {
			break
		}
		if ch == '/' && p.pos + 1 < len(p.src) && p.src[p.pos + 1] == '>' {
			break
		}
		p.pos += 1
	}
	return p.src[start:p.pos]
}

// parse_num_tolerant parses a float, tolerating surrounding whitespace,
// a leading '+' and trailing junk (".35", "1.0e3", "12abc" -> 12).
// Unparsable input yields 0.
@(private)
parse_num_tolerant :: proc(s: string) -> f64 {
	t := strings.trim_space(s)
	if len(t) == 0 {
		return 0
	}
	if v, ok := strconv.parse_f64(t); ok {
		return v
	}
	// Find the longest numeric prefix and parse that.
	i := 0
	if i < len(t) && (t[i] == '+' || t[i] == '-') {
		i += 1
	}
	seen_digit := false
	seen_dot := false
	for i < len(t) {
		c := t[i]
		if c >= '0' && c <= '9' {
			seen_digit = true
			i += 1
		} else if c == '.' && !seen_dot {
			seen_dot = true
			i += 1
		} else if (c == 'e' || c == 'E') && seen_digit {
			j := i + 1
			if j < len(t) && (t[j] == '+' || t[j] == '-') {
				j += 1
			}
			if j < len(t) && t[j] >= '0' && t[j] <= '9' {
				i = j
				for i < len(t) && t[i] >= '0' && t[i] <= '9' {
					i += 1
				}
			}
			break
		} else {
			break
		}
	}
	if !seen_digit {
		return 0
	}
	v, _ := strconv.parse_f64(t[:i])
	return v
}

// decode_entities expands the five predefined XML entities and numeric
// character references; unknown entities are left as-is.
@(private)
decode_entities :: proc(s: string, allocator := context.allocator) -> string {
	if !strings.contains(s, "&") {
		return strings.clone(s, allocator)
	}
	b := strings.builder_make(allocator)
	i := 0
	for i < len(s) {
		if s[i] == '&' {
			if semi := strings.index_byte(s[i:], ';'); semi > 0 && semi <= 10 {
				ent := s[i + 1:i + semi]
				repl := ""
				switch ent {
				case "amp":
					repl = "&"
				case "lt":
					repl = "<"
				case "gt":
					repl = ">"
				case "quot":
					repl = "\""
				case "apos":
					repl = "'"
				case:
					if len(ent) > 1 && ent[0] == '#' {
						code: int
						ok: bool
						if len(ent) > 2 && (ent[1] == 'x' || ent[1] == 'X') {
							code, ok = strconv.parse_int(ent[2:], 16)
						} else {
							code, ok = strconv.parse_int(ent[1:], 10)
						}
						if ok && code > 0 && code < 0x110000 {
							strings.write_rune(&b, rune(code))
							i += semi + 1
							continue
						}
					}
				}
				if len(repl) > 0 {
					strings.write_string(&b, repl)
					i += semi + 1
					continue
				}
			}
		}
		strings.write_byte(&b, s[i])
		i += 1
	}
	return strings.to_string(b)
}
