import Darwin
import Foundation

struct UpstreamOverride {
    let host: String
    let port: UInt16

    static func parse(_ raw: String) -> UpstreamOverride? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "http://127.0.0.1:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        var rest = String(trimmed.dropFirst(prefix.count))
        if rest.hasSuffix("/") {
            rest = String(rest.dropLast())
        }
        guard !rest.isEmpty, rest.allSatisfy({ $0 >= "0" && $0 <= "9" }),
              let portInt = Int(rest), portInt >= 1 && portInt <= 65535 else {
            return nil
        }
        return UpstreamOverride(host: "127.0.0.1", port: UInt16(portInt))
    }
}

struct ProxyConfig {
    let cacheDir: String
    let limitGB: Int
    let mirrorDir: String?
    let offlineOnly: Bool
    let portFile: String?
    let pidFile: String?
    let upstreamOverride: UpstreamOverride?
}

enum ValidatedCDNPath {
    case chunk(version: String, bucket: String, fileName: String, idHex: String, expectedWire: Int64, flag: String)
    case sideFile(hashHex: String, subComponents: [String], canonicalKey: String)

    static func parse(_ rawTarget: String) -> ValidatedCDNPath? {
        // Reject control chars, spaces, percent-encoding, backslashes, query/fragment, double slashes
        let bytes = Array(rawTarget.utf8)
        guard !bytes.isEmpty, bytes.count <= 256, bytes[0] == UInt8(ascii: "/") else { return nil }
        for b in bytes {
            if b <= 0x20 || b >= 0x7F { return nil }
            if b == UInt8(ascii: "%") || b == UInt8(ascii: "\\") || b == UInt8(ascii: "?") || b == UInt8(ascii: "#") {
                return nil
            }
        }
        if rawTarget.contains("//") || rawTarget.hasSuffix("/") { return nil }

        let parts = rawTarget.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count >= 4, parts[0].isEmpty else { return nil }

        // 1. Chunk: /pc/iw9_3/<digits>/<2-hex>/<16-hex>_<8-hex>_<0|1>
        if parts.count == 6 && parts[1] == "pc" && parts[2] == "iw9_3" {
            let ver = parts[3]
            let bucket = parts[4]
            let fileName = parts[5]
            guard !ver.isEmpty && ver.count <= 6 && ver.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
            let bucketBytes = Array(bucket.utf8)
            guard bucketBytes.count == 2 && MW4Inspector.isASCIIHex(bucketBytes[0]) && MW4Inspector.isASCIIHex(bucketBytes[1]) else {
                return nil
            }
            guard MW4Inspector.isValidChunkFileName(fileName) else { return nil }
            let lowerFile = fileName.lowercased()
            let lowerBucket = bucket.lowercased()
            let segs = lowerFile.split(separator: "_").map(String.init)
            guard segs.count == 3,
                  let wireU64 = UInt64(segs[1], radix: 16),
                  wireU64 > 0,
                  wireU64 <= 256 * 1024 * 1024 else {
                return nil
            }
            return .chunk(
                version: ver,
                bucket: lowerBucket,
                fileName: lowerFile,
                idHex: segs[0],
                expectedWire: Int64(wireU64),
                flag: segs[2]
            )
        }

        // 2. Side file:
        //    - /tr/<32-hex>/<safe-segments...>
        //    - /pc/iw9_3/<digits>/tr/<32-hex>/<safe-segments...> (sp26-cod.exe "%str/%s/" prefix)
        let isRootSide = parts[1] == "tr" && parts.count >= 4 && parts.count <= 10
        let isPrefixedSide = parts.count >= 7 && parts.count <= 13
            && parts[1] == "pc" && parts[2] == "iw9_3" && parts[4] == "tr"
        if isRootSide || isPrefixedSide {
            let prefixVer: String?
            let hashHex: String
            let subComps: [String]
            if isPrefixedSide {
                let ver = parts[3]
                guard !ver.isEmpty && ver.count <= 6 && ver.allSatisfy({ $0 >= "0" && $0 <= "9" }) else {
                    return nil
                }
                prefixVer = ver
                hashHex = parts[5]
                subComps = Array(parts[6...])
            } else {
                prefixVer = nil
                hashHex = parts[2]
                subComps = Array(parts[3...])
            }
            let hashBytes = Array(hashHex.utf8)
            guard hashBytes.count == 32 && hashBytes.allSatisfy({ MW4Inspector.isASCIIHex($0) }) else { return nil }
            for seg in subComps {
                guard !seg.isEmpty && seg.count <= 128 && seg != "." && seg != ".." && !seg.hasPrefix(".") else {
                    return nil
                }
                let ok = seg.utf8.allSatisfy { b in
                    (b >= UInt8(ascii: "A") && b <= UInt8(ascii: "Z"))
                        || (b >= UInt8(ascii: "a") && b <= UInt8(ascii: "z"))
                        || (b >= UInt8(ascii: "0") && b <= UInt8(ascii: "9"))
                        || b == UInt8(ascii: ".") || b == UInt8(ascii: "_") || b == UInt8(ascii: "-")
                }
                if !ok { return nil }
            }
            let lowerHash = hashHex.lowercased()
            if let ver = prefixVer {
                let key = "/pc/iw9_3/\(ver)/tr/\(lowerHash)/" + subComps.joined(separator: "/")
                return .sideFile(
                    hashHex: lowerHash,
                    subComponents: ["pc", "iw9_3", ver, lowerHash] + subComps,
                    canonicalKey: key
                )
            }
            let key = "/tr/\(lowerHash)/" + subComps.joined(separator: "/")
            return .sideFile(hashHex: lowerHash, subComponents: [lowerHash] + subComps, canonicalKey: key)
        }

        return nil
    }
}

private enum ByteRangeParseResult {
    case none
    case valid(start: Int64, end: Int64)
    case unsatisfiable
}

private func parseByteRange(rangeHeader: String?, ifRangeHeader: String?, totalLength: Int64, etag: String) -> ByteRangeParseResult {
    guard let rawRange = rangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !rawRange.isEmpty else {
        return .none
    }
    // Check If-Range if present: must match ETag to honor Range
    if let ifRange = ifRangeHeader?.trimmingCharacters(in: .whitespacesAndNewlines), !ifRange.isEmpty {
        let want = normalizeETagHex(etag)
        let got = normalizeETagHex(ifRange)
        if let want, let got {
            if want != got { return .none }
        } else if ifRange != etag {
            return .none
        }
    }

    let lower = rawRange.lowercased()
    guard lower.hasPrefix("bytes=") else { return .none }
    let spec = String(rawRange.dropFirst(6)).trimmingCharacters(in: .whitespaces)
    // Multi-range requests: fall back to full 200 OK
    if spec.contains(",") { return .none }
    guard let dash = spec.firstIndex(of: "-") else { return .none }

    let startStr = spec[..<dash].trimmingCharacters(in: .whitespaces)
    let endStr = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)

    if totalLength <= 0 { return .unsatisfiable }

    if startStr.isEmpty {
        // Suffix range: bytes=-N
        guard let suffix = Int64(endStr), suffix > 0 else { return .unsatisfiable }
        let start = max(0, totalLength - suffix)
        return .valid(start: start, end: totalLength - 1)
    }

    guard let start = Int64(startStr), start >= 0 else { return .none }
    if start >= totalLength { return .unsatisfiable }

    if endStr.isEmpty {
        return .valid(start: start, end: totalLength - 1)
    }

    guard let end = Int64(endStr), end >= start else { return .none }
    return .valid(start: start, end: min(end, totalLength - 1))
}

// MARK: - Raw POSIX Socket Helpers

private func sendAll(fd: Int32, data: Data) -> Bool {
    data.withUnsafeBytes { rawBuf in
        guard let base = rawBuf.baseAddress else { return true }
        var offset = 0
        while offset < data.count {
            let n = send(fd, base.advanced(by: offset), data.count - offset, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return false
            }
            if n == 0 { return false }
            offset += n
        }
        return true
    }
}

private func setSocketTimeouts(fd: Int32, recvSec: Int, sendSec: Int) {
    var noSigPipe: Int32 = 1
    _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    var rtv = timeval(tv_sec: recvSec, tv_usec: 0)
    var stv = timeval(tv_sec: sendSec, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &rtv, socklen_t(MemoryLayout<timeval>.size))
    _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &stv, socklen_t(MemoryLayout<timeval>.size))
}

// MARK: - Upstream HTTP/1.1 Client (8s Connect Timeout, Allowlisted Hosts, Retry-After)

private struct UpstreamResponse {
    let statusCode: Int
    let contentLength: Int64?
    let etag: String?
    let retryAfter: String?
    let meta: [String: String]
    let body: Data
}

private enum UpstreamClient {
    static let allowedHosts: Set<String> = [
        "cod-assets.cdn.callofduty.com",
        "cod-assets.cdn.blizzard.com"
    ]
    static let connectTimeoutMs: Int32 = 8000

    static func normalizeAllowedHost(_ rawHostHeader: String?) -> String? {
        guard var h = rawHostHeader?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !h.isEmpty else {
            return nil
        }
        if h.hasSuffix(":80") {
            h = String(h.dropLast(3))
        }
        if h.hasSuffix(".") {
            h = String(h.dropLast())
        }
        return allowedHosts.contains(h) ? h : nil
    }

    static func fetch(
        connectHost: String,
        connectPort: UInt16,
        hostHeader: String,
        method: String,
        path: String,
        maxBodyBytes: Int,
        isStopping: () -> Bool
    ) -> UpstreamResponse? {
        for attempt in 0..<2 {
            if isStopping() { return nil }
            guard let resp = fetchOnce(
                connectHost: connectHost,
                connectPort: connectPort,
                hostHeader: hostHeader,
                method: method,
                path: path,
                maxBodyBytes: maxBodyBytes
            ) else {
                return nil
            }
            if (resp.statusCode == 429 || resp.statusCode == 503) && attempt == 0 {
                let waitSec: Int
                if let ra = resp.retryAfter?.trimmingCharacters(in: .whitespaces), let parsed = Int(ra) {
                    if parsed > 10 {
                        // Do not stall game streaming for long Retry-After windows; pass 429/503 directly
                        return resp
                    }
                    waitSec = max(1, parsed)
                } else {
                    waitSec = 1
                }
                let slices = waitSec * 10
                for _ in 0..<slices {
                    if isStopping() { return nil }
                    usleep(100_000)
                }
                continue
            }
            return resp
        }
        return nil
    }

    private static func connectWithTimeout(host: String, port: UInt16, timeoutMs: Int32) -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>? = nil
        let portStr = String(port)
        guard getaddrinfo(host, portStr, &hints, &res) == 0, let head = res else {
            return -1
        }
        defer { freeaddrinfo(head) }

        var ptr: UnsafeMutablePointer<addrinfo>? = head
        while let cur = ptr {
            let fd = socket(cur.pointee.ai_family, cur.pointee.ai_socktype, cur.pointee.ai_protocol)
            if fd >= 0 {
                let flags = fcntl(fd, F_GETFL, 0)
                _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
                let rc = connect(fd, cur.pointee.ai_addr, cur.pointee.ai_addrlen)
                var connected = false
                if rc == 0 {
                    connected = true
                } else if errno == EINPROGRESS {
                    var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    let prc = poll(&pfd, 1, timeoutMs)
                    if prc > 0 {
                        var soErr: Int32 = 0
                        var slen = socklen_t(MemoryLayout<Int32>.size)
                        if getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &slen) == 0 && soErr == 0 {
                            connected = true
                        }
                    }
                }
                if connected {
                    _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK)
                    setSocketTimeouts(fd: fd, recvSec: 30, sendSec: 15)
                    return fd
                }
                close(fd)
            }
            ptr = cur.pointee.ai_next
        }
        return -1
    }

    private static func fetchOnce(
        connectHost: String,
        connectPort: UInt16,
        hostHeader: String,
        method: String,
        path: String,
        maxBodyBytes: Int
    ) -> UpstreamResponse? {
        let fd = connectWithTimeout(host: connectHost, port: connectPort, timeoutMs: connectTimeoutMs)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        let req = "\(method) \(path) HTTP/1.1\r\n"
            + "Host: \(hostHeader)\r\n"
            + "User-Agent: Siliconium-MW4Textures/1.0\r\n"
            + "Accept-Encoding: identity\r\n"
            + "Connection: close\r\n\r\n"
        guard sendAll(fd: fd, data: Data(req.utf8)) else { return nil }

        // Read response headers (up to 64 KiB)
        var raw = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        var sepRange: Range<Data.Index>? = nil

        while sepRange == nil {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if n == 0 { return nil }
            raw.append(contentsOf: chunk[0..<n])
            sepRange = raw.range(of: headerSep)
            if raw.count > 65536 && sepRange == nil { return nil }
        }

        guard let headerEnd = sepRange else { return nil }
        let headerData = raw.subdata(in: raw.startIndex..<headerEnd.lowerBound)
        var remainder = Data(raw[headerEnd.upperBound...])

        guard let headerText = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
            return nil
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first else { return nil }
        let statusParts = statusLine.split(separator: " ", maxSplits: 2)
        guard statusParts.count >= 2, let statusCode = Int(statusParts[1]) else { return nil }

        var contentLength: Int64? = nil
        var etag: String? = nil
        var retryAfter: String? = nil
        var isChunked = false
        var meta: [String: String] = [:]

        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch name {
            case "content-length":
                contentLength = Int64(val)
            case "etag":
                etag = val
            case "retry-after":
                retryAfter = val
            case "transfer-encoding":
                if val.lowercased().contains("chunked") { isChunked = true }
            default:
                if name.hasPrefix("x-amz-meta-") && isSafeHTTPHeaderName(name) && isSafeHTTPHeaderValue(val) {
                    meta[name] = val
                }
            }
        }

        // HEAD or non-200 error body not needed for caching
        if method == "HEAD" || statusCode == 204 || statusCode == 304 || statusCode != 200 {
            return UpstreamResponse(
                statusCode: statusCode,
                contentLength: contentLength,
                etag: etag,
                retryAfter: retryAfter,
                meta: meta,
                body: Data()
            )
        }

        let body: Data
        if isChunked {
            guard let decoded = readChunkedBody(fd: fd, initial: remainder, maxBytes: maxBodyBytes) else {
                return nil
            }
            body = decoded
        } else if let cl = contentLength {
            guard cl >= 0 && cl <= Int64(maxBodyBytes) else { return nil }
            let target = Int(cl)
            if remainder.count > target {
                remainder = remainder.prefix(target)
            }
            var buf = Data()
            buf.reserveCapacity(target)
            buf.append(remainder)
            while buf.count < target {
                let want = min(chunk.count, target - buf.count)
                let n = recv(fd, &chunk, want, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { return nil }
                buf.append(contentsOf: chunk[0..<n])
            }
            body = buf
        } else {
            var buf = remainder
            while buf.count <= maxBodyBytes {
                let n = recv(fd, &chunk, chunk.count, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { break }
                if buf.count + n > maxBodyBytes { return nil }
                buf.append(contentsOf: chunk[0..<n])
            }
            body = buf
        }

        return UpstreamResponse(
            statusCode: statusCode,
            contentLength: contentLength,
            etag: etag,
            retryAfter: retryAfter,
            meta: meta,
            body: body
        )
    }

    private static func readChunkedBody(fd: Int32, initial: Data, maxBytes: Int) -> Data? {
        var buf = initial
        var out = Data()
        var scratch = [UInt8](repeating: 0, count: 16384)
        let crlf = Data([0x0D, 0x0A])

        func ensure(_ minCount: Int) -> Bool {
            while buf.count < minCount {
                let n = recv(fd, &scratch, scratch.count, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if n == 0 { return false }
                buf.append(contentsOf: scratch[0..<n])
            }
            return true
        }

        while true {
            var lineRange = buf.range(of: crlf)
            while lineRange == nil {
                if buf.count > 4096 { return nil }
                let n = recv(fd, &scratch, scratch.count, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { return nil }
                buf.append(contentsOf: scratch[0..<n])
                lineRange = buf.range(of: crlf)
            }
            guard let lr = lineRange else { return nil }
            let sizeData = buf.subdata(in: buf.startIndex..<lr.lowerBound)
            buf = Data(buf[lr.upperBound...])

            guard let sizeLine = String(data: sizeData, encoding: .ascii) else { return nil }
            let hexPart = sizeLine.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkLen = Int(hexPart, radix: 16), chunkLen >= 0 else { return nil }
            if chunkLen == 0 {
                return out
            }
            if chunkLen > maxBytes - out.count { return nil }
            guard chunkLen <= Int.max - 2, ensure(chunkLen + 2) else { return nil }
            out.append(buf.prefix(chunkLen))
            guard buf[buf.startIndex + chunkLen] == 0x0D && buf[buf.startIndex + chunkLen + 1] == 0x0A else {
                return nil
            }
            buf = Data(buf[(buf.startIndex + chunkLen + 2)...])
        }
    }
}

// MARK: - Shared In-Flight Upstream Byte Budget

/// Bounds aggregate RAM held across concurrent upstream GET workers while still
/// permitting a single large chunk (up to the 256 MiB wire cap) to proceed
/// exclusively when no other upstream transfer is in flight.
private final class InFlightByteBudget {
    private let limit: Int64
    private let cond = NSCondition()
    private var used: Int64 = 0
    private var stopping = false

    init(limit: Int64) {
        self.limit = max(1, limit)
    }

    func acquire(bytes: Int64) -> Int64? {
        let charge = max(1, min(bytes, limit))
        cond.lock()
        defer { cond.unlock() }
        while !stopping && (used > 0 && used + charge > limit) {
            cond.wait()
        }
        if stopping { return nil }
        used += charge
        return charge
    }

    func release(bytes: Int64) {
        guard bytes > 0 else { return }
        cond.lock()
        used = max(0, used - bytes)
        cond.broadcast()
        cond.unlock()
    }

    func cancelAll() {
        cond.lock()
        stopping = true
        cond.broadcast()
        cond.unlock()
    }
}

// MARK: - HTTP/1.1 Loopback Proxy Server

final class MW4ProxyServer {
    private let config: ProxyConfig
    private let cacheDB: ManagedCacheDB
    private let mirror: ReadOnlyMirror?
    private let listenFD: Int32
    private let stateLock = NSLock()
    private var stopping = false
    private var activeClientFDs: Set<Int32> = []
    private let connSem = DispatchSemaphore(value: 32)
    private let upstreamBudget = InFlightByteBudget(limit: 128 * 1024 * 1024)
    private let workerGroup = DispatchGroup()

    private init(config: ProxyConfig, cacheDB: ManagedCacheDB, mirror: ReadOnlyMirror?, listenFD: Int32) {
        self.config = config
        self.cacheDB = cacheDB
        self.mirror = mirror
        self.listenFD = listenFD
    }

    private func isStopping() -> Bool {
        stateLock.lock()
        let s = stopping
        stateLock.unlock()
        return s
    }

    private func triggerStop() {
        stateLock.lock()
        if stopping {
            stateLock.unlock()
            return
        }
        stopping = true
        let fds = activeClientFDs
        stateLock.unlock()
        upstreamBudget.cancelAll()
        _ = shutdown(listenFD, SHUT_RDWR)
        _ = close(listenFD)
        for fd in fds {
            _ = shutdown(fd, SHUT_RDWR)
        }
    }

    private func registerClientFD(_ fd: Int32) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        if stopping { return false }
        activeClientFDs.insert(fd)
        return true
    }

    private func unregisterClientFD(_ fd: Int32) {
        stateLock.lock()
        activeClientFDs.remove(fd)
        stateLock.unlock()
    }

    static func run(config: ProxyConfig) -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)

        let cacheDB: ManagedCacheDB
        do {
            cacheDB = try ManagedCacheDB(cacheDir: config.cacheDir, limitGB: config.limitGB)
        } catch {
            fputs("ERROR: \(error.localizedDescription)\n", stderr)
            return 1
        }

        var mirror: ReadOnlyMirror? = nil
        if let mDir = config.mirrorDir, !mDir.isEmpty {
            mirror = ReadOnlyMirror(mirrorDir: mDir)
        }

        // Bind strictly on 127.0.0.1:0 (ephemeral port, never port 80, never 0.0.0.0)
        let lfd = socket(AF_INET, SOCK_STREAM, 0)
        guard lfd >= 0 else {
            fputs("ERROR: socket() failed (errno \(errno))\n", stderr)
            cacheDB.closeCleanly()
            return 1
        }

        var reuse: Int32 = 1
        _ = setsockopt(lfd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)

        let bindOK = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(lfd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindOK == 0 else {
            fputs("ERROR: bind(127.0.0.1:0) failed (errno \(errno))\n", stderr)
            close(lfd)
            cacheDB.closeCleanly()
            return 1
        }

        guard listen(lfd, 128) == 0 else {
            fputs("ERROR: listen() failed (errno \(errno))\n", stderr)
            close(lfd)
            cacheDB.closeCleanly()
            return 1
        }

        var bound = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gsnOK = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(lfd, sa, &boundLen)
            }
        }
        let port = UInt16(bigEndian: bound.sin_port)
        guard gsnOK == 0, port > 0, port != 80 else {
            fputs("ERROR: invalid bound ephemeral port \(port)\n", stderr)
            close(lfd)
            cacheDB.closeCleanly()
            return 1
        }

        if let pidFile = config.pidFile, !pidFile.isEmpty {
            _ = SafeFS.atomicWriteFile(at: pidFile, content: "\(getpid())\n")
        }
        if let portFile = config.portFile, !portFile.isEmpty {
            guard SafeFS.atomicWriteFile(at: portFile, content: "\(port)\n") else {
                fputs("ERROR: failed to write --port-file \(portFile)\n", stderr)
                close(lfd)
                cacheDB.closeCleanly()
                return 1
            }
        }

        fputs("PORT=\(port)\n", stdout)
        fflush(stdout)

        let server = MW4ProxyServer(config: config, cacheDB: cacheDB, mirror: mirror, listenFD: lfd)

        let sigQueue = DispatchQueue(label: "io.siliconium.mw4textures.signals")
        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: sigQueue)
        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: sigQueue)
        termSrc.setEventHandler { server.triggerStop() }
        intSrc.setEventHandler { server.triggerStop() }
        termSrc.resume()
        intSrc.resume()

        server.acceptLoop()

        // Wait briefly for active client handlers, then close SQLite WAL cleanly
        _ = server.workerGroup.wait(timeout: .now() + 2.0)
        termSrc.cancel()
        intSrc.cancel()
        mirror?.closeResources()
        cacheDB.closeCleanly()
        return 0
    }

    private func acceptLoop() {
        while !isStopping() {
            var clientAddr = sockaddr_storage()
            var clientLen = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let cfd = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    accept(listenFD, sa, &clientLen)
                }
            }
            if cfd < 0 {
                if errno == EINTR { continue }
                if isStopping() || errno == EBADF || errno == EINVAL { break }
                usleep(10_000)
                continue
            }

            // Wait interruptibly for a worker slot so shutdown never stalls when saturated.
            var acquired = false
            while !isStopping() {
                if connSem.wait(timeout: .now() + .milliseconds(100)) == .success {
                    acquired = true
                    break
                }
            }
            if !acquired || !registerClientFD(cfd) {
                if acquired { connSem.signal() }
                _ = close(cfd)
                break
            }
            workerGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer {
                    self.unregisterClientFD(cfd)
                    close(cfd)
                    self.connSem.signal()
                    self.workerGroup.leave()
                }
                self.handleConnection(fd: cfd)
            }
        }
    }

    private static let maxKeepAliveRequests = 1024

    private func handleConnection(fd: Int32) {
        setSocketTimeouts(fd: fd, recvSec: 30, sendSec: 30)
        var pending = Data()
        var scratch = [UInt8](repeating: 0, count: 8192)
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A])

        for reqIndex in 0..<Self.maxKeepAliveRequests {
            if isStopping() { break }

            var sepRange = pending.range(of: headerSep)
            while sepRange == nil {
                let n = recv(fd, &scratch, scratch.count, 0)
                if n < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if n == 0 { return }
                pending.append(contentsOf: scratch[0..<n])
                sepRange = pending.range(of: headerSep)
                if pending.count > 16384 && sepRange == nil {
                    _ = sendSimpleResponse(fd: fd, status: "431 Request Header Fields Too Large", keepAlive: false)
                    return
                }
            }

            guard let sep = sepRange else { return }
            let headerData = pending.subdata(in: pending.startIndex..<sep.lowerBound)
            pending = Data(pending[sep.upperBound...])

            guard let headerStr = String(data: headerData, encoding: .utf8) ?? String(data: headerData, encoding: .isoLatin1) else {
                _ = sendSimpleResponse(fd: fd, status: "400 Bad Request", keepAlive: false)
                return
            }
            let lines = headerStr.components(separatedBy: "\r\n")
            guard let reqLine = lines.first else {
                _ = sendSimpleResponse(fd: fd, status: "400 Bad Request", keepAlive: false)
                return
            }
            let parts = reqLine.split(separator: " ")
            guard parts.count == 3 else {
                _ = sendSimpleResponse(fd: fd, status: "400 Bad Request", keepAlive: false)
                return
            }

            let method = String(parts[0])
            let target = String(parts[1])
            let version = String(parts[2])

            var headers: [String: String] = [:]
            var duplicateCriticalHeader = false
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else {
                    _ = sendSimpleResponse(fd: fd, status: "400 Bad Request", keepAlive: false)
                    return
                }
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if (k == "host" || k == "content-length" || k == "transfer-encoding") && headers[k] != nil {
                    duplicateCriticalHeader = true
                }
                headers[k] = v
            }
            if duplicateCriticalHeader || headers["transfer-encoding"] != nil {
                _ = sendSimpleResponse(fd: fd, status: "400 Bad Request", keepAlive: false)
                return
            }
            if let clRaw = headers["content-length"] {
                guard let clVal = Int(clRaw), clVal == 0 else {
                    _ = sendSimpleResponse(fd: fd, status: "400 Bad Request", keepAlive: false)
                    return
                }
            }

            let connHdr = headers["connection"]?.lowercased() ?? ""
            let isFinalRequest = (reqIndex == Self.maxKeepAliveRequests - 1)
            let keepAlive: Bool
            if isStopping() || isFinalRequest {
                keepAlive = false
            } else if version == "HTTP/1.1" {
                keepAlive = !connHdr.contains("close")
            } else {
                keepAlive = connHdr.contains("keep-alive")
            }

            let ok = handleRequest(fd: fd, method: method, target: target, headers: headers, keepAlive: keepAlive)
            if !ok || !keepAlive { break }
        }
    }

    private func handleRequest(fd: Int32, method: String, target: String, headers: [String: String], keepAlive: Bool) -> Bool {
        guard method == "GET" || method == "HEAD" else {
            return sendSimpleResponse(fd: fd, status: "405 Method Not Allowed", extraHeaders: ["Allow": "GET, HEAD"], keepAlive: keepAlive)
        }
        let headOnly = (method == "HEAD")

        if config.upstreamOverride == nil && !config.offlineOnly {
            guard UpstreamClient.normalizeAllowedHost(headers["host"]) != nil else {
                return sendSimpleResponse(fd: fd, status: "403 Forbidden", keepAlive: false)
            }
        }

        guard let validated = ValidatedCDNPath.parse(target) else {
            return sendSimpleResponse(fd: fd, status: "404 Not Found", keepAlive: keepAlive)
        }

        let rangeHeader = headers["range"]
        let ifRangeHeader = headers["if-range"]

        // Helper to serve an object with Range / If-Range / HEAD semantics
        func serveFromStorage(
            fetchMetaAndBody: (_ headOnly: Bool, _ range: (Int64, Int64)?) -> (meta: CachedObjectMeta, body: Data)?
        ) -> Bool? {
            if rangeHeader == nil {
                guard let hit = fetchMetaAndBody(headOnly, nil) else { return nil }
                return sendObjectResponse(
                    fd: fd,
                    status: "200 OK",
                    totalLength: hit.meta.size,
                    contentLength: hit.meta.size,
                    contentRange: nil,
                    etag: hit.meta.etag,
                    meta: hit.meta.meta,
                    body: headOnly ? Data() : hit.body,
                    keepAlive: keepAlive
                )
            }
            // Range present: first inspect metadata via headOnly to validate Range/If-Range
            guard let probe = fetchMetaAndBody(true, nil) else { return nil }
            let parsedRange = parseByteRange(
                rangeHeader: rangeHeader,
                ifRangeHeader: ifRangeHeader,
                totalLength: probe.meta.size,
                etag: probe.meta.etag
            )
            switch parsedRange {
            case .unsatisfiable:
                return sendSimpleResponse(
                    fd: fd,
                    status: "416 Range Not Satisfiable",
                    extraHeaders: ["Content-Range": "bytes */\((probe.meta.size))"],
                    keepAlive: keepAlive
                )
            case .none:
                guard let full = fetchMetaAndBody(headOnly, nil) else { return nil }
                return sendObjectResponse(
                    fd: fd,
                    status: "200 OK",
                    totalLength: full.meta.size,
                    contentLength: full.meta.size,
                    contentRange: nil,
                    etag: full.meta.etag,
                    meta: full.meta.meta,
                    body: headOnly ? Data() : full.body,
                    keepAlive: keepAlive
                )
            case .valid(let start, let end):
                let sliceLen = end - start + 1
                let body: Data
                if headOnly {
                    body = Data()
                } else {
                    guard let sliced = fetchMetaAndBody(false, (start, end)) else { return nil }
                    body = sliced.body
                }
                return sendObjectResponse(
                    fd: fd,
                    status: "206 Partial Content",
                    totalLength: probe.meta.size,
                    contentLength: sliceLen,
                    contentRange: "bytes \(start)-\(end)/\(probe.meta.size)",
                    etag: probe.meta.etag,
                    meta: probe.meta.meta,
                    body: body,
                    keepAlive: keepAlive
                )
            }
        }

        // Step 1: Read-only mirror lookup
        if let mirror {
            switch validated {
            case .chunk(_, let bucket, let fileName, let idHex, let expectedWire, let flag):
                if let sent = serveFromStorage(fetchMetaAndBody: { h, r in
                    mirror.fetchChunk(bucket: bucket, fileName: fileName, idHex: idHex, expectedWire: expectedWire, flag: flag, headOnly: h, range: r)
                }) {
                    return sent
                }
            case .sideFile(let hashHex, let subComps, let key):
                if let sent = serveFromStorage(fetchMetaAndBody: { h, r in
                    if let hit = mirror.fetchSideFile(key: key, sideComponents: subComps, headOnly: h, range: r) {
                        return hit
                    }
                    // Also check unprefixed mirror layout side/<32-hex>/... for /pc/iw9_3/<ver>/tr/... requests
                    if subComps.count > 4 && subComps[0] == "pc" && subComps[1] == "iw9_3" {
                        let tail = Array(subComps.dropFirst(4))
                        let legacyKey = "/tr/\(hashHex)/" + tail.joined(separator: "/")
                        return mirror.fetchSideFile(key: legacyKey, sideComponents: [hashHex] + tail, headOnly: h, range: r)
                    }
                    return nil
                }) {
                    return sent
                }
            }
        }

        // Step 2: Managed SQLite WAL cache lookup
        switch validated {
        case .chunk(_, _, let fileName, _, let expectedWire, _):
            if let sent = serveFromStorage(fetchMetaAndBody: { h, r in
                cacheDB.fetch(kind: .chunk, key: fileName, expectedSize: expectedWire, headOnly: h, range: r)
            }) {
                return sent
            }
        case .sideFile(_, _, let key):
            if let sent = serveFromStorage(fetchMetaAndBody: { h, r in
                cacheDB.fetch(kind: .sideFile, key: key, expectedSize: nil, headOnly: h, range: r)
            }) {
                return sent
            }
        }

        // Step 3: Offline-only stops here
        if config.offlineOnly {
            return sendSimpleResponse(fd: fd, status: "404 Not Found", keepAlive: keepAlive)
        }

        // Step 4: Upstream fetch (strict allowlist or explicit loopback override)
        let connectHost: String
        let connectPort: UInt16
        let upstreamHostHeader: String

        if let ov = config.upstreamOverride {
            connectHost = ov.host
            connectPort = ov.port
            upstreamHostHeader = headers["host"] ?? "\(ov.host):\(ov.port)"
        } else {
            guard let allowed = UpstreamClient.normalizeAllowedHost(headers["host"]) else {
                return sendSimpleResponse(fd: fd, status: "403 Forbidden", keepAlive: keepAlive)
            }
            connectHost = allowed
            connectPort = 80
            upstreamHostHeader = allowed
        }

        let maxBody: Int
        switch validated {
        case .chunk(_, _, _, _, let expectedWire, _):
            maxBody = Int(expectedWire)
        case .sideFile:
            maxBody = 32 * 1024 * 1024
        }

        var reservedBudgetBytes: Int64 = 0
        if !headOnly {
            guard let reserved = upstreamBudget.acquire(bytes: Int64(maxBody)) else {
                return sendSimpleResponse(fd: fd, status: "503 Service Unavailable", keepAlive: false)
            }
            reservedBudgetBytes = reserved
        }
        defer {
            if reservedBudgetBytes > 0 {
                upstreamBudget.release(bytes: reservedBudgetBytes)
            }
        }

        guard let up = UpstreamClient.fetch(
            connectHost: connectHost,
            connectPort: connectPort,
            hostHeader: upstreamHostHeader,
            method: headOnly ? "HEAD" : "GET",
            path: target,
            maxBodyBytes: maxBody,
            isStopping: { self.isStopping() }
        ) else {
            return sendSimpleResponse(fd: fd, status: "502 Bad Gateway", keepAlive: keepAlive)
        }

        if up.statusCode != 200 {
            var extra: [String: String] = [:]
            if let ra = up.retryAfter, !ra.isEmpty { extra["Retry-After"] = ra }
            let reason: String
            switch up.statusCode {
            case 404: reason = "404 Not Found"
            case 429: reason = "429 Too Many Requests"
            case 503: reason = "503 Service Unavailable"
            default: reason = "\(up.statusCode) Upstream Error"
            }
            return sendSimpleResponse(fd: fd, status: reason, extraHeaders: extra, keepAlive: keepAlive)
        }

        // HEAD on cache miss: validate expected chunk size if Content-Length provided, pass headers through
        if headOnly {
            let totalLen = up.contentLength ?? 0
            if case .chunk(_, _, _, _, let expectedWire, _) = validated,
               let cl = up.contentLength, cl != expectedWire {
                return sendSimpleResponse(fd: fd, status: "502 Bad Gateway", keepAlive: keepAlive)
            }
            let etagStr = up.etag.map(quoteETag)
            let parsedRange = parseByteRange(
                rangeHeader: rangeHeader,
                ifRangeHeader: ifRangeHeader,
                totalLength: totalLen,
                etag: etagStr ?? ""
            )
            switch parsedRange {
            case .unsatisfiable:
                return sendSimpleResponse(
                    fd: fd,
                    status: "416 Range Not Satisfiable",
                    extraHeaders: ["Content-Range": "bytes */\(totalLen)"],
                    keepAlive: keepAlive
                )
            case .valid(let start, let end):
                return sendObjectResponse(
                    fd: fd,
                    status: "206 Partial Content",
                    totalLength: totalLen,
                    contentLength: end - start + 1,
                    contentRange: "bytes \(start)-\(end)/\(totalLen)",
                    etag: etagStr,
                    meta: up.meta,
                    body: Data(),
                    keepAlive: keepAlive
                )
            case .none:
                return sendObjectResponse(
                    fd: fd,
                    status: "200 OK",
                    totalLength: totalLen,
                    contentLength: totalLen,
                    contentRange: nil,
                    etag: etagStr,
                    meta: up.meta,
                    body: Data(),
                    keepAlive: keepAlive
                )
            }
        }

        // GET response integrity verification & write-through caching
        let computedMD5 = computeMD5Hex(up.body)
        let responseETag: String

        switch validated {
        case .chunk(_, let bucket, let fileName, _, let expectedWire, _):
            guard Int64(up.body.count) == expectedWire else {
                return sendSimpleResponse(fd: fd, status: "502 Bad Gateway", keepAlive: keepAlive)
            }
            guard let upstreamHexETag = normalizeETagHex(up.etag), upstreamHexETag == computedMD5 else {
                // Corrupt or missing MD5 ETag: NEVER cache and reject corrupt payload
                return sendSimpleResponse(fd: fd, status: "502 Bad Gateway", keepAlive: keepAlive)
            }
            responseETag = quoteETag(upstreamHexETag)
            cacheDB.store(
                kind: .chunk,
                key: fileName,
                dirComponents: ["objects", bucket],
                fileName: fileName,
                data: up.body,
                etag: responseETag,
                meta: up.meta
            )

        case .sideFile(_, let subComps, let key):
            if let upstreamHexETag = normalizeETagHex(up.etag) {
                guard upstreamHexETag == computedMD5 else {
                    return sendSimpleResponse(fd: fd, status: "502 Bad Gateway", keepAlive: keepAlive)
                }
                responseETag = quoteETag(upstreamHexETag)
            } else {
                responseETag = up.etag.map(quoteETag) ?? quoteETag(computedMD5)
            }
            let dirComps = ["side"] + subComps.dropLast()
            let fileName = subComps.last!
            cacheDB.store(
                kind: .sideFile,
                key: key,
                dirComponents: dirComps,
                fileName: fileName,
                data: up.body,
                etag: responseETag,
                meta: up.meta
            )
        }

        // Serve full or Range slice to client
        let totalLen = Int64(up.body.count)
        let parsedRange = parseByteRange(
            rangeHeader: rangeHeader,
            ifRangeHeader: ifRangeHeader,
            totalLength: totalLen,
            etag: responseETag
        )
        switch parsedRange {
        case .unsatisfiable:
            return sendSimpleResponse(
                fd: fd,
                status: "416 Range Not Satisfiable",
                extraHeaders: ["Content-Range": "bytes */\(totalLen)"],
                keepAlive: keepAlive
            )
        case .valid(let start, let end):
            let slice = up.body.subdata(in: Int(start)..<(Int(end) + 1))
            return sendObjectResponse(
                fd: fd,
                status: "206 Partial Content",
                totalLength: totalLen,
                contentLength: Int64(slice.count),
                contentRange: "bytes \(start)-\(end)/\(totalLen)",
                etag: responseETag,
                meta: up.meta,
                body: slice,
                keepAlive: keepAlive
            )
        case .none:
            return sendObjectResponse(
                fd: fd,
                status: "200 OK",
                totalLength: totalLen,
                contentLength: totalLen,
                contentRange: nil,
                etag: responseETag,
                meta: up.meta,
                body: up.body,
                keepAlive: keepAlive
            )
        }
    }

    private func sendSimpleResponse(fd: Int32, status: String, extraHeaders: [String: String] = [:], keepAlive: Bool) -> Bool {
        var hdr = "HTTP/1.1 \(status)\r\n"
        hdr += "Content-Length: 0\r\n"
        for (k, v) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            if isSafeHTTPHeaderName(k) && isSafeHTTPHeaderValue(v) {
                hdr += "\(k): \(v)\r\n"
            }
        }
        hdr += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        return sendAll(fd: fd, data: Data(hdr.utf8))
    }

    private func sendObjectResponse(
        fd: Int32,
        status: String,
        totalLength: Int64,
        contentLength: Int64,
        contentRange: String?,
        etag: String?,
        meta: [String: String],
        body: Data,
        keepAlive: Bool
    ) -> Bool {
        _ = totalLength
        var hdr = "HTTP/1.1 \(status)\r\n"
        hdr += "Accept-Ranges: bytes\r\n"
        hdr += "Content-Type: application/octet-stream\r\n"
        hdr += "Content-Length: \(contentLength)\r\n"
        if let contentRange, isSafeHTTPHeaderValue(contentRange) {
            hdr += "Content-Range: \(contentRange)\r\n"
        }
        if let etag, !etag.isEmpty, isSafeHTTPHeaderValue(etag) {
            hdr += "ETag: \(etag)\r\n"
        }
        for (k, v) in meta.sorted(by: { $0.key < $1.key }) {
            if k.lowercased().hasPrefix("x-amz-meta-") && isSafeHTTPHeaderName(k) && isSafeHTTPHeaderValue(v) {
                hdr += "\(k): \(v)\r\n"
            }
        }
        hdr += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        guard sendAll(fd: fd, data: Data(hdr.utf8)) else { return false }
        if !body.isEmpty {
            return sendAll(fd: fd, data: body)
        }
        return true
    }
}
