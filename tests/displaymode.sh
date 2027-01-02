#!/bin/bash
# Isolated binary, Swift unit, bash helper, and sandboxed end-to-end tests for
# kit/tools/displaymode and kit/launch.sh displaymode hardening.
# No games, real Wine, network, /Applications/Siliconium.app, or real user profiles are touched.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
sourceKit=${KIT:-$root/kit}

bash -n "$sourceKit/launch.sh" "$sourceKit/tools/steam-games.sh"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ==============================================================================
# PART 1: Compiled kit/tools/displaymode binary hygiene and read-only CLI checks
# ==============================================================================
dm_bin="$sourceKit/tools/displaymode"
dm_src="$sourceKit/tools/displaymode.swift"

[ -f "$dm_bin" ] && [ -x "$dm_bin" ]
[ -f "$dm_src" ] && [ -s "$dm_src" ]

# Thin arm64 binary with deployment target <= 14.0.
lipo_out=$(lipo -info "$dm_bin")
[[ "$lipo_out" = *"Non-fat file:"*"is architecture: arm64" ]]

minos=$(otool -l "$dm_bin" | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos /{print $2; exit}')
/usr/bin/python3 -I - "$minos" <<'PY'
import sys
ver = tuple(int(x) for x in sys.argv[1].split("."))
assert ver <= (14, 0), f"displaymode minos {sys.argv[1]} > 14.0"
PY

codesign --verify --strict "$dm_bin"

# Zero host path leaks (/Users/ or /Volumes/) in compiled binary.
leaks=$(strings -a "$dm_bin" | grep -cE '/Users/|/Volumes/' || true)
[ "$leaks" -eq 0 ]

# Zero em dashes in displaymode.swift and this test file.
/usr/bin/python3 -I - "$dm_src" "$0" <<'PY'
import sys
for path in sys.argv[1:]:
    text = open(path, "r", encoding="utf-8").read()
    assert "\u2014" not in text, f"Unexpected em dash in {path}"
PY

# Verify forward switch helper never calls legacy CGDisplaySetDisplayMode.
/usr/bin/python3 -I - "$dm_src" <<'PY'
import sys
src = open(sys.argv[1], "r", encoding="utf-8").read()
idx = src.index("func switchTo1xReliable(")
end = src.index("func usableOneX(", idx)
fwd_body = src[idx:end]
assert "CGDisplaySetDisplayMode" not in fwd_body, "switchTo1xReliable must not call legacy CGDisplaySetDisplayMode"
assert "executeForward1xSwitch(" in fwd_body
assert "func restoreModeReliable(" in src
assert "case \"1x\":" in src
case_idx = src.index("case \"1x\":")
case_end = src.index("default:", case_idx)
case_body = src[case_idx:case_end]
assert "switchTo1xReliable(" in case_body, "case 1x must use switchTo1xReliable"
assert "restoreModeReliable(" not in case_body, "case 1x must not use restoreModeReliable"
PY

# Read-only live CLI contract checks (safe: queries only, never switches modes).
cur_out=$("$dm_bin" current)
[[ "$cur_out" =~ ^[1-9][0-9]*\ [1-9][0-9]*\ [1-9][0-9]*$ ]]
plan_out=$(SIL_KEEP_UNSCALED=3 "$dm_bin" plan)
[[ "$plan_out" =~ ^[1-9][0-9]*\ [1-9][0-9]*\ [1-9][0-9]*\ (1x|kept|already|none)\ [1-9][0-9]*\ [1-9][0-9]*$ ]]
plan_full_out=$(SIL_KEEP_UNSCALED=3 "$dm_bin" plan-full)
[[ "$plan_full_out" =~ ^[1-9][0-9]*\ [1-9][0-9]*\ [1-9][0-9]*\ [1-9][0-9]*\ [1-9][0-9]*\ [1-9][0-9]*\ (1x|kept|already|none)$ ]]
info_out=$(SIL_KEEP_UNSCALED=3 "$dm_bin" info)
grep -q '^desktop_width=' <<< "$info_out"
grep -q '^game_hz=' <<< "$info_out"
grep -q '^plan=' <<< "$info_out"

echo "Part 1 (displaymode binary hygiene, architecture, minos, signing, read-only CLI) passed"

# ==============================================================================
# PART 2: Compiled Swift unit tests against the real kit/tools/displaymode.swift
# ==============================================================================
cat > "$tmp/main.swift" <<'SWIFT'
import CoreGraphics
import Foundation
import IOKit.graphics

var passed = 0
func check(_ cond: Bool, _ msg: String, file: StaticString = #file, line: UInt = #line) {
  if !cond {
    fputs("FAIL (\(file):\(line)): \(msg)\n", stderr)
    exit(1)
  }
  passed += 1
}

let fValid = UInt32(kDisplayModeValidFlag)
let fSafe = UInt32(kDisplayModeSafeFlag)
let fDefault = UInt32(kDisplayModeDefaultFlag)
let fValidSafe = fValid | fSafe
let fNative = UInt32(kDisplayModeNativeFlag)
let fInterlaced = UInt32(kDisplayModeInterlacedFlag)
let fNeverShow = UInt32(kDisplayModeNeverShowFlag)
let fRequiresPan = UInt32(kDisplayModeRequiresPanFlag)
let fStretched = UInt32(kDisplayModeStretchedFlag)
let fTV = UInt32(kDisplayModeTelevisionFlag)
let fNotGraphics = UInt32(kDisplayModeNotGraphicsQualityFlag)

func mk(
  id: Int32,
  w: Int = 2560,
  h: Int = 1440,
  pw: Int? = nil,
  ph: Int? = nil,
  hz: Double,
  flags: UInt32 = fValidSafe,
  usable: Bool = true
) -> DisplayModeDescriptor {
  DisplayModeDescriptor(
    modeID: id,
    width: w,
    height: h,
    pixelWidth: pw ?? w,
    pixelHeight: ph ?? h,
    refreshRate: hz,
    ioFlags: flags,
    usableForDesktopGUI: usable
  )
}

// --- 2A. VRR / 0 Hz unnecessary modeset prevention ---
for nomHz in [60.0, 120.0, 144.0, 160.0] {
  // 1x VRR desktop (refreshRate == 0.0) with same-Hz fixed 1x candidate and 0.0 VRR candidate
  let orig1xVRR = mk(id: 10, hz: 0.0, flags: fValidSafe)
  let modes1x = [
    orig1xVRR,
    mk(id: 11, hz: nomHz, flags: fValidSafe),
    mk(id: 12, hz: 60.0, flags: fValidSafe),
  ]
  for keep in ["", "0", "1", "2", "3"] {
    let res = decideMode(original: orig1xVRR, allModes: modes1x, width: 2560, height: 1440, keepMode: keep, nominalHz: nomHz)
    check(res.kind == "already", "VRR 1x at nominal \(nomHz) Hz (keep=\(keep)) must stay already, got \(res.kind)")
    check(res.modeIndex == nil, "VRR 1x already must not switch mode")
  }

  // HiDPI VRR desktop (refreshRate == 0.0) under Smart HiDPI (SIL_KEEP_UNSCALED=3)
  let origHiDPIVRR = mk(id: 20, pw: 5120, ph: 2880, hz: 0.0, flags: fValidSafe)
  let modesHiDPI = [
    origHiDPIVRR,
    mk(id: 21, hz: nomHz, flags: fValidSafe),
    mk(id: 22, hz: 0.0, flags: fValidSafe),
  ]
  let smartRes = decideMode(original: origHiDPIVRR, allModes: modesHiDPI, width: 2560, height: 1440, keepMode: "3", nominalHz: nomHz)
  check(smartRes.kind == "kept", "VRR HiDPI at nominal \(nomHz) Hz under keep=3 must stay kept, got \(smartRes.kind)")
  check(smartRes.modeIndex == nil, "VRR HiDPI kept must not switch mode")

  // Native HiDPI VRR desktop under KEEP_HIDPI=1
  let origNativeVRR = mk(id: 25, pw: 5120, ph: 2880, hz: 0.0, flags: fValidSafe | fNative)
  let nativeRes = decideMode(original: origNativeVRR, allModes: modesHiDPI, width: 2560, height: 1440, keepMode: "1", nominalHz: nomHz)
  check(nativeRes.kind == "kept", "Native VRR HiDPI at nominal \(nomHz) Hz under keep=1 must stay kept, got \(nativeRes.kind)")
}

// VRR HiDPI at 60 Hz nominal WITH genuinely faster 120 Hz 1x mode DOES upgrade to 1x
do {
  let origVRR60 = mk(id: 30, pw: 5120, ph: 2880, hz: 0.0, flags: fValidSafe | fNative)
  let fast120 = mk(id: 31, hz: 120.0, flags: fValidSafe)
  let r3 = decideMode(original: origVRR60, allModes: [origVRR60, fast120], width: 2560, height: 1440, keepMode: "3", nominalHz: 60.0)
  check(r3.kind == "1x" && r3.mode.modeID == 31, "VRR 60 Hz HiDPI with 120 Hz 1x must upgrade under keep=3")
  let r1 = decideMode(original: origVRR60, allModes: [origVRR60, fast120], width: 2560, height: 1440, keepMode: "1", nominalHz: 60.0)
  check(r1.kind == "1x" && r1.mode.modeID == 31, "VRR 60 Hz Native HiDPI with 120 Hz 1x must upgrade under keep=1")
}

// Candidate with 0.0 Hz must NEVER falsely beat a fixed-Hz original (even if nominal fallback is 60 > 50)
do {
  let orig50 = mk(id: 35, pw: 5120, ph: 2880, hz: 50.0, flags: fValidSafe)
  let cand0 = mk(id: 36, hz: 0.0, flags: fValidSafe)
  let r = decideMode(original: orig50, allModes: [orig50, cand0], width: 2560, height: 1440, keepMode: "3", nominalHz: 60.0)
  check(r.kind == "kept", "0.0 Hz candidate must not falsely trigger faster over 50 Hz original")
}

// Fixed-Hz policy: preserve desktop wire timing (zero DP retrain blackout) for
// user-chosen Hz and tiny < 15 Hz jumps unless SIL_BOOST_HZ=1, while still
// upgrading genuinely capped HiDPI panels (60 Hz HiDPI -> 120 Hz 1x).
do {
  // Tiny < 15 Hz jump (157 -> 160 Hz) stays at 157 Hz by default, upgrades with boostHz=true
  let orig157 = mk(id: 40, w: 2304, h: 1296, pw: 4608, ph: 2592, hz: 157.0, flags: fValidSafe | fNative)
  let mode160 = mk(id: 41, w: 2304, h: 1296, hz: 160.0, flags: fValidSafe)
  let mode157 = mk(id: 42, w: 2304, h: 1296, hz: 157.0, flags: fValidSafe)
  for keep in ["1", "3"] {
    let stay = decideMode(original: orig157, allModes: [orig157, mode157, mode160], width: 2304, height: 1296, keepMode: keep, nominalHz: 157.0)
    check(stay.kind == "kept" && stay.modeIndex == nil, "157 Hz HiDPI with 157/160 1x must stay kept by default (keep=\(keep)), got \(stay.kind)")
    let up = decideMode(original: orig157, allModes: [orig157, mode157, mode160], width: 2304, height: 1296, keepMode: keep, nominalHz: 157.0, boostHz: true)
    check(up.kind == "1x" && up.mode.modeID == 41, "157 Hz HiDPI -> 160 Hz 1x must upgrade with boostHz=true (keep=\(keep))")
  }
  // Scaled HiDPI at 157 Hz under keep=0/1 picks same-Hz 157 Hz 1x (not 160 Hz) unless boostHz=true
  let scaled157 = mk(id: 45, w: 2304, h: 1296, pw: 4608, ph: 2592, hz: 157.0, flags: fValidSafe)
  for keep in ["0", "1"] {
    let same = decideMode(original: scaled157, allModes: [scaled157, mode157, mode160], width: 2304, height: 1296, keepMode: keep, nominalHz: 157.0)
    check(same.kind == "1x" && same.mode.modeID == 42, "Scaled 157 Hz HiDPI (keep=\(keep)) must pick 157 Hz 1x by default, got id=\(same.mode.modeID)")
    let boost = decideMode(original: scaled157, allModes: [scaled157, mode157, mode160], width: 2304, height: 1296, keepMode: keep, nominalHz: 157.0, boostHz: true)
    check(boost.kind == "1x" && boost.mode.modeID == 41, "Scaled 157 Hz HiDPI (keep=\(keep), boostHz=true) must pick 160 Hz 1x")
  }

  // User-chosen 144 Hz on a 157 Hz-capable HiDPI display (external 4K display):
  // stays 144 Hz (kept under keep=3, 144 Hz 1x under keep=0/1, 1920x1080 144 Hz 1x for DX12),
  // and upgrades to 157 Hz only with boostHz=true (SIL_BOOST_HZ=1).
  let xbHi157 = mk(id: 90, w: 2048, h: 1152, pw: 4096, ph: 2304, hz: 157.0, flags: fValidSafe)
  let xb1x157 = mk(id: 91, w: 2048, h: 1152, hz: 157.0, flags: fValidSafe)
  let xb1x144 = mk(id: 92, w: 2048, h: 1152, hz: 144.0, flags: fValidSafe)
  let xbHi144 = mk(id: 93, w: 2048, h: 1152, pw: 4096, ph: 2304, hz: 144.0, flags: fValidSafe)
  let xb1080_157 = mk(id: 82, w: 1920, h: 1080, hz: 157.0, flags: fValidSafe)
  let xb1080_144 = mk(id: 84, w: 1920, h: 1080, hz: 144.0, flags: fValidSafe)
  let xbModes = [xbHi157, xb1x157, xb1x144, xbHi144, xb1080_157, xb1080_144]

  let xbSmart = decideMode(original: xbHi144, allModes: xbModes, width: 2048, height: 1152, keepMode: "3", nominalHz: 144.0)
  check(xbSmart.kind == "kept" && xbSmart.modeIndex == nil && xbSmart.mode.refreshRate == 144.0,
        "144 Hz desktop on 157 Hz-capable HiDPI display must stay kept under keep=3, got \(xbSmart.kind) \(xbSmart.mode.refreshRate)")
  for keep in ["0", "1"] {
    let xbOneX = decideMode(original: xbHi144, allModes: xbModes, width: 2048, height: 1152, keepMode: keep, nominalHz: 144.0)
    check(xbOneX.kind == "1x" && xbOneX.mode.modeID == 92 && xbOneX.mode.refreshRate == 144.0,
          "144 Hz desktop under keep=\(keep) must pick 144 Hz 1x (id=92), got id=\(xbOneX.mode.modeID) hz=\(xbOneX.mode.refreshRate)")
  }
  let xbDX12 = decideMode(original: xbHi144, allModes: xbModes, width: 1920, height: 1080, keepMode: "0", nominalHz: 144.0)
  check(xbDX12.kind == "1x" && xbDX12.mode.modeID == 84 && xbDX12.mode.refreshRate == 144.0,
        "144 Hz desktop -> 1920x1080 1x must pick 144 Hz (id=84), got id=\(xbDX12.mode.modeID) hz=\(xbDX12.mode.refreshRate)")

  // SIL_BOOST_HZ=1 opt-in upgrades 144 Hz -> 157 Hz
  let xbBoostSmart = decideMode(original: xbHi144, allModes: xbModes, width: 2048, height: 1152, keepMode: "3", nominalHz: 144.0, boostHz: true)
  check(xbBoostSmart.kind == "1x" && xbBoostSmart.mode.modeID == 91, "SIL_BOOST_HZ=1 under keep=3 must upgrade 144 -> 157 Hz 1x")
  let xbBoostDX12 = decideMode(original: xbHi144, allModes: xbModes, width: 1920, height: 1080, keepMode: "0", nominalHz: 144.0, boostHz: true)
  check(xbBoostDX12.kind == "1x" && xbBoostDX12.mode.modeID == 82, "SIL_BOOST_HZ=1 for 1920x1080 must pick 157 Hz 1x")

  // User-chosen 120 Hz on a 157 Hz-capable HiDPI display (> 15 Hz gap, but HiDPI already offers 157 Hz) stays 120 Hz
  let xbHi120 = mk(id: 94, w: 2048, h: 1152, pw: 4096, ph: 2304, hz: 120.0, flags: fValidSafe)
  let xb1x120 = mk(id: 95, w: 2048, h: 1152, hz: 120.0, flags: fValidSafe)
  let xb120Modes = [xbHi157, xb1x157, xbHi120, xb1x120]
  let xb120Smart = decideMode(original: xbHi120, allModes: xb120Modes, width: 2048, height: 1152, keepMode: "3", nominalHz: 120.0)
  check(xb120Smart.kind == "kept" && xb120Smart.modeIndex == nil, "User-chosen 120 Hz on 157 Hz-capable HiDPI display must stay kept under keep=3")
  let xb120OneX = decideMode(original: xbHi120, allModes: xb120Modes, width: 2048, height: 1152, keepMode: "0", nominalHz: 120.0)
  check(xb120OneX.kind == "1x" && xb120OneX.mode.modeID == 95, "User-chosen 120 Hz on 157 Hz-capable HiDPI display under keep=0 must pick 120 Hz 1x")

  // Genuinely capped 60 Hz HiDPI -> 120 Hz 1x STILL upgrades (even when a 60 Hz 1x mode exists)
  let orig60 = mk(id: 43, pw: 5120, ph: 2880, hz: 60.0, flags: fValidSafe | fNative)
  let mode60_1x = mk(id: 46, hz: 60.0, flags: fValidSafe)
  let mode120 = mk(id: 44, hz: 120.0, flags: fValidSafe)
  for keep in ["1", "3"] {
    let up = decideMode(original: orig60, allModes: [orig60, mode60_1x, mode120], width: 2560, height: 1440, keepMode: keep, nominalHz: 60.0)
    check(up.kind == "1x" && up.mode.modeID == 44, "Capped 60 Hz HiDPI -> 120 Hz 1x must still upgrade (keep=\(keep))")
  }
  // Equal-Hz scaled HiDPI still respects keepMode 0/1 -> 1x and 2/3 -> kept
  check(decideMode(original: scaled157, allModes: [scaled157, mode157], width: 2304, height: 1296, keepMode: "0", nominalHz: 157.0).kind == "1x", "keep=0 switches scaled HiDPI")
  check(decideMode(original: scaled157, allModes: [scaled157, mode157], width: 2304, height: 1296, keepMode: "1", nominalHz: 157.0).kind == "1x", "keep=1 switches scaled HiDPI")
  check(decideMode(original: scaled157, allModes: [scaled157, mode157], width: 2304, height: 1296, keepMode: "2", nominalHz: 157.0).kind == "kept", "keep=2 keeps scaled HiDPI")
  check(decideMode(original: scaled157, allModes: [scaled157, mode157], width: 2304, height: 1296, keepMode: "3", nominalHz: 157.0).kind == "kept", "keep=3 keeps scaled HiDPI")
}

// --- 2B. Unsafe / interlaced / invalid / non-desktop mode filtering ---
do {
  let orig = mk(id: 100, w: 1920, h: 1080, pw: 3840, ph: 2160, hz: 60.0, flags: fValidSafe)
  let badModes = [
    mk(id: 101, w: 1920, h: 1080, hz: 120.0, flags: fValid, usable: false),                    // !isUsableForDesktopGUI
    mk(id: 102, w: 1920, h: 1080, hz: 120.0, flags: fValidSafe | fInterlaced, usable: true),   // interlaced 1080i
    mk(id: 103, w: 1920, h: 1080, hz: 120.0, flags: fValidSafe | fNeverShow, usable: true),    // NeverShow
    mk(id: 104, w: 1920, h: 1080, hz: 120.0, flags: fValidSafe | fRequiresPan, usable: true),  // RequiresPan
    mk(id: 105, w: 1920, h: 1080, hz: 120.0, flags: fSafe, usable: true),                      // non-zero without ValidFlag
  ]
  for m in badModes {
    check(!isSafeDesktopMode(m), "Mode id=\(m.modeID) flags=0x\(String(m.ioFlags, radix: 16)) usable=\(m.usableForDesktopGUI) must be rejected")
  }
  let noneRes = decideMode(original: orig, allModes: [orig] + badModes, width: 1920, height: 1080, keepMode: "0", nominalHz: 60.0)
  check(noneRes.kind == "none" && noneRes.modeIndex == nil, "Must return none instead of switching to unsafe/non-desktop modes, got \(noneRes.kind)")

  // Zero ioFlags with usableForDesktopGUI == true MUST be accepted (virtual / Apple Silicon panel safety)
  let zeroFlagOk = mk(id: 106, w: 1920, h: 1080, hz: 60.0, flags: 0, usable: true)
  check(isSafeDesktopMode(zeroFlagOk), "ioFlags=0 with usable=true must be accepted")
  let okRes = decideMode(original: orig, allModes: [orig] + badModes + [zeroFlagOk], width: 1920, height: 1080, keepMode: "0", nominalHz: 60.0)
  check(okRes.kind == "1x" && okRes.mode.modeID == 106, "Should pick valid progressive mode id=106 over bad 120 Hz modes")
}

// --- 2C. Deterministic equal-Hz tie-breaking (order-independent) ---
do {
  // Priority: Safe > non-stretched > non-TV > compat flags > Default > exact flags > higher Hz > modeID
  func assertBestWins(_ winner: DisplayModeDescriptor, over loser: DisplayModeDescriptor, origFlags: UInt32, label: String) {
    let fwd = bestOneXIndex(in: [loser, winner], originalFlags: origFlags, nominalHz: 60.0)
    let rev = bestOneXIndex(in: [winner, loser], originalFlags: origFlags, nominalHz: 60.0)
    check(fwd == 1, "\(label): winner must beat loser (forward order)")
    check(rev == 0, "\(label): winner must beat loser (reverse order)")
  }

  // Safe beats non-safe (even 59.94 vs 60.0 within 0.5 Hz)
  assertBestWins(
    mk(id: 201, hz: 59.94, flags: fValidSafe),
    over: mk(id: 200, hz: 60.0, flags: fValid),
    origFlags: fValidSafe,
    label: "SafeFlag > non-safe"
  )
  // Non-stretched beats stretched
  assertBestWins(
    mk(id: 203, hz: 144.0, flags: fValidSafe),
    over: mk(id: 202, hz: 144.0, flags: fValidSafe | fStretched),
    origFlags: fValidSafe,
    label: "non-stretched > stretched"
  )
  // Non-TV beats TV
  assertBestWins(
    mk(id: 205, hz: 60.0, flags: fValidSafe),
    over: mk(id: 204, hz: 60.0, flags: fValidSafe | fTV),
    origFlags: fValidSafe | fTV,
    label: "non-TV > TV"
  )
  // Compatible flags (ignoring Native/Default) beats non-matching flags
  assertBestWins(
    mk(id: 207, hz: 160.0, flags: fValidSafe),
    over: mk(id: 206, hz: 160.0, flags: fValidSafe | fNotGraphics),
    origFlags: fValidSafe | fNative,
    label: "compat original flags > NotGraphicsQuality"
  )
  // Default flag beats non-default when higher criteria tie
  assertBestWins(
    mk(id: 209, hz: 160.0, flags: fValidSafe | fDefault),
    over: mk(id: 208, hz: 160.0, flags: fValidSafe),
    origFlags: fValidSafe,
    label: "DefaultFlag > non-default"
  )
  // Higher exact Hz beats lower within 0.5 Hz when all flags match
  assertBestWins(
    mk(id: 211, hz: 60.0, flags: fValidSafe),
    over: mk(id: 210, hz: 59.94, flags: fValidSafe),
    origFlags: fValidSafe,
    label: "60.0 Hz > 59.94 Hz when flags equal"
  )
  // Lower modeID breaks final tie deterministically
  assertBestWins(
    mk(id: 212, hz: 160.0, flags: fValidSafe),
    over: mk(id: 213, hz: 160.0, flags: fValidSafe),
    origFlags: fValidSafe,
    label: "smaller modeID breaks identical tie"
  )

  // selectSetModeIndex prefers safe non-TV mode near targetHz
  let setPool = [
    mk(id: 220, hz: 60.0, flags: fValidSafe | fTV),
    mk(id: 221, hz: 60.0, flags: fValidSafe),
    mk(id: 222, hz: 144.0, flags: fValidSafe),
  ]
  let setIdx = selectSetModeIndex(in: setPool, targetHz: 60.0, originalFlags: fValidSafe, nominalHz: 60.0)
  check(setIdx == 1, "selectSetModeIndex must pick non-TV 60 Hz mode")
}

// --- 2D. findFreshModeIndex() ioFlags tie-breaking & dimension safety ---
do {
  let spec = ModeSpec(modeID: 500, width: 2560, height: 1440, pixelWidth: 5120, pixelHeight: 2880, hzMilli: 144000, ioFlags: fValidSafe | fNative)
  let tvMode = mk(id: 601, pw: 5120, ph: 2880, hz: 144.0, flags: fValidSafe | fTV)
  let plainMode = mk(id: 602, pw: 5120, ph: 2880, hz: 144.0, flags: fValidSafe)
  let exactFlagsMode = mk(id: 603, pw: 5120, ph: 2880, hz: 144.0, flags: fValidSafe | fNative)

  let freshA = [tvMode, plainMode, exactFlagsMode]
  let freshB = [exactFlagsMode, plainMode, tvMode]
  check(findFreshModeIndex(in: freshA, id: 500, spec: spec) == 2, "findFreshModeIndex must prefer exact spec.ioFlags (order A)")
  check(findFreshModeIndex(in: freshB, id: 500, spec: spec) == 0, "findFreshModeIndex must prefer exact spec.ioFlags (order B)")

  // Without exact flags match, prefers fewest differing flag bits (plainMode differs by 1 bit, tvMode by 2 bits)
  let freshC = [tvMode, plainMode]
  check(findFreshModeIndex(in: freshC, id: 500, spec: spec) == 1, "findFreshModeIndex must prefer closest ioFlags bitmask")

  // Never falls back to ID-only match when dimensions differ
  let wrongDims = mk(id: 500, w: 3840, h: 2160, pw: 3840, ph: 2160, hz: 144.0, flags: fValidSafe)
  check(findFreshModeIndex(in: [wrongDims], id: 500, spec: spec) == nil, "findFreshModeIndex must never match wrong dimensions by ID alone")
}

// --- 2E. Bounded forward 1x switch policy (executeForward1xSwitch) ---
do {
  // Fast success on attempt 1 with settleTries == 30
  var applyCalls = 0
  var observedTries = 0
  var sleeps = 0
  let r1 = executeForward1xSwitch(
    modeID: 99,
    resolveMode: { 99 },
    currentMatches: { _ in false },
    applyForSession: { _ in applyCalls += 1; return (true, .success) },
    waitUntilSettled: { _, tries in observedTries = tries; return true },
    sleepMicros: { _ in sleeps += 1 }
  )
  check(r1.ok && r1.attempts == 1 && applyCalls == 1 && observedTries == 30 && sleeps == 0, "Fast forward switch should succeed in 1 attempt with 30 settle tries")

  // Transient error on attempt 1 -> retries once and succeeds on attempt 2
  applyCalls = 0
  sleeps = 0
  let r2 = executeForward1xSwitch(
    modeID: 99,
    resolveMode: { 99 },
    currentMatches: { _ in false },
    applyForSession: { _ in
      applyCalls += 1
      return applyCalls == 1 ? (false, .cannotComplete) : (true, .success)
    },
    waitUntilSettled: { _, _ in true },
    sleepMicros: { _ in sleeps += 1 }
  )
  check(r2.ok && r2.attempts == 2 && applyCalls == 2 && sleeps == 1, "Transient error should retry once and succeed")

  // Repeated transient error caps strictly at 2 attempts
  applyCalls = 0
  sleeps = 0
  let r3 = executeForward1xSwitch(
    modeID: 99,
    resolveMode: { 99 },
    currentMatches: { _ in false },
    applyForSession: { _ in applyCalls += 1; return (false, .cannotComplete) },
    waitUntilSettled: { _, _ in false },
    sleepMicros: { _ in sleeps += 1 }
  )
  check(!r3.ok && r3.attempts == 2 && applyCalls == 2 && sleeps == 1, "Transient errors must cap strictly at 2 .forSession attempts")
  check(r3.detail == "forSession err=\(CGError.cannotComplete.rawValue)", "Unexpected detail: \(r3.detail)")

  // Non-transient CGError codes fast-abort on attempt 1 with zero retries and zero sleeps
  let nonTransient: [CGError] = [.illegalArgument, .invalidOperation, .notImplemented, .rangeCheck, .typeCheck]
  for code in nonTransient {
    applyCalls = 0
    sleeps = 0
    let r = executeForward1xSwitch(
      modeID: 99,
      resolveMode: { 99 },
      currentMatches: { _ in false },
      applyForSession: { _ in applyCalls += 1; return (false, code) },
      waitUntilSettled: { _, _ in false },
      sleepMicros: { _ in sleeps += 1 }
    )
    check(!r.ok && r.attempts == 1 && applyCalls == 1 && sleeps == 0, "Non-transient error \(code.rawValue) must fast-abort after 1 attempt")
    check(r.detail == "forSession err=\(code.rawValue)", "Non-transient detail must preserve forSession err prefix")
  }

  // Already matched mode skips modeset completely
  applyCalls = 0
  let rAlready = executeForward1xSwitch(
    modeID: 99,
    resolveMode: { 99 },
    currentMatches: { _ in true },
    applyForSession: { _ in applyCalls += 1; return (true, .success) },
    waitUntilSettled: { _, _ in true },
    sleepMicros: { _ in }
  )
  check(rAlready.ok && rAlready.attempts == 0 && applyCalls == 0 && rAlready.detail == "already matched", "Already matched must make 0 apply calls")
}

print("Swift displaymode unit tests passed (\(passed) assertions)")
SWIFT

swiftc -DDISPLAYMODE_TEST -target arm64-apple-macosx14.0 "$dm_src" "$tmp/main.swift" -o "$tmp/displaymode-unit"
"$tmp/displaymode-unit"

echo "Part 2 (Swift unit tests for VRR 0 Hz, unsafe filtering, tie-breaking, findFreshMode, forward retry cap) passed"

# ==============================================================================
# PART 3: Direct unit tests of kit/launch.sh helpers (hold_1x_size, steam_cfg_is_windowed)
# ==============================================================================
helper_lib="$tmp/dm-helpers.sh"
/usr/bin/python3 -I - "$sourceKit/launch.sh" "$helper_lib" <<'PY'
import sys
src = open(sys.argv[1], "r", encoding="utf-8").read().splitlines()
wanted = [
    "cfg_get_cvar() {",
    "keep_hidpi() {",
    "hold_1x_size() {",
    "steam_cfg_is_windowed() {",
]
out = []
for marker in wanted:
    idx = next((i for i, line in enumerate(src) if line.startswith(marker)), None)
    if idx is None:
        raise SystemExit(f"Missing helper definition: {marker}")
    depth = 0
    for j in range(idx, len(src)):
        line = src[j]
        out.append(line)
        if j == idx:
            depth = 1
        elif line == "}":
            depth = 0
            break
    if depth != 0:
        raise SystemExit(f"Unterminated helper definition: {marker}")
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(out) + "\n")
PY

(
  home="$tmp/unit/home"
  kit="$tmp/unit/kit"
  WINEPREFIX="$home/prefix"
  mkdir -p "$home/logs" "$kit/tools" "$WINEPREFIX"
  . "$sourceKit/tools/steam-games.sh"
  . "$helper_lib"

  stop_displaymode() { :; }
  log_cap() { :; }

  cat > "$kit/tools/displaymode" <<'STUB'
#!/bin/bash
[ -n "${STUB_DM_DELAY:-}" ] && /bin/sleep "$STUB_DM_DELAY"
printf '%s\n' "$STUB_DM_LINE"
STUB
  chmod +x "$kit/tools/displaymode"

  # --- 3A. hold_1x_size reverts hz & maxfps to cur_hz on display_1x_unavailable=1 ---
  t=steam s_id=cod4 mtld3d_active=1 wmgl_active=0 KEEP_HIDPI=0 DISPLAY_MODE=1
  unset MAXFPS
  cur_hz=144 hz=160 maxfps=160 held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: could not switch mode (forSession err=1001)" \
    hold_1x_size "2560 1440"
  [ "$display_1x_unavailable" = 1 ]
  [ "$hz" = 144 ]
  [ "$maxfps" = 144 ]
  [ -z "$held_1x_res" ]

  # Explicit user MAXFPS is preserved while hz reverts to desktop cur_hz
  cur_hz=144 hz=160 MAXFPS=120 maxfps=120 held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_LINE="displaymode: no 1x 2560x1440 mode; watching pid 999" \
    hold_1x_size "2560 1440"
  [ "$display_1x_unavailable" = 1 ]
  [ "$hz" = 144 ]
  [ "$maxfps" = 120 ]
  unset MAXFPS

  # Slow link retrain (>0.2 s) waits for live displaymode and keeps promoted 160 Hz
  cur_hz=144 hz=160 maxfps=160 held_1x= held_1x_res= display_1x_unavailable=0
  STUB_DM_DELAY=0.25 STUB_DM_LINE="displaymode: 2560x1440 at 1x, 160 Hz, until pid 999 ends" \
    hold_1x_size "2560 1440"
  [ "$display_1x_unavailable" = 0 ]
  [ "$hz" = 160 ]
  [ "$maxfps" = 160 ]
  [ "$held_1x_res" = "2560x1440" ]

  # --- 3B. steam_cfg_is_windowed strictly gated by STEAM_SCREEN=0 + framed windowed config ---
  cod4_dir="$tmp/unit/cod4"
  mkdir -p "$cod4_dir/players/profiles/Player"
  printf 'Player\r\n' > "$cod4_dir/players/profiles/active.txt"
  printf 'seta r_fullscreen "0"\r\n' > "$cod4_dir/players/profiles/Player/config.cfg"

  dir="$cod4_dir" s_id=cod4 s_part=sp s_client=own
  STEAM_SCREEN=0 steam_cfg_is_windowed
  ! STEAM_SCREEN=1 steam_cfg_is_windowed
  ! (unset STEAM_SCREEN; steam_cfg_is_windowed)

  # Fullscreen config under STEAM_SCREEN=0 must NOT skip hold_1x_size
  printf 'seta r_fullscreen "1"\r\n' > "$cod4_dir/players/profiles/Player/config.cfg"
  ! STEAM_SCREEN=0 steam_cfg_is_windowed

  # Missing r_fullscreen under STEAM_SCREEN=0 must NOT skip hold_1x_size
  printf 'seta r_mode "1920x1080"\r\n' > "$cod4_dir/players/profiles/Player/config.cfg"
  ! STEAM_SCREEN=0 steam_cfg_is_windowed

  # CoD4X reads from c4_home/players/profiles/<active>/config_mp.cfg
  c4_dir="$tmp/unit/cod4x-home"
  mkdir -p "$c4_dir/players/profiles/MPUser"
  printf 'MPUser\n' > "$c4_dir/players/profiles/active.txt"
  printf 'seta r_fullscreen "0"\n' > "$c4_dir/players/profiles/MPUser/config_mp.cfg"
  dir="$cod4_dir" c4_home="$c4_dir" s_id=cod4 s_part=mp s_client=cod4x
  STEAM_SCREEN=0 steam_cfg_is_windowed
  ! STEAM_SCREEN=1 steam_cfg_is_windowed

  # Borderless Fullscreen (r_noborder=1 or r_displayMode="windowed (no border)") must NOT skip hold_1x_size
  mw2_dir="$tmp/unit/mw2"
  mkdir -p "$mw2_dir/players"
  dir="$mw2_dir" s_id=mw2 s_part=sp s_client=own
  printf 'seta r_fullscreen "0"\nseta r_noborder "1"\n' > "$mw2_dir/players/config.cfg"
  ! STEAM_SCREEN=0 steam_cfg_is_windowed
  printf 'seta r_fullscreen "0"\nseta r_displayMode "windowed (no border)"\n' > "$mw2_dir/players/config.cfg"
  ! STEAM_SCREEN=0 steam_cfg_is_windowed
  printf 'seta r_fullscreen "1"\nseta r_displayMode "windowed"\n' > "$mw2_dir/players/config.cfg"
  STEAM_SCREEN=0 steam_cfg_is_windowed
)

echo "Part 3 (launch.sh hold_1x_size cur_hz revert and steam_cfg_is_windowed unit tests) passed"

# ==============================================================================
# PART 4: Sandboxed end-to-end kit/launch.sh tests (CoD4, IW4X, SIL_BORDERLESS_DIRECT)
# ==============================================================================
sb="$tmp/e2e"
sb_kit="$sb/kit"
sb_bin="$sb/bin"
export SIL_HOME="$sb/home"
mkdir -p "$sb_kit" "$sb_bin" "$SIL_HOME/logs" "$SIL_HOME/cache"

cp "$sourceKit/launch.sh" "$sb_kit/launch.sh"
cp -R "$sourceKit/tools" "$sb_kit/tools"
mkdir -p "$sb_kit/payload/mtld3d/x86_64-unix" \
         "$sb_kit/payload/mtld3d/i386-windows" \
         "$sb_kit/payload/mtld3d/x86_64-windows" \
         "$sb_kit/payload/mtld3d/prefix-markers/syswow64" \
         "$sb_kit/payload/mtld3d/prefix-markers/system32" \
         "$sb_kit/payload/dxmt/x86_64-unix" \
         "$sb_kit/payload/dxmt/x86_64-windows" \
         "$sb_kit/payload/dxmt/i386-windows"
printf 'mtld3d-so' > "$sb_kit/payload/mtld3d/x86_64-unix/mtld3d.so"
printf 'd3d9-32'   > "$sb_kit/payload/mtld3d/i386-windows/d3d9.dll"
printf 'mtld3d-32' > "$sb_kit/payload/mtld3d/i386-windows/mtld3d.dll"
printf 'd3d9-64'   > "$sb_kit/payload/mtld3d/x86_64-windows/d3d9.dll"
printf 'mtld3d-64' > "$sb_kit/payload/mtld3d/x86_64-windows/mtld3d.dll"
printf 'marker-32' > "$sb_kit/payload/mtld3d/prefix-markers/syswow64/mtld3d.dll"
printf 'marker-64' > "$sb_kit/payload/mtld3d/prefix-markers/system32/mtld3d.dll"
printf 'wm-so'     > "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"
printf 'wm-64'     > "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll"
printf 'd11-64'    > "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"
printf 'wm-32'     > "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"
printf 'd11-32'    > "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"

for stub in curl defaults codesign xattr pkill pgrep; do
  cat > "$sb_bin/$stub" <<'STUB'
#!/bin/bash
exit 1
STUB
done
printf '#!/bin/bash\nexit 0\n' > "$sb_bin/defaults"
printf '#!/bin/bash\nexit 0\n' > "$sb_bin/codesign"
printf '#!/bin/bash\nexit 0\n' > "$sb_bin/pkill"
printf '#!/bin/bash\n/bin/sleep 0.02\n' > "$sb_bin/sleep"
printf '#!/bin/bash\nprintf "15.8.3\\n"\n' > "$sb_bin/sw_vers"
cat > "$sb_bin/ps" <<'STUB'
#!/bin/bash
if [ "${1:-}" = "-axo" ] && [ -n "${STUB_STEAM_EXE:-}" ]; then
  cnt=0
  [ -f "$SIL_HOME/stub-ps-count" ] && cnt=$(cat "$SIL_HOME/stub-ps-count")
  cnt=$((cnt + 1))
  printf '%s' "$cnt" > "$SIL_HOME/stub-ps-count"
  if [ "$cnt" -le 2 ]; then
    printf '42424 %s\n' "$STUB_STEAM_EXE"
  fi
  exit 0
fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "%cpu=" ]; then printf '80.0\n'; exit 0; fi
if [ "${1:-}" = "-o" ] && [ "${2:-}" = "comm=" ]; then printf '%s\n' "${STUB_STEAM_EXE:-}"; exit 0; fi
exit 0
STUB
chmod 700 "$sb_bin/"*

# Controllable displaymode stub that records every invocation.
cat > "$sb_kit/tools/displaymode" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$SIL_HOME/dm-calls.log"
w=${STUB_DW:-2560}
h=${STUB_DH:-1440}
cur_hz=${STUB_CUR_HZ:-144}
plan_hz=${STUB_PLAN_HZ:-160}
kind=${STUB_PLAN_KIND:-1x}
case "${1:-}" in
  restore|restore-gamma) exit 0 ;;
  current) printf '%s %s %s\n' "$w" "$h" "$cur_hz" ;;
  name) printf 'Stub Display\n' ;;
  plan-full) printf '%s %s %s %s %s %s %s\n' "$w" "$h" "$cur_hz" "$w" "$h" "$plan_hz" "$kind" ;;
  *)
    case "${STUB_HOLD_RESULT:-switch}" in
      fail)   printf 'displaymode: could not switch mode (forSession err=1001)\n'; exit 1 ;;
      none)   printf 'displaymode: no 1x %sx%s mode; watching pid %s\n' "$1" "$2" "${3:-0}" ;;
      switch) printf 'displaymode: %sx%s at 1x, %s Hz, until pid %s ends\n' "$1" "$2" "$plan_hz" "${3:-0}" ;;
      *)      printf "displaymode: kept the desktop's %sx%s mode (HiDPI at %sx%s, %s Hz); watching pid %s\n" "$1" "$2" "$1" "$2" "$cur_hz" "${3:-0}" ;;
    esac ;;
esac
STUB
chmod 700 "$sb_kit/tools/displaymode"

eng="$SIL_HOME/engine"
mkdir -p "$eng/bin" "$eng/lib/wine/x86_64-unix" "$eng/lib/wine/x86_64-windows" "$eng/lib/wine/i386-windows"
printf '1.6.0\n' > "$eng/siliconium.version"
cp "$sb_kit/payload/dxmt/x86_64-unix/winemetal.so"     "$eng/lib/wine/x86_64-unix/winemetal.so"
cp "$sb_kit/payload/dxmt/x86_64-windows/winemetal.dll" "$eng/lib/wine/x86_64-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/x86_64-windows/d3d11.dll"     "$eng/lib/wine/x86_64-windows/d3d11.dll"
cp "$sb_kit/payload/dxmt/i386-windows/winemetal.dll"   "$eng/lib/wine/i386-windows/winemetal.dll"
cp "$sb_kit/payload/dxmt/i386-windows/d3d11.dll"       "$eng/lib/wine/i386-windows/d3d11.dll"
touch "$eng/lib/wine/x86_64-unix/"{winemac.so,winecoreaudio.so,ntdll.so,winebus.so} \
      "$eng/lib/wine/i386-windows/"{xinput1_3.dll,dsound.dll,d3d9.dll} \
      "$eng/lib/wine/x86_64-windows/winebus.sys"
printf '#!/bin/bash\nexit 0\n' > "$eng/bin/wineserver"
printf '#!/bin/bash\nexit 0\n' > "$eng/bin/x87sidecar"
cat > "$eng/lib/wine/x86_64-unix/wine" <<'STUB'
#!/bin/bash
case "${1:-}" in
  regedit|wineboot|cmd) exit 0 ;;
esac
{
  printf 'MTLD3D_CONFIG=%s\n' "${MTLD3D_CONFIG:-}"
  printf 'SIL_BORDERLESS_DIRECT=%s\n' "${SIL_BORDERLESS_DIRECT:-}"
  printf 'ARGV=%s\n' "$*"
} > "$SIL_HOME/wine-last.env"
exit 0
STUB
chmod 700 "$eng/bin/wineserver" "$eng/bin/x87sidecar" "$eng/lib/wine/x86_64-unix/wine"

seed_prefix() {
  local pfx=$1
  mkdir -p "$pfx/drive_c/windows/system32" "$pfx/drive_c/windows/syswow64" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium/bin" \
           "$pfx/drive_c/users/crossover/AppData/Local/Plutonium/storage"
  printf 'WINE REGISTRY Version 2\n\n[Software\\\\Wine]\n' > "$pfx/system.reg"
  printf 'WINE REGISTRY Version 2\n\n[Environment]\n' > "$pfx/user.reg"
}
seed_prefix "$SIL_HOME/prefix"
seed_prefix "$SIL_HOME/prefix-steam"

mkdir -p "$sb/games/own-cod4/players/profiles/Player" "$sb/games/iw4/main" "$sb/games/iw4/zone" "$sb/games/iw4/players"
touch "$sb/games/own-cod4/iw3sp.exe" "$sb/games/iw4/iw4x.exe"
printf 'Player\r\n' > "$sb/games/own-cod4/players/profiles/active.txt"
: > "$sb/games/iw4/players/.sil-defaults-iw4x_config.cfg"
printf 'OWN_COD4_DIR=%s\nIW4_DIR=%s\n' "$sb/games/own-cod4" "$sb/games/iw4" > "$SIL_HOME/settings.conf"

reg_has() { LC_ALL=C grep -Fq "$2" "$1/user.reg"; }
env_val() { sed -n "s/^$1=//p" "$SIL_HOME/wine-last.env"; }
run_launch() {
  rm -f "$SIL_HOME/wine-last.env" "$SIL_HOME/stub-ps-count" "$SIL_HOME/dm-calls.log"
  if ! PATH="$sb_bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    GAME_MODE=0 X87=0 RUMBLE_FIX=0 DSOUND_SSE=0 \
    /bin/bash "$sb_kit/launch.sh" "$@" >"$sb/run.out" 2>"$sb/run.err"; then
    echo "run_launch $* failed:" >&2
    cat "$sb/run.out" "$sb/run.err" >&2
    return 1
  fi
}

# --- 4A. Own CoD4: display_1x_unavailable=1 reverts hz & maxfps from plan_hz (160) to cur_hz (144) ---
printf 'seta r_fullscreen "1"\r\nseta r_mode "2560x1440"\r\n' > "$sb/games/own-cod4/players/profiles/Player/config.cfg"
STUB_STEAM_EXE=iw3sp.exe STUB_CUR_HZ=144 STUB_PLAN_HZ=160 STUB_PLAN_KIND=1x STUB_HOLD_RESULT=fail \
  run_launch own cod4-sp
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=144"* ]]
[[ "$(env_val ARGV)" = *"+set r_displayRefresh 144 Hz"* ]]
tr -d '\r' < "$sb/games/own-cod4/players/profiles/Player/config.cfg" | grep -Fxq 'seta r_displayRefresh "144 Hz"'
grep -Eq '^2560 1440 [0-9]+$' "$SIL_HOME/dm-calls.log"

# --- 4B. Own CoD4: STEAM_SCREEN=0 + r_fullscreen "0" skips hold_1x_size and reverts hz/maxfps to cur_hz ---
printf 'seta r_fullscreen "0"\r\nseta r_mode "1280x720"\r\n' > "$sb/games/own-cod4/players/profiles/Player/config.cfg"
STEAM_SCREEN=0 STUB_STEAM_EXE=iw3sp.exe STUB_CUR_HZ=144 STUB_PLAN_HZ=160 STUB_PLAN_KIND=1x STUB_HOLD_RESULT=switch \
  run_launch own cod4-sp
! grep -Eq '^2560 1440 [0-9]+$' "$SIL_HOME/dm-calls.log"
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=144"* ]]
[[ "$(env_val ARGV)" = *"+set r_displayRefresh 144 Hz"* ]]
tr -d '\r' < "$sb/games/own-cod4/players/profiles/Player/config.cfg" | grep -Fxq 'seta r_fullscreen "0"'

# --- 4C. Own CoD4: default STEAM_SCREEN=1 STILL runs hold_1x_size even if config had r_fullscreen "0" ---
printf 'seta r_fullscreen "0"\r\nseta r_mode "1280x720"\r\n' > "$sb/games/own-cod4/players/profiles/Player/config.cfg"
STUB_STEAM_EXE=iw3sp.exe STUB_CUR_HZ=144 STUB_PLAN_HZ=160 STUB_PLAN_KIND=1x STUB_HOLD_RESULT=switch \
  run_launch own cod4-sp
grep -Eq '^2560 1440 [0-9]+$' "$SIL_HOME/dm-calls.log"
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=160"* ]]

# --- 4D. SIL_BORDERLESS_DIRECT promoted to __CX_UNIX_SIL_BORDERLESS_DIRECT and cleared when unset ---
SIL_BORDERLESS_DIRECT=0 STUB_STEAM_EXE=iw3sp.exe STUB_CUR_HZ=160 STUB_PLAN_HZ=160 STUB_PLAN_KIND=kept STUB_HOLD_RESULT=kept \
  run_launch own cod4-sp
[ "$(env_val SIL_BORDERLESS_DIRECT)" = "0" ]
reg_has "$SIL_HOME/prefix-steam" '"__CX_UNIX_SIL_BORDERLESS_DIRECT"="0"'

STUB_STEAM_EXE=iw3sp.exe STUB_CUR_HZ=160 STUB_PLAN_HZ=160 STUB_PLAN_KIND=kept STUB_HOLD_RESULT=kept \
  run_launch own cod4-sp
[ -z "$(env_val SIL_BORDERLESS_DIRECT)" ]
! reg_has "$SIL_HOME/prefix-steam" '"__CX_UNIX_SIL_BORDERLESS_DIRECT"='

# --- 4E. Plutonium IW4X late hold_1x failure reverts MTLD3D_CONFIG and r_displayRefresh to cur_hz ---
printf 'seta r_fullscreen "1"\nseta r_displayMode "fullscreen"\nseta r_noborder "0"\nseta r_mode "2560x1440"\n' > "$sb/games/iw4/players/iw4x_config.cfg"
STUB_CUR_HZ=144 STUB_PLAN_HZ=160 STUB_PLAN_KIND=1x STUB_HOLD_RESULT=fail \
  run_launch iw4 play
[[ "$(env_val MTLD3D_CONFIG)" = *"present.maxFps=144"* ]]
grep -q '^seta r_displayRefresh "144 Hz"$' "$sb/games/iw4/players/iw4x_config.cfg"
grep -q '^seta r_displayMode "windowed (no border)"$' "$sb/games/iw4/players/iw4x_config.cfg"

echo "Part 4 (sandboxed end-to-end launch.sh tests for cur_hz revert, windowed opt-out, SIL_BORDERLESS_DIRECT) passed"
echo "All displaymode hardening tests passed"
