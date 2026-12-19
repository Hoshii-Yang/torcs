package main

// Phase 12: hot reload of the driving-logic module (game.so) inside the
// driving loop. Enabled only with --hot-reload; default off, so normal and
// release static builds do not load or need game.so.
//
// The client owns all race state (car, lap timer, gear, selected track/car).
// game.so only provides tuning parameters: game_api_version() and
// game_get_params(&params). The main thread loads the library, watches its
// mtime, copies a changed file to a private staging file before loading (so
// a half-written file is never mapped and truncating the watched file cannot
// SIGBUS an old mapping), verifies the API version, and swaps only on
// success. A failed reload or version mismatch keeps the previous library
// and prints a log line.
//
// Thread safety: the physics thread never calls into the library. The main
// thread calls game_get_params every frame and publishes a snapshot to the
// physics thread under its mutex (phys_thread_set_tuning).

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../race"

// Must match game.GAME_API_VERSION.
EXPECTED_GAME_API_VERSION :: 2

Game_Params :: struct {
	target_speed_scale: f32,
	steer_gain:         f32,
	throttle_gain:      f32,
}

Game_Lib :: struct {
	handle:      dynlib.Library,
	api_version: proc() -> u32,
	get_params:  proc(out: ^Game_Params),
}

Hot_Reload :: struct {
	enabled:      bool,
	ok:           bool, // a valid library is loaded
	lib_path:     string,
	last_mtime:   time.Time,
	have_stat:    bool,
	lib:          Game_Lib,
	params:       Game_Params,
	version:      u32,
	reload_count: int,
	fail_count:   int,
	load_counter: int,
	loaded_tmp:   string, // staging file still on disk (Windows cannot remove a loaded DLL)
}

// Load a candidate library, look up symbols and check the API version.
game_lib_open :: proc(lib_path: string) -> (lib: Game_Lib, version: u32, ok: bool) {
	handle, did_load := dynlib.load_library(lib_path)
	if !did_load || handle == nil {
		fmt.eprintf("[hotreload] load failed (%s): %s\n", lib_path, dynlib.last_error())
		return {}, 0, false
	}
	lib.handle = handle
	ver_ptr, ver_found := dynlib.symbol_address(handle, "game_api_version")
	params_ptr, params_found := dynlib.symbol_address(handle, "game_get_params")
	if !ver_found || !params_found {
		fmt.eprintf("[hotreload] missing required symbols game_api_version/game_get_params in %s\n", lib_path)
		dynlib.unload_library(handle)
		return {}, 0, false
	}
	lib.api_version = cast(proc() -> u32)ver_ptr
	lib.get_params = cast(proc(out: ^Game_Params))params_ptr
	version = lib.api_version()
	if version != EXPECTED_GAME_API_VERSION {
		fmt.eprintf("[hotreload] version mismatch: library v%d, client expects v%d; keeping previous\n",
			version, EXPECTED_GAME_API_VERSION)
		dynlib.unload_library(handle)
		return {}, version, false
	}
	return lib, version, true
}

// Copy source_path to a fresh staging file and load that copy. Never map
// the watched file directly: a rebuild that truncates it in place would
// SIGBUS the already-mapped old library. The staging file is removed after
// a successful load (POSIX keeps the mapping alive; on Windows removal of a
// loaded DLL fails and the path is returned for cleanup after unload).
hotreload_load_copy :: proc(hr: ^Hot_Reload, source_path: string) -> (lib: Game_Lib, version: u32, leftover_tmp: string, ok: bool) {
	data, read_err := os.read_entire_file(source_path, context.temp_allocator)
	if read_err != nil || len(data) == 0 {
		fmt.eprintf("[hotreload] cannot read %s (%v)\n", source_path, read_err)
		return {}, 0, "", false
	}
	hr.load_counter += 1
	tmp_path := strings.concatenate({hr.lib_path, fmt.tprintf(".load.%d.tmp", hr.load_counter)}, context.temp_allocator)
	if err := os.write_entire_file(tmp_path, data); err != nil {
		fmt.eprintf("[hotreload] cannot stage %s (%v)\n", tmp_path, err)
		return {}, 0, "", false
	}
	opened, opened_version, open_ok := game_lib_open(tmp_path)
	if !open_ok {
		os.remove(tmp_path)
		return {}, opened_version, "", false
	}
	lib = opened
	version = opened_version
	if rerr := os.remove(tmp_path); rerr != nil {
		// Windows: keep the loaded staging path to delete on unload.
		leftover_tmp = strings.clone(tmp_path)
	}
	return lib, version, leftover_tmp, true
}

hotreload_drop_lib :: proc(lib: ^Game_Lib, loaded_tmp: ^string) {
	if lib.handle != nil {
		dynlib.unload_library(lib.handle)
		lib^ = {}
	}
	if loaded_tmp^ != "" {
		os.remove(loaded_tmp^)
		delete(loaded_tmp^)
		loaded_tmp^ = ""
	}
}

// Initial load: load a private copy (report errors and fail startup).
hotreload_init :: proc(hr: ^Hot_Reload, path: string) -> bool {
	hr.enabled = true
	hr.lib_path = strings.clone(path)
	lib, version, leftover, ok := hotreload_load_copy(hr, path)
	if !ok {
		fmt.eprintf("[hotreload] initial load failed for %s\n", path)
		return false
	}
	hr.lib = lib
	hr.version = version
	hr.ok = true
	hr.loaded_tmp = leftover
	hr.lib.get_params(&hr.params)
	if mtime, err := os.modification_time_by_path(path); err == nil {
		hr.last_mtime = mtime
		hr.have_stat = true
	}
	fmt.printf("[hotreload] loaded %s (version %d): target_speed_scale=%.2f steer_gain=%.2f throttle_gain=%.2f\n",
		path, version, hr.params.target_speed_scale, hr.params.steer_gain, hr.params.throttle_gain)
	return true
}

hotreload_shutdown :: proc(hr: ^Hot_Reload) {
	hotreload_drop_lib(&hr.lib, &hr.loaded_tmp)
	hr.ok = false
	delete(hr.lib_path)
}

// Reload from a private copy of the changed file. Any failure keeps the
// previous library and params untouched and logs the reason.
hotreload_reload :: proc(hr: ^Hot_Reload) -> bool {
	lib, version, leftover, ok := hotreload_load_copy(hr, hr.lib_path)
	if !ok {
		fmt.eprintf("[hotreload] reload failed: library rejected (see above), keeping previous v%d\n",
			hr.version)
		return false
	}
	// Pull params before swapping so the new library is complete.
	new_params: Game_Params
	lib.get_params(&new_params)
	old_lib := hr.lib
	old_tmp := hr.loaded_tmp
	hr.lib = lib
	hr.loaded_tmp = leftover
	hr.version = version
	hr.ok = true
	hr.params = new_params
	hr.reload_count += 1
	// No thread is inside the old library: the physics thread only reads the
	// params snapshot under its mutex. Unload the old library now.
	hotreload_drop_lib(&old_lib, &old_tmp)
	fmt.printf("[hotreload] reload success #%d: version %d target_speed_scale=%.2f steer_gain=%.2f throttle_gain=%.2f\n",
		hr.reload_count, version, new_params.target_speed_scale, new_params.steer_gain, new_params.throttle_gain)
	return true
}

// Per-frame poll: watch mtime and reload on change. On failure the old
// library stays active (hr.ok unchanged).
hotreload_poll :: proc(hr: ^Hot_Reload) {
	if !hr.enabled { return }
	mtime, err := os.modification_time_by_path(hr.lib_path)
	if err == nil && (!hr.have_stat || mtime != hr.last_mtime) {
		hr.last_mtime = mtime
		hr.have_stat = true
		fmt.printf("[hotreload] change detected in %s, reloading...\n", hr.lib_path)
		if !hotreload_reload(hr) {
			hr.fail_count += 1
		}
	}
	// Call the exported function every frame to read the current tuning.
	if hr.ok && hr.lib.get_params != nil {
		hr.lib.get_params(&hr.params)
	}
}

hotreload_tuning :: proc(hr: ^Hot_Reload) -> race.Driver_Tuning {
	if !hr.enabled {
		return {}
	}
	return race.Driver_Tuning{
		target_speed_scale = hr.params.target_speed_scale,
		steer_gain         = hr.params.steer_gain,
		throttle_gain      = hr.params.throttle_gain,
	}
}
