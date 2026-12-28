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

Resume: an interrupted download leaves data/.tmp/<kind>-<directory>.zip.part
behind; the next run sends `Range: bytes=<have>-` and appends (servers that
ignore Range and answer 200 cause a clean restart of that entry). The
sha256 is computed over the whole file (resumed prefix included) before
extraction; a mismatch deletes the partial so the next run starts fresh.

Progress (for the in-game CONTENT DOWNLOAD settings row):
--progress-file PATH atomically rewrites a JSON status there ~4x/s:
{state, percent, done_bytes, total_bytes, done_items, total_items,
 current, speed_bps, eta_s, failed, message}. done_bytes counts installed
(skipped) entries plus in-flight partial bytes, so percent is the fraction
of the whole set present on disk; speed/ETA use session bytes only.

Licenses: per-entry in assets.json (mostly Free Art License, some
CC-BY / GPL); the index copy is kept at data/assets.json for attribution.
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import sys
import threading
import time
import urllib.error
import urllib.request
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ASSETS_URL = "https://www.speed-dreams.net/assets.json"
UA = {"User-Agent": "torcs-odin-fetch/1.1"}


class Progress:
    """Thread-safe progress accounting + atomic JSON status file."""

    def __init__(self, path, total_bytes, total_items):
        self.path = path
        self.total_bytes = total_bytes
        self.total_items = total_items
        self.lock = threading.Lock()
        self.installed_bytes = 0
        self.partial = {}
        self.done_items = 0
        self.failed = 0
        self.current = ""
        self.message = ""
        self.state = "running"
        self.session_bytes = 0
        self.started = time.monotonic()
        self._last_write = 0.0
        self._speed = 0.0
        self._speed_at = self.started
        self._speed_bytes = 0

    def _done_bytes(self):
        return self.installed_bytes + sum(self.partial.values())

    def write(self, force=False):
        if not self.path:
            return
        now = time.monotonic()
        if not force and now - self._last_write < 0.25:
            return
        self._last_write = now
        dt = now - self._speed_at
        if dt >= 0.5:
            inst = (self.session_bytes - self._speed_bytes) / dt
            self._speed = inst if self._speed == 0 else \
                0.6 * self._speed + 0.4 * inst
            self._speed_at = now
            self._speed_bytes = self.session_bytes
        done = min(self._done_bytes(), self.total_bytes)
        remaining = max(self.total_bytes - done, 0)
        eta = int(remaining / self._speed) if self._speed > 1024 else -1
        if self.state == "done":
            eta = 0
        payload = {
            "state": self.state,
            "percent": round(100.0 * done / self.total_bytes, 2)
                       if self.total_bytes else 100.0,
            "done_bytes": done,
            "total_bytes": self.total_bytes,
            "done_items": self.done_items,
            "total_items": self.total_items,
            "current": self.current,
            "speed_bps": int(self._speed),
            "eta_s": eta,
            "failed": self.failed,
            "message": self.message,
            "updated": int(time.time()),
        }
        tmp = self.path + ".tmp"
        try:
            os.makedirs(os.path.dirname(os.path.abspath(self.path)),
                        exist_ok=True)
            with open(tmp, "w") as f:
                json.dump(payload, f)
            os.replace(tmp, self.path)
        except OSError:
            pass

    def partial_bytes(self, key, have, new=0):
        with self.lock:
            self.partial[key] = have
            self.session_bytes += new
            self.current = key
            self.write()

    def entry_done(self, key, size, ok):
        with self.lock:
            self.partial.pop(key, None)
            if ok:
                self.installed_bytes += size
                self.done_items += 1
            else:
                self.failed += 1
            self.write(force=True)

    def finish(self, ok, message=""):
        with self.lock:
            self.state = "done" if ok else "failed"
            self.message = message
            self.current = ""
            self.write(force=True)


def entry_dest(data, kind, entry):
    if kind == "tracks":
        return os.path.join(data, "tracks", entry.get("category", "misc"))
    return os.path.join(data, "cars", "models")


def already_fetched(data, kind, entry):
    target = os.path.join(entry_dest(data, kind, entry), entry["directory"])
    marker = os.path.join(target, ".fetched")
    try:
        with open(marker) as f:
            return f.read().strip() == entry["hash"]
    except OSError:
        return False


def download_resumable(entry, part, key, prog):
    """Download entry['url'] to `part`, resuming via Range when possible.
    Returns (sha256_hex, size). Raises on network/HTTP errors, keeping
    the .part file for the next run."""
    expected = int(entry.get("size") or 0)
    have = os.path.getsize(part) if os.path.isfile(part) else 0
    if expected and have > expected:
        os.remove(part)
        have = 0
    h = hashlib.sha256()
    if have:
        with open(part, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
    if expected and have == expected:
        prog.partial_bytes(key, have)
        return h.hexdigest(), have
    headers = dict(UA)
    if have:
        headers["Range"] = f"bytes={have}-"
    req = urllib.request.Request(entry["url"], headers=headers)
    try:
        resp = urllib.request.urlopen(req, timeout=300)
    except urllib.error.HTTPError as e:
        if e.code == 416 and have:
            os.remove(part)
            return download_resumable(entry, part, key, prog)
        raise
    with resp:
        status = getattr(resp, "status", 200)
        if have and status != 206:
            have = 0
            h = hashlib.sha256()
        mode = "ab" if have else "wb"
        prog.partial_bytes(key, have)
        with open(part, mode) as f:
            while True:
                chunk = resp.read(1 << 20)
                if not chunk:
                    break
                f.write(chunk)
                h.update(chunk)
                have += len(chunk)
                prog.partial_bytes(key, have, new=len(chunk))
    return h.hexdigest(), have


def _safe_segment(val):
    if not isinstance(val, str) or not val or val in (".", ".."):
        return False
    return "/" not in val and "\\" not in val and os.sep not in val


def fetch_one(data, kind, entry, prog):
    directory = entry.get("directory", "")
    category = entry.get("category", "misc") if kind == "tracks" else "models"
    key = f"{kind}:{directory}"
    size = int(entry.get("size") or 0)
    if not _safe_segment(directory) or not _safe_segment(category):
        prog.entry_done(key, size, ok=False)
        return (kind, str(directory), "UNSAFE ENTRY PATH", 0)
    url = entry.get("url", "")
    if not isinstance(url, str) or not url.startswith(("https://", "http://")):
        prog.entry_done(key, size, ok=False)
        return (kind, directory, f"UNSAFE URL {url}", 0)
    if already_fetched(data, kind, entry):
        prog.entry_done(key, size, ok=True)
        return (kind, directory, "skip", 0)
    dest = entry_dest(data, kind, entry)
    target = os.path.join(dest, directory)
    os.makedirs(dest, exist_ok=True)
    tmpdir = os.path.join(data, ".tmp")
    os.makedirs(tmpdir, exist_ok=True)
    part = os.path.join(tmpdir, f"{kind}-{directory}.zip.part")
    try:
        digest, got = download_resumable(entry, part, key, prog)
    except Exception as e:
        prog.entry_done(key, size, ok=False)
        return (kind, directory, f"ERROR {e} (partial kept)", 0)
    if digest != entry["hash"]:
        os.remove(part)
        prog.entry_done(key, size, ok=False)
        return (kind, directory, f"HASH MISMATCH got {digest}", got)
    try:
        with zipfile.ZipFile(part) as z:
            for name in z.namelist():
                full = os.path.normpath(os.path.join(dest, name))
                if not full.startswith(os.path.normpath(dest) + os.sep):
                    os.remove(part)
                    prog.entry_done(key, size, ok=False)
                    return (kind, directory, f"UNSAFE PATH {name}", got)
            z.extractall(dest)
    except zipfile.BadZipFile as e:
        os.remove(part)
        prog.entry_done(key, size, ok=False)
        return (kind, directory, f"BAD ZIP {e}", got)
    os.remove(part)
    if not os.path.isdir(target):
        prog.entry_done(key, size, ok=False)
        return (kind, directory, "EXTRACTED BUT DIR MISSING", got)
    with open(os.path.join(target, ".fetched"), "w") as f:
        f.write(entry["hash"] + "\n")
    prog.entry_done(key, size, ok=True)
    return (kind, directory, "ok", got)


def main(argv=None):
    ap = argparse.ArgumentParser(description="Fetch Speed Dreams content")
    ap.add_argument("--progress-file", default="")
    ap.add_argument("--assets-file", default="")
    ap.add_argument("--data-dir", default=os.path.join(ROOT, "data"))
    ap.add_argument("--only", default="")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--workers", type=int, default=8)
    args = ap.parse_args(argv)
    data = args.data_dir
    os.makedirs(data, exist_ok=True)
    if args.assets_file:
        with open(args.assets_file, "rb") as f:
            raw = f.read()
    else:
        req = urllib.request.Request(ASSETS_URL, headers=UA)
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
    with open(os.path.join(data, "assets.json"), "wb") as f:
        f.write(raw)
    assets = json.loads(raw)
    jobs = [("tracks", e) for e in assets["tracks"]] + \
           [("cars", e) for e in assets["cars"]]
    if args.only:
        want = set(args.only.split(","))
        jobs = [(k, e) for k, e in jobs if f"{k}:{e['directory']}" in want]
    if args.limit > 0:
        jobs = jobs[:args.limit]
    total_bytes = sum(int(e.get("size") or 0) for _, e in jobs)
    print(f"{len(assets['tracks'])} tracks, {len(assets['cars'])} cars, "
          f"{total_bytes / 1e9:.2f} GB to fetch ({len(jobs)} entries)",
          flush=True)
    prog = Progress(args.progress_file, total_bytes, len(jobs))
    prog.write(force=True)
    done = fail = 0
    downloaded = 0
    try:
        with concurrent.futures.ThreadPoolExecutor(
                max_workers=max(1, args.workers)) as pool:
            futs = [pool.submit(fetch_one, data, k, e, prog) for k, e in jobs]
            for fut in concurrent.futures.as_completed(futs):
                kind, directory, status, size = fut.result()
                downloaded += size
                if status in ("ok", "skip"):
                    done += 1
                else:
                    fail += 1
                print(f"[{done + fail}/{len(jobs)}] {kind} {directory}: "
                      f"{status}", flush=True)
    except KeyboardInterrupt:
        prog.finish(False, "interrupted; partials kept for resume")
        print("interrupted; partials kept for resume", flush=True)
        return 130
    prog.finish(fail == 0,
                "" if fail == 0 else f"{fail} entries failed; run again to resume")
    print(f"done={done} fail={fail} downloaded={downloaded / 1e9:.2f} GB")
    return 1 if fail else 0


if __name__ == "__main__":
    sys.exit(main())
