#!/bin/bash
# Siliconium: Call of Duty: Modern Warfare (2019) under Your Own Game Files
#
#   mw19.sh launch    launch ModernWarfare.exe via Native Rosetta 2 + Wine 11.0 + Apple GPTK 4
#   mw19.sh stop      stop MW2019, Ricochet driver, wineserver, and restore HiDPI display
#   mw19.sh reset     reset MW2019's isolated Wine prefix & staged engine (keeps game files)
#
# Strictly isolated from Black Ops 7, IW8-Mod (Warzone), Steam, Battle.net, and Plutonium:
#   - Isolated engine staging: $home/cache/mw19-native-engine/
#   - Isolated Wine prefix:    $home/prefix-mw19-native/
#   - Isolated cache & logs:   $home/cache/mw19-native/, $home/logs/mw19/
#   - Read-only reuse of kit/payload/bo7/native-wine/ (patched Wine 11.0 kernel/audio modules)
#     and user-imported Apple GPTK 4 ($home/cache/gptk4/D3DMetal.framework).
#   - Launches directly from OWN_MW19_DIR via prefix symlink (C:\mw2019) with zero file
#     duplication and zero modification of the player's game files.
set -uo pipefail

kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
if [ -f "$home/settings.conf" ]; then
  while IFS='=' read -r k v; do
    case "$k" in ''|\#*) continue ;; esac
    k=${k//[[:space:]]/}
    case "$k" in *_DIR) ;; *) v=${v%%#*}; v=${v%"${v##*[![:space:]]}"} ;; esac
    [[ "$k" =~ ^[A-Z_][A-Z0-9_]*$ ]] && [ -z "${!k+x}" ] && export "$k=$v"
  done < "$home/settings.conf"
fi
mkdir -p "$home/logs" "$home/cache"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

mw19_engine="$home/cache/mw19-native-engine"
mw19_prefix="$home/prefix-mw19-native"
mw19_cache="$home/cache/mw19-native"
mw19_logs="$home/logs/mw19"
mw19_gptk4_dir="$home/cache/gptk4"
mw19_gptk4_fw="$mw19_gptk4_dir/D3DMetal.framework"
mw19_native_payload="$kit/payload/bo7/native-wine"
mw19_nop_dylib="$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"

mw19_find_file_ci() {   # <dir> <filename> -> prints matching path (fast even with 50k+ .ff files)
  local d=$1 want=$2 found=""
  [ -d "$d" ] || return 1
  if [ -f "$d/$want" ]; then
    # On case-insensitive APFS, resolve exact on-disk casing only via fast direct lookup;
    # exact-cased $want already matches cleanly.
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

mw19_gptk4_bin() {
  if [ -f "$mw19_gptk4_fw/Versions/A/D3DMetal" ]; then
    printf '%s\n' "$mw19_gptk4_fw/Versions/A/D3DMetal"
  elif [ -f "$mw19_gptk4_fw/D3DMetal" ]; then
    printf '%s\n' "$mw19_gptk4_fw/D3DMetal"
  fi
}

mw19_gptk4_version() {
  local bin
  bin=$(mw19_gptk4_bin)
  [ -n "$bin" ] || return 0
  if [ -f "$mw19_gptk4_dir/VERSION" ]; then
    tr -d '\r\n' < "$mw19_gptk4_dir/VERSION"
    printf '\n'
    return 0
  fi
  /usr/bin/strings "$bin" 2>/dev/null | awk '/PROJECT:D3DMetal-/ { sub(/.*PROJECT:/, ""); print; exit }'
}

mw19_has_gptk4() {
  [ -n "$(mw19_gptk4_bin)" ] &&
    [ -f "$mw19_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$mw19_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$mw19_native_payload/x86_64-unix/ntdll.so" ]
}

mw19_check_platform() {
  local is_arm64 os_ver os_major
  is_arm64=$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
  if [ "$is_arm64" != "1" ] && [ "$(uname -m 2>/dev/null || true)" != "arm64" ]; then
    die "Call of Duty: Modern Warfare (2019) requires an Apple Silicon Mac (M1 or newer)."
  fi
  os_ver=$(sw_vers -productVersion 2>/dev/null || echo "0")
  os_major=${os_ver%%.*}
  case "$os_major" in ''|*[!0-9]*) os_major=0 ;; esac
  if [ "$os_major" -lt 15 ]; then
    die "Call of Duty: Modern Warfare (2019) requires macOS 15 Sequoia or newer (detected macOS ${os_ver})."
  fi
  if [ ! -f "/Library/Apple/usr/libexec/oah/libRosettaRuntime" ]; then
    die "Rosetta 2 is required. Install it in Terminal with: softwareupdate --install-rosetta --agree-to-license"
  fi
  if ! mw19_has_gptk4; then
    die "Apple Game Porting Toolkit 4 (D3DMetal 4) is required for Call of Duty: Modern Warfare (2019). Click Import GPTK 4… on the Modern Warfare row or in its Settings panel to import your Apple Developer GPTK 4 .dmg."
  fi
}

mw19_ensure_engine() {
  local base="$home/engine"
  if [ ! -x "$base/lib/wine/x86_64-unix/wine" ] || [ ! -x "$base/bin/wineserver" ]; then
    step "Installing Siliconium Wine engine (one-time setup)"
    /bin/bash "$kit/install-engine.sh" || die "Could not install Siliconium Wine engine."
  fi

  local shared_lib="$mw19_gptk4_dir/external/libd3dshared.dylib"
  local sig
  sig=$({
    cat "$base/siliconium.version" 2>/dev/null || true
    cat "$mw19_gptk4_dir/VERSION" 2>/dev/null || true
    printf '%s\n%s\n' "$base" "$mw19_gptk4_dir"
    /usr/bin/shasum -a 256 \
      "$base/lib/wine/x86_64-unix/wine" \
      "$mw19_native_payload/x86_64-unix"/* \
      "$mw19_native_payload/x86_64-windows"/* \
      "$shared_lib" \
      "$mw19_gptk4_dir/wine/x86_64-windows"/*.dll 2>/dev/null || true
  } | /usr/bin/shasum -a 256 | awk '{print $1}')

  if [ -x "$mw19_engine/lib/wine/x86_64-unix/wine" ] &&
     [ "$(cat "$mw19_engine/.sil-mw19-sig" 2>/dev/null || true)" = "$sig" ]; then
    return 0
  fi

  step "Staging Native Rosetta 2 Wine 11.0 + Apple GPTK 4 engine for Modern Warfare"
  local stage="$mw19_engine.tmp.$$"
  rm -rf "$stage"
  mkdir -p "$stage/lib/wine/x86_64-unix" "$stage/lib/wine/x86_64-windows" ||
    die "Could not create Modern Warfare engine staging folder."

  ln -sfn "$base/bin" "$stage/bin"
  ln -sfn "$base/lib64" "$stage/lib64"
  [ -e "$base/licenses" ] && ln -sfn "$base/licenses" "$stage/licenses"
  [ -e "$base/share" ] && ln -sfn "$base/share" "$stage/share"
  [ -e "$base/lib/wine/i386-windows" ] && ln -sfn "$base/lib/wine/i386-windows" "$stage/lib/wine/i386-windows"

  local f bn
  for f in "$base/lib/wine/x86_64-unix"/*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    bn=$(basename "$f")
    ln -sfn "$f" "$stage/lib/wine/x86_64-unix/$bn"
  done
  for f in "$base/lib/wine/x86_64-windows"/*; do
    [ -e "$f" ] || [ -L "$f" ] || continue
    bn=$(basename "$f")
    ln -sfn "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done

  # Copy the tiny wine loader binary so realpath(argv[0]) resolves inside
  # mw19-native-engine and loads our isolated modules without touching base engine.
  rm -f "$stage/lib/wine/x86_64-unix/wine"
  cp -f "$base/lib/wine/x86_64-unix/wine" "$stage/lib/wine/x86_64-unix/wine"
  chmod 755 "$stage/lib/wine/x86_64-unix/wine"

  for f in "$mw19_native_payload/x86_64-unix"/*; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-unix/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-unix/$bn"
    chmod 755 "$stage/lib/wine/x86_64-unix/$bn"
  done
  for f in "$mw19_native_payload/x86_64-windows"/*; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-windows/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done

  # Overlay user's locally imported Apple GPTK 4 DLLs and libd3dshared.dylib symlinks
  for f in "$mw19_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-windows/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done
  if [ -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    rm -f "$stage/lib/wine/x86_64-windows/nvngx.dll" "$stage/lib/wine/x86_64-windows/_nvngx.dll"
    cp -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$stage/lib/wine/x86_64-windows/nvngx.dll"
    cp -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$stage/lib/wine/x86_64-windows/_nvngx.dll"
  fi
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx.so nvngx-on-metalfx.so; do
    ln -sfn "$shared_lib" "$stage/lib/wine/x86_64-unix/$bn"
  done

  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  printf '%s\n' "$sig" > "$stage/.sil-mw19-sig"
  rm -rf "$mw19_engine"
  mv -f "$stage" "$mw19_engine" || { rm -rf "$stage"; die "Could not finalize Modern Warfare engine."; }
  return 0
}

# Dynamically detect the Ricochet kernel driver service name from the game folder
# (bootstrap.data.bin, !start_cod.bat, or installscript_*.vdf) so Steam, Battle.net,
# and custom offline builds all work without hardcoded assumptions.
mw19_detect_driver_name() {   # <game_dir>
  local d=$1 name="" f=""
  f=$(mw19_find_file_ci "$d" "bootstrap.data.bin" 2>/dev/null || true)
  if [ -n "$f" ] && [ -f "$f" ]; then
    name=$(/usr/bin/strings "$f" 2>/dev/null | grep -oE 'atvi-brynhildr[A-Za-z0-9_-]*' | head -1 || true)
  fi
  if [ -z "$name" ]; then
    f=$(mw19_find_file_ci "$d" "!start_cod.bat" 2>/dev/null || true)
    if [ -n "$f" ] && [ -f "$f" ]; then
      name=$(sed -nE 's/^[[:space:]]*[Ss][Ee][Tt][[:space:]]+DRIVERNAME=([A-Za-z0-9_-]+).*/\1/p' "$f" | head -1 || true)
    fi
  fi
  if [ -z "$name" ]; then
    for f in "$d"/installscript_*.vdf; do
      [ -f "$f" ] || continue
      name=$(grep -oE 'atvi-brynhildr[A-Za-z0-9_-]*' "$f" 2>/dev/null | head -1 || true)
      [ -n "$name" ] && break
    done
  fi
  printf '%s\n' "${name:-atvi-brynhildr_steam_iw8}"
}

mw19_detect_launch_args() {   # <game_dir> -> prints newline-separated args
  local d=$1 bat="" parsed=""
  bat=$(mw19_find_file_ci "$d" "_startgame.bat" 2>/dev/null || true)
  if [ -n "$bat" ] && [ -f "$bat" ]; then
    parsed=$(/usr/bin/python3 -I -c 'import re, sys
txt = open(sys.argv[1], "r", errors="replace").read()
for line in txt.splitlines():
    s = line.strip()
    if not s or s.lower().startswith(("rem ", "::", "echo ")):
        continue
    m = re.search(r"ModernWarfare\.exe[\"\x27]?\s+(.*)$", s, re.I)
    if m:
        tokens = [tok.strip("\"\x27") for tok in m.group(1).split()
                  if tok.strip("\"\x27") and not tok.strip("\"\x27").startswith("%")]
        if tokens:
            print("\n".join(tokens))
            break' "$bat" 2>/dev/null || true)
  fi
  if [ -n "$parsed" ]; then
    printf '%s\n' "$parsed"
  else
    printf '%s\n' "hdeyguxs3zaumvlgvybm2vyc"
  fi
}

mw19_stop() {
  pkill -TERM -if 'C:\\mw2019\\ModernWarfare\.exe' 2>/dev/null || true
  pkill -TERM -if 'ModernWarfare\.exe.*hdeyguxs3zaumvlgvybm2vyc' 2>/dev/null || true
  if [ -d "$mw19_prefix" ] && [ -x "$mw19_engine/bin/wineserver" ]; then
    WINEPREFIX="$mw19_prefix" "$mw19_engine/bin/wineserver" -k 2>/dev/null || true
  elif [ -d "$mw19_prefix" ] && [ -x "$home/engine/bin/wineserver" ]; then
    WINEPREFIX="$mw19_prefix" "$home/engine/bin/wineserver" -k 2>/dev/null || true
  fi
  if [ -x "$kit/tools/displaymode" ]; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
    env -u DYLD_INSERT_LIBRARIES "$kit/tools/displaymode" restore-gamma 2>/dev/null || true
    env -u DYLD_INSERT_LIBRARIES "$kit/tools/displaymode" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
}

mw19_launch() {
  mw19_check_platform

  local mw19_dir="${OWN_MW19_DIR:-}"
  [ -n "$mw19_dir" ] && [ -d "$mw19_dir" ] ||
    die "Choose your Call of Duty: Modern Warfare (2019) folder in Your Own Game Files first."
  local mw19_exe_path
  mw19_exe_path=$(mw19_find_file_ci "$mw19_dir" "ModernWarfare.exe" 2>/dev/null || true)
  [ -n "$mw19_exe_path" ] && [ -f "$mw19_exe_path" ] ||
    die "ModernWarfare.exe was not found in \"$mw19_dir\"."
  local mw19_exe_name=${mw19_exe_path##*/}

  mw19_ensure_engine || die "Could not prepare Native Rosetta 2 + Apple GPTK 4 engine."
  mkdir -p "$mw19_prefix" "$mw19_cache" "$mw19_logs"

  unset DYLD_INSERT_LIBRARIES NOTPROTON_FRAMEGEN NOTPROTON_FRAMEGEN_EXE CX_ROOT

  export WINEPREFIX="$mw19_prefix"
  export WINELOADER="$mw19_engine/lib/wine/x86_64-unix/wine"
  export WINESERVER="$mw19_engine/bin/wineserver"
  export WINEDLLPATH="$mw19_engine/lib/wine"
  export WINEARCH=win64
  export WINEESYNC=1
  export WINEMSYNC=1
  export ROSETTA_ADVERTISE_AVX=1
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  export GST_PLUGIN_SYSTEM_PATH_1_0="$mw19_engine/lib64/gstreamer-1.0"
  export GST_PLUGIN_PATH_1_0=""
  export GST_REGISTRY_1_0="$mw19_cache/gstreamer-registry.bin"
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;discord_game_sdk=n,b;steam_api64=n,b;version=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
  export WINEDEBUG="${WINEDEBUG:--all}"

  # 1. Initialize isolated Native Rosetta 2 Wine 11.0 prefix (one-time)
  if [ ! -f "$mw19_prefix/system.reg" ] || [ ! -d "$mw19_prefix/drive_c/windows/system32" ]; then
    step "Preparing isolated Wine prefix for Call of Duty: Modern Warfare (one-time setup)"
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
      "$WINELOADER" wineboot --init < /dev/null > "$home/logs/mw19-wineboot.log" 2>&1 ||
      die "Failed to initialize Modern Warfare Wine prefix (see logs/mw19-wineboot.log)."
    "$WINESERVER" -w 2>/dev/null || true
  fi

  # Keep Documents prefix-local so macOS TCC never blocks MW2019 configs/saves
  local udir
  for udir in "$mw19_prefix/drive_c/users"/*; do
    [ -d "$udir" ] || continue
    case "${udir##*/}" in Public) continue ;; esac
    if [ -L "$udir/Documents" ]; then
      rm -f "$udir/Documents" && mkdir -p "$udir/Documents/Call of Duty Modern Warfare/players"
    elif [ ! -d "$udir/Documents" ]; then
      mkdir -p "$udir/Documents/Call of Duty Modern Warfare/players"
    else
      mkdir -p "$udir/Documents/Call of Duty Modern Warfare/players"
    fi
  done

  # Symlink user's game folder to C:\mw2019 inside the isolated prefix:
  # zero duplication, zero modification of user files, and guarantees a short
  # valid ASCII Win32 path even if macOS folders contain spaces, trailing spaces,
  # Unicode characters, or reside on external volumes.
  ln -sfn "$mw19_dir" "$mw19_prefix/drive_c/mw2019"

  # 2. Install ci.dll + GPTK 4 Windows DLLs into system32 (only when missing/changed)
  local sys32="$mw19_prefix/drive_c/windows/system32"
  mkdir -p "$sys32"
  local ci_src="$mw19_native_payload/x86_64-windows/ci.dll"
  if [ -f "$ci_src" ]; then
    cmp -s "$ci_src" "$sys32/ci.dll" 2>/dev/null || cp -f "$ci_src" "$sys32/ci.dll"
  fi
  local dll bn
  for dll in "$mw19_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$dll" ] || continue
    bn=$(basename "$dll")
    [ "$bn" = "nvngx-on-metalfx.dll" ] && continue
    cmp -s "$dll" "$sys32/$bn" 2>/dev/null || cp -f "$dll" "$sys32/$bn"
  done
  if [ -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    cmp -s "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll" 2>/dev/null ||
      cp -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
    cmp -s "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll" 2>/dev/null ||
      cp -f "$mw19_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"
  fi

  # 3. Configure Wine Mac Driver (no RetinaMode / no CaptureDisplays / no gamma hijack),
  #    DllOverrides, Windows 10 22H2 version, and 30 s TDR delay (SHA-256 cached).
  local reg_file="$mw19_prefix/drive_c/mw19-setup.reg"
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
REG
  local reg_sig
  reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" | awk '{print $1}')
  if [ "$(cat "$mw19_prefix/.sil-mw19-reg-sig" 2>/dev/null || true)" != "$reg_sig" ]; then
    WINEDEBUG="-all,+err" "$WINELOADER" regedit 'C:\mw19-setup.reg' < /dev/null >> "$home/logs/mw19-wineboot.log" 2>&1 || true
    printf '%s\n' "$reg_sig" > "$mw19_prefix/.sil-mw19-reg-sig"
  fi
  rm -f "$reg_file"

  # 4. Dynamic Apple Silicon hardware detection (M1/M2/M3/M4/M5+, Base/Pro/Max/Ultra,
  #    8 GB - 192+ GB unified RAM, display resolution & refresh rate)
  local mem_gb gpu_cores pcores cpu_brand chip_gen gpu_weight gpu_score gpu_tier
  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
  case "$mem_gb" in ''|*[!0-9]*) mem_gb=16 ;; esac
  gpu_cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null | awk -F= '/"gpu-core-count"/ {gsub(/[^0-9]/,"",$2); print $2; exit}')
  case "$gpu_cores" in ''|*[!0-9]*) gpu_cores=16 ;; esac
  pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)
  case "$pcores" in ''|*[!0-9]*) pcores=8 ;; esac
  cpu_brand=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple M1")
  chip_gen=$(printf '%s\n' "$cpu_brand" | sed -nE 's/.*Apple M([0-9]+).*/\1/p')
  case "$chip_gen" in ''|*[!0-9]*) chip_gen=1 ;; esac

  # Generation-weighted per-core GPU throughput factor (x10):
  # M1=10, M2=12, M3=14 (Dynamic Caching), M4=16, M5=19, M6+=22
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))

  # Tier 1 (<240): M1/M2/M3/M4/M5 base, M1 Pro, M2 Pro -> up to 1080p 1x
  # Tier 2 (240..419): M1 Max, M2 Max 30c, M3 Pro 18c, M4 Pro, M5 Pro -> up to 1440p 1x
  # Tier 3 (420..649): M2 Max 38c, M3/M4/M5 Max -> up to 1440p 1x, High quality
  # Tier 4 (>=650): M3/M4/M5 Max 40c+ & Ultra -> up to native 4K 1x, High quality
  if [ "$gpu_score" -ge 650 ]; then gpu_tier=4
  elif [ "$gpu_score" -ge 420 ]; then gpu_tier=3
  elif [ "$gpu_score" -ge 240 ]; then gpu_tier=2
  else gpu_tier=1; fi

  local dm_bin="$kit/tools/displaymode"
  if [ -x "$dm_bin" ]; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
    sleep 0.2
    env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
  fi
  local cur_w=1920 cur_h=1080 cur_hz=60
  if [ -x "$dm_bin" ]; then
    read -r cur_w cur_h cur_hz < <("$dm_bin" current 2>/dev/null || echo "1920 1080 60")
    case "$cur_w" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "$cur_h" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "$cur_hz" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi

  local eff_display_mode="${STEAM_MW19_DISPLAY_MODE:-${DISPLAY_MODE:-1}}"
  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ -n "${MW19_RES:-}" ]; then
    target_res="$MW19_RES"
    if [ "$target_res" != "none" ]; then
      read -r cfg_w cfg_h <<< "$target_res"
    fi
  elif [ "$eff_display_mode" = 0 ]; then
    target_res="none"
  else
    # Keep user's exact logical size at 1x on Retina displays (never downscale to 720p):
    # cap >1080p on Tier 1, >1440p on Tier 2/3, and >2160p on Tier 4.
    if [ "$gpu_tier" -lt 2 ] && [ "$cur_w" -gt 1920 ]; then
      cfg_w=1920; cfg_h=1080
    elif [ "$gpu_tier" -lt 4 ] && [ "$cur_w" -gt 2560 ]; then
      cfg_w=2560; cfg_h=1440
    elif [ "$cur_w" -gt 3840 ]; then
      cfg_w=3840; cfg_h=2160
    fi
    target_res="$cfg_w $cfg_h"
  fi

  # 5. Apply hardware-adaptive graphics/memory preset (re-tunes cleanly if hardware tier
  #    changes while preserving user edits on the same Mac) + always-enforced stability guards.
  local workers vram_scale tex_res shadow_res render_res aa_mode hw_sig
  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 6 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  [ -n "${MW19_WORKERS:-}" ] && workers="$MW19_WORKERS"

  if [ "$mem_gb" -le 12 ]; then
    vram_scale="0.55"; tex_res="2"; shadow_res="Low"; render_res="85"; aa_mode="SMAA 1x"
  elif [ "$mem_gb" -le 20 ]; then
    vram_scale="0.65"; tex_res="1"
    if [ "$gpu_cores" -le 10 ] && [ "$chip_gen" -le 2 ]; then
      shadow_res="Low"; render_res="85"; aa_mode="SMAA 1x"
    else
      shadow_res="Normal"; render_res="100"; aa_mode="SMAA T2x"
    fi
  elif [ "$mem_gb" -le 36 ]; then
    vram_scale="0.75"; render_res="100"; aa_mode="SMAA T2x"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_tier" -ge 2 ]; then
      tex_res="0"; shadow_res="High"
    elif [ "$gpu_tier" -ge 2 ]; then
      tex_res="1"; shadow_res="Normal"
    else
      tex_res="1"; shadow_res="Low"
    fi
  else
    vram_scale="0.85"; tex_res="0"; shadow_res="High"; render_res="100"; aa_mode="SMAA T2x"
  fi
  [ -n "${MW19_VRAM_SCALE:-}" ] && vram_scale="$MW19_VRAM_SCALE"

  hw_sig="mw19-v1:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p:w${workers}:${cfg_w}x${cfg_h}:${tex_res}:${shadow_res}:${render_res}"

  local pdir cfg
  for pdir in "$mw19_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/players; do
    [ -d "$pdir" ] || continue
    cfg="$pdir/config.cfg"
    if [ "${MW19_PERF_TUNE:-1}" != 0 ] && [ "$(cat "$pdir/.sil-mw19-hw-sig" 2>/dev/null || true)" != "$hw_sig" ]; then
      cat > "$pdir/adv_options.ini" <<ADVEOF
// generated by Infinity Ward
version = 1
VideoMemoryScale = $vram_scale
RendererWorkerCount = $workers
ConfigCloudStorageEnabled = 0
ADVEOF
      if [ -f "$cfg" ]; then
        /usr/bin/python3 -I - "$cfg" "$cfg_w" "$cfg_h" "$render_res" "$tex_res" "$shadow_res" "$aa_mode" <<'PY' 2>/dev/null || true
import sys
p, w, h, render_res, tex_res, shadow_res, aa_mode = sys.argv[1:8]
lines = open(p, "r", errors="replace").read().splitlines()
updates = {
    "-1492172900": "Fullscreen borderless window",
    "895653276": f"{w}x{h}",
    "-1202901244": render_res,
    "1950622058": render_res,
    "-2010075995": "TEXTURE_FILTER_ANISO16X",
    "1659218611": tex_res,
    "-1457215672": shadow_res,
    "834974127": aa_mode,
    "-2074405569": aa_mode,
    "927356470": "Enabled",
    "1847523626": "Enabled",
    "-653426476": "0_Off",
    "1389640589": "Off",
    "1607162157": "Off",
    "-1534246785": "Off",
}
out, seen = [], set()
for l in lines:
    parts = l.split(" ", 2)
    if len(parts) == 3 and parts[0] == "setcl" and parts[1] in updates:
        out.append(f'setcl {parts[1]} "{updates[parts[1]]}"')
        seen.add(parts[1])
    else:
        out.append(l)
for k, v in updates.items():
    if k not in seen:
        out.append(f'setcl {k} "{v}"')
open(p, "w").write("\n".join(out) + "\n")
PY
        printf '%s\n' "$hw_sig" > "$pdir/.sil-mw19-hw-sig"
      fi
    fi

    # Always enforce stability guards on every launch without clobbering user's quality choices:
    # - Borderless fullscreen (macOS Game Mode + clean Cmd+Tab + display stability)
    # - Tessellation Off (avoids Apple GPU Metal tessellation compiler XPC timeouts)
    # - DXR Raytracing Off (matches D3DM_SUPPORT_DXR=0)
    if [ -f "$cfg" ]; then
      /usr/bin/python3 -I - "$cfg" <<'PY' 2>/dev/null || true
import sys
p = sys.argv[1]
orig = open(p, "r", errors="replace").read()
lines = orig.splitlines()
always = {
    "-653426476": "0_Off",
    "1389640589": "Off",
    "1607162157": "Off",
    "-1534246785": "Off",
}
out = []
for l in lines:
    if l == 'setcl -1492172900 "Fullscreen"' or l == 'setcl -1492172900 "Fullscreen Borderless"':
        out.append('setcl -1492172900 "Fullscreen borderless window"')
        continue
    parts = l.split(" ", 2)
    if len(parts) == 3 and parts[0] == "setcl" and parts[1] in always:
        out.append(f'setcl {parts[1]} "{always[parts[1]]}"')
    else:
        out.append(l)
new = "\n".join(out) + ("\n" if out else "")
if new != orig:
    open(p, "w").write(new)
PY
    fi
  done

  # Clear stale Safe Mode crash markers so "Run in Safe Mode?" never blocks launch
  rm -f -- "$mw19_dir/__ModernWarfare" \
    "$mw19_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true

  # 6. Switch display to 1x target resolution BEFORE wineserver boots, with TRIPLE-REDUNDANT
  #    HiDPI auto-restore on normal quit, Cmd+Q, Stop, or crash.
  local dm_pid="" drv_name="" has_brynhildr=0
  cleanup_mw19() {
    unset DYLD_INSERT_LIBRARIES
    if [ "$has_brynhildr" = 1 ] && [ -n "$drv_name" ]; then
      "$WINELOADER" sc stop "$drv_name" >/dev/null 2>&1 || true
      sleep 0.2
    fi
    "$WINESERVER" -k 2>/dev/null || true
    # Clean prefix-local r4v3n temp extraction directory if present (never touches game files)
    rm -rf "$mw19_prefix"/drive_c/users/*/AppData/Roaming/r4v3n_steam_files 2>/dev/null || true
    rm -f -- "$mw19_dir/__ModernWarfare" \
      "$mw19_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true
    if [ -n "${dm_pid:-}" ] && kill -0 "$dm_pid" 2>/dev/null; then
      kill -TERM "$dm_pid" 2>/dev/null || true
      wait "$dm_pid" 2>/dev/null || true
    fi
    if [ -x "$dm_bin" ]; then
      pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
      local _ri
      for _ri in $(seq 1 25); do
        pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
        sleep 0.15
      done
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore >> "$home/logs/displaymode.log" 2>&1 || true
      env -u DYLD_INSERT_LIBRARIES "$dm_bin" restore-gamma 2>/dev/null || true
    fi
  }
  trap cleanup_mw19 EXIT INT TERM

  if [ -x "$dm_bin" ] && [ "$target_res" != "none" ]; then
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm_bin" $target_res $$ >> "$home/logs/displaymode.log" 2>&1 &
    dm_pid=$!
    local _dm_i
    for _dm_i in $(seq 1 30); do
      if env -u DYLD_INSERT_LIBRARIES "$dm_bin" info 2>/dev/null | grep -q 'desktop_kind=1x'; then
        break
      fi
      sleep 0.1
    done
  fi

  # 7. Start persistent wineserver and (if present in game folder) Ricochet brynhildr.sys driver
  "$WINESERVER" -p 60 2>/dev/null || true
  local bryn_path
  bryn_path=$(mw19_find_file_ci "$mw19_dir" "brynhildr.sys" 2>/dev/null || true)
  if [ -n "$bryn_path" ] && [ -f "$bryn_path" ]; then
    has_brynhildr=1
    local bryn_name=${bryn_path##*/}
    drv_name=$(mw19_detect_driver_name "$mw19_dir")
    local win_bryn="C:\\mw2019\\${bryn_name}"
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

  # 8. Export Apple GPTK 4 (D3DMetal 4) environment
  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal
  export CX_APPLEGPTK_LIBD3DSHARED_PATH="$mw19_gptk4_dir/external/libd3dshared.dylib"
  export D3DM_MTL4="${MW19_D3DM_MTL4:-0}"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${MW19_METALFX:-1}"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  if [ "${MW19_D3DM_FAST_IR:-0}" != "0" ]; then
    export D3DM_BOUNDS_CHECK="${MW19_D3DM_BOUNDS_CHECK:-0}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${MW19_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${MW19_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
    export D3DM_POSITION_INVARIANCE="${MW19_D3DM_POSITION_INVARIANCE:-0}"
    export MW19_FLUSH_FRAG_NAN="${MW19_FLUSH_FRAG_NAN:-0}"
  else
    # Fast + visually clean D3DMetal 4 profile for IW8 (MW2019):
    # - Keep heavy per-access checks OFF (D3DM_BOUNDS_CHECK=0, D3DM_SAMPLE_NAN_TO_ZERO=0,
    #   D3DM_FLUSH_POS_INF_TO_NAN=0) so GPU load and shader size stay at full fast-IR speed.
    # - Keep only the two low-cost (~1%) visual-correctness guards ON:
    #   * D3DM_POSITION_INVARIANCE=1 prevents Z-prepass vs shading Z-fighting / flickering
    #   * MW19_FLUSH_FRAG_NAN=1 (IRCompilerFlushFragmentColorNanToZero) flushes NaN fragment
    #     color outputs to 0 at shader exit, preventing black/cyan NaN blocks on faces & lights.
    export D3DM_BOUNDS_CHECK="${MW19_D3DM_BOUNDS_CHECK:-0}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${MW19_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${MW19_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
    export D3DM_POSITION_INVARIANCE="${MW19_D3DM_POSITION_INVARIANCE:-1}"
    export MW19_FLUSH_FRAG_NAN="${MW19_FLUSH_FRAG_NAN:-1}"
  fi
  unset D3DM_EXE_OVERRIDE
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${MW19_HUD:-0}}"
  export MW19_BINK_FIX="${MW19_BINK_FIX:-1}"
  export MW19_SKIP_TESS="${MW19_SKIP_TESS:-1}"

  # One-time purge of stale tessellation entries in D3DMetal's pipeline_cache.bin
  # (keeps bytecode_cache.bin, stage_cache.bin, and functions.data intact) so
  # pre-existing cached HS+DS PSOs cannot bypass D3DMStageCache::CompileHull
  # and crash MTLCompilerService.
  if [ "$MW19_SKIP_TESS" != "0" ]; then
    local d3dm_cache_root
    d3dm_cache_root="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)d3dm/ModernWarfare.exe/shaders.cache"
    if [ -d "$d3dm_cache_root" ] && [ ! -f "$d3dm_cache_root/.sil-skip-tess-v1" ]; then
      rm -f "$d3dm_cache_root"/*/pipeline_cache.bin 2>/dev/null || true
      : > "$d3dm_cache_root/.sil-skip-tess-v1" 2>/dev/null || true
    fi
  fi

  local eff_maxfps="${STEAM_MW19_MAXFPS:-${MW19_MAX_FPS:-${MAXFPS:-}}}"
  if [ -n "$eff_maxfps" ] && [ "$eff_maxfps" != "0" ] && [ "$eff_maxfps" != "auto" ]; then
    export D3DM_MAX_FPS="$eff_maxfps"
  else
    unset D3DM_MAX_FPS
  fi

  # Collect launch args dynamically
  local launch_args=() arg_line
  while IFS= read -r arg_line; do
    [ -n "$arg_line" ] && launch_args+=("$arg_line")
  done < <(mw19_detect_launch_args "$mw19_dir")
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    launch_args+=($GAME_ARGS)
  fi

  local session_log="$mw19_logs/$(date +%Y%m%dT%H%M%S)-$$.log"
  local mw19_log="$home/logs/mw19.log"
  local gptk4_ver
  gptk4_ver=$(mw19_gptk4_version)
  printf '%s\n' "--- $(date) Call of Duty: Modern Warfare (2019) [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver})] dir=$mw19_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} driver=${drv_name:-none} metalfx=${D3DM_ENABLE_METALFX} binkfix=${MW19_BINK_FIX} fastir=${MW19_D3DM_FAST_IR:-0} fragnan=${MW19_FLUSH_FRAG_NAN:-1} args=${launch_args[*]}" >> "$mw19_log"
  printf 'session log: %s\n' "$session_log" >> "$mw19_log"

  step "Launching Call of Duty: Modern Warfare (Native Rosetta 2 + Apple GPTK 4)…"
  cd "$mw19_prefix/drive_c/mw2019" || die "Could not enter Modern Warfare game folder."

  local rc=0
  if [ -f "$mw19_nop_dylib" ]; then
    DYLD_INSERT_LIBRARIES="$mw19_nop_dylib" \
      "$WINELOADER" "C:\\mw2019\\${mw19_exe_name}" "${launch_args[@]}" > "$session_log" 2>&1 || rc=$?
  else
    "$WINELOADER" "C:\\mw2019\\${mw19_exe_name}" "${launch_args[@]}" > "$session_log" 2>&1 || rc=$?
  fi

  printf 'exit rc=%s at %s\n' "$rc" "$(date)" >> "$mw19_log"
  cleanup_mw19
  trap - EXIT INT TERM

  # Exit codes 0, 137 (Cmd+Q SIGKILL), and 143 (Siliconium Stop SIGTERM) are clean exits
  if [ "$rc" -ne 0 ] && [ "$rc" -ne 137 ] && [ "$rc" -ne 143 ]; then
    die "Call of Duty: Modern Warfare exited unexpectedly (code $rc). See logs/mw19/$(basename "$session_log")."
  fi
  return 0
}

case "${1:-}" in
launch) mw19_launch ;;
stop)   mw19_stop ;;
reset)
  mw19_stop
  /bin/bash "$kit/uninstall.sh" mw19
  ;;
*)
  die "usage: mw19.sh launch | stop | reset"
  ;;
esac
