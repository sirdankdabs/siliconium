import Foundation

enum ProcessOutput {
    /// Known per-game session log subdirectories under `logs/`.
    static let sessionLogDirectories = ["mw19", "mw4", "bo6", "bo7-kronos", "iw8-gptk4", "coldwar", "vanguard", "mwii", "mwiii"]

    /// Launchers name the relevant log in their error. Allow only a basename
    /// under logs/ or known per-game session directories, including a final full stop.
    static func errorLog(in message: String) -> String? {
        let pattern = #"(?<![\w./\\-])logs/(?:(?:mw19|mw4|bo6|bo7-kronos|iw8-gptk4|coldwar|vanguard|mwii|mwiii)/)?[A-Za-z0-9_-][A-Za-z0-9._-]*\.(?:log|txt)(?=\.?($|[\s),\]]))"#
        guard let range = message.range(of: pattern, options: .regularExpression) else { return nil }
        return String(message[range])
    }

    /// Most recent setup/error log modified in the last 10 minutes under `logs/`
    /// or a known session log subdirectory (regular non-symlink files only).
    static func recentErrorLog(in logsDir: URL, now: Date = Date()) -> String? {
        let fm = FileManager.default
        let cutoff = now.addingTimeInterval(-600)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        var dirs: [(dir: URL, prefix: String)] = [(logsDir, "logs")]
        for sub in sessionLogDirectories {
            let subDir = logsDir.appendingPathComponent(sub)
            let vals = try? subDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if vals?.isDirectory == true, vals?.isSymbolicLink != true {
                dirs.append((subDir, "logs/\(sub)"))
            }
        }
        var newest: (name: String, date: Date)?
        for (dir, prefix) in dirs {
            guard let urls = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { continue }
            for url in urls {
                let ext = url.pathExtension.lowercased()
                let file = url.lastPathComponent
                guard ext == "log" || ext == "txt",
                      !(prefix == "logs" && file == "displaymode.log"),
                      !(prefix == "logs/coldwar" && file == "previous.log") else { continue }
                guard let rv = try? url.resourceValues(forKeys: Set(keys)),
                      rv.isRegularFile == true, rv.isSymbolicLink != true,
                      let d = rv.contentModificationDate, d >= cutoff else { continue }
                if newest == nil || d > newest!.date {
                    newest = ("\(prefix)/\(file)", d)
                }
            }
        }
        return newest?.name
    }

    /// For synchronous probes only. A nonzero exit still counts as a successful
    /// launch. Callers with pipes must drain them while the child runs.
    static func runAndWait(_ process: Process, drain: () -> Void = {}) -> Bool {
        // On the main thread waitUntilExit can add a run loop tick to a short
        // probe. Never replace a caller's handler or rely on callback delivery
        // indefinitely if the queue is busy.
        let done = Thread.isMainThread && process.terminationHandler == nil
            ? DispatchSemaphore(value: 0) : nil
        if let done { process.terminationHandler = { _ in done.signal() } }
        do { try process.run() } catch { return false }
        drain()
        if let done, done.wait(timeout: .now() + .milliseconds(30)) == .success { return true }
        process.waitUntilExit()
        return true
    }

    /// Synchronous probes only. Drain stdout while the child runs and discard
    /// unused stderr at the source. Waiting first can fill either pipe forever.
    static func capture(_ process: Process) -> String {
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var data = Data()
        guard runAndWait(process, drain: {
            data = output.fileHandleForReading.readDataToEndOfFile()
        }) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
