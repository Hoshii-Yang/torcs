// cavallo.odin — sc-cavallo-360 parameters, hardcoded for tests and
// bring-up until the params package maps vehicle XML into Car_Params.
//
// Values transcribed from reference/speed-dreams-data/data/cars/models/
// sc-cavallo-360/sc-cavallo-360.xml (Speed Dreams data, Free Art
// License; car by Eric Espie, Jean-Christophe Durieu and contributors),
// with the unit conversions the original params layer applies
// (rpm->rad/s, deg->rad, in/mm->m, kN/m->N/m, kPa->Pa, PSI->Pa,
// cm2->m2, %->fraction). Fields absent from the XML use the defaults
// from the SimuV2.1 config functions, noted inline.
package sim

import "core:math"

RPM :: 2 * math.PI / 60.0
DEG :: math.PI / 180.0
INCH :: 0.0254
PSI :: 6894.757

cavallo_360_params :: proc() -> Car_Params {
	p: Car_Params
	p.dimension = {4.45, 1.922, 1.2}
	p.overall_width = 2.050
	p.mass = 1360.0
	p.gc_height = 0.25
	p.fr_weight_rep = 0.44
	p.frl_weight_rep = 0.5
	p.rrl_weight_rep = 0.5
	p.mass_rep_coeff = 0.8
	p.tank = 95.0
	p.fuel_init = 95.0
	p.skill_level = 5 // pro: no skid bonus, full damage factor

	p.engine = Engine_Params {
		revs_limiter = 8500 * RPM,
		revs_max = 9000 * RPM,
		tickover = 900 * RPM,
		inertia = 0.1423,
		fuel_cons = 1.25,
		brake_coeff = 0.07,
		brake_lin_coeff = 0.04,
		curve_nb_pts = 11,
	}
	// Engine data points (rpm, Tq N.m)
	pts := [11][2]f64 {
		{0, 200.0}, {1000, 266.6}, {2000, 309.9}, {3000, 338.7},
		{4000, 360.3}, {4750, 373.0}, {6000, 370.6}, {7000, 365.3},
		{8000, 360.0}, {8500, 351.6}, {9000, 200.0},
	}
	for pt, i in pts {
		p.engine.curve_rads[i] = pt.x * RPM
		p.engine.curve_tq[i] = pt.y
	}

	p.shift_time = 0.1
	// gears[r, n, 1..6]: ratio, inertia, efficiency
	p.gears[0] = {-3.0, 0.0037, 0.95}
	p.gears[2] = {3.6, 0.003, 0.954}
	p.gears[3] = {2.16, 0.0037, 0.968}
	p.gears[4] = {1.61, 0.0048, 0.974}
	p.gears[5] = {1.27, 0.0064, 0.977}
	p.gears[6] = {1.03, 0.0107, 0.98}
	p.gears[7] = {0.85, 0.0150, 0.978}

	p.drive_type = .RWD
	// Rear differential: LIMITED SLIP. bias/min/max/viscosity absent
	// from XML -> differential.cpp defaults.
	p.diffs[DIFF_REAR] = Diff_Params {
		type = .Limited_Slip,
		ratio = 4.1,
		inertia = 0.0488,
		efficiency = 0.949,
		bias = 0.1,
		d_tq_min = 0.05,
		d_tq_max = 0.80,
		d_slip_max = 0.3,
		lock_input_tq = 25,
		viscosity = 2.0,
	}
	p.diffs[DIFF_FRONT].type = .None
	p.diffs[DIFF_FRONT].ratio = 1
	p.diffs[DIFF_CENTRAL].type = .None
	p.diffs[DIFF_CENTRAL].ratio = 1

	p.steer_lock = 45 * DEG
	p.steer_max_speed = 120 * DEG
	p.brake_rep = 0.54
	p.brake_coeff = 18000 * 1000 // max pressure kPa -> Pa
	p.ebrake_pressure = 5000 * 1000

	// roll center absent from XML -> axle.cpp default 0.15; ARB spring 0
	p.axles[0] = Axle_Params{xpos = 1.22, inertia = 0.0056, roll_center = 0.15, arb_spring = 0}
	p.axles[1] = Axle_Params{xpos = -1.40, inertia = 0.0080, roll_center = 0.15, arb_spring = 0}

	front_susp := Susp_Params {
		spring = 67.0 * 1000, course = 0.160, bellcrank = 1, packers = 0,
		slow_bump = 7 * 1000, slow_rebound = 14 * 1000,
		fast_bump = 2.5 * 1000, fast_rebound = 5 * 1000,
		bump_limit_vel = 0.1, rebound_limit_vel = 0.1,
	}
	rear_susp := front_susp
	rear_susp.spring = 69.0 * 1000
	front_brake := Brake_Params{diam = 380.0 / 1000, area = 49.13 / 10000, mu = 0.3, inertia = 0.074}
	rear_brake := Brake_Params{diam = 355.0 / 1000, area = 32.67 / 10000, mu = 0.3, inertia = 0.057}

	// lf_max/lf_min absent from XML -> wheel.cpp defaults 1.6/0.8
	front_wheel := Wheel_Params {
		ypos = 0.835, rim_diam = 19.0 * INCH, tire_width = 225.0 / 1000,
		tire_ratio = 0.35, tire_height = -1, mu = 1.3, inertia = 1.57,
		mass = 26.35, ride_height = 100.0 / 1000, toe = 0.1 * DEG, camber = 0,
		pressure = 29.0 * PSI, ca = 22.0, r_factor = 35.0 / 100, e_factor = 0.86,
		lf_max = 1.6, lf_min = 0.8, op_load = 3200,
		susp = front_susp, brake = front_brake,
	}
	rear_wheel := Wheel_Params {
		ypos = 0.809, rim_diam = 19.0 * INCH, tire_width = 285.0 / 1000,
		tire_ratio = 0.35, tire_height = -1, mu = 1.3, inertia = 2.19,
		mass = 31.8, ride_height = 100.0 / 1000, toe = 0, camber = 0,
		pressure = 29.0 * PSI, ca = 22.0, r_factor = 35.0 / 100, e_factor = 0.86,
		lf_max = 1.6, lf_min = 0.8, op_load = 3800,
		susp = rear_susp, brake = rear_brake,
	}
	p.wheels[FRNT_RGT] = front_wheel
	p.wheels[FRNT_RGT].ypos = -0.835
	p.wheels[FRNT_LFT] = front_wheel
	p.wheels[FRNT_LFT].toe = -0.1 * DEG
	p.wheels[REAR_RGT] = rear_wheel
	p.wheels[REAR_RGT].ypos = -0.809
	p.wheels[REAR_LFT] = rear_wheel

	p.aero_cx = 0.32
	p.aero_frnt_area = 1.95
	p.aero_clift = {0.56, 0.70}
	p.wings[0] = Wing_Params{xpos = 1.22, area = 0}
	p.wings[1] = Wing_Params{xpos = -1.40, area = 0}
	return p
}
