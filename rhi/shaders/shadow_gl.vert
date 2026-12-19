#version 450 core
// Shadow depth vertex shader (GL): light-space transform only.
layout(location=0) in vec3 pos;
layout(location=1) in vec3 color;
layout(location=2) in vec2 uv;
layout(location=3) in vec3 normal;
uniform mat4 u_mvp;
out vec2 v_uv;
void main() {
	v_uv = uv;
	gl_Position = u_mvp * vec4(pos, 1.0);
}
