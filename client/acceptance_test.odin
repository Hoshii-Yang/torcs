package main

import "core:testing"

@(test)
test_acceptance_parse :: proc(t: ^testing.T) {
	kind, arg, ok := acceptance_parse_line("shot /tmp/a.ppm")
	testing.expect(t, ok && kind == .Shot && arg == "/tmp/a.ppm")
	kind, arg, ok = acceptance_parse_line("  set reflections=1.2 ")
	testing.expect(t, ok && kind == .Set && arg == "reflections=1.2")
	kind, _, ok = acceptance_parse_line("quit")
	testing.expect(t, ok && kind == .Quit)
	kind, arg, ok = acceptance_parse_line("time dusk")
	testing.expect(t, ok && kind == .Time && arg == "dusk")
	_, _, ok = acceptance_parse_line("# comment")
	testing.expect(t, !ok)
	_, _, ok = acceptance_parse_line("")
	testing.expect(t, !ok)
	_, _, ok = acceptance_parse_line("bogus thing")
	testing.expect(t, !ok)
	_, _, ok = acceptance_parse_line("shot")
	testing.expect(t, !ok)
}
