// Observe the macOS half of a Steam minimize/restore cycle. No titles,
// screenshots, activation, synthetic input or changes to window state.
import AppKit

let duration = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 45
guard (1...180).contains(duration) else { exit(2) }
let programs: Set<String> = ["steam.exe", "steamwebhelper.exe", "explorer.exe",
                              "steamservice.exe", "siliconium", "wine", "wine64",
                              "wine64-preloader", "wine-preloader"]
func windowsProgram(_ pid: pid_t) -> String? {
    var mib = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
    // argc, the executable's path, padding, then argv[0] (Wine's: the Windows program)
    var start = MemoryLayout<Int32>.size
    while start < size && buffer[start] != 0 { start += 1 }
    while start < size && buffer[start] == 0 { start += 1 }
    var end = start
    while end < size && buffer[end] != 0 { end += 1 }
    guard end > start, let argv0 = String(bytes: buffer[start..<end], encoding: .utf8) else { return nil }
    return argv0.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init)
}

func snapshot() -> [String]? {
    guard let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements],
                                                   kCGNullWindowID) as? [[String: Any]] else { return nil }
    let active = NSWorkspace.shared.frontmostApplication?.processIdentifier
    var names = [pid_t: String]()
    var current = [String]()
    for w in windows {
        guard let pid = w[kCGWindowOwnerPID as String] as? pid_t,
              let owner = w[kCGWindowOwnerName as String] as? String,
              ["steam", "wine", "explorer", "siliconium"].contains(where: owner.lowercased().contains),
              let id = w[kCGWindowNumber as String] as? Int,
              let bounds = w[kCGWindowBounds as String] as? [String: NSNumber] else { continue }
        if names[pid] == nil { names[pid] = windowsProgram(pid)?.lowercased() ?? "" }
        guard let name = names[pid], programs.contains(name) else { continue }
        let rect = ["X", "Y", "Width", "Height"].map { bounds[$0]?.stringValue ?? "?" }.joined(separator: ",")
        let shown = w[kCGWindowIsOnscreen as String] as? Bool ?? false
        let layer = w[kCGWindowLayer as String] as? Int ?? 0
        current.append("\(name) pid=\(pid) id=\(id) front=\(pid == active) shown=\(shown) layer=\(layer) rect=\(rect)")
    }
    return current
}

let end = ProcessInfo.processInfo.systemUptime + Double(duration)
var previous: [String]?
repeat {
    guard let rows = autoreleasepool(invoking: snapshot) else { exit(1) }
    if rows != previous {
        print(Int64(Date().timeIntervalSince1970 * 1000), "macOS", rows.count)
        rows.forEach { print($0) }
        fflush(stdout)
        previous = rows
    }
    RunLoop.current.run(until: Date().addingTimeInterval(0.25))
} while ProcessInfo.processInfo.systemUptime < end
