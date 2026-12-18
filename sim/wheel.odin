// wheel.odin — Pacejka magic-formula tire, ride height, wheel rotation.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/wheel.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Note: in SimWheelConfig the original adds brake.I to wheel inertia
// before SimBrakeConfig runs, i.e. adds 0; kept faithful (brake
// inertia is not included in wheel inertia).
package sim

import "core:math"

// SimWheelConfig. weight0 and axle xpos must already be set.
wheel_config :: proc(car: ^Car, index: int) {
	p := car.params.wheels[index]
	w := &car.st.wheels[index]

	w.mu = p.mu
	w.inertia = p.inertia // + brake inertia in original, but see header
	w.static_pos.y = p.ypos
	w.toe = p.toe
	w.camber = p.camber
	w.mass = p.mass
	w.op_load = p.op_load != 0 ? p.op_load : w.weight0 * 1.2

	if index % 2 == 1 {
		w.camber = -p.camber
	}
	w.cosax = math.cos(w.camber)
	w.sinax = math.sin(w.camber)

	lf_min := min(0.9, p.lf_min)
	lf_max := max(1.1, p.lf_max)
	w.lf_min = lf_min
	w.lf_max = lf_max

	r_factor := clamp(p.r_factor, 0.1, 1.0)
	e_factor := min(1.0, p.e_factor)

	patch_len := w.weight0 / (p.tire_width * p.pressure)
	if p.tire_height > 0 {
		w.radius = p.rim_diam / 2.0 + p.tire_height
	} else {
		w.radius = p.rim_diam / 2.0 + p.tire_width * p.tire_ratio
	}
	w.tire_spring_rate = w.weight0 /
		(w.radius * (1.0 - math.cos(math.asin(patch_len / (2.0 * w.radius)))))
	w.static_pos.x = car.params.axles[index / 2].xpos
	w.rel_pos = {w.static_pos.x, w.static_pos.y, 0}
	w.steer = 0

	w.susp = susp_config(p.susp, w.weight0, p.ride_height)
	w.rel_pos.z = w.radius - w.susp.x0
	brake_config(w, p.brake)

	w.mf_c = 2.0 - math.asin(r_factor) * 2.0 / math.PI
	w.mf_b = p.ca / w.mf_c
	w.mf_e = e_factor
	w.lf_k = math.ln((1.0 - lf_min) / (lf_max - lf_min))

	w.axis_fb.i += w.inertia
	w.axis_fb.spin_vel = 0
	w.axis_fb.tq = 0
	w.axis_fb.brk_tq = 0
	w.rel_vel = 0
	w.torques = {0, 0, 0}
	// rest travel: suspension starts at its static position
	w.susp.x = w.susp.x0
}

// SimWheelUpdateRide: suspension travel from body height over road.
wheel_update_ride :: proc(car: ^Car, index: int, dt: f64) {
	w := &car.st.wheels[index]
	w.surface = surface_at(car, w.pos.x, w.pos.y)
	w.z_road = w.surface.z

	// Wheel susp.x is not the wheel movement, look at susp_check_in,
	// it becomes there scaled with bellcrank, so we invert this here.
	// (original comment)
	prex_wheel := w.susp.x / w.susp.bellcrank
	new_susp_x := prex_wheel - w.rel_vel * dt
	max_extend := w.pos.z - w.z_road
	w.ride_height = max_extend

	if max_extend < new_susp_x {
		new_susp_x = max_extend
		w.rel_vel = 0
	} else if new_susp_x < w.susp.packers {
		w.rel_vel = 0
	}

	prex := w.susp.x
	w.susp.x = new_susp_x
	susp_check_in(&w.susp)
	w.susp.v = (prex - w.susp.x) / dt

	brake_update(car, w)

	// Option TCL (simuv4): after the last wheel, reset the engine
	// TCL command; wheel_update_force re-captures it this step.
	if car.params.features.tcl && index == 3 {
		car.st.engine.tcl_factor = 1
	}
}

// Pacejka magic formula magnitude, factored out of SimWheelUpdateForce
// for testing: F(s) before load/friction scaling, including the
// skid factor term.
pacejka_f :: proc(mf_b, mf_c, mf_e, s, skid_factor: f64) -> f64 {
	stmp := min(s, 150.0)
	bx := mf_b * stmp
	return math.sin(mf_c * math.atan(bx * (1.0 - mf_e) + mf_e * math.atan(bx))) *
		(1.0 + stmp * skid_factor)
}

// Load-sensitive friction coefficient (SimWheelUpdateForce).
wheel_mu :: proc(w: ^Wheel_State, fz: f64) -> f64 {
	return w.mu * (w.lf_min + (w.lf_max - w.lf_min) *
		math.exp(w.lf_k * fz / w.op_load))
}

// SimWheelUpdateForce
wheel_update_force :: proc(car: ^Car, index: int, dt: f64) {
	w := &car.st.wheels[index]
	w.state = 0

	// VERTICAL STUFF CONSIDERING SMALL PITCH AND ROLL ANGLES
	susp_update(&w.susp)
	w.state |= w.susp.state
	reaction_force: f64 = 0
	if w.state & SUSP_EXT == 0 {
		w.forces.z = w.axle_fz + w.susp.force
		reaction_force = w.forces.z
		w.rel_vel -= dt * w.susp.force / w.mass
		if w.forces.z < 0 {
			w.forces.z = 0
		}
	} else {
		if w.rel_vel < 0 {
			w.rel_vel = 0
		}
		w.rel_vel -= dt * w.susp.force / w.mass
		w.forces.z = 0
	}

	// update wheel coord, center relative to GC
	w.rel_pos.z = -w.susp.x / w.susp.bellcrank + w.radius

	// HORIZONTAL FORCES
	waz := w.steer + w.toe
	cos_a := math.cos(waz)
	sin_a := math.sin(waz)

	// tangent velocity
	vt := w.body_vel.x * cos_a + w.body_vel.y * sin_a
	v := math.sqrt(w.body_vel.x * w.body_vel.x + w.body_vel.y * w.body_vel.y)

	// slip angle
	sa: f64 = 0
	if v >= 0.000001 {
		sa = norm_pi_pi(math.atan2(w.body_vel.y, w.body_vel.x) - waz)
	}

	wrl := w.spin_vel * w.radius
	sx, sy: f64
	if w.state & SUSP_EXT != 0 {
		sx = 0
		sy = 0
	} else if v < 0.000001 {
		sx = wrl
		sy = 0
	} else {
		sx = (vt - wrl) / math.abs(vt)
		sy = math.sin(sa)
	}

	s := math.sqrt(sx * sx + sy * sy)

	// MAGIC FORMULA
	skid := skill_factor(SKID_FACTOR, car.params.skill_level)
	f := pacejka_f(w.mf_b, w.mf_c, w.mf_e, s, skid)
	mu := wheel_mu(w, w.forces.z)
	// temperature and degradation (simuv4)
	if car.params.features.tire_temp_deg {
		w.tire_cond = tire_condition(car.params.features, w.tire_temp, w.tread_depth)
		mu *= w.tire_cond
	}
	f *= w.forces.z * mu * w.surface.k_friction
	w.roll_res = w.forces.z * w.surface.k_roll_res

	fn, ft: f64 = 0, 0
	if s > 0.000001 {
		// wheel axis based
		ft -= f * sx / s
		fn -= f * sy / s
	}
	// reaction_force feeds the skid formula in features_wheel_force

	fn, w.pre_fn = relaxation2(fn, w.pre_fn)
	ft, w.pre_ft = relaxation2(ft, w.pre_ft)

	w.rel_yaw = waz
	w.forces.x = ft * cos_a - fn * sin_a
	w.forces.y = ft * sin_a + fn * cos_a
	w.spin_tq = ft * w.radius
	w.sa = sa
	w.sx = sx

	w.axis_fb.spin_vel = w.spin_vel
	w.axis_fb.tq = w.spin_tq
	w.axis_fb.brk_tq = w.brake_tq

	// SimuV4 tail: tire temp/wear, TCL capture, ABS factor
	feat := car.params.features
	if feat.tire_temp_deg || feat.tcl || feat.abs {
		features_wheel_force(car, index, sx, s, v, wrl, cos_a, sin_a,
			reaction_force, dt)
	}
}

// SimWheelUpdateRotation: gyroscopic torques and spin integration.
wheel_update_rotation :: proc(car: ^Car, dt: f64) {
	for i in 0 ..< 4 {
		w := &car.st.wheels[i]
		cosaz := math.cos(w.rel_yaw)
		sinaz := math.sin(w.rel_yaw)
		if i == 0 || i == 1 {
			w.torques.y = w.torques.x * sinaz
			w.torques.x = w.torques.x * cosaz
		} else {
			w.torques.x = 0
			w.torques.y = 0
		}
		deltan := -(w.axis_in.spin_vel - w.prespin_vel) * w.inertia / dt
		w.torques.x -= deltan * w.cosax * sinaz
		w.torques.y += deltan * w.cosax * cosaz
		w.torques.z = deltan * w.sinax
		// update rotation
		w.spin_vel, w.prespin_vel = relaxation2(w.axis_in.spin_vel, w.prespin_vel)
		w.rel_pitch = norm_pi_pi(w.rel_pitch + w.spin_vel * dt)
	}
	// Option TCL (simuv4): only the worst spinning wheel is braked
	if car.params.features.tcl {
		features_tcl_rotation_filter(car)
	}
}

// SimUpdateFreeWheels: undriven axle spin update.
update_free_wheels :: proc(car: ^Car, axle: int, dt: f64) {
	for i in axle * 2 ..< axle * 2 + 2 {
		w := &car.st.wheels[i]
		inertia := w.inertia + car.params.axles[axle].inertia / 2.0

		ndot := dt * w.spin_tq / inertia
		w.spin_vel -= ndot

		br_tq := -sign(w.spin_vel) * w.brake_tq
		ndot = dt * br_tq / inertia
		if math.abs(ndot) > math.abs(w.spin_vel) {
			ndot = -w.spin_vel
		}
		w.spin_vel += ndot
		w.axis_in.spin_vel = w.spin_vel
	}
}
