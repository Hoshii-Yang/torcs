#!/usr/bin/env python3
"""Compare original vs Odin telemetry CSVs; print metrics, plot curves.

Usage: analyze.py [csv_dir] [shots_dir]
Defaults: build/telemetry, docs/shots (relative to repo root).
"""
import csv
import math
import os
import sys

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
CSV_DIR = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, "build/telemetry")
SHOTS = sys.argv[2] if len(sys.argv) > 2 else os.path.join(ROOT, "docs/shots")


def load(name):
    with open(os.path.join(CSV_DIR, name)) as f:
        rows = list(csv.DictReader(f))
    return {k: [float(r[k]) for r in rows] for k in rows[0]}


def rms(a, b):
    return math.sqrt(sum((x - y) ** 2 for x, y in zip(a, b)) / len(a))


def maxabs(a, b):
    return max(abs(x - y) for x, y in zip(a, b))


def shift_times(d):
    out, prev = [], d["gear"][0]
    for t, g in zip(d["t"], d["gear"]):
        if g != prev:
            out.append((t, int(prev), int(g)))
            prev = g
    return out


def stop_time(d):
    for t, v in zip(d["t"], d["vx"]):
        if abs(v) < 0.1:
            return t
    return None


def main():
    os.makedirs(SHOTS, exist_ok=True)
    for script in ["accel", "brake", "turn"]:
        o = load(f"orig-{script}.csv")
        n = load(f"odin-{script}.csv")
        assert len(o["t"]) == len(n["t"]), script
        traj = [math.hypot(ox - nx, oy - ny)
                for ox, oy, nx, ny in zip(o["x"], o["y"], n["x"], n["y"])]
        print(f"== {script} ({len(o['t'])} steps)")
        print(f"final orig: x={o['x'][-1]:.4f} y={o['y'][-1]:.4f} "
              f"speed={o['speed'][-1]:.4f} gear={int(o['gear'][-1])} rpm={o['rpm'][-1]:.1f}")
        print(f"final odin: x={n['x'][-1]:.4f} y={n['y'][-1]:.4f} "
              f"speed={n['speed'][-1]:.4f} gear={int(n['gear'][-1])} rpm={n['rpm'][-1]:.1f}")
        print(f"speed rel err final: {abs(n['speed'][-1]-o['speed'][-1])/o['speed'][-1]*100:.4f}%"
              if o["speed"][-1] > 1 else "speed final ~0 both")
        print(f"traj dev RMS={math.sqrt(sum(d*d for d in traj)/len(traj)):.4f} m "
              f"max={max(traj):.4f} m final={traj[-1]:.4f} m")
        print(f"vx RMS diff={rms(o['vx'], n['vx']):.5f} m/s max={maxabs(o['vx'], n['vx']):.5f}")
        print(f"rpm RMS diff={rms(o['rpm'], n['rpm']):.2f} max={maxabs(o['rpm'], n['rpm']):.2f}")
        print(f"yaw max diff={maxabs(o['yaw'], n['yaw']):.6f} rad")
        print(f"shifts orig={shift_times(o)}")
        print(f"shifts odin={shift_times(n)}")
        if script == "brake":
            print(f"stop time orig={stop_time(o)} odin={stop_time(n)}; "
                  f"distance orig={o['x'][-1]:.4f} odin={n['x'][-1]:.4f} "
                  f"rel err={abs(n['x'][-1]-o['x'][-1])/o['x'][-1]*100:.4f}%")
        if script == "turn":
            # steady-state yaw rate over last 2 s
            for name, d in [("orig", o), ("odin", n)]:
                i = len(d["t"]) - 1000
                yr = (d["yaw"][-1] - d["yaw"][i]) / (d["t"][-1] - d["t"][i])
                print(f"{name} yaw rate last2s={yr:.5f} rad/s "
                      f"radius={d['speed'][-1]/abs(yr):.2f} m latacc={d['speed'][-1]*abs(yr):.3f} m/s2")

        fig, axes = plt.subplots(2, 2, figsize=(11, 7))
        fig.suptitle(f"SimuV2.1 telemetry: {script} (orig C++ vs Odin)")
        ax = axes[0][0]
        ax.plot(o["t"], o["speed"], label="orig")
        ax.plot(n["t"], n["speed"], "--", label="odin")
        ax.set_xlabel("t [s]"); ax.set_ylabel("speed [m/s]"); ax.legend(); ax.grid(True)
        ax = axes[0][1]
        ax.plot(o["t"], o["rpm"], label="orig")
        ax.plot(n["t"], n["rpm"], "--", label="odin")
        ax.set_xlabel("t [s]"); ax.set_ylabel("rpm"); ax.legend(); ax.grid(True)
        ax = axes[1][0]
        ax.plot(o["x"], o["y"], label="orig")
        ax.plot(n["x"], n["y"], "--", label="odin")
        ax.set_xlabel("x [m]"); ax.set_ylabel("y [m]"); ax.legend(); ax.grid(True)
        ax.axis("equal")
        ax = axes[1][1]
        ax.plot(o["t"], traj)
        ax.set_xlabel("t [s]"); ax.set_ylabel("trajectory deviation [m]"); ax.grid(True)
        fig.tight_layout()
        out = os.path.join(SHOTS, f"telemetry-{script}.png")
        fig.savefig(out, dpi=110)
        plt.close(fig)
        print(f"plot {out}")


if __name__ == "__main__":
    main()
