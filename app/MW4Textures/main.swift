import Foundation
import Darwin

// Standalone ARM64 helper for Call of Duty: Modern Warfare 4 (2026) High-Res Textures.
// Compiled directly by build-app.sh via swiftc (system frameworks + /usr/lib/libsqlite3.dylib only).

private func printJSON<T: Encodable>(_ value: T) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value),
          let text = String(data: data, encoding: .utf8) else {
        fputs("{\"ok\":false,\"error\":\"JSON encoding failed\"}\n", stdout)
        fflush(stdout)
        return
    }
    fputs(text + "\n", stdout)
    fflush(stdout)
}

private func usage() -> Never {
    let msg = """
    Usage:
      MW4Textures inspect --game-dir <path> [--cache-dir <path>] [--mirror-dir <path>]
      MW4Textures validate-mirror --dir <path>
      MW4Textures clear-cache --cache-dir <path>
      MW4Textures proxy --cache-dir <path> --limit-gb <N> [--mirror-dir <path>] [--offline-only] [--port-file <path>] [--pid-file <path>] [--upstream-override <http://127.0.0.1:PORT>]
    """
    fputs(msg + "\n", stderr)
    exit(2)
}

private func parseOptions(_ args: [String], startIndex: Int) -> (values: [String: String], flags: Set<String>) {
    var values: [String: String] = [:]
    var flags: Set<String> = []
    var i = startIndex
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--offline-only":
            flags.insert(arg)
            i += 1
        case "--game-dir", "--cache-dir", "--mirror-dir", "--dir",
             "--limit-gb", "--port-file", "--pid-file", "--upstream-override":
            guard i + 1 < args.count else {
                fputs("ERROR: missing value for \(arg)\n", stderr)
                exit(2)
            }
            values[arg] = args[i + 1]
            i += 2
        default:
            fputs("ERROR: unknown argument \(arg)\n", stderr)
            exit(2)
        }
    }
    return (values, flags)
}

private func runCLI() {
    let args = CommandLine.arguments
    guard args.count >= 2 else { usage() }
    let subcommand = args[1]
    let (opts, flags) = parseOptions(args, startIndex: 2)

    switch subcommand {
    case "inspect":
        guard let gameDir = opts["--game-dir"], !gameDir.isEmpty else {
            fputs("ERROR: inspect requires --game-dir <path>\n", stderr)
            exit(2)
        }
        let cacheDir = opts["--cache-dir"]
        let mirrorDir = opts["--mirror-dir"]
        let report = MW4Inspector.inspect(gameDir: gameDir, cacheDir: cacheDir, mirrorDir: mirrorDir)
        printJSON(report)
        exit(0)

    case "validate-mirror":
        guard let dir = opts["--dir"], !dir.isEmpty else {
            fputs("ERROR: validate-mirror requires --dir <path>\n", stderr)
            exit(2)
        }
        let result = MW4Inspector.validateMirror(at: dir)
        printJSON(result)
        exit(0)

    case "clear-cache":
        guard let cacheDir = opts["--cache-dir"], !cacheDir.isEmpty else {
            let err = ClearCacheResult(ok: false, removedBytes: nil, removedFiles: nil, error: "clear-cache requires --cache-dir <path>")
            printJSON(err)
            exit(1)
        }
        let result = MW4Inspector.clearCache(at: cacheDir)
        printJSON(result)
        exit(result.ok ? 0 : 1)

    case "proxy":
        guard let cacheDir = opts["--cache-dir"], !cacheDir.isEmpty else {
            fputs("ERROR: proxy requires --cache-dir <path>\n", stderr)
            exit(2)
        }
        var limitGB = 24
        if let rawLimit = opts["--limit-gb"] {
            guard let parsed = Int(rawLimit), parsed >= 1, parsed <= 1024 else {
                fputs("ERROR: invalid --limit-gb value '\(rawLimit)' (expected 1..1024)\n", stderr)
                exit(2)
            }
            limitGB = parsed
        }
        var upstreamOverride: UpstreamOverride? = nil
        if let rawOverride = opts["--upstream-override"], !rawOverride.isEmpty {
            guard let parsed = UpstreamOverride.parse(rawOverride) else {
                fputs("ERROR: invalid --upstream-override '\(rawOverride)' (expected http://127.0.0.1:PORT)\n", stderr)
                exit(2)
            }
            upstreamOverride = parsed
        }
        let config = ProxyConfig(
            cacheDir: cacheDir,
            limitGB: limitGB,
            mirrorDir: opts["--mirror-dir"],
            offlineOnly: flags.contains("--offline-only"),
            portFile: opts["--port-file"],
            pidFile: opts["--pid-file"],
            upstreamOverride: upstreamOverride
        )
        let code = MW4ProxyServer.run(config: config)
        exit(code)

    default:
        usage()
    }
}

runCLI()
