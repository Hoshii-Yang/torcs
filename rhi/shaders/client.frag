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
} frame;
layout(set = 1, binding = 1) uniform sampler2D u_shadow;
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

float shadow_factor(vec3 world_pos, vec3 n) {
	if (frame.u_sun_dir.w < 0.5) return 1.0;
	vec4 lp = frame.u_light_vp * vec4(world_pos + n * 0.03, 1.0);
	vec3 proj = lp.xyz / lp.w;
	// Same GL-NDC light VP as the GL backend; Vulkan framebuffer row 0
	// is the top, so v flips relative to GL's bottom-origin sampling.
	vec2 suv = vec2(proj.x * 0.5 + 0.5, 0.5 - proj.y * 0.5);
	float depth = proj.z * 0.5 + 0.5;
	if (suv.x < 0.0 || suv.x > 1.0 || suv.y < 0.0 || suv.y > 1.0 || depth > 1.0)
		return 1.0;
	float bias = frame.u_fog_params.w;
	float texel = frame.u_fog_params.z;
	float lit = 0.0;
	for (int dy = -1; dy <= 1; dy++)
		for (int dx = -1; dx <= 1; dx++) {
			float d = texture(u_shadow, suv + vec2(dx, dy) * texel).r;
			lit += (depth - bias <= d) ? 1.0 : 0.0;
		}
	lit /= 9.0;
	return mix(1.0 - frame.u_sun_color.w, 1.0, lit);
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
		vec3 diffuse_rgb = use_tex ? v_color : vec3(1.0);
		float ndl = max(dot(n, frame.u_sun_dir.xyz), 0.0);
		float shadow = shadow_factor(v_world_pos, n);
		c = albedo * (push.u_mat_emis_flags.rgb + push.u_mat_amb.rgb * frame.u_ambient.rgb)
			+ albedo * diffuse_rgb * frame.u_sun_color.rgb * (ndl * shadow);
		vec3 view_dir = normalize(frame.u_cam_pos.xyz - v_world_pos);
		vec3 h = normalize(frame.u_sun_dir.xyz + view_dir);
		float spec = pow(max(dot(n, h), 0.0), max(push.u_mat_amb.w, 1.0));
		c += push.u_mat_spec.rgb * frame.u_sun_color.rgb * (spec * shadow * step(0.0, ndl));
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
