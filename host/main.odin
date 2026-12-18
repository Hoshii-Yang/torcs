package main

import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:time"

// Persistent game state. Owned by the host across hot reloads.
// Layout must match game/game.odin.
Game_Memory :: struct {
	counter: i64,
}

Game_API :: struct {
	__handle:    dynlib.Library,
	game_init:   proc(mem: ^Game_Memory),
	game_update: proc(mem: ^Game_Memory),
}

main :: proc() {
	lib_path := "build/game.so"
	if len(os.args) > 1 {
		lib_path = os.args[1]
	}

	mem := new(Game_Memory)
	api: Game_API

	load_lib :: proc(api: ^Game_API, path: string) -> bool {
		count, ok := dynlib.initialize_symbols(api, path)
		if !ok || count == 0 {
			fmt.eprintf("[host] failed to load %s: %s\n", path, dynlib.last_error())
			return false
		}
		fmt.printf("[host] loaded %s (%d symbols)\n", path, count)
		if api.game_init == nil || api.game_update == nil {
			fmt.eprintln("[host] missing required symbols game_init/game_update")
			return false
		}
		return true
	}

	if !load_lib(&api, lib_path) {
		os.exit(1)
	}
	api.game_init(mem)

	last_mtime, stat_err := os.modification_time_by_path(lib_path)
	have_stat := stat_err == nil

	for {
		api.game_update(mem)
		time.sleep(200 * time.Millisecond)

		mtime, err := os.modification_time_by_path(lib_path)
		if err == nil {
			if !have_stat || mtime != last_mtime {
				last_mtime = mtime
				have_stat = true
				fmt.println("[host] library changed, reloading...")
				if load_lib(&api, lib_path) {
					api.game_init(mem)
				}
			}
		}
	}
}
