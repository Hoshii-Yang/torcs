#version 450 core
// Shadow depth fragment shader (GL): alpha-test discard so tree /
// fence casters punch holes in their shadows; otherwise depth only.
in vec2 v_uv;
uniform sampler2D u_tex;
uniform vec4 u_mat_emis_flags; // w packed flags: bit0 use_tex, bit1 alpha_test
out vec4 frag;
void main() {
	int flags = int(u_mat_emis_flags.w + 0.5);
	if ((flags & 3) == 3 && texture(u_tex, v_uv).a < 0.5) discard;
	frag = vec4(1.0);
}
