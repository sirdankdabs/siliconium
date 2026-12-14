"""Run against a disposable game folder with the source or bundled kit."""
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
import unittest
import zipfile


KIT = Path(os.environ.get("KIT", Path(__file__).resolve().parents[1] / "kit")).resolve()
ENTRY = "weapons/mp/zombie_normal_zm"


def package(value=b"4.25", revision=b"A"):
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        z.writestr(ENTRY, b"WEAPONFILE\\reticleMinOfs\\" + value + b"\\other\\4.25\\rev\\" + revision)
        z.writestr("weapons/mp/another_zm", b"WEAPONFILE\\reticleMinOfs\\4.25")
        z.writestr("../escape", b"ignored")
    return buf.getvalue()


class ZombiesTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="IW4X test ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.mod = self.root / "mods/mw2r_iw4x_zombies"
        self.src = self.mod / "mw2r_iw4x_zombies_files.iwd"
        self.patch = self.mod / "zzz_iw4x_zombies_compat.iwd"
        self.log = self.root / "log"

    def run_helper(self, watch=False):
        if not watch:
            subprocess.run(["/usr/bin/python3", "-IB", KIT / "tools/iw4x-zombies.py"],
                           cwd=self.root, check=True, capture_output=True, timeout=4)
            return
        cmd = """
            set -eu
            kit=$1
            log=$PWD/log
            . "$kit/tools/iw4x.sh"
            trap sil_iw4x_stop_zombies EXIT
            sil_iw4x_start_zombies
            sil_iw4x_stop_watch
            echo "$iw4x_zombies_pid"
            read -r done
        """
        proc = subprocess.Popen(["/bin/bash", "-c", cmd, "test", KIT], cwd=self.root,
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        pid = int(proc.stdout.readline())

        def stop():
            proc.communicate("done\n", timeout=4)
            self.assertEqual(proc.returncode, 0)
            with self.assertRaises(ProcessLookupError):
                os.kill(pid, 0)
        self.addCleanup(stop)

    def until(self, condition):
        deadline = time.monotonic() + 3
        while not condition():
            if time.monotonic() > deadline:
                self.fail(self.log.read_text())
            time.sleep(0.01)

    def test_live_download_update_and_reinstall(self):
        self.run_helper(watch=True)
        time.sleep(0.2)
        self.assertFalse(self.mod.exists())
        self.mod.mkdir(parents=True)
        data = package()
        self.src.write_bytes(data[:50])
        time.sleep(0.2)
        self.assertFalse(self.patch.exists())
        with self.src.open("ab") as f:
            f.write(data[50:])
        self.until(self.patch.exists)
        self.assertEqual(self.src.read_bytes(), data)
        with zipfile.ZipFile(self.patch) as z:
            self.assertEqual(z.namelist(), [ENTRY])
            self.assertEqual(z.read(ENTRY), b"WEAPONFILE\\reticleMinOfs\\4\\other\\4.25\\rev\\A")
        self.assertFalse((self.mod / "escape").exists())
        before = self.patch.read_bytes()
        self.src.write_bytes(b"partial")
        time.sleep(0.2)
        self.assertEqual(self.patch.read_bytes(), before)
        self.src.write_bytes(package(b"7.50", b"B"))
        self.until(lambda: self.patch.read_bytes() != before)
        with zipfile.ZipFile(self.patch) as z:
            self.assertEqual(z.read(ENTRY), b"WEAPONFILE\\reticleMinOfs\\7\\other\\4.25\\rev\\B")
        self.patch.unlink()
        self.until(self.patch.exists)
        tmp = self.mod / "new.tmp"
        tmp.write_bytes(package(b"7"))
        tmp.replace(self.src)
        self.until(lambda: not self.patch.exists())
        shutil.rmtree(self.mod.parent)
        time.sleep(0.1)
        self.mod.mkdir(parents=True)
        self.src.write_bytes(data)
        self.until(self.patch.exists)
        self.assertEqual(self.patch.read_bytes(), before)
        self.src.unlink()
        self.until(lambda: not self.patch.exists())

    def test_existing_download_and_unrelated_files(self):
        self.mod.mkdir(parents=True)
        self.src.write_bytes(package())
        other = self.mod.parent / "mp_bots"
        other.mkdir()
        (other / self.src.name).write_bytes(package())
        self.run_helper()
        stamp = self.patch.stat().st_mtime_ns
        self.run_helper()
        self.assertEqual(self.patch.stat().st_mtime_ns, stamp)
        self.assertEqual(list(other.iterdir()), [other / self.src.name])
        self.patch.write_bytes(b"third party")
        self.run_helper()
        self.assertEqual(self.patch.read_bytes(), b"third party")

    def test_updated_fields(self):
        self.mod.mkdir(parents=True)
        with zipfile.ZipFile(self.src, "w") as z:
            z.writestr("weapons/mp/zombie_hellhound_zm", b"WEAPONFILE\\reticleMinOfs\\4.25")
            z.writestr("weapons/mp/deathmachine_powerup_zm",
                       b"WEAPONFILE\\reticleCenterSize\\46.25\\reticleSideSize\\1.25\\")
            z.writestr("weapons/mp/cluster_grenade_zm", b"WEAPONFILE\\explosionOuterDamage\\312.5")
        self.run_helper()
        with zipfile.ZipFile(self.patch) as z:
            self.assertEqual(z.read("weapons/mp/zombie_hellhound_zm"), b"WEAPONFILE\\reticleMinOfs\\4")
            self.assertEqual(z.read("weapons/mp/deathmachine_powerup_zm"),
                             b"WEAPONFILE\\reticleCenterSize\\46\\reticleSideSize\\1\\")
            self.assertEqual(z.read("weapons/mp/cluster_grenade_zm"), b"WEAPONFILE\\explosionOuterDamage\\312")


if __name__ == "__main__":
    unittest.main()
