#!/bin/bash
# Isolated headless regression test for Shared CrossArchitecture Engine Base Deduplication.
# Verifies:
#   1. Single shared base extraction + multi-game reuse with tarball deleted (zero re-extraction)
#   2. Disk footprint drop (>90% reduction per game engine vs shared base)
#   3. Zero shared-base mutation across GPTK4 staging, SDL2 winebus restore, and MW19 bspatch
#   4. crossarch-overlay.sh stage-name allowlist + strict [[ ! -L $target ]] protection
#   5. Concurrent shlock serialization + dead-PID stale lock reclamation
#   6. Atomic recovery from interrupted base swap (.old -> live)
#   7. Legacy full-engine migration on relaunch without touching prefixes or saves
#   8. uninstall.sh shared-base protection (preserve while siblings exist, clean on last / all)
#   9. All 7 DX12 launchers wired to sil_ca_engine_layout_ok + sil_ca_stage_shared_engine
#
# Never touches ~/Library/Application Support/Siliconium, /Applications, or any GUI.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/crossarch-shared-base.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# Syntax-check all modified scripts first.
for f in \
  "$kit/tools/crossarch-engine.sh" \
  "$kit/tools/crossarch-overlay.sh" \
  "$kit/tools/iw8mod.sh" \
  "$kit/mw19.sh" \
  "$kit/tools/bo6-crossarch.sh" \
  "$kit/bo7-kronos.sh" \
  "$kit/tools/coldwar-crossarch.sh" \
  "$kit/mw4.sh" \
  "$kit/iw-dx12.sh" \
  "$kit/uninstall.sh"; do
  bash -n "$f"
done

# Extract the real overlaid ntoskrnl.exe from crossarch-overlay.tar.xz so MW19's
# real bspatch + SHA-256 checks run authentically in this test.
real_ntoskrnl="$tmp/real-ntoskrnl.exe"
/usr/bin/tar -xOJf "$kit/payload/bo7/crossarch-overlay.tar.xz" "./lib/wine/aarch64-windows/ntoskrnl.exe" > "$real_ntoskrnl"

# Build an isolated fixture kit with a controllable crossarch-overlay.sh hook.
fkit="$tmp/kit"
mkdir -p "$fkit/tools" "$fkit/payload/bo7" "$fkit/payload/mw19"
for t in crossarch-engine.sh digest.sh engine-swap.sh crossarch-controllers.sh \
         dx12-common.sh dx12-display.sh bo6-crossarch.sh mw19-wine-context.sh \
         iw8-crossarch-abi.sh migrate.sh steam-copy.sh; do
  cp "$kit/tools/$t" "$fkit/tools/$t"
done
cp "$kit/uninstall.sh" "$fkit/uninstall.sh"
cp "$kit/payload/mw19/wine-arm64ec-guest-context.bsdiff" "$fkit/payload/mw19/"
printf 'fixture-overlay-v1\n' > "$fkit/payload/bo7/crossarch-overlay.tar.xz"
chmod 755 "$fkit/uninstall.sh"

# Fixture crossarch-overlay.sh: enforces the exact same stage-dir rule as the real
# script, records each invocation, optionally sleeps (for race test), and verifies
# target files are non-symlink regular files.
cat > "$fkit/tools/crossarch-overlay.sh" <<'OVERLAY'
#!/bin/bash
set -euo pipefail
overlay=$1
top=${2%/}
stage=${top%/*}
[[ ( ${stage##*/} == *-crossarch-engine.tmp.?????? || ${stage##*/} == crossarch-base-*.tmp.?????? ) && ! -L $stage &&
   ${top##*/} != . && ${top##*/} != .. && -d $top && ! -L $top ]] || {
  echo "CrossArchitecture overlay: expected a temporary CrossArchitecture engine" >&2
  exit 1
}
[ -n "${FIXTURE_OVERLAY_DELAY:-}" ] && sleep "$FIXTURE_OVERLAY_DELAY"
[ -n "${FIXTURE_OVERLAY_LOG:-}" ] && printf 'run:%s\n' "$$" >> "$FIXTURE_OVERLAY_LOG"
# Verify target files are real non-symlinks before replacing.
for rel in bin/wineserver lib/wine/aarch64-unix/winebus.so lib/wine/aarch64-windows/ntdll.dll; do
  t="$top/$rel"
  [[ ! -L "$t" ]] || { echo "CrossArchitecture overlay: invalid overlay destination" >&2; exit 1; }
done
# Simulate overlay stripping SDL2 from winebus.so so sil_ca_restore_sdl_winebus is exercised.
printf 'OVERLAY_NO_SDL_WINEBUS\n' > "$top/lib/wine/aarch64-unix/winebus.so"
printf 'OVERLAY_NTDLL_PE\n' > "$top/lib/wine/aarch64-windows/ntdll.dll"
OVERLAY
chmod 755 "$fkit/tools/crossarch-overlay.sh"

# Build a synthetic Wine 12 ARM64 tarball with multi-MB read-only assets so disk
# deduplication is measurably proven via `du -sk`.
tar_src="$tmp/wine-src"
wine_root="$tar_src/wine-macfixes-11.23-build8-macos-arm64"
mkdir -p "$wine_root/bin" \
         "$wine_root/lib/dxmt" \
         "$wine_root/lib/GStreamer.framework/Versions/1.0" \
         "$wine_root/lib/wine/aarch64-unix/wine.app/Contents/MacOS" \
         "$wine_root/lib/wine/aarch64-windows" \
         "$wine_root/lib/wine/i386-windows" \
         "$wine_root/share/wine/nls"

cat > "$wine_root/bin/wine" <<'WINE'
#!/bin/sh
echo "wine-12.0-rc2-fixture"
WINE
cat > "$wine_root/bin/wineserver" <<'WS'
#!/bin/sh
exit 0
WS
chmod 755 "$wine_root/bin/wine" "$wine_root/bin/wineserver"
ln -s wine "$wine_root/bin/wineboot"
printf 'stock-winebus SDL_Init libSDL2-2.0.0.dylib\n' > "$wine_root/lib/wine/aarch64-unix/winebus.so"
printf 'stock-ntdll-so\n' > "$wine_root/lib/wine/aarch64-unix/ntdll.so"
printf 'wine-app-bin\n' > "$wine_root/lib/wine/aarch64-unix/wine.app/Contents/MacOS/wine"
printf 'stock-ntdll-pe\n' > "$wine_root/lib/wine/aarch64-windows/ntdll.dll"
printf 'stock-kernel32-pe\n' > "$wine_root/lib/wine/aarch64-windows/kernel32.dll"
printf 'stock-d3d12-pe\n' > "$wine_root/lib/wine/aarch64-windows/d3d12.dll"
printf 'stock-nvngx-pe\n' > "$wine_root/lib/wine/aarch64-windows/nvngx.dll"
printf 'stock-nvngx-pe\n' > "$wine_root/lib/wine/aarch64-windows/_nvngx.dll"
cp "$real_ntoskrnl" "$wine_root/lib/wine/aarch64-windows/ntoskrnl.exe"
printf 'stock-bcrypt-i386\n' > "$wine_root/lib/wine/i386-windows/bcrypt.dll"
printf 'stock-user32-i386\n' > "$wine_root/lib/wine/i386-windows/user32.dll"
printf 'GPL-2.0\n' > "$wine_root/LICENSES"
printf '{"version":"fixture"}\n' > "$wine_root/BUILD-INFO.json"
# Heavy read-only payloads (~12 MB total; compressible zeros compress tiny in tar.xz
# while occupying full real disk blocks when unpacked).
dd if=/dev/zero of="$wine_root/share/wine/nls/big-nls.dat" bs=1048576 count=5 2>/dev/null
dd if=/dev/zero of="$wine_root/lib/GStreamer.framework/Versions/1.0/GStreamer" bs=1048576 count=4 2>/dev/null
dd if=/dev/zero of="$wine_root/lib/dxmt/dxmt-core.bin" bs=1048576 count=2 2>/dev/null
dd if=/dev/zero of="$wine_root/lib/libSDL2-2.0.0.dylib" bs=1048576 count=1 2>/dev/null

wine_tar="$tmp/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
/usr/bin/tar -cJf "$wine_tar" -C "$tar_src" "wine-macfixes-11.23-build8-macos-arm64"
wine_sha=$(/usr/bin/shasum -a 256 < "$wine_tar" | awk '{print $1}')
wine_ver="wine-macfixes-11.23-build8-macos-arm64"
overlay="$fkit/payload/bo7/crossarch-overlay.tar.xz"

# Build a fake user-imported GPTK 4 directory inside an isolated SIL_HOME.
home="$tmp/sil-home"
gptk="$home/cache/gptk4"
mkdir -p "$home/cache/bo7-crossarch-downloads" "$home/logs" \
         "$gptk/D3DMetal.framework/Versions/A" \
         "$gptk/CrossArchitecture.framework/Versions/A" \
         "$gptk/external" "$gptk/wine/aarch64-unix" "$gptk/wine/aarch64-windows"
printf 'D3DMetal-4.0b4\n' > "$gptk/VERSION"
printf 'gptk4-d3dmetal\n' > "$gptk/D3DMetal.framework/Versions/A/D3DMetal"
printf 'gptk4-ca-bin\n' > "$gptk/CrossArchitecture.framework/Versions/A/CrossArchitecture"
printf 'gptk4-d3dshared\n' > "$gptk/external/libd3dshared.dylib"
printf 'gptk4-libca-so\n' > "$gptk/wine/aarch64-unix/libcrossarchitecture.so"
for dll in libcrossarchitecture.dll dxgi.dll d3d12.dll d3d12core.dll nvapi64.dll nvngx-on-metalfx.dll; do
  printf 'gptk4-%s\n' "$dll" > "$gptk/wine/aarch64-windows/$dll"
done
cp "$wine_tar" "$home/cache/bo7-crossarch-downloads/$wine_ver.tar.xz"

# Snapshot every regular file + symlink target in a directory for immutability assertions.
snapshot_tree() {   # <dir>
  (
    cd "$1"
    /usr/bin/find . -type f -print0 | LC_ALL=C sort -z | xargs -0 /usr/bin/shasum -a 256
    /usr/bin/find . -type l -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' l; do
      printf 'LINK %s -> %s\n' "$l" "$(readlink "$l")"
    done
  )
}

# ==============================================================================
# TEST 1 & 2: Single shared base extraction, tarball-free reuse & disk size drop
# ==============================================================================
(
  kit="$fkit"
  . "$kit/tools/digest.sh"
  . "$kit/tools/engine-swap.sh"
  . "$kit/tools/crossarch-controllers.sh"
  . "$kit/tools/crossarch-engine.sh"

  export FIXTURE_OVERLAY_LOG="$tmp/overlay-runs-1.log"
  : > "$FIXTURE_OVERLAY_LOG"

  stage1=$(mktemp -d "$home/cache/bo6-crossarch-engine.tmp.XXXXXX")
  top1=$(sil_ca_stage_shared_engine "$home" "$home/cache/bo7-crossarch-downloads/$wine_ver.tar.xz" "" \
    "https://invalid.local/unused.tar.xz" "$wine_ver" "$wine_sha" "$overlay" "$stage1" "Fixture")
  sil_ca_link_gptk4_runtime "$top1" "$gptk"
  printf 'sig-bo6\n' > "$top1/.sil-bo6-ca-sig"
  sil_ca_swap_engine "$home/cache/bo6-crossarch-engine" "$top1" ".sil-bo6-ca-sig" "bin/wine"
  rm -rf "$stage1"

  base_key=$(sil_ca_shared_base_key "$wine_ver" "$overlay")
  base_dir="$home/cache/crossarch-base/$base_key"
  [ ! -L "$base_dir" ] && [ -d "$base_dir" ]
  [ -s "$base_dir/.sil-base-sig" ]
  [ "$(wc -l < "$FIXTURE_OVERLAY_LOG" | tr -d ' ')" -eq 1 ]
  # SDL2 winebus.so MUST have been restored in the shared base.
  sil_ca_verify_winebus_sdl "$base_dir"

  # Delete the cached tar.xz completely; Games 2 and 3 MUST still stage cleanly
  # from the verified shared base with zero download and zero re-extraction!
  rm -f "$home/cache/bo7-crossarch-downloads/$wine_ver.tar.xz"

  for game in mw4 bo7; do
    st=$(mktemp -d "$home/cache/${game}-crossarch-engine.tmp.XXXXXX")
    tp=$(sil_ca_stage_shared_engine "$home" "$home/cache/bo7-crossarch-downloads/$wine_ver.tar.xz" "" \
      "https://invalid.local/must-not-download.tar.xz" "$wine_ver" "$wine_sha" "$overlay" "$st" "Fixture")
    sil_ca_link_gptk4_runtime "$tp" "$gptk"
    printf 'sig-%s\n' "$game" > "$tp/.sil-ca-sig"
    sil_ca_swap_engine "$home/cache/${game}-crossarch-engine" "$tp" ".sil-ca-sig" "bin/wine"
    rm -rf "$st"
  done

  # Overlay ran EXACTLY once across 3 games.
  [ "$(wc -l < "$FIXTURE_OVERLAY_LOG" | tr -d ' ')" -eq 1 ]

  # Verify per-game layout invariants on all 3 games.
  for game in bo6 mw4 bo7; do
    eng="$home/cache/${game}-crossarch-engine"
    [ ! -L "$eng" ] && [ -d "$eng" ]
    [ ! -L "$eng/bin" ] && [ -x "$eng/bin/wine" ] && [ -x "$eng/bin/wineserver" ]
    [ -L "$eng/bin/wineboot" ] && [ "$(readlink "$eng/bin/wineboot")" = "wine" ]
    [ ! -L "$eng/lib/wine/aarch64-unix" ] && [ -d "$eng/lib/wine/aarch64-unix/wine.app" ]
    [ ! -L "$eng/lib/wine/aarch64-windows" ] && [ ! -L "$eng/lib/wine/i386-windows" ]
    [ -L "$eng/share" ] && [ -d "$eng/share" ]
    [ -L "$eng/lib/GStreamer.framework" ] && [ -d "$eng/lib/GStreamer.framework" ]
    [ -L "$eng/lib/dxmt" ] && [ -d "$eng/lib/dxmt" ]
    [ -L "$eng/lib/libSDL2-2.0.0.dylib" ] && [ -f "$eng/lib/libSDL2-2.0.0.dylib" ]
    [ -L "$eng/lib/wine/aarch64-windows/kernel32.dll" ]
    [ -L "$eng/lib/wine/i386-windows/bcrypt.dll" ]
    # GPTK 4 DLLs MUST be real per-game regular files (never symlinks into base!).
    for dll in d3d12.dll dxgi.dll d3d12core.dll libcrossarchitecture.dll nvngx.dll _nvngx.dll; do
      [ -f "$eng/lib/wine/aarch64-windows/$dll" ] && [ ! -L "$eng/lib/wine/aarch64-windows/$dll" ]
    done
    [ "$(cat "$eng/.sil-ca-base")" = "$base_key" ]
    sil_ca_engine_layout_ok "$eng" "$home" "$wine_ver" "$wine_sha" "$overlay"
  done

  # Measure true disk usage via du -sk (never follows symlinks).
  base_kb=$(/usr/bin/du -sk "$base_dir" | awk '{print $1}')
  [ "$base_kb" -ge 10000 ]
  for game in bo6 mw4 bo7; do
    eng_kb=$(/usr/bin/du -sk "$home/cache/${game}-crossarch-engine" | awk '{print $1}')
    if [ $((eng_kb * 10)) -ge "$base_kb" ]; then
      printf 'FAIL: %s engine (%s KB) is not <10%% of shared base (%s KB)\n' "$game" "$eng_kb" "$base_kb" >&2
      exit 1
    fi
  done
  echo "PASS 1-2: single base extraction (${base_kb} KB), zero re-extraction without tarball, per-game engine ${eng_kb} KB (<10%)"
)

# ==============================================================================
# TEST 3: Zero shared-base mutation across GPTK4 + SDL2 restore + MW19 bspatch
# ==============================================================================
(
  kit="$fkit"
  . "$kit/tools/digest.sh"
  . "$kit/tools/engine-swap.sh"
  . "$kit/tools/crossarch-controllers.sh"
  . "$kit/tools/crossarch-engine.sh"
  . "$kit/tools/mw19-wine-context.sh"

  base_key=$(sil_ca_shared_base_key "$wine_ver" "$overlay")
  base_dir="$home/cache/crossarch-base/$base_key"
  snapshot_tree "$base_dir" > "$tmp/base-before.snap"

  # Stage MW19 with private ntoskrnl.exe, apply REAL bspatch, stage GPTK 4 DLLs
  # (including overwriting d3d12.dll, nvngx.dll, _nvngx.dll which exist in base),
  # and verify base is byte-for-byte identical afterward!
  stage_mw19=$(mktemp -d "$home/cache/mw19-crossarch-engine.tmp.XXXXXX")
  top_mw19=$(sil_ca_stage_shared_engine "$home" "$home/cache/bo7-crossarch-downloads/$wine_ver.tar.xz" "" \
    "https://invalid.local/unused.tar.xz" "$wine_ver" "$wine_sha" "$overlay" "$stage_mw19" "Fixture" \
    "lib/wine/aarch64-windows/ntoskrnl.exe")
  [ -f "$top_mw19/lib/wine/aarch64-windows/ntoskrnl.exe" ] && [ ! -L "$top_mw19/lib/wine/aarch64-windows/ntoskrnl.exe" ]
  sil_mw19_stage_wine_context "$top_mw19" "$kit/payload/mw19/wine-arm64ec-guest-context.bsdiff"
  sil_mw19_kernel_matches "$top_mw19" "$sil_mw19_context_kernel"
  sil_ca_link_gptk4_runtime "$top_mw19" "$gptk"
  printf 'sig-mw19\n' > "$top_mw19/.sil-mw19-ca-sig"
  sil_ca_swap_engine "$home/cache/mw19-crossarch-engine" "$top_mw19" ".sil-mw19-ca-sig" "bin/wine"
  rm -rf "$stage_mw19"

  # Base ntoskrnl.exe MUST still be the original unpatched hash, while MW19 has the patched hash!
  [ "$(sil_digest_file "$base_dir/lib/wine/aarch64-windows/ntoskrnl.exe")" = "$sil_mw19_original_kernel" ]
  sil_mw19_kernel_matches "$home/cache/mw19-crossarch-engine" "$sil_mw19_context_kernel"
  # Base nvngx.dll / _nvngx.dll / d3d12.dll MUST still have stock bytes (not GPTK 4 bytes!).
  grep -Fxq 'stock-d3d12-pe' "$base_dir/lib/wine/aarch64-windows/d3d12.dll"
  grep -Fxq 'stock-nvngx-pe' "$base_dir/lib/wine/aarch64-windows/nvngx.dll"
  grep -Fxq 'stock-nvngx-pe' "$base_dir/lib/wine/aarch64-windows/_nvngx.dll"
  # Base GStreamer.framework MUST still be intact.
  [ -f "$base_dir/lib/GStreamer.framework/Versions/1.0/GStreamer" ]

  snapshot_tree "$base_dir" > "$tmp/base-after.snap"
  diff -u "$tmp/base-before.snap" "$tmp/base-after.snap"
  echo "PASS 3: zero shared-base mutation verified byte-for-byte after MW19 bspatch and GPTK 4 staging"
)

# ==============================================================================
# TEST 4: crossarch-overlay.sh strict [[ ! -L $target ]] & stage-name checks
# ==============================================================================
(
  real_ov="$kit/tools/crossarch-overlay.sh"
  # Static invariant: strict symlink rejection on overlay targets MUST stay intact.
  grep -Fq '[[ -f $file && ! -L $file && ! -L $target && ! -d $target ]]' "$real_ov"
  grep -Fq 'crossarch-base-*.tmp.??????' "$real_ov"
  grep -Fq '*-crossarch-engine.tmp.??????' "$real_ov"

  # Negative runtime check: reject arbitrary (non-temp) staging directory names.
  bad_dir="$tmp/not-a-stage/wine"
  mkdir -p "$bad_dir/bin" "$bad_dir/lib/wine/aarch64-unix" "$bad_dir/lib/wine/aarch64-windows" "$bad_dir/lib/wine/i386-windows"
  if /bin/bash "$real_ov" "$kit/payload/bo7/crossarch-overlay.tar.xz" "$bad_dir" 2>"$tmp/ov.err"; then
    echo "FAIL: crossarch-overlay.sh accepted non-temp stage directory" >&2
    exit 1
  fi
  # On macOS 27+, rejects stage name; on macOS <27, rejects OS version (both must fail cleanly).
  grep -Eq 'expected a temporary CrossArchitecture engine|requires macOS 27' "$tmp/ov.err"

  # Reject symlinked target inside fixture overlay as well.
  bad_stage=$(mktemp -d "$tmp/crossarch-base-symtest.tmp.XXXXXX")
  mkdir -p "$bad_stage/wine/bin" "$bad_stage/wine/lib/wine/aarch64-unix" "$bad_stage/wine/lib/wine/aarch64-windows"
  printf 'orig\n' > "$tmp/real-target"
  ln -s "$tmp/real-target" "$bad_stage/wine/lib/wine/aarch64-windows/ntdll.dll"
  if /bin/bash "$fkit/tools/crossarch-overlay.sh" "$overlay" "$bad_stage/wine" 2>/dev/null; then
    echo "FAIL: overlay should reject symlink target" >&2
    exit 1
  fi
  rm -rf "$bad_stage"
  echo "PASS 4: crossarch-overlay.sh stage allowlist and strict [[ ! -L \$target ]] protection verified"
)

# ==============================================================================
# TEST 5: Concurrent shlock race safety + dead-PID stale lock reclamation
# ==============================================================================
(
  kit="$fkit"
  . "$kit/tools/digest.sh"
  . "$kit/tools/engine-swap.sh"
  . "$kit/tools/crossarch-controllers.sh"
  . "$kit/tools/crossarch-engine.sh"

  race_home="$tmp/race-home"
  mkdir -p "$race_home/cache/crossarch-base"
  base_key=$(sil_ca_shared_base_key "$wine_ver" "$overlay")
  lock_file="$race_home/cache/crossarch-base/.${base_key}.lock"

  # 5A: Plant a stale lock with a guaranteed-dead PID; shlock MUST reclaim it cleanly.
  /bin/sh -c 'exit 0' &
  dead_pid=$!
  wait "$dead_pid"
  printf '%s\n' "$dead_pid" > "$lock_file"

  export FIXTURE_OVERLAY_LOG="$tmp/overlay-runs-race.log"
  export FIXTURE_OVERLAY_DELAY="0.6"
  : > "$FIXTURE_OVERLAY_LOG"

  # 5B: Spawn two concurrent subshells extracting the exact same base simultaneously!
  (
    out=$(sil_ca_ensure_shared_base "$race_home" "$wine_tar" "$wine_ver" "$wine_sha" "$overlay")
    printf '%s\n' "$out" > "$tmp/race-p1.out"
  ) &
  p1=$!
  (
    out=$(sil_ca_ensure_shared_base "$race_home" "$wine_tar" "$wine_ver" "$wine_sha" "$overlay")
    printf '%s\n' "$out" > "$tmp/race-p2.out"
  ) &
  p2=$!
  wait "$p1"
  wait "$p2"

  r1=$(cat "$tmp/race-p1.out")
  r2=$(cat "$tmp/race-p2.out")
  [ -n "$r1" ] && [ "$r1" = "$r2" ]
  [ -d "$r1" ] && [ -s "$r1/.sil-base-sig" ]
  # Must have extracted ONCE despite two simultaneous callers + stale lock!
  [ "$(wc -l < "$FIXTURE_OVERLAY_LOG" | tr -d ' ')" -eq 1 ]
  # Zero leftover lock or temp staging directories.
  [ ! -e "$lock_file" ]
  [ -z "$(/usr/bin/find "$race_home/cache/crossarch-base" -maxdepth 1 -name 'crossarch-base-*.tmp.*' -print)" ]
  echo "PASS 5: concurrent shlock race serialized cleanly (1 extraction for 2 parallel callers + stale lock reclaimed)"
)

# ==============================================================================
# TEST 6: Atomic recovery from interrupted base swap (.old -> live)
# ==============================================================================
(
  kit="$fkit"
  . "$kit/tools/digest.sh"
  . "$kit/tools/engine-swap.sh"
  . "$kit/tools/crossarch-controllers.sh"
  . "$kit/tools/crossarch-engine.sh"

  rec_home="$tmp/race-home"
  base_key=$(sil_ca_shared_base_key "$wine_ver" "$overlay")
  base_dir="$rec_home/cache/crossarch-base/$base_key"
  mv "$base_dir" "$base_dir.old"
  [ ! -e "$base_dir" ] && [ -d "$base_dir.old" ]

  # Pass a non-existent tar path to prove recovery restored .old without re-extracting!
  recovered=$(sil_ca_ensure_shared_base "$rec_home" "$tmp/does-not-exist.tar.xz" "$wine_ver" "$wine_sha" "$overlay")
  [ -d "$base_dir" ] && [ ! -e "$base_dir.old" ]
  [ "$recovered" = "$(cd -P "$base_dir" && pwd -P)" ]
  echo "PASS 6: interrupted shared base swap recovered atomically from .old without re-extraction"
)

# ==============================================================================
# TEST 7: Legacy full-engine auto-migration without touching prefixes or saves
# ==============================================================================
(
  kit="$fkit"
  export BO6_OS_VERSION="27.4"
  . "$kit/tools/bo6-crossarch.sh"
  bo6_ca_wine_version="$wine_ver"
  bo6_ca_wine_sha256="$wine_sha"
  bo6_ca_wine_url="https://invalid.local/unused.tar.xz"
  bo6_ca_overlay="$overlay"
  bo6_gptk4_dir="$gptk"
  bo6_ca_engine="$home/cache/bo6-migrate-crossarch-engine"
  bo6_ca_cache="$home/cache/bo6-migrate-crossarch"
  step() { :; }
  die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

  # Create a simulated legacy full 1.5 GB engine (real non-symlink share/, GStreamer.framework, dxmt/)
  # with a VALID signature so ONLY sil_ca_engine_layout_ok triggers migration!
  eng="$bo6_ca_engine"
  sig=$(bo6_crossarch_engine_sig)
  mkdir -p "$eng/bin" "$eng/lib/external" "$eng/lib/GStreamer.framework" "$eng/lib/dxmt" \
           "$eng/share/wine" "$eng/lib/wine/aarch64-unix/wine.app" "$eng/lib/wine/aarch64-windows"
  printf '#!/bin/sh\nexit 0\n' > "$eng/bin/wine"
  printf '#!/bin/sh\nexit 0\n' > "$eng/bin/wineserver"
  chmod 755 "$eng/bin/wine" "$eng/bin/wineserver"
  printf 'SDL_Init\n' > "$eng/lib/wine/aarch64-unix/winebus.so"
  ln -sfn "$gptk/CrossArchitecture.framework" "$eng/lib/external/CrossArchitecture.framework"
  ln -sfn "$gptk/D3DMetal.framework" "$eng/lib/external/D3DMetal.framework"
  ln -sfn "$gptk/external/libd3dshared.dylib" "$eng/lib/external/libd3dshared.dylib"
  ln -sfn "../../external/libd3dshared.dylib" "$eng/lib/wine/aarch64-unix/d3d12.so"
  cp "$gptk/wine/aarch64-unix/libcrossarchitecture.so" "$eng/lib/wine/aarch64-unix/"
  for dll in libcrossarchitecture.dll dxgi.dll d3d12core.dll d3d12.dll nvapi64.dll nvngx-on-metalfx.dll; do
    cp "$gptk/wine/aarch64-windows/$dll" "$eng/lib/wine/aarch64-windows/$dll"
  done
  printf '%s\n' "$sig" > "$eng/.sil-bo6-ca-sig"
  printf 'legacy-real-share-file\n' > "$eng/share/wine/legacy.dat"

  # Plant a user prefix & save file to verify migration NEVER touches prefixes/saves.
  mkdir -p "$home/prefix-bo6-crossarch/drive_c/users/crossover/Documents"
  printf 'player-campaign-save\n' > "$home/prefix-bo6-crossarch/drive_c/users/crossover/Documents/save.dat"

  # sil_ca_engine_layout_ok MUST return 1 on the legacy real-dir engine!
  if sil_ca_engine_layout_ok "$eng" "$home" "$wine_ver" "$wine_sha" "$overlay"; then
    echo "FAIL: sil_ca_engine_layout_ok accepted legacy full extraction" >&2
    exit 1
  fi

  # Also verify sil_ca_engine_layout_ok returns 0 on minimal stub engines (no share/GStreamer/dxmt/.sil-ca-base)
  # so existing offline unit tests never break.
  stub_eng="$tmp/stub-eng"
  mkdir -p "$stub_eng/bin" "$stub_eng/lib/wine/aarch64-unix/wine.app"
  sil_ca_engine_layout_ok "$stub_eng" "$home" "$wine_ver" "$wine_sha" "$overlay"

  # Run real bo6_ensure_crossarch_engine -> must migrate legacy engine to shared-base layout!
  bo6_ensure_crossarch_engine
  [ -L "$eng/share" ] && [ -d "$eng/share" ]
  [ -L "$eng/lib/GStreamer.framework" ] && [ -d "$eng/lib/GStreamer.framework" ]
  [ -L "$eng/lib/dxmt" ] && [ -d "$eng/lib/dxmt" ]
  [ -f "$eng/.sil-ca-base" ]
  sil_ca_engine_layout_ok "$eng" "$home" "$wine_ver" "$wine_sha" "$overlay"
  [ "$(cat "$home/prefix-bo6-crossarch/drive_c/users/crossover/Documents/save.dat")" = "player-campaign-save" ]

  # Broken symlink or missing base must cause sil_ca_engine_layout_ok to fail (triggering self-heal).
  ln -sfn "$tmp/nonexistent-target" "$eng/share"
  if sil_ca_engine_layout_ok "$eng" "$home" "$wine_ver" "$wine_sha" "$overlay"; then
    echo "FAIL: sil_ca_engine_layout_ok accepted dangling share symlink" >&2
    exit 1
  fi
  rm -rf "$eng"
  echo "PASS 7: legacy full engine auto-migrated cleanly to shared base while preserving prefix/saves and stub test compat"
)

# ==============================================================================
# TEST 8: uninstall.sh shared-base protection (per-game vs last-game vs all)
# ==============================================================================
(
  u_user="$tmp/u-user"
  u_home="$u_user/Library/Application Support/Siliconium"
  u_bin="$tmp/u-bin"
  mkdir -p "$u_bin" "$u_home/cache/gptk4" "$u_home/cache/crossarch-base/base-v1" \
           "$u_home/cache/bo6-crossarch-engine/bin" "$u_home/cache/mw4-crossarch-engine/bin" \
           "$u_home/prefix-bo6-crossarch/drive_c" "$u_home/prefix-mw4-crossarch/drive_c" \
           "$u_home/logs"
  printf '#!/bin/sh\nexit 0\n' > "$u_bin/pkill"
  printf '#!/bin/sh\nexit 1\n' > "$u_bin/pgrep"
  printf '#!/bin/sh\nexit 0\n' > "$u_bin/osascript"
  printf '#!/bin/sh\nexit 0\n' > "$u_home/cache/bo6-crossarch-engine/bin/wineserver"
  printf '#!/bin/sh\nexit 0\n' > "$u_home/cache/mw4-crossarch-engine/bin/wineserver"
  chmod 755 "$u_bin/"* "$u_home/cache/bo6-crossarch-engine/bin/wineserver" "$u_home/cache/mw4-crossarch-engine/bin/wineserver"
  printf 'base-payload\n' > "$u_home/cache/crossarch-base/base-v1/share.dat"
  printf 'gptk4-keep\n' > "$u_home/cache/gptk4/sentinel"
  ln -s "$u_home/cache/crossarch-base/base-v1/share.dat" "$u_home/cache/mw4-crossarch-engine/share.dat"

  # Removing BO6 while MW4 still exists MUST preserve cache/crossarch-base!
  env -i PATH="$u_bin:/usr/bin:/bin" HOME="$u_user" SIL_HOME="$u_home" \
    SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES=none \
    /bin/bash "$fkit/uninstall.sh" bo6 >/dev/null
  [ ! -e "$u_home/cache/bo6-crossarch-engine" ]
  [ -f "$u_home/cache/crossarch-base/base-v1/share.dat" ]
  [ "$(cat "$u_home/cache/mw4-crossarch-engine/share.dat")" = "base-payload" ]

  # Removing MW4 (last remaining CrossArch game) MUST clean up unused cache/crossarch-base!
  env -i PATH="$u_bin:/usr/bin:/bin" HOME="$u_user" SIL_HOME="$u_home" \
    SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES=none \
    /bin/bash "$fkit/uninstall.sh" mw4 >/dev/null
  [ ! -e "$u_home/cache/mw4-crossarch-engine" ]
  [ ! -e "$u_home/cache/crossarch-base" ]
  [ "$(cat "$u_home/cache/gptk4/sentinel")" = "gptk4-keep" ]

  # uninstall.sh all MUST clean cache/crossarch-base while preserving cache/gptk4.
  mkdir -p "$u_home/cache/crossarch-base/base-v1" "$u_home/cache/bo7-crossarch-engine"
  printf 'base-payload\n' > "$u_home/cache/crossarch-base/base-v1/share.dat"
  env -i PATH="$u_bin:/usr/bin:/bin" HOME="$u_user" SIL_HOME="$u_home" \
    SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES=none \
    /bin/bash "$fkit/uninstall.sh" all >/dev/null
  [ ! -e "$u_home/cache/crossarch-base" ]
  [ ! -e "$u_home/cache/bo7-crossarch-engine" ]
  [ "$(cat "$u_home/cache/gptk4/sentinel")" = "gptk4-keep" ]
  echo "PASS 8: uninstall.sh preserves cache/crossarch-base for sibling games and cleans on last game or all"
)

# ==============================================================================
# TEST 9: All 7 DX12 launchers wired to shared base helpers
# ==============================================================================
for launcher in \
  "$kit/tools/iw8mod.sh" \
  "$kit/mw19.sh" \
  "$kit/tools/bo6-crossarch.sh" \
  "$kit/bo7-kronos.sh" \
  "$kit/tools/coldwar-crossarch.sh" \
  "$kit/mw4.sh" \
  "$kit/iw-dx12.sh"; do
  grep -Fq 'sil_ca_engine_layout_ok' "$launcher" || {
    echo "FAIL: $launcher missing sil_ca_engine_layout_ok check" >&2; exit 1
  }
  grep -Fq 'sil_ca_stage_shared_engine' "$launcher" || {
    echo "FAIL: $launcher missing sil_ca_stage_shared_engine wiring" >&2; exit 1
  }
done
grep -Fq '"lib/wine/aarch64-windows/ntoskrnl.exe"' "$kit/mw19.sh" || {
  echo "FAIL: kit/mw19.sh must materialize private ntoskrnl.exe" >&2; exit 1
}
echo "PASS 9: all 7 DX12 launchers verified wired to shared CrossArchitecture base helpers"

echo "All CrossArchitecture shared base deduplication tests passed"
