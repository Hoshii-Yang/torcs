#version 450
// Vulkan client vertex shader. GL twin: client_gl.vert (plain uniforms;
// here per-draw data is push constants, per-frame data is the Frame UBO
// at set 1 binding 0, shadow map at set 1 binding 1, diffuse texture at
// set 0 binding 0). SPIR-V compiled by tools/spirv/gen_spirv.py (glslang).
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
layout(location = 0) out vec3 v_color;
layout(location = 1) out vec2 v_uv;
layout(location = 2) out vec3 v_normal;
layout(location = 3) out vec3 v_world_pos;
void main() {
	v_color = color;
	v_uv = uv;
	float c = cos(push.u_model_pos_yaw.w);
	float s = sin(push.u_model_pos_yaw.w);
	v_world_pos = vec3(c * pos.x - s * pos.y, s * pos.x + c * pos.y, pos.z)
		+ push.u_model_pos_yaw.xyz;
	v_normal = vec3(c * normal.x - s * normal.y, s * normal.x + c * normal.y, normal.z);
	vec4 clip = push.u_mvp * vec4(pos, 1.0);
	// GL NDC -> Vulkan clip: y negated, z remapped [-1,1] -> [0,1].
	gl_Position = vec4(clip.x, -clip.y, 0.5 * clip.z + 0.5 * clip.w, clip.w);
}
