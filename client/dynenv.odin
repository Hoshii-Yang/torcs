// Dynamic reflection environment (AC-style amortized face atlas rendered
// into a color RT and converted to equirect). Default off; --dyn-refl on
// enables it. Faces are rotated one at a time (dyn_refl_rate per frame);
// the equirect is converted and mip-generated whenever at least one face
// was updated, then used as the main-pass env texture.
package main

import "core:fmt"
import "core:math"
import "../rhi"

DynEnv :: struct {
	atlas:     rhi.Texture, // 2x2 faces, face_size*2 square, mip 1
	equirect:  rhi.Texture, // face_size*2 x face_size, mip 9
	face_size: int,
	next_face: int, // 0..3 rotation
	accum:     f32, // rate accumulator
	ready:     bool, // equirect has valid content
	failed:    bool, // RT creation failed, stay baked
}

// Returns true when the dynamic equirect is ready to be bound this frame.
dynenv_update :: proc(rend: ^Renderer, sess: ^Session, lighting: ^Lighting,
		fu: ^rhi.Frame_Uniforms, center: [3]f32, draw_scene: bool, lit: bool,
		paused: bool) -> bool {
	dev := &rend.dev
	de := &sess.dynenv
	if !lighting.dyn_refl || dev.create_render_target == nil ||
	   rend.convert_prog.id == 0 || de.failed {
		return de.ready && lighting.dyn_refl
	}
	face := lighting.dyn_refl_face
	if face < 64 { face = 64 }
	if face > 512 { face = 512 }
	if de.face_size != face || de.atlas.id == 0 {
		if de.atlas.id != 0 { dev.destroy_texture(dev, &de.atlas) }
		if de.equirect.id != 0 { dev.destroy_texture(dev, &de.equirect) }
		de.atlas = dev.create_render_target(dev, face * 2, face * 2, 1)
		de.equirect = dev.create_render_target(dev, face * 2, face, 9)
		if de.atlas.id == 0 || de.equirect.id == 0 {
			if de.atlas.id != 0 { dev.destroy_texture(dev, &de.atlas) }
			if de.equirect.id != 0 { dev.destroy_texture(dev, &de.equirect) }
			de.atlas = {}
			de.equirect = {}
			de.failed = true
			de.ready = false
			fmt.eprintf("[dynenv] render target creation failed (%dx%d), staying baked\n",
				face, face)
			return false
		}
		de.face_size = face
		de.ready = false
		de.next_face = 0
		de.accum = 0
	}

	n := 0
	if !de.ready {
		n = 4
	} else {
		de.accum += lighting.dyn_refl_rate * (paused ? 0.125 : 1)
		n = int(de.accum)
		de.accum -= f32(n)
		if n < 0 { n = 0 }
		if n > 4 { n = 4 }
		if n == 0 { return de.ready }
	}

	fu_face := fu^
	fu_face.env.x = 0 // no reflection feedback inside the face pass
	fu_face.grade.x = 0 // tonemap stays out of the RT
	fu_face.cam_pos = {center.x, center.y, center.z, fu.cam_pos.w}
	dev.set_frame_uniforms(dev, &fu_face)

	face = de.face_size
	proj := mat_perspective(math.to_radians(f32(90)), 1, 0.5,
		lighting.dyn_refl_dist)
	dirs := [4][3]f32{{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}}
	cells := [4][2]int{{0, 0}, {1, 0}, {0, 1}, {1, 1}}

	clear := !de.ready
	fog := lighting.fog_color
	dev.begin_rt_pass(dev, &de.atlas, clear, fog.x, fog.y, fog.z, 1)
	for i in 0 ..< n {
		fi := (de.next_face + i) % 4
		dir := dirs[fi]
		cell := cells[fi]
		dev.set_viewport_rect(dev, cell.x * face, cell.y * face, face, face)
		target := [3]f32{center.x + dir.x, center.y + dir.y, center.z + dir.z}
		view := mat_look_at(center, target, {0, 0, 1})
		vp := mat_mul(proj, view)
		if lit {
			sky_view := view
			sky_view[12] = 0; sky_view[13] = 0; sky_view[14] = 0
			sky_mvp := mat_mul(proj, sky_view)
			dev.set_uniform_mat4(dev, rend.sky_prog, "u_mvp", &sky_mvp)
			dev.set_uniform_vec4(dev, rend.sky_prog, "u_model_pos_yaw", {})
			use_pano := sess.sky_tex.id != 0 && lighting.preset == "" &&
				lighting.weather != "overcast"
			set_material(dev, rend.sky_prog, DEFAULT_MAT_AMB, DEFAULT_MAT_EMIS,
				DEFAULT_MAT_SPEC, 1, rhi.draw_flags(use_pano, false, false))
			dev.draw(dev, &rend.pipe_sky_rt, sess.sky_mesh.vbuf,
				sess.sky_mesh.ibuf, sess.sky_mesh.index_count,
				use_pano ? &sess.sky_tex : nil)
		}
		if draw_scene {
			dev.set_uniform_mat4(dev, rend.prog, "u_mvp", &vp)
			dev.set_uniform_vec4(dev, rend.prog, "u_model_pos_yaw", {})
			planes := frustum_planes(vp)
			// shadow=true reuses its distance cull: face draws capped
			// at dyn_refl_dist instead of the main-pass 900/1700m LOD.
			collect_visible(sess.scene_chunks, planes, center, false, true,
				&sess.vis_keys, lighting.dyn_refl_dist)
			for vk in sess.vis_keys {
				chunk := &sess.scene_chunks[vk.idx]
				p := chunk.double_side ? &rend.pipe_rt : &rend.pipe_rt_cull
				set_material(dev, rend.prog, chunk.mat_amb, chunk.mat_emis,
					chunk.mat_spec, chunk.mat_shi,
					rhi.draw_flags(chunk.tex >= 0, chunk.alpha_test, lit) +
						chunk.kind_flag,
					scene_reflectivity(chunk.mat_spec, false))
				tex := chunk.tex >= 0 ? &sess.scene_tex[chunk.tex] : nil
				grp := &sess.scene_groups[chunk.group]
				dev.draw_range(dev, p, grp.mesh.vbuf, grp.mesh.ibuf,
					chunk.index_offset, chunk.index_count, tex)
				sess.stat_dyn_draws += 1
			}
		} else {
			for part, pi in sess.track_parts {
				kind: f32 = pi == 0 ? rhi.FLAG_ASPHALT :
					pi == 2 ? rhi.FLAG_GRASS : rhi.FLAG_CURB
				set_material(dev, rend.prog, DEFAULT_MAT_AMB,
					DEFAULT_MAT_EMIS, DEFAULT_MAT_SPEC, 30,
					rhi.draw_flags(sess.track_tex[pi].id != 0, false, lit) + kind,
					0.06)
				dev.draw(dev, &rend.pipe_rt, part.mesh.vbuf, part.mesh.ibuf,
					part.mesh.index_count, &sess.track_tex[pi])
			}
		}
	}
	dev.end_rt_pass(dev)
	de.next_face = (de.next_face + n) % 4

	// Conversion pass: atlas -> equirect (u_env stays bound to the baked env).
	dev.begin_rt_pass(dev, &de.equirect, true, 0, 0, 0, 1)
	dev.set_viewport_rect(dev, 0, 0, face * 2, face)
	mvp := mat_identity()
	mvp[0] = 2; mvp[5] = 2; mvp[10] = 1
	dev.set_uniform_mat4(dev, rend.convert_prog, "u_mvp", &mvp)
	dev.set_uniform_vec4(dev, rend.convert_prog, "u_mat_amb",
		{lighting.dyn_refl_exposure, 0, 0, 0})
	dev.set_uniform_vec4(dev, rend.convert_prog, "u_model_pos_yaw", {})
	dev.draw(dev, &rend.pipe_convert, rend.quad_mesh.vbuf, rend.quad_mesh.ibuf,
		rend.quad_mesh.index_count, &de.atlas)
	dev.end_rt_pass(dev)
	if dev.generate_mips != nil { dev.generate_mips(dev, &de.equirect) }
	de.ready = true
	dev.set_frame_uniforms(dev, fu)
	return true
}
