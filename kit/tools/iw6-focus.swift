import AppKit

// AppKit can bring Ghosts forward while its Win32 window is still iconic.
// Ask Wine to restore that window only after the Ghosts process gains focus.
let args = CommandLine.arguments
// iw6-focus <game pid> <wine> <iw6-restore.exe> [executable name]: the name
// (default iw6sp64_ship.exe) is passed on to iw6-restore.exe (Call of Duty 2
// minimizes its fullscreen window the same way when it loses focus).
// A game pid of 0: the game is found by that executable name (or one of a ':'
// list: a fix's own executable, the game's) (a launcher or
// another Windows program starts it: Plutonium, IW4X): the process running it
// that shows a window of at least 640x480; this waits up to 15 minutes.
guard args.count == 4 || args.count == 5, let pidArgument = Int32(args[1]), pidArgument >= 0 else { exit(2) }
func windowsProgram(_ pid: pid_t) -> String? {
    var mib = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
    // argc, the executable's path, padding, then argv[0] (Wine's: the Windows program)
    var start = MemoryLayout<Int32>.size
    while start < size && buffer[start] != 0 { start += 1 }
    while start < size && buffer[start] == 0 { start += 1 }
    var end = start
    while end < size && buffer[end] != 0 { end += 1 }
    guard end > start, let argv0 = String(bytes: buffer[start..<end], encoding: .utf8) else { return nil }
    return argv0.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
}
let gamePID: Int32 = {
    if pidArgument > 0 { return pidArgument }
    guard args.count == 5 else { exit(2) }
    let wanted = Set(args[4].lowercased().split(separator: ":").map(String.init))
    let deadline = Date().addingTimeInterval(900)
    var minimizedPID: Int32 = 0
    var minimizedHits = 0
    while Date() < deadline {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var smallPID: Int32 = 0
        for info in list {
            guard let pid = info[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double,
                  let name = windowsProgram(pid)?.lowercased(), wanted.contains(name) else { continue }
            if width >= 640 && height >= 480 { return pid }
            // Wine's iconic (minimized) titlebar window is 160x31 — avoid matching
            // transient pre-game splash/console windows like Plutonium's console.
            if smallPID == 0 && width >= 140 && width <= 220 && height >= 24 && height <= 48 { smallPID = pid }
        }
        // Exclusive-fullscreen games (e.g. WaW) can minimize themselves to Wine's
        // iconic 160x31 window immediately when started behind another app.
        if smallPID != 0 {
            if smallPID == minimizedPID { minimizedHits += 1 } else { minimizedPID = smallPID; minimizedHits = 1 }
            if minimizedHits >= 10 { return smallPID }
        } else {
            minimizedPID = 0; minimizedHits = 0
        }
        usleep(150_000)
    }
    exit(0)
}()
// iw6-restore.exe's target: the program the game's process runs (names may be
// a ':' list: a fix's executable or the game's own)
let restoreTarget: String? = args.count == 5 ? (args[4].contains(":") ? (windowsProgram(gamePID) ?? String(args[4].split(separator: ":").last!)) : args[4]) : nil
let workspace = NSWorkspace.shared
// Initialize AppKit's connection to WindowServer as a background-only helper so
// NSWorkspace.didActivateApplicationNotification is delivered reliably.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
}
var pending: DispatchWorkItem?
// The restore helper runs on Wine's own loader, not on the copy inside the
// Game Mode bundle (tools/game-bundle.sh) that the caller passes: a program
// started from an app bundle's executable took 3.9 s to start instead of 1.2 s
// (Black Ops 4, 2026-11-23), all of it black screen after Cmd-Tab back.
let (restoreLoader, restoreEnvironment): (String, [String: String]) = {
    var environment = ProcessInfo.processInfo.environment
    let macOS = URL(fileURLWithPath: args[2]).deletingLastPathComponent()
    let contents = macOS.deletingLastPathComponent()
    let bundle = contents.deletingLastPathComponent()
    if macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", bundle.pathExtension == "app" {
        let plain = bundle.deletingLastPathComponent().appendingPathComponent("wine").path
        if FileManager.default.isExecutableFile(atPath: plain) {
            environment.removeValue(forKey: "WINELOADER")
            return (plain, environment)
        }
    }
    return (args[2], environment)
}()

// The restore helper stays running from the game's start (iw6-restore.exe
// --wait): a Cmd-Tab back then only writes a line to it, instead of starting
// a Wine program (2.6-5 s while the game runs; the screen stayed black that
// long). A one-shot helper is the fallback if it is not running.
signal(SIGPIPE, SIG_IGN)
let residentInput = Pipe(), residentOutput = Pipe()
let resident: Process? = {
    let helper = Process()
    helper.executableURL = URL(fileURLWithPath: restoreLoader)
    helper.environment = restoreEnvironment
    helper.arguments = [args[3], "--wait"] + (restoreTarget.map { [$0] } ?? [])
    helper.standardInput = residentInput
    helper.standardOutput = residentOutput
    helper.standardError = FileHandle.nullDevice
    residentOutput.fileHandleForReading.readabilityHandler = { handle in
        let answer = String(decoding: handle.availableData, as: UTF8.self)
        if answer.contains("1") {
            FileHandle.standardOutput.write(Data("Siliconium: restored the game window in Wine\n".utf8))
        }
    }
    return (try? helper.run()) != nil ? helper : nil
}()

let restoreOnActivation: @MainActor @Sendable () -> Void = {
    pending?.cancel()
    let work = DispatchWorkItem {
        guard workspace.frontmostApplication?.processIdentifier == gamePID else { return }
        if let resident, resident.isRunning,
           (try? residentInput.fileHandleForWriting.write(contentsOf: Data("\n".utf8))) != nil {
            return
        }
        let restore = Process()
        restore.executableURL = URL(fileURLWithPath: restoreLoader)
        restore.environment = restoreEnvironment
        restore.arguments = [args[3]] + (restoreTarget.map { [$0] } ?? [])
        restore.standardInput = FileHandle.nullDevice
        restore.standardOutput = FileHandle.nullDevice
        restore.standardError = FileHandle.nullDevice
        restore.terminationHandler = { process in
            if process.terminationStatus == 0 {
                FileHandle.standardOutput.write(Data("Siliconium: restored the game window in Wine\n".utf8))
            }
        }
        try? restore.run()
    }
    pending = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
}

// macOS screenshot/screen-recording UI (Cmd+Shift+3/4/5) and transient system
// overlays (Spotlight, Control Center, Notification Center): never hide the
// fullscreen game when these appear on top, so players can capture or record
// without the game minimizing.
@Sendable func isSystemOverlay(_ app: NSRunningApplication?) -> Bool {
    guard let app else { return true }
    if app.activationPolicy != .regular { return true }
    guard let bid = app.bundleIdentifier?.lowercased() else { return false }
    return bid == "com.apple.screencaptureui"
        || bid == "com.apple.screenshot.launcher"
        || bid == "com.apple.screenshot"
        || bid == "com.apple.screencontinuity"
        || bid == "com.apple.controlcenter"
        || bid == "com.apple.notificationcenterui"
        || bid == "com.apple.spotlight"
}

@Sendable func isScreenCaptureActive() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.screencaptureui").isEmpty
}

/// True when the game currently owns a fullscreen or full-screen borderless
/// window covering an active display (matching winemac's WineWindow.fullscreen
/// guard so genuine desktop/titlebar windows stay visible on Cmd-Tab).
let gameCoversScreen: @MainActor @Sendable () -> Bool = {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
        return false
    }
    var screens: [CGRect] = []
    var displayCount: UInt32 = 0
    if CGGetActiveDisplayList(0, nil, &displayCount) == .success, displayCount > 0 {
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        if CGGetActiveDisplayList(displayCount, &displays, &displayCount) == .success {
            for id in displays.prefix(Int(displayCount)) {
                screens.append(CGDisplayBounds(id))
            }
        }
    }
    if screens.isEmpty {
        screens.append(CGDisplayBounds(CGMainDisplayID()))
    }
    // Additive notched MacBook Pro below-notch safe area (where borderless
    // fullscreen below the camera housing has y = top inset, h = full - inset).
    if #available(macOS 12.0, *) {
        for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let cg = CGDisplayBounds(CGDirectDisplayID(num.uint32Value))
            let inset = screen.safeAreaInsets.top
            screens.append(CGRect(x: cg.origin.x, y: cg.origin.y + inset, width: cg.width, height: cg.height - inset))
        }
    }
    for info in list {
        guard (info[kCGWindowOwnerPID as String] as? Int32) == gamePID,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let x = bounds["X"] as? Double, let y = bounds["Y"] as? Double,
              let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double else { continue }
        let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
        if layer > 0 && width >= 640 && height >= 480 { return true }
        for screen in screens {
            if abs(width - Double(screen.width)) <= 2.0
                && abs(height - Double(screen.height)) <= 2.0
                && abs(x - Double(screen.origin.x)) <= 2.0
                && abs(y - Double(screen.origin.y)) <= 2.0 {
                return true
            }
        }
    }
    return false
}

/// Live frontmost PID via Process Manager (uncached), falling back to NSWorkspace.
let liveFrontmostPID: () -> pid_t? = {
    typealias GetFront = @convention(c) (UnsafeMutablePointer<UInt32>) -> Int32
    typealias GetPID = @convention(c) (UnsafePointer<UInt32>, UnsafeMutablePointer<pid_t>) -> Int32
    let pFront = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetFrontProcess")
    let pPID = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessPID")
    guard let pFront, let pPID else {
        return { workspace.frontmostApplication?.processIdentifier }
    }
    let getFront = unsafeBitCast(pFront, to: GetFront.self)
    let getPID = unsafeBitCast(pPID, to: GetPID.self)
    return {
        var psn: [UInt32] = [0, 0]
        var pid: pid_t = 0
        if getFront(&psn) == 0 && getPID(&psn, &pid) == 0 && pid > 0 { return pid }
        return workspace.frontmostApplication?.processIdentifier
    }
}()

/// Inspect on-screen normal windows (layer 0) belonging to `pid`.
/// Returns `(frontWid, wantedValid)` where `frontWid` is the top normal window
/// (preferring >= 50x50) and `wantedValid` is true iff `wantedWid != 0` is
/// still on-screen, layer 0, and owned by `pid`.
@Sendable func inspectWindowsForPID(_ pid: pid_t, wantedWid: CGWindowID = 0) -> (frontWid: CGWindowID, wantedValid: Bool) {
    guard pid > 0,
          let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
        return (0, false)
    }
    var frontLarge: CGWindowID = 0
    var fallback: CGWindowID = 0
    var wantedValid = false
    for info in list {
        guard (info[kCGWindowOwnerPID as String] as? Int32) == pid else { continue }
        let layer = (info[kCGWindowLayer as String] as? Int) ?? 0
        guard layer == 0,
              let wid = info[kCGWindowNumber as String] as? UInt32, wid != 0 else { continue }
        if wantedWid != 0 && wid == wantedWid {
            wantedValid = true
        }
        if frontLarge == 0 {
            if let bounds = info[kCGWindowBounds as String] as? [String: Any],
               let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double,
               width >= 50.0, height >= 50.0 {
                frontLarge = wid
            }
            if fallback == 0 { fallback = wid }
        }
        if frontLarge != 0 && (wantedWid == 0 || wantedValid) {
            break
        }
    }
    return (frontLarge != 0 ? frontLarge : fallback, wantedValid)
}

/// Top on-screen normal window (layer 0) belonging to `pid`, or 0 if none.
@Sendable func frontWindowForPID(_ pid: pid_t) -> CGWindowID {
    inspectWindowsForPID(pid).frontWid
}

/// WindowServer's own "make this the front process" (what a click on the
/// window does); answers nil when the private functions are not there.
let setFrontProcess: (pid_t, CGWindowID) -> Int32? = {
    typealias PSNForPID = @convention(c) (pid_t, UnsafeMutablePointer<UInt32>) -> Int32
    typealias SetFront = @convention(c) (UnsafeMutablePointer<UInt32>, UInt32, UInt32) -> Int32
    let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessForPID"),   // RTLD_DEFAULT
          let f = sky.flatMap({ dlsym($0, "_SLPSSetFrontProcessWithOptions") }) else { return { _, _ in nil } }
    let psnForPID = unsafeBitCast(p, to: PSNForPID.self), setFront = unsafeBitCast(f, to: SetFront.self)
    return { pid, window in
        var psn: [UInt32] = [0, 0]   // ProcessSerialNumber (high, low)
        guard psnForPID(pid, &psn) == 0 else { return nil }
        return setFront(&psn, window, 0x200)   // kCPSUserGenerated
    }
}()

// The game has been the active app at least once (its first frames drawn)
var wasFront = false
var isFront = false
var lastFrontAt: Date?
var pendingHide: DispatchWorkItem?
var hideRestoreGen: UInt64 = 0
// SIL_RESTORE_GAMMA_ON_DEACTIVATE=1 (Call of Duty 1 / United Offensive):
// id Tech 3 sets a ~2x overbright hardware gamma ramp via SetDeviceGammaRamp
// once at startup. Without display capture (CaptureDisplaysForFullscreen=n),
// macOS never resets ColorSync gamma when the player Cmd-Tabs away or the
// game exits, leaving all macOS apps washed out / overly bright. Restore
// macOS ColorSync settings whenever another app takes focus or the game ends;
// winemac's SIL_REAPPLY_GAMMA=1 re-applies the game's ramp on Cmd-Tab back.
let restoreGammaOnDeactivate = ProcessInfo.processInfo.environment["SIL_RESTORE_GAMMA_ON_DEACTIVATE"] == "1"
let hideOnDeactivate = ProcessInfo.processInfo.environment["SIL_HIDE_ON_DEACTIVATE"] != "0"
let preserveHideFocus = ProcessInfo.processInfo.environment["SIL_WINEMAC_PRESERVE_HIDE_FOCUS"] != "0"
var gammaRestored = false

let restoreTargetFocusIfHijacked: @MainActor @Sendable (pid_t, CGWindowID, UInt64, UInt32, UInt32, UInt32, Bool) -> Void = {
    targetPID, targetWid, gen, keyDown0, lMouse0, rMouse0, forceReassert in
    guard targetPID > 0, targetPID != gamePID, hideRestoreGen == gen, !isFront else { return }
    guard let game = NSRunningApplication(processIdentifier: gamePID), !game.isActive, game.isHidden else { return }
    guard !isScreenCaptureActive() else { return }
    if CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) != lMouse0
        || CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown) != rMouse0
        || CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) != keyDown0 {
        return
    }
    if CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) { return }
    guard let target = NSRunningApplication(processIdentifier: targetPID),
          !target.isTerminated, !target.isHidden,
          target.activationPolicy == .regular else { return }
    let frontPID = liveFrontmostPID() ?? 0
    if frontPID == gamePID { return }
    if frontPID != targetPID {
        let nowFront = frontPID > 0 ? NSRunningApplication(processIdentifier: frontPID) : workspace.frontmostApplication
        if let nowFront, isSystemOverlay(nowFront) { return }
    }
    let (frontWid, targetWidValid) = inspectWindowsForPID(targetPID, wantedWid: targetWid)
    let preferredWid = (targetWid != 0 && targetWidValid) ? targetWid : frontWid
    if !forceReassert && frontPID == targetPID && (preferredWid == 0 || frontWid == preferredWid) {
        return
    }
    if setFrontProcess(targetPID, preferredWid) != 0 {
        _ = target.activate(options: [])
    }
}

let updateVisibility: @MainActor @Sendable () -> Void = {
    let front = workspace.frontmostApplication
    if front?.processIdentifier == gamePID {
        pendingHide?.cancel()
        pendingHide = nil
        hideRestoreGen &+= 1
        if !isFront {
            isFront = true
            lastFrontAt = Date()
        }
        wasFront = true
        gammaRestored = false
        restoreOnActivation()
    } else if isSystemOverlay(front) || isScreenCaptureActive() {
        // Keep the fullscreen game visible and un-minimized while the user
        // takes a screenshot or uses the screen recording overlay.
        isFront = false
        pending?.cancel()
        pendingHide?.cancel()
        pendingHide = nil
    } else {
        isFront = false
        pending?.cancel()
        if restoreGammaOnDeactivate && !gammaRestored {
            CGDisplayRestoreColorSyncSettings()
            gammaRestored = true
        }
        // As Windows does with a fullscreen game on Alt-Tab: the game goes
        // out of the way when the player switches to another app. Left on
        // screen, its fullscreen window stayed above the desktop, black,
        // behind the other app (Ghosts; and every game once the display was
        // no longer captured, 2026-11-24). Cmd-Tab back shows it again (macOS
        // unhides an app it activates) and the window is restored above.
        // Hide only once the game has been in front for >= 3.0 s (matching
        // winemac.so's post-activation guard so rapid switches are never
        // double-hidden) and defer fallback game.hide() by 200 ms on a
        // cancellable DispatchWorkItem so winemac.so hides once cleanly
        // without double-hiding. Respect SIL_HIDE_ON_DEACTIVATE=0 so
        // HIDE_ON_CMDTAB=0 keeps the game visible for Discord/OBS capture.
        if hideOnDeactivate && wasFront,
           let since = lastFrontAt, Date().timeIntervalSince(since) >= 3.0,
           pendingHide == nil {
            let work = DispatchWorkItem {
                MainActor.assumeIsolated {
                    pendingHide = nil
                    let currentFront = liveFrontmostPID().flatMap { NSRunningApplication(processIdentifier: $0) }
                        ?? workspace.frontmostApplication
                    if currentFront?.processIdentifier == gamePID
                        || isSystemOverlay(currentFront)
                        || isScreenCaptureActive() {
                        return
                    }
                    if hideOnDeactivate && gameCoversScreen(),
                       let game = NSRunningApplication(processIdentifier: gamePID),
                       !game.isActive, !game.isHidden {
                        let targetPID = currentFront?.processIdentifier ?? 0
                        let targetWid = preserveHideFocus ? frontWindowForPID(targetPID) : 0
                        let keyDown0 = preserveHideFocus ? CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) : 0
                        let lMouse0 = preserveHideFocus ? CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) : 0
                        let rMouse0 = preserveHideFocus ? CGEventSource.counterForEventType(.combinedSessionState, eventType: .rightMouseDown) : 0
                        hideRestoreGen &+= 1
                        let gen = hideRestoreGen
                        _ = game.hide()
                        if preserveHideFocus && targetPID > 0 && targetPID != gamePID {
                            restoreTargetFocusIfHijacked(targetPID, targetWid, gen, keyDown0, lMouse0, rMouse0, true)
                            for delayMs in [15, 60, 150] {
                                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) {
                                    MainActor.assumeIsolated {
                                        restoreTargetFocusIfHijacked(targetPID, targetWid, gen, keyDown0, lMouse0, rMouse0, false)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            pendingHide = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200), execute: work)
        }
    }
}

// SIL_FOCUS_FROM=<name>[:<name>…] (set by every Siliconium launcher): a game
// that another program starts (a launcher, Plutonium's bootstrapper, Steam,
// Battle.net) is not brought forward by macOS, so the keys went to the app that
// was in front and macOS Game Mode stayed off until a click. Once the game's
// window is on screen it is made the active app, ONCE per start (the first
// 5 minutes after its window was found), whichever app is in front then: the
// player started it from Siliconium (owner, 2026-11-24: "No pasaba en la
// 1.0.0"). Until then a player who went to another app while the game loaded
// got it left behind: Black Ops' exclusive
// fullscreen draws nothing while it is not the active app, so the intro and
// menu stayed black until a click (1.0.0's captured display had kept the game
// above everything). The names only say, in the log, where it came from.
// Never again after that first time: Cmd-Tab away later is the player's.
//
// macOS 14+ activation is cooperative: a request from a helper may be
// ignored when the app in front has not yielded. So: the documented request
// first; if the game is still not in front half a second later, WindowServer
// is asked to make it the front process (SkyLight's
// _SLPSSetFrontProcessWithOptions, as macOS's own app switchers do; looked up
// at run time, skipped if missing); the log says which one worked.
/// The game's screen window (not one of its message boxes), if it is on screen.
/// Returns (windowID, isMinimizedFallback) so bringFront can also restore a
/// game that started minimized to Wine's iconic 160x31 window.
func gameWindowOnScreen() -> (CGWindowID, Bool)? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
    var fallback: CGWindowID?
    for info in list {
        guard (info[kCGWindowOwnerPID as String] as? Int32) == gamePID,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double else { continue }
        let wid = (info[kCGWindowNumber as String] as? UInt32) ?? 0
        if width >= 640 && height >= 480 { return (wid, false) }
        if fallback == nil && width >= 140 && width <= 220 && height >= 24 && height <= 48 { fallback = wid }
    }
    return fallback.map { ($0, true) }
}
func say(_ text: String) { FileHandle.standardOutput.write(Data("Siliconium: \(text)\n".utf8)) }
let frontFrom = (ProcessInfo.processInfo.environment["SIL_FOCUS_FROM"] ?? "").split(separator: ":").map { $0.lowercased() }
var frontTries = 0
var frontFirstFrom = ""
let frontSince = Date()
let bringFront: Timer? = frontFrom.isEmpty ? nil : Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { timer in
    MainActor.assumeIsolated {
        if Date().timeIntervalSince(frontSince) > 300 { timer.invalidate(); return }
        guard let (window, isMinimized) = gameWindowOnScreen(), let game = NSRunningApplication(processIdentifier: gamePID),
              let front = workspace.frontmostApplication else { return }
        if front.processIdentifier == gamePID {
            if isMinimized {
                restoreOnActivation()
                frontTries += 1
                if frontTries >= 15 { timer.invalidate() }
                return
            }
            if frontTries > 0 {
                say("the game is in front (from \(frontFirstFrom), \(frontTries == 1 ? "macOS request" : "WindowServer"))")
            }
            timer.invalidate(); return
        }
        let names = [front.bundleIdentifier, windowsProgram(front.processIdentifier)].compactMap { $0?.lowercased() }
        let from = names.last ?? "another app"
        frontTries += 1
        if frontTries == 1 {
            frontFirstFrom = from
            // as if the app in front handed over (macOS's cooperative activation)
            let asked = game.activate(from: front, options: [.activateAllWindows]) || game.activate(options: [.activateAllWindows])
            say("bringing the game to the front from \(from)\(names.contains(where: frontFrom.contains) ? "" : " (another app)") (\(asked ? "asked" : "refused"))")
        } else if let result = setFrontProcess(gamePID, window) {
            if frontTries == 2 { say("macOS did not bring it; asking WindowServer (\(result == 0 ? "ok" : "error \(result)"))") }
        } else {
            _ = game.activate(options: [.activateAllWindows])
        }
        if frontTries >= 10 { say("the game did not come to the front"); timer.invalidate() }
    }
}

let observer = workspace.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
) { _ in
    MainActor.assumeIsolated { updateVisibility() }
}
let checkGame = Timer.scheduledTimer(withTimeInterval: restoreGammaOnDeactivate ? 0.25 : 1.0, repeats: true) { _ in
    if kill(gamePID, 0) != 0 {
        CFRunLoopStop(CFRunLoopGetMain())
        return
    }
    if restoreGammaOnDeactivate {
        MainActor.assumeIsolated { updateVisibility() }
    }
}
var sigSources: [DispatchSourceSignal] = []
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler {
        if restoreGammaOnDeactivate { CGDisplayRestoreColorSyncSettings() }
        CFRunLoopStop(CFRunLoopGetMain())
    }
    src.resume()
    sigSources.append(src)
}
MainActor.assumeIsolated { updateVisibility() }
CFRunLoopRun()
if restoreGammaOnDeactivate { CGDisplayRestoreColorSyncSettings() }
pending?.cancel()
pendingHide?.cancel()
try? residentInput.fileHandleForWriting.close()
bringFront?.invalidate()
checkGame.invalidate()
sigSources.forEach { $0.cancel() }
workspace.notificationCenter.removeObserver(observer)
