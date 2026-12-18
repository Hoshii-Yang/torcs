// features_test.odin — unit tests for the SimuV4 feature switches.
//
// Expected values are hand-computed from the simuv4 formulas (see
// features.odin) and the cavallo parameters (brake coeff 18e6 Pa,
// rep 0.54), not copied from implementation output, except
// integration bounds which are sanity ranges.
package sim

import "core:fmt"
import "core:math"
import "core:testing"

// Settle on the suspension, then roll at v m/s with matched wheel spin.
roll_at :: proc(car: ^Car, v: f64) {
	for i in 0 ..< 250 {
		step(car, Control{gear = 0, clutch = 1}, DT_500HZ)
	}
	car.st.vel_global.x = v
	car.st.vel_local.x = v
	for i in 0 ..< 4 {
		spin := v / car.st.wheels[i].radius
		car.st.wheels[i].spin_vel = spin
		car.st.wheels[i].prespin_vel = spin
		car.st.wheels[i].axis_in.spin_vel = spin
	}
}

// All switches default off, scale defaults are filled in, and with
// everything off the feature inputs change nothing at all: two cars,
// one fed single-wheel-brake and air-brake commands, stay identical.
@(test)
test_features_default_off :: proc(t: ^testing.T) {
	car := make_car()
	f := car.params.features
	testing.expect(t, !f.abs && !f.tcl && !f.esp && !f.single_wheel_brake &&
		!f.tire_temp_deg && !f.air_brake, "all features off by default")
	approx(t, f.abs_slip_scale, 0.1, 1e-12, "abs slip default")
	approx(t, f.tcl_brake_scale, 125, 1e-12, "tcl brake default")
	approx(t, f.esp_drift_limit, 7.5 * DEG, 1e-12, "esp drift default")
	approx(t, car.st.wheels[0].abs_factor, 1, 0, "abs factor init")
	approx(t, car.st.engine.tcl_factor, 1, 0, "tcl factor init")
	approx(t, car.st.wheels[0].tread_depth, 1, 0, "tread init")

	a := make_car()
	b := make_car()
	for i in 0 ..< 1000 {
		ctrl := Control{throttle = 1, gear = 1}
		if i < 100 {
			ctrl.throttle = 0
			ctrl.clutch = 1
		} else if i < 600 {
			ctrl.clutch = 1 - f64(i - 100) / 500.0
		} else if i >= 800 {
			ctrl.throttle = 0
			ctrl.brake = 1
		}
		ctrl_b := ctrl
		ctrl_b.single_wheel_brake = true
		ctrl_b.brake_cmds = {1, 0, 1, 0}
		ctrl_b.air_brake = 1
		step(&a, ctrl, DT_500HZ)
		step(&b, ctrl_b, DT_500HZ)
	}
	testing.expect(t, a.st.pos == b.st.pos && a.st.vel_local == b.st.vel_local &&
		a.st.yaw == b.st.yaw && a.st.engine.rads == b.st.engine.rads,
		"feature inputs are inert with switches off")
	testing.expect(t, b.st.air_brake_deploy == 0, "no air brake deployment when off")
}

@(test)
test_abs_factor_and_brake_tq :: proc(t: ^testing.T) {
	car := make_car()
	f := car.params.features
	// upstream: sx <= 0.1 full torque, then 1 - sx, 0 at lock (sx=1)
	approx(t, abs_factor_for_sx(f, -1), 1, 0, "abs sx=-1")
	approx(t, abs_factor_for_sx(f, 0.1), 1, 0, "abs sx=0.1")
	approx(t, abs_factor_for_sx(f, 0.5), 0.5, 1e-12, "abs sx=0.5")
	approx(t, abs_factor_for_sx(f, 1), 0, 0, "abs sx=1 locked")
	approx(t, abs_factor_for_sx(f, 2), 0, 0, "abs sx=2 clamped")

	w := &car.st.wheels[FRNT_RGT]
	w.brake_pressure = 9.72e6 // 0.5 * 18e6 * 0.54
	w.abs_factor = 0.5
	brake_update(&car, w) // ABS off: factor ignored
	approx(t, w.brake_tq, 2721.99852, 1e-6, "brake tq, abs off")
	car.params.features.abs = true
	brake_update(&car, w)
	approx(t, w.brake_tq, 2721.99852 / 2, 1e-6, "brake tq halved by abs")
	w.abs_factor = 0
	brake_update(&car, w)
	approx(t, w.brake_tq, 0, 0, "brake tq fully released at lock")
}

// Full brake from 30 m/s: without ABS the wheels lock while the car
// is still fast; with ABS they keep rolling and the car still stops.
@(test)
test_abs_braking_integration :: proc(t: ^testing.T) {
	locked_steps := [2]int{}
	dist := [2]f64{}
	for mode in 0 ..< 2 {
		car := make_car()
		car.params.features.abs = mode == 1
		roll_at(&car, 30)
		x0 := car.st.pos.x
		for i in 0 ..< 2500 {
			step(&car, Control{brake = 1, gear = 0, clutch = 1}, DT_500HZ)
			if car.st.vel_local.x > 5 {
				for w in 0 ..< 4 {
					if car.st.wheels[w].spin_vel * car.st.wheels[w].radius <
					   0.2 * car.st.vel_local.x {
						locked_steps[mode] += 1
					}
				}
			}
		}
		dist[mode] = car.st.pos.x - x0
		testing.expectf(t, math.abs(car.st.vel_local.x) < 0.1,
			"mode %d stopped, v=%.4f", mode, car.st.vel_local.x)
		testing.expect(t, finite_car(&car), "finite state")
	}
	fmt.printf("abs integration: locked wheel-steps off=%d on=%d, dist off=%.1f on=%.1f\n",
		locked_steps[0], locked_steps[1], dist[0], dist[1])
	testing.expectf(t, locked_steps[0] > 100,
		"wheels lock without abs (%d)", locked_steps[0])
	testing.expectf(t, locked_steps[1] < locked_steps[0] / 4,
		"abs prevents lockup (%d vs %d)", locked_steps[1], locked_steps[0])
	testing.expectf(t, dist[1] < dist[0] * 1.15,
		"abs stopping distance sane (%.1f vs %.1f)", dist[1], dist[0])
}

@(test)
test_tcl_engine_and_brake :: proc(t: ^testing.T) {
	car := make_car()
	ctrl := Control{throttle = 1}
	car.st.engine.rads = 4750 * RPM // curve peak 373 Nm
	car.st.engine.tcl_factor = 0.945
	engine_update_tq(&car, &ctrl, DT_500HZ) // TCL off: cap ignored
	approx(t, car.st.engine.tq, 373, 1e-9, "engine tq, tcl off")
	car.params.features.tcl = true
	engine_update_tq(&car, &ctrl, DT_500HZ)
	// (373*0.945 + engBrake) - engBrake
	approx(t, car.st.engine.tq, 352.485, 1e-9, "engine tq capped by tcl")

	w := &car.st.wheels[REAR_RGT]
	w.brake_pressure = 0
	w.tcl_brake = 2 // -sx of the spinning wheel
	brake_update(&car, w)
	approx(t, w.brake_tq, 250, 1e-12, "tcl brake tq = 125 * 2")
	approx(t, w.tcl_brake, 0, 0, "tcl brake command consumed")
	w.tcl_brake = 100
	brake_update(&car, w)
	approx(t, w.brake_tq, 5000, 0, "tcl brake tq sanity cap")
}

// Wheelspin capture in wheel_update_force plus the worst-wheel-only
// filter in wheel_update_rotation.
@(test)
test_tcl_wheelspin_capture :: proc(t: ^testing.T) {
	car := make_car()
	car.params.features.tcl = true
	roll_at(&car, 10)
	w := &car.st.wheels[REAR_RGT]
	// sx = (vt - wrl)/vt = -1.05 -> wrl = 20.5 at vt = 10 (rear toe 0)
	w.spin_vel = 20.5 / w.radius
	car_update_wheel_pos(&car)
	wheel_update_force(&car, REAR_RGT, DT_500HZ)
	approx(t, w.sx, -1.05, 1e-9, "fabricated sx")
	approx(t, w.tcl_brake, 1.05, 1e-9, "tcl brake command = -sx")
	approx(t, car.st.engine.tcl_factor, 0.9 * 1.05, 1e-9, "engine tcl cap")

	// only the most spinning wheel keeps its brake command
	car.st.wheels[REAR_LFT].tcl_brake = 1.02
	car.st.wheels[FRNT_RGT].tcl_brake = 1.01
	features_tcl_rotation_filter(&car)
	approx(t, w.tcl_brake, 1.05, 1e-12, "worst wheel keeps tcl brake")
	approx(t, car.st.wheels[REAR_LFT].tcl_brake, 0, 0, "other wheel cleared")
	approx(t, car.st.wheels[FRNT_RGT].tcl_brake, 0, 0, "other wheel cleared")

	// mild spin below the slip scale (sx = -0.5) captures nothing
	car2 := make_car()
	car2.params.features.tcl = true
	roll_at(&car2, 10)
	w2 := &car2.st.wheels[REAR_RGT]
	w2.spin_vel = 15 / w2.radius
	car_update_wheel_pos(&car2)
	wheel_update_force(&car2, REAR_RGT, DT_500HZ)
	approx(t, w2.tcl_brake, 0, 0, "no tcl below slip scale")
	approx(t, car2.st.engine.tcl_factor, 1, 0, "no engine cap below slip scale")
}

@(test)
test_esp_brake_distribution :: proc(t: ^testing.T) {
	car := make_car()
	ctrl := Control{brake = 0.5}
	// drift +15 deg = 2x limit -> brakeSide = 0.005, balance 0.005
	car.st.vel_local = {20, 20 * math.tan(15 * DEG), 0}
	brake_system_update(&car, &ctrl) // ESP off: normal repartition
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 4860000, 1e-9, "esp off FR")
	approx(t, car.st.wheels[REAR_RGT].brake_pressure, 4140000, 1e-9, "esp off RR")

	car.params.features.esp = true
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 4811400, 1e-9, "esp FR")
	approx(t, car.st.wheels[FRNT_LFT].brake_pressure, 4908600, 1e-9, "esp FL")
	approx(t, car.st.wheels[REAR_RGT].brake_pressure, 4057200, 1e-9, "esp RR")
	approx(t, car.st.wheels[REAR_LFT].brake_pressure, 4140000, 1e-9, "esp RL")

	// drift the other way swaps the sides
	car.st.vel_local.y = -car.st.vel_local.y
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 4908600, 1e-9, "esp- FR")
	approx(t, car.st.wheels[FRNT_LFT].brake_pressure, 4811400, 1e-9, "esp- FL")
	approx(t, car.st.wheels[REAR_RGT].brake_pressure, 4140000, 1e-9, "esp- RR")
	approx(t, car.st.wheels[REAR_LFT].brake_pressure, 4057200, 1e-9, "esp- RL")

	// below the drift limit ESP leaves the distribution alone
	car.st.vel_local = {20, 20 * math.tan(5 * DEG), 0}
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 4860000, 1e-9, "esp idle FR")
	approx(t, car.st.wheels[REAR_LFT].brake_pressure, 4140000, 1e-9, "esp idle RL")
}

@(test)
test_single_wheel_brake :: proc(t: ^testing.T) {
	car := make_car()
	ctrl := Control {
		brake = 0.5,
		single_wheel_brake = true,
		brake_cmds = {1, 0, 0.5, 2}, // last one clamps to 1
	}
	// capability off: mode and commands ignored
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 4860000, 1e-9, "single off FR")

	car.params.features.single_wheel_brake = true
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 18e6, 1e-12, "single FR full")
	approx(t, car.st.wheels[FRNT_LFT].brake_pressure, 0, 0, "single FL none")
	approx(t, car.st.wheels[REAR_RGT].brake_pressure, 9e6, 1e-12, "single RR half")
	approx(t, car.st.wheels[REAR_LFT].brake_pressure, 18e6, 1e-12, "single RL clamped")

	// mode not engaged: normal repartition despite the capability
	ctrl.single_wheel_brake = false
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 4860000, 1e-9, "mode off FR")

	// ESP on top of single-wheel commands (drift +15 deg)
	car.params.features.esp = true
	ctrl.single_wheel_brake = true
	ctrl.brake_cmds = {0.5, 0.5, 0.5, 0.5}
	car.st.vel_local = {20, 20 * math.tan(15 * DEG), 0}
	brake_system_update(&car, &ctrl)
	approx(t, car.st.wheels[FRNT_RGT].brake_pressure, 0.495 * 18e6, 1e-9, "esp+single FR")
	approx(t, car.st.wheels[FRNT_LFT].brake_pressure, 0.505 * 18e6, 1e-9, "esp+single FL")
	approx(t, car.st.wheels[REAR_RGT].brake_pressure, 0.49 * 18e6, 1e-9, "esp+single RR")
	approx(t, car.st.wheels[REAR_LFT].brake_pressure, 0.5 * 18e6, 1e-9, "esp+single RL")
}

@(test)
test_tire_condition :: proc(t: ^testing.T) {
	car := make_car()
	f := car.params.features
	approx(t, tire_condition(f, f.tire_t_opt, 1), 1, 1e-12, "opt temp new tire")
	// cold (30 degC, 50 K below opt): 1 - 0.15/80.15^2 * 50^2
	approx(t, tire_condition(f, f.tire_t_init, 1), 0.9416253601228824, 1e-9, "cold tire")
	approx(t, tire_condition(f, f.tire_t_opt + 50, 1), 0.9416253601228824, 1e-9, "hot tire")
	approx(t, tire_condition(f, f.tire_t_opt, 0), 0.5, 1e-12, "worn out")
	approx(t, tire_condition(f, f.tire_t_opt, f.tire_crit_tread), 0.85, 1e-12, "crit tread")
	approx(t, tire_condition(f, f.tire_t_opt, 0.5), 0.9226804123711341, 1e-9, "half tread")
	approx(t, tire_condition(f, 100, 0), 0.1, 0, "grip floor")
}

// Slip work heats and wears the tire; a hot tire with no slip cools;
// with the feature off nothing changes. Cold tires grip less.
@(test)
test_tire_temp_wear_update :: proc(t: ^testing.T) {
	car := make_car()
	car.params.features.tire_temp_deg = true
	roll_at(&car, 10)
	w := &car.st.wheels[REAR_RGT]
	w.tire_temp = car.params.features.tire_t_init
	w.tread_depth = 1
	w.spin_vel = 0 // locked wheel at 10 m/s: large slip work
	car_update_wheel_pos(&car)
	wheel_update_force(&car, REAR_RGT, DT_500HZ)
	testing.expectf(t, w.tire_temp > car.params.features.tire_t_init + 0.001,
		"slip work heats tire, T=%.5f", w.tire_temp)
	testing.expectf(t, w.tread_depth < 1 && w.tread_depth > 0.9999,
		"slip work wears tire, tread=%.8f", w.tread_depth)
	approx(t, w.tire_cond, 0.9416253601228824, 1e-6, "cold grip factor applied")

	// hot tire, rolling without slip: air cooling wins
	car2 := make_car()
	car2.params.features.tire_temp_deg = true
	roll_at(&car2, 20)
	w2 := &car2.st.wheels[REAR_RGT]
	w2.tire_temp = 400
	w2.tread_depth = 1
	car_update_wheel_pos(&car2)
	wheel_update_force(&car2, REAR_RGT, DT_500HZ)
	testing.expectf(t, w2.tire_temp < 400 && w2.tire_temp > 399.99,
		"hot tire cools, T=%.5f", w2.tire_temp)

	// feature off: temperature and tread are untouched
	car3 := make_car()
	roll_at(&car3, 10)
	w3 := &car3.st.wheels[REAR_RGT]
	w3.spin_vel = 0
	car_update_wheel_pos(&car3)
	wheel_update_force(&car3, REAR_RGT, DT_500HZ)
	approx(t, w3.tire_temp, car3.params.features.tire_t_opt, 0, "temp inert when off")
	approx(t, w3.tread_depth, 1, 0, "tread inert when off")

	// same locked wheel, cold tire vs feature off: force scales by cond
	car4 := make_car()
	car4.params.features.tire_temp_deg = true
	roll_at(&car4, 10)
	w4 := &car4.st.wheels[REAR_RGT]
	w4.tire_temp = car4.params.features.tire_t_init
	w4.tread_depth = 1
	w4.spin_vel = 0
	car_update_wheel_pos(&car4)
	wheel_update_force(&car4, REAR_RGT, DT_500HZ)
	approx(t, w4.forces.x / w3.forces.x, 0.9416253601228824, 1e-6,
		"cold tire longitudinal force ratio")
}

@(test)
test_air_brake :: proc(t: ^testing.T) {
	car := make_car()
	for i in 0 ..< 4 {
		car.st.wheels[i].ride_height = 0.1
	}
	car.st.vel_local.x = 20
	car.st.air_brake_deploy = 1
	aero_update(&car) // feature off: deployment ignored
	approx(t, car.st.aero.drag, -160.992, 1e-9, "drag, air brake off")
	approx(t, car.st.aero.lift[1], -379.6071050371952, 1e-9, "rear lift, air brake off")

	car.params.features.air_brake = true
	aero_update(&car)
	// extra drag -0.20*20^2, extra rear downforce -0.30*20^2
	approx(t, car.st.aero.drag, -160.992 - 80, 1e-9, "drag, air brake deployed")
	approx(t, car.st.aero.lift[1], -379.6071050371952 - 120, 1e-9, "rear downforce")
	approx(t, car.st.aero.lift[0], -303.6856840297562, 1e-9, "front lift unchanged")

	// deployment follows the brake pedal or the explicit command
	car2 := make_car()
	car2.params.features.air_brake = true
	step(&car2, Control{brake = 0.7, gear = 0}, DT_500HZ)
	approx(t, car2.st.air_brake_deploy, 0.7, 0, "deploy with brake pedal")
	step(&car2, Control{air_brake = 0.3, gear = 0}, DT_500HZ)
	approx(t, car2.st.air_brake_deploy, 0.3, 0, "deploy by command")

	// coasting from 30 m/s, deployed air brake slows the car more
	v_final := [2]f64{}
	for mode in 0 ..< 2 {
		c := make_car()
		c.params.features.air_brake = mode == 1
		roll_at(&c, 30)
		for i in 0 ..< 1000 {
			step(&c, Control{gear = 0, clutch = 1, air_brake = 1}, DT_500HZ)
		}
		v_final[mode] = c.st.vel_local.x
	}
	fmt.printf("air brake coast: v off=%.3f on=%.3f\n", v_final[0], v_final[1])
	testing.expectf(t, v_final[1] < v_final[0] - 0.1,
		"air brake slows coast (%.3f vs %.3f)", v_final[1], v_final[0])
}

// Everything on at once (set through Car_Params): launch, drive,
// brake to a stop, stay finite, tires heat and wear.
@(test)
test_all_features_drive :: proc(t: ^testing.T) {
	p := cavallo_360_params()
	p.features = Features {
		abs = true,
		tcl = true,
		esp = true,
		single_wheel_brake = true,
		tire_temp_deg = true,
		air_brake = true,
	}
	car: Car
	car_init(&car, p, 0, 0, 0)
	approx(t, car.st.wheels[0].tire_temp, car.params.features.tire_t_init, 0,
		"tires start cold with temp feature on")
	gear := 1
	for i in 0 ..< 2500 { // 5 s: launch and accelerate
		ctrl := Control{throttle = 1, gear = gear}
		if i < 100 {
			ctrl.throttle = 0
			ctrl.clutch = 1
		} else if i < 600 {
			ctrl.clutch = 1 - f64(i - 100) / 500.0
		}
		if car.st.engine.rads > 8300 * RPM && gear < 6 &&
		   car.st.trans.gear == gear && car.st.trans.clutch_state != .Releasing {
			gear += 1
		}
		step(&car, ctrl, DT_500HZ)
	}
	testing.expectf(t, car.st.vel_local.x > 25, "accelerated, v=%.2f", car.st.vel_local.x)
	for i in 0 ..< 2500 { // full brake (air brake auto-deploys)
		step(&car, Control{brake = 1, gear = 0, clutch = 1}, DT_500HZ)
	}
	testing.expect(t, finite_car(&car), "finite state with all features")
	// ABS releases the brakes at crawl speed and the magic formula
	// creeps at ~0.1 m/s (upstream needs FEAT_SLOWGRIP to fix this;
	// not ported), so bound the creep instead of demanding a stop.
	testing.expectf(t, math.abs(car.st.vel_local.x) < 0.2,
		"stopped or crawling, v=%.4f", car.st.vel_local.x)
	heated := false
	worn := false
	for i in 0 ..< 4 {
		if car.st.wheels[i].tire_temp > car.params.features.tire_t_init + 1 {
			heated = true
		}
		if car.st.wheels[i].tread_depth < 1 {
			worn = true
		}
	}
	testing.expect(t, heated, "tires heated up")
	testing.expect(t, worn, "tires wore")
}
