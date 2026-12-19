#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
ODIN="${ODIN:-$HOME/workspace/tools/odin/odin}"
MODE="${1:-all}"

mkdir -p "$ROOT/build"

build_game() {
	"$ODIN" build "$ROOT/game" -build-mode:shared -out:"$ROOT/build/game.so.tmp"
	mv -f "$ROOT/build/game.so.tmp" "$ROOT/build/game.so"
	echo "[build] build/game.so"
}

build_host() {
	"$ODIN" build "$ROOT/host" -out:"$ROOT/build/host"
	echo "[build] build/host"
}

build_client() {
	"$ODIN" build "$ROOT/client" -out:"$ROOT/build/client" -extra-linker-flags:"-L$HOME/workspace/tools/sdl3/lib -Wl,-rpath,$HOME/workspace/tools/sdl3/lib"
	echo "[build] build/client"
}

build_sweep() {
	"$ODIN" build "$ROOT/tools/sweep" -out:"$ROOT/build/sweep"
	echo "[build] build/sweep"
}

build_vkprobe() {
	"$ODIN" build "$ROOT/tools/vkprobe" -out:"$ROOT/build/vkprobe" -extra-linker-flags:"-L$HOME/workspace/tools/sdl3/lib -Wl,-rpath,$HOME/workspace/tools/sdl3/lib"
	echo "[build] build/vkprobe"
}

build_golden() {
	"$ODIN" build "$ROOT/tools/golden" -out:"$ROOT/build/golden"
	echo "[build] build/golden"
}

build_release() {
	# Static single binary, optimized, no hot-reload machinery.
	"$ODIN" build "$ROOT/client" -o:speed -out:"$ROOT/build/torcs-odin" -extra-linker-flags:"-L$HOME/workspace/tools/sdl3/lib -Wl,-rpath,$HOME/workspace/tools/sdl3/lib"
	echo "[build] build/torcs-odin (release)"
}

build_test() {
	for pkg in game params track vehicle sim race assets content; do
		echo "== test $pkg"
		"$ODIN" test "$ROOT/$pkg"
	done
	# client tests (touch state machine, acceptance parse) need the
	# SDL3 link flags like build_client.
	echo "== test client"
	"$ODIN" test "$ROOT/client" -extra-linker-flags:"-L$HOME/workspace/tools/sdl3/lib -Wl,-rpath,$HOME/workspace/tools/sdl3/lib"
}

case "$MODE" in
	release) build_release ;;
	test) build_test ;;
	golden) build_golden ;;
	vkprobe) build_vkprobe ;;
	sweep) build_sweep ;;
	game) build_game ;;
	host) build_host ;;
	client) build_client ;;
	all)  build_game; build_host; build_client ;;
	*)    echo "usage: $0 [all|game|host|client|golden|release|test]" >&2; exit 1 ;;
esac
