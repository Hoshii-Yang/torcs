#!/usr/bin/env bash
# Headless verification of client --hot-reload (Phase 12).
# Builds game.so + client, runs autopilot under xvfb, changes the exported
# target speed scale (1.0 -> 0.5) and rebuilds game.so while driving, then
# feeds a truncated library and a version-mismatched library and checks that
# the old version is kept and the run continues. Prints PASS or FAIL.
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
ODIN="${ODIN:-$HOME/workspace/tools/odin/odin}"
LOG_DIR="$ROOT/build/hotreload_test"
mkdir -p "$LOG_DIR"
BASE_LOG="$LOG_DIR/baseline.log"
HOT_LOG="$LOG_DIR/hot.log"
BACKUP="$(mktemp /tmp/torcs-game-odin.XXXXXX)"
V99_LIB="/tmp/torcs-game-v99.so"
CLIENT_PID=""

fail() {
	echo "FAIL: $*"
	exit 1
}

restore_game_source() {
	if [ -f "$BACKUP" ]; then
		cp "$BACKUP" "$ROOT/game/game.odin"
	fi
	# Leave a valid default game.so behind.
	"$ODIN" build "$ROOT/game" -build-mode:shared -out:"$ROOT/build/game.so.restore.tmp" >/dev/null 2>&1 && \
		mv -f "$ROOT/build/game.so.restore.tmp" "$ROOT/build/game.so" || true
	rm -f "$BACKUP" "$V99_LIB"
}
trap 'restore_game_source' EXIT

wait_log() {
	local file="$1" pattern="$2" timeout_s="$3" waited=0
	while ! grep -q -- "$pattern" "$file" 2>/dev/null; do
		if [ -n "$CLIENT_PID" ] && ! kill -0 "$CLIENT_PID" 2>/dev/null; then
			return 1
		fi
		if [ "$waited" -ge $((timeout_s * 10)) ]; then
			return 1
		fi
		sleep 0.1
		waited=$((waited + 1))
	done
	return 0
}

frame_line() {
	# frame_line <log> <frame number>
	grep -E "\[hotreload\] frame=$2 " "$1" | tail -n 1
}

field() {
	# field "key=value" string -> value
	echo "$2" | tr ' ' '\n' | sed -n "s/^$1=//p" | head -n 1
}

command -v xvfb-run >/dev/null || fail "xvfb-run not found"
[ -x "$ODIN" ] || fail "odin not found at $ODIN"

cp "$ROOT/game/game.odin" "$BACKUP" || fail "cannot back up game/game.odin"

echo "[test] building game.so + client"
./build.sh game >/dev/null || fail "game build failed"
./build.sh client >/dev/null || fail "client build failed"

COMMON_ARGS=(--autopilot --hot-reload --res 320x240 --scene off --shadows off)
echo "[test] baseline run (target_speed_scale=1.0, 400 frames)"
timeout 90 xvfb-run -a ./build/client "${COMMON_ARGS[@]}" --frames 400 >"$BASE_LOG" 2>&1 || \
	fail "baseline client run failed (see $BASE_LOG)"
BASE_LINE="$(frame_line "$BASE_LOG" 350)"
[ -n "$BASE_LINE" ] || fail "baseline log missing frame=350 line"
BASE_SPEED="$(field speed_kmh "$BASE_LINE")"
BASE_SCALE="$(field target_speed_scale "$BASE_LINE")"
[ -n "$BASE_SPEED" ] && [ -n "$BASE_SCALE" ] || fail "cannot parse baseline frame 350: $BASE_LINE"
echo "[test] baseline frame=350 speed=${BASE_SPEED} scale=${BASE_SCALE}"
[ "$BASE_SCALE" = "1.00" ] || fail "baseline scale is $BASE_SCALE, expected 1.00"

echo "[test] prebuilding version-mismatch library (v99)"
sed -i 's/^GAME_API_VERSION :: 2$/GAME_API_VERSION :: 99/' game/game.odin || fail "sed version failed"
"$ODIN" build "$ROOT/game" -build-mode:shared -out:"$V99_LIB" >/dev/null 2>&1 || fail "v99 game build failed"
cp "$BACKUP" game/game.odin || fail "restore game.odin failed"
./build.sh game >/dev/null || fail "restore default game.so failed"

echo "[test] hot-reload run (600 frames)"
timeout 90 xvfb-run -a ./build/client "${COMMON_ARGS[@]}" --frames 600 >"$HOT_LOG" 2>&1 &
CLIENT_PID=$!

wait_log "$HOT_LOG" "frame=30 " 20 || fail "hot run did not reach frame 30 (log: $HOT_LOG)"
echo "[test] rebuilding game.so with AUTOPILOT_TARGET_SPEED_SCALE 1.0 -> 0.5"
sed -i 's/^AUTOPILOT_TARGET_SPEED_SCALE :: 1.0$/AUTOPILOT_TARGET_SPEED_SCALE :: 0.5/' game/game.odin || \
	fail "sed scale failed"
grep -q '^AUTOPILOT_TARGET_SPEED_SCALE :: 0.5$' game/game.odin || fail "scale edit did not apply"
./build.sh game >/dev/null || fail "0.5 game build failed"

wait_log "$HOT_LOG" "reload success" 20 || fail "reload success not logged (log: $HOT_LOG)"
echo "[test] reload success logged; checking params changed"
grep -q "reload success.*target_speed_scale=0.50" "$HOT_LOG" || \
	fail "reload success line does not report 0.50 scale"
# Wait until a frame line after the reload shows the new params.
wait_log "$HOT_LOG" "frame=350 ver=2 target_speed_scale=0.50" 10 || \
	fail "no frame=350 line with new scale (log: $HOT_LOG)"

HOT_LINE="$(frame_line "$HOT_LOG" 350)"
HOT_SPEED="$(field speed_kmh "$HOT_LINE")"
HOT_SCALE="$(field target_speed_scale "$HOT_LINE")"
HOT_TIME="$(field time "$HOT_LINE")"
echo "[test] hot frame=350 speed=${HOT_SPEED} scale=${HOT_SCALE} time=${HOT_TIME}"
[ "$HOT_SCALE" = "0.50" ] || fail "frame=350 scale is $HOT_SCALE, expected 0.50"

# Continuity: time must keep increasing across the reload, not reset to 0.
FIRST_SUCCESS_FRAME="$(grep -oE '\[hotreload\] frame=[0-9]+' "$HOT_LOG" | head -n 1)"
LAST_FRAME_TIME=$(grep -oE '\[hotreload\] frame=[0-9]+ .*time=[0-9.]+' "$HOT_LOG" | tail -n 1 | sed 's/.*time=//')
[ -n "$LAST_FRAME_TIME" ] || fail "cannot parse last time"
awk -v t="$LAST_FRAME_TIME" 'BEGIN { exit !(t > 5.0) }' || \
	fail "time did not keep increasing after reload (last time=$LAST_FRAME_TIME)"
# Position/time right after reload must continue (not reset to start/time 0).
RELOAD_LINE=$(grep -n "reload success" "$HOT_LOG" | head -n 1 | cut -d: -f1)
PRE_LINE=$(head -n $((RELOAD_LINE - 1)) "$HOT_LOG" | grep '\[hotreload\] frame=' | tail -n 1)
POST_LINE=$(tail -n +$((RELOAD_LINE + 1)) "$HOT_LOG" | grep '\[hotreload\] frame=' | head -n 1)
PRE_TIME=$(field time "$PRE_LINE")
POST_TIME=$(field time "$POST_LINE")
[ -n "$PRE_TIME" ] && [ -n "$POST_TIME" ] || fail "missing frame lines around reload"
awk -v a="$PRE_TIME" -v b="$POST_TIME" 'BEGIN { exit !(b > a && a > 0) }' || \
	fail "state not continuous across reload (pre time=$PRE_TIME post time=$POST_TIME)"
echo "[test] state continuous across reload: time $PRE_TIME -> $POST_TIME"

# Observable behaviour change: with 0.5 scale the car brakes earlier for the
# first corner, so its speed at frame 350 must be clearly below the baseline.
awk -v h="$HOT_SPEED" -v b="$BASE_SPEED" 'BEGIN { exit !(h < b - 15.0) }' || \
	fail "no observable speed change: hot=$HOT_SPEED baseline=$BASE_SPEED (expected hot < baseline - 15)"

echo "[test] feeding truncated/broken game.so"
printf 'this is not a shared library\n' > build/game.so
# Guarantee a new mtime even on coarse filesystems.
touch -d "+2 seconds" build/game.so 2>/dev/null || touch build/game.so
wait_log "$HOT_LOG" "reload failed" 10 || fail "broken .so reload failure not logged"
wait_log "$HOT_LOG" "reload failed.*keeping previous" 2 || true
# After the failed reload the old v2/0.5 params must remain active.
sleep 0.3
POST_BROKEN_LINE=$(grep '\[hotreload\] frame=' "$HOT_LOG" | tail -n 1)
POST_BROKEN_SCALE=$(field target_speed_scale "$POST_BROKEN_LINE")
[ "$POST_BROKEN_SCALE" = "0.50" ] || fail "old version not kept after broken .so (scale=$POST_BROKEN_SCALE)"
echo "[test] broken .so rejected, old params retained (scale=$POST_BROKEN_SCALE)"

echo "[test] feeding version-mismatch game.so (v99)"
cp "$V99_LIB" build/game.so
touch -d "+4 seconds" build/game.so 2>/dev/null || touch build/game.so
wait_log "$HOT_LOG" "version mismatch" 10 || fail "version mismatch not logged"
sleep 0.3
POST_VER_LINE=$(grep '\[hotreload\] frame=' "$HOT_LOG" | tail -n 1)
POST_VER_SCALE=$(field target_speed_scale "$POST_VER_LINE")
[ "$POST_VER_SCALE" = "0.50" ] || fail "old version not kept after version mismatch (scale=$POST_VER_SCALE)"
echo "[test] version mismatch rejected, old params retained (scale=$POST_VER_SCALE)"

wait "$CLIENT_PID" || fail "client exited with error after hot reload tests (see $HOT_LOG)"
CLIENT_PID=""
echo "[test] client completed 600 frames without crashing"

# Final sanity: one successful reload, two rejected reloads, no reset.
grep -c "reload success" "$HOT_LOG" | grep -q '^1$' || fail "expected exactly 1 reload success"
grep -q "reload failed" "$HOT_LOG" || fail "missing broken .so failure log"
grep -q "version mismatch" "$HOT_LOG" || fail "missing version mismatch log"
grep -q "rendered 600 frames" "$HOT_LOG" || fail "client did not render all 600 frames"

echo "PASS: hot reload + state continuity + broken/version-mismatch rejection"
