import AppKit
import CoreGraphics
import CoreServices
import CoreText
import Foundation
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Launch Target (URL Scheme, CLI Arguments, Shortcuts & Dock Menu)

enum LaunchSource: String, Equatable, Sendable {
    case plutonium
    case steam
    case battlenet
    case own
    case client
    case bo3mac
}

/// Complete, self-contained specification of any launchable game/mode/fix in Siliconium.
struct LaunchTarget: Equatable, Sendable {
    let source: LaunchSource
    let gameId: String               // e.g. "bo2", "mw2", "bo4", "iw4", "cod4x", "boiii", "iw7mod", "horizonmw", "iw8mod", "bo3"
    let modeId: String               // e.g. "mp", "zombies", "sp", "zm", "play", "bots", "launcher", "warzone", "modtools", "servers", "steam"
    var fixOverride: String? = nil   // nil = use settings.conf; "none" = force no fix; "<modId>" = force specific fix
    var lan: Bool = false            // Plutonium LAN
    var botsMap: String? = nil       // CoD4X Bot Warfare map override
    var botsMode: String? = nil      // CoD4X Bot Warfare gametype override
    var stayOpen: Bool? = nil        // ?stay=1 -> true, ?autoclose=1 -> false, nil -> auto (close if launched cold)

    /// Canonical `siliconium://play/...` URL for this target.
    var url: URL {
        var comps = URLComponents()
        comps.scheme = "siliconium"
        comps.host = "play"
        switch source {
        case .plutonium:
            comps.path = "/plutonium/\(gameId)/\(modeId)"
        case .steam:
            comps.path = "/steam/\(gameId)/\(modeId)"
        case .battlenet:
            comps.path = "/battlenet/\(gameId)"
        case .own:
            comps.path = "/own/\(gameId)/\(modeId)"
        case .client:
            let slug = gameId == "iw4" ? "iw4x" : gameId
            let defaultMode = Game(rawValue: gameId)?.modes.first?.id ?? "play"
            if modeId == defaultMode {
                comps.path = "/\(slug)"
            } else {
                comps.path = "/\(slug)/\(modeId)"
            }
        case .bo3mac:
            comps.path = "/bo3mac/\(modeId)"
        }
        var items: [URLQueryItem] = []
        if let fix = fixOverride, !fix.isEmpty {
            items.append(URLQueryItem(name: "fix", value: fix))
        }
        if lan {
            items.append(URLQueryItem(name: "lan", value: "1"))
        }
        if let botsMap, !botsMap.isEmpty {
            items.append(URLQueryItem(name: "map", value: botsMap))
        }
        if let botsMode, !botsMode.isEmpty {
            items.append(URLQueryItem(name: "gametype", value: botsMode))
        }
        if let stayOpen {
            items.append(URLQueryItem(name: stayOpen ? "stay" : "autoclose", value: "1"))
        }
        if !items.isEmpty { comps.queryItems = items }
        return comps.url ?? URL(string: "siliconium://play")!
    }

    var sidebarGame: Game {
        switch source {
        case .plutonium: return .plutonium
        case .steam: return .steam
        case .battlenet: return .battlenet
        case .own: return .ownFiles
        case .bo3mac: return .bo3
        case .client: return Game(rawValue: gameId) ?? .plutonium
        }
    }

    /// Human-readable display metadata for HUD, Dock menu, save dialog, and app icons.
    struct Presentation {
        let gameTitle: String
        let modeTitle: String
        let year: String
        let badge: String
        let iconSublabel: String
        let colors: [Color]
        let defaultAppName: String
        let activeFixTitle: String?
        let availableFixes: [SteamTitle.Mod]
    }

    @MainActor
    func presentation(state: AppState) -> Presentation {
        switch source {
        case .plutonium:
            let game = Game(rawValue: gameId) ?? .bo2
            let mode = game.modes.first { $0.id == modeId }
            let modeTitle = mode?.title ?? (modeId == "mp" ? "Multiplayer" : "Zombies")
            let sublabel: String = {
                if lan { return modeId == "mp" ? "MP · LAN" : "ZM · LAN" }
                if modeId == "mp" { return "MP" }
                return (game == .waw || game == .bo1) ? "SP / ZM" : "ZOMBIES"
            }()
            let lanSuffix = lan ? " (LAN)" : ""
            return Presentation(
                gameTitle: game.title,
                modeTitle: modeTitle + lanSuffix,
                year: game.year,
                badge: game.badge,
                iconSublabel: sublabel,
                colors: game.colors,
                defaultAppName: "\(game.title) \(modeTitle)\(lanSuffix)",
                activeFixTitle: nil,
                availableFixes: []
            )
        case .steam:
            let title = SteamTitle.catalog.first { $0.id == gameId }
            let gameTitle = title?.title ?? gameId.uppercased()
            let year = title?.year ?? ""
            let badge = title?.badge ?? "St"
            let colors = title?.colors ?? Game.steam.colors
            if modeId == "modtools" {
                return Presentation(
                    gameTitle: gameTitle,
                    modeTitle: "Mod Tools",
                    year: year,
                    badge: badge,
                    iconSublabel: "MOD TOOLS",
                    colors: colors,
                    defaultAppName: "\(gameTitle) Mod Tools",
                    activeFixTitle: nil,
                    availableFixes: []
                )
            }
            if gameId == "bo6" {
                return Presentation(
                    gameTitle: gameTitle,
                    modeTitle: "T10-Mod",
                    year: year,
                    badge: badge,
                    iconSublabel: "T10-MOD",
                    colors: colors,
                    defaultAppName: "Black Ops 6 (T10-Mod)",
                    activeFixTitle: nil,
                    availableFixes: []
                )
            }
            if gameId == "bo7" {
                return Presentation(
                    gameTitle: gameTitle,
                    modeTitle: "Kronos Launcher",
                    year: year,
                    badge: badge,
                    iconSublabel: "KRONOS",
                    colors: colors,
                    defaultAppName: "Black Ops 7 (Kronos)",
                    activeFixTitle: nil,
                    availableFixes: []
                )
            }
            let mode = title?.modes.first { $0.id == modeId }
            let modeTitle = mode?.title ?? (modeId == "mp" ? "Multiplayer" : modeId == "zm" ? "Zombies" : "Campaign")
            let fixes = (title?.mods ?? []).filter { !$0.opensLinked && Self.fixApplies($0, toMode: modeId, titleId: gameId) }
            let effectiveFix: SteamTitle.Mod? = {
                if let ov = fixOverride {
                    return ov == "none" ? nil : fixes.first { $0.id == ov }
                }
                guard let t = title, let chosen = state.steamMod(t) else { return nil }
                return fixes.contains(where: { $0.id == chosen.id }) ? chosen : nil
            }()
            let shortMode = modeId == "mp" ? "MP" : modeId == "zm" ? "ZOMBIES" : (modeTitle == "Play" ? "STEAM" : "CAMPAIGN")
            let sublabel = effectiveFix.map { Self.shortFixLabel($0.id) } ?? shortMode
            let fixSuffix = effectiveFix.map { " (\($0.title))" } ?? ""
            let modePart = modeTitle == "Play" ? "" : " \(modeTitle)"
            return Presentation(
                gameTitle: gameTitle,
                modeTitle: modeTitle + fixSuffix,
                year: year,
                badge: badge,
                iconSublabel: sublabel,
                colors: colors,
                defaultAppName: "\(gameTitle)\(modePart)\(fixSuffix)",
                activeFixTitle: effectiveFix?.title,
                availableFixes: fixes
            )
        case .battlenet:
            let title = BattleNetTitle.catalog.first { $0.id == gameId }
            let gameTitle = title?.title ?? gameId.uppercased()
            let year = title?.year ?? ""
            let badge = title?.badge ?? "Bn"
            let colors = title?.colors ?? Game.battlenet.colors
            let fixes = title?.mods ?? []
            let effectiveFix: SteamTitle.Mod? = {
                if let ov = fixOverride {
                    return ov == "none" ? nil : fixes.first { $0.id == ov }
                }
                return title.flatMap { state.bnetMod($0) }
            }()
            let sublabel = effectiveFix.map { Self.shortFixLabel($0.id) } ?? "B.NET"
            let fixSuffix = effectiveFix.map { " (\($0.title))" } ?? ""
            return Presentation(
                gameTitle: gameTitle,
                modeTitle: effectiveFix?.title ?? "Battle.net",
                year: year,
                badge: badge,
                iconSublabel: sublabel,
                colors: colors,
                defaultAppName: "\(gameTitle)\(fixSuffix)",
                activeFixTitle: effectiveFix?.title,
                availableFixes: fixes
            )
        case .own:
            let title = OwnGameTitle.catalog.first { $0.id == gameId }
            let gameTitle = title?.title ?? gameId.uppercased()
            let year = title?.year ?? ""
            let badge = title?.badge ?? "Own"
            let colors = title?.colors ?? Game.ownFiles.colors
            let modeTitle: String = {
                if gameId == "mwiii" && modeId == "play" { return "Play" }
                return title?.additionalModes.first { $0.id == modeId }?.title ?? title?.mode.title ?? "Campaign"
            }()
            let fixes = (title?.mods ?? []).filter { !$0.opensLinked && Self.fixApplies($0, toMode: modeId, titleId: gameId) }
            let effectiveFix: SteamTitle.Mod? = {
                if let ov = fixOverride {
                    return ov == "none" ? nil : fixes.first { $0.id == ov }
                }
                guard let t = title, let chosen = state.ownMod(t) else { return nil }
                return fixes.contains(where: { $0.id == chosen.id }) ? chosen : nil
            }()
            let shortMode = modeId == "mp" ? (gameId == "mwiii" ? "MP / ZM" : "MP") : (modeId == "play" ? "OFFLINE" : "CAMPAIGN")
            let sublabel = effectiveFix.map { Self.shortFixLabel($0.id) } ?? shortMode
            let fixSuffix = effectiveFix.map { " (\($0.title))" } ?? ""
            return Presentation(
                gameTitle: gameTitle,
                modeTitle: "\(modeTitle)\(fixSuffix)",
                year: year,
                badge: badge,
                iconSublabel: sublabel,
                colors: colors,
                defaultAppName: "\(gameTitle) \(modeTitle)\(fixSuffix)",
                activeFixTitle: effectiveFix?.title,
                availableFixes: fixes
            )
        case .client:
            let game = Game(rawValue: gameId) ?? .iw4
            let modeTitle: String
            let sublabel: String
            let defaultName: String
            if modeId == "bots" {
                modeTitle = "Bot Warfare"
                sublabel = "BOTS"
                defaultName = "\(game.title) (\(game.client) Bots)"
            } else if game == .horizonmw && modeId == "launcher" {
                modeTitle = "HMW Launcher"
                sublabel = "LAUNCHER"
                defaultName = "Horizon MW Launcher"
            } else if game.usesCBLauncher && modeId == "launcher" {
                modeTitle = "CB Launcher"
                sublabel = "LAUNCHER"
                defaultName = "CB Launcher"
            } else if game == .t9mod {
                modeTitle = "T9-Mod"
                sublabel = "T9-MOD"
                defaultName = "Black Ops: Cold War (T9-Mod)"
            } else if game == .t10mod {
                modeTitle = "T10-Mod"
                sublabel = "T10-MOD"
                defaultName = "Black Ops 6 (T10-Mod)"
            } else if game == .kronos {
                modeTitle = "Kronos Launcher"
                sublabel = "KRONOS"
                defaultName = "Black Ops 7 (Kronos)"
            } else {
                modeTitle = game.modes.first(where: { $0.id == modeId })?.title ?? game.client
                sublabel = game == .iw8mod ? "WARZONE" : game.tileClient.uppercased()
                defaultName = "\(game.title) (\(game.client))"
            }
            return Presentation(
                gameTitle: game.title,
                modeTitle: modeTitle,
                year: game.year,
                badge: game.badge,
                iconSublabel: sublabel,
                colors: game.colors,
                defaultAppName: defaultName,
                activeFixTitle: nil,
                availableFixes: []
            )
        case .bo3mac:
            let isServers = modeId != "steam"
            return Presentation(
                gameTitle: "Black Ops III",
                modeTitle: isServers ? "Community Servers" : "Steam (Mac)",
                year: "2015",
                badge: "T7",
                iconSublabel: isServers ? "SERVERS" : "STEAM MAC",
                colors: Game.bo3.colors,
                defaultAppName: isServers ? "Black Ops III Community Servers" : "Black Ops III (Mac Steam)",
                activeFixTitle: nil,
                availableFixes: []
            )
        }
    }

    static func shortFixLabel(_ fixId: String) -> String {
        switch fixId {
        case "iwpad": return "IW-PAD"
        case "mw2enhanced": return "ENHANCED"
        case "mw2enhanced_iwpad": return "ENH + PAD"
        case "iw3spmod": return "IW3SP"
        case "t6spmod": return "T6SP"
        case "t4me": return "T4ME"
        case "cod1plus": return "COD1+"
        case "cod1plus_iwpad": return "COD1+ + PAD"
        case "cleanops": return "CLEAN OPS"
        case "t7patch": return "T7 PATCH"
        case "iw7mod": return "IW7-MOD"
        case "shield": return "SHIELD"
        case "h2mod": return "H2-MOD"
        case "t10mod": return "T10-MOD"
        default: return fixId.uppercased()
        }
    }

    static func fixApplies(_ mod: SteamTitle.Mod, toMode modeId: String, titleId: String) -> Bool {
        switch mod.id {
        case "cod1plus": return modeId == "mp"
        case "t7patch": return titleId == "bo3" && modeId == "sp"
        case "cod1plus_iwpad": return modeId == "sp" || modeId == "mp"
        case "iw3spmod", "t6spmod", "t4me", "iwpad", "mw2enhanced", "mw2enhanced_iwpad": return modeId == "sp"
        case "cleanops", "iw7mod", "shield", "h2mod": return true
        case "t10mod": return titleId == "bo6"
        default: return true
        }
    }
}

/// Incoming external launch/navigation request (from `siliconium://` URL or CLI args).
enum LaunchCommand: Equatable {
    case play(LaunchTarget)
    case playShorthand(game: String, mode: String?, fixOverride: String?, lan: Bool, botsMap: String?, botsMode: String?, stayOpen: Bool?)
    case openTab(Game)
}

enum LaunchCommandParser {
    private static let steamIds = Set(SteamTitle.catalog.map(\.id))
    private static let bnetIds = Set(BattleNetTitle.catalog.map(\.id))
    private static let plutoniumIds: Set<String> = ["waw", "bo1", "bo2", "iw5"]

    static func parse(url: URL) -> LaunchCommand? {
        guard url.scheme?.lowercased() == "siliconium" else { return nil }
        let host = (url.host ?? "").lowercased()
        let parts = url.pathComponents
            .filter { $0 != "/" && !$0.isEmpty }
            .map { $0.lowercased() }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            query[item.name.lowercased()] = item.value ?? ""
        }

        let fixOverride = query["fix"].flatMap { $0.isEmpty ? nil : $0.lowercased() }
        let lan = query["lan"] == "1" || query["lan"] == "true"
        let botsMap = query["map"].flatMap { $0.isEmpty ? nil : $0 }
        let botsMode = query["gametype"].flatMap { $0.isEmpty ? nil : $0 }
        let stayOpen: Bool? = {
            if query["stay"] == "1" || query["stay"] == "true" { return true }
            if query["autoclose"] == "1" || query["autoclose"] == "true" { return false }
            return nil
        }()

        if host == "open" {
            let tabRaw = parts.first ?? ""
            if let g = mapTab(tabRaw) { return .openTab(g) }
            return nil
        }

        // Allow `siliconium://play/...` OR `siliconium://<game>/<mode>` directly
        let tokens: [String] = (host == "play" || host.isEmpty) ? parts : ([host] + parts)
        return parsePlayTokens(tokens, fixOverride: fixOverride, lan: lan, botsMap: botsMap, botsMode: botsMode, stayOpen: stayOpen)
    }

    /// Parses CLI arguments such as:
    ///   `--play bo2 zombies`
    ///   `--play plutonium bo2 mp --lan`
    ///   `--play steam mw2 sp --fix mw2enhanced_iwpad`
    ///   `--play siliconium://play/bo2/zombies`
    ///   `--open plutonium`
    static func parseCLI(_ arguments: [String] = CommandLine.arguments) -> LaunchCommand? {
        let args = Array(arguments.dropFirst())
        guard !args.isEmpty else { return nil }

        // Direct URL passed as an argument (e.g. from ShortcutLauncher `--play-url siliconium://...`)
        if let urlArg = args.first(where: { $0.lowercased().hasPrefix("siliconium://") }),
           let url = URL(string: urlArg) {
            return parse(url: url)
        }

        if let openIdx = args.firstIndex(where: { $0 == "--open" || $0 == "-open" }),
           openIdx + 1 < args.count,
           let tab = mapTab(args[openIdx + 1].lowercased()) {
            return .openTab(tab)
        }

        guard let playIdx = args.firstIndex(where: { $0 == "--play" || $0 == "-play" }) else {
            return nil
        }
        var tokens: [String] = []
        var fixOverride: String? = nil
        var lan = false
        var botsMap: String? = nil
        var botsMode: String? = nil
        var stayOpen: Bool? = nil

        var i = playIdx + 1
        while i < args.count {
            let a = args[i]
            let low = a.lowercased()
            if low.hasPrefix("siliconium://"), let url = URL(string: a) {
                return parse(url: url)
            } else if low == "--lan" {
                lan = true
            } else if low == "--stay" {
                stayOpen = true
            } else if low == "--autoclose" {
                stayOpen = false
            } else if low == "--fix" || low == "--mod", i + 1 < args.count {
                i += 1
                fixOverride = args[i].lowercased()
            } else if low == "--map", i + 1 < args.count {
                i += 1
                botsMap = args[i]
            } else if low == "--gametype", i + 1 < args.count {
                i += 1
                botsMode = args[i]
            } else if low.hasPrefix("-") {
                // Skip unknown macOS flags like -psn_0_... or -AppleLanguages
                if !low.hasPrefix("-psn_"), i + 1 < args.count, !args[i + 1].hasPrefix("-") {
                    // Leave positional args alone if this was a boolean flag
                }
            } else {
                // Support slash-joined shorthand like `--play bo2/zombies`
                tokens.append(contentsOf: low.split(separator: "/").map(String.init))
            }
            i += 1
        }
        guard !tokens.isEmpty else { return nil }
        return parsePlayTokens(tokens, fixOverride: fixOverride, lan: lan, botsMap: botsMap, botsMode: botsMode, stayOpen: stayOpen)
    }

    private static func parsePlayTokens(_ rawTokens: [String], fixOverride: String?, lan: Bool,
                                        botsMap: String?, botsMode: String?, stayOpen: Bool?) -> LaunchCommand? {
        guard !rawTokens.isEmpty else { return nil }
        let t0 = rawTokens[0]
        let t1 = rawTokens.count > 1 ? rawTokens[1] : nil
        let t2 = rawTokens.count > 2 ? rawTokens[2] : nil

        // Explicit source prefix
        switch t0 {
        case "plutonium", "plut":
            guard let rawGame = t1 else { return nil }
            let game = normalizePlutoniumGame(rawGame)
            guard plutoniumIds.contains(game) else { return nil }
            let mode = normalizePlutoniumMode(t2, game: game)
            return .play(LaunchTarget(source: .plutonium, gameId: game, modeId: mode, lan: lan, stayOpen: stayOpen))

        case "steam":
            guard let rawGame = t1 else { return nil }
            let game = normalizeCatalogId(rawGame)
            guard steamIds.contains(game) else { return nil }
            let mode = normalizeSteamMode(t2, game: game)
            return .play(LaunchTarget(source: .steam, gameId: game, modeId: mode, fixOverride: fixOverride, stayOpen: stayOpen))

        case "battlenet", "bnet":
            guard let rawGame = t1 else { return nil }
            let game = normalizeCatalogId(rawGame)
            guard bnetIds.contains(game) else { return nil }
            return .play(LaunchTarget(source: .battlenet, gameId: game, modeId: "play", fixOverride: fixOverride, stayOpen: stayOpen))

        case "own", "offline":
            guard let rawGame = t1 else { return nil }
            let game = normalizeCatalogId(rawGame)
            guard let title = OwnGameTitle.catalog.first(where: { $0.id == game }) else { return nil }
            let requested = normalizeSteamMode(t2, game: game)
            let mode: String
            if game == "mwiii" {
                mode = (requested == "sp" || requested == "mp") ? requested : "play"
            } else {
                mode = title.additionalModes.first { $0.id == requested }?.id ?? title.mode.id
            }
            return .play(LaunchTarget(source: .own, gameId: game, modeId: mode, fixOverride: fixOverride, stayOpen: stayOpen))

        case "iw4x", "iw4":
            let mode = (t1 == "bots" || t1 == "botwarfare") ? "bots" : "play"
            return .play(LaunchTarget(source: .client, gameId: "iw4", modeId: mode, stayOpen: stayOpen))

        case "cod4x":
            let mode = (t1 == "bots" || t1 == "botwarfare") ? "bots" : "play"
            return .play(LaunchTarget(source: .client, gameId: "cod4x", modeId: mode, botsMap: botsMap, botsMode: botsMode, stayOpen: stayOpen))

        case "boiii", "ezz":
            return .play(LaunchTarget(source: .client, gameId: "boiii", modeId: "launcher", stayOpen: stayOpen))

        case "iw6x":
            let mode = t1 == "launcher" ? "launcher" : "play"
            return .play(LaunchTarget(source: .client, gameId: "iw6x", modeId: mode, stayOpen: stayOpen))

        case "s1x", "s1xclients":
            let mode = t1 == "launcher" ? "launcher" : "play"
            return .play(LaunchTarget(source: .client, gameId: "s1x", modeId: mode, stayOpen: stayOpen))

        case "iw7mod", "iw7":
            let mode = t1 == "launcher" ? "launcher" : "play"
            return .play(LaunchTarget(source: .client, gameId: "iw7mod", modeId: mode, stayOpen: stayOpen))

        case "horizonmw", "hmw":
            let mode = t1 == "launcher" ? "launcher" : "play"
            return .play(LaunchTarget(source: .client, gameId: "horizonmw", modeId: mode, stayOpen: stayOpen))

        case "iw8mod", "iw8", "warzone":
            return .play(LaunchTarget(source: .client, gameId: "iw8mod", modeId: "warzone", stayOpen: stayOpen))

        case "iw8x":
            return .play(LaunchTarget(source: .client, gameId: "iw8x", modeId: "play", stayOpen: stayOpen))

        case "t10mod", "t10":
            return .play(LaunchTarget(source: .client, gameId: "t10mod", modeId: "play", stayOpen: stayOpen))

        case "kronos", "bo7kronos":
            return .play(LaunchTarget(source: .steam, gameId: "bo7", modeId: "kronos", stayOpen: stayOpen))

        case "bo3mac":
            let mode = t1 == "steam" ? "steam" : "servers"
            return .play(LaunchTarget(source: .bo3mac, gameId: "bo3", modeId: mode, stayOpen: stayOpen))

        default:
            // Smart shorthand (e.g. `bo2/mp`, `bo2/zombies`, `bo2/campaign`, `mw2/sp`, `bo4`, `mw2r`)
            let game = normalizeCatalogId(t0)
            return .playShorthand(game: game, mode: t1, fixOverride: fixOverride, lan: lan,
                                  botsMap: botsMap, botsMode: botsMode, stayOpen: stayOpen)
        }
    }

    private static func mapTab(_ s: String) -> Game? {
        switch s {
        case "plutonium", "waw", "bo1", "bo2", "iw5", "t4", "t5", "t6": return .plutonium
        case "steam": return .steam
        case "battlenet", "bnet", "bo4": return .battlenet
        case "offline", "own", "ownfiles", "cod3": return .ownFiles
        case "iw4", "iw4x": return .iw4
        case "cod4x": return .cod4x
        case "iw6x": return .iw6x
        case "s1x", "s1xclients": return .s1x
        case "boiii", "ezz": return .boiii
        case "bo3", "bo3mac": return .bo3
        case "iw7mod", "iw7": return .iw7mod
        case "horizonmw", "hmw": return .horizonmw
        case "iw8mod", "iw8": return .iw8mod
        case "iw8x": return .iw8x
        case "t9mod", "t9", "coldwar": return .t9mod
        case "t10mod", "t10": return .t10mod
        case "kronos", "bo7kronos": return .kronos
        case "alterware": return .alterware
        default: return Game.sidebarTarget(for: s)
        }
    }

    static func normalizeCatalogId(_ raw: String) -> String {
        switch raw.lowercased() {
        case "t4", "cod5": return "waw"
        case "t5": return "bo1"
        case "t6": return "bo2"
        case "iw5": return "mw3"
        case "iw3": return "cod4"
        case "iw6": return "ghosts"
        case "s1": return "aw"
        case "t7": return "bo3"
        case "h1": return "mwr"
        case "s2", "ww2": return "wwii"
        case "t8": return "bo4"
        case "h2", "mw2cr": return "mw2r"
        case "t9", "bocw", "bo5": return "coldwar"
        case "vg", "s4", "cod21": return "vanguard"
        case "mw22", "mw2022", "cod22", "sp22", "iw9": return "mwii"
        case "mw23", "mw2023", "cod23", "sp23", "jup": return "mwiii"
        case "t10", "t10mod", "cod24", "sp24": return "bo6"
        case "mw2019": return "mw19"
        case "cod26", "sp26", "mw2026": return "mw4"
        case "cod25", "kronos": return "bo7"
        default: return raw.lowercased()
        }
    }

    private static func normalizePlutoniumGame(_ raw: String) -> String {
        switch raw.lowercased() {
        case "t4": return "waw"
        case "t5": return "bo1"
        case "t6": return "bo2"
        case "mw3": return "iw5"
        default: return raw.lowercased()
        }
    }

    private static func normalizePlutoniumMode(_ raw: String?, game: String) -> String {
        switch raw?.lowercased() {
        case "mp", "multiplayer": return "mp"
        case "zm", "zombies", "sp", "campaign": return game == "iw5" ? "mp" : "zombies"
        default: return game == "iw5" ? "mp" : (game == "bo2" ? "mp" : "zombies")
        }
    }

    private static func normalizeSteamMode(_ raw: String?, game: String) -> String {
        if game == "bo7" { return "kronos" }
        if game == "mw19" || game == "coldwar" || game == "bo6" || game == "vanguard" { return "play" }
        if game == "mwiii" {
            switch raw?.lowercased() {
            case "mp", "multiplayer", "zm", "zombies", "coop", "co-op", "specops", "dmz": return "mp"
            case "sp", "campaign": return "sp"
            default: return "play"
            }
        }
        switch raw?.lowercased() {
        case "mp", "multiplayer": return "mp"
        case "zm", "zombies": return "zm"
        case "modtools", "tools": return "modtools"
        case "kronos": return "kronos"
        case "sp", "campaign", "play", nil: return "sp"
        default: return "sp"
        }
    }
}

// MARK: - Direct Launch Floating HUD

final class DirectLaunchHUDModel: ObservableObject {
    @Published var title: String
    @Published var subtitle: String
    @Published var badge: String
    @Published var colors: [Color]
    @Published var status: String

    init(title: String, subtitle: String, badge: String, colors: [Color], status: String) {
        self.title = title
        self.subtitle = subtitle
        self.badge = badge
        self.colors = colors
        self.status = status
    }
}

struct DirectLaunchHUDView: View {
    @ObservedObject var model: DirectLaunchHUDModel
    var openSiliconium: () -> Void
    var cancel: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            if model.badge == "Si" {
                SiliconiumMark(size: 46)
            } else {
                ZStack {
                    let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
                    shape.fill(LinearGradient(colors: [model.colors[0].opacity(0.95), model.colors[1]],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                    shape.strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    Text(model.badge)
                        .font(.system(size: model.badge.count > 2 ? 14 : 18, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(model.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if !model.subtitle.isEmpty {
                        Text("· \(model.subtitle)")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text(model.status)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 5) {
                Button("Open app", action: openSiliconium)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Cancel", action: cancel)
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(width: 420)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.18), lineWidth: 1))
        .preferredColorScheme(.dark)
    }
}

// MARK: - Custom Periodic-Table .icns Renderer

enum ShortcutIconRenderer {
    /// Generates a native macOS `.icns` container directly in memory matching
    /// Siliconium's periodic-table tile aesthetic (make-icon.swift + ElementTile).
    static func makeICNS(badge: String, year: String, sublabel: String, colors: [Color]) -> Data {
        let top = cgColor(colors.first ?? Color(red: 0.25, green: 0.35, blue: 0.55))
        let bottom = cgColor(colors.last ?? Color(red: 0.06, green: 0.08, blue: 0.14))

        // Standard PNG-backed .icns chunk types understood natively by macOS Finder/Spotlight/Dock.
        let entries: [(String, Int)] = [
            ("icp4", 16),
            ("icp5", 32),
            ("icp6", 64),
            ("ic07", 128),
            ("ic08", 256),
            ("ic09", 512),
            ("ic10", 1024),
        ]

        var body = Data()
        for (osType, px) in entries {
            guard let png = renderPNG(px: px, badge: badge, year: year, sublabel: sublabel, top: top, bottom: bottom) else {
                continue
            }
            var typeBytes = Array(osType.utf8)
            if typeBytes.count != 4 { typeBytes = [0x69, 0x63, 0x30, 0x37] }
            body.append(contentsOf: typeBytes)
            var chunkLen = UInt32(8 + png.count).bigEndian
            withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
            body.append(png)
        }

        var icns = Data([0x69, 0x63, 0x6E, 0x73]) // "icns"
        var totalLen = UInt32(8 + body.count).bigEndian
        withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
        icns.append(body)
        return icns
    }

    private static func cgColor(_ color: Color) -> CGColor {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.2, green: 0.3, blue: 0.5, alpha: 1)
        return ns.cgColor
    }

    private static func textPath(_ string: String, font: CTFont) -> CGPath {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &positions)
            for i in 0..<count {
                if let g = CTFontCreatePathForGlyph(font, glyphs[i], nil) {
                    path.addPath(g, transform: CGAffineTransform(translationX: positions[i].x, y: positions[i].y))
                }
            }
        }
        return path
    }

    private static func renderPNG(px: Int, badge: String, year: String, sublabel: String, top: CGColor, bottom: CGColor) -> Data? {
        let s = CGFloat(px)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }

        // macOS standard icon grid: 824/1024 squircle centered
        let inset = s * 100 / 1024
        let rect = CGRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
        let radius = rect.width * 0.2237
        let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        // Drop shadow
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.012), blur: s * 0.03,
                      color: CGColor(gray: 0, alpha: 0.45))
        ctx.addPath(shape)
        ctx.setFillColor(bottom)
        ctx.fillPath()
        ctx.restoreGState()

        // Main tile body
        ctx.saveGState()
        ctx.addPath(shape)
        ctx.clip()
        if let bodyGrad = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(bodyGrad, start: CGPoint(x: rect.minX, y: rect.maxY),
                                   end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
        }
        // Subtle wafer grid (high res)
        if px >= 128 {
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.055))
            ctx.setLineWidth(max(1, s / 1024))
            let step = rect.width / 12
            var x = rect.minX + step
            while x < rect.maxX - 1 {
                ctx.move(to: CGPoint(x: x, y: rect.minY))
                ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += step
            }
            var y = rect.minY + step
            while y < rect.maxY - 1 {
                ctx.move(to: CGPoint(x: rect.minX, y: y))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            ctx.strokePath()
        }
        // Top highlight sheen
        if let glow = CGGradient(colorsSpace: cs, colors: [CGColor(gray: 1, alpha: 0.20), CGColor(gray: 1, alpha: 0)] as CFArray, locations: [0, 1]) {
            ctx.drawRadialGradient(glow, startCenter: CGPoint(x: rect.midX, y: rect.maxY), startRadius: 0,
                                   endCenter: CGPoint(x: rect.midX, y: rect.maxY), endRadius: rect.height * 0.78, options: [])
        }
        ctx.restoreGState()

        // Rim highlight
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: s / 1024, dy: s / 1024),
                           cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
        ctx.setLineWidth(max(1, s * 2 / 1024))
        ctx.strokePath()
        ctx.restoreGState()

        // Main periodic-table symbol
        let badgeFactor: CGFloat = badge.count <= 2 ? 0.44 : (badge.count == 3 ? 0.34 : 0.27)
        let badgeFont = NSFont.systemFont(ofSize: rect.width * badgeFactor, weight: .bold) as CTFont
        let badgePath = textPath(badge, font: badgeFont)
        let box = badgePath.boundingBoxOfPath
        let yShift = px >= 64 ? rect.height * 0.045 : 0
        var move = CGAffineTransform(translationX: rect.midX - box.width / 2 - box.minX,
                                     y: rect.midY + yShift - box.height / 2 - box.minY)
        if let placed = badgePath.copy(using: &move) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.025,
                          color: CGColor(gray: 0, alpha: 0.35))
            ctx.addPath(placed)
            ctx.setFillColor(CGColor(gray: 1, alpha: 0.98))
            ctx.fillPath()
            ctx.restoreGState()
        }

        // Release year (top-left) and mode/client pill (bottom)
        if px >= 64 {
            if !year.isEmpty {
                let yrFont = NSFont.monospacedDigitSystemFont(ofSize: rect.width * 0.105, weight: .semibold) as CTFont
                let yrPath = textPath(year, font: yrFont)
                let yrBox = yrPath.boundingBoxOfPath
                var at = CGAffineTransform(translationX: rect.minX + rect.width * 0.13 - yrBox.minX,
                                           y: rect.maxY - rect.height * 0.13 - yrBox.maxY)
                if let p = yrPath.copy(using: &at) {
                    ctx.addPath(p)
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.72))
                    ctx.fillPath()
                }
            }

            let label = sublabel.uppercased()
            if !label.isEmpty {
                let subSize: CGFloat = label.count > 7 ? rect.width * 0.092 : rect.width * 0.108
                let subFont = NSFont.systemFont(ofSize: subSize, weight: .heavy) as CTFont
                let subPath = textPath(label, font: subFont)
                let subBox = subPath.boundingBoxOfPath

                // Subtle dark translucent pill behind mode label for instant readability in Dock/Spotlight
                let padX = rect.width * 0.075
                let padY = rect.height * 0.036
                let pillW = min(rect.width * 0.80, subBox.width + padX * 2)
                let pillH = subBox.height + padY * 2
                let pillRect = CGRect(x: rect.midX - pillW / 2, y: rect.minY + rect.height * 0.11,
                                      width: pillW, height: pillH)
                let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
                ctx.saveGState()
                ctx.addPath(pillPath)
                ctx.setFillColor(CGColor(gray: 0, alpha: 0.36))
                ctx.fillPath()
                ctx.addPath(pillPath)
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.22))
                ctx.setLineWidth(max(1, s * 1.5 / 1024))
                ctx.strokePath()
                ctx.restoreGState()

                var at = CGAffineTransform(translationX: pillRect.midX - subBox.width / 2 - subBox.minX,
                                           y: pillRect.midY - subBox.height / 2 - subBox.minY)
                if let p = subPath.copy(using: &at) {
                    ctx.addPath(p)
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.96))
                    ctx.fillPath()
                }
            }
        }

        guard let image = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

// MARK: - One-Click Shortcut App Creator (.app) & Clipboard Helper

@MainActor
enum ShortcutCreator {
    /// Copies the launch URL to the pasteboard and shows brief UI feedback.
    static func copyLink(for target: LaunchTarget, state: AppState) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(target.url.absoluteString, forType: .string)
        state.showToast("Copied launch link: \(target.url.absoluteString)")
    }

    /// Presents a native save dialog with optional fix-pinning / LAN checkboxes
    /// and writes a lightweight standalone `.app` bundle with a custom icon.
    static func promptCreateApp(for baseTarget: LaunchTarget, state: AppState) {
        let pres = baseTarget.presentation(state: state)
        let panel = NSSavePanel()
        panel.title = "Create App Shortcut"
        panel.prompt = "Create Shortcut"
        panel.allowedContentTypes = [.applicationBundle]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.message = "Creates a lightweight macOS app that launches \(pres.gameTitle) directly through Siliconium (works in Dock, Spotlight and Launchpad)."

        // Default to ~/Applications (user-writable, indexed by Spotlight & Launchpad)
        let fm = FileManager.default
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        if !fm.fileExists(atPath: userApps.path) {
            try? fm.createDirectory(at: userApps, withIntermediateDirectories: true)
        }
        panel.directoryURL = fm.fileExists(atPath: userApps.path) ? userApps : fm.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = sanitizeFilename(pres.defaultAppName) + ".app"

        // Optional accessory controls (Pin fix / Play on LAN / Reveal in Finder)
        let hasFixes = !pres.availableFixes.isEmpty
        let hasActiveFix = pres.activeFixTitle != nil
        let isPlutonium = baseTarget.source == .plutonium

        let accessory = SaveAccessoryController(
            pinFixTitle: hasFixes ? (hasActiveFix ? "Pin current fix (\(pres.activeFixTitle!)) in this shortcut" : "Always launch without a fix (ignore future fix selection)") : nil,
            pinFixDefault: hasActiveFix,
            showLanToggle: isPlutonium,
            lanDefault: baseTarget.lan,
            onChange: { [weak panel] pinFix, lan in
                var preview = baseTarget
                if isPlutonium { preview.lan = lan }
                if hasFixes {
                    if pinFix {
                        preview.fixOverride = currentFixId(for: baseTarget, state: state) ?? "none"
                    } else {
                        preview.fixOverride = nil
                    }
                }
                let updatedName = sanitizeFilename(preview.presentation(state: state).defaultAppName) + ".app"
                panel?.nameFieldStringValue = updatedName
            }
        )
        panel.accessoryView = accessory.view

        guard panel.runModal() == .OK, var destURL = panel.url else { return }
        if destURL.pathExtension.lowercased() != "app" {
            destURL.appendPathExtension("app")
        }

        var finalTarget = baseTarget
        if isPlutonium {
            finalTarget.lan = accessory.lanChecked
        }
        if hasFixes {
            if accessory.pinFixChecked {
                finalTarget.fixOverride = currentFixId(for: baseTarget, state: state) ?? "none"
            } else {
                finalTarget.fixOverride = nil
            }
        }
        if baseTarget.source == .client && baseTarget.gameId == "cod4x" && baseTarget.modeId == "bots" {
            finalTarget.botsMap = state.cod4xBotsMap
            finalTarget.botsMode = state.cod4xBotsMode
        }

        do {
            try createAppBundle(at: destURL, target: finalTarget, state: state)
            state.showToast("Created \(destURL.lastPathComponent)")
            if accessory.revealChecked {
                NSWorkspace.shared.activateFileViewerSelecting([destURL])
            }
        } catch {
            state.error = "Could not create shortcut app: \(error.localizedDescription)"
        }
    }

    private static func currentFixId(for target: LaunchTarget, state: AppState) -> String? {
        if let ov = target.fixOverride { return ov }
        switch target.source {
        case .steam:
            guard let t = SteamTitle.catalog.first(where: { $0.id == target.gameId }),
                  let m = state.steamMod(t),
                  LaunchTarget.fixApplies(m, toMode: target.modeId, titleId: target.gameId) else { return nil }
            return m.id
        case .own:
            guard let t = OwnGameTitle.catalog.first(where: { $0.id == target.gameId }),
                  let m = state.ownMod(t),
                  LaunchTarget.fixApplies(m, toMode: target.modeId, titleId: target.gameId) else { return nil }
            return m.id
        case .battlenet:
            guard let t = BattleNetTitle.catalog.first(where: { $0.id == target.gameId }),
                  let m = state.bnetMod(t) else { return nil }
            return m.id
        default:
            return nil
        }
    }

    static func createAppBundle(at bundleURL: URL, target: LaunchTarget, state: AppState) throws {
        let fm = FileManager.default
        let pres = target.presentation(state: state)
        let appName = bundleURL.deletingPathExtension().lastPathComponent
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        let macosDir = contents.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesDir = contents.appendingPathComponent("Resources", isDirectory: true)

        // Stage into a temp bundle next to destination so updates are atomic
        let tempDir = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: bundleURL, create: true)
        defer { try? fm.removeItem(at: tempDir) }
        let staged = tempDir.appendingPathComponent(bundleURL.lastPathComponent, isDirectory: true)
        let sContents = staged.appendingPathComponent("Contents", isDirectory: true)
        let sMacOS = sContents.appendingPathComponent("MacOS", isDirectory: true)
        let sResources = sContents.appendingPathComponent("Resources", isDirectory: true)
        try fm.createDirectory(at: sMacOS, withIntermediateDirectories: true)
        try fm.createDirectory(at: sResources, withIntermediateDirectories: true)

        // Copy native ShortcutLauncher binary from Siliconium.app/Contents/Resources/ShortcutLauncher
        let launcherDest = sMacOS.appendingPathComponent("Launcher")
        if let launcherSrc = Bundle.main.url(forResource: "ShortcutLauncher", withExtension: nil),
           fm.isExecutableFile(atPath: launcherSrc.path) {
            try fm.copyItem(at: launcherSrc, to: launcherDest)
        } else {
            // Fallback for swift run / dev mode without bundled ShortcutLauncher
            let escaped = target.url.absoluteString.replacingOccurrences(of: "'", with: "'\\''")
            let script = "#!/bin/sh\nexec /usr/bin/open '\(escaped)'\n"
            try script.write(to: launcherDest, atomically: true, encoding: .utf8)
        }
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcherDest.path)

        // Render and write custom periodic-table AppIcon.icns
        let icns = ShortcutIconRenderer.makeICNS(badge: pres.badge, year: pres.year,
                                                 sublabel: pres.iconSublabel, colors: pres.colors)
        try icns.write(to: sResources.appendingPathComponent("AppIcon.icns"))

        // Build Info.plist
        let slug = sanitizeBundleSlug("\(target.source.rawValue).\(target.gameId).\(target.modeId).\(target.fixOverride ?? "auto")\(target.lan ? ".lan" : "")")
        let plist: [String: Any] = [
            "CFBundleName": appName,
            "CFBundleDisplayName": appName,
            "CFBundleIdentifier": "io.github.siliconium.shortcut.\(slug)",
            "CFBundleExecutable": "Launcher",
            "CFBundleIconFile": "AppIcon",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": state.appVersion,
            "CFBundleVersion": state.appVersion,
            "LSMinimumSystemVersion": "15.0",
            "LSApplicationCategoryType": "public.app-category.games",
            "LSBackgroundOnly": true,
            "NSHighResolutionCapable": true,
            "SiliconiumLaunchURL": target.url.absoluteString,
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: sContents.appendingPathComponent("Info.plist"))

        // Ad-hoc sign so macOS treats the local shortcut bundle cleanly; fail rather
        // than installing a broken Mach-O bundle if signing fails.
        let sign = Process()
        let signErr = Pipe()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["-fs", "-", staged.path]
        sign.standardOutput = FileHandle.nullDevice
        sign.standardError = signErr
        try sign.run()
        sign.waitUntilExit()
        if sign.terminationStatus != 0 {
            let errText = String(data: signErr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw NSError(
                domain: "io.github.siliconium.shortcut",
                code: Int(sign.terminationStatus),
                userInfo: [
                    NSLocalizedDescriptionKey: errText.isEmpty
                        ? "Failed to sign shortcut bundle (codesign exited \(sign.terminationStatus))."
                        : "Failed to sign shortcut bundle: \(errText)"
                ]
            )
        }

        // Replace existing bundle atomically if user confirmed overwrite in NSSavePanel
        if fm.fileExists(atPath: bundleURL.path) {
            _ = try fm.replaceItemAt(bundleURL, withItemAt: staged, backupItemName: nil, options: [])
        } else {
            try fm.moveItem(at: staged, to: bundleURL)
        }
        // Touch the bundle root and notify LaunchServices so Finder/Spotlight show the custom icon immediately
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: bundleURL.path)
        _ = LSRegisterURL(bundleURL as CFURL, true)
        _ = contents; _ = macosDir; _ = resourcesDir
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        return name.components(separatedBy: forbidden).joined(separator: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeBundleSlug(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        return String(raw.lowercased().unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
    }

    @MainActor
    private final class SaveAccessoryController: NSObject {
        let view: NSView
        private let pinFixButton: NSButton?
        private let lanButton: NSButton?
        private let revealButton: NSButton
        private let onChange: (Bool, Bool) -> Void

        var pinFixChecked: Bool { pinFixButton?.state == .on }
        var lanChecked: Bool { lanButton?.state == .on }
        var revealChecked: Bool { revealButton.state == .on }

        init(pinFixTitle: String?, pinFixDefault: Bool, showLanToggle: Bool, lanDefault: Bool,
             onChange: @escaping (Bool, Bool) -> Void) {
            self.onChange = onChange
            let stack = NSStackView()
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)

            if let title = pinFixTitle {
                let btn = NSButton(checkboxWithTitle: title, target: nil, action: nil)
                btn.state = pinFixDefault ? .on : .off
                self.pinFixButton = btn
                stack.addArrangedSubview(btn)
            } else {
                self.pinFixButton = nil
            }

            if showLanToggle {
                let btn = NSButton(checkboxWithTitle: "Play on LAN (offline / local network)", target: nil, action: nil)
                btn.state = lanDefault ? .on : .off
                self.lanButton = btn
                stack.addArrangedSubview(btn)
            } else {
                self.lanButton = nil
            }

            let reveal = NSButton(checkboxWithTitle: "Reveal in Finder after creating", target: nil, action: nil)
            reveal.state = .on
            self.revealButton = reveal
            stack.addArrangedSubview(reveal)

            self.view = stack
            super.init()

            pinFixButton?.target = self
            pinFixButton?.action = #selector(toggled)
            lanButton?.target = self
            lanButton?.action = #selector(toggled)
            stack.setFrameSize(stack.fittingSize)
        }

        @objc private func toggled() {
            onChange(pinFixChecked, lanChecked)
        }
    }
}

// MARK: - AppDelegate (URL Scheme, CLI Arguments, Direct Launch & Dock Quick Play)

@MainActor
final class SiliconiumAppDelegate: NSObject, NSApplicationDelegate {
    private var launchedWithExternalCommand = false
    private var didFinishLaunching = false
    private var dockTargets: [Int: LaunchTarget] = [:]

    func applicationWillFinishLaunching(_ notification: Notification) {
        if let rawURL = CommandLine.arguments.dropFirst().first(where: { $0.lowercased().hasPrefix("siliconium://") }),
           let url = URL(string: rawURL) {
            launchedWithExternalCommand = true
            AppState.shared.handleIncomingURL(url, coldLaunch: true, processImmediately: false)
        } else if let cli = LaunchCommandParser.parseCLI() {
            launchedWithExternalCommand = true
            AppState.shared.enqueueExternalCommand(cli, coldLaunch: true)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        // If a cold direct launch was queued before the window appeared, hide the main window immediately.
        if AppState.shared.isDirectLaunchSession {
            AppState.shared.hideMainWindowForDirectLaunch()
        }
        AppState.shared.processPendingExternalCommand()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if LaunchCommandParser.parse(url: url) != nil {
                receiveExternalURL(url)
                break
            }
        }
    }

    private func receiveExternalURL(_ url: URL) {
        guard LaunchCommandParser.parse(url: url) != nil else { return }
        let cold = !didFinishLaunching || (!launchedWithExternalCommand && AppState.shared.isWithinColdStartupWindow)
        if cold { launchedWithExternalCommand = true }
        AppState.shared.handleIncomingURL(url, coldLaunch: cold, processImmediately: didFinishLaunching)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // User explicitly clicked Siliconium in the Dock: bring the main window forward and stay open.
        AppState.shared.promoteDirectLaunchToFullWindow()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppState.shared.terminateActiveDownloadsOnQuit()
        AppState.shared.clearDiscordPresenceOnTerminate()
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let state = AppState.shared
        let menu = NSMenu(title: "Quick Play")
        dockTargets.removeAll()
        var tag = 1000

        func addItem(_ title: String, target: LaunchTarget, to parent: NSMenu = menu) {
            let item = NSMenuItem(title: title, action: #selector(dockQuickPlay(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            item.isEnabled = (state.running == nil && state.progress == nil)
            dockTargets[tag] = target
            tag += 1
            parent.addItem(item)
        }

        // Plutonium ready games
        let plutReady = Game.plutoniumGames.filter { state.isReady($0) }
        if !plutReady.isEmpty {
            let header = NSMenuItem(title: "Plutonium", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for g in plutReady {
                for mode in g.modes {
                    addItem("\(g.title) — \(mode.title)", target: LaunchTarget(source: .plutonium, gameId: g.rawValue, modeId: mode.id))
                }
            }
        }

        // Dedicated clients ready
        let clients: [Game] = [.cod4x, .iw4, .iw6x, .s1x, .boiii, .iw7mod, .horizonmw, .iw8mod, .iw8x, .t9mod].filter { state.isReady($0) }
        if !clients.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let header = NSMenuItem(title: "Clients", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for g in clients {
                if g == .t9mod {
                    addItem("\(g.title) (\(g.client))", target: LaunchTarget(source: .client, gameId: g.rawValue, modeId: "play"))
                } else if let first = g.modes.first {
                    addItem("\(g.title) (\(g.client))", target: LaunchTarget(source: .client, gameId: g.rawValue, modeId: first.id))
                }
                if (g == .cod4x || g == .iw4), state.bwInstalled(for: g) != nil {
                    addItem("\(g.title) (\(g.client) · Bots)", target: LaunchTarget(source: .client, gameId: g.rawValue, modeId: "bots"))
                }
            }
        }

        // Steam Library downloaded games
        let steamReady = SteamTitle.catalog.filter {
            if $0.isBO7Kronos { return state.bo7Status.installed }
            guard state.steamLibrary[$0.id]?.state == "installed" else { return false }
            if $0.id == "mw19" { return state.iw8RuntimeReady(warzone: false, steamMW19: true) }
            if $0.id == "coldwar" {
                return ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 && state.snapshot.coldWarCrossArchKit
            }
            return true
        }
        if !steamReady.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let sub = NSMenu(title: "Steam Library")
            for title in steamReady {
                let fix = state.steamMod(title)?.id
                for mode in title.modes where SteamTitle.modeRestriction(title.id, mode.id, fix: fix) == nil {
                    let label = title.modes.count > 1 ? "\(title.title) — \(mode.title)" : title.title
                    addItem(label, target: LaunchTarget(source: .steam, gameId: title.id, modeId: mode.id), to: sub)
                }
            }
            let item = NSMenuItem(title: "Steam Library", action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }

        // Battle.net installed games
        let bnetReady = BattleNetTitle.catalog.filter { state.battlenetLibrary[$0.id]?.state == "installed" }
        if !bnetReady.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for title in bnetReady {
                addItem("\(title.title) (Battle.net)", target: LaunchTarget(source: .battlenet, gameId: title.id, modeId: "play"))
            }
        }

        // Offline ("Your Own Game Files") ready games
        let ownReady = OwnGameTitle.catalog.filter {
            if $0.id == "cod3" { return state.snapshot.cod3Ready }
            let isIWDX12 = IWDX12Preferences.titleIds.contains($0.id)
            return (["coldwar", "bo6", "mw4", "mw19"].contains($0.id) || isIWDX12 || state.engineInstalled) && state.ownFolder(for: $0) != nil
                && ($0.id != "mw19" || state.iw8RuntimeReady(warzone: false))
                && (!isIWDX12 || state.iwDX12RuntimeReady(for: $0.id))
                && ($0.id != "coldwar" || state.snapshot.coldWarCrossArchKit)
                && ($0.id != "bo6" || state.snapshot.coldWarCrossArchKit)
                && ($0.id != "mw4" || state.snapshot.coldWarCrossArchKit)
                && SteamTitle.modeRestriction($0.id, $0.mode.id, fix: state.ownMod($0)?.id) == nil
        }
        if !ownReady.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let sub = NSMenu(title: "Offline Campaigns")
            for title in ownReady {
                if title.id == "mwiii", let folder = state.ownFolder(for: title) {
                    for mode in state.ownAvailableModes(for: title, in: folder) {
                        addItem("\(title.title) — \(mode.title)", target: LaunchTarget(source: .own, gameId: title.id, modeId: mode.id), to: sub)
                    }
                } else {
                    addItem("\(title.title) — \(title.mode.title)", target: LaunchTarget(source: .own, gameId: title.id, modeId: title.mode.id), to: sub)
                }
            }
            let item = NSMenuItem(title: "Offline Campaigns", action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }

        guard !menu.items.isEmpty else { return nil }
        return menu
    }

    @objc private func dockQuickPlay(_ sender: NSMenuItem) {
        guard let target = dockTargets[sender.tag] else { return }
        AppState.shared.enqueueExternalCommand(.play(target), coldLaunch: false)
        AppState.shared.processPendingExternalCommand()
    }
}
