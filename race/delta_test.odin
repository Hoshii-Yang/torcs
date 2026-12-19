package race

import "core:testing"

@(test)
test_delta_tracker :: proc(t: ^testing.T) {
	d: Delta_Tracker
	// Lap 0: no reference yet.
	_, valid := delta_update(&d, 500, 1000, 30, 0, 0, 0)
	testing.expect(t, !valid)
	delta_update(&d, 250, 1000, 15, 0, 0, 0)
	// Lap 1 starts, lap 0 (60s) is best -> trace promoted.
	delta, valid2 := delta_update(&d, 250, 1000, 14, 1, 60, 60)
	testing.expect(t, valid2)
	testing.expect(t, delta == -1) // 1s faster at same bin
	// Slower lap does not replace the reference.
	delta_update(&d, 250, 1000, 16, 2, 70, 60)
	delta2, _ := delta_update(&d, 250, 1000, 15.5, 2, 70, 60)
	testing.expect(t, delta2 == 0.5)
	// Reset clears current trace, reference survives.
	delta3, valid3 := delta_update(&d, 250, 1000, 1, 2, 70, 60)
	testing.expect(t, valid3 && delta3 == -14)
}
