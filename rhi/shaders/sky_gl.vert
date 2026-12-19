#version 450 core
// Sky vertex shader (GL): panorama cylinder / gradient dome centred on
// the camera (client passes rotation-only view in u_mvp), pushed to the
// far plane via z = w. Depth test LEQUAL + no depth write in pipeline.
layout(location=0) in vec3 pos;
layout(location=1) in vec3 color;
layout(location=2) in vec2 uv;
layout(location=3) in vec3 normal;
uniform mat4 u_mvp;
out vec2 v_uv;
out vec3 v_dir;
void main() {
	v_uv = uv;
	v_dir = pos;
	vec4 clip = u_mvp * vec4(pos, 1.0);
	gl_Position = vec4(clip.x, clip.y, clip.w, clip.w);
}
