#+build linux:android
package main

// Android entry (SDL3 path): SDLActivity loads libSDL3.so + libmain.so
// and calls SDL_main on its native thread. The desktop main() is
// unchanged; the build tag keeps this file out of desktop builds.
//
// Before main(): unpack the curated content set from APK assets
// (/android_asset/, read via core:os) into the app's private files
// directory and chdir there, so every relative path the desktop
// client uses (data/, settings.cfg, graphics.cfg, input.cfg) works
// verbatim. Re-unpack only when assets/content-version.txt changes;
// settings.cfg is never overwritten once it exists (user settings).
// Default args force the only viable phone configuration: Vulkan
// (no desktop GL 4.6 on Android), fullscreen, menu first, touch UI
// on, dynamic resolution on. Quality defaults live in the bundled
// settings.cfg so menu changes persist across launches.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

// Odin's Android checker requires native_app_glue to be imported for
// a package with main (it is what normally calls main). Under
// SDLActivity its ANativeActivity_onCreate is never invoked; the
// import's only live effect is its @(init) redirecting stdout/stderr
// to logcat, which we want anyway.
import _ "core:sys/android/native_app_glue"

ANDROID_DEFAULT_ARGS := [?]string{
	"torcs-odin",
	"--menu",
	"--backend", "vulkan",
	"--fullscreen",
	"--touch-ui", "on",
	"--dynamic-res", "on",
}

@(export)
SDL_main :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
	context = runtime.default_context()
	android_prepare_files()
	os.args = ANDROID_DEFAULT_ARGS[:]
	main()
	return 0
}

// Private files dir via SDL (org.hoshii.torcs), with the conventional
// /data/data path as fallback if SDL is not up yet.
android_files_dir :: proc() -> string {
	if p := sdl.GetPrefPath("org.hoshii.torcs", "T-Odin-RCS"); p != nil {
		dir := strings.clone(string(cstring(p)))
		sdl.free(rawptr(p))
		return dir
	}
	return "/data/data/org.hoshii.torcs/files/"
}

android_prepare_files :: proc() {
	dir := android_files_dir()
	if err := os.make_directory_all(dir); err != nil && !os.exists(dir) {
		fmt.eprintf("[android] cannot create files dir %s: %v\n", dir, err)
		return
	}
	if err := os.chdir(dir); err != nil {
		fmt.eprintf("[android] chdir %s failed: %v\n", dir, err)
		return
	}
	fmt.printf("[android] files dir %s\n", dir)

	version, verr := os.read_entire_file("/android_asset/content-version.txt", context.allocator)
	if verr != nil {
		fmt.eprintf("[android] no content-version.txt in assets: %v\n", verr)
		return
	}
	defer delete(version)
	want := strings.trim_space(string(version))
	if have, herr := os.read_entire_file(".content-version", context.temp_allocator); herr == nil {
		if strings.trim_space(string(have)) == want {
			fmt.printf("[android] content %s already unpacked\n", want)
			return
		}
	}

	manifest, merr := os.read_entire_file("/android_asset/content-manifest.txt", context.allocator)
	if merr != nil {
		fmt.eprintf("[android] no content-manifest.txt in assets: %v\n", merr)
		return
	}
	defer delete(manifest)

	copied, skipped, failed := 0, 0, 0
	for line in strings.split_lines(string(manifest), context.temp_allocator) {
		rel := strings.trim_space(line)
		if rel == "" || strings.has_prefix(rel, "#") {
			continue
		}
		if rel == "settings.cfg" && os.exists(rel) {
			skipped += 1
			continue
		}
		data, rerr := os.read_entire_file(
			strings.concatenate({"/android_asset/", rel}, context.temp_allocator),
			context.allocator,
		)
		if rerr != nil {
			fmt.eprintf("[android] asset read failed %s: %v\n", rel, rerr)
			failed += 1
			continue
		}
		if slash := strings.last_index_byte(rel, '/'); slash > 0 {
			_ = os.make_directory_all(rel[:slash])
		}
		if werr := os.write_entire_file(rel, data); werr != nil {
			fmt.eprintf("[android] write failed %s: %v\n", rel, werr)
			failed += 1
		} else {
			copied += 1
		}
		delete(data)
	}
	fmt.printf("[android] content unpack: %d copied, %d skipped, %d failed\n",
		copied, skipped, failed)
	if failed == 0 {
		_ = os.write_entire_file(".content-version", transmute([]byte)want)
	}
}
