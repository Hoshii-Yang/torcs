package game

import "core:fmt"

// Persistent game state. Owned by the host across hot reloads.
// Layout must match host/main.odin.
Game_Memory :: struct {
	counter: i64,
}

@(export)
game_init :: proc(mem: ^Game_Memory) {
	fmt.println("[game] init")
}

@(export)
game_update :: proc(mem: ^Game_Memory) {
	mem.counter += 1
	fmt.printf("[game] frame %d: Hello from game v1\n", mem.counter)
}
