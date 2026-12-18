// brake.odin — brake discs and brake system pressure distribution.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/brake.cpp,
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

	w.brake_temp -= math.abs(car.st.vel_local.x) * 0.0001 + 0.0002
	if w.brake_temp < 0 {
		w.brake_temp = 0
	}
	w.brake_temp += w.brake_pressure * w.brake_radius * math.abs(w.spin_vel) * 0.00000000005
	if w.brake_temp > 1.0 {
		w.brake_temp = 1.0
	}
}

// SimBrakeSystemUpdate
brake_system_update :: proc(car: ^Car, ctrl: ^Control) {
	ctrl_pressure := ctrl.brake * car.params.brake_coeff
	front := ctrl_pressure * car.params.brake_rep
	rear := ctrl_pressure * (1 - car.params.brake_rep)
	car.st.wheels[FRNT_RGT].brake_pressure = front
	car.st.wheels[FRNT_LFT].brake_pressure = front
	car.st.wheels[REAR_RGT].brake_pressure = rear
	car.st.wheels[REAR_LFT].brake_pressure = rear

	if ctrl.ebrake > 0 && car.st.wheels[REAR_RGT].brake_pressure < car.params.ebrake_pressure {
		car.st.wheels[REAR_RGT].brake_pressure = car.params.ebrake_pressure
		car.st.wheels[REAR_LFT].brake_pressure = car.params.ebrake_pressure
	}
}
