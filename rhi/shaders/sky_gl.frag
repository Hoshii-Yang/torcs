#version 450 core
// Sky fragment shader (GL): official background-sky.png panorama when
// flag bit0 set, else horizon->zenith gradient (horizon = fog colour so
// distance fog blends into the sky seamlessly).
in vec2 v_uv;
in vec3 v_dir;
uniform sampler2D u_tex;
uniform vec4 u_mat_emis_flags; // w packed flags: bit0 use_tex
uniform vec4 u_sky_horizon;
uniform vec4 u_sky_zenith;
out vec4 frag;
void main() {
	int flags = int(u_mat_emis_flags.w + 0.5);
	vec3 c;
	if ((flags & 1) != 0) {
		c = texture(u_tex, v_uv).rgb;
	} else {
		float h = normalize(v_dir).z;
		float t = pow(clamp(h, 0.0, 1.0), 0.55);
		c = mix(u_sky_horizon.rgb, u_sky_zenith.rgb, t);
		if (h < 0.0) c = u_sky_horizon.rgb * (1.0 + h * 0.35);
	}
	frag = vec4(c, 1.0);
}
