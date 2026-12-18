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

case "$MODE" in
	game) build_game ;;
	host) build_host ;;
	all)  build_game; build_host ;;
	*)    echo "usage: $0 [all|game|host]" >&2; exit 1 ;;
esac
