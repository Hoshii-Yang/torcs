#version 450
// Vulkan sky vertex shader; GL twin sky_gl.vert. Far-plane z = w in GL
// NDC terms becomes z = w in Vulkan clip after the remap below.
layout(location = 0) in vec3 pos;
layout(location = 1) in vec3 color;
layout(location = 2) in vec2 uv;
layout(location = 3) in vec3 normal;
layout(push_constant) uniform Push {
	mat4 u_mvp;
	vec4 u_model_pos_yaw;
	vec4 u_mat_amb;
	vec4 u_mat_emis_flags;
	vec4 u_mat_spec;
} push;
layout(location = 0) out vec2 v_uv;
layout(location = 1) out vec3 v_dir;
void main() {
	v_uv = uv;
	v_dir = pos;
	vec4 clip = push.u_mvp * vec4(pos, 1.0);
	gl_Position = vec4(clip.x, -clip.y, clip.w, clip.w);
}
