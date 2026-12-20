#+build windows
// Direct3D 11 embedded HLSL shaders and buffer/texture/program resources.
package rhi

import d3d11 "vendor:directx/d3d11"
import d3dc "vendor:directx/d3d_compiler"
import "core:fmt"

// HLSL equivalents of the GLSL shader trio (rhi/shaders/*.vert/.frag),
// same math: packed flags in u_mat_emis_flags.w (1=use_tex, 2=alpha_test,
// 4=lit), frame lighting in b1, shadow map t1 with manual 3x3 PCF.
// Semantic mapping must match d3d_semantic(): 0=POSITION, 1=COLOR,
// 2=TEXCOORD0, 3=NORMAL. NOT YET RUN on Windows (no swapchain yet);
// HLSL compiles at runtime via d3dcompiler_47 on first use there.
@(private)
D3D_HLSL: string : `
cbuffer Push : register(b0) {
	float4x4 u_mvp;
	float4 u_model_pos_yaw;
	float4 u_mat_amb;
	float4 u_mat_emis_flags;
	float4 u_mat_spec;
};
cbuffer Frame : register(b1) {
	float4x4 u_light_vp;
	float4 u_sun_dir;
	float4 u_sun_color;
	float4 u_ambient;
	float4 u_fog_color;
	float4 u_fog_params;
	float4 u_cam_pos;
	float4 u_sky_horizon;
	float4 u_sky_zenith;
	float4 u_grade;
	float4x4 u_light_vp_far;
	float4 u_cascade;
	float4 u_env_params;
	float4 u_frontend;
	float4 u_tune;
	float4 u_tune2;
	float4 u_tune3;
	float4 u_tune4;
	float4 u_sky_cloud; // cover, opacity, scale, softness
float4 u_tune5; // scene reflection scale, grade saturation
};
Texture2D u_tex : register(t0);
SamplerState u_samp : register(s0);
Texture2D u_shadow : register(t1);
SamplerState u_shadow_samp : register(s1);
Texture2D u_shadow_far : register(t2);
SamplerState u_shadow_far_samp : register(s2);
Texture2D u_env : register(t3);
SamplerState u_env_samp : register(s3);

struct VSIn {
	float3 pos    : POSITION;
	float3 color  : COLOR;
	float2 uv     : TEXCOORD0;
	float3 normal : NORMAL;
};
struct VSOut {
	float4 pos    : SV_Position;
	float3 color  : COLOR;
	float2 uv     : TEXCOORD0;
	float3 normal : NORMAL;
	float3 world  : TEXCOORD1;
};

float3 rot_yaw(float3 v) {
	float c = cos(u_model_pos_yaw.w);
	float s = sin(u_model_pos_yaw.w);
	return float3(c * v.x - s * v.y, s * v.x + c * v.y, v.z);
}

VSOut vs_main(VSIn i) {
	VSOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	clip.z = 0.5 * clip.z + 0.5 * clip.w; // GL [-1,1] -> D3D [0,1]
	o.pos = clip;
	o.color = i.color;
	o.uv = i.uv;
	o.normal = rot_yaw(i.normal);
	o.world = rot_yaw(i.pos) + u_model_pos_yaw.xyz;
	return o;
}

float shadow_cascade(float4x4 vp, Texture2D map, SamplerState samp,
		float3 world, float3 n, float texel, float bias,
		out bool inside) {
	float4 lp = mul(vp, float4(world + n * 0.015, 1.0));
	float3 proj = lp.xyz / lp.w;
	float2 suv = float2(proj.x * 0.5 + 0.5, 0.5 - proj.y * 0.5);
	float depth = proj.z * 0.5 + 0.5;
	inside = suv.x >= 0.0 && suv.x <= 1.0 && suv.y >= 0.0 &&
		suv.y <= 1.0 && depth <= 1.0;
	if (!inside) return 1.0;
	float lit = 0.0;
	[unroll] for (int dy = -1; dy <= 1; dy++) {
		[unroll] for (int dx = -1; dx <= 1; dx++) {
			float d = map.Sample(samp, suv + float2(dx, dy) * texel).r;
			float w = (dx == 0 && dy == 0) ? 2.0 : 1.0;
			lit += w * ((depth - bias <= d) ? 1.0 : 0.0);
		}
	}
	return lit / 10.0;
}

float shadow_factor(float3 world, float3 n) {
	if (u_sun_dir.w < 0.5) return 1.0;
	bool in_near;
	float near_f = shadow_cascade(u_light_vp, u_shadow, u_shadow_samp,
		world, n, u_fog_params.z, u_fog_params.w, in_near);
	if (u_cascade.z <= 0.0) return near_f;
	float dist = length(u_cam_pos.xyz - world);
	float blend = smoothstep(u_cascade.x - u_cascade.y,
		u_cascade.x + u_cascade.y, dist);
	if (blend <= 0.0 && in_near) return near_f;
	bool in_far;
	float far_f = shadow_cascade(u_light_vp_far, u_shadow_far,
		u_shadow_far_samp, world, n, u_cascade.z,
		u_fog_params.w * 4.0, in_far);
	if (!in_near) return far_f;
	return lerp(near_f, far_f, blend);
}

float hash12(float2 p) {
	float3 p3 = frac(float3(p.x, p.y, p.x) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return frac((p3.x + p3.y) * p3.z);
}
float hash13(float3 p) {
	p = frac(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return frac((p.x + p.y) * p.z);
}
float vnoise(float2 p) {
	float2 i = floor(p), f = frac(p);
	f = f * f * (3.0 - 2.0 * f);
	return lerp(lerp(hash12(i), hash12(i + float2(1, 0)), f.x),
		lerp(hash12(i + float2(0, 1)), hash12(i + float2(1, 1)), f.x),
		f.y);
}

float3 saturate3(float3 c, float amt) {
	float l = dot(c, float3(0.2126, 0.7152, 0.0722));
	return clamp(lerp(float3(l, l, l), c, amt), 0.0, 1.0);
}

float4 ps_main(VSOut i, bool front : SV_IsFrontFace) : SV_Target {
	int flags = int(u_mat_emis_flags.w + 0.5);
	bool use_tex = (flags & 1) != 0;
	bool alpha_test = (flags & 2) != 0;
	bool lit = (flags & 4) != 0;
	if ((flags & 8) != 0) {
		float2 p = i.uv;
		float soft = clamp(u_tune2.w, 0.0, 1.0);
		// alpha2 AO contact shadow, two layers (GLSL twin).
		float outer = 1.0 - smoothstep(lerp(0.46, 0.24, soft),
			lerp(0.92, 1.05, soft), length(p));
		float2 ip = (p - float2(u_mat_amb.y, u_mat_amb.z)) /
			float2(max(u_mat_amb.w, 0.2), max(u_mat_spec.x, 0.2)) * 0.72;
		float inner = 1.0 - smoothstep(lerp(0.85, 0.62, soft),
			lerp(1.25, 1.38, soft), length(ip));
		float ao_k = u_tune4.w > 0.0 ? clamp(u_tune4.w, 0.0, 2.0) : 1.0;
		float a = clamp(clamp(outer * lerp(0.30, 0.55, soft) +
			inner * lerp(0.92, 0.78, soft), 0.0, 0.96) *
			u_mat_amb.x * ao_k, 0.0, 0.97);
		return float4(u_mat_emis_flags.xyz, a);
	}
	if ((flags & 2048) != 0) { // dashboard UI panel (alpha 1.0.2)
		return float4(i.color, clamp(u_mat_amb.x, 0.0, 1.0));
	}
	if ((flags & 256) != 0) {
		float a = (1.0 - smoothstep(0.05, 1.0, length(i.uv))) * 0.55;
		return float4(u_mat_emis_flags.xyz * 1.7, a);
	}
	float4 texel = float4(1, 1, 1, 1);
	if (use_tex) {
		texel = u_tex.Sample(u_samp, i.uv);
		if (alpha_test && texel.a < 0.5) discard;
	}
	float3 albedo = use_tex ? texel.rgb : i.color;
	float grade_amt = clamp(u_frontend.x, 0.0, 1.0);
	bool is_car = (flags & 16) != 0;
	float albedo_lum = dot(albedo, float3(0.2126, 0.7152, 0.0722));
	// 0.2.3 glass texel is green-cyan: g >= b. Blue paint has
	// b >> g and must stay opaque (Boxer was 78% "glass").
	float glass = (is_car && albedo.g > albedo.r + 0.10 &&
		albedo.b > albedo.r + 0.05 && albedo.g >= albedo.b - 0.03 &&
		albedo_lum < 0.85) ? 1.0 : 0.0;
	float taillight = (is_car && albedo.r > 0.45 && albedo.g < 0.12 &&
		albedo.b < 0.18) ? 1.0 : 0.0;
	float out_a = texel.a;
	bool glass_pass = (flags & 1024) != 0;
	if (is_car && lit) {
		if (glass_pass && glass < 0.5) discard;
		if (!glass_pass && glass > 0.5) discard;
		if (glass_pass) {
			// alpha2 glass: fresnel alpha (GLSL twin).
			albedo = lerp(albedo, float3(0.100, 0.120, 0.140), 0.68);
			float3 gn = normalize(i.normal);
			float3 gv = normalize(u_cam_pos.xyz - i.world);
			float gf = pow(1.0 - max(dot(gn, gv), 0.0), 3.0);
			out_a = lerp(0.44, 0.74, gf);
		}
	}
	if (lit && grade_amt > 0.0) {
		if ((flags & 32) != 0) {
			float3 olive = float3(albedo.r * 0.50, albedo.g * 0.62,
				albedo.b * 0.35);
			albedo = lerp(albedo, olive, 0.78 * grade_amt);
			albedo *= lerp(1.0, 0.90 + 0.20 *
				vnoise(i.world.xy * 0.035), grade_amt);
		}
		if ((flags & 64) != 0) {
			float stain = vnoise(i.world.xy * 0.055) * 0.65 +
				vnoise(i.world.xy * 0.35) * 0.35;
			albedo *= lerp(1.0, 0.74 + 0.30 * stain, grade_amt);
			float rub = smoothstep(0.52, 0.88,
				vnoise(i.world.xy * 0.045));
			albedo *= lerp(1.0, 0.82, rub * grade_amt);
		}
		if ((flags & 128) != 0) {
			float3 dark = albedo * float3(0.40, 0.43, 0.46) *
				(0.82 + 0.36 * (0.5 + 0.5 * sin(i.uv.x * 140.0)));
			albedo = lerp(albedo, dark, grade_amt);
		}
		if ((flags & 512) != 0) {
			albedo = saturate3(albedo, 1.0 + 0.12 * grade_amt);
		}
		// 0.1.1_74: paint one step less vivid than the track
		// grade (still too garish at parity), brightness down a
		// touch; glass keeps its colour. (No taillight exclusion:
		// pink/red paint texels match the taillight heuristic.)
		if (is_car && glass < 0.5) {
			albedo = saturate3(albedo * 0.86,
				1.0 - 0.55 * grade_amt * u_tune.w);
		}
	}
	float3 c;
	if (lit) {
		float3 n = normalize(i.normal);
		if (!front) n = -n;
		if (n.z > 0.85) {
			float dcam = length(u_cam_pos.xyz - i.world);
			float fade = clamp(1.0 - dcam / 90.0, 0.0, 1.0);
			float det = vnoise(i.world.xy * 2.7) * 0.6 +
				vnoise(i.world.xy * 11.0) * 0.4;
			albedo *= lerp(1.0, 0.90 + 0.20 * det, fade);
		}
		float3 l = normalize(u_sun_dir.xyz);
		// alpha2 directional sun: sharpened NdotL + narrow wrap,
		// sun_strength in env.w (GLSL twin).
		float ndl_raw = dot(n, l);
		float ndl = max(ndl_raw, 0.0);
		float wrap = pow(clamp(ndl_raw * 0.5 + 0.5, 0.0, 1.0), 2.0);
		float sun_k = u_env_params.w > 0.0 ? u_env_params.w : 1.0;
		float ao_k = u_tune4.w > 0.0 ? clamp(u_tune4.w, 0.0, 2.0) : 1.0;
		if (grade_amt > 0.0) {
			if ((flags & 32) != 0)
				albedo *= lerp(1.0, lerp(0.80, 1.06, clamp(n.z, 0.0, 1.0)) *
					(0.92 + 0.16 * ndl), grade_amt);
			if ((flags & 128) != 0)
				albedo *= lerp(1.0, 0.82 + 0.34 * max(n.z, 0.0), grade_amt);
			if ((flags & 512) != 0)
				albedo *= lerp(1.0, 0.78 + 0.30 * clamp(n.z, 0.0, 1.0), grade_amt);
		}
		float vis = shadow_factor(i.world, n);
		float shadow = lerp(1.0 - u_sun_color.w, 1.0, vis);
		float amb_occ = lerp(1.0 - 0.62 * u_sun_color.w, 1.0, vis);
		float3 diffuse_rgb = use_tex ? i.color : float3(1, 1, 1);
		float3 amb_light = u_ambient.xyz;
		float hemi = is_car ? lerp(0.42, 1.08, n.z * 0.5 + 0.5)
			: lerp(0.58, 1.02, n.z * 0.5 + 0.5);
		amb_light *= 1.0 - (1.0 - hemi) * min(ao_k, 1.5);
		// alpha 1.0.8 scene IBL diffuse ambient (GLSL twin).
		if (u_tune4.x > 0.0) {
			float3 ground = u_sky_horizon.xyz *
				float3(0.42, 0.40, 0.34);
			float3 ibl = n.z >= 0.0 ?
				lerp(u_sky_horizon.xyz, u_sky_zenith.xyz * 1.15, n.z) :
				lerp(u_sky_horizon.xyz, ground, -n.z);
			if (is_car) ibl = lerp(ibl, dot(ibl,
				float3(0.299, 0.587, 0.114)).xxx,
				clamp(u_tune5.z, 0.0, 1.0) * 0.4);
			amb_light += ibl * (u_tune4.x * 0.32 * (is_car ? 0.55 : 1.0));
		}
		float diff_term = pow(ndl, 1.30) + 0.08 * wrap;
		c = albedo * (u_mat_emis_flags.xyz +
				u_mat_amb.xyz * amb_light * amb_occ)
		  + albedo * diffuse_rgb * u_sun_color.xyz *
				(diff_term * sun_k * shadow);
		if (is_car && glass < 0.5) {
			float lz = i.world.z - u_model_pos_yaw.z;
			float ao_car = lerp(0.52, 1.0, smoothstep(0.02, 0.60, lz));
			c *= 1.0 - (1.0 - ao_car) * min(ao_k, 1.5) * 0.85;
		}
		float3 v = normalize(u_cam_pos.xyz - i.world);
		if (ndl > 0.0) {
			float3 h = normalize(l + v);
			float ndh = max(dot(n, h), 0.0);
			float spec = pow(ndh, max(u_mat_amb.w, 1.0));
			if (is_car) {
				// 0.2.1 RR3 metallic paint (see GLSL twin).
				spec += 0.26 * pow(ndh, max(u_mat_amb.w * 0.16, 2.0));
				spec += u_tune3.y * 0.55 *
					pow(ndh, max(u_mat_amb.w * 2.2, 8.0));
				if (glass < 0.5 && u_tune3.x > 0.0) {
					float3 lp = i.world - u_model_pos_yaw.xyz;
					float cy = cos(u_model_pos_yaw.w);
					float sy = sin(u_model_pos_yaw.w);
					float3 local = float3(cy * lp.x + sy * lp.y,
						-sy * lp.x + cy * lp.y, lp.z);
					float flake = hash13(floor(local * 90.0));
					float glint = smoothstep(0.90, 0.99, flake) *
						pow(ndh, 24.0);
					spec += u_tune3.x * glint * 1.6;
					c *= 1.0 + u_tune3.x * (flake - 0.5) * 0.10;
				}
				spec *= glass_pass ? 0.45 : 1.0 + glass * 1.6;
			}
			if ((flags & 64) != 0)
				spec += pow(ndh, 42.0) * 0.08 * u_tune4.y;
			if ((flags & 128) != 0) {
				float fres_g = pow(1.0 - max(dot(n, v), 0.0), 3.0);
				spec += fres_g * 0.25 * u_tune4.z;
			}
			if (!is_car) spec *= u_tune4.z;
			c += u_mat_spec.xyz * u_sun_color.xyz * spec * shadow * lerp(1.0, sun_k, 0.5);
		}
		if (taillight > 0.5) {
			float2 fwd = float2(cos(u_model_pos_yaw.w),
				sin(u_model_pos_yaw.w));
			float rear = smoothstep(0.15, 0.7,
				-dot(normalize(n.xy + float2(1e-5, 1e-5)), fwd));
			c += float3(1.0, 0.05, 0.03) * (taillight * rear * 0.9);
		}
		// Phase 15 GT-style baked reflections (see GLSL twin):
		// static equirect env map, roughness mip, Fresnel;
		// u_mat_spec.w = material reflectivity.
		float refl = glass_pass ? u_tune.z * 0.55 :
			max(u_mat_spec.w, glass * 0.95);
		bool is_road = (flags & 64) != 0;
		if (is_road) refl = max(refl, 0.22 * u_tune4.y);
		if ((flags & 128) != 0) refl = max(refl, 0.36 * u_tune5.x);
		if (!is_car && !is_road) refl = min(refl, 0.25) * u_tune5.x * 2.0;
		if (u_env_params.x > 0.0 && refl > 0.0) {
			float3 rdir = reflect(-v, n);
			float2 euv = float2(atan2(rdir.y, rdir.x) * 0.15915494 + 0.5,
				acos(clamp(rdir.z, -1.0, 1.0)) * 0.31830989);
			float rough = clamp(1.0 - log2(max(u_mat_amb.w, 1.0)) / 7.0,
				0.05, 1.0);
			float lod = rough * u_env_params.y -
				(is_car ? u_tune3.z : 0.0);
			float3 env = u_env.SampleLevel(u_env_samp, euv,
				max(lod, 0.0)).rgb;
			env *= lerp(0.42, 1.06, rdir.z * 0.5 + 0.5);
			if (is_car && glass < 0.5)
				env = lerp(env, dot(env,
					float3(0.299, 0.587, 0.114)).xxx,
					clamp(u_tune5.z, 0.0, 1.0));
			float fres = 0.04 + 0.96 * pow(1.0 - max(dot(n, v), 0.0), 5.0);
			float f = is_road ? 0.05 + 0.55 * fres
				: lerp(fres, 1.0, refl * (is_car ? u_tune.y : 0.38));
			float3 tint = lerp(float3(1, 1, 1), albedo * 1.6,
				clamp(refl * (is_car ? 0.68 * u_tune3.w : 0.35),
					0.0, 1.0));
			c += env * tint * (u_env_params.x * refl * f *
				(is_car ? u_tune.x : 1.0) * lerp(0.32, 1.0, vis));
			if (is_car && glass < 0.5) {
				// alpha2 clearcoat shell (GLSL twin).
				c += env * (fres * u_frontend.y * 0.38 *
					u_env_params.x * lerp(0.35, 1.0, vis));
			}
		}
	} else {
		c = albedo;
	}
	if (u_ambient.w > 0.5) {
		float dist = length(u_cam_pos.xyz - i.world);
		float f = 1.0 - exp(-max(dist - u_fog_params.x, 0.0) /
			max(u_fog_params.y - u_fog_params.x, 1.0) * 2.3);
		float hf = exp(-max(i.world.z - u_cam_pos.z, 0.0) / 40.0);
		f = clamp(f * (1.0 + u_grade.w * hf), 0.0, 1.0);
		c = lerp(c, u_fog_color.xyz, f);
	}
	if (lit && u_grade.x > 0.5) {
		c *= max(u_grade.y, 0.01);
		float gl = dot(c, float3(0.2126, 0.7152, 0.0722));
		c = lerp(float3(gl, gl, gl), c, u_tune5.y > 0.0 ? u_tune5.y : 0.92);
		c *= float3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
		c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	}
	return float4(c, out_a);
}

// --- procedural cloud layer (alpha 1.0.x, RR2 C line) ---
// Value-noise fbm on a sky plane (dir.xy / (h + k)): cumulus puffs
// on a clear day, stretched warm strata at dusk (sun elevation
// drives the blend, so --time dusk / low --sun get the dusk deck
// with no extra preset plumbing). GT4-level target: natural, not
// dramatic. Params: u_sky_cloud = (cover, opacity, scale,
// softness) from graphics.cfg, hot-reloaded.
float cloud_hash(float2 p) {
	p = fract(p * float2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}
float cloud_noise(float2 p) {
	float2 i = floor(p);
	float2 f = fract(p);
	float2 u = f * f * (3.0 - 2.0 * f);
	float a = cloud_hash(i);
	float b = cloud_hash(i + float2(1.0, 0.0));
	float c = cloud_hash(i + float2(0.0, 1.0));
	float d = cloud_hash(i + float2(1.0, 1.0));
	return lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y);
}
float cloud_fbm(float2 p) {
	float v = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 4; i++) {
		v += amp * cloud_noise(p);
		p = mul(float2x2(1.6, -1.2, 1.2, 1.6), p);
		amp *= 0.5;
	}
	return v * 1.0667; // 1 / 0.9375
}
float cloud_fbm3(float2 p) {
	float v = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 3; i++) {
		v += amp * cloud_noise(p);
		p = mul(float2x2(1.6, -1.2, 1.2, 1.6), p);
		amp *= 0.5;
	}
	return v * 1.1429; // 1 / 0.875
}

float3 sky_cloud_layer(float3 dir, float3 base) {
	float4 cp = u_sky_cloud; // cover, opacity, scale, softness
	if (cp.y <= 0.001 || dir.z < -0.02) return base;
	float3 sun = normalize(u_sun_dir.xyz);
	float h = dir.z;
	float dusk = 1.0 - smoothstep(0.05, 0.45, sun.z);
	float overcast = clamp(u_frontend.z, 0.0, 1.0);
	// Sky-plane projection; +0.16 keeps the horizon finite and
	// compresses puffs toward it like a real cloud deck.
	float2 p = dir.xy / (max(h, 0.0) + 0.16);
	// Dusk: stretch into horizontal strata.
	p *= float2(lerp(1.0, 0.50, dusk), lerp(1.0, 1.35, dusk));
	p = p * (1.45 * max(cp.z, 0.05)) + u_cam_pos.xy * 0.0006;
	float2 q = p; // no warp: keep it iGPU-light (7 noise evals)
	float n = cloud_fbm(q);
	// Sun-side sample: density gradient toward the sun shades
	// the puff (bright sun flank, blue-grey shadow flank).
	float2 saz = sun.xy / max(length(sun.xy), 0.001);
	float ns = cloud_fbm3(q + saz * 0.35);
	float cover = clamp(cp.x + dusk * 0.10, 0.0, 0.95);
	cover = lerp(cover, 0.88, overcast);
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
	shade = lerp(shade, 0.62, overcast * 0.7); // flat diffuse deck
	// Clear: white tops, blue (not grey) shadow side so the sky
	// keeps its saturation. Dusk: warm lit faces, violet shade.
	float3 lit = lerp(float3(1.02, 1.00, 0.98), float3(1.04, 0.66, 0.42),
		dusk);
	float3 shd = lerp(float3(0.62, 0.68, 0.80), float3(0.32, 0.34, 0.50),
		dusk);
	lit = lerp(lit, float3(0.92, 0.94, 0.92), overcast);
	shd = lerp(shd, float3(0.66, 0.70, 0.68), overcast);
	float3 cloud = lerp(shd, lit, shade);
	// Forward scattering brightens thin cloud near the sun.
	float mu = clamp(dot(dir, sun), 0.0, 1.0);
	cloud += pow(mu, 6.0) * 0.30 * (1.0 - dens) *
		lerp(float3(1.0, 0.92, 0.80), float3(1.0, 0.62, 0.36), dusk);
	// Fog fusion: cloud colour melts into the fog/horizon tint
	// near the horizon so the deck never cuts against the fog.
	float3 fogt = lerp(u_fog_color.xyz, u_sky_horizon.xyz, 0.5);
	cloud = lerp(cloud, fogt,
		(1.0 - smoothstep(0.0, 0.16, h)) * 0.85);
	return lerp(base, cloud, alpha);
}

// Sky dome: pos is a direction; clip z = w pins to the far plane.
struct SkyOut {
	float4 pos   : SV_Position;
	float3 dir   : TEXCOORD0;
	float2 uv    : TEXCOORD1;
};
SkyOut vs_sky(VSIn i) {
	SkyOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	o.pos = float4(clip.xy, clip.w, clip.w);
	o.dir = i.pos;
	o.uv = i.uv;
	return o;
}
float4 ps_sky(SkyOut i) : SV_Target {
	int flags = int(u_mat_emis_flags.w + 0.5);
	float3 c;
	if ((flags & 1) != 0) {
		c = u_tex.Sample(u_samp, i.uv).rgb;
		float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
		c = clamp(lerp(float3(luma, luma, luma), c,
			max(u_env_params.z, 0.0)), 0.0, 1.0);
		float k = clamp(u_env_params.z - 1.0, 0.0, 1.0);
		c = clamp(c * float3(1.0 - 0.42 * k, 1.0 - 0.18 * k,
			1.0 + 0.38 * k) * (1.0 - 0.28 * k), 0.0, 1.0);
	} else {
		float h = clamp(normalize(i.dir).z, 0.0, 1.0);
		float t = pow(h, 0.55);
		c = lerp(u_sky_horizon.xyz, u_sky_zenith.xyz, t);
	}
	c = sky_cloud_layer(normalize(i.dir), c);
	if (u_cascade.w > 0.0) {
		float mu = max(dot(normalize(i.dir),
			normalize(u_sun_dir.xyz)), 0.0);
		float disc = pow(mu, 600.0) * 2.4;
		float halo = pow(mu, 10.0) * 0.30 + pow(mu, 90.0) * 0.55;
		c += u_sun_color.xyz * (disc + halo) * u_cascade.w;
	}
	if (u_grade.x > 0.5) {
		c *= max(u_grade.y, 0.01);
		c *= float3(1.0 + 0.08 * u_grade.z, 1.0, 1.0 - 0.08 * u_grade.z);
		c = clamp((c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	}
	return float4(c, 1.0);
}

// Shadow depth pass: alpha-test discard only.
VSOut vs_shadow(VSIn i) {
	VSOut o;
	float4 clip = mul(u_mvp, float4(i.pos, 1.0));
	clip.z = 0.5 * clip.z + 0.5 * clip.w;
	o.pos = clip;
	o.color = i.color;
	o.uv = i.uv;
	o.normal = i.normal;
	o.world = i.pos;
	return o;
}
float4 ps_shadow(VSOut i) : SV_Target {
	int flags = int(u_mat_emis_flags.w + 0.5);
	if ((flags & 1) != 0 && (flags & 2) != 0) {
		if (u_tex.Sample(u_samp, i.uv).a < 0.5) discard;
	}
	return float4(0, 0, 0, 1);
}
`


// ------------------------------------------------------------ resources ----

@(private)
d3d_create_buffer :: proc(dev: ^Device, kind: Buffer_Kind, data: []byte, elem_size: int) -> Buffer {
	st := d3d_state(dev)
	desc := d3d11.BUFFER_DESC{
		ByteWidth = u32(max(len(data), 4)),
		Usage = len(data) > 0 ? .IMMUTABLE : .DEFAULT,
		BindFlags = kind == .Vertex ? {.VERTEX_BUFFER} : {.INDEX_BUFFER},
	}
	init: ^d3d11.SUBRESOURCE_DATA
	init_data: d3d11.SUBRESOURCE_DATA
	if len(data) > 0 {
		init_data = {pSysMem = raw_data(data)}
		init = &init_data
	}
	buf: ^d3d11.IBuffer
	if !d3d_check(st.device.CreateBuffer(st.device, &desc, init, &buf), "CreateBuffer") {
		return {}
	}
	id: u32
	if len(st.free_buffer_slots) > 0 {
		id = pop(&st.free_buffer_slots)
		st.buffers[id] = D3D_Buffer{buf = buf}
	} else {
		append(&st.buffers, D3D_Buffer{buf = buf})
		id = u32(len(st.buffers) - 1)
	}
	return Buffer{
		id = id,
		count = elem_size > 0 ? len(data) / elem_size : 0,
	}
}

@(private)
d3d_destroy_buffer :: proc(dev: ^Device, buf: ^Buffer) {
	st := d3d_state(dev)
	if buf.id != 0 && int(buf.id) < len(st.buffers) {
		d3d_release(st.buffers[buf.id].buf)
		st.buffers[buf.id] = {}
		append(&st.free_buffer_slots, buf.id)
		buf.id = 0
	}
}

@(private)
d3d_create_texture :: proc(dev: ^Device, w, h: int, pixels: []u8) -> Texture {
	st := d3d_state(dev)
	if w <= 0 || h <= 0 { return {} }
	// Full mip chain (Phase 15): env-map roughness sampling needs
	// mips, and diffuse minification matches GL/Vulkan GenerateMipmap.
	desc := d3d11.TEXTURE2D_DESC{
		Width = u32(w), Height = u32(h), MipLevels = 0, ArraySize = 1,
		Format = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.SHADER_RESOURCE, .RENDER_TARGET},
		MiscFlags = {.GENERATE_MIPS},
	}
	init := d3d11.SUBRESOURCE_DATA{
		pSysMem = raw_data(pixels),
		SysMemPitch = u32(w * 4),
	}
	tex: ^d3d11.ITexture2D
	if !d3d_check(st.device.CreateTexture2D(st.device, &desc, &init, &tex), "CreateTexture2D") {
		return {}
	}
	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format = .R8G8B8A8_UNORM,
		ViewDimension = .TEXTURE2D,
		Texture2D = {MostDetailedMip = 0, MipLevels = 0xFFFFFFFF},
	}
	srv: ^d3d11.IShaderResourceView
	if !d3d_check(st.device.CreateShaderResourceView(st.device,
		cast(^d3d11.IResource)tex, &srv_desc, &srv), "CreateShaderResourceView") {
		d3d_release(tex)
		return {}
	}
	st.ctx.GenerateMips(st.ctx, srv)
	append(&st.textures, D3D_Texture{tex = tex, srv = srv})
	return Texture{id = u32(len(st.textures) - 1), width = w, height = h}
}

// Depth texture usable as both depth target (DSV) and shader resource
// (SRV R32_FLOAT over R32_TYPELESS), sampled manually for PCF.
@(private)
d3d_create_shadow_map :: proc(dev: ^Device, size: int) -> Texture {
	st := d3d_state(dev)
	if size <= 0 { return {} }
	desc := d3d11.TEXTURE2D_DESC{
		Width = u32(size), Height = u32(size), MipLevels = 1, ArraySize = 1,
		Format = .R32_TYPELESS,
		SampleDesc = {Count = 1},
		Usage = .DEFAULT,
		BindFlags = {.DEPTH_STENCIL, .SHADER_RESOURCE},
	}
	tex: ^d3d11.ITexture2D
	if !d3d_check(st.device.CreateTexture2D(st.device, &desc, nil, &tex), "CreateTexture2D(shadow)") {
		return {}
	}
	dsv_desc := d3d11.DEPTH_STENCIL_VIEW_DESC{
		Format = .D32_FLOAT,
		ViewDimension = .TEXTURE2D,
	}
	dsv: ^d3d11.IDepthStencilView
	if !d3d_check(st.device.CreateDepthStencilView(st.device,
		cast(^d3d11.IResource)tex, &dsv_desc, &dsv), "CreateDepthStencilView(shadow)") {
		d3d_release(tex); return {}
	}
	srv_desc := d3d11.SHADER_RESOURCE_VIEW_DESC{
		Format = .R32_FLOAT,
		ViewDimension = .TEXTURE2D,
		Texture2D = {MostDetailedMip = 0, MipLevels = 1},
	}
	srv: ^d3d11.IShaderResourceView
	if !d3d_check(st.device.CreateShaderResourceView(st.device,
		cast(^d3d11.IResource)tex, &srv_desc, &srv), "CreateShaderResourceView(shadow)") {
		d3d_release(dsv); d3d_release(tex); return {}
	}
	append(&st.textures, D3D_Texture{tex = tex, srv = srv, dsv = dsv})
	return Texture{id = u32(len(st.textures) - 1), width = size, height = size}
}

@(private)
d3d_destroy_texture :: proc(dev: ^Device, tex: ^Texture) {
	st := d3d_state(dev)
	if tex.id != 0 && int(tex.id) < len(st.textures) {
		d3d_release(st.textures[tex.id].srv)
		d3d_release(st.textures[tex.id].dsv)
		d3d_release(st.textures[tex.id].tex)
		st.textures[tex.id] = {}
		tex.id = 0
	}
}

@(private)
d3d_compile :: proc(entry, target: cstring, source: string = D3D_HLSL) -> ([]byte, bool) {
	code: ^d3dc.ID3DBlob
	errors: ^d3dc.ID3DBlob
	// Column-major matrix packing so the client's GL-style column-major
	// mat4 bytes can be uploaded verbatim (see D3D_HLSL mul order).
	flags := transmute(u32)d3dc.D3DCOMPILE{.PACK_MATRIX_COLUMN_MAJOR}
	hr := d3dc.Compile(rawptr(raw_data(source)), len(source), "rhi.hlsl", nil, nil,
		entry, target, flags, 0, &code, &errors)
	if errors != nil {
		msg := ([^]byte)(errors.GetBufferPointer(errors))[:errors.GetBufferSize(errors)]
		fmt.eprintf("[rhi/d3d11] D3DCompile(%s): %s\n", entry, string(msg))
		d3d_release(errors)
	}
	if !d3d_check(hr, "D3DCompile") || code == nil {
		return nil, false
	}
	defer d3d_release(code)
	src := ([^]byte)(code.GetBufferPointer(code))[:code.GetBufferSize(code)]
	out := make([]byte, len(src))
	copy(out, src)
	return out, true
}

@(private)
d3d_create_program :: proc(dev: ^Device, vertex_src, fragment_src: string) -> (Program, bool) {
	// GLSL source intentionally ignored; see file header.
	_ = vertex_src
	_ = fragment_src
	return d3d_create_program_kind(dev, .Client)
}

@(private)
d3d_create_program_kind :: proc(dev: ^Device, kind: Program_Kind) -> (Program, bool) {
	st := d3d_state(dev)
	vs_entry: cstring = "vs_main"
	ps_entry: cstring = "ps_main"
	switch kind {
	case .Client:
	case .Sky: vs_entry, ps_entry = "vs_sky", "ps_sky"
	case .Shadow_Depth: vs_entry, ps_entry = "vs_shadow", "ps_shadow"
	}
	vs_code, ok1 := d3d_compile(vs_entry, "vs_4_0")
	if !ok1 { return {}, false }
	ps_code, ok2 := d3d_compile(ps_entry, "ps_4_0")
	if !ok2 { delete(vs_code); return {}, false }
	defer delete(ps_code)

	prog: D3D_Program
	prog.vs_code = vs_code
	if !d3d_check(st.device.CreateVertexShader(st.device, raw_data(vs_code),
		len(vs_code), nil, &prog.vs), "CreateVertexShader") {
		delete(vs_code); return {}, false
	}
	if !d3d_check(st.device.CreatePixelShader(st.device, raw_data(ps_code),
		len(ps_code), nil, &prog.ps), "CreatePixelShader") {
		d3d_release(prog.vs); delete(vs_code); return {}, false
	}
	prog.push.mvp = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}
	append(&st.programs, prog)
	return Program{id = u32(len(st.programs) - 1)}, true
}

// 0.2.0 shader hot reload: compile HLSL source text extracted
// from this file's D3D_HLSL literal by the client watcher.
@(private)
d3d_create_program_hlsl :: proc(dev: ^Device, kind: Program_Kind, source: string) -> (Program, bool) {
	st := d3d_state(dev)
	vs_entry: cstring = "vs_main"
	ps_entry: cstring = "ps_main"
	switch kind {
	case .Client:
	case .Sky: vs_entry, ps_entry = "vs_sky", "ps_sky"
	case .Shadow_Depth: vs_entry, ps_entry = "vs_shadow", "ps_shadow"
	}
	vs_code, ok1 := d3d_compile(vs_entry, "vs_4_0", source)
	if !ok1 { return {}, false }
	ps_code, ok2 := d3d_compile(ps_entry, "ps_4_0", source)
	if !ok2 { delete(vs_code); return {}, false }
	defer delete(ps_code)
	prog: D3D_Program
	prog.vs_code = vs_code
	if !d3d_check(st.device.CreateVertexShader(st.device, raw_data(vs_code),
		len(vs_code), nil, &prog.vs), "CreateVertexShader") {
		delete(vs_code); return {}, false
	}
	if !d3d_check(st.device.CreatePixelShader(st.device, raw_data(ps_code),
		len(ps_code), nil, &prog.ps), "CreatePixelShader") {
		d3d_release(prog.vs); delete(vs_code); return {}, false
	}
	prog.push.mvp = {1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1}
	append(&st.programs, prog)
	return Program{id = u32(len(st.programs) - 1)}, true
}

@(private)
d3d_destroy_program :: proc(dev: ^Device, prog: ^Program) {
	st := d3d_state(dev)
	if prog.id != 0 && int(prog.id) < len(st.programs) {
		p := &st.programs[prog.id]
		d3d_release(p.vs)
		d3d_release(p.ps)
		delete(p.vs_code)
		p^ = {}
		prog.id = 0
	}
}

