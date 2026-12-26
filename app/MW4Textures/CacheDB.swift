import CryptoKit
import Darwin
import Foundation
import SQLite3

struct CachedObject {
    let data: Data
    let size: Int64
    let etag: String
    let meta: [String: String]
}

struct CachedObjectMeta {
    let size: Int64
    let etag: String
    let meta: [String: String]
}

enum CacheObjectKind {
    case chunk
    case sideFile

    var tableName: String {
        switch self {
        case .chunk: return "chunks"
        case .sideFile: return "side_files"
        }
    }
}

func computeMD5Hex(_ data: Data) -> String {
    let digest = Insecure.MD5.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
}

func normalizeETagHex(_ rawETag: String?) -> String? {
    guard var s = rawETag?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
        return nil
    }
    // Reject weak ETags for cryptographic integrity checks
    if s.hasPrefix("W/") || s.hasPrefix("w/") { return nil }
    if s.hasPrefix("\"") && s.hasSuffix("\"") && s.count >= 2 {
        s = String(s.dropFirst().dropLast())
    }
    let bytes = Array(s.utf8)
    guard bytes.count == 32 else { return nil }
    for b in bytes {
        if !MW4Inspector.isASCIIHex(b) { return nil }
    }
    return s.lowercased()
}

func isSafeHTTPHeaderName(_ name: String) -> Bool {
    guard !name.isEmpty, name.count <= 128 else { return false }
    for b in name.utf8 {
        let ok = (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
            || (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
            || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
            || b == UInt8(ascii: "-") || b == UInt8(ascii: "_") || b == UInt8(ascii: ".")
        if !ok { return false }
    }
    return true
}

func isSafeHTTPHeaderValue(_ value: String) -> Bool {
    guard value.count <= 4096 else { return false }
    for b in value.utf8 {
        if b == 0x0D || b == 0x0A || b == 0x00 || b == 0x7F || (b < 0x20 && b != 0x09) {
            return false
        }
    }
    return true
}

func quoteETag(_ rawOrHex: String) -> String {
    let trimmed = rawOrHex.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.hasPrefix("\"") && trimmed.hasSuffix("\"") {
        return trimmed
    }
    return "\"\(trimmed)\""
}

// MARK: - Symlink-Safe File I/O Helpers (Component-by-Component O_NOFOLLOW)

enum SafeFS {
    static func isSafeComponent(_ comp: String) -> Bool {
        guard !comp.isEmpty && comp != "." && comp != ".." else { return false }
        for scalar in comp.unicodeScalars {
            if scalar == "/" || scalar == "\\" || scalar.value == 0 {
                return false
            }
        }
        return true
    }

    static func openReadNoFollow(rootFD: Int32, components: [String]) -> (fd: Int32, size: Int64)? {
        guard !components.isEmpty, components.allSatisfy(isSafeComponent) else { return nil }
        var curFD = rootFD
        var openedFDs: [Int32] = []
        defer {
            for fd in openedFDs { close(fd) }
        }

        for i in 0..<(components.count - 1) {
            let nextFD = openat(curFD, components[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard nextFD >= 0 else { return nil }
            openedFDs.append(nextFD)
            curFD = nextFD
        }

        let fileFD = openat(curFD, components[components.count - 1], O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fileFD >= 0 else { return nil }

        var sb = stat()
        guard fstat(fileFD, &sb) == 0, MW4Inspector.isRegularFile(sb) else {
            close(fileFD)
            return nil
        }
        return (fileFD, Int64(sb.st_size))
    }

    static func readAll(fd: Int32, expectedSize: Int64) -> Data? {
        guard expectedSize >= 0 && expectedSize <= 256 * 1024 * 1024 else { return nil }
        if expectedSize == 0 { return Data() }
        var data = Data(count: Int(expectedSize))
        var offset = 0
        let target = Int(expectedSize)
        let ok = data.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            while offset < target {
                let n = read(fd, base.advanced(by: offset), target - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                offset += n
            }
            return true
        }
        return ok ? data : nil
    }

    static func readSlice(fd: Int32, start: Int64, length: Int64) -> Data? {
        guard start >= 0, length >= 0, length <= 256 * 1024 * 1024 else { return nil }
        if length == 0 { return Data() }
        var data = Data(count: Int(length))
        var offset = 0
        let target = Int(length)
        let ok = data.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            while offset < target {
                let n = pread(fd, base.advanced(by: offset), target - offset, off_t(start + Int64(offset)))
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                offset += n
            }
            return true
        }
        return ok ? data : nil
    }

    static func atomicWriteNoFollow(rootFD: Int32, dirComponents: [String], fileName: String, data: Data) -> Bool {
        guard isSafeComponent(fileName), dirComponents.allSatisfy(isSafeComponent) else { return false }
        var curFD = rootFD
        var openedFDs: [Int32] = []
        defer {
            for fd in openedFDs { close(fd) }
        }

        for comp in dirComponents {
            if mkdirat(curFD, comp, 0o755) != 0 && errno != EEXIST {
                return false
            }
            let nextFD = openat(curFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard nextFD >= 0 else { return false }
            openedFDs.append(nextFD)
            curFD = nextFD
        }

        let tmpName = ".tmp-\(UUID().uuidString)"
        let fd = openat(curFD, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return false }

        let wroteOK = data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return data.isEmpty }
            var offset = 0
            while offset < data.count {
                let n = write(fd, base.advanced(by: offset), data.count - offset)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += n
            }
            return true
        }
        let closedOK = (close(fd) == 0)
        guard wroteOK && closedOK else {
            _ = unlinkat(curFD, tmpName, 0)
            return false
        }
        if renameat(curFD, tmpName, curFD, fileName) != 0 {
            _ = unlinkat(curFD, tmpName, 0)
            return false
        }
        return true
    }

    @discardableResult
    static func unlinkNoFollow(rootFD: Int32, components: [String]) -> Bool {
        guard !components.isEmpty, components.allSatisfy(isSafeComponent) else { return false }
        var curFD = rootFD
        var openedFDs: [Int32] = []
        defer {
            for fd in openedFDs { close(fd) }
        }
        for i in 0..<(components.count - 1) {
            let nextFD = openat(curFD, components[i], O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if nextFD < 0 {
                return errno == ENOENT
            }
            openedFDs.append(nextFD)
            curFD = nextFD
        }
        if unlinkat(curFD, components[components.count - 1], 0) == 0 {
            return true
        }
        return errno == ENOENT
    }

    static func freeBytes(fd: Int32) -> Int64 {
        var st = statfs()
        guard fstatfs(fd, &st) == 0 else { return 0 }
        return Int64(st.f_bavail) * Int64(st.f_bsize)
    }

    static func atomicWriteFile(at path: String, content: String) -> Bool {
        let dir = (path as NSString).deletingLastPathComponent
        let base = (path as NSString).lastPathComponent
        let targetDir = dir.isEmpty ? "." : dir
        if MW4Inspector.statInfo(targetDir) == nil {
            try? FileManager.default.createDirectory(atPath: targetDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }
        let dirFD = open(targetDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard dirFD >= 0 else { return false }
        defer { close(dirFD) }
        return atomicWriteNoFollow(rootFD: dirFD, dirComponents: [], fileName: base, data: Data(content.utf8))
    }
}

// MARK: - Read-Only Mirror Reader (ccs-mirror)

/// Fixed-capacity FIFO cache bounding verified object metadata in long sessions.
private struct BoundedMetaCache {
    let capacity: Int
    private var dict: [String: CachedObjectMeta] = [:]
    private var order: [String] = []
    private var head = 0

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func get(_ key: String) -> CachedObjectMeta? {
        dict[key]
    }

    mutating func set(_ key: String, value: CachedObjectMeta) {
        if dict[key] != nil {
            dict[key] = value
            return
        }
        while dict.count >= capacity, head < order.count {
            let oldest = order[head]
            head += 1
            dict.removeValue(forKey: oldest)
        }
        if head >= 1024 && head * 2 >= order.count {
            order.removeFirst(head)
            head = 0
        }
        dict[key] = value
        order.append(key)
    }
}

final class ReadOnlyMirror {
    private var rootFD: Int32
    private var db: OpaquePointer?
    private let dbLock = NSLock()
    private let memoLock = NSLock()
    private var verifiedChunks = BoundedMetaCache(capacity: 16_384)
    private var verifiedSides = BoundedMetaCache(capacity: 4_096)

    // Schema adaptation flags for mirror's index.sqlite
    private var chunkHasKey = false
    private var chunkHasRelPath = false
    private var chunkHasID = false
    private var chunkHasStatus = false
    private var chunkHasFlag = false
    private var chunkWireCol: String? = nil
    private var chunkETagCol: String? = nil
    private var chunkMetaJSONCol: String? = nil
    private var chunkCodKeyCol: String? = nil
    private var sideTablePresent = false

    init?(mirrorDir: String) {
        let fd = open(mirrorDir, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let objFD = openat(fd, "objects", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard objFD >= 0 else {
            close(fd)
            return nil
        }
        close(objFD)
        self.rootFD = fd

        let dbPath = (mirrorDir as NSString).appendingPathComponent("index.sqlite")
        if let handle = MW4Inspector.openSQLiteReadOnly(dbPath) {
            self.db = handle
            inspectSchema(handle)
        }
    }

    deinit {
        closeResources()
    }

    func closeResources() {
        dbLock.lock()
        if let handle = db {
            sqlite3_close_v2(handle)
            db = nil
        }
        if rootFD >= 0 {
            close(rootFD)
            rootFD = -1
        }
        dbLock.unlock()
    }

    private func inspectSchema(_ handle: OpaquePointer) {
        func colsOf(_ table: String) -> Set<String> {
            var cols = Set<String>()
            var stmt: OpaquePointer? = nil
            guard sqlite3_prepare_v2(handle, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else {
                return cols
            }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let c = sqlite3_column_text(stmt, 1) {
                    cols.insert(String(cString: c).lowercased())
                }
            }
            return cols
        }
        let cCols = colsOf("chunks")
        chunkHasKey = cCols.contains("key")
        chunkHasRelPath = cCols.contains("rel_path")
        chunkHasID = cCols.contains("id")
        chunkHasStatus = cCols.contains("status")
        chunkHasFlag = cCols.contains("flag")
        chunkWireCol = ["wire", "wire_len"].first(where: { cCols.contains($0) })
        chunkETagCol = ["etag", "md5"].first(where: { cCols.contains($0) })
        chunkMetaJSONCol = ["meta_json", "headers_json"].first(where: { cCols.contains($0) })
        chunkCodKeyCol = ["cod_key", "x_amz_meta_cod_key"].first(where: { cCols.contains($0) })

        let sCols = colsOf("side_files")
        sideTablePresent = sCols.contains("key") && sCols.contains("meta_json")
    }

    private enum SQLBindArg {
        case text(String)
        case int64(Int64)
    }

    private func lookupChunkMetadata(key: String, bucket: String, relPath: String, idHex: String, expectedWire: Int64, flag: String) -> (expectedETag: String?, meta: [String: String]) {
        dbLock.lock()
        defer { dbLock.unlock() }
        guard let db else { return (nil, [:]) }

        var selectCols: [String] = []
        if let e = chunkETagCol { selectCols.append(e) } else { selectCols.append("''") }
        if let m = chunkMetaJSONCol { selectCols.append(m) } else { selectCols.append("''") }
        if let k = chunkCodKeyCol { selectCols.append(k) } else { selectCols.append("''") }
        let selectList = selectCols.joined(separator: ",")
        let statusClause = chunkHasStatus ? " AND status = 1" : ""

        var queries: [(String, [SQLBindArg])] = []
        if chunkHasKey {
            queries.append(("SELECT \(selectList) FROM chunks WHERE key = ?\(statusClause) LIMIT 1;", [.text(key)]))
            queries.append(("SELECT \(selectList) FROM chunks WHERE key = ?\(statusClause) LIMIT 1;", [.text("\(bucket)/\(key)")]))
            queries.append(("SELECT \(selectList) FROM chunks WHERE key = ?\(statusClause) LIMIT 1;", [.text(relPath)]))
        }
        if chunkHasRelPath {
            queries.append(("SELECT \(selectList) FROM chunks WHERE rel_path = ?\(statusClause) LIMIT 1;", [.text(relPath)]))
        }
        if chunkHasID {
            var idExtraWhere = statusClause
            var idExtraBinds: [SQLBindArg] = []
            if let wireCol = chunkWireCol {
                idExtraWhere += " AND \(wireCol) = ?"
                idExtraBinds.append(.int64(expectedWire))
            }
            if chunkHasFlag, let flagInt = Int64(flag) {
                idExtraWhere += " AND flag = ?"
                idExtraBinds.append(.int64(flagInt))
            }
            let idSQL = "SELECT \(selectList) FROM chunks WHERE id = ?\(idExtraWhere) LIMIT 1;"
            if let u64 = UInt64(idHex, radix: 16) {
                let i64 = Int64(bitPattern: u64)
                queries.append((idSQL, [.int64(i64)] + idExtraBinds))
            }
            queries.append((idSQL, [.text(idHex)] + idExtraBinds))
        }

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (sql, args) in queries {
            var stmt: OpaquePointer? = nil
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
            defer { sqlite3_finalize(stmt) }
            for (idx, arg) in args.enumerated() {
                let param = Int32(idx + 1)
                switch arg {
                case .text(let s):
                    sqlite3_bind_text(stmt, param, s, -1, transient)
                case .int64(let v):
                    sqlite3_bind_int64(stmt, param, v)
                }
            }
            if sqlite3_step(stmt) == SQLITE_ROW {
                let rawETag = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
                let rawMeta = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
                let rawCodKey = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
                var meta = parseMetaJSON(rawMeta)
                if let ck = rawCodKey, !ck.isEmpty, isSafeHTTPHeaderValue(ck), meta["x-amz-meta-cod-key"] == nil {
                    meta["x-amz-meta-cod-key"] = ck
                }
                return (normalizeETagHex(rawETag), meta)
            }
        }
        return (nil, [:])
    }

    private func lookupSideMetadata(key: String) -> (expectedETag: String?, meta: [String: String]) {
        dbLock.lock()
        defer { dbLock.unlock() }
        guard let db, sideTablePresent else { return (nil, [:]) }
        var stmt: OpaquePointer? = nil
        guard sqlite3_prepare_v2(db, "SELECT etag, meta_json FROM side_files WHERE key = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return (nil, [:])
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        if sqlite3_step(stmt) == SQLITE_ROW {
            let rawETag = sqlite3_column_text(stmt, 0).map { String(cString: $0) }
            let rawMeta = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
            return (normalizeETagHex(rawETag), parseMetaJSON(rawMeta))
        }
        return (nil, [:])
    }

    func fetchChunk(bucket: String, fileName: String, idHex: String, expectedWire: Int64, flag: String, headOnly: Bool, range: (Int64, Int64)?) -> (meta: CachedObjectMeta, body: Data)? {
        let components = ["objects", bucket, fileName]
        let relPath = components.joined(separator: "/")

        guard let (fd, size) = SafeFS.openReadNoFollow(rootFD: rootFD, components: components) else {
            return nil
        }
        defer { close(fd) }
        guard size == expectedWire else { return nil }

        memoLock.lock()
        let memo = verifiedChunks.get(relPath)
        memoLock.unlock()

        if let memo, memo.size == size {
            if headOnly {
                return (memo, Data())
            }
            if let (start, end) = range {
                guard let slice = SafeFS.readSlice(fd: fd, start: start, length: end - start + 1) else { return nil }
                return (memo, slice)
            }
            guard let full = SafeFS.readAll(fd: fd, expectedSize: size) else { return nil }
            return (memo, full)
        }

        // First access: verify MD5 (and compare against mirror index.sqlite ETag if present)
        guard let full = SafeFS.readAll(fd: fd, expectedSize: size) else { return nil }
        let md5 = computeMD5Hex(full)
        let dbInfo = lookupChunkMetadata(key: fileName, bucket: bucket, relPath: relPath, idHex: idHex, expectedWire: expectedWire, flag: flag)
        if let expectedETag = dbInfo.expectedETag, expectedETag != md5 {
            return nil
        }
        let metaObj = CachedObjectMeta(size: size, etag: quoteETag(md5), meta: dbInfo.meta)
        memoLock.lock()
        verifiedChunks.set(relPath, value: metaObj)
        memoLock.unlock()

        if headOnly { return (metaObj, Data()) }
        if let (start, end) = range {
            return (metaObj, full.subdata(in: Int(start)..<(Int(end) + 1)))
        }
        return (metaObj, full)
    }

    func fetchSideFile(key: String, sideComponents: [String], headOnly: Bool, range: (Int64, Int64)?) -> (meta: CachedObjectMeta, body: Data)? {
        let components = ["side"] + sideComponents
        let relPath = components.joined(separator: "/")

        guard let (fd, size) = SafeFS.openReadNoFollow(rootFD: rootFD, components: components) else {
            return nil
        }
        defer { close(fd) }

        memoLock.lock()
        let memo = verifiedSides.get(relPath)
        memoLock.unlock()

        if let memo, memo.size == size {
            if headOnly { return (memo, Data()) }
            if let (start, end) = range {
                guard let slice = SafeFS.readSlice(fd: fd, start: start, length: end - start + 1) else { return nil }
                return (memo, slice)
            }
            guard let full = SafeFS.readAll(fd: fd, expectedSize: size) else { return nil }
            return (memo, full)
        }

        guard let full = SafeFS.readAll(fd: fd, expectedSize: size) else { return nil }
        let md5 = computeMD5Hex(full)
        let dbInfo = lookupSideMetadata(key: key)
        if let expectedETag = dbInfo.expectedETag, expectedETag != md5 {
            return nil
        }
        let metaObj = CachedObjectMeta(size: size, etag: quoteETag(md5), meta: dbInfo.meta)
        memoLock.lock()
        verifiedSides.set(relPath, value: metaObj)
        memoLock.unlock()

        if headOnly { return (metaObj, Data()) }
        if let (start, end) = range {
            return (metaObj, full.subdata(in: Int(start)..<(Int(end) + 1)))
        }
        return (metaObj, full)
    }
}

// MARK: - Managed SQLite WAL Write-Through Cache

func parseMetaJSON(_ text: String?) -> [String: String] {
    guard let text, !text.isEmpty, let data = text.data(using: .utf8),
          let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String] else {
        return [:]
    }
    var out: [String: String] = [:]
    for (k, v) in dict {
        let lk = k.lowercased()
        if lk.hasPrefix("x-amz-meta-") && isSafeHTTPHeaderName(lk) && isSafeHTTPHeaderValue(v) {
            out[lk] = v
        }
    }
    return out
}

func encodeMetaJSON(_ meta: [String: String]) -> String {
    var filtered: [String: String] = [:]
    for (k, v) in meta {
        let lk = k.lowercased()
        if lk.hasPrefix("x-amz-meta-") && isSafeHTTPHeaderName(lk) && isSafeHTTPHeaderValue(v) {
            filtered[lk] = v
        }
    }
    guard let data = try? JSONSerialization.data(withJSONObject: filtered, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else {
        return "{}"
    }
    return text
}

final class ManagedCacheDB {
    static let freeSpaceReserveBytes: Int64 = 10 * 1024 * 1024 * 1024 // 10 GiB reserve

    private let cacheDir: String
    private var rootFD: Int32
    private let limitBytes: Int64
    private let queue = DispatchQueue(label: "io.siliconium.mw4textures.cachedb")
    private var db: OpaquePointer?
    private var closed = false

    init(cacheDir: String, limitGB: Int) throws {
        self.cacheDir = cacheDir
        self.limitBytes = Int64(max(1, limitGB)) * 1024 * 1024 * 1024

        // Safety guard: refuse symlinks or unrelated non-empty directories
        if let sb = MW4Inspector.lstatInfo(cacheDir) {
            if MW4Inspector.isSymlink(sb) {
                throw NSError(domain: "MW4Textures", code: 1, userInfo: [NSLocalizedDescriptionKey: "Refusing to use symlinked cache directory."])
            }
            guard MW4Inspector.isDirectory(sb) else {
                throw NSError(domain: "MW4Textures", code: 1, userInfo: [NSLocalizedDescriptionKey: "Cache path is not a directory."])
            }
            let markerPath = (cacheDir as NSString).appendingPathComponent(MW4Inspector.ownershipMarkerName)
            if MW4Inspector.lstatInfo(markerPath) == nil {
                // Without Siliconium's ownership marker, only accept an empty directory
                // (or an otherwise-empty directory holding only .DS_Store / xpak_cache).
                // Never claim ownership of an existing CCS mirror (objects/ / side/ / index.sqlite).
                let entries = MW4Inspector.listDirectoryNames(cacheDir)
                let allowedExisting: Set<String> = ["xpak_cache", ".DS_Store"]
                let foreign = entries.filter { !allowedExisting.contains($0) }
                if !foreign.isEmpty {
                    throw NSError(domain: "MW4Textures", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "Refusing to initialize cache in unrelated non-empty directory missing \(MW4Inspector.ownershipMarkerName)."
                    ])
                }
            } else if let msb = MW4Inspector.lstatInfo(markerPath), MW4Inspector.isSymlink(msb) {
                throw NSError(domain: "MW4Textures", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Refusing symlinked cache ownership marker."
                ])
            }
        } else {
            try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        }

        let dbPath = (cacheDir as NSString).appendingPathComponent("index.sqlite")
        if let dbSB = MW4Inspector.lstatInfo(dbPath), MW4Inspector.isSymlink(dbSB) {
            throw NSError(domain: "MW4Textures", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Refusing symlinked cache database index.sqlite."
            ])
        }

        let fd = open(cacheDir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw NSError(domain: "MW4Textures", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Cannot open cache directory safely."])
        }
        self.rootFD = fd

        var handle: OpaquePointer? = nil
        guard sqlite3_open_v2(dbPath, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let db = handle else {
            if let handle { sqlite3_close(handle) }
            close(fd)
            throw NSError(domain: "MW4Textures", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to open SQLite cache index."])
        }
        self.db = db

        let schema = """
        PRAGMA journal_mode=WAL;
        PRAGMA synchronous=NORMAL;
        PRAGMA busy_timeout=5000;
        CREATE TABLE IF NOT EXISTS chunks (
            key TEXT PRIMARY KEY,
            rel_path TEXT NOT NULL,
            size INTEGER NOT NULL,
            etag TEXT NOT NULL,
            meta_json TEXT NOT NULL,
            last_used INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_chunks_last_used ON chunks(last_used);
        CREATE TABLE IF NOT EXISTS side_files (
            key TEXT PRIMARY KEY,
            rel_path TEXT NOT NULL,
            size INTEGER NOT NULL,
            etag TEXT NOT NULL,
            meta_json TEXT NOT NULL,
            last_used INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_side_files_last_used ON side_files(last_used);
        """
        if sqlite3_exec(db, schema, nil, nil, nil) != SQLITE_OK {
            let err = sqlite3_errmsg(db).map { String(cString: $0) } ?? "unknown sqlite error"
            sqlite3_close(db)
            close(fd)
            throw NSError(domain: "MW4Textures", code: 3, userInfo: [NSLocalizedDescriptionKey: "SQLite init failed: \(err)"])
        }

        // Write ownership marker and object subdirs ONLY AFTER SQLite initialized cleanly
        guard SafeFS.atomicWriteNoFollow(
            rootFD: fd,
            dirComponents: [],
            fileName: MW4Inspector.ownershipMarkerName,
            data: Data("siliconium-mw4-texcache-v1\n".utf8)
        ) else {
            sqlite3_close(db)
            close(fd)
            throw NSError(domain: "MW4Textures", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to write cache ownership marker."])
        }
        _ = mkdirat(fd, "objects", 0o755)
        _ = mkdirat(fd, "side", 0o755)
    }

    deinit {
        closeCleanly()
    }

    func closeCleanly() {
        queue.sync {
            guard !closed else { return }
            closed = true
            if let db {
                var logFrames: Int32 = 0
                var ckptFrames: Int32 = 0
                _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &ckptFrames)
                sqlite3_close_v2(db)
                self.db = nil
            }
            if rootFD >= 0 {
                close(rootFD)
                rootFD = -1
            }
        }
    }

    private static func validatedRelComponents(_ relPath: String, kind: CacheObjectKind) -> [String]? {
        guard !relPath.isEmpty, !relPath.hasPrefix("/"), !relPath.contains("\\"), !relPath.contains("\0") else {
            return nil
        }
        let comps = relPath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard comps.allSatisfy(SafeFS.isSafeComponent) else { return nil }
        switch kind {
        case .chunk:
            // Must be strictly objects/<2-hex-bucket>/<fileName>
            guard comps.count == 3, comps[0] == "objects", comps[1].count == 2,
                  comps[1].allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) || ("A"..."F").contains($0) }) else {
                return nil
            }
        case .sideFile:
            guard comps.count >= 2, comps[0] == "side" else { return nil }
        }
        return comps
    }

    func fetch(kind: CacheObjectKind, key: String, expectedSize: Int64?, headOnly: Bool, range: (Int64, Int64)?) -> (meta: CachedObjectMeta, body: Data)? {
        let lookup: (relPath: String, size: Int64, etag: String, meta: [String: String])? = queue.sync {
            guard !closed, let db else { return nil }
            let sql = "SELECT rel_path, size, etag, meta_json FROM \(kind.tableName) WHERE key = ? LIMIT 1;"
            var stmt: OpaquePointer? = nil
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            guard let rpC = sqlite3_column_text(stmt, 0) else { return nil }
            let relPath = String(cString: rpC)
            let size = sqlite3_column_int64(stmt, 1)
            let etag = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let metaRaw = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
            return (relPath, size, etag, parseMetaJSON(metaRaw))
        }

        guard let row = lookup else { return nil }
        if let expectedSize, row.size != expectedSize {
            deleteRow(kind: kind, key: key)
            return nil
        }

        guard let comps = Self.validatedRelComponents(row.relPath, kind: kind),
              let (fd, diskSize) = SafeFS.openReadNoFollow(rootFD: rootFD, components: comps) else {
            deleteRow(kind: kind, key: key)
            return nil
        }
        defer { close(fd) }

        guard diskSize == row.size else {
            deleteRow(kind: kind, key: key)
            return nil
        }

        // Touch last_used asynchronously or inline (very fast indexed update)
        touchLastUsed(kind: kind, key: key)

        let metaObj = CachedObjectMeta(size: row.size, etag: quoteETag(row.etag), meta: row.meta)
        if headOnly {
            return (metaObj, Data())
        }
        if let (start, end) = range {
            guard let slice = SafeFS.readSlice(fd: fd, start: start, length: end - start + 1) else { return nil }
            return (metaObj, slice)
        }
        guard let full = SafeFS.readAll(fd: fd, expectedSize: diskSize) else { return nil }
        return (metaObj, full)
    }

    private func touchLastUsed(kind: CacheObjectKind, key: String) {
        let now = Int64(Date().timeIntervalSince1970)
        queue.sync {
            guard !closed, let db else { return }
            let sql = "UPDATE \(kind.tableName) SET last_used = ? WHERE key = ?;"
            var stmt: OpaquePointer? = nil
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, now)
            sqlite3_bind_text(stmt, 2, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            _ = sqlite3_step(stmt)
        }
    }

    private func deleteRow(kind: CacheObjectKind, key: String) {
        queue.sync {
            guard !closed, let db else { return }
            let sql = "DELETE FROM \(kind.tableName) WHERE key = ?;"
            var stmt: OpaquePointer? = nil
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            _ = sqlite3_step(stmt)
        }
    }

    /// Persist object atomically if free space >= 10 GiB reserve and <= limitGB.
    /// Returns true if persisted, false if skipped (e.g., low disk space).
    @discardableResult
    func store(kind: CacheObjectKind, key: String, dirComponents: [String], fileName: String, data: Data, etag: String, meta: [String: String]) -> Bool {
        let objSize = Int64(data.count)
        guard objSize <= limitBytes else { return false }

        let avail = SafeFS.freeBytes(fd: rootFD)
        if avail < Self.freeSpaceReserveBytes + objSize {
            return false
        }

        let relPath = (dirComponents + [fileName]).joined(separator: "/")
        let metaJSON = encodeMetaJSON(meta)
        let now = Int64(Date().timeIntervalSince1970)
        let quotedETag = quoteETag(etag)

        return queue.sync {
            guard !closed, let db else { return false }

            // Enforce --limit-gb via LRU eviction before persisting
            guard evictToFitLocked(db: db, incomingBytes: objSize) else {
                return false
            }

            // Re-check free space reserve after any eviction
            let postAvail = SafeFS.freeBytes(fd: rootFD)
            if postAvail < Self.freeSpaceReserveBytes + objSize {
                return false
            }

            guard Self.validatedRelComponents(relPath, kind: kind) != nil,
                  SafeFS.atomicWriteNoFollow(rootFD: rootFD, dirComponents: dirComponents, fileName: fileName, data: data) else {
                return false
            }

            let sql = """
            INSERT OR REPLACE INTO \(kind.tableName) (key, rel_path, size, etag, meta_json, last_used)
            VALUES (?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer? = nil
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                _ = SafeFS.unlinkNoFollow(rootFD: rootFD, components: dirComponents + [fileName])
                return false
            }
            defer { sqlite3_finalize(stmt) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, key, -1, transient)
            sqlite3_bind_text(stmt, 2, relPath, -1, transient)
            sqlite3_bind_int64(stmt, 3, objSize)
            sqlite3_bind_text(stmt, 4, quotedETag, -1, transient)
            sqlite3_bind_text(stmt, 5, metaJSON, -1, transient)
            sqlite3_bind_int64(stmt, 6, now)
            if sqlite3_step(stmt) != SQLITE_DONE {
                _ = SafeFS.unlinkNoFollow(rootFD: rootFD, components: dirComponents + [fileName])
                return false
            }
            return true
        }
    }

    private func totalTrackedBytesLocked(db: OpaquePointer) -> Int64 {
        var total: Int64 = 0
        for tbl in ["chunks", "side_files"] {
            var stmt: OpaquePointer? = nil
            if sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(size), 0) FROM \(tbl);", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    total += sqlite3_column_int64(stmt, 0)
                }
            }
        }
        return total
    }

    private func evictToFitLocked(db: OpaquePointer, incomingBytes: Int64) -> Bool {
        var total = totalTrackedBytesLocked(db: db)
        guard total + incomingBytes > limitBytes else { return true }

        let selectSQL = """
        SELECT tbl, key, rel_path, size FROM (
            SELECT 'chunks' AS tbl, key, rel_path, size, last_used FROM chunks
            UNION ALL
            SELECT 'side_files' AS tbl, key, rel_path, size, last_used FROM side_files
        ) ORDER BY last_used ASC LIMIT 64;
        """

        while total + incomingBytes > limitBytes {
            var victims: [(tbl: String, key: String, relPath: String, size: Int64)] = []
            var stmt: OpaquePointer? = nil
            if sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let tC = sqlite3_column_text(stmt, 0),
                          let kC = sqlite3_column_text(stmt, 1),
                          let rC = sqlite3_column_text(stmt, 2) else { continue }
                    victims.append((
                        String(cString: tC),
                        String(cString: kC),
                        String(cString: rC),
                        sqlite3_column_int64(stmt, 3)
                    ))
                }
            }
            if victims.isEmpty { break }

            var madeProgress = false
            for v in victims {
                guard total + incomingBytes > limitBytes else { break }
                let kind: CacheObjectKind = (v.tbl == "chunks") ? .chunk : .sideFile
                let unlinked: Bool
                if let comps = Self.validatedRelComponents(v.relPath, kind: kind) {
                    unlinked = SafeFS.unlinkNoFollow(rootFD: rootFD, components: comps)
                } else {
                    // Invalid/tampered path row: drop metadata only without touching filesystem
                    unlinked = true
                }
                guard unlinked else { continue }
                let delSQL = (v.tbl == "chunks")
                    ? "DELETE FROM chunks WHERE key = ?;"
                    : "DELETE FROM side_files WHERE key = ?;"
                var dstmt: OpaquePointer? = nil
                if sqlite3_prepare_v2(db, delSQL, -1, &dstmt, nil) == SQLITE_OK, let dstmt {
                    defer { sqlite3_finalize(dstmt) }
                    sqlite3_bind_text(dstmt, 1, v.key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                    if sqlite3_step(dstmt) == SQLITE_DONE {
                        total = max(0, total - v.size)
                        madeProgress = true
                    }
                }
            }
            if !madeProgress { break }
        }
        return total + incomingBytes <= limitBytes
    }
}
