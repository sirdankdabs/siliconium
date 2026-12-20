import CryptoKit
import Darwin
import Foundation

// MARK: - IW8-Mod Graphics Config Model & Safe File Engine

enum IW8GraphicsLane: String, CaseIterable, Identifiable {
    case crossarch
    case rosetta
    case fex

    var id: String { rawValue }

    var title: String {
        switch self {
        case .crossarch: "CrossArch · Wine 12"
        case .rosetta: "Rosetta 2 · Wine 11"
        case .fex: "FEX + Mullion"
        }
    }

    var backupFolderName: String {
        switch self {
        case .crossarch: "CrossArch"
        case .rosetta: "Rosetta"
        case .fex: "FEX"
        }
    }

    func prefixName(for family: IW8BuildFamily) -> String {
        let suffix: String
        switch family {
        case .v138: suffix = "-138"
        case .v144: suffix = "-144"
        default: suffix = ""
        }
        switch self {
        case .crossarch: return "prefix-iw8-crossarch\(suffix)"
        case .rosetta: return "prefix-iw8\(suffix)"
        case .fex: return "prefix-iw8-fex\(suffix)"
        }
    }
}

struct IW8GraphicsValues: Equatable {
    var renderResolution: Int   // 50...100
    var textureQuality: String  // "3" (Very Low), "2" (Low), "1" (Normal), "0" (High)
    var shadowQuality: String   // "Low", "Normal", "High", "Extra"
    var antiAliasing: String    // "None", "SMAA 1x", "SMAA T2x"
    var anisotropic: String     // "TEXTURE_FILTER_ANISO{2,4,8,16}X"

    static let performance = IW8GraphicsValues(
        renderResolution: 75,
        textureQuality: "2",
        shadowQuality: "Low",
        antiAliasing: "None",
        anisotropic: "TEXTURE_FILTER_ANISO4X"
    )

    static let balanced = IW8GraphicsValues(
        renderResolution: 85,
        textureQuality: "1",
        shadowQuality: "Low",
        antiAliasing: "SMAA 1x",
        anisotropic: "TEXTURE_FILTER_ANISO16X"
    )

    static let quality = IW8GraphicsValues(
        renderResolution: 100,
        textureQuality: "0",
        shadowQuality: "High",
        antiAliasing: "SMAA T2x",
        anisotropic: "TEXTURE_FILTER_ANISO16X"
    )

    static let textureChoices = ["3", "2", "1", "0"]
    static let shadowChoices = ["Low", "Normal", "High", "Extra"]
    static let aaChoices = ["None", "SMAA 1x", "SMAA T2x"]
    static let anisoChoices = [
        "TEXTURE_FILTER_ANISO2X",
        "TEXTURE_FILTER_ANISO4X",
        "TEXTURE_FILTER_ANISO8X",
        "TEXTURE_FILTER_ANISO16X",
    ]

    static func textureLabel(_ raw: String) -> String {
        switch raw {
        case "0": "High"
        case "1": "Normal"
        case "2": "Low"
        case "3": "Very Low"
        default: raw
        }
    }

    static func anisoLabel(_ raw: String) -> String {
        raw.replacingOccurrences(of: "TEXTURE_FILTER_ANISO", with: "").lowercased()
    }

    var asStrings: [String] {
        [String(renderResolution), textureQuality, shadowQuality, antiAliasing, anisotropic]
    }
}

enum IW8GraphicsConfigError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

enum IW8GraphicsConfigStore {
    private static let maxConfigBytes = 2 * 1_048_576
    private static let keyGroups: [[String]] = [
        ["1950622058", "-1202901244"],  // Render resolution
        ["1659218611"],                 // Texture quality
        ["-1457215672"],                // Shadow quality
        ["834974127", "-2074405569"],   // Anti-aliasing
        ["-2010075995"],                // Anisotropic filtering
    ]
    private static let groupLabels = [
        "Render resolution",
        "Texture quality",
        "Shadow quality",
        "Anti-aliasing",
        "Anisotropic filtering",
    ]

    static func buildTag(for family: IW8BuildFamily) -> String {
        switch family {
        case .v138: "1.38.3"
        case .v144: "1.44.0"
        case .v164: "1.64.5"
        case .v167: "1.67"
        default: "1.64.5"
        }
    }

    static func profileFolderName(for family: IW8BuildFamily) -> String {
        switch family {
        case .v138: "Call of Duty Modern Warfare (1.38.3)"
        case .v144: "Call of Duty Modern Warfare (1.44.0)"
        default: "Call of Duty Modern Warfare (1.64.5)"
        }
    }

    static func availableLanes(hasDriver: Bool) -> [IW8GraphicsLane] {
        hasDriver ? [.crossarch, .rosetta] : [.crossarch, .rosetta, .fex]
    }

    static func backupDirectory(home: URL, family: IW8BuildFamily, lane: IW8GraphicsLane) -> URL {
        home.appendingPathComponent("iw8-graphics-backups", isDirectory: true)
            .appendingPathComponent(buildTag(for: family), isDirectory: true)
            .appendingPathComponent(lane.backupFolderName, isDirectory: true)
    }

    private static func isRegularNonSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func isDirectoryNonSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    /// Locate the active config file for a build/engine lane without traversing any symbolic links.
    static func locateConfig(home: URL, family: IW8BuildFamily, lane: IW8GraphicsLane) -> URL? {
        let prefix = home.appendingPathComponent(lane.prefixName(for: family), isDirectory: true)
        guard isDirectoryNonSymlink(prefix) else { return nil }
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let users = driveC.appendingPathComponent("users", isDirectory: true)
        guard isDirectoryNonSymlink(driveC), isDirectoryNonSymlink(users) else { return nil }

        let fm = FileManager.default
        guard let userEntries = try? fm.contentsOfDirectory(atPath: users.path) else { return nil }
        let skipped: Set<String> = ["public", "default", "all users", "default user"]
        let docCandidates = [
            profileFolderName(for: family),
            "Call of Duty Modern Warfare",
        ]

        var uuidFallback: (url: URL, mtime: Date)?
        for entry in userEntries.sorted() {
            if entry.hasPrefix(".") || skipped.contains(entry.lowercased()) { continue }
            let userDir = users.appendingPathComponent(entry, isDirectory: true)
            let docs = userDir.appendingPathComponent("Documents", isDirectory: true)
            guard isDirectoryNonSymlink(userDir), isDirectoryNonSymlink(docs) else { continue }

            for docName in docCandidates {
                let gameDocs = docs.appendingPathComponent(docName, isDirectory: true)
                let players = gameDocs.appendingPathComponent("players", isDirectory: true)
                guard isDirectoryNonSymlink(gameDocs), isDirectoryNonSymlink(players) else { continue }

                let primary = players.appendingPathComponent("config.cfg")
                if isRegularNonSymlink(primary) {
                    return primary
                }
                if let files = try? fm.contentsOfDirectory(atPath: players.path) {
                    for f in files where f.hasPrefix("config-") && f.hasSuffix(".cfg") {
                        let candidate = players.appendingPathComponent(f)
                        guard isRegularNonSymlink(candidate) else { continue }
                        let mtime = (try? candidate.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                        if uuidFallback == nil || mtime > uuidFallback!.mtime {
                            uuidFallback = (candidate, mtime)
                        }
                    }
                }
            }
        }
        return uuidFallback?.url
    }

    static func readRegularText(at url: URL) throws -> String {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw IW8GraphicsConfigError.message("No graphics config found yet. Launch the game once with this engine first.")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw IW8GraphicsConfigError.message("Expected a regular configuration file (symbolic links are not allowed).")
        }
        guard st.st_size >= 0 && st.st_size <= off_t(maxConfigBytes) else {
            throw IW8GraphicsConfigError.message("Configuration file is too large to edit safely.")
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            throw IW8GraphicsConfigError.message("Could not open configuration file (error \(errno)).")
        }
        defer { close(fd) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 {
                throw IW8GraphicsConfigError.message("Could not read configuration file (error \(errno)).")
            }
            if n == 0 { break }
            data.append(buf, count: n)
            if data.count > maxConfigBytes {
                throw IW8GraphicsConfigError.message("Configuration file is too large to edit safely.")
            }
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw IW8GraphicsConfigError.message("Configuration file is not valid UTF-8.")
        }
        return text
    }

    private static func isValidChoice(_ value: String, groupIndex: Int) -> Bool {
        switch groupIndex {
        case 0:
            guard let n = Int(value), n >= 50, n <= 100 else { return false }
            return String(n) == value
        case 1: return IW8GraphicsValues.textureChoices.contains(value)
        case 2: return IW8GraphicsValues.shadowChoices.contains(value)
        case 3: return IW8GraphicsValues.aaChoices.contains(value)
        case 4: return IW8GraphicsValues.anisoChoices.contains(value)
        default: return false
        }
    }

    /// Parse and optionally update the 5 verified MW2019/IW8 graphics groups.
    /// Rejects duplicate keys or invalid values without modifying untouched lines.
    static func transform(_ text: String, applying values: IW8GraphicsValues? = nil) throws -> (text: String, values: IW8GraphicsValues) {
        var out = text
        var parsed: [String] = []
        let replacements = values?.asStrings

        for (index, keys) in keyGroups.enumerated() {
            var seen = Set<String>()
            for key in keys {
                let escaped = NSRegularExpression.escapedPattern(for: key)
                let pattern = #"(?m)^setcl[ \t]+"# + escaped + #"[ \t]+"([^"\r\n]+)""#
                let regex = try NSRegularExpression(pattern: pattern)
                let matches = regex.matches(in: out, range: NSRange(out.startIndex..., in: out))
                guard matches.count == 1, let r = Range(matches[0].range(at: 1), in: out) else {
                    throw IW8GraphicsConfigError.message("Missing or duplicate \(groupLabels[index]) key in config.cfg. No changes were made.")
                }
                let raw = String(out[r])
                seen.insert(raw)
                if let replacements {
                    let target = replacements[index]
                    guard isValidChoice(target, groupIndex: index) else {
                        throw IW8GraphicsConfigError.message("Unsupported \(groupLabels[index]) option.")
                    }
                    out.replaceSubrange(r, with: target)
                }
            }
            guard seen.count == 1, let v = seen.first else {
                throw IW8GraphicsConfigError.message("Mixed values found for \(groupLabels[index]) in config.cfg.")
            }
            if index == 0 {
                // Allow reading configs outside 50..100 (e.g. clamped slider) only if numeric 25..200;
                // clamp into 50..100 for editing while still validating writes strictly to 50..100.
                guard let n = Int(v), n >= 25, n <= 200 else {
                    throw IW8GraphicsConfigError.message("Unrecognized Render resolution value (\(v)).")
                }
                parsed.append(String(min(max(n, 50), 100)))
            } else {
                guard isValidChoice(v, groupIndex: index) else {
                    throw IW8GraphicsConfigError.message("Unrecognized \(groupLabels[index]) value (\(v)).")
                }
                parsed.append(v)
            }
        }

        let result = IW8GraphicsValues(
            renderResolution: Int(parsed[0]) ?? 85,
            textureQuality: parsed[1],
            shadowQuality: parsed[2],
            antiAliasing: parsed[3],
            anisotropic: parsed[4]
        )
        return (out, result)
    }

    static func listBackups(in backupDir: URL) -> [URL] {
        guard isDirectoryNonSymlink(backupDir) else { return [] }
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: backupDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension == "cfg" && isRegularNonSymlink($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func isGameRunning() -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        proc.arguments = ["-if", #"[M]odernWarfare[.]exe|[i]w8mod (play|warzone)|[m]etalsharp-apps/IW8-Mod"#]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func writeAtomic(data: Data, to targetURL: URL) throws {
        let dir = targetURL.deletingLastPathComponent()
        guard isDirectoryNonSymlink(dir) else {
            throw IW8GraphicsConfigError.message("Target directory is not a regular folder.")
        }
        let dfd = open(dir.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dfd >= 0 else {
            throw IW8GraphicsConfigError.message("Could not open profile folder (error \(errno)).")
        }
        defer { close(dfd) }

        let tmpName = ".sil-gfx-\(getpid())-\(UUID().uuidString.prefix(8)).tmp"
        let tfd = openat(dfd, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
        guard tfd >= 0 else {
            throw IW8GraphicsConfigError.message("Could not create temporary file (error \(errno)).")
        }
        do {
            try data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var written = 0
                while written < raw.count {
                    let n = Darwin.write(tfd, base.advanced(by: written), raw.count - written)
                    if n <= 0 {
                        throw IW8GraphicsConfigError.message("Could not write file (error \(errno)).")
                    }
                    written += n
                }
            }
            _ = fsync(tfd)
            close(tfd)
        } catch {
            close(tfd)
            unlinkat(dfd, tmpName, 0)
            throw error
        }

        if renameat(dfd, tmpName, dfd, targetURL.lastPathComponent) != 0 {
            let err = errno
            unlinkat(dfd, tmpName, 0)
            throw IW8GraphicsConfigError.message("Could not save configuration file (error \(err)).")
        }
    }

    private static func recordUserGraphicsStamp(for configURL: URL, contents: String) {
        let digest = SHA256.hash(data: Data(contents.utf8)).map { String(format: "%02x", $0) }.joined()
        let entry = "\(digest) \(configURL.lastPathComponent)"
        let stampURL = configURL.deletingLastPathComponent().appendingPathComponent(".sil-iw8-user-graphics")
        var lines: [String] = []
        if isRegularNonSymlink(stampURL), let existing = try? readRegularText(at: stampURL) {
            lines = existing.split(whereSeparator: \.isNewline)
                .map(String.init)
                .filter { !$0.hasSuffix(" \(configURL.lastPathComponent)") }
        }
        lines.append(entry)
        let payload = Data((lines.joined(separator: "\n") + "\n").utf8)
        try? writeAtomic(data: payload, to: stampURL)
    }

    /// Save updated graphics values with automatic verified backup and optimistic concurrency check.
    static func save(
        configURL: URL,
        backupDir: URL,
        expectedOriginal: String,
        newValues: IW8GraphicsValues,
        checkRunning: Bool = true
    ) throws {
        if checkRunning && isGameRunning() {
            throw IW8GraphicsConfigError.message("Close Modern Warfare before applying graphics settings.")
        }
        let currentOnDisk = try readRegularText(at: configURL)
        guard currentOnDisk == expectedOriginal else {
            throw IW8GraphicsConfigError.message("config.cfg changed on disk. Click Reload before applying.")
        }
        let updated = try transform(expectedOriginal, applying: newValues).text
        let verifiedValues = try transform(updated).values
        guard verifiedValues == newValues else {
            throw IW8GraphicsConfigError.message("Validation failed after applying settings. Original file was kept.")
        }
        if updated == expectedOriginal {
            recordUserGraphicsStamp(for: configURL, contents: updated)
            return
        }

        try FileManager.default.createDirectory(
            at: backupDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard isDirectoryNonSymlink(backupDir) else {
            throw IW8GraphicsConfigError.message("Backup folder is not a regular directory.")
        }
        let stamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let backupURL = backupDir.appendingPathComponent("\(stamp)-\(UUID().uuidString).cfg")
        try Data(expectedOriginal.utf8).write(to: backupURL, options: .withoutOverwriting)
        guard try readRegularText(at: backupURL) == expectedOriginal,
              try readRegularText(at: configURL) == expectedOriginal else {
            throw IW8GraphicsConfigError.message("Backup verification failed. Original file was kept.")
        }

        try writeAtomic(data: Data(updated.utf8), to: configURL)
        guard try readRegularText(at: configURL) == updated else {
            throw IW8GraphicsConfigError.message("Write verification failed. A backup was saved in Siliconium.")
        }
        recordUserGraphicsStamp(for: configURL, contents: updated)
    }
}
