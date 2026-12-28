package main

// CONTENT DOWNLOAD (settings row 16): fetch the full content set
// (74 tracks + 92 cars from the Speed Dreams assets index, 75/93 with
// the bundled base pair; ~3.4 GB) so the shipped small package does not
// carry data/. The work is done by tools/fetch_content.py (same script
// package.sh ships) spawned as a child process: Range-resume via .part
// files, sha256 verified before extraction, .fetched markers skip
// installed entries. This file owns the child handle and polls the
// script's atomic JSON progress file (data/.download-progress.json)
// once per frame; menu.odin renders percent/speed/ETA + progress bar
// from the state below in all three menu themes. On success main.odin
// rescans the catalog so new tracks/cars are usable immediately,
// no restart. Keyboard/gamepad/touch/mouse all reach it through the
// settings row (Enter / Left / Right / tap selected row).

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

CONTENT_PROGRESS_PATH :: "data/.download-progress.json"
CONTENT_FETCH_SCRIPT :: "tools/fetch_content.py"

Content_Download_State :: enum { Idle, Running, Done, Failed }

content_dl: struct {
	state:          Content_Download_State,
	percent:        f32, // 0..100, fraction of set present on disk
	done_bytes:     i64,
	total_bytes:    i64,
	done_items:     int,
	total_items:    int,
	speed_bps:      i64,
	eta_s:          i64, // -1 = unknown
	failed:         int,
	current:        string, // owned, e.g. "tracks:nordschleife"
	message:        string, // owned
	catalog_tracks: int,
	catalog_cars:   int,
	child:          os.Process,
	proc_running:   bool,
	last_poll:      time.Tick,
	demo:           bool, // --content-download-demo: static shot state
}

content_dl_set_catalog :: proc(tracks, cars: int) {
	content_dl.catalog_tracks = tracks
	content_dl.catalog_cars = cars
}

// Full set installed (74+92 fetched + base Jarama/Cavallo = 75/93).
content_dl_ready :: proc() -> bool {
	return content_dl.catalog_tracks >= 75 && content_dl.catalog_cars >= 93
}

// Settings-row value chip text.
content_dl_value :: proc() -> string {
	switch content_dl.state {
	case .Running:
		return fmt.tprintf("%.0f%%", content_dl.percent)
	case .Done:
		return fmt.tprintf("DONE %dT %dC",
			content_dl.catalog_tracks, content_dl.catalog_cars)
	case .Failed:
		return "FAILED - RETRY"
	case .Idle:
		if content_dl_ready() {
			return fmt.tprintf("READY %dT %dC",
				content_dl.catalog_tracks, content_dl.catalog_cars)
		}
		return "GET 75T+93C"
	}
	return ""
}

content_fmt_bytes :: proc(b: i64) -> string {
	switch {
	case b >= 1_000_000_000:
		return fmt.tprintf("%.2fGB", f64(b) / 1e9)
	case b >= 1_000_000:
		return fmt.tprintf("%.1fMB", f64(b) / 1e6)
	case b >= 1000:
		return fmt.tprintf("%.0fKB", f64(b) / 1e3)
	case:
		return fmt.tprintf("%dB", b)
	}
}

content_fmt_eta :: proc(eta_s: i64) -> string {
	if eta_s < 0 { return "--:--" }
	if eta_s >= 3600 {
		return fmt.tprintf("%d:%02d:%02d",
			eta_s / 3600, (eta_s / 60) % 60, eta_s % 60)
	}
	return fmt.tprintf("%02d:%02d", eta_s / 60, eta_s % 60)
}

// Detail line under the progress bar.
content_dl_detail :: proc() -> string {
	d := &content_dl
	switch d.state {
	case .Running:
		cur := d.current
		if len(cur) > 24 { cur = cur[:24] }
		return fmt.tprintf("%s/%s  %s/S  ETA %s  %d/%d  %s",
			content_fmt_bytes(d.done_bytes),
			content_fmt_bytes(d.total_bytes),
			content_fmt_bytes(d.speed_bps),
			content_fmt_eta(d.eta_s),
			d.done_items, d.total_items, cur)
	case .Done:
		return fmt.tprintf("SHA256 OK - %d TRACKS + %d CARS READY",
			d.catalog_tracks, d.catalog_cars)
	case .Failed:
		if d.message != "" {
			msg := d.message
			if len(msg) > 52 { msg = msg[:52] }
			return strings.to_upper(msg, context.temp_allocator)
		}
		return "DOWNLOAD FAILED - ENTER TO RESUME"
	case .Idle:
		if content_dl_ready() {
			return "FULL SET INSTALLED - ENTER TO VERIFY/REPAIR"
		}
		return "75 TRACKS + 93 CARS - 3.4GB - SHA256 - RESUMABLE"
	}
	return ""
}

// Spawn tools/fetch_content.py. Returns false when already running or
// no Python interpreter could be started (state -> Failed, retryable).
content_dl_start :: proc() -> bool {
	d := &content_dl
	if d.proc_running || d.state == .Running { return false }
	d.demo = false
	// Fresh progress file so a stale "done" is never read as this run.
	os.remove(CONTENT_PROGRESS_PATH)
	os.make_directory("data")
	log, _ := os.open("data/.download.log",
		{.Write, .Create, .Trunc})
	pythons: []string
	when ODIN_OS == .Windows {
		pythons = {"py", "python", "python3"}
	} else {
		pythons = {"python3", "python"}
	}
	for py in pythons {
		child, err := os.process_start({
			command = {py, CONTENT_FETCH_SCRIPT,
				"--progress-file", CONTENT_PROGRESS_PATH},
			stdout = log,
			stderr = log,
		})
		if err == nil {
			d.child = child
			d.proc_running = true
			d.last_poll = {}
			d.state = .Running
			d.percent = 0
			d.done_bytes, d.total_bytes = 0, 0
			d.done_items, d.total_items = 0, 0
			d.speed_bps, d.eta_s, d.failed = 0, -1, 0
			delete(d.message); d.message = ""
			if log != nil { os.close(log) } // child holds its copy
			fmt.printf("[content] download started via %s %s\n",
				py, CONTENT_FETCH_SCRIPT)
			return true
		}
	}
	if log != nil { os.close(log) }
	d.state = .Failed
	delete(d.message)
	d.message = strings.clone("python3 not found - install Python 3")
	fmt.eprintf("[content] could not start %s (no python?)\n",
		CONTENT_FETCH_SCRIPT)
	return false
}

// Minimal JSON field extraction for our own progress file (flat
// object, known keys; avoids a full parser on the frame path).
content_json_num :: proc(text, key: string) -> (f64, bool) {
	pat := fmt.tprintf("\"%s\":", key)
	i := strings.index(text, pat)
	if i < 0 { return 0, false }
	rest := strings.trim_space(text[i + len(pat):])
	end := 0
	for end < len(rest) &&
	    (rest[end] == '-' || rest[end] == '.' ||
	     (rest[end] >= '0' && rest[end] <= '9')) {
		end += 1
	}
	if end == 0 { return 0, false }
	v, ok := strconv.parse_f64(rest[:end])
	return v, ok
}

content_json_str :: proc(text, key: string) -> string {
	pat := fmt.tprintf("\"%s\": \"", key)
	i := strings.index(text, pat)
	if i < 0 {
		pat = fmt.tprintf("\"%s\":\"", key)
		i = strings.index(text, pat)
		if i < 0 { return "" }
	}
	rest := text[i + len(pat):]
	end := strings.index_byte(rest, '"')
	if end < 0 { return "" }
	return rest[:end]
}

content_dl_read_progress :: proc() {
	data, err := os.read_entire_file(CONTENT_PROGRESS_PATH,
		context.temp_allocator)
	if err != nil { return }
	text := string(data)
	d := &content_dl
	if v, ok := content_json_num(text, "percent"); ok {
		d.percent = clamp(f32(v), 0, 100)
	}
	if v, ok := content_json_num(text, "done_bytes"); ok {
		d.done_bytes = i64(v)
	}
	if v, ok := content_json_num(text, "total_bytes"); ok {
		d.total_bytes = i64(v)
	}
	if v, ok := content_json_num(text, "done_items"); ok {
		d.done_items = int(v)
	}
	if v, ok := content_json_num(text, "total_items"); ok {
		d.total_items = int(v)
	}
	if v, ok := content_json_num(text, "speed_bps"); ok {
		d.speed_bps = i64(v)
	}
	if v, ok := content_json_num(text, "eta_s"); ok {
		d.eta_s = i64(v)
	}
	if v, ok := content_json_num(text, "failed"); ok {
		d.failed = int(v)
	}
	cur := content_json_str(text, "current")
	if cur != d.current {
		delete(d.current)
		d.current = strings.clone(cur)
	}
	msg := content_json_str(text, "message")
	if msg != "" && msg != d.message {
		delete(d.message)
		d.message = strings.clone(msg)
	}
}

// Poll once per frame. Returns true exactly once when a download
// finished successfully (caller rescans the catalog then).
content_dl_poll :: proc() -> bool {
	d := &content_dl
	if d.demo || !d.proc_running { return false }
	state, err := os.process_wait(d.child, timeout = 0)
	if err == .Timeout {
		now := time.tick_now()
		if d.last_poll._nsec == 0 || time.tick_diff(d.last_poll, now) >= 250 * time.Millisecond {
			d.last_poll = now
			content_dl_read_progress()
		}
		return false
	}
	d.proc_running = false
	content_dl_read_progress()
	if err == nil && state.success {
		d.state = .Done
		d.percent = 100
		d.eta_s = 0
		fmt.printf("[content] download done: %d/%d entries\n",
			d.done_items, d.total_items)
		return true
	}
	d.state = .Failed
	if d.message == "" {
		delete(d.message)
		d.message = strings.clone(
			"download failed - enter to resume (see data/.download.log)")
	}
	fmt.eprintf("[content] download failed (exit %d)\n", state.exit_code)
	return false
}

// --content-download-demo PCT: deterministic mid-download state for
// screenshot acceptance (no child process; real path above).
content_dl_demo :: proc(pct: f32) {
	d := &content_dl
	d.demo = true
	d.state = .Running
	d.percent = clamp(pct, 0, 100)
	d.total_bytes = 3_439_643_994
	d.done_bytes = i64(f64(d.total_bytes) * f64(d.percent) / 100)
	d.total_items = 166
	d.done_items = int(f32(d.total_items) * d.percent / 100)
	d.speed_bps = 18_500_000
	remain := d.total_bytes - d.done_bytes
	d.eta_s = d.speed_bps > 0 ? remain / d.speed_bps : -1
	delete(d.current)
	d.current = strings.clone("tracks:nordschleife")
}

// Stop any active fetch child and free owned progress strings on exit.
content_dl_shutdown :: proc() {
	d := &content_dl
	if d.proc_running {
		_ = os.process_kill(d.child)
		_, _ = os.process_wait(d.child)
		d.proc_running = false
	}
	delete(d.current); d.current = ""
	delete(d.message); d.message = ""
}
