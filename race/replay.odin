// Telemetry recording + deterministic replay: record every control
// input at 500 Hz; replaying into a fresh car on the same track must
// reproduce the final state bit-for-bit (same build/platform).
package race

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strconv"
import "core:strings"
import "../sim"
import "../track"

Recorder :: struct {
	controls: [dynamic]sim.Control,
}

record :: proc(r: ^Recorder, ctrl: sim.Control) {
	append(&r.controls, ctrl)
}

state_hash :: proc(car: ^sim.Car) -> u64 {
	s := fmt.tprintf("%.6f %.12f %.12f %.12f %.12f %.12f %d",
		car.st.pos.x, car.st.pos.y, car.st.yaw,
		car.st.vel_local.x, car.st.vel_local.y, car.st.engine.rads, car.st.damage)
	return hash.fnv64a(transmute([]byte)s)
}

// Save: header line + one control per line (steer throttle brake clutch ebrake gear).
save_replay :: proc(r: ^Recorder, path: string, final_hash: u64) -> bool {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	fmt.sbprintf(&b, "TORCS-ODIN-REPLAY 1 hash=%016x steps=%d\n", final_hash, len(r.controls))
	for c in r.controls {
		fmt.sbprintf(&b, "%016x %016x %016x %016x %016x %d\n",
			transmute(u64)c.steer, transmute(u64)c.throttle, transmute(u64)c.brake,
			transmute(u64)c.clutch, transmute(u64)c.ebrake, c.gear)
	}
	return os.write_entire_file(path, transmute([]byte)strings.to_string(b)) == nil
}

load_replay :: proc(path: string, allocator := context.allocator) -> (controls: []sim.Control, expected_hash: u64, ok: bool) {
	data, err := os.read_entire_file(path, allocator)
	if err != nil { return nil, 0, false }
	defer delete(data, allocator)
	lines := strings.split_lines(string(data), allocator)
	defer delete(lines, allocator)
	if len(lines) == 0 || !strings.has_prefix(lines[0], "TORCS-ODIN-REPLAY") { return nil, 0, false }
	if i := strings.index(lines[0], "hash="); i >= 0 {
		h, _ := strconv.parse_u64(lines[0][i+5:i+21], 16)
		expected_hash = h
	}
	out := make([dynamic]sim.Control, allocator)
	for line in lines[1:] {
		f := strings.fields(line, allocator)
		defer delete(f, allocator)
		if len(f) < 6 { continue }
		c: sim.Control
		bits :: proc(s: string) -> f64 {
			v, _ := strconv.parse_u64(s, 16)
			return transmute(f64)v
		}
		c.steer = bits(f[0]); c.throttle = bits(f[1]); c.brake = bits(f[2])
		c.clutch = bits(f[3]); c.ebrake = bits(f[4])
		c.gear = (strconv.parse_int(f[5]) or_else 0)
		append(&out, c)
	}
	return out[:], expected_hash, true
}

// Replay controls on a track from the start line; returns final hash.
replay :: proc(tr: ^track.Track, controls: []sim.Control) -> u64 {
	start := track.point_at(tr, 0, 0)
	car: sim.Car
	sim.car_init(&car, sim.cavallo_360_params(), start.pos.x, start.pos.y, start.heading)
	binding := Track_Binding{tr = tr}
	bind(&binding, &car)
	for ctrl in controls {
		sim.step(&car, ctrl, sim.DT_500HZ)
	}
	return state_hash(&car)
}
