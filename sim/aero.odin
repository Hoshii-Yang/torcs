// aero.odin — aerodynamic drag, body lift and wings.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/aero.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Difference: slipstreaming (aspiration) behind other cars is not
// ported — single-car simulation, dragK is always 1.
package sim

import "core:math"

// SimAeroConfig + SimWingConfig
aero_config :: proc(car: ^Car) {
	a := &car.st.aero
	a.scx2 = 0.645 * car.params.aero_cx * car.params.aero_frnt_area
	a.cd += a.scx2
	for i in 0 ..< 2 {
		wing := car.params.wings[i]
		a.wing_kx[i] = -1.23 * wing.area
		a.wing_kz[i] = 4.0 * a.wing_kx[i]
		if i == 1 {
			a.cd -= a.wing_kx[i] * math.sin(wing.angle)
		}
	}
}

// SimAeroUpdate (without other-car aspiration, see header)
aero_update :: proc(car: ^Car) {
	air_speed := car.st.vel_local.x
	car.st.air_speed2 = air_speed * air_speed
	v2 := car.st.air_speed2

	a := &car.st.aero
	a.drag = -sign(car.st.vel_local.x) * a.scx2 * v2 *
		(1.0 + f64(car.st.damage) / 10000.0)

	// Ground-effect drop-off with ride height (original formula).
	hm := 1.5 * (car.st.wheels[0].ride_height + car.st.wheels[1].ride_height +
		car.st.wheels[2].ride_height + car.st.wheels[3].ride_height)
	hm = hm * hm
	hm = hm * hm
	hm = 2 * math.exp(-3.0 * hm)
	a.lift[0] = -car.params.aero_clift[0] * v2 * hm
	a.lift[1] = -car.params.aero_clift[1] * v2 * hm

	// Air brake (simplified variable rear wing, features.odin):
	// deployment adds quadratic drag and rear downforce.
	if car.params.features.air_brake && car.st.air_brake_deploy > 0 &&
	   car.st.vel_local.x > 0 {
		f := car.params.features
		a.drag -= f.air_brake_drag_k * car.st.air_brake_deploy * v2
		a.lift[1] -= f.air_brake_downforce_k * car.st.air_brake_deploy * v2
	}
}

// SimWingUpdate
wing_update :: proc(car: ^Car, index: int) {
	a := &car.st.aero
	vt2 := car.st.air_speed2
	// angle of attack
	aoa := math.atan2(car.st.vel_local.z, car.st.vel_local.x) + car.st.pitch
	aoa += car.params.wings[index].angle
	sinaoa := math.sin(aoa)

	if car.st.vel_local.x > 0 {
		// make drag always negative and have a minimal angle of attack
		a.wing_forces[index].x = a.wing_kx[index] * vt2 *
			(1.0 + f64(car.st.damage) / 10000.0) * max(math.abs(sinaoa), 0.02)
		a.wing_forces[index].z = a.wing_kz[index] * vt2 * sinaoa
	} else {
		a.wing_forces[index].x = 0
		a.wing_forces[index].z = 0
	}
}
