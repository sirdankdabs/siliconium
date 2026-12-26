import CoreGraphics
import CryptoKit
import Darwin
import Foundation

/// Read-only checks, fast ROM verification, preflight diagnostics, and
/// structured progress parsing shared by Siliconium and the COD3Disc helper.
enum COD3Files {
    static let biosExtensions = ["bin", "rom0"]
    static let nativeSourceCommit = "265be956a342a7da756eff627d2e4d972e4cf1ad"
    static let nativePackagingTag = "cod3-native-v2-strip-S"
    static let coldBuildRequiredDiskMB = 2500
    static let incrementalBuildRequiredDiskMB = 600
    static let nativeResolutionScales = [1, 2, 3, 4, 6]

    static func formatNativeScale(_ scale: Int) -> String {
        switch scale {
        case 1: "1× (Native 448p)"
        case 2: "2× (896p · HD)"
        case 3: "3× (1344p · QHD)"
        case 4: "4× (1792p · 1800p)"
        case 6: "6× (4K · 2160p)"
        default: "\(scale)×"
        }
    }

    /// Resolve Siliconium's bundled zero-dependency ARM64 PS2 engine helper
    /// (`Contents/Helpers/SiliconiumCOD3`) without following symlinks.
    static func bundledNativeEngine(kitRoot: URL) -> URL? {
        let candidate = kitRoot
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Helpers/SiliconiumCOD3")
        var info = stat()
        guard lstat(candidate.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              access(candidate.path, X_OK) == 0 else { return nil }
        return candidate
    }

    /// A variable-refresh display can report zero. Do not label a pacing
    /// fallback as a measured refresh rate in the app or the game log.
    static var mainDisplayRefreshHz: Int? {
        guard let rate = CGDisplayCopyDisplayMode(CGMainDisplayID())?.refreshRate,
              rate.isFinite, rate > 0 else { return nil }
        return Int(rate.rounded())
    }

    // A PS2 ROM directory starts with consecutive, 16-byte RESET and ROMDIR
    // records. Check only a BIOS the player explicitly selected.
    static func isBIOS(_ url: URL) -> Bool {
        guard biosExtensions.contains(url.pathExtension.lowercased()),
              url.path.rangeOfCharacter(from: .newlines) == nil,
              let info = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, info.fileSize == 4 * 1024 * 1024,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 512 * 1024) else { return false }
        let reset = Data("RESET\0".utf8), directory = Data("ROMDIR\0".utf8), version = Data("ROMVER\0".utf8)
        var offset = 0
        while let match = data.range(of: reset, in: offset..<data.endIndex) {
            offset = match.upperBound
            let start = match.lowerBound
            guard start % 16 == 0, start + 32 <= data.count,
                  data[(start + 16)...].starts(with: directory) else { continue }
            var hasVersion = false
            for record in stride(from: start + 32, through: data.count - 16, by: 16) {
                if data[record] == 0 { return hasVersion }
                if data[record...].starts(with: version) { hasVersion = true }
            }
        }
        return false
    }

    struct Disc: Equatable, Sendable {
        let url: URL
        let serial: String
        let region: String
        let patchFPS: Int?
        let elfOffset: Int
        let elfLength: Int
        let entry: UInt32
        var supportsFPSPatch: Bool { patchFPS != nil }
        var isPAL: Bool { serial.hasPrefix("SLES-") }
        var expectedRedumpSize: Int64? { COD3Files.redumpV101Sizes[serial] }
        var knownV101ELFCRC: UInt32? { COD3Files.knownV101CRCs[serial] }
    }

    struct VerifiedDisc: Equatable, Sendable {
        let disc: Disc
        let elfCRC: UInt32
        let revision: String
        let fileSize: Int64
        let fastFingerprint: String
        let matchesKnownV101Size: Bool
        let matchesKnownV101CRC: Bool
    }

    struct DisplayCapabilities: Equatable, Sendable {
        let refreshHz: Int?
        let width: Int
        let height: Int

        var aspectRatio: Double { height > 0 ? Double(width) / Double(height) : (16.0 / 9.0) }
        var isUltrawide: Bool { aspectRatio > 1.85 }
        var recommendedDisplayMode: String { isUltrawide ? "ultrawide" : "wide" }
        var supportsHighRefresh: Bool { (refreshHz ?? 0) > 60 }

        static let standardFrameRateTargets = ["60", "90", "120", "144", "160", "165", "240"]

        static func current() -> DisplayCapabilities {
            let displayID = CGMainDisplayID()
            let bounds = CGDisplayBounds(displayID)
            let w = max(1, Int(bounds.width.rounded()))
            let h = max(1, Int(bounds.height.rounded()))
            return DisplayCapabilities(refreshHz: COD3Files.mainDisplayRefreshHz, width: w, height: h)
        }

        static func resolvedAspect(for mode: String, display: DisplayCapabilities = .current()) -> Float? {
            let wide: Float = 16.0 / 9.0
            switch mode {
            case "wide", "fill": return wide
            case "21:9": return 21.0 / 9.0
            case "32:9": return 32.0 / 9.0
            case "ultrawide":
                let desktop = Float(display.aspectRatio)
                return min(2 * wide, max(wide, desktop))
            default: return nil
            }
        }

        static func formatFrameRateTarget(_ target: String, displayHz: Int?) -> String {
            if target == "adaptive" {
                if let hz = displayHz, (30...480).contains(hz) {
                    return "Adaptive (\(hz) Hz)"
                }
                return "Adaptive (60 Hz fallback)"
            }
            if target == "0" { return "Uncapped" }
            if let hz = displayHz, String(hz) == target {
                return "\(target) FPS (Display native)"
            }
            return "\(target) FPS"
        }
    }

    enum PipelineStage: String, CaseIterable, Equatable, Sendable {
        case preflight
        case verify
        case tools
        case extract
        case recompile
        case compile
        case package
        case checkpoint
        case launch

        var displayTitle: String {
            switch self {
            case .preflight: "Checking environment"
            case .verify: "Verifying PS2 ROM"
            case .tools: "Preparing build tools"
            case .extract: "Extracting PS2 executable"
            case .recompile: "Recompiling EE/VU code"
            case .compile: "Compiling native Metal binary"
            case .package: "Signing & caching app"
            case .checkpoint: "Preparing Saint-Lô checkpoint"
            case .launch: "Ready to play"
            }
        }

        var systemImage: String {
            switch self {
            case .preflight: "checkmark.shield"
            case .verify: "opticaldisc"
            case .tools: "wrench.and.screwdriver"
            case .extract: "doc.zipper"
            case .recompile: "cpu"
            case .compile: "hammer"
            case .package: "signature"
            case .checkpoint: "flag.checkered"
            case .launch: "play.fill"
            }
        }

        var stepIndex: Int {
            (Self.allCases.firstIndex(of: self) ?? 0) + 1
        }

        static var totalSteps: Int { allCases.count }
    }

    struct PipelineProgress: Equatable, Sendable {
        let stage: PipelineStage
        let overallPercent: Int
        let stageCurrent: Int
        let stageTotal: Int
        let elapsedSeconds: Int?
        let etaSeconds: Int?
        let message: String

        var fraction: Double { Double(min(100, max(0, overallPercent))) / 100.0 }
        var hasStepCounts: Bool { stageTotal > 0 }

        static func formatDuration(_ seconds: Int) -> String {
            let clamped = max(0, seconds)
            if clamped < 60 { return "\(clamped)s" }
            let minutes = clamped / 60
            let rem = clamped % 60
            return rem == 0 ? "\(minutes)m" : "\(minutes)m \(rem)s"
        }

        var formattedElapsed: String? {
            guard let elapsedSeconds, elapsedSeconds >= 0 else { return nil }
            return Self.formatDuration(elapsedSeconds)
        }

        var formattedETA: String? {
            guard let etaSeconds, etaSeconds > 0 else { return nil }
            return "~\(Self.formatDuration(etaSeconds)) left"
        }

        var summaryLine: String {
            var parts = [message]
            if let eta = formattedETA, !message.contains("left") {
                parts.append(eta)
            }
            return parts.joined(separator: " · ")
        }

        /// Parse a structured `COD3_PROGRESS|stage|overallPct|cur|total|elapsedSec|etaSec|message` line.
        static func parse(_ line: String) -> PipelineProgress? {
            let prefix = "COD3_PROGRESS|"
            guard line.hasPrefix(prefix) else { return nil }
            let body = line.dropFirst(prefix.count)
            let fields = body.split(separator: "|", maxSplits: 6, omittingEmptySubsequences: false)
            guard fields.count == 7,
                  let stage = PipelineStage(rawValue: String(fields[0])),
                  let pct = Int(fields[1]),
                  let cur = Int(fields[2]),
                  let total = Int(fields[3]),
                  let rawElapsed = Int(fields[4]),
                  let rawETA = Int(fields[5]) else { return nil }
            let msg = String(fields[6]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !msg.isEmpty else { return nil }
            return PipelineProgress(
                stage: stage,
                overallPercent: min(100, max(0, pct)),
                stageCurrent: max(0, cur),
                stageTotal: max(0, total),
                elapsedSeconds: rawElapsed >= 0 ? rawElapsed : nil,
                etaSeconds: rawETA >= 0 ? rawETA : nil,
                message: msg
            )
        }
    }

    enum BuildStatus: Equatable, Sendable {
        case bundledReady
        case ready(revision: String, binarySizeBytes: Int64)
        case needsUpdate(revision: String)
        case needsFirstBuild(revision: String?)
        case missingCommandLineTools
        case insufficientDiskSpace(availableMB: Int, requiredMB: Int)

        var isReadyForInstantLaunch: Bool {
            switch self {
            case .bundledReady, .ready: return true
            default: return false
            }
        }

        var requiresCommandLineTools: Bool {
            switch self {
            case .bundledReady, .ready: return false
            default: return true
            }
        }

        var shortLabel: String {
            switch self {
            case .bundledReady: "Built-in ARM64 engine · Instant launch"
            case .ready: "Native ARM64 ready · Instant launch"
            case .needsUpdate: "Native update ready · Fast incremental rebuild"
            case .needsFirstBuild: "First-time ARM64 build required once"
            case .missingCommandLineTools: "Install Apple Command Line Tools to build"
            case .insufficientDiskSpace(let availableMB, let requiredMB):
                String(format: "Needs %.1f GB free disk space (%.1f GB available)",
                       Double(requiredMB) / 1024.0, Double(availableMB) / 1024.0)
            }
        }
    }

    struct PreflightReport: Equatable, Sendable {
        let hasCommandLineTools: Bool
        let freeDiskMB: Int
        let requiredDiskMB: Int
        let buildStatus: BuildStatus
        let hasBuildCache: Bool
        let recommendedJobs: Int
        let display: DisplayCapabilities

        var isBundledEngine: Bool { buildStatus == .bundledReady }

        /// Fast, read-only, off-main-thread readiness check for Own Files UI.
        static func inspectBuildReadiness(
            cod3Root: URL,
            kitRoot: URL,
            disc: Disc?,
            allowBundledEngine: Bool = true
        ) -> PreflightReport {
            let display = DisplayCapabilities.current()
            let jobs = COD3Files.recommendedBuildJobs()
            let freeMBOpt = COD3Files.availableDiskSpaceMB(at: cod3Root)
            let freeMB = freeMBOpt ?? 0
            let revision = COD3Files.resolveKnownRevision(cod3Root: cod3Root, disc: disc)
            let isPALDisc = disc?.isPAL == true || (revision?.hasPrefix("SLES-") ?? false)
            if allowBundledEngine, !isPALDisc, COD3Files.bundledNativeEngine(kitRoot: kitRoot) != nil {
                return PreflightReport(
                    hasCommandLineTools: true,
                    freeDiskMB: freeMB,
                    requiredDiskMB: 0,
                    buildStatus: .bundledReady,
                    hasBuildCache: true,
                    recommendedJobs: jobs,
                    display: display
                )
            }
            let hasCLT = COD3Files.hasAppleCommandLineTools()

            let cacheToolsNinja = cod3Root.appendingPathComponent("build-cache/tools/ninja-1.13.2/ninja")
            let revCacheBuild = revision.map {
                cod3Root.appendingPathComponent("build-cache/work/\($0)/build/build.ninja")
            }
            let hasIncrementalBuild = revCacheBuild.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            let hasCache = hasIncrementalBuild || FileManager.default.isExecutableFile(atPath: cacheToolsNinja.path)

            let currentPatchDigest = COD3Files.nativePatchDigest(kitRoot: kitRoot)
            var existingBinarySize: Int64?
            var receiptMatchesCurrent = false

            if let revision {
                let revDir = cod3Root.appendingPathComponent("native/\(revision)")
                let binaryURL = revDir.appendingPathComponent("Call of Duty 3.app/Contents/MacOS/COD3")
                let receiptURL = revDir.appendingPathComponent("build-receipt")
                if let info = try? binaryURL.resourceValues(forKeys: [.isRegularFileKey, .isExecutableKey, .fileSizeKey]),
                   info.isRegularFile == true, info.isExecutable == true, let size = info.fileSize, size > 0 {
                    existingBinarySize = Int64(size)
                    if let receipt = try? String(contentsOf: receiptURL, encoding: .utf8) {
                        let fields = receipt.split(whereSeparator: \.isWhitespace)
                        if fields.count >= 3,
                           String(fields[0]) == COD3Files.nativeSourceCommit,
                           let expectedDigest = currentPatchDigest,
                           String(fields[1]) == expectedDigest {
                            receiptMatchesCurrent = true
                        }
                    }
                }
            }

            let status: BuildStatus
            let requiredMB: Int
            if let revision, let size = existingBinarySize, receiptMatchesCurrent {
                status = .ready(revision: revision, binarySizeBytes: size)
                requiredMB = 0
            } else {
                let isUpdate = existingBinarySize != nil && revision != nil
                requiredMB = hasIncrementalBuild ? COD3Files.incrementalBuildRequiredDiskMB : COD3Files.coldBuildRequiredDiskMB
                if !hasCLT {
                    status = .missingCommandLineTools
                } else if let avail = freeMBOpt, avail < requiredMB {
                    status = .insufficientDiskSpace(availableMB: avail, requiredMB: requiredMB)
                } else if let revision, isUpdate {
                    status = .needsUpdate(revision: revision)
                } else {
                    status = .needsFirstBuild(revision: revision)
                }
            }

            return PreflightReport(
                hasCommandLineTools: hasCLT,
                freeDiskMB: freeMB,
                requiredDiskMB: requiredMB,
                buildStatus: status,
                hasBuildCache: hasCache,
                recommendedJobs: jobs,
                display: display
            )
        }
    }

    private static let editions: [String: (serial: String, region: String, fps: Int?)] = [
        "SLUS_214.26": ("SLUS-21426", "USA", 60),
        "SLES_541.66": ("SLES-54166", "Europe (EN)", nil),
        "SLES_541.67": ("SLES-54167", "Europe (FR/ES/IT)", 50),
        "SLES_541.68": ("SLES-54168", "Germany", nil)
    ]

    // Redump v1.01 sizes matching PCSX2's RedumpDatabase.yaml.
    private static let redumpV101Sizes: [String: Int64] = [
        "SLUS-21426": 3_730_374_656,
        "SLES-54166": 3_647_340_544,
        "SLES-54167": 4_530_536_448,
        "SLES-54168": 3_387_686_912
    ]

    // Verified retail v1.01 ELF XOR CRCs.
    private static let knownV101CRCs: [String: UInt32] = [
        "SLUS-21426": 0x5E843024,
        "SLES-54167": 0x247F025E
    ]

    enum DiscError: LocalizedError {
        case wrongDisc, unreadable, incomplete, invalidExecutable
        case wrongSize(actual: Int64, expected: Int64, serial: String)
        case corruptedImage

        var errorDescription: String? {
            switch self {
            case .wrongDisc:
                "Choose a Call of Duty 3 PlayStation 2 disc image (.iso)."
            case .unreadable:
                "Siliconium couldn’t read the disc image. Check the file and its permissions."
            case .incomplete:
                "The disc image is incomplete. Finish copying it and try again."
            case .invalidExecutable:
                "The PS2 boot executable is missing or damaged. Check your disc image."
            case .wrongSize(let actual, let expected, let serial):
                String(format: "The disc image size (%.1f MB) doesn’t match the complete %@ v1.01 image (%.1f MB). Finish copying or check your dump.",
                       Double(actual) / 1_048_576.0, serial, Double(expected) / 1_048_576.0)
            case .corruptedImage:
                "The disc image appears incomplete or contains unwritten empty regions. Finish copying your dump and try again."
            }
        }
    }

    private static func fileName(_ name: String) -> String {
        let upper = name.uppercased()
        return upper.hasSuffix(";1") ? String(upper.dropLast(2)) : upper
    }

    private static func bootFile(in config: Data) -> String? {
        let text = String(decoding: config.prefix { $0 != 0 }, as: UTF8.self).uppercased()
        var boot: String?
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2, pair[0].trimmingCharacters(in: .whitespaces) == "BOOT2" else { continue }
            let path = pair[1].trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 1)
            guard boot == nil, path.count == 2, path[0] == "CDROM0" || path[0] == "CDROM" else { return nil }
            boot = fileName(String(path[1].drop { $0 == "/" || $0 == "\\" }))
        }
        return boot
    }

    /// All callers bound the full record before decoding its little-endian fields.
    private static func u32(_ data: Data, _ offset: Int) -> Int {
        data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }

    private static func u16(_ data: Data, _ offset: Int) -> Int {
        data.withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
    }

    private static func preadExact(_ fd: Int32, offset: Int64, size: Int) throws -> Data {
        guard offset >= 0, size >= 0 else { throw DiscError.unreadable }
        if size == 0 { return Data() }
        var data = Data(count: size)
        var done = 0
        try data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { throw DiscError.unreadable }
            while done < size {
                let n = pread(fd, base.advanced(by: done), size - done, off_t(offset + Int64(done)))
                if n < 0 {
                    if errno == EINTR { continue }
                    throw DiscError.unreadable
                }
                if n == 0 { throw DiscError.incomplete }
                done += n
            }
        }
        return data
    }

    /// PCSX2 identifies revisions by XOR of complete little-endian 32-bit words.
    static func computeELFCRC(_ elf: Data) -> UInt32 {
        guard elf.count >= 4 else { return 0 }
        return elf.withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count - 3, by: 4).reduce(UInt32(0)) {
                $0 ^ UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $1, as: UInt32.self))
            }
        }
    }

    /// Read only the ISO 9660 volume, root directory, SYSTEM.CNF and ELF
    /// headers. A renamed disc must boot a matching, in-bounds MIPS image.
    static func inspect(_ url: URL) throws -> Disc {
        guard url.isFileURL, url.pathExtension.lowercased() == "iso",
              url.path.rangeOfCharacter(from: .newlines) == nil else { throw DiscError.wrongDisc }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DiscError.unreadable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw DiscError.wrongDisc }
        let block = 2048
        func read(_ offset: Int, _ size: Int) throws -> Data {
            guard Int64(offset) + Int64(size) <= Int64(info.st_size) else { throw DiscError.incomplete }
            return try preadExact(fd, offset: Int64(offset), size: size)
        }
        let pvd = try read(16 * block, block)
        guard pvd.starts(with: [1] + "CD001".utf8 + [1]), u16(pvd, 128) == block else { throw DiscError.wrongDisc }
        let volumeBytes = Int64(u32(pvd, 80)) * Int64(block)
        guard volumeBytes <= Int64(info.st_size) else { throw DiscError.incomplete }
        let rootOffset = u32(pvd, 158) * block, rootSize = u32(pvd, 166)
        guard (34...65536).contains(rootSize), Int64(rootOffset) + Int64(rootSize) <= volumeBytes else { throw DiscError.wrongDisc }
        let root = try read(rootOffset, rootSize)
        var files = [String: (offset: Int, length: Int)]()
        var i = 0
        while i < root.count {
            let size = Int(root[i])
            if size == 0 { i = (i / block + 1) * block; continue }
            guard size >= 34, i + size <= root.count else { throw DiscError.wrongDisc }
            let end = i + 33 + Int(root[i + 32])
            guard end <= i + size else { throw DiscError.wrongDisc }
            let name = fileName(String(decoding: root[(i + 33)..<end], as: UTF8.self))
            if name == "SYSTEM.CNF" || editions[name] != nil {
                let offset = u32(root, i + 2) * block, length = u32(root, i + 10)
                guard files[name] == nil, root[i + 25] & 0x82 == 0,
                      Int64(offset) + Int64(length) <= volumeBytes else { throw DiscError.wrongDisc }
                files[name] = (offset, length)
            }
            i += size
        }
        guard let cnf = files["SYSTEM.CNF"], (1...block).contains(cnf.length),
              let name = bootFile(in: try read(cnf.offset, cnf.length)),
              let edition = editions[name] else { throw DiscError.wrongDisc }
        guard let elf = files[name], elf.length >= 52 else { throw DiscError.invalidExecutable }
        let header = try read(elf.offset, 52)
        let entry = u32(header, 24), table = u32(header, 28), count = u16(header, 44)
        guard header.starts(with: [0x7f, 69, 76, 70, 1, 1, 1]),
              u16(header, 16) == 2, u16(header, 18) == 8, u32(header, 20) == 1,
              u16(header, 40) == 52, u16(header, 42) == 32, (1...128).contains(count),
              table >= 52, table + count * 32 <= elf.length, entry > 0, entry % 4 == 0
        else { throw DiscError.invalidExecutable }
        let programs = try read(elf.offset + table, count * 32)
        var executableEntry = false
        for pos in stride(from: 0, to: programs.count, by: 32) where u32(programs, pos) == 1 {
            let offset = u32(programs, pos + 4), address = u32(programs, pos + 8)
            let fileSize = u32(programs, pos + 16), memorySize = u32(programs, pos + 20)
            guard fileSize <= memorySize, offset + fileSize <= elf.length,
                  address + memorySize <= 1 << 32 else { throw DiscError.invalidExecutable }
            if u32(programs, pos + 24) & 1 != 0, address <= entry, entry + 4 <= address + fileSize {
                executableEntry = true
            }
        }
        guard executableEntry else { throw DiscError.invalidExecutable }
        return Disc(url: url, serial: edition.serial, region: edition.region, patchFPS: edition.fps,
                    elfOffset: elf.offset, elfLength: elf.length, entry: UInt32(entry))
    }

    /// Fast, safety-preserving disc verification (~15–30 ms instead of ~8 s full
    /// MD5). Checks ISO 9660 + ELF32 structure, exact Redump v1.01 size, full
    /// ELF XOR CRC, and 16 evenly spaced 64 KiB windows across the full image
    /// (catching truncated, unreadable, or sparse/unwritten zero-filled dumps).
    static func fastVerify(_ url: URL, extractELFTo: URL? = nil, requireRedumpSize: Bool = true) throws -> VerifiedDisc {
        let disc = try inspect(url)
        guard disc.elfLength <= 32 * 1024 * 1024 else { throw DiscError.invalidExecutable }
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw DiscError.unreadable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw DiscError.wrongDisc }
        let fileSize = Int64(info.st_size)

        let expectedSize = disc.expectedRedumpSize
        let matchesSize = expectedSize.map { $0 == fileSize } ?? false
        if requireRedumpSize, let expectedSize, !matchesSize {
            throw DiscError.wrongSize(actual: fileSize, expected: expectedSize, serial: disc.serial)
        }

        let elf = try preadExact(fd, offset: Int64(disc.elfOffset), size: disc.elfLength)
        let elfCRC = computeELFCRC(elf)
        let revision = String(format: "%@_%08X", disc.serial, elfCRC)
        let matchesCRC = disc.knownV101ELFCRC.map { $0 == elfCRC } ?? false

        if let outURL = extractELFTo {
            try elf.write(to: outURL, options: .withoutOverwriting)
        }

        var hasher = SHA256()
        hasher.update(data: Data("cod3-fast-v1|".utf8))
        hasher.update(data: Data(revision.utf8))
        var leSize = fileSize.littleEndian
        withUnsafeBytes(of: &leSize) { hasher.update(bufferPointer: $0) }
        hasher.update(data: elf)

        let windowSize = min(65_536, max(2048, Int(min(fileSize, Int64(Int.max)))))
        let sampleCount = fileSize >= Int64(16 * windowSize) ? 16 : max(1, Int(fileSize / Int64(windowSize)))
        var nonZeroWindows = 0
        for idx in 0..<sampleCount {
            let maxOffset = max(Int64(0), fileSize - Int64(windowSize))
            let offset: Int64 = sampleCount <= 1
                ? 0
                : (idx == sampleCount - 1 ? maxOffset : (maxOffset / Int64(sampleCount - 1)) * Int64(idx))
            let chunk = try preadExact(fd, offset: offset, size: windowSize)
            if chunk.contains(where: { $0 != 0 }) {
                nonZeroWindows += 1
            }
            hasher.update(data: chunk)
        }

        let minNonZero = sampleCount >= 16 ? 8 : 1
        if nonZeroWindows < minNonZero {
            throw DiscError.corruptedImage
        }

        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return VerifiedDisc(
            disc: disc,
            elfCRC: elfCRC,
            revision: revision,
            fileSize: fileSize,
            fastFingerprint: digest,
            matchesKnownV101Size: matchesSize,
            matchesKnownV101CRC: matchesCRC
        )
    }

    /// Compute the exact same SHA-256 patch/packaging digest as `native_patch_digest()`
    /// in `kit/cod3-native.sh` (ASCII/C byte-sorted patch filenames).
    static func nativePatchDigest(kitRoot: URL) -> String? {
        let scriptURL = kitRoot.appendingPathComponent("cod3-native.py")
        guard let scriptData = try? Data(contentsOf: scriptURL) else { return nil }
        var hasher = SHA256()
        hasher.update(data: Data((nativePackagingTag + "\n").utf8))
        hasher.update(data: scriptData)
        let patchesDir = kitRoot.appendingPathComponent("cod3-patches")
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: patchesDir,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) {
            let patches = entries
                .filter { $0.pathExtension == "patch" }
                .sorted { $0.lastPathComponent.utf8.lexicographicallyPrecedes($1.lastPathComponent.utf8) }
            for patch in patches {
                let values = try? patch.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isRegularFile == true, values?.isSymbolicLink != true,
                      let data = try? Data(contentsOf: patch) else { continue }
                hasher.update(data: data)
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Memory-aware parallel job count matching `native_build_jobs()` in `kit/cod3-native.sh`.
    static func recommendedBuildJobs() -> Int {
        func sysctlInt64(_ name: String) -> Int64? {
            var value: Int64 = 0
            var size = MemoryLayout<Int64>.size
            guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
            return value
        }
        let perfCores = Int(sysctlInt64("hw.perflevel0.physicalcpu") ?? 0)
        let totalCores = max(1, Int(sysctlInt64("hw.logicalcpu") ?? 4))
        let memGB = Int((sysctlInt64("hw.memsize") ?? (8 * 1024 * 1024 * 1024)) / (1024 * 1024 * 1024))
        let basePerf = perfCores > 0 ? perfCores : max(1, totalCores)
        if memGB >= 24 {
            return min(totalCores, max(basePerf, min(24, memGB / 2)))
        }
        if memGB >= 14 {
            return max(1, basePerf)
        }
        return max(1, min(basePerf, 4))
    }

    /// Free disk space in MiB on the volume holding `url` (walking up to the nearest existing ancestor).
    static func availableDiskSpaceMB(at url: URL) -> Int? {
        var probe = url
        let fm = FileManager.default
        while !fm.fileExists(atPath: probe.path) {
            let parent = probe.deletingLastPathComponent()
            if parent.path == probe.path { break }
            probe = parent
        }
        var statBuf = statvfs()
        guard statvfs(probe.path, &statBuf) == 0 else { return nil }
        let bytes = UInt64(statBuf.f_bavail) * UInt64(statBuf.f_frsize)
        return Int(min(bytes / (1024 * 1024), UInt64(Int.max)))
    }

    /// Zero-subprocess check for Apple Command Line Tools or Xcode C++ toolchain.
    static func hasAppleCommandLineTools() -> Bool {
        var candidates = [
            "/Library/Developer/CommandLineTools/usr/bin/clang++",
            "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++",
            "/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++"
        ]
        if let devDir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !devDir.isEmpty {
            candidates.insert("\(devDir)/usr/bin/clang++", at: 0)
            candidates.insert("\(devDir)/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++", at: 0)
        }
        return candidates.contains { access($0, X_OK) == 0 }
    }

    /// Open a relative directory chain under `base` without following symlinks on
    /// any component inside `base`, while allowing system symlinks above `base`
    /// (such as `/var` -> `/private/var` for temporary `SIL_HOME` paths).
    static func openSubdirectoryNoSymlinks(under base: URL, components: [String]) -> Int32 {
        var current = open(base.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard current >= 0 else { return -1 }
        for component in components {
            guard !component.isEmpty, component != ".", component != "..", !component.contains("/") else {
                close(current)
                return -1
            }
            let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            close(current)
            guard next >= 0 else { return -1 }
            current = next
        }
        return current
    }

    private static func resolveKnownRevision(cod3Root: URL, disc: Disc?) -> String? {
        if let verified = try? String(contentsOf: cod3Root.appendingPathComponent("disc-verified"), encoding: .utf8),
           let first = verified.split(whereSeparator: \.isWhitespace).first {
            let rev = String(first)
            if rev.range(of: #"^(SLUS-21426|SLES-5416[678])_[0-9A-F]{8}\z"#, options: .regularExpression) != nil {
                if let disc {
                    if rev.hasPrefix(disc.serial + "_") { return rev }
                } else {
                    return rev
                }
            }
        }
        if let disc, let crc = disc.knownV101ELFCRC {
            return String(format: "%@_%08X", disc.serial, crc)
        }
        return nil
    }
}
