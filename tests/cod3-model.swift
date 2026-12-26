import AppKit
import Foundation

@main
@MainActor
struct COD3ModelTests {
    static func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        preconditionFailure("Mock launcher timed out")
    }

    /// Minimal, synthetic ISO 9660 directory and one ELF32/MIPS load segment.
    static func iso(_ name: String, config: String? = nil, version: String = ";1") -> Data {
        var bytes = Data(count: 20 * 2048)
        let pvd = 16 * 2048, root = 17 * 2048, boot = 18 * 2048, elf = 19 * 2048
        func put(_ offset: Int, _ data: Data) { bytes[offset..<(offset + data.count)] = data }
        func file(_ pos: Int, _ file: String, _ sector: UInt8, _ size: UInt16) {
            let filename = Data((file + version).utf8)
            bytes[pos] = 46
            bytes[pos + 2] = sector
            bytes[pos + 10] = UInt8(truncatingIfNeeded: size)
            bytes[pos + 11] = UInt8(size >> 8)
            bytes[pos + 32] = UInt8(filename.count)
            put(pos + 33, filename)
        }
        put(pvd, Data([1] + "CD001".utf8 + [1]))
        bytes[pvd + 80] = 20
        bytes[pvd + 129] = 8
        bytes[pvd + 158] = 17
        bytes[pvd + 166] = 92
        let command = Data((config ?? "BOOT2 = cdrom0:\\\(name);1").utf8)
        file(root, "SYSTEM.CNF", 18, UInt16(command.count))
        file(root + 46, name, 19, 256)
        put(boot, command)
        put(elf, Data([0x7f, 69, 76, 70, 1, 1, 1]))
        put(elf + 16, Data([2, 0, 8, 0, 1, 0, 0, 0, 8, 0, 16, 0, 52]))
        put(elf + 40, Data([52, 0, 32, 0, 1]))
        put(elf + 52, Data([1, 0, 0, 0, 128, 0, 0, 0, 0, 0, 16]))
        put(elf + 68, Data([64, 0, 0, 0, 64, 0, 0, 0, 5]))
        return bytes
    }

    static func main() async throws {
        precondition(Paths.isCustomHome && Paths.home.lastPathComponent == "model test" &&
                     Paths.kit.lastPathComponent == "kit" &&
                     Paths.kit.path.hasPrefix(Paths.home.deletingLastPathComponent().path + "/"))
        let fm = FileManager.default
        let gameRoot = Paths.home.appendingPathComponent("cod3")
        try fm.createDirectory(at: gameRoot, withIntermediateDirectories: true)
        let verified = gameRoot.appendingPathComponent("disc-verified")
        let native = "Call of Duty 3.app/Contents/MacOS/COD3"
        let pcsx2 = "PCSX2.app/Contents/MacOS/PCSX2"
        func fixture(_ path: URL) throws -> URL {
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: path)
            return path
        }
        let privateRunner = try fixture(gameRoot.appendingPathComponent(pcsx2))
        let standalone = try fixture(Paths.home.appendingPathComponent(pcsx2))
        precondition(COD3Files.isPrivateRuntime(privateRunner))
        precondition(!COD3Files.isPrivateRuntime(standalone))
        try fm.removeItem(at: privateRunner)
        try fm.createSymbolicLink(at: privateRunner, withDestinationURL: standalone)
        precondition(!COD3Files.isPrivateRuntime(privateRunner))
        for revision in ["SLUS-21426_5E843024", "SLES-54167_247F025E", "SLES-54168_00000000"] {
            let game = try fixture(gameRoot.appendingPathComponent("native/\(revision)/\(native)"))
            let other = try fixture(Paths.home.appendingPathComponent("native/\(revision)/\(native)"))
            precondition(!COD3Files.isPrivateRuntime(game))
            try Data("\(revision) test-identity\n".utf8).write(to: verified)
            precondition(COD3Files.isPrivateRuntime(game))
            precondition(!COD3Files.isPrivateRuntime(other))
        }
        try Data("SLUS-99999_00000000 test\n".utf8).write(to: verified)
        let unknown = try fixture(gameRoot.appendingPathComponent("native/SLUS-99999_00000000/\(native)"))
        precondition(!COD3Files.isPrivateRuntime(unknown))

        // Verify structured progress parser, display capabilities, symlink-safe open,
        // fastVerify, and PreflightReport parity with bash native_patch_digest.
        let parsedProg = COD3Files.PipelineProgress.parse(
            "COD3_PROGRESS|compile|55|60|120|18|75|Compiling native Metal binary (60/120 · 50%)"
        )
        precondition(parsedProg?.stage == .compile && parsedProg?.overallPercent == 55 &&
                     parsedProg?.stageCurrent == 60 && parsedProg?.stageTotal == 120 &&
                     parsedProg?.formattedElapsed == "18s" && parsedProg?.formattedETA == "~1m 15s left" &&
                     parsedProg?.hasStepCounts == true)
        precondition(COD3Files.PipelineProgress.parse("==> legacy line") == nil)
        precondition(COD3Files.PipelineProgress.parse("COD3_PROGRESS|bogus|50|0|0|0|0|hi") == nil)
        precondition(COD3Files.PipelineProgress.parse("COD3_PROGRESS|verify|10|0|0|-1|-1|   ") == nil)
        precondition(COD3Files.DisplayCapabilities.formatFrameRateTarget("adaptive", displayHz: 160) == "Adaptive (160 Hz)")
        precondition(COD3Files.DisplayCapabilities.formatFrameRateTarget("adaptive", displayHz: nil) == "Adaptive (60 Hz fallback)")
        precondition(COD3Files.DisplayCapabilities.formatFrameRateTarget("160", displayHz: 160) == "160 FPS (Display native)")
        precondition(COD3Files.DisplayCapabilities.formatFrameRateTarget("120", displayHz: 160) == "120 FPS")
        precondition(COD3Files.DisplayCapabilities.formatFrameRateTarget("0", displayHz: 160) == "Uncapped")
        let ultraCaps = COD3Files.DisplayCapabilities(refreshHz: 160, width: 3440, height: 1440)
        precondition(ultraCaps.isUltrawide && ultraCaps.recommendedDisplayMode == "ultrawide" && ultraCaps.supportsHighRefresh)
        let stdCaps = COD3Files.DisplayCapabilities(refreshHz: 60, width: 1920, height: 1080)
        precondition(!stdCaps.isUltrawide && stdCaps.recommendedDisplayMode == "wide" && !stdCaps.supportsHighRefresh)
        precondition(COD3Files.recommendedBuildJobs() >= 1)
        precondition(COD3Files.nativeResolutionScales == [1, 2, 3, 4, 6])
        precondition(COD3Files.formatNativeScale(6) == "6× (4K · 2160p)")
        precondition(COD3Files.bundledNativeEngine(kitRoot: Paths.kit) == nil)
        // Verify bundled SiliconiumCOD3 helper detection, symlink refusal, and .bundledReady preflight.
        let fakeBundle = Paths.home.appendingPathComponent("FakeSiliconium.app")
        let fakeBundleKit = fakeBundle.appendingPathComponent("Contents/Resources/kit")
        let fakeHelper = fakeBundle.appendingPathComponent("Contents/Helpers/SiliconiumCOD3")
        try fm.createDirectory(at: fakeBundleKit, withIntermediateDirectories: true)
        try fm.createDirectory(at: fakeHelper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: fakeHelper, withDestinationURL: unknown)
        precondition(COD3Files.bundledNativeEngine(kitRoot: fakeBundleKit) == nil)
        try fm.removeItem(at: fakeHelper)
        try Data("#!/bin/sh\n".utf8).write(to: fakeHelper)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHelper.path)
        precondition(COD3Files.bundledNativeEngine(kitRoot: fakeBundleKit)?.path == fakeHelper.path)
        let bundledPreflight = COD3Files.PreflightReport.inspectBuildReadiness(
            cod3Root: gameRoot, kitRoot: fakeBundleKit, disc: nil
        )
        precondition(bundledPreflight.buildStatus == .bundledReady &&
                     bundledPreflight.isBundledEngine &&
                     bundledPreflight.buildStatus.isReadyForInstantLaunch &&
                     !bundledPreflight.buildStatus.requiresCommandLineTools &&
                     bundledPreflight.requiredDiskMB == 0)
        // PAL discs and allowBundledEngine=false (e.g. Start at Saint-Lô) must not report .bundledReady.
        let fakePALDisc = COD3Files.Disc(
            url: URL(fileURLWithPath: "/tmp/pal.iso"), serial: "SLES-54167", region: "Europe (FR/ES/IT)",
            patchFPS: 50, elfOffset: 0, elfLength: 256, entry: 0x100008
        )
        let palPreflight = COD3Files.PreflightReport.inspectBuildReadiness(
            cod3Root: gameRoot, kitRoot: fakeBundleKit, disc: fakePALDisc, allowBundledEngine: true
        )
        precondition(palPreflight.buildStatus != .bundledReady && !palPreflight.isBundledEngine)
        let saintLoPreflight = COD3Files.PreflightReport.inspectBuildReadiness(
            cod3Root: gameRoot, kitRoot: fakeBundleKit, disc: nil, allowBundledEngine: false
        )
        precondition(saintLoPreflight.buildStatus != .bundledReady && !saintLoPreflight.isBundledEngine)
        try fm.removeItem(at: fakeBundle)
        let expectedDigest = ProcessInfo.processInfo.environment["SIL_EXPECTED_COD3_PATCH_DIGEST"] ?? ""
        precondition(expectedDigest.count == 64 && COD3Files.nativePatchDigest(kitRoot: Paths.kit) == expectedDigest)
        // Verify openSubdirectoryNoSymlinks allows system symlinks above base (/var -> /private/var)
        // while rejecting relative symlinks and path traversal inside base.
        let safeChain = Paths.home.appendingPathComponent("cod3/safe-a/safe-b")
        try fm.createDirectory(at: safeChain, withIntermediateDirectories: true)
        let okFD = COD3Files.openSubdirectoryNoSymlinks(under: Paths.home, components: ["cod3", "safe-a", "safe-b"])
        precondition(okFD >= 0)
        close(okFD)
        precondition(COD3Files.openSubdirectoryNoSymlinks(under: Paths.home, components: ["cod3", "..", "cod3"]) < 0)
        let linkInside = Paths.home.appendingPathComponent("cod3/link-a")
        try fm.createSymbolicLink(at: linkInside, withDestinationURL: safeChain)
        precondition(COD3Files.openSubdirectoryNoSymlinks(under: Paths.home, components: ["cod3", "link-a"]) < 0)
        try fm.removeItem(at: linkInside)
        try fm.removeItem(at: Paths.home.appendingPathComponent("cod3/safe-a"))
        print("PASS private runtime paths, revision checks, progress parser and display helpers")
        let title = OwnGameTitle.catalog.first { $0.id == "cod3" }!
        let disc = COD3Files.downloads.appendingPathComponent(title.mode.exe)
        let bios = COD3Files.downloads.appendingPathComponent("Test & copy.ROM0")
        let bad = COD3Files.downloads.appendingPathComponent("Bad.bin")
        try fm.createDirectory(at: COD3Files.downloads, withIntermediateDirectories: true)
        var rom = Data(count: 4 * 1024 * 1024)
        rom[64..<69] = Data("RESET".utf8)
        rom[80..<86] = Data("ROMDIR".utf8)
        try rom.write(to: bad)
        precondition(!COD3Files.isBIOS(bad))
        rom[96..<102] = Data("ROMVER".utf8)
        try rom.write(to: bios)
        precondition(COD3Files.isBIOS(bios))
        let renamed = COD3Files.downloads.appendingPathComponent("Renamed.ISO")
        let alternate = COD3Files.downloads.appendingPathComponent("Another copy.iso")
        let samples: [(String, String, Int?)] = [
            ("SLUS_214.26", "SLUS-21426", 60), ("SLES_541.66", "SLES-54166", nil),
            ("SLES_541.67", "SLES-54167", 50), ("SLES_541.68", "SLES-54168", nil)
        ]
        for (name, serial, patch) in samples {
            let config = "VER = 1.01\r\nboot2\t=cdrom0:/\(name.lowercased())\r\nVMODE = PAL"
            try iso(name, config: config, version: "").write(to: renamed)
            let parsed = try COD3Files.inspect(renamed)
            precondition(parsed.serial == serial && parsed.patchFPS == patch && parsed.supportsFPSPatch == (patch != nil))
            precondition(parsed.elfOffset == 19 * 2048 && parsed.elfLength == 256 && parsed.entry == 0x100008)
            precondition(parsed.isPAL == serial.hasPrefix("SLES"))
        }
        let image = iso("SLUS_214.26")
        for invalid in [image.dropLast(), iso("SLES_541.69"), iso("SLES_541.66", config: "BOOT2=cdrom0:\\SLUS_214.26;1"),
                        iso("SLUS_214.26", config: "BOOT2=cdrom0:\\SLUS_214.26;1.exe")] {
            try invalid.write(to: renamed)
            precondition((try? COD3Files.inspect(renamed)) == nil)
        }
        let root = 17 * 2048, elf = 19 * 2048
        for (offset, byte) in [(root + 32, 255), (root + 48, 20), (elf + 4, 2), (elf + 5, 2),
                               (elf + 18, 62), (elf + 25, 1), (elf + 44, 255), (elf + 76, 4)] {
            var wrong = image
            wrong[offset] = UInt8(byte)
            try wrong.write(to: renamed)
            precondition((try? COD3Files.inspect(renamed)) == nil)
        }
        try iso("SLES_541.66").write(to: renamed)
        var settings = try Settings.load()
        precondition(!StatusSnapshot.computeFull(settings: settings).cod3Ready)
        let single = StatusSnapshot.computeFull(settings: settings, discoverCOD3: true)
        precondition(single.cod3Disc?.serial == "SLES-54166" && !single.cod3Ambiguous)
        try iso("SLES_541.67").write(to: alternate)
        let multiple = StatusSnapshot.computeFull(settings: settings, discoverCOD3: true)
        precondition(!multiple.cod3Ready && multiple.cod3Ambiguous)
        try image.write(to: disc)
        let fastVerified = try COD3Files.fastVerify(disc, requireRedumpSize: false)
        precondition(fastVerified.disc.serial == "SLUS-21426" && !fastVerified.fastFingerprint.isEmpty &&
                     !fastVerified.matchesKnownV101Size && !fastVerified.matchesKnownV101CRC)
        // Unpinned PAL serials (SLES-54166) must report matchesKnownV101CRC == false so cod3.sh runs full MD5.
        let palVerified = try COD3Files.fastVerify(renamed, requireRedumpSize: false)
        precondition(palVerified.disc.serial == "SLES-54166" && !palVerified.matchesKnownV101CRC)
        do {
            _ = try COD3Files.fastVerify(disc, requireRedumpSize: true)
            preconditionFailure("Synthetic 40 KB ISO must fail strict Redump size verification")
        } catch COD3Files.DiscError.wrongSize(_, let expected, let serial) {
            precondition(serial == "SLUS-21426" && expected == 3_730_374_656)
        }
        // Check PreflightReport transitions & disk-space threshold parity (build.ninja -> 600 MB vs cold -> 2500 MB).
        let preflightRoot = Paths.home.appendingPathComponent("cod3-preflight-test")
        try fm.createDirectory(at: preflightRoot, withIntermediateDirectories: true)
        let parsedUS = try COD3Files.inspect(disc)
        let preCold = COD3Files.PreflightReport.inspectBuildReadiness(cod3Root: preflightRoot, kitRoot: Paths.kit, disc: parsedUS)
        if COD3Files.hasAppleCommandLineTools() {
            precondition(preCold.buildStatus == .needsFirstBuild(revision: "SLUS-21426_5E843024") &&
                         !preCold.buildStatus.isReadyForInstantLaunch &&
                         preCold.requiredDiskMB == COD3Files.coldBuildRequiredDiskMB)
            // Tool cache alone (without build.ninja) must still require cold build space (2500 MB), matching cod3-native.sh.
            let toolNinja = preflightRoot.appendingPathComponent("build-cache/tools/ninja-1.13.2/ninja")
            try fm.createDirectory(at: toolNinja.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: toolNinja)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: toolNinja.path)
            let preToolOnly = COD3Files.PreflightReport.inspectBuildReadiness(cod3Root: preflightRoot, kitRoot: Paths.kit, disc: parsedUS)
            precondition(preToolOnly.hasBuildCache && preToolOnly.requiredDiskMB == COD3Files.coldBuildRequiredDiskMB)
            // Once build.ninja exists for this revision, requiredDiskMB drops to 600 MB, matching cod3-native.sh.
            let revBuildNinja = preflightRoot.appendingPathComponent("build-cache/work/SLUS-21426_5E843024/build/build.ninja")
            try fm.createDirectory(at: revBuildNinja.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("# ninja\n".utf8).write(to: revBuildNinja)
            let preIncremental = COD3Files.PreflightReport.inspectBuildReadiness(cod3Root: preflightRoot, kitRoot: Paths.kit, disc: parsedUS)
            precondition(preIncremental.requiredDiskMB == COD3Files.incrementalBuildRequiredDiskMB)
            let revDir = preflightRoot.appendingPathComponent("native/SLUS-21426_5E843024")
            let binURL = revDir.appendingPathComponent("Call of Duty 3.app/Contents/MacOS/COD3")
            try fm.createDirectory(at: binURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("mock-binary".utf8).write(to: binURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)
            try Data("\(COD3Files.nativeSourceCommit) stale-digest deadbeef\n".utf8)
                .write(to: revDir.appendingPathComponent("build-receipt"))
            let preUpdate = COD3Files.PreflightReport.inspectBuildReadiness(cod3Root: preflightRoot, kitRoot: Paths.kit, disc: parsedUS)
            precondition(preUpdate.buildStatus == .needsUpdate(revision: "SLUS-21426_5E843024") &&
                         preUpdate.requiredDiskMB == COD3Files.incrementalBuildRequiredDiskMB)
            let currentDigest = COD3Files.nativePatchDigest(kitRoot: Paths.kit)!
            try Data("\(COD3Files.nativeSourceCommit) \(currentDigest) deadbeef\n".utf8)
                .write(to: revDir.appendingPathComponent("build-receipt"))
            let preReady = COD3Files.PreflightReport.inspectBuildReadiness(cod3Root: preflightRoot, kitRoot: Paths.kit, disc: parsedUS)
            precondition(preReady.buildStatus.isReadyForInstantLaunch && preReady.requiredDiskMB == 0)
        }
        let auto = StatusSnapshot.computeFull(settings: settings, discoverCOD3: true)
        precondition(auto.cod3Disc?.serial == "SLUS-21426" && auto.cod3BIOS == nil)
        settings["COD3_BIOS"] = bad.path
        precondition(StatusSnapshot.computeFull(settings: settings, discoverCOD3: true).cod3BIOS == nil)
        settings["COD3_BIOS"] = bios.path
        precondition(StatusSnapshot.computeFull(settings: settings, discoverCOD3: true).cod3BIOS?.path == bios.path)
        settings[title.folderKey] = disc.path + ".missing"
        precondition(!StatusSnapshot.computeFull(settings: settings, discoverCOD3: true).cod3Ready)
        let target = LaunchTarget(source: .own, gameId: "cod3", modeId: "sp")
        precondition(LaunchCommandParser.parse(url: target.url) == .play(target))
        precondition(LaunchCommandParser.parseCLI(["test", "--play", "own/cod3/sp"]) == .play(target))
        print("PASS PS2 discovery, manual selections and launch links")

        // AppState observes other games system-wide. This disposable model
        // only launches the sibling mock script. Never reattach to a session.
        precondition(!fm.fileExists(atPath: gameRoot.appendingPathComponent("session.pid").path))
        NSApplication.shared.setActivationPolicy(.prohibited)
        let state = AppState.shared
        state.running = nil
        state.didContinueWithoutBluetoothAccess = true
        precondition(!state.engineInstalled && state.cod3Native && state.cod3Scale == 1 && !state.cod3PatchFPS)
        let args = Paths.home.appendingPathComponent("arguments")
        let buildPID = Paths.home.appendingPathComponent("build-pid")
        func verifyAndStop(_ expected: [String], building: Bool = false, quit: Bool = false) async throws {
            try await waitFor { fm.fileExists(atPath: args.path) }
            let received = try String(contentsOf: args, encoding: .utf8)
            precondition(received == expected.joined(separator: "\n") + "\n")
            let pidText = try String(contentsOf: Paths.home.appendingPathComponent("launcher-pid"), encoding: .utf8)
            let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines))!
            precondition(pid > 1 && getpgid(pid) == pid && pid != getpgrp())
            var executable = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            precondition(proc_pidpath(pid, &executable, UInt32(executable.count)) > 0 &&
                         ["/bin/sleep", "/bin/bash"].contains(String(cString: executable)))
            var worker: Int32?
            if building {
                try await waitFor { state.cod3Progress?.stage == .compile && state.progress != nil }
                precondition(state.cod3Progress?.overallPercent == 55 && state.cod3Progress?.stageCurrent == 60 &&
                             state.cod3Progress?.stageTotal == 120)
                // Let the window watcher poll during the simulated build.
                try await Task.sleep(for: .milliseconds(450))
                precondition(state.cod3Progress?.stage == .compile && state.progress == "Building the native game…")
                let text = try String(contentsOf: buildPID, encoding: .utf8)
                let child = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines))!
                precondition(child != pid && getpgid(child) == pid)
                worker = child
            } else if quit {
                // The same PID now belongs to the player, not the setup script.
                try await waitFor {
                    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
                    return proc_pidpath(pid, &path, UInt32(path.count)) > 0 && String(cString: path) == "/bin/sleep"
                }
            }
            precondition(state.running == .ownFiles && state.isReady(.ownFiles))
            let started = ContinuousClock.now
            if quit {
                state.terminateActiveDownloadsOnQuit()
                if !building {
                    try await Task.sleep(for: .milliseconds(150))
                    precondition(state.running == .ownFiles && kill(pid, 0) == 0)
                    state.stop()
                }
            } else {
                state.stop()
            }
            try await waitFor { state.running == nil && state.progress == nil && state.cod3Progress == nil }
            if let worker {
                try await waitFor { kill(worker, 0) == -1 && errno == ESRCH }
                try fm.removeItem(at: buildPID)
                print("PASS private build \(quit ? "Quit" : "Stop") within \(started.duration(to: .now))")
            }
            precondition(started.duration(to: .now) < .seconds(3))
            precondition(state.error == nil && !fm.fileExists(atPath: Paths.home.appendingPathComponent("wine").path))
            try fm.removeItem(at: args)
        }
        state.handleIncomingURL(target.url)
        try await verifyAndStop([disc.path, "", "1", "0", "0", "0", "0", "balanced", "wide", "0", "native", "0", "0", "0", "1", "0.08", "0", "adaptive", "1", "tbdr", "0", "0", "1"], quit: true)
        precondition(state.cod3CanStartAtSaintLo && !state.cod3StartAtSaintLo && state.cod3DirectMouse && !state.cod3UnlockFPS && state.cod3Fullscreen)
        precondition(state.cod3Renderer == .tiled && state.cod3Quality == .performance)
        state.settings["COD3_RENDERER"] = "unknown"
        state.settings["COD3_FRAME_RATE"] = "bogus"
        precondition(state.cod3Renderer == .tiled && state.cod3FrameRateTarget == "adaptive")
        state.settings["COD3_RENDERER"] = nil
        state.settings["COD3_HARDWARE_DRAW"] = "1"
        precondition(state.cod3Renderer == .classic && state.cod3HardwareDrawing)
        state.settings["COD3_HARDWARE_DRAW"] = nil
        state.cod3StartAtSaintLo = true
        precondition(state.cod3StartAtSaintLo && !state.cod3Resume)
        state.playOwn(title)
        try await verifyAndStop([disc.path, "", "1", "0", "0", "0", "0", "balanced", "wide", "0", "native", "0", "1", "0", "1", "0.08", "0", "adaptive", "1", "tbdr", "0", "0", "1"])
        // Decoupled Unlock FPS stays compatible with Start at Saint-Lô and supersedes legacy 60 FPS patch.
        state.cod3PatchFPS = true
        state.cod3UnlockFPS = true
        state.cod3FrameRateTarget = "160"
        state.cod3Fullscreen = false
        precondition(state.cod3CanStartAtSaintLo && state.cod3StartAtSaintLo && !state.cod3Fullscreen)
        state.playOwn(title)
        try await verifyAndStop([disc.path, "", "1", "0", "0", "0", "0", "balanced", "wide", "0", "native", "0", "1", "0", "1", "0.08", "1", "160", "1", "tbdr", "0", "0", "0"])
        state.cod3Fullscreen = true
        state.cod3Display = "original"
        precondition(!state.cod3StartAtSaintLo)
        state.cod3Display = "21:9"
        state.cod3FrameRateTarget = "165"
        state.cod3ShowFPS = true
        state.settings["COD3_AF"] = "32"
        precondition(state.cod3AnisotropicFiltering == .off)
        state.settings["COD3_AF"] = "1"
        precondition(state.cod3AnisotropicFiltering == .x8)
        state.cod3Quality = .balanced
        precondition(state.cod3Scale == 2 && state.cod3AnisotropicFiltering == .x8 && !state.cod3Sharpen)
        state.cod3Quality = .quality
        precondition(state.cod3Scale == 3 && state.cod3AnisotropicFiltering == .x8 && state.cod3Sharpen)
        precondition(state.cod3Quality == .quality)
        // Unbundled / Start at Saint-Lô sessions clamp native scale to 1×–4× and ignore 4K (6×).
        precondition(!state.cod3UsesBundledEngine && !state.cod3UsesBundledSession &&
                     state.cod3NativeResolutionScales == [1, 2, 3, 4])
        state.cod3Quality = .ultra4K
        precondition(state.cod3Scale == 3 && state.cod3Quality == .quality)
        state.settings["COD3_NATIVE_SCALE"] = "6"
        precondition(state.cod3Scale == 4 && state.cod3Quality == nil)
        state.cod3Quality = .quality
        state.playOwn(title)
        try await verifyAndStop([disc.path, "", "3", "0", "1", "1", "0", "balanced", "21:9", "0", "native", "0", "1", "0", "1", "0.08", "1", "165", "1", "tbdr", "8", "0", "1"])
        state.cod3AnisotropicFiltering = .x16
        precondition(state.settings["COD3_AF"] == "16" && state.cod3Quality == nil)
        state.cod3MetalFX = true
        state.cod3FrameGeneration = true
        precondition(state.cod3Quality == nil && !state.cod3FrameGeneration && state.cod3StartAtSaintLo)
        state.playOwn(title)
        try await verifyAndStop([disc.path, "", "3", "0", "1", "1", "0", "balanced", "21:9", "0", "native", "0", "1", "0", "1", "0.08", "1", "165", "1", "tbdr", "16", "1", "1"])
        state.cod3Renderer = .compute
        state.cod3Display = "32:9"
        precondition(state.cod3AnisotropicFiltering == .off && state.cod3StartAtSaintLo)
        state.playOwn(title)
        try await verifyAndStop([disc.path, "", "3", "0", "1", "1", "0", "balanced", "32:9", "0", "native", "0", "1", "0", "1", "0.08", "1", "165", "1", "compute", "0", "1", "1"])
        state.cod3Renderer = .tiled
        precondition(state.cod3AnisotropicFiltering == .x16)
        state.cod3Quality = .performance
        precondition(state.cod3AnisotropicFiltering == .off && !state.cod3MetalFX && !state.cod3Sharpen)
        state.cod3Display = "wide"
        state.cod3FrameRateTarget = "160"
        state.cod3UnlockFPS = false
        precondition(!state.cod3StartAtSaintLo)
        state.cod3PatchFPS = false
        print("PASS MetalGS presets, renderer isolation, telemetry, adaptive and fixed rates, ultrawide practice")
        // Reset must preserve both profiles' memory cards and practice F5 saves.
        let ckptDir = state.cod3SaintLoCheckpointDirectory
        let campaignCard = gameRoot.appendingPathComponent("native/SLUS-21426_5E843024/campaign.ps2")
        try Data("campaign".utf8).write(to: campaignCard)
        try fm.createDirectory(at: ckptDir, withIntermediateDirectories: true)
        try Data("practice".utf8).write(to: ckptDir.appendingPathComponent("training.state"))
        try Data("stamp".utf8).write(to: ckptDir.appendingPathComponent("training.sha256"))
        let practiceSave = try fixture(ckptDir.appendingPathComponent("sessions/quick_0.state"))
        let practiceCard = try fixture(ckptDir.appendingPathComponent("campaign.ps2"))
        precondition(state.cod3HasSaintLoCheckpoint)
        state.resetCOD3SaintLoCheckpoint()
        precondition(!state.cod3HasSaintLoCheckpoint && fm.fileExists(atPath: campaignCard.path))
        precondition(fm.fileExists(atPath: practiceSave.path) && fm.fileExists(atPath: practiceCard.path))
        let checkpoints = gameRoot.appendingPathComponent("checkpoints")
        let redirected = gameRoot.appendingPathComponent("redirected")
        try fm.moveItem(at: checkpoints, to: redirected)
        try fm.createSymbolicLink(at: checkpoints, withDestinationURL: redirected)
        let foreign = try fixture(redirected.appendingPathComponent("native/SLUS-21426_5E843024/training.state"))
        precondition(!state.cod3HasSaintLoCheckpoint)
        state.resetCOD3SaintLoCheckpoint()
        precondition(fm.fileExists(atPath: foreign.path))
        try fm.removeItem(at: checkpoints)
        try fm.moveItem(at: redirected, to: checkpoints)
        state.cod3StartAtSaintLo = false
        state.settings["COD3_BIOS"] = bios.path
        state.cod3Native = false
        precondition(state.cod3Scale == 3 && state.cod3PatchFPS && !state.cod3CanStartAtSaintLo && !state.cod3UnlockFPS && !state.cod3DirectMouse)
        state.cod3Scale = 6
        state.cod3Native = true
        precondition(state.cod3Scale == 1 && !state.cod3PatchFPS)
        state.cod3HardwareDrawing = true
        precondition(!state.cod3CanStartAtSaintLo)
        state.cod3Scale = 2
        state.cod3PatchFPS = true
        state.cod3ShowFPS = true
        state.cod3Sharpen = true
        state.cod3Resume = true
        state.cod3MouseSensitivity = 0.56
        precondition(state.cod3Mouse == "0.56")
        state.cod3Mouse = "precision"
        precondition(abs(state.cod3MouseSensitivity - 0.28) < 0.001)
        state.cod3MouseInvertY = true
        state.cod3DirectMouse = false
        state.cod3Rumble = false
        state.cod3StickDeadzone = 0.14
        state.cod3Display = "ultrawide"
        state.cod3FrameGeneration = true
        state.cod3Renderer = .tiled
        state.cod3AnisotropicFiltering = .x16
        state.cod3MetalFX = true
        precondition(!state.cod3FrameGeneration && !state.cod3HardwareDrawing)
        state.cod3Renderer = .classic
        precondition(state.cod3FrameGeneration && state.cod3HardwareDrawing && state.cod3AnisotropicFiltering == .off && !state.cod3MetalFX)
        // A stale Wine installation must not trigger an engine update.
        try fm.createDirectory(at: Paths.engine, withIntermediateDirectories: true)
        try Data("kit=0".utf8).write(to: Paths.engine.appendingPathComponent("siliconium.version"))
        state.handleIncomingURL(URL(string: "siliconium://play/cod3")!)
        let build = [disc.path, "", "2", "1", "1", "1", "1", "precision", "ultrawide", "1", "native", "1", "0", "1", "0", "0.14", "0", "160", "0", "0", "0", "0", "1"]
        try await verifyAndStop(build, building: true)
        state.playOwn(title)
        try await verifyAndStop(build, building: true, quit: true)
        state.cod3Native = false
        precondition(state.cod3Scale == 6 && state.cod3Display == "wide")
        state.playOwn(title)
        try await verifyAndStop([disc.path, bios.path, "6", "1", "1", "1", "1", "precision", "wide", "1", "pcsx2", "0", "0", "0", "1", "0.14", "0", "adaptive", "0", "0", "0", "0", "1"])
        state.cod3Native = true
        precondition(state.cod3Scale == 2 && state.cod3Display == "ultrawide")
        state.cod3Renderer = .tiled
        state.cod3Display = "32:9"
        precondition(state.cod3AnisotropicFiltering == .x16 && state.cod3MetalFX && !state.cod3HardwareDrawing)
        state.cod3Scale = 4
        for (selection, patch) in [(renamed, "0"), (alternate, "1")] {
            state.settings[title.folderKey] = selection.path
            state.enqueueExternalCommand(.play(target), coldLaunch: false)
            state.processPendingExternalCommand()
            try await verifyAndStop([selection.path, "", "4", patch, "1", "1", "1", "precision", "original", "1", "native", "1", "0", "1", "0", "0.14", "0", "160", "0", "0", "0", "0", "1"])
        }
        state.cod3Display = "fill"
        state.cod3Native = false
        state.cod3Fullscreen = false
        state.playOwn(title)
        try await verifyAndStop([alternate.path, bios.path, "6", "0", "1", "1", "1", "precision", "fill", "1", "pcsx2", "0", "0", "0", "1", "0.14", "0", "adaptive", "0", "0", "0", "0", "0"])
        // Restore Defaults resets COD3 preferences to Native ARM64 defaults while keeping ISO, BIOS and saves.
        state.resetCOD3Defaults()
        precondition(["COD3_RENDERER", "COD3_AF", "COD3_METALFX", "COD3_METAL_SHARPEN", "COD3_FULLSCREEN"].allSatisfy { state.settings[$0] == nil })
        precondition(state.cod3Native && state.cod3Scale == 1 && state.cod3Mouse == "balanced" &&
                     state.cod3Fullscreen &&
                     !state.cod3MouseInvertY && state.cod3Rumble && abs(state.cod3StickDeadzone - 0.08) < 0.001 &&
                     !state.cod3UnlockFPS && state.cod3FrameRateTarget == "adaptive" &&
                     !state.cod3FrameGeneration && state.settings["COD3_BIOS"] == bios.path &&
                     state.settings[title.folderKey] == alternate.path)
        // Bundled SiliconiumCOD3 helper activates 2× default + 4K (6×) only for US non-Saint-Lô sessions.
        let bundledHelper = Paths.kit
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Helpers/SiliconiumCOD3")
        try fm.createDirectory(at: bundledHelper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n".utf8).write(to: bundledHelper)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundledHelper.path)
        precondition(state.cod3UsesBundledEngine)
        // Current selection is PAL (alternate = SLES-54167): must stay unbundled & clamped to 1×–4×.
        state.refreshStatusSnapshot()
        try await waitFor { state.snapshot.cod3Disc?.serial == "SLES-54167" }
        precondition(state.snapshot.cod3Disc?.isPAL == true && !state.cod3UsesBundledSession &&
                     state.cod3NativeResolutionScales == [1, 2, 3, 4] && state.cod3Scale == 1)
        state.cod3Quality = .ultra4K
        precondition(state.cod3Scale == 1 && state.cod3Quality != .ultra4K)
        state.settings["COD3_NATIVE_SCALE"] = "6"
        precondition(state.cod3Scale == 4)
        state.settings["COD3_NATIVE_SCALE"] = nil
        // Switch to US NTSC disc: bundled session activates with default 2× and 6× (4K · 2160p).
        state.settings[title.folderKey] = disc.path
        state.refreshStatusSnapshot()
        try await waitFor { state.snapshot.cod3Disc?.serial == "SLUS-21426" }
        precondition(state.snapshot.cod3Disc?.isPAL == false && state.cod3UsesBundledSession &&
                     state.cod3NativeResolutionScales == [1, 2, 3, 4, 6] && state.cod3Scale == 2)
        state.cod3Quality = .ultra4K
        precondition(state.cod3Scale == 6 && state.cod3AnisotropicFiltering == .x8 &&
                     !state.cod3Sharpen && state.cod3Quality == .ultra4K)
        state.playOwn(title)
        try await verifyAndStop([disc.path, "", "6", "0", "0", "0", "0", "balanced", "wide", "0", "native", "0", "0", "0", "1", "0.08", "0", "adaptive", "1", "tbdr", "8", "0", "1"])
        // Enabling Start at Saint-Lô drops bundled session and clamps 6× -> 4×.
        state.cod3StartAtSaintLo = true
        precondition(!state.cod3UsesBundledSession && state.cod3NativeResolutionScales == [1, 2, 3, 4] &&
                     state.cod3Scale == 4 && state.cod3Quality == nil)
        state.cod3StartAtSaintLo = false
        try fm.removeItem(at: bundledHelper)
        state.resetCOD3Defaults()
        state.forgetCOD3BIOS()
        state.forgetOwnFolder(for: title)
        let after = StatusSnapshot.computeFull(settings: try Settings.load(), discoverCOD3: true)
        precondition(after.cod3BIOS == nil && after.ownFolders[title.id] == nil)
        precondition(fm.fileExists(atPath: disc.path) && fm.fileExists(atPath: bios.path))
        print("PASS isolated shortcut, settings, scoped Stop and non-destructive Forget")
    }
}
