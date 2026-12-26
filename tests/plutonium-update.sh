#!/bin/bash
# Unit test for kit/tools/plutonium-update.py using a local loopback HTTP server.
set -euo pipefail

repo=$(cd -- "$(dirname -- "$0")/.." && pwd)
updater="$repo/kit/tools/plutonium-update.py"

/usr/bin/python3 - "$updater" <<'PY'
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
    files2_dir = os.path.join(srv_dir, "files2")
    pl_dir = os.path.join(tmp, "Plutonium")
    outside_dir = os.path.join(tmp, "outside_dir")
    outside_dir2 = os.path.join(tmp, "outside_dir2")
    outside_file = os.path.join(tmp, "outside_secret.txt")
    os.makedirs(files_dir, exist_ok=True)
    os.makedirs(files2_dir, exist_ok=True)
    os.makedirs(outside_dir, exist_ok=True)
    os.makedirs(outside_dir2, exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "bin"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "games"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "launcher", "assets", "js"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "crashdumps"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "iw5", "mp"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "zone"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "ui"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "players"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "mods", "custom"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "demos"), exist_ok=True)
    os.makedirs(os.path.join(pl_dir, "storage", "t6", "screenshots"), exist_ok=True)

    with open(outside_file, "w") as f:
        f.write("do-not-delete-outside-file")
    with open(os.path.join(outside_dir, "victim.txt"), "w") as f:
        f.write("do-not-delete-outside-dir-file")
    with open(os.path.join(outside_dir2, "victim2.txt"), "w") as f:
        f.write("do-not-delete-symlinked-yeet-root")

    # Seed old files + stale pre-r5367 files to be yeeted + protected Siliconium/user files
    with open(os.path.join(pl_dir, "bin", "plutonium-launcher-win32.exe"), "wb") as f:
        f.write(b"MZold-launcher")
    with open(os.path.join(pl_dir, "bin", "plutonium-bootstrapper-win32.exe"), "wb") as f:
        f.write(b"MZold-bootstrapper")
    with open(os.path.join(pl_dir, "bin", "WebCore.dll"), "wb") as f:
        f.write(b"stale-ultralight-webcore")
    with open(os.path.join(pl_dir, "bin", "Ultralight.dll"), "wb") as f:
        f.write(b"stale-ultralight")
    with open(os.path.join(pl_dir, "launcher", "assets", "index.html"), "w") as f:
        f.write("<html>stale-launcher</html>")
    with open(os.path.join(pl_dir, "launcher", "assets", "js", "app.js"), "w") as f:
        f.write("console.log('stale');")
    with open(os.path.join(pl_dir, "storage", "iw5", "mp", "plutonium_dlc_iw4_mp.arena"), "w") as f:
        f.write("stale-arena")
    with open(os.path.join(pl_dir, "storage", "t6", "ui", "old_menu.lua"), "w") as f:
        f.write("stale-ui")
    with open(os.path.join(pl_dir, "games", "t6mp.exe"), "wb") as f:
        f.write(b"MZold-t6mp")
    with open(os.path.join(pl_dir, "info.json"), "w") as f:
        json.dump({"revision": 5369, "launchTarget": "bin/plutonium-launcher-win32.exe"}, f)
    with open(os.path.join(pl_dir, "config.json"), "w") as f:
        f.write('{"token":"keep-me"}')
    with open(os.path.join(pl_dir, "console.log"), "w") as f:
        f.write("keep-console")
    with open(os.path.join(pl_dir, "bin", "dxvk.conf"), "w") as f:
        f.write("keep-dxvk")
    with open(os.path.join(pl_dir, "bin", ".sil-mtld3d-owner"), "w") as f:
        f.write("iw5mp")
    with open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin"), "wb") as f:
        f.write(b"keep-shaders")
    with open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin.lock"), "wb") as f:
        f.write(b"keep-lock")
    with open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin.tmp"), "wb") as f:
        f.write(b"keep-tmp-journal")
    with open(os.path.join(pl_dir, "crashdumps", "crash.dmp"), "wb") as f:
        f.write(b"keep-crashdump")
    with open(os.path.join(pl_dir, "storage", "t6", "players", "config.cfg"), "w") as f:
        f.write("keep-player-cfg")
    with open(os.path.join(pl_dir, "storage", "t6", "mods", "custom", "mod.ff"), "wb") as f:
        f.write(b"keep-mod")
    with open(os.path.join(pl_dir, "storage", "t6", "demos", "match.demo"), "wb") as f:
        f.write(b"keep-demo")
    with open(os.path.join(pl_dir, "storage", "t6", "screenshots", "shot.jpg"), "wb") as f:
        f.write(b"keep-shot")

    # Symlink-escape traps inside yeet-matched directories & as a yeet walk root itself
    escape_file_link = os.path.join(pl_dir, "bin", "escape_file.dll")
    escape_dir_link = os.path.join(pl_dir, "bin", "escape_dir")
    escape_root_link = os.path.join(pl_dir, "storage", "t6", "ui_mp")
    os.symlink(outside_file, escape_file_link)
    os.symlink(outside_dir, escape_dir_link)
    os.symlink(outside_dir2, escape_root_link)

    def put_cdn(content: bytes, target_dir: str = files_dir) -> dict:
        h = hashlib.sha1(content).hexdigest()
        with open(os.path.join(target_dir, h), "wb") as f:
            f.write(content)
        return {"size": len(content), "hash": h}

    new_launcher = b"MZnew-launcher-5417"
    new_boot = b"MZnew-bootstrapper-5417"
    new_t6mp = b"MZnew-t6mp-5417"
    new_ff = b"FFnew-t6-mp"
    new_extra = b"FFextra-second-manifest"
    bad_trav = b"should-never-write"

    m_launcher = put_cdn(new_launcher)
    m_boot = put_cdn(new_boot)
    m_t6mp = put_cdn(new_t6mp)
    m_ff = put_cdn(new_ff)
    m_extra = put_cdn(new_extra, files2_dir)
    m_trav = put_cdn(bad_trav)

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
                {"name": "games/t6mp.exe", **m_t6mp},
                {"name": "storage/t6/zone/plutonium_mp.ff", **m_ff},
                {"name": "../escape.txt", **m_trav},
                {"name": "bin/../../escape2.txt", **m_trav},
                {"name": "config.json", **m_trav},
                {"name": "bin/mtld3d_shaders.bin.tmp", **m_trav},
                {"name": "storage/t6/players/config.cfg", **m_trav},
            ],
        }
        with open(os.path.join(srv_dir, "info.json"), "w") as f:
            json.dump(info, f)
        prod = {
            "manifests": [f"{base}/info.json"],
            "baseUrl": f"{base}/files/",
            "launchTarget": "bin/plutonium-launcher-win32.exe",
            "yeet": [
                "bin/*",
                "launcher/*",
                "storage/iw5/mp/plutonium_dlc_iw4_mp.arena",
                "storage/t6/ui/*",
                "storage/t6/ui_mp/*",
                "storage/t6/players/*",
                "storage/t6/mods/*",
                "storage/t6/demos/*",
                "storage/t6/screenshots/*",
                "storage/*",
                "crashdumps/*",
                "../outside_secret.txt",
                "bin/escape_dir/victim.txt",
                "*",
            ],
        }
        with open(os.path.join(srv_dir, "prod.json"), "w") as f:
            json.dump(prod, f)

        env = dict(os.environ)
        env["SIL_PLUTONIUM_TEST_MANIFEST"] = f"{base}/prod.json"

        # 1. status reports update available and does NOT delete anything
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "status", pl_dir],
            env=env, capture_output=True, text=True, check=True,
        )
        st = json.loads(res.stdout)
        assert st["localRevision"] == 5369, st
        assert st["remoteRevision"] == 5417, st
        assert st["updateAvailable"] is True, st
        assert os.path.exists(os.path.join(pl_dir, "bin", "WebCore.dll"))

        # 1b. --check-only is strictly read-only (does not yeet)
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "update", pl_dir, "--check-only"],
            env=env, capture_output=True, text=True, check=True,
        )
        assert "r5369 -> r5417" in res.stdout, res.stdout
        assert os.path.exists(os.path.join(pl_dir, "bin", "WebCore.dll"))

        # 2. update applies changed files, yeets obsolete files, preserves all protected & symlink targets
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "update", pl_dir],
            env=env, capture_output=True, text=True, check=True,
        )
        assert open(os.path.join(pl_dir, "bin", "plutonium-launcher-win32.exe"), "rb").read() == new_launcher
        assert open(os.path.join(pl_dir, "bin", "plutonium-bootstrapper-win32.exe"), "rb").read() == new_boot
        assert open(os.path.join(pl_dir, "games", "t6mp.exe"), "rb").read() == new_t6mp
        assert open(os.path.join(pl_dir, "storage", "t6", "zone", "plutonium_mp.ff"), "rb").read() == new_ff
        assert json.load(open(os.path.join(pl_dir, "info.json")))["revision"] == 5417

        # Stale files yeeted & empty launcher tree pruned
        assert not os.path.exists(os.path.join(pl_dir, "bin", "WebCore.dll"))
        assert not os.path.exists(os.path.join(pl_dir, "bin", "Ultralight.dll"))
        assert not os.path.exists(os.path.join(pl_dir, "launcher", "assets", "index.html"))
        assert not os.path.exists(os.path.join(pl_dir, "launcher"))
        assert not os.path.exists(os.path.join(pl_dir, "storage", "iw5", "mp", "plutonium_dlc_iw4_mp.arena"))
        assert not os.path.exists(os.path.join(pl_dir, "storage", "t6", "ui", "old_menu.lua"))

        # Protected Siliconium & user files preserved
        assert open(os.path.join(pl_dir, "config.json")).read() == '{"token":"keep-me"}'
        assert open(os.path.join(pl_dir, "console.log")).read() == "keep-console"
        assert open(os.path.join(pl_dir, "bin", "dxvk.conf")).read() == "keep-dxvk"
        assert open(os.path.join(pl_dir, "bin", ".sil-mtld3d-owner")).read() == "iw5mp"
        assert open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin"), "rb").read() == b"keep-shaders"
        assert open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin.lock"), "rb").read() == b"keep-lock"
        assert open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin.tmp"), "rb").read() == b"keep-tmp-journal"
        assert open(os.path.join(pl_dir, "crashdumps", "crash.dmp"), "rb").read() == b"keep-crashdump"
        assert open(os.path.join(pl_dir, "storage", "t6", "players", "config.cfg")).read() == "keep-player-cfg"
        assert open(os.path.join(pl_dir, "storage", "t6", "mods", "custom", "mod.ff"), "rb").read() == b"keep-mod"
        assert open(os.path.join(pl_dir, "storage", "t6", "demos", "match.demo"), "rb").read() == b"keep-demo"
        assert open(os.path.join(pl_dir, "storage", "t6", "screenshots", "shot.jpg"), "rb").read() == b"keep-shot"

        # Path traversal & symlink escapes rejected (outside files intact)
        assert not os.path.exists(os.path.join(tmp, "escape.txt"))
        assert not os.path.exists(os.path.join(tmp, "escape2.txt"))
        assert open(outside_file).read() == "do-not-delete-outside-file"
        assert open(os.path.join(outside_dir, "victim.txt")).read() == "do-not-delete-outside-dir-file"
        assert open(os.path.join(outside_dir2, "victim2.txt")).read() == "do-not-delete-symlinked-yeet-root"
        assert os.path.islink(escape_file_link)
        assert os.path.islink(escape_dir_link)
        assert os.path.islink(escape_root_link)

        # 3. fast-path up-to-date check
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "status", pl_dir],
            env=env, capture_output=True, text=True, check=True,
        )
        st2 = json.loads(res.stdout)
        assert st2["localRevision"] == 5417 and st2["updateAvailable"] is False, st2

        # 3b. yeet still runs when already on r5417 (fast-path, pending empty) AND on --verify with pending empty
        with open(os.path.join(pl_dir, "bin", "AppCore.dll"), "wb") as f:
            f.write(b"leftover-ultralight-fastpath")
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "update", pl_dir, "--quiet-up-to-date"],
            env=env, capture_output=True, text=True, check=True,
        )
        assert not os.path.exists(os.path.join(pl_dir, "bin", "AppCore.dll"))
        assert "Cleaned 1 obsolete Plutonium file(s)" in res.stdout, res.stdout
        assert open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin"), "rb").read() == b"keep-shaders"

        with open(os.path.join(pl_dir, "bin", "UltralightCore.dll"), "wb") as f:
            f.write(b"leftover-ultralight-verify")
        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "update", pl_dir, "--verify"],
            env=env, capture_output=True, text=True, check=True,
        )
        assert not os.path.exists(os.path.join(pl_dir, "bin", "UltralightCore.dll"))
        assert "Cleaned 1 obsolete Plutonium file(s)" in res.stdout, res.stdout

        # 3c. multi-manifest merge + per-manifest baseUrl WITHOUT top-level prod["baseUrl"]
        info1 = {
            "revision": 5417,
            "baseUrl": f"{base}/files/",
            "files": [
                {"name": "bin/plutonium-launcher-win32.exe", **m_launcher},
                {"name": "bin/plutonium-bootstrapper-win32.exe", **m_boot},
                {"name": "games/t6mp.exe", **m_t6mp},
                {"name": "storage/t6/zone/plutonium_mp.ff", **m_ff},
            ],
        }
        info2 = {
            "revision": 10,
            "baseUrl": f"{base}/files2/",
            "files": [
                {"name": "storage/t6/zone/plutonium_extra.ff", **m_extra},
            ],
        }
        with open(os.path.join(srv_dir, "info1.json"), "w") as f:
            json.dump(info1, f)
        with open(os.path.join(srv_dir, "info2.json"), "w") as f:
            json.dump(info2, f)
        prod_multi = {
            "manifests": [f"{base}/info1.json", f"{base}/info2.json"],
            "launchTarget": "bin/plutonium-launcher-win32.exe",
            "yeet": ["bin/*"],
        }
        with open(os.path.join(srv_dir, "prod_multi.json"), "w") as f:
            json.dump(prod_multi, f)

        env_multi = dict(os.environ)
        env_multi["SIL_PLUTONIUM_TEST_MANIFEST"] = f"{base}/prod_multi.json"

        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "status", pl_dir],
            env=env_multi, capture_output=True, text=True, check=True,
        )
        st_multi = json.loads(res.stdout)
        assert st_multi["localRevision"] == 5417, st_multi
        assert st_multi["remoteRevision"] == 5427, st_multi
        assert st_multi["updateAvailable"] is True, st_multi

        res = subprocess.run(
            ["/usr/bin/python3", "-I", updater, "update", pl_dir],
            env=env_multi, capture_output=True, text=True, check=True,
        )
        assert open(os.path.join(pl_dir, "storage", "t6", "zone", "plutonium_extra.ff"), "rb").read() == new_extra
        assert json.load(open(os.path.join(pl_dir, "info.json")))["revision"] == 5427
        assert open(os.path.join(pl_dir, "bin", "mtld3d_shaders.bin"), "rb").read() == b"keep-shaders"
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
