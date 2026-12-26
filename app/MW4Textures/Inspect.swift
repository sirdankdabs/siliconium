import Foundation
import Darwin
import SQLite3

struct InspectionReport: Encodable {
    let schemaVersion: Int
    let gameDirExists: Bool
    let cdnCatalogCount: Int
    let cdnStubCount: Int
    let totalChunks: Int
    let standardBytes: Int64
    let highBytes: Int64
    let ultraBytes: Int64
    let fsType: String
    let symlinksSupported: Bool
    let isReadOnly: Bool
    let iCloudDatalessCount: Int
    let xpakCacheExists: Bool
    let xpakCacheBytes: Int64
    let xpakShardCount: Int
    let xpakCacheIsSymlink: Bool
    let xpakCacheSymlinkTarget: String
    let sp26XpakCacheExists: Bool
    let sp26XpakCacheIsSymlink: Bool
    let sp26XpakCacheSymlinkTarget: String
    let goldbergIniPresent: Bool
    let goldbergOffline: Bool
    let goldbergBackupPresent: Bool
    let managedCacheDir: String
    let managedCacheBytes: Int64
    let managedCacheChunks: Int
    let managedCacheFreeBytes: Int64
    let mirrorKind: String
    let mirrorValid: Bool
    let mirrorChunks: Int
    let mirrorBytes: Int64
    let mirrorNote: String
}

struct MirrorValidationResult: Encodable {
    let kind: String
    let valid: Bool
    let chunks: Int
    let bytes: Int64
    let shards: Int
    let note: String
}

struct ClearCacheResult: Encodable {
    let ok: Bool
    let removedBytes: Int64?
    let removedFiles: Int?
    let error: String?
}

enum MW4Inspector {
    static let ownershipMarkerName = ".siliconium-mw4-texcache"
    private static let kapiHeaderSize: Int64 = 0x8000
    private static let kapiRecordSize = 20
    private static let maxChunkWireBytes: UInt64 = 256 * 1024 * 1024
    private static let maxChunkRawBytes: UInt64 = 512 * 1024 * 1024
    private static let standardRawCap: UInt64 = 4 * 1024 * 1024
    private static let highRawCap: UInt64 = 8 * 1024 * 1024
    private static let sfDatalessFlag: UInt32 = 0x40000000

    private struct ChunkKey: Hashable {
        let id: UInt64
        let wire: UInt64
        let flag: UInt32
    }

    private struct FileIdentity: Hashable {
        let dev: dev_t
        let ino: ino_t
    }

    // MARK: - Filesystem Helpers (Read-Only)

    static func lstatInfo(_ path: String) -> stat? {
        var sb = stat()
        if lstat(path, &sb) == 0 {
            return sb
        }
        return nil
    }

    static func statInfo(_ path: String) -> stat? {
        var sb = stat()
        if stat(path, &sb) == 0 {
            return sb
        }
        return nil
    }

    static func isRegularFile(_ sb: stat) -> Bool {
        (sb.st_mode & S_IFMT) == S_IFREG
    }

    static func isDirectory(_ sb: stat) -> Bool {
        (sb.st_mode & S_IFMT) == S_IFDIR
    }

    static func isSymlink(_ sb: stat) -> Bool {
        (sb.st_mode & S_IFMT) == S_IFLNK
    }

    static func readSymlinkTarget(_ path: String) -> String {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let n = readlink(path, &buf, Int(PATH_MAX))
        guard n > 0 else { return "" }
        buf[n] = 0
        return String(cString: buf)
    }

    static func fsInfo(for path: String) -> (fsType: String, isReadOnly: Bool, freeBytes: Int64)? {
        var st = statfs()
        guard statfs(path, &st) == 0 else { return nil }
        let fsType = withUnsafeBytes(of: &st.f_fstypename) { raw -> String in
            let ptr = raw.bindMemory(to: CChar.self)
            return String(cString: ptr.baseAddress!).lowercased()
        }
        let mountRO = (st.f_flags & UInt32(MNT_RDONLY)) != 0
        let writable = access(path, W_OK) == 0
        let freeBytes = Int64(st.f_bavail) * Int64(st.f_bsize)
        return (fsType, mountRO || !writable, freeBytes)
    }

    static func freeSpaceAtOrParent(_ path: String) -> Int64 {
        var cur = URL(fileURLWithPath: path).standardized.path
        for _ in 0..<32 {
            if let info = fsInfo(for: cur) {
                return info.freeBytes
            }
            let parent = (cur as NSString).deletingLastPathComponent
            if parent.isEmpty || parent == cur { break }
            cur = parent
        }
        return 0
    }

    static func listDirectoryNames(_ dir: String) -> [String] {
        guard let dp = opendir(dir) else { return [] }
        defer { closedir(dp) }
        var out: [String] = []
        while let ent = readdir(dp) {
            let name = withUnsafeBytes(of: &ent.pointee.d_name) { raw -> String in
                let ptr = raw.bindMemory(to: CChar.self)
                return String(cString: ptr.baseAddress!)
            }
            if name == "." || name == ".." { continue }
            out.append(name)
        }
        return out
    }

    // MARK: - KAPI Type-4 Parser

    private static func loadUInt32LE(_ buf: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(buf[offset])
            | (UInt32(buf[offset + 1]) << 8)
            | (UInt32(buf[offset + 2]) << 16)
            | (UInt32(buf[offset + 3]) << 24)
    }

    private static func loadUInt64LE(_ buf: [UInt8], _ offset: Int) -> UInt64 {
        let lo = UInt64(loadUInt32LE(buf, offset))
        let hi = UInt64(loadUInt32LE(buf, offset + 4))
        return lo | (hi << 32)
    }

    private static func parseKAPICDNFile(
        at path: String,
        seen: inout Set<ChunkKey>,
        totalChunks: inout Int,
        standardBytes: inout Int64,
        highBytes: inout Int64,
        ultraBytes: inout Int64
    ) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var sb = stat()
        guard fstat(fd, &sb) == 0, isRegularFile(sb) else { return false }
        let fileSize = Int64(sb.st_size)
        guard fileSize >= kapiHeaderSize else { return false }

        var magic = [UInt8](repeating: 0, count: 4)
        guard pread(fd, &magic, 4, 0) == 4 else { return false }
        guard magic[0] == 0x4B && magic[1] == 0x41 && magic[2] == 0x50 && magic[3] == 0x49 else {
            return false
        }

        guard lseek(fd, off_t(kapiHeaderSize), SEEK_SET) == off_t(kapiHeaderSize) else {
            return false
        }

        let bufSize = kapiRecordSize * 4096 // 81,920 bytes (exact multiple of 20)
        var buf = [UInt8](repeating: 0, count: bufSize)
        var leftover = 0

        while true {
            let n = read(fd, &buf[leftover], bufSize - leftover)
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            let total = leftover + n
            let complete = (total / kapiRecordSize) * kapiRecordSize

            var off = 0
            while off < complete {
                let id = loadUInt64LE(buf, off)
                let packed = loadUInt32LE(buf, off + 8)
                let field2 = loadUInt32LE(buf, off + 12)
                let raw = loadUInt32LE(buf, off + 16)
                off += kapiRecordSize

                if id == 0 && packed == 0 && field2 == 0 && raw == 0 {
                    continue
                }
                let wire = UInt64(packed >> 1)
                let flag = packed & 1
                guard field2 == 0,
                      wire > 0,
                      wire <= maxChunkWireBytes,
                      UInt64(raw) <= maxChunkRawBytes else {
                    continue
                }

                let key = ChunkKey(id: id, wire: wire, flag: flag)
                if seen.insert(key).inserted {
                    totalChunks += 1
                    ultraBytes += Int64(wire)
                    if UInt64(raw) <= highRawCap {
                        highBytes += Int64(wire)
                    }
                    if UInt64(raw) <= standardRawCap {
                        standardBytes += Int64(wire)
                    }
                }
            }

            leftover = total - complete
            if leftover > 0 {
                for i in 0..<leftover {
                    buf[i] = buf[complete + i]
                }
            }
        }

        return true
    }

    // MARK: - xpak_cache Scanner

    private static func scanXpakCacheDir(_ dirPath: String, seenDirs: inout Set<FileIdentity>) -> (shards: Int, bytes: Int64) {
        guard let dsb = statInfo(dirPath), isDirectory(dsb) else { return (0, 0) }
        let dirID = FileIdentity(dev: dsb.st_dev, ino: dsb.st_ino)
        guard seenDirs.insert(dirID).inserted else { return (0, 0) }

        let names = listDirectoryNames(dirPath)
        var xpakBases = Set<String>()
        var dataBases = Set<String>()
        var totalBytes: Int64 = 0

        for name in names {
            let full = (dirPath as NSString).appendingPathComponent(name)
            guard let sb = lstatInfo(full), isRegularFile(sb) else { continue }
            totalBytes += Int64(sb.st_size)
            let lc = name.lowercased()
            if lc.hasSuffix(".xpakdata") {
                dataBases.insert(String(lc.dropLast(9)))
            } else if lc.hasSuffix(".xpak") {
                xpakBases.insert(String(lc.dropLast(5)))
            }
        }

        let shardCount = xpakBases.intersection(dataBases).count
        return (shardCount, totalBytes)
    }

    // MARK: - Goldberg configs.main.ini Parser

    private static func inspectGoldberg(gameDir: String) -> (iniPresent: Bool, offline: Bool, backupPresent: Bool) {
        let iniPath = (gameDir as NSString).appendingPathComponent("sp26/steam_settings/configs.main.ini")
        let bakPath = iniPath + ".siliconium-bak"

        let iniPresent: Bool = {
            guard let sb = lstatInfo(iniPath), isRegularFile(sb) else { return false }
            return true
        }()
        let backupPresent: Bool = {
            guard let sb = lstatInfo(bakPath), isRegularFile(sb) else { return false }
            return true
        }()

        guard iniPresent else { return (false, false, backupPresent) }

        let fd = open(iniPath, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return (true, false, backupPresent) }
        defer { close(fd) }

        var sb = stat()
        guard fstat(fd, &sb) == 0, isRegularFile(sb), (sb.st_flags & sfDatalessFlag) == 0 else {
            return (true, false, backupPresent)
        }
        let maxRead = min(Int(sb.st_size), 256 * 1024)
        guard maxRead > 0 else { return (true, false, backupPresent) }

        var buf = [UInt8](repeating: 0, count: maxRead)
        let n = read(fd, &buf, maxRead)
        guard n > 0, let text = String(bytes: buf[0..<n], encoding: .utf8) ?? String(bytes: buf[0..<n], encoding: .isoLatin1) else {
            return (true, false, backupPresent)
        }

        var inConnectivity = false
        var offline = false
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("[") && line.hasSuffix("]") {
                let section = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces).lowercased()
                inConnectivity = (section == "main::connectivity")
                continue
            }
            guard inConnectivity else { continue }
            if let semi = line.firstIndex(where: { $0 == "#" || $0 == ";" }) {
                line = String(line[..<semi]).trimmingCharacters(in: .whitespaces)
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces).lowercased()
            if key == "offline" {
                offline = (val == "1" || val == "true")
            }
        }
        return (true, offline, backupPresent)
    }

    // MARK: - iCloud Dataless Counter (lstat only — never triggers downloads)

    private static func countDataless(gameDir: String) -> Int {
        var seen = Set<FileIdentity>()
        var count = 0

        func checkFile(_ path: String) {
            guard let sb = lstatInfo(path), isRegularFile(sb) else { return }
            let id = FileIdentity(dev: sb.st_dev, ino: sb.st_ino)
            guard seen.insert(id).inserted else { return }
            if (sb.st_flags & sfDatalessFlag) != 0 {
                count += 1
            }
        }

        let sp26Dir = (gameDir as NSString).appendingPathComponent("sp26")
        checkFile((sp26Dir as NSString).appendingPathComponent("sp26-cod.exe"))

        for name in listDirectoryNames(sp26Dir) {
            let lc = name.lowercased()
            if lc.hasSuffix(".xpak") || lc.hasSuffix(".xpakdata") {
                checkFile((sp26Dir as NSString).appendingPathComponent(name))
            }
        }
        for name in listDirectoryNames(gameDir) {
            let lc = name.lowercased()
            if lc.hasSuffix("_cdn.xpak") || lc.hasSuffix("_cdn_stub.xpak") {
                checkFile((gameDir as NSString).appendingPathComponent(name))
            }
        }
        for cacheRel in ["xpak_cache", "sp26/xpak_cache"] {
            let dir = (gameDir as NSString).appendingPathComponent(cacheRel)
            guard let dsb = lstatInfo(dir), isDirectory(dsb) else { continue }
            for name in listDirectoryNames(dir) {
                checkFile((dir as NSString).appendingPathComponent(name))
            }
        }
        return count
    }

    // MARK: - Managed Cache / Mirror Helpers

    static func isValidChunkFileName(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard bytes.count == 27 else { return false }
        guard bytes[16] == UInt8(ascii: "_"), bytes[25] == UInt8(ascii: "_") else { return false }
        guard bytes[26] == UInt8(ascii: "0") || bytes[26] == UInt8(ascii: "1") else { return false }
        for i in 0..<16 {
            if !isASCIIHex(bytes[i]) { return false }
        }
        for i in 17..<25 {
            if !isASCIIHex(bytes[i]) { return false }
        }
        return true
    }

    static func isASCIIHex(_ b: UInt8) -> Bool {
        (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
            || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "f"))
            || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "F"))
    }

    private static func isTwoHex(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        return bytes.count == 2 && isASCIIHex(bytes[0]) && isASCIIHex(bytes[1])
    }

    static func openSQLiteReadOnly(_ path: String) -> OpaquePointer? {
        guard let sb = lstatInfo(path), isRegularFile(sb) else { return nil }
        var db: OpaquePointer? = nil
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle = db {
            return handle
        }
        if let db { sqlite3_close(db) }
        db = nil
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "?#")
        let encoded = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
        let uri = "file:\(encoded)?immutable=1"
        if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK, let handle = db {
            return handle
        }
        if let db { sqlite3_close(db) }
        return nil
    }

    private static func sqliteTableColumns(_ db: OpaquePointer, table: String) -> Set<String> {
        var cols = Set<String>()
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return cols
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cstr = sqlite3_column_text(stmt, 1) {
                cols.insert(String(cString: cstr).lowercased())
            }
        }
        return cols
    }

    private static func querySQLiteCacheStats(dbPath: String) -> (hasChunksTable: Bool, chunks: Int, totalBytes: Int64)? {
        guard let db = openSQLiteReadOnly(dbPath) else { return nil }
        defer { sqlite3_close(db) }

        let chunkCols = sqliteTableColumns(db, table: "chunks")
        guard !chunkCols.isEmpty else { return (false, 0, 0) }

        let sizeCol: String? = ["size", "wire", "wire_len", "bytes"].first(where: { chunkCols.contains($0) })
        let statusFilter = chunkCols.contains("status") ? " WHERE status = 1" : ""
        let sql = sizeCol != nil
            ? "SELECT COUNT(*), COALESCE(SUM(\(sizeCol!)), 0) FROM chunks\(statusFilter);"
            : "SELECT COUNT(*), 0 FROM chunks\(statusFilter);"

        var chunks = 0
        var bytes: Int64 = 0
        var stmt: OpaquePointer? = nil
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                chunks = Int(sqlite3_column_int64(stmt, 0))
                bytes = sqlite3_column_int64(stmt, 1)
            }
        }

        let sideCols = sqliteTableColumns(db, table: "side_files")
        if sideCols.contains("size") {
            var sstmt: OpaquePointer? = nil
            if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(size), 0) FROM side_files;", -1, &sstmt, nil) == SQLITE_OK, let sstmt {
                defer { sqlite3_finalize(sstmt) }
                if sqlite3_step(sstmt) == SQLITE_ROW {
                    bytes += sqlite3_column_int64(sstmt, 0)
                }
            }
        }
        return (true, chunks, bytes)
    }

    private static func walkObjectsDir(_ objectsDir: String) -> (chunks: Int, bytes: Int64) {
        guard let sb = lstatInfo(objectsDir), isDirectory(sb) else { return (0, 0) }
        var chunks = 0
        var bytes: Int64 = 0
        for bucket in listDirectoryNames(objectsDir) {
            guard isTwoHex(bucket) else { continue }
            let bucketPath = (objectsDir as NSString).appendingPathComponent(bucket)
            guard let bsb = lstatInfo(bucketPath), isDirectory(bsb) else { continue }
            for name in listDirectoryNames(bucketPath) {
                guard isValidChunkFileName(name) else { continue }
                let full = (bucketPath as NSString).appendingPathComponent(name)
                guard let fsb = lstatInfo(full), isRegularFile(fsb) else { continue }
                chunks += 1
                bytes += Int64(fsb.st_size)
            }
        }
        return (chunks, bytes)
    }

    private static func walkRegularTreeBytes(_ rootDir: String, maxDepth: Int = 8) -> Int64 {
        guard maxDepth > 0, let sb = lstatInfo(rootDir), isDirectory(sb) else { return 0 }
        var total: Int64 = 0
        for name in listDirectoryNames(rootDir) {
            let full = (rootDir as NSString).appendingPathComponent(name)
            guard let esb = lstatInfo(full) else { continue }
            if isRegularFile(esb) {
                total += Int64(esb.st_size)
            } else if isDirectory(esb) {
                total += walkRegularTreeBytes(full, maxDepth: maxDepth - 1)
            }
        }
        return total
    }

    private static func inspectManagedCache(cacheDir: String) -> (bytes: Int64, chunks: Int, freeBytes: Int64) {
        let freeBytes = freeSpaceAtOrParent(cacheDir)
        guard let dsb = statInfo(cacheDir), isDirectory(dsb) else {
            return (0, 0, freeBytes)
        }
        let dbPath = (cacheDir as NSString).appendingPathComponent("index.sqlite")
        if let dbStats = querySQLiteCacheStats(dbPath: dbPath), dbStats.hasChunksTable {
            return (dbStats.totalBytes, dbStats.chunks, freeBytes)
        }
        let objStats = walkObjectsDir((cacheDir as NSString).appendingPathComponent("objects"))
        let sideBytes = walkRegularTreeBytes((cacheDir as NSString).appendingPathComponent("side"))
        return (objStats.bytes + sideBytes, objStats.chunks, freeBytes)
    }

    // MARK: - Subcommand: validate-mirror

    static func validateMirror(at dirPath: String) -> MirrorValidationResult {
        guard let dsb = statInfo(dirPath) else {
            return MirrorValidationResult(kind: "invalid", valid: false, chunks: 0, bytes: 0, shards: 0, note: "Folder does not exist.")
        }
        guard isDirectory(dsb) else {
            return MirrorValidationResult(kind: "invalid", valid: false, chunks: 0, bytes: 0, shards: 0, note: "Path is not a directory.")
        }

        // 1. Check ccs-mirror layout: objects/ + (index.sqlite with chunks table OR valid chunk files)
        let objectsDir = (dirPath as NSString).appendingPathComponent("objects")
        if let osb = lstatInfo(objectsDir), isDirectory(osb) {
            let dbPath = (dirPath as NSString).appendingPathComponent("index.sqlite")
            let dbStats = querySQLiteCacheStats(dbPath: dbPath)
            let hasDB = dbStats?.hasChunksTable ?? false
            var chunks = dbStats?.chunks ?? 0
            var bytes = dbStats?.totalBytes ?? 0

            if !hasDB || (chunks > 0 && bytes == 0) {
                let walked = walkObjectsDir(objectsDir)
                if !hasDB {
                    chunks = walked.chunks
                    bytes = walked.bytes + walkRegularTreeBytes((dirPath as NSString).appendingPathComponent("side"))
                } else if walked.bytes > 0 {
                    bytes = walked.bytes + walkRegularTreeBytes((dirPath as NSString).appendingPathComponent("side"))
                }
            }

            if hasDB || chunks > 0 {
                let unit = (chunks == 1) ? "chunk" : "chunks"
                let note = chunks > 0
                    ? "Valid local texture mirror (\(chunks) \(unit))."
                    : "Valid empty local texture mirror (0 chunks)."
                return MirrorValidationResult(kind: "ccs-mirror", valid: true, chunks: chunks, bytes: bytes, shards: 0, note: note)
            }
        }

        // 2. Check xpak-cache layout: cache_*_2.xpak + .xpakdata pairs
        let names = listDirectoryNames(dirPath)
        var xpakBases = Set<String>()
        var dataBases = Set<String>()
        var totalBytes: Int64 = 0
        for name in names {
            let full = (dirPath as NSString).appendingPathComponent(name)
            guard let sb = lstatInfo(full), isRegularFile(sb) else { continue }
            totalBytes += Int64(sb.st_size)
            let lc = name.lowercased()
            if lc.hasPrefix("cache_") && lc.hasSuffix("_2.xpak") {
                xpakBases.insert(String(lc.dropLast(5)))
            } else if lc.hasPrefix("cache_") && lc.hasSuffix("_2.xpakdata") {
                dataBases.insert(String(lc.dropLast(9)))
            }
        }
        let shards = xpakBases.intersection(dataBases).count
        if shards > 0 {
            let unit = (shards == 1) ? "shard pair" : "shard pairs"
            return MirrorValidationResult(
                kind: "xpak-cache",
                valid: true,
                chunks: 0,
                bytes: totalBytes,
                shards: shards,
                note: "Valid MW4 xpak_cache folder (\(shards) \(unit))."
            )
        }

        return MirrorValidationResult(
            kind: "invalid",
            valid: false,
            chunks: 0,
            bytes: 0,
            shards: 0,
            note: "No texture mirror (objects/ + index.sqlite) or xpak_cache shard pairs found."
        )
    }

    // MARK: - Subcommand: inspect

    static func inspect(gameDir: String, cacheDir: String?, mirrorDir: String?) -> InspectionReport {
        let gameStat = statInfo(gameDir)
        let gameExists = gameStat.map(isDirectory) ?? false

        var cdnCatalogCount = 0
        var cdnStubCount = 0
        var totalChunks = 0
        var standardBytes: Int64 = 0
        var highBytes: Int64 = 0
        var ultraBytes: Int64 = 0
        var fsType = ""
        var isReadOnly = true
        var symlinksSupported = false
        var iCloudDatalessCount = 0

        var xpakCacheExists = false
        var xpakCacheIsSymlink = false
        var xpakCacheSymlinkTarget = ""
        var sp26XpakCacheExists = false
        var sp26XpakCacheIsSymlink = false
        var sp26XpakCacheSymlinkTarget = ""
        var xpakCacheBytes: Int64 = 0
        var xpakShardCount = 0

        var goldbergIniPresent = false
        var goldbergOffline = false
        var goldbergBackupPresent = false

        if gameExists {
            if let info = fsInfo(for: gameDir) {
                fsType = info.fsType
                isReadOnly = info.isReadOnly
                symlinksSupported = !isReadOnly && (fsType == "apfs" || fsType == "hfs")
            }

            iCloudDatalessCount = countDataless(gameDir: gameDir)

            // Parse *_cdn.xpak and *_cdn_stub.xpak in sp26/ (and root if present)
            var seenChunks = Set<ChunkKey>()
            var seenFiles = Set<FileIdentity>()
            let searchDirs = [
                (gameDir as NSString).appendingPathComponent("sp26"),
                gameDir
            ]
            for dir in searchDirs {
                for name in listDirectoryNames(dir).sorted() {
                    let lc = name.lowercased()
                    let isStub = lc.hasSuffix("_cdn_stub.xpak")
                    let isCatalog = !isStub && lc.hasSuffix("_cdn.xpak")
                    guard isStub || isCatalog else { continue }

                    let full = (dir as NSString).appendingPathComponent(name)
                    guard let sb = lstatInfo(full), isRegularFile(sb) else { continue }
                    let fid = FileIdentity(dev: sb.st_dev, ino: sb.st_ino)
                    guard seenFiles.insert(fid).inserted else { continue }

                    if sb.st_size == 0 {
                        cdnStubCount += 1
                        continue
                    }
                    if (sb.st_flags & sfDatalessFlag) != 0 {
                        // Never trigger iCloud download during read-only inspection
                        if isStub { cdnStubCount += 1 } else { cdnCatalogCount += 1 }
                        continue
                    }

                    let parsed = parseKAPICDNFile(
                        at: full,
                        seen: &seenChunks,
                        totalChunks: &totalChunks,
                        standardBytes: &standardBytes,
                        highBytes: &highBytes,
                        ultraBytes: &ultraBytes
                    )
                    if parsed {
                        cdnCatalogCount += 1
                    } else if isStub {
                        cdnStubCount += 1
                    }
                }
            }

            // Inspect xpak_cache & sp26/xpak_cache
            let rootXpakPath = (gameDir as NSString).appendingPathComponent("xpak_cache")
            if let rsb = lstatInfo(rootXpakPath) {
                xpakCacheExists = true
                if isSymlink(rsb) {
                    xpakCacheIsSymlink = true
                    xpakCacheSymlinkTarget = readSymlinkTarget(rootXpakPath)
                }
            }
            let sp26XpakPath = (gameDir as NSString).appendingPathComponent("sp26/xpak_cache")
            if let ssb = lstatInfo(sp26XpakPath) {
                sp26XpakCacheExists = true
                if isSymlink(ssb) {
                    sp26XpakCacheIsSymlink = true
                    sp26XpakCacheSymlinkTarget = readSymlinkTarget(sp26XpakPath)
                }
            }

            var seenCacheDirs = Set<FileIdentity>()
            if xpakCacheExists {
                let res = scanXpakCacheDir(rootXpakPath, seenDirs: &seenCacheDirs)
                xpakShardCount += res.shards
                xpakCacheBytes += res.bytes
            }
            if sp26XpakCacheExists {
                let res = scanXpakCacheDir(sp26XpakPath, seenDirs: &seenCacheDirs)
                xpakShardCount += res.shards
                xpakCacheBytes += res.bytes
            }

            // Inspect Goldberg configs.main.ini
            let gb = inspectGoldberg(gameDir: gameDir)
            goldbergIniPresent = gb.iniPresent
            goldbergOffline = gb.offline
            goldbergBackupPresent = gb.backupPresent
        }

        // Managed cache stats
        let managedDir = cacheDir ?? ""
        var managedBytes: Int64 = 0
        var managedChunks = 0
        var managedFree: Int64 = 0
        if !managedDir.isEmpty {
            let cs = inspectManagedCache(cacheDir: managedDir)
            managedBytes = cs.bytes
            managedChunks = cs.chunks
            managedFree = cs.freeBytes
        }

        // Mirror validation
        var mirrorKind = "none"
        var mirrorValid = false
        var mirrorChunks = 0
        var mirrorBytes: Int64 = 0
        var mirrorNote = ""
        if let mDir = mirrorDir, !mDir.isEmpty {
            let mv = validateMirror(at: mDir)
            mirrorKind = mv.kind
            mirrorValid = mv.valid
            mirrorChunks = mv.chunks
            mirrorBytes = mv.bytes
            mirrorNote = mv.note
        }

        return InspectionReport(
            schemaVersion: 1,
            gameDirExists: gameExists,
            cdnCatalogCount: cdnCatalogCount,
            cdnStubCount: cdnStubCount,
            totalChunks: totalChunks,
            standardBytes: standardBytes,
            highBytes: highBytes,
            ultraBytes: ultraBytes,
            fsType: fsType,
            symlinksSupported: symlinksSupported,
            isReadOnly: isReadOnly,
            iCloudDatalessCount: iCloudDatalessCount,
            xpakCacheExists: xpakCacheExists,
            xpakCacheBytes: xpakCacheBytes,
            xpakShardCount: xpakShardCount,
            xpakCacheIsSymlink: xpakCacheIsSymlink,
            xpakCacheSymlinkTarget: xpakCacheSymlinkTarget,
            sp26XpakCacheExists: sp26XpakCacheExists,
            sp26XpakCacheIsSymlink: sp26XpakCacheIsSymlink,
            sp26XpakCacheSymlinkTarget: sp26XpakCacheSymlinkTarget,
            goldbergIniPresent: goldbergIniPresent,
            goldbergOffline: goldbergOffline,
            goldbergBackupPresent: goldbergBackupPresent,
            managedCacheDir: managedDir,
            managedCacheBytes: managedBytes,
            managedCacheChunks: managedChunks,
            managedCacheFreeBytes: managedFree,
            mirrorKind: mirrorKind,
            mirrorValid: mirrorValid,
            mirrorChunks: mirrorChunks,
            mirrorBytes: mirrorBytes,
            mirrorNote: mirrorNote
        )
    }

    // MARK: - Subcommand: clear-cache (Symlink-Safe + Ownership Marker Guard)

    private static func removeTreeNoFollow(dirFD: Int32, name: String, removedBytes: inout Int64, removedFiles: inout Int) {
        var sb = stat()
        guard fstatat(dirFD, name, &sb, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        if isDirectory(sb) {
            let subFD = openat(dirFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if subFD >= 0 {
                if let dp = fdopendir(subFD) {
                    var childNames: [String] = []
                    while let ent = readdir(dp) {
                        let cname = withUnsafeBytes(of: &ent.pointee.d_name) { raw -> String in
                            let ptr = raw.bindMemory(to: CChar.self)
                            return String(cString: ptr.baseAddress!)
                        }
                        if cname == "." || cname == ".." { continue }
                        childNames.append(cname)
                    }
                    // Keep subFD valid via dup before closedir, or use dirfd(dp) directly
                    let dfd = dirfd(dp)
                    for cname in childNames {
                        removeTreeNoFollow(dirFD: dfd, name: cname, removedBytes: &removedBytes, removedFiles: &removedFiles)
                    }
                    closedir(dp)
                } else {
                    close(subFD)
                }
            }
            _ = unlinkat(dirFD, name, AT_REMOVEDIR)
        } else {
            if isRegularFile(sb) {
                removedBytes += Int64(sb.st_size)
            }
            if unlinkat(dirFD, name, 0) == 0 {
                removedFiles += 1
            }
        }
    }

    static func clearCache(at cacheDir: String) -> ClearCacheResult {
        guard let rootSB = lstatInfo(cacheDir) else {
            if errno == ENOENT {
                return ClearCacheResult(ok: true, removedBytes: 0, removedFiles: 0, error: nil)
            }
            return ClearCacheResult(ok: false, removedBytes: nil, removedFiles: nil, error: "Cannot inspect cache directory (errno \(errno)).")
        }
        if isSymlink(rootSB) {
            return ClearCacheResult(ok: false, removedBytes: nil, removedFiles: nil, error: "Refusing to clear a symlinked cache directory.")
        }
        guard isDirectory(rootSB) else {
            return ClearCacheResult(ok: false, removedBytes: nil, removedFiles: nil, error: "Cache path is not a directory.")
        }

        let entries = listDirectoryNames(cacheDir)
        if entries.isEmpty {
            return ClearCacheResult(ok: true, removedBytes: 0, removedFiles: 0, error: nil)
        }

        let markerPath = (cacheDir as NSString).appendingPathComponent(ownershipMarkerName)
        guard let msb = lstatInfo(markerPath), isRegularFile(msb) else {
            return ClearCacheResult(
                ok: false,
                removedBytes: nil,
                removedFiles: nil,
                error: "Refusing to clear non-empty directory missing \(ownershipMarkerName) ownership marker."
            )
        }

        let rootFD = open(cacheDir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else {
            return ClearCacheResult(ok: false, removedBytes: nil, removedFiles: nil, error: "Cannot open cache directory safely (errno \(errno)).")
        }
        defer { close(rootFD) }

        var removedBytes: Int64 = 0
        var removedFiles = 0

        let managedTargets: Set<String> = [
            "objects", "side", "index.sqlite", "index.sqlite-wal", "index.sqlite-shm"
        ]
        for entry in entries {
            if entry == ownershipMarkerName { continue }
            if managedTargets.contains(entry) || entry.hasPrefix(".tmp-") {
                removeTreeNoFollow(dirFD: rootFD, name: entry, removedBytes: &removedBytes, removedFiles: &removedFiles)
            }
        }

        return ClearCacheResult(ok: true, removedBytes: removedBytes, removedFiles: removedFiles, error: nil)
    }
}
