import Darwin
import Foundation

// Executable Swift regression suite compiled directly against the real
// Siliconium production sources (Model.swift, GameWindowWatcher.swift, etc.).
// Covers:
//   - M12: permanent MW3 op invalidation, serialized drain before teardown,
//          and adversarial readability-queued-before-termination -> termination
//          -> late-readability-delivery ordering proving zero state resurrection
//   - H7:  coordinated Swift supervisor grace deadline (>= 6s, 8.0s)
//   - M15: Settings.load() explicit error on invalid UTF-8 / unreadable / dir,
//          preserveDiskOnSave guard, and non-destructive readUTF8Value()
//   - M14: PE32 NumberOfSections >= 1, SizeOfOptionalHeader >= 96, section
//          bounds, and ZIP Central Directory (PK\x01\x02) validation parity
//   - M17: Store/Workshop/Open/Logout guards and library refresh failure safety

@main
struct SteamMW3LifecycleTests {
    private static func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func writeLE16(_ buf: inout [UInt8], at off: Int, _ val: UInt16) {
        buf[off] = UInt8(val & 0xFF)
        buf[off + 1] = UInt8((val >> 8) & 0xFF)
    }

    private static func writeLE32(_ buf: inout [UInt8], at off: Int, _ val: UInt32) {
        buf[off] = UInt8(val & 0xFF)
        buf[off + 1] = UInt8((val >> 8) & 0xFF)
        buf[off + 2] = UInt8((val >> 16) & 0xFF)
        buf[off + 3] = UInt8((val >> 24) & 0xFF)
    }

    private static func makePE32(
        size: Int = 2048,
        machine: UInt16 = 0x014C,
        numSections: UInt16 = 1,
        optSize: UInt16 = 224,
        optMagic: UInt16 = 0x010B,
        rawPtr: UInt32 = 512,
        rawSize: UInt32 = 512
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: max(size, 64))
        bytes[0] = 0x4D
        bytes[1] = 0x5A
        let peOff = 0x80
        writeLE32(&bytes, at: 0x3C, UInt32(peOff))
        if peOff + 26 <= bytes.count {
            bytes[peOff] = 0x50
            bytes[peOff + 1] = 0x45
            bytes[peOff + 2] = 0x00
            bytes[peOff + 3] = 0x00
            writeLE16(&bytes, at: peOff + 4, machine)
            writeLE16(&bytes, at: peOff + 6, numSections)
            writeLE16(&bytes, at: peOff + 20, optSize)
            writeLE16(&bytes, at: peOff + 24, optMagic)
            if optSize >= 96 && peOff + 24 + 64 <= bytes.count {
                let optOff = peOff + 24
                let secTableEnd = optOff + Int(optSize) + Int(numSections) * 40
                let sizeOfHeaders = max(secTableEnd, min(Int(rawPtr), bytes.count))
                writeLE32(&bytes, at: optOff + 56, UInt32(bytes.count))      // SizeOfImage
                writeLE32(&bytes, at: optOff + 60, UInt32(sizeOfHeaders))    // SizeOfHeaders
            }
        }
        let secOff = peOff + 24 + Int(optSize)
        if numSections >= 1 && secOff + 40 <= bytes.count {
            let name: [UInt8] = Array(".text\0\0\0".utf8)
            for i in 0..<8 { bytes[secOff + i] = name[i] }
            writeLE32(&bytes, at: secOff + 8, rawSize)  // VirtualSize
            writeLE32(&bytes, at: secOff + 16, rawSize)
            writeLE32(&bytes, at: secOff + 20, rawPtr)
        }
        return Data(bytes)
    }

    private static func makeValidZip(fileName: String = "a.txt", content: Data = Data("hello".utf8)) -> Data {
        let nameBytes = Array(fileName.utf8)
        let bodyBytes = Array(content)
        var out: [UInt8] = []
        // Local File Header (30 bytes + name + data)
        var lfh = [UInt8](repeating: 0, count: 30)
        lfh[0] = 0x50; lfh[1] = 0x4B; lfh[2] = 0x03; lfh[3] = 0x04
        writeLE16(&lfh, at: 4, 20)
        writeLE32(&lfh, at: 18, UInt32(bodyBytes.count))
        writeLE32(&lfh, at: 22, UInt32(bodyBytes.count))
        writeLE16(&lfh, at: 26, UInt16(nameBytes.count))
        out.append(contentsOf: lfh)
        out.append(contentsOf: nameBytes)
        out.append(contentsOf: bodyBytes)

        let cdOffset = UInt32(out.count)
        // Central Directory File Header (46 bytes + name)
        var cd = [UInt8](repeating: 0, count: 46)
        cd[0] = 0x50; cd[1] = 0x4B; cd[2] = 0x01; cd[3] = 0x02
        writeLE16(&cd, at: 4, 20)
        writeLE16(&cd, at: 6, 20)
        writeLE32(&cd, at: 20, UInt32(bodyBytes.count))
        writeLE32(&cd, at: 24, UInt32(bodyBytes.count))
        writeLE16(&cd, at: 28, UInt16(nameBytes.count))
        writeLE32(&cd, at: 42, 0) // local header offset
        out.append(contentsOf: cd)
        out.append(contentsOf: nameBytes)

        let cdSize = UInt32(out.count) - cdOffset
        // EOCD (22 bytes)
        var eocd = [UInt8](repeating: 0, count: 22)
        eocd[0] = 0x50; eocd[1] = 0x4B; eocd[2] = 0x05; eocd[3] = 0x06
        writeLE16(&eocd, at: 8, 1)
        writeLE16(&eocd, at: 10, 1)
        writeLE32(&eocd, at: 12, cdSize)
        writeLE32(&eocd, at: 16, cdOffset)
        out.append(contentsOf: eocd)
        return Data(out)
    }

    private static func makeFakeEOCDWithoutCentralDir() -> Data {
        // Starts with PK\x03\x04 and ends with a PK\x05\x06 EOCD whose central
        // directory offset points at non-PK\x01\x02 garbage.
        var out = [UInt8](repeating: 0x41, count: 128)
        out[0] = 0x50; out[1] = 0x4B; out[2] = 0x03; out[3] = 0x04
        let cdOffset: UInt32 = 40
        let cdSize: UInt32 = 66
        let eocdOff = 106
        out[eocdOff] = 0x50; out[eocdOff + 1] = 0x4B; out[eocdOff + 2] = 0x05; out[eocdOff + 3] = 0x06
        writeLE16(&out, at: eocdOff + 8, 1)
        writeLE16(&out, at: eocdOff + 10, 1)
        writeLE32(&out, at: eocdOff + 12, cdSize)
        writeLE32(&out, at: eocdOff + 16, cdOffset)
        return Data(out)
    }

    private static func makeEmptyZip() -> Data {
        // Local header magic + EOCD claiming 0 entries.
        var out = [UInt8](repeating: 0, count: 52)
        out[0] = 0x50; out[1] = 0x4B; out[2] = 0x03; out[3] = 0x04
        out[30] = 0x50; out[31] = 0x4B; out[32] = 0x05; out[33] = 0x06
        return Data(out)
    }

    // MARK: - M15 Settings Tests

    private static func testM15Settings() throws {
        let dir = try makeTempDir("sil-m15")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Missing file returns clean empty Settings with preserveDiskOnSave == false
        let missing = dir.appendingPathComponent("absent.conf")
        let empty = try Settings.load(from: missing)
        precondition(empty.values.isEmpty)
        precondition(!empty.preserveDiskOnSave)

        // 2. Valid UTF-8 file preserves trailing spaces in _DIR keys
        let valid = dir.appendingPathComponent("valid.conf")
        try "# header\nFOO=bar\nIW5_DIR=/Volumes/SSD/CoD \n".write(to: valid, atomically: true, encoding: .utf8)
        let parsed = try Settings.load(from: valid)
        precondition(parsed["FOO"] == "bar")
        precondition(parsed["IW5_DIR"] == "/Volumes/SSD/CoD ")

        // 3. Invalid UTF-8 byte (preserved by Python surrogateescape) MUST THROW invalidUTF8, never blank Settings
        let nonUTF8 = dir.appendingPathComponent("nonutf8.conf")
        var raw = Data("KEEP_KEY=keep_val\nLEGACY=".utf8)
        raw.append(contentsOf: [0xFF, 0xFE, 0x0A])
        raw.append(Data("IW5_DIR=/tmp/mw3-real\n".utf8))
        try raw.write(to: nonUTF8)

        var threwInvalidUTF8 = false
        do {
            _ = try Settings.load(from: nonUTF8)
        } catch let err as SettingsLoadError {
            threwInvalidUTF8 = (err == .invalidUTF8)
        }
        precondition(threwInvalidUTF8, "Settings.load must throw invalidUTF8 on non-UTF-8 bytes")

        // 4. Non-destructive readUTF8Value reads IW5_DIR without touching non-UTF-8 file
        precondition(Settings.readUTF8Value(forKey: "IW5_DIR", from: nonUTF8) == "/tmp/mw3-real")
        precondition(Settings.readUTF8Value(forKey: "KEEP_KEY", from: nonUTF8) == "keep_val")

        // 5. preserveDiskOnSave prevents save() from wiping non-UTF-8 settings.conf
        var guarded = parsed
        guarded.preserveDiskOnSave = true
        guarded["IW5_DIR"] = "/tmp/overwrite-attempt"
        guarded.save(to: nonUTF8)
        let diskAfter = try Data(contentsOf: nonUTF8)
        precondition(diskAfter == raw, "save() must NOT overwrite settings.conf when preserveDiskOnSave is true")

        // 6. Unreadable file (chmod 000) and directory both throw unreadable
        let unreadable = dir.appendingPathComponent("unreadable.conf")
        try "A=1\n".write(to: unreadable, atomically: true, encoding: .utf8)
        chmod(unreadable.path, 0)
        defer { chmod(unreadable.path, 0o600) }
        var threwUnreadable = false
        do {
            _ = try Settings.load(from: unreadable)
        } catch let err as SettingsLoadError {
            if case .unreadable = err { threwUnreadable = true }
        }
        precondition(threwUnreadable, "Settings.load must throw unreadable on chmod 000 file")

        var threwDir = false
        do {
            _ = try Settings.load(from: dir)
        } catch let err as SettingsLoadError {
            if case .unreadable = err { threwDir = true }
        }
        precondition(threwDir, "Settings.load must throw unreadable on directory")

        print("PASS M15 Settings.load explicit error, readUTF8Value, and preserveDiskOnSave")
    }

    // MARK: - M14 PE32 & ZIP Central Directory Parity Tests

    private static func testM14Validation() throws {
        let dir = try makeTempDir("sil-m14")
        defer { try? FileManager.default.removeItem(at: dir) }

        // PE32 negative cases (Codex exact failing case: 1,024-byte PE with 0 sections and 2-byte opt header)
        let stubZeroSec = dir.appendingPathComponent("stub-zero-sec.dll")
        try makePE32(size: 1024, numSections: 0, optSize: 2).write(to: stubZeroSec)
        precondition(!AppState.isValidPE32(stubZeroSec), "must reject 0-section 2-byte optional header PE stub")

        let smallOpt = dir.appendingPathComponent("small-opt.dll")
        try makePE32(size: 2048, numSections: 1, optSize: 64).write(to: smallOpt)
        precondition(!AppState.isValidPE32(smallOpt), "must reject PE32 with SizeOfOptionalHeader < 96")

        let zeroSecFullOpt = dir.appendingPathComponent("zero-sec-full-opt.dll")
        try makePE32(size: 2048, numSections: 0, optSize: 224).write(to: zeroSecFullOpt)
        precondition(!AppState.isValidPE32(zeroSecFullOpt), "must reject PE32 with NumberOfSections == 0")

        let oobSec = dir.appendingPathComponent("oob-sec.dll")
        try makePE32(size: 2048, numSections: 1, optSize: 224, rawPtr: 1800, rawSize: 512).write(to: oobSec)
        precondition(!AppState.isValidPE32(oobSec), "must reject PE32 with section raw data past EOF")

        let pe64 = dir.appendingPathComponent("pe64.dll")
        try makePE32(size: 2048, machine: 0x8664, numSections: 1, optSize: 240, optMagic: 0x020B).write(to: pe64)
        precondition(!AppState.isValidPE32(pe64), "must reject 64-bit PE32+")

        // Valid PE32 positive case
        let goodPE = dir.appendingPathComponent("good-pe32.dll")
        try makePE32(size: 2048, numSections: 1, optSize: 224, rawPtr: 512, rawSize: 512).write(to: goodPE)
        precondition(AppState.isValidPE32(goodPE), "must accept valid 32-bit PE32")

        // M14-A negative: PE32 with a zeroed section header (rawSize == 0, virtSize == 0) must be rejected
        let zeroedSec = dir.appendingPathComponent("zeroed-sec.dll")
        try makePE32(size: 2048, numSections: 1, optSize: 224, rawPtr: 512, rawSize: 0).write(to: zeroedSec)
        precondition(!AppState.isValidPE32(zeroedSec), "M14-A: must reject PE32 with zeroed section header")

        // ZIP / IWD negative & positive cases
        let fakeEOCD = dir.appendingPathComponent("fake-eocd.iwd")
        try makeFakeEOCDWithoutCentralDir().write(to: fakeEOCD)
        precondition(!AppState.isValidIWDArchive(fakeEOCD), "must reject archive with PK\\x05\\x06 EOCD but no PK\\x01\\x02 central directory")

        let emptyZip = dir.appendingPathComponent("empty.iwd")
        try makeEmptyZip().write(to: emptyZip)
        precondition(!AppState.isValidIWDArchive(emptyZip), "must reject empty ZIP with 0 entries")

        let goodZip = dir.appendingPathComponent("good.iwd")
        try makeValidZip().write(to: goodZip)
        precondition(AppState.isValidIWDArchive(goodZip), "must accept real ZIP with valid EOCD and PK\\x01\\x02 central directory")

        // End-to-end checkIW5Problem parity
        let iw5 = dir.appendingPathComponent("mw3", isDirectory: true)
        let mainDir = iw5.appendingPathComponent("main", isDirectory: true)
        let zoneDir = iw5.appendingPathComponent("zone/english", isDirectory: true)
        try FileManager.default.createDirectory(at: mainDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: zoneDir, withIntermediateDirectories: true)
        try makePE32().write(to: iw5.appendingPathComponent("mss32.dll"))
        try makePE32().write(to: iw5.appendingPathComponent("binkw32.dll"))
        try "english\n".write(to: iw5.appendingPathComponent("localization.txt"), atomically: true, encoding: .utf8)
        try makeValidZip(fileName: "base.txt").write(to: mainDir.appendingPathComponent("iw_00.iwd"))
        try makeValidZip(fileName: "loc.txt").write(to: mainDir.appendingPathComponent("localized_english_iw00.iwd"))
        var ff = Data("IWffu100".utf8)
        ff.append(Data(repeating: 0x22, count: 8192))
        try ff.write(to: zoneDir.appendingPathComponent("so_survival_mp_dome.ff"))

        precondition(AppState.checkIW5Problem(iw5) == nil, "complete valid IW5 folder must pass checkIW5Problem")

        // Real MW3 22-byte empty ZIP patch placeholders (e.g. iw_24.iwd, localized_english_iw04.iwd) must be accepted
        let officialEmptyZip = Data([0x50, 0x4B, 0x05, 0x06] + Array(repeating: UInt8(0), count: 18))
        try officialEmptyZip.write(to: mainDir.appendingPathComponent("iw_24.iwd"))
        try officialEmptyZip.write(to: mainDir.appendingPathComponent("localized_english_iw04.iwd"))
        precondition(AppState.checkIW5Problem(iw5) == nil, "official 22-byte empty ZIP patch .iwd files must pass checkIW5Problem")
        // Reject malformed >22-byte 0-entry ZIP even with allowEmpty: true
        precondition(!AppState.isValidIWDArchive(emptyZip, allowEmpty: true), "malformed 52-byte 0-entry ZIP must still be rejected")
        try FileManager.default.removeItem(at: mainDir.appendingPathComponent("iw_24.iwd"))
        try FileManager.default.removeItem(at: mainDir.appendingPathComponent("localized_english_iw04.iwd"))

        // M14-A negative: one valid Survival FastFile followed by a corrupted Survival FastFile must fail
        try Data("NOT_A_FASTFILE".utf8).write(to: zoneDir.appendingPathComponent("so_survival_mp_seatown.ff"))
        precondition(AppState.checkIW5Problem(iw5) != nil, "M14-A: corrupted second Survival FastFile must fail checkIW5Problem")
        try FileManager.default.removeItem(at: zoneDir.appendingPathComponent("so_survival_mp_seatown.ff"))

        // Corrupt second archive iw_01.iwd with fake EOCD (no central dir) MUST fail checkIW5Problem
        try makeFakeEOCDWithoutCentralDir().write(to: mainDir.appendingPathComponent("iw_01.iwd"))
        precondition(AppState.checkIW5Problem(iw5) != nil, "corrupt iw_01.iwd without valid central directory must fail checkIW5Problem")
        try FileManager.default.removeItem(at: mainDir.appendingPathComponent("iw_01.iwd"))

        // Replace binkw32.dll with 0-section 2-byte opt header stub MUST fail checkIW5Problem
        try makePE32(size: 1024, numSections: 0, optSize: 2).write(to: iw5.appendingPathComponent("binkw32.dll"))
        precondition(AppState.checkIW5Problem(iw5) != nil, "invalid binkw32.dll PE stub must fail checkIW5Problem")

        print("PASS M14 PE32 section/optional-header bounds and ZIP PK\\x01\\x02 central directory validation")
    }

    // MARK: - M12 Permanent Op Invalidation & Serialized Drain Tests

    /// Exercises the exact adversarial ordering Codex reported in M12:
    ///   1. Readability handler extracts a batch (`MW3_EVENT|QR_URL|...`, `ERROR: ...`)
    ///      and queues a main-actor delivery BEFORE termination.
    ///   2. Termination runs first, removes opID from cancelling set, retires opID,
    ///      and clears active operation state (BEFORE any new opID is started).
    ///   3. The previously queued readability delivery finally executes.
    /// Proves zero state resurrection AND serialized real-Process pipe draining.
    private static func testM12LifecycleOrdering() throws {
        // Part A: Adversarial forced ordering (readability queued -> termination -> late readability delivery)
        final class OpStateHarness {
            var mw3DownloadOpID: UInt64 = 0
            var mw3ActiveOpID: UInt64? = nil
            var mw3CancellingOpIDs: Set<UInt64> = []
            var mw3RetiredOpIDs: Set<UInt64> = []
            var hasActiveProcess = false
            var authPrompt: String? = nil
            var downloadError: String? = nil
            var stage: String? = nil
            var deliveredOrder: [String] = []

            func startOp() -> UInt64 {
                mw3DownloadOpID &+= 1
                let opID = mw3DownloadOpID
                mw3ActiveOpID = opID
                hasActiveProcess = true
                authPrompt = nil
                downloadError = nil
                stage = "preparing"
                return opID
            }

            func makeDeliverClosure(opID: UInt64) -> ([String]) -> Void {
                return { [weak self] batch in
                    guard let self,
                          AppState.mw3CanDeliverOutput(
                              opID: opID,
                              activeOpID: self.mw3ActiveOpID,
                              latestOpID: self.mw3DownloadOpID,
                              hasProcess: self.hasActiveProcess,
                              retiredOpIDs: self.mw3RetiredOpIDs,
                              cancellingOpIDs: self.mw3CancellingOpIDs
                          ) else { return }
                    for line in batch {
                        self.deliveredOrder.append(line)
                        if line.hasPrefix("MW3_EVENT|QR_URL|") {
                            self.authPrompt = String(line.dropFirst("MW3_EVENT|QR_URL|".count))
                        } else if line.hasPrefix("ERROR: ") {
                            self.downloadError = String(line.dropFirst(7))
                        }
                    }
                }
            }

            func terminateOp(opID: UInt64, tail: [String], deliver: ([String]) -> Void) {
                guard mw3DownloadOpID == opID else { return }
                guard mw3ActiveOpID == opID, !mw3RetiredOpIDs.contains(opID) else { return }
                let wasCancelled = mw3CancellingOpIDs.contains(opID)
                if !wasCancelled && !tail.isEmpty { deliver(tail) }
                mw3RetiredOpIDs.insert(opID)
                mw3ActiveOpID = nil
                mw3CancellingOpIDs.remove(opID)
                hasActiveProcess = false
                authPrompt = nil
                stage = nil
            }
        }

        let harness = OpStateHarness()
        let op1 = harness.startOp()
        let deliver1 = harness.makeDeliverClosure(opID: op1)

        // Step 1: Capture a queued readability batch BEFORE termination (and mark op1 cancelling).
        let lateBatch = ["MW3_EVENT|QR_URL|https://s.team/q/1/resurrected", "ERROR: late ghost error"]
        harness.mw3CancellingOpIDs.insert(op1)

        // Step 2: Termination completes BEFORE any new op increments mw3DownloadOpID.
        // Notice mw3DownloadOpID is STILL == op1 and mw3CancellingOpIDs no longer contains op1!
        harness.terminateOp(opID: op1, tail: ["ERROR: cancelled tail"], deliver: deliver1)
        precondition(harness.mw3DownloadOpID == op1)
        precondition(!harness.mw3CancellingOpIDs.contains(op1))
        precondition(harness.mw3RetiredOpIDs.contains(op1))
        precondition(harness.mw3ActiveOpID == nil)
        precondition(harness.authPrompt == nil && harness.downloadError == nil && harness.stage == nil)

        // Step 3: Late readability delivery finally runs! Must be completely ignored.
        deliver1(lateBatch)
        precondition(harness.authPrompt == nil, "late readability delivery must NOT resurrect mw3AuthPrompt")
        precondition(harness.downloadError == nil, "late readability delivery must NOT resurrect mw3DownloadError")
        precondition(harness.stage == nil, "late readability delivery must NOT resurrect mw3Download")
        precondition(harness.deliveredOrder.isEmpty, "cancelled + retired op must deliver zero late lines")

        // Normal (non-cancelled) completion also blocks late readability delivery after teardown.
        let op2 = harness.startOp()
        let deliver2 = harness.makeDeliverClosure(opID: op2)
        deliver2(["MW3_EVENT|QR_URL|https://s.team/q/1/live"])
        precondition(harness.authPrompt == "https://s.team/q/1/live")
        harness.terminateOp(opID: op2, tail: ["ERROR: real final tail error"], deliver: deliver2)
        precondition(harness.deliveredOrder == ["MW3_EVENT|QR_URL|https://s.team/q/1/live", "ERROR: real final tail error"])
        precondition(harness.authPrompt == nil, "termination must clear authPrompt")
        precondition(harness.downloadError == "real final tail error", "final tail must be delivered BEFORE teardown")
        // Late readability block arrives after normal teardown (before op3 starts) -> ignored!
        deliver2(["MW3_EVENT|QR_URL|https://s.team/q/1/ghost", "ERROR: overwritten error"])
        precondition(harness.authPrompt == nil, "late readability delivery after normal exit must NOT resurrect authPrompt")
        precondition(harness.downloadError == "real final tail error", "late readability delivery must NOT mutate final error")

        // Part B: Exercise REAL production AppState.MW3StreamRelay with a real child Process
        // emitting rapid multi-chunk lines + trailing unterminated line right before exit.
        let relayDone = DispatchSemaphore(value: 0)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "for i in $(seq 1 40); do printf 'LINE-%02d\\n' \"$i\"; done; printf 'TAIL-NO-NL'"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe

        var received: [String] = []
        var terminated = false
        var lateAfterTerm = false
        let relay = AppState.MW3StreamRelay(opID: 99)

        let deliver: @MainActor ([String]) -> Void = { batch in
            if terminated {
                lateAfterTerm = true
                return
            }
            received.append(contentsOf: batch)
        }

        pipe.fileHandleForReading.readabilityHandler = { h in
            relay.handleReadable(h, deliver: deliver)
        }
        p.terminationHandler = { _ in
            relay.handleTermination(readHandle: pipe.fileHandleForReading) { tail in
                if !tail.isEmpty { deliver(tail) }
                terminated = true
                relayDone.signal()
            }
        }
        try p.run()

        // Pump main RunLoop so DispatchQueue.main blocks execute in FIFO order.
        let waitEnd = Date().addingTimeInterval(5.0)
        while relayDone.wait(timeout: .now()) != .success && Date() < waitEnd {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }
        // Pump briefly after termination to catch any straggler readability delivery.
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.15))

        precondition(terminated, "MW3StreamRelay termination handler must fire")
        precondition(!lateAfterTerm, "MW3StreamRelay must deliver all readability batches strictly BEFORE termination")
        precondition(received.count == 41, "expected 41 lines (40 + trailing), got \(received.count)")
        precondition(received.first == "LINE-01" && received[39] == "LINE-40" && received.last == "TAIL-NO-NL")

        print("PASS M12 permanent op invalidation, zero late-readability resurrection, and serialized MW3StreamRelay")
    }

    // MARK: - H7 Coordinated Supervisor Quit Deadline Test

    private static func testH7SupervisorDeadline() {
        precondition(
            AppState.mw3SupervisorGraceSeconds >= 6.0,
            "H7 requires Swift quit/cancel escalation deadline >= 6.0s to coordinate with Python's 3s+ killpg cleanup"
        )
        print("PASS H7 Swift supervisor grace deadline (\(AppState.mw3SupervisorGraceSeconds)s >= 6.0s)")
    }

    // MARK: - M17 Mutual Exclusion & Refresh Failure Guard Tests

    private static func testM17SteamLifecycleGuards() {
        // Store & Workshop MUST be blocked while loggingOutSteam == true (even when progress == nil).
        precondition(
            AppState.canOpenSteamStoreOrWorkshopState(
                engineInstalled: true, openingSteam: false, openingSteamConsole: false,
                loggingOutSteam: false, hasProgress: false
            ),
            "Store/Workshop should be allowed when idle and engine installed"
        )
        precondition(
            !AppState.canOpenSteamStoreOrWorkshopState(
                engineInstalled: true, openingSteam: false, openingSteamConsole: false,
                loggingOutSteam: true, hasProgress: false
            ),
            "M17: Store/Workshop MUST be blocked during loggingOutSteam"
        )
        // Log Out MUST be blocked while a Store/Workshop command is in flight OR library refresh failed.
        precondition(
            AppState.canLogOutSteamState(
                engineInstalled: true, hasRunningGame: false, bo2SessionActive: false,
                hasProgress: false, openingSteam: false, openingSteamConsole: false,
                loggingOutSteam: false, steamActionCount: 0, steamLibraryRefreshFailed: false,
                hasActiveSteamDownload: false, mw3DownloadActive: false
            ),
            "Log Out should be allowed when idle"
        )
        precondition(
            !AppState.canLogOutSteamState(
                engineInstalled: true, hasRunningGame: false, bo2SessionActive: false,
                hasProgress: false, openingSteam: false, openingSteamConsole: false,
                loggingOutSteam: false, steamActionCount: 1, steamLibraryRefreshFailed: false,
                hasActiveSteamDownload: false, mw3DownloadActive: false
            ),
            "M17: Log Out MUST be blocked while a Store/Workshop command is in flight"
        )
        precondition(
            !AppState.canLogOutSteamState(
                engineInstalled: true, hasRunningGame: false, bo2SessionActive: false,
                hasProgress: false, openingSteam: false, openingSteamConsole: false,
                loggingOutSteam: false, steamActionCount: 0, steamLibraryRefreshFailed: true,
                hasActiveSteamDownload: false, mw3DownloadActive: false
            ),
            "M17: Log Out MUST be blocked when Steam library refresh failed"
        )
        print("PASS M17 Store/Workshop/Logout mutual exclusion and refresh-failure guards")
    }

    static func main() {
        alarm(30)
        do {
            try testM15Settings()
            try testM14Validation()
            try testM12LifecycleOrdering()
            testH7SupervisorDeadline()
            testM17SteamLifecycleGuards()
        } catch {
            fputs("ERROR: \(error)\n", stderr)
            exit(1)
        }
        alarm(0)
        print("PASS all executable Swift M12/H7/M14/M15/M17 lifecycle tests")
    }
}
