package main

// Renderer = window + RHI device + program/pipelines for one backend.
// Switching backends destroys and recreates the whole renderer (window
// flags differ: OPENGL vs VULKAN); the session's GPU resources are
// reloaded against the new device by the caller, race state preserved.

import "core:fmt"
import sdl "vendor:sdl3"
import vk "vendor:vulkan"
import "../rhi"

Renderer :: struct {
	backend:     rhi.Backend,
	window:      ^sdl.Window,
	gl_ctx:      sdl.GLContext,
	dev:         rhi.Device,
	prog:        rhi.Program, // Client (lit/unlit)
	sky_prog:    rhi.Program,
	shadow_prog: rhi.Program,
	convert_prog: rhi.Program, // Env_Convert (face atlas -> equirect); id 0 = unavailable
	pipe:        rhi.Pipeline,
	pipe_cull:   rhi.Pipeline,
	pipe_blend:  rhi.Pipeline,
	pipe_blend_cull: rhi.Pipeline,
	pipe_sky:    rhi.Pipeline,
	pipe_rt:       rhi.Pipeline, // color-RT variants (dynenv face pass)
	pipe_rt_cull:  rhi.Pipeline,
	pipe_sky_rt:   rhi.Pipeline,
	pipe_convert:  rhi.Pipeline, // Env_Convert quad into equirect RT
	pipe_shadow: rhi.Pipeline,      // casters, double-sided
	pipe_shadow_cull: rhi.Pipeline, // casters, back-face culled
	pipe_blob:   rhi.Pipeline, // Phase 17 contact blob (blend, no depth write)
	quad_mesh:   Mesh, // unit quad, uv in [-1,1] (blob + taillight glow)
}

// Pipeline.attrs is a slice; it must point at storage that outlives the
// Renderer value copies, hence a package-level array (never mutated).
RENDERER_ATTRS := [4]rhi.Vertex_Attr{{0, 3, 0}, {1, 3, 12}, {2, 2, 24}, {3, 3, 32}}

// Create window + device for the backend. w/h are the windowed size;
// fullscreen uses SDL3 borderless fullscreen at the desktop resolution
// (no display-mode switch), w/h are restored on leaving fullscreen.
// On failure returns ok=false and leaves nothing allocated (caller may
// fall back to GL).
create_renderer :: proc(backend: rhi.Backend, w, h: int, fullscreen: bool = false, aniso: f32 = 8, msaa: int = 0) -> (rend: Renderer, ok: bool) {
	rend.backend = backend
	flags := sdl.WINDOW_RESIZABLE
	if fullscreen { flags += sdl.WINDOW_FULLSCREEN }
	switch backend {
	case .OpenGL46: flags += sdl.WINDOW_OPENGL
	case .Vulkan: flags += sdl.WINDOW_VULKAN
	case .D3D11: // plain window; backend renders offscreen for now
	}
	if backend == .OpenGL46 {
		sdl.GL_SetAttribute(sdl.GL_CONTEXT_MAJOR_VERSION, 4)
		sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, 6)
		sdl.GL_SetAttribute(sdl.GL_CONTEXT_PROFILE_MASK,
			i32(transmute(u32)sdl.GL_CONTEXT_PROFILE_CORE))
		sdl.GL_SetAttribute(sdl.GLAttr.DOUBLEBUFFER, 1)
		sdl.GL_SetAttribute(sdl.GLAttr.DEPTH_SIZE, 24)
		if msaa > 1 {
			sdl.GL_SetAttribute(sdl.GLAttr.MULTISAMPLEBUFFERS, 1)
			sdl.GL_SetAttribute(sdl.GLAttr.MULTISAMPLESAMPLES, i32(msaa))
		}
	}
	rend.window = sdl.CreateWindow("TORCS-Odin", i32(w), i32(h), flags)
	if rend.window == nil && backend == .OpenGL46 && msaa > 1 {
		// Some drivers/GLX configs have no multisample visual
		// (llvmpipe Xvfb): retry without MSAA instead of failing.
		fmt.eprintf("[client] MSAA %dx window failed (%s), retrying without MSAA\n",
			msaa, sdl.GetError())
		sdl.GL_SetAttribute(sdl.GLAttr.MULTISAMPLEBUFFERS, 0)
		sdl.GL_SetAttribute(sdl.GLAttr.MULTISAMPLESAMPLES, 0)
		rend.window = sdl.CreateWindow("TORCS-Odin", i32(w), i32(h), flags)
	}
	if rend.window == nil {
		fmt.eprintf("[client] CreateWindow (%s) failed: %s\n",
			rhi.backend_name(backend), sdl.GetError())
		return {}, false
	}
	switch backend {
	case .OpenGL46:
		rend.gl_ctx = sdl.GL_CreateContext(rend.window)
		if rend.gl_ctx == nil {
			for minor in ([?]i32{5, 3}) {
				fmt.eprintf("[client] GL context failed (%s), retrying 4.%d\n",
					sdl.GetError(), minor)
				sdl.GL_SetAttribute(sdl.GL_CONTEXT_MINOR_VERSION, minor)
				rend.gl_ctx = sdl.GL_CreateContext(rend.window)
				if rend.gl_ctx != nil { break }
			}
		}
		if rend.gl_ctx == nil {
			fmt.eprintf("[client] GL_CreateContext failed: %s\n", sdl.GetError())
			destroy_renderer(&rend)
			return {}, false
		}
		rhi.init_gl46(&rend.dev, proc(p: rawptr, name: cstring) {
			(^rawptr)(p)^ = rawptr(sdl.GL_GetProcAddress(name))
		}, proc(user: rawptr) {
			sdl.GL_SwapWindow((^sdl.Window)(user))
		}, rawptr(rend.window))
		fmt.printf("[client] backend gl, GL version: %s\n", rhi.gl_version_string())
		if msaa > 1 { fmt.printf("[client] msaa %dx (gl default framebuffer)\n", msaa) }
	case .Vulkan:
		ext_count: u32
		exts := sdl.Vulkan_GetInstanceExtensions(&ext_count)
		info := rhi.Vulkan_Window_Info{
			instance_extensions = exts[:ext_count],
			create_surface = proc(user: rawptr, instance: rawptr) -> rawptr {
				surface: vk.SurfaceKHR
				if !sdl.Vulkan_CreateSurface((^sdl.Window)(user),
					vk.Instance(instance), nil, &surface) {
					fmt.eprintf("[client] Vulkan_CreateSurface: %s\n", sdl.GetError())
					return nil
				}
				return rawptr(uintptr(surface))
			},
			destroy_surface = proc(user: rawptr, instance: rawptr, surface: rawptr) {
				sdl.Vulkan_DestroySurface(vk.Instance(instance),
					vk.SurfaceKHR(uintptr(surface)), nil)
			},
			user = rawptr(rend.window),
			msaa = msaa,
		}
		if !rhi.init_vulkan(&rend.dev, &info) {
			fmt.eprintf("[client] Vulkan init failed\n")
			destroy_renderer(&rend)
			return {}, false
		}
		fmt.printf("[client] backend vulkan\n")
	case .D3D11:
		if !rhi.init_d3d11(&rend.dev) {
			fmt.eprintf("[client] D3D11 init failed (Windows-only backend)\n")
			destroy_renderer(&rend)
			return {}, false
		}
		fmt.printf("[client] backend d3d11 (offscreen, no present yet)\n")
	}
	prog, pok := rend.dev.create_program_kind(&rend.dev, .Client)
	if !pok {
		fmt.eprintf("[client] create_program failed on %s\n", rhi.backend_name(backend))
		destroy_renderer(&rend)
		return {}, false
	}
	rend.prog = prog
	sky_prog, sok := rend.dev.create_program_kind(&rend.dev, .Sky)
	shadow_prog, shok := rend.dev.create_program_kind(&rend.dev, .Shadow_Depth)
	if !sok || !shok {
		fmt.eprintf("[client] sky/shadow program failed on %s\n", rhi.backend_name(backend))
		destroy_renderer(&rend)
		return {}, false
	}
	rend.sky_prog = sky_prog
	rend.shadow_prog = shadow_prog
	convert_prog, cok := rend.dev.create_program_kind(&rend.dev, .Env_Convert)
	if cok && convert_prog.id != 0 {
		rend.convert_prog = convert_prog
	} else {
		fmt.eprintf("[client] env convert program failed on %s, dyn refl will stay baked\n",
			rhi.backend_name(backend))
	}
	if rend.dev.set_anisotropy != nil { rend.dev.set_anisotropy(&rend.dev, aniso) }
	attrs := RENDERER_ATTRS[:]
	rend.pipe = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true}
	rend.pipe_cull = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, cull_back = true}
	rend.pipe_blend = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, blend = true}
	rend.pipe_blend_cull = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, blend = true, cull_back = true}
	rend.pipe_sky = rhi.Pipeline{program = sky_prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, depth_write_disable = true, depth_lequal = true}
	rend.pipe_rt = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, rt_pass = true}
	rend.pipe_rt_cull = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, cull_back = true, rt_pass = true}
	rend.pipe_sky_rt = rhi.Pipeline{program = sky_prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, depth_write_disable = true, depth_lequal = true,
		rt_pass = true}
	rend.pipe_convert = rhi.Pipeline{program = rend.convert_prog, attrs = attrs,
		stride = size_of(Vertex), depth_test = false, rt_pass = true}
	rend.pipe_shadow = rhi.Pipeline{program = shadow_prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, no_color_write = true, shadow_pass = true, depth_bias = 1}
	rend.pipe_shadow_cull = rhi.Pipeline{program = shadow_prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, no_color_write = true, shadow_pass = true, depth_bias = 1,
		cull_back = true}
	rend.pipe_blob = rhi.Pipeline{program = prog, attrs = attrs, stride = size_of(Vertex),
		depth_test = true, blend = true, depth_write_disable = true,
		depth_lequal = true}
	{
		verts := [4]Vertex{
			{{-0.5, -0.5, 0}, {1, 1, 1}, {-1, -1}, {0, 0, 1}},
			{{0.5, -0.5, 0}, {1, 1, 1}, {1, -1}, {0, 0, 1}},
			{{0.5, 0.5, 0}, {1, 1, 1}, {1, 1}, {0, 0, 1}},
			{{-0.5, 0.5, 0}, {1, 1, 1}, {-1, 1}, {0, 0, 1}},
		}
		indices := [6]u32{0, 1, 2, 0, 2, 3}
		rend.quad_mesh = upload_mesh(&rend.dev, verts[:], indices[:])
	}
	return rend, true
}

// Session GPU resources must already be destroyed against rend.dev.
destroy_renderer :: proc(rend: ^Renderer) {
	if rend.dev.shutdown != nil {
		if rend.quad_mesh.vbuf.id != 0 {
			rend.dev.destroy_buffer(&rend.dev, &rend.quad_mesh.vbuf)
			rend.dev.destroy_buffer(&rend.dev, &rend.quad_mesh.ibuf)
		}
		if rend.prog.id != 0 {
			rend.dev.destroy_program(&rend.dev, &rend.prog)
		}
		if rend.sky_prog.id != 0 {
			rend.dev.destroy_program(&rend.dev, &rend.sky_prog)
		}
		if rend.shadow_prog.id != 0 {
			rend.dev.destroy_program(&rend.dev, &rend.shadow_prog)
		}
		if rend.convert_prog.id != 0 {
			rend.dev.destroy_program(&rend.dev, &rend.convert_prog)
		}
		rend.dev.shutdown(&rend.dev)
	}
	if rend.gl_ctx != nil {
		sdl.GL_DestroyContext(rend.gl_ctx)
		rend.gl_ctx = nil
	}
	if rend.window != nil {
		sdl.DestroyWindow(rend.window)
		rend.window = nil
	}
	rend^ = {}
}
