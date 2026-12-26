#!/usr/bin/env bash
# T-Odin-RCS formal Android game APK (arm64-v8a, SDL3 + Vulkan + touch).
#
# No gradle: odin builds client/ as libmain.so (SDL_main in
# client/android_entry.odin), SDLActivity Java sources are
# compiled with javac + d8, resources/assets linked with aapt2, then
# zipalign (-P 16) + apksigner. See docs/ANDROID_GAME_APK.md.
#
# Toolchain (~/workspace/tools): odin, jdk21, android-ndk-r30,
# android-sdk (build-tools 35.0.0, platform android-35),
# sdl3-android/lib/arm64-v8a/libSDL3.so, sdl3-src (SDLActivity java).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="${TOOLS:-$HOME/workspace/tools}"
ODIN="${ODIN:-$TOOLS/odin/odin}"
MIN_API="${MIN_API:-29}"
OUT="${OUT:-$ROOT/dist/torcs-odin-alpha2.0.0_100-android-arm64.apk}"
STAGE="$ROOT/build/android-game"
CONTENT_VERSION="alpha2.0.0_100-android1"

export JAVA_HOME="${JAVA_HOME:-$TOOLS/jdk21}"
export ODIN_ANDROID_NDK="${ODIN_ANDROID_NDK:-$TOOLS/android-ndk-r30}"
export ODIN_ANDROID_SDK="${ODIN_ANDROID_SDK:-$TOOLS/android-sdk}"
export PATH="$JAVA_HOME/bin:$PATH"
NDK_BIN="$ODIN_ANDROID_NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
BUILD_TOOLS="$ODIN_ANDROID_SDK/build-tools/35.0.0"
ANDROID_JAR="$ODIN_ANDROID_SDK/platforms/android-35/android.jar"
SDL_ANDROID_LIB="${SDL_ANDROID_LIB:-$TOOLS/sdl3-android/lib/arm64-v8a/libSDL3.so}"
SDL_JAVA_SRC="${SDL_JAVA_SRC:-$TOOLS/sdl3-src/android-project/app/src/main/java}"

# --- vendor static libs for Android (built once, kept in tools/) ---
# miniaudio: Odin's own script builds every ABI (~80s).
if [ ! -f "$TOOLS/odin/vendor/miniaudio/lib/android/arm64-v8a/miniaudio.a" ]; then
	echo "[apk] building miniaudio for Android (one-time)"
	ODIN_ROOT="$TOOLS/odin" sh "$TOOLS/odin/vendor/miniaudio/src/build_miniaudio_android.sh"
fi
# stb_image: upstream vendor only ships x86_64 stb_image.a and picks
# it for every Linux target, which lld rejects for aarch64. Build an
# arm64 archive and add an Android branch to the vendor LIB selection
# (idempotent; tools/ only, not this repo).
STB_A="$TOOLS/odin/vendor/stb/lib/android/arm64-v8a/stb_image.a"
if [ ! -f "$STB_A" ]; then
	echo "[apk] building stb_image for Android arm64 (one-time)"
	mkdir -p "$(dirname "$STB_A")" "$STAGE/stb"
	"$NDK_BIN/clang" --target="aarch64-linux-android$MIN_API" -c -O2 -Os -fPIC \
		"$TOOLS/odin/vendor/stb/src/stb_image.c" -o "$STAGE/stb/stb_image.o"
	"$NDK_BIN/llvm-ar" rcs "$STB_A" "$STAGE/stb/stb_image.o"
fi
STB_ODIN="$TOOLS/odin/vendor/stb/image/stb_image.odin"
if ! grep -q "ODIN_PLATFORM_SUBTARGET == .Android" "$STB_ODIN"; then
	echo "[apk] patching vendor stb_image.odin for Android LIB selection"
	python3 - "$STB_ODIN" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
old = 'LIB :: (\n\t     "../lib/stb_image.lib"'
new = ('LIB :: (\n\t     "../lib/android/arm64-v8a/stb_image.a" '
       'when ODIN_PLATFORM_SUBTARGET == .Android\n'
       '\telse "../lib/stb_image.lib"')
assert old in s, "stb_image.odin LIB shape changed; patch manually"
open(p, "w").write(s.replace(old, new, 1))
PYEOF
fi

# --- native game library ---
rm -rf "$STAGE"
mkdir -p "$STAGE/lib/arm64-v8a" "$STAGE/assets" "$STAGE/classes" "$STAGE/res/mipmap-xxxhdpi" "$ROOT/dist"
echo "[apk] odin build client (linux_arm64/android, shared, speed)"
"$ODIN" build "$ROOT/client" \
	-target:linux_arm64 -subtarget:android \
	-minimum-os-version:"$MIN_API" \
	-build-mode:shared -o:speed \
	-out:"$STAGE/lib/arm64-v8a/libmain.so" \
	-extra-linker-flags:"-L$(dirname "$SDL_ANDROID_LIB")"
"$NDK_BIN/llvm-strip" "$STAGE/lib/arm64-v8a/libmain.so"
cp "$SDL_ANDROID_LIB" "$STAGE/lib/arm64-v8a/libSDL3.so"

# --- curated content into assets (see docs/ANDROID_GAME_APK.md) ---
# Base pair (Jarama + Cavallo, the desktop defaults) + shared
# textures + a small variety set. Excludes source art (*.xcf*,
# *-src.ac, previews, .osg) and .rgb duplicates of a same-stem .png.
echo "[apk] staging curated content"
python3 - "$ROOT" "$STAGE/assets" "$CONTENT_VERSION" <<'PYEOF'
import os, shutil, sys
root, assets, version = sys.argv[1], sys.argv[2], sys.argv[3]
dirs = [
    "reference/speed-dreams-data/data/tracks/circuit/jarama",
    "reference/speed-dreams-data/data/cars/models/sc-cavallo-360",
    "reference/speed-dreams-data/data/data/textures",
    "data/tracks/speedway/e-track-5",
    "data/tracks/road/e-track-4",
    "data/tracks/road/spring",
    "data/cars/models/trb1-cavallo-360rb",
    "data/cars/models/trb1-zaxxon-rb",
    "data/cars/models/ls2-morley-r900",
]
def excluded(name):
    return (name.startswith(".")
            or name.endswith((".xcf.bz2", ".xcf", ".osg", "-src.ac"))
            or "-preview" in name or name == "CMakeLists.txt")
manifest = []
total = 0
for d in dirs:
    src = os.path.join(root, d)
    if not os.path.isdir(src):
        sys.exit(f"curated content dir missing: {d} (fetch content first)")
    files = []
    for r, _, fs in os.walk(src):
        for f in fs:
            files.append(os.path.join(r, f))
    png_stems = {os.path.splitext(p)[0] for p in files
                 if p.lower().endswith(".png")}
    for p in sorted(files):
        name = os.path.basename(p)
        if excluded(name):
            continue
        if p.lower().endswith(".rgb") and os.path.splitext(p)[0] in png_stems:
            continue
        rel = os.path.relpath(p, root)
        dst = os.path.join(assets, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copyfile(p, dst)
        manifest.append(rel)
        total += os.path.getsize(p)
for cfg in ("graphics.cfg", "input.cfg"):
    shutil.copyfile(os.path.join(root, cfg), os.path.join(assets, cfg))
    manifest.append(cfg)
# First-install settings: Vulkan/fullscreen/touch, medium-ish quality
# (render_scale 0.85 + dynamic res), TIME=track (DAY/DUSK in menu;
# night hidden). Never overwritten on upgrade (android_entry).
settings = """# T-Odin-RCS Android first-install settings; menu changes persist.
backend=vulkan
res=0x0
fullscreen=on
shadows=1024
msaa=0
aniso=4
time=
weather=clear
reflections=0.70
bloom=0.55
render_scale=0.85
contact_ao=on
touch_ui=on
menu_theme=xmb
track=jarama
car=sc-cavallo-360
dynamic_res=on
"""
open(os.path.join(assets, "settings.cfg"), "w").write(settings)
manifest.append("settings.cfg")
open(os.path.join(assets, "content-manifest.txt"), "w").write(
    "\n".join(sorted(manifest)) + "\n")
open(os.path.join(assets, "content-version.txt"), "w").write(version + "\n")
print(f"[apk] curated content: {len(manifest)} files, {total/1048576:.1f} MiB raw")
PYEOF

# Launcher icon: centre crop of the alpha2 dusk shot.
python3 - "$ROOT/docs/shots/alpha2-scene-dusk.jpg" "$STAGE/res/mipmap-xxxhdpi/ic_launcher.png" <<'PYEOF'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB")
w, h = im.size
side = min(w, h)
im.crop(((w - side) // 2, (h - side) // 2,
         (w + side) // 2, (h + side) // 2)).resize((192, 192)).save(sys.argv[2])
PYEOF
cp -r "$ROOT/android/game/res/values" "$STAGE/res/"

# --- Java: SDLActivity -> classes.dex ---
echo "[apk] javac SDLActivity + d8"
find "$SDL_JAVA_SRC" -name '*.java' > "$STAGE/java-sources.txt"
javac -source 17 -target 17 -cp "$ANDROID_JAR" -d "$STAGE/classes" @"$STAGE/java-sources.txt"
"$BUILD_TOOLS/d8" --lib "$ANDROID_JAR" --min-api "$MIN_API" \
	--output "$STAGE" $(find "$STAGE/classes" -name '*.class')

# --- resources + assets + manifest -> unsigned apk ---
echo "[apk] aapt2 compile/link"
"$BUILD_TOOLS/aapt2" compile --dir "$STAGE/res" -o "$STAGE/res.zip"
"$BUILD_TOOLS/aapt2" link \
	-I "$ANDROID_JAR" \
	--manifest "$ROOT/android/game/AndroidManifest.xml" \
	-A "$STAGE/assets" \
	--min-sdk-version "$MIN_API" --target-sdk-version 35 \
	-o "$STAGE/unsigned.apk" "$STAGE/res.zip"

# Native libs + dex stored uncompressed (16KB page alignment via
# zipalign -P 16; extractNativeLibs=false in the manifest).
echo "[apk] zip dex+libs, zipalign, sign"
(cd "$STAGE" && zip -q -0 unsigned.apk classes.dex lib/arm64-v8a/libmain.so lib/arm64-v8a/libSDL3.so)
"$BUILD_TOOLS/zipalign" -f -P 16 4 "$STAGE/unsigned.apk" "$STAGE/aligned.apk"

KEYSTORE="${ANDROID_KEYSTORE:-$HOME/.android/debug.keystore}"
if [ ! -f "$KEYSTORE" ]; then
	mkdir -p "$(dirname "$KEYSTORE")"
	keytool -genkeypair -keystore "$KEYSTORE" -storepass android -keypass android \
		-alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
		-dname "CN=Android Debug,O=Android,C=US"
fi
"$BUILD_TOOLS/apksigner" sign \
	--ks "$KEYSTORE" --ks-key-alias androiddebugkey \
	--ks-pass pass:android --key-pass pass:android \
	--out "$OUT" "$STAGE/aligned.apk"
rm -f "$OUT.idsig"

echo "[apk] verify"
"$BUILD_TOOLS/apksigner" verify --verbose "$OUT"
"$BUILD_TOOLS/zipalign" -c -P 16 4 "$OUT" && echo "[apk] zipalign -P 16 OK"
ls -lh "$OUT"
sha256sum "$OUT"
