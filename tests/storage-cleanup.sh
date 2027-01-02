#!/bin/bash
# Comprehensive isolated test suite for Siliconium Smart Storage & Shader Cleanup.
# Uses private temp HOME, SIL_HOME, SIL_DARWIN_CACHE_DIR, and SIL_DARWIN_TEMP_DIR
# so zero host files or real /private/var/folders caches are ever touched.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-"$root/kit"}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/storage-cleanup-test.XXXXXX")
trap 'chmod -R u+w "$tmp" 2>/dev/null || true; rm -rf "$tmp"' EXIT

pass_count=0
ok() {
  pass_count=$((pass_count + 1))
  printf '  PASS [%02d]: %s\n' "$pass_count" "$1"
}
fail() {
  printf '  FAIL: %s\n' "$1" >&2
  exit 1
}

assert_exists() {
  [ -e "$1" ] || [ -L "$1" ] || fail "Expected path to exist: $1"
}
assert_gone() {
  [ ! -e "$1" ] && [ ! -L "$1" ] || fail "Expected path to be removed: $1"
}

echo "==> 1. Syntax & hygiene gates"
/usr/bin/python3 -IB -c 'import py_compile, sys; py_compile.compile(sys.argv[1], cfile=sys.argv[2], doraise=True)' "$kit/tools/storage-cleanup.py" "$tmp/storage-cleanup.pyc"
bash -n "$kit/storage-cleanup.sh"
[ -x "$kit/storage-cleanup.sh" ] || fail "kit/storage-cleanup.sh must be executable"
! grep -nE '/Users/[a-zA-Z0-9._-]+' "$kit/tools/storage-cleanup.py" "$kit/storage-cleanup.sh" "$root/app/Sources/Siliconium/StorageCleanupViews.swift" | grep -v '/Users/Shared' ||
  fail "Found hardcoded user path in storage-cleanup sources"
ok "py_compile, bash -n, executable bit, and zero hardcoded user paths"

# Helper to write N kilobytes of real non-sparse data
make_blob() {
  local path=$1 kb=${2:-64}
  mkdir -p "$(dirname "$path")"
  dd if=/dev/zero of="$path" bs=1024 count="$kb" >/dev/null 2>&1
}

# Build isolated fixture environment
f_home="$tmp/user-home"
sil="$f_home/Library/Application Support/Siliconium"
dcache="$tmp/darwin-C"
dtemp="$tmp/darwin-T"
games_root="$tmp/my-games"
mkdir -p "$f_home/.Trash" "$sil/cache" "$sil/logs" "$dcache" "$dtemp" "$games_root/BO7" "$games_root/BO2" "$games_root/COD3"

# Configure settings.conf:
# - BO7_DIR & BO2_DIR exist locally -> configured
# - OWN_MW4_DIR points to a non-existent local path -> orphaned
# - OWN_COLDWAR_DIR points to unplugged /Volumes/ExternalSSD/ColdWar -> STILL configured!
# - OWN_COD3_ISO exists locally -> configured
: > "$games_root/COD3/cod3.iso"
cat > "$sil/settings.conf" <<EOF
BO7_DIR=$games_root/BO7
BO7_D3DM_MTL4=1
BO2_DIR=$games_root/BO2
OWN_MW4_DIR=$games_root/DeletedMW4
OWN_COLDWAR_DIR=/Volumes/DisconnectedSSD/ColdWar
OWN_COD3_ISO=$games_root/COD3/cod3.iso
EOF

# Populate DARWIN_USER_CACHE_DIR with Siliconium caches + unrelated macOS/3rd-party caches
make_blob "$dcache/io.siliconium.bo7.crossarch.mtl1.os26C62/functions.data" 200
make_blob "$dcache/io.siliconium.bo7.crossarch.mtl0.os26C62/functions.data" 150
make_blob "$dcache/io.siliconium.bo7.crossarch.mtl1.os25A10/functions.data" 180
make_blob "$dcache/io.siliconium.bo7-play-clean.abc123.profile/functions.data" 120
make_blob "$dcache/io.siliconium.mw4.crossarch.mtl1.os26C62/functions.data" 160
make_blob "$dcache/io.siliconium.coldwar.crossarch.mtl1.os26C62/functions.data" 140
make_blob "$dcache/io.siliconium.lab.KOJIUJ.mw19/functions.data" 110
make_blob "$dcache/io.siliconium.verify-metal.9999/functions.data" 40
make_blob "$dcache/com.siliconium.cod3/com.apple.metal/functions.data" 90
make_blob "$dcache/com.siliconium.cod3.bench/com.apple.metal/functions.data" 30
make_blob "$dcache/io.github.siliconium.game/com.apple.metal/functions.data" 80
make_blob "$dcache/io.github.siliconium.temp.deadbeef/com.apple.metalfe/a.pcm" 20
make_blob "$dcache/dxmt/plutonium-bootstrapper-win32.exe/shaders_320.db" 100
make_blob "$dcache/dxmt/BlackOps3.exe/shaders_320.db" 70
make_blob "$dcache/dxmt/bo2-draws.exe/shaders_320.db" 25
make_blob "$dcache/d3dm/cod25-cod.exe/shaders.cache/bin" 50
make_blob "$dcache/d3dm/smoke.exe/shaders.cache/bin" 15

# Ensure mtl1.os26C62 is strictly newer than mtl0.os26C62 for superseded-variant detection
/usr/bin/python3 - "$dcache" <<'PY'
import os, sys, time
dc = sys.argv[1]
now = time.time()
os.utime(os.path.join(dc, "io.siliconium.bo7.crossarch.mtl0.os26C62/functions.data"), (now - 7200, now - 7200))
os.utime(os.path.join(dc, "io.siliconium.bo7.crossarch.mtl0.os26C62"), (now - 7200, now - 7200))
os.utime(os.path.join(dc, "io.siliconium.bo7.crossarch.mtl1.os26C62/functions.data"), (now - 60, now - 60))
os.utime(os.path.join(dc, "io.siliconium.bo7.crossarch.mtl1.os26C62"), (now - 60, now - 60))
PY

# Unrelated macOS & third-party caches (MUST NEVER BE SCANNED OR TOUCHED!)
make_blob "$dcache/clang/ModuleCache.pcm" 120
make_blob "$dcache/com.apple.metal/16777235_530/functions.data" 120
make_blob "$dcache/com.apple.metalfe/modules.idx" 60
make_blob "$dcache/com.codeweavers.CrossOver.wineloader/com.apple.metal/functions.data" 90
make_blob "$dcache/com.metalsharp.game.IW8-Mod.mullion/data.bin" 90
make_blob "$dcache/net.pcsx2.pcsx2/shaders.bin" 50
make_blob "$dcache/io.github.siliconium/Cache.db" 40
make_blob "$dcache/dxmt/SomeThirdPartyGame.exe/shaders_320.db" 80
make_blob "$dcache/d3dm/UnrelatedGame.exe/shaders.cache/bin" 80

# Populate DARWIN_USER_TEMP_DIR
make_blob "$dtemp/cod3-checkpoint.AbCdEf12/state.bin" 60
make_blob "$dtemp/winetemp-111-222/ntdll.so" 20
make_blob "$dtemp/winetemp-111-222/wineboot.exe" 20
make_blob "$dtemp/winetemp-unverified/notes.txt" 20
make_blob "$dtemp/com.apple.siriactionsd/model.bin" 40

# Populate SIL_HOME (prefixes, engines, build cache, logs, protected items)
make_blob "$sil/cache/gptk4/D3DMetal.framework/D3DMetal" 128
make_blob "$sil/cache/bo7-crossarch-downloads/wine.tar.xz" 128
make_blob "$sil/engine/bin/wine" 64
make_blob "$sil/engine/lib64/mvkcache.bin.v2.0" 48
make_blob "$sil/prefix/system.reg" 64
make_blob "$sil/prefix-bo7-crossarch/system.reg" 96
make_blob "$sil/cache/bo7-crossarch-engine/bin/wine" 96
make_blob "$sil/prefix-mw4-crossarch/system.reg" 88
make_blob "$sil/cache/mw4-crossarch-engine/bin/wine" 88
make_blob "$sil/prefix-coldwar-crossarch/system.reg" 72
make_blob "$sil/prefix-bo7-fex/system.reg" 40
make_blob "$sil/prefix-coldwar-ca-test/system.reg" 40
make_blob "$sil/cache/mw4-crossarch-engine.old/bin/wine" 40
make_blob "$sil/cod3/build-cache/work/build.ninja" 110
make_blob "$sil/cod3/native/SLUS-21426/COD3" 90
make_blob "$sil/logs/bo7-kronos.log" 32
make_blob "$sil/logs/mw4/session.log" 32
make_blob "$sil/logs/Crash-2026-12-24-120000.txt" 24
make_blob "$sil/cache/mw3-dl-sessions/sess-1/tmp.bin" 24

# Also test symlink attack vectors (must NEVER follow or touch victim!)
victim_dir="$tmp/victim-outside"
make_blob "$victim_dir/precious.dat" 32
ln -s "$victim_dir" "$dcache/io.siliconium.bo6.crossarch.symlink-trap"
ln -s "$victim_dir" "$dcache/io.siliconium.mw4.crossarch.mtl1.os26C62/nested-escape"

run_sc() {
  env HOME="$f_home" SIL_HOME="$sil" \
      SIL_DARWIN_CACHE_DIR="$dcache" SIL_DARWIN_TEMP_DIR="$dtemp" \
      SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" \
      SIL_STORAGE_TEST_ACTIVE_GAMES="${TEST_ACTIVE_GAMES:-none}" \
      bash "$kit/storage-cleanup.sh" "$@"
}

echo "==> 2. Scan classification, allowlist, zero double-counting & external-drive safety"
scan_json=$(run_sc --scan --json)
/usr/bin/python3 - "$scan_json" <<'PY'
import json, sys
rep = json.loads(sys.argv[1])
assert rep["schema_version"] == 1
assert rep["can_clean"] is True
assert rep["os_build"] == "26C62"

# Zero double counting: sum(categories) == summary.total_bytes
cat_sum = sum(c["bytes"] for c in rep["categories"])
assert cat_sum == rep["summary"]["total_bytes"], f"{cat_sum} != {rep['summary']['total_bytes']}"

# Ensure ZERO unrelated macOS / 3rd-party paths were classified
names = {it["name"] for it in rep["items"]}
forbidden = {
    "clang", "com.apple.metal", "com.apple.metalfe",
    "com.codeweavers.CrossOver.wineloader", "com.metalsharp.game.IW8-Mod.mullion",
    "net.pcsx2.pcsx2", "io.github.siliconium",
    "dxmt/SomeThirdPartyGame.exe", "d3dm/UnrelatedGame.exe",
    "winetemp-unverified", "com.apple.siriactionsd",
    "io.siliconium.bo6.crossarch.symlink-trap",
}
overlap = names & forbidden
assert not overlap, f"Forbidden paths leaked into scan: {overlap}"

items_by_name = {it["name"]: it for it in rep["items"]}
# Active vs stale OS vs superseded variant for BO7
assert items_by_name["io.siliconium.bo7.crossarch.mtl1.os26C62"]["is_orphan"] is False
assert items_by_name["io.siliconium.bo7.crossarch.mtl1.os26C62"]["category"] == "shaders"
assert items_by_name["io.siliconium.bo7.crossarch.mtl1.os25A10"]["is_stale_os"] is True
assert items_by_name["io.siliconium.bo7.crossarch.mtl1.os25A10"]["is_orphan"] is True
assert items_by_name["io.siliconium.bo7.crossarch.mtl0.os26C62"]["is_stale_variant"] is True
assert items_by_name["io.siliconium.bo7.crossarch.mtl0.os26C62"]["is_orphan"] is True
assert items_by_name["io.siliconium.bo7-play-clean.abc123.profile"]["is_orphan"] is True

# External drive game (Cold War) MUST remain configured & NOT orphaned
games_by_id = {g["id"]: g for g in rep["games"]}
assert games_by_id["coldwar"]["configured"] is True
assert items_by_name["io.siliconium.coldwar.crossarch.mtl1.os26C62"]["is_orphan"] is False

# Missing local game (MW4): shader orphaned, prefix stays in prefixes (save-safe!), engine in engines
assert games_by_id["mw4"]["configured"] is False
assert items_by_name["io.siliconium.mw4.crossarch.mtl1.os26C62"]["is_orphan"] is True
assert items_by_name["prefix-mw4-crossarch"]["is_orphan"] is False
assert items_by_name["prefix-mw4-crossarch"]["category"] == "prefixes"
assert items_by_name["prefix-mw4-crossarch"]["part"] == "prefix"
assert items_by_name["cache/mw4-crossarch-engine"]["is_orphan"] is False
assert items_by_name["cache/mw4-crossarch-engine"]["category"] == "engines"
assert items_by_name["cache/mw4-crossarch-engine"]["part"] == "engine"
assert games_by_id["mw4"]["engine_bytes"] > 0
assert games_by_id["mw4"]["prefix_bytes"] > 0

# Zero per-game double-counting: shaders + engine + prefix + logs + build_cache == total_bytes
for g in rep["games"]:
    part_sum = (
        g["shaders_bytes"]
        + g["engine_bytes"]
        + g["prefix_bytes"]
        + g["logs_bytes"]
        + g["build_cache_bytes"]
    )
    assert part_sum == g["total_bytes"], f"{g['id']}: {part_sum} != {g['total_bytes']}"

# Protected items strictly protected
for pname in ("cache/gptk4", "cache/bo7-crossarch-downloads", "engine", "prefix", "logs/Crash-2026-12-24-120000.txt"):
    assert items_by_name[pname]["protected"] is True, f"{pname} should be protected"
    assert items_by_name[pname]["reclaimable"] is False, f"{pname} should not be reclaimable"
PY
ok "Scan classifies all categories accurately with zero collateral items"

echo "==> 3. Dry-run preview mutates ZERO files"
dry_out=$(run_sc --clean --scope orphans --dry-run --json)
/usr/bin/python3 - "$dry_out" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["dry_run"] is True
assert res["reclaimable_bytes"] > 0
assert res["freed_bytes"] == 0
assert res["item_count"] >= 10
PY
assert_exists "$dcache/io.siliconium.bo7.crossarch.mtl1.os25A10/functions.data"
assert_exists "$dcache/io.siliconium.lab.KOJIUJ.mw19/functions.data"
assert_exists "$dtemp/cod3-checkpoint.AbCdEf12/state.bin"
ok "Dry-run reports exact reclaimable bytes without deleting anything"

echo "==> 4. Active-game guard blocks clean & skips auto"
set +e
blocked_json=$(TEST_ACTIVE_GAMES="cod25-cod.exe" run_sc --clean --scope orphans --json)
blocked_rc=$?
set -e
[ "$blocked_rc" -eq 2 ] || fail "Expected exit 2 when game is running, got $blocked_rc"
/usr/bin/python3 - "$blocked_json" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["blocked"] is True
assert res["reason"] == "active_game_running"
assert "cod25-cod.exe" in res["active_games"]
PY
auto_skip_json=$(TEST_ACTIVE_GAMES="sp26-cod.exe" run_sc --clean --auto --force --json)
/usr/bin/python3 - "$auto_skip_json" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["skipped"] is True
assert res["reason"] == "active_game_running"
PY
assert_exists "$dcache/io.siliconium.bo7.crossarch.mtl1.os25A10/functions.data"
ok "Active-game guard blocks interactive clean and skips auto-maintenance"

echo "==> 5. Clean orphans (save-safe, zero collateral damage, symlink safe)"
orph_json=$(run_sc --clean --scope orphans --json)
/usr/bin/python3 - "$orph_json" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["freed_bytes"] > 0
assert not res["errors"], f"Unexpected errors: {res['errors']}"
PY
# Orphans removed
assert_gone "$dcache/io.siliconium.bo7.crossarch.mtl1.os25A10"
assert_gone "$dcache/io.siliconium.bo7.crossarch.mtl0.os26C62"
assert_gone "$dcache/io.siliconium.bo7-play-clean.abc123.profile"
assert_gone "$dcache/io.siliconium.mw4.crossarch.mtl1.os26C62"
assert_gone "$dcache/io.siliconium.lab.KOJIUJ.mw19"
assert_gone "$dcache/io.siliconium.verify-metal.9999"
assert_gone "$dcache/com.siliconium.cod3.bench"
assert_gone "$dcache/io.github.siliconium.temp.deadbeef"
assert_gone "$dcache/dxmt/bo2-draws.exe"
assert_gone "$dcache/d3dm/smoke.exe"
assert_gone "$dtemp/cod3-checkpoint.AbCdEf12"
assert_gone "$dtemp/winetemp-111-222"
assert_exists "$sil/prefix-bo7-fex/system.reg"
assert_exists "$sil/prefix-coldwar-ca-test/system.reg"
assert_gone "$sil/cache/mw4-crossarch-engine.old"
assert_gone "$sil/cache/mw3-dl-sessions/sess-1"
# Active caches, external-drive game, save-safe prefixes, protected & unrelated caches MUST SURVIVE!
assert_exists "$dcache/io.siliconium.bo7.crossarch.mtl1.os26C62/functions.data"
assert_exists "$dcache/io.siliconium.coldwar.crossarch.mtl1.os26C62/functions.data"
assert_exists "$dcache/com.siliconium.cod3/com.apple.metal/functions.data"
assert_exists "$dcache/io.github.siliconium.game/com.apple.metal/functions.data"
assert_exists "$sil/prefix-mw4-crossarch/system.reg"
assert_exists "$sil/prefix-bo7-crossarch/system.reg"
assert_exists "$sil/cache/gptk4/D3DMetal.framework/D3DMetal"
assert_exists "$sil/cache/bo7-crossarch-downloads/wine.tar.xz"
assert_exists "$sil/logs/Crash-2026-12-24-120000.txt"
assert_exists "$victim_dir/precious.dat"
assert_exists "$dcache/clang/ModuleCache.pcm"
assert_exists "$dcache/com.apple.metal/16777235_530/functions.data"
assert_exists "$dcache/com.apple.metalfe/modules.idx"
assert_exists "$dcache/com.codeweavers.CrossOver.wineloader/com.apple.metal/functions.data"
assert_exists "$dcache/com.metalsharp.game.IW8-Mod.mullion/data.bin"
assert_exists "$dcache/net.pcsx2.pcsx2/shaders.bin"
assert_exists "$dcache/io.github.siliconium/Cache.db"
assert_exists "$dcache/dxmt/SomeThirdPartyGame.exe/shaders_320.db"
assert_exists "$dcache/d3dm/UnrelatedGame.exe/shaders.cache/bin"
assert_exists "$dtemp/winetemp-unverified/notes.txt"
assert_exists "$dtemp/com.apple.siriactionsd/model.bin"
ok "Orphan cleanup reclaimed stale/lab/old-OS caches with zero collateral or symlink traversal"

echo "==> 6. Granular per-game parts (build-cache only, shaders only, logs only, full reset)"
run_sc --clean --scope game-parts --game cod3 --parts build-cache --json >/dev/null
assert_gone "$sil/cod3/build-cache"
assert_exists "$sil/cod3/native/SLUS-21426/COD3"
assert_exists "$dcache/com.siliconium.cod3/com.apple.metal/functions.data"

run_sc --clean --scope game-parts --game bo7 --parts shaders --json >/dev/null
assert_gone "$dcache/io.siliconium.bo7.crossarch.mtl1.os26C62"
assert_gone "$dcache/d3dm/cod25-cod.exe"
assert_exists "$sil/prefix-bo7-crossarch/system.reg"
assert_exists "$sil/cache/bo7-crossarch-engine/bin/wine"
assert_exists "$games_root/BO7"

run_sc --clean --scope logs --json >/dev/null
assert_gone "$sil/logs/bo7-kronos.log"
assert_gone "$sil/logs/mw4"
assert_exists "$sil/logs/Crash-2026-12-24-120000.txt"

run_sc --clean --scope full --game bo7 --json >/dev/null
assert_gone "$sil/prefix-bo7-crossarch"
assert_gone "$sil/cache/bo7-crossarch-engine"
! grep -q '^BO7_' "$sil/settings.conf" || fail "BO7_* keys should be removed on full reset"
grep -q '^BO2_DIR=' "$sil/settings.conf" || fail "Unrelated BO2_DIR must remain in settings.conf"
assert_exists "$games_root/BO7"
assert_exists "$sil/cache/bo7-crossarch-downloads/wine.tar.xz"
assert_exists "$sil/cache/gptk4/D3DMetal.framework/D3DMetal"
ok "Granular build-cache, shaders-only, logs-only, and full-game reset work cleanly"

echo "==> 7. Opt-in game install folder removal requires strict double confirmation"
make_blob "$games_root/BO2/t6mp.exe" 32
set +e
run_sc --clean --scope game-parts --game bo2 --parts game-files --json >/dev/null 2>&1
rc_no_flag=$?
run_sc --clean --scope game-parts --game bo2 --parts game-files --include-game-files --confirm-game-files bo1 --json >/dev/null 2>&1
rc_bad_confirm=$?
set -e
[ "$rc_no_flag" -ne 0 ] || fail "game-files without --include-game-files must fail"
[ "$rc_bad_confirm" -ne 0 ] || fail "game-files with mismatched --confirm-game-files must fail"
assert_exists "$games_root/BO2/t6mp.exe"

# Valid double-confirmed removal moves BO2 folder to ~/.Trash (never permanent rm)
gf_json=$(run_sc --clean --scope game-parts --game bo2 --parts shaders,game-files --include-game-files --confirm-game-files bo2 --json)
assert_gone "$games_root/BO2"
assert_gone "$dcache/dxmt/plutonium-bootstrapper-win32.exe"
/usr/bin/python3 - "$gf_json" <<'PY'
import json, os, sys
res = json.loads(sys.argv[1])
trashed = res.get("game_files_trashed_to")
assert trashed and os.path.isdir(trashed), f"Expected BO2 folder moved to Trash, got {trashed}"
PY
! grep -q '^BO2_DIR=' "$sil/settings.conf" || fail "BO2_DIR should be cleared after trashing game files"

# Protected path ($HOME) must ALWAYS be refused even with double confirmation
printf 'WAW_DIR=%s\n' "$f_home" >> "$sil/settings.conf"
set +e
run_sc --clean --scope game-parts --game waw --parts game-files --include-game-files --confirm-game-files waw --json >/dev/null 2>&1
rc_home_protect=$?
set -e
[ "$rc_home_protect" -ne 0 ] || fail "Refusing protected HOME path must fail"
assert_exists "$f_home"
ok "Game install folder removal enforces double confirmation, refuses protected paths, and moves safely to Trash"

echo "==> 8. Policy persistence, age auto-cleanup, recent-run throttle, and uninstall toggle"
pol_json=$(run_sc --policy --set STORAGE_AUTO_MAINTENANCE=1 --set STORAGE_SHADER_CAP_GB=4 --set STORAGE_STALE_DAYS=30 --set STORAGE_AUTO_CLEAN_UNINSTALL=0 --json)
/usr/bin/python3 - "$pol_json" <<'PY'
import json, sys
p = json.loads(sys.argv[1])["policy"]
assert p["auto_maintenance"] is True
assert p["shader_cap_gb"] == 4
assert p["stale_days"] == 30
assert p["auto_clean_uninstall"] is False
PY

# Create a 45-day-old shader cache and a 1-day-old shader cache for configured Cold War
make_blob "$dcache/io.siliconium.coldwar.rosetta.mtl0.os26C62/functions.data" 64
/usr/bin/python3 - "$dcache/io.siliconium.coldwar.rosetta.mtl0.os26C62" <<'PY'
import os, sys, time
old = time.time() - (45 * 86400)
p = sys.argv[1]
os.utime(os.path.join(p, "functions.data"), (old, old))
os.utime(p, (old, old))
PY

auto_json=$(run_sc --clean --auto --json)
/usr/bin/python3 - "$auto_json" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["skipped"] is False
assert res["freed_bytes"] > 0
PY
assert_gone "$dcache/io.siliconium.coldwar.rosetta.mtl0.os26C62"
assert_exists "$dcache/io.siliconium.coldwar.crossarch.mtl1.os26C62/functions.data"

# Second --auto within 12h must throttle cleanly
throttled_json=$(run_sc --clean --auto --json)
/usr/bin/python3 - "$throttled_json" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["skipped"] is True
assert res["reason"] == "recent_run"
PY

# --from-uninstall respects STORAGE_AUTO_CLEAN_UNINSTALL=0 vs =1
uninst_skip=$(run_sc --clean --scope shaders --game coldwar --from-uninstall --json)
/usr/bin/python3 - "$uninst_skip" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["skipped"] is True
assert res["reason"] == "auto_clean_uninstall_disabled"
PY
assert_exists "$dcache/io.siliconium.coldwar.crossarch.mtl1.os26C62/functions.data"

run_sc --policy --set STORAGE_AUTO_CLEAN_UNINSTALL=1 --json >/dev/null
run_sc --clean --scope shaders --game t9mod --from-uninstall --json >/dev/null
assert_gone "$dcache/io.siliconium.coldwar.crossarch.mtl1.os26C62"
ok "Policy persistence, 30-day stale auto-cleanup, 12h throttle, and --from-uninstall alias sweep work"

echo "==> 9. LRU shader size-cap eviction unit verification (4 GB cap)"
/usr/bin/python3 -IB - "$kit/tools/storage-cleanup.py" <<'PY'
import importlib.util, sys, time
spec = importlib.util.spec_from_file_location("sc", sys.argv[1])
sc = importlib.util.module_from_spec(spec)
sys.modules["sc"] = sc
spec.loader.exec_module(sc)

now = time.time()
GIB = 1024 * 1024 * 1024
items = [
    sc.StorageItem("a", "/tmp/a", "a", "shaders", "shaders", "darwin_cache", "/tmp", 3 * GIB, 10, now - 3000, 0.1, game_id="mw19", is_shader=True),
    sc.StorageItem("b", "/tmp/b", "b", "shaders", "shaders", "darwin_cache", "/tmp", 3 * GIB, 10, now - 1000, 0.05, game_id="bo7", is_shader=True),
    sc.StorageItem("c", "/tmp/c", "c", "shaders", "shaders", "darwin_cache", "/tmp", 2 * GIB, 10, now - 100, 0.01, game_id="mw4", is_shader=True),
]
picked = sc.select_auto_maintenance_items(items, {"shader_cap_gb": 4, "stale_days": 30})
picked_ids = [x.id for x in picked]
# Total 8 GiB > 4 GiB cap: must evict oldest ('a' 3 GiB -> 5 GiB, then 'b' 3 GiB -> 2 GiB <= 4 GiB), keeping newest 'c'!
assert picked_ids == ["a", "b"], f"Expected ['a', 'b'], got {picked_ids}"
PY
ok "LRU size-cap policy evicts oldest shaders first and preserves newest active shader"

echo "==> 10. Sandbox isolation & symlinked cache root refusal"
ext_cache="$tmp/external-host-cache"
make_blob "$ext_cache/io.siliconium.bo6.crossarch.mtl1.os26C62/functions.data" 64
custom_sil="$tmp/custom-sandbox-sil"
mkdir -p "$custom_sil/cache" "$tmp/stub-bin"
cat > "$tmp/stub-bin/getconf" <<STUB
#!/bin/bash
if [ "\${1:-}" = DARWIN_USER_CACHE_DIR ]; then printf '%s/\n' "$ext_cache"; exit 0; fi
if [ "\${1:-}" = DARWIN_USER_TEMP_DIR ]; then printf '%s/\n' "$dtemp"; exit 0; fi
exec /usr/bin/getconf "\$@"
STUB
chmod 755 "$tmp/stub-bin/getconf"

sandbox_scan=$(env PATH="$tmp/stub-bin:/usr/bin:/bin" HOME="$f_home" SIL_HOME="$custom_sil" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --scan --json)
/usr/bin/python3 - "$sandbox_scan" <<'PY'
import json, sys
rep = json.loads(sys.argv[1])
assert rep["paths"]["darwin_sandboxed"] is True
assert rep["paths"]["darwin_cache_dir"] == ""
assert rep["items"] == []
PY
env PATH="$tmp/stub-bin:/usr/bin:/bin" HOME="$f_home" SIL_HOME="$custom_sil" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --clean --scope shaders --json >/dev/null
assert_exists "$ext_cache/io.siliconium.bo6.crossarch.mtl1.os26C62/functions.data"

# Symlinked SIL_DARWIN_CACHE_DIR must be refused cleanly
sym_cache="$tmp/symlinked-darwin-cache"
ln -s "$ext_cache" "$sym_cache"
env HOME="$f_home" SIL_HOME="$sil" SIL_DARWIN_CACHE_DIR="$sym_cache" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --clean --scope shaders --json >/dev/null
assert_exists "$ext_cache/io.siliconium.bo6.crossarch.mtl1.os26C62/functions.data"
# Fresh non-existent SIL_HOME should be created cleanly by --policy --set
fresh_sil="$tmp/brand-new-sil-home"
fresh_pol=$(env HOME="$f_home" SIL_HOME="$fresh_sil" SIL_DARWIN_CACHE_DIR="$dcache" SIL_DARWIN_TEMP_DIR="$dtemp" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --policy --set STORAGE_AUTO_MAINTENANCE=1 --json)
assert_exists "$fresh_sil/settings.conf"
/usr/bin/python3 - "$fresh_pol" <<'PY'
import json, sys
assert json.loads(sys.argv[1])["policy"]["auto_maintenance"] is True
PY
ok "Custom SIL_HOME sandbox isolation, symlinked root refusal, and fresh-home policy creation work"

echo "==> 11. Verifier regressions: external Steam VDF, default BO6/BO7 dirs, shared Plutonium launcher, install_path parity, symlink chmod safety"
t11_home="$tmp/t11-user"
t11_sil="$t11_home/Library/Application Support/Siliconium"
t11_cache="$tmp/t11-darwin-C"
t11_temp="$tmp/t11-darwin-T"
t11_ext_steam="$tmp/t11-ext-steam"
mkdir -p "$t11_home/.Trash" "$t11_sil/cache" "$t11_sil/logs" "$t11_cache" "$t11_temp" \
         "$t11_sil/prefix-steam/drive_c/Program Files (x86)/Steam/config" \
         "$t11_sil/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps" \
         "$t11_sil/prefix-steam/dosdevices" \
         "$t11_ext_steam/steamapps" \
         "$t11_sil/games/Call of Duty Black Ops 6" \
         "$t11_sil/games/Call of Duty Black Ops 7" \
         "$tmp/t11-games/WAW" \
         "$tmp/t11-games/BO6-Steam"

# Map external Steam library via dosdevices e: (mounted) + unplugged Z:\Volumes\OfflineDrive\SteamLib (apps block)
ln -s "$t11_ext_steam" "$t11_sil/prefix-steam/dosdevices/e:"
: > "$t11_ext_steam/steamapps/appmanifest_311210.acf"
cat > "$t11_sil/prefix-steam/drive_c/Program Files (x86)/Steam/config/libraryfolders.vdf" <<'VDF'
"libraryfolders"
{
  "0"
  {
    "path" "C:\\Program Files (x86)\\Steam"
    "apps"
    {
    }
  }
  "1"
  {
    "path" "E:\\"
    "apps"
    {
    }
  }
  "2"
  {
    "path" "Z:\\Volumes\\OfflineDrive\\SteamLib"
    "apps"
    {
      "476600" "50000000000"
    }
  }
}
VDF

# Default BO6 & BO7 folders non-empty, plus BO6 stale OWN_BO6_DIR vs valid BO6_STEAM_DIR parity test
: > "$t11_sil/games/Call of Duty Black Ops 7/cod25-cod.exe"
: > "$tmp/t11-games/BO6-Steam/t10-mod.exe"
cat > "$t11_sil/settings.conf" <<EOF
WAW_DIR=$tmp/t11-games/WAW
OWN_BO6_DIR=$tmp/t11-games/DeletedOwnBO6
BO6_STEAM_DIR=$tmp/t11-games/BO6-Steam
EOF

make_blob "$t11_cache/dxmt/BlackOps3.exe/shaders_320.db" 40
make_blob "$t11_cache/dxmt/s2_sp64_ship.exe/shaders_320.db" 40
make_blob "$t11_cache/dxmt/plutonium-launcher-win32.exe/shaders_320.db" 40
make_blob "$t11_cache/io.siliconium.bo7.crossarch.mtl1.os26C62/functions.data" 40

t11_scan=$(env HOME="$t11_home" SIL_HOME="$t11_sil" SIL_DARWIN_CACHE_DIR="$t11_cache" SIL_DARWIN_TEMP_DIR="$t11_temp" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --scan --json)

/usr/bin/python3 - "$t11_scan" "$tmp/t11-games/BO6-Steam" <<'PY'
import json, sys
rep = json.loads(sys.argv[1])
bo6_steam = sys.argv[2]
games = {g["id"]: g for g in rep["games"]}
items = {i["name"]: i for i in rep["items"]}

# External mounted Steam library (BO3 appid 311210) & unplugged external VDF (WWII appid 476600) are configured
assert games["bo3"]["configured"] is True
assert items["dxmt/BlackOps3.exe"]["is_orphan"] is False
assert games["wwii"]["configured"] is True
assert items["dxmt/s2_sp64_ship.exe"]["is_orphan"] is False

# Default BO7 folder recognized even with BO7_DIR unset
assert games["bo7"]["configured"] is True
assert items["io.siliconium.bo7.crossarch.mtl1.os26C62"]["is_orphan"] is False

# Shared plutonium-launcher-win32.exe is NOT orphaned when WAW is configured (even without BO2!)
plut = items["dxmt/plutonium-launcher-win32.exe"]
assert plut["game_id"] is None
assert plut["is_orphan"] is False

# BO6 install_path points to existing BO6_STEAM_DIR (not stale OWN_BO6_DIR)
assert games["bo6"]["install_path"] == bo6_steam
PY

# Verify dry-run game-files resolves the EXACT same BO6_STEAM_DIR shown in install_path
t11_dry=$(env HOME="$t11_home" SIL_HOME="$t11_sil" SIL_DARWIN_CACHE_DIR="$t11_cache" SIL_DARWIN_TEMP_DIR="$t11_temp" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --clean --scope game-parts --game bo6 --parts game-files --include-game-files --confirm-game-files bo6 --dry-run --json)
/usr/bin/python3 - "$t11_dry" "$tmp/t11-games/BO6-Steam" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["would_trash_game_files"] == sys.argv[2], f"Expected {sys.argv[2]}, got {res.get('would_trash_game_files')}"
PY

# Verify _rmtree_no_symlinks NEVER chmods symlink target when unlinking from a read-only parent directory
ro_parent="$tmp/t11-ro-parent"
ext_secret="$tmp/t11-ext-secret"
mkdir -p "$ro_parent" "$ext_secret"
printf 'keep-mode\n' > "$ext_secret/file.txt"
chmod 444 "$ext_secret/file.txt"
ln -s "$ext_secret/file.txt" "$ro_parent/link-to-secret"
chmod 555 "$ro_parent"
/usr/bin/python3 -IB - "$kit/tools/storage-cleanup.py" "$ro_parent" "$ext_secret/file.txt" <<'PY'
import importlib.util, os, stat, sys
spec = importlib.util.spec_from_file_location("sc", sys.argv[1])
sc = importlib.util.module_from_spec(spec)
sys.modules["sc"] = sc
spec.loader.exec_module(sc)
sc._rmtree_no_symlinks(sys.argv[2])
assert not os.path.lexists(sys.argv[2])
st = os.lstat(sys.argv[3])
assert stat.S_IMODE(st.st_mode) == 0o444, f"External symlink target mode mutated: {oct(stat.S_IMODE(st.st_mode))}"
PY
ok "External Steam VDF, default BO6/BO7 dirs, shared Plutonium launcher, install_path parity, and symlink chmod safety pass"

echo "==> 12. Track 5: Engine vs Prefix separation, symlinked CrossArch shared base non-double-counting & protection"
t12_home="$tmp/t12-user"
t12_sil="$t12_home/Library/Application Support/Siliconium"
t12_cache="$tmp/t12-darwin-C"
t12_temp="$tmp/t12-darwin-T"
t12_games="$tmp/t12-games"
base_key="wine-macfixes-11.23-build8-macos-arm64-abcdef123456"
base_dir="$t12_sil/cache/crossarch-base/$base_key"

mkdir -p "$t12_home/.Trash" "$t12_sil/cache" "$t12_sil/logs" "$t12_cache" "$t12_temp" \
         "$t12_games/MW19" "$t12_games/BO6" "$t12_games/COD3" "$t12_games/ColdWar"
: > "$t12_games/COD3/cod3.iso"
cat > "$t12_sil/settings.conf" <<EOF
OWN_MW19_DIR=$t12_games/MW19
OWN_BO6_DIR=$t12_games/BO6
OWN_COLDWAR_DIR=$t12_games/ColdWar
OWN_COD3_ISO=$t12_games/COD3/cod3.iso
EOF

# Populate shared CrossArch base (~2048 KB total) following #209 layout + read-only files + transient artifacts
make_blob "$base_dir/lib/GStreamer.framework/GStreamer" 1024
make_blob "$base_dir/lib/wine/aarch64-windows/shell32.dll" 512
make_blob "$base_dir/lib/wine/i386-windows/kernel32.dll" 256
make_blob "$base_dir/share/wine/wine.inf" 256
printf 'deadbeef12345678\n' > "$base_dir/.sil-base-sig"
mkdir -p "$base_dir/bin"
printf '#!/bin/sh\nexit 0\n' > "$base_dir/bin/wineserver"
chmod 755 "$base_dir/bin/wineserver"
# Lock/staging artifacts inside cache/crossarch-base/ and sibling lock/staging must NEVER be swept as orphans
printf '99999\n' > "$t12_sil/cache/crossarch-base/.${base_key}.lock"
make_blob "$t12_sil/cache/crossarch-base/crossarch-base-${base_key}.tmp.abc123/partial.bin" 16
printf '99999\n' > "$t12_sil/cache/crossarch-base.lock"
chmod 444 "$base_dir/lib/wine/aarch64-windows/shell32.dll"
chmod 555 "$base_dir/lib/wine/aarch64-windows"

# Populate symlinked per-game CrossArch engines (~48 KB real files + symlinks to 2048 KB shared base!)
make_symlinked_ca_engine() {
  local eng_dir=$1
  mkdir -p "$eng_dir/bin" "$eng_dir/lib/wine/aarch64-unix" "$eng_dir/lib/wine/aarch64-windows" "$eng_dir/lib/wine/i386-windows"
  printf '%s\n' "$base_key" > "$eng_dir/.sil-ca-base"
  make_blob "$eng_dir/bin/wine" 16
  make_blob "$eng_dir/lib/wine/aarch64-unix/ntdll.so" 16
  make_blob "$eng_dir/lib/wine/aarch64-windows/d3d12.dll" 16
  ln -s "$base_dir/bin/wineserver" "$eng_dir/bin/wineserver"
  ln -s "$base_dir/share" "$eng_dir/share"
  ln -s "$base_dir/lib/GStreamer.framework" "$eng_dir/lib/GStreamer.framework"
  ln -s "$base_dir/lib/wine/aarch64-windows/shell32.dll" "$eng_dir/lib/wine/aarch64-windows/shell32.dll"
  ln -s "$base_dir/lib/wine/i386-windows/kernel32.dll" "$eng_dir/lib/wine/i386-windows/kernel32.dll"
}

make_symlinked_ca_engine "$t12_sil/cache/mw19-crossarch-engine"
make_symlinked_ca_engine "$t12_sil/cache/bo6-crossarch-engine"
make_symlinked_ca_engine "$t12_sil/cache/coldwar-crossarch-engine"
# Also add prefixes, downloader/mod caches, COD3 PCSX2.app vs native saves, and an orphan cache
make_blob "$t12_sil/prefix-mw19-crossarch/system.reg" 128
make_blob "$t12_sil/prefix-mw19-crossarch/drive_c/users/crossover/save.dat" 64
make_blob "$t12_sil/prefix-bo6-crossarch/system.reg" 144
make_blob "$t12_sil/prefix-coldwar-crossarch/system.reg" 112
make_blob "$t12_sil/cache/t9mod/installer.zip" 32
make_blob "$t12_sil/t9mod/.injected_originals.json" 24
make_blob "$t12_sil/cache/bo6-depotdownloader/xdg-data/DepotDownloader/config.vdf" 40
make_blob "$t12_sil/cod3/PCSX2.app/Contents/MacOS/PCSX2" 80
make_blob "$t12_sil/cod3/native/SLUS-21426/campaign.ps2" 96
make_blob "$t12_sil/cod3/engine-mc0/SLUS-21426_5E843024/BASLUS-21426/save.dat" 64
make_blob "$t12_sil/cod3/mc0/BASLUS-21426/save.dat" 32
make_blob "$t12_sil/cod3/savestates/slot_01.sstate" 72
printf 'preset=modern_fps\nmouse_sens=1.25\n' > "$t12_sil/cod3/controls.conf"
make_blob "$t12_sil/cod3/memcards/Mcd001.ps2" 48
make_blob "$t12_sil/cod3/metal-cache/SLUS-21426_5E843024/pipelines.metallib" 56
make_blob "$t12_cache/io.siliconium.lab.TEST.mw19/functions.data" 32
make_blob "$t12_sil/cache/mw19-crossarch-engine.old/bin/wine" 24

run_t12() {
  env HOME="$t12_home" SIL_HOME="$t12_sil" \
      SIL_DARWIN_CACHE_DIR="$t12_cache" SIL_DARWIN_TEMP_DIR="$t12_temp" \
      SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" \
      SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
      bash "$kit/storage-cleanup.sh" "$@"
}

t12_scan=$(run_t12 --scan --json)
/usr/bin/python3 - "$t12_scan" <<'PY'
import json, sys
rep = json.loads(sys.argv[1])
items = {it["name"]: it for it in rep["items"]}
games = {g["id"]: g for g in rep["games"]}
cats = {c["id"]: c for c in rep["categories"]}

# 1. Zero double-counting across categories and per-game parts
assert sum(c["bytes"] for c in rep["categories"]) == rep["summary"]["total_bytes"]
for g in rep["games"]:
    assert g["shaders_bytes"] + g["engine_bytes"] + g["prefix_bytes"] + g["logs_bytes"] + g["build_cache_bytes"] == g["total_bytes"]

# 2. Shared CrossArch base is strictly protected & measured ONCE (~2048+ KB)
base = items["cache/crossarch-base"]
assert base["category"] == "shared"
assert base["part"] == "shared"
assert base["protected"] is True
assert base["reclaimable"] is False
assert base["bytes"] >= 2048 * 1024, f"Expected shared base >= 2 MiB, got {base['bytes']}"
assert "1 runtime version" in base["reason"], f"Unexpected base reason: {base['reason']}"
assert "cache/crossarch-base.lock" not in items

# 3. Symlinked per-game CrossArch engines measure ONLY real files (~48 KB), NOT 2048 KB!
for eng_name in ("cache/mw19-crossarch-engine", "cache/bo6-crossarch-engine", "cache/coldwar-crossarch-engine"):
    eng = items[eng_name]
    assert eng["category"] == "engines", f"{eng_name} category={eng['category']}"
    assert eng["part"] == "engine", f"{eng_name} part={eng['part']}"
    assert eng["reclaimable"] is True and eng["protected"] is False
    assert 40 * 1024 <= eng["bytes"] <= 80 * 1024, f"Symlink double-counting detected for {eng_name}: {eng['bytes']} bytes"
    assert "deduplicated via shared base" in eng["reason"]

# 4. Prefixes & auth/save-bearing state stay strictly separated in category="prefixes", part="prefix"
for pfx_name in (
    "prefix-mw19-crossarch", "prefix-bo6-crossarch", "prefix-coldwar-crossarch",
    "cod3/native", "cod3/engine-mc0", "cod3/mc0", "cod3/savestates", "cod3/controls.conf", "cod3/memcards",
    "t9mod", "cache/bo6-depotdownloader",
):
    pfx = items[pfx_name]
    assert pfx["category"] == "prefixes", f"{pfx_name} category={pfx['category']}"
    assert pfx["part"] == "prefix", f"{pfx_name} part={pfx['part']}"
    assert pfx["is_orphan"] is False, f"{pfx_name} must not be orphan"

# 5. Safe-to-recreate caches/bundles classified as part="engine", COD3 MetalGS PSO cache as part="shaders"
for safe_eng in ("cod3/PCSX2.app", "cache/t9mod"):
    it = items[safe_eng]
    assert it["category"] == "engines" and it["part"] == "engine", f"{safe_eng}: {it}"

cod3_mc = items["cod3/metal-cache"]
assert cod3_mc["category"] == "shaders" and cod3_mc["part"] == "shaders" and cod3_mc["shader_engine"] == "metalgs"

# 6. Per-game metrics match exact split
assert games["mw19"]["engine_bytes"] == items["cache/mw19-crossarch-engine"]["bytes"]
assert games["mw19"]["prefix_bytes"] == items["prefix-mw19-crossarch"]["bytes"]
assert games["mw19"]["parts"]["engine"]["entry_count"] == 1
assert games["mw19"]["parts"]["prefix"]["entry_count"] == 1
assert rep["summary"]["engines_bytes"] == cats["engines"]["bytes"]
assert rep["summary"]["prefixes_bytes"] == cats["prefixes"]["bytes"]
PY

# Verify human-readable scan output clearly separates engine and prefix
t12_human=$(run_t12 --scan)
printf '%s\n' "$t12_human" | grep -Fq "Per-game engines:" || fail "Human scan missing Per-game engines line"
printf '%s\n' "$t12_human" | grep -Fq "Wine prefixes:" || fail "Human scan missing Wine prefixes line"
printf '%s\n' "$t12_human" | grep -Fq "engine " || fail "Human scan per-game line missing engine"

# 12a. --scope orphans removes orphan caches & .old engine staging, NEVER touches cache/crossarch-base or active engines/prefixes
run_t12 --clean --scope orphans --json >/dev/null
assert_gone "$t12_cache/io.siliconium.lab.TEST.mw19"
assert_gone "$t12_sil/cache/mw19-crossarch-engine.old"
assert_exists "$base_dir/lib/wine/aarch64-windows/shell32.dll"
assert_exists "$t12_sil/cache/crossarch-base/.${base_key}.lock"
assert_exists "$t12_sil/cache/crossarch-base/crossarch-base-${base_key}.tmp.abc123/partial.bin"
assert_exists "$t12_sil/cache/crossarch-base.lock"
assert_exists "$t12_sil/cache/mw19-crossarch-engine/bin/wine"
assert_exists "$t12_sil/prefix-mw19-crossarch/drive_c/users/crossover/save.dat"

# 12b. --parts engine removes ONLY mw19 engine, leaves prefix-mw19-crossarch & read-only cache/crossarch-base untouched!
run_t12 --clean --scope game-parts --game mw19 --parts engine --json >/dev/null
assert_gone "$t12_sil/cache/mw19-crossarch-engine"
assert_exists "$t12_sil/prefix-mw19-crossarch/drive_c/users/crossover/save.dat"
assert_exists "$base_dir/lib/GStreamer.framework/GStreamer"
assert_exists "$base_dir/lib/wine/aarch64-windows/shell32.dll"
# Verify read-only mode on shared base file was NEVER altered during symlinked engine deletion!
/usr/bin/python3 - "$base_dir/lib/wine/aarch64-windows/shell32.dll" <<'PY'
import os, stat, sys
mode = stat.S_IMODE(os.lstat(sys.argv[1]).st_mode)
assert mode == 0o444, f"Shared crossarch-base file mode mutated: {oct(mode)}"
PY

# 12c. --parts prefix removes ONLY bo6 prefix/auth state, leaves bo6 engine & cache/crossarch-base untouched!
# First verify --scope engines (with --game coldwar) leaves bo6-depotdownloader untouched, then test bo6 prefix vs engine
make_blob "$t12_sil/cache/bo7-depotdownloader/xdg-data/DepotDownloader/config.vdf" 40
run_t12 --clean --scope game-parts --game bo6 --parts prefix --json >/dev/null
assert_gone "$t12_sil/prefix-bo6-crossarch"
assert_gone "$t12_sil/cache/bo6-depotdownloader"
assert_exists "$t12_sil/cache/bo6-crossarch-engine/bin/wine"
assert_exists "$base_dir/lib/GStreamer.framework/GStreamer"

# Recreate bo6-depotdownloader to explicitly verify --scope engines NEVER wipes saved Steam QR tokens!
make_blob "$t12_sil/cache/bo6-depotdownloader/xdg-data/DepotDownloader/config.vdf" 40

# 12d. --scope engines (global) removes remaining per-game engines, leaves ALL prefixes, QR auth tokens, COD3 saves & cache/crossarch-base untouched!
run_t12 --clean --scope engines --json >/dev/null
assert_gone "$t12_sil/cache/bo6-crossarch-engine"
assert_gone "$t12_sil/cache/coldwar-crossarch-engine"
assert_gone "$t12_sil/cache/t9mod"
assert_gone "$t12_sil/cod3/PCSX2.app"
assert_exists "$t12_sil/cache/bo6-depotdownloader/xdg-data/DepotDownloader/config.vdf"
assert_exists "$t12_sil/cache/bo7-depotdownloader/xdg-data/DepotDownloader/config.vdf"
assert_exists "$t12_sil/prefix-coldwar-crossarch/system.reg"
assert_exists "$t12_sil/t9mod/.injected_originals.json"
assert_exists "$t12_sil/cod3/native/SLUS-21426/campaign.ps2"
assert_exists "$t12_sil/cod3/engine-mc0/SLUS-21426_5E843024/BASLUS-21426/save.dat"
assert_exists "$t12_sil/cod3/mc0/BASLUS-21426/save.dat"
assert_exists "$t12_sil/cod3/savestates/slot_01.sstate"
assert_exists "$t12_sil/cod3/controls.conf"
assert_exists "$t12_sil/cod3/memcards/Mcd001.ps2"
assert_exists "$t12_sil/cod3/metal-cache/SLUS-21426_5E843024/pipelines.metallib"
assert_exists "$base_dir/lib/GStreamer.framework/GStreamer"
assert_exists "$base_dir/lib/wine/aarch64-windows/shell32.dll"

# 12d2. --parts shaders on cod3 cleans cod3/metal-cache while preserving cod3/savestates, cod3/controls.conf & memory cards!
run_t12 --clean --scope game-parts --game cod3 --parts shaders --json >/dev/null
assert_gone "$t12_sil/cod3/metal-cache"
assert_exists "$t12_sil/cod3/engine-mc0/SLUS-21426_5E843024/BASLUS-21426/save.dat"
assert_exists "$t12_sil/cod3/mc0/BASLUS-21426/save.dat"
assert_exists "$t12_sil/cod3/savestates/slot_01.sstate"
assert_exists "$t12_sil/cod3/controls.conf"
assert_exists "$t12_sil/cod3/memcards/Mcd001.ps2"
assert_exists "$t12_sil/cod3/native/SLUS-21426/campaign.ps2"

# 12d3. Explicit --parts prefix on cod3 removes savestates & controls.conf cleanly without touching crossarch-base
run_t12 --clean --scope game-parts --game cod3 --parts prefix --json >/dev/null
assert_gone "$t12_sil/cod3/savestates"
assert_gone "$t12_sil/cod3/controls.conf"
assert_gone "$t12_sil/cod3/mc0"
assert_gone "$t12_sil/cod3/engine-mc0"
assert_exists "$base_dir/lib/GStreamer.framework/GStreamer"

# 12e. --scope full on coldwar & --auto --force STILL preserve cache/crossarch-base!
run_t12 --clean --scope full --game coldwar --json >/dev/null
assert_gone "$t12_sil/prefix-coldwar-crossarch"
assert_gone "$t12_sil/t9mod"
run_t12 --clean --auto --force --json >/dev/null
assert_exists "$base_dir/lib/GStreamer.framework/GStreamer"
assert_exists "$base_dir/lib/wine/aarch64-windows/shell32.dll"

# 12f. Trusted wineserver path helper + SiliconiumCOD3 active-game detection unit checks
make_symlinked_ca_engine "$t12_sil/cache/mw19-crossarch-engine"
outside_ws="$tmp/t12-outside-wineserver"
printf '#!/bin/sh\nexit 0\n' > "$outside_ws"
chmod 755 "$outside_ws"
ln -s "$outside_ws" "$t12_sil/cache/mw19-crossarch-engine/bin/evil-wineserver"
/usr/bin/python3 -IB - "$kit/tools/storage-cleanup.py" "$t12_sil" "$t12_sil/cache/mw19-crossarch-engine/bin/wineserver" "$t12_sil/cache/mw19-crossarch-engine/bin/evil-wineserver" <<'PY'
import importlib.util, os, subprocess, sys
spec = importlib.util.spec_from_file_location("sc", sys.argv[1])
sc = importlib.util.module_from_spec(spec)
sys.modules["sc"] = sc
spec.loader.exec_module(sc)
assert sc._is_trusted_wineserver_path(sys.argv[2], sys.argv[3]) is True
assert sc._is_trusted_wineserver_path(sys.argv[2], sys.argv[4]) is False

# Verify bundled Contents/Helpers/SiliconiumCOD3 triggers active-game guard
uid = os.getuid()
fake_ps = f"{uid} 99999 /Applications/Siliconium.app/Contents/Helpers/SiliconiumCOD3 --iso /tmp/cod3.iso\n"
orig_run = subprocess.run
class _FakeRes:
    returncode = 0
    stdout = fake_ps
def _fake_run(*args, **kwargs):
    return _FakeRes()
subprocess.run = _fake_run
try:
    os.environ.pop("SIL_TEST_MODE", None)
    os.environ.pop("SIL_STORAGE_TEST_ACTIVE_GAMES", None)
    active = sc.detect_active_games(sys.argv[2])
    assert active == ["Call of Duty 3"], f"Expected ['Call of Duty 3'], got {active}"
finally:
    subprocess.run = orig_run
PY

# Restore writable permissions so EXIT trap cleans tmp cleanly
chmod 755 "$base_dir/lib/wine/aarch64-windows"
chmod 644 "$base_dir/lib/wine/aarch64-windows/shell32.dll"
ok "Engine vs Prefix separation, symlinked CrossArch base non-double-counting, and crossarch-base protection pass"

echo "==> 13. IW6X (Ghosts) & S1X Client (Advanced Warfare) classification, active-game guard, and shared CB Launcher cache"
t13_home="$tmp/t13-user"
t13_sil="$t13_home/Library/Application Support/Siliconium"
t13_cache="$tmp/t13-darwin-C"
t13_temp="$tmp/t13-darwin-T"
t13_games="$tmp/t13-games"
mkdir -p "$t13_home/.Trash" "$t13_sil/cache" "$t13_sil/logs" "$t13_cache" "$t13_temp" \
         "$t13_games/Ghosts" "$t13_games/AW"
: > "$t13_games/Ghosts/iw6mp64_ship.exe"
: > "$t13_games/AW/s1_mp64_ship.exe"
cat > "$t13_sil/settings.conf" <<EOF
IW6X_DIR=$t13_games/Ghosts
IW6X_TUNE=1
S1X_DIR=$t13_games/AW
S1X_DXMT_FIX=1
EOF
make_blob "$t13_cache/dxmt/iw6x.exe/shaders_320.db" 40
make_blob "$t13_cache/dxmt/s1x.exe/airconv-aw5/shaders_320.db" 48
make_blob "$t13_cache/dxmt/cb-launcher.exe/shaders_320.db" 32
make_blob "$t13_sil/logs/iw6x.log" 16
make_blob "$t13_sil/logs/s1x.log" 16

run_t13() {
  env HOME="$t13_home" SIL_HOME="$t13_sil" \
      SIL_DARWIN_CACHE_DIR="$t13_cache" SIL_DARWIN_TEMP_DIR="$t13_temp" \
      SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" \
      SIL_STORAGE_TEST_ACTIVE_GAMES="${TEST_ACTIVE_GAMES:-none}" \
      bash "$kit/storage-cleanup.sh" "$@"
}

t13_scan=$(run_t13 --scan --json)
/usr/bin/python3 - "$t13_scan" "$kit/tools/storage-cleanup.py" <<'PY'
import importlib.util, json, sys
rep = json.loads(sys.argv[1])
spec = importlib.util.spec_from_file_location("sc", sys.argv[2])
sc = importlib.util.module_from_spec(spec)
sys.modules["sc"] = sc
spec.loader.exec_module(sc)

assert sc.canonical_game_id("iw6x") == "ghosts"
assert sc.canonical_game_id("s1x") == "aw"
assert sc.ACTIVE_GAME_EXE_RE.search("C:\\ghosts\\iw6x.exe -multiplayer")
assert sc.ACTIVE_GAME_EXE_RE.search("C:\\aw\\s1x.exe -zombies")

games = {g["id"]: g for g in rep["games"]}
items = {i["name"]: i for i in rep["items"]}
assert games["ghosts"]["configured"] is True
assert games["aw"]["configured"] is True
assert items["dxmt/iw6x.exe"]["game_id"] == "ghosts"
assert items["dxmt/iw6x.exe"]["is_orphan"] is False
assert items["dxmt/s1x.exe"]["game_id"] == "aw"
assert items["dxmt/s1x.exe"]["is_orphan"] is False
# Shared CB Launcher cache stays non-orphan when Ghosts/AW are configured without IW7-Mod
assert items["dxmt/cb-launcher.exe"]["game_id"] is None
assert items["dxmt/cb-launcher.exe"]["is_orphan"] is False
assert items["logs/iw6x.log"]["game_id"] == "ghosts"
assert items["logs/s1x.log"]["game_id"] == "aw"
PY

# Active-game guard blocks clean when iw6x.exe or s1x.exe is running
for active_exe in iw6x.exe s1x.exe; do
  set +e
  t13_blk=$(TEST_ACTIVE_GAMES="$active_exe" run_t13 --clean --scope shaders --json)
  t13_rc=$?
  set -e
  [ "$t13_rc" -eq 2 ] || fail "Expected exit 2 when $active_exe is running, got $t13_rc"
  /usr/bin/python3 - "$t13_blk" "$active_exe" <<'PY'
import json, sys
res = json.loads(sys.argv[1])
assert res["blocked"] is True and sys.argv[2] in res["active_games"]
PY
done

# Per-game --from-uninstall alias sweeps remove only the target client's DXMT cache
run_t13 --clean --scope shaders --game iw6x --from-uninstall --json >/dev/null
assert_gone "$t13_cache/dxmt/iw6x.exe"
assert_exists "$t13_cache/dxmt/s1x.exe/airconv-aw5/shaders_320.db"
assert_exists "$t13_cache/dxmt/cb-launcher.exe/shaders_320.db"
assert_exists "$t13_games/Ghosts/iw6mp64_ship.exe"

run_t13 --clean --scope shaders --game s1x --from-uninstall --json >/dev/null
assert_gone "$t13_cache/dxmt/s1x.exe"
assert_exists "$t13_cache/dxmt/cb-launcher.exe/shaders_320.db"
assert_exists "$t13_games/AW/s1_mp64_ship.exe"
ok "IW6X/S1X canonical aliases, DXMT caches, shared CB Launcher cache, logs, and active-game guard pass"

echo "==> 14. IW8-Mod title update and IW8x classification, prefix configured detection & active-game guard"
t14_home="$tmp/t14-user"
t14_sil="$t14_home/Library/Application Support/Siliconium"
t14_cache="$tmp/t14-darwin-C"
t14_temp="$tmp/t14-darwin-T"
mkdir -p "$t14_home/.Trash" "$t14_sil/cache" "$t14_sil/logs" "$t14_cache" "$t14_temp"
make_blob "$t14_sil/prefix-iw8x-crossarch/drive_c/Program Files/IW8x/IW8x.exe" 32
make_blob "$t14_sil/cache/iw8x-crossarch-engine/bin/wine" 48
make_blob "$t14_sil/cache/iw8x-crossarch/gstreamer-registry.bin" 16
make_blob "$t14_sil/logs/iw8x.log" 16
make_blob "$t14_sil/logs/iw8x-install.log" 16
make_blob "$t14_cache/io.siliconium.iw8x.crossarch.mtl0.os26C62/functions.data" 64
make_blob "$t14_cache/d3dm/game_dx12_ship_replay.exe/shaders.cache/bin" 32

t14_scan=$(env HOME="$t14_home" SIL_HOME="$t14_sil" SIL_DARWIN_CACHE_DIR="$t14_cache" SIL_DARWIN_TEMP_DIR="$t14_temp" \
  SIL_TEST_MODE=1 SIL_STORAGE_TEST_OS_BUILD="26C62" SIL_STORAGE_TEST_ACTIVE_GAMES="none" \
  bash "$kit/storage-cleanup.sh" --scan --json)

/usr/bin/python3 - "$t14_scan" "$kit/tools/storage-cleanup.py" <<'PY'
import importlib.util, json, sys
rep = json.loads(sys.argv[1])
spec = importlib.util.spec_from_file_location("sc", sys.argv[2])
sc = importlib.util.module_from_spec(spec)
sys.modules["sc"] = sc
spec.loader.exec_module(sc)

assert sc.GAME_BY_ID["iw8mod"].title == "Modern Warfare (2019) (IW8-Mod)"
assert sc.GAME_BY_ID["iw8x"].title == "Modern Warfare (2019) (IW8x)"
for exe in ("iw8-mod.exe", "IW8x.exe", "game_dx12_ship_replay.exe"):
    assert sc.ACTIVE_GAME_EXE_RE.search(f"C:\\game\\{exe}")

games = {g["id"]: g for g in rep["games"]}
items = {i["name"]: i for i in rep["items"]}
assert games["iw8x"]["configured"] is True
assert games["iw8x"]["title"] == "Modern Warfare (2019) (IW8x)"
assert items["prefix-iw8x-crossarch"]["game_id"] == "iw8x"
assert items["cache/iw8x-crossarch-engine"]["game_id"] == "iw8x"
assert items["io.siliconium.iw8x.crossarch.mtl0.os26C62"]["game_id"] == "iw8x"
assert items["io.siliconium.iw8x.crossarch.mtl0.os26C62"]["is_orphan"] is False
assert items["d3dm/game_dx12_ship_replay.exe"]["game_id"] == "iw8x"
assert items["logs/iw8x.log"]["game_id"] == "iw8x"
assert items["logs/iw8x-install.log"]["game_id"] == "iw8x"
PY
ok "IW8-Mod title update and IW8x classification, configured detection, and active-game guard pass"

echo "ALL $pass_count STORAGE CLEANUP TESTS PASSED"
