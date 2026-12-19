#!/usr/bin/env python3
"""Fetch the full Speed Dreams content set (tracks + cars).

Since Speed Dreams 2.4 the content lives in per-asset repositories indexed
by the official assets database (the same one the in-game download manager
uses): https://www.speed-dreams.net/assets.json

Each entry is a zip whose root is the content directory. We download all
tracks and cars, verify sha256, and extract into:

    data/tracks/<category>/<directory>/...
    data/cars/models/<directory>/...

data/ is gitignored (several GB). Re-running skips entries already
extracted (marker file .fetched with the expected hash).

Licenses: per-entry in assets.json (mostly Free Art License, some
CC-BY / GPL); the index copy is kept at data/assets.json for attribution.
"""
import concurrent.futures
import hashlib
import json
import os
import sys
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.join(ROOT, "data")
ASSETS_URL = "https://www.speed-dreams.net/assets.json"


def fetch_one(kind, entry):
    category = entry.get("category", "misc")
    directory = entry["directory"]
    if kind == "tracks":
        dest = os.path.join(DATA, "tracks", category)
    else:
        dest = os.path.join(DATA, "cars", "models")
    target = os.path.join(dest, directory)
    marker = os.path.join(target, ".fetched")
    if os.path.isfile(marker):
        with open(marker) as f:
            if f.read().strip() == entry["hash"]:
                return (kind, directory, "skip", 0)
    os.makedirs(dest, exist_ok=True)
    tmp = os.path.join(DATA, ".tmp", f"{kind}-{directory}.zip")
    os.makedirs(os.path.dirname(tmp), exist_ok=True)
    req = urllib.request.Request(entry["url"], headers={"User-Agent": "torcs-odin-fetch/1.0"})
    h = hashlib.sha256()
    size = 0
    with urllib.request.urlopen(req, timeout=300) as r, open(tmp, "wb") as f:
        while True:
            chunk = r.read(1 << 20)
            if not chunk:
                break
            f.write(chunk)
            h.update(chunk)
            size += len(chunk)
    if h.hexdigest() != entry["hash"]:
        os.remove(tmp)
        return (kind, directory, f"HASH MISMATCH got {h.hexdigest()}", size)
    with zipfile.ZipFile(tmp) as z:
        for name in z.namelist():
            # zip-slip guard: every member must stay under dest
            full = os.path.normpath(os.path.join(dest, name))
            if not full.startswith(os.path.normpath(dest) + os.sep):
                os.remove(tmp)
                return (kind, directory, f"UNSAFE PATH {name}", size)
        z.extractall(dest)
    os.remove(tmp)
    if not os.path.isdir(target):
        return (kind, directory, "EXTRACTED BUT DIR MISSING", size)
    with open(marker, "w") as f:
        f.write(entry["hash"] + "\n")
    return (kind, directory, "ok", size)


def main():
    os.makedirs(DATA, exist_ok=True)
    req = urllib.request.Request(ASSETS_URL, headers={"User-Agent": "torcs-odin-fetch/1.0"})
    with urllib.request.urlopen(req, timeout=60) as r:
        raw = r.read()
    with open(os.path.join(DATA, "assets.json"), "wb") as f:
        f.write(raw)
    assets = json.loads(raw)
    jobs = [("tracks", e) for e in assets["tracks"]] + [("cars", e) for e in assets["cars"]]
    print(f"{len(assets['tracks'])} tracks, {len(assets['cars'])} cars, "
          f"{sum(int(e['size']) for _, e in jobs) / 1e9:.2f} GB to fetch", flush=True)
    done = fail = 0
    total = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        futs = [pool.submit(fetch_one, k, e) for k, e in jobs]
        for fut in concurrent.futures.as_completed(futs):
            kind, directory, status, size = fut.result()
            total += size
            if status in ("ok", "skip"):
                done += 1
            else:
                fail += 1
            print(f"[{done + fail}/{len(jobs)}] {kind} {directory}: {status}", flush=True)
    print(f"done={done} fail={fail} downloaded={total / 1e9:.2f} GB")
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
