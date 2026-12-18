// differential.odin — spool / free / limited-slip / viscous differentials.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/differential.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
package sim

import "core:math"

// SimDifferentialConfig. in_axis_i is the summed feedback inertia of
// the two output axes (wheel axis_fb.i, or front/rear diff fb for the
// central diff), needed for fb_axis.i.
differential_config :: proc(car: ^Car, index: int, in_axis_i: f64) {
	p := car.params.diffs[index]
	d := &car.st.diffs[index]
	d.type = p.type
	d.ratio = p.ratio
	d.efficiency = clamp(p.efficiency, 0, 1)
	d.bias = p.bias
	d.d_tq_min = p.d_tq_min
	d.d_tq_max = p.d_tq_max - p.d_tq_min
	d.d_slip_max = p.d_slip_max
	d.lock_input_tq = p.lock_input_tq
	d.viscosity = p.viscosity
	d.viscomax = 1 - math.exp(-p.viscosity)
	d.fb_axis.i = p.inertia * p.ratio * p.ratio + in_axis_i
}

// updateSpool
differential_update_spool :: proc(
	car: ^Car,
	d: ^Diff_State,
	first: bool,
	dt: f64,
	in_axes, out_axes: [2]^Dyn_Axis,
) {
	dr_tq := d.in_axis.tq * d.efficiency
	i := out_axes[0].i + out_axes[1].i
	in_tq := in_axes[0].tq + in_axes[1].tq
	brk_tq := in_axes[0].brk_tq + in_axes[1].brk_tq

	ndot := dt * (dr_tq - in_tq) / i
	spin_vel := in_axes[0].spin_vel + ndot

	br_tq := -sign(spin_vel) * brk_tq
	ndot = dt * br_tq / i
	if ndot * spin_vel < 0 && math.abs(ndot) > math.abs(spin_vel) {
		ndot = -spin_vel
	}
	if spin_vel == 0 && ndot < 0 {
		ndot = 0
	}
	spin_vel += ndot
	if first {
		engine_reaction := engine_update_rpm(car, spin_vel, dt)
		if engine_reaction != 0 {
			spin_vel = engine_reaction
		}
	}
	out_axes[0].spin_vel = spin_vel
	out_axes[1].spin_vel = spin_vel
	out_axes[0].tq = (out_axes[0].spin_vel - in_axes[0].spin_vel) / dt * out_axes[0].i
	out_axes[1].tq = (out_axes[1].spin_vel - in_axes[1].spin_vel) / dt * out_axes[1].i
}

// SimDifferentialUpdate
differential_update :: proc(
	car: ^Car,
	index: int,
	first: bool,
	dt: f64,
	in_axes, out_axes: [2]^Dyn_Axis,
) {
	d := &car.st.diffs[index]
	if d.type == .Spool {
		differential_update_spool(car, d, first, dt, in_axes, out_axes)
		return
	}

	dr_tq := d.in_axis.tq * d.efficiency
	spin_vel0 := in_axes[0].spin_vel
	spin_vel1 := in_axes[1].spin_vel
	in_tq0 := in_axes[0].tq
	in_tq1 := in_axes[1].tq

	dr_tq0, dr_tq1: f64
	spd_ratio := math.abs(spin_vel0 + spin_vel1)
	if spd_ratio != 0 {
		spd_ratio = math.abs(spin_vel0 - spin_vel1) / spd_ratio
		switch d.type {
		case .Free:
			// Open differential through a spider gear: the reaction
			// difference is transferred to the other wheel.
			// (condensed from the original comment)
			spider_tq := in_tq1 - in_tq0
			dr_tq0 = dr_tq * 0.5 + spider_tq
			dr_tq1 = dr_tq * 0.5 - spider_tq
		case .Limited_Slip:
			// Gradual frictive locking; open behaviour when not
			// locked. lock_input_tq regulates how fast it locks,
			// d_slip_max how much more torque goes to the slower
			// wheel. (condensed from the original comment)
			spider_tq := in_tq1 - in_tq0
			prop_tq := dr_tq / d.lock_input_tq
			rate: f64 = 0
			if prop_tq > 0 {
				rate = 1.0 - math.exp(-prop_tq * prop_tq)
			}
			pressure := math.tanh(rate * (spin_vel1 - spin_vel0))
			bias := d.d_slip_max * 0.5 * pressure
			open :: 1.0
			dr_tq0 = dr_tq * (0.5 + bias) + spider_tq * open
			dr_tq1 = dr_tq * (0.5 - bias) - spider_tq * open
		case .Viscous_Coupler:
			if spin_vel0 >= spin_vel1 {
				dr_tq0 = dr_tq * d.d_tq_min
				dr_tq1 = dr_tq * (1 - d.d_tq_min)
			} else {
				// Original formula, asymmetric as written upstream:
				// exp(-fabs(viscosity*spinVel0 - spinVel1)).
				delta_tq := d.d_tq_min +
					(1.0 - math.exp(-math.abs(d.viscosity * spin_vel0 - spin_vel1))) /
						d.viscomax * d.d_tq_max
				dr_tq0 = dr_tq * delta_tq
				dr_tq1 = dr_tq * (1 - delta_tq)
			}
		case .None, .Spool:
			dr_tq0 = 0
			dr_tq1 = 0
		}
	} else {
		dr_tq0 = dr_tq / 2.0
		dr_tq1 = dr_tq / 2.0
	}

	ndot0 := dt * (dr_tq0 - in_tq0) / out_axes[0].i
	spin_vel0 += ndot0
	ndot1 := dt * (dr_tq1 - in_tq1) / out_axes[1].i
	spin_vel1 += ndot1

	br_tq := -sign(spin_vel0) * in_axes[0].brk_tq
	ndot0 = dt * br_tq / out_axes[0].i
	if ndot0 * spin_vel0 < 0 && math.abs(ndot0) > math.abs(spin_vel0) {
		ndot0 = -spin_vel0
	}
	if spin_vel0 == 0 && ndot0 < 0 {
		ndot0 = 0
	}
	spin_vel0 += ndot0

	br_tq = -sign(spin_vel1) * in_axes[1].brk_tq
	ndot1 = dt * br_tq / out_axes[1].i
	if ndot1 * spin_vel1 < 0 && math.abs(ndot1) > math.abs(spin_vel1) {
		ndot1 = -spin_vel1
	}
	if spin_vel1 == 0 && ndot1 < 0 {
		ndot1 = 0
	}
	spin_vel1 += ndot1

	if first {
		meanv := (spin_vel0 + spin_vel1) / 2.0
		engine_reaction := engine_update_rpm(car, meanv, dt)
		if meanv != 0 {
			engine_reaction = engine_reaction / meanv
			if spin_vel1 * spin_vel0 > 0 && engine_reaction != 0 {
				spin_vel1 *= engine_reaction
				spin_vel0 *= engine_reaction
			}
		}
	}

	out_axes[0].spin_vel = spin_vel0
	out_axes[1].spin_vel = spin_vel1
	out_axes[0].tq = (out_axes[0].spin_vel - in_axes[0].spin_vel) / dt * out_axes[0].i
	out_axes[1].tq = (out_axes[1].spin_vel - in_axes[1].spin_vel) / dt * out_axes[1].i
}
