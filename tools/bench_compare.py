#!/usr/bin/env python3
"""Compare a --bench run against docs/perf-baseline.txt key numbers.

Usage: tools/bench_compare.py [bench-output.txt]
Without a file, prints the recorded baseline for reference.
Baseline source: docs/PERF_REPORT.md (Phase 11, software rendering).
"""
import re
import sys
from pathlib import Path

BASELINE = {
    "jarama_gl_frame_ms": 72.09,
    "nord_gl_frame_ms": 31.59,
    "jarama_tris": 8193,
    "nord_tris": 66589,
}

def main() -> int:
    if len(sys.argv) < 2:
        print("baseline (Phase 11, llvmpipe 960x540):", BASELINE)
        print("run: xvfb-run -a ./build/torcs-odin --bench --track jarama > bench.txt")
        print("then: tools/bench_compare.py bench.txt")
        return 0
    text = Path(sys.argv[1]).read_text(errors="ignore")
    m = re.search(r"frame_mean=([0-9.]+)", text) or re.search(r"avg frame ([0-9.]+)", text)
    if not m:
        print("no frame-mean found in bench output; raw tail:")
        print("\n".join(text.splitlines()[-5:]))
        return 1
    print(f"frame mean {m.group(1)} ms (baseline jarama_gl {BASELINE['jarama_gl_frame_ms']} / nord_gl {BASELINE['nord_gl_frame_ms']}, software rendering, same-machine comparison only)")
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
