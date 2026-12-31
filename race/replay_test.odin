package race

import "core:fmt"
import "core:math"
import "core:os"
import "core:testing"
import "../sim"
import "../track"

@(test)
test_record_replay_deterministic :: proc(t: ^testing.T) {
	tr, err := track.load_file(#directory + "/../reference/speed-dreams-data/data/tracks/circuit/jarama/jarama.xml")
	testing.expect(t, err == .None)
	defer track.destroy(tr)
	start := track.point_at(tr, 0, 0)
	car: sim.Car
	binding := Track_Binding{tr = tr}
	bind(&binding, &car)
	sim.car_init(&car, sim.cavallo_360_params(), start.pos.x, start.pos.y, start.heading)
	driver := Test_Driver{gear = 1}
	rec: Recorder
	defer delete(rec.controls)
	for i in 0..<15000 { // 30 s
		ctrl := driver_control(&driver, tr, &car)
		if i < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
		else if i < 600 { ctrl.clutch = 1 - f64(i - 100) / 500 }
		record(&rec, ctrl)
		sim.step(&car, ctrl, sim.DT_500HZ)
	}
	h1 := state_hash(&car)
	path := "/tmp/torcs-odin-replay-test.txt"
	testing.expect(t, save_replay(&rec, path, h1))
	defer os.remove(path)
	controls, expected, ok := load_replay(path)
	testing.expect(t, ok)
	defer delete(controls)
	testing.expect_value(t, expected, h1)
	h2 := replay(tr, controls)
	testing.expect_value(t, h2, h1)
}

check_spawn_settle :: proc(t: ^testing.T, label, path: string, road_z, max_roll, max_pitch: f64) {
	tr, err := track.load_file(path)
	testing.expect_value(t, err, track.Error.None)
	if err != .None { return }
	defer track.destroy(tr)

	start := track.point_at(tr, 0, 0)
	p := sim.cavallo_360_params()
	car: sim.Car
	binding := Track_Binding{tr = tr}
	bind(&binding, &car)
	sim.car_init(&car, p, start.pos.x, start.pos.y, start.heading)

	expected_z := road_z + car.st.stat_gc.z + p.wheels[sim.FRNT_RGT].ride_height
	spawn_z := car.st.pos.z
	testing.expectf(t, math.abs(spawn_z - expected_z) <= 0.05,
		"%s spawn z=%.4f expected %.4f", label, spawn_z, expected_z)

	for i in 0 ..< 500 { // 1 s at 500 Hz, zero input
		sim.step(&car, sim.Control{}, sim.DT_500HZ)
	}
	v := car.st.vel_local
	speed := math.sqrt(v.x*v.x + v.y*v.y + v.z*v.z)
	roll, pitch := math.abs(car.st.roll), math.abs(car.st.pitch)
	dz := math.abs(car.st.pos.z - spawn_z)
	fmt.printf("%s spawn_z=%.4f expected_z=%.4f | 1s: roll=%.6f pitch=%.6f speed=%.6f dz=%.6f\n",
		label, spawn_z, expected_z, roll, pitch, speed, dz)
	testing.expectf(t, roll < max_roll, "%s roll=%.6f (limit %.4f)", label, roll, max_roll)
	testing.expectf(t, pitch < max_pitch, "%s pitch=%.6f (limit %.4f)", label, pitch, max_pitch)
	testing.expectf(t, speed < 0.5, "%s speed=%.6f", label, speed)
	testing.expectf(t, dz < 0.1, "%s dz=%.6f", label, dz)
}

@(test)
test_spawn_height_and_settle :: proc(t: ^testing.T) {
	// Uses real track data from data/ (present in repo). SPA limits above 0.02 rad:
	// s=0 is a 2% grade (equilibrium pitch -0.0203 rad) and its rear axle sits on
	// the last segment's -4 deg banking seam (equilibrium roll -0.035 rad); both
	// are static and level (dz ~0.006 m), far from a flip (>1 rad).
	check_spawn_settle(t, "spa",
		#directory + "/../data/tracks/circuit/ardennen-spa/ardennen-spa.xml", 50.82, 0.05, 0.03)
	check_spawn_settle(t, "aalborg",
		#directory + "/../data/tracks/circuit/aalborg/aalborg.xml", 0, 0.02, 0.02)
}
