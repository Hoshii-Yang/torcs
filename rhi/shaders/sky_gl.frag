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
uniform vec4 u_fog_color;
uniform vec4 u_cam_pos;
uniform vec4 u_frontend; // z = overcast factor
uniform vec4 u_sky_cloud; // cover, opacity, scale, softness
out vec4 frag;
// --- procedural cloud layer (alpha 1.0.x, RR2 C line) ---
// Value-noise fbm on a sky plane (dir.xy / (h + k)): cumulus puffs
// on a clear day, stretched warm strata at dusk (sun elevation
// drives the blend, so --time dusk / low --sun get the dusk deck
// with no extra preset plumbing). GT4-level target: natural, not
// dramatic. Params: u_sky_cloud = (cover, opacity, scale,
// softness) from graphics.cfg, hot-reloaded.
float cloud_hash(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float cloud_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = cloud_hash(i);
	float b = cloud_hash(i + vec2(1.0, 0.0));
	float c = cloud_hash(i + vec2(0.0, 1.0));
	float d = cloud_hash(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
float cloud_fbm(vec2 p) {
	float v = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 4; i++) {
		v += amp * cloud_noise(p);
		p = mat2(1.6, 1.2, -1.2, 1.6) * p;
		amp *= 0.5;
	}
	return v * 1.0667; // 1 / 0.9375
}
float cloud_fbm3(vec2 p) {
	float v = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 3; i++) {
		v += amp * cloud_noise(p);
		p = mat2(1.6, 1.2, -1.2, 1.6) * p;
		amp *= 0.5;
	}
	return v * 1.1429; // 1 / 0.875
}

vec3 sky_cloud_layer(vec3 dir, vec3 base) {
	vec4 cp = u_sky_cloud; // cover, opacity, scale, softness
	if (cp.y <= 0.001 || dir.z < -0.02) return base;
	vec3 sun = normalize(u_sun_dir.xyz);
	float h = dir.z;
	float dusk = 1.0 - smoothstep(0.05, 0.45, sun.z);
	float overcast = clamp(u_frontend.z, 0.0, 1.0);
	// Sky-plane projection; +0.16 keeps the horizon finite and
	// compresses puffs toward it like a real cloud deck.
	vec2 p = dir.xy / (max(h, 0.0) + 0.16);
	// Dusk: stretch into horizontal strata.
	p *= vec2(mix(1.0, 0.50, dusk), mix(1.0, 1.35, dusk));
	p = p * (1.45 * max(cp.z, 0.05)) + u_cam_pos.xy * 0.0006;
	vec2 q = p; // no warp: keep it iGPU-light (7 noise evals)
	float n = cloud_fbm(q);
	// Sun-side sample: density gradient toward the sun shades
	// the puff (bright sun flank, blue-grey shadow flank).
	vec2 saz = sun.xy / max(length(sun.xy), 0.001);
	float ns = cloud_fbm3(q + saz * 0.35);
	float cover = clamp(cp.x + dusk * 0.10, 0.0, 0.95);
	cover = mix(cover, 0.88, overcast);
	float thr = 1.0 - cover;
	float soft = max(cp.w, 0.02);
	// Slightly denser overhead, thinner at the horizon.
	float dens = smoothstep(thr - 0.28 * soft, thr + 0.30 * soft,
		n + (h - 0.12) * 0.10);
	dens = pow(dens, 1.05);
	float alpha = clamp(dens * cp.y * smoothstep(-0.01, 0.10, h),
		0.0, 1.0);
	if (alpha <= 0.001) return base;
	float shade = clamp(0.55 + (n - ns) * 3.6, 0.0, 1.0);
	shade = clamp(shade * 0.75 + 0.25 * smoothstep(0.05, 0.5, h),
		0.0, 1.0);
	shade = mix(shade, 0.62, overcast * 0.7); // flat diffuse deck
	// Clear: white tops, blue (not grey) shadow side so the sky
	// keeps its saturation. Dusk: warm lit faces, violet shade.
	vec3 lit = mix(vec3(1.02, 1.00, 0.98), vec3(1.04, 0.66, 0.42),
		dusk);
	vec3 shd = mix(vec3(0.62, 0.68, 0.80), vec3(0.32, 0.34, 0.50),
		dusk);
	lit = mix(lit, vec3(0.92, 0.94, 0.92), overcast);
	shd = mix(shd, vec3(0.66, 0.70, 0.68), overcast);
	vec3 cloud = mix(shd, lit, shade);
	// Forward scattering brightens thin cloud near the sun.
	float mu = clamp(dot(dir, sun), 0.0, 1.0);
	cloud += pow(mu, 6.0) * 0.30 * (1.0 - dens) *
		mix(vec3(1.0, 0.92, 0.80), vec3(1.0, 0.62, 0.36), dusk);
	// Fog fusion: cloud colour melts into the fog/horizon tint
	// near the horizon so the deck never cuts against the fog.
	vec3 fogt = mix(u_fog_color.rgb, u_sky_horizon.rgb, 0.5);
	cloud = mix(cloud, fogt,
		(1.0 - smoothstep(0.0, 0.16, h)) * 0.85);
	return mix(base, cloud, alpha);
}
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
	c = sky_cloud_layer(normalize(v_dir), c);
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
