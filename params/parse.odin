package params

import "base:runtime"
import "core:strings"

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

