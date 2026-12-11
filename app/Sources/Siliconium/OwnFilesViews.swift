import AppKit
import SwiftUI

/// The "Your Own Game Files" section under Offline: play the campaigns of
/// Call of Duty, United Offensive, Call of Duty 2, Call of Duty 4, World at
/// War, Modern Warfare 2, Modern Warfare 3, Black Ops II, Ghosts, Advanced
/// Warfare, Modern Warfare Remastered, WWII, Modern Warfare (2019) and Modern
/// Warfare 2 Remastered from your own Windows game folders (disc / retail /
/// offline copies) without Steam, with Siliconium's patches and community fixes.
struct OwnFilesView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !state.engineInstalled {
                VStack(alignment: .leading, spacing: 14) {
                    Check(done: state.rosettaInstalled, title: "Rosetta 2",
                          detail: "Run in Terminal: softwareupdate --install-rosetta --agree-to-license")
                    Check(done: state.engineInstalled, title: "Siliconium engine",
                          detail: "Downloads our engine, built from open source, and adds our patches. About 330 MB.") {
                        Button("Install") { state.installEngine() }.disabled(state.progress != nil)
                    }
                }
                .padding(18)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            } else {
                HStack(spacing: 12) {
                    Button { state.settingsGame = .ownFiles } label: {
                        Label("Settings", systemImage: "slider.horizontal.3")
                    }
                    .help("Frame-rate cap and patches for offline campaigns")
                    if state.running == .ownFiles {
                        Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                            .buttonStyle(.bordered).tint(.white)
                    }
                    Text("Choose each game's Windows folder (disc or offline copy). Plays without Steam, with Siliconium's patches and fixes.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                }
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(OwnGameTitle.catalog) { title in
                        OwnGameRow(title: title)
                    }
                }
                .padding(.bottom, 32)   // the last row can scroll clear of the edge
            }
        }
        .onAppear { state.refreshBO7Status() }
        .sheet(isPresented: $state.showBO7GPTK4Sheet) {
            BO7GPTK4SetupSheet().environmentObject(state)
        }
    }
}

struct OwnGameRow: View {
    @EnvironmentObject var state: AppState
    let title: OwnGameTitle
    @State private var showModInfo = false

    private var folder: URL? { state.ownFolder(for: title) }
    private var isMW19: Bool { title.id == "mw19" }
    private var mw19MissingGPTK4: Bool { isMW19 && !state.bo7Status.gptk4Installed }
    private var isReady: Bool { state.engineInstalled && folder != nil && !mw19MissingGPTK4 }
    private var hasCoD1MP: Bool { title.id == "cod1" && folder.map { state.ownHasExecutable("CoDMP.exe", in: $0) } == true }
    private var applicableMods: [SteamTitle.Mod] {
        let mods = state.ownApplicableMods(title)
        if title.id == "cod1" && !hasCoD1MP {
            return mods.filter { $0.id != "cod1plus" && $0.id != "cod1plus_iwpad" }
        }
        return mods
    }
    private var linkedClient: Game? {
        switch title.id {
        case "waw": .waw
        case "mw2": .iw4
        case "cod4": .cod4x
        case "bo2": .bo2
        case "mw3": .iw5
        case "mwr": .horizonmw
        default: nil
        }
    }

    private var steamTileProxy: SteamTitle {
        SteamTitle(id: title.id, title: title.title, year: title.year,
                   badge: title.badge, colors: title.colors, mods: applicableMods)
    }

    var body: some View {
        SteamRowLayout(spacing: 14) {
            SteamTile(title: steamTileProxy, size: 44)
            details
            HStack(spacing: 14) { actions }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title.title).font(.system(size: 14, weight: .semibold))
                Text(title.year).font(.system(size: 11).monospacedDigit()).opacity(0.5)
            }
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 6, height: 6)
                Text(statusText).font(.system(size: 11)).opacity(0.65)
                if let folder {
                    Text("· \(folder.lastPathComponent)")
                        .font(.system(size: 10)).opacity(0.45)
                        .lineLimit(1).truncationMode(.middle)
                        .help(folder.path)
                }
            }
            if folder != nil, let avoid = title.avoid {
                Label(avoid, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let folder,
               let modId = state.ownMod(title)?.id,
               (modId == "iwpad" || modId == "mw2enhanced_iwpad" || modId == "cod1plus_iwpad"),
               let iwPadWarn = AppState.iwPadIncompatibilityMessage(for: title.id, in: folder) {
                Label(iwPadWarn, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if folder != nil, let known = title.known {
                Label(known, systemImage: "info.circle")
                    .font(.system(size: 10))
                    .opacity(0.6)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if folder != nil && isMW19 {
                Label("Note: Some pre-rendered cutscenes may occasionally appear pixelated.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.yellow.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var actions: some View {
        if let folder {
            if !applicableMods.isEmpty { modPicker }
            let cod1PlusSelected = hasCoD1MP && state.ownMod(title)?.id == "cod1plus"
            if mw19MissingGPTK4 {
                Button { state.showBO7GPTK4Sheet = true } label: {
                    Label("Import GPTK 4…", systemImage: "shippingbox.and.arrow.backward.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(state.running != nil || state.progress != nil)
                .help("Import Apple Game Porting Toolkit 4 (D3DMetal 4) from your Apple Developer .dmg to run Call of Duty: Modern Warfare")
            } else if cod1PlusSelected {
                Button { state.playOwn(title) } label: { Label(title.mode.title, systemImage: title.mode.symbol) }
                    .buttonStyle(.bordered)
                    .disabled(true)
                    .help("COD1Plus (1.6X) is Multiplayer-only. Choose None in the fix menu to play Campaign.")
            } else {
                Button { state.playOwn(title) } label: { Label(title.mode.title, systemImage: title.mode.symbol) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isReady || state.running != nil || state.progress != nil)
            }
            if hasCoD1MP {
                if cod1PlusSelected {
                    Button {
                        state.playOwn(title, mode: SteamTitle.Mode(id: "mp", title: "Multiplayer", exe: "CoDMP.exe"))
                    } label: {
                        Label("Multiplayer", systemImage: "person.3.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isReady || state.running != nil || state.progress != nil)
                } else {
                    Button {
                        state.playOwn(title, mode: SteamTitle.Mode(id: "mp", title: "Multiplayer", exe: "CoDMP.exe"))
                    } label: {
                        Label("Multiplayer", systemImage: "person.3.fill")
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                    .disabled(!isReady || state.running != nil || state.progress != nil)
                }
            }
            if title.id == "mwr" {
                Button { state.openHorizonMW(fromOwnFolder: folder.path) } label: {
                    Label("Multiplayer (HMW)", systemImage: "person.3.fill")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open Horizon MW for Modern Warfare Remastered Multiplayer")
            }
            Button {
                state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: true, folderPath: folder.path)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .help("\(title.title) settings (frame-rate cap and patches)")
            Menu {
                Button("Settings…") {
                    state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: true, folderPath: folder.path)
                }
                if isReady {
                    let activeMod = state.ownMod(title)
                    Divider()
                    if hasCoD1MP {
                        let spFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: "sp", titleId: title.id) ? $0 : nil }
                        let mpFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: "mp", titleId: title.id) ? $0 : nil }
                        let spTarget = LaunchTarget(source: .own, gameId: title.id, modeId: "sp", fixOverride: spFix?.id)
                        let mpTarget = LaunchTarget(source: .own, gameId: title.id, modeId: "mp", fixOverride: mpFix?.id)
                        Menu("Create App Shortcut…") {
                            Button(spFix.map { "Campaign (\($0.title))" } ?? "Campaign") {
                                ShortcutCreator.promptCreateApp(for: spTarget, state: state)
                            }
                            Button(mpFix.map { "Multiplayer (\($0.title))" } ?? "Multiplayer") {
                                ShortcutCreator.promptCreateApp(for: mpTarget, state: state)
                            }
                        }
                        Menu("Copy Launch Link") {
                            Button(spFix.map { "Campaign (\($0.title))" } ?? "Campaign") {
                                ShortcutCreator.copyLink(for: spTarget, state: state)
                            }
                            Button(mpFix.map { "Multiplayer (\($0.title))" } ?? "Multiplayer") {
                                ShortcutCreator.copyLink(for: mpTarget, state: state)
                            }
                        }
                    } else {
                        let spFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: title.mode.id, titleId: title.id) ? $0.id : nil }
                        let target = LaunchTarget(source: .own, gameId: title.id, modeId: title.mode.id, fixOverride: spFix)
                        Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                        Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                    }
                    Divider()
                }
                Button("Change folder…") { state.chooseOwnFolder(for: title) }
                    .disabled(state.running != nil || state.progress != nil)
                Button("Show the game's folder") { NSWorkspace.shared.open(folder) }
                if let linked = linkedClient, state.gameFolderProblem(linked, folder) == nil {
                    Button("Use this folder in \(linked.client)") { state.useSteamFolder(linked, folder.path) }
                }
                Divider()
                Button("Forget folder", role: .destructive) { state.forgetOwnFolder(for: title) }
                    .disabled(state.running != nil || state.progress != nil)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        } else {
            Button { state.chooseOwnFolder(for: title) } label: {
                Label("Choose Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running != nil || state.progress != nil)
            .help("Choose your \(title.title) Windows game folder")
            if title.id == "mwr" {
                Button { state.openHorizonMW(fromOwnFolder: nil) } label: {
                    Label("Multiplayer (HMW)", systemImage: "person.3.fill")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open Horizon MW for Modern Warfare Remastered Multiplayer")
            }
        }
    }

    @ViewBuilder private var modPicker: some View {
        let chosen = state.ownMod(title)
        HStack(spacing: 4) {
            Menu {
                Button { state.setOwnMod(title, nil) } label: {
                    if chosen == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
                }
                ForEach(applicableMods) { mod in
                    Button { state.setOwnMod(title, mod) } label: {
                        if chosen?.id == mod.id { Label("\(mod.title) (\(mod.parts))", systemImage: "checkmark") }
                        else { Text("\(mod.title) (\(mod.parts))") }
                    }
                }
            } label: {
                Label(chosen?.title ?? "No fix", systemImage: "wrench.and.screwdriver")
            }
            .fixedSize()
            .disabled(state.running != nil || state.progress != nil)
            .help("A community fix used when this campaign starts. None: the game exactly as Siliconium plays it.")
            Button { showModInfo.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .help("What each fix does")
                .popover(isPresented: $showModInfo, arrowEdge: .bottom) { SteamModInfo(title: steamTileProxy) }
        }
    }

    private var statusText: String {
        if folder != nil {
            if !state.engineInstalled { return "Engine required" }
            if mw19MissingGPTK4 { return "GPTK 4 required" }
            return "Ready"
        }
        return "Folder not set"
    }

    private var dotColor: Color {
        if isReady { return Color(red: 0.30, green: 0.82, blue: 0.48) }
        if folder != nil { return Color.orange }
        return .white.opacity(0.35)
    }
}
