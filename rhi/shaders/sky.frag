#version 450
// Vulkan sky fragment shader; GL twin sky_gl.frag.
layout(location = 0) in vec2 v_uv;
layout(location = 1) in vec3 v_dir;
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
	vec4 u_env_params; // z = sky saturation (Phase 16)
} frame;
layout(set = 1, binding = 1) uniform sampler2D u_shadow;
layout(set = 1, binding = 2) uniform sampler2D u_shadow_far;
layout(push_constant) uniform Push {
	mat4 u_mvp;
	vec4 u_model_pos_yaw;
	vec4 u_mat_amb;
	vec4 u_mat_emis_flags;
	vec4 u_mat_spec;
} push;
layout(location = 0) out vec4 frag;
void main() {
	int flags = int(push.u_mat_emis_flags.w + 0.5);
	vec3 c;
	if ((flags & 1) != 0) {
		c = texture(u_tex, v_uv).rgb;
		float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
		c = clamp(mix(vec3(luma), c, max(frame.u_env_params.z, 0.0)), 0.0, 1.0);
		float k = clamp(frame.u_env_params.z - 1.0, 0.0, 1.0);
		c = clamp(c * vec3(1.0 - 0.32 * k, 1.0 - 0.12 * k, 1.0 + 0.28 * k) * (1.0 - 0.22 * k), 0.0, 1.0);
	} else {
		float h = normalize(v_dir).z;
		float t = pow(clamp(h, 0.0, 1.0), 0.55);
		c = mix(frame.u_sky_horizon.rgb, frame.u_sky_zenith.rgb, t);
		if (h < 0.0) c = frame.u_sky_horizon.rgb * (1.0 + h * 0.35);
	}
	if (frame.u_cascade.w > 0.0) {
		float mu = max(dot(normalize(v_dir),
			normalize(frame.u_sun_dir.xyz)), 0.0);
		float disc = pow(mu, 600.0) * 2.4;
		float halo = pow(mu, 10.0) * 0.30 + pow(mu, 90.0) * 0.55;
		c += frame.u_sun_color.rgb * (disc + halo) * frame.u_cascade.w;
	}
	if (frame.u_grade.x > 0.5) {
		c *= max(frame.u_grade.y, 0.01);
		c *= vec3(1.0 + 0.08 * frame.u_grade.z, 1.0, 1.0 - 0.08 * frame.u_grade.z);
		c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	}
	frag = vec4(c, 1.0);
}
