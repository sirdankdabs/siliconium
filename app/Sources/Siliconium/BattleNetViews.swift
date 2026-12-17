import AppKit
import SwiftUI

/// The Battle.net section (owner 2026-11-22: right below the Steam Library):
/// Battle.net for Windows in its own Wine prefix (kit/battlenet.sh), for the
/// Call of Duty games sold only there, starting with Black Ops 4. The player
/// signs in and installs the game in Battle.net's own window; Play starts it
/// through Battle.net with Siliconium's settings (launch.sh battlenet <id>).
struct BattleNetView: View {
    @EnvironmentObject var state: AppState
    @State private var showDrivesSheet = false

    private var installed: Bool { state.battlenet["battlenet"] == "installed" }
    private var signedIn: Bool { state.battlenet["signedin"] == "yes" }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !(state.engineInstalled && installed && signedIn) {
                VStack(alignment: .leading, spacing: 14) {
                    Check(done: state.engineInstalled, title: "Siliconium engine",
                          detail: "Downloads our engine, built from open source, and adds our patches. About 330 MB.") {
                        Button("Install") { state.installEngine() }.disabled(state.progress != nil)
                    }
                    Check(done: installed, title: "Battle.net for Windows",
                          detail: "Follow the prompts in Blizzard’s installer. Siliconium keeps Battle.net separate from Steam.") {
                        Button("Install Battle.net") { state.setupBattleNet() }
                            .disabled(!state.engineInstalled || state.progress != nil)
                    }
                    Check(done: signedIn, title: "Signed in to Battle.net",
                          detail: "Select “Keep me logged in” when you sign in so Battle.net can open in the background.") {
                        Button("Open Battle.net") { state.openBattleNet() }.disabled(!installed)
                    }
                }
                .padding(18)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            } else {
                HStack(spacing: 10) {
                    Button { state.openBattleNet() } label: {
                        Label("Open Battle.net", systemImage: "arrow.up.forward.app")
                    }
                    Button {
                        showDrivesSheet = true
                    } label: {
                        Label("External Drives…", systemImage: "externaldrive")
                    }
                    .help("View or add external drives mapped as D:\\, E:\\… for Battle.net installs")
                    Text("Keep Battle.net open until your downloads finish.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // In a ScrollView, like the Steam Library's rows. Outside one, the
            // window measured a row at zero width (SteamRowLayout then wraps the
            // details a letter per line, ~950 pt tall): the window's content
            // grew taller than the window and was cut off at the top and bottom,
            // the sidebar sliding under the window buttons.
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(BattleNetTitle.catalog) { title in
                        BattleNetTitleRow(title: title, ready: installed)
                    }
                }
                .padding(.bottom, 32)   // the last row can scroll clear of the edge
            }
        }
        .sheet(isPresented: $showDrivesSheet) {
            BattleNetDrivesSheet(close: { showDrivesSheet = false })
                .environmentObject(state)
        }
        .task {
            // Battle.net's installs move on their own: keep the states current
            while !Task.isCancelled {
                if NSApp.isActive || (state.running == nil && !state.bo2SessionActive) { state.refreshBattleNet() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

struct BattleNetTitleRow: View {
    @EnvironmentObject var state: AppState
    let title: BattleNetTitle
    let ready: Bool
    @State private var showModInfo = false

    private var gameState: String { state.battlenetLibrary[title.id]?.state ?? "missing" }
    private var folder: String { state.battlenetLibrary[title.id]?.folder ?? "" }

    var body: some View {
        SteamRowLayout(spacing: 14) {
            SteamTile(title: SteamTitle(id: title.id, title: title.title, year: title.year,
                                        badge: title.badge, colors: title.colors), size: 44)
            details
            WrappingRow(spacing: 12) { actions }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title.title).font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(title.year).font(.system(size: 11).monospacedDigit()).opacity(0.6)
                    .fixedSize()
            }
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 6, height: 6).accessibilityHidden(true)
                Text(statusText).font(.system(size: 11)).opacity(0.75).fixedSize()
                if gameState == "installed", folder.hasPrefix("/Volumes/") {
                    let vol = String(folder.dropFirst("/Volumes/".count).split(separator: "/").first ?? "")
                    if !vol.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "externaldrive.fill").font(.system(size: 8.5))
                            Text(vol).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        }
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(.white.opacity(0.10), in: Capsule())
                        .help("Installed on external drive \"\(vol)\"")
                    }
                }
            }
            Text(title.modes).font(.system(size: 11)).opacity(0.65)
            if gameState == "installed", let known = title.known {
                Label(known, systemImage: "info.circle")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if title.id == "mw2r", gameState == "installed", !folder.isEmpty {
                MW2ROfflineCheck(folder: folder, battleNet: true)
            }
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var actions: some View {
        switch gameState {
        case "installed":
            if !title.mods.isEmpty { modPicker }
            Button { state.playBattleNet(title) } label: { Label("Play", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .disabled(state.running != nil || state.progress != nil)
                .accessibilityLabel("Play \(title.title)")
                .help(state.bnetMod(title).map { "Play \(title.title) with \($0.title) without opening Battle.net." }
                      ?? "Play \(title.title) through Battle.net.")
            Button {
                state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: false, folderPath: folder.isEmpty ? nil : folder)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Settings for \(title.title)")
            .help("Settings for \(title.title)")
            Menu {
                Button("Settings…") {
                    state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: false, folderPath: folder.isEmpty ? nil : folder)
                }
                Divider()
                let activeFix = state.bnetMod(title)?.id
                let target = LaunchTarget(source: .battlenet, gameId: title.id, modeId: "play", fixOverride: activeFix)
                Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                Divider()
                if !folder.isEmpty {
                    Button("Show the game's folder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder)) }
                }
                Button("Open Battle.net") { state.openBattleNet() }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions for \(title.title)")
            .help("More actions for \(title.title)")
        case "downloading":
            Button("Open Battle.net") { state.openBattleNet() }
                .help("View the download progress for \(title.title) in Battle.net.")
        default:
            Button("Install in Battle.net…") { state.downloadBattleNetGame(title.id) }
                .buttonStyle(.borderedProminent)
                .disabled(!ready || state.progress != nil)
                .accessibilityLabel("Install \(title.title) in Battle.net")
                .help("Select Install in Battle.net using an account that owns \(title.title).")
        }
    }

    /// The community fix used when this game starts (None: through Battle.net,
    /// the game as it is), and what each one does
    @ViewBuilder private var modPicker: some View {
        let chosen = state.bnetMod(title)
        HStack(spacing: 4) {
            Menu {
                Button { state.setBnetMod(title, nil) } label: {
                    if chosen == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
                }
                ForEach(title.mods) { mod in
                    Button { state.setBnetMod(title, mod) } label: {
                        if chosen?.id == mod.id { Label("\(mod.title) (\(mod.parts))", systemImage: "checkmark") }
                        else { Text("\(mod.title) (\(mod.parts))") }
                    }
                }
            } label: {
                Label(chosen?.title ?? "No fix", systemImage: "wrench.and.screwdriver")
            }
            .fixedSize()
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Community fix for \(title.title)")
            .accessibilityValue(chosen?.title ?? "None")
            .help("Choose a community fix or select None to play through Battle.net.")
            Button { showModInfo.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("About community fixes for \(title.title)")
                .help("What each fix does")
                .popover(isPresented: $showModInfo, arrowEdge: .bottom) {
                    SteamModInfo(title: SteamTitle(id: title.id, title: title.title, year: title.year,
                                                   badge: title.badge, colors: title.colors, mods: title.mods))
                }
        }
    }

    private var statusText: String {
        switch gameState {
        case "installed": "Installed"
        case "downloading": "Installing in Battle.net"
        default: "Not installed"
        }
    }
    private var dotColor: Color {
        switch gameState {
        case "installed": Color(red: 0.30, green: 0.82, blue: 0.48)
        case "downloading": Color(red: 0.35, green: 0.75, blue: 1)
        default: .white.opacity(0.35)
        }
    }
}

/// Sheet showing external drives mapped for Battle.net (D:\, E:\…) so players
/// can install Black Ops 4 or MW2 Remastered onto an external SSD.
struct BattleNetDrivesSheet: View {
    @EnvironmentObject var state: AppState
    let close: () -> Void

    private var busy: Bool { state.running != nil || state.progress != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "externaldrive.fill.badge.plus")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(red: 0.42, green: 0.78, blue: 1.0))
                    .frame(width: 38, height: 38, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Battle.net External Drives")
                        .font(.system(size: 18, weight: .bold))
                    Text("Battle.net sees each writable external drive as a Windows drive letter.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if state.battlenetDrives.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "externaldrive.badge.questionmark")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 20, height: 20, alignment: .center)
                        Text("No writable external drives found")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text("Connect an APFS or exFAT drive and click Refresh, or choose a folder on this Mac.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 28)
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(state.battlenetDrives) { drive in
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: "externaldrive.fill")
                                    .font(.system(size: 16))
                                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                                    .frame(width: 24, height: 24, alignment: .center)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(drive.name).font(.system(size: 13, weight: .semibold))
                                            .lineLimit(1).truncationMode(.middle)
                                            .help(drive.name)
                                        Text("\(drive.letter)\\")
                                            .font(.system(size: 10.5, weight: .semibold).monospaced())
                                            .fixedSize()
                                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                                            .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                                        if !drive.formattedFS.isEmpty {
                                            Text(drive.formattedFS)
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(.secondary)
                                                .fixedSize()
                                        }
                                    }
                                    Text(drive.freeSpaceText.isEmpty ? drive.mountPoint : "\(drive.freeSpaceText) free · \(drive.mountPoint)")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.middle)
                                        .help(drive.mountPoint)
                                }
                                Spacer(minLength: 8)
                                Button {
                                    NSWorkspace.shared.open(URL(fileURLWithPath: drive.mountPoint))
                                } label: {
                                    Image(systemName: "folder")
                                        .frame(width: 22, height: 22, alignment: .center)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Show \(drive.name) in Finder")
                                .help("Show drive in Finder")
                            }
                            .padding(10)
                            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.10), lineWidth: 1))
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Label("In Battle.net, click **Change** next to Install Location and choose the drive letter for your installation.", systemImage: "arrow.down.circle")
                Label("Already installed? Click **Locate the game** and choose its folder on that drive.", systemImage: "folder.badge.gearshape")
            }
            .labelStyle(AlignedNoteStyle())
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: 10) {
                Button("Open Battle.net") { state.openBattleNet() }
                Button {
                    state.refreshBattleNetDrives()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Rescan connected external drives")
                Spacer()
                Button("Choose Drive or Folder…") {
                    state.chooseAndMapBattleNetDrive()
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 560, height: 390)
        .onAppear { state.refreshBattleNetDrives() }
    }
}
