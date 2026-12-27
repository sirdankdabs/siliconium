import Foundation
import Darwin

// Deliberately do not accept arbitrary game, user or DLL names from Wine.
enum Games {
    static let executables: Set<String> = {
        let catalog = ProcessInfo.processInfo.environment["SIL_GAME_IMAGES"] ?? ""
        let clients = """
        plutonium-bootstrapper-win32.exe t4mp.exe t4sp.exe t5mp.exe t5sp.exe
        iw4x.exe iw4x-sp.exe iw5-mod.exe iw3sp_mod.exe t6sp-mod.exe cod2sp.exe
        boiii.exe boiii-beta.exe iw6x.exe s1x.exe iw7-mod.exe hmw-mod.exe h2-mod.exe codblkops3_exe
        """
        return Set((catalog + " " + clients).lowercased().split(whereSeparator: \.isWhitespace).map(String.init))
    }()

    static func image(_ text: String) -> String? {
        let leaf = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == "\\" || $0 == "/" }).last?.lowercased() ?? ""
        return executables.contains(leaf) ? leaf : nil
    }

    static let routes = try! NSRegularExpression(pattern:
        #"^(?:(steam|own)-(?:cod[124]|uo|waw|mw[234]|bo[1236]|ghosts|aw|iw|mwr|wwii|mw2r)-(sp|mp|zm)|battlenet-(?:bo4|mw2r)|(?:plutonium|waw|bo[12]|iw5)-(?:mp|zombies|campaign|online|declassified)|iw4-(?:play|launcher|bots)|iw6-play|bo2-steam-campaign|boiii-play|cod4x|horizonmw|iw6x|s1x|iw7mod|iw8mod|mw19|coldwar|vanguard|mwii|mwiii|bo6|mw4|bo7-kronos|bo3-modtools|steam|battlenet)\.log$"#)
    static let folders: Set<String> = ["bo7-kronos", "mw19", "coldwar", "vanguard", "mwii", "mwiii", "bo6", "mw4", "iw8-gptk4"]

    private static let crossArchRouteImages: [String: String] = [
        "bo6": "sp24-cod.exe",
        "mw4": "sp26-cod.exe",
        "coldwar": "blackopscoldwar.exe",
        "vanguard": "vanguard.exe",
        "mwii": "sp22-cod.exe",
        "mwiii": "sp23-cod.exe",
        "bo7-kronos": "cod25-cod.exe",
        "mw19": "modernwarfare.exe",
        "iw8-gptk4": "modernwarfare.exe",
    ]

    static func dedupKey(for subject: String) -> String {
        let low = subject.lowercased()
        return crossArchRouteImages[low] ?? low
    }

    static func route(_ url: URL) -> String? {
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        if folders.contains(parent) {
            if parent == "coldwar" && name == "latest.log" { return parent }
            return name.range(of: #"^\d{8}T\d{6}-((?:native|crossarch)-)?\d+(?:-a\d+)?\.log$"#, options: .regularExpression) == nil
                ? nil : parent
        }
        guard routes.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil else { return nil }
        return String(name.dropLast(4))
    }
}

final class Reports {
    let logs: URL
    let version: String
    private var lastCrash = [String: (native: Bool, time: TimeInterval)]()

    init(logs: URL, version: String) {
        self.logs = logs
        self.version = version
    }

    func newGame(_ image: String) {
        lastCrash.removeValue(forKey: Games.dedupKey(for: image))
    }

    private static let signals: [Int32: String] = [
        SIGABRT: "SIGABRT", SIGBUS: "SIGBUS", SIGFPE: "SIGFPE",
        SIGILL: "SIGILL", SIGSEGV: "SIGSEGV", SIGTRAP: "SIGTRAP"
    ]

    func exited(_ subject: String, waitStatus: Int64) {
        // NOTE_EXITSTATUS carries wait(2) bits. An exit(139), Ctrl-C,
        // SIGTERM or SIGKILL is not a kernel-reported segmentation fault.
        let signal = Int32(waitStatus & 0x7f)
        guard let name = Self.signals[signal] else { return }
        write(subject, ["Fatal macOS signal: \(name) (\(signal))"], native: true)
    }

    func write(_ subject: String, _ detail: [String], native: Bool = false) {
        // A single failure may surface through both Wine and the kernel.
        // Never collapse two Wine dumps or two native process deaths.
        let key = Games.dedupKey(for: subject)
        let uptime = ProcessInfo.processInfo.systemUptime
        if let prior = lastCrash[key], native != prior.native, uptime - prior.time < 3 {
            lastCrash.removeValue(forKey: key)
            return
        }
        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now)
        let system = ProcessInfo.processInfo
        let memory = system.physicalMemory / 1_073_741_824
        let header = ["Siliconium crash report", "Time (UTC): \(stamp)", "Process: \(subject)",
                      "Siliconium: \(version)", "macOS: \(system.operatingSystemVersionString)",
                      "Hardware: \(chip()) · \(memory) GiB RAM"]
        let body = (header + engineVersions() + detail).joined(separator: "\n") + "\n"
        let timestamp = stamp.replacingOccurrences(of: ":", with: "-")
        let id = UUID().uuidString.prefix(8)
        let file = logs.appendingPathComponent("Crash-\(timestamp)-\(subject)-\(id).log")
        do {
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            try Data(body.utf8).write(to: file, options: [.withoutOverwriting])
            lastCrash[key] = (native, uptime)
        } catch {
            NSLog("Could not save Siliconium crash report.")
        }
    }

    private func engineVersions() -> [String] {
        let url = logs.deletingLastPathComponent().appendingPathComponent("engine/siliconium.version")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: .newlines).compactMap { line in
            guard line.range(of: #"^(base|kit)=(own )?[0-9.]{3,16}$"#, options: .regularExpression) != nil else { return nil }
            return "Engine " + line
        }
    }

    private func chip() -> String {
        var data = [CChar](repeating: 0, count: 128)
        var size = data.count
        guard sysctlbyname("machdep.cpu.brand_string", &data, &size, nil, 0) == 0 else { return "unknown" }
        return String(cString: data)
    }
}
