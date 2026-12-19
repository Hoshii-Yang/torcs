package game

import "core:fmt"

// Game API version. The client checks this before accepting a hot-reloaded
// library; a mismatch refuses the reload and keeps the previous library.
GAME_API_VERSION :: 2

// Persistent game state. Owned by the host across hot reloads.
// Layout must match host/main.odin.
Game_Memory :: struct {
	counter: i64,
}

// Driving-logic tuning exported to the client (used with --hot-reload).
// Picked up by the client every frame and passed to the autopilot driver
// through a mutex-protected snapshot (physics thread safe).
Game_Params :: struct {
	target_speed_scale: f32,
	steer_gain:         f32,
	throttle_gain:      f32,
}

// Compile-time tuning: rebuild game.so to change the driving behaviour.
AUTOPILOT_TARGET_SPEED_SCALE :: 1.0
DRIVER_STEER_GAIN :: 1.0
DRIVER_THROTTLE_GAIN :: 1.0

@(export)
game_api_version :: proc() -> u32 {
	return GAME_API_VERSION
}

@(export)
game_get_params :: proc(out: ^Game_Params) {
	out^ = Game_Params{
		target_speed_scale = AUTOPILOT_TARGET_SPEED_SCALE,
		steer_gain = DRIVER_STEER_GAIN,
		throttle_gain = DRIVER_THROTTLE_GAIN,
	}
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
