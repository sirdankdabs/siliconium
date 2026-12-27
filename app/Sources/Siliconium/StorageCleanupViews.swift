import AppKit
import SwiftUI

// MARK: - Storage & Shader Cleanup Data Models

struct StorageCleanupPolicy: Codable, Equatable, Sendable {
    var autoCleanUninstall: Bool = true
    var autoMaintenance: Bool = false
    var shaderCapGB: Int = 8
    var staleDays: Int = 30
    var lastAutoRun: Int = 0

    enum CodingKeys: String, CodingKey {
        case autoCleanUninstall = "auto_clean_uninstall"
        case autoMaintenance = "auto_maintenance"
        case shaderCapGB = "shader_cap_gb"
        case staleDays = "stale_days"
        case lastAutoRun = "last_auto_run"
    }

    static let validShaderCapsGB = [0, 4, 8, 16]
    static let validStaleDays = [0, 14, 30, 60, 90]

    init(
        autoCleanUninstall: Bool = true,
        autoMaintenance: Bool = false,
        shaderCapGB: Int = 8,
        staleDays: Int = 30,
        lastAutoRun: Int = 0
    ) {
        self.autoCleanUninstall = autoCleanUninstall
        self.autoMaintenance = autoMaintenance
        self.shaderCapGB = Self.validShaderCapsGB.contains(shaderCapGB) ? shaderCapGB : 8
        self.staleDays = Self.validStaleDays.contains(staleDays) ? staleDays : 30
        self.lastAutoRun = max(0, lastAutoRun)
    }

    init(from settings: Settings) {
        let uninstall = settings["STORAGE_AUTO_CLEAN_UNINSTALL"] != "0"
        let maint = settings["STORAGE_AUTO_MAINTENANCE"] == "1"
        let cap = Int(settings["STORAGE_SHADER_CAP_GB"] ?? "") ?? 8
        let days = Int(settings["STORAGE_STALE_DAYS"] ?? "") ?? 30
        let last = Int(settings["STORAGE_LAST_AUTO_RUN"] ?? "") ?? 0
        self.init(
            autoCleanUninstall: uninstall,
            autoMaintenance: maint,
            shaderCapGB: cap,
            staleDays: days,
            lastAutoRun: last
        )
    }

    func apply(to settings: inout Settings) {
        settings["STORAGE_AUTO_CLEAN_UNINSTALL"] = autoCleanUninstall ? "1" : "0"
        settings["STORAGE_AUTO_MAINTENANCE"] = autoMaintenance ? "1" : "0"
        settings["STORAGE_SHADER_CAP_GB"] = String(shaderCapGB)
        settings["STORAGE_STALE_DAYS"] = String(staleDays)
    }
}

struct StoragePathsSnapshot: Codable, Equatable, Sendable {
    let silHome: String
    let darwinCacheDir: String
    let darwinTempDir: String
    let darwinSandboxed: Bool

    enum CodingKeys: String, CodingKey {
        case silHome = "sil_home"
        case darwinCacheDir = "darwin_cache_dir"
        case darwinTempDir = "darwin_temp_dir"
        case darwinSandboxed = "darwin_sandboxed"
    }
}

struct StorageSummarySnapshot: Codable, Equatable, Sendable {
    let totalBytes: Int64
    let formattedTotal: String
    let reclaimableBytes: Int64
    let formattedReclaimable: String
    let activeShadersBytes: Int64
    let allShadersBytes: Int64
    let formattedAllShaders: String
    let orphansBytes: Int64
    let formattedOrphans: String
    let enginesBytes: Int64
    let formattedEngines: String
    let prefixesBytes: Int64
    let formattedPrefixes: String
    let logsTempBytes: Int64
    let buildCacheBytes: Int64
    let sharedProtectedBytes: Int64
    let autoMaintenanceReclaimableBytes: Int64
    let formattedAutoMaintenance: String
    let diskFreeBytes: Int64
    let formattedDiskFree: String
    let diskTotalBytes: Int64

    enum CodingKeys: String, CodingKey {
        case totalBytes = "total_bytes"
        case formattedTotal = "formatted_total"
        case reclaimableBytes = "reclaimable_bytes"
        case formattedReclaimable = "formatted_reclaimable"
        case activeShadersBytes = "active_shaders_bytes"
        case allShadersBytes = "all_shaders_bytes"
        case formattedAllShaders = "formatted_all_shaders"
        case orphansBytes = "orphans_bytes"
        case formattedOrphans = "formatted_orphans"
        case enginesBytes = "engines_bytes"
        case formattedEngines = "formatted_engines"
        case prefixesBytes = "prefixes_bytes"
        case formattedPrefixes = "formatted_prefixes"
        case logsTempBytes = "logs_temp_bytes"
        case buildCacheBytes = "build_cache_bytes"
        case sharedProtectedBytes = "shared_protected_bytes"
        case autoMaintenanceReclaimableBytes = "auto_maintenance_reclaimable_bytes"
        case formattedAutoMaintenance = "formatted_auto_maintenance"
        case diskFreeBytes = "disk_free_bytes"
        case formattedDiskFree = "formatted_disk_free"
        case diskTotalBytes = "disk_total_bytes"
    }
}

struct StorageCategorySnapshot: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let bytes: Int64
    let formattedSize: String
    let fileCount: Int
    let entryCount: Int
    let reclaimable: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, bytes, reclaimable
        case formattedSize = "formatted_size"
        case fileCount = "file_count"
        case entryCount = "entry_count"
    }

    var tintColor: Color {
        switch id {
        case "shaders": return Color(red: 0.25, green: 0.68, blue: 0.98)
        case "orphans": return Color(red: 0.98, green: 0.62, blue: 0.16)
        case "engines": return Color(red: 0.20, green: 0.82, blue: 0.88)
        case "prefixes": return Color(red: 0.62, green: 0.45, blue: 0.96)
        case "build_cache": return Color(red: 0.90, green: 0.76, blue: 0.28)
        case "logs": return Color(red: 0.34, green: 0.80, blue: 0.48)
        default: return Color.white.opacity(0.32)
        }
    }
}

struct StoragePartMetrics: Codable, Equatable, Sendable {
    let bytes: Int64
    let formattedSize: String
    let fileCount: Int
    let entryCount: Int
    let oldestAgeDays: Double
    let newestAgeDays: Double

    enum CodingKeys: String, CodingKey {
        case bytes
        case formattedSize = "formatted_size"
        case fileCount = "file_count"
        case entryCount = "entry_count"
        case oldestAgeDays = "oldest_age_days"
        case newestAgeDays = "newest_age_days"
    }
}

struct StorageGameParts: Codable, Equatable, Sendable {
    let shaders: StoragePartMetrics
    let engine: StoragePartMetrics
    let prefix: StoragePartMetrics
    let logs: StoragePartMetrics
    let buildCache: StoragePartMetrics

    enum CodingKeys: String, CodingKey {
        case shaders, engine, prefix, logs
        case buildCache = "build_cache"
    }
}

struct StorageItemSnapshot: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let path: String
    let name: String
    let category: String
    let part: String
    let location: String
    let bytes: Int64
    let formattedSize: String
    let fileCount: Int
    let lastModified: Int
    let ageDays: Double
    let gameId: String?
    let shaderEngine: String?
    let isShader: Bool
    let isOrphan: Bool
    let isStaleOs: Bool
    let isStaleVariant: Bool
    let isStaleAge: Bool
    let isOrphanedGame: Bool
    let isTemp: Bool
    let reclaimable: Bool
    let protected: Bool
    let reason: String

    enum CodingKeys: String, CodingKey {
        case id, path, name, category, part, location, bytes, reason, protected, reclaimable
        case formattedSize = "formatted_size"
        case fileCount = "file_count"
        case lastModified = "last_modified"
        case ageDays = "age_days"
        case gameId = "game_id"
        case shaderEngine = "shader_engine"
        case isShader = "is_shader"
        case isOrphan = "is_orphan"
        case isStaleOs = "is_stale_os"
        case isStaleVariant = "is_stale_variant"
        case isStaleAge = "is_stale_age"
        case isOrphanedGame = "is_orphaned_game"
        case isTemp = "is_temp"
    }
}

struct StorageGameSnapshot: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    let configured: Bool
    let installPath: String?
    let totalBytes: Int64
    let formattedTotal: String
    let shadersBytes: Int64
    let formattedShaders: String
    let orphanShadersBytes: Int64
    let engineBytes: Int64
    let formattedEngine: String
    let prefixBytes: Int64
    let formattedPrefix: String
    let logsBytes: Int64
    let buildCacheBytes: Int64
    let lastModified: Int
    let ageDays: Double
    let parts: StorageGameParts
    let items: [StorageItemSnapshot]

    enum CodingKeys: String, CodingKey {
        case id, title, configured, parts, items
        case installPath = "install_path"
        case totalBytes = "total_bytes"
        case formattedTotal = "formatted_total"
        case shadersBytes = "shaders_bytes"
        case formattedShaders = "formatted_shaders"
        case orphanShadersBytes = "orphan_shaders_bytes"
        case engineBytes = "engine_bytes"
        case formattedEngine = "formatted_engine"
        case prefixBytes = "prefix_bytes"
        case formattedPrefix = "formatted_prefix"
        case logsBytes = "logs_bytes"
        case buildCacheBytes = "build_cache_bytes"
        case lastModified = "last_modified"
        case ageDays = "age_days"
    }
}

struct StorageScanReport: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let scannedAt: Int
    let osBuild: String
    let paths: StoragePathsSnapshot
    let activeGames: [String]
    let canClean: Bool
    let policy: StorageCleanupPolicy
    let summary: StorageSummarySnapshot
    let categories: [StorageCategorySnapshot]
    let games: [StorageGameSnapshot]
    let sharedShaderItems: [StorageItemSnapshot]
    let orphanItems: [StorageItemSnapshot]
    let items: [StorageItemSnapshot]

    enum CodingKeys: String, CodingKey {
        case paths, policy, summary, categories, games, items
        case schemaVersion = "schema_version"
        case scannedAt = "scanned_at"
        case osBuild = "os_build"
        case activeGames = "active_games"
        case canClean = "can_clean"
        case sharedShaderItems = "shared_shader_items"
        case orphanItems = "orphan_items"
    }

    var protectedItems: [StorageItemSnapshot] {
        items.filter { $0.protected }
    }
}

struct StorageCleanErrorEntry: Codable, Equatable, Sendable {
    let path: String
    let error: String
}

struct StorageCleanResult: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let action: String
    let scope: String
    let game: String?
    let dryRun: Bool?
    let skipped: Bool?
    let blocked: Bool?
    let reason: String?
    let error: String?
    let reclaimableBytes: Int64?
    let formattedReclaimable: String?
    let freedBytes: Int64?
    let formattedFreed: String?
    let itemCount: Int?
    let fileCount: Int?
    let removedCount: Int?
    let configCleared: Bool?
    let wouldForgetConfig: Bool?
    let wouldTrashGameFiles: String?
    let sharedGameFilesTitles: [String]?
    let gameFilesTrashedTo: String?
    let summaryMessage: String?
    let targets: [StorageItemSnapshot]?
    let errors: [StorageCleanErrorEntry]?

    enum CodingKeys: String, CodingKey {
        case action, scope, game, skipped, blocked, reason, error, targets, errors
        case schemaVersion = "schema_version"
        case dryRun = "dry_run"
        case reclaimableBytes = "reclaimable_bytes"
        case formattedReclaimable = "formatted_reclaimable"
        case freedBytes = "freed_bytes"
        case formattedFreed = "formatted_freed"
        case itemCount = "item_count"
        case fileCount = "file_count"
        case removedCount = "removed_count"
        case configCleared = "config_cleared"
        case wouldForgetConfig = "would_forget_config"
        case wouldTrashGameFiles = "would_trash_game_files"
        case sharedGameFilesTitles = "shared_game_files_titles"
        case gameFilesTrashedTo = "game_files_trashed_to"
        case summaryMessage = "summary_message"
    }
}

struct StorageGamePartSelection: Equatable {
    var shaders = true
    var engine = false
    var prefix = false
    var buildCache = false
    var logs = false
    var config = false

    var partNames: [String] {
        var out: [String] = []
        if shaders { out.append("shaders") }
        if engine { out.append("engine") }
        if prefix { out.append("prefix") }
        if buildCache { out.append("build-cache") }
        if logs { out.append("logs") }
        if config { out.append("config") }
        return out
    }

    var isEmpty: Bool { partNames.isEmpty }

    func estimatedBytes(for game: StorageGameSnapshot) -> Int64 {
        var total: Int64 = 0
        if shaders { total += game.shadersBytes }
        if engine { total += game.engineBytes }
        if prefix { total += game.prefixBytes }
        if buildCache { total += game.buildCacheBytes }
        if logs { total += game.logsBytes }
        return total
    }
}

enum StorageCleanupError: LocalizedError, Equatable {
    case missingScript
    case executionFailed(String)
    case decodeFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingScript:
            return "Storage cleanup helper script is missing from the bundled kit."
        case .executionFailed(let msg):
            return msg
        case .decodeFailed(let msg):
            return "Could not parse storage scan output (\(msg))."
        }
    }
}

// MARK: - Formatting & Backend Runner

enum StorageCleanupService {
    /// Canonical game IDs aligned with `kit/tools/storage-cleanup.py` and `kit/uninstall.sh`.
    static func canonicalGameID(for raw: String) -> String {
        switch raw.lowercased() {
        case "iw4", "iw4x": return "mw2"
        case "iw5": return "mw3"
        case "iw6", "iw6x": return "ghosts"
        case "s1x": return "aw"
        case "cod4x": return "cod4"
        case "iw7mod": return "iw"
        case "horizonmw", "hmw": return "mwr"
        case "boiii": return "bo3"
        case "bo2c", "bo2s": return "bo2"
        case "t9mod": return "coldwar"
        case "t10mod": return "bo6"
        case "kronos": return "bo7"
        case "iw8", "warzone": return "iw8mod"
        default: return raw.lowercased()
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        var val = Double(max(0, bytes))
        let units = ["B", "KB", "MB", "GB", "TB"]
        for unit in units {
            if val < 1024.0 || unit == "TB" {
                if unit == "B" { return "\(Int(val)) B" }
                if val >= 100 { return String(format: "%.0f %@", val, unit) }
                if val >= 10 { return String(format: "%.1f %@", val, unit) }
                return String(format: "%.2f %@", val, unit)
            }
            val /= 1024.0
        }
        return "\(bytes) B"
    }

    static func formatAgeDays(_ days: Double) -> String {
        if days < 1.0 / 24.0 { return "Just now" }
        if days < 1.0 {
            let hours = max(1, Int(days * 24.0))
            return "\(hours)h ago"
        }
        let whole = Int(days.rounded())
        if whole == 1 { return "1 day ago" }
        return "\(whole) days ago"
    }

    private nonisolated static func runRaw(_ args: [String]) -> (status: Int32, stdout: String, stderr: String) {
        let scriptURL = Paths.kit.appendingPathComponent("storage-cleanup.sh")
        guard FileManager.default.fileExists(atPath: scriptURL.path) else {
            return (127, "", "Missing kit/storage-cleanup.sh")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [scriptURL.path] + args
        p.environment = Paths.processEnvironment()
        p.qualityOfService = .userInitiated

        let outPipe = Pipe()
        let errPipe = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = outPipe
        p.standardError = errPipe

        do {
            try p.run()
        } catch {
            return (1, "", error.localizedDescription)
        }

        // Drain stdout and stderr concurrently to avoid pipe deadlocks on large JSON reports.
        let group = DispatchGroup()
        var outData = Data()
        var errData = Data()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.wait()
        p.waitUntilExit()

        return (
            p.terminationStatus,
            String(decoding: outData, as: UTF8.self),
            String(decoding: errData, as: UTF8.self)
        )
    }

    static func scan(staleDays: Int? = nil) async -> Result<StorageScanReport, StorageCleanupError> {
        await Task.detached(priority: .userInitiated) {
            var args = ["--scan", "--json"]
            if let staleDays {
                args += ["--stale-days", String(staleDays)]
            }
            let (status, stdout, stderr) = runRaw(args)
            if status == 127 { return .failure(.missingScript) }
            guard let data = stdout.data(using: .utf8), !data.isEmpty else {
                let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(.executionFailed(msg.isEmpty ? "Storage scan returned no output." : msg))
            }
            do {
                let decoded = try JSONDecoder().decode(StorageScanReport.self, from: data)
                return .success(decoded)
            } catch {
                return .failure(.decodeFailed(error.localizedDescription))
            }
        }.value
    }

    static func runClean(
        scope: String,
        gameId: String? = nil,
        parts: [String] = [],
        dryRun: Bool,
        auto: Bool = false,
        force: Bool = false,
        trash: Bool = false,
        includeGameFiles: Bool = false,
        confirmGameFilesId: String? = nil,
        confirmGameFilesPath: String? = nil
    ) async -> Result<StorageCleanResult, StorageCleanupError> {
        await Task.detached(priority: .userInitiated) {
            var args = ["--clean", "--scope", auto ? "auto" : scope, "--json"]
            if let gameId, !gameId.isEmpty {
                args += ["--game", canonicalGameID(for: gameId)]
            }
            if !parts.isEmpty {
                args += ["--parts", parts.joined(separator: ",")]
            }
            if dryRun { args.append("--dry-run") }
            if auto { args.append("--auto") }
            if force { args.append("--force") }
            if trash { args.append("--trash") }
            if includeGameFiles {
                args.append("--include-game-files")
                if let confirmGameFilesId, !confirmGameFilesId.isEmpty {
                    args += ["--confirm-game-files", canonicalGameID(for: confirmGameFilesId)]
                }
                if let confirmGameFilesPath, !confirmGameFilesPath.isEmpty {
                    args += ["--confirm-game-files-path", confirmGameFilesPath]
                }
            }

            let (status, stdout, stderr) = runRaw(args)
            if status == 127 { return .failure(.missingScript) }
            if let data = stdout.data(using: .utf8), !data.isEmpty,
               let decoded = try? JSONDecoder().decode(StorageCleanResult.self, from: data) {
                if let err = decoded.error, !err.isEmpty {
                    return .failure(.executionFailed(err))
                }
                if let errs = decoded.errors, !errs.isEmpty {
                    let detail = errs.prefix(3).map { "\($0.path): \($0.error)" }.joined(separator: "; ")
                    let more = errs.count > 3 ? " (and \(errs.count - 3) more)" : ""
                    let prefix = (decoded.removedCount ?? 0) > 0
                        ? "Cleanup partially failed (\(decoded.summaryMessage ?? "")): "
                        : "Cleanup failed: "
                    return .failure(.executionFailed("\(prefix)\(detail)\(more)"))
                }
                if status != 0 {
                    let msg = decoded.summaryMessage ?? stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return .failure(.executionFailed(msg.isEmpty ? "Cleanup failed (exit \(status))." : msg))
                }
                return .success(decoded)
            }
            let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(.executionFailed(msg.isEmpty ? "Cleanup failed (exit \(status))." : msg))
        }.value
    }

    /// Returns true if any game, setup task, or Steam/DepotDownloader transfer is active.
    @MainActor
    static func hasActiveGameOrDownload(in state: AppState) -> Bool {
        state.running != nil
            || state.progress != nil
            || state.runningBO6
            || state.runningBO7
            || state.runningColdWar
            || state.runningMW4
            || state.runningIWDX12 != nil
            || state.bo7Download != nil
            || state.mw3DownloadActive
            || state.hasActiveSteamDownload
    }

    /// Safe startup auto-maintenance hook for `RootView.onAppear` / `AppState`.
    /// Runs asynchronously at `.utility` QoS only when enabled in settings and
    /// when no game, download, or setup task is active. Shows a concise toast only when
    /// space was actually reclaimed.
    @MainActor
    static func runStartupAutoMaintenanceIfEnabled(state: AppState) {
        guard !hasActiveGameOrDownload(in: state), !state.isDirectLaunchSession else { return }
        let policy = StorageCleanupPolicy(from: state.settings)
        guard policy.autoMaintenance else { return }

        Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2.5))
            let stillIdle = await MainActor.run {
                !hasActiveGameOrDownload(in: state) && !state.isDirectLaunchSession
            }
            guard stillIdle else { return }

            let result = await runClean(scope: "auto", dryRun: false, auto: true, force: false)
            guard case .success(let clean) = result else { return }
            await MainActor.run {
                if let reloaded = try? Settings.load() {
                    state.settings = reloaded
                }
                let freed = clean.freedBytes ?? 0
                if clean.skipped != true, freed > 0 {
                    let formatted = clean.formattedFreed ?? formatBytes(freed)
                    state.logStore.append("— Auto-cleaned \(formatted) of stale shader caches")
                    state.showToast("Auto-cleaned \(formatted) of stale shader caches")
                }
            }
        }
    }
}

// MARK: - Compact Integration Hooks for Settings & Sidebar Footer

/// Compact Settings section for per-game Settings sheets (`SettingsView` / `SteamTitleSettingsView`).
/// Displays one-click "Clean Shaders Only" plus a "Manage Storage & Shaders…" button opening
/// `StorageCleanupSheet` focused on the current game.
struct StorageCleanupSettingsSection: View {
    @EnvironmentObject var state: AppState
    let gameID: String
    let gameTitle: String
    var onOpenManager: ((String) -> Void)? = nil

    @State private var shaderSummary: String? = nil
    @State private var busy = false
    @State private var showManagerSheet = false

    private var canonicalID: String { StorageCleanupService.canonicalGameID(for: gameID) }

    var body: some View {
        Section("Storage & Shaders") {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(shaderSummary ?? "Inspect or clear compiled shader caches for \(gameTitle).")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button(busy ? "Cleaning…" : "Clean Shaders") {
                    cleanGameShadersOnly()
                }
                .fixedSize()
                .disabled(busy || StorageCleanupService.hasActiveGameOrDownload(in: state))
                Button("Manage…") {
                    if let onOpenManager {
                        onOpenManager(canonicalID)
                    } else {
                        showManagerSheet = true
                    }
                }
                .fixedSize()
            }
        }
        .task(id: canonicalID) {
            await refreshGameSummary()
        }
        .sheet(isPresented: $showManagerSheet) {
            StorageCleanupSheet(initialGameID: canonicalID) {
                showManagerSheet = false
            }
            .environmentObject(state)
        }
    }

    private func refreshGameSummary() async {
        let res = await StorageCleanupService.scan()
        guard case .success(let report) = res else { return }
        if let game = report.games.first(where: { $0.id == canonicalID }) {
            var segments: [String] = []
            if game.shadersBytes > 0 {
                let extra = game.orphanShadersBytes > 0
                    ? " (\(StorageCleanupService.formatBytes(game.orphanShadersBytes)) stale)"
                    : ""
                segments.append("Shaders: \(game.formattedShaders)\(extra)")
            }
            if game.engineBytes > 0 {
                segments.append("Engine: \(game.formattedEngine)")
            }
            if game.prefixBytes > 0 {
                segments.append("Prefix: \(game.formattedPrefix)")
            }
            if segments.isEmpty {
                shaderSummary = "No compiled shader cache found for \(gameTitle) (Total: \(game.formattedTotal))."
            } else {
                shaderSummary = segments.joined(separator: " · ") + " · Total: \(game.formattedTotal)"
            }
        } else {
            shaderSummary = "No cached shaders or runtime files found for \(gameTitle)."
        }
    }

    private func cleanGameShadersOnly() {
        guard !busy, !StorageCleanupService.hasActiveGameOrDownload(in: state) else { return }
        busy = true
        Task {
            let res = await StorageCleanupService.runClean(
                scope: "shaders",
                gameId: canonicalID,
                dryRun: false
            )
            await MainActor.run {
                busy = false
                switch res {
                case .success(let out):
                    let freed = out.freedBytes ?? 0
                    if freed > 0 {
                        state.showToast("Cleared \(gameTitle) shaders (\(out.formattedFreed ?? StorageCleanupService.formatBytes(freed)))")
                    } else {
                        state.showToast("No shader caches to clear for \(gameTitle)")
                    }
                case .failure(let err):
                    state.error = err.localizedDescription
                }
            }
            await refreshGameSummary()
        }
    }
}

/// Compact link button for `EngineFooter` / sidebar or menus.
struct StorageCleanupFooterButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Storage & Shaders…", systemImage: "internaldrive")
        }
        .font(.system(size: 10))
        .buttonStyle(.link)
        .help("Inspect and clean macOS Metal/DXMT shader caches, per-game runtime engines, orphaned runtimes, and logs")
    }
}

// MARK: - Main Storage & Shader Manager Sheet

private struct PendingCleanupConfirmation: Identifiable {
    let id = UUID()
    let title: String
    let subtitle: String
    let scope: String
    let gameId: String?
    let parts: [String]
    let auto: Bool
    let force: Bool
    let includeGameFiles: Bool
    let preview: StorageCleanResult
    let destructiveWarning: String?
}

struct StorageCleanupSheet: View {
    @EnvironmentObject var state: AppState
    var initialGameID: String? = nil
    var onClose: () -> Void

    @State private var report: StorageScanReport? = nil
    @State private var isScanning = false
    @State private var isCleaning = false
    @State private var statusBanner: String? = nil
    @State private var statusIsError = false
    @State private var expandedGameIDs: Set<String> = []
    @State private var inspectedGameDetails: Set<String> = []
    @State private var gameSelections: [String: StorageGamePartSelection] = [:]
    @State private var showProtectedItems = false
    @State private var showSharedShaders = false

    // Policy draft synced to settings.conf
    @State private var policy = StorageCleanupPolicy()
    @State private var didLoadInitialPolicy = false

    // Preview & confirmation state
    @State private var pendingConfirm: PendingCleanupConfirmation? = nil
    @State private var gameFilesConfirmText = ""

    private var appActivityBusy: Bool {
        StorageCleanupService.hasActiveGameOrDownload(in: state)
    }

    private var busy: Bool {
        isScanning || isCleaning || appActivityBusy
    }

    private var cleanDisabled: Bool {
        busy || (report?.canClean == false)
    }

    private var activeAppTaskNames: [String] {
        var names: [String] = []
        if state.runningBO6 { names.append("Black Ops 6") }
        if state.runningBO7 { names.append("Black Ops 7") }
        if state.runningColdWar { names.append("Black Ops: Cold War") }
        if state.runningMW4 { names.append("Modern Warfare 4") }
        if let iw = state.runningIWDX12 { names.append(iw.uppercased()) }
        if state.bo7Download != nil { names.append("Black Ops 7 download") }
        if state.mw3DownloadActive { names.append("MW3 download") }
        if names.isEmpty, let g = state.running { names.append(g.title) }
        if names.isEmpty, state.progress != nil { names.append("Siliconium setup task") }
        return names
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let active = report?.activeGames, !active.isEmpty {
                        activeGamesBanner(active)
                    } else if appActivityBusy {
                        activeGamesBanner(activeAppTaskNames)
                    }

                    if let statusBanner {
                        HStack(spacing: 8) {
                            Image(systemName: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(statusIsError ? .orange : Color(red: 0.30, green: 0.82, blue: 0.48))
                            Text(statusBanner)
                                .font(.system(size: 12, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button {
                                self.statusBanner = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(11)
                        .background(
                            (statusIsError ? Color.orange : Color.green).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder((statusIsError ? Color.orange : Color.green).opacity(0.32), lineWidth: 1)
                        )
                    }

                    if let report {
                        overviewCard(report)
                        quickActionsCard(report)
                        perGameSection(report)
                        autoCleanupPolicyCard(report)
                        protectedSummaryCard(report)
                    } else if isScanning {
                        VStack(spacing: 12) {
                            ProgressView()
                                .controlSize(.regular)
                            Text("Scanning macOS shader caches and Siliconium storage…")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                    } else {
                        ContentUnavailableView(
                            "Storage Scan Unavailable",
                            systemImage: "externaldrive.badge.exclamationmark",
                            description: Text("Click Rescan to inspect macOS shader caches and Siliconium data.")
                        )
                        .padding(.vertical, 40)
                    }
                }
                .padding(20)
            }
            Divider()
            footerBar
        }
        .frame(width: 720, height: 660)
        .onAppear {
            if !didLoadInitialPolicy {
                policy = StorageCleanupPolicy(from: state.settings)
                didLoadInitialPolicy = true
            }
            if let initialGameID, !initialGameID.isEmpty {
                expandedGameIDs.insert(StorageCleanupService.canonicalGameID(for: initialGameID))
            }
            refreshScan()
        }
        .sheet(item: $pendingConfirm) { pending in
            confirmationSheet(for: pending)
        }
    }

    // MARK: Header & Footer

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 20))
                .foregroundStyle(Color(red: 0.28, green: 0.70, blue: 0.98))
            VStack(alignment: .leading, spacing: 2) {
                Text("Storage & Shader Manager")
                    .font(.system(size: 16, weight: .semibold))
                if let report {
                    Text("macOS build \(report.osBuild.isEmpty ? "current" : report.osBuild) · \(report.summary.formattedDiskFree) free on disk")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Inspect and clean macOS Metal/DXMT shader caches, runtime engines, prefixes, and logs")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button {
                refreshScan()
            } label: {
                Label(isScanning ? "Scanning…" : "Rescan", systemImage: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .disabled(isScanning || isCleaning)
            Button(action: onClose) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Storage & Shader Manager")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let cachePath = report?.paths.darwinCacheDir, !cachePath.isEmpty {
                Button("Show Darwin Cache in Finder") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: cachePath)
                }
                .font(.system(size: 11))
                .buttonStyle(.link)
                .help("Open macOS per-user shader cache folder in Finder (read-only view)")
            }
            Spacer()
            if isCleaning {
                ProgressView().controlSize(.small)
                Text("Cleaning…").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Button("Done", action: onClose)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 11)
    }

    // MARK: Active Game Banner

    private func activeGamesBanner(_ names: [String]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "gamecontroller.fill")
                .foregroundStyle(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("Cleanup paused while a game is running")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Active process: \(names.joined(separator: ", ")). Close the game first so shader caches and Wine prefixes are never removed while in use.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(Color.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.32), lineWidth: 1))
    }

    // MARK: Overview & Visual Breakdown Bar

    private func overviewCard(_ report: StorageScanReport) -> some View {
        let nonEmpty = report.categories.filter { $0.bytes > 0 }
        let total = max(Int64(1), report.summary.totalBytes)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Siliconium Disk Usage")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Across macOS per-user shader caches and Siliconium data (unrelated macOS caches are never touched)")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text(report.summary.formattedTotal)
                        .font(.system(size: 18, weight: .bold).monospacedDigit())
                    Text("\(report.summary.formattedReclaimable) reclaimable")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(red: 0.98, green: 0.68, blue: 0.22))
                }
            }

            // Proportional segmented breakdown bar
            GeometryReader { geo in
                HStack(spacing: 2) {
                    if nonEmpty.isEmpty {
                        Capsule().fill(Color.white.opacity(0.12))
                    } else {
                        ForEach(nonEmpty) { cat in
                            let frac = max(0.015, Double(cat.bytes) / Double(total))
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(cat.tintColor)
                                .frame(width: max(6, (geo.size.width - CGFloat(max(0, nonEmpty.count - 1) * 2)) * frac))
                                .help("\(cat.title): \(cat.formattedSize) (\(cat.entryCount) entries)")
                        }
                    }
                }
            }
            .frame(height: 12)
            .clipShape(Capsule())
            .background(Color.white.opacity(0.07), in: Capsule())

            // Category legend grid
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 195), spacing: 8)], alignment: .leading, spacing: 6) {
                ForEach(report.categories) { cat in
                    if cat.entryCount > 0 {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(cat.tintColor)
                                .frame(width: 8, height: 8)
                            Text(cat.title)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(cat.formattedSize)
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
    }

    // MARK: One-Click Smart Cleanup Actions

    private func quickActionsCard(_ report: StorageScanReport) -> some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10),
        ]

        return VStack(alignment: .leading, spacing: 10) {
            Text("Quick Actions")
                .font(.system(size: 13, weight: .semibold))
            LazyVGrid(columns: columns, spacing: 10) {
                quickActionTile(
                    title: "Clean Orphaned & Stale",
                    subtitle: "Superseded OS shaders, lab & uninstalled caches (100% save-safe)",
                    sizeText: report.summary.formattedOrphans,
                    symbol: "sparkles",
                    tint: Color(red: 0.98, green: 0.62, blue: 0.16),
                    disabled: cleanDisabled || report.summary.orphansBytes == 0
                ) {
                    requestPreviewAndConfirm(
                        title: "Clean Orphaned & Stale Caches",
                        subtitle: "Removes superseded OS-build shaders, temporary diagnostic caches, uninstalled-game shaders, and stale temp files. Your saves, prefixes, shared CrossArch base, and active shaders stay intact.",
                        scope: "orphans",
                        gameId: nil,
                        parts: [],
                        destructiveWarning: nil
                    )
                }

                quickActionTile(
                    title: "Clean Shaders Only",
                    subtitle: "Clears all macOS & Siliconium GPU shader caches (rebuilds on launch)",
                    sizeText: report.summary.formattedAllShaders,
                    symbol: "cpu",
                    tint: Color(red: 0.25, green: 0.68, blue: 0.98),
                    disabled: cleanDisabled || report.summary.allShadersBytes == 0
                ) {
                    requestPreviewAndConfirm(
                        title: "Clean All Shader Caches",
                        subtitle: "Removes all Metal, D3DMetal, DXMT, MoltenVK, and mtld3d shader caches created by Siliconium. Games will recompile shaders cleanly on next launch; saves and prefixes stay untouched.",
                        scope: "shaders",
                        gameId: nil,
                        parts: [],
                        destructiveWarning: nil
                    )
                }

                quickActionTile(
                    title: "Clean Runtime Engines",
                    subtitle: "Safe to clean: auto-recreated on next launch, never touches saves or shared base",
                    sizeText: report.summary.formattedEngines,
                    symbol: "gearshape.2",
                    tint: Color(red: 0.20, green: 0.82, blue: 0.88),
                    disabled: cleanDisabled || report.summary.enginesBytes == 0
                ) {
                    requestPreviewAndConfirm(
                        title: "Clean Per-Game Runtime Engines",
                        subtitle: "Removes per-game runtime engines (such as CrossArch/native Wine engine folders). They are automatically recreated on next launch. Your Wine prefixes, save files, and protected shared CrossArch base stay untouched.",
                        scope: "engines",
                        gameId: nil,
                        parts: [],
                        destructiveWarning: nil
                    )
                }

                quickActionTile(
                    title: "Clean Logs & Temp",
                    subtitle: "Clears launcher logs and Wine temp folders (keeps Crash reports)",
                    sizeText: StorageCleanupService.formatBytes(report.summary.logsTempBytes),
                    symbol: "doc.text",
                    tint: Color(red: 0.34, green: 0.80, blue: 0.48),
                    disabled: cleanDisabled || report.summary.logsTempBytes == 0
                ) {
                    requestPreviewAndConfirm(
                        title: "Clean Logs & Temp Files",
                        subtitle: "Removes launcher/runtime logs, Wine temp launcher folders, and finished download sessions. Local Crash-*.txt reports are preserved.",
                        scope: "logs",
                        gameId: nil,
                        parts: [],
                        destructiveWarning: nil
                    )
                }
            }
        }
    }

    private func quickActionTile(
        title: String,
        subtitle: String,
        sizeText: String,
        symbol: String,
        tint: Color,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tint)
                    Spacer()
                    Text(sizeText)
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(disabled ? .secondary : tint)
                }
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(Color.white.opacity(disabled ? 0.03 : 0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(disabled ? 0.10 : 0.30), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.6 : 1.0)
    }

    // MARK: Per-Game Granular Cleanup

    private func perGameSection(_ report: StorageScanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Per-Game Storage & Granular Cleanup")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(report.games.count) title\(report.games.count == 1 ? "" : "s")")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if report.games.isEmpty {
                Text("No per-game shader caches, prefixes, or logs found.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    ForEach(report.games) { game in
                        gameCard(game)
                    }
                }
            }
        }
    }

    private func selectionBinding(for game: StorageGameSnapshot) -> Binding<StorageGamePartSelection> {
        Binding(
            get: {
                gameSelections[game.id] ?? StorageGamePartSelection(
                    shaders: game.shadersBytes > 0,
                    engine: false,
                    prefix: false,
                    buildCache: false,
                    logs: false,
                    config: false
                )
            },
            set: { gameSelections[game.id] = $0 }
        )
    }

    private func gameCard(_ game: StorageGameSnapshot) -> some View {
        let isExpanded = expandedGameIDs.contains(game.id)
        let sel = selectionBinding(for: game)
        let selectedBytes = sel.wrappedValue.estimatedBytes(for: game)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if isExpanded {
                            expandedGameIDs.remove(game.id)
                        } else {
                            expandedGameIDs.insert(game.id)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(game.title)
                                    .font(.system(size: 12, weight: .semibold))
                                if !game.configured {
                                    Text("Uninstalled / Missing folder")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.16), in: Capsule())
                                }
                            }
                            HStack(spacing: 8) {
                                if game.shadersBytes > 0 {
                                    Text("Shaders \(game.formattedShaders)")
                                        .foregroundStyle(Color(red: 0.45, green: 0.78, blue: 1.0))
                                }
                                if game.orphanShadersBytes > 0 {
                                    Text("(\(StorageCleanupService.formatBytes(game.orphanShadersBytes)) stale)")
                                        .foregroundStyle(.orange)
                                }
                                if game.engineBytes > 0 {
                                    Text("Engine \(game.formattedEngine)")
                                        .foregroundStyle(Color(red: 0.28, green: 0.86, blue: 0.90))
                                }
                                if game.prefixBytes > 0 {
                                    Text("Prefix \(game.formattedPrefix)")
                                        .foregroundStyle(Color(red: 0.74, green: 0.62, blue: 1.0))
                                }
                                if game.buildCacheBytes > 0 {
                                    Text("Build cache \(StorageCleanupService.formatBytes(game.buildCacheBytes))")
                                        .foregroundStyle(Color(red: 0.92, green: 0.80, blue: 0.34))
                                }
                                if game.lastModified > 0 {
                                    Text("· \(StorageCleanupService.formatAgeDays(game.ageDays))")
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .font(.system(size: 10).monospacedDigit())
                        }
                        Spacer()
                        Text(game.formattedTotal)
                            .font(.system(size: 12, weight: .bold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if game.shadersBytes > 0 {
                    Button("Shaders Only") {
                        requestPreviewAndConfirm(
                            title: "Clean \(game.title) Shaders",
                            subtitle: "Removes only \(game.title)'s compiled shader caches (\(game.formattedShaders)). Your prefix, saves, and game files stay untouched.",
                            scope: "shaders",
                            gameId: game.id,
                            parts: [],
                            destructiveWarning: nil
                        )
                    }
                    .font(.system(size: 11))
                    .controlSize(.small)
                    .disabled(cleanDisabled)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if isExpanded {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Select parts to clean for \(game.title):")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    HStack(alignment: .top, spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: sel.shaders) {
                                partLabel(
                                    "Shaders & GPU Caches",
                                    size: game.formattedShaders,
                                    detail: game.orphanShadersBytes > 0
                                        ? "\(StorageCleanupService.formatBytes(game.orphanShadersBytes)) stale · safe to clean"
                                        : "\(game.parts.shaders.entryCount) entries · rebuilds on launch"
                                )
                            }
                            .disabled(game.shadersBytes == 0 && game.parts.shaders.entryCount == 0)

                            Toggle(isOn: sel.engine) {
                                partLabel(
                                    "Runtime Engine",
                                    size: game.formattedEngine,
                                    detail: "Safe to clean · auto-recreated on next launch, never touches saves"
                                )
                            }
                            .disabled(game.engineBytes == 0 && game.parts.engine.entryCount == 0)

                            Toggle(isOn: sel.prefix) {
                                partLabel(
                                    game.id == "cod3" ? "PS2 Saves, States & Controls" : "Wine Prefix & Saves",
                                    size: game.formattedPrefix,
                                    detail: game.id == "cod3"
                                        ? "PS2 memory cards (mc0), save states & custom F1 controls"
                                        : "Contains Wine config & local save files (remove only when resetting)"
                                )
                            }
                            .disabled(game.prefixBytes == 0 && game.parts.prefix.entryCount == 0)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: sel.logs) {
                                partLabel(
                                    "Logs & Temp",
                                    size: StorageCleanupService.formatBytes(game.logsBytes),
                                    detail: "\(game.parts.logs.entryCount) entries"
                                )
                            }
                            .disabled(game.logsBytes == 0 && game.parts.logs.entryCount == 0)

                            if game.buildCacheBytes > 0 || game.id == "cod3" {
                                Toggle(isOn: sel.buildCache) {
                                    partLabel(
                                        "Build Cache",
                                        size: StorageCleanupService.formatBytes(game.buildCacheBytes),
                                        detail: "Incremental Ninja & tool cache"
                                    )
                                }
                                .disabled(game.buildCacheBytes == 0)
                            }

                            Toggle(isOn: sel.config) {
                                partLabel(
                                    "Saved Settings",
                                    size: "settings.conf",
                                    detail: "Forget per-game tuning & folder link"
                                )
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.checkbox)

                    HStack(spacing: 10) {
                        Text("Selected to free: \(StorageCleanupService.formatBytes(selectedBytes))")
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(selectedBytes > 0 ? Color(red: 0.98, green: 0.68, blue: 0.22) : .secondary)

                        Spacer()

                        Button("Clean Selected…") {
                            let chosenParts = sel.wrappedValue.partNames
                            let safetyNote = sel.wrappedValue.prefix
                                ? "Your game install folder and protected shared runtimes are NOT touched."
                                : "Your Wine prefix, save files, shared CrossArch base, and game install folder stay completely untouched."
                            requestPreviewAndConfirm(
                                title: "Clean Selected Parts for \(game.title)",
                                subtitle: "Parts: \(chosenParts.joined(separator: ", ")). \(safetyNote)",
                                scope: "game-parts",
                                gameId: game.id,
                                parts: chosenParts,
                                destructiveWarning: sel.wrappedValue.prefix
                                    ? (game.id == "cod3"
                                        ? "Removing COD3 saves & states will delete local PS2 memory cards, save states, and custom control bindings."
                                        : "Removing the Wine prefix may delete local game saves or configs stored inside it.")
                                    : nil
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(cleanDisabled || sel.wrappedValue.isEmpty)

                        Button("Full Reset…", role: .destructive) {
                            requestPreviewAndConfirm(
                                title: "Full Cleanup for \(game.title)",
                                subtitle: "Removes shaders, runtime engine, Wine prefix, build cache, logs, and per-game settings. Your game install folder and shared CrossArch base stay untouched.",
                                scope: "full",
                                gameId: game.id,
                                parts: ["shaders", "engine", "prefix", "logs", "build-cache", "config"],
                                destructiveWarning: "This removes \(game.title)'s isolated Wine prefix (which may contain saves) and settings. Your game files stay safe."
                            )
                        }
                        .controlSize(.small)
                        .disabled(cleanDisabled)

                        if let installPath = game.installPath, !installPath.isEmpty {
                            Button("Remove Game Files…", role: .destructive) {
                                gameFilesConfirmText = ""
                                requestPreviewAndConfirm(
                                    title: "Complete Removal Including Game Files (\(game.title))",
                                    subtitle: "Moves your game install folder (\(installPath)) to Trash AND cleans all \(game.title) shaders, runtime engine, prefix, logs, and settings.",
                                    scope: "full",
                                    gameId: game.id,
                                    parts: ["shaders", "engine", "prefix", "logs", "build-cache", "config", "game-files"],
                                    includeGameFiles: true,
                                    expectedGameFilesPath: installPath,
                                    destructiveWarning: "WARNING: This moves the actual game install folder to macOS Trash. Type \"\(game.id)\" below to confirm."
                                )
                            }
                            .controlSize(.small)
                            .disabled(cleanDisabled)
                            .help("Opt-in only: moves the game install folder to Trash with double confirmation")
                        }
                    }

                    if !game.items.isEmpty {
                        DisclosureGroup(
                            isExpanded: Binding(
                                get: { inspectedGameDetails.contains(game.id) },
                                set: { on in
                                    if on { inspectedGameDetails.insert(game.id) }
                                    else { inspectedGameDetails.remove(game.id) }
                                }
                            )
                        ) {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(game.items.prefix(12)) { item in
                                    HStack(spacing: 8) {
                                        Text(partBadgeTitle(for: item.part))
                                            .font(.system(size: 8.5, weight: .semibold))
                                            .foregroundStyle(partBadgeColor(for: item.part))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(partBadgeColor(for: item.part).opacity(0.15), in: Capsule())
                                        Text(item.name)
                                            .font(.system(size: 10, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        if item.isStaleOs || item.isStaleVariant {
                                            Text(item.isStaleOs ? "Old macOS" : "Superseded")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(.orange)
                                        }
                                        Spacer()
                                        Text(item.formattedSize)
                                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                if game.items.count > 12 {
                                    Text("… and \(game.items.count - 12) more entries")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Text("Inspect \(game.items.count) tracked cache & runtime entries")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
            }
        }
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isExpanded ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.10), lineWidth: 1)
        )
    }

    private func partBadgeTitle(for part: String) -> String {
        switch part {
        case "shaders": return "Shader"
        case "engine": return "Engine"
        case "prefix": return "Prefix"
        case "build_cache": return "Build"
        case "logs": return "Log"
        default: return part.capitalized
        }
    }

    private func partBadgeColor(for part: String) -> Color {
        switch part {
        case "shaders": return Color(red: 0.35, green: 0.74, blue: 1.0)
        case "engine": return Color(red: 0.24, green: 0.84, blue: 0.88)
        case "prefix": return Color(red: 0.70, green: 0.56, blue: 1.0)
        case "build_cache": return Color(red: 0.90, green: 0.76, blue: 0.28)
        case "logs": return Color(red: 0.34, green: 0.80, blue: 0.48)
        default: return .secondary
        }
    }

    private func partLabel(_ title: String, size: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11, weight: .medium))
                Text(size)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Text(detail)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: Smart Auto-Cleanup Policy Card

    private func autoCleanupPolicyCard(_ report: StorageScanReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Smart Auto-Cleanup Policy", systemImage: "wand.and.stars")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if report.summary.autoMaintenanceReclaimableBytes > 0 {
                    Text("Policy would reclaim \(report.summary.formattedAutoMaintenance)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(red: 0.98, green: 0.68, blue: 0.22))
                }
            }

            Toggle("Auto-clean game shaders on uninstall or runtime reset", isOn: $policy.autoCleanUninstall)
                .font(.system(size: 12))
                .onChange(of: policy.autoCleanUninstall) { _, _ in savePolicy() }
            Text("When you uninstall or reset a game, automatically sweep its macOS Metal, D3DMetal, and DXMT shader caches so gigabytes are not left orphaned in /private/var/folders.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.leading, 20)

            Divider().opacity(0.4)

            Toggle("Automatic shader maintenance on app startup", isOn: $policy.autoMaintenance)
                .font(.system(size: 12))
                .onChange(of: policy.autoMaintenance) { _, _ in savePolicy() }
            Text("Runs safely in the background on startup only when no game is running (at most once every 12 hours). Removes orphaned/superseded caches first, then oldest unused shaders to stay within your cap.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(.leading, 20)

            HStack(spacing: 16) {
                HStack(spacing: 8) {
                    Text("Shader cache cap:")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Picker("Shader cache cap", selection: $policy.shaderCapGB) {
                        Text("Off").tag(0)
                        Text("4 GB").tag(4)
                        Text("8 GB").tag(8)
                        Text("16 GB").tag(16)
                    }
                    .labelsHidden()
                    .frame(width: 96)
                    .onChange(of: policy.shaderCapGB) { _, _ in savePolicy() }
                }

                HStack(spacing: 8) {
                    Text("Stale age:")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Picker("Stale age", selection: $policy.staleDays) {
                        Text("Off").tag(0)
                        Text("14 days").tag(14)
                        Text("30 days").tag(30)
                        Text("60 days").tag(60)
                        Text("90 days").tag(90)
                    }
                    .labelsHidden()
                    .frame(width: 104)
                    .onChange(of: policy.staleDays) { _, _ in savePolicy() }
                }

                Spacer()

                Button("Run Maintenance Now…") {
                    let staleDesc = policy.staleDays == 0 ? "no age limit" : "stale > \(policy.staleDays)d"
                    let capDesc = policy.shaderCapGB == 0 ? "no size cap" : "\(policy.shaderCapGB) GB cap"
                    requestPreviewAndConfirm(
                        title: "Run Automatic Shader Maintenance",
                        subtitle: "Applies your current shader policy (orphans + superseded OS caches + \(staleDesc) + \(capDesc)). Active caches and saves stay protected.",
                        scope: "auto",
                        gameId: nil,
                        parts: [],
                        auto: true,
                        force: true,
                        destructiveWarning: nil
                    )
                }
                .controlSize(.small)
                .disabled(cleanDisabled || report.summary.autoMaintenanceReclaimableBytes == 0)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.11), lineWidth: 1))
    }

    // MARK: Protected & Shared Summary

    private func protectedSummaryCard(_ report: StorageScanReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !report.sharedShaderItems.isEmpty {
                DisclosureGroup(isExpanded: $showSharedShaders) {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(report.sharedShaderItems) { item in
                            HStack {
                                Text(item.name).font(.system(size: 10, design: .monospaced))
                                Text("— \(item.reason)").font(.system(size: 10)).foregroundStyle(.tertiary)
                                Spacer()
                                Text(item.formattedSize).font(.system(size: 10, weight: .medium).monospacedDigit())
                            }
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack {
                        Text("Shared Wine / MoltenVK / Steam Shader Pool")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                        Text(StorageCleanupService.formatBytes(report.sharedShaderItems.reduce(0) { $0 + $1.bytes }))
                            .font(.system(size: 11).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            DisclosureGroup(isExpanded: $showProtectedItems) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.protectedItems) { item in
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            Text(item.name)
                                .font(.system(size: 10, design: .monospaced))
                            Text("— \(item.reason)")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                            Spacer()
                            Text(item.formattedSize)
                                .font(.system(size: 10, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack {
                    Label("Protected Shared Runtimes, CrossArch Base & Apple GPTK 4 (never auto-deleted)", systemImage: "lock.shield")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(StorageCleanupService.formatBytes(report.summary.sharedProtectedBytes))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
    }

    // MARK: Dry-Run Preview Confirmation Sheet

    private func confirmationSheet(for pending: PendingCleanupConfirmation) -> some View {
        let reclaimBytes = pending.preview.reclaimableBytes ?? 0
        let reclaimText = pending.preview.formattedReclaimable ?? StorageCleanupService.formatBytes(reclaimBytes)
        let count = pending.preview.itemCount ?? (pending.preview.targets?.count ?? 0)
        let needsDoubleConfirm = pending.includeGameFiles && pending.gameId != nil
        let sharedTitles = pending.includeGameFiles ? (pending.preview.sharedGameFilesTitles ?? []) : []
        let blockedBySharedFolder = !sharedTitles.isEmpty
        let doubleConfirmOK = !needsDoubleConfirm
            || gameFilesConfirmText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == pending.gameId?.lowercased()

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: pending.destructiveWarning != nil ? "exclamationmark.triangle.fill" : "sparkles")
                    .font(.system(size: 22))
                    .foregroundStyle(pending.destructiveWarning != nil ? .orange : Color(red: 0.25, green: 0.68, blue: 0.98))
                VStack(alignment: .leading, spacing: 2) {
                    Text(pending.title)
                        .font(.system(size: 15, weight: .semibold))
                    Text("Exact preview: \(reclaimText) across \(count) item\(count == 1 ? "" : "s")")
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color(red: 0.98, green: 0.68, blue: 0.22))
                }
            }

            if pending.includeGameFiles, let verifiedPath = pending.preview.wouldTrashGameFiles {
                Text("Moves verified game install folder (\(verifiedPath)) to Trash AND cleans all selected runtime caches, prefix, logs, and settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(pending.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if blockedBySharedFolder {
                Text("Shared installation folder: this directory is also configured for \(sharedTitles.joined(separator: ", ")). Unlink the other title first before removing these game files.")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            } else if let warning = pending.destructiveWarning {
                Text(warning)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
            }

            if let targets = pending.preview.targets, !targets.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(targets.prefix(40)) { t in
                            HStack(spacing: 8) {
                                Text(t.name)
                                    .font(.system(size: 10, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer()
                                Text(t.formattedSize)
                                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if targets.count > 40 {
                            Text("… and \(targets.count - 40) more items")
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(10)
                }
                .frame(maxHeight: 170)
                .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            }

            if needsDoubleConfirm, let expected = pending.gameId {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Type \"\(expected)\" to confirm moving your game install folder to Trash:")
                        .font(.system(size: 11, weight: .medium))
                    TextField(expected, text: $gameFilesConfirmText)
                        .textFieldStyle(.roundedBorder)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { pendingConfirm = nil }
                    .keyboardShortcut(.cancelAction)
                Button(pending.includeGameFiles ? "Move to Trash & Clean" : "Clean \(reclaimText)", role: pending.destructiveWarning != nil ? .destructive : nil) {
                    let action = pending
                    pendingConfirm = nil
                    executeConfirmedClean(action)
                }
                .buttonStyle(.borderedProminent)
                .tint(pending.destructiveWarning != nil ? .orange : .accentColor)
                .disabled(blockedBySharedFolder || !doubleConfirmOK || (count == 0 && pending.preview.wouldForgetConfig != true))
            }
        }
        .padding(20)
        .frame(width: 500)
    }

    // MARK: Actions

    private func savePolicy() {
        guard didLoadInitialPolicy else { return }
        guard policy != StorageCleanupPolicy(from: state.settings) else { return }
        policy.apply(to: &state.settings)
        state.settings.save()
        refreshScan()
    }

    private func refreshScan() {
        guard !isScanning else { return }
        isScanning = true
        let staleDays = policy.staleDays
        Task {
            let result = await StorageCleanupService.scan(staleDays: staleDays)
            await MainActor.run {
                isScanning = false
                switch result {
                case .success(let scanned):
                    self.report = scanned
                case .failure(let err):
                    self.statusIsError = true
                    self.statusBanner = err.localizedDescription
                }
            }
        }
    }

    private func requestPreviewAndConfirm(
        title: String,
        subtitle: String,
        scope: String,
        gameId: String?,
        parts: [String],
        auto: Bool = false,
        force: Bool = false,
        includeGameFiles: Bool = false,
        expectedGameFilesPath: String? = nil,
        destructiveWarning: String?
    ) {
        guard !cleanDisabled else { return }
        isCleaning = true
        Task {
            let res = await StorageCleanupService.runClean(
                scope: scope,
                gameId: gameId,
                parts: parts,
                dryRun: true,
                auto: auto,
                force: force,
                includeGameFiles: includeGameFiles,
                confirmGameFilesId: includeGameFiles ? gameId : nil,
                confirmGameFilesPath: includeGameFiles ? expectedGameFilesPath : nil
            )
            await MainActor.run {
                isCleaning = false
                switch res {
                case .success(let preview):
                    self.pendingConfirm = PendingCleanupConfirmation(
                        title: title,
                        subtitle: subtitle,
                        scope: scope,
                        gameId: gameId,
                        parts: parts,
                        auto: auto,
                        force: force,
                        includeGameFiles: includeGameFiles,
                        preview: preview,
                        destructiveWarning: destructiveWarning
                    )
                case .failure(let err):
                    self.statusIsError = true
                    self.statusBanner = err.localizedDescription
                }
            }
        }
    }

    private func executeConfirmedClean(_ action: PendingCleanupConfirmation) {
        guard !StorageCleanupService.hasActiveGameOrDownload(in: state) else {
            self.statusIsError = true
            self.statusBanner = "Cannot clean while a game, setup task, or download is active."
            return
        }
        isCleaning = true
        Task {
            let res = await StorageCleanupService.runClean(
                scope: action.scope,
                gameId: action.gameId,
                parts: action.parts,
                dryRun: false,
                auto: action.auto,
                force: action.force,
                includeGameFiles: action.includeGameFiles,
                confirmGameFilesId: action.includeGameFiles ? action.gameId : nil,
                confirmGameFilesPath: action.includeGameFiles ? action.preview.wouldTrashGameFiles : nil
            )
            await MainActor.run {
                isCleaning = false
                if let reloaded = try? Settings.load() {
                    state.settings = reloaded
                }
                state.refreshStatusSnapshot()
                state.refreshToken += 1
                switch res {
                case .success(let out):
                    let msg = out.summaryMessage ?? "Cleanup complete."
                    self.statusIsError = false
                    self.statusBanner = msg
                    state.logStore.append("— Storage cleanup: \(msg)")
                    state.showToast(msg)
                case .failure(let err):
                    self.statusIsError = true
                    self.statusBanner = err.localizedDescription
                }
            }
            refreshScan()
        }
    }
}
