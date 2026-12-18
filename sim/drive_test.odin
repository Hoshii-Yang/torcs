// drive_test.odin — headless integration tests: straight line,
// braking, low speed, barrier collision.
package sim

import "core:fmt"
import "core:math"
import "core:testing"

finite_car :: proc(car: ^Car) -> bool {
	vals := [?]f64 {
		car.st.pos.x, car.st.pos.y, car.st.pos.z,
		car.st.vel_local.x, car.st.vel_local.y, car.st.vel_local.z,
		car.st.ang_vel.x, car.st.ang_vel.y, car.st.ang_vel.z,
		car.st.engine.rads, car.st.engine.tq,
	}
	for v in vals {
		if math.is_nan(v) || math.is_inf(v) {
			return false
		}
	}
	for i in 0 ..< 4 {
		w := &car.st.wheels[i]
		if math.is_nan(w.spin_vel) || math.is_inf(w.spin_vel) ||
		   math.is_nan(w.forces.x) || math.is_nan(w.forces.z) {
			return false
		}
	}
	return true
}

// Full-throttle straight line for 10 s at 500 Hz, clutch-ramp launch,
// upshift at 8300 rpm (waiting for each shift to complete).
@(test)
test_straight_line_10s :: proc(t: ^testing.T) {
	car := make_car()
	gear := 1
	prev_v: f64 = 0
	for i in 0 ..< 5000 {
		ctrl := Control{throttle = 1, gear = gear}
		if i < 100 { // select gear, clutch pressed
			ctrl.throttle = 0
			ctrl.clutch = 1
		} else if i < 600 { // 1 s clutch release ramp
			ctrl.clutch = 1 - f64(i - 100) / 500.0
		}
		if car.st.engine.rads > 8300 * RPM && gear < 6 &&
		   car.st.trans.gear == gear && car.st.trans.clutch_state != .Releasing {
			gear += 1
		}
		step(&car, ctrl, DT_500HZ)
		if i % 100 == 0 {
			testing.expect(t, finite_car(&car), "finite state")
		}
		if i >= 500 { // monotonic after launch, except drag dip during shifts
			testing.expectf(t, car.st.vel_local.x >= prev_v - 0.005,
				"speed monotonic at t=%.2f: %.4f < %.4f",
				car.st.time, car.st.vel_local.x, prev_v)
		}
		prev_v = car.st.vel_local.x
	}
	fmt.printf("straight 10s: v=%.2f m/s (%.0f km/h) dist=%.1f m gear=%d fuel=%.2f\n",
		car.st.vel_local.x, car.st.vel_local.x * 3.6, car.st.pos.x,
		car.st.trans.gear, car.st.fuel)
	testing.expectf(t, car.st.vel_local.x > 42 && car.st.vel_local.x < 50,
		"final speed %.2f m/s", car.st.vel_local.x)
	testing.expectf(t, car.st.pos.x > 240 && car.st.pos.x < 290,
		"distance %.1f m", car.st.pos.x)
	testing.expect(t, math.abs(car.st.pos.y) < 0.5, "stays straight")
	testing.expect(t, car.st.trans.gear >= 4, "reached 4th gear")
	testing.expect(t, car.st.fuel < 95 && car.st.fuel > 94, "fuel consumed slightly")
	testing.expect(t, car.st.damage == 0, "no damage")
}

// Full brake from 30 m/s in neutral, then hold: must stop and stay.
@(test)
test_brake_to_stop :: proc(t: ^testing.T) {
	car := make_car()
	for i in 0 ..< 250 {
		step(&car, Control{gear = 0, clutch = 1}, DT_500HZ)
	}
	car.st.vel_global.x = 30
	car.st.vel_local.x = 30
	for i in 0 ..< 4 {
		spin := 30 / car.st.wheels[i].radius
		car.st.wheels[i].spin_vel = spin
		car.st.wheels[i].prespin_vel = spin
		car.st.wheels[i].axis_in.spin_vel = spin
	}
	x0 := car.st.pos.x
	stopped_at := -1.0
	for i in 0 ..< 2500 { // 5 s
		step(&car, Control{brake = 1, gear = 0, clutch = 1}, DT_500HZ)
		if stopped_at < 0 && math.abs(car.st.vel_local.x) < 0.1 {
			stopped_at = car.st.time
		}
	}
	dist := car.st.pos.x - x0
	fmt.printf("brake from 30 m/s: dist=%.1f m stopped_at=%.2f s v=%.4f\n",
		dist, stopped_at, car.st.vel_local.x)
	testing.expect(t, stopped_at > 0, "stopped within 5 s")
	testing.expectf(t, dist > 25 && dist < 45, "braking distance %.1f m", dist)
	// hold brake 3 s: no jitter, no creep
	max_abs_v: f64 = 0
	x1 := car.st.pos.x
	for i in 0 ..< 1500 {
		step(&car, Control{brake = 1, gear = 0, clutch = 1}, DT_500HZ)
		max_abs_v = max(max_abs_v, math.abs(car.st.vel_local.x))
	}
	testing.expectf(t, max_abs_v < 0.05, "hold jitter max|v|=%.4f", max_abs_v)
	testing.expectf(t, math.abs(car.st.pos.x - x1) < 0.1,
		"hold drift %.4f m", car.st.pos.x - x1)
}

// Low speed: gentle reverse and rolling to a stop must not jitter
// or run away backwards/forwards.
@(test)
test_low_speed :: proc(t: ^testing.T) {
	// roll at 0.5 m/s, neutral, no inputs: coasts to ~stop
	car := make_car()
	for i in 0 ..< 250 {
		step(&car, Control{gear = 0, clutch = 1}, DT_500HZ)
	}
	car.st.vel_global.x = 0.5
	car.st.vel_local.x = 0.5
	for i in 0 ..< 4 {
		spin := 0.5 / car.st.wheels[i].radius
		car.st.wheels[i].spin_vel = spin
		car.st.wheels[i].prespin_vel = spin
		car.st.wheels[i].axis_in.spin_vel = spin
	}
	min_v: f64 = 0.5
	for i in 0 ..< 2500 {
		step(&car, Control{gear = 0, clutch = 1}, DT_500HZ)
		min_v = min(min_v, car.st.vel_local.x)
	}
	// rolling resistance is tiny at this speed in the original model:
	// the car coasts, slowing slightly, never reversing or jittering
	testing.expectf(t, car.st.vel_local.x > 0.3 && car.st.vel_local.x < 0.5,
		"coasting slowly, v=%.4f", car.st.vel_local.x)
	testing.expectf(t, min_v > 0, "no backward runaway, min_v=%.4f", min_v)
	// light brake then brings it to a clean stop
	for i in 0 ..< 1500 {
		step(&car, Control{brake = 0.3, gear = 0, clutch = 1}, DT_500HZ)
	}
	testing.expectf(t, math.abs(car.st.vel_local.x) < 0.05,
		"braked to stop, v=%.4f", car.st.vel_local.x)

	// gentle reverse: clutch ramp, part throttle
	car2 := make_car()
	for i in 0 ..< 1500 {
		ctrl := Control{throttle = 0.3, gear = -1}
		if i < 100 {
			ctrl.throttle = 0
			ctrl.clutch = 1
		} else if i < 600 {
			ctrl.clutch = 1 - f64(i - 100) / 500.0
		}
		step(&car2, ctrl, DT_500HZ)
	}
	testing.expectf(t, car2.st.vel_local.x < -0.5 && car2.st.vel_local.x > -6,
		"reversing gently, v=%.2f", car2.st.vel_local.x)
	testing.expect(t, finite_car(&car2), "finite state in reverse")
}

Wall :: struct {
	dist: f64, // wall plane at y = dist, normal pointing -y
}

wall_query :: proc(userdata: rawptr, x, y: f64) -> Surface_Info {
	w := (^Wall)(userdata)
	s := flat_surface().flat
	s.has_barrier = true
	s.barrier_normal = {0, -1}
	s.barrier_dist = w.dist - y
	s.barrier_k_friction = 1.0
	s.barrier_k_rebound = 0.1
	s.barrier_k_damage = 1.0
	return s
}

// Slide sideways into a barrier at 8 m/s: no corner penetration,
// rebound, damage accumulated.
@(test)
test_wall_collision :: proc(t: ^testing.T) {
	wall := Wall{dist = 5}
	car: Car
	car.surface = Track_Surface {
		query = wall_query,
		userdata = &wall,
		flat = flat_surface().flat,
	}
	car_init(&car, cavallo_360_params(), 0, 0, 0)
	car.st.vel_global.y = 8
	max_corner_y: f64 = 0
	max_y: f64 = 0
	saw_collision := false
	for i in 0 ..< 1000 {
		step(&car, Control{gear = 0, clutch = 1}, DT_500HZ)
		for c in 0 ..< 4 {
			max_corner_y = max(max_corner_y, car.st.corner_pos[c].y)
		}
		max_y = max(max_y, car.st.pos.y)
		if car.st.collision & COLLISION != 0 {
			saw_collision = true
		}
	}
	fmt.printf("wall: max_y=%.3f max_corner_y=%.3f final vy=%.3f damage=%d\n",
		max_y, max_corner_y, car.st.vel_global.y, car.st.damage)
	testing.expect(t, saw_collision, "collision flagged")
	testing.expectf(t, max_corner_y <= 5 + 1e-6,
		"no penetration, max corner y=%.4f", max_corner_y)
	testing.expect(t, car.st.damage > 0, "damage accumulated")
	testing.expect(t, car.st.vel_global.y < 0, "rebounded away from wall")
	testing.expect(t, finite_car(&car), "finite state after wall hit")
}

// Steering at speed produces yaw and lateral motion, stays finite.
@(test)
test_turning :: proc(t: ^testing.T) {
	car := make_car()
	for i in 0 ..< 250 {
		step(&car, Control{gear = 0, clutch = 1}, DT_500HZ)
	}
	car.st.vel_global.x = 15
	car.st.vel_local.x = 15
	for i in 0 ..< 4 {
		spin := 15 / car.st.wheels[i].radius
		car.st.wheels[i].spin_vel = spin
		car.st.wheels[i].prespin_vel = spin
		car.st.wheels[i].axis_in.spin_vel = spin
	}
	for i in 0 ..< 1000 { // 2 s, steer left, part throttle, 3rd gear
		step(&car, Control{steer = 0.3, throttle = 0.4, gear = 3}, DT_500HZ)
	}
	testing.expect(t, finite_car(&car), "finite state while turning")
	testing.expectf(t, car.st.yaw > 0.1, "yawed left, yaw=%.3f", car.st.yaw)
	testing.expectf(t, car.st.pos.y > 1, "moved left, y=%.2f", car.st.pos.y)
	testing.expectf(t, car.st.vel_local.x > 5, "still moving, v=%.2f", car.st.vel_local.x)
}

// FWD and AWD drivetrain paths run and move the car.
@(test)
test_drive_types :: proc(t: ^testing.T) {
	for drive in ([?]Drive_Type{.FWD, .AWD}) {
		p := cavallo_360_params()
		p.drive_type = drive
		p.diffs[DIFF_FRONT] = p.diffs[DIFF_REAR]
		if drive == .AWD {
			// original 4WD layout: final drive ratio lives in the
			// central diff, front/rear diffs have ratio 1
			p.diffs[DIFF_FRONT].ratio = 1
			p.diffs[DIFF_REAR].ratio = 1
		}
		p.diffs[DIFF_CENTRAL] = Diff_Params {
			type = .Limited_Slip, ratio = 4.1, inertia = 0.05, efficiency = 0.98,
			bias = 0.1, d_tq_min = 0.05, d_tq_max = 0.8, d_slip_max = 0.3,
			lock_input_tq = 25, viscosity = 2,
		}
		car: Car
		car_init(&car, p, 0, 0, 0)
		for i in 0 ..< 1500 {
			ctrl := Control{throttle = 1, gear = 1}
			if i < 100 {
				ctrl.throttle = 0
				ctrl.clutch = 1
			} else if i < 600 {
				ctrl.clutch = 1 - f64(i - 100) / 500.0
			}
			step(&car, ctrl, DT_500HZ)
		}
		testing.expect(t, finite_car(&car), "finite state")
		testing.expectf(t, car.st.vel_local.x > 8,
			"%v accelerates, v=%.2f", drive, car.st.vel_local.x)
	}
}
