import Foundation

/// Synchronous probes only. Drain stdout while the child runs and discard
/// unused stderr at the source. Waiting first can fill either pipe forever.
enum ProcessOutput {
    static func capture(_ process: Process) -> String {
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "" }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
