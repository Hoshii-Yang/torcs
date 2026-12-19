// Odin-side telemetry: same scripts/format as the original harness
// (tools/telemetry/main.cpp) for direct CSV comparison.
package main

import "core:fmt"
import "core:math"
import "core:os"
import "../../../sim"

DT :: 0.002

car: sim.Car

header :: proc() {
	fmt.println("t,x,y,z,yaw,vx,vy,speed,gear,rpm,steer_cmd,steer_angle,throttle,brake,clutch,spin0,spin1,spin2,spin3,sx0,sx1,sx2,sx3,sa0,sa1,sa2,sa3,fz0,fz1,fz2,fz3")
}

row :: proc(t, steer_cmd: f64, ctrl: sim.Control, x_off: f64 = 0) {
	st := &car.st
	vx, vy := st.vel_local.x, st.vel_local.y
	fmt.printf("%.3f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%.6f,%d,%.3f,%.4f,%.6f,%.4f,%.4f,%.4f",
		t, st.pos.x - x_off, st.pos.y, st.pos.z, st.yaw, vx, vy,
		math.sqrt(vx * vx + vy * vy), st.trans.gear, st.engine.rads / sim.RPM,
		steer_cmd, st.steer, ctrl.throttle, ctrl.brake, ctrl.clutch)
	for i in 0 ..< 4 {fmt.printf(",%.6f", st.wheels[i].spin_vel)}
	for i in 0 ..< 4 {fmt.printf(",%.6f", st.wheels[i].sx)}
	for i in 0 ..< 4 {fmt.printf(",%.6f", st.wheels[i].sa)}
	for i in 0 ..< 4 {fmt.printf(",%.3f", st.wheels[i].forces.z)}
	fmt.println()
}

accel_ctrl :: proc(i, gear: int, allow_shift: bool) -> (sim.Control, int) {
	ctrl := sim.Control{throttle = 1, gear = gear}
	if i < 100 {
		ctrl.throttle = 0
		ctrl.clutch = 1
	} else if i < 600 {
		ctrl.clutch = 1 - f64(i - 100) / 500.0
	}
	g := gear
	if allow_shift && car.st.engine.rads > 8300 * sim.RPM && g < 6 &&
	   car.st.trans.gear == g && car.st.trans.clutch_state != .Releasing {
		g += 1
	}
	return ctrl, g
}

run_accel :: proc() {
	header()
	gear := 1
	for i in 0 ..< 5000 {
		ctrl: sim.Control
		ctrl, gear = accel_ctrl(i, gear, true)
		sim.step(&car, ctrl, DT)
		row(f64(i + 1) * DT, 0, ctrl)
	}
}

run_brake :: proc() {
	for i in 0 ..< 250 {
		sim.step(&car, sim.Control{gear = 0, clutch = 1}, DT)
	}
	car.st.vel_global.x = 30
	car.st.vel_local.x = 30
	for i in 0 ..< 4 {
		spin := 30 / car.st.wheels[i].radius
		car.st.wheels[i].spin_vel = spin
		car.st.wheels[i].prespin_vel = spin
		car.st.wheels[i].axis_in.spin_vel = spin
		car.st.wheels[i].axis_fb.spin_vel = spin
	}
	x0 := car.st.pos.x
	header()
	ctrl := sim.Control{brake = 1, gear = 0, clutch = 1}
	for i in 0 ..< 2500 {
		sim.step(&car, ctrl, DT)
		row(f64(i + 1) * DT, 0, ctrl, x0)
	}
}

run_turn :: proc() {
	header()
	gear := 1
	for i in 0 ..< 5000 {
		ctrl: sim.Control
		steer := 0.0
		if i < 1500 {
			ctrl, gear = accel_ctrl(i, gear, true)
		} else {
			f := min(f64(i - 1500) / 500.0, 1)
			steer = 0.10 * f
			ctrl = sim.Control{throttle = 0.45, gear = gear, steer = steer}
		}
		sim.step(&car, ctrl, DT)
		row(f64(i + 1) * DT, steer, ctrl)
	}
}

dump_config :: proc() {
	st := &car.st
	p := &car.params
	fmt.printf("mass %.10g\n", p.mass)
	fmt.printf("statGC %.10g %.10g %.10g\n", st.stat_gc.x, st.stat_gc.y, st.stat_gc.z)
	fmt.printf("Iinv %.10g %.10g %.10g\n", st.iinv.x, st.iinv.y, st.iinv.z)
	fmt.printf("wheelbase %.10g wheeltrack %.10g\n", st.wheelbase, st.wheeltrack)
	fmt.printf("engine revsLimiter %.10g revsMax %.10g tickover %.10g I %.10g brakeCoeff %.10g brakeLinCoeff %.10g maxTq %.10g\n",
		st.engine.revs_limiter, st.engine.revs_max, p.engine.tickover,
		p.engine.inertia, st.engine.brake_coeff, p.engine.brake_lin_coeff,
		st.engine.max_tq)
	for i in 0 ..< st.engine.curve_nb_pts {
		fmt.printf("curve %d rads %.10g a %.10g b %.10g\n", i,
			st.engine.curve[i].rads, st.engine.curve[i].a, st.engine.curve[i].b)
	}
	for i in 0 ..< sim.MAX_GEARS {
		fmt.printf("gear %d overallRatio %.10g driveI %.10g freeI %.10g eff %.10g\n",
			i - 1, st.trans.overall_ratio[i], st.trans.drive_i[i],
			st.trans.free_i[i], st.trans.gear_eff[i])
	}
	fmt.printf("steer lock %.10g maxSpeed %.10g\n", p.steer_lock, p.steer_max_speed)
	fmt.printf("brake rep %.10g coeff %.10g ebrake %.10g\n",
		p.brake_rep, p.brake_coeff, p.ebrake_pressure)
	fmt.printf("aero drag %.10g lift %.10g %.10g\n", st.aero.drag, st.aero.lift[0], st.aero.lift[1])
	for i in 0 ..< 4 {
		w := &st.wheels[i]
		fmt.printf("wheel %d radius %.10g mu %.10g I %.10g mass %.10g weight0 %.10g staticPos %.10g %.10g rideHeight %.10g\n",
			i, w.radius, w.mu, w.inertia, w.mass, w.weight0,
			w.static_pos.x, w.static_pos.y, w.ride_height)
		fmt.printf("wheel %d susp k %.10g f0 %.10g x0 %.10g xMax %.10g bumpC1 %.10g reboundC1 %.10g\n",
			i, w.susp.k, w.susp.f0, w.susp.x0, w.susp.x_max,
			w.susp.bump.c1, w.susp.rebound.c1)
		fmt.printf("wheel %d brake coeff %.10g radius %.10g I %.10g\n",
			i, w.brake_coeff, w.brake_radius, p.wheels[i].brake.inertia)
		fmt.printf("wheel %d pacejka mfC %.10g mfB %.10g mfE %.10g lfK %.10g opLoad %.10g\n",
			i, w.mf_c, w.mf_b, w.mf_e, w.lf_k, w.op_load)
	}
	d := &st.diffs[sim.DIFF_REAR]
	fmt.printf("reardiff type %d ratio %.10g eff %.10g bias %.10g dTqMin %.10g dTqMax %.10g dSlipMax %.10g lockInputTq %.10g viscosity %.10g\n",
		int(p.diffs[sim.DIFF_REAR].type), d.ratio, d.efficiency, d.bias,
		d.d_tq_min, d.d_tq_max, d.d_slip_max, d.lock_input_tq, d.viscosity)
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: telemetry-odin accel|brake|turn|config")
		os.exit(1)
	}
	sim.car_init(&car, sim.cavallo_360_params(), 0, 0, 0)
	switch os.args[1] {
	case "accel": run_accel()
	case "brake": run_brake()
	case "turn": run_turn()
	case "config": dump_config()
	case:
		fmt.eprintln("unknown script", os.args[1])
		os.exit(1)
	}
}
