#!/usr/bin/env bash
# One-shot local verification: build + tests + golden + sweep +
# backend-test. Each step prints PASS/FAIL/SKIP; exit code aggregates.
# Usage: tools/verify.sh [--dry-run]
set -u
cd "$(dirname "$0")/.."
DRY=0; [ "${1:-}" = "--dry-run" ] && DRY=1
fail=0
step() {
  name="$1"; shift
  if [ "$DRY" = 1 ]; then echo "DRY-RUN $name: $*"; return; fi
  echo "== $name: $*"
  if "$@"; then echo "PASS $name"; else echo "FAIL $name"; fail=1; fi
}
skip() { echo "SKIP $1 ($2)"; }
step build-release ./build.sh release
step unit-tests ./build.sh test
step build-golden ./build.sh golden
if [ "$DRY" = 1 ]; then
  echo "DRY-RUN golden-hash: ./build/golden | grep 433eadd906ac353a"
elif ./build/golden 2>/dev/null | grep -q 433eadd906ac353a; then
  echo "PASS golden-hash"
else
  echo "FAIL golden-hash"; fail=1
fi
if [ -d data ] && [ -n "$(ls data 2>/dev/null)" ]; then
  step build-sweep ./build.sh sweep
  step sweep ./build/sweep
  step sweep-scenes ./build/sweep --scenes
else
  skip sweep "data/ not fetched"
fi
if command -v xvfb-run >/dev/null 2>&1; then
  step backend-test xvfb-run -a ./build/torcs-odin --backend-test --frames 180
else
  skip backend-test "no xvfb-run"
fi
[ "$fail" = 0 ] && echo "VERIFY OK" || echo "VERIFY FAILED"
exit "$fail"
