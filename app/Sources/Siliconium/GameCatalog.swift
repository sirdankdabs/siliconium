import CryptoKit
import Darwin
import Foundation
import SwiftUI

// MARK: - Games

/// The sidebar groups destinations, while each row identifies its client.
enum GameTab: String, CaseIterable, Identifiable {
    case libraries = "Libraries"
    case clients = "Game Clients"

    var id: String { rawValue }
    var title: String { rawValue }
    var games: [Game] {
        switch self {
        case .libraries: [.steam, .battlenet, .plutonium, .ownFiles]
        case .clients: [.cod4x, .iw4, .iw6x, .s1x, .boiii, .bo3, .iw7mod, .horizonmw, .iw8mod, .iw8x, .t9mod, .t10mod, .kronos, .alterware]
        }
    }

    func sidebarGames(showBO3ForMac: Bool) -> [Game] {
        // Keep AlterWare registered for direct links while its row is hidden.
        games.filter { $0 != .alterware && ($0 != .bo3 || showBO3ForMac) }
    }
}

enum LibrarySearch {
    /// Accept both display names and the shorthand players use for the games.
    static func matches(_ query: String, title: String, id: String, badge: String, year: String) -> Bool {
        guard !query.isEmpty else { return true }
        func normalized(_ text: String) -> String {
            text.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let needle = normalized(query)
        guard !needle.isEmpty else { return true }
        let name = normalized(title)
        if name.contains(needle) || id.contains(needle) || normalized(badge).contains(needle) || year.contains(needle) {
            return true
        }
        // Only join a title and year for a full year. "Black Ops 2" would
        // otherwise also match the original Black Ops from 2010.
        if needle.hasSuffix(year) && (name + year).hasSuffix(needle) { return true }
        switch id {
        case "cod3":
            return ["cod3ps2", "playstation2", "pal", "ntsc", "cod3pal", "cod3ntsc",
                    "slus21426", "sles54166", "sles54167", "sles54168"].contains(needle)
        case "coldwar": return needle == "bocw" || needle == "bo5"
        case "vanguard": return ["vg", "s4", "cod21", "codvanguard"].contains(needle)
        case "mwii": return ["mw2022", "mw22", "cod22", "sp22", "iw9"].contains(needle)
        case "mwiii": return ["mw2023", "mw23", "cod23", "sp23", "jup"].contains(needle)
        case "bo6": return needle == "cod24" || needle == "sp24" || needle == "t10" || needle == "t10mod"
        case "mw19": return needle == "mw2019"
        // Keep the platform search "PS2" from matching the end of "Black Ops 2".
        case "bo1", "bo2", "bo3": return needle != "ps2" && ("blackops" + id.suffix(1)).contains(needle)
        case "wwii": return "ww2".contains(needle)
        default: return false
        }
    }
}

enum Game: String, CaseIterable, Identifiable {
    case plutonium, waw, bo1, bo2, iw5, iw4, ownFiles, bo3, boiii, steam, battlenet, cod4x, iw6x, s1x, iw7mod, horizonmw, iw8mod, iw8x, t9mod, t10mod, kronos, alterware
    var id: String { rawValue }

    /// Whether this client tab launches through CB Servers Launcher.
    var usesCBLauncher: Bool { self == .iw7mod || self == .iw6x || self == .s1x }

    /// The four games managed inside the unified Plutonium Launcher section.
    static let plutoniumGames: [Game] = [.waw, .bo1, .bo2, .iw5]

    /// Maps saved/legacy identifiers (e.g. from earlier versions) to their current sidebar tab.
    static func sidebarTarget(for raw: String) -> Game? {
        switch raw {
        case "iw6", "bo2c": return .ownFiles
        case "bo2s": return .steam
        case "waw", "bo1", "bo2", "iw5": return .plutonium
        default:
            guard let g = Game(rawValue: raw) else { return nil }
            return g.usesPlutonium ? .plutonium : g
        }
    }

    var title: String {
        switch self {
        case .plutonium: "Plutonium"
        case .waw: "World at War"
        case .bo1: "Black Ops"
        case .bo2: "Black Ops II"
        case .iw5: "Modern Warfare 3"
        case .iw4: "Modern Warfare 2"
        case .ownFiles: "Your Own Game Files"
        case .bo3: "Black Ops III for Mac"
        case .boiii: "Black Ops III"
        case .steam: "Steam Library"
        case .battlenet: "Battle.net"
        case .cod4x: "Call of Duty 4"
        case .iw6x: "Ghosts"
        case .s1x: "Advanced Warfare"
        case .iw7mod: "Infinite Warfare"
        case .horizonmw: "Modern Warfare Remastered"
        case .t9mod: "Black Ops: Cold War"
        case .t10mod: "Black Ops 6"
        case .kronos: "Black Ops 7"
        case .iw8mod: "Modern Warfare (2019)"
        case .iw8x: "Modern Warfare (2019)"
        case .alterware: "Ghosts, Advanced Warfare"
        }
    }
    /// A game option that hurts the game on a Mac (shown on its page or row)
    var avoid: String? {
        switch self {
        case .bo2: "Turn off Depth of Field in the game to prevent slowdowns on Mac."
        case .iw5: "Requires the 32-bit version (not Steam's 64-bit update)."
        case .iw6x: "Keep Ambient Occlusion (SSAO) and Tessellation off in the game's options: on a Mac they freeze the GPU within minutes. Siliconium turns them off at every start."
        default: nil
        }
    }
    /// Release year (or game count on collection tiles), shown like an atomic number on the tile.
    var year: String {
        switch self {
        case .plutonium: "4"
        case .waw: "2008"
        case .bo1: "2010"
        case .bo2: "2012"
        case .iw5: "2011"
        case .iw4: "2009"
        case .ownFiles: "\(OwnGameTitle.catalog.count)"
        case .alterware: "–"
        case .bo3, .boiii: "2015"
        case .steam: "\(SteamTitle.catalog.count)"
        case .battlenet: "\(BattleNetTitle.catalog.count)"
        case .cod4x: "2007"
        case .iw6x: "2013"
        case .s1x: "2014"
        case .iw7mod: "2016"
        case .horizonmw: "2016"
        case .t9mod: "2020"
        case .t10mod: "2024"
        case .kronos: "2025"
        case .iw8mod, .iw8x: "2019"
        }
    }
    /// Who runs it, under the code on the game's tile.
    var client: String {
        switch self {
        case .plutonium, .waw, .bo1, .bo2, .iw5: "Plutonium"
        case .iw4: "IW4X"
        case .ownFiles: "Offline"
        case .bo3: "Steam"
        case .boiii: "Ezz"
        case .steam: "Steam"
        case .battlenet: "Battle.net"
        case .cod4x: "CoD4X"
        case .iw6x: "IW6X"
        case .s1x: "S1X Client"
        case .iw7mod: "IW7-Mod (CBServers)"
        case .horizonmw: "Horizon MW"
        case .t9mod: "T9-Mod"
        case .t10mod: "T10-Mod"
        case .kronos: "Kronos Launcher"
        case .iw8mod: "IW8-Mod"
        case .iw8x: "IW8x"
        case .alterware: "AlterWare"
        }
    }
    /// The client's name on the game's tile (it has room for one short word:
    /// "IW7-MOD (CBSERVERS)" was cut off)
    var tileClient: String {
        switch self {
        case .iw6x: "IW6X"
        case .s1x: "S1X"
        case .iw7mod: "CBServers"
        case .iw8mod: "IW8-Mod"
        case .iw8x: "IW8x"
        case .kronos: "Kronos"
        default: client
        }
    }
    var subtitle: String {
        switch self {
        case .plutonium: "World at War, Black Ops, Black Ops II and Modern Warfare 3"
        case .bo1: "Plutonium · Zombies, Campaign, Multiplayer"
        case .bo2: "Plutonium · Zombies, Multiplayer"
        case .iw5: "Plutonium · Multiplayer"
        case .iw4: "IW4X · Multiplayer"
        case .ownFiles: "Offline play from Windows folders or a PS2 disc image"
        case .bo3: "Native Mac game · community servers"
        case .boiii: "BOIII · Ezz community servers"
        case .waw: "Plutonium · Zombies, Campaign, Multiplayer"
        case .steam: "Install and play games through Steam for Windows"
        case .battlenet: "Battle.net for Windows · Black Ops 4, MW2 Remastered"
        case .cod4x: "CoD4X · Multiplayer"
        case .iw6x: "IW6X · Campaign, Multiplayer, Extinction"
        case .s1x: "S1X Client · Campaign, Multiplayer, Exo Zombies, Exo Survival"
        case .iw7mod: "IW7-Mod (CBServers) · Campaign, Multiplayer, Zombies, custom maps"
        case .horizonmw: "Horizon MW · Multiplayer"
        case .t9mod: "T9-Mod · Zombies"
        case .t10mod: "T10-Mod · Multiplayer"
        case .kronos: "Kronos Launcher · Campaign, Multiplayer, Zombies, Warzone"
        case .iw8mod: "IW8-Mod · 1.38 (MP + Warzone), 1.44 (Warzone), 1.64 / 1.67 (Warzone)"
        case .iw8x: "IW8x · Online Client"
        case .alterware: "AlterWare · not available on Apple silicon"
        }
    }
    var symbol: String {
        switch self {
        case .plutonium: "atom"
        case .bo1: "1.circle.fill"
        case .bo2: "2.circle.fill"
        case .iw5: "5.circle.fill"
        case .iw4: "flame.fill"
        case .ownFiles: "folder.fill"
        case .bo3: "3.circle.fill"
        case .boiii: "3.square.fill"
        case .waw: "4.circle.fill"
        case .steam: "cart.fill"
        case .battlenet: "bolt.horizontal.fill"
        case .cod4x: "scope"
        case .iw6x: "eye.fill"
        case .s1x: "bolt.fill"
        case .iw7mod: "sparkles"
        case .horizonmw: "globe"
        case .t9mod: "puzzlepiece.extension.fill"
        case .t10mod: "bolt.shield.fill"
        case .kronos: "play.rectangle.fill"
        case .iw8mod: "scope"
        case .iw8x: "globe"
        case .alterware: "info.circle"
        }
    }
    /// The short engine/element code shown in the sidebar's game badge.
    var badge: String {
        switch self {
        case .plutonium: "Pu"
        case .waw: "T4"
        case .bo1: "T5"
        case .bo2: "T6"
        case .iw5: "IW5"
        case .iw4: "IW4"
        case .ownFiles: "Own"
        case .alterware: "AW"
        case .bo3, .boiii: "T7"
        case .steam: "St"
        case .battlenet: "Bn"
        case .cod4x: "IW3"
        case .iw6x: "IW6"
        case .s1x: "S1"
        case .iw7mod: "IW7"
        case .horizonmw: "H1"
        case .t9mod: "T9"
        case .t10mod: "T10"
        case .kronos: "BO7"
        case .iw8mod: "IW8"
        case .iw8x: "8X"
        }
    }
    var colors: [Color] {
        switch self {
        case .plutonium: [Color(red: 0.50, green: 0.23, blue: 0.06), Color(red: 0.20, green: 0.10, blue: 0.05)]
        case .bo1: [Color(red: 0.20, green: 0.55, blue: 0.95), Color(red: 0.04, green: 0.12, blue: 0.35)]
        case .bo2: [Color(red: 0.92, green: 0.18, blue: 0.20), Color(red: 0.30, green: 0.04, blue: 0.06)]
        case .iw5: [Color(red: 0.42, green: 0.58, blue: 0.32), Color(red: 0.10, green: 0.16, blue: 0.08)]
        case .iw4: [Color(red: 0.96, green: 0.40, blue: 0.06), Color(red: 0.28, green: 0.05, blue: 0.01)]
        case .ownFiles: [Color(red: 0.30, green: 0.54, blue: 0.64), Color(red: 0.07, green: 0.13, blue: 0.18)]
        case .bo3, .boiii: [Color(red: 0.98, green: 0.52, blue: 0.10), Color(red: 0.35, green: 0.12, blue: 0.03)]
        case .waw: [Color(red: 0.62, green: 0.58, blue: 0.36), Color(red: 0.16, green: 0.15, blue: 0.08)]
        case .steam: [Color(red: 0.16, green: 0.47, blue: 0.80), Color(red: 0.05, green: 0.10, blue: 0.20)]
        case .battlenet: [Color(red: 0.00, green: 0.56, blue: 0.94), Color(red: 0.02, green: 0.09, blue: 0.22)]
        case .cod4x: [Color(red: 0.36, green: 0.50, blue: 0.30), Color(red: 0.08, green: 0.13, blue: 0.07)]
        case .iw6x: SteamTitle.ghostsColors
        case .s1x: [Color(red: 0.85, green: 0.70, blue: 0.25), Color(red: 0.22, green: 0.16, blue: 0.04)]
        case .iw7mod: [Color(red: 0.32, green: 0.46, blue: 0.62), Color(red: 0.06, green: 0.09, blue: 0.15)]
        case .horizonmw: [Color(red: 0.22, green: 0.58, blue: 0.44), Color(red: 0.05, green: 0.15, blue: 0.11)]
        case .t9mod: [Color(red: 0.78, green: 0.22, blue: 0.13), Color(red: 0.08, green: 0.18, blue: 0.25)]
        case .t10mod: [Color(red: 0.90, green: 0.42, blue: 0.10), Color(red: 0.14, green: 0.08, blue: 0.05)]
        case .kronos: [Color(red: 0.96, green: 0.36, blue: 0.08), Color(red: 0.14, green: 0.05, blue: 0.02)]
        case .iw8mod: [Color(red: 0.24, green: 0.44, blue: 0.56), Color(red: 0.05, green: 0.11, blue: 0.17)]
        case .iw8x: [Color(red: 0.14, green: 0.56, blue: 0.88), Color(red: 0.06, green: 0.12, blue: 0.34)]
        case .alterware: [Color(white: 0.36), Color(white: 0.12)]
        }
    }
    /// Keep Plutonium's orange highlight on the tile. The page uses the
    /// subdued pair above so the header stays dark.
    var tileColors: [Color] {
        if self == .plutonium {
            return [Color(.sRGB, red: 1, green: 104.0 / 255, blue: 0).opacity(0.92),
                    Color(red: 0.20, green: 0.20, blue: 0.23),
                    Color(.sRGB, white: 22.0 / 255)]
        }
        return [colors[0].opacity(0.92), colors[1]]
    }
    /// Settings key of the game folder.
    var folderKey: String? {
        switch self {
        case .waw: "WAW_DIR"
        case .bo1: "BO1_DIR"
        case .bo2: "BO2_DIR"
        case .iw5: "IW5_DIR"
        case .iw4: "IW4_DIR"
        case .boiii: "BOIII_DIR"
        case .cod4x: "COD4X_DIR"
        case .iw6x: "IW6X_DIR"
        case .s1x: "S1X_DIR"
        case .iw7mod: "IW7MOD_DIR"
        case .horizonmw: "HMW_DIR"
        case .iw8mod: "IW8MOD_DIR"
        case .iw8x: "IW8X_DIR"
        case .t9mod: "T9MOD_DIR"
        default: nil
        }
    }
    var usesEngine: Bool { self != .bo3 && self != .alterware && self != .iw8mod && self != .iw8x && self != .t10mod && self != .kronos }
    var plutoniumID: String? {
        switch self {
        case .waw: "t4"
        case .bo1: "t5"
        case .bo2: "t6"
        case .iw5: "iw5"
        default: nil
        }
    }
    var usesPlutonium: Bool { plutoniumID != nil }
    var modes: [PlayMode] {
        switch self {
        case .waw: [PlayMode(id: "zombies", title: "Campaign/Zombies", symbol: "figure.walk"),
                    PlayMode(id: "mp", title: "Multiplayer", symbol: "person.3.fill")]
        case .bo1: [PlayMode(id: "zombies", title: "Campaign/Zombies", symbol: "figure.walk"),
                    PlayMode(id: "mp", title: "Multiplayer", symbol: "person.3.fill")]
        case .bo2: [PlayMode(id: "mp", title: "Multiplayer", symbol: "person.3.fill"),
                    PlayMode(id: "zombies", title: "Zombies", symbol: "figure.walk")]
        case .iw5: [PlayMode(id: "mp", title: "Multiplayer", symbol: "person.3.fill")]
        case .iw4: [PlayMode(id: "play", title: "Play IW4X", symbol: "play.fill")]
        case .cod4x: [PlayMode(id: "play", title: "Play CoD4X", symbol: "play.fill")]
        case .iw6x: [PlayMode(id: "play", title: "Play via CB Launcher", symbol: "play.fill")]
        case .s1x: [PlayMode(id: "play", title: "Play via CB Launcher", symbol: "play.fill")]
        case .iw7mod: [PlayMode(id: "play", title: "Play via CB Launcher", symbol: "play.fill")]
        case .horizonmw: [PlayMode(id: "play", title: "Multiplayer", symbol: "person.3.fill")]
        case .iw8mod: [PlayMode(id: "warzone", title: "Warzone", symbol: "play.fill")]
        case .iw8x: [PlayMode(id: "play", title: "Open IW8x", symbol: "play.fill")]
        case .boiii: [PlayMode(id: "launcher", title: "Open BOIII", symbol: "play.fill")]
        default: []
        }
    }
}

/// A game of the Steam Library section (kit/steam.sh's catalog, same ids).
struct SteamTitle: Identifiable {
    let id: String
    let title: String
    let year: String
    let badge: String
    let colors: [Color]
    /// The Siliconium game that can play Steam's download of it today
    var linked: Game? = nil
    /// Steam's own copy can't be used by the linked game (why)
    var note: String? = nil
    /// A visible button that plays this download with the linked game's client
    /// (its label), besides the ⋯ menu's "Use this download in…"
    var linkedButton: String? = nil
    /// The game has a Steam Workshop (mods and maps)
    var workshop = false
    /// The game's Steam tools for making maps and mods (steam.sh tools: their
    /// name there, e.g. ModTools), downloaded only from their own button
    var tools: String? = nil
    /// Game options that break the game on a Mac (Siliconium turns them off at every start)
    var avoid: String? = nil
    /// A known problem on a Mac that Siliconium cannot fix yet (shown under Play)
    var known: String? = nil
    /// What Play starts (launch.sh steam <id>-<mode>): the part and its executable
    var modes: [Mode] = []
    struct Mode: Identifiable {
        let id: String       // sp | mp | zm
        let title: String
        let exe: String
        var symbol: String {
            switch id {
            case "mp": "person.3.fill"
            case "zm": "hand.raised.fill"
            case "kronos", "play": "play.fill"
            default: "figure.walk"
            }
        }
    }
    /// Community fixes the player can choose for this game (kit/tools/steam-mods.sh, same ids)
    var mods: [Mod] = []
    /// Black Ops 7 uses Kronos Depot Downloader + Kronos Launcher with GPTK 4
    var isBO7Kronos = false
    struct Mod: Identifiable {
        let id: String       // settings.conf STEAM_MOD_<GAME>=<id>
        let title: String
        let parts: String    // what it applies to, as the player sees it
        let about: String    // the ⓘ text
        let source: String   // its author's page
        let license: String
        var warning: String? = nil
        /// Not a fix: choosing it opens the linked game's tab (its own client)
        var opensLinked = false
    }

    /// One choice in the picker, one active fix per executable.
    static func modeRestriction(_ game: String, _ mode: String, fix: String?) -> String? {
        switch (game, mode, fix) {
        case ("cod1", "mp", "iwpad"):
            return "IW-Pad supports Campaign only. Choose COD1Plus + IW-Pad or None to play Multiplayer."
        case ("cod1", "sp", "cod1plus"):
            return "COD1Plus supports Multiplayer only. Choose COD1Plus + IW-Pad or None to play Campaign."
        default: return nil
        }
    }

    static func launchFix(_ game: String, _ mode: String, fix: String?) -> String? {
        guard game == "cod1", fix == "cod1plus_iwpad" else { return fix }
        return mode == "mp" ? "cod1plus" : "iwpad"
    }

    static let ghostsColors: [Color] = [Color(white: 0.47), Color(white: 0.15)]

    /// Call of Duty Multiplayer community client (github.com/cod1plus/client)
    static let cod1plus = Mod(id: "cod1plus", title: "COD1Plus (1.6X)", parts: "Multiplayer",
        about: "Community multiplayer client for Call of Duty (cod1plus / 1.6X by wsx): modern server browser, competitive 1.6X rulesets, in-game settings menu (Ctrl+M), widescreen & FOV fixes, automatic PAM/workshop downloads, and low-latency frame pacing. Siliconium checks github.com/cod1plus/client on every launch and automatically updates it whenever a new release is published (falling back to the cached version offline). Plays from an APFS clone in Siliconium's folder so your Call of Duty folder and Campaign stay completely untouched.",
        source: "https://github.com/cod1plus/client", license: "Open source (github.com/cod1plus/client)")

    /// Call of Duty (2003): COD1Plus (1.6X) for Multiplayer combined with IW-Pad for Campaign
    static let cod1plusIwPad = Mod(id: "cod1plus_iwpad", title: "COD1Plus + IW-Pad", parts: "Campaign & Multiplayer",
        about: "Campaign uses IW-Pad. Adjust the right stick under Options → Controls → Look. Multiplayer runs COD1Plus (1.6X) in a separate folder and uses your saved Campaign sensitivity, deadzone and invert settings. Press Ctrl+M for COD1Plus settings.",
        source: "https://github.com/cod1plus/client", license: "Open source / GPL-3.0 (wsx + GalvarinoDev)")

    /// Call of Duty 4 campaign fix (used in Steam Library and Your Own Game Files)
    static let iw3spmod = Mod(id: "iw3spmod", title: "IW3SP-MOD", parts: "Campaign",
        about: "The campaign with real controller support (analog sticks, console aim assist, controller button prompts and menus), no frame-rate cap, raw mouse input and many fixes. Siliconium downloads it from its author the first time (about 14 MB), keeps its updater off, and takes its files out of the game's folder when the game quits: the game's own files are never changed.",
        source: "https://gitea.com/JerryALT/iw3sp_mod", license: "GPL-3.0 (by JerryALT)")
    /// Black Ops II campaign client (used in Steam Library and Your Own Game Files)
    static let t6spmod = Mod(id: "t6spmod", title: "T6SP-Mod", parts: "Campaign",
        about: "Rattpak's campaign client: a developer console, unlocked settings (a field of view above 90), gamepad aim assist (pc_aim_assist 1) and its own autoexec config. On offline copies it also avoids Rosetta 2 data-breakpoint crashes in modified executables. Siliconium downloads it from its author the first time and takes its files out of the game's folder when the game quits: the game's own files are never changed.",
        source: "https://github.com/Rattpak/T6SP-Mod-Release", license: "Closed source: downloaded from its author, never shipped",
        warning: "Antivirus tools flag it because it injects a DLL into the game (that is how it works).")

    /// Classic, WaW, MW2 and MW3 campaigns: one fix for all supported titles
    static let iwPad = Mod(id: "iwpad", title: "IW-Pad", parts: "Campaign",
        about: "Real controller support for the campaign (analog sticks, console aim assist, Xbox/PlayStation button prompts, menu navigation, and sensitivity/deadzone settings under Options > Controls > Look) in place of Siliconium's keyboard-and-mouse controller mapping; keyboard and mouse keep working. Supports wired and Bluetooth controllers (Xbox, PlayStation, Nintendo Switch, 8BitDo, Logitech and generic XInput/DirectInput pads) on CoD1 (1.1/1.5), United Offensive (1.41), CoD2 (1.3), 64-bit/32-bit MW2 & MW3, and all 32-bit World at War Campaign & Zombies builds (1.0–1.7, Steam & Offline). Multiplayer uses its own input path. Siliconium downloads it from its GitHub release the first time and takes its files out of the game's folder when the game quits.",
        source: "https://github.com/GalvarinoDev/IW-Pad", license: "GPL-3.0 (by GalvarinoDev, universal x86/x64 controller adapter by Siliconium)")

    /// Modern Warfare 2 (2009) Steam: Modern Warfare 2 Enhanced (github.com/stxlvn/mw2_enhanced)
    static let mw2Enhanced = Mod(id: "mw2enhanced", title: "MW2 Enhanced", parts: "Campaign",
        about: "Modern Warfare 2 Enhanced by stxlvn: full two-player online and split-screen campaign co-op (with checkpoints, revives, markers and Steam invites), built-in gamepad support (with Xbox button prompts for Solo, Co-op and Split Screen via Wine XInput), developer console (~), cg_weaponFov, raw mouse input, ultrawide HUD/movie fitting, 64-bit audio reverb/EQ and mission bug fixes, Russian font fixes, borderless fullscreen, and optional DirectX 12 with Apple MetalFX upscaling (enable in MW2 Settings and import Apple GPTK 4). Siliconium automatically updates it from github.com/stxlvn/mw2_enhanced when Siliconium opens and before launch (SHA-256 verified), keeps your settings, co-op saves and compiled shader cache in Siliconium's folder, and removes temporary mod files when the game quits so Steam's files stay untouched.",
        source: "https://github.com/stxlvn/mw2_enhanced", license: "MIT / GPL-3.0-or-later (by stxlvn)")

    /// Modern Warfare 2 (2009) Steam: MW2 Enhanced combined with IW-Pad
    static let mw2EnhancedIwPad = Mod(id: "mw2enhanced_iwpad", title: "MW2 Enhanced + IW-Pad", parts: "Campaign",
        about: "Combines Modern Warfare 2 Enhanced (online co-op campaign, developer console, cg_weaponFov, raw mouse, ultrawide, 64-bit audio, mission fixes, and optional DirectX 12 with Apple MetalFX upscaling via MW2 Settings and Apple GPTK 4) with Siliconium's IW-Pad v0.1.3 for full controller support (automatic PlayStation/Xbox button glyphs, 6 button and 4 stick layouts, Siliconium Controller settings, console aim assist, rumble, menu navigation and Console HUD) in Solo Campaign and Online Co-op. Siliconium automatically disables MW2 Enhanced's conflicting solo-gamepad and text-width hooks (solopad=0, padwidth=0) so both work cleanly together, auto-updates MW2 Enhanced when Siliconium opens, persists the compiled shader cache, and removes all mod files on exit. For local two-player Split Screen with multiple controllers, choose standalone MW2 Enhanced.",
        source: "https://github.com/stxlvn/mw2_enhanced", license: "MIT / GPL-3.0 (stxlvn + GalvarinoDev)")

    /// The multiplayer community clients, each in its own tab (as Ezz's BOIII for
    /// Black Ops III): choosing one opens that tab, which plays this same Steam
    /// download when it has no game folder of its own
    static let iw4x = Mod(id: "iw4x", title: "IW4X", parts: "Multiplayer",
        about: "Not a fix: opens the IW4X tab, the community multiplayer client (dedicated servers, mods, its own server list) that plays this same Steam download when that tab has no game folder of its own. IW4X's launcher adds its own files next to the game's and keeps them up to date: its client, its maps and DLC (about 3 GB), and on the first start a copy of the game's maps converted for its client (about 4 GB, takes a while). Steam's own files are not changed.",
        source: "https://github.com/iw4x/launcher", license: "GPL-3.0", opensLinked: true)
    static let cod4x = Mod(id: "cod4x", title: "CoD4X", parts: "Multiplayer",
        about: "Not a fix: opens the CoD4X tab, the community multiplayer client (its own servers and server list, security and bug fixes, no PunkBuster) that plays this same Steam download when that tab has no game folder of its own. CoD4X needs its own copy of the 1.7 executable and its loader in place of two of the game's files, so it plays from a copy of this download in Siliconium's folder (made with APFS clones: it takes no extra disk space) and Steam's own files are never changed. Siliconium installs it from CoD4X's official releases; it keeps itself up to date.",
        source: "https://cod4x.ovh", license: "Free (CoD4X team; launcher and loader MIT)", opensLinked: true)
    /// Infinite Warfare: Play starts CBServers' IW7-Mod instead of the game as
    /// it is (launch.sh steam iw-sp with STEAM_MOD_IW=iw7mod = the IW7-Mod tab's
    /// Play on this download); None: Steam's game exactly as before
    static let iw7mod = Mod(id: "iw7mod", title: "IW7-Mod (CBServers)", parts: "Every mode",
        about: "Play starts IW7-Mod through CB Launcher. Sign in there for friends and invites. Campaign, Multiplayer, Zombies and custom maps use the same copy and saves as the IW7-Mod tab. Your Steam files stay untouched. Choose None to play the original game.",
        source: "https://github.com/CBServers/iw7-mod", license: "GPL-3.0 (CBServers' fork of AuroraMod's IW7-Mod)")
    /// Black Ops Cold War: T9-Mod opens its own client tab linked to whichever
    /// Cold War installation (Steam Library or Your Own Game Files) was linked first
    static let t9mod = Mod(id: "t9mod", title: "T9-Mod", parts: "Its own tab",
        about: "Not a fix: opens the Black Ops: Cold War (T9-Mod) tab, where T9-Mod Manager plays your linked Cold War folder (from Steam Library or Your Own Game Files, keeping whichever folder was linked first).",
        source: "https://github.com/FanaticSoftware/T9ModManager", license: "Downloaded from GitHub",
        warning: "Use mods only in solo or private Zombies matches. The developer warns that online use can result in an account ban.",
        opensLinked: true)
    /// Black Ops 6: T10-Mod direct launcher fix for Your Own Game Files (Multiplayer only, Nebula build)
    static let t10mod = Mod(id: "t10mod", title: "T10-Mod", parts: "Multiplayer",
        about: "Launches Call of Duty: Black Ops 6 Multiplayer directly via your own t10-mod.exe without Steam. Requires the Nebula Black Ops 6 build (supported builds: 1.0.1.19637111 Beta through 1.22.0.24145749 Season 6) and t10-mod.exe from the Nebula Discord server — place t10-mod.exe inside your Black Ops 6 folder (or ~/Library/Application Support/Siliconium/t10mod/t10-mod.exe). More information is available in the Siliconium Discord. Automatically enabled for full (>120 GB) Own Files builds; optional for Campaign-only (<60 GB) builds so existing Campaign installs stay untouched.",
        source: "https://github.com/sirdankdabs/siliconium", license: "Community client (user-supplied t10-mod.exe, not bundled)")
    static let catalog: [SteamTitle] = [
        .init(id: "cod1", title: "Call of Duty", year: "2003", badge: "CoD",
              colors: [Color(red: 0.55, green: 0.47, blue: 0.33), Color(red: 0.14, green: 0.11, blue: 0.07)],
              modes: [.init(id: "sp", title: "Campaign", exe: "CoDSP.exe"), .init(id: "mp", title: "Multiplayer", exe: "CoDMP.exe")],
              mods: [cod1plus, iwPad, cod1plusIwPad]),
        .init(id: "uo", title: "Call of Duty: United Offensive", year: "2004", badge: "UO",
              colors: [Color(red: 0.58, green: 0.36, blue: 0.24), Color(red: 0.15, green: 0.08, blue: 0.05)],
              modes: [.init(id: "sp", title: "Campaign", exe: "CoDUOSP.exe"), .init(id: "mp", title: "Multiplayer", exe: "CoDUOMP.exe")],
              mods: [iwPad]),
        .init(id: "cod2", title: "Call of Duty 2", year: "2005", badge: "CoD2",
              colors: [Color(red: 0.50, green: 0.52, blue: 0.48), Color(red: 0.12, green: 0.13, blue: 0.12)],
              modes: [.init(id: "sp", title: "Campaign", exe: "CoD2SP_s.exe"), .init(id: "mp", title: "Multiplayer", exe: "CoD2MP_s.exe")],
              mods: [iwPad]),
        .init(id: "cod4", title: "Call of Duty 4: Modern Warfare", year: "2007", badge: "IW3",
              colors: [Color(red: 0.36, green: 0.50, blue: 0.30), Color(red: 0.08, green: 0.13, blue: 0.07)],
              linked: .cod4x,
              modes: [.init(id: "sp", title: "Campaign", exe: "iw3sp.exe"), .init(id: "mp", title: "Multiplayer", exe: "iw3mp.exe")],
              mods: [iw3spmod, cod4x]),
        .init(id: "waw", title: "World at War", year: "2008", badge: "T4",
              colors: Game.waw.colors, linked: .waw,
              modes: [.init(id: "sp", title: "Campaign & Zombies", exe: "CoDWaW.exe"), .init(id: "mp", title: "Multiplayer", exe: "CoDWaWmp.exe")],
              mods: [iwPad, .init(id: "t4me", title: "T4Me", parts: "Campaign & Zombies",
                           about: "T4M Enhanced: higher engine limits (fewer missing textures and crashes with big maps and mods), an unlocked field of view, controller navigation in menus and gamepad auto-aim, and a HUD-scale fix. Drawing stays on Siliconium's own DXVK and audio on the game's own; it never patches the game's executable. Siliconium downloads it from its GitHub release the first time and takes its files out of the game's folder when the game quits.",
                           source: "https://github.com/JBShady/T4M-Enhanced", license: "No licence: downloaded from its author, never shipped")]),
        .init(id: "mw2", title: "Modern Warfare 2", year: "2009", badge: "IW4",
              colors: Game.iw4.colors, linked: .iw4,
              known: "Known issue: the cutscene videos sometimes show colored blocks for a moment. Gameplay is not affected.",
              modes: [.init(id: "sp", title: "Campaign", exe: "iw4sp.exe"), .init(id: "mp", title: "Multiplayer", exe: "iw4mp.exe")],
              mods: [iwPad, mw2Enhanced, mw2EnhancedIwPad, iw4x]),
        .init(id: "bo1", title: "Black Ops", year: "2010", badge: "T5",
              colors: Game.bo1.colors, linked: .bo1,
              modes: [.init(id: "sp", title: "Campaign & Zombies", exe: "BlackOps.exe"), .init(id: "mp", title: "Multiplayer", exe: "BlackOpsMP.exe")]),
        .init(id: "mw3", title: "Modern Warfare 3", year: "2011", badge: "IW5",
              colors: Game.iw5.colors,
              note: "Steam's Modern Warfare 3 is the 64-bit update; Plutonium needs the 32-bit game.",
              known: "Known issue: the cutscene videos sometimes show colored blocks for a moment. Gameplay is not affected.",
              modes: [.init(id: "sp", title: "Campaign", exe: "iw5sp.exe"), .init(id: "mp", title: "Multiplayer", exe: "iw5mp.exe")],
              mods: [iwPad]),
        .init(id: "bo2", title: "Black Ops II", year: "2012", badge: "T6",
              colors: Game.bo2.colors, linked: .bo2,
              avoid: "Turn off Depth of Field in the game to prevent slowdowns on Mac.",
              modes: [.init(id: "sp", title: "Campaign", exe: "t6sp.exe"), .init(id: "mp", title: "Multiplayer", exe: "t6mp.exe"), .init(id: "zm", title: "Zombies", exe: "t6zm.exe")],
              mods: [t6spmod]),
        .init(id: "ghosts", title: "Ghosts", year: "2013", badge: "IW6",
              colors: ghostsColors,
              avoid: "Keep Ambient Occlusion (SSAO) and Tessellation off in the game's options: on a Mac they freeze the GPU within minutes. Siliconium turns them off at every start.",
              modes: [.init(id: "sp", title: "Campaign", exe: "iw6sp64_ship.exe"), .init(id: "mp", title: "Multiplayer", exe: "iw6mp64_ship.exe")]),
        .init(id: "aw", title: "Advanced Warfare", year: "2014", badge: "S1",
              colors: [Color(red: 0.85, green: 0.70, blue: 0.25), Color(red: 0.22, green: 0.16, blue: 0.04)],
              known: "Entering a mission takes a while: after its intro video the game preloads its shaders (about 1-2 minutes). The first time is longer while Siliconium builds its shader cache; later loads are faster.",
              modes: [.init(id: "sp", title: "Campaign", exe: "s1_sp64_ship.exe"), .init(id: "mp", title: "Multiplayer", exe: "s1_mp64_ship.exe")]),
        .init(id: "bo3", title: "Black Ops III", year: "2015", badge: "T7",
              colors: Game.boiii.colors, linked: .boiii, linkedButton: "Play with BOIII", workshop: true, tools: "ModTools",
              modes: [.init(id: "sp", title: "Play", exe: "BlackOps3.exe")],
              mods: [.init(id: "cleanops", title: "Clean Ops", parts: "Every mode",
                           about: "The community patch for Black Ops III's Multiplayer: protection against exploits, crashes and remote attacks, its own cheater blacklist (listed players are kicked from lobbies with a Clean Ops player), peer-to-peer hosting with its own server browser and lobby tools, and an in-game menu that opens by itself when the game starts. That menu's key is Insert, which Mac keyboards lack: choose End (fn+→ on a Mac keyboard) as its Menu Hotkey there, once. It loads in every mode, and in the map tests the Mod Tools start. It updates itself from its author's GitHub when the game starts; Siliconium keeps its newest copy and its settings for the next game. Siliconium downloads it from its author the first time and takes it out of the game's folder when the game quits: the game's own files are never changed.",
                           source: "https://cleanops.dev", license: "Closed source: downloaded from its author, never shipped",
                           warning: "Closed source and packed, so antivirus tools may flag it. At every start it sends your Steam ID and IP address to its own server, and shares your IP with other Clean Ops players when you host."),
                     .init(id: "t7patch", title: "T7 Patch", parts: "Every mode",
                           about: "Scroptss’s update of shiversoftdev’s patch adds network and crash fixes to Steam BO3. Play checks GitHub for new stable releases. Siliconium enables the patch’s friends-only option by default. After the first game, use Show T7 Patch Settings to change your name or network password.",
                           source: "https://github.com/Scroptss/T7Patch", license: "Downloaded from GitHub",
                           warning: "Experimental on Wine. Steam may install DirectX the first time you play. If BO3 crashes and exits during startup, Siliconium can retry once with T7 Patch. Mod Tools and BOIII run separately."),
                     .init(id: "boiii", title: "Ezz (BOIII)", parts: "Its own tab",
                           about: "Not a fix: opens the Black Ops III tab, where Ezz's BOIII client plays this same Steam download.",
                           source: "https://github.com/Ezz-lol/boiii-free", license: "GPL-3.0", opensLinked: true)]),
        .init(id: "iw", title: "Infinite Warfare", year: "2016", badge: "IW7",
              colors: Game.iw7mod.colors, linked: .iw7mod,
              known: "The first start prepares the game's shaders once (\"Preloading Shaders\", a few minutes). Later starts reach the menu in seconds.",
              modes: [.init(id: "sp", title: "Play", exe: "iw7_ship.exe")],
              mods: [iw7mod]),
        .init(id: "mwr", title: "Call of Duty: Modern Warfare Remastered", year: "2016", badge: "H1",
              colors: Game.horizonmw.colors, linked: .horizonmw, linkedButton: "Play with Horizon MW",
              known: "Shader preloading starts off for faster launch; turn on \"Preload shaders during loading\" in Settings if you see missing shaders or pop-in. For active community servers, use Play with Horizon MW (your Steam files stay untouched).",
              modes: [.init(id: "sp", title: "Campaign", exe: "h1_sp64_ship.exe"), .init(id: "mp", title: "Multiplayer", exe: "h1_mp64_ship.exe")]),
        .init(id: "wwii", title: "WWII", year: "2017", badge: "S2",
              colors: [Color(red: 0.62, green: 0.55, blue: 0.36), Color(red: 0.16, green: 0.14, blue: 0.08)],
              known: "Loading a campaign mission takes about 2-3 minutes. The first time Multiplayer or Nazi Zombies opens, Activision's license appears in the game.",
              modes: [.init(id: "sp", title: "Campaign", exe: "s2_sp64_ship.exe"), .init(id: "mp", title: "Multiplayer", exe: "s2_mp64_ship.exe"), .init(id: "zm", title: "Nazi Zombies", exe: "s2_mp64_ship.exe")]),
        .init(id: "mw19", title: "Call of Duty: Modern Warfare", year: "2019", badge: "MW19",
              colors: [Color(red: 0.22, green: 0.48, blue: 0.62), Color(red: 0.04, green: 0.10, blue: 0.16)],
              avoid: "Online anti-cheat risk: running Ricochet under Wine on macOS is unsupported and can trigger shadowbans or account bans. Steam mode keeps game memory unmodified by default, but test with a secondary account first.",
              known: "Requires macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout in an isolated Wine prefix with Ricochet driver hosting and shaders. Let shaders finish installing on the menu, and choose No if asked for optimal settings.",
              modes: [.init(id: "play", title: "Play", exe: "ModernWarfare.exe")]),
        .init(id: "coldwar", title: "Call of Duty: Black Ops Cold War", year: "2020", badge: "T9",
              colors: Game.t9mod.colors, linked: .t9mod,
              note: "First launch compiles Metal shaders for a few minutes and may appear frozen—please wait for it to finish. Later launches open much faster once cached.",
              avoid: "Online anti-cheat risk: running Black Ops Cold War online under Wine or CrossArchitecture on macOS is unsupported by Activision and carries a real risk of shadowbans or account bans. Test with a secondary account first.",
              known: "Uses Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal 4 on macOS 27+ with Siliconium's Cold War compatibility patches, MetalFX (DLSS), Reflex Sleep pacing, Direct scanout, and an isolated Wine prefix. Choose No if asked for optimal settings.",
              modes: [.init(id: "play", title: "Play", exe: "BlackOpsColdWar.exe")],
              mods: [t9mod]),
        .init(id: "bo7", title: "Call of Duty: Black Ops 7", year: "2025", badge: "BO7",
              colors: [Color(red: 0.96, green: 0.36, blue: 0.08), Color(red: 0.14, green: 0.05, blue: 0.02)],
              known: "Requires macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal 4. Adjust MetalFX and native Metal 4 frame generation in Settings.",
              modes: [.init(id: "kronos", title: "Play", exe: "cod25-cod.exe")],
              isBO7Kronos: true),
    ]
}

/// Detected Black Ops 6 build classification matching `kit/bo6.sh detect`.
enum BO6BuildKind: String, Equatable, Sendable {
    case none
    case campaign
    case full
    case steam
}

/// Modular Kronos Depot Downloader packs for Call of Duty: Black Ops 7 (AppID 1938090).
struct BO7Pack: Identifiable, Equatable {
    let id: String          // everything | zombies | multiplayer | campaign | warzone
    let title: String
    let subtitle: String
    let symbol: String
    let depotCount: Int

    static let everything = BO7Pack(
        id: "everything",
        title: "Download Everything",
        subtitle: "Warzone + Campaign + Multiplayer + Zombies",
        symbol: "square.stack.3d.up.fill",
        depotCount: 16
    )

    static let corePacks: [BO7Pack] = [
        BO7Pack(id: "zombies", title: "Zombies", subtitle: "Round-based Zombies mode", symbol: "hand.raised.fill", depotCount: 5),
        BO7Pack(id: "multiplayer", title: "Multiplayer", subtitle: "Multiplayer maps & modes", symbol: "person.3.fill", depotCount: 5),
        BO7Pack(id: "campaign", title: "Campaign", subtitle: "Single-player / Co-op Campaign", symbol: "figure.walk", depotCount: 5),
        BO7Pack(id: "warzone", title: "Warzone", subtitle: "Warzone base content", symbol: "scope", depotCount: 1),
    ]
}

/// Extra language depot packs from Kronos Depot Downloader (install_EXTRA LANGS.bat).
struct BO7Language: Identifiable, Equatable {
    let id: String          // matches bo7-depot.py LANGUAGES keys
    let title: String

    static let all: [BO7Language] = [
        .init(id: "italian", title: "Italian"),
        .init(id: "spanish_eu", title: "Spanish (EU)"),
        .init(id: "spanish_latam", title: "Spanish (LATAM)"),
        .init(id: "french", title: "French"),
        .init(id: "german", title: "German"),
        .init(id: "polish", title: "Polish"),
        .init(id: "portuguese_br", title: "Portuguese (BR)"),
        .init(id: "russian", title: "Russian"),
        .init(id: "arabic", title: "Arabic"),
        .init(id: "korean", title: "Korean"),
        .init(id: "japanese", title: "Japanese"),
        .init(id: "chinese_simplified", title: "Chinese (Simplified)"),
        .init(id: "chinese_traditional", title: "Chinese (Traditional)"),
        .init(id: "thai", title: "Thai"),
    ]
}

/// A game of the Battle.net section (kit/tools/battlenet-games.sh's catalog, same ids).
struct BattleNetTitle: Identifiable {
    let id: String
    let title: String
    let year: String
    let badge: String
    let colors: [Color]
    /// Its executable (the window Siliconium waits for)
    let exe: String
    /// What Play starts, as the player sees it
    let modes: String
    /// A known problem on a Mac that Siliconium cannot fix yet (shown under Play)
    var known: String? = nil
    /// Community fixes the player can choose (kit/tools/steam-mods.sh, same ids;
    /// settings.conf STEAM_MOD_<GAME>=<id>, as the Steam Library's)
    var mods: [SteamTitle.Mod] = []

    /// Black Ops 4: Project-BO4's Shield (offline client)
    static let shield = SteamTitle.Mod(id: "shield", title: "Shield (Project-BO4)", parts: "Every mode",
        about: "Project-BO4's Shield, the community client for Black Ops 4: its built-in Demonware server emulator plays the game without Battle.net's online services (Zombies, Multiplayer and Blackout, offline), with an in-game console and GSC and Lua mods (in the game folder's project-bo4/mods). With it, Play starts the game directly, not through Battle.net; Battle.net must have started the game once before (it downloads the files Shield needs). Siliconium uses Build R2, the community's update for the game's current version (project-bo4's own release closes the current game), downloads it from GitHub the first time and takes it out of the game's folder when the game quits, with Shield's own settings and log: the game's own files are never changed. Your progress with Shield is a separate offline profile.",
        source: "https://github.com/project-bo4/shield-development", license: "GPL-3.0 (project-bo4; Build R2 by Scroptss)",
        warning: "Unofficial: a community client, not Activision's or Blizzard's. Build R2 comes from a fork whose update project-bo4 has not merged yet.")

    /// Modern Warfare 2 Campaign Remastered: H2-Mod (offline client without Battle.net)
    static let h2mod = SteamTitle.Mod(id: "h2mod", title: "H2-Mod (Offline)", parts: "Campaign",
        about: "Plays your Battle.net Modern Warfare 2 Remastered install offline via H2-Mod (h2-mod.exe -singleplayer) without starting Battle.net: adds FOV slider, developer console, and offline launch with Siliconium's Apple silicon TLS fix. Runs from a zero-space symlink folder in Siliconium's mods directory so Battle.net's own files stay completely untouched.",
        source: "https://github.com/alicealys/h2-mod", license: "GPL-3.0 (alicealys / H2-Mod)")

    static let catalog: [BattleNetTitle] = [
        .init(id: "bo4", title: "Black Ops 4", year: "2018", badge: "T8",
              colors: [Color(red: 0.95, green: 0.42, blue: 0.12), Color(red: 0.26, green: 0.08, blue: 0.03)],
              exe: "BlackOps4.exe", modes: "Zombies, Multiplayer, Blackout", mods: [shield]),
        .init(id: "mw2r", title: "Modern Warfare 2 Remastered", year: "2020", badge: "H2",
              colors: [Color(red: 0.88, green: 0.48, blue: 0.18), Color(red: 0.24, green: 0.10, blue: 0.03)],
              exe: "MW2CR.exe", modes: "Campaign · Battle.net exclusive on PC",
              known: "Choose H2-Mod in the fix menu for offline play. Complete the campaign and language downloads in Battle.net and launch H2-Mod once while connected.",
              mods: [h2mod]),
    ]
}

/// Windows game folders and the Call of Duty 3 PS2 disc under Your Own Game Files.
struct OwnGameTitle: Identifiable {
    let id: String
    let title: String
    let year: String
    let badge: String
    let colors: [Color]
    let folderKey: String       // settings.conf OWN_<ID>_DIR or OWN_COD3_ISO
    var legacyFolderKey: String? = nil
    var altExes: [String] = []  // optional alternative executable names in retail/offline copies
    var avoid: String? = nil
    var known: String? = nil
    let mode: SteamTitle.Mode
    // CoD 1 offers Campaign + Multiplayer; Modern Warfare III offers Campaign + MP / Zombies.
    // Remastered has a separate Horizon MW action and MW2019 uses Play.
    var additionalModes: [SteamTitle.Mode] {
        if id == "cod1" {
            return SteamTitle.catalog.first { $0.id == id }?.modes.filter { $0.id == "mp" } ?? []
        }
        if id == "mwiii" {
            return [.init(id: "mp", title: "MP / Zombies", exe: "cod23-cod.exe")]
        }
        return []
    }
    var mods: [SteamTitle.Mod] = []
    /// Default fix when the player has not explicitly chosen one (nil = None)
    var defaultModId: String? = nil

    static let mwiiCampaignExes = [
        "sp22/sp22-cod.exe", "sp22-cod.exe",
        "_retail_/sp22/sp22-cod.exe", "_retail_/sp22-cod.exe",
    ]
    static let mwiiWrapperFolderNames = [
        "Call of Duty - Modern Warfare II",
        "Call of Duty Modern Warfare II",
    ]
    static let mwiiiCampaignExes = [
        "sp23/sp23-cod.exe", "sp23-cod.exe",
        "_retail_/sp23/sp23-cod.exe", "_retail_/sp23-cod.exe",
    ]
    static let mwiiiMPZombiesExes = [
        "cod23-cod.exe", "cod23/cod23-cod.exe",
        "_retail_/cod23-cod.exe", "_retail_/cod23/cod23-cod.exe",
        "cod.exe", "_retail_/cod.exe",
    ]
    static let mwiiiWrapperFolderNames = [
        "Call of Duty - Modern Warfare III",
        "Call of Duty Modern Warfare III",
    ]
    static let vanguardWrapperFolderNames = [
        "CODV",
        "Call of Duty - Vanguard",
        "Call of Duty Vanguard",
    ]

    var candidateExes: [String] { [mode.exe] + altExes }

    func candidateExes(forMode modeId: String) -> [String] {
        if id == "mwii" {
            return Self.mwiiCampaignExes
        }
        if id == "mwiii" {
            if modeId == "sp" { return Self.mwiiiCampaignExes }
            if modeId == "mp" { return Self.mwiiiMPZombiesExes }
        }
        if modeId == mode.id { return candidateExes }
        if let extra = additionalModes.first(where: { $0.id == modeId }) { return [extra.exe] }
        return candidateExes
    }

    static let catalog: [OwnGameTitle] = [
        .init(id: "cod1", title: "Call of Duty", year: "2003", badge: "CoD",
              colors: [Color(red: 0.55, green: 0.47, blue: 0.33), Color(red: 0.14, green: 0.11, blue: 0.07)],
              folderKey: "OWN_COD1_DIR",
              mode: .init(id: "sp", title: "Campaign", exe: "CoDSP.exe"),
              mods: [SteamTitle.cod1plus, SteamTitle.iwPad, SteamTitle.cod1plusIwPad]),
        .init(id: "uo", title: "Call of Duty: United Offensive", year: "2004", badge: "UO",
              colors: [Color(red: 0.58, green: 0.36, blue: 0.24), Color(red: 0.15, green: 0.08, blue: 0.05)],
              folderKey: "OWN_UO_DIR",
              mode: .init(id: "sp", title: "Campaign", exe: "CoDUOSP.exe"),
              mods: [SteamTitle.iwPad]),
        .init(id: "cod2", title: "Call of Duty 2", year: "2005", badge: "CoD2",
              colors: [Color(red: 0.50, green: 0.52, blue: 0.48), Color(red: 0.12, green: 0.13, blue: 0.12)],
              folderKey: "OWN_COD2_DIR", altExes: ["CoD2SP.exe"],
              mode: .init(id: "sp", title: "Campaign", exe: "CoD2SP_s.exe"),
              mods: [SteamTitle.iwPad]),
        .init(id: "cod3", title: "Call of Duty 3 (PS2)", year: "2006", badge: "CoD3",
              colors: [Color(red: 0.23, green: 0.45, blue: 0.62), Color(red: 0.07, green: 0.14, blue: 0.25)],
              folderKey: "OWN_COD3_ISO",
              mode: .init(id: "sp", title: "Campaign", exe: "Call of Duty 3 (USA).iso")),
        .init(id: "cod4", title: "Call of Duty 4: Modern Warfare", year: "2007", badge: "IW3",
              colors: [Color(red: 0.36, green: 0.50, blue: 0.30), Color(red: 0.08, green: 0.13, blue: 0.07)],
              folderKey: "OWN_COD4_DIR",
              mode: .init(id: "sp", title: "Campaign", exe: "iw3sp.exe"),
              mods: [SteamTitle.iw3spmod]),
        .init(id: "waw", title: "World at War", year: "2008", badge: "T4",
              colors: Game.waw.colors,
              folderKey: "OWN_WAW_DIR",
              mode: .init(id: "sp", title: "Campaign", exe: "CoDWaW.exe"),
              mods: [SteamTitle.iwPad]),
        .init(id: "mw2", title: "Modern Warfare 2", year: "2009", badge: "IW4",
              colors: Game.iw4.colors,
              folderKey: "OWN_MW2_DIR",
              known: "Known issue: the cutscene videos sometimes show colored blocks for a moment. Gameplay is not affected.",
              mode: .init(id: "sp", title: "Campaign", exe: "iw4sp.exe"),
              mods: [SteamTitle.iwPad]),
        .init(id: "mw3", title: "Modern Warfare 3", year: "2011", badge: "IW5",
              colors: Game.iw5.colors,
              folderKey: "OWN_MW3_DIR",
              known: "Known issue: the cutscene videos sometimes show colored blocks for a moment. Gameplay is not affected.",
              mode: .init(id: "sp", title: "Campaign", exe: "iw5sp.exe"),
              mods: [SteamTitle.iwPad]),
        .init(id: "bo2", title: "Black Ops II", year: "2012", badge: "T6",
              colors: Game.bo2.colors,
              folderKey: "OWN_BO2_DIR",
              avoid: "Turn off Depth of Field in the game to prevent slowdowns on Mac.",
              mode: .init(id: "sp", title: "Campaign", exe: "t6sp.exe"),
              mods: [SteamTitle.t6spmod], defaultModId: "t6spmod"),
        .init(id: "ghosts", title: "Ghosts", year: "2013", badge: "IW6",
              colors: SteamTitle.ghostsColors,
              folderKey: "OWN_GHOSTS_DIR", legacyFolderKey: "IW6_DIR",
              avoid: "Keep Ambient Occlusion (SSAO) and Tessellation off in the game's options: on a Mac they freeze the GPU within minutes. Siliconium turns them off at every start.",
              mode: .init(id: "sp", title: "Campaign", exe: "iw6sp64_ship.exe")),
        .init(id: "aw", title: "Advanced Warfare", year: "2014", badge: "S1",
              colors: [Color(red: 0.85, green: 0.70, blue: 0.25), Color(red: 0.22, green: 0.16, blue: 0.04)],
              folderKey: "OWN_AW_DIR",
              known: "Entering a mission takes a while: after its intro video the game preloads its shaders (about 1-2 minutes). The first time is longer while Siliconium builds its shader cache; later loads are faster.",
              mode: .init(id: "sp", title: "Campaign", exe: "s1_sp64_ship.exe")),
        .init(id: "mwr", title: "Call of Duty 4: Modern Warfare Remastered", year: "2016", badge: "H1",
              colors: Game.horizonmw.colors,
              folderKey: "OWN_MWR_DIR",
              known: "Shader preloading starts off for faster launch; turn on \"Preload shaders during loading\" in Settings if you see missing shaders or pop-in. Multiplayer plays through Horizon MW.",
              mode: .init(id: "sp", title: "Campaign", exe: "h1_sp64_ship.exe")),
        .init(id: "wwii", title: "WWII", year: "2017", badge: "S2",
              colors: [Color(red: 0.62, green: 0.55, blue: 0.36), Color(red: 0.16, green: 0.14, blue: 0.08)],
              folderKey: "OWN_WWII_DIR",
              known: "Loading a campaign mission takes about 2-3 minutes.",
              mode: .init(id: "sp", title: "Campaign", exe: "s2_sp64_ship.exe")),
        .init(id: "mw19", title: "Call of Duty: Modern Warfare", year: "2019", badge: "MW19",
              colors: [Color(red: 0.22, green: 0.48, blue: 0.62), Color(red: 0.04, green: 0.10, blue: 0.16)],
              folderKey: "OWN_MW19_DIR",
              known: "Choose Campaign or Multiplayer in the game. In Local Games, create a local game before opening Weapons.",
              mode: .init(id: "play", title: "Play", exe: "ModernWarfare.exe")),
        .init(id: "mw2r", title: "Modern Warfare 2 Remastered", year: "2020", badge: "H2",
              colors: [Color(red: 0.88, green: 0.48, blue: 0.18), Color(red: 0.24, green: 0.10, blue: 0.03)],
              folderKey: "OWN_MW2R_DIR", altExes: ["h2_sp64_bnet_ship.exe"],
              known: "The first launch downloads H2-Mod and its data. Keep the full campaign and your selected language on this Mac to play offline.",
              mode: .init(id: "sp", title: "Campaign", exe: "MW2CR.exe")),
        .init(id: "coldwar", title: "Black Ops: Cold War", year: "2020", badge: "T9",
              colors: Game.t9mod.colors,
              folderKey: "OWN_COLDWAR_DIR",
              known: "First launch compiles Metal shaders for a few minutes and may appear frozen—please wait for it to finish; later launches open much faster once cached. Choose T9-Mod in the fix menu to open the T9-Mod tab and play with T9-Mod Manager.",
              mode: .init(id: "play", title: "Play", exe: "BlackOpsColdWar.exe"),
              mods: [SteamTitle.t9mod]),
        .init(id: "vanguard", title: "Call of Duty: Vanguard", year: "2021", badge: "VG",
              colors: [Color(red: 0.72, green: 0.34, blue: 0.18), Color(red: 0.16, green: 0.08, blue: 0.05)],
              folderKey: "OWN_VANGUARD_DIR",
              altExes: ["Call of Duty/Vanguard.exe", "_retail_/Vanguard.exe"],
              known: "Launches Campaign, Multiplayer, and Zombies via Vanguard.exe on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout.",
              mode: .init(id: "play", title: "Play", exe: "Vanguard.exe")),
        .init(id: "mwii", title: "Call of Duty: Modern Warfare II", year: "2022", badge: "MWII",
              colors: [Color(red: 0.16, green: 0.62, blue: 0.44), Color(red: 0.04, green: 0.15, blue: 0.11)],
              folderKey: "OWN_MWII_DIR",
              altExes: ["sp22-cod.exe", "_retail_/sp22/sp22-cod.exe", "_retail_/sp22-cod.exe"],
              known: "Launches Campaign (sp22-cod.exe) on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout.",
              mode: .init(id: "sp", title: "Campaign", exe: "sp22/sp22-cod.exe")),
        .init(id: "mwiii", title: "Call of Duty: Modern Warfare III", year: "2023", badge: "MWIII",
              colors: [Color(red: 0.84, green: 0.20, blue: 0.22), Color(red: 0.18, green: 0.04, blue: 0.05)],
              folderKey: "OWN_MWIII_DIR",
              altExes: ["sp23-cod.exe", "cod23-cod.exe", "cod23/cod23-cod.exe", "cod.exe",
                        "_retail_/sp23/sp23-cod.exe", "_retail_/sp23-cod.exe",
                        "_retail_/cod23-cod.exe", "_retail_/cod23/cod23-cod.exe", "_retail_/cod.exe"],
              known: "Supports Campaign (sp23-cod.exe) and Multiplayer / Zombies (cod23-cod.exe) on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout.",
              mode: .init(id: "sp", title: "Campaign", exe: "sp23/sp23-cod.exe")),
        .init(id: "bo6", title: "Call of Duty: Black Ops 6", year: "2024", badge: "BO6",
              colors: [Color(red: 0.90, green: 0.42, blue: 0.10), Color(red: 0.14, green: 0.08, blue: 0.05)],
              folderKey: "OWN_BO6_DIR",
              altExes: ["sp24-cod.exe", "cod-cod24.exe", "cod24-cod.exe", "mp24-cod.exe",
                        "cod.exe", "t10-mod.exe", "cod24/cod24-cod.exe", "cod24/mp24-cod.exe"],
              known: "Startup unpacking and shader compilation can take a few minutes. Campaign-only builds (<60 GB) launch directly via sp24-cod.exe; full builds (>120 GB) automatically use T10-Mod.",
              mode: .init(id: "play", title: "Play", exe: "sp24/sp24-cod.exe"),
              mods: [SteamTitle.t10mod]),
        .init(id: "mw4", title: "Call of Duty: Modern Warfare 4", year: "2026", badge: "MW4",
              colors: [Color(red: 0.36, green: 0.72, blue: 0.42), Color(red: 0.05, green: 0.14, blue: 0.08)],
              folderKey: "OWN_MW4_DIR", altExes: ["sp26-cod.exe"],
              known: "Startup can take a few minutes. In MAYHEM, the default dialogue keys are 3, 4 and 5 from top to bottom.",
              mode: .init(id: "sp", title: "Campaign", exe: "sp26/sp26-cod.exe")),
    ]
}

struct PlayMode: Identifiable {
    let id: String      // launch.sh mode
    let title: String
    let symbol: String
}

// MARK: - Modern Warfare (2019) and IW8-Mod

enum IW8BuildFamily: Equatable {
    case v138, v144, v164, v167, other, unknown

    var isPreCaldera: Bool { self == .v138 || self == .v144 }
}

enum IW8ManifestState: Equatable {
    case dotted
    case undotted
    case conflict
    case symlink
    case invalid
    case missing
}

struct IW8BuildInfo: Equatable {
    let family: IW8BuildFamily
    let version: String?
    let manifestState: IW8ManifestState
    let buildKey: String?
    let hasBuildConfig: Bool

    static let missing = IW8BuildInfo(family: .unknown, version: nil, manifestState: .missing,
                                      buildKey: nil, hasBuildConfig: false)

    var isVerdansk: Bool { family == .v144 }
    var isV138: Bool { family == .v138 }
    var isKnownBuild: Bool {
        switch family {
        case .v138, .v144, .v164, .v167: return true
        case .other, .unknown: return false
        }
    }
}

enum IW8DiscordDLLState: Equatable {
    case absent
    case themida
    case knownGood
    case unknown
    case invalid
}

enum IW8FolderError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

/// Metadata and validation for user-supplied third-party game clients that
/// Siliconium never bundles (BO6 T10-Mod, MW2019 IW8-Mod, MW2019 IW8x, BO7 Kronos).
enum UserClientRequirement: String, CaseIterable, Identifiable, Sendable {
    case t10Mod
    case iw8Mod
    case iw8x
    case kronos

    nonisolated static let siliconiumDiscordURLString = "https://discord.gg/4hpEXFqvNR"
    nonisolated static let siliconiumDiscordURL = URL(string: siliconiumDiscordURLString)!

    var id: String { rawValue }

    var game: Game {
        switch self {
        case .t10Mod: return .t10mod
        case .iw8Mod: return .iw8mod
        case .iw8x: return .iw8x
        case .kronos: return .kronos
        }
    }

    var gameTitle: String {
        switch self {
        case .t10Mod: return "Call of Duty: Black Ops 6"
        case .iw8Mod, .iw8x: return "Modern Warfare (2019)"
        case .kronos: return "Call of Duty: Black Ops 7"
        }
    }

    var clientTitle: String {
        switch self {
        case .t10Mod: return "T10-Mod"
        case .iw8Mod: return "IW8-Mod"
        case .iw8x: return "IW8x"
        case .kronos: return "Kronos Launcher"
        }
    }

    var filename: String {
        switch self {
        case .t10Mod: return "t10-mod.exe"
        case .iw8Mod: return "iw8-mod.exe"
        case .iw8x: return "IW8x.msi"
        case .kronos: return "KronosLauncher.exe"
        }
    }

    var fileExtension: String {
        switch self {
        case .iw8x: return "msi"
        case .t10Mod, .iw8Mod, .kronos: return "exe"
        }
    }

    var sharedSubdir: String {
        switch self {
        case .t10Mod: return "t10mod"
        case .iw8Mod: return "iw8mod"
        case .iw8x: return "iw8x"
        case .kronos: return "kronos"
        }
    }

    var sharedRelativePath: String {
        "\(sharedSubdir)/\(filename)"
    }

    var sourceServerName: String {
        switch self {
        case .t10Mod, .iw8Mod: return "Nebula Discord server"
        case .iw8x: return "IW8x Discord server"
        case .kronos: return "Kronos Discord server"
        }
    }

    var sheetTitle: String {
        "\(filename) Required"
    }

    var sheetSubtitle: String {
        switch self {
        case .t10Mod: return "\(gameTitle) · \(clientTitle) (Multiplayer)"
        case .iw8Mod, .iw8x, .kronos: return "\(gameTitle) · \(clientTitle)"
        }
    }

    var missingHeadline: String {
        switch self {
        case .iw8x: return "IW8x is not installed yet."
        default: return "\(filename) is not installed yet."
        }
    }

    var instructionsText: String {
        switch self {
        case .t10Mod:
            return "Siliconium does not bundle third-party clients. T10-Mod is Multiplayer only and requires the Nebula Black Ops 6 build along with t10-mod.exe from the Nebula Discord server. Place t10-mod.exe inside your Black Ops 6 game folder."
        case .iw8Mod:
            return "Siliconium does not bundle third-party clients. IW8-Mod now runs via iw8-mod.exe from the Nebula Discord server. Place iw8-mod.exe inside your Modern Warfare (2019) folder (supported builds: 1.38 MP + Warzone, 1.44 Warzone, and 1.64 / 1.67 Warzone)."
        case .iw8x:
            return "Siliconium does not bundle third-party clients. Download IW8x.msi from the IW8x Discord server, then select it below so Siliconium can install Microsoft Edge WebView2 Runtime and IW8x into an isolated CrossArch Wine prefix."
        case .kronos:
            return "Siliconium does not bundle third-party clients. Obtain KronosLauncher.exe from the Kronos Discord server and place it inside your Black Ops 7 game folder."
        }
    }

    var discordInfoText: String {
        "More information is available in the Siliconium Discord:"
    }

    var sharedFolderNote: String {
        if isMSI {
            return "Siliconium installs IW8x into ~/Library/Application Support/Siliconium/prefix-iw8x-crossarch (optional drop-in path: \(sharedRelativePath))."
        }
        return "Optional: Siliconium also checks ~/Library/Application Support/Siliconium/\(sharedRelativePath)."
    }

    var expectsDLL: Bool {
        fileExtension.lowercased() == "dll"
    }

    var isMSI: Bool {
        fileExtension.lowercased() == "msi"
    }

    /// Validates that a file on disk is a non-symlink, nonempty regular Windows Installer (.msi)
    /// package with the OLE/CFB compound document header (`D0 CF 11 E0 A1 B1 1A E1`).
    nonisolated static func isValidMSIInstaller(_ url: URL) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int, size >= 8 else {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 8), header.count == 8 else { return false }
        return header == Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1])
    }

    /// Checks that a file on disk is a non-symlink, nonempty regular file, and optionally
    /// verifies a valid Windows PE header (`MZ`, in-bounds `e_lfanew`, `PE\0\0` signature,
    /// `IMAGE_FILE_EXECUTABLE_IMAGE`, and DLL vs EXE characteristic bit when requested).
    nonisolated static func isValidRegularFile(_ url: URL, requirePE: Bool = false, expectedDLL: Bool? = nil) -> Bool {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int, size > 0 else {
            return false
        }
        if !requirePE { return true }
        guard size >= 64,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let dos = try? handle.read(upToCount: 64), dos.count == 64 else {
            return false
        }
        guard dos[0] == 0x4D && dos[1] == 0x5A else {
            return false
        }
        let peOff = UInt32(dos[0x3C])
            | (UInt32(dos[0x3D]) << 8)
            | (UInt32(dos[0x3E]) << 16)
            | (UInt32(dos[0x3F]) << 24)
        let peOffset = UInt64(peOff)
        guard peOffset >= 0x40, peOffset + 24 <= UInt64(size) else {
            return false
        }
        guard (try? handle.seek(toOffset: peOffset)) != nil,
              let peHeader = try? handle.read(upToCount: 24),
              peHeader.count == 24 else {
            return false
        }
        guard peHeader[0] == 0x50 && peHeader[1] == 0x45 && peHeader[2] == 0x00 && peHeader[3] == 0x00 else {
            return false
        }
        let characteristics = UInt16(peHeader[22]) | (UInt16(peHeader[23]) << 8)
        // IMAGE_FILE_EXECUTABLE_IMAGE (0x0002)
        guard (characteristics & 0x0002) != 0 else {
            return false
        }
        if let expectedDLL {
            let isDLL = (characteristics & 0x2000) != 0 // IMAGE_FILE_DLL
            if isDLL != expectedDLL { return false }
        }
        return true
    }

    /// Inspects a directory for an invalid, empty, duplicate, or symlinked entry matching `filename`.
    nonisolated func localEntryConflict(in folder: URL) -> String? {
        if isMSI { return nil }
        let fm = FileManager.default
        let lowerTarget = filename.lowercased()
        guard let entries = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        let matches = entries.filter { $0.lowercased() == lowerTarget }
        if matches.isEmpty { return nil }
        if matches.count > 1 {
            return "Keep only one copy of \(filename) inside your \(gameTitle) folder."
        }
        let url = folder.appendingPathComponent(matches[0])
        guard let attrs = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let fileType = attrs[.type] as? FileAttributeType
        let size = attrs[.size] as? Int ?? 0
        if fileType != .typeRegular {
            return "The existing \(matches[0]) in your \(gameTitle) folder must be a regular file (not a folder or symbolic link). Replace it with a valid \(filename)."
        }
        if size == 0 {
            return "The existing \(matches[0]) in your \(gameTitle) folder is empty. Replace it with a valid \(filename)."
        }
        if !Self.isValidRegularFile(url, requirePE: true, expectedDLL: expectsDLL) {
            let kindLabel = expectsDLL ? "Windows DLL" : "Windows executable"
            return "The existing \(matches[0]) in your \(gameTitle) folder is not a valid \(kindLabel). Replace it with a valid \(filename) from the \(sourceServerName)."
        }
        return nil
    }
}

struct IW8Folder {
    let hasDriver: Bool
    let buildInfo: IW8BuildInfo
    let discordDLLState: IW8DiscordDLLState
    let clientProblem: String?
    let manifestProblem: String?

    var isVerdansk: Bool { buildInfo.isVerdansk }
    var isV138: Bool { buildInfo.isV138 }

    init(_ folder: URL, sharedClient: URL) {
        hasDriver = Self.hasFile(in: folder, named: ["brynhildr.sys", "Randgrid.sys"])
        buildInfo = Self.inspectBuild(in: folder)
        discordDLLState = Self.inspectDiscordDLL(in: folder)
        clientProblem = Self.checkClient(in: folder, sharedClient: sharedClient)
        switch buildInfo.manifestState {
        case .conflict:
            manifestProblem = "Both .build.info and build.info exist with different contents. Keep only the matching manifest in your game folder."
        case .symlink:
            manifestProblem = "The build manifest (.build.info or build.info) must be a regular file, not a symbolic link."
        default:
            manifestProblem = nil
        }
    }

    var blockingProblem: String? { clientProblem ?? manifestProblem }

    static let gameExecutables = ["ModernWarfare.exe", "game_dx12_ship_replay.exe"]

    private static let maxManifestSize = 1_048_576
    private static let knownThemidaDiscordSHA256 = "11a82098c7e1dc817ebf4992bbf22fbf5a7441fda36124984aeff3e6dd2723f8"
    private static let knownGoodDiscordSHA256 = "527768710ddb0953fce5eb1700c2566b6451135d76f1d0610b63907cd5ba94c5"

    /// Validates the user-supplied IW8-Mod client (`iw8-mod.exe`) inside the game folder
    /// or in the shared user drop-in folder (`~/Library/Application Support/Siliconium/iw8mod/iw8-mod.exe`).
    private static func checkClient(in folder: URL, sharedClient: URL) -> String? {
        let fm = FileManager.default
        func valid(_ file: URL) throws -> Bool {
            // Read the entry itself so a link, even a dangling one, blocks installation.
            let attrs = try fm.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  (attrs[.size] as? Int ?? 0) > 0 else {
                return false
            }
            return UserClientRequirement.isValidRegularFile(file, requirePE: true, expectedDLL: false)
        }
        let unreadable = "Siliconium couldn’t check iw8-mod.exe. Check the permissions on your game folder."
        var name = "iw8-mod.exe"
        if (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames != false {
            guard let entries = try? fm.contentsOfDirectory(atPath: folder.path) else { return unreadable }
            let matches = entries.filter { $0.lowercased() == name }
            guard matches.count <= 1 else { return "Keep only one copy of iw8-mod.exe inside your Modern Warfare (2019) folder." }
            name = matches.first ?? name
        }
        do {
            guard try valid(folder.appendingPathComponent(name)) else {
                return "The existing iw8-mod.exe must be a nonempty regular Windows executable. Replace it with a valid IW8-Mod iw8-mod.exe download."
            }
        } catch CocoaError.fileReadNoSuchFile {
            guard (try? valid(sharedClient)) == true else {
                return "IW8-Mod client (iw8-mod.exe) is not installed yet. Download iw8-mod.exe from the Nebula Discord server (more information is available in the Siliconium Discord: \(UserClientRequirement.siliconiumDiscordURLString)) and place it inside your Modern Warfare (2019) folder (or in ~/Library/Application Support/Siliconium/iw8mod/iw8-mod.exe)."
            }
        } catch {
            return unreadable
        }
        return nil
    }

    /// Match the launcher on case-sensitive volumes as well as standard APFS.
    static func hasFile(in folder: URL, named names: [String]) -> Bool {
        let fm = FileManager.default
        func exists(_ name: String) -> Bool {
            let url = folder.appendingPathComponent(name)
            var directory: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue
        }
        if names.contains(where: exists) { return true }
        if (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == false {
            return false
        }
        let wanted = Set(names.map { $0.lowercased() })
        return (try? fm.contentsOfDirectory(atPath: folder.path))?.contains { wanted.contains($0.lowercased()) && exists($0) } ?? false
    }

    /// Only the active records in the game's build manifest identify Verdansk.
    static func isVerdansk(buildInfo: String) -> Bool {
        let text = buildInfo.dropFirst(buildInfo.first == "\u{feff}" ? 1 : 0)
        let lines = text.split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return false }
        let headers = first.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.prefix { $0 != "!" }.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let active = headers.firstIndex(of: "active"), let version = headers.firstIndex(of: "version"),
              active == headers.lastIndex(of: "active"), version == headers.lastIndex(of: "version") else { return false }
        var found = false
        for line in lines.dropFirst() {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.indices.contains(active), fields[active].trimmingCharacters(in: .whitespaces) == "1" else { continue }
            guard fields.indices.contains(version) else { return false }
            let parts = fields[version].trimmingCharacters(in: .whitespaces)
                .split(separator: ".", omittingEmptySubsequences: false)
            guard parts.starts(with: ["1", "44"]), parts.dropFirst(2).allSatisfy({ part in
                !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
            }) else { return false }
            found = true
        }
        return found
    }

    static func parseBuildManifest(_ buildInfo: String) -> (family: IW8BuildFamily, version: String, buildKey: String?)? {
        let text = buildInfo.dropFirst(buildInfo.first == "\u{feff}" ? 1 : 0)
        let lines = text.split(whereSeparator: \.isNewline)
        guard let first = lines.first else { return nil }
        let headers = first.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.prefix { $0 != "!" }.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let active = headers.firstIndex(of: "active"), let version = headers.firstIndex(of: "version"),
              active == headers.lastIndex(of: "active"), version == headers.lastIndex(of: "version") else { return nil }
        let keyIdx: Int? = {
            guard let i = headers.firstIndex(of: "build key"), i == headers.lastIndex(of: "build key") else { return nil }
            return i
        }()
        var activeVersions = Set<String>()
        var activeKeys = Set<String>()
        for line in lines.dropFirst() {
            let fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.indices.contains(active), fields[active].trimmingCharacters(in: .whitespaces) == "1" else { continue }
            guard fields.indices.contains(version) else { return nil }
            let ver = fields[version].trimmingCharacters(in: .whitespaces)
            let parts = ver.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count >= 2, parts.allSatisfy({ part in
                !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) }
            }) else { return nil }
            activeVersions.insert(ver)
            if let keyIdx, fields.indices.contains(keyIdx) {
                let bk = fields[keyIdx].trimmingCharacters(in: .whitespaces).lowercased()
                if bk.count == 32, bk.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
                    activeKeys.insert(bk)
                }
            }
        }
        guard activeVersions.count == 1, let ver = activeVersions.first else { return nil }
        let parts = ver.split(separator: ".", omittingEmptySubsequences: false)
        let family: IW8BuildFamily
        switch (parts[0], parts[1]) {
        case ("1", "38"): family = .v138
        case ("1", "44"): family = .v144
        case ("1", "64"): family = .v164
        case ("1", "67"): family = .v167
        default: family = .other
        }
        let bk = activeKeys.count == 1 ? activeKeys.first : nil
        return (family, ver, bk)
    }

    private enum RawManifestRead { case absent, nonRegular, invalid, ok(Data) }

    private static func readRegularManifest(dirFD: Int32, name: String) -> RawManifestRead {
        var st = stat()
        if fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            return errno == ENOENT ? .absent : .invalid
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return .nonRegular }
        guard st.st_size >= 0 && st.st_size <= off_t(maxManifestSize) else { return .invalid }
        let fd = openat(dirFD, name, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return .invalid }
        defer { close(fd) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 { return .invalid }
            if n == 0 { break }
            data.append(buf, count: n)
            if data.count > maxManifestSize { return .invalid }
        }
        return .ok(data)
    }

    private static func hasLocalBuildConfig(in folder: URL, key: String?) -> Bool {
        guard let key, key.count == 32 else { return false }
        let p1 = String(key.prefix(2))
        let p2 = String(key.dropFirst(2).prefix(2))
        for dataDir in ["Data", "data"] {
            let cfg = folder.appendingPathComponent(dataDir).appendingPathComponent("config")
                .appendingPathComponent(p1).appendingPathComponent(p2).appendingPathComponent(key)
            var st = stat()
            if lstat(cfg.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG {
                return true
            }
        }
        return false
    }

    /// Read-only build discovery mirroring kit/tools/iw8mod.sh sil_iw8_detect_build.
    static func inspectBuild(in folder: URL) -> IW8BuildInfo {
        let dfd = open(folder.path, O_RDONLY | O_DIRECTORY)
        guard dfd >= 0 else { return .missing }
        defer { close(dfd) }

        let dotted = readRegularManifest(dirFD: dfd, name: ".build.info")
        let undotted = readRegularManifest(dirFD: dfd, name: "build.info")

        if case .nonRegular = dotted { return IW8BuildInfo(family: .unknown, version: nil, manifestState: .symlink, buildKey: nil, hasBuildConfig: false) }
        if case .nonRegular = undotted { return IW8BuildInfo(family: .unknown, version: nil, manifestState: .symlink, buildKey: nil, hasBuildConfig: false) }
        if case .invalid = dotted { return IW8BuildInfo(family: .unknown, version: nil, manifestState: .invalid, buildKey: nil, hasBuildConfig: false) }
        if case .invalid = undotted { return IW8BuildInfo(family: .unknown, version: nil, manifestState: .invalid, buildKey: nil, hasBuildConfig: false) }

        switch (dotted, undotted) {
        case (.absent, .absent):
            return .missing
        case (.ok(let dData), .ok(let uData)):
            guard dData == uData else {
                return IW8BuildInfo(family: .unknown, version: nil, manifestState: .conflict, buildKey: nil, hasBuildConfig: false)
            }
            guard let text = String(data: dData, encoding: .utf8),
                  let parsed = parseBuildManifest(text) else {
                return IW8BuildInfo(family: .unknown, version: nil, manifestState: .invalid, buildKey: nil, hasBuildConfig: false)
            }
            return IW8BuildInfo(family: parsed.family, version: parsed.version, manifestState: .dotted,
                                buildKey: parsed.buildKey, hasBuildConfig: hasLocalBuildConfig(in: folder, key: parsed.buildKey))
        case (.ok(let dData), .absent):
            guard let text = String(data: dData, encoding: .utf8),
                  let parsed = parseBuildManifest(text) else {
                return IW8BuildInfo(family: .unknown, version: nil, manifestState: .invalid, buildKey: nil, hasBuildConfig: false)
            }
            return IW8BuildInfo(family: parsed.family, version: parsed.version, manifestState: .dotted,
                                buildKey: parsed.buildKey, hasBuildConfig: hasLocalBuildConfig(in: folder, key: parsed.buildKey))
        case (.absent, .ok(let uData)):
            guard let text = String(data: uData, encoding: .utf8),
                  let parsed = parseBuildManifest(text) else {
                return IW8BuildInfo(family: .unknown, version: nil, manifestState: .invalid, buildKey: nil, hasBuildConfig: false)
            }
            return IW8BuildInfo(family: parsed.family, version: parsed.version, manifestState: .undotted,
                                buildKey: parsed.buildKey, hasBuildConfig: hasLocalBuildConfig(in: folder, key: parsed.buildKey))
        default:
            return IW8BuildInfo(family: .unknown, version: nil, manifestState: .invalid, buildKey: nil, hasBuildConfig: false)
        }
    }

    /// Safely copy undotted build.info to .build.info after explicit user approval.
    static func repairBuildInfo(in folder: URL) throws {
        let dfd = open(folder.path, O_RDONLY | O_DIRECTORY)
        guard dfd >= 0 else { throw IW8FolderError.message("Could not open the selected game folder.") }
        defer { close(dfd) }

        let srcData: Data
        switch readRegularManifest(dirFD: dfd, name: "build.info") {
        case .ok(let data):
            guard let text = String(data: data, encoding: .utf8), parseBuildManifest(text) != nil else {
                throw IW8FolderError.message("build.info is not a valid build manifest.")
            }
            srcData = data
        case .nonRegular:
            throw IW8FolderError.message("build.info must be a regular file, not a symbolic link.")
        case .absent:
            throw IW8FolderError.message("build.info was not found in the game folder.")
        case .invalid:
            throw IW8FolderError.message("Could not read build.info from the game folder.")
        }

        switch readRegularManifest(dirFD: dfd, name: ".build.info") {
        case .ok(let existing):
            if existing == srcData { return } // Idempotent no-op.
            throw IW8FolderError.message("Both .build.info and build.info exist with different contents. Both files were preserved.")
        case .nonRegular:
            throw IW8FolderError.message(".build.info must be a regular file, not a symbolic link.")
        case .invalid:
            throw IW8FolderError.message("Could not read existing .build.info.")
        case .absent:
            break
        }

        let tmpName = ".sil-build-info-\(getpid())-\(UUID().uuidString.prefix(8)).tmp"
        let tfd = openat(dfd, tmpName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o644))
        guard tfd >= 0 else {
            let err = errno
            if err == EACCES || err == EROFS || err == EPERM {
                throw IW8FolderError.message("The game folder is read-only. Make it writable or copy build.info to .build.info manually.")
            }
            throw IW8FolderError.message("Could not stage .build.info (error \(err)).")
        }
        defer { unlinkat(dfd, tmpName, 0) }

        do {
            try writeAll(fd: tfd, data: srcData)
            _ = fsync(tfd)
            close(tfd)
        } catch {
            close(tfd)
            throw error
        }

        if linkat(dfd, tmpName, dfd, ".build.info", 0) != 0 {
            let err = errno
            if err == EEXIST {
                if case .ok(let existing) = readRegularManifest(dirFD: dfd, name: ".build.info"), existing == srcData {
                    return
                }
                throw IW8FolderError.message("Both .build.info and build.info exist with different contents. Both files were preserved.")
            }
            if err == ENOTSUP || err == EPERM || err == ENOSYS {
                // External volumes (e.g. exFAT) may not support hard links.
                let outFD = openat(dfd, ".build.info", O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o644))
                guard outFD >= 0 else {
                    if errno == EEXIST, case .ok(let existing) = readRegularManifest(dirFD: dfd, name: ".build.info"), existing == srcData {
                        return
                    }
                    throw IW8FolderError.message("Could not create .build.info (error \(errno)).")
                }
                do {
                    try writeAll(fd: outFD, data: srcData)
                    _ = fsync(outFD)
                    close(outFD)
                } catch {
                    close(outFD)
                    unlinkat(dfd, ".build.info", 0)
                    throw error
                }
            } else {
                throw IW8FolderError.message("Could not create .build.info (error \(err)).")
            }
        }

        guard case .ok(let verified) = readRegularManifest(dirFD: dfd, name: ".build.info"), verified == srcData else {
            throw IW8FolderError.message("Verification failed: .build.info did not match build.info.")
        }
    }

    private static func writeAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n <= 0 {
                    throw IW8FolderError.message("Could not write file data (error \(errno)).")
                }
                written += n
            }
        }
    }

    private static func peUint16(_ data: Data, _ off: Int) -> UInt16? {
        guard off >= 0, off + 2 <= data.count else { return nil }
        return UInt16(data[off]) | (UInt16(data[off + 1]) << 8)
    }

    private static func peUint32(_ data: Data, _ off: Int) -> UInt32? {
        guard off >= 0, off + 4 <= data.count else { return nil }
        return UInt32(data[off])
            | (UInt32(data[off + 1]) << 8)
            | (UInt32(data[off + 2]) << 16)
            | (UInt32(data[off + 3]) << 24)
    }

    private static func inspectPE64(_ data: Data, requireExport: String? = nil) -> (isValidPE64: Bool, isThemida: Bool, hasExport: Bool) {
        guard data.count >= 0x100, data[0] == 0x4D, data[1] == 0x5A,
              let pe32 = peUint32(data, 0x3C) else { return (false, false, false) }
        let pe = Int(pe32)
        guard pe >= 0, pe + 24 <= data.count,
              data[pe] == 0x50, data[pe + 1] == 0x45, data[pe + 2] == 0, data[pe + 3] == 0,
              let machine = peUint16(data, pe + 4), machine == 0x8664,
              let nsec = peUint16(data, pe + 6), nsec <= 64,
              let optSize = peUint16(data, pe + 20),
              let magic = peUint16(data, pe + 24), magic == 0x20B else {
            return (false, false, false)
        }
        let secOff = pe + 24 + Int(optSize)
        var themida = false
        var sections: [(va: UInt32, vsz: UInt32, rawPtr: UInt32, rawSz: UInt32)] = []
        for i in 0..<Int(nsec) {
            let off = secOff + i * 40
            guard off + 40 <= data.count else { break }
            let nameData = data.subdata(in: off..<(off + 8))
            let sname = String(decoding: nameData.prefix(while: { $0 != 0 }), as: UTF8.self).lowercased()
            if sname.contains("themida") || sname.contains("winlice") || sname.contains("oreans") {
                themida = true
            }
            if let vsz = peUint32(data, off + 8),
               let va = peUint32(data, off + 12),
               let rsz = peUint32(data, off + 16),
               let rptr = peUint32(data, off + 20) {
                sections.append((va, vsz, rptr, rsz))
            }
        }
        guard let wantExport = requireExport else {
            return (true, themida, false)
        }
        func rvaToOffset(_ rva: UInt32) -> Int? {
            for s in sections {
                let span = max(s.vsz, s.rawSz)
                if rva >= s.va && rva < s.va &+ span {
                    let delta = rva - s.va
                    let off = Int(s.rawPtr) + Int(delta)
                    return off < data.count ? off : nil
                }
            }
            return nil
        }
        var foundExport = false
        if let expRva = peUint32(data, pe + 24 + 112), expRva > 0,
           let expOff = rvaToOffset(expRva),
           let nnames = peUint32(data, expOff + 24),
           let namesRva = peUint32(data, expOff + 32),
           let namesOff = rvaToOffset(namesRva) {
            let limit = min(Int(nnames), 2048)
            for i in 0..<limit {
                guard let nrva = peUint32(data, namesOff + i * 4),
                      let noff = rvaToOffset(nrva) else { continue }
                let end = min(noff + 128, data.count)
                let slice = data.subdata(in: noff..<end).prefix(while: { $0 != 0 })
                if String(decoding: slice, as: UTF8.self) == wantExport {
                    foundExport = true
                    break
                }
            }
        }
        return (true, themida, foundExport)
    }

    private static func sha256Hex(of fileURL: URL) -> String? {
        let fd = open(fileURL.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var hasher = SHA256()
        var buf = [UInt8](repeating: 0, count: 1_048_576)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 { return nil }
            if n == 0 { break }
            buf.withUnsafeBytes { raw in
                hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: raw.prefix(n)))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Read-only, non-executing check of discord_game_sdk.dll.
    static func inspectDiscordDLL(in folder: URL) -> IW8DiscordDLLState {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: folder.path) else { return .absent }
        let matches = entries.filter { $0.lowercased() == "discord_game_sdk.dll" }
        guard !matches.isEmpty else { return .absent }
        guard matches.count == 1 else { return .invalid }
        let dll = folder.appendingPathComponent(matches[0])
        var st = stat()
        guard lstat(dll.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size >= 0x100 else {
            return .invalid
        }
        guard let digest = sha256Hex(of: dll) else { return .invalid }
        if digest == knownThemidaDiscordSHA256 { return .themida }
        if digest == knownGoodDiscordSHA256 { return .knownGood }
        let fd = open(dll.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return .invalid }
        defer { close(fd) }
        var head = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &head, head.count)
        guard n >= 0x100 else { return .invalid }
        let pe = inspectPE64(Data(head.prefix(n)))
        if !pe.isValidPE64 { return .invalid }
        return pe.isThemida ? .themida : .unknown
    }

    /// Back up the existing discord_game_sdk.dll and copy a user-selected verified x64 DLL.
    static func replaceDiscordDLL(in folder: URL, with sourceFile: URL) throws {
        var srcSt = stat()
        guard lstat(sourceFile.path, &srcSt) == 0, (srcSt.st_mode & S_IFMT) == S_IFREG,
              srcSt.st_size >= 0x100, srcSt.st_size <= 64 * 1_048_576 else {
            throw IW8FolderError.message("Choose a regular 64-bit discord_game_sdk.dll file.")
        }
        let srcData = try Data(contentsOf: sourceFile, options: .mappedIfSafe)
        let srcDigest = SHA256.hash(data: srcData).map { String(format: "%02x", $0) }.joined()
        if srcDigest == knownThemidaDiscordSHA256 {
            throw IW8FolderError.message("The selected file is the same Themida-packed discord_game_sdk.dll. Choose an unpacked 64-bit copy.")
        }
        let pe = inspectPE64(srcData, requireExport: "DiscordCreate")
        guard pe.isValidPE64 && pe.hasExport else {
            throw IW8FolderError.message("The selected file is not a valid 64-bit discord_game_sdk.dll exporting DiscordCreate.")
        }
        guard !pe.isThemida else {
            throw IW8FolderError.message("The selected discord_game_sdk.dll appears Themida-packed. Choose an unpacked copy.")
        }

        let fm = FileManager.default
        let entries = (try? fm.contentsOfDirectory(atPath: folder.path)) ?? []
        let matches = entries.filter { $0.lowercased() == "discord_game_sdk.dll" }
        guard matches.count <= 1 else {
            throw IW8FolderError.message("Keep only one copy of discord_game_sdk.dll in the game folder.")
        }
        let targetName = matches.first ?? "discord_game_sdk.dll"
        let targetURL = folder.appendingPathComponent(targetName)
        if targetURL.resolvingSymlinksInPath() == sourceFile.resolvingSymlinksInPath() {
            throw IW8FolderError.message("Choose a replacement file outside the current discord_game_sdk.dll path.")
        }

        var dstSt = stat()
        if lstat(targetURL.path, &dstSt) == 0 {
            guard (dstSt.st_mode & S_IFMT) == S_IFREG else {
                throw IW8FolderError.message("The existing discord_game_sdk.dll must be a regular file.")
            }
            var backupURL = folder.appendingPathComponent("\(targetName).sil-backup")
            if fm.fileExists(atPath: backupURL.path) {
                backupURL = folder.appendingPathComponent("\(targetName).sil-backup-\(Int(Date().timeIntervalSince1970))")
            }
            try fm.copyItem(at: targetURL, to: backupURL)
        }

        let tmpURL = folder.appendingPathComponent(".sil-discord-\(getpid()).tmp")
        try? fm.removeItem(at: tmpURL)
        try srcData.write(to: tmpURL, options: .withoutOverwriting)
        _ = try fm.replaceItemAt(targetURL, withItemAt: tmpURL)
        guard sha256Hex(of: targetURL) == srcDigest else {
            throw IW8FolderError.message("Verification failed after copying discord_game_sdk.dll.")
        }
    }

    static func isVerdansk(in folder: URL) -> Bool {
        let info = inspectBuild(in: folder)
        return info.family == .v144 && info.manifestState == .dotted
    }

    /// Only inspect direct children when the user selects a wrapper folder.
    /// Save the actual game folder so launch scripts and shortcuts see the same files.
    static func selectedRoot(_ selection: URL) -> URL? {
        if hasFile(in: selection, named: gameExecutables) { return selection }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        guard let children = try? FileManager.default.contentsOfDirectory(at: selection,
            includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) else { return nil }
        var candidate: URL?
        for child in children {
            guard let values = try? child.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  hasFile(in: child, named: gameExecutables) else { continue }
            guard candidate == nil, inspectBuild(in: child).isKnownBuild else { return nil }
            candidate = child
        }
        return candidate
    }
}

/// Cold War uses the same renderer options as MW2019 CrossArch, with independent keys.
struct ColdWarGraphics: Equatable {
    var buffering: IW8Preferences.Buffering = .automatic
    var metal = "auto"
    var metalFX = "auto"

    init(_ settings: [String: String] = [:]) {
        buffering = IW8Preferences.Buffering(rawValue: settings["COLDWAR_CA_DRAWABLES"] ?? "") ?? .automatic
        if let v = settings["COLDWAR_D3DM_MTL4"], ["0", "1"].contains(v) { metal = v }
        if let v = settings["COLDWAR_METALFX"], ["0", "1"].contains(v) { metalFX = v }
    }

    func save(to settings: inout [String: String]) {
        settings["COLDWAR_CA_DRAWABLES"] = buffering == .automatic ? nil : buffering.rawValue
        settings["COLDWAR_D3DM_MTL4"] = metal == "auto" ? nil : metal
        settings["COLDWAR_METALFX"] = metalFX == "auto" ? nil : metalFX
    }
}

/// Black Ops 6 Campaign CrossArch graphics and display preferences.
struct BO6Graphics: Equatable {
    var buffering: IW8Preferences.Buffering = .automatic
    var metal = "auto"
    var metalFX = "auto"
    var dlssFg = "auto"
    var resolution = ""

    init(_ settings: [String: String] = [:]) {
        buffering = IW8Preferences.Buffering(rawValue: settings["BO6_CA_DRAWABLES"] ?? "") ?? .automatic
        if let v = settings["BO6_D3DM_MTL4"], ["0", "1"].contains(v) { metal = v }
        if let v = settings["BO6_METALFX"], ["0", "1"].contains(v) { metalFX = v }
        if let v = settings["BO6_DLSS_FG"], ["0", "1"].contains(v) { dlssFg = v }
        resolution = settings["BO6_RES"] ?? ""
    }

    func save(to settings: inout [String: String]) {
        settings["BO6_CA_DRAWABLES"] = buffering == .automatic ? nil : buffering.rawValue
        settings["BO6_D3DM_MTL4"] = metal == "auto" ? nil : metal
        settings["BO6_METALFX"] = metalFX == "auto" ? nil : metalFX
        settings["BO6_DLSS_FG"] = dlssFg == "auto" ? nil : dlssFg
        settings["BO6_RES"] = resolution.isEmpty ? nil : resolution
    }
}

/// MetalFX / DLSS upscaling quality presets for Modern Warfare 4 (`MW4_UPSCALING_QUALITY`).
enum MW4UpscalingQuality: String, CaseIterable, Identifiable, Equatable, Sendable {
    case auto = "auto"
    case nativeResolution = "Native Resolution"
    case maximumQuality = "Maximum Quality"
    case balanced = "Balanced"
    case maximumPerformance = "Maximum Performance"
    case ultraPerformance = "Ultra Performance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Automatic"
        case .nativeResolution: "Native Resolution (100% MetalFX AA)"
        case .maximumQuality: "Maximum Quality (67%)"
        case .balanced: "Balanced (58%)"
        case .maximumPerformance: "Maximum Performance (50%)"
        case .ultraPerformance: "Ultra Performance (33%)"
        }
    }

    var shortQualityName: String {
        switch self {
        case .auto: "Automatic"
        case .nativeResolution: "Native"
        case .maximumQuality: "MetalFX Quality"
        case .balanced: "MetalFX Balanced"
        case .maximumPerformance: "MetalFX Performance"
        case .ultraPerformance: "MetalFX Ultra Performance"
        }
    }

    /// Exact D3DMetal `ngx::GetOptimalSettings` scale divisor per axis.
    var scaleDivisor: Double {
        switch self {
        case .auto: 1.5
        case .nativeResolution: 1.0
        case .maximumQuality: 1.5
        case .balanced: 1.724
        case .maximumPerformance: 2.0
        case .ultraPerformance: 3.0
        }
    }

    var scalePercent: Int {
        switch self {
        case .auto: 67
        case .nativeResolution: 100
        case .maximumQuality: 67
        case .balanced: 58
        case .maximumPerformance: 50
        case .ultraPerformance: 33
        }
    }

    var summary: String {
        switch self {
        case .auto:
            "Follows Siliconium's hardware-matched preset for your Mac."
        case .nativeResolution:
            "Renders at full resolution with MetalFX anti-aliasing (sharpest image, highest GPU load)."
        case .maximumQuality:
            "High internal resolution (67% per axis) for sharp textures and cleaner edges."
        case .balanced:
            "Balanced internal resolution (58% per axis) for crisp textures and smooth frame rates."
        case .maximumPerformance:
            "Higher frame rates (50% per axis) with softer distant textures."
        case .ultraPerformance:
            "Maximum frame rate (33% per axis) for lower-power GPUs or very high display resolutions."
        }
    }
}

/// Apple Silicon hardware classification matching `kit/tools/dx12-common.sh`.
struct MW4HardwareProfile: Equatable, Sendable {
    let memoryGB: Int
    let gpuCores: Int
    let chipGen: Int

    var gpuWeight: Int {
        if chipGen >= 6 { return 22 }
        switch chipGen {
        case 5: return 19
        case 4: return 16
        case 3: return 14
        case 2: return 12
        default: return 10
        }
    }

    var gpuScore: Int { gpuCores * gpuWeight }

    var gpuTier: Int {
        if gpuScore >= 640 { return 4 }
        if gpuScore >= 420 { return 3 }
        if gpuScore >= 240 { return 2 }
        return 1
    }

    /// Parses generation number from `machdep.cpu.brand_string` (e.g. "Apple M4 Pro" -> 4).
    static func parseChipGen(from brand: String) -> Int {
        guard let range = brand.range(of: #"Apple M([0-9]+)"#, options: .regularExpression) else {
            return 1
        }
        let match = brand[range]
        let digits = match.drop(while: { !$0.isNumber })
        return Int(digits).flatMap { $0 > 0 ? $0 : nil } ?? 1
    }

    static func hostProfile(gpuCores: Int) -> MW4HardwareProfile {
        let memGB = max(1, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824))
        var size: size_t = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        let brand: String
        if size > 1 {
            var buf = [CChar](repeating: 0, count: size)
            sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
            brand = String(cString: buf)
        } else {
            brand = "Apple M1"
        }
        return MW4HardwareProfile(
            memoryGB: memGB,
            gpuCores: max(1, gpuCores),
            chipGen: parseChipGen(from: brand)
        )
    }
}

/// Pure effective output and internal render resolution calculator for MW4 pre-launch UI.
struct MW4EffectiveResolution: Equatable, Sendable {
    let outputWidth: Int
    let outputHeight: Int
    let outputTag: String?
    let internalWidth: Int
    let internalHeight: Int
    let scalePercent: Int
    let modeLabel: String

    var summaryLine: String {
        let outSuffix = outputTag.map { " (\($0))" } ?? ""
        return "Output: \(outputWidth) x \(outputHeight)\(outSuffix) -> Internal render: \(internalWidth) x \(internalHeight) (\(scalePercent)% \(modeLabel))"
    }

    static func parseExplicitResolution(_ raw: String) -> (Int, Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let seps = CharacterSet(charactersIn: " \txX×")
        let parts = trimmed.components(separatedBy: seps).filter { !$0.isEmpty }
        guard parts.count == 2,
              let w = Int(parts[0]), let h = Int(parts[1]),
              (1...32767).contains(w), (1...32767).contains(h) else {
            return nil
        }
        return (w, h)
    }

    static func compute(
        resolutionSetting: String,
        metalFX: String,
        upscalingQuality: MW4UpscalingQuality,
        desktopPointWidth: Int,
        desktopPointHeight: Int,
        desktopPixelWidth: Int,
        desktopPixelHeight: Int,
        hardware: MW4HardwareProfile
    ) -> MW4EffectiveResolution {
        let ptW = max(640, desktopPointWidth)
        let ptH = max(360, desktopPointHeight)
        let pxW = max(ptW, desktopPixelWidth)
        let pxH = max(ptH, desktopPixelHeight)
        let isHiDPI = pxW > ptW && pxH > ptH

        let outW: Int
        let outH: Int
        let outTag: String?
        let trimmedRes = resolutionSetting.trimmingCharacters(in: .whitespacesAndNewlines)

        if trimmedRes.lowercased() == "native" {
            outW = pxW
            outH = pxH
            outTag = isHiDPI ? "Retina" : "Native"
        } else if trimmedRes == "none" {
            outW = ptW
            outH = ptH
            outTag = "Desktop"
        } else if let (ew, eh) = parseExplicitResolution(trimmedRes) {
            outW = ew
            outH = eh
            outTag = (ew == 3840 && eh == 2160) ? "4K" : nil
        } else {
            // Automatic (Smart): match kit/mw4.sh physical-pixel HiDPI planning per GPU tier
            let srcW = isHiDPI ? pxW : ptW
            let srcH = isHiDPI ? pxH : ptH
            let capW: Int
            let capH: Int
            if hardware.gpuTier <= 1 {
                capW = 1920
                capH = 1080
            } else if hardware.gpuTier == 2 {
                capW = 2560
                capH = 1440
            } else {
                capW = 3840
                capH = 2160
            }
            let arDiff = abs(srcW * 9 - srcH * 16)
            let is16By9 = (arDiff * 50) <= (srcW * 9)
            if srcW > capW {
                if is16By9 {
                    outW = capW
                    outH = capH
                } else {
                    let scaledH = (capW * srcH + srcW / 2) / srcW
                    let evenH = (scaledH / 2) * 2
                    outW = capW
                    outH = evenH >= 2 ? evenH : capH
                }
            } else {
                outW = srcW
                outH = srcH
            }
            outTag = nil
        }

        if metalFX == "0" {
            return MW4EffectiveResolution(
                outputWidth: outW,
                outputHeight: outH,
                outputTag: outTag,
                internalWidth: outW,
                internalHeight: outH,
                scalePercent: 100,
                modeLabel: "Native Filmic SMAA"
            )
        }

        let effectiveQuality: MW4UpscalingQuality
        if upscalingQuality != .auto {
            effectiveQuality = upscalingQuality
        } else if hardware.memoryGB <= 12 {
            effectiveQuality = .maximumPerformance
        } else if hardware.gpuTier >= 2 {
            effectiveQuality = .maximumQuality
        } else if hardware.gpuScore >= 140 {
            effectiveQuality = .balanced
        } else {
            effectiveQuality = .maximumPerformance
        }

        let divisor = effectiveQuality.scaleDivisor
        let inW = divisor == 1.0 ? outW : max(2, Int((Double(outW) / divisor).rounded()))
        let inH = divisor == 1.0 ? outH : max(2, Int((Double(outH) / divisor).rounded()))
        return MW4EffectiveResolution(
            outputWidth: outW,
            outputHeight: outH,
            outputTag: outTag,
            internalWidth: inW,
            internalHeight: inH,
            scalePercent: effectiveQuality.scalePercent,
            modeLabel: effectiveQuality.shortQualityName
        )
    }
}

/// Read-only diagnostics parsed from MW4's active Wine profile configs
/// (`s.1.0.cod26.txt` and `*/g.cod26.1.0.l.txt`).
struct MW4ProfileTextureDiagnostics: Equatable, Sendable {
    var graphicsConfigFound: Bool = false
    var textureQualityRaw: Int? = nil
    var textureFilter: String? = nil
    var worldStreamingQuality: String? = nil
    var audioConfigFound: Bool = false
    var httpStreamUsageLimit: Bool? = nil
    var httpStreamLimitMB: Int? = nil

    var isLowTextureQuality: Bool {
        textureQualityRaw == 2 || textureQualityRaw == 3
    }

    var textureQualityLabel: String {
        switch textureQualityRaw {
        case 0: "High (0)"
        case 1: "Normal (1)"
        case 2: "Low (2)"
        case 3: "Very Low (3)"
        case .some(let other): "Custom (\(other))"
        case .none: graphicsConfigFound ? "Default" : "Not created yet (first launch)"
        }
    }

    var httpStreamLimitLabel: String {
        guard audioConfigFound else { return "Not created yet (first launch)" }
        switch httpStreamUsageLimit {
        case false:
            return "Off (unlimited streaming)"
        case true:
            if let mb = httpStreamLimitMB, mb > 0 {
                return "On (\(mb) MB cap)"
            }
            return "On (capped)"
        case .none:
            return "Default"
        }
    }

    /// Reads `s.1.0.cod26.txt` and `*/g.cod26.1.0.l.txt` inside `prefixDir` without
    /// following any symlinks or reading more than 512 KiB per file.
    static func inspectProfile(prefixDir: URL) -> MW4ProfileTextureDiagnostics {
        var diag = MW4ProfileTextureDiagnostics()
        let fm = FileManager.default

        func isRealDirectory(_ path: String) -> Bool {
            var st = stat()
            return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }

        func readSafeRegularFile(_ path: String, maxBytes: Int = 512 * 1024) -> String? {
            let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            var st = stat()
            guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
            let want = min(Int(st.st_size), maxBytes)
            guard want > 0 else { return "" }
            var buf = [UInt8](repeating: 0, count: want)
            var total = 0
            while total < want {
                let n = read(fd, &buf[total], want - total)
                if n < 0 {
                    if errno == EINTR { continue }
                    return nil
                }
                if n == 0 { break }
                total += n
            }
            return String(decoding: buf[0..<total], as: UTF8.self)
        }

        func parseCodKV(_ text: String) -> [String: String] {
            var out: [String: String] = [:]
            for rawLine in text.split(whereSeparator: \.isNewline) {
                var line = String(rawLine)
                if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
                if let commentRange = line.range(of: "//") {
                    line = String(line[..<commentRange.lowerBound])
                }
                guard let eq = line.firstIndex(of: "=") else { continue }
                let lhs = line[..<eq].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                guard !lhs.isEmpty else { continue }
                let keyPart = lhs.split(separator: ";", maxSplits: 1).first.map(String.init) ?? lhs
                guard let at = keyPart.firstIndex(of: "@") else { continue }
                let name = String(keyPart[..<at])
                out[keyPart] = val
                if out[name] == nil { out[name] = val }
            }
            return out
        }

        guard isRealDirectory(prefixDir.path) else { return diag }
        let usersDir = prefixDir.appendingPathComponent("drive_c/users").path
        guard isRealDirectory(usersDir),
              let users = try? fm.contentsOfDirectory(atPath: usersDir).sorted() else {
            return diag
        }

        let relCandidates = [
            ["AppData", "Local", "Activision", "Call of Duty", "players"],
            ["Documents", "Call of Duty", "players"]
        ]
        var playerDirs: [String] = []
        for user in users {
            guard user != "." && user != ".." else { continue }
            let userPath = (usersDir as NSString).appendingPathComponent(user)
            guard isRealDirectory(userPath) else { continue }
            for segs in relCandidates {
                var cur = userPath
                var ok = true
                for seg in segs {
                    cur = (cur as NSString).appendingPathComponent(seg)
                    if !isRealDirectory(cur) { ok = false; break }
                }
                if ok { playerDirs.append(cur) }
            }
        }

        for pdir in playerDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: pdir).sorted() else { continue }
            for entry in entries {
                let full = (pdir as NSString).appendingPathComponent(entry)
                if entry == "s.1.0.cod26.txt" || entry.hasPrefix("s.1.0.cod26.txt") {
                    guard !diag.graphicsConfigFound, let text = readSafeRegularFile(full) else { continue }
                    diag.graphicsConfigFound = true
                    let kv = parseCodKV(text)
                    if let raw = kv["TextureQuality@0"] ?? kv["TextureQuality"], let n = Int(raw) {
                        diag.textureQualityRaw = n
                    }
                    diag.textureFilter = kv["TextureFilter@0"] ?? kv["TextureFilter"]
                    diag.worldStreamingQuality = kv["WorldStreamingQuality@0"] ?? kv["WorldStreamingQuality"]
                } else if isRealDirectory(full),
                          let subEntries = try? fm.contentsOfDirectory(atPath: full).sorted() {
                    for sub in subEntries where sub == "g.cod26.1.0.l.txt" || sub.hasPrefix("g.cod26.1.0.l.txt") {
                        guard !diag.audioConfigFound else { break }
                        let subFull = (full as NSString).appendingPathComponent(sub)
                        guard let text = readSafeRegularFile(subFull) else { continue }
                        diag.audioConfigFound = true
                        let kv = parseCodKV(text)
                        if let raw = (kv["HTTPStreamUsageLimit@0"] ?? kv["HTTPStreamUsageLimit"])?.lowercased() {
                            if raw == "true" || raw == "1" { diag.httpStreamUsageLimit = true }
                            else if raw == "false" || raw == "0" { diag.httpStreamUsageLimit = false }
                        }
                        if let rawMB = kv["HTTPStreamLimitMBytes@0"] ?? kv["HTTPStreamLimitMBytes"],
                           let mb = Int(rawMB) {
                            diag.httpStreamLimitMB = mb
                        }
                    }
                }
            }
        }
        return diag
    }
}

/// In-game texture resolution overrides for Modern Warfare 4 (`MW4_TEXTURE_QUALITY`, `TextureQuality` 0–3).
enum MW4TextureQuality: String, CaseIterable, Identifiable, Equatable, Sendable {
    case auto = "auto"
    case high = "0"
    case normal = "1"
    case low = "2"
    case veryLow = "3"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Automatic"
        case .high: "High"
        case .normal: "Normal"
        case .low: "Low"
        case .veryLow: "Very Low"
        }
    }

    var summary: String {
        switch self {
        case .auto: "Uses Siliconium’s safe default for your Mac’s memory."
        case .high: "Sharpest surface detail; uses the most unified memory (best on 24 GB+ Macs)."
        case .normal: "Good balance of detail and memory use (recommended for 16 GB Macs)."
        case .low: "Reduced texture memory footprint for smoother play on 8–16 GB Macs."
        case .veryLow: "Lowest texture memory usage for 8–12 GB Macs."
        }
    }
}

/// High-Res on-demand texture streaming modes for Modern Warfare 4 (`MW4_HD_TEXTURES`).
enum MW4HDTexturesMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case off = "off"
    case cache = "cache"
    case live = "live"
    case mirror = "mirror"

    var id: String { rawValue }

    var isEnabled: Bool { self != .off }

    var title: String {
        switch self {
        case .off: "Off (Default)"
        case .cache: "Stream + Local Cache (Recommended)"
        case .live: "Stream On-Demand Only"
        case .mirror: "Use Existing Local Pack / Cache"
        }
    }

    var shortTitle: String {
        switch self {
        case .off: "Off"
        case .cache: "Stream + Local Cache"
        case .live: "Stream On-Demand"
        case .mirror: "Existing Local Pack"
        }
    }

    var badgeLabel: String? {
        switch self {
        case .off: nil
        case .cache: "HD Cache"
        case .live: "HD Live"
        case .mirror: "HD Local"
        }
    }

    var summary: String {
        switch self {
        case .off:
            "Base game textures only (lowest RAM and disk usage)."
        case .cache:
            "Streams textures as you play and caches downloaded chunks locally so missions don’t re-download every launch (and remain playable offline)."
        case .live:
            "Streams live directly into MW4 without Siliconium’s extra cache."
        case .mirror:
            "Serves read-only from a local texture mirror (objects/ + index.sqlite) or links an existing xpak_cache folder you already have."
        }
    }
}

/// Read-only diagnostics snapshot returned by `Contents/Helpers/MW4Textures inspect`.
struct MW4TexturesInspection: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var gameDirExists: Bool = false
    var cdnCatalogCount: Int = 0
    var cdnStubCount: Int = 0
    var totalChunks: Int = 0
    var standardBytes: Int64 = 0
    var highBytes: Int64 = 0
    var ultraBytes: Int64 = 0
    var fsType: String = ""
    var symlinksSupported: Bool = false
    var isReadOnly: Bool = false
    var iCloudDatalessCount: Int = 0
    var xpakCacheExists: Bool = false
    var xpakCacheBytes: Int64 = 0
    var xpakShardCount: Int = 0
    var xpakDataPayloadBytes: Int64? = nil
    var xpakCacheIsSymlink: Bool = false
    var xpakCacheSymlinkTarget: String? = nil
    var sp26XpakCacheExists: Bool = false
    var sp26XpakCacheIsSymlink: Bool = false
    var sp26XpakCacheSymlinkTarget: String? = nil
    var goldbergIniPresent: Bool = false
    var goldbergOffline: Bool = false
    var goldbergBackupPresent: Bool = false
    var managedCacheDir: String = ""
    var managedCacheBytes: Int64 = 0
    var managedCacheChunks: Int = 0
    var managedCacheFreeBytes: Int64 = 0
    var mirrorKind: String = "none"
    var mirrorValid: Bool = false
    var mirrorChunks: Int = 0
    var mirrorBytes: Int64 = 0
    var mirrorNote: String = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        gameDirExists = try c.decodeIfPresent(Bool.self, forKey: .gameDirExists) ?? false
        cdnCatalogCount = try c.decodeIfPresent(Int.self, forKey: .cdnCatalogCount) ?? 0
        cdnStubCount = try c.decodeIfPresent(Int.self, forKey: .cdnStubCount) ?? 0
        totalChunks = try c.decodeIfPresent(Int.self, forKey: .totalChunks) ?? 0
        standardBytes = try c.decodeIfPresent(Int64.self, forKey: .standardBytes) ?? 0
        highBytes = try c.decodeIfPresent(Int64.self, forKey: .highBytes) ?? 0
        ultraBytes = try c.decodeIfPresent(Int64.self, forKey: .ultraBytes) ?? 0
        fsType = try c.decodeIfPresent(String.self, forKey: .fsType) ?? ""
        symlinksSupported = try c.decodeIfPresent(Bool.self, forKey: .symlinksSupported) ?? false
        isReadOnly = try c.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        iCloudDatalessCount = try c.decodeIfPresent(Int.self, forKey: .iCloudDatalessCount) ?? 0
        xpakCacheExists = try c.decodeIfPresent(Bool.self, forKey: .xpakCacheExists) ?? false
        xpakCacheBytes = try c.decodeIfPresent(Int64.self, forKey: .xpakCacheBytes) ?? 0
        xpakShardCount = try c.decodeIfPresent(Int.self, forKey: .xpakShardCount) ?? 0
        xpakDataPayloadBytes = try c.decodeIfPresent(Int64.self, forKey: .xpakDataPayloadBytes)
        xpakCacheIsSymlink = try c.decodeIfPresent(Bool.self, forKey: .xpakCacheIsSymlink) ?? false
        let rawRootTarget = try c.decodeIfPresent(String.self, forKey: .xpakCacheSymlinkTarget)
        xpakCacheSymlinkTarget = (rawRootTarget?.isEmpty == false) ? rawRootTarget : nil
        sp26XpakCacheExists = try c.decodeIfPresent(Bool.self, forKey: .sp26XpakCacheExists) ?? false
        sp26XpakCacheIsSymlink = try c.decodeIfPresent(Bool.self, forKey: .sp26XpakCacheIsSymlink) ?? false
        let rawSp26Target = try c.decodeIfPresent(String.self, forKey: .sp26XpakCacheSymlinkTarget)
        sp26XpakCacheSymlinkTarget = (rawSp26Target?.isEmpty == false) ? rawSp26Target : nil
        goldbergIniPresent = try c.decodeIfPresent(Bool.self, forKey: .goldbergIniPresent) ?? false
        goldbergOffline = try c.decodeIfPresent(Bool.self, forKey: .goldbergOffline) ?? false
        goldbergBackupPresent = try c.decodeIfPresent(Bool.self, forKey: .goldbergBackupPresent) ?? false
        managedCacheDir = try c.decodeIfPresent(String.self, forKey: .managedCacheDir) ?? ""
        managedCacheBytes = try c.decodeIfPresent(Int64.self, forKey: .managedCacheBytes) ?? 0
        managedCacheChunks = try c.decodeIfPresent(Int.self, forKey: .managedCacheChunks) ?? 0
        managedCacheFreeBytes = try c.decodeIfPresent(Int64.self, forKey: .managedCacheFreeBytes) ?? 0
        mirrorKind = try c.decodeIfPresent(String.self, forKey: .mirrorKind) ?? "none"
        mirrorValid = try c.decodeIfPresent(Bool.self, forKey: .mirrorValid) ?? false
        mirrorChunks = try c.decodeIfPresent(Int.self, forKey: .mirrorChunks) ?? 0
        mirrorBytes = try c.decodeIfPresent(Int64.self, forKey: .mirrorBytes) ?? 0
        mirrorNote = try c.decodeIfPresent(String.self, forKey: .mirrorNote) ?? ""
    }

    var formattedFSType: String {
        switch fsType.lowercased() {
        case "apfs": "APFS"
        case "hfs": "Mac OS Extended (HFS+)"
        case "exfat": "exFAT"
        case "msdos": "FAT32"
        case "ntfs": "NTFS"
        default: fsType.isEmpty ? "Unknown" : fsType.uppercased()
        }
    }

    /// Symlink-safe sum of regular `*.xpakdata` payload bytes inside real (non-symlink)
    /// `<gameDir>/xpak_cache` and `<gameDir>/sp26/xpak_cache` folders.
    /// SteamRIP ships 32 empty KAPI header stubs (`cache_*_2.xpak`) plus a 0-byte
    /// `cache_0_2.xpakdata`, which yields 0 payload bytes and must not block linking.
    static func measureRealXpakDataPayloadBytes(inGameDir gameDir: String) -> Int64 {
        guard !gameDir.isEmpty else { return 0 }
        let fm = FileManager.default
        struct DirIdentity: Hashable {
            let dev: dev_t
            let ino: ino_t
        }
        var seenDirs = Set<DirIdentity>()
        var payloadBytes: Int64 = 0
        let candidates = [
            (gameDir as NSString).appendingPathComponent("xpak_cache"),
            (gameDir as NSString).appendingPathComponent("sp26/xpak_cache")
        ]
        for dirPath in candidates {
            var dsb = stat()
            guard lstat(dirPath, &dsb) == 0, (dsb.st_mode & S_IFMT) == S_IFDIR else { continue }
            guard seenDirs.insert(DirIdentity(dev: dsb.st_dev, ino: dsb.st_ino)).inserted else { continue }
            guard let names = try? fm.contentsOfDirectory(atPath: dirPath) else { continue }
            for name in names where name.lowercased().hasSuffix(".xpakdata") {
                let full = (dirPath as NSString).appendingPathComponent(name)
                var fsb = stat()
                if lstat(full, &fsb) == 0, (fsb.st_mode & S_IFMT) == S_IFREG, fsb.st_size > 0 {
                    payloadBytes += Int64(fsb.st_size)
                }
            }
        }
        return payloadBytes
    }

    func withMeasuredXpakPayload(inGameDir gameDir: String) -> MW4TexturesInspection {
        var copy = self
        if copy.gameDirExists && !gameDir.isEmpty {
            copy.xpakDataPayloadBytes = Self.measureRealXpakDataPayloadBytes(inGameDir: gameDir)
        }
        return copy
    }

    /// True when a real (non-symlink) `xpak_cache` directory contains actual non-zero
    /// `.xpakdata` texture payload data (not merely SteamRIP's 0-byte `.xpakdata` or
    /// empty `cache_*_2.xpak` KAPI header stubs).
    var hasRealNonEmptyXpakCache: Bool {
        let hasRealDir = (xpakCacheExists && !xpakCacheIsSymlink)
            || (sp26XpakCacheExists && !sp26XpakCacheIsSymlink)
        guard hasRealDir else { return false }
        if let payloadBytes = xpakDataPayloadBytes {
            return payloadBytes > 0
        }
        // When payload bytes were not measured separately, require at least one
        // paired `.xpak` + `.xpakdata` shard and non-zero bytes.
        return xpakShardCount > 0 && xpakCacheBytes > 0
    }

    /// True when Goldberg `configs.main.ini` is present with `offline=1`, or a Siliconium backup exists.
    var shouldShowGoldbergToggle: Bool {
        (goldbergIniPresent && goldbergOffline) || goldbergBackupPresent
    }
}

/// Validation result returned by `Contents/Helpers/MW4Textures validate-mirror`.
struct MW4MirrorValidation: Codable, Equatable, Sendable {
    var kind: String = "invalid"
    var valid: Bool = false
    var chunks: Int = 0
    var bytes: Int64 = 0
    var shards: Int = 0
    var note: String = ""

    init(kind: String = "invalid", valid: Bool = false, chunks: Int = 0, bytes: Int64 = 0, shards: Int = 0, note: String = "") {
        self.kind = kind
        self.valid = valid
        self.chunks = chunks
        self.bytes = bytes
        self.shards = shards
        self.note = note
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "invalid"
        valid = try c.decodeIfPresent(Bool.self, forKey: .valid) ?? false
        chunks = try c.decodeIfPresent(Int.self, forKey: .chunks) ?? 0
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        shards = try c.decodeIfPresent(Int.self, forKey: .shards) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// Result returned by `Contents/Helpers/MW4Textures clear-cache`.
struct MW4CacheClearResult: Codable, Equatable, Sendable {
    var ok: Bool = false
    var removedBytes: Int64 = 0
    var removedFiles: Int = 0
    var error: String? = nil

    init(ok: Bool = false, removedBytes: Int64 = 0, removedFiles: Int = 0, error: String? = nil) {
        self.ok = ok
        self.removedBytes = removedBytes
        self.removedFiles = removedFiles
        self.error = error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        removedBytes = try c.decodeIfPresent(Int64.self, forKey: .removedBytes) ?? 0
        removedFiles = try c.decodeIfPresent(Int.self, forKey: .removedFiles) ?? 0
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }
}

/// Modern Warfare 4 Campaign CrossArch graphics, display, aiming and high-res texture preferences.
struct MW4Graphics: Equatable, Sendable {
    static let defaultHDCacheLimitGB = 24
    static let hdCacheLimitOptionsGB = [16, 24, 32, 48, 64]
    static let presetResolutionValues: [String] = ["", "1920 1080", "2560 1440", "3840 2160", "native", "none"]

    var buffering: IW8Preferences.Buffering = .automatic
    var metal = "auto"
    var metalFX = "auto"
    var dlssFg = "auto"
    var resolution = ""
    var reflectionStages = "keep"
    var aimInput = "auto"
    var upscalingQuality: MW4UpscalingQuality = .auto
    var textureQuality: MW4TextureQuality = .auto
    var hdTexturesMode: MW4HDTexturesMode = .off
    var hdCacheDir = ""
    var hdCacheLimitGB = MW4Graphics.defaultHDCacheLimitGB
    var hdMirrorDir = ""
    var hdLinkXpakCache = false
    var hdGoldbergNet = false

    init(_ settings: [String: String] = [:]) {
        buffering = IW8Preferences.Buffering(rawValue: settings["MW4_CA_DRAWABLES"] ?? "") ?? .automatic
        if let v = settings["MW4_D3DM_MTL4"], ["0", "1"].contains(v) { metal = v }
        if let v = settings["MW4_METALFX"], ["0", "1"].contains(v) { metalFX = v }
        if let v = settings["MW4_DLSS_FG"], ["0", "1"].contains(v) { dlssFg = v }
        resolution = settings["MW4_RES"] ?? ""
        if let v = settings["MW4_REFLECTION_STAGES"], ["1", "2", "4"].contains(v) { reflectionStages = v }
        if let v = settings["MW4_AIM_INPUT"], ["controller", "mouse"].contains(v) { aimInput = v }
        if let v = settings["MW4_UPSCALING_QUALITY"], let q = MW4UpscalingQuality(rawValue: v) {
            upscalingQuality = q
        }
        if let v = settings["MW4_TEXTURE_QUALITY"], let q = MW4TextureQuality(rawValue: v) {
            textureQuality = q
        }
        if let v = settings["MW4_HD_TEXTURES"], let mode = MW4HDTexturesMode(rawValue: v) {
            hdTexturesMode = mode
        }
        hdCacheDir = settings["MW4_HD_CACHE_DIR"] ?? ""
        if let rawLimit = settings["MW4_HD_CACHE_LIMIT_GB"],
           let gb = Int(rawLimit),
           (8...128).contains(gb) {
            hdCacheLimitGB = gb
        }
        hdMirrorDir = settings["MW4_HD_MIRROR_DIR"] ?? ""
        hdLinkXpakCache = settings["MW4_HD_LINK_XPAK_CACHE"] == "1"
        hdGoldbergNet = settings["MW4_HD_GOLDBERG_NET"] == "1"
    }

    mutating func syncHDTextureSettings(from other: MW4Graphics) {
        hdTexturesMode = other.hdTexturesMode
        hdCacheDir = other.hdCacheDir
        hdCacheLimitGB = other.hdCacheLimitGB
        hdMirrorDir = other.hdMirrorDir
        hdLinkXpakCache = other.hdLinkXpakCache
        hdGoldbergNet = other.hdGoldbergNet
    }

    func saveHDTextureSettings(to settings: inout [String: String]) {
        settings["MW4_HD_TEXTURES"] = hdTexturesMode == .off ? nil : hdTexturesMode.rawValue
        settings["MW4_HD_CACHE_DIR"] = hdCacheDir.isEmpty ? nil : hdCacheDir
        settings["MW4_HD_CACHE_LIMIT_GB"] = hdCacheLimitGB == Self.defaultHDCacheLimitGB ? nil : String(hdCacheLimitGB)
        settings["MW4_HD_MIRROR_DIR"] = hdMirrorDir.isEmpty ? nil : hdMirrorDir
        settings["MW4_HD_LINK_XPAK_CACHE"] = hdLinkXpakCache ? "1" : nil
        settings["MW4_HD_GOLDBERG_NET"] = hdGoldbergNet ? "1" : nil
    }

    func save(to settings: inout [String: String]) {
        settings["MW4_CA_DRAWABLES"] = buffering == .automatic ? nil : buffering.rawValue
        settings["MW4_D3DM_MTL4"] = metal == "auto" ? nil : metal
        settings["MW4_METALFX"] = metalFX == "auto" ? nil : metalFX
        settings["MW4_DLSS_FG"] = dlssFg == "auto" ? nil : dlssFg
        settings["MW4_RES"] = resolution.isEmpty ? nil : resolution
        settings["MW4_REFLECTION_STAGES"] = reflectionStages == "keep" ? nil : reflectionStages
        settings["MW4_AIM_INPUT"] = aimInput == "auto" ? nil : aimInput
        settings["MW4_UPSCALING_QUALITY"] = upscalingQuality == .auto ? nil : upscalingQuality.rawValue
        settings["MW4_TEXTURE_QUALITY"] = textureQuality == .auto ? nil : textureQuality.rawValue
        saveHDTextureSettings(to: &settings)
    }
}

/// Shared DX12 runtime preferences for MWII, MWIII, and Vanguard (`kit/iw-dx12.sh`).
struct IWDX12Preferences: Equatable {
    static let titleIds: Set<String> = ["mwii", "mwiii", "vanguard"]

    var engine: IW8Preferences.Engine = .crossarch
    var buffering: IW8Preferences.Buffering = .automatic
    var metal = "auto"
    var metalFX = "auto"
    var resolution = ""

    init() {}

    init(_ settings: [String: String], prefix: String) {
        let p = prefix.uppercased()
        // MWII, MWIII, and Vanguard run exclusively on Wine 12 ARM64 CrossArch (macOS 27+).
        engine = .crossarch
        if let v = settings["\(p)_CA_DRAWABLES"] {
            buffering = IW8Preferences.Buffering(rawValue: v) ?? .automatic
        }
        if let v = settings["\(p)_D3DM_MTL4"], ["0", "1"].contains(v) { metal = v }
        if let v = settings["\(p)_METALFX"], ["0", "1"].contains(v) { metalFX = v }
        resolution = settings["\(p)_RES"] ?? ""
    }

    func save(to settings: inout [String: String], prefix: String) {
        let p = prefix.uppercased()
        settings["\(p)_ENGINE"] = nil
        settings["\(p)_CA_DRAWABLES"] = buffering == .automatic ? nil : buffering.rawValue
        settings["\(p)_D3DM_MTL4"] = metal == "auto" ? nil : metal
        settings["\(p)_METALFX"] = metalFX == "auto" ? nil : metalFX
        settings["\(p)_RES"] = resolution.isEmpty ? nil : resolution
    }
}

enum IWDX12Runtime: Equatable {
    case crossarch, needsGPTK4, needsMacOS27

    static func resolve(_ settings: [String: String], prefix: String,
                        nativeKit: Bool, crossArchKit: Bool,
                        macOSMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> Self {
        guard macOSMajor >= 27 else { return .needsMacOS27 }
        return crossArchKit ? .crossarch : .needsGPTK4
    }

    var needsRosetta: Bool { false }

    func automaticMetal(macOS: Int, memoryGB: Int = IW8Runtime.hostMemoryGB) -> Int {
        macOS >= 27 ? 4 : 3
    }

    func description(_ prefs: IWDX12Preferences, macOS: Int, memoryGB: Int = IW8Runtime.hostMemoryGB) -> String {
        switch self {
        case .crossarch:
            let metal = prefs.metal == "auto" ? automaticMetal(macOS: macOS, memoryGB: memoryGB) : (prefs.metal == "1" ? 4 : 3)
            return "CrossArch · Wine 12 · GPTK 4 · Metal \(metal)" + (prefs.metalFX == "0" ? "" : " · MetalFX") + " · Direct"
        case .needsGPTK4:
            return "GPTK 4 CrossArch required"
        case .needsMacOS27:
            return "macOS 27 required"
        }
    }
}

/// Validation helper for the Steam Library online anti-cheat ban risk warning popup
/// (Modern Warfare (2019) and Black Ops Cold War).
enum MW19BanWarning {
    static let steamProtectedIds: [String] = ["mw19", "coldwar"]

    static func requiresWarning(steamTitleId: String) -> Bool {
        steamProtectedIds.contains(steamTitleId)
    }

    static func displayName(for titleIds: [String]) -> String {
        let ordered = steamProtectedIds.filter { titleIds.contains($0) }
        switch ordered {
        case ["mw19"]:
            return "Call of Duty: Modern Warfare (2019)"
        case ["coldwar"]:
            return "Call of Duty: Black Ops Cold War"
        case ["mw19", "coldwar"]:
            return "Call of Duty: Modern Warfare (2019) & Black Ops Cold War"
        default:
            return "Call of Duty: Modern Warfare (2019)"
        }
    }

    enum Action: Equatable, Sendable {
        case play
        case download

        var actionLabel: String {
            switch self {
            case .play: "Play"
            case .download: "Download"
            }
        }

        var reminderLine: String {
            "Enter \"Yes\" (case-sensitive) to enable Accept. This warning appears every time you click \(actionLabel)."
        }
    }

    static func isConfirmed(_ input: String) -> Bool {
        input.trimmingCharacters(in: .whitespacesAndNewlines) == "Yes"
    }
}

/// Keep these choices in sync with mw19_resolve_engine and sil_iw8_crossarch_metal.
struct IW8Preferences: Equatable {
    enum Engine: String { case auto, rosetta, crossarch }
    enum Buffering: String { case automatic, double = "2", triple = "3" }
    var engine: Engine = .crossarch
    var buffering: Buffering = .automatic
    var metal = "auto"
    var metalFX = "auto"
    var resolution = ""

    init() {}

    init(_ settings: [String: String], warzone: Bool) {
        let prefix = warzone ? "IW8MOD" : "MW19"
        // Both IW8-Mod (Warzone) and Modern Warfare (2019) run exclusively on Wine 12 ARM64 CrossArch (macOS 27+).
        engine = .crossarch
        if warzone {
            resolution = settings["IW8MOD_RES"] ?? ""
        }
        if let value = settings["\(prefix)_D3DM_MTL4"], ["0", "1"].contains(value) { metal = value }
        if let value = settings["\(prefix)_METALFX"], ["0", "1"].contains(value) { metalFX = value }
        if let raw = settings["\(prefix)_CA_DRAWABLES"] ?? (warzone ? settings["IW8MOD_MAX_DRAWABLES"] : nil) {
            buffering = Buffering(rawValue: raw) ?? .automatic
        }
    }

    func save(to settings: inout [String: String], warzone: Bool) {
        let prefix = warzone ? "IW8MOD" : "MW19"
        if warzone {
            // Clear any legacy Rosetta/FEX/drawables/fast-IR switches on save.
            settings["IW8MOD_ENGINE"] = nil
            settings["IW8MOD_GPTK4"] = nil
            settings["IW8MOD_FEX"] = nil
            settings["IW8MOD_MAX_DRAWABLES"] = nil
            settings["IW8MOD_FAST_IR"] = nil
            settings["IW8MOD_RES"] = resolution.isEmpty ? nil : resolution
        } else {
            settings["MW19_ENGINE"] = nil
        }
        settings["\(prefix)_D3DM_MTL4"] = metal == "auto" ? nil : metal
        settings["\(prefix)_METALFX"] = metalFX == "auto" ? nil : metalFX
        settings["\(prefix)_CA_DRAWABLES"] = buffering == .automatic ? nil : buffering.rawValue
    }

    init(iw8x settings: [String: String]) {
        engine = .crossarch
        resolution = settings["IW8X_RES"] ?? ""
        if let value = settings["IW8X_D3DM_MTL4"], ["0", "1"].contains(value) { metal = value }
        if let value = settings["IW8X_METALFX"], ["0", "1"].contains(value) { metalFX = value }
        if let raw = settings["IW8X_CA_DRAWABLES"] {
            buffering = Buffering(rawValue: raw) ?? .automatic
        }
    }

    func saveIW8x(to settings: inout [String: String]) {
        settings["IW8X_RES"] = resolution.isEmpty ? nil : resolution
        settings["IW8X_D3DM_MTL4"] = metal == "auto" ? nil : metal
        settings["IW8X_METALFX"] = metalFX == "auto" ? nil : metalFX
        settings["IW8X_CA_DRAWABLES"] = buffering == .automatic ? nil : buffering.rawValue
    }

    static let controllerSetup = "Connect your controller before launch, then select Controller as the input device in the game."
    static let supportedControllers = "DualShock 4, DualSense, DualSense Edge, Xbox, Switch Pro, Joy-Con and 8BitDo controllers over USB or Bluetooth."
    static let controllers = controllerSetup + " Supported models include " + supportedControllers
    static let versions = "Requires macOS 27+ and Apple GPTK 4 (CrossArchitecture). Supported builds: 1.38 (MP + Warzone), 1.44 (Warzone), and 1.64 / 1.67 (Warzone)."
    static let v138 = "Build 1.38 (MP + Warzone) runs on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 (Metal 3) in its own Wine prefix. Multiplayer and Rebirth Island are supported; Verdansk map loading is still under investigation."
    static let verdansk = "Build 1.44 (Warzone) runs on macOS 27+ with Wine 12 ARM64 CrossArch + Apple GPTK 4 + Metal Direct scanout in its own Wine prefix. Let shaders finish installing on the title screen."
    static let warzoneWarning = "Supported builds: 1.38 (MP + Warzone), 1.44 (Warzone), and 1.64 / 1.67 (Warzone)."
}

enum IW8Runtime: Equatable {
    case crossarch, needsGPTK4, needsMacOS27

    static func resolve(_ settings: [String: String], warzone: Bool, hasDriver: Bool = true,
                        nativeKit: Bool, crossArchKit: Bool,
                        buildFamily: IW8BuildFamily = .unknown,
                        steamMW19: Bool = false,
                        macOSMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> Self {
        guard macOSMajor >= 27 else { return .needsMacOS27 }
        return crossArchKit ? .crossarch : .needsGPTK4
    }

    var needsRosetta: Bool { false }

    func verdanskProgress(seconds: Int) -> String? {
        guard self == .crossarch, seconds >= 15 else { return nil }
        let elapsed = "\(seconds / 60) min \(seconds % 60) s"
        return "Opening Verdansk · \(elapsed) elapsed"
    }

    func v138Progress(seconds: Int) -> String? {
        guard self == .crossarch, seconds >= 15 else { return nil }
        let elapsed = "\(seconds / 60) min \(seconds % 60) s"
        return "Opening MW2019 1.38 · \(elapsed) elapsed"
    }

    var verdanskWarning: String? {
        switch self {
        case .crossarch: return nil
        case .needsMacOS27: return "Verdansk requires macOS 27 or later with Wine 12 ARM64 CrossArch and Apple GPTK 4."
        case .needsGPTK4: return "Import the full Apple GPTK 4 disk image (with CrossArchitecture) to play Verdansk."
        }
    }

    var v138Warning: String? {
        switch self {
        case .crossarch: return nil
        case .needsMacOS27: return "MW2019 v1.38 requires macOS 27 or later with Wine 12 ARM64 CrossArch and Apple GPTK 4."
        case .needsGPTK4: return "Import the full Apple GPTK 4 disk image (with CrossArchitecture) to play MW2019 v1.38."
        }
    }

    static var hostMemoryGB: Int {
        Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
    }

    func automaticMetal(macOS: Int, warzone: Bool, isVerdansk: Bool, isV138: Bool = false, memoryGB: Int = IW8Runtime.hostMemoryGB) -> Int {
        if self == .crossarch && (!warzone || isVerdansk || isV138) { return 3 }
        return macOS >= 27 ? 4 : 3
    }

    func description(_ preferences: IW8Preferences, macOS: Int, warzone: Bool, isVerdansk: Bool, isV138: Bool = false, steamMW19: Bool = false, memoryGB: Int = IW8Runtime.hostMemoryGB) -> String {
        switch self {
        case .crossarch:
            let automatic = automaticMetal(macOS: macOS, warzone: warzone, isVerdansk: isVerdansk, isV138: isV138, memoryGB: memoryGB)
            let metal = preferences.metal == "auto" ? automatic : (preferences.metal == "1" ? 4 : 3)
            return "CrossArch · Wine 12 · GPTK 4 · Metal \(metal)" + (preferences.metalFX == "0" ? "" : " · MetalFX") + " · Direct"
        case .needsGPTK4: return "GPTK 4 CrossArch required"
        case .needsMacOS27: return "macOS 27 required"
        }
    }
}

// MARK: - Patches

/// A fix the launcher applies; on by default. `key` is its settings.conf
/// name (read by launch.sh), `offValue` what turns it off.
struct Patch: Identifiable {
    let key: String
    var legacyKey: String? = nil
    var offValue = "0"
    var onValue = "1"
    var defaultOn = true
    let title: String
    let info: String
    let games: Set<Game>
    var id: String { key }

    func isEnabled(in settings: [String: String]) -> Bool {
        if let v = settings[key], !v.isEmpty { return v != offValue }
        if let legacyKey, let v = settings[legacyKey], !v.isEmpty { return v != offValue }
        return defaultOn
    }

    func apply(_ desired: Bool, to settings: inout [String: String]) {
        if let legacyKey { settings[legacyKey] = nil }
        if !defaultOn {
            if key == "MWR_PRELOAD" {
                if desired {
                    settings[key] = onValue
                } else if settings[key] != nil {
                    settings[key] = offValue
                }
            } else {
                settings[key] = desired ? onValue : nil
            }
        } else {
            settings[key] = desired ? nil : offValue
        }
    }
}

extension Patch {
    static let smartDisplayInfo = "Smart HiDPI keeps your desktop sharp for BO2 and most games on mtld3d or WineMetalGL. On scaled displays, DXVK and demanding Direct3D 11 and 12 games use 1x to reduce GPU load. Your display mode returns when you quit."

    static let all: [Patch] = [
        Patch(key: "X87", title: "x87 acceleration",
              info: "Runs the games' old x87 floating-point maths as native ARM code with athei's x87sidecar (based on Lifeisawful's rosettax87), instead of Rosetta's slow emulation. The biggest frame-rate gain.",
              games: [.waw, .bo1, .bo2, .iw5, .iw4, .ownFiles]),
        Patch(key: "EXEC_ON_DEMAND", title: "Fast code execution",
              info: "Plutonium turns off DEP, so Wine would make the game's whole memory executable at once, which makes Rosetta re-check it constantly (BO2 ran in slow motion). Our engine makes each page executable only when it is first run.",
              games: [.waw, .bo1, .bo2, .iw5, .iw4, .horizonmw, .ownFiles, .boiii]),
        Patch(key: "RUMBLE_FIX", title: "Controller vibration without input delay",
              info: "Every vibration command is a round trip to the controller, and Wine made the controller's input wait for it twice: in XInput (the game waited too) and in its HID bus driver (winebus), which held the device lock during the write and so held back every stick and button report. Aiming and shooting lagged whenever the controller rumbled. Ours sends vibration from its own thread and writes it without blocking input.",
              games: [.waw, .bo1, .bo2, .iw5, .iw4, .horizonmw, .ownFiles, .boiii]),
        Patch(key: "RAW_INPUT", title: "Raw mouse input",
              info: "Reads the mouse directly, without macOS pointer acceleration or smoothing, so aim follows your hand 1:1.",
              games: [.waw, .bo1, .bo2, .ownFiles]),
        Patch(key: "CONSOLE_AIM", title: "Console controller aim",
              info: "Makes the controller aim like on the consoles: turn acceleration, the console's turn speeds (slower up/down and while aiming down sights) and aim assist (slowdown and lock-on over targets). Applies to zombies, campaign and multiplayer; mouse aim is not affected.",
              games: [.waw, .bo1, .bo2, .ownFiles]),
        Patch(key: "DISPLAY_MODE", title: "Smart display mode in fullscreen",
              info: smartDisplayInfo,
              games: [.waw, .bo1, .bo2, .iw5, .iw4, .cod4x, .ownFiles, .boiii]),
        Patch(key: "HIDE_ON_CMDTAB", title: "Hide fullscreen game on Cmd+Tab",
              info: "Automatically hides fullscreen games when you switch to another app so your desktop stays clean. Turn off if you want to capture or stream the game window directly in Discord's Applications tab or OBS.",
              games: [.waw, .bo1, .bo2, .iw5, .iw4, .cod4x, .iw6x, .s1x, .iw7mod, .horizonmw, .ownFiles, .boiii]),
        Patch(key: "D3D9_MTLD3D", title: "Direct Metal renderer (mtld3d)",
              info: "Translates Direct3D 9 straight to Apple Metal instead of Vulkan/MoltenVK (patched mtld3d v0.15.5, macOS 15+). Uses up to 45% less memory, loads shader caches in under a second, keeps HiDPI sharp on scaled displays, and reduces GPU frame times. Turn off to fall back to DXVK + MoltenVK.",
              games: [.waw, .bo1, .iw5, .iw4, .cod4x, .ownFiles]),
        Patch(key: "MSAA_FIX", title: "Supported anti-aliasing",
              info: "Apple GPUs support up to 4x MSAA; higher settings in the games' configs are lowered to 4x so the game does not fall back or render wrongly.",
              games: [.waw, .bo1, .bo2, .iw5, .iw4, .ownFiles]),
        // Black Ops
        Patch(key: "BO1_ASYNC", title: "Background shader compilation",
              info: "New shaders compile on separate threads instead of stopping the frame that needs them.",
              games: [.waw, .bo1, .iw4]),
        Patch(key: "BO1_WARM", title: "Compile shaders while the map loads",
              info: "Enables the game's shader preparation pass. On supported T5 Multiplayer builds, faster map loading runs this pass in parallel.",
              games: [.bo1]),
        Patch(key: "BO1_SHADER_CACHE", title: "Persistent shader caches",
              info: "Keeps compiled shaders between runs (DXVK's pipeline list and MoltenVK's translated shaders, in eight parallel caches) and merges pipeline lists from older setups, so maps you have played load and run without compiling again.",
              games: [.waw, .bo1, .iw4]),
        Patch(key: "BO1_MP_FAST_LOAD", title: "Faster Multiplayer map loading",
              info: "Compiles shaders in parallel during the server map's loading pass on supported versions. On other versions, DXVK uses its existing cache during loading.",
              games: [.bo1]),
        Patch(key: "BO1_METAL_PARALLEL", title: "Parallel Metal compilation",
              info: "Lets Metal compile shaders on every CPU core at once instead of a few at a time.",
              games: [.waw, .bo1, .iw4]),
        Patch(key: "BO1_NO_SHADOWS", title: "Shadow freeze fix",
              info: "Turns off the dynamic shadow maps, which froze Black Ops under DXVK on Apple GPUs.",
              games: [.bo1]),
        Patch(key: "STREAM", offValue: "1", title: "Load all textures up front",
              info: "Turns off texture streaming: every texture loads at full detail with the map instead of popping in (late-loading or black textures). Uses about 1.4 GB of memory.",
              games: [.bo1]),
        Patch(key: "BO1_VIDMEM", title: "Full video memory",
              info: "Black Ops reads its video memory through DirectDraw, where Wine reported 128 MB and the game capped texture quality to fit. It now sees 4 GB.",
              games: [.waw, .bo1]),
        Patch(key: "BO1_XAUDIO", title: "Gunfire sound fix",
              info: "Uses the XAudio2 from the game's own DirectX redistributable: with Wine's, Black Ops plays no gunfire sounds. Also used by Steam's Black Ops (campaign, Zombies and Multiplayer).",
              games: [.bo1]),
        // Black Ops II
        Patch(key: "BO2_MOUSE_LAG_FIX", title: "Fix mouse lag",
              info: "Enables Plutonium's fix for hitches when aiming with high-polling-rate mice in Black Ops II Zombies and Multiplayer.",
              games: [.bo2]),
        Patch(key: "BO2_ASYNC", title: "Background shader compilation",
              info: "DXMT compiles new Metal pipelines on separate threads instead of stopping the frame that needs them.",
              games: [.bo2, .ownFiles, .boiii]),
        Patch(key: "BO2_FRAME_PACING", title: "Frame pacing",
              info: "DXMT paces frames evenly at the frame-rate cap (the monitor's refresh rate by default) instead of letting them bunch up.",
              games: [.bo2, .ownFiles, .boiii]),
        Patch(key: "BO2_HW_PROFILE", title: "Safe hardware profile",
              info: "Starts Black Ops II with a blank hardware profile so it detects settings Apple GPUs support (otherwise it can pick 8x MSAA, which they do not have).",
              games: [.bo2, .ownFiles]),
        Patch(key: "BO2_XAUDIO", title: "Gunfire sound fix",
              info: "Uses native XAudio2 2.7 from the game's own DirectX redistributable so audio initializes reliably and gunfire plays on every Mac. Also used by Steam and Own Files Black Ops II (Campaign, Zombies and Multiplayer).",
              games: [.bo2]),
        // Modern Warfare 3 (Direct3D 9)
        Patch(key: "IW5_GRAPHICS", title: "Full-detail first start",
              info: "On its first start Modern Warfare 3 gets fullscreen at your display's size, VSync, 2x anti-aliasing, 16x anisotropic filtering and full-resolution textures. Only once: the game's options rule.",
              games: [.iw5]),
        Patch(key: "IW5_ASYNC", title: "Background shader compilation",
              info: "DXVK compiles Modern Warfare 3's new Direct3D 9 pipelines on separate threads instead of stopping the frame that needs them, so first-time effects, explosions and new areas do not stutter.",
              games: [.iw5]),
        Patch(key: "IW5_SHADER_CACHE", title: "Persistent shader caches",
              info: "Keeps compiled shaders between runs: DXVK's pipeline state cache and MoltenVK's translated Metal shaders. Maps you have played load and run without compiling every shader again.",
              games: [.iw5]),
        Patch(key: "IW5_METAL_PARALLEL", title: "Parallel Metal compilation",
              info: "Lets Metal compile shaders on every CPU core at once instead of a few at a time, so the first map load and new effects compile faster.",
              games: [.iw5]),
        Patch(key: "PLUTONIUM_NATIVE_FASTDL", title: "Native FastDL & Instant Join",
              info: "When joining a server from Siliconium's server browser or Connect by IP:Port, checks and downloads missing mod or custom-map files natively on macOS in parallel before launch (Plutonium, IW4X, BOIII/Ezz, Horizon MW) and pre-mounts installed mods via +set fs_game (Plutonium, IW4X, CoD4X, Horizon MW) to avoid in-game vid_restart stalls. Zero changes to game or client binaries.",
              games: [.waw, .bo1, .bo2, .iw5, .cod4x, .iw4, .boiii, .horizonmw]),
        // Modern Warfare 2 (IW4X)
        Patch(key: "IW4_GRAPHICS", title: "Full-detail first start",
              info: "Uses Direct3D 9Ex under DXVK. On the first start, sets up fullscreen, VSync, 4x anti-aliasing and full-resolution textures.",
              games: [.iw4]),
        Patch(key: "IW4_SCREEN", title: "Fit the display",
              info: "Sets Modern Warfare 2 to your display's resolution and refresh rate every time it starts, and marks its \"Set Optimal Settings?\" check as done, so it neither waits on that question nor opens in a small 960×600 window.",
              games: [.iw4]),
        Patch(key: "IW4_MENU_CURSOR", title: "Native menu cursor",
              info: "Uses the system pointer in IW4X menus. In-game raw mouse input is unaffected.",
              games: [.iw4]),
        Patch(key: "WAW_SCREEN", title: "Fit the display",
              info: "World at War's \"Set Optimal Settings?\" prompt can leave it at 960×600 even in fullscreen; every launch it runs fullscreen at your display's resolution instead.",
              games: [.waw]),
        Patch(key: "WAW_XAUDIO", title: "Original music & sound fix (XAudio2 2.0)",
              info: "Uses native XAudio2 2.0 from the DirectX redistributable so round music, power-ups and the Mystery Box are not silent. Also used by Steam and Own Files World at War.",
              games: [.waw]),
        Patch(key: "BO1_SKIP_INTRO", offValue: "1", title: "Play the intro movie",
              info: "Plays Black Ops' startup intro movie when the game opens. Turn off to skip straight to the menu.",
              games: [.bo1]),
        Patch(key: "SKIP_INTRO", title: "Skip the intro movies",
              info: "Goes straight to the menu: the publisher and studio logo movies are not played when the game starts.",
              games: [.waw, .bo2, .iw5, .ownFiles]),
        Patch(key: "SETTINGS_GUARD", title: "Keep settings on \"Set Optimal Settings?\"",
              info: "When the game thinks the hardware changed (for example a profile copied from a Windows PC), it asks \"Set Optimal Settings?\". Answering Yes would replace Siliconium's settings with the game's guesses for an unknown GPU (lower resolution, no anti-aliasing, a 60 Hz mode). With this on, Yes keeps your settings exactly like No.",
              games: [.waw, .bo1, .iw5, .iw4]),
        Patch(key: "CURSOR_FIX", title: "Smooth frame rate with fast mice (macOS 26+)",
              info: "On macOS 26 and later, hiding the cursor makes every frame wait on mouse movement, so a 1000 Hz mouse lowered the frame rate. Black Ops II's invisible-cursor fix is applied to this game too. No effect on macOS 15.",
              games: [.waw, .bo1, .iw5, .iw4, .horizonmw, .ownFiles, .boiii]),
        Patch(key: "IW6_TUNE", title: "Apple GPU tuning (Ghosts)",
              info: "Ghosts never loads NVIDIA's HBAO+, TXAA and APEX libraries (NVIDIA-only), and starts once with tessellation and motion blur off, the heaviest work for Apple GPUs. The game's options can turn them back on.",
              games: [.ownFiles]),
        Patch(key: "H1_DXMT_FIX", title: "Modern Warfare Remastered DXMT fix",
              info: "Modern Warfare Remastered creates depth-only tessellation pipelines that abort stock DXMT. Siliconium's unified DXMT carries the tessellation translator fix, and this switch adds the mesh-pipeline Direct3D 11 DLL fix for h1_sp64_ship.exe.",
              games: [.ownFiles]),
        Patch(key: "H2_DXMT_FIX", title: "MW2 Remastered DXMT fix",
              info: "Modern Warfare 2 Remastered creates depth-only tessellation pipelines that abort stock DXMT. This switch applies Siliconium's mesh-pipeline Direct3D 11 DLL fix to h2-mod.exe.",
              games: [.ownFiles]),
        Patch(key: "H2_TLS_FIX", title: "MW2 Remastered H2-Mod TLS fix",
              info: "Under Rosetta 2, H2-Mod's background startup thread can detach while MW2CR.exe is still unpacking and re-enter its Arxan TLS callback, crashing at 0x180264B30. Siliconium loads a small dwmapi shim for h2-mod.exe alone to guard the TLS callback until unpacking completes.",
              games: [.ownFiles]),
        // Black Ops III (Windows)
        Patch(key: "BOIII_GRAPHICS", title: "Full-detail first start",
              info: "On its first start Black Ops III's auto-detect does not know Apple GPUs and picks half resolution with no shadows. Instead it starts fullscreen at your display's native size and refresh rate with shadows, ambient occlusion, SMAA, and balanced render scale (80% on 1440p, 70% on 4K, keeping crisp native menus/HUD while volumetric lighting and subsurface scattering start off). Only once: the game's own options rule afterwards.",
              games: [.boiii]),
        Patch(key: "BOIII_SCREEN", title: "Fullscreen at your display's refresh rate",
              info: "Every start: fullscreen at your display's size and refresh rate, and the frame cap at that rate. Black Ops III's own default cap is 60 FPS (MaxFPS, and Ezz's com_maxfps), and a crash or the launcher could leave it in a window.",
              games: [.boiii]),
        // CoD4X
        Patch(key: "COD4X_STEAM", title: "Steam for servers that require it",
              info: "Some CoD4X servers only let you in while Steam is running (\"Steam is not installed\" or \"Steam is not running\"). When Steam for Windows is set up in the Steam section and signs in by itself, Play CoD4X starts it in the background first. Without it, CoD4X plays on every server that does not require Steam.",
              games: [.cod4x]),
        // IW6X (Ghosts via CB Launcher)
        Patch(key: "IW6X_HWBP64", title: "Online sign-in fix (Rosetta HW breakpoints)",
              info: "Emulates 64-bit hardware execution breakpoints under Rosetta 2 so Ghosts Online Play finishes connecting instead of hanging.",
              games: [.iw6x]),
        Patch(key: "IW6X_TUNE", title: "Apple GPU tuning",
              info: "Disables NVIDIA-only HBAO+, TXAA, and APEX libraries plus SSAO, tessellation, and subdivision (which page-fault Apple GPUs under DXMT), and starts with motion blur off in players2/config.cfg and players2/config_mp.cfg.",
              games: [.iw6x]),
        Patch(key: "IW6X_GPU_ID", title: "AMD GPU ID compatibility",
              info: "Reports a standard AMD GPU device ID to Ghosts so IW6X enables full-detail graphics presets cleanly instead of locking textures to low resolution.",
              games: [.iw6x]),
        Patch(key: "IW6X_SCREEN", title: "Fit the display",
              info: "Every start: runs Ghosts in borderless fullscreen at your display's size and held refresh rate (players2/config.cfg and players2/config_mp.cfg), preserving framed windowed mode if chosen in-game. Off: the game keeps what it saved.",
              games: [.iw6x]),
        Patch(key: "IW6X_DISPLAY_MODE", title: "Native display mode in fullscreen",
              info: "While Ghosts runs, the display uses a 1x mode of your desktop's size at its best refresh rate (a scaled HiDPI desktop is otherwise slower and capped lower); your desktop's mode comes back when the game ends.",
              games: [.iw6x]),
        Patch(key: "IW6X_ASYNC", title: "Background shader compilation",
              info: "New shaders are compiled in the background instead of stopping the frame (fewer hitches the first time an effect or map loads).",
              games: [.iw6x]),
        Patch(key: "IW6X_FRAME_PACING", title: "Frame pacing",
              info: "DXMT spaces frames evenly at the frame-rate cap (your display's refresh rate by default).",
              games: [.iw6x]),
        // S1X Client (Advanced Warfare via CB Launcher)
        Patch(key: "S1X_HWBP64", title: "Online sign-in fix (Rosetta HW breakpoints)",
              info: "Emulates 64-bit hardware execution breakpoints under Rosetta 2 so Advanced Warfare Online Play finishes connecting instead of hanging.",
              games: [.s1x]),
        Patch(key: "S1X_DXMT_FIX", title: "Advanced Warfare's DXMT fixes",
              info: "Advanced Warfare creates depth-only tessellation pipelines that abort stock DXMT. Siliconium's unified DXMT carries the tessellation translator fix, and this switch adds the mesh-pipeline Direct3D 11 DLL fix for S1X. Turn off only for testing.",
              games: [.s1x]),
        Patch(key: "S1X_NETSTATE", title: "Cached network state fix (MP/Zombies)",
              info: "Caches Wine's InternetGetConnectedState calls instead of enumerating all Mac network adapters every frame, eliminating periodic stalls in Multiplayer, Exo Zombies, and Exo Survival.",
              games: [.s1x]),
        Patch(key: "S1X_SCREEN", title: "Fit the display",
              info: "Every start: sets Advanced Warfare to fullscreen at your display's size and held refresh rate in players2/config.cfg and players2/config_mp.cfg. Off: the game keeps what it saved.",
              games: [.s1x]),
        Patch(key: "S1X_DISPLAY_MODE", title: "Native display mode in fullscreen",
              info: "While Advanced Warfare runs, the display uses a 1x mode of your desktop's size at its best refresh rate (a scaled HiDPI desktop is otherwise slower and capped lower); your desktop's mode comes back when the game ends.",
              games: [.s1x]),
        Patch(key: "S1X_ASYNC", title: "Background shader compilation",
              info: "New shaders are compiled in the background instead of stopping the frame (fewer hitches the first time an effect or map loads).",
              games: [.s1x]),
        Patch(key: "S1X_FRAME_PACING", title: "Frame pacing",
              info: "DXMT spaces frames evenly at the frame-rate cap (your display's refresh rate by default).",
              games: [.s1x]),
        // IW7-Mod
        Patch(key: "IW7MOD_DXMT_FIX", title: "Infinite Warfare's DXMT fixes",
              info: "Infinite Warfare creates depth-only tessellation pipelines that aborted stock DXMT during shader preload. Siliconium's unified DXMT already carries the tessellation translator fix, and this switch adds the mesh-pipeline Direct3D 11 DLL fix for Infinite Warfare. Turn off only for testing.",
              games: [.iw7mod]),
        Patch(key: "IW7MOD_SCREEN", title: "Fit the display",
              info: "Every start: the game's resolution is your display's size and its refresh rate the one Siliconium holds, written into its profile (players2/config_mp.cfg). Off: the game keeps what it saved.",
              games: [.iw7mod]),
        Patch(key: "IW7MOD_DISPLAY_MODE", title: "Native display mode in fullscreen",
              info: "While the game runs, the display uses a 1x mode of your desktop's size at its best refresh rate (a scaled HiDPI desktop is otherwise slower and capped lower); your desktop's mode comes back when the game ends.",
              games: [.iw7mod]),
        Patch(key: "IW7MOD_ASYNC", title: "Background shader compilation",
              info: "New shaders are compiled in the background instead of stopping the frame (a short hitch the first time an effect appears).",
              games: [.iw7mod]),
        Patch(key: "IW7MOD_FRAME_PACING", title: "Frame pacing",
              info: "DXMT spaces frames evenly at the frame-rate cap (your display's refresh rate by default).",
              games: [.iw7mod]),
        // Horizon MW (Modern Warfare Remastered Multiplayer)
        Patch(key: "HMW_DXMT_FIX", title: "Modern Warfare Remastered DXMT fixes",
              info: "Modern Warfare Remastered creates depth-only tessellation pipelines that abort stock DXMT. Siliconium's unified DXMT already carries the tessellation translator fix, and this switch adds the mesh-pipeline Direct3D 11 DLL fix for Horizon MW.",
              games: [.horizonmw]),
        Patch(key: "MWR_PRELOAD", offValue: "0", onValue: "1", defaultOn: false,
              title: "Preload shaders during loading",
              info: "Enables Modern Warfare Remastered's shader preloading during map loading and cinematics to prevent missing shaders, black surfaces, and pop-in under DXMT. Turn off for faster map loads.",
              games: [.horizonmw]),
        Patch(key: "HMW_SCREEN", title: "Fit the display",
              info: "Runs Horizon MW in borderless fullscreen (clean Cmd+Tab, screenshots and screen recording) on your primary monitor at your display's refresh rate, preserving the resolution you choose in-game (players2/config_mp.cfg). Off: the game keeps what it saved.",
              games: [.horizonmw]),
        Patch(key: "HMW_DISPLAY_MODE", title: "Native display mode in fullscreen",
              info: "While Horizon MW runs, the display uses a 1x mode of your desktop's size at its best refresh rate (a scaled HiDPI desktop is otherwise slower and capped lower); your desktop's mode comes back when the game ends.",
              games: [.horizonmw]),
        Patch(key: "HMW_ASYNC", title: "Background shader compilation",
              info: "New shaders are compiled in the background instead of stopping the frame (fewer hitches the first time an effect or map loads).",
              games: [.horizonmw]),
        Patch(key: "HMW_FRAME_PACING", title: "Frame pacing",
              info: "DXMT spaces frames evenly at the frame-rate cap (your display's refresh rate by default).",
              games: [.horizonmw]),
        // IW8-Mod (Modern Warfare 2019 — Wine 12 ARM64 CrossArch + GPTK 4)
        Patch(key: "IW8MOD_BINK_FIX", title: "Reduce colored blocks in cutscenes (Bink 2)",
              info: "Patches bink2w64.dll in memory at runtime (never modifies game files) to use synchronous CPU decoding, eliminating pixelated colored macroblocks in intro and loading videos.",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_D3DM_FAST_IR", legacyKey: "IW8MOD_FAST_IR", defaultOn: false,
              title: "Experimental fast D3DMetal IR (may flicker)",
              info: "Disables D3DMetal shader bounds, position-invariance, and NaN/Inf clamping passes for slightly higher GPU FPS using a separate shader cache. Leave off (recommended) to prevent in-map texture flickering and shiny black/cyan pixel blocks on faces and bright lights.",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_PERF_TUNE", title: "Hardware-adaptive Apple Silicon preset",
              info: "Adapts rendering, textures, shadows, worker threads, and VRAM budget to your Mac. Verdansk keeps your texture streaming and NVIDIA Reflex choices; the low-memory preset limits streaming on Caldera. Siliconium automatically answers No to the English “Set Optimal Settings?” prompt to keep your preset.",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_BORDERLESS", title: "Borderless fullscreen",
              info: "Uses borderless fullscreen in the game profile to keep Metal Direct scanout and clean Cmd+Tab active.",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_MIC_CAPTURE", defaultOn: false,
              title: "Allow microphone input (disables Direct scanout)",
              info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat.",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_REFLEX_SLEEP", title: "Reflex Sleep FPS pacing (GPTK 4)",
              info: "Paces frames when the game requests NVIDIA Reflex sleep caps (such as 60 FPS menus and 5 FPS unfocused windows) on GPTK 4. Turn off if troubleshooting frame pacing or a future GPTK update.",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_HUD", defaultOn: false,
              title: "Metal Performance HUD",
              info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Modern Warfare (2019).",
              games: [.iw8mod]),
        Patch(key: "IW8MOD_DISPLAY_MODE", title: "Smart display mode in fullscreen",
              info: smartDisplayInfo,
              games: [.iw8mod]),
        // IW8x (Modern Warfare 2019 Online Client — Wine 12 ARM64 CrossArch + GPTK 4)
        Patch(key: "IW8X_BINK_FIX", title: "Reduce colored blocks in cutscenes (Bink 2)",
              info: "Patches bink2w64.dll in memory at runtime (never modifies game files) to use synchronous CPU decoding, eliminating pixelated colored macroblocks in intro and loading videos.",
              games: [.iw8x]),
        Patch(key: "IW8X_D3DM_FAST_IR", defaultOn: false,
              title: "Experimental fast D3DMetal IR (may flicker)",
              info: "Disables D3DMetal shader bounds, position-invariance, and NaN/Inf clamping passes for slightly higher GPU FPS using a separate shader cache. Leave off (recommended) to prevent in-map texture flickering and shiny black/cyan pixel blocks on faces and bright lights.",
              games: [.iw8x]),
        Patch(key: "IW8X_PERF_TUNE", title: "Hardware-adaptive Apple Silicon preset",
              info: "Adapts rendering, textures, shadows, worker threads, and VRAM budget to your Mac.",
              games: [.iw8x]),
        Patch(key: "IW8X_BORDERLESS", title: "Borderless fullscreen",
              info: "Uses borderless fullscreen in the game profile to keep Metal Direct scanout and clean Cmd+Tab active.",
              games: [.iw8x]),
        Patch(key: "IW8X_MIC_CAPTURE", defaultOn: false,
              title: "Allow microphone input (disables Direct scanout)",
              info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat.",
              games: [.iw8x]),
        Patch(key: "IW8X_REFLEX_SLEEP", title: "Reflex Sleep FPS pacing (GPTK 4)",
              info: "Paces frames when the game requests NVIDIA Reflex sleep caps (such as 60 FPS menus and 5 FPS unfocused windows) on GPTK 4. Turn off if troubleshooting frame pacing or a future GPTK update.",
              games: [.iw8x]),
        Patch(key: "IW8X_HUD", defaultOn: false,
              title: "Metal Performance HUD",
              info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Modern Warfare (2019) via IW8x.",
              games: [.iw8x]),
        Patch(key: "IW8X_DISPLAY_MODE", title: "Smart display mode in fullscreen",
              info: smartDisplayInfo,
              games: [.iw8x]),
        Patch(key: "BOIII_SAFE_LUA", title: "Ask before unsafe Lua",
              info: "Some Workshop mods and modded servers use \"unsafe\" Lua functions: reading and writing files, running system commands, loading DLLs. boiii asks first (\"Unsafe Lua Function Called\"). If a mod needs them and the question gets in its way, turn this off: boiii then starts with -unsafe-lua and lets them run without asking. The risk: any mod from any server can then use them, and under Wine that reaches your whole Mac (drive Z:). Only turn it off if you trust the servers and mods you play.",
              games: [.boiii]),
    ]

    static func `for`(_ game: Game) -> [Patch] { all.filter { $0.games.contains(game) } }
}

// MARK: - Per-Game Steam / Offline Settings

/// Target for the per-title settings overlay in Steam Library and Offline ("Your Own Game Files").
struct SteamSettingsTarget: Identifiable, Equatable {
    let id: String          // cod1 | uo | cod2 | cod4 | waw | mw2 | bo1 | mw3 | bo2 | ghosts | aw | bo3 | iw | wwii | mwr | mw2r
    let title: String
    let isOffline: Bool
    let folderPath: String?
}

/// A per-game fix toggle for a Steam Library or Offline title.
/// `key` is written to settings.conf (either a title-native switch such as
/// `COD1_GLDIRECT` or a per-title override such as `STEAM_COD1_D3D9_MTLD3D`).
/// When `fallbackKey` is non-nil and `key` is unset, the toggle inherits the
/// global value of `fallbackKey` (or `defaultOn` when both are unset).
struct SteamTitlePatch: Identifiable {
    let key: String
    var fallbackKey: String? = nil
    var offValue = "0"
    var onValue = "1"
    var defaultOn = true
    let title: String
    let info: String
    var id: String { key }

    static func forTitle(_ titleId: String, isOffline: Bool = false) -> [SteamTitlePatch] {
        let pfx = "STEAM_\(titleId.uppercased())_"
        func override(_ globalKey: String, title: String, info: String, offValue: String = "0", onValue: String = "1", defaultOn: Bool = true) -> SteamTitlePatch {
            SteamTitlePatch(key: "\(pfx)\(globalKey)", fallbackKey: globalKey,
                            offValue: offValue, onValue: onValue, defaultOn: defaultOn,
                            title: title, info: info)
        }

        let mtld3d = override("D3D9_MTLD3D", title: "Direct Metal renderer (mtld3d)",
            info: "Translates Direct3D 9 straight to Apple Metal instead of Vulkan/MoltenVK (macOS 15+). Uses less memory, loads shaders faster, keeps HiDPI sharp on scaled displays, and reduces GPU frame times. Turn off to fall back to DXVK + MoltenVK.")
        let x87 = override("X87", title: "x87 acceleration",
            info: "Runs old 32-bit x87 floating-point maths as native ARM code via x87sidecar instead of Rosetta's slower emulation.")
        let screen = override("STEAM_SCREEN", title: "Fullscreen at display resolution",
            info: "Starts fullscreen at your display's size and refresh rate every launch. Turn off to keep a windowed mode chosen in the game's options.")
        let displayMode = override("DISPLAY_MODE", title: "Smart display mode in fullscreen",
            info: Patch.smartDisplayInfo)
        let hideCmdTab = override("HIDE_ON_CMDTAB", title: "Hide fullscreen game on Cmd+Tab",
            info: "Automatically hides fullscreen games when you switch to another app so your desktop stays clean. Turn off if you want to capture the game window in Discord or OBS.")
        let skipIntro = override("SKIP_INTRO", title: "Skip intro movies",
            info: "Goes straight to the menu instead of playing publisher and studio intro videos at startup.")
        let cursorFix = override("CURSOR_FIX", title: "Transparent cursor fix",
            info: "Hides Wine's re-centered Mac cursor while the game draws its own pointer, and prevents mouse-movement frame drops on macOS 26+.")
        let controllerMap = override("CONTROLLER_MAP", title: "Controller to keyboard/mouse mapping",
            info: "Maps an Xbox or PlayStation controller to keyboard and mouse automatically for older PC Call of Duty titles without native gamepad support. Ignored when IW-Pad or IW3SP-MOD is active.")
        let consoleAim = override("CONSOLE_AIM", title: "Console controller aim",
            info: "Applies console-style stick turn acceleration, turn rates and aim assist for native controller support. Mouse aim is unaffected.")
        let rumbleFix = override("RUMBLE_FIX", title: "Controller vibration without input delay",
            info: "Sends controller rumble from a background thread so vibration never stalls stick or button input.")
        let asyncShaders = override("STEAM_ASYNC", title: "Background shader compilation",
            info: "Compiles new shaders on background threads instead of freezing the frame that first uses them.")
        let shaderCache = override("STEAM_SHADER_CACHE", title: "Persistent shader caches",
            info: "Keeps compiled shaders on disk between launches so previously played maps load and run smoothly.")
        let dsoundSSE = override("DSOUND_SSE", title: "Fast SSE2 DirectSound mixer",
            info: "Uses Siliconium's SIMD-accelerated 32-bit DirectSound mixer for lower Rosetta CPU usage and dropout-free audio.")
        let reflexSleepInfo = "Paces frames when the game requests NVIDIA Reflex sleep caps (such as 60 FPS menus and 5 FPS unfocused windows) on GPTK 4, automatically yielding during Metal 3/4 Frame Generation. Turn off if troubleshooting frame pacing or a future GPTK update."

        switch titleId {
        case "cod1", "uo":
            let wmglKey = titleId == "cod1" ? "COD1_WINEMETALGL" : "UO_WINEMETALGL"
            let gldKey = titleId == "cod1" ? "COD1_GLDIRECT" : "UO_GLDIRECT"
            return [
                SteamTitlePatch(key: wmglKey, title: "WineMetalGL native Metal OpenGL",
                    info: "Translates Call of Duty's OpenGL renderer directly to Metal (macOS 15+) with hardware GPU VBOs, GPU gamma LUT (keeps macOS desktop brightness untouched), and the widescreen intro-movie fix — up to 3x faster than GLDirect. Turn off to fall back to GLDirect → mtld3d."),
                SteamTitlePatch(key: gldKey, title: "GLDirect Metal/D3D9 fallback",
                    info: "Fallback when WineMetalGL is turned off: routes Call of Duty's OpenGL renderer through Siliconium's patched GLDirect 5 (Direct3D 9 → Metal/DXVK) instead of Apple OpenGL."),
                mtld3d, x87, screen, displayMode, hideCmdTab, skipIntro, cursorFix, controllerMap,
                asyncShaders, shaderCache, dsoundSSE
            ]
        case "cod2":
            return [mtld3d, x87, screen, displayMode, hideCmdTab, skipIntro, cursorFix, controllerMap, asyncShaders, shaderCache, dsoundSSE]
        case "cod4":
            return [mtld3d, x87, screen, displayMode, hideCmdTab, skipIntro, cursorFix, controllerMap, rumbleFix, asyncShaders, shaderCache, dsoundSSE]
        case "waw":
            var list: [SteamTitlePatch] = [
                mtld3d, x87,
                SteamTitlePatch(key: "WAW_XAUDIO", title: "Original music & sound fix (XAudio2 2.0)",
                    info: "Uses native XAudio2 2.0 from the DirectX redistributable so round music, power-ups and the Mystery Box are not silent."),
                SteamTitlePatch(key: "WAW_PIPELINES", title: "Shipped shader pipeline cache (DXVK)",
                    info: "Merges Siliconium's pre-collected World at War pipeline list when running on DXVK fallback."),
                screen, displayMode, hideCmdTab, skipIntro, consoleAim
            ]
            if isOffline { list.append(controllerMap) }
            list.append(contentsOf: [rumbleFix, cursorFix, asyncShaders, shaderCache])
            return list
        case "mw2", "mw3":
            var list: [SteamTitlePatch] = [mtld3d]
            if isOffline {
                list.append(x87)
            }
            list.append(contentsOf: [screen, displayMode, hideCmdTab, skipIntro, cursorFix, controllerMap, rumbleFix, asyncShaders, shaderCache])
            return list
        case "bo1":
            return [
                mtld3d, x87,
                SteamTitlePatch(key: "BO1_XAUDIO", title: "Gunfire sound fix (XAudio2 2.7)",
                    info: "Uses native XAudio2 2.7 from the DirectX redistributable so gunfire sounds play properly."),
                SteamTitlePatch(key: "BO1_VIDMEM", title: "Full video memory (4 GB)",
                    info: "Reports 4 GB of video memory to DirectDraw instead of Wine's 128 MB so textures stay full resolution."),
                SteamTitlePatch(key: "BO1_WARM", title: "Compile shaders while map loads (DXVK)",
                    info: "Runs Black Ops' shader warming pass during map loading when using DXVK fallback."),
                SteamTitlePatch(key: "BO1_MP_FAST_LOAD", title: "Faster Multiplayer map loading (DXVK)",
                    info: "Compiles Multiplayer shaders in parallel during loading when using DXVK fallback."),
                SteamTitlePatch(key: "BO1_SKIP_INTRO", offValue: "1", onValue: "0", title: "Play the intro movie",
                    info: "Plays Black Ops' startup intro movie. Turn off to skip straight to the menu."),
                screen, displayMode, hideCmdTab, consoleAim, rumbleFix, cursorFix, asyncShaders, shaderCache
            ]
        case "bo2":
            return [
                x87,
                SteamTitlePatch(key: "BO2_HW_PROFILE", title: "Safe hardware profile",
                    info: "Starts Black Ops II with an Apple GPU-safe hardware profile (avoids unsupported 8x MSAA)."),
                SteamTitlePatch(key: "BO2_XAUDIO", title: "Gunfire sound fix (Campaign, Zombies & MP)",
                    info: "Uses native XAudio2 2.7 so Campaign audio initializes cleanly and gunfire and weapon sounds play reliably on every Mac."),
                SteamTitlePatch(key: "BO2_SHARED_CACHE", title: "Share DXMT shader cache with Plutonium",
                    info: "Reuses compiled DXMT shaders between Steam's Black Ops II and Plutonium so maps do not start cold."),
                SteamTitlePatch(key: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads instead of hitching."),
                SteamTitlePatch(key: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                screen, displayMode, hideCmdTab, rumbleFix
            ]
        case "ghosts":
            return [
                SteamTitlePatch(key: "IW6_TUNE", title: "Apple GPU tuning",
                    info: "Disables NVIDIA-only HBAO+/TXAA/APEX libraries plus SSAO and tessellation (which page-fault Apple GPUs under DXMT), and starts with motion blur off."),
                SteamTitlePatch(key: "IW6_GPU_ID", title: "AMD GPU ID compatibility",
                    info: "Reports a standard AMD GPU device ID to Ghosts so it enables full graphics presets cleanly."),
                SteamTitlePatch(key: "IW6_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "IW6_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                displayMode, hideCmdTab, cursorFix, rumbleFix
            ]
        case "aw":
            return [
                SteamTitlePatch(key: "AW_DXMT_FIX", title: "Tessellation & mesh-pipeline DXMT fix",
                    info: "Loads Siliconium's patched D3D11 DLL for depth-only tessellation pipelines so Advanced Warfare does not abort after the opening cutscene."),
                SteamTitlePatch(key: "AW_NETSTATE", title: "Cached network state fix (MP/Zombies)",
                    info: "Caches Wine's InternetGetConnectedState calls instead of enumerating all Mac network adapters every frame."),
                SteamTitlePatch(key: "AW_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "AW_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                screen, displayMode, hideCmdTab, rumbleFix
            ]
        case "bo3":
            return [
                SteamTitlePatch(key: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                screen, displayMode, hideCmdTab, cursorFix, rumbleFix
            ]
        case "iw":
            return [
                SteamTitlePatch(key: "IW7_DXMT_FIX", title: "Tessellation & mesh-pipeline DXMT fix",
                    info: "Loads Siliconium's patched D3D11 DLL for depth-only tessellation pipelines so Infinite Warfare does not crash after the brightness screen."),
                SteamTitlePatch(key: "IW7_SCREEN", title: "Fit display resolution & refresh rate",
                    info: "Writes your display's size and held refresh rate into players2/config_mp.cfg on launch."),
                SteamTitlePatch(key: "IW7_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "IW7_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                displayMode, hideCmdTab, cursorFix, rumbleFix
            ]
        case "wwii":
            return [
                SteamTitlePatch(key: "WW2_NETSTATE", title: "Cached network state fix (MP/Zombies)",
                    info: "Caches InternetGetConnectedState calls every second instead of stalling ~10 ms every frame online."),
                SteamTitlePatch(key: "WW2_SCREEN", fallbackKey: "STEAM_SCREEN", title: "Fit display resolution",
                    info: "Passes your desktop resolution at startup so WWII Multiplayer/Zombies does not reset to 1280×720."),
                SteamTitlePatch(key: "WW2_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "WW2_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                displayMode, hideCmdTab, cursorFix, rumbleFix
            ]
        case "mwr":
            return [
                SteamTitlePatch(key: "H1_DXMT_FIX", title: "Tessellation & mesh-pipeline DXMT fix",
                    info: "Loads Siliconium's patched D3D11 DLL for Modern Warfare Remastered's depth-only tessellation pipelines."),
                SteamTitlePatch(key: "MWR_PRELOAD", offValue: "0", onValue: "1", defaultOn: false,
                    title: "Preload shaders during loading",
                    info: "Enables Modern Warfare Remastered's shader preloading during map loading and cinematics to prevent missing shaders, black surfaces, and pop-in under DXMT. Turn off for faster mission loads."),
                SteamTitlePatch(key: "H1_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "H1_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                screen, displayMode, hideCmdTab, cursorFix, rumbleFix
            ]
        case "bo4":
            return [
                SteamTitlePatch(key: "BO4_GRAPHICS", title: "Apple Silicon graphics preset",
                    info: "Applies Siliconium's verified Black Ops 4 first-start config (threaded_rendering=0, balanced VRAM/render scale, shadows and lighting tuned for Apple GPUs)."),
                SteamTitlePatch(key: "BO4_SCREEN", title: "Fullscreen at display resolution",
                    info: "Sets fullscreen mode, resolution, refresh rate and frame cap on launch."),
                SteamTitlePatch(key: "BO4_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "BO4_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                displayMode, hideCmdTab, skipIntro, cursorFix, rumbleFix
            ]
        case "mw2r":
            return [
                SteamTitlePatch(key: "H2_DXMT_FIX", title: "Tessellation & mesh-pipeline DXMT fix",
                    info: "Loads Siliconium's patched D3D11 DLL for MW2 Campaign Remastered's tessellation pipelines."),
                SteamTitlePatch(key: "H2_TLS_FIX", title: "H2-Mod Rosetta 2 TLS startup fix",
                    info: "Guards MW2CR.exe's Arxan TLS callback during unpacking under Rosetta 2 to prevent startup crashes at 0x180264B30."),
                SteamTitlePatch(key: "MW2R_PRELOAD", offValue: "0", onValue: "1", defaultOn: false,
                    title: "Preload shaders during loading",
                    info: "Enables MW2 Campaign Remastered's shader preloading during map loading and cinematics to prevent missing shaders, black surfaces, and pop-in under DXMT. Turn off for faster mission loads."),
                SteamTitlePatch(key: "H2_ASYNC", fallbackKey: "BO2_ASYNC", title: "Background shader compilation (DXMT)",
                    info: "DXMT compiles new Metal pipelines on background threads."),
                SteamTitlePatch(key: "H2_FRAME_PACING", fallbackKey: "BO2_FRAME_PACING", title: "Frame pacing (DXMT)",
                    info: "DXMT paces frames evenly at your frame-rate cap."),
                screen, displayMode, hideCmdTab, cursorFix, rumbleFix
            ]
        case "mw19":
            var list: [SteamTitlePatch] = []
            if isOffline {
                list.append(SteamTitlePatch(key: "MW19_BINK_FIX", defaultOn: true, title: "Reduce colored blocks in cutscenes (Bink 2)",
                    info: "Keep this on for the intro and campaign. Siliconium decodes video on the CPU and leaves game files unchanged. The campaign preview can still show a white rectangle or brief colored blocks when you switch modes."))
            } else {
                list.append(SteamTitlePatch(key: "STEAM_MW19_BINK_FIX", defaultOn: false, title: "Reduce colored blocks in cutscenes (Bink 2, patches memory)",
                    info: "Off by default in Steam Library so Siliconium never patches bink2w64.dll in memory while online. Turn on only if cutscenes show colored blocks and you accept the extra anti-cheat risk."))
            }
            list.append(contentsOf: [
                SteamTitlePatch(key: "MW19_D3DM_FAST_IR", defaultOn: false, title: "Experimental fast D3DMetal IR (may flicker)",
                    info: "Disables D3DMetal shader bounds, position-invariance, and NaN/Inf clamping passes for slightly higher GPU FPS. Leave off (recommended) to prevent in-map texture flickering and shiny black/cyan pixel blocks on faces and bright lights."),
                SteamTitlePatch(key: "MW19_PERF_TUNE", defaultOn: true, title: "Hardware-adaptive Apple Silicon preset",
                    info: isOffline
                        ? "Tunes rendering, textures, shadows and worker count for your Mac. On Macs with up to 20 GB of memory, Siliconium reapplies the memory budget and shadow caches and turns off on-demand texture streaming in supported profiles at launch. With tuning enabled on GPTK 4, Siliconium automatically answers No to the English “Set Optimal Settings?” prompt to keep your selected preset."
                        : "Tunes rendering, textures, shadows and worker count for your Mac. On Macs with up to 20 GB of memory, Siliconium reapplies the memory budget and shadow caches and turns off on-demand texture streaming in supported profiles at launch. Choose No manually if the game asks to set optimal settings."),
                SteamTitlePatch(key: "MW19_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat."),
                SteamTitlePatch(key: "MW19_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "MW19_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Call of Duty: Modern Warfare."),
                displayMode
            ])
            return list
        case "coldwar":
            return [
                SteamTitlePatch(key: "COLDWAR_BINK_FIX", defaultOn: false, title: "Reduce colored blocks in cutscenes (Bink 2)",
                    info: "Optional: forces synchronous Bink 2 frame decoding in memory without modifying game files. Leave off unless intro or campaign cutscenes show colored blocks or stutter."),
                SteamTitlePatch(key: "COLDWAR_D3DM_FAST_IR", defaultOn: false, title: "Experimental fast D3DMetal IR (may flicker)",
                    info: "Disables D3DMetal shader bounds checks for slightly higher GPU FPS using a separate shader cache. Leave off (recommended) for heap safety and clean rendering."),
                SteamTitlePatch(key: "COLDWAR_PERF_TUNE", defaultOn: true, title: "Hardware-adaptive Apple Silicon preset",
                    info: "Tunes worker threads, VRAM budget, MetalFX/DLSS and initial graphics settings for your Mac once per hardware profile while keeping ray tracing, water tessellation and HDR safely off on every launch."),
                SteamTitlePatch(key: "COLDWAR_KEEP_SETTINGS", defaultOn: true, title: "Keep settings after a crash",
                    info: "Skip the Safe Mode prompt and keep your current settings. Turn this off to let Cold War offer recovery options after a crash."),
                SteamTitlePatch(key: "COLDWAR_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat."),
                SteamTitlePatch(key: "COLDWAR_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "COLDWAR_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Show frame rate and GPU timing while playing Cold War."),
                displayMode
            ]
        case "mwiii":
            return [
                SteamTitlePatch(key: "MWIII_D3DM_FAST_IR", defaultOn: false, title: "Experimental fast D3DMetal IR (may flicker)",
                    info: "Disables D3DMetal shader bounds checks and NaN/Inf guards for slightly higher GPU FPS using a separate shader cache. Leave off (recommended) for heap safety and clean rendering."),
                SteamTitlePatch(key: "MWIII_PERF_TUNE", defaultOn: true, title: "Hardware-adaptive Apple Silicon preset",
                    info: "Tunes worker threads, VRAM budget, Virtual Texturing memory mode, MetalFX/DLSS and initial graphics settings for your Mac once per hardware profile while keeping Shader Quality, Tessellation, ray tracing, HDR, VRS and UMA safety caps configured on every launch."),
                SteamTitlePatch(key: "MWIII_DISMISS_OPTIMAL", defaultOn: true, title: "Keep settings and skip recovery prompts",
                    info: "Automatically declines the “Set Optimal Settings?” and “Run in Safe Mode?” prompts to keep your current preset. Turn off to let Modern Warfare III offer recovery prompts after a crash."),
                SteamTitlePatch(key: "MWIII_DIRECT_SCANOUT", defaultOn: true, title: "Metal Direct scanout recovery (CrossArch)",
                    info: "Maintains opaque fullscreen Metal Direct scanout and recovers it cleanly after Cmd+Tab on macOS 27+ CrossArch."),
                SteamTitlePatch(key: "MWIII_METAL4_OPT", defaultOn: true, title: "Metal 4 IR optimizer (CrossArch)",
                    info: "Applies Siliconium's safe D3DMetal Metal 4 IR optimizations (fragment NaN flush without killing WriteBufferImmediate, compute-coherent IR, and VRAM budget cap) on macOS 27+ CrossArch."),
                SteamTitlePatch(key: "MWIII_STAGE_BC", defaultOn: true, title: "Compute-only shader bounds check",
                    info: "Limits D3DMetal shader bounds checks to compute shaders for higher GPU performance without visual artifacts."),
                SteamTitlePatch(key: "MWIII_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat."),
                SteamTitlePatch(key: "MWIII_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "MWIII_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Call of Duty: Modern Warfare III."),
                displayMode
            ]
        case "mwii":
            return [
                SteamTitlePatch(key: "MWII_D3DM_FAST_IR", defaultOn: false, title: "Experimental fast D3DMetal IR (may flicker)",
                    info: "Disables D3DMetal shader bounds checks and NaN/Inf guards for slightly higher GPU FPS using a separate shader cache. Leave off (recommended) for heap safety and clean rendering."),
                SteamTitlePatch(key: "MWII_PERF_TUNE", defaultOn: true, title: "Hardware-adaptive Apple Silicon preset",
                    info: "Tunes worker threads, VRAM budget, Virtual Texturing memory mode, MetalFX/DLSS and initial graphics settings for your Mac once per hardware profile while keeping Shader Quality, Tessellation, ray tracing, HDR, VRS and UMA safety caps configured on every launch."),
                SteamTitlePatch(key: "MWII_DISMISS_OPTIMAL", defaultOn: true, title: "Keep settings and skip recovery prompts",
                    info: "Automatically declines the “Set Optimal Settings?” and “Run in Safe Mode?” prompts to keep your current preset. Turn off to let Modern Warfare II offer recovery prompts after a crash."),
                SteamTitlePatch(key: "MWII_DIRECT_SCANOUT", defaultOn: true, title: "Metal Direct scanout recovery (CrossArch)",
                    info: "Maintains opaque fullscreen Metal Direct scanout and recovers it cleanly after Cmd+Tab on macOS 27+ CrossArch."),
                SteamTitlePatch(key: "MWII_METAL4_OPT", defaultOn: true, title: "Metal 4 IR optimizer (CrossArch)",
                    info: "Applies Siliconium's safe D3DMetal Metal 4 IR optimizations (fragment NaN flush without killing WriteBufferImmediate, compute-coherent IR, and VRAM budget cap) on macOS 27+ CrossArch."),
                SteamTitlePatch(key: "MWII_STAGE_BC", defaultOn: true, title: "Compute-only shader bounds check",
                    info: "Limits D3DMetal shader bounds checks to compute shaders for higher GPU performance without visual artifacts."),
                SteamTitlePatch(key: "MWII_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat."),
                SteamTitlePatch(key: "MWII_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "MWII_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Call of Duty: Modern Warfare II."),
                displayMode
            ]
        case "vanguard":
            let p = titleId.uppercased()
            return [
                SteamTitlePatch(key: "\(p)_DIRECT_SCANOUT", defaultOn: true, title: "Metal Direct scanout recovery (CrossArch)",
                    info: "Maintains opaque fullscreen Metal Direct scanout and recovers it cleanly after Cmd+Tab on macOS 27+ CrossArch."),
                SteamTitlePatch(key: "\(p)_METAL4_OPT", defaultOn: true, title: "Metal 4 IR optimizer (CrossArch)",
                    info: "Applies Siliconium's safe D3DMetal Metal 4 IR optimizations on macOS 27+ CrossArch."),
                SteamTitlePatch(key: "\(p)_STAGE_BC", defaultOn: true, title: "Compute-only shader bounds check",
                    info: "Limits D3DMetal shader bounds checks to compute shaders for higher GPU performance without visual artifacts."),
                SteamTitlePatch(key: "\(p)_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Siliconium suppresses CoreAudio microphone enumeration by default on CrossArch to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need voice chat."),
                SteamTitlePatch(key: "\(p)_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "\(p)_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing."),
                displayMode
            ]
        case "bo6":
            return [
                SteamTitlePatch(key: "BO6_D3DM_FAST_IR", defaultOn: false, title: "Experimental fast D3DMetal IR (may flicker)",
                    info: "Disables D3DMetal shader bounds checks for slightly higher GPU FPS using a separate shader cache. Leave off (recommended) for heap safety and clean rendering."),
                SteamTitlePatch(key: "BO6_PERF_TUNE", defaultOn: true, title: "Hardware-adaptive Apple Silicon preset",
                    info: "Tunes worker threads, VRAM budget, MetalFX/DLSS and initial graphics settings for your Mac once per hardware profile while keeping ray tracing, tessellation, HDR and VRS safely configured on every launch."),
                SteamTitlePatch(key: "BO6_DISMISS_OPTIMAL", defaultOn: true, title: "Keep settings and skip recovery prompts",
                    info: "Automatically declines the “Set Optimal Settings?” and “Run in Safe Mode?” prompts to keep your current preset. Turn off to let Black Ops 6 offer recovery prompts after a crash."),
                SteamTitlePatch(key: "BO6_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Siliconium suppresses CoreAudio microphone enumeration by default to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on if you need microphone input or voice chat."),
                SteamTitlePatch(key: "BO6_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "BO6_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Call of Duty: Black Ops 6."),
                displayMode
            ]
        case "mw4":
            return [
                SteamTitlePatch(key: "MW4_D3DM_FAST_IR", defaultOn: false, title: "Experimental fast D3DMetal IR (may corrupt icons)",
                    info: "Disables D3DMetal shader bounds, position-invariance, and NaN/Inf clamping passes using a separate shader cache. Turning bounds checks off can corrupt in-game button prompt icons and material colors; leave off (recommended)."),
                SteamTitlePatch(key: "MW4_PERF_TUNE", defaultOn: true, title: "Hardware-adaptive Apple Silicon preset",
                    info: "Sets graphics and audio defaults for your Mac on first setup while preserving your in-game shader, atmosphere, and reflection tweaks. Core ray tracing, VRS, HDR, and audio stability guards stay safely configured at every launch, even with this preset off."),
                SteamTitlePatch(key: "MW4_MIC_CAPTURE", defaultOn: false, title: "Allow microphone input (disables Direct scanout)",
                    info: "Modern Warfare 4 Campaign is offline, so Siliconium suppresses CoreAudio microphone enumeration by default to remove the macOS microphone indicator and unlock Metal Direct scanout. Turn on only if you need microphone input."),
                SteamTitlePatch(key: "MW4_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "MW4_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS, GPU time, and memory overlay while playing Call of Duty: Modern Warfare 4."),
                displayMode
            ]
        case "bo7":
            return [
                SteamTitlePatch(key: "BO7_METALFX", defaultOn: true, title: "MetalFX Temporal Upscaling (D3DMetal 4)",
                    info: "Enables Apple MetalFX Temporal upscaling (D3DM_ENABLE_METALFX=1) via Apple GPTK 4 for crisp visuals and higher base FPS."),
                SteamTitlePatch(key: "BO7_USE_LAUNCHER", defaultOn: true, title: "Open Kronos Launcher UI before game",
                    info: "Opens KronosLauncher.exe first (mods, Carry-Forward, player name, updates). Clicking Play inside Kronos launches cod25-cod.exe with full Siliconium optimizations (auto 1x display switch + HiDPI restore). Turn off to launch cod25-cod.exe directly."),
                SteamTitlePatch(key: "BO7_REFLEX_SLEEP", defaultOn: true, title: "Reflex Sleep FPS pacing (GPTK 4)",
                    info: reflexSleepInfo),
                SteamTitlePatch(key: "BO7_HUD", defaultOn: false, title: "Metal Performance HUD",
                    info: "Shows Apple's live Metal FPS and frame-time overlay while playing Black Ops 7."),
                SteamTitlePatch(key: "BO7_DISPLAY_MODE", fallbackKey: "DISPLAY_MODE", title: "Smart display mode in fullscreen",
                    info: Patch.smartDisplayInfo)
            ]
        default:
            return [screen, displayMode, hideCmdTab, cursorFix, rumbleFix]
        }
    }
}
