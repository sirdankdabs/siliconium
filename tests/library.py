"""Isolated Steam and Battle.net library checks. No client or game is started."""
import os
from pathlib import Path
import re
import statistics
import struct
import subprocess
import tempfile
import time
import unittest

KIT = Path(os.environ.get("KIT", Path(__file__).resolve().parents[1] / "kit"))


def message(field, data):
    assert len(data) < 128
    return bytes([field * 8 + 2, len(data)]) + data


def product(uid, path, installed, playable, version):
    base = bytes([8, installed, 16, playable]) + message(7, version)
    return message(1, message(1, uid) + message(3, message(1, path)) + message(4, message(1, base)))


class Library(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve() / "Test Home"
        self.steam = self.home / "prefix-steam/drive_c/Program Files (x86)/Steam"
        self.external = self.home / "Extra drive"
        self.external.mkdir(parents=True)
        devices = self.home / "prefix-steam/dosdevices"
        devices.mkdir(parents=True)
        (devices / "e:").symlink_to(self.external)
        for folder in ("config", "steamapps"):
            (self.steam / folder).mkdir(parents=True)
            (self.steam / folder / "libraryfolders.vdf").write_text(
                ' "path" "E:\\\\Games"\n "path" "X:\\\\Disconnected"\n')

    def probe(self, script, *args):
        return subprocess.check_output(
            ["/bin/bash", str(KIT / script), *args],
            env=dict(os.environ, SIL_HOME=str(self.home)), text=True, timeout=120)

    def steam_rows(self):
        return {row[0]: row[1:] for row in
                (line.split("|") for line in self.probe("steam.sh", "library").splitlines())}

    def manifest(self, app, game, flags=4, extra="", external=False):
        base = (self.external / "Games" if external else self.steam) / "steamapps"
        folder = base / "common" / game
        folder.mkdir(exist_ok=True, parents=True)
        (base / f"appmanifest_{app}.acf").write_text(
            f'\t"installdir"\t\t"{game}"\r\n\t"StateFlags"\t\t"{flags}"\r\n' + extra)
        return folder

    def test_battle(self):
        pfx = self.home / "prefix-battlenet"
        db = pfx / "drive_c/ProgramData/Battle.net/Agent/product.db"
        db.parent.mkdir(parents=True)
        (pfx / "dosdevices").mkdir()
        (pfx / "dosdevices/c:").symlink_to("../drive_c")
        for game, exe in [("Game A", "BlackOps4.exe"), ("Game B", "MW2CR.exe")]:
            folder = pfx / "drive_c" / game
            folder.mkdir()
            (folder / exe).touch()
        db.write_bytes(product(b"viper", b"C:/Game A", 1, 0, b"1.2") +
                       product(b"lazarus", b"C:\\Game B", 0, 1, b""))
        samples = []
        for _ in range(int(os.getenv("BENCH", "1"))):
            start = time.monotonic()
            text = self.probe("battlenet.sh", "library")
            samples.append(round((time.monotonic() - start) * 1000, 2))
            self.assertEqual(text, f"bo4|installed|{pfx}/drive_c/Game A\nmw2r|installed|{pfx}/drive_c/Game B\n")
        if len(samples) > 1:
            print("Battle.net wall ms", samples, "median", statistics.median(samples), flush=True)
        db.write_bytes(product(b"LAZR", b"C:/Game B", 1, 0, b""))
        self.assertEqual(self.probe("battlenet.sh", "library"), f"bo4|missing|\nmw2r|downloading|{pfx}/drive_c/Game B\n")

    def test_mw2r_offline_download_status(self):
        pfx = self.home / "prefix-battlenet"
        game = pfx / "drive_c/Game B"
        game.mkdir(parents=True)
        (game / "MW2CR.exe").write_bytes(b"fixture")
        (pfx / "dosdevices").mkdir()
        (pfx / "dosdevices/c:").symlink_to("../drive_c")
        db = pfx / "drive_c/ProgramData/Battle.net/Agent/product.db"
        db.parent.mkdir(parents=True)
        def check(folder, mode):
            return self.probe("tools/h2mod.sh", "check", str(folder), str(self.home), mode)
        db.write_bytes(product(b"lazarus", b"C:/Game B", 0, 1, b""))
        self.assertIn("no completed install", check(game, "battlenet"))
        self.assertIn("no completed install", check(game, "own"))
        self.assertNotIn("no completed install", check(self.external, "own"))
        db.write_bytes(product(b"LAZR", b"C:/Game B", 1, 0, b"1.2"))
        self.assertNotIn("no completed install", check(game, "battlenet"))

    def test_all_steam_parts(self):
        rows = re.findall(r"^ +([a-z0-9]+):([a-z]+)\) +s_exe=(\S+) +s_app=(\d+)",
                          (KIT / "tools/steam-games.sh").read_text(), re.M)
        apps = set()
        for game, _, exe, app in rows:
            if app == "0":
                continue
            apps.add(app)
            folder = self.manifest(app, game, external=game.startswith("m"))
            (folder / exe).touch()
        (self.manifest("455130", "bo3") / "bin").mkdir()
        (self.steam / "steamapps/common/bo3/bin/modlauncher.exe").touch()
        library = self.steam_rows()
        self.assertEqual(len(library), 17)
        self.assertEqual(sum(len(row[2].split(",")) for row in library.values()), len(apps))
        for row in library.values():
            self.assertEqual(row[0], "installed")
            self.assertTrue(all(part.endswith(":installed") for part in row[2].split(",")))
        self.assertEqual(library["bo3"][4], "ModTools:installed")
        self.assertEqual(library["mw19"][2], "Game:installed")
        self.assertEqual(self.probe("steam.sh", "gamedir", "2000950").strip(), library["mw19"][1])
        self.assertEqual(library["coldwar"][2], "Game:installed")
        self.assertEqual(self.probe("steam.sh", "gamedir", "1985810").strip(), library["coldwar"][1])
        self.assertFalse((self.home / "campaign").exists())

    def test_partial_and_external(self):
        (self.steam / "Steam.exe").touch()
        dlc = '"dlcappid" "123"\n'
        self.manifest(10180, "MW 2", extra=dlc, external=True)
        folder = self.manifest(10190, "MW 2", extra=dlc, external=True)
        (folder / "iw4mp.exe").touch()
        self.manifest(292730, "Old", 6)
        self.manifest(202990, "BO2", 1024, '"BytesDownloaded" "60"\n"BytesToDownload" "100"\n')
        rows = self.steam_rows()
        self.assertEqual(rows["mw2"], ["installed", str(folder), "Campaign:missing,Multiplayer:installed",
                                       "1", "", "unknown", ""])
        self.assertEqual(rows["iw"][0], "missing")
        self.assertEqual(rows["bo2"][0], "downloading")
        self.assertEqual(rows["bo2"][-1], "60:100:0:0:downloading")
        self.assertEqual(self.probe("steam.sh", "detect", "10180", "10190", "292730"), f"10190|{folder}\n")
        self.assertEqual(self.probe("steam.sh", "lookup", "mw2"),
                         "steam=installed\nmw2|" + "|".join(rows["mw2"]) + "\n")
        self.assertEqual(self.probe("steam.sh", "gamedir", "10180"), f"{folder}\n")
        (folder / "iw4mp.exe").unlink()
        self.assertEqual(self.probe("steam.sh", "state", "10190"), "missing\n")
        self.assertFalse((self.home / "campaign").exists())

    def test_settings(self):
        config = self.steam / "userdata/1/config/localconfig.vdf"
        config.parent.mkdir(parents=True)
        config.write_text('"UserLocalConfigStore" { "Software" { "Valve" { "Steam" { "apps" { '
                          '"10180" { "LaunchOptions" "other %command% -quiet" } '
                          '"10190" { "LaunchOptions" "-test" } } } } } }')
        config.chmod(0o600)
        command = ["/usr/bin/python3", "-IB", str(KIT / "tools/steam-launch-options.py"),
                   str(self.steam), "relay", "10180", "10190", "--overlay", "10180", "10190"]
        subprocess.run(command, check=True)
        first = config.read_text()
        self.assertEqual(config.stat().st_mode & 0o777, 0o600)
        self.assertIn('"other %command% -quiet"', first)
        self.assertIn('"relay %command% -test"', first)
        self.assertEqual(first.count('"OverlayAppEnable"'), 2)
        self.assertEqual(first.count('"EnableGameOverlay"'), 1)
        stamp = config.stat().st_mtime_ns
        subprocess.run(command, check=True)
        self.assertEqual(config.stat().st_mtime_ns, stamp)
        for broken in [first.rstrip()[:-1], first + '"x" "unterminated', first + '}', '"UserLocalConfigStore" { "x" }']:
            config.write_text(broken)
            self.assertNotEqual(subprocess.run(command).returncode, 0)
            self.assertEqual(config.read_text(), broken)

    def test_cancel_and_shutdown(self):
        (self.steam / "Steam.exe").touch()
        fake = self.home / "bin"
        fake.mkdir()
        def tool(path, body):
            path.parent.mkdir(exist_ok=True, parents=True)
            path.write_text("#!/bin/bash\n" + body + "\n")
            path.chmod(0o700)
        tool(fake / "ps", '[ -e "$SIL_HOME/busy" ] && echo "  4321 Steam.exe"')
        tool(fake / "lsof", 'echo "n$SIL_HOME/prefix-steam/drive_c/Program Files (x86)/Steam"')
        tool(fake / "sleep", 'exit 0')
        tool(self.home / "engine/bin/wineserver", 'touch "$SIL_HOME/killed"')
        tool(self.home / "engine/lib/wine/x86_64-unix/wine", 'echo "$@" >> "$SIL_HOME/requests"')
        env = dict(os.environ, SIL_HOME=str(self.home), PATH=str(fake) + ":" + os.environ["PATH"])
        def run(*args):
            return subprocess.run(["/bin/bash", str(KIT / "steam.sh"), *args],
                                  env=env, capture_output=True, text=True, timeout=60)
        busy = self.home / "busy"
        busy.touch()
        local = self.steam / "steamapps"
        other = self.external / "Games/steamapps"
        self.manifest(10180, "MW2", 1024)
        self.manifest(10180, "MW2", 4, external=True)
        self.manifest(10190, "MW2", 1028)
        self.manifest(10190, "MW2", "bad", external=True)
        for base in (local, other):
            for app in ("10180", "10190"):
                (base / "downloading" / app).mkdir(parents=True)
        for args in [("quit",), ("cancel-download", "mw2")]:
            result = run(*args)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("still running", result.stderr)
            self.assertTrue((local / "appmanifest_10180.acf").exists())
            self.assertFalse((self.home / "killed").exists())
        self.assertEqual((self.home / "requests").read_text().splitlines(), ["Steam.exe -shutdown"] * 2)
        busy.unlink()
        self.assertEqual(run("quit").returncode, 0)
        self.assertEqual(run("cancel-download", "mw2").returncode, 0)
        for base in (local, other):
            for app in ("10180", "10190"):
                keep = base != local or app != "10180"
                self.assertEqual((base / f"appmanifest_{app}.acf").exists(), keep)
                self.assertEqual((base / "downloading" / app).exists(), keep)
            self.assertTrue((base / "common/MW2").is_dir())

    def test_ownership(self):
        # Binary packageinfo v27, one package with a license for BO2 Zombies.
        package = self.steam / "appcache/packageinfo.vdf"
        package.parent.mkdir()
        package.write_bytes(struct.pack("<III", 0x06565527, 1, 1) + bytes(24) +
                            b"\0pkg\0\0appids\0\x02id\0" + struct.pack("<I", 212910) +
                            b"\x08\x08\x08" + bytes([255] * 4))
        rows = self.steam_rows()
        self.assertEqual(rows["bo2"][5], "yes")
        self.assertEqual(rows["mw3"][5], "no")


if __name__ == "__main__":
    unittest.main()
