// Package vehicle maps a Speed Dreams / TORCS car params XML onto a plain
// Vehicle_Params struct. This is the data layer only (Phase 1.6): no physics
// yet. Field set and defaults follow the SimuV2.1 config code
// (reference/speed-dreams-2.3.0/src/modules/simu/simuv2.1/{car,engine,
// transmission,differential,wheel,susp,axle,brake,aero,steer}.cpp), so the
// Phase 2 port can consume these values exactly as upstream does.
//
// All values are SI, because params.get_num applies the upstream unit
// conversion: engine speeds are rad/s (XML: rpm), angles rad (XML: deg),
// tire width/rim diameter/ride height m (XML: mm/in/mm), spring rates N/m
// (XML: kN/m), brake pressure Pa (XML: kPa), temperatures K (XML: C),
// dynamic friction a fraction (XML: %). Field names carry the unit where it
// could be mistaken. Use params.get_num_raw to audit against the XML text.
//
// Wheel/suspension/brake arrays use the upstream index order:
// 0 = front right, 1 = front left, 2 = rear right, 3 = rear left.
package vehicle

import "base:runtime"
import "core:strings"

import "../params"

WHEEL_FR :: 0
WHEEL_FL :: 1
WHEEL_RR :: 2
WHEEL_RL :: 3

Drivetrain_Type :: enum {
	RWD,
	FWD,
	Four_WD,
}

Differential_Type :: enum {
	None,
	Spool,
	Free,
	Limited_Slip,
}

Torque_Point :: struct {
	rads:   f64, // engine speed, rad/s (XML "rpm")
	torque: f64, // N.m
}

Engine_Params :: struct {
	capacity_l:         f64,
	cylinders:          int,
	shape:              string, // owned; "v", "l", ...
	position:           string, // owned; "front", "rear-mid", ...
	inertia:            f64, // kg.m2
	revs_max:           f64, // rad/s
	revs_limiter:       f64, // rad/s
	tickover:           f64, // rad/s (idle)
	fuel_cons_factor:   f64,
	brake_coeff:        f64, // engine braking, quadratic
	brake_lin_coeff:    f64, // engine braking, linear
	turbo:              bool,
	turbo_rpm:          f64, // rad/s
	turbo_factor:       f64,
	turbo_lag:          f64,
	curve:              [dynamic]Torque_Point, // owned, in XML order
}

Gear_Params :: struct {
	ratio:      f64, // 0 = gear not present
	inertia:    f64, // kg.m2
	efficiency: f64,
}

Differential_Params :: struct {
	type:             Differential_Type,
	inertia:          f64, // kg.m2
	efficiency:       f64,
	ratio:            f64, // final drive ratio
	bias:             f64,
	min_torque_bias:  f64,
	max_torque_bias:  f64,
	max_slip_bias:    f64,
	locking_torque:   f64, // N.m
	viscosity_factor: f64,
}

Axle_Params :: struct {
	xpos:        f64, // m from CG, + = front
	inertia:     f64, // kg.m2
	roll_center: f64, // m
}

Wheel_Params :: struct {
	ypos:                f64, // m from centreline, + = left
	rim_diameter:        f64, // m
	tire_width:          f64, // m
	tire_height:         f64, // m, -1 if derived from ratio (upstream)
	tire_ratio:          f64, // height/width
	inertia:             f64, // kg.m2
	mass:                f64, // kg
	ride_height:         f64, // m
	toe:                 f64, // rad
	camber:              f64, // rad
	pressure:            f64, // Pa
	stiffness:           f64, // Pacejka Ca factor ("stiffness")
	dynamic_friction:    f64, // fraction ("dynamic friction", % in XML)
	elasticity_factor:   f64,
	operating_load:      f64, // N
	mu:                  f64,
	load_factor_max:     f64,
	load_factor_min:     f64,
	// Tire temperature / wear model inputs (present in the data; SimuV2.1
	// base does not consume all of them, V4 features do).
	initial_temperature: f64, // K
	optimal_temperature: f64, // K
	hysteresis:          f64,
	cooling_factor:      f64,
	lateral_mu_heat_factor:      f64,
	longitudinal_mu_heat_factor: f64,
	speed_cooling_factor:        f64,
	tread_water_drain_speed:     f64,
	wear:                f64,
}

Suspension_Params :: struct {
	spring_rate:           f64, // N/m
	course:                f64, // m, max travel
	bellcrank:             f64,
	packers:               f64, // m
	slow_bump:             f64, // N/m/s
	slow_rebound:          f64, // N/m/s
	fast_bump:             f64, // N/m/s
	fast_rebound:          f64, // N/m/s
	bump_limit_velocity:   f64, // m/s
	rebound_limit_velocity: f64, // m/s
}

Brake_Params :: struct {
	disk_diameter: f64, // m
	piston_area:   f64, // m2
	mu:            f64,
	inertia:       f64, // kg.m2
	enable_abs:    bool,
}

Wing_Params :: struct {
	xpos:  f64, // m
	zpos:  f64, // m
	area:  f64, // m2
	angle: f64, // rad
}

Vehicle_Params :: struct {
	name:     string, // params name, e.g. "Cavallo 360"; owned
	category: string, // owned

	// Car body / mass (car.cpp)
	body_length:    f64, // m
	body_width:     f64, // m
	body_height:    f64, // m
	overall_length: f64, // m
	overall_width:  f64, // m
	mass:           f64, // kg
	gc_height:      f64, // m
	front_rear_weight_repartition:     f64, // fraction on the front axle
	front_right_left_weight_repartition: f64,
	rear_right_left_weight_repartition:  f64,
	mass_repartition_coefficient:      f64,
	fuel_tank:    f64, // l
	initial_fuel: f64, // l
	driver_pos:   [3]f64, // m
	bonnet_pos:   [3]f64, // m

	engine:       Engine_Params,
	clutch_inertia: f64, // kg.m2
	shift_time:   f64, // s

	// gears[0] = reverse, gears[1] = neutral (always ratio 0),
	// gears[2..] = 1st..Nth, mirroring upstream indexing. gear_max is the
	// highest forward gear number (6 for the Cavallo), gear_min -1 if a
	// reverse gear exists else 0.
	gears:    [dynamic]Gear_Params, // owned
	gear_max: int,
	gear_min: int,

	drivetrain_type:    Drivetrain_Type,
	drivetrain_inertia: f64, // kg.m2
	front_differential:   Differential_Params,
	rear_differential:    Differential_Params,
	central_differential: Differential_Params,

	steer_lock:      f64, // rad
	steer_wheel_rotation: f64, // rad
	max_steer_speed: f64, // rad/s

	brake_repartition:     f64, // fraction to the front
	brake_max_pressure:    f64, // Pa
	brake_emergency_pressure: f64, // Pa

	front_axle: Axle_Params,
	rear_axle:  Axle_Params,

	wheels:      [4]Wheel_Params,
	suspensions: [4]Suspension_Params,
	brakes:      [4]Brake_Params,
	front_anti_roll_bar: Suspension_Params, // spring/course/bellcrank only
	rear_anti_roll_bar:  Suspension_Params,

	// Aerodynamics (aero.cpp)
	cx:         f64,
	front_area: f64, // m2
	front_clift: f64,
	rear_clift:  f64,
	front_wing: Wing_Params,
	rear_wing:  Wing_Params,

	allocator: runtime.Allocator,
}

Error :: enum {
	None,
	File_Error,
	Parse_Error,
}

// load_file parses a car XML file and maps it to Vehicle_Params.
load_file :: proc(path: string, allocator := context.allocator) -> (^Vehicle_Params, Error) {
	root, perr := params.parse_file(path, allocator)
	if perr != .None {
		return nil, .File_Error
	}
	defer params.destroy(root, allocator)
	return load(root, allocator), .None
}

// load maps a parsed params tree (caller still owns it; strings are cloned).
// Missing sections/fields fall back to the SimuV2.1 config defaults, so old
// TORCS cars with fewer fields still load.
load :: proc(root: ^params.Node, allocator := context.allocator) -> ^Vehicle_Params {
	v := new(Vehicle_Params, allocator)
	v.allocator = allocator
	v.name = strings.clone(root.name, allocator)
	v.category = strings.clone(params.get_str(root, "Car/category", ""), allocator)

	// --- Car (car.cpp defaults) ---
	v.body_length = params.get_num(root, "Car/body length", 4.7)
	v.body_width = params.get_num(root, "Car/body width", 1.9)
	v.overall_length = params.get_num(root, "Car/overall length", v.body_length)
	v.overall_width = params.get_num(root, "Car/overall width", v.body_width)
	v.body_height = params.get_num(root, "Car/body height", 1.2)
	v.mass = params.get_num(root, "Car/mass", 1500)
	v.front_rear_weight_repartition = params.get_num(root, "Car/front-rear weight repartition", 0.5)
	v.front_right_left_weight_repartition = params.get_num(root, "Car/front right-left weight repartition", 0.5)
	v.rear_right_left_weight_repartition = params.get_num(root, "Car/rear right-left weight repartition", 0.5)
	v.gc_height = params.get_num(root, "Car/GC height", 0.5)
	v.fuel_tank = params.get_num(root, "Car/fuel tank", 80)
	v.initial_fuel = params.get_num(root, "Car/initial fuel", 80)
	v.mass_repartition_coefficient = params.get_num(root, "Car/mass repartition coefficient", 1.0)
	v.driver_pos = {
		params.get_num(root, "Driver/xpos", 0),
		params.get_num(root, "Driver/ypos", 0),
		params.get_num(root, "Driver/zpos", 0),
	}
	v.bonnet_pos = {
		params.get_num(root, "Bonnet/xpos", v.driver_pos.x),
		params.get_num(root, "Bonnet/ypos", v.driver_pos.y),
		params.get_num(root, "Bonnet/zpos", v.driver_pos.z),
	}

	// --- Engine (engine.cpp defaults) ---
	e := &v.engine
	e.capacity_l = params.get_num(root, "Engine/capacity", 0)
	e.cylinders = int(params.get_num(root, "Engine/cylinders", 0))
	e.shape = strings.clone(params.get_str(root, "Engine/shape", ""), allocator)
	e.position = strings.clone(params.get_str(root, "Engine/position", ""), allocator)
	e.inertia = params.get_num(root, "Engine/inertia", 0.2423)
	e.revs_limiter = params.get_num(root, "Engine/revs limiter", 800)
	e.revs_max = params.get_num(root, "Engine/revs maxi", 1000)
	e.tickover = params.get_num(root, "Engine/tickover", 150)
	e.fuel_cons_factor = params.get_num(root, "Engine/fuel cons factor", 0.0622)
	e.brake_coeff = params.get_num(root, "Engine/brake coefficient", 0.03)
	e.brake_lin_coeff = params.get_num(root, "Engine/brake linear coefficient", 0.03)
	e.turbo = params.get_bool(root, "Engine/turbo", false)
	e.turbo_rpm = params.get_num(root, "Engine/turbo rpm", 0)
	e.turbo_factor = params.get_num(root, "Engine/turbo factor", 1)
	e.turbo_lag = params.get_num(root, "Engine/turbo lag", 0)
	e.curve = make([dynamic]Torque_Point, allocator)
	if pts := params.get_section(root, "Engine/data points"); pts != nil {
		kids := params.sections(pts, allocator)
		defer delete(kids, allocator)
		for pt in kids {
			append(&e.curve, Torque_Point{
				rads   = params.get_num(pt, "rpm", e.revs_max),
				torque = params.get_num(pt, "Tq", 0),
			})
		}
	}

	v.clutch_inertia = params.get_num(root, "Clutch/inertia", 0.12)
	v.shift_time = params.get_num(root, "Gearbox/shift time", 0.2)

	// --- Gearbox (transmission.cpp): r, n, 1, 2, ... until absent ---
	v.gears = make([dynamic]Gear_Params, allocator)
	append(&v.gears, read_gear(root, "Gearbox/gears/r")) // reverse
	append(&v.gears, Gear_Params{efficiency = 1})        // neutral
	for i := 1;; i += 1 {
		path := strings.concatenate({"Gearbox/gears/", itoa(i)}, context.temp_allocator)
		if !params.has(root, path) {
			break
		}
		append(&v.gears, read_gear(root, path))
	}
	v.gear_max = 0
	for i := len(v.gears) - 1; i >= 2; i -= 1 {
		if v.gears[i].ratio != 0 {
			v.gear_max = i - 1
			break
		}
	}
	v.gear_min = v.gears[0].ratio != 0 ? -1 : 0

	// --- Drivetrain + differentials (differential.cpp defaults) ---
	switch params.get_str(root, "Drivetrain/type", "RWD") {
	case "FWD":
		v.drivetrain_type = .FWD
	case "4WD":
		v.drivetrain_type = .Four_WD
	case:
		v.drivetrain_type = .RWD
	}
	v.drivetrain_inertia = params.get_num(root, "Drivetrain/inertia", 0)
	v.front_differential = read_differential(root, "Front Differential")
	v.rear_differential = read_differential(root, "Rear Differential")
	v.central_differential = read_differential(root, "Central Differential")

	// --- Steer (steer.cpp defaults) ---
	v.steer_lock = params.get_num(root, "Steer/steer lock", 0.43)
	v.steer_wheel_rotation = params.get_num(root, "Steer/steering wheel rotation", 0)
	v.max_steer_speed = params.get_num(root, "Steer/max steer speed", 1.0)

	// --- Brake system (brake.cpp defaults) ---
	v.brake_repartition = params.get_num(root, "Brake System/front-rear brake repartition", 0.5)
	v.brake_max_pressure = params.get_num(root, "Brake System/max pressure", 1_000_000)
	v.brake_emergency_pressure = params.get_num(root, "Brake System/emergency brake pressure", 0)

	// --- Axles (axle.cpp defaults) ---
	v.front_axle = read_axle(root, "Front Axle")
	v.rear_axle = read_axle(root, "Rear Axle")

	// --- Wheels / suspensions / brakes, upstream index order ---
	wheel_sects := [4]string{"Front Right Wheel", "Front Left Wheel", "Rear Right Wheel", "Rear Left Wheel"}
	susp_sects := [4]string{
		"Front Right Suspension",
		"Front Left Suspension",
		"Rear Right Suspension",
		"Rear Left Suspension",
	}
	brake_sects := [4]string{"Front Right Brake", "Front Left Brake", "Rear Right Brake", "Rear Left Brake"}
	for i in 0 ..< 4 {
		v.wheels[i] = read_wheel(root, wheel_sects[i])
		v.suspensions[i] = read_suspension(root, susp_sects[i])
		v.brakes[i] = read_brake(root, brake_sects[i])
	}
	v.front_anti_roll_bar = read_suspension(root, "Front Anti-Roll Bar")
	v.rear_anti_roll_bar = read_suspension(root, "Rear Anti-Roll Bar")

	// --- Aerodynamics (aero.cpp defaults) ---
	v.cx = params.get_num(root, "Aerodynamics/Cx", 0.4)
	v.front_area = params.get_num(root, "Aerodynamics/front area", 2.5)
	v.front_clift = params.get_num(root, "Aerodynamics/front Clift", 0)
	v.rear_clift = params.get_num(root, "Aerodynamics/rear Clift", 0)
	v.front_wing = read_wing(root, "Front Wing")
	v.rear_wing = read_wing(root, "Rear Wing")

	return v
}

// destroy frees a Vehicle_Params.
destroy :: proc(v: ^Vehicle_Params) {
	if v == nil {
		return
	}
	allocator := v.allocator
	delete(v.name, allocator)
	delete(v.category, allocator)
	delete(v.engine.shape, allocator)
	delete(v.engine.position, allocator)
	delete(v.engine.curve)
	delete(v.gears)
	free(v, allocator)
}

@(private)
read_gear :: proc(root: ^params.Node, path: string) -> Gear_Params {
	return Gear_Params{
		ratio      = params.get_num(root, strings.concatenate({path, "/ratio"}, context.temp_allocator), 0),
		inertia    = params.get_num(root, strings.concatenate({path, "/inertia"}, context.temp_allocator), 0),
		efficiency = params.get_num(root, strings.concatenate({path, "/efficiency"}, context.temp_allocator), 1),
	}
}

@(private)
read_differential :: proc(root: ^params.Node, section: string) -> Differential_Params {
	sec := params.get_section(root, section)
	d := Differential_Params{
		type             = .None,
		inertia          = 0.1,
		efficiency       = 1,
		ratio            = 1,
		bias             = 0.1,
		min_torque_bias  = 0.05,
		max_torque_bias  = 0.80,
		max_slip_bias    = 0.75,
		locking_torque   = 300,
		viscosity_factor = 2,
	}
	if sec == nil {
		return d
	}
	switch params.get_str(sec, "type", "NONE") {
	case "SPOOL":
		d.type = .Spool
	case "FREE":
		d.type = .Free
	case "LIMITED SLIP":
		d.type = .Limited_Slip
	case:
		d.type = .None
	}
	d.inertia = params.get_num(sec, "inertia", d.inertia)
	d.efficiency = params.get_num(sec, "efficiency", d.efficiency)
	d.ratio = params.get_num(sec, "ratio", d.ratio)
	d.bias = params.get_num(sec, "bias", d.bias)
	d.min_torque_bias = params.get_num(sec, "min torque bias", d.min_torque_bias)
	d.max_torque_bias = params.get_num(sec, "max torque bias", d.max_torque_bias)
	d.max_slip_bias = params.get_num(sec, "max slip bias", d.max_slip_bias)
	d.locking_torque = params.get_num(sec, "locking input torque", d.locking_torque)
	d.viscosity_factor = params.get_num(sec, "viscosity factor", d.viscosity_factor)
	return d
}

@(private)
read_axle :: proc(root: ^params.Node, section: string) -> Axle_Params {
	return Axle_Params{
		xpos        = params.get_num(root, strings.concatenate({section, "/xpos"}, context.temp_allocator), 0),
		inertia     = params.get_num(root, strings.concatenate({section, "/inertia"}, context.temp_allocator), 0.15),
		roll_center = params.get_num(root, strings.concatenate({section, "/roll center"}, context.temp_allocator), 0.15),
	}
}

@(private)
read_wheel :: proc(root: ^params.Node, section: string) -> Wheel_Params {
	sec := params.get_section(root, section)
	// wheel.cpp defaults; operating_load default depends on corner weight
	// upstream (weight0*1.2), approximated here as 0 = "derive later".
	w := Wheel_Params{
		pressure           = 275600,
		rim_diameter       = 0.33,
		tire_width         = 0.145,
		tire_height        = -1,
		tire_ratio         = 0.75,
		mu                 = 1,
		inertia            = 1.5,
		ride_height        = 0.20,
		stiffness          = 30,
		dynamic_friction   = 0.8,
		elasticity_factor  = 0.7,
		load_factor_max    = 1.6,
		load_factor_min    = 0.8,
		mass               = 20,
	}
	if sec == nil {
		return w
	}
	w.ypos = params.get_num(sec, "ypos", 0)
	w.pressure = params.get_num(sec, "pressure", w.pressure)
	w.rim_diameter = params.get_num(sec, "rim diameter", w.rim_diameter)
	w.tire_width = params.get_num(sec, "tire width", w.tire_width)
	w.tire_height = params.get_num(sec, "tire height", w.tire_height)
	w.tire_ratio = params.get_num(sec, "tire height-width ratio", w.tire_ratio)
	w.mu = params.get_num(sec, "mu", w.mu)
	w.inertia = params.get_num(sec, "inertia", w.inertia)
	w.ride_height = params.get_num(sec, "ride height", w.ride_height)
	w.toe = params.get_num(sec, "toe", 0)
	w.camber = params.get_num(sec, "camber", 0)
	w.stiffness = params.get_num(sec, "stiffness", w.stiffness)
	w.dynamic_friction = params.get_num(sec, "dynamic friction", w.dynamic_friction)
	w.elasticity_factor = params.get_num(sec, "elasticity factor", w.elasticity_factor)
	w.load_factor_max = params.get_num(sec, "load factor max", w.load_factor_max)
	w.load_factor_min = params.get_num(sec, "load factor min", w.load_factor_min)
	w.operating_load = params.get_num(sec, "operating load", 0)
	w.mass = params.get_num(sec, "mass", w.mass)
	w.initial_temperature = params.get_num(sec, "initial temperature", 0)
	w.optimal_temperature = params.get_num(sec, "optimal temperature", 0)
	w.hysteresis = params.get_num(sec, "hysteresis", 0)
	w.cooling_factor = params.get_num(sec, "tire cooling factor", 0)
	w.lateral_mu_heat_factor = params.get_num(sec, "lateral mu heat factor", 0)
	w.longitudinal_mu_heat_factor = params.get_num(sec, "longitudinal mu heat factor", 0)
	w.speed_cooling_factor = params.get_num(sec, "tire speed cooling factor", 0)
	w.tread_water_drain_speed = params.get_num(sec, "tread water drain speed", 0)
	w.wear = params.get_num(sec, "wear", 0)
	return w
}

@(private)
read_suspension :: proc(root: ^params.Node, section: string) -> Suspension_Params {
	sec := params.get_section(root, section)
	s := Suspension_Params{
		spring_rate            = 175000,
		course                 = 0.5,
		bellcrank              = 1,
		bump_limit_velocity    = 0.5,
		rebound_limit_velocity = 0.5,
	}
	if sec == nil {
		return s
	}
	s.spring_rate = params.get_num(sec, "spring", s.spring_rate)
	s.course = params.get_num(sec, "suspension course", s.course)
	s.bellcrank = params.get_num(sec, "bellcrank", s.bellcrank)
	s.packers = params.get_num(sec, "packers", 0)
	s.slow_bump = params.get_num(sec, "slow bump", 0)
	s.slow_rebound = params.get_num(sec, "slow rebound", 0)
	s.fast_bump = params.get_num(sec, "fast bump", 0)
	s.fast_rebound = params.get_num(sec, "fast rebound", 0)
	s.bump_limit_velocity = params.get_num(sec, "bump limit velocity", s.bump_limit_velocity)
	s.rebound_limit_velocity = params.get_num(sec, "rebound limit velocity", s.rebound_limit_velocity)
	return s
}

@(private)
read_brake :: proc(root: ^params.Node, section: string) -> Brake_Params {
	sec := params.get_section(root, section)
	b := Brake_Params{disk_diameter = 0.2, piston_area = 0.002, mu = 0.30, inertia = 0.13}
	if sec == nil {
		return b
	}
	b.disk_diameter = params.get_num(sec, "disk diameter", b.disk_diameter)
	b.piston_area = params.get_num(sec, "piston area", b.piston_area)
	b.mu = params.get_num(sec, "mu", b.mu)
	b.inertia = params.get_num(sec, "inertia", b.inertia)
	b.enable_abs = params.get_bool(sec, "enable abs", false)
	return b
}

@(private)
read_wing :: proc(root: ^params.Node, section: string) -> Wing_Params {
	return Wing_Params{
		xpos  = params.get_num(root, strings.concatenate({section, "/xpos"}, context.temp_allocator), 0),
		zpos  = params.get_num(root, strings.concatenate({section, "/zpos"}, context.temp_allocator), 0),
		area  = params.get_num(root, strings.concatenate({section, "/area"}, context.temp_allocator), 0),
		angle = params.get_num(root, strings.concatenate({section, "/angle"}, context.temp_allocator), 0),
	}
}

@(private)
itoa :: proc(i: int) -> string {
	if i == 0 {
		return "0"
	}
	buf: [20]u8
	n := i
	pos := len(buf)
	for n > 0 {
		pos -= 1
		buf[pos] = u8('0' + n % 10)
		n /= 10
	}
	return strings.clone(string(buf[pos:]), context.temp_allocator)
}
