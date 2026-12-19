package race

// Alpha 1.0.2 dashboard delta: best-lap reference trace binned by
// track position. The current lap records elapsed time per bin;
// when a lap completes as the new best, its trace becomes the
// reference. Delta at a bin = current elapsed - reference elapsed
// (negative = faster, CMRT green). No reference yet -> invalid.

DELTA_BINS :: 256

Delta_Tracker :: struct {
	cur:       [DELTA_BINS]f64, // elapsed at bin this lap, 0 = unvisited
	best:      [DELTA_BINS]f64, // reference (best lap) trace
	have_best: bool,
	lap_seen:  int,
	prev_cur:  f64,
}

delta_bin :: proc(s, total_length: f64) -> int {
	if total_length <= 0 { return 0 }
	frac := s / total_length
	frac -= f64(int(frac)) // wrap into [0,1)
	if frac < 0 { frac += 1 }
	return clamp(int(frac * DELTA_BINS), 0, DELTA_BINS - 1)
}

// Feed once per rendered frame. lap/last_lap/best_lap come from
// Lap_Timer; cur_lap is elapsed time in the current lap.
delta_update :: proc(d: ^Delta_Tracker, s, total_length, cur_lap: f64,
		lap: int, last_lap, best_lap: f64) -> (delta: f64, valid: bool) {
	if lap != d.lap_seen {
		// Lap just completed: promote its trace if it is the best.
		if last_lap > 0 && best_lap > 0 && last_lap <= best_lap + 1e-9 {
			d.best = d.cur
			d.have_best = true
		}
		d.cur = {}
		d.lap_seen = lap
	}
	if cur_lap < d.prev_cur - 1 { // reset (R key / session reload)
		d.cur = {}
	}
	d.prev_cur = cur_lap
	idx := delta_bin(s, total_length)
	if d.cur[idx] == 0 || cur_lap < d.cur[idx] {
		d.cur[idx] = cur_lap
	}
	if d.have_best && d.best[idx] > 0 {
		return cur_lap - d.best[idx], true
	}
	return 0, false
}
