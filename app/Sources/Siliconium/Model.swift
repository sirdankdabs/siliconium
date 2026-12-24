import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Cached Status Snapshot (computed off main thread)

/// Immutable filesystem/config status snapshot computed off the main thread so
/// SwiftUI sidebar/detail renders do zero FileManager or JSON disk I/O.
struct StatusSnapshot: Equatable, Sendable {
    var engineInstalled = false
    var engineInfo: [String: String] = [:]
    var prefixReady = false
    var steamPrefixReady = false
    var plutoniumInstalled = false
    var plutoniumSignedIn = false
    var plutoniumRevision: Int? = nil
    var plutoniumPaths: [String: String] = [:]
    var crossOverVersion: String? = nil
    var rosettaInstalled = false
    var steamAppInstalled = false
    var kitVersion: String? = nil
    var folders: [Game: URL] = [:]
    var folderProblems: [Game: String] = [:]
    var boiiiInstalled = false
    var hmwInstalled = false
    var iw8HasDriver = false
    var iw8BuildInfo: IW8BuildInfo = .missing
    var iw8DiscordDLL: IW8DiscordDLLState = .absent
    var iw8IsVerdansk: Bool { iw8BuildInfo.isVerdansk }
    var iw8IsV138: Bool { iw8BuildInfo.isV138 }
    var iw8NativeKit = false
    var iw8CrossArchKit = false
    var coldWarCrossArchKit = false
    var bo6CrossArchKit: Bool { coldWarCrossArchKit }
    var ownFolders: [String: URL] = [:]

    mutating func updateIW8Folder(_ folder: URL) {
        let installation = IW8Folder(folder, bundledClient: Paths.kit.appendingPathComponent("payload/iw8mod/version.dll"))
        iw8HasDriver = installation.hasDriver
        iw8BuildInfo = installation.buildInfo
        iw8DiscordDLL = installation.discordDLLState
        // Keep the folder selected so the user can recheck it after fixing a client or manifest problem.
        folderProblems[.iw8mod] = installation.blockingProblem
    }

    var iw8VersionInfo: String {
        if iw8IsV138 { return IW8Preferences.v138 }
        return iw8IsVerdansk ? IW8Preferences.verdansk : IW8Preferences.versions
    }

    /// Instant lightweight seed for Frame 1 (no recursive directory scans).
    nonisolated static func computeFast(settings: Settings) -> StatusSnapshot {
        let fm = FileManager.default
        var snap = StatusSnapshot()
        snap.engineInstalled = fm.fileExists(atPath: Paths.engine.appendingPathComponent("siliconium.version").path)
        snap.prefixReady = fm.fileExists(atPath: Paths.prefix.appendingPathComponent("system.reg").path)
        snap.steamPrefixReady = fm.fileExists(atPath: Paths.steamPrefix.appendingPathComponent("system.reg").path)
        snap.rosettaInstalled = fm.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime")
        snap.steamAppInstalled = fm.fileExists(atPath: "/Applications/Steam.app")
        snap.kitVersion = (try? String(contentsOf: Paths.kit.appendingPathComponent("VERSION"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let t = try? String(contentsOf: Paths.engine.appendingPathComponent("siliconium.version"), encoding: .utf8) {
            for l in t.split(separator: "\n") {
                let p = l.split(separator: "=", maxSplits: 1)
                if p.count == 2 { snap.engineInfo[String(p[0])] = String(p[1]) }
            }
        }
        let p = Paths.plutonium
        if fm.fileExists(atPath: p.appendingPathComponent("bin/plutonium-launcher-win32.exe").path),
           fm.fileExists(atPath: p.appendingPathComponent("bin/plutonium-bootstrapper-win32.exe").path) {
            snap.plutoniumInstalled = true
            if let infoData = try? Data(contentsOf: p.appendingPathComponent("info.json")),
               let infoJson = try? JSONSerialization.jsonObject(with: infoData) as? [String: Any],
               let rev = infoJson["revision"] as? Int, rev > 0 {
                snap.plutoniumRevision = rev
            }
            if let data = try? Data(contentsOf: p.appendingPathComponent("config.json")),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let token = json["token"] as? String,
                   !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    snap.plutoniumSignedIn = true
                }
                for id in ["t4", "t5", "t6", "iw5"] {
                    if let win = json["\(id)Path"] as? String, let mac = Paths.macPath(ofWindowsPath: win) {
                        snap.plutoniumPaths[id] = mac
                    }
                }
            }
        }
        let plist = URL(fileURLWithPath: "/Applications/CrossOver.app/Contents/Info.plist")
        if let d = NSDictionary(contentsOf: plist) {
            snap.crossOverVersion = d["CFBundleShortVersionString"] as? String
        }
        // Check the same payloads as both IW8 launchers. A framework alone
        // cannot run DirectX 12, and the BO7 shell status arrives asynchronously.
        let gptk = Paths.home.appendingPathComponent("cache/gptk4")
        func has(_ path: String, in root: URL = gptk, directory: Bool = false) -> Bool {
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDir) && isDir.boolValue == directory
        }
        let shared = (has("D3DMetal.framework/Versions/A/D3DMetal") || has("D3DMetal.framework/D3DMetal"))
            && has("external/libd3dshared.dylib")
        snap.iw8NativeKit = shared && has("wine/x86_64-windows/d3d12.dll")
            && has("payload/bo7/native-wine/x86_64-unix/ntdll.so", in: Paths.kit)
        snap.iw8CrossArchKit = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && shared
            && has("CrossArchitecture.framework", directory: true)
            && has("wine/aarch64-unix/libcrossarchitecture.so")
            && has("wine/aarch64-windows/libcrossarchitecture.dll")
            && has("wine/aarch64-windows/d3d12.dll")
            && has("payload/bo7/crossarch-overlay.tar.xz", in: Paths.kit)
        // A partial import can leave the framework directory without its binary.
        // Keep Cold War's additional checks local to its own launch paths.
        snap.coldWarCrossArchKit = snap.iw8CrossArchKit
            && (has("CrossArchitecture.framework/CrossArchitecture")
                || has("CrossArchitecture.framework/Versions/A/CrossArchitecture"))
            && has("wine/aarch64-windows/dxgi.dll")
            && has("wine/aarch64-windows/d3d12core.dll")
        for game in Game.allCases {
            guard let key = game.folderKey, let path = settings[key], !path.isEmpty else { continue }
            let url = URL(fileURLWithPath: path)
            let marker = game == .iw7mod ? "iw7_ship.exe" : game == .horizonmw ? "h1_mp64_ship.exe" : game == .iw8mod ? "ModernWarfare.exe" : "zone"
            if game == .iw8mod ? IW8Folder.hasFile(in: url, named: [marker]) : fm.fileExists(atPath: url.appendingPathComponent(marker).path) {
                snap.folders[game] = url
            }
        }
        if let f = snap.folders[.boiii] {
            snap.boiiiInstalled = fm.fileExists(atPath: f.appendingPathComponent("boiii.exe").path)
        }
        if let f = snap.folders[.horizonmw] {
            snap.hmwInstalled = fm.fileExists(atPath: f.appendingPathComponent("hmw-mod.exe").path)
        }
        if let f = snap.folders[.iw8mod] {
            snap.updateIW8Folder(f)
        }
        for title in OwnGameTitle.catalog {
            let path = [title.folderKey, title.legacyFolderKey]
                .compactMap { $0 }.compactMap { settings[$0] }.first { !$0.isEmpty }
            if let path {
                let url = URL(fileURLWithPath: path)
                if fm.fileExists(atPath: url.path) {
                    snap.ownFolders[title.id] = url
                }
            }
        }
        return snap
    }

    /// Complete validation snapshot (including zone/ and IW5 checks), run off-main-thread.
    nonisolated static func computeFull(settings: Settings) -> StatusSnapshot {
        var snap = computeFast(settings: settings)
        for (game, url) in snap.folders {
            if Task.isCancelled { return snap }
            if let problem = AppState.checkGameFolderProblem(game, url) {
                snap.folderProblems[game] = problem
            }
        }
        var validOwn: [String: URL] = [:]
        for title in OwnGameTitle.catalog {
            if Task.isCancelled { return snap }
            guard let url = snap.ownFolders[title.id] else { continue }
            if AppState.checkOwnFolderProblem(title, url) == nil {
                validOwn[title.id] = url
            }
        }
        snap.ownFolders = validOwn
        return snap
    }
}

// MARK: - App state

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var settings: Settings
    @Published private(set) var snapshot: StatusSnapshot
    let logStore = LogStore()
    @Published var progress: String?          // a running setup step
    @Published private(set) var runningColdWar = false
    @Published private(set) var runningBO6 = false
    @Published private(set) var runningMW4 = false
    @Published private(set) var openingSteam = false
    @Published private(set) var openingSteamConsole = false
    @Published private(set) var loggingOutSteam = false
    @Published private(set) var steamActionCount = 0
    @Published private(set) var steamLibraryRefreshFailed = false
    @Published var running: Game? {            // a game started from here
        didSet {
            if running == nil {
                clearDiscordActivity()
            }
        }
    }
    @Published var error: String? {
        didSet {
            // Show log dismisses the alert before opening the sheet. Keep its
            // path on dismissal, but never reuse it for a different error.
            if let error { errorLog = ProcessOutput.errorLog(in: error) }
        }
    }
    @Published var errorLog: String?          // a file under Paths.home the last error named
    @Published var whatsNew: String?          // this version's release notes, once after an update
    @Published var availableAppUpdate: Release?  // newer GitHub release waiting for user confirmation
    @Published var showAppUpdateSheet = false    // shows release notes + Install & Relaunch confirmation
    @Published var dismissedAppUpdateVersion: String? // hides the top-right pill for this session
    @Published var isInstallingAppUpdate = false
    @Published var bo3Latest: String?
    @Published var bo3: [String: String] = [:]   // bo3.sh status: game, state, installed
    @Published var zd: [String: String] = [:]    // zombies-declassified.sh status: installed, latest
    @Published var bw: [Game: [String: String]] = [:] // bot-warfare.sh status per game (.cod4x, .iw4)
    @Published var settingsGame: Game?           // the settings panel shown over the window
    @Published var steamSettingsTarget: SteamSettingsTarget?  // per-game settings panel for Steam / Offline titles
    @Published var x87Latest: String?
    @Published var refreshToken = 0           // bumped to re-read statuses
    @Published var toast: String?             // brief confirmation banner (copied link, created shortcut)
    /// The Bluetooth/Input Monitoring explanation was shown in this run.
    var didOfferBluetoothAccess = false
    @Published var inputHelpTitle: String?
    @Published var showControllerHelpSheet = false
    @Published var showPermissionsSheet = false
    @Published var awaitingInputMonitoringRelaunch = false
    var didRequestBluetoothAccess = false
    var didRelaunchForBluetooth = false
    var didContinueWithoutBluetoothAccess = false
    var inputMonitoringTask: Task<Void, Never>?
    /// Direct launch via `siliconium://` URL or `--play` CLI arguments.
    let appLaunchDate = Date()
    var userSawMainWindow = false
    var openMainWindowAction: (() -> Void)?
    private(set) var isDirectLaunchSession = false

    var isWithinColdStartupWindow: Bool {
        !userSawMainWindow && Date().timeIntervalSince(appLaunchDate) < 5.0
    }
    private var directLaunchAutoClose = false
    private var pendingExternalCommand: LaunchCommand?
    private var lastExternalURL: (url: URL, at: Date)?
    private var directLaunchHUD: NSPanel?
    private var directLaunchHUDModel: DirectLaunchHUDModel?
    private var toastTask: Task<Void, Never>?

    private var checkedForAppUpdateOnLaunch = false
    private var checkingForAppUpdate = false
    private var snapshotTask: Task<Void, Never>?
    private var task: Process?
    // The Steam and local-file launchers use a generic game ID. Preparation
    // also runs a game but has no running tile. Track the actual child.
    private var bo2Session: Process?
    var bo2SessionActive: Bool { running == .bo2 || bo2Session?.isRunning == true }
    private var gameWindowTask: Task<Void, Never>?
    private var bo3MacPresenceTask: Task<Void, Never>?
    private var setupNote: NSPanel?
    private var setupNoteModel: SetupNoteModel?

    init() {
        let loaded: Settings
        do {
            loaded = try Settings.load()
        } catch {
            var fallback = Settings()
            fallback.preserveDiskOnSave = true
            loaded = fallback
        }
        self.settings = loaded
        self.snapshot = StatusSnapshot.computeFast(settings: loaded)
        DiscordPresence.shared.setEnabled(loaded["DISCORD_PRESENCE"] != "0")
        // A game left running from an earlier session of the app
        if Self.engineRunning {
            let bo6Active = Self.bo6Running
            let mw4Active = !bo6Active && Self.mw4Running
            let cwActive = !bo6Active && !mw4Active && Self.coldWarRunning
            runningBO6 = bo6Active
            runningMW4 = mw4Active
            running = (bo6Active || mw4Active) ? .ownFiles
                : (cwActive ? (loaded["LAST_GAME"].flatMap(Game.init(rawValue:)) ?? .t9mod)
                            : (loaded["LAST_GAME"].flatMap(Game.init(rawValue:)) ?? .bo1))
            runningColdWar = cwActive || (!bo6Active && !mw4Active && running == .t9mod)
            if bo6Active {
                beginDiscordActivity(forID: "bo6")
            } else if mw4Active {
                beginDiscordActivity(forID: "mw4")
            } else if runningColdWar {
                beginDiscordActivity(forID: "coldwar")
            } else if let active = running, let name = DiscordPresence.gameName(forID: active.rawValue) {
                beginDiscordActivity(title: name)
            }
            watchUntilStopped()
        } else {
            Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
            prewarmWine(delay: .seconds(1))
        }
        refreshStatusSnapshot()
        refreshBO7Status()
    }

    /// Reloads settings.conf from disk, preserving the last known valid Settings
    /// in memory if the file cannot be read or decoded as UTF-8 (M15).
    @discardableResult
    private func reloadSettingsFromDisk() -> Bool {
        do {
            self.settings = try Settings.load()
            return true
        } catch {
            self.settings.preserveDiskOnSave = true
            self.logStore.append("Settings reload skipped (preserving last known valid settings): \(error)")
            return false
        }
    }

    /// Recomputes filesystem/Plutonium/folder validation off the main thread.
    func refreshStatusSnapshot() {
        let currentSettings = settings
        snapshotTask?.cancel()
        snapshotTask = Task.detached(priority: .userInitiated) {
            let computed = StatusSnapshot.computeFull(settings: currentSettings)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                if self.snapshot != computed {
                    self.snapshot = computed
                }
            }
        }
    }

    /// Quietly boots Wine's background server while the player browses Siliconium
    /// so clicking Play skips ~4 s of cold Wine startup (prewarms `prefix-steam`
    /// when the last-played game used `prefix-steam`, otherwise `prefix`).
    func prewarmWine(delay: Duration = .zero) {
        let lastGame = settings["LAST_GAME"] ?? ""
        let useSteamPrefix = (lastGame == "ownFiles" || lastGame == "cod4x" || lastGame == "iw7mod" || lastGame == "horizonmw") && snapshot.steamPrefixReady
        guard engineInstalled, (useSteamPrefix ? snapshot.steamPrefixReady : prefixReady) else { return }
        Task.detached(priority: .utility) {
            if delay > .zero { try? await Task.sleep(for: delay) }
            let busy = await MainActor.run {
                AppState.shared.running != nil || AppState.shared.progress != nil || AppState.shared.isDirectLaunchSession
            }
            guard !busy, !Self.engineRunning else { return }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [Paths.kit.appendingPathComponent("launch.sh").path, "prewarm"] + (useSteamPrefix ? ["steam"] : [])
            p.environment = Paths.processEnvironment()
            p.standardInput = FileHandle.nullDevice
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return }
            p.waitUntilExit()
        }
    }

    /// A game's display mode hold (kit/tools/displaymode) that was killed
    /// before it could put the desktop's mode back: put it back now, unless the
    /// player chose another mode since. A hold that is still on is left alone.
    nonisolated static func restoreDisplayMode(then done: (@MainActor @Sendable () -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async {
            defer { if let done { Task { @MainActor in done() } } }
            let fm = FileManager.default
            let tool = Paths.kit.appendingPathComponent("tools/displaymode")
            guard fm.isExecutableFile(atPath: tool.path) else { return }
            let log = Paths.home.appendingPathComponent("logs/displaymode.log")
            try? fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: log.path) { fm.createFile(atPath: log.path, contents: nil) }
            let p = Process()
            p.executableURL = tool
            p.arguments = ["restore"]
            p.environment = Paths.processEnvironment()
            if let h = try? FileHandle(forWritingTo: log) {
                h.seekToEndOfFile()
                p.standardOutput = h
                p.standardError = h
            }
            guard (try? p.run()) != nil else { return }
            p.waitUntilExit()
        }
    }

    @Published var display: DisplayInfo?
    @Published var showDisplayInfo = false
    @Published var showWelcome = false
    private var openedExternally = false

    func refreshDisplay() {
        guard running == nil else { return }
        let s = settings
        let keep: String = {
            switch s["KEEP_HIDPI"] { case "0": return "0"; case "2": return "2"; default: return "1" }
        }()
        let holds = s["DISPLAY_MODE"] != "0"
        let maxfps = s["MAXFPS"]
        DispatchQueue.global(qos: .utility).async {
            let tool = Paths.kit.appendingPathComponent("tools/displaymode")
            guard FileManager.default.isExecutableFile(atPath: tool.path), !AppState.engineRunning else { return }
            let p = Process()
            p.executableURL = tool
            p.arguments = ["info"]
            p.environment = Paths.processEnvironment(merging: ["SIL_KEEP_UNSCALED": keep])
            let text = ProcessOutput.capture(p)
            guard !text.isEmpty, p.terminationStatus == 0, var info = DisplayInfo(parsing: text) else { return }
            info.holds = holds
            info.keepMode = keep
            info.maxfps = Int(maxfps ?? "")
            Task { @MainActor in
                info.name = NSScreen.main?.localizedName ?? ""
                let shared = AppState.shared
                guard shared.running == nil else { return }
                shared.display = info
                if !Paths.isCustomHome {
                    let defaults = UserDefaults.standard
                    let previous = defaults.string(forKey: "lastDisplaySeen")
                    if previous != info.signature {
                        defaults.set(info.signature, forKey: "lastDisplaySeen")
                        // The welcome sheet already summarizes the initial display.
                        if previous != nil && !shared.showWelcome && !shared.isDirectLaunchSession {
                            shared.showDisplayInfo = true
                        }
                    }
                }
            }
        }
    }

    // MARK: Cached Status Accessors (O(1), zero main-thread disk I/O)

    var engineInstalled: Bool { snapshot.engineInstalled }
    var engineInfo: [String: String] { snapshot.engineInfo }
    var prefixReady: Bool { snapshot.prefixReady }
    var plutoniumInstalled: Bool { snapshot.plutoniumInstalled }
    var plutoniumSignedIn: Bool { snapshot.plutoniumSignedIn }
    var plutoniumRevision: Int? { snapshot.plutoniumRevision }
    func plutoniumLinked(_ game: Game) -> Bool {
        guard let id = game.plutoniumID, let folder = folder(for: game) else { return false }
        return snapshot.plutoniumPaths[id] == folder.standardizedFileURL.path
    }
    var crossOverVersion: String? { snapshot.crossOverVersion }
    var rosettaInstalled: Bool { snapshot.rosettaInstalled }
    func folder(for game: Game) -> URL? { snapshot.folders[game] }

    /// Checks that the selected folder really is the requested game, not just
    /// any folder with a zone/ directory. Safe to run on any thread.
    nonisolated static func checkGameFolderProblem(_ game: Game, _ url: URL) -> String? {
        let fm = FileManager.default
        func has(_ path: String) -> Bool { fm.fileExists(atPath: url.appendingPathComponent(path).path) }
        if game == .iw7mod {
            guard has("iw7_ship.exe"), has("common.ff"), has("main") else {
                return "That is not a Windows Infinite Warfare folder: choose the one with iw7_ship.exe, common.ff and main/."
            }
            return nil
        }
        if game == .horizonmw {
            guard has("h1_mp64_ship.exe"), (has("main") || has("zone")) else {
                return "That is not a Windows Modern Warfare Remastered Multiplayer folder: choose the one with h1_mp64_ship.exe."
            }
            return nil
        }
        if game == .iw8mod {
            guard IW8Folder.hasFile(in: url, named: ["ModernWarfare.exe"]) else {
                return "That is not a Windows Modern Warfare (2019) folder: choose the one with ModernWarfare.exe."
            }
            return nil
        }
        let zone = url.appendingPathComponent("zone")
        guard fm.fileExists(atPath: zone.path) else {
            return "That folder has no zone folder: choose the \(game.title) game folder."
        }
        func anyFile(_ test: (String) -> Bool) -> Bool {
            guard let e = fm.enumerator(at: zone, includingPropertiesForKeys: [.isRegularFileKey]) else { return false }
            var seen = 0
            while let u = e.nextObject() as? URL {
                seen += 1
                if seen > 50_000 { break }
                if test(u.lastPathComponent.lowercased()) { return true }
            }
            return false
        }
        switch game {
        case .waw:
            guard has("binkw32.dll") else {
                return "That is not a World at War folder: binkw32.dll is missing."
            }
            guard anyFile({ $0.hasPrefix("nazi_zombie_") && $0.hasSuffix(".ff") }) else {
                return "That folder has zone/, but no World at War Zombies maps (nazi_zombie_*.ff): choose the World at War game folder."
            }
        case .bo1:
            guard has("binkw32.dll") else {
                return "That is not a Black Ops folder: binkw32.dll is missing."
            }
            guard anyFile({ $0.hasPrefix("zombie_") && !$0.hasPrefix("nazi_zombie_") && $0.hasSuffix(".ff") }) else {
                return "That folder has zone/, but no Black Ops Zombies maps (zombie_*.ff): choose the Black Ops game folder."
            }
        case .bo2:
            guard has("binkw32.dll") else {
                return "That is not a Black Ops II folder: binkw32.dll is missing."
            }
            guard anyFile({ $0 == "mp_hijacked.ff" }) || anyFile({ $0.hasPrefix("zm_") && $0.hasSuffix(".ff") }) else {
                return "That folder has zone/, but no Black Ops II maps (mp_hijacked.ff or zm_*.ff): choose the Black Ops II game folder."
            }
        case .iw5:
            return checkIW5Problem(url)
        case .iw4:
            guard has("main") else {
                return "Choose the Modern Warfare 2 folder with main/ and zone/."
            }
        case .boiii:
            guard has("BlackOps3.exe") else {
                return "That is not a Windows Black Ops III folder: BlackOps3.exe is missing."
            }
        case .cod4x:
            guard has("iw3mp.exe"), has("main"), has("zone") else {
                return "That is not a Windows Call of Duty 4 folder: choose the one with iw3mp.exe, main/ and zone/."
            }
        case .plutonium, .iw7mod, .horizonmw, .iw8mod, .ownFiles, .bo3, .steam, .battlenet, .t9mod, .alterware:
            return nil
        }
        return nil
    }

    func gameFolderProblem(_ game: Game, _ url: URL) -> String? {
        Self.checkGameFolderProblem(game, url)
    }

    nonisolated static func isValidPE32(_ url: URL, minSize: UInt64 = 1024) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        let fileSize = UInt64(max(0, st.st_size))
        guard fileSize >= minSize else { return false }
        if fileSize >= 4096 && st.st_blocks == 0 { return false }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let dos = try? fh.read(upToCount: 64), dos.count == 64 else { return false }
        guard dos[0] == 0x4D && dos[1] == 0x5A else { return false } // "MZ"
        let eLfanew = UInt32(dos[60])
            | (UInt32(dos[61]) << 8)
            | (UInt32(dos[62]) << 16)
            | (UInt32(dos[63]) << 24)
        guard eLfanew >= 0x40, UInt64(eLfanew) + 24 <= fileSize else { return false }
        guard (try? fh.seek(toOffset: UInt64(eLfanew))) != nil,
              let pe = try? fh.read(upToCount: 24), pe.count == 24 else { return false }
        guard pe[0] == 0x50 && pe[1] == 0x45 && pe[2] == 0x00 && pe[3] == 0x00 else { return false } // "PE\0\0"
        let machine = UInt16(pe[4]) | (UInt16(pe[5]) << 8)
        let numSections = UInt16(pe[6]) | (UInt16(pe[7]) << 8)
        let optSize = UInt16(pe[20]) | (UInt16(pe[21]) << 8)
        // Require valid 32-bit x86 PE32 header with >= 1 section and standard PE32 optional header (>= 96 bytes).
        guard machine == 0x014C, numSections >= 1, numSections <= 96, optSize >= 96 else {
            return false
        }
        let optOffset = UInt64(eLfanew) + 24
        let sectionTableOffset = optOffset + UInt64(optSize)
        let sectionTableBytes = UInt64(numSections) * 40
        let sectionTableEnd = sectionTableOffset + sectionTableBytes
        guard sectionTableEnd <= fileSize else { return false }
        guard let optData = try? fh.read(upToCount: Int(optSize)), optData.count == Int(optSize) else {
            return false
        }
        let optBytes = Array(optData)
        let optMagic = UInt16(optBytes[0]) | (UInt16(optBytes[1]) << 8)
        guard optMagic == 0x010B else { return false }
        let sizeOfImage = UInt32(optBytes[56])
            | (UInt32(optBytes[57]) << 8)
            | (UInt32(optBytes[58]) << 16)
            | (UInt32(optBytes[59]) << 24)
        let sizeOfHeaders = UInt32(optBytes[60])
            | (UInt32(optBytes[61]) << 8)
            | (UInt32(optBytes[62]) << 16)
            | (UInt32(optBytes[63]) << 24)
        guard UInt64(sizeOfHeaders) >= sectionTableEnd,
              UInt64(sizeOfHeaders) <= fileSize,
              UInt64(sizeOfImage) >= UInt64(sizeOfHeaders) else {
            return false
        }
        guard let secData = try? fh.read(upToCount: Int(sectionTableBytes)),
              secData.count == Int(sectionTableBytes) else { return false }
        let sBytes = Array(secData)
        var hasRawData = false
        for idx in 0..<Int(numSections) {
            let base = idx * 40
            let virtSize = UInt32(sBytes[base + 8])
                | (UInt32(sBytes[base + 9]) << 8)
                | (UInt32(sBytes[base + 10]) << 16)
                | (UInt32(sBytes[base + 11]) << 24)
            let rawSize = UInt32(sBytes[base + 16])
                | (UInt32(sBytes[base + 17]) << 8)
                | (UInt32(sBytes[base + 18]) << 16)
                | (UInt32(sBytes[base + 19]) << 24)
            let rawPtr = UInt32(sBytes[base + 20])
                | (UInt32(sBytes[base + 21]) << 8)
                | (UInt32(sBytes[base + 22]) << 16)
                | (UInt32(sBytes[base + 23]) << 24)
            // Reject empty/zeroed section headers (M14-A).
            guard virtSize > 0 || rawSize > 0 else { return false }
            if rawSize > 0 {
                guard UInt64(rawPtr) >= UInt64(sizeOfHeaders),
                      UInt64(rawPtr) + UInt64(rawSize) <= fileSize else {
                    return false
                }
                hasRawData = true
            }
        }
        return hasRawData
    }

    nonisolated static func isValidIWDArchive(_ url: URL, allowEmpty: Bool = false) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        let fileSize = UInt64(max(0, st.st_size))
        guard fileSize >= 22 else { return false }
        if fileSize >= 4096 && st.st_blocks == 0 { return false }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        // Official MW3 ships valid 22-byte empty ZIP patch placeholders (e.g. iw_24.iwd,
        // localized_english_iw04/06/08/10.iwd): exact PK\x05\x06 EOCD + 18 zero bytes.
        if fileSize == 22 {
            guard allowEmpty, st.st_blocks > 0,
                  let emptyEOCD = try? fh.read(upToCount: 22),
                  emptyEOCD.count == 22 else { return false }
            let expected = Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18))
            return emptyEOCD == expected
        }
        guard let head = try? fh.read(upToCount: 4), head.count == 4 else { return false }
        guard head[0] == 0x50 && head[1] == 0x4B && head[2] == 0x03 && head[3] == 0x04 else { return false }
        // Validate EOCD record and Central Directory entries (PK\x01\x02), not just EOCD magic bytes.
        let tailLen: UInt64 = min(fileSize, 65_557)
        let tailStart = fileSize - tailLen
        guard (try? fh.seek(toOffset: tailStart)) != nil,
              let tail = try? fh.read(upToCount: Int(tailLen)), tail.count >= 22 else { return false }
        let bytes = Array(tail)
        func u16(_ arr: [UInt8], _ off: Int) -> UInt16 {
            UInt16(arr[off]) | (UInt16(arr[off + 1]) << 8)
        }
        func u32(_ arr: [UInt8], _ off: Int) -> UInt32 {
            UInt32(arr[off])
                | (UInt32(arr[off + 1]) << 8)
                | (UInt32(arr[off + 2]) << 16)
                | (UInt32(arr[off + 3]) << 24)
        }
        for i in stride(from: bytes.count - 22, through: 0, by: -1) {
            guard bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 else {
                continue
            }
            let commentLen = Int(u16(bytes, i + 20))
            guard i + 22 + commentLen == bytes.count else { continue }
            let diskNum = u16(bytes, i + 4)
            let cdStartDisk = u16(bytes, i + 6)
            let diskEntries = u16(bytes, i + 8)
            let totalEntries = u16(bytes, i + 10)
            let cdSize = UInt64(u32(bytes, i + 12))
            let cdOffset = UInt64(u32(bytes, i + 16))
            let eocdOffset = tailStart + UInt64(i)
            guard diskNum == 0, cdStartDisk == 0, totalEntries >= 1, diskEntries == totalEntries else {
                continue
            }
            guard cdSize >= 46, cdOffset >= 30, cdOffset + cdSize == eocdOffset else { continue }
            guard (try? fh.seek(toOffset: cdOffset)) != nil else { continue }
            // Stream all Central Directory records in bounded chunks regardless of CD size (M14-A).
            var remaining = cdSize
            var buf: [UInt8] = []
            var pos = 0
            func refill() -> Bool {
                guard remaining > 0 else { return false }
                if pos > 0 {
                    buf.removeFirst(pos)
                    pos = 0
                }
                let toRead = Int(min(remaining, 256 * 1024))
                guard let chunk = try? fh.read(upToCount: toRead), !chunk.isEmpty else { return false }
                let got = UInt64(chunk.count)
                guard got <= remaining else { return false }
                remaining -= got
                buf.append(contentsOf: chunk)
                return true
            }
            func ensure(_ needed: Int) -> Bool {
                while buf.count - pos < needed {
                    if !refill() { return false }
                }
                return true
            }
            var cdConsumed: UInt64 = 0
            var parsedEntries = 0
            var allValid = true
            while parsedEntries < Int(totalEntries) {
                guard ensure(46),
                      buf[pos] == 0x50, buf[pos + 1] == 0x4B, buf[pos + 2] == 0x01, buf[pos + 3] == 0x02 else {
                    allValid = false
                    break
                }
                let nameLen = Int(u16(buf, pos + 28))
                let extraLen = Int(u16(buf, pos + 30))
                let entryCommentLen = Int(u16(buf, pos + 32))
                let localHdrOffset = UInt64(u32(buf, pos + 42))
                let varLen = nameLen + extraLen + entryCommentLen
                let recLen = UInt64(46 + varLen)
                guard cdConsumed + recLen <= cdSize, localHdrOffset + 30 <= cdOffset else {
                    allValid = false
                    break
                }
                pos += 46
                var toSkip = varLen
                while toSkip > 0 {
                    let avail = buf.count - pos
                    if avail >= toSkip {
                        pos += toSkip
                        toSkip = 0
                    } else {
                        toSkip -= avail
                        pos = buf.count
                        if !refill() {
                            allValid = false
                            break
                        }
                    }
                }
                if !allValid { break }
                cdConsumed += recLen
                parsedEntries += 1
            }
            if allValid && parsedEntries == Int(totalEntries) && cdConsumed == cdSize && remaining == 0 && pos == buf.count {
                return true
            }
        }
        return false
    }

    nonisolated static func isValidFastFile(_ url: URL, minSize: UInt64 = 4096) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return false }
        let fileSize = UInt64(max(0, st.st_size))
        guard fileSize >= minSize, st.st_blocks > 0 else { return false }
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 8), head.count == 8 else { return false }
        return head == Data("IWffu100".utf8) || head == Data("IWff0100".utf8)
    }

    nonisolated static func checkIW5Problem(_ f: URL) -> String? {
        let fm = FileManager.default
        func has(_ p: String) -> Bool { fm.fileExists(atPath: f.appendingPathComponent(p).path) }
        if has("bink2w64.dll") || has("steam_api64.dll") || has("iw5mp_server.exe") {
            return "It is Steam's 64-bit Modern Warfare 3 (the September 2026 update). Plutonium's IW5 client only runs the 32-bit game."
        }
        if !has("main") || !has("zone") {
            return "It has no main/ and zone/ folders: pick the Modern Warfare 3 game folder."
        }
        let mss = f.appendingPathComponent("mss32.dll")
        if !fm.fileExists(atPath: mss.path) {
            return "It has no mss32.dll: the 32-bit game files are missing (Plutonium needs the 32-bit Modern Warfare 3, not the 64-bit update)."
        }
        if !isValidPE32(mss) {
            return "mss32.dll is not a valid 32-bit Windows PE32 library (it may be 64-bit or incomplete). Use Download / Repair Game Files."
        }
        let bink = f.appendingPathComponent("binkw32.dll")
        if !fm.fileExists(atPath: bink.path) || !isValidPE32(bink) {
            return "binkw32.dll is missing or not a valid 32-bit Windows PE32 library. Use Download / Repair Game Files."
        }
        let loc = f.appendingPathComponent("localization.txt")
        if let locData = try? Data(contentsOf: loc),
           let locStr = String(data: locData.prefix(256), encoding: .utf8),
           locStr.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 {
            // valid
        } else {
            return "localization.txt is missing or empty. Use Download / Repair Game Files."
        }
        let mainURL = f.appendingPathComponent("main")
        let mainFiles = (try? fm.contentsOfDirectory(atPath: mainURL.path)) ?? []
        let iwArchives = mainFiles.filter { name in
            let low = name.lowercased()
            return low.hasPrefix("iw_") && low.hasSuffix(".iwd")
        }
        let iwURLs = iwArchives.map { mainURL.appendingPathComponent($0) }
        if iwURLs.isEmpty
            || iwURLs.contains(where: { !isValidIWDArchive($0, allowEmpty: true) })
            || !iwURLs.contains(where: { isValidIWDArchive($0, allowEmpty: false) }) {
            return "Its main folder has missing or corrupted iw_*.iwd archives. Use Download / Repair Game Files."
        }
        let localizedArchives = mainFiles.filter { name in
            let low = name.lowercased()
            return low.hasPrefix("localized_") && low.hasSuffix(".iwd")
        }
        let localizedURLs = localizedArchives.map { mainURL.appendingPathComponent($0) }
        if localizedURLs.isEmpty
            || localizedURLs.contains(where: { !isValidIWDArchive($0, allowEmpty: true) })
            || !localizedURLs.contains(where: { isValidIWDArchive($0, allowEmpty: false) }) {
            return "Its main folder has missing or corrupted localized language archives (localized_*_iw*.iwd). Use Download / Repair Game Files."
        }
        let zone = f.appendingPathComponent("zone")
        guard let e = fm.enumerator(at: zone, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return "That folder has no readable zone folder: pick the Modern Warfare 3 game folder."
        }
        var seen = 0
        var survivalCount = 0
        while let u = e.nextObject() as? URL {
            seen += 1
            if seen > 50_000 { break }
            let n = u.lastPathComponent.lowercased()
            if n.hasPrefix("so_survival_") && n.hasSuffix(".ff") {
                if !isValidFastFile(u) {
                    return "Its zone folder has a corrupted Modern Warfare 3 Survival map (\(u.lastPathComponent)). Use Download / Repair Game Files."
                }
                survivalCount += 1
            }
        }
        if survivalCount == 0 {
            return "That folder has zone/, but no valid Modern Warfare 3 Survival maps (so_survival_*.ff). Use Download / Repair Game Files."
        }
        return nil
    }

    var iw5Problem: String? { folderProblem(for: .iw5) }
    var iw5Usable: Bool { folderUsable(for: .iw5) }
    func folderUsable(for game: Game) -> Bool {
        snapshot.folders[game] != nil && snapshot.folderProblems[game] == nil
    }
    func folderProblem(for game: Game) -> String? {
        snapshot.folderProblems[game]
    }
    func folderDetail(for game: Game) -> String {
        snapshot.folderProblems[game] ?? expectedFolderDetail(game)
    }
    func expectedFolderDetail(_ game: Game) -> String {
        switch game {
        case .waw: "The World at War folder: zone/ with the Zombies maps (nazi_zombie_*.ff) and binkw32.dll."
        case .bo1: "The Black Ops folder: zone/ with the Zombies maps (zombie_*.ff) and binkw32.dll."
        case .bo2: "The Black Ops II folder: zone/ with the Black Ops II maps (mp_hijacked.ff or zm_*.ff) and binkw32.dll."
        case .iw5: "The 32-bit folder with main/, zone/ and mss32.dll inside."
        case .iw4: "Choose the Modern Warfare 2 folder (Windows game files, with main/ and zone/). Siliconium downloads the IW4X launcher, which keeps IW4X up to date. The first launch downloads IW4X's client and DLC maps (~3 GB) and may take a few minutes."
        case .boiii: "The Windows game's folder, with BlackOps3.exe and zone/ inside."
        case .cod4x: "Choose the Call of Duty 4 folder (Windows game files, with iw3mp.exe, main/ and zone/). Siliconium installs CoD4X, which then keeps itself up to date. Steam's own download is never changed: CoD4X plays from its own copy of it."
        case .iw7mod: "Choose the Windows folder containing iw7_ship.exe, common.ff and main/. Play starts IW7-Mod through CB Launcher. Steam downloads run from a separate copy."
        case .horizonmw: "Choose your Modern Warfare Remastered Multiplayer folder (Windows game files, with h1_mp64_ship.exe; if Horizon MW is already installed with hmw-mod.exe it launches right away, otherwise open HMW Launcher from this tab to install or verify it)."
        case .iw8mod: "Choose your Modern Warfare (2019) Warzone or Multiplayer + Warzone folder containing ModernWarfare.exe (Campaign files are not required). If the IW8-Mod client (version.dll) is missing, Siliconium installs it when you play."
        default: ""
        }
    }
    func showIW5FilesHelp() {
        let alert = NSAlert()
        alert.messageText = "Modern Warfare 3 requires the 32-bit game files"
        alert.informativeText = """
            Steam updated Modern Warfare 3 to 64-bit in September 2026. Plutonium's IW5 client only runs the 32-bit game, so the 64-bit folder Steam installs cannot be used.

            Use Download Game Files on the Modern Warfare 3 row to fetch the official 32-bit Dedicated Server files from Steam (~15 GB), or choose an existing 32-bit folder with main/, zone/ and mss32.dll. Plutonium brings its own iw5mp.exe, so the original executable is not needed.
            """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
    var steamInstalled: Bool { snapshot.steamAppInstalled }
    var bo3GameState: String { bo3["state"] ?? "missing" }
    var bo3Installed: Bool { !(bo3["installed"] ?? "").isEmpty }
    var bo3Version: String? { bo3Installed ? bo3["installed"] : nil }
    var boiiiInstalled: Bool { snapshot.boiiiInstalled }
    var hmwInstalled: Bool { snapshot.hmwInstalled }
    func iw8Runtime(warzone: Bool, steamMW19: Bool = false) -> IW8Runtime {
        IW8Runtime.resolve(settings.values, warzone: warzone, hasDriver: snapshot.iw8HasDriver,
                           nativeKit: snapshot.iw8NativeKit,
                           crossArchKit: warzone ? snapshot.coldWarCrossArchKit : snapshot.iw8CrossArchKit,
                           buildFamily: warzone ? snapshot.iw8BuildInfo.family : .unknown,
                           steamMW19: steamMW19)
    }

    func iw8Description(warzone: Bool, steamMW19: Bool = false) -> String {
        iw8Runtime(warzone: warzone, steamMW19: steamMW19)
            .description(IW8Preferences(settings.values, warzone: warzone),
                         macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                         warzone: warzone, isVerdansk: snapshot.iw8IsVerdansk,
                         isV138: warzone && snapshot.iw8IsV138, steamMW19: steamMW19)
    }

    func iw8RuntimeReady(warzone: Bool, steamMW19: Bool = false) -> Bool {
        switch iw8Runtime(warzone: warzone, steamMW19: steamMW19) {
        case .needsGPTK4, .needsMacOS27: return false
        case .crossarch: return true
        case .rosetta: return rosettaInstalled
        }
    }

    /// Loads installed maps once, offline, so common shaders are
    /// compiled before the first real visit (kit/prepare-shaders.sh).
    func prepareShaders(_ game: Game, map: String? = nil) {
        let id: String
        switch game {
        case .waw: id = "waw"
        case .bo1: id = "bo1"
        case .bo2:
            guard let map, map.hasPrefix("mp_") || map.hasPrefix("zm_") else { return }
            id = "bo2"
        case .iw4: id = "iw4"
        default: return
        }
        guard progress == nil, running == nil else { return }
        runScript("prepare-shaders.sh", [id, map ?? "all"], title: "Preparing \(game.title)'s shaders")
    }
    func downloadBoiii() { runScript("boiii.sh", ["download"], title: "Downloading boiii.exe") }

    func backupBoiii() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        panel.message = "Choose where to save your BOIII backup (stats, loadouts and identity). Keep it private."
        panel.prompt = "Save Backup"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runScript("boiii.sh", ["backup", url.path], title: "Backing up your BOIII stats")
    }

    func restoreBoiii() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        panel.message = "Choose a BOIII backup. Your current stats and identity go to the Trash."
        panel.prompt = "Restore"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runScript("boiii.sh", ["restore", url.path], title: "Restoring your BOIII stats")
    }

    /// steam.sh status: steam, signedin, running
    @Published var steamCampaign: [String: String] = [:]
    /// A game the sidebar should switch to.
    @Published var goTo: Game?

    func refreshSteamCampaign() {
        Task.detached {
            let (raw, ok) = Self.captureChecked("steam.sh", ["status"])
            var d: [String: String] = [:]
            if ok {
                for line in raw.split(separator: "\n") {
                    let p = line.split(separator: "=", maxSplits: 1)
                    if p.count == 2 { d[String(p[0])] = String(p[1]) }
                }
            }
            let result = d
            await MainActor.run {
                guard ok, !result.isEmpty else { return }
                if self.steamCampaign != result { self.steamCampaign = result }
            }
        }
    }

    // MARK: Steam Library (steam.sh)

    struct SteamEntry: Equatable, Sendable {
        struct Part: Equatable, Sendable {
            let name: String
            let state: String
        }
        var state = "missing"
        var folder = ""
        var parts: [Part] = []
        var dlc = 0
        var tools: [String: String] = [:]
        /// nil = unknown (Steam not synced yet), true = owned in Steam, false = not in Steam library
        var owned: Bool? = nil
        var bytesDownloaded: Int64 = 0
        var bytesToDownload: Int64 = 0
        var bytesStaged: Int64 = 0
        var bytesToStage: Int64 = 0
        var downloadPhase: String = ""

        /// 0.0...1.0 when Steam reports download or staging byte totals; nil while queued/allocating.
        var downloadFraction: Double? {
            if downloadPhase == "staging", bytesToStage > 0 {
                return min(1.0, max(0.0, Double(bytesStaged) / Double(bytesToStage)))
            }
            if bytesToDownload > 0 {
                return min(1.0, max(0.0, Double(bytesDownloaded) / Double(bytesToDownload)))
            }
            if bytesToStage > 0 {
                return min(1.0, max(0.0, Double(bytesStaged) / Double(bytesToStage)))
            }
            return nil
        }

        /// Human-readable live download status shown directly inside Siliconium.
        /// Uses binary 1024-based GB/MB units (matching Steam's Downloads page 1:1).
        var downloadProgressText: String {
            func fmt(_ b: Int64) -> String {
                let d = Double(max(0, b))
                let gib = 1024.0 * 1024.0 * 1024.0
                let mib = 1024.0 * 1024.0
                if d >= gib { return String(format: "%.1f GB", d / gib) }
                if d >= mib { return String(format: "%.1f MB", d / mib) }
                if d >= 1024.0 { return String(format: "%.0f KB", d / 1024.0) }
                return "\(max(0, b)) B"
            }
            switch downloadPhase {
            case "paused":
                if let frac = downloadFraction {
                    return "Paused in Steam · \(Int((frac * 100).rounded()))%"
                }
                return "Paused in Steam"
            case "committing":
                return "Finishing install in Steam…"
            case "staging":
                if bytesToStage > 0 {
                    let pct = Int((Double(bytesStaged) / Double(bytesToStage) * 100).rounded())
                    return "Updating files · \(pct)% (\(fmt(bytesStaged)) / \(fmt(bytesToStage)))"
                }
                return "Updating files in Steam…"
            case "allocating":
                return "Allocating disk space in Steam…"
            case "verifying":
                return "Verifying files in Steam…"
            case "downloading":
                if bytesToDownload > 0 {
                    let pct = Int((Double(bytesDownloaded) / Double(bytesToDownload) * 100).rounded())
                    return "Downloading · \(pct)% (\(fmt(bytesDownloaded)) / \(fmt(bytesToDownload)))"
                }
                return "Downloading in Steam…"
            default:
                if bytesToDownload > 0 {
                    let pct = Int((Double(bytesDownloaded) / Double(bytesToDownload) * 100).rounded())
                    return "Downloading · \(pct)% (\(fmt(bytesDownloaded)) / \(fmt(bytesToDownload)))"
                }
                return "Queued in Steam…"
            }
        }
    }

    struct BO7Status: Equatable, Sendable {
        var installed = false
        var folder = ""
        var gameDir = ""
        var everythingInstalled = false
        var packs: [String: String] = [
            "Campaign": "missing",
            "Multiplayer": "missing",
            "Zombies": "missing",
            "Warzone": "missing",
        ]
        var installedLanguages: Set<String> = []
        var cachedUser = ""
        var hasSavedToken = false
        var depotDownloaderInstalled = false
        var kronosWineInstalled = false
        var gptk4Installed = false
        var gptk4Version = ""
        var crossArchInstalled = false
        var activeEngine = "rosetta"
        var graphicsSetting = "auto"
        var defaultDir = ""

        var orderedParts: [(name: String, state: String)] {
            ["Campaign", "Multiplayer", "Zombies", "Warzone"].map { ($0, packs[$0] ?? "missing") }
        }
        var installedCorePackCount: Int {
            orderedParts.filter { $0.state == "installed" }.count
        }
        func isPackInstalled(_ packId: String) -> Bool {
            switch packId {
            case "everything": return everythingInstalled
            case "campaign": return packs["Campaign"] == "installed"
            case "multiplayer": return packs["Multiplayer"] == "installed"
            case "zombies": return packs["Zombies"] == "installed"
            case "warzone": return packs["Warzone"] == "installed"
            default: return false
            }
        }
    }

    struct BO7DownloadProgress: Equatable, Sendable {
        var packId: String
        var packTitle: String
        var depotIndex: Int = 0
        var depotTotal: Int = 0
        var depotId: String = ""
        var overallPercent: Double = 0
        var depotPercent: Double = 0
        var currentFile: String = "Preparing Kronos Depot Downloader…"
        var speedMBps: Double = 0
        var bytesTransferred: Int64 = 0
        var depotTotalBytes: Int64 = 0
        var etaSeconds: Int = -1
        var phase: String = ""

        /// Best real-time percentage for the active depot (prefers exact byte-level
        /// progress from Steam manifest metadata when available, else DepotDownloader's % output).
        var displayDepotPercent: Double {
            if depotTotalBytes > 0 && phase == "downloading" && bytesTransferred > 0 {
                return max(depotPercent, min(99.9, (Double(bytesTransferred) / Double(depotTotalBytes)) * 100.0))
            }
            return depotPercent
        }

        var formattedETA: String? {
            guard etaSeconds > 0 else { return nil }
            if etaSeconds < 60 { return "<1 min left" }
            let mins = (etaSeconds + 30) / 60
            if mins < 60 { return "~\(mins) min left" }
            let hrs = mins / 60
            let rem = mins % 60
            return rem > 0 ? "~\(hrs)h \(rem)m left" : "~\(hrs)h left"
        }

        var liveStatsText: String? {
            let doneStr = ByteCountFormatter.string(fromByteCount: bytesTransferred, countStyle: .file)
            switch phase {
            case "downloading":
                var parts: [String] = []
                if depotTotalBytes > 0 {
                    let totStr = ByteCountFormatter.string(fromByteCount: depotTotalBytes, countStyle: .file)
                    parts.append("\(doneStr) / \(totStr)")
                } else if bytesTransferred > 0 {
                    parts.append("\(doneStr) downloaded")
                }
                if speedMBps >= 0.05 {
                    parts.append(String(format: "%.1f MB/s", speedMBps))
                }
                if let eta = formattedETA {
                    parts.append(eta)
                }
                return parts.isEmpty ? nil : parts.joined(separator: " · ")
            case "validating":
                if bytesTransferred > 0 {
                    if depotTotalBytes > 0 {
                        let totStr = ByteCountFormatter.string(fromByteCount: depotTotalBytes, countStyle: .file)
                        return "Validating · \(doneStr) / \(totStr)"
                    }
                    return speedMBps >= 1.0
                        ? String(format: "Validating · %@ checked (%.0f MB/s)", doneStr, speedMBps)
                        : "Validating · \(doneStr) checked"
                }
                return nil
            default:
                return nil
            }
        }
    }

    enum BO7AuthPrompt: Equatable, Sendable {
        case qr(width: Int, height: Int, bits: String)
        case mobileApproval(String)
        case code(String)
        case password(String)
    }

    struct MW3Status: Equatable, Sendable {
        var steamInstalled = false
        var steamSignedIn = false
        var steamHasToken = false
        var steamRunning = false
        var depotDownloaderInstalled = false
        var defaultDir = ""
        var iw5Dir = ""
        var resumableDir = ""
        var completedDepots = 0
    }

    struct MW3DownloadProgress: Equatable, Sendable {
        var installDir: String
        var stage: String = "preparing"
        var stageMessage: String = "Preparing download..."
        var depotIndex: Int = 0
        var depotTotal: Int = 2
        var depotId: String = ""
        var depotLabel: String = ""
        var overallPercent: Double = 0
        var depotPercent: Double = 0
        var currentFile: String = ""
        var speedMBps: Double = 0
        var depotBytesDone: Int64 = 0
        var depotBytesTotal: Int64 = 0
        var overallBytesDone: Int64 = 0
        var overallBytesTotal: Int64 = 0
        var etaSeconds: Int = -1
        var phase: String = ""

        var displayDepotPercent: Double {
            if depotBytesTotal > 0 && phase == "downloading" && depotBytesDone > 0 {
                return max(depotPercent, min(99.9, (Double(depotBytesDone) / Double(depotBytesTotal)) * 100.0))
            }
            return depotPercent
        }

        var displayOverallPercent: Double {
            if overallBytesTotal > 0 && phase == "downloading" && overallBytesDone > 0 {
                return max(overallPercent, min(99.9, (Double(overallBytesDone) / Double(overallBytesTotal)) * 100.0))
            }
            return overallPercent
        }

        var formattedETA: String? {
            guard etaSeconds > 0 else { return nil }
            if etaSeconds < 60 { return "<1 min left" }
            let mins = (etaSeconds + 30) / 60
            if mins < 60 { return "~\(mins) min left" }
            let hrs = mins / 60
            let rem = mins % 60
            return rem > 0 ? "~\(hrs)h \(rem)m left" : "~\(hrs)h left"
        }

        var liveStatsText: String? {
            switch phase {
            case "downloading":
                var parts: [String] = []
                if overallBytesTotal > 0 && overallBytesDone > 0 {
                    let doneStr = ByteCountFormatter.string(fromByteCount: overallBytesDone, countStyle: .file)
                    let totStr = ByteCountFormatter.string(fromByteCount: overallBytesTotal, countStyle: .file)
                    parts.append("\(doneStr) / \(totStr)")
                } else if depotBytesTotal > 0 && depotBytesDone > 0 {
                    let doneStr = ByteCountFormatter.string(fromByteCount: depotBytesDone, countStyle: .file)
                    let totStr = ByteCountFormatter.string(fromByteCount: depotBytesTotal, countStyle: .file)
                    parts.append("\(doneStr) / \(totStr)")
                }
                if speedMBps >= 0.05 {
                    parts.append(String(format: "%.1f MB/s", speedMBps))
                }
                if let eta = formattedETA {
                    parts.append(eta)
                }
                return parts.isEmpty ? nil : parts.joined(separator: " · ")
            case "validating":
                if depotBytesDone > 0 {
                    let doneStr = ByteCountFormatter.string(fromByteCount: depotBytesDone, countStyle: .file)
                    if depotBytesTotal > 0 {
                        let totStr = ByteCountFormatter.string(fromByteCount: depotBytesTotal, countStyle: .file)
                        return "Validating · \(doneStr) / \(totStr)"
                    }
                    return "Validating · \(doneStr)"
                }
                return "Validating existing files..."
            default:
                return nil
            }
        }
    }

    enum MW3AuthPrompt: Equatable, Sendable {
        case qr(width: Int, height: Int, bits: String)
        case qrURL(String)
        case mobileApproval(String)
        case code(String)
        case password(String)
    }
    struct SteamStorageLibrary: Identifiable, Equatable, Sendable {
        let winPath: String
        let macPath: String
        let label: String
        let connected: Bool
        let fsType: String
        let freeBytes: Int64
        let totalBytes: Int64
        let isBuiltIn: Bool
        let isExternal: Bool

        var id: String { winPath.lowercased() }
        var driveLetter: String {
            let chars = Array(winPath)
            guard chars.count >= 2, chars[1] == ":" else { return "" }
            return "\(chars[0].uppercased()):"
        }
        var formattedFS: String {
            switch fsType.lowercased() {
            case "apfs": return "APFS"
            case "exfat": return "exFAT"
            case "hfs": return "Mac OS Extended"
            case "msdos": return "FAT32"
            case "ntfs": return "NTFS"
            default: return fsType.isEmpty || fsType == "unknown" ? "" : fsType.uppercased()
            }
        }
        var freeSpaceText: String {
            guard freeBytes > 0 else { return "" }
            return ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
        }
        var totalSpaceText: String {
            guard totalBytes > 0 else { return "" }
            return ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        }
    }
    struct ExternalDriveInfo: Identifiable, Equatable, Sendable {
        let letter: String
        let mountPoint: String
        let name: String
        let fsType: String
        let freeBytes: Int64
        let totalBytes: Int64

        var id: String { mountPoint }
        var formattedFS: String {
            switch fsType.lowercased() {
            case "apfs": return "APFS"
            case "exfat": return "exFAT"
            case "hfs": return "Mac OS Extended"
            case "msdos": return "FAT32"
            case "ntfs": return "NTFS"
            default: return fsType.uppercased()
            }
        }
        var freeSpaceText: String {
            guard freeBytes > 0 else { return "" }
            return ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
        }
    }
    @Published var steamLibrary: [String: SteamEntry] = [:]
    @Published var steamStorage: [SteamStorageLibrary] = []
    @Published var externalDrives: [ExternalDriveInfo] = []
    /// Steam game IDs currently launching Steam / opening install dialog (for immediate row loading feedback).
    @Published var steamDownloadLaunching: Set<String> = []
    private var steamDownloadProcesses: [String: Process] = [:]
    /// Steam game IDs currently cancelling an active Steam download.
    @Published var steamDownloadCancelling: Set<String> = []
    private var steamLibraryRefreshing = false
    private var steamStorageRefreshing = false
    private var bo7StatusRefreshing = false
    /// Call of Duty: Black Ops 7 (Kronos Depot Downloader + Kronos Launcher) state.
    @Published var bo7Status = BO7Status()
    @Published var bo7Download: BO7DownloadProgress? = nil
    @Published var bo7AuthPrompt: BO7AuthPrompt? = nil
    @Published var bo7DownloadError: String? = nil
    @Published var showBO7DownloadSheet = false
    @Published var showBO7GPTK4Sheet = false
    @Published var ownGPTK4SheetTitle: OwnGameTitle? = nil
    @Published var bo7GPTK4Importing = false
    @Published var bo7GPTK4Error: String? = nil
    private var bo7DownloadProcess: Process? = nil
    private var bo7DownloadInput: Pipe? = nil
    /// Plutonium Modern Warfare 3 (IW5) Dedicated Server depot downloader state.
    private var mw3StatusRefreshing = false
    @Published var mw3Status = MW3Status()
    @Published var mw3Download: MW3DownloadProgress? = nil
    @Published private(set) var mw3DownloadCancelling = false
    @Published var mw3AuthPrompt: MW3AuthPrompt? = nil
    @Published var mw3DownloadError: String? = nil
    @Published var showMW3DownloadSheet = false
    nonisolated static let mw3SupervisorGraceSeconds: TimeInterval = 8.0
    private var mw3DownloadProcess: Process? = nil
    private var mw3DownloadInput: Pipe? = nil
    private var mw3DownloadOpID: UInt64 = 0
    private var mw3ActiveOpID: UInt64? = nil
    private var mw3CancellingOpIDs: Set<UInt64> = []
    private var mw3RetiredOpIDs: Set<UInt64> = []
    private var mw3CancelKillTask: Task<Void, Never>? = nil
    private var mw3LastCompleteState: String = ""

    var mw3DownloadActive: Bool {
        mw3Download != nil || mw3DownloadCancelling || mw3DownloadProcess != nil
    }

    nonisolated private static func parseSteamLibraryLine(_ line: Substring) -> (String, SteamEntry)? {
        func pairs(_ field: String) -> [SteamEntry.Part] {
            field.split(separator: ",").compactMap { part -> SteamEntry.Part? in
                let kv = part.split(separator: ":", maxSplits: 1).map(String.init)
                return kv.count == 2 ? SteamEntry.Part(name: kv[0], state: kv[1]) : nil
            }
        }
        let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard p.count >= 5 else { return nil }
        var tools: [String: String] = [:]
        if p.count >= 6 { for t in pairs(p[5]) { tools[t.name] = t.state } }
        let owned: Bool? = p.count >= 7 ? (p[6] == "yes" ? true : (p[6] == "no" ? false : nil)) : nil
        var bd: Int64 = 0, bt: Int64 = 0, bs: Int64 = 0, bts: Int64 = 0
        var phase = ""
        if p.count >= 8, !p[7].isEmpty {
            let pr = p[7].split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            if pr.count >= 5 {
                bd = Int64(pr[0]) ?? 0
                bt = Int64(pr[1]) ?? 0
                bs = Int64(pr[2]) ?? 0
                bts = Int64(pr[3]) ?? 0
                phase = pr[4]
            }
        }
        return (p[0], SteamEntry(state: p[1], folder: p[2], parts: pairs(p[3]), dlc: Int(p[4]) ?? 0,
                                 tools: tools, owned: owned, bytesDownloaded: bd, bytesToDownload: bt,
                                 bytesStaged: bs, bytesToStage: bts, downloadPhase: phase))
    }

    nonisolated private static func parseBO7StatusOutput(_ raw: String) -> BO7Status {
        var kv: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                kv[String(parts[0])] = String(parts[1])
            }
        }
        var st = BO7Status()
        st.installed = kv["state"] == "installed"
        st.folder = kv["folder"] ?? ""
        st.gameDir = kv["gamedir"] ?? ""
        st.everythingInstalled = kv["everything"] == "yes"
        if let packsStr = kv["packs"] {
            for item in packsStr.split(separator: ",") {
                let pair = item.split(separator: ":", maxSplits: 1).map(String.init)
                if pair.count == 2 { st.packs[pair[0]] = pair[1] }
            }
        }
        if let langsStr = kv["langs"], !langsStr.isEmpty {
            st.installedLanguages = Set(langsStr.split(separator: ",").map(String.init))
        }
        st.cachedUser = kv["cached_user"] ?? ""
        st.hasSavedToken = kv["has_saved_token"] == "yes"
        st.depotDownloaderInstalled = kv["depot_downloader"] == "installed"
        st.kronosWineInstalled = kv["kronos_wine"] == "installed"
        st.gptk4Installed = kv["gptk4"] == "installed"
        st.gptk4Version = kv["gptk4_version"] ?? ""
        st.crossArchInstalled = kv["crossarch"] == "installed"
        st.activeEngine = kv["engine"] ?? "rosetta"
        st.graphicsSetting = kv["graphics"] ?? "auto"
        st.defaultDir = kv["default_dir"] ?? ""
        return st
    }

    func refreshBO7Status() {
        guard !bo7StatusRefreshing else { return }
        bo7StatusRefreshing = true
        Task.detached(priority: .utility) {
            let raw = Self.capture("bo7-kronos.sh", ["status"])
            let status = Self.parseBO7StatusOutput(raw)
            await MainActor.run {
                self.bo7StatusRefreshing = false
                if self.bo7Status != status { self.bo7Status = status }
            }
        }
    }

    func startBO7Download(packId: String, packTitle: String, installDir: String,
                          authMode: String, username: String, password: String,
                          noMobile: Bool, revalidate: Bool = false) {
        guard bo7DownloadProcess == nil else { return }
        bo7DownloadError = nil
        bo7AuthPrompt = nil
        bo7Download = BO7DownloadProgress(packId: packId, packTitle: packTitle,
                                          currentFile: "Preparing Kronos Depot Downloader…")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        var args = [Paths.kit.appendingPathComponent("bo7-kronos.sh").path, "download", packId, installDir,
                    "--auth", authMode]
        let trimmedUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUser.isEmpty {
            args.append(contentsOf: ["--username", trimmedUser])
        }
        if noMobile { args.append("--no-mobile") }
        if revalidate { args.append("--revalidate") }
        p.arguments = args

        var extraEnv: [String: String] = [:]
        if !password.isEmpty {
            extraEnv["SIL_BO7_PASSWORD"] = password
        }
        p.environment = Paths.processEnvironment(merging: extraEnv)
        p.qualityOfService = .userInitiated

        let inPipe = Pipe()
        let outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = outPipe

        bo7DownloadProcess = p
        bo7DownloadInput = inPipe
        logStore.append("— Black Ops 7 Kronos Depot Downloader: \(packTitle)")

        let lineBuf = LineStreamBuffer()
        let deliverBO7Lines: @MainActor ([String]) -> Void = { [weak self] batch in
            guard let self else { return }
            for rawLine in batch {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                if line.hasPrefix("BO7_EVENT|") {
                    self.handleBO7Event(line)
                } else if line.hasPrefix("BO7_LOG|") {
                    self.logStore.append(String(line.dropFirst(8)))
                } else if line.hasPrefix("==> ") {
                    let msg = String(line.dropFirst(4))
                    self.logStore.append(line)
                    if var dl = self.bo7Download, dl.depotTotal == 0 {
                        dl.currentFile = msg
                        self.bo7Download = dl
                    }
                } else if line.hasPrefix("ERROR: ") {
                    let msg = String(line.dropFirst(7))
                    self.logStore.append(line)
                    self.bo7DownloadError = msg
                } else {
                    self.logStore.append(line)
                }
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                let trailing = lineBuf.finish()
                guard !trailing.isEmpty else { return }
                Task { @MainActor in deliverBO7Lines(trailing) }
                return
            }
            let batch = lineBuf.append(data)
            guard !batch.isEmpty else { return }
            Task { @MainActor in deliverBO7Lines(batch) }
        }

        p.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            let tail = lineBuf.drainAndFinish(from: outPipe.fileHandleForReading)
            Task { @MainActor [weak self] in
                if !tail.isEmpty { deliverBO7Lines(tail) }
                guard let self else { return }
                let wasCancelled = (self.bo7DownloadProcess == nil)
                self.bo7DownloadProcess = nil
                self.bo7DownloadInput = nil
                self.bo7AuthPrompt = nil
                let finishedPack = self.bo7Download?.packTitle ?? packTitle
                self.bo7Download = nil
                self.reloadSettingsFromDisk()
                self.refreshBO7Status()
                if !wasCancelled && proc.terminationStatus == 0 && self.bo7DownloadError == nil {
                    self.showToast("Black Ops 7 (\(finishedPack)) downloaded")
                } else if !wasCancelled && proc.terminationStatus != 0 && self.bo7DownloadError == nil {
                    self.bo7DownloadError = "Download stopped unexpectedly (code \(proc.terminationStatus)). Check Show log for details."
                }
            }
        }

        do {
            try p.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            bo7DownloadProcess = nil
            bo7DownloadInput = nil
            bo7Download = nil
            bo7DownloadError = "Could not start Depot Downloader: \(error.localizedDescription)"
        }
    }

    private func handleBO7Event(_ line: String) {
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return }
        switch parts[1] {
        case "QR":
            if parts.count >= 5, let w = Int(parts[2]), let h = Int(parts[3]) {
                bo7AuthPrompt = .qr(width: w, height: h, bits: parts[4])
            }
        case "AUTH_MOBILE":
            let msg = parts.count >= 3 ? parts[2] : "Approve sign-in in your Steam Mobile App"
            bo7AuthPrompt = .mobileApproval(msg)
        case "AUTH_CODE":
            let msg = parts.count >= 3 ? parts[2] : "Enter your Steam Guard code"
            bo7AuthPrompt = .code(msg)
        case "AUTH_PASSWORD":
            let msg = parts.count >= 3 ? parts[2] : "Enter your Steam password"
            bo7AuthPrompt = .password(msg)
        case "AUTH_OK":
            bo7AuthPrompt = nil
        case "PROGRESS":
            if parts.count >= 9, var dl = bo7Download {
                let newDepotIdx = Int(parts[3]) ?? dl.depotIndex
                let newDepotId = parts[5]
                if newDepotIdx != dl.depotIndex || (!newDepotId.isEmpty && newDepotId != dl.depotId) {
                    // Reset per-depot counters cleanly when advancing to the next depot
                    dl.bytesTransferred = 0
                    dl.depotTotalBytes = 0
                    dl.etaSeconds = -1
                    dl.depotPercent = 0
                }
                dl.depotIndex = newDepotIdx
                dl.depotTotal = Int(parts[4]) ?? dl.depotTotal
                dl.depotId = newDepotId
                dl.overallPercent = Double(parts[6]) ?? dl.overallPercent
                dl.depotPercent = Double(parts[7]) ?? dl.depotPercent
                dl.currentFile = parts[8]
                bo7Download = dl
            }
        case "SPEED":
            // Format: BO7_EVENT|SPEED|<mbps>|<bytes_done>|<depot_total_bytes>|<depot_pct_live>|<eta_sec>|<phase>
            if parts.count >= 8, var dl = bo7Download {
                dl.speedMBps = Double(parts[2]) ?? dl.speedMBps
                dl.bytesTransferred = Int64(parts[3]) ?? dl.bytesTransferred
                dl.depotTotalBytes = Int64(parts[4]) ?? dl.depotTotalBytes
                if let livePct = Double(parts[5]), livePct >= 0 {
                    dl.depotPercent = max(dl.depotPercent, livePct)
                }
                dl.etaSeconds = Int(parts[6]) ?? -1
                dl.phase = parts[7]
                bo7Download = dl
            }
        case "PACK_DONE":
            bo7AuthPrompt = nil
            refreshBO7Status()
        default:
            break
        }
    }

    func submitBO7AuthInput(_ text: String) {
        guard let pipe = bo7DownloadInput else { return }
        let payload = (text.trimmingCharacters(in: .newlines) + "\n").data(using: .utf8) ?? Data()
        try? pipe.fileHandleForWriting.write(contentsOf: payload)
        if case .code = bo7AuthPrompt { bo7AuthPrompt = nil }
        if case .password = bo7AuthPrompt { bo7AuthPrompt = nil }
    }

    func cancelBO7Download() {
        let proc = bo7DownloadProcess
        bo7DownloadProcess = nil
        bo7DownloadInput = nil
        proc?.terminate()
        bo7AuthPrompt = nil
        bo7Download = nil
        bo7DownloadError = nil
        refreshBO7Status()
    }

    func terminateActiveDownloadsOnQuit() {
        let proc = bo7DownloadProcess
        bo7DownloadProcess = nil
        bo7DownloadInput = nil
        if let proc, proc.isRunning {
            proc.terminate()
        }
        mw3CancelKillTask?.cancel()
        mw3CancelKillTask = nil
        let mw3Proc = mw3DownloadProcess
        if let mw3Proc {
            let opID = mw3ActiveOpID ?? mw3DownloadOpID
            mw3CancellingOpIDs.insert(opID)
            mw3RetiredOpIDs.insert(opID)
            mw3ActiveOpID = nil
            mw3DownloadCancelling = true
            try? mw3DownloadInput?.fileHandleForWriting.close()
            mw3DownloadInput = nil
            if mw3Proc.isRunning {
                mw3Proc.terminate()
                // Coordinate with Python's 3s SIGTERM -> 2s SIGKILL process-group escalation + temp HOME wipe.
                let deadline = ProcessInfo.processInfo.systemUptime + Self.mw3SupervisorGraceSeconds
                while mw3Proc.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if mw3Proc.isRunning {
                    kill(mw3Proc.processIdentifier, SIGKILL)
                    let reapDeadline = ProcessInfo.processInfo.systemUptime + 0.5
                    while mw3Proc.isRunning && ProcessInfo.processInfo.systemUptime < reapDeadline {
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
            }
        }
        mw3DownloadProcess = nil
        mw3Download = nil
        mw3AuthPrompt = nil
        mw3DownloadCancelling = false
    }

    nonisolated private static func parseMW3StatusOutput(_ raw: String) -> MW3Status {
        var kv: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                kv[String(parts[0])] = String(parts[1])
            }
        }
        var st = MW3Status()
        st.steamInstalled = kv["steam_installed"] == "yes"
        st.steamSignedIn = kv["steam_signedin"] == "yes"
        st.steamHasToken = kv["steam_has_token"] == "yes"
        st.steamRunning = kv["steam_running"] == "yes"
        st.depotDownloaderInstalled = kv["depot_downloader"] == "installed"
        st.defaultDir = kv["default_dir"] ?? ""
        st.iw5Dir = kv["iw5_dir"] ?? ""
        st.resumableDir = kv["resumable_dir"] ?? ""
        st.completedDepots = Int(kv["completed_depots"] ?? "0") ?? 0
        return st
    }

    func refreshMW3Status() {
        guard !mw3StatusRefreshing else { return }
        mw3StatusRefreshing = true
        Task.detached(priority: .utility) {
            let raw = Self.capture("mw3-depot.sh", ["status"])
            let status = Self.parseMW3StatusOutput(raw)
            await MainActor.run {
                self.mw3StatusRefreshing = false
                if self.mw3Status != status { self.mw3Status = status }
            }
        }
    }

    func openMW3DownloadSheet() {
        guard !loggingOutSteam else { return }
        refreshMW3Status()
        refreshSteamStorage()
        showMW3DownloadSheet = true
    }

    nonisolated static func mw3CanDeliverOutput(
        opID: UInt64,
        activeOpID: UInt64?,
        latestOpID: UInt64,
        hasProcess: Bool,
        retiredOpIDs: Set<UInt64>,
        cancellingOpIDs: Set<UInt64>
    ) -> Bool {
        activeOpID == opID &&
            latestOpID == opID &&
            hasProcess &&
            !retiredOpIDs.contains(opID) &&
            !cancellingOpIDs.contains(opID)
    }

    /// Permits surfacing non-empty cancel-time cleanup ERROR lines from mw3-depot.sh
    /// before operation retirement while keeping progress/auth events suppressed (H7-A, M12).
    nonisolated static func mw3CanDeliverCancelError(
        opID: UInt64,
        activeOpID: UInt64?,
        latestOpID: UInt64,
        hasProcess: Bool,
        retiredOpIDs: Set<UInt64>,
        cancellingOpIDs: Set<UInt64>
    ) -> Bool {
        activeOpID == opID &&
            latestOpID == opID &&
            hasProcess &&
            !retiredOpIDs.contains(opID) &&
            cancellingOpIDs.contains(opID)
    }

    func startMW3Download(installDir: String, useQR: Bool = true, revalidate: Bool = false) {
        guard mw3DownloadProcess == nil, !mw3DownloadCancelling, !loggingOutSteam else { return }
        let trimmedDir = installDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDir.isEmpty else { return }

        mw3DownloadOpID &+= 1
        let opID = mw3DownloadOpID
        mw3ActiveOpID = opID
        mw3LastCompleteState = ""
        mw3DownloadError = nil
        mw3AuthPrompt = nil
        mw3Download = MW3DownloadProgress(
            installDir: trimmedDir,
            stage: "preparing",
            stageMessage: "Preparing Modern Warfare 3 download..."
        )

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        var args = [Paths.kit.appendingPathComponent("mw3-depot.sh").path, "download", trimmedDir, "--qr"]
        if revalidate { args.append("--revalidate") }
        _ = useQR // QR authentication is always enforced to keep Steam usernames out of argv.
        p.arguments = args
        p.environment = Paths.processEnvironment()
        p.qualityOfService = .userInitiated

        let inPipe = Pipe()
        let outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = outPipe

        mw3DownloadProcess = p
        mw3DownloadInput = inPipe
        logStore.append("Modern Warfare 3 Depot Downloader started")

        let relay = MW3StreamRelay(opID: opID)
        let deliverMW3Lines: @MainActor ([String]) -> Void = { [weak self] batch in
            guard let self else { return }
            let allowFull = Self.mw3CanDeliverOutput(
                opID: opID,
                activeOpID: self.mw3ActiveOpID,
                latestOpID: self.mw3DownloadOpID,
                hasProcess: self.mw3DownloadProcess != nil,
                retiredOpIDs: self.mw3RetiredOpIDs,
                cancellingOpIDs: self.mw3CancellingOpIDs
            )
            let allowCancelError = !allowFull && Self.mw3CanDeliverCancelError(
                opID: opID,
                activeOpID: self.mw3ActiveOpID,
                latestOpID: self.mw3DownloadOpID,
                hasProcess: self.mw3DownloadProcess != nil,
                retiredOpIDs: self.mw3RetiredOpIDs,
                cancellingOpIDs: self.mw3CancellingOpIDs
            )
            guard allowFull || allowCancelError else { return }
            for rawLine in batch {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !line.isEmpty else { continue }
                if allowCancelError {
                    if line.hasPrefix("ERROR: ") {
                        let msg = String(line.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !msg.isEmpty else { continue }
                        self.logStore.append(line)
                        self.mw3DownloadError = msg
                    }
                    continue
                }
                if line.hasPrefix("MW3_EVENT|") {
                    self.handleMW3Event(line)
                } else if line.hasPrefix("==> ") {
                    let msg = String(line.dropFirst(4))
                    self.logStore.append(line)
                    if var dl = self.mw3Download, dl.stage == "preparing" || dl.stage == "installing_steam" {
                        dl.stageMessage = msg
                        self.mw3Download = dl
                    }
                } else if line.hasPrefix("ERROR: ") {
                    let msg = String(line.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !msg.isEmpty else { continue }
                    self.logStore.append(line)
                    self.mw3DownloadError = msg
                }
                // Drop any unrecognized raw output lines so no child account/path strings enter app logs.
            }
        }

        outPipe.fileHandleForReading.readabilityHandler = { h in
            relay.handleReadable(h, deliver: deliverMW3Lines)
        }

        p.terminationHandler = { [weak self] proc in
            try? inPipe.fileHandleForWriting.close()
            let termStatus = proc.terminationStatus
            relay.handleTermination(readHandle: outPipe.fileHandleForReading) { [weak self] tail in
                guard let self else { return }
                guard self.mw3DownloadOpID == opID else { return }
                guard self.mw3ActiveOpID == opID, !self.mw3RetiredOpIDs.contains(opID) else { return }
                let wasCancelled = self.mw3CancellingOpIDs.contains(opID)
                self.mw3CancelKillTask?.cancel()
                self.mw3CancelKillTask = nil
                // Deliver final drained output strictly BEFORE retiring/clearing operation state (M12).
                // Cancelled operations still surface non-empty cleanup ERROR lines (H7-A) without
                // resurrecting progress or auth prompts.
                if !tail.isEmpty { deliverMW3Lines(tail) }
                // Permanently invalidate this operation ID so no late queued delivery can mutate finished state.
                self.mw3RetiredOpIDs.insert(opID)
                self.mw3ActiveOpID = nil
                self.mw3CancellingOpIDs.remove(opID)
                self.mw3DownloadProcess = nil
                self.mw3DownloadInput = nil
                self.mw3AuthPrompt = nil
                self.mw3Download = nil
                self.mw3DownloadCancelling = false
                let reloaded = self.reloadSettingsFromDisk()
                self.refreshStatusSnapshot()
                self.refreshMW3Status()
                self.refreshSteamLibrary()
                if !wasCancelled && termStatus == 0 && self.mw3DownloadError == nil {
                    let persistedPath = (reloaded ? self.settings["IW5_DIR"] : Settings.readUTF8Value(forKey: "IW5_DIR"))
                        .flatMap { $0.isEmpty ? nil : $0 }
                    let finalPath = persistedPath ?? trimmedDir
                    let finalURL = URL(fileURLWithPath: finalPath)
                    // mw3-depot.py already persisted IW5_DIR atomically with non-UTF-8 byte preservation;
                    // refresh in-memory state only without re-serializing settings.conf (M15).
                    self.settings["IW5_DIR"] = finalPath
                    self.snapshot.folders[.iw5] = finalURL
                    self.snapshot.folderProblems[.iw5] = nil
                    self.refreshStatusSnapshot()
                    self.refreshToken += 1
                    self.showMW3DownloadSheet = false
                    let linkedReady = self.mw3LastCompleteState == "linked" && self.plutoniumSignedIn && self.prefixReady
                    self.showToast(linkedReady ? "Modern Warfare 3 is ready to play" : "Modern Warfare 3 game files downloaded")
                } else if !wasCancelled && termStatus != 0 && self.mw3DownloadError == nil {
                    self.mw3DownloadError = "Download stopped unexpectedly (code \(termStatus)). Check Show Logs for details."
                }
            }
        }

        do {
            try p.run()
        } catch {
            outPipe.fileHandleForReading.readabilityHandler = nil
            try? inPipe.fileHandleForWriting.close()
            mw3RetiredOpIDs.insert(opID)
            mw3ActiveOpID = nil
            mw3CancellingOpIDs.remove(opID)
            mw3DownloadProcess = nil
            mw3DownloadInput = nil
            mw3Download = nil
            mw3DownloadCancelling = false
            mw3DownloadError = "Could not start Modern Warfare 3 downloader: \(error.localizedDescription)"
        }
    }

    private func handleMW3Event(_ line: String) {
        let parts = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 2 else { return }
        switch parts[1] {
        case "STAGE":
            if parts.count >= 4, var dl = mw3Download {
                dl.stage = parts[2]
                dl.stageMessage = parts[3]
                if parts[2] != "qr" && parts[2] != "waiting_signin" && parts[2] != "downloading" {
                    dl.currentFile = ""
                }
                mw3Download = dl
            }
        case "QR":
            if parts.count >= 5, let w = Int(parts[2]), let h = Int(parts[3]) {
                mw3AuthPrompt = .qr(width: w, height: h, bits: parts[4])
            }
        case "QR_URL":
            if parts.count >= 3, !parts[2].isEmpty {
                mw3AuthPrompt = .qrURL(parts[2])
            }
        case "AUTH_MOBILE":
            let msg = parts.count >= 3 ? parts[2] : "Approve sign-in in your Steam Mobile App"
            mw3AuthPrompt = .mobileApproval(msg)
        case "AUTH_CODE":
            let msg = parts.count >= 3 ? parts[2] : "Enter your Steam Guard code"
            mw3AuthPrompt = .code(msg)
        case "AUTH_PASSWORD":
            let msg = parts.count >= 3 ? parts[2] : "Enter your Steam password"
            mw3AuthPrompt = .password(msg)
        case "AUTH_OK":
            mw3AuthPrompt = nil
        case "PROGRESS":
            // MW3_EVENT|PROGRESS|<depotIdx>|<depotTotal>|<depotId>|<depotLabel>|<overallPct>|<depotPct>|<currentFile>
            if parts.count >= 9, var dl = mw3Download {
                let newDepotIdx = Int(parts[2]) ?? dl.depotIndex
                let newDepotId = parts[4]
                if newDepotIdx != dl.depotIndex || (!newDepotId.isEmpty && newDepotId != dl.depotId) {
                    dl.depotBytesDone = 0
                    dl.depotBytesTotal = 0
                    dl.depotPercent = 0
                }
                dl.stage = "downloading"
                dl.depotIndex = newDepotIdx
                dl.depotTotal = Int(parts[3]) ?? dl.depotTotal
                dl.depotId = newDepotId
                dl.depotLabel = parts[5]
                dl.overallPercent = Double(parts[6]) ?? dl.overallPercent
                dl.depotPercent = Double(parts[7]) ?? dl.depotPercent
                dl.currentFile = parts[8]
                mw3Download = dl
            }
        case "SPEED":
            // MW3_EVENT|SPEED|<mbps>|<depotDone>|<depotTotal>|<overallDone>|<overallTotal>|<etaSec>|<phase>
            if parts.count >= 9, var dl = mw3Download {
                dl.speedMBps = Double(parts[2]) ?? dl.speedMBps
                dl.depotBytesDone = Int64(parts[3]) ?? dl.depotBytesDone
                dl.depotBytesTotal = Int64(parts[4]) ?? dl.depotBytesTotal
                dl.overallBytesDone = Int64(parts[5]) ?? dl.overallBytesDone
                dl.overallBytesTotal = Int64(parts[6]) ?? dl.overallBytesTotal
                dl.etaSeconds = Int(parts[7]) ?? -1
                dl.phase = parts[8]
                mw3Download = dl
            }
        case "COMPLETE":
            mw3AuthPrompt = nil
            mw3LastCompleteState = parts.count >= 3 ? parts[2] : "linked"
            if var dl = mw3Download {
                dl.stage = "done"
                dl.overallPercent = 100
                dl.depotPercent = 100
                mw3Download = dl
            }
        default:
            break
        }
    }

    func submitMW3AuthInput(_ text: String) {
        guard !mw3DownloadCancelling, let pipe = mw3DownloadInput else { return }
        let payload = (text.trimmingCharacters(in: .newlines) + "\n").data(using: .utf8) ?? Data()
        try? pipe.fileHandleForWriting.write(contentsOf: payload)
        if case .code = mw3AuthPrompt { mw3AuthPrompt = nil }
        if case .password = mw3AuthPrompt { mw3AuthPrompt = nil }
    }

    func cancelMW3Download() {
        guard let proc = mw3DownloadProcess, !mw3DownloadCancelling else { return }
        let opID = mw3DownloadOpID
        mw3CancellingOpIDs.insert(opID)
        mw3DownloadCancelling = true
        try? mw3DownloadInput?.fileHandleForWriting.close()
        mw3DownloadInput = nil
        mw3AuthPrompt = nil
        mw3DownloadError = nil
        if var dl = mw3Download {
            dl.stage = "cancelling"
            dl.stageMessage = "Cancelling download and cleaning up..."
            dl.currentFile = ""
            mw3Download = dl
        }
        proc.terminate()
        mw3CancelKillTask?.cancel()
        mw3CancelKillTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.mw3SupervisorGraceSeconds))
            guard let self, !Task.isCancelled else { return }
            if self.mw3ActiveOpID == opID, self.mw3DownloadOpID == opID, self.mw3DownloadProcess === proc, proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
    }

    func locateBO7Folder(onLinked: ((String) -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.prompt = "Select BO7 Folder"
        panel.message = "Choose your existing Call of Duty: Black Ops 7 folder (containing cod25/ or cod25-cod.exe)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runScript("bo7-kronos.sh", ["locate", url.path], title: "Linking Black Ops 7 folder") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshBO7Status()
            if self.error == nil {
                // The launcher can resolve a selected cod25 subfolder to its parent.
                if let folder = self.settings["BO7_DIR"], !folder.isEmpty { onLinked?(folder) }
                self.showToast("Linked Black Ops 7 folder")
            }
        }
    }

    func clearBO7SavedAuth() {
        runScript("bo7-kronos.sh", ["clear-auth"], title: nil) { [weak self] in
            self?.refreshBO7Status()
            self?.showToast("Cleared saved Steam login for Depot Downloader")
        }
    }

    func openAppleGPTK4Page() {
        if let url = URL(string: "https://developer.apple.com/games/game-porting-toolkit/") {
            NSWorkspace.shared.open(url)
        }
    }

    func promptImportBO7GPTK4(trashAfterImport: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.diskImage, .framework]
        panel.allowsOtherFileTypes = true
        panel.prompt = "Import GPTK 4"
        panel.message = "Select Game_Porting_Toolkit_4.0*.dmg (from Apple Developer), Evaluation environment for Windows games 4.0*.dmg, or D3DMetal.framework."
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        if let downloads, FileManager.default.fileExists(atPath: downloads.path) {
            panel.directoryURL = downloads
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importBO7GPTK4(url: url, trashAfterImport: trashAfterImport)
    }

    func importBO7GPTK4(url: URL, trashAfterImport: Bool) {
        guard !bo7GPTK4Importing else { return }
        bo7GPTK4Importing = true
        bo7GPTK4Error = nil
        let sourcePath = url.path
        let isDmg = url.pathExtension.lowercased() == "dmg"
        logStore.append("— Importing Apple GPTK 4 from \(url.lastPathComponent)")

        Task.detached(priority: .userInitiated) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [Paths.kit.appendingPathComponent("bo7-kronos.sh").path, "gptk-import", sourcePath]
            p.environment = Paths.processEnvironment()
            p.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            var exitCode: Int32 = -1
            var output = ""
            do {
                try p.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                exitCode = p.terminationStatus
                output = String(data: data, encoding: .utf8) ?? ""
            } catch {
                output = error.localizedDescription
            }

            var trashed = false
            if exitCode == 0 && trashAfterImport && isDmg {
                do {
                    try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                    trashed = true
                } catch {
                    trashed = false
                }
            }

            let rawStatus = Self.capture("bo7-kronos.sh", ["status"])
            let newStatus = Self.parseBO7StatusOutput(rawStatus)
            let newSettings = try? Settings.load()
            let finalExit = exitCode
            let finalOutput = output
            let finalTrashed = trashed

            await MainActor.run {
                self.bo7GPTK4Importing = false
                if let newSettings {
                    self.settings = newSettings
                } else {
                    self.settings.preserveDiskOnSave = true
                }
                self.bo7Status = newStatus
                self.refreshStatusSnapshot()
                for line in finalOutput.split(separator: "\n") {
                    self.logStore.append(String(line))
                }
                if finalExit == 0 {
                    self.bo7GPTK4Error = nil
                    let ver = newStatus.gptk4Version.isEmpty ? "D3DMetal 4" : newStatus.gptk4Version
                    if finalTrashed {
                        self.showToast("Apple GPTK 4 ready (\(ver)) · .dmg moved to Trash")
                    } else {
                        self.showToast("Apple GPTK 4 ready (\(ver))")
                    }
                } else {
                    let errLine = finalOutput
                        .split(separator: "\n")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .last(where: { $0.hasPrefix("ERROR:") })
                        .map { String($0.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces) }
                        ?? finalOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.bo7GPTK4Error = errLine.isEmpty ? "Could not import Apple GPTK 4 (code \(finalExit))." : errLine
                }
            }
        }
    }

    func removeBO7GPTK4() {
        guard !bo7GPTK4Importing, running == nil else { return }
        bo7GPTK4Error = nil
        runScript("bo7-kronos.sh", ["gptk-remove"], title: nil) { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            self.refreshBO7Status()
            if self.error == nil {
                self.showToast("Removed Apple GPTK 4")
            }
        }
    }

    var micPermissionPolicy: MicPermissionPolicy {
        get { MicPermissionPolicy.parse(settings["MIC_PERMISSION_POLICY"]) }
        set {
            settings["MIC_PERMISSION_POLICY"] = newValue.settingsValue
            settings.save()
        }
    }

    func openPermissions() {
        guard !isDirectLaunchSession else { return }
        showMainWindow()
        guard !showWelcome else { return }
        showControllerHelpSheet = false
        showPermissionsSheet = true
    }

    /// Prompts for macOS Microphone access *before* fullscreen Wine starts only
    /// when the player explicitly opted in (Permissions → Allow, or a per-game
    /// `*_MIC_CAPTURE=1` toggle) and macOS has not decided yet. Never prompts
    /// when skipped or undecided with no explicit opt-in.
    private func requestMicrophoneBeforeLaunchIfNeeded(
        explicitMicOptIn: Bool,
        continueLaunch: @escaping @MainActor () -> Void
    ) -> Bool {
        guard ControllerDiagnostics.shouldRequestMicrophoneBeforeLaunch(
            policy: micPermissionPolicy,
            auth: MicrophoneAccess.state,
            explicitTitleMicOptIn: explicitMicOptIn
        ) else {
            return false
        }
        Task { @MainActor [weak self] in
            let granted = await MicrophoneAccess.requestAccess()
            if granted {
                self?.micPermissionPolicy = .allow
            }
            continueLaunch()
        }
        return true
    }

    func playBO7Kronos() {
        guard progress == nil, running == nil else { return }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil else { return }
            self.running = .steam
            self.settings["LAST_GAME"] = Game.steam.rawValue
            self.settings.save()
            self.beginDiscordActivity(forID: "bo7")
            self.runScript("launch.sh", ["bo7", "kronos"], title: "Opening Black Ops 7…",
                      gameWindow: .init(executable: "cod25-cod.exe", isBO7Kronos: true,
                                        acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                self?.running = nil
                Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo7", settings: settings.values)
        if requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
            return
        }
        launch()
    }

    private func confirmRuntimeReset(_ game: String, details: String) -> Bool {
        guard running == nil, progress == nil else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reset the \(game) runtime?"
        alert.informativeText = details + " Your game files and GPTK 4 import will be kept."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Reset Runtime").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn && running == nil && progress == nil
    }

    @discardableResult
    func resetBO7Runtime() -> Bool {
        guard confirmRuntimeReset("Black Ops 7", details: "Siliconium will reset the game settings and folder link, and move the Wine prefixes, profiles, cached engines and logs to the Trash.") else { return false }
        runScript("uninstall.sh", ["bo7"], title: "Resetting Black Ops 7 runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshBO7Status()
            if self.error == nil {
                self.showToast("Reset Black Ops 7 Wine prefixes (your game files were kept)")
            }
        }
        return true
    }

    func resetMW19Runtime() {
        guard running == nil, progress == nil else { return }
        runScript("uninstall.sh", ["mw19"], title: "Resetting Modern Warfare (2019) runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            if self.error == nil {
                self.showToast("Reset Modern Warfare (2019) runtimes and settings. Your game folder was kept.")
            }
        }
    }

    @discardableResult
    func resetColdWarRuntime() -> Bool {
        guard confirmRuntimeReset("Black Ops: Cold War", details: "Siliconium will reset per-game settings and move the Wine prefix, profile, cached engine, T9 Mod Manager, Metal caches and logs to the Trash.") else { return false }
        runScript("uninstall.sh", ["coldwar"], title: "Resetting Black Ops: Cold War runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            if self.error == nil {
                self.showToast("Reset Black Ops: Cold War runtime and settings (your game files were kept)")
            }
        }
        return true
    }

    @discardableResult
    func resetBO6Runtime() -> Bool {
        guard confirmRuntimeReset("Black Ops 6", details: "Siliconium will reset per-game settings and move the Wine prefix, profile, cached engine, Metal caches and logs to the Trash.") else { return false }
        runScript("uninstall.sh", ["bo6"], title: "Resetting Black Ops 6 runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            if self.error == nil {
                self.showToast("Reset Black Ops 6 runtime and settings (your game files were kept)")
            }
        }
        return true
    }

    @discardableResult
    func resetMW4Runtime() -> Bool {
        guard confirmRuntimeReset("Modern Warfare 4", details: "Siliconium will reset the game settings and move the Wine prefix, profile, cached engine and logs to the Trash.") else { return false }
        runScript("uninstall.sh", ["mw4"], title: "Resetting Modern Warfare 4 runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            if self.error == nil {
                self.showToast("Reset Modern Warfare 4 Wine prefix (your game files were kept)")
            }
        }
        return true
    }

    /// Removes only MW4's persistent D3DMetal shader cache folders
    /// (`io.siliconium.mw4.crossarch*`) inside `$DARWIN_USER_CACHE_DIR`.
    /// Never follows symlinks and never touches game files or the Wine prefix.
    @discardableResult
    func clearMW4ShaderCache() -> Int {
        guard running == nil, progress == nil else { return 0 }
        guard let cachePath = Paths.darwinUserCacheDir(), !cachePath.isEmpty else {
            showToast("Could not locate macOS shader cache folder")
            return 0
        }
        let cacheDir = URL(fileURLWithPath: cachePath, isDirectory: true)
        let targets = ControllerDiagnostics.mw4ShaderCacheURLs(in: cacheDir)
        let fm = FileManager.default
        var removed = 0
        for url in targets {
            do {
                try fm.removeItem(at: url)
                removed += 1
            } catch {
                logStore.append("Could not remove MW4 shader cache \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if removed > 0 {
            let noun = removed == 1 ? "folder" : "folders"
            showToast("Cleared Modern Warfare 4 shader cache (\(removed) \(noun))")
        } else {
            showToast("No Modern Warfare 4 shader cache found")
        }
        return removed
    }
    var disconnectedSteamLibraries: [SteamStorageLibrary] {
        steamStorage.filter { !$0.connected && !$0.isBuiltIn }
    }
    func steamStorageLabel(for folderPath: String) -> String? {
        guard !folderPath.isEmpty else { return nil }
        let clean = folderPath.hasSuffix("/") ? String(folderPath.dropLast()) : folderPath
        for lib in steamStorage where !lib.isBuiltIn && !lib.macPath.isEmpty {
            let base = lib.macPath.hasSuffix("/") ? String(lib.macPath.dropLast()) : lib.macPath
            if clean == base || clean.hasPrefix(base + "/") {
                return lib.label
            }
        }
        if clean.hasPrefix("/Volumes/") {
            let tail = clean.dropFirst("/Volumes/".count)
            if let vol = tail.split(separator: "/").first { return String(vol) }
        }
        return nil
    }
    func refreshSteamLibrary() {
        refreshBO7Status()
        guard !steamLibraryRefreshing else { return }
        steamLibraryRefreshing = true
        refreshSteamCampaign()
        refreshSteamStorage()
        Task.detached {
            let (raw, ok) = Self.captureChecked("steam.sh", ["library"])
            var d: [String: SteamEntry] = [:]
            if ok {
                for line in raw.split(separator: "\n") {
                    if let (id, entry) = Self.parseSteamLibraryLine(line) {
                        d[id] = entry
                    }
                }
            }
            let result = d
            await MainActor.run {
                self.steamLibraryRefreshing = false
                guard ok, !result.isEmpty else {
                    // Preserve previous known download state on refresh failure so Log Out
                    // cannot be unlocked transiently during an active Steam download (M17).
                    self.steamLibraryRefreshFailed = true
                    return
                }
                self.steamLibraryRefreshFailed = false
                if self.steamLibrary != result { self.steamLibrary = result }
            }
        }
    }
    func refreshSteamStorage() {
        guard !steamStorageRefreshing else { return }
        steamStorageRefreshing = true
        Task.detached(priority: .utility) {
            var libs: [SteamStorageLibrary] = []
            for line in Self.capture("steam.sh", ["storage"]).split(separator: "\n") {
                let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard p.count >= 9 else { continue }
                libs.append(SteamStorageLibrary(
                    winPath: p[0],
                    macPath: p[1],
                    label: p[2],
                    connected: p[3] == "yes",
                    fsType: p[4],
                    freeBytes: Int64(p[5]) ?? 0,
                    totalBytes: Int64(p[6]) ?? 0,
                    isBuiltIn: p[7] == "yes",
                    isExternal: p[8] == "yes"
                ))
            }
            var drives: [ExternalDriveInfo] = []
            for line in Self.capture("steam.sh", ["drives"]).split(separator: "\n") {
                let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard p.count >= 6 else { continue }
                drives.append(ExternalDriveInfo(
                    letter: p[0],
                    mountPoint: p[1],
                    name: p[2],
                    fsType: p[3],
                    freeBytes: Int64(p[4]) ?? 0,
                    totalBytes: Int64(p[5]) ?? 0
                ))
            }
            let finalLibs = libs, finalDrives = drives
            await MainActor.run {
                self.steamStorageRefreshing = false
                if self.steamStorage != finalLibs { self.steamStorage = finalLibs }
                if self.externalDrives != finalDrives { self.externalDrives = finalDrives }
            }
        }
    }
    /// Checks volume writability and format before registering an external drive.
    /// Returns false if read-only (e.g. NTFS) or if the user cancels on a non-APFS warning.
    private func confirmWritableDrive(_ url: URL, forBattleNet: Bool = false) -> Bool {
        let vals = try? url.resourceValues(forKeys: [
            .volumeIsReadOnlyKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeSupportsFileCloningKey,
        ])
        let fmt = vals?.volumeLocalizedFormatDescription ?? ""
        if vals?.volumeIsReadOnly == true {
            let alert = NSAlert()
            alert.alertStyle = .warning
            if fmt.localizedCaseInsensitiveContains("ntfs") {
                alert.messageText = "This drive is formatted as NTFS (read-only on macOS)"
                alert.informativeText = "macOS cannot write to NTFS drives natively, so games cannot be downloaded or saved on it.\n\nFormat the drive as APFS in Disk Utility (back up your files first) or choose an APFS / exFAT drive."
            } else {
                alert.messageText = "This drive is read-only"
                alert.informativeText = "Siliconium cannot install games on a read-only volume. Choose a writable drive formatted as APFS or exFAT."
            }
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return false
        }
        if vals?.volumeSupportsFileCloning == false {
            let alert = NSAlert()
            alert.alertStyle = .informational
            let fmtLabel = fmt.isEmpty ? "a non-APFS format" : fmt
            alert.messageText = "This drive uses \(fmtLabel)"
            alert.informativeText = forBattleNet
                ? "Battle.net games work on \(fmtLabel), though APFS is faster and more reliable on macOS.\n\nDo you want to use this drive?"
                : "Steam games, Plutonium, IW4X, BOIII, IW7-Mod, Horizon MW and Offline campaigns work on \(fmtLabel), though APFS is faster and recommended on Mac (and is required for Black Ops III Mod Tools).\n\nDo you want to use this drive?"
            alert.addButton(withTitle: "Use This Drive")
            alert.addButton(withTitle: "Cancel")
            return alert.runModal() == .alertFirstButtonReturn
        }
        return true
    }
    private func defaultVolumesDirectoryURL() -> URL {
        if let first = externalDrives.first ?? battlenetDrives.first {
            return URL(fileURLWithPath: first.mountPoint)
        }
        let volumes = URL(fileURLWithPath: "/Volumes")
        return FileManager.default.fileExists(atPath: volumes.path)
            ? volumes
            : FileManager.default.homeDirectoryForCurrentUser
    }
    func chooseAndAddSteamLibrary(startingAt initialURL: URL? = nil) {
        guard running == nil, progress == nil, !loggingOutSteam else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = initialURL ?? defaultVolumesDirectoryURL()
        panel.prompt = "Add to Steam"
        panel.message = "Choose your external drive or an existing SteamLibrary folder. Siliconium maps it automatically so Steam can install and detect your games there."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard confirmWritableDrive(url) else { return }
        runAddSteamLibrary(url)
    }
    func addConnectedDriveToSteam(_ drive: ExternalDriveInfo) {
        guard running == nil, progress == nil, !loggingOutSteam else { return }
        let url = URL(fileURLWithPath: drive.mountPoint)
        guard confirmWritableDrive(url) else { return }
        if !FileManager.default.isWritableFile(atPath: url.path) {
            // macOS may need an explicit Finder grant for this removable volume
            chooseAndAddSteamLibrary(startingAt: url)
            return
        }
        runAddSteamLibrary(url)
    }
    private func runAddSteamLibrary(_ url: URL) {
        let name = url.lastPathComponent
        runScript("steam.sh", ["add-library", url.path], title: "Adding \(name) to Steam") { [weak self] in
            guard let self else { return }
            self.refreshSteamLibrary()
            self.detectSteamDownloads()
            if self.error == nil {
                self.showToast("Added \(name) to Steam storage")
            }
        }
    }
    func removeSteamLibrary(_ lib: SteamStorageLibrary) {
        guard running == nil, progress == nil, !loggingOutSteam, !lib.isBuiltIn else { return }
        runScript("steam.sh", ["remove-library", lib.winPath], title: "Updating Steam storage") { [weak self] in
            guard let self else { return }
            self.refreshSteamLibrary()
            if self.error == nil {
                self.showToast("Removed \(lib.label) from Steam (files kept)")
            }
        }
    }
    func setupSteam() {
        guard !loggingOutSteam, progress == nil else { return }
        runScript("steam.sh", ["setup"], title: "Installing Steam for Windows") { [weak self] in self?.refreshSteamLibrary() }
    }
    var hasActiveSteamDownload: Bool {
        !steamDownloadLaunching.isEmpty ||
            !steamDownloadCancelling.isEmpty ||
            steamLibrary.values.contains { entry in
                entry.state == "downloading" || entry.tools.values.contains("downloading")
            }
    }
    var canOpenSteam: Bool {
        engineInstalled && !openingSteam && !openingSteamConsole && !loggingOutSteam && progress == nil
    }
    var canOpenSteamConsole: Bool {
        engineInstalled && !openingSteam && !openingSteamConsole && !loggingOutSteam && progress == nil
    }
    nonisolated static func canOpenSteamStoreOrWorkshopState(
        engineInstalled: Bool,
        openingSteam: Bool,
        openingSteamConsole: Bool,
        loggingOutSteam: Bool,
        hasProgress: Bool
    ) -> Bool {
        engineInstalled && !openingSteam && !openingSteamConsole && !loggingOutSteam && !hasProgress
    }

    var canOpenSteamStoreOrWorkshop: Bool {
        Self.canOpenSteamStoreOrWorkshopState(
            engineInstalled: engineInstalled,
            openingSteam: openingSteam,
            openingSteamConsole: openingSteamConsole,
            loggingOutSteam: loggingOutSteam,
            hasProgress: progress != nil
        )
    }
    func openSteamLibrary() {
        guard canOpenSteam else { return }
        openingSteam = true
        runScript("steam.sh", ["open"], title: nil) { [weak self] in
            self?.openingSteam = false
            self?.refreshSteamLibrary()
        }
    }
    func openSteamConsole() {
        guard canOpenSteamConsole else { return }
        openingSteamConsole = true
        runScript("steam.sh", ["open-console"], title: "Opening Steam Console...") { [weak self] in
            self?.openingSteamConsole = false
            self?.refreshSteamLibrary()
        }
    }
    var canQuitSteam: Bool {
        running == nil && !bo2SessionActive && progress == nil &&
            !openingSteam && !openingSteamConsole && !loggingOutSteam &&
            steamActionCount == 0 &&
            steamDownloadLaunching.isEmpty && steamDownloadCancelling.isEmpty &&
            !mw3DownloadActive
    }
    nonisolated static func canLogOutSteamState(
        engineInstalled: Bool,
        hasRunningGame: Bool,
        bo2SessionActive: Bool,
        hasProgress: Bool,
        openingSteam: Bool,
        openingSteamConsole: Bool,
        loggingOutSteam: Bool,
        steamActionCount: Int,
        steamLibraryRefreshFailed: Bool,
        hasActiveSteamDownload: Bool,
        mw3DownloadActive: Bool
    ) -> Bool {
        engineInstalled && !hasRunningGame && !bo2SessionActive && !hasProgress &&
            !openingSteam && !openingSteamConsole && !loggingOutSteam &&
            steamActionCount == 0 && !steamLibraryRefreshFailed &&
            !hasActiveSteamDownload && !mw3DownloadActive
    }

    var canLogOutSteam: Bool {
        Self.canLogOutSteamState(
            engineInstalled: engineInstalled,
            hasRunningGame: running != nil,
            bo2SessionActive: bo2SessionActive,
            hasProgress: progress != nil,
            openingSteam: openingSteam,
            openingSteamConsole: openingSteamConsole,
            loggingOutSteam: loggingOutSteam,
            steamActionCount: steamActionCount,
            steamLibraryRefreshFailed: steamLibraryRefreshFailed,
            hasActiveSteamDownload: hasActiveSteamDownload,
            mw3DownloadActive: mw3DownloadActive
        )
    }
    func logOutSteam() {
        guard canLogOutSteam else { return }
        self.error = nil
        loggingOutSteam = true
        runScript("steam.sh", ["logout"], title: "Logging out of Steam...") { [weak self] in
            guard let self else { return }
            self.loggingOutSteam = false
            self.refreshSteamLibrary()
            self.refreshMW3Status()
            if self.error == nil {
                self.showToast("Logged out of Steam")
            }
        }
    }
    func quitSteam() {
        guard canQuitSteam else { return }
        runScript("steam.sh", ["quit"], title: "Closing Steam for Windows") { [weak self] in
            self?.refreshSteamLibrary()
        }
    }
    func syncSteamOwnership() {
        guard !loggingOutSteam, !openingSteam, !openingSteamConsole, running == nil, progress == nil else { return }
        runScript("steam.sh", ["sync-ownership"], title: "Syncing Steam library") { [weak self] in
            self?.refreshSteamLibrary()
        }
    }
    func downloadSteamGame(_ id: String) {
        guard !loggingOutSteam else { return }
        if id == "bo7" {
            refreshBO7Status()
            showBO7DownloadSheet = true
            return
        }
        guard !steamDownloadLaunching.contains(id) else { return }
        let name = SteamTitle.catalog.first { $0.id == id }?.title ?? id.uppercased()
        steamDownloadLaunching.insert(id)
        runScript("steam.sh", ["download", id], title: "Opening Steam for \(name)…", trackSteamKey: id) { [weak self] in
            self?.steamDownloadProcesses.removeValue(forKey: id)
            self?.steamDownloadLaunching.remove(id)
            self?.refreshSteamLibrary()
        }
    }
    func cancelSteamDownload(_ id: String) {
        if id == "bo7" {
            cancelBO7Download()
            return
        }
        guard !loggingOutSteam else { return }
        // If still waiting for Steam to open / launch the install dialog, terminate immediately.
        if let proc = steamDownloadProcesses.removeValue(forKey: id) {
            proc.terminate()
            steamDownloadLaunching.remove(id)
            progress = nil
            showToast("Cancelled opening Steam download")
            refreshSteamLibrary()
            return
        }
        guard !steamDownloadCancelling.contains(id), running == nil, progress == nil else { return }
        let baseId = id.hasSuffix(":tool") ? String(id.dropLast(5)) : id
        let name = SteamTitle.catalog.first { $0.id == baseId }?.title ?? baseId.uppercased()
        steamDownloadCancelling.insert(id)
        runScript("steam.sh", ["cancel-download", id], title: "Cancelling \(name) download…") { [weak self] in
            self?.steamDownloadCancelling.remove(id)
            self?.refreshSteamLibrary()
            if self?.error == nil {
                self?.showToast("Cancelled \(name) download")
            }
        }
    }
    func playSteam(_ title: SteamTitle, _ mode: SteamTitle.Mode, modOverride: String? = nil) {
        if title.isBO7Kronos {
            playBO7Kronos()
            return
        }
        guard progress == nil, running == nil, !loggingOutSteam else { return }
        if title.id == "mw19", !iw8RuntimeReady(warzone: false, steamMW19: true) {
            let msg = iw8Runtime(warzone: false, steamMW19: true) == .needsGPTK4
                ? "Import Apple Game Porting Toolkit 4 (D3DMetal 4) in Modern Warfare Settings first."
                : "Rosetta 2 is required for Call of Duty: Modern Warfare."
            failDirectLaunch(msg, goTo: .steam)
            return
        }
        let selection = modOverride ?? steamMod(title)?.id
        if let reason = SteamTitle.modeRestriction(title.id, mode.id, fix: selection) {
            failDirectLaunch(reason, goTo: .steam)
            return
        }
        let effectiveModId = SteamTitle.launchFix(title.id, mode.id, fix: selection)
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil, !self.loggingOutSteam else { return }
            let usesCBLauncher = title.id == "iw" && effectiveModId == "iw7mod"
            self.running = usesCBLauncher ? .iw7mod : .steam
            self.settings["LAST_GAME"] = self.running?.rawValue
            self.settings.save()
            self.beginDiscordActivity(forID: title.id, fallback: title.title)
            var env: [String: String] = [:]
            if modOverride != nil || title.id == "cod1" {
                env["STEAM_MOD_\(title.id.uppercased())"] = effectiveModId ?? "none"
            }
            if title.id == "waw", mode.id == "sp", effectiveModId == "iwpad" {
                env["WAW_IWPAD_ICONS"] = BluetoothControllerAccess.wawButtonIcons(preference: self.settings["WAW_IWPAD_ICONS"])
            }
            if title.id == "mw19" {
                self.runScript("launch.sh", ["steam", "mw19-play"], title: "Opening Call of Duty: Modern Warfare…", env: env,
                          gameWindow: .init(executable: "ModernWarfare.exe", isMW19Native: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.refreshSteamLibrary()
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            let steamFolderURL = self.steamLibrary[title.id]
                .flatMap { $0.folder.isEmpty ? nil : URL(fileURLWithPath: $0.folder) }
            let exe = Self.watchedClassicExecutable(titleId: title.id, modeId: mode.id,
                                                    modId: effectiveModId, fallbackExe: mode.exe,
                                                    in: steamFolderURL)
            self.runScript("launch.sh", ["steam", "\(title.id)-\(mode.id)"], title: "Loading…", env: env,
                      gameWindow: .init(executable: exe, acceptsFullscreenWindows: title.id == "ghosts" || title.id == "aw" || title.id == "iw" || title.id == "mwr",
                                        acceptsRaisedWindows: title.id == "cod1" || title.id == "uo" || title.id == "cod2" || title.id == "wwii")) { [weak self] in
                self?.running = nil
                if usesCBLauncher { self?.refreshCBLauncherStatus() }
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: title.id, settings: settings.values)
        if requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
            return
        }
        launch()
    }
    func downloadAllSteamGames() {
        guard !loggingOutSteam, progress == nil else { return }
        runScript("steam.sh", ["download-all"], title: "Asking Steam to download every game") { [weak self] in
            self?.refreshSteamLibrary()
        }
    }
    func openSteamStore(_ id: String) {
        guard canOpenSteamStoreOrWorkshop else { return }
        steamActionCount += 1
        runScript("steam.sh", ["store", id], title: nil) { [weak self] in
            self?.steamActionCount = max(0, (self?.steamActionCount ?? 1) - 1)
        }
    }
    func downloadSteamTool(_ id: String) {
        guard !loggingOutSteam else { return }
        let key = "\(id):tool"
        guard !steamDownloadLaunching.contains(key) else { return }
        steamDownloadLaunching.insert(key)
        runScript("steam.sh", ["download-tool", id], title: "Opening Steam for Mod Tools…", trackSteamKey: key) { [weak self] in
            self?.steamDownloadProcesses.removeValue(forKey: key)
            self?.steamDownloadLaunching.remove(key)
            self?.refreshSteamLibrary()
        }
    }
    func openBO3ModTools() {
        guard progress == nil, running == nil, !loggingOutSteam else { return }
        running = .steam
        settings["LAST_GAME"] = Game.steam.rawValue
        settings.save()
        beginDiscordActivity(forID: "bo3")
        runScript("bo3-modtools.sh", ["start"], title: "Opening Mod Tools…",
                  gameWindow: .init(executable: "modlauncher.exe")) { [weak self] in
            self?.running = nil
            self?.finishDirectLaunchIfNeeded()
        }
    }
    func showBO3ModToolsWork() {
        runScript("bo3-modtools.sh", ["work", "--reveal"], title: nil)
    }
    func openSteamWorkshop(_ id: String) {
        guard canOpenSteamStoreOrWorkshop else { return }
        steamActionCount += 1
        runScript("steam.sh", ["workshop", id], title: nil) { [weak self] in
            self?.steamActionCount = max(0, (self?.steamActionCount ?? 1) - 1)
        }
    }
    func openInLinkedGame(_ game: Game, _ steamFolder: String) {
        if let key = game.folderKey, let current = settings[key], !current.isEmpty,
           gameFolderProblem(game, URL(fileURLWithPath: current)) == nil {
            goTo = game.usesPlutonium ? .plutonium : game
            return
        }
        useSteamFolder(game, steamFolder)
    }
    /// Games downloaded in the Steam Library or chosen in Your Own Game Files
    /// that a client tab plays are linked automatically when that client has no
    /// usable folder of its own; an explicitly chosen folder stays.
    func detectSteamDownloads() {
        detectOwnFoldersForClients()
        let clients: [String: Game] = ["311210": .boiii, "10190": .iw4, "7940": .cod4x,
                                      "292730": .iw7mod, "393100": .horizonmw]
        let current = settings
        Task.detached(priority: .utility) {
            let ids = clients.keys.sorted()
            let output = Self.capture("steam.sh", ["detect"] + ids)
            var changes = [String: String]()
            for line in output.split(separator: "\n") {
                let fields = line.split(separator: "|", maxSplits: 1).map(String.init)
                guard fields.count == 2, fields[1].hasPrefix("/") else { continue }
                let id = fields[0], path = fields[1]
                let candidate = URL(fileURLWithPath: path)
                if let game = clients[id], let key = game.folderKey {
                    if let old = current[key], !old.isEmpty,
                       Self.checkGameFolderProblem(game, URL(fileURLWithPath: old)) == nil { continue }
                    if Self.checkGameFolderProblem(game, candidate) == nil { changes[key] = path }
                }
            }
            guard !changes.isEmpty else { return }
            let validated = changes
            await MainActor.run {
                // A choice made while the drive was being checked always wins.
                var next = self.settings
                for (key, path) in validated where next[key] == current[key] { next[key] = path }
                guard next != self.settings else { return }
                self.settings = next
                next.save()
                self.refreshStatusSnapshot()
                self.refreshToken += 1
            }
        }
    }

    /// Automatically links Your Own Game Files folders to IW4X (MW2), CoD4X
    /// (CoD 4), Horizon MW (MWR), and Plutonium (WaW 1.7, BO2 & 32-bit MW3)
    /// when those clients do not already have a usable folder set.
    func detectOwnFoldersForClients() {
        let currentSettings = settings
        Task.detached(priority: .utility) {
            let pairs: [(String, Game)] = [("waw", .waw), ("mw2", .iw4), ("cod4", .cod4x), ("bo2", .bo2), ("mw3", .iw5), ("mwr", .horizonmw)]
            var updates: [(String, String)] = []
            for (ownId, client) in pairs {
                guard let title = OwnGameTitle.catalog.first(where: { $0.id == ownId }),
                      let key = client.folderKey else { continue }
                let ownPath = [title.folderKey, title.legacyFolderKey]
                    .compactMap { $0 }.compactMap { currentSettings[$0] }.first { !$0.isEmpty }
                guard let ownPath else { continue }
                let ownDir = URL(fileURLWithPath: ownPath)
                guard Self.checkOwnFolderProblem(title, ownDir) == nil else { continue }
                if let current = currentSettings[key], !current.isEmpty,
                   Self.checkGameFolderProblem(client, URL(fileURLWithPath: current)) == nil { continue }
                guard Self.checkGameFolderProblem(client, ownDir) == nil else { continue }
                // Plutonium T4 requires World at War patch 1.7 (main/iw_27.iwd); never
                // auto-link an unpatched retail 1.0 folder into Plutonium.
                if client == .waw {
                    guard let mainDir = Self.resolveEntryCaseInsensitive("main", in: ownDir, directory: true),
                          Self.resolveEntryCaseInsensitive("iw_27.iwd", in: mainDir) != nil else { continue }
                }
                updates.append((key, ownDir.path))
            }
            guard !updates.isEmpty else { return }
            let finalUpdates = updates
            await MainActor.run {
                var changed = false
                for (k, v) in finalUpdates {
                    if self.settings[k] == nil || self.settings[k]?.isEmpty == true {
                        self.settings[k] = v
                        changed = true
                    }
                }
                if changed {
                    self.settings.save()
                    self.refreshStatusSnapshot()
                    self.refreshToken += 1
                }
            }
        }
    }
    func folderIsSteamLibrary(_ game: Game) -> Bool {
        guard let path = folder(for: game)?.path else { return false }
        if path.contains("/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/") { return true }
        let lc = path.lowercased()
        if lc.contains("/steamapps/common/") {
            if steamStorage.isEmpty { return true }
            return steamStorage.contains { !$0.macPath.isEmpty && path.hasPrefix($0.macPath + "/") }
        }
        return false
    }
    func useSteamFolder(_ game: Game, _ path: String) {
        guard let key = game.folderKey, !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        if let problem = gameFolderProblem(game, url) { error = problem; return }
        saveFolder(url, for: game, key: key)
        goTo = game.usesPlutonium ? .plutonium : game
    }

    /// Jumps to the Horizon MW tab from "Your Own Game Files" -> Multiplayer (HMW).
    /// If HMW_DIR is not yet configured and the own-files MWR folder also has
    /// Multiplayer files (h1_mp64_ship.exe), links it automatically; otherwise
    /// still navigates straight to the Horizon MW tab (SP and MP often live in
    /// separate folders).
    func openHorizonMW(fromOwnFolder path: String?) {
        if let path, !path.isEmpty,
           (settings["HMW_DIR"]?.isEmpty ?? true) || !folderUsable(for: .horizonmw) {
            let url = URL(fileURLWithPath: path)
            if gameFolderProblem(.horizonmw, url) == nil {
                settings["HMW_DIR"] = url.path
                settings.save()
                snapshot.folders[.horizonmw] = url
                snapshot.folderProblems[.horizonmw] = nil
                refreshStatusSnapshot()
                refreshToken += 1
            }
        }
        goTo = .horizonmw
    }

    /// Opens the latest HMW Launcher 2.x (pre-pointed at HMW_DIR) so players
    /// can install, update, verify or launch Horizon MW directly (like BOIII).
    func openHMWLauncher(forceUpdate: Bool = false) {
        guard progress == nil, running == nil else { return }
        running = .horizonmw
        settings["LAST_GAME"] = Game.horizonmw.rawValue
        settings.save()
        if !forceUpdate { beginDiscordActivity(forID: "horizonmw") }
        let mode = forceUpdate ? "update" : "launcher"
        let title = forceUpdate ? "Updating HMW Launcher…" : "Opening HMW Launcher…"
        runScript("launch.sh", ["horizonmw", mode], title: title,
                  gameWindow: .init(executable: "HMW Launcher.exe")) { [weak self] in
            self?.running = nil
            self?.refreshStatusSnapshot()
            self?.finishDirectLaunchIfNeeded()
        }
    }

    // MARK: CB Servers Launcher (IW7-Mod)

    enum CBLauncherUpdateState: Equatable {
        case idle
        case checking
        case upToDate
        case updateAvailable
        case updating
        case notInstalled
        case error(String)
    }

    @Published var cbLauncherInstalled = false
    @Published var cbLauncherRunning = false
    @Published var cbLauncherBusy = false
    @Published var cbLauncherUpdateState: CBLauncherUpdateState = .idle
    @Published var cbLauncherStatusNote: String? = nil
    private var cbLauncherWatcherTask: Task<Void, Never>?

    nonisolated private static func runCBScript(_ script: String, _ args: [String], onProgress: (@Sendable (String) -> Void)? = nil) -> (status: Int32, output: String, error: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Paths.kit.appendingPathComponent(script).path] + args
        var env = Paths.processEnvironment()
        env["SILICONIUM_HOME"] = Paths.home.path
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        let outBox = LockedData(), errBox = LockedData()
        outPipe.fileHandleForReading.readabilityHandler = { fh in
            let chunk = fh.availableData
            guard !chunk.isEmpty else { return }
            outBox.append(chunk)
            if let onProgress, let text = String(data: chunk, encoding: .utf8) {
                for line in text.split(separator: "\n") {
                    if line.hasPrefix("==> ") {
                        onProgress(String(line.dropFirst(4)))
                    }
                }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { fh in
            let chunk = fh.availableData
            guard !chunk.isEmpty else { return }
            errBox.append(chunk)
        }
        do { try p.run() } catch {
            return (1, "", error.localizedDescription)
        }
        p.waitUntilExit()
        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        outBox.append(outPipe.fileHandleForReading.readDataToEndOfFile())
        errBox.append(errPipe.fileHandleForReading.readDataToEndOfFile())
        let outStr = String(data: outBox.data, encoding: .utf8) ?? ""
        let errStr = String(data: errBox.data, encoding: .utf8) ?? ""
        return (p.terminationStatus, outStr, errStr)
    }

    private final class LockedData: @unchecked Sendable {
        private let lock = NSLock()
        private var buf = Data()
        func append(_ d: Data) { lock.lock(); buf.append(d); lock.unlock() }
        var data: Data { lock.lock(); defer { lock.unlock() }; return buf }
    }

    nonisolated private static func parseKeyValues(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                out[String(parts[0])] = String(parts[1])
            }
        }
        return out
    }

    nonisolated private static func extractCBError(_ err: String, fallback: String) -> String {
        for line in err.split(separator: "\n").reversed() {
            if line.hasPrefix("ERROR: ") {
                return String(line.dropFirst(7))
            }
        }
        let trimmed = err.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    func refreshCBLauncherStatus(autoCheckUpdates: Bool = false) {
        Task.detached(priority: .utility) {
            let res = Self.runCBScript("tools/cblauncher.sh", ["status"])
            let kv = Self.parseKeyValues(res.output)
            let installed = kv["installed"] == "1"
            let running = kv["running"] == "1"
            await MainActor.run {
                self.cbLauncherInstalled = installed
                self.cbLauncherRunning = running
                if running { self.startCBLauncherWatcher() }
                if autoCheckUpdates && installed && self.cbLauncherUpdateState == .idle && !self.cbLauncherBusy {
                    self.checkCBLauncherUpdates(manual: false)
                }
            }
        }
    }

    private func startCBLauncherWatcher() {
        cbLauncherWatcherTask?.cancel()
        cbLauncherWatcherTask = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                let res = Self.runCBScript("tools/cblauncher.sh", ["status"])
                let kv = Self.parseKeyValues(res.output)
                let stillRunning = kv["running"] == "1"
                let installed = kv["installed"] == "1"
                await MainActor.run {
                    self.cbLauncherInstalled = installed
                    self.cbLauncherRunning = stillRunning
                }
                if !stillRunning { break }
            }
        }
    }

    /// Open CB Launcher independently (or bring its existing window to the front).
    /// Safe to invoke before, during, or without launching Infinite Warfare.
    func openCBLauncher() {
        guard !cbLauncherBusy else {
            if isDirectLaunchSession {
                dismissDirectLaunchHUD()
                finishDirectLaunchIfNeeded()
            }
            return
        }
        cbLauncherBusy = true
        let initialNote = cbLauncherRunning ? "Bringing CB Launcher to front…" : "Opening CB Launcher…"
        cbLauncherStatusNote = initialNote
        directLaunchHUDModel?.status = initialNote
        if case .error = cbLauncherUpdateState { cbLauncherUpdateState = .idle }
        Task.detached {
            let res = Self.runCBScript("launch.sh", ["iw7mod", "launcher"]) { msg in
                Task { @MainActor in
                    self.cbLauncherStatusNote = msg
                    self.directLaunchHUDModel?.status = msg
                }
            }
            let statusRes = Self.runCBScript("tools/cblauncher.sh", ["status"])
            let kv = Self.parseKeyValues(statusRes.output)
            let installed = kv["installed"] == "1"
            let running = kv["running"] == "1"
            await MainActor.run {
                self.cbLauncherBusy = false
                self.cbLauncherInstalled = installed
                self.cbLauncherRunning = running
                if res.status == 0 {
                    self.cbLauncherStatusNote = nil
                    if self.cbLauncherUpdateState == .notInstalled {
                        self.cbLauncherUpdateState = .upToDate
                    }
                    if running { self.startCBLauncherWatcher() }
                    if self.isDirectLaunchSession {
                        self.dismissDirectLaunchHUD()
                        self.finishDirectLaunchIfNeeded()
                    }
                } else {
                    let msg = Self.extractCBError(res.error, fallback: "Could not open CB Launcher.")
                    self.cbLauncherUpdateState = .error(msg)
                    self.cbLauncherStatusNote = msg
                    if self.isDirectLaunchSession {
                        self.failDirectLaunch(msg, goTo: .iw7mod)
                    }
                }
            }
        }
    }

    /// Check CBServers' official manifest (cb-launcher.json) for a newer CB Launcher build.
    func checkCBLauncherUpdates(manual: Bool) {
        guard !cbLauncherBusy else { return }
        if manual {
            cbLauncherUpdateState = .checking
            cbLauncherStatusNote = "Checking CB Servers for CB Launcher updates…"
        }
        Task.detached(priority: manual ? .userInitiated : .utility) {
            let res = Self.runCBScript("tools/cblauncher.sh", ["check"])
            let kv = Self.parseKeyValues(res.output)
            let stateStr = kv["state"] ?? "offline"
            let installed = kv["installed"] == "1"
            let running = kv["running"] == "1"
            await MainActor.run {
                self.cbLauncherInstalled = installed
                self.cbLauncherRunning = running
                if running { self.startCBLauncherWatcher() }
                switch stateStr {
                case "up-to-date":
                    self.cbLauncherUpdateState = .upToDate
                    if manual { self.cbLauncherStatusNote = "CB Launcher is up to date." }
                case "update-available":
                    self.cbLauncherUpdateState = .updateAvailable
                    self.cbLauncherStatusNote = "A newer CB Launcher version is available."
                case "not-installed":
                    self.cbLauncherUpdateState = .notInstalled
                    if manual { self.cbLauncherStatusNote = "CB Launcher is not installed yet. Click Open CB Launcher to install it." }
                default:
                    if manual {
                        let msg = "Could not reach CB Servers to check for updates. Check your internet connection."
                        self.cbLauncherUpdateState = .error(msg)
                        self.cbLauncherStatusNote = msg
                    } else if self.cbLauncherUpdateState == .checking {
                        self.cbLauncherUpdateState = .idle
                    }
                }
            }
        }
    }

    /// Safely download, SHA-1 verify, and atomically update CB Launcher while
    /// preserving user accounts, friends, identity keys, and settings.
    func updateCBLauncher() {
        guard !cbLauncherBusy, running != .iw7mod else { return }
        let wasRunning = cbLauncherRunning
        cbLauncherBusy = true
        cbLauncherUpdateState = .updating
        cbLauncherStatusNote = "Downloading and verifying CB Launcher update…"
        Task.detached {
            let res = Self.runCBScript("launch.sh", ["iw7mod", "launcher-update"]) { msg in
                Task { @MainActor in self.cbLauncherStatusNote = msg }
            }
            let statusRes = Self.runCBScript("tools/cblauncher.sh", ["status"])
            let kv = Self.parseKeyValues(statusRes.output)
            let installed = kv["installed"] == "1"
            let running = kv["running"] == "1"
            await MainActor.run {
                self.cbLauncherBusy = false
                self.cbLauncherInstalled = installed
                self.cbLauncherRunning = running
                if res.status == 0 {
                    self.cbLauncherUpdateState = .upToDate
                    self.cbLauncherStatusNote = "CB Launcher updated. Accounts, friends, and settings were preserved."
                    if wasRunning { self.openCBLauncher() }
                } else {
                    let msg = Self.extractCBError(res.error, fallback: "CB Launcher update failed. Your existing installation was kept.")
                    self.cbLauncherUpdateState = .error(msg)
                    self.cbLauncherStatusNote = msg
                }
            }
        }
    }

    // MARK: Battle.net (battlenet.sh)

    @Published var battlenet: [String: String] = [:]
    @Published var battlenetLibrary: [String: (state: String, folder: String)] = [:]
    @Published var battlenetDrives: [ExternalDriveInfo] = []
    private var battleNetRefreshing = false
    private var battleNetDrivesRefreshing = false

    func refreshBattleNet() {
        guard !battleNetRefreshing else { return }
        battleNetRefreshing = true
        refreshBattleNetDrives()
        Task {
            await fetchBattleNetAsync()
            battleNetRefreshing = false
        }
    }
    func refreshBattleNetDrives() {
        guard !battleNetDrivesRefreshing else { return }
        battleNetDrivesRefreshing = true
        Task.detached(priority: .utility) {
            var drives: [ExternalDriveInfo] = []
            for line in Self.capture("battlenet.sh", ["drives"]).split(separator: "\n") {
                let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                guard p.count >= 6 else { continue }
                drives.append(ExternalDriveInfo(
                    letter: p[0],
                    mountPoint: p[1],
                    name: p[2],
                    fsType: p[3],
                    freeBytes: Int64(p[4]) ?? 0,
                    totalBytes: Int64(p[5]) ?? 0
                ))
            }
            let finalDrives = drives
            await MainActor.run {
                self.battleNetDrivesRefreshing = false
                if self.battlenetDrives != finalDrives { self.battlenetDrives = finalDrives }
            }
        }
    }
    func chooseAndMapBattleNetDrive(startingAt initialURL: URL? = nil) {
        guard running == nil, progress == nil else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = initialURL ?? defaultVolumesDirectoryURL()
        panel.prompt = "Map Drive"
        panel.message = "Choose your external drive so Battle.net sees it as a Windows drive (e.g. D:\\) when installing Black Ops 4 or MW2 Remastered."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard confirmWritableDrive(url, forBattleNet: true) else { return }
        let name = url.lastPathComponent
        runScript("battlenet.sh", ["map-drive", url.path], title: "Mapping \(name) for Battle.net") { [weak self] in
            guard let self else { return }
            self.refreshBattleNet()
            if self.error == nil {
                self.showToast("Mapped \(name) for Battle.net")
            }
        }
    }
    func setupBattleNet() {
        runScript("battlenet.sh", ["setup"], title: "Installing Battle.net") { [weak self] in self?.refreshBattleNet() }
    }
    func openBattleNet() { runScript("battlenet.sh", ["open"], title: nil) { [weak self] in self?.refreshBattleNet() } }
    func downloadBattleNetGame(_ id: String) {
        runScript("battlenet.sh", ["download", id], title: nil) { [weak self] in self?.refreshBattleNet() }
    }
    func playBattleNet(_ title: BattleNetTitle, modOverride: String? = nil) {
        guard progress == nil, running == nil else { return }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil else { return }
            self.running = .battlenet
            self.settings["LAST_GAME"] = Game.battlenet.rawValue
            self.settings.save()
            self.beginDiscordActivity(forID: title.id, fallback: title.title)
            var env: [String: String] = [:]
            let effectiveModId: String?
            if let modOverride {
                env["STEAM_MOD_\(title.id.uppercased())"] = modOverride
                effectiveModId = modOverride == "none" ? nil : modOverride
            } else {
                effectiveModId = self.bnetMod(title)?.id
            }
            let exe = (title.id == "mw2r" && effectiveModId == "h2mod") ? "h2-mod.exe" : title.exe
            self.runScript("launch.sh", ["battlenet", title.id], title: "Loading…", env: env,
                      gameWindow: .init(executable: exe, acceptsFullscreenWindows: true)) { [weak self] in
                self?.running = nil
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: title.id, settings: settings.values)
        if requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
            return
        }
        launch()
    }

    // MARK: Your Own Game Files (Offline)

    nonisolated private static func resolveEntryCaseInsensitive(_ name: String, in url: URL, directory: Bool = false) -> URL? {
        let fm = FileManager.default
        let direct = url.appendingPathComponent(name)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: direct.path, isDirectory: &isDir),
           (directory ? isDir.boolValue : !isDir.boolValue) {
            return direct
        }
        if name.contains("/") {
            let parts = name.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { return nil }
            var current = url
            for part in parts.dropLast() {
                guard let next = resolveEntryCaseInsensitive(part, in: current, directory: true) else { return nil }
                current = next
            }
            return resolveEntryCaseInsensitive(parts.last!, in: current, directory: directory)
        }
        let target = name.lowercased()
        guard let entries = try? fm.contentsOfDirectory(atPath: url.path) else { return nil }
        for entry in entries where entry.lowercased() == target {
            let candidate = url.appendingPathComponent(entry)
            if fm.fileExists(atPath: candidate.path, isDirectory: &isDir),
               (directory ? isDir.boolValue : !isDir.boolValue) {
                return candidate
            }
        }
        return nil
    }

    nonisolated static func watchedClassicExecutable(titleId: String, modeId: String,
                                                     modId: String?, fallbackExe: String,
                                                     in folder: URL?) -> String {
        if titleId == "mw2r" { return "h2-mod.exe" }
        switch (titleId, modeId, modId) {
        case ("iw", _, "iw7mod"): return "iw7-mod.exe"
        case ("cod4", "sp", "iw3spmod"): return "iw3sp_mod.exe"
        case ("bo2", "sp", "t6spmod"): return "T6SP-Mod.exe"
        case ("mw3", "sp", "iwpad"):
            if let folder, resolveEntryCaseInsensitive("iw5-mod.exe", in: folder) != nil {
                return "iw5-mod.exe"
            }
        case ("mw2", "sp", "iwpad"), ("mw2", "sp", "mw2enhanced_iwpad"):
            if let folder, resolveEntryCaseInsensitive("iw4x-sp.exe", in: folder) != nil {
                return "iw4x-sp.exe"
            }
        default: break
        }
        return fallbackExe
    }

    nonisolated static func resolveOwnExecutable(_ title: OwnGameTitle, in url: URL) -> String? {
        for candidate in title.candidateExes {
            if let found = resolveEntryCaseInsensitive(candidate, in: url) {
                return found.lastPathComponent
            }
        }
        return nil
    }

    /// Checks whether the campaign executable in `folder` matches a PE build
    /// supported by IW-Pad v0.1.3 (TimeDateStamp + SizeOfImage, or Siliconium's
    /// 32-bit auto-scanner for MW3 and World at War 1.0–1.7), mirroring
    /// `steam_mod_iwpad_check` in `kit/tools/steam-mods.sh`. Returns `nil` when
    /// compatible (or not applicable), or a user-facing explanation when IW-Pad
    /// cannot hook this executable.
    nonisolated static func iwPadIncompatibilityMessage(for gameId: String, in folder: URL) -> String? {
        guard gameId == "cod1" || gameId == "uo" || gameId == "cod2" || gameId == "waw" || gameId == "mw2" || gameId == "mw3" else { return nil }
        if gameId == "waw" {
            guard let exeURL = resolveEntryCaseInsensitive("CoDWaW.exe", in: folder),
                  let fh = try? FileHandle(forReadingFrom: exeURL) else { return nil }
            defer { try? fh.close() }
            guard let hdr = try? fh.read(upToCount: 4096), hdr.count >= 64,
                  hdr[0] == 0x4D, hdr[1] == 0x5A else { return nil }
            let peOff = Int(hdr[60]) | (Int(hdr[61]) << 8) | (Int(hdr[62]) << 16) | (Int(hdr[63]) << 24)
            guard peOff >= 0, peOff + 26 <= hdr.count,
                  hdr[peOff] == 0x50, hdr[peOff + 1] == 0x45,
                  hdr[peOff + 2] == 0, hdr[peOff + 3] == 0 else { return nil }
            let magic = UInt16(hdr[peOff + 24]) | (UInt16(hdr[peOff + 25]) << 8)
            guard magic == 0x010B else {
                return "IW-Pad only supports 32-bit World at War executables. Siliconium will fall back to its controller mapper."
            }
            return nil
        }
        if gameId == "mw3", resolveEntryCaseInsensitive("iw5-mod.exe", in: folder) != nil { return nil }
        if gameId == "mw2", resolveEntryCaseInsensitive("iw4x-sp.exe", in: folder) != nil { return nil }
        let exeURL: URL?
        switch gameId {
        case "cod1": exeURL = resolveEntryCaseInsensitive("CoDSP.exe", in: folder)
        case "uo":   exeURL = resolveEntryCaseInsensitive("CoDUOSP.exe", in: folder)
        case "cod2": exeURL = resolveEntryCaseInsensitive("CoD2SP_s.exe", in: folder) ?? resolveEntryCaseInsensitive("CoD2SP.exe", in: folder)
        case "mw3":  exeURL = resolveEntryCaseInsensitive("iw5sp.exe", in: folder)
        default:     exeURL = resolveEntryCaseInsensitive("iw4sp.exe", in: folder)
        }
        guard let exeURL,
              let fh = try? FileHandle(forReadingFrom: exeURL) else { return nil }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 4096), data.count >= 64,
              data[0] == 0x4D, data[1] == 0x5A else { return nil }
        let peOff = Int(data[60]) | (Int(data[61]) << 8) | (Int(data[62]) << 16) | (Int(data[63]) << 24)
        guard peOff >= 0, peOff + 24 + 60 <= data.count,
              data[peOff] == 0x50, data[peOff + 1] == 0x45,
              data[peOff + 2] == 0, data[peOff + 3] == 0 else { return nil }
        func readLE32(_ offset: Int) -> UInt32 {
            UInt32(data[offset])
                | (UInt32(data[offset + 1]) << 8)
                | (UInt32(data[offset + 2]) << 16)
                | (UInt32(data[offset + 3]) << 24)
        }
        let magic = UInt16(data[peOff + 24]) | (UInt16(data[peOff + 25]) << 8)
        let ts = readLE32(peOff + 8)
        let sz = readLE32(peOff + 24 + 56)
        let supported: Bool
        let needed: String
        switch gameId {
        case "cod1":
            supported = (ts == 0x3F80EABF && sz == 0x0146289E)
                     || (ts == 0x40443FDA && (sz == 0x01467000 || sz == 0x0146B000 || sz == 0x0146389E))
            needed = "Call of Duty 1.1 or 1.5 (Steam, CD, or Deluxe Edition)"
        case "uo":
            supported = ts == 0x412653F0 && (sz == 0x0452A000 || sz == 0x04524000)
            needed = "United Offensive 1.41 (Steam, CD, or Deluxe Edition)"
        case "cod2":
            supported = (ts == 0x442CA3F7 && (sz == 0x018CC000 || sz == 0x018CA000))
                     || (ts == 0x00564544 && sz == 0x018C4A46)
            needed = "Call of Duty 2 1.3 (Steam or patched 1.3)"
        case "mw3":
            // Steam x64 build + any 32-bit PE32 MW3 build (auto-detected at runtime by iw-pad32-auto.dll).
            supported = (ts == 0x6A743A58 && sz == 0x044BE000) || (magic == 0x010B)
            needed = "Steam 64-bit, any 32-bit build, or AlterWare iw5-mod"
        default:
            supported = (ts == 0x6AAAA257 && sz == 0x04942000)
                     || (ts == 0x4B7215E1 && sz == 0x02150000)
                     || (ts == 0x4AF4BDCC && sz == 0x02153000)
            needed = "Steam 64-bit, Steam 32-bit, or AlterWare iw4x-sp"
        }
        if supported { return nil }
        let hexTs = String(format: "%08x", ts)
        let hexSz = String(format: "%x", sz)
        return "IW-Pad v0.1.3 does not support this \(exeURL.lastPathComponent) build (0x\(hexTs) / 0x\(hexSz)) — requires \(needed). Siliconium will fall back to its controller mapper."
    }

    nonisolated static func checkOwnFolderProblem(_ title: OwnGameTitle, _ url: URL) -> String? {
        if title.id == "coldwar" {
            if url.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasPrefix(".MacPacker-") }) {
                return "Wait for extraction to finish, then choose the final Cold War folder."
            }
            guard resolveEntryCaseInsensitive("Data/data/data.000", in: url) != nil else {
                return "Choose the complete Cold War folder containing BlackOpsColdWar.exe and Data/data."
            }
        }
        if title.id == "bo6" {
            if url.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasPrefix(".MacPacker-") }) {
                return "Wait for extraction to finish, then choose the final Black Ops 6 folder."
            }
            guard resolveOwnExecutable(title, in: url) != nil else {
                return "That is not a Windows \(title.title) folder: \(title.mode.exe) is missing."
            }
            let hasMarker = resolveEntryCaseInsensitive("sp24/cod24.txt", in: url) != nil
                || resolveEntryCaseInsensitive("cod24.txt", in: url) != nil
                || resolveEntryCaseInsensitive("sp24/sp24a.xpak", in: url) != nil
                || resolveEntryCaseInsensitive("sp24a.xpak", in: url) != nil
                || resolveEntryCaseInsensitive("codhq24_shared.xpak", in: url) != nil
            guard hasMarker else {
                return "Choose the complete Black Ops 6 Campaign folder containing sp24/sp24-cod.exe and its BO6 data files."
            }
            return nil
        }
        if title.id == "mw4" {
            if url.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasPrefix(".MacPacker-") }) {
                return "Wait for extraction to finish, then choose the final Modern Warfare 4 folder."
            }
            guard resolveOwnExecutable(title, in: url) != nil else {
                return "That is not a Windows \(title.title) folder: \(title.mode.exe) is missing."
            }
            let hasMarker = resolveEntryCaseInsensitive("sp26/cod26.txt", in: url) != nil
                || resolveEntryCaseInsensitive("cod26.txt", in: url) != nil
                || resolveEntryCaseInsensitive("sp26/boot.ff", in: url) != nil
                || resolveEntryCaseInsensitive("boot.ff", in: url) != nil
                || resolveEntryCaseInsensitive("sp26/boot.xpak", in: url) != nil
                || resolveEntryCaseInsensitive("boot.xpak", in: url) != nil
                || resolveEntryCaseInsensitive("sp26/driverVersions.json", in: url) != nil
                || resolveEntryCaseInsensitive("driverVersions.json", in: url) != nil
                || resolveEntryCaseInsensitive("Randgrid.sys", in: url) != nil
            guard hasMarker else {
                return "Choose the complete Modern Warfare 4 folder containing sp26/sp26-cod.exe and its MW4 data files (cod26.txt or sp26/boot.ff)."
            }
            return nil
        }
        guard resolveOwnExecutable(title, in: url) != nil else {
            return "That is not a Windows \(title.title) folder: \(title.mode.exe) is missing."
        }
        return nil
    }

    func ownFolderProblem(_ title: OwnGameTitle, _ url: URL) -> String? {
        Self.checkOwnFolderProblem(title, url)
    }

    func ownFolder(for title: OwnGameTitle) -> URL? {
        snapshot.ownFolders[title.id]
    }

    func ownApplicableMods(_ title: OwnGameTitle) -> [SteamTitle.Mod] {
        if title.id == "cod1", let folder = ownFolder(for: title), !ownHasExecutable("CoDMP.exe", in: folder) {
            return title.mods.filter { $0.id == "iwpad" }
        }
        return title.mods
    }

    func ownMod(_ title: OwnGameTitle) -> SteamTitle.Mod? {
        let mods = ownApplicableMods(title)
        let key = "OWN_MOD_\(title.id.uppercased())"
        let raw = settings[key]
        if raw == "none" { return nil }
        let chosenId = raw ?? title.defaultModId
        guard let chosenId else { return nil }
        if title.id == "cod1", chosenId == "cod1plus_iwpad", !mods.contains(where: { $0.id == chosenId }) {
            return mods.first { $0.id == "iwpad" }
        }
        return mods.first { $0.id == chosenId }
    }

    func setOwnMod(_ title: OwnGameTitle, _ mod: SteamTitle.Mod?) {
        let key = "OWN_MOD_\(title.id.uppercased())"
        settings[key] = mod?.id ?? (title.defaultModId != nil ? "none" : nil)
        settings.save()
        refreshToken += 1
    }

    func chooseOwnFolder(for title: OwnGameTitle) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose your \(title.title) Windows folder containing \(title.mode.exe)."
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.directoryURL = ownFolder(for: title) ?? Paths.previewPickerFolder ?? downloads
        guard panel.runModal() == .OK, var url = panel.url else { return }
        if title.id == "mw4", url.lastPathComponent.lowercased() == "sp26" {
            let parent = url.deletingLastPathComponent()
            if Self.resolveEntryCaseInsensitive("Randgrid.sys", in: parent) != nil,
               ownFolderProblem(title, parent) == nil {
                url = parent
            }
        }
        if title.id == "bo6", url.lastPathComponent.lowercased() == "sp24" {
            let parent = url.deletingLastPathComponent()
            if (Self.resolveEntryCaseInsensitive("Randgrid.sys", in: parent) != nil
                || Self.resolveEntryCaseInsensitive("codhq24_shared.xpak", in: parent) != nil),
               ownFolderProblem(title, parent) == nil {
                url = parent
            }
        }
        if let problem = ownFolderProblem(title, url) {
            error = problem
            return
        }
        settings[title.folderKey] = url.path
        snapshot.ownFolders[title.id] = url
        // CoD 1 and United Offensive normally live in the same Windows folder:
        // if the chosen folder also contains the companion executable and that
        // slot is not configured yet, link it automatically for convenience.
        if title.id == "cod1" || title.id == "uo" {
            let siblingId = title.id == "cod1" ? "uo" : "cod1"
            if let sibling = OwnGameTitle.catalog.first(where: { $0.id == siblingId }),
               (settings[sibling.folderKey]?.isEmpty ?? true),
               ownFolderProblem(sibling, url) == nil {
                settings[sibling.folderKey] = url.path
                snapshot.ownFolders[sibling.id] = url
            }
        }
        settings.save()
        refreshStatusSnapshot()
        refreshToken += 1
        detectOwnFoldersForClients()
    }

    func forgetOwnFolder(for title: OwnGameTitle) {
        settings[title.folderKey] = nil
        if let legacy = title.legacyFolderKey { settings[legacy] = nil }
        settings.save()
        snapshot.ownFolders[title.id] = nil
        refreshStatusSnapshot()
        refreshToken += 1
    }

    func ownHasExecutable(_ name: String, in folder: URL) -> Bool {
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent(name).path) { return true }
        let want = name.lowercased()
        let items = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        return items.contains { $0.lowercased() == want }
    }

    func playOwn(_ title: OwnGameTitle, mode overrideMode: SteamTitle.Mode? = nil, modOverride: String? = nil, withT9: Bool = true) {
        guard progress == nil, running == nil else { return }
        if title.id == "coldwar", !snapshot.coldWarCrossArchKit {
            failDirectLaunch("Cold War requires macOS 27 or later and Apple GPTK 4 with CrossArchitecture.", goTo: .ownFiles)
            return
        }
        if title.id == "bo6", !snapshot.coldWarCrossArchKit {
            failDirectLaunch("Black Ops 6 requires macOS 27 or later and Apple GPTK 4 with CrossArchitecture.", goTo: .ownFiles)
            return
        }
        if title.id == "mw4", !snapshot.coldWarCrossArchKit {
            failDirectLaunch("Modern Warfare 4 requires macOS 27 or later and Apple GPTK 4 with CrossArchitecture.", goTo: .ownFiles)
            return
        }
        let activeMode = overrideMode ?? title.mode
        let selection = modOverride ?? ownMod(title)?.id
        if let reason = SteamTitle.modeRestriction(title.id, activeMode.id, fix: selection) {
            failDirectLaunch(reason, goTo: .ownFiles)
            return
        }
        let effectiveModId = SteamTitle.launchFix(title.id, activeMode.id, fix: selection)
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil else { return }
            self.runningColdWar = title.id == "coldwar"
            self.runningBO6 = title.id == "bo6"
            self.runningMW4 = title.id == "mw4"
            self.running = self.runningColdWar && withT9 ? .t9mod : .ownFiles
            self.beginDiscordActivity(forID: title.id, fallback: title.title)
            self.settings["LAST_GAME"] = self.running?.rawValue
            self.settings.save()
            var env: [String: String] = [:]
            if self.runningColdWar {
                env["COLDWAR_T9"] = withT9 ? "1" : "0"
                self.runScript("launch.sh", ["own", "coldwar-play"], title: "Opening Black Ops: Cold War…", env: env,
                          gameWindow: .init(executable: title.mode.exe, isColdWarCrossArch: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.runningColdWar = false
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            if modOverride != nil || title.id == "cod1" {
                env["OWN_MOD_\(title.id.uppercased())"] = effectiveModId ?? "none"
            }
            if title.id == "waw", activeMode.id == "sp", effectiveModId == "iwpad" {
                env["WAW_IWPAD_ICONS"] = BluetoothControllerAccess.wawButtonIcons(preference: self.settings["WAW_IWPAD_ICONS"])
            }
            let ownFolderURL = self.ownFolder(for: title)
            let resolvedExe: String
            if let overrideMode {
                resolvedExe = overrideMode.exe
            } else {
                resolvedExe = ownFolderURL.flatMap { Self.resolveOwnExecutable(title, in: $0) } ?? title.mode.exe
            }
            if title.id == "mw19" {
                self.runScript("launch.sh", ["own", "mw19-play"], title: "Opening Call of Duty: Modern Warfare…", env: env,
                          gameWindow: .init(executable: "ModernWarfare.exe", isMW19Native: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            if title.id == "mw4" {
                self.runScript("launch.sh", ["own", "mw4-sp"], title: "Opening Call of Duty: Modern Warfare 4…", env: env,
                          gameWindow: .init(executable: "sp26-cod.exe", isMW4CrossArch: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.runningMW4 = false
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            if title.id == "bo6" {
                self.runScript("launch.sh", ["own", "bo6-sp"], title: "Opening Call of Duty: Black Ops 6…", env: env,
                          gameWindow: .init(executable: "sp24-cod.exe", isBO6CrossArch: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.runningBO6 = false
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            let exe = Self.watchedClassicExecutable(titleId: title.id, modeId: activeMode.id,
                                                    modId: effectiveModId, fallbackExe: resolvedExe,
                                                    in: ownFolderURL)
            self.runScript("launch.sh", ["own", "\(title.id)-\(activeMode.id)"], title: "Loading…", env: env,
                      gameWindow: .init(executable: exe,
                                        acceptsFullscreenWindows: title.id == "ghosts" || title.id == "aw" || title.id == "mwr" || title.id == "mw2r",
                                        acceptsRaisedWindows: title.id == "cod1" || title.id == "uo" || title.id == "cod2" || title.id == "wwii")) { [weak self] in
                self?.running = nil
                if self?.directLaunchAutoClose == true {
                    self?.finishDirectLaunchIfNeeded()
                } else {
                    self?.prewarmWine(delay: .seconds(2))
                }
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: title.id, settings: settings.values)
        if requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
            return
        }
        launch()
    }

    func createEmptyPrefix() { runScript("setup-prefix.sh", ["init"], title: "Creating the Wine prefix") }

    func isReady(_ game: Game) -> Bool {
        switch game {
        case .plutonium:
            engineInstalled && prefixReady && plutoniumSignedIn
                && Game.plutoniumGames.contains { folderUsable(for: $0) }
        case .waw, .bo1, .bo2, .iw5:
            engineInstalled && prefixReady && folderUsable(for: game) && plutoniumSignedIn
        case .iw4: engineInstalled && prefixReady && folderUsable(for: .iw4)
        case .boiii: engineInstalled && prefixReady && folderUsable(for: .boiii)
        case .cod4x: engineInstalled && folderUsable(for: .cod4x)
        case .iw7mod: engineInstalled && folderUsable(for: .iw7mod)
        case .horizonmw: engineInstalled && folderUsable(for: .horizonmw)
        case .iw8mod: folderUsable(for: .iw8mod) && iw8RuntimeReady(warzone: true)
        case .t9mod: snapshot.coldWarCrossArchKit && snapshot.ownFolders["coldwar"] != nil
        case .alterware: false
        case .bo3: bo3Installed
        case .steam: engineInstalled && steamCampaign["steam"] == "installed"
        case .battlenet: engineInstalled && battlenet["battlenet"] == "installed"
        case .ownFiles:
            isReady(.t9mod)
                || (snapshot.coldWarCrossArchKit && (snapshot.ownFolders["bo6"] != nil || snapshot.ownFolders["mw4"] != nil))
                || (engineInstalled && snapshot.ownFolders.keys.contains { $0 != "coldwar" && $0 != "bo6" && $0 != "mw4" })
        }
    }

    // MARK: Actions

    func chooseFolder(for game: Game) {
        guard let key = game.folderKey else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if let initial = Paths.previewPickerFolder {
            panel.directoryURL = snapshot.folders[game] ?? initial
        }
        switch game {
        case .waw: panel.message = "Choose the World at War folder: zone/ with the Zombies maps and binkw32.dll."
        case .bo1: panel.message = "Choose the Black Ops folder: zone/ with the Zombies maps and binkw32.dll."
        case .bo2: panel.message = "Choose the Black Ops II folder: zone/ with the Black Ops II maps and binkw32.dll."
        case .iw5: panel.message = "Choose the 32-bit Modern Warfare 3 folder: main/, zone/ and mss32.dll."
        case .iw4: panel.message = "Choose the Modern Warfare 2 folder with main/ and zone/ (Siliconium downloads the IW4X launcher)."
        case .boiii: panel.message = "Choose the Windows Black Ops III folder: BlackOps3.exe and zone/."
        case .cod4x: panel.message = "Choose the Call of Duty 4 folder with iw3mp.exe, main/ and zone/ (Siliconium installs CoD4X)."
        case .iw7mod: panel.message = "Choose the Infinite Warfare folder with iw7_ship.exe, common.ff and main/. Siliconium sends this folder to CB Launcher when you press Play."
        case .horizonmw: panel.message = "Choose your Modern Warfare Remastered Multiplayer folder (with h1_mp64_ship.exe; Steam downloads stay untouched)."
        case .iw8mod: panel.message = expectedFolderDetail(game)
        default: panel.message = "Choose the \(game.title) game folder."
        }
        guard panel.runModal() == .OK, let selection = panel.url else { return }
        let url: URL
        if game == .iw8mod {
            guard let root = IW8Folder.selectedRoot(selection) else {
                error = "Choose a single IW8-Mod game folder containing ModernWarfare.exe."
                return
            }
            url = root
        } else {
            url = selection
        }
        if let problem = gameFolderProblem(game, url) {
            error = problem
            return
        }
        saveFolder(url, for: game, key: key)
    }

    private func saveFolder(_ url: URL, for game: Game, key: String) {
        settings[key] = url.path
        settings.save()
        // A switch from 1.44 to 1.64/1.67 must invalidate FEX immediately,
        // while the background snapshot is still checking other games.
        snapshot.folders[game] = url
        if game == .iw8mod { snapshot.updateIW8Folder(url) }
        else { snapshot.folderProblems[game] = nil }
        refreshStatusSnapshot()
        refreshToken += 1
    }

    func installEngine() { runScript("install-engine.sh", [], title: "Installing the engine") }
    func updateX87() { runScript("install-engine.sh", ["--update-x87"], title: "Updating the x87 accelerator") }
    func choosePrefixToImport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose an older Wine prefix with Plutonium (the folder that contains system.reg). Siliconium imports it with its Plutonium login and game settings."
        panel.prompt = "Import"
        if panel.runModal() == .OK, let url = panel.url { importPrefix(url) }
    }
    func importPrefix(_ url: URL) { runScript("setup-prefix.sh", ["import", url.path], title: "Importing your Plutonium setup", stepAside: true) }

    /// Installs Plutonium (or signs back in if already installed) without ever re-downloading
    /// an already-installed Plutonium binary set.
    func setupPlutonium(_ game: Game? = nil) {
        let chosenGame = game ?? Game.plutoniumGames.first { folderUsable(for: $0) }
        if let g = chosenGame, let id = g.plutoniumID, let folder = folder(for: g), folderUsable(for: g) {
            let needsSignIn = !plutoniumSignedIn
            let title = !plutoniumInstalled ? "Setting up Plutonium" : (needsSignIn ? "Signing in to Plutonium" : "Linking the game folder")
            runScript("setup-prefix.sh", ["setup", id, folder.path, folder.path],
                      title: title, stepAside: needsSignIn)
        } else if plutoniumInstalled && !plutoniumSignedIn {
            runScript("setup-prefix.sh", ["sign-in"], title: "Signing in to Plutonium", stepAside: true)
        } else {
            runScript("setup-prefix.sh", ["plutonium"], title: "Setting up Plutonium", stepAside: true)
        }
    }

    func installBO3() {
        runScript("bo3.sh", ["install"], title: "Installing BO3 Mac Client") { [weak self] in self?.refreshBO3() }
    }
    func openBO3() {
        beginBO3MacDiscordActivity()
        runScript("bo3.sh", ["open"], title: "Loading…",
                  gameWindow: .init(executable: "bo3macclient", startsOutsideScript: true))
    }
    func playBO3OnSteam() {
        beginBO3MacDiscordActivity()
        runScript("bo3.sh", ["steam"], title: "Loading…", gameWindow: .game(.bo3, mode: "steam")) { [weak self] in
            self?.finishDirectLaunchIfNeeded()
        }
    }

    // Zombies Declassified (Black Ops II mod)
    var zdInstalled: String? { (zd["installed"] ?? "").isEmpty ? nil : zd["installed"] }
    var zdLatest: String? { (zd["latest"] ?? "").isEmpty ? nil : zd["latest"] }
    func zombiesDeclassified(_ action: String) {
        let titles = ["install": "Installing Zombies Declassified", "verify": "Checking Zombies Declassified",
                      "remove": "Removing Zombies Declassified"]
        runScript("zombies-declassified.sh", [action], title: titles[action]) { [weak self] in self?.refreshZD() }
    }
    func refreshZD() {
        Task.detached {
            var d: [String: String] = [:]
            for line in Self.capture("zombies-declassified.sh", ["status"]).split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                d[String(p[0])] = p.count == 2 ? String(p[1]) : ""
            }
            let status = d
            await MainActor.run { self.zd = status }
        }
    }

    // Bot Warfare (CoD4X and IW4X AI bots mod)
    func bwInstalled(for game: Game) -> String? {
        let v = bw[game]?["installed"] ?? ""
        return v.isEmpty ? nil : v
    }
    func bwLatest(for game: Game) -> String? {
        let v = bw[game]?["latest"] ?? ""
        return v.isEmpty ? nil : v
    }
    var cod4xBotsMap: String { settings["COD4X_BOTS_MAP"] ?? "mp_crash" }
    func setCod4xBotsMap(_ map: String) {
        settings["COD4X_BOTS_MAP"] = map
        settings.save()
        refreshToken += 1
    }
    var cod4xBotsMode: String { settings["COD4X_BOTS_MODE"] ?? "war" }
    func setCod4xBotsMode(_ mode: String) {
        settings["COD4X_BOTS_MODE"] = mode
        settings.save()
        refreshToken += 1
    }
    func botWarfare(_ action: String, for game: Game) {
        guard game == .cod4x || game == .iw4 else { return }
        let label = game == .cod4x ? "CoD4X" : "IW4X"
        let titles = ["install": "Installing Bot Warfare for \(label)",
                      "remove": "Removing Bot Warfare for \(label)"]
        runScript("bot-warfare.sh", [action, game.rawValue], title: titles[action]) { [weak self] in
            self?.refreshBotWarfare(for: game)
        }
    }
    func refreshBotWarfare(for game: Game) {
        guard game == .cod4x || game == .iw4 else { return }
        let arg = game.rawValue
        Task.detached {
            var d: [String: String] = [:]
            for line in Self.capture("bot-warfare.sh", ["status", arg]).split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                d[String(p[0])] = p.count == 2 ? String(p[1]) : ""
            }
            let status = d
            await MainActor.run { self.bw[game] = status }
        }
    }

    func updateIW4() { runScript("iw4-update.sh", [], title: "Updating IW4X") }

    func backupIW4Stats() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        panel.message = "Choose where to save your IW4X stats backup (XP, level, unlocks)."
        panel.prompt = "Save Backup"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runScript("iw4-stats.sh", ["backup", url.path], title: "Backing up your IW4X stats")
    }

    func restoreIW4Stats() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = false
        panel.allowedContentTypes = [.zip]
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        panel.message = "Choose an IW4X stats backup. Close IW4X first; the stats it replaces go to the Trash."
        panel.prompt = "Restore"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        runScript("iw4-stats.sh", ["restore", url.path], title: "Restoring your IW4X stats")
    }

    func removeSetup(_ what: String) {
        let titles = ["waw": "Removing the World at War setup", "bo1": "Removing the Black Ops setup", "bo2": "Removing the Black Ops II setup",
                      "iw5": "Removing the Modern Warfare 3 setup", "iw4": "Removing the Modern Warfare 2 setup",
                      "cod4x": "Removing the CoD4X setup", "iw7mod": "Removing the IW7-Mod setup",
                      "horizonmw": "Removing the Horizon MW setup",
                      "iw8mod": "Removing the IW8-Mod setup",
                      "coldwar": "Removing the Black Ops: Cold War setup",
                      "bo6": "Removing the Black Ops 6 setup",
                      "all": "Removing the engine and Plutonium", "bo3": "Removing BO3 Mac Client"]
        runningColdWar = false
        runningBO6 = false
        runningMW4 = false
        running = nil
        runScript("uninstall.sh", [what], title: titles[what] ?? "Removing") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            DiscordPresence.shared.setEnabled(self.discordPresenceEnabled)
            self.refreshStatusSnapshot()
            self.refreshBO3()
            self.refreshSteamCampaign()
        }
    }

    func steamMod(_ title: SteamTitle) -> SteamTitle.Mod? {
        let id = settings["STEAM_MOD_\(title.id.uppercased())"]
        return title.mods.first { $0.id == id && !$0.opensLinked }
    }
    func setSteamMod(_ title: SteamTitle, _ mod: SteamTitle.Mod?) {
        settings["STEAM_MOD_\(title.id.uppercased())"] = mod?.id
        settings.save()
    }

    func bnetMod(_ title: BattleNetTitle) -> SteamTitle.Mod? {
        let id = settings["STEAM_MOD_\(title.id.uppercased())"]
        return title.mods.first { $0.id == id }
    }
    func setBnetMod(_ title: BattleNetTitle, _ mod: SteamTitle.Mod?) {
        settings["STEAM_MOD_\(title.id.uppercased())"] = mod?.id
        settings.save()
    }

    var bo3SpoofRanked: Bool { settings["BO3_SPOOF_RANKED"] == "1" }
    func setBO3SpoofRanked(_ on: Bool) {
        settings["BO3_SPOOF_RANKED"] = on ? "1" : "0"
        settings.save()
        runScript("bo3.sh", ["spoof", on ? "on" : "off"], title: nil) { [weak self] in self?.refreshBO3() }
    }

    func refreshBO3() {
        detectSteamDownloads()
        Task.detached {
            var d: [String: String] = [:]
            for line in Self.capture("bo3.sh", ["status"]).split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                d[String(p[0])] = p.count == 2 ? String(p[1]) : ""
            }
            let status = d
            await MainActor.run {
                self.bo3 = status
                self.bo3Latest = status["latest"].flatMap { $0.isEmpty ? nil : $0 }
            }
        }
    }

    /// Open Plutonium to manage the shared session.
    func openPlutonium(_ game: Game? = nil) {
        let target = game ?? Game.plutoniumGames.first { folderUsable(for: $0) }
        let arg = target?.rawValue ?? "plutonium"
        runScript("launch.sh", [arg, "online"], title: "Opening Plutonium", stepAside: true,
                  noteHint: "Manage your Plutonium session here. Siliconium brings its window back when you close Plutonium.")
    }

    /// Check Plutonium's official CDN manifest and install any updated client files.
    func updatePlutonium() {
        runScript("setup-prefix.sh", ["update-plutonium"], title: "Checking Plutonium for updates")
    }

    func openDiscord() {
        guard let url = URL(string: "https://discord.gg/4hpEXFqvNR") else { return }
        NSWorkspace.shared.open(url)
    }

    var discordPresenceEnabled: Bool { settings["DISCORD_PRESENCE"] != "0" }

    func setDiscordPresenceEnabled(_ enabled: Bool) {
        settings["DISCORD_PRESENCE"] = enabled ? "1" : "0"
        settings.save()
        DiscordPresence.shared.setEnabled(enabled)
    }

    func beginDiscordActivity(forID id: String, fallback: String? = nil) {
        guard let title = DiscordPresence.gameName(forID: id, fallback: fallback) else { return }
        beginDiscordActivity(title: title)
    }

    func beginDiscordActivity(title: String) {
        bo3MacPresenceTask?.cancel()
        bo3MacPresenceTask = nil
        DiscordPresence.shared.setActivity(details: title)
    }

    func clearDiscordActivity() {
        bo3MacPresenceTask?.cancel()
        bo3MacPresenceTask = nil
        DiscordPresence.shared.clearActivity()
    }

    func clearDiscordPresenceOnTerminate() {
        bo3MacPresenceTask?.cancel()
        bo3MacPresenceTask = nil
        DiscordPresence.shared.clearSynchronouslyOnTerminate()
    }

    private func clearBO3MacDiscordActivityIfIdle() {
        guard running == nil else { return }
        clearDiscordActivity()
    }

    private func beginBO3MacDiscordActivity() {
        bo3MacPresenceTask?.cancel()
        DiscordPresence.shared.setActivity(details: "Call of Duty: Black Ops III")
        bo3MacPresenceTask = Task.detached { [weak self] in
            var sawProcess = false
            for _ in 0..<15 {
                guard !Task.isCancelled else { return }
                if Self.bo3MacRunning { sawProcess = true; break }
                try? await Task.sleep(for: .seconds(1))
            }
            guard sawProcess else {
                await self?.clearBO3MacDiscordActivityIfIdle()
                return
            }
            while !Task.isCancelled && Self.bo3MacRunning {
                try? await Task.sleep(for: .seconds(3))
            }
            guard !Task.isCancelled else { return }
            await self?.clearBO3MacDiscordActivityIfIdle()
        }
    }

    nonisolated private static var bo3MacRunning: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"bo3macclient|codblkops3_exe"#]
        p.standardOutput = FileHandle.nullDevice
        guard ProcessOutput.runAndWait(p) else { return false }
        return p.terminationStatus == 0
    }

    @discardableResult
    func repairIW8BuildInfo() -> Bool {
        guard let folder = snapshot.folders[.iw8mod] else { return false }
        do {
            try IW8Folder.repairBuildInfo(in: folder)
            snapshot.updateIW8Folder(folder)
            refreshStatusSnapshot()
            refreshToken += 1
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    func replaceIW8DiscordDLL() {
        guard let folder = snapshot.folders[.iw8mod] else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Replace"
        panel.message = "Choose an unpacked 64-bit discord_game_sdk.dll. Siliconium backs up the current DLL as discord_game_sdk.dll.sil-backup before copying."
        guard panel.runModal() == .OK, let source = panel.url else { return }
        do {
            try IW8Folder.replaceDiscordDLL(in: folder, with: source)
            snapshot.updateIW8Folder(folder)
            refreshStatusSnapshot()
            refreshToken += 1
        } catch {
            self.error = error.localizedDescription
        }
    }

    func play(_ game: Game, mode: PlayMode, lan: Bool = false, envOverrides: [String: String] = [:]) {
        guard progress == nil, running == nil, !loggingOutSteam else { return }
        if game == .iw8mod, !iw8RuntimeReady(warzone: true) {
            let msg = iw8Runtime(warzone: true) == .needsMacOS27
                ? "MW2019 Warzone (IW8-Mod) requires macOS 27 or later."
                : "Import the full Apple Game Porting Toolkit 4 disk image (with CrossArchitecture) in IW8-Mod Settings first."
            failDirectLaunch(msg, goTo: .iw8mod)
            return
        }
        if game == .iw8mod && snapshot.iw8BuildInfo.manifestState == .undotted {
            let alert = NSAlert()
            alert.messageText = "Create .build.info copy before launching?"
            alert.informativeText = "This folder contains build.info without .build.info, which causes DEV ERROR 6036 on startup. Siliconium will create an identical .build.info copy and leave build.info untouched."
            alert.addButton(withTitle: "Create & Play")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            guard repairIW8BuildInfo() else { return }
        }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil, !self.loggingOutSteam else { return }
            self.running = game
            self.beginDiscordActivity(forID: game.rawValue, fallback: game.title)
            self.settings["LAST_GAME"] = game.rawValue
            self.settings.save()
            let name = self.settings["PLAYER_NAME"] ?? "Player"
            let args = [game.rawValue, mode.id, name] + (lan ? ["--lan"] : [])
            self.runScript("launch.sh", args, title: "Loading…", env: envOverrides, gameWindow: .game(game, mode: mode.id)) { [weak self] in
                if game == .iw7mod { self?.refreshCBLauncherStatus() }
                self?.watchUntilStopped()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(
            titleID: game.rawValue, settings: settings.values, envOverrides: envOverrides
        )
        if requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
            return
        }
        launch()
    }

    func stop() {
        let stoppingGame = running
        gameWindowTask?.cancel()
        if gameWindowTask != nil { progress = nil }
        task?.terminate()
        if runningColdWar || stoppingGame == .t9mod {
            runningColdWar = false
            runScript("launch.sh", ["stop", "coldwar"], title: nil)
        } else if runningBO6 {
            runningBO6 = false
            runScript("launch.sh", ["stop", "bo6"], title: nil)
        } else if runningMW4 {
            runningMW4 = false
            runScript("launch.sh", ["stop", "mw4"], title: nil)
        } else if stoppingGame == .iw7mod {
            runScript("launch.sh", ["stop", "iw7mod"], title: nil)
        } else if stoppingGame == .iw8mod {
            runScript("launch.sh", ["stop", "iw8mod"], title: nil)
        } else {
            runningMW4 = false
            runScript("launch.sh", ["stop"], title: nil)
        }
        running = nil
    }

    nonisolated static var engineRunning: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"codsp\.exe|codmp\.exe|coduosp\.exe|coduomp\.exe|cod2sp(_s)?\.exe|cod2mp_s\.exe|iw3sp\.exe|iw3sp_mod\.exe|iw3mp\.exe|cod4x18_dedrun\.exe|codwaw\.exe|codwawmp\.exe|t4mp\.exe|t4sp\.exe|iw4sp\.exe|iw4mp\.exe|iw4x(-sp|-launcher)?\.exe|blackops\.exe|blackopsmp\.exe|t5mp\.exe|t5sp\.exe|iw5sp\.exe|iw5-mod\.exe|iw5mp\.exe|t6sp\.exe|t6sp-mod\.exe|t6mp\.exe|t6zm\.exe|iw6sp64_ship\.exe|iw6mp64_ship\.exe|s1_sp64_ship\.exe|s1_mp64_ship\.exe|boiii(-[[:alnum:]._-]+)?\.exe|blackops3\.exe|modlauncher\.exe|iw7_ship\.exe|iw7-mod\.exe|cb-launcher\.exe|h1_sp64_ship\.exe|h1_mp64_ship\.exe|hmw-mod\.exe|hmw launcher\.exe|s2_sp64_ship\.exe|s2_mp64_ship\.exe|blackops4\.exe|mw2cr\.exe|h2_sp64_bnet_ship\.exe|h2-mod\.exe|modernwarfare\.exe([[:space:]]|$)|blackopscoldwar\.exe|t9modmanager\.exe|sp24-cod\.exe|kronoslauncher\.exe|cod25-cod\.exe|metalsharp-apps/kronos-bo7|sp26-cod\.exe|plutonium-launcher-win32\.exe|plutonium-bootstrapper-win32\.exe"#]
        p.standardOutput = FileHandle.nullDevice
        guard ProcessOutput.runAndWait(p) else { return false }
        return p.terminationStatus == 0
    }

    nonisolated static var bo6Running: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"sp24-cod\.exe"#]
        p.standardOutput = FileHandle.nullDevice
        guard ProcessOutput.runAndWait(p) else { return false }
        return p.terminationStatus == 0
    }

    nonisolated static var mw4Running: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"sp26-cod\.exe"#]
        p.standardOutput = FileHandle.nullDevice
        guard ProcessOutput.runAndWait(p) else { return false }
        return p.terminationStatus == 0
    }

    nonisolated static var coldWarRunning: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"blackopscoldwar\.exe|t9modmanager\.exe"#]
        p.standardOutput = FileHandle.nullDevice
        guard ProcessOutput.runAndWait(p) else { return false }
        return p.terminationStatus == 0
    }

    private func watchUntilStopped() {
        Task.detached {
            while Self.engineRunning { try? await Task.sleep(for: .seconds(2)) }
            await MainActor.run {
                self.runningColdWar = false
                self.runningBO6 = false
                self.runningMW4 = false
                self.running = nil
                if self.directLaunchAutoClose {
                    self.finishDirectLaunchIfNeeded()
                } else {
                    self.prewarmWine(delay: .seconds(2))
                }
            }
        }
    }

    // MARK: App updates (GitHub releases of the repository)

    nonisolated static let repository = "sirdankdabs/siliconium"
    var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    // MARK: First launch and Help

    private var canPresentWelcome: Bool {
        !isDirectLaunchSession && !showWelcome && running == nil && progress == nil && error == nil
            && settingsGame == nil && steamSettingsTarget == nil && whatsNew == nil
            && !showAppUpdateSheet && !showDisplayInfo && mainWindow()?.attachedSheet == nil
    }

    func openWelcomeFromHelp() {
        guard canPresentWelcome else { return }
        showMainWindow()
        showWelcome = true
    }

    func showStartupSheet() {
        let key = "lastRunVersion", defaults = UserDefaults.standard
        // A shortcut or Settings request owns the window. Leave the next
        // normal launch eligible for its welcome or release notes.
        guard !isDirectLaunchSession, !openedExternally, defaults.string(forKey: "openSettings") == nil else { return }
        let hasSettings = FileManager.default.fileExists(atPath: Paths.settings.path)
        // SIL_HOME previews must neither consume nor inherit the user's first launch.
        let marker = Paths.home.appendingPathComponent(".welcome-seen")
        if Paths.isCustomHome {
            guard !FileManager.default.fileExists(atPath: marker.path) else { return }
        } else {
            let last = defaults.string(forKey: key)
            defaults.set(appVersion, forKey: key)
            let updated = last.map { Self.isNewer(appVersion, than: $0) } ?? hasSettings
            if updated, let notes = Self.releaseNotes(for: appVersion) { whatsNew = notes }
            guard last == nil, defaults.string(forKey: "lastSelectedGame") == nil else { return }
        }
        guard !hasSettings, !engineInstalled, canPresentWelcome else { return }
        showWelcome = true
        if Paths.isCustomHome {
            try? FileManager.default.createDirectory(at: Paths.home, withIntermediateDirectories: true)
            try? Data().write(to: marker, options: .withoutOverwriting)
        }
    }

    // MARK: Release notes

    nonisolated static func releaseNotes(for version: String) -> String? {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var lines: [String] = [], inside = false
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                if inside { break }
                let heading = String(line.dropFirst(3))
                inside = heading == version || heading.hasPrefix(version + " ")
                continue
            }
            if inside {
                if line.hasPrefix("**Details**") { break }
                lines.append(line)
            }
        }
        let notes = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return notes.isEmpty ? nil : notes
    }
    var kitVersion: String? { snapshot.kitVersion }

    struct Release: Sendable, Equatable {
        let version: String
        let notes: String
        let download: URL
        let digest: String
        let releaseURL: URL
    }

    func checkForAppUpdate(manual: Bool) {
        guard !checkingForAppUpdate, !isInstallingAppUpdate else { return }
        if !manual {
            guard !checkedForAppUpdateOnLaunch else { return }
            checkedForAppUpdateOnLaunch = true
        }
        checkingForAppUpdate = true
        Task {
            defer { checkingForAppUpdate = false }
            do {
                let release = try await Self.latestRelease()
                guard Self.isNewer(release.version, than: appVersion) else {
                    availableAppUpdate = nil
                    if manual {
                        let alert = NSAlert()
                        alert.messageText = "You're up to date"
                        alert.informativeText = "Siliconium \(appVersion) is the latest version."
                        alert.runModal()
                    }
                    return
                }
                availableAppUpdate = release
                if manual {
                    dismissedAppUpdateVersion = nil
                    showAppUpdateSheet = true
                }
            } catch {
                if manual { self.error = "Couldn't check for updates. Check your internet connection and try again." }
            }
        }
    }

    func openAppUpdatePrompt() {
        guard availableAppUpdate != nil, !isInstallingAppUpdate else { return }
        dismissedAppUpdateVersion = nil
        showAppUpdateSheet = true
    }

    func dismissAppUpdatePill() {
        dismissedAppUpdateVersion = availableAppUpdate?.version
    }

    func installAvailableAppUpdate() {
        guard let release = availableAppUpdate, !isInstallingAppUpdate else { return }
        guard running == nil, progress == nil, task?.isRunning != true else {
            error = "Finish the current setup or quit the game, then install the update."
            return
        }
        showAppUpdateSheet = false
        isInstallingAppUpdate = true
        Task {
            await installUpdate(release)
            isInstallingAppUpdate = false
        }
    }

    nonisolated static func latestRelease() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String, tag.hasPrefix("v"),
              let assets = json["assets"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
        let version = String(tag.dropFirst())
        guard let zip = assets.first(where: { ($0["name"] as? String) == "Siliconium-\(version).zip" }),
              let link = zip["browser_download_url"] as? String, let download = URL(string: link),
              download.scheme == "https", download.host == "github.com",
              download.path == "/\(repository)/releases/download/\(tag)/Siliconium-\(version).zip",
              let digest = zip["digest"] as? String,
              digest.range(of: #"^sha256:[0-9a-f]{64}$"#, options: .regularExpression) != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let rawBody = (json["body"] as? String) ?? ""
        let notes = Self.cleanReleaseNotes(rawBody)
        let htmlLink = (json["html_url"] as? String).flatMap(URL.init(string:))
            ?? URL(string: "https://github.com/\(repository)/releases/tag/\(tag)")!
        return Release(version: version, notes: notes, download: download,
                       digest: String(digest.dropFirst("sha256:".count)), releaseURL: htmlLink)
    }

    /// Strips the boilerplate Install / Full details footer from a GitHub Release body
    /// so the in-app update sheet displays only the changelog highlights.
    nonisolated static func cleanReleaseNotes(_ body: String) -> String {
        var out: [String] = []
        for raw in body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed == "**Install**" || trimmed == "## Install" || trimmed == "### Install" || trimmed.hasPrefix("Full details:") { break }
            out.append(raw)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private func installUpdate(_ release: Release) async {
        progress = "Downloading Siliconium \(release.version)"
        let current = Bundle.main.bundleURL
        do {
            let (file, response) = try await URLSession.shared.download(from: release.download)
            let fm = FileManager.default
            defer { try? fm.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                       appropriateFor: current, create: true)
            var keepPreviousApp = false
            defer { if !keepPreviousApp { try? fm.removeItem(at: directory) } }
            let app = try await Task.detached {
                try Self.prepareUpdate(release, archive: file, directory: directory)
            }.value
            guard running == nil, task?.isRunning != true, !Self.engineRunning,
                  !NSWorkspace.shared.runningApplications.contains(where: {
                      $0.executableURL?.lastPathComponent == "codblkops3_exe"
                  }) else {
                progress = nil
                return
            }

            let relaunch = Process()
            relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
            relaunch.arguments = ["-c", """
                for attempt in $(/usr/bin/seq 1 100); do
                    if ! kill -0 "$1" 2>/dev/null; then exec /usr/bin/open -n "$2"; fi
                    sleep 0.2
                done
                """, "siliconium-update", String(ProcessInfo.processInfo.processIdentifier), current.path]
            try relaunch.run()
            guard renamex_np(app.path, current.path, UInt32(RENAME_SWAP)) == 0 else {
                let failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                relaunch.terminate()
                throw failure
            }
            do { try fm.trashItem(at: app, resultingItemURL: nil) }
            catch { keepPreviousApp = true }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        } catch {
            progress = nil
            self.error = "The update could not be installed: \(error.localizedDescription)"
        }
    }

    nonisolated static func prepareUpdate(_ release: Release, archive: URL, directory: URL) throws -> URL {
        let file = try FileHandle(forReadingFrom: archive)
        defer { try? file.close() }
        var hash = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == release.digest else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, directory.path]
        try unzip.run()
        unzip.waitUntilExit()
        let app = directory.appendingPathComponent("Siliconium.app", isDirectory: true)
        guard unzip.terminationStatus == 0, let bundle = Bundle(url: app),
              bundle.bundleIdentifier == "io.github.siliconium",
              bundle.infoDictionary?["CFBundleShortVersionString"] as? String == release.version,
              let min = bundle.infoDictionary?["LSMinimumSystemVersion"] as? String else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if Self.isNewer(min, than: "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)") {
            throw NSError(domain: "Siliconium", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Siliconium \(release.version) needs macOS \(min) or later. Update macOS in System Settings → General → Software Update."])
        }

        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--deep", "--strict", app.path]
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return app
    }

    func refreshInstalledFiles() {
        guard running == nil, progress == nil else { return }
        if engineInstalled, let kit = kitVersion, engineInfo["kit"] != kit {
            runScript("install-engine.sh", [], title: "Updating the game files") { [weak self] in self?.refreshBO3Files() }
        } else {
            refreshBO3Files()
        }
    }

    func tidyCopies() {
        Task.detached(priority: .utility) { _ = Self.capture("tools/steam-copy.sh", ["tidy"]) }
    }

    private func refreshBO3Files() {
        Task.detached {
            var status: [String: String] = [:]
            for line in Self.capture("bo3.sh", ["status"]).split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                status[String(p[0])] = p.count == 2 ? String(p[1]) : ""
            }
            let installed = status["installed"] ?? "", bundled = status["latest"] ?? ""
            let current = status, ready = status["state"] == "ready"
            await MainActor.run {
                self.bo3 = current
                if self.progress == nil, self.running == nil, !installed.isEmpty, !bundled.isEmpty, installed != bundled, ready {
                    self.runScript("bo3.sh", ["install"], title: "Updating BO3 Mac Client", env: ["NO_OPEN": "1"]) {
                        self.refreshBO3()
                    }
                }
            }
        }
    }

    func checkUpdates() {
        refreshBO3()
        refreshZD()
        Task.detached {
            let x87 = await Self.latestX87()
            await MainActor.run { self.x87Latest = x87 }
        }
    }

    nonisolated static func latestX87() async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/athei/x87sidecar/releases/latest") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["tag_name"] as? String
    }

    nonisolated static func capture(_ script: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Paths.kit.appendingPathComponent(script).path] + args
        p.environment = Paths.processEnvironment()
        return ProcessOutput.capture(p)
    }

    nonisolated static func captureChecked(_ script: String, _ args: [String]) -> (output: String, succeeded: Bool) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Paths.kit.appendingPathComponent(script).path] + args
        p.environment = Paths.processEnvironment()
        let output = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = output
        p.standardError = FileHandle.nullDevice
        var data = Data()
        guard ProcessOutput.runAndWait(p, drain: {
            data = output.fileHandleForReading.readDataToEndOfFile()
        }) else {
            return ("", false)
        }
        let text = String(decoding: data, as: UTF8.self)
        let ok = p.terminationReason == .exit && p.terminationStatus == 0
        return (text, ok)
    }

    private func showSetupNote(hint: String? = nil) {
        dismissSetupNote()
        let window = mainWindow()
        guard let screen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let model = SetupNoteModel()
        model.step = progress ?? "Opening Plutonium…"
        if let hint { model.hint = hint }
        setupNoteModel = model
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 1),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        // Keep the top edge in place even if a later step wraps or the user moves the panel.
        let fit: (CGFloat) -> Void = { [weak panel] height in
            guard let panel, height.isFinite, height > 0 else { return }
            var frame = panel.frame
            let newHeight = ceil(height)
            guard newHeight != frame.height else { return }
            frame.origin.y = frame.maxY - newHeight
            frame.size.height = newHeight
            panel.setFrame(frame, display: true)
        }
        let content = NSHostingView(rootView: SetupNoteView(model: model, heightChanged: fit) { [weak self] in
            self?.showMainWindow()
        })
        content.sizingOptions = [.intrinsicContentSize]
        fit(content.intrinsicContentSize.height)
        guard panel.frame.height > 1 else { setupNoteModel = nil; return }
        panel.contentView = content
        let f = screen.visibleFrame
        panel.setFrameTopLeftPoint(NSPoint(x: f.maxX - panel.frame.width - 20, y: f.maxY - 20))
        setupNote = panel
        panel.orderFrontRegardless()
        // Never hide the only visible window if the panel couldn't be shown.
        if panel.isVisible, f.contains(panel.frame), window?.styleMask.contains(.fullScreen) == false {
            window?.orderOut(nil)
        }
    }

    private func dismissSetupNote() {
        setupNote?.orderOut(nil)
        setupNote = nil
        setupNoteModel = nil
    }

    private func mainWindow() -> NSWindow? { NSApp.windows.first { !($0 is NSPanel) } }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    // MARK: External Launch (siliconium:// URLs, CLI --play & Dock Quick Play)

    func handleIncomingURL(_ url: URL, coldLaunch: Bool = false, processImmediately: Bool = true) {
        let now = Date()
        if let last = lastExternalURL, last.url == url, now.timeIntervalSince(last.at) < 2.0 {
            return
        }
        lastExternalURL = (url, now)
        guard let cmd = LaunchCommandParser.parse(url: url) else { return }
        enqueueExternalCommand(cmd, coldLaunch: coldLaunch)
        if processImmediately {
            processPendingExternalCommand()
        }
    }

    func enqueueExternalCommand(_ command: LaunchCommand, coldLaunch: Bool) {
        // Also covers open-tab links and shortcuts that finish before the window appears.
        openedExternally = true
        showWelcome = false
        pendingExternalCommand = command
        switch command {
        case .play(let target):
            if coldLaunch {
                isDirectLaunchSession = true
                directLaunchAutoClose = (target.stayOpen != true)
                hideMainWindowForDirectLaunch()
            } else if target.stayOpen == false {
                directLaunchAutoClose = true
            }
        case .playShorthand(_, _, _, _, _, _, let stayOpen):
            if coldLaunch {
                isDirectLaunchSession = true
                directLaunchAutoClose = (stayOpen != true)
                hideMainWindowForDirectLaunch()
            } else if stayOpen == false {
                directLaunchAutoClose = true
            }
        case .openTab:
            break
        }
    }

    func hideMainWindowForDirectLaunch() {
        for window in NSApp.windows where !(window is NSPanel) {
            window.orderOut(nil)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isDirectLaunchSession else { return }
            for window in NSApp.windows where !(window is NSPanel) {
                window.orderOut(nil)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.isDirectLaunchSession else { return }
            for window in NSApp.windows where !(window is NSPanel) {
                window.orderOut(nil)
            }
        }
    }

    func promoteDirectLaunchToFullWindow() {
        isDirectLaunchSession = false
        directLaunchAutoClose = false
        userSawMainWindow = true
        dismissDirectLaunchHUD()
        showMainWindow()
    }

    private func showDirectLaunchHUD(title: String, subtitle: String, badge: String, colors: [Color], status: String) {
        dismissDirectLaunchHUD()
        let model = DirectLaunchHUDModel(title: title, subtitle: subtitle, badge: badge, colors: colors, status: status)
        directLaunchHUDModel = model
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 74),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.contentView = NSHostingView(rootView: DirectLaunchHUDView(
            model: model,
            openSiliconium: { [weak self] in self?.promoteDirectLaunchToFullWindow() },
            cancel: { [weak self] in
                guard let self else { return }
                let shouldQuit = self.directLaunchAutoClose
                self.directLaunchAutoClose = false
                self.isDirectLaunchSession = false
                self.dismissDirectLaunchHUD()
                self.stop()
                if shouldQuit {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
                } else {
                    self.showMainWindow()
                }
            }
        ))
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - 210, y: f.maxY - 74 - 28))
        }
        panel.orderFrontRegardless()
        directLaunchHUD = panel
    }

    private func dismissDirectLaunchHUD() {
        directLaunchHUD?.orderOut(nil)
        directLaunchHUD = nil
        directLaunchHUDModel = nil
    }

    private func failDirectLaunch(_ message: String, goTo targetGame: Game? = nil) {
        isDirectLaunchSession = false
        directLaunchAutoClose = false
        userSawMainWindow = true
        dismissDirectLaunchHUD()
        if let targetGame { goTo = targetGame }
        showMainWindow()
        error = message
    }

    private func finishDirectLaunchIfNeeded() {
        guard directLaunchAutoClose else { return }
        if error != nil {
            isDirectLaunchSession = false
            directLaunchAutoClose = false
            userSawMainWindow = true
            dismissDirectLaunchHUD()
            showMainWindow()
            return
        }
        guard running == nil, progress == nil else { return }
        dismissDirectLaunchHUD()
        let autoClose = directLaunchAutoClose
        directLaunchAutoClose = false
        isDirectLaunchSession = false
        if autoClose {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if AppState.shared.running == nil && AppState.shared.progress == nil && AppState.shared.error == nil {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    func processPendingExternalCommand() {
        guard let command = pendingExternalCommand else { return }
        pendingExternalCommand = nil
        Task { @MainActor [weak self] in
            await self?.runExternalCommand(command)
        }
    }

    private func runExternalCommand(_ command: LaunchCommand) async {
        switch command {
        case .openTab(let game):
            goTo = game
            promoteDirectLaunchToFullWindow()
            return
        case .play, .playShorthand:
            break
        }

        if running != nil || progress != nil {
            failDirectLaunch("Another game or setup task is already running. Finish or stop it before launching another game.")
            return
        }

        if isDirectLaunchSession {
            hideMainWindowForDirectLaunch()
            if case .play(let t) = command {
                let p = t.presentation(state: self)
                showDirectLaunchHUD(title: p.gameTitle, subtitle: p.modeTitle, badge: p.badge, colors: p.colors, status: "Preparing…")
            } else {
                showDirectLaunchHUD(title: "Siliconium", subtitle: "Direct Launch", badge: "Si",
                                    colors: [Color(red: 0.25, green: 0.45, blue: 0.80), Color(red: 0.08, green: 0.12, blue: 0.24)],
                                    status: "Preparing…")
            }
        }

        // Ensure complete folder validation is ready before checking launch readiness.
        let currentSettings = settings
        let computed = await Task.detached(priority: .userInitiated) {
            StatusSnapshot.computeFull(settings: currentSettings)
        }.value
        self.snapshot = computed

        // If Siliconium was just updated and the kit needs refreshing, update engine files first.
        if engineInstalled, let kit = kitVersion, engineInfo["kit"] != kit {
            directLaunchHUDModel?.status = "Updating game files…"
            let ok = await runKitRefreshAsync()
            if !ok {
                failDirectLaunch("Could not update Siliconium's engine files before launching.")
                return
            }
        }

        // Shorthand resolution and the final mode check share this command's
        // fresh row. Never reuse a UI poll or a previous launch's result.
        var checked: (id: String, installed: Bool, entry: SteamEntry?)?
        func lookup(_ id: String) async -> (installed: Bool, entry: SteamEntry?) {
            if let checked, checked.id == id { return (checked.installed, checked.entry) }
            let result = await Self.lookupSteamTitle(id)
            checked = (id, result.installed, result.entry)
            return result
        }

        let target: LaunchTarget
        switch command {
        case .play(let explicit):
            target = explicit
        case .playShorthand(let game, let mode, let fixOverride, let lan, let botsMap, let botsMode, let stayOpen):
            guard let resolved = await resolveShorthand(game: game, mode: mode, fixOverride: fixOverride,
                                                        lan: lan, botsMap: botsMap, botsMode: botsMode, stayOpen: stayOpen, lookup: lookup) else {
                failDirectLaunch("Unknown game shortcut \"\(game)\". Create a shortcut from Siliconium's game menu to get the exact link.")
                return
            }
            target = resolved
        case .openTab:
            return
        }

        if isDirectLaunchSession {
            let p = target.presentation(state: self)
            showDirectLaunchHUD(title: p.gameTitle, subtitle: p.modeTitle, badge: p.badge, colors: p.colors, status: "Checking setup…")
        }

        await executeLaunchTarget(target, lookup: lookup)
    }

    private func runKitRefreshAsync() async -> Bool {
        await withCheckedContinuation { cont in
            runScript("install-engine.sh", [], title: "Updating the game files") { [weak self] in
                let ok = (self?.error == nil)
                cont.resume(returning: ok)
            }
        }
    }

    private typealias SteamLookup = (String) async -> (installed: Bool, entry: SteamEntry?)

    nonisolated private static func lookupSteamTitle(_ id: String) async -> (installed: Bool, entry: SteamEntry?) {
        let lines = capture("steam.sh", ["lookup", id]).split(separator: "\n")
        let row = lines.dropFirst().compactMap(parseSteamLibraryLine).first { $0.0 == id }
        return (lines.first == "steam=installed", row?.1)
    }

    private func fetchBattleNetAsync() async {
        let (status, lib) = await Task.detached(priority: .userInitiated) {
            // Independent reads. Publish the status and library together as before.
            async let statusRaw = Self.capture("battlenet.sh", ["status"])
            async let libraryRaw = Self.capture("battlenet.sh", ["library"])
            let (statusText, libraryText) = await (statusRaw, libraryRaw)
            var st: [String: String] = [:]
            for line in statusText.split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                if p.count == 2 { st[String(p[0])] = String(p[1]) }
            }
            var l: [String: (state: String, folder: String)] = [:]
            for line in libraryText.split(separator: "\n") {
                let p = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                if p.count >= 3 { l[p[0]] = (p[1], p[2]) }
            }
            return (st, l)
        }.value
        if battlenet != status { battlenet = status }
        if battlenetLibrary.count != lib.count || lib.contains(where: { id, entry in
            battlenetLibrary[id]?.state != entry.state || battlenetLibrary[id]?.folder != entry.folder
        }) { battlenetLibrary = lib }
    }

    private func fetchBO3MacAsync() async {
        let status = await Task.detached(priority: .userInitiated) {
            var d: [String: String] = [:]
            for line in Self.capture("bo3.sh", ["status"]).split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                d[String(p[0])] = p.count == 2 ? String(p[1]) : ""
            }
            return d
        }.value
        self.bo3 = status
    }

    private func fetchBotWarfareAsync(for game: Game) async {
        let arg = game.rawValue
        let status = await Task.detached(priority: .userInitiated) {
            var d: [String: String] = [:]
            for line in Self.capture("bot-warfare.sh", ["status", arg]).split(separator: "\n") {
                let p = line.split(separator: "=", maxSplits: 1)
                d[String(p[0])] = p.count == 2 ? String(p[1]) : ""
            }
            return d
        }.value
        self.bw[game] = status
    }

    private func resolveShorthand(game: String, mode: String?, fixOverride: String?, lan: Bool,
                                  botsMap: String?, botsMode: String?, stayOpen: Bool?, lookup: SteamLookup) async -> LaunchTarget? {
        let m = mode?.lowercased()
        switch game {
        case "bo2":
            if m == "sp" || m == "campaign" {
                if let own = OwnGameTitle.catalog.first(where: { $0.id == "bo2" }), ownFolder(for: own) != nil {
                    return LaunchTarget(source: .own, gameId: "bo2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
                }
                if await lookup("bo2").entry?.state == "installed" {
                    return LaunchTarget(source: .steam, gameId: "bo2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
                }
                return LaunchTarget(source: .own, gameId: "bo2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            let isZM = (m == "zombies" || m == "zm")
            if isReady(.bo2) || folderUsable(for: .bo2) {
                return LaunchTarget(source: .plutonium, gameId: "bo2", modeId: isZM ? "zombies" : "mp", lan: lan, stayOpen: stayOpen)
            }
            if await lookup("bo2").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "bo2", modeId: isZM ? "zm" : "mp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return LaunchTarget(source: .plutonium, gameId: "bo2", modeId: isZM ? "zombies" : "mp", lan: lan, stayOpen: stayOpen)

        case "waw", "bo1":
            let plutGame: Game = game == "waw" ? .waw : .bo1
            let isMP = (m == "mp" || m == "multiplayer")
            if isReady(plutGame) || folderUsable(for: plutGame) {
                return LaunchTarget(source: .plutonium, gameId: game, modeId: isMP ? "mp" : "zombies", lan: lan, stayOpen: stayOpen)
            }
            if await lookup(game).entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: game, modeId: isMP ? "mp" : "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if game == "waw", !isMP,
               let own = OwnGameTitle.catalog.first(where: { $0.id == "waw" }), ownFolder(for: own) != nil {
                return LaunchTarget(source: .own, gameId: "waw", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return LaunchTarget(source: .plutonium, gameId: game, modeId: isMP ? "mp" : "zombies", lan: lan, stayOpen: stayOpen)

        case "mw3":
            if m == "sp" || m == "campaign" {
                if await lookup("mw3").entry?.state == "installed" {
                    return LaunchTarget(source: .steam, gameId: "mw3", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
                }
                return LaunchTarget(source: .own, gameId: "mw3", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if isReady(.iw5) || folderUsable(for: .iw5) {
                return LaunchTarget(source: .plutonium, gameId: "iw5", modeId: "mp", lan: lan, stayOpen: stayOpen)
            }
            if await lookup("mw3").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "mw3", modeId: "mp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return LaunchTarget(source: .plutonium, gameId: "iw5", modeId: "mp", lan: lan, stayOpen: stayOpen)

        case "mw2":
            if m == "mp" || m == "multiplayer" || m == "bots" {
                if isReady(.iw4) || folderUsable(for: .iw4) {
                    return LaunchTarget(source: .client, gameId: "iw4", modeId: m == "bots" ? "bots" : "play", stayOpen: stayOpen)
                }
                return LaunchTarget(source: .steam, gameId: "mw2", modeId: "mp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            // MW2 Enhanced mods target Steam MW2
            if fixOverride == "mw2enhanced" || fixOverride == "mw2enhanced_iwpad" {
                return LaunchTarget(source: .steam, gameId: "mw2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if await lookup("mw2").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "mw2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if let own = OwnGameTitle.catalog.first(where: { $0.id == "mw2" }), ownFolder(for: own) != nil {
                return LaunchTarget(source: .own, gameId: "mw2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return LaunchTarget(source: .steam, gameId: "mw2", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)

        case "cod4":
            if m == "mp" || m == "multiplayer" || m == "bots" {
                if isReady(.cod4x) || folderUsable(for: .cod4x) {
                    return LaunchTarget(source: .client, gameId: "cod4x", modeId: m == "bots" ? "bots" : "play",
                                        botsMap: botsMap, botsMode: botsMode, stayOpen: stayOpen)
                }
                return LaunchTarget(source: .steam, gameId: "cod4", modeId: "mp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if await lookup("cod4").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "cod4", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return LaunchTarget(source: .own, gameId: "cod4", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)

        case "bo3":
            if m == "modtools" || m == "tools" {
                return LaunchTarget(source: .steam, gameId: "bo3", modeId: "modtools", stayOpen: stayOpen)
            }
            if m == "steam" {
                return LaunchTarget(source: .steam, gameId: "bo3", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if isReady(.boiii) || folderUsable(for: .boiii) {
                return LaunchTarget(source: .client, gameId: "boiii", modeId: "launcher", stayOpen: stayOpen)
            }
            return LaunchTarget(source: .steam, gameId: "bo3", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)

        case "bo4":
            return LaunchTarget(source: .battlenet, gameId: "bo4", modeId: "play", fixOverride: fixOverride, stayOpen: stayOpen)

        case "bo7":
            return LaunchTarget(source: .steam, gameId: "bo7", modeId: "kronos", stayOpen: stayOpen)

        case "mw2r":
            if let own = OwnGameTitle.catalog.first(where: { $0.id == "mw2r" }), ownFolder(for: own) != nil, fixOverride == nil {
                return LaunchTarget(source: .own, gameId: "mw2r", modeId: "sp", stayOpen: stayOpen)
            }
            return LaunchTarget(source: .battlenet, gameId: "mw2r", modeId: "play", fixOverride: fixOverride, stayOpen: stayOpen)

        case "iw":
            if isReady(.iw7mod) && fixOverride == nil {
                return LaunchTarget(source: .client, gameId: "iw7mod", modeId: "play", stayOpen: stayOpen)
            }
            return LaunchTarget(source: .steam, gameId: "iw", modeId: "sp", fixOverride: fixOverride, stayOpen: stayOpen)

        case "mwr":
            if m == "mp" || m == "multiplayer" {
                if isReady(.horizonmw) || folderUsable(for: .horizonmw) {
                    return LaunchTarget(source: .client, gameId: "horizonmw", modeId: "play", stayOpen: stayOpen)
                }
                return LaunchTarget(source: .steam, gameId: "mwr", modeId: "mp", stayOpen: stayOpen)
            }
            if await lookup("mwr").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "mwr", modeId: "sp", stayOpen: stayOpen)
            }
            return LaunchTarget(source: .own, gameId: "mwr", modeId: "sp", stayOpen: stayOpen)

        case "mw19":
            if await lookup("mw19").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "mw19", modeId: "play", stayOpen: stayOpen)
            }
            if let own = OwnGameTitle.catalog.first(where: { $0.id == "mw19" }), ownFolder(for: own) != nil {
                return LaunchTarget(source: .own, gameId: "mw19", modeId: "play", stayOpen: stayOpen)
            }
            return LaunchTarget(source: .steam, gameId: "mw19", modeId: "play", stayOpen: stayOpen)

        default:
            if SteamTitle.catalog.contains(where: { $0.id == game }) {
                let steamMode = (m == "mp" || m == "multiplayer") ? "mp" : ((m == "zm" || m == "zombies") ? "zm" : "sp")
                if await lookup(game).entry?.state == "installed" {
                    return LaunchTarget(source: .steam, gameId: game, modeId: steamMode, fixOverride: fixOverride, stayOpen: stayOpen)
                }
                if let own = OwnGameTitle.catalog.first(where: { $0.id == game }), ownFolder(for: own) != nil {
                    let ownMode = own.additionalModes.contains { $0.id == steamMode } ? steamMode : own.mode.id
                    return LaunchTarget(source: .own, gameId: game, modeId: ownMode, fixOverride: fixOverride, stayOpen: stayOpen)
                }
                return LaunchTarget(source: .steam, gameId: game, modeId: steamMode, fixOverride: fixOverride, stayOpen: stayOpen)
            }
            if let own = OwnGameTitle.catalog.first(where: { $0.id == game }) {
                let ownMode = own.additionalModes.first(where: { $0.id == m })?.id ?? own.mode.id
                return LaunchTarget(source: .own, gameId: own.id, modeId: ownMode, fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return nil
        }
    }

    private func executeLaunchTarget(_ target: LaunchTarget, lookup: SteamLookup) async {
        switch target.source {
        case .plutonium:
            guard let game = Game(rawValue: target.gameId), game.usesPlutonium else {
                failDirectLaunch("Unknown Plutonium game.", goTo: .plutonium)
                return
            }
            guard engineInstalled else {
                failDirectLaunch("Install the Siliconium engine first before launching \(game.title).", goTo: .plutonium)
                return
            }
            guard prefixReady && plutoniumSignedIn else {
                failDirectLaunch("Sign in to Plutonium in Siliconium first, then launch \(game.title) again.", goTo: .plutonium)
                return
            }
            guard folderUsable(for: game) else {
                failDirectLaunch(folderProblem(for: game) ?? "Choose your \(game.title) game folder in Siliconium first.", goTo: .plutonium)
                return
            }
            let mode = game.modes.first { $0.id == target.modeId } ?? game.modes[0]
            play(game, mode: mode, lan: target.lan)

        case .steam:
            guard let title = SteamTitle.catalog.first(where: { $0.id == target.gameId }) else {
                failDirectLaunch("Unknown Steam game \"\(target.gameId)\".", goTo: .steam)
                return
            }
            if title.isBO7Kronos {
                bo7Status = await Task.detached(priority: .userInitiated) {
                    Self.parseBO7StatusOutput(Self.capture("bo7-kronos.sh", ["status"]))
                }.value
                guard bo7Status.installed else {
                    failDirectLaunch("Black Ops 7 is not downloaded yet. Download it via Kronos Depot Downloader in Steam Library first.", goTo: .steam)
                    return
                }
                playBO7Kronos()
                return
            }
            guard engineInstalled else {
                failDirectLaunch("Install the Siliconium engine first before launching \(title.title).", goTo: .steam)
                return
            }
            let (installed, entry) = await lookup(title.id)
            guard installed else {
                failDirectLaunch("Install Steam for Windows in Siliconium first.", goTo: .steam)
                return
            }
            guard entry?.state == "installed" else {
                failDirectLaunch("\(title.title) is not downloaded in Siliconium's Steam Library yet.", goTo: .steam)
                return
            }
            if target.modeId == "modtools" {
                guard entry?.tools["ModTools"] == "installed" else {
                    failDirectLaunch("Black Ops III Mod Tools is not installed in Steam yet.", goTo: .steam)
                    return
                }
                openBO3ModTools()
                return
            }
            let mode = title.modes.first { $0.id == target.modeId } ?? title.modes[0]
            if let parts = entry?.parts, parts.count > 1 {
                let partName: String = mode.id == "sp" ? "Campaign"
                    : mode.id == "mp" ? "Multiplayer"
                    : (parts.contains(where: { $0.name == "Zombies" }) ? "Zombies" : "Multiplayer")
                if parts.first(where: { $0.name == partName })?.state == "missing" {
                    failDirectLaunch("\(title.title) \(mode.title) is not downloaded in Steam yet. Press Download the rest in Steam Library.", goTo: .steam)
                    return
                }
            }
            if title.id == "mw19", !iw8RuntimeReady(warzone: false, steamMW19: true) {
                let msg = iw8Runtime(warzone: false, steamMW19: true) == .needsGPTK4
                    ? "Import Apple Game Porting Toolkit 4 (D3DMetal 4) in Modern Warfare Settings first."
                    : "Rosetta 2 is required for Call of Duty: Modern Warfare."
                failDirectLaunch(msg, goTo: .steam)
                return
            }
            playSteam(title, mode, modOverride: target.fixOverride)

        case .battlenet:
            guard let title = BattleNetTitle.catalog.first(where: { $0.id == target.gameId }) else {
                failDirectLaunch("Unknown Battle.net game \"\(target.gameId)\".", goTo: .battlenet)
                return
            }
            guard engineInstalled else {
                failDirectLaunch("Install the Siliconium engine first before launching \(title.title).", goTo: .battlenet)
                return
            }
            await fetchBattleNetAsync()
            guard battlenet["battlenet"] == "installed" else {
                failDirectLaunch("Install Battle.net in Siliconium first.", goTo: .battlenet)
                return
            }
            guard battlenetLibrary[title.id]?.state == "installed" else {
                failDirectLaunch("\(title.title) is not installed in Battle.net yet.", goTo: .battlenet)
                return
            }
            playBattleNet(title, modOverride: target.fixOverride)

        case .own:
            guard let title = OwnGameTitle.catalog.first(where: { $0.id == target.gameId }) else {
                failDirectLaunch("Unknown offline game \"\(target.gameId)\".", goTo: .ownFiles)
                return
            }
            guard ["coldwar", "bo6", "mw4"].contains(title.id) || engineInstalled else {
                failDirectLaunch("Install the Siliconium engine first before launching \(title.title).", goTo: .ownFiles)
                return
            }
            guard let folder = ownFolder(for: title) else {
                failDirectLaunch("Choose your \(title.title) folder under Offline → Your Own Game Files first.", goTo: .ownFiles)
                return
            }
            if title.id == "mw19" && !iw8RuntimeReady(warzone: false) {
                failDirectLaunch("Check Apple GPTK 4 and the selected engine in Modern Warfare settings.", goTo: .ownFiles)
                return
            }
            if title.id == "bo6" && !snapshot.coldWarCrossArchKit {
                failDirectLaunch("Black Ops 6 requires macOS 27 or later and Apple GPTK 4 with CrossArchitecture.", goTo: .ownFiles)
                return
            }
            if title.id == "mw4" && !snapshot.coldWarCrossArchKit {
                failDirectLaunch("Modern Warfare 4 requires macOS 27 or later and Apple GPTK 4 with CrossArchitecture.", goTo: .ownFiles)
                return
            }
            if let part = title.additionalModes.first(where: { $0.id == target.modeId }) {
                guard ownHasExecutable(part.exe, in: folder) else {
                    failDirectLaunch("\(part.exe) was not found in your \(title.title) folder.", goTo: .ownFiles)
                    return
                }
                playOwn(title, mode: part, modOverride: target.fixOverride)
            } else {
                playOwn(title, mode: nil, modOverride: target.fixOverride)
            }

        case .client:
            guard let game = Game(rawValue: target.gameId) else {
                failDirectLaunch("Unknown client \"\(target.gameId)\".")
                return
            }
            guard isReady(game) else {
                let message: String
                if game == .iw8mod && folderUsable(for: .iw8mod) {
                    message = iw8Runtime(warzone: true) == .needsMacOS27
                        ? "MW2019 Warzone (IW8-Mod) requires macOS 27 or later."
                        : "MW2019 Warzone (IW8-Mod) requires Apple GPTK 4 with CrossArchitecture. Import the full .dmg in IW8-Mod Settings."
                } else {
                    message = folderProblem(for: game) ?? "Finish setting up \(game.title) (\(game.client)) in Siliconium first."
                }
                failDirectLaunch(message, goTo: game)
                return
            }
            if game == .horizonmw && target.modeId == "launcher" {
                openHMWLauncher()
                return
            }
            if game == .iw7mod && target.modeId == "launcher" {
                openCBLauncher()
                return
            }
            if target.modeId == "bots" && (game == .cod4x || game == .iw4) {
                await fetchBotWarfareAsync(for: game)
                guard bwInstalled(for: game) != nil else {
                    failDirectLaunch("Install Bot Warfare on the \(game.client) tab first.", goTo: game)
                    return
                }
                var env: [String: String] = [:]
                if game == .cod4x {
                    if let m = target.botsMap, !m.isEmpty { env["COD4X_BOTS_MAP"] = m }
                    if let gt = target.botsMode, !gt.isEmpty { env["COD4X_BOTS_MODE"] = gt }
                }
                play(game, mode: PlayMode(id: "bots", title: "Play with Bots", symbol: "cpu.fill"), envOverrides: env)
                return
            }
            guard let mode = game.modes.first(where: { $0.id == target.modeId }) ?? game.modes.first else {
                failDirectLaunch("No launch mode available for \(game.title).", goTo: game)
                return
            }
            play(game, mode: mode)

        case .bo3mac:
            await fetchBO3MacAsync()
            guard bo3Installed else {
                failDirectLaunch("Install BO3 Mac Client in Siliconium first.", goTo: .bo3)
                return
            }
            if target.modeId == "steam" {
                playBO3OnSteam()
            } else {
                openBO3()
            }
        }
    }

    private func showMainWindow() {
        dismissSetupNote()
        if let win = mainWindow() {
            win.makeKeyAndOrderFront(nil)
        } else {
            openMainWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func watchForGameWindow(_ target: GameWindowTarget, launch process: Process) {
        gameWindowTask?.cancel()
        let existingConsoles = target.plutoniumMode == nil ? [] : GameWindowTarget.visibleConsoleWindows()
        gameWindowTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.gameWindowTask = nil } }
            let started = ContinuousClock.now
            let deadline = started + .seconds(180)
            let preCalderaFamily = target.isIW8 ? self?.snapshot.iw8BuildInfo.family : nil
            let preCalderaRuntime = (preCalderaFamily == .v144 || preCalderaFamily == .v138)
                ? self?.iw8Runtime(warzone: true) : nil
            var lastElapsedStep: String?
            while !Task.isCancelled && self != nil {
                guard process.isRunning || (target.startsOutsideScript && process.terminationStatus == 0) else { return }
                if let pid = await target.visiblePID(excludingConsoles: existingConsoles), !Task.isCancelled,
                   process.isRunning || (target.startsOutsideScript && process.terminationStatus == 0) {
                    CrashMonitor.shared.watch(pid, target: target)
                    self?.progress = nil
                    self?.dismissDirectLaunchHUD()
                    self?.mainWindow()?.orderOut(nil)
                    if target.acceptsRaisedWindows, let game = NSRunningApplication(processIdentifier: pid) {
                        NSApp.yieldActivation(to: game)
                        game.activate(from: NSRunningApplication.current, options: [])
                    }
                    NSApp.hide(nil)
                    if target.startsOutsideScript {
                        while !Task.isCancelled && kill(pid, 0) == 0 {
                            try? await Task.sleep(for: .seconds(1))
                        }
                        if !Task.isCancelled {
                            if self?.directLaunchAutoClose == true {
                                self?.finishDirectLaunchIfNeeded()
                            } else {
                                self?.showMainWindow()
                            }
                        }
                    }
                    return
                }
                if target.startsOutsideScript && ContinuousClock.now >= deadline {
                    self?.progress = nil
                    self?.dismissDirectLaunchHUD()
                    self?.directLaunchAutoClose = false
                    self?.isDirectLaunchSession = false
                    self?.showMainWindow()
                    self?.error = "The game window hasn't opened yet. Check the launcher for prompts."
                    return
                }
                // Follow the active launch until its window arrives. Never
                // replace a setup, repair, or error message with a timer.
                if let preCalderaRuntime, !Task.isCancelled, process.isRunning, let self,
                   let current = self.progress,
                   current.hasPrefix("Opening Verdansk (") || current.hasPrefix("Opening MW2019 1.38 (") || current == lastElapsedStep {
                    let elapsed = Int(started.duration(to: .now).components.seconds)
                    let step = preCalderaFamily == .v138
                        ? preCalderaRuntime.v138Progress(seconds: elapsed / 5 * 5)
                        : preCalderaRuntime.verdanskProgress(seconds: elapsed / 5 * 5)
                    if let step, step != lastElapsedStep {
                        self.progress = step
                        self.directLaunchHUDModel?.status = step
                        lastElapsedStep = step
                    }
                }
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
    }

    /// Thread-safe byte-level line framer for child-process pipes. Keeps partial
    /// multi-byte UTF-8 sequences intact across chunk boundaries and drains
    /// kernel-buffered bytes non-blockingly on termination so trailing errors are
    /// never lost and lingering grandchild FDs never hang terminationHandler.
    final class LineStreamBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var pending = Data()
        private var finished = false

        func append(_ chunk: Data) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            guard !finished, !chunk.isEmpty else { return [] }
            pending.append(chunk)
            return extractLinesLocked()
        }

        func finish() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return [] }
            finished = true
            return flushRemainingLocked()
        }

        func drainAndFinish(from handle: FileHandle) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return [] }
            let fd = handle.fileDescriptor
            if fd >= 0 {
                let origFlags = fcntl(fd, F_GETFL)
                if origFlags >= 0 && (origFlags & O_NONBLOCK) == 0 {
                    _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
                }
                var buf = [UInt8](repeating: 0, count: 16384)
                var total = 0
                while total < 512 * 1024 {
                    let n = Darwin.read(fd, &buf, buf.count)
                    if n > 0 {
                        pending.append(buf, count: n)
                        total += n
                    } else if n < 0 && errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                if origFlags >= 0 && (origFlags & O_NONBLOCK) == 0 {
                    _ = fcntl(fd, F_SETFL, origFlags)
                }
            }
            finished = true
            var lines = extractLinesLocked()
            lines.append(contentsOf: flushRemainingLocked())
            return lines
        }

        private func extractLinesLocked() -> [String] {
            var lines: [String] = []
            var start = pending.startIndex
            while let nl = pending[start...].firstIndex(of: 0x0A) {
                var end = nl
                if end > start && pending[pending.index(before: end)] == 0x0D {
                    end = pending.index(before: end)
                }
                if end > start {
                    lines.append(String(decoding: pending[start..<end], as: UTF8.self))
                }
                start = pending.index(after: nl)
            }
            if start > pending.startIndex {
                pending = start < pending.endIndex ? Data(pending[start...]) : Data()
            }
            return lines
        }

        private func flushRemainingLocked() -> [String] {
            guard !pending.isEmpty else { return [] }
            var end = pending.endIndex
            while end > pending.startIndex {
                let prev = pending.index(before: end)
                if pending[prev] == 0x0D || pending[prev] == 0x0A {
                    end = prev
                } else {
                    break
                }
            }
            let remaining = end > pending.startIndex ? [String(decoding: pending[pending.startIndex..<end], as: UTF8.self)] : []
            pending.removeAll(keepingCapacity: false)
            return remaining
        }
    }

    /// Serializes readability callbacks and final pipe drain onto a dedicated
    /// serial queue before enqueueing FIFO deliveries on DispatchQueue.main so
    /// all streamed batches execute strictly before termination cleanup (M12).
    final class MW3StreamRelay: @unchecked Sendable {
        private let ioQueue: DispatchQueue
        private let lineBuf: LineStreamBuffer
        private var closed = false

        init(opID: UInt64, lineBuf: LineStreamBuffer = LineStreamBuffer()) {
            self.ioQueue = DispatchQueue(label: "io.siliconium.mw3.stream.\(opID)", qos: .userInitiated)
            self.lineBuf = lineBuf
        }

        func handleReadable(_ handle: FileHandle, deliver: @escaping @MainActor ([String]) -> Void) {
            ioQueue.sync {
                guard !self.closed else { return }
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    self.closed = true
                    let trailing = self.lineBuf.finish()
                    guard !trailing.isEmpty else { return }
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { deliver(trailing) }
                    }
                    return
                }
                let batch = self.lineBuf.append(data)
                guard !batch.isEmpty else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { deliver(batch) }
                }
            }
        }

        func handleTermination(readHandle: FileHandle, finish: @escaping @MainActor ([String]) -> Void) {
            readHandle.readabilityHandler = nil
            ioQueue.async {
                let tail: [String]
                if self.closed {
                    tail = []
                } else {
                    self.closed = true
                    tail = self.lineBuf.drainAndFinish(from: readHandle)
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { finish(tail) }
                }
            }
        }
    }

    /// Run a kit script, streaming its output to LogStore (no main-window
    /// redraws per log line); "==> " lines update progress, "ERROR: " lines alert.
    func runScript(_ script: String, _ args: [String], title: String?, env: [String: String] = [:],
                   stepAside: Bool = false, noteHint: String? = nil,
                   gameWindow: GameWindowTarget? = nil,
                   trackSteamKey: String? = nil,
                   done: (() -> Void)? = nil) {
        let launchesGame = gameWindow != nil || script == "launch.sh"
        // Synchronously confirm Input Monitoring before spawning a game when a
        // Bluetooth controller is connected so the game never launches into a
        // dead controller state (including Direct Launch / .app shortcuts).
        if gameWindow != nil || (script == "launch.sh" && args.last == "online") {
            if !confirmBluetoothAccessBeforeLaunch() {
                runningColdWar = false
                runningBO6 = false
                runningMW4 = false
                running = nil
                progress = nil
                dismissDirectLaunchHUD()
                isDirectLaunchSession = false
                directLaunchAutoClose = false
                if didRequestBluetoothAccess || !userSawMainWindow { showMainWindow() }
                return
            }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Paths.kit.appendingPathComponent(script).path] + args
        p.environment = Paths.processEnvironment(merging: env)
        p.qualityOfService = launchesGame ? .userInteractive : .userInitiated
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        if let title { progress = title; logStore.append("— \(title)") }
        let lineBuf = LineStreamBuffer()
        let deliverLines: @MainActor ([String], Bool) -> Void = { [weak self, weak p] batch, isFinalDrain in
            guard let self, !batch.isEmpty else { return }
            var lastStep: String? = nil
            var lastErr: String? = nil
            for l in batch {
                if l.hasPrefix("==> ") { lastStep = String(l.dropFirst(4)) }
                if l.hasPrefix("ERROR: ") { lastErr = String(l.dropFirst(7)) }
            }
            self.logStore.append(contentsOf: batch)
            // A delayed line from a finished command must not restart the
            // spinner or update the next command's panel.
            // MW4 can open its window before Wine emits a Metal log line.
            // Once the window watcher dismisses the HUD, leave it closed.
            if !isFinalDrain, let step = lastStep, title != nil, p?.isRunning == true,
               (gameWindow?.isMW4CrossArch != true && gameWindow?.isBO6CrossArch != true) || self.progress != nil {
                if self.progress != step { self.progress = step }
                if self.setupNoteModel?.step != step { self.setupNoteModel?.step = step }
                if self.directLaunchHUDModel?.status != step { self.directLaunchHUDModel?.status = step }
            }
            if let err = lastErr { self.error = err }
        }
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                let trailing = lineBuf.finish()
                guard !trailing.isEmpty else { return }
                Task { @MainActor in deliverLines(trailing, false) }
                return
            }
            let batch = lineBuf.append(data)
            guard !batch.isEmpty else { return }
            Task { @MainActor in deliverLines(batch, false) }
        }
        let activity = launchesGame
            ? ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                    reason: "A game started by Siliconium is running")
            : nil
        p.terminationHandler = { [weak self] process in
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            pipe.fileHandleForReading.readabilityHandler = nil
            let tail = lineBuf.drainAndFinish(from: pipe.fileHandleForReading)
            Task { @MainActor in
                if !tail.isEmpty { deliverLines(tail, true) }
                let waitingForExternalGame = gameWindow?.startsOutsideScript == true && process.terminationStatus == 0
                if gameWindow != nil && !waitingForExternalGame, self?.task === process {
                    self?.gameWindowTask?.cancel()
                    self?.gameWindowTask = nil
                }
                if self?.bo2Session === process { self?.bo2Session = nil }
                if title != nil && !waitingForExternalGame { self?.progress = nil }
                if stepAside, process.terminationStatus != 0, self?.error == nil {
                    self?.error = "Plutonium stopped unexpectedly. Choose Show Logs for details and try again."
                }
                if script == "steam.sh", args.first == "open-console" || args.first == "console",
                   process.terminationStatus != 0, self?.error == nil {
                    self?.error = "Could not open Steam Console (exit \(process.terminationStatus)). Choose Show Logs for details and try again."
                }
                if script == "steam.sh", args.first == "logout",
                   process.terminationStatus != 0, self?.error == nil {
                    self?.error = "Could not log out of Steam (exit \(process.terminationStatus)). Choose Show Logs for details and try again."
                }
                let hadError = self?.error != nil
                if hadError {
                    self?.dismissDirectLaunchHUD()
                    self?.isDirectLaunchSession = false
                    self?.directLaunchAutoClose = false
                }
                if stepAside || (gameWindow != nil && !waitingForExternalGame && (self?.directLaunchAutoClose != true || hadError)) {
                    self?.showMainWindow()
                }
                self?.refreshStatusSnapshot()
                self?.refreshToken += 1
                done?()
            }
        }
        do {
            try p.run()
            if stepAside { showSetupNote(hint: noteHint) }
            if (script == "prepare-shaders.sh" && args.first == "bo2") ||
                (script == "launch.sh" && args.count >= 2 &&
                 (args[0] == "bo2" || (["steam", "own"].contains(args[0]) && args[1].hasPrefix("bo2-")))) {
                bo2Session = p
            }
            if let trackSteamKey { steamDownloadProcesses[trackSteamKey] = p }
            // A secondary client command must never replace the game that Stop tracks.
            if launchesGame || (title == nil && running == nil) { task = p }
            if let gameWindow { watchForGameWindow(gameWindow, launch: p) }
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            dismissDirectLaunchHUD()
            isDirectLaunchSession = false
            directLaunchAutoClose = false
            if stepAside || gameWindow != nil { showMainWindow() }
            if gameWindow != nil {
                runningColdWar = false
                runningBO6 = false
                runningMW4 = false
                running = nil
            }
            if script == "steam.sh", let firstArg = args.first {
                if firstArg == "open" { openingSteam = false }
                if firstArg == "open-console" || firstArg == "console" { openingSteamConsole = false }
                if firstArg == "logout" { loggingOutSteam = false }
                if firstArg == "store" || firstArg == "workshop" { steamActionCount = max(0, steamActionCount - 1) }
            }
            self.error = "Cannot run \(script): \(error.localizedDescription)"
            progress = nil
        }
    }
}
