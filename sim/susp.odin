// susp.odin — suspension spring/damper.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/susp.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
package sim

import "core:math"

// SimSuspConfig: F0 = static load on the wheel, X0 = travel at rest.
susp_config :: proc(p: Susp_Params, f0, x0: f64) -> Susp_State {
	s: Susp_State
	s.k = p.spring
	s.x_max = p.course
	s.bellcrank = p.bellcrank
	s.packers = p.packers
	s.bump.c1 = p.slow_bump
	s.rebound.c1 = p.slow_rebound
	s.bump.c2 = p.fast_bump
	s.rebound.c2 = p.fast_rebound
	s.bump.v1 = p.bump_limit_vel
	s.rebound.v1 = p.rebound_limit_vel

	s.x0 = s.bellcrank * x0
	s.f0 = f0 / s.bellcrank
	s.k = -s.k // K is < 0 in the original spring force formula
	s.bump.b1 = 0
	s.rebound.b1 = 0

	// initDamper: b2 calculus
	s.bump.b2 = (s.bump.c1 - s.bump.c2) * s.bump.v1 + s.bump.b1
	s.rebound.b2 = (s.rebound.c1 - s.rebound.c2) * s.rebound.v1 + s.rebound.b1
	return s
}

damper_force :: proc(s: ^Susp_State) -> f64 {
	v := s.v
	if math.abs(v) > 10.0 {
		v = sign(v) * 10.0
	}
	d := v < 0 ? &s.rebound : &s.bump // v < 0: rebound, else bump
	av := math.abs(v)
	f: f64
	if av < d.v1 {
		f = d.c1 * av + d.b1
	} else {
		f = d.c2 * av + d.b2
	}
	return f * sign(v)
}

spring_force :: proc(s: ^Susp_State) -> f64 {
	// K is < 0
	f := s.k * (s.x - s.x0) + s.f0
	if f < 0 {
		f = 0
	}
	return f
}

// SimSuspCheckIn: clamp travel, scale by bellcrank.
susp_check_in :: proc(s: ^Susp_State) {
	s.state = 0
	if s.x < s.packers {
		s.x = s.packers
		s.state = SUSP_COMP
	}
	s.x *= s.bellcrank
	if s.x > s.x_max {
		s.x = s.x_max
		s.state = SUSP_EXT
	}
}

// SimSuspUpdate
susp_update :: proc(s: ^Susp_State) {
	s.force = (spring_force(s) + damper_force(s)) * s.bellcrank
}
