// Export actual Swift catalog values so tests can compare them to the shell
// launch routes without opening Siliconium or a game.
import Foundation

@main
struct CatalogTests {
    static func main() throws {
        for (fix, sp, mp) in [("none", "none", "none"), ("iwpad", "iwpad", "blocked"),
                              ("cod1plus", "blocked", "cod1plus"), ("cod1plus_iwpad", "iwpad", "cod1plus")] {
            for (mode, expected) in [("sp", sp), ("mp", mp)] {
                let blocked = SteamTitle.modeRestriction("cod1", mode, fix: fix) != nil
                precondition(blocked == (expected == "blocked"))
                if !blocked { precondition(SteamTitle.launchFix("cod1", mode, fix: fix) == expected) }
                precondition(SteamTitle.modeRestriction("mw2", mode, fix: fix) == nil)
                precondition(SteamTitle.launchFix("mw2", mode, fix: fix) == fix)
            }
        }
        var keys = Set<String>()
        func row(_ source: String, _ title: String, _ mode: String, _ exe: String,
                 _ options: [String] = []) {
            let key = [source, title, mode].joined(separator: "\t")
            precondition(keys.insert(key).inserted, "Duplicate route \(key)")
            print([key, exe, options.joined(separator: ",")].joined(separator: "\t"))
        }
        for title in SteamTitle.catalog {
            precondition(!title.modes.isEmpty)
            if title.id == "bo3" {
                precondition(title.mods.filter { !$0.opensLinked }.map(\.id) == ["cleanops", "t7patch"])
                precondition(SteamTitle.launchFix("bo3", "sp", fix: "t7patch") == "t7patch")
                precondition(SteamTitle.launchFix("bo3", "sp", fix: "none") == "none")
            } else {
                precondition(!title.mods.contains { $0.id == "t7patch" })
            }
            for mode in title.modes {
                row(title.isBO7Kronos ? "Kronos" : "Steam", title.id, mode.id, mode.exe, title.mods.map(\.id))
            }
            if let tool = title.tools { row("Tool", title.id, tool, "bin/modlauncher.exe") }
        }
        for title in OwnGameTitle.catalog {
            // The app's offline buttons and shortcuts follow the 1.5.4 catalog.
            // A game's Steam modes must not leak into Your Own Game Files.
            precondition(title.mode.id == (title.id == "mw19" ? "play" : "sp"))
            precondition(title.mode.title == (title.id == "mw19" ? "Play" : "Campaign"))
            precondition(title.additionalModes.map(\.id) == (title.id == "cod1" ? ["mp"] : []))
            for mode in [title.mode] + title.additionalModes {
                row("Own", title.id, mode.id, mode.exe, title.mods.map(\.id))
            }
        }
        for title in BattleNetTitle.catalog {
            row("Battle.net", title.id, title.modes, title.exe, title.mods.map(\.id))
        }
        for game in Game.allCases {
            for mode in game.modes {
                row(game.usesPlutonium ? "Plutonium" : "Client", game.id, mode.id, mode.title)
            }
        }
    }
}
