// Export actual Swift catalog values so tests can compare them to the shell
// launch routes without opening Siliconium or a game.
import Foundation

@main
struct CatalogTests {
    static func checkLibraryNavigation() {
        let rows = GameTab.allCases.flatMap(\.games)
        precondition(rows.count == Set(rows).count)
        precondition(GameTab.libraries.games == [.steam, .battlenet, .plutonium, .ownFiles])
        precondition(GameTab.clients.sidebarGames(showBO3ForMac: true).last == .t9mod)
        let keepSettings = SteamTitlePatch.forTitle("coldwar", isOffline: true).filter { $0.key == "COLDWAR_KEEP_SETTINGS" }
        precondition(keepSettings.count == 1 && keepSettings[0].defaultOn && keepSettings[0].offValue == "0")
        precondition(Game.t9mod.client == "T9 Mod" && Game.t9mod.year == "2020")
        precondition(OwnGameTitle.catalog.filter { $0.folderKey == "OWN_COLDWAR_DIR" }.map(\.id) == ["coldwar"])
        let otherTitles = ["MW19_CA_DRAWABLES": "3", "MW19_ENGINE": "rosetta", "MW19_D3DM_MTL4": "1",
                           "IW8MOD_METALFX": "0", "BO7_ENGINE": "auto", "MW4_METALFX": "1"]
        var own = otherTitles
        var cw = ColdWarGraphics(own)
        precondition(cw == ColdWarGraphics())
        cw.buffering = .double
        cw.metal = "1"
        cw.metalFX = "0"
        cw.save(to: &own)
        precondition(ColdWarGraphics(own) == cw && own["COLDWAR_CA_DRAWABLES"] == "2")
        ColdWarGraphics().save(to: &own)
        precondition(own == otherTitles)
        precondition(ColdWarGraphics(["COLDWAR_CA_DRAWABLES": "9", "COLDWAR_METALFX": "bad"]) == ColdWarGraphics())
        precondition(OwnGameTitle.catalog.filter { $0.folderKey == "OWN_BO6_DIR" }.map(\.id) == ["bo6"])
        let bo6Dismiss = SteamTitlePatch.forTitle("bo6", isOffline: true).filter { $0.key == "BO6_DISMISS_OPTIMAL" }
        precondition(bo6Dismiss.count == 1 && bo6Dismiss[0].defaultOn && bo6Dismiss[0].offValue == "0")
        let bo6Mic = SteamTitlePatch.forTitle("bo6", isOffline: true).filter { $0.key == "BO6_MIC_CAPTURE" }
        precondition(bo6Mic.count == 1 && !bo6Mic[0].defaultOn && bo6Mic[0].onValue == "1")
        for (titleId, key) in [("mw19", "MW19_REFLEX_SLEEP"), ("coldwar", "COLDWAR_REFLEX_SLEEP"),
                               ("bo6", "BO6_REFLEX_SLEEP"), ("bo7", "BO7_REFLEX_SLEEP"), ("mw4", "MW4_REFLEX_SLEEP")] {
            let reflex = SteamTitlePatch.forTitle(titleId, isOffline: titleId != "bo7").filter { $0.key == key }
            precondition(reflex.count == 1 && reflex[0].defaultOn && reflex[0].offValue == "0")
        }
        let iw8Reflex = Patch.for(.iw8mod).filter { $0.key == "IW8MOD_REFLEX_SLEEP" }
        precondition(iw8Reflex.count == 1 && iw8Reflex[0].offValue == "0")
        let bo7Display = SteamTitlePatch.forTitle("bo7").filter { $0.key == "BO7_DISPLAY_MODE" }
        precondition(bo7Display.count == 1 && bo7Display[0].fallbackKey == "DISPLAY_MODE" && bo7Display[0].defaultOn)
        var bo6Own = otherTitles.merging(["COLDWAR_CA_DRAWABLES": "2"]) { $1 }
        let bo6OtherTitles = bo6Own
        var bo6 = BO6Graphics(bo6Own)
        precondition(bo6 == BO6Graphics())
        bo6.buffering = .double
        bo6.metal = "1"
        bo6.metalFX = "0"
        bo6.dlssFg = "0"
        bo6.resolution = "1920 1080"
        bo6.save(to: &bo6Own)
        precondition(BO6Graphics(bo6Own) == bo6 && bo6Own["BO6_CA_DRAWABLES"] == "2" && bo6Own["BO6_RES"] == "1920 1080")
        BO6Graphics().save(to: &bo6Own)
        precondition(bo6Own == bo6OtherTitles)
        precondition(BO6Graphics(["BO6_CA_DRAWABLES": "9", "BO6_METALFX": "bad", "BO6_DLSS_FG": "2"]) == BO6Graphics())
        precondition(Game.plutonium.title == "Plutonium")
        for showMac in [false, true] {
            let visible = GameTab.allCases.flatMap { $0.sidebarGames(showBO3ForMac: showMac) }
            precondition(!visible.contains(.alterware))
            precondition(visible.contains(.bo3) == showMac)
            precondition(visible.contains(.steam) && visible.contains(.ownFiles))
        }
        precondition(Game.sidebarTarget(for: "alterware") == .alterware)
        for game in Game.allCases {
            guard let row = Game.sidebarTarget(for: game.rawValue) else { preconditionFailure() }
            precondition(rows.contains(row))
        }

        func results(_ query: String) -> [String] {
            OwnGameTitle.catalog.filter {
                LibrarySearch.matches(query, title: $0.title, id: $0.id, badge: $0.badge, year: $0.year)
            }.map(\.id)
        }
        precondition(results("   ").count == OwnGameTitle.catalog.count)
        precondition(results("MW 2019") == ["mw19"])
        precondition(results("modern warfare 2019") == ["mw19"])
        for query in ["Modern Warfare 2", "MW2"] {
            precondition(Set(results(query)) == ["mw2", "mw2r"])
        }
        let blackOps = SteamTitle.catalog.filter {
            LibrarySearch.matches("Black Ops 2", title: $0.title, id: $0.id, badge: $0.badge, year: $0.year)
        }
        precondition(blackOps.map(\.id) == ["bo2"])
        for query in ["Cold War", "Black Ops Cold War", "T9", "BOCW", "BO5"] {
            precondition(results(query) == ["coldwar"])
        }
        for query in ["Black Ops 6", "BO6", "cod24", "sp24", "t10", "2024"] {
            precondition(results(query) == ["bo6"])
        }
        precondition(results("mw-4") == ["mw4"])
        precondition(results("2009") == ["mw2"])
        precondition(results("Black Ops 2") == ["bo2"])
        precondition(results("T6") == ["bo2"])
        precondition(results("nonexistent").isEmpty)
    }

    static func checkVerdansk() throws {
        precondition(IW8Runtime.fex.verdanskWarning == IW8Preferences.verdanskFEX)
        precondition(IW8Preferences.verdansk.contains("shaders"))
        for runtime in [IW8Runtime.rosetta, .crossarch] {
            precondition(runtime.verdanskWarning == nil)
            precondition(runtime.verdanskProgress(seconds: 10) == nil)
            precondition(runtime.verdanskProgress(seconds: 425) == "Opening Verdansk · 7 min 5 s elapsed")
        }
        for runtime in [IW8Runtime.fex, .legacy, .needsGPTK4] {
            precondition(runtime.verdanskWarning != nil)
            precondition(runtime.verdanskProgress(seconds: 425) == nil)
        }
        let header = "\u{feff}Branch!STRING:0|Active!DEC:1|Build Key!HEX:16|Version!STRING:0\r\n"
        let manifest = header + "retail|0||1.64.1\r\nretail|1||1.44.0.10435696\r\n"
        precondition(IW8Folder.isVerdansk(buildInfo: manifest))
        precondition(IW8Folder.isVerdansk(buildInfo: "Version!STRING:0|Active!DEC:1\n1.44|1\n1.44.1|1"))
        precondition(!IW8Folder.isVerdansk(buildInfo: manifest + "retail|1||1.67.0"))
        precondition(!IW8Folder.isVerdansk(buildInfo: header + "retail|0||1.44"))
        precondition(!IW8Folder.isVerdansk(buildInfo: "Version!STRING:0\n1.44"))
        for version in ["", "1.444", "1.44.", "1.44..2", "1.44.0b", "1.44.-3", "1.64", "1.67"] {
            precondition(!IW8Folder.isVerdansk(buildInfo: header + "retail|1||" + version))
        }

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let child = root.appendingPathComponent("CodMW144", isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try Data().write(to: child.appendingPathComponent("modernWARFARE.EXE"))
        precondition(IW8Folder.selectedRoot(child) == child)
        precondition(!IW8Folder.isVerdansk(in: child) && IW8Folder.selectedRoot(root) == nil)
        try manifest.write(to: child.appendingPathComponent(".build.info"), atomically: true, encoding: .utf8)
        precondition(IW8Folder.selectedRoot(root)?.resolvingSymlinksInPath().path == child.resolvingSymlinksInPath().path)
        // Selection only validates the client. The launcher installs it when missing.
        let client = child.appendingPathComponent("VERSION.Dll")
        let bundled = root.appendingPathComponent("version.dll")
        func installation() -> IW8Folder { IW8Folder(child, bundledClient: bundled) }
        let problem = installation().clientProblem
        precondition(problem?.contains("IW8-Mod") == true && problem?.contains("version.dll") == true)
        try Data().write(to: bundled)
        precondition(installation().clientProblem == problem)
        try Data([1]).write(to: bundled)
        precondition(installation().clientProblem == nil && !fm.fileExists(atPath: client.path))
        try fm.createDirectory(at: client, withIntermediateDirectories: false)
        let conflict = installation().clientProblem
        precondition(conflict?.contains("version.dll") == true && conflict != problem)
        try fm.removeItem(at: client)
        try Data().write(to: client)
        precondition(installation().clientProblem == conflict)
        try fm.removeItem(at: client)
        try fm.createSymbolicLink(at: client, withDestinationURL: bundled)
        precondition(installation().clientProblem == conflict)
        try fm.removeItem(at: bundled)
        precondition(installation().clientProblem == conflict) // Dangling link.
        try fm.removeItem(at: client)
        try Data([1]).write(to: client)
        precondition(installation().clientProblem == nil) // No bundled client or batch file required.
        let alternate = child.appendingPathComponent("version.dll")
        if !fm.fileExists(atPath: alternate.path) { // Case-sensitive volume.
            try Data([2]).write(to: alternate)
            precondition(installation().clientProblem != nil)
            try fm.removeItem(at: alternate)
        }
        try fm.removeItem(at: client)
        try Data([1]).write(to: bundled)
        for version in ["1.64", "1.67"] {
            try (header + "retail|1||" + version).write(to: child.appendingPathComponent(".build.info"),
                                                        atomically: true, encoding: .utf8)
            precondition(installation().clientProblem == nil)
            try Data().write(to: client)
            precondition(installation().clientProblem == conflict)
            try fm.removeItem(at: client)
        }
        try fm.removeItem(at: bundled)
        try manifest.write(to: child.appendingPathComponent(".build.info"), atomically: true, encoding: .utf8)
        try Data().write(to: child.appendingPathComponent("Randgrid.sys"))
        let incomplete = installation()
        precondition(incomplete.clientProblem == problem && incomplete.hasDriver)
        precondition(IW8Runtime.resolve([:], warzone: true, hasDriver: incomplete.hasDriver,
                                        nativeKit: false, crossArchKit: false) == .needsGPTK4)
        let renamed = root.appendingPathComponent("Archive #2", isDirectory: true)
        try fm.moveItem(at: child, to: renamed)
        precondition(IW8Folder.selectedRoot(root)?.resolvingSymlinksInPath().path == renamed.resolvingSymlinksInPath().path)
        try fm.copyItem(at: renamed, to: child)
        precondition(IW8Folder.selectedRoot(root) == nil)
        try Data().write(to: root.appendingPathComponent("ModernWarfare.exe"))
        precondition(IW8Folder.selectedRoot(root) == root && !IW8Folder.isVerdansk(in: root))
    }

    /// Exercise shared choices without importing GPTK or touching a game folder.
    static func checkIW8Runtimes() {
        func engine(_ settings: [String: String], warzone: Bool = true, driver: Bool = true,
                    native: Bool = true, crossArch: Bool = true) -> IW8Runtime {
            IW8Runtime.resolve(settings, warzone: warzone, hasDriver: driver,
                               nativeKit: native, crossArchKit: crossArch)
        }

        for warzone in [true, false] {
            let prefix = warzone ? "IW8MOD" : "MW19"
            let key = prefix + "_ENGINE"
            precondition(engine([:], warzone: warzone) == .rosetta)
            precondition(engine([:], warzone: warzone, native: false) == .needsGPTK4)
            precondition(engine([key: "crossarch"], warzone: warzone, native: false) == .crossarch)
            precondition(engine([key: "arm64"], warzone: warzone, crossArch: false) == .rosetta)
            precondition(engine([key: "crossarch"], warzone: warzone, native: false, crossArch: false) == .needsGPTK4)

            var settings = ["BO7_ENGINE": "crossarch", "OWN_MW4_DIR": "example"]
            let original = settings
            var preferences = IW8Preferences(settings, warzone: warzone)
            for verdansk in [false, true] {
                precondition(IW8Runtime.rosetta.description(preferences, macOS: 26, warzone: warzone, isVerdansk: verdansk).contains("Metal 3"))
                precondition(IW8Runtime.rosetta.description(preferences, macOS: 27, warzone: warzone, isVerdansk: verdansk).contains("Metal 4"))
            }
            preferences.engine = .crossarch
            for verdansk in [false, true] {
                func renderer(_ preference: String) -> String {
                    var selected = preferences
                    selected.metal = preference
                    return IW8Runtime.crossarch.description(selected, macOS: 27, warzone: warzone, isVerdansk: verdansk)
                }
                precondition(renderer("auto").contains(warzone && !verdansk ? "Metal 4" : "Metal 3"))
                precondition(renderer("0").contains("Metal 3"))
                precondition(renderer("1").contains("Metal 4"))
            }
            preferences.metal = "0"
            preferences.metalFX = "0"
            preferences.save(to: &settings, warzone: warzone)
            precondition(settings[key] == "crossarch" && settings[prefix + "_D3DM_MTL4"] == "0")
            precondition(settings[prefix + "_METALFX"] == "0")
            precondition(IW8Preferences(settings, warzone: warzone) == preferences)
            IW8Preferences().save(to: &settings, warzone: warzone)
            precondition(settings == original)
        }
        var buffers = ["MW19_MAX_DRAWABLES": "3", "IW8MOD_ENGINE": "crossarch"]
        let originalBuffers = buffers
        var mw = IW8Preferences(buffers, warzone: false)
        precondition(mw.mw19Buffering == .automatic)
        for mode in [IW8Preferences.Buffering.double, .triple] {
            mw.mw19Buffering = mode
            mw.save(to: &buffers, warzone: false)
            precondition(buffers["MW19_CA_DRAWABLES"] == mode.rawValue)
            let wz = IW8Preferences(buffers, warzone: true)
            precondition(wz.mw19Buffering == .automatic)
            wz.save(to: &buffers, warzone: true)
            precondition(IW8Preferences(buffers, warzone: false) == mw)
        }
        IW8Preferences().save(to: &buffers, warzone: false)
        precondition(buffers == originalBuffers)
        precondition(IW8Preferences(["MW19_CA_DRAWABLES": "9"], warzone: false).mw19Buffering == .automatic)
        // MW19 always needs GPTK. Only driverless Warzone can fall back.
        precondition(engine([:], warzone: false, driver: false, native: false) == .needsGPTK4)
        precondition(engine([:], driver: false, native: false) == .fex)
        precondition(engine(["IW8MOD_FEX": "0"], driver: false, native: false) == .legacy)
        precondition(engine(["IW8MOD_ENGINE": "rosetta"], driver: false, native: false) == .legacy)
        for key in ["fex", "legacy"] {
            precondition(engine(["IW8MOD_ENGINE": key]) == .needsGPTK4)
        }
        var old = ["IW8MOD_GPTK4": "0", "IW8MOD_FEX": "0"]
        precondition(engine(old) == .needsGPTK4)
        precondition(engine(old, driver: false) == .legacy)
        let saved = old
        IW8Preferences(old, warzone: true).save(to: &old, warzone: true)
        precondition(saved == old)
        IW8Preferences().save(to: &old, warzone: true)
        precondition(old.isEmpty && engine(old) == .rosetta)
    }

    static func main() throws {
        checkLibraryNavigation()
        try checkVerdansk()
        checkIW8Runtimes()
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
            if title.id == "mw19" {
                let video = SteamTitlePatch.forTitle(title.id, isOffline: true).filter { $0.key == "MW19_BINK_FIX" }
                precondition(video.count == 1 && video[0].defaultOn && video[0].onValue == "1" && video[0].offValue == "0")
            }
            // The app's offline buttons and shortcuts follow the 1.5.4 catalog.
            // A game's Steam modes must not leak into Your Own Game Files.
            precondition(title.mode.id == (["mw19", "coldwar"].contains(title.id) ? "play" : "sp"))
            precondition(title.mode.title == (["mw19", "coldwar"].contains(title.id) ? "Play" : "Campaign"))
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
