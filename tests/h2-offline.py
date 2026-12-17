"""Offline H2-Mod fixtures. No actual game, network, or Wine required."""
import errno
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

KIT = Path(os.environ.get("KIT", Path(__file__).resolve().parents[1] / "kit"))
SCRIPT = KIT / "tools/h2mod.sh"
spec = importlib.util.spec_from_file_location("offline", KIT / "tools/h2-offline.py")
offline = importlib.util.module_from_spec(spec)
spec.loader.exec_module(offline)


def write(file, data=b"fixture"):
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_bytes(data)


class H2Offline(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve() / "Test Home"
        self.src = self.home / "MW2 (Français)"
        self.store = self.home / "mods/h2mod"
        self.run_dir = self.store / "run"
        self.prefix = self.home / "prefix-steam"
        self.appdata = self.prefix / "drive_c/users/crossover/AppData/Local/h2-mod"
        write(self.store / "h2-mod.exe")
        write(self.store / ".verified", b"")
        write(self.src / "MW2CR.exe")
        write(self.src / "players2/mission.save", b"save data")
        write(self.src / "zone/trainer.ff")
        write(self.appdata / "config.json", b'{"language":"french"}')

    def check(self, route="own"):
        return subprocess.check_output(["/bin/bash", SCRIPT, "check", self.src, self.home, route], text=True)

    def prepare(self, source=None, manifest=None):
        # The only accepted manifest here is a local file, prefilled in AppData.
        return subprocess.run(["/bin/bash", "-uc", """
            kit=$1; home=$2; WINEPREFIX=$3
            . "$kit/tools/h2mod.sh"
            h2_url=file:///no-download
            h2_manifest=$5
            sil_h2mod_prepare "$4" || { echo "$h2_error"; exit 1; }
            echo "$h2_dir"
        """, "test", KIT, self.home, self.prefix, source or self.src,
            manifest or "file:///no-download"], capture_output=True, text=True, timeout=10)

    def legacy_cache(self):
        write(self.store / ".cdata-ready", b"")
        for name in offline.CORE:
            write(self.appdata / "cdata" / name)

    def test_symlink_folder_and_newlines(self):
        self.legacy_cache()
        alias = self.home / "External game"
        alias.symlink_to(self.src)
        for name in (".build.info", "Data/data/data.000", "name\nwith newline", "zone/french/fra_trainer.ff"):
            write(self.src / name)
        write(self.src / "h2-mod.exe", b"original")
        result = self.prepare(alias)
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        for item in self.src.iterdir():
            if item.name != "h2-mod.exe":
                self.assertTrue((self.run_dir / item.name).samefile(item))
        self.assertEqual((self.run_dir / "h2-mod.exe").read_bytes(), b"fixture")
        self.assertEqual((self.src / "h2-mod.exe").read_bytes(), b"original")
        self.assertEqual((self.run_dir / "players2/mission.save").read_bytes(), b"save data")

    def test_folder_change_refreshes_links(self):
        self.legacy_cache()
        self.assertEqual(self.prepare().returncode, 0)
        other = self.home / "Game 2"
        write(other / "h2_sp64_bnet_ship.exe")
        write(other / "Data/config/file")
        self.assertEqual(self.prepare(other).returncode, 0)
        self.assertFalse((self.run_dir / "zone").is_symlink())
        self.assertTrue((self.run_dir / "Data").samefile(other / "Data"))
        self.assertTrue((self.run_dir / "players2").samefile(other / "players2"))
        self.assertEqual((self.src / "players2/mission.save").read_bytes(), b"save data")

    def test_stale_nested_link_repaired_and_markers_ignored(self):
        self.legacy_cache()
        (self.run_dir / "zone").mkdir(parents=True)
        (self.run_dir / "zone/zone").symlink_to(self.src / "zone")
        write(self.src / "zone/french/fra_trainer.ff")
        write(self.src / "__MW2CR")
        write(self.run_dir / "__MW2CR")
        self.assertEqual(self.prepare().returncode, 0)
        self.assertTrue((self.run_dir / "zone/french/fra_trainer.ff").samefile(self.src / "zone/french/fra_trainer.ff"))
        self.assertFalse((self.run_dir / "__MW2CR").is_symlink())

    def test_read_only_folder_preserves_runtime_saves(self):
        source = self.home / "Read-only"
        write(source / "MW2CR.exe")
        self.run_dir.mkdir()
        mkdir = Path.mkdir
        def read_only(path, *args, **kwargs):
            if path.parent == source:
                raise OSError(errno.EROFS, "read only")
            return mkdir(path, *args, **kwargs)
        with patch.object(Path, "mkdir", read_only):
            offline.stage(source, self.run_dir)
        write(self.run_dir / "players2/save")
        offline.stage(source, self.run_dir)
        self.assertTrue((self.run_dir / "players2/save").is_file())
        self.assertFalse((source / "players2").exists())

    def test_real_directory_collision_never_nests_a_link(self):
        self.legacy_cache()
        write(self.run_dir / "zone/saved")
        result = self.prepare()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("conflicts", result.stdout)
        self.assertEqual([p.name for p in (self.run_dir / "zone").iterdir()], ["saved"])

    def test_never_stage_inside_source_or_follow_run_link(self):
        self.legacy_cache()
        self.run_dir.symlink_to(self.src)
        self.assertNotEqual(self.prepare().returncode, 0)
        self.assertFalse((self.src / "h2-mod.exe").exists())

    def test_legacy_marker_and_empty_ui_are_insufficient(self):
        write(self.store / ".cdata-ready", b"")
        (self.appdata / "cdata/ui_scripts").mkdir(parents=True)
        self.assertIn("setup is incomplete", self.check())
        self.legacy_cache()
        self.assertNotIn("setup is incomplete", self.check())
        self.assertIn("setup is incomplete", self.check("battlenet"))

    def test_exit_and_relaunch_preserve_game_and_mod_data(self):
        self.legacy_cache()
        write(self.src / "zone/french/fra_trainer.ff", b"mission")
        for route in ("own", "battlenet"):
            with self.subTest(route=route):
                prefix = self.prefix if route == "own" else self.home / "prefix-battlenet"
                appdata = prefix / self.appdata.relative_to(self.prefix)
                for name in offline.CORE:
                    write(appdata / "cdata" / name)
                # Exercise the actual cleanup and preparation paths. An offline
                # restart must preserve new files written during a session.
                result = subprocess.run(["/bin/bash", "-eu", "-c", """
                    kit=$1; home=$2; WINEPREFIX=$3; src=$4; route=$5
                    s_id=mw2r; s_exe=MW2CR.exe
                    export https_proxy=http://127.0.0.1:1
                    if [ "$route" = own ]; then
                        s_client=own; s_part=sp; OWN_MOD_MW2R=none
                        . "$kit/tools/h2mod.sh"
                    else
                        s_client=; s_part=all; STEAM_MOD_MW2R=h2mod
                    fi
                    . "$kit/tools/steam-mods.sh"
                    for pass in 1 2; do
                        if [ "$route" = own ]; then
                            sil_h2mod_prepare "$src"
                            steam_mod_prepare "$h2_dir"
                            cleanup_dir=$h2_dir
                        else
                            steam_mod_prepare "$src"
                            test "$m_mod" = h2mod
                            cleanup_dir=$src
                        fi
                        test -s "$h2_dir/h2-mod.exe"
                        test -s "$h2_dir/zone/french/fra_trainer.ff"
                        if [ "$pass" = 1 ]; then
                            printf extra > "$6/cdata/session.ff"
                            printf game > "$h2_dir/zone/french/session.ff"
                        fi
                        steam_mod_remove "$cleanup_dir"
                        test -s "$6/cdata/session.ff"
                        test -s "$h2_dir/zone/french/session.ff"
                    done
                """, "test", KIT, self.home, prefix, self.src, route, appdata],
                    capture_output=True, text=True, timeout=15)
                self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
                self.assertNotIn("Downloading", result.stdout)
                self.assertEqual((self.src / "zone/french/fra_trainer.ff").read_bytes(), b"mission")
                self.assertEqual((appdata / "cdata/session.ff").read_bytes(), b"extra")
                self.assertEqual((self.src / "players2/mission.save").read_bytes(), b"save data")

    def test_manifest_recorded_per_prefix_and_truncation_detected(self):
        manifest = self.home / "manifest.json"
        rows = []
        for name in offline.CORE:
            data = name.encode()
            write(self.appdata / "cdata" / name, data)
            rows.append(["cdata/" + name, len(data), hashlib.sha1(data).hexdigest()])
        write(manifest, json.dumps(rows).encode())
        result = self.prepare(manifest=manifest.as_uri())
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        manifest.unlink()
        result = self.prepare()
        self.assertEqual(result.returncode, 0, result.stderr + result.stdout)
        self.assertNotIn("Downloading", result.stdout)
        self.assertIn("setup is incomplete", self.check("battlenet"))
        write(self.appdata / rows[-1][0], b"cut")
        self.assertIn("setup is incomplete", self.check())
        self.assertNotEqual(self.prepare().returncode, 0)

    def test_empty_manifest_never_marks_ready(self):
        manifest = self.home / "empty.json"
        write(manifest, b"[]")
        self.assertNotEqual(self.prepare(manifest=manifest.as_uri()).returncode, 0)
        self.assertFalse((self.appdata / ".siliconium-cdata.json").exists())

    def test_french_loose_files_and_legacy_language(self):
        write(self.src / "zone/english/eng_trainer.ff")
        self.assertIn("fra_trainer", self.check())
        write(self.src / "zone/french/fra_trainer.ff")
        self.assertNotIn("fra_trainer", self.check())
        self.assertFalse(self.run_dir.exists())
        self.assertEqual((self.appdata / "config.json").read_bytes(), b'{"language":"french"}')
        write(self.src / "players2/default/language", b"english")
        self.assertIn("English", self.check())

    def test_incomplete_inventory_is_not_ready(self):
        path = self.appdata / ".siliconium-cdata.json"
        self.legacy_cache()
        sizes = {"cdata/" + name: len(b"fixture") for name in offline.CORE}
        last = "cdata/" + offline.CORE[-1]
        sizes[last] = 0
        write(self.appdata / last, b"")
        write(path, json.dumps(sizes).encode())
        self.assertIn("setup is incomplete", self.check())
        del sizes[last]
        write(path, json.dumps(sizes).encode())
        self.assertIn("setup is incomplete", self.check())

    def test_casc_no_false_missing_french_file(self):
        for folder in offline.CASC:
            (self.src / folder).mkdir(parents=True)
        self.assertIn("No local Battle.net data", self.check())
        write(self.src / "Data/data/data.000")
        output = self.check()
        self.assertIn("archives detected", output)
        self.assertNotIn("fra_trainer", output)

    def test_cloud_and_empty_file(self):
        path = self.src / "zone/french/fra_trainer.ff"
        write(path, b"")
        self.assertIn("empty or inaccessible", self.check())
        write(path)
        write(path.with_name(".fra_trainer.ff.icloud"), b"")
        self.assertIn("online only", self.check())
        path.with_name(".fra_trainer.ff.icloud").unlink()
        # Simulate a dataless File Provider entry without changing iCloud.
        with patch.object(offline, "SF_DATALESS", 1), patch.object(offline.os, "scandir") as scan:
            entry = scan.return_value.__enter__.return_value
            entry.name = "fra_trainer.ff"
            entry.stat.return_value.st_flags = 1
            entry.__iter__.return_value = iter([entry])
            self.assertIn("online only", " ".join(offline.inspect_game(self.src, self.appdata)))


if __name__ == "__main__":
    unittest.main()
