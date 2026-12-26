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
import android "core:sys/android"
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

// core:os /android_asset paths need an AssetManager registered via
// android.asset_set_manager. native_app_glue does that inside
// ANativeActivity_onCreate, which SDLActivity never calls -- without
// this every asset read fails, content unpacks nothing, the catalog
// is empty and main() exits instantly (alpha2.0.0_107 flash-crash on
// device). Register it here through SDL's JNI handles instead.
android_register_asset_manager :: proc() -> bool {
	env := (^android.JNIEnv)(sdl.GetAndroidJNIEnv())
	activity := android.jobject(sdl.GetAndroidActivity())
	if env == nil || activity == nil {
		fmt.eprintf("[android] no JNI env/activity from SDL\n")
		return false
	}
	call :: proc(env: ^android.JNIEnv, object: android.jobject, name, signature: cstring) -> android.jobject {
		class := env->GetObjectClass(object)
		defer env->DeleteLocalRef(class)
		method := env->GetMethodID(class, name, signature)
		if method == nil {
			env->ExceptionClear()
			return nil
		}
		result := env->CallObjectMethodA(object, method, nil)
		if env->ExceptionCheck() != android.JNI_FALSE {
			env->ExceptionClear()
			return nil
		}
		return result
	}
	app_context := call(env, activity, "getApplicationContext", "()Landroid/content/Context;")
	if app_context == nil {
		fmt.eprintf("[android] getApplicationContext failed\n")
		return false
	}
	defer env->DeleteLocalRef(app_context)
	assets := call(env, app_context, "getAssets", "()Landroid/content/res/AssetManager;")
	if assets == nil {
		fmt.eprintf("[android] getAssets failed\n")
		return false
	}
	defer env->DeleteLocalRef(assets)
	ok := android.asset_set_manager(env, assets)
	fmt.printf("[android] asset manager registered: %v\n", ok)
	return ok
}

@(export)
SDL_main :: proc "c" (argc: c.int, argv: [^]cstring) -> c.int {
	context = runtime.default_context()
	// Diag APK: log to app external storage (visible in file
	// manager, no permission) + Download attempt + private dir.
	{
		paths: [dynamic]string
		if ext := sdl.GetAndroidExternalStoragePath(); ext != nil {
			append(&paths, strings.concatenate({string(ext), "/torcs-diag.log"}))
		}
		append(&paths, "/sdcard/Download/torcs-diag.log")
		append(&paths, strings.concatenate({android_files_dir(), "torcs-diag.log"}))
		diag_init(paths[:])
	}
	diag_log("SDL_main entry")
	diag_log("register asset manager: %v", android_register_asset_manager())
	android_prepare_files()
	diag_log("prepare files done, entering main")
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
			diag_log("content %s already unpacked", want)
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
	diag_log("unpack done: %d copied %d skipped %d failed", copied, skipped, failed)
	if failed == 0 {
		_ = os.write_entire_file(".content-version", transmute([]byte)want)
	}
}
