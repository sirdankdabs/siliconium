import AppKit
import SwiftUI

/// Unified Plutonium Launcher section: shared setup/sign-in at the top, followed
/// by all four Plutonium games (World at War, Black Ops, Black Ops II, Modern
/// Warfare 3) in the same card-list design as Steam Library, Battle.net and
/// Your Own Game Files.
struct PlutoniumLauncherView: View {
    @EnvironmentObject var state: AppState
    @State private var confirmRemoveAll = false
    @State private var showFavoritesPopover = false

    private var plutoniumReady: Bool {
        state.engineInstalled && state.prefixReady && state.plutoniumSignedIn
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !plutoniumReady {
                VStack(alignment: .leading, spacing: 14) {
                    Check(done: state.rosettaInstalled, title: "Rosetta 2",
                          detail: "Run in Terminal: softwareupdate --install-rosetta --agree-to-license")
                    Check(done: state.engineInstalled, title: "Siliconium engine",
                          detail: "Install the engine and patches for these games (about 330 MB).") {
                        Button("Install") { state.installEngine() }.disabled(state.progress != nil)
                            .accessibilityLabel("Install Siliconium engine")
                    }
                    Check(done: state.plutoniumSignedIn && state.prefixReady,
                          title: state.plutoniumInstalled ? "Plutonium sign-in" : "Plutonium setup",
                          detail: state.plutoniumSignedIn
                              ? "Signed in. Every Plutonium game uses this session."
                              : (state.plutoniumInstalled
                                  ? "Sign in once for all four games. Plutonium closes automatically after sign-in."
                                  : "Install Plutonium, then sign in once for all four games. The sign-in window closes automatically.")) {
                        HStack {
                            if !state.prefixReady {
                                Button("Import Prefix…") { state.choosePrefixToImport() }
                                    .help("Use an existing Wine prefix with Plutonium.")
                                    .disabled(!state.engineInstalled || state.progress != nil || state.running != nil)
                            }
                            Button(state.plutoniumInstalled ? "Sign in" : "Install") { state.setupPlutonium() }
                                .accessibilityLabel(state.plutoniumInstalled ? "Sign in to Plutonium" : "Install Plutonium")
                                .disabled(!state.engineInstalled || state.progress != nil || state.running != nil)
                        }
                        .fixedSize()
                    }
                }
                .padding(18)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            } else {
                HStack(spacing: 12) {
                    Button { state.openPlutonium() } label: {
                        Label("Open Plutonium", systemImage: "person.crop.circle")
                    }
                    .disabled(state.progress != nil || state.running != nil || state.plutoniumFastDL != nil)
                    .help("Open Plutonium to manage your account sign-in.")
                    Button { state.updatePlutonium() } label: {
                        Label("Check for Updates", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(state.progress != nil || state.running != nil || state.plutoniumFastDL != nil)
                    .help("Check Plutonium's official updater and install the latest revision.")
                    let favCount = state.livePlayers.favoriteCount(for: .plutonium)
                    Button { showFavoritesPopover.toggle() } label: {
                        HStack(spacing: 5) {
                            Image(systemName: favCount > 0 ? "star.fill" : "star")
                                .foregroundStyle(favCount > 0 ? Color(red: 0.96, green: 0.77, blue: 0.26) : .white.opacity(0.85))
                            Text(favCount > 0 ? "Favorites (\(favCount))" : "Favorites & IP")
                        }
                    }
                    .help("View your favorite Plutonium servers or connect directly by IP:Port with Native FastDL.")
                    .popover(isPresented: $showFavoritesPopover, arrowEdge: .bottom) {
                        PlutoniumFavoritesPopover(monitor: state.livePlayers)
                            .environmentObject(state)
                    }
                    if state.plutoniumFastDL != nil {
                        Button { state.showPlutoniumFastDLSheet = true } label: {
                            Label("FastDL Progress", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if state.running?.usesPlutonium == true {
                        Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                            .buttonStyle(.bordered).tint(.white)
                    }
                    Spacer()
                    Button { confirmRemoveAll = true } label: {
                        Label("Remove shared setup…", systemImage: "trash").font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .help("Remove the shared engine and Plutonium setup for all games.")
                    .disabled(state.progress != nil || state.running != nil || state.plutoniumFastDL != nil)
                }
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Game.plutoniumGames) { game in
                        PlutoniumGameRow(game: game, plutoniumReady: plutoniumReady)
                    }
                }
                .padding(.bottom, 32)
            }
        }
        .sheet(isPresented: $state.showMW3DownloadSheet) {
            MW3DownloadSheet()
                .environmentObject(state)
        }
        .sheet(item: $state.plutoniumModsGame) { game in
            PlutoniumModsView(game: game)
                .environmentObject(state)
        }
        .confirmationDialog("Remove Plutonium setup?", isPresented: $confirmRemoveAll) {
            Button("Remove everything (engine and Plutonium)", role: .destructive) { state.removeSetup("all") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Moves the Siliconium engine and the shared Wine prefix (Plutonium, its login and game settings) to the Trash. Your game folders are not touched.")
        }
    }
}

struct PlutoniumGameRow: View {
    @EnvironmentObject var state: AppState
    let game: Game
    let plutoniumReady: Bool
    @State private var confirmRemove = false

    private var folder: URL? { state.folder(for: game) }
    private var problem: String? { state.folderProblem(for: game) }
    private var folderUsable: Bool { folder != nil && problem == nil }
    private var isPlaying: Bool { state.running == game }
    private var isDownloadingMW3: Bool { game == .iw5 && (state.mw3Download != nil || state.mw3DownloadCancelling) }
    private var canPlay: Bool { plutoniumReady && folderUsable && state.running == nil && state.progress == nil && state.plutoniumFastDL == nil && !isDownloadingMW3 }

    var body: some View {
        SteamRowLayout(spacing: 14) {
            ElementTile(game: game, size: 44).accessibilityHidden(true)
            details
            WrappingRow(spacing: 10) { actions }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Remove the \(game.title) setup?", isPresented: $confirmRemove) {
            Button("Forget \(game.title) folder", role: .destructive) { state.removeSetup(game.rawValue) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(game == .bo1
                 ? "Forgets the Black Ops folder and moves its shader caches to the Trash. Your game files are not touched."
                 : "Forgets the \(game.title) game folder in Siliconium. Your game files are not touched.")
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(game.title).font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(game.year).font(.system(size: 11).monospacedDigit()).opacity(0.6)
                    .fixedSize()
            }
            HStack(spacing: 5) {
                if isDownloadingMW3 {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .frame(width: 10, height: 10)
                } else {
                    Circle().fill(dotColor).frame(width: 6, height: 6).accessibilityHidden(true)
                }
                Text(statusText).font(.system(size: 11)).opacity(isDownloadingMW3 ? 0.9 : 0.75).fixedSize()
                if !isDownloadingMW3, let folder {
                    Text("· \(folder.lastPathComponent)")
                        .font(.system(size: 11)).opacity(0.65)
                        .lineLimit(1).truncationMode(.middle)
                        .help(folder.path)
                }
            }
            LiveGameRowPill(game: game, monitor: state.livePlayers)
                .padding(.top, 2)
            if game == .iw5, let dl = state.mw3Download {
                let pct = dl.displayOverallPercent
                VStack(alignment: .leading, spacing: 3) {
                    if dl.stage == "downloading" && pct > 0 {
                        ProgressView(value: pct, total: 100)
                            .progressViewStyle(.linear)
                            .tint(Color(red: 0.35, green: 0.75, blue: 1))
                            .frame(maxWidth: 320)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .tint(Color(red: 0.35, green: 0.75, blue: 1))
                            .frame(maxWidth: 320)
                    }
                    HStack(spacing: 8) {
                        Text(inlineMW3ProgressCaption(dl))
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let stats = dl.liveStatsText {
                            Text(stats)
                                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
                .padding(.top, 2)
                .contentShape(Rectangle())
                .onTapGesture { state.showMW3DownloadSheet = true }
            } else if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if folderUsable, let avoid = game.avoid {
                Label(avoid, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if game == .iw5 && !folderUsable {
                Text("MW3 Dedicated Server from Steam (~15 GB)")
                    .font(.system(size: 11))
                    .opacity(0.65)
                    .fixedSize(horizontal: false, vertical: true)
                if let avoid = game.avoid {
                    Label(avoid, systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var actions: some View {
        if isDownloadingMW3 {
            Button("Show Progress") { state.showMW3DownloadSheet = true }
                .buttonStyle(.borderedProminent)
            Button(state.mw3DownloadCancelling ? "Cancelling…" : "Cancel") { state.cancelMW3Download() }
                .buttonStyle(.bordered)
                .disabled(state.mw3DownloadCancelling)
        } else if folderUsable {
            ForEach(game.modes) { mode in
                if mode.id == game.modes.first?.id {
                    Button { state.play(game, mode: mode) } label: {
                        Label(mode.title, systemImage: mode.symbol)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canPlay)
                } else {
                    Button { state.play(game, mode: mode) } label: {
                        Label(mode.title, systemImage: mode.symbol)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canPlay)
                }
            }
            Button { state.openPlutoniumMods(for: game) } label: {
                Label("Mods", systemImage: "shippingbox")
            }
            .buttonStyle(.bordered)
            .disabled(!state.prefixReady)
            .accessibilityLabel("Browse and install mods for \(game.title)")
            .help("Browse, install, or import \(game.title) mods for Plutonium.")
            Button { state.openPlutoniumModsFolder(for: game) } label: {
                Label("Mods Folder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .disabled(!state.prefixReady)
            .accessibilityLabel("Open \(game.title) mods folder")
            .help("Open \(game.title)'s Plutonium mods folder in Finder.")
            Button { state.settingsGame = game } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("\(game.title) settings and patches")
            .help("\(game.title) settings and patches")
            Menu {
                Button("Change folder…") { state.chooseFolder(for: game) }
                    .disabled(state.running != nil || state.progress != nil)
                if game == .iw5 {
                    Button("Download / Verify Game Files…") { state.openMW3DownloadSheet() }
                        .disabled(state.running != nil || state.progress != nil)
                }
                if let folder {
                    Button("Show the game's folder") { NSWorkspace.shared.open(folder) }
                }
                if plutoniumReady {
                    Menu("Play on LAN") {
                        ForEach(game.modes) { mode in
                            Button(mode.title) { state.play(game, mode: mode, lan: true) }
                        }
                    }
                    .disabled(!canPlay)
                    Divider()
                    if game.modes.count == 1, let mode = game.modes.first {
                        let target = LaunchTarget(source: .plutonium, gameId: game.rawValue, modeId: mode.id)
                        Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                        Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                    } else {
                        Menu("Create App Shortcut…") {
                            ForEach(game.modes) { mode in
                                let target = LaunchTarget(source: .plutonium, gameId: game.rawValue, modeId: mode.id)
                                Button(mode.title) { ShortcutCreator.promptCreateApp(for: target, state: state) }
                            }
                        }
                        Menu("Copy Launch Link") {
                            ForEach(game.modes) { mode in
                                let target = LaunchTarget(source: .plutonium, gameId: game.rawValue, modeId: mode.id)
                                Button(mode.title) { ShortcutCreator.copyLink(for: target, state: state) }
                            }
                        }
                    }
                }
                if game == .waw || game == .bo1 {
                    Button("Prepare all maps (shaders)") { state.prepareShaders(game) }
                        .disabled(!canPlay)
                }
                Divider()
                Button("Remove setup…", role: .destructive) { confirmRemove = true }
                    .disabled(state.running != nil || state.progress != nil)
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More options for \(game.title)")
            .help("More options for \(game.title)")
        } else if game == .iw5 {
            Button { state.openMW3DownloadSheet() } label: {
                Label(folder != nil && problem != nil ? "Download / Repair Game Files" : "Download Game Files",
                      systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running != nil || state.progress != nil || state.loggingOutSteam || state.mw3DownloadCancelling)
            .help("Download or repair the official 32-bit Modern Warfare 3 Dedicated Server files from Steam (~15 GB).")
            Button { state.chooseFolder(for: game) } label: {
                Label(folder == nil ? "Choose Folder…" : "Change Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.bordered)
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Choose folder for \(game.title)")
            .help(state.expectedFolderDetail(game))
            if problem != nil {
                Button("32-bit files…") { state.showIW5FilesHelp() }
                    .buttonStyle(.bordered)
                    .help("Modern Warfare 3 on Plutonium requires 32-bit game files")
            }
        } else {
            Button { state.chooseFolder(for: game) } label: {
                Label(folder == nil ? "Choose Folder…" : "Change Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Choose folder for \(game.title)")
            .help(state.expectedFolderDetail(game))
        }
    }

    private func inlineMW3ProgressCaption(_ dl: AppState.MW3DownloadProgress) -> String {
        if state.mw3AuthPrompt != nil {
            return "Choose Show Progress to finish Steam sign-in."
        }
        if dl.stage == "downloading" && dl.depotIndex > 0 {
            let pctPart = dl.displayOverallPercent > 0 ? String(format: " · %.0f%%", dl.displayOverallPercent) : ""
            return "Depot \(dl.depotIndex) of \(dl.depotTotal)\(pctPart)"
        }
        return dl.stageMessage
    }

    private var statusText: String {
        if isDownloadingMW3 {
            if state.mw3DownloadCancelling || state.mw3Download?.stage == "cancelling" { return "Cancelling" }
            return state.mw3Download?.stage == "waiting_signin" ? "Waiting for Steam" : "Downloading"
        }
        if isPlaying { return "Playing" }
        if problem != nil { return "Folder issue" }
        if folderUsable {
            if plutoniumReady { return "Ready" }
            return state.plutoniumInstalled ? "Sign in required" : "Plutonium setup required"
        }
        return "Folder not set"
    }

    private var dotColor: Color {
        if isDownloadingMW3 || isPlaying { return Color(red: 0.35, green: 0.75, blue: 1) }
        if problem != nil { return .orange }
        if folderUsable { return plutoniumReady ? Color(red: 0.30, green: 0.82, blue: 0.48) : .orange }
        return .white.opacity(0.35)
    }
}
