#!/usr/bin/env bash
# T-Odin-RCS Android probe: build libtorcsprobe.so (arm64) and bundle the APK.
# See docs/ANDROID_REPORT.md for toolchain setup. No gradle: Odin's own
# `odin bundle android` runs aapt2/d8/apksigner from the SDK build-tools.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS="${TOOLS:-$HOME/workspace/tools}"
ODIN="${ODIN:-$TOOLS/odin/odin}"
MIN_API="${MIN_API:-29}"   # Android 10; Odin's lowest. Target phone is 14+.

export JAVA_HOME="${JAVA_HOME:-$TOOLS/jdk21}"
export ODIN_ANDROID_NDK="${ODIN_ANDROID_NDK:-$TOOLS/android-ndk-r30}"
export ODIN_ANDROID_SDK="${ODIN_ANDROID_SDK:-$TOOLS/android-sdk}"
export PATH="$JAVA_HOME/bin:$PATH"

# Debug signing key (standard Android debug keystore, generated once).
KEYSTORE="${ANDROID_KEYSTORE:-$HOME/.android/debug.keystore}"
if [ ! -f "$KEYSTORE" ]; then
	mkdir -p "$(dirname "$KEYSTORE")"
	keytool -genkeypair -keystore "$KEYSTORE" -storepass android -keypass android \
		-alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
		-dname "CN=Android Debug,O=Android,C=US"
fi

mkdir -p "$ROOT/android/app/lib/arm64-v8a" "$ROOT/dist"
"$ODIN" build "$ROOT/android/probe" \
	-target:linux_arm64 -subtarget:android \
	-minimum-os-version:"$MIN_API" \
	-build-mode:shared \
	-out:"$ROOT/android/app/lib/arm64-v8a/libtorcsprobe.so"

"$ODIN" bundle android "$ROOT/android/app" \
	-minimum-os-version:"$MIN_API" \
	-android-keystore:"$KEYSTORE" \
	-android-keystore-alias:androiddebugkey \
	-android-keystore-password:android \
	-out:"$ROOT/dist/torcs-probe.apk"

ls -lh "$ROOT/dist/torcs-probe.apk"
