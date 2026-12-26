package main

// Diagnostic boot logger (2026-12-26 diag APK): every line is
// open-append-write-fsync-close so the last step before a native
// crash survives. No-op until diag_init sets paths (desktop builds
// never call it). Signal handler records the fatal signal with
// async-signal-safe syscalls only, then re-raises with the default
// handler so the system tombstone still happens.

import "core:fmt"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

diag_paths: [dynamic]cstring
diag_t0: u64

diag_init :: proc(paths: []string) {
	diag_t0 = sdl.GetTicks()
	for p in paths {
		if p == "" { continue }
		// Truncate/create; keep only paths we can actually write.
		if f, err := os.open(p, {.Write, .Create, .Trunc}); err == nil {
			os.close(f)
			append(&diag_paths, strings.clone_to_cstring(p))
		}
	}
	diag_install_signal_handlers()
	diag_log("diag init ok, %d log path(s)", len(diag_paths))
	for p in diag_paths { diag_log("diag path: %s", string(p)) }
}

diag_log :: proc(format: string, args: ..any) {
	msg := fmt.tprintf(format, ..args)
	fmt.printf("[diag] %s\n", msg)
	if len(diag_paths) == 0 { return }
	line := fmt.tprintf("[%6d ms] %s\n", sdl.GetTicks() - diag_t0, msg)
	for p in diag_paths {
		if f, err := os.open(string(p), {.Write, .Append}); err == nil {
			_, _ = os.write(f, transmute([]byte)line)
			_ = os.sync(f)
			os.close(f)
		}
	}
}

