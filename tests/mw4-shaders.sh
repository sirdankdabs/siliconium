#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kit=${KIT:-$PWD/kit}
sed -n '/^import glob, os, re, sys$/,/^PY$/p' "$kit/mw4.sh" | sed '$d' > "$tmp/preset.py"
test -s "$tmp/preset.py"

# Run only the launcher's settings pass. Never start Wine or read a real prefix.
/usr/bin/python3 -I - "$tmp" <<'PY'
import os
from pathlib import Path
import subprocess
import sys

tmp = Path(sys.argv[1])
for chip, ram, gpu, perf, tier in [(1, 16, 16, 8, 1), (5, 24, 20, 12, 2)]:
    prefix = tmp / f"M{chip} prefix"
    players = prefix / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
    (players / "player").mkdir(parents=True)
    live = players / "s.1.0.cod26.txt"
    audio = players / "player/g.cod26.1.0.l.txt"
    stamp = prefix / ".sil-mw4-preset-v2"
    profile = prefix / ".sil-mw4-profile-preset-v1"
    signature = f"mw4-v2:M{chip}:{ram}g:{gpu}g:t{tier}:{perf}p\n"

    def launch(tune):
        subprocess.run([sys.executable, "-I", str(tmp / "preset.py"), str(prefix),
                        "1920", "1080", *map(str, [ram, gpu, perf, tier, chip]),
                        "1", "1", "auto", str(tune)], check=True,
                       env={**os.environ, "MW4_REFLECTION_STAGES": ""})

    # In-game frame generation is deliberately opposite to this GPU's default.
    def settings(shader, shading):
        return "\r\n".join([
            f"\ufeff  \tShaderQuality@0;19450;7764 = {shader}  // one of Default, Medium, Low",
            f"  ShadingQuality@0;14472;11445\t=\t{shading}\t // one of Low, High",
            "Resolution@0;56178;35888 = 1600x900",
            "TextureQuality@0;61129;7764 = 2 // user preference",
            f"DLSSFrameGeneration@0;57752;48403 = {'true' if tier == 1 else 'false'}",
            "ReflectionProbeRelighting@0;42543;9045 = 1",
            "VideoMemoryScaleMP@0;59710;7707 = 0.480000",
            "ShaderQualityOverride@0;19450;7764 = Default",
            "OtherShadingQuality@0;14472;11445 = High",
            "DxrMode@10;123;456 = keep",
            "// ShaderQuality@0;19450;7764 = Default",
            "CustomSetting@0;123;456 = keep",
        ]).encode()

    stamp.write_text(signature)
    profile.write_text("mw4-profile-v1:M1:16g:16g:t1:8p\n")
    audio.write_bytes(b"Volume@0;123;456 = 0.250000\r\n")
    original = settings("Default", "High")
    expected = settings("Low", "Low")
    for suffix in (".bak", ".tmp"):
        (players / (live.name + suffix)).write_bytes(original)
    (players / "s.1.0.cod25.txt").write_bytes(original)
    unrelated = players / "player" / live.name
    unrelated.write_bytes(original)
    protected = {p: p.read_bytes() for p in prefix.rglob("*") if p.is_file()}

    def verify_protected(case):
        for path, data in protected.items():
            assert path.read_bytes() == data, (chip, case, path.name)

    for tune in (1, 0):
        live.write_bytes(original)
        launch(tune)
        assert live.read_bytes() == expected, (chip, tune, "only shader values should change")
        verify_protected(tune)
        os.utime(live, (1000000000, 1000000000))
        before = live.stat()
        launch(tune)
        after = live.stat()
        assert (before.st_ino, before.st_mtime_ns) == (after.st_ino, after.st_mtime_ns)
    print(f"PASS M{chip} {ram} GB shader repair on relaunch, preserved preferences and no redundant writes")

    # Upgrade on the same Mac, then simulate a transfer from another GPU tier.
    stamp.unlink()
    legacy = prefix / ".sil-mw4-preset-v1"
    legacy.write_text(signature.replace("mw4-v2:", "mw4-v1:"))
    other_mac = "mw4-v2:M5:24g:20g:t2:12p\n" if chip == 1 else "mw4-v2:M1:16g:16g:t1:8p\n"
    for change, previous in (("v1 migration", None), ("hardware change", other_mac)):
        if previous:
            stamp.write_text(previous)
        live.write_bytes(original)
        launch(1)
        assert live.read_bytes() == expected, (chip, change, "custom graphics were reset")
        verify_protected(change)
    print(f"PASS M{chip} v1 migration and hardware change preserve custom graphics and volume")

    stamp.unlink()
    profile.unlink()
    live.write_bytes(b"ShaderQuality@0 = Default\nShadingQuality@0 = High\n")
    launch(1)
    assert live.read_bytes() == b"ShaderQuality@0 = Low\nShadingQuality@0 = Low\n"
    assert audio.read_bytes() == protected[audio], "legacy audio without a separate stamp"
    profile.write_bytes(protected[profile])
    live.unlink()
    stamp.unlink()
    legacy.unlink(missing_ok=True)
    launch(1)
    assert not stamp.exists() and not live.exists(), "backups cannot consume the initial preset"
    live.symlink_to(unrelated)
    launch(1)
    assert not stamp.exists() and live.is_symlink() and unrelated.read_bytes() == original
    live.unlink()
    live.write_bytes(original)
    launch(0)
    assert live.read_bytes() == expected and not stamp.exists(), "preset opted out"
    live.write_bytes(original)
    launch(1)
    assert stamp.read_text() == signature
    assert b"ShaderQuality@0;19450;7764 = Low" in live.read_bytes()
    assert b"ShadingQuality@0;14472;11445\t=\tLow" in live.read_bytes()
    verify_protected("first profile")
    print(f"PASS M{chip} {ram} GB delayed first profile, opt-out and untouched backups")

    # Fresh prefix: Session 1 creates raw defaults, launcher snapshots them on Metal
    # init, user customizes Resolution/TextureQuality/Volume in Session 1, and Launch 2
    # upgrades untouched raw defaults without overwriting Session 1 user edits.
    import json as _json
    stamp.unlink()
    profile.unlink()
    snap = prefix / ".sil-mw4-initial-v1.json"
    raw_gfx = "\r\n".join([
        "ShaderQuality@0;19450;7764 = Default",
        "ShadingQuality@0;14472;11445 = High",
        "Resolution@0;56178;35888 = Auto:1920x1080",
        "ResolutionMultiplier@0;64786;30730 = 59",
        "AATechniquePreferredMP@0;47961;48403 = SMAA",
        "TextureQuality@0;61129;7764 = 0",
        "GPUUploadHeaps@0;57752;20945 = true",
        "VRS@0;57752;20945 = true",
        "HDR@0;3781;43096 = Automatic",
    ]).encode()
    raw_audio = b"AudioMixPreset@0;1;2 = treyarchMix\r\nVolume@0;123;456 = 0.800000\r\n"
    live.write_bytes(raw_gfx)
    audio.write_bytes(raw_audio)
    snap.write_text(_json.dumps({
        "graphics": {
            "ShaderQuality@0": "Default", "ShaderQuality": "Default",
            "ShadingQuality@0": "High", "ShadingQuality": "High",
            "Resolution@0": "Auto:1920x1080", "Resolution": "Auto:1920x1080",
            "ResolutionMultiplier@0": "59", "ResolutionMultiplier": "59",
            "AATechniquePreferredMP@0": "SMAA", "AATechniquePreferredMP": "SMAA",
            "TextureQuality@0": "0", "TextureQuality": "0",
            "GPUUploadHeaps@0": "true", "GPUUploadHeaps": "true",
        },
        "audio": {
            "AudioMixPreset@0": "treyarchMix", "AudioMixPreset": "treyarchMix",
            "Volume@0": "0.800000", "Volume": "0.800000",
        },
    }))
    # Simulate Session 1 player edits before Launch 2.
    live.write_bytes(raw_gfx.replace(b"Auto:1920x1080", b"2560x1440").replace(b"TextureQuality@0;61129;7764 = 0", b"TextureQuality@0;61129;7764 = 2"))
    audio.write_bytes(raw_audio.replace(b"0.800000", b"0.350000"))
    launch(1)
    got_gfx = live.read_bytes()
    got_audio = audio.read_bytes()
    assert b"Resolution@0;56178;35888 = 2560x1440" in got_gfx, "Session 1 custom resolution clobbered"
    assert b"TextureQuality@0;61129;7764 = 2" in got_gfx, "Session 1 custom texture quality clobbered"
    assert b"ResolutionMultiplier@0;64786;30730 = 100" in got_gfx, "untouched raw render scale not upgraded"
    assert b"AATechniquePreferredMP@0;47961;48403 = DLSS" in got_gfx, "untouched raw AA not upgraded"
    assert b"GPUUploadHeaps@0;57752;20945 = false" in got_gfx, "untouched raw GPUUploadHeaps not upgraded"
    assert b"ShaderQuality@0;19450;7764 = Low" in got_gfx
    assert b"ShadingQuality@0;14472;11445 = Low" in got_gfx
    assert b"VRS@0;57752;20945 = false" in got_gfx
    assert b"HDR@0;3781;43096 = Off" in got_gfx
    assert b"Volume@0;123;456 = 0.350000" in got_audio, "Session 1 custom volume clobbered"
    assert b"AudioMixPreset@0;1;2 = headphones" in got_audio, "untouched raw audio mix not upgraded"
    assert stamp.exists() and profile.exists() and not snap.exists()
    print(f"PASS M{chip} {ram} GB fresh-prefix first-session edits preserved while untouched defaults upgrade")

    # Rotated config files (s.1.0.cod26.txt0 / g.cod26.1.0.l.txt0) are repaired and
    # tuned like unsuffixed files, while .bak/.tmp remain untouched.
    live.unlink()
    audio.unlink()
    stamp.unlink()
    profile.unlink()
    rot_gfx = players / "s.1.0.cod26.txt0"
    rot_gfx_bak = players / "s.1.0.cod26.txt0.bak"
    rot_gfx_tmp = players / "s.1.0.cod26.txt0.tmp"
    rot_audio = players / "player/g.cod26.1.0.l.txt0"
    rot_audio_bak = players / "player/g.cod26.1.0.l.txt0.bak"
    rot_gfx.write_bytes(raw_gfx)
    rot_gfx_bak.write_bytes(raw_gfx)
    rot_gfx_tmp.write_bytes(raw_gfx)
    rot_audio.write_bytes(raw_audio)
    rot_audio_bak.write_bytes(raw_audio)
    launch(1)
    got_rot_gfx = rot_gfx.read_bytes()
    got_rot_audio = rot_audio.read_bytes()
    assert b"ShaderQuality@0;19450;7764 = Low" in got_rot_gfx
    assert b"ShadingQuality@0;14472;11445 = Low" in got_rot_gfx
    assert b"HDR@0;3781;43096 = Off" in got_rot_gfx
    assert b"VRS@0;57752;20945 = false" in got_rot_gfx
    assert b"AudioMixPreset@0;1;2 = headphones" in got_rot_audio
    assert rot_gfx_bak.read_bytes() == raw_gfx and rot_gfx_tmp.read_bytes() == raw_gfx
    assert rot_audio_bak.read_bytes() == raw_audio
    assert stamp.exists() and profile.exists()
    print(f"PASS M{chip} {ram} GB rotated s.1.0.cod26.txt0 / g.cod26.1.0.l.txt0 tuned while .bak/.tmp stay untouched")
PY

# Verify mw4_snapshot_fresh_defaults captures rotated .txt0 files and ignores .bak.
sed -n '/^mw4_snapshot_fresh_defaults() {/,/^}/p' "$kit/mw4.sh" > "$tmp/snap.sh"
test -s "$tmp/snap.sh"
snap_pfx="$tmp/snap-prefix"
snap_players="$snap_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
mkdir -p "$snap_players/player"
printf 'ShaderQuality@0;19450;7764 = Default\r\n' > "$snap_players/s.1.0.cod26.txt0"
printf 'ShaderQuality@0;19450;7764 = BackupOnly\r\n' > "$snap_players/s.1.0.cod26.txt0.bak"
printf 'Volume@0;123;456 = 0.800000\r\n' > "$snap_players/player/g.cod26.1.0.l.txt0"
printf 'Volume@0;123;456 = 0.100000\r\n' > "$snap_players/player/g.cod26.1.0.l.txt0.bak"
/bin/bash -eu -c '. "'"$tmp/snap.sh"'"; mw4_snapshot_fresh_defaults "'"$snap_pfx"'" 1'
/usr/bin/python3 -I - "$snap_pfx/.sil-mw4-initial-v1.json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
assert data["graphics"]["ShaderQuality"] == "Default", data
assert data["audio"]["Volume"] == "0.800000", data
PY
echo 'PASS MW4 fresh-defaults snapshot captures rotated .txt0 files and ignores .bak'

# Verify GPTK 4 / CrossArchitecture integrity, engine signature DLL hashing, MetalFX
# degradation check, GPTK 4 < 4.0b4 warning on macOS 27.3+, non-silent Randgrid start,
# and codCrashHandler diagnostic surfacing.
sed -n '/^mw4_macos_version() {/,/^mw4_ensure_crossarch_engine() {/p' "$kit/mw4.sh" | sed '$d' > "$tmp/mw4-helpers.sh"
sed -n '/^mw4_sc_run() {/,/^mw4_stop() {/p' "$kit/mw4.sh" | sed '$d' >> "$tmp/mw4-helpers.sh"
test -s "$tmp/mw4-helpers.sh"

/bin/bash -eu -c '
  tmp="'"$tmp"'"
  kit="'"$kit"'"
  home="$tmp/sil-home"
  mw4_logs="$home/logs/mw4"
  mw4_ca_prefix="$home/prefix-mw4-crossarch"
  mw4_ca_wine_sha256="deadbeef"
  mw4_ca_overlay="$tmp/overlay.tar.xz"
  mw4_gptk4_dir="$home/cache/gptk4"
  mw4_gptk4_fw="$mw4_gptk4_dir/D3DMetal.framework"
  mw4_gptk4_ca_fw="$mw4_gptk4_dir/CrossArchitecture.framework"
  mkdir -p "$mw4_logs" "$mw4_ca_prefix/drive_c/windows/system32" \
    "$mw4_gptk4_fw/Versions/A" "$mw4_gptk4_ca_fw/Versions/A" \
    "$mw4_gptk4_dir/external" "$mw4_gptk4_dir/wine/aarch64-unix" \
    "$mw4_gptk4_dir/wine/aarch64-windows"
  step() { printf "==> %s\n" "$*"; }
  . "$kit/tools/digest.sh"
  . "'"$tmp/mw4-helpers.sh"'"

  printf "overlay-v1\n" > "$mw4_ca_overlay"
  printf "D3DMetal-4.0b4\n" > "$mw4_gptk4_dir/VERSION"
  printf "d3dmetal-bin\n" > "$mw4_gptk4_fw/Versions/A/D3DMetal"
  printf "ca-bin-v1\n" > "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture"
  printf "d3dshared\n" > "$mw4_gptk4_dir/external/libd3dshared.dylib"
  printf "ca-so\n" > "$mw4_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
  for dll in libcrossarchitecture.dll d3d12.dll d3d12core.dll dxgi.dll nvapi64.dll nvngx-on-metalfx.dll; do
    printf "%s-v1\n" "$dll" > "$mw4_gptk4_dir/wine/aarch64-windows/$dll"
  done
  cp "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$mw4_ca_prefix/drive_c/windows/system32/nvngx.dll"
  cp "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$mw4_ca_prefix/drive_c/windows/system32/_nvngx.dll"

  MW4_OS_VERSION=27.3 mw4_has_gptk4_crossarch
  mw4_has_metalfx_dll "$mw4_gptk4_dir" "$mw4_ca_prefix/drive_c/windows/system32"

  # Missing CrossArchitecture binary, dxgi.dll, or d3d12core.dll must fail CrossArch readiness.
  for req in \
    "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture" \
    "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll"
  do
    mv "$req" "$req.hide"
    if MW4_OS_VERSION=27.3 mw4_has_gptk4_crossarch; then
      echo "FAIL: mw4_has_gptk4_crossarch passed without $req" >&2
      exit 1
    fi
    mv "$req.hide" "$req"
  done

  # Changing any hashed GPTK 4 DLL or CrossArchitecture binary must refresh the engine signature.
  sig0=$(mw4_crossarch_engine_sig)
  for f in \
    "$mw4_gptk4_ca_fw/Versions/A/CrossArchitecture" \
    "$mw4_gptk4_dir/wine/aarch64-windows/dxgi.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/d3d12core.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/nvapi64.dll" \
    "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  do
    cp "$f" "$f.orig"
    printf "updated\n" >> "$f"
    sig1=$(mw4_crossarch_engine_sig)
    test "$sig1" != "$sig0"
    mv "$f.orig" "$f"
  done
  rm -f "$mw4_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  sig_no_mfx=$(mw4_crossarch_engine_sig)
  test "$sig_no_mfx" != "$sig0"
  if mw4_has_metalfx_dll "$mw4_gptk4_dir" "$mw4_ca_prefix/drive_c/windows/system32"; then
    echo "FAIL: mw4_has_metalfx_dll should fail when nvngx-on-metalfx.dll is missing" >&2
    exit 1
  fi
  echo "PASS MW4 GPTK 4 CrossArch readiness, DLL engine signature hashing, and MetalFX guard"

  # GPTK 4 < 4.0b4 warning on macOS >= 27.3 only.
  wlog="$home/logs/mw4.log"
  : > "$wlog"
  for old_v in D3DMetal-4.0b1 D3DMetal-4.0b2 D3DMetal-4.0b3; do
    out=$(mw4_gptk4_warn_if_old "$old_v" "$wlog" "27.3")
    printf "%s\n" "$out" | grep -q "==> Warning: Imported Apple GPTK 4 (${old_v}) is older than 4.0b4 on macOS 27.3"
  done
  grep -q "D3DMetal-4.0b3" "$wlog"
  : > "$wlog"
  for ok_case in "D3DMetal-4.0b3:27.2.1" "D3DMetal-4.0b4:27.3" "D3DMetal-4.0b5:27.3" "D3DMetal-4.0:27.3" "D3DMetal-4.1b1:27.4"; do
    v="${ok_case%%:*}"
    osv="${ok_case##*:}"
    if mw4_gptk4_warn_if_old "$v" "$wlog" "$osv" >/dev/null; then
      echo "FAIL: unexpected warning for $ok_case" >&2
      exit 1
    fi
  done
  test ! -s "$wlog"
  echo "PASS MW4 GPTK 4 version warning triggers only for < 4.0b4 on macOS 27.3+"

  # Non-silent Randgrid sc logging (success + failure paths, bounded).
  fake_wine="'"$tmp"'/fake-wine.sh"
  cat > "$fake_wine" <<'\''SH'\''
#!/bin/bash
shift # drop "sc"
verb=$1 svc=$2
case "$FAKE_SC_MODE:$verb" in
  ok:query)
    if [ -f "'"$tmp"'/svc-running" ]; then
      printf "        STATE              : 4  RUNNING\r\n"
      exit 0
    fi
    printf "0024:err:sc:main failed to open service 1060\r\n" >&2
    exit 1
    ;;
  ok:create) exit 0 ;;
  ok:start) touch "'"$tmp"'/svc-running"; exit 0 ;;
  fail:query)
    printf "        STATE              : 1  STOPPED\r\n"
    exit 0
    ;;
  fail:config) exit 0 ;;
  fail:start)
    printf "0024:err:sc:main StartService failed 1053\r\n" >&2
    exit 29
    ;;
esac
SH
  chmod +x "$fake_wine"
  : > "$wlog"
  rm -f "'"$tmp"'/svc-running"
  FAKE_SC_MODE=ok MW4_SC_POLL_DELAY=0.01 mw4_start_randgrid "$fake_wine" "$wlog" "atvi-randgrid_sr_offline" "C:\\mw4\\Randgrid.sys"
  grep -q "sc create atvi-randgrid_sr_offline rc=0" "$wlog"
  grep -q "STATE=4 RUNNING" "$wlog"
  : > "$wlog"
  if FAKE_SC_MODE=fail MW4_SC_POLL_DELAY=0.01 mw4_start_randgrid "$fake_wine" "$wlog" "atvi-randgrid_sr_offline" "C:\\mw4\\Randgrid.sys"; then
    echo "FAIL: expected failing Randgrid start to return non-zero" >&2
    exit 1
  fi
  grep -q "StartService failed 1053" "$wlog"
  grep -q "Warning: Randgrid service atvi-randgrid_sr_offline did not report RUNNING" "$wlog"
  echo "PASS MW4 logs Randgrid sc status and errors cleanly without hanging"

  # codCrashHandler diagnostic surfacing (datafile.json, crashhandler.log fallback, mtime filter, symlink safety).
  now=$(date +%s)
  temp_cod="$mw4_ca_prefix/drive_c/users/player/AppData/Local/Temp/Activision/Call of Duty"
  mkdir -p "$temp_cod/old-run" "$temp_cod/new-df"
  printf "{\"sys_error\": 9999, \"exception_code\": 3221225477}\n" > "$temp_cod/old-run/datafile.json"
  touch -t 202001010000 "$temp_cod/old-run/datafile.json"
  test -z "$(mw4_summarize_crash "$mw4_ca_prefix" "$now")"

  # Symlink escaping prefix must be ignored.
  printf "{\"sys_error\": 1337}\n" > "'"$tmp"'/outside.json"
  ln -s "'"$tmp"'/outside.json" "$temp_cod/new-df/datafile.json"
  test -z "$(mw4_summarize_crash "$mw4_ca_prefix" "$now")"
  rm -f "$temp_cod/new-df/datafile.json"

  cat > "$temp_cod/new-df/datafile.json" <<'\''JSON'\''
{
  "sys_error": 6068,
  "exception_code": 3221225477,
  "popup_exception_message": "Allow Steam to Verify the integrity of your game files the next time you start the game.\nThis process will take a few minutes but it might solve your current issue.\r\n\r\nTo contact customer service support, go to https://support.activision.com\r\n\r\nError Code: 0xC0000005 (0x00000000) N\nLocation: 0x0000000140123456\nModule: sp26-cod.exe"
}
JSON
  summary=$(mw4_summarize_crash "$mw4_ca_prefix" "$now")
  printf "%s\n" "$summary" | grep -q "sys_error=6068"
  printf "%s\n" "$summary" | grep -q "ExceptionCode=0xC0000005"
  printf "%s\n" "$summary" | grep -q "Error Code: 0xC0000005"
  printf "%s\n" "$summary" | grep -q "Module: sp26-cod.exe"
  ! printf "%s\n" "$summary" | grep -q "Allow Steam to Verify"

  # Fallback to crashhandler.log when datafile.json is absent.
  rm -f "$temp_cod/new-df/datafile.json"
  cat > "$temp_cod/new-df/crashhandler.log" <<'\''LOG'\''
[04:26:22(021ms) UTC][   INFO][        CMDLINE]: Argument [--exception_info_addr] has been set to : 140697186976064
[04:26:23(100ms) UTC][  ERROR][           CORE]: Fatal DirectX device removed (DEV ERROR 6068)
LOG
  summary2=$(mw4_summarize_crash "$mw4_ca_prefix" "$now")
  printf "%s\n" "$summary2" | grep -q "DEV ERROR 6068"
  ! printf "%s\n" "$summary2" | grep -q "CMDLINE"
  echo "PASS MW4 surfaces codCrashHandler datafile.json / crashhandler.log summaries safely"
'

grep -q 'mw4_reap_crash_handlers' "$kit/mw4.sh"
grep -q 'degrading D3DM_ENABLE_METALFX=0' "$kit/mw4.sh"
grep -q 'backup="${mw4_ca_engine}\.old\.\$\$"' "$kit/mw4.sh"
grep -q '"CurrentBuild"="19045"' "$kit/mw4.sh"
grep -q 'winebus\.sys winehid\.sys hidclass\.sys hidparse\.sys' "$kit/mw4.sh"
echo 'PASS MW4 crash-handler reaping, MetalFX fallback, controller drivers, CurrentBuild, and atomic engine swap wired'

# Verify MW4 <=12 GB safety tier + non-destructive Reflex thermal & HTTPStream upgrade (never touches MaxFpsInGame).
/usr/bin/python3 -I - "$tmp" <<'PY'
import os, subprocess, sys
from pathlib import Path
tmp = Path(sys.argv[1])

# Existing stamped 16 GB prefix with raw IW9 stock defaults gets one-time thermal + HTTPStream upgrade.
pfx = tmp / "mw4-thermal-upgrade"
players = pfx / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
(players / "12345").mkdir(parents=True)
(pfx / ".sil-mw4-preset-v2").write_text("mw4-v2:M1:16g:16g:t1:8p\n")
(pfx / ".sil-mw4-profile-preset-v1").write_text("mw4-profile-v1:M1:16g:16g:t1:8p\n")
live = players / "s.1.0.cod26.txt"
gfile = players / "12345/g.cod26.1.0.l.txt"
live.write_bytes("\r\n".join([
    "CapFps@0;57752;20945 = false",
    "MaxFpsInGame@0;13305;58861 = 250 // 30 to 300",
    "MaxFpsInMenu@0;13305;27917 = 120 // 30 to 300",
    "MaxFpsOutOfFocus@0;35936;15032 = 30 // 5 to 300",
    "ShaderQuality@0;19450;7764 = Low",
    "ShadingQuality@0;14472;11445 = Low",
]).encode())
gfile.write_bytes("\r\n".join([
    "HTTPStreamUsageLimit@0;57752;48403 = false",
    "HTTPStreamLimitMBytes@0;29045;7764 = 0",
]).encode())
subprocess.run([sys.executable, "-I", str(tmp / "preset.py"), str(pfx),
                "1920", "1080", "16", "16", "8", "1", "1", "1", "1", "auto", "1"], check=True)
got = live.read_bytes()
got_g = gfile.read_bytes()
assert b"CapFps@0;57752;20945 = true" in got
assert b"MaxFpsInGame@0;13305;58861 = 250" in got, "MaxFpsInGame must remain untouched"
assert b"MaxFpsInMenu@0;13305;27917 = 60" in got
assert b"MaxFpsOutOfFocus@0;35936;15032 = 5" in got
assert b"HTTPStreamUsageLimit@0;57752;48403 = true" in got_g
assert b"HTTPStreamLimitMBytes@0;29045;7764 = 2048" in got_g
# User changing MaxFpsInMenu back to 120 after stamp must persist.
live.write_bytes(got.replace(b"MaxFpsInMenu@0;13305;27917 = 60", b"MaxFpsInMenu@0;13305;27917 = 120"))
subprocess.run([sys.executable, "-I", str(tmp / "preset.py"), str(pfx),
                "1920", "1080", "16", "16", "8", "1", "1", "1", "1", "auto", "1"], check=True)
assert b"MaxFpsInMenu@0;13305;27917 = 120" in live.read_bytes()

# <= 12 GB Mac fresh prefix gets 0.45 VRAM / TextureQuality=2 / WorldStreamingQuality=Low / 1024 MB HTTP cache.
pfx8 = tmp / "mw4-8gb"
players8 = pfx8 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
(players8 / "12345").mkdir(parents=True)
live8 = players8 / "s.1.0.cod26.txt"
g8 = players8 / "12345/g.cod26.1.0.l.txt"
live8.write_bytes(b"VideoMemoryScaleMP@0 = 0.850000\r\nTextureQuality@0 = 0\r\nWorldStreamingQuality@0 = High\r\nMaxFpsInGame@0 = 250\r\nMaxFpsInMenu@0 = 120\r\nMaxFpsOutOfFocus@0 = 30\r\n")
g8.write_bytes(b"HTTPStreamUsageLimit@0 = false\r\nHTTPStreamLimitMBytes@0 = 0\r\n")
subprocess.run([sys.executable, "-I", str(tmp / "preset.py"), str(pfx8),
                "1920", "1080", "8", "8", "4", "1", "1", "1", "1", "auto", "1"], check=True)
got8 = live8.read_bytes()
assert b"VideoMemoryScaleMP@0 = 0.450000" in got8
assert b"TextureQuality@0 = 2" in got8
assert b"WorldStreamingQuality@0 = Low" in got8
assert b"MaxFpsInGame@0 = 250" in got8
assert b"MaxFpsInMenu@0 = 60" in got8
assert b"MaxFpsOutOfFocus@0 = 5" in got8
assert b"HTTPStreamLimitMBytes@0 = 1024" in g8.read_bytes()
print("PASS MW4 <=12 GB tier, non-destructive thermal/HTTPStream upgrades, and untouched MaxFpsInGame")
PY
