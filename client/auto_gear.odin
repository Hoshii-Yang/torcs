// Player automatic gearbox (iteration 2/3): RPM-based upshift/downshift,
// arcade brake-to-reverse at standstill, and temporary manual E/Q
// intervention pause. Shared by physthread_loop and step_physics_inline.
// Never touches car velocity directly: outputs only gear/pedal commands
// for the normal physics step. Autopilot (race.driver_control) never
// goes through here, so the golden path/hash is untouched.
package main

import "../sim"

Auto_Gear_State :: struct {
	brake_hold_s: f64, // continuous brake time at standstill in a forward gear
	pause_left_s: f64, // remaining manual-intervention auto-gear pause
}

// Upshift at 0.95 * limiter (autopilot uses 8300/8500 ~ 0.976): slightly
// earlier so player cars shift before the rev-cut stumble.
// Downshift at 0.42 * limiter (autopilot 3800/8500 ~ 0.447): a bit lower
// keeps revs above idle after a downshift and reduces hunting on lift-off.
AUTO_GEAR_UP_FRAC      :: 0.95
AUTO_GEAR_DOWN_FRAC    :: 0.42
AUTO_GEAR_STOP_SPEED   :: 0.5  // |vel_local.x| m/s treated as standstill
AUTO_GEAR_REV_HOLD_S   :: 0.3  // brake hold before engaging reverse (anti-tap)
AUTO_GEAR_REV_BRAKE_IN :: 0.5  // pedal threshold for reverse/brake decisions
AUTO_GEAR_PAUSE_S      :: 3.0  // E/Q manual shift pauses auto takeover

// Pure automatic gearbox decision for one 500 Hz step. Mutates only st
// timers. Returns new requested gear and mapped throttle/brake.
auto_gear_step :: proc(st: ^Auto_Gear_State, gear, trans_gear, gear_max: int,
	rads, limiter, vel_x, throttle_in, brake_in, dt: f64) -> (out_gear: int, out_throttle: f64, out_brake: f64) {
	out_gear = gear
	out_throttle = throttle_in
	out_brake = brake_in
	if st.pause_left_s > 0 {
		st.pause_left_s = max(0, st.pause_left_s - dt)
	}

	if gear < 0 {
		// Reverse: S/brake pedal is reverse throttle; W/throttle pedal
		// brakes while rolling and returns to 1st once stopped.
		st.brake_hold_s = 0
		if throttle_in > AUTO_GEAR_REV_BRAKE_IN {
			out_throttle = 0
			out_brake = throttle_in
			if abs(vel_x) < AUTO_GEAR_STOP_SPEED {
				out_gear = 1
			}
		} else {
			out_throttle = brake_in
			out_brake = 0
		}
		return
	}

	// Forward (or neutral) gear: brake held at standstill engages R.
	if abs(vel_x) < AUTO_GEAR_STOP_SPEED && brake_in > AUTO_GEAR_REV_BRAKE_IN {
		st.brake_hold_s += dt
		if st.brake_hold_s >= AUTO_GEAR_REV_HOLD_S {
			out_gear = -1
			out_throttle = brake_in
			out_brake = 0
			st.brake_hold_s = 0
			return
		}
	} else {
		st.brake_hold_s = 0
	}

	if st.pause_left_s > 0 { return }

	// After manual downshift into neutral, resume in 1st.
	if gear == 0 {
		out_gear = 1
		return
	}
	// Only request another shift once the gearbox has reached the
	// requested gear (prevents multi-gear jump skips mid-shift).
	if trans_gear != gear { return }

	up_rpm := limiter * AUTO_GEAR_UP_FRAC
	down_rpm := limiter * AUTO_GEAR_DOWN_FRAC
	if rads > up_rpm && gear < gear_max {
		out_gear = gear + 1
	} else if rads < down_rpm && gear > 1 {
		out_gear = gear - 1
	}
	return
}

// Shared non-autopilot control builder for both physics paths.
player_gear_step :: proc(sess: ^Session, ctrl_tmpl: sim.Control, auto_gear: bool) -> sim.Control {
	ctrl := ctrl_tmpl
	if !auto_gear {
		ctrl.gear = sess.gear
		return ctrl
	}
	g, th, br := auto_gear_step(&sess.auto_st, sess.gear, sess.car.st.trans.gear,
		sess.gear_max, sess.car.st.engine.rads, sess.car.params.engine.revs_limiter,
		sess.car.st.vel_local.x, ctrl_tmpl.throttle, ctrl_tmpl.brake, sim.DT_500HZ)
	sess.gear = g
	ctrl.gear = g
	ctrl.throttle = th
	ctrl.brake = br
	return ctrl
}

// Inline-path manual shift (E/Q, gamepad, touch): same clamp as before,
// plus the temporary auto-takeover pause used by the physics thread.
session_shift_gear :: proc(sess: ^Session, delta: int) {
	sess.gear = clamp(sess.gear + delta, -1, sess.gear_max)
	sess.auto_st.pause_left_s = AUTO_GEAR_PAUSE_S
}
