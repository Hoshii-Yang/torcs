// sim.odin — SimuV2.1 physics core: types, control check, main step.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv2.1/
// (sim.h, carstruct.h, simu.cpp, categories.cpp, simuv21.cpp),
// originally TORCS, copyright (C) 2000 by Eric Espie <torcs@free.fr>,
// Simuv21 module (C) 2011 by Jean-Philippe Meuret.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Differences from the original, by design (see docs/PROGRESS.md):
//  - No tCarElt / race-manager interface layer: Car_Params (SI units,
//    i.e. after the XML unit conversion the params layer performs) +
//    Car_State are the whole interface. No globals: dt is a parameter
//    (original: global SimDeltaTime), state lives in the Car struct.
//  - Track access goes through Track_Surface (callback or flat plane)
//    instead of tTrack segments; barrier collision is simplified
//    (see collide.odin).
//  - Race-state handling (broken/eliminated/prestart/pull-up removal,
//    telemetry, exhaust smoke randomness) is not ported.
package sim

import "core:math"

G :: 9.80665 // tgf.h: const tdble G = 9.80665f
DT_500HZ :: 0.002 // SimuV2.1 fixed step used by the race engine
MAX_GEARS :: 10 // car.h, including reverse and neutral
MAX_CURVE_PTS :: 32

// Wheel indices (car.h): front right, front left, rear right, rear left.
FRNT_RGT :: 0
FRNT_LFT :: 1
REAR_RGT :: 2
REAR_LFT :: 3

// categories.cpp, indexed by skill level (0..5, 5 = pro).
SKID_FACTOR :: [6]f64{0.4, 0.3, 0.2, 0.1, 0.0, 0.0}
DAMAGE_FACTOR :: [6]f64{0.0, 0.1, 0.3, 0.5, 0.8, 1.0}

// Collision flags (subset of the original SEM_COLLISION_* bits we set).
COLLISION :: 1
COLLISION_Z :: 2
COLLISION_Z_CRASH :: 4
COLLISION_XYSCENE :: 8

Vec2 :: [2]f64
Vec3 :: [3]f64

Drive_Type :: enum {
	RWD,
	FWD,
	AWD, // original TRANS_4WD
}

Diff_Type :: enum {
	None,
	Spool,
	Free,
	Limited_Slip,
	Viscous_Coupler,
}

// Original CLUTCH_RELEASED=0, CLUTCH_APPLIED=1, CLUTCH_RELEASING=2.
// "Released" = pedal up, clutch engaged (transferValue 1);
// "Applied" = pedal pressed, clutch disengaged (transferValue 0).
Clutch_State :: enum {
	Released,
	Applied,
	Releasing,
}

// ---------------------------------------------------------------- params
// All values in SI units, as the original sees them after GfParm unit
// conversion (rpm -> rad/s, deg -> rad, in/mm -> m, kN/m -> N/m,
// kPa -> Pa, PSI -> Pa, cm2 -> m2, % -> fraction).

Engine_Params :: struct {
	revs_limiter:    f64, // rad/s
	revs_max:        f64, // rad/s
	tickover:        f64, // rad/s
	inertia:         f64,
	fuel_cons:       f64,
	brake_coeff:     f64, // scaled by max torque during config (original)
	brake_lin_coeff: f64,
	curve_rads:      [MAX_CURVE_PTS]f64,
	curve_tq:        [MAX_CURVE_PTS]f64,
	curve_nb_pts:    int,
}

// Indexed [gear + 1]: 0 = reverse, 1 = neutral, 2 = 1st, ...
Gear_Params :: struct {
	ratio:      f64,
	inertia:    f64,
	efficiency: f64,
}

Diff_Params :: struct {
	type:           Diff_Type,
	ratio:          f64,
	inertia:        f64,
	efficiency:     f64,
	bias:           f64,
	d_tq_min:       f64,
	d_tq_max:       f64, // raw XML value; config subtracts d_tq_min
	d_slip_max:     f64,
	lock_input_tq:  f64,
	viscosity:      f64,
}

Susp_Params :: struct {
	spring:            f64, // N/m, positive in XML
	course:            f64, // suspension travel limit (xMax)
	bellcrank:         f64,
	packers:           f64,
	slow_bump:         f64,
	slow_rebound:      f64,
	fast_bump:         f64,
	fast_rebound:      f64,
	bump_limit_vel:    f64,
	rebound_limit_vel: f64,
}

Brake_Params :: struct {
	diam:    f64,
	area:    f64,
	mu:      f64,
	inertia: f64,
}

Wheel_Params :: struct {
	ypos:        f64,
	rim_diam:    f64,
	tire_width:  f64,
	tire_ratio:  f64,
	tire_height: f64, // <= 0 means use tire_width * tire_ratio
	mu:          f64,
	inertia:     f64,
	mass:        f64,
	ride_height: f64, // suspension travel at rest (X0 in original)
	toe:         f64, // rad
	camber:      f64, // rad
	pressure:    f64, // Pa
	ca:          f64, // tire stiffness ("stiffness" in XML)
	r_factor:    f64, // dynamic friction fraction
	e_factor:    f64, // elasticity factor
	lf_max:      f64,
	lf_min:      f64,
	op_load:     f64,
	susp:        Susp_Params,
	brake:       Brake_Params,
}

Axle_Params :: struct {
	xpos:        f64,
	inertia:     f64,
	roll_center: f64,
	arb_spring:  f64, // anti-roll bar spring, N/m
}

Wing_Params :: struct {
	xpos:  f64,
	zpos:  f64,
	area:  f64,
	angle: f64,
}

Car_Params :: struct {
	dimension:       Vec3, // length, width, height
	overall_width:   f64,
	mass:            f64, // without fuel
	gc_height:       f64,
	fr_weight_rep:   f64,
	frl_weight_rep:  f64,
	rrl_weight_rep:  f64,
	mass_rep_coeff:  f64, // "mass repartition coefficient" (centr)
	tank:            f64,
	fuel_init:       f64,
	engine:          Engine_Params,
	shift_time:      f64,
	gears:           [MAX_GEARS]Gear_Params,
	drive_type:      Drive_Type,
	// 0 = front, 1 = rear, 2 = central (original TRANS_*_DIFF)
	diffs:           [3]Diff_Params,
	steer_lock:      f64, // rad
	steer_max_speed: f64, // rad/s
	brake_rep:       f64, // front/rear repartition
	brake_coeff:     f64, // max pressure, Pa
	ebrake_pressure: f64, // Pa
	axles:           [2]Axle_Params,
	wheels:          [4]Wheel_Params,
	aero_cx:         f64,
	aero_frnt_area:  f64,
	aero_clift:      [2]f64, // front, rear
	wings:           [2]Wing_Params, // front, rear
	skill_level:     int, // 0..5, indexes SKID_FACTOR / DAMAGE_FACTOR
	features:        Features, // SimuV4 switches, all off by default (features.odin)
}

// ---------------------------------------------------------------- control

Control :: struct {
	steer:    f64, // -1..1, positive = left (original ctrl.steer)
	throttle: f64, // 0..1 (accelCmd)
	brake:    f64, // 0..1 (brakeCmd)
	clutch:   f64, // 0..1, 1 = pedal pressed (clutchCmd)
	ebrake:   f64, // 0..1 (ebrakeCmd)
	gear:     int, // -1 reverse, 0 neutral, 1.. gearMax
	// SimuV4 commands, ignored unless the matching feature is on:
	single_wheel_brake: bool, // singleWheelBrakeMode
	brake_cmds:         [4]f64, // per-wheel brake 0..1, wheel index order
	air_brake:          f64, // air brake deployment 0..1 (brake pedal also deploys it)
}

// ---------------------------------------------------------- track surface

// What the physics needs to know about the ground at one (x, y) point.
// The coordinator's track package will fill this from real segments;
// until then a flat plane (query == nil) is used.
Surface_Info :: struct {
	z:          f64, // road height
	k_friction: f64,
	k_roll_res: f64,
	k_rebound:  f64,
	k_damage:   f64,
	normal:     Vec3, // road surface normal
	// Simplified barrier (see collide.odin): a wall plane near the
	// query point. barrier_normal points away from the wall, into the
	// drivable area; barrier_dist is the signed clearance of the query
	// point from the plane along that normal (> 0 = inside).
	has_barrier:        bool,
	barrier_normal:     Vec2,
	barrier_dist:       f64,
	barrier_k_friction: f64,
	barrier_k_rebound:  f64,
	barrier_k_damage:   f64,
}

Track_Surface :: struct {
	query:    proc(userdata: rawptr, x, y: f64) -> Surface_Info,
	userdata: rawptr,
	flat:     Surface_Info, // used when query == nil
}

// Flat asphalt plane. Friction / rolling resistance from the jarama
// asphalt surface in speed-dreams-data (1.2 / 0.01); rebound and
// damage from its barrier surface (0.1 / 1.0).
flat_surface :: proc() -> Track_Surface {
	return Track_Surface {
		flat = Surface_Info {
			z = 0,
			k_friction = 1.2,
			k_roll_res = 0.01,
			k_rebound = 0.1,
			k_damage = 1.0,
			normal = {0, 0, 1},
		},
	}
}

surface_at :: proc(car: ^Car, x, y: f64) -> Surface_Info {
	if car.surface.query != nil {
		return car.surface.query(car.surface.userdata, x, y)
	}
	return car.surface.flat
}

// ------------------------------------------------------------------ state

// One end of a differential axis (original tDynAxis).
Dyn_Axis :: struct {
	spin_vel: f64,
	tq:       f64,
	brk_tq:   f64,
	i:        f64, // inertia
}

Damper_Def :: struct {
	c1, b1, v1: f64, // slow coefficients
	c2, b2:     f64, // fast coefficients
}

Susp_State :: struct {
	// resolved config (original tSpring/tDamper after SimSuspConfig)
	k:         f64, // spring coef, negative (original stores -K)
	f0:        f64,
	x0:        f64,
	x_max:     f64,
	bellcrank: f64,
	packers:   f64,
	bump:      Damper_Def,
	rebound:   Damper_Def,
	// dynamic
	x:     f64, // suspension travel (larger = more extended)
	v:     f64,
	force: f64,
	state: int, // SUSP_COMP / SUSP_EXT flags
}

SUSP_COMP :: 1
SUSP_EXT :: 2

Wheel_State :: struct {
	susp:           Susp_State,
	brake_pressure: f64,
	brake_tq:       f64,
	brake_temp:     f64,
	brake_coeff:    f64, // diam/2 * area * mu
	brake_radius:   f64,
	// dynamic
	forces:     Vec3, // forces acting on car, car frame
	torques:    Vec3, // gyroscopic torques acting on car
	roll_res:   f64,
	ride_height: f64, // wheel centre height above road
	z_road:     f64,
	pos:        Vec3, // world
	body_vel:   Vec2, // car frame velocity at wheel
	spin_tq:    f64,
	spin_vel:   f64,
	prespin_vel: f64,
	state:      int, // SUSP_* | WH_SPINNING | WH_LOCKED
	axle_fz:    f64, // anti-roll bar force
	rel_pos:    Vec3, // model coords x/y (axle xpos/ypos, NOT GC-shifted); z updated per step
	rel_yaw:    f64, // relPos.az (steer + toe)
	rel_pitch:  f64, // relPos.ay (spin angle, visual)
	steer:      f64,
	sa:         f64, // slip angle
	sx:         f64, // longitudinal slip
	surface:    Surface_Info,
	// static / resolved config
	static_pos:      Vec3, // relative to GC; x/y set, z unused
	cosax, sinax:    f64, // camber cos/sin
	roll_center:     f64,
	weight0:         f64,
	tire_spring_rate: f64,
	radius:          f64,
	mu:              f64,
	inertia:         f64,
	mf_c, mf_b, mf_e: f64, // Pacejka magic formula coefficients
	lf_max, lf_min, lf_k: f64,
	op_load:         f64,
	mass:            f64,
	camber:          f64,
	toe:             f64,
	// differential axes: axis_in is driven by the differential,
	// axis_fb feeds wheel reaction back into it.
	axis_in: Dyn_Axis,
	axis_fb: Dyn_Axis,
	pre_fn, pre_ft: f64,
	rel_vel:        f64,
	// SimuV4 feature state (features.odin)
	abs_factor:  f64, // brake torque release factor, 1 = full
	tcl_brake:   f64, // pending TCL brake command (-sx when spinning)
	tire_temp:   f64, // K
	tread_depth: f64, // 1 = new, 0 = worn out
	tire_cond:   f64, // last grip factor from temp/wear
}

WH_SPINNING :: 4
WH_LOCKED :: 8

Axle_State :: struct {
	arb_susp: Susp_State,
}

Diff_State :: struct {
	// resolved config
	type:          Diff_Type,
	ratio:         f64,
	efficiency:    f64,
	bias:          f64,
	d_tq_min:      f64,
	d_tq_max:      f64, // raw - d_tq_min (original)
	d_slip_max:    f64,
	lock_input_tq: f64,
	viscosity:     f64,
	viscomax:      f64,
	// dynamic: in_axis is the differential input (from gearbox or
	// central diff), fb_axis the summed feedback (input of central).
	in_axis: Dyn_Axis,
	fb_axis: Dyn_Axis,
}

Engine_Curve_Elem :: struct {
	rads: f64,
	a, b: f64,
}

Engine_State :: struct {
	rads:       f64,
	tq:         f64,
	tq_response: f64,
	i_joint:    f64,
	// resolved config
	curve:        [MAX_CURVE_PTS]Engine_Curve_Elem,
	curve_nb_pts: int,
	max_tq:       f64,
	max_pw:       f64,
	tq_at_max_pw: f64,
	rpm_max_pw:   f64,
	rpm_max_tq:   f64,
	revs_limiter: f64, // possibly clamped in config
	revs_max:     f64, // possibly clamped in config
	brake_coeff:  f64, // params value * max_tq (original)
	tcl_factor:   f64, // SimuV4 TCL engine torque cap, 1 = no cut
}

Trans_State :: struct {
	gear:                 int,
	clutch_state:         Clutch_State,
	clutch_time_to_release: f64,
	clutch_transfer:      f64, // 1 = engaged, 0 = pedal pressed
	cur_overall_ratio:    f64,
	cur_i:                f64,
	// resolved config, indexed [gear + 1]
	overall_ratio: [MAX_GEARS]f64,
	drive_i:       [MAX_GEARS]f64,
	free_i:        [MAX_GEARS]f64,
	gear_eff:      [MAX_GEARS]f64,
	gear_min:      int,
	gear_max:      int,
}

Aero_State :: struct {
	drag:        f64,
	lift:        [2]f64,
	wing_forces: [2]Vec3,
	// resolved config
	scx2:    f64,
	cd:      f64,
	wing_kx: [2]f64,
	wing_kz: [2]f64,
}

Car_State :: struct {
	pos:         Vec3, // GC, world
	roll:        f64, // pos.ax
	pitch:       f64, // pos.ay
	yaw:         f64, // pos.az
	vel_global:  Vec3, // DynGCg.vel
	vel_local:   Vec3, // DynGC.vel (car frame)
	ang_vel:     Vec3, // roll/pitch/yaw rates
	acc_local:   Vec3,
	acc_global:  Vec3,
	ang_acc:     Vec3,
	fuel:        f64,
	air_speed2:  f64,
	damage:      int,
	collision:   int,
	blocked:     bool,
	time:        f64,
	// components
	wheels: [4]Wheel_State,
	axles:  [2]Axle_State,
	diffs:  [3]Diff_State,
	engine: Engine_State,
	trans:  Trans_State,
	steer:  f64, // current steer angle at the wheels (tSteer.steer)
	aero:   Aero_State,
	// corners (world pos / vel), for collision
	corner_pos:       [4]Vec2,
	corner_vel:       [4]Vec2,
	corner_vel_local: [4]Vec2,
	// resolved config (SimCarConfig)
	iinv:       Vec3,
	stat_gc:    Vec3,
	wheelbase:  f64,
	wheeltrack: f64,
	corner_rel: [4]Vec2, // corner pos relative to GC
	surface:    Surface_Info, // last query at GC
	air_brake_deploy: f64, // SimuV4 air brake deployment this step, 0..1
}

Car :: struct {
	params:  Car_Params,
	st:      Car_State,
	surface: Track_Surface,
}

// ---------------------------------------------------------------- helpers

// tgf.h SIGN macro: sign(0) = +1.
sign :: proc(x: f64) -> f64 {
	return x < 0 ? -1.0 : 1.0
}

norm_pi_pi :: proc(a: f64) -> f64 {
	a := a
	for a > math.PI {
		a -= 2 * math.PI
	}
	for a < -math.PI {
		a += 2 * math.PI
	}
	return a
}

// robottools.h FLOAT_RELAXATION2(target, prev, 50):
//   tmp = target; target = prev + 0.5*(target-prev); prev = tmp
relaxation2 :: proc(target, prev: f64) -> (new_target, new_prev: f64) {
	return prev + 0.5 * (target - prev), target
}

skill_factor :: proc(table: [6]f64, level: int) -> f64 {
	return table[clamp(level, 0, 5)]
}

// ------------------------------------------------------------------- step

// ctrlCheck (simu.cpp), minus race-state overrides.
ctrl_check :: proc(car: ^Car, ctrl: ^Control) {
	if math.is_nan(ctrl.throttle) || math.is_inf(ctrl.throttle) {ctrl.throttle = 0}
	if math.is_nan(ctrl.brake) || math.is_inf(ctrl.brake) {ctrl.brake = 0}
	if math.is_nan(ctrl.clutch) || math.is_inf(ctrl.clutch) {ctrl.clutch = 0}
	if math.is_nan(ctrl.steer) || math.is_inf(ctrl.steer) {ctrl.steer = 0}
	if math.is_nan(ctrl.air_brake) || math.is_inf(ctrl.air_brake) {ctrl.air_brake = 0}
	ctrl.throttle = clamp(ctrl.throttle, 0, 1)
	ctrl.brake = clamp(ctrl.brake, 0, 1)
	ctrl.clutch = clamp(ctrl.clutch, 0, 1)
	ctrl.steer = clamp(ctrl.steer, -1, 1)
	ctrl.air_brake = clamp(ctrl.air_brake, 0, 1)
	car.st.trans.clutch_transfer = 1.0 - ctrl.clutch
}

// One physics step. Call at 500 Hz (dt = DT_500HZ) to match the
// original; other dt values follow the same formulas but the
// relaxation constants assume the original step rate.
// Order mirrors SimUpdate (simu.cpp) for a single car.
step :: proc(car: ^Car, control: Control, dt: f64) {
	ctrl := control
	car.st.collision = 0
	car.st.blocked = false

	ctrl_check(car, &ctrl)
	// air brake deploys with its command or the brake pedal
	if car.params.features.air_brake {
		car.st.air_brake_deploy = max(ctrl.air_brake, ctrl.brake)
	} else {
		car.st.air_brake_deploy = 0
	}
	steer_update(car, &ctrl, dt)
	gearbox_update(car, &ctrl, dt)
	engine_update_tq(car, &ctrl, dt)

	car_update_wheel_pos(car)
	brake_system_update(car, &ctrl)
	aero_update(car)
	for i in 0 ..< 2 {
		wing_update(car, i)
	}
	for i in 0 ..< 4 {
		wheel_update_ride(car, i, dt)
	}
	for i in 0 ..< 2 {
		axle_update(car, i)
	}
	for i in 0 ..< 4 {
		wheel_update_force(car, i, dt)
	}
	transmission_update(car, dt)
	wheel_update_rotation(car, dt)
	car_update(car, dt) // forces, speed, pos, collide Z + XY

	car.st.time += dt
}
