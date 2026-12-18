// steer.odin — steering input rate limit and Ackermann geometry.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/steer.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
package sim

import "core:math"

// SimSteerUpdate
steer_update :: proc(car: ^Car, ctrl: ^Control, dt: f64) {
	steer := ctrl.steer * car.params.steer_lock
	stdelta := steer - car.st.steer
	if math.abs(stdelta) / dt > car.params.steer_max_speed {
		steer = sign(stdelta) * car.params.steer_max_speed * dt + car.st.steer
	}
	car.st.steer = steer

	tan_steer := math.abs(math.tan(steer))
	steer2 := math.atan2(
		car.st.wheelbase * tan_steer,
		car.st.wheelbase - tan_steer * car.st.wheeltrack,
	)

	// Note: the original uses wheel[FRNT_RGT].cosax for both front
	// wheels (car->wheel->cosax); kept as-is.
	cosax := car.st.wheels[FRNT_RGT].cosax
	if steer > 0 {
		w := &car.st.wheels[FRNT_RGT]
		w.torques.x = cosax * (steer2 - w.steer) * w.prespin_vel * w.inertia / dt
		w.steer = steer2
		w = &car.st.wheels[FRNT_LFT]
		w.torques.x = cosax * (steer - w.steer) * w.prespin_vel * w.inertia / dt
		w.steer = steer
	} else {
		w := &car.st.wheels[FRNT_RGT]
		w.torques.x = cosax * (steer - w.steer) * w.prespin_vel * w.inertia / dt
		w.steer = steer
		w = &car.st.wheels[FRNT_LFT]
		w.torques.x = cosax * (-steer2 - w.steer) * w.prespin_vel * w.inertia / dt
		w.steer = -steer2
	}
}
