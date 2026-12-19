"""Offline tests. Optional verified release archives exercise full installation."""
import importlib.util
import hashlib
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

path = Path(__file__).resolve().parents[1] / "kit/tools/t9-manager.py"
spec = importlib.util.spec_from_file_location("t9", path)
t9 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(t9)

with TemporaryDirectory() as root:
    home = Path(root)
    v, digest = t9.BASE
    release = dict(tag_name=v, prerelease=False, draft=False,
                   assets=[dict(name=t9.ASSET, digest="sha256:" + digest)])
    assert t9.release(release) == t9.BASE
    for bad in [dict(release, prerelease=True), dict(release, tag_name="../bad"),
                dict(release, assets=[dict(name=t9.ASSET, digest="bad")])]:
        try:
            t9.release(bad)
            raise AssertionError("invalid release accepted")
        except ValueError:
            pass
    def offline(*args):
        raise OSError("offline")
    t9.download = offline
    try:
        t9.update(home)
        raise AssertionError("offline first install should require a package")
    except OSError:
        pass
    cache = home / "cache/t9mod"
    live = home / "t9mod"
    payload = b"downloaded from test fixture"
    cached = cache / "fixture"
    checksum = hashlib.sha256(payload).hexdigest()
    t9.download = lambda *args: payload
    assert t9.verified_package(cached, "test", checksum, "test") == payload
    assert cached.read_bytes() == payload
    t9.download = offline
    assert t9.verified_package(cached, "test", checksum, "test") == payload
    cached.write_bytes(b"damaged")
    t9.download = lambda *args: b"wrong"
    try:
        t9.verified_package(cached, "test", checksum, "test")
        raise AssertionError("invalid update was cached")
    except ValueError:
        pass
    assert cached.read_bytes() == b"damaged"
    t9.download = offline
    if len(sys.argv) == 3:
        (cache / (digest + ".exe")).write_bytes(Path(sys.argv[1]).read_bytes())
        (cache / "icu78.zip").write_bytes(Path(sys.argv[2]).read_bytes())
        t9.update(home)
        assert t9.installed(live)
        (live / "settings.ini").write_text("preserve")
        for name in ("T9ModManager.settings", "Mods/local/test.txt", "Projects/local/test.txt"):
            p = live / name
            p.parent.mkdir(parents=True, exist_ok=True)
            p.write_text("local")
        (live / "icuuc78.dll").write_bytes(b"")
        assert not t9.installed(live)
        t9.update(home)
        assert t9.installed(live)
        (live / ".sil-release").unlink()
        t9.download = lambda *args: json.dumps(release).encode()
        t9.update(home)
        assert (live / "settings.ini").read_text() == "preserve"
        for name in ("T9ModManager.settings", "Mods/local/test.txt", "Projects/local/test.txt"):
            assert (live / name).read_text() == "local"
        assert (live / ".sil-release").read_text().strip() == v + " " + digest
    else:
        for file in (*t9.REQUIRED, "icuuc.dll", "icuuc78.dll", "icudt78.dll"):
            (live / file).parent.mkdir(parents=True, exist_ok=True)
            (live / file).write_bytes(b"fixture")
    live.rename(home / ".t9-previous")
    t9.download = offline
    t9.update(home)
    assert t9.installed(live)
    live.rename(home / ".t9-previous")
    live.mkdir()
    (live / "project.txt").write_text("newer project")
    t9.update(home)
    assert t9.installed(live)
    assert next(home.glob(".t9-recovered-*/incomplete/project.txt")).read_text() == "newer project"
    (home / ".t9-previous").mkdir()
    (home / ".t9-previous" / "project.txt").write_text("older project")
    t9.update(home)
    assert t9.installed(live) and not (home / ".t9-previous").exists()
    assert next(home.glob(".t9-recovered-*/previous/project.txt")).read_text() == "older project"
    release["assets"][0]["digest"] = "sha256:" + "0"*64
    t9.download = lambda *args: json.dumps(release).encode()
    t9.update(home)
    assert t9.installed(live)
print("T9 release, recovery and rollback checks passed")
