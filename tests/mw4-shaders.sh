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
PY
