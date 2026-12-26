package main

// Phase 9 lighting state: sun/ambient/fog/sky derived from the track
// XML Graphic section, overridable by --sun / --time presets. Also the
// shadow camera (single cascade ortho following the car) and the sky
// dome mesh (official background-sky.png panorama cylinder, gradient
// fallback in shader).

import "core:math"
import "../rhi"
import "../track"

Lighting :: struct {
	enabled:      bool, // --lighting off = legacy unlit
	shadow_size:  int,  // 0 = shadows off, else map size (1024/2048)
	sun_dir:      [3]f32, // toward the sun, normalized
	sun_color:    [3]f32,
	ambient:      [3]f32,
	fog_color:    [3]f32,
	sky_horizon:  [3]f32,
	sky_zenith:   [3]f32,
	fog_start:    f32,
	fog_end:      f32,
	shadow_strength: f32,
	// Phase 13 colour grade / fog:
	tonemap:      bool,
	exposure:     f32,
	temperature:  f32, // -1 cool .. 1 warm
	height_fog:   f32, // 0 = distance fog only
	aniso:        f32, // diffuse anisotropy level (1 = off)
	msaa:         int, // Phase 13 MSAA samples (0/1 = off)
	bloom:        f32, // Phase 14 sun glow intensity (0 = off)
	cascades:     bool, // Phase 14 dual-cascade CSM
	reflections:  f32, // Phase 15 baked env reflection strength (0 = off)
	sky_saturation: f32, // Phase 16 sky colour saturation (1 = raw)
	// Phase 17 frontend (1214 plan, GT4 target):
	blob_shadow:  bool, // double-layer contact blob under the car
	material_grade: f32, // grass/asphalt/guardrail grade (0 = off)
	weather:      string, // "" | "clear" | "overcast"
	// 0.2.0 graphics.cfg tuning (defaults = old shader constants):
	refl_car_weight: f32, // car env reflection weight (1.10)
	fresnel_mix:     f32, // car fresnel mix (0.44)
	glass_factor:    f32, // glass reflection factor (0.55)
	car_saturation:  f32, // car paint saturation scale (1)
	blob_scale:      f32, // blob quad scale (1)
	blob_alpha:      f32, // blob strength scale (0.55; 1.0.7 再回调)
	blob_offset:     f32, // blob sun-offset scale (1)
	blob_softness:   f32, // RR3 soft diffuse blob (1; 0 = old hard)
	// 0.2.1 RR3 stage B metallic paint:
	paint_flake:     f32, // metallic flake glint strength (0.35)
	clearcoat:       f32, // tight clearcoat lobe strength (1)
	env_sharpness:   f32, // car env mip bias, sharper (0.7)
	// 0.2.3 multicar fixes:
	taillight_glow:  f32, // taillight sprite strength (1; 0 = off)
	blob_margin_x:   f32, // blob quad length / car length (1.55)
	blob_margin_y:   f32, // blob quad width / car width (1.95)
	env_tint:        f32, // env reflection albedo tint scale (1)
	// alpha 1.0.2 CMRT-style dashboard (graphics.cfg):
	dashboard:       f32, // 1 = on, 0 = off (PAUSED still shows)
	dashboard_scale: f32, // panel/text scale (1)
	dashboard_alpha: f32, // panel opacity (0.6)
	// alpha 1.0.3 touch UI + render scale (graphics.cfg):
	touch_ui:        f32, // 0 off, 1 on, 2 auto (first finger touch)
	touch_scale:     f32, // button size scale (1)
	touch_alpha:     f32, // button panel opacity (0.35)
	render_scale:    f32, // 3D resolution scale 0.5..1 (1 = native)
	// alpha 1.0.8 environment light (graphics.cfg):
	env_ibl:         f32, // scene IBL diffuse strength (0.55)
	road_reflection: f32, // asphalt sky-reflection scale (1)
	scene_specular:  f32, // scene specular scale (1)
	// alpha 1.0.9 procedural clouds (graphics.cfg):
	cloud_cover:    f32, // sky coverage 0..1 (0.40 clear cumulus)
	cloud_opacity:  f32, // cloud alpha scale (0.92; 0 = off)
	cloud_scale:    f32, // puff frequency scale (1)
	cloud_softness: f32, // edge softness (0.34)
	// alpha2 Phase1+2 lighting (graphics.cfg):
	sun_strength:    f32, // direct sun diffuse weight (1.35; env.w)
	ambient_floor:   f32, // track ambient lower bound (0.08, CPU)
	ao_strength:     f32, // contact AO scale (1; tune4.w)
	coat_strength:   f32, // clearcoat fresnel shell (0.45; frontend.y)
	// GT4 muted pass (graphics.cfg + settings sliders):
	scene_reflection: f32, // scene-item env reflection scale (0.5; tune5.x)
	env_neutral:     f32, // car env reflection desaturation 0..1 (0.75; tune5.z) kills blue sky cast on paint
	saturation:      f32, // final grade saturation (0.92; tune5.y)
	camera_back:     f32, // chase cam distance m (6.8)
	camera_height:   f32, // chase cam height m (2.55)
	camera_ahead:    f32, // chase look-ahead m (8.5)
	// dynamic reflection (AC-style amortized faces -> equirect):
	dyn_refl:          bool,
	dyn_refl_face:     int, // face resolution px (64..512)
	dyn_refl_rate:     f32, // faces updated per frame (0.5/1/2)
	dyn_refl_dist:     f32, // reflection draw distance m
	dyn_refl_exposure: f32, // conversion exposure scale
	car_attitude:      f32, // pitch/roll visual scale (0..1, 0 = yaw-only legacy)
	// CLI overrides (applied after track env on every session load):
	sun_override: bool,
	sun_az_deg:   f32, // compass: 0 = +x east, CCW toward +y north
	sun_el_deg:   f32,
	preset:       string, // "" | "noon" | "dusk" | "morning"
}

lighting_defaults :: proc() -> Lighting {
	return Lighting{
		enabled = true,
		shadow_size = 1024, // --shadows high = 2048
		fog_start = 350,
		fog_end = 2600,
		shadow_strength = 0.97,
		tonemap = true,
		exposure = 0.88,
		temperature = 0.05,
		height_fog = 0.35,
		aniso = 8,
		msaa = 4,
		bloom = 0.30,
		cascades = true,
		reflections = 0.68, // B+档 (星 2026-12-25 拍板, B/C 之间)
		sky_saturation = 1.7,
		blob_shadow = true,
		material_grade = 1,
		refl_car_weight = 0.95, // B+档: clearer horizon band than B=0.80, saturation 0.73 kept (C=1.10 pink)
		fresnel_mix = 0.38, // B+档 grazing sheen; head-on still base-colour dominant
		glass_factor = 0.40,
		car_saturation = 1,
		blob_scale = 1,
		blob_alpha = 0.62, // contact core+penumbra profile (122); core gray ~35, edge feathers
		blob_offset = 1,
		blob_softness = 0.65,
		paint_flake = 0, // deprecated alpha2.1.1: flake deleted, cfg key ignored
		clearcoat = 0, // deprecated alpha2.1.1: clearcoat lobe deleted
		env_sharpness = 0.85, // sharp horizon layer like pre-alpha2 (0.7), no blurred film
		taillight_glow = 1,
		blob_margin_x = 1.55,
		blob_margin_y = 1.95,
		env_tint = 1.0,
		dashboard = 1,
		dashboard_scale = 1,
		dashboard_alpha = 0.6,
		touch_ui = 2, // auto: desktop clean, mobile on first touch
		touch_scale = 1,
		touch_alpha = 0.35,
		render_scale = 1,
		env_ibl = 0.35,
		road_reflection = 0, // GT4/RR3 matte asphalt default; slider can add
		scene_specular = 0.45,
		cloud_cover = 0.40,
		cloud_opacity = 0.92,
		cloud_scale = 1,
		cloud_softness = 0.34,
		sun_strength = 1.12,
		ambient_floor = 0.08,
		ao_strength = 1.15,
		coat_strength = 0, // deprecated alpha2.1.1: coat shell deleted (GT4 three layers); cfg key kept, ignored
		scene_reflection = 0.25, // GT4 phase5: no x2 hidden gain
		env_neutral = 0, // deprecated alpha2.1.1: desat deleted; blue handled by env bake/tint
		saturation = 0.92,
		camera_back = 5.8, // RR3 chase: low, close behind/above roof
		camera_height = 1.7,
		camera_ahead = 9.5,
		dyn_refl = false,
		dyn_refl_face = 256,
		dyn_refl_rate = 1,
		dyn_refl_dist = 500,
		dyn_refl_exposure = 1,
		car_attitude = 1,
	}
}

to_f32_3 :: proc(v: [3]f64) -> [3]f32 {
	return {f32(v.x), f32(v.y), f32(v.z)}
}

// Fill sun/ambient/fog/sky from the track environment, then apply
// preset / explicit sun overrides.
lighting_apply_track :: proc(l: ^Lighting, tr: ^track.Track) {
	env := tr.env
	l.sun_color = to_f32_3(env.diffuse)
	amb := to_f32_3(env.ambient)
	// Ambient floor (alpha2: cfg ambient_floor, default 0.08;
	// Phase 17 was 0.12). Lower floor + stronger sun (sun_strength)
	// is what lets the directional light actually read: lit vs
	// backlit faces separate instead of ambient washing both flat.
	// Shadow term also occludes ambient in shader.
	af := clamp(l.ambient_floor, 0, 0.5)
	l.ambient = {max(amb.x, af), max(amb.y, af), max(amb.z, af)}
	// Background colour is the upstream horizon/fog tint; zenith is a
	// deepened version of it for the gradient fallback.
	l.fog_color = to_f32_3(env.background)
	l.sky_horizon = l.fog_color
	l.sky_zenith = {
		l.fog_color.x * 0.45,
		l.fog_color.y * 0.62,
		min(l.fog_color.z * 1.15 + 0.12, 1),
	}
	if env.has_light {
		l.sun_dir = norm3(to_f32_3(env.light_pos))
		// Floor env-derived sun elevation at ~33 degrees: XML
		// light positions encode a low sun (Jarama ~17 deg) whose
		// shadows stretch metres and read diffuse/wrong; upstream
		// and GT4 both use a high sun with short, tight shadows.
		// Presets/--sun below are not floored.
		if l.sun_dir.z < 0.55 {
			l.sun_dir.z = 0.55
			l.sun_dir = norm3(l.sun_dir)
		}
	} else {
		l.sun_dir = norm3({0.5, -0.5, 1})
	}
	switch l.preset {
	case "noon":
		l.sun_dir = norm3({0.25, -0.35, 1})
		l.sun_color = {1, 0.98, 0.94}
		l.ambient = {0.24, 0.26, 0.30}
		l.fog_color = {0.62, 0.72, 0.85}
		l.sky_horizon = l.fog_color
		l.sky_zenith = {0.20, 0.42, 0.85}
	case "morning":
		l.sun_dir = norm3({0.85, -0.25, 0.38})
		l.sun_color = {1, 0.82, 0.62}
		l.ambient = {0.20, 0.21, 0.26}
		l.fog_color = {0.78, 0.72, 0.66}
		l.sky_horizon = {0.95, 0.78, 0.60}
		l.sky_zenith = {0.30, 0.48, 0.80}
	case "dusk":
		l.sun_dir = norm3({-0.88, -0.30, 0.16})
		l.sun_color = {1, 0.52, 0.28}
		l.ambient = {0.20, 0.19, 0.26}
		l.fog_color = {0.72, 0.48, 0.38}
		l.sky_horizon = {0.98, 0.55, 0.30}
		l.sky_zenith = {0.16, 0.24, 0.52}
	}
	if l.weather == "overcast" {
		// 1214 stage 1.1: overcast forest mood -- bright grey-white
		// sky, cool grey-green fog (= horizon colour), diffuse sun.
		// Opt-in only; default stays clear blue (user: sky not grey).
		l.sun_color = {0.55, 0.58, 0.60}
		l.ambient = {0.34, 0.37, 0.36}
		l.fog_color = {0.66, 0.72, 0.68}
		l.sky_horizon = {0.84, 0.87, 0.84}
		l.sky_zenith = {0.58, 0.66, 0.72}
		l.fog_start = 180
		l.fog_end = 1500
		l.height_fog = max(l.height_fog, 0.6)
	}
	if l.sun_override {
		az := math.to_radians(l.sun_az_deg)
		el := math.to_radians(l.sun_el_deg)
		l.sun_dir = {
			math.cos(el) * math.cos(az),
			math.cos(el) * math.sin(az),
			math.sin(el),
		}
	}
	// Keep the sun above the horizon so shadows stay sane.
	if l.sun_dir.z < 0.05 {
		l.sun_dir.z = 0.05
		l.sun_dir = norm3(l.sun_dir)
	}
	// Sky/fog calibration (Phase 16). Gradient colours are baked
	// here; panorama texels get the same saturation in the sky
	// shader (env.z), so do not double-apply to the horizon when a
	// panorama is in use -- fog still needs the blue push because
	// the raw XML background is near-grey and distance fog blended
	// to grey against the sky.
	grad_sat := min(l.sky_saturation, 1.45)
	if l.weather == "overcast" {
		// Keep the overcast grey-green; no clear-blue push.
		l.fog_color = sky_saturate(l.fog_color, 1.1)
		l.sky_horizon = l.fog_color
		l.sky_zenith = sky_saturate(l.sky_zenith, 1.1)
	} else if l.preset == "" {
		// Push near-grey backgrounds toward clear-sky blue.
		blue := [3]f32{0.62, 0.74, 0.88}
		mixb := proc(a, b: [3]f32, t: f32) -> [3]f32 {
			return {a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
				a.z + (b.z - a.z) * t}
		}
		l.fog_color = sky_saturate(mixb(l.fog_color, blue, 0.65),
			grad_sat)
		l.sky_horizon = l.fog_color
		l.sky_zenith = sky_saturate(l.sky_zenith, grad_sat)
	} else {
		l.fog_color = sky_saturate(l.fog_color, grad_sat)
		l.sky_horizon = sky_saturate(l.sky_horizon, grad_sat)
		l.sky_zenith = sky_saturate(l.sky_zenith, grad_sat)
	}
}


// Phase 16 sky calibration: upstream panoramas and XML background
// colours are pale/grey (Jarama pano zenith ~(.52,.66,.85), horizon
// ~(.79,.83,.79), background (.5,.5,.55)) and ACES + warm temperature
// desaturates further, so the sky read grey. Saturate around luma
// (GT4-style clear blue / vivid dusk); the same function runs in the
// sky shader for panorama texels and in env-map baking, so visible
// sky, fog and car-paint reflections agree.
sky_saturate :: proc(c: [3]f32, sat: f32) -> [3]f32 {
	luma := 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
	return {
		clamp(luma + (c.x - luma) * sat, 0, 1),
		clamp(luma + (c.y - luma) * sat, 0, 1),
		clamp(luma + (c.z - luma) * sat, 0, 1),
	}
}

// Panorama-only extra: saturation alone cannot fix near-grey
// horizon texels (clouds/haze), so also push blue and pull red --
// the GT4 clear-day look. Mirrored in sky shaders; preset gradient
// skies (dusk/morning) skip the blue push to stay warm.
sky_pano_calibrate :: proc(c: [3]f32, sat: f32) -> [3]f32 {
	k := clamp(sat - 1, 0, 1)
	v := sky_saturate(c, sat)
	// Brightness pull-down too: ACES lifts pale texels back to
	// near-white, GT4 skies sit deeper.
	b := 1 - 0.28 * k
	return {
		clamp(v.x * (1 - 0.42 * k) * b, 0, 1),
		clamp(v.y * (1 - 0.18 * k) * b, 0, 1),
		clamp(v.z * (1 + 0.38 * k) * b, 0, 1),
	}
}

SHADOW_RADIUS :: f32(28) // near cascade ortho half-extent (m)
SHADOW_FAR_RADIUS :: f32(170) // far cascade ortho half-extent (m)
SHADOW_SPLIT :: f32(30) // cascade blend centre distance from camera (m)
SHADOW_BLEND :: f32(8) // cascade blend width (m)

// Light view-projection for one shadow cascade: ortho box centred
// ahead of the car, texel-snapped in light space to avoid shimmer.
shadow_light_vp :: proc(l: ^Lighting, car_pos: [3]f32, heading: f32,
		radius: f32 = SHADOW_RADIUS, focus_ahead: f32 = 14,
		eye_dist: f32 = 170, near: f32 = 40, far: f32 = 340) -> Mat4 {
	focus := [3]f32{
		car_pos.x + math.cos(heading) * focus_ahead,
		car_pos.y + math.sin(heading) * focus_ahead,
		car_pos.z,
	}
	eye := [3]f32{
		focus.x + l.sun_dir.x * eye_dist,
		focus.y + l.sun_dir.y * eye_dist,
		focus.z + l.sun_dir.z * eye_dist,
	}
	up := [3]f32{0, 0, 1}
	if abs(l.sun_dir.z) > 0.95 { up = {0, 1, 0} }
	view := mat_look_at(eye, focus, up)
	if l.shadow_size > 0 {
		texel := 2 * radius / f32(l.shadow_size)
		fx := view[0] * focus.x + view[4] * focus.y + view[8] * focus.z + view[12]
		fy := view[1] * focus.x + view[5] * focus.y + view[9] * focus.z + view[13]
		view[12] += math.round(fx / texel) * texel - fx
		view[13] += math.round(fy / texel) * texel - fy
	}
	proj := mat_ortho(-radius, radius, -radius, radius, near, far)
	return mat_mul(proj, view)
}

shadow_far_light_vp :: proc(l: ^Lighting, car_pos: [3]f32,
		heading: f32) -> Mat4 {
	return shadow_light_vp(l, car_pos, heading, SHADOW_FAR_RADIUS,
		70, 420, 80, 900)
}

lighting_frame_uniforms :: proc(l: ^Lighting, light_vp: Mat4,
	cam_pos: [3]f32, shadows_on: bool,
	light_vp_far: Mat4 = {}, far_size: int = 0) -> rhi.Frame_Uniforms {
	fu: rhi.Frame_Uniforms
	fu.light_vp = light_vp
	fu.light_vp_far = light_vp_far
	fu.sun_dir = {l.sun_dir.x, l.sun_dir.y, l.sun_dir.z, shadows_on ? 1 : 0}
	fu.sun_color = {l.sun_color.x, l.sun_color.y, l.sun_color.z,
		l.weather == "overcast" ? min(l.shadow_strength, 0.62) : l.shadow_strength}
	fu.ambient = {l.ambient.x, l.ambient.y, l.ambient.z, 1} // fog on
	fu.fog_color = {l.fog_color.x, l.fog_color.y, l.fog_color.z, 1}
	texel := l.shadow_size > 0 ? 1.0 / f32(l.shadow_size) : 0
	fu.fog_params = {l.fog_start, l.fog_end, texel, 0.00012}
	fu.cam_pos = {cam_pos.x, cam_pos.y, cam_pos.z, 1}
	fu.sky_horizon = {l.sky_horizon.x, l.sky_horizon.y, l.sky_horizon.z, 1}
	fu.sky_zenith = {l.sky_zenith.x, l.sky_zenith.y, l.sky_zenith.z, 1}
	fu.grade = {l.tonemap ? 1 : 0, l.exposure, l.temperature, l.height_fog}
	far_texel := far_size > 0 ? 1.0 / f32(far_size) : 0
	fu.cascade = {SHADOW_SPLIT, SHADOW_BLEND, far_texel,
		l.enabled ? l.bloom * (l.weather == "overcast" ? 0.2 : 1) : 0}
	// env.w = alpha2 sun_strength (was unused slot; layout unchanged).
	fu.env = {l.enabled ? l.reflections : 0, ENV_MAX_LOD,
		l.enabled ? l.sky_saturation : 1, l.sun_strength}
	blob_strength: f32 = 0
	if l.enabled && l.blob_shadow {
		blob_strength = l.weather == "overcast" ? 0.55 : 1
	}
	fu.tune = {l.refl_car_weight, l.fresnel_mix, l.glass_factor,
		l.car_saturation}
	// RR3 blob linkage: noon sun = deeper/firmer shadow,
	// low sun (dusk) and overcast = soft diffuse grey.
	soft_eff := clamp(l.blob_softness * (1.18 - l.sun_dir.z * 0.58), 0, 1)
	if l.weather == "overcast" { soft_eff = 1 }
	fu.tune2 = {l.blob_scale, l.blob_alpha, l.blob_offset, soft_eff}
	fu.tune3 = {0, 0, l.env_sharpness, l.env_tint} // .x/.y deprecated flake/clearcoat slots
	// tune4.w = alpha2 ao_strength (was unused slot).
	fu.tune4 = {l.enabled ? l.env_ibl : 0, l.road_reflection,
		l.scene_specular, l.ao_strength}
	fu.sky_cloud = {l.cloud_cover,
		l.enabled ? l.cloud_opacity : 0, l.cloud_scale,
		l.cloud_softness}
	// frontend.y deprecated (coat shell deleted alpha2.1.1), slot kept 0.
	fu.frontend = {l.enabled ? l.material_grade : 0, 0, // .y deprecated coat slot
		l.weather == "overcast" ? 1 : 0, blob_strength}
	// tune5 = GT4 muted pass: scene reflection scale, grade saturation.
	fu.tune5 = {l.scene_reflection, l.saturation, 0, 0} // .z deprecated env_neutral slot
	return fu
}

// Sky dome: panorama cylinder (upstream background-sky.ac proportions:
// radius 3500, height +-885, 16 segments) plus a zenith cap fan so the
// gradient/panorama covers overhead. Rendered rotation-only at the far
// plane, so absolute size only sets the horizon elevation angle.
// UV v: 1 at top rim, 0 at bottom rim (image row 0 = sky top, client
// flips v on upload convention v' = 1-v like other textures... here we
// bake final v directly: top rim v=0 samples image top).
build_sky_dome :: proc(dev: ^rhi.Device, v_top: f32 = 0) -> Mesh {
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts)
	defer delete(indices)
	SEG :: 32
	R :: f32(100)
	// Taller than upstream's +-885/3500 cylinder so the panorama rim
	// stays out of the typical view; v is remapped so the image
	// horizon (v~0.42) sits at eye level, top rim samples image top.
	H :: f32(70)
	V_TOP := v_top // some panoramas have black rows at the top
	V_BOT :: f32(0.84)
	for i in 0 ..< SEG {
		a0 := f32(i) / SEG * 2 * math.PI
		a1 := f32(i + 1) / SEG * 2 * math.PI
		// Inside view: wind so front faces point inward (cull off in
		// pipe_sky anyway; keep consistent winding).
		p := proc(a, z: f32) -> [3]f32 {
			return {math.cos(a) * R, math.sin(a) * R, z}
		}
		u0 := f32(i) / SEG
		u1 := f32(i + 1) / SEG
		base := u32(len(verts))
		append(&verts,
			Vertex{p(a0, -H), {1,1,1}, {u0, V_BOT}, {}},
			Vertex{p(a1, -H), {1,1,1}, {u1, V_BOT}, {}},
			Vertex{p(a1, H), {1,1,1}, {u1, V_TOP}, {}},
			Vertex{p(a0, H), {1,1,1}, {u0, V_TOP}, {}})
		append(&indices, base, base+1, base+2, base, base+2, base+3)
		// Zenith cap fan to a centre point above.
		base = u32(len(verts))
		append(&verts,
			Vertex{p(a0, H), {1,1,1}, {u0, V_TOP}, {}},
			Vertex{p(a1, H), {1,1,1}, {u1, V_TOP}, {}},
			Vertex{{0, 0, R}, {1,1,1}, {(u0+u1)/2, V_TOP}, {}})
		append(&indices, base, base+1, base+2)
		// Nadir cap (below horizon, gradient darkens / panorama edge).
		base = u32(len(verts))
		append(&verts,
			Vertex{p(a1, -H), {1,1,1}, {u1, V_BOT}, {}},
			Vertex{p(a0, -H), {1,1,1}, {u0, V_BOT}, {}},
			Vertex{{0, 0, -R}, {1,1,1}, {(u0+u1)/2, V_BOT}, {}})
		append(&indices, base, base+1, base+2)
	}
	return upload_mesh(dev, verts[:], indices[:])
}

// Per-draw material uniforms for the Client/Shadow programs.
set_material :: proc(dev: ^rhi.Device, prog: rhi.Program,
	amb, emis, spec: [3]f32, shi: f32, flags: f32, refl: f32 = 0) {
	dev.set_uniform_vec4(dev, prog, "u_mat_amb", {amb.x, amb.y, amb.z, shi})
	dev.set_uniform_vec4(dev, prog, "u_mat_emis_flags", {emis.x, emis.y, emis.z, flags})
	// u_mat_spec.w = Phase 15 baked-reflection reflectivity 0..1.
	dev.set_uniform_vec4(dev, prog, "u_mat_spec", {spec.x, spec.y, spec.z, refl})
}

// Scene material reflectivity from ACC specular coefficient: road
// (spec ~0.05) stays near-matte, painted/metal/glass batches pick up
// the env map. Translucent batches (glass/water) get a floor.
scene_reflectivity :: proc(spec: [3]f32, blend: bool) -> f32 {
	m := max(spec.x, max(spec.y, spec.z))
	r := clamp(0.03 + m * 0.45, 0.03, 0.25) // GT4 cap: scene items low
	if blend { r = max(r, 0.30) }
	return r
}

DEFAULT_MAT_AMB :: [3]f32{0.6, 0.6, 0.6}
DEFAULT_MAT_EMIS :: [3]f32{0.05, 0.05, 0.05}
DEFAULT_MAT_SPEC :: [3]f32{0.25, 0.25, 0.25}
