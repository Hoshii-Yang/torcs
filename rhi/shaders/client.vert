#version 450
// Vulkan vertex shader for the client (GL twin lives in client/main.odin).
// SPIR-V is hand-assembled by tools/spirv/gen_spirv.py because the dev
// machine has no glslc; this source is the reference for regeneration.
layout(location = 0) in vec3 pos;
layout(location = 1) in vec3 color;
layout(location = 2) in vec2 uv;
layout(push_constant) uniform Push {
	mat4 u_mvp;
	int u_use_tex;
	int u_alpha_test;
} push;
layout(location = 0) out vec3 v_color;
layout(location = 1) out vec2 v_uv;
void main() {
	v_color = color;
	v_uv = uv;
	vec4 clip = push.u_mvp * vec4(pos, 1.0);
	// GL NDC -> Vulkan clip: y negated, z remapped [-1,1] -> [0,1].
	gl_Position = vec4(clip.x, -clip.y, 0.5 * clip.z + 0.5 * clip.w, clip.w);
}
