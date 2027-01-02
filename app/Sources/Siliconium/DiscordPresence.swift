import Darwin
import Foundation

/// Activity details broadcast to native macOS Discord over Local IPC v1.
struct DiscordPresenceActivity: Equatable, Sendable {
    let details: String
    let state: String
    let startTimestamp: Int

    init(details: String, state: String = "Playing on macOS", startDate: Date = Date()) {
        self.details = details
        self.state = state
        self.startTimestamp = Int(startDate.timeIntervalSince1970)
    }

    init(details: String, state: String = "Playing on macOS", startTimestamp: Int) {
        self.details = details
        self.state = state
        self.startTimestamp = startTimestamp
    }
}

enum DiscordIPCOpcode: UInt32 {
    case handshake = 0
    case frame = 1
    case close = 2
    case ping = 3
    case pong = 4
}

/// Pure-Swift native macOS Discord Rich Presence client over POSIX `AF_UNIX`
/// Local IPC v1 (`discord-ipc-0` .. `discord-ipc-9`).
///
/// All socket I/O runs strictly on a dedicated serial background queue with
/// `SO_NOSIGPIPE`, non-blocking bounded connect, and short send/receive
/// timeouts so a missing, closed, or unresponsive Discord client can never
/// block the UI or crash Siliconium.
final class DiscordPresence: @unchecked Sendable {
    static let clientID = "1583631795755294763"
    static let defaultState = "Playing on macOS"
    static let shared = DiscordPresence()

    private let clientID: String
    private let socketDirectories: [String]?
    private let reconnectInterval: TimeInterval
    private let connectTimeoutMs: Int32
    private let ioTimeoutSeconds: TimeInterval
    private let queue = DispatchQueue(label: "io.github.siliconium.discord-rpc", qos: .utility)

    private var enabled = true
    private var currentActivity: DiscordPresenceActivity?
    private var socketFD: Int32 = -1
    private var isHandshaked = false
    private var reconnectTimer: DispatchSourceTimer?

    init(
        clientID: String = DiscordPresence.clientID,
        socketDirectories: [String]? = nil,
        reconnectInterval: TimeInterval = 15.0,
        connectTimeoutMs: Int32 = 500,
        ioTimeoutSeconds: TimeInterval = 1.0
    ) {
        self.clientID = clientID
        self.socketDirectories = socketDirectories
        self.reconnectInterval = reconnectInterval
        self.connectTimeoutMs = connectTimeoutMs
        self.ioTimeoutSeconds = ioTimeoutSeconds
    }

    deinit {
        reconnectTimer?.cancel()
        reconnectTimer = nil
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
    }

    // MARK: - Canonical Title Names

    /// Returns a clean, official Call of Duty title for Discord Activity `details`
    /// across all Siliconium launch paths (Steam, Own Files, Battle.net, Plutonium,
    /// and community clients).
    static func gameName(forID rawID: String, fallback: String? = nil) -> String? {
        switch rawID.lowercased() {
        case "cod1": return "Call of Duty"
        case "uo": return "Call of Duty: United Offensive"
        case "cod2": return "Call of Duty 2"
        case "cod3": return "Call of Duty 3"
        case "cod4", "cod4x": return "Call of Duty 4: Modern Warfare"
        case "waw": return "Call of Duty: World at War"
        case "mw2", "iw4": return "Call of Duty: Modern Warfare 2"
        case "bo1": return "Call of Duty: Black Ops"
        case "mw3", "iw5": return "Call of Duty: Modern Warfare 3"
        case "bo2": return "Call of Duty: Black Ops II"
        case "ghosts", "iw6x": return "Call of Duty: Ghosts"
        case "aw", "s1x": return "Call of Duty: Advanced Warfare"
        case "bo3", "boiii": return "Call of Duty: Black Ops III"
        case "iw", "iw7mod": return "Call of Duty: Infinite Warfare"
        case "mwr", "horizonmw": return "Call of Duty: Modern Warfare Remastered"
        case "wwii": return "Call of Duty: WWII"
        case "bo4": return "Call of Duty: Black Ops 4"
        case "mw19", "iw8x": return "Call of Duty: Modern Warfare"
        case "iw8mod": return "Call of Duty: Warzone"
        case "mw2r": return "Call of Duty: Modern Warfare 2 Campaign Remastered"
        case "coldwar", "t9mod": return "Call of Duty: Black Ops Cold War"
        case "vanguard": return "Call of Duty: Vanguard"
        case "mwii": return "Call of Duty: Modern Warfare II"
        case "mwiii": return "Call of Duty: Modern Warfare III"
        case "bo6", "t10mod": return "Call of Duty: Black Ops 6"
        case "bo7", "kronos": return "Call of Duty: Black Ops 7"
        case "mw4": return "Call of Duty: Modern Warfare 4"
        default:
            guard let fallback, !fallback.isEmpty else { return nil }
            return fallback
        }
    }

    // MARK: - Public API (Non-blocking, Safe From Any Thread)

    /// Enables or disables Discord Activity updates. Turning it off immediately
    /// clears any active presence; turning it on broadcasts the running game if one
    /// is active.
    func setEnabled(_ enabled: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            let changed = self.enabled != enabled
            self.enabled = enabled
            if !enabled {
                self.stopReconnectTimerLocked()
                self.clearAndDisconnectLocked(ioTimeoutSeconds: min(self.ioTimeoutSeconds, 0.5))
            } else if changed, self.currentActivity != nil {
                self.syncActivityLocked()
                self.ensureReconnectTimerLocked()
            }
        }
    }

    /// Starts or updates Discord Activity for the given game title.
    func setActivity(details: String, state: String = DiscordPresence.defaultState, startDate: Date = Date()) {
        let activity = DiscordPresenceActivity(details: details, state: state, startDate: startDate)
        setActivity(activity)
    }

    func setActivity(_ activity: DiscordPresenceActivity) {
        queue.async { [weak self] in
            guard let self else { return }
            self.currentActivity = activity
            guard self.enabled else { return }
            self.syncActivityLocked()
            self.ensureReconnectTimerLocked()
        }
    }

    /// Clears Discord Activity and closes the IPC socket.
    func clearActivity() {
        queue.async { [weak self] in
            guard let self else { return }
            self.currentActivity = nil
            self.stopReconnectTimerLocked()
            self.clearAndDisconnectLocked(ioTimeoutSeconds: min(self.ioTimeoutSeconds, 0.5))
        }
    }

    /// Best-effort bounded clear for `applicationWillTerminate`; guaranteed never
    /// to stall app quit beyond `timeout`.
    func clearSynchronouslyOnTerminate(timeout: TimeInterval = 0.4) {
        let sem = DispatchSemaphore(value: 0)
        let ioCap = min(ioTimeoutSeconds, max(0.1, timeout * 0.6))
        queue.async { [weak self] in
            defer { sem.signal() }
            guard let self else { return }
            self.currentActivity = nil
            self.stopReconnectTimerLocked()
            self.clearAndDisconnectLocked(ioTimeoutSeconds: ioCap)
        }
        _ = sem.wait(timeout: .now() + timeout)
    }

    /// Synchronizes the background queue (primarily for deterministic testing).
    func flush(timeout: TimeInterval = 2.0) -> Bool {
        let sem = DispatchSemaphore(value: 0)
        queue.async { sem.signal() }
        return sem.wait(timeout: .now() + timeout) == .success
    }

    // MARK: - Wire Framing (Exposed Internally for Unit Tests)

    static func encodeFrame(opcode: DiscordIPCOpcode, payload: Data) -> Data {
        var frame = Data(capacity: 8 + payload.count)
        var opLE = opcode.rawValue.littleEndian
        var lenLE = UInt32(payload.count).littleEndian
        withUnsafeBytes(of: &opLE) { frame.append(contentsOf: $0) }
        withUnsafeBytes(of: &lenLE) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    static func decodeHeader(_ bytes: Data) -> (opcode: UInt32, length: UInt32)? {
        guard bytes.count == 8 else { return nil }
        let b = [UInt8](bytes)
        let op = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        let len = UInt32(b[4]) | (UInt32(b[5]) << 8) | (UInt32(b[6]) << 16) | (UInt32(b[7]) << 24)
        return (op, len)
    }

    static func handshakePayload(clientID: String) -> Data? {
        let body: [String: Any] = [
            "v": 1,
            "client_id": clientID,
        ]
        return try? JSONSerialization.data(withJSONObject: body, options: [])
    }

    static func setActivityPayload(_ activity: DiscordPresenceActivity?, pid: Int32 = ProcessInfo.processInfo.processIdentifier) -> Data? {
        var args: [String: Any] = ["pid": Int(pid)]
        if let activity {
            args["activity"] = [
                "type": 0,
                "details": activity.details,
                "state": activity.state,
                "timestamps": [
                    "start": activity.startTimestamp,
                ],
            ]
        } else {
            args["activity"] = NSNull()
        }
        let body: [String: Any] = [
            "cmd": "SET_ACTIVITY",
            "args": args,
            "nonce": UUID().uuidString,
        ]
        return try? JSONSerialization.data(withJSONObject: body, options: [])
    }

    // MARK: - Serial Queue Internals

    private func ensureReconnectTimerLocked() {
        guard reconnectTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + reconnectInterval, repeating: reconnectInterval, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, self.enabled, self.currentActivity != nil else { return }
            if self.isSocketAliveLocked() {
                return
            }
            self.closeSocketLocked()
            self.syncActivityLocked()
        }
        reconnectTimer = timer
        timer.resume()
    }

    private func stopReconnectTimerLocked() {
        reconnectTimer?.cancel()
        reconnectTimer = nil
    }

    private func syncActivityLocked() {
        guard enabled, let activity = currentActivity else { return }
        if !isSocketAliveLocked() {
            closeSocketLocked()
            guard connectAndHandshakeLocked() else { return }
        }
        if !sendSetActivityLocked(activity) {
            // Discord may have restarted on another IPC slot; retry once cleanly.
            closeSocketLocked()
            guard connectAndHandshakeLocked() else { return }
            if !sendSetActivityLocked(activity) {
                closeSocketLocked()
            }
        }
    }

    private func clearAndDisconnectLocked(ioTimeoutSeconds timeout: TimeInterval) {
        defer { closeSocketLocked() }
        guard socketFD >= 0, isHandshaked else { return }
        applySocketTimeouts(fd: socketFD, seconds: timeout)
        if let payload = Self.setActivityPayload(nil) {
            if sendFrameLocked(fd: socketFD, opcode: .frame, payload: payload) {
                _ = readResponseFrameLocked(fd: socketFD)
            }
        }
        _ = sendFrameLocked(fd: socketFD, opcode: .close, payload: Data("{}".utf8))
    }

    private func closeSocketLocked() {
        if socketFD >= 0 {
            Darwin.close(socketFD)
            socketFD = -1
        }
        isHandshaked = false
    }

    private func candidateSocketPaths() -> [String] {
        var dirs: [String] = []
        if let custom = socketDirectories {
            dirs = custom
        } else {
            if let tmpEnv = ProcessInfo.processInfo.environment["TMPDIR"], !tmpEnv.isEmpty {
                dirs.append(tmpEnv)
            }
            let nsTmp = NSTemporaryDirectory()
            if !nsTmp.isEmpty {
                dirs.append(nsTmp)
            }
            dirs.append("/tmp")
        }

        var seen = Set<String>()
        var paths: [String] = []
        for rawDir in dirs {
            let cleanDir = rawDir.hasSuffix("/") && rawDir.count > 1 ? String(rawDir.dropLast()) : rawDir
            guard !cleanDir.isEmpty, seen.insert(cleanDir).inserted else { continue }
            for slot in 0...9 {
                paths.append("\(cleanDir)/discord-ipc-\(slot)")
            }
        }
        return paths
    }

    private func connectAndHandshakeLocked() -> Bool {
        guard let handshake = Self.handshakePayload(clientID: clientID) else { return false }
        for path in candidateSocketPaths() {
            guard isUnixSocket(path: path) else { continue }
            let fd = openAndConnectSocket(path: path)
            guard fd >= 0 else { continue }

            guard sendFrameLocked(fd: fd, opcode: .handshake, payload: handshake),
                  let reply = readResponseFrameLocked(fd: fd),
                  reply.opcode == DiscordIPCOpcode.frame.rawValue,
                  isReadyReply(reply.payload) else {
                Darwin.close(fd)
                continue
            }

            socketFD = fd
            isHandshaked = true
            return true
        }
        return false
    }

    private func sendSetActivityLocked(_ activity: DiscordPresenceActivity) -> Bool {
        guard socketFD >= 0, isHandshaked,
              let payload = Self.setActivityPayload(activity) else { return false }
        guard sendFrameLocked(fd: socketFD, opcode: .frame, payload: payload) else {
            return false
        }
        guard let reply = readResponseFrameLocked(fd: socketFD),
              reply.opcode == DiscordIPCOpcode.frame.rawValue else {
            return false
        }
        return true
    }

    private func isReadyReply(_ payload: Data) -> Bool {
        guard let obj = try? JSONSerialization.jsonObject(with: payload, options: []) as? [String: Any] else {
            return false
        }
        if let evt = obj["evt"] as? String {
            return evt == "READY"
        }
        return false
    }

    private func isUnixSocket(path: String) -> Bool {
        var st = Darwin.stat()
        guard stat(path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFSOCK
    }

    private func openAndConnectSocket(path: String) -> Int32 {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard !pathBytes.isEmpty, pathBytes.count < maxLen,
              let pathOffset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path) else {
            return -1
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: pathBytes)
            raw[pathBytes.count] = 0
        }
        let totalLen = pathOffset + pathBytes.count + 1
        addr.sun_len = UInt8(totalLen)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return -1 }

        // Prevent SIGPIPE when Discord quits mid-write, and keep fd out of child processes.
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        applySocketTimeouts(fd: fd, seconds: ioTimeoutSeconds)

        // Bounded non-blocking connect so a stale/hung socket never stalls the queue.
        let origFlags = fcntl(fd, F_GETFL, 0)
        if origFlags >= 0 {
            _ = fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
        }

        let addrLen = socklen_t(totalLen)
        let rc: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, addrLen)
            }
        }
        if rc != 0 {
            if errno != EINPROGRESS {
                Darwin.close(fd)
                return -1
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            var pollRes: Int32 = 0
            repeat {
                pollRes = Darwin.poll(&pfd, 1, connectTimeoutMs)
            } while pollRes < 0 && errno == EINTR

            guard pollRes > 0, (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) == 0 else {
                Darwin.close(fd)
                return -1
            }
            var soError: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &soLen) == 0, soError == 0 else {
                Darwin.close(fd)
                return -1
            }
        }

        if origFlags >= 0 {
            _ = fcntl(fd, F_SETFL, origFlags & ~O_NONBLOCK)
        }
        return fd
    }

    private func applySocketTimeouts(fd: Int32, seconds: TimeInterval) {
        let clamped = max(0.05, seconds)
        let wholeSec = Int(clamped)
        let usec = Int32((clamped - Double(wholeSec)) * 1_000_000)
        var tv = timeval(tv_sec: wholeSec, tv_usec: usec)
        let len = socklen_t(MemoryLayout<timeval>.size)
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, len)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, len)
    }

    private func isSocketAliveLocked() -> Bool {
        guard socketFD >= 0, isHandshaked else { return false }
        var pfd = pollfd(fd: socketFD, events: Int16(POLLIN), revents: 0)
        let res = Darwin.poll(&pfd, 1, 0)
        if res < 0 { return false }
        if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 { return false }
        if (pfd.revents & Int16(POLLIN)) != 0 {
            var peek: UInt8 = 0
            let n = Darwin.recv(socketFD, &peek, 1, MSG_PEEK | MSG_DONTWAIT)
            if n == 0 { return false }
            if n < 0 && errno != EAGAIN && errno != EWOULDBLOCK { return false }
            guard let frame = readFrameLocked(fd: socketFD) else { return false }
            if frame.opcode == DiscordIPCOpcode.close.rawValue { return false }
            if frame.opcode == DiscordIPCOpcode.ping.rawValue {
                _ = sendFrameLocked(fd: socketFD, opcode: .pong, payload: frame.payload)
            }
        }
        return true
    }

    private func sendFrameLocked(fd: Int32, opcode: DiscordIPCOpcode, payload: Data) -> Bool {
        let frame = Self.encodeFrame(opcode: opcode, payload: payload)
        return writeAll(fd: fd, data: frame)
    }

    private func readResponseFrameLocked(fd: Int32) -> (opcode: UInt32, payload: Data)? {
        for _ in 0..<4 {
            guard let frame = readFrameLocked(fd: fd) else { return nil }
            if frame.opcode == DiscordIPCOpcode.ping.rawValue {
                _ = sendFrameLocked(fd: fd, opcode: .pong, payload: frame.payload)
                continue
            }
            if frame.opcode == DiscordIPCOpcode.pong.rawValue {
                continue
            }
            return frame
        }
        return nil
    }

    private func readFrameLocked(fd: Int32) -> (opcode: UInt32, payload: Data)? {
        guard let header = readExact(fd: fd, count: 8),
              let parsed = Self.decodeHeader(header),
              parsed.length <= 1_048_576 else {
            return nil
        }
        if parsed.length == 0 {
            return (parsed.opcode, Data())
        }
        guard let payload = readExact(fd: fd, count: Int(parsed.length)) else {
            return nil
        }
        return (parsed.opcode, payload)
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        let total = data.count
        var offset = 0
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return total == 0 }
            while offset < total {
                let n = Darwin.send(fd, base.advanced(by: offset), total - offset, 0)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    private func readExact(fd: Int32, count: Int) -> Data? {
        var buffer = Data(count: count)
        var offset = 0
        let ok = buffer.withUnsafeMutableBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return count == 0 }
            while offset < count {
                let n = Darwin.recv(fd, base.advanced(by: offset), count - offset, 0)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        return ok ? buffer : nil
    }
}
