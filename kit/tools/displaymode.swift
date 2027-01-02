// displaymode <width> <height> <pid>: while <pid> runs, keep the main display
// in a 1x mode of <width>x<height> (pixels = points) at its highest refresh
// rate; when <pid> ends, put back the mode the desktop had at the start.
// The 1x mode is the login session's mode while the game runs, not only this
// process's: Wine releases the display it captured for a fullscreen game when
// the player presses Cmd+Tab, and macOS then put the display back in the
// session's mode (the HiDPI desktop); Wine captured that mode again when the
// game came back, and every frame was composed at 5K from then on (Black Ops
// 4: 115 -> 52 FPS, 2026-11-23). While the hold is on, the desktop's mode and
// the held one are written to <Siliconium>/cache/displaymode-desktop and the
// hold keeps a lock on <Siliconium>/cache/displaymode.lock (macOS releases it
// however the hold ends).
// displaymode restore: a hold that ended without putting the desktop's mode
// back (killed: its record is there and nobody has the lock) is undone now,
// if the display is still in the mode that hold set; a mode the player chose
// since is left as it is. launch.sh runs it at every start and stop, and the
// app when it opens, so a killed hold never leaves the Mac in the game's mode
// until the next game.
// displaymode current: print the desktop's size in points and its refresh
// rate, e.g. "2560 1440 160".
// displaymode best <width> <height>: see below.
// displaymode set <width> <height> <hz>: switch to that 1x mode for the
// login session.
//
// Why: on a HiDPI-scaled desktop (e.g. "looks like 2560x1440" on a 4K panel,
// drawn at 5120x2880), a fullscreen game at that same size leaves the display
// in the scaled mode, and macOS composes every frame at 5K: BO1 waited ~10 ms
// per frame for a drawable and ran at ~75 FPS. In the 1x mode, 153-166 FPS.
// Wine also changes the display's mode for fullscreen games and does not put
// it back when its processes are killed (a crash, "Close BO1"), which left a
// 320 Hz monitor at 60 Hz: the restore at the end covers that.
import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import IOKit.graphics

// Pure value snapshot of a CGDisplayMode for deterministic selection, filtering,
// tie-breaking, and offline unit testing.
struct DisplayModeDescriptor: Equatable {
  let modeID: Int32
  let width: Int
  let height: Int
  let pixelWidth: Int
  let pixelHeight: Int
  let refreshRate: Double
  let ioFlags: UInt32
  let usableForDesktopGUI: Bool

  init(
    modeID: Int32,
    width: Int,
    height: Int,
    pixelWidth: Int,
    pixelHeight: Int,
    refreshRate: Double,
    ioFlags: UInt32,
    usableForDesktopGUI: Bool
  ) {
    self.modeID = modeID
    self.width = width
    self.height = height
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.refreshRate = refreshRate
    self.ioFlags = ioFlags
    self.usableForDesktopGUI = usableForDesktopGUI
  }

  init(from m: CGDisplayMode) {
    self.init(
      modeID: m.ioDisplayModeID,
      width: m.width,
      height: m.height,
      pixelWidth: m.pixelWidth,
      pixelHeight: m.pixelHeight,
      refreshRate: m.refreshRate,
      ioFlags: m.ioFlags,
      usableForDesktopGUI: m.isUsableForDesktopGUI()
    )
  }
}

struct ModeSpec: Equatable {
  let modeID: Int32
  let width: Int
  let height: Int
  let pixelWidth: Int
  let pixelHeight: Int
  let hzMilli: Int
  let ioFlags: UInt32

  init(
    modeID: Int32,
    width: Int,
    height: Int,
    pixelWidth: Int,
    pixelHeight: Int,
    hzMilli: Int,
    ioFlags: UInt32
  ) {
    self.modeID = modeID
    self.width = width
    self.height = height
    self.pixelWidth = pixelWidth
    self.pixelHeight = pixelHeight
    self.hzMilli = hzMilli
    self.ioFlags = ioFlags
  }

  init(from m: CGDisplayMode) {
    self.init(
      modeID: m.ioDisplayModeID,
      width: m.width,
      height: m.height,
      pixelWidth: m.pixelWidth,
      pixelHeight: m.pixelHeight,
      hzMilli: Int((m.refreshRate * 1000.0).rounded()),
      ioFlags: m.ioFlags
    )
  }

  init?(modeID: Int32, parts: [Substring]) {
    guard parts.count >= 6,
          let w = Int(parts[0]), let h = Int(parts[1]),
          let pw = Int(parts[2]), let ph = Int(parts[3]),
          let hzm = Int(parts[4]), let fl = UInt32(parts[5]) else { return nil }
    self.init(modeID: modeID, width: w, height: h, pixelWidth: pw, pixelHeight: ph, hzMilli: hzm, ioFlags: fl)
  }

  var serialized: String { "\(width) \(height) \(pixelWidth) \(pixelHeight) \(hzMilli) \(ioFlags)" }
  var hz: Double { Double(hzMilli) / 1000.0 }

  func matches(_ m: CGDisplayMode) -> Bool {
    if m.ioDisplayModeID == modeID && m.width == width && m.height == height
        && m.pixelWidth == pixelWidth && m.pixelHeight == pixelHeight { return true }
    return m.width == width && m.height == height
      && m.pixelWidth == pixelWidth && m.pixelHeight == pixelHeight
      && abs(m.refreshRate - hz) < 0.75
  }
}

let disallowedDesktopModeFlags: UInt32 =
  UInt32(kDisplayModeInterlacedFlag)
  | UInt32(kDisplayModeNeverShowFlag)
  | UInt32(kDisplayModeRequiresPanFlag)

// Flags that naturally differ between a HiDPI desktop mode and a 1x mode of
// the same logical dimensions, masked out when comparing compatible mode flags.
let modeRoleFlagMask: UInt32 =
  UInt32(kDisplayModeNativeFlag) | UInt32(kDisplayModeDefaultFlag)

func isSafeDesktopMode(_ mode: DisplayModeDescriptor) -> Bool {
  guard mode.usableForDesktopGUI else { return false }
  if mode.ioFlags != 0 && (mode.ioFlags & UInt32(kDisplayModeValidFlag)) == 0 { return false }
  if (mode.ioFlags & disallowedDesktopModeFlags) != 0 { return false }
  return true
}

func effectiveRefreshRate(_ rawRate: Double, nominalHz: Double) -> Double {
  rawRate >= 1.0 ? rawRate : nominalHz
}

func usableOneXDescriptors(in modes: [DisplayModeDescriptor], width w: Int, height h: Int) -> [DisplayModeDescriptor] {
  modes.filter {
    $0.width == w && $0.height == h && $0.pixelWidth == w && $0.pixelHeight == h
      && isSafeDesktopMode($0)
  }
}

// Strict total order for breaking equal-Hz ties (within 0.5 Hz of top rate):
// Safe > non-stretched > non-TV > compatible flags with original > Default >
// exact original flags > higher effective rate > explicit rate > modeID.
func isBetterOneXCandidate(
  _ a: DisplayModeDescriptor,
  than b: DisplayModeDescriptor,
  originalFlags: UInt32,
  nominalHz: Double
) -> Bool {
  let aSafe = (a.ioFlags & UInt32(kDisplayModeSafeFlag)) != 0
  let bSafe = (b.ioFlags & UInt32(kDisplayModeSafeFlag)) != 0
  if aSafe != bSafe { return aSafe }

  let aNonStretched = (a.ioFlags & UInt32(kDisplayModeStretchedFlag)) == 0
  let bNonStretched = (b.ioFlags & UInt32(kDisplayModeStretchedFlag)) == 0
  if aNonStretched != bNonStretched { return aNonStretched }

  let aNonTV = (a.ioFlags & UInt32(kDisplayModeTelevisionFlag)) == 0
  let bNonTV = (b.ioFlags & UInt32(kDisplayModeTelevisionFlag)) == 0
  if aNonTV != bNonTV { return aNonTV }

  let aCompat = (a.ioFlags & ~modeRoleFlagMask) == (originalFlags & ~modeRoleFlagMask)
  let bCompat = (b.ioFlags & ~modeRoleFlagMask) == (originalFlags & ~modeRoleFlagMask)
  if aCompat != bCompat { return aCompat }

  let aDefault = (a.ioFlags & UInt32(kDisplayModeDefaultFlag)) != 0
  let bDefault = (b.ioFlags & UInt32(kDisplayModeDefaultFlag)) != 0
  if aDefault != bDefault { return aDefault }

  let aExact = a.ioFlags == originalFlags
  let bExact = b.ioFlags == originalFlags
  if aExact != bExact { return aExact }

  let aEffMilli = Int((effectiveRefreshRate(a.refreshRate, nominalHz: nominalHz) * 1000.0).rounded())
  let bEffMilli = Int((effectiveRefreshRate(b.refreshRate, nominalHz: nominalHz) * 1000.0).rounded())
  if aEffMilli != bEffMilli { return aEffMilli > bEffMilli }

  let aExplicit = a.refreshRate >= 1.0
  let bExplicit = b.refreshRate >= 1.0
  if aExplicit != bExplicit { return aExplicit }

  return a.modeID < b.modeID
}

func bestOneXIndex(
  in candidates: [DisplayModeDescriptor],
  originalFlags: UInt32,
  nominalHz: Double
) -> Int? {
  guard !candidates.isEmpty else { return nil }
  let maxEff = candidates.map { effectiveRefreshRate($0.refreshRate, nominalHz: nominalHz) }.max()!
  var bestIdx: Int? = nil
  for idx in candidates.indices {
    let eff = effectiveRefreshRate(candidates[idx].refreshRate, nominalHz: nominalHz)
    guard eff >= maxEff - 0.5 else { continue }
    if let cur = bestIdx {
      if isBetterOneXCandidate(candidates[idx], than: candidates[cur], originalFlags: originalFlags, nominalHz: nominalHz) {
        bestIdx = idx
      }
    } else {
      bestIdx = idx
    }
  }
  return bestIdx
}

func bestOneXIndexNear(
  in candidates: [DisplayModeDescriptor],
  targetHz: Double,
  tolerance: Double = 0.5,
  originalFlags: UInt32,
  nominalHz: Double
) -> Int? {
  var bestIdx: Int? = nil
  for idx in candidates.indices {
    let eff = effectiveRefreshRate(candidates[idx].refreshRate, nominalHz: nominalHz)
    guard abs(eff - targetHz) <= tolerance else { continue }
    if let cur = bestIdx {
      if isBetterOneXCandidate(candidates[idx], than: candidates[cur], originalFlags: originalFlags, nominalHz: nominalHz) {
        bestIdx = idx
      }
    } else {
      bestIdx = idx
    }
  }
  return bestIdx
}

// Minimum refresh-rate gain (Hz) required to justify a physical DisplayPort/HDMI
// wire-timing change (IOMobileFramebufferSetDigitalOutMode, 3-5 s blackout) when
// a safe same-Hz 1x mode is already available and the user did not opt in via
// SIL_BOOST_HZ=1.
let minAutoRefreshJumpHz: Double = 15.0

// Highest effective refresh rate of any safe HiDPI mode at original's logical size.
func maxSafeHiDPIHzAtSize(
  in allModes: [DisplayModeDescriptor],
  width w: Int,
  height h: Int,
  nominalHz: Double
) -> Double {
  var maxHz = 0.0
  for m in allModes {
    guard m.width == w && m.height == h
      && (m.pixelWidth > m.width || m.pixelHeight > m.height)
      && isSafeDesktopMode(m) else { continue }
    let eff = effectiveRefreshRate(m.refreshRate, nominalHz: nominalHz)
    if eff > maxHz { maxHz = eff }
  }
  return maxHz
}

func selectPreferredOneXIndex(
  in candidates: [DisplayModeDescriptor],
  original: DisplayModeDescriptor,
  allModes: [DisplayModeDescriptor],
  nominalHz: Double,
  boostHz: Bool = false
) -> (index: Int, preferredSameHz: Bool)? {
  guard let maxIdx = bestOneXIndex(
    in: candidates,
    originalFlags: original.ioFlags,
    nominalHz: nominalHz
  ) else { return nil }

  if !boostHz {
    let origEffHz = effectiveRefreshRate(original.refreshRate, nominalHz: nominalHz)
    let bestMaxHz = effectiveRefreshRate(candidates[maxIdx].refreshRate, nominalHz: nominalHz)
    if let sameIdx = bestOneXIndexNear(
      in: candidates,
      targetHz: origEffHz,
      tolerance: 0.5,
      originalFlags: original.ioFlags,
      nominalHz: nominalHz
    ) {
      let maxHiDPIHzAtOrig = maxSafeHiDPIHzAtSize(
        in: allModes,
        width: original.width,
        height: original.height,
        nominalHz: nominalHz
      )
      // Preserve the desktop's refresh rate (instant DCP hardware-scaler switch,
      // zero DP link retrain) when either:
      //   (a) HiDPI at the desktop's size already supports a higher Hz than the
      //       user chose (e.g. desktop at 144 Hz on a 157 Hz-capable panel), or
      //   (b) jumping to the max 1x Hz would gain < 15 Hz (e.g. 157 -> 160 Hz).
      if maxHiDPIHzAtOrig > origEffHz + 0.5 || (bestMaxHz - origEffHz) < minAutoRefreshJumpHz {
        return (sameIdx, true)
      }
    }
  }
  return (maxIdx, false)
}

func selectSetModeIndex(
  in candidates: [DisplayModeDescriptor],
  targetHz: Double,
  originalFlags: UInt32,
  nominalHz: Double
) -> Int? {
  guard !candidates.isEmpty else { return nil }
  let minDiff = candidates.map { abs(effectiveRefreshRate($0.refreshRate, nominalHz: nominalHz) - targetHz) }.min()!
  var bestIdx: Int? = nil
  for idx in candidates.indices {
    let diff = abs(effectiveRefreshRate(candidates[idx].refreshRate, nominalHz: nominalHz) - targetHz)
    guard diff <= minDiff + 0.5 else { continue }
    if let cur = bestIdx {
      let a = candidates[idx]
      let b = candidates[cur]
      let aSafe = (a.ioFlags & UInt32(kDisplayModeSafeFlag)) != 0
      let bSafe = (b.ioFlags & UInt32(kDisplayModeSafeFlag)) != 0
      if aSafe != bSafe {
        if aSafe { bestIdx = idx }
        continue
      }
      let aNonStretched = (a.ioFlags & UInt32(kDisplayModeStretchedFlag)) == 0
      let bNonStretched = (b.ioFlags & UInt32(kDisplayModeStretchedFlag)) == 0
      if aNonStretched != bNonStretched {
        if aNonStretched { bestIdx = idx }
        continue
      }
      let aNonTV = (a.ioFlags & UInt32(kDisplayModeTelevisionFlag)) == 0
      let bNonTV = (b.ioFlags & UInt32(kDisplayModeTelevisionFlag)) == 0
      if aNonTV != bNonTV {
        if aNonTV { bestIdx = idx }
        continue
      }
      let aCompat = (a.ioFlags & ~modeRoleFlagMask) == (originalFlags & ~modeRoleFlagMask)
      let bCompat = (b.ioFlags & ~modeRoleFlagMask) == (originalFlags & ~modeRoleFlagMask)
      if aCompat != bCompat {
        if aCompat { bestIdx = idx }
        continue
      }
      let aDefault = (a.ioFlags & UInt32(kDisplayModeDefaultFlag)) != 0
      let bDefault = (b.ioFlags & UInt32(kDisplayModeDefaultFlag)) != 0
      if aDefault != bDefault {
        if aDefault { bestIdx = idx }
        continue
      }
      let aDiffMilli = Int((diff * 1000.0).rounded())
      let bDiffMilli = Int((abs(effectiveRefreshRate(b.refreshRate, nominalHz: nominalHz) - targetHz) * 1000.0).rounded())
      if aDiffMilli != bDiffMilli {
        if aDiffMilli < bDiffMilli { bestIdx = idx }
        continue
      }
      if a.modeID < b.modeID { bestIdx = idx }
    } else {
      bestIdx = idx
    }
  }
  return bestIdx
}

func decideMode(
  original: DisplayModeDescriptor,
  allModes: [DisplayModeDescriptor],
  width w: Int,
  height h: Int,
  keepMode: String,
  nominalHz: Double,
  boostHz: Bool = false
) -> (mode: DisplayModeDescriptor, modeIndex: Int?, kind: String) {
  let candidatesWithIndex: [(Int, DisplayModeDescriptor)] = allModes.enumerated().filter {
    let m = $0.element
    return m.width == w && m.height == h && m.pixelWidth == w && m.pixelHeight == h
      && isSafeDesktopMode(m)
  }
  let chosen = selectPreferredOneXIndex(
    in: candidatesWithIndex.map(\.1),
    original: original,
    allModes: allModes,
    nominalHz: nominalHz,
    boostHz: boostHz
  )
  let bestPair: (Int, DisplayModeDescriptor)? = chosen.map { candidatesWithIndex[$0.index] }

  let origEffHz = effectiveRefreshRate(original.refreshRate, nominalHz: nominalHz)
  let faster: Bool = {
    if chosen?.preferredSameHz == true { return false }
    guard let best = bestPair?.1 else { return false }
    // A candidate reporting < 1 Hz (0.0) has no known fixed rate above original.
    guard best.refreshRate >= 1.0 else { return false }
    let bestEffHz = effectiveRefreshRate(best.refreshRate, nominalHz: nominalHz)
    return bestEffHz > origEffHz + 0.5
  }()

  if original.width == w && original.height == h && original.pixelWidth == w && original.pixelHeight == h {
    if faster, let best = bestPair { return (best.1, best.0, "1x") }
    return (original, nil, "already")
  }
  if original.width == w && original.height == h
      && (keepMode == "2"
          || (keepMode == "3" && !faster)
          || (keepMode == "1" && (original.ioFlags & UInt32(kDisplayModeNativeFlag)) != 0 && !faster)) {
    return (original, nil, "kept")
  }
  if let best = bestPair { return (best.1, best.0, "1x") }
  return (original, nil, "none")
}

func findFreshModeIndex(in fresh: [DisplayModeDescriptor], id: Int32, spec: ModeSpec?) -> Int? {
  if let spec = spec {
    let exactMatches = fresh.enumerated().filter {
      let m = $0.element
      return m.modeID == id && m.width == spec.width && m.height == spec.height
        && m.pixelWidth == spec.pixelWidth && m.pixelHeight == spec.pixelHeight
    }
    if let exactFlags = exactMatches.first(where: { $0.element.ioFlags == spec.ioFlags }) {
      return exactFlags.offset
    }
    if let exact = exactMatches.first {
      return exact.offset
    }

    let sameDims = fresh.enumerated().filter {
      let m = $0.element
      return m.width == spec.width && m.height == spec.height
        && m.pixelWidth == spec.pixelWidth && m.pixelHeight == spec.pixelHeight
    }
    let usableSame = sameDims.filter { $0.element.usableForDesktopGUI }
    let pool = usableSame.isEmpty ? sameDims : usableSame

    let byHz = pool.filter { abs($0.element.refreshRate - spec.hz) < 0.75 }
    if let picked = byHz.min(by: { a, b in
      let aExactFlags = a.element.ioFlags == spec.ioFlags
      let bExactFlags = b.element.ioFlags == spec.ioFlags
      if aExactFlags != bExactFlags { return aExactFlags }
      let aDiffBits = (a.element.ioFlags ^ spec.ioFlags).nonzeroBitCount
      let bDiffBits = (b.element.ioFlags ^ spec.ioFlags).nonzeroBitCount
      if aDiffBits != bDiffBits { return aDiffBits < bDiffBits }
      let aHzDiff = Int((abs(a.element.refreshRate - spec.hz) * 1000.0).rounded())
      let bHzDiff = Int((abs(b.element.refreshRate - spec.hz) * 1000.0).rounded())
      if aHzDiff != bHzDiff { return aHzDiff < bHzDiff }
      return a.element.modeID < b.element.modeID
    }) {
      return picked.offset
    }

    if let closest = pool.min(by: { a, b in
      let aHzDiff = Int((abs(a.element.refreshRate - spec.hz) * 1000.0).rounded())
      let bHzDiff = Int((abs(b.element.refreshRate - spec.hz) * 1000.0).rounded())
      if aHzDiff != bHzDiff { return aHzDiff < bHzDiff }
      let aExactFlags = a.element.ioFlags == spec.ioFlags
      let bExactFlags = b.element.ioFlags == spec.ioFlags
      if aExactFlags != bExactFlags { return aExactFlags }
      let aDiffBits = (a.element.ioFlags ^ spec.ioFlags).nonzeroBitCount
      let bDiffBits = (b.element.ioFlags ^ spec.ioFlags).nonzeroBitCount
      if aDiffBits != bDiffBits { return aDiffBits < bDiffBits }
      return a.element.modeID < b.element.modeID
    }) {
      return closest.offset
    }
    // Never fall through to an ID-only match when spec dimensions are known:
    // WindowServer/BetterDisplay can renumber ioDisplayModeID across transitions,
    // which would otherwise match an unrelated 1x mode (e.g. 3840x2160 1x) for a HiDPI spec.
    return nil
  }
  return fresh.firstIndex(where: { $0.modeID == id })
}

func isNonTransientCGError(_ err: CGError) -> Bool {
  switch err {
  case .illegalArgument, .invalidOperation, .notImplemented, .rangeCheck, .typeCheck:
    return true
  default:
    return false
  }
}

struct ForwardSwitchResult<Mode> {
  let ok: Bool
  let mode: Mode?
  let detail: String
  let attempts: Int
}

// Bounded forward 1x switch policy:
// - At most 2 .forSession attempts (never legacy CGDisplaySetDisplayMode)
// - 3.0 s settle poll (30 x 100 ms) per attempt so slow HDMI/DP link retraining
//   does not receive duplicate mid-retrain modesets
// - Fast abort without retry on non-transient CoreGraphics errors.
func executeForward1xSwitch<Mode>(
  modeID: Int32,
  maxAttempts: Int = 2,
  settleTries: Int = 30,
  retryDelayMicros: useconds_t = 300_000,
  resolveMode: () -> Mode?,
  currentMatches: (Mode) -> Bool,
  applyForSession: (Mode) -> (Bool, CGError),
  waitUntilSettled: (Mode, Int) -> Bool,
  sleepMicros: (useconds_t) -> Void = { usleep($0) }
) -> ForwardSwitchResult<Mode> {
  var lastDetail = ""
  var resolved: Mode? = nil
  var attemptsUsed = 0
  for attempt in 0..<maxAttempts {
    guard let fresh = resolveMode() else {
      lastDetail = "mode id \(modeID) not found"
      if attempt + 1 < maxAttempts { sleepMicros(retryDelayMicros); continue }
      return ForwardSwitchResult(ok: false, mode: nil, detail: lastDetail, attempts: attemptsUsed)
    }
    resolved = fresh
    if currentMatches(fresh) {
      return ForwardSwitchResult(ok: true, mode: fresh, detail: "already matched", attempts: attemptsUsed)
    }
    attemptsUsed += 1
    let (ok, err) = applyForSession(fresh)
    if ok && waitUntilSettled(fresh, settleTries) {
      return ForwardSwitchResult(ok: true, mode: fresh, detail: "", attempts: attemptsUsed)
    }
    lastDetail = "forSession err=\(err.rawValue)"
    if !ok && isNonTransientCGError(err) {
      return ForwardSwitchResult(ok: false, mode: resolved, detail: lastDetail, attempts: attemptsUsed)
    }
    if attempt + 1 < maxAttempts {
      sleepMicros(retryDelayMicros)
    }
  }
  if let fresh = resolved, currentMatches(fresh) {
    return ForwardSwitchResult(ok: true, mode: fresh, detail: "", attempts: attemptsUsed)
  }
  return ForwardSwitchResult(ok: false, mode: resolved, detail: lastDetail, attempts: attemptsUsed)
}

fileprivate var activeSignalSources: [DispatchSourceSignal] = []
fileprivate var activeWatchTimer: DispatchSourceTimer? = nil

func runDisplayModeCLI() -> Never {
  let args = CommandLine.arguments
  let display = CGMainDisplayID()
  guard var original = CGDisplayCopyDisplayMode(display) else { exit(1) }
  let allOpts = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
  var allModes = CGDisplayCopyAllDisplayModes(display, allOpts) as? [CGDisplayMode] ?? []

  func say(_ s: String) { print("displaymode: \(s)"); fflush(stdout) }
  func mainDisplayName() -> String {
    for screen in NSScreen.screens {
      if let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
         CGDirectDisplayID(num.uint32Value) == display {
        return screen.localizedName
      }
    }
    return ""
  }
  func apply(_ mode: CGDisplayMode, _ option: CGConfigureOption, on targetDisplay: CGDirectDisplayID = display) -> (Bool, CGError) {
    var config: CGDisplayConfigRef?
    let beginErr = CGBeginDisplayConfiguration(&config)
    guard beginErr == .success, let cfg = config else { return (false, beginErr) }
    let cfgErr = CGConfigureDisplayWithDisplayMode(cfg, targetDisplay, mode, nil)
    if cfgErr != .success {
      CGCancelDisplayConfiguration(cfg)
      return (false, cfgErr)
    }
    let doneErr = CGCompleteDisplayConfiguration(cfg, option)
    return (doneErr == .success, doneErr)
  }
  func modesMatch(_ a: CGDisplayMode, _ b: CGDisplayMode) -> Bool {
    guard a.width == b.width && a.height == b.height
      && a.pixelWidth == b.pixelWidth && a.pixelHeight == b.pixelHeight else { return false }
    if a.ioDisplayModeID == b.ioDisplayModeID { return true }
    return abs(a.refreshRate - b.refreshRate) < 0.75
  }
  // Wait (up to 3 s) until the display reports that mode: launch.sh reads the
  // desktop's size and rate right after a restore, and read during the switch
  // it got the old mode's 160 Hz for a desktop at 144 Hz (Modern Warfare 3 then
  // ran capped at 160 against a 144 Hz vsync, 2026-11-24).
  func settled(on mode: CGDisplayMode, on targetDisplay: CGDirectDisplayID = display, tries: Int = 30) -> Bool {
    for _ in 0..<tries {
      if let now = CGDisplayCopyDisplayMode(targetDisplay), modesMatch(now, mode) { return true }
      usleep(100_000)
    }
    if let now = CGDisplayCopyDisplayMode(targetDisplay), modesMatch(now, mode) { return true }
    return false
  }
  func displayUUID(_ id: CGDirectDisplayID) -> String {
    guard let cf = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "" }
    return (CFUUIDCreateString(nil, cf) as String?) ?? ""
  }
  func resolveDisplay(uuid: String?, fallbackID: CGDirectDisplayID?) -> CGDirectDisplayID {
    var online = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    if CGGetOnlineDisplayList(UInt32(online.count), &online, &count) == .success {
      let active = Array(online.prefix(Int(count)))
      if let uuid = uuid, !uuid.isEmpty {
        for id in active where displayUUID(id) == uuid { return id }
      }
      if let fid = fallbackID, active.contains(fid) { return fid }
    }
    return display
  }
  func findFreshMode(for targetDisplay: CGDirectDisplayID, id: Int32, spec: ModeSpec?) -> CGDisplayMode? {
    let fresh = CGDisplayCopyAllDisplayModes(targetDisplay, allOpts) as? [CGDisplayMode] ?? []
    guard let idx = findFreshModeIndex(in: fresh.map(DisplayModeDescriptor.init(from:)), id: id, spec: spec) else {
      return nil
    }
    return fresh[idx]
  }
  // Restoring the desktop mode on exit/cleanup keeps extra retries and fallback
  // resilience so a user's desktop is never left stuck in a game mode.
  func restoreModeReliable(on targetDisplay: CGDirectDisplayID, id: Int32, spec: ModeSpec?, fallbackMode: CGDisplayMode? = nil) -> (Bool, CGDisplayMode?, String) {
    let delays: [useconds_t] = [150_000, 250_000, 350_000, 500_000, 500_000]
    var lastDetail = ""
    var resolved: CGDisplayMode? = fallbackMode
    for attempt in 0..<6 {
      guard let fresh = findFreshMode(for: targetDisplay, id: id, spec: spec) ?? fallbackMode else {
        lastDetail = "mode id \(id) not found"
        if attempt < delays.count { usleep(delays[attempt]); continue }
        return (false, nil, lastDetail)
      }
      resolved = fresh
      if let now = CGDisplayCopyDisplayMode(targetDisplay), modesMatch(now, fresh) {
        return (true, fresh, "already matched")
      }
      let (ok, err) = apply(fresh, .forSession, on: targetDisplay)
      if ok && settled(on: fresh, on: targetDisplay, tries: 15) {
        return (true, fresh, "")
      }
      lastDetail = "forSession err=\(err.rawValue)"
      if attempt >= 2 {
        let directErr = CGDisplaySetDisplayMode(targetDisplay, fresh, nil)
        if directErr == .success && settled(on: fresh, on: targetDisplay, tries: 15) {
          return (true, fresh, "via CGDisplaySetDisplayMode")
        }
        lastDetail += " direct err=\(directErr.rawValue)"
      }
      if attempt < delays.count { usleep(delays[attempt]) }
    }
    if let fresh = resolved, let now = CGDisplayCopyDisplayMode(targetDisplay), modesMatch(now, fresh) {
      return (true, fresh, "")
    }
    return (false, resolved, lastDetail)
  }
  // Bounded forward switch to a 1x game mode: at most 2 .forSession attempts
  // with 3.0 s settle wait each, never legacy CGDisplaySetDisplayMode, and fast
  // abort on non-transient CoreGraphics errors.
  func switchTo1xReliable(on targetDisplay: CGDirectDisplayID, id: Int32, spec: ModeSpec?, fallbackMode: CGDisplayMode? = nil) -> (Bool, CGDisplayMode?, String) {
    let result = executeForward1xSwitch(
      modeID: id,
      maxAttempts: 2,
      settleTries: 30,
      retryDelayMicros: 300_000,
      resolveMode: { findFreshMode(for: targetDisplay, id: id, spec: spec) ?? fallbackMode },
      currentMatches: { mode in
        guard let now = CGDisplayCopyDisplayMode(targetDisplay) else { return false }
        return modesMatch(now, mode)
      },
      applyForSession: { mode in
        apply(mode, .forSession, on: targetDisplay)
      },
      waitUntilSettled: { mode, tries in
        settled(on: mode, on: targetDisplay, tries: tries)
      }
    )
    return (result.ok, result.mode, result.detail)
  }
  // Safe desktop-usable 1x modes of that size only (never falling back to
  // non-desktop, invalid, interlaced, NeverShow, or RequiresPan modes).
  func usableOneX(_ w: Int, _ h: Int) -> [CGDisplayMode] {
    allModes.filter { mode in
      mode.width == w && mode.height == h && mode.pixelWidth == w && mode.pixelHeight == h
        && isSafeDesktopMode(DisplayModeDescriptor(from: mode))
    }
  }
  func nominalDisplayHz(for targetDisplay: CGDirectDisplayID = display) -> Int {
    var link: CVDisplayLink?
    if CVDisplayLinkCreateWithCGDisplay(targetDisplay, &link) == kCVReturnSuccess, let link = link {
      let period = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(link)
      if period.timeValue > 0 && period.timeScale > 0 {
        let rate = Double(period.timeScale) / Double(period.timeValue)
        if rate >= 1 { return Int(rate.rounded()) }
      }
    }
    return 60
  }
  // A mode's refresh rate in Hz. Some panels (VRR / Adaptive Sync or built-in
  // displays) report 0 for a mode: then the display's own nominal rate, else 60.
  // Never 0: launch.sh writes it into the games ("0 Hz").
  func hz(_ mode: CGDisplayMode, on targetDisplay: CGDirectDisplayID = display) -> Int {
    if mode.refreshRate >= 1 { return Int(mode.refreshRate.rounded()) }
    return nominalDisplayHz(for: targetDisplay)
  }
  // What a hold of <w>x<h> does on the display as it is now (one rule for the
  // hold itself, for "plan" and so for launch.sh's frame caps and refresh
  // settings, and for the app's display view):
  //   "1x"      switch to the 1x mode of that size with the highest refresh
  //             rate: a scaled HiDPI desktop ("looks like 2560x1440" on a 4K
  //             panel, drawn at 5K, every frame cost a 5K composition: BO1 ~75
  //             FPS, Black Ops 4 52), an unscaled HiDPI one when a 1x mode of
  //             its size is faster, or a 1x desktop at a lower rate than its
  //             size's best (the games ask for the best rate anyway);
  //   "kept"    the desktop's HiDPI mode stays (SIL_KEEP_UNSCALED, below);
  //   "already" the desktop is that 1x mode at its best rate;
  //   "none"    no safe 1x mode of that size: the desktop's mode stays.
  // SIL_KEEP_UNSCALED=1 (launch.sh's default, KEEP_HIDPI=1): a desktop of that
  // size whose pixels are the panel's own ("looks like 1920x1080" on a 4K
  // panel: not scaled) and no 1x mode of its size with a higher refresh rate
  // stays as it is (HiDPI on, no mode switch, a sharp desktop after Cmd-Tab;
  // Black Ops 159.0 FPS held at 1x, 158.9 kept, 2026-11-23).
  // SIL_KEEP_UNSCALED=2 (KEEP_HIDPI=2): any HiDPI desktop of that size stays,
  // scaled too. 3 (Smart HiDPI, used for mtld3d and lightweight DXMT games that
  // present a 1x drawable without a 5K stall): any HiDPI desktop of that size
  // stays whenever no 1x mode of its size offers a higher refresh rate.
  // 0: every HiDPI desktop at 1x.
  func decide(_ w: Int, _ h: Int) -> (mode: CGDisplayMode, kind: String) {
    let keepMode = ProcessInfo.processInfo.environment["SIL_KEEP_UNSCALED"] ?? ""
    let boostHz = ProcessInfo.processInfo.environment["SIL_BOOST_HZ"] == "1"
    let origDesc = DisplayModeDescriptor(from: original)
    let allDescs = allModes.map(DisplayModeDescriptor.init(from:))
    let needsNominal = origDesc.refreshRate < 1.0 || allDescs.contains(where: {
      (($0.width == w && $0.height == h && $0.pixelWidth == w && $0.pixelHeight == h)
       || ($0.width == original.width && $0.height == original.height)) && $0.refreshRate < 1.0
    })
    let nomHz = needsNominal ? Double(nominalDisplayHz(for: display)) : 60.0
    let result = decideMode(
      original: origDesc,
      allModes: allDescs,
      width: w,
      height: h,
      keepMode: keepMode,
      nominalHz: nomHz,
      boostHz: boostHz
    )
    if let idx = result.modeIndex {
      return (allModes[idx], result.kind)
    }
    return (original, result.kind)
  }

  let home = ProcessInfo.processInfo.environment["SIL_HOME"] ??
    (NSHomeDirectory() + "/Library/Application Support/Siliconium")
  let stateFile = home + "/cache/displaymode-desktop"
  let lockFile = home + "/cache/displaymode.lock"
  struct SavedRecord {
    let origID: Int32
    let heldID: Int32?
    let displayUUID: String?
    let displayID: CGDirectDisplayID?
    let origSpec: ModeSpec?
    let heldSpec: ModeSpec?
  }
  // The record: line 1 = desktop's mode ID, line 2 = held mode ID (kept for winemac.so fscanf("%d %d")),
  // followed by optional key=value metadata (display UUID/ID and full mode geometry/refresh/flags).
  func readSavedRecord() -> SavedRecord? {
    guard let text = try? String(contentsOfFile: stateFile, encoding: .utf8) else { return nil }
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard let first = lines.first, let origID = Int32(first) else { return nil }
    let heldID: Int32? = lines.count > 1 ? Int32(lines[1]) : nil
    var uuid: String? = nil
    var dispID: CGDirectDisplayID? = nil
    var origSpec: ModeSpec? = nil
    var heldSpec: ModeSpec? = nil
    for line in lines.dropFirst(2) {
      if line.hasPrefix("display_uuid=") {
        uuid = String(line.dropFirst("display_uuid=".count))
      } else if line.hasPrefix("display_id="), let v = UInt32(line.dropFirst("display_id=".count)) {
        dispID = CGDirectDisplayID(v)
      } else if line.hasPrefix("orig_mode=") {
        origSpec = ModeSpec(modeID: origID, parts: line.dropFirst("orig_mode=".count).split(separator: " "))
      } else if line.hasPrefix("held_mode="), let hid = heldID {
        heldSpec = ModeSpec(modeID: hid, parts: line.dropFirst("held_mode=".count).split(separator: " "))
      }
    }
    return SavedRecord(origID: origID, heldID: heldID, displayUUID: uuid, displayID: dispID, origSpec: origSpec, heldSpec: heldSpec)
  }
  func writeSavedRecord(orig: CGDisplayMode, held: CGDisplayMode, on targetDisplay: CGDirectDisplayID) {
    let oSpec = ModeSpec(from: orig)
    let hSpec = ModeSpec(from: held)
    let uuid = displayUUID(targetDisplay)
    let content = """
      \(orig.ioDisplayModeID)
      \(held.ioDisplayModeID)
      display_uuid=\(uuid)
      display_id=\(targetDisplay)
      orig_mode=\(oSpec.serialized)
      held_mode=\(hSpec.serialized)
      """
    try? (content + "\n").write(toFile: stateFile, atomically: true, encoding: .utf8)
  }
  // The hold's lock, kept (open) until this process ends.
  var lockFD: Int32 = -1
  func takeLock(tries: Int) -> Bool {
    try? FileManager.default.createDirectory(atPath: home + "/cache", withIntermediateDirectories: true)
    let fd = open(lockFile, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
    guard fd >= 0 else { return false }
    for i in 0..<max(tries, 1) {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 { lockFD = fd; return true }
      if i + 1 < tries { usleep(100_000) }
    }
    close(fd)
    return false
  }

  if args.count == 2 && args[1] == "current" {
    print("\(original.width) \(original.height) \(hz(original))")
    exit(0)
  }
  if args.count == 2 && args[1] == "name" {
    print(mainDisplayName())
    exit(0)
  }
  if args.count == 2 && args[1] == "restore" {
    guard FileManager.default.fileExists(atPath: stateFile) else { exit(0) }
    // Wait briefly if a hold is currently finishing its own restore; if it is still
    // actively watching a live game, leave it alone.
    guard takeLock(tries: 30) else { exit(0) }
    // Re-check after acquiring lock: the exiting hold may have already cleaned up stateFile.
    guard let rec = readSavedRecord() else { exit(0) }
    let targetDisp = resolveDisplay(uuid: rec.displayUUID, fallbackID: rec.displayID)
    guard let now = CGDisplayCopyDisplayMode(targetDisp) else { exit(1) }
    let alreadyOrig: Bool = {
      if let os = rec.origSpec { return os.matches(now) }
      return now.ioDisplayModeID == rec.origID
    }()
    if !alreadyOrig {
      let held: Bool = {
        if let hs = rec.heldSpec { return hs.matches(now) }
        if let hid = rec.heldID { return now.ioDisplayModeID == hid }
        return now.pixelWidth == now.width && now.pixelHeight == now.height
      }()
      if held {
        let (ok, saved, detail) = restoreModeReliable(on: targetDisp, id: rec.origID, spec: rec.origSpec)
        let desc = saved.map { "\($0.width)x\($0.height) \(hz($0, on: targetDisp)) Hz" } ?? "id \(rec.origID)"
        let suffix = ok ? (detail.isEmpty ? "" : " (\(detail))") : " FAILED (\(detail))"
        say("restored \(desc) (left by a hold that did not end normally)\(suffix)")
        if !ok { exit(1) }   // keep stateFile so the next restore tries again
      } else {
        say("record of an earlier hold dropped: the display is in another mode now (\(now.width)x\(now.height))")
      }
    }
    try? FileManager.default.removeItem(atPath: stateFile)
    exit(0)
  }
  // displaymode best <width> <height>: the highest refresh rate of a safe 1x
  // mode of that size (what the game gets once the 1x mode is held), e.g. 160
  // on a panel whose HiDPI desktop mode stops at 154 Hz; nothing if none.
  if args.count == 4 && args[1] == "best", let w = Int(args[2]), let h = Int(args[3]) {
    let boostHz = ProcessInfo.processInfo.environment["SIL_BOOST_HZ"] == "1"
    let safeModes = usableOneX(w, h)
    let safeDescs = safeModes.map(DisplayModeDescriptor.init(from:))
    let origDesc = DisplayModeDescriptor(from: original)
    let allDescs = allModes.map(DisplayModeDescriptor.init(from:))
    let needsNominal = origDesc.refreshRate < 1.0 || safeDescs.contains(where: { $0.refreshRate < 1.0 })
      || allDescs.contains(where: {
        $0.width == original.width && $0.height == original.height && $0.refreshRate < 1.0
      })
    let nomHz = needsNominal ? Double(nominalDisplayHz(for: display)) : 60.0
    if let chosen = selectPreferredOneXIndex(
      in: safeDescs,
      original: origDesc,
      allModes: allDescs,
      nominalHz: nomHz,
      boostHz: boostHz
    ) {
      print(hz(safeModes[chosen.index]))
    }
    exit(0)
  }
  // displaymode plan [<width> <height>]: what a hold of that size (the
  // desktop's own size by default) would do now, as decide() says, in one line:
  // "<width> <height> <Hz> <1x|kept|already|none> <pixel width> <pixel height>".
  // launch.sh takes the games' refresh rate and frame caps from it (the rate of
  // the mode the display ends up in); the hold itself runs the same decide().
  // displaymode info: the desktop and that plan as key=value lines (the app).
  if (args.count == 2 || args.count == 4) && args[1] == "plan" {
    let w = args.count == 4 ? Int(args[2]) ?? original.width : original.width
    let h = args.count == 4 ? Int(args[3]) ?? original.height : original.height
    let (mode, kind) = decide(w, h)
    print("\(mode.width) \(mode.height) \(hz(mode)) \(kind) \(mode.pixelWidth) \(mode.pixelHeight)")
    exit(0)
  }
  if args.count == 2 && args[1] == "plan-full" {
    let (mode, kind) = decide(original.width, original.height)
    print("\(original.width) \(original.height) \(hz(original)) \(mode.width) \(mode.height) \(hz(mode)) \(kind)")
    exit(0)
  }
  if args.count == 2 && args[1] == "info" {
    let (mode, kind) = decide(original.width, original.height)
    let hidpi = original.pixelWidth != original.width || original.pixelHeight != original.height
    let native = original.ioFlags & UInt32(kDisplayModeNativeFlag) != 0
    print("""
      desktop_width=\(original.width)
      desktop_height=\(original.height)
      desktop_pixel_width=\(original.pixelWidth)
      desktop_pixel_height=\(original.pixelHeight)
      desktop_hz=\(hz(original))
      desktop_kind=\(hidpi ? (native ? "hidpi" : "hidpi-scaled") : "1x")
      game_width=\(mode.width)
      game_height=\(mode.height)
      game_pixel_width=\(mode.pixelWidth)
      game_pixel_height=\(mode.pixelHeight)
      game_hz=\(hz(mode))
      plan=\(kind)
      main_name=\(mainDisplayName())
      """)
    exit(0)
  }
  if args.count == 2 && args[1] == "restore-gamma" {
    CGDisplayRestoreColorSyncSettings()
    exit(0)
  }
  if args.count == 5 && args[1] == "set", let w = Int(args[2]), let h = Int(args[3]), let targetHz = Double(args[4]) {
    let safeModes = usableOneX(w, h)
    let safeDescs = safeModes.map(DisplayModeDescriptor.init(from:))
    let needsNominal = safeDescs.contains(where: { $0.refreshRate < 1.0 })
    let nomHz = needsNominal ? Double(nominalDisplayHz(for: display)) : 60.0
    guard let idx = selectSetModeIndex(in: safeDescs, targetHz: targetHz, originalFlags: original.ioFlags, nominalHz: nomHz) else {
      say("no 1x \(w)x\(h) mode"); exit(1)
    }
    let mode = safeModes[idx]
    let modeSpec = ModeSpec(from: mode)
    let (ok, applied, detail) = switchTo1xReliable(on: display, id: mode.ioDisplayModeID, spec: modeSpec, fallbackMode: mode)
    guard ok else { say("could not switch mode (\(detail))"); exit(1) }
    let actual = applied ?? mode
    say("set \(w)x\(h) at 1x, \(hz(actual)) Hz"); exit(0)
  }
  guard args.count == 4, let w = Int(args[1]), let h = Int(args[2]), let pid = Int32(args[3]) else {
    FileHandle.standardError.write(
      "usage: displaymode <width> <height> <pid> | current | name | restore | plan [<width> <height>] | info | best <width> <height> | set <width> <height> <hz>\n"
        .data(using: .utf8)!)
    exit(2)
  }

  // The lock first, then the record: a restore never takes the record of a hold
  // that is on for one left behind. (An earlier hold that is ending may have the
  // lock for a moment: launch.sh stops it before it starts this one.)
  guard takeLock(tries: 30) else {
    say("another displaymode hold is active; exiting")
    exit(1)
  }
  let heldDisplayID = display
  let heldDisplayUUID = displayUUID(display)
  // Re-read the settled display mode and full mode list AFTER acquiring the lock:
  // a back-to-back launch can start while a finishing hold is mid-restore, so the
  // pre-lock snapshot could capture an in-flight transition mode instead of the user's desktop.
  if let settledOriginal = CGDisplayCopyDisplayMode(display) {
    original = settledOriginal
  }
  allModes = CGDisplayCopyAllDisplayModes(display, allOpts) as? [CGDisplayMode] ?? allModes
  // The desktop's mode: the one at the start, or, when the display is already in
  // the 1x mode and a hold left its record behind, the mode that hold recorded.
  var desktop = original
  var desktopSpec = ModeSpec(from: original)
  if original.pixelWidth == w && original.pixelHeight == h && original.width == w && original.height == h,
     let rec = readSavedRecord(),
     let saved = findFreshMode(for: display, id: rec.origID, spec: rec.origSpec) {
    desktop = saved
    desktopSpec = rec.origSpec ?? ModeSpec(from: saved)
  }

  // What decide() chose for this hold (set below; restore() needs it).
  var holdKind = ""
  // Put the desktop's mode back if the game (Wine) left another one.
  // When this hold did not switch the mode (kept, already, none) and the display
  // now has the desktop's size and pixels at another refresh rate, that rate is
  // the player's (System Settings or BetterDisplay while the game ran): left as
  // it is. Modern Warfare 3, 2026-11-24: the player set 160 Hz during the game
  // and the hold put the 144 Hz it had started with back when the game ended.
  // (A game's own size change is still undone: Black Ops II switched a
  // 1920x1080 desktop to 2560x1440 the same night.)
  func restore() {
    let targetDisp = resolveDisplay(uuid: heldDisplayUUID, fallbackID: heldDisplayID)
    guard let now = CGDisplayCopyDisplayMode(targetDisp) else { return }
    if holdKind != "1x" && now.ioDisplayModeID != desktop.ioDisplayModeID
        && now.width == desktop.width && now.height == desktop.height
        && now.pixelWidth == desktop.pixelWidth && now.pixelHeight == desktop.pixelHeight {
      say("left \(now.width)x\(now.height) at \(hz(now, on: targetDisp)) Hz: the refresh rate was changed during the game")
      try? FileManager.default.removeItem(atPath: stateFile)
      return
    }
    if !modesMatch(now, desktop) {
      // Re-lookup freshly and retry to ride out transient WindowServer/BetterDisplay races.
      let (ok, _, detail) = restoreModeReliable(on: targetDisp, id: desktop.ioDisplayModeID, spec: desktopSpec, fallbackMode: desktop)
      let suffix = ok ? (detail.isEmpty ? "" : " (\(detail))") : " FAILED (\(detail))"
      say("restored \(desktop.width)x\(desktop.height) \(hz(desktop, on: targetDisp)) Hz\(suffix)")
      if !ok {
        // NEVER delete stateFile on failure: let cleanup / next Siliconium launch recover it!
        return
      }
    }
    try? FileManager.default.removeItem(atPath: stateFile)
  }
  activeSignalSources = []
  for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler { restore(); exit(0) }
    s.resume()
    activeSignalSources.append(s)
  }

  // What to do: decide() (see there), the same rule "plan" reports.
  let (target, kind) = decide(w, h)
  holdKind = kind
  switch kind {
  case "already":
    say("already \(w)x\(h) at 1x (\(hz(original)) Hz); watching pid \(pid)")
  case "kept":
    say("kept the desktop's \(w)x\(h) mode (HiDPI at \(original.pixelWidth)x\(original.pixelHeight), "
        + "\(hz(original)) Hz); watching pid \(pid)")
  case "1x":
    writeSavedRecord(orig: desktop, held: target, on: display)
    let targetSpec = ModeSpec(from: target)
    let (ok, applied, detail) = switchTo1xReliable(on: display, id: target.ioDisplayModeID, spec: targetSpec, fallbackMode: target)
    if ok {
      let held = applied ?? target
      if held.ioDisplayModeID != target.ioDisplayModeID {
        writeSavedRecord(orig: desktop, held: held, on: display)
      }
      let suffix = detail.isEmpty ? "" : " (\(detail))"
      say("\(w)x\(h) at 1x, \(hz(held)) Hz, until pid \(pid) ends\(suffix)")
    } else {
      say("could not switch mode (\(detail))")
      try? FileManager.default.removeItem(atPath: stateFile)
      // Never leave a failed hold watching the game: otherwise restore() on exit
      // could overwrite the user's desktop with an unintended mode.
      exit(1)
    }
  default:
    say("no 1x \(w)x\(h) mode; watching pid \(pid)")
  }
  // Watch on a timer so the signal sources on the main queue still run.
  let timer = DispatchSource.makeTimerSource(queue: .main)
  timer.schedule(deadline: .now() + 1, repeating: 1)
  timer.setEventHandler {
    if kill(pid, 0) != 0 {
      // Give Wine a moment to put things back itself before checking.
      sleep(2)
      restore()
      exit(0)
    }
  }
  timer.resume()
  activeWatchTimer = timer
  _ = lockFD
  dispatchMain()
}

#if !DISPLAYMODE_TEST
@main
enum DisplayModeEntry {
  static func main() {
    runDisplayModeCLI()
  }
}
#endif
