import AppKit
import Foundation

// MARK: - Plutonium Curated Mod Catalog & Installer Engine

/// Category of a Plutonium mod for filtering and display in the Mod Browser.
enum PlutoniumModCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case overhaul = "Overhaul"
    case zombies = "Zombies"
    case bots = "Bots"
    case qol = "QoL & Fixes"
    case gamemode = "Gamemode"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .overhaul: "sparkles"
        case .zombies: "flame.fill"
        case .bots: "cpu"
        case .qol: "wrench.and.screwdriver.fill"
        case .gamemode: "flag.2.crossed.fill"
        }
    }
}

/// How a downloaded archive should be routed into `Plutonium/storage/<game>/`.
enum PlutoniumModInstallRule: Codable, Equatable, Sendable {
    /// Extract a named subfolder (or auto-locate it anywhere inside the archive) into `storage/<game>/mods/<targetFolderName>`.
    case modSubfolder(sourceMatch: String, targetFolderName: String)
    /// Extract all top-level/nested folders whose name starts with `prefix` into `storage/<game>/mods/<folderName>`.
    case modFoldersWithPrefix(prefix: String)
    /// Package the safe archive root (e.g. loose `scripts/`, `images/`) into `storage/<game>/mods/<targetFolderName>/<targetFolderName>.iwd` + `mod.json` (or copy directly if already containing `.iwd`/`mod.ff`).
    case wrapIntoModFolder(targetFolderName: String, displayName: String)
    /// Extract specific safe file extensions (e.g. `.iwd`) directly into `storage/<game>/` (used by IW5 Bot Warfare).
    case storageRootFiles(extensions: [String])
    /// External community mod distributed outside GitHub (e.g. Discord); user downloads the ZIP and imports it via Siliconium.
    case externalDownload

    private enum CodingKeys: String, CodingKey {
        case type, sourceMatch, targetFolderName, prefix, displayName, extensions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .type)
        switch kind {
        case "modSubfolder":
            self = .modSubfolder(
                sourceMatch: try c.decode(String.self, forKey: .sourceMatch),
                targetFolderName: try c.decode(String.self, forKey: .targetFolderName)
            )
        case "modFoldersWithPrefix":
            self = .modFoldersWithPrefix(prefix: try c.decode(String.self, forKey: .prefix))
        case "wrapIntoModFolder":
            self = .wrapIntoModFolder(
                targetFolderName: try c.decode(String.self, forKey: .targetFolderName),
                displayName: try c.decode(String.self, forKey: .displayName)
            )
        case "storageRootFiles":
            self = .storageRootFiles(extensions: try c.decode([String].self, forKey: .extensions))
        case "externalDownload":
            self = .externalDownload
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "Unknown installRule type '\(kind)'")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .modSubfolder(let sourceMatch, let targetFolderName):
            try c.encode("modSubfolder", forKey: .type)
            try c.encode(sourceMatch, forKey: .sourceMatch)
            try c.encode(targetFolderName, forKey: .targetFolderName)
        case .modFoldersWithPrefix(let prefix):
            try c.encode("modFoldersWithPrefix", forKey: .type)
            try c.encode(prefix, forKey: .prefix)
        case .wrapIntoModFolder(let targetFolderName, let displayName):
            try c.encode("wrapIntoModFolder", forKey: .type)
            try c.encode(targetFolderName, forKey: .targetFolderName)
            try c.encode(displayName, forKey: .displayName)
        case .storageRootFiles(let extensions):
            try c.encode("storageRootFiles", forKey: .type)
            try c.encode(extensions, forKey: .extensions)
        case .externalDownload:
            try c.encode("externalDownload", forKey: .type)
        }
    }
}

struct PlutoniumRemoteCatalogDocument: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var mods: [PlutoniumModEntry]
}

struct PlutoniumModEntry: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let gameID: String              // "t4", "t5", "t6", "iw5"
    let name: String
    let author: String
    let version: String
    let category: PlutoniumModCategory
    let summary: String
    let howToPlay: String
    let sizeText: String
    let featured: Bool
    let downloadURL: String?        // Direct GitHub Release .zip URL (nil for externalDownload)
    let sourceURL: String           // Project homepage / GitHub repo / Discord hub
    let installRule: PlutoniumModInstallRule
    let tags: [String]

    var isExternal: Bool {
        if case .externalDownload = installRule { return true }
        return downloadURL == nil
    }
}

struct InstalledPlutoniumMod: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let gameID: String
    let name: String
    let version: String
    let installedAt: Date
    /// Relative paths under `storage/<gameID>/` owned by this mod (folders or files).
    let ownedRelativePaths: [String]
    let howToPlay: String
    let isLocalImport: Bool
}

struct PlutoniumInstalledModsManifest: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var mods: [InstalledPlutoniumMod] = []
}

struct PlutoniumModInstallProgress: Equatable, Sendable {
    let modID: String
    let modName: String
    let stage: String
    let bytesDownloaded: Int64
    let bytesTotal: Int64
    let bytesPerSecond: Double

    init(
        modID: String,
        modName: String,
        stage: String,
        bytesDownloaded: Int64,
        bytesTotal: Int64,
        bytesPerSecond: Double = 0
    ) {
        self.modID = modID
        self.modName = modName
        self.stage = stage
        self.bytesDownloaded = bytesDownloaded
        self.bytesTotal = bytesTotal
        self.bytesPerSecond = bytesPerSecond
    }

    var fraction: Double? {
        guard bytesTotal > 0 else { return nil }
        return min(1.0, max(0.0, Double(bytesDownloaded) / Double(bytesTotal)))
    }
}

enum PlutoniumModError: LocalizedError {
    case unsupportedGame
    case missingDownloadURL
    case badHTTPStatus(Int)
    case invalidArchive(String)
    case extractionFailed(String)
    case packagingFailed(String)
    case emptyOrUnsafeArchive(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unsupportedGame:
            return "This game does not use Plutonium storage."
        case .missingDownloadURL:
            return "This mod must be downloaded from its community page first, then imported with Import ZIP."
        case .badHTTPStatus(let code):
            return "Download failed with HTTP \(code). Please try again later."
        case .invalidArchive(let msg):
            return "Invalid ZIP archive: \(msg)"
        case .extractionFailed(let msg):
            return "Could not extract mod archive: \(msg)"
        case .packagingFailed(let msg):
            return "Could not package mod into .iwd archive: \(msg)"
        case .emptyOrUnsafeArchive(let msg):
            return msg
        case .cancelled:
            return "Download cancelled."
        }
    }
}

// MARK: - Curated Built-In Catalog + Remote JSON Override

enum PlutoniumModCatalog {
    static let builtIn: [PlutoniumModEntry] = [
        // ── Black Ops II (T6) ───────────────────────────────────────────────
        PlutoniumModEntry(
            id: "t6-bo2-reimagined",
            gameID: "t6",
            name: "BO2 Zombies Reimagined",
            author: "Jbleezy",
            version: "v1.3.4",
            category: .overhaul,
            summary: "The flagship Black Ops II Zombies gameplay overhaul: rebalanced weapons and perks, improved solo/co-op flow, custom HUD icons, and map-wide mechanics refinements.",
            howToPlay: "Launch Black Ops II (Zombies) → Mods → BO2 Zombies Reimagined.",
            sizeText: "360 KB",
            featured: true,
            downloadURL: "https://github.com/Jbleezy/BO2-Reimagined/releases/download/v1.3.4/BO2-Reimagined.zip",
            sourceURL: "https://github.com/Jbleezy/BO2-Reimagined",
            installRule: .wrapIntoModFolder(targetFolderName: "bo2_reimagined", displayName: "BO2 Zombies Reimagined"),
            tags: ["Zombies", "Overhaul", "Solo", "Co-op"]
        ),
        PlutoniumModEntry(
            id: "t6-qol-overhaul",
            gameID: "t6",
            name: "T6 Zombies Quality of Life + HD Textures",
            author: "DavidHiFi",
            version: "v2.20.1",
            category: .qol,
            summary: "Major BO2 Zombies overhaul with Wunderfizz on classic maps, customizable perk limits, extra wonder weapons, persistent bug fixes, and bundled HD textures.",
            howToPlay: "Launch Black Ops II (Zombies) → Mods → Quality Of Life.",
            sizeText: "546 MB",
            featured: true,
            downloadURL: "https://github.com/DavidHiFi/T6-QoL/releases/download/v2.20.1/Quality.Of.Life.Mod.T6.ZM.2.20.1.zip",
            sourceURL: "https://github.com/DavidHiFi/T6-QoL",
            installRule: .modSubfolder(sourceMatch: "zm_qol", targetFolderName: "zm_qol"),
            tags: ["Zombies", "QoL", "HD Textures", "Wunderfizz"]
        ),
        PlutoniumModEntry(
            id: "t6-any-player-ee",
            gameID: "t6",
            name: "Any-Player Easter Eggs",
            author: "Hadi77KSA",
            version: "v2.6.2",
            category: .qol,
            summary: "Complete the TranZit, Die Rise, and Buried main Easter Eggs solo or with 2–3 players, built to speedrunning community standards with optional Nav Table auto-build.",
            howToPlay: "Launch Black Ops II (Zombies) → Mods → Any Player Easter Egg.",
            sizeText: "11 KB",
            featured: false,
            downloadURL: "https://github.com/Hadi77KSA/Plutonium-T6-Any-Player-EE-Scripts/releases/download/v2.6.2/release.zip",
            sourceURL: "https://github.com/Hadi77KSA/Plutonium-T6-Any-Player-EE-Scripts",
            installRule: .modSubfolder(sourceMatch: "zm_any_player_ee", targetFolderName: "zm_any_player_ee"),
            tags: ["Zombies", "Solo EE", "TranZit", "Die Rise", "Buried"]
        ),
        PlutoniumModEntry(
            id: "t6-grief-promod",
            gameID: "t6",
            name: "Grief Promod",
            author: "JezuzLizard",
            version: "v2.0",
            category: .gamemode,
            summary: "Competitive Zombies Grief overhaul with balanced spawn rules, custom weapon restrictions, and expanded map support across Mob of the Dead, Buried, and TranZit.",
            howToPlay: "Launch Black Ops II (Zombies) → Mods → Grief Promod.",
            sizeText: "103 KB",
            featured: false,
            downloadURL: "https://github.com/JezuzLizard/T6-Plutonium-Grief-Promod/releases/download/2.0/scripts.zip",
            sourceURL: "https://github.com/JezuzLizard/T6-Plutonium-Grief-Promod",
            installRule: .wrapIntoModFolder(targetFolderName: "grief_promod", displayName: "Grief Promod"),
            tags: ["Zombies", "Grief", "Competitive"]
        ),
        PlutoniumModEntry(
            id: "t6-ashes-of-the-damned",
            gameID: "t6",
            name: "Ashes of the Damned (TranZit Overhaul)",
            author: "ModWithAI / Community",
            version: "Community Release",
            category: .zombies,
            summary: "Viral TranZit Zombies reimagining (~1.2 GB) featuring reworked fog/atmosphere, expanded areas, and new mechanics. Distributed exclusively through the creators' Discord — download their ZIP, then use Import ZIP to install it automatically.",
            howToPlay: "1. Click Get Download to open modwith.ai/aotd (Discord). 2. Download the ZIP. 3. Click Import ZIP… to install it cleanly into Plutonium T6.",
            sizeText: "~1.2 GB (Discord)",
            featured: true,
            downloadURL: nil,
            sourceURL: "https://modwith.ai/aotd",
            installRule: .externalDownload,
            tags: ["Zombies", "TranZit", "Featured", "Discord Download"]
        ),

        // ── Black Ops (T5) ──────────────────────────────────────────────────
        PlutoniumModEntry(
            id: "t5-bo1-reimagined",
            gameID: "t5",
            name: "BO1 Zombies Reimagined",
            author: "Jbleezy",
            version: "v1.4.1",
            category: .overhaul,
            summary: "The most popular Black Ops Zombies overhaul: reworked solo revive & health regen, smoother melee and movement, rebalanced weapons, and classic map QoL improvements.",
            howToPlay: "Launch Black Ops (Campaign/Zombies) → Mods → Reimagined.",
            sizeText: "95 MB",
            featured: true,
            downloadURL: "https://github.com/Jbleezy/BO1-Reimagined/releases/download/v1.4.1/BO1-Reimagined.zip",
            sourceURL: "https://github.com/Jbleezy/BO1-Reimagined",
            installRule: .modSubfolder(sourceMatch: "Reimagined", targetFolderName: "Reimagined"),
            tags: ["Zombies", "Overhaul", "Solo", "Classic"]
        ),
        PlutoniumModEntry(
            id: "t5-bo1-reimagined-expanded",
            gameID: "t5",
            name: "BO1 Reimagined Expanded",
            author: "jhw2167",
            version: "v2.0.2",
            category: .zombies,
            summary: "Massive expansion on top of BO1 Reimagined: adds Double Pack-a-Punch elemental ammo (Hellfire, Sheercold, Electrify), Electric Cherry, Vulture Aid, Widow's Wine, new power-ups, and Apocalypse Mode.",
            howToPlay: "Launch Black Ops (Campaign/Zombies) → Mods → Reimagined-Expanded.",
            sizeText: "494 MB",
            featured: true,
            downloadURL: "https://github.com/jhw2167/BO1-Reimagined-expanded/releases/download/v2.0.2/Reimagined-Expanded-2.0.2.zip",
            sourceURL: "https://github.com/jhw2167/BO1-Reimagined-expanded",
            installRule: .modSubfolder(sourceMatch: "Reimagined-Expanded", targetFolderName: "Reimagined-Expanded"),
            tags: ["Zombies", "Double PaP", "New Perks", "Apocalypse Mode"]
        ),
        PlutoniumModEntry(
            id: "t5-bot-warfare",
            gameID: "t5",
            name: "Bot Warfare (BO1)",
            author: "ineedbots",
            version: "v1.1.1",
            category: .bots,
            summary: "Smart multiplayer AI bots for Black Ops Multiplayer with full waypoint navigation, killstreaks, objective play, and customizable difficulty.",
            howToPlay: "Launch Black Ops (Multiplayer) → Mods → mp_bots.",
            sizeText: "1.3 MB",
            featured: false,
            downloadURL: "https://github.com/ineedbots/t5_bot_warfare/releases/download/v1.1.1/bo1bw111.zip",
            sourceURL: "https://github.com/ineedbots/t5_bot_warfare",
            installRule: .modSubfolder(sourceMatch: "mp_bots", targetFolderName: "mp_bots"),
            tags: ["Multiplayer", "Offline", "AI Bots"]
        ),

        // ── World at War (T4) ───────────────────────────────────────────────
        PlutoniumModEntry(
            id: "t4-cod5-remastered",
            gameID: "t4",
            name: "WaW Zombies Remastered (All 4 Maps)",
            author: "JBShady",
            version: "v1.0",
            category: .overhaul,
            summary: "Complete Zombies remaster package for all four stock World at War maps (Nacht der Untoten, Verrückt, Shi No Numa, and Der Riese) with modern gameplay tweaks and bug fixes. Siliconium skips the Windows-only T4M DLL automatically.",
            howToPlay: "Launch World at War (Campaign/Zombies) → Mods → choose any nazi_zombie_remastered* entry.",
            sizeText: "290 MB",
            featured: true,
            downloadURL: "https://github.com/JBShady/COD5-Remastered/releases/download/v1.0/COD5-remastered-mods.zip",
            sourceURL: "https://github.com/JBShady/COD5-Remastered",
            installRule: .modFoldersWithPrefix(prefix: "nazi_zombie_remastered"),
            tags: ["Zombies", "Remaster", "Nacht", "Der Riese"]
        ),
        PlutoniumModEntry(
            id: "t4-bot-warfare",
            gameID: "t4",
            name: "Bot Warfare (WaW)",
            author: "ineedbots",
            version: "v2.3.0",
            category: .bots,
            summary: "Full-featured AI bots for World at War Multiplayer with objective support, customizable bot counts, and difficulty presets.",
            howToPlay: "Launch World at War (Multiplayer) → Mods → mp_bots.",
            sizeText: "497 KB",
            featured: true,
            downloadURL: "https://github.com/ineedbots/t4_bot_warfare/releases/download/v2.3.0/t4bw230.zip",
            sourceURL: "https://github.com/ineedbots/t4_bot_warfare",
            installRule: .modSubfolder(sourceMatch: "mp_bots", targetFolderName: "mp_bots"),
            tags: ["Multiplayer", "Offline", "AI Bots"]
        ),

        // ── Modern Warfare 3 (IW5) ──────────────────────────────────────────
        PlutoniumModEntry(
            id: "iw5-bot-warfare",
            gameID: "iw5",
            name: "Bot Warfare (MW3)",
            author: "ineedbots",
            version: "v2.3.0",
            category: .bots,
            summary: "The essential Modern Warfare 3 bot mod: smart AI bots with killstreaks, custom classes, and full map waypoints for Private Match and LAN play.",
            howToPlay: "Launch Modern Warfare 3 → Private Match (loads automatically via z_svr_bots.iwd; open the Bot Warfare menu with Action Slot 1 / 5).",
            sizeText: "476 KB",
            featured: true,
            downloadURL: "https://github.com/ineedbots/iw5_bot_warfare/releases/download/v2.3.0/iw5bw230.zip",
            sourceURL: "https://github.com/ineedbots/iw5_bot_warfare",
            installRule: .storageRootFiles(extensions: ["iwd"]),
            tags: ["Multiplayer", "Private Match", "AI Bots"]
        ),
    ]

    static let defaultRemoteURL = URL(string: "https://raw.githubusercontent.com/sirdankdabs/siliconium/main/plutonium-mods.json")!

    static var remoteURL: URL {
        if let custom = ProcessInfo.processInfo.environment["SIL_PLUTONIUM_MODS_URL"],
           let url = URL(string: custom), url.scheme == "https" || url.scheme == "file" {
            return url
        }
        return defaultRemoteURL
    }

    static var cacheURL: URL {
        Paths.home.appendingPathComponent("plutonium-mods-cache.json")
    }

    static let supportedGameIDs: Set<String> = ["t4", "t5", "t6", "iw5"]

    /// Decode and validate a `plutonium-mods.json` payload, dropping malformed or non-HTTPS entries.
    static func decodeCatalog(from data: Data) throws -> [PlutoniumModEntry] {
        let doc = try JSONDecoder().decode(PlutoniumRemoteCatalogDocument.self, from: data)
        var seen = Set<String>()
        var valid: [PlutoniumModEntry] = []
        for entry in doc.mods {
            guard !entry.id.isEmpty,
                  seen.insert(entry.id).inserted,
                  supportedGameIDs.contains(entry.gameID),
                  entry.sourceURL.hasPrefix("https://") else { continue }
            if let dl = entry.downloadURL {
                guard dl.hasPrefix("https://") else { continue }
            }
            valid.append(entry)
        }
        return valid
    }

    /// Load the last cached remote catalog if present, otherwise fall back to the built-in catalog.
    static func loadCachedOrBuiltIn() -> [PlutoniumModEntry] {
        if let data = try? Data(contentsOf: cacheURL),
           let decoded = try? decodeCatalog(from: data),
           !decoded.isEmpty {
            return decoded
        }
        return builtIn
    }

    /// Fetch the latest remote `plutonium-mods.json` from GitHub, validate it, and persist it locally.
    static func fetchRemote(from url: URL? = nil) async throws -> [PlutoniumModEntry] {
        let targetURL = url ?? remoteURL
        var req = URLRequest(url: targetURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 12
        req.setValue("Siliconium/1.7", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PlutoniumModError.badHTTPStatus(http.statusCode)
        }
        let entries = try decodeCatalog(from: data)
        guard !entries.isEmpty else {
            throw PlutoniumModError.emptyOrUnsafeArchive("Remote mod catalog contained no valid entries.")
        }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: cacheURL, options: .atomic)
        return entries
    }

    static func entries(for game: Game, from catalog: [PlutoniumModEntry] = builtIn) -> [PlutoniumModEntry] {
        guard let pid = game.plutoniumID else { return [] }
        return catalog.filter { $0.gameID == pid }
    }
}

// MARK: - Native Streaming URLSession Download Delegate

private final class PlutoniumDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destination: URL
    private let onProgress: @Sendable (Int64, Int64, Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var finished = false
    private var startedAt = CFAbsoluteTimeGetCurrent()
    private var lastReportAt: CFAbsoluteTime = 0

    init(
        destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64, Double) -> Void
    ) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func attachContinuation(_ cont: CheckedContinuation<Void, Error>) {
        lock.lock()
        continuation = cont
        startedAt = CFAbsoluteTimeGetCurrent()
        lastReportAt = startedAt
        lock.unlock()
    }

    private func resolve(_ result: Result<Void, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        let elapsedSinceReport = now - lastReportAt
        let totalElapsed = max(0.05, now - startedAt)
        let shouldReport = elapsedSinceReport >= 0.15 || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite)
        if shouldReport { lastReportAt = now }
        lock.unlock()

        if shouldReport {
            let speed = Double(totalBytesWritten) / totalElapsed
            onProgress(totalBytesWritten, totalBytesExpectedToWrite, speed)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            resolve(.failure(PlutoniumModError.badHTTPStatus(http.statusCode)))
            return
        }
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: location, to: destination)
            resolve(.success(()))
        } catch {
            resolve(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            resolve(.failure(CancellationError()))
        } else {
            resolve(.failure(error))
        }
    }
}

// MARK: - Safe Archive Installer & Manifest Manager

enum PlutoniumModInstaller {
    /// File extensions never allowed to be copied into Plutonium storage from any mod archive.
    static let blockedExtensions: Set<String> = [
        "exe", "dll", "bat", "cmd", "lnk", "vbs", "ps1", "sh", "com", "msi", "scr", "app", "dylib", "so"
    ]

    static func storageRoot(for game: Game) -> URL? {
        guard let pid = game.plutoniumID else { return nil }
        return Paths.plutonium
            .appendingPathComponent("storage", isDirectory: true)
            .appendingPathComponent(pid, isDirectory: true)
    }

    static func manifestURL(in storageRoot: URL) -> URL {
        storageRoot.appendingPathComponent(".siliconium-mods.json")
    }

    static func loadManifest(for game: Game) -> PlutoniumInstalledModsManifest {
        guard let root = storageRoot(for: game) else { return PlutoniumInstalledModsManifest() }
        return loadManifest(in: root)
    }

    static func loadManifest(in storageRoot: URL) -> PlutoniumInstalledModsManifest {
        let url = manifestURL(in: storageRoot)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PlutoniumInstalledModsManifest.self, from: data) else {
            return PlutoniumInstalledModsManifest()
        }
        // Drop entries whose owned paths were all deleted manually in Finder.
        let fm = FileManager.default
        let live = decoded.mods.filter { mod in
            mod.ownedRelativePaths.contains { rel in
                fm.fileExists(atPath: storageRoot.appendingPathComponent(rel).path)
            }
        }
        return PlutoniumInstalledModsManifest(schemaVersion: decoded.schemaVersion, mods: live)
    }

    static func saveManifest(_ manifest: PlutoniumInstalledModsManifest, in storageRoot: URL) throws {
        try FileManager.default.createDirectory(at: storageRoot, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(manifest)
        try data.write(to: manifestURL(in: storageRoot), options: .atomic)
    }

    /// Download a remote ZIP archive at native line speed, validate ZIP header, extract safely,
    /// and atomically install into `storageRoot` according to `entry.installRule`.
    static func downloadAndInstall(
        entry: PlutoniumModEntry,
        storageRoot: URL,
        onProgress: @escaping @Sendable (PlutoniumModInstallProgress) -> Void
    ) async throws -> InstalledPlutoniumMod {
        guard let urlStr = entry.downloadURL, let url = URL(string: urlStr) else {
            throw PlutoniumModError.missingDownloadURL
        }

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("siliconium-mod-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let archiveURL = stagingRoot.appendingPathComponent("archive.zip")
        onProgress(PlutoniumModInstallProgress(
            modID: entry.id, modName: entry.name, stage: "Connecting…", bytesDownloaded: 0, bytesTotal: 0
        ))

        try await downloadFile(from: url, to: archiveURL) { received, total, speed in
            onProgress(PlutoniumModInstallProgress(
                modID: entry.id,
                modName: entry.name,
                stage: "Downloading…",
                bytesDownloaded: received,
                bytesTotal: total,
                bytesPerSecond: speed
            ))
        }

        try Task.checkCancellation()
        try verifyZipHeader(at: archiveURL)

        onProgress(PlutoniumModInstallProgress(
            modID: entry.id, modName: entry.name, stage: "Extracting & verifying files…", bytesDownloaded: 0, bytesTotal: 0
        ))

        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
        try extractZip(archiveURL, to: extractDir)

        try Task.checkCancellation()
        onProgress(PlutoniumModInstallProgress(
            modID: entry.id, modName: entry.name, stage: "Installing into Plutonium…", bytesDownloaded: 0, bytesTotal: 0
        ))

        let owned = try installExtracted(
            from: extractDir,
            into: storageRoot,
            rule: entry.installRule,
            author: entry.author,
            version: entry.version,
            description: entry.summary
        )
        guard !owned.isEmpty else {
            throw PlutoniumModError.emptyOrUnsafeArchive("No valid Plutonium mod files were found in the downloaded archive.")
        }

        let installed = InstalledPlutoniumMod(
            id: entry.id,
            gameID: entry.gameID,
            name: entry.name,
            version: entry.version,
            installedAt: Date(),
            ownedRelativePaths: owned.sorted(),
            howToPlay: entry.howToPlay,
            isLocalImport: false
        )
        var manifest = loadManifest(in: storageRoot)
        manifest.mods.removeAll { $0.id == entry.id }
        manifest.mods.append(installed)
        try saveManifest(manifest, in: storageRoot)
        return installed
    }

    /// Import a user-downloaded local `.zip` archive (e.g. Ashes of the Damned, UGX-Mods, Plutonium Forum)
    /// into `storage/<game>/` with smart layout detection, `.iwd` packaging for loose scripts/images, and safety filtering.
    static func importLocalZip(
        archiveURL: URL,
        game: Game,
        storageRoot: URL
    ) throws -> InstalledPlutoniumMod {
        guard let pid = game.plutoniumID else { throw PlutoniumModError.unsupportedGame }
        try verifyZipHeader(at: archiveURL)

        let stagingRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("siliconium-import-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        let extractDir = stagingRoot.appendingPathComponent("extracted", isDirectory: true)
        try extractZip(archiveURL, to: extractDir)

        let rawTitle = archiveURL.deletingPathExtension().lastPathComponent
        let baseName = sanitizeFolderName(rawTitle)
        let owned = try installSmartImportedArchive(
            from: extractDir,
            into: storageRoot,
            fallbackModName: baseName,
            displayTitle: rawTitle
        )
        guard !owned.isEmpty else {
            throw PlutoniumModError.emptyOrUnsafeArchive("No valid Plutonium mod files (.iwd, .ff, .gsc, .iwi, etc.) were found in \(archiveURL.lastPathComponent).")
        }

        let modID = "local-\(pid)-\(baseName.lowercased())"
        let modFolderHint = owned.first(where: { $0.hasPrefix("mods/") })
            .map { String($0.dropFirst("mods/".count)) }
        let howToPlay: String
        if let folder = modFolderHint {
            howToPlay = "Launch \(game.title) → Mods → \(folder)."
        } else {
            howToPlay = "Installed into \(game.title) Plutonium storage (\(owned.joined(separator: ", ")))."
        }

        let installed = InstalledPlutoniumMod(
            id: modID,
            gameID: pid,
            name: rawTitle,
            version: "Local Import",
            installedAt: Date(),
            ownedRelativePaths: owned.sorted(),
            howToPlay: howToPlay,
            isLocalImport: true
        )
        var manifest = loadManifest(in: storageRoot)
        manifest.mods.removeAll { $0.id == modID }
        manifest.mods.append(installed)
        try saveManifest(manifest, in: storageRoot)
        return installed
    }

    /// Cleanly remove every file/folder owned by a tracked mod and update the manifest.
    static func uninstall(modID: String, storageRoot: URL) throws {
        var manifest = loadManifest(in: storageRoot)
        guard let existing = manifest.mods.first(where: { $0.id == modID }) else { return }
        let fm = FileManager.default
        let canonicalRoot = storageRoot.standardizedFileURL.path
        for rel in existing.ownedRelativePaths {
            guard isSafeRelativePath(rel) else { continue }
            let target = storageRoot.appendingPathComponent(rel).standardizedFileURL
            guard target.path.hasPrefix(canonicalRoot + "/") else { continue }
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
        }
        manifest.mods.removeAll { $0.id == modID }
        try saveManifest(manifest, in: storageRoot)
    }

    // MARK: - Internal Verification, Extraction, Packaging & Routing Helpers

    static func verifyZipHeader(at archiveURL: URL) throws {
        let handle = try FileHandle(forReadingFrom: archiveURL)
        defer { try? handle.close() }
        let magic = (try? handle.read(upToCount: 4)) ?? Data()
        guard magic.count == 4, magic[0] == 0x50, magic[1] == 0x4B,
              (magic[2] == 0x03 && magic[3] == 0x04) || (magic[2] == 0x05 && magic[3] == 0x06) else {
            throw PlutoniumModError.invalidArchive("The file does not appear to be a valid ZIP archive.")
        }
    }

    static func extractZip(_ archiveURL: URL, to destinationDir: URL) throws {
        try FileManager.default.createDirectory(at: destinationDir, withIntermediateDirectories: true)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        proc.arguments = ["-x", "-k", archiveURL.path, destinationDir.path]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw PlutoniumModError.extractionFailed(errText)
        }
    }

    /// Packs a clean staged directory (e.g. `scripts/`, `images/`) into a standard POSIX `.iwd` ZIP
    /// archive (without macOS resource forks) so Plutonium's in-game Mods menu loads it natively.
    static func packDirectoryToIWD(sourceDir: URL, iwdURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: iwdURL.path) {
            try fm.removeItem(at: iwdURL)
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = sourceDir
        proc.arguments = ["-r", "-q", "-X", iwdURL.path, "."]
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 || !fm.fileExists(atPath: iwdURL.path) {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(proc.terminationStatus)"
            throw PlutoniumModError.packagingFailed(errText)
        }
    }

    static func installExtracted(
        from extractDir: URL,
        into storageRoot: URL,
        rule: PlutoniumModInstallRule,
        author: String = "Community",
        version: String = "",
        description: String = "Installed by Siliconium"
    ) throws -> [String] {
        let fm = FileManager.default
        let modsDir = storageRoot.appendingPathComponent("mods", isDirectory: true)

        switch rule {
        case .modSubfolder(let sourceMatch, let targetFolderName):
            guard let sourceDir = findDirectory(named: sourceMatch, under: extractDir) else {
                throw PlutoniumModError.emptyOrUnsafeArchive("Expected folder '\(sourceMatch)' was not found in the archive.")
            }
            let safeTarget = sanitizeFolderName(targetFolderName)
            let dest = modsDir.appendingPathComponent(safeTarget, isDirectory: true)
            let count = try stageAndReplaceSafeTree(from: sourceDir, to: dest)
            guard count > 0 else { return [] }
            return ["mods/\(safeTarget)"]

        case .modFoldersWithPrefix(let prefix):
            let matched = findDirectories(withPrefix: prefix, under: extractDir)
            var owned: [String] = []
            for dir in matched {
                let safeName = sanitizeFolderName(dir.lastPathComponent)
                let dest = modsDir.appendingPathComponent(safeName, isDirectory: true)
                let count = try stageAndReplaceSafeTree(from: dir, to: dest)
                if count > 0 {
                    owned.append("mods/\(safeName)")
                }
            }
            return owned

        case .wrapIntoModFolder(let targetFolderName, let displayName):
            let contentRoot = unwrapSingleContainerDir(extractDir)
            let safeTarget = sanitizeFolderName(targetFolderName)
            let dest = modsDir.appendingPathComponent(safeTarget, isDirectory: true)
            let count = try installWrappedMod(
                from: contentRoot,
                to: dest,
                modSlug: safeTarget,
                displayName: displayName,
                author: author,
                version: version,
                description: description
            )
            guard count > 0 else { return [] }
            return ["mods/\(safeTarget)"]

        case .storageRootFiles(let extensions):
            let allowed = Set(extensions.map { $0.lowercased() })
            var owned: [String] = []
            try fm.createDirectory(at: storageRoot, withIntermediateDirectories: true)
            if let enumerator = fm.enumerator(at: extractDir, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) {
                for case let fileURL as URL in enumerator {
                    guard !isIgnoredPath(fileURL) else { continue }
                    let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
                    let ext = fileURL.pathExtension.lowercased()
                    guard allowed.contains(ext), !blockedExtensions.contains(ext) else { continue }
                    let dest = storageRoot.appendingPathComponent(fileURL.lastPathComponent)
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.copyItem(at: fileURL, to: dest)
                    owned.append(fileURL.lastPathComponent)
                }
            }
            return owned

        case .externalDownload:
            throw PlutoniumModError.missingDownloadURL
        }
    }

    /// Smart router for arbitrary user-imported `.zip` archives:
    /// 1. If the archive contains `mods/` or `usermaps/`, installs each subfolder cleanly into `storage/<game>/mods/` and/or `usermaps/`.
    /// 2. If the archive contains a single top-level mod folder that already holds `.iwd` / `mod.ff` / `mod.json` (typical of UGX-Mods / CallOfDutyRepo / Plutonium Forum), preserves that exact folder name inside `storage/<game>/mods/`.
    /// 3. Otherwise, packages loose `scripts/` / `images/` / assets into `storage/<game>/mods/<name>/<name>.iwd` + `mod.json`.
    static func installSmartImportedArchive(
        from extractDir: URL,
        into storageRoot: URL,
        fallbackModName: String,
        displayTitle: String? = nil
    ) throws -> [String] {
        let fm = FileManager.default
        var owned: [String] = []

        // Check for explicit `mods/` and `usermaps/` folders anywhere in the archive
        if let modsSource = findDirectory(named: "mods", under: extractDir) {
            let children = (try? fm.contentsOfDirectory(at: modsSource, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for child in children where !isIgnoredPath(child) {
                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                guard isDir else { continue }
                let safeName = sanitizeFolderName(child.lastPathComponent)
                let dest = storageRoot.appendingPathComponent("mods/\(safeName)", isDirectory: true)
                if try stageAndReplaceSafeTree(from: child, to: dest) > 0 {
                    owned.append("mods/\(safeName)")
                }
            }
        }

        if let usermapsSource = findDirectory(named: "usermaps", under: extractDir) {
            let children = (try? fm.contentsOfDirectory(at: usermapsSource, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for child in children where !isIgnoredPath(child) {
                let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                guard isDir else { continue }
                let safeName = sanitizeFolderName(child.lastPathComponent)
                let dest = storageRoot.appendingPathComponent("usermaps/\(safeName)", isDirectory: true)
                if try stageAndReplaceSafeTree(from: child, to: dest) > 0 {
                    owned.append("usermaps/\(safeName)")
                }
            }
        }

        if !owned.isEmpty {
            return owned
        }

        // Preserve exact folder name if the ZIP wraps a single ready-to-load mod directory (e.g. `nazi_zombie_haus/mod.ff`).
        let topChildren = ((try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { !isIgnoredPath($0) }
        if topChildren.count == 1,
           (try? topChildren[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let singleDir = topChildren[0]
            let lower = singleDir.lastPathComponent.lowercased()
            let semanticRoots: Set<String> = ["scripts", "images", "maps", "ui", "zone", "main", "sound"]
            if !semanticRoots.contains(lower), directoryContainsNativeModPackages(singleDir) {
                let safeName = sanitizeFolderName(singleDir.lastPathComponent)
                let dest = storageRoot.appendingPathComponent("mods/\(safeName)", isDirectory: true)
                if try stageAndReplaceSafeTree(from: singleDir, to: dest) > 0 {
                    ensureModJSON(in: dest, name: singleDir.lastPathComponent, author: "Local Import", version: "", description: "Imported by Siliconium")
                    return ["mods/\(safeName)"]
                }
            }
        }

        // Fallback: unwrap container if any, then install wrapped (auto-packing loose scripts/images into `.iwd`).
        let root = unwrapSingleContainerDir(extractDir)
        let safeTarget = sanitizeFolderName(fallbackModName)
        let dest = storageRoot.appendingPathComponent("mods/\(safeTarget)", isDirectory: true)
        let copied = try installWrappedMod(
            from: root,
            to: dest,
            modSlug: safeTarget,
            displayName: displayTitle ?? fallbackModName,
            author: "Local Import",
            version: "",
            description: "Imported by Siliconium"
        )
        guard copied > 0 else { return [] }
        return ["mods/\(safeTarget)"]
    }

    private static func installWrappedMod(
        from contentRoot: URL,
        to destDir: URL,
        modSlug: String,
        displayName: String,
        author: String,
        version: String,
        description: String
    ) throws -> Int {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("siliconium-wrap-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }

        let safeStage = staging.appendingPathComponent("safe", isDirectory: true)
        let count = try copySafeTree(from: contentRoot, to: safeStage)
        guard count > 0 else { return 0 }

        let finalStage = staging.appendingPathComponent("final", isDirectory: true)
        try fm.createDirectory(at: finalStage, withIntermediateDirectories: true)

        if directoryContainsNativeModPackages(safeStage) {
            // Already contains `.iwd` or `mod.ff` — copy directly into final mod folder.
            _ = try copySafeTree(from: safeStage, to: finalStage)
        } else {
            // Loose `scripts/` / `images/` / `maps/` / `ui/` — pack into `<modSlug>.iwd` so Plutonium's Mods menu loads it cleanly.
            let iwdURL = finalStage.appendingPathComponent("\(modSlug).iwd")
            try packDirectoryToIWD(sourceDir: safeStage, iwdURL: iwdURL)
        }

        ensureModJSON(in: finalStage, name: displayName, author: author, version: version, description: description)
        try replaceDirectoryAtomically(source: finalStage, destination: destDir)
        return count
    }

    private static func stageAndReplaceSafeTree(from sourceDir: URL, to destDir: URL) throws -> Int {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("siliconium-stage-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        let count = try copySafeTree(from: sourceDir, to: staging)
        guard count > 0 else { return 0 }
        try replaceDirectoryAtomically(source: staging, destination: destDir)
        return count
    }

    private static func replaceDirectoryAtomically(source: URL, destination: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: source, to: destination)
    }

    private static func directoryContainsNativeModPackages(_ dir: URL) -> Bool {
        let children = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        return children.contains { url in
            let ext = url.pathExtension.lowercased()
            return ext == "iwd" || ext == "ff"
        }
    }

    private static func ensureModJSON(in dir: URL, name: String, author: String, version: String, description: String) {
        let modJSON = dir.appendingPathComponent("mod.json")
        guard !FileManager.default.fileExists(atPath: modJSON.path) else { return }
        var meta: [String: String] = ["name": name, "author": author, "description": description]
        if !version.isEmpty { meta["version"] = version }
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: modJSON, options: .atomic)
        }
    }

    /// Recursively copies safe files from `sourceDir` into `destDir`, skipping symlinks, macOS metadata, and blocked executables/DLLs.
    @discardableResult
    static func copySafeTree(from sourceDir: URL, to destDir: URL) throws -> Int {
        let fm = FileManager.default
        if fm.fileExists(atPath: destDir.path) {
            try fm.removeItem(at: destDir)
        }
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let basePath = sourceDir.standardizedFileURL.path
        var copiedCount = 0
        guard let enumerator = fm.enumerator(
            at: sourceDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        ) else { return 0 }

        for case let itemURL as URL in enumerator {
            if isIgnoredPath(itemURL) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? itemURL.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { continue }
            guard values?.isRegularFile == true else { continue }

            let ext = itemURL.pathExtension.lowercased()
            if blockedExtensions.contains(ext) { continue }

            let itemPath = itemURL.standardizedFileURL.path
            guard itemPath.hasPrefix(basePath + "/") else { continue }
            let rel = String(itemPath.dropFirst(basePath.count + 1))
            guard isSafeRelativePath(rel) else { continue }

            let targetURL = destDir.appendingPathComponent(rel)
            try fm.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: targetURL.path) { try fm.removeItem(at: targetURL) }
            try fm.copyItem(at: itemURL, to: targetURL)
            copiedCount += 1
        }
        if copiedCount == 0 {
            try? fm.removeItem(at: destDir)
        }
        return copiedCount
    }

    static func sanitizeFolderName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var result = ""
        var lastWasUnderscore = false
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                let ch = Character(scalar)
                if ch == "_" {
                    if !lastWasUnderscore { result.append(ch) }
                    lastWasUnderscore = true
                } else {
                    result.append(ch)
                    lastWasUnderscore = false
                }
            } else if !lastWasUnderscore {
                result.append("_")
                lastWasUnderscore = true
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "_-. "))
        return trimmed.isEmpty ? "custom_mod" : trimmed
    }

    static func isSafeRelativePath(_ rel: String) -> Bool {
        guard !rel.isEmpty, !rel.hasPrefix("/") else { return false }
        let parts = rel.split(separator: "/")
        return !parts.contains("..") && !parts.contains(".")
    }

    private static func isIgnoredPath(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return name == "__MACOSX" || name == ".DS_Store" || name.hasPrefix("._")
    }

    private static func unwrapSingleContainerDir(_ dir: URL) -> URL {
        let fm = FileManager.default
        var current = dir
        for _ in 0..<3 {
            let children = ((try? fm.contentsOfDirectory(at: current, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
                .filter { !isIgnoredPath($0) }
            guard children.count == 1,
                  (try? children[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                break
            }
            let name = children[0].lastPathComponent.lowercased()
            if ["mods", "scripts", "images", "usermaps", "zone", "main", "sound", "maps", "ui"].contains(name) {
                break
            }
            current = children[0]
        }
        return current
    }

    private static func findDirectory(named target: String, under root: URL) -> URL? {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return nil
        }
        let needle = target.lowercased()
        let rootPath = root.standardizedFileURL.path
        var candidates: [(url: URL, score: Int, totalBytes: Int64)] = []
        for case let url as URL in enumerator {
            if isIgnoredPath(url) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            if url.lastPathComponent.lowercased() == needle {
                let relParts = url.standardizedFileURL.path
                    .dropFirst(rootPath.count)
                    .split(separator: "/")
                    .map { $0.lowercased() }
                let ancestorParts = Array(relParts.dropLast())
                var score = 0
                if directoryContainsNativeModPackages(url) { score += 100 }
                if fm.fileExists(atPath: url.appendingPathComponent("mod.json").path) { score += 40 }
                if ancestorParts.last == "mods" { score += 30 }
                if ancestorParts.contains("players") { score -= 120 }
                let totalBytes = directoryByteSize(url)
                candidates.append((url, score, totalBytes))
            }
        }
        return candidates.sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.totalBytes != $1.totalBytes { return $0.totalBytes > $1.totalBytes }
            return $0.url.path.count < $1.url.path.count
        }.first?.url
    }

    private static func directoryByteSize(_ dir: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            if v?.isRegularFile == true, let sz = v?.fileSize {
                total += Int64(sz)
            }
        }
        return total
    }

    private static func findDirectories(withPrefix prefix: String, under root: URL) -> [URL] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return []
        }
        let needle = prefix.lowercased()
        var results: [URL] = []
        for case let url as URL in enumerator {
            if isIgnoredPath(url) {
                enumerator.skipDescendants()
                continue
            }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            if url.lastPathComponent.lowercased().hasPrefix(needle) {
                results.append(url)
                enumerator.skipDescendants()
            }
        }
        return results.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private static func downloadFile(
        from url: URL,
        to destination: URL,
        onProgress: @escaping @Sendable (Int64, Int64, Double) -> Void
    ) async throws {
        var request = URLRequest(url: url)
        request.setValue("Siliconium/1.7", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30

        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 60 * 30 // 30 minutes for large 500MB+ packs

        let delegate = PlutoniumDownloadDelegate(destination: destination, onProgress: onProgress)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let downloadTask = session.downloadTask(with: request)

        defer { session.finishTasksAndInvalidate() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                delegate.attachContinuation(cont)
                downloadTask.resume()
            }
        } onCancel: {
            downloadTask.cancel()
            session.invalidateAndCancel()
        }
    }
}
