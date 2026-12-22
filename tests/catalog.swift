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
        let iw8Patches = Patch.for(.iw8mod)
        let iw8Keys = Set(iw8Patches.map(\.key))
        let iw8Reflex = iw8Patches.filter { $0.key == "IW8MOD_REFLEX_SLEEP" }
        precondition(iw8Reflex.count == 1 && iw8Reflex[0].defaultOn && iw8Reflex[0].offValue == "0")
        let iw8Mic = iw8Patches.filter { $0.key == "IW8MOD_MIC_CAPTURE" }
        precondition(iw8Mic.count == 1 && !iw8Mic[0].defaultOn && iw8Mic[0].onValue == "1")
        let iw8FastIR = iw8Patches.filter { $0.key == "IW8MOD_D3DM_FAST_IR" }
        precondition(iw8FastIR.count == 1 && !iw8FastIR[0].defaultOn && iw8FastIR[0].onValue == "1")
        let iw8HUD = iw8Patches.filter { $0.key == "IW8MOD_HUD" }
        precondition(iw8HUD.count == 1 && !iw8HUD[0].defaultOn && iw8HUD[0].onValue == "1")
        let iw8Bink = iw8Patches.filter { $0.key == "IW8MOD_BINK_FIX" }
        precondition(iw8Bink.count == 1 && iw8Bink[0].defaultOn && iw8Bink[0].offValue == "0")
        for removedKey in ["IW8MOD_NOP_FIX", "IW8MOD_D3DMETAL", "IW8MOD_AVX", "IW8MOD_RETINA_SCALE",
                           "IW8MOD_HIDE_CONSOLE", "RUMBLE_FIX", "HIDE_ON_CMDTAB", "CURSOR_FIX"] {
            precondition(!iw8Keys.contains(removedKey), "Dead IW8-Mod toggle must be removed: \(removedKey)")
        }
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

        // Modern Warfare 4 settings parity with BO6 + no duplicate MW4_D3DM_MTL4 toggle
        let mw4Patches = SteamTitlePatch.forTitle("mw4", isOffline: true)
        precondition(mw4Patches.filter { $0.key == "MW4_D3DM_MTL4" }.isEmpty)
        precondition(mw4Patches.filter { $0.key == "MW4_METALFX" }.isEmpty)
        let mw4Mic = mw4Patches.filter { $0.key == "MW4_MIC_CAPTURE" }
        precondition(mw4Mic.count == 1 && !mw4Mic[0].defaultOn && mw4Mic[0].onValue == "1")
        let mw4FastIR = mw4Patches.filter { $0.key == "MW4_D3DM_FAST_IR" }
        precondition(mw4FastIR.count == 1 && !mw4FastIR[0].defaultOn && mw4FastIR[0].onValue == "1")
        var mw4Own = ["BO6_CA_DRAWABLES": "2", "BO7_ENGINE": "auto"]
        let mw4OtherTitles = mw4Own
        var mw4 = MW4Graphics(mw4Own)
        precondition(mw4 == MW4Graphics())
        mw4.buffering = .double
        mw4.metal = "0"
        mw4.metalFX = "1"
        mw4.dlssFg = "0"
        mw4.resolution = "1920 1080"
        mw4.reflectionStages = "2"
        mw4.aimInput = "controller"
        mw4.save(to: &mw4Own)
        precondition(MW4Graphics(mw4Own) == mw4
                     && mw4Own["MW4_CA_DRAWABLES"] == "2"
                     && mw4Own["MW4_D3DM_MTL4"] == "0"
                     && mw4Own["MW4_METALFX"] == "1"
                     && mw4Own["MW4_DLSS_FG"] == "0"
                     && mw4Own["MW4_RES"] == "1920 1080"
                     && mw4Own["MW4_REFLECTION_STAGES"] == "2"
                     && mw4Own["MW4_AIM_INPUT"] == "controller")
        MW4Graphics().save(to: &mw4Own)
        precondition(mw4Own == mw4OtherTitles)
        precondition(MW4Graphics([
            "MW4_CA_DRAWABLES": "9", "MW4_D3DM_MTL4": "auto", "MW4_METALFX": "bad",
            "MW4_DLSS_FG": "2", "MW4_REFLECTION_STAGES": "9", "MW4_AIM_INPUT": "touch"
        ]) == MW4Graphics())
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
        let steamMW19 = SteamTitle.catalog.filter {
            LibrarySearch.matches("MW 2019", title: $0.title, id: $0.id, badge: $0.badge, year: $0.year)
        }
        precondition(steamMW19.map(\.id) == ["mw19"])
        precondition(steamMW19[0].modes.map(\.id) == ["play"])
        precondition(steamMW19[0].modes.map(\.exe) == ["ModernWarfare.exe"])
        let steamMW19Patches = SteamTitlePatch.forTitle("mw19", isOffline: false)
        let ownMW19Patches = SteamTitlePatch.forTitle("mw19", isOffline: true)
        precondition(!steamMW19Patches.contains { $0.key == "MW19_HOT_NOP" })
        precondition(!steamMW19Patches.contains { $0.key == "MW19_BINK_FIX" })
        let steamBink = steamMW19Patches.filter { $0.key == "STEAM_MW19_BINK_FIX" }
        precondition(steamBink.count == 1 && !steamBink[0].defaultOn)
        let steamMic = steamMW19Patches.filter { $0.key == "MW19_MIC_CAPTURE" }
        precondition(steamMic.count == 1 && !steamMic[0].defaultOn)
        precondition(ownMW19Patches.contains { $0.key == "MW19_HOT_NOP" && $0.defaultOn })
        precondition(ownMW19Patches.contains { $0.key == "MW19_BINK_FIX" && $0.defaultOn })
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
        precondition(IW8Preferences.verdansk.contains("shaders"))
        precondition(IW8Preferences.verdansk.contains("macOS 27+"))
        precondition(IW8Preferences.verdansk.contains("Direct scanout"))
        precondition(IW8Runtime.crossarch.verdanskWarning == nil)
        precondition(IW8Runtime.crossarch.verdanskProgress(seconds: 10) == nil)
        precondition(IW8Runtime.crossarch.verdanskProgress(seconds: 425) == "Opening Verdansk · 7 min 5 s elapsed")
        for runtime in [IW8Runtime.needsMacOS27, .needsGPTK4] {
            precondition(runtime.verdanskWarning != nil)
            precondition(runtime.verdanskProgress(seconds: 425) == nil)
        }
        precondition(IW8Runtime.needsMacOS27.verdanskWarning?.contains("macOS 27") == true)
        precondition(IW8Runtime.needsGPTK4.verdanskWarning?.contains("CrossArchitecture") == true)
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
                                        nativeKit: false, crossArchKit: false, macOSMajor: 27) == .needsGPTK4)
        precondition(IW8Runtime.resolve([:], warzone: true, hasDriver: incomplete.hasDriver,
                                        nativeKit: true, crossArchKit: true, macOSMajor: 26) == .needsMacOS27)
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
                    native: Bool = true, crossArch: Bool = true, macOS: Int = 27) -> IW8Runtime {
            IW8Runtime.resolve(settings, warzone: warzone, hasDriver: driver,
                               nativeKit: native, crossArchKit: crossArch, macOSMajor: macOS)
        }

        // Warzone (IW8-Mod): strictly macOS 27+ Wine 12 ARM64 CrossArch + GPTK 4.
        // Never falls back to Rosetta 2, Legacy Rosetta, or FEX, regardless of stale keys or build family.
        for family in [IW8BuildFamily.v138, .v144, .v164, .v167, .unknown] {
            precondition(IW8Runtime.resolve([:], warzone: true, hasDriver: false, nativeKit: true, crossArchKit: true, buildFamily: family, macOSMajor: 27) == .crossarch)
            precondition(IW8Runtime.resolve([:], warzone: true, hasDriver: false, nativeKit: false, crossArchKit: true, buildFamily: family, macOSMajor: 27) == .crossarch)
            precondition(IW8Runtime.resolve([:], warzone: true, hasDriver: false, nativeKit: true, crossArchKit: false, buildFamily: family, macOSMajor: 27) == .needsGPTK4)
            precondition(IW8Runtime.resolve([:], warzone: true, hasDriver: false, nativeKit: true, crossArchKit: true, buildFamily: family, macOSMajor: 26) == .needsMacOS27)
            for stale in ["rosetta", "fex", "legacy", "auto", "arm64"] {
                precondition(IW8Runtime.resolve(["IW8MOD_ENGINE": stale, "IW8MOD_GPTK4": "0", "IW8MOD_FEX": "0"],
                                                warzone: true, hasDriver: false, nativeKit: true, crossArchKit: true,
                                                buildFamily: family, macOSMajor: 27) == .crossarch)
            }
        }
        precondition(!IW8Runtime.crossarch.needsRosetta)
        precondition(!IW8Runtime.needsMacOS27.needsRosetta)
        precondition(!IW8Runtime.needsGPTK4.needsRosetta)
        precondition(IW8Runtime.rosetta.needsRosetta)

        // Warzone CrossArch descriptions: non-experimental, Direct scanout, Metal 3 on 1.44/1.38, Metal 4 on 1.64/1.67.
        let wz144Desc = IW8Runtime.crossarch.description(IW8Preferences(), macOS: 27, warzone: true, isVerdansk: true)
        precondition(wz144Desc.contains("CrossArch · Wine 12") && wz144Desc.contains("Metal 3")
                     && wz144Desc.contains("MetalFX") && wz144Desc.contains("Direct")
                     && !wz144Desc.contains("experimental") && !wz144Desc.contains("Rosetta"))
        let wz138Desc = IW8Runtime.crossarch.description(IW8Preferences(), macOS: 27, warzone: true, isVerdansk: false, isV138: true)
        precondition(wz138Desc.contains("CrossArch · Wine 12") && wz138Desc.contains("Metal 3") && wz138Desc.contains("Direct"))
        let wz164Desc = IW8Runtime.crossarch.description(IW8Preferences(), macOS: 27, warzone: true, isVerdansk: false)
        precondition(wz164Desc.contains("CrossArch · Wine 12") && wz164Desc.contains("Metal 4") && wz164Desc.contains("Direct"))
        precondition(IW8Runtime.needsMacOS27.description(IW8Preferences(), macOS: 26, warzone: true, isVerdansk: true) == "macOS 27 required")
        precondition(IW8Runtime.needsGPTK4.description(IW8Preferences(), macOS: 27, warzone: true, isVerdansk: true) == "GPTK 4 CrossArch required")
        precondition(IW8Runtime.crossarch.automaticMetal(macOS: 27, warzone: true, isVerdansk: true) == 3)
        precondition(IW8Runtime.crossarch.automaticMetal(macOS: 27, warzone: true, isVerdansk: false, isV138: true) == 3)
        precondition(IW8Runtime.crossarch.automaticMetal(macOS: 27, warzone: true, isVerdansk: false) == 4)
        precondition(IW8Runtime.crossarch.v138Progress(seconds: 75) == "Opening MW2019 1.38 · 1 min 15 s elapsed")
        precondition(IW8Runtime.crossarch.v138Warning == nil)
        precondition(IW8Runtime.needsMacOS27.v138Warning != nil && IW8Runtime.needsGPTK4.v138Warning != nil)

        // Warzone preferences round-trip: buffering, metal, metalFX, resolution, and legacy key migration/cleanup.
        var wzSettings = ["BO7_ENGINE": "crossarch", "OWN_MW4_DIR": "example",
                          "IW8MOD_ENGINE": "rosetta", "IW8MOD_GPTK4": "0", "IW8MOD_FEX": "0",
                          "IW8MOD_MAX_DRAWABLES": "2"]
        var wzPrefs = IW8Preferences(wzSettings, warzone: true)
        precondition(wzPrefs.engine == .crossarch && wzPrefs.buffering == .double && wzPrefs.resolution.isEmpty)
        // Canonical IW8MOD_CA_DRAWABLES takes precedence over legacy IW8MOD_MAX_DRAWABLES.
        precondition(IW8Preferences(["IW8MOD_CA_DRAWABLES": "3", "IW8MOD_MAX_DRAWABLES": "2"], warzone: true).buffering == .triple)
        wzPrefs.buffering = .double
        wzPrefs.metal = "1"
        wzPrefs.metalFX = "0"
        wzPrefs.resolution = "1920 1080"
        wzPrefs.save(to: &wzSettings, warzone: true)
        precondition(wzSettings["IW8MOD_ENGINE"] == nil && wzSettings["IW8MOD_GPTK4"] == nil
                     && wzSettings["IW8MOD_FEX"] == nil && wzSettings["IW8MOD_MAX_DRAWABLES"] == nil)
        precondition(wzSettings["IW8MOD_CA_DRAWABLES"] == "2" && wzSettings["IW8MOD_D3DM_MTL4"] == "1"
                     && wzSettings["IW8MOD_METALFX"] == "0" && wzSettings["IW8MOD_RES"] == "1920 1080")
        precondition(IW8Preferences(wzSettings, warzone: true) == wzPrefs)
        // Saving defaults clears both IW8MOD_CA_DRAWABLES and legacy IW8MOD_MAX_DRAWABLES / IW8MOD_FAST_IR.
        wzSettings["IW8MOD_MAX_DRAWABLES"] = "2"
        wzSettings["IW8MOD_FAST_IR"] = "1"
        IW8Preferences().save(to: &wzSettings, warzone: true)
        precondition(wzSettings == ["BO7_ENGINE": "crossarch", "OWN_MW4_DIR": "example"])
        precondition(IW8Preferences(["IW8MOD_CA_DRAWABLES": "9"], warzone: true).buffering == .automatic)
        precondition(IW8Preferences(["IW8MOD_MAX_DRAWABLES": "9"], warzone: true).buffering == .automatic)

        // Legacy IW8MOD_FAST_IR fallback on load and cleanup on save (both disable and migrate-to-canonical).
        let fastIRPatch = Patch.for(.iw8mod).first(where: { $0.key == "IW8MOD_D3DM_FAST_IR" })!
        precondition(!fastIRPatch.isEnabled(in: [:]))
        precondition(fastIRPatch.isEnabled(in: ["IW8MOD_FAST_IR": "1"]))
        precondition(!fastIRPatch.isEnabled(in: ["IW8MOD_FAST_IR": "0"]))
        precondition(!fastIRPatch.isEnabled(in: ["IW8MOD_FAST_IR": ""]))
        precondition(!fastIRPatch.isEnabled(in: ["IW8MOD_D3DM_FAST_IR": "0", "IW8MOD_FAST_IR": "1"]))
        precondition(fastIRPatch.isEnabled(in: ["IW8MOD_D3DM_FAST_IR": "1", "IW8MOD_FAST_IR": "0"]))
        var legacyFastIR = ["BO7_ENGINE": "crossarch", "IW8MOD_FAST_IR": "1"]
        fastIRPatch.apply(false, to: &legacyFastIR)
        precondition(legacyFastIR == ["BO7_ENGINE": "crossarch"])
        legacyFastIR["IW8MOD_FAST_IR"] = "1"
        fastIRPatch.apply(true, to: &legacyFastIR)
        precondition(legacyFastIR == ["BO7_ENGINE": "crossarch", "IW8MOD_D3DM_FAST_IR": "1"])

        // MW2019 (Own Files & Steam Library): 100% preserved Rosetta 2 + CrossArch resolution.
        precondition(engine([:], warzone: false) == .rosetta)
        precondition(engine([:], warzone: false, native: false) == .needsGPTK4)
        precondition(engine(["MW19_ENGINE": "crossarch"], warzone: false, native: false) == .crossarch)
        precondition(engine(["MW19_ENGINE": "arm64"], warzone: false, crossArch: false) == .rosetta)
        precondition(engine(["MW19_ENGINE": "crossarch"], warzone: false, native: false, crossArch: false) == .needsGPTK4)
        precondition(engine([:], warzone: false, driver: false, native: false) == .needsGPTK4)

        var mwSettings = ["BO7_ENGINE": "crossarch", "OWN_MW4_DIR": "example"]
        let mwOriginal = mwSettings
        var mwPrefs = IW8Preferences(mwSettings, warzone: false)
        // Rosetta MW2019: Metal 3 on macOS < 27 and on <= 16 GB Macs (OOM safety); Metal 4 on > 16 GB (18/24 GB+) macOS 27+.
        precondition(IW8Runtime.rosetta.automaticMetal(macOS: 26, warzone: false, isVerdansk: false, memoryGB: 16) == 3)
        precondition(IW8Runtime.rosetta.automaticMetal(macOS: 26, warzone: false, isVerdansk: false, memoryGB: 24) == 3)
        precondition(IW8Runtime.rosetta.automaticMetal(macOS: 27, warzone: false, isVerdansk: false, memoryGB: 16) == 3)
        precondition(IW8Runtime.rosetta.automaticMetal(macOS: 27, warzone: false, isVerdansk: false, memoryGB: 18) == 4)
        precondition(IW8Runtime.rosetta.automaticMetal(macOS: 27, warzone: false, isVerdansk: false, memoryGB: 24) == 4)
        precondition(IW8Runtime.rosetta.description(mwPrefs, macOS: 26, warzone: false, isVerdansk: false, memoryGB: 24).contains("Metal 3"))
        precondition(IW8Runtime.rosetta.description(mwPrefs, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 16).contains("Metal 3"))
        precondition(IW8Runtime.rosetta.description(mwPrefs, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 18).contains("Metal 4"))
        precondition(IW8Runtime.rosetta.description(mwPrefs, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 24).contains("Metal 4"))
        var mwMetal4Override = mwPrefs
        mwMetal4Override.metal = "1"
        precondition(IW8Runtime.rosetta.description(mwMetal4Override, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 16).contains("Metal 4"))
        mwPrefs.engine = .crossarch
        precondition(IW8Runtime.crossarch.description(mwPrefs, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 24).contains("Metal 3"))
        // BO2_XAUDIO copy covers Campaign, Zombies and Multiplayer.
        let bo2SteamXAudio = SteamTitlePatch.forTitle("bo2", isOffline: true).first(where: { $0.key == "BO2_XAUDIO" })
        precondition(bo2SteamXAudio != nil && bo2SteamXAudio!.title.contains("Campaign"))
        let bo2PlutXAudio = Patch.for(.bo2).first(where: { $0.key == "BO2_XAUDIO" })
        precondition(bo2PlutXAudio != nil && bo2PlutXAudio!.info.contains("Campaign"))
        // WAW_XAUDIO parity across Plutonium WaW, Steam WaW, and Own Files WaW.
        let wawPlutXAudio = Patch.for(.waw).first(where: { $0.key == "WAW_XAUDIO" })
        precondition(wawPlutXAudio != nil && wawPlutXAudio!.defaultOn
                     && wawPlutXAudio!.offValue == "0" && wawPlutXAudio!.onValue == "1"
                     && wawPlutXAudio!.title == "Original music & sound fix (XAudio2 2.0)")
        precondition(!Patch.for(.bo1).contains(where: { $0.key == "WAW_XAUDIO" }))
        precondition(!Patch.for(.bo2).contains(where: { $0.key == "WAW_XAUDIO" }))
        for offline in [false, true] {
            let wawTitleXAudio = SteamTitlePatch.forTitle("waw", isOffline: offline).first(where: { $0.key == "WAW_XAUDIO" })
            precondition(wawTitleXAudio != nil && wawTitleXAudio!.defaultOn
                         && wawTitleXAudio!.title == wawPlutXAudio!.title)
        }
        var wawAudioSettings: [String: String] = [:]
        precondition(wawPlutXAudio!.isEnabled(in: wawAudioSettings))
        wawPlutXAudio!.apply(false, to: &wawAudioSettings)
        precondition(wawAudioSettings["WAW_XAUDIO"] == "0" && !wawPlutXAudio!.isEnabled(in: wawAudioSettings))
        wawPlutXAudio!.apply(true, to: &wawAudioSettings)
        precondition(wawAudioSettings["WAW_XAUDIO"] == nil && wawPlutXAudio!.isEnabled(in: wawAudioSettings))
        mwPrefs.metal = "0"
        mwPrefs.metalFX = "0"
        mwPrefs.save(to: &mwSettings, warzone: false)
        precondition(mwSettings["MW19_ENGINE"] == "crossarch" && mwSettings["MW19_D3DM_MTL4"] == "0" && mwSettings["MW19_METALFX"] == "0")
        precondition(IW8Preferences(mwSettings, warzone: false) == mwPrefs)
        IW8Preferences().save(to: &mwSettings, warzone: false)
        precondition(mwSettings == mwOriginal)

        var buffers = ["MW19_MAX_DRAWABLES": "3", "IW8MOD_CA_DRAWABLES": "3"]
        let originalBuffers = buffers
        var mw = IW8Preferences(buffers, warzone: false)
        precondition(mw.buffering == .automatic)
        for mode in [IW8Preferences.Buffering.double, .triple] {
            mw.buffering = mode
            mw.save(to: &buffers, warzone: false)
            precondition(buffers["MW19_CA_DRAWABLES"] == mode.rawValue)
            precondition(IW8Preferences(buffers, warzone: true).buffering == .triple)
            precondition(IW8Preferences(buffers, warzone: false) == mw)
        }
        IW8Preferences().save(to: &buffers, warzone: false)
        precondition(buffers == originalBuffers)
        precondition(IW8Preferences(["MW19_CA_DRAWABLES": "9"], warzone: false).buffering == .automatic)

        // Steam Library MW 2019: Automatic defaults to CrossArch + Wine 12 + Direct scanout
        // on macOS 27+ when CrossArch kit is present, falling back to Rosetta 2 otherwise,
        // while Own Files MW 2019 Automatic remains on Rosetta 2.
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: true) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: false, crossArchKit: true, steamMW19: true) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: false, steamMW19: true) == .rosetta)
        precondition(IW8Runtime.resolve(["MW19_ENGINE": "rosetta"], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: true) == .rosetta)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: false) == .rosetta)
        let steamDesc = IW8Runtime.crossarch.description(IW8Preferences(), macOS: 27, warzone: false, isVerdansk: false, steamMW19: true)
        precondition(steamDesc.contains("CrossArch · Wine 12") && steamDesc.contains("Metal 3") && steamDesc.contains("Direct") && !steamDesc.contains("experimental"))
    }

    static func checkIW8v138AndGraphicsConfig() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("iw8-v138-\(UUID().uuidString)", isDirectory: true)
        let child = root.appendingPathComponent("MW2019-MP-WZ-1.38", isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let key = "99f6826060befc85f6ae6d73934040c2"
        let manifest = "\u{feff}Branch!STRING:0|Active!DEC:1|Build Key!HEX:16|Version!STRING:0\r\n" +
            "retail|0||1.37.0.9000000\r\nretail|1|\(key)|1.38.3.9489393\r\n"
        try Data().write(to: child.appendingPathComponent("ModernWarfare.exe"))
        try manifest.write(to: child.appendingPathComponent("build.info"), atomically: true, encoding: .utf8)

        // Wrapper folder selection works for undotted 1.38 MP+WZ without Campaign files.
        precondition(IW8Folder.selectedRoot(root)?.resolvingSymlinksInPath().path == child.resolvingSymlinksInPath().path)
        let infoUndotted = IW8Folder.inspectBuild(in: child)
        precondition(infoUndotted.family == .v138 && infoUndotted.version == "1.38.3.9489393")
        precondition(infoUndotted.manifestState == .undotted && infoUndotted.buildKey == key && !infoUndotted.hasBuildConfig)
        precondition(!IW8Folder.isVerdansk(in: child))

        // Local Data/config lookup for Build Key.
        let cfgDir = child.appendingPathComponent("Data/config/99/f6", isDirectory: true)
        try fm.createDirectory(at: cfgDir, withIntermediateDirectories: true)
        try Data("cfg".utf8).write(to: cfgDir.appendingPathComponent(key))
        precondition(IW8Folder.inspectBuild(in: child).hasBuildConfig)

        // Safe exclusive repair creates identical .build.info, keeps build.info, and is idempotent.
        try IW8Folder.repairBuildInfo(in: child)
        let infoDotted = IW8Folder.inspectBuild(in: child)
        precondition(infoDotted.family == .v138 && infoDotted.manifestState == .dotted)
        let dottedBytes = try Data(contentsOf: child.appendingPathComponent(".build.info"))
        let undottedBytes = try Data(contentsOf: child.appendingPathComponent("build.info"))
        precondition(dottedBytes == undottedBytes)
        try IW8Folder.repairBuildInfo(in: child) // Idempotent no-op.

        // Conflicting .build.info and build.info must both be preserved and rejected.
        try (manifest + " ").write(to: child.appendingPathComponent(".build.info"), atomically: true, encoding: .utf8)
        let infoConflict = IW8Folder.inspectBuild(in: child)
        precondition(infoConflict.manifestState == .conflict)
        var repairFailed = false
        do { try IW8Folder.repairBuildInfo(in: child) } catch { repairFailed = true }
        precondition(repairFailed)
        let bundled = root.appendingPathComponent("version.dll")
        try Data([1]).write(to: bundled)
        precondition(IW8Folder(child, bundledClient: bundled).blockingProblem?.contains("different contents") == true)

        // Symlinked manifest must be rejected without following.
        try fm.removeItem(at: child.appendingPathComponent(".build.info"))
        try fm.createSymbolicLink(at: child.appendingPathComponent(".build.info"),
                                  withDestinationURL: child.appendingPathComponent("build.info"))
        precondition(IW8Folder.inspectBuild(in: child).manifestState == .symlink)
        try fm.removeItem(at: child.appendingPathComponent(".build.info"))
        try IW8Folder.repairBuildInfo(in: child)

        // Discord DLL non-executing PE64 inspection (absent, Themida section, clean unknown).
        precondition(IW8Folder.inspectDiscordDLL(in: child) == .absent)
        func makeSyntheticPE64(sectionName: String, exportName: String? = nil) -> Data {
            var d = Data(count: 0x1000)
            d[0] = 0x4D; d[1] = 0x5A // MZ
            d[0x3C] = 0x80 // PE offset 0x80
            d[0x80] = 0x50; d[0x81] = 0x45 // PE\0\0
            d[0x84] = 0x64; d[0x85] = 0x86 // Machine AMD64 (0x8664)
            d[0x86] = 0x01; d[0x87] = 0x00 // 1 section
            d[0x94] = 0xF0; d[0x95] = 0x00 // OptionalHeader size 0xF0
            d[0x98] = 0x0B; d[0x99] = 0x02 // PE32+ magic (0x20B)
            let secOff = 0x80 + 24 + 0xF0
            for (i, b) in sectionName.utf8.prefix(8).enumerated() { d[secOff + i] = b }
            // VirtualSize = 0x800, VirtualAddress = 0x1000, RawSize = 0x800, RawPtr = 0x400
            d[secOff + 8] = 0x00; d[secOff + 9] = 0x08
            d[secOff + 12] = 0x00; d[secOff + 13] = 0x10
            d[secOff + 16] = 0x00; d[secOff + 17] = 0x08
            d[secOff + 20] = 0x00; d[secOff + 21] = 0x04
            if let exp = exportName {
                // Export directory RVA = 0x1000 (file off 0x400)
                d[0x98 + 112] = 0x00; d[0x98 + 113] = 0x10
                d[0x400 + 24] = 0x01 // NumberOfNames = 1
                // AddressOfNames RVA = 0x1100 (file off 0x500)
                d[0x400 + 32] = 0x00; d[0x400 + 33] = 0x11
                // Name RVA = 0x1120 (file off 0x520)
                d[0x500] = 0x20; d[0x501] = 0x11
                for (i, b) in exp.utf8.enumerated() { d[0x520 + i] = b }
            }
            return d
        }
        let dllURL = child.appendingPathComponent("discord_game_sdk.dll")
        try makeSyntheticPE64(sectionName: ".themida", exportName: "DiscordCreate").write(to: dllURL)
        precondition(IW8Folder.inspectDiscordDLL(in: child) == .themida)
        let goodSrc = root.appendingPathComponent("good-discord.dll")
        try makeSyntheticPE64(sectionName: ".text", exportName: "DiscordCreate").write(to: goodSrc)
        try IW8Folder.replaceDiscordDLL(in: child, with: goodSrc)
        precondition(IW8Folder.inspectDiscordDLL(in: child) == .unknown)
        precondition(fm.fileExists(atPath: child.appendingPathComponent("discord_game_sdk.dll.sil-backup").path))

        // IW8GraphicsConfigStore: CrossArch-only lane, prefix isolation, parsing, presets, backups, optimistic lock, stamp.
        precondition(IW8GraphicsLane.allCases == [.crossarch])
        precondition(IW8GraphicsConfigStore.availableLanes() == [.crossarch])
        let fakeHome = root.appendingPathComponent("sil-home", isDirectory: true)
        let players138 = fakeHome.appendingPathComponent("prefix-iw8-crossarch-138/drive_c/users/crossover/Documents/Call of Duty Modern Warfare (1.38.3)/players", isDirectory: true)
        try fm.createDirectory(at: players138, withIntermediateDirectories: true)
        let cfgURL = players138.appendingPathComponent("config.cfg")
        let origCfg = """
        // generated by Infinity Ward\r
        setcl 1950622058 "64"\r
        setcl -1202901244 "64"\r
        setcl 1659218611 "0"\r
        setcl -1457215672 "Extra"\r
        setcl 834974127 "SMAA T2x"\r
        setcl -2074405569 "SMAA T2x"\r
        setcl -2010075995 "TEXTURE_FILTER_ANISO16X"\r
        setcl -1492172900 "Fullscreen borderless window"\r
        """
        try Data(origCfg.utf8).write(to: cfgURL)
        precondition(IW8GraphicsConfigStore.locateConfig(home: fakeHome, family: .v138, lane: .crossarch)?.path == cfgURL.path)
        precondition(IW8GraphicsConfigStore.locateConfig(home: fakeHome, family: .v144, lane: .crossarch) == nil)
        let loaded = try IW8GraphicsConfigStore.readRegularText(at: cfgURL)
        let parsed = try IW8GraphicsConfigStore.transform(loaded).values
        precondition(parsed.renderResolution == 64 && parsed.shadowQuality == "Extra")
        let bdir = IW8GraphicsConfigStore.backupDirectory(home: fakeHome, family: .v138, lane: .crossarch)
        try IW8GraphicsConfigStore.save(configURL: cfgURL, backupDir: bdir, expectedOriginal: loaded, newValues: .balanced, checkRunning: false)
        let afterText = try IW8GraphicsConfigStore.readRegularText(at: cfgURL)
        let afterValues = try IW8GraphicsConfigStore.transform(afterText).values
        precondition(afterValues == .balanced)
        precondition(afterText.contains("Fullscreen borderless window"))
        precondition(IW8GraphicsConfigStore.listBackups(in: bdir).count == 1)
        precondition(fm.fileExists(atPath: players138.appendingPathComponent(".sil-iw8-user-graphics").path))
        // Optimistic lock rejects stale original.
        var staleRejected = false
        do {
            try IW8GraphicsConfigStore.save(configURL: cfgURL, backupDir: bdir, expectedOriginal: loaded, newValues: .performance, checkRunning: false)
        } catch { staleRejected = true }
        precondition(staleRejected)
        // Duplicate keys rejected cleanly.
        precondition((try? IW8GraphicsConfigStore.transform(origCfg + origCfg)) == nil)
    }

    static func checkOwnFilesBannerAndWatcher() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let ownViews = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/OwnFilesViews.swift"), encoding: .utf8)
        precondition(!ownViews.contains("hasCrossArchFolder"))
        precondition(!ownViews.contains("MW4, BO6 and Cold War"))
        precondition(!ownViews.contains("MW4, BO6 or Cold War"))
        precondition(ownViews.contains("BluetoothControllerBanner"))
        precondition(ownViews.contains("all games"))
        precondition(ownViews.contains("System Settings → Privacy & Security → Input Monitoring"))
        precondition(ownViews.contains("“−”") && ownViews.contains("“+”"))

        let model = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/Model.swift"), encoding: .utf8)
        precondition(model.contains("func watchedClassicExecutable("))
        precondition(model.contains("case (\"mw3\", \"sp\", \"iwpad\"):"))
        precondition(model.contains("resolveEntryCaseInsensitive(\"iw5-mod.exe\", in: folder)"))
        precondition(model.contains("case (\"mw2\", \"sp\", \"iwpad\"), (\"mw2\", \"sp\", \"mw2enhanced_iwpad\"):"))
        precondition(model.contains("resolveEntryCaseInsensitive(\"iw4x-sp.exe\", in: folder)"))
        precondition(model.contains(#"iw4x(-sp|-launcher)?\.exe"#))
        precondition(model.contains(#"iw5-mod\.exe"#))
    }

    static func main() throws {
        checkLibraryNavigation()
        try checkVerdansk()
        checkIW8Runtimes()
        try checkIW8v138AndGraphicsConfig()
        try checkOwnFilesBannerAndWatcher()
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
