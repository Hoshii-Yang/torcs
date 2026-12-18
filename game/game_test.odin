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
