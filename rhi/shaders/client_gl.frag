#version 450 core
// Client fragment shader (GL): unlit (HUD/menu) or lit (sun + ambient +
// material amb/emis/spec + shadow map PCF + distance fog), selected by
// flag bit 2 of u_mat_emis_flags.w (bit0 use_tex, bit1 alpha_test).
in vec3 v_color;
in vec2 v_uv;
in vec3 v_normal;
in vec3 v_world_pos;
uniform sampler2D u_tex;
uniform sampler2D u_shadow;
uniform vec4 u_mat_amb;        // rgb ambient coeff, w shininess
uniform vec4 u_mat_emis_flags; // rgb emissive, w packed flags (float int)
uniform vec4 u_mat_spec;       // rgb specular coeff
uniform mat4 u_light_vp;
uniform vec4 u_sun_dir;        // xyz toward sun, w shadow enabled
uniform vec4 u_sun_color;      // rgb diffuse, w shadow strength
uniform vec4 u_ambient;        // rgb ambient light, w fog enabled
uniform vec4 u_fog_color;
uniform vec4 u_fog_params;     // start, end, shadow texel size, depth bias
uniform vec4 u_cam_pos;
out vec4 frag;

// Phase 13 colour grade: ACES filmic approximation (Narkowicz) +
// exposure + temperature tint. u_grade = (on, exposure, temp, height fog).
uniform vec4 u_grade;
vec3 apply_grade(vec3 c) {
	if (u_grade.x < 0.5) return c;
	c *= max(u_grade.y, 0.01);
	c *= vec3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
	c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	return c;
}

float shadow_factor(vec3 world_pos, vec3 n) {
	if (u_sun_dir.w < 0.5) return 1.0;
	vec4 lp = u_light_vp * vec4(world_pos + n * 0.05, 1.0);
	vec3 proj = lp.xyz / lp.w;
	vec2 suv = proj.xy * 0.5 + 0.5;
	float depth = proj.z * 0.5 + 0.5;
	if (suv.x < 0.0 || suv.x > 1.0 || suv.y < 0.0 || suv.y > 1.0 || depth > 1.0)
		return 1.0;
	float bias = u_fog_params.w;
	float texel = u_fog_params.z;
	float lit = 0.0;
	for (int dy = -1; dy <= 1; dy++)
		for (int dx = -1; dx <= 1; dx++) {
			float d = texture(u_shadow, suv + vec2(dx, dy) * texel).r;
			lit += (depth - bias <= d) ? 1.0 : 0.0;
		}
	lit /= 9.0;
	return mix(1.0 - u_sun_color.w, 1.0, lit);
}

void main() {
	int flags = int(u_mat_emis_flags.w + 0.5);
	bool use_tex = (flags & 1) != 0;
	bool alpha_test = (flags & 2) != 0;
	bool lit_mode = (flags & 4) != 0;
	vec3 albedo = v_color;
	float a = 1.0;
	if (use_tex) {
		vec4 t = texture(u_tex, v_uv);
		if (alpha_test && t.a < 0.5) discard;
		albedo = t.rgb;
		a = t.a;
	}
	vec3 c;
	if (!lit_mode) {
		// Legacy unlit: textured draws ignore vertex colour (scene
		// chunks carried white), untextured use it directly.
		c = albedo;
	} else {
		vec3 n = normalize(v_normal);
		if (!gl_FrontFacing) n = -n;
		vec3 diffuse_rgb = use_tex ? v_color : vec3(1.0);
		float ndl = max(dot(n, u_sun_dir.xyz), 0.0);
		float shadow = shadow_factor(v_world_pos, n);
		c = albedo * (u_mat_emis_flags.rgb + u_mat_amb.rgb * u_ambient.rgb)
			+ albedo * diffuse_rgb * u_sun_color.rgb * (ndl * shadow);
		vec3 view_dir = normalize(u_cam_pos.xyz - v_world_pos);
		vec3 h = normalize(u_sun_dir.xyz + view_dir);
		float spec = pow(max(dot(n, h), 0.0), max(u_mat_amb.w, 1.0));
		c += u_mat_spec.rgb * u_sun_color.rgb * (spec * shadow * step(0.0, ndl));
		if (u_ambient.w > 0.5) {
			float dist = length(u_cam_pos.xyz - v_world_pos);
			float f = clamp((dist - u_fog_params.x) /
				max(u_fog_params.y - u_fog_params.x, 1.0), 0.0, 1.0);
			// Height fog: denser near/below camera height, thins above.
			float hf = exp(-max(v_world_pos.z - u_cam_pos.z, 0.0) / 40.0);
			f = clamp(f * (1.0 + u_grade.w * hf), 0.0, 1.0);
			c = mix(c, u_fog_color.rgb, f);
		}
	}
	// HUD/menu (unlit) skip the grade to stay readable/exact.
	if (lit_mode) c = apply_grade(c);
	frag = vec4(c, a);
}
