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
	use_scene:      bool,
	scene_both:     bool,
	paused:         bool,
	show_menu:      bool,
	sel_track:      int,
	sel_car:        int,
	menu_col:       int,
	audio_throttle: f64,
	screenshot:     string,
	take_shot:      bool,
}

render_frame :: proc(rend: ^Renderer, sess: ^Session, cat: ^content.Catalog,
	lighting: ^Lighting, rst: ^sim.Car_State, rlt: ^race.Lap_Timer,
	rlast_s: f64, rp: Render_Params, timings: ^Frame_Timings) {
	dev := &rend.dev
	dev.set_viewport(dev, rp.win_w, rp.win_h)
	clear := lighting.enabled ? lighting.fog_color : [3]f32{0.45, 0.65, 0.85}
	dev.begin_frame(dev, clear.x, clear.y, clear.z, 1)

	proj := mat_perspective(math.to_radians(f32(60)), f32(rp.win_w)/f32(max(rp.win_h, 1)), 0.1, 6000)
	view: Mat4
	eye: [3]f32
	if rp.topdown {
		eye = {sess.bounds_cx, sess.bounds_cy, sess.bounds_span * 0.75}
		view = mat_look_at(eye, {sess.bounds_cx, sess.bounds_cy, 0}, {0, 1, 0})
	} else {
		h := f32(rst.yaw)
		eye = {f32(rst.pos.x) - math.cos(h)*13, f32(rst.pos.y) - math.sin(h)*13, f32(rst.pos.z) + 5.5}
		tgt := [3]f32{f32(rst.pos.x) + math.cos(h)*18, f32(rst.pos.y) + math.sin(h)*18, f32(rst.pos.z) + 1}
		view = mat_look_at(eye, tgt, {0, 0, 1})
	}
	vp := mat_mul(proj, view)
	draw_scene := rp.use_scene && sess.scene_ok
	lit := lighting.enabled
	shadows_on := lit && sess.shadow_tex.id != 0
	car_pos := [3]f32{f32(rst.pos.x), f32(rst.pos.y), f32(rst.pos.z)}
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
	model := mat_translate_rotz(car_pos.x, car_pos.y, car_pos.z, f32(rst.yaw))

	if shadows_on {
		draw_shadow_cascade(rend, sess, light_vp, &sess.shadow_tex,
			car_pos, model, draw_scene, 58)
		if far_on {
			draw_shadow_cascade(rend, sess, light_vp_far,
				&sess.shadow_far_tex, car_pos, model, draw_scene, 240)
		}
	}
	timings.t_shadow1 = perf_now()
	dev.begin_main_pass(dev)

	if lit {
		// Sky dome: rotation-only view, far plane, no depth write.
		sky_view := view
		sky_view[12] = 0; sky_view[13] = 0; sky_view[14] = 0
		sky_mvp := mat_mul(proj, sky_view)
		dev.set_uniform_mat4(dev, rend.sky_prog, "u_mvp", &sky_mvp)
		dev.set_uniform_vec4(dev, rend.sky_prog, "u_model_pos_yaw", {})
		// Preset skies (dusk/morning/noon) use the gradient so the
		// panorama's baked daytime does not fight the sun.
		use_pano := sess.sky_tex.id != 0 && lighting.preset == ""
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
				rhi.draw_flags(chunk.tex >= 0, chunk.alpha_test, lit),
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
			set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
				DEFAULT_MAT_SPEC, 30,
				rhi.draw_flags(sess.track_tex[i].id != 0, false, lit),
				0.06)
			dev.draw(dev, &rend.pipe, part.mesh.vbuf, part.mesh.ibuf, part.mesh.index_count, &sess.track_tex[i])
		}
	}
	mvp := mat_mul(vp, model)
	dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &mvp)
	dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw",
		{car_pos.x, car_pos.y, car_pos.z, f32(rst.yaw)})
	set_material(dev, rend.prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
		DEFAULT_MAT_SPEC, 60,
		rhi.draw_flags(sess.car_tex.id != 0, false, lit),
		0.9) // car paint clearcoat (GT-style env reflection)
	dev.draw(dev, &rend.pipe, sess.car_mesh.vbuf, sess.car_mesh.ibuf, sess.car_mesh.index_count, &sess.car_tex)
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
				rhi.draw_flags(chunk.tex >= 0, false, lit),
				scene_reflectivity(chunk.mat_spec, true))
			tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
			grp := &sess.scene_groups[chunk.group]
			dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
				chunk.index_offset, chunk.index_count, tex)
			sess.stat_draws += 1
			sess.stat_tris += chunk.tris
		}
	}

	timings.t_main1 = perf_now()
	speed_kmh := math.sqrt(rst.vel_local.x*rst.vel_local.x + rst.vel_local.y*rst.vel_local.y) * 3.6
	cur_lap := rlt.started ? rst.time - rlt.lap_start : 0
	draw_hud(dev, &rend.pipe, rend.prog, speed_kmh, rst.engine.rads / race.RPM,
		rst.trans.gear, cur_lap, rlt.best_lap, rp.paused && !rp.show_menu, rp.win_w, rp.win_h)
	audio_update(&sess.audio, rst.engine.rads / race.RPM, rp.audio_throttle)
	if rp.show_menu {
		draw_menu(dev, &rend.pipe, rend.prog, cat, rp.sel_track, rp.sel_car, rp.menu_col, rhi.backend_name(rend.backend), rp.win_w, rp.win_h)
	}

	if rp.take_shot {
		save_ppm(dev, rp.screenshot)
		q := track.query(sess.tr, rst.pos.x, rst.pos.y, rlast_s)
		fmt.printf("[client] screenshot saved: %s (speed %.0f km/h, pos %.1f,%.1f, s %.1f, lateral %.2f)\n",
			rp.screenshot, speed_kmh, rst.pos.x, rst.pos.y, q.s, q.lateral)
	}
	timings.t_hud1 = perf_now()
	dev.end_frame(dev)
	timings.t_present1 = perf_now()
}


// One shadow cascade pass: scene casters (alpha-test discard in the
// depth shader) + car, culled to the cascade radius.
draw_shadow_cascade :: proc(rend: ^Renderer, sess: ^Session,
		light_vp: Mat4, tex: ^rhi.Texture, car_pos: [3]f32,
		model: Mat4, draw_scene: bool, cull_dist: f32) {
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
	car_light_mvp := mat_mul(light_vp, model)
	dev.set_uniform_mat4(dev, rend.shadow_prog, "u_mvp", &car_light_mvp)
	set_material(dev, rend.shadow_prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
		DEFAULT_MAT_SPEC, 60,
		rhi.draw_flags(sess.car_tex.id != 0, false, false))
	dev.draw(dev, &rend.pipe_shadow, sess.car_mesh.vbuf, sess.car_mesh.ibuf,
		sess.car_mesh.index_count, &sess.car_tex)
	sess.stat_shadow_draws += 1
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
