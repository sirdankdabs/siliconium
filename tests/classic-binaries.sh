#!/bin/bash
# Permanent binary-invariant gate for classic Wine Unix Mach-O modules,
# Battle.net's ntdll.so overlay, i386 DirectSound payload, and iw6-focus:
#   kit/payload/x86_64-unix/{ntdll,winecoreaudio,winebus,winemac}.so
#   kit/payload/battlenet/ntdll.so
#   kit/payload/i386-windows/dsound.dll
#   kit/payload/iw6/iw6-focus
# Mirrors tests/crossarch-overlay.sh so rebuilt classic binaries can never
# silently flip defaults (like BO_QOS), drop guards (x87sidecar i386-only,
# winemac.so DISPLAYS_CHANGED dedup, conhost.exe Accessory policy, Cmd+Tab
# target focus preservation), raise minos, leak build paths, break
# deterministic codesigning, or lose launch.sh upgrade allowlist parity.
# Never launches Wine or touches real games, prefixes, or /Applications.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-classic-bins.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  exit 1
}

check_minos_le_14_0() {
  local label="$1" ver="$2"
  /usr/bin/python3 -I - "$label" "$ver" <<'PY' || exit 1
import re, sys
label, ver = sys.argv[1], sys.argv[2]
if not re.fullmatch(r"\d+(?:\.\d+){0,2}", ver):
    sys.exit(f"FAIL: {label} unparseable minos '{ver}'")
parts = [int(p) for p in ver.split(".")]
while len(parts) < 3:
    parts.append(0)
if tuple(parts) > (14, 0, 0):
    sys.exit(f"FAIL: {label} minos {ver} exceeds 14.0")
PY
}

check_no_stabs() {
  local label="$1" bin="$2"
  nm -ap "$bin" > "$tmp/nm-ap.out" || fail "$label nm -ap failed"
  if grep -Eq ' (SO|OSO) ' "$tmp/nm-ap.out"; then
    fail "$label contains unstripped STABS debug symbols"
  fi
}

check_no_pipe2() {
  local label="$1" bin="$2"
  nm -u "$bin" > "$tmp/nm-u.out" || fail "$label nm -u failed"
  if grep -Eq '(^|[[:space:]])_pipe2($|[[:space:]])' "$tmp/nm-u.out"; then
    fail "$label imports _pipe2 directly (breaks macOS < 27)"
  fi
}

check_x86_64_unix_macho() {
  local label="$1" bin="$2" mod="$3"
  local stem="${mod%.so}"
  [ -f "$bin" ] || fail "missing $bin"

  local info id_name minos ident sha_before sha_after bad_deps
  info=$(file "$bin")
  case "$info" in
    *"Mach-O 64-bit dynamically linked shared library x86_64"*) ;;
    *) fail "$label unexpected file type: $info" ;;
  esac

  id_name=$(otool -D "$bin" | awk 'NR==2 {print $1}')
  [ "$id_name" = "@rpath/$mod" ] || fail "$label LC_ID_DYLIB got '$id_name', expected '@rpath/$mod'"

  minos=$(otool -l "$bin" | awk '
    $1=="cmd" && $2=="LC_BUILD_VERSION" { in_bv=1; next }
    in_bv && $1=="minos" && !seen { print $2; seen=1 }
    in_bv && $1=="cmd" { in_bv=0 }
  ')
  [ -n "$minos" ] || fail "$label missing LC_BUILD_VERSION minos"
  check_minos_le_14_0 "$label" "$minos"

  codesign --verify --strict "$bin" 2>/dev/null || fail "$label failed strict codesign verify"
  ident=$(codesign -dvvv "$bin" 2>&1 | awk -F= '/^Identifier=/ && !seen { print $2; seen=1 }')
  case "$ident" in
    "${stem}-"*) ;;
    *) fail "$label unexpected codesign Identifier='$ident' (expected '${stem}-*'; sign at final filename)" ;;
  esac

  # Confirm re-signing at exact filename (as kit/install-engine.sh & battlenet-games.sh do) is byte-deterministic
  cp -f "$bin" "$tmp/$mod"
  sha_before=$(shasum -a 256 < "$tmp/$mod" | cut -d' ' -f1)
  codesign -fs - "$tmp/$mod" >/dev/null 2>&1 || fail "$label ad-hoc resign failed"
  sha_after=$(shasum -a 256 < "$tmp/$mod" | cut -d' ' -f1)
  [ "$sha_before" = "$sha_after" ] || \
    fail "$label codesign -fs - is not SHA-256 deterministic ($sha_before -> $sha_after)"

  # Zero STABS debug entries & zero personal/temp build path leaks
  check_no_stabs "$label" "$bin"
  if LC_ALL=C grep -aEq '(/Users/|/Volumes/|/private/var/folders/|/var/folders/)' "$bin"; then
    fail "$label contains leaked host/build path strings"
  fi
  if [ -n "${HOME:-}" ] && LC_ALL=C grep -aFq "$HOME" "$bin"; then
    fail "$label contains \$HOME leak"
  fi

  # Linked libraries must strictly be system paths or @rpath/@loader_path (no Homebrew paths)
  bad_deps=$(otool -L "$bin" | awk 'NR>2 {print $1}' | grep -Ev '^(/System/Library/Frameworks/|/usr/lib/|@rpath/|@loader_path/)' || true)
  [ -z "$bad_deps" ] || fail "$label links non-system dylibs: $bad_deps"
}

# 1. Verify all 4 classic x86_64-unix Mach-O modules and battlenet/ntdll.so:
#    arch, install_name, minos <= 14.0 (classic target 14.0), strict codesign
#    + identifier stem, deterministic ad-hoc resign, zero STABS/path leaks,
#    and system-only dylib deps.
for mod in ntdll.so winecoreaudio.so winebus.so winemac.so; do
  check_x86_64_unix_macho "x86_64-unix/$mod" "$kit/payload/x86_64-unix/$mod" "$mod"
done
check_x86_64_unix_macho "battlenet/ntdll.so" "$kit/payload/battlenet/ntdll.so" "ntdll.so"
echo "PASS  classic x86_64-unix & battlenet/ntdll.so Mach-O gates (arch, @rpath ID, minos <= 14.0, strict deterministic codesign, 0 STABS/path leaks, system deps)"

# 2. Verify ntdll.so AND battlenet/ntdll.so critical binary invariants via
#    disassembly & symbol table:
#    - BO_QOS strictly opt-in (enabled = e && *e == '1') in BOTH _macos_set_thread_qos
#      and inlined _start_thread (guards against the v1.6.1 opt-out regression!)
#    - _x87_sidecar_exec enforces IMAGE_FILE_MACHINE_I386 (0x14c) 64-bit exclusion
#    - Zero unguarded _pipe2 undefined import (macOS 14-27 safe)
#    - Expected patch strings present (plus Battle.net game-bundle & Rosetta markers)
for ntdll_rel in x86_64-unix/ntdll.so battlenet/ntdll.so; do
  ntdll="$kit/payload/$ntdll_rel"

  /usr/bin/python3 -I - "$ntdll_rel" "$ntdll" <<'PY'
import re, subprocess, sys

label, ntdll = sys.argv[1], sys.argv[2]

def disasm(sym):
    out = subprocess.check_output(
        ["objdump", "-d", f"--disassemble-symbols={sym}", ntdll],
        text=True,
    )
    if f"<{sym}>:" not in out:
        sys.exit(f"FAIL: symbol {sym} missing from {label}")
    return out

for sym in ("_macos_set_thread_qos", "_start_thread"):
    asm = disasm(sym)
    # Locate the BO_QOS initialization block from _macos_set_thread_qos.enabled
    # check up to its store back to _macos_set_thread_qos.enabled.
    lines = asm.splitlines()
    init_start = None
    init_end = None
    for idx, line in enumerate(lines):
        if "<_macos_set_thread_qos.enabled>" in line and init_start is None:
            init_start = idx
        elif init_start is not None and "movl" in line and "<_macos_set_thread_qos.enabled>" in line:
            init_end = idx
            break
    if init_start is None or init_end is None:
        sys.exit(f"FAIL: {label} could not locate BO_QOS init block in {sym}")
    block = "\n".join(lines[init_start:init_end + 1])

    # Opt-in invariant: compare *e against '1' (0x31) with sete; never '0' (0x30) + setne
    if not re.search(r"cmpb\s+\$0x31,\s*\(%r[a-z0-9]+\)", block):
        sys.exit(f"FAIL: {label} {sym} missing opt-in BO_QOS cmpb $0x31 ('1') check:\n{block}")
    if not re.search(r"\bsete\b", block):
        sys.exit(f"FAIL: {label} {sym} missing opt-in BO_QOS sete:\n{block}")
    if re.search(r"cmpb\s+\$0x30,\s*\(%r[a-z0-9]+\)", block) or re.search(r"\bsetne\b", block):
        sys.exit(f"FAIL: {label} {sym} regressed to opt-out BO_QOS (!= '0'):\n{block}")
    # Also forbid default-true (movl $0x1, %reg) right after getenv before NULL check
    if re.search(r"movl\s+\$0x1,\s*%e[a-z0-9]+", block):
        sys.exit(f"FAIL: {label} {sym} sets default-true enabled=1 when BO_QOS is unset:\n{block}")

# x87_sidecar_exec must guard against non-i386 (PE32+ 64-bit) images via 0x14c
x87_asm = disasm("_x87_sidecar_exec")
if not re.search(r"\$0x14c\b", x87_asm):
    sys.exit(f"FAIL: {label} _x87_sidecar_exec missing IMAGE_FILE_MACHINE_I386 (0x14c) 64-bit guard")
PY

  check_no_pipe2 "$ntdll_rel" "$ntdll"
  for needle in BO_QOS BO_EXEC_ON_DEMAND X87_SIDECAR_PATH SIL_STEAMWEBHELPER_FIX X87_JIT_HOT_PAGES SIL_ROSETTA_HOT_PAGES iterate_fragments_in_x86_interval_holding_lock; do
    LC_ALL=C grep -aFq "$needle" "$ntdll" || fail "$ntdll_rel missing expected string '$needle'"
  done
  nm "$ntdll" > "$tmp/ntdll-nm.out" || fail "$ntdll_rel nm failed"
  for sym in _rosetta_init_hot_pages _rosetta_clear_hot_pages; do
    grep -Fq " $sym" "$tmp/ntdll-nm.out" || fail "$ntdll_rel missing required Rosetta hot-pages symbol $sym"
  done
done

# Verify 64-bit Rosetta HWBP emulation (opt-in SIL_HWBP64=1) in x86_64-unix/ntdll.so
main_ntdll="$kit/payload/x86_64-unix/ntdll.so"
LC_ALL=C grep -aFq 'SIL_HWBP64' "$main_ntdll" || fail "x86_64-unix/ntdll.so missing SIL_HWBP64"
nm "$main_ntdll" > "$tmp/main-ntdll-nm.out" || fail "x86_64-unix/ntdll.so nm failed"
for sym in _sil_hwbp64_enabled _sil_hwbp64_signal_active _sil_hwbp64_set_context _sil_hwbp64_handle_segv _sil_hwbp64_handle_trap; do
  grep -Fq " $sym" "$tmp/main-ntdll-nm.out" || fail "x86_64-unix/ntdll.so missing required symbol $sym"
done
/usr/bin/python3 -I - "$main_ntdll" <<'PY'
import re, subprocess, sys
ntdll = sys.argv[1]
asm = subprocess.check_output(["objdump", "-d", "--disassemble-symbols=_sil_hwbp64_enabled", ntdll], text=True)
if not re.search(r"cmpb\s+\$0x31,\s*\(%r[a-z0-9]+\)", asm):
    sys.exit(f"FAIL: _sil_hwbp64_enabled must be strictly opt-in (*e == '1'):\n{asm}")

# Async-signal-safety gate: hwbp64 must NEVER use __thread TLS (_tlv_get_addr)
# inside SIGSEGV/SIGTRAP handlers, and segv_handler/trap_handler must fast-skip
# via _sil_hwbp64_signal_active when no HWBP pages or steps are armed.
nm_m = subprocess.check_output(["nm", "-m", ntdll], text=True)
for forbidden_tlv in ("_tls_step_page", "_tls_skip_rip", "_tls_was_tf", "_tls_step_pushf", "_tls_step_popf"):
    if forbidden_tlv in nm_m:
        sys.exit(f"FAIL: x86_64-unix/ntdll.so still defines non-async-signal-safe TLV {forbidden_tlv}")

for fn in ("_sil_hwbp64_handle_segv", "_sil_hwbp64_handle_trap"):
    fn_asm = subprocess.check_output(["objdump", "-d", f"--disassemble-symbols={fn}", ntdll], text=True)
    if re.search(r"callq\s+\*\(%rdi\)", fn_asm):
        sys.exit(f"FAIL: {fn} calls _tlv_get_addr (not async-signal-safe):\n{fn_asm[:800]}")

for fn in ("_segv_handler", "_trap_handler"):
    fn_asm = subprocess.check_output(["objdump", "-d", f"--disassemble-symbols={fn}", ntdll], text=True)
    if "<_sil_hwbp64_signal_active>" not in fn_asm:
        sys.exit(f"FAIL: {fn} must guard hwbp64 dispatch via _sil_hwbp64_signal_active")
PY
if [ -f "$root/kit/patches/wine-ntdll-hwbp64.patch" ]; then
  grep -Fq "sil_hwbp64_en = (e && *e == '1') ? 1 : 0;" "$root/kit/patches/wine-ntdll-hwbp64.patch" || \
    fail "kit/patches/wine-ntdll-hwbp64.patch SIL_HWBP64 must be opt-in"
  grep -Fq "sil_hwbp64_signal_active" "$root/kit/patches/wine-ntdll-hwbp64.patch" || \
    fail "kit/patches/wine-ntdll-hwbp64.patch missing sil_hwbp64_signal_active fast-skip"
  if grep -Fq "__thread" "$root/kit/patches/wine-ntdll-hwbp64.patch"; then
    fail "kit/patches/wine-ntdll-hwbp64.patch must not use __thread TLS inside signal handlers"
  fi
fi

# Verify Battle.net overlay-specific patches in kit/payload/battlenet/ntdll.so
bnet_ntdll="$kit/payload/battlenet/ntdll.so"
LC_ALL=C grep -aFq 'SIL_GAME_EXES' "$bnet_ntdll" || fail "battlenet/ntdll.so missing SIL_GAME_EXES (game-bundle patch)"
nm "$bnet_ntdll" > "$tmp/bnet-ntdll-nm.out" || fail "battlenet/ntdll.so nm failed"
for sym in _sil_game_plist _is_privileged_instr; do
  grep -Fq " $sym" "$tmp/bnet-ntdll-nm.out" || fail "battlenet/ntdll.so missing required symbol $sym"
done

# Verify source patch matches opt-in BO_QOS and i386 x87 guard when run in repo
if [ -f "$root/kit/patches/wine-ntdll.patch" ]; then
  grep -Fq "enabled = e && *e == '1';" "$root/kit/patches/wine-ntdll.patch" || \
    fail "kit/patches/wine-ntdll.patch BO_QOS must be opt-in (e && *e == '1')"
  if grep -Fq "*e != '0'" "$root/kit/patches/wine-ntdll.patch"; then
    fail "kit/patches/wine-ntdll.patch still contains opt-out BO_QOS (*e != '0')"
  fi
  grep -Fq 'if (machine != X87_MACHINE_I386)' "$root/kit/patches/wine-ntdll.patch" || \
    fail "kit/patches/wine-ntdll.patch missing X87_MACHINE_I386 guard"
fi
if [ -f "$root/kit/patches/wine-ntdll-rosetta-hot-pages.patch" ]; then
  for pneedle in rosetta_init_hot_pages rosetta_clear_hot_pages X87_JIT_HOT_PAGES SIL_ROSETTA_HOT_PAGES iterate_fragments_in_x86_interval_holding_lock; do
    grep -Fq "$pneedle" "$root/kit/patches/wine-ntdll-rosetta-hot-pages.patch" || \
      fail "kit/patches/wine-ntdll-rosetta-hot-pages.patch missing $pneedle"
  done
fi
echo "PASS  ntdll.so & battlenet/ntdll.so disassembly invariants (BO_QOS strictly opt-in in _macos_set_thread_qos & _start_thread, x87 0x14c guard, Rosetta hot-pages + VA-clear, no _pipe2, Battle.net overlays)"

# 3. Verify compiled-in feature strings on winecoreaudio.so, winebus.so, winemac.so
LC_ALL=C grep -aFq 'SIL_COREAUDIO_HAL_PERIOD' "$kit/payload/x86_64-unix/winecoreaudio.so" || \
  fail "winecoreaudio.so missing SIL_COREAUDIO_HAL_PERIOD"
LC_ALL=C grep -aFq 'SIL_BATCH_SDL_STICKS' "$kit/payload/x86_64-unix/winebus.so" || \
  fail "winebus.so missing SIL_BATCH_SDL_STICKS"
for needle in \
  SIL_BO2_TRANSPARENT_CURSOR \
  SIL_BORDERLESS_DIRECT \
  SIL_HIDE_ON_DEACTIVATE \
  SIL_REAPPLY_GAMMA \
  SIL_FOCUS_LATENCY_CRITICAL \
  SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED \
  SIL_WINEMAC_REGULAR_CONHOST \
  SIL_WINEMAC_PRESERVE_HIDE_FOCUS \
  SIL_STEAM_MINIMIZE_FIX \
  SIL_STEAM_MINIMIZE_DEBUG \
  steamwebhelper.exe \
  steam.exe \
  conhost.exe \
  wineconsole.exe \
  cmd.exe \
  _SLPSSetFrontProcessWithOptions \
  GetProcessForPID \
  GetFrontProcess \
  GetProcessPID \
  SkyLight.framework/SkyLight; do
  LC_ALL=C grep -aFq "$needle" "$kit/payload/x86_64-unix/winemac.so" || \
    fail "winemac.so missing $needle"
done

# 3b. Verify winemac.so Cmd+Tab DISPLAYS_CHANGED fingerprint guard, queue coalescing,
#     deferred NSActivityLatencyCritical release, conhost.exe Accessory policy, and
#     target-app focus preservation across [NSApp hide:nil] via disassembly & symbols.
winemac="$kit/payload/x86_64-unix/winemac.so"
/usr/bin/python3 -I - "$winemac" <<'PY'
import re, subprocess, sys

wm = sys.argv[1]
syms = subprocess.check_output(["nm", wm], text=True)

for required in (
    "_sil_capture_display_fingerprint",
    "___sil_always_displays_changed_block_invoke",
    "___sil_defer_end_latency_critical_block_invoke",
    "-[WineEventQueue discardPendingDisplaysChanged]",
    "_sil_is_console_helper_process",
    "___sil_is_console_helper_process_block_invoke",
    "_sil_restore_target_focus_if_hijacked",
    "_sil_set_front_process_window",
    "___sil_set_front_process_window_block_invoke",
    "_sil_live_frontmost_pid",
    "_sil_inspect_windows_for_pid",
    "_sil_front_window_for_pid",
    "_sil_hide_restore_gen",
    "_sil_steam_minimize_fix_enabled",
    "-[WineWindow isEligibleForSteamMinimizeFix]",
    "-[WineWindow isStaleSteamWindowOnscreen:]",
    "-[WineWindow checkSteamMiniatureWithRetry:]",
    "-[WineWindow suppressStaleSteamSurface]",
    "-[WineWindow restoreSteamSurface]",
    "-[WineWindow restoreFromSuppressedSteamMinimize]",
    "-[WineWindow setWineAlphaValue:]",
    "-[WineWindow deminiaturize:]",
):
    if required not in syms:
        sys.exit(f"FAIL: winemac.so missing required symbol {required}")

def disasm(sym):
    out = subprocess.check_output(
        ["objdump", "-d", f"--disassemble-symbols={sym}", wm],
        text=True,
    )
    if f"<{sym}>:" not in out:
        sys.exit(f"FAIL: could not disassemble {sym} in {wm}")
    return out

for fn in (
    "-[WineApplicationController applicationDidBecomeActive:]",
    "-[WineApplicationController applicationDidChangeScreenParameters:]",
):
    asm = disasm(fn)
    if "<_sil_capture_display_fingerprint>" not in asm:
        sys.exit(f"FAIL: {fn} missing hardware display fingerprint guard call")
    if "<_sil_always_displays_changed.always>" not in asm:
        sys.exit(f"FAIL: {fn} missing SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED opt-out check")

send_disp_asm = disasm("-[WineApplicationController sendDisplaysChanged:]")
if "<_sil_always_displays_changed.always>" not in send_disp_asm:
    sys.exit("FAIL: sendDisplaysChanged: missing SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED bypass on coalescing")

resign_asm = disasm("-[WineApplicationController applicationDidResignActive:]")
if "<___sil_defer_end_latency_critical_block_invoke>" not in resign_asm:
    sys.exit("FAIL: applicationDidResignActive: missing deferred NSActivityLatencyCritical release")

will_act_asm = disasm("-[WineApplicationController applicationWillBecomeActive:]")
if "<_sil_latency_critical_activity>" not in will_act_asm:
    sys.exit("FAIL: applicationWillBecomeActive: missing early NSActivityLatencyCritical re-arm")
if "<_sil_hide_restore_gen>" not in will_act_asm:
    sys.exit("FAIL: applicationWillBecomeActive: missing sil_hide_restore_gen cancel bump")

did_act_asm = disasm("-[WineApplicationController applicationDidBecomeActive:]")
if "<_sil_hide_restore_gen>" not in did_act_asm:
    sys.exit("FAIL: applicationDidBecomeActive: missing sil_hide_restore_gen cancel bump")

for fn in (
    "-[WineApplicationController transformProcessToForeground:]",
    "-[WineApplicationController tryToActivateIgnoringOtherApps:]",
):
    asm = disasm(fn)
    if "<_sil_is_console_helper_process>" not in asm:
        sys.exit(f"FAIL: {fn} missing conhost.exe/console-helper Accessory guard call")

hide_asm = disasm("_sil_hide_if_other_app_in_front")
for tok in (
    "<_sil_frontmost_application>",
    "<_sil_front_window_for_pid>",
    "<_sil_restore_target_focus_if_hijacked>",
    "<_sil_hide_restore_gen>",
):
    if tok not in hide_asm:
        sys.exit(f"FAIL: _sil_hide_if_other_app_in_front missing {tok}")

restore_asm = disasm("_sil_restore_target_focus_if_hijacked")
for tok in (
    "<_sil_hide_restore_gen>",
    "<_sil_left_by_player>",
    "<_sil_live_frontmost_pid>",
    "<_sil_inspect_windows_for_pid>",
    "<_sil_set_front_process_window>",
):
    if tok not in restore_asm:
        sys.exit(f"FAIL: _sil_restore_target_focus_if_hijacked missing {tok}")

# Verify external Mach-O stubs inside _sil_restore_target_focus_if_hijacked via otool -tV
otool_restore = subprocess.check_output(
    ["otool", "-tV", "-p", "_sil_restore_target_focus_if_hijacked", wm],
    text=True,
)
fn_lines = []
seen = False
for line in otool_restore.splitlines():
    if line == "_sil_restore_target_focus_if_hijacked:":
        seen = True
        continue
    if seen:
        if line and not line[0].isspace() and line.endswith(":") and not line[0].isdigit():
            break
        fn_lines.append(line)
fn_text = "\n".join(fn_lines)
for stub in ("_CGEventSourceCounterForEventType", "_CGEventSourceFlagsState"):
    if f"symbol stub for: {stub}" not in fn_text:
        sys.exit(f"FAIL: _sil_restore_target_focus_if_hijacked missing user-input guard call {stub}")

undef_syms = subprocess.check_output(["nm", "-u", wm], text=True)
for imp in ("__NSGetArgc", "__NSGetArgv", "_CGWindowListCopyWindowInfo", "_kCGWindowIsOnscreen", "_CGEventSourceCounterForEventType", "_CGEventSourceFlagsState"):
    if imp not in undef_syms:
        sys.exit(f"FAIL: winemac.so missing expected system import {imp}")

set_front_asm = disasm("_sil_set_front_process_window")
if not re.search(r"\$0x200\b", set_front_asm):
    sys.exit("FAIL: _sil_set_front_process_window missing kCPSUserGenerated (0x200) flag")
if "<_sil_set_front_process_window.p_set_front>" not in set_front_asm:
    sys.exit("FAIL: _sil_set_front_process_window missing dynamic _SLPSSetFrontProcessWithOptions call")
PY
if [ -f "$root/kit/patches/wine-winemac-displays-changed-dedup.patch" ]; then
  for pneedle in SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED discardPendingDisplaysChanged sil_defer_end_latency_critical; do
    grep -Fq "$pneedle" "$root/kit/patches/wine-winemac-displays-changed-dedup.patch" || \
      fail "kit/patches/wine-winemac-displays-changed-dedup.patch missing $pneedle"
  done
fi
if [ -f "$root/kit/patches/wine-winemac-cmdtab-focus-preserve.patch" ]; then
  for pneedle in \
    SIL_WINEMAC_REGULAR_CONHOST \
    SIL_WINEMAC_PRESERVE_HIDE_FOCUS \
    sil_is_console_helper_process \
    sil_inspect_windows_for_pid \
    sil_restore_target_focus_if_hijacked \
    _SLPSSetFrontProcessWithOptions \
    NSApplicationActivationPolicyAccessory; do
    grep -Fq "$pneedle" "$root/kit/patches/wine-winemac-cmdtab-focus-preserve.patch" || \
      fail "kit/patches/wine-winemac-cmdtab-focus-preserve.patch missing $pneedle"
  done
fi
if [ -f "$root/kit/patches/wine-winemac-steam-minimize.patch" ]; then
  for pneedle in \
    SIL_STEAM_MINIMIZE_FIX \
    sil_steam_minimize_fix_enabled \
    checkSteamMiniatureWithRetry: \
    suppressStaleSteamSurface \
    restoreSteamSurface \
    restoreFromSuppressedSteamMinimize \
    setWineAlphaValue: \
    steamSurfaceSuppressed; do
    grep -Fq "$pneedle" "$root/kit/patches/wine-winemac-steam-minimize.patch" || \
      fail "kit/patches/wine-winemac-steam-minimize.patch missing $pneedle"
  done
fi
echo "PASS  winemac.so disassembly invariants (DISPLAYS_CHANGED dedup, deferred latency-critical, conhost Accessory policy, Cmd+Tab target focus preservation, Steam minimize fix)"

# 3c. Verify kit/payload/iw6/iw6-focus (thin arm64, minos <= 14.0, strict
#     deterministic ad-hoc codesign, 0 STABS/path leaks, system-only deps,
#     and target-app focus-preservation across fallback game.hide()).
iw6="$kit/payload/iw6/iw6-focus"
[ -f "$iw6" ] && [ -x "$iw6" ] || fail "missing or non-executable $iw6"
iw6_lipo=$(lipo -info "$iw6")
case "$iw6_lipo" in
  *"Non-fat file:"*"is architecture: arm64"*) ;;
  *) fail "iw6-focus must be thin arm64, got: $iw6_lipo" ;;
esac
iw6_minos=$(otool -l "$iw6" | awk '
  $1=="cmd" && $2=="LC_BUILD_VERSION" { in_bv=1; next }
  in_bv && $1=="minos" && !seen { print $2; seen=1 }
  in_bv && $1=="cmd" { in_bv=0 }
')
[ -n "$iw6_minos" ] || fail "iw6-focus missing LC_BUILD_VERSION minos"
check_minos_le_14_0 "iw6-focus" "$iw6_minos"
codesign --verify --strict "$iw6" 2>/dev/null || fail "iw6-focus failed strict codesign verify"
iw6_ident=$(codesign -dvvv "$iw6" 2>&1 | awk -F= '/^Identifier=/ && !seen { print $2; seen=1 }')
case "$iw6_ident" in
  iw6-focus-*) ;;
  *) fail "iw6-focus unexpected codesign Identifier='$iw6_ident' (expected 'iw6-focus-*')" ;;
esac
cp -f "$iw6" "$tmp/iw6-focus"
iw6_sha_before=$(shasum -a 256 < "$tmp/iw6-focus" | cut -d' ' -f1)
codesign -fs - "$tmp/iw6-focus" >/dev/null 2>&1 || fail "iw6-focus ad-hoc resign failed"
iw6_sha_after=$(shasum -a 256 < "$tmp/iw6-focus" | cut -d' ' -f1)
[ "$iw6_sha_before" = "$iw6_sha_after" ] || \
  fail "iw6-focus codesign -fs - is not SHA-256 deterministic ($iw6_sha_before -> $iw6_sha_after)"
check_no_stabs "iw6-focus" "$iw6"
if LC_ALL=C grep -aEq '(/Users/|/Volumes/|/private/var/folders/|/var/folders/)' "$iw6"; then
  fail "iw6-focus contains leaked host/build path strings"
fi
if [ -n "${HOME:-}" ] && LC_ALL=C grep -aFq "$HOME" "$iw6"; then
  fail "iw6-focus contains \$HOME leak"
fi
iw6_bad_deps=$(otool -L "$iw6" | awk 'NR>1 {print $1}' | grep -Ev '^(/System/Library/Frameworks/|/usr/lib/)' || true)
[ -z "$iw6_bad_deps" ] || fail "iw6-focus links non-system dylibs: $iw6_bad_deps"
for needle in \
  SIL_HIDE_ON_DEACTIVATE \
  SIL_WINEMAC_PRESERVE_HIDE_FOCUS \
  _SLPSSetFrontProcessWithOptions \
  GetProcessForPID \
  GetFrontProcess \
  GetProcessPID \
  SkyLight.framework/SkyLight; do
  LC_ALL=C grep -aFq "$needle" "$iw6" || fail "iw6-focus missing $needle"
done
if [ -f "$root/kit/tools/iw6-focus.swift" ]; then
  for sneedle in restoreTargetFocusIfHijacked inspectWindowsForPID frontWindowForPID liveFrontmostPID CGGetActiveDisplayList gameCoversScreen; do
    grep -Fq "$sneedle" "$root/kit/tools/iw6-focus.swift" || \
      fail "kit/tools/iw6-focus.swift missing $sneedle"
  done
fi
echo "PASS  iw6-focus binary invariants (thin arm64, minos $iw6_minos <= 14.0, strict deterministic codesign, 0 leaks, target focus preservation)"

# 4. Verify kit/payload/i386-windows/dsound.dll (PE32 i386, zero leaks)
dsound="$kit/payload/i386-windows/dsound.dll"
[ -f "$dsound" ] || fail "missing $dsound"
ds_info=$(file "$dsound")
case "$ds_info" in
  *"PE32 executable"*"Intel 80386"*) ;;
  *) fail "dsound.dll unexpected file type: $ds_info" ;;
esac
if LC_ALL=C grep -aEq '(/Users/|/Volumes/|/private/var/folders/|/var/folders/)' "$dsound"; then
  fail "dsound.dll contains leaked host/build path strings"
fi
if [ -n "${HOME:-}" ] && LC_ALL=C grep -aFq "$HOME" "$dsound"; then
  fail "dsound.dll contains \$HOME leak"
fi
echo "PASS  winecoreaudio.so, winebus.so, winemac.so feature invariants and i386 dsound.dll PE32/privacy gates"

# 5. Verify kit/launch.sh (and kit/bo3-modtools.sh) SHA-256 allowlist structure
#    and live install_own_engine_module upgrade/idempotency behavior.
/usr/bin/python3 -I - "$kit" <<'PY'
import hashlib, pathlib, re, sys

kit = pathlib.Path(sys.argv[1])
launch_txt = (kit / "launch.sh").read_text(encoding="utf-8")

def extract_hashes(txt, fn_name, mod_name=None):
    sep = r"(?:\s*\\\n\s*|\s+)"
    if mod_name:
        pat = rf"{re.escape(fn_name)}\s+{re.escape(mod_name)}{sep}((?:[0-9a-f]{{64}}(?:\s*\\\n\s*|\s+))+)"
    else:
        pat = rf"{re.escape(fn_name)}{sep}((?:[0-9a-f]{{64}}(?:\s*\\\n\s*|\s+))+)"
    m = re.search(pat, txt)
    if not m:
        sys.exit(f"FAIL: missing {fn_name} {mod_name or ''} allowlist block")
    hashes = re.findall(r"\b[0-9a-f]{64}\b", m.group(1))
    if not hashes:
        sys.exit(f"FAIL: empty {fn_name} {mod_name or ''} allowlist")
    if len(hashes) != len(set(hashes)):
        sys.exit(f"FAIL: duplicate hash in {fn_name} {mod_name or ''} allowlist")
    return hashes

def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

# Baseline stock/previous digests that must remain allowlisted in launch.sh
expected_baselines = {
    "ntdll.so": [
        "d3cbebc31c425a6edeb275f1fa1dc43af6db66af452febafb799e42a534bad6f",
        "d72f4350b1a9533fa772482e6734da57b4b5f611711d57994756a71fa0778715",
        "2068ba701d0c64ec4a9a4304103380582487beaa8f6df4f98bee997c75623dfc",
        "cf6619544a4201c18b4b337f6cbc15dc6a3a2cf489ab4d3aedbadcc167d64ae4",
        "1de9e9e85c2733340b94d3414e1272b939e6e16b1ccb2a8820c1529604f976d6",
    ],
    "winebus.so": [
        "b6790857a870c4fb717b048f9524e9754548c21ccd89a30c1b04a8c4d68b64da",
    ],
    "winecoreaudio.so": [
        "570a756b9f72d4e26769431ea419719cebfbd14c9f1c52ddcd8abd2b61510883",
        "e718898df611dc623e33eb1858994a4647506e3a97db881273e942a1593411f9",
    ],
    "winemac.so": [
        "9e1546c897a168aec2387f771a058a9afae0eea0c392a98339137e6fc464bf9f",
        "61605201fb844ee08a49201a5576acbada102db678eac8fefbf77b8e6a93932f",
    ],
}

for mod, req in expected_baselines.items():
    allow = extract_hashes(launch_txt, "install_own_engine_module", mod)
    for h in req:
        if h not in allow:
            sys.exit(f"FAIL: launch.sh {mod} allowlist missing baseline digest {h}")
    cur = sha256(kit / "payload" / "x86_64-unix" / mod)
    if cur == allow[0]:
        sys.exit(f"FAIL: shipped {mod} matches stock base digest {cur} (unpatched?)")

ds_allow = extract_hashes(launch_txt, "install_own_dsound")
ds_cur = sha256(kit / "payload" / "i386-windows" / "dsound.dll")
if "c3bd733e6956709dfe8f6ebefd014a42ae862391e7292016de814dd9165258da" not in ds_allow:
    sys.exit("FAIL: launch.sh install_own_dsound missing stock i386 dsound.dll digest")
if ds_cur == ds_allow[0]:
    sys.exit("FAIL: shipped dsound.dll matches stock CrossOver digest")

# Also confirm kit/bo3-modtools.sh has identical mt_sync_module allowlists for all 4 Unix modules
bo3_mt = kit / "bo3-modtools.sh"
if bo3_mt.is_file():
    mt_txt = bo3_mt.read_text(encoding="utf-8")
    for mod in expected_baselines:
        allow = extract_hashes(launch_txt, "install_own_engine_module", mod)
        mt_allow = extract_hashes(mt_txt, "mt_sync_module", mod)
        if set(mt_allow) != set(allow):
            sys.exit(f"FAIL: bo3-modtools.sh {mod} allowlist drifted from launch.sh")
PY

# Exercise real install_own_engine_module() extracted from kit/launch.sh on ntdll.so
sed -n '/^install_own_engine_module() {/,/^}/p' "$kit/launch.sh" > "$tmp/inst_mod.sh"
test -s "$tmp/inst_mod.sh"
(
  . "$tmp/inst_mod.sh"
  engine="$tmp/fake-engine"
  mkdir -p "$engine/lib/wine/x86_64-unix"
  printf 'base=own 0.2.3\n' > "$engine/siliconium.version"

  # Allowlisted existing module gets upgraded & original preserved as .sil-original
  printf 'synthetic-old-ntdll' > "$engine/lib/wine/x86_64-unix/ntdll.so"
  old_sha=$(shasum -a 256 < "$engine/lib/wine/x86_64-unix/ntdll.so" | cut -d' ' -f1)
  install_own_engine_module ntdll.so "$old_sha"
  cmp -s "$engine/lib/wine/x86_64-unix/ntdll.so" "$kit/payload/x86_64-unix/ntdll.so" || \
    fail "install_own_engine_module did not upgrade allowlisted ntdll.so"
  [ "$(cat "$engine/lib/wine/x86_64-unix/ntdll.so.sil-original")" = "synthetic-old-ntdll" ] || \
    fail "install_own_engine_module did not preserve .sil-original"
  codesign --verify --strict "$engine/lib/wine/x86_64-unix/ntdll.so" 2>/dev/null || \
    fail "upgraded ntdll.so failed codesign verify"

  # Second call is a no-op (cmp -s) even with an unrelated allowlist
  install_own_engine_module ntdll.so 0000000000000000000000000000000000000000000000000000000000000000
  cmp -s "$engine/lib/wine/x86_64-unix/ntdll.so" "$kit/payload/x86_64-unix/ntdll.so" || \
    fail "install_own_engine_module was not idempotent"

  # Non-allowlisted custom user module is left strictly untouched
  printf 'custom-user-ntdll' > "$engine/lib/wine/x86_64-unix/ntdll.so"
  install_own_engine_module ntdll.so "$old_sha"
  [ "$(cat "$engine/lib/wine/x86_64-unix/ntdll.so")" = "custom-user-ntdll" ] || \
    fail "install_own_engine_module overwrote non-allowlisted custom module"
)
echo "PASS  launch.sh / bo3-modtools.sh SHA-256 allowlist structure and install_own_engine_module upgrade/idempotency/safety"
echo "ALL CLASSIC BINARY INVARIANT CHECKS PASSED"
