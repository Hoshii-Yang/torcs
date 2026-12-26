package main

// 0.2.0 graphics parameter externalisation (frontend speed first):
// every tunable that used to be a shader/CPU constant lives in
// Graphics_Params, loadable from graphics.cfg and hot-reloaded on
// mtime change under --hot-reload/--dev. Precedence:
// code defaults < graphics.cfg < CLI flags. A malformed cfg keeps
// the previous values and logs; unknown keys are ignored so cfg
// files stay forward compatible.

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"

Graphics_Params :: struct {
	reflections:     f32,
	refl_car_weight: f32,
	fresnel_mix:     f32,
	glass_factor:    f32,
	car_saturation:  f32,
	blob_scale:      f32,
	blob_alpha:      f32,
	blob_offset:     f32,
	blob_softness:   f32,
	shadow_strength: f32,
	sky_saturation:  f32,
	exposure:        f32,
	temperature:     f32,
	height_fog:      f32,
	bloom:           f32,
	material_grade:  f32,
	paint_flake:     f32, // deprecated: parsed, ignored
	clearcoat:       f32, // deprecated: parsed, ignored
	env_sharpness:   f32,
	taillight_glow:  f32,
	blob_margin_x:   f32,
	blob_margin_y:   f32,
	env_tint:        f32,
	dashboard:       f32,
	dashboard_scale: f32,
	dashboard_alpha: f32,
	touch_ui:        f32,
	touch_scale:     f32,
	touch_alpha:     f32,
	render_scale:    f32,
	env_ibl:         f32,
	road_reflection: f32,
	scene_specular:  f32,
	cloud_cover:     f32,
	cloud_opacity:   f32,
	cloud_scale:     f32,
	cloud_softness:  f32,
	sun_strength:    f32,
	ambient_floor:   f32,
	ao_strength:     f32,
	coat_strength:   f32, // deprecated: parsed, ignored
	scene_reflection: f32,
	env_neutral:     f32, // deprecated: parsed, ignored
	saturation:      f32,
	camera_back:     f32,
	camera_height:   f32,
	camera_ahead:    f32,
	dyn_refl:          f32,
	dyn_refl_face:     f32,
	dyn_refl_rate:     f32,
	dyn_refl_dist:     f32,
	dyn_refl_exposure: f32,
	car_attitude:      f32,
}

// Bit per field, marking values the CLI set explicitly (cfg must
// not override those on hot reload).
Graphics_Field :: enum {
	Reflections,
	Refl_Car_Weight,
	Fresnel_Mix,
	Glass_Factor,
	Car_Saturation,
	Blob_Scale,
	Blob_Alpha,
	Blob_Offset,
	Blob_Softness,
	Shadow_Strength,
	Sky_Saturation,
	Exposure,
	Temperature,
	Height_Fog,
	Bloom,
	Material_Grade,
	Paint_Flake,
	Clearcoat,
	Env_Sharpness,
	Taillight_Glow,
	Blob_Margin_X,
	Blob_Margin_Y,
	Env_Tint,
	Dashboard,
	Dashboard_Scale,
	Dashboard_Alpha,
	Touch_UI,
	Touch_Scale,
	Touch_Alpha,
	Render_Scale,
	Env_IBL,
	Road_Reflection,
	Scene_Specular,
	Cloud_Cover,
	Cloud_Opacity,
	Cloud_Scale,
	Cloud_Softness,
	Sun_Strength,
	Ambient_Floor,
	AO_Strength,
	Coat_Strength,
	Scene_Reflection,
	Env_Neutral,
	Saturation,
	Camera_Back,
	Camera_Height,
	Camera_Ahead,
	Dyn_Refl,
	Dyn_Refl_Face,
	Dyn_Refl_Rate,
	Dyn_Refl_Dist,
	Dyn_Refl_Exposure,
	Car_Attitude,
}

graphics_params_from_lighting :: proc(l: ^Lighting) -> Graphics_Params {
	return {
		reflections = l.reflections,
		refl_car_weight = l.refl_car_weight,
		fresnel_mix = l.fresnel_mix,
		glass_factor = l.glass_factor,
		car_saturation = l.car_saturation,
		blob_scale = l.blob_scale,
		blob_alpha = l.blob_alpha,
		blob_offset = l.blob_offset,
		blob_softness = l.blob_softness,
		shadow_strength = l.shadow_strength,
		sky_saturation = l.sky_saturation,
		exposure = l.exposure,
		temperature = l.temperature,
		height_fog = l.height_fog,
		bloom = l.bloom,
		material_grade = l.material_grade,
		paint_flake = l.paint_flake,
		clearcoat = l.clearcoat,
		env_sharpness = l.env_sharpness,
		taillight_glow = l.taillight_glow,
		blob_margin_x = l.blob_margin_x,
		blob_margin_y = l.blob_margin_y,
		env_tint = l.env_tint,
		dashboard = l.dashboard,
		dashboard_scale = l.dashboard_scale,
		dashboard_alpha = l.dashboard_alpha,
		touch_ui = l.touch_ui,
		touch_scale = l.touch_scale,
		touch_alpha = l.touch_alpha,
		render_scale = l.render_scale,
		env_ibl = l.env_ibl,
		road_reflection = l.road_reflection,
		scene_specular = l.scene_specular,
		cloud_cover = l.cloud_cover,
		cloud_opacity = l.cloud_opacity,
		cloud_scale = l.cloud_scale,
		cloud_softness = l.cloud_softness,
		sun_strength = l.sun_strength,
		ambient_floor = l.ambient_floor,
		ao_strength = l.ao_strength,
		coat_strength = l.coat_strength,
		scene_reflection = l.scene_reflection,
		env_neutral = l.env_neutral,
		saturation = l.saturation,
		camera_back = l.camera_back,
		camera_height = l.camera_height,
		camera_ahead = l.camera_ahead,
		dyn_refl = l.dyn_refl ? 1 : 0,
		dyn_refl_face = f32(l.dyn_refl_face),
		dyn_refl_rate = l.dyn_refl_rate,
		dyn_refl_dist = l.dyn_refl_dist,
		dyn_refl_exposure = l.dyn_refl_exposure,
		car_attitude = l.car_attitude,
	}
}

graphics_params_apply :: proc(l: ^Lighting, p: Graphics_Params,
		skip: bit_set[Graphics_Field]) {
	if .Reflections not_in skip { l.reflections = p.reflections }
	if .Refl_Car_Weight not_in skip { l.refl_car_weight = p.refl_car_weight }
	if .Fresnel_Mix not_in skip { l.fresnel_mix = p.fresnel_mix }
	if .Glass_Factor not_in skip { l.glass_factor = p.glass_factor }
	if .Car_Saturation not_in skip { l.car_saturation = p.car_saturation }
	if .Blob_Scale not_in skip { l.blob_scale = p.blob_scale }
	if .Blob_Alpha not_in skip { l.blob_alpha = p.blob_alpha }
	if .Blob_Offset not_in skip { l.blob_offset = p.blob_offset }
	if .Blob_Softness not_in skip { l.blob_softness = p.blob_softness }
	if .Shadow_Strength not_in skip { l.shadow_strength = p.shadow_strength }
	if .Sky_Saturation not_in skip { l.sky_saturation = p.sky_saturation }
	if .Exposure not_in skip { l.exposure = p.exposure }
	if .Temperature not_in skip { l.temperature = p.temperature }
	if .Height_Fog not_in skip { l.height_fog = p.height_fog }
	if .Bloom not_in skip { l.bloom = p.bloom }
	if .Material_Grade not_in skip { l.material_grade = p.material_grade }
	if .Paint_Flake not_in skip { l.paint_flake = p.paint_flake }
	if .Clearcoat not_in skip { l.clearcoat = p.clearcoat }
	if .Env_Sharpness not_in skip { l.env_sharpness = p.env_sharpness }
	if .Taillight_Glow not_in skip { l.taillight_glow = p.taillight_glow }
	if .Blob_Margin_X not_in skip { l.blob_margin_x = p.blob_margin_x }
	if .Blob_Margin_Y not_in skip { l.blob_margin_y = p.blob_margin_y }
	if .Env_Tint not_in skip { l.env_tint = p.env_tint }
	if .Dashboard not_in skip { l.dashboard = p.dashboard }
	if .Dashboard_Scale not_in skip { l.dashboard_scale = p.dashboard_scale }
	if .Dashboard_Alpha not_in skip { l.dashboard_alpha = p.dashboard_alpha }
	if .Touch_UI not_in skip { l.touch_ui = p.touch_ui }
	if .Touch_Scale not_in skip { l.touch_scale = p.touch_scale }
	if .Touch_Alpha not_in skip { l.touch_alpha = p.touch_alpha }
	if .Render_Scale not_in skip { l.render_scale = p.render_scale }
	if .Env_IBL not_in skip { l.env_ibl = p.env_ibl }
	if .Road_Reflection not_in skip { l.road_reflection = p.road_reflection }
	if .Scene_Specular not_in skip { l.scene_specular = p.scene_specular }
	if .Cloud_Cover not_in skip { l.cloud_cover = p.cloud_cover }
	if .Cloud_Opacity not_in skip { l.cloud_opacity = p.cloud_opacity }
	if .Cloud_Scale not_in skip { l.cloud_scale = p.cloud_scale }
	if .Cloud_Softness not_in skip { l.cloud_softness = p.cloud_softness }
	if .Sun_Strength not_in skip { l.sun_strength = p.sun_strength }
	if .Ambient_Floor not_in skip { l.ambient_floor = p.ambient_floor }
	if .AO_Strength not_in skip { l.ao_strength = p.ao_strength }
	if .Coat_Strength not_in skip { l.coat_strength = p.coat_strength }
	if .Scene_Reflection not_in skip { l.scene_reflection = p.scene_reflection }
	if .Env_Neutral not_in skip { l.env_neutral = p.env_neutral }
	if .Saturation not_in skip { l.saturation = p.saturation }
	if .Camera_Back not_in skip { l.camera_back = p.camera_back }
	if .Camera_Height not_in skip { l.camera_height = p.camera_height }
	if .Camera_Ahead not_in skip { l.camera_ahead = p.camera_ahead }
	if .Dyn_Refl not_in skip { l.dyn_refl = p.dyn_refl > 0.5 }
	if .Dyn_Refl_Face not_in skip { l.dyn_refl_face = int(p.dyn_refl_face) }
	if .Dyn_Refl_Rate not_in skip { l.dyn_refl_rate = p.dyn_refl_rate }
	if .Dyn_Refl_Dist not_in skip { l.dyn_refl_dist = p.dyn_refl_dist }
	if .Dyn_Refl_Exposure not_in skip { l.dyn_refl_exposure = p.dyn_refl_exposure }
	if .Car_Attitude not_in skip { l.car_attitude = p.car_attitude }
}

// Parse "key = value" lines (# comments). Starts from base so
// missing keys keep current values; any malformed known line
// fails the whole parse (caller keeps previous params).
graphics_params_parse :: proc(text: string,
		base: Graphics_Params) -> (Graphics_Params, bool) {
	p := base
	for line in strings.split_lines(text, context.temp_allocator) {
		s := strings.trim_space(line)
		if s == "" || strings.has_prefix(s, "#") { continue }
		eq := strings.index(s, "=")
		if eq < 0 { return base, false }
		key := strings.trim_space(s[:eq])
		val, ok := strconv.parse_f32(strings.trim_space(s[eq + 1:]))
		if !ok { return base, false }
		switch key {
		case "reflections": p.reflections = val
		case "refl_car_weight": p.refl_car_weight = val
		case "fresnel_mix": p.fresnel_mix = val
		case "glass_factor": p.glass_factor = val
		case "car_saturation": p.car_saturation = val
		case "blob_scale": p.blob_scale = val
		case "blob_alpha": p.blob_alpha = val
		case "blob_offset": p.blob_offset = val
		case "blob_softness": p.blob_softness = val
		case "shadow_strength": p.shadow_strength = val
		case "sky_saturation": p.sky_saturation = val
		case "exposure": p.exposure = val
		case "temperature": p.temperature = val
		case "height_fog": p.height_fog = val
		case "bloom": p.bloom = val
		case "material_grade": p.material_grade = val
		case "paint_flake": p.paint_flake = val
		case "clearcoat": p.clearcoat = val
		case "env_sharpness": p.env_sharpness = val
		case "taillight_glow": p.taillight_glow = val
		case "blob_margin_x": p.blob_margin_x = val
		case "blob_margin_y": p.blob_margin_y = val
		case "env_tint": p.env_tint = val
		case "dashboard": p.dashboard = val
		case "dashboard_scale": p.dashboard_scale = val
		case "dashboard_alpha": p.dashboard_alpha = val
		case "touch_ui": p.touch_ui = val
		case "touch_scale": p.touch_scale = val
		case "touch_alpha": p.touch_alpha = val
		case "render_scale": p.render_scale = val
		case "env_ibl": p.env_ibl = val
		case "road_reflection": p.road_reflection = val
		case "scene_specular": p.scene_specular = val
		case "cloud_cover": p.cloud_cover = val
		case "cloud_opacity": p.cloud_opacity = val
		case "cloud_scale": p.cloud_scale = val
		case "cloud_softness": p.cloud_softness = val
		case "sun_strength": p.sun_strength = val
		case "ambient_floor": p.ambient_floor = val
		case "ao_strength": p.ao_strength = val
		case "coat_strength": p.coat_strength = val
		case "scene_reflection": p.scene_reflection = val
		case "env_neutral": p.env_neutral = val
		case "saturation": p.saturation = val
		case "camera_back": p.camera_back = val
		case "camera_height": p.camera_height = val
		case "camera_ahead": p.camera_ahead = val
		case "dyn_refl": p.dyn_refl = val
		case "dyn_refl_face": p.dyn_refl_face = val
		case "dyn_refl_rate": p.dyn_refl_rate = val
		case "dyn_refl_dist": p.dyn_refl_dist = val
		case "dyn_refl_exposure": p.dyn_refl_exposure = val
		case "car_attitude": p.car_attitude = val
		case:
			fmt.eprintf("[graphics] unknown cfg key %q ignored\n", key)
		}
	}
	// Sanity ranges: a typo must not blow out the frame.
	p.reflections = clamp(p.reflections, 0, 2)
	p.refl_car_weight = clamp(p.refl_car_weight, 0, 3)
	p.fresnel_mix = clamp(p.fresnel_mix, 0, 1)
	p.glass_factor = clamp(p.glass_factor, 0, 1)
	p.car_saturation = clamp(p.car_saturation, 0, 3)
	p.blob_scale = clamp(p.blob_scale, 0.2, 3)
	p.blob_alpha = clamp(p.blob_alpha, 0, 2)
	p.blob_offset = clamp(p.blob_offset, 0, 5)
	p.blob_softness = clamp(p.blob_softness, 0, 1)
	p.shadow_strength = clamp(p.shadow_strength, 0, 1)
	p.sky_saturation = clamp(p.sky_saturation, 0, 4)
	p.exposure = clamp(p.exposure, 0.1, 3)
	p.temperature = clamp(p.temperature, -1, 1)
	p.height_fog = clamp(p.height_fog, 0, 2)
	p.bloom = clamp(p.bloom, 0, 2)
	p.material_grade = clamp(p.material_grade, 0, 2)
	p.paint_flake = clamp(p.paint_flake, 0, 2)
	p.clearcoat = clamp(p.clearcoat, 0, 3)
	p.env_sharpness = clamp(p.env_sharpness, 0, 3)
	p.taillight_glow = clamp(p.taillight_glow, 0, 2)
	p.blob_margin_x = clamp(p.blob_margin_x, 1, 2.5)
	p.blob_margin_y = clamp(p.blob_margin_y, 1, 2.5)
	p.env_tint = clamp(p.env_tint, 0, 5)
	p.dashboard = clamp(p.dashboard, 0, 1)
	p.dashboard_scale = clamp(p.dashboard_scale, 0.5, 2)
	p.dashboard_alpha = clamp(p.dashboard_alpha, 0, 1)
	p.touch_ui = clamp(p.touch_ui, 0, 2)
	p.touch_scale = clamp(p.touch_scale, 0.6, 1.6)
	p.touch_alpha = clamp(p.touch_alpha, 0, 1)
	p.render_scale = clamp(p.render_scale, 0.5, 1)
	p.env_ibl = clamp(p.env_ibl, 0, 2)
	p.road_reflection = clamp(p.road_reflection, 0, 3)
	p.scene_specular = clamp(p.scene_specular, 0, 3)
	p.cloud_cover = clamp(p.cloud_cover, 0, 1)
	p.cloud_opacity = clamp(p.cloud_opacity, 0, 1)
	p.cloud_scale = clamp(p.cloud_scale, 0.2, 4)
	p.cloud_softness = clamp(p.cloud_softness, 0.02, 1)
	p.sun_strength = clamp(p.sun_strength, 0, 3)
	p.ambient_floor = clamp(p.ambient_floor, 0, 0.5)
	p.ao_strength = clamp(p.ao_strength, 0.05, 2)
	p.coat_strength = clamp(p.coat_strength, 0, 2)
	p.scene_reflection = clamp(p.scene_reflection, 0, 2)
	p.env_neutral = clamp(p.env_neutral, 0, 1)
	p.saturation = clamp(p.saturation, 0, 2)
	p.camera_back = clamp(p.camera_back, 3, 14)
	p.camera_height = clamp(p.camera_height, 1, 6)
	p.camera_ahead = clamp(p.camera_ahead, 2, 20)
	p.dyn_refl = clamp(p.dyn_refl, 0, 1)
	p.dyn_refl_face = clamp(p.dyn_refl_face, 64, 512)
	p.dyn_refl_rate = clamp(p.dyn_refl_rate, 0.125, 4)
	p.dyn_refl_dist = clamp(p.dyn_refl_dist, 100, 2000)
	p.dyn_refl_exposure = clamp(p.dyn_refl_exposure, 0.25, 4)
	p.car_attitude = clamp(p.car_attitude, 0, 1)
	return p, true
}

Graphics_Watcher :: struct {
	enabled:      bool,
	path:         string,
	last_mtime:   time.Time,
	have_stat:    bool,
	params:       Graphics_Params,
	reload_count: int,
	fail_count:   int,
}

// Initial load: missing file is fine (defaults stay); present
// file applies under CLI overrides.
graphics_watcher_init :: proc(w: ^Graphics_Watcher, path: string,
		l: ^Lighting, skip: bit_set[Graphics_Field]) {
	w.enabled = true
	w.path = strings.clone(path)
	w.params = graphics_params_from_lighting(l)
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		fmt.printf("[graphics] no %s, using defaults (create it to tune live)\n", path)
		return
	}
	if p, ok := graphics_params_parse(string(data), w.params); ok {
		w.params = p
		graphics_params_apply(l, p, skip)
		fmt.printf("[graphics] loaded %s: reflections=%.2f refl_car_weight=%.2f fresnel=%.2f\n",
			path, p.reflections, p.refl_car_weight, p.fresnel_mix)
	} else {
		fmt.eprintf("[graphics] %s malformed, keeping defaults\n", path)
	}
	if mtime, merr := os.modification_time_by_path(path); merr == nil {
		w.last_mtime = mtime
		w.have_stat = true
	}
}

// Per-frame mtime poll; changed cfg re-applies live. Parse
// failure keeps previous params (backend solid first).
graphics_watcher_poll :: proc(w: ^Graphics_Watcher, l: ^Lighting,
		skip: bit_set[Graphics_Field]) {
	if !w.enabled { return }
	mtime, err := os.modification_time_by_path(w.path)
	if err != nil { return }
	if w.have_stat && mtime == w.last_mtime { return }
	w.last_mtime = mtime
	w.have_stat = true
	data, rerr := os.read_entire_file(w.path, context.temp_allocator)
	if rerr != nil { return }
	p, ok := graphics_params_parse(string(data), w.params)
	if !ok {
		w.fail_count += 1
		fmt.eprintf("[graphics] %s malformed, keeping previous params\n", w.path)
		return
	}
	w.params = p
	graphics_params_apply(l, p, skip)
	w.reload_count += 1
	fmt.printf("[graphics] reload #%d %s: reflections=%.2f refl_car_weight=%.2f fresnel=%.2f glass=%.2f car_sat=%.2f blob=%.2f/%.2f\n",
		w.reload_count, w.path, p.reflections, p.refl_car_weight,
		p.fresnel_mix, p.glass_factor, p.car_saturation,
		p.blob_scale, p.blob_alpha)
}

graphics_watcher_shutdown :: proc(w: ^Graphics_Watcher) {
	delete(w.path)
	w.enabled = false
}
