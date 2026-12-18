// brake.odin — brake discs and brake system pressure distribution.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/brake.cpp,
// with the SimuV4 ABS/TCL/ESP/single-wheel-brake branches from
// simuv4/brake.cpp gated on Features (features.odin),
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
package sim

import "core:math"

// SimBrakeConfig (called from wheel_config)
brake_config :: proc(w: ^Wheel_State, p: Brake_Params) {
	w.brake_coeff = p.diam * 0.5 * p.area * p.mu
	w.brake_radius = p.diam / 2.0
}

// SimBrakeUpdate
brake_update :: proc(car: ^Car, w: ^Wheel_State) {
	w.brake_tq = w.brake_coeff * w.brake_pressure

	// Option ABS (simuv4): release brake torque on a locking wheel;
	// abs_factor was set from last step's slip in wheel_update_force.
	if car.params.features.abs {
		w.brake_tq *= w.abs_factor
	}
	// Option TCL (simuv4): brake the most spinning wheel.
	if car.params.features.tcl {
		w.brake_tq += clamp(car.params.features.tcl_brake_scale * w.tcl_brake, 0, 5000)
		w.tcl_brake = 0 // reset for next timestep
	}

	w.brake_temp -= math.abs(car.st.vel_local.x) * 0.0001 + 0.0002
	if w.brake_temp < 0 {
		w.brake_temp = 0
	}
	w.brake_temp += w.brake_pressure * w.brake_radius * math.abs(w.spin_vel) * 0.00000000005
	if w.brake_temp > 1.0 {
		w.brake_temp = 1.0
	}
}

// SimBrakeSystemUpdate. With ESP and/or single-wheel braking enabled
// this follows the simuv4 branches; otherwise (the default) the
// original V2.1 front/rear repartition below runs unchanged.
// Deviation from upstream: single-wheel commands are clamped to
// 0..1 in every branch (upstream only clamps inside the ESP branch).
brake_system_update :: proc(car: ^Car, ctrl: ^Control) {
	f := car.params.features
	single := f.single_wheel_brake && ctrl.single_wheel_brake

	if f.esp {
		// drift angle: velocity direction vs car heading, i.e.
		// upstream atan2(speed_Y, speed_X) - yaw in the local frame
		drift := norm_pi_pi(math.atan2(car.st.vel_local.y, car.st.vel_local.x))
		brake_side := f.esp_brake_side * drift / f.esp_drift_limit
		active := math.abs(drift) > f.esp_drift_limit
		if single {
			cmds := ctrl.brake_cmds
			if active {
				cmds[FRNT_RGT] -= brake_side
				cmds[FRNT_LFT] += brake_side
				cmds[REAR_RGT] -= f.esp_brake_balance + brake_side
				cmds[REAR_LFT] -= f.esp_brake_balance - brake_side
			}
			for i in 0 ..< 4 {
				car.st.wheels[i].brake_pressure =
					car.params.brake_coeff * clamp(cmds[i], 0, 1)
			}
		} else if active {
			rep := car.params.brake_rep
			coeff := car.params.brake_coeff
			car.st.wheels[FRNT_RGT].brake_pressure =
				clamp(ctrl.brake - brake_side, 0, 1) * coeff * rep
			car.st.wheels[FRNT_LFT].brake_pressure =
				clamp(ctrl.brake + brake_side, 0, 1) * coeff * rep
			car.st.wheels[REAR_RGT].brake_pressure =
				clamp(ctrl.brake - brake_side - f.esp_brake_balance, 0, 1) * coeff * (1 - rep)
			car.st.wheels[REAR_LFT].brake_pressure =
				clamp(ctrl.brake + brake_side - f.esp_brake_balance, 0, 1) * coeff * (1 - rep)
		} else {
			brake_repartition(car, ctrl)
		}
	} else if single {
		for i in 0 ..< 4 {
			car.st.wheels[i].brake_pressure =
				car.params.brake_coeff * clamp(ctrl.brake_cmds[i], 0, 1)
		}
	} else {
		brake_repartition(car, ctrl)
	}

	if ctrl.ebrake > 0 && car.st.wheels[REAR_RGT].brake_pressure < car.params.ebrake_pressure {
		car.st.wheels[REAR_RGT].brake_pressure = car.params.ebrake_pressure
		car.st.wheels[REAR_LFT].brake_pressure = car.params.ebrake_pressure
	}
}

// Original V2.1 brake distribution (SimBrakeSystemUpdate body).
brake_repartition :: proc(car: ^Car, ctrl: ^Control) {
	ctrl_pressure := ctrl.brake * car.params.brake_coeff
	front := ctrl_pressure * car.params.brake_rep
	rear := ctrl_pressure * (1 - car.params.brake_rep)
	car.st.wheels[FRNT_RGT].brake_pressure = front
	car.st.wheels[FRNT_LFT].brake_pressure = front
	car.st.wheels[REAR_RGT].brake_pressure = rear
	car.st.wheels[REAR_LFT].brake_pressure = rear
}
