#!/usr/bin/env python3
"""Local test for fetch_content.py: Range resume, sha256 gate, progress
JSON, skip-marker. Serves zips from an in-process HTTP server that
honours Range; no network beyond 127.0.0.1. Run: python3 tools/fetch_content_test.py
"""
import hashlib
import http.server
import io
import json
import os
import sys
import tempfile
import threading
import zipfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fetch_content as fc

RANGES = []


def make_zip(dirname, payload):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_STORED) as z:
        z.writestr(f"{dirname}/{dirname}.xml", payload)
    return buf.getvalue()


class Handler(http.server.BaseHTTPRequestHandler):
    blobs = {}

    def log_message(self, *a):
        pass

    def do_GET(self):
        blob = self.blobs.get(self.path)
        if blob is None:
            self.send_response(404); self.end_headers(); return
        rng = self.headers.get("Range")
        RANGES.append((self.path, rng))
        if rng:
            start = int(rng.split("=")[1].split("-")[0])
            body = blob[start:]
            self.send_response(206)
            self.send_header("Content-Range",
                             f"bytes {start}-{len(blob)-1}/{len(blob)}")
        else:
            body = blob
            self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def main():
    track_zip = make_zip("demotrack", b"<track/>" + b"x" * 200000)
    car_zip = make_zip("democar", b"<car/>" + b"y" * 100000)
    Handler.blobs = {"/t.zip": track_zip, "/c.zip": car_zip,
                     "/bad.zip": make_zip("badcar", b"z" * 5000)}
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    port = srv.server_address[1]
    threading.Thread(target=srv.serve_forever, daemon=True).start()

    def entry(name, cat, path, blob, bad_hash=False):
        return {"name": name, "category": cat, "directory": name,
                "url": f"http://127.0.0.1:{port}{path}",
                "hash": ("0" * 64 if bad_hash
                         else hashlib.sha256(blob).hexdigest()),
                "size": str(len(blob))}

    with tempfile.TemporaryDirectory() as td:
        data = os.path.join(td, "data")
        assets = {"tracks": [entry("demotrack", "circuit", "/t.zip", track_zip)],
                  "cars": [entry("democar", "gt", "/c.zip", car_zip)]}
        assets_path = os.path.join(td, "assets.json")
        with open(assets_path, "w") as f:
            json.dump(assets, f)
        prog_path = os.path.join(data, ".download-progress.json")

        # Pre-seed a partial track zip: first 40% already on disk.
        part_dir = os.path.join(data, ".tmp")
        os.makedirs(part_dir)
        cut = len(track_zip) * 2 // 5
        with open(os.path.join(part_dir, "tracks-demotrack.zip.part"),
                  "wb") as f:
            f.write(track_zip[:cut])

        rc = fc.main(["--assets-file", assets_path, "--data-dir", data,
                      "--progress-file", prog_path, "--workers", "2"])
        assert rc == 0, rc
        assert ("/t.zip", f"bytes={cut}-") in RANGES, RANGES
        assert os.path.isfile(os.path.join(
            data, "tracks", "circuit", "demotrack", "demotrack.xml"))
        assert os.path.isfile(os.path.join(
            data, "cars", "models", "democar", "democar.xml"))
        assert not os.listdir(part_dir), "partials cleaned after success"
        prog = json.load(open(prog_path))
        assert prog["state"] == "done" and prog["percent"] == 100.0, prog
        assert prog["done_items"] == prog["total_items"] == 2, prog
        assert prog["eta_s"] == 0 and prog["failed"] == 0, prog

        # Re-run: markers skip everything, still 100%.
        rc = fc.main(["--assets-file", assets_path, "--data-dir", data,
                      "--progress-file", prog_path])
        assert rc == 0
        prog = json.load(open(prog_path))
        assert prog["state"] == "done" and prog["percent"] == 100.0, prog

        # Hash mismatch: fails, partial removed, progress says failed.
        assets["cars"] = [entry("badcar", "gt", "/bad.zip",
                                Handler.blobs["/bad.zip"], bad_hash=True)]
        with open(assets_path, "w") as f:
            json.dump(assets, f)
        rc = fc.main(["--assets-file", assets_path, "--data-dir", data,
                      "--progress-file", prog_path,
                      "--only", "cars:badcar"])
        assert rc == 1, rc
        prog = json.load(open(prog_path))
        assert prog["state"] == "failed" and prog["failed"] == 1, prog
        assert not os.path.exists(os.path.join(
            part_dir, "cars-badcar.zip.part"))

        # Unsafe category/directory traversal and non-HTTP(S) URL are rejected.
        bad_dir = entry("evil", "gt", "/c.zip", car_zip)
        bad_dir["directory"] = "../escape"
        bad_cat = entry("eviltrack", "../../escape", "/t.zip", track_zip)
        bad_url = entry("filecar", "gt", "/c.zip", car_zip)
        bad_url["url"] = "file:///etc/passwd"
        assets = {"tracks": [bad_cat], "cars": [bad_dir, bad_url]}
        with open(assets_path, "w") as f:
            json.dump(assets, f)
        rc = fc.main(["--assets-file", assets_path, "--data-dir", data,
                      "--progress-file", prog_path])
        assert rc == 1, rc
        prog = json.load(open(prog_path))
        assert prog["state"] == "failed" and prog["failed"] == 3, prog
    srv.shutdown()
    print("fetch_content_test OK (resume Range, sha256, progress, skip, safety)")


if __name__ == "__main__":
    main()
