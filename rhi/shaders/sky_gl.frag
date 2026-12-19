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
uniform vec4 u_grade;
uniform vec4 u_sun_dir;
uniform vec4 u_sun_color;
uniform vec4 u_cascade; // w = bloom (sun glow) intensity
uniform vec4 u_env_params; // z = sky saturation (Phase 16)
out vec4 frag;
void main() {
	int flags = int(u_mat_emis_flags.w + 0.5);
	vec3 c;
	if ((flags & 1) != 0) {
		c = texture(u_tex, v_uv).rgb;
		// Panorama art is pale and ACES desaturates further:
		// saturate around luma for GT4-style clear sky. Gradient
		// colours are pre-calibrated on CPU, pano texels here.
		float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
		c = clamp(mix(vec3(luma), c, max(u_env_params.z, 0.0)), 0.0, 1.0);
		float k = clamp(u_env_params.z - 1.0, 0.0, 1.0);
		c = clamp(c * vec3(1.0 - 0.42 * k, 1.0 - 0.18 * k, 1.0 + 0.38 * k) * (1.0 - 0.28 * k), 0.0, 1.0);
	} else {
		float h = normalize(v_dir).z;
		float t = pow(clamp(h, 0.0, 1.0), 0.55);
		c = mix(u_sky_horizon.rgb, u_sky_zenith.rgb, t);
		if (h < 0.0) c = u_sky_horizon.rgb * (1.0 + h * 0.35);
	}
	// Phase 14 analytic sun glow (bloom substitute, see report):
	// tight disc + wide halo, Mie-like forward scattering shape.
	if (u_cascade.w > 0.0) {
		float mu = max(dot(normalize(v_dir), normalize(u_sun_dir.xyz)), 0.0);
		float disc = pow(mu, 600.0) * 2.4;
		float halo = pow(mu, 10.0) * 0.30 + pow(mu, 90.0) * 0.55;
		c += u_sun_color.rgb * (disc + halo) * u_cascade.w;
	}
	if (u_grade.x > 0.5) {
		c *= max(u_grade.y, 0.01);
		c *= vec3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
		c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	}
	frag = vec4(c, 1.0);
}
