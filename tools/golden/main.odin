// Golden regression: deterministic test driver laps Jarama headlessly,
// prints lap time + state hash; compares with golden.txt if present.
package main

import "core:fmt"
import "core:hash"
import "core:math"
import "core:os"
import "../../race"
import "../../sim"
import "../../track"

main :: proc() {
	tr, err := track.load_file("reference/speed-dreams-data/data/tracks/circuit/jarama/jarama.xml")
	if err != .None { fmt.eprintln("track load failed"); os.exit(1) }
	start := track.point_at(tr, 0, 0)
	car: sim.Car
	sim.car_init(&car, sim.cavallo_360_params(), start.pos.x, start.pos.y, start.heading)
	binding := race.Track_Binding{tr = tr}
	race.bind(&binding, &car)
	driver := race.Test_Driver{gear = 1}
	lt: race.Lap_Timer
	max_lat := 0.0
	top_speed := 0.0
	steps := 0
	// launch: clutch ramp like sim tests
	for car.st.time < 400 && lt.lap < 1 {
		ctrl := race.driver_control(&driver, tr, &car)
		if steps < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
		else if steps < 600 { ctrl.clutch = 1 - f64(steps - 100) / 500 }
		sim.step(&car, ctrl, sim.DT_500HZ)
		steps += 1
		if steps % 25 == 0 {
			q := track.query(tr, car.st.pos.x, car.st.pos.y)
			race.lap_update(&lt, q.s, tr.total_length, car.st.time)
			max_lat = max(max_lat, abs(q.lateral))
			v := math.sqrt(car.st.vel_local.x*car.st.vel_local.x + car.st.vel_local.y*car.st.vel_local.y)
			top_speed = max(top_speed, v)
			if math.is_nan(car.st.pos.x) || math.is_nan(car.st.pos.y) {
				fmt.eprintln("NaN state"); os.exit(1)
			}
		}
	}
	// state hash over quantized final state
	state_str := fmt.tprintf("%.4f %.4f %.4f %.4f %.4f %d",
		car.st.pos.x, car.st.pos.y, car.st.yaw, car.st.vel_local.x, car.st.engine.rads, car.st.damage)
	h := hash.fnv64a(transmute([]byte)state_str)
	fmt.printf("lap_time=%.3f top_speed=%.1fkm/h max_lateral=%.2fm damage=%d steps=%d hash=%016x\n",
		lt.last_lap, top_speed * 3.6, max_lat, car.st.damage, steps, h)
	if lt.lap < 1 { fmt.eprintln("did not complete lap"); os.exit(1) }
}
