package main

// Phase 11: physics on its own thread. The main thread posts an exact
// number of 500 Hz steps per frame (from its accumulator) plus the
// current manual control template; the physics thread executes them
// (autopilot driver included) and publishes a Car_State snapshot.
// Rendering reads the snapshot, never the live car. Step sequence is
// identical to the single-thread path, so determinism/golden hash are
// unaffected; bench mode waits for the snapshot to catch up.

import "core:sync"
import "core:thread"
import "../race"
import "../sim"
import "../track"

Phys_Snapshot :: struct {
	st:       sim.Car_State,
	lt:       race.Lap_Timer,
	gear:     int,
	ctrl:     sim.Control, // last executed (dashboard)
	steps:    i64, // total steps executed
	last_s:          f64,
	frame_collision: int, // OR of st.collision across substeps (latched until read)
	max_susp_v:      f64, // peak |w.susp.v| across substeps (latched until read)
	reset_seq:       u32, // mirrors sess.reset_seq so main thread resets cam/skids safely
}

Phys_Thread :: struct {
	sess:      ^Session,
	th:        ^thread.Thread,
	mu:        sync.Mutex,
	cond:      sync.Cond,      // work available / snapshot updated
	pending:   int,            // steps owed
	posted:    i64,            // total steps posted
	autopilot: bool,
	auto_gear: bool,
	ctrl:      sim.Control,    // manual template (gear overridden)
	tuning:    race.Driver_Tuning, // hot-reload driver tuning snapshot
	gear_delta: int,
	reset_req: bool,
	stop:      bool,
	snap:      Phys_Snapshot,
}

phys_thread_start :: proc(pt: ^Phys_Thread, sess: ^Session) {
	pt.sess = sess
	pt.stop = false
	pt.pending = 0
	pt.posted = 0
	pt.snap = Phys_Snapshot{st = sess.car.st, lt = sess.lt, gear = sess.gear,
		last_s = sess.binding.last_s, reset_seq = sess.reset_seq}
	pt.th = thread.create_and_start_with_data(pt, proc(data: rawptr) {
		phys_thread_loop((^Phys_Thread)(data))
	})
}

phys_thread_stop :: proc(pt: ^Phys_Thread) {
	if pt.th == nil { return }
	sync.mutex_lock(&pt.mu)
	pt.stop = true
	sync.cond_signal(&pt.cond)
	sync.mutex_unlock(&pt.mu)
	thread.join(pt.th)
	thread.destroy(pt.th)
	pt.th = nil
}

// Post n steps with the current input template. Returns total posted.
phys_thread_post :: proc(pt: ^Phys_Thread, n: int, autopilot: bool,
	ctrl: sim.Control) -> i64 {
	sync.mutex_lock(&pt.mu)
	pt.pending += n
	pt.posted += i64(n)
	pt.autopilot = autopilot
	pt.auto_gear = pt.sess.auto_gear
	pt.ctrl = ctrl
	total := pt.posted
	sync.cond_signal(&pt.cond)
	sync.mutex_unlock(&pt.mu)
	return total
}

phys_thread_snapshot :: proc(pt: ^Phys_Thread, wait_steps: i64 = -1) -> Phys_Snapshot {
	sync.mutex_lock(&pt.mu)
	for wait_steps >= 0 && pt.snap.steps < wait_steps && !pt.stop {
		sync.cond_wait(&pt.cond, &pt.mu)
	}
	snap := pt.snap
	pt.snap.frame_collision = 0
	pt.snap.max_susp_v = 0
	sync.mutex_unlock(&pt.mu)
	return snap
}

// Thread-safe tuning update: the main thread (hot reload) writes this
// snapshot under the mutex; the loop copies it before each step batch.
phys_thread_set_tuning :: proc(pt: ^Phys_Thread, tuning: race.Driver_Tuning) {
	sync.mutex_lock(&pt.mu)
	pt.tuning = tuning
	sync.mutex_unlock(&pt.mu)
}

phys_thread_request :: proc(pt: ^Phys_Thread, gear_delta: int, reset: bool) {
	sync.mutex_lock(&pt.mu)
	pt.gear_delta += gear_delta
	if reset { pt.reset_req = true }
	sync.cond_signal(&pt.cond)
	sync.mutex_unlock(&pt.mu)
}

phys_thread_loop :: proc(pt: ^Phys_Thread) {
	sess := pt.sess
	for {
		sync.mutex_lock(&pt.mu)
		for pt.pending == 0 && !pt.reset_req && pt.gear_delta == 0 && !pt.stop {
			sync.cond_wait(&pt.cond, &pt.mu)
		}
		if pt.stop {
			sync.mutex_unlock(&pt.mu)
			return
		}
		n := pt.pending
		pt.pending = 0
		autopilot := pt.autopilot
		auto_gear := pt.auto_gear
		ctrl_tmpl := pt.ctrl
		tuning := pt.tuning
		gear_changed := pt.gear_delta != 0
		if gear_changed {
			session_shift_gear(sess, pt.gear_delta)
			pt.gear_delta = 0
		}
		reset := pt.reset_req
		pt.reset_req = false
		sync.mutex_unlock(&pt.mu)

		if reset {
			session_reset(sess)
		}
		sess.driver.tuning = tuning
		batch_col := 0
		batch_susp_v: f64 = 0
		for _ in 0 ..< n {
			ctrl: sim.Control
			if autopilot {
				ctrl = race.driver_control(&sess.driver, sess.tr, &sess.car)
			} else {
				ctrl = player_gear_step(sess, ctrl_tmpl, auto_gear)
			}
			if sess.launch < 100 { ctrl.throttle = 0; ctrl.clutch = 1 }
			else if sess.launch < 600 { ctrl.clutch = 1 - f64(sess.launch - 100) / 500 }
			sess.launch += 1
			sess.last_ctrl = ctrl
			sim.step(&sess.car, ctrl, sim.DT_500HZ)
			batch_col |= sess.car.st.collision
			for w in sess.car.st.wheels {
				sv := abs(w.susp.v)
				if sv > batch_susp_v { batch_susp_v = sv }
			}
		}
		if n > 0 || reset || gear_changed {
			if n > 0 || reset {
				q := track.query(sess.tr, sess.car.st.pos.x, sess.car.st.pos.y,
					sess.binding.last_s)
				if n > 0 {
					race.lap_update(&sess.lt, q.s, sess.tr.total_length,
						sess.car.st.time)
				}
			}
			sync.mutex_lock(&pt.mu)
			pt.snap.st = sess.car.st
			pt.snap.lt = sess.lt
			pt.snap.gear = sess.gear
			pt.snap.ctrl = sess.last_ctrl
			pt.snap.steps += i64(n)
			pt.snap.last_s = sess.binding.last_s
			pt.snap.reset_seq = sess.reset_seq
			if reset {
				pt.snap.frame_collision = 0
				pt.snap.max_susp_v = 0
			} else {
				pt.snap.frame_collision |= batch_col
				if batch_susp_v > pt.snap.max_susp_v { pt.snap.max_susp_v = batch_susp_v }
			}
			sync.cond_signal(&pt.cond)
			sync.mutex_unlock(&pt.mu)
		}
	}
}
