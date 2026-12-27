"""Exercise the BO3 updater and Steam launch lifecycle without the network, Wine or Steam."""
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import zipfile

kit = Path(os.environ.get("KIT", Path(__file__).resolve().parents[1] / "kit"))
spec = importlib.util.spec_from_file_location("updater", kit / "tools/t7patch.py")
t7 = importlib.util.module_from_spec(spec)
spec.loader.exec_module(t7)


def release(tag, content=b"build", missing=None, asset_name=None):
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, "w") as z:
        for name in t7.DLLS:
            if name == missing:
                continue
            image = bytearray(256)
            image[0:2], image[60] = b"MZ", 128
            image[128:134], image[151], image[152:154] = b"PE\0\0\x64\x86", 32, b"\x0b\x02"
            z.writestr("Manual/linux/" + name, image + content)
        z.writestr("Manual/linux/t7patch.conf", "upstream default")
        z.writestr("../escape", "unexpected")
    data = archive.getvalue()
    name = asset_name or f"{t7.MANUAL}.{tag}.zip"
    asset = dict(name=name, digest="sha256:" + hashlib.sha256(data).hexdigest(), state="uploaded",
                 browser_download_url=f"https://github.com/Scroptss/T7Patch/releases/download/{tag}/{name}")
    info = dict(tag_name=tag, draft=False, prerelease=False, assets=[{"name": "Windows.Only.zip"}, asset])
    return info, data


class T7Tests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.store = self.home / "mods/t7patch"
        self.current = self.store / "files"

    def download(self, info, data):
        with patch.object(t7, "fetch", side_effect=[json.dumps(info), data]) as get:
            t7.update(self.store)
            self.assertEqual(get.call_args_list[0].args[0], t7.API)
            if get.call_count == 2:
                self.assertEqual(get.call_args_list[1].args[0], info["assets"][1]["browser_download_url"])
            return get.call_count

    def test_update(self):
        first = release("v3.12")
        self.assertEqual(self.download(*first), 2)
        self.assertEqual(self.download(*first), 1)
        self.assertEqual({p.name for p in self.current.iterdir()}, set(t7.DLLS) | {"t7patch.files"})
        (self.store / "t7patch.conf").write_text("player settings")
        self.assertEqual(self.download(*release("v3.12", b"repack")), 2)
        self.assertEqual(self.download(*release("v3.13", b"new")), 2)
        self.assertEqual(t7.cached(self.current)[0], "v3.13")
        self.assertTrue((self.current / "t7patch.dll").read_bytes().endswith(b"new"))
        self.assertEqual((self.store / "t7patch.conf").read_text(), "player settings")

    def test_tag_variants(self):
        dotted = release("v.3.13", b"dotted", asset_name=f"{t7.MANUAL}.v3.13.zip")
        self.assertEqual(self.download(*dotted), 2)
        self.assertEqual(t7.cached(self.current)[0], "v3.13")
        self.assertTrue((self.current / "t7patch.dll").read_bytes().endswith(b"dotted"))
        self.assertEqual(self.download(*dotted), 1)
        bare = release("3.14", b"bare")
        self.assertEqual(self.download(*bare), 2)
        self.assertEqual(t7.cached(self.current)[0], "v3.14")
        self.assertTrue((self.current / "t7patch.dll").read_bytes().endswith(b"bare"))
        installed = t7.cached(self.current)
        for bad_tag in (".3.13", "v3.13-beta"):
            bad_info, bad_data = release(bad_tag, b"bad")
            self.assertEqual(self.download(bad_info, bad_data), 1)
            self.assertEqual(t7.cached(self.current), installed)

    def test_invalid_updates_and_repair(self):
        first = release("v3.12")
        self.download(*first)
        installed = t7.cached(self.current)
        info, data = release("v3.13", b"different payload")
        self.assertEqual(self.download(info, data[:-1]), 2)
        self.download(*release("v3.13", missing="t7patchloader.dll"))
        self.assertEqual(self.download(dict(info, prerelease=True), data), 1)
        self.assertEqual(self.download(dict(info, assets=info["assets"][:1]), data), 1)
        self.assertEqual(self.download(dict(info, assets=[dict(info["assets"][1], digest=None)]), data), 1)
        info["assets"][1]["browser_download_url"] = "https://example.org/other.zip"
        self.assertEqual(self.download(info, data), 1)
        self.assertEqual(t7.cached(self.current), installed)
        (self.current / "dsound.dll").write_bytes(b"corrupt")
        with patch.object(t7, "fetch", side_effect=OSError("offline")), self.assertRaises(SystemExit):
            t7.update(self.store)
        self.assertEqual(self.download(*first), 2)
        self.assertEqual(t7.cached(self.current), installed)

    def test_offline(self):
        with patch.object(t7, "fetch", side_effect=OSError("offline")), self.assertRaises(SystemExit):
            t7.update(self.store)
        self.download(*release("v3.12"))
        self.current.rename(self.store / "files.previous")
        with patch.object(t7, "fetch", side_effect=OSError("offline")):
            t7.update(self.store)
        self.assertEqual(t7.cached(self.current)[0], "v3.12")

    def test_rollback(self):
        self.download(*release("v3.12"))
        old = t7.cached(self.current)
        rename = Path.rename

        def fail_swap(src, dst):
            if src.parent != self.store and dst == self.current:
                raise OSError("simulated failure publishing a staged release")
            return rename(src, dst)

        with patch.object(Path, "rename", fail_swap):
            self.assertEqual(self.download(*release("v3.13", b"new")), 2)
        self.assertEqual(t7.cached(self.current), old)

    def test_crash_detection(self):
        subprocess.run(["/bin/bash", "-eu", "-c", r"""
home=$2
. "$1/tools/steam-mods.sh"
cd "$2"
printf MDMP > BlackOps3.exe.previous.dmp
touch -t 202001010000 BlackOps3.exe.previous.dmp
touch -t 202101010000 started
printf MDMP > assert_blackops3.exe_123.dmp
ln -s assert_blackops3.exe_123.dmp BlackOps3.exe.link.dmp
printf MD > BlackOps3.exe.current.dmp
if steam_t7patch_crash . started; then exit 1; fi
printf MDMP > BlackOps3.exe.current.dmp
if steam_t7patch_crash . missing; then exit 1; fi
steam_t7patch_crash . started
""", "bo3-test", kit, self.home], check=True)

    def test_gameprocess_log(self):
        subprocess.run(["/bin/bash", "-eu", "-c", r"""
home=$2
. "$1/tools/steam-mods.sh"
cd "$home"
record() { printf '[2026-12-14 14:18:10] AppID %s %s\r\n' "$1" "$2" >> events; }
start() { record 311210 'adding PID 1076 as a tracked process ""C:\Steam\Black Ops III\BlackOps3.exe""'; }
finish() { record 311210 "no longer tracking PID $1, exit code $2"; }
start; finish 1076 -1073740791
[ "$(steam_t7patch_exit events 0)" = -1073740791 ]
offset=$(wc -c <events)
finish 1076 -1073740791
if steam_t7patch_exit events "$offset"; then exit 1; fi
start
record 311210 'adding PID 1448 as a tracked process "C:\CrashUploader.exe BlackOps3.exe"'
finish 1448 -1073741819
record 455130 'no longer tracking PID 1076, exit code -1073740791'
if steam_t7patch_exit events "$offset"; then exit 1; fi
finish 1076 0
[ "$(steam_t7patch_exit events "$offset")" = 0 ]
start; finish 1076 -1073741819
[ "$(steam_t7patch_exit events "$offset")" = -1073741819 ]
if steam_t7patch_exit missing 0; then exit 1; fi
""", "bo3-test", kit, self.home], check=True)

    def test_steam_game_process_names(self):
        subprocess.run(["/bin/bash", "-eu", "-c", r"""
home=$2
. "$1/tools/steam-mods.sh"
ps() {
  [ "$*" = "-axww -o pid=,comm=" ]
  cat <<'PROCESSES'
  111 ./BlackOps3.exe
  222 C:\Program Files (x86)\Steam\steamapps\common\Call of Duty Black Ops III\blackops3.exe
  333 C:\Games\CrashUploader.exe
  444 C:\Games\NotBlackOps3.exe
  555 BlackOps3.exe
  666 ./BlackOps3.exe.old
PROCESSES
}
[ "$(steam_bo3_pids)" = "$(printf '111\n222\n555')" ]
ps() { echo "  777 Steam.exe"; }
if steam_bo3_pids; then exit 1; fi
""", "bo3-test", kit, self.home], check=True)

    def test_only_retry_a_confirmed_early_crash(self):
        subprocess.run(["/bin/bash", "-eu", "-c", r"""
home=$2 s_id=bo3 s_own=1
. "$1/tools/steam-mods.sh"
m_mod=t7patch
cd "$home"
steam_ready() { return 0; }
steam_bo3_pids() { return 1; }
for dll in dsound.dll t7patch.dll t7patchloader.dll; do echo existing > "$dll"; done
steam_t7patch_can_retry -1073740791 20 1 .
steam_t7patch_can_retry -1073741819 25 1 .
for status in 0 1 -15 ""; do
  if steam_t7patch_can_retry "$status" 20 1 .; then exit 1; fi
done
if steam_t7patch_can_retry -1073740791 26 1 .; then exit 1; fi
if steam_t7patch_can_retry -1073740791 20 2 .; then exit 1; fi
if m_mod=none steam_t7patch_can_retry -1073740791 20 1 .; then exit 1; fi
if s_own=0 steam_t7patch_can_retry -1073740791 20 1 .; then exit 1; fi
steam_bo3_pids() { return 0; }
if steam_t7patch_can_retry -1073740791 20 1 .; then exit 1; fi
steam_bo3_pids() { return 1; }
steam_ready() { return 1; }
if steam_t7patch_can_retry -1073740791 20 1 .; then exit 1; fi
steam_ready() { return 0; }
rm t7patchloader.dll
if steam_t7patch_can_retry -1073740791 20 1 .; then exit 1; fi
""", "bo3-test", kit, self.home], check=True)

    def test_launch_lock(self):
        subprocess.run(["/bin/bash", "-eu", "-c", r"""
home=$2 s_id=bo3
. "$1/tools/steam-mods.sh"
steam_bo3_pids() { return 0; }
if steam_bo3_lock; then exit 1; fi
steam_bo3_pids() { return 1; }
steam_bo3_lock
if steam_bo3_lock; then exit 1; fi
""", "bo3-test", kit, self.home], check=True)

    def test_retry_lifecycle(self):
        subprocess.run(["/bin/bash", "-eu", "-c", r"""
home=$2 dir=$2 s_id=bo3 s_exe=BlackOps3.exe s_own=1
. "$1/tools/steam-mods.sh"
cd "$home"
log=launch.log marker=started t7_process_log=events m_mod=t7patch attempts=0
for dll in dsound.dll t7patch.dll t7patchloader.dll; do echo existing > "$dll"; done
steam_ready() { return 0; }
steam_bo3_pids() { return 1; }
game_pids() { echo 1234; }
focus_helper() { :; }
steam_launch_via_client() { attempts=$((attempts + 1)); }
record() {
  printf '[2026-12-14 14:18:04] AppID 311210 adding PID 1076 as a tracked process ""C:\\Steam\\blackops3.exe""\r\n' >> events
  printf '[2026-12-14 14:18:10] AppID 311210 no longer tracking PID 1076, exit code %s\r\n' "$1" >> events
}
for result in 0 -1073740791 -1073741819; do
  attempts=0 t7_attempt=1 t7_failed=0
  steam_t7patch_begin
  SECONDS=$((SECONDS + 45)) # Waiting for Steam to install DirectX.
  steam_t7patch_started
  status=-1073740791
  if [ "$result" = -1073741819 ]; then
    status=$result
    touch -t 202101010000 "$marker"
    printf MDMP > BlackOps3.exe.current.dmp
    steam_t7patch_check_crash 2>error
    [ ! -s error ] && [ "$t7_failed" = 0 ] || exit 1
  fi
  # Steam writes the exit after Wine has already dropped the process.
  (sleep 0.4; record "$status") &
  steam_t7patch_retry
  [ "$attempts:$t7_failed" = 1:0 ]
  record "$result"
  if steam_t7patch_retry 2>error; then exit 1; fi
  [ "$attempts" = 1 ]
  if [ "$result" = 0 ]; then
    [ "$t7_failed" = 0 ] && [ ! -s error ] || exit 1
  else
    [ "$t7_failed" = 1 ] && grep -q '^ERROR:' error || exit 1
  fi
done
attempts=0 t7_attempt=1 t7_failed=0
steam_t7patch_begin
steam_t7patch_started
touch -t 202101010000 "$marker"
printf MDMP > BlackOps3.exe.current.dmp
record -1073740791
steam_t7patch_check_crash 2>error
[ ! -s error ] && [ "$t7_failed" = 0 ] || exit 1
SECONDS=$((SECONDS + 5))
steam_t7patch_check_crash 2>>error
if steam_t7patch_retry 2>>error; then exit 1; fi
[ "$attempts:$t7_failed" = 0:1 ]
[ "$(grep -c '^ERROR:' error)" = 1 ]
""", "bo3-test", kit, self.home], check=True)

    def test_steam(self):
        self.download(*release("v3.12"))
        # Run the real updater offline in the launcher's child Python process.
        tools = self.home / "kit/tools"
        tools.mkdir(parents=True)
        (tools / "t7patch.py").write_text(
            'import runpy, subprocess\nfrom unittest.mock import patch\n'
            'with patch.object(subprocess, "check_output", side_effect=OSError("offline")):\n'
            f'    runpy.run_path({str(kit / "tools/t7patch.py")!r}, run_name="__main__")\n')
        subprocess.run(["/bin/bash", "-eu", "-o", "pipefail", "-c", r"""
home=$1 kit="$1/kit" dir="$1/Black Ops III" s_id=bo3 s_part=sp STEAM_MOD_BO3=t7patch
WINEPREFIX="$home/prefix" s_argv=()
mkdir -p "$dir" "$WINEPREFIX/dosdevices" "$WINEPREFIX/drive_c/Program Files (x86)/Steam/config"
ln -s "$home" "$WINEPREFIX/dosdevices/c:"
printf '"PersonaName" "Steam Test"\n' > "$WINEPREFIX/drive_c/Program Files (x86)/Steam/config/loginusers.vdf"
. "$2/tools/steam-games.sh"
. "$2/tools/steam-mods.sh"
steam_title bo3 sp
reg() { echo "$*" >> "$home/reg"; }
if steam_mod_prepare "$dir"; then exit 1; fi
echo original > "$dir/BlackOps3.exe"
m_tools=1
steam_mod_prepare "$dir"
[ "$m_mod" = none ]
m_tools=
# A fully installed game can use T7 before the game creates either directory.
[ ! -e "$dir/players" ] && [ ! -e "$dir/LPC" ]
steam_mod_prepare "$dir"
[ ! -e "$dir/players" ] && [ ! -e "$dir/LPC" ]
steam_mod_args "$dir"
[ "$m_mod:$s_exe:$s_pad:$s_own" = t7patch:BlackOps3.exe:native:1 ]
grep -Fq 'BlackOps3.exe\DllOverrides /v dsound /d native,builtin' "$home/reg"
grep -Fq 'd3d11 /f' "$home/reg"
grep -qx 'playername=Steam Test' "$dir/t7patch.conf"
grep -qx 'isfriendsonly=1' "$dir/t7patch.conf"
grep -qx 'autoinstallmods=0' "$dir/t7patch.conf"
for dll in dsound.dll t7patch.dll t7patchloader.dll; do
  cmp "$dir/$dll" "$m_store/t7patch/files/$dll"
done
echo custom > "$dir/t7patch.conf"
echo diagnostics > "$dir/crashes.log"
mkdir -p "$dir/players"
echo generated > "$dir/players/bindings_0.cfg"
# A launcher exiting while BO3 is still alive must leave the DLLs alone.
steam_bo3_pids() { echo 1234; }
bo3_lock=active steam_mod_remove "$dir"
[ -e "$dir/t7patchloader.dll" ] && [ -s "$m_record" ] || exit 1
# A new launch after a crash must clean up before the next version check.
STEAM_MOD_BO3=none
steam_mod_prepare "$dir"
steam_mod_args "$dir"
grep -Fq 'BlackOps3.exe\DllOverrides /v dsound /f' "$home/reg"
[ "$(ls "$dir" | sort)" = "$(printf 'BlackOps3.exe\nplayers')" ]
grep -qx generated "$dir/players/bindings_0.cfg"
grep -qx original "$dir/BlackOps3.exe"
grep -qx custom "$m_store/t7patch/t7patch.conf"
grep -qx diagnostics "$m_store/t7patch/state/crashes.log"
STEAM_MOD_BO3=t7patch
steam_mod_prepare "$dir"
grep -qx custom "$dir/t7patch.conf"
steam_mod_remove "$dir"
echo manual > "$dir/t7patch.conf"
steam_mod_prepare "$dir"
steam_mod_remove "$dir"
grep -qx manual "$dir/t7patch.conf"
for file in dsound.dll d3d11.dll t7patchloader.dll; do
  echo existing > "$dir/$file"
  if steam_mod_prepare "$dir"; then exit 1; fi
  grep -qx existing "$dir/$file"
  rm "$dir/$file"
done
cp "$m_store/t7patch/files/dsound.dll" "$dir/dsound.dll"
if steam_mod_prepare "$dir"; then exit 1; fi
cmp "$dir/dsound.dll" "$m_store/t7patch/files/dsound.dll"
rm "$dir/dsound.dll" "$dir/t7patch.conf"
ln -s "$home/missing" "$dir/t7patch.conf"
if steam_mod_prepare "$dir"; then exit 1; fi
[ -L "$dir/t7patch.conf" ] && [ ! -e "$home/missing" ]
[ ! -e "$dir/dsound.dll" ] && [ ! -e "$dir/t7patch.dll" ] && [ ! -e "$dir/t7patchloader.dll" ]
""", "bo3-test", self.home, kit], check=True)


if __name__ == "__main__":
    unittest.main()
