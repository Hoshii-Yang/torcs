#version 450
// Vulkan client fragment shader; GL twin client_gl.frag has the same
// math. Flags packed in push.u_mat_emis_flags.w: bit0 use_tex,
// bit1 alpha_test, bit2 lit.
layout(location = 0) in vec3 v_color;
layout(location = 1) in vec2 v_uv;
layout(location = 2) in vec3 v_normal;
layout(location = 3) in vec3 v_world_pos;
layout(set = 0, binding = 0) uniform sampler2D u_tex;
layout(set = 1, binding = 0) uniform Frame {
	mat4 u_light_vp;
	vec4 u_sun_dir;
	vec4 u_sun_color;
	vec4 u_ambient;
	vec4 u_fog_color;
	vec4 u_fog_params;
	vec4 u_cam_pos;
	vec4 u_sky_horizon;
	vec4 u_sky_zenith;
	vec4 u_grade;
	mat4 u_light_vp_far;
	vec4 u_cascade;
	vec4 u_env_params;
	vec4 u_frontend;
	vec4 u_tune;
	vec4 u_tune2;
	vec4 u_tune3;
	vec4 u_tune4;
	vec4 u_sky_cloud;
	vec4 u_tune5;
} frame;
layout(set = 1, binding = 1) uniform sampler2D u_shadow;
layout(set = 1, binding = 2) uniform sampler2D u_shadow_far;
layout(set = 1, binding = 3) uniform sampler2D u_env;
layout(push_constant) uniform Push {
	mat4 u_mvp;
	vec4 u_model_pos_yaw;
	vec4 u_mat_amb;
	vec4 u_mat_emis_flags;
	vec4 u_mat_spec;
} push;
layout(location = 0) out vec4 frag;

vec3 apply_grade(vec3 c) {
	if (frame.u_grade.x < 0.5) return c;
	c *= max(frame.u_grade.y, 0.01);
	float gl = dot(c, vec3(0.2126, 0.7152, 0.0722));
	c = mix(vec3(gl), c, frame.u_tune5.y > 0.0 ? frame.u_tune5.y : 0.92);
	c *= vec3(1.0 + 0.08 * frame.u_grade.z, 1.0, 1.0 - 0.08 * frame.u_grade.z);
	c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	return c;
}

float shadow_cascade(mat4 vp, sampler2D map, vec3 world_pos, vec3 n,
		float texel, float bias, out bool inside) {
	vec4 lp = vp * vec4(world_pos + n * 0.015, 1.0);
	vec3 proj = lp.xyz / lp.w;
	vec2 suv = vec2(proj.x * 0.5 + 0.5, 0.5 - proj.y * 0.5);
	float depth = proj.z * 0.5 + 0.5;
	inside = suv.x >= 0.0 && suv.x <= 1.0 && suv.y >= 0.0 &&
		suv.y <= 1.0 && depth <= 1.0;
	if (!inside) return 1.0;
	float lit = 0.0;
	for (int dy = -1; dy <= 1; dy++)
		for (int dx = -1; dx <= 1; dx++) {
			float d = texture(map, suv + vec2(dx, dy) * texel).r;
			lit += (depth - bias <= d) ? 1.0 : 0.0;
		}
	return lit / 9.0;
}

float shadow_factor(vec3 world_pos, vec3 n) {
	if (frame.u_sun_dir.w < 0.5) return 1.0;
	bool in_near;
	float near_f = shadow_cascade(frame.u_light_vp, u_shadow, world_pos,
		n, frame.u_fog_params.z, frame.u_fog_params.w, in_near);
	if (frame.u_cascade.z <= 0.0) return near_f;
	float dist = length(frame.u_cam_pos.xyz - world_pos);
	float blend = smoothstep(frame.u_cascade.x - frame.u_cascade.y,
		frame.u_cascade.x + frame.u_cascade.y, dist);
	if (blend <= 0.0 && in_near) return near_f;
	bool in_far;
	float far_f = shadow_cascade(frame.u_light_vp_far, u_shadow_far,
		world_pos, n, frame.u_cascade.z, frame.u_fog_params.w * 4.0,
		in_far);
	if (!in_near) return far_f;
	return mix(near_f, far_f, blend);
}

float hash12(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}
float hash13(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}
float vnoise(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash12(i), hash12(i + vec2(1, 0)), f.x),
		mix(hash12(i + vec2(0, 1)), hash12(i + vec2(1, 1)), f.x), f.y);
}

vec3 saturate3(vec3 c, float amt) {
	float l = dot(c, vec3(0.2126, 0.7152, 0.0722));
	return clamp(mix(vec3(l), c, amt), 0.0, 1.0);
}

void main() {
	int flags = int(push.u_mat_emis_flags.w + 0.5);
	bool use_tex = (flags & 1) != 0;
	bool alpha_test = (flags & 2) != 0;
	bool lit_mode = (flags & 4) != 0;
	if ((flags & 8) != 0) {
		vec2 p = v_uv;
		float soft = clamp(frame.u_tune2.w, 0.0, 1.0);
		// alpha2 AO contact shadow, two layers: tight dark core
		// under the body + wide soft penumbra (appendix J).
		float outer = 1.0 - smoothstep(mix(0.46, 0.24, soft),
			mix(0.92, 1.05, soft), length(p));
		vec2 ip = (p - vec2(push.u_mat_amb.y, push.u_mat_amb.z)) /
			vec2(max(push.u_mat_amb.w, 0.2), max(push.u_mat_spec.x, 0.2)) * 0.72;
		float inner = 1.0 - smoothstep(mix(0.85, 0.62, soft),
			mix(1.25, 1.38, soft), length(ip));
		float ao_k = frame.u_tune4.w > 0.0 ? clamp(frame.u_tune4.w, 0.0, 2.0) : 1.0;
		float a = clamp(clamp(outer * mix(0.30, 0.55, soft) +
			inner * mix(0.92, 0.78, soft), 0.0, 0.96) *
			push.u_mat_amb.x * ao_k, 0.0, 0.97);
		frag = vec4(push.u_mat_emis_flags.rgb, a);
		return;
	}
	if ((flags & 2048) != 0) { // dashboard UI panel (alpha 1.0.2)
		frag = vec4(v_color, clamp(push.u_mat_amb.x, 0.0, 1.0));
		return;
	}
	if ((flags & 256) != 0) {
		float a = (1.0 - smoothstep(0.05, 1.0, length(v_uv))) * 0.55;
		frag = vec4(push.u_mat_emis_flags.rgb * 1.7, a);
		return;
	}
	vec3 albedo = v_color;
	float a = 1.0;
	if (use_tex) {
		vec4 t = texture(u_tex, v_uv);
		if (alpha_test && t.a < 0.5) discard;
		albedo = t.rgb;
		a = t.a;
	}
	float grade_amt = clamp(frame.u_frontend.x, 0.0, 1.0);
	bool is_car = (flags & 16) != 0;
	float albedo_lum = dot(albedo, vec3(0.2126, 0.7152, 0.0722));
	// 0.2.3 glass texel is green-cyan: g >= b. Blue paint has
	// b >> g and must stay opaque (Boxer was 78% "glass").
	float glass = (is_car && albedo.g > albedo.r + 0.10 &&
		albedo.b > albedo.r + 0.05 && albedo.g >= albedo.b - 0.03 &&
		albedo_lum < 0.85) ? 1.0 : 0.0;
	float taillight = (is_car && albedo.r > 0.45 && albedo.g < 0.12 &&
		albedo.b < 0.18) ? 1.0 : 0.0;
	// 0.1.1 shallow-black translucent glass, two passes: opaque
	// pass discards glass (interior shows), FLAG_CAR_GLASS blend
	// pass discards everything else and outputs alpha 0.60.
	bool glass_pass = (flags & 1024) != 0;
	if (is_car && lit_mode) {
		if (glass_pass && glass < 0.5) discard;
		if (!glass_pass && glass > 0.5) discard;
		if (glass_pass) {
			// alpha2 glass review: alpha 0.44 head-on (interior
			// visible) rising to 0.74 at grazing angles where the
			// env reflection takes over; classification unchanged
			// (g >= b keeps blue paint opaque).
			albedo = mix(albedo, vec3(0.100, 0.120, 0.140), 0.68);
			vec3 gn = normalize(v_normal);
			vec3 gv = normalize(frame.u_cam_pos.xyz - v_world_pos);
			float gf = pow(1.0 - max(dot(gn, gv), 0.0), 3.0);
			a = mix(0.44, 0.74, gf);
		}
	}
	if (lit_mode && grade_amt > 0.0) {
		if ((flags & 32) != 0) {
			vec3 olive = vec3(albedo.r * 0.50, albedo.g * 0.62,
				albedo.b * 0.35);
			albedo = mix(albedo, olive, 0.78 * grade_amt);
			albedo *= mix(1.0, 0.90 + 0.20 *
				vnoise(v_world_pos.xy * 0.035), grade_amt);
		}
		if ((flags & 64) != 0) {
			float stain = vnoise(v_world_pos.xy * 0.055) * 0.65 +
				vnoise(v_world_pos.xy * 0.35) * 0.35;
			albedo *= mix(1.0, 0.74 + 0.30 * stain, grade_amt);
			// alpha2 tyre-rubber darkening patches on the line.
			float rub = smoothstep(0.52, 0.88,
				vnoise(v_world_pos.xy * 0.045));
			albedo *= mix(1.0, 0.82, rub * grade_amt);
		}
		if ((flags & 128) != 0) {
			vec3 dark = albedo * vec3(0.40, 0.43, 0.46) *
				(0.82 + 0.36 * (0.5 + 0.5 * sin(v_uv.x * 140.0)));
			albedo = mix(albedo, dark, grade_amt);
		}
		if ((flags & 512) != 0) { // curb red/white vivid (upstream)
			albedo = saturate3(albedo, 1.0 + 0.12 * grade_amt);
		}
		// 0.1.1_74: paint one step less vivid than the track
		// grade (still too garish at parity), brightness down a
		// touch; glass keeps its colour. (No taillight exclusion:
		// pink/red paint texels match the taillight heuristic.)
		if (is_car && glass < 0.5) {
			albedo = saturate3(albedo * 0.86,
				1.0 - 0.55 * grade_amt * frame.u_tune.w);
		}
	}
	vec3 c;
	if (!lit_mode) {
		c = albedo;
	} else {
		vec3 n = normalize(v_normal);
		if (!gl_FrontFacing) n = -n;
		if (n.z > 0.85) {
			float dcam = length(frame.u_cam_pos.xyz - v_world_pos);
			float fade = clamp(1.0 - dcam / 90.0, 0.0, 1.0);
			float det = vnoise(v_world_pos.xy * 2.7) * 0.6 +
				vnoise(v_world_pos.xy * 11.0) * 0.4;
			albedo *= mix(1.0, 0.90 + 0.20 * det, fade);
		}
		vec3 diffuse_rgb = use_tex ? v_color : vec3(1.0);
		// alpha2 directional sun (appendix J): sharpened NdotL
		// plus a narrow wrap term so the terminator stays soft
		// but the backlit side falls off fast; sun_strength
		// (env.w) lifts direct light above the ambient floor.
		float ndl_raw = dot(n, frame.u_sun_dir.xyz);
		float ndl = max(ndl_raw, 0.0);
		float wrap = pow(clamp(ndl_raw * 0.5 + 0.5, 0.0, 1.0), 2.0);
		float sun_k = frame.u_env_params.w > 0.0 ? frame.u_env_params.w : 1.0;
		float ao_k = frame.u_tune4.w > 0.0 ? clamp(frame.u_tune4.w, 0.0, 2.0) : 1.0;
		// alpha2 track relief: grass slope faces, guardrail top
		// edge and curb top catch light; sides/bases sit darker.
		if (grade_amt > 0.0) {
			if ((flags & 32) != 0)
				albedo *= mix(1.0, mix(0.80, 1.06, clamp(n.z, 0.0, 1.0)) *
					(0.92 + 0.16 * ndl), grade_amt);
			if ((flags & 128) != 0)
				albedo *= mix(1.0, 0.82 + 0.34 * max(n.z, 0.0), grade_amt);
			if ((flags & 512) != 0)
				albedo *= mix(1.0, 0.78 + 0.30 * clamp(n.z, 0.0, 1.0), grade_amt);
		}
		float vis = shadow_factor(v_world_pos, n);
		float shadow = mix(1.0 - frame.u_sun_color.w, 1.0, vis);
		float amb_occ = mix(1.0 - 0.62 * frame.u_sun_color.w, 1.0, vis);
		vec3 amb_light = frame.u_ambient.rgb;
		// Hemisphere ambient for every lit surface (alpha2):
		// up faces take sky, side/down faces (building walls,
		// guardrail sides, wheel arches) fall to the ground
		// bounce -- contact AO without a texture. ao_strength
		// scales how deep the falloff goes.
		float hemi = is_car ? mix(0.42, 1.08, n.z * 0.5 + 0.5)
			: mix(0.58, 1.02, n.z * 0.5 + 0.5);
		amb_light *= 1.0 - (1.0 - hemi) * min(ao_k, 1.5);
		// alpha 1.0.8 scene IBL diffuse ambient (GL twin).
		if (frame.u_tune4.x > 0.0) {
			vec3 ground = frame.u_sky_horizon.rgb *
				vec3(0.42, 0.40, 0.34);
			vec3 ibl = n.z >= 0.0 ?
				mix(frame.u_sky_horizon.rgb,
					frame.u_sky_zenith.rgb * 1.15, n.z) :
				mix(frame.u_sky_horizon.rgb, ground, -n.z);
			if (is_car) ibl = mix(ibl, vec3(dot(ibl,
				vec3(0.299, 0.587, 0.114))),
				clamp(frame.u_tune5.z, 0.0, 1.0) * 0.4);
			amb_light += ibl * (frame.u_tune4.x * 0.32 * (is_car ? 0.55 : 1.0));
		}
		float diff_term = pow(ndl, 1.30) + 0.08 * wrap;
		c = albedo * (push.u_mat_emis_flags.rgb +
				push.u_mat_amb.rgb * amb_light * amb_occ)
			+ albedo * diffuse_rgb * frame.u_sun_color.rgb *
				(diff_term * sun_k * shadow);
		if (is_car && glass < 0.5) {
			// Wheel-arch / lower-body contact AO by height above
			// the car origin; coat + env still shine over it.
			float lz = v_world_pos.z - push.u_model_pos_yaw.z;
			float ao_car = mix(0.52, 1.0, smoothstep(0.02, 0.60, lz));
			c *= 1.0 - (1.0 - ao_car) * min(ao_k, 1.5) * 0.85;
		}
		vec3 view_dir = normalize(frame.u_cam_pos.xyz - v_world_pos);
		vec3 h = normalize(frame.u_sun_dir.xyz + view_dir);
		float ndh = max(dot(n, h), 0.0);
		float spec = pow(ndh, max(push.u_mat_amb.w, 1.0));
		if (is_car) {
			// 0.2.1 RR3 metallic paint: broad lobe narrowed,
			// tight clearcoat band (u_tune3.y) flows along the
			// bodywork; metallic flakes (u_tune3.x) glint in
			// car-local cells so they stick to the paint.
			spec += 0.26 * pow(ndh, max(push.u_mat_amb.w * 0.16, 2.0));
			spec += frame.u_tune3.y * 0.55 *
				pow(ndh, max(push.u_mat_amb.w * 2.2, 8.0));
			if (glass < 0.5 && frame.u_tune3.x > 0.0) {
				vec3 lp = v_world_pos - push.u_model_pos_yaw.xyz;
				float cy = cos(push.u_model_pos_yaw.w);
				float sy = sin(push.u_model_pos_yaw.w);
				vec3 local = vec3(cy * lp.x + sy * lp.y,
					-sy * lp.x + cy * lp.y, lp.z);
				float flake = hash13(floor(local * 90.0));
				float glint = smoothstep(0.90, 0.99, flake) *
					pow(ndh, 24.0);
				spec += frame.u_tune3.x * glint * 1.6;
				c *= 1.0 + frame.u_tune3.x * (flake - 0.5) * 0.10;
			}
			spec *= glass_pass ? 0.45 : 1.0 + glass * 1.6;
		}
		if ((flags & 64) != 0) // asphalt sun sheen hotspot
			spec += pow(ndh, 42.0) * 0.08 * frame.u_tune4.y;
		if ((flags & 128) != 0) {
			float fres_g = pow(1.0 - max(dot(n, view_dir), 0.0), 3.0);
			spec += fres_g * 0.25 * frame.u_tune4.z;
		}
		if (!is_car) spec *= frame.u_tune4.z;
		c += push.u_mat_spec.rgb * frame.u_sun_color.rgb * (spec * shadow * step(0.0, ndl) * mix(1.0, sun_k, 0.5));
		if (taillight > 0.5) {
			vec2 fwd = vec2(cos(push.u_model_pos_yaw.w),
				sin(push.u_model_pos_yaw.w));
			float rear = smoothstep(0.15, 0.7,
				-dot(normalize(n.xy + vec2(1e-5)), fwd));
			c += vec3(1.0, 0.05, 0.03) * (taillight * rear * 0.9);
		}

		// Phase 15 GT-style baked reflections: static equirect env
		// map (generated per track/time-of-day, never re-rendered),
		// roughness picks the mip level, Fresnel boosts grazing
		// angles. u_mat_spec.w = material reflectivity (car paint
		// high, asphalt low). Added before fog/tonemap.
		float refl = glass_pass ? frame.u_tune.z * 0.55 :
			max(push.u_mat_spec.w, glass * 0.95);
		bool is_road = (flags & 64) != 0;
		if (is_road) refl = max(refl, 0.22 * frame.u_tune4.y);
		if ((flags & 128) != 0) refl = max(refl, 0.36 * frame.u_tune5.x);
		if (!is_car && !is_road) refl = min(refl, 0.25) * frame.u_tune5.x * 2.0;
		if (frame.u_env_params.x > 0.0 && refl > 0.0) {
			vec3 rdir = reflect(-view_dir, n);
			vec2 euv = vec2(atan(rdir.y, rdir.x) * 0.15915494 + 0.5,
				acos(clamp(rdir.z, -1.0, 1.0)) * 0.31830989);
			float rough = clamp(1.0 - log2(max(push.u_mat_amb.w, 1.0)) / 7.0,
				0.05, 1.0);
			// 0.2.1: car paint samples one mip sharper
			// (u_tune3.z), RR3-crisp env reflection; strength
			// itself unchanged (0.1.2_76 grade).
			float lod = rough * frame.u_env_params.y -
				(is_car ? frame.u_tune3.z : 0.0);
			vec3 env = textureLod(u_env, euv, max(lod, 0.0)).rgb;
			// alpha2 env hierarchy: reflected sky stays bright,
			// reflected ground falls dark (not a flat wash).
			env *= mix(0.42, 1.06, rdir.z * 0.5 + 0.5);
			// Blue-cast pass (env_neutral, tune5.z; GL twin).
			if (is_car && glass < 0.5)
				env = mix(env, vec3(dot(env,
					vec3(0.299, 0.587, 0.114))),
					clamp(frame.u_tune5.z, 0.0, 1.0));
			float fres = 0.04 + 0.96 * pow(1.0 - max(dot(n, view_dir), 0.0), 5.0);
			// Road reflection is a grazing sheen: weak head-on,
			// strong at shallow angles. Car/scene keep the mix.
			float f = is_road ? 0.05 + 0.55 * fres
				: mix(fres, 1.0, refl * (is_car ? frame.u_tune.y : 0.38));
			vec3 tint = mix(vec3(1.0), albedo * 1.6,
				clamp(refl * (is_car ? 0.68 * frame.u_tune3.w : 0.35),
					0.0, 1.0));
			c += env * tint * (frame.u_env_params.x * refl * f *
				(is_car ? frame.u_tune.x : 1.0) *
				mix(0.32, 1.0, vis));
			if (is_car && glass < 0.5) {
				// alpha2 clearcoat "car coat": untinted fresnel
				// env shell over the paint (frontend.y =
				// coat_strength); reuses the env sample above.
				c += env * (fres * frame.u_frontend.y * 0.38 *
					frame.u_env_params.x * mix(0.35, 1.0, vis));
			}
		}
		if (frame.u_ambient.w > 0.5) {
			float dist = length(frame.u_cam_pos.xyz - v_world_pos);
			float f = 1.0 - exp(-max(dist - frame.u_fog_params.x, 0.0) /
				max(frame.u_fog_params.y - frame.u_fog_params.x, 1.0) * 2.3);
			float hf = exp(-max(v_world_pos.z - frame.u_cam_pos.z, 0.0) / 40.0);
			f = clamp(f * (1.0 + frame.u_grade.w * hf), 0.0, 1.0);
			c = mix(c, frame.u_fog_color.rgb, f);
		}
	}
	if (lit_mode) c = apply_grade(c);
	frag = vec4(c, a);
}
