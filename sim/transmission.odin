// transmission.odin — gearbox, clutch and driveshaft.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/transmission.cpp,
// originally TORCS, copyright (C) 2001 by Eric Espie <Eric.Espie@torcs.org>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
package sim

// Differential indices (original TRANS_FRONT_DIFF etc).
DIFF_FRONT :: 0
DIFF_REAR :: 1
DIFF_CENTRAL :: 2

// The differential the gearbox drives, by drive type.
driven_diff :: proc(car: ^Car) -> int {
	switch car.params.drive_type {
	case .RWD:
		return DIFF_REAR
	case .FWD:
		return DIFF_FRONT
	case .AWD:
		return DIFF_CENTRAL
	}
	return DIFF_REAR
}

wheel_axes :: proc(car: ^Car, axle: int) -> (in_axes, out_axes: [2]^Dyn_Axis) {
	for j in 0 ..< 2 {
		in_axes[j] = &car.st.wheels[axle * 2 + j].axis_fb
		out_axes[j] = &car.st.wheels[axle * 2 + j].axis_in
	}
	return
}

// SimTransmissionConfig
transmission_config :: proc(car: ^Car) {
	trans := &car.st.trans

	f_ratio: f64 = 0
	switch car.params.drive_type {
	case .RWD:
		in_i := car.st.wheels[REAR_RGT].axis_fb.i + car.st.wheels[REAR_LFT].axis_fb.i
		differential_config(car, DIFF_REAR, in_i)
		f_ratio = car.st.diffs[DIFF_REAR].ratio
	case .FWD:
		in_i := car.st.wheels[FRNT_RGT].axis_fb.i + car.st.wheels[FRNT_LFT].axis_fb.i
		differential_config(car, DIFF_FRONT, in_i)
		f_ratio = car.st.diffs[DIFF_FRONT].ratio
	case .AWD:
		front_i := car.st.wheels[FRNT_RGT].axis_fb.i + car.st.wheels[FRNT_LFT].axis_fb.i
		rear_i := car.st.wheels[REAR_RGT].axis_fb.i + car.st.wheels[REAR_LFT].axis_fb.i
		differential_config(car, DIFF_FRONT, front_i)
		differential_config(car, DIFF_REAR, rear_i)
		central_i := car.st.diffs[DIFF_FRONT].fb_axis.i + car.st.diffs[DIFF_REAR].fb_axis.i
		differential_config(car, DIFF_CENTRAL, central_i)
		f_ratio = car.st.diffs[DIFF_CENTRAL].ratio
	}

	trans.gear_max = 0
	for i := MAX_GEARS - 1; i >= 0; i -= 1 {
		g := car.params.gears[i]
		if trans.gear_max == 0 && g.ratio != 0 {
			trans.gear_max = i - 1
		}
		if g.ratio == 0 {
			trans.overall_ratio[i] = 0
			trans.free_i[i] = 0
			trans.drive_i[i] = 0
			trans.gear_eff[i] = 1.0
			continue
		}
		trans.overall_ratio[i] = g.ratio * f_ratio
		trans.drive_i[i] = (car.params.engine.inertia + g.inertia) *
			(g.ratio * g.ratio * f_ratio * f_ratio)
		trans.free_i[i] = g.inertia * (g.ratio * g.ratio * f_ratio * f_ratio)
		trans.gear_eff[i] = clamp(g.efficiency, 0, 1)
	}
	if car.params.gears[0].ratio == 0 {
		trans.gear_min = 0 // no reverse
	} else {
		trans.gear_min = -1
	}

	// initial state
	trans.clutch_state = .Releasing
	trans.clutch_time_to_release = 0
	trans.gear = 0 // neutral
	trans.cur_i = trans.free_i[1]
	trans.cur_overall_ratio = trans.overall_ratio[1]

	switch car.params.drive_type {
	case .RWD, .FWD:
		axle := car.params.drive_type == .RWD ? 1 : 0
		for j in 0 ..< 2 {
			w := &car.st.wheels[axle * 2 + j]
			w.axis_in.i = trans.cur_i / 2.0 + w.axis_fb.i
			w.axis_in.tq = 0
		}
	case .AWD:
		for axle in 0 ..< 2 {
			for j in 0 ..< 2 {
				w := &car.st.wheels[axle * 2 + j]
				w.axis_in.i = trans.cur_i / 4.0 + w.axis_fb.i
				w.axis_in.tq = 0
			}
		}
		for j in 0 ..< 2 {
			d := &car.st.diffs[j] // front, rear
			d.in_axis.i = trans.cur_i / 2.0 + d.fb_axis.i
			d.in_axis.tq = 0
		}
	}
}

// SimGearboxUpdate: manages gear change and clutch release timing.
gearbox_update :: proc(car: ^Car, ctrl: ^Control, dt: f64) {
	trans := &car.st.trans
	diff_idx := driven_diff(car)
	differential := &car.st.diffs[diff_idx]

	trans.cur_i = trans.drive_i[trans.gear + 1] * trans.clutch_transfer +
		trans.free_i[trans.gear + 1] * (1.0 - trans.clutch_transfer)
	if trans.clutch_state == .Releasing && trans.gear != ctrl.gear {
		// Fast change during clutch release, re-releasing it
		trans.clutch_state = .Released
	}
	if trans.clutch_state == .Releasing {
		trans.clutch_time_to_release -= dt
		if trans.clutch_time_to_release <= 0 {
			trans.clutch_state = .Released
		} else {
			// If user does not engage clutch, we do it automatically.
			if trans.clutch_transfer > 0.99 {
				trans.clutch_transfer = 0
				trans.cur_i = trans.free_i[trans.gear + 1]
				if ctrl.throttle > 0.1 {
					ctrl.throttle = 0.1
				}
			}
		}
	} else if ctrl.gear > trans.gear {
		if ctrl.gear <= trans.gear_max {
			trans.gear = ctrl.gear
			trans.clutch_state = .Releasing
			trans.clutch_time_to_release = trans.gear != 0 ? car.params.shift_time : 0
			trans.cur_overall_ratio = trans.overall_ratio[trans.gear + 1]
			trans.cur_i = trans.free_i[trans.gear + 1]
		}
	} else if ctrl.gear < trans.gear {
		if ctrl.gear >= trans.gear_min {
			trans.gear = ctrl.gear
			trans.clutch_state = .Releasing
			trans.clutch_time_to_release = trans.gear != 0 ? car.params.shift_time : 0
			trans.cur_overall_ratio = trans.overall_ratio[trans.gear + 1]
			trans.cur_i = trans.free_i[trans.gear + 1]
		}
	}

	differential.in_axis.i = trans.cur_i + differential.fb_axis.i
	if car.params.drive_type == .AWD {
		for axle in 0 ..< 2 {
			for j in 0 ..< 2 {
				w := &car.st.wheels[axle * 2 + j]
				w.axis_in.i = trans.cur_i / 4.0 + w.axis_fb.i
			}
			d := &car.st.diffs[axle]
			d.in_axis.i = trans.cur_i / 2.0 + d.fb_axis.i
		}
	} else {
		axle := car.params.drive_type == .RWD ? 1 : 0
		for j in 0 ..< 2 {
			w := &car.st.wheels[axle * 2 + j]
			w.axis_in.i = trans.cur_i / 2.0 + w.axis_fb.i
		}
	}
}

// SimTransmissionUpdate
transmission_update :: proc(car: ^Car, dt: f64) {
	trans := &car.st.trans
	transfer := min(trans.clutch_transfer * 3.0, 1.0)
	in_tq := (car.st.engine.tq_response + car.st.engine.tq) *
		trans.cur_overall_ratio * transfer * trans.gear_eff[trans.gear + 1]

	switch car.params.drive_type {
	case .RWD:
		car.st.diffs[DIFF_REAR].in_axis.tq = in_tq
		in_axes, out_axes := wheel_axes(car, 1)
		differential_update(car, DIFF_REAR, true, dt, in_axes, out_axes)
		update_free_wheels(car, 0, dt)
	case .FWD:
		car.st.diffs[DIFF_FRONT].in_axis.tq = in_tq
		in_axes, out_axes := wheel_axes(car, 0)
		differential_update(car, DIFF_FRONT, true, dt, in_axes, out_axes)
		update_free_wheels(car, 1, dt)
	case .AWD:
		central := &car.st.diffs[DIFF_CENTRAL]
		central.in_axis.tq = in_tq
		for j in 0 ..< 2 {
			axle := j // 0 front, 1 rear
			w0 := &car.st.wheels[axle * 2]
			w1 := &car.st.wheels[axle * 2 + 1]
			fb := &car.st.diffs[axle].fb_axis
			fb.spin_vel = (w0.axis_fb.spin_vel + w1.axis_fb.spin_vel) / 2.0
			fb.tq = (w0.axis_fb.tq + w1.axis_fb.tq) / central.ratio
			fb.brk_tq = (w0.axis_fb.brk_tq + w1.axis_fb.brk_tq) / central.ratio
		}
		central_in := [2]^Dyn_Axis{&car.st.diffs[DIFF_FRONT].fb_axis, &car.st.diffs[DIFF_REAR].fb_axis}
		central_out := [2]^Dyn_Axis{&car.st.diffs[DIFF_FRONT].in_axis, &car.st.diffs[DIFF_REAR].in_axis}
		differential_update(car, DIFF_CENTRAL, true, dt, central_in, central_out)
		for axle in 0 ..< 2 {
			in_axes, out_axes := wheel_axes(car, axle)
			differential_update(car, axle, false, dt, in_axes, out_axes)
		}
	}
}
