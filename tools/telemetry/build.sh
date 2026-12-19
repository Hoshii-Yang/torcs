#!/usr/bin/env bash
# Build the original SimuV2.1 telemetry harness + Odin counterpart.
# Original sources are compiled in place from reference/ (not copied).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REF="$ROOT/reference/speed-dreams-2.3.0/src"
SIM="$REF/modules/simu/simuv2.1"
OUT="$ROOT/build/telemetry"
mkdir -p "$OUT"

python3 "$ROOT/tools/telemetry/gen_params.py" \
  "$ROOT/reference/speed-dreams-data/data/cars/models/sc-cavallo-360/sc-cavallo-360.xml" \
  "$OUT/parm_table.h"

INC="-I$ROOT/tools/telemetry/stub_include -I$OUT -I$REF/interfaces \
-I$REF/libs/tgf -I$REF/libs/robottools -I$REF/libs/portability \
-I$REF/libs/math -I$SIM -I$SIM/SOLID-2.0/include"
CXXFLAGS="-std=c++17 -O2 -DHAVE_CONFIG_H -DTRACE_LEVEL=3 -w"

OBJS=""
for f in aero axle brake car categories differential engine simu steer \
         susp transmission wheel; do
  g++ $CXXFLAGS -c "$SIM/$f.cpp" -o "$OUT/$f.o" $INC
  OBJS="$OBJS $OUT/$f.o"
done
g++ $CXXFLAGS -c "$REF/libs/robottools/rttrack.cpp" -o "$OUT/rttrack.o" $INC
g++ $CXXFLAGS -c "$ROOT/tools/telemetry/stubs.cpp" -o "$OUT/stubs.o" $INC
g++ $CXXFLAGS -c "$ROOT/tools/telemetry/main.cpp" -o "$OUT/main.o" $INC
g++ $OBJS "$OUT/rttrack.o" "$OUT/stubs.o" "$OUT/main.o" -lm \
  -o "$OUT/telemetry-orig"
echo "[build] build/telemetry/telemetry-orig"

ODIN="${ODIN:-$HOME/workspace/tools/odin/odin}"
"$ODIN" build "$ROOT/tools/telemetry/odin" -out:"$OUT/telemetry-odin"
echo "[build] build/telemetry/telemetry-odin"
