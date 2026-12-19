#version 450 core
// Client vertex shader (GL). Vulkan twin: client.vert (push constants +
// frame UBO instead of plain uniforms; same math).
layout(location=0) in vec3 pos;
layout(location=1) in vec3 color;
layout(location=2) in vec2 uv;
layout(location=3) in vec3 normal;
uniform mat4 u_mvp;
uniform vec4 u_model_pos_yaw; // xyz world offset, w yaw (rad, rotz only)
out vec3 v_color;
out vec2 v_uv;
out vec3 v_normal;
out vec3 v_world_pos;
void main() {
	v_color = color;
	v_uv = uv;
	float c = cos(u_model_pos_yaw.w);
	float s = sin(u_model_pos_yaw.w);
	v_world_pos = vec3(c * pos.x - s * pos.y, s * pos.x + c * pos.y, pos.z)
		+ u_model_pos_yaw.xyz;
	v_normal = vec3(c * normal.x - s * normal.y, s * normal.x + c * normal.y, normal.z);
	gl_Position = u_mvp * vec4(pos, 1.0);
}
