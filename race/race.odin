// Race glue: binds sim physics to a real track (surface + barrier
// queries) and provides a deterministic pure-pursuit test driver used
// for golden-file regression (not an AI opponent; AI is cut).
package race

import "core:math"
import "../sim"
import "../track"

Track_Binding :: struct {
	tr: ^track.Track,
	last_s: f64,
}

surface_query :: proc(userdata: rawptr, x, y: f64) -> sim.Surface_Info {
	b := (^Track_Binding)(userdata)
	if x != x || y != y { // NaN guard: physics diverged
		return sim.Surface_Info{z = 0, k_friction = 1.2, k_roll_res = 0.01, k_rebound = 0.1, k_damage = 1, normal = {0, 0, 1}}
	}
	q := track.query(b.tr, x, y, b.last_s)
	if q.segment_index < 0 {
		return sim.Surface_Info{z = 0, k_friction = 0.8, k_roll_res = 0.05, k_rebound = 0.1, k_damage = 1, normal = {0, 0, 1}}
	}
	b.last_s = q.s
	seg := &b.tr.segments[q.segment_index]
	surf := track.surface(b.tr, q.surface_name)
	// Road plane z(s, lat) = z0(s) + tan(b)*lat has gradient slope along
	// forward F=(cos h, sin h, 0) and tan(b) along left L=(-sin h, cos h, 0).
	// Surface normal is perpendicular to both tangents F+slope*up and
	// L+tan(b)*up (upward orientation), i.e. up - slope*F - tan(b)*L.
	slope := q.slope
	tan_b := math.tan(q.banking)
	ch, sh := math.cos(q.heading), math.sin(q.heading)
	nx := -slope * ch + tan_b * sh
	ny := -slope * sh - tan_b * ch
	nz := 1.0
	nlen := math.sqrt(nx * nx + ny * ny + nz * nz)
	info := sim.Surface_Info {
		z = q.z,
		k_friction = surf.friction,
		k_roll_res = surf.rolling_resistance,
		k_rebound = surf.rebound,
		k_damage = surf.damage,
		normal = {nx / nlen, ny / nlen, nz / nlen},
	}
	// Barrier plane at the outer edge of side strip on the nearer side.
	hw := b.tr.width / 2
	lat := q.lateral
	if lat >= 0 {
		edge := hw + seg.left_border.width + seg.left_side.width
		n := track.left_normal(q.heading)
		info.has_barrier = true
		info.barrier_normal = {-n.x, -n.y}
		info.barrier_dist = edge - lat
		bs := track.surface(b.tr, seg.left_barrier.surface_name)
		info.barrier_k_friction = bs.friction
		info.barrier_k_rebound = bs.rebound
		info.barrier_k_damage = bs.damage
	} else {
		edge := hw + seg.right_border.width + seg.right_side.width
		n := track.left_normal(q.heading)
		info.has_barrier = true
		info.barrier_normal = {n.x, n.y}
		info.barrier_dist = edge + lat
		bs := track.surface(b.tr, seg.right_barrier.surface_name)
		info.barrier_k_friction = bs.friction
		info.barrier_k_rebound = bs.rebound
		info.barrier_k_damage = bs.damage
	}
	return info
}

bind :: proc(b: ^Track_Binding, car: ^sim.Car) {
	car.surface = sim.Track_Surface{query = surface_query, userdata = b}
}

// Driving-logic tuning (hot reload / game package). Zero fields mean the
// neutral value 1.0 so existing callers stay bit-identical (golden hash).
Driver_Tuning :: struct {
	target_speed_scale: f32,
	steer_gain:         f32,
	throttle_gain:      f32,
}

// Deterministic test driver: pure pursuit on the centreline with a
// curvature-based target speed. Same inputs -> same lap, bit for bit
// on the same build; used for golden regression.
Test_Driver :: struct {
	gear: int,
	last_s: f64, // spatial query hint (perf; result identical near car)
	hint_ok: bool,
	stuck_time: f64,
	reverse_until: f64,
	tuning: Driver_Tuning,
}

RPM :: math.PI / 30

driver_control :: proc(d: ^Test_Driver, tr: ^track.Track, car: ^sim.Car) -> sim.Control {
	q := track.query(tr, car.st.pos.x, car.st.pos.y, d.hint_ok ? d.last_s : -1)
	d.last_s = q.s
	d.hint_ok = true
	speed := math.sqrt(car.st.vel_local.x*car.st.vel_local.x + car.st.vel_local.y*car.st.vel_local.y)
	look := clamp(speed * 0.85, 7, 48)
	target := track.point_at(tr, q.s + look, 0)
	dx := target.pos.x - car.st.pos.x
	dy := target.pos.y - car.st.pos.y
	desired := math.atan2(dy, dx)
	err := sim.norm_pi_pi(desired - car.st.yaw)
	steer_gain := f64(d.tuning.steer_gain)
	if steer_gain <= 0 { steer_gain = 1.0 }
	steer := clamp(err * 1.8 * steer_gain, -1, 1)

	// Target speed: scan upcoming curvature, brake-distance aware.
	target_speed := 80.0
	for d := 0.0; d < 220; d += 8 {
		p := track.point_at(tr, q.s + d, 0)
		seg := &tr.segments[p.segment_index]
		if seg.radius > 0 {
			r := min(seg.radius, seg.end_radius)
			v := math.sqrt(14.5 * r)
			allowed := math.sqrt(v*v + 2 * 10.0 * d)
			target_speed = min(target_speed, allowed)
		}
	}
	target_speed = clamp(target_speed, 14, 80)
	speed_scale := f64(d.tuning.target_speed_scale)
	if speed_scale <= 0 { speed_scale = 1.0 }
	target_speed *= speed_scale
	// Stuck recovery: reverse out for 1.5s with opposite lock.
	if speed < 1.5 && car.st.time > 5 {
		d.stuck_time += sim.DT_500HZ
	} else {
		d.stuck_time = 0
	}
	if d.stuck_time > 1.0 {
		d.reverse_until = car.st.time + 1.5
		d.stuck_time = 0
		d.gear = 1
	}
	if car.st.time < d.reverse_until {
		return sim.Control{steer = -steer, throttle = 0.7, gear = -1}
	}
	ctrl := sim.Control{steer = steer, gear = d.gear}
	if speed < target_speed {
		ctrl.throttle = clamp((target_speed - speed) / 6 + 0.35, 0, 1)
	} else {
		ctrl.brake = clamp((speed - target_speed) / 8, 0, 1)
		ctrl.throttle = 0
	}
	throttle_gain := f64(d.tuning.throttle_gain)
	if throttle_gain <= 0 { throttle_gain = 1.0 }
	ctrl.throttle = clamp(ctrl.throttle * throttle_gain, 0, 1)
	// Automatic gearbox. Thresholds are the Cavallo-tuned values, scaled
	// down for lower-revving cars (36GP etc.) and capped by the car's
	// actual gear count; for the Cavallo this is bit-identical to the
	// original constants, so the golden lap hash is unchanged.
	limiter_rpm := car.params.engine.revs_limiter / RPM
	up_rpm := limiter_rpm == 8500 ? 8300.0 : limiter_rpm * (8300.0 / 8500.0)
	down_rpm := limiter_rpm == 8500 ? 3800.0 : limiter_rpm * (3800.0 / 8500.0)
	gear_cap := min(6, car.st.trans.gear_max)
	if car.st.engine.rads > up_rpm * RPM && d.gear < gear_cap && car.st.trans.gear == d.gear {
		d.gear += 1
	} else if car.st.engine.rads < down_rpm * RPM && d.gear > 1 && car.st.trans.gear == d.gear {
		d.gear -= 1
	}
	ctrl.gear = d.gear
	return ctrl
}

// Lap timing by s-coordinate wrap.
Lap_Timer :: struct {
	prev_s:     f64,
	lap:        int,
	lap_start:  f64,
	last_lap:   f64,
	best_lap:   f64,
	started:    bool,
}

lap_update :: proc(lt: ^Lap_Timer, s, total_length, time: f64) {
	if !lt.started {
		lt.prev_s = s
		lt.lap_start = time
		lt.started = true
		return
	}
	if lt.prev_s > total_length * 0.8 && s < total_length * 0.2 {
		lt.last_lap = time - lt.lap_start
		if lt.best_lap == 0 || lt.last_lap < lt.best_lap { lt.best_lap = lt.last_lap }
		lt.lap += 1
		lt.lap_start = time
	}
	lt.prev_s = s
}
