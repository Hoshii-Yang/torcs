#version 450
// Vulkan fragment shader for the client (GL twin lives in client/main.odin).
// SPIR-V is hand-assembled by tools/spirv/gen_spirv.py because the dev
// machine has no glslc; this source is the reference for regeneration.
layout(location = 0) in vec3 v_color;
layout(location = 1) in vec2 v_uv;
layout(set = 0, binding = 0) uniform sampler2D u_tex;
layout(push_constant) uniform Push {
	mat4 u_mvp;
	int u_use_tex;
	int u_alpha_test;
} push;
layout(location = 0) out vec4 frag;
void main() {
	vec3 c = v_color;
	float a = 1.0;
	if (push.u_use_tex != 0) {
		vec4 t = texture(u_tex, v_uv);
		if (push.u_alpha_test != 0 && t.a < 0.5) discard;
		c *= t.rgb;
		a = t.a;
	}
	frag = vec4(c, a);
}
