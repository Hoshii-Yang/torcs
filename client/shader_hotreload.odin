package main

// 0.2.0 shader hot reload (frontend speed first, backend solid
// first): under --hot-reload/--dev, watch rhi/shaders/* and rebuild
// the changed program kind between frames. Any compile failure
// keeps the previous program and logs the compiler output; the
// swap is all-or-nothing per kind.
//
//   GL:     read client_gl/sky_gl/shadow_gl twins, create_program
//   Vulkan: run glslang on client/sky/shadow twins -> SPIR-V words
//           -> create_program_spirv (glslang from $GLSLANG or
//           ~/workspace/tools/glslang/bin/glslang; missing tool
//           degrades to a log line, old program kept)
//   D3D11:  extract the D3D_HLSL literal from
//           rhi/d3d11_resources.odin -> create_program_hlsl
//           (runtime D3DCompile; Windows only, object-verified)

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "../rhi"

Shader_Watch_Entry :: struct {
	kind:      rhi.Program_Kind,
	vs_path:   string,
	fs_path:   string,
	vs_mtime:  time.Time,
	fs_mtime:  time.Time,
	have_stat: bool,
}

Shader_Watcher :: struct {
	enabled:      bool,
	entries:      [3]Shader_Watch_Entry,
	hlsl_path:    string,
	hlsl_mtime:   time.Time,
	hlsl_stat:    bool,
	reload_count: int,
	fail_count:   int,
}

shader_paths :: proc(backend: rhi.Backend,
		kind: rhi.Program_Kind) -> (vs, fs: string) {
	gl := backend == .OpenGL46
	switch kind {
	case .Client:
		return gl ? "rhi/shaders/client_gl.vert" : "rhi/shaders/client.vert",
			gl ? "rhi/shaders/client_gl.frag" : "rhi/shaders/client.frag"
	case .Sky:
		return gl ? "rhi/shaders/sky_gl.vert" : "rhi/shaders/sky.vert",
			gl ? "rhi/shaders/sky_gl.frag" : "rhi/shaders/sky.frag"
	case .Shadow_Depth:
		return gl ? "rhi/shaders/shadow_gl.vert" : "rhi/shaders/shadow.vert",
			gl ? "rhi/shaders/shadow_gl.frag" : "rhi/shaders/shadow.frag"
	case .Env_Convert:
		return "", ""
	}
	return "", ""
}

shader_watcher_init :: proc(w: ^Shader_Watcher, backend: rhi.Backend) {
	w.enabled = true
	kinds := [3]rhi.Program_Kind{.Client, .Sky, .Shadow_Depth}
	for kind, i in kinds {
		vs, fs := shader_paths(backend, kind)
		w.entries[i] = {kind = kind, vs_path = vs, fs_path = fs}
		vm, verr := os.modification_time_by_path(vs)
		fm, ferr := os.modification_time_by_path(fs)
		if verr == nil && ferr == nil {
			w.entries[i].vs_mtime = vm
			w.entries[i].fs_mtime = fm
			w.entries[i].have_stat = true
		}
	}
	w.hlsl_path = "rhi/d3d11_resources.odin"
	if m, err := os.modification_time_by_path(w.hlsl_path); err == nil {
		w.hlsl_mtime = m
		w.hlsl_stat = true
	}
	fmt.printf("[shader] hot reload watching rhi/shaders/* (%s)\n",
		rhi.backend_name(backend))
}

// Swap a rebuilt program into the renderer pipelines of its kind,
// then destroy the old one (between frames; Vulkan defers).
shader_swap :: proc(rend: ^Renderer, kind: rhi.Program_Kind,
		prog: rhi.Program) {
	old: rhi.Program
	switch kind {
	case .Client:
		old = rend.prog
		rend.prog = prog
		rend.pipe.program = prog
		rend.pipe_cull.program = prog
		rend.pipe_blend.program = prog
		rend.pipe_blend_cull.program = prog
		rend.pipe_blob.program = prog
		rend.pipe_rt.program = prog
		rend.pipe_rt_cull.program = prog
	case .Sky:
		old = rend.sky_prog
		rend.sky_prog = prog
		rend.pipe_sky.program = prog
		rend.pipe_sky_rt.program = prog
	case .Shadow_Depth:
		old = rend.shadow_prog
		rend.shadow_prog = prog
		rend.pipe_shadow.program = prog
		rend.pipe_shadow_cull.program = prog
	case .Env_Convert:
	}
	if old.id != 0 && old.id != prog.id {
		rend.dev.destroy_program(&rend.dev, &old)
	}
}

glslang_path :: proc() -> string {
	if p := os.get_env("GLSLANG", context.temp_allocator); p != "" {
		return p
	}
	home := os.get_env("HOME", context.temp_allocator)
	return strings.concatenate(
		{home, "/workspace/tools/glslang/bin/glslang"},
		context.temp_allocator)
}

// Compile one GLSL file to SPIR-V words via glslang. Caller
// deletes the returned slice.
compile_spirv :: proc(src_path: string) -> ([]u32, bool) {
	out_path := strings.concatenate({src_path, ".hot.spv"},
		context.temp_allocator)
	state, stdout, stderr, err := os.process_exec({
		command = {glslang_path(), "-V", "--target-env", "vulkan1.0",
			src_path, "-o", out_path},
	}, context.temp_allocator)
	_ = stdout
	if err != nil || !state.success {
		fmt.eprintf("[shader] glslang failed for %s: %s\n",
			src_path, string(stderr))
		return nil, false
	}
	data, rerr := os.read_entire_file(out_path, context.temp_allocator)
	os.remove(out_path)
	if rerr != nil || len(data) % 4 != 0 {
		fmt.eprintf("[shader] cannot read SPIR-V for %s\n", src_path)
		return nil, false
	}
	words := make([]u32, len(data) / 4)
	for i in 0 ..< len(words) {
		words[i] = u32(data[i * 4]) | u32(data[i * 4 + 1]) << 8 |
			u32(data[i * 4 + 2]) << 16 | u32(data[i * 4 + 3]) << 24
	}
	return words, true
}

// Extract the D3D_HLSL backtick literal from d3d11_resources.odin.
extract_hlsl :: proc(path: string) -> (string, bool) {
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil { return "", false }
	text := string(data)
	start := strings.index(text, "D3D_HLSL: string : `")
	if start < 0 { return "", false }
	rest := text[start + len("D3D_HLSL: string : `"):]
	end := strings.index(rest, "`")
	if end < 0 { return "", false }
	return rest[:end], true
}

shader_reload_kind :: proc(w: ^Shader_Watcher, rend: ^Renderer,
		e: ^Shader_Watch_Entry) -> bool {
	prog: rhi.Program
	ok: bool
	switch rend.backend {
	case .OpenGL46:
		vs, verr := os.read_entire_file(e.vs_path, context.temp_allocator)
		fs, ferr := os.read_entire_file(e.fs_path, context.temp_allocator)
		if verr != nil || ferr != nil {
			fmt.eprintf("[shader] cannot read %s/%s\n", e.vs_path, e.fs_path)
			return false
		}
		prog, ok = rend.dev.create_program(&rend.dev,
			string(vs), string(fs))
	case .Vulkan:
		if rend.dev.create_program_spirv == nil { return false }
		vs_words, vok := compile_spirv(e.vs_path)
		if !vok { return false }
		defer delete(vs_words)
		fs_words, fok := compile_spirv(e.fs_path)
		if !fok { return false }
		defer delete(fs_words)
		prog, ok = rend.dev.create_program_spirv(&rend.dev,
			vs_words, fs_words)
	case .D3D11:
		if rend.dev.create_program_hlsl == nil {
			fmt.eprintf("[shader] d3d11 hot reload unavailable on this platform\n")
			return false
		}
		src, sok := extract_hlsl(w.hlsl_path)
		if !sok {
			fmt.eprintf("[shader] cannot extract D3D_HLSL from %s\n",
				w.hlsl_path)
			return false
		}
		prog, ok = rend.dev.create_program_hlsl(&rend.dev, e.kind, src)
	}
	if !ok {
		fmt.eprintf("[shader] reload failed for %v, keeping previous program\n",
			e.kind)
		return false
	}
	shader_swap(rend, e.kind, prog)
	w.reload_count += 1
	fmt.printf("[shader] reload #%d %v (%s) ok\n",
		w.reload_count, e.kind, rhi.backend_name(rend.backend))
	return true
}

// Per-frame poll. Paths follow the renderer's current backend, so
// a B-key backend switch keeps watching the right twins.
shader_watcher_poll :: proc(w: ^Shader_Watcher, rend: ^Renderer) {
	if !w.enabled { return }
	if rend.backend == .D3D11 {
		m, err := os.modification_time_by_path(w.hlsl_path)
		if err == nil && (!w.hlsl_stat || m != w.hlsl_mtime) {
			w.hlsl_mtime = m
			w.hlsl_stat = true
			for &e in w.entries {
				if !shader_reload_kind(w, rend, &e) { w.fail_count += 1 }
			}
		}
		return
	}
	for &e in w.entries {
		vs, fs := shader_paths(rend.backend, e.kind)
		e.vs_path, e.fs_path = vs, fs
		vm, verr := os.modification_time_by_path(vs)
		fm, ferr := os.modification_time_by_path(fs)
		if verr != nil || ferr != nil { continue }
		if e.have_stat && vm == e.vs_mtime && fm == e.fs_mtime {
			continue
		}
		e.vs_mtime, e.fs_mtime, e.have_stat = vm, fm, true
		fmt.printf("[shader] change detected in %s/%s, reloading...\n",
			vs, fs)
		if !shader_reload_kind(w, rend, &e) { w.fail_count += 1 }
	}
}
