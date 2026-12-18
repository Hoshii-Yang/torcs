// features.odin — SimuV4 feature switches (Phase 5.3): ABS, TCL,
// ESP, single-wheel braking, tire temperature/degradation, air brake.
//
// Ported from Speed Dreams 2.3.0 src/modules/simu/simuv4/
// (brake.cpp, wheel.cpp, engine.cpp, car.cpp feature parsing) and
// src/interfaces/car.h (FEAT_* bits, single-wheel-brake and variable
// wing commands), originally TORCS, copyright (C) 2000 by Eric Espie
// <torcs@free.fr>.
//
// This program is free software; you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation; either version 2 of the License, or
// (at your option) any later version.
//
// Design: every switch defaults to off (zero Features), and every
// hook in the SimuV2.1 code paths is gated on its switch, so with all
// switches off the simulation is bit-identical to the V2.1 port
// (golden lap hash unchanged). Scale parameters left at 0 are filled
// with the upstream defaults by features_config during car_init, so
// flipping a bool is enough; set a scale explicitly to override.
// The upstream per-component EnableABS/EnableTCL XML switches are
// folded into the single abs/tcl bools here.
//
// Known upstream behaviour kept faithful: without FEAT_SLOWGRIP
// (not ported) ABS can leave a ~0.1 m/s creep at crawl speed,
// because the released wheel spins slightly faster than the ground
// and the magic formula then pushes the car forward.
//
// Air brake has no dedicated upstream feature flag: upstream exposes
// it as a variable rear-wing angle command (wingRearCmd, "incl.
// airbrake" in car.h). Here it is simplified to a deployment
// fraction (Control.air_brake, auto-deployed by the brake pedal)
// adding quadratic drag and rear downforce; see aero.odin.
package sim

import "core:math"

Features :: struct {
	abs:                bool, // FEAT_ABSINSIMU
	tcl:                bool, // FEAT_TCLINSIMU (traction control)
	esp:                bool, // FEAT_ESPINSIMU
	single_wheel_brake: bool, // capability; Control.single_wheel_brake engages it per step
	tire_temp_deg:      bool, // FEAT_TIRETEMPDEG
	air_brake:          bool, // simplified variable-wing air brake (see header)

	// ABS (car.cpp defaults: ABS_SlipScale 0.1, ABS_BrakeScale 1.0).
	// sx = (vt - wrl)/|vt| is positive when the wheel is locking up.
	abs_slip_scale:  f64, // sx above this starts releasing brake torque
	abs_brake_scale: f64, // release factor = clamp(1 - scale*sx, 0, 1)

	// TCL (car.cpp defaults: TCL_SlipScale 1.0, TCL_AccelScale 0.9,
	// TCL_BrakeScale 125). sx < -slip_scale means wheelspin.
	tcl_slip_scale:  f64,
	tcl_accel_scale: f64, // engine torque cap factor = accel_scale * -sx
	tcl_brake_scale: f64, // brake torque added to worst spinning wheel, per unit -sx

	// ESP (brake.cpp: driftAngleLimit 7.5 deg, brakeSide coefficient
	// 0.0025, brakeBalance 0.005; "make it be parameters later").
	esp_drift_limit:   f64, // rad of drift (velocity angle vs car heading)
	esp_brake_side:    f64, // side brake command at drift == limit
	esp_brake_balance: f64, // rear brake command reduction when active

	// Tire temperature / degradation (wheel.cpp defaults; temperatures
	// in K). Deviations: t_init/t_opt use the sc-cavallo-360 XML values
	// (30/80 degC) instead of Tair/350 K, t_air defaults to 20 degC
	// (upstream takes it from the track), and cold_mu_factor defaults
	// to 0.85 instead of the upstream 1.0, which would make the
	// temperature term inert (no shipped car XML sets it).
	tire_t_air:            f64,
	tire_t_init:           f64,
	tire_t_opt:            f64,
	tire_cold_mu_factor:   f64, // mu factor at 273 K, 0..1
	tire_heating_mult:     f64, // K per joule of slip work (6e-5)
	tire_air_cool_mult:    f64, // 12e-4
	tire_speed_cool_mult:  f64, // 0.25
	tire_wear_rate:        f64, // tread fraction per joule (1.5e-8)
	tire_crit_tread:       f64, // tread depth where grip falloff steepens (0.03)
	tire_remaining_grip:   f64, // mu factor at tread 0 (0.5)
	tire_falloff_grip:     f64, // mu factor at crit tread (0.85)

	// Air brake (simplified, no upstream formula): extra force =
	// -k * deployment * v^2, drag along -x, downforce on the rear.
	// Defaults are ~50% of the cavallo body drag coefficient
	// (scx2 = 0.402) and a modest rear downforce.
	air_brake_drag_k:      f64,
	air_brake_downforce_k: f64,
}

// Fill zero scale parameters with upstream defaults and initialise
// the feature state. Called from car_init; state is initialised
// unconditionally so a switch can also be flipped after car_init.
features_config :: proc(car: ^Car) {
	f := &car.params.features
	if f.abs_slip_scale == 0 {f.abs_slip_scale = 0.1}
	if f.abs_brake_scale == 0 {f.abs_brake_scale = 1.0}
	if f.tcl_slip_scale == 0 {f.tcl_slip_scale = 1.0}
	if f.tcl_accel_scale == 0 {f.tcl_accel_scale = 0.9}
	if f.tcl_brake_scale == 0 {f.tcl_brake_scale = 125.0}
	if f.esp_drift_limit == 0 {f.esp_drift_limit = 7.5 * math.PI / 180}
	if f.esp_brake_side == 0 {f.esp_brake_side = 0.0025}
	if f.esp_brake_balance == 0 {f.esp_brake_balance = 0.005}
	if f.tire_t_air == 0 {f.tire_t_air = 293.15}
	if f.tire_t_init == 0 {f.tire_t_init = 303.15}
	if f.tire_t_opt == 0 {f.tire_t_opt = 353.15}
	if f.tire_cold_mu_factor == 0 {f.tire_cold_mu_factor = 0.85}
	if f.tire_heating_mult == 0 {f.tire_heating_mult = 6e-5}
	if f.tire_air_cool_mult == 0 {f.tire_air_cool_mult = 12e-4}
	if f.tire_speed_cool_mult == 0 {f.tire_speed_cool_mult = 0.25}
	if f.tire_wear_rate == 0 {f.tire_wear_rate = 1.5e-8}
	if f.tire_crit_tread == 0 {f.tire_crit_tread = 0.03}
	if f.tire_remaining_grip == 0 {f.tire_remaining_grip = 0.5}
	if f.tire_falloff_grip == 0 {f.tire_falloff_grip = 0.85}
	if f.air_brake_drag_k == 0 {f.air_brake_drag_k = 0.20}
	if f.air_brake_downforce_k == 0 {f.air_brake_downforce_k = 0.30}

	// upstream clamps (wheel.cpp SimWheelConfig)
	f.tire_cold_mu_factor = clamp(f.tire_cold_mu_factor, 0, 1)
	f.tire_wear_rate = clamp(f.tire_wear_rate, 0, 0.1)
	f.tire_crit_tread = clamp(f.tire_crit_tread, 0.0001, 0.9999)
	f.tire_remaining_grip = clamp(f.tire_remaining_grip, 0.1, 1)
	f.tire_falloff_grip = clamp(f.tire_falloff_grip, 0.1, 1)

	for i in 0 ..< 4 {
		w := &car.st.wheels[i]
		w.abs_factor = 1
		w.tcl_brake = 0
		// upstream: Ttire = Tinit with the feature, Topt without
		w.tire_temp = f.tire_temp_deg ? f.tire_t_init : f.tire_t_opt
		w.tread_depth = 1
		w.tire_cond = 1
	}
	car.st.engine.tcl_factor = 1
	car.st.air_brake_deploy = 0
}

// ABS release factor for longitudinal slip sx (wheel.cpp):
// full brake torque until sx passes the slip scale, then linearly
// released, reaching 0 at sx = 1/abs_brake_scale (locked wheel).
abs_factor_for_sx :: proc(f: Features, sx: f64) -> f64 {
	if sx > f.abs_slip_scale {
		return clamp(1 - f.abs_brake_scale * sx, 0, 1)
	}
	return 1
}

// Tire grip factor from temperature and tread depth (wheel.cpp):
// quadratic falloff away from the optimal temperature times a
// piecewise-linear tread-depth factor, floored at 0.1.
tire_condition :: proc(f: Features, temp, tread: f64) -> f64 {
	mu_t_mult := (1 - f.tire_cold_mu_factor) /
		((f.tire_t_opt - 273) * (f.tire_t_opt - 273))
	cond := 1 - mu_t_mult * (temp - f.tire_t_opt) * (temp - f.tire_t_opt)

	// straight-line mu(tread) sections (wheel.cpp SimWheelConfig)
	mu_td_mult0 := (f.tire_falloff_grip - f.tire_remaining_grip) / f.tire_crit_tread
	mu_td_mult1 := (1 - f.tire_falloff_grip) / (1 - f.tire_crit_tread)
	mu_td_offset1 := f.tire_falloff_grip - mu_td_mult1 * f.tire_crit_tread
	if tread > f.tire_crit_tread {
		cond *= mu_td_mult1 * tread + mu_td_offset1
	} else {
		cond *= mu_td_mult0 * tread + f.tire_remaining_grip
	}
	return max(cond, 0.1)
}

// End-of-wheel-force feature updates (wheel.cpp SimWheelUpdateForce
// tail): tire temperature/wear from slip work, TCL wheelspin capture,
// ABS factor for the next brake update. Only called with the
// corresponding switch on; arguments are the locals of
// wheel_update_force. skid uses the upstream sound-skid formula
// (min(1, s*reaction*0.0002), 0 below 2 m/s) which the wear model
// also reads.
features_wheel_force :: proc(
	car: ^Car,
	index: int,
	sx, s, v, wrl, cos_a, sin_a, reaction_force, dt: f64,
) {
	f := car.params.features
	w := &car.st.wheels[index]

	if f.tire_temp_deg {
		// heat from the work of friction (J this step)
		work := (w.forces.x * (wrl * cos_a - w.body_vel.x) +
			w.forces.y * (wrl * sin_a - w.body_vel.y)) * dt
		// the speed term is per step upstream (assumes 500 Hz)
		w.tire_temp += work * f.tire_heating_mult + car.st.vel_local.x * 0.000036
		// air cooling towards Tair + 30 K
		w.tire_temp -= f.tire_air_cool_mult * (1 + f.tire_speed_cool_mult * v) *
			(w.tire_temp - (f.tire_t_air + 30)) * dt
		if w.tire_temp < f.tire_t_init {
			w.tire_temp = f.tire_t_init
		}
		// tire wear
		if w.tread_depth > 0 {
			skid: f64 = 0
			if v >= 2.0 {
				skid = min(1.0, s * reaction_force * 0.0002)
			}
			if skid > 0.1 {
				w.tread_depth -= 20.0 * skid * f.tire_wear_rate * work
			} else {
				w.tread_depth -= f.tire_wear_rate * work
			}
		} else {
			w.tread_depth = 0
		}
	}

	if f.tcl && sx < -f.tcl_slip_scale {
		// store the TCL brake command for this wheel and the
		// minimum TCL accel command for the engine (upstream
		// formula: the engine cap only bites for -sx just above
		// the slip scale; larger spin is handled by braking the
		// worst wheel, see brake_update / wheel_update_rotation)
		w.tcl_brake = -sx
		car.st.engine.tcl_factor = min(f.tcl_accel_scale * w.tcl_brake,
			car.st.engine.tcl_factor)
	}

	if f.abs {
		w.abs_factor = abs_factor_for_sx(f, sx)
	}
}

// TCL: only the most spinning wheel keeps its brake command
// (wheel.cpp SimWheelUpdateRotation tail).
features_tcl_rotation_filter :: proc(car: ^Car) {
	maxslip: f64 = 0
	for i in 0 ..< 4 {
		maxslip = max(maxslip, car.st.wheels[i].tcl_brake)
	}
	if maxslip > 0 {
		for i in 0 ..< 4 {
			if car.st.wheels[i].tcl_brake != maxslip {
				car.st.wheels[i].tcl_brake = 0
			}
		}
	}
}
