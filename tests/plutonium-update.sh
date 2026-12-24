#!/bin/bash
# Unit test for kit/tools/plutonium-update.py using a local loopback HTTP server.
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
updater="$repo/kit/tools/plutonium-update.py"

/usr/bin/python3 - "$updater" <<'PY'
import functools
import hashlib
import http.server
import json
import os
import subprocess
import sys
import tempfile
import threading

updater = sys.argv[1]

with tempfile.TemporaryDirectory(prefix="sil-pl-upd-") as tmp:
    srv_dir = os.path.join(tmp, "cdn")
    files_dir = os.path.join(srv_dir, "files")
    pl_dir = os.path.join(tmp, "Plutonium")
    os.makedirs(files_dir, exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "bin"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "zone"), exist_ok=True)

    # Seed old files + protected user/Siliconium files
    with open(os.path.join(pl_dir, "bin", "plutonium-launcher-win32.exe"), "wb") as f:
        f.write(b"MZold-launcher")
    with open(os.path.join(pl_dir, "bin", "plutonium-bootstrapper-win32.exe"), "wb") as f:
        f.write(b"MZold-bootstrapper")
    with open(os.path.join(pl_dir, "info.json"), "w") as f:
        json.dump({"revision": 5369, "launchTarget": "bin/plutonium-launcher-win32.exe"}, f)
    with open(os.path.join(pl_dir, "config.json"), "w") as f:
        f.write('{"token":"keep-me"}')
    with open(os.path.join(pl_dir, "bin", "dxvk.conf"), "w") as f:
        f.write("keep-dxvk")
    with open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin"), "wb") as f:
        f.write(b"keep-shaders")

    def put_cdn(content: bytes) -> dict:
        h = hashlib.sha1(content).hexdigest()
        with open(os.path.join(files_dir, h), "wb") as f:
            f.write(content)
        return {"size": len(content), "hash": h}

    new_launcher = b"MZnew-launcher-5417"
    new_boot = b"MZnew-bootstrapper-5417"
    new_ff = b"FFnew-t6-mp"
    bad_trav = b"should-never-write"

    m_launcher = put_cdn(new_launcher)
    m_boot = put_cdn(new_boot)
    m_ff = put_cdn(new_ff)
    m_trav = put_cdn(bad_trav)

    handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=srv_dir)

    class QuietHandler(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *args, **kwargs):
            super().__init__(*args, directory=srv_dir, **kwargs)
        def log_message(self, format, *args):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), QuietHandler)
    port = server.server_address[1]
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()

    try:
        base = f"http://127.0.0.1:{port}"
        info = {
            "revision": 5417,
            "files": [
                {"name": "bin/plutonium-launcher-win32.exe", **m_launcher},
                {"name": "bin/plutonium-bootstrapper-win32.exe", **m_boot},
                {"name": "storage/t6/zone/plutonium_mp.ff", **m_ff},
                {"name": "../escape.txt", **m_trav},
                {"name": "config.json", **m_trav},
            ],
        }
        with open(os.path.join(srv_dir, "info.json"), "w") as f:
            json.dump(info, f)
        prod = {
            "manifests": [f"{base}/info.json"],
            "baseUrl": f"{base}/files/",
            "launchTarget": "bin/plutonium-launcher-win32.exe",
        }
        with open(os.path.join(srv_dir, "prod.json"), "w") as f:
            json.dump(prod, f)

        env = dict(os.environ)
        env["SIL_PLUTONIUM_TEST_MANIFEST"] = f"{base}/prod.json"

        # 1. status reports update available
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "status", pl_dir],
            env=env, capture_output=True, text=True, check=True,
        )
        st = json.loads(res.stdout)
        assert st["localRevision"] == 5369, st
        assert st["remoteRevision"] == 5417, st
        assert st["updateAvailable"] is True, st

        # 2. update applies changed files and preserves protected files
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "update", pl_dir],
            env=env, capture_output=True, text=True, check=True,
        )
        assert open(os.path.join(pl_dir, "bin", "plutonium-launcher-win32.exe"), "rb").read() == new_launcher
        assert open(os.path.join(pl_dir, "bin", "plutonium-bootstrapper-win32.exe"), "rb").read() == new_boot
        assert open(os.path.join(pl_dir, "storage", "t6", "zone", "plutonium_mp.ff"), "rb").read() == new_ff
        assert json.load(open(os.path.join(pl_dir, "info.json")))["revision"] == 5417
        assert open(os.path.join(pl_dir, "config.json")).read() == '{"token":"keep-me"}'
        assert open(os.path.join(pl_dir, "bin", "dxvk.conf")).read() == "keep-dxvk"
        assert open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin"), "rb").read() == b"keep-shaders"
        assert not os.path.exists(os.path.join(tmp, "escape.txt"))

        # 3. fast-path up-to-date check
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "status", pl_dir],
            env=env, capture_output=True, text=True, check=True,
        )
        st2 = json.loads(res.stdout)
        assert st2["localRevision"] == 5417 and st2["updateAvailable"] is False, st2
    finally:
        server.shutdown()

    # 4. --best-effort returns 0 when offline / unreachable
    env_off = dict(os.environ)
    env_off["SIL_PLUTONIUM_TEST_MANIFEST"] = "http://127.0.0.1:1/prod.json"
    res = subprocess.run(
        ["/usr/bin/python3", "-I", updater, "update", pl_dir, "--best-effort", "--timeout", "1"],
        env=env_off, capture_output=True, text=True, check=True,
    )
    assert "Warning:" in res.stderr, res.stderr

print("plutonium-update: PASS")
PY
