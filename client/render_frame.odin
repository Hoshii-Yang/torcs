// Per-frame 4-stage rendering pipeline (shadow, sky, main/opaque+car+blend,
// HUD/menu overlay) and RHI screenshot capture.
package main

import "core:fmt"
import "core:math"
import "core:os"
import "../content"
import "../race"
import "../rhi"
import "../sim"
import "../track"

Render_Params :: struct {
	win_w:          int,
	win_h:          int,
	topdown:        bool,
	camera_mode:    Camera_Mode,
	use_scene:      bool,
	scene_both:     bool,
	paused:         bool,
	show_menu:      bool,
	pause_open:     bool,
	pause_cursor:   int,
	sel_track:      int,
	sel_car:        int,
	menu:           ^Menu_State,
	cfg:            ^Client_Config,
	audio_throttle: f64,
	fps:            f64, // alpha 1.0.2 dashboard
	delta:          f64,
	delta_valid:    bool,
	screenshot:     string,
	record_dir:     string,
	take_shot:      bool,
	touch:          ^Touch_State, // alpha 1.0.3 virtual buttons
	touch_active:   bool, // alpha 1.0.4 resolved off/on/auto
	frame:          int, // diag: first-frame substep logging
	dt:             f32, // frame delta seconds for chase camera smoothing
}

render_frame :: proc(rend: ^Renderer, sess: ^Session, cat: ^content.Catalog,
	lighting: ^Lighting, rst: ^sim.Car_State, rlt: ^race.Lap_Timer,
	rlast_s: f64, rp: Render_Params, timings: ^Frame_Timings) {
	dev := &rend.dev
	dev.set_viewport(dev, rp.win_w, rp.win_h)
	// Alpha 1.0.3 render scale: 3D into scaled RT, UI native.
	if dev.set_render_scale != nil {
		dev.set_render_scale(dev, lighting.render_scale)
	} else if lighting.render_scale < 0.999 {
		@(static) warned: bool
		if !warned {
			warned = true
			fmt.eprintf("[client] render_scale %.2f unsupported on %s backend, rendering native\n",
				lighting.render_scale, rhi.backend_name(rend.backend))
		}
	}
	clear := lighting.enabled ? lighting.fog_color : [3]f32{0.45, 0.65, 0.85}
	if rp.frame < 2 { diag_log("render: begin_frame win=%dx%d scale=%.2f", rp.win_w, rp.win_h, lighting.render_scale) }
	dev.begin_frame(dev, clear.x, clear.y, clear.z, 1)
	if rp.frame < 2 { diag_log("render: begin_frame ok, uniforms+shadow") }

	cam_mode := rp.camera_mode
	if rp.topdown { cam_mode = .Topdown }
	car_pos := [3]f32{f32(rst.pos.x), f32(rst.pos.y), f32(rst.pos.z)}
	model := mat_car_model(car_pos, f32(rst.yaw),
		f32(rst.pitch) * lighting.car_attitude,
		f32(rst.roll) * lighting.car_attitude, f32(rst.stat_gc.z))
	xform_pt :: proc(m: Mat4, p: [3]f32) -> [3]f32 {
		return {
			m[0]*p.x + m[4]*p.y + m[8]*p.z + m[12],
			m[1]*p.x + m[5]*p.y + m[9]*p.z + m[13],
			m[2]*p.x + m[6]*p.y + m[10]*p.z + m[14],
		}
	}
	view: Mat4
	eye: [3]f32
	fov_deg: f32 = 60
	switch cam_mode {
	case .Topdown:
		eye = {sess.bounds_cx, sess.bounds_cy, sess.bounds_span * 0.75}
		view = mat_look_at(eye, {sess.bounds_cx, sess.bounds_cy, 0}, {0, 1, 0})
	case .Hood:
		chase_cam_update(&sess.cam, rst, rp.dt, rp.paused || rp.show_menu)
		fov_deg = sess.cam.fov + 4.0
		eye = xform_pt(model, {sess.car_len * 0.08, 0, sess.car_hgt * 0.90})
		tgt := xform_pt(model, {sess.car_len * 0.08 + 20.0, 0, sess.car_hgt * 0.78})
		view = mat_look_at(eye, tgt, {0, 0, 1})
	case .Bumper:
		chase_cam_update(&sess.cam, rst, rp.dt, rp.paused || rp.show_menu)
		fov_deg = sess.cam.fov + 6.0
		eye = xform_pt(model, {sess.car_len * 0.52, 0, 0.52})
		tgt := xform_pt(model, {sess.car_len * 0.52 + 20.0, 0, 0.48})
		view = mat_look_at(eye, tgt, {0, 0, 1})
	case .Close, .Far:
		chase_cam_update(&sess.cam, rst, rp.dt, rp.paused || rp.show_menu)
		fov_deg = sess.cam.fov
		h := sess.cam.yaw
		car_yaw := f32(rst.yaw)
		// Aim slightly toward the car nose into corners so the apex stays
		// framed while the lagging camera reveals body yaw & front wheels.
		tgt_h := angle_wrap(h + angle_diff(car_yaw, h) * 0.35)
		is_close := cam_mode == .Close
		back: f32 = (is_close ? lighting.camera_back : 8.5) + sess.cam.accel_off
		eye_h: f32 = is_close ? lighting.camera_height : 3.2
		ahead: f32 = is_close ? lighting.camera_ahead : 11
		eye = {car_pos.x - math.cos(h)*back, car_pos.y - math.sin(h)*back, car_pos.z + eye_h}
		tgt := [3]f32{car_pos.x + math.cos(tgt_h)*ahead, car_pos.y + math.sin(tgt_h)*ahead, car_pos.z + 1}
		view = mat_look_at(eye, tgt, {0, 0, 1})
	}
	proj := mat_perspective(math.to_radians(fov_deg), f32(rp.win_w)/f32(max(rp.win_h, 1)), 0.1, 6000)
	vp := mat_mul(proj, view)
	draw_scene := rp.use_scene && sess.scene_ok
	lit := lighting.enabled
	shadows_on := lit && sess.shadow_tex.id != 0
	// Body/wheel model origin: sim pos is the GC, but the ACC model
	// and wheel rel_pos live in model coords whose origin sits
	// stat_gc.z below the GC (original TORCS/SD placement). Drawing
	// the model at car_pos lifted the body by stat_gc.z and pushed
	// the wheels off the suspension; model_pos restores alignment.
	model_pos := [3]f32{car_pos.x, car_pos.y, car_pos.z - f32(rst.stat_gc.z)}
	light_vp := shadow_light_vp(lighting, car_pos, f32(rst.yaw))
	far_on := shadows_on && sess.shadow_far_tex.id != 0
	light_vp_far := shadow_far_light_vp(lighting, car_pos, f32(rst.yaw))
	fu := lighting_frame_uniforms(lighting, light_vp, eye, shadows_on,
		light_vp_far, far_on ? sess.shadow_far_tex.width : 0)
	dev.set_frame_uniforms(dev, &fu)
	if shadows_on {
		dev.set_shadow_texture(dev, &sess.shadow_tex)
	} else {
		dev.set_shadow_texture(dev, nil)
	}
	if dev.set_shadow_far_texture != nil {
		dev.set_shadow_far_texture(dev, far_on ? &sess.shadow_far_tex : nil)
	}
	if dev.set_env_texture != nil {
		dev.set_env_texture(dev,
			sess.env_tex.id != 0 ? &sess.env_tex : nil)
	}
	sess.stat_draws = 0
	sess.stat_tris = 0
	sess.stat_shadow_draws = 0
	sess.stat_dyn_draws = 0

	if shadows_on {
		draw_shadow_cascade(rend, sess, light_vp, &sess.shadow_tex,
			car_pos, draw_scene, 58)
		if far_on {
			draw_shadow_cascade(rend, sess, light_vp_far,
				&sess.shadow_far_tex, car_pos, draw_scene, 240)
		}
	}
	timings.t_shadow1 = perf_now()
	dyn_ready := false
	if lighting.dyn_refl && lit {
		center := [3]f32{model_pos.x, model_pos.y, model_pos.z + 0.5}
		dyn_ready = dynenv_update(rend, sess, lighting, &fu, center, draw_scene, lit,
			rp.paused || rp.show_menu)
	}
	if dyn_ready && dev.set_env_texture != nil {
		dev.set_env_texture(dev, &sess.dynenv.equirect)
	}
	if rp.frame < 2 { diag_log("render: shadow done, begin_main_pass") }
	dev.begin_main_pass(dev)
	if rp.frame < 2 { diag_log("render: main pass, sky+scene") }

	if lit {
		// Sky dome: rotation-only view, far plane, no depth write.
		sky_view := view
		sky_view[12] = 0; sky_view[13] = 0; sky_view[14] = 0
		sky_mvp := mat_mul(proj, sky_view)
		dev.set_uniform_mat4(dev, rend.sky_prog, "u_mvp", &sky_mvp)
		dev.set_uniform_vec4(dev, rend.sky_prog, "u_model_pos_yaw", {})
		// Preset skies (dusk/morning/noon) use the gradient so the
		// panorama's baked daytime does not fight the sun.
		use_pano := sess.sky_tex.id != 0 && lighting.preset == "" && lighting.weather != "overcast"
		set_material(dev, rend.sky_prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
			DEFAULT_MAT_SPEC, 1, rhi.draw_flags(use_pano, false, false))
		dev.draw(dev, &rend.pipe_sky, sess.sky_mesh.vbuf, sess.sky_mesh.ibuf,
			sess.sky_mesh.index_count, use_pano ? &sess.sky_tex : nil)
	}

	dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &vp)
	dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw", {})
	if draw_scene {
		planes := frustum_planes(vp)
		collect_visible(sess.scene_chunks, planes, eye, false, false, &sess.vis_keys)
		for vk in sess.vis_keys {
			chunk := &sess.scene_chunks[vk.idx]
			p := chunk.double_side ? &rend.pipe : &rend.pipe_cull
			set_material(dev, rend.prog, chunk.mat_amb, chunk.mat_emis,
				chunk.mat_spec, chunk.mat_shi,
				rhi.draw_flags(chunk.tex >= 0, chunk.alpha_test, lit) + chunk.kind_flag,
				scene_reflectivity(chunk.mat_spec, false))
			tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
			grp := &sess.scene_groups[chunk.group]
			dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
				chunk.index_offset, chunk.index_count, tex)
			sess.stat_draws += 1
			sess.stat_tris += chunk.tris
		}
	}
	if !draw_scene || rp.scene_both {
		for part, i in sess.track_parts {
			kind: f32 = i == 0 ? rhi.FLAG_ASPHALT : i == 2 ? rhi.FLAG_GRASS : rhi.FLAG_CURB
			set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
				DEFAULT_MAT_SPEC, 30,
				rhi.draw_flags(sess.track_tex[i].id != 0, false, lit) + kind,
				0.06)
			dev.draw(dev, &rend.pipe, part.mesh.vbuf, part.mesh.ibuf, part.mesh.index_count, &sess.track_tex[i])
		}
	}
	// Phase 17 double-layer blob contact shadow (1214 stage 2.1).
	// 0.1.1_74: the car no longer casts into CSM (its true shadow
	// stretched metres past the body); like GT4 the car shadow is
	// this dark block tight under the body, all times of day.
	skid_intensity: f32 = 0
	if !rp.paused && !rp.show_menu {
		skid_intensity = skidmarks_update(&sess.skids, rst, &sess.params)
	}
	skidmarks_draw(&sess.skids, rend, vp)
	if cam_mode != .Bumper {
	if lit && lighting.blob_shadow {
		draw_blob_shadow(rend, sess, lighting, vp, model_pos, f32(rst.yaw))
	}
	mvp := mat_mul(vp, model)
	dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &mvp)
	dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
		{model_pos.x, model_pos.y, model_pos.z, f32(rst.yaw)})
	set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
		DEFAULT_MAT_SPEC, 60,
		rhi.draw_flags(sess.car_tex.id != 0, false, lit) + rhi.FLAG_CAR,
		0.9) // car paint clearcoat (GT-style env reflection)
	dev.draw(dev, &rend.pipe, sess.car_mesh.vbuf, sess.car_mesh.ibuf, sess.car_mesh.index_count, &sess.car_tex)
	if sess.has_wheels {
		// 0.2.3_81 separate 3D wheels: position/steer/spin from
		// sim wheel state, unit model scaled to diameter x width.
		// Original transform order: local = T(rel_pos) *
		// RotZ(rel_yaw) * RotX(camber), then RotY(rel_pitch) spin,
		// right-side RotZ(pi) flip (hubcap outward), unit scale.
		// rel_pos is in model coords, so it hangs off `model`
		// (origin model_pos), not off the GC.
		cy, sy := math.cos(f32(rst.yaw)), math.sin(f32(rst.yaw))
		for w, i in rst.wheels {
			front := i < 2
			mi := front ? 0 : 1
			d := f32(w.radius * 2)
			tw := f32(sess.params.wheels[i].tire_width)
			scale := mat_identity()
			scale[0] = d; scale[5] = tw; scale[10] = d
			spin := mat_identity() // RotY(rel_pitch)
			cs, sn := math.cos(f32(w.rel_pitch)), math.sin(f32(w.rel_pitch))
			spin[0] = cs; spin[2] = -sn; spin[8] = sn; spin[10] = cs
			flip := mat_identity()
			if i == sim.FRNT_RGT || i == sim.REAR_RGT {
				flip[0] = -1; flip[5] = -1 // RotZ(pi): hubcap outward
			}
			camber := mat_identity() // RotX(w.camber), column-major
			cc, sc := math.cos(f32(w.camber)), math.sin(f32(w.camber))
			camber[5] = cc; camber[6] = sc; camber[9] = -sc; camber[10] = cc
			local := mat_mul(
				mat_translate_rotz(f32(w.rel_pos.x), f32(w.rel_pos.y),
					f32(w.rel_pos.z), f32(w.rel_yaw)),
				camber)
			wm := mat_mul(model, mat_mul(local,
				mat_mul(spin, mat_mul(flip, scale))))
			wt := &sess.wheel_tex[mi]
			set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
				DEFAULT_MAT_SPEC, 30,
				rhi.draw_flags(wt.id != 0, false, lit), 0.15)
			wmvp := mat_mul(vp, wm)
			dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &wmvp)
			// World-pos reconstruction in the shader only knows
			// rotz(yaw)*local+offset: pass the wheel centre in
			// world coords (approximation; spin/camber/scale of
			// the unit model are not represented there).
			wcx := model_pos.x + cy * f32(w.rel_pos.x) - sy * f32(w.rel_pos.y)
			wcy := model_pos.y + sy * f32(w.rel_pos.x) + cy * f32(w.rel_pos.y)
			dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
				{wcx, wcy, model_pos.z + f32(w.rel_pos.z),
					f32(rst.yaw + w.rel_yaw)})
			dev.draw(dev, &rend.pipe, sess.wheel_mesh[mi].vbuf,
				sess.wheel_mesh[mi].ibuf,
				sess.wheel_mesh[mi].index_count,
				wt.id != 0 ? wt : nil)
		}
		// restore car mvp/uniform for the glass pass below
		dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &mvp)
		dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
			{model_pos.x, model_pos.y, model_pos.z, f32(rst.yaw)})
	}
	if lit {
		// 0.1.1 glass blend pass: same mesh, shader discards
		// non-glass; pipe_blob blends without depth write, after
		// opaque car and before translucent scene batches.
		set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
			DEFAULT_MAT_SPEC, 60,
			rhi.draw_flags(sess.car_tex.id != 0, false, lit) +
				rhi.FLAG_CAR + rhi.FLAG_CAR_GLASS,
			0.9)
		dev.draw(dev, &rend.pipe_blob, sess.car_mesh.vbuf,
			sess.car_mesh.ibuf, sess.car_mesh.index_count, &sess.car_tex)
		draw_taillight_glow(rend, sess, lighting, vp, model_pos, f32(rst.yaw), f32(sess.last_ctrl.brake))
	}
	} // end cam_mode != .Bumper
	if draw_scene {
		// Translucent scene batches last (glass, water).
		dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &vp)
		dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw", {})
		planes := frustum_planes(vp)
		collect_visible(sess.scene_chunks, planes, eye, true, false, &sess.vis_keys)
		for vk in sess.vis_keys {
			chunk := &sess.scene_chunks[vk.idx]
			p := chunk.double_side ? &rend.pipe_blend : &rend.pipe_blend_cull
			set_material(dev, rend.prog, chunk.mat_amb, chunk.mat_emis,
				chunk.mat_spec, chunk.mat_shi,
				rhi.draw_flags(chunk.tex >= 0, false, lit) + chunk.kind_flag,
				scene_reflectivity(chunk.mat_spec, true))
			tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
			grp := &sess.scene_groups[chunk.group]
			dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
				chunk.index_offset, chunk.index_count, tex)
			sess.stat_draws += 1
			sess.stat_tris += chunk.tris
		}
	}

	if rp.frame < 2 { diag_log("render: scene+car done, ui/menu") }
	timings.t_main1 = perf_now()
	// Composite scaled 3D to native FB; everything below (dashboard,
	// touch UI, menu) is native resolution.
	if dev.begin_ui_pass != nil { dev.begin_ui_pass(dev) }
	speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
	cur_lap := rlt.started ? rst.time - rlt.lap_start : 0
	if lighting.dashboard > 0.5 && !rp.show_menu {
		steer_lock := sess.params.steer_lock
		draw_dashboard(dev, &rend.pipe, rend.prog, Dashboard_Data{
			speed_kmh = speed_kmh,
			rpm = rst.engine.rads / race.RPM,
			rpm_redline = rst.engine.revs_limiter / race.RPM,
			gear = rst.trans.gear,
			throttle = sess.last_ctrl.throttle,
			brake = sess.last_ctrl.brake,
			steer_norm = steer_lock > 0 ? rst.steer / steer_lock :
				sess.last_ctrl.steer,
			lap = rlt.lap,
			lap_cur = cur_lap,
			lap_last = rlt.last_lap,
			lap_best = rlt.best_lap,
			delta = rp.delta,
			delta_valid = rp.delta_valid,
			track_name = sess.track_label,
			car_name = sess.car_label,
			fps = rp.fps,
			time = rst.time,
			paused = rp.paused && !rp.show_menu && !rp.pause_open,
			touch_layout = rp.touch_active,
			scale = lighting.dashboard_scale,
			alpha = lighting.dashboard_alpha,
			minimap_pts = sess.minimap_pts,
			minimap_closed = sess.minimap_closed,
			car_map_x = (f32(rst.pos.x) - sess.minimap_cx) * sess.minimap_scale,
			car_map_y = (f32(rst.pos.y) - sess.minimap_cy) * sess.minimap_scale,
			car_yaw = f32(rst.yaw),
		}, rp.win_w, rp.win_h)
	} else if rp.paused && !rp.show_menu && !rp.pause_open {
		draw_hud(dev, &rend.pipe, rend.prog, speed_kmh,
			rst.engine.rads / race.RPM, rst.trans.gear, cur_lap,
			rlt.best_lap, true, rp.win_w, rp.win_h)
	}
	audio_update(&sess.audio, rst.engine.rads / race.RPM, rp.audio_throttle, skid_intensity, rp.dt)
	if rp.touch_active && !rp.show_menu && !rp.pause_open && rp.touch != nil {
		draw_touch_ui(dev, &rend.pipe, rend.prog, rp.touch,
			lighting.touch_scale, lighting.touch_alpha,
			rp.win_w, rp.win_h)
	}
	if rp.show_menu {
		draw_main_menu(dev, &rend.pipe, rend.prog, rp.menu, cat, rp.cfg, rp.win_w, rp.win_h)
	}
	if rp.pause_open {
		draw_pause_menu(dev, &rend.pipe, rend.prog, rp.menu, rp.pause_cursor, rp.win_w, rp.win_h)
	}

	if rp.record_dir != "" {
		if rp.frame == 0 && !os.exists(rp.record_dir) {
			if err := os.make_directory(rp.record_dir); err != nil {
				fmt.eprintf("[client] record dir create failed: %s (%v)\n",
					rp.record_dir, err)
			}
		}
		save_ppm(dev, fmt.tprintf("%s/frame_%04d.ppm",
			rp.record_dir, rp.frame))
	}
	if rp.take_shot {
		save_ppm(dev, rp.screenshot)
		q := track.query(sess.tr, rst.pos.x, rst.pos.y, rlast_s)
		fmt.printf("[client] screenshot saved: %s (speed %.0f km/h, pos %.1f,%.1f, s %.1f, lateral %.2f)\n",
			rp.screenshot, speed_kmh, rst.pos.x, rst.pos.y, q.s, q.lateral)
	}
	timings.t_hud1 = perf_now()
	if rp.frame < 2 { diag_log("render: end_frame (submit+present)") }
	dev.end_frame(dev)
	if rp.frame < 2 { diag_log("render: end_frame ok") }
	timings.t_present1 = perf_now()
}


// Scaled/translated/rotated model matrix for the unit quad.
mat_quad :: proc(center: [3]f32, yaw, sx, sy: f32) -> Mat4 {
	c, s := math.cos(yaw), math.sin(yaw)
	r := mat_identity()
	r[0] = c * sx; r[1] = s * sx
	r[4] = -s * sy; r[5] = c * sy
	r[12] = center.x; r[13] = center.y; r[14] = center.z
	return r
}

draw_blob_shadow :: proc(rend: ^Renderer, sess: ^Session,
		lighting: ^Lighting, vp: Mat4, car_pos: [3]f32, yaw: f32) {
	dev := &rend.dev
	sun := lighting.sun_dir
	horiz := math.sqrt(max(sun.x * sun.x + sun.y * sun.y, 0.0001))
	// Shadow falls away from the sun; offset grows as sun lowers.
	away := [2]f32{-sun.x / horiz, -sun.y / horiz}
	// 0.2.1 RR3 blob: soft diffuse grey shadow under the car,
	// slight side offset, never stretched; quad has diffusion
	// room for the wide feathered edge.
	off := clamp(1.15 * horiz / max(sun.z, 0.12), 0.35, 2.4) * 0.10 *
		lighting.blob_offset
	center := [3]f32{car_pos.x + away.x * off, car_pos.y + away.y * off,
		car_pos.z + 0.04}
	// 0.2.3 proportional margins: +1.6m absolute was +89% of
	// width but +37% of length (36GP black carpet).
	sx := sess.car_len * lighting.blob_margin_x * lighting.blob_scale
	sy := sess.car_wid * lighting.blob_margin_y * lighting.blob_scale
	m := mat_quad(center, yaw, sx, sy)
	mvp := mat_mul(vp, m)
	dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &mvp)
	dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
		{center.x, center.y, center.z, yaw})
	// Inner ellipse centre in quad uv: car centre relative to the
	// offset quad centre, rotated into car-local axes.
	dx, dy := -away.x * off, -away.y * off
	c, s := math.cos(yaw), math.sin(yaw)
	inner_u := (c * dx + s * dy) / (sx * 0.5)
	inner_v := (-s * dx + c * dy) / (sy * 0.5)
	// Strength follows sun elevation: high sun deepens the
	// contact shadow, dusk/overcast relax to soft grey (RR3).
	sun_k := clamp(0.68 + lighting.sun_dir.z * 0.52, 0.68, 1.15)
	strength: f32 = (lighting.weather == "overcast" ? 0.55 : sun_k) *
		lighting.blob_alpha
	// u_mat_amb = (strength, inner_u, inner_v, car_len/quad_len);
	// u_mat_spec.x = car_wid/quad_wid (inner ellipse both axes).
	set_material(dev, rend.prog,
		{strength, inner_u, inner_v},
		{0.015, 0.02, 0.03}, {sess.car_wid / sy, 0, 0},
		sess.car_len / sx, rhi.FLAG_BLOB)
	dev.draw(dev, &rend.pipe_blob, rend.quad_mesh.vbuf,
		rend.quad_mesh.ibuf, rend.quad_mesh.index_count, nil)
}

// Phase 17 taillight glow (1214 stage 3.2): two small additive-feel
// radial sprites on the rear face instead of a bloom pass.
draw_taillight_glow :: proc(rend: ^Renderer, sess: ^Session,
		lighting: ^Lighting, vp: Mat4, car_pos: [3]f32, yaw: f32, brake: f32 = 0) {
	// 0.2.3 gate: vintage classes have no such taillights; the
	// unconditional sprite grew two red blobs on 36GP cars.
	if lighting.taillight_glow <= 0 { return }
	switch sess.car_category {
	case "36GP", "67GP": return
	}
	dev := &rend.dev
	c, s := math.cos(yaw), math.sin(yaw)
	for side in ([2]f32{-1, 1}) {
		lx := -sess.car_len * 0.5 - 0.04
		ly := side * sess.car_wid * 0.32
		center := [3]f32{
			car_pos.x + c * lx - s * ly,
			car_pos.y + s * lx + c * ly,
			car_pos.z + sess.car_hgt * 0.45,
		}
		// Quad in the car's rear plane: local x = lateral, y = up.
		// Build via yaw+90deg rotation then tilt is unnecessary at
		// chase distance; scale x by width, y by height in plane.
		m := mat_identity()
		// columns: right = car left axis, up = world z, normal = -fwd
		brk := clamp(brake, 0, 1)
		grow := 1.0 + 0.30 * brk
		gw := sess.car_wid * 0.17 * grow // sprite width follows car width (UI: shrunk glow)
		gh := sess.car_hgt * 0.20 * grow
		m[0] = -s * gw; m[1] = c * gw; m[2] = 0
		m[4] = 0; m[5] = 0; m[6] = gh
		m[8] = -c; m[9] = -s; m[10] = 0
		m[12] = center.x; m[13] = center.y; m[14] = center.z
		mvp := mat_mul(vp, m)
		dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &mvp)
		dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
			{center.x, center.y, center.z, yaw})
		glow := lighting.taillight_glow * (0.55 + 1.35 * brk)
		set_material(dev, rend.prog, {0.5, 0, 0},
			{glow, 0.08 + 0.06 * brk, 0.05}, {0, 0, 0}, 1,
			rhi.FLAG_GLOW)
		dev.draw(dev, &rend.pipe_blob, rend.quad_mesh.vbuf,
			rend.quad_mesh.ibuf, rend.quad_mesh.index_count, nil)
	}
}

// One shadow cascade pass: scene casters only (alpha-test discard
// in the depth shader), culled to the cascade radius. The car does
// not cast (0.1.1_74): blob shadow under the body instead, GT4-style.
draw_shadow_cascade :: proc(rend: ^Renderer, sess: ^Session,
		light_vp: Mat4, tex: ^rhi.Texture, car_pos: [3]f32,
		draw_scene: bool, cull_dist: f32) {
	dev := &rend.dev
	vp := light_vp
	dev.begin_shadow_pass(dev, tex)
	dev.set_uniform_mat4(dev, rend.shadow_prog, "u_mvp", &vp)
	dev.set_uniform_vec4(dev, rend.shadow_prog, "u_model_pos_yaw", {})
	if draw_scene {
		planes := frustum_planes(light_vp)
		collect_visible(sess.scene_chunks, planes, car_pos, false, true,
			&sess.vis_keys, cull_dist)
		for vk in sess.vis_keys {
			chunk := &sess.scene_chunks[vk.idx]
			p := chunk.double_side ? &rend.pipe_shadow : &rend.pipe_shadow_cull
			set_material(dev, rend.shadow_prog, chunk.mat_amb, chunk.mat_emis,
				chunk.mat_spec, chunk.mat_shi,
				rhi.draw_flags(chunk.tex >= 0, chunk.alpha_test, false))
			ctex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
			grp := &sess.scene_groups[chunk.group]
			dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
				chunk.index_offset, chunk.index_count, ctex)
			sess.stat_shadow_draws += 1
		}
	}
}

// Screenshot via the RHI capture contract (RGBA8, row 0 = top), written
// as binary PPM. Backend-agnostic: GL ReadPixels / Vulkan readback.
save_ppm :: proc(dev: ^rhi.Device, path: string) {
	pixels, w, h, ok := dev.capture(dev)
	if !ok {
		fmt.eprintf("[client] capture failed, no screenshot\n")
		return
	}
	defer delete(pixels)
	f, err := os.open(path, os.O_WRONLY | os.O_CREATE | os.O_TRUNC)
	if err != nil { return }
	defer os.close(f)
	fmt.fprintf(f, "P6\n%d %d\n255\n", w, h)
	rgb := make([]u8, w * 3)
	defer delete(rgb)
	for y in 0 ..< h {
		for x in 0 ..< w {
			copy(rgb[x * 3:][:3], pixels[(y * w + x) * 4:][:3])
		}
		os.write(f, rgb)
	}
}
