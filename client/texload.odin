package main

// Phase 11: parallel texture decoding for scene load. Workers decode
// image files to RGBA pixels (stb/SGI + alpha scan); GPU upload stays
// on the main thread (GL context / Vulkan queue ownership).

import "core:c"
import "core:strings"
import "core:sync"
import "core:thread"
import stbi "vendor:stb/image"
import "../assets"

Decoded_Tex :: struct {
	w, h:   int,
	pixels: []u8, // owned, RGBA8; nil when failed
	alpha:  bool,
	ok:     bool,
}

decode_texture_file :: proc(path: string) -> Decoded_Tex {
	if strings.has_suffix(strings.to_lower(path, context.temp_allocator), ".rgb") {
		w, h, pixels, ok := assets.load_sgi_rgba(path)
		if !ok { return {} }
		return Decoded_Tex{w, h, pixels, has_transparency(pixels), true}
	}
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	w, h, comp: c.int
	raw := stbi.load(cpath, &w, &h, &comp, 4)
	if raw == nil { return {} }
	defer stbi.image_free(raw)
	pixels := make([]u8, int(w) * int(h) * 4)
	copy(pixels, raw[:int(w)*int(h)*4])
	return Decoded_Tex{int(w), int(h), pixels, has_transparency(pixels), true}
}

Tex_Job :: struct {
	paths:   []string,
	results: []Decoded_Tex,
	next:    int, // atomic work counter
}

tex_worker :: proc(job: ^Tex_Job) {
	for {
		i := sync.atomic_add(&job.next, 1)
		if i >= len(job.paths) { return }
		job.results[i] = decode_texture_file(job.paths[i])
		free_all(context.temp_allocator)
	}
}

// Decode all paths with up to 4 workers; results parallel to paths.
// Caller owns pixels (delete each). Falls back to serial for tiny sets.
decode_textures_parallel :: proc(paths: []string) -> []Decoded_Tex {
	results := make([]Decoded_Tex, len(paths))
	if len(paths) < 8 {
		for path, i in paths { results[i] = decode_texture_file(path) }
		return results
	}
	job := Tex_Job{paths = paths, results = results}
	workers := min(4, len(paths))
	threads: [4]^thread.Thread
	for i in 0 ..< workers {
		threads[i] = thread.create_and_start_with_data(&job, proc(data: rawptr) {
			tex_worker((^Tex_Job)(data))
		})
	}
	for i in 0 ..< workers {
		thread.join(threads[i])
		thread.destroy(threads[i])
	}
	return results
}
