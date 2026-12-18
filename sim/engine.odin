// engine.odin — torque curve, rev limiter, engine braking, rpm coupling.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/engine.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Difference: exhaust pressure / smoke (visual only, uses rand()) is
// not ported. The last torque-curve segment in the original divides
// by zero (duplicated end point, NaN coefficients that are never
// selected); here its slope is set to 0 instead.
package sim

import "core:math"

// SimEngineConfig
engine_config :: proc(car: ^Car) {
	p := car.params.engine
	e := &car.st.engine
	e.revs_limiter = p.revs_limiter
	e.revs_max = p.revs_max
	e.i_joint = p.inertia
	e.tq_response = 0
	e.curve_nb_pts = clamp(p.curve_nb_pts, 0, MAX_CURVE_PTS)

	max_tq: f64 = 0
	e.max_pw = 0
	e.rpm_max_tq = 0
	e.rpm_max_pw = 0
	e.tq_at_max_pw = 0
	for i in 0 ..< e.curve_nb_pts {
		// edesc[i+1]: the segment ending at the next point; the
		// original appends a duplicate of the last point.
		next := min(i + 1, e.curve_nb_pts - 1)
		data := &e.curve[i]
		data.rads = p.curve_rads[next]
		if data.rads >= p.tickover && p.curve_tq[next] > max_tq &&
		   data.rads < e.revs_limiter {
			max_tq = p.curve_tq[next]
			e.rpm_max_tq = data.rads
		}
		if data.rads >= p.tickover && data.rads * p.curve_tq[next] > e.max_pw &&
		   data.rads < e.revs_limiter {
			e.tq_at_max_pw = p.curve_tq[next]
			e.max_pw = data.rads * p.curve_tq[next]
			e.rpm_max_pw = data.rads
		}
		drads := p.curve_rads[next] - p.curve_rads[i]
		if drads != 0 {
			data.a = (p.curve_tq[next] - p.curve_tq[i]) / drads
		} else {
			data.a = 0 // original: NaN, never selected (see header)
		}
		data.b = p.curve_tq[i] - data.a * p.curve_rads[i]
	}
	e.max_tq = max_tq
	e.rads = p.tickover

	// check engine brake
	brake_coeff := max(p.brake_coeff, 0)
	e.brake_coeff = brake_coeff * max_tq
	// sanity check of rev limits
	if e.curve_nb_pts > 0 && e.revs_max > e.curve[e.curve_nb_pts - 1].rads {
		e.revs_max = e.curve[e.curve_nb_pts - 1].rads
	}
	if e.revs_limiter > e.revs_max {
		e.revs_limiter = e.revs_max
	}
}

// Torque on the curve at the given rads (the lookup loop of
// SimEngineUpdateTq, factored out for testing).
engine_curve_tq :: proc(car: ^Car, rads: f64) -> f64 {
	e := &car.st.engine
	for i in 0 ..< e.curve_nb_pts {
		if rads < e.curve[i].rads {
			return rads * e.curve[i].a + e.curve[i].b
		}
	}
	return 0
}

// SimEngineUpdateTq: update torque output with rpm and throttle.
engine_update_tq :: proc(car: ^Car, ctrl: ^Control, dt: f64) {
	p := car.params.engine
	e := &car.st.engine
	trans := &car.st.trans

	if car.st.fuel <= 0 {
		e.rads = 0
		e.tq = 0
		return
	}

	// set clutch on when engine revs too low
	if e.rads < p.tickover {
		trans.clutch_state = .Applied
		trans.clutch_transfer = 0
	}

	e.rads = min(e.rads, e.revs_max)
	eng_brk_k := p.brake_lin_coeff * e.rads

	if e.rads < p.tickover || (e.rads == p.tickover && ctrl.throttle <= 1e-6) {
		e.tq = 0
		e.rads = p.tickover
	} else {
		tq_max := engine_curve_tq(car, e.rads)
		// Option TCL (simuv4): cap engine torque when a driven
		// wheel spins; tcl_factor set in wheel_update_force.
		if car.params.features.tcl {
			tq_max *= clamp(e.tcl_factor, 0, 1)
		}
		alpha := ctrl.throttle
		if e.rads > e.revs_limiter {
			alpha = 0 // rev limiter cuts the throttle
		}
		tq_cur := (tq_max + eng_brk_k) * alpha
		e.tq = tq_cur - eng_brk_k
		if alpha <= 1e-6 {
			e.tq -= e.brake_coeff
		}

		cons := tq_cur * 0.75
		if cons > 0 {
			car.st.fuel -= cons * e.rads * p.fuel_cons * 0.0000001 * dt
		}
		car.st.fuel = max(car.st.fuel, 0)
	}
}

// SimEngineUpdateRpm: update engine rpm with wheels rpm.
// Returns axle rpm for wheel update, 0 if no wheel update.
engine_update_rpm :: proc(car: ^Car, axle_rpm: f64, dt: f64) -> f64 {
	p := car.params.engine
	e := &car.st.engine
	trans := &car.st.trans

	if car.st.fuel <= 0 {
		e.rads = 0
		trans.clutch_state = .Applied
		trans.clutch_transfer = 0
		return 0
	}

	freerads := e.rads + e.tq / p.inertia * dt

	// This is a method for the joint torque that the engine experiences
	// to be changed smoothly and not instantaneously.
	// The closest alpha is to 1, the faster the transition is.
	// (original comment)
	transfer: f64 = 0
	ttq: f64 = 0
	i_response := car.st.diffs[0].fb_axis.i + car.st.diffs[1].fb_axis.i
	e.tq_response = 0
	d_i := math.abs(trans.cur_i - e.i_joint)
	sd_i := d_i
	// limit the difference to avoid model instability
	if sd_i > 1.0 {
		sd_i = 1.0
	}
	alpha :: 0.1 // transition coefficient
	e.i_joint = e.i_joint * (1.0 - alpha) + alpha * trans.cur_i

	// only use these values when the clutch is engaged or the gear
	// has changed. (original comment)
	if trans.clutch_transfer > 0.01 && trans.gear != 0 {
		tv := trans.clutch_transfer
		transfer = tv * tv * tv * tv
		ttq = d_i * math.tanh(0.01 * (axle_rpm * trans.cur_overall_ratio * transfer +
			freerads * (1.0 - transfer) - e.rads)) * 100.0
		e.rads = (1.0 - sd_i) * (axle_rpm * trans.cur_overall_ratio * transfer +
			freerads * (1.0 - transfer)) + sd_i * (e.rads + ttq * dt / p.inertia)
		if e.rads < 0 {
			e.rads = 0
			e.tq = 0
		}
	} else {
		e.rads = freerads
	}
	if e.rads < p.tickover {
		e.rads = p.tickover
		e.tq = 0
	} else if e.rads > e.revs_max {
		e.rads = e.revs_max
		if trans.clutch_transfer > 0.01 &&
		   (trans.cur_overall_ratio > 0.01 || trans.cur_overall_ratio < -0.01) {
			return e.revs_max / trans.cur_overall_ratio
		}
		return 0
	}

	if trans.cur_overall_ratio != 0 && i_response > 0 {
		return axle_rpm - sd_i * ttq * trans.cur_overall_ratio * dt / i_response
	}
	return 0
}
