#version 450 core
// Client fragment shader (GL): unlit (HUD/menu) or lit (sun + ambient +
// material amb/emis/spec + shadow map PCF + distance fog), selected by
// flag bit 2 of u_mat_emis_flags.w (bit0 use_tex, bit1 alpha_test).
in vec3 v_color;
in vec2 v_uv;
in vec3 v_normal;
in vec3 v_world_pos;
uniform sampler2D u_tex;
uniform sampler2D u_shadow;
uniform sampler2D u_shadow_far;
uniform sampler2D u_env;
uniform vec4 u_mat_amb;        // rgb ambient coeff, w shininess
uniform vec4 u_mat_emis_flags; // rgb emissive, w packed flags (float int)
uniform vec4 u_mat_spec;       // rgb specular coeff
uniform mat4 u_light_vp;
uniform vec4 u_sun_dir;        // xyz toward sun, w shadow enabled
uniform vec4 u_sun_color;      // rgb diffuse, w shadow strength
uniform vec4 u_ambient;        // rgb ambient light, w fog enabled
uniform vec4 u_fog_color;
uniform vec4 u_fog_params;     // start, end, shadow texel size, depth bias
uniform vec4 u_cam_pos;
out vec4 frag;

// Phase 13 colour grade: ACES filmic approximation (Narkowicz) +
// exposure + temperature tint. u_grade = (on, exposure, temp, height fog).
uniform vec4 u_grade;
uniform mat4 u_light_vp_far;
uniform vec4 u_cascade; // split end, blend width, far texel, bloom
uniform vec4 u_env_params; // reflection strength, max env lod
vec3 apply_grade(vec3 c) {
	if (u_grade.x < 0.5) return c;
	c *= max(u_grade.y, 0.01);
	c *= vec3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
	c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	return c;
}

// Phase 14 dual-cascade CSM (see docs/SHADER_CASES_REPORT.md):
// near cascade radius 36m keeps contact shadows crisp, far cascade
// radius ~170m covers the mid-field; smooth blend across the split
// hides the seam (standard CSM practice, GPU Gems 3 lambda scheme
// reduced to two fixed cascades for a chase camera).
float shadow_cascade(mat4 vp, sampler2D map, vec3 world_pos, vec3 n,
		float texel, float bias, out bool inside) {
	vec4 lp = vp * vec4(world_pos + n * 0.03, 1.0);
	vec3 proj = lp.xyz / lp.w;
	vec2 suv = proj.xy * 0.5 + 0.5;
	float depth = proj.z * 0.5 + 0.5;
	inside = suv.x >= 0.0 && suv.x <= 1.0 && suv.y >= 0.0 &&
		suv.y <= 1.0 && depth <= 1.0;
	if (!inside) return 1.0;
	float lit = 0.0;
	for (int dy = -1; dy <= 1; dy++)
		for (int dx = -1; dx <= 1; dx++) {
			float d = texture(map, suv + vec2(dx, dy) * texel).r;
			lit += (depth - bias <= d) ? 1.0 : 0.0;
		}
	return mix(1.0 - u_sun_color.w, 1.0, lit / 9.0);
}

float shadow_factor(vec3 world_pos, vec3 n) {
	if (u_sun_dir.w < 0.5) return 1.0;
	bool in_near;
	float near_f = shadow_cascade(u_light_vp, u_shadow, world_pos, n,
		u_fog_params.z, u_fog_params.w, in_near);
	if (u_cascade.z <= 0.0) return near_f; // far cascade disabled
	float dist = length(u_cam_pos.xyz - world_pos);
	float blend = smoothstep(u_cascade.x - u_cascade.y,
		u_cascade.x + u_cascade.y, dist);
	if (blend <= 0.0 && in_near) return near_f;
	bool in_far;
	float far_f = shadow_cascade(u_light_vp_far, u_shadow_far,
		world_pos, n, u_cascade.z, u_fog_params.w * 4.0, in_far);
	if (!in_near) return far_f;
	return mix(near_f, far_f, blend);
}

// Phase 14 procedural road detail: two-scale value noise on world XZ
// for up-facing lit surfaces, fading with distance. Breaks up the
// flat 256px asphalt tiling near the car at near-zero cost.
float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float vnoise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash12(i), hash12(i + vec2(1, 0)), f.x),
		mix(hash12(i + vec2(0, 1)), hash12(i + vec2(1, 1)), f.x), f.y);
}

void main() {
	int flags = int(u_mat_emis_flags.w + 0.5);
	bool use_tex = (flags & 1) != 0;
	bool alpha_test = (flags & 2) != 0;
	bool lit_mode = (flags & 4) != 0;
	vec3 albedo = v_color;
	float a = 1.0;
	if (use_tex) {
		vec4 t = texture(u_tex, v_uv);
		if (alpha_test && t.a < 0.5) discard;
		albedo = t.rgb;
		a = t.a;
	}
	vec3 c;
	if (!lit_mode) {
		// Legacy unlit: textured draws ignore vertex colour (scene
		// chunks carried white), untextured use it directly.
		c = albedo;
	} else {
		vec3 n = normalize(v_normal);
		if (!gl_FrontFacing) n = -n;
		if (n.z > 0.85) {
			float dcam = length(u_cam_pos.xyz - v_world_pos);
			float fade = clamp(1.0 - dcam / 90.0, 0.0, 1.0);
			float det = vnoise(v_world_pos.xy * 2.7) * 0.6 +
				vnoise(v_world_pos.xy * 11.0) * 0.4;
			albedo *= mix(1.0, 0.90 + 0.20 * det, fade);
		}
		vec3 diffuse_rgb = use_tex ? v_color : vec3(1.0);
		float ndl = max(dot(n, u_sun_dir.xyz), 0.0);
		float shadow = shadow_factor(v_world_pos, n);
		c = albedo * (u_mat_emis_flags.rgb + u_mat_amb.rgb * u_ambient.rgb)
			+ albedo * diffuse_rgb * u_sun_color.rgb * (ndl * shadow);
		vec3 view_dir = normalize(u_cam_pos.xyz - v_world_pos);
		vec3 h = normalize(u_sun_dir.xyz + view_dir);
		float spec = pow(max(dot(n, h), 0.0), max(u_mat_amb.w, 1.0));
		c += u_mat_spec.rgb * u_sun_color.rgb * (spec * shadow * step(0.0, ndl));

		// Phase 15 GT-style baked reflections: static equirect env
		// map (generated per track/time-of-day, never re-rendered),
		// roughness picks the mip level, Fresnel boosts grazing
		// angles. u_mat_spec.w = material reflectivity (car paint
		// high, asphalt low). Added before fog/tonemap.
		if (u_env_params.x > 0.0 && u_mat_spec.w > 0.0) {
			vec3 rdir = reflect(-view_dir, n);
			vec2 euv = vec2(atan(rdir.y, rdir.x) * 0.15915494 + 0.5,
				acos(clamp(rdir.z, -1.0, 1.0)) * 0.31830989);
			float rough = clamp(1.0 - log2(max(u_mat_amb.w, 1.0)) / 7.0,
				0.05, 1.0);
			vec3 env = textureLod(u_env, euv, rough * u_env_params.y).rgb;
			float fres = 0.04 + 0.96 * pow(1.0 - max(dot(n, view_dir), 0.0), 5.0);
			float f = mix(fres, 1.0, u_mat_spec.w * 0.55);
			vec3 tint = mix(vec3(1.0), albedo * 1.6, u_mat_spec.w * 0.35);
			c += env * tint * (u_env_params.x * u_mat_spec.w * f *
				(0.55 + 0.45 * shadow));
		}
		if (u_ambient.w > 0.5) {
			float dist = length(u_cam_pos.xyz - v_world_pos);
			float f = clamp((dist - u_fog_params.x) /
				max(u_fog_params.y - u_fog_params.x, 1.0), 0.0, 1.0);
			// Height fog: denser near/below camera height, thins above.
			float hf = exp(-max(v_world_pos.z - u_cam_pos.z, 0.0) / 40.0);
			f = clamp(f * (1.0 + u_grade.w * hf), 0.0, 1.0);
			c = mix(c, u_fog_color.rgb, f);
		}
	}
	// HUD/menu (unlit) skip the grade to stay readable/exact.
	if (lit_mode) c = apply_grade(c);
	frag = vec4(c, a);
}
