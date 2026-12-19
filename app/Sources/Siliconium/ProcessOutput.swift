import Foundation

enum ProcessOutput {
    /// Known per-game session log subdirectories under `logs/`.
    static let sessionLogDirectories = ["mw19", "mw4", "bo6", "bo7-kronos", "iw8-gptk4", "iw8-linuxhost", "coldwar"]

    /// Launchers name the relevant log in their error. Allow only a basename
    /// under logs/ or known per-game session directories, including a final full stop.
    static func errorLog(in message: String) -> String? {
        let pattern = #"(?<![\w./\\-])logs/(?:(?:mw19|mw4|bo6|bo7-kronos|iw8-gptk4|iw8-linuxhost|coldwar)/)?[A-Za-z0-9_-][A-Za-z0-9._-]*\.(?:log|txt)(?=\.?($|[\s),\]]))"#
        guard let range = message.range(of: pattern, options: .regularExpression) else { return nil }
        return String(message[range])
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
