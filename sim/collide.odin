// collide.odin — car/ground and car/barrier collision.
//
// Ported (simplified) from Speed Dreams 2.3.0
// src/modules/simu/simuv2.1/collide.cpp, originally TORCS,
// copyright (C) 2000 by Eric Espie <torcs@free.fr> and contributors.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Simplification vs. the original (755 lines): the original queries
// track segments/barriers per corner and uses SOLID for car-car
// collision. Here the track package supplies, through Surface_Info, a
// single barrier plane near the car (inward normal + signed clearance
// of the query point). The response formulas (positional push-out,
// friction/rebound velocity removal, yaw kick, damage) are the
// original SimCarCollideXYScene ones. Car-car collision is not
// ported (single car). Interface is reserved for the track package
// to supply real segment barriers later.
package sim

import "core:math"

CAR_DAMAGE :: 0.1

// SimCarCollideZ: bottoming out on the road surface.
car_collide_z :: proc(car: ^Car) {
	st := &car.st
	CRASH_THRESHOLD :: -5.0
	for i in 0 ..< 4 {
		w := &st.wheels[i]
		if w.state & SUSP_COMP != 0 {
			st.pos.z += w.susp.packers - w.ride_height
			normal := w.surface.normal
			dot_prod := (st.vel_global.x * normal.x + st.vel_global.y * normal.y +
				st.vel_global.z * normal.z) * w.surface.k_rebound
			if dot_prod < 0 {
				if dot_prod < CRASH_THRESHOLD {
					st.collision |= COLLISION_Z_CRASH
				}
				delta_damage := int(w.surface.k_damage * math.abs(dot_prod) *
					skill_factor(DAMAGE_FACTOR, car.params.skill_level))
				if delta_damage > 1 {
					st.collision |= COLLISION_Z
					st.damage += delta_damage
				}
				st.vel_global -= normal * dot_prod
			}
		}
	}
}

// SimCarCollideXYScene, simplified to one barrier plane (see header).
// The barrier is queried at the GC; each corner's clearance is the
// GC clearance plus the corner offset along the inward normal.
// Deviation: corner positions are refreshed before/after the response
// (the original uses last step's corner positions, allowing up to one
// step of penetration); this guarantees no visible penetration.
car_collide_xy_scene :: proc(car: ^Car) {
	st := &car.st
	car_update_corner_pos(car)
	surf := st.surface
	if !surf.has_barrier {
		return
	}
	nx := surf.barrier_normal.x
	ny := surf.barrier_normal.y

	for i in 0 ..< 4 {
		// corner offset from GC, world frame
		cx := st.corner_pos[i].x - st.pos.x
		cy := st.corner_pos[i].y - st.pos.y
		clearance := surf.barrier_dist + cx * nx + cy * ny
		if clearance >= 0 {
			continue
		}
		// push the car out of the barrier (original: pos -= n*toSide
		// with toSide the negative penetration)
		st.pos.x -= nx * clearance
		st.pos.y -= ny * clearance
		st.blocked = true
		st.collision |= COLLISION

		// impact speed perpendicular to barrier (of corner);
		// negative = moving into the wall
		init_dot_prod := nx * st.corner_vel[i].x + ny * st.corner_vel[i].y

		// damage heuristic (original)
		absvel := max(1.0, math.sqrt(st.vel_global.x * st.vel_global.x +
			st.vel_global.y * st.vel_global.y))
		gc_norm_vel := st.vel_global.x * nx + st.vel_global.y * ny
		cosa := gc_norm_vel / absvel
		dmg_dot_prod := gc_norm_vel * cosa

		dot_prod := init_dot_prod * surf.barrier_k_friction
		st.vel_global.x -= nx * dot_prod
		st.vel_global.y -= ny * dot_prod
		dotprod2 := nx * cx + ny * cy

		// angular velocity change caused by friction of colliding
		// car part with wall (original)
		VELSCALE :: 10.0
		VELMAX :: 6.0
		st.ang_vel.z -= dotprod2 * dot_prod / VELSCALE
		if math.abs(st.ang_vel.z) > VELMAX {
			st.ang_vel.z = sign(st.ang_vel.z) * VELMAX
		}

		// damage
		if init_dot_prod < 0 {
			dmg := surf.barrier_k_damage * math.abs(0.5 * dmg_dot_prod * dmg_dot_prod) *
				skill_factor(DAMAGE_FACTOR, car.params.skill_level)
			st.damage += int(dmg)
		}

		// if the car moves toward the barrier, rebound
		rebound := init_dot_prod * surf.barrier_k_rebound
		if rebound < 0 {
			st.collision |= COLLISION_XYSCENE
			st.vel_global.x -= nx * rebound
			st.vel_global.y -= ny * rebound
		}
	}
	car_update_corner_pos(car)
}
