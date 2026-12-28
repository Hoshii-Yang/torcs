package main

// 0.2.2 resident acceptance process (frontend speed first): with
// --acceptance <cmdfile> the client loads the scene once, autopilots
// to a freeze frame, pauses, and then serves screenshot commands
// from the command file without restarting or reloading. Parameter
// changes ride the existing hot-reload channels (graphics.cfg
// watcher + shader watcher stay live; `set` applies through the
// same Graphics_Params parser). Idle loops sleep instead of
// rendering. Crash recovery is the wrapper's job
// (tools/acceptance.sh restarts with identical args, so the scene
// and freeze frame are restored deterministically).
//
// Command file, one command per line (# comments):
//   set reflections=1.2        graphics.cfg key, applied live
//   time noon|morning|dusk|track
//   weather clear|overcast
//   camera close|far|topdown
//   shot out.ppm               render one frozen frame to PPM
//   quit
// A file with several set/shot pairs is a batch: shots render one
// per frame from the same frozen state. When the queue drains,
// <cmdfile>.done is written with the batch sequence number;
// <cmdfile>.ready appears once the freeze frame is reached.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../rhi"

Accept_Cmd_Kind :: enum {
	Set,
	Time,
	Weather,
	Camera,
	Shot,
	Quit,
}

Accept_Cmd :: struct {
	kind: Accept_Cmd_Kind,
	arg:  string, // owned
}

Acceptance :: struct {
	enabled:    bool,
	path:       string, // owned command file path
	last_mtime: time.Time,
	have_stat:  bool,
	queue:      [dynamic]Accept_Cmd,
	frozen:     bool,
	seq:        int, // batches served
	shots:      int, // shots served total
}

// Pure line parser (unit-tested): returns ok=false for unknown or
// malformed lines so a typo never kills the resident process.
acceptance_parse_line :: proc(line: string) -> (Accept_Cmd_Kind, string, bool) {
	s := strings.trim_space(line)
	if s == "" || strings.has_prefix(s, "#") { return .Shot, "", false }
	sp := strings.index(s, " ")
	if sp < 0 {
		if s == "quit" { return .Quit, "", true }
		return .Shot, "", false
	}
	verb := s[:sp]
	arg := strings.trim_space(s[sp + 1:])
	if arg == "" { return .Shot, "", false }
	switch verb {
	case "set": return .Set, arg, true
	case "time": return .Time, arg, true
	case "weather": return .Weather, arg, true
	case "camera": return .Camera, arg, true
	case "shot": return .Shot, arg, true
	}
	return .Shot, "", false
}

acceptance_init :: proc(a: ^Acceptance, path: string) {
	a.enabled = true
	a.path = strings.clone(path)
	// Ignore any stale command file from a previous run: only
	// edits after startup are served (wrapper restart replays by
	// touching the file again).
	if mtime, err := os.modification_time_by_path(path); err == nil {
		a.last_mtime = mtime
		a.have_stat = true
	}
	fmt.printf("[accept] resident mode, commands from %s\n", path)
}

acceptance_shutdown :: proc(a: ^Acceptance) {
	for c in a.queue { delete(c.arg) }
	delete(a.queue)
	delete(a.path)
	a.enabled = false
}

// Called once when the freeze frame is reached.
acceptance_mark_frozen :: proc(a: ^Acceptance, frame: int) {
	a.frozen = true
	ready := strings.concatenate({a.path, ".ready"}, context.temp_allocator)
	_ = os.write_entire_file(ready, fmt.tprintf("frozen frame=%d\n", frame))
	fmt.printf("[accept] frozen at frame %d, waiting for commands\n", frame)
}

acceptance_load_queue :: proc(a: ^Acceptance) {
	mtime, err := os.modification_time_by_path(a.path)
	if err != nil { return }
	if a.have_stat && mtime == a.last_mtime { return }
	a.last_mtime = mtime
	a.have_stat = true
	data, rerr := os.read_entire_file(a.path, context.temp_allocator)
	if rerr != nil { return }
	n := 0
	for line in strings.split_lines(string(data), context.temp_allocator) {
		kind, arg, ok := acceptance_parse_line(line)
		if !ok {
			if t := strings.trim_space(line); t != "" && !strings.has_prefix(t, "#") {
				fmt.eprintf("[accept] ignoring bad command %q\n", t)
			}
			continue
		}
		append(&a.queue, Accept_Cmd{kind = kind, arg = strings.clone(arg)})
		n += 1
	}
	if n > 0 { fmt.printf("[accept] queued %d commands\n", n) }
}

// Serve queued commands until a shot (returns its path for this
// frame's render) or quit. Instant commands (set/time/weather/
// camera) apply immediately, so a batch renders each shot with
// exactly the parameters preceding it.
acceptance_serve :: proc(a: ^Acceptance, dev: ^rhi.Device, sess: ^Session,
		cfg: ^Client_Config, gw: ^Graphics_Watcher) -> (shot: string, quit: bool) {
	if !a.enabled || !a.frozen { return "", false }
	if len(a.queue) == 0 { acceptance_load_queue(a) }
	for len(a.queue) > 0 {
		cmd := a.queue[0]
		ordered_remove(&a.queue, 0)
		defer delete(cmd.arg)
		switch cmd.kind {
		case .Shot:
			a.shots += 1
			return strings.clone(cmd.arg, context.temp_allocator), false
		case .Quit:
			return "", true
		case .Set:
			base := graphics_params_from_lighting(&cfg.lighting)
			if p, ok := graphics_params_parse(cmd.arg, base); ok {
				graphics_params_apply(&cfg.lighting, p, {})
				gw.params = p
				fmt.printf("[accept] set %s\n", cmd.arg)
			} else {
				fmt.eprintf("[accept] bad set %q, keeping params\n", cmd.arg)
			}
		case .Time:
			if v, ok := scene_time_canonical(cmd.arg); ok {
				cfg.lighting.preset = strings.clone(v)
			} else {
				fmt.eprintf("[accept] bad time %q (day|dusk), keeping %q\n",
					cmd.arg, cfg.lighting.preset)
			}
			lighting_apply_track(&cfg.lighting, sess.tr)
			session_rebake_env(dev, sess, &cfg.lighting)
			fmt.printf("[accept] time %s\n", cmd.arg)
		case .Weather:
			cfg.lighting.weather = strings.clone(cmd.arg)
			lighting_apply_track(&cfg.lighting, sess.tr)
			session_rebake_env(dev, sess, &cfg.lighting)
			fmt.printf("[accept] weather %s\n", cmd.arg)
		case .Camera:
			switch cmd.arg {
			case "topdown":      camera_set_mode(cfg, .Topdown)
			case "far", "chase": camera_set_mode(cfg, .Far)
			case "hood":         camera_set_mode(cfg, .Hood)
			case "bumper":       camera_set_mode(cfg, .Bumper)
			case:                camera_set_mode(cfg, .Close)
			}
			fmt.printf("[accept] camera %s\n", cmd.arg)
		}
	}
	return "", false
}

// Publish <cmdfile>.done when a served batch drains. Called by the
// main loop with whether any shot was taken since the last drain.
acceptance_publish_done :: proc(a: ^Acceptance) {
	a.seq += 1
	done := strings.concatenate({a.path, ".done"}, context.temp_allocator)
	_ = os.write_entire_file(done,
		fmt.tprintf("batch=%d shots_total=%d\n", a.seq, a.shots))
	fmt.printf("[accept] batch %d done (%d shots total)\n", a.seq, a.shots)
}
