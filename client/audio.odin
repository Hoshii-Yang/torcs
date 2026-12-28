package main

import "core:fmt"
import "core:math"
import ma "vendor:miniaudio"

// Engine sound: official car sample looped, pitch mapped from rpm.
// Tire screech: procedurally synthesized band-limited friction loop in
// memory so it works with zero external WAV dependencies.
// Failure to open an audio device is non-fatal (headless machines).
Audio :: struct {
	engine:     ma.engine,
	sound:      ma.sound,
	skid_buf:   ma.audio_buffer,
	skid_sound: ma.sound,
	skid_ok:    bool,
	skid_gain:  f32,
	ok:         bool,
}

audio_init_skid :: proc(a: ^Audio) {
	SR :: 44100
	N  :: SR // 1-second seamless loop
	pcm := make([]f32, N)
	defer delete(pcm)

	// Deterministic PRNG + simple 2-pole resonant band-pass around ~1100 Hz
	// blended with dual slightly detuned tire-squeal harmonics.
	seed: u32 = 0x1357_9bdf
	bp1, bp2: f32 = 0, 0
	for i in 0 ..< N {
		seed = seed * 1664525 + 1013904223
		white := (f32(seed >> 9) / f32(1 << 23)) * 2.0 - 1.0
		// Resonant band-pass state-variable filter (~1.05 kHz at 44.1 kHz)
		f: f32 = 0.15
		q: f32 = 0.25
		hp := white - bp1 - q * bp2
		bp2 += f * hp
		bp1 += f * bp2

		t := f32(i) / f32(SR)
		// Integer-cycle frequencies so the 1.0s loop wraps cleanly.
		squeal := 0.28 * math.sin(2 * math.PI * 840 * t) +
		          0.20 * math.sin(2 * math.PI * 1360 * t) +
		          0.12 * math.sin(2 * math.PI * 1920 * t)
		// Gentle amplitude modulation (integer Hz) for rubber chatter.
		mod := 0.80 + 0.20 * math.sin(2 * math.PI * 19 * t)
		pcm[i] = clamp((bp2 * 0.55 + squeal * 0.45) * mod, -0.9, 0.9)
	}
	// Cross-fade edges for click-free looping.
	FADE :: 512
	for i in 0 ..< FADE {
		w := f32(i) / f32(FADE)
		pcm[i] *= w
		pcm[N - 1 - i] *= w
	}

	cfg := ma.audio_buffer_config_init(.f32, 1, N, raw_data(pcm), nil)
	cfg.sampleRate = SR
	if ma.audio_buffer_init_copy(&cfg, &a.skid_buf) != .SUCCESS {
		return
	}
	if ma.sound_init_from_data_source(&a.engine, (^ma.data_source)(&a.skid_buf),
		{}, nil, &a.skid_sound) != .SUCCESS {
		ma.audio_buffer_uninit(&a.skid_buf)
		return
	}
	ma.sound_set_looping(&a.skid_sound, true)
	ma.sound_set_volume(&a.skid_sound, 0)
	ma.sound_start(&a.skid_sound)
	a.skid_ok = true
}

audio_init :: proc(a: ^Audio, sample_path: cstring) {
	if ma.engine_init(nil, &a.engine) != .SUCCESS {
		fmt.eprintln("[audio] engine init failed, silent")
		return
	}
	if ma.sound_init_from_file(&a.engine, sample_path, {}, nil, nil, &a.sound) != .SUCCESS {
		fmt.eprintln("[audio] sample load failed, silent")
		ma.engine_uninit(&a.engine)
		return
	}
	ma.sound_set_looping(&a.sound, true)
	ma.sound_set_volume(&a.sound, 0.5)
	ma.sound_start(&a.sound)
	audio_init_skid(a)
	a.ok = true
	fmt.println("[audio] engine sound started")
}

audio_update :: proc(a: ^Audio, rpm, throttle: f64, skid: f32 = 0, dt: f32 = 1.0 / 60.0) {
	if !a.ok { return }
	// Sample recorded around ~3000 rpm; pitch ratio clamped sane.
	pitch := f32(clamp(rpm / 3000, 0.35, 3.2))
	ma.sound_set_pitch(&a.sound, pitch)
	ma.sound_set_volume(&a.sound, f32(0.3 + 0.5 * throttle))
	if a.skid_ok {
		target := clamp(skid, 0, 1)
		alpha := 1.0 - math.exp(-15.0 * clamp(dt, 0.0, 0.1))
		a.skid_gain += (target - a.skid_gain) * alpha
		ma.sound_set_volume(&a.skid_sound, a.skid_gain * 0.38)
		ma.sound_set_pitch(&a.skid_sound, 0.85 + a.skid_gain * 0.40)
	}
}

audio_shutdown :: proc(a: ^Audio) {
	if !a.ok { return }
	if a.skid_ok {
		ma.sound_uninit(&a.skid_sound)
		ma.audio_buffer_uninit(&a.skid_buf)
		a.skid_ok = false
	}
	ma.sound_uninit(&a.sound)
	ma.engine_uninit(&a.engine)
	a.ok = false
}
