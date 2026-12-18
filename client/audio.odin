package main

import "core:fmt"
import ma "vendor:miniaudio"

// Engine sound: official car sample looped, pitch mapped from rpm.
// Failure to open an audio device is non-fatal (headless machines).
Audio :: struct {
	engine: ma.engine,
	sound:  ma.sound,
	ok:     bool,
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
	a.ok = true
	fmt.println("[audio] engine sound started")
}

audio_update :: proc(a: ^Audio, rpm, throttle: f64) {
	if !a.ok { return }
	// Sample recorded around ~3000 rpm; pitch ratio clamped sane.
	pitch := f32(clamp(rpm / 3000, 0.35, 3.2))
	ma.sound_set_pitch(&a.sound, pitch)
	ma.sound_set_volume(&a.sound, f32(0.3 + 0.5 * throttle))
}

audio_shutdown :: proc(a: ^Audio) {
	if !a.ok { return }
	ma.sound_uninit(&a.sound)
	ma.engine_uninit(&a.engine)
	a.ok = false
}
