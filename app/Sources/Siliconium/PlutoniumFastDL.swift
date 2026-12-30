import Darwin
import Foundation
import zlib

// MARK: - Data Models

struct PlutoniumFastDLFileEntry: Sendable, Equatable, Hashable {
    let relativePath: String
    let expectedCRC32: UInt32
}

struct PlutoniumModManifest: Sendable, Equatable {
    let baseURLString: String
    let fsGame: String
    let files: [PlutoniumFastDLFileEntry]
    let trailingFlag: Int?

    var isVanilla: Bool {
        fsGame.isEmpty && files.isEmpty
    }

    /// Returns `fsGame` only when non-empty and guaranteed to pass `plutonium-launcher-win32.exe`
    /// launch parameter validation (`sub_47c240`).
    var launchableFsGame: String? {
        guard !fsGame.isEmpty, PlutoniumFastDLValidator.isLauncherSafeFsGame(fsGame) else {
            return nil
        }
        return fsGame
    }
}

enum PlutoniumProbeStatus: Sendable, Equatable {
    case vanilla
    case modded
    case probeUnavailable(String)
    case manifestRejected(String)
}

struct PlutoniumServerProbeResult: Sendable, Equatable {
    let address: String
    let hostname: String?
    let mapRaw: String?
    let gametypeRaw: String?
    let isZombiesHint: Bool?
    let infoFsGame: String?
    let manifest: PlutoniumModManifest?
    let status: PlutoniumProbeStatus
    let attempts: Int
}

struct PlutoniumFastDLProgress: Sendable, Equatable {
    enum Phase: String, Sendable, Equatable {
        case probing
        case verifying
        case downloading
        case ready
        case failed
        case cancelled
    }

    let phase: Phase
    let serverName: String
    let address: String
    let fsGame: String
    let totalManifestFiles: Int
    let verifiedFiles: Int
    let skippedFiles: Int
    let totalDownloadFiles: Int
    let completedDownloadFiles: Int
    let downloadedBytes: Int64
    let expectedTotalBytes: Int64
    let bytesPerSecond: Double
    let currentFile: String
    let message: String

    var fractionCompleted: Double? {
        switch phase {
        case .ready:
            return 1.0
        case .verifying:
            guard totalManifestFiles > 0 else { return nil }
            return Double(verifiedFiles) / Double(totalManifestFiles)
        case .downloading:
            if expectedTotalBytes > 0 {
                return min(1.0, max(0.0, Double(downloadedBytes) / Double(expectedTotalBytes)))
            }
            if totalDownloadFiles > 0 {
                return min(1.0, max(0.0, Double(completedDownloadFiles) / Double(totalDownloadFiles)))
            }
            return nil
        case .probing, .failed, .cancelled:
            return nil
        }
    }

    var etaSeconds: Int? {
        guard phase == .downloading,
              expectedTotalBytes > downloadedBytes,
              bytesPerSecond >= 16_384 else { return nil }
        let remaining = Double(expectedTotalBytes - downloadedBytes)
        let sec = Int((remaining / bytesPerSecond).rounded())
        return max(1, min(86_400, sec))
    }
}

protocol FastDLCancellable: AnyObject, Sendable {
    func cancel()
}

enum PlutoniumFastDLError: LocalizedError, Sendable, Equatable {
    case invalidAddress
    case invalidBaseURL(String)
    case unsafePath(String)
    case symlinkDetected(String)
    case tooManyFiles(Int)
    case fileTooLarge(String, Int64)
    case totalDownloadTooLarge(Int64)
    case insufficientDiskSpace(required: Int64, available: Int64)
    case httpError(file: String, statusCode: Int)
    case redirectBlocked(file: String, reason: String)
    case networkError(file: String, detail: String)
    case crcMismatch(file: String, expected: UInt32, actual: UInt32)
    case hashMismatch(file: String, detail: String)
    case ioError(file: String, detail: String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Invalid server IP:port address."
        case .invalidBaseURL(let reason):
            return "Server FastDL URL was rejected: \(reason)"
        case .unsafePath(let path):
            return "Server sent an unsafe file path: \(path)"
        case .symlinkDetected(let path):
            return "Refusing to write through a symbolic link: \(path)"
        case .tooManyFiles(let count):
            return "Server requested too many files (\(count))."
        case .fileTooLarge(let file, let limit):
            let gb = max(1, Int((Double(limit) / Double(1024 * 1024 * 1024)).rounded()))
            return "File exceeds the \(gb) GB safety limit: \(file)"
        case .totalDownloadTooLarge(let total):
            let gb = max(1, Int((Double(total) / Double(1024 * 1024 * 1024)).rounded()))
            return "Total download (\(gb) GB) exceeds the safety limit."
        case .insufficientDiskSpace(let required, let available):
            let reqMB = max(1, required / (1024 * 1024))
            let availMB = max(0, available / (1024 * 1024))
            return "Not enough free disk space (need ~\(reqMB) MB, \(availMB) MB available)."
        case .httpError(let file, let code):
            return "FastDL server returned HTTP \(code) for \(file)."
        case .redirectBlocked(let file, let reason):
            return "Blocked unsafe FastDL redirect for \(file): \(reason)"
        case .networkError(let file, let detail):
            return "Download failed for \(file): \(detail)"
        case .crcMismatch(let file, let expected, let actual):
            return "Integrity check failed for \(file) (expected CRC32 \(expected), got \(actual))."
        case .hashMismatch(let file, let detail):
            return "Integrity check failed for \(file): \(detail)"
        case .ioError(let file, let detail):
            return "Could not save \(file): \(detail)"
        case .cancelled:
            return "Download cancelled."
        }
    }
}

// MARK: - CRC-32 Utility (Hardware-Accelerated zlib IEEE CRC-32)

enum PlutoniumCRC32 {
    nonisolated static func compute(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw -> UInt32 in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            var acc: uLong = zlib.crc32(0, nil, 0)
            var offset = 0
            let total = raw.count
            let chunkLimit = 1 << 24 // 16 MiB slices fit well inside uInt
            while offset < total {
                let len = min(chunkLimit, total - offset)
                acc = zlib.crc32(acc, base.advanced(by: offset), uInt(len))
                offset += len
            }
            return UInt32(truncatingIfNeeded: acc)
        }
    }

    nonisolated static func update(_ current: UInt32, with data: Data) -> UInt32 {
        guard !data.isEmpty else { return current }
        return data.withUnsafeBytes { raw -> UInt32 in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return current }
            var acc = uLong(current)
            var offset = 0
            let total = raw.count
            let chunkLimit = 1 << 24
            while offset < total {
                let len = min(chunkLimit, total - offset)
                acc = zlib.crc32(acc, base.advanced(by: offset), uInt(len))
                offset += len
            }
            return UInt32(truncatingIfNeeded: acc)
        }
    }

    /// Computes IEEE CRC-32 of a regular non-symlink file on disk using streaming 256 KiB reads.
    /// Returns `nil` if the file does not exist, is a symlink/directory, or cannot be read.
    nonisolated static func fileCRC32(at url: URL) -> UInt32? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard Darwin.fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            return nil
        }

        let bufSize = 262_144
        var buffer = [UInt8](repeating: 0, count: bufSize)
        var acc: uLong = zlib.crc32(0, nil, 0)
        while true {
            let n = buffer.withUnsafeMutableBytes { ptr -> ssize_t in
                Darwin.read(fd, ptr.baseAddress, bufSize)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            buffer.withUnsafeBytes { raw in
                if let base = raw.bindMemory(to: Bytef.self).baseAddress {
                    acc = zlib.crc32(acc, base, uInt(n))
                }
            }
        }
        return UInt32(truncatingIfNeeded: acc)
    }
}

// MARK: - Protocol Parser

enum PlutoniumFastDLParser {
    /// Quake 3 / Call of Duty `COM_Parse`-compatible tokenizer.
    /// Backslashes inside quoted tokens are preserved literally (live Plutonium T4 servers
    /// can emit `"mods\mp_infected_munnopoly"`).
    nonisolated static func tokenizeQ3(_ text: String) -> [String] {
        let bytes = Array(text.utf8)
        let count = bytes.count
        var tokens: [String] = []
        var i = 0

        while i < count {
            while i < count && (bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0D || bytes[i] == 0x0A || bytes[i] == 0x00) {
                i += 1
            }
            if i >= count { break }

            if bytes[i] == 0x22 { // '"'
                i += 1
                let start = i
                while i < count && bytes[i] != 0x22 && bytes[i] != 0x00 {
                    i += 1
                }
                tokens.append(String(decoding: bytes[start..<i], as: UTF8.self))
                if i < count && bytes[i] == 0x22 { i += 1 }
            } else {
                let start = i
                while i < count && bytes[i] != 0x20 && bytes[i] != 0x09 && bytes[i] != 0x0D && bytes[i] != 0x0A && bytes[i] != 0x00 {
                    i += 1
                }
                tokens.append(String(decoding: bytes[start..<i], as: UTF8.self))
            }
        }
        return tokens
    }

    /// Parses a raw `\xFF\xFF\xFF\xFFmoddl_list_r ...` UDP packet.
    /// Returns `nil` if the header is missing or the packet is structurally malformed/truncated.
    nonisolated static func parseModDLListResponse(_ data: Data) -> PlutoniumModManifest? {
        let prefix = Data([0xFF, 0xFF, 0xFF, 0xFF]) + Data("moddl_list_r".utf8)
        guard data.count >= prefix.count, data.starts(with: prefix) else { return nil }
        if data.count > prefix.count {
            let nextByte = data[prefix.count]
            guard nextByte == 0x20 || nextByte == 0x09 || nextByte == 0x0A || nextByte == 0x0D || nextByte == 0x00 else {
                return nil
            }
        }

        let bodyData = data.dropFirst(prefix.count)
        let body = String(decoding: bodyData, as: UTF8.self)
        let tokens = tokenizeQ3(body)
        guard tokens.count >= 3,
              let fileCount = Int(tokens[2]),
              fileCount >= 0 else { return nil }

        let expectedEnd = 3 + fileCount * 2
        guard tokens.count >= expectedEnd else { return nil }

        let rawBaseURL = tokens[0].trimmingCharacters(in: .whitespacesAndNewlines)
        let rawFsGame = tokens[1]
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        var files: [PlutoniumFastDLFileEntry] = []
        files.reserveCapacity(fileCount)
        var idx = 3
        for _ in 0..<fileCount {
            let rawPath = tokens[idx]
            guard let crc = UInt32(tokens[idx + 1]) else { return nil }
            files.append(PlutoniumFastDLFileEntry(relativePath: rawPath, expectedCRC32: crc))
            idx += 2
        }

        var trailingFlag: Int? = nil
        if tokens.count > expectedEnd {
            trailingFlag = Int(tokens[expectedEnd])
        }

        return PlutoniumModManifest(
            baseURLString: rawBaseURL,
            fsGame: rawFsGame,
            files: files,
            trailingFlag: trailingFlag
        )
    }

    /// Parses `\xFF\xFF\xFF\xFFinfoResponse\n\k\v...` or `\xFF\xFF\xFF\xFFstatusResponse\n\k\v...`.
    nonisolated static func parseInfoOrStatusResponse(_ data: Data) -> (kind: String, kv: [String: String])? {
        let header = Data([0xFF, 0xFF, 0xFF, 0xFF])
        guard data.starts(with: header),
              let firstNewline = data.firstIndex(of: 0x0A) else { return nil }

        let kind = String(decoding: data[4..<firstNewline], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard kind.hasPrefix("infoResponse") || kind.hasPrefix("statusResponse") else { return nil }

        let rest = data[(firstNewline + 1)...]
        let kvSlice: Data.SubSequence
        if let secondNewline = rest.firstIndex(of: 0x0A) {
            kvSlice = rest[..<secondNewline]
        } else {
            kvSlice = rest
        }

        var payload = String(decoding: kvSlice, as: UTF8.self)
        if let nul = payload.firstIndex(of: "\0") {
            payload = String(payload[..<nul])
        }
        let trimmed = payload.hasPrefix("\\") ? String(payload.dropFirst()) : payload
        let parts = trimmed.split(separator: "\\", omittingEmptySubsequences: false)
        var kv: [String: String] = [:]
        var idx = 0
        while idx + 1 < parts.count {
            let key = parts[idx].lowercased()
            if !key.isEmpty {
                kv[key] = String(parts[idx + 1])
            }
            idx += 2
        }
        return (kind, kv)
    }

    /// Extracts a validated mod `fs_game` (e.g. `mods/mp_gunfight`) from Plutonium API `codInfo`
    /// strings such as `\mod\mods/mp_gunfight\rounds\0\aimassist\1` or `mod\\rounds\1`.
    nonisolated static func parseCodInfoMod(_ codInfo: String?) -> String? {
        guard let codInfo, !codInfo.isEmpty else { return nil }
        let trimmed = codInfo.hasPrefix("\\") ? String(codInfo.dropFirst()) : codInfo
        let parts = trimmed.split(separator: "\\", omittingEmptySubsequences: false)
        var idx = 0
        while idx + 1 < parts.count {
            if parts[idx].lowercased() == "mod" {
                let candidate = String(parts[idx + 1]).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.isEmpty else { return nil }
                if let valid = PlutoniumFastDLValidator.validateFsGame(candidate), !valid.isEmpty {
                    return valid
                }
                return nil
            }
            idx += 2
        }
        return nil
    }
}

// MARK: - Strict Security Validator

enum PlutoniumFastDLValidator {
    static let maxFileCount = 256
    static let maxSingleFileBytes: Int64 = 2 * 1024 * 1024 * 1024
    static let maxTotalDownloadBytes: Int64 = 8 * 1024 * 1024 * 1024
    static let minFreeSpaceHeadroomBytes: Int64 = 1 * 1024 * 1024 * 1024

    static let allowedExtensions: Set<String> = [
        "ff", "iwd", "iwi", "arena", "sabl", "sabs", "ipak", "bik"
    ]
    static let allowedExactJSONNames: Set<String> = ["mod.json"]

    private static let forbiddenPathScalars = CharacterSet(charactersIn: ":*?\"<>|")

    nonisolated private static func hasControlCharacters(_ s: String) -> Bool {
        for scalar in s.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { return true }
        }
        return false
    }

    /// Validates `fs_game` for Plutonium mods.
    /// Empty string is valid (vanilla). Non-empty values must strictly match `mods/<folder>`.
    nonisolated static func validateFsGame(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        guard trimmed.count <= 160,
              !hasControlCharacters(trimmed),
              trimmed.rangeOfCharacter(from: forbiddenPathScalars) == nil else {
            return nil
        }
        let normalized = trimmed
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        guard parts[0].lowercased() == "mods" else { return nil }
        let modName = String(parts[1])
        guard isSafePathComponent(modName) else { return nil }
        return "mods/\(modName)"
    }

    /// Verifies that `fs_game` is accepted by `plutonium-launcher-win32.exe` (`sub_47c240`):
    /// no `+`, quotes, semicolons, `//`, `/*`, backslashes, or control characters.
    nonisolated static func isLauncherSafeFsGame(_ fsGame: String) -> Bool {
        guard let valid = validateFsGame(fsGame), !valid.isEmpty else { return false }
        if valid.contains("+") || valid.contains("\"") || valid.contains("\\") || valid.contains(";") {
            return false
        }
        if valid.contains("//") || valid.contains("/*") {
            return false
        }
        return true
    }

    nonisolated private static func isSafePathComponent(_ component: String) -> Bool {
        guard !component.isEmpty, component.count <= 240 else { return false }
        guard component != "." && component != ".." else { return false }
        guard !component.hasPrefix(".") else { return false }
        guard !component.hasSuffix(".") && !component.hasSuffix(" ") && !component.hasSuffix("\t") else { return false }
        guard !hasControlCharacters(component),
              component.rangeOfCharacter(from: forbiddenPathScalars) == nil else {
            return false
        }
        return true
    }

    /// Validates a server-supplied relative file path from `moddl_list_r`.
    /// Enforces `mods/<mod>/...` (matching `expectedFsGame` when set) or `usermaps/<map>/...`,
    /// strict component safety (no `.`/`..`/empty/dotfiles/drive prefixes), and allowlisted mod extensions.
    nonisolated static func validateRelativeFilePath(_ raw: String, expectedFsGame: String?) -> String? {
        guard !raw.isEmpty, raw.count <= 512, !hasControlCharacters(raw) else { return nil }
        // Reject leading slashes or Windows drive letters before normalization.
        if raw.hasPrefix("/") || raw.hasPrefix("\\") { return nil }
        if raw.count >= 2 {
            let idx1 = raw.index(after: raw.startIndex)
            if raw[idx1] == ":" { return nil }
        }
        guard raw.rangeOfCharacter(from: forbiddenPathScalars) == nil else { return nil }

        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        let rawParts = normalized.split(separator: "/", omittingEmptySubsequences: false)
        guard rawParts.count >= 3 && rawParts.count <= 5 else { return nil }

        let parts = rawParts.map(String.init)
        for part in parts {
            guard isSafePathComponent(part) else { return nil }
        }

        let rootLower = parts[0].lowercased()
        guard rootLower == "mods" || rootLower == "usermaps" else { return nil }

        if rootLower == "mods", let expectedFsGame, !expectedFsGame.isEmpty {
            guard let validFsGame = validateFsGame(expectedFsGame), !validFsGame.isEmpty else { return nil }
            let expectedMod = String(validFsGame.split(separator: "/")[1])
            guard parts[1].lowercased() == expectedMod.lowercased() else { return nil }
        }

        let fileName = parts[parts.count - 1]
        let lowerFile = fileName.lowercased()
        guard let dot = lowerFile.lastIndex(of: ".") else { return nil }
        let ext = String(lowerFile[lowerFile.index(after: dot)...])
        if ext == "json" {
            guard allowedExactJSONNames.contains(lowerFile) else { return nil }
        } else {
            guard allowedExtensions.contains(ext) else { return nil }
        }

        var canonicalParts = parts
        canonicalParts[0] = rootLower
        return canonicalParts.joined(separator: "/")
    }

    /// Validates an entire parsed manifest against security rules and deduplicates entries.
    nonisolated static func validateManifest(
        _ raw: PlutoniumModManifest,
        serverIP: String
    ) -> Result<(manifest: PlutoniumModManifest, baseURL: URL?), PlutoniumFastDLError> {
        guard raw.files.count <= maxFileCount else {
            return .failure(.tooManyFiles(raw.files.count))
        }
        guard let validFsGame = validateFsGame(raw.fsGame) else {
            return .failure(.unsafePath(raw.fsGame))
        }
        if raw.files.isEmpty {
            let clean = PlutoniumModManifest(
                baseURLString: raw.baseURLString,
                fsGame: validFsGame,
                files: [],
                trailingFlag: raw.trailingFlag
            )
            return .success((clean, nil))
        }
        guard let baseURL = validateFastDLURL(raw.baseURLString, serverIP: serverIP) else {
            return .failure(.invalidBaseURL(raw.baseURLString.isEmpty ? "empty sv_wwwBaseURL" : raw.baseURLString))
        }

        var validatedFiles: [PlutoniumFastDLFileEntry] = []
        validatedFiles.reserveCapacity(raw.files.count)
        var seenLowerPaths = Set<String>()
        for entry in raw.files {
            guard let cleanPath = validateRelativeFilePath(entry.relativePath, expectedFsGame: validFsGame) else {
                return .failure(.unsafePath(entry.relativePath))
            }
            let dedupKey = cleanPath.lowercased()
            if seenLowerPaths.insert(dedupKey).inserted {
                validatedFiles.append(PlutoniumFastDLFileEntry(relativePath: cleanPath, expectedCRC32: entry.expectedCRC32))
            }
        }

        let clean = PlutoniumModManifest(
            baseURLString: baseURL.absoluteString,
            fsGame: validFsGame,
            files: validatedFiles,
            trailingFlag: raw.trailingFlag
        )
        return .success((clean, baseURL))
    }

    /// Parses an IPv4 dotted quad to host-order UInt32.
    nonisolated static func parseIPv4(_ host: String) -> UInt32? {
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4 else { return nil }
        var ip: UInt32 = 0
        for octet in octets {
            guard !octet.isEmpty,
                  octet.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let val = UInt32(octet), val <= 255 else { return nil }
            ip = (ip << 8) | val
        }
        return ip
    }

    /// True if IPv4 address is globally routable (not loopback, RFC1918 private, link-local, CGNAT, multicast, or unspecified).
    nonisolated static func isPublicIPv4(_ ip: UInt32) -> Bool {
        let a = (ip >> 24) & 0xFF
        let b = (ip >> 16) & 0xFF
        if a == 0 { return false }                         // 0.0.0.0/8
        if a == 10 { return false }                        // 10.0.0.0/8
        if a == 100 && (b >= 64 && b <= 127) { return false } // 100.64.0.0/10 CGNAT
        if a == 127 { return false }                       // 127.0.0.0/8 loopback
        if a == 169 && b == 254 { return false }           // 169.254.0.0/16 link-local
        if a == 172 && (b >= 16 && b <= 31) { return false } // 172.16.0.0/12
        if a == 192 && b == 168 { return false }           // 192.168.0.0/16
        if a >= 224 { return false }                       // multicast / reserved
        return true
    }

    nonisolated private static func isPublicIPv6(_ addr: in6_addr) -> Bool {
        var copy = addr
        let bytes: [UInt8] = withUnsafeBytes(of: &copy) { Array($0) }
        guard bytes.count == 16 else { return false }
        // :: (unspecified) and ::1 (loopback)
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && (bytes[15] == 0 || bytes[15] == 1) { return false }
        // ::ffff:0:0/96 IPv4-mapped
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            let v4 = (UInt32(bytes[12]) << 24) | (UInt32(bytes[13]) << 16) | (UInt32(bytes[14]) << 8) | UInt32(bytes[15])
            return isPublicIPv4(v4)
        }
        // fc00::/7 unique local, fe80::/10 link-local, ff00::/8 multicast
        if (bytes[0] & 0xFE) == 0xFC { return false }
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        if bytes[0] == 0xFF { return false }
        return true
    }

    /// Validates a FastDL base or redirect URL.
    /// Allows `http`/`https` only, rejects credentials/control chars, and blocks SSRF to loopback/private
    /// destinations whenever the game server itself is on a public Internet IP.
    nonisolated static func validateFastDLURL(_ rawURL: String, serverIP: String) -> URL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 2048, !hasControlCharacters(trimmed) else { return nil }
        guard let comps = URLComponents(string: trimmed),
              let scheme = comps.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              comps.user == nil, comps.password == nil,
              let host = comps.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty else {
            return nil
        }
        if let port = comps.port, !(1...65535).contains(port) { return nil }

        let serverIsPublic = parseIPv4(serverIP).map(isPublicIPv4) ?? true
        if serverIsPublic {
            let lowerHost = host.lowercased()
            if lowerHost == "localhost" || lowerHost.hasSuffix(".localhost") || lowerHost.hasSuffix(".local") {
                return nil
            }
            if let literalV4 = parseIPv4(lowerHost) {
                guard isPublicIPv4(literalV4) else { return nil }
            } else {
                var v6 = in6_addr()
                let unbracketed = lowerHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
                if inet_pton(AF_INET6, unbracketed, &v6) == 1 {
                    guard isPublicIPv6(v6) else { return nil }
                }
            }
        }
        return comps.url
    }

    /// DNS-level SSRF check for hostnames (called on a background thread before connecting or following redirects).
    nonisolated static func verifyResolvedHostAllowed(_ url: URL, serverIP: String) -> Bool {
        let serverIsPublic = parseIPv4(serverIP).map(isPublicIPv4) ?? true
        guard serverIsPublic, let host = url.host, !host.isEmpty else { return true }
        let unbracketed = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let literalV4 = parseIPv4(unbracketed) {
            return isPublicIPv4(literalV4)
        }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(unbracketed, nil, &hints, &res) == 0, let first = res else {
            // Let URLSession report DNS errors naturally if resolution fails.
            return true
        }
        defer { freeaddrinfo(res) }
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let node = cur {
            if let sa = node.pointee.ai_addr {
                if node.pointee.ai_family == AF_INET {
                    let sin = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                    let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
                    if !isPublicIPv4(ip) { return false }
                } else if node.pointee.ai_family == AF_INET6 {
                    let sin6 = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                    if !isPublicIPv6(sin6.sin6_addr) { return false }
                }
            }
            cur = node.pointee.ai_next
        }
        return true
    }

    /// Joins `baseURL` and a validated `relativePath` with proper per-segment RFC 3986 percent-encoding.
    nonisolated static func buildDownloadURL(baseURL: URL, relativePath: String) -> URL? {
        guard let validRel = validateRelativeFilePath(relativePath, expectedFsGame: nil) else { return nil }
        var url = baseURL
        for component in validRel.split(separator: "/") {
            url.appendPathComponent(String(component), isDirectory: false)
        }
        guard url.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              url.host?.lowercased() == baseURL.host?.lowercased(),
              url.port == baseURL.port else {
            return nil
        }
        return url
    }

    /// Resolves and verifies that a validated relative path stays strictly inside `storageGameRoot`
    /// and does not traverse any symbolic link on disk.
    nonisolated static func safeDestinationURL(storageGameRoot: URL, relativePath: String) throws -> URL {
        guard let validRel = validateRelativeFilePath(relativePath, expectedFsGame: nil) else {
            throw PlutoniumFastDLError.unsafePath(relativePath)
        }
        let canonicalRoot = storageGameRoot.standardizedFileURL.resolvingSymlinksInPath()
        var current = canonicalRoot
        let components = validRel.split(separator: "/").map(String.init)
        for (index, comp) in components.enumerated() {
            current = current.appendingPathComponent(comp, isDirectory: index < components.count - 1)
            var st = stat()
            if Darwin.lstat(current.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw PlutoniumFastDLError.symlinkDetected(validRel)
                }
                if index < components.count - 1 && (st.st_mode & S_IFMT) != S_IFDIR {
                    throw PlutoniumFastDLError.ioError(file: validRel, detail: "Parent path is not a directory.")
                }
            }
        }
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard current.standardizedFileURL.path.hasPrefix(rootPrefix) else {
            throw PlutoniumFastDLError.unsafePath(relativePath)
        }
        return current
    }

    /// Creates parent directories component-by-component while rejecting any symlink along the chain.
    nonisolated static func ensureSafeParentDirectory(storageGameRoot: URL, relativePath: String) throws -> URL {
        let dest = try safeDestinationURL(storageGameRoot: storageGameRoot, relativePath: relativePath)
        let canonicalRoot = storageGameRoot.standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: canonicalRoot, withIntermediateDirectories: true)

        let components = relativePath.split(separator: "/").map(String.init)
        var current = canonicalRoot
        for comp in components.dropLast() {
            current = current.appendingPathComponent(comp, isDirectory: true)
            var st = stat()
            if Darwin.lstat(current.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw PlutoniumFastDLError.symlinkDetected(relativePath)
                }
                guard (st.st_mode & S_IFMT) == S_IFDIR else {
                    throw PlutoniumFastDLError.ioError(file: relativePath, detail: "Parent path is not a directory.")
                }
            } else {
                do {
                    try FileManager.default.createDirectory(at: current, withIntermediateDirectories: false)
                } catch {
                    // Concurrent FastDL workers may create the same parent directory simultaneously:
                    // re-lstat and verify it is a real non-symlink directory before failing.
                    var retrySt = stat()
                    guard Darwin.lstat(current.path, &retrySt) == 0,
                          (retrySt.st_mode & S_IFMT) == S_IFDIR else {
                        if Darwin.lstat(current.path, &retrySt) == 0 && (retrySt.st_mode & S_IFMT) == S_IFLNK {
                            throw PlutoniumFastDLError.symlinkDetected(relativePath)
                        }
                        throw error
                    }
                }
            }
        }
        // Re-verify final destination has not become a symlink.
        var destSt = stat()
        if Darwin.lstat(dest.path, &destSt) == 0 && (destSt.st_mode & S_IFMT) == S_IFLNK {
            throw PlutoniumFastDLError.symlinkDetected(relativePath)
        }
        return dest
    }
}

// MARK: - OOB UDP Prober

enum PlutoniumOOBClient {
    /// Probes a Plutonium server over UDP using standard `getinfo`, `getstatus`, and `moddl_list`
    /// OOB packets, with automatic retry handling for `safe_probe_bounce` and packet loss.
    nonisolated static func probeServer(
        address: String,
        apiModHint: String? = nil,
        timeoutPerAttempt: TimeInterval = 0.90
    ) async -> PlutoniumServerProbeResult {
        guard let validAddr = LivePlayersParser.validatedConnectAddress(address) else {
            return PlutoniumServerProbeResult(
                address: address, hostname: nil, mapRaw: nil, gametypeRaw: nil,
                isZombiesHint: nil, infoFsGame: nil, manifest: nil,
                status: .probeUnavailable("Invalid IPv4:port address."), attempts: 0
            )
        }
        return await Task.detached(priority: .userInitiated) {
            probeServerSync(address: validAddr, apiModHint: apiModHint, timeoutPerAttempt: timeoutPerAttempt)
        }.value
    }

    nonisolated private static func probeServerSync(
        address: String,
        apiModHint: String?,
        timeoutPerAttempt: TimeInterval
    ) -> PlutoniumServerProbeResult {
        let parts = address.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let ip = PlutoniumFastDLValidator.parseIPv4(String(parts[0])),
              let port = UInt16(parts[1]) else {
            return PlutoniumServerProbeResult(
                address: address, hostname: nil, mapRaw: nil, gametypeRaw: nil,
                isZombiesHint: nil, infoFsGame: nil, manifest: nil,
                status: .probeUnavailable("Invalid IPv4:port address."), attempts: 0
            )
        }
        let ipStr = String(parts[0])
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else {
            return PlutoniumServerProbeResult(
                address: address, hostname: nil, mapRaw: nil, gametypeRaw: nil,
                isZombiesHint: nil, infoFsGame: nil, manifest: nil,
                status: .probeUnavailable("Could not open UDP socket."), attempts: 0
            )
        }
        defer { Darwin.close(fd) }

        let fl = fcntl(fd, F_GETFL, 0)
        if fl >= 0 { _ = fcntl(fd, F_SETFL, fl | O_NONBLOCK) }
        var rcvBuf: Int32 = 262_144
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))

        var dst = sockaddr_in()
        dst.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        dst.sin_family = sa_family_t(AF_INET)
        dst.sin_port = port.bigEndian
        dst.sin_addr = in_addr(s_addr: ip.bigEndian)

        let oobPrefix = Data([0xFF, 0xFF, 0xFF, 0xFF])
        let pktGetInfo = oobPrefix + Data("getinfo sil".utf8)
        let pktGetStatus = oobPrefix + Data("getstatus".utf8)
        let pktModDL = oobPrefix + Data("moddl_list".utf8)

        func sendPacket(_ data: Data) {
            _ = data.withUnsafeBytes { buf -> ssize_t in
                withUnsafePointer(to: &dst) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        sendto(fd, buf.baseAddress, buf.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }

        var infoKV: [String: String] = [:]
        var statusKV: [String: String] = [:]
        var bestManifest: PlutoniumModManifest? = nil
        var recvBuf = [UInt8](repeating: 0, count: 65_535)
        var attempts = 0

        func drainUntil(deadline: CFAbsoluteTime, settleAfterModDL: TimeInterval?) {
            var effectiveDeadline = deadline
            while !Task.isCancelled {
                let now = CFAbsoluteTimeGetCurrent()
                let remMs = Int32((effectiveDeadline - now) * 1000.0)
                if remMs <= 0 { break }
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if Darwin.poll(&pfd, 1, min(remMs, 100)) <= 0 { continue }
                while true {
                    var from = sockaddr_in()
                    var fromLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                    let n = withUnsafeMutablePointer(to: &from) { ptr in
                        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            recvfrom(fd, &recvBuf, recvBuf.count, 0, sa, &fromLen)
                        }
                    }
                    if n <= 0 { break }
                    let fromIP = UInt32(bigEndian: from.sin_addr.s_addr)
                    let fromPort = UInt16(bigEndian: from.sin_port)
                    guard fromIP == ip && fromPort == port else { continue }

                    let pkt = Data(recvBuf[0..<n])
                    if let parsedMod = PlutoniumFastDLParser.parseModDLListResponse(pkt) {
                        // Prefer a non-empty manifest over a prior bounced empty response.
                        if bestManifest == nil || (!parsedMod.isVanilla && (bestManifest?.isVanilla ?? true)) {
                            bestManifest = parsedMod
                        }
                        if let settle = settleAfterModDL {
                            let settleDeadline = CFAbsoluteTimeGetCurrent() + settle
                            if settleDeadline < effectiveDeadline {
                                effectiveDeadline = settleDeadline
                            }
                        }
                    } else if let parsedInfo = PlutoniumFastDLParser.parseInfoOrStatusResponse(pkt) {
                        if parsedInfo.kind.hasPrefix("infoResponse") {
                            for (k, v) in parsedInfo.kv { infoKV[k] = v }
                        } else {
                            for (k, v) in parsedInfo.kv { statusKV[k] = v }
                        }
                    }
                }
            }
        }

        // Attempt 1: query getinfo, getstatus, and moddl_list together.
        attempts = 1
        sendPacket(pktGetInfo)
        sendPacket(pktGetStatus)
        sendPacket(pktModDL)
        drainUntil(deadline: CFAbsoluteTimeGetCurrent() + timeoutPerAttempt, settleAfterModDL: 0.14)

        func extractInfoFsGame() -> String? {
            for candidate in [infoKV["game"], statusKV["fs_game"]] {
                if let c = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty,
                   let valid = PlutoniumFastDLValidator.validateFsGame(c), !valid.isEmpty {
                    return valid
                }
            }
            return nil
        }

        // Retry moddl_list if unanswered OR if first reply bounced empty while mod indicators exist
        // (handles safe_probe_bounce and UDP loss cleanly without hanging).
        let retryDelaysUs: [useconds_t] = [120_000, 260_000]
        for delayUs in retryDelaysUs {
            if Task.isCancelled { break }
            let haveModFiles = !(bestManifest?.files.isEmpty ?? true)
            let haveFsGame = !(bestManifest?.fsGame.isEmpty ?? true)
            if haveModFiles || haveFsGame { break }

            let infoMod = extractInfoFsGame()
            let hasModHint = (infoMod != nil)
                || (apiModHint != nil && !(apiModHint?.isEmpty ?? true))
                || (infoKV["mod"] == "1")
                || !(bestManifest?.baseURLString.isEmpty ?? true)

            // Always perform 1 quick bounce-check retry when Attempt 1 returned an empty manifest
            // (handles safe_probe_bounce even on manual IP:port joins where getinfo/getstatus are disabled).
            // Only perform a 3rd attempt when the server did not reply yet or explicit mod hints exist.
            if bestManifest != nil && !hasModHint && attempts >= 2 { break }

            usleep(delayUs)
            attempts += 1
            sendPacket(pktModDL)
            let retryTimeout = (bestManifest != nil && !hasModHint)
                ? min(0.40, timeoutPerAttempt)
                : min(0.75, timeoutPerAttempt)
            drainUntil(
                deadline: CFAbsoluteTimeGetCurrent() + retryTimeout,
                settleAfterModDL: 0.04
            )
        }

        let rawHost = infoKV["hostname"] ?? statusKV["sv_hostname"]
        let cleanHost = rawHost.map { LivePlayersParser.stripColorCodes($0) }.flatMap { $0.isEmpty ? nil : $0 }
        let mapRaw = (infoKV["mapname"] ?? statusKV["mapname"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let gtRaw = (infoKV["gametype"] ?? statusKV["g_gametype"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let gameName = (statusKV["gamename"] ?? "").uppercased()
        let isZombies: Bool? = {
            if gameName.contains("SP") || gameName.contains("ZM") { return true }
            if gameName.contains("MP") { return false }
            let m = (mapRaw ?? "").lowercased()
            let g = (gtRaw ?? "").lowercased()
            if m.hasPrefix("zm_") || m.hasPrefix("zombie_") || m.hasPrefix("nazi_zombie_") || g == "zom" || g == "zclassic" || g == "zstandard" || g == "cmp" {
                return true
            }
            if !m.isEmpty { return false }
            return nil
        }()
        let infoFsGame = extractInfoFsGame()

        guard let rawManifest = bestManifest else {
            return PlutoniumServerProbeResult(
                address: address, hostname: cleanHost, mapRaw: mapRaw, gametypeRaw: gtRaw,
                isZombiesHint: isZombies, infoFsGame: infoFsGame, manifest: nil,
                status: .probeUnavailable("Server did not answer moddl_list (normal for Black Ops MP or firewalled hosts)."),
                attempts: attempts
            )
        }

        switch PlutoniumFastDLValidator.validateManifest(rawManifest, serverIP: ipStr) {
        case .failure(let err):
            return PlutoniumServerProbeResult(
                address: address, hostname: cleanHost, mapRaw: mapRaw, gametypeRaw: gtRaw,
                isZombiesHint: isZombies, infoFsGame: infoFsGame, manifest: nil,
                status: .manifestRejected(err.localizedDescription), attempts: attempts
            )
        case .success(let validated):
            let finalStatus: PlutoniumProbeStatus = validated.manifest.isVanilla ? .vanilla : .modded
            return PlutoniumServerProbeResult(
                address: address, hostname: cleanHost, mapRaw: mapRaw, gametypeRaw: gtRaw,
                isZombiesHint: isZombies, infoFsGame: infoFsGame, manifest: validated.manifest,
                status: finalStatus, attempts: attempts
            )
        }
    }
}

// MARK: - Parallel Streaming Downloader (URLSession + Atomic Replace)

final class PlutoniumFastDLDownloader: NSObject, URLSessionDataDelegate, FastDLCancellable, @unchecked Sendable {
    static let maxConcurrentDownloads = 6
    static let maxRedirects = 5

    private struct ActiveTransfer {
        let entry: PlutoniumFastDLFileEntry
        let tempURL: URL
        let fileHandle: FileHandle
        var crc: UInt32
        var receivedBytes: Int64
        var expectedBytes: Int64
        var statusCode: Int
        var redirectCount: Int
        var failure: PlutoniumFastDLError?
        let continuation: CheckedContinuation<UInt32, Error>
    }

    private let serverIP: String
    private let storageGameRoot: URL
    private let lock = NSLock()
    private var transfers: [Int: ActiveTransfer] = [:]
    private var session: URLSession!

    private var serverName: String = ""
    private var address: String = ""
    private var fsGame: String = ""
    private var totalManifestFiles: Int = 0
    private var verifiedFiles: Int = 0
    private var skippedFiles: Int = 0
    private var totalDownloadFiles: Int = 0
    private var completedDownloadFiles: Int = 0
    private var totalDownloadedBytes: Int64 = 0
    private var totalExpectedBytes: Int64 = 0
    private var currentFile: String = ""
    private var cancelledFlag = false

    private var speedWindowStart: CFAbsoluteTime = 0
    private var speedWindowBytes: Int64 = 0
    private var smoothedBytesPerSec: Double = 0
    private var lastProgressEmit: CFAbsoluteTime = 0
    private var progressHandler: (@Sendable (PlutoniumFastDLProgress) -> Void)?

    init(serverIP: String, storageGameRoot: URL) {
        self.serverIP = serverIP
        self.storageGameRoot = storageGameRoot
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpMaximumConnectionsPerHost = Self.maxConcurrentDownloads
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 600
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpAdditionalHeaders = ["User-Agent": "Siliconium-FastDL/1.0"]
        cfg.urlCache = nil
        let queue = OperationQueue()
        queue.name = "io.github.siliconium.plutonium-fastdl"
        queue.maxConcurrentOperationCount = Self.maxConcurrentDownloads + 2
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
    }

    deinit {
        session?.invalidateAndCancel()
    }

    func cancel() {
        lock.lock()
        cancelledFlag = true
        let pending = transfers
        transfers.removeAll()
        lock.unlock()

        session.invalidateAndCancel()
        for (_, t) in pending {
            try? t.fileHandle.close()
            try? FileManager.default.removeItem(at: t.tempURL)
            t.continuation.resume(throwing: PlutoniumFastDLError.cancelled)
        }
        Self.cleanupTempDirectory(in: storageGameRoot)
    }

    nonisolated static func tempDirectoryURL(in storageGameRoot: URL) -> URL {
        storageGameRoot
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .appendingPathComponent(".siliconium-fastdl-tmp", isDirectory: true)
    }

    nonisolated static func cleanupTempDirectory(in storageGameRoot: URL) {
        let dir = tempDirectoryURL(in: storageGameRoot)
        var st = stat()
        if Darwin.lstat(dir.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Synchronizes all files listed in `manifest` into `storageGameRoot`.
    /// Verifies existing files via CRC-32 first, downloads only missing/outdated files in parallel,
    /// verifies every downloaded file's CRC-32 before atomic rename, and cleans up temp staging.
    func sync(
        manifest: PlutoniumModManifest,
        serverName: String,
        address: String,
        onProgress: @escaping @Sendable (PlutoniumFastDLProgress) -> Void
    ) async throws -> (downloadedCount: Int, skippedCount: Int, downloadedBytes: Int64) {
        defer {
            Self.cleanupTempDirectory(in: storageGameRoot)
            session.finishTasksAndInvalidate()
        }

        let validated: (manifest: PlutoniumModManifest, baseURL: URL?)
        switch PlutoniumFastDLValidator.validateManifest(manifest, serverIP: serverIP) {
        case .failure(let err): throw err
        case .success(let v): validated = v
        }

        let cleanManifest = validated.manifest
        lock.withLock {
            self.serverName = serverName
            self.address = address
            self.fsGame = cleanManifest.fsGame
            self.totalManifestFiles = cleanManifest.files.count
            self.verifiedFiles = 0
            self.skippedFiles = 0
            self.totalDownloadFiles = 0
            self.completedDownloadFiles = 0
            self.totalDownloadedBytes = 0
            self.totalExpectedBytes = 0
            self.currentFile = ""
            self.speedWindowStart = CFAbsoluteTimeGetCurrent()
            self.speedWindowBytes = 0
            self.smoothedBytesPerSec = 0
            self.progressHandler = onProgress
        }

        if cleanManifest.files.isEmpty {
            emitProgress(phase: .ready, message: "No mod files required.", force: true)
            return (0, 0, 0)
        }

        guard let baseURL = validated.baseURL else {
            throw PlutoniumFastDLError.invalidBaseURL("Missing FastDL base URL.")
        }

        // DNS-level SSRF check before any HTTP requests.
        guard PlutoniumFastDLValidator.verifyResolvedHostAllowed(baseURL, serverIP: serverIP) else {
            throw PlutoniumFastDLError.invalidBaseURL("FastDL host resolves to a restricted local/private address.")
        }

        // Sweep any leftover staging directory from an earlier interrupted run.
        Self.cleanupTempDirectory(in: storageGameRoot)

        // Phase 1: Check existing local files with streaming IEEE CRC-32.
        emitProgress(phase: .verifying, message: "Checking local mod files…", force: true)
        var missing: [PlutoniumFastDLFileEntry] = []
        var skipped = 0
        for entry in cleanManifest.files {
            try checkCancelled()
            let dest = try PlutoniumFastDLValidator.safeDestinationURL(
                storageGameRoot: storageGameRoot,
                relativePath: entry.relativePath
            )
            let fileLabel = (entry.relativePath as NSString).lastPathComponent
            if let localCRC = PlutoniumCRC32.fileCRC32(at: dest), localCRC == entry.expectedCRC32 {
                skipped += 1
            } else {
                missing.append(entry)
            }
            let verifiedNow: Int = lock.withLock {
                verifiedFiles += 1
                skippedFiles = skipped
                currentFile = fileLabel
                return verifiedFiles
            }
            emitProgress(
                phase: .verifying,
                message: "Verified \(verifiedNow) of \(cleanManifest.files.count) files…",
                force: false
            )
        }

        if missing.isEmpty {
            emitProgress(phase: .ready, message: "All \(skipped) mod files verified on disk.", force: true)
            return (0, skipped, 0)
        }

        // Ensure staging directory exists on the same volume as storageGameRoot for atomic rename(2).
        let canonicalRoot = storageGameRoot.standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: canonicalRoot, withIntermediateDirectories: true)
        try checkFreeDiskSpace(requiredBytes: 0, at: canonicalRoot)

        let tempDir = Self.tempDirectoryURL(in: canonicalRoot)
        try FileManager.default.createDirectory(
            at: tempDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        lock.withLock {
            totalDownloadFiles = missing.count
            speedWindowStart = CFAbsoluteTimeGetCurrent()
            speedWindowBytes = 0
            smoothedBytesPerSec = 0
        }
        emitProgress(
            phase: .downloading,
            message: "Downloading \(missing.count) mod file\(missing.count == 1 ? "" : "s")…",
            force: true
        )

        // Phase 2: Bounded parallel download with sliding window of up to 6 concurrent transfers.
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            let initialBatch = min(Self.maxConcurrentDownloads, missing.count)
            for _ in 0..<initialBatch {
                let entry = missing[nextIndex]
                nextIndex += 1
                group.addTask {
                    try await self.downloadAndInstall(entry: entry, baseURL: baseURL, tempDir: tempDir)
                }
            }
            while try await group.next() != nil {
                if nextIndex < missing.count {
                    let entry = missing[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        try await self.downloadAndInstall(entry: entry, baseURL: baseURL, tempDir: tempDir)
                    }
                }
            }
        }

        try checkCancelled()
        let finalBytes: Int64 = lock.withLock { totalDownloadedBytes }
        emitProgress(phase: .ready, message: "Mod files ready.", force: true)
        return (missing.count, skipped, finalBytes)
    }

    private func downloadAndInstall(
        entry: PlutoniumFastDLFileEntry,
        baseURL: URL,
        tempDir: URL
    ) async throws {
        guard let url = PlutoniumFastDLValidator.buildDownloadURL(baseURL: baseURL, relativePath: entry.relativePath) else {
            throw PlutoniumFastDLError.unsafePath(entry.relativePath)
        }
        let fileLabel = (entry.relativePath as NSString).lastPathComponent
        var lastError: Error = PlutoniumFastDLError.networkError(file: fileLabel, detail: "Unknown error")

        // Up to 2 attempts per file (retry once on transient HTTP 5xx/network/CRC mismatch with no-cache).
        for attempt in 1...2 {
            try checkCancelled()
            let tempURL = tempDir.appendingPathComponent("\(UUID().uuidString).part", isDirectory: false)
            do {
                let actualCRC = try await streamSingleFile(
                    entry: entry,
                    url: url,
                    tempURL: tempURL,
                    bypassCache: attempt > 1
                )
                guard actualCRC == entry.expectedCRC32 else {
                    try? FileManager.default.removeItem(at: tempURL)
                    lastError = PlutoniumFastDLError.crcMismatch(
                        file: fileLabel,
                        expected: entry.expectedCRC32,
                        actual: actualCRC
                    )
                    if attempt == 1 { continue }
                    throw lastError
                }

                // Atomic move into destination after CRC-32 passes.
                let destURL = try PlutoniumFastDLValidator.ensureSafeParentDirectory(
                    storageGameRoot: storageGameRoot,
                    relativePath: entry.relativePath
                )
                if Darwin.rename(tempURL.path, destURL.path) != 0 {
                    let errStr = String(cString: strerror(errno))
                    try? FileManager.default.removeItem(at: tempURL)
                    throw PlutoniumFastDLError.ioError(file: fileLabel, detail: errStr)
                }

                let (done, total): (Int, Int) = lock.withLock {
                    completedDownloadFiles += 1
                    currentFile = fileLabel
                    return (completedDownloadFiles, totalDownloadFiles)
                }
                emitProgress(
                    phase: .downloading,
                    message: "Downloaded \(done) of \(total) file\(total == 1 ? "" : "s")…",
                    force: true
                )
                return
            } catch let err as PlutoniumFastDLError {
                try? FileManager.default.removeItem(at: tempURL)
                switch err {
                case .cancelled, .unsafePath, .symlinkDetected, .invalidBaseURL,
                     .fileTooLarge, .totalDownloadTooLarge, .insufficientDiskSpace, .redirectBlocked:
                    throw err
                case .httpError(_, let code) where (400...499).contains(code) && code != 408 && code != 429:
                    throw err
                default:
                    lastError = err
                    if attempt == 1 {
                        try? await Task.sleep(for: .milliseconds(350))
                        continue
                    }
                    throw err
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        }
        throw lastError
    }

    private func streamSingleFile(
        entry: PlutoniumFastDLFileEntry,
        url: URL,
        tempURL: URL,
        bypassCache: Bool
    ) async throws -> UInt32 {
        try checkCancelled()
        let fileLabel = (entry.relativePath as NSString).lastPathComponent
        let fd = Darwin.open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw PlutoniumFastDLError.ioError(file: fileLabel, detail: String(cString: strerror(errno)))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if bypassCache {
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt32, Error>) in
                let task = session.dataTask(with: req)
                lock.lock()
                if cancelledFlag {
                    lock.unlock()
                    try? handle.close()
                    try? FileManager.default.removeItem(at: tempURL)
                    cont.resume(throwing: PlutoniumFastDLError.cancelled)
                    return
                }
                transfers[task.taskIdentifier] = ActiveTransfer(
                    entry: entry,
                    tempURL: tempURL,
                    fileHandle: handle,
                    crc: UInt32(truncatingIfNeeded: zlib.crc32(0, nil, 0)),
                    receivedBytes: 0,
                    expectedBytes: 0,
                    statusCode: 0,
                    redirectCount: 0,
                    failure: nil,
                    continuation: cont
                )
                currentFile = fileLabel
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func checkCancelled() throws {
        lock.lock()
        let isCancelled = cancelledFlag
        lock.unlock()
        if isCancelled || Task.isCancelled {
            throw PlutoniumFastDLError.cancelled
        }
    }

    private func checkFreeDiskSpace(requiredBytes: Int64, at url: URL) throws {
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else {
            return
        }
        let avail: Int64? = {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let basic = values.volumeAvailableCapacity {
                return Int64(basic)
            }
            return nil
        }()
        if let avail {
            let needed = requiredBytes + PlutoniumFastDLValidator.minFreeSpaceHeadroomBytes
            if avail < needed {
                throw PlutoniumFastDLError.insufficientDiskSpace(required: needed, available: avail)
            }
        }
    }

    private func emitProgress(phase: PlutoniumFastDLProgress.Phase, message: String, force: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        lock.lock()
        if !force && (now - lastProgressEmit) < 0.10 {
            lock.unlock()
            return
        }
        lastProgressEmit = now
        let dt = now - speedWindowStart
        if dt >= 0.25 {
            let instant = Double(speedWindowBytes) / dt
            smoothedBytesPerSec = smoothedBytesPerSec <= 0
                ? instant
                : (smoothedBytesPerSec * 0.65 + instant * 0.35)
            speedWindowStart = now
            speedWindowBytes = 0
        }
        let snapshot = PlutoniumFastDLProgress(
            phase: phase,
            serverName: serverName,
            address: address,
            fsGame: fsGame,
            totalManifestFiles: totalManifestFiles,
            verifiedFiles: verifiedFiles,
            skippedFiles: skippedFiles,
            totalDownloadFiles: totalDownloadFiles,
            completedDownloadFiles: completedDownloadFiles,
            downloadedBytes: totalDownloadedBytes,
            expectedTotalBytes: totalExpectedBytes,
            bytesPerSecond: smoothedBytesPerSec,
            currentFile: currentFile,
            message: message
        )
        let handler = progressHandler
        lock.unlock()
        handler?(snapshot)
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        guard var transfer = transfers[task.taskIdentifier] else {
            lock.unlock()
            completionHandler(nil)
            return
        }
        let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
        transfer.redirectCount += 1
        if transfer.redirectCount > Self.maxRedirects {
            transfer.failure = .redirectBlocked(file: fileLabel, reason: "Too many redirects.")
            transfers[task.taskIdentifier] = transfer
            lock.unlock()
            completionHandler(nil)
            return
        }
        guard let targetURL = request.url,
              PlutoniumFastDLValidator.validateFastDLURL(targetURL.absoluteString, serverIP: serverIP) != nil else {
            transfer.failure = .redirectBlocked(file: fileLabel, reason: "Invalid or restricted redirect URL.")
            transfers[task.taskIdentifier] = transfer
            lock.unlock()
            completionHandler(nil)
            return
        }
        transfers[task.taskIdentifier] = transfer
        lock.unlock()

        if !PlutoniumFastDLValidator.verifyResolvedHostAllowed(targetURL, serverIP: serverIP) {
            lock.lock()
            if var t = transfers[task.taskIdentifier] {
                t.failure = .redirectBlocked(file: fileLabel, reason: "Redirect host resolves to restricted address.")
                transfers[task.taskIdentifier] = t
            }
            lock.unlock()
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        guard var transfer = transfers[dataTask.taskIdentifier] else {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
        if let http = response as? HTTPURLResponse {
            transfer.statusCode = http.statusCode
            guard http.statusCode == 200 else {
                transfer.failure = .httpError(file: fileLabel, statusCode: http.statusCode)
                transfers[dataTask.taskIdentifier] = transfer
                lock.unlock()
                completionHandler(.cancel)
                return
            }
        }
        let expected = response.expectedContentLength
        if expected > 0 {
            if expected > PlutoniumFastDLValidator.maxSingleFileBytes {
                transfer.failure = .fileTooLarge(fileLabel, expected)
                transfers[dataTask.taskIdentifier] = transfer
                lock.unlock()
                completionHandler(.cancel)
                return
            }
            transfer.expectedBytes = expected
            totalExpectedBytes += expected
            if totalExpectedBytes > PlutoniumFastDLValidator.maxTotalDownloadBytes {
                transfer.failure = .totalDownloadTooLarge(totalExpectedBytes)
                transfers[dataTask.taskIdentifier] = transfer
                lock.unlock()
                completionHandler(.cancel)
                return
            }
        }
        let neededRemaining = max(Int64(0), totalExpectedBytes - totalDownloadedBytes)
        transfers[dataTask.taskIdentifier] = transfer
        lock.unlock()

        do {
            try checkFreeDiskSpace(requiredBytes: neededRemaining, at: storageGameRoot)
        } catch let err as PlutoniumFastDLError {
            lock.lock()
            if var t = transfers[dataTask.taskIdentifier] {
                t.failure = err
                transfers[dataTask.taskIdentifier] = t
            }
            lock.unlock()
            completionHandler(.cancel)
            return
        } catch {}

        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        guard var transfer = transfers[dataTask.taskIdentifier] else {
            lock.unlock()
            dataTask.cancel()
            return
        }
        let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
        let nextFileBytes = transfer.receivedBytes + Int64(data.count)
        let nextTotalBytes = totalDownloadedBytes + Int64(data.count)
        if nextFileBytes > PlutoniumFastDLValidator.maxSingleFileBytes {
            transfer.failure = .fileTooLarge(fileLabel, nextFileBytes)
            transfers[dataTask.taskIdentifier] = transfer
            lock.unlock()
            dataTask.cancel()
            return
        }
        if nextTotalBytes > PlutoniumFastDLValidator.maxTotalDownloadBytes {
            transfer.failure = .totalDownloadTooLarge(nextTotalBytes)
            transfers[dataTask.taskIdentifier] = transfer
            lock.unlock()
            dataTask.cancel()
            return
        }
        let handle = transfer.fileHandle
        let updatedCRC = PlutoniumCRC32.update(transfer.crc, with: data)
        transfer.crc = updatedCRC
        transfer.receivedBytes = nextFileBytes
        totalDownloadedBytes = nextTotalBytes
        speedWindowBytes += Int64(data.count)
        currentFile = fileLabel
        let done = completedDownloadFiles
        let total = totalDownloadFiles
        transfers[dataTask.taskIdentifier] = transfer
        lock.unlock()

        do {
            try handle.write(contentsOf: data)
        } catch {
            lock.lock()
            if var t = transfers[dataTask.taskIdentifier] {
                t.failure = .ioError(file: fileLabel, detail: error.localizedDescription)
                transfers[dataTask.taskIdentifier] = t
            }
            lock.unlock()
            dataTask.cancel()
            return
        }

        emitProgress(
            phase: .downloading,
            message: "Downloading \(min(done + 1, max(1, total))) of \(total) file\(total == 1 ? "" : "s")…",
            force: false
        )
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let transfer = transfers.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        let wasCancelled = cancelledFlag
        lock.unlock()

        let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
        func rollbackFailedTransferBytes() {
            lock.lock()
            totalExpectedBytes = max(0, totalExpectedBytes - transfer.expectedBytes)
            totalDownloadedBytes = max(0, totalDownloadedBytes - transfer.receivedBytes)
            lock.unlock()
        }

        do {
            try transfer.fileHandle.close()
        } catch {
            rollbackFailedTransferBytes()
            transfer.continuation.resume(throwing: PlutoniumFastDLError.ioError(file: fileLabel, detail: error.localizedDescription))
            return
        }

        if let recorded = transfer.failure {
            rollbackFailedTransferBytes()
            transfer.continuation.resume(throwing: recorded)
            return
        }
        if wasCancelled {
            rollbackFailedTransferBytes()
            transfer.continuation.resume(throwing: PlutoniumFastDLError.cancelled)
            return
        }
        if let error {
            rollbackFailedTransferBytes()
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                transfer.continuation.resume(throwing: PlutoniumFastDLError.cancelled)
            } else {
                transfer.continuation.resume(throwing: PlutoniumFastDLError.networkError(file: fileLabel, detail: error.localizedDescription))
            }
            return
        }
        if transfer.statusCode != 0 && transfer.statusCode != 200 {
            rollbackFailedTransferBytes()
            transfer.continuation.resume(throwing: PlutoniumFastDLError.httpError(file: fileLabel, statusCode: transfer.statusCode))
            return
        }
        if transfer.crc != transfer.entry.expectedCRC32 {
            rollbackFailedTransferBytes()
        }
        transfer.continuation.resume(returning: transfer.crc)
    }
}
