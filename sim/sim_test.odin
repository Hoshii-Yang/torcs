// sim_test.odin — unit tests for the SimuV2.1 port.
//
// Expected values are hand-computed from the original formulas and
// the sc-cavallo-360 XML parameters (see cavallo.odin), not copied
// from the implementation's output, except integration bounds which
// are sanity ranges.
package sim

import "core:fmt"
import "core:math"
import "core:testing"

approx :: proc(t: ^testing.T, got, want, rel_tol: f64, what: string) {
	testing.expectf(
		t,
		math.abs(got - want) <= rel_tol * max(math.abs(want), 1e-12),
		"%s: got %.10g want %.10g (rel tol %g)",
		what,
		got,
		want,
		rel_tol,
	)
}

make_car :: proc() -> Car {
	car: Car
	car_init(&car, cavallo_360_params(), 0, 0, 0)
	return car
}

@(test)
test_config_geometry :: proc(t: ^testing.T) {
	car := make_car()
	// axle xpos 1.22 / -1.40, fr rep 0.44: statGC.x = 1.22*.44-1.40*.56
	approx(t, car.st.stat_gc.x, -0.2472, 1e-9, "stat_gc.x")
	// rel_pos x/y stay in model coords (axle xpos/ypos), NOT shifted
	// by statGC: renderer places the model at pos.z-statGC.z and
	// hangs the wheels at rel_pos. static_pos is the GC-relative one.
	approx(t, car.st.wheels[FRNT_RGT].rel_pos.x, 1.22, 1e-12, "front rel_pos.x (model)")
	approx(t, car.st.wheels[FRNT_LFT].rel_pos.x, 1.22, 1e-12, "front-left rel_pos.x (model)")
	approx(t, car.st.wheels[REAR_RGT].rel_pos.x, -1.40, 1e-12, "rear rel_pos.x (model)")
	approx(t, car.st.wheels[REAR_LFT].rel_pos.x, -1.40, 1e-12, "rear-left rel_pos.x (model)")
	approx(t, car.st.wheels[FRNT_RGT].static_pos.x, 1.22 - (-0.2472), 1e-9,
		"front static_pos.x (GC-relative)")
	approx(t, car.st.wheelbase, 2.62, 1e-9, "wheelbase")
	approx(t, car.st.wheels[FRNT_RGT].radius, 0.2413 + 0.225 * 0.35, 1e-9, "front radius")
	approx(t, car.st.wheels[REAR_RGT].radius, 0.2413 + 0.285 * 0.35, 1e-9, "rear radius")
	sum_w: f64 = 0
	for i in 0 ..< 4 {
		sum_w += car.st.wheels[i].weight0
	}
	approx(t, sum_w, 1360 * G, 1e-9, "sum weight0")
	approx(t, car.st.wheels[REAR_RGT].weight0, 3734.37232, 1e-6, "rear weight0")
	testing.expect(t, car.st.trans.gear_max == 6, "gear_max")
	testing.expect(t, car.st.trans.gear_min == -1, "gear_min")
	approx(t, car.st.trans.overall_ratio[2], 3.6 * 4.1, 1e-12, "overall ratio 1st")
	approx(t, car.st.trans.overall_ratio[0], -3.0 * 4.1, 1e-12, "overall ratio reverse")
}

@(test)
test_engine_curve :: proc(t: ^testing.T) {
	car := make_car()
	// piecewise linear between XML data points
	approx(t, engine_curve_tq(&car, 500 * RPM), 233.3, 1e-9, "tq@500rpm")
	approx(t, engine_curve_tq(&car, 4750 * RPM), 373.0, 1e-9, "tq@4750rpm (peak)")
	approx(t, engine_curve_tq(&car, 5375 * RPM), 371.8, 1e-9, "tq@5375rpm")
	approx(t, engine_curve_tq(&car, 8500 * RPM), 351.6, 1e-9, "tq@8500rpm")
	approx(t, car.st.engine.max_tq, 373.0, 1e-12, "max_tq")
	approx(t, car.st.engine.rpm_max_tq, 4750 * RPM, 1e-12, "rpm_max_tq")
}

@(test)
test_engine_tq_and_limiter :: proc(t: ^testing.T) {
	car := make_car()
	ctrl := Control{throttle = 1}
	// at tickover, full throttle: curve(900rpm)=200+66.6*0.9, engine
	// brake cancels (tq=(curve+engbrk)*1-engbrk)
	car.st.engine.rads = 900 * RPM
	engine_update_tq(&car, &ctrl, DT_500HZ)
	approx(t, car.st.engine.tq, 259.94, 1e-6, "tq at tickover full throttle")
	// no throttle at tickover: tq 0, rads held
	ctrl.throttle = 0
	engine_update_tq(&car, &ctrl, DT_500HZ)
	testing.expect(t, car.st.engine.tq == 0, "tq 0 at tickover no throttle")
	// above limiter (8500): throttle cut, tq = -brakeLin*rads - brakeCoeff*maxTq
	ctrl.throttle = 1
	car.st.engine.rads = 8600 * RPM
	engine_update_tq(&car, &ctrl, DT_500HZ)
	approx(t, car.st.engine.tq, -62.133595761162965, 1e-9, "limiter tq")
	// closed throttle at 6000 rpm: tq = -engbrk - brakeCoeff*maxTq
	ctrl.throttle = 0
	car.st.engine.rads = 6000 * RPM
	engine_update_tq(&car, &ctrl, DT_500HZ)
	approx(t, car.st.engine.tq, -(0.04 * 6000 * RPM) - 0.07 * 373, 1e-9, "engine braking tq")
}

@(test)
test_engine_free_rev_limiter :: proc(t: ^testing.T) {
	car := make_car()
	max_rads: f64 = 0
	for i in 0 ..< 1000 { // 2 s, neutral, clutch pressed, full throttle
		step(&car, Control{throttle = 1, clutch = 1, gear = 0}, DT_500HZ)
		max_rads = max(max_rads, car.st.engine.rads)
	}
	testing.expect(t, max_rads <= car.st.engine.revs_max + 1e-9, "never above revs_max")
	testing.expectf(t, car.st.engine.rads > 8000 * RPM,
		"bouncing on limiter, got %.0f rpm", car.st.engine.rads / RPM)
	testing.expect(t, math.abs(car.st.vel_local.x) < 0.01, "car stays put in neutral")
}

@(test)
test_gearbox_shift :: proc(t: ^testing.T) {
	car := make_car()
	// select 1st with clutch pressed, wait out the shift time
	for i in 0 ..< 100 {
		step(&car, Control{clutch = 1, gear = 1}, DT_500HZ)
	}
	testing.expect(t, car.st.trans.gear == 1, "in 1st")
	testing.expect(t, car.st.trans.clutch_state == .Released, "clutch released after shift time")
	approx(t, car.st.trans.cur_overall_ratio, 14.76, 1e-12, "cur ratio 1st")
	// invalid gear ignored
	for i in 0 ..< 10 {
		step(&car, Control{clutch = 1, gear = 7}, DT_500HZ)
	}
	testing.expect(t, car.st.trans.gear == 1, "gear 7 ignored")
	// reverse accepted, then back to neutral (no shift time)
	for i in 0 ..< 100 {
		step(&car, Control{clutch = 1, gear = -1}, DT_500HZ)
	}
	testing.expect(t, car.st.trans.gear == -1, "in reverse")
	step(&car, Control{clutch = 1, gear = 0}, DT_500HZ)
	testing.expect(t, car.st.trans.gear == 0, "in neutral")
	testing.expect(t, car.st.trans.clutch_time_to_release == 0, "neutral shift is instant")
}

@(test)
test_pacejka :: proc(t: ^testing.T) {
	car := make_car()
	w := &car.st.wheels[REAR_RGT]
	// mfC = 2 - asin(0.35)*2/pi, mfB = 22/mfC, mfE = 0.86
	approx(t, w.mf_c, 1.7723631653919705, 1e-12, "mf_c")
	approx(t, w.mf_b, 12.41280592464499, 1e-12, "mf_b")
	approx(t, w.mf_e, 0.86, 1e-12, "mf_e")
	// hand-computed magic formula values, skid factor 0 (pro)
	cases := [][2]f64 {
		{0.01, 0.2162111426049501},
		{0.05, 0.7900821552774157},
		{0.1, 0.9731574635191602},
		{0.2, 0.9954758299069493},
		{0.5, 0.9131925152472581},
		{1.0, 0.7982512536381373},
	}
	for c in cases {
		approx(t, pacejka_f(w.mf_b, w.mf_c, w.mf_e, c.x, 0), c.y, 1e-6,
			fmt.tprintf("pacejka s=%g", c.x))
	}
	// load-sensitive mu at static rear load
	approx(t, wheel_mu(w, w.weight0), 1.3063000145666677, 1e-9, "mu at static load")
	// more load -> less mu (load sensitivity)
	testing.expect(t, wheel_mu(w, 2 * w.weight0) < wheel_mu(w, w.weight0),
		"mu decreases with load")
}

@(test)
test_susp_static_and_damper :: proc(t: ^testing.T) {
	car := make_car()
	w := &car.st.wheels[FRNT_RGT]
	// at static travel spring force = static load
	w.susp.x = w.susp.x0
	approx(t, spring_force(&w.susp), w.weight0, 1e-9, "spring force at x0")
	// damper: slow bump 7000*0.05, fast bump 2500*0.2+(7000-2500)*0.1,
	// slow rebound -14000*0.05
	w.susp.v = 0.05
	approx(t, damper_force(&w.susp), 350, 1e-9, "damper slow bump")
	w.susp.v = 0.2
	approx(t, damper_force(&w.susp), 950, 1e-9, "damper fast bump")
	w.susp.v = -0.05
	approx(t, damper_force(&w.susp), -700, 1e-9, "damper slow rebound")

	// settle at rest: total vertical force balances total weight
	for i in 0 ..< 1000 {
		step(&car, Control{gear = 0}, DT_500HZ)
	}
	sum_fz: f64 = 0
	for i in 0 ..< 4 {
		sum_fz += car.st.wheels[i].forces.z
		testing.expectf(t, car.st.wheels[i].susp.x > 0.08 && car.st.wheels[i].susp.x < 0.101,
			"wheel %d static travel %.4f", i, car.st.wheels[i].susp.x)
	}
	approx(t, sum_fz, (1360 + car.st.fuel) * G, 0.01, "static force balance")
	testing.expect(t, math.abs(car.st.pos.x) < 1e-9 && math.abs(car.st.pos.y) < 1e-9,
		"idle car does not drift")
}

@(test)
test_aero :: proc(t: ^testing.T) {
	car := make_car()
	for i in 0 ..< 4 {
		car.st.wheels[i].ride_height = 0.1
	}
	car.st.vel_local.x = 20
	aero_update(&car)
	approx(t, car.st.aero.drag, -160.992, 1e-9, "drag at 20 m/s")
	approx(t, car.st.aero.lift[0], -303.6856840297562, 1e-9, "front lift at 20 m/s")
	lift20 := car.st.aero.lift[0]
	car.st.vel_local.x = 40
	aero_update(&car)
	approx(t, car.st.aero.lift[0] / lift20, 4.0, 1e-12, "lift scales with v^2")
	approx(t, car.st.aero.drag, -160.992 * 4, 1e-9, "drag scales with v^2")
}

@(test)
test_differential :: proc(t: ^testing.T) {
	car := make_car()
	// fabricated axes, first=false (no engine coupling)
	mk :: proc(spin, tq, i: f64) -> Dyn_Axis {
		return Dyn_Axis{spin_vel = spin, tq = tq, i = i}
	}
	// LSD: right wheel slower (10 vs 20), input torque such that
	// drTq = 1000 after efficiency: slower wheel gets more torque.
	d := &car.st.diffs[DIFF_REAR]
	d.in_axis.tq = 1000 / d.efficiency
	in0, in1 := mk(10, 0, 2), mk(20, 0, 2)
	out0, out1 := mk(0, 0, 2), mk(0, 0, 2)
	differential_update(&car, DIFF_REAR, false, DT_500HZ, {&in0, &in1}, {&out0, &out1})
	testing.expectf(t, out0.spin_vel - 10 > out1.spin_vel - 20,
		"LSD biases slower wheel: d0=%g d1=%g", out0.spin_vel - 10, out1.spin_vel - 20)

	// Free diff: spider transfers reaction difference.
	car.st.diffs[DIFF_FRONT].type = .Free
	car.st.diffs[DIFF_FRONT].efficiency = 1
	car.st.diffs[DIFF_FRONT].in_axis.tq = 1000
	in0, in1 = mk(10, 100, 2), mk(10, 0, 2)
	out0, out1 = mk(0, 0, 2), mk(0, 0, 2)
	differential_update(&car, DIFF_FRONT, false, DT_500HZ, {&in0, &in1}, {&out0, &out1})
	// dr0 = 500 + (0-100) = 400, ndot0 = dt*(400-100)/2
	approx(t, out0.spin_vel, 10 + DT_500HZ * 300 / 2, 1e-12, "free diff out0")
	// dr1 = 500 - (0-100) = 600, ndot1 = dt*(600-0)/2
	approx(t, out1.spin_vel, 10 + DT_500HZ * 600 / 2, 1e-12, "free diff out1")

	// Spool: both outputs locked to same spin.
	car.st.diffs[DIFF_FRONT].type = .Spool
	in0, in1 = mk(10, 0, 2), mk(20, 0, 2)
	out0, out1 = mk(0, 0, 2), mk(0, 0, 2)
	differential_update(&car, DIFF_FRONT, false, DT_500HZ, {&in0, &in1}, {&out0, &out1})
	testing.expect(t, out0.spin_vel == out1.spin_vel, "spool locks outputs")
	approx(t, out0.spin_vel, 10 + DT_500HZ * 1000 / 4, 1e-12, "spool spin")
}

@(test)
test_steer_ackermann :: proc(t: ^testing.T) {
	car := make_car()
	for i in 0 ..< 500 { // 1 s full left lock; rate 120 deg/s, lock 45 deg
		step(&car, Control{steer = 1, gear = 0}, DT_500HZ)
	}
	approx(t, car.st.steer, 45 * DEG, 1e-9, "steer at lock")
	// Original Ackermann formula with this car's data: wheeltrack
	// comes out negative (-1.644, right wheels have negative ypos),
	// so steer2 = atan2(wheelbase*tan, wheelbase-tan*wheeltrack)
	// is smaller than steer. Faithful to upstream; see car.odin.
	approx(t, car.st.wheeltrack, -1.644, 1e-9, "wheeltrack (original sign)")
	testing.expect(t, car.st.wheels[FRNT_RGT].steer < car.st.wheels[FRNT_LFT].steer,
		"right wheel gets steer2 < steer")
	approx(t, car.st.wheels[FRNT_LFT].steer, 45 * DEG, 1e-9, "left wheel at lock")
}
