// from_vehicle.odin — convert data-layer vehicle.Vehicle_Params (parsed
// from a car XML) into physics Car_Params. This is what lets any of the
// 92 official cars drive, not just the hardcoded Cavallo.
//
// Sanity repairs for sparse/odd XML (reported by tools/sweep, never
// silent in aggregate): empty torque curve gets a flat placeholder,
// zero gear efficiency becomes 1, missing operating load is derived
// from corner weight (upstream wheel.cpp: weight0 * 1.2), non-positive
// mass / brake pressure fall back to the vehicle-layer defaults.
package sim

import "../vehicle"

from_vehicle :: proc(v: ^vehicle.Vehicle_Params) -> Car_Params {
	p: Car_Params
	p.dimension = {v.body_length, v.body_width, v.body_height}
	p.overall_width = v.overall_width
	p.mass = v.mass > 0 ? v.mass : 1500
	p.gc_height = v.gc_height
	p.fr_weight_rep = v.front_rear_weight_repartition
	p.frl_weight_rep = v.front_right_left_weight_repartition
	p.rrl_weight_rep = v.rear_right_left_weight_repartition
	p.mass_rep_coeff = v.mass_repartition_coefficient
	p.tank = v.fuel_tank
	p.fuel_init = v.initial_fuel
	p.skill_level = 5

	e := &p.engine
	e.revs_limiter = v.engine.revs_limiter
	e.revs_max = v.engine.revs_max
	e.tickover = v.engine.tickover
	e.inertia = v.engine.inertia
	e.fuel_cons = v.engine.fuel_cons_factor
	e.brake_coeff = v.engine.brake_coeff
	e.brake_lin_coeff = v.engine.brake_lin_coeff
	n := min(len(v.engine.curve), MAX_CURVE_PTS)
	for i in 0 ..< n {
		e.curve_rads[i] = v.engine.curve[i].rads
		e.curve_tq[i] = v.engine.curve[i].torque
	}
	e.curve_nb_pts = n
	if n == 0 {
		// No data points in XML: flat 200 N.m placeholder so the car
		// still drives; sweep flags these cars.
		e.curve_rads[0] = 0
		e.curve_tq[0] = 200
		e.curve_rads[1] = max(e.revs_max, 600)
		e.curve_tq[1] = 200
		e.curve_nb_pts = 2
	}
	if e.revs_max <= 0 { e.revs_max = e.curve_rads[e.curve_nb_pts - 1] }
	if e.revs_limiter <= 0 { e.revs_limiter = e.revs_max }

	p.shift_time = v.shift_time
	for g, i in v.gears {
		if i >= MAX_GEARS { break }
		p.gears[i] = Gear_Params{
			ratio = g.ratio,
			inertia = g.inertia,
			efficiency = g.efficiency > 0 ? g.efficiency : 1,
		}
	}

	switch v.drivetrain_type {
	case .FWD: p.drive_type = .FWD
	case .Four_WD: p.drive_type = .AWD
	case .RWD: p.drive_type = .RWD
	}
	p.diffs[DIFF_FRONT] = convert_diff(v.front_differential)
	p.diffs[DIFF_REAR] = convert_diff(v.rear_differential)
	p.diffs[DIFF_CENTRAL] = convert_diff(v.central_differential)

	p.steer_lock = v.steer_lock
	p.steer_max_speed = v.max_steer_speed
	p.brake_rep = v.brake_repartition
	p.brake_coeff = v.brake_max_pressure > 0 ? v.brake_max_pressure : 1_000_000
	p.ebrake_pressure = v.brake_emergency_pressure

	p.axles[0] = Axle_Params{
		xpos = v.front_axle.xpos, inertia = v.front_axle.inertia,
		roll_center = v.front_axle.roll_center,
		arb_spring = v.front_anti_roll_bar.spring_rate,
	}
	p.axles[1] = Axle_Params{
		xpos = v.rear_axle.xpos, inertia = v.rear_axle.inertia,
		roll_center = v.rear_axle.roll_center,
		arb_spring = v.rear_anti_roll_bar.spring_rate,
	}

	for i in 0 ..< 4 {
		w := v.wheels[i]
		s := v.suspensions[i]
		b := v.brakes[i]
		op_load := w.operating_load
		if op_load <= 0 {
			front := i < 2
			share := front ? p.fr_weight_rep : 1 - p.fr_weight_rep
			op_load = p.mass * G * share / 2 * 1.2
		}
		p.wheels[i] = Wheel_Params{
			ypos = w.ypos,
			rim_diam = w.rim_diameter,
			tire_width = w.tire_width,
			tire_ratio = w.tire_ratio,
			tire_height = w.tire_height,
			mu = w.mu,
			inertia = w.inertia,
			mass = w.mass,
			ride_height = w.ride_height,
			toe = w.toe,
			camber = w.camber,
			pressure = w.pressure,
			ca = w.stiffness,
			r_factor = w.dynamic_friction,
			e_factor = w.elasticity_factor,
			lf_max = w.load_factor_max,
			lf_min = w.load_factor_min,
			op_load = op_load,
			susp = Susp_Params{
				spring = s.spring_rate, course = s.course,
				bellcrank = s.bellcrank, packers = s.packers,
				slow_bump = s.slow_bump, slow_rebound = s.slow_rebound,
				fast_bump = s.fast_bump, fast_rebound = s.fast_rebound,
				bump_limit_vel = s.bump_limit_velocity,
				rebound_limit_vel = s.rebound_limit_velocity,
			},
			brake = Brake_Params{
				diam = b.disk_diameter, area = b.piston_area,
				mu = b.mu, inertia = b.inertia,
			},
		}
	}

	p.aero_cx = v.cx
	p.aero_frnt_area = v.front_area
	p.aero_clift = {v.front_clift, v.rear_clift}
	p.wings[0] = Wing_Params{xpos = v.front_wing.xpos, zpos = v.front_wing.zpos, area = v.front_wing.area, angle = v.front_wing.angle}
	p.wings[1] = Wing_Params{xpos = v.rear_wing.xpos, zpos = v.rear_wing.zpos, area = v.rear_wing.area, angle = v.rear_wing.angle}
	return p
}

@(private)
convert_diff :: proc(d: vehicle.Differential_Params) -> Diff_Params {
	type: Diff_Type
	switch d.type {
	case .Spool: type = .Spool
	case .Free: type = .Free
	case .Limited_Slip: type = .Limited_Slip
	case .None: type = .None
	}
	return Diff_Params{
		type = type,
		ratio = d.ratio != 0 ? d.ratio : 1,
		inertia = d.inertia,
		efficiency = d.efficiency > 0 ? d.efficiency : 1,
		bias = d.bias,
		d_tq_min = d.min_torque_bias,
		d_tq_max = d.max_torque_bias,
		d_slip_max = d.max_slip_bias,
		lock_input_tq = d.locking_torque,
		viscosity = d.viscosity_factor,
	}
}
