package vehicle

import "core:fmt"
import "core:math"
import "core:testing"

import "../params"

// Real data in reference/; #directory makes this CWD-independent.
CAVALLO_XML :: #directory + "/../reference/speed-dreams-data/data/cars/models/sc-cavallo-360/sc-cavallo-360.xml"

RPM_TO_RADS :: 0.104719755 // upstream params.cpp constant
DEG_TO_RAD :: math.PI / 180

@(private)
must_parse :: proc(t: ^testing.T, xml: string) -> ^params.Node {
	root, err := params.parse(xml)
	testing.expect_value(t, err, params.Error.None)
	return root
}

@(private)
destroy_params :: proc(root: ^params.Node) {
	params.destroy(root)
}

@(private)
expect_approx :: proc(t: ^testing.T, got, want, tol: f64, what: string) {
	testing.expectf(t, math.abs(got - want) <= tol, "%s: got %v, want %v (tol %v)", what, got, want, tol)
}

// 1.6: sc-cavallo-360.xml mapped field by field. Expected values are the XML
// originals, converted to SI where the unit demands it.
@(test)
test_cavallo_360_mapping :: proc(t: ^testing.T) {
	v, err := load_file(CAVALLO_XML)
	testing.expect_value(t, err, Error.None)
	defer destroy(v)

	testing.expect_value(t, v.name, "Cavallo 360")
	testing.expect_value(t, v.category, "Supercars")

	// Car body / mass.
	expect_approx(t, v.mass, 1360.0, 1e-9, "mass kg")
	expect_approx(t, v.body_length, 4.45, 1e-12, "body length")
	expect_approx(t, v.body_width, 1.922, 1e-12, "body width")
	expect_approx(t, v.body_height, 1.2, 1e-12, "body height")
	expect_approx(t, v.overall_width, 2.050, 1e-12, "overall width")
	expect_approx(t, v.gc_height, 0.25, 1e-12, "GC height")
	expect_approx(t, v.front_rear_weight_repartition, 0.44, 1e-12, "front weight fraction")
	expect_approx(t, v.mass_repartition_coefficient, 0.8, 1e-12, "mass repartition coeff")
	expect_approx(t, v.fuel_tank, 95.0, 1e-12, "fuel tank l")
	expect_approx(t, v.initial_fuel, 95.0, 1e-12, "initial fuel l")

	// Engine: XML revs are rpm, struct stores rad/s.
	e := v.engine
	expect_approx(t, e.capacity_l, 3.6, 1e-12, "capacity l")
	testing.expect_value(t, e.cylinders, 8)
	testing.expect_value(t, e.shape, "v")
	testing.expect_value(t, e.position, "rear-mid")
	expect_approx(t, e.inertia, 0.1423, 1e-12, "engine inertia")
	expect_approx(t, e.revs_max, 9000 * RPM_TO_RADS, 1e-9, "revs maxi 9000rpm in rad/s")
	expect_approx(t, e.revs_limiter, 8500 * RPM_TO_RADS, 1e-9, "revs limiter 8500rpm")
	expect_approx(t, e.tickover, 900 * RPM_TO_RADS, 1e-9, "tickover 900rpm")
	expect_approx(t, e.fuel_cons_factor, 1.25, 1e-12, "fuel cons factor")
	testing.expect_value(t, e.turbo, false)

	// Torque curve: 11 points, peak 373.0 N.m at 4750 rpm.
	testing.expect_value(t, len(e.curve), 11)
	expect_approx(t, e.curve[0].rads, 0, 1e-12, "curve[0] rpm")
	expect_approx(t, e.curve[0].torque, 200.0, 1e-12, "curve[0] Tq")
	expect_approx(t, e.curve[5].rads, 4750 * RPM_TO_RADS, 1e-9, "curve[5] 4750rpm")
	expect_approx(t, e.curve[5].torque, 373.0, 1e-12, "curve[5] peak Tq")
	expect_approx(t, e.curve[10].rads, 9000 * RPM_TO_RADS, 1e-9, "curve[10] 9000rpm")
	expect_approx(t, e.curve[10].torque, 200.0, 1e-12, "curve[10] Tq")
	for i in 1 ..< len(e.curve) {
		testing.expectf(t, e.curve[i].rads > e.curve[i - 1].rads, "curve rpm not increasing at %d", i)
	}

	// Gearbox: reverse + neutral + 6 forward gears.
	testing.expect_value(t, v.gear_max, 6)
	testing.expect_value(t, v.gear_min, -1)
	testing.expect_value(t, len(v.gears), 8)
	expect_approx(t, v.gears[0].ratio, -3.0, 1e-12, "reverse ratio")
	expect_approx(t, v.gears[1].ratio, 0, 0, "neutral ratio")
	expect_approx(t, v.gears[2].ratio, 3.6, 1e-12, "1st ratio")
	expect_approx(t, v.gears[7].ratio, 0.85, 1e-12, "6th ratio")
	expect_approx(t, v.gears[2].efficiency, 0.954, 1e-12, "1st efficiency")
	expect_approx(t, v.shift_time, 0.1, 1e-12, "shift time")
	expect_approx(t, v.clutch_inertia, 0.1150, 1e-12, "clutch inertia")

	// Drivetrain / differentials.
	testing.expect_value(t, v.drivetrain_type, Drivetrain_Type.RWD)
	expect_approx(t, v.drivetrain_inertia, 0.0091, 1e-12, "drivetrain inertia")
	testing.expect_value(t, v.front_differential.type, Differential_Type.None)
	testing.expect_value(t, v.rear_differential.type, Differential_Type.Limited_Slip)
	expect_approx(t, v.rear_differential.ratio, 4.1, 1e-12, "final drive ratio")
	expect_approx(t, v.rear_differential.efficiency, 0.949, 1e-12, "rear diff efficiency")
	expect_approx(t, v.rear_differential.locking_torque, 25, 1e-12, "locking input torque")
	expect_approx(t, v.rear_differential.max_slip_bias, 0.3, 1e-12, "max slip bias")
	expect_approx(t, v.rear_differential.inertia, 0.0488, 1e-12, "rear diff inertia")

	// Steer / brakes system.
	expect_approx(t, v.steer_lock, 45 * DEG_TO_RAD, 1e-12, "steer lock 45deg")
	expect_approx(t, v.max_steer_speed, 120 * DEG_TO_RAD, 1e-12, "max steer speed 120deg/s")
	expect_approx(t, v.brake_repartition, 0.54, 1e-12, "brake repartition")
	expect_approx(t, v.brake_max_pressure, 18000 * 1000, 1e-6, "max pressure 18000kPa in Pa")
	expect_approx(t, v.brake_emergency_pressure, 5000 * 1000, 1e-6, "emergency pressure")

	// Axles / wheelbase.
	expect_approx(t, v.front_axle.xpos, 1.22, 1e-12, "front axle xpos")
	expect_approx(t, v.rear_axle.xpos, -1.40, 1e-12, "rear axle xpos")
	expect_approx(t, v.front_axle.xpos - v.rear_axle.xpos, 2.62, 1e-12, "wheelbase")

	// Wheels (FR, FL, RR, RL): XML mm/in/PSI/%/C converted to SI.
	fr := v.wheels[WHEEL_FR]
	expect_approx(t, fr.ypos, -0.835, 1e-12, "FR ypos")
	expect_approx(t, v.wheels[WHEEL_FL].ypos, 0.835, 1e-12, "FL ypos")
	expect_approx(t, fr.rim_diameter, 19 * 0.0254, 1e-12, "FR rim 19in in m")
	expect_approx(t, fr.tire_width, 0.225, 1e-12, "FR tire width 225mm")
	expect_approx(t, v.wheels[WHEEL_RR].tire_width, 0.285, 1e-12, "RR tire width 285mm")
	expect_approx(t, fr.tire_ratio, 0.35, 1e-12, "FR tire ratio")
	expect_approx(t, fr.inertia, 1.57, 1e-12, "FR wheel inertia")
	expect_approx(t, v.wheels[WHEEL_RR].inertia, 2.19, 1e-12, "RR wheel inertia")
	expect_approx(t, fr.mass, 26.35, 1e-12, "FR wheel mass")
	expect_approx(t, fr.ride_height, 0.100, 1e-12, "FR ride height 100mm")
	expect_approx(t, fr.toe, 0.1 * DEG_TO_RAD, 1e-12, "FR toe 0.1deg")
	expect_approx(t, v.wheels[WHEEL_FL].toe, -0.1 * DEG_TO_RAD, 1e-12, "FL toe -0.1deg")
	expect_approx(t, fr.pressure, 29.0 * 6894.76, 1e-6, "FR pressure 29PSI in Pa")
	expect_approx(t, fr.stiffness, 22.0, 1e-12, "FR stiffness")
	expect_approx(t, fr.dynamic_friction, 0.35, 1e-12, "FR dynamic friction 35%")
	expect_approx(t, fr.elasticity_factor, 0.86, 1e-12, "FR elasticity")
	expect_approx(t, fr.operating_load, 3200, 1e-9, "FR operating load")
	expect_approx(t, v.wheels[WHEEL_RR].operating_load, 3800, 1e-9, "RR operating load")
	expect_approx(t, fr.mu, 1.3, 1e-12, "FR mu")
	expect_approx(t, fr.optimal_temperature, 80 + 273.15, 1e-9, "FR optimal temp 80C in K")

	// Suspensions: XML kN/m -> N/m.
	expect_approx(t, v.suspensions[WHEEL_FR].spring_rate, 67000, 1e-6, "front spring 67kN/m")
	expect_approx(t, v.suspensions[WHEEL_RR].spring_rate, 69000, 1e-6, "rear spring 69kN/m")
	expect_approx(t, v.suspensions[WHEEL_FR].course, 0.160, 1e-12, "suspension course")
	expect_approx(t, v.suspensions[WHEEL_FR].slow_bump, 7000, 1e-6, "slow bump 7kN/m/s")
	expect_approx(t, v.suspensions[WHEEL_FR].slow_rebound, 14000, 1e-6, "slow rebound")
	expect_approx(t, v.front_anti_roll_bar.spring_rate, 0, 0, "front ARB spring")

	// Brakes: XML mm/cm2 -> m/m2.
	expect_approx(t, v.brakes[WHEEL_FR].disk_diameter, 0.380, 1e-12, "front disk 380mm")
	expect_approx(t, v.brakes[WHEEL_RR].disk_diameter, 0.355, 1e-12, "rear disk 355mm")
	expect_approx(t, v.brakes[WHEEL_FR].piston_area, 49.13e-4, 1e-12, "front piston 49.13cm2")
	expect_approx(t, v.brakes[WHEEL_FR].mu, 0.3, 1e-12, "brake mu")
	testing.expect_value(t, v.brakes[WHEEL_FR].enable_abs, true)

	// Aerodynamics.
	expect_approx(t, v.cx, 0.32, 1e-12, "Cx")
	expect_approx(t, v.front_area, 1.95, 1e-12, "front area")
	expect_approx(t, v.front_clift, 0.56, 1e-12, "front Clift")
	expect_approx(t, v.rear_clift, 0.70, 1e-12, "rear Clift")
	expect_approx(t, v.front_wing.xpos, 1.22, 1e-12, "front wing xpos")
	expect_approx(t, v.rear_wing.xpos, -1.40, 1e-12, "rear wing xpos")

	fmt.printf(
		"cavallo: mass %.0f kg, revs_max %.1f rad/s (9000 rpm), curve %d pts peak %.1f Nm, gears %d+R, final drive %.1f\n",
		v.mass,
		e.revs_max,
		len(e.curve),
		e.curve[5].torque,
		v.gear_max,
		v.rear_differential.ratio,
	)
}

// Missing sections/fields fall back to SimuV2.1 defaults (old TORCS cars).
@(test)
test_vehicle_defaults_for_missing_fields :: proc(t: ^testing.T) {
	v, err := load_file(CAVALLO_XML) // sanity: real file loads
	testing.expect_value(t, err, Error.None)
	destroy(v)

	// Minimal car: only a mass. Everything else defaults, nothing crashes.
	root := must_parse(t, `<params name="min"><section name="Car"><attnum name="mass" unit="kg" val="900"/></section></params>`)
	defer destroy_params(root)
	m := load(root)
	defer destroy(m)
	expect_approx(t, m.mass, 900, 1e-12, "minimal mass")
	expect_approx(t, m.body_length, 4.7, 1e-12, "default body length")
	expect_approx(t, m.engine.revs_max, 1000, 1e-12, "default revs max rad/s")
	testing.expect_value(t, len(m.engine.curve), 0)
	testing.expect_value(t, m.gear_max, 0)
	testing.expect_value(t, m.gear_min, 0)
	testing.expect_value(t, m.drivetrain_type, Drivetrain_Type.RWD)
	expect_approx(t, m.wheels[WHEEL_FR].mu, 1.0, 1e-12, "default wheel mu")
	expect_approx(t, m.suspensions[WHEEL_FR].spring_rate, 175000, 1e-9, "default spring")
	expect_approx(t, m.cx, 0.4, 1e-12, "default Cx")
}
