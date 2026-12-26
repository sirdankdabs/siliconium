import Foundation

/// Parse a session incrementally. A Wine fatal exception is distinct from
/// first-chance SEH messages, which games routinely handle and recover from.
struct Wine {
    private static let fault = try! NSRegularExpression(pattern:
        #"^wine: (Unhandled (?:page fault(?: on (?:read|write|execute) access to (?:0x)?[0-9a-f]+)?|illegal instruction|stack overflow|privileged instruction|alignment|exception (?:0x)?[0-9a-f]{8}(?: in thread [0-9a-f]+)?)) at address ((?:0x)?[0-9a-f]+) \(thread ([0-9a-f]+)\)(?:, starting debugger\.\.\.)?\s*$"#, options: .caseInsensitive)
    private static let attached = try! NSRegularExpression(pattern: #"^WineDbg attached to pid ([0-9a-fA-F]+)\s*$"#)
    private static let frame = try! NSRegularExpression(pattern:
        #"^(?:=>|  )\s*[0-9]+ 0x[\da-fA-F]+ in ([\w.-]+) \(\+(0x[\da-fA-F]+)\)"#)
    private static let process = try! NSRegularExpression(pattern: #"^([0-9a-fA-F]+) \(D\) (.+)$"#)
    private static let systemModules: Set<String> = [
        "ntdll","kernelbase","kernel32","ucrtbase","msvcrt","vcruntime140","msvcp140",
        "d3d9","d3d11","d3d12","d3d12core","dxgi","winemetal","nvapi64","d3dmetal",
        "libcrossarchitecture","opengl32","xaudio2_7","winmm","mss32"
    ]
    private static let crossArchRoutes: Set<String> = [
        "bo6", "coldwar", "vanguard", "mwii", "mwiii", "mw4", "bo7-kronos", "mw19", "iw8-gptk4"
    ]
    private static let assertionSite = try! NSRegularExpression(pattern:
        #"\(([A-Za-z0-9_.-]+\.(?:cpp|mm|c|h):[0-9]+)(?:\s+([A-Za-z0-9_]+))?\)"#)
    private static let nativeAbortPattern = try! NSRegularExpression(pattern:
        #"(?:^|\b)(?:MTLCompilerService|D3DMetal|libcrossarchitecture)\b.*?(?:fatal\b|assert(?:ion)?\s+failed\b|abort(?:ed|ing)?\b|crash(?:ed)?\b|terminated\b)"#, options: .caseInsensitive)
    let route: String
    private var partial = Data()
    private var details = [String]()
    private var pid: UInt64?
    private var context = [String]()
    private var trimmed = false
    private var faultTime: TimeInterval = 0
    private var lastNativeAbortTime: TimeInterval = -100

    init(route: String) { self.route = route }

    mutating func receive(_ data: Data, reports: Reports) {
        partial.append(data)
        var start = partial.startIndex
        while let end = partial[start...].firstIndex(of: 10) {
            let line = partial[start..<end]
            if line.count < 4096 {
                parse(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .newlines), reports: reports)
            }
            start = end + 1
        }
        partial = partial.count - (start - partial.startIndex) > 4096 ? Data() : Data(partial[start...])
    }

    private mutating func reset() {
        pid = nil
        details.removeAll()
    }

    private mutating func parse(_ line: String, reports: Reports) {
        if trimmed {
            if line == "--- End of retained Siliconium log ---" { trimmed = false }
            return
        }
        if line.hasPrefix("--- ") {
            trimmed = line.contains("older lines removed: Siliconium keeps")
            reset()
            context.removeAll()
            return
        }
        if route.contains("-wwii-"), line.hasPrefix("WWII "), context.count < 24,
           let field = Self.wwiiField(String(line.dropFirst(5))) {
            context.append(field)
        }
        let range = NSRange(line.startIndex..., in: line)
        func match(_ regex: NSRegularExpression) -> [String]? {
            guard let m = regex.firstMatch(in: line, range: range) else { return nil }
            return (1..<m.numberOfRanges).compactMap { i in Range(m.range(at: i), in: line).map { String(line[$0]) } }
        }
        if line.hasPrefix("wine: "), let values = match(Self.fault) {
            reset()
            // Ctrl-C and a debugger interrupt are not crashes.
            let cause = values[0].lowercased()
            guard !["c000013a","80000003","80000004"].contains(where: cause.contains) else { return }
            details = ["Wine: \(values[0])", "Instruction: \(values[1])", "Wine thread: \(values[2])"]
            faultTime = ProcessInfo.processInfo.systemUptime
            return
        }
        if Self.crossArchRoutes.contains(route), details.isEmpty,
           let abortTag = Self.nativeAbortTag(in: line) {
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastNativeAbortTime >= 3 {
                lastNativeAbortTime = now
                reports.write(route, ["Launch: \(route)", "Native abort: \(abortTag)"] + context)
            }
            return
        }
        guard !details.isEmpty else { return }
        guard ProcessInfo.processInfo.systemUptime - faultTime < 30 else { reset(); return }
        if let values = match(Self.attached) {
            pid = UInt64(values[0], radix: 16)
        } else if let values = match(Self.process) {
            defer { reset() }
            guard let pid, UInt64(values[0], radix: 16) == pid else { return }
            // Shared Steam and Battle.net logs can also contain browser,
            // updater or launcher crashes. Only accept a known game image.
            if let exe = Games.image(values[1]) { report(exe, reports) }
        } else if line.hasPrefix("\twinedbg [ [ --gdb ]"), pid != nil {
            // Some WoW64 debuggers print usage instead of a process table.
            // Accept this specific failure only in direct 32-bit game logs.
            if route.range(of: #"^(?:steam|own)-(?:cod[124]|uo|waw|mw[23]|bo[12])-(?:sp|mp|zm)$"#,
                           options: .regularExpression) != nil {
                report(route, reports)
            }
            reset()
        } else if details.count < 11, let values = match(Self.frame) {
            let module = values[0].lowercased()
            if Self.systemModules.contains(module) || Games.image(module + ".exe") != nil {
                details.append("Frame: \(module)+\(values[1])")
            }
        }
    }

    private func report(_ subject: String, _ reports: Reports) {
        reports.write(subject, ["Launch: \(route)"] + details + context)
    }

    private static func nativeAbortTag(in line: String) -> String? {
        let low = line.lowercased()
        let trimmed = low.trimmingCharacters(in: .whitespaces)
        // Ignore Siliconium's own preventative interposer status lines (e.g.
        // "[mw19-ca] skipped D3DMStageCache::CompileHull (arm64, prevents MTLCompilerService crashes)").
        if trimmed.hasPrefix("[mw19-") || trimmed.hasPrefix("[cw-ca]") ||
           trimmed.hasPrefix("[bo6-ca]") || trimmed.hasPrefix("[mw4-") ||
           trimmed.hasPrefix("[dx12-") || low.contains("prevents mtlcompilerservice") ||
           low.contains("skipped d3dmstagecache::compilehull") {
            return nil
        }
        let range = NSRange(line.startIndex..., in: line)
        if low.contains("threadcontextregisterstate.cpp") || low.contains("move_to_instruction_boundary") || low.contains("assertion failed:") {
            if let m = assertionSite.firstMatch(in: line, range: range),
               let r1 = Range(m.range(at: 1), in: line) {
                let loc = String(line[r1])
                if m.range(at: 2).location != NSNotFound, let r2 = Range(m.range(at: 2), in: line) {
                    return "CrossArchitecture assertion (\(loc) \(line[r2]))"
                }
                return "Assertion failed (\(loc))"
            }
            if low.contains("threadcontextregisterstate.cpp") {
                return "CrossArchitecture assertion (ThreadContextRegisterState.cpp)"
            }
            if low.contains("move_to_instruction_boundary") {
                return "CrossArchitecture assertion (move_to_instruction_boundary)"
            }
            if low.contains("d3dmetal") { return "D3DMetal assertion failed" }
            if low.contains("libcrossarchitecture") { return "CrossArchitecture assertion failed" }
            return nil
        }
        guard nativeAbortPattern.firstMatch(in: line, range: range) != nil else { return nil }
        if low.contains("mtlcompilerservice") { return "MTLCompilerService fatal error" }
        if low.contains("d3dmetal") { return "D3DMetal fatal error" }
        if low.contains("libcrossarchitecture") { return "CrossArchitecture fatal error" }
        return nil
    }

    private static func wwiiField(_ line: String) -> String? {
        // Only structured, non-identifying values from the WWII preflight.
        guard line.range(of: #"^header-sha256-prefix=[a-f0-9]{12}$"#, options: .regularExpression) != nil ||
              line.range(of: #"^(?:build-(?:476600|476620)|exe-bytes|mode|relay|shader-cache|metal-cache|missing-assets|wininet|players-writable|preload|fullscreen|resolution|frame-latency|async)=(?:[0-9]{1,10}(?:x[0-9]{1,5})?|sp|mp|zm|True|False|native|builtin|default|unknown)$"#, options: .regularExpression) != nil else { return nil }
        return "WWII " + line
    }
}
