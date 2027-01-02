#!/bin/bash
# Verify a local source archive and patch only affected files, without building
# or installing Wine.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
archive=${1:?supply crossover-sources-26.3.0.tar.gz}
sha=$(sed -n 's/^cx_src_sha=//p' "$root/engine/build-engine.sh")
[ "$(shasum -a 256 < "$archive" | cut -d' ' -f1)" = "$sha" ] || exit 1
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk '/^--- a\// {sub(/^a\//,"",$2); print "sources/wine/" $2}' "$root"/kit/patches/wine-*.patch "$root"/kit/patches/battlenet/wine-*.patch |
  sort -u > "$tmp/files"
tar -xzf "$archive" -C "$tmp" -T "$tmp/files"
src="$tmp/sources/wine"
bash "$root/engine/wine-patches.sh" "$src"
[ "$(grep -c 'virtual_set_exec_on_demand( TRUE )' "$src/dlls/ntdll/unix/process.c")" = 1 ]
grep -Fq "enabled = e && *e == '1';" "$src/dlls/ntdll/unix/thread.c"
if grep -Fq "*e != '0'" "$src/dlls/ntdll/unix/thread.c"; then
  echo "FAIL: thread.c regressed to opt-out BO_QOS (*e != '0')" >&2
  exit 1
fi
grep -Fq 'if (machine != X87_MACHINE_I386)' "$src/dlls/ntdll/unix/x87sidecar.c"
grep -Fq 'SIL_HWBP64' "$src/dlls/ntdll/unix/hwbp64.c"
grep -Fq "sil_hwbp64_en = (e && *e == '1') ? 1 : 0;" "$src/dlls/ntdll/unix/hwbp64.c"
grep -Fq 'sil_hwbp64_signal_active' "$src/dlls/ntdll/unix/hwbp64.c"
grep -Fq 'sil_hwbp64_signal_active' "$src/dlls/ntdll/unix/signal_x86_64.c"
if grep -Fq '__thread' "$src/dlls/ntdll/unix/hwbp64.c"; then
  echo "FAIL: hwbp64.c must not use __thread TLS inside signal handlers" >&2
  exit 1
fi
grep -Fq 'sil_hwbp64_handle_segv' "$src/dlls/ntdll/unix/signal_x86_64.c"
grep -Fq SIL_BATCH_SDL_STICKS "$src/dlls/winebus.sys/bus_sdl.c"
grep -Fq SIL_COREAUDIO_HAL_PERIOD "$src/dlls/winecoreaudio.drv/coreaudio.c"
grep -Fq SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq 'if (!sil_always_displays_changed())' "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq 'discardPendingDisplaysChanged' "$src/dlls/winemac.drv/cocoa_event.m"
grep -Fq 'sil_defer_end_latency_critical' "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq SIL_WINEMAC_REGULAR_CONHOST "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq SIL_WINEMAC_PRESERVE_HIDE_FOCUS "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq 'sil_is_console_helper_process' "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq 'sil_restore_target_focus_if_hijacked' "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq '_SLPSSetFrontProcessWithOptions' "$src/dlls/winemac.drv/cocoa_app.m"
grep -Fq 'steamSurfaceSuppressed' "$src/dlls/winemac.drv/cocoa_window.h"
grep -Fq 'restoreFromSuppressedSteamMinimize' "$src/dlls/winemac.drv/cocoa_app.m"
driver="$src/dlls/winemac.drv/cocoa_window.m"
grep -Fq SIL_STEAM_MINIMIZE_FIX "$driver"
grep -Fq 'sil_steam_minimize_fix_enabled' "$driver"
grep -Fq 'checkSteamMiniatureWithRetry:' "$driver"
grep -Fq 'suppressStaleSteamSurface' "$driver"
grep -Fq 'restoreSteamSurface' "$driver"
grep -Fq 'setWineAlphaValue:' "$driver"
echo "PASS base Wine patch order (including winemac-steam-minimize)"
