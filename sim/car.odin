// car.odin — car configuration and rigid-body integration.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/car.cpp,
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Differences: dashboard/pit setup items and fuel-consumption display
// averaging are not ported. Wheel rel_pos x/y stay in model coords
// (axle xpos/ypos, unshifted by statGC) exactly as the original;
// only static_pos is shifted to the GC for physics. The renderer
// therefore places the body model at pos.z-statGC.z (see
// client/render_frame.odin) so rel_pos lands on the wheel centres.
package sim

import "core:math"

A_MAX :: 1.0 // roll/pitch clamp (original aMax)

// SimCarConfig + initial state. Places the car at (x, y) with the
// given yaw, at rest, GC at surface height + gc_height + front ride
// height (the original's rest geometry: wheel centre ride_height
// above the road, suspension at static travel).
car_init :: proc(car: ^Car, params: Car_Params, x, y, yaw: f64) {
	car.params = params
	car.st = {}
	if car.surface.query == nil && car.surface.flat.k_friction == 0 {
		car.surface = flat_surface()
	}
	st := &car.st
	p := &car.params

	st.fuel = min(p.fuel_init, p.tank)

	k := p.mass_rep_coeff
	k = k * k
	st.iinv.x = 12.0 / (p.mass * k * (p.dimension.y * p.dimension.y + p.dimension.z * p.dimension.z))
	st.iinv.y = 12.0 / (p.mass * k * (p.dimension.x * p.dimension.x + p.dimension.z * p.dimension.z))
	st.iinv.z = 12.0 / (p.mass * k * (p.dimension.y * p.dimension.y + p.dimension.x * p.dimension.x))

	st.stat_gc.y = -(p.fr_weight_rep * p.frl_weight_rep +
		(1 - p.fr_weight_rep) * p.rrl_weight_rep) * p.dimension.y + p.dimension.y / 2.0
	st.stat_gc.z = p.gc_height

	// static wheel loads
	w := p.mass * G
	wf0 := w * p.fr_weight_rep
	wr0 := w * (1 - p.fr_weight_rep)
	st.wheels[FRNT_RGT].weight0 = wf0 * p.frl_weight_rep
	st.wheels[FRNT_LFT].weight0 = wf0 * (1 - p.frl_weight_rep)
	st.wheels[REAR_RGT].weight0 = wr0 * p.rrl_weight_rep
	st.wheels[REAR_LFT].weight0 = wr0 * (1 - p.rrl_weight_rep)

	// configure components (original order)
	for i in 0 ..< 2 {
		axle_config(car, i)
	}
	for i in 0 ..< 4 {
		wheel_config(car, i)
	}
	engine_config(car)
	transmission_config(car)
	aero_config(car)

	// set the origin to GC
	st.stat_gc.x = st.wheels[FRNT_RGT].static_pos.x * p.fr_weight_rep +
		st.wheels[REAR_RGT].static_pos.x * (1 - p.fr_weight_rep)
	for i in 0 ..< 4 {
		// static_pos becomes GC-relative (physics); rel_pos x/y are
		// NOT overwritten: original semantics keep them in model
		// coords (axle xpos/ypos) for the renderer.
		st.wheels[i].static_pos.x -= st.stat_gc.x
		st.wheels[i].static_pos.y -= st.stat_gc.y
	}
	st.wheelbase = (st.wheels[FRNT_RGT].static_pos.x + st.wheels[FRNT_LFT].static_pos.x -
		st.wheels[REAR_RGT].static_pos.x - st.wheels[REAR_LFT].static_pos.x) / 2.0
	st.wheeltrack = (-st.wheels[REAR_LFT].static_pos.y - st.wheels[FRNT_LFT].static_pos.y +
		st.wheels[FRNT_RGT].static_pos.y + st.wheels[REAR_RGT].static_pos.y) / 2.0

	// corner positions relative to GC
	st.corner_rel[FRNT_RGT] = {p.dimension.x * 0.5 - st.stat_gc.x, -p.overall_width * 0.5 - st.stat_gc.y}
	st.corner_rel[FRNT_LFT] = {p.dimension.x * 0.5 - st.stat_gc.x, p.overall_width * 0.5 - st.stat_gc.y}
	st.corner_rel[REAR_RGT] = {-p.dimension.x * 0.5 - st.stat_gc.x, -p.overall_width * 0.5 - st.stat_gc.y}
	st.corner_rel[REAR_LFT] = {-p.dimension.x * 0.5 - st.stat_gc.x, p.overall_width * 0.5 - st.stat_gc.y}

	// initial dynamic state
	st.surface = surface_at(car, x, y)
	st.pos = {x, y, st.surface.z + st.stat_gc.z + p.wheels[FRNT_RGT].ride_height}
	st.yaw = yaw
	for i in 0 ..< 4 {
		st.wheels[i].ride_height = p.wheels[i].ride_height
		st.wheels[i].surface = st.surface
	}
	features_config(car)
	car_update_wheel_pos(car)
	car_update_corner_pos(car)
}

// SimCarUpdateWheelPos
car_update_wheel_pos :: proc(car: ^Car) {
	st := &car.st
	cosz := math.cos(st.yaw)
	sinz := math.sin(st.yaw)
	for i in 0 ..< 4 {
		w := &st.wheels[i]
		x := w.static_pos.x
		y := w.static_pos.y
		dx := x * cosz - y * sinz
		dy := x * sinz + y * cosz
		w.pos.x = st.pos.x + dx
		w.pos.y = st.pos.y + dy
		w.pos.z = st.pos.z - st.stat_gc.z - x * math.sin(st.pitch) + y * math.sin(st.roll)
		w.body_vel.x = st.vel_local.x - st.ang_vel.z * y
		w.body_vel.y = st.vel_local.y + st.ang_vel.z * x
	}
}

// SimCarUpdateForces: sum wheel/aero/weight forces, load transfer
// emerges from the moment arms.
car_update_forces :: proc(car: ^Car, dt: f64) {
	st := &car.st
	cosz := math.cos(st.yaw)
	sinz := math.sin(st.yaw)

	m := car.params.mass + st.fuel
	minv := 1.0 / m
	w := -m * G

	// weight, tilted by road height differences under the wheels
	sin_theta := (-st.wheels[FRNT_RGT].z_road - st.wheels[FRNT_LFT].z_road +
		st.wheels[REAR_RGT].z_road + st.wheels[REAR_LFT].z_road) / (2.0 * st.wheelbase)
	f: Vec3
	f.x = -w * sin_theta
	sin_theta = (-st.wheels[FRNT_RGT].z_road - st.wheels[REAR_RGT].z_road +
		st.wheels[FRNT_LFT].z_road + st.wheels[REAR_LFT].z_road) / (2.0 * st.wheeltrack)
	f.y = -w * sin_theta
	// Taylor polynomial of sqrt(w^2 - fx^2 - fy^2)
	f.z = w - (f.x * f.x + f.y * f.y) / (2.0 * w)
	moment: Vec3

	// wheels
	for i in 0 ..< 4 {
		wh := &st.wheels[i]
		f.x += wh.forces.x
		f.y += wh.forces.y
		f.z += wh.forces.z
		moment.x += wh.forces.z * wh.static_pos.y +
			wh.forces.y * (st.stat_gc.z + wh.ride_height)
		moment.x += wh.torques.x
		moment.y -= wh.forces.z * wh.static_pos.x +
			wh.forces.x * (st.stat_gc.z + wh.ride_height)
		moment.y += wh.torques.y
		moment.z += -wh.forces.x * wh.static_pos.y + wh.forces.y * wh.static_pos.x
		moment.z += wh.torques.z
	}

	// aero drag
	f.x += st.aero.drag

	// wings & aero downforce
	for i in 0 ..< 2 {
		f.z += st.aero.wing_forces[i].z + st.aero.lift[i]
		f.x += st.aero.wing_forces[i].x
		moment.y -= (st.aero.wing_forces[i].z + st.aero.lift[i]) *
			car.params.wings[i].xpos + st.aero.wing_forces[i].x * car.params.wings[i].zpos
	}

	// rolling resistance
	v := math.sqrt(st.vel_global.x * st.vel_global.x + st.vel_global.y * st.vel_global.y)
	r: f64 = 0
	for i in 0 ..< 4 {
		r += st.wheels[i].roll_res
	}
	rv: f64 = 0
	if v > 0.00001 {
		if v > 10.0 {
			rv = r / v
		} else {
			rv = r / 10.0
		}
		if rv * minv * dt > v {
			rv = v * m / dt
		}
	}
	rx := rv * st.vel_global.x
	ry := rv * st.vel_global.y

	rm: f64
	if r * st.wheelbase / 2.0 * st.iinv.z > math.abs(st.ang_vel.z) {
		rm = st.ang_vel.z / st.iinv.z
	} else {
		rm = sign(st.ang_vel.z) * r * st.wheelbase / 2.0
	}

	// compute accelerations
	st.acc_local = {f.x * minv, f.y * minv, f.z * minv}
	st.acc_global = {
		(f.x * cosz - f.y * sinz - rx) * minv,
		(f.x * sinz + f.y * cosz - ry) * minv,
		st.acc_local.z,
	}
	st.ang_acc = {
		moment.x * st.iinv.x,
		moment.y * st.iinv.y,
		(moment.z - rm) * st.iinv.z,
	}
}

// SimCarUpdateSpeed
car_update_speed :: proc(car: ^Car, dt: f64) {
	st := &car.st
	cosz := math.cos(st.yaw)
	sinz := math.sin(st.yaw)

	st.vel_global += st.acc_global * dt
	st.ang_vel += st.ang_acc * dt

	// spin limitation
	if math.abs(st.ang_vel.z) > 9.0 {
		st.ang_vel.z = sign(st.ang_vel.z) * 9.0
	}

	st.vel_local.x = st.vel_global.x * cosz + st.vel_global.y * sinz
	st.vel_local.y = -st.vel_global.x * sinz + st.vel_global.y * cosz
	st.vel_local.z = st.vel_global.z
}

// SimCarUpdatePos
car_update_pos :: proc(car: ^Car, dt: f64) {
	st := &car.st
	st.pos += st.vel_global * dt
	st.roll += st.ang_vel.x * dt
	st.pitch += st.ang_vel.y * dt
	st.yaw = norm_pi_pi(st.yaw + st.ang_vel.z * dt)

	if st.roll > A_MAX {
		st.roll = A_MAX
		st.ang_vel.x = 0
	}
	if st.roll < -A_MAX {
		st.roll = -A_MAX
		st.ang_vel.x = 0
	}
	if st.pitch > A_MAX {
		st.pitch = A_MAX
		st.ang_vel.y = 0
	}
	if st.pitch < -A_MAX {
		st.pitch = -A_MAX
		st.ang_vel.y = 0
	}
	st.surface = surface_at(car, st.pos.x, st.pos.y)
}

// SimCarUpdateCornerPos
car_update_corner_pos :: proc(car: ^Car) {
	st := &car.st
	cosz := math.cos(st.yaw)
	sinz := math.sin(st.yaw)
	for i in 0 ..< 4 {
		x := st.corner_rel[i].x + st.stat_gc.x
		y := st.corner_rel[i].y + st.stat_gc.y
		dx := x * cosz - y * sinz
		dy := x * sinz + y * cosz
		st.corner_pos[i] = {st.pos.x + dx, st.pos.y + dy}
		// corner velocity from body rotation, local frame
		lvx := -st.ang_vel.z * y
		lvy := st.ang_vel.z * x
		st.corner_vel[i] = {
			st.vel_global.x + lvx * cosz - lvy * sinz,
			st.vel_global.y + lvx * sinz + lvy * cosz,
		}
		st.corner_vel_local[i] = {lvx + st.vel_local.x, lvy + st.vel_local.y}
	}
}

// SimCarUpdate
car_update :: proc(car: ^Car, dt: f64) {
	car_update_forces(car, dt)
	car_update_speed(car, dt)
	car_update_corner_pos(car)
	car_update_pos(car, dt)
	car_collide_z(car)
	car_collide_xy_scene(car)
}
