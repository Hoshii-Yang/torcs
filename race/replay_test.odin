package race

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
	sim.car_init(&car, sim.cavallo_360_params(), start.pos.x, start.pos.y, start.heading)
	binding := Track_Binding{tr = tr}
	bind(&binding, &car)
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
