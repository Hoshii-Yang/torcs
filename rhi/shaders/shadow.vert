#version 450
// Vulkan shadow depth vertex shader; GL twin shadow_gl.vert. The light
// VP is GL-NDC; clip remap matches the client shader so sampled depth
// (proj.z*0.5+0.5 in client.frag) lines up.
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
	gl_Position = vec4(clip.x, -clip.y, 0.5 * clip.z + 0.5 * clip.w, clip.w);
}
