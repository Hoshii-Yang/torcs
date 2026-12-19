package sim

import "core:math"
import "core:testing"

import "../vehicle"

// The XML-driven Cavallo must match the hardcoded bring-up parameters on
// the fields that define how it drives (diff bias defaults intentionally
// follow upstream differential.cpp in the vehicle layer, so they are not
// compared here).
@(test)
test_from_vehicle_cavallo :: proc(t: ^testing.T) {
	v, err := vehicle.load_file(#directory + "/../reference/speed-dreams-data/data/cars/models/sc-cavallo-360/sc-cavallo-360.xml")
	testing.expect(t, err == .None, "cavallo xml loads")
	if err != .None { return }
	defer vehicle.destroy(v)
	p := from_vehicle(v)
	h := cavallo_360_params()
	near :: proc(t: ^testing.T, a, b: f64, what: string) {
		testing.expectf(t, math.abs(a - b) < 1e-6 * max(1, math.abs(b)), "%s: %v vs hardcoded %v", what, a, b)
	}
	near(t, p.mass, h.mass, "mass")
	near(t, p.gc_height, h.gc_height, "gc_height")
	near(t, p.engine.revs_max, h.engine.revs_max, "revs_max")
	near(t, p.engine.revs_limiter, h.engine.revs_limiter, "revs_limiter")
	testing.expect(t, p.engine.curve_nb_pts == h.engine.curve_nb_pts, "curve points")
	for i in 0 ..< h.engine.curve_nb_pts {
		near(t, p.engine.curve_tq[i], h.engine.curve_tq[i], "curve torque")
	}
	for i in 0 ..< MAX_GEARS {
		near(t, p.gears[i].ratio, h.gears[i].ratio, "gear ratio")
	}
	testing.expect(t, p.drive_type == .RWD, "rwd")
	near(t, p.diffs[DIFF_REAR].ratio, h.diffs[DIFF_REAR].ratio, "final drive")
	near(t, p.steer_lock, h.steer_lock, "steer lock")
	near(t, p.brake_coeff, h.brake_coeff, "brake pressure")
	for i in 0 ..< 4 {
		near(t, p.wheels[i].ypos, h.wheels[i].ypos, "wheel ypos")
		near(t, p.wheels[i].mu, h.wheels[i].mu, "wheel mu")
		near(t, p.wheels[i].susp.spring, h.wheels[i].susp.spring, "spring")
		near(t, p.wheels[i].brake.diam, h.wheels[i].brake.diam, "brake diam")
	}
	near(t, p.aero_cx, h.aero_cx, "cx")

	// And it must actually drive: 10 s full throttle on flat ground.
	car: Car
	car_init(&car, p, 0, 0, 0)
	for step in 0 ..< 5000 {
		ctrl := Control{throttle = 1, gear = 1}
		if step < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
		else if step < 600 { ctrl.clutch = 1 - f64(step - 100) / 500 }
		if car.st.engine.rads > p.engine.revs_limiter * 0.95 && ctrl.gear < 6 {
			// crude upshift via control gear each step is stateless;
			// keep gear 1, limiter behaviour is covered elsewhere
		}
		step_car(&car, ctrl)
	}
	testing.expect(t, car.st.pos.x > 50, "xml cavallo moves")
}

@(private)
step_car :: proc(car: ^Car, ctrl: Control) {
	step(car, ctrl, DT_500HZ)
}
