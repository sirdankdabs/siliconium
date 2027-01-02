import Darwin
import Foundation

private struct CapturedFrame {
    let opcode: UInt32
    let payload: Data

    var json: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: payload, options: [])) as? [String: Any]
    }
}

/// Minimal local `AF_UNIX` mock of native macOS Discord IPC v1 (`discord-ipc-0`).
private final class MockDiscordIPCServer: @unchecked Sendable {
    let directory: String
    let socketPath: String
    private var listenFD: Int32 = -1
    private let lock = NSLock()
    private var _frames: [CapturedFrame] = []
    private var _connectionCount = 0
    private var stopped = false
    private let acceptQueue = DispatchQueue(label: "test.mock-discord-ipc", attributes: .concurrent)
    var dropAfterFrames: Int? = nil

    init() {
        let dir = "/tmp/sil-drpc-\(getpid())-\(UInt32.random(in: 1000...99999))"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        self.directory = dir
        self.socketPath = "\(dir)/discord-ipc-0"
    }

    var frames: [CapturedFrame] {
        lock.lock()
        defer { lock.unlock() }
        return _frames
    }

    var connectionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _connectionCount
    }

    func resetCaptured() {
        lock.lock()
        _frames.removeAll()
        lock.unlock()
    }

    func start() {
        unlink(socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        precondition(fd >= 0, "Failed to create mock AF_UNIX socket")
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        let offset = MemoryLayout<sockaddr_un>.offset(of: \sockaddr_un.sun_path)!
        precondition(bytes.count < MemoryLayout.size(ofValue: addr.sun_path))
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        let addrLen = socklen_t(offset + bytes.count + 1)
        addr.sun_len = UInt8(addrLen)

        let bindRC: Int32 = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, addrLen)
            }
        }
        precondition(bindRC == 0, "Failed to bind mock Discord socket at \(socketPath): errno=\(errno)")
        precondition(Darwin.listen(fd, 8) == 0, "Failed to listen on mock Discord socket")
        listenFD = fd

        acceptQueue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        lock.lock()
        stopped = true
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            Darwin.close(fd)
        }
        unlink(socketPath)
        try? FileManager.default.removeItem(atPath: directory)
    }

    private func acceptLoop() {
        while true {
            lock.lock()
            let fd = listenFD
            let isStopped = stopped
            lock.unlock()
            if isStopped || fd < 0 { return }

            let clientFD = Darwin.accept(fd, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                return
            }
            var noSigPipe: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            lock.lock()
            _connectionCount += 1
            let dropLimit = dropAfterFrames
            lock.unlock()

            acceptQueue.async { [weak self] in
                self?.handleClient(clientFD, dropAfterFrames: dropLimit)
            }
        }
    }

    private func handleClient(_ fd: Int32, dropAfterFrames: Int?) {
        defer { Darwin.close(fd) }
        var handledOnConn = 0
        while let frame = readFrame(fd: fd) {
            lock.lock()
            _frames.append(frame)
            lock.unlock()
            handledOnConn += 1

            if frame.opcode == DiscordIPCOpcode.handshake.rawValue {
                let ready = Data(#"{"cmd":"DISPATCH","evt":"READY","data":{"v":1}}"#.utf8)
                _ = writeFrame(fd: fd, opcode: .frame, payload: ready)
            } else if frame.opcode == DiscordIPCOpcode.frame.rawValue {
                let ack = Data(#"{"cmd":"SET_ACTIVITY","evt":null,"data":{}}"#.utf8)
                _ = writeFrame(fd: fd, opcode: .frame, payload: ack)
            } else if frame.opcode == DiscordIPCOpcode.close.rawValue {
                return
            }

            if let limit = dropAfterFrames, handledOnConn >= limit {
                // Simulate Discord crashing or closing mid-session right after answering.
                return
            }
        }
    }

    private func readExact(fd: Int32, count: Int) -> Data? {
        var buf = Data(count: count)
        var off = 0
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return count == 0 }
            while off < count {
                let n = Darwin.recv(fd, base.advanced(by: off), count - off, 0)
                if n > 0 { off += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
        return ok ? buf : nil
    }

    private func readFrame(fd: Int32) -> CapturedFrame? {
        guard let hdr = readExact(fd: fd, count: 8),
              let parsed = DiscordPresence.decodeHeader(hdr),
              parsed.length <= 1_048_576 else { return nil }
        guard let payload = parsed.length == 0 ? Data() : readExact(fd: fd, count: Int(parsed.length)) else {
            return nil
        }
        return CapturedFrame(opcode: parsed.opcode, payload: payload)
    }

    private func writeFrame(fd: Int32, opcode: DiscordIPCOpcode, payload: Data) -> Bool {
        let data = DiscordPresence.encodeFrame(opcode: opcode, payload: payload)
        var off = 0
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            while off < data.count {
                let n = Darwin.send(fd, base.advanced(by: off), data.count - off, 0)
                if n > 0 { off += n }
                else if n < 0 && errno == EINTR { continue }
                else { return false }
            }
            return true
        }
    }
}

private func waitFor(_ timeout: TimeInterval = 2.0, _ predicate: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if predicate() { return true }
        usleep(10_000)
    }
    return predicate()
}

@main
struct DiscordPresenceTests {
    static func main() {
        alarm(20)
        // Keep SIGPIPE at SIG_DFL so SO_NOSIGPIPE is genuinely exercised.
        _ = signal(SIGPIPE, SIG_DFL)

        // 1. Official Application ID, wire header framing, and all game title mappings
        precondition(DiscordPresence.clientID == "1583631795755294763")
        let samplePayload = Data(#"{"v":1}"#.utf8)
        let encoded = DiscordPresence.encodeFrame(opcode: .handshake, payload: samplePayload)
        precondition(encoded.count == 8 + samplePayload.count)
        let header = DiscordPresence.decodeHeader(encoded.prefix(8))
        precondition(header?.opcode == 0 && header?.length == UInt32(samplePayload.count))
        precondition(Array(encoded.prefix(8)) == [0, 0, 0, 0, 7, 0, 0, 0])

        let allIDs = [
            "cod1", "uo", "cod2", "cod3", "cod4", "cod4x", "waw", "mw2", "iw4", "bo1",
            "mw3", "iw5", "bo2", "ghosts", "iw6x", "aw", "s1x", "bo3", "boiii", "iw", "iw7mod",
            "mwr", "horizonmw", "wwii", "bo4", "mw19", "iw8mod", "iw8x", "mw2r",
            "coldwar", "t9mod", "vanguard", "mwii", "mwiii",
            "bo6", "t10mod", "bo7", "kronos", "mw4",
        ]
        for id in allIDs {
            let name = DiscordPresence.gameName(forID: id)
            precondition(name != nil && name!.hasPrefix("Call of Duty"), "Missing clean name for \(id)")
        }
        precondition(DiscordPresence.gameName(forID: "iw6x") == "Call of Duty: Ghosts")
        precondition(DiscordPresence.gameName(forID: "s1x") == "Call of Duty: Advanced Warfare")
        precondition(DiscordPresence.gameName(forID: "iw8x") == "Call of Duty: Modern Warfare")
        print("PASS Application ID, LE frame header, and all title names")

        // 2. Silent no-op when no Discord socket exists
        let emptyDir = "/tmp/sil-drpc-empty-\(getpid())"
        try! FileManager.default.createDirectory(atPath: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: emptyDir) }
        let offlineClient = DiscordPresence(socketDirectories: [emptyDir], reconnectInterval: 60.0)
        offlineClient.setActivity(details: "Call of Duty: Black Ops 6")
        precondition(offlineClient.flush(timeout: 2.0))
        offlineClient.clearActivity()
        precondition(offlineClient.flush(timeout: 2.0))
        offlineClient.clearSynchronouslyOnTerminate(timeout: 0.4)
        print("PASS silent no-op when Discord is not running")

        // 3. Handshake, SET_ACTIVITY, and clean clear on exit
        let server = MockDiscordIPCServer()
        server.start()
        defer { server.stop() }

        let client = DiscordPresence(socketDirectories: [server.directory], reconnectInterval: 60.0)
        let fixedStart = 1_766_000_000
        client.setActivity(DiscordPresenceActivity(
            details: "Call of Duty: Black Ops 6",
            state: "Playing on macOS",
            startTimestamp: fixedStart
        ))
        precondition(client.flush(timeout: 2.0))
        precondition(waitFor { server.frames.count >= 2 }, "Expected HANDSHAKE + SET_ACTIVITY")

        let handshake = server.frames[0]
        precondition(handshake.opcode == DiscordIPCOpcode.handshake.rawValue)
        precondition(handshake.json?["v"] as? Int == 1)
        precondition(handshake.json?["client_id"] as? String == "1583631795755294763")

        let setFrame = server.frames[1]
        precondition(setFrame.opcode == DiscordIPCOpcode.frame.rawValue)
        let setJSON = setFrame.json!
        precondition(setJSON["cmd"] as? String == "SET_ACTIVITY")
        precondition((setJSON["nonce"] as? String)?.isEmpty == false)
        let args = setJSON["args"] as! [String: Any]
        precondition(args["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier))
        let act = args["activity"] as! [String: Any]
        precondition(act["type"] as? Int == 0)
        precondition(act["details"] as? String == "Call of Duty: Black Ops 6")
        precondition(act["state"] as? String == "Playing on macOS")
        let ts = act["timestamps"] as! [String: Any]
        precondition(ts["start"] as? Int == fixedStart)
        precondition(act["assets"] == nil, "Must omit assets/large_image so Discord uses app icon")

        client.clearActivity()
        precondition(client.flush(timeout: 2.0))
        precondition(waitFor { server.frames.count >= 3 }, "Expected SET_ACTIVITY clear")
        let clearFrame = server.frames[2]
        precondition(clearFrame.opcode == DiscordIPCOpcode.frame.rawValue)
        let clearArgs = clearFrame.json?["args"] as? [String: Any]
        precondition(clearArgs?["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier))
        precondition(clearArgs?["activity"] is NSNull, "Expected activity: null on clear")
        print("PASS handshake, SET_ACTIVITY payload, and clear on exit")

        // 4. Disable toggle clears immediately; re-enable mid-game broadcasts active title; bounded terminate clear
        server.resetCaptured()
        client.setActivity(details: "Call of Duty: Black Ops Cold War")
        precondition(client.flush(timeout: 2.0))
        precondition(waitFor { server.frames.count >= 2 })

        client.setEnabled(false)
        precondition(client.flush(timeout: 2.0))
        precondition(waitFor {
            server.frames.contains {
                $0.opcode == DiscordIPCOpcode.frame.rawValue
                    && (($0.json?["args"] as? [String: Any])?["activity"] is NSNull)
            }
        }, "Expected immediate clear on disable")

        let countWhileDisabled = server.frames.count
        client.setActivity(details: "Call of Duty: Modern Warfare 4")
        precondition(client.flush(timeout: 2.0))
        usleep(50_000)
        precondition(server.frames.count == countWhileDisabled, "Disabled client must not send frames")

        client.setEnabled(true)
        precondition(client.flush(timeout: 2.0))
        precondition(waitFor {
            server.frames.contains {
                (($0.json?["args"] as? [String: Any])?["activity"] as? [String: Any])?["details"] as? String
                    == "Call of Duty: Modern Warfare 4"
            }
        }, "Re-enabling should immediately broadcast active game")

        let t0 = Date()
        client.clearSynchronouslyOnTerminate(timeout: 0.4)
        precondition(Date().timeIntervalSince(t0) < 0.4, "Terminate clear must stay bounded")
        print("PASS disable/re-enable toggle and bounded clear on terminate")

        // 5. Abrupt peer disconnect (SO_NOSIGPIPE safety) + clean automatic reconnect
        server.resetCaptured()
        server.dropAfterFrames = 2 // Drop immediately after HANDSHAKE + first SET_ACTIVITY
        let resilientClient = DiscordPresence(socketDirectories: [server.directory], reconnectInterval: 60.0)
        resilientClient.setActivity(details: "Call of Duty: World at War")
        precondition(resilientClient.flush(timeout: 2.0))
        usleep(50_000) // Allow mock server to close peer socket

        server.dropAfterFrames = nil
        resilientClient.setActivity(details: "Call of Duty: Black Ops 7")
        precondition(resilientClient.flush(timeout: 2.0))
        precondition(waitFor {
            server.frames.contains {
                (($0.json?["args"] as? [String: Any])?["activity"] as? [String: Any])?["details"] as? String
                    == "Call of Duty: Black Ops 7"
            }
        }, "Client must survive abrupt peer disconnect (SO_NOSIGPIPE) and reconnect cleanly")
        resilientClient.clearSynchronouslyOnTerminate(timeout: 0.4)
        print("PASS abrupt disconnect SO_NOSIGPIPE safety and clean reconnect")

        alarm(0)
        print("ALL DISCORD PRESENCE TESTS PASSED")
    }
}
