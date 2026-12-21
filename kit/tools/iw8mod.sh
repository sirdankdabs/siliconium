# Siliconium: Call of Duty: Modern Warfare (2019) Warzone via IW8-Mod, sourced
# by launch.sh.
#
# Primary lanes (when Apple GPTK 4 is imported and IW8MOD_GPTK4 != 0):
# - Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4
#   with Metal 3 on Verdansk 1.44 and Metal 4 on 1.64 / 1.67
#   (experimental on macOS 27+ with CrossArchitecture.framework and
#   IW8MOD_ENGINE=crossarch). Runs in strictly
#   isolated prefix-iw8-crossarch + cache/iw8-crossarch-engine +
#   cache/iw8-crossarch + logs/iw8-gptk4 (*-crossarch-*.log), with dynamic brynhildr.sys
#   kernel hosting (winedevice-ec.exe + ntoskrnl.exe + ci.dll), MetalFX
#   Temporal, verified LLVM/AIR shader flags, isolated Metal shader cache
#   (DIRHELPER_USER_DIR_SUFFIX), hardware-adaptive WINE_METAL_MAX_DRAWABLES,
#   native D3DMetal fragment-NaN flush (gotg.exe profile when FLUSH_FRAG_NAN=1),
#   SymCrypt NIST ECC bcrypt.dll, macOS Game Mode, and M1-M6+ scaling.
# - Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (default on macOS 15+,
#   Metal 4 on macOS 27+) in prefix-iw8 + cache/iw8-gptk4-engine with
#   libmw19-rosetta-nop-x86_64.dylib (HINT_NOP, Bink2, FlushFragNan, CompileHull),
#   brynhildr.sys hosting, bcrypt.dll, LLVM/AIR flags, isolated Metal cache,
#   and macOS Game Mode.
#
# Secondary lane for driverless builds like 1.44 (IW8MOD_GPTK4=0,
# IW8MOD_ENGINE=fex, or GPTK 4 not imported):
# - Downloads MetalSharp-Wine 14.0 (arm64, SHA-256 verified) on demand into
#   $home/cache/iw8-fex-engine/MetalSharp-Wine.app (never bundled in Siliconium.app).
# - Runs wine-linuxhost (voile-lkd + FEX x86-64 + Linux Wine + Mullion DX12)
#   in its own isolated prefix ($home/prefix-iw8-fex) and cache
#   ($home/cache/iw8-fex-engine/linuxhost), with:
#   - LINUXHOST_FEX_SMC=mtrack
#   - LINUXHOST_FEX_CONFIG:
#     * With local patched fexdarwin-run (fex-iw8-perf.patch + voile-lkd-iw8-perf.patch):
#       MULTIBLOCK=1 + persistent DISKCACHE=1/DISKCACHEANONCACHING=1 scoped to
#       ModernWarfare (FEXDARWIN_DISKCACHE_MATCH=ModernWarfare), Arxan CodeValidation
#       multiblock & sustained false-sharing promotion, PTRACE_DETACH SIGSTOP race fix,
#       and low-contention TTAS+futex /dev/ntsync locking.
#     * On stock fexdarwin-run (or IW8MOD_FEXDARWIN_PATCHED=0 rollback):
#       MULTIBLOCK=0 VECTORTSOENABLED=0 MEMCPYSETTSOENABLED=0 X87REDUCEDPRECISION=1
#       (avoids stock FEX CodeValidation lookup-miss livelock during Arxan unpack).
#   - MULLION_PIPELINE_REPLAY=0 + d3d12.ignoreFailedPipelines = True +
#     hardware-adaptive dxgi.maxDeviceMemory (caps DedicatedVideoMemory + Budget
#     so MW19 fits in unified RAM with zero swap) + dedicated persistent
#     MULLION_SHADER_CACHE_PATH + Metal 4 GPU fence waits, pass overlap,
#     predicate hoisting, and root-constant pipeline specialization
#   - kit/payload/steam/iw8-fex-dwmapi.dll (patches Neptune's broken
#     ID3D10Blob::GetBufferPointer via GetCachedBlob -> 16-byte sentinel, strips
#     that sentinel from Create{Graphics,Compute}PipelineState so Mullion's
#     CheckCachedPipeline stops returning DRIVER_VERSION_MISMATCH and MW19 stops
#     re-preloading shaders every launch, intercepts Nt{Get,Set}ContextThread
#     CONTEXT_DEBUG_REGISTERS to avoid wineserver PTRACE_ATTACH stops, auto-dismisses
#     startup optimal/safe prompts with No, and hides the auxiliary iw8-mod console)
#   - Optional local patched libmullion-native.dylib (mullion-iw8-perf.patch:
#     O(1) ICB pool, ExecuteIndirect indexed fast path, pure-C MullionPtrSet &
#     batched Metal 4 residency updates) and wsd (voile-wsd-iw8-input.patch:
#     direct IOHIDManager relative mouse + 250 Hz lossless coalescing + optional
#     MetalFX Spatial upscaling)
#
# Fallback lane for driverless builds without GPTK 4 (IW8MOD_FEX=0
# or IW8MOD_ENGINE=legacy):
# - Runs in prefix-iw8 + cache/iw8-engine on Rosetta 2 + CrossOver D3DMetal
#   with iw8-dwmapi.dll / iw8-hid.dll VEH shims (100% preserved).
#
# Launch arguments are read from the folder's _StartGame.bat (falling back to
# the standard IW8-Mod Warzone token if no .bat is present). Only a stale
# four-byte lock may be removed from the player's game folder.
. "$kit/tools/iw8-profile.sh"
[ -f "$kit/tools/dx12-common.sh" ] && . "$kit/tools/dx12-common.sh"
[ -f "$kit/tools/dx12-display.sh" ] && . "$kit/tools/dx12-display.sh"
[ -f "$kit/tools/crossarch-engine.sh" ] && . "$kit/tools/crossarch-engine.sh"

iw8_engine="$home/cache/iw8-engine"
iw8_gptk4_dir="$home/cache/gptk4"
iw8_gptk4_fw="$iw8_gptk4_dir/D3DMetal.framework"
iw8_gptk4_ca_fw="$iw8_gptk4_dir/CrossArchitecture.framework"
iw8_gptk4_engine="$home/cache/iw8-gptk4-engine"
iw8_gptk4_cache="$home/cache/iw8-gptk4"
iw8_gptk4_logs="$home/logs/iw8-gptk4"
iw8_ca_engine="$home/cache/iw8-crossarch-engine"
iw8_ca_cache="$home/cache/iw8-crossarch"
iw8_ca_logs="$home/logs/iw8-gptk4"
iw8_ca_wine_url="https://github.com/callumgare/wine-mac-builds/releases/download/wine-macfixes-11.23-build8-macos-arm64/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
iw8_ca_wine_sha256="8c201d6b3f7967790c528579186efd4633e526f759dd956a9ab04cc3514352f9"
iw8_ca_overlay="$kit/payload/bo7/crossarch-overlay.tar.xz"
iw8_fex_dir="$home/cache/iw8-fex-engine"
iw8_fex_app="$iw8_fex_dir/MetalSharp-Wine.app"
iw8_fex_bin="$iw8_fex_app/Contents/MacOS/wine-linuxhost"
iw8_fex_cache="$iw8_fex_dir/linuxhost"
iw8_fex_logs="$home/logs/iw8-linuxhost"
iw8_fex_url="https://github.com/MetalSharp/MetalSharp-Wine/releases/download/v14.0/MetalSharp-Wine-14.0-arm64.zip"
iw8_fex_sha256="fd0cb70671c6f7897ff1861bb981712b7521b7d6b13d95900d686404d95b2da9"
iw8_patches_ver="1.5.0"
iw8_patches_url="https://github.com/sirdankdabs/siliconium/releases/download/v1.5.0/siliconium-iw8-fex-patches-1.5.0.tar.xz"
iw8_patches_sha256="ebaa4b2ab4be4ccc9d0b30900c50251d3018aa075c1076e145bb369799b7418f"
iw8_fexdarwin_sha256="54c8e16b80e9053bea24289e8f525d84203dd0583ac51cb3e56bab83063a27f5"
iw8_mullion_sha256="11f0b395af69db6bf7561331ac3c0cc8c33bb9a4f0b3107abf8f32ff269164f2"
iw8_wsd_sha256="b6a247b32efc31099ab826b16e61c56feea3c499d1aeb36728fe2a9b74e9cef6"
iw8_dir=
iw8_exe_name="ModernWarfare.exe"
iw8_bat=
iw8_args=()
iw8_gptk=
iw8_driver_path=
iw8_error=
iw8_build_family=unknown
iw8_build_version=
iw8_manifest_state=missing
iw8_build_key=
iw8_build_config_ok=0
iw8_discord_state=absent

sil_iw8_macos_major() {
  sil_ca_macos_major
}

sil_iw8_macos_version() {
  sil_ca_macos_version IW8MOD_MACOS_VERSION
}

sil_iw8_macos_is_at_least_27_3() {
  sil_ca_macos_is_27_3_plus "$(sil_iw8_macos_version)"
}

sil_iw8_os_build() {
  sil_dx12_os_build IW8MOD_OS_BUILD
}

sil_iw8_gptk4_bin() {
  if declare -F sil_ca_gptk4_bin >/dev/null 2>&1; then
    sil_ca_gptk4_bin "$iw8_gptk4_fw"
  elif [ -f "$iw8_gptk4_fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$iw8_gptk4_fw/Versions/A/D3DMetal"
  elif [ -f "$iw8_gptk4_fw/D3DMetal" ]; then
    printf '%s\n' "$iw8_gptk4_fw/D3DMetal"
  fi
}

sil_iw8_gptk4_version() {
  sil_ca_gptk4_version "$iw8_gptk4_dir" "D3DMetal-4"
}

sil_iw8_gptk4_compare_4_0b4() {   # <version> -> older|exact|newer|unknown
  sil_ca_gptk4_compare_4_0b4 "${1:-}"
}

sil_iw8_warn_gptk4_compat() {   # <gptk4_ver> <log_file> [abi_checked] [ca_abi]
  local ver=$1 log_file=$2 abi_checked=${3:-0} ca_abi=${4:-} cmp_res
  cmp_res=$(sil_iw8_gptk4_compare_4_0b4 "$ver")
  if [ "$cmp_res" = "older" ] && sil_iw8_macos_is_at_least_27_3; then
    printf '%s WARNING: Imported GPTK 4 (%s) is older than D3DMetal-4.0b4 on macOS %s; re-import Apple GPTK 4.0b4+ to avoid macOS 27.3+ shader/CrossArch regressions.\n' \
      "$(date +%FT%T)" "$ver" "$(sil_iw8_macos_version)" >> "$log_file"
  fi
  if [ "$abi_checked" = 1 ] && [ -z "$ca_abi" ]; then
    case "$cmp_res" in
      newer|older)
        printf '%s WARNING: ARM64EC ABI gate fell back to standard (GPTK 4=%s, expected D3DMetal-4.0b4); private CrossArchitecture hooks are disabled.\n' \
          "$(date +%FT%T)" "${ver:-unknown}" >> "$log_file"
        ;;
    esac
  fi
}

sil_iw8_has_gptk4_rosetta() {
  [ -n "$(sil_iw8_gptk4_bin)" ] &&
    [ -f "$iw8_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$iw8_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$kit/payload/bo7/native-wine/x86_64-unix/ntdll.so" ]
}

sil_iw8_has_gptk4_crossarch() {
  sil_ca_has_gptk4_crossarch "$iw8_gptk4_dir" "$iw8_ca_overlay" "$(sil_iw8_macos_major).0" 0
}

sil_iw8_has_gptk4() {
  case "${IW8MOD_ENGINE:-auto}" in
    crossarch|arm64) sil_iw8_has_gptk4_crossarch && return 0 ;;
    auto)
      if [ "${iw8_profile_version:-}" = 1.38.3 ] && sil_iw8_has_gptk4_crossarch; then
        return 0
      fi
      ;;
  esac
  sil_iw8_has_gptk4_rosetta
}

sil_iw8_resolve_engine() {
  local req="${IW8MOD_ENGINE:-auto}"
  case "$req" in
    crossarch|arm64)
      if sil_iw8_has_gptk4_crossarch; then printf 'crossarch\n'; else printf 'rosetta\n'; fi
      ;;
    rosetta|native)
      printf 'rosetta\n'
      ;;
    auto|*)
      if [ "${iw8_profile_version:-}" = 1.38.3 ] && sil_iw8_has_gptk4_crossarch; then
        printf 'crossarch\n'
      else
        # Keep existing 1.44 / 1.64 / 1.67 profiles on Rosetta under Automatic.
        # The tested Verdansk ARM64EC fixes depend on one exact game build and translator revision.
        printf 'rosetta\n'
      fi
      ;;
  esac
}

sil_iw8_use_gptk4() {
  [ "${IW8MOD_GPTK4:-1}" != 0 ] &&
    [ "${IW8MOD_ENGINE:-auto}" != fex ] &&
    [ "${IW8MOD_ENGINE:-auto}" != legacy ] &&
    sil_iw8_has_gptk4
}

sil_iw8_use_fex() {
  ! sil_iw8_use_gptk4 && [ "${IW8MOD_FEX:-1}" != 0 ] && [ "${IW8MOD_ENGINE:-fex}" != rosetta ] && [ "${IW8MOD_ENGINE:-fex}" != legacy ]
}

sil_iw8_find_file_ci() {   # <dir> <filename> -> prints matching path (fast even with 50k+ .ff files)
  if declare -F sil_dx12_find_file_ci >/dev/null 2>&1; then
    sil_dx12_find_file_ci "$1" "$2"
    return $?
  fi
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  if [ -f "$d/$want" ]; then
    printf '%s\n' "$d/$want"
    return 0
  fi
  found=$(/usr/bin/find "$d" -maxdepth 1 -type f -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

sil_iw8_find_gptk() {
  local cand
  for cand in \
    "${IW8MOD_GPTK_DIR:-}" \
    "$iw8_gptk4_dir" \
    "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/lib64/apple_gptk" \
    "$HOME/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/lib64/apple_gptk"
  do
    [ -n "$cand" ] || continue
    if [ -f "$cand/external/libd3dshared.dylib" ] && [ -f "$cand/wine/x86_64-windows/d3d12.dll" ]; then
      iw8_gptk=$cand
      return 0
    fi
  done
  iw8_gptk=
  return 1
}

# Dynamically detect the Ricochet kernel driver service name from the game
# folder (bootstrap.data.bin, start_game_.py, !start_cod.bat, or
# installscript_*.vdf) so MW 1.64 (atvi-brynhildr), Steam 1.67
# (atvi-brynhildr_steam_iw8), and offline packs all work without hardcoding.
sil_iw8_detect_driver_name() {   # <dir> [driver_filename]
  local d=$1 drv_file=${2:-} name="" f=""
  f=$(sil_iw8_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*' | head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(sil_iw8_find_file_ci "$d" "start_game_.py" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE "s/^[[:space:]]*driver_name[[:space:]]*=[[:space:]]*['\"]([A-Za-z0-9_-]+)['\"].*/\1/p" "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    f=$(sil_iw8_find_file_ci "$d" "!start_cod.bat" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE 's/^[[:space:]]*@?[Ss][Ee][Tt][[:space:]]+"?DRIVERNAME[[:space:]]*=[[:space:]]*"?([A-Za-z0-9_-]+).*/\1/p' "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    for f in "$d"/installscript_*.vdf; do
      [ -f "$f" ] || continue
      name=$(grep -oE 'atvi-(brynhildr|randgrid)[A-Za-z0-9_-]*' "$f" 2>/dev/null | head -1 || true)
      [ -n "$name" ] && break
    done
  fi
  if [ -z "$name" ]; then
    case "$drv_file" in
      [Rr]andgrid.sys) name="atvi-randgrid_sr" ;;
      *)
        if sil_iw8_find_file_ci "$d" "steam_api64.dll" >/dev/null 2>&1; then
          name="atvi-brynhildr_steam_iw8"
        else
          name="atvi-brynhildr"
        fi
        ;;
    esac
  fi
  printf '%s\n' "$name"
}

# Parse _StartGame.bat (or another .bat starting ModernWarfare.exe) for the
# launch arguments IW8-Mod passes to ModernWarfare.exe.
sil_iw8_parse_bat() {   # <dir>
  local d=$1 bat parsed line
  iw8_bat=
  iw8_args=()
  bat=$(sil_iw8_find_file_ci "$d" "_startgame.bat" 2>/dev/null || true)
  if [ -z "$bat" ]; then
    for line in "$d"/*.bat "$d"/*.BAT; do
      [ -f "$line" ] || continue
      if grep -qi 'ModernWarfare\.exe' "$line" 2>/dev/null; then
        bat=$line
        break
      fi
    done
  fi
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    iw8_bat=$bat
    parsed=$(/usr/bin/python3 -I -c 'import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
for line in txt.splitlines():
    s = line.strip()
    if not s or s.lower().startswith(("rem ", "::", "echo ")):
        continue
    m = re.search(r"ModernWarfare\.exe[\"\x27]?\s+(.*)$", s, re.I)
    if m:
        tokens = []
        for tok in m.group(1).split():
            t = tok.strip("\"\x27")
            if not t or t in ("%*", "%1", "%2", "%3") or t.startswith("%"):
                continue
            tokens.append(t)
        if tokens:
            print("\n".join(tokens))
            break' "$bat" 2>/dev/null || true)
    if [ -n "$parsed" ]; then
      while IFS= read -r line; do
        [ -n "$line" ] && iw8_args+=("$line")
      done <<< "$parsed"
    fi
  fi
  if [ "${#iw8_args[@]}" -eq 0 ]; then
    iw8_args=("hdeyguxs3zaumvlgvybm2vyc")
  fi
}

# Mirror IW8Folder.inspectBuild in the app. Read-only discovery supporting both
# dotted .build.info and undotted build.info without ever modifying game files.
# Sets iw8_build_family (138|144|164|167|other|unknown), iw8_build_version,
# iw8_manifest_state (dotted|undotted|conflict|symlink|invalid|missing),
# iw8_build_key, and iw8_build_config_ok.
sil_iw8_detect_build() {
  iw8_build_family=unknown
  iw8_build_version=
  iw8_manifest_state=missing
  iw8_build_key=
  iw8_build_config_ok=0
  local out
  out=$(/usr/bin/python3 -I - "$1" <<'PY'
import os
import stat
import sys

MAX_SIZE = 1048576

def emit(family="unknown", version="", state="missing", key="", cfg_ok="0"):
    print(f"{family}|{version}|{state}|{key}|{cfg_ok}")
    sys.exit(0)

def stat_file(dfd, name):
    try:
        st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    except FileNotFoundError:
        return ("absent", None)
    except OSError:
        return ("error", None)
    if not stat.S_ISREG(st.st_mode):
        return ("nonreg", None)
    if st.st_size > MAX_SIZE:
        return ("oversize", None)
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
        with os.fdopen(fd, "rb") as f:
            data = f.read(MAX_SIZE + 1)
    except OSError:
        return ("error", None)
    if len(data) > MAX_SIZE:
        return ("oversize", None)
    return ("ok", data)

def parse_manifest(data):
    try:
        text = data.decode("utf-8-sig")
    except UnicodeError:
        return None
    rows = [line for line in text.splitlines() if line]
    if not rows:
        return None
    headers = [field.partition("!")[0].strip().lower() for field in rows[0].split("|")]
    if headers.count("active") != 1 or headers.count("version") != 1:
        return None
    active_i = headers.index("active")
    ver_i = headers.index("version")
    key_i = headers.index("build key") if headers.count("build key") == 1 else None
    active_vers = set()
    active_keys = set()
    for row in rows[1:]:
        fields = row.split("|")
        if len(fields) <= active_i or fields[active_i].strip() != "1":
            continue
        if len(fields) <= ver_i:
            return None
        ver = fields[ver_i].strip()
        parts = ver.split(".")
        if len(parts) < 2 or not all(p and p.isascii() and p.isdigit() for p in parts):
            return None
        active_vers.add(ver)
        if key_i is not None and len(fields) > key_i:
            bk = fields[key_i].strip().lower()
            if len(bk) == 32 and all(c in "0123456789abcdef" for c in bk):
                active_keys.add(bk)
    if len(active_vers) != 1:
        return None
    ver = next(iter(active_vers))
    parts = ver.split(".")
    if parts[:2] == ["1", "38"]:
        family = "138"
    elif parts[:2] == ["1", "44"]:
        family = "144"
    elif parts[:2] == ["1", "64"]:
        family = "164"
    elif parts[:2] == ["1", "67"]:
        family = "167"
    else:
        family = "other"
    bk = next(iter(active_keys)) if len(active_keys) == 1 else ""
    return (family, ver, bk)

def check_build_config(root, bk):
    if not bk:
        return "0"
    for data_name in ("Data", "data"):
        cfg = os.path.join(root, data_name, "config", bk[:2], bk[2:4], bk)
        try:
            st = os.stat(cfg, follow_symlinks=False)
            if stat.S_ISREG(st.st_mode):
                return "1"
        except OSError:
            pass
    return "0"

root = sys.argv[1]
try:
    dfd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
except OSError:
    emit()

try:
    dot_st, dot_data = stat_file(dfd, ".build.info")
    undot_st, undot_data = stat_file(dfd, "build.info")
finally:
    os.close(dfd)

if dot_st == "nonreg" or undot_st == "nonreg":
    emit(state="symlink")
if dot_st in ("oversize", "error") or undot_st in ("oversize", "error"):
    emit(state="invalid")
if dot_st == "absent" and undot_st == "absent":
    emit(state="missing")
if dot_st == "ok" and undot_st == "ok":
    if dot_data != undot_data:
        emit(state="conflict")
    parsed = parse_manifest(dot_data)
    if not parsed:
        emit(state="invalid")
    family, ver, bk = parsed
    emit(family, ver, "dotted", bk, check_build_config(root, bk))
if dot_st == "ok":
    parsed = parse_manifest(dot_data)
    if not parsed:
        emit(state="invalid")
    family, ver, bk = parsed
    emit(family, ver, "dotted", bk, check_build_config(root, bk))
parsed = parse_manifest(undot_data)
if not parsed:
    emit(state="invalid")
family, ver, bk = parsed
emit(family, ver, "undotted", bk, check_build_config(root, bk))
PY
  ) || return 1
  IFS='|' read -r iw8_build_family iw8_build_version iw8_manifest_state iw8_build_key iw8_build_config_ok <<< "$out"
  [ -n "$iw8_build_family" ] || iw8_build_family=unknown
  [ -n "$iw8_manifest_state" ] || iw8_manifest_state=missing
  [ -n "$iw8_build_config_ok" ] || iw8_build_config_ok=0
}

# Mirror IW8Folder.isVerdansk in the app. Both versions can have the same
# executable FileVersion. Never infer a build from a folder or an old row.
sil_iw8_is_verdansk() {
  (
    sil_iw8_detect_build "$1" >/dev/null 2>&1 &&
      [ "$iw8_build_family" = 144 ] &&
      [ "$iw8_manifest_state" = dotted ]
  )
}

# Safely copy an undotted build.info to .build.info after user approval.
# Atomic exclusive creation, no symlink following, no overwrite on conflict,
# byte-for-byte verification, and idempotent no-op when already identical.
sil_iw8_repair_build_info() {
  /usr/bin/python3 -I - "$1" <<'PY'
import errno
import os
import stat
import sys

MAX_SIZE = 1048576

def parse_valid(data):
    try:
        text = data.decode("utf-8-sig")
    except UnicodeError:
        return False
    rows = [line for line in text.splitlines() if line]
    if not rows:
        return False
    headers = [field.partition("!")[0].strip().lower() for field in rows[0].split("|")]
    if headers.count("active") != 1 or headers.count("version") != 1:
        return False
    active_i, ver_i = headers.index("active"), headers.index("version")
    vers = set()
    for row in rows[1:]:
        fields = row.split("|")
        if len(fields) <= active_i or fields[active_i].strip() != "1":
            continue
        if len(fields) <= ver_i:
            return False
        ver = fields[ver_i].strip()
        parts = ver.split(".")
        if len(parts) < 2 or not all(p and p.isascii() and p.isdigit() for p in parts):
            return False
        vers.add(ver)
    return len(vers) == 1

def read_reg(dfd, name):
    st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode):
        sys.exit(f"{name} must be a regular file, not a symbolic link.")
    if st.st_size > MAX_SIZE:
        sys.exit(f"{name} is too large to be a valid build manifest.")
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
    with os.fdopen(fd, "rb") as f:
        data = f.read(MAX_SIZE + 1)
    if len(data) > MAX_SIZE:
        sys.exit(f"{name} is too large to be a valid build manifest.")
    return data

try:
    dfd = os.open(sys.argv[1], os.O_RDONLY | os.O_DIRECTORY)
except OSError as exc:
    sys.exit(f"Could not open game folder: {exc.strerror or exc}")

try:
    try:
        src = read_reg(dfd, "build.info")
    except FileNotFoundError:
        sys.exit("build.info was not found in the game folder.")
    if not parse_valid(src):
        sys.exit("build.info is not a valid build manifest.")

    try:
        existing = read_reg(dfd, ".build.info")
    except FileNotFoundError:
        existing = None
    if existing is not None:
        if existing == src:
            sys.exit(0)
        sys.exit("Both .build.info and build.info exist with different contents. Both files were preserved.")

    tmp = f".sil-build-info-{os.getpid()}.tmp"
    try:
        tfd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=dfd)
    except OSError as exc:
        if exc.errno in (errno.EACCES, errno.EROFS, errno.EPERM):
            sys.exit("The game folder is read-only. Make it writable or copy build.info to .build.info manually.")
        sys.exit(f"Could not stage .build.info: {exc.strerror or exc}")

    try:
        with os.fdopen(tfd, "wb") as f:
            f.write(src)
            f.flush()
            os.fsync(f.fileno())
        try:
            os.link(tmp, ".build.info", src_dir_fd=dfd, dst_dir_fd=dfd, follow_symlinks=False)
        except FileExistsError:
            if read_reg(dfd, ".build.info") == src:
                sys.exit(0)
            sys.exit("Both .build.info and build.info exist with different contents. Both files were preserved.")
        except OSError as exc:
            if exc.errno not in (errno.ENOTSUP, errno.EPERM, errno.ENOSYS):
                sys.exit(f"Could not create .build.info: {exc.strerror or exc}")
            # External filesystems (e.g. exFAT) may not support hard links.
            try:
                dfd_out = os.open(".build.info", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=dfd)
            except FileExistsError:
                if read_reg(dfd, ".build.info") == src:
                    sys.exit(0)
                sys.exit("Both .build.info and build.info exist with different contents. Both files were preserved.")
            try:
                with os.fdopen(dfd_out, "wb") as f:
                    f.write(src)
                    f.flush()
                    os.fsync(f.fileno())
            except OSError as wexc:
                try:
                    os.unlink(".build.info", dir_fd=dfd)
                except OSError:
                    pass
                sys.exit(f"Could not write .build.info: {wexc.strerror or wexc}")
    finally:
        try:
            os.unlink(tmp, dir_fd=dfd)
        except OSError:
            pass

    if read_reg(dfd, ".build.info") != src:
        sys.exit("Verification failed: .build.info did not match build.info.")
except OSError as exc:
    sys.exit(f"Could not repair .build.info: {exc.strerror or exc}")
finally:
    os.close(dfd)
PY
}

# Read-only, non-executing inspection of discord_game_sdk.dll.
# Sets iw8_discord_state to: absent | themida | known_good | unknown | invalid.
sil_iw8_inspect_discord_dll() {
  iw8_discord_state=absent
  local out
  out=$(/usr/bin/python3 -I - "$1" <<'PY'
import hashlib
import os
import stat
import struct
import sys

KNOWN_THEMIDA_SHA256 = "11a82098c7e1dc817ebf4992bbf22fbf5a7441fda36124984aeff3e6dd2723f8"
KNOWN_GOOD_SHA256 = "527768710ddb0953fce5eb1700c2566b6451135d76f1d0610b63907cd5ba94c5"

root = sys.argv[1]
try:
    dfd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
except OSError:
    print("absent")
    sys.exit(0)

try:
    matches = [item for item in os.listdir(dfd) if item.lower() == "discord_game_sdk.dll"]
    if not matches:
        print("absent")
        sys.exit(0)
    if len(matches) > 1:
        print("invalid")
        sys.exit(0)
    name = matches[0]
    st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
    if not stat.S_ISREG(st.st_mode) or st.st_size < 0x100:
        print("invalid")
        sys.exit(0)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW, dir_fd=dfd)
    h = hashlib.sha256()
    head = b""
    with os.fdopen(fd, "rb") as f:
        while True:
            chunk = f.read(1048576)
            if not chunk:
                break
            if len(head) < 4096:
                head += chunk[:4096 - len(head)]
            h.update(chunk)
    digest = h.hexdigest()
    if digest == KNOWN_THEMIDA_SHA256:
        print("themida")
        sys.exit(0)
    if digest == KNOWN_GOOD_SHA256:
        print("known_good")
        sys.exit(0)
    if len(head) < 0x100 or head[:2] != b"MZ":
        print("invalid")
        sys.exit(0)
    pe = struct.unpack_from("<I", head, 0x3C)[0]
    if pe + 24 > len(head) or head[pe:pe + 4] != b"PE\0\0":
        print("invalid")
        sys.exit(0)
    machine, nsec = struct.unpack_from("<HH", head, pe + 4)
    opt_sz = struct.unpack_from("<H", head, pe + 20)[0]
    if machine != 0x8664:
        print("invalid")
        sys.exit(0)
    sec_off = pe + 24 + opt_sz
    for i in range(min(nsec, 32)):
        off = sec_off + i * 40
        if off + 8 > len(head):
            break
        sname = head[off:off + 8].rstrip(b"\0").lower()
        if any(tag in sname for tag in (b"themida", b"winlice", b"oreans")):
            print("themida")
            sys.exit(0)
    print("unknown")
except OSError:
    print("invalid")
finally:
    os.close(dfd)
PY
  ) || out=unknown
  iw8_discord_state="${out:-unknown}"
}

# Share the engine and tuning policy with Caldera. Keep all player data
# and Metal caches private to the selected build across repeated selections.
sil_iw8_paths() {
  local suffix=""
  iw8_cache_id=io.siliconium.iw8mod
  iw8_profile_version=1.64.5
  iw8_fex_data="$iw8_fex_dir"
  case "${1:-}" in
    144)
      suffix=-144
      iw8_cache_id+=.144
      iw8_profile_version=1.44.0
      iw8_fex_data="$iw8_fex_dir/verdansk"
      ;;
    138)
      suffix=-138
      iw8_cache_id+=.138
      iw8_profile_version=1.38.3
      iw8_fex_data="$iw8_fex_dir/138"
      ;;
  esac
  iw8_gptk4_prefix="$home/prefix-iw8$suffix"
  iw8_ca_prefix="$home/prefix-iw8-crossarch$suffix"
  iw8_fex_prefix="$home/prefix-iw8-fex$suffix"
}
sil_iw8_paths

# Refresh only this engine's cache. If Metal has not created the Verdansk
# cache yet, return its ID so cleanup can mark it without deleting new data.
sil_iw8_refresh_cache() {
  local path=$1 mode=${3:-on} part entry marker tail suffix_re
  case "$path" in /*) ;; *) return 0 ;; esac
  while [[ "$path" == */ ]]; do path=${path%/}; done
  [ ! -L "$path" ] && [ -d "$path" ] || return 0
  case "$2" in
    *$'\n'*) return 0 ;;
    "$iw8_cache_id".rosetta.*) tail=${2#"$iw8_cache_id".rosetta.} ;;
    *) return 0 ;;
  esac
  suffix_re='^mtl[0134](\.bc[01]\.nan[01][01])?(\.pi[01])?(\.fnf[01]|\.ov[A-Za-z0-9]+_[0-9a-f]{6})?(\.opt1|(\.air1)?(\.reassoc1)?(\.hoist1)?)?(\.mlc[01])?(\.ldb[01])?(\.os[A-Za-z0-9]+)?$'
  [[ "$tail" =~ $suffix_re ]] || return 0
  case "$mode" in
    on) ;;
    off|mark) [ "$iw8_profile_version" = 1.44.0 ] || return 0 ;;
    *) return 0 ;;
  esac
  for part in "$2" d3dm ModernWarfare.exe shaders.cache; do
    path="$path/$part"
    [ ! -L "$path" ] || return 0
    if [ ! -e "$path" ]; then
      if [ "$mode" = on ] && [ "$iw8_profile_version" = 1.44.0 ]; then
        printf '%s\n' "$2"
      fi
      return 0
    fi
    [ -d "$path" ] || return 0
  done
  marker="$path/.sil-skip-tess-v1"
  [ ! -L "$marker" ] || return 0
  if [ "$mode" = off ]; then
    # Keep the pipelines until tessellation skipping is re-enabled.
    [ -f "$marker" ] && [ ! -s "$marker" ] && rm -f "$marker" 2>/dev/null || true
    return 0
  fi
  [ ! -e "$marker" ] || return 0
  if [ "$mode" = on ]; then
    for entry in "$path"/*; do
      [ ! -L "$entry" ] && [ -d "$entry" ] || continue
      [ ! -L "$entry/pipeline_cache.bin" ] && [ -f "$entry/pipeline_cache.bin" ] || continue
      rm -f "$entry/pipeline_cache.bin" 2>/dev/null || return 0
    done
  fi
  (set -C; : > "$marker") 2>/dev/null || true
}

sil_iw8_link_game() {
  local dest="$1/drive_c/iw8mod"
  [ ! -L "$1" ] && [ ! -L "$1/drive_c" ] &&
    { [ ! -e "$dest" ] || [ -L "$dest" ]; } &&
    ln -sfn "$iw8_dir" "$dest" && [ -L "$dest" ] && [ "$dest" -ef "$iw8_dir" ]
}

# All IW8-Mod launch paths share this step, including shortcuts. Validate
# the folder, manifest, prefix and engine before adding anything to the game folder.
sil_iw8_use() {   # <game folder>
  sil_iw8_select "$1" || return 1
  if [ "$iw8_manifest_state" = undotted ]; then
    if [ "${IW8MOD_REPAIR_BUILD_INFO:-0}" = 1 ]; then
      if ! iw8_error=$(sil_iw8_repair_build_info "$iw8_dir" 2>&1); then
        iw8_error="Could not create .build.info from build.info. $iw8_error"
        return 1
      fi
      sil_iw8_detect_build "$iw8_dir" || true
    elif [ "${IW8MOD_ALLOW_UNDOTTED_BUILD_INFO:-0}" != 1 ]; then
      iw8_error="This folder has build.info without .build.info, which causes DEV ERROR 6036 on startup. Create the .build.info copy in Siliconium (or run: cp -n build.info .build.info) and try again."
      return 1
    fi
  fi
  if ! iw8_error=$(/usr/bin/python3 -I "$kit/tools/iw8-defaults.py" "$iw8_dir" 2>&1); then
    iw8_error="Could not install IW8-Mod defaults. $iw8_error"
    return 1
  fi
}

sil_iw8_select() {
  local src=$1 exe_path=""
  iw8_dir= iw8_error= iw8_driver_path= iw8_exe_name="ModernWarfare.exe"
  iw8_build_family=unknown iw8_build_version= iw8_manifest_state=missing
  iw8_build_key= iw8_build_config_ok=0 iw8_discord_state=absent
  sil_iw8_paths
  exe_path=$(sil_iw8_find_file_ci "$src" "ModernWarfare.exe" 2>/dev/null || true)
  if [ -z "$exe_path" ] || [ ! -f "$exe_path" ]; then
    iw8_error="Choose your Modern Warfare (2019) / Warzone folder containing ModernWarfare.exe."
    return 1
  fi
  sil_iw8_detect_build "$src" || true
  case "$iw8_manifest_state" in
    conflict)
      iw8_error="Both .build.info and build.info exist with different contents. Keep only the matching manifest in your game folder."
      return 1
      ;;
    symlink)
      iw8_error="The build manifest (.build.info or build.info) must be a regular file, not a symbolic link."
      return 1
      ;;
  esac
  case "$iw8_build_family" in
    144) sil_iw8_paths 144 ;;
    138) sil_iw8_paths 138 ;;
  esac
  local pfx
  local prefixes=("$iw8_gptk4_prefix")
  if sil_iw8_use_fex; then
    prefixes=("$iw8_fex_prefix" "$iw8_fex_prefix.linuxhost-home")
  elif sil_iw8_use_gptk4 && [ "$(sil_iw8_resolve_engine)" = crossarch ]; then
    prefixes=("$iw8_ca_prefix")
  fi
  for pfx in "${prefixes[@]}"; do
    if [ -L "$pfx" ] || [ -L "$pfx/drive_c" ]; then
      iw8_error="Cannot use IW8-Mod through a linked Wine prefix. Check ${pfx##*/}."
      return 1
    fi
  done
  iw8_dir=$src
  iw8_exe_name=${exe_path##*/}
  sil_iw8_parse_bat "$iw8_dir"
  sil_iw8_inspect_discord_dll "$iw8_dir"

  # Both 1.64 WZ and 1.67 Steam can report FileVersion 1.0. Select the
  # runtime by actual driver files, not folder names or bootstrap.data.bin
  # alone. Leave the FEX and legacy paths available for driverless builds (1.38 / 1.44).
  iw8_driver_path=$(sil_iw8_find_file_ci "$iw8_dir" "brynhildr.sys" ||
                    sil_iw8_find_file_ci "$iw8_dir" "Randgrid.sys" || true)
  if sil_iw8_use_gptk4; then
    return 0
  fi
  if [ -n "$iw8_driver_path" ]; then
    iw8_error="IW8-Mod 1.64/1.67 with ${iw8_driver_path##*/} requires Apple GPTK 4. Import GPTK 4 and choose the default engine. FEX and legacy D3DMetal only support driverless builds such as 1.38 or 1.44."
    return 1
  fi
  if sil_iw8_use_fex; then
    return 0
  fi
  DISPLAY_MODE=${IW8MOD_DISPLAY_MODE:-1}
  if [ "${IW8MOD_D3DMETAL:-1}" != 0 ]; then
    if ! sil_iw8_find_gptk; then
      iw8_error="Modern Warfare (2019) requires DirectX 12 via Apple D3DMetal when FEX mode is turned off. Import Apple GPTK 4, install CrossOver in /Applications/CrossOver.app, or re-enable Fast startup via FEX + Mullion."
      return 1
    fi
  fi
  return 0
}

# On-demand download and SHA-256 verification of MetalSharp-Wine 14.0 (arm64)
# into $home/cache/iw8-fex-engine, strictly isolated to IW8-Mod.
sil_iw8_fex_ensure_engine() {
  local tmpzip stage got_sha
  if [ -x "$iw8_fex_bin" ]; then
    if xattr -p com.apple.quarantine "$iw8_fex_bin" >/dev/null 2>&1; then
      xattr -dr com.apple.quarantine "$iw8_fex_app" 2>/dev/null || true
    fi
    return 0
  fi
  mkdir -p "$iw8_fex_dir" || return 1
  tmpzip="$iw8_fex_dir/MetalSharp-Wine-14.0-arm64.zip.part"
  stage="$iw8_fex_dir/.stage"
  rm -rf "$tmpzip" "$stage"
  printf '==> %s\n' "Downloading FEX runtime for IW8-Mod (MetalSharp-Wine 14.0)"
  if declare -F sil_curl_progress >/dev/null 2>&1; then
    sil_curl_progress "Downloading FEX runtime for IW8-Mod" 460 "$tmpzip" -fSL --retry 3 "$iw8_fex_url" || {
      rm -f "$tmpzip"
      return 1
    }
  else
    curl -fSL --retry 3 -o "$tmpzip" "$iw8_fex_url" || {
      rm -f "$tmpzip"
      return 1
    }
  fi
  printf '==> %s\n' "Verifying FEX runtime download (SHA-256)"
  got_sha=$(/usr/bin/shasum -a 256 "$tmpzip" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$iw8_fex_sha256" ]; then
    rm -f "$tmpzip"
    die "MetalSharp-Wine 14.0 download failed SHA-256 verification (got ${got_sha:-none})."
  fi
  printf '==> %s\n' "Extracting FEX runtime for IW8-Mod"
  mkdir -p "$stage" || { rm -f "$tmpzip"; return 1; }
  if ! /usr/bin/ditto -x -k "$tmpzip" "$stage"; then
    rm -rf "$tmpzip" "$stage"
    return 1
  fi
  rm -f "$tmpzip"
  if [ ! -x "$stage/MetalSharp-Wine.app/Contents/MacOS/wine-linuxhost" ]; then
    rm -rf "$stage"
    die "Downloaded MetalSharp-Wine archive did not contain wine-linuxhost."
  fi
  xattr -dr com.apple.quarantine "$stage/MetalSharp-Wine.app" 2>/dev/null || true
  rm -rf "$iw8_fex_app"
  mv "$stage/MetalSharp-Wine.app" "$iw8_fex_app" || { rm -rf "$stage"; return 1; }
  rm -rf "$stage"
  printf '14.0\n' > "$iw8_fex_dir/.sil-version"
  return 0
}

# On-demand download and SHA-256 verification of Siliconium's IW8-Mod runtime
# patches (fexdarwin-run-patched, libmullion-native-patched.dylib, wsd-patched;
# built from kit/patches/{fex,voile-lkd,mullion,voile-wsd}-iw8-*.patch).
# Falls back cleanly to stock MetalSharp-Wine 14.0 if offline or disabled.
sil_iw8_fex_ensure_patches() {
  local stamp="$iw8_fex_dir/.sil-patches-version"
  local f1="$iw8_fex_dir/fexdarwin-run-patched"
  local f2="$iw8_fex_dir/libmullion-native-patched.dylib"
  local f3="$iw8_fex_dir/wsd-patched"
  local cur_ver tmptar stage got_sha s1 s2 s3 f
  [ "${IW8MOD_FEX_PATCHES:-1}" != 0 ] || return 0
  if [ "${IW8MOD_MULLION_PATCHED:-1}" = 0 ] &&
     [ "${IW8MOD_WSD_PATCHED:-1}" = 0 ] &&
     [ "${IW8MOD_FEXDARWIN_PATCHED:-1}" = 0 ]; then
    return 0
  fi
  cur_ver=""
  if [ -f "$stamp" ]; then cur_ver=$(tr -d '\r\n' < "$stamp" 2>/dev/null || true); fi
  if [ -s "$f1" ] && [ -s "$f2" ] && [ -s "$f3" ]; then
    if [ "$cur_ver" = "$iw8_patches_ver" ] || [ "$cur_ver" = "local" ]; then
      for f in "$f1" "$f2" "$f3"; do
        xattr -p com.apple.quarantine "$f" >/dev/null 2>&1 && xattr -d com.apple.quarantine "$f" 2>/dev/null || true
      done
      return 0
    fi
    s1=$(/usr/bin/shasum -a 256 "$f1" 2>/dev/null | awk '{print $1}')
    s2=$(/usr/bin/shasum -a 256 "$f2" 2>/dev/null | awk '{print $1}')
    s3=$(/usr/bin/shasum -a 256 "$f3" 2>/dev/null | awk '{print $1}')
    if [ "$s1" = "$iw8_fexdarwin_sha256" ] && [ "$s2" = "$iw8_mullion_sha256" ] && [ "$s3" = "$iw8_wsd_sha256" ]; then
      printf '%s\n' "$iw8_patches_ver" > "$stamp"
      return 0
    fi
  fi
  mkdir -p "$iw8_fex_dir" || return 0
  tmptar="$iw8_fex_dir/siliconium-iw8-fex-patches-${iw8_patches_ver}.tar.xz.part"
  stage="$iw8_fex_dir/.patches-stage"
  rm -rf "$tmptar" "$stage"
  printf '==> %s\n' "Downloading MW (2019) performance patches (14 MB)"
  if declare -F sil_curl_progress >/dev/null 2>&1; then
    sil_curl_progress "Downloading MW (2019) performance patches" 14 "$tmptar" -fSL --connect-timeout 15 --retry 3 "$iw8_patches_url" || {
      rm -f "$tmptar"
      return 0
    }
  else
    curl -fSL --connect-timeout 15 --retry 3 -o "$tmptar" "$iw8_patches_url" || {
      rm -f "$tmptar"
      return 0
    }
  fi
  got_sha=$(/usr/bin/shasum -a 256 "$tmptar" 2>/dev/null | awk '{print $1}')
  if [ "$got_sha" != "$iw8_patches_sha256" ]; then
    rm -f "$tmptar"
    return 0
  fi
  mkdir -p "$stage" || { rm -f "$tmptar"; return 0; }
  if ! /usr/bin/tar -xJf "$tmptar" -C "$stage"; then
    rm -rf "$tmptar" "$stage"
    return 0
  fi
  rm -f "$tmptar"
  if [ ! -s "$stage/fexdarwin-run-patched" ] ||
     [ ! -s "$stage/libmullion-native-patched.dylib" ] ||
     [ ! -s "$stage/wsd-patched" ]; then
    rm -rf "$stage"
    return 0
  fi
  for f in fexdarwin-run-patched libmullion-native-patched.dylib wsd-patched; do
    xattr -d com.apple.quarantine "$stage/$f" 2>/dev/null || true
    chmod 755 "$stage/$f"
    mv -f "$stage/$f" "$iw8_fex_dir/$f"
  done
  rm -rf "$stage"
  printf '%s\n' "$iw8_patches_ver" > "$stamp"
  return 0
}

sil_iw8_fex_stop() {
  pkill -TERM -f 'metalsharp-apps/IW8-Mod' 2>/dev/null || true
  pkill -TERM -f "$iw8_fex_dir/MetalSharp-Wine\\.app" 2>/dev/null || true
}

# Apply the FEX preset to an existing config. The launcher also supplies
# the hardware signature, memory scale, worker count and independent toggles.
sil_iw8_fex_tune_config() {
  /usr/bin/python3 -I - "$@" <<'PY'
import hashlib
import os
from pathlib import Path
import stat
import sys

path, render_res, tex_res, shadow_res, version, *profile = sys.argv[1:]
signature, scale, workers, tune, borderless = profile or ("", "", "", "1", "0")
stamp, ini = ".sil-iw8-perf-v3", "adv_options.ini"

# Keep the directory descriptor for all reads and atomic replacements.
# macOS exposes its scratch directories through /var and /tmp aliases.
if sys.platform == "darwin" and path.startswith(("/var/", "/tmp/")):
    path = "/private" + path
cfg = Path(path)
flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
if not cfg.is_absolute() or ".." in cfg.parts or (profile and cfg.name != "config.cfg"):
    sys.exit(1)

def read(name, optional=False):
    try:
        info = os.stat(name, dir_fd=folder, follow_symlinks=False)
    except FileNotFoundError:
        if optional:
            return ""
        raise
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        sys.exit(1)
    fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    with os.fdopen(fd, encoding="utf-8", errors="surrogateescape", newline="") as f:
        return f.read()

def save(name, old, new):
    if new == old:
        return
    tmp = f".sil-iw8-fex-{os.getpid()}.tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(new.encode("utf-8", "surrogateescape"))
        os.replace(tmp, name, src_dir_fd=folder, dst_dir_fd=folder)
    except Exception:
        os.unlink(tmp, dir_fd=folder)
        raise

try:
    folder = os.open(cfg.anchor, flags)
    for component in cfg.parts[1:-1]:
        child = os.open(component, flags, dir_fd=folder)
        os.close(folder)
        folder = child
    old = read(cfg.name)
    user_graphics = set(read(".sil-iw8-user-graphics", optional=True).splitlines())
    if profile and tune != "0":
        previous = read(stamp, optional=True)
        options = read(ini, optional=True)
except OSError:
    sys.exit(1)

old_digest = hashlib.sha256(old.encode("utf-8", "surrogateescape")).hexdigest() if old else ""
user_edited = bool(old_digest) and f"{old_digest} {cfg.name}" in user_graphics
fresh = tune != "0" and not user_edited and (not profile or previous.rstrip("\r\n") != signature)
updates = {
    "-1202901244": render_res,
    "1950622058": render_res,
    "-2010075995": "TEXTURE_FILTER_ANISO16X",
    "-1457215672": shadow_res,
    "927356470": "Enabled",
    "-653426476": "0_Off",
    "834974127": "SMAA 1x",
    "-2074405569": "SMAA 1x",
    "1659218611": tex_res,
    "-242905693": "1",
    "-103947330": "1",
    "1389640589": "Off",
    "1607162157": "Off",
    "-1534246785": "Off",
}
if version == "1.44.0":
    updates["-1956509584"] = "1"
elif version != "1.38.3":
    updates["1847523626"] = "Enabled"
if not fresh:
    # A v3 Verdansk preset may predate the sun shadow fix. Only fill in
    # the missing key. A player who set it to zero should keep that choice.
    updates = {"-1956509584": "1"} if tune != "0" and version == "1.44.0" else {}

newline = "\r\n" if "\r\n" in old else "\n"
lines, seen = old.splitlines(keepends=True), set()
for i, line in enumerate(lines):
    parts = line.rstrip("\r\n").split(None, 2)
    if len(parts) != 3 or parts[0] != "setcl":
        continue
    key, value = parts[1:]
    seen.add(key)
    if borderless != "0" and key == "-1492172900" and value in ('"Fullscreen"', '"Fullscreen Borderless"'):
        lines[i] = line.replace(value, '"Fullscreen borderless window"')
    elif fresh and key in updates:
        lines[i] = f'setcl {key} "{updates[key]}"{newline}'
new = "".join(lines)
missing = [f'setcl {k} "{v}"{newline}' for k, v in updates.items() if k not in seen]
if missing and new and not new.endswith(("\r", "\n")):
    new += newline
save(cfg.name, old, new + "".join(missing))

if (fresh or (user_edited and not previous.strip())) and profile:
    lines = options.splitlines() or ["// generated by Infinity Ward"]
    values = {"version": "1", "VideoMemoryScale": scale, "RendererWorkerCount": workers,
              "ConfigCloudStorageEnabled": "0"}
    for i, line in enumerate(lines):
        key = line.partition("=")[0].strip()
        if key in values:
            lines[i] = f"{key} = {values.pop(key)}"
    lines.extend(f"{k} = {v}" for k, v in values.items())
    newline = "\r\n" if "\r\n" in options else "\n"
    save(ini, options, newline.join(lines) + newline)
    save(stamp, previous, signature + "\n")
PY
}

sil_iw8_fex_play() {
  local sys32 stock_dwmapi udir docs_dir pdir cfg iw8_log session_log fex_pid rc
  local lh_engine lh_launch lh_home fex_root cand moltenvk shared
  local disp_info disp_w disp_h scale phys_w render_pct mem_gb gpu_cores pcores workers encode_threads
  local mullion_budget max_vram_mb vram_scale tex_res shadow_res render_res hw_sig
  local active_mullion patched_mullion mullion_patched_active active_wsd patched_wsd iw8_shader_cache darwin_mullion_cache wsd_metalfx
  local active_fexdarwin patched_fexdarwin fexdarwin_patched_active iw8_fex_diskcache fex_cfg
  local mac_locale guest_locale lh_binds lh_mullion_cfg fex_env
  sil_iw8_fex_ensure_engine || die "Could not prepare IW8-Mod's FEX runtime (MetalSharp-Wine 14.0)."
  sil_iw8_fex_ensure_patches

  mkdir -p "$iw8_fex_cache" "$iw8_fex_logs" "$home/logs"
  lh_engine="$iw8_fex_app/Contents/lib/linuxhost"
  lh_launch="$lh_engine/bin/launch.sh"
  lh_home="$iw8_fex_prefix.linuxhost-home"

  # Optional local patched libmullion-native.dylib (built from kit/patches/mullion-iw8-perf.patch):
  # preserves O(1) ICB pools, ExecuteIndirect null-PSO guard, native DrawIndexedIndirect, and
  # pure-C residency tracking across MetalSharp-Wine re-extractions while keeping .stock for
  # instant IW8MOD_MULLION_PATCHED=0 rollback (or clean restore if the local patched file is removed).
  active_mullion="$lh_engine/graphics/lib/libmullion-native.dylib"
  patched_mullion="$iw8_fex_dir/libmullion-native-patched.dylib"
  mullion_patched_active=0
  if [ -f "$active_mullion" ]; then
    if [ "${IW8MOD_MULLION_PATCHED:-1}" != 0 ] && [ -f "$patched_mullion" ]; then
      [ -f "${active_mullion}.stock" ] || cp -f "$active_mullion" "${active_mullion}.stock"
      if ! cmp -s "$patched_mullion" "$active_mullion" 2>/dev/null; then
        cp -f "$patched_mullion" "${active_mullion}.tmp" &&
          chmod 755 "${active_mullion}.tmp" &&
          mv -f "${active_mullion}.tmp" "$active_mullion"
      fi
      if cmp -s "$patched_mullion" "$active_mullion" 2>/dev/null; then
        mullion_patched_active=1
      fi
    elif [ -f "${active_mullion}.stock" ]; then
      if ! cmp -s "${active_mullion}.stock" "$active_mullion" 2>/dev/null; then
        cp -f "${active_mullion}.stock" "${active_mullion}.tmp" &&
          chmod 755 "${active_mullion}.tmp" &&
          mv -f "${active_mullion}.tmp" "$active_mullion"
      fi
    fi
  fi

  # Optional local patched wsd (built from kit/patches/voile-wsd-iw8-input.patch):
  # adds direct IOHIDManager relative mouse (bypasses LinearMouse/event-tap stalls),
  # lossless 250 Hz relative coalescing (stops 1000 Hz IPC floods from starving WASD),
  # and optional MetalFX Spatial upscaling, keeping .stock for IW8MOD_WSD_PATCHED=0 rollback.
  active_wsd="$lh_engine/engine/wsd"
  patched_wsd="$iw8_fex_dir/wsd-patched"
  if [ -f "$active_wsd" ]; then
    if [ "${IW8MOD_WSD_PATCHED:-1}" != 0 ] && [ -f "$patched_wsd" ]; then
      [ -f "${active_wsd}.stock" ] || cp -f "$active_wsd" "${active_wsd}.stock"
      if ! cmp -s "$patched_wsd" "$active_wsd" 2>/dev/null; then
        cp -f "$patched_wsd" "${active_wsd}.tmp" &&
          chmod 755 "${active_wsd}.tmp" &&
          mv -f "${active_wsd}.tmp" "$active_wsd"
      fi
    elif [ -f "${active_wsd}.stock" ]; then
      if ! cmp -s "${active_wsd}.stock" "$active_wsd" 2>/dev/null; then
        cp -f "${active_wsd}.stock" "${active_wsd}.tmp" &&
          chmod 755 "${active_wsd}.tmp" &&
          mv -f "${active_wsd}.tmp" "$active_wsd"
      fi
    fi
  fi

  # Optional local patched fexdarwin-run (built from kit/patches/fex-iw8-perf.patch
  # + kit/patches/voile-lkd-iw8-perf.patch): unlocks MULTIBLOCK=1 and persistent
  # FEX DiskCache safely for Arxan, promotes sustained SMC false-sharing pages,
  # fixes the PTRACE_DETACH SIGSTOP freeze, and eliminates /dev/ntsync spinlock
  # contention while preserving .stock for instant IW8MOD_FEXDARWIN_PATCHED=0 rollback.
  active_fexdarwin="$lh_engine/engine/fexdarwin-run"
  patched_fexdarwin="$iw8_fex_dir/fexdarwin-run-patched"
  fexdarwin_patched_active=0
  if [ -f "$active_fexdarwin" ]; then
    if [ "${IW8MOD_FEXDARWIN_PATCHED:-1}" != 0 ] && [ -f "$patched_fexdarwin" ]; then
      [ -f "${active_fexdarwin}.stock" ] || cp -f "$active_fexdarwin" "${active_fexdarwin}.stock"
      if ! cmp -s "$patched_fexdarwin" "$active_fexdarwin" 2>/dev/null; then
        cp -f "$patched_fexdarwin" "${active_fexdarwin}.tmp" &&
          chmod 755 "${active_fexdarwin}.tmp" &&
          mv -f "${active_fexdarwin}.tmp" "$active_fexdarwin"
      fi
      if cmp -s "$patched_fexdarwin" "$active_fexdarwin" 2>/dev/null; then
        fexdarwin_patched_active=1
      fi
    elif [ -f "${active_fexdarwin}.stock" ]; then
      if ! cmp -s "${active_fexdarwin}.stock" "$active_fexdarwin" 2>/dev/null; then
        cp -f "${active_fexdarwin}.stock" "${active_fexdarwin}.tmp" &&
          chmod 755 "${active_fexdarwin}.tmp" &&
          mv -f "${active_fexdarwin}.tmp" "$active_fexdarwin"
      fi
    fi
  fi

  # Locate already-unpacked Debian rootfs (created by wine-linuxhost on first run)
  fex_root=
  for cand in "$iw8_fex_cache"/root-*; do
    [ -f "$cand/.complete" ] && { fex_root=$cand; break; }
  done

  # Initialize isolated prefix-iw8-fex (and unpack linuxhost rootfs + Neptune DLLs on first run)
  if [ ! -f "$iw8_fex_prefix/system.reg" ] ||
     [ ! -d "$iw8_fex_prefix/drive_c/windows/system32" ] ||
     [ ! -f "$iw8_fex_prefix/drive_c/windows/system32/nptunix.dll" ] ||
     [ -z "$fex_root" ]; then
    printf '==> %s\n' "Preparing isolated FEX prefix for Modern Warfare (2019)"
    env -u CX_ROOT -u WINESERVER -u WINEDLLPATH -u WINELOADER -u WINEMSYNC -u WINEESYNC \
      WINEPREFIX="$iw8_fex_prefix" \
      LINUXHOST_CACHE="$iw8_fex_cache" \
      LINUXHOST_LOG="$iw8_fex_logs" \
      LINUXHOST_GRAPHICS_BACKEND=neptune \
      LINUXHOST_FEX_SMC=mtrack \
      LINUXHOST_FEX_CONFIG="MULTIBLOCK=0 VECTORTSOENABLED=0 MEMCPYSETTSOENABLED=0" \
      METALSHARP_APP_NAME="IW8-Mod" \
      WINEDEBUG="-all" \
      "$iw8_fex_bin" wineboot --init < /dev/null >> "$home/logs/iw8mod-fex-wineboot.log" 2>&1 || true
    for cand in "$iw8_fex_cache"/root-*; do
      [ -f "$cand/.complete" ] && { fex_root=$cand; break; }
    done
  fi

  # Replace Wine's Documents symlink with a prefix-local directory so macOS TCC
  # never blocks MW (2019) configs or IW8-Mod's storage.ini.
  for udir in "$iw8_fex_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    docs_dir="$udir/Documents"
    if [ -L "$docs_dir" ]; then
      rm -f "$docs_dir" && mkdir -p "$docs_dir/iw8-mod" \
        "$docs_dir/Call of Duty Modern Warfare/players" \
        "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
      if [ "$iw8_profile_version" != 1.44.0 ] && [ "$iw8_profile_version" != 1.38.3 ] && [ -f "$HOME/Documents/iw8-mod/storage.ini" ] && [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
        cp "$HOME/Documents/iw8-mod/storage.ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
      fi
    else
      mkdir -p "$docs_dir/iw8-mod" \
        "$docs_dir/Call of Duty Modern Warfare/players" \
        "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
    fi
  done

  # Ensure Neptune DirectX 11/12 + WineMetalGL DLLs are active in system32
  # (mirrors MetalSharp's bin/linuxhost neptune lane when calling bin/launch.sh directly).
  sys32="$iw8_fex_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  for cand in d3d11.dll d3d12.dll dxgi.dll; do
    if [ -f "$lh_engine/windows/$cand" ]; then
      cmp -s "$lh_engine/windows/$cand" "$sys32/$cand" 2>/dev/null ||
        cp -f "$lh_engine/windows/$cand" "$sys32/$cand"
    fi
  done
  if [ -f "$lh_engine/wine/lib/wine/x86_64-windows/nptunix.dll" ]; then
    cmp -s "$lh_engine/wine/lib/wine/x86_64-windows/nptunix.dll" "$sys32/nptunix.dll" 2>/dev/null ||
      cp -f "$lh_engine/wine/lib/wine/x86_64-windows/nptunix.dll" "$sys32/nptunix.dll"
  fi
  if [ -f "$lh_engine/windows/opengl/opengl32.dll" ]; then
    cmp -s "$lh_engine/windows/opengl/opengl32.dll" "$sys32/opengl32.dll" 2>/dev/null ||
      cp -f "$lh_engine/windows/opengl/opengl32.dll" "$sys32/opengl32.dll"
  fi
  if [ -f "$lh_engine/wine/lib/wine/x86_64-windows/winemetalgl.dll" ]; then
    cmp -s "$lh_engine/wine/lib/wine/x86_64-windows/winemetalgl.dll" "$sys32/winemetalgl.dll" 2>/dev/null ||
      cp -f "$lh_engine/wine/lib/wine/x86_64-windows/winemetalgl.dll" "$sys32/winemetalgl.dll"
  fi

  # Install iw8-fex-dwmapi.dll (Neptune GetCachedBlob -> valid 16-byte COM blob,
  # plus automatic hiding of the auxiliary iw8-mod console window once the main
  # 3D renderer opens so Dock-click restore and Direct scanout work cleanly)
  # beside stock linuxhost dwmapi_wine.dll.
  stock_dwmapi="$lh_engine/wine/lib/wine/x86_64-windows/dwmapi.dll"
  if [ -f "$kit/payload/steam/iw8-fex-dwmapi.dll" ]; then
    if [ -f "$stock_dwmapi" ]; then
      cmp -s "$stock_dwmapi" "$sys32/dwmapi_wine.dll" 2>/dev/null ||
        cp "$stock_dwmapi" "$sys32/dwmapi_wine.dll"
    elif [ ! -f "$sys32/dwmapi_wine.dll" ] && [ -f "$sys32/dwmapi.dll" ] &&
         ! cmp -s "$kit/payload/steam/iw8-fex-dwmapi.dll" "$sys32/dwmapi.dll" 2>/dev/null; then
      cp "$sys32/dwmapi.dll" "$sys32/dwmapi_wine.dll"
    fi
    cmp -s "$kit/payload/steam/iw8-fex-dwmapi.dll" "$sys32/dwmapi.dll" 2>/dev/null ||
      cp "$kit/payload/steam/iw8-fex-dwmapi.dll" "$sys32/dwmapi.dll"
  fi

  iw8_fex_diskcache="$iw8_fex_data/fex-disk-cache"
  if [ "$fexdarwin_patched_active" = 1 ]; then
    fex_cfg="MULTIBLOCK=${IW8MOD_FEX_MULTIBLOCK:-1} VECTORTSOENABLED=${IW8MOD_FEX_VECTOR_TSO:-0} MEMCPYSETTSOENABLED=${IW8MOD_FEX_MEMCPY_TSO:-0} X87REDUCEDPRECISION=1"
    if [ "${IW8MOD_FEX_DISKCACHE:-1}" != 0 ]; then
      mkdir -p "$iw8_fex_diskcache"
      fex_cfg="$fex_cfg DISKCACHE=1 DISKCACHEANONCACHING=1"
    fi
  else
    fex_cfg="MULTIBLOCK=0 VECTORTSOENABLED=0 MEMCPYSETTSOENABLED=0 X87REDUCEDPRECISION=1"
  fi

  # Dedicated persistent Mullion shader cache scoped to the active shader-flag
  # signature so config updates or A/B flag changes never accumulate duplicate
  # .metallib shards in the same directory (Mullion opens every shard serially at
  # startup; bloated multi-config caches stall cold post-reboot intros for >100s).
  eff_shader_blend="${MULLION_SHADER_BLEND:-0}"
  eff_airconv_skip="${MULLION_AIRCONV_SKIP-anisotropic-gradients,minmax-filters,simdgroup-barrier,sign-bit-counts,constant-dividends}"
  eff_minmax_filter="${MULLION_D3D12_MINMAX_FILTER:-0}"
  eff_nan_to_zero="${MULLION_SAMPLE_NAN_TO_ZERO:-0}"
  if [ "${IW8MOD_PERF_TUNE:-1}" != 0 ] && [ "$mullion_patched_active" = 1 ]; then
    shader_sig="patched=1|blend=$eff_shader_blend|skip=$eff_airconv_skip|minmax=$eff_minmax_filter|nan=$eff_nan_to_zero|hoist=${MULLION_AIRCONV_HOIST_LOADS:-32}|o2=${DXMT_TEMP_O2:-0}"
  else
    shader_sig="patched=0|perf=${IW8MOD_PERF_TUNE:-1}|hoist=${MULLION_AIRCONV_HOIST_LOADS:-32}|o2=${DXMT_TEMP_O2:-0}"
  fi
  shader_cfg_tag="$(printf '%s' "$shader_sig" | /usr/bin/shasum -a 256 | cut -c1-8)"
  iw8_shader_cache_root="$iw8_fex_data/mullion-shader-cache"
  iw8_shader_cache="$iw8_shader_cache_root/cfg-$shader_cfg_tag"
  mkdir -p "$iw8_shader_cache"

  # Prune legacy unversioned shards and stale cfg-* caches only when no IW8-Mod
  # virgl_render_server is currently using them.
  if [ "${IW8MOD_KEEP_OLD_SHADER_CACHES:-0}" != 1 ] &&
     ! pgrep -f "metalsharp-apps/IW8-Mod.*virgl_render_server" >/dev/null 2>&1; then
    find "$iw8_shader_cache_root" -maxdepth 1 -type f \
      \( -name 'pipelines_*.metallib' -o -name 'shaders_*.db*' -o -name '*-*-*-*-*.metallib' \) \
      -delete 2>/dev/null || true
    for old_cfg in "$iw8_shader_cache_root"/cfg-*; do
      [ -d "$old_cfg" ] || continue
      [ "$old_cfg" = "$iw8_shader_cache" ] && continue
      rm -rf -- "$old_cfg" 2>/dev/null || true
    done
  fi

  # Only APFS-clone Apple/stock Mullion cache when running stock unpatched Mullion
  # (stock shaders never match patched AIRCONV_SKIP keys and would only bloat startup).
  if [ "$iw8_profile_version" != 1.44.0 ] && [ "$mullion_patched_active" != 1 ] && [ -z "$(ls -A "$iw8_shader_cache" 2>/dev/null)" ]; then
    darwin_mullion_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)mullion"
    if [ -n "$darwin_mullion_cache" ] && [ -d "$darwin_mullion_cache" ] &&
       [ -n "$(ls -A "$darwin_mullion_cache" 2>/dev/null)" ]; then
      cp -cR "$darwin_mullion_cache"/* "$iw8_shader_cache"/ 2>/dev/null ||
        cp -R "$darwin_mullion_cache"/* "$iw8_shader_cache"/ 2>/dev/null || true
    fi
  fi

  # Hardware-adaptive Apple Silicon profile (RAM, GPU cores, P-cores, display):
  # Mullion's MULLION_BUDGET_FACTOR only scales QueryVideoMemoryInfo().Budget, leaving
  # GetDesc().DedicatedVideoMemory at ~75% of system RAM (12 GB on a 16 GB Mac). MW19
  # sizes its texture pool from VideoMemoryScale * DedicatedVideoMemory, wiring ~10 GB
  # and forcing 6+ GB of fexdarwin-run to SSD swap. Setting dxgi.maxDeviceMemory caps
  # BOTH DedicatedVideoMemory and Budget so MW19 + FEX fit comfortably in physical RAM.
  local ram_gb cpu_brand chip_gen gpu_weight gpu_score gpu_tier hw_detected
  sil_dx12_detect_hw 0

  # Leave dedicated P-cores for MW19's main/render threads, virgl_render_server,
  # wineserver, and wsd. Oversubscribing P-cores preempts voile-lkd's global
  # /dev/ntsync spinlock (which wasted ~30% CPU in swtch_pri at RendererWorkerCount=7).
  if [ "$pcores" -ge 12 ]; then
    workers=6; encode_threads=6
  elif [ "$pcores" -ge 10 ]; then
    workers=5; encode_threads=4
  elif [ "$pcores" -ge 6 ]; then
    workers=4; encode_threads=4
  elif [ "$pcores" -ge 4 ]; then
    workers=3; encode_threads=3
  else
    workers=2; encode_threads=2
  fi
  [ -n "${IW8MOD_WORKERS:-}" ] && workers="$IW8MOD_WORKERS"
  [ -n "${IW8MOD_ENCODE_THREADS:-}" ] && encode_threads="$IW8MOD_ENCODE_THREADS"

  # 5-tier unified-memory + GPU preset (8 GB - 192 GB, Base/Pro/Max/Ultra):
  #   tex_res: 0=High, 1=Normal, 2=Low
  #   Pro/Max GPUs (>10 GPU cores) keep 100% native Render Resolution (1920x1080).
  if [ "$mem_gb" -le 12 ]; then
    # 8-12 GB Macs (Base Air/Pro): strict VRAM cap to prevent OOM/swap
    max_vram_mb=3072; mullion_budget="0.45"; vram_scale="0.60"; tex_res="2"; shadow_res="Low"; render_res="80"
  elif [ "$mem_gb" -le 20 ]; then
    # 16-18 GB Macs: Base GPU (<=10 cores) vs Pro GPU (11-22 cores)
    max_vram_mb=5120; mullion_budget="0.65"; vram_scale="0.65"; tex_res="1"; shadow_res="Low"
    if [ "$gpu_cores" -le 10 ]; then render_res="85"; else render_res="100"; fi
  elif [ "$mem_gb" -le 36 ]; then
    # 24-36 GB Macs (Pro / Max)
    if [ "$mem_gb" -ge 32 ]; then max_vram_mb=10240; else max_vram_mb=8192; fi
    mullion_budget="0.72"; vram_scale="0.75"; render_res="100"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_cores" -ge 24 ]; then
      tex_res="0"; shadow_res="Normal"
    elif [ "$gpu_cores" -ge 24 ]; then
      tex_res="1"; shadow_res="Normal"
    else
      tex_res="1"; shadow_res="Low"
    fi
  else
    # 48-192 GB Macs (Max / Ultra)
    if [ "$mem_gb" -ge 96 ]; then max_vram_mb=24576; else max_vram_mb=16384; fi
    mullion_budget="0.80"; vram_scale="0.85"; render_res="100"
    if [ "$gpu_cores" -ge 24 ]; then
      tex_res="0"; shadow_res="Normal"
    else
      tex_res="1"; shadow_res="Low"
    fi
  fi
  [ -n "${IW8MOD_VRAM_BUDGET:-}" ] && mullion_budget="$IW8MOD_VRAM_BUDGET"
  [ -n "${IW8MOD_MAX_VRAM_MB:-}" ] && max_vram_mb="$IW8MOD_MAX_VRAM_MB"

  # Render-percent for wsd:
  # - On 2x Retina displays (e.g. 4K at 1920x1080 logical, MacBook 14"/16"),
  #   50% exposes the 1x logical size (4x fewer pixels & swapchain VRAM).
  # - On ultra-wide / 4.5K / 5K / 6K displays (>1920 logical px wide) paired
  #   with Base/Pro GPUs (<24 GPU cores), cap effective width near 1920 px
  #   so 5K Studio Displays don't force 1440p fill on a 10-core GPU; Max/Ultra
  #   GPUs (>=24 cores) get their full 1x logical resolution (up to 1440p).
  render_pct=
  if [ -n "${IW8MOD_RENDER_PERCENT:-}" ]; then
    render_pct="$IW8MOD_RENDER_PERCENT"
  elif [ "${IW8MOD_RETINA_SCALE:-1}" != 0 ]; then
    disp_info=$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); var s = $.NSScreen.mainScreen; s ? (Math.round(s.frame.size.width) + " " + Math.round(s.frame.size.height) + " " + Math.round(s.backingScaleFactor)) : "1920 1080 1"' 2>/dev/null || echo "1920 1080 1")
    read -r disp_w disp_h scale <<< "$disp_info"
    case "$disp_w" in ''|*[!0-9]*) disp_w=1920 ;; esac
    case "$scale" in ''|*[!0-9]*) scale=1 ;; esac
    [ "$scale" -lt 1 ] && scale=1
    phys_w=$(( disp_w * scale ))
    if [ "$gpu_cores" -lt 24 ] && [ "$disp_w" -gt 1920 ] && [ "$phys_w" -gt 1920 ]; then
      render_pct=$(( (1920 * 100 + phys_w / 2) / phys_w ))
    elif [ "$scale" -ge 2 ]; then
      render_pct=$(( 100 / scale ))
    else
      render_pct=100
    fi
    [ "$render_pct" -lt 25 ] && render_pct=25
    [ "$render_pct" -gt 100 ] && render_pct=100
  else
    render_pct=100
  fi

  hw_sig="v3:${mem_gb}g:${gpu_cores}g:${pcores}p:w${workers}:v${max_vram_mb}:${tex_res}:${shadow_res}:${render_res}"

  # Keep true "Fullscreen borderless window" (exact MW 2019 enum string) so
  # macOS enables Game Mode, Direct scanout, and clean minimize/restore.
  # Also apply Siliconium's hardware-matched one-time graphics preset (stamped
  # with the Mac's hardware tier so user edits on the same Mac are preserved,
  # while moving a prefix to another Mac re-tunes cleanly) when IW8MOD_PERF_TUNE != 0.
  if [ "${IW8MOD_BORDERLESS:-1}" != 0 ] || [ "${IW8MOD_PERF_TUNE:-1}" != 0 ]; then
    for pdir in "$iw8_fex_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/players; do
      cfg="$pdir/config.cfg"
      sil_iw8_fex_tune_config "$cfg" "$render_res" "$tex_res" "$shadow_res" "$iw8_profile_version" \
        "$hw_sig" "$vram_scale" "$workers" "${IW8MOD_PERF_TUNE:-1}" "${IW8MOD_BORDERLESS:-1}" || continue
    done
  fi

  iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log"
  printf '%s\n' "--- $(date) IW8-Mod Warzone [FEX + Mullion] ($iw8_dir) build=${iw8_build_version:-unknown} manifest=${iw8_manifest_state:-missing} discord_dll=${iw8_discord_state:-absent} hw=${mem_gb}GB/${gpu_cores}gpu/${pcores}p workers=${workers} enc=${encode_threads} vram=${max_vram_mb}MB render=${render_pct}% budget=${mullion_budget} fexpatched=${fexdarwin_patched_active} mullionpatched=${mullion_patched_active} metalfx=${IW8MOD_METALFX:-0} perf=${IW8MOD_PERF_TUNE:-1}" >> "$iw8_log"
  if [ "${iw8_discord_state:-}" = themida ]; then
    printf '==> %s\n' "Warning: discord_game_sdk.dll appears Themida-packed and may stall startup on macOS."
    printf 'WARNING: discord_game_sdk.dll appears Themida-packed and may stall startup.\n' >> "$iw8_log"
  fi
  [ -n "$iw8_bat" ] && printf 'bat=%s args=%s\n' "$iw8_bat" "${iw8_args[*]}" >> "$iw8_log"

  # Optional extra user args from settings.conf
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  # Clear stale Safe Mode marker so "Run In Safe Mode?" never interrupts startup.
  sil_iw8_clear_lock "$iw8_dir"

  if [ "$fexdarwin_patched_active" = 1 ]; then
    printf '==> %s\n' "Starting Modern Warfare (IW8-Mod · FEX + Mullion) - Arxan unpack takes ~1 min..."
  else
    printf '==> %s\n' "Starting Modern Warfare (IW8-Mod · FEX + Mullion) - Arxan unpack takes ~2 min..."
  fi

  if [ "${IW8MOD_PERF_TUNE:-1}" != 0 ]; then
    lh_mullion_cfg="d3d12.ignoreFailedPipelines = True; d3d12.timestampQueries = False; d3d12.keepAccelerationStructureInputs = False; dxgi.maxDeviceMemory = $max_vram_mb"
  else
    lh_mullion_cfg="d3d12.ignoreFailedPipelines = True"
  fi

  wsd_metalfx="${IW8MOD_METALFX:-0}"

  moltenvk="$lh_engine/graphics/lib/libMoltenVK.dylib"
  [ -f "$moltenvk" ] || moltenvk="$iw8_fex_app/Contents/lib/libMoltenVK.dylib"

  mac_locale=$(defaults read -g AppleLocale 2>/dev/null | sed 's/@.*//' || true)
  guest_locale="${LC_ALL:-${mac_locale:+$mac_locale.UTF-8}}"
  [ -n "$guest_locale" ] || guest_locale="en_US.UTF-8"

  session_log="$iw8_fex_logs/$(date +%Y%m%dT%H%M%S)-$$.log"

  if [ -x "$lh_launch" ] && [ -n "$fex_root" ]; then
    mkdir -p "$lh_home" && chmod 700 "$lh_home"
    lh_binds=(--bind "/home/user/prefix=$iw8_fex_prefix")
    for shared in mono gecko fonts; do
      if [ -d "$iw8_fex_app/Contents/share/wine/$shared" ] &&
         [ -d "$lh_engine/wine/share/wine/$shared" ] &&
         [ -z "$(ls -A "$lh_engine/wine/share/wine/$shared" 2>/dev/null)" ]; then
        lh_binds+=(--bind "/opt/wine/share/wine/$shared=$iw8_fex_app/Contents/share/wine/$shared:ro")
      fi
    done

    fex_env=(
      env -u CX_ROOT -u WINESERVER -u WINEDLLPATH -u WINELOADER -u WINEMSYNC -u WINEESYNC
      LINUXHOST_ROOT="$fex_root"
      LINUXHOST_MOLTENVK="$moltenvk"
      LINUXHOST_FEX_SMC=mtrack
      LINUXHOST_FEX_CONFIG="$fex_cfg"
      MULLION_PIPELINE_REPLAY=0
      MULLION_SHADER_CACHE_PATH="$iw8_shader_cache"
      MULLION_CONFIG="$lh_mullion_cfg"
      WSD_HIDMOUSE="${IW8MOD_HIDMOUSE:-1}"
      WSD_MOUSE_COALESCE_US="${IW8MOD_MOUSE_COALESCE_US:-4000}"
      WSD_METALFX="$wsd_metalfx"
      MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-0}"
      METALSHARP_APP_NAME="IW8-Mod"
    )
    if [ "$fexdarwin_patched_active" = 1 ] && [ "${IW8MOD_FEX_DISKCACHE:-1}" != 0 ]; then
      fex_env+=(
        FEXDARWIN_DISKCACHE_PATH="$iw8_fex_diskcache"
        FEXDARWIN_DISKCACHE_MATCH="${IW8MOD_DISKCACHE_MATCH:-ModernWarfare}"
      )
      if [ -f "$lh_engine/wine/lib/wine/x86_64-unix/wine64-preloader" ]; then
        fex_env+=(FEXDARWIN_DISKCACHE_ELF="${IW8MOD_DISKCACHE_ELF:-preloader}")
      fi
    fi
    if [ "$fexdarwin_patched_active" = 1 ] && [ "${IW8MOD_FEX_NOTSO:-1}" != 0 ]; then
      fex_env+=(FEXDARWIN_NOTSO_MODULES="${IW8MOD_NOTSO_MODULES:-ModernWarfare.exe,oo2core_7_win64.dll}")
    fi
    if [ "$fexdarwin_patched_active" = 1 ] && [ "${IW8MOD_FEX_QOS_INTERACTIVE:-1}" != 0 ]; then
      fex_env+=(FEXDARWIN_QOS_INTERACTIVE=1)
    fi
    [ -f "$iw8_fex_app/Contents/Resources/MetalSharp-Wine.icns" ] &&
      fex_env+=(LINUXHOST_ICON="$iw8_fex_app/Contents/Resources/MetalSharp-Wine.icns")
    if [ "${IW8MOD_PERF_TUNE:-1}" != 0 ]; then
      fex_env+=(
        MULLION_BUDGET_FACTOR="$mullion_budget"
        MULLION_D3D12_ENCODE_THREADS="$encode_threads"
        MULLION_D3D12_PARALLEL_COMMANDS="${MULLION_D3D12_PARALLEL_COMMANDS:-2048}"
        MULLION_LOSSY_TEXTURES=1
        MULLION_D3D12_GPU_WAITS="${MULLION_D3D12_GPU_WAITS:-1}"
        MULLION_D3D12_HOIST_PREDICATES="${MULLION_D3D12_HOIST_PREDICATES:-1}"
        MULLION_SPECIALIZE="${MULLION_SPECIALIZE:-1}"
        MULLION_D3D12_PASS_OVERLAP="${MULLION_D3D12_PASS_OVERLAP:-1}"
        MULLION_D3D12_COARSE_HSR="${MULLION_D3D12_COARSE_HSR:-1}"
        MULLION_D3D12_FAST_INDIRECT_INDEXED="${MULLION_D3D12_FAST_INDIRECT_INDEXED:-1}"
        MULLION_D3D12_RAYTRACING="${MULLION_D3D12_RAYTRACING:-0}"
      )
      if [ "$mullion_patched_active" = 1 ]; then
        fex_env+=(
          MULLION_SHADER_BLEND="$eff_shader_blend"
          MULLION_D3D12_FOLD_CROSS_LIST_CLEARS="${MULLION_D3D12_FOLD_CROSS_LIST_CLEARS:-1}"
          MULLION_AIRCONV_SKIP="$eff_airconv_skip"
          MULLION_D3D12_MINMAX_FILTER="$eff_minmax_filter"
          MULLION_SAMPLE_NAN_TO_ZERO="$eff_nan_to_zero"
        )
      fi
    fi

    (
      cd "$iw8_dir" || exit 1
      exec "${fex_env[@]}" \
        "$lh_launch" "$lh_engine" "$lh_home" "$iw8_dir" "/opt/game" \
        --render-percent "$render_pct" \
        --game-mode on \
        "${lh_binds[@]}" \
        --env "HOME=/home/user" \
        --env "USER=user" \
        --env "LOGNAME=user" \
        --env "PATH=/opt/wine/bin:/usr/bin:/bin" \
        --env "LANG=en_US.UTF-8" \
        --env "LC_ALL=$guest_locale" \
        --env "WINEPREFIX=/home/user/prefix" \
        --env "WINEARCH=win64" \
        --env "WINEDEBUG=${WINEDEBUG:--all}" \
        --env "WINEDLLOVERRIDES=winemenubuilder.exe=d;d3d11,d3d12,dxgi,opengl32=n,b;version=n,b;dwmapi=n" \
        --env "VTEST_SOCKET_NAME=/run/obelisk/vtest.sock" \
        --env "NPT_DEBUG=force_vtest" \
        --env "VK_DRIVER_FILES=/opt/wine/lib/vulkan/virtio_icd.x86_64.json" \
        --env "VN_DEBUG=vtest" \
        --env "IW8MOD_HIDE_CONSOLE=${IW8MOD_HIDE_CONSOLE:-1}" \
        --env "IW8MOD_CTX_HOOK=${IW8MOD_CTX_HOOK:-1}" \
        -- "Z:\\opt\\game\\${iw8_exe_name}" ${iw8_args[@]+"${iw8_args[@]}"}
    ) < /dev/null > "$session_log" 2>&1 &
    fex_pid=$!
    printf 'linuxhost session log: %s\n' "$session_log" >> "$iw8_log"
  else
    # Fallback to wine-linuxhost wrapper if rootfs/launch.sh layout differs
    fex_env=(
      env -u CX_ROOT -u WINESERVER -u WINEDLLPATH -u WINELOADER -u WINEMSYNC -u WINEESYNC
      WINEPREFIX="$iw8_fex_prefix"
      LINUXHOST_CACHE="$iw8_fex_cache"
      LINUXHOST_LOG="$iw8_fex_logs"
      LINUXHOST_GRAPHICS_BACKEND=neptune
      LINUXHOST_FEX_SMC=mtrack
      LINUXHOST_FEX_CONFIG="$fex_cfg"
      MULLION_PIPELINE_REPLAY=0
      MULLION_SHADER_CACHE_PATH="$iw8_shader_cache"
      MULLION_BUDGET_FACTOR="$mullion_budget"
      MULLION_CONFIG="$lh_mullion_cfg"
      WSD_HIDMOUSE="${IW8MOD_HIDMOUSE:-1}"
      WSD_MOUSE_COALESCE_US="${IW8MOD_MOUSE_COALESCE_US:-4000}"
      WSD_METALFX="$wsd_metalfx"
      MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-0}"
      METALSHARP_APP_NAME="IW8-Mod"
      METALSHARP_INSTALL_DIR="$iw8_dir"
      WINEDLLOVERRIDES="version=n,b;dwmapi=n"
      WINEDEBUG="${WINEDEBUG:--all}"
      IW8MOD_HIDE_CONSOLE="${IW8MOD_HIDE_CONSOLE:-1}"
      IW8MOD_CTX_HOOK="${IW8MOD_CTX_HOOK:-1}"
    )
    if [ "$fexdarwin_patched_active" = 1 ] && [ "${IW8MOD_FEX_DISKCACHE:-1}" != 0 ]; then
      fex_env+=(
        FEXDARWIN_DISKCACHE_PATH="$iw8_fex_diskcache"
        FEXDARWIN_DISKCACHE_MATCH="${IW8MOD_DISKCACHE_MATCH:-ModernWarfare}"
      )
      if [ -f "$lh_engine/wine/lib/wine/x86_64-unix/wine64-preloader" ]; then
        fex_env+=(FEXDARWIN_DISKCACHE_ELF="${IW8MOD_DISKCACHE_ELF:-preloader}")
      fi
    fi
    if [ "$fexdarwin_patched_active" = 1 ] && [ "${IW8MOD_FEX_NOTSO:-1}" != 0 ]; then
      fex_env+=(FEXDARWIN_NOTSO_MODULES="${IW8MOD_NOTSO_MODULES:-ModernWarfare.exe,oo2core_7_win64.dll}")
    fi
    if [ "$fexdarwin_patched_active" = 1 ] && [ "${IW8MOD_FEX_QOS_INTERACTIVE:-1}" != 0 ]; then
      fex_env+=(FEXDARWIN_QOS_INTERACTIVE=1)
    fi
    if [ "${IW8MOD_PERF_TUNE:-1}" != 0 ]; then
      fex_env+=(
        MULLION_D3D12_ENCODE_THREADS="$encode_threads"
        MULLION_D3D12_PARALLEL_COMMANDS="${MULLION_D3D12_PARALLEL_COMMANDS:-2048}"
        MULLION_LOSSY_TEXTURES=1
        MULLION_D3D12_GPU_WAITS="${MULLION_D3D12_GPU_WAITS:-1}"
        MULLION_D3D12_HOIST_PREDICATES="${MULLION_D3D12_HOIST_PREDICATES:-1}"
        MULLION_SPECIALIZE="${MULLION_SPECIALIZE:-1}"
        MULLION_D3D12_PASS_OVERLAP="${MULLION_D3D12_PASS_OVERLAP:-1}"
        MULLION_D3D12_COARSE_HSR="${MULLION_D3D12_COARSE_HSR:-1}"
        MULLION_D3D12_FAST_INDIRECT_INDEXED="${MULLION_D3D12_FAST_INDIRECT_INDEXED:-1}"
        MULLION_D3D12_RAYTRACING="${MULLION_D3D12_RAYTRACING:-0}"
      )
      if [ "$mullion_patched_active" = 1 ]; then
        fex_env+=(
          MULLION_SHADER_BLEND="$eff_shader_blend"
          MULLION_D3D12_FOLD_CROSS_LIST_CLEARS="${MULLION_D3D12_FOLD_CROSS_LIST_CLEARS:-1}"
          MULLION_AIRCONV_SKIP="$eff_airconv_skip"
          MULLION_D3D12_MINMAX_FILTER="$eff_minmax_filter"
          MULLION_SAMPLE_NAN_TO_ZERO="$eff_nan_to_zero"
        )
      fi
    fi
    (
      cd "$iw8_dir" || exit 1
      exec "${fex_env[@]}" \
        "$iw8_fex_bin" "$iw8_dir/$iw8_exe_name" ${iw8_args[@]+"${iw8_args[@]}"}
    ) < /dev/null >> "$iw8_log" 2>&1 &
    fex_pid=$!
  fi

  trap 'kill -TERM "$fex_pid" 2>/dev/null || true; sleep 2; kill -KILL "$fex_pid" 2>/dev/null || true; sil_iw8_fex_stop' TERM INT
  wait "$fex_pid"
  rc=$?
  trap - TERM INT

  return "$rc"
}

# Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (Metal 4)
# engine staging for IW8-Mod (macOS 27+, shares the signed ARM64 Wine download
# archive with BO7/MW4, stages strictly isolated $home/cache/iw8-crossarch-engine).
sil_iw8_crossarch_ensure_engine() (
  set -o pipefail
  sil_iw8_has_gptk4_crossarch || die "Native ARM64 CrossArchitecture requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture.framework)."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."

  local sig_expected dl_cache tar_file stage="" top ver_txt header
  ver_txt=$(cat "$iw8_gptk4_dir/VERSION" 2>/dev/null || true)
  header="iw8-ca-v2"$'\n'"${iw8_ca_wine_sha256}"$'\n'"${ver_txt}"
  [ -f "$iw8_gptk4_dir/VERSION" ] && header="${header}"$'\n'
  sig_expected=$(sil_ca_engine_sig "$header" "$iw8_ca_overlay" \
    "$iw8_gptk4_dir/external/libd3dshared.dylib" \
    "$iw8_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" \
    "$iw8_gptk4_dir/wine/aarch64-windows/libcrossarchitecture.dll" \
    "$iw8_gptk4_dir/wine/aarch64-windows/d3d12.dll")

  if [ -x "$iw8_ca_engine/bin/wine" ] &&
     [ -x "$iw8_ca_engine/bin/wineserver" ] &&
     [ -f "$iw8_ca_engine/.sil-iw8-ca-sig" ] &&
     [ "$(cat "$iw8_ca_engine/.sil-iw8-ca-sig" 2>/dev/null || true)" = "$sig_expected" ] &&
     [ -d "$iw8_ca_engine/lib/wine/aarch64-unix/wine.app" ] &&
     [ -e "$iw8_ca_engine/lib/external/CrossArchitecture.framework" ] &&
     [ -e "$iw8_ca_engine/lib/external/D3DMetal.framework" ] &&
     { [ ! -f "$iw8_ca_engine/lib/wine/aarch64-unix/winebus.so" ] ||
       { [ -f "$kit/tools/crossarch-controllers.sh" ] && . "$kit/tools/crossarch-controllers.sh" && sil_ca_winebus_has_sdl "$iw8_ca_engine"; }; }; then
    return 0
  fi

  mkdir -p "$home/cache" || die "Could not create Siliconium cache directory."
  sil_ca_acquire_lock "$iw8_ca_engine.pid" "Cannot lock the IW8-Mod CrossArchitecture engine cache."
  trap 'if [ -n "$stage" ]; then rm -rf "$stage"; fi; sil_ca_release_lock "$iw8_ca_engine.pid"' EXIT
  sil_ca_recover_engine "$iw8_ca_engine" || die "Could not restore the previous IW8-Mod ARM64 engine."

  dl_cache="$home/cache/bo7-crossarch-downloads"
  tar_file="$dl_cache/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
  tar_file=$(sil_ca_ensure_wine_archive "$tar_file" "" "$iw8_ca_wine_url" "$iw8_ca_wine_sha256" "Downloading Native ARM64 Wine Runtime") ||
    die "Failed to download or verify signed ARM64 Wine runtime."

  printf '==> %s\n' "Staging Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 engine for IW8-Mod (Warzone)"
  stage=$(mktemp -d "$home/cache/iw8-crossarch-engine.tmp.XXXXXX") || die "Could not create CrossArchitecture staging folder."
  /usr/bin/tar -xJf "$tar_file" -C "$stage" || die "Failed to extract ARM64 Wine runtime."
  top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -n 1)
  [ -n "$top" ] && [ -d "$top/lib/wine/aarch64-unix/wine.app" ] || die "Extracted ARM64 Wine archive is missing wine.app."

  # Overlay Siliconium's optimized Wine 12 CrossArchitecture modules, preserving stock SDL2 winebus.so when needed.
  cp -f "$top/lib/wine/aarch64-unix/winebus.so" "$top/lib/wine/aarch64-unix/winebus.so.stock" 2>/dev/null || true
  /bin/bash "$kit/tools/crossarch-overlay.sh" "$iw8_ca_overlay" "$top" || die "Failed to apply Siliconium CrossArchitecture overlay."
  sil_ca_restore_sdl_winebus "$top" "$top/lib/wine/aarch64-unix/winebus.so.stock"

  # Link user-imported Apple GPTK 4 frameworks & ARM64 Wine modules (never bundled in Siliconium)
  sil_ca_link_gptk4_runtime "$top" "$iw8_gptk4_dir" || die "Could not stage Apple GPTK 4 CrossArchitecture modules."
  printf '%s\n' "$sig_expected" > "$top/.sil-iw8-ca-sig" || die "Could not save the IW8-Mod engine signature."
  [[ -x "$top/bin/wineserver" && -d "$top/lib/external/CrossArchitecture.framework" &&
     -d "$top/lib/external/D3DMetal.framework" && -f "$top/lib/external/libd3dshared.dylib" ]] ||
    die "Incomplete IW8-Mod CrossArchitecture runtime."
  sil_ca_swap_engine "$iw8_ca_engine" "$top" .sil-iw8-ca-sig bin/wine ||
    die "Could not finalize CrossArchitecture engine for IW8-Mod."
)

sil_iw8_sync_module() (   # <src> <dst>
  if declare -F sil_dx12_sync_module >/dev/null 2>&1; then
    sil_dx12_sync_module "$1" "$2" ".iw8-module"
    exit $?
  fi
  local temp
  [[ -f "$1" && ! -L "$2" && ( ! -e "$2" || -f "$2" ) ]] || return 1
  cmp -s "$1" "$2" 2>/dev/null && return 0
  temp=$(mktemp "${2%/*}/.iw8-module.XXXXXX") || return 1
  trap 'rm -f "$temp"' EXIT
  cp -p "$1" "$temp" && cmp -s "$1" "$temp" && mv -f "$temp" "$2"
)

sil_iw8_has_metalfx_dll() {   # <arch_subdir> [gptk4_dir] [sys32_dir]
  sil_ca_has_metalfx_dll "$1" "${2:-$iw8_gptk4_dir}" "${3:-}"
}

sil_iw8_pre_metal_ca_abort() {   # <session_log>
  sil_dx12_pre_metal_ca_abort "$1"
}

sil_iw8_controllers() {
  declare -F sil_ca_setup_controller_env >/dev/null 2>&1 || . "$kit/tools/crossarch-controllers.sh"
  sil_ca_setup_controller_env
}

sil_iw8_crossarch_stop() {
  local dm_bin gpctl
  if [ "${home:-}" = "$HOME/Library/Application Support/Siliconium" ]; then
    pkill -TERM -if 'C:\\iw8mod\\ModernWarfare\.exe' 2>/dev/null || true
  fi
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  dm_bin="${SIL_DISPLAYMODE_BIN:-${kit:-}/tools/displaymode}"
  if sil_dx12_display_should_restore_on_stop "${home:-}"; then
    sil_dx12_display_restore "$dm_bin" "$gpctl" "${home:-}" "${kit:-}" "" 1
  fi
  if [ -d "$iw8_ca_prefix" ] && [ -x "$iw8_ca_engine/bin/wineserver" ]; then
    WINEPREFIX="$iw8_ca_prefix" sil_ca_stop_wineserver "$iw8_ca_engine/bin/wineserver"
  fi
}

# Shared Apple Silicon M1-M6+ hardware-adaptive preset + always-enforced IW8
# stability guards for both CrossArch and Rosetta GPTK 4 lanes.
# Sets callers' hw/display vars: mem_gb, gpu_cores, pcores, chip_gen, gpu_tier,
# workers, vram_scale, tex_res, shadow_res, render_res, aa_mode, cfg_w, cfg_h,
# target_res, dm_bin, iw8_drawables. Both CrossArch and Rosetta Metal 4
# can use the Verdansk M1 Pro preset.
sil_iw8_gptk4_tune_prefix() {   # <prefix> <stamp_name> [allow_verdansk_pro]
  local pfx=$1 stamp_name=$2
  local ram_gb cpu_brand gpu_weight gpu_score hw_detected cur_w=1920 cur_h=1080 cur_hz=60 hw_sig
  local detected=1 game_hz="" plan_w plan_h plan_hz rest
  sil_dx12_detect_hw 650 strict
  detected=$hw_detected

  dm_bin="${SIL_DISPLAYMODE_BIN:-$kit/tools/displaymode}"
  sil_dx12_display_clear_stale "$dm_bin" "${home:-}" "$kit" always
  sil_dx12_display_current "$dm_bin"

  target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${IW8MOD_RES:-}" ]; then
    target_res="$IW8MOD_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "${IW8MOD_DISPLAY_MODE:-${DISPLAY_MODE:-1}}" = 0 ]; then
    target_res="none"
  else
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -lt 4 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    elif [ "$cur_w" -gt 3840 ]; then
      cfg_w=3840; cfg_h=2160
    fi
    target_res="$cfg_w $cfg_h"
  fi

  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 6 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  [ -n "${IW8MOD_WORKERS:-}" ] && workers="$IW8MOD_WORKERS"

  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.50"; tex_res="3"; shadow_res="Low"; render_res="80"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 20 ]; then
    # High reached 15.75 GB App on Caldera, with the 3D scene lost
    # while the HUD still rendered. Use Normal for the low-memory tier.
    vram_scale="0.50"; tex_res="1"; shadow_res="Low"; render_res="85"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 36 ]; then
    render_res="100"; aa_mode="SMAA T2x"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.75"; tex_res="0"; shadow_res="High"
    elif [ "$gpu_tier" -ge 2 ]; then
      vram_scale="0.65"; tex_res="1"; shadow_res="Normal"
    else
      vram_scale="0.60"; tex_res="1"; shadow_res="Low"
    fi
  else
    vram_scale="0.85"; tex_res="0"; shadow_res="High"; render_res="100"; aa_mode="SMAA T2x"
  fi
  [ -n "${IW8MOD_VRAM_SCALE:-}" ] && vram_scale="$IW8MOD_VRAM_SCALE"

  # Omit monitor resolution from hw_sig so plugging/unplugging an external
  # display never resets the player's customized in-game graphics settings.
  hw_sig="iw8-v5:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p:w${workers}:${tex_res}:${shadow_res}:${render_res}:${vram_scale}"

  iw8_drawables=2
  if [ "${3:-0}" = 1 ] && [ "$iw8_profile_version" = 1.44.0 ] &&
     [ "${IW8MOD_PERF_TUNE:-1}" != 0 ] && [ "$detected" = 1 ] &&
     [ "$cpu_brand" = "Apple M1 Pro" ] && [ "$mem_gb" -ge 16 ]; then
    # The 1.44 menu saved High as 0. Keep the RAM and P-core tiers, and
    # query the target display instead of copying the test monitor's 160 Hz.
    tex_res=0
    iw8_drawables=3
    hw_sig="$hw_sig:verdansk-pro1"
    if [ "$target_res" != none ] && [ -x "$dm_bin" ] &&
       read -r plan_w plan_h plan_hz rest < <("$dm_bin" plan "$cfg_w" "$cfg_h" 2>/dev/null) &&
       [ "$plan_w $plan_h" = "$cfg_w $cfg_h" ] && [[ "$plan_hz" =~ ^[1-9][0-9]{1,2}$ ]]; then
      game_hz=$plan_hz
    fi
  fi
  iw8_drawables=${IW8MOD_MAX_DRAWABLES:-$iw8_drawables}

  sil_iw8_tune_profiles "$pfx" "$stamp_name" "$hw_sig" \
    "${IW8MOD_PERF_TUNE:-1}" "${IW8MOD_BORDERLESS:-1}" "$mem_gb" "$vram_scale" "$workers" \
    "${cfg_w}x${cfg_h}" "$render_res" "$tex_res" "$shadow_res" "$aa_mode" "$iw8_profile_version" "$game_hz" ||
    die "Could not safely update the IW8 settings in the Wine prefix."
}

# Keep each version/backend's Metal cache isolated. The caller logs flush_frag_nan.
sil_iw8_crossarch_metal() {
  local mtl4_default=1 guard_default=0 precise=1 gen="${chip_gen:-1}"
  local fast_ir="${IW8MOD_D3DM_FAST_IR:-${IW8MOD_FAST_IR:-0}}"
  [[ "$gen" =~ ^[0-9]+$ ]] || gen=1
  if [ "${iw8_profile_version:-}" = 1.44.0 ] || [ "${iw8_profile_version:-}" = 1.38.3 ]; then
    # Metal 4 stalled on M1 Pro in Verdansk and crashed on 1.38.3. Preserve
    # image quality on Metal 3 and keep non-finite shader samples guarded.
    mtl4_default=0
    guard_default=1
  elif [ "$gen" -ge 2 ]; then
    # M2/M3/M4/M5+ GPUs (Apple8+, where D3DMetal enables
    # IRCompilerEnableShaderDetection) keep Apple's D3DMetal bounds/NaN/Inf
    # defaults on while preserving M1 (Apple7) 1.64/1.67 fast defaults.
    guard_default=1
  fi
  if [ "$fast_ir" != 0 ]; then
    guard_default=0
    precise=0
  fi
  export D3DM_MTL4="${IW8MOD_D3DM_MTL4:-$mtl4_default}"
  export D3DM_BOUNDS_CHECK="${IW8MOD_D3DM_BOUNDS_CHECK:-$guard_default}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO:-$guard_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN:-$guard_default}"
  export D3DM_POSITION_INVARIANCE="${IW8MOD_D3DM_POSITION_INVARIANCE:-$precise}"
  flush_frag_nan="${IW8MOD_FLUSH_FRAG_NAN:-${MW19_FLUSH_FRAG_NAN:-$precise}}"
  if [ -n "${IW8MOD_D3DM_EXE_OVERRIDE:-}" ]; then
    export D3DM_EXE_OVERRIDE="$IW8MOD_D3DM_EXE_OVERRIDE"
  elif [ "$flush_frag_nan" != 0 ]; then
    # D3DMetal's built-in gotg.exe profile enables IRCompilerFlushFragmentColorNanToZero.
    export D3DM_EXE_OVERRIDE="gotg.exe"
  else
    export D3DM_EXE_OVERRIDE="IW8Mod-Siliconium-CA"
  fi
  # Keep BO7's LLVM/AIR overrides unset by default on IW8 (2019 DX12 shaders):
  # live Rebirth Island / Caldera bisection showed those flags corrupt IW8
  # terrain and lighting shaders. Leave them absent unless explicitly requested.
  if [ "${IW8MOD_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$IW8MOD_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${IW8MOD_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$IW8MOD_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${IW8MOD_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$IW8MOD_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local bc_tag=0 sn_tag=0 fi_tag=0 pi_tag=0 ov_tag="" ov_hash="" cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  [ "$D3DM_POSITION_INVARIANCE" != 0 ] && pi_tag=1
  cache_suffix="$iw8_cache_id.crossarch.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}.pi${pi_tag}"
  if [ "$D3DM_EXE_OVERRIDE" = "gotg.exe" ]; then
    cache_suffix="${cache_suffix}.fnf1"
  elif [ "$D3DM_EXE_OVERRIDE" = "IW8Mod-Siliconium-CA" ]; then
    cache_suffix="${cache_suffix}.fnf0"
  else
    ov_tag=$(printf '%s' "$D3DM_EXE_OVERRIDE" | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' | /usr/bin/cut -c1-24)
    ov_hash=$(printf '%s' "$D3DM_EXE_OVERRIDE" | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
    cache_suffix="${cache_suffix}.ov${ov_tag:-custom}_${ov_hash}"
  fi
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && cache_suffix="${cache_suffix}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && cache_suffix="${cache_suffix}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && cache_suffix="${cache_suffix}.hoist1"
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) cache_suffix="${cache_suffix}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) cache_suffix="${cache_suffix}.ldb${D3DM_LOD_BIAS}" ;; esac
  if [ "${IW8MOD_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ]; then
    declare -F sil_dx12_norm_mask >/dev/null 2>&1 || [ ! -f "${kit:-}/tools/dx12-common.sh" ] || . "$kit/tools/dx12-common.sh"
    if [ "$D3DM_BOUNDS_CHECK" != 0 ] && [ "${SIL_STAGE_BC:-0}" != 0 ]; then
      local eff_sbm_tag="100"
      if [ -n "${SIL_BC_STAGE_MASK:-}" ] && declare -F sil_dx12_norm_mask >/dev/null 2>&1; then
        eff_sbm_tag=$(sil_dx12_norm_mask "$SIL_BC_STAGE_MASK" sbm)
        [ -n "$eff_sbm_tag" ] || eff_sbm_tag="100"
      fi
      cache_suffix="${cache_suffix}.sbm${eff_sbm_tag}"
    fi
    if [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}" ]; then
      local eff_snm_tag=""
      eff_snm_tag=$(sil_dx12_norm_mask "$SIL_SAMPLE_NAN_STAGE_MASK" stage3)
      [ -n "$eff_snm_tag" ] && cache_suffix="${cache_suffix}.snm${eff_snm_tag}"
    fi
    case "${SIL_IR_UNALIGNED_TYPED:-}" in 0|1) cache_suffix="${cache_suffix}.uat${SIL_IR_UNALIGNED_TYPED}" ;; esac
    case "${SIL_IR_REDUCE_SINCOS:-}" in 0|1) cache_suffix="${cache_suffix}.rsc${SIL_IR_REDUCE_SINCOS}" ;; esac
    case "${SIL_IR_FLOAT_TO_UNORM:-}" in 0|1) cache_suffix="${cache_suffix}.ftu${SIL_IR_FLOAT_TO_UNORM}" ;; esac
    if [ -n "${SIL_IR_COHERENT_MASK:-}" ]; then
      local eff_coh_tag=""
      eff_coh_tag=$(sil_dx12_norm_mask "$SIL_IR_COHERENT_MASK" stage)
      [ -n "$eff_coh_tag" ] && cache_suffix="${cache_suffix}.coh${eff_coh_tag}"
    fi
    if [ -n "${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; then
      local eff_cm_tag=""
      eff_cm_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_CLEAR_MASK" compat)
      if [ -n "$eff_cm_tag" ] && [ "$eff_cm_tag" != "0" ]; then
        cache_suffix="${cache_suffix}.cm${eff_cm_tag}"
        if [ -n "${SIL_IR_COMPAT_STAGE_MASK:-}" ]; then
          local eff_cms_tag=""
          eff_cms_tag=$(sil_dx12_norm_mask "$SIL_IR_COMPAT_STAGE_MASK" stage3)
          case "$eff_cms_tag" in
            ""|1fe) ;;
            *) cache_suffix="${cache_suffix}.cms${eff_cms_tag}" ;;
          esac
        fi
      fi
    fi
  fi
  os_build=$(sil_iw8_os_build)
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
  export WINE_METAL_MAX_DRAWABLES="${iw8_drawables:-2}"
}

# Keep Rosetta Metal caches isolated when shader guards are active so guarded
# builds never reuse stale unguarded shader pipelines.
sil_iw8_rosetta_metal() {
  local mtl4_def="${1:-}" guard_default=0 precise=1 gen="${chip_gen:-1}"
  local fast_ir="${IW8MOD_D3DM_FAST_IR:-${IW8MOD_FAST_IR:-0}}"
  if [ -z "$mtl4_def" ]; then
    mtl4_def=0
    [ "$(sil_iw8_macos_major)" -ge 27 ] && mtl4_def=1
  fi
  [[ "$gen" =~ ^[0-9]+$ ]] || gen=1
  if [ "${iw8_profile_version:-}" = 1.44.0 ] || [ "${iw8_profile_version:-}" = 1.38.3 ] || [ "$gen" -ge 2 ]; then
    # Verdansk 1.44 and M2/M3/M4/M5+ GPUs (Apple8+, where D3DMetal enables
    # IRCompilerEnableShaderDetection) keep Apple's D3DMetal bounds/NaN/Inf
    # defaults on so non-finite compute and texture samples cannot blow out
    # HDR bloom or temporal AA; M1 (Apple7) 1.64/1.67 stays untouched.
    guard_default=1
  fi
  if [ "$fast_ir" != 0 ]; then
    guard_default=0
    precise=0
  fi
  export D3DM_MTL4="${IW8MOD_D3DM_MTL4:-$mtl4_def}"
  export D3DM_BOUNDS_CHECK="${IW8MOD_D3DM_BOUNDS_CHECK:-$guard_default}"
  export D3DM_SAMPLE_NAN_TO_ZERO="${IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO:-$guard_default}"
  export D3DM_FLUSH_POS_INF_TO_NAN="${IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN:-$guard_default}"
  export D3DM_POSITION_INVARIANCE="${IW8MOD_D3DM_POSITION_INVARIANCE:-$precise}"
  export MW19_FLUSH_FRAG_NAN="${IW8MOD_FLUSH_FRAG_NAN:-${MW19_FLUSH_FRAG_NAN:-$precise}}"
  # Keep BO7's LLVM/AIR overrides unset by default on IW8 (2019 DX12 shaders):
  # live Rebirth Island / Caldera bisection showed those flags corrupt IW8
  # terrain and lighting shaders. Leave them absent unless explicitly requested.
  if [ "${IW8MOD_AIR_DISCARD_NORETURN:-0}" != 0 ]; then export AIR_DISCARD_FRAGMENT_NORETURN="$IW8MOD_AIR_DISCARD_NORETURN"; else unset AIR_DISCARD_FRAGMENT_NORETURN; fi
  if [ "${IW8MOD_METALFE_REASSOCIATE:-0}" != 0 ]; then export METALFE_EARLY_REASSOCIATE="$IW8MOD_METALFE_REASSOCIATE"; else unset METALFE_EARLY_REASSOCIATE; fi
  if [ "${IW8MOD_AGX3_HOIST:-0}" != 0 ]; then export LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF="$IW8MOD_AGX3_HOIST"; else unset LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF; fi
  local bc_tag=0 sn_tag=0 fi_tag=0 pi_tag=0 fnf_tag=0 cache_suffix os_build
  [ "$D3DM_BOUNDS_CHECK" != 0 ] && bc_tag=1
  [ "$D3DM_SAMPLE_NAN_TO_ZERO" != 0 ] && sn_tag=1
  [ "$D3DM_FLUSH_POS_INF_TO_NAN" != 0 ] && fi_tag=1
  [ "$D3DM_POSITION_INVARIANCE" != 0 ] && pi_tag=1
  [ "$MW19_FLUSH_FRAG_NAN" != 0 ] && fnf_tag=1
  cache_suffix="$iw8_cache_id.rosetta.mtl${D3DM_MTL4}.bc${bc_tag}.nan${sn_tag}${fi_tag}.pi${pi_tag}.fnf${fnf_tag}"
  [ -n "${AIR_DISCARD_FRAGMENT_NORETURN:-}" ] && cache_suffix="${cache_suffix}.air1"
  [ -n "${METALFE_EARLY_REASSOCIATE:-}" ] && cache_suffix="${cache_suffix}.reassoc1"
  [ -n "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF:-}" ] && cache_suffix="${cache_suffix}.hoist1"
  case "${D3DM_MIN_LOD_CLAMP:-}" in 0|1) cache_suffix="${cache_suffix}.mlc${D3DM_MIN_LOD_CLAMP}" ;; esac
  case "${D3DM_LOD_BIAS:-}" in 0|1) cache_suffix="${cache_suffix}.ldb${D3DM_LOD_BIAS}" ;; esac
  os_build=$(sil_iw8_os_build)
  [ -n "$os_build" ] && cache_suffix="${cache_suffix}.os${os_build}"
  export DIRHELPER_USER_DIR_SUFFIX="$cache_suffix"
  export WINE_METAL_MAX_DRAWABLES="${iw8_drawables:-2}"
  unset D3DM_EXE_OVERRIDE
}

# Log Wine sc operations cleanly without holding a pipe open if a Wine service
# inherits stderr (matching mw19_crossarch_sc).
sil_iw8_crossarch_sc() {   # <wine> <log_file> <verb> <service> [arguments...]
  local wine=$1 log_file=$2 verb=$3 service=$4 output summary rc=0
  shift 4
  output=$(mktemp "$home/logs/.iw8-sc.XXXXXX") || return 1
  WINEDEBUG=-all,err+sc "$wine" sc "$verb" "$service" "$@" > "$output" 2>&1 || rc=$?
  summary=$(LC_ALL=C awk -v target="$service" -v rc="$rc" -v verb="$verb" '
    { sub(/\r$/, "") }
    /err:sc:/ { error=substr($0,1,180); next }
    /^[[:space:]]*(SERVICE_NAME|STATE|WIN32_EXIT_CODE|SERVICE_EXIT_CODE|WAIT_HINT)[[:space:]]*:/ {
      sub(/[[:space:]]*:[[:space:]]*/, " ")
      if ($1=="SERVICE_NAME") { names++; match_name=(NF==2 && $2==target) }
      else if ($1=="STATE") { states++; if (NF==3) state=$2 " " $3 }
      else if ($2 ~ /^(0x)?[0-9a-fA-F]+$/) details=details " " $1 "=" $2
    }
    END {
      result="UNKNOWN"
      if (!rc && (verb=="create" || verb=="config")) result="OK"
      else if (rc && !names && !states && error ~ /failed to open service 1060$/) result="MISSING"
      else if (!rc && names==1 && match_name && states==1) {
        if (state=="4 RUNNING") result="RUNNING"
        if (state=="2 START_PENDING") result="START_PENDING"
        if (state=="1 STOPPED") result="STOPPED"
      }
      print result details (error ? " " error : "")
    }' "$output") || { rm -f "$output"; return 1; }
  rm -f "$output"
  printf '%s IW8-Mod CrossArch: sc %s %s rc=%s state=%s\n' "$(date +%FT%T)" "$verb" "$service" "$rc" "$summary" >> "$log_file"
  printf '%s\n' "${summary%% *}"
  return "$rc"
}

# Gate Rosetta wz144 machine-code guards on the verified Verdansk 1.44.0 binary
# (matching kit/tools/iw8-crossarch-abi.sh).
sil_iw8_rosetta_wz144() {
  local exe="${1:-${iw8_dir:+$iw8_dir/${iw8_exe_name:-ModernWarfare.exe}}}"
  local expected="742af29b060f94c3ff22b8c638455f927721836aee4c6b80f3525c2e633db997"
  if [ "${iw8_profile_version:-}" != 1.44.0 ] || [ -z "$exe" ] || [ ! -f "$exe" ]; then
    printf '0\n'
    return 0
  fi
  if ! declare -F sil_digest_file >/dev/null 2>&1; then
    if [ -f "$kit/tools/digest.sh" ]; then
      . "$kit/tools/digest.sh"
    else
      printf '0\n'
      return 0
    fi
  fi
  if [ "$(sil_digest_file "$exe" 2>/dev/null || true)" = "$expected" ]; then
    printf '1\n'
  else
    printf '0\n'
  fi
}

# Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 lane
# for IW8-Mod (1.44 / 1.64 / 1.67). Strictly isolated in prefix-iw8-crossarch.
sil_iw8_crossarch_play() {
  sil_iw8_crossarch_ensure_engine || die "Could not prepare Native ARM64 CrossArchitecture + Apple GPTK 4 engine for IW8-Mod."
  . "$kit/tools/digest.sh" || die "Missing file integrity helpers."
  mkdir -p "$iw8_ca_prefix" "$iw8_ca_cache" "$iw8_ca_logs" "$home/logs"

  # Never leak Rosetta FrameGen, Rosetta NOP/audio dylibs, or base engine CX_ROOT into ARM64 CrossArch
  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT WINELOADER ROSETTA_ADVERTISE_AVX

  # Script-scoped so Bash 3.2 EXIT traps still see wine_bin after die() or signals unwind locals.
  wine_bin="$iw8_ca_engine/bin/wine"
  export PATH="$iw8_ca_engine/bin:$PATH"
  export WINEPREFIX="$iw8_ca_prefix"
  export WINESERVER="$iw8_ca_engine/bin/wineserver"
  export WINEDLLPATH="$iw8_ca_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_REGISTRY_1_0="$iw8_ca_cache/gstreamer-registry.bin"
  export WINEDEBUG="${WINEDEBUG:--all}"

  # Force Apple GPTK 4 DX12/DXGI/NVNGX builtins so MW 1.64's bundled Win7
  # D3D12On7 d3d12.dll is never loaded; game-dir CRT overrides are appended
  # after wineboot/regedit/sc so system tools keep stock Wine builtins.
  export WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n;version=n,b;powrprof=n,b;discord_game_sdk=n,b;steam_api64=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"

  # Start persistent ARM64 wineserver with the msync mach_vm_map recovery shim
  # so uninitialized stack hints in wineserver's msync_alloc_shm() never kill
  # wineserver mid-match (which strands Warzone threads in msync_wait_multiple).
  sil_iw8_start_ca_wineserver() {
    sil_ca_start_wineserver "${WINESERVER:-}" -p60 "$kit/payload/mw4/libmw4-msync-vmmap.dylib" "${IW8MOD_MSYNC_FIX:-1}" "${1:-/dev/null}" 1 || true
  }

  sil_iw8_stop_ca_wineserver() {
    sil_ca_stop_wineserver "${1:-${WINESERVER:-}}"
  }

  [ -f "$kit/tools/crossarch-prefix.sh" ] && . "$kit/tools/crossarch-prefix.sh"
  local prefix_fresh=0
  if [ ! -f "$iw8_ca_prefix/system.reg" ] || [ ! -d "$iw8_ca_prefix/drive_c/windows/system32" ]; then
    prefix_fresh=1
    printf '==> %s\n' "Preparing isolated Native ARM64 CrossArchitecture prefix for IW8-Mod (Warzone)"
    # Never pre-start wineserver -p* ahead of wineboot --init on an empty prefix:
    # doing so causes services.exe to fail with ERROR_DIRECTORY (267) and drop
    # PlugPlay/winebus/winehid. Run with WINEMSYNC=0 WINEESYNC=0 + wineserver -w.
    sil_iw8_stop_ca_wineserver "$WINESERVER"
    WINEMSYNC=0 WINEESYNC=0 WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$wine_bin" wineboot --init < /dev/null > "$home/logs/iw8mod-crossarch-wineboot.log" 2>&1 ||
      die "Failed to initialize IW8-Mod CrossArchitecture Wine prefix (see logs/iw8mod-crossarch-wineboot.log)."
    "$WINESERVER" -w < /dev/null >> "$home/logs/iw8mod-crossarch-wineboot.log" 2>&1 || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks MW19/IW8-Mod configs,
  # and migrate existing storage.ini / players configs from prefix-iw8 or FEX once.
  local udir ubase docs_dir src_ini src_players
  for udir in "$iw8_ca_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    ubase="${udir##*/}"
    case "$ubase" in Public) continue ;; esac
    docs_dir="$udir/Documents"
    if [ -L "$docs_dir" ]; then
      rm -f "$docs_dir"
    fi
    mkdir -p "$docs_dir/iw8-mod" \
      "$docs_dir/Call of Duty Modern Warfare/players" \
      "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
    # Only the older unversioned Caldera/1.67 builds share the legacy storage.
    [ "$iw8_profile_version" != 1.44.0 ] && [ "$iw8_profile_version" != 1.38.3 ] || continue
    if [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
      for src_ini in \
        "$iw8_gptk4_prefix/drive_c/users/$ubase/Documents/iw8-mod/storage.ini" \
        "$iw8_fex_prefix/drive_c/users/$ubase/Documents/iw8-mod/storage.ini" \
        "$HOME/Documents/iw8-mod/storage.ini"
      do
        if [ -f "$src_ini" ]; then
          cp "$src_ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
          break
        fi
      done
    fi
    if [ ! -f "$docs_dir/Call of Duty Modern Warfare/players/config.cfg" ]; then
      src_players="$iw8_gptk4_prefix/drive_c/users/$ubase/Documents/Call of Duty Modern Warfare/players"
      if [ -d "$src_players" ] && [ -f "$src_players/config.cfg" ]; then
        /usr/bin/ditto "$src_players" "$docs_dir/Call of Duty Modern Warfare/players" 2>/dev/null || true
      fi
    fi
  done

  # Symlink game folder to C:\iw8mod: zero duplication, zero modification of user
  # files, and short ASCII Win32 path (bypasses Ricochet/bootstrapper \Music\ path rules).
  sil_iw8_link_game "$iw8_ca_prefix" || die "Could not safely link the selected IW8-Mod folder."

  # Keep patched ARM64EC Wine modules, controller drivers, and GPTK 4 ARM64 Windows DLLs
  # synchronized atomically in system32 (symlink-safe).
  local sys32="$iw8_ca_prefix/drive_c/windows/system32"
  local syswow64="$iw8_ca_prefix/drive_c/windows/syswow64"
  [ ! -L "$iw8_ca_prefix/drive_c/windows" ] && [ ! -L "$sys32" ] && [ ! -L "$sys32/drivers" ] ||
    die "Unsafe IW8-Mod Wine prefix layout."
  mkdir -p "$sys32" "$sys32/drivers"
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll winedevice-ec.exe winedevice.exe services.exe ntoskrnl.exe ntdll.dll kernelbase.dll kernel32.dll win32u.dll winemac.drv; do
    mod_src="$iw8_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (sil_iw8_sync_module "$mod_src" "$sys32/$mod_name") ||
      die "Could not synchronize $mod_name in IW8-Mod's ARM64 prefix."
  done
  for mod_name in winebus.sys winehid.sys hidclass.sys hidparse.sys; do
    mod_src="$iw8_ca_engine/lib/wine/aarch64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    (sil_iw8_sync_module "$mod_src" "$sys32/drivers/$mod_name") ||
      die "Could not synchronize drivers/$mod_name in IW8-Mod's ARM64 prefix."
  done
  if [ -d "$syswow64" ] && [ ! -L "$syswow64" ] && [ -f "$iw8_ca_engine/lib/wine/i386-windows/bcrypt.dll" ]; then
    (sil_iw8_sync_module "$iw8_ca_engine/lib/wine/i386-windows/bcrypt.dll" "$syswow64/bcrypt.dll") ||
      die "Could not synchronize 32-bit bcrypt.dll in IW8-Mod's ARM64 prefix."
  fi
  local dll bn
  for dll in "$iw8_gptk4_dir/wine/aarch64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    (sil_iw8_sync_module "$dll" "$sys32/$bn") ||
      die "Could not synchronize $bn in IW8-Mod's ARM64 prefix."
  done
  if [ -f "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" ]; then
    for bn in nvngx.dll _nvngx.dll; do
      (sil_iw8_sync_module "$iw8_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/$bn") ||
        die "Could not synchronize $bn in IW8-Mod's ARM64 prefix."
    done
  fi

  local reg_file="$iw8_ca_prefix/drive_c/iw8-crossarch-setup.reg"
  cat > "$reg_file" <<'REG'
Windows Registry Editor Version 5.00

[HKEY_LOCAL_MACHINE\Software\Microsoft\Wow64\amd64]
@="libcrossarchitecture.dll"

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local ca_reg_sig ca_reg_stamp="$iw8_ca_prefix/.sil-iw8-ca-reg-sig" ca_reg_rc=1 ca_reg_try
  if [ "$prefix_fresh" = 0 ] && declare -F sil_ca_prefix_needs_service_repair >/dev/null 2>&1 &&
     sil_ca_prefix_needs_service_repair "$iw8_ca_prefix"; then
    printf '==> %s\n' "Repairing IW8-Mod Wine controller services (keeps saves and settings)"
    sil_ca_repair_prefix_services "$iw8_ca_prefix" "$wine_bin" "$WINESERVER" "$home/logs/iw8mod-crossarch-wineboot.log" "$ca_reg_stamp" ||
      die "Failed to repair IW8-Mod Wine controller services (see logs/iw8mod-crossarch-wineboot.log)."
  fi
  ca_reg_sig=$(sil_digest_files "$reg_file" "$iw8_ca_engine/lib/wine/aarch64-unix/ntdll.so") ||
    die "Could not verify CrossArchitecture Wine setup files."
  if [ "$(cat "$ca_reg_stamp" 2>/dev/null || true)" != "$ca_reg_sig" ]; then
    for ca_reg_try in 1 2 3; do
      ca_reg_rc=0
      sil_iw8_start_ca_wineserver "$home/logs/iw8mod-crossarch-wineboot.log"
      WINEDEBUG="-all,+err" "$wine_bin" regedit "C:\\${reg_file##*/}" </dev/null >>"$home/logs/iw8mod-crossarch-wineboot.log" 2>&1 || ca_reg_rc=$?
      [ "$ca_reg_rc" -eq 0 ] && break
      sil_iw8_stop_ca_wineserver "$WINESERVER"
      sleep 1
    done
    if [ "$ca_reg_rc" -ne 0 ]; then
      rm -f "$reg_file"
      die "CrossArchitecture Wine registry setup failed (exit $ca_reg_rc). See logs/iw8mod-crossarch-wineboot.log."
    fi
    printf '%s\n' "$ca_reg_sig" > "$ca_reg_stamp" || die "Could not save CrossArchitecture Wine setup status."
    # Restart wineserver so winebus.sys re-reads WineBus\Devices\054c/* on clean startup
    sil_iw8_stop_ca_wineserver "$WINESERVER"
  fi
  rm -f "$reg_file"

  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res
  local iw8_drawables
  dm_bin=""
  sil_iw8_gptk4_tune_prefix "$iw8_ca_prefix" ".sil-iw8-ca-hw" 1

  sil_iw8_clear_lock "$iw8_dir"
  rm -f -- "$iw8_ca_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true

  # Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  dm_pid="" dm_switched=0 drv_name="" has_drv=0 _iw8_ca_cleaned=0
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  cleanup_iw8_crossarch() {
    [ "${_iw8_ca_cleaned:-0}" = 1 ] && return 0
    _iw8_ca_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "${home:-}" "$kit" "${dm_pid:-}" 1
    if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -x "${wine_bin:-}" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
        "$wine_bin" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    sil_iw8_stop_ca_wineserver "$WINESERVER"
    sil_iw8_clear_lock "${iw8_dir:-}"
    rm -f -- "$iw8_ca_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true
  }
  trap cleanup_iw8_crossarch EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "" $$ w
  fi

  # Export SDL2 controller hints (background GCController delivery + Input Monitoring probe)
  # BEFORE wineserver/winebus.sys boots so PS4/PS5/Switch/Xbox controllers work over USB & Bluetooth.
  sil_iw8_controllers

  # Ensure any lingering un-shimmed wineserver from a previous run is replaced,
  # then start persistent ARM64 wineserver (-p60) with the msync vm_map shim.
  local iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log" 2>/dev/null || true
  sil_iw8_stop_ca_wineserver "$WINESERVER"
  sil_iw8_start_ca_wineserver "$iw8_log"
  local drv_path="$iw8_driver_path" win_drv=""
  if [ -n "$drv_path" ] && [ -f "$drv_path" ]; then
    has_drv=1
    drv_name=$(sil_iw8_detect_driver_name "$iw8_dir" "${drv_path##*/}")
    win_drv="C:\\iw8mod\\${drv_path##*/}"
    local sc_state="" sc_try=0
    sc_state=$(sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" query "$drv_name") || true
    if [ "$sc_state" = "MISSING" ] || [ "$sc_state" = "UNKNOWN" ]; then
      sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" create "$drv_name" type= kernel start= demand binPath= "$win_drv" >/dev/null || true
      sc_state="STOPPED"
    else
      sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" config "$drv_name" binPath= "$win_drv" >/dev/null || true
    fi
    if [ "$sc_state" != "RUNNING" ]; then
      if [ "$sc_state" != "START_PENDING" ]; then
        sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" start "$drv_name" >/dev/null || true
      fi
      for sc_try in 1 2 3; do
        sleep 1
        sc_state=$(sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" query "$drv_name") || true
        [ "$sc_state" = "RUNNING" ] && break
      done
      if [ "$sc_state" != "RUNNING" ]; then
        printf '%s WARNING: IW8-Mod CrossArch driver service %s did not reach RUNNING (state=%s)\n' \
          "$(date +%FT%T)" "$drv_name" "${sc_state:-UNKNOWN}" >> "$iw8_log"
      fi
    fi
  fi

  # Export Apple GPTK 4 (Metal + MetalFX Temporal) + verified LLVM/AIR flags +
  # isolated Metal shader cache + direct-scanout drawables + macOS Game Mode.
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$iw8_ca_engine/lib/external/libd3dshared.dylib"
  local flush_frag_nan
  sil_iw8_crossarch_metal
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${IW8MOD_METALFX:-1}"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && ! sil_iw8_has_metalfx_dll "aarch64-windows" "$iw8_gptk4_dir" "$sys32"; then
    export D3DM_ENABLE_METALFX=0
    printf '==> %s\n' "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (D3DM_ENABLE_METALFX=0) for this session."
    printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll (aarch64); degrading D3DM_ENABLE_METALFX=0.\n' \
      "$(date +%FT%T)" >> "$iw8_log" 2>/dev/null || true
  fi
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${IW8MOD_HUD:-0}}"
  sil_dx12_gamemode on "$gpctl"

  # Bind bundled game-dir x86_64 MSVC CRT DLLs individually while keeping
  # vcruntime140_1, msvcp140_atomic_wait, and ucrtbase as Wine builtins (ZeroProxy
  # version.dll imports msvcp140_atomic_wait & vcruntime140_1, absent from 1.64).
  local crt_ov="C:\\iw8mod\\vcruntime140,C:\\iw8mod\\msvcp140,C:\\iw8mod\\concrt140=n,b"
  export WINEDLLOVERRIDES="${WINEDLLOVERRIDES};${crt_ov}"

  sil_dx12_apply_maxfps "${IW8MOD_MAX_FPS:-${MAXFPS:-}}"

  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  local session_log="$iw8_ca_logs/$(date +%Y%m%dT%H%M%S)-crossarch-$$.log"
  local gptk4_ver mtl_ver=3
  gptk4_ver=$(sil_iw8_gptk4_version)
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  local ctrl_summary
  ctrl_summary=$(sil_ca_controller_log_summary "$iw8_ca_engine")
  printf '%s\n' "--- $(date) IW8-Mod (Warzone) [Native ARM64 CrossArchitecture + Optimized Wine 12 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$iw8_dir build=${iw8_build_version:-unknown} manifest=${iw8_manifest_state:-missing} discord_dll=${iw8_discord_state:-absent} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} fragnan=${flush_frag_nan} exe_ov=${D3DM_EXE_OVERRIDE} drawables=${WINE_METAL_MAX_DRAWABLES} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} args=${iw8_args[*]:-}" >> "$iw8_log"
  printf 'session log: %s\n' "$session_log" >> "$iw8_log"
  if [ "${iw8_discord_state:-}" = themida ]; then
    printf '==> %s\n' "Warning: discord_game_sdk.dll appears Themida-packed and may stall startup on macOS."
    printf 'WARNING: discord_game_sdk.dll appears Themida-packed and may stall startup.\n' >> "$iw8_log"
  fi

  if [ "$iw8_profile_version" = 1.44.0 ]; then
    printf '==> %s\n' "Opening Verdansk (CrossArch · Metal ${mtl_ver})…"
  elif [ "$iw8_profile_version" = 1.38.3 ]; then
    printf '==> %s\n' "Opening MW2019 1.38 (CrossArch · Metal ${mtl_ver})…"
  else
    printf '==> %s\n' "Starting MW2019 Warzone (IW8-Mod · Native ARM64 CrossArchitecture + Apple GPTK 4 Metal ${mtl_ver})…"
  fi
  local rc=0 ca_nop_dylib="$kit/payload/mw19/libmw19-crossarch-arm64.dylib"
  local reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
  local ds_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"
  local sc_dylib="$kit/payload/dx12/libdx12-shader-cache-arm64.dylib"
  local eff_sc_cap="${IW8MOD_MTL_CACHE_CAP_GB:-${SIL_MTL_CACHE_CAP_GB:-4}}"
  local iw8_dyld="" ca_abi="" want_abi=""
  sil_iw8_watch_settings iw8mod "$wine_bin" "$iw8_log" "$iw8_profile_version"
  cd "$iw8_ca_prefix/drive_c/iw8mod" || die "Could not enter IW8-Mod game folder."
  if [ "${IW8MOD_CROSSARCH_NOP:-1}" != 0 ] && [ -f "$ca_nop_dylib" ]; then
    case "$iw8_profile_version" in
      1.44.0) want_abi=wz144 ;;
      1.38.3) want_abi=wz138 ;;
    esac
    if [ -n "$want_abi" ]; then
      . "$kit/tools/iw8-crossarch-abi.sh" || die "Missing ARM64EC compatibility check."
      ca_abi=$(sil_iw8_crossarch_abi "$want_abi" "$iw8_exe_name" "$iw8_ca_engine")
      printf 'ARM64EC profile=%s want=%s bounds=%s sample_nan=%s flush_inf=%s\n' "${ca_abi:-standard}" "$want_abi" "$D3DM_BOUNDS_CHECK" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" >> "$iw8_log"
      sil_iw8_warn_gptk4_compat "$gptk4_ver" "$iw8_log" 1 "$ca_abi"
    else
      sil_iw8_warn_gptk4_compat "$gptk4_ver" "$iw8_log" 0 ""
    fi
    iw8_dyld="$ca_nop_dylib"
  else
    sil_iw8_warn_gptk4_compat "$gptk4_ver" "$iw8_log" 0 ""
  fi
  if [ "${IW8MOD_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$reflex_dylib"
  fi
  if [ "${IW8MOD_DIRECT_SCANOUT:-1}" != 0 ] && [ "${SIL_DIRECT_SCANOUT:-1}" != 0 ] && [ -f "$ds_dylib" ]; then
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$ds_dylib"
  fi
  if [ "$eff_sc_cap" != 0 ] && [ "${SIL_MTL_CACHE_CAP_GB:-4}" != 0 ] && [ -f "$sc_dylib" ]; then
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$sc_dylib"
  fi
  local m4_opt_dylib="$kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
  if [ "${IW8MOD_METAL4_OPT:-1}" != 0 ] && [ "${SIL_METAL4_OPT:-1}" != 0 ] && [ -f "$m4_opt_dylib" ] &&
     { [ "${SIL_STAGE_BC:-0}" != 0 ] || [ -n "${SIL_SAMPLE_NAN_STAGE_MASK:-}${SIL_IR_UNALIGNED_TYPED:-}${SIL_IR_REDUCE_SINCOS:-}${SIL_IR_FLOAT_TO_UNORM:-}${SIL_IR_COHERENT_MASK:-}${SIL_IR_COMPAT_CLEAR_MASK:-}" ]; }; then
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$m4_opt_dylib"
    export SIL_METAL4_OPT_EXE="${SIL_METAL4_OPT_EXE:-ModernWarfare.exe}"
    export SIL_STAGE_BC="${SIL_STAGE_BC:-0}"
  fi
  local iw8_attempt=1
  : > "$session_log"
  while :; do
    rc=0
    if [ -n "$iw8_dyld" ]; then
      SIL_REFLEX_APP=iw8mod SIL_IW8_CA_ABI="$ca_abi" SIL_REFLEX_EXE="ModernWarfare.exe" SIL_MTL_CACHE_CAP_GB="$eff_sc_cap" DYLD_INSERT_LIBRARIES="$iw8_dyld" \
        MW19_SKIP_TESS="${IW8MOD_SKIP_TESS:-${MW19_SKIP_TESS:-1}}" \
        MW19_BINK_FIX="${IW8MOD_BINK_FIX:-${MW19_BINK_FIX:-1}}" \
        "$wine_bin" "C:\\iw8mod\\${iw8_exe_name}" ${iw8_args[@]+"${iw8_args[@]}"} >> "$session_log" 2>&1 || rc=$?
    else
      "$wine_bin" "C:\\iw8mod\\${iw8_exe_name}" ${iw8_args[@]+"${iw8_args[@]}"} >> "$session_log" 2>&1 || rc=$?
    fi
    if [ "$iw8_attempt" = 1 ] && [ "$rc" = 134 ] && sil_iw8_pre_metal_ca_abort "$session_log"; then
      printf '==> %s\n' "IW8-Mod hit a pre-Metal CrossArchitecture abort (exit 134). Retrying once…"
      printf 'pre-Metal CrossArchitecture abort (exit 134); retrying once\n' >> "$iw8_log"
      printf '\n--- retry attempt 2 ---\n' >> "$session_log"
      iw8_attempt=2
      sleep 1
      sil_iw8_clear_lock "$iw8_dir"
      sil_iw8_stop_ca_wineserver "$WINESERVER"
      sil_iw8_start_ca_wineserver "$iw8_log"
      if [ "${has_drv:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -n "${win_drv:-}" ]; then
        local r_sc_state="" r_sc_try=0
        WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
          sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" start "$drv_name" >/dev/null || true
        for r_sc_try in 1 2 3; do
          sleep 1
          r_sc_state=$(WINEDLLOVERRIDES="winemenubuilder.exe,dxdiag.exe,winedbg.exe=;ci=n" \
            sil_iw8_crossarch_sc "$wine_bin" "$iw8_log" query "$drv_name") || true
          [ "$r_sc_state" = "RUNNING" ] && break
        done
      fi
      sil_iw8_watch_settings iw8mod "$wine_bin" "$iw8_log" "$iw8_profile_version"
      continue
    fi
    break
  done

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$iw8_log"
  cleanup_iw8_crossarch
  trap - EXIT INT TERM

  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "IW8-Mod (Warzone) exited unexpectedly (code $rc). See logs/iw8-gptk4/$(basename "$session_log")."
  fi
  return 0
}

# Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (D3DMetal 4) lane for IW8-Mod (Warzone):
# Reuses Siliconium's proven MW2019 GPTK 4 engine architecture (kit/payload/bo7/native-wine/
# + user-imported $home/cache/gptk4 + kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib)
# inside an isolated staged engine ($home/cache/iw8-gptk4-engine) and $home/prefix-iw8,
# keeping FEX + Mullion ($home/prefix-iw8-fex / sil_iw8_fex_play) 100% untouched as fallback.
sil_iw8_gptk4_ensure_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    printf '==> %s\n' "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi

  local native_payload="$kit/payload/bo7/native-wine"
  . "$kit/tools/native-wine.sh" || die "Missing native Wine helpers."
  sil_native_prepare "$base" "$native_payload" "$iw8_gptk4_dir" "$iw8_gptk4_engine" \
    ".sil-iw8-gptk4-sig" "IW8-Mod (Warzone)" || die "Could not prepare the IW8-Mod (Warzone) engine."
}

sil_iw8_gptk4_play() {
  if [ "$(sil_iw8_resolve_engine)" = "crossarch" ]; then
    sil_iw8_crossarch_play
    return $?
  fi
  if ! sil_iw8_has_gptk4_rosetta; then
    die "Apple GPTK 4 x86_64 Wine modules are missing for Rosetta 2 fallback. Re-import your Apple Developer GPTK 4 .dmg or use CrossArchitecture on macOS 27+."
  fi
  if [ ! -f "/Library/Apple/usr/libexec/oah/libRosettaRuntime" ]; then
    die "Rosetta 2 is required for Native Rosetta 2 + Apple GPTK 4 fallback. Install Rosetta 2, use Native ARM64 CrossArchitecture on macOS 27+, or switch to FEX + Mullion."
  fi
  sil_iw8_gptk4_ensure_engine || die "Could not prepare Native Rosetta 2 + Apple GPTK 4 engine for IW8-Mod."
  mkdir -p "$iw8_gptk4_prefix" "$iw8_gptk4_cache" "$iw8_gptk4_logs" "$home/logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT

  export WINEPREFIX="$iw8_gptk4_prefix"
  export WINELOADER="$iw8_gptk4_engine/lib/wine/x86_64-unix/wine"
  export WINESERVER="$iw8_gptk4_engine/bin/wineserver"
  export WINEDLLPATH="$iw8_gptk4_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  if [ "${IW8MOD_AVX:-1}" != 0 ]; then
    export ROSETTA_ADVERTISE_AVX=1
  fi
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$iw8_gptk4_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$iw8_gptk4_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;version=n,b;powrprof=n,b;discord_game_sdk=n,b;steam_api64=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,d3d10,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"

  if [ ! -f "$iw8_gptk4_prefix/system.reg" ] || [ ! -d "$iw8_gptk4_prefix/drive_c/windows/system32" ]; then
    printf '==> %s\n' "Preparing Wine prefix for IW8-Mod (Warzone · Apple GPTK 4)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/iw8mod-gptk4-wineboot.log" 2>&1 ||
      die "Failed to initialize IW8-Mod Wine prefix (see logs/iw8mod-gptk4-wineboot.log)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  local udir docs_dir
  for udir in "$iw8_gptk4_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    docs_dir="$udir/Documents"
    if [ -L "$docs_dir" ]; then
      rm -f "$docs_dir" && mkdir -p "$docs_dir/iw8-mod" \
        "$docs_dir/Call of Duty Modern Warfare/players" \
        "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
      if [ "$iw8_profile_version" != 1.44.0 ] && [ "$iw8_profile_version" != 1.38.3 ] && [ -f "$HOME/Documents/iw8-mod/storage.ini" ] && [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
        cp "$HOME/Documents/iw8-mod/storage.ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
      fi
    else
      mkdir -p "$docs_dir/iw8-mod" \
        "$docs_dir/Call of Duty Modern Warfare/players" \
        "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
    fi
  done

  sil_iw8_link_game "$iw8_gptk4_prefix" || die "Could not safely link the selected IW8-Mod folder."

  local sys32="$iw8_gptk4_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  if [ -f "$iw8_gptk4_engine/lib/wine/x86_64-windows/dwmapi.dll" ]; then
    cmp -s "$iw8_gptk4_engine/lib/wine/x86_64-windows/dwmapi.dll" "$sys32/dwmapi.dll" 2>/dev/null ||
      cp -f "$iw8_gptk4_engine/lib/wine/x86_64-windows/dwmapi.dll" "$sys32/dwmapi.dll"
  fi
  if [ -f "$iw8_gptk4_engine/lib/wine/x86_64-windows/hid.dll" ]; then
    cmp -s "$iw8_gptk4_engine/lib/wine/x86_64-windows/hid.dll" "$sys32/hid.dll" 2>/dev/null ||
      cp -f "$iw8_gptk4_engine/lib/wine/x86_64-windows/hid.dll" "$sys32/hid.dll"
  fi
  local mod_name mod_src
  for mod_name in ci.dll bcrypt.dll; do
    mod_src="$kit/payload/bo7/native-wine/x86_64-windows/$mod_name"
    [ -f "$mod_src" ] || continue
    cmp -s "$mod_src" "$sys32/$mod_name" 2>/dev/null || cp -f "$mod_src" "$sys32/$mod_name"
  done
  local dll bn
  for dll in "$iw8_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    cmp -s "$dll" "$sys32/$bn" 2>/dev/null || cp -f "$dll" "$sys32/$bn"
  done
  if [ -f "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    cmp -s "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" 2>/dev/null ||
      cp -f "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
    cmp -s "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" 2>/dev/null ||
      cp -f "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"
  fi

  local reg_file="$iw8_gptk4_prefix/drive_c/iw8-gptk4-setup.reg"
  cat > "$reg_file" <<'REG'
Windows Registry Editor Version 5.00

[HKEY_CURRENT_USER\Software\Wine\Mac Driver]
"AllowSetGamma"=dword:00000000
"CaptureDisplaysForFullscreen"="n"
"RetinaMode"="n"

[HKEY_CURRENT_USER\Software\Wine\DllOverrides]
"ci"="native"
"d3d10"="builtin"
"d3d11"="builtin"
"d3d12"="builtin"
"d3d12core"="builtin"
"dxgi"="builtin"
"nvapi64"="builtin"
"nvngx"="builtin"
"_nvngx"="builtin"

[HKEY_LOCAL_MACHINE\Software\Microsoft\Windows NT\CurrentVersion]
"CurrentBuild"="19045"
"CurrentBuildNumber"="19045"

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Control\GraphicsDrivers]
"HwSchMode"=dword:00000002
"TdrDelay"=dword:0000001e
"TdrDdiDelay"=dword:0000001e

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus]
"DisableHidraw"=dword:00000001
"Enable SDL"=dword:00000001
"Map Controllers"=dword:00000001

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/05c4]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/09cc]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ba0]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0ce6]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\054c/0df2]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2006]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2007]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2008]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/2009]
"Hidraw"=dword:00000000

[HKEY_LOCAL_MACHINE\System\CurrentControlSet\Services\winebus\Devices\057e/200e]
"Hidraw"=dword:00000000
REG
  local pre_reg_sig
  pre_reg_sig=$(cat "$iw8_gptk4_prefix/.sil-iw8-gptk4-reg-sig" 2>/dev/null || true)
  sil_native_registry "$reg_file" "$iw8_gptk4_prefix/.sil-iw8-gptk4-reg-sig" "iw8mod-gptk4-wineboot.log"
  if [ "$(cat "$iw8_gptk4_prefix/.sil-iw8-gptk4-reg-sig" 2>/dev/null || true)" != "$pre_reg_sig" ]; then
    "$WINESERVER" -k 2>/dev/null || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  local mem_gb gpu_cores pcores chip_gen gpu_tier workers vram_scale tex_res shadow_res render_res aa_mode cfg_w cfg_h target_res
  local iw8_drawables mtl4_default=0
  dm_bin=""
  [ "$(sil_iw8_macos_major)" -ge 27 ] && mtl4_default=1
  sil_iw8_gptk4_tune_prefix "$iw8_gptk4_prefix" ".sil-iw8-gptk4-hw" "${IW8MOD_D3DM_MTL4:-$mtl4_default}"

  sil_iw8_clear_lock "$iw8_dir"
  rm -f -- "$iw8_gptk4_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true

  # Script-scoped so Bash 3.2 EXIT traps still see them after die() or signals unwind locals.
  dm_pid="" dm_switched=0 drv_name="" has_bryn=0 _iw8_ros_cleaned=0
  _base_cache="" _iw8_new_cache=""
  gpctl="${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}"
  cleanup_iw8_gptk4() {
    [ "${_iw8_ros_cleaned:-0}" = 1 ] && return 0
    _iw8_ros_cleaned=1
    trap - EXIT INT TERM
    unset DYLD_INSERT_LIBRARIES
    # Restore HiDPI desktop & gamma BEFORE stopping driver service / wineserver.
    sil_dx12_display_restore "${dm_bin:-}" "${gpctl:-}" "${home:-}" "$kit" "${dm_pid:-}" 1
    if [ "${has_bryn:-0}" = 1 ] && [ -n "${drv_name:-}" ] && [ -x "${WINELOADER:-}" ]; then
      WINEDEBUG=-all WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n" \
        "$WINELOADER" sc stop "$drv_name" </dev/null >/dev/null 2>&1 || true
      sleep 0.2
    fi
    [ -n "${WINESERVER:-}" ] && "$WINESERVER" -k 2>/dev/null || true
    if [ -n "${_iw8_new_cache:-}" ]; then
      sil_iw8_refresh_cache "${_base_cache:-}" "$_iw8_new_cache" mark
    fi
    sil_iw8_clear_lock "${iw8_dir:-}"
    rm -f -- "$iw8_gptk4_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true
  }
  trap cleanup_iw8_gptk4 EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    sil_dx12_display_hold "$dm_bin" "$cfg_w" "$cfg_h" "$home/logs/displaymode.log" "" $$ w
  fi

  # Export SDL2 controller hints (background GCController delivery + Input Monitoring probe)
  # BEFORE wineserver/winebus.sys boots so PS4/PS5/Switch/Xbox controllers work over USB & Bluetooth.
  sil_iw8_controllers
  [ "${SDL_STICKS:-1}" != 0 ] && export SIL_BATCH_SDL_STICKS=1

  # Persistent wineserver (-p60 with no space so Wine does not treat 60 as positional arg)
  "$WINESERVER" -p60 2>/dev/null || true
  local bryn_path="$iw8_driver_path"
  if [ -n "$bryn_path" ] && [ -f "$bryn_path" ]; then
    has_bryn=1
    drv_name=$(sil_iw8_detect_driver_name "$iw8_dir" "${bryn_path##*/}")
    local win_bryn="C:\\iw8mod\\${bryn_path##*/}"
    if ! "$WINELOADER" sc query "$drv_name" >/dev/null 2>&1; then
      "$WINELOADER" sc create "$drv_name" type= kernel start= demand binPath= "$win_bryn" >/dev/null 2>&1 || true
    else
      "$WINELOADER" sc config "$drv_name" binPath= "$win_bryn" >/dev/null 2>&1 || true
    fi
    if ! "$WINELOADER" sc query "$drv_name" 2>/dev/null | grep -q "RUNNING"; then
      "$WINELOADER" sc start "$drv_name" >/dev/null 2>&1 || true
      sleep 1
    fi
  fi

  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$iw8_gptk4_dir/external/libd3dshared.dylib"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${IW8MOD_METALFX:-1}"
  if [ "$D3DM_ENABLE_METALFX" != "0" ] && ! sil_iw8_has_metalfx_dll "x86_64-windows" "$iw8_gptk4_dir" "$sys32"; then
    export D3DM_ENABLE_METALFX=0
    printf '==> %s\n' "Warning: Apple GPTK 4 is missing nvngx-on-metalfx.dll; disabling MetalFX (D3DM_ENABLE_METALFX=0) for this session."
    printf '%s WARNING: Apple GPTK 4 is missing nvngx-on-metalfx.dll (x86_64); degrading D3DM_ENABLE_METALFX=0.\n' \
      "$(date +%FT%T)" >> "$home/logs/iw8mod.log" 2>/dev/null || true
  fi
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  sil_iw8_rosetta_metal "$mtl4_default"
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${IW8MOD_HUD:-0}}"
  export MW19_BINK_FIX="${IW8MOD_BINK_FIX:-1}"
  export MW19_SKIP_TESS="${IW8MOD_SKIP_TESS:-1}"
  sil_dx12_gamemode on "$gpctl"

  local nop_dylib="$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"
  local tess_mode=on
  if [ "$iw8_profile_version" = 1.44.0 ] &&
      { [[ "$MW19_SKIP_TESS" == 0* ]] || [ "${IW8MOD_NOP_FIX:-1}" = 0 ] || [ ! -f "$nop_dylib" ]; }; then
    tess_mode=off
  fi
  if [ "$MW19_SKIP_TESS" != "0" ] || [ "$iw8_profile_version" = 1.44.0 ]; then
    _base_cache="$(/usr/bin/env -u DIRHELPER_USER_DIR_SUFFIX getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)"
    _iw8_new_cache=$(sil_iw8_refresh_cache "$_base_cache" "$DIRHELPER_USER_DIR_SUFFIX" "$tess_mode")
  fi

  sil_dx12_apply_maxfps "${IW8MOD_MAX_FPS:-${MAXFPS:-}}"

  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  local iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log" 2>/dev/null || true
  local session_log="$iw8_gptk4_logs/$(date +%Y%m%dT%H%M%S)-$$.log"
  local gptk4_ver mtl_ver=3 rosetta_wz144
  gptk4_ver=$(sil_iw8_gptk4_version)
  [ "$D3DM_MTL4" = 1 ] && mtl_ver=4
  rosetta_wz144=$(sil_iw8_rosetta_wz144)
  local ctrl_summary
  ctrl_summary=$(sil_ca_controller_log_summary "$iw8_gptk4_engine")
  printf '%s\n' "--- $(date) IW8-Mod (Warzone) [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver}) + Metal ${mtl_ver}] dir=$iw8_dir build=${iw8_build_version:-unknown} manifest=${iw8_manifest_state:-missing} discord_dll=${iw8_discord_state:-absent} res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} mtl4=${D3DM_MTL4} bounds=${D3DM_BOUNDS_CHECK} sample_nan=${D3DM_SAMPLE_NAN_TO_ZERO} flush_inf=${D3DM_FLUSH_POS_INF_TO_NAN} wz144=${rosetta_wz144} binkfix=${MW19_BINK_FIX} fragnan=${MW19_FLUSH_FRAG_NAN} drawables=${WINE_METAL_MAX_DRAWABLES} ${ctrl_summary} cache=${DIRHELPER_USER_DIR_SUFFIX} maxfps=${D3DM_MAX_FPS:-auto} args=${iw8_args[*]:-}" >> "$iw8_log"
  printf 'session log: %s\n' "$session_log" >> "$iw8_log"
  if [ "${iw8_discord_state:-}" = themida ]; then
    printf '==> %s\n' "Warning: discord_game_sdk.dll appears Themida-packed and may stall startup on macOS."
    printf 'WARNING: discord_game_sdk.dll appears Themida-packed and may stall startup.\n' >> "$iw8_log"
  fi
  sil_iw8_warn_gptk4_compat "$gptk4_ver" "$iw8_log" 0 ""

  if [ "$iw8_profile_version" = 1.44.0 ]; then
    printf '==> %s\n' "Opening Verdansk (Rosetta 2 · Metal ${mtl_ver})…"
  elif [ "$iw8_profile_version" = 1.38.3 ]; then
    printf '==> %s\n' "Opening MW2019 1.38 (Rosetta 2 · Metal ${mtl_ver})…"
  else
    printf '==> %s\n' "Starting MW2019 Warzone (IW8-Mod · Native Rosetta 2 + Apple GPTK 4 Metal ${mtl_ver})…"
  fi
  local rc=0 reflex_dylib="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib" iw8_dyld=""
  sil_iw8_watch_settings iw8mod "$WINELOADER" "$iw8_log" "$iw8_profile_version"
  cd "$iw8_gptk4_prefix/drive_c/iw8mod" || die "Could not enter IW8-Mod game folder."
  if [ "${IW8MOD_NOP_FIX:-1}" != 0 ] && [ -f "$nop_dylib" ]; then
    iw8_dyld="$nop_dylib"
  fi
  if [ "${IW8MOD_REFLEX_SLEEP:-1}" != 0 ] && [ "${SIL_REFLEX_SLEEP:-1}" != 0 ] && [ -f "$reflex_dylib" ]; then
    iw8_dyld="${iw8_dyld:+${iw8_dyld}:}$reflex_dylib"
  fi
  if [ -n "$iw8_dyld" ]; then
    env SIL_REFLEX_APP=iw8mod SIL_IW8_WZ144="$rosetta_wz144" MW19_HOT_NOP=0 SIL_REFLEX_EXE="ModernWarfare.exe" DYLD_INSERT_LIBRARIES="$iw8_dyld" \
      "$WINELOADER" "C:\\iw8mod\\${iw8_exe_name}" ${iw8_args[@]+"${iw8_args[@]}"} > "$session_log" 2>&1 || rc=$?
  else
    "$WINELOADER" "C:\\iw8mod\\${iw8_exe_name}" ${iw8_args[@]+"${iw8_args[@]}"} > "$session_log" 2>&1 || rc=$?
  fi

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$iw8_log"
  cleanup_iw8_gptk4
  trap - EXIT INT TERM

  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "IW8-Mod (Warzone) exited unexpectedly (code $rc). See logs/iw8-gptk4/$(basename "$session_log")."
  fi
  return 0
}

sil_iw8_engine_prepare() {
  local new="$iw8_engine.new" entry stamp="$iw8_engine/.sil-stamp" sig dll
  local use_bnet=0
  [ -f "$kit/payload/battlenet/ntdll.so" ] && [ -f "$kit/payload/battlenet/win32u.so" ] &&
    grep -Fxq 'base=own 0.2.3' "$engine/siliconium.version" 2>/dev/null && use_bnet=1

  sig=$(stat -f '%m:%z' \
    "$engine/siliconium.version" \
    "$engine/lib/wine/x86_64-unix/ntdll.so" \
    "$engine/lib/wine/x86_64-unix/win32u.so" \
    "$engine/lib/wine/x86_64-unix/winemac.so" \
    "$engine/lib/wine/x86_64-unix/winebus.so" \
    "$engine/lib/wine/x86_64-unix/winecoreaudio.so" \
    "$kit/payload/battlenet/ntdll.so" \
    "$kit/payload/battlenet/win32u.so" \
    "${iw8_gptk:+$iw8_gptk/external/libd3dshared.dylib}" \
    "${iw8_gptk:+$iw8_gptk/wine/x86_64-windows/d3d12.dll}" \
    "${iw8_gptk:+$iw8_gptk/wine/x86_64-windows/dxgi.dll}" 2>/dev/null | tr '\n' ';')
  sig="$sig;bnet=$use_bnet;d3dm=${IW8MOD_D3DMETAL:-1}"

  if [ -x "$iw8_engine/lib/wine/x86_64-unix/wine" ] && [ -f "$stamp" ] &&
     [ "$(cat "$stamp" 2>/dev/null)" = "$sig" ]; then
    return 0
  fi

  printf '==> %s\n' "Preparing IW8-Mod engine (D3DMetal + Rosetta fixes)"
  rm -rf "$new"
  mkdir -p "$new/lib" || return 1
  for entry in "$engine"/*; do
    [ "${entry##*/}" = lib ] || ln -s "$entry" "$new/" || { rm -rf "$new"; return 1; }
  done
  for entry in "$engine/lib"/*; do
    [ "${entry##*/}" = wine ] || ln -s "$entry" "$new/lib/" || { rm -rf "$new"; return 1; }
  done
  if ! cp -cRp "$engine/lib/wine" "$new/lib/wine"; then
    rm -rf "$new"; return 1
  fi
  if [ "$use_bnet" = 1 ]; then
    cp "$kit/payload/battlenet/ntdll.so" "$new/lib/wine/x86_64-unix/ntdll.so" &&
    cp "$kit/payload/battlenet/win32u.so" "$new/lib/wine/x86_64-unix/win32u.so" &&
    codesign -fs - "$new/lib/wine/x86_64-unix/ntdll.so" "$new/lib/wine/x86_64-unix/win32u.so" 2>/dev/null || {
      rm -rf "$new"; return 1
    }
  fi
  if [ "${IW8MOD_D3DMETAL:-1}" != 0 ] && [ -n "$iw8_gptk" ]; then
    for dll in d3d12 dxgi d3d11 atidxx64 nvapi64 nvngx; do
      [ -f "$iw8_gptk/wine/x86_64-windows/${dll}.dll" ] || continue
      cp "$iw8_gptk/wine/x86_64-windows/${dll}.dll" "$new/lib/wine/x86_64-windows/${dll}.dll" || {
        rm -rf "$new"; return 1
      }
      ln -sf "$iw8_gptk/external/libd3dshared.dylib" "$new/lib/wine/x86_64-unix/${dll}.so" || {
        rm -rf "$new"; return 1
      }
    done
    rm -f "$new/lib/wine/x86_64-windows/d3d12core.dll"
  fi
  printf '%s' "$sig" > "$new/.sil-stamp"
  rm -rf "$iw8_engine" && mv "$new" "$iw8_engine"
}

sil_iw8_play() {
  if sil_iw8_use_fex; then
    sil_iw8_fex_play
    return $?
  fi
  local sys32 dll iw8_wine iw8_log overrides
  sil_iw8_engine_prepare || die "Could not prepare IW8-Mod's engine clone"

  iw8_wine="$iw8_engine/lib/wine/x86_64-unix/wine"
  export WINELOADER="$iw8_wine"
  export WINEDLLPATH="$iw8_engine/lib/wine/x86_64-windows:$iw8_engine/lib/wine/x86_64-unix"
  export WINEARCH=win64
  export WINEESYNC=1 WINEMSYNC=1
  if [ "${IW8MOD_AVX:-1}" != 0 ]; then
    export ROSETTA_ADVERTISE_AVX=1
  fi
  if [ "${IW8MOD_D3DMETAL:-1}" != 0 ]; then
    export D3DM_ENABLE_METALFX=1
    export MTL_HUD_ENABLED=${MTL_HUD_ENABLED:-0}
  fi

  # Initialize dedicated prefix-iw8 on first launch
  if [ ! -f "$WINEPREFIX/system.reg" ]; then
    printf '==> %s\n' "Preparing Wine prefix for Modern Warfare (2019)"
    mkdir -p "$WINEPREFIX" "$home/logs"
    WINEDEBUG=-all "$iw8_wine" wineboot --init > "$home/logs/iw8mod-wineboot.log" 2>&1 || true
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Replace Wine's Documents symlink to ~/Documents with a prefix-local folder
  # so macOS TCC never blocks ModernWarfare.exe (Call of Duty Modern Warfare/
  # players) or IW8-Mod (iw8-mod/storage.ini) from saving configs and profiles.
  local udir docs_dir
  for udir in "$WINEPREFIX/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    docs_dir="$udir/Documents"
    if [ -L "$docs_dir" ]; then
      rm -f "$docs_dir" && mkdir -p "$docs_dir/iw8-mod" \
        "$docs_dir/Call of Duty Modern Warfare/players" \
        "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
      if [ "$iw8_profile_version" != 1.44.0 ] && [ "$iw8_profile_version" != 1.38.3 ] && [ -f "$HOME/Documents/iw8-mod/storage.ini" ] && [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
        cp "$HOME/Documents/iw8-mod/storage.ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
      fi
    elif [ ! -d "$docs_dir" ]; then
      mkdir -p "$docs_dir/iw8-mod" \
        "$docs_dir/Call of Duty Modern Warfare/players" \
        "$docs_dir/Call of Duty Modern Warfare ($iw8_profile_version)/players"
    fi
  done

  # Report Windows 10 22H2 (build 19045) for ModernWarfare.exe / DX12
  WINEDEBUG=-all "$iw8_wine" reg add 'HKLM\Software\Microsoft\Windows NT\CurrentVersion' /v CurrentBuild /t REG_SZ /d 19045 /f >/dev/null 2>&1 || true
  WINEDEBUG=-all "$iw8_wine" reg add 'HKLM\Software\Microsoft\Windows NT\CurrentVersion' /v CurrentBuildNumber /t REG_SZ /d 19045 /f >/dev/null 2>&1 || true
  WINEDEBUG=-all "$iw8_wine" reg add 'HKCU\Software\Wine\Mac Driver' /v RetinaMode /t REG_SZ /d N /f >/dev/null 2>&1 || true
  WINEDEBUG=-all "$iw8_wine" reg add 'HKCU\Software\Wine\Mac Driver' /v CaptureDisplaysForFullscreen /t REG_SZ /d n /f >/dev/null 2>&1 || true
  "$WINESERVER" -w 2>/dev/null || true

  sys32="$WINEPREFIX/drive_c/windows/system32"
  mkdir -p "$sys32"
  if [ "${IW8MOD_D3DMETAL:-1}" != 0 ] && [ -n "$iw8_gptk" ]; then
    for dll in d3d12 dxgi d3d11 atidxx64 nvapi64 nvngx; do
      [ -f "$iw8_gptk/wine/x86_64-windows/${dll}.dll" ] || continue
      cmp -s "$iw8_gptk/wine/x86_64-windows/${dll}.dll" "$sys32/${dll}.dll" 2>/dev/null ||
        cp "$iw8_gptk/wine/x86_64-windows/${dll}.dll" "$sys32/${dll}.dll"
    done
    rm -f "$sys32/d3d12core.dll"
  fi

  # Install iw8-dwmapi.dll + iw8-hid.dll (Rosetta 2 HINT_NOP VEH skip shims)
  # beside Wine's own dwmapi_wine.dll and hid_wine.dll. Pre-Ricochet builds
  # (e.g. v1.44) import HID.DLL rather than dwmapi.dll; shipping both covers
  # every ModernWarfare.exe build without modifying the game folder.
  overrides="mscoree,mshtml,winemenubuilder.exe=;version=n,b"
  if [ "${IW8MOD_D3DMETAL:-1}" != 0 ]; then
    overrides="$overrides;d3d12,dxgi,d3d11,atidxx64,nvapi64,nvngx=b;d3d12core=d"
  fi
  if [ "${IW8MOD_NOP_FIX:-1}" != 0 ]; then
    if [ -f "$kit/payload/steam/iw8-dwmapi.dll" ]; then
      cmp -s "$engine/lib/wine/x86_64-windows/dwmapi.dll" "$sys32/dwmapi_wine.dll" 2>/dev/null ||
        cp "$engine/lib/wine/x86_64-windows/dwmapi.dll" "$sys32/dwmapi_wine.dll"
      cmp -s "$kit/payload/steam/iw8-dwmapi.dll" "$sys32/dwmapi.dll" 2>/dev/null ||
        cp "$kit/payload/steam/iw8-dwmapi.dll" "$sys32/dwmapi.dll"
      overrides="$overrides;dwmapi=n"
    fi
    if [ -f "$kit/payload/steam/iw8-hid.dll" ]; then
      cmp -s "$engine/lib/wine/x86_64-windows/hid.dll" "$sys32/hid_wine.dll" 2>/dev/null ||
        cp "$engine/lib/wine/x86_64-windows/hid.dll" "$sys32/hid_wine.dll"
      cmp -s "$kit/payload/steam/iw8-hid.dll" "$sys32/hid.dll" 2>/dev/null ||
        cp "$kit/payload/steam/iw8-hid.dll" "$sys32/hid.dll"
      overrides="$overrides;hid=n"
    fi
  else
    # Restore stock Wine dwmapi.dll and hid.dll if the Rosetta NOP fix was turned off
    cmp -s "$engine/lib/wine/x86_64-windows/dwmapi.dll" "$sys32/dwmapi.dll" 2>/dev/null ||
      cp "$engine/lib/wine/x86_64-windows/dwmapi.dll" "$sys32/dwmapi.dll"
    cmp -s "$engine/lib/wine/x86_64-windows/hid.dll" "$sys32/hid.dll" 2>/dev/null ||
      cp "$engine/lib/wine/x86_64-windows/hid.dll" "$sys32/hid.dll"
  fi
  export WINEDLLOVERRIDES="$overrides"
  # (1x display mode hold + restore on exit is managed by launch.sh's DISPLAY_MODE block)

  iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log"
  printf '%s\n' "--- $(date) IW8-Mod Warzone ($iw8_dir)" >> "$iw8_log"
  [ -n "$iw8_bat" ] && printf 'bat=%s args=%s\n' "$iw8_bat" "${iw8_args[*]}" >> "$iw8_log"

  # Optional extra user args from settings.conf
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  # Clear stale Safe Mode marker left after an abrupt exit so "Run In Safe Mode?"
  # never interrupts startup.
  sil_iw8_clear_lock "$iw8_dir"

  printf '==> %s\n' "Starting Modern Warfare (IW8-Mod · Warzone) — Arxan unpack takes ~8-10 min on Apple silicon..."
  (cd "$iw8_dir" && "$iw8_wine" "$iw8_exe_name" "${iw8_args[@]}" >> "$iw8_log" 2>&1)
  local rc=$?

  "$WINESERVER" -k 2>/dev/null || true
  "$WINESERVER" -w 2>/dev/null || true

  return "$rc"
}
