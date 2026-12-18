// axle.odin — axle config and anti-roll bar.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/axle.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
package sim

import "core:math"

// SimAxleConfig
axle_config :: proc(car: ^Car, index: int) {
	p := car.params.axles[index]
	axle := &car.st.axles[index]

	for j in 0 ..< 2 {
		car.st.wheels[index * 2 + j].roll_center = p.roll_center
	}

	arb := Susp_Params {
		spring = p.arb_spring,
		course = 0,
		bellcrank = 1,
	}
	axle.arb_susp = susp_config(arb, 0, 0)
	axle.arb_susp.k = -axle.arb_susp.k // original flips K back to positive

	for j in 0 ..< 2 {
		car.st.wheels[index * 2 + j].axis_fb.i += p.inertia / 2.0
	}
}

// SimAxleUpdate: anti-roll bar force from left/right travel difference.
axle_update :: proc(car: ^Car, index: int) {
	axle := &car.st.axles[index]
	str := car.st.wheels[index * 2].susp.x // right
	stl := car.st.wheels[index * 2 + 1].susp.x // left

	sgn := sign(stl - str)
	axle.arb_susp.x = math.abs(stl - str)
	// To save CPU power we compute the force here directly.
	// Just the spring is considered. (original comment)
	f := axle.arb_susp.k * axle.arb_susp.x

	car.st.wheels[index * 2].axle_fz = +sgn * f // right
	car.st.wheels[index * 2 + 1].axle_fz = -sgn * f // left
}
