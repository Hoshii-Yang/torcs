#version 450
// Vulkan client fragment shader; GL twin client_gl.frag has the same
// math. Flags packed in push.u_mat_emis_flags.w: bit0 use_tex,
// bit1 alpha_test, bit2 lit.
layout(location = 0) in vec3 v_color;
layout(location = 1) in vec2 v_uv;
layout(location = 2) in vec3 v_normal;
layout(location = 3) in vec3 v_world_pos;
layout(set = 0, binding = 0) uniform sampler2D u_tex;
layout(set = 1, binding = 0) uniform Frame {
	mat4 u_light_vp;
	vec4 u_sun_dir;
	vec4 u_sun_color;
	vec4 u_ambient;
	vec4 u_fog_color;
	vec4 u_fog_params;
	vec4 u_cam_pos;
	vec4 u_sky_horizon;
	vec4 u_sky_zenith;
	vec4 u_grade;
	mat4 u_light_vp_far;
	vec4 u_cascade;
	vec4 u_env_params;
} frame;
layout(set = 1, binding = 1) uniform sampler2D u_shadow;
layout(set = 1, binding = 2) uniform sampler2D u_shadow_far;
layout(set = 1, binding = 3) uniform sampler2D u_env;
layout(push_constant) uniform Push {
	mat4 u_mvp;
	vec4 u_model_pos_yaw;
	vec4 u_mat_amb;
	vec4 u_mat_emis_flags;
	vec4 u_mat_spec;
} push;
layout(location = 0) out vec4 frag;

vec3 apply_grade(vec3 c) {
	if (frame.u_grade.x < 0.5) return c;
	c *= max(frame.u_grade.y, 0.01);
	c *= vec3(1.0 + 0.08 * frame.u_grade.z, 1.0, 1.0 - 0.08 * frame.u_grade.z);
	c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	return c;
}

float shadow_cascade(mat4 vp, sampler2D map, vec3 world_pos, vec3 n,
		float texel, float bias, out bool inside) {
	vec4 lp = vp * vec4(world_pos + n * 0.03, 1.0);
	vec3 proj = lp.xyz / lp.w;
	vec2 suv = vec2(proj.x * 0.5 + 0.5, 0.5 - proj.y * 0.5);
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
	return mix(1.0 - frame.u_sun_color.w, 1.0, lit / 9.0);
}

float shadow_factor(vec3 world_pos, vec3 n) {
	if (frame.u_sun_dir.w < 0.5) return 1.0;
	bool in_near;
	float near_f = shadow_cascade(frame.u_light_vp, u_shadow, world_pos,
		n, frame.u_fog_params.z, frame.u_fog_params.w, in_near);
	if (frame.u_cascade.z <= 0.0) return near_f;
	float dist = length(frame.u_cam_pos.xyz - world_pos);
	float blend = smoothstep(frame.u_cascade.x - frame.u_cascade.y,
		frame.u_cascade.x + frame.u_cascade.y, dist);
	if (blend <= 0.0 && in_near) return near_f;
	bool in_far;
	float far_f = shadow_cascade(frame.u_light_vp_far, u_shadow_far,
		world_pos, n, frame.u_cascade.z, frame.u_fog_params.w * 4.0,
		in_far);
	if (!in_near) return far_f;
	return mix(near_f, far_f, blend);
}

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
	int flags = int(push.u_mat_emis_flags.w + 0.5);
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
		c = albedo;
	} else {
		vec3 n = normalize(v_normal);
		if (!gl_FrontFacing) n = -n;
		if (n.z > 0.85) {
			float dcam = length(frame.u_cam_pos.xyz - v_world_pos);
			float fade = clamp(1.0 - dcam / 90.0, 0.0, 1.0);
			float det = vnoise(v_world_pos.xy * 2.7) * 0.6 +
				vnoise(v_world_pos.xy * 11.0) * 0.4;
			albedo *= mix(1.0, 0.90 + 0.20 * det, fade);
		}
		vec3 diffuse_rgb = use_tex ? v_color : vec3(1.0);
		float ndl = max(dot(n, frame.u_sun_dir.xyz), 0.0);
		float shadow = shadow_factor(v_world_pos, n);
		c = albedo * (push.u_mat_emis_flags.rgb + push.u_mat_amb.rgb * frame.u_ambient.rgb)
			+ albedo * diffuse_rgb * frame.u_sun_color.rgb * (ndl * shadow);
		vec3 view_dir = normalize(frame.u_cam_pos.xyz - v_world_pos);
		vec3 h = normalize(frame.u_sun_dir.xyz + view_dir);
		float spec = pow(max(dot(n, h), 0.0), max(push.u_mat_amb.w, 1.0));
		c += push.u_mat_spec.rgb * frame.u_sun_color.rgb * (spec * shadow * step(0.0, ndl));

		// Phase 15 GT-style baked reflections: static equirect env
		// map (generated per track/time-of-day, never re-rendered),
		// roughness picks the mip level, Fresnel boosts grazing
		// angles. u_mat_spec.w = material reflectivity (car paint
		// high, asphalt low). Added before fog/tonemap.
		if (frame.u_env_params.x > 0.0 && push.u_mat_spec.w > 0.0) {
			vec3 rdir = reflect(-view_dir, n);
			vec2 euv = vec2(atan(rdir.y, rdir.x) * 0.15915494 + 0.5,
				acos(clamp(rdir.z, -1.0, 1.0)) * 0.31830989);
			float rough = clamp(1.0 - log2(max(push.u_mat_amb.w, 1.0)) / 7.0,
				0.05, 1.0);
			vec3 env = textureLod(u_env, euv,
				rough * frame.u_env_params.y).rgb;
			float fres = 0.04 + 0.96 * pow(1.0 - max(dot(n, view_dir), 0.0), 5.0);
			float f = mix(fres, 1.0, push.u_mat_spec.w * 0.55);
			vec3 tint = mix(vec3(1.0), albedo * 1.6, push.u_mat_spec.w * 0.35);
			c += env * tint * (frame.u_env_params.x * push.u_mat_spec.w * f *
				(0.55 + 0.45 * shadow));
		}
		if (frame.u_ambient.w > 0.5) {
			float dist = length(frame.u_cam_pos.xyz - v_world_pos);
			float f = clamp((dist - frame.u_fog_params.x) /
				max(frame.u_fog_params.y - frame.u_fog_params.x, 1.0), 0.0, 1.0);
			float hf = exp(-max(v_world_pos.z - frame.u_cam_pos.z, 0.0) / 40.0);
			f = clamp(f * (1.0 + frame.u_grade.w * hf), 0.0, 1.0);
			c = mix(c, frame.u_fog_color.rgb, f);
		}
	}
	if (lit_mode) c = apply_grade(c);
	frag = vec4(c, a);
}
