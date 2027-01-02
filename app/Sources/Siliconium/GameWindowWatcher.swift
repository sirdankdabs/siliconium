import CoreGraphics
import Foundation

// MARK: - Game Window Watcher

struct GameWindowTarget {
    let executable: String
    var plutoniumMode: String? = nil
    var startsOutsideScript = false
    var isBOIII = false
    var isIW8 = false
    var isIW8x = false
    var isBO7Kronos = false
    var isMW19Native = false
    var isIWDX12 = false
    var isMW4CrossArch = false
    var isBO6CrossArch = false
    var isColdWarCrossArch = false
    var isCOD3 = false
    var acceptsFullscreenWindows = false
    /// Call of Duty / United Offensive / Call of Duty 2 / WWII (Steam, campaign and multiplayer): their
    /// fullscreen window sits at a raised level (21; CoD2 captured: shielding
    /// level), so it was never seen and Siliconium stayed in front (menu bar
    /// shown, CoD1's intro played behind it). Such a game is also handed the
    /// activation explicitly (macOS 14 only lets the active app do it)
    var acceptsRaisedWindows = false

    static func game(_ game: Game, mode: String) -> Self {
        switch game {
        case .waw: .init(executable: mode == "mp" ? "t4mp.exe" : "t4sp.exe", plutoniumMode: mode == "mp" ? "t4mp" : "t4sp")
        case .bo1: .init(executable: mode == "mp" ? "t5mp.exe" : "t5sp.exe", plutoniumMode: mode == "mp" ? "t5mp" : "t5sp")
        case .bo2: .init(executable: mode == "mp" ? "t6mp.exe" : "t6zm.exe", plutoniumMode: mode == "mp" ? "t6mp" : "t6zm")
        case .iw5: .init(executable: "iw5mp.exe", plutoniumMode: "iw5mp")
        case .iw4: .init(executable: "iw4x.exe")
        case .boiii: .init(executable: "boiii.exe", isBOIII: true)
        case .bo3: .init(executable: "codblkops3_exe", startsOutsideScript: true)
        case .steam: .init(executable: "steam.exe", startsOutsideScript: true)
        case .battlenet: .init(executable: "Battle.net.exe", startsOutsideScript: true)
        case .cod4x: .init(executable: "iw3mp.exe")
        // CBServers clients map the game into their own 64-bit process, which
        // opens the game's fullscreen window directly under DXMT
        case .iw6x: .init(executable: "iw6x.exe", acceptsFullscreenWindows: true)
        case .s1x: .init(executable: "s1x.exe", acceptsFullscreenWindows: true)
        case .iw7mod: .init(executable: "iw7-mod.exe", acceptsFullscreenWindows: true)
        case .horizonmw: .init(executable: "hmw-mod.exe", acceptsFullscreenWindows: true)
        case .iw8mod: .init(executable: "ModernWarfare.exe", isIW8: true, acceptsFullscreenWindows: true, acceptsRaisedWindows: true)
        case .iw8x: .init(executable: "IW8x.exe", isIW8x: true, acceptsFullscreenWindows: true, acceptsRaisedWindows: true)
        case .plutonium, .ownFiles, .t9mod, .t10mod, .kronos, .alterware: .init(executable: "")
        }
    }

    static func visibleConsoleWindows() -> Set<CGWindowID> {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let consoles = consolePIDs(windows)
        return Set(windows.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32, consoles.contains(pid) else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        })
    }

    /// Owners of Wine console (conhost.exe) windows. Wine's processes started
    /// from Siliconium's Game Mode bundle (kit/tools/game-bundle.sh) all show
    /// the owner name "Siliconium Game", so a window's owner is told by its
    /// process's command name, as before by the owner name "conhost.exe".
    static func consolePIDs(_ windows: [[String: Any]]) -> Set<Int32> {
        var consoles = Set<Int32>(), others = Set<Int32>()
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? Int32 else { continue }
            switch window[kCGWindowOwnerName as String] as? String {
            case "conhost.exe": consoles.insert(pid)
            case "Siliconium Game": others.insert(pid)
            default: break
            }
        }
        others.subtract(consoles)
        guard !others.isEmpty else { return consoles }
        for line in ps(["-ww", "-p", others.map(String.init).joined(separator: ","), "-o", "pid=,comm="]).split(separator: "\n") {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            if parts.count == 2, let pid = Int32(parts[0]), parts[1].lowercased().hasSuffix("conhost.exe") { consoles.insert(pid) }
        }
        return consoles
    }

    static var iw8xReadyFile: URL {
        Paths.home.appendingPathComponent("cache/iw8x-crossarch/wv2-ready")
    }

    static let iw8xReadyTimeout: Duration = .seconds(15)

    enum IW8xWindowState: Equatable {
        case none
        case launcherPending(Int32)
        case ready(Int32)
    }

    static func iw8xReadyFileExists() -> Bool {
        var st = stat()
        guard lstat(iw8xReadyFile.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private func filteredVisibleWindows() -> [[String: Any]] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return windows.filter { window in
            guard let layer = window[kCGWindowLayer as String] as? Int,
                  layer == 0 || (acceptsFullscreenWindows && layer >= Int(CGWindowLevelForKey(.mainMenuWindow))) ||
                  (acceptsRaisedWindows && layer > 0),
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            return (bounds["Width"] ?? 0) >= 300 && (bounds["Height"] ?? 0) >= 170
        }
    }

    func iw8xVisibleWindowState() -> IW8xWindowState {
        iw8xVisibleWindowState(in: filteredVisibleWindows())
    }

    private func iw8xVisibleWindowState(in visibleWindows: [[String: Any]]) -> IW8xWindowState {
        // Match the launched MW2019 3D renderer immediately; for IW8x.exe, wait for
        // libiw8x-wv2-present-arm64.dylib's first-frame marker so Siliconium stays
        // visible while WebView2/SwiftShader renders frame #1.
        let owners = Set(visibleWindows.compactMap { $0[kCGWindowOwnerPID as String] as? Int32 })
        guard !owners.isEmpty else { return .none }
        let ids = owners.map(String.init).joined(separator: ",")
        var launcherPID: Int32?
        for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let pid = Int32(parts[0]),
                  let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
            if name == "game_dx12_ship_replay.exe" || name == "modernwarfare.exe" {
                return .ready(pid)
            }
            if name == "iw8x.exe" && launcherPID == nil {
                launcherPID = pid
            }
        }
        guard let launcherPID else { return .none }
        return Self.iw8xReadyFileExists() ? .ready(launcherPID) : .launcherPending(launcherPID)
    }

    static func iw8xRunningGamePID() -> Int32? {
        for line in ps(["-axo", "pid=,command="]).split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let low = parts[1].lowercased()
            if low.contains("iw8x.sh") || low.contains("awk") { continue }
            if low.contains("game_dx12_ship_replay.exe") {
                return pid
            }
        }
        return nil
    }

    func visiblePID(excludingConsoles existingConsoles: Set<CGWindowID>,
                    launchPID: Int32? = nil,
                    iw8xLauncherFirstSeen: ContinuousClock.Instant? = nil) async -> Int32? {
        let visibleWindows = filteredVisibleWindows()
        // cod3.sh execs either runtime in place. Ignore unrelated game,
        // compiler and emulator windows throughout setup and play.
        if isCOD3 {
            guard let launchPID, launchPID > 1, visibleWindows.contains(where: {
                ($0[kCGWindowOwnerPID as String] as? Int32) == launchPID
            }) else { return nil }
            return launchPID
        }
        // The URI can open Plutonium's console before the game renderer.
        if let plutoniumMode {
            let consoles = Self.consolePIDs(visibleWindows)
            for window in visibleWindows {
                guard let owner = window[kCGWindowOwnerPID as String] as? Int32, consoles.contains(owner),
                      let id = window[kCGWindowNumber as String] as? CGWindowID,
                      !existingConsoles.contains(id), let pid = window[kCGWindowOwnerPID as String] as? Int32 else { continue }
                if (window[kCGWindowName as String] as? String)?.hasPrefix("Plutonium ") == true { return pid }
                if (window[kCGWindowName as String] as? String ?? "").isEmpty,
                   Self.bootstrapperPID(plutoniumMode) != nil { return pid }
            }
        }
        if isIW8 {
            // Under Wine 12 ARM64 CrossArch + Apple GPTK 4, wait for ModernWarfare.exe or
            // game_dx12_ship_replay.exe's main 3D window (>= 1000 px wide) so splashes are skipped.
            let largeOwners = Set(visibleWindows.compactMap { window -> Int32? in
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 1000,
                      (bounds["Height"] ?? 0) >= 600 else { return nil }
                return window[kCGWindowOwnerPID as String] as? Int32
            })
            if !largeOwners.isEmpty {
                let ids = largeOwners.map(String.init).joined(separator: ",")
                for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
                    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    guard parts.count == 2, let pid = Int32(parts[0]),
                          let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                    if name == "modernwarfare.exe" || name == "game_dx12_ship_replay.exe" { return pid }
                }
            }
            return nil
        }
        if isIW8x {
            switch iw8xVisibleWindowState(in: visibleWindows) {
            case .ready(let pid):
                return pid
            case .launcherPending(let pid):
                if let firstSeen = iw8xLauncherFirstSeen,
                   firstSeen.duration(to: .now) >= Self.iw8xReadyTimeout {
                    return pid
                }
                return nil
            case .none:
                return nil
            }
        }
        if isBO7Kronos {
            // Native Rosetta 2 + Apple GPTK 4 runs cod25-cod.exe directly; FEX fallback
            // runs Kronos Launcher & BO7 under the "Kronos BO7" window server bundle.
            for window in visibleWindows {
                let owner = (window[kCGWindowOwnerName as String] as? String) ?? ""
                if (owner == "Kronos BO7" || owner.lowercased() == "cod25-cod.exe" || owner.lowercased() == "kronoslauncher.exe"),
                   let pid = window[kCGWindowOwnerPID as String] as? Int32 {
                    return pid
                }
            }
        }
        if isMW4CrossArch {
            // Wait for sp26-cod.exe's main 3D renderer window (>= 1000 px wide),
            // skipping the auxiliary rex_sp conhost.exe console window (~657x432).
            let largeOwners = Set(visibleWindows.compactMap { window -> Int32? in
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 1000,
                      (bounds["Height"] ?? 0) >= 600 else { return nil }
                return window[kCGWindowOwnerPID as String] as? Int32
            })
            if !largeOwners.isEmpty {
                let ids = largeOwners.map(String.init).joined(separator: ",")
                for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
                    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    guard parts.count == 2, let pid = Int32(parts[0]),
                          let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                    if name == "sp26-cod.exe" { return pid }
                }
            }
            return nil
        }
        if isBO6CrossArch {
            // Wait for sp24-cod.exe's main 3D renderer window (>= 1000 px wide),
            // skipping any auxiliary console or splash windows.
            let largeOwners = Set(visibleWindows.compactMap { window -> Int32? in
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 1000,
                      (bounds["Height"] ?? 0) >= 600 else { return nil }
                return window[kCGWindowOwnerPID as String] as? Int32
            })
            if !largeOwners.isEmpty {
                let ids = largeOwners.map(String.init).joined(separator: ",")
                for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
                    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    guard parts.count == 2, let pid = Int32(parts[0]),
                          let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                    if ["sp24-cod.exe", "t10-mod.exe", "cod-cod24.exe", "cod24-cod.exe", "mp24-cod.exe", "cod.exe"].contains(String(name)) {
                        return pid
                    }
                }
            }
            return nil
        }
        if isColdWarCrossArch {
            // Wait for BlackOpsColdWar.exe's main 3D renderer window (>= 1000 px wide),
            // skipping any auxiliary T9 Mod Manager, console, or splash windows.
            let largeOwners = Set(visibleWindows.compactMap { window -> Int32? in
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 1000,
                      (bounds["Height"] ?? 0) >= 600 else { return nil }
                return window[kCGWindowOwnerPID as String] as? Int32
            })
            if !largeOwners.isEmpty {
                let ids = largeOwners.map(String.init).joined(separator: ",")
                for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
                    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    guard parts.count == 2, let pid = Int32(parts[0]),
                          let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                    if name == "blackopscoldwar.exe" { return pid }
                }
            }
            return nil
        }
        if isIWDX12 {
            let largeOwners = Set(visibleWindows.compactMap { window -> Int32? in
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 1000,
                      (bounds["Height"] ?? 0) >= 600 else { return nil }
                return window[kCGWindowOwnerPID as String] as? Int32
            })
            if !largeOwners.isEmpty {
                let ids = largeOwners.map(String.init).joined(separator: ",")
                for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
                    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    guard parts.count == 2, let pid = Int32(parts[0]),
                          let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                    if ["sp22-cod.exe", "cod22-cod.exe", "sp23-cod.exe", "cod23-cod.exe", "vanguard.exe", "cod.exe"].contains(String(name)) {
                        return pid
                    }
                }
            }
            return nil
        }
        if isMW19Native {
            // Wait for ModernWarfare.exe's main 3D renderer window (>= 1000 px wide),
            // skipping its 853x480 splash screen and any auxiliary conhost console window.
            let largeOwners = Set(visibleWindows.compactMap { window -> Int32? in
                guard let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 1000,
                      (bounds["Height"] ?? 0) >= 600 else { return nil }
                return window[kCGWindowOwnerPID as String] as? Int32
            })
            if !largeOwners.isEmpty {
                let ids = largeOwners.map(String.init).joined(separator: ",")
                for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
                    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                    guard parts.count == 2, let pid = Int32(parts[0]),
                          let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
                    if name == "modernwarfare.exe" { return pid }
                }
            }
            return nil
        }
        let owners = Set(visibleWindows.compactMap { $0[kCGWindowOwnerPID as String] as? Int32 })
        guard !owners.isEmpty else { return nil }
        let ids = owners.map(String.init).joined(separator: ",")
        let targetExe = executable.lowercased()
        for line in Self.ps(["-ww", "-p", ids, "-o", "pid=,comm="]).split(separator: "\n") {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let pid = Int32(parts[0]),
                  let name = parts[1].lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else { continue }
            if name == targetExe || (plutoniumMode != nil && name == "plutonium-launcher-win32.exe") { return pid }
            if isBO7Kronos && (name == "cod25-cod.exe" || name == "kronoslauncher.exe") { return pid }
            if isBOIII && (name == "blackops3.exe" || (name.hasPrefix("boiii-") && name.hasSuffix(".exe"))) {
                return pid
            }
            if let plutoniumMode, name == "plutonium-bootstrapper-win32.exe",
               Self.isPlutoniumMode(plutoniumMode, pid: pid) { return pid }
        }
        return nil
    }

    // A window can belong to a console or launcher. Only follow the game's
    // process for crash reporting, without changing which window gets focus.
    func crashOwner(_ windowPID: Int32) -> (Int32, String)? {
        if let mode = plutoniumMode {
            guard let pid = Self.bootstrapperPID(mode) else { return nil }
            return (pid, "plutonium-bootstrapper-win32.exe")
        }
        if isCOD3 || isBO7Kronos || isBOIII || isIW8 || isIW8x {
            let command = Self.ps(["-ww", "-p", String(windowPID), "-o", "comm="])
            if let name = command.trimmingCharacters(in: .whitespacesAndNewlines)
                .split(whereSeparator: { $0 == "/" || $0 == "\\" }).last, !name.isEmpty {
                return (windowPID, String(name))
            }
            return isCOD3 ? (windowPID, executable) : nil
        }
        return (windowPID, executable)
    }

    private static func bootstrapperPID(_ mode: String) -> Int32? {
        for line in ps(["-ww", "-A", "-o", "pid=,comm="]).split(separator: "\n") {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2, let owner = Int32(parts[0]),
                  parts[1].lowercased().hasSuffix("plutonium-bootstrapper-win32.exe") else { continue }
            if isPlutoniumMode(mode, pid: owner) { return owner }
        }
        return nil
    }

    private static func isPlutoniumMode(_ mode: String, pid: Int32) -> Bool {
        ps(["-ww", "-p", String(pid), "-o", "args="]).lowercased().split(whereSeparator: \.isWhitespace)
            .contains { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) == mode }
    }

    private static func ps(_ args: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = args
        return ProcessOutput.capture(process)
    }
}

// MARK: - Paths & Settings

enum Paths {
    /// True when launched with an explicit SIL_HOME sandbox (e.g. fresh-user testing).
    static let isCustomHome: Bool = {
        if let custom = ProcessInfo.processInfo.environment["SIL_HOME"], !custom.isEmpty { return true }
        return false
    }()
    // A fresh-profile preview can have an empty temporary Downloads directory.
    // Only the file picker needs a starting location outside that profile.
    static var previewPickerFolder: URL? {
        guard isCustomHome, let path = ProcessInfo.processInfo.environment["SIL_PICKER_DOWNLOADS"],
              path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
    /// True when any component of a Unix path ends with "." or " " (Windows/Wine
    /// strips trailing dots/spaces in RtlDosPathNameToNtPathName_U, causing
    /// kernel32.dll status c0000135 on every Wine launch).
    static func hasWineUnsafeComponent(_ path: String) -> Bool {
        path.split(separator: "/").contains { comp in
            comp != "." && comp != ".." && (comp.hasSuffix(".") || comp.hasSuffix(" "))
        }
    }
    /// True when Siliconium moved its data folder outside $HOME because the Mac
    /// user folder ends in a trailing dot or space.
    static let usesIsolatedHome: Bool = {
        !isCustomHome && hasWineUnsafeComponent(FileManager.default.homeDirectoryForCurrentUser.path)
    }()
    static func darwinUserCacheDir() -> String? {
        let len = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
        guard len > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: len)
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, len) > 0 else { return nil }
        return String(cString: buf)
    }
    /// ~/Library/Application Support/Siliconium (or $SIL_HOME, or a private 0700
    /// Wine-safe folder when the Mac username ends in "." or " ").
    static let home: URL = {
        if let custom = ProcessInfo.processInfo.environment["SIL_HOME"], !custom.isEmpty {
            return URL(fileURLWithPath: custom)
        }
        let fm = FileManager.default
        let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let defaultHome = support.appendingPathComponent("Siliconium")
        if hasWineUnsafeComponent(fm.homeDirectoryForCurrentUser.path) {
            let safeShared = URL(fileURLWithPath: "/Users/Shared/Siliconium-\(getuid())")
            let target: URL
            if fm.fileExists(atPath: safeShared.path) ||
               (try? fm.createDirectory(at: safeShared, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])) != nil {
                target = safeShared
            } else if let cache = darwinUserCacheDir() {
                let cURL = URL(fileURLWithPath: cache).appendingPathComponent("Siliconium")
                try? fm.createDirectory(at: cURL, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
                target = cURL
            } else {
                target = defaultHome
            }
            if target != defaultHome {
                let oldEngine = defaultHome.appendingPathComponent("engine")
                let newEngine = target.appendingPathComponent("engine")
                if fm.fileExists(atPath: oldEngine.path), !fm.fileExists(atPath: newEngine.path) {
                    try? fm.moveItem(at: oldEngine, to: newEngine)
                }
                let oldSettings = defaultHome.appendingPathComponent("settings.conf")
                let newSettings = target.appendingPathComponent("settings.conf")
                if fm.fileExists(atPath: oldSettings.path), !fm.fileExists(atPath: newSettings.path) {
                    try? fm.moveItem(at: oldSettings, to: newSettings)
                }
            }
            return target
        }
        let home = defaultHome
        let legacy = support.appendingPathComponent(["Black", "Ops", "Mac"].joined(separator: " "))
        if !fm.fileExists(atPath: home.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: home)
        }
        let version = home.appendingPathComponent("engine/siliconium.version")
        let legacyVersion = home.appendingPathComponent("engine/" + ["black", "ops", "mac"].joined(separator: "-") + ".version")
        if !fm.fileExists(atPath: version.path), fm.fileExists(atPath: legacyVersion.path) {
            try? fm.moveItem(at: legacyVersion, to: version)
        }
        return home
    }()
    /// Environment for child kit scripts and tools: propagates SIL_HOME whenever
    /// running isolated or in a custom sandbox.
    static func processEnvironment(merging extra: [String: String] = [:]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        if isCustomHome || usesIsolatedHome {
            env["SIL_HOME"] = home.path
        }
        let controllers = BluetoothControllerAccess.connectedAll()
        let imGranted = BluetoothControllerAccess.isGranted
        env["SIL_INPUT_MONITORING"] = imGranted ? "1" : "0"
        env["SIL_CONTROLLER_CONNECTED"] = controllers.isEmpty ? "0" : "1"
        env["SIL_CONTROLLERS"] = ControllerDiagnostics.summary(
            controllers: controllers,
            location: BluetoothControllerAccess.appLocation,
            inputMonitoringGranted: imGranted,
            accessibilityGranted: BluetoothControllerAccess.isAccessibilityGranted
        )
        let micPolicy = MicPermissionPolicy.parse((try? Settings.load())?["MIC_PERMISSION_POLICY"])
        env["SIL_MIC_CAPTURE"] = ControllerDiagnostics.silMicCaptureEnvValue(
            auth: MicrophoneAccess.state,
            policy: micPolicy
        )
        for (k, v) in extra { env[k] = v }
        return env
    }
    /// Scrubs the user's Mac home path and username from logs before display or
    /// clipboard copy (both Unix `/Users/<name>` and Wine `Z:\Users\<name>`).
    static func redact(_ text: String) -> String {
        let userHome = FileManager.default.homeDirectoryForCurrentUser.path
        let trimmedHome = userHome.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        var out = text
        if !userHome.isEmpty {
            out = out.replacingOccurrences(of: userHome, with: "~")
        }
        if !trimmedHome.isEmpty && trimmedHome != userHome {
            out = out.replacingOccurrences(of: trimmedHome, with: "~")
        }
        let keepUsers: Set<String> = ["shared", "public", "crossover", "runner", "<user>"]
        if let unixRe = try? NSRegularExpression(pattern: #"/Users/([^/\s:"']+)"#) {
            let matches = unixRe.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
            for m in matches {
                guard let r = Range(m.range(at: 1), in: out) else { continue }
                if !keepUsers.contains(out[r].lowercased()) {
                    out.replaceSubrange(r, with: "<user>")
                }
            }
        }
        if let winRe = try? NSRegularExpression(pattern: #"(?i)([A-Z]:\\{1,2}Users\\{1,2})([^\\/\s:"']+)"#) {
            let matches = winRe.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
            for m in matches {
                guard let r = Range(m.range(at: 2), in: out) else { continue }
                if !keepUsers.contains(out[r].lowercased()) {
                    out.replaceSubrange(r, with: "<user>")
                }
            }
        }
        return out
    }
    /// Non-identifying hardware & OS summary shown at the top of LogView for
    /// faster troubleshooting when users share logs.
    static func cpuBrand() -> String {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        guard size > 0 else { return "Apple silicon" }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0) == 0 else { return "Apple silicon" }
        return String(cString: buf)
    }
    static func freeDiskGB() -> Int? {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: home.deletingLastPathComponent().path),
              let free = attrs[.systemFreeSize] as? NSNumber else { return nil }
        return Int(free.uint64Value / 1_073_741_824)
    }
    static var engine: URL { home.appendingPathComponent("engine") }
    static var prefix: URL { home.appendingPathComponent("prefix") }
    static var steamPrefix: URL { home.appendingPathComponent("prefix-steam") }
    static var settings: URL { home.appendingPathComponent("settings.conf") }
    static var plutonium: URL {
        prefix.appendingPathComponent("drive_c/users/crossover/AppData/Local/Plutonium")
    }
    static func plutoniumModsFolder(for game: Game) -> URL? {
        guard let plutoID = game.plutoniumID else { return nil }
        return plutonium
            .appendingPathComponent("storage", isDirectory: true)
            .appendingPathComponent(plutoID, isDirectory: true)
            .appendingPathComponent("mods", isDirectory: true)
    }
    /// The Mac path a Windows path of the main prefix stands for. Folders whose
    /// names Windows cannot use (a trailing space, as in "CoD ") are given a
    /// drive letter by kit/tools/winpath.sh, so this follows dosdevices.
    static func macPath(ofWindowsPath windows: String) -> String? {
        let chars = Array(windows)
        guard chars.count >= 2, chars[1] == ":", chars[0].isLetter else { return nil }
        let drive = prefix.appendingPathComponent("dosdevices/\(chars[0].lowercased()):")
        let root: String
        if chars[0].lowercased() == "z" {
            root = "/"
        } else if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: drive.path) {
            root = target.hasPrefix("/")
                ? target
                : drive.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL.path
        } else {
            return nil
        }
        let rest = String(chars.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        let url = rest.isEmpty ? URL(fileURLWithPath: root) : URL(fileURLWithPath: root).appendingPathComponent(rest)
        return url.standardizedFileURL.path
    }
    /// The kit (scripts and engine payload): in the app bundle, or the one
    /// SIL_KIT points at while developing.
    static var kit: URL {
        if let dev = ProcessInfo.processInfo.environment["SIL_KIT"] { return URL(fileURLWithPath: dev) }
        return Bundle.main.resourceURL!.appendingPathComponent("kit")
    }
}

enum SettingsLoadError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case invalidUTF8

    var description: String {
        switch self {
        case .unreadable(let reason): return "could not read settings.conf (\(reason))"
        case .invalidUTF8: return "settings.conf contains non-UTF-8 bytes"
        }
    }
}

struct Settings: Equatable, Sendable {
    var values: [String: String] = [:]
    /// Set when an existing settings.conf on disk could not be read or decoded as UTF-8
    /// so a fallback in-memory Settings never overwrites unrelated disk settings.
    var preserveDiskOnSave = false

    static func preservesRawWhitespace(forKey key: String) -> Bool {
        key.hasSuffix("_DIR") || key.hasSuffix("_AUDIO_DEVICE") || key.hasSuffix("_AUDIO_DEVICE_NAME")
    }

    static func load(from url: URL = Paths.settings) throws -> Settings {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            let err = errno
            if err == ENOENT {
                return Settings()
            }
            throw SettingsLoadError.unreadable(String(cString: strerror(err)))
        }
        let mode = st.st_mode & S_IFMT
        guard mode == S_IFREG || mode == S_IFLNK else {
            throw SettingsLoadError.unreadable("not a regular file")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw SettingsLoadError.unreadable(error.localizedDescription)
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw SettingsLoadError.invalidUTF8
        }
        var s = Settings()
        for rawLine in text.unicodeScalars.split(separator: "\n") {
            var lineScalars = rawLine
            while lineScalars.last == "\r" {
                lineScalars = lineScalars.dropLast()
            }
            let line = Substring(lineScalars)
            // Only leading blanks go: a folder's name or CoreAudio UID can end in a space.
            let l = line.drop { $0 == " " || $0 == "\t" }
            guard !l.hasPrefix("#"), let eq = l.firstIndex(of: "=") else { continue }
            let key = l[..<eq].trimmingCharacters(in: .whitespaces)
            var value = String(l[l.index(after: eq)...])
            if !Self.preservesRawWhitespace(forKey: key) { value = value.trimmingCharacters(in: .whitespaces) }
            s.values[key] = value
        }
        return s
    }

    /// Reads a single UTF-8 key value line-by-line from raw disk bytes without
    /// modifying settings.conf, even if unrelated lines contain non-UTF-8 bytes.
    static func readUTF8Value(forKey targetKey: String, from url: URL = Paths.settings) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        var found: String? = nil
        var start = data.startIndex
        while start <= data.endIndex {
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            var lineEnd = end
            while lineEnd > start && data[data.index(before: lineEnd)] == 0x0D {
                lineEnd = data.index(before: lineEnd)
            }
            if lineEnd > start, let line = String(data: data[start..<lineEnd], encoding: .utf8) {
                let l = line.drop { $0 == " " || $0 == "\t" }
                if !l.hasPrefix("#"), let eq = l.firstIndex(of: "=") {
                    let key = l[..<eq].trimmingCharacters(in: .whitespaces)
                    if key == targetKey {
                        var value = String(l[l.index(after: eq)...])
                        if !Self.preservesRawWhitespace(forKey: key) { value = value.trimmingCharacters(in: .whitespaces) }
                        found = value
                    }
                }
            }
            if end == data.endIndex { break }
            start = data.index(after: end)
        }
        return found
    }

    func save(to url: URL = Paths.settings) {
        guard !preserveDiskOnSave else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let body = values.keys.sorted().map { key in
            let safe = values[key]!
                .replacingOccurrences(of: "\r", with: "")
                .replacingOccurrences(of: "\n", with: "")
            return "\(key)=\(safe)"
        }.joined(separator: "\n")
        try? ("# Siliconium settings (written by the app)\n" + body + "\n")
            .write(to: url, atomically: true, encoding: .utf8)
    }

    subscript(key: String) -> String? {
        get { values[key] }
        set { values[key] = (newValue?.isEmpty ?? true) ? nil : newValue }
    }
}

// MARK: - Isolated Log Store

/// Holds session logs in its own ObservableObject so streaming script output
/// only redraws LogView when open, never the sidebar or game views.
@MainActor
final class LogStore: ObservableObject {
    @Published var lines: [String] = []

    func append(_ line: String) {
        lines.append(line)
        if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
    }

    func append(contentsOf batch: [String]) {
        guard !batch.isEmpty else { return }
        lines.append(contentsOf: batch)
        if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
    }
}

// MARK: - Setup Note & Display Info

/// The floating note shown while Plutonium installs and asks to sign in.
@MainActor
final class SetupNoteModel: ObservableObject {
    @Published var step = "Starting…"
    @Published var hint = "Sign in when Plutonium opens. If you can’t see its window, click Plutonium in the Dock."
}

/// The main display as `displaymode info` describes it, and what a game
/// started now gets on it (see AppState.refreshDisplay).
struct DisplayInfo: Equatable {
    var width = 0, height = 0, pixelWidth = 0, pixelHeight = 0, hz = 0
    var kind = ""                       // 1x | hidpi | hidpi-scaled
    var gameWidth = 0, gameHeight = 0, gamePixelWidth = 0, gamePixelHeight = 0, gameHz = 0
    var plan = ""                       // 1x | kept | already | none
    var holds = true                    // DISPLAY_MODE is not 0
    var keepMode = "1"                  // KEEP_HIDPI: 0 (1x all) | 1 (Smart HiDPI) | 2 (keep all)
    var maxfps: Int?                    // MAXFPS set in Settings
    var name = ""

    init?(parsing text: String) {
        var d: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let kv = line.split(separator: "=", maxSplits: 1)
            if kv.count == 2 { d[String(kv[0])] = String(kv[1]) }
        }
        func int(_ k: String) -> Int { Int(d[k] ?? "") ?? 0 }
        width = int("desktop_width"); height = int("desktop_height")
        pixelWidth = int("desktop_pixel_width"); pixelHeight = int("desktop_pixel_height")
        hz = int("desktop_hz"); kind = d["desktop_kind"] ?? ""
        gameWidth = int("game_width"); gameHeight = int("game_height")
        gamePixelWidth = int("game_pixel_width"); gamePixelHeight = int("game_pixel_height")
        gameHz = int("game_hz"); plan = d["plan"] ?? ""
        guard width > 0, height > 0, gameHz > 0 else { return nil }
    }

    var signature: String { "\(width)x\(height)@\(pixelWidth)x\(pixelHeight)/\(hz)/\(plan)/\(gameHz)/\(holds)/\(keepMode)" }
    var isSmartHiDPI: Bool { holds && kind == "hidpi-scaled" && keepMode == "1" && plan == "1x" && gameHz <= hz }
    var runWidth: Int { holds ? gameWidth : width }
    var runHeight: Int { holds ? gameHeight : height }
    var runHz: Int { holds ? gameHz : hz }
    var runIs1x: Bool { holds ? (gamePixelWidth == gameWidth) : (kind == "1x") }
    var cap: Int { maxfps ?? runHz }
    var badgeModeText: String {
        if isSmartHiDPI { return " · Smart HiDPI" }
        return runIs1x ? " · 1x" : " · HiDPI"
    }

    var desktopText: String {
        switch kind {
        case "hidpi": return "\(width)×\(height) HiDPI (drawn at \(pixelWidth)×\(pixelHeight), the panel's own pixels), \(hz) Hz"
        case "hidpi-scaled": return "\(width)×\(height) HiDPI scaled (drawn at \(pixelWidth)×\(pixelHeight)), \(hz) Hz"
        default: return "\(width)×\(height) at 1x, \(hz) Hz"
        }
    }
    var gameText: String {
        if isSmartHiDPI {
            return "\(runWidth)×\(runHeight) at \(runHz) Hz · HiDPI or 1x by game"
        }
        return "\(runWidth)×\(runHeight) " + (runIs1x ? "at 1x" : "HiDPI") + ", \(runHz) Hz"
    }
    var whyText: String {
        if !holds { return "Display mode switching is off in Settings (DISPLAY_MODE=0): games use the desktop's mode as it is." }
        if isSmartHiDPI {
            return """
            Smart HiDPI keeps your desktop at \(hz) Hz for BO2, CoD 1 and UO on WineMetalGL or mtld3d, and CoD 2, CoD4, BO1, MW2 and MW3 on mtld3d.

            BO3, AW, IW, MWR, WWII, BO4, MW2R, MW 2019, Warzone (IW8-Mod), Cold War, Black Ops 6, BO7 (Kronos) and MW4 switch to 1x to avoid rendering at \(pixelWidth)×\(pixelHeight). DXVK games and World at War also use 1x. Your desktop mode returns when you quit.
            """
        }
        switch plan {
        case "kept":
            return kind == "hidpi-scaled"
                ? "Your scaled HiDPI mode is kept (KEEP_HIDPI=2). Games that render at \(pixelWidth)×\(pixelHeight) may run at a lower frame rate."
                : "Your HiDPI mode is kept: it already uses the panel's own pixels and no 1x mode of this size is faster, so there is no mode switch and the desktop stays sharp after Cmd-Tab."
        case "1x":
            if kind == "hidpi-scaled" {
                return "Your desktop is scaled: kept, macOS would draw every frame at \(pixelWidth)×\(pixelHeight) (up to half the FPS). While a game runs the display uses the 1x mode of the same size; your mode comes back when the game ends."
            }
            if kind == "1x" {
                return "A faster mode of the same size exists: while a game runs the display runs at \(gameHz) Hz; your \(hz) Hz comes back when the game ends."
            }
            if gameHz > hz {
                return "The 1x mode of this size runs at \(gameHz) Hz, faster than your HiDPI mode's \(hz) Hz: it is used while a game runs, and your mode comes back when the game ends."
            }
            return "HiDPI is not kept (KEEP_HIDPI=0): while a game runs the display uses the 1x mode of the same size; your mode comes back when the game ends."
        case "already":
            return "Your desktop already runs at 1x at its best refresh rate: nothing changes."
        default:
            return "There is no 1x mode of this size: games run in your desktop's mode."
        }
    }
}
