#version 450
// Vulkan env_convert vertex shader; GL twin env_convert_gl.vert.
// Unit quad (pos in [-0.5,0.5], uv in [-1,1]) with mvp=scale(2).
// Same vertex/push-constant layout as client.vert.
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
void main() {
	v_uv = uv;
	vec4 clip = push.u_mvp * vec4(pos, 1.0);
	// GL NDC -> Vulkan clip: y negated, z remapped [-1,1] -> [0,1].
	gl_Position = vec4(clip.x, -clip.y, 0.5 * clip.z + 0.5 * clip.w, clip.w);
}
