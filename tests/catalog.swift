// Export actual Swift catalog values so tests can compare them to the shell
// launch routes without opening Siliconium or a game.
import Foundation

@main
struct CatalogTests {
    static func checkLibraryNavigation() {
        let rows = GameTab.allCases.flatMap(\.games)
        precondition(rows.count == Set(rows).count)
        precondition(GameTab.libraries.games == [.steam, .battlenet, .plutonium, .ownFiles])
        let clients = GameTab.clients.games
        let iw6xIdx = clients.firstIndex(of: .iw6x)!
        let s1xIdx = clients.firstIndex(of: .s1x)!
        let boiiiIdx = clients.firstIndex(of: .boiii)!
        precondition(iw6xIdx + 1 == s1xIdx && s1xIdx + 1 == boiiiIdx, "Ghosts (IW6X) above AW (S1X Client), both before BOIII")
        for showMac in [false, true] {
            let visibleClients = GameTab.clients.sidebarGames(showBO3ForMac: showMac)
            precondition(visibleClients.contains(.iw6x) && visibleClients.contains(.s1x))
        }
        precondition(Game.iw6x.title == "Ghosts" && Game.iw6x.year == "2013"
                     && Game.iw6x.client == "IW6X" && Game.iw6x.tileClient == "IW6X"
                     && Game.iw6x.subtitle == "IW6X · Campaign, Multiplayer, Extinction"
                     && Game.iw6x.badge == "IW6" && Game.iw6x.folderKey == "IW6X_DIR"
                     && Game.iw6x.usesCBLauncher && Game.iw6x.avoid != nil
                     && Game.iw6x.modes.map(\.id) == ["play"])
        precondition(Game.s1x.title == "Advanced Warfare" && Game.s1x.year == "2014"
                     && Game.s1x.client == "S1X Client" && Game.s1x.tileClient == "S1X"
                     && Game.s1x.subtitle == "S1X Client · Campaign, Multiplayer, Exo Zombies, Exo Survival"
                     && Game.s1x.badge == "S1" && Game.s1x.folderKey == "S1X_DIR"
                     && Game.s1x.usesCBLauncher && Game.s1x.modes.map(\.id) == ["play"])
        precondition(Game.iw7mod.client == "IW7-Mod (CBServers)"
                     && Game.iw7mod.subtitle.hasPrefix("IW7-Mod (CBServers) ·"))
        precondition(Game.iw7mod.usesCBLauncher && !Game.horizonmw.usesCBLauncher)
        precondition(Game.sidebarTarget(for: "iw6") == .ownFiles)
        precondition(Game.sidebarTarget(for: "iw6x") == .iw6x && Game.sidebarTarget(for: "s1x") == .s1x)
        let iw6xPatchKeys = Set(Patch.for(.iw6x).map(\.key))
        precondition(iw6xPatchKeys == ["HIDE_ON_CMDTAB", "IW6X_HWBP64", "IW6X_TUNE", "IW6X_GPU_ID", "IW6X_SCREEN", "IW6X_DISPLAY_MODE", "IW6X_ASYNC", "IW6X_FRAME_PACING"])
        precondition(Patch.for(.iw6x).allSatisfy(\.defaultOn))
        let s1xPatchKeys = Set(Patch.for(.s1x).map(\.key))
        precondition(s1xPatchKeys == ["HIDE_ON_CMDTAB", "S1X_HWBP64", "S1X_DXMT_FIX", "S1X_NETSTATE", "S1X_SCREEN", "S1X_DISPLAY_MODE", "S1X_ASYNC", "S1X_FRAME_PACING"])
        precondition(Patch.for(.s1x).allSatisfy(\.defaultOn))
        // Steam Library Ghosts and AW must remain unlinked from IW6X / S1X Client.
        let steamGhosts = SteamTitle.catalog.first { $0.id == "ghosts" }!
        let steamAW = SteamTitle.catalog.first { $0.id == "aw" }!
        precondition(steamGhosts.linked == nil && steamGhosts.mods.isEmpty)
        precondition(steamAW.linked == nil && steamAW.mods.isEmpty)
        precondition(Array(GameTab.clients.sidebarGames(showBO3ForMac: true).suffix(5)) == [.iw8mod, .iw8x, .t9mod, .t10mod, .kronos])
        let keepSettings = SteamTitlePatch.forTitle("coldwar", isOffline: true).filter { $0.key == "COLDWAR_KEEP_SETTINGS" }
        precondition(keepSettings.count == 1 && keepSettings[0].defaultOn && keepSettings[0].offValue == "0")
        precondition(Game.t9mod.client == "T9-Mod" && Game.t9mod.year == "2020" && Game.t9mod.folderKey == "T9MOD_DIR")
        precondition(SteamTitle.t9mod.id == "t9mod" && SteamTitle.t9mod.opensLinked)
        let ownColdWar = OwnGameTitle.catalog.first { $0.id == "coldwar" }!
        precondition(ownColdWar.mods.map(\.id) == ["t9mod"] && ownColdWar.mods[0].opensLinked)
        precondition(Game.iw8mod.title == "Modern Warfare (2019)" && Game.iw8mod.client == "IW8-Mod"
                     && Game.iw8mod.tileClient == "IW8-Mod" && Game.iw8mod.badge == "IW8"
                     && Game.iw8mod.year == "2019" && Game.iw8mod.folderKey == "IW8MOD_DIR"
                     && !Game.iw8mod.usesEngine && Game.iw8mod.modes.map(\.id) == ["warzone"])
        precondition(Game.iw8mod.subtitle.contains("1.38 (MP + Warzone)")
                     && Game.iw8mod.subtitle.contains("1.44 (Warzone)")
                     && Game.iw8mod.subtitle.contains("1.64 / 1.67 (Warzone)"))
        precondition(Game.iw8x.title == "Modern Warfare (2019)" && Game.iw8x.client == "IW8x"
                     && Game.iw8x.tileClient == "IW8x" && Game.iw8x.badge == "8X"
                     && Game.iw8x.year == "2019" && Game.iw8x.folderKey == "IW8X_DIR"
                     && Game.iw8x.subtitle == "IW8x · Online Client"
                     && !Game.iw8x.usesEngine && Game.iw8x.modes.map(\.id) == ["play"])
        precondition(Game.sidebarTarget(for: "iw8x") == .iw8x)
        precondition(IW8Preferences.versions.contains("1.38 (MP + Warzone)")
                     && IW8Preferences.versions.contains("1.44 (Warzone)")
                     && IW8Preferences.versions.contains("1.64 / 1.67 (Warzone)"))
        precondition(Game.t10mod.title == "Black Ops 6" && Game.t10mod.client == "T10-Mod" && Game.t10mod.year == "2024")
        precondition(Game.t10mod.subtitle == "T10-Mod · Multiplayer")
        precondition(!Game.t10mod.subtitle.contains("Zombies") && !Game.t10mod.subtitle.contains("Campaign"))
        precondition(SteamTitle.t10mod.parts == "Multiplayer")
        precondition(Game.kronos.title == "Black Ops 7" && Game.kronos.client == "Kronos Launcher" && Game.kronos.year == "2025")
        precondition(MW19BanWarning.isConfirmed("Yes"))
        precondition(MW19BanWarning.isConfirmed("  Yes \n"))
        for rejected in ["", "yes", "YES", "y", "No", "Yes!", "Yes please"] {
            precondition(!MW19BanWarning.isConfirmed(rejected))
        }
        precondition(MW19BanWarning.steamProtectedIds == ["mw19", "coldwar"])
        precondition(MW19BanWarning.requiresWarning(steamTitleId: "mw19"))
        precondition(MW19BanWarning.requiresWarning(steamTitleId: "coldwar"))
        precondition(!MW19BanWarning.requiresWarning(steamTitleId: "bo3"))
        precondition(MW19BanWarning.displayName(for: ["mw19"]) == "Call of Duty: Modern Warfare (2019)")
        precondition(MW19BanWarning.displayName(for: ["coldwar"]) == "Call of Duty: Black Ops Cold War")
        precondition(MW19BanWarning.displayName(for: ["coldwar", "mw19"]) == "Call of Duty: Modern Warfare (2019) & Black Ops Cold War")
        precondition(MW19BanWarning.Action.play.actionLabel == "Play")
        precondition(MW19BanWarning.Action.download.actionLabel == "Download")
        precondition(MW19BanWarning.Action.play.reminderLine.contains("click Play"))
        precondition(MW19BanWarning.Action.download.reminderLine.contains("click Download"))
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
        let ownBO6 = OwnGameTitle.catalog.first { $0.id == "bo6" }!
        precondition(ownBO6.mode.id == "play" && ownBO6.mode.title == "Play")
        precondition(ownBO6.mods.map(\.id) == ["t10mod"] && ownBO6.defaultModId == nil)
        precondition(ownBO6.altExes.contains("cod24-cod.exe") && ownBO6.altExes.contains("mp24-cod.exe"))
        precondition(!SteamTitle.catalog.contains { $0.id == "bo6" })
        precondition(OwnGameTitle.catalog.filter { $0.folderKey == "OWN_VANGUARD_DIR" }.map(\.id) == ["vanguard"])
        let ownVanguard = OwnGameTitle.catalog.first { $0.id == "vanguard" }!
        precondition(ownVanguard.mode.id == "play" && ownVanguard.mode.title == "Play" && ownVanguard.mode.exe == "Vanguard.exe")
        precondition(ownVanguard.altExes.contains("Call of Duty/Vanguard.exe") && ownVanguard.altExes.contains("_retail_/Vanguard.exe"))
        precondition(OwnGameTitle.vanguardWrapperFolderNames.contains("CODV"))
        precondition(OwnGameTitle.catalog.filter { $0.folderKey == "OWN_MWII_DIR" }.map(\.id) == ["mwii"])
        precondition(OwnGameTitle.catalog.filter { $0.folderKey == "OWN_MWIII_DIR" }.map(\.id) == ["mwiii"])
        let ownMWII = OwnGameTitle.catalog.first { $0.id == "mwii" }!
        precondition(ownMWII.mode.id == "sp" && ownMWII.mode.title == "Campaign" && ownMWII.mode.exe == "sp22/sp22-cod.exe")
        precondition(ownMWII.additionalModes.isEmpty)
        precondition(ownMWII.candidateExes(forMode: "sp") == OwnGameTitle.mwiiCampaignExes)
        precondition(OwnGameTitle.mwiiWrapperFolderNames.contains("Call of Duty - Modern Warfare II"))
        let mwiiPatches = SteamTitlePatch.forTitle("mwii", isOffline: true)
        precondition(mwiiPatches.contains { $0.key == "MWII_D3DM_FAST_IR" && !$0.defaultOn })
        precondition(mwiiPatches.contains { $0.key == "MWII_PERF_TUNE" && $0.defaultOn })
        precondition(mwiiPatches.contains { $0.key == "MWII_DISMISS_OPTIMAL" && $0.defaultOn })
        precondition(!mwiiPatches.contains { $0.key == "MWII_DLSS_FG" })
        precondition(!mwiiPatches.contains { $0.key == "MWII_METALFX" })
        let ownMWIII = OwnGameTitle.catalog.first { $0.id == "mwiii" }!
        precondition(ownMWIII.mode.id == "sp" && ownMWIII.mode.title == "Campaign" && ownMWIII.mode.exe == "sp23/sp23-cod.exe")
        precondition(ownMWIII.additionalModes.map(\.id) == ["mp"]
                     && ownMWIII.additionalModes[0].title == "MP / Zombies"
                     && ownMWIII.additionalModes[0].exe == "cod23-cod.exe")
        precondition(ownMWIII.candidateExes(forMode: "sp") == OwnGameTitle.mwiiiCampaignExes)
        precondition(ownMWIII.candidateExes(forMode: "mp") == OwnGameTitle.mwiiiMPZombiesExes)
        precondition(OwnGameTitle.mwiiiWrapperFolderNames.contains("Call of Duty - Modern Warfare III"))
        for id in ["vanguard", "mwii", "mwiii"] {
            let p = id.uppercased()
            let patches = SteamTitlePatch.forTitle(id, isOffline: true)
            precondition(patches.contains { $0.key == "\(p)_REFLEX_SLEEP" && $0.defaultOn })
            precondition(patches.contains { $0.key == "\(p)_DIRECT_SCANOUT" && $0.defaultOn })
            precondition(patches.contains { $0.key == "\(p)_MIC_CAPTURE" && !$0.defaultOn })
            var settings = ["BO7_ENGINE": "auto"]
            var prefs = IWDX12Preferences(settings, prefix: id)
            precondition(prefs == IWDX12Preferences() && prefs.engine == .crossarch)
            prefs.buffering = .double
            prefs.metal = "1"
            prefs.metalFX = "0"
            prefs.resolution = "1920 1080"
            settings["\(p)_ENGINE"] = "rosetta"
            prefs.save(to: &settings, prefix: id)
            precondition(IWDX12Preferences(settings, prefix: id) == prefs
                         && settings["\(p)_ENGINE"] == nil
                         && settings["\(p)_CA_DRAWABLES"] == "2"
                         && settings["\(p)_RES"] == "1920 1080")
            IWDX12Preferences().save(to: &settings, prefix: id)
            precondition(settings == ["BO7_ENGINE": "auto"])
            precondition(IWDX12Runtime.resolve([:], prefix: id, nativeKit: true, crossArchKit: true, macOSMajor: 27) == .crossarch)
            precondition(IWDX12Runtime.resolve(["\(p)_ENGINE": "rosetta"], prefix: id, nativeKit: true, crossArchKit: true, macOSMajor: 27) == .crossarch)
            precondition(IWDX12Runtime.resolve([:], prefix: id, nativeKit: true, crossArchKit: false, macOSMajor: 27) == .needsGPTK4)
            precondition(IWDX12Runtime.resolve([:], prefix: id, nativeKit: true, crossArchKit: true, macOSMajor: 26) == .needsMacOS27)
            precondition(IWDX12Runtime.resolve([:], prefix: id, nativeKit: false, crossArchKit: false, macOSMajor: 27) == .needsGPTK4)
        }
        precondition(!IWDX12Runtime.crossarch.needsRosetta && !IWDX12Runtime.needsGPTK4.needsRosetta && !IWDX12Runtime.needsMacOS27.needsRosetta)
        precondition(IWDX12Runtime.crossarch.automaticMetal(macOS: 27, memoryGB: 16) == 4)
        precondition(IWDX12Runtime.crossarch.description(IWDX12Preferences(), macOS: 27, memoryGB: 16)
                     == "CrossArch · Wine 12 · GPTK 4 · Metal 4 · MetalFX · Direct")
        precondition(IWDX12Runtime.needsGPTK4.description(IWDX12Preferences(), macOS: 27, memoryGB: 16) == "GPTK 4 CrossArch required")
        precondition(IWDX12Runtime.needsMacOS27.description(IWDX12Preferences(), macOS: 26, memoryGB: 16) == "macOS 27 required")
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
        let iw8xPatches = Patch.for(.iw8x)
        let iw8xKeys = Set(iw8xPatches.map(\.key))
        precondition(iw8xKeys == ["IW8X_BINK_FIX", "IW8X_D3DM_FAST_IR", "IW8X_PERF_TUNE", "IW8X_BORDERLESS",
                                  "IW8X_MIC_CAPTURE", "IW8X_REFLEX_SLEEP", "IW8X_HUD", "IW8X_DISPLAY_MODE"])
        precondition(iw8xPatches.first(where: { $0.key == "IW8X_MIC_CAPTURE" })?.defaultOn == false)
        precondition(iw8xPatches.first(where: { $0.key == "IW8X_HUD" })?.defaultOn == false)
        precondition(iw8xPatches.first(where: { $0.key == "IW8X_D3DM_FAST_IR" })?.defaultOn == false)
        precondition(iw8xPatches.first(where: { $0.key == "IW8X_REFLEX_SLEEP" })?.defaultOn == true)
        var iw8xSettings = ["IW8MOD_RES": "1920 1080"]
        var iw8xPrefs = IW8Preferences(iw8x: iw8xSettings)
        precondition(iw8xPrefs == IW8Preferences())
        iw8xPrefs.buffering = .double
        iw8xPrefs.metal = "1"
        iw8xPrefs.metalFX = "0"
        iw8xPrefs.resolution = "2560 1440"
        iw8xPrefs.saveIW8x(to: &iw8xSettings)
        precondition(IW8Preferences(iw8x: iw8xSettings) == iw8xPrefs
                     && iw8xSettings["IW8X_CA_DRAWABLES"] == "2"
                     && iw8xSettings["IW8X_D3DM_MTL4"] == "1"
                     && iw8xSettings["IW8X_METALFX"] == "0"
                     && iw8xSettings["IW8X_RES"] == "2560 1440")
        IW8Preferences().saveIW8x(to: &iw8xSettings)
        precondition(iw8xSettings == ["IW8MOD_RES": "1920 1080"])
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
        mw4.reflectionStages = "4"
        mw4.aimInput = "controller"
        mw4.save(to: &mw4Own)
        precondition(MW4Graphics(mw4Own) == mw4
                     && mw4Own["MW4_CA_DRAWABLES"] == "2"
                     && mw4Own["MW4_D3DM_MTL4"] == "0"
                     && mw4Own["MW4_METALFX"] == "1"
                     && mw4Own["MW4_DLSS_FG"] == "0"
                     && mw4Own["MW4_RES"] == "1920 1080"
                     && mw4Own["MW4_REFLECTION_STAGES"] == "4"
                     && mw4Own["MW4_AIM_INPUT"] == "controller")
        MW4Graphics().save(to: &mw4Own)
        precondition(mw4Own == mw4OtherTitles)
        precondition(MW4Graphics([
            "MW4_CA_DRAWABLES": "9", "MW4_D3DM_MTL4": "auto", "MW4_METALFX": "bad",
            "MW4_DLSS_FG": "2", "MW4_REFLECTION_STAGES": "9", "MW4_AIM_INPUT": "touch"
        ]) == MW4Graphics())
        precondition(MW4Graphics(["MW4_REFLECTION_STAGES": "1"]).reflectionStages == "1")
        precondition(MW4Graphics(["MW4_REFLECTION_STAGES": "2"]).reflectionStages == "2")
        precondition(MW4Graphics(["MW4_REFLECTION_STAGES": "4"]).reflectionStages == "4")
        let uwRes = MW4EffectiveResolution.compute(
            resolutionSetting: "", metalFX: "auto", upscalingQuality: .auto,
            desktopPointWidth: 3440, desktopPointHeight: 1440,
            desktopPixelWidth: 3440, desktopPixelHeight: 1440,
            hardware: MW4HardwareProfile(memoryGB: 16, gpuCores: 16, chipGen: 1)
        )
        precondition(uwRes.outputWidth == 1920 && uwRes.outputHeight == 804)
        let mbp14Res = MW4EffectiveResolution.compute(
            resolutionSetting: "", metalFX: "auto", upscalingQuality: .auto,
            desktopPointWidth: 1512, desktopPointHeight: 982,
            desktopPixelWidth: 3024, desktopPixelHeight: 1964,
            hardware: MW4HardwareProfile(memoryGB: 16, gpuCores: 16, chipGen: 1)
        )
        precondition(mbp14Res.outputWidth == 1920 && mbp14Res.outputHeight == 1246)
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
        for query in ["CoD3", "PS2", "PlayStation 2", "2006", "Call of Duty 3", "CoD3 PAL", "NTSC",
                      "SLUS-21426", "SLES-54166", "SLES_541.67", "SLES-54168"] {
            precondition(results(query) == ["cod3"])
        }
        precondition(OwnGameTitle.catalog.filter { $0.folderKey == "OWN_COD3_ISO" }.map(\.id) == ["cod3"])
        precondition(!SteamTitle.catalog.contains { $0.id == "cod3" })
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
        let mw19Idx = SteamTitle.catalog.firstIndex { $0.id == "mw19" }!
        let coldWarIdx = SteamTitle.catalog.firstIndex { $0.id == "coldwar" }!
        precondition(coldWarIdx == mw19Idx + 1)
        let steamColdWar = SteamTitle.catalog[coldWarIdx]
        precondition(steamColdWar.linked == .t9mod && steamColdWar.mods.map(\.id) == ["t9mod"] && steamColdWar.mods[0].opensLinked)
        precondition(steamColdWar.modes.map(\.id) == ["play"])
        precondition(steamColdWar.modes.map(\.exe) == ["BlackOpsColdWar.exe"])
        precondition(steamColdWar.avoid != nil)
        for query in ["Cold War", "Black Ops Cold War", "T9", "BOCW", "BO5"] {
            let hits = SteamTitle.catalog.filter {
                LibrarySearch.matches(query, title: $0.title, id: $0.id, badge: $0.badge, year: $0.year)
            }.map(\.id)
            precondition(hits == ["coldwar"])
        }
        let steamColdWarPatches = SteamTitlePatch.forTitle("coldwar", isOffline: false)
        precondition(steamColdWarPatches.contains { $0.key == "COLDWAR_PERF_TUNE" && $0.defaultOn })
        precondition(steamColdWarPatches.contains { $0.key == "COLDWAR_KEEP_SETTINGS" && $0.defaultOn })
        precondition(steamColdWarPatches.contains { $0.key == "COLDWAR_REFLEX_SLEEP" && $0.defaultOn })
        precondition(steamColdWarPatches.contains { $0.key == "COLDWAR_MIC_CAPTURE" && !$0.defaultOn })
        precondition(steamColdWarPatches.contains { $0.key == "COLDWAR_BINK_FIX" && !$0.defaultOn })
        let steamMW19Patches = SteamTitlePatch.forTitle("mw19", isOffline: false)
        let ownMW19Patches = SteamTitlePatch.forTitle("mw19", isOffline: true)
        precondition(!steamMW19Patches.contains { $0.key == "MW19_HOT_NOP" })
        precondition(!steamMW19Patches.contains { $0.key == "MW19_BINK_FIX" })
        let steamBink = steamMW19Patches.filter { $0.key == "STEAM_MW19_BINK_FIX" }
        precondition(steamBink.count == 1 && !steamBink[0].defaultOn)
        let steamMic = steamMW19Patches.filter { $0.key == "MW19_MIC_CAPTURE" }
        precondition(steamMic.count == 1 && !steamMic[0].defaultOn)
        precondition(!ownMW19Patches.contains { $0.key == "MW19_HOT_NOP" })
        precondition(ownMW19Patches.contains { $0.key == "MW19_BINK_FIX" && $0.defaultOn })
        for query in ["Cold War", "Black Ops Cold War", "T9", "BOCW", "BO5"] {
            precondition(results(query) == ["coldwar"])
        }
        for query in ["Black Ops 6", "BO6", "cod24", "sp24", "t10", "2024"] {
            precondition(results(query) == ["bo6"])
        }
        for query in ["Vanguard", "vg", "cod21", "s4", "2021"] {
            precondition(results(query) == ["vanguard"])
        }
        for query in ["Modern Warfare II", "MWII"] {
            precondition(results(query) == ["mwii", "mwiii"])
        }
        for query in ["mw22", "mw2022", "cod22", "sp22", "iw9", "2022"] {
            precondition(results(query) == ["mwii"])
        }
        for query in ["Modern Warfare III", "MWIII", "mw23", "mw2023", "cod23", "sp23", "jup", "2023"] {
            precondition(results(query) == ["mwiii"])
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
        // Selection validates the user-supplied IW8-Mod client (iw8-mod.exe) inside the game folder
        // or in the shared user drop-in folder (~Library/Application Support/Siliconium/iw8mod/iw8-mod.exe).
        let client = child.appendingPathComponent("IW8-MOD.Exe")
        let shared = root.appendingPathComponent("iw8-mod.exe")
        func installation() -> IW8Folder { IW8Folder(child, sharedClient: shared) }
        let problem = installation().clientProblem
        precondition(problem?.contains("IW8-Mod") == true && problem?.contains("iw8-mod.exe") == true)
        precondition(problem?.contains("Download iw8-mod.exe") == true && problem?.contains("Reinstall Siliconium") == false)
        let validEXE: Data = {
            var d = Data(repeating: 0, count: 128)
            d[0] = 0x4D; d[1] = 0x5A // MZ
            d[0x3C] = 0x40           // e_lfanew = 0x40
            d[0x40] = 0x50; d[0x41] = 0x45 // PE\0\0
            d[0x56] = 0x02; d[0x57] = 0x00 // IMAGE_FILE_EXECUTABLE_IMAGE (non-DLL)
            return d
        }()
        try Data().write(to: shared)
        precondition(installation().clientProblem == problem)
        try validEXE.write(to: shared)
        precondition(installation().clientProblem == nil && !fm.fileExists(atPath: client.path))
        try fm.createDirectory(at: client, withIntermediateDirectories: false)
        let conflict = installation().clientProblem
        precondition(conflict?.contains("iw8-mod.exe") == true && conflict != problem)
        precondition(conflict?.contains("Siliconium can install") == false)
        try fm.removeItem(at: client)
        try Data().write(to: client)
        precondition(installation().clientProblem == conflict)
        try fm.removeItem(at: client)
        try fm.createSymbolicLink(at: client, withDestinationURL: shared)
        precondition(installation().clientProblem == conflict)
        try fm.removeItem(at: shared)
        precondition(installation().clientProblem == conflict) // Dangling link.
        try fm.removeItem(at: client)
        try validEXE.write(to: client)
        precondition(installation().clientProblem == nil) // No shared client or batch file required.
        let alternate = child.appendingPathComponent("iw8-mod.exe")
        if !fm.fileExists(atPath: alternate.path) { // Case-sensitive volume.
            try validEXE.write(to: alternate)
            precondition(installation().clientProblem != nil)
            try fm.removeItem(at: alternate)
        }
        try fm.removeItem(at: client)
        try validEXE.write(to: shared)
        for version in ["1.64", "1.67"] {
            try (header + "retail|1||" + version).write(to: child.appendingPathComponent(".build.info"),
                                                        atomically: true, encoding: .utf8)
            precondition(installation().clientProblem == nil)
            try Data().write(to: client)
            precondition(installation().clientProblem == conflict)
            try fm.removeItem(at: client)
        }
        try fm.removeItem(at: shared)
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
        // Replay-only folder (IW8x / replay build) is also recognized by selectedRoot.
        let replayDir = root.appendingPathComponent("ReplayOnly", isDirectory: true)
        try fm.createDirectory(at: replayDir, withIntermediateDirectories: true)
        try Data().write(to: replayDir.appendingPathComponent("game_dx12_ship_replay.exe"))
        precondition(IW8Folder.selectedRoot(replayDir) == replayDir)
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

        // MW2019 (Own Files & Steam Library): Wine 12 ARM64 CrossArch-only (macOS 27+, zero Rosetta 2 fallback).
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: false, crossArchKit: true, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve(["MW19_ENGINE": "rosetta"], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve(["MW19_ENGINE": "arm64"], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: false, macOSMajor: 27) == .needsGPTK4)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, macOSMajor: 26) == .needsMacOS27)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: false, nativeKit: true, crossArchKit: false, macOSMajor: 27) == .needsGPTK4)

        var mwSettings = ["BO7_ENGINE": "crossarch", "OWN_MW4_DIR": "example", "MW19_ENGINE": "rosetta"]
        let mwOriginal = ["BO7_ENGINE": "crossarch", "OWN_MW4_DIR": "example"]
        var mwPrefs = IW8Preferences(mwSettings, warzone: false)
        precondition(mwPrefs.engine == .crossarch)
        let ownMW19Desc = IW8Runtime.crossarch.description(mwPrefs, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 24)
        precondition(ownMW19Desc.contains("CrossArch · Wine 12") && ownMW19Desc.contains("Metal 3")
                     && ownMW19Desc.contains("Direct") && !ownMW19Desc.contains("experimental") && !ownMW19Desc.contains("Rosetta"))
        var mwMetal4Override = mwPrefs
        mwMetal4Override.metal = "1"
        precondition(IW8Runtime.crossarch.description(mwMetal4Override, macOS: 27, warzone: false, isVerdansk: false, memoryGB: 16).contains("Metal 4"))
        precondition(IW8Runtime.needsGPTK4.description(mwPrefs, macOS: 27, warzone: false, isVerdansk: false) == "GPTK 4 CrossArch required")
        precondition(IW8Runtime.needsMacOS27.description(mwPrefs, macOS: 26, warzone: false, isVerdansk: false) == "macOS 27 required")
        precondition(!SteamTitlePatch.forTitle("mw19", isOffline: true).contains(where: { $0.key == "MW19_HOT_NOP" }))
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
        precondition(mwSettings["MW19_ENGINE"] == nil && mwSettings["MW19_D3DM_MTL4"] == "0" && mwSettings["MW19_METALFX"] == "0")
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

        // Steam Library & Own Files MW 2019: both require macOS 27+ and CrossArch kit (zero Rosetta 2 fallback).
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: true, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: false, crossArchKit: true, steamMW19: true, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: false, steamMW19: true, macOSMajor: 27) == .needsGPTK4)
        precondition(IW8Runtime.resolve(["MW19_ENGINE": "rosetta"], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: true, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: false, macOSMajor: 27) == .crossarch)
        precondition(IW8Runtime.resolve([:], warzone: false, hasDriver: true, nativeKit: true, crossArchKit: true, steamMW19: true, macOSMajor: 26) == .needsMacOS27)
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
        let shared = root.appendingPathComponent("iw8-mod.exe")
        var validEXE = Data(repeating: 0, count: 128)
        validEXE[0] = 0x4D; validEXE[1] = 0x5A
        validEXE[0x3C] = 0x40
        validEXE[0x40] = 0x50; validEXE[0x41] = 0x45
        validEXE[0x56] = 0x02; validEXE[0x57] = 0x00
        try validEXE.write(to: shared)
        precondition(IW8Folder(child, sharedClient: shared).blockingProblem?.contains("different contents") == true)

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

        // IW8xGraphicsConfigStore: plain-text `seta` format, FOV support, sibling config-*.cfg sync, backups, optimistic lock.
        let playersIW8x = fakeHome.appendingPathComponent("prefix-iw8x-crossarch/drive_c/users/player/Documents/Call of Duty Modern Warfare/players", isDirectory: true)
        try fm.createDirectory(at: playersIW8x, withIntermediateDirectories: true)
        let iw8xCfgURL = playersIW8x.appendingPathComponent("config.cfg")
        let iw8xSiblingURL = playersIW8x.appendingPathComponent("config-780EFDA4-001798884867.cfg")
        let origIW8xCfg = """
        // generated by Infinity Ward\r
        seta r_sceneResolutionMultiplier "66"\r
        seta r_sceneResolutionMultiplierTarget "66"\r
        seta r_picmip "0"\r
        seta r_shadowTileResolution "Extra"\r
        seta r_postAA "None"\r
        seta r_texFilter "TEXTURE_FILTER_ANISO2X"\r
        seta com_targetWidescreenHorzFov "80"\r
        seta r_fullscreen "Fullscreen borderless window"\r
        """
        try Data(origIW8xCfg.utf8).write(to: iw8xCfgURL)
        try Data(origIW8xCfg.utf8).write(to: iw8xSiblingURL)
        precondition(IW8xGraphicsConfigStore.locateConfig(home: fakeHome)?.path == iw8xCfgURL.path)
        let iw8xLoaded = try IW8GraphicsConfigStore.readRegularText(at: iw8xCfgURL)
        let iw8xParsed = try IW8xGraphicsConfigStore.transform(iw8xLoaded).values
        precondition(iw8xParsed.graphics.renderResolution == 66
                     && iw8xParsed.graphics.shadowQuality == "Extra"
                     && iw8xParsed.fov == 80)
        let iw8xBdir = IW8xGraphicsConfigStore.backupDirectory(home: fakeHome)
        let iw8xTarget = IW8xGraphicsValues(graphics: .balanced, fov: 105)
        try IW8xGraphicsConfigStore.save(configURL: iw8xCfgURL, backupDir: iw8xBdir, expectedOriginal: iw8xLoaded, newValues: iw8xTarget, checkRunning: false)
        let iw8xAfterText = try IW8GraphicsConfigStore.readRegularText(at: iw8xCfgURL)
        let iw8xAfter = try IW8xGraphicsConfigStore.transform(iw8xAfterText).values
        precondition(iw8xAfter == iw8xTarget)
        precondition(iw8xAfterText.contains("seta r_sceneResolutionMultiplierTarget \"85\""))
        precondition(iw8xAfterText.contains("seta com_targetWidescreenHorzFov \"105\""))
        precondition(iw8xAfterText.contains("Fullscreen borderless window"))
        let siblingAfterText = try IW8GraphicsConfigStore.readRegularText(at: iw8xSiblingURL)
        let siblingAfter = try IW8xGraphicsConfigStore.transform(siblingAfterText).values
        precondition(siblingAfter == iw8xTarget)
        precondition(IW8GraphicsConfigStore.listBackups(in: iw8xBdir).count == 1)
        precondition(fm.fileExists(atPath: playersIW8x.appendingPathComponent(".sil-iw8-user-graphics").path))
        var iw8xStaleRejected = false
        do {
            try IW8xGraphicsConfigStore.save(configURL: iw8xCfgURL, backupDir: iw8xBdir, expectedOriginal: iw8xLoaded, newValues: .performance, checkRunning: false)
        } catch { iw8xStaleRejected = true }
        precondition(iw8xStaleRejected)
        precondition((try? IW8xGraphicsConfigStore.transform(origIW8xCfg + origIW8xCfg)) == nil)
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
        precondition(model.contains("func refreshMW2Enhanced(force: Bool = false)"))
        precondition(model.contains("refreshMW2Enhanced()"))
        precondition(model.contains("refreshMW2Enhanced(force: true)"))
        precondition(model.contains(#"iw4x(-sp|-launcher)?\.exe"#))
        precondition(model.contains(#"iw5-mod\.exe"#))

        let views = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/Views.swift"), encoding: .utf8)
        precondition(views.contains("struct MW19BanWarningSheet"))
        precondition(views.contains("MW19BanWarningSheet(gameTitle: MW19BanWarning.displayName(for: protected), action: .download)"))
        precondition(views.contains("state.downloadAllSteamGames(games: targets, allowProtected: protected)"))
        precondition(views.contains("MW19BanWarningSheet(gameTitle: MW19BanWarning.displayName(for: [title.id]), action: pending.warningAction)"))
        precondition(views.contains("MW19BanWarningSheet(gameTitle: MW19BanWarning.displayName(for: [req.title.id]))"))
        precondition(views.contains("private func downloadSteamTitle()"))
        precondition(views.contains("pendingMW19Action = .download"))
        precondition(views.contains("Button(\"Download\") { downloadSteamTitle() }"))
        precondition(views.contains("Button(\"Download the rest\") { downloadSteamTitle() }"))
        precondition(views.contains("Button(\"Try Download anyway\") { downloadSteamTitle() }"))
        precondition(views.contains("pendingDownloadAllProtectedIds = protected"))
        precondition(model.contains("\"--allow-protected\""))
        precondition(model.contains("\"--games\""))
        precondition(views.contains("if MW19BanWarning.requiresWarning(steamTitleId: title.id) {\n            pendingMW19Action = .download"))
        precondition(views.contains("else if MW19BanWarning.requiresWarning(steamTitleId: title.id) {\n            pendingMW19Action = .play(mode)"))
        precondition(model.contains("self.runScript(\"launch.sh\", [\"steam\", \"coldwar-play\"]"))
        precondition(model.contains("// Never bypass the Steam Cold War ban warning on Dock/shortcut launches."))
        precondition(model.contains("\"1985810\": .t9mod"))
        precondition(model.contains("(\"coldwar\", .t9mod)"))
        precondition(model.contains("func playT9Mod()"))
        precondition(model.contains("func t9ModUsesSteam("))
        precondition(model.contains("[\"t9mod\", \"steam-play\"]"))
        precondition(model.contains("[\"t9mod\", \"play\"]"))
        precondition(model.contains("mods.first { $0.id == chosenId && !$0.opensLinked }"))
        precondition(views.contains("if req.withT9 {"))
        precondition(views.contains("state.playT9Mod()"))
        precondition(ownViews.contains("case \"coldwar\": .t9mod"))
        precondition(ownViews.contains("applicableMods.filter(\\.opensLinked)"))
        precondition(ownViews.contains("state.openInLinkedGame(game, folder.path)"))
        precondition(ownViews.contains("MW19BanWarningSheet(gameTitle: MW19BanWarning.displayName(for: [\"coldwar\"]), action: .play)"))
        precondition(ownViews.contains("state.playT9Mod()"))
        precondition(!views.contains("BO6DownloadSheet"))
        precondition(!views.contains("state.playBO6Steam"))
        precondition(!views.contains("PlutoniumStartupNoticeBanner"))

        let plutView = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/PlutoniumLauncherView.swift"), encoding: .utf8)
        precondition(!plutView.contains("PlutoniumStartupNoticeBanner"))
        precondition(!plutView.contains("r5417"))

        let bo6Views = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/BO6T10Views.swift"), encoding: .utf8)
        precondition(!bo6Views.contains("struct BO6DownloadSheet"))
        precondition(bo6Views.contains("struct BO6T10ModTabView"))
        precondition(bo6Views.contains("state.chooseOwnFolder(for: own)"))
        precondition(bo6Views.contains("state.playBO6T10(source: \"own\")"))
        precondition(!bo6Views.contains("Zombies") && !bo6Views.contains("Campaign"))
        precondition(bo6Views.contains("Multiplayer"))
        precondition(bo6Views.contains("Nebula"))
        precondition(bo6Views.contains("UserClientRequirement.siliconiumDiscordURL"))
        for ver in ["1.0.1.19637111", "1.01.0.20175420", "1.02.0.20309444", "1.09.0.20921104",
                    "1.12.0.21239815", "1.13.0.21445694", "1.15.0.21884735", "1.16.0.22235401",
                    "1.22.0.24145749"] {
            precondition(bo6Views.contains(ver), "BO6T10Views missing supported build \(ver)")
        }

        let bo7Views = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/BO7KronosViews.swift"), encoding: .utf8)
        precondition(bo7Views.contains("struct BO7KronosShortcutView"))
        precondition(!bo7Views.contains("GPTK 4 ready"))
        precondition(!views.contains("GPTK 4 ready"))
        precondition(!views.contains("CrossArch ready"))
        precondition(views.contains("Not downloaded · Uses Kronos Launcher and downloads through Depot Downloader"))
        precondition(!views.contains("Not downloaded · Uses T10-Mod"))

        precondition(ownViews.contains("T10-Mod (Auto)"))
        precondition(!ownViews.contains("T9 Mod"))
        precondition(ownViews.contains("state.runningBO6"))
        precondition(ownViews.contains("state.t10ModPath(for: folder)"))
        precondition(bo6Views.contains("state.t10ModPath(for: ownFolder)"))
        precondition(model.contains("bo6StatusNeedsRefresh"))
        precondition(model.contains("func t10ModPath(for gameFolder: URL?)"))
        precondition(model.contains("pendingMW19SteamLaunch"))
        precondition(model.contains("func openStorageCleanup(gameID: String? = nil)"))
        precondition(model.contains(#"cod24-cod\.exe|mp24-cod\.exe"#))
        precondition(!model.contains("if bo6Status.ownBuildKind == .full { return true }"))

        let watcher = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/GameWindowWatcher.swift"), encoding: .utf8)
        precondition(watcher.contains("\"cod24-cod.exe\"") && watcher.contains("\"mp24-cod.exe\""))
        precondition(watcher.contains("\"game_dx12_ship_replay.exe\"") && watcher.contains("\"iw8x.exe\""))
        precondition(watcher.contains("cache/iw8x-crossarch/wv2-ready") && watcher.contains("iw8xVisibleWindowState"))
        precondition(model.contains("func parseIW8xStatusOutput(") && model.contains("installed_game_path") && model.contains("shaders_warm"))
        precondition(model.contains("Opening IW8x launcher…") && model.contains("Starting IW8x interface…") && model.contains("Finishing IW8x startup…"))
        precondition(views.contains("$state.pendingMW19SteamLaunch"))
        precondition(views.contains("$state.missingClientPrompt"))
        precondition(views.contains("MissingClientSheet(prompt: prompt)"))
        precondition(model.contains("Paths.home.appendingPathComponent(\"iw8mod/iw8-mod.exe\")"))
        precondition(model.contains("Paths.home.appendingPathComponent(\"kronos/KronosLauncher.exe\")"))
        precondition(model.contains("func kronosLauncherPath(for gameFolder: URL?)"))
        precondition(model.contains("func promptInstallIW8xMSI()"))
        precondition(model.contains("folderProblems[.iw8mod] = installation.manifestProblem"))
        precondition(!model.contains("payload/iw8mod/version.dll"))
        precondition(!model.contains("payload/iw8mod/iw8-mod.exe"))
        precondition(!model.contains("Paths.kit.appendingPathComponent(\"payload/bo6/t10-mod.exe\")"))
        precondition(!model.contains("payload/bo7/KronosLauncher.exe"))
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("kit/payload/bo7/KronosLauncher.exe").path))
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("kit/payload/iw8mod/version.dll").path))
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("kit/payload/iw8mod/iw8-mod.exe").path))
        precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent("kit/payload/bo6/t10-mod.exe").path))
        let iw8Views = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/IW8ModViews.swift"), encoding: .utf8)
        let iw8xViews = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/IW8xViews.swift"), encoding: .utf8)
        precondition(views.contains("else if game == .iw8mod { IW8ModTabView() }"))
        precondition(views.contains("else if game == .iw8x { IW8xTabView() }"))
        precondition(iw8Views.contains("struct IW8ModTabView"))
        precondition(iw8xViews.contains("struct IW8xTabView"))
        precondition(iw8xViews.contains("Select & Install IW8x.msi…"))
        precondition(iw8xViews.contains("state.promptInstallIW8xMSI()"))
        precondition(iw8xViews.contains("Show Game Folder"))
        precondition(iw8xViews.contains("Shaders cached · Ready for fast launch"))
        precondition(iw8xViews.contains("First game launch compiles Metal shaders"))
        precondition(iw8xViews.contains("IW8GraphicsConfigSheet(isIW8x: true)"))
        precondition(iw8xViews.contains("external drives"))
        precondition(!views.contains("installs `version.dll`"))
        precondition(!iw8Views.contains("installs `version.dll`"))
        precondition(views.contains("Download KronosLauncher.exe"))
        precondition(iw8Views.contains("iw8-mod.exe not detected yet"))
        precondition(iw8Views.contains("iw8-mod.exe ready"))
        precondition(iw8Views.contains("UserClientRequirement.siliconiumDiscordURL"))
        precondition(iw8Views.contains("state.openDiscord()"))
        precondition(iw8Views.contains("state.promptImportUserClient(for: .iw8Mod"))
        precondition(iw8Views.contains("IW8GraphicsConfigSheet()"))
        for expected in ["1.38", "MP + Warzone", "1.44", "1.64 / 1.67", "Warzone"] {
            precondition(iw8Views.contains(expected), "IW8ModViews missing supported build string: \(expected)")
        }
        precondition(bo6Views.contains("Download t10-mod.exe"))
        precondition(bo7Views.contains("Download KronosLauncher.exe"))
        precondition(bo7Views.contains("Open Game Folder"))
        precondition(ownViews.contains("download t10-mod.exe"))
        let missingSheet = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/MissingClientSheet.swift"), encoding: .utf8)
        precondition(missingSheet.contains("Open Game Folder"))
        precondition(missingSheet.contains("UserClientRequirement.siliconiumDiscordURL"))
        precondition(missingSheet.contains("state.openDiscord()"))
        precondition(missingSheet.contains("state.promptImportUserClient("))
        precondition(views.contains("StorageCleanupSheet("))
        precondition(views.contains("StorageCleanupFooterButton"))
        precondition(views.contains("StorageCleanupService.runStartupAutoMaintenanceIfEnabled(state: state)"))

        let shortcuts = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/LaunchShortcuts.swift"), encoding: .utf8)
        let crashMonitor = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/CrashMonitor.swift"), encoding: .utf8)
        precondition(model.contains("func resolveOwnFolder("))
        precondition(model.contains("vanguardWrapperFolderNames"))
        precondition(model.contains("lowName == \"call of duty\""))
        precondition(model.contains("func ownAvailableModes("))
        precondition(model.contains("action = \"mwiii-\\(modeTag)\""))
        precondition(model.contains("action = \"mwii-sp\""))
        precondition(model.contains("mwiiWrapperFolderNames"))
        precondition(model.contains("COD3Files.bundledNativeEngine(kitRoot: Paths.kit)"))
        precondition(model.contains("COD3Files.nativeResolutionScales"))
        precondition(model.contains("\"SiliconiumCOD3\""))
        precondition(model.contains("resolvedProcessExecutableURL(pid:"))
        precondition(model.contains("allowBundledEngine: settings[\"COD3_SAINT_LO\"] != \"1\""))
        precondition(model.contains("snapshot.cod3Disc?.isPAL != true"))
        precondition(ownViews.contains("case .bundledReady, .ready:"))
        precondition(ownViews.contains("COD3Files.formatNativeScale(scale)"))
        precondition(ownViews.contains("4K · 6× with filtering"))
        precondition(!ownViews.contains("in the window title and log"))
        precondition(ownViews.contains("Pause, save states & controls"))
        precondition(ownViews.contains("Toggle mouse capture"))
        precondition(ownViews.contains("binding(\"F5\", \"Quick save\", \"F9\", \"Quick load\")"))
        precondition(ownViews.contains("Defaults to Modern FPS (LT Aim, RT Fire, LB Smoke/Flash, RB Frag)"))
        precondition(watcher.contains("if isCOD3 || isBO7Kronos"))
        precondition(crashMonitor.contains("\"SiliconiumCOD3\""))
        precondition(!shortcuts.contains("isBO6Depot"))
        precondition(shortcuts.contains("state.iwDX12RuntimeReady(for: $0.id)"))
        precondition(shortcuts.contains("if game == \"mwiii\""))

        let settingsViews = try String(contentsOf: root.appendingPathComponent("app/Sources/Siliconium/SettingsViews.swift"), encoding: .utf8)
        precondition(settingsViews.contains("StorageCleanupSettingsSection("))
        // MW2 Enhanced DirectX 12 & MetalFX UI, Settings toggle, GPTK 4 link, and amber notice assertions.
        precondition(model.contains("var mw2EnhancedDX12Kit = false"))
        precondition(model.contains("var mw2EnhancedMetalFXKit = false"))
        precondition(model.contains("@Published var showMW2GPTK4Sheet = false"))
        precondition(settingsViews.contains("MW2 Enhanced (DirectX 12 & Upscaling)"))
        precondition(settingsViews.contains("STEAM_MW2_DX12"))
        precondition(settingsViews.contains("MW2E_D3DM_MTL4"))
        precondition(settingsViews.contains("BO7GPTK4Card(compact: true, gameLabel: \"MW2 Enhanced\", requiresCrossArch: false)"))
        precondition(views.contains("showMW2GPTK4Sheet"))
        precondition(views.contains("To use Upscaling (MetalFX / DLSS) and DirectX 12 in MW2 Enhanced"))
        precondition(views.contains("Open MW2 Settings…"))
        precondition(views.contains("Import GPTK 4…"))
        precondition(bo7Views.contains("var requiresCrossArch: Bool = true"))
        precondition(bo7Views.contains("D3DMetal 4 and Apple MetalFX upscaling are available"))
        // Ghosts (IW6X) and Advanced Warfare (S1X Client) UI/Model wiring assertions.
        precondition(views.contains("case .iw6x: return \"IW6X · \\(label)\""))
        precondition(views.contains("case .s1x: return \"S1X Client · \\(label)\""))
        precondition(views.contains("game == .iw6x || game == .s1x"))
        precondition(views.contains("if game.usesCBLauncher {"))
        precondition(views.contains("if game.usesCBLauncher && state.engineInstalled {"))
        precondition(!views.contains("folderIsSteamLibrary(.iw6x)") && !views.contains("folderIsSteamLibrary(.s1x)"))
        precondition(model.contains("IW6X cannot use a Steam Library folder"))
        precondition(model.contains("S1X Client cannot use a Steam Library folder"))
        precondition(!model.contains("\"209170\": .iw6x") && !model.contains("\"209660\": .s1x"))
        precondition(model.contains("if game == .iw6x || game == .s1x { return false }"))
        precondition(model.contains("iw6x\\.exe") && model.contains("s1x\\.exe"))
        precondition(watcher.contains("case .iw6x: .init(executable: \"iw6x.exe\", acceptsFullscreenWindows: true)"))
        precondition(watcher.contains("case .s1x: .init(executable: \"s1x.exe\", acceptsFullscreenWindows: true)"))
        precondition(shortcuts.contains("case \"iw6x\":") && shortcuts.contains("case \"s1x\", \"s1xclients\":"))
        precondition(ownViews.contains("case \"ghosts\": .iw6x") && ownViews.contains("case \"aw\": .s1x"))
        if let iwRange = settingsViews.range(of: "private struct IWDX12RuntimeControls:"),
           let nextRange = settingsViews.range(of: "private struct IW8RuntimeControls:") {
            let block = String(settingsViews[iwRange.lowerBound..<nextRange.lowerBound])
            precondition(block.contains("coldWarCrossArchKit") && !block.contains("iw8CrossArchKit"))
            precondition(!block.contains("isVanguard"))
        } else {
            preconditionFailure("Expected IWDX12RuntimeControls in SettingsViews.swift")
        }
    }

    static func checkUserClientRequirements() throws {
        precondition(UserClientRequirement.siliconiumDiscordURLString == "https://discord.gg/4hpEXFqvNR")
        precondition(UserClientRequirement.siliconiumDiscordURL.absoluteString == "https://discord.gg/4hpEXFqvNR")
        precondition(UserClientRequirement.t10Mod.filename == "t10-mod.exe")
        precondition(UserClientRequirement.t10Mod.sharedRelativePath == "t10mod/t10-mod.exe")
        precondition(UserClientRequirement.t10Mod.instructionsText.contains("Nebula Discord server"))
        precondition(UserClientRequirement.iw8Mod.filename == "iw8-mod.exe")
        precondition(UserClientRequirement.iw8Mod.fileExtension == "exe")
        precondition(UserClientRequirement.iw8Mod.gameTitle == "Modern Warfare (2019)")
        precondition(UserClientRequirement.iw8Mod.sharedRelativePath == "iw8mod/iw8-mod.exe")
        precondition(UserClientRequirement.iw8Mod.instructionsText.contains("Nebula Discord server"))
        precondition(UserClientRequirement.iw8x.filename == "IW8x.msi")
        precondition(UserClientRequirement.iw8x.fileExtension == "msi")
        precondition(UserClientRequirement.iw8x.isMSI)
        precondition(UserClientRequirement.iw8x.gameTitle == "Modern Warfare (2019)")
        precondition(UserClientRequirement.iw8x.clientTitle == "IW8x")
        precondition(UserClientRequirement.iw8x.instructionsText.contains("IW8x Discord server"))
        precondition(UserClientRequirement.kronos.filename == "KronosLauncher.exe")
        precondition(UserClientRequirement.kronos.sharedRelativePath == "kronos/KronosLauncher.exe")
        precondition(UserClientRequirement.kronos.instructionsText.contains("Kronos Discord server"))
        for req in UserClientRequirement.allCases {
            precondition(req.discordInfoText.contains("Siliconium Discord"))
            precondition(req.sharedFolderNote.contains(req.sharedRelativePath))
        }

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // Missing file -> no local conflict, not valid.
        precondition(UserClientRequirement.t10Mod.localEntryConflict(in: dir) == nil)
        precondition(UserClientRequirement.kronos.localEntryConflict(in: dir) == nil)

        // Empty file -> conflict detected & invalid.
        let t10 = dir.appendingPathComponent("T10-MOD.EXE")
        try Data().write(to: t10)
        precondition(!UserClientRequirement.isValidRegularFile(t10, requirePE: false))
        precondition(UserClientRequirement.t10Mod.localEntryConflict(in: dir)?.contains("empty") == true)

        // Non-PE text file -> rejected when requirePE=true (t10-mod.exe).
        try Data("not a pe".utf8).write(to: t10)
        precondition(UserClientRequirement.isValidRegularFile(t10, requirePE: false))
        precondition(!UserClientRequirement.isValidRegularFile(t10, requirePE: true))
        precondition(UserClientRequirement.t10Mod.localEntryConflict(in: dir)?.contains("valid Windows executable") == true)

        // Truncated/corrupted MZ + zeroes (no PE signature) -> rejected!
        var fakePE = Data(repeating: 0, count: 128)
        fakePE[0] = 0x4D; fakePE[1] = 0x5A
        try fakePE.write(to: t10)
        precondition(!UserClientRequirement.isValidRegularFile(t10, requirePE: true, expectedDLL: false))
        precondition(UserClientRequirement.t10Mod.localEntryConflict(in: dir)?.contains("valid Windows executable") == true)

        // Valid PE EXE header -> accepted for EXE, rejected when DLL is expected.
        var peExe = Data(repeating: 0, count: 128)
        peExe[0] = 0x4D; peExe[1] = 0x5A // MZ
        peExe[0x3C] = 0x40               // e_lfanew = 0x40
        peExe[0x40] = 0x50; peExe[0x41] = 0x45 // PE\0\0
        peExe[0x56] = 0x02; peExe[0x57] = 0x00 // IMAGE_FILE_EXECUTABLE_IMAGE
        try peExe.write(to: t10)
        precondition(UserClientRequirement.isValidRegularFile(t10, requirePE: true, expectedDLL: false))
        precondition(!UserClientRequirement.isValidRegularFile(t10, requirePE: true, expectedDLL: true))
        precondition(UserClientRequirement.t10Mod.localEntryConflict(in: dir) == nil)

        // Valid PE EXE header -> accepted for iw8-mod.exe, rejected when DLL is expected.
        let iw8Exe = dir.appendingPathComponent("iw8-mod.exe")
        try peExe.write(to: iw8Exe)
        precondition(UserClientRequirement.iw8Mod.localEntryConflict(in: dir) == nil)
        var peDll = peExe
        peDll[0x57] = 0x20 // IMAGE_FILE_DLL
        let verDll = dir.appendingPathComponent("version.dll")
        try peDll.write(to: verDll)
        precondition(UserClientRequirement.isValidRegularFile(verDll, requirePE: true, expectedDLL: true))
        precondition(!UserClientRequirement.isValidRegularFile(verDll, requirePE: true, expectedDLL: false))

        // Valid OLE/CFB MSI header -> accepted for IW8x.msi; PE EXE, empty, and symlinks rejected.
        let msiURL = dir.appendingPathComponent("IW8x.msi")
        let validMSI = Data([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00, 0x00])
        try validMSI.write(to: msiURL)
        precondition(UserClientRequirement.isValidMSIInstaller(msiURL))
        precondition(!UserClientRequirement.isValidMSIInstaller(iw8Exe))
        let linkedMSI = dir.appendingPathComponent("linked.msi")
        try fm.createSymbolicLink(at: linkedMSI, withDestinationURL: msiURL)
        precondition(!UserClientRequirement.isValidMSIInstaller(linkedMSI))

        // Symlinked KronosLauncher.exe -> rejected as conflict.
        let external = dir.appendingPathComponent("external.exe")
        try peExe.write(to: external)
        let kronos = dir.appendingPathComponent("KronosLauncher.exe")
        try fm.createSymbolicLink(at: kronos, withDestinationURL: external)
        precondition(!UserClientRequirement.isValidRegularFile(kronos, requirePE: false))
        precondition(UserClientRequirement.kronos.localEntryConflict(in: dir)?.contains("symbolic link") == true)
        try fm.removeItem(at: kronos)
        try peExe.write(to: kronos)
        precondition(UserClientRequirement.isValidRegularFile(kronos, requirePE: true, expectedDLL: false))
        precondition(UserClientRequirement.kronos.localEntryConflict(in: dir) == nil)
    }

    static func main() throws {
        checkLibraryNavigation()
        try checkVerdansk()
        checkIW8Runtimes()
        try checkIW8v138AndGraphicsConfig()
        try checkUserClientRequirements()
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
        for id in ["mw2", "mw3"] {
            let pfx = "STEAM_\(id.uppercased())_"
            let steamPatches = SteamTitlePatch.forTitle(id, isOffline: false)
            let ownPatches = SteamTitlePatch.forTitle(id, isOffline: true)
            precondition(steamPatches.contains(where: { $0.key == "\(pfx)D3D9_MTLD3D" && $0.fallbackKey == "D3D9_MTLD3D" && $0.defaultOn }))
            precondition(!steamPatches.contains(where: { $0.key == "\(pfx)X87" }))
            precondition(ownPatches.contains(where: { $0.key == "\(pfx)D3D9_MTLD3D" && $0.fallbackKey == "D3D9_MTLD3D" && $0.defaultOn }))
            precondition(ownPatches.contains(where: { $0.key == "\(pfx)X87" }))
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
            precondition(title.mode.id == (["mw19", "coldwar", "vanguard", "bo6"].contains(title.id) ? "play" : "sp"))
            precondition(title.mode.title == (["mw19", "coldwar", "vanguard", "bo6"].contains(title.id) ? "Play" : "Campaign"))
            precondition(title.additionalModes.map(\.id) == (["cod1", "mwiii"].contains(title.id) ? ["mp"] : []))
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
