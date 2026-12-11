# Siliconium: Call of Duty: Modern Warfare (2019) Warzone via IW8-Mod, sourced
# by launch.sh.
#
# Default lane (IW8MOD_FEX=1, strictly isolated to IW8-Mod ONLY):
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
# Fallback lane (IW8MOD_FEX=0 or IW8MOD_ENGINE=rosetta):
# - Runs in prefix-iw8 + cache/iw8-engine on Rosetta 2 + CrossOver D3DMetal
#   with iw8-dwmapi.dll / iw8-hid.dll VEH shims (100% preserved).
#
# Launch arguments are read from the folder's _StartGame.bat (falling back to
# the standard IW8-Mod Warzone token if no .bat is present). The player's game
# folder is never modified.

iw8_engine="$home/cache/iw8-engine"
iw8_gptk4_dir="$home/cache/gptk4"
iw8_gptk4_fw="$iw8_gptk4_dir/D3DMetal.framework"
iw8_gptk4_engine="$home/cache/iw8-gptk4-engine"
iw8_gptk4_cache="$home/cache/iw8-gptk4"
iw8_gptk4_prefix="$home/prefix-iw8"
iw8_gptk4_logs="$home/logs/iw8-gptk4"
iw8_fex_dir="$home/cache/iw8-fex-engine"
iw8_fex_app="$iw8_fex_dir/MetalSharp-Wine.app"
iw8_fex_bin="$iw8_fex_app/Contents/MacOS/wine-linuxhost"
iw8_fex_cache="$iw8_fex_dir/linuxhost"
iw8_fex_prefix="$home/prefix-iw8-fex"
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
iw8_bat=
iw8_args=()
iw8_gptk=
iw8_has_brynhildr=0
iw8_error=

sil_iw8_has_gptk4() {
  { [ -f "$iw8_gptk4_fw/Versions/A/D3DMetal" ] || [ -f "$iw8_gptk4_fw/D3DMetal" ]; } &&
    [ -f "$iw8_gptk4_dir/external/libd3dshared.dylib" ] &&
    [ -f "$iw8_gptk4_dir/wine/x86_64-windows/d3d12.dll" ] &&
    [ -f "$kit/payload/bo7/native-wine/x86_64-unix/ntdll.so" ]
}

sil_iw8_use_gptk4() {
  [ "${IW8MOD_GPTK4:-1}" != 0 ] && [ "${IW8MOD_ENGINE:-auto}" != fex ] && sil_iw8_has_gptk4
}

sil_iw8_use_fex() {
  ! sil_iw8_use_gptk4 && [ "${IW8MOD_FEX:-1}" != 0 ] && [ "${IW8MOD_ENGINE:-fex}" != rosetta ]
}

sil_iw8_find_file_ci() {   # <dir> <filename> -> prints matching path (fast even with 50k+ .ff files)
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

# Parse _StartGame.bat (or another .bat starting ModernWarfare.exe) for the
# launch arguments IW8-Mod passes to ModernWarfare.exe.
sil_iw8_parse_bat() {   # <dir>
  local d=$1 bat parsed line
  iw8_bat=
  iw8_args=()
  iw8_has_brynhildr=0
  if sil_iw8_find_file_ci "$d" "brynhildr.sys" >/dev/null 2>&1; then
    iw8_has_brynhildr=1
  fi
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
    if grep -qiE 'brynhildr\.sys|zprx-brynhildr' "$bat" 2>/dev/null; then
      iw8_has_brynhildr=1
    fi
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

sil_iw8_use() {   # <game folder>
  local src=$1
  iw8_dir= iw8_error=
  if [ -z "$src" ] || [ ! -d "$src" ] || [ ! -f "$src/ModernWarfare.exe" ]; then
    iw8_error="Choose your Modern Warfare (2019) folder containing ModernWarfare.exe (and _StartGame.bat / version.dll)."
    return 1
  fi
  iw8_dir=$src
  sil_iw8_parse_bat "$iw8_dir"
  if sil_iw8_use_gptk4 || sil_iw8_use_fex; then
    return 0
  fi
  DISPLAY_MODE=${IW8MOD_DISPLAY_MODE:-1}
  if [ "${IW8MOD_D3DMETAL:-1}" != 0 ]; then
    if ! sil_iw8_find_gptk; then
      iw8_error="Modern Warfare (2019) requires DirectX 12 via Apple D3DMetal when FEX mode is turned off. Install CrossOver in /Applications/CrossOver.app or re-enable Fast startup via FEX + Mullion."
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
  cur_ver=$(tr -d '\r\n' < "$stamp" 2>/dev/null || true)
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

sil_iw8_fex_play() {
  local sys32 stock_dwmapi udir docs_dir pdir cfg iw8_log session_log started_at elapsed fex_pid rc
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
      rm -f "$docs_dir" && mkdir -p "$docs_dir/iw8-mod" "$docs_dir/Call of Duty Modern Warfare/players"
      if [ -f "$HOME/Documents/iw8-mod/storage.ini" ] && [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
        cp "$HOME/Documents/iw8-mod/storage.ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
      fi
    elif [ ! -d "$docs_dir" ]; then
      mkdir -p "$docs_dir/iw8-mod" "$docs_dir/Call of Duty Modern Warfare/players"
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

  iw8_fex_diskcache="$iw8_fex_dir/fex-disk-cache"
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
  iw8_shader_cache_root="$iw8_fex_dir/mullion-shader-cache"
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
  if [ "$mullion_patched_active" != 1 ] && [ -z "$(ls -A "$iw8_shader_cache" 2>/dev/null)" ]; then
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
  mem_gb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 17179869184) / 1073741824 ))
  case "$mem_gb" in ''|*[!0-9]*) mem_gb=16 ;; esac

  gpu_cores=$(ioreg -rd1 -c AGXAccelerator 2>/dev/null | awk -F= '/"gpu-core-count"/ {gsub(/[^0-9]/,"",$2); print $2; exit}')
  case "$gpu_cores" in ''|*[!0-9]*) gpu_cores=16 ;; esac

  pcores=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || sysctl -n hw.physicalcpu 2>/dev/null || echo 8)
  case "$pcores" in ''|*[!0-9]*) pcores=8 ;; esac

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
  for pdir in "$iw8_fex_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/players; do
    [ -d "$pdir" ] || continue
    cfg="$pdir/config.cfg"
    if [ "${IW8MOD_BORDERLESS:-1}" != 0 ] && [ -f "$cfg" ]; then
      /usr/bin/python3 -I -c '
import sys
p = sys.argv[1]
txt = open(p, "r", errors="replace").read()
new = txt.replace("setcl -1492172900 \"Fullscreen\"", "setcl -1492172900 \"Fullscreen borderless window\"")
new = new.replace("setcl -1492172900 \"Fullscreen Borderless\"", "setcl -1492172900 \"Fullscreen borderless window\"")
if new != txt:
    open(p, "w").write(new)
' "$cfg" 2>/dev/null || true
    fi
    if [ "${IW8MOD_PERF_TUNE:-1}" != 0 ] && [ "$(cat "$pdir/.sil-iw8-perf-v3" 2>/dev/null)" != "$hw_sig" ]; then
      cat > "$pdir/adv_options.ini" <<ADVEOF
// generated by Infinity Ward
version = 1
VideoMemoryScale = $vram_scale
RendererWorkerCount = $workers
ConfigCloudStorageEnabled = 0
ADVEOF
      if [ -f "$cfg" ]; then
        /usr/bin/python3 -I -c '
import sys
p, render_res, tex_res, shadow_res = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
lines = open(p, "r", errors="replace").read().splitlines()
updates = {
    "-1202901244": render_res,
    "1950622058": render_res,
    "-2010075995": "TEXTURE_FILTER_ANISO16X",
    "-1457215672": shadow_res,
    "927356470": "Enabled",
    "1847523626": "Enabled",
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
out, seen = [], set()
for l in lines:
    parts = l.split(" ", 2)
    if len(parts) == 3 and parts[0] == "setcl" and parts[1] in updates:
        out.append(f"setcl {parts[1]} \"{updates[parts[1]]}\"")
        seen.add(parts[1])
    else:
        out.append(l)
for k, v in updates.items():
    if k not in seen:
        out.append(f"setcl {k} \"{v}\"")
open(p, "w").write("\n".join(out) + "\n")
' "$cfg" "$render_res" "$tex_res" "$shadow_res" 2>/dev/null || true
        printf '%s\n' "$hw_sig" > "$pdir/.sil-iw8-perf-v3"
      fi
    fi
  done

  iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log"
  printf '%s\n' "--- $(date) IW8-Mod Warzone [FEX + Mullion] ($iw8_dir) hw=${mem_gb}GB/${gpu_cores}gpu/${pcores}p workers=${workers} enc=${encode_threads} vram=${max_vram_mb}MB render=${render_pct}% budget=${mullion_budget} fexpatched=${fexdarwin_patched_active} mullionpatched=${mullion_patched_active} metalfx=${IW8MOD_METALFX:-0} perf=${IW8MOD_PERF_TUNE:-1}" >> "$iw8_log"
  [ -n "$iw8_bat" ] && printf 'bat=%s args=%s\n' "$iw8_bat" "${iw8_args[*]}" >> "$iw8_log"
  if [ "$iw8_has_brynhildr" = 1 ]; then
    printf 'NOTE: brynhildr.sys (Ricochet kernel driver, MW19 v1.50+/v1.67) detected in folder; Wine/macOS cannot load Ring-0 .sys drivers.\n' >> "$iw8_log"
  fi

  # Optional extra user args from settings.conf
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  # Clear stale Safe Mode marker so "Run In Safe Mode?" never interrupts startup.
  rm -f -- "$iw8_dir/__ModernWarfare" 2>/dev/null || true

  if [ "$fexdarwin_patched_active" = 1 ]; then
    printf '==> %s\n' "Starting Modern Warfare (IW8-Mod · FEX + Mullion) - Arxan unpack takes ~1 min..."
  else
    printf '==> %s\n' "Starting Modern Warfare (IW8-Mod · FEX + Mullion) - Arxan unpack takes ~2 min..."
  fi
  started_at=$(date +%s)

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
        -- 'Z:\opt\game\ModernWarfare.exe' "${iw8_args[@]}"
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
        "$iw8_fex_bin" "$iw8_dir/ModernWarfare.exe" "${iw8_args[@]}"
    ) < /dev/null >> "$iw8_log" 2>&1 &
    fex_pid=$!
  fi

  trap 'kill -TERM "$fex_pid" 2>/dev/null || true; sleep 2; kill -KILL "$fex_pid" 2>/dev/null || true; sil_iw8_fex_stop' TERM INT
  wait "$fex_pid"
  rc=$?
  trap - TERM INT

  elapsed=$(( $(date +%s) - started_at ))
  if [ "$iw8_has_brynhildr" = 1 ] && [ "$elapsed" -lt 95 ]; then
    die "Modern Warfare (2019) v1.50+/v1.67 closed after startup because it requires Activision's Windows kernel anti-cheat driver brynhildr.sys (\\??\\Brynhildr), which macOS and Wine cannot load. Use a pre-Ricochet MW (2019) build (v1.46 or earlier, such as v1.38 or v1.44) with IW8-Mod on Mac (see logs/iw8mod.log)."
  fi
  return "$rc"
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
  local shared_lib="$iw8_gptk4_dir/external/libd3dshared.dylib"
  local sig
  sig=$({
    cat "$base/siliconium.version" 2>/dev/null || true
    cat "$iw8_gptk4_dir/VERSION" 2>/dev/null || true
    printf '%s\n%s\n' "$base" "$iw8_gptk4_dir"
    /usr/bin/shasum -a 256 \
      "$base/lib/wine/x86_64-unix/wine" \
      "$native_payload/x86_64-unix"/* \
      "$native_payload/x86_64-windows"/* \
      "$shared_lib" \
      "$iw8_gptk4_dir/wine/x86_64-windows"/*.dll 2>/dev/null || true
  } | /usr/bin/shasum -a 256 | awk '{print $1}')

  if [ -x "$iw8_gptk4_engine/lib/wine/x86_64-unix/wine" ] &&
     [ "$(cat "$iw8_gptk4_engine/.sil-iw8-gptk4-sig" 2>/dev/null || true)" = "$sig" ]; then
    return 0
  fi

  printf '==> %s\n' "Staging Native Rosetta 2 Wine 11.0 + Apple GPTK 4 engine for IW8-Mod (Warzone)"
  local stage="$iw8_gptk4_engine.tmp.$$"
  rm -rf "$stage"
  mkdir -p "$stage/lib/wine/x86_64-unix" "$stage/lib/wine/x86_64-windows" ||
    die "Could not create IW8-Mod GPTK 4 engine staging folder."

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

  rm -f "$stage/lib/wine/x86_64-unix/wine"
  cp -f "$base/lib/wine/x86_64-unix/wine" "$stage/lib/wine/x86_64-unix/wine"
  chmod 755 "$stage/lib/wine/x86_64-unix/wine"

  for f in "$native_payload/x86_64-unix"/*; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-unix/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-unix/$bn"
    chmod 755 "$stage/lib/wine/x86_64-unix/$bn"
  done
  for f in "$native_payload/x86_64-windows"/*; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-windows/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done

  for f in "$iw8_gptk4_dir/wine/x86_64-windows"/*.dll; do
    [ -f "$f" ] || continue
    bn=$(basename "$f")
    rm -f "$stage/lib/wine/x86_64-windows/$bn"
    cp -f "$f" "$stage/lib/wine/x86_64-windows/$bn"
  done
  if [ -f "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" ]; then
    rm -f "$stage/lib/wine/x86_64-windows/nvngx.dll" "$stage/lib/wine/x86_64-windows/_nvngx.dll"
    cp -f "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$stage/lib/wine/x86_64-windows/nvngx.dll"
    cp -f "$iw8_gptk4_dir/wine/x86_64-windows/nvngx-on-metalfx.dll" "$stage/lib/wine/x86_64-windows/_nvngx.dll"
  fi
  for bn in d3d10.so d3d11.so d3d12.so d3d12core.so dxgi.so nvapi64.so nvngx.so nvngx-on-metalfx.so; do
    ln -sfn "$shared_lib" "$stage/lib/wine/x86_64-unix/$bn"
  done

  xattr -dr com.apple.quarantine "$stage" 2>/dev/null || true
  printf '%s\n' "$sig" > "$stage/.sil-iw8-gptk4-sig"
  rm -rf "$iw8_gptk4_engine"
  mv -f "$stage" "$iw8_gptk4_engine" || { rm -rf "$stage"; die "Could not finalize IW8-Mod GPTK 4 engine."; }
  return 0
}

sil_iw8_gptk4_play() {
  if [ ! -f "/Library/Apple/usr/libexec/oah/libRosettaRuntime" ]; then
    die "Rosetta 2 is required for Native Apple GPTK 4 mode. Install Rosetta 2 or turn off Native Rosetta 2 + Apple GPTK 4 in Fixes to use FEX + Mullion."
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
  export WINEDLLOVERRIDES="winemenubuilder.exe=d;dxdiag.exe=d;ci=n;version=n,b;discord_game_sdk=n,b;steam_api64=n,b;nvapi64,nvngx,_nvngx=b;d3d12,d3d12core,d3d11,dxgi=b"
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
      rm -f "$docs_dir" && mkdir -p "$docs_dir/iw8-mod" "$docs_dir/Call of Duty Modern Warfare/players"
      if [ -f "$HOME/Documents/iw8-mod/storage.ini" ] && [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
        cp "$HOME/Documents/iw8-mod/storage.ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
      fi
    else
      mkdir -p "$docs_dir/iw8-mod" "$docs_dir/Call of Duty Modern Warfare/players"
    fi
  done

  ln -sfn "$iw8_dir" "$iw8_gptk4_prefix/drive_c/iw8mod"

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
  local ci_src="$kit/payload/bo7/native-wine/x86_64-windows/ci.dll"
  [ -f "$ci_src" ] && { cmp -s "$ci_src" "$sys32/ci.dll" 2>/dev/null || cp -f "$ci_src" "$sys32/ci.dll"; }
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
REG
  local reg_sig
  reg_sig=$(/usr/bin/shasum -a 256 "$reg_file" | awk '{print $1}')
  if [ "$(cat "$iw8_gptk4_prefix/.sil-iw8-gptk4-reg-sig" 2>/dev/null || true)" != "$reg_sig" ]; then
    WINEDEBUG="-all,+err" "$WINELOADER" regedit 'C:\iw8-gptk4-setup.reg' < /dev/null >> "$home/logs/iw8mod-gptk4-wineboot.log" 2>&1 || true
    printf '%s\n' "$reg_sig" > "$iw8_gptk4_prefix/.sil-iw8-gptk4-reg-sig"
  fi
  rm -f "$reg_file"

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
  if [ "$chip_gen" -ge 6 ]; then gpu_weight=22
  elif [ "$chip_gen" -eq 5 ]; then gpu_weight=19
  elif [ "$chip_gen" -eq 4 ]; then gpu_weight=16
  elif [ "$chip_gen" -eq 3 ]; then gpu_weight=14
  elif [ "$chip_gen" -eq 2 ]; then gpu_weight=12
  else gpu_weight=10; fi
  gpu_score=$(( gpu_cores * gpu_weight ))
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

  local target_res="" cfg_w="$cur_w" cfg_h="$cur_h"
  if [ "${IW8MOD_DISPLAY_MODE:-1}" = 0 ]; then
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

  local workers vram_scale tex_res shadow_res render_res hw_sig
  if [ "$pcores" -ge 12 ]; then workers=8
  elif [ "$pcores" -ge 8 ]; then workers=6
  elif [ "$pcores" -ge 6 ]; then workers=4
  elif [ "$pcores" -ge 4 ]; then workers=3
  else workers=2; fi
  [ -n "${IW8MOD_WORKERS:-}" ] && workers="$IW8MOD_WORKERS"
  if [ "$mem_gb" -le 12 ]; then vram_scale="0.55"; tex_res="2"; shadow_res="Low"; render_res="85"
  elif [ "$mem_gb" -le 20 ]; then
    vram_scale="0.65"; tex_res="1"
    if [ "$gpu_cores" -le 10 ] && [ "$chip_gen" -le 2 ]; then shadow_res="Low"; render_res="85"
    else shadow_res="Normal"; render_res="100"; fi
  elif [ "$mem_gb" -le 36 ]; then
    vram_scale="0.75"; render_res="100"
    if [ "$mem_gb" -ge 32 ] && [ "$gpu_tier" -ge 2 ]; then tex_res="0"; shadow_res="High"
    else tex_res="1"; shadow_res="Normal"; fi
  else vram_scale="0.85"; tex_res="0"; shadow_res="High"; render_res="100"; fi
  hw_sig="iw8-gptk4-v1:M${chip_gen}:${mem_gb}g:${gpu_cores}g:t${gpu_tier}:${pcores}p:w${workers}:${cfg_w}x${cfg_h}:${tex_res}:${shadow_res}:${render_res}"

  local pdir cfg
  for pdir in "$iw8_gptk4_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/players; do
    [ -d "$pdir" ] || continue
    cfg="$pdir/config.cfg"
    if [ "${IW8MOD_PERF_TUNE:-1}" != 0 ] && [ "$(cat "$pdir/.sil-iw8-gptk4-hw" 2>/dev/null || true)" != "$hw_sig" ]; then
      cat > "$pdir/adv_options.ini" <<ADVEOF
// generated by Infinity Ward
version = 1
VideoMemoryScale = $vram_scale
RendererWorkerCount = $workers
ConfigCloudStorageEnabled = 0
ADVEOF
      if [ -f "$cfg" ]; then
        /usr/bin/python3 -I - "$cfg" "$cfg_w" "$cfg_h" "$render_res" "$tex_res" "$shadow_res" <<'PY' 2>/dev/null || true
import sys
p, w, h, render_res, tex_res, shadow_res = sys.argv[1:7]
lines = open(p, "r", errors="replace").read().splitlines()
updates = {
    "-1492172900": "Fullscreen borderless window",
    "895653276": f"{w}x{h}",
    "-1202901244": render_res,
    "1950622058": render_res,
    "-2010075995": "TEXTURE_FILTER_ANISO16X",
    "1659218611": tex_res,
    "-1457215672": shadow_res,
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
        printf '%s\n' "$hw_sig" > "$pdir/.sil-iw8-gptk4-hw"
      fi
    fi
    if [ "${IW8MOD_BORDERLESS:-1}" != 0 ] && [ -f "$cfg" ]; then
      /usr/bin/python3 -I - "$cfg" <<'PY' 2>/dev/null || true
import sys
p = sys.argv[1]
orig = open(p, "r", errors="replace").read()
new = orig.replace('setcl -1492172900 "Fullscreen"', 'setcl -1492172900 "Fullscreen borderless window"')
new = new.replace('setcl -1492172900 "Fullscreen Borderless"', 'setcl -1492172900 "Fullscreen borderless window"')
if new != orig:
    open(p, "w").write(new)
PY
    fi
  done

  rm -f -- "$iw8_dir/__ModernWarfare" \
    "$iw8_gptk4_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true

  local dm_pid="" drv_name="" has_bryn=0
  cleanup_iw8_gptk4() {
    unset DYLD_INSERT_LIBRARIES
    if [ "$has_bryn" = 1 ] && [ -n "$drv_name" ]; then
      "$WINELOADER" sc stop "$drv_name" >/dev/null 2>&1 || true
      sleep 0.2
    fi
    "$WINESERVER" -k 2>/dev/null || true
    rm -f -- "$iw8_dir/__ModernWarfare" \
      "$iw8_gptk4_prefix"/drive_c/users/*/Documents/"Call of Duty Modern Warfare"*/report/~crash 2>/dev/null || true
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
  trap cleanup_iw8_gptk4 EXIT INT TERM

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

  "$WINESERVER" -p 60 2>/dev/null || true
  local bryn_path
  bryn_path=$(sil_iw8_find_file_ci "$iw8_dir" "brynhildr.sys" 2>/dev/null || true)
  if [ -n "$bryn_path" ] && [ -f "$bryn_path" ]; then
    has_bryn=1
    drv_name="atvi-brynhildr_steam_iw8"
    local bdata
    bdata=$(sil_iw8_find_file_ci "$iw8_dir" "bootstrap.data.bin" 2>/dev/null || true)
    if [ -n "$bdata" ] && [ -f "$bdata" ]; then
      local parsed_drv
      parsed_drv=$(/usr/bin/strings "$bdata" 2>/dev/null | grep -oE 'atvi-brynhildr[A-Za-z0-9_-]*' | head -1 || true)
      [ -n "$parsed_drv" ] && drv_name="$parsed_drv"
    fi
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
  export D3DM_MTL4="${IW8MOD_D3DM_MTL4:-0}"
  export D3DM_SUPPORT_DXR="${D3DM_SUPPORT_DXR:-0}"
  export D3DM_ENABLE_METALFX="${IW8MOD_METALFX:-1}"
  export D3DM_NVNGX_PATH="C:\\windows\\system32"
  if [ "${IW8MOD_D3DM_FAST_IR:-0}" != "0" ]; then
    export D3DM_BOUNDS_CHECK="${IW8MOD_D3DM_BOUNDS_CHECK:-0}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
    export D3DM_POSITION_INVARIANCE="${IW8MOD_D3DM_POSITION_INVARIANCE:-0}"
    export MW19_FLUSH_FRAG_NAN="${MW19_FLUSH_FRAG_NAN:-0}"
  else
    export D3DM_BOUNDS_CHECK="${IW8MOD_D3DM_BOUNDS_CHECK:-0}"
    export D3DM_SAMPLE_NAN_TO_ZERO="${IW8MOD_D3DM_SAMPLE_NAN_TO_ZERO:-0}"
    export D3DM_FLUSH_POS_INF_TO_NAN="${IW8MOD_D3DM_FLUSH_POS_INF_TO_NAN:-0}"
    export D3DM_POSITION_INVARIANCE="${IW8MOD_D3DM_POSITION_INVARIANCE:-1}"
    export MW19_FLUSH_FRAG_NAN="${MW19_FLUSH_FRAG_NAN:-1}"
  fi
  unset D3DM_EXE_OVERRIDE
  export MTL_HUD_ENABLED="${MTL_HUD_ENABLED:-${IW8MOD_HUD:-0}}"
  export MW19_BINK_FIX="${IW8MOD_BINK_FIX:-1}"
  export MW19_SKIP_TESS="${IW8MOD_SKIP_TESS:-1}"
  if [ "$MW19_SKIP_TESS" != "0" ]; then
    local iw8_d3dm_cache
    iw8_d3dm_cache="$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || true)d3dm/ModernWarfare.exe/shaders.cache"
    if [ -d "$iw8_d3dm_cache" ] && [ ! -f "$iw8_d3dm_cache/.sil-skip-tess-v1" ]; then
      rm -f "$iw8_d3dm_cache"/*/pipeline_cache.bin 2>/dev/null || true
      : > "$iw8_d3dm_cache/.sil-skip-tess-v1" 2>/dev/null || true
    fi
  fi

  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  local iw8_log="$home/logs/iw8mod.log"
  log_cap "$iw8_log" 2>/dev/null || true
  local session_log="$iw8_gptk4_logs/$(date +%Y%m%dT%H%M%S)-$$.log"
  local gptk4_ver
  gptk4_ver=$(tr -d '\r\n' < "$iw8_gptk4_dir/VERSION" 2>/dev/null || echo "D3DMetal-4")
  printf '%s\n' "--- $(date) IW8-Mod (Warzone) [Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 (${gptk4_ver})] dir=$iw8_dir res=${target_res} hw=M${chip_gen}/${mem_gb}GB/${gpu_cores}gpu(T${gpu_tier})/${pcores}p workers=${workers} vram=${vram_scale} metalfx=${D3DM_ENABLE_METALFX} binkfix=${MW19_BINK_FIX} args=${iw8_args[*]}" >> "$iw8_log"
  printf 'session log: %s\n' "$session_log" >> "$iw8_log"

  printf '==> %s\n' "Starting MW2019 Warzone (IW8-Mod · Native Rosetta 2 + Apple GPTK 4)…"
  local nop_dylib="$kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"
  local rc=0
  cd "$iw8_gptk4_prefix/drive_c/iw8mod" || die "Could not enter IW8-Mod game folder."
  if [ "${IW8MOD_NOP_FIX:-1}" != 0 ] && [ -f "$nop_dylib" ]; then
    DYLD_INSERT_LIBRARIES="$nop_dylib" \
      "$WINELOADER" "C:\\iw8mod\\ModernWarfare.exe" "${iw8_args[@]}" > "$session_log" 2>&1 || rc=$?
  else
    "$WINELOADER" "C:\\iw8mod\\ModernWarfare.exe" "${iw8_args[@]}" > "$session_log" 2>&1 || rc=$?
  fi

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
  local sys32 dll iw8_wine iw8_log overrides started_at elapsed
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
      rm -f "$docs_dir" && mkdir -p "$docs_dir/iw8-mod" "$docs_dir/Call of Duty Modern Warfare/players"
      if [ -f "$HOME/Documents/iw8-mod/storage.ini" ] && [ ! -f "$docs_dir/iw8-mod/storage.ini" ]; then
        cp "$HOME/Documents/iw8-mod/storage.ini" "$docs_dir/iw8-mod/storage.ini" 2>/dev/null || true
      fi
    elif [ ! -d "$docs_dir" ]; then
      mkdir -p "$docs_dir/iw8-mod" "$docs_dir/Call of Duty Modern Warfare/players"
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
  if [ "$iw8_has_brynhildr" = 1 ]; then
    printf 'NOTE: brynhildr.sys (Ricochet kernel driver, MW19 v1.50+/v1.67) detected in folder; Wine/macOS cannot load Ring-0 .sys drivers.\n' >> "$iw8_log"
  fi

  # Optional extra user args from settings.conf
  if [ -n "${GAME_ARGS:-}" ]; then
    # shellcheck disable=SC2206
    iw8_args+=($GAME_ARGS)
  fi

  # Clear stale Safe Mode marker left after an abrupt exit so "Run In Safe Mode?"
  # never interrupts startup.
  rm -f -- "$iw8_dir/__ModernWarfare" 2>/dev/null || true

  printf '==> %s\n' "Starting Modern Warfare (IW8-Mod · Warzone) — Arxan unpack takes ~8-10 min on Apple silicon..."
  started_at=$(date +%s)
  (cd "$iw8_dir" && "$iw8_wine" ModernWarfare.exe "${iw8_args[@]}" >> "$iw8_log" 2>&1)
  local rc=$?
  elapsed=$(( $(date +%s) - started_at ))

  "$WINESERVER" -k 2>/dev/null || true
  "$WINESERVER" -w 2>/dev/null || true

  if [ "$iw8_has_brynhildr" = 1 ] && [ "$elapsed" -lt 95 ]; then
    die "Modern Warfare (2019) v1.50+/v1.67 closed after startup because it requires Activision's Windows kernel anti-cheat driver brynhildr.sys (\\??\\Brynhildr), which macOS and Wine cannot load. Use a pre-Ricochet MW (2019) build (v1.46 or earlier, such as v1.38 or v1.44) with IW8-Mod on Mac (see logs/iw8mod.log)."
  fi
  return "$rc"
}
