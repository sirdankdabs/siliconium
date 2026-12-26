import AppKit
import Darwin

extension Paths {
    static var logs: URL { home.appendingPathComponent("logs", isDirectory: true) }

    @MainActor static func showLogs() {
        do {
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            guard NSWorkspace.shared.open(logs) else { throw CocoaError(.fileReadUnknown) }
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

/// A separate process can finish writing a report even if Siliconium crashes.
/// Only pass the verified game window owner and its expected executable name.
@MainActor
final class CrashMonitor {
    static let shared = CrashMonitor()
    private var process: Process?
    private var input: FileHandle?

    func start() {
        guard process?.isRunning != true, let executable = Bundle.main.executableURL else { return }
        let bin = executable.deletingLastPathComponent()
        let bundled = bin.deletingLastPathComponent().appendingPathComponent("Helpers/SiliconiumCrashMonitor")
        let tool = FileManager.default.isExecutableFile(atPath: bundled.path)
            ? bundled : bin.appendingPathComponent("SiliconiumCrashMonitor")
        let child = Process()
        let pipe = Pipe()
        child.executableURL = tool
        child.arguments = [String(getpid()), Paths.logs.path, Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"]
        let rawImages = SteamTitle.catalog.flatMap { $0.modes.map(\.exe) }
            + ["COD3", "SiliconiumCOD3"] + OwnGameTitle.catalog.map { $0.id == "cod3" ? "PCSX2" : $0.mode.exe } + BattleNetTitle.catalog.map(\.exe)
        let images = rawImages.compactMap {
            $0.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
        }
        child.environment = ["SIL_GAME_IMAGES": images.joined(separator: " ")]
        child.standardInput = pipe
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        child.qualityOfService = .utility
        let fd = pipe.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return }
        do {
            try child.run()
            process = child
            input = pipe.fileHandleForWriting
        } catch {
            NSLog("Siliconium crash monitor could not start.")
        }
    }

    func watch(_ pid: pid_t, target: GameWindowTarget) {
        guard pid > 1, pid != getpid(), !target.executable.isEmpty else { return }
        start()
        Task {
            let owner = await Task.detached { target.crashOwner(pid) }.value
            guard let (gamePID, image) = owner, !image.contains("\n") else { return }
            try? input?.write(contentsOf: Data("\(gamePID) \(image)\n".utf8))
        }
    }
}
