package game

import "core:testing"

@(test)
test_counter_increments :: proc(t: ^testing.T) {
	mem := Game_Memory{}
	game_init(&mem)
	game_update(&mem)
	game_update(&mem)
	testing.expect_value(t, mem.counter, i64(2))
}

@(test)
test_counter_persists_across_init :: proc(t: ^testing.T) {
	mem := Game_Memory{counter = 10}
	game_init(&mem)
	game_update(&mem)
	testing.expect_value(t, mem.counter, i64(11))
}

@(test)
test_api_version_and_params :: proc(t: ^testing.T) {
	testing.expect_value(t, game_api_version(), u32(GAME_API_VERSION))
	p: Game_Params
	game_get_params(&p)
	testing.expect_value(t, p.target_speed_scale, f32(AUTOPILOT_TARGET_SPEED_SCALE))
	testing.expect_value(t, p.steer_gain, f32(DRIVER_STEER_GAIN))
	testing.expect_value(t, p.throttle_gain, f32(DRIVER_THROTTLE_GAIN))
}
