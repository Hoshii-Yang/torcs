package params

import "core:strconv"
import "core:strings"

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
