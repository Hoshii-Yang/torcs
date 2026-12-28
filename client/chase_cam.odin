package main

// Chase camera with velocity-blended yaw lag, speed-scaled FOV, and
// acceleration longitudinal kick so the car visibly turns into corners,
// shows slip angle, and exposes front-wheel steering instead of staying
// rigidly pinned to screen centre. Also defines the camera mode cycle
// shared by keyboard (C) and gamepad (Y/Triangle).

import "core:math"
import "../sim"

Camera_Mode :: enum {
	Close,
	Far,
	Hood,
	Bumper,
	Topdown,
}

camera_mode_name :: proc(m: Camera_Mode) -> string {
	switch m {
	case .Close:   return "close"
	case .Far:     return "far"
	case .Hood:    return "hood"
	case .Bumper:  return "bumper"
	case .Topdown: return "topdown"
	}
	return "close"
}

camera_set_mode :: proc(cfg: ^Client_Config, m: Camera_Mode) {
	cfg.camera_mode = m
	cfg.topdown = m == .Topdown
	cfg.camera_close = m == .Close
}

camera_cycle :: proc(cfg: ^Client_Config) -> Camera_Mode {
	next: Camera_Mode
	switch cfg.camera_mode {
	case .Close:   next = .Far
	case .Far:     next = .Hood
	case .Hood:    next = .Bumper
	case .Bumper:  next = .Topdown
	case .Topdown: next = .Close
	}
	camera_set_mode(cfg, next)
	return next
}

Chase_Cam :: struct {
	initialized: bool,
	yaw:         f32, // smoothed chase heading (rad)
	fov:         f32, // smoothed vertical FOV (deg)
	accel_off:   f32, // longitudinal offset m (+ = pull back on accel)
}

chase_cam_reset :: proc(cam: ^Chase_Cam) {
	cam^ = {}
}

angle_wrap :: proc(a: f32) -> f32 {
	a := a
	for a > math.PI { a -= 2 * math.PI }
	for a < -math.PI { a += 2 * math.PI }
	return a
}

angle_diff :: proc(target, current: f32) -> f32 {
	return angle_wrap(target - current)
}

chase_cam_update :: proc(cam: ^Chase_Cam, rst: ^sim.Car_State, dt: f32, paused: bool) {
	car_yaw := f32(rst.yaw)
	if !cam.initialized {
		cam.yaw = car_yaw
		cam.fov = 60
		cam.accel_off = 0
		cam.initialized = true
		return
	}
	if paused || dt <= 0 { return }
	dt_c := min(dt, 0.1)

	vx, vy := f32(rst.vel_global.x), f32(rst.vel_global.y)
	speed := math.sqrt(vx * vx + vy * vy)

	// Blend camera target between car heading and velocity vector when
	// moving forward so slip angle and corner entry become visible.
	target_yaw := car_yaw
	if rst.vel_local.x > 2.0 && speed > 3.0 {
		vel_yaw := math.atan2(vy, vx)
		blend := clamp((speed - 3.0) / 12.0, 0, 1) * 0.65
		target_yaw = angle_wrap(car_yaw + angle_diff(vel_yaw, car_yaw) * blend)
	}

	// Exponential spring follow, clamped so heavy slides never lose the road.
	alpha_yaw := 1.0 - math.exp(-6.5 * dt_c)
	cam.yaw = angle_wrap(cam.yaw + angle_diff(target_yaw, cam.yaw) * alpha_yaw)
	max_lag := math.to_radians(f32(22))
	lag := angle_diff(cam.yaw, car_yaw)
	if math.abs(lag) > max_lag {
		cam.yaw = angle_wrap(car_yaw + clamp(lag, -max_lag, max_lag))
	}

	// Speed-scaled FOV: 60 deg at rest -> 68 deg at 270 km/h (75 m/s).
	target_fov := 60.0 + clamp(speed / 75.0, 0, 1) * 8.0
	cam.fov += (target_fov - cam.fov) * (1.0 - math.exp(-5.0 * dt_c))

	// Longitudinal kick from local forward acceleration.
	target_off := clamp(f32(rst.acc_local.x) * 0.03, -0.35, 0.45)
	cam.accel_off += (target_off - cam.accel_off) * (1.0 - math.exp(-6.0 * dt_c))
}
