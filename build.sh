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

build_golden() {
	"$ODIN" build "$ROOT/tools/golden" -out:"$ROOT/build/golden"
	echo "[build] build/golden"
}

case "$MODE" in
	golden) build_golden ;;
	game) build_game ;;
	host) build_host ;;
	client) build_client ;;
	all)  build_game; build_host; build_client ;;
	*)    echo "usage: $0 [all|game|host|client]" >&2; exit 1 ;;
esac
