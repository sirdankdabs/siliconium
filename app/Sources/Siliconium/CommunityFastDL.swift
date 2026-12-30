import CryptoKit
import Darwin
import Foundation
import zlib

// MARK: - Multi-Engine Native FastDL & Instant Join (IW4X, BOIII/Ezz, Horizon MW, CoD4X)
//
// 100% legitimate pre-launch FastDL & mod pre-mount matching each official client's
// documented protocol, with zero binary patching or injection:
//   - IW4X (iw4x/iw4x-client Download.cpp):
//       UDP `getinfo` -> `fs_game`, `mapname`, `wwwDownload`, `wwwUrl`, `isPrivate`
//       HTTP `GET http://<ip>:<port>/list` & `/map` -> JSON `[{name, size, hash (SHA-256)}]`
//       Download via `<wwwUrl>/<mods/name|usermaps/map>/<name>` or `http://<ip>:<port>/file/...`
//       Launch with `+set fs_game <mod> +connect <ip>:<port>`
//   - BOIII / Ezz (Ezz-lol/boiii-free fastdl.cpp & workshop.cpp):
//       UDP `getinfo` -> `sv_wwwBaseURL`/`sv_wwwBaseUrl`, `mapname`, `modName`, `modId`, `usermapId`, `workshop_id`
//       HTTP `GET <base>/{usermaps/<map>,mods/<mod>}/manifest.json` -> JSON `[[name, size, sha1_hex]]`
//       Download verified assets first, commit `workshop.json` last; launch with `+connect <ip>:<port>`
//   - Horizon MW (auroramod/h1-mod party.cpp & utils/hash.cpp):
//       UDP `getinfo` -> `sv_wwwBaseUrl`, `mapname`, `fs_game`, `usermap_*_hash`, `mod_*_hash`
//       Verify `.ff`/`.arena` via little-endian IEEE CRC-32 hex and `.pak` via XPakHeader offset-28 SHA-256
//       Download into `hmw-usermaps/<map>/` (or `<fs_game>/`), launch with optional `+set fs_game` + `+connect`
//   - CoD4X (IW3):
//       UDP `getinfo` + `getstatus` -> `fs_game` / `game` (`mods/<name>`)
//       Pre-mount `+set fs_game <mod>` whenever the mod is already present on disk to skip in-game `vid_restart`

enum CommunityFastDLEngine: String, Sendable, Equatable {
    case iw4x
    case boiii
    case horizonmw
    case cod4x

    var label: String {
        switch self {
        case .iw4x: return "IW4X"
        case .boiii: return "BOIII"
        case .horizonmw: return "Horizon MW"
        case .cod4x: return "CoD4X"
        }
    }
}

enum CommunityFileHashSpec: Sendable, Equatable {
    case sha256Hex(String)            // IW4X (64-char hex)
    case sha1Hex(String)              // Ezz BOIII (40-char hex)
    case crc32LittleEndianHex(String) // Horizon MW .ff / .arena (8-char LE hex)
    case hmwXPakSHA256Hex(String)     // Horizon MW .pak (offset 28..60 header hash, or payload SHA-256 if zeroed)
}

struct CommunityFastDLFile: Sendable, Equatable {
    let relativePath: String
    let downloadURL: URL
    let expectedSize: Int64?
    let expectedHash: CommunityFileHashSpec
    let writeLast: Bool
}

struct CommunityFastDLPlan: Sendable, Equatable {
    let engine: CommunityFastDLEngine
    let address: String
    let hostname: String?
    let fsGame: String?
    let displayBadge: String
    let files: [CommunityFastDLFile]
    let maxSingleFileBytes: Int64
    let maxTotalDownloadBytes: Int64
    let followRedirects: Bool
    let userAgent: String
}

// MARK: - Cryptographic & Engine Hash Helpers

enum CommunityFileHash {
    /// `sizeof(game::XPakHeader)` in H1-Mod / Horizon MW:
    /// `char header[8]` + `int32 version` + `uint8 unknown[16]` + `DB_AuthHash (32)` + `DB_AuthSignature (256)` = 316 bytes.
    static let hmwXPakHeaderSize = 316
    static let hmwXPakHashOffset = 28
    static let hmwXPakHashLength = 32

    nonisolated static func hexString<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        var out = String()
        out.reserveCapacity(64)
        let lut: [UInt8] = Array("0123456789abcdef".utf8)
        for b in bytes {
            out.append(Character(UnicodeScalar(lut[Int(b >> 4)])))
            out.append(Character(UnicodeScalar(lut[Int(b & 0x0F)])))
        }
        return out
    }

    nonisolated static func littleEndianCRC32Hex(_ crc: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8(crc & 0xFF),
            UInt8((crc >> 8) & 0xFF),
            UInt8((crc >> 16) & 0xFF),
            UInt8((crc >> 24) & 0xFF),
        ]
        return hexString(bytes)
    }

    nonisolated static func isValidHex(_ s: String, exactLength: Int) -> Bool {
        guard s.count == exactLength else { return false }
        return s.unicodeScalars.allSatisfy { sc in
            (sc.value >= 0x30 && sc.value <= 0x39)
            || (sc.value >= 0x41 && sc.value <= 0x46)
            || (sc.value >= 0x61 && sc.value <= 0x66)
        }
    }

    nonisolated static func sha256Hex(ofFileAt url: URL) -> (hex: String, size: Int64)? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }

        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: 256 * 1024)
        var total: Int64 = 0
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            total += Int64(n)
            buf.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
                }
            }
        }
        return (hexString(hasher.finalize()), total)
    }

    nonisolated static func sha1Hex(ofFileAt url: URL) -> (hex: String, size: Int64)? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }

        var hasher = Insecure.SHA1()
        var buf = [UInt8](repeating: 0, count: 256 * 1024)
        var total: Int64 = 0
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            total += Int64(n)
            buf.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
                }
            }
        }
        return (hexString(hasher.finalize()), total)
    }

    /// Computes H1-Mod / Horizon MW `.pak` hash matching `utils::hash::get_file_hash_pakfile`:
    /// reads `XPakHeader.hash` at bytes `28..<60`; if all zeros, computes SHA-256 over payload bytes `[316...]`.
    nonisolated static func hmwXPakHashHex(ofFileAt url: URL) -> String? {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard st.st_size >= hmwXPakHeaderSize else { return nil }

        var header = [UInt8](repeating: 0, count: hmwXPakHeaderSize)
        var got = 0
        while got < hmwXPakHeaderSize {
            let n = header.withUnsafeMutableBytes { raw -> ssize_t in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: got), hmwXPakHeaderSize - got)
            }
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { return nil }
            got += n
        }

        let headerHash = Array(header[hmwXPakHashOffset..<(hmwXPakHashOffset + hmwXPakHashLength)])
        if headerHash.contains(where: { $0 != 0 }) {
            return hexString(headerHash)
        }

        // Header hash is empty: compute SHA-256 of payload after XPakHeader.
        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: 256 * 1024)
        while true {
            let n = Darwin.read(fd, &buf, buf.count)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { break }
            buf.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: n))
                }
            }
        }
        return hexString(hasher.finalize())
    }

    nonisolated static func fileMatches(_ url: URL, expectedSize: Int64?, expectedHash: CommunityFileHashSpec) -> Bool {
        var st = stat()
        guard Darwin.lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        if let expectedSize, Int64(st.st_size) != expectedSize {
            return false
        }
        switch expectedHash {
        case .sha256Hex(let want):
            guard let actual = sha256Hex(ofFileAt: url) else { return false }
            if let expectedSize, actual.size != expectedSize { return false }
            return actual.hex.caseInsensitiveCompare(want) == .orderedSame
        case .sha1Hex(let want):
            guard let actual = sha1Hex(ofFileAt: url) else { return false }
            if let expectedSize, actual.size != expectedSize { return false }
            return actual.hex.caseInsensitiveCompare(want) == .orderedSame
        case .crc32LittleEndianHex(let want):
            guard let crc = PlutoniumCRC32.fileCRC32(at: url) else { return false }
            return littleEndianCRC32Hex(crc).caseInsensitiveCompare(want) == .orderedSame
        case .hmwXPakSHA256Hex(let want):
            guard let actual = hmwXPakHashHex(ofFileAt: url) else { return false }
            return actual.caseInsensitiveCompare(want) == .orderedSame
        }
    }
}

// MARK: - Strict Security Validator & Manifest Parsers

enum CommunityFastDLValidator {
    static let maxBOIIIFiles = 512
    static let maxIW4XFiles = 256
    static let maxManifestJSONBytes = 4 * 1024 * 1024 // 4 MiB
    static let maxSingleFileDefault: Int64 = 2 * 1024 * 1024 * 1024
    static let maxTotalDownloadDefault: Int64 = 8 * 1024 * 1024 * 1024
    static let maxSingleFileBOIII: Int64 = 8 * 1024 * 1024 * 1024
    static let maxTotalDownloadBOIII: Int64 = 16 * 1024 * 1024 * 1024

    /// Safe asset extensions for BOIII FastDL manifests (explicitly excluding `.dll`, `.exe`, scripts/binaries).
    static let boiiiAllowedExtensions: Set<String> = [
        "atr", "ani", "bin", "cfg", "csc", "csh", "csv", "cur",
        "d3bsp", "d3dbsp", "ddldata", "ddldata_0", "ddldata_1", "ddldata_2", "ddldata_3", "ddldata_4",
        "deps", "fd", "ff", "graph", "gsc", "gsh", "gz", "ico",
        "jpeg", "jpg", "json", "lua", "map", "md", "mkv", "patch",
        "png", "sabl", "sabs", "script", "ttf", "txt", "vision", "xpak", "zip", "zone"
    ]

    nonisolated static func isValidSafeIdentifier(_ raw: String, allowDots: Bool = false, maxLength: Int = 64) -> Bool {
        guard !raw.isEmpty, raw.count <= maxLength else { return false }
        if raw.hasPrefix(".") || raw.contains("..") { return false }
        return raw.unicodeScalars.allSatisfy { sc in
            let v = sc.value
            if (v >= 0x61 && v <= 0x7A) || (v >= 0x41 && v <= 0x5A) || (v >= 0x30 && v <= 0x39) {
                return true
            }
            if v == 0x5F || v == 0x2D { return true } // _ -
            if allowDots && v == 0x2E { return true } // .
            return false
        }
    }

    /// Validates an IW4X / CoD4X / HMW `mods/<name>` value (matches `iw4x-client` `Download::IsValidModName`
    /// plus `launch.sh` `sil_valid_fs_game`).
    nonisolated static func validateSimpleModFsGame(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty, trimmed.count <= 64 else { return nil }
        guard trimmed.lowercased().hasPrefix("mods/") else { return nil }
        let rest = String(trimmed.dropFirst(5))
        guard isValidSafeIdentifier(rest, allowDots: true, maxLength: 59) else { return nil }
        let normalized = "mods/\(rest)"
        guard PlutoniumFastDLValidator.isLauncherSafeFsGame(normalized) else { return nil }
        return normalized
    }

    /// Validates an IW4X filename against `iw4x-client` `Download::ClientDownload::File::allowed()`.
    nonisolated static func isValidIW4XFileName(_ name: String, isMap: Bool) -> Bool {
        guard !name.isEmpty, name.count <= 128 else { return false }
        if name.hasPrefix(".") || name.contains("..") || name.contains(":") || name.contains("/") || name.contains("\\") {
            return false
        }
        if name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
        let lower = name.lowercased()
        if isMap {
            return lower.hasSuffix(".ff") || lower.hasSuffix(".iwd") || lower.hasSuffix(".arena")
        } else {
            return lower == "mod.ff" || lower.hasSuffix(".iwd")
        }
    }

    /// Validates a relative path inside a BOIII `usermaps/<name>` or `mods/<name>` manifest.
    nonisolated static func validateBOIIIManifestFileName(_ raw: String) -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !cleaned.isEmpty, cleaned.count <= 240 else { return nil }
        guard !cleaned.hasPrefix("/"), !cleaned.hasSuffix("/"), !cleaned.contains(":") else { return nil }
        if cleaned.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return nil }
        let parts = cleaned.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= 6 else { return nil }
        for p in parts {
            if p.isEmpty || p == "." || p == ".." || p.hasPrefix(".") || p.hasSuffix(".") {
                return nil
            }
        }
        let leaf = parts.last!.lowercased()
        guard let dot = leaf.lastIndex(of: ".") else { return nil }
        let ext = String(leaf[leaf.index(after: dot)...])
        guard boiiiAllowedExtensions.contains(ext) else { return nil }
        return parts.joined(separator: "/")
    }

    nonisolated static func buildSubpathURL(baseURL: URL, relativePath: String) -> URL? {
        var url = baseURL
        for comp in relativePath.split(separator: "/") {
            url.appendPathComponent(String(comp), isDirectory: false)
        }
        guard url.scheme?.lowercased() == baseURL.scheme?.lowercased(),
              url.host?.lowercased() == baseURL.host?.lowercased(),
              url.port == baseURL.port else {
            return nil
        }
        return url
    }

    /// Safely resolves `<root>/<relativePath>` while rejecting traversal and any symlink along the path.
    nonisolated static func safeDestinationURL(root: URL, relativePath: String) throws -> URL {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, parts.count <= 8 else {
            throw PlutoniumFastDLError.unsafePath(relativePath)
        }
        for p in parts {
            if p.isEmpty || p == "." || p == ".." || p.hasPrefix(".") || p.contains(":") || p.contains("\\") {
                throw PlutoniumFastDLError.unsafePath(relativePath)
            }
        }
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var current = canonicalRoot
        for (index, comp) in parts.enumerated() {
            current = current.appendingPathComponent(comp, isDirectory: index < parts.count - 1)
            var st = stat()
            if Darwin.lstat(current.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw PlutoniumFastDLError.symlinkDetected(relativePath)
                }
                if index < parts.count - 1 && (st.st_mode & S_IFMT) != S_IFDIR {
                    throw PlutoniumFastDLError.ioError(file: relativePath, detail: "Parent path is not a directory.")
                }
            }
        }
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        guard current.standardizedFileURL.path.hasPrefix(rootPrefix) else {
            throw PlutoniumFastDLError.unsafePath(relativePath)
        }
        return current
    }

    nonisolated static func ensureSafeParentDirectory(root: URL, relativePath: String) throws -> URL {
        let dest = try safeDestinationURL(root: root, relativePath: relativePath)
        let canonicalRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: canonicalRoot, withIntermediateDirectories: true)

        let parts = relativePath.split(separator: "/").map(String.init)
        var current = canonicalRoot
        for comp in parts.dropLast() {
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
        var destSt = stat()
        if Darwin.lstat(dest.path, &destSt) == 0 && (destSt.st_mode & S_IFMT) == S_IFLNK {
            throw PlutoniumFastDLError.symlinkDetected(relativePath)
        }
        return dest
    }

    /// Parses IW4X `/list` or `/map` JSON payload: `[{"name": "...", "size": 123, "hash": "<64-hex>"}]`.
    nonisolated static func parseIW4XManifestJSON(
        _ data: Data,
        folderPrefix: String,
        isMap: Bool,
        wwwBaseURL: URL?,
        serverAddress: String
    ) -> [CommunityFastDLFile]? {
        guard data.count <= maxManifestJSONBytes else { return nil }
        let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" { return [] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }
        guard json.count <= maxIW4XFiles else { return nil }

        guard let serverBaseURL = URL(string: "http://\(serverAddress)") else { return nil }
        var seen = Set<String>()
        var files: [CommunityFastDLFile] = []
        for obj in json {
            guard let name = obj["name"] as? String,
                  let hash = obj["hash"] as? String,
                  let sizeNum = obj["size"] as? NSNumber else { continue }
            let size = sizeNum.int64Value
            guard size > 0, size <= maxSingleFileDefault else { return nil }
            guard isValidIW4XFileName(name, isMap: isMap),
                  CommunityFileHash.isValidHex(hash, exactLength: 64) else { continue }
            let relPath = "\(folderPrefix)/\(name)"
            guard seen.insert(relPath.lowercased()).inserted else { continue }

            let dlURL: URL?
            if let wwwBaseURL {
                dlURL = buildSubpathURL(baseURL: wwwBaseURL, relativePath: relPath)
            } else {
                let serverRel = isMap ? "file/map/\(name)" : "file/\(name)"
                dlURL = buildSubpathURL(baseURL: serverBaseURL, relativePath: serverRel)
            }
            guard let dlURL else { return nil }
            files.append(CommunityFastDLFile(
                relativePath: relPath,
                downloadURL: dlURL,
                expectedSize: size,
                expectedHash: .sha256Hex(hash.lowercased()),
                writeLast: false
            ))
        }
        return files
    }

    /// Parses Ezz BOIII `manifest.json`: `[["zone/zm_foo.ff", 12345, "<40-hex-sha1>"], ...]`.
    nonisolated static func parseBOIIIManifestJSON(
        _ data: Data,
        folderPrefix: String,
        contentTreeURL: URL
    ) -> [CommunityFastDLFile]? {
        guard data.count <= maxManifestJSONBytes else { return nil }
        guard let arr = try? JSONSerialization.jsonObject(with: data) as? [[Any]] else { return nil }
        guard !arr.isEmpty, arr.count <= maxBOIIIFiles else { return nil }

        var seen = Set<String>()
        var regular: [CommunityFastDLFile] = []
        var deferred: [CommunityFastDLFile] = []

        for elem in arr {
            guard elem.count >= 3,
                  let rawName = elem[0] as? String,
                  let sizeNum = elem[1] as? NSNumber,
                  let hash = elem[2] as? String else { continue }
            let size = sizeNum.int64Value
            guard size >= 0, size <= maxSingleFileBOIII else { return nil }
            guard CommunityFileHash.isValidHex(hash, exactLength: 40) else { continue }
            guard let safeName = validateBOIIIManifestFileName(rawName) else {
                // Reject manifest entries pointing to disallowed executables or traversal paths.
                let lower = rawName.lowercased()
                if lower.hasSuffix(".dll") || lower.hasSuffix(".exe") || lower.hasSuffix(".bat") || lower.hasSuffix(".cmd") || lower.hasSuffix(".ps1") || lower.hasSuffix(".sh") {
                    continue
                }
                return nil
            }
            let relPath = "\(folderPrefix)/\(safeName)"
            guard seen.insert(relPath.lowercased()).inserted else { continue }
            guard let dlURL = buildSubpathURL(baseURL: contentTreeURL, relativePath: safeName) else { return nil }

            let lowerName = safeName.lowercased()
            let isWorkshopMeta = (lowerName == "workshop.json" || lowerName == "zone/workshop.json")
            let entry = CommunityFastDLFile(
                relativePath: relPath,
                downloadURL: dlURL,
                expectedSize: size,
                expectedHash: .sha1Hex(hash.lowercased()),
                writeLast: isWorkshopMeta
            )
            if isWorkshopMeta {
                deferred.append(entry)
            } else {
                regular.append(entry)
            }
        }
        return regular + deferred
    }

    /// Parses Horizon MW `infoResponse` keys into verified FastDL files (usermap and/or mod).
    nonisolated static func buildHorizonMWFiles(
        infoKV: [String: String],
        baseURL: URL,
        usermapRemotePrefix: String = "hmw-usermaps"
    ) -> (files: [CommunityFastDLFile], fsGame: String?, displayBadge: String) {
        var files: [CommunityFastDLFile] = []
        var badge = ""

        // 1. Usermap files (when `usermap_hash` is present)
        if let rawMap = infoKV["mapname"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           isValidSafeIdentifier(rawMap, allowDots: false, maxLength: 64),
           let mapHash = infoKV["usermap_hash"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           CommunityFileHash.isValidHex(mapHash, exactLength: 8) {
            let localDir = "hmw-usermaps/\(rawMap)"
            let remoteDir = "\(usermapRemotePrefix)/\(rawMap)"
            badge = localDir

            let specs: [(ext: String, key: String, isPak: Bool)] = [
                (".ff", "usermap_hash", false),
                ("_load.ff", "usermap_load_hash", false),
                (".arena", "usermap_arena_hash", false),
                (".pak", "usermap_pak_hash", true),
            ]
            for s in specs {
                guard let h = infoKV[s.key]?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty else { continue }
                let fileName = "\(rawMap)\(s.ext)"
                guard let url = buildSubpathURL(baseURL: baseURL, relativePath: "\(remoteDir)/\(fileName)") else { continue }
                if s.isPak {
                    guard CommunityFileHash.isValidHex(h, exactLength: 64) else { continue }
                    files.append(CommunityFastDLFile(
                        relativePath: "\(localDir)/\(fileName)",
                        downloadURL: url,
                        expectedSize: nil,
                        expectedHash: .hmwXPakSHA256Hex(h.lowercased()),
                        writeLast: false
                    ))
                } else {
                    guard CommunityFileHash.isValidHex(h, exactLength: 8) else { continue }
                    files.append(CommunityFastDLFile(
                        relativePath: "\(localDir)/\(fileName)",
                        downloadURL: url,
                        expectedSize: nil,
                        expectedHash: .crc32LittleEndianHex(h.lowercased()),
                        writeLast: false
                    ))
                }
            }
        }

        // 2. Mod files (when `fs_game` and `mod_hash` are present)
        var launchFsGame: String? = nil
        if let rawMod = infoKV["fs_game"], let validMod = validateSimpleModFsGame(rawMod) {
            launchFsGame = validMod
            badge = validMod
            let modSpecs: [(ext: String, key: String, isPak: Bool)] = [
                (".ff", "mod_hash", false),
                ("_pre_gfx.ff", "mod_pre_gfx_hash", false),
                (".pak", "mod_pak_hash", true),
            ]
            for s in modSpecs {
                guard let h = infoKV[s.key]?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty else { continue }
                let fileName = "mod\(s.ext)"
                guard let url = buildSubpathURL(baseURL: baseURL, relativePath: "\(validMod)/\(fileName)") else { continue }
                if s.isPak {
                    guard CommunityFileHash.isValidHex(h, exactLength: 64) else { continue }
                    files.append(CommunityFastDLFile(
                        relativePath: "\(validMod)/\(fileName)",
                        downloadURL: url,
                        expectedSize: nil,
                        expectedHash: .hmwXPakSHA256Hex(h.lowercased()),
                        writeLast: false
                    ))
                } else {
                    guard CommunityFileHash.isValidHex(h, exactLength: 8) else { continue }
                    files.append(CommunityFastDLFile(
                        relativePath: "\(validMod)/\(fileName)",
                        downloadURL: url,
                        expectedSize: nil,
                        expectedHash: .crc32LittleEndianHex(h.lowercased()),
                        writeLast: false
                    ))
                }
            }
        }
        return (files, launchFsGame, badge)
    }

    /// Checks whether a local mod directory exists and contains at least one non-hidden file (non-symlink).
    nonisolated static func modDirectoryExistsOnDisk(_ fsGame: String, roots: [URL]) -> Bool {
        for root in roots {
            guard let dirURL = try? safeDestinationURL(root: root, relativePath: fsGame) else { continue }
            var st = stat()
            guard Darwin.lstat(dirURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { continue }
            if let items = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path),
               items.contains(where: { !$0.hasPrefix(".") }) {
                return true
            }
        }
        return false
    }
}

// MARK: - Multi-Engine Prober (UDP OOB + Manifest Discovery)

enum CommunityFastDLProber {
    struct OOBProbeKV: Sendable {
        let infoKV: [String: String]
        let statusKV: [String: String]
        let hostname: String?
    }

    /// Sends UDP OOB `getinfo sil` (+ optional `getstatus`) to a server with bounded timeout and 1 quick retry.
    nonisolated static func probeOOB(
        address: String,
        includeStatus: Bool,
        timeoutPerAttempt: TimeInterval = 0.85
    ) async -> OOBProbeKV? {
        guard let validAddr = LivePlayersParser.validatedConnectAddress(address) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            probeOOBSync(address: validAddr, includeStatus: includeStatus, timeoutPerAttempt: timeoutPerAttempt)
        }.value
    }

    nonisolated private static func probeOOBSync(
        address: String,
        includeStatus: Bool,
        timeoutPerAttempt: TimeInterval
    ) -> OOBProbeKV? {
        let parts = address.split(separator: ":", maxSplits: 1)
        guard parts.count == 2,
              let ip = PlutoniumFastDLValidator.parseIPv4(String(parts[0])),
              let port = UInt16(parts[1]) else { return nil }

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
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

        let prefix = Data([0xFF, 0xFF, 0xFF, 0xFF])
        let pktInfo = prefix + Data("getinfo sil".utf8)
        let pktStatus = prefix + Data("getstatus".utf8)

        func sendPkt(_ data: Data) {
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
        var recvBuf = [UInt8](repeating: 0, count: 65_535)

        func drain(timeout: TimeInterval) {
            var deadline = CFAbsoluteTimeGetCurrent() + timeout
            while !Task.isCancelled {
                let remMs = Int32((deadline - CFAbsoluteTimeGetCurrent()) * 1000.0)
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
                    guard UInt32(bigEndian: from.sin_addr.s_addr) == ip,
                          UInt16(bigEndian: from.sin_port) == port else { continue }
                    let pkt = Data(recvBuf[0..<n])
                    if let parsed = PlutoniumFastDLParser.parseInfoOrStatusResponse(pkt) {
                        if parsed.kind.hasPrefix("infoResponse") {
                            for (k, v) in parsed.kv { infoKV[k] = v }
                        } else {
                            for (k, v) in parsed.kv { statusKV[k] = v }
                        }
                        if !infoKV.isEmpty && (!includeStatus || !statusKV.isEmpty) {
                            let quick = CFAbsoluteTimeGetCurrent() + 0.04
                            if quick < deadline { deadline = quick }
                        }
                    }
                }
            }
        }

        sendPkt(pktInfo)
        if includeStatus { sendPkt(pktStatus) }
        drain(timeout: timeoutPerAttempt)

        if infoKV.isEmpty && statusKV.isEmpty && !Task.isCancelled {
            usleep(100_000)
            sendPkt(pktInfo)
            if includeStatus { sendPkt(pktStatus) }
            drain(timeout: min(0.65, timeoutPerAttempt))
        }

        guard !infoKV.isEmpty || !statusKV.isEmpty else { return nil }
        let rawHost = infoKV["hostname"] ?? statusKV["sv_hostname"]
        let cleanHost = rawHost.map { LivePlayersParser.stripColorCodes($0) }.flatMap { $0.isEmpty ? nil : $0 }
        return OOBProbeKV(infoKV: infoKV, statusKV: statusKV, hostname: cleanHost)
    }

    private final class SSRFManifestDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let serverIP: String
        let allowRedirects: Bool
        init(serverIP: String, allowRedirects: Bool) {
            self.serverIP = serverIP
            self.allowRedirects = allowRedirects
        }
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            guard allowRedirects,
                  let target = request.url,
                  PlutoniumFastDLValidator.validateFastDLURL(target.absoluteString, serverIP: serverIP) != nil,
                  PlutoniumFastDLValidator.verifyResolvedHostAllowed(target, serverIP: serverIP) else {
                completionHandler(nil)
                return
            }
            completionHandler(request)
        }
    }

    nonisolated private static func fetchSmallHTTP(
        url: URL,
        serverIP: String,
        userAgent: String,
        allowRedirects: Bool,
        method: String = "GET",
        timeout: TimeInterval = 5.0
    ) async -> (statusCode: Int, data: Data)? {
        guard PlutoniumFastDLValidator.verifyResolvedHostAllowed(url, serverIP: serverIP) else { return nil }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = timeout
        cfg.timeoutIntervalForResource = timeout + 3
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpAdditionalHeaders = ["User-Agent": userAgent]
        let delegate = SSRFManifestDelegate(serverIP: serverIP, allowRedirects: allowRedirects)
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: url)
        req.httpMethod = method
        do {
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse,
                  data.count <= CommunityFastDLValidator.maxManifestJSONBytes else { return nil }
            return (http.statusCode, data)
        } catch {
            return nil
        }
    }

    nonisolated static func probe(
        engine: CommunityFastDLEngine,
        address: String,
        gameRoot: URL,
        extraModRoots: [URL] = []
    ) async -> CommunityFastDLPlan {
        let fallback = CommunityFastDLPlan(
            engine: engine, address: address, hostname: nil, fsGame: nil,
            displayBadge: "", files: [],
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
            followRedirects: true, userAgent: "Siliconium"
        )
        guard let validAddr = LivePlayersParser.validatedConnectAddress(address) else { return fallback }
        let serverIP = String(validAddr.split(separator: ":", maxSplits: 1).first ?? "")

        switch engine {
        case .iw4x:
            return await probeIW4X(address: validAddr, serverIP: serverIP, gameRoot: gameRoot)
        case .boiii:
            return await probeBOIII(address: validAddr, serverIP: serverIP)
        case .horizonmw:
            return await probeHorizonMW(address: validAddr, serverIP: serverIP, gameRoot: gameRoot)
        case .cod4x:
            return await probeCoD4X(address: validAddr, gameRoot: gameRoot, extraModRoots: extraModRoots)
        }
    }

    nonisolated private static func probeIW4X(
        address: String,
        serverIP: String,
        gameRoot: URL
    ) async -> CommunityFastDLPlan {
        guard let oob = await probeOOB(address: address, includeStatus: false) else {
            return CommunityFastDLPlan(
                engine: .iw4x, address: address, hostname: nil, fsGame: nil, displayBadge: "", files: [],
                maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
                maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
                followRedirects: false, userAgent: "IW4x"
            )
        }
        let kv = oob.infoKV
        let validMod = kv["fs_game"].flatMap { CommunityFastDLValidator.validateSimpleModFsGame($0) }
        let rawMap = kv["mapname"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let validMap = CommunityFastDLValidator.isValidSafeIdentifier(rawMap, allowDots: false, maxLength: 64) ? rawMap : nil
        let isPrivate = kv["isprivate"] == "1"

        // Private servers require `?password=<sha256>` for `/list`; skip HTTP fetch and pre-mount if on disk.
        if isPrivate {
            let localFs = validMod.flatMap {
                CommunityFastDLValidator.modDirectoryExistsOnDisk($0, roots: [gameRoot]) ? $0 : nil
            }
            return CommunityFastDLPlan(
                engine: .iw4x, address: address, hostname: oob.hostname, fsGame: localFs,
                displayBadge: localFs ?? "", files: [],
                maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
                maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
                followRedirects: false, userAgent: "IW4x"
            )
        }

        let wwwEnabled = kv["wwwdownload"] == "1"
        var wwwBaseURL: URL? = nil
        if wwwEnabled, let rawWWW = kv["wwwurl"]?.trimmingCharacters(in: .whitespacesAndNewlines), !rawWWW.isEmpty {
            let prefixed = (rawWWW.lowercased().hasPrefix("http://") || rawWWW.lowercased().hasPrefix("https://"))
                ? rawWWW : "http://\(rawWWW)"
            if let validated = PlutoniumFastDLValidator.validateFastDLURL(prefixed, serverIP: serverIP),
               PlutoniumFastDLValidator.verifyResolvedHostAllowed(validated, serverIP: serverIP) {
                wwwBaseURL = validated
            }
        }

        var allFiles: [CommunityFastDLFile] = []
        var modListFetched = false

        if let validMod, let listURL = URL(string: "http://\(address)/list") {
            if let resp = await fetchSmallHTTP(url: listURL, serverIP: serverIP, userAgent: "IW4x", allowRedirects: false),
               resp.statusCode == 200,
               let parsed = CommunityFastDLValidator.parseIW4XManifestJSON(
                   resp.data, folderPrefix: validMod, isMap: false, wwwBaseURL: wwwBaseURL, serverAddress: address
               ) {
                allFiles.append(contentsOf: parsed)
                modListFetched = true
            }
        }

        if let validMap, let mapURL = URL(string: "http://\(address)/map") {
            if let resp = await fetchSmallHTTP(url: mapURL, serverIP: serverIP, userAgent: "IW4x", allowRedirects: false),
               resp.statusCode == 200,
               let parsed = CommunityFastDLValidator.parseIW4XManifestJSON(
                   resp.data, folderPrefix: "usermaps/\(validMap)", isMap: true, wwwBaseURL: wwwBaseURL, serverAddress: address
               ) {
                allFiles.append(contentsOf: parsed)
            }
        }

        // Only pass `+set fs_game` when we either fetched the mod manifest (so every file will be verified/downloaded)
        // or the mod already exists on disk.
        let launchFsGame: String? = {
            guard let validMod else { return nil }
            if modListFetched { return validMod }
            if CommunityFastDLValidator.modDirectoryExistsOnDisk(validMod, roots: [gameRoot]) { return validMod }
            return nil
        }()

        let badge = validMod ?? (allFiles.isEmpty ? "" : (validMap.map { "usermaps/\($0)" } ?? ""))
        return CommunityFastDLPlan(
            engine: .iw4x,
            address: address,
            hostname: oob.hostname,
            fsGame: launchFsGame,
            displayBadge: badge,
            files: allFiles,
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
            followRedirects: false,
            userAgent: "IW4x"
        )
    }

    nonisolated private static func probeBOIII(
        address: String,
        serverIP: String
    ) async -> CommunityFastDLPlan {
        let empty = CommunityFastDLPlan(
            engine: .boiii, address: address, hostname: nil, fsGame: nil, displayBadge: "", files: [],
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileBOIII,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadBOIII,
            followRedirects: true, userAgent: "fastdl/1.0"
        )
        guard let oob = await probeOOB(address: address, includeStatus: false) else { return empty }
        let kv = oob.infoKV

        let rawBase = (kv["sv_wwwbaseurl"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty,
              let baseURL = PlutoniumFastDLValidator.validateFastDLURL(rawBase, serverIP: serverIP),
              PlutoniumFastDLValidator.verifyResolvedHostAllowed(baseURL, serverIP: serverIP) else {
            return CommunityFastDLPlan(
                engine: .boiii, address: address, hostname: oob.hostname, fsGame: nil, displayBadge: "", files: [],
                maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileBOIII,
                maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadBOIII,
                followRedirects: true, userAgent: "fastdl/1.0"
            )
        }

        // Determine custom usermap and/or mod folders matching `Ezz-lol/boiii-free` `workshop.cpp` (`{}s/{}`).
        var folders: [String] = []
        let rawMap = (kv["mapname"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let usermapId = (kv["usermapid"] ?? kv["workshop_id"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let modName = (kv["modname"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let modId = (kv["modid"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let isCustomMap = (!usermapId.isEmpty && usermapId != "0") || modName.lowercased() == "usermaps"
        if isCustomMap, CommunityFastDLValidator.isValidSafeIdentifier(rawMap, allowDots: false, maxLength: 64) {
            folders.append("usermaps/\(rawMap)")
        }

        let effectiveMod: String = {
            let candidate = !modName.isEmpty && modName.lowercased() != "usermaps" ? modName : modId
            if candidate.isEmpty || candidate == "0" || candidate.lowercased() == "usermaps" { return "" }
            return candidate
        }()
        if !effectiveMod.isEmpty, CommunityFastDLValidator.isValidSafeIdentifier(effectiveMod, allowDots: false, maxLength: 64) {
            folders.append("mods/\(effectiveMod)")
        }

        var allFiles: [CommunityFastDLFile] = []
        var activeBadge = ""
        for folder in folders {
            guard let treeURL = CommunityFastDLValidator.buildSubpathURL(baseURL: baseURL, relativePath: folder),
                  let manifestURL = CommunityFastDLValidator.buildSubpathURL(baseURL: treeURL, relativePath: "manifest.json") else {
                continue
            }
            if let resp = await fetchSmallHTTP(url: manifestURL, serverIP: serverIP, userAgent: "fastdl/1.0", allowRedirects: true),
               resp.statusCode == 200,
               let parsed = CommunityFastDLValidator.parseBOIIIManifestJSON(
                   resp.data, folderPrefix: folder, contentTreeURL: treeURL
               ) {
                allFiles.append(contentsOf: parsed)
                if activeBadge.isEmpty { activeBadge = folder }
            }
        }

        return CommunityFastDLPlan(
            engine: .boiii,
            address: address,
            hostname: oob.hostname,
            fsGame: nil,
            displayBadge: activeBadge,
            files: allFiles,
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileBOIII,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadBOIII,
            followRedirects: true,
            userAgent: "fastdl/1.0"
        )
    }

    nonisolated private static func probeHorizonMW(
        address: String,
        serverIP: String,
        gameRoot: URL
    ) async -> CommunityFastDLPlan {
        let empty = CommunityFastDLPlan(
            engine: .horizonmw, address: address, hostname: nil, fsGame: nil, displayBadge: "", files: [],
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
            followRedirects: true, userAgent: "Siliconium"
        )
        guard let oob = await probeOOB(address: address, includeStatus: false) else { return empty }
        let kv = oob.infoKV

        let rawBase = (kv["sv_wwwbaseurl"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawBase.isEmpty,
              let baseURL = PlutoniumFastDLValidator.validateFastDLURL(rawBase, serverIP: serverIP),
              PlutoniumFastDLValidator.verifyResolvedHostAllowed(baseURL, serverIP: serverIP) else {
            let localMod = kv["fs_game"]
                .flatMap { CommunityFastDLValidator.validateSimpleModFsGame($0) }
                .flatMap { CommunityFastDLValidator.modDirectoryExistsOnDisk($0, roots: [gameRoot]) ? $0 : nil }
            return CommunityFastDLPlan(
                engine: .horizonmw, address: address, hostname: oob.hostname, fsGame: localMod,
                displayBadge: localMod ?? "", files: [],
                maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
                maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
                followRedirects: true, userAgent: "Siliconium"
            )
        }

        // Detect whether remote FastDL uses `hmw-usermaps/` (Horizon MW default) or `usermaps/`.
        var remotePrefix = "hmw-usermaps"
        if let rawMap = kv["mapname"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           CommunityFastDLValidator.isValidSafeIdentifier(rawMap, allowDots: false, maxLength: 64),
           let mapHash = kv["usermap_hash"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           CommunityFileHash.isValidHex(mapHash, exactLength: 8),
           let probeURL = CommunityFastDLValidator.buildSubpathURL(baseURL: baseURL, relativePath: "hmw-usermaps/\(rawMap)/\(rawMap).ff") {
            let head = await fetchSmallHTTP(url: probeURL, serverIP: serverIP, userAgent: "Siliconium", allowRedirects: true, method: "HEAD", timeout: 3.5)
            if head == nil || head?.statusCode == 404 {
                if let altURL = CommunityFastDLValidator.buildSubpathURL(baseURL: baseURL, relativePath: "usermaps/\(rawMap)/\(rawMap).ff"),
                   let altHead = await fetchSmallHTTP(url: altURL, serverIP: serverIP, userAgent: "Siliconium", allowRedirects: true, method: "HEAD", timeout: 3.5),
                   altHead.statusCode == 200 {
                    remotePrefix = "usermaps"
                }
            }
        }

        let built = CommunityFastDLValidator.buildHorizonMWFiles(
            infoKV: kv, baseURL: baseURL, usermapRemotePrefix: remotePrefix
        )
        return CommunityFastDLPlan(
            engine: .horizonmw,
            address: address,
            hostname: oob.hostname,
            fsGame: built.fsGame,
            displayBadge: built.displayBadge,
            files: built.files,
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
            followRedirects: true,
            userAgent: "Siliconium"
        )
    }

    nonisolated private static func probeCoD4X(
        address: String,
        gameRoot: URL,
        extraModRoots: [URL]
    ) async -> CommunityFastDLPlan {
        guard let oob = await probeOOB(address: address, includeStatus: true) else {
            return CommunityFastDLPlan(
                engine: .cod4x, address: address, hostname: nil, fsGame: nil, displayBadge: "", files: [],
                maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
                maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
                followRedirects: true, userAgent: "Siliconium"
            )
        }
        let candidate = oob.statusKV["fs_game"] ?? oob.infoKV["game"]
        let validMod = candidate.flatMap { CommunityFastDLValidator.validateSimpleModFsGame($0) }
        let launchFsGame: String? = validMod.flatMap { mod in
            CommunityFastDLValidator.modDirectoryExistsOnDisk(mod, roots: [gameRoot] + extraModRoots) ? mod : nil
        }
        return CommunityFastDLPlan(
            engine: .cod4x,
            address: address,
            hostname: oob.hostname,
            fsGame: launchFsGame,
            displayBadge: launchFsGame ?? (validMod ?? ""),
            files: [],
            maxSingleFileBytes: CommunityFastDLValidator.maxSingleFileDefault,
            maxTotalDownloadBytes: CommunityFastDLValidator.maxTotalDownloadDefault,
            followRedirects: true,
            userAgent: "Siliconium"
        )
    }
}

// MARK: - Parallel Streaming Downloader (SHA-256 / SHA-1 / LE CRC-32 / XPak)

final class CommunityFastDLDownloader: NSObject, URLSessionDataDelegate, FastDLCancellable, @unchecked Sendable {
    static let maxConcurrentDownloads = 6
    static let maxRedirects = 5

    private enum StreamHasher {
        case sha256(SHA256)
        case sha1(Insecure.SHA1)
        case crc32(UInt32)
        case postFileXPak

        mutating func update(_ data: Data) {
            switch self {
            case .sha256(var h):
                h.update(data: data)
                self = .sha256(h)
            case .sha1(var h):
                h.update(data: data)
                self = .sha1(h)
            case .crc32(let c):
                self = .crc32(PlutoniumCRC32.update(c, with: data))
            case .postFileXPak:
                break
            }
        }
    }

    private struct ActiveTransfer {
        let entry: CommunityFastDLFile
        let tempURL: URL
        let fileHandle: FileHandle
        var hasher: StreamHasher
        var receivedBytes: Int64 = 0
        var expectedBytes: Int64 = 0
        var statusCode: Int = 0
        var redirectCount: Int = 0
        var failure: PlutoniumFastDLError?
        let continuation: CheckedContinuation<(Int64, StreamHasher), Error>
    }

    struct SyncResult: Sendable, Equatable {
        let downloadedCount: Int
        let skippedCount: Int
        let downloadedBytes: Int64
    }

    private let serverIP: String
    private let gameRoot: URL
    private let maxSingleFileBytes: Int64
    private let maxTotalDownloadBytes: Int64
    private let followRedirects: Bool
    private let lock = NSLock()
    private var session: URLSession!
    private var transfers: [Int: ActiveTransfer] = [:]
    private var cancelledFlag = false

    private var serverName = ""
    private var address = ""
    private var badge = ""
    private var totalManifestFiles = 0
    private var verifiedFiles = 0
    private var skippedFiles = 0
    private var totalDownloadFiles = 0
    private var completedDownloadFiles = 0
    private var totalDownloadedBytes: Int64 = 0
    private var totalExpectedBytes: Int64 = 0
    private var currentFile = ""
    private var lastEmitTime: CFAbsoluteTime = 0
    private var speedWindowStart: CFAbsoluteTime = 0
    private var speedWindowBytes: Int64 = 0
    private var smoothedBytesPerSec: Double = 0
    private var progressHandler: (@Sendable (PlutoniumFastDLProgress) -> Void)?

    init(
        serverIP: String,
        gameRoot: URL,
        maxSingleFileBytes: Int64,
        maxTotalDownloadBytes: Int64,
        followRedirects: Bool,
        userAgent: String
    ) {
        self.serverIP = serverIP
        self.gameRoot = gameRoot
        self.maxSingleFileBytes = maxSingleFileBytes
        self.maxTotalDownloadBytes = maxTotalDownloadBytes
        self.followRedirects = followRedirects
        super.init()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600
        cfg.httpMaximumConnectionsPerHost = Self.maxConcurrentDownloads
        cfg.httpShouldUsePipelining = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpAdditionalHeaders = ["User-Agent": userAgent]
        let queue = OperationQueue()
        queue.name = "com.siliconium.community-fastdl"
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
    }

    func cancel() {
        lock.withLock { cancelledFlag = true }
        session.invalidateAndCancel()
    }

    private func isCancelled() -> Bool {
        lock.withLock { cancelledFlag }
    }

    private func checkCancelled() throws {
        if Task.isCancelled || isCancelled() {
            throw PlutoniumFastDLError.cancelled
        }
    }

    func sync(
        plan: CommunityFastDLPlan,
        serverName: String,
        onProgress: @escaping @Sendable (PlutoniumFastDLProgress) -> Void
    ) async throws -> SyncResult {
        defer { session.finishTasksAndInvalidate() }
        guard !plan.files.isEmpty else {
            return SyncResult(downloadedCount: 0, skippedCount: 0, downloadedBytes: 0)
        }

        lock.withLock {
            self.serverName = serverName
            self.address = plan.address
            self.badge = plan.displayBadge
            self.totalManifestFiles = plan.files.count
            self.verifiedFiles = 0
            self.skippedFiles = 0
            self.totalDownloadFiles = 0
            self.completedDownloadFiles = 0
            self.totalDownloadedBytes = 0
            self.totalExpectedBytes = 0
            self.currentFile = ""
            self.lastEmitTime = 0
            self.speedWindowStart = CFAbsoluteTimeGetCurrent()
            self.speedWindowBytes = 0
            self.smoothedBytesPerSec = 0
            self.progressHandler = onProgress
        }

        // Phase 1: Verify existing local files.
        emitProgress(phase: .verifying, message: "Checking local \(plan.engine.label) files…", force: true)
        var regularMissing: [CommunityFastDLFile] = []
        var deferredMissing: [CommunityFastDLFile] = []
        var localSkipped = 0

        for entry in plan.files {
            try checkCancelled()
            let dest = try CommunityFastDLValidator.safeDestinationURL(root: gameRoot, relativePath: entry.relativePath)
            let fileLabel = (entry.relativePath as NSString).lastPathComponent
            if CommunityFileHash.fileMatches(dest, expectedSize: entry.expectedSize, expectedHash: entry.expectedHash) {
                localSkipped += 1
            } else {
                if entry.writeLast {
                    deferredMissing.append(entry)
                } else {
                    regularMissing.append(entry)
                }
            }
            lock.withLock {
                verifiedFiles += 1
                skippedFiles = localSkipped
                currentFile = fileLabel
            }
            emitProgress(
                phase: .verifying,
                message: "Verified \(verifiedFiles)/\(plan.files.count) files…",
                force: false
            )
        }

        let toDownload = regularMissing + deferredMissing
        if toDownload.isEmpty {
            emitProgress(
                phase: .ready,
                message: "All \(localSkipped) \(plan.engine.label) files verified on disk.",
                force: true
            )
            return SyncResult(downloadedCount: 0, skippedCount: localSkipped, downloadedBytes: 0)
        }

        // Pre-check disk space if sizes are known up front.
        let knownTotalBytes = toDownload.reduce(Int64(0)) { $0 + ($1.expectedSize ?? 0) }
        if knownTotalBytes > maxTotalDownloadBytes {
            throw PlutoniumFastDLError.totalDownloadTooLarge(knownTotalBytes)
        }
        try checkFreeDiskSpace(requiredBytes: max(knownTotalBytes, 64 * 1024 * 1024), at: gameRoot)

        // Prepare staging folder cleanly.
        let stagingDir = gameRoot.appendingPathComponent(".siliconium-fastdl-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        lock.withLock {
            totalDownloadFiles = toDownload.count
            completedDownloadFiles = 0
            speedWindowStart = CFAbsoluteTimeGetCurrent()
            speedWindowBytes = 0
        }
        emitProgress(
            phase: .downloading,
            message: "Downloading \(toDownload.count) file\(toDownload.count == 1 ? "" : "s") natively…",
            force: true
        )

        // Phase 2A: Download regular assets in parallel (up to 6 concurrent HTTP streams).
        try await downloadBatch(regularMissing, stagingDir: stagingDir)
        // Phase 2B: Commit deferred metadata files (e.g. BOIII workshop.json) ONLY after every asset passed verification.
        try await downloadBatch(deferredMissing, stagingDir: stagingDir)

        let bytes = lock.withLock { totalDownloadedBytes }
        emitProgress(
            phase: .ready,
            message: "Ready (\(toDownload.count) downloaded, \(localSkipped) verified).",
            force: true
        )
        return SyncResult(downloadedCount: toDownload.count, skippedCount: localSkipped, downloadedBytes: bytes)
    }

    private func downloadBatch(_ entries: [CommunityFastDLFile], stagingDir: URL) async throws {
        guard !entries.isEmpty else { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            let workerCount = min(Self.maxConcurrentDownloads, entries.count)
            for _ in 0..<workerCount {
                let entry = entries[nextIndex]
                nextIndex += 1
                group.addTask { [self] in
                    try await self.downloadAndVerifyFile(entry, stagingDir: stagingDir)
                }
            }
            while try await group.next() != nil {
                try checkCancelled()
                if nextIndex < entries.count {
                    let entry = entries[nextIndex]
                    nextIndex += 1
                    group.addTask { [self] in
                        try await self.downloadAndVerifyFile(entry, stagingDir: stagingDir)
                    }
                }
            }
        }
    }

    private func downloadAndVerifyFile(_ entry: CommunityFastDLFile, stagingDir: URL) async throws {
        try checkCancelled()
        let fileLabel = (entry.relativePath as NSString).lastPathComponent
        guard PlutoniumFastDLValidator.validateFastDLURL(entry.downloadURL.absoluteString, serverIP: serverIP) != nil,
              PlutoniumFastDLValidator.verifyResolvedHostAllowed(entry.downloadURL, serverIP: serverIP) else {
            throw PlutoniumFastDLError.invalidBaseURL("Blocked unsafe host for \(fileLabel).")
        }

        var lastError: Error = PlutoniumFastDLError.networkError(file: fileLabel, detail: "Unknown error")
        for attempt in 0..<2 {
            try checkCancelled()
            let tempURL = stagingDir.appendingPathComponent("\(UUID().uuidString).part", isDirectory: false)
            do {
                let (writtenBytes, finalHasher) = try await streamSingleFile(
                    entry: entry,
                    tempURL: tempURL,
                    bypassCache: attempt > 0
                )
                if let expectedSize = entry.expectedSize, writtenBytes != expectedSize {
                    try? FileManager.default.removeItem(at: tempURL)
                    lastError = PlutoniumFastDLError.hashMismatch(
                        file: fileLabel,
                        detail: "Size mismatch (expected \(expectedSize) B, got \(writtenBytes) B)."
                    )
                    if attempt == 0 { continue }
                    throw lastError
                }

                let hashMatches: Bool
                let detail: String
                switch entry.expectedHash {
                case .sha256Hex(let want):
                    if case .sha256(let h) = finalHasher {
                        let actual = CommunityFileHash.hexString(h.finalize())
                        hashMatches = actual.caseInsensitiveCompare(want) == .orderedSame
                        detail = "SHA-256 mismatch (got \(actual.prefix(12))…)."
                    } else { hashMatches = false; detail = "Hasher mismatch." }
                case .sha1Hex(let want):
                    if case .sha1(let h) = finalHasher {
                        let actual = CommunityFileHash.hexString(h.finalize())
                        hashMatches = actual.caseInsensitiveCompare(want) == .orderedSame
                        detail = "SHA-1 mismatch (got \(actual.prefix(12))…)."
                    } else { hashMatches = false; detail = "Hasher mismatch." }
                case .crc32LittleEndianHex(let want):
                    if case .crc32(let c) = finalHasher {
                        let actual = CommunityFileHash.littleEndianCRC32Hex(c)
                        hashMatches = actual.caseInsensitiveCompare(want) == .orderedSame
                        detail = "CRC-32 mismatch (expected \(want), got \(actual))."
                    } else { hashMatches = false; detail = "Hasher mismatch." }
                case .hmwXPakSHA256Hex(let want):
                    let actual = CommunityFileHash.hmwXPakHashHex(ofFileAt: tempURL) ?? ""
                    hashMatches = !actual.isEmpty && actual.caseInsensitiveCompare(want) == .orderedSame
                    detail = "XPak hash mismatch."
                }

                guard hashMatches else {
                    try? FileManager.default.removeItem(at: tempURL)
                    lastError = PlutoniumFastDLError.hashMismatch(file: fileLabel, detail: detail)
                    if attempt == 0 { continue }
                    throw lastError
                }

                let destURL = try CommunityFastDLValidator.ensureSafeParentDirectory(
                    root: gameRoot, relativePath: entry.relativePath
                )
                guard Darwin.rename(tempURL.path, destURL.path) == 0 else {
                    let errStr = String(cString: strerror(errno))
                    try? FileManager.default.removeItem(at: tempURL)
                    throw PlutoniumFastDLError.ioError(file: fileLabel, detail: errStr)
                }

                let (done, total) = lock.withLock { () -> (Int, Int) in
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
                if err == .cancelled { throw err }
                lastError = err
                if attempt == 0, case .networkError = err { continue }
                throw err
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw error
            }
        }
        throw lastError
    }

    private func initialHasher(for spec: CommunityFileHashSpec) -> StreamHasher {
        switch spec {
        case .sha256Hex: return .sha256(SHA256())
        case .sha1Hex: return .sha1(Insecure.SHA1())
        case .crc32LittleEndianHex: return .crc32(0)
        case .hmwXPakSHA256Hex: return .postFileXPak
        }
    }

    private func streamSingleFile(
        entry: CommunityFastDLFile,
        tempURL: URL,
        bypassCache: Bool
    ) async throws -> (Int64, StreamHasher) {
        try checkCancelled()
        let fileLabel = (entry.relativePath as NSString).lastPathComponent
        let fd = Darwin.open(tempURL.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            throw PlutoniumFastDLError.ioError(file: fileLabel, detail: String(cString: strerror(errno)))
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)

        var req = URLRequest(url: entry.downloadURL)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        if bypassCache {
            req.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        }

        let hasher = initialHasher(for: entry.expectedHash)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int64, StreamHasher), Error>) in
                let task = session.dataTask(with: req)
                let cancelledNow = lock.withLock { () -> Bool in
                    if cancelledFlag { return true }
                    transfers[task.taskIdentifier] = ActiveTransfer(
                        entry: entry,
                        tempURL: tempURL,
                        fileHandle: handle,
                        hasher: hasher,
                        continuation: cont
                    )
                    return false
                }
                if cancelledNow {
                    try? handle.close()
                    try? FileManager.default.removeItem(at: tempURL)
                    cont.resume(throwing: PlutoniumFastDLError.cancelled)
                    return
                }
                task.resume()
            }
        } onCancel: {
            self.cancel()
        }
    }

    private func checkFreeDiskSpace(requiredBytes: Int64, at directory: URL) throws {
        var target = directory
        let fm = FileManager.default
        while !fm.fileExists(atPath: target.path) {
            let parent = target.deletingLastPathComponent()
            if parent.path == target.path { break }
            target = parent
        }
        if let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let avail = values.volumeAvailableCapacityForImportantUsage
                ?? values.volumeAvailableCapacity.map(Int64.init)
            if let avail {
                let needed = requiredBytes + PlutoniumFastDLValidator.minFreeSpaceHeadroomBytes
                if avail < needed {
                    throw PlutoniumFastDLError.insufficientDiskSpace(required: needed, available: avail)
                }
            }
        }
    }

    private func emitProgress(phase: PlutoniumFastDLProgress.Phase, message: String, force: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        let result: (PlutoniumFastDLProgress, (@Sendable (PlutoniumFastDLProgress) -> Void)?)? = lock.withLock {
            if !force && (now - lastEmitTime) < 0.08 {
                return nil
            }
            lastEmitTime = now
            let dt = now - speedWindowStart
            if dt >= 0.25 {
                let instant = Double(speedWindowBytes) / dt
                smoothedBytesPerSec = smoothedBytesPerSec <= 0
                    ? instant
                    : (smoothedBytesPerSec * 0.65 + instant * 0.35)
                speedWindowStart = now
                speedWindowBytes = 0
            }
            let snap = PlutoniumFastDLProgress(
                phase: phase,
                serverName: serverName,
                address: address,
                fsGame: badge,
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
            return (snap, progressHandler)
        }
        if let (snap, handler) = result {
            handler?(snap)
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let decision: (allow: Bool, targetURL: URL?, fileLabel: String) = lock.withLock {
            guard var transfer = transfers[task.taskIdentifier] else { return (false, nil, "") }
            let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
            guard followRedirects else {
                transfer.failure = .redirectBlocked(file: fileLabel, reason: "Redirects are disabled for this engine.")
                transfers[task.taskIdentifier] = transfer
                return (false, nil, fileLabel)
            }
            transfer.redirectCount += 1
            if transfer.redirectCount > Self.maxRedirects {
                transfer.failure = .redirectBlocked(file: fileLabel, reason: "Too many redirects.")
                transfers[task.taskIdentifier] = transfer
                return (false, nil, fileLabel)
            }
            guard let targetURL = request.url,
                  PlutoniumFastDLValidator.validateFastDLURL(targetURL.absoluteString, serverIP: serverIP) != nil else {
                transfer.failure = .redirectBlocked(file: fileLabel, reason: "Invalid or restricted redirect URL.")
                transfers[task.taskIdentifier] = transfer
                return (false, nil, fileLabel)
            }
            transfers[task.taskIdentifier] = transfer
            return (true, targetURL, fileLabel)
        }
        guard decision.allow, let targetURL = decision.targetURL else {
            completionHandler(nil)
            return
        }
        if !PlutoniumFastDLValidator.verifyResolvedHostAllowed(targetURL, serverIP: serverIP) {
            lock.withLock {
                if var t = transfers[task.taskIdentifier] {
                    t.failure = .redirectBlocked(file: decision.fileLabel, reason: "Redirect host resolves to restricted address.")
                    transfers[task.taskIdentifier] = t
                }
            }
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
        let neededRemaining: Int64? = lock.withLock {
            guard var transfer = transfers[dataTask.taskIdentifier] else { return nil }
            let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
            if let http = response as? HTTPURLResponse {
                transfer.statusCode = http.statusCode
                guard http.statusCode == 200 else {
                    transfer.failure = .httpError(file: fileLabel, statusCode: http.statusCode)
                    transfers[dataTask.taskIdentifier] = transfer
                    return nil
                }
            }
            let expected = response.expectedContentLength > 0 ? response.expectedContentLength : (transfer.entry.expectedSize ?? 0)
            if expected > 0 {
                if expected > maxSingleFileBytes {
                    transfer.failure = .fileTooLarge(fileLabel, maxSingleFileBytes)
                    transfers[dataTask.taskIdentifier] = transfer
                    return nil
                }
                transfer.expectedBytes = expected
                totalExpectedBytes += expected
                if totalExpectedBytes > maxTotalDownloadBytes {
                    transfer.failure = .totalDownloadTooLarge(totalExpectedBytes)
                    transfers[dataTask.taskIdentifier] = transfer
                    return nil
                }
            }
            let rem = max(Int64(0), totalExpectedBytes - totalDownloadedBytes)
            transfers[dataTask.taskIdentifier] = transfer
            return rem
        }
        guard let neededRemaining else {
            completionHandler(.cancel)
            return
        }
        do {
            try checkFreeDiskSpace(requiredBytes: neededRemaining, at: gameRoot)
        } catch let err as PlutoniumFastDLError {
            lock.withLock {
                if var t = transfers[dataTask.taskIdentifier] {
                    t.failure = err
                    transfers[dataTask.taskIdentifier] = t
                }
            }
            completionHandler(.cancel)
            return
        } catch {}
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        let step: (handle: FileHandle, fileLabel: String, done: Int, total: Int)? = lock.withLock {
            guard var transfer = transfers[dataTask.taskIdentifier] else { return nil }
            let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent
            let nextFileBytes = transfer.receivedBytes + Int64(data.count)
            let nextTotalBytes = totalDownloadedBytes + Int64(data.count)
            if nextFileBytes > maxSingleFileBytes {
                transfer.failure = .fileTooLarge(fileLabel, maxSingleFileBytes)
                transfers[dataTask.taskIdentifier] = transfer
                return nil
            }
            if nextTotalBytes > maxTotalDownloadBytes {
                transfer.failure = .totalDownloadTooLarge(nextTotalBytes)
                transfers[dataTask.taskIdentifier] = transfer
                return nil
            }
            transfer.hasher.update(data)
            transfer.receivedBytes = nextFileBytes
            totalDownloadedBytes = nextTotalBytes
            speedWindowBytes += Int64(data.count)
            currentFile = fileLabel
            let done = completedDownloadFiles
            let total = totalDownloadFiles
            let handle = transfer.fileHandle
            transfers[dataTask.taskIdentifier] = transfer
            return (handle, fileLabel, done, total)
        }
        guard let step else {
            dataTask.cancel()
            return
        }
        do {
            try step.handle.write(contentsOf: data)
        } catch {
            lock.withLock {
                if var t = transfers[dataTask.taskIdentifier] {
                    t.failure = .ioError(file: step.fileLabel, detail: error.localizedDescription)
                    transfers[dataTask.taskIdentifier] = t
                }
            }
            dataTask.cancel()
            return
        }
        emitProgress(
            phase: .downloading,
            message: "Downloading \(min(step.done + 1, max(1, step.total))) of \(step.total) file\(step.total == 1 ? "" : "s")…",
            force: false
        )
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let completed: (transfer: ActiveTransfer, wasCancelled: Bool)? = lock.withLock {
            guard let t = transfers.removeValue(forKey: task.taskIdentifier) else { return nil }
            return (t, cancelledFlag)
        }
        guard let (transfer, wasCancelled) = completed else { return }
        let fileLabel = (transfer.entry.relativePath as NSString).lastPathComponent

        func rollbackBytes() {
            lock.withLock {
                totalExpectedBytes = max(0, totalExpectedBytes - transfer.expectedBytes)
                totalDownloadedBytes = max(0, totalDownloadedBytes - transfer.receivedBytes)
            }
        }

        do {
            try transfer.fileHandle.close()
        } catch {
            rollbackBytes()
            transfer.continuation.resume(throwing: PlutoniumFastDLError.ioError(file: fileLabel, detail: error.localizedDescription))
            return
        }

        if let recorded = transfer.failure {
            rollbackBytes()
            transfer.continuation.resume(throwing: recorded)
            return
        }
        if wasCancelled {
            rollbackBytes()
            transfer.continuation.resume(throwing: PlutoniumFastDLError.cancelled)
            return
        }
        if let error {
            rollbackBytes()
            let nsErr = error as NSError
            if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled {
                transfer.continuation.resume(throwing: PlutoniumFastDLError.cancelled)
            } else {
                transfer.continuation.resume(throwing: PlutoniumFastDLError.networkError(file: fileLabel, detail: error.localizedDescription))
            }
            return
        }
        if transfer.statusCode != 0 && transfer.statusCode != 200 {
            rollbackBytes()
            transfer.continuation.resume(throwing: PlutoniumFastDLError.httpError(file: fileLabel, statusCode: transfer.statusCode))
            return
        }
        transfer.continuation.resume(returning: (transfer.receivedBytes, transfer.hasher))
    }
}
