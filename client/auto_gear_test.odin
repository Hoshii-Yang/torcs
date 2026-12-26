package main

import "core:testing"
import "../sim"

@(test)
test_auto_gear_up_down_and_bounds :: proc(t: ^testing.T) {
	limiter := 8500.0 * (2 * 3.141592653589793 / 60)
	st: Auto_Gear_State
	// Upshift above 0.95 * limiter, one gear at a time.
	g, th, br := auto_gear_step(&st, 2, 2, 6, limiter * 0.96, limiter, 20, 1, 0, sim.DT_500HZ)
	testing.expect(t, g == 3 && th == 1 && br == 0)
	// At max gear never shifts higher.
	g, _, _ = auto_gear_step(&st, 6, 6, 6, limiter * 1.1, limiter, 60, 1, 0, sim.DT_500HZ)
	testing.expect(t, g == 6)
	// Below 0.95 but above 0.42 holds gear.
	g, _, _ = auto_gear_step(&st, 3, 3, 6, limiter * 0.60, limiter, 30, 1, 0, sim.DT_500HZ)
	testing.expect(t, g == 3)
	// Downshift below 0.42 * limiter, never below 1 from RPM.
	g, _, _ = auto_gear_step(&st, 3, 3, 6, limiter * 0.40, limiter, 15, 0.2, 0, sim.DT_500HZ)
	testing.expect(t, g == 2)
	g, _, _ = auto_gear_step(&st, 1, 1, 6, limiter * 0.1, limiter, 2, 0, 0, sim.DT_500HZ)
	testing.expect(t, g == 1)
}

@(test)
test_auto_gear_no_skip_while_trans_busy :: proc(t: ^testing.T) {
	limiter := 8500.0
	st: Auto_Gear_State
	// Requested 2 but gearbox still in 1: must not chain-shift to 3.
	g, _, _ := auto_gear_step(&st, 2, 1, 6, limiter * 0.99, limiter, 20, 1, 0, sim.DT_500HZ)
	testing.expect(t, g == 2)
	// Once gearbox reaches 2 it may upshift again.
	g, _, _ = auto_gear_step(&st, 2, 2, 6, limiter * 0.99, limiter, 25, 1, 0, sim.DT_500HZ)
	testing.expect(t, g == 3)
}

@(test)
test_auto_gear_reverse_entry_and_exit :: proc(t: ^testing.T) {
	limiter := 8500.0
	st: Auto_Gear_State
	// Partial brake hold (0.2s) then release: timer resets, no reverse.
	gear := 1
	for _ in 0 ..< 100 {
		gear, _, _ = auto_gear_step(&st, gear, gear, 6, 1000, limiter, 0.1, 0, 1, sim.DT_500HZ)
	}
	testing.expect(t, gear == 1)
	gear, _, _ = auto_gear_step(&st, gear, gear, 6, 1000, limiter, 0.1, 0, 0, sim.DT_500HZ)
	for _ in 0 ..< 100 {
		gear, _, _ = auto_gear_step(&st, gear, gear, 6, 1000, limiter, 0.1, 0, 1, sim.DT_500HZ)
	}
	testing.expect(t, gear == 1)

	// Keep holding brake past 0.3s total -> gear -1, brake becomes throttle.
	th, br: f64
	for _ in 0 ..< 60 {
		gear, th, br = auto_gear_step(&st, gear, gear, 6, 1000, limiter, 0.1, 0, 1, sim.DT_500HZ)
	}
	testing.expect(t, gear == -1 && th > 0.5 && br == 0)

	// Moving above 0.5 m/s with brake held must NOT enter reverse.
	st2: Auto_Gear_State
	g2 := 1
	for _ in 0 ..< 300 {
		g2, _, _ = auto_gear_step(&st2, g2, g2, 6, 1000, limiter, 1.2, 0, 1, sim.DT_500HZ)
	}
	testing.expect(t, g2 == 1)

	// In reverse while rolling backwards, throttle pedal brakes (stays in R).
	g2, th, br = auto_gear_step(&st2, -1, -1, 6, 2000, limiter, -4.0, 1, 0, sim.DT_500HZ)
	testing.expect(t, g2 == -1 && th == 0 && br == 1)
	// Brake pedal in reverse drives backwards, gear stays -1.
	_, th, br = auto_gear_step(&st2, -1, -1, 6, 2000, limiter, -4.0, 0, 0.7, sim.DT_500HZ)
	testing.expect(t, abs(th - 0.7) < 1e-9 && br == 0)
	// Once near standstill, throttle pedal returns to 1st without lurch.
	g2, th, br = auto_gear_step(&st2, -1, -1, 6, 1000, limiter, -0.2, 1, 0, sim.DT_500HZ)
	testing.expect(t, g2 == 1 && th == 0 && br == 1)
}

@(test)
test_auto_gear_manual_pause_and_manual_mode :: proc(t: ^testing.T) {
	sess: Session
	sess.gear_max = 6
	sess.gear = 2
	sess.car.st.trans.gear = 2
	sess.car.params.engine.revs_limiter = 8500
	sess.car.st.engine.rads = 8400 // above upshift threshold

	// Manual shift E (+1) sets 3s pause and suppresses auto upshift.
	session_shift_gear(&sess, 1)
	testing.expect(t, sess.gear == 3)
	for _ in 0 ..< 100 {
		c := player_gear_step(&sess, sim.Control{throttle = 1}, true)
		testing.expect(t, c.gear == 3)
	}
	// Reverse mapping works even during the manual pause.
	sess.gear = -1
	c := player_gear_step(&sess, sim.Control{brake = 0.8}, true)
	testing.expect(t, c.throttle == 0.8 && c.brake == 0 && sess.gear == -1)

	// Advance remaining pause, then auto resumes in forward gear.
	sess.gear = 2
	sess.car.st.trans.gear = 2
	steps := int((AUTO_GEAR_PAUSE_S - 0.2) / sim.DT_500HZ) + 2
	for _ in 0 ..< steps {
		c = player_gear_step(&sess, sim.Control{throttle = 1}, true)
	}
	testing.expect(t, sess.gear == 3)

	// auto_gear=false leaves gear and pedals exactly as manual input.
	sess.auto_st = {}
	sess.gear = 2
	c = player_gear_step(&sess, sim.Control{throttle = 1, brake = 0.5}, false)
	testing.expect(t, sess.gear == 2 && c.gear == 2 && c.throttle == 1 && c.brake == 0.5)
}
