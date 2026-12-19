#version 450
// Vulkan shadow depth fragment shader; GL twin shadow_gl.frag.
layout(location = 0) in vec2 v_uv;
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
void main() {
	int flags = int(push.u_mat_emis_flags.w + 0.5);
	if ((flags & 3) == 3 && texture(u_tex, v_uv).a < 0.5) discard;
	frag = vec4(1.0);
}
