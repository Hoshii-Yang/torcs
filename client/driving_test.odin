package main

import "core:math"
import "core:testing"
import "../sim"

@(test)
test_camera_cycle_and_flags :: proc(t: ^testing.T) {
	cfg: Client_Config
	camera_set_mode(&cfg, .Close)
	testing.expect(t, cfg.camera_mode == .Close && cfg.camera_close && !cfg.topdown, "initial close")

	expected := [5]Camera_Mode{.Far, .Hood, .Bumper, .Topdown, .Close}
	for want in expected {
		got := camera_cycle(&cfg)
		testing.expect(t, got == want && cfg.camera_mode == want, "cycle order")
		testing.expect(t, cfg.topdown == (want == .Topdown), "topdown flag sync")
		testing.expect(t, cfg.camera_close == (want == .Close), "camera_close flag sync")
	}
}

@(test)
test_chase_cam_wrap_clamp_and_fov :: proc(t: ^testing.T) {
	cam: Chase_Cam
	rst: sim.Car_State
	rst.yaw = math.PI - 0.05
	chase_cam_update(&cam, &rst, 0.016, false)
	testing.expect(t, cam.initialized && math.abs(cam.yaw - f32(rst.yaw)) < 1e-4, "first frame snaps")
	testing.expect(t, math.abs(cam.fov - 60) < 1e-4, "initial fov")

	// Crossing +pi -> -pi must wrap cleanly instead of spinning 360 deg.
	rst.yaw = -math.PI + 0.05
	rst.vel_local.x = 50
	rst.vel_global = {-50, 0, 0}
	chase_cam_update(&cam, &rst, 0.05, false)
	diff := math.abs(angle_diff(cam.yaw, f32(rst.yaw)))
	testing.expect(t, diff <= math.to_radians(f32(22)) + 1e-4, "yaw lag clamped to 22 deg")
	testing.expect(t, cam.fov > 60 && cam.fov <= 68, "fov scales up with speed")
}

@(test)
test_skid_wheel_intensity_gates :: proc(t: ^testing.T) {
	w: sim.Wheel_State
	w.forces.z = 3000
	w.sx = 0.6
	// Below 2 m/s -> zero
	testing.expect(t, skid_wheel_intensity(&w, 1.0) == 0, "low speed gate")
	// Airborne (SUSP_EXT) -> zero
	w.state = sim.SUSP_EXT
	testing.expect(t, skid_wheel_intensity(&w, 20.0) == 0, "airborne gate")
	// On ground with high slip -> positive, clamped <= 1
	w.state = 0
	inten := skid_wheel_intensity(&w, 20.0)
	testing.expect(t, inten > 0.5 && inten <= 1.0, "ground slip intensity")
}

@(test)
test_kbd_steer_speed_attenuation :: proc(t: ^testing.T) {
	// Low speed reaches full lock 1.0
	cur: f64 = 0
	for _ in 0 ..< 30 {
		cur = kbd_steer_step(1.0, 5.0, 0.02, cur)
	}
	testing.expect(t, math.abs(cur - 1.0) < 1e-6, "low speed full lock")

	// High speed (80 m/s) clamps authority to 0.35
	hi: f64 = 0
	for _ in 0 ..< 30 {
		hi = kbd_steer_step(1.0, 80.0, 0.02, hi)
	}
	testing.expect(t, math.abs(hi - 0.35) < 1e-6, "high speed authority clamp")

	// Releasing key ramps back toward 0
	after := kbd_steer_step(0.0, 5.0, 0.05, 1.0)
	testing.expect(t, after < 1.0 && after >= 0.0, "release centers smoothly")
}
