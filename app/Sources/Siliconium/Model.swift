import AppKit
import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension COD3Files {
    /// The session lock can outlive its process. Only reattach to a private
    /// executable, and for native games require the last verified revision.
    static func isPrivateRuntime(_ executable: URL) -> Bool {
        let root = Paths.home.resolvingSymlinksInPath().appendingPathComponent("cod3")
        let path = executable.resolvingSymlinksInPath().path
        if let bundled = COD3Files.bundledNativeEngine(kitRoot: Paths.kit),
           path == bundled.resolvingSymlinksInPath().path {
            return true
        }
        if path == root.appendingPathComponent("PCSX2.app/Contents/MacOS/PCSX2").path { return true }
        guard let verified = try? String(contentsOf: root.appendingPathComponent("disc-verified"), encoding: .utf8),
              let revision = verified.split(separator: " ", maxSplits: 1).first,
              revision.range(of: #"^(SLUS-21426|SLES-5416[678])_[0-9A-F]{8}\z"#, options: .regularExpression) != nil
        else { return false }
        return path == root.appendingPathComponent("native/\(revision)/Call of Duty 3.app/Contents/MacOS/COD3").path
    }

    static var downloads: URL {
        if Paths.isCustomHome { return Paths.previewPickerFolder ?? Paths.home.appendingPathComponent("Downloads") }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    }

    /// Check only top-level ISO files. Prefer the known US filename if its
    /// boot record agrees. Multiple other matches require an explicit choice.
    static func discover(preferredName: String) -> (disc: Disc?, ambiguous: Bool) {
        let directory = downloads
        if let us = try? inspect(directory.appendingPathComponent(preferredName)), us.serial == "SLUS-21426" {
            return (us, false)
        }
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)
        var match: Disc?
        for file in files ?? [] where file.pathExtension.lowercased() == "iso" {
            if Task.isCancelled { return (nil, false) }
            guard let disc = try? inspect(file) else { continue }
            if match != nil { return (nil, true) }
            match = disc
        }
        return (match, false)
    }
}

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
    var iw8ClientProblem: String? = nil
    var iw8IsVerdansk: Bool { iw8BuildInfo.isVerdansk }
    var iw8IsV138: Bool { iw8BuildInfo.isV138 }
    var iw8NativeKit = false
    var iw8CrossArchKit = false
    var iw8xInstalled = false
    var iw8xWebView2Installed = false
    var iw8xPrefixExists = false
    var coldWarCrossArchKit = false
    var bo6CrossArchKit: Bool { coldWarCrossArchKit }
    var mw2EnhancedDX12Kit = false
    var mw2EnhancedMetalFXKit = false
    var ownFolders: [String: URL] = [:]
    var cod3BIOS: URL?
    var cod3Disc: COD3Files.Disc?
    var cod3Ambiguous = false
    var cod3Preflight: COD3Files.PreflightReport? = nil
    var cod3Ready: Bool { cod3Disc != nil }

    mutating func updateIW8Folder(_ folder: URL) {
        let installation = IW8Folder(folder, sharedClient: Paths.home.appendingPathComponent("iw8mod/iw8-mod.exe"))
        iw8HasDriver = installation.hasDriver
        iw8BuildInfo = installation.buildInfo
        iw8DiscordDLL = installation.discordDLLState
        iw8ClientProblem = installation.clientProblem
        // Keep the folder selectable so the user gets the Play button immediately; missing or
        // invalid iw8-mod.exe is surfaced in-tab and via the MissingClientSheet popup on Play.
        folderProblems[.iw8mod] = installation.manifestProblem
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
        let nativeNtdllPath = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
            ? "payload/bo7/native-wine/x86_64-unix/ntdll.so"
            : "payload/bo7/native-wine/pre27/ntdll.so"
        snap.mw2EnhancedDX12Kit = shared && has("wine/x86_64-windows/d3d12.dll")
            && has(nativeNtdllPath, in: Paths.kit)
        snap.mw2EnhancedMetalFXKit = snap.mw2EnhancedDX12Kit
            && has("wine/x86_64-windows/nvngx-on-metalfx.dll")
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
        let iw8xPrefix = Paths.home.appendingPathComponent("prefix-iw8x-crossarch")
        snap.iw8xPrefixExists = fm.fileExists(atPath: iw8xPrefix.path)
        let iw8xExe = iw8xPrefix.appendingPathComponent("drive_c/Program Files/IW8x/IW8x.exe")
        snap.iw8xInstalled = fm.fileExists(atPath: iw8xExe.path)
        let wv2AppDir = iw8xPrefix.appendingPathComponent("drive_c/Program Files (x86)/Microsoft/EdgeWebView/Application")
        if let versions = try? fm.contentsOfDirectory(atPath: wv2AppDir.path) {
            snap.iw8xWebView2Installed = versions.contains { ver in
                fm.fileExists(atPath: wv2AppDir.appendingPathComponent(ver)
                    .appendingPathComponent("EBWebView/x64/EmbeddedBrowserWebView.dll").path)
            }
        }
        for game in Game.allCases {
            guard let key = game.folderKey, let path = settings[key], !path.isEmpty else { continue }
            let url = URL(fileURLWithPath: path)
            let hasMarker: Bool
            if game == .iw8mod || game == .iw8x {
                hasMarker = IW8Folder.hasFile(in: url, named: IW8Folder.gameExecutables)
            } else if game == .t9mod {
                hasMarker = AppState.resolveEntryCaseInsensitive("BlackOpsColdWar.exe", in: url) != nil
            } else if game == .iw6x {
                hasMarker = AppState.resolveEntryCaseInsensitive("iw6mp64_ship.exe", in: url) != nil
                    || AppState.resolveEntryCaseInsensitive("iw6sp64_ship.exe", in: url) != nil
            } else if game == .s1x {
                hasMarker = AppState.resolveEntryCaseInsensitive("s1_mp64_ship.exe", in: url) != nil
                    || AppState.resolveEntryCaseInsensitive("s1_sp64_ship.exe", in: url) != nil
            } else {
                let marker = game == .iw7mod ? "iw7_ship.exe" : game == .horizonmw ? "h1_mp64_ship.exe" : "zone"
                hasMarker = fm.fileExists(atPath: url.appendingPathComponent(marker).path)
            }
            if hasMarker {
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
        // A PS2 image is only ready after the off-main disc identity check.
        for title in OwnGameTitle.catalog where title.id != "cod3" {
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
    nonisolated static func computeFull(settings: Settings, discoverCOD3: Bool = false) -> StatusSnapshot {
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
            if title.id == "cod3" {
                // An explicit selection, even on a disconnected drive, takes
                // priority over any similarly named file in Downloads.
                if let path = settings[title.folderKey] {
                    snap.cod3Disc = try? COD3Files.inspect(URL(fileURLWithPath: path))
                } else if discoverCOD3, settings["COD3_SEARCH_ISO"] != "0" {
                    (snap.cod3Disc, snap.cod3Ambiguous) = COD3Files.discover(preferredName: title.mode.exe)
                }
                if let bios = settings["COD3_BIOS"] {
                    let url = URL(fileURLWithPath: bios)
                    if COD3Files.isBIOS(url) { snap.cod3BIOS = url }
                }
                snap.cod3Preflight = COD3Files.PreflightReport.inspectBuildReadiness(
                    cod3Root: Paths.home.appendingPathComponent("cod3"),
                    kitRoot: Paths.kit,
                    disc: snap.cod3Disc,
                    allowBundledEngine: settings["COD3_SAINT_LO"] != "1"
                )
                validOwn[title.id] = snap.cod3Disc?.url
                continue
            }
            guard let url = snap.ownFolders[title.id] else { continue }
            let resolved = AppState.resolveOwnFolder(title, url)
            if AppState.checkOwnFolderProblem(title, resolved) == nil {
                validOwn[title.id] = resolved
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
    let audioOutputs = AudioOutputMonitor()
    let livePlayers = LivePlayerMonitor()
    @Published var progress: String?          // a running setup step
    @Published var cod3Progress: COD3Files.PipelineProgress? = nil
    @Published private(set) var runningColdWar = false
    @Published private(set) var runningMW19 = false
    @Published private(set) var runningBO6 = false
    @Published private(set) var runningBO7 = false
    @Published private(set) var runningMW4 = false
    @Published private(set) var runningIWDX12: String? = nil
    @Published private(set) var runningSteamTitleId: String? = nil
    @Published private(set) var runningSteamModeId: String? = nil
    private var userStoppedTask: Process? = nil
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
            // path (or recent fallback log) on dismissal, but never reuse it for a different error.
            if let error {
                errorLog = ProcessOutput.errorLog(in: error)
                    ?? ProcessOutput.recentErrorLog(in: Paths.home.appendingPathComponent("logs"))
            }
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
    @Published var plutoniumModsGame: Game?      // the Plutonium Mod Browser sheet shown over the window
    @Published var plutoniumModProgress: PlutoniumModInstallProgress?
    @Published var plutoniumModError: String?
    @Published var installedPlutoniumMods: [String: [InstalledPlutoniumMod]] = [:]
    @Published var plutoniumModCatalog: [PlutoniumModEntry] = PlutoniumModCatalog.loadCachedOrBuiltIn()
    @Published var plutoniumCatalogRefreshing = false
    @Published var zdProgress: String?
    private var plutoniumModTask: Task<Void, Never>?
    private var plutoniumCatalogLastFetch: Date?
    private var zdProcess: Process?
    private var zdUserCancelled = false
    private var zdLastError: String?
    @Published var steamSettingsTarget: SteamSettingsTarget?  // per-game settings panel for Steam / Offline titles
    @Published var showMW4TexturesSheet = false
    @Published var mw4TexturesInspection: MW4TexturesInspection?
    @Published var mw4ProfileDiagnostics: MW4ProfileTextureDiagnostics?
    @Published var mw4TexturesBusy = false
    @Published var mw4TexturesError: String?
    @Published var mw4WritableExternalDrives: [ExternalDriveInfo] = []
    @Published var x87Latest: String?
    @Published var mw2EnhancedVersion: String?
    private var checkingMW2Enhanced = false
    private var pendingForceMW2Enhanced = false
    @Published var refreshToken = 0           // bumped to re-read statuses
    @Published var toast: String?             // brief confirmation banner (copied link, created shortcut)
    /// The Bluetooth/Input Monitoring explanation was shown in this run.
    var didOfferBluetoothAccess = false
    @Published var inputHelpTitle: String?
    @Published var showControllerHelpSheet = false
    @Published var pendingBluetoothLaunchPrompt: BluetoothPreLaunchPrompt?
    @Published var showPermissionsSheet = false
    @Published var showSupportSheet = false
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
    private var directLaunchTask: Task<Void, Never>?
    private var lastExternalURL: (url: URL, at: Date)?
    private var directLaunchHUD: NSPanel?
    private var directLaunchHUDModel: DirectLaunchHUDModel?
    private var toastTask: Task<Void, Never>?

    private var checkedForAppUpdateOnLaunch = false
    private var checkingForAppUpdate = false
    private var snapshotTask: Task<Void, Never>?
    private var mw4TexturesInspectTask: Task<Void, Never>?
    private var mw4TexturesSelectionGen: UInt64 = 0
    private var bo6PreLaunchDetecting = false
    private var discoverCOD3 = false
    private var cod3Session: Process?
    private var resumedCOD3: NSRunningApplication?
    private var task: Process?
    // The Steam and local-file launchers use a generic game ID. Preparation
    // also runs a game but has no running tile. Track the actual child.
    private var bo2Session: Process?
    var bo2SessionActive: Bool { running == .bo2 || bo2Session?.isRunning == true }
    private var gameWindowTask: Task<Void, Never>?
    private var iw8xGameBootTask: Task<Void, Never>?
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
        livePlayers.isPausedForGame = { [weak self] in
            guard let self else { return true }
            return self.running != nil || self.runningColdWar || self.runningMW19
                || self.runningBO6 || self.runningBO7 || self.runningMW4 || self.runningIWDX12 != nil
        }
        // A game left running from an earlier session of the app
        if let game = Self.activeCOD3Game {
            resumedCOD3 = game
            running = .ownFiles
            beginDiscordActivity(forID: "cod3")
            Task { [weak self] in
                while !game.isTerminated { try? await Task.sleep(for: .seconds(1)) }
                self?.resumedCOD3 = nil
                self?.running = nil
            }
        } else if Self.engineRunning {
            let bo6Active = Self.bo6Running
            let mw4Active = !bo6Active && Self.mw4Running
            let cwActive = !bo6Active && !mw4Active && Self.coldWarRunning
            runningBO6 = bo6Active
            runningMW4 = mw4Active
            running = (bo6Active || mw4Active) ? .ownFiles
                : (cwActive ? (loaded["LAST_GAME"].flatMap(Game.init(rawValue:)) ?? .t9mod)
                            : (loaded["LAST_GAME"].flatMap(Game.init(rawValue:)) ?? .bo1))
            runningColdWar = cwActive || (!bo6Active && !mw4Active && running == .t9mod)
            if running == .steam {
                if runningColdWar {
                    runningSteamTitleId = "coldwar"
                    runningSteamModeId = "play"
                }
            }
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
        refreshBO6Status()
        refreshIW8xStatus()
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
        let discover = discoverCOD3
        snapshotTask?.cancel()
        snapshotTask = Task.detached(priority: .userInitiated) {
            let computed = StatusSnapshot.computeFull(settings: currentSettings, discoverCOD3: discover)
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
        let useSteamPrefix = (lastGame == "ownFiles" || lastGame == "cod4x" || lastGame == "iw6x" || lastGame == "s1x" || lastGame == "iw7mod" || lastGame == "horizonmw") && snapshot.steamPrefixReady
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
        if game == .iw6x {
            let paths = [url.standardizedFileURL.path.lowercased(), url.resolvingSymlinksInPath().path.lowercased()]
            if paths.contains(where: { $0.contains("/steamapps/common/") || $0.hasSuffix("/steamapps/common") }) {
                return "IW6X cannot use a Steam Library folder. Download Ghosts in CB Launcher (or use your own standalone Ghosts folder) and select it here."
            }
            guard resolveEntryCaseInsensitive("iw6mp64_ship.exe", in: url) != nil
                || resolveEntryCaseInsensitive("iw6sp64_ship.exe", in: url) != nil else {
                return "That is not a Windows Ghosts folder: choose the one with iw6mp64_ship.exe or iw6sp64_ship.exe."
            }
            return nil
        }
        if game == .s1x {
            let paths = [url.standardizedFileURL.path.lowercased(), url.resolvingSymlinksInPath().path.lowercased()]
            if paths.contains(where: { $0.contains("/steamapps/common/") || $0.hasSuffix("/steamapps/common") }) {
                return "S1X Client cannot use a Steam Library folder. Download Advanced Warfare in CB Launcher (or use your own standalone Advanced Warfare folder) and select it here."
            }
            guard resolveEntryCaseInsensitive("s1_mp64_ship.exe", in: url) != nil
                || resolveEntryCaseInsensitive("s1_sp64_ship.exe", in: url) != nil else {
                return "That is not a Windows Advanced Warfare folder: choose the one with s1_mp64_ship.exe or s1_sp64_ship.exe."
            }
            return nil
        }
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
            guard IW8Folder.hasFile(in: url, named: IW8Folder.gameExecutables) else {
                return "That is not a Windows Modern Warfare (2019) folder: choose the one with ModernWarfare.exe or game_dx12_ship_replay.exe."
            }
            return nil
        }
        if game == .iw8x {
            guard IW8Folder.hasFile(in: url, named: IW8Folder.gameExecutables) else {
                return "That is not a Windows Modern Warfare (2019) folder: choose the one with game_dx12_ship_replay.exe or ModernWarfare.exe."
            }
            return nil
        }
        if game == .t9mod {
            if url.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasPrefix(".MacPacker-") }) {
                return "Wait for extraction to finish, then choose the final Cold War folder."
            }
            guard resolveEntryCaseInsensitive("BlackOpsColdWar.exe", in: url) != nil else {
                return "That is not a Windows Black Ops: Cold War folder: choose the one with BlackOpsColdWar.exe."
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
        case .plutonium, .iw6x, .s1x, .iw7mod, .horizonmw, .iw8mod, .iw8x, .ownFiles, .bo3, .steam, .battlenet, .t9mod, .t10mod, .kronos, .alterware:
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
        case .iw6x: "Download Ghosts through CB Launcher first, then click Choose to link its folder in Siliconium (the folder with iw6mp64_ship.exe or iw6sp64_ship.exe, not a Steam Library folder)."
        case .s1x: "Download Advanced Warfare through CB Launcher first, then click Choose to link its folder in Siliconium (the folder with s1_mp64_ship.exe or s1_sp64_ship.exe, not a Steam Library folder)."
        case .iw7mod: "Choose the Windows folder containing iw7_ship.exe, common.ff and main/. Play starts IW7-Mod through CB Launcher. Steam downloads run from a separate copy."
        case .horizonmw: "Choose your Modern Warfare Remastered Multiplayer folder (Windows game files, with h1_mp64_ship.exe; if Horizon MW is already installed with hmw-mod.exe it launches right away, otherwise open HMW Launcher from this tab to install or verify it)."
        case .iw8mod: "Choose your Modern Warfare (2019) folder containing ModernWarfare.exe or game_dx12_ship_replay.exe (supported builds: 1.38 MP + Warzone, 1.44 Warzone, and 1.64 / 1.67 Warzone; Campaign files are not required). Requires iw8-mod.exe from the Nebula Discord server placed inside the game folder."
        case .iw8x: "Optionally choose an existing Modern Warfare (2019) folder containing game_dx12_ship_replay.exe or ModernWarfare.exe so Siliconium mounts it at C:\\iw8x-game inside IW8x."
        case .t9mod: "Choose the Windows Black Ops: Cold War folder containing BlackOpsColdWar.exe (from Steam Library or Your Own Game Files)."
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
        }
    }

    func iw8xRuntime() -> IW8Runtime {
        IW8Runtime.resolve(settings.values, warzone: true, hasDriver: false,
                           nativeKit: snapshot.iw8NativeKit,
                           crossArchKit: snapshot.coldWarCrossArchKit,
                           buildFamily: .unknown)
    }

    func iw8xDescription() -> String {
        // kit/iw8x.sh defaults to D3DM_MTL4=0 (Metal 3).
        iw8xRuntime().description(IW8Preferences(iw8x: settings.values),
                                  macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                                  warzone: false, isVerdansk: false, isV138: false)
    }

    var iw8xRuntimeReady: Bool {
        iw8xRuntime() == .crossarch
    }

    func iwDX12Runtime(for titleId: String) -> IWDX12Runtime {
        IWDX12Runtime.resolve(settings.values, prefix: titleId.uppercased(),
                              nativeKit: snapshot.iw8NativeKit,
                              crossArchKit: snapshot.coldWarCrossArchKit)
    }

    func iwDX12Description(for titleId: String) -> String {
        iwDX12Runtime(for: titleId)
            .description(IWDX12Preferences(settings.values, prefix: titleId.uppercased()),
                         macOS: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    func iwDX12RuntimeReady(for titleId: String) -> Bool {
        switch iwDX12Runtime(for: titleId) {
        case .needsGPTK4, .needsMacOS27: return false
        case .crossarch: return true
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
    /// Tracks the sidebar tab shown in ContentView and anchors it across game
    /// hide/unhide cycles so returning from a game never jumps tabs.
    var currentSidebarSelection: Game?
    var preLaunchSidebarSelection: Game?
    private var preLaunchRestoreGen: UInt64 = 0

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

    struct BO6Status: Equatable, Sendable {
        var installed = false
        var folder = ""
        var gameDir = ""
        var everythingInstalled = false
        var packs: [String: String] = [
            "Zombies": "missing",
            "Multiplayer": "missing",
            "Campaign": "missing",
        ]
        var installedLanguages: Set<String> = []
        var cachedUser = ""
        var hasSavedToken = false
        var depotDownloaderInstalled = false
        var gptk4Installed = false
        var gptk4Version = ""
        var crossArchInstalled = false
        var defaultDir = ""
        var t10ModInstalled = false
        var t10ModPath = ""
        var ownDir = ""
        var ownBuildKind: BO6BuildKind = .none
        var ownSizeGB = 0
        var ownUsesT10 = false

        var orderedParts: [(name: String, state: String)] {
            ["Zombies", "Multiplayer", "Campaign"].map { ($0, packs[$0] ?? "missing") }
        }
        var installedCorePackCount: Int {
            orderedParts.filter { $0.state == "installed" }.count
        }
        func isPackInstalled(_ packId: String) -> Bool {
            switch packId {
            case "everything": return everythingInstalled
            case "zombies": return packs["Zombies"] == "installed"
            case "multiplayer": return packs["Multiplayer"] == "installed"
            case "campaign": return packs["Campaign"] == "installed"
            default: return false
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
        var kronosLauncherInstalled = false
        var kronosLauncherPath = ""
        var gptk4Installed = false
        var gptk4Version = ""
        var crossArchInstalled = false
        var activeEngine = "crossarch"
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
    struct IW8xStatus: Equatable, Sendable {
        var installed = false
        var webView2 = false
        var gptk4 = false
        var installedGamePath = ""
        var shadersWarm = false
    }

    private var bo7StatusRefreshing = false
    private var bo6StatusRefreshing = false
    private var bo6StatusNeedsRefresh = false
    private var iw8xStatusRefreshing = false
    private var iw8xStatusNeedsRefresh = false
    @Published var iw8xDetectedGamePath: String = ""
    @Published var iw8xShadersWarm: Bool = false
    @Published var iw8xStatusLoaded: Bool = false
    struct PendingMW19SteamLaunch: Identifiable {
        let id = UUID()
        let title: SteamTitle
        let mode: SteamTitle.Mode
        let fixOverride: String?
        var withT9: Bool = false
    }
    @Published var pendingMW19SteamLaunch: PendingMW19SteamLaunch? = nil
    struct MissingClientPrompt: Identifiable {
        let id = UUID()
        let kind: UserClientRequirement
        let gameFolder: URL?
        let problemDetail: String?
        let onRetry: @MainActor () -> Void
    }
    @Published var missingClientPrompt: MissingClientPrompt? = nil
    @Published var showStorageCleanupSheet = false
    @Published var storageCleanupInitialGameID: String? = nil
    /// Call of Duty: Black Ops 6 (Own Files / T10-Mod) status.
    @Published var bo6Status = BO6Status()
    /// Call of Duty: Black Ops 7 (Kronos Depot Downloader + Kronos Launcher) state.
    @Published var bo7Status = BO7Status()
    @Published var bo7Download: BO7DownloadProgress? = nil
    @Published var bo7AuthPrompt: BO7AuthPrompt? = nil
    @Published var bo7DownloadError: String? = nil
    @Published var showBO7DownloadSheet = false
    @Published var showBO7GPTK4Sheet = false
    @Published var showMW2GPTK4Sheet = false
    @Published var ownGPTK4SheetTitle: OwnGameTitle? = nil
    @Published var bo7GPTK4Importing = false
    @Published var bo7GPTK4Error: String? = nil
    private var bo7DownloadProcess: Process? = nil
    private var bo7DownloadInput: Pipe? = nil
    private var bo7DownloadOpID: UInt64 = 0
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

    nonisolated private static func parseBO6StatusOutput(_ raw: String) -> BO6Status {
        var kv: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                kv[String(parts[0])] = String(parts[1])
            }
        }
        var st = BO6Status()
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
        st.gptk4Installed = kv["gptk4"] == "installed"
        st.gptk4Version = kv["gptk4_version"] ?? ""
        st.crossArchInstalled = kv["crossarch"] == "installed"
        st.defaultDir = kv["default_dir"] ?? ""
        st.t10ModInstalled = kv["t10_mod"] == "installed"
        st.t10ModPath = kv["t10_mod_path"] ?? ""
        st.ownDir = kv["own_dir"] ?? ""
        st.ownBuildKind = BO6BuildKind(rawValue: kv["own_build_kind"] ?? "none") ?? .none
        st.ownSizeGB = Int(kv["own_size_gb"] ?? "0") ?? 0
        st.ownUsesT10 = kv["own_uses_t10"] == "yes"
        return st
    }

    nonisolated static func parseIW8xStatusOutput(_ raw: String) -> IW8xStatus {
        var kv: [String: String] = [:]
        for line in raw.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                kv[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                    String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        var st = IW8xStatus()
        st.installed = kv["installed"] == "1"
        st.webView2 = kv["webview2"] == "1"
        st.gptk4 = kv["gptk4"] == "1"
        st.installedGamePath = kv["installed_game_path"] ?? ""
        st.shadersWarm = kv["shaders_warm"] == "1"
        return st
    }

    func refreshIW8xStatus() {
        if iw8xStatusRefreshing {
            iw8xStatusNeedsRefresh = true
            return
        }
        iw8xStatusRefreshing = true
        iw8xStatusNeedsRefresh = false
        Task.detached(priority: .utility) {
            let (raw, ok) = Self.captureChecked("iw8x.sh", ["status"])
            let status = ok ? Self.parseIW8xStatusOutput(raw) : IW8xStatus()
            await MainActor.run {
                self.iw8xStatusRefreshing = false
                if ok {
                    if self.iw8xDetectedGamePath != status.installedGamePath {
                        self.iw8xDetectedGamePath = status.installedGamePath
                    }
                    if self.iw8xShadersWarm != status.shadersWarm {
                        self.iw8xShadersWarm = status.shadersWarm
                    }
                    if !self.iw8xStatusLoaded {
                        self.iw8xStatusLoaded = true
                    }
                }
                if self.iw8xStatusNeedsRefresh {
                    self.iw8xStatusNeedsRefresh = false
                    self.refreshIW8xStatus()
                }
            }
        }
    }

    func refreshBO6Status() {
        if bo6StatusRefreshing {
            bo6StatusNeedsRefresh = true
            return
        }
        bo6StatusRefreshing = true
        bo6StatusNeedsRefresh = false
        Task.detached(priority: .utility) {
            let raw = Self.capture("bo6.sh", ["status"])
            let status = Self.parseBO6StatusOutput(raw)
            await MainActor.run {
                self.bo6StatusRefreshing = false
                if self.bo6Status != status { self.bo6Status = status }
                if self.bo6StatusNeedsRefresh {
                    self.bo6StatusNeedsRefresh = false
                    self.refreshBO6Status()
                }
            }
        }
    }

    /// True when the selected Own Files Black Ops 6 folder is detected as a full build
    /// (>120 GB or full-game markers) requiring T10-Mod exclusively.
    var bo6OwnIsFullBuild: Bool {
        guard let ownTitle = OwnGameTitle.catalog.first(where: { $0.id == "bo6" }),
              let folder = ownFolder(for: ownTitle) else { return false }
        if !bo6Status.ownDir.isEmpty {
            let statusPath = URL(fileURLWithPath: bo6Status.ownDir).standardizedFileURL.path
            if statusPath == folder.standardizedFileURL.path {
                return bo6Status.ownBuildKind == .full
            }
        }
        // Fast local fallback before `bo6.sh status` returns for this exact folder.
        if Self.resolveEntryCaseInsensitive(".siliconium-bo6-packs.json", in: folder) != nil { return true }
        let hasSp24 = Self.resolveEntryCaseInsensitive("sp24/sp24-cod.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("sp24-cod.exe", in: folder) != nil
        let hasFullExe = Self.resolveEntryCaseInsensitive("cod-cod24.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("cod24-cod.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("cod24/cod24-cod.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("mp24-cod.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("cod24/mp24-cod.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("cod.exe", in: folder) != nil
            || Self.resolveEntryCaseInsensitive("t10-mod.exe", in: folder) != nil
        return !hasSp24 && hasFullExe
    }

    /// Resolves user-supplied `t10-mod.exe` for a specific Black Ops 6 source folder (Steam or Own Files)
    /// plus the shared user drop-in locations matching `kit/bo6.sh` (`$SIL_HOME/t10mod/t10-mod.exe`,
    /// `$SIL_HOME/payload/bo6/t10-mod.exe`). Siliconium never bundles `t10-mod.exe`.
    func t10ModPath(for gameFolder: URL?) -> String? {
        if let gameFolder {
            if UserClientRequirement.t10Mod.localEntryConflict(in: gameFolder) != nil {
                return nil
            }
            if let local = Self.resolveEntryCaseInsensitive("t10-mod.exe", in: gameFolder),
               UserClientRequirement.isValidRegularFile(local, requirePE: true, expectedDLL: false) {
                return local.path
            }
            if let nested = Self.resolveEntryCaseInsensitive("cod24/t10-mod.exe", in: gameFolder),
               UserClientRequirement.isValidRegularFile(nested, requirePE: true, expectedDLL: false) {
                return nested.path
            }
        }
        let sharedCandidates = [
            Paths.home.appendingPathComponent("t10mod/t10-mod.exe"),
            Paths.home.appendingPathComponent("payload/bo6/t10-mod.exe"),
        ]
        for candidate in sharedCandidates where UserClientRequirement.isValidRegularFile(candidate, requirePE: true, expectedDLL: false) {
            return candidate.path
        }
        return nil
    }

    /// Resolves user-supplied `KronosLauncher.exe` for a Black Ops 7 folder plus the shared
    /// user drop-in location matching `kit/bo7-kronos.sh` (`$SIL_HOME/kronos/KronosLauncher.exe`).
    /// Siliconium never bundles `KronosLauncher.exe`.
    func kronosLauncherPath(for gameFolder: URL?) -> String? {
        if let gameFolder {
            if UserClientRequirement.kronos.localEntryConflict(in: gameFolder) != nil {
                return nil
            }
            if let local = Self.resolveEntryCaseInsensitive("KronosLauncher.exe", in: gameFolder),
               UserClientRequirement.isValidRegularFile(local, requirePE: true, expectedDLL: false) {
                return local.path
            }
        }
        let shared = Paths.home.appendingPathComponent("kronos/KronosLauncher.exe")
        if UserClientRequirement.isValidRegularFile(shared, requirePE: true, expectedDLL: false) {
            return shared.path
        }
        let sharedDir = Paths.home.appendingPathComponent("kronos")
        if let attrs = try? FileManager.default.attributesOfItem(atPath: sharedDir.path),
           attrs[.type] as? FileAttributeType == .typeDirectory,
           let local = Self.resolveEntryCaseInsensitive("KronosLauncher.exe", in: sharedDir),
           UserClientRequirement.isValidRegularFile(local, requirePE: true, expectedDLL: false) {
            return local.path
        }
        return nil
    }

    func bo6OwnGameFolder() -> URL? {
        if let ownTitle = OwnGameTitle.catalog.first(where: { $0.id == "bo6" }),
           let folder = ownFolder(for: ownTitle) {
            return folder
        }
        if let raw = settings["OWN_BO6_DIR"], !raw.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: raw, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: raw)
            }
        }
        return nil
    }

    func bo7GameFolder() -> URL? {
        let fm = FileManager.default
        let candidates: [String] = [
            bo7Status.folder,
            settings["BO7_DIR"] ?? "",
            Paths.steamPrefix.appendingPathComponent("drive_c/Program Files (x86)/Steam/steamapps/common/Call of Duty Black Ops 7").path,
            Paths.home.appendingPathComponent("games/Call of Duty Black Ops 7").path,
        ]
        for path in candidates where !path.isEmpty {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path)
            }
        }
        return nil
    }

    /// Mirrors `kit/bo7-kronos.sh`: KronosLauncher.exe is required whenever `BO7_USE_LAUNCHER != 0`
    /// (the default) or when direct-launch prerequisites (`cod25-cod.exe`, `XINPUT9_1_0.dll`, `Randgrid.sys`) are absent.
    func bo7RequiresKronosLauncher(in bo7Folder: URL?) -> Bool {
        if settings["BO7_USE_LAUNCHER"] != "0" { return true }
        guard let bo7Folder else { return true }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let cod25Sub = bo7Folder.appendingPathComponent("cod25")
        let cod25Root = (fm.fileExists(atPath: cod25Sub.path, isDirectory: &isDir) && isDir.boolValue) ? cod25Sub : bo7Folder
        let hasExe = fm.fileExists(atPath: cod25Root.appendingPathComponent("cod25-cod.exe").path)
        let hasXInput = fm.fileExists(atPath: cod25Root.appendingPathComponent("XINPUT9_1_0.dll").path)
        let hasRandgrid = fm.fileExists(atPath: bo7Folder.appendingPathComponent("Randgrid.sys").path)
            || fm.fileExists(atPath: cod25Root.appendingPathComponent("Randgrid.sys").path)
        return !(hasExe && hasXInput && hasRandgrid)
    }

    /// Live readiness check for any of the user-supplied third-party clients.
    func resolvedUserClientPath(for kind: UserClientRequirement, in gameFolder: URL?) -> String? {
        switch kind {
        case .t10Mod:
            return t10ModPath(for: gameFolder)
        case .iw8Mod:
            let shared = Paths.home.appendingPathComponent("iw8mod/iw8-mod.exe")
            if let gameFolder {
                let check = IW8Folder(gameFolder, sharedClient: shared)
                guard check.clientProblem == nil else { return nil }
                if let local = Self.resolveEntryCaseInsensitive("iw8-mod.exe", in: gameFolder) {
                    return local.path
                }
                return shared.path
            }
            return UserClientRequirement.isValidRegularFile(shared, requirePE: true, expectedDLL: false) ? shared.path : nil
        case .iw8x:
            let exe = Paths.home.appendingPathComponent("prefix-iw8x-crossarch/drive_c/Program Files/IW8x/IW8x.exe")
            return FileManager.default.fileExists(atPath: exe.path) ? exe.path : nil
        case .kronos:
            return kronosLauncherPath(for: gameFolder)
        }
    }

    /// Returns a specific conflict message when an invalid/empty/symlink/duplicate file exists
    /// at the expected path (as opposed to simply not being installed yet).
    func userClientConflictDetail(for kind: UserClientRequirement, in gameFolder: URL?) -> String? {
        guard let gameFolder else { return nil }
        switch kind {
        case .iw8Mod:
            let problem = IW8Folder(gameFolder, sharedClient: Paths.home.appendingPathComponent("iw8mod/iw8-mod.exe")).clientProblem
            if let problem, !problem.contains("is not installed yet") {
                return problem
            }
            return nil
        case .iw8x:
            return nil
        case .t10Mod, .kronos:
            return kind.localEntryConflict(in: gameFolder)
        }
    }

    func presentMissingClient(_ kind: UserClientRequirement, gameFolder: URL?,
                              problemDetail: String? = nil, goTo tab: Game? = nil,
                              retry: @escaping @MainActor () -> Void) {
        let wasDirectOrHidden = isDirectLaunchSession || !userSawMainWindow
        if isDirectLaunchSession {
            promoteDirectLaunchToFullWindow()
        }
        if let tab, wasDirectOrHidden {
            goTo = tab
        }
        missingClientPrompt = MissingClientPrompt(
            kind: kind,
            gameFolder: gameFolder,
            problemDetail: problemDetail,
            onRetry: retry
        )
    }

    /// Lets the user pick `IW8x.msi`, validates its OLE/CFB MSI header, and installs
    /// Microsoft Edge WebView2 Runtime + IW8x into an isolated CrossArch Wine prefix.
    func promptInstallIW8xMSI() -> Result<URL, IW8FolderError> {
        guard progress == nil, running == nil else {
            return .failure(.message("Wait for the current task or game to finish before installing IW8x."))
        }
        if !iw8xRuntimeReady {
            let msg = iw8xRuntime() == .needsMacOS27
                ? "Modern Warfare (2019) (IW8x) requires macOS 27 or later."
                : "Import the full Apple Game Porting Toolkit 4 disk image (with CrossArchitecture) in IW8x Settings first."
            return .failure(.message(msg))
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Install IW8x.msi"
        panel.message = "Select IW8x.msi to install Microsoft Edge WebView2 Runtime and IW8x into an isolated CrossArch Wine prefix."
        if let msiType = UTType(filenameExtension: "msi") {
            panel.allowedContentTypes = [msiType]
        }
        guard panel.runModal() == .OK, let picked = panel.url else {
            return .failure(.message(""))
        }
        guard UserClientRequirement.isValidMSIInstaller(picked) else {
            return .failure(.message("The selected file (\(picked.lastPathComponent)) is not a valid Windows Installer (.msi) package. Download IW8x.msi from the IW8x Discord server and try again."))
        }
        runScript("iw8x.sh", ["install", picked.path], title: "Installing IW8x…") { [weak self] in
            self?.refreshStatusSnapshot()
            self?.refreshIW8xStatus()
        }
        return .success(picked)
    }

    /// Lets the user pick a downloaded client binary (`t10-mod.exe`, `iw8-mod.exe`, or
    /// `KronosLauncher.exe`) and copies it safely into their game folder (or shared client folder
    /// if no game folder is linked yet).
    func promptImportUserClient(for kind: UserClientRequirement, into gameFolder: URL?) -> Result<URL, IW8FolderError> {
        if kind == .iw8x {
            return promptInstallIW8xMSI()
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Install \(kind.filename)"
        panel.message = "Select \(kind.filename) to copy into your \(kind.gameTitle) folder."
        if let extType = UTType(filenameExtension: kind.fileExtension) {
            panel.allowedContentTypes = [extType]
        }
        guard panel.runModal() == .OK, let picked = panel.url else {
            return .failure(.message(""))
        }
        let src = picked.resolvingSymlinksInPath()
        guard picked.lastPathComponent.lowercased() == kind.filename.lowercased() else {
            return .failure(.message("Please select \(kind.filename) (selected \(picked.lastPathComponent))."))
        }
        guard UserClientRequirement.isValidRegularFile(src, requirePE: true, expectedDLL: kind.expectsDLL) else {
            return .failure(.message("The selected \(picked.lastPathComponent) is not a valid Windows \(kind.fileExtension.uppercased()) binary."))
        }

        let fm = FileManager.default
        let destDir: URL
        if let gameFolder {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: gameFolder.path, isDirectory: &isDir), isDir.boolValue else {
                return .failure(.message("The game folder could not be found. Check your folder selection and try again."))
            }
            if let attrs = try? fm.attributesOfItem(atPath: gameFolder.path),
               attrs[.type] as? FileAttributeType == .typeSymbolicLink {
                return .failure(.message("The game folder is a symbolic link. Open it in Finder and place \(kind.filename) manually."))
            }
            destDir = gameFolder
        } else {
            let sharedDir = Paths.home.appendingPathComponent(kind.sharedSubdir, isDirectory: true)
            do {
                try fm.createDirectory(at: sharedDir, withIntermediateDirectories: true)
            } catch {
                return .failure(.message("Could not create \(sharedDir.path): \(error.localizedDescription)"))
            }
            destDir = sharedDir
        }

        // Reject existing symlink, directory, or case-variant duplicates in destDir.
        let existingEntries = (try? fm.contentsOfDirectory(atPath: destDir.path)) ?? []
        let matches = existingEntries.filter { $0.lowercased() == kind.filename.lowercased() }
        if matches.count > 1 {
            return .failure(.message("Multiple entries match \(kind.filename) in \(destDir.lastPathComponent). Remove the duplicates first."))
        }
        let targetName = matches.first ?? kind.filename
        let destURL = destDir.appendingPathComponent(targetName)
        if !matches.isEmpty {
            if let attrs = try? fm.attributesOfItem(atPath: destURL.path),
               attrs[.type] as? FileAttributeType != .typeRegular {
                return .failure(.message("Refusing to overwrite \(targetName) because it is a folder or symbolic link. Remove it in Finder first."))
            }
            if src.standardizedFileURL == destURL.standardizedFileURL {
                refreshAfterClientImport(kind)
                return .success(destURL)
            }
        }

        let tmpURL = destDir.appendingPathComponent(".sil-client-\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: src, to: tmpURL)
            if fm.fileExists(atPath: destURL.path) {
                _ = try fm.replaceItemAt(destURL, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: destURL)
            }
        } catch {
            try? fm.removeItem(at: tmpURL)
            return .failure(.message("Could not copy \(kind.filename) into \(destDir.lastPathComponent): \(error.localizedDescription)"))
        }

        refreshAfterClientImport(kind)
        return .success(destURL)
    }

    func refreshAfterClientImport(_ kind: UserClientRequirement) {
        switch kind {
        case .iw8Mod:
            if let f = snapshot.folders[.iw8mod] {
                snapshot.updateIW8Folder(f)
            }
            refreshStatusSnapshot()
        case .iw8x:
            refreshStatusSnapshot()
            refreshIW8xStatus()
        case .t10Mod:
            refreshBO6Status()
            refreshStatusSnapshot()
        case .kronos:
            refreshBO7Status()
            refreshStatusSnapshot()
        }
        refreshToken += 1
    }

    func playBO6T10(source: String? = nil) {
        guard progress == nil, running == nil else { return }
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 || !snapshot.coldWarCrossArchKit {
            failDirectLaunch("Black Ops 6 requires macOS 27 or later and Apple GPTK 4 with CrossArchitecture.", goTo: .t10mod)
            return
        }
        let effectiveSource = (source == nil || source == "") ? "own" : source!
        guard let bo6Folder = bo6OwnGameFolder() else {
            failDirectLaunch("Choose your Black Ops 6 folder in Your Own Game Files or the T10-Mod tab first.", goTo: .t10mod)
            return
        }
        if t10ModPath(for: bo6Folder) == nil {
            presentMissingClient(.t10Mod, gameFolder: bo6Folder,
                                 problemDetail: userClientConflictDetail(for: .t10Mod, in: bo6Folder),
                                 goTo: .t10mod) { [weak self] in
                self?.playBO6T10(source: effectiveSource)
            }
            return
        }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil, self.bo7Download == nil else { return }
            self.runningBO6 = true
            self.running = .t10mod
            self.settings["LAST_GAME"] = Game.t10mod.rawValue
            self.settings.save()
            self.beginDiscordActivity(forID: "t10mod")
            let env: [String: String] = ["BO6_T10_SOURCE": effectiveSource]
            self.runScript("launch.sh", ["t10mod", "play"], title: "Opening Black Ops 6 (T10-Mod)…", env: env,
                      gameWindow: .init(executable: "t10-mod.exe", isBO6CrossArch: true,
                                        acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                self?.runningBO6 = false
                self?.running = nil
                Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo6", settings: settings.values)
        let afterBluetooth: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
                return
            }
            launch()
        }
        if requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(gameTitle: "Call of Duty: Black Ops 6", continueLaunch: afterBluetooth) {
            return
        }
        afterBluetooth()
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
        st.kronosLauncherInstalled = kv["kronos_launcher"] == "installed"
        st.kronosLauncherPath = kv["kronos_launcher_path"] ?? ""
        st.gptk4Installed = kv["gptk4"] == "installed"
        st.gptk4Version = kv["gptk4_version"] ?? ""
        st.crossArchInstalled = kv["crossarch"] == "installed"
        st.activeEngine = kv["engine"] ?? "crossarch"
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
        guard bo7DownloadProcess == nil, running == nil, progress == nil else { return }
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

        bo7DownloadOpID &+= 1
        let opID = bo7DownloadOpID
        bo7DownloadProcess = p
        bo7DownloadInput = inPipe
        logStore.append("— Black Ops 7 Kronos Depot Downloader: \(packTitle)")

        let lineBuf = LineStreamBuffer()
        let deliverBO7Lines: @MainActor ([String]) -> Void = { [weak self] batch in
            guard let self, self.bo7DownloadOpID == opID else { return }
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
                guard let self, self.bo7DownloadOpID == opID else { return }
                if !tail.isEmpty { deliverBO7Lines(tail) }
                let wasCancelled = (self.bo7DownloadProcess !== proc)
                if self.bo7DownloadProcess === proc {
                    self.bo7DownloadProcess = nil
                    self.bo7DownloadInput = nil
                }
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
        bo7DownloadOpID &+= 1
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
        if let session = cod3Session, cancelCOD3Setup(session) {
            // Allow the shell's EXIT trap to clean up the private build.
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while session.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
        bo7DownloadOpID &+= 1
        let proc = bo7DownloadProcess
        bo7DownloadProcess = nil
        bo7DownloadInput = nil
        if let proc, proc.isRunning {
            proc.terminate()
        }
        mw3CancelKillTask?.cancel()
        plutoniumFastDLTask?.cancel()
        plutoniumFastDLTask = nil
        plutoniumFastDLDownloader?.cancel()
        plutoniumFastDLDownloader = nil
        plutoniumFastDL = nil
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
                self.refreshBO6Status()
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
            self.refreshBO6Status()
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
        showStorageCleanupSheet = false
        showSupportSheet = false
        showPermissionsSheet = true
    }

    func openStorageCleanup(gameID: String? = nil) {
        guard !isDirectLaunchSession else { return }
        showMainWindow()
        guard !showWelcome else { return }
        showControllerHelpSheet = false
        showPermissionsSheet = false
        showSupportSheet = false
        storageCleanupInitialGameID = gameID
        showStorageCleanupSheet = true
    }

    func openSupport() {
        guard !isDirectLaunchSession else { return }
        showMainWindow()
        guard !showWelcome else { return }
        showControllerHelpSheet = false
        showPermissionsSheet = false
        showStorageCleanupSheet = false
        showSupportSheet = true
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

    /// Non-blocking pre-launch Bluetooth Input Monitoring TCC prompt for
    /// CrossArch games (MW4, BO6, BO7, Cold War, MW19, MWII, MWIII, Vanguard).
    /// Returns true when a prompt sheet is presented and launch should wait for
    /// the user's choice. Returns false (no prompt) when permission is already
    /// granted, no Bluetooth/TCC controller is connected, or running non-interactively.
    func requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(
        gameTitle: String,
        continueLaunch: @escaping @MainActor () -> Void
    ) -> Bool {
        guard !BluetoothControllerAccess.isGranted,
              !didContinueWithoutBluetoothAccess,
              !isDirectLaunchSession,
              userSawMainWindow else {
            return false
        }
        let tccControllers = BluetoothControllerAccess.connectedRequiringTCC()
        guard !tccControllers.isEmpty else { return false }
        pendingBluetoothLaunchPrompt = BluetoothPreLaunchPrompt(
            gameTitle: gameTitle,
            controllers: tccControllers,
            diagnosis: BluetoothControllerAccess.diagnosis,
            continueLaunch: continueLaunch
        )
        return true
    }

    func playBO7Kronos() {
        guard progress == nil, running == nil, bo7Download == nil else { return }
        if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
            failDirectLaunch("Call of Duty: Black Ops 7 requires macOS 27 or later.", goTo: .steam)
            return
        }
        if !bo7Status.crossArchInstalled && !snapshot.coldWarCrossArchKit {
            failDirectLaunch("Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Black Ops 7 Settings first.", goTo: .steam)
            return
        }
        let bo7Folder = bo7GameFolder()
        if bo7RequiresKronosLauncher(in: bo7Folder) && kronosLauncherPath(for: bo7Folder) == nil {
            presentMissingClient(.kronos, gameFolder: bo7Folder,
                                 problemDetail: userClientConflictDetail(for: .kronos, in: bo7Folder),
                                 goTo: .kronos) { [weak self] in
                self?.playBO7Kronos()
            }
            return
        }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil, self.bo7Download == nil else { return }
            self.runningBO7 = true
            self.runningSteamTitleId = "bo7"
            self.runningSteamModeId = "kronos"
            self.running = .steam
            self.settings["LAST_GAME"] = Game.steam.rawValue
            self.settings.save()
            self.beginDiscordActivity(forID: "bo7")
            self.runScript("launch.sh", ["bo7", "kronos"], title: "Opening Black Ops 7…",
                      gameWindow: .init(executable: "cod25-cod.exe", isBO7Kronos: true,
                                        acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                self?.runningBO7 = false
                if self?.runningSteamTitleId == "bo7" {
                    self?.runningSteamTitleId = nil
                    self?.runningSteamModeId = nil
                }
                self?.running = nil
                Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "bo7", settings: settings.values)
        let afterBluetooth: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
                return
            }
            launch()
        }
        if requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(gameTitle: "Call of Duty: Black Ops 7", continueLaunch: afterBluetooth) {
            return
        }
        afterBluetooth()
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
        guard confirmRuntimeReset("Black Ops: Cold War", details: "Siliconium will reset per-game settings and move the Wine prefixes, profiles, cached engine, T9-Mod Manager, Metal caches and logs to the Trash. Your game files and Steam installation are kept.") else { return false }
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
        guard confirmRuntimeReset("Black Ops 6", details: "Siliconium will reset per-game settings and move the Wine prefixes, profile, cached engine, Metal caches and logs to the Trash.") else { return false }
        runScript("uninstall.sh", ["bo6"], title: "Resetting Black Ops 6 runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            self.refreshBO6Status()
            if self.error == nil {
                self.showToast("Reset Black Ops 6 runtime and settings (your game files were kept)")
            }
        }
        return true
    }

    @discardableResult
    func resetIWDX12Runtime(id: String, title: String) -> Bool {
        guard confirmRuntimeReset(title, details: "Siliconium will reset per-game settings and move the \(title) Wine prefixes, profiles, cached engines, logs and shader caches to the Trash.") else { return false }
        runScript("uninstall.sh", [id], title: "Resetting \(title) runtime") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            self.refreshStatusSnapshot()
            if self.error == nil {
                self.showToast("Reset \(title) runtime and settings (your game files were kept)")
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

    // MARK: Modern Warfare 4 High-Res Textures

    var mw4Graphics: MW4Graphics {
        MW4Graphics(settings.values)
    }

    var mw4Folder: URL? {
        if let valid = snapshot.ownFolders["mw4"] { return valid }
        if let raw = settings["OWN_MW4_DIR"], !raw.isEmpty {
            return URL(fileURLWithPath: raw)
        }
        return nil
    }

    static var defaultMW4HDCacheDir: URL {
        Paths.home.appendingPathComponent("cache/mw4-hd-textures", isDirectory: true)
    }

    func effectiveMW4HDCachePath(for customDir: String) -> String {
        customDir.isEmpty ? Self.defaultMW4HDCacheDir.path : customDir
    }

    /// Writable external drives for cache quick-pick pills, combining Steam's
    /// external drive list with natively mounted writable volumes so Own-Files-only
    /// users without a Steam prefix still see their connected SSDs.
    var mw4QuickExternalDrives: [ExternalDriveInfo] {
        var seen = Set<String>()
        var result: [ExternalDriveInfo] = []
        for drive in mw4WritableExternalDrives + externalDrives {
            let key = URL(fileURLWithPath: drive.mountPoint).standardizedFileURL.path
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            if drive.fsType.lowercased() == "ntfs" { continue }
            result.append(drive)
        }
        return result
    }

    func saveMW4Graphics(_ graphics: MW4Graphics) {
        graphics.save(to: &settings.values)
        settings.save()
        refreshStatusSnapshot()
    }

    func saveMW4HDTextureSettings(_ graphics: MW4Graphics) {
        graphics.saveHDTextureSettings(to: &settings.values)
        settings.save()
        refreshStatusSnapshot()
    }

    /// Locates the bundled ARM64 helper `Contents/Helpers/MW4Textures` without
    /// following symlinks, falling back gracefully during unbundled dev runs.
    nonisolated static func mw4TexturesHelperURL() -> URL? {
        var candidates: [URL] = []
        if let override = ProcessInfo.processInfo.environment["SIL_MW4_TEXTURES_HELPER"], !override.isEmpty {
            candidates.append(URL(fileURLWithPath: override))
        }
        candidates.append(
            Paths.kit
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Helpers/MW4Textures")
        )
        if let exe = Bundle.main.executableURL {
            candidates.append(
                exe.deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Helpers/MW4Textures")
            )
        }
        candidates.append(
            Paths.kit
                .deletingLastPathComponent()
                .appendingPathComponent("dist/Siliconium.app/Contents/Helpers/MW4Textures")
        )
        for candidate in candidates {
            var info = stat()
            if lstat(candidate.path, &info) == 0,
               (info.st_mode & S_IFMT) == S_IFREG,
               access(candidate.path, X_OK) == 0 {
                return candidate
            }
        }
        return nil
    }

    /// Available disk capacity (bytes) for an existing path or its nearest existing parent.
    nonisolated static func volumeAvailableCapacity(for path: String) -> Int64? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var url = URL(fileURLWithPath: trimmed)
        let fm = FileManager.default
        while !fm.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        if let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 {
                return imp
            }
            if let cap = vals.volumeAvailableCapacity, cap > 0 {
                return Int64(cap)
            }
        }
        return nil
    }

    /// Lists mounted writable external volumes directly via FileManager (off-main-thread).
    nonisolated static func discoverWritableExternalVolumes() -> [ExternalDriveInfo] {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeIsInternalKey,
            .volumeIsReadOnlyKey,
            .volumeIsBrowsableKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else { return [] }

        var drives: [ExternalDriveInfo] = []
        for url in urls {
            let path = url.path
            guard path.hasPrefix("/Volumes/"),
                  let vals = try? url.resourceValues(forKeys: Set(keys)),
                  vals.volumeIsInternal == false,
                  vals.volumeIsReadOnly != true,
                  vals.volumeIsBrowsable != false else { continue }
            var sfs = statfs()
            let fsType: String
            if statfs(path, &sfs) == 0 {
                fsType = withUnsafePointer(to: &sfs.f_fstypename) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) {
                        String(cString: $0)
                    }
                }
            } else {
                fsType = ""
            }
            let lowerFS = fsType.lowercased()
            if lowerFS == "ntfs" || lowerFS == "cd9660" || lowerFS == "udf" { continue }
            let free: Int64
            if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 {
                free = imp
            } else if let cap = vals.volumeAvailableCapacity, cap > 0 {
                free = Int64(cap)
            } else {
                free = 0
            }
            let total = Int64(vals.volumeTotalCapacity ?? 0)
            let name = vals.volumeName ?? url.lastPathComponent
            drives.append(ExternalDriveInfo(
                letter: "",
                mountPoint: path,
                name: name,
                fsType: fsType,
                freeBytes: free,
                totalBytes: total
            ))
        }
        return drives.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    nonisolated private static func runMW4TexturesHelper(
        arguments: [String]
    ) -> (status: Int32, stdout: Data, stderr: String)? {
        guard let tool = mw4TexturesHelperURL() else { return nil }
        let p = Process()
        p.executableURL = tool
        p.arguments = arguments
        p.environment = Paths.processEnvironment()
        p.qualityOfService = .userInitiated
        p.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        do {
            try p.run()
        } catch {
            return (-1, Data(), error.localizedDescription)
        }
        let group = DispatchGroup()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (p.terminationStatus, outData, errText)
    }

    /// Runs `Contents/Helpers/MW4Textures inspect` off the main thread and refreshes
    /// writable external volumes for the High-Res Textures sheet.
    func inspectMW4Textures(cacheDir: String? = nil, mirrorDir: String? = nil) {
        mw4TexturesInspectTask?.cancel()
        mw4TexturesSelectionGen &+= 1
        let gen = mw4TexturesSelectionGen
        let current = mw4Graphics
        let gamePath = mw4Folder?.path ?? ""
        let effectiveCache = effectiveMW4HDCachePath(for: cacheDir ?? current.hdCacheDir)
        let effectiveMirror = mirrorDir ?? current.hdMirrorDir
        var args = ["inspect", "--game-dir", gamePath, "--cache-dir", effectiveCache]
        if !effectiveMirror.isEmpty {
            args.append(contentsOf: ["--mirror-dir", effectiveMirror])
        }
        mw4TexturesBusy = true
        mw4TexturesError = nil
        refreshSteamStorage()
        let mw4PrefixDir = Paths.home.appendingPathComponent("prefix-mw4-crossarch")
        mw4TexturesInspectTask = Task.detached(priority: .userInitiated) { [weak self] in
            let external = Self.discoverWritableExternalVolumes()
            let result = Self.runMW4TexturesHelper(arguments: args)
            let xpakPayloadBytes = MW4TexturesInspection.measureRealXpakDataPayloadBytes(inGameDir: gamePath)
            let profileDiag = MW4ProfileTextureDiagnostics.inspectProfile(prefixDir: mw4PrefixDir)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled, self.mw4TexturesSelectionGen == gen else { return }
                if self.mw4WritableExternalDrives != external {
                    self.mw4WritableExternalDrives = external
                }
                self.mw4ProfileDiagnostics = profileDiag
                self.mw4TexturesBusy = false
                guard let result else {
                    self.mw4TexturesInspection = nil
                    self.mw4TexturesError = "The MW4 Textures helper is not bundled in this build. Rebuild with ./build-app.sh to inspect game files and manage the local texture cache."
                    return
                }
                if var decoded = try? JSONDecoder().decode(MW4TexturesInspection.self, from: result.stdout) {
                    if decoded.gameDirExists && !gamePath.isEmpty {
                        decoded.xpakDataPayloadBytes = xpakPayloadBytes
                    }
                    self.mw4TexturesInspection = decoded
                    self.mw4TexturesError = nil
                } else {
                    let detail = result.stderr.isEmpty ? "exit status \(result.status)" : result.stderr
                    self.mw4TexturesError = "Could not inspect MW4 textures (\(detail))."
                }
            }
        }
    }

    /// Runs `Contents/Helpers/MW4Textures validate-mirror --dir <path>` off the main thread.
    func validateMW4Mirror(at path: String) async -> MW4MirrorValidation {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return MW4MirrorValidation(kind: "invalid", valid: false, note: "Choose a folder first.")
        }
        return await Task.detached(priority: .userInitiated) {
            guard let result = Self.runMW4TexturesHelper(arguments: ["validate-mirror", "--dir", path]) else {
                return MW4MirrorValidation(
                    kind: "invalid",
                    valid: false,
                    note: "The MW4 Textures helper is not bundled in this build. Rebuild with ./build-app.sh to validate local packs."
                )
            }
            if let decoded = try? JSONDecoder().decode(MW4MirrorValidation.self, from: result.stdout) {
                return decoded
            }
            let detail = result.stderr.isEmpty ? "exit status \(result.status)" : result.stderr
            return MW4MirrorValidation(kind: "invalid", valid: false, note: "Could not validate folder (\(detail)).")
        }.value
    }

    /// Runs `Contents/Helpers/MW4Textures clear-cache --cache-dir <path>` off the main thread.
    @discardableResult
    func clearMW4TextureCache(cacheDir: String? = nil, mirrorDir: String? = nil) async -> MW4CacheClearResult? {
        guard running == nil, progress == nil else {
            mw4TexturesError = "Close the running game before clearing the texture cache."
            return nil
        }
        let startGen = mw4TexturesSelectionGen
        let targetDir = effectiveMW4HDCachePath(for: cacheDir ?? mw4Graphics.hdCacheDir)
        mw4TexturesBusy = true
        mw4TexturesError = nil
        let result: (status: Int32, stdout: Data, stderr: String)? = await Task.detached(priority: .userInitiated) {
            Self.runMW4TexturesHelper(arguments: ["clear-cache", "--cache-dir", targetDir])
        }.value
        if mw4TexturesSelectionGen == startGen {
            mw4TexturesBusy = false
        }
        guard let result else {
            mw4TexturesError = "The MW4 Textures helper is not bundled in this build. Rebuild with ./build-app.sh to clear the texture cache."
            return nil
        }
        if let decoded = try? JSONDecoder().decode(MW4CacheClearResult.self, from: result.stdout) {
            if decoded.ok {
                if decoded.removedBytes > 0 {
                    let freed = ByteCountFormatter.string(fromByteCount: decoded.removedBytes, countStyle: .file)
                    showToast("Cleared MW4 texture cache (\(freed) freed)")
                } else {
                    showToast("MW4 texture cache is already empty")
                }
                if mw4TexturesSelectionGen == startGen {
                    inspectMW4Textures(cacheDir: cacheDir, mirrorDir: mirrorDir)
                }
            } else {
                mw4TexturesError = decoded.error ?? "Could not clear the MW4 texture cache safely."
            }
            return decoded
        }
        let detail = result.stderr.isEmpty ? "exit status \(result.status)" : result.stderr
        mw4TexturesError = "Could not clear the MW4 texture cache (\(detail))."
        return nil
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
        refreshBO6Status()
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
                if self.steamLibrary != result {
                    self.steamLibrary = result
                    self.detectSteamDownloads()
                }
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
            let msg = iw8Runtime(warzone: false, steamMW19: true) == .needsMacOS27
                ? "Call of Duty: Modern Warfare requires macOS 27 or later."
                : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Modern Warfare Settings first."
            failDirectLaunch(msg, goTo: .steam)
            return
        }
        if title.id == "coldwar",
           ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 || !snapshot.coldWarCrossArchKit {
            let msg = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
                ? "Call of Duty: Black Ops Cold War requires macOS 27 or later."
                : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Black Ops Cold War Settings first."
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
            self.runningSteamTitleId = title.id
            self.runningSteamModeId = mode.id
            self.running = usesCBLauncher ? .iw7mod : .steam
            self.settings["LAST_GAME"] = self.running?.rawValue
            self.settings.save()
            self.beginDiscordActivity(forID: title.id, fallback: title.title)
            var env: [String: String] = [:]
            if modOverride != nil || title.id == "cod1" {
                env["STEAM_MOD_\(title.id.uppercased())"] = effectiveModId ?? "none"
            }
            if mode.id == "sp",
               IWPadPreferences.titleIds.contains(title.id),
               effectiveModId == "iwpad" || effectiveModId == "mw2enhanced_iwpad" || effectiveModId == "cod1plus_iwpad" {
                let pref = self.settings["IWPAD_ICONS"] ?? (title.id == "waw" ? self.settings["WAW_IWPAD_ICONS"] : nil)
                let icons = BluetoothControllerAccess.iwPadButtonIcons(preference: pref)
                env["IWPAD_ICONS"] = icons
                if title.id == "waw" {
                    env["WAW_IWPAD_ICONS"] = icons
                }
                for (k, v) in IWPadPreferences(self.settings.values).launchEnvironment {
                    env[k] = v
                }
            }
            if title.id == "mw19" {
                self.runningMW19 = true
                self.runScript("launch.sh", ["steam", "mw19-play"], title: "Opening Call of Duty: Modern Warfare…", env: env,
                          gameWindow: .init(executable: "ModernWarfare.exe", isMW19Native: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.runningMW19 = false
                    if self?.runningSteamTitleId == "mw19" {
                        self?.runningSteamTitleId = nil
                        self?.runningSteamModeId = nil
                    }
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.refreshSteamLibrary()
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            if title.id == "coldwar" {
                self.runningColdWar = true
                self.runScript("launch.sh", ["steam", "coldwar-play"], title: "Opening Call of Duty: Black Ops Cold War…", env: env,
                          gameWindow: .init(executable: "BlackOpsColdWar.exe", isColdWarCrossArch: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.runningColdWar = false
                    if self?.runningSteamTitleId == "coldwar" {
                        self?.runningSteamTitleId = nil
                        self?.runningSteamModeId = nil
                    }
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
                if self?.runningSteamTitleId == title.id {
                    self?.runningSteamTitleId = nil
                    self?.runningSteamModeId = nil
                }
                self?.running = nil
                if usesCBLauncher { self?.refreshCBLauncherStatus() }
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: title.id, settings: settings.values)
        let afterBluetooth: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
                return
            }
            launch()
        }
        if ["mw19", "coldwar", "bo6"].contains(title.id),
           requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(gameTitle: title.title, continueLaunch: afterBluetooth) {
            return
        }
        afterBluetooth()
    }
    func downloadAllSteamGames(games: [String]? = nil, allowProtected: [String] = []) {
        guard !loggingOutSteam, progress == nil else { return }
        var args = ["download-all"]
        if let games, !games.isEmpty {
            args.append(contentsOf: ["--games", games.joined(separator: ",")])
        }
        if !allowProtected.isEmpty {
            args.append(contentsOf: ["--allow-protected", allowProtected.joined(separator: ",")])
        }
        runScript("steam.sh", args, title: "Asking Steam to download every game") { [weak self] in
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
        runningSteamTitleId = "bo3"
        runningSteamModeId = "modtools"
        running = .steam
        settings["LAST_GAME"] = Game.steam.rawValue
        settings.save()
        beginDiscordActivity(forID: "bo3")
        runScript("bo3-modtools.sh", ["start"], title: "Opening Mod Tools…",
                  gameWindow: .init(executable: "modlauncher.exe")) { [weak self] in
            if self?.runningSteamTitleId == "bo3" && self?.runningSteamModeId == "modtools" {
                self?.runningSteamTitleId = nil
                self?.runningSteamModeId = nil
            }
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
    /// usable folder of its own; an explicitly chosen or earlier-linked folder stays.
    func detectSteamDownloads() {
        let clients: [String: Game] = ["311210": .boiii, "10190": .iw4, "7940": .cod4x,
                                      "292730": .iw7mod, "393100": .horizonmw, "1985810": .t9mod]
        let current = settings
        Task.detached(priority: .utility) {
            var changes = Self.collectOwnFolderClientLinks(currentSettings: current)
            let ids = clients.keys.sorted()
            let output = Self.capture("steam.sh", ["detect"] + ids)
            for line in output.split(separator: "\n") {
                let fields = line.split(separator: "|", maxSplits: 1).map(String.init)
                guard fields.count == 2, fields[1].hasPrefix("/") else { continue }
                let id = fields[0], path = fields[1]
                let candidate = URL(fileURLWithPath: path)
                if let game = clients[id], let key = game.folderKey {
                    if changes[key] != nil { continue }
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

    private nonisolated static func collectOwnFolderClientLinks(currentSettings: Settings) -> [String: String] {
        let pairs: [(String, Game)] = [("waw", .waw), ("mw2", .iw4), ("cod4", .cod4x), ("bo2", .bo2), ("mw3", .iw5), ("mwr", .horizonmw), ("coldwar", .t9mod)]
        var updates = [String: String]()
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
            updates[key] = ownDir.path
        }
        return updates
    }

    /// Automatically links Your Own Game Files folders to IW4X (MW2), CoD4X
    /// (CoD 4), Horizon MW (MWR), T9-Mod (Cold War), and Plutonium (WaW 1.7,
    /// BO2 & 32-bit MW3) when those clients do not already have a usable folder set.
    func detectOwnFoldersForClients() {
        let currentSettings = settings
        Task.detached(priority: .utility) {
            let finalUpdates = Self.collectOwnFolderClientLinks(currentSettings: currentSettings)
            guard !finalUpdates.isEmpty else { return }
            await MainActor.run {
                var next = self.settings
                for (k, v) in finalUpdates where next[k] == currentSettings[k] {
                    next[k] = v
                }
                guard next != self.settings else { return }
                self.settings = next
                next.save()
                self.refreshStatusSnapshot()
                self.refreshToken += 1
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

    // MARK: CB Servers Launcher (IW6X, S1X Client, IW7-Mod)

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
    private var cbLauncherFocusTask: Task<Void, Never>?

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

    nonisolated private static func isCBLauncherProcess(_ pid: pid_t) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return false }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return false }
        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        guard argc > 0 else { return false }
        var idx = MemoryLayout<Int32>.size
        // Skip exec_path and trailing NUL padding before argv[0].
        while idx < size && buffer[idx] != 0 { idx += 1 }
        while idx < size && buffer[idx] == 0 { idx += 1 }
        var args: [String] = []
        let limit = min(Int(argc), 8)
        for _ in 0..<limit {
            guard idx < size else { break }
            let start = idx
            while idx < size && buffer[idx] != 0 { idx += 1 }
            if idx > start, let arg = String(bytes: buffer[start..<idx], encoding: .utf8) {
                args.append(arg)
            }
            while idx < size && buffer[idx] == 0 { idx += 1 }
        }
        guard !args.isEmpty else { return false }
        // Ignore Chromium/CEF subprocesses (renderer, gpu-process, utility).
        if args.contains(where: { $0.lowercased().hasPrefix("--type=") }) { return false }
        return args.prefix(2).contains { arg in
            arg.lowercased().split(whereSeparator: { $0 == "/" || $0 == "\\" }).last == "cb-launcher.exe"
        }
    }

    nonisolated private static func cbLauncherWindowPID() -> pid_t? {
        let selfPID = getpid()
        let optionSets: [CGWindowListOption] = [
            [.optionOnScreenOnly, .excludeDesktopElements],
            [.excludeDesktopElements],
        ]
        for options in optionSets {
            guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
                continue
            }
            for window in windows {
                guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0,
                      let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                      (bounds["Width"] ?? 0) >= 200, (bounds["Height"] ?? 0) >= 150,
                      let pid = window[kCGWindowOwnerPID as String] as? Int32,
                      pid > 1, pid != selfPID else { continue }
                let owner = (window[kCGWindowOwnerName as String] as? String)?.lowercased() ?? ""
                if owner == "cb-launcher.exe" || isCBLauncherProcess(pid) {
                    return pid
                }
            }
        }
        return nil
    }

    @discardableResult
    private func raiseCBLauncherApp(pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return false }
        if app.isHidden { _ = app.unhide() }
        if NSApp.isActive {
            NSApp.yieldActivation(to: app)
            _ = app.activate(from: NSRunningApplication.current, options: [.activateAllWindows])
        } else if let front = NSWorkspace.shared.frontmostApplication, front != app {
            _ = app.activate(from: front, options: [.activateAllWindows])
        }
        if !app.isActive {
            _ = app.activate(options: [.activateAllWindows])
        }
        return app.isActive
    }

    /// Raises the CB Launcher window above Siliconium immediately if running, or
    /// waits briefly while it starts and raises it once its window appears.
    func activateCBLauncherWindow(forPlay game: Game? = nil) {
        cbLauncherFocusTask?.cancel()
        cbLauncherFocusTask = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.cbLauncherFocusTask = nil } }
            var raisedAtTick: Int? = nil
            var postRaiseChecks = 0
            let maxTicks = 240
            for tick in 0..<maxTicks {
                guard !Task.isCancelled, let self else { return }
                if let game {
                    guard self.running == game, self.gameWindowTask != nil, self.progress != nil else { return }
                } else if tick > 8 && !self.cbLauncherBusy && raisedAtTick == nil {
                    return
                }
                let pid = await Task.detached(priority: .userInitiated) {
                    Self.cbLauncherWindowPID()
                }.value
                guard !Task.isCancelled else { return }
                if let game {
                    guard self.running == game, self.gameWindowTask != nil, self.progress != nil else { return }
                }
                if let pid, let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
                    if app.isActive {
                        if raisedAtTick == nil { raisedAtTick = tick }
                        postRaiseChecks += 1
                        if postRaiseChecks >= 3 { return }
                    } else {
                        let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
                        let shouldYield = NSApp.isActive || self.isDirectLaunchSession
                            || (raisedAtTick == nil && frontBundle == "com.apple.finder")
                        if shouldYield {
                            _ = self.raiseCBLauncherApp(pid: pid)
                            if raisedAtTick == nil { raisedAtTick = tick }
                            postRaiseChecks += 1
                            if postRaiseChecks >= 6 { return }
                        } else if raisedAtTick != nil {
                            return
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// Open CB Launcher independently (or bring its existing window to the front).
    /// Safe to invoke before, during, or without launching a CBServers client.
    func openCBLauncher(for game: Game = .iw7mod) {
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
        let targetGame = game.usesCBLauncher ? game : .iw7mod
        activateCBLauncherWindow(forPlay: nil)
        Task.detached {
            let res = Self.runCBScript("launch.sh", [targetGame.rawValue, "launcher"]) { msg in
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
                    if running {
                        self.startCBLauncherWatcher()
                        if self.cbLauncherFocusTask == nil && (NSApp.isActive || self.isDirectLaunchSession) {
                            self.activateCBLauncherWindow(forPlay: nil)
                        }
                    }
                    if self.isDirectLaunchSession {
                        self.dismissDirectLaunchHUD()
                        self.finishDirectLaunchIfNeeded()
                    }
                } else {
                    self.cbLauncherFocusTask?.cancel()
                    self.cbLauncherFocusTask = nil
                    let msg = Self.extractCBError(res.error, fallback: "Could not open CB Launcher.")
                    self.cbLauncherUpdateState = .error(msg)
                    self.cbLauncherStatusNote = msg
                    if self.isDirectLaunchSession {
                        self.failDirectLaunch(msg, goTo: targetGame)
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
    func updateCBLauncher(for game: Game = .iw7mod) {
        guard !cbLauncherBusy, running?.usesCBLauncher != true else { return }
        let wasRunning = cbLauncherRunning
        cbLauncherBusy = true
        cbLauncherUpdateState = .updating
        cbLauncherStatusNote = "Downloading and verifying CB Launcher update…"
        let targetGame = game.usesCBLauncher ? game : .iw7mod
        Task.detached {
            let res = Self.runCBScript("launch.sh", [targetGame.rawValue, "launcher-update"]) { msg in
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
                    if wasRunning { self.openCBLauncher(for: targetGame) }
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
            guard let self, self.progress == nil, self.running == nil, self.bo7Download == nil else { return }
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

    nonisolated static func resolveEntryCaseInsensitive(_ name: String, in url: URL, directory: Bool = false) -> URL? {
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
        if title.id == "cod3" {
            do { _ = try COD3Files.inspect(url); return nil }
            catch { return error.localizedDescription }
        }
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
                return "That is not a Windows \(title.title) folder: expected sp24/sp24-cod.exe, cod-cod24.exe, cod.exe, or t10-mod.exe."
            }
            let hasMarker = resolveEntryCaseInsensitive("sp24/cod24.txt", in: url) != nil
                || resolveEntryCaseInsensitive("cod24.txt", in: url) != nil
                || resolveEntryCaseInsensitive("sp24/sp24a.xpak", in: url) != nil
                || resolveEntryCaseInsensitive("sp24a.xpak", in: url) != nil
                || resolveEntryCaseInsensitive("codhq24_shared.xpak", in: url) != nil
                || resolveEntryCaseInsensitive(".siliconium-bo6-packs.json", in: url) != nil
                || resolveEntryCaseInsensitive("cod-cod24.exe", in: url) != nil
                || resolveEntryCaseInsensitive("t10-mod.exe", in: url) != nil
                || resolveEntryCaseInsensitive("mp24", in: url, directory: true) != nil
                || resolveEntryCaseInsensitive("zm24", in: url, directory: true) != nil
                || resolveEntryCaseInsensitive("cod24", in: url, directory: true) != nil
                || resolveEntryCaseInsensitive("Randgrid.sys", in: url) != nil
                || resolveEntryCaseInsensitive("Data/data/data.000", in: url) != nil
            guard hasMarker else {
                return "Choose the complete Black Ops 6 folder containing its executables and game data files."
            }
            return nil
        }
        if IWDX12Preferences.titleIds.contains(title.id) {
            if url.resolvingSymlinksInPath().pathComponents.contains(where: { $0.hasPrefix(".MacPacker-") }) {
                return "Wait for extraction to finish, then choose the final \(title.title) folder."
            }
            guard resolveOwnExecutable(title, in: url) != nil else {
                return "That is not a Windows \(title.title) folder: \(title.mode.exe) is missing."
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
        return mods.first { $0.id == chosenId && !$0.opensLinked }
    }

    func setOwnMod(_ title: OwnGameTitle, _ mod: SteamTitle.Mod?) {
        if mod?.opensLinked == true { return }
        let key = "OWN_MOD_\(title.id.uppercased())"
        settings[key] = mod?.id ?? (title.defaultModId != nil ? "none" : nil)
        settings.save()
        refreshToken += 1
    }

    /// Only probe Downloads when visiting Own Files or launching this game.
    func discoverCOD3Disc() {
        discoverCOD3 = true
        refreshStatusSnapshot()
    }

    var cod3Native: Bool {
        get { settings["COD3_RUNTIME"] != "pcsx2" }
        set {
            settings["COD3_RUNTIME"] = newValue ? "native" : "pcsx2"
            settings.save()
        }
    }

    enum COD3Renderer: String {
        case tiled = "tbdr"
        case compute
        case classic = "0"
    }

    // Keep the old hardware drawing preference usable on upgrade. It only
    // applies to the classic renderer. cod3.sh verifies the exact ELF revision.
    var cod3Renderer: COD3Renderer {
        get {
            guard cod3Native && cod3IsUSA else { return .classic }
            if let id = settings["COD3_RENDERER"], let renderer = COD3Renderer(rawValue: id) { return renderer }
            return settings["COD3_HARDWARE_DRAW"] == "1" ? .classic : .tiled
        }
        set {
            settings["COD3_RENDERER"] = newValue.rawValue
            settings.save()
        }
    }

    var cod3UsesBundledEngine: Bool {
        COD3Files.bundledNativeEngine(kitRoot: Paths.kit) != nil
    }

    var cod3UsesBundledSession: Bool {
        cod3Native && !cod3StartAtSaintLo && snapshot.cod3Disc?.isPAL != true && cod3UsesBundledEngine
    }

    var cod3NativeResolutionScales: [Int] {
        cod3UsesBundledSession ? COD3Files.nativeResolutionScales : [1, 2, 3, 4]
    }

    enum COD3Anisotropy: String {
        case off = "0"
        case x8 = "8"
        case x16 = "16"
    }

    var cod3AnisotropicFiltering: COD3Anisotropy {
        get {
            guard (cod3UsesBundledSession || cod3Renderer == .tiled), let value = settings["COD3_AF"] else { return .off }
            // The original on/off switch selected 8×.
            return value == "1" ? .x8 : (COD3Anisotropy(rawValue: value) ?? .off)
        }
        set {
            settings["COD3_AF"] = newValue.rawValue
            settings.save()
        }
    }

    var cod3MetalFX: Bool {
        get { cod3Renderer != .classic && settings["COD3_METALFX"] == "1" }
        set {
            settings["COD3_METALFX"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    enum COD3Quality: Int, CaseIterable {
        case performance = 1, balanced, quality
        case ultra4K = 6
        var filtering: COD3Anisotropy { self == .performance ? .off : .x8 }
        var sharpen: Bool { self == .quality }
    }

    // Presets change only the image settings. Derive the selection from
    // those settings so individual adjustments never leave a stale label.
    var cod3Quality: COD3Quality? {
        get {
            let allowsPresets = cod3UsesBundledSession || (cod3Renderer == .tiled && !cod3MetalFX)
            guard allowsPresets,
                  let preset = COD3Quality(rawValue: cod3Scale),
                  cod3AnisotropicFiltering == preset.filtering,
                  cod3Sharpen == preset.sharpen else { return nil }
            return preset
        }
        set {
            guard (cod3UsesBundledSession || cod3Renderer == .tiled), let preset = newValue else { return }
            if preset == .ultra4K && !cod3UsesBundledSession { return }
            settings["COD3_NATIVE_SCALE"] = String(preset.rawValue)
            settings["COD3_AF"] = preset.filtering.rawValue
            settings["COD3_METAL_SHARPEN"] = preset.sharpen ? "1" : "0"
            settings["COD3_METALFX"] = "0"
            settings.save()
        }
    }

    // Keep the separate PCSX2 choice intact when the player switches between
    // the two runtimes. Built-in ARM64 supports 1×–4× and 6× (4K · 2160p);
    // legacy/PAL/Saint-Lô native sessions clamp to 1×–4×.
    var cod3Scale: Int {
        get {
            if cod3Native {
                let fallback = cod3UsesBundledSession ? 2 : 1
                let allowed = cod3NativeResolutionScales
                guard let factor = Int(settings["COD3_NATIVE_SCALE"] ?? "") else { return fallback }
                if allowed.contains(factor) { return factor }
                if factor > 4, allowed.contains(4) { return 4 }
                return fallback
            }
            let factor = Int(settings["COD3_SCALE"] ?? "") ?? 3
            return [2, 3, 4, 6].contains(factor) ? factor : 3
        }
        set {
            settings[cod3Native ? "COD3_NATIVE_SCALE" : "COD3_SCALE"] = String(newValue)
            settings.save()
        }
    }

    var cod3PatchFPS: Bool {
        get {
            guard let disc = snapshot.cod3Disc, disc.supportsFPSPatch else { return false }
            return settings[cod3Native ? "COD3_NATIVE_FPS" : "COD3_60FPS"].map { $0 == "1" }
                ?? (!cod3Native && !disc.isPAL)
        }
        set {
            settings[cod3Native ? "COD3_NATIVE_FPS" : "COD3_60FPS"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    var cod3HardwareDrawing: Bool {
        get { cod3Native && cod3Renderer == .classic && settings["COD3_HARDWARE_DRAW"] == "1" }
        set {
            if newValue { settings["COD3_RENDERER"] = COD3Renderer.classic.rawValue }
            settings["COD3_HARDWARE_DRAW"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    var cod3IsUSA: Bool { snapshot.cod3Disc?.serial == "SLUS-21426" }

    var cod3UnlockFPS: Bool {
        get { cod3Native && cod3IsUSA && settings["COD3_UNLOCK_FPS"] == "1" }
        set {
            settings["COD3_UNLOCK_FPS"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    static let cod3FixedFrameRates = ["60", "90", "120", "144", "160", "165", "240"]

    var cod3FrameRateTarget: String {
        get {
            guard let raw = settings["COD3_FRAME_RATE"],
                  raw == "0" || Self.cod3FixedFrameRates.contains(raw) else { return "adaptive" }
            return raw
        }
        set {
            settings["COD3_FRAME_RATE"] = newValue
            settings.save()
        }
    }

    var cod3DirectMouse: Bool {
        get { cod3Native && cod3IsUSA && settings["COD3_DIRECT_MOUSE"] != "0" }
        set {
            settings["COD3_DIRECT_MOUSE"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    var cod3CanStartAtSaintLo: Bool {
        cod3Native && cod3IsUSA && (cod3Display == "wide" || Self.cod3UltrawideModes.contains(cod3Display))
            && !cod3HardwareDrawing && (cod3UnlockFPS || !cod3PatchFPS)
    }

    var cod3StartAtSaintLo: Bool {
        get { cod3CanStartAtSaintLo && settings["COD3_SAINT_LO"] == "1" }
        set {
            settings["COD3_SAINT_LO"] = newValue ? "1" : "0"
            settings.save()
            refreshStatusSnapshot()
        }
    }

    // Honor previously shared choices until PCSX2 has its own override.
    // Switching runtimes leaves the other runtime's preferences and saves intact.
    private func cod3RuntimeOption(_ option: String) -> String? {
        if !cod3Native, let value = settings["COD3_PCSX2_\(option)"] { return value }
        return settings["COD3_\(option)"]
    }

    private func setCOD3RuntimeOption(_ option: String, _ value: String) {
        settings[cod3Native ? "COD3_\(option)" : "COD3_PCSX2_\(option)"] = value
        settings.save()
    }

    static let cod3UltrawideModes = ["ultrawide", "21:9", "32:9"]

    var cod3Display: String {
        get {
            if let choice = cod3RuntimeOption("DISPLAY") {
                if ["original", "wide", "fill"].contains(choice) { return choice }
                if cod3Native && cod3IsUSA && Self.cod3UltrawideModes.contains(choice) { return choice }
            }
            return cod3IsUSA ? "wide" : "original"
        }
        set { setCOD3RuntimeOption("DISPLAY", newValue) }
    }

    var cod3Mouse: String {
        get {
            guard let choice = settings["COD3_MOUSE"] else { return "balanced" }
            if ["precision", "balanced", "fast"].contains(choice) { return choice }
            if let value = Double(choice), (0.10...2.00).contains(value) {
                return String(format: "%.2f", value)
            }
            return "balanced"
        }
        set {
            settings["COD3_MOUSE"] = newValue
            settings.save()
        }
    }

    var cod3MouseSensitivity: Double {
        get {
            switch cod3Mouse {
            case "precision": 0.28
            case "balanced": 0.44
            case "fast": 0.72
            default: min(1.20, max(0.15, Double(cod3Mouse) ?? 0.44))
            }
        }
        set {
            let clamped = (min(1.20, max(0.15, newValue)) * 100).rounded() / 100
            switch clamped {
            case 0.28: cod3Mouse = "precision"
            case 0.44: cod3Mouse = "balanced"
            case 0.72: cod3Mouse = "fast"
            default: cod3Mouse = String(format: "%.2f", clamped)
            }
        }
    }

    var cod3MouseInvertY: Bool {
        get { settings["COD3_MOUSE_INVERT_Y"] == "1" }
        set {
            settings["COD3_MOUSE_INVERT_Y"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    var cod3Rumble: Bool {
        get { settings["COD3_RUMBLE"] != "0" }
        set {
            settings["COD3_RUMBLE"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    var cod3StickDeadzone: Double {
        get {
            guard let raw = settings["COD3_STICK_DEADZONE"], let value = Double(raw),
                  (0.0...0.25).contains(value) else { return 0.08 }
            return (value * 100).rounded() / 100
        }
        set {
            let clamped = (min(0.25, max(0.0, newValue)) * 100).rounded() / 100
            settings["COD3_STICK_DEADZONE"] = String(format: "%.2f", clamped)
            settings.save()
        }
    }

    var cod3Fullscreen: Bool {
        get { settings["COD3_FULLSCREEN"] != "0" }
        set {
            settings["COD3_FULLSCREEN"] = newValue ? nil : "0"
            settings.save()
        }
    }

    var cod3SaintLoCheckpointDirectory: URL {
        Paths.home.resolvingSymlinksInPath().appendingPathComponent("cod3/checkpoints/native/SLUS-21426_5E843024")
    }

    // Pin each component below Paths.home without following symlinks so symlinks
    // above SIL_HOME (like /var -> /private/var) succeed while symlinks inside
    // cod3/checkpoints/native/SLUS-21426_5E843024 stay rejected.
    private func cod3CheckpointFiles(remove: Bool) -> Bool {
        let dir = COD3Files.openSubdirectoryNoSymlinks(
            under: Paths.home,
            components: ["cod3", "checkpoints", "native", "SLUS-21426_5E843024"]
        )
        guard dir >= 0 else { return false }
        defer { close(dir) }
        var found = false
        for file in ["training.sha256", "training.state"] {
            var info = stat()
            guard fstatat(dir, file, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFREG else {
                continue
            }
            if remove && unlinkat(dir, file, 0) != 0 { return false }
            found = true
        }
        return found
    }

    var cod3HasSaintLoCheckpoint: Bool { cod3CheckpointFiles(remove: false) }

    func resetCOD3SaintLoCheckpoint() {
        guard running == nil, progress == nil else { return }
        if cod3HasSaintLoCheckpoint && !cod3CheckpointFiles(remove: true) {
            error = "Couldn’t reset the Saint-Lô checkpoint. Check the permissions on the practice folder."
        }
        refreshToken += 1
    }

    /// Restores Call of Duty 3 launcher settings to Native ARM64 defaults while
    /// keeping the selected ISO, custom BIOS, and all virtual memory cards intact.
    func resetCOD3Defaults() {
        guard running == nil, progress == nil else { return }
        let keys = [
            "COD3_RUNTIME", "COD3_NATIVE_SCALE", "COD3_SCALE",
            "COD3_RENDERER", "COD3_AF", "COD3_METALFX", "COD3_METAL_SHARPEN",
            "COD3_NATIVE_FPS", "COD3_60FPS", "COD3_UNLOCK_FPS", "COD3_FRAME_RATE",
            "COD3_HARDWARE_DRAW", "COD3_SAINT_LO", "COD3_DISPLAY", "COD3_PCSX2_DISPLAY",
            "COD3_FULLSCREEN",
            "COD3_MOUSE", "COD3_MOUSE_INVERT_Y", "COD3_DIRECT_MOUSE",
            "COD3_RUMBLE", "COD3_STICK_DEADZONE",
            "COD3_SHARPEN", "COD3_FRAMEGEN", "COD3_PCSX2_FRAMEGEN",
            "COD3_RESUME", "COD3_PCSX2_RESUME", "COD3_SHOW_FPS",
        ]
        for key in keys { settings[key] = nil }
        settings.save()
        refreshStatusSnapshot()
        refreshToken += 1
    }

    var cod3Sharpen: Bool {
        get {
            if (cod3UsesBundledSession || cod3Renderer != .classic), let value = settings["COD3_METAL_SHARPEN"] { return value == "1" }
            return settings["COD3_SHARPEN"] == "1"
        }
        set {
            settings[(cod3UsesBundledSession || cod3Renderer != .classic) ? "COD3_METAL_SHARPEN" : "COD3_SHARPEN"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    var cod3FrameGeneration: Bool {
        get { cod3Renderer == .classic && cod3RuntimeOption("FRAMEGEN") == "1" }
        set {
            guard cod3Renderer == .classic else { return }
            setCOD3RuntimeOption("FRAMEGEN", newValue ? "1" : "0")
        }
    }

    var cod3Resume: Bool {
        get { !cod3StartAtSaintLo && cod3RuntimeOption("RESUME") == "1" }
        set { setCOD3RuntimeOption("RESUME", newValue ? "1" : "0") }
    }

    var cod3ShowFPS: Bool {
        get { settings["COD3_SHOW_FPS"] == "1" }
        set {
            settings["COD3_SHOW_FPS"] = newValue ? "1" : "0"
            settings.save()
        }
    }

    private func chooseCOD3File(extensions: [String], message: String, current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.message = message
        panel.prompt = "Choose"
        panel.directoryURL = current?.deletingLastPathComponent() ?? COD3Files.downloads
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseCOD3BIOS() -> String? {
        guard let url = chooseCOD3File(extensions: COD3Files.biosExtensions,
                                       message: "Choose the BIOS dump from your PlayStation 2.",
                                       current: snapshot.cod3BIOS) else { return nil }
        guard COD3Files.isBIOS(url) else {
            return "Choose a complete 4 MB PlayStation 2 BIOS dump (.bin or .rom0)."
        }
        settings["COD3_BIOS"] = url.path
        settings.save()
        snapshot.cod3BIOS = url
        refreshStatusSnapshot()
        return nil
    }

    func forgetCOD3BIOS() {
        settings["COD3_BIOS"] = nil
        settings.save()
        snapshot.cod3BIOS = nil
        refreshStatusSnapshot()
    }

    func chooseOwnFolder(for title: OwnGameTitle) {
        if title.id == "cod3" {
            guard let url = chooseCOD3File(extensions: ["iso"], message: "Choose your Call of Duty 3 PS2 disc image.",
                                           current: ownFolder(for: title)) else { return }
            do {
                snapshot.cod3Disc = try COD3Files.inspect(url)
                snapshot.cod3Ambiguous = false
            } catch {
                self.error = error.localizedDescription
                return
            }
            settings[title.folderKey] = url.path
            settings["COD3_SEARCH_ISO"] = nil
            settings.save()
            snapshot.ownFolders[title.id] = url
            discoverCOD3Disc()
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose your \(title.title) Windows folder containing \(title.mode.exe)."
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.directoryURL = ownFolder(for: title) ?? Paths.previewPickerFolder ?? downloads
        guard panel.runModal() == .OK, let picked = panel.url else { return }
        let url = Self.resolveOwnFolder(title, picked)
        if let problem = ownFolderProblem(title, url) {
            error = problem
            return
        }
        settings[title.folderKey] = url.path
        snapshot.ownFolders[title.id] = url
        if title.id == "coldwar",
           (settings["T9MOD_DIR"]?.isEmpty ?? true) || !folderUsable(for: .t9mod),
           gameFolderProblem(.t9mod, url) == nil {
            settings["T9MOD_DIR"] = url.path
            snapshot.folders[.t9mod] = url
            snapshot.folderProblems[.t9mod] = nil
        }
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
        if title.id == "bo6" { refreshBO6Status() }
        refreshToken += 1
        detectOwnFoldersForClients()
    }

    func forgetOwnFolder(for title: OwnGameTitle) {
        settings[title.folderKey] = nil
        if title.id == "cod3" {
            settings["COD3_SEARCH_ISO"] = "0"
            snapshot.cod3Disc = nil
            snapshot.cod3Ambiguous = false
        }
        if let legacy = title.legacyFolderKey { settings[legacy] = nil }
        settings.save()
        snapshot.ownFolders[title.id] = nil
        refreshStatusSnapshot()
        if title.id == "bo6" { refreshBO6Status() }
        refreshToken += 1
    }

    /// Normalizes a chosen or stored Own Files folder by stepping up out of known
    /// sub-build directories (`sp26`, `sp24`, `sp23`, `cod23`, `_retail_`, etc.) and,
    /// for MWIII outer extracted archive wrappers, stepping cleanly into the single
    /// inner game directory (`Call of Duty - Modern Warfare III` / unambiguous child).
    nonisolated static func resolveOwnFolder(_ title: OwnGameTitle, _ rawURL: URL) -> URL {
        var url = rawURL
        if title.id == "mw4", url.lastPathComponent.lowercased() == "sp26" {
            let parent = url.deletingLastPathComponent()
            if resolveEntryCaseInsensitive("Randgrid.sys", in: parent) != nil,
               checkOwnFolderProblem(title, parent) == nil {
                url = parent
            }
        }
        if title.id == "bo6", ["sp24", "cod24", "mp24"].contains(url.lastPathComponent.lowercased()) {
            let parent = url.deletingLastPathComponent()
            if (resolveEntryCaseInsensitive("Randgrid.sys", in: parent) != nil
                || resolveEntryCaseInsensitive("codhq24_shared.xpak", in: parent) != nil
                || resolveEntryCaseInsensitive("cod.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("cod-cod24.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("cod24-cod.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("mp24-cod.exe", in: parent) != nil),
               checkOwnFolderProblem(title, parent) == nil {
                url = parent
            }
        }
        if title.id == "mwii", ["sp22", "cod22", "_retail_"].contains(url.lastPathComponent.lowercased()) {
            let parent = url.deletingLastPathComponent()
            if (resolveEntryCaseInsensitive("Randgrid.sys", in: parent) != nil
                || resolveEntryCaseInsensitive("cod22-cod.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("cod.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("_retail_", in: parent, directory: true) != nil),
               checkOwnFolderProblem(title, parent) == nil {
                url = parent
            }
        }
        if title.id == "mwiii", ["sp23", "cod23", "_retail_"].contains(url.lastPathComponent.lowercased()) {
            let parent = url.deletingLastPathComponent()
            if (resolveEntryCaseInsensitive("Randgrid.sys", in: parent) != nil
                || resolveEntryCaseInsensitive("cod23-cod.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("cod.exe", in: parent) != nil
                || resolveEntryCaseInsensitive("_retail_", in: parent, directory: true) != nil),
               checkOwnFolderProblem(title, parent) == nil {
                url = parent
            }
        }
        if (title.id == "mwii" || title.id == "mwiii"), checkOwnFolderProblem(title, url) != nil {
            let fm = FileManager.default
            func isNonSymlinkDir(_ u: URL) -> Bool {
                let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return vals?.isDirectory == true && vals?.isSymbolicLink != true
            }
            let wrapperNames = title.id == "mwii"
                ? OwnGameTitle.mwiiWrapperFolderNames
                : OwnGameTitle.mwiiiWrapperFolderNames
            for name in wrapperNames {
                if let child = resolveEntryCaseInsensitive(name, in: url, directory: true),
                   isNonSymlinkDir(child),
                   checkOwnFolderProblem(title, child) == nil {
                    return child
                }
            }
            if let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                let valid = children.filter { child in
                    let low = child.lastPathComponent.lowercased()
                    guard low != "_commonredist", !low.hasPrefix(".macpacker-"), isNonSymlinkDir(child) else { return false }
                    return checkOwnFolderProblem(title, child) == nil
                }
                if valid.count == 1 {
                    return valid[0]
                }
            }
        }
        if title.id == "vanguard" {
            let lowName = url.lastPathComponent.lowercased()
            if lowName == "_retail_" {
                let parent = url.deletingLastPathComponent()
                if checkOwnFolderProblem(title, parent) == nil {
                    url = parent
                }
            } else if lowName == "call of duty" {
                let parent = url.deletingLastPathComponent()
                if (resolveEntryCaseInsensitive("config.ini", in: parent) != nil
                    || resolveEntryCaseInsensitive("StartGame.bat", in: parent) != nil
                    || resolveEntryCaseInsensitive("install.bat", in: parent) != nil),
                   checkOwnFolderProblem(title, parent) == nil {
                    url = parent
                }
            }
            if checkOwnFolderProblem(title, url) != nil {
                let fm = FileManager.default
                func isNonSymlinkDir(_ u: URL) -> Bool {
                    let vals = try? u.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    return vals?.isDirectory == true && vals?.isSymbolicLink != true
                }
                for name in OwnGameTitle.vanguardWrapperFolderNames {
                    if let child = resolveEntryCaseInsensitive(name, in: url, directory: true),
                       isNonSymlinkDir(child),
                       checkOwnFolderProblem(title, child) == nil {
                        return child
                    }
                }
                if let children = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) {
                    let valid = children.filter { child in
                        let low = child.lastPathComponent.lowercased()
                        guard low != "_commonredist", !low.hasPrefix(".macpacker-"), isNonSymlinkDir(child) else { return false }
                        return checkOwnFolderProblem(title, child) == nil
                    }
                    if valid.count == 1 {
                        return valid[0]
                    }
                }
            }
        }
        return url
    }

    func ownHasExecutable(_ name: String, in folder: URL) -> Bool {
        Self.resolveEntryCaseInsensitive(name, in: folder) != nil
    }

    func ownHasMode(_ title: OwnGameTitle, modeId: String, in folder: URL) -> Bool {
        title.candidateExes(forMode: modeId).contains { Self.resolveEntryCaseInsensitive($0, in: folder) != nil }
    }

    func ownAvailableModes(for title: OwnGameTitle, in folder: URL) -> [SteamTitle.Mode] {
        if title.id == "mwiii" {
            var modes: [SteamTitle.Mode] = []
            if ownHasMode(title, modeId: "sp", in: folder) {
                modes.append(title.mode)
            }
            for extra in title.additionalModes where ownHasMode(title, modeId: extra.id, in: folder) {
                modes.append(extra)
            }
            return modes.isEmpty ? [title.mode] : modes
        }
        return [title.mode] + title.additionalModes.filter { ownHasExecutable($0.exe, in: folder) }
    }

    var t9ModFolder: URL? {
        if folderUsable(for: .t9mod), let linked = folder(for: .t9mod) {
            return linked
        }
        if let ownTitle = OwnGameTitle.catalog.first(where: { $0.id == "coldwar" }),
           let own = ownFolder(for: ownTitle) {
            return own
        }
        if steamLibrary["coldwar"]?.state == "installed",
           let steamPath = steamLibrary["coldwar"]?.folder, !steamPath.isEmpty {
            let url = URL(fileURLWithPath: steamPath)
            if gameFolderProblem(.t9mod, url) == nil { return url }
        }
        return nil
    }

    func t9ModUsesSteam(_ folder: URL?) -> Bool {
        guard let folder else { return false }
        let resolved = folder.resolvingSymlinksInPath().path
        if let steamPath = steamLibrary["coldwar"]?.folder, !steamPath.isEmpty {
            if URL(fileURLWithPath: steamPath).resolvingSymlinksInPath().path == resolved {
                return true
            }
        }
        if resolved.contains("/prefix-steam/drive_c/Program Files (x86)/Steam/steamapps/common/") {
            return true
        }
        let lc = resolved.lowercased()
        if lc.contains("/steamapps/common/") {
            if steamStorage.isEmpty { return true }
            return steamStorage.contains { !$0.macPath.isEmpty && resolved.hasPrefix($0.macPath + "/") }
        }
        return false
    }

    func playT9Mod() {
        guard progress == nil, running == nil else { return }
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && snapshot.coldWarCrossArchKit else {
            let msg = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
                ? "Call of Duty: Black Ops Cold War requires macOS 27 or later."
                : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Black Ops Cold War Settings first."
            failDirectLaunch(msg, goTo: .t9mod)
            return
        }
        guard let targetFolder = t9ModFolder else {
            failDirectLaunch("Link a Black Ops: Cold War folder from Steam Library or Your Own Game Files first.", goTo: .t9mod)
            return
        }
        let usesSteam = t9ModUsesSteam(targetFolder)
        if usesSteam && loggingOutSteam { return }
        if (settings["T9MOD_DIR"]?.isEmpty ?? true) || !folderUsable(for: .t9mod) {
            saveFolder(targetFolder, for: .t9mod, key: "T9MOD_DIR")
        }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil, self.bo7Download == nil else { return }
            if usesSteam && self.loggingOutSteam { return }
            self.runningColdWar = true
            self.running = .t9mod
            self.beginDiscordActivity(forID: "t9mod", fallback: "Black Ops: Cold War")
            self.settings["LAST_GAME"] = Game.t9mod.rawValue
            self.settings.save()
            var env: [String: String] = ["COLDWAR_T9": "1", "T9MOD_DIR": targetFolder.path]
            let args: [String]
            if usesSteam {
                env["COLDWAR_STEAM_DIR"] = targetFolder.path
                args = ["t9mod", "steam-play"]
            } else {
                env["OWN_COLDWAR_DIR"] = targetFolder.path
                args = ["t9mod", "play"]
            }
            self.runScript("launch.sh", args, title: "Opening Black Ops: Cold War (T9-Mod)…", env: env,
                      gameWindow: .init(executable: "BlackOpsColdWar.exe", isColdWarCrossArch: true,
                                        acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                self?.runningColdWar = false
                self?.running = nil
                Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                if usesSteam { self?.refreshSteamLibrary() }
                self?.finishDirectLaunchIfNeeded()
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(titleID: "coldwar", settings: settings.values)
        let afterBluetooth: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
                return
            }
            launch()
        }
        if requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(gameTitle: "Call of Duty: Black Ops Cold War", continueLaunch: afterBluetooth) {
            return
        }
        afterBluetooth()
    }

    func playOwn(_ title: OwnGameTitle, mode overrideMode: SteamTitle.Mode? = nil, modOverride: String? = nil, withT9: Bool = false, bo6StatusVerified: Bool = false) {
        guard progress == nil, running == nil else { return }
        if title.id == "cod3" {
            guard let disc = snapshot.cod3Disc else {
                let message = snapshot.cod3Ambiguous
                    ? "Multiple Call of Duty 3 discs were found. Choose one in Your Own Game Files."
                    : "Choose your Call of Duty 3 PS2 ISO in Your Own Game Files."
                failDirectLaunch(message, goTo: .ownFiles)
                return
            }
            running = .ownFiles
            mainWindow()?.makeFirstResponder(nil)
            cod3Progress = nil
            let native = cod3Native
            let unlock = native && cod3UnlockFPS
            let legacyFPS = unlock ? false : cod3PatchFPS
            let usesBundled = native && !cod3StartAtSaintLo && !disc.isPAL && COD3Files.bundledNativeEngine(kitRoot: Paths.kit) != nil
            runScript("cod3.sh", [disc.url.path, native ? "" : (snapshot.cod3BIOS?.path ?? ""), String(cod3Scale),
                                  legacyFPS ? "1" : "0", cod3ShowFPS ? "1" : "0",
                                  cod3Sharpen ? "1" : "0", cod3Resume ? "1" : "0", cod3Mouse, cod3Display,
                                  cod3FrameGeneration ? "1" : "0", native ? "native" : "pcsx2",
                                  native && cod3HardwareDrawing ? "1" : "0", cod3StartAtSaintLo ? "1" : "0",
                                  native && cod3MouseInvertY ? "1" : "0",
                                  native ? (cod3Rumble ? "1" : "0") : "1",
                                  String(format: "%.2f", cod3StickDeadzone),
                                  unlock ? "1" : "0",
                                  native ? cod3FrameRateTarget : "adaptive",
                                  native && cod3DirectMouse ? "1" : "0", cod3Renderer.rawValue,
                                  cod3AnisotropicFiltering.rawValue, cod3MetalFX ? "1" : "0",
                                  cod3Fullscreen ? "1" : "0"],
                      title: "Opening Call of Duty 3…",
                      gameWindow: .init(executable: native ? (usesBundled ? "SiliconiumCOD3" : "COD3") : "PCSX2", isCOD3: true, acceptsFullscreenWindows: true,
                                        acceptsRaisedWindows: true)) { [weak self] in
                self?.cod3Progress = nil
                self?.running = nil
                if self?.directLaunchAutoClose != true {
                    self?.isDirectLaunchSession = false
                    self?.dismissDirectLaunchHUD()
                }
                self?.finishDirectLaunchIfNeeded()
            }
            return
        }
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
        if title.id == "mw19", !iw8RuntimeReady(warzone: false) {
            let msg = iw8Runtime(warzone: false) == .needsMacOS27
                ? "Call of Duty: Modern Warfare requires macOS 27 or later."
                : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Modern Warfare Settings first."
            failDirectLaunch(msg, goTo: .ownFiles)
            return
        }
        if IWDX12Preferences.titleIds.contains(title.id), !iwDX12RuntimeReady(for: title.id) {
            let msg = iwDX12Runtime(for: title.id) == .needsMacOS27
                ? "\(title.title) requires macOS 27 or later."
                : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in \(title.title) Settings first."
            failDirectLaunch(msg, goTo: .ownFiles)
            return
        }
        let activeMode = overrideMode ?? title.mode
        let selection = modOverride ?? ownMod(title)?.id
        if let reason = SteamTitle.modeRestriction(title.id, activeMode.id, fix: selection) {
            failDirectLaunch(reason, goTo: .ownFiles)
            return
        }
        let effectiveModId = SteamTitle.launchFix(title.id, activeMode.id, fix: selection)
        if title.id == "bo6" {
            let bo6Folder = ownFolder(for: title) ?? bo6OwnGameFolder()
            let folderMatchesStatus: Bool = {
                guard let bo6Folder, !bo6Status.ownDir.isEmpty else { return false }
                return URL(fileURLWithPath: bo6Status.ownDir).resolvingSymlinksInPath().standardizedFileURL.path
                    == bo6Folder.resolvingSymlinksInPath().standardizedFileURL.path
            }()
            if !bo6StatusVerified && bo6Folder != nil && !folderMatchesStatus {
                guard !bo6PreLaunchDetecting else { return }
                bo6PreLaunchDetecting = true
                Task { @MainActor [weak self] in
                    let status = await Task.detached(priority: .userInitiated) {
                        Self.parseBO6StatusOutput(Self.capture("bo6.sh", ["status"]))
                    }.value
                    guard let self else { return }
                    self.bo6PreLaunchDetecting = false
                    self.bo6Status = status
                    self.playOwn(title, mode: overrideMode, modOverride: modOverride, withT9: withT9, bo6StatusVerified: true)
                }
                return
            }
            if (bo6OwnIsFullBuild || effectiveModId == "t10mod") && t10ModPath(for: bo6Folder) == nil {
                presentMissingClient(.t10Mod, gameFolder: bo6Folder,
                                     problemDetail: userClientConflictDetail(for: .t10Mod, in: bo6Folder),
                                     goTo: .ownFiles) { [weak self] in
                    self?.playOwn(title, mode: overrideMode, modOverride: modOverride, withT9: withT9)
                }
                return
            }
        }
        let launch: @MainActor () -> Void = { [weak self] in
            guard let self, self.progress == nil, self.running == nil, self.bo7Download == nil else { return }
            self.runningColdWar = title.id == "coldwar"
            self.runningMW19 = title.id == "mw19"
            self.runningBO6 = title.id == "bo6"
            self.runningMW4 = title.id == "mw4"
            self.runningIWDX12 = IWDX12Preferences.titleIds.contains(title.id) ? title.id : nil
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
            if activeMode.id == "sp",
               IWPadPreferences.titleIds.contains(title.id),
               effectiveModId == "iwpad" || effectiveModId == "mw2enhanced_iwpad" || effectiveModId == "cod1plus_iwpad" {
                let pref = self.settings["IWPAD_ICONS"] ?? (title.id == "waw" ? self.settings["WAW_IWPAD_ICONS"] : nil)
                let icons = BluetoothControllerAccess.iwPadButtonIcons(preference: pref)
                env["IWPAD_ICONS"] = icons
                if title.id == "waw" {
                    env["WAW_IWPAD_ICONS"] = icons
                }
                for (k, v) in IWPadPreferences(self.settings.values).launchEnvironment {
                    env[k] = v
                }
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
                    self?.runningMW19 = false
                    self?.running = nil
                    Self.restoreDisplayMode { AppState.shared.refreshDisplay() }
                    self?.finishDirectLaunchIfNeeded()
                }
                return
            }
            if IWDX12Preferences.titleIds.contains(title.id) {
                let action: String
                let launchTitle: String
                let watchedExe: String
                if title.id == "mwiii" {
                    let modeTag = (activeMode.id == "sp" || activeMode.id == "mp") ? activeMode.id : "play"
                    action = "mwiii-\(modeTag)"
                    if modeTag == "sp" {
                        launchTitle = "Opening Call of Duty: Modern Warfare III (Campaign)…"
                        watchedExe = "sp23-cod.exe"
                    } else if modeTag == "mp" {
                        launchTitle = "Opening Call of Duty: Modern Warfare III (MP / Zombies)…"
                        let hasCod23 = ownFolderURL.map {
                            Self.resolveEntryCaseInsensitive("cod23-cod.exe", in: $0) != nil
                                || Self.resolveEntryCaseInsensitive("cod23/cod23-cod.exe", in: $0) != nil
                                || Self.resolveEntryCaseInsensitive("_retail_/cod23-cod.exe", in: $0) != nil
                                || Self.resolveEntryCaseInsensitive("_retail_/cod23/cod23-cod.exe", in: $0) != nil
                        } ?? true
                        watchedExe = hasCod23 ? "cod23-cod.exe" : "cod.exe"
                    } else {
                        launchTitle = "Opening \(title.title)…"
                        watchedExe = URL(fileURLWithPath: resolvedExe).lastPathComponent
                    }
                } else if title.id == "mwii" {
                    action = "mwii-sp"
                    launchTitle = "Opening Call of Duty: Modern Warfare II (Campaign)…"
                    watchedExe = "sp22-cod.exe"
                } else {
                    action = "\(title.id)-play"
                    launchTitle = "Opening \(title.title)…"
                    watchedExe = URL(fileURLWithPath: resolvedExe).lastPathComponent
                }
                self.runScript("launch.sh", ["own", action], title: launchTitle, env: env,
                          gameWindow: .init(executable: watchedExe, isIWDX12: true,
                                            acceptsFullscreenWindows: true, acceptsRaisedWindows: true)) { [weak self] in
                    self?.runningIWDX12 = nil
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
                let usesT10 = self.bo6OwnIsFullBuild || effectiveModId == "t10mod"
                self.runScript("launch.sh", ["own", "bo6-play"],
                          title: usesT10 ? "Opening Call of Duty: Black Ops 6 (T10-Mod)…" : "Opening Call of Duty: Black Ops 6…",
                          env: env,
                          gameWindow: .init(executable: usesT10 ? "t10-mod.exe" : "sp24-cod.exe", isBO6CrossArch: true,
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
        let isCrossArchTitle = ["mw4", "bo6", "coldwar", "mw19"].contains(title.id)
            || IWDX12Preferences.titleIds.contains(title.id)
        let afterBluetooth: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
                return
            }
            launch()
        }
        if isCrossArchTitle,
           requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(gameTitle: title.title, continueLaunch: afterBluetooth) {
            return
        }
        afterBluetooth()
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
        case .iw6x: engineInstalled && folderUsable(for: .iw6x)
        case .s1x: engineInstalled && folderUsable(for: .s1x)
        case .iw7mod: engineInstalled && folderUsable(for: .iw7mod)
        case .horizonmw: engineInstalled && folderUsable(for: .horizonmw)
        case .iw8mod: folderUsable(for: .iw8mod) && iw8RuntimeReady(warzone: true)
        case .iw8x: snapshot.iw8xInstalled && iw8xRuntimeReady
        case .t9mod:
            ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                && snapshot.coldWarCrossArchKit
                && t9ModFolder != nil
        case .t10mod:
            snapshot.coldWarCrossArchKit && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                && snapshot.ownFolders["bo6"] != nil
        case .kronos:
            bo7Status.installed
                && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                && (bo7Status.crossArchInstalled || snapshot.coldWarCrossArchKit)
        case .alterware: false
        case .bo3: bo3Installed
        case .steam: engineInstalled && steamCampaign["steam"] == "installed"
        case .battlenet: engineInstalled && battlenet["battlenet"] == "installed"
        case .ownFiles:
            snapshot.cod3Ready
                || (ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                    && snapshot.coldWarCrossArchKit
                    && (snapshot.ownFolders["coldwar"] != nil || snapshot.ownFolders["bo6"] != nil || snapshot.ownFolders["mw4"] != nil))
                || (snapshot.ownFolders["mw19"] != nil && iw8RuntimeReady(warzone: false))
                || IWDX12Preferences.titleIds.contains { snapshot.ownFolders[$0] != nil && iwDX12RuntimeReady(for: $0) }
                || (engineInstalled && snapshot.ownFolders.keys.contains {
                    $0 != "mw19" && $0 != "coldwar" && $0 != "bo6" && $0 != "mw4" && !IWDX12Preferences.titleIds.contains($0)
                })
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
        case .iw6x: panel.message = "Select the Ghosts folder you downloaded with CB Launcher (containing iw6mp64_ship.exe or iw6sp64_ship.exe, not a Steam Library folder) to link it in Siliconium."
        case .s1x: panel.message = "Select the Advanced Warfare folder you downloaded with CB Launcher (containing s1_mp64_ship.exe or s1_sp64_ship.exe, not a Steam Library folder) to link it in Siliconium."
        case .iw7mod: panel.message = "Choose the Infinite Warfare folder with iw7_ship.exe, common.ff and main/. Siliconium sends this folder to CB Launcher when you press Play."
        case .horizonmw: panel.message = "Choose your Modern Warfare Remastered Multiplayer folder (with h1_mp64_ship.exe; Steam downloads stay untouched)."
        case .iw8mod, .iw8x: panel.message = expectedFolderDetail(game)
        case .t9mod: panel.message = "Choose your Black Ops: Cold War Windows folder containing BlackOpsColdWar.exe."
        default: panel.message = "Choose the \(game.title) game folder."
        }
        guard panel.runModal() == .OK, let selection = panel.url else { return }
        let url: URL
        if game == .iw8mod || game == .iw8x {
            guard let root = IW8Folder.selectedRoot(selection) else {
                error = "Choose a single Modern Warfare (2019) folder containing ModernWarfare.exe or game_dx12_ship_replay.exe."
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
        if game == .iw8x { refreshIW8xStatus() }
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
        guard zdProcess == nil, plutoniumModTask == nil else { return }
        guard running != .bo2 else {
            plutoniumModError = "Close Black Ops II before modifying Zombies Declassified."
            return
        }
        let titles = ["install": "Installing Zombies Declassified…", "verify": "Checking Zombies Declassified…",
                      "remove": "Removing Zombies Declassified…"]
        let doneToasts = ["install": "Zombies Declassified installed.", "verify": "All Zombies Declassified files verified.",
                          "remove": "Removed Zombies Declassified."]
        let title = titles[action] ?? "Working on Zombies Declassified…"
        plutoniumModError = nil
        zdUserCancelled = false
        zdLastError = nil
        zdProgress = title
        logStore.append("— \(title)")

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [Paths.kit.appendingPathComponent("zombies-declassified.sh").path, action]
        p.environment = Paths.processEnvironment()
        p.qualityOfService = .userInitiated
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        zdProcess = p

        let lineBuf = LineStreamBuffer()
        let handleChunk: @Sendable ([String]) -> Void = { [weak self] lines in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for line in lines {
                    self.logStore.append(line)
                    if line.hasPrefix("==> ") {
                        self.zdProgress = String(line.dropFirst(4))
                    } else if line.hasPrefix("ERROR: ") {
                        self.zdLastError = String(line.dropFirst(7))
                    }
                }
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let lines = lineBuf.append(data)
            if !lines.isEmpty { handleChunk(lines) }
        }
        p.terminationHandler = { [weak self] proc in
            pipe.fileHandleForReading.readabilityHandler = nil
            let tail = lineBuf.finish()
            Task { @MainActor [weak self] in
                guard let self else { return }
                for line in tail {
                    self.logStore.append(line)
                    if line.hasPrefix("ERROR: ") {
                        self.zdLastError = String(line.dropFirst(7))
                    }
                }
                let cancelled = self.zdUserCancelled
                let errMsg = self.zdLastError
                self.zdProcess = nil
                self.zdProgress = nil
                self.zdUserCancelled = false
                self.zdLastError = nil
                self.refreshZD()
                if cancelled {
                    self.showToast("Cancelled Zombies Declassified.")
                } else if proc.terminationStatus == 0 {
                    self.showToast(doneToasts[action] ?? "Zombies Declassified updated.")
                } else {
                    self.plutoniumModError = errMsg ?? "Zombies Declassified failed (exit \(proc.terminationStatus))."
                }
            }
        }
        do {
            try p.run()
        } catch {
            zdProcess = nil
            zdProgress = nil
            plutoniumModError = "Could not start Zombies Declassified installer: \(error.localizedDescription)"
        }
    }

    func cancelZombiesDeclassified() {
        guard let proc = zdProcess else { return }
        zdUserCancelled = true
        if proc.isRunning {
            let pid = proc.processIdentifier
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-TERM", "-P", "\(pid)"]
            try? pkill.run()
            pkill.waitUntilExit()
            proc.terminate()
        }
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
                      "cod4x": "Removing the CoD4X setup", "iw6x": "Removing the Ghosts (IW6X) setup",
                      "s1x": "Removing the Advanced Warfare (S1X Client) setup", "iw7mod": "Removing the IW7-Mod setup",
                      "horizonmw": "Removing the Horizon MW setup",
                      "iw8mod": "Removing the IW8-Mod setup",
                      "iw8x": "Removing the IW8x setup",
                      "coldwar": "Removing the Black Ops: Cold War setup",
                      "bo6": "Removing the Black Ops 6 setup",
                      "all": "Removing the engine and Plutonium", "bo3": "Removing BO3 Mac Client"]
        runningColdWar = false
        runningMW19 = false
        runningBO6 = false
        runningMW4 = false
        runningSteamTitleId = nil
        runningSteamModeId = nil
        running = nil
        runScript("uninstall.sh", [what], title: titles[what] ?? "Removing") { [weak self] in
            guard let self else { return }
            self.reloadSettingsFromDisk()
            DiscordPresence.shared.setEnabled(self.discordPresenceEnabled)
            self.refreshStatusSnapshot()
            self.refreshIW8xStatus()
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
        if title.id == "mw2", let id = mod?.id, id == "mw2enhanced" || id == "mw2enhanced_iwpad" {
            refreshMW2Enhanced(force: true)
        }
    }

    func bnetMod(_ title: BattleNetTitle) -> SteamTitle.Mod? {
        let id = settings["STEAM_MOD_\(title.id.uppercased())"]
        return title.mods.first { $0.id == id }
    }
    func setBnetMod(_ title: BattleNetTitle, _ mod: SteamTitle.Mod?) {
        settings["STEAM_MOD_\(title.id.uppercased())"] = mod?.id
        settings.save()
    }

    var bo3AudioDeviceUID: String? {
        guard let raw = settings[AudioOutputSettings.bo3DeviceKey],
              !AudioOutputState.isAutomaticValue(raw) else { return nil }
        return AudioOutputDevice.sanitizeUID(raw)
    }

    var bo3AudioDeviceName: String? {
        guard bo3AudioDeviceUID != nil,
              let raw = settings[AudioOutputSettings.bo3DeviceNameKey],
              !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return AudioOutputDevice.sanitizeName(raw)
    }

    func bo3AudioState(devices: [AudioOutputDevice]? = nil) -> AudioOutputState {
        AudioOutputState.resolve(
            savedUID: bo3AudioDeviceUID,
            savedName: bo3AudioDeviceName,
            devices: devices ?? audioOutputs.devices
        )
    }

    func setBO3AudioDevice(_ device: AudioOutputDevice?) {
        if let device {
            setBO3AudioDevice(uid: device.uid, name: device.name)
        } else {
            setBO3AudioDevice(uid: "", name: "")
        }
    }

    func setBO3AudioDevice(uid: String, name: String, save: Bool = true) {
        let cleanUID = AudioOutputDevice.sanitizeUID(uid)
        if AudioOutputState.isAutomaticValue(cleanUID) {
            settings[AudioOutputSettings.bo3DeviceKey] = nil
            settings[AudioOutputSettings.bo3DeviceNameKey] = nil
        } else {
            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = audioOutputs.devices.first(where: { $0.uid == cleanUID })?.name
                ?? (trimmedName.isEmpty ? nil : AudioOutputDevice.sanitizeName(name))
            settings[AudioOutputSettings.bo3DeviceKey] = cleanUID
            settings[AudioOutputSettings.bo3DeviceNameKey] = resolvedName
        }
        if save { settings.save() }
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

    /// Open a Plutonium game's mods folder in Finder, creating it inside the shared prefix if needed.
    func openPlutoniumModsFolder(for game: Game) {
        guard prefixReady, let modsURL = Paths.plutoniumModsFolder(for: game) else { return }
        do {
            try FileManager.default.createDirectory(at: modsURL, withIntermediateDirectories: true)
        } catch {
            showToast("Could not open \(game.title) mods folder: \(error.localizedDescription)")
            return
        }
        if !NSWorkspace.shared.open(modsURL) {
            showToast("Could not open \(game.title) mods folder.")
        }
    }

    func openPlutoniumMods(for game: Game) {
        guard game.usesPlutonium else { return }
        plutoniumModError = nil
        refreshPlutoniumMods(for: game)
        plutoniumModsGame = game
        refreshRemotePlutoniumCatalog(force: false)
    }

    func refreshRemotePlutoniumCatalog(force: Bool = true) {
        if !force, let last = plutoniumCatalogLastFetch, Date().timeIntervalSince(last) < 300 {
            return
        }
        guard !plutoniumCatalogRefreshing else { return }
        plutoniumCatalogRefreshing = true
        Task { @MainActor [weak self] in
            defer { self?.plutoniumCatalogRefreshing = false }
            do {
                let fetched = try await PlutoniumModCatalog.fetchRemote()
                self?.plutoniumModCatalog = fetched
                self?.plutoniumCatalogLastFetch = Date()
                if force {
                    self?.showToast("Mod catalog updated (\(fetched.count) mods).")
                }
            } catch {
                // Silent fallback to cached/built-in catalog on automatic background refresh.
                if force {
                    self?.showToast("Using built-in mod catalog (could not reach GitHub).")
                }
            }
        }
    }

    func refreshPlutoniumMods(for game: Game) {
        guard let pid = game.plutoniumID else { return }
        let manifest = PlutoniumModInstaller.loadManifest(for: game)
        installedPlutoniumMods[pid] = manifest.mods
    }

    func installedMods(for game: Game) -> [InstalledPlutoniumMod] {
        guard let pid = game.plutoniumID else { return [] }
        return installedPlutoniumMods[pid] ?? []
    }

    func installPlutoniumMod(_ entry: PlutoniumModEntry, for game: Game) {
        guard prefixReady, let storageRoot = PlutoniumModInstaller.storageRoot(for: game) else {
            plutoniumModError = "Set up Plutonium first before installing mods."
            return
        }
        guard running != game else {
            plutoniumModError = "Close \(game.title) before installing mods."
            return
        }
        guard plutoniumModTask == nil, zdProcess == nil else { return }
        plutoniumModError = nil
        plutoniumModProgress = PlutoniumModInstallProgress(
            modID: entry.id, modName: entry.name, stage: "Starting download…", bytesDownloaded: 0, bytesTotal: 0
        )

        plutoniumModTask = Task { @MainActor [weak self] in
            defer {
                self?.plutoniumModTask = nil
                self?.plutoniumModProgress = nil
            }
            do {
                let installed = try await PlutoniumModInstaller.downloadAndInstall(
                    entry: entry,
                    storageRoot: storageRoot
                ) { [weak self] prog in
                    Task { @MainActor in
                        self?.plutoniumModProgress = prog
                    }
                }
                self?.refreshPlutoniumMods(for: game)
                self?.showToast("Installed \(installed.name).")
            } catch is CancellationError {
                self?.showToast("Cancelled \(entry.name) download.")
            } catch {
                self?.plutoniumModError = error.localizedDescription
            }
        }
    }

    func cancelPlutoniumModInstall() {
        plutoniumModTask?.cancel()
        plutoniumModTask = nil
        plutoniumModProgress = nil
    }

    /// Cancel a running non-game script task (e.g. Zombies Declassified install/verify) without killing any running game.
    func cancelActiveSetupTask() {
        guard running == nil, progress != nil else { return }
        progress = nil
        userStoppedTask = task
        if let proc = task, proc.isRunning {
            let pid = proc.processIdentifier
            // Also terminate child processes (e.g. python3 running zdinstall.py) so downloads stop immediately.
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-TERM", "-P", "\(pid)"]
            try? pkill.run()
            pkill.waitUntilExit()
            proc.terminate()
        }
    }

    func uninstallPlutoniumMod(_ mod: InstalledPlutoniumMod, for game: Game) {
        guard let storageRoot = PlutoniumModInstaller.storageRoot(for: game) else { return }
        guard running != game else {
            plutoniumModError = "Close \(game.title) before removing mods."
            return
        }
        guard plutoniumModTask == nil, zdProcess == nil else { return }
        plutoniumModError = nil
        do {
            try PlutoniumModInstaller.uninstall(modID: mod.id, storageRoot: storageRoot)
            refreshPlutoniumMods(for: game)
            showToast("Removed \(mod.name).")
        } catch {
            plutoniumModError = "Could not remove \(mod.name): \(error.localizedDescription)"
        }
    }

    func importPlutoniumModZip(for game: Game) {
        guard prefixReady, let storageRoot = PlutoniumModInstaller.storageRoot(for: game) else {
            plutoniumModError = "Set up Plutonium first before importing mods."
            return
        }
        guard running != game else {
            plutoniumModError = "Close \(game.title) before importing mods."
            return
        }
        guard plutoniumModTask == nil, zdProcess == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import \(game.title) Mod ZIP"
        panel.message = "Choose a downloaded mod .zip (e.g. Ashes of the Damned, UGX-Mods, or Plutonium Forum)."
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard plutoniumModTask == nil, zdProcess == nil, running != game else { return }

        plutoniumModError = nil
        plutoniumModProgress = PlutoniumModInstallProgress(
            modID: "local-import",
            modName: url.deletingPathExtension().lastPathComponent,
            stage: "Extracting & verifying ZIP…",
            bytesDownloaded: 0,
            bytesTotal: 0
        )

        plutoniumModTask = Task { @MainActor [weak self] in
            defer {
                self?.plutoniumModTask = nil
                self?.plutoniumModProgress = nil
            }
            do {
                let installed = try await Task.detached(priority: .userInitiated) {
                    try PlutoniumModInstaller.importLocalZip(archiveURL: url, game: game, storageRoot: storageRoot)
                }.value
                self?.refreshPlutoniumMods(for: game)
                self?.showToast("Imported \(installed.name).")
            } catch {
                self?.plutoniumModError = error.localizedDescription
            }
        }
    }

    nonisolated static let sponsorURL = URL(string: "https://github.com/sponsors/sirdankdabs")!
    nonisolated static let buyMeACoffeeURL = URL(string: "https://buymeacoffee.com/sirdankdabs")!
    nonisolated static let discordURL = UserClientRequirement.siliconiumDiscordURL

    func openDiscord() {
        NSWorkspace.shared.open(Self.discordURL)
    }

    func openGitHubSponsors() {
        NSWorkspace.shared.open(Self.sponsorURL)
    }

    func openBuyMeACoffee() {
        NSWorkspace.shared.open(Self.buyMeACoffeeURL)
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

    @Published var plutoniumFastDL: PlutoniumFastDLSession? = nil
    @Published var showPlutoniumFastDLSheet = false
    private var plutoniumFastDLTask: Task<Void, Never>? = nil
    private var plutoniumFastDLDownloader: (any FastDLCancellable)? = nil
    private var plutoniumFastDLOpID: UInt64 = 0

    struct PlutoniumFastDLSession {
        let id: UInt64
        let game: Game
        let mode: PlayMode
        let address: String
        let serverName: String
        let apiModHint: String?
        var resolvedServerName: String?
        var progress: PlutoniumFastDLProgress
        var errorMessage: String?
        var canFallbackLaunch: Bool
        var isCancelling: Bool

        var displayServerName: String {
            if let resolved = resolvedServerName, !resolved.isEmpty { return resolved }
            return serverName
        }
    }

    func play(_ game: Game, mode: PlayMode, lan: Bool = false, envOverrides: [String: String] = [:]) {
        guard progress == nil, running == nil, !loggingOutSteam, plutoniumFastDL == nil else { return }
        if game == .iw8mod, !iw8RuntimeReady(warzone: true) {
            let msg = iw8Runtime(warzone: true) == .needsMacOS27
                ? "Modern Warfare (2019) (IW8-Mod) requires macOS 27 or later."
                : "Import the full Apple Game Porting Toolkit 4 disk image (with CrossArchitecture) in IW8-Mod Settings first."
            failDirectLaunch(msg, goTo: .iw8mod)
            return
        }
        if game == .iw8x {
            if !iw8xRuntimeReady {
                let msg = iw8xRuntime() == .needsMacOS27
                    ? "Modern Warfare (2019) (IW8x) requires macOS 27 or later."
                    : "Import the full Apple Game Porting Toolkit 4 disk image (with CrossArchitecture) in IW8x Settings first."
                failDirectLaunch(msg, goTo: .iw8x)
                return
            }
            if !snapshot.iw8xInstalled && resolvedUserClientPath(for: .iw8x, in: nil) == nil {
                presentMissingClient(.iw8x, gameFolder: nil, goTo: .iw8x) { [weak self] in
                    self?.play(game, mode: mode, lan: lan, envOverrides: envOverrides)
                }
                return
            }
        }
        if game == .iw8mod {
            let iw8Folder = folder(for: .iw8mod)
                ?? settings["IW8MOD_DIR"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            if let iw8Folder {
                snapshot.updateIW8Folder(iw8Folder)
            }
            if resolvedUserClientPath(for: .iw8Mod, in: iw8Folder) == nil {
                presentMissingClient(.iw8Mod, gameFolder: iw8Folder,
                                     problemDetail: userClientConflictDetail(for: .iw8Mod, in: iw8Folder),
                                     goTo: .iw8mod) { [weak self] in
                    self?.play(game, mode: mode, lan: lan, envOverrides: envOverrides)
                }
                return
            }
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
            if game == .iw8x {
                try? FileManager.default.removeItem(at: GameWindowTarget.iw8xReadyFile)
            }
            let name = self.settings["PLAYER_NAME"] ?? "Player"
            let args = [game.rawValue, mode.id, name] + (lan ? ["--lan"] : [])
            let launchTitle = game == .iw8x ? "Opening IW8x launcher…" : "Loading…"
            self.runScript("launch.sh", args, title: launchTitle, env: envOverrides, gameWindow: .game(game, mode: mode.id)) { [weak self] in
                if game.usesCBLauncher { self?.refreshCBLauncherStatus() }
                if game == .iw8x { self?.refreshIW8xStatus() }
                self?.watchUntilStopped()
            }
            if game.usesCBLauncher, self.running == game {
                self.activateCBLauncherWindow(forPlay: game)
            }
        }
        let explicitMic = ControllerDiagnostics.hasExplicitTitleMicOptIn(
            titleID: game.rawValue, settings: settings.values, envOverrides: envOverrides
        )
        let afterBluetooth: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            if self.requestMicrophoneBeforeLaunchIfNeeded(explicitMicOptIn: explicitMic, continueLaunch: launch) {
                return
            }
            launch()
        }
        if game == .iw8mod || game == .iw8x,
           requestBluetoothAccessBeforeCrossArchLaunchIfNeeded(gameTitle: game.title, continueLaunch: afterBluetooth) {
            return
        }
        afterBluetooth()
    }

    /// Resolve a live process's real kernel vnode executable path via `proc_pidpath`
    /// before falling back to LaunchServices `NSRunningApplication.executableURL`
    /// (which for an app-bundled helper like `Contents/Helpers/SiliconiumCOD3` can
    /// report the enclosing app's `CFBundleExecutable`).
    nonisolated private static func resolvedProcessExecutableURL(pid: Int32, app: NSRunningApplication) -> URL? {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        if pid > 1, proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            let resolved = String(cString: path)
            if !resolved.isEmpty { return URL(fileURLWithPath: resolved) }
        }
        return app.executableURL
    }

    /// Check both the launcher's session lock and the private executable.
    /// A stale PID or a standalone PCSX2 window must never receive Stop.
    private static var activeCOD3Game: NSRunningApplication? {
        let session = Paths.home.appendingPathComponent("cod3/session.pid")
        guard let lock = try? String(contentsOf: session, encoding: .utf8),
              let pid = Int32(lock.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1,
              let game = NSRunningApplication(processIdentifier: pid), !game.isTerminated,
              let url = resolvedProcessExecutableURL(pid: pid, app: game),
              COD3Files.isPrivateRuntime(url) else { return nil }
        return game
    }

    /// Bash defers TERM while a foreground download or compiler is running.
    /// Signal only the launcher's own group. exec keeps its PID, so the
    /// original Process.executableURL cannot distinguish setup from play.
    private func cancelCOD3Setup(_ session: Process) -> Bool {
        guard cod3Session === session, session.isRunning,
              session.arguments?.first == Paths.kit.appendingPathComponent("cod3.sh").path else { return false }
        let pid = session.processIdentifier
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard pid > 1, getpgid(pid) == pid, pid != getpgrp(),
              proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              String(cString: path) == "/bin/bash", session.isRunning else { return false }
        return killpg(pid, SIGTERM) == 0
    }

    func stop() {
        if let game = resumedCOD3 {
            game.terminate()
            return
        }
        if let session = cod3Session {
            // Keep the game marked busy until its termination handler runs.
            // Give the game time to flush its saves. During setup the
            // launcher owns this process until it execs the chosen runtime.
            gameWindowTask?.cancel()
            gameWindowTask = nil
            cod3Progress = nil
            guard !cancelCOD3Setup(session), session.isRunning else { return }
            if let game = NSRunningApplication(processIdentifier: session.processIdentifier),
               game.terminate() { return }
            if session.isRunning { kill(session.processIdentifier, SIGTERM) }
            return
        }
        let stoppingGame = running
        let stoppingColdWar = runningColdWar || stoppingGame == .t9mod
        let stoppingMW19 = runningMW19 || runningSteamTitleId == "mw19"
        let stoppingBO6 = runningBO6 || stoppingGame == .t10mod
        let stoppingBO7 = runningBO7 || stoppingGame == .kronos
        let stoppingIWDX12 = runningIWDX12
        let stoppingMW4 = runningMW4
        gameWindowTask?.cancel()
        gameWindowTask = nil
        iw8xGameBootTask?.cancel()
        iw8xGameBootTask = nil
        dismissDirectLaunchHUD()
        cbLauncherFocusTask?.cancel()
        cbLauncherFocusTask = nil
        progress = nil
        runningColdWar = false
        runningMW19 = false
        runningBO6 = false
        runningBO7 = false
        runningMW4 = false
        runningIWDX12 = nil
        runningSteamTitleId = nil
        runningSteamModeId = nil
        running = nil
        userStoppedTask = task
        task?.terminate()
        if stoppingColdWar {
            runScript("launch.sh", ["stop", "coldwar"], title: nil)
        } else if stoppingMW19 {
            runScript("launch.sh", ["stop", "mw19"], title: nil)
        } else if stoppingBO6 {
            runScript("launch.sh", ["stop", "bo6"], title: nil)
        } else if stoppingBO7 {
            runScript("launch.sh", ["stop", "bo7"], title: nil)
        } else if let iwId = stoppingIWDX12 {
            runScript("launch.sh", ["stop", iwId], title: nil)
        } else if stoppingMW4 {
            runScript("launch.sh", ["stop", "mw4"], title: nil)
        } else if let stoppingGame, stoppingGame.usesCBLauncher {
            runScript("launch.sh", ["stop", stoppingGame.rawValue], title: nil)
        } else if stoppingGame == .iw8mod {
            runScript("launch.sh", ["stop", "iw8mod"], title: nil)
        } else if stoppingGame == .iw8x {
            runScript("launch.sh", ["stop", "iw8x"], title: nil)
        } else {
            runScript("launch.sh", ["stop"], title: nil)
        }
    }

    nonisolated static var engineRunning: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"codsp\.exe|codmp\.exe|coduosp\.exe|coduomp\.exe|cod2sp(_s)?\.exe|cod2mp_s\.exe|iw3sp\.exe|iw3sp_mod\.exe|iw3mp\.exe|cod4x18_dedrun\.exe|codwaw\.exe|codwawmp\.exe|t4mp\.exe|t4sp\.exe|iw4sp\.exe|iw4mp\.exe|iw4x(-sp|-launcher)?\.exe|blackops\.exe|blackopsmp\.exe|t5mp\.exe|t5sp\.exe|iw5sp\.exe|iw5-mod\.exe|iw5mp\.exe|t6sp\.exe|t6sp-mod\.exe|t6mp\.exe|t6zm\.exe|iw6sp64_ship\.exe|iw6mp64_ship\.exe|iw6x\.exe|s1_sp64_ship\.exe|s1_mp64_ship\.exe|s1x\.exe|boiii(-[[:alnum:]._-]+)?\.exe|blackops3\.exe|modlauncher\.exe|iw7_ship\.exe|iw7-mod\.exe|cb-launcher\.exe|h1_sp64_ship\.exe|h1_mp64_ship\.exe|hmw-mod\.exe|hmw launcher\.exe|s2_sp64_ship\.exe|s2_mp64_ship\.exe|blackops4\.exe|mw2cr\.exe|h2_sp64_bnet_ship\.exe|h2-mod\.exe|modernwarfare\.exe([[:space:]]|$)|game_dx12_ship_replay\.exe|iw8-mod\.exe|iw8x\.exe|blackopscoldwar\.exe|t9modmanager\.exe|vanguard\.exe|sp22-cod\.exe|cod22-cod\.exe|sp23-cod\.exe|cod23-cod\.exe|sp24-cod\.exe|cod-cod24\.exe|cod24-cod\.exe|mp24-cod\.exe|t10-mod\.exe|kronoslauncher\.exe|cod25-cod\.exe|metalsharp-apps/kronos-bo7|sp26-cod\.exe|plutonium-launcher-win32\.exe|plutonium-bootstrapper-win32\.exe"#]
        p.standardOutput = FileHandle.nullDevice
        guard ProcessOutput.runAndWait(p) else { return false }
        return p.terminationStatus == 0
    }

    nonisolated static var bo6Running: Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-if", #"sp24-cod\.exe|t10-mod\.exe|cod-cod24\.exe|cod24-cod\.exe|mp24-cod\.exe"#]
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
                let endedGame = self.running
                self.runningColdWar = false
                self.runningMW19 = false
                self.runningBO6 = false
                self.runningBO7 = false
                self.runningMW4 = false
                self.runningIWDX12 = nil
                self.runningSteamTitleId = nil
                self.runningSteamModeId = nil
                self.running = nil
                if endedGame == .iw8x {
                    self.refreshIW8xStatus()
                }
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

    struct ReleaseNoteEntry: Identifiable, Sendable, Equatable {
        var id: String { version }
        let version: String
        let notes: String
    }

    nonisolated static func parseReleaseNotes(_ text: String) -> [ReleaseNoteEntry] {
        var entries: [ReleaseNoteEntry] = []
        var currentVersion: String? = nil
        var currentLines: [String] = []
        var skippingDetails = false

        func flush() {
            guard let v = currentVersion else { return }
            let body = currentLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                entries.append(ReleaseNoteEntry(version: v, notes: body))
            }
        }

        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                flush()
                let heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                let versionToken = heading.split(separator: " ").first.map(String.init) ?? heading
                if versionToken.caseInsensitiveCompare("Unreleased") == .orderedSame {
                    currentVersion = nil
                } else {
                    currentVersion = versionToken
                }
                currentLines = []
                skippingDetails = false
                continue
            }
            guard currentVersion != nil else { continue }
            if line.hasPrefix("**Details**") {
                skippingDetails = true
                continue
            }
            if !skippingDetails {
                currentLines.append(line)
            }
        }
        flush()
        return entries
    }

    nonisolated static func allReleaseNotes() -> [ReleaseNoteEntry] {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parseReleaseNotes(text)
    }

    nonisolated static func releaseNotes(for version: String) -> String? {
        allReleaseNotes().first(where: { $0.version == version })?.notes
    }

    func openReleaseNotes() {
        showMainWindow()
        if let notes = Self.releaseNotes(for: appVersion) ?? Self.allReleaseNotes().first?.notes {
            whatsNew = notes
        }
    }

    func canJoinServer(for game: Game) -> Bool {
        if game == .iw6x || game == .s1x { return false }
        guard progress == nil, running == nil, !loggingOutSteam, plutoniumFastDL == nil else { return false }
        if game.usesPlutonium {
            return engineInstalled && prefixReady && plutoniumSignedIn
                && folder(for: game) != nil && folderProblem(for: game) == nil
                && !(game == .iw5 && (mw3Download != nil || mw3DownloadCancelling))
        }
        if game == .horizonmw { return isReady(.horizonmw) && hmwInstalled }
        return isReady(game)
    }

    func joinServer(_ server: LiveServerInfo, for game: Game) {
        guard let addr = LivePlayersParser.validatedConnectAddress(server.address) else { return }
        let cmd = "/connect \(addr)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)

        if game == .iw6x || game == .s1x {
            showToast("Copied \(cmd) (paste in the in-game console ~)")
            return
        }

        if running != nil {
            showToast("Game is already running. Copied \(cmd) (press ~ to paste)")
            return
        }
        if plutoniumFastDL != nil {
            showPlutoniumFastDLSheet = true
            return
        }
        guard canJoinServer(for: game) else {
            showToast("Set up \(game.title) first. Copied \(cmd)")
            return
        }
        let mode: PlayMode
        if game == .boiii {
            mode = PlayMode(id: "play", title: "Play BOIII", symbol: "play.fill")
        } else if game.usesPlutonium {
            let targetId = server.isZombies ? "zombies" : "mp"
            mode = game.modes.first(where: { $0.id == targetId }) ?? game.modes[0]
        } else {
            guard let first = game.modes.first else { return }
            mode = first
        }
        let fastDLEnabled = settings["PLUTONIUM_NATIVE_FASTDL"] != "0"
        if fastDLEnabled && game.usesPlutonium {
            startPlutoniumFastDLJoin(
                game: game,
                mode: mode,
                address: addr,
                serverName: server.name,
                apiModHint: server.modName ?? livePlayers.modName(for: server, game: game)
            )
            return
        }
        if fastDLEnabled, let engine = communityFastDLEngine(for: game) {
            startCommunityFastDLJoin(
                game: game,
                engine: engine,
                mode: mode,
                address: addr,
                serverName: server.name,
                apiModHint: server.modName ?? livePlayers.modName(for: server, game: game)
            )
            return
        }
        showToast("Joining \(server.name)…")
        play(game, mode: mode, envOverrides: ["SIL_CONNECT_SERVER": addr])
    }

    private func communityFastDLEngine(for game: Game) -> CommunityFastDLEngine? {
        switch game {
        case .iw4: return .iw4x
        case .boiii: return .boiii
        case .horizonmw: return .horizonmw
        case .cod4x: return .cod4x
        default: return nil
        }
    }

    /// Resolves the actual play root used by `launch.sh` for community clients,
    /// mirroring `kit/tools/steam-copy.sh` (`sil_copy_target_dir`) so Steam's own
    /// `steamapps/common/` folder is never modified.
    private func resolvedCommunityPlayRoot(for game: Game) -> (gameRoot: URL, extraModRoots: [URL])? {
        guard let src = folder(for: game) else { return nil }
        let fm = FileManager.default
        let canonPath = src.standardizedFileURL.resolvingSymlinksInPath().path
        let rawPath = src.standardizedFileURL.path
        let isSteamFolder = [rawPath, canonPath].contains { p in
            let low = p.lowercased()
            return low.contains("/steamapps/common/") || low.hasSuffix("/steamapps/common")
        }

        func apfsCopyTarget(client: String, source: URL) -> URL {
            let name = source.lastPathComponent
            let homeDev = (try? fm.attributesOfFileSystem(forPath: Paths.home.path)[.systemNumber] as? NSNumber)?.intValue
            let srcDev = (try? fm.attributesOfFileSystem(forPath: source.path)[.systemNumber] as? NSNumber)?.intValue
            if let homeDev, let srcDev, homeDev != srcDev {
                let low = source.path.lowercased()
                let baseDir: URL
                if let range = low.range(of: "/steamapps/common/") {
                    let prefix = String(source.path[..<range.lowerBound])
                    baseDir = URL(fileURLWithPath: prefix, isDirectory: true).appendingPathComponent(".siliconium", isDirectory: true)
                } else {
                    baseDir = source.deletingLastPathComponent().appendingPathComponent(".siliconium", isDirectory: true)
                }
                let candidate = baseDir.appendingPathComponent(client, isDirectory: true)
                if (try? fm.createDirectory(at: candidate, withIntermediateDirectories: true)) != nil,
                   fm.isWritableFile(atPath: candidate.path) {
                    return candidate.appendingPathComponent(name, isDirectory: true)
                }
            }
            return Paths.home.appendingPathComponent(client, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        }

        switch game {
        case .iw4, .boiii:
            return (src, [])
        case .horizonmw:
            let root = isSteamFolder ? apfsCopyTarget(client: "horizonmw", source: src) : src
            return (root, [])
        case .cod4x:
            let ownCod4 = settings["OWN_COD4_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let ownCanon = ownCod4.isEmpty ? "" : URL(fileURLWithPath: ownCod4).standardizedFileURL.resolvingSymlinksInPath().path
            let usesCopy = isSteamFolder || (!ownCod4.isEmpty && (rawPath == ownCod4 || canonPath == ownCanon))
            let root = usesCopy ? apfsCopyTarget(client: "cod4x", source: src) : src
            var extras: [URL] = []
            let usersDir = Paths.home.appendingPathComponent("prefix-steam/drive_c/users", isDirectory: true)
            if let users = try? fm.contentsOfDirectory(at: usersDir, includingPropertiesForKeys: nil) {
                for u in users where u.lastPathComponent != "Public" {
                    let appData = u.appendingPathComponent("AppData/Local/CallofDuty4MW", isDirectory: true)
                    if fm.fileExists(atPath: appData.path) {
                        extras.append(appData)
                    }
                }
            }
            return (root, extras)
        default:
            return nil
        }
    }

    func startCommunityFastDLJoin(
        game: Game,
        engine: CommunityFastDLEngine,
        mode: PlayMode,
        address: String,
        serverName: String,
        apiModHint: String?
    ) {
        guard let validAddr = LivePlayersParser.validatedConnectAddress(address),
              let roots = resolvedCommunityPlayRoot(for: game),
              canJoinServer(for: game) else {
            showToast("Joining \(serverName)…")
            play(game, mode: mode, envOverrides: ["SIL_CONNECT_SERVER": address])
            return
        }

        plutoniumFastDLOpID &+= 1
        let opID = plutoniumFastDLOpID
        let initialProgress = PlutoniumFastDLProgress(
            phase: .probing,
            serverName: serverName,
            address: validAddr,
            fsGame: apiModHint ?? "",
            totalManifestFiles: 0,
            verifiedFiles: 0,
            skippedFiles: 0,
            totalDownloadFiles: 0,
            completedDownloadFiles: 0,
            downloadedBytes: 0,
            expectedTotalBytes: 0,
            bytesPerSecond: 0,
            currentFile: "",
            message: "Querying \(engine.label) server…"
        )
        plutoniumFastDL = PlutoniumFastDLSession(
            id: opID,
            game: game,
            mode: mode,
            address: validAddr,
            serverName: serverName,
            apiModHint: apiModHint,
            resolvedServerName: nil,
            progress: initialProgress,
            errorMessage: nil,
            canFallbackLaunch: true,
            isCancelling: false
        )
        showToast("Checking \(serverName)…")

        let revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.plutoniumFastDL?.id == opID else { return }
            self.showPlutoniumFastDLSheet = true
        }

        let serverIP = String(validAddr.split(separator: ":", maxSplits: 1).first ?? "")

        plutoniumFastDLTask = Task { @MainActor [weak self] in
            defer { revealTask.cancel() }
            guard let self else { return }

            let plan = await CommunityFastDLProber.probe(
                engine: engine,
                address: validAddr,
                gameRoot: roots.gameRoot,
                extraModRoots: roots.extraModRoots
            )
            guard !Task.isCancelled, self.plutoniumFastDL?.id == opID else { return }

            if let host = plan.hostname, !host.isEmpty {
                self.plutoniumFastDL?.resolvedServerName = host
            }
            let displayName = plan.hostname ?? serverName

            if plan.files.isEmpty {
                let toast: String
                if let fs = plan.fsGame, !fs.isEmpty {
                    toast = "Mod ready (\(fs)) · Instant Join"
                } else {
                    toast = "Joining \(displayName)…"
                }
                self.finishFastDLAndLaunch(
                    opID: opID,
                    game: game,
                    mode: mode,
                    address: validAddr,
                    fsGame: plan.fsGame,
                    toast: toast
                )
                return
            }

            let downloader = CommunityFastDLDownloader(
                serverIP: serverIP,
                gameRoot: roots.gameRoot,
                maxSingleFileBytes: plan.maxSingleFileBytes,
                maxTotalDownloadBytes: plan.maxTotalDownloadBytes,
                followRedirects: plan.followRedirects,
                userAgent: plan.userAgent
            )
            self.plutoniumFastDLDownloader = downloader
            do {
                let result = try await downloader.sync(plan: plan, serverName: displayName) { [weak self] prog in
                    Task { @MainActor [weak self] in
                        guard let self, self.plutoniumFastDL?.id == opID else { return }
                        self.plutoniumFastDL?.progress = prog
                        if prog.phase == .downloading {
                            self.showPlutoniumFastDLSheet = true
                        }
                    }
                }
                guard !Task.isCancelled, self.plutoniumFastDL?.id == opID else { return }
                self.plutoniumFastDLDownloader = nil
                let toastMsg: String
                if result.downloadedCount == 0 && result.skippedCount > 0 {
                    toastMsg = "FastDL verified (\(result.skippedCount) files) · Instant Join"
                } else if result.downloadedCount > 0 {
                    toastMsg = "Downloaded \(result.downloadedCount) file\(result.downloadedCount == 1 ? "" : "s") natively · Instant Join"
                } else {
                    toastMsg = "Joining \(displayName)…"
                }
                self.finishFastDLAndLaunch(
                    opID: opID,
                    game: game,
                    mode: mode,
                    address: validAddr,
                    fsGame: plan.fsGame,
                    toast: toastMsg
                )
            } catch PlutoniumFastDLError.cancelled {
                self.plutoniumFastDLDownloader = nil
                if self.plutoniumFastDL?.id == opID {
                    self.plutoniumFastDL = nil
                    self.showPlutoniumFastDLSheet = false
                }
            } catch {
                revealTask.cancel()
                self.plutoniumFastDLDownloader = nil
                guard self.plutoniumFastDL?.id == opID else { return }
                self.plutoniumFastDL?.errorMessage = error.localizedDescription
                self.plutoniumFastDL?.canFallbackLaunch = true
                self.showPlutoniumFastDLSheet = true
            }
        }
    }

    func startPlutoniumFastDLJoin(
        game: Game,
        mode: PlayMode,
        address: String,
        serverName: String,
        apiModHint: String?
    ) {
        guard let plutoID = game.plutoniumID,
              let validAddr = LivePlayersParser.validatedConnectAddress(address),
              canJoinServer(for: game) else { return }

        plutoniumFastDLOpID &+= 1
        let opID = plutoniumFastDLOpID
        let initialProgress = PlutoniumFastDLProgress(
            phase: .probing,
            serverName: serverName,
            address: validAddr,
            fsGame: apiModHint ?? "",
            totalManifestFiles: 0,
            verifiedFiles: 0,
            skippedFiles: 0,
            totalDownloadFiles: 0,
            completedDownloadFiles: 0,
            downloadedBytes: 0,
            expectedTotalBytes: 0,
            bytesPerSecond: 0,
            currentFile: "",
            message: "Querying server mod list…"
        )
        plutoniumFastDL = PlutoniumFastDLSession(
            id: opID,
            game: game,
            mode: mode,
            address: validAddr,
            serverName: serverName,
            apiModHint: apiModHint,
            resolvedServerName: nil,
            progress: initialProgress,
            errorMessage: nil,
            canFallbackLaunch: true,
            isCancelling: false
        )
        showToast("Checking \(serverName)…")

        // Show the sheet automatically if probing or downloading takes longer than 350 ms,
        // keeping fast vanilla or already-cached joins frictionless.
        let revealTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.plutoniumFastDL?.id == opID else { return }
            self.showPlutoniumFastDLSheet = true
        }

        let storageGameRoot = Paths.home
            .appendingPathComponent("prefix/drive_c/users/crossover/AppData/Local/Plutonium/storage", isDirectory: true)
            .appendingPathComponent(plutoID, isDirectory: true)
        let serverIP = String(validAddr.split(separator: ":", maxSplits: 1).first ?? "")

        plutoniumFastDLTask = Task { @MainActor [weak self] in
            defer { revealTask.cancel() }
            guard let self else { return }

            let probe = await PlutoniumOOBClient.probeServer(address: validAddr, apiModHint: apiModHint)
            guard !Task.isCancelled, self.plutoniumFastDL?.id == opID else { return }

            if let host = probe.hostname, !host.isEmpty {
                self.plutoniumFastDL?.resolvedServerName = host
            }

            // Refine MP vs Zombies automatically for manual direct-IP joins when the server answered getinfo/getstatus.
            var launchMode = mode
            if serverName == validAddr, let zmHint = probe.isZombiesHint, game != .iw5 {
                let targetId = zmHint ? "zombies" : "mp"
                if let resolvedMode = game.modes.first(where: { $0.id == targetId }) {
                    launchMode = resolvedMode
                }
            }
            let displayName = probe.hostname ?? serverName

            switch probe.status {
            case .vanilla:
                self.finishFastDLAndLaunch(opID: opID, game: game, mode: launchMode, address: validAddr, fsGame: nil, toast: "Joining \(displayName)…")
                return

            case .probeUnavailable:
                self.finishFastDLAndLaunch(opID: opID, game: game, mode: launchMode, address: validAddr, fsGame: nil, toast: "Joining \(displayName) via Plutonium…")
                return

            case .manifestRejected(let reason):
                revealTask.cancel()
                self.plutoniumFastDL?.errorMessage = reason
                self.plutoniumFastDL?.canFallbackLaunch = true
                self.showPlutoniumFastDLSheet = true
                return

            case .modded:
                guard let manifest = probe.manifest else {
                    self.finishFastDLAndLaunch(opID: opID, game: game, mode: launchMode, address: validAddr, fsGame: nil, toast: "Joining \(displayName)…")
                    return
                }
                let downloader = PlutoniumFastDLDownloader(serverIP: serverIP, storageGameRoot: storageGameRoot)
                self.plutoniumFastDLDownloader = downloader
                do {
                    let result = try await downloader.sync(
                        manifest: manifest,
                        serverName: displayName,
                        address: validAddr
                    ) { [weak self] prog in
                        Task { @MainActor [weak self] in
                            guard let self, self.plutoniumFastDL?.id == opID else { return }
                            self.plutoniumFastDL?.progress = prog
                            if prog.phase == .downloading {
                                self.showPlutoniumFastDLSheet = true
                            }
                        }
                    }
                    guard !Task.isCancelled, self.plutoniumFastDL?.id == opID else { return }
                    self.plutoniumFastDLDownloader = nil
                    let launchFsGame = manifest.launchableFsGame
                    let toastMsg: String
                    if result.downloadedCount == 0 && result.skippedCount > 0 {
                        toastMsg = "Mod verified (\(result.skippedCount) files) · Instant Join"
                    } else if result.downloadedCount > 0 {
                        toastMsg = "Downloaded \(result.downloadedCount) mod file\(result.downloadedCount == 1 ? "" : "s") · Instant Join"
                    } else {
                        toastMsg = "Joining \(displayName)…"
                    }
                    self.finishFastDLAndLaunch(
                        opID: opID,
                        game: game,
                        mode: launchMode,
                        address: validAddr,
                        fsGame: launchFsGame,
                        toast: toastMsg
                    )
                } catch PlutoniumFastDLError.cancelled {
                    self.plutoniumFastDLDownloader = nil
                    if self.plutoniumFastDL?.id == opID {
                        self.plutoniumFastDL = nil
                        self.showPlutoniumFastDLSheet = false
                    }
                } catch {
                    revealTask.cancel()
                    self.plutoniumFastDLDownloader = nil
                    guard self.plutoniumFastDL?.id == opID else { return }
                    self.plutoniumFastDL?.errorMessage = error.localizedDescription
                    self.plutoniumFastDL?.canFallbackLaunch = true
                    self.showPlutoniumFastDLSheet = true
                }
            }
        }
    }

    private func finishFastDLAndLaunch(
        opID: UInt64,
        game: Game,
        mode: PlayMode,
        address: String,
        fsGame: String?,
        toast: String
    ) {
        guard plutoniumFastDL?.id == opID else { return }
        plutoniumFastDLTask = nil
        plutoniumFastDLDownloader = nil
        plutoniumFastDL = nil
        showPlutoniumFastDLSheet = false
        showToast(toast)
        var env: [String: String] = ["SIL_CONNECT_SERVER": address]
        if let fsGame, !fsGame.isEmpty {
            env["SIL_FS_GAME"] = fsGame
        }
        play(game, mode: mode, envOverrides: env)
    }

    func cancelPlutoniumFastDL() {
        guard plutoniumFastDL != nil else { return }
        plutoniumFastDL?.isCancelling = true
        plutoniumFastDLTask?.cancel()
        plutoniumFastDLTask = nil
        plutoniumFastDLDownloader?.cancel()
        plutoniumFastDLDownloader = nil
        plutoniumFastDL = nil
        showPlutoniumFastDLSheet = false
        showToast("FastDL download cancelled")
    }

    func dismissPlutoniumFastDL() {
        plutoniumFastDLTask?.cancel()
        plutoniumFastDLTask = nil
        plutoniumFastDLDownloader?.cancel()
        plutoniumFastDLDownloader = nil
        plutoniumFastDL = nil
        showPlutoniumFastDLSheet = false
    }

    func retryPlutoniumFastDL() {
        guard let session = plutoniumFastDL else { return }
        let (game, mode, addr, name, hint) = (session.game, session.mode, session.address, session.displayServerName, session.apiModHint)
        dismissPlutoniumFastDL()
        if game.usesPlutonium {
            startPlutoniumFastDLJoin(game: game, mode: mode, address: addr, serverName: name, apiModHint: hint)
        } else if let engine = communityFastDLEngine(for: game) {
            startCommunityFastDLJoin(game: game, engine: engine, mode: mode, address: addr, serverName: name, apiModHint: hint)
        }
    }

    func fallbackLaunchPlutoniumFastDL() {
        guard let session = plutoniumFastDL else { return }
        let (game, mode, addr, name) = (session.game, session.mode, session.address, session.displayServerName)
        dismissPlutoniumFastDL()
        showToast("Joining \(name) via \(game.client)…")
        play(game, mode: mode, envOverrides: ["SIL_CONNECT_SERVER": addr])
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
        refreshMW2Enhanced()
        Task.detached {
            let x87 = await Self.latestX87()
            await MainActor.run { self.x87Latest = x87 }
        }
    }

    nonisolated static func cachedMW2EnhancedVersion() -> String? {
        let base = Paths.home.appendingPathComponent("mods/mw2enhanced")
        for name in ["version-x64.txt", "version-x86.txt"] {
            let url = base.appendingPathComponent(name)
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                let ver = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !ver.isEmpty { return ver }
            }
        }
        return nil
    }

    /// Quietly checks github.com/stxlvn/mw2_enhanced when Siliconium opens (or
    /// when the player selects MW2 Enhanced) and keeps the cached verified copy
    /// up to date in the background without blocking app startup.
    func refreshMW2Enhanced(force: Bool = false) {
        if mw2EnhancedVersion == nil {
            mw2EnhancedVersion = Self.cachedMW2EnhancedVersion()
        }
        if checkingMW2Enhanced {
            if force { pendingForceMW2Enhanced = true }
            return
        }
        guard running == nil else { return }
        if !force && isDirectLaunchSession { return }
        let script = Paths.kit.appendingPathComponent("tools/mw2enhanced.sh")
        guard FileManager.default.fileExists(atPath: script.path) else { return }
        checkingMW2Enhanced = true
        let baseEnv = Paths.processEnvironment()
        Task.detached(priority: .utility) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script.path, "update", "auto"]
            var env = baseEnv
            if force { env["SIL_M2E_FORCE"] = "1" }
            p.environment = env
            let out = ProcessOutput.capture(p).trimmingCharacters(in: .whitespacesAndNewlines)
            if !out.isEmpty {
                let logDir = Paths.home.appendingPathComponent("logs")
                try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
                let logFile = logDir.appendingPathComponent("mw2-enhanced-update.log")
                let stamp = ISO8601DateFormatter().string(from: Date())
                let entry = "[\(stamp)] \(out)\n"
                if let data = entry.data(using: .utf8) {
                    if let h = try? FileHandle(forWritingTo: logFile) {
                        _ = try? h.seekToEnd()
                        try? h.write(contentsOf: data)
                        try? h.close()
                    } else {
                        try? data.write(to: logFile, options: .atomic)
                    }
                }
            }
            let updatedVer = Self.cachedMW2EnhancedVersion()
            await MainActor.run {
                self.mw2EnhancedVersion = updatedVer
                self.checkingMW2Enhanced = false
                if self.pendingForceMW2Enhanced {
                    self.pendingForceMW2Enhanced = false
                    self.refreshMW2Enhanced(force: true)
                }
            }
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
        panel.hidesOnDeactivate = false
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

    private func mainWindow() -> NSWindow? {
        NSApp.windows.first { !($0 is NSPanel) && $0.canBecomeMain && $0.styleMask.contains(.titled) }
            ?? NSApp.windows.first { !($0 is NSPanel) && $0.frame.height >= 200 }
            ?? NSApp.windows.first { !($0 is NSPanel) }
    }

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
        panel.hidesOnDeactivate = false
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
                if shouldQuit, self.cod3Session != nil {
                    // The session's termination handler closes the shortcut
                    // after cleanup without showing the launcher in between.
                    self.dismissDirectLaunchHUD()
                    self.stop()
                    return
                }
                self.directLaunchAutoClose = false
                self.isDirectLaunchSession = false
                self.dismissDirectLaunchHUD()
                // During disc discovery there is no session to stop. In
                // particular, never send a PS2 cancellation to Wine.
                self.directLaunchTask?.cancel()
                if self.running != nil || self.progress != nil { self.stop() }
                if shouldQuit {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
                } else {
                    self.showMainWindow()
                }
            }
        ))
        if let screen = NSScreen.screens.first ?? NSScreen.main {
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
        directLaunchTask = Task { @MainActor [weak self] in
            await self?.runExternalCommand(command)
        }
    }

    private func runExternalCommand(_ command: LaunchCommand) async {
        let isCOD3: Bool
        switch command {
        case .openTab(let game):
            goTo = game
            promoteDirectLaunchToFullWindow()
            return
        case .play(let target): isCOD3 = target.source == .own && target.gameId == "cod3"
        case .playShorthand(let game, _, _, _, _, _, _): isCOD3 = game == "cod3"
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

        if isCOD3 {
            snapshotTask?.cancel()
            discoverCOD3 = true
        }
        let discover = discoverCOD3
        // Ensure complete folder validation is ready before checking launch readiness.
        let currentSettings = settings
        let computed = await Task.detached(priority: .userInitiated) {
            StatusSnapshot.computeFull(settings: currentSettings, discoverCOD3: discover)
        }.value
        guard !Task.isCancelled else { return }
        self.snapshot = computed

        // If Siliconium was just updated and the kit needs refreshing, update engine files first.
        if !isCOD3, engineInstalled, let kit = kitVersion, engineInfo["kit"] != kit {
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

        case "coldwar":
            if await lookup("coldwar").entry?.state == "installed" {
                return LaunchTarget(source: .steam, gameId: "coldwar", modeId: "play", stayOpen: stayOpen)
            }
            if let own = OwnGameTitle.catalog.first(where: { $0.id == "coldwar" }), ownFolder(for: own) != nil {
                return LaunchTarget(source: .own, gameId: "coldwar", modeId: "play", stayOpen: stayOpen)
            }
            return LaunchTarget(source: .steam, gameId: "coldwar", modeId: "play", stayOpen: stayOpen)

        case "t9mod":
            return LaunchTarget(source: .client, gameId: "t9mod", modeId: "play", stayOpen: stayOpen)

        case "bo6":
            let status = await Task.detached(priority: .userInitiated) {
                Self.parseBO6StatusOutput(Self.capture("bo6.sh", ["status"]))
            }.value
            bo6Status = status
            if let own = OwnGameTitle.catalog.first(where: { $0.id == "bo6" }), ownFolder(for: own) != nil {
                return LaunchTarget(source: .own, gameId: "bo6", modeId: "play", fixOverride: fixOverride, stayOpen: stayOpen)
            }
            return LaunchTarget(source: .client, gameId: "t10mod", modeId: "play", stayOpen: stayOpen)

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
                let ownMode: String
                if own.id == "mwiii" {
                    switch m {
                    case "mp", "multiplayer", "zm", "zombies", "coop", "co-op", "specops", "dmz": ownMode = "mp"
                    case "sp", "campaign": ownMode = "sp"
                    default: ownMode = "play"
                    }
                } else {
                    ownMode = own.additionalModes.first(where: { $0.id == m })?.id ?? own.mode.id
                }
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
            if title.id == "mw19" {
                if !iw8RuntimeReady(warzone: false, steamMW19: true) {
                    let msg = iw8Runtime(warzone: false, steamMW19: true) == .needsMacOS27
                        ? "Call of Duty: Modern Warfare requires macOS 27 or later."
                        : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Modern Warfare Settings first."
                    failDirectLaunch(msg, goTo: .steam)
                    return
                }
                // Never bypass the Steam MW2019 ban warning on Dock/shortcut launches.
                promoteDirectLaunchToFullWindow()
                goTo = .steam
                pendingMW19SteamLaunch = PendingMW19SteamLaunch(title: title, mode: mode, fixOverride: target.fixOverride)
                return
            }
            if title.id == "coldwar" {
                if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 || !snapshot.coldWarCrossArchKit {
                    let msg = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
                        ? "Call of Duty: Black Ops Cold War requires macOS 27 or later."
                        : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Black Ops Cold War Settings first."
                    failDirectLaunch(msg, goTo: .steam)
                    return
                }
                // Never bypass the Steam Cold War ban warning on Dock/shortcut launches.
                promoteDirectLaunchToFullWindow()
                goTo = .steam
                pendingMW19SteamLaunch = PendingMW19SteamLaunch(title: title, mode: mode, fixOverride: target.fixOverride)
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
            if title.id == "cod3" {
                playOwn(title)
                return
            }
            guard ["mw19", "coldwar", "bo6", "mw4"].contains(title.id) || IWDX12Preferences.titleIds.contains(title.id) || engineInstalled else {
                failDirectLaunch("Install the Siliconium engine first before launching \(title.title).", goTo: .ownFiles)
                return
            }
            guard let folder = ownFolder(for: title) else {
                failDirectLaunch("Choose your \(title.title) folder under Offline → Your Own Game Files first.", goTo: .ownFiles)
                return
            }
            if title.id == "mw19" && !iw8RuntimeReady(warzone: false) {
                let msg = iw8Runtime(warzone: false) == .needsMacOS27
                    ? "Call of Duty: Modern Warfare requires macOS 27 or later."
                    : "Modern Warfare requires Apple GPTK 4 with CrossArchitecture."
                failDirectLaunch(msg, goTo: .ownFiles)
                return
            }
            if IWDX12Preferences.titleIds.contains(title.id) && !iwDX12RuntimeReady(for: title.id) {
                let msg = iwDX12Runtime(for: title.id) == .needsMacOS27
                    ? "\(title.title) requires macOS 27 or later."
                    : "\(title.title) requires Apple GPTK 4 with CrossArchitecture."
                failDirectLaunch(msg, goTo: .ownFiles)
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
            if title.id == "mwiii" {
                if target.modeId == "play" {
                    playOwn(title, mode: SteamTitle.Mode(id: "play", title: "Play", exe: title.mode.exe), modOverride: target.fixOverride)
                } else if let part = ([title.mode] + title.additionalModes).first(where: { $0.id == target.modeId }) {
                    guard ownHasMode(title, modeId: part.id, in: folder) else {
                        failDirectLaunch("\(part.title) (\(part.exe)) was not found in your \(title.title) folder.", goTo: .ownFiles)
                        return
                    }
                    playOwn(title, mode: part, modOverride: target.fixOverride)
                } else {
                    playOwn(title, mode: SteamTitle.Mode(id: "play", title: "Play", exe: title.mode.exe), modOverride: target.fixOverride)
                }
            } else if let part = title.additionalModes.first(where: { $0.id == target.modeId }) {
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
            if game == .t9mod {
                guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && snapshot.coldWarCrossArchKit else {
                    let msg = ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27
                        ? "Call of Duty: Black Ops Cold War requires macOS 27 or later."
                        : "Import Apple Game Porting Toolkit 4 (with CrossArchitecture) in Black Ops Cold War Settings first."
                    failDirectLaunch(msg, goTo: .t9mod)
                    return
                }
                guard let folder = t9ModFolder else {
                    failDirectLaunch("Black Ops: Cold War is not configured yet. Download it in Steam Library or choose a folder in Your Own Game Files / T9-Mod.", goTo: .t9mod)
                    return
                }
                if t9ModUsesSteam(folder), let steamColdWar = SteamTitle.catalog.first(where: { $0.id == "coldwar" }) {
                    // Never bypass the Steam Cold War ban warning on Dock/shortcut launches.
                    promoteDirectLaunchToFullWindow()
                    goTo = .t9mod
                    pendingMW19SteamLaunch = PendingMW19SteamLaunch(title: steamColdWar, mode: steamColdWar.modes[0], fixOverride: nil, withT9: true)
                    return
                }
                playT9Mod()
                return
            }
            if game == .t10mod {
                bo6Status = await Task.detached(priority: .userInitiated) {
                    Self.parseBO6StatusOutput(Self.capture("bo6.sh", ["status"]))
                }.value
                guard snapshot.ownFolders["bo6"] != nil else {
                    failDirectLaunch("Black Ops 6 is not configured yet. Choose a supported Black Ops 6 folder (1.00.0–1.22.0) in T10-Mod or Your Own Game Files.", goTo: .t10mod)
                    return
                }
                playBO6T10(source: "own")
                return
            }
            if game == .kronos {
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
            guard isReady(game) else {
                let message: String
                if game == .iw8mod && folderUsable(for: .iw8mod) {
                    message = iw8Runtime(warzone: true) == .needsMacOS27
                        ? "Modern Warfare (2019) (IW8-Mod) requires macOS 27 or later."
                        : "Modern Warfare (2019) (IW8-Mod) requires Apple GPTK 4 with CrossArchitecture. Import the full .dmg in IW8-Mod Settings."
                } else if game == .iw8x {
                    if !iw8xRuntimeReady {
                        message = iw8xRuntime() == .needsMacOS27
                            ? "Modern Warfare (2019) (IW8x) requires macOS 27 or later."
                            : "Modern Warfare (2019) (IW8x) requires Apple GPTK 4 with CrossArchitecture. Import the full .dmg in IW8x Settings."
                    } else {
                        message = "IW8x is not installed yet. Select and install IW8x.msi on the IW8x tab first."
                    }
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
            if game.usesCBLauncher && target.modeId == "launcher" {
                openCBLauncher(for: game)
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

    private nonisolated static func iw8xShaderCacheMB() -> Int {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, buf.count)
        guard len > 0 else { return 0 }
        let root = URL(fileURLWithPath: String(cString: buf))
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return 0 }
        var maxBytes: UInt64 = 0
        for dir in entries where dir.lastPathComponent.hasPrefix("io.siliconium.iw8x.crossarch.") {
            var dirBytes: UInt64 = 0
            if let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
                for case let file as URL in en {
                    if let sz = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, sz > 0 {
                        dirBytes &+= UInt64(sz)
                    }
                }
            }
            if dirBytes > maxBytes { maxBytes = dirBytes }
        }
        return Int(maxBytes / (1024 * 1024))
    }

    private func iw8xGameLogURL() -> URL? {
        let fm = FileManager.default
        let candidates: [String] = [
            iw8xDetectedGamePath,
            settings["IW8X_DIR"] ?? "",
            Paths.home.appendingPathComponent("prefix-iw8x-crossarch/drive_c/Games/production-client").path,
        ].filter { !$0.isEmpty }
        for dir in candidates {
            let log = URL(fileURLWithPath: dir).appendingPathComponent("IW8x.log")
            if fm.fileExists(atPath: log.path) { return log }
        }
        return nil
    }

    private func startIW8xGameBootHUD(launch process: Process) {
        iw8xGameBootTask?.cancel()
        iw8xGameBootTask = Task { @MainActor [weak self] in
            defer {
                if !Task.isCancelled {
                    self?.iw8xGameBootTask = nil
                }
            }
            var activeGamePID: Int32? = nil
            var gameStartTime: Date = Date()
            var bootFinishedForPID: Int32? = nil
            var hudShown = false
            var initialCacheMB = 0

            while !Task.isCancelled, let self, process.isRunning {
                let gpid = await Task.detached(priority: .utility) {
                    GameWindowTarget.iw8xRunningGamePID()
                }.value

                if let gpid {
                    if activeGamePID != gpid {
                        activeGamePID = gpid
                        gameStartTime = Date()
                        bootFinishedForPID = nil
                        initialCacheMB = await Task.detached(priority: .utility) { Self.iw8xShaderCacheMB() }.value
                    }
                    if bootFinishedForPID == gpid {
                        try? await Task.sleep(for: .seconds(2))
                        continue
                    }

                    let elapsed = max(0, Int(Date().timeIntervalSince(gameStartTime)))
                    let mins = elapsed / 60
                    let secs = elapsed % 60
                    let timerStr = String(format: "%d:%02d", mins, secs)
                    let logURL = self.iw8xGameLogURL()
                    let startCutoff = gameStartTime.addingTimeInterval(-10)
                    let (phase, reachedMenu, cacheMB) = await Task.detached(priority: .utility) { () -> (String, Bool, Int) in
                        var logText = ""
                        if let logURL,
                           let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
                           let mtime = attrs[.modificationDate] as? Date,
                           mtime >= startCutoff,
                           let raw = try? String(contentsOf: logURL, encoding: .utf8) {
                            logText = raw
                        }
                        if logText.contains("group=MainMenu") || logText.contains("group=MPMainMenu") || logText.contains("group=BRMainMenu") {
                            return ("ready", true, 0)
                        }
                        let mb = Self.iw8xShaderCacheMB()
                        if logText.contains("group=boot fence=frontend state=loaded") {
                            return ("shaders", false, mb)
                        }
                        if logText.contains("[IW8x::DLSS]") || logText.contains("[IW8x::Relay]") {
                            return ("assets", false, mb)
                        }
                        return ("jit", false, mb)
                    }.value

                    if reachedMenu || elapsed >= 420 {
                        bootFinishedForPID = gpid
                        if hudShown {
                            self.dismissDirectLaunchHUD()
                            hudShown = false
                        }
                        self.refreshIW8xStatus()
                        continue
                    }

                    let statusText: String
                    switch phase {
                    case "shaders":
                        if cacheMB > initialCacheMB + 4 || cacheMB < 180 {
                            statusText = cacheMB > 0
                                ? "Compiling Metal shaders (\(cacheMB) MB · \(timerStr)) · Please wait, not frozen"
                                : "Compiling Metal shaders (\(timerStr)) · Please wait, not frozen"
                        } else {
                            statusText = "Loading main menu… (\(timerStr))"
                        }
                    case "assets":
                        statusText = "Loading game assets… (\(timerStr)) · Usually 2-4 min"
                    default:
                        statusText = "Starting IW8x engine… (\(timerStr)) · Usually 2-4 min"
                    }

                    if !hudShown {
                        let colors = Game.iw8x.colors
                        self.showDirectLaunchHUD(
                            title: "IW8x",
                            subtitle: "Modern Warfare (2019)",
                            badge: "IW8x",
                            colors: colors,
                            status: statusText
                        )
                        hudShown = true
                    } else {
                        self.directLaunchHUDModel?.status = statusText
                    }
                } else {
                    if activeGamePID != nil {
                        activeGamePID = nil
                        bootFinishedForPID = nil
                        if hudShown {
                            self.dismissDirectLaunchHUD()
                            hudShown = false
                        }
                        self.refreshIW8xStatus()
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            if hudShown, let self {
                self.dismissDirectLaunchHUD()
            }
        }
    }

    private func showMainWindow() {
        dismissSetupNote()
        NSApp.unhide(nil)
        let restoreSelection = preLaunchSidebarSelection
        if let win = mainWindow() {
            win.makeKeyAndOrderFront(nil)
            DispatchQueue.main.async {
                win.makeFirstResponder(nil)
            }
        } else {
            openMainWindowAction?()
        }
        NSApp.activate(ignoringOtherApps: true)
        if let restoreSelection {
            if currentSidebarSelection != restoreSelection {
                goTo = restoreSelection
            }
            preLaunchRestoreGen &+= 1
            let gen = preLaunchRestoreGen
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.preLaunchRestoreGen == gen else { return }
                if let expected = self.preLaunchSidebarSelection, self.currentSidebarSelection != expected {
                    self.goTo = expected
                }
                if self.running == nil {
                    self.preLaunchSidebarSelection = nil
                }
            }
        }
    }

    /// SDL can publish a fullscreen window before AppKit registers the app.
    /// On the first fullscreen Space transition, AppKit can transiently
    /// activate the game and then send focus to Finder. Hand off activation
    /// immediately so Space/Return never land on Siliconium's Stop button,
    /// then retry briefly if Finder transiently steals focus.
    private func activateCOD3(_ process: Process, executable: String, launchOwner: NSRunningApplication?) async {
        let start = ProcessInfo.processInfo.systemUptime
        var nextAttempt = 0.0
        for _ in 0..<30 {
            guard !Task.isCancelled, cod3Session === process, process.isRunning else { return }
            let pid = process.processIdentifier
            if let game = NSRunningApplication(processIdentifier: pid),
               !game.isTerminated,
               let url = Self.resolvedProcessExecutableURL(pid: pid, app: game) {
                if !game.isActive {
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    if elapsed >= nextAttempt,
                       url.lastPathComponent == executable,
                       COD3Files.isPrivateRuntime(url),
                       let front = NSWorkspace.shared.frontmostApplication {
                        let launcher = NSRunningApplication.current
                        // Never leave keyboard focus on Siliconium itself (even if the user already pressed Space/Enter).
                        let userSwitched = front != launcher && [CGEventType.keyDown, .leftMouseDown, .rightMouseDown].contains {
                            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) < elapsed
                        }
                        if userSwitched || game.isHidden ||
                            (front != launcher && front != launchOwner && front.bundleIdentifier != "com.apple.finder") {
                            return
                        }
                        if front == launcher {
                            NSApp.yieldActivation(to: game)
                            game.activate(from: launcher, options: [.activateAllWindows])
                            NSApp.hide(nil)
                        } else {
                            game.activate(options: [.activateAllWindows])
                        }
                        nextAttempt = elapsed + 0.45
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func watchForGameWindow(_ target: GameWindowTarget, launch process: Process) {
        gameWindowTask?.cancel()
        let existingConsoles = target.plutoniumMode == nil ? [] : GameWindowTarget.visibleConsoleWindows()
        let launchOwner = target.isCOD3 ? NSWorkspace.shared.frontmostApplication : nil
        gameWindowTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.gameWindowTask = nil } }
            let started = ContinuousClock.now
            let deadline = started + .seconds(180)
            let preCalderaFamily = target.isIW8 ? self?.snapshot.iw8BuildInfo.family : nil
            let preCalderaRuntime = (preCalderaFamily == .v144 || preCalderaFamily == .v138)
                ? self?.iw8Runtime(warzone: true) : nil
            var lastElapsedStep: String?
            var iw8xWindowFirstSeen: ContinuousClock.Instant? = nil
            while !Task.isCancelled && self != nil {
                guard process.isRunning || (target.startsOutsideScript && process.terminationStatus == 0) else { return }
                let detectedPID: Int32?
                if target.isIW8x {
                    switch target.iw8xVisibleWindowState() {
                    case .ready(let pid):
                        detectedPID = pid
                    case .launcherPending(let pid):
                        if iw8xWindowFirstSeen == nil {
                            iw8xWindowFirstSeen = .now
                        }
                        if let firstSeen = iw8xWindowFirstSeen,
                           firstSeen.duration(to: .now) >= GameWindowTarget.iw8xReadyTimeout {
                            detectedPID = pid
                        } else {
                            detectedPID = nil
                        }
                    case .none:
                        detectedPID = nil
                    }
                } else {
                    detectedPID = await target.visiblePID(excludingConsoles: existingConsoles, launchPID: process.processIdentifier)
                }
                if let pid = detectedPID, !Task.isCancelled,
                   process.isRunning || (target.startsOutsideScript && process.terminationStatus == 0) {
                    // First-launch compilation may take minutes. Report play
                    // only when this session owns a visible game window.
                    if target.isCOD3 {
                        guard self?.cod3Session === process else { return }
                        self?.cod3Progress = nil
                        self?.beginDiscordActivity(forID: "cod3")
                    }
                    self?.cbLauncherFocusTask?.cancel()
                    self?.cbLauncherFocusTask = nil
                    CrashMonitor.shared.watch(pid, target: target)
                    self?.progress = nil
                    self?.dismissDirectLaunchHUD()
                    self?.mainWindow()?.makeFirstResponder(nil)
                    self?.mainWindow()?.orderOut(nil)
                    if target.isCOD3 {
                        await self?.activateCOD3(process, executable: target.executable, launchOwner: launchOwner)
                        return
                    }
                    if target.acceptsRaisedWindows, let game = NSRunningApplication(processIdentifier: pid) {
                        NSApp.yieldActivation(to: game)
                        game.activate(from: NSRunningApplication.current, options: [])
                    }
                    if target.isIW8x {
                        self?.startIW8xGameBootHUD(launch: process)
                    } else {
                        NSApp.hide(nil)
                    }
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
                if target.isIW8x, !Task.isCancelled, process.isRunning, let self,
                   let current = self.progress,
                   current == "Opening IW8x launcher…" || current.hasPrefix("Launching IW8x") || current == lastElapsedStep {
                    let step: String
                    if let firstSeen = iw8xWindowFirstSeen {
                        let pendingElapsed = Int(firstSeen.duration(to: .now).components.seconds)
                        step = pendingElapsed >= 5 ? "Finishing IW8x startup…" : "Starting IW8x interface…"
                    } else {
                        let elapsed = Int(started.duration(to: .now).components.seconds)
                        if elapsed >= 10 {
                            step = "Finishing IW8x startup…"
                        } else if elapsed >= 4 {
                            step = "Starting IW8x interface…"
                        } else {
                            step = "Opening IW8x launcher…"
                        }
                    }
                    if step != lastElapsedStep {
                        self.progress = step
                        self.directLaunchHUDModel?.status = step
                        lastElapsedStep = step
                    }
                }
                let pollMs = (target.isCOD3 || iw8xWindowFirstSeen != nil) ? 100 : 350
                try? await Task.sleep(for: .milliseconds(pollMs))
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
        if gameWindow != nil, !isDirectLaunchSession, let current = currentSidebarSelection {
            preLaunchSidebarSelection = current
            preLaunchRestoreGen &+= 1
        }
        // Synchronously confirm Input Monitoring before spawning a game when a
        // Bluetooth controller is connected so the game never launches into a
        // dead controller state (including Direct Launch / .app shortcuts).
        if gameWindow != nil || (script == "launch.sh" && args.last == "online") {
            if !confirmBluetoothAccessBeforeLaunch() {
                runningColdWar = false
                runningMW19 = false
                runningBO6 = false
                runningBO7 = false
                runningMW4 = false
                runningIWDX12 = nil
                runningSteamTitleId = nil
                runningSteamModeId = nil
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
            var lastCOD3Progress: COD3Files.PipelineProgress? = nil
            for l in batch {
                if gameWindow?.isCOD3 == true, let parsed = COD3Files.PipelineProgress.parse(l) {
                    lastCOD3Progress = parsed
                }
                if l.hasPrefix("==> ") { lastStep = String(l.dropFirst(4)) }
                if l.hasPrefix("ERROR: ") { lastErr = String(l.dropFirst(7)) }
            }
            self.logStore.append(contentsOf: batch)
            if !isFinalDrain, let cod3Prog = lastCOD3Progress, p?.isRunning == true,
               self.cod3Session === p {
                if self.cod3Progress != cod3Prog { self.cod3Progress = cod3Prog }
                if self.progress != nil {
                    let summary = cod3Prog.summaryLine
                    if self.progress != summary { self.progress = summary }
                    if self.directLaunchHUDModel?.status != summary { self.directLaunchHUDModel?.status = summary }
                }
            }
            // A delayed line from a finished command must not restart the
            // spinner or update the next command's panel.
            // MW4 can open its window before Wine emits a Metal log line.
            // Once the window watcher dismisses the HUD, leave it closed.
            if !isFinalDrain, let step = lastStep, title != nil, p?.isRunning == true,
               (gameWindow?.isMW4CrossArch != true && gameWindow?.isBO6CrossArch != true &&
                gameWindow?.isCOD3 != true) || self.progress != nil {
                if self.progress != step { self.progress = step }
                if self.setupNoteModel?.step != step { self.setupNoteModel?.step = step }
                if self.directLaunchHUDModel?.status != step { self.directLaunchHUDModel?.status = step }
            }
            if let err = lastErr, self.userStoppedTask !== p { self.error = err }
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
                    self?.iw8xGameBootTask?.cancel()
                    self?.iw8xGameBootTask = nil
                    self?.dismissDirectLaunchHUD()
                    self?.cbLauncherFocusTask?.cancel()
                    self?.cbLauncherFocusTask = nil
                }
                if self?.bo2Session === process { self?.bo2Session = nil }
                if self?.cod3Session === process {
                    self?.cod3Session = nil
                    self?.cod3Progress = nil
                    // The setup script returns 130 on cancellation. After
                    // exec the child can also report SIGTERM directly.
                    if ![0, 130, SIGTERM].contains(process.terminationStatus), self?.error == nil {
                        self?.error = "Call of Duty 3 stopped unexpectedly. Choose Show Logs for details."
                    }
                }
                let wasUserStopped = (self?.userStoppedTask === process)
                if wasUserStopped { self?.userStoppedTask = nil }
                if title != nil && !waitingForExternalGame && !wasUserStopped { self?.progress = nil }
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
                if !(wasUserStopped && self?.running != nil) {
                    done?()
                }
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
            if gameWindow?.isCOD3 == true { cod3Session = p }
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
                runningMW19 = false
                runningBO6 = false
                runningBO7 = false
                runningMW4 = false
                runningIWDX12 = nil
                runningSteamTitleId = nil
                runningSteamModeId = nil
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

/// Optional universal IW-Pad controller overrides persisted in `settings.conf`
/// and forwarded to `iw-pad.exe` across CoD1, UO, CoD2, WaW, MW2, and MW3.
/// Any field left at `"auto"` is omitted from both `settings.conf` and launch
/// environment so in-game/archived dvars are never overwritten.
struct IWPadPreferences: Equatable {
    static let titleIds: Set<String> = ["cod1", "uo", "cod2", "waw", "mw2", "mw3"]

    static let buttonLayoutPresets: [(tag: String, label: String)] = [
        ("default", "Default"),
        ("tactical", "Tactical"),
        ("lefty", "Lefty"),
        ("flipped", "Flipped (L1/R1)"),
        ("tactical_flipped", "Tactical Flipped"),
        ("bumper_jumper", "Bumper Jumper Tactical"),
    ]

    static let stickLayoutPresets: [(tag: String, label: String)] = [
        ("default", "Default"),
        ("southpaw", "Southpaw"),
        ("legacy", "Legacy"),
        ("legacy_southpaw", "Legacy Southpaw"),
    ]

    static let sensitivityPresets: [(tag: String, label: String)] = [
        ("0.6", "1 (Low)"),
        ("1.0", "2"),
        ("1.4", "3"),
        ("1.8", "4"),
        ("2.0", "5 (Medium)"),
        ("2.2", "6"),
        ("2.6", "7"),
        ("3.0", "8 (High)"),
        ("3.5", "9"),
        ("4.0", "10 (Insane)"),
    ]

    static let deadzonePresets: [(tag: String, label: String)] = [
        ("0.10", "10%"),
        ("0.15", "15%"),
        ("0.20", "20%"),
        ("0.25", "25%"),
        ("0.30", "30%"),
    ]

    var buttonLayout = "auto"
    var stickLayout = "auto"
    var sensitivity = "auto"
    var deadzone = "auto"
    var invert = "auto"
    var rumble = "auto"

    init() {}

    init(_ values: [String: String]) {
        buttonLayout = Self.parseButtonLayout(values["IWPAD_BUTTON_LAYOUT"])
        stickLayout = Self.parseStickLayout(values["IWPAD_STICK_LAYOUT"])
        sensitivity = Self.parseFloat(values["IWPAD_SENSITIVITY"], min: 0.1, max: 5.0,
                                      presets: Self.sensitivityPresets.map(\.tag))
        deadzone = Self.parseFloat(values["IWPAD_DEADZONE"], min: 0.0, max: 0.9,
                                   presets: Self.deadzonePresets.map(\.tag))
        invert = Self.parseToggle(values["IWPAD_INVERT"])
        rumble = Self.parseToggle(values["IWPAD_RUMBLE"])
    }

    func save(to values: inout [String: String]) {
        values["IWPAD_BUTTON_LAYOUT"] = buttonLayout == "auto" ? nil : buttonLayout
        values["IWPAD_STICK_LAYOUT"] = stickLayout == "auto" ? nil : stickLayout
        values["IWPAD_SENSITIVITY"] = sensitivity == "auto" ? nil : sensitivity
        values["IWPAD_DEADZONE"] = deadzone == "auto" ? nil : deadzone
        values["IWPAD_INVERT"] = invert == "auto" ? nil : invert
        values["IWPAD_RUMBLE"] = rumble == "auto" ? nil : rumble
    }

    var launchEnvironment: [String: String] {
        var out: [String: String] = [:]
        if buttonLayout != "auto" { out["IWPAD_BUTTON_LAYOUT"] = buttonLayout }
        if stickLayout != "auto" { out["IWPAD_STICK_LAYOUT"] = stickLayout }
        if sensitivity != "auto" { out["IWPAD_SENSITIVITY"] = sensitivity }
        if deadzone != "auto" { out["IWPAD_DEADZONE"] = deadzone }
        if invert != "auto" { out["IWPAD_INVERT"] = invert }
        if rumble != "auto" { out["IWPAD_RUMBLE"] = rumble }
        return out
    }

    private static func parseButtonLayout(_ raw: String?) -> String {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else {
            return "auto"
        }
        switch v {
        case "0", "default": return "default"
        case "1", "tactical": return "tactical"
        case "2", "lefty": return "lefty"
        case "3", "flipped": return "flipped"
        case "4", "tactical_flipped": return "tactical_flipped"
        case "5", "bumper_jumper": return "bumper_jumper"
        default: return "auto"
        }
    }

    private static func parseStickLayout(_ raw: String?) -> String {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else {
            return "auto"
        }
        switch v {
        case "0", "default": return "default"
        case "1", "southpaw": return "southpaw"
        case "2", "legacy": return "legacy"
        case "3", "legacy_southpaw": return "legacy_southpaw"
        default: return "auto"
        }
    }

    private static func parseFloat(_ raw: String?, min: Double, max: Double, presets: [String]) -> String {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty,
              s.lowercased() != "auto", let d = Double(s), d.isFinite, d >= min, d <= max else {
            return "auto"
        }
        for preset in presets {
            if let pd = Double(preset), abs(pd - d) < 1e-4 {
                return preset
            }
        }
        return s
    }

    private static func parseToggle(_ raw: String?) -> String {
        guard let v = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !v.isEmpty else {
            return "auto"
        }
        switch v {
        case "0", "false", "off": return "0"
        case "1", "true", "on": return "1"
        default: return "auto"
        }
    }
}
