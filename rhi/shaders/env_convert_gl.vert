#version 450 core
// Env_Convert vertex shader (GL). Vulkan twin: env_convert.vert.
// Unit quad (pos in [-0.5,0.5], uv in [-1,1]) with mvp=scale(2).
layout(location=0) in vec3 pos;
layout(location=1) in vec3 color;
layout(location=2) in vec2 uv;
layout(location=3) in vec3 normal;
uniform mat4 u_mvp;
uniform vec4 u_mat_amb;
uniform vec4 u_mat_spec;
out vec2 v_uv;
void main() {
	v_uv = uv;
	gl_Position = u_mvp * vec4(pos, 1.0);
}
