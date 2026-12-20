package main

// Phase 15 GT-style baked reflections: a static low-resolution
// equirect environment map generated once per session load (track +
// time-of-day preset), never re-rendered per frame -- the Gran
// Turismo approach of pre-baked env maps + Fresnel instead of
// realtime reflection passes. Source is the track's
// background-sky.png panorama when present (and no preset sky),
// otherwise the analytic gradient sky; both get a sun disc/halo and
// a ground hemisphere so downward reflections read as asphalt/grass
// bounce instead of sky. Roughness sampling uses the texture mip
// chain (256x128, 8 levels) exactly like GT's blurred env mips.

import "core:math"
import "../rhi"

ENV_W :: 256
ENV_H :: 128
ENV_MAX_LOD :: f32(5) // roughness 1 samples mip 5 (8x4, near-average)

// Panorama pixels retained from the sky load (owned copy, freed by
// the caller after env generation).
Sky_Pixels :: struct {
	pixels: []u8, // RGBA8, row 0 = image top
	w, h:   int,
	v_top:  f32, // first non-black row fraction (dome UV start)
}

env_clamp01 :: proc(v: f32) -> f32 { return clamp(v, 0, 1) }

env_mix3 :: proc(a, b: [3]f32, t: f32) -> [3]f32 {
	return {a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t,
		a.z + (b.z - a.z) * t}
}

// Sample the panorama for a world direction. The sky dome maps
// azimuth a (atan2(y,x), 0 = +x) to u = fract(a/2pi) and keeps the
// image horizon near v = 0.42 with the bottom rim at v = 0.84
// (build_sky_dome); mirror that mapping here so reflections agree
// with the visible sky.
env_sample_pano :: proc(sky: ^Sky_Pixels, dir: [3]f32) -> [3]f32 {
	az := math.atan2(dir.y, dir.x)
	u := az / (2 * math.PI)
	u -= math.floor(u)
	elev := math.asin(clamp(dir.z, -1, 1)) // -pi/2..pi/2
	v: f32
	if elev >= 0 {
		t := elev / (math.PI / 2) // 0 horizon .. 1 zenith
		v = 0.42 + (sky.v_top - 0.42) * t
	} else {
		t := -elev / (math.PI / 2)
		v = 0.42 + (0.84 - 0.42) * t
	}
	x := int(u * f32(sky.w)) % sky.w
	y := clamp(int(v * f32(sky.h)), 0, sky.h - 1)
	i := (y * sky.w + x) * 4
	return {f32(sky.pixels[i]) / 255, f32(sky.pixels[i + 1]) / 255,
		f32(sky.pixels[i + 2]) / 255}
}

// Analytic gradient sky matching sky.frag (horizon->zenith pow curve)
// plus a darkened ground hemisphere below the horizon.
env_sample_gradient :: proc(l: ^Lighting, dir: [3]f32,
		ground: [3]f32) -> [3]f32 {
	if dir.z >= 0 {
		t := math.pow(clamp(dir.z, 0, 1), 0.55)
		return env_mix3(l.sky_horizon, l.sky_zenith, t)
	}
	t := clamp(-dir.z * 4.0, 0, 1) // GT4: thin sharp horizon band
	return env_mix3(l.sky_horizon, ground, t)
}

// Generate the static env map texture. sky may be nil (gradient
// fallback); when a time-of-day preset is active the panorama is
// skipped so reflections match the preset gradient sky, mirroring
// the sky dome choice in render_frame.
build_env_map :: proc(dev: ^rhi.Device, l: ^Lighting,
		sky: ^Sky_Pixels) -> rhi.Texture {
	use_pano := sky != nil && sky.w > 0 && l.preset == "" && l.weather != "overcast"
	// Ground hemisphere: fog colour darkened toward asphalt grey.
	// GT4 phase4: darker ground hemisphere (asphalt/grass bounce
	// is dark); sharper horizon layer on the paint.
	ground := [3]f32{
		l.fog_color.x * 0.18 + 0.02,
		l.fog_color.y * 0.18 + 0.02,
		l.fog_color.z * 0.18 + 0.02,
	}
	pixels := make([]u8, ENV_W * ENV_H * 4)
	defer delete(pixels)
	for y in 0 ..< ENV_H {
		// v: 0 zenith .. 0.5 horizon .. 1 nadir (shader acos mapping)
		polar := (f32(y) + 0.5) / ENV_H * math.PI
		sin_p, cos_p := math.sin(polar), math.cos(polar)
		for x in 0 ..< ENV_W {
			az := ((f32(x) + 0.5) / ENV_W - 0.5) * 2 * math.PI
			dir := [3]f32{sin_p * math.cos(az), sin_p * math.sin(az), cos_p}
			c: [3]f32
			if use_pano {
				// Same saturation as the sky shader so paint
				// reflections match the visible sky.
				c = sky_pano_calibrate(env_sample_pano(sky, dir),
					l.sky_saturation)
				// Blend the lower hemisphere to ground colour: the
				// panorama bottom is scenery at eye level, not the
				// surface under the car.
				if dir.z < 0 {
					t := clamp(-dir.z * 4.0, 0, 1) // GT4: thin sharp horizon band
					c = env_mix3(c, ground, t * 0.85)
				}
			} else {
				c = env_sample_gradient(l, dir, ground)
			}
			// Baked sun disc + halo (Mie shape, same as sky glow):
			// this is what streaks across car paint at grazing
			// angles. LDR texture, so disc clamps to white-hot.
			mu := max(dir.x * l.sun_dir.x + dir.y * l.sun_dir.y +
				dir.z * l.sun_dir.z, 0)
			glow := math.pow(mu, 600) * 2.2 + math.pow(mu, 90) * 0.55 +
				math.pow(mu, 8) * 0.16
			c.x += l.sun_color.x * glow
			c.y += l.sun_color.y * glow
			c.z += l.sun_color.z * glow
			i := (y * ENV_W + x) * 4
			pixels[i] = u8(env_clamp01(c.x) * 255)
			pixels[i + 1] = u8(env_clamp01(c.y) * 255)
			pixels[i + 2] = u8(env_clamp01(c.z) * 255)
			pixels[i + 3] = 255
		}
	}
	return dev.create_texture_rgba(dev, ENV_W, ENV_H, pixels)
}
