import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

@main
struct SiliconiumApp: App {
    @NSApplicationDelegateAdaptor(SiliconiumAppDelegate.self) private var appDelegate

    init() {
        CrashMonitor.shared.start()
        // The window is designed dark (white labels on a dark sidebar and a
        // dark blue detail gradient). In light mode the sidebar's vibrancy
        // material became light while the labels stayed white, which made
        // them almost invisible. Pin the whole app to the dark appearance:
        // it is the look the screenshots and the design use, and it keeps
        // every window, sheet, alert and the sidebar material consistent.
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        // one window, no window tabs (and no "Show Tab Bar" in the View menu)
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    /// Black Ops III for Mac (Steam's Mac version with BO3 Mac Client) is
    /// optional: the Windows game through Ezz is the recommended way to play.
    @AppStorage("showBO3ForMac") private var showBO3ForMac = false

    // The app itself doesn't observe the state: if it did, every change (a log
    // line, a status refresh) would rebuild the whole scene and the menu bar,
    // which made the menus stutter. The window's view observes it instead.
    var body: some Scene {
        Window("Siliconium", id: "main") {
            RootView()
                .frame(minWidth: 1080, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: ["*"])
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { AppState.shared.checkForAppUpdate(manual: true) }
                Button("Show Logs") { Paths.showLogs() }
            }
            CommandGroup(before: .toolbar) {
                Toggle("Show Black Ops III for Mac (Steam)", isOn: $showBO3ForMac)
                Divider()
            }
        }
    }
}

struct RootView: View {
    @ObservedObject private var state = AppState.shared
    @Environment(\.openWindow) private var openWindow

    private var whatsNewPresented: Binding<Bool> {
        Binding(get: { !state.isDirectLaunchSession && state.whatsNew != nil },
                set: { if !$0 { state.whatsNew = nil } })
    }

    private var appUpdatePresented: Binding<Bool> {
        Binding(get: { !state.isDirectLaunchSession && state.showAppUpdateSheet && state.availableAppUpdate != nil },
                set: { if !$0 { state.showAppUpdateSheet = false } })
    }

    private var displayInfoPresented: Binding<Bool> {
        Binding(get: { !state.isDirectLaunchSession && state.showDisplayInfo && state.whatsNew == nil && state.display != nil },
                set: { if !$0 { state.showDisplayInfo = false } })
    }

    var body: some View {
        ContentView()
            .environmentObject(state)
            // `NSApplication.appearance` covers alerts, menus and panels, but
            // a SwiftUI window keeps the system appearance for its AppKit
            // chrome: in Light Mode the sidebar's vibrancy material turned
            // white under the white labels. Set the window itself dark too.
            .background(DarkWindowAppearance())
            .sheet(isPresented: whatsNewPresented) {
                WhatsNewView(version: state.appVersion, notes: state.whatsNew ?? "") { state.whatsNew = nil }
            }
            .sheet(isPresented: appUpdatePresented) {
                if let release = state.availableAppUpdate {
                    AppUpdateSheet(release: release, currentVersion: state.appVersion,
                                   busy: state.running != nil || state.progress != nil,
                                   onLater: { state.showAppUpdateSheet = false },
                                   onInstall: { state.installAvailableAppUpdate() })
                }
            }
            // The display's settings changed (or are new): what the games get
            // on it, shown once; the sidebar's Display line shows it again.
            .sheet(isPresented: displayInfoPresented) {
                if let info = state.display { DisplayInfoView(info: info) { state.showDisplayInfo = false } }
            }
            // Resolution, refresh rate, HiDPI or a display connected: read it
            // again once the change has settled (macOS sends several of these)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
                .debounce(for: .seconds(1.5), scheduler: RunLoop.main)) { _ in
                state.refreshDisplay()
            }
            // A game ended: its display hold puts the desktop's mode back ~2 s later
            .onChange(of: state.running) {
                guard state.running == nil else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { state.refreshDisplay() }
            }
            .onOpenURL { url in
                AppState.shared.handleIncomingURL(url, coldLaunch: AppState.shared.isWithinColdStartupWindow)
            }
            .onAppear {
                state.openMainWindowAction = { openWindow(id: "main") }
                if state.isDirectLaunchSession {
                    state.hideMainWindowForDirectLaunch()
                    state.askMicrophoneOnce()
                } else {
                    // Brief grace window so a cold siliconium:// AppleEvent arriving right after
                    // launch never collides with startup sheets or kit updates.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        guard !state.isDirectLaunchSession else {
                            state.hideMainWindowForDirectLaunch()
                            return
                        }
                        state.userSawMainWindow = true
                        state.showWhatsNewAfterUpdate()
                        state.checkUpdates()
                        state.refreshInstalledFiles()
                        state.tidyCopies()
                        state.checkForAppUpdate(manual: false)
                        state.checkBluetoothController()
                        state.confirmBluetoothPermissionAfterRelaunch()
                        state.askMicrophoneOnce()
                    }
                }
                // The window is created around the first layout pass: set its
                // appearance once it exists (see DarkWindowAppearance).
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    for window in NSApp.windows where !(window is NSPanel) {
                        window.appearance = NSAppearance(named: .darkAqua)
                        if state.isDirectLaunchSession { window.orderOut(nil) }
                    }
                }
            }
            // A controller connected while the app is open: check again (the
            // prompt is shown once per run) without polling the HID stack.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                state.checkBluetoothController()
                state.refreshStatusSnapshot()
            }
            .onReceive(Timer.publish(every: 8, on: .main, in: .common).autoconnect()) { _ in
                // Not while a game is playing: nothing to ask then, and the
                // HID enumeration would only compete with the game.
                guard state.running == nil, !state.bo2SessionActive else { return }
                state.checkBluetoothController()
            }
    }
}

/// A zero-size AppKit view that gives the hosting window the dark appearance.
/// Doing it from the window itself (not only from the SwiftUI environment)
/// is what changes the sidebar's `NSVisualEffectView` material.
private struct DarkWindowAppearance: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { apply(to: view) }

    private func apply(to view: NSView) {
        DispatchQueue.main.async {
            view.window?.appearance = NSAppearance(named: .darkAqua)
            if AppState.shared.isDirectLaunchSession {
                view.window?.orderOut(nil)
            }
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var state: AppState
    // `-openSettings bo1` on the command line opens that game's settings;
    // otherwise the app opens on the row the player had selected last time
    @State private var selection: Game = (Paths.isCustomHome
        ? UserDefaults.standard.string(forKey: "openSettings")
        : (UserDefaults.standard.string(forKey: "openSettings") ?? UserDefaults.standard.string(forKey: "lastSelectedGame")))
        .flatMap(Game.sidebarTarget(for:))
        .flatMap { game in GameTab.allCases.contains { $0.games.contains(game) } ? game : nil } ?? .plutonium
    @State private var showLog = false
    @AppStorage("showBO3ForMac") private var showBO3ForMac = false

    var body: some View {
        NavigationSplitView {
            // every game at once, grouped by what runs it
            List(selection: $selection) {
                ForEach(GameTab.allCases) { section in
                    Section {
                        ForEach(section.games.filter { $0 != .bo3 || showBO3ForMac }) { game in
                            GameRow(game: game).tag(game)
                        }
                    } header: {
                        Text(section.title.uppercased())
                            .font(.system(size: 10, weight: .semibold)).kerning(0.8)
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .collapsible(false)
                }
            }
            .listStyle(.sidebar)
            .environment(\.colorScheme, .dark)
            .safeAreaInset(edge: .top) { BrandHeader() }
            .onChange(of: showBO3ForMac) {
                if !showBO3ForMac && selection == .bo3 { selection = .boiii }
            }
            .onAppear {
                if !showBO3ForMac && selection == .bo3 { selection = .boiii }
                // the sidebar's Steam Library and Battle.net rows say Ready / Set up from the start
                state.refreshSteamLibrary()
                state.refreshBattleNet()
            }
            .onChange(of: state.goTo) {
                guard let g = state.goTo else { return }
                selection = g.usesPlutonium ? .plutonium : g
                state.goTo = nil
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 250, max: 320)
            .safeAreaInset(edge: .bottom) { EngineFooter(showLog: $showLog) }
        } detail: {
            GameDetail(game: selection)
                .id("\(selection.rawValue)-\(state.refreshToken)")
        }
        .sheet(isPresented: $showLog) { LogView(logStore: state.logStore) }
        .overlay {
            if let g = state.settingsGame {
                ZStack {
                    // clicking outside the panel closes it without saving
                    Color.black.opacity(0.4).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { state.settingsGame = nil }
                    SettingsView(game: g) { state.settingsGame = nil }
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 30)
                        .onExitCommand { state.settingsGame = nil }
                }
                .transition(.opacity)
            } else if let target = state.steamSettingsTarget {
                ZStack {
                    Color.black.opacity(0.4).ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { state.steamSettingsTarget = nil }
                    SteamTitleSettingsView(target: target) { state.steamSettingsTarget = nil }
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .shadow(radius: 30)
                        .onExitCommand { state.steamSettingsTarget = nil }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: state.settingsGame)
        .animation(.easeOut(duration: 0.15), value: state.steamSettingsTarget)
        .overlay(alignment: .bottom) {
            if let toast = state.toast {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                    Text(toast)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(.ultraThinMaterial, in: Capsule())
                .background(Color.black.opacity(0.6), in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 1))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: state.toast)
        .onChange(of: selection) {
            if !Paths.isCustomHome { UserDefaults.standard.set(selection.rawValue, forKey: "lastSelectedGame") }
            state.settingsGame = nil
            state.steamSettingsTarget = nil
            if selection == .steam { state.refreshSteamLibrary() }
            if selection == .battlenet { state.refreshBattleNet() }
        }
        .alert("Something went wrong", isPresented: Binding(get: { state.error != nil }, set: { if !$0 { state.error = nil } })) {
            Button("OK") { state.error = nil }
            // the alert has to finish closing before the sheet can open
            Button("Show log") {
                state.error = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { showLog = true }
            }
        } message: {
            Text(state.error ?? "")
        }
    }
}

/// A game as a periodic-table tile, like the app's own "Si 14": the engine
/// code large, the release year as its atomic number, the client underneath.
struct ElementTile: View {
    let game: Game
    var size: CGFloat

    var body: some View {
        let radius = size * 0.22
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [game.colors[0].opacity(0.92), game.colors[1]],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center))
            shape.strokeBorder(.white.opacity(0.2), lineWidth: max(1, size / 90))
            Text(game.badge)
                .font(.system(size: size * (game.badge.count > 2 ? 0.33 : 0.40), weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: size / 60, y: size / 80)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, size * 0.08)
            if size >= 64 {
                VStack(spacing: 0) {
                    HStack {
                        Text(game.year).font(.system(size: size * 0.11, weight: .medium).monospacedDigit())
                        Spacer()
                    }
                    Spacer()
                    Text(game.tileClient.uppercased())
                        .font(.system(size: size * 0.085, weight: .semibold)).kerning(size * 0.01)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .foregroundStyle(.white.opacity(0.72))
                .padding(size * 0.11)
            }
        }
        .frame(width: size, height: size)
    }
}

/// The sidebar's top: the app's mark and name.
struct BrandHeader: View {
    var body: some View {
        HStack(spacing: 10) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.17, blue: 0.20), Color(red: 0.06, green: 0.06, blue: 0.08)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(.white.opacity(0.14)))
                Text("Si")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LinearGradient(colors: [Color(red: 0.62, green: 0.86, blue: 1), Color(red: 0.76, green: 0.70, blue: 1)],
                                                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 30, height: 30)
            }
            .frame(width: 30, height: 30)
            VStack(alignment: .leading, spacing: 0) {
                Text("Siliconium").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text("Call of Duty on Apple silicon")
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 10)
    }
}

struct GameRow: View {
    @EnvironmentObject var state: AppState
    let game: Game

    private var isPlaying: Bool {
        if game == .plutonium { return state.running?.usesPlutonium == true }
        return state.running == game
    }

    var body: some View {
        let ready = state.isReady(game)
        let label = game == .alterware ? "Not available" : isPlaying ? "Playing" : (ready ? "Ready" : "Set up")
        let dot = isPlaying ? Color(red: 0.35, green: 0.75, blue: 1) : (ready ? Color(red: 0.30, green: 0.82, blue: 0.48) : Color.white.opacity(0.35))
        HStack(spacing: 11) {
            ElementTile(game: game, size: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(game.title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(dot).frame(width: 6, height: 6)
                    Text(label).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// The AlterWare section (owner 2026-11-21): AlterWare's clients cannot be played
/// on Apple silicon, so Siliconium has none of them, only this explanation.
/// Evidence: session 23 (Siliconium's notes). Ghosts (iw6-mod) starts but never
/// finishes the online sign-in it emulates: Arxan sets x86 hardware breakpoints
/// (Dr0-Dr3, Dr7 0x155) on the game's Demonware code, and under Rosetta 2 Wine
/// accepts them but they never fire. Advanced Warfare (s1-mod): discontinued
/// (archived 2026-08-28), refuses Steam's August 2026 build.
struct AlterWareInfoView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Why AlterWare's Ghosts and Advanced Warfare are not in Siliconium")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            note("info.circle", "AlterWare (alterware.dev) made community clients for Call of Duty: Ghosts (iw6-mod) and Advanced Warfare (s1-mod), with their own dedicated servers. Neither can be played on a Mac with Apple silicon, so Siliconium does not include them.")
            note("exclamationmark.triangle.fill", "Ghosts: the client starts and its menus work, but Online Play never gets past \"Connecting to Online Services\", and the client lets you join a server only after that sign-in. The game's copy protection (Arxan) relies on the processor's hardware breakpoints around its online code. Rosetta 2, which runs Windows games on Apple silicon, does not provide them: they are accepted but never trigger, so the sign-in never completes. Private matches and Extinction most likely need the same sign-in.", orange: true)
            note("exclamationmark.triangle.fill", "Advanced Warfare: AlterWare discontinued its client (s1-mod) in 2026. It refuses Steam's current (2026) version of the game, and AlterWare offers no older one. Advanced Warfare uses the same kind of protection: Steam's own Advanced Warfare Multiplayer also stops at \"Connecting to Online Services\" on a Mac.", orange: true)
            note("checkmark.seal.fill", "Both campaigns play from the Steam Library, and Ghosts' campaign from the Offline tab. AlterWare stopped development in September 2026.")
        }
        .frame(maxWidth: 600, alignment: .leading)
    }

    private func note(_ symbol: String, _ text: String, orange: Bool = false) -> some View {
        Label(text, systemImage: symbol)
            .font(.system(size: 12))
            .foregroundStyle(orange ? Color.orange : Color.white.opacity(0.85))
        // (no .fixedSize(horizontal: false, vertical: true) here: with it, opening
        // this page left the whole window blank, sidebar included; the views
        // existed but nothing was drawn. The text wraps without it)
    }
}

// MARK: - Detail

struct GameDetail: View {
    @EnvironmentObject var state: AppState
    let game: Game

    var body: some View {
        ZStack(alignment: .topLeading) {
            // graphite, lit by the game's colour from the top corner
            Color(red: 0.055, green: 0.06, blue: 0.075).ignoresSafeArea()
            RadialGradient(colors: [game.colors[0].opacity(0.42), game.colors[1].opacity(0.18), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 760)
                .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 26) {
                Spacer().frame(height: 14)
                HStack(alignment: .center, spacing: 22) {
                    ElementTile(game: game, size: 104)
                        .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(game.title)
                            .font(.system(size: 34, weight: .bold))
                        Text(game.subtitle).font(.system(size: 14, weight: .medium)).opacity(0.7)
                    }
                    .foregroundStyle(.white)
                }

                if let avoid = game.avoid {
                    Label(avoid, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .frame(maxWidth: 640, alignment: .leading)
                }
                switch game {
                case .plutonium: PlutoniumLauncherView()
                case .waw, .bo1, .bo2, .iw5, .iw4, .boiii, .cod4x, .iw7mod, .horizonmw, .iw8mod: PlutoniumGameView(game: game)
                case .ownFiles: OwnFilesView()
                case .alterware: AlterWareInfoView()
                case .bo3: BO3View()
                case .steam: SteamLibraryView()
                case .battlenet: BattleNetView()
                }
                // the scrolling card-list pages run cleanly to the window's edge
                let edgeScroll = game == .steam || game == .battlenet || game == .plutonium || game == .ownFiles
                if !edgeScroll { Spacer() }
                if let p = state.progress {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text(p).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundStyle(.white)
                    }
                    .padding(10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, edgeScroll ? 18 : 0)
                }
            }
            .padding([.top, .horizontal], 32)
            .padding(.bottom, game == .steam || game == .battlenet || game == .plutonium || game == .ownFiles ? 0 : 32)
        }
        .overlay(alignment: .topTrailing) { updateOverlay }
    }

    @ViewBuilder private var updateOverlay: some View {
        if let release = state.availableAppUpdate,
           !state.isInstallingAppUpdate,
           !state.isDirectLaunchSession,
           state.dismissedAppUpdateVersion != release.version {
            UpdateAvailablePill(version: release.version,
                                onOpen: { state.openAppUpdatePrompt() },
                                onDismiss: { state.dismissAppUpdatePill() })
                .padding(.top, 16)
                .padding(.trailing, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

struct PlutoniumGameView: View {
    @EnvironmentObject var state: AppState
    let game: Game
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            content
            if game == .bo2 && state.isReady(game) { DeclassifiedCard() }
            if (game == .cod4x || game == .iw4) && state.isReady(game) { BotWarfareCard(game: game) }
            if state.folder(for: game) != nil || state.engineInstalled {
                Button { confirmRemove = true } label: {
                    Label("Remove setup…", systemImage: "trash").font(.system(size: 11, weight: .medium))
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.75))
                    .disabled(state.progress != nil)
            }
        }
        .confirmationDialog("Remove the \(game.title) setup?", isPresented: $confirmRemove) {
            Button("Remove the \(game.title) setup", role: .destructive) { state.removeSetup(game.rawValue) }
            Button("Remove everything (engine and Plutonium)", role: .destructive) { state.removeSetup("all") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(game == .boiii
                 ? "Black Ops III (Windows) setup: forgets the game folder. The game, boiii.exe and your stats in it are not touched.\n\nEverything: also moves the engine and the Wine prefix (Plutonium, its login and BOIII's identity keys: back up your stats first) to the Trash."
                 : game == .iw5
                 ? "Modern Warfare 3 setup: forgets the 32-bit game folder. Your game files are not touched.\n\nEverything: also moves the engine and the Wine prefix (Plutonium and its login) to the Trash, so every Plutonium game is set up again from the start."
                 : game == .iw7mod
                 ? "Infinite Warfare (IW7-Mod) setup: forgets the game folder and its IW7-Mod switches, and moves IW7-Mod's download and its copy of a Steam download to the Trash (Play makes it again). Steam's Infinite Warfare and IW7-Mod's profile and saves are kept; a Steam download is found again by itself.\n\nEverything: also moves the engine and the Plutonium prefix to the Trash."
                 : game == .horizonmw
                 ? "Horizon MW setup: forgets the game folder and its Horizon MW switches, and moves Horizon MW's launcher cache and any Steam copy to the Trash (your own Modern Warfare Remastered folder and players2 profile are not touched).\n\nEverything: also moves the engine and the shared Wine prefix to the Trash."
                 : game == .iw8mod
                 ? "IW8-Mod setup: forgets the Modern Warfare (2019) folder and its switches, and moves IW8-Mod's isolated Wine prefix and engine clone to the Trash. Your game files are not touched.\n\nEverything: also moves the engine and the shared Wine prefix to the Trash."
                 : game == .cod4x
                 ? "Call of Duty 4 (CoD4X) setup: forgets the game folder and moves CoD4X's copy of a Steam download to the Trash (Play makes it again). Steam's Call of Duty 4 and your CoD4X profile are not touched.\n\nEverything: also moves the engine and the shared Wine prefix (Plutonium, its login and any other game settings) to the Trash."
                 : game == .iw4
                 ? "Modern Warfare 2 (IW4X) setup: forgets the game folder. Your game files are not touched.\n\nEverything: also moves the engine and the shared Wine prefix (Plutonium, its login and any other game settings) to the Trash."
                 : game == .waw
                 ? "World at War setup: forgets the game folder.\n\nEverything: also moves the engine and the Wine prefix with Plutonium (and its login) to the Trash, so every Plutonium game is set up again from the start.\n\nYour game folders are not touched."
                 : game == .bo1
                 ? "Black Ops setup: forgets the game folder and moves its shader caches to the Trash (the next visit to each map compiles again).\n\nEverything: also moves the engine and the Wine prefix with Plutonium (and its login) to the Trash, so Black Ops and Black Ops II are both set up again from the start.\n\nYour game folders are not touched."
                 : "Black Ops II setup: forgets the game folder and its mod arguments.\n\nEverything: also moves the engine and the Wine prefix with Plutonium (and its login) to the Trash, so Black Ops and Black Ops II are both set up again from the start.\n\nYour game folders are not touched.")
        }
    }

    private var modes: [PlayMode] {
        game.modes
    }

    @ViewBuilder private var content: some View {
        if state.isReady(game) {
            VStack(alignment: .leading, spacing: 14) {
                if game == .horizonmw {
                    HStack(spacing: 12) {
                        Button { state.openHMWLauncher() } label: {
                            Label("Open HMW Launcher", systemImage: "arrow.down.circle")
                        }
                        .disabled(state.running != nil || state.progress != nil)
                        .help("Open the latest HMW Launcher (horizonmw.org) to update, verify or launch Horizon MW.")
                    }
                }
                HStack(spacing: 12) {
                    ForEach(modes) { mode in
                        BigButton(title: mode.title, symbol: mode.symbol, primary: mode.id == modes.first?.id) {
                            state.play(game, mode: mode)
                        }
                        .disabled(state.running != nil || state.progress != nil)
                    }
                    BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) { state.settingsGame = game }
                        .help("Settings and patches")
                    if game == .iw7mod {
                        BigButton(title: state.cbLauncherRunning ? "Show CB Launcher" : "Open CB Launcher",
                                  symbol: "person.2.fill", outlined: true) { state.openCBLauncher() }
                            .help("Open CB Servers Launcher independently to manage your account, friends, invites, and updates. Keep it running during gameplay for live friends and invites.")
                            .disabled(state.cbLauncherBusy || state.progress != nil)
                    }
                    if game.usesPlutonium {
                        BigButton(title: "Plutonium", symbol: "person.crop.circle", outlined: true) { state.openPlutonium(game) }
                            .help("Open Plutonium to manage your sign-in.")
                            .disabled(state.progress != nil || state.running != nil)
                    }
                }
                if !game.usesPlutonium, let firstMode = modes.first {
                    let baseTarget = LaunchTarget(source: .client, gameId: game.rawValue, modeId: firstMode.id)
                    let hasBots = (game == .cod4x || game == .iw4) && state.bwInstalled(for: game) != nil
                    HStack(spacing: 10) {
                        Menu {
                            if hasBots {
                                let botsTarget = LaunchTarget(
                                    source: .client, gameId: game.rawValue, modeId: "bots",
                                    botsMap: game == .cod4x ? state.cod4xBotsMap : nil,
                                    botsMode: game == .cod4x ? state.cod4xBotsMode : nil
                                )
                                Menu("Create App Shortcut…") {
                                    Button(firstMode.title) { ShortcutCreator.promptCreateApp(for: baseTarget, state: state) }
                                    Button("Play with Bots (Bot Warfare)") { ShortcutCreator.promptCreateApp(for: botsTarget, state: state) }
                                }
                                Menu("Copy Launch Link") {
                                    Button(firstMode.title) { ShortcutCreator.copyLink(for: baseTarget, state: state) }
                                    Button("Play with Bots (Bot Warfare)") { ShortcutCreator.copyLink(for: botsTarget, state: state) }
                                }
                            } else if game == .horizonmw {
                                let launcherTarget = LaunchTarget(source: .client, gameId: "horizonmw", modeId: "launcher")
                                Menu("Create App Shortcut…") {
                                    Button("Multiplayer") { ShortcutCreator.promptCreateApp(for: baseTarget, state: state) }
                                    Button("HMW Launcher") { ShortcutCreator.promptCreateApp(for: launcherTarget, state: state) }
                                }
                                Menu("Copy Launch Link") {
                                    Button("Multiplayer") { ShortcutCreator.copyLink(for: baseTarget, state: state) }
                                    Button("HMW Launcher") { ShortcutCreator.copyLink(for: launcherTarget, state: state) }
                                }
                            } else if game == .iw7mod {
                                let launcherTarget = LaunchTarget(source: .client, gameId: "iw7mod", modeId: "launcher")
                                Menu("Create App Shortcut…") {
                                    Button("Play IW7-Mod") { ShortcutCreator.promptCreateApp(for: baseTarget, state: state) }
                                    Button("CB Launcher") { ShortcutCreator.promptCreateApp(for: launcherTarget, state: state) }
                                }
                                Menu("Copy Launch Link") {
                                    Button("Play IW7-Mod") { ShortcutCreator.copyLink(for: baseTarget, state: state) }
                                    Button("CB Launcher") { ShortcutCreator.copyLink(for: launcherTarget, state: state) }
                                }
                            } else {
                                Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: baseTarget, state: state) }
                                Button("Copy Launch Link") { ShortcutCreator.copyLink(for: baseTarget, state: state) }
                            }
                        } label: {
                            Label("Shortcut", systemImage: "arrow.up.forward.app")
                        }
                        .fixedSize()
                        .help("Create a standalone macOS .app shortcut or copy a siliconium:// link for Apple Shortcuts / Spotlight")
                    }
                }
                if state.running == game {
                    Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).tint(.white)
                }
                if game == .boiii {
                    // the folder is Steam's own download (found on its own when Black
                    // Ops III was installed in the Steam Library, or chosen there)
                    if state.folderIsSteamLibrary(.boiii) {
                        Label("Detected automatically from the Steam Library: BOIII plays the Black Ops III you downloaded there.",
                              systemImage: "checkmark.seal.fill")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                            .frame(maxWidth: 560, alignment: .leading)
                    }
                    HStack(spacing: 10) {
                        Button { state.backupBoiii() } label: { Label("Back Up Stats…", systemImage: "externaldrive.badge.plus") }
                        Button { state.restoreBoiii() } label: { Label("Restore Stats…", systemImage: "arrow.counterclockwise") }
                        InfoButton(text: "BOIII keeps your stats, loadouts and save games in the game folder (boiii_players) and the identity the servers know you by in Wine's AppData. Back Up saves both in one zip you can keep, take to another Mac (Restore) or to Windows (boiii_players goes next to boiii.exe, the key files in %LOCALAPPDATA%\\boiii\\user). Keep the zip private: anyone with it can play as you.")
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .disabled(state.running != nil || state.progress != nil)
                }
                if game == .iw5 {
                    Label("Survival is played on community servers that recreate it.",
                          systemImage: "info.circle")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: 620, alignment: .leading)
                }
                if game == .iw4 && state.folderIsSteamLibrary(.iw4) {
                    Label("Detected automatically from the Steam Library: IW4X plays the Modern Warfare 2 you downloaded there. IW4X adds its own files next to the game's (the first start converts the maps for its client, which takes a while); Steam's own files are not changed.",
                          systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if game == .cod4x && state.folderIsSteamLibrary(.cod4x) {
                    Label("Detected automatically from the Steam Library: CoD4X plays the Call of Duty 4 you downloaded there, from its own copy of it in Siliconium's folder (it takes no extra disk space). Steam's own files are never changed.",
                          systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if game == .iw7mod && state.folderIsSteamLibrary(.iw7mod) {
                    Label("IW7-Mod uses a copy of your Steam download. Custom maps in usermaps/ are copied each time you play.",
                          systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if game == .iw7mod {
                    // updater.cpp (CBServers): files.json + data/ from github.com/CBServers/updater (~400 MB, 88 files, 2026-11-21);
                    // filesystem.cpp: players2 -> iw7-mod/players2
                    Label("Sign in to CB Launcher for friends and invites. The first launch downloads the client files and may take a few minutes. Your campaign saves stay in iw7-mod/players2.",
                          systemImage: "info.circle")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: 560, alignment: .leading)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 10) {
                            if state.cbLauncherRunning {
                                Label("CB Launcher running", systemImage: "circle.fill")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Color(red: 0.45, green: 0.92, blue: 0.58))
                            }
                            if state.cbLauncherUpdateState == .updateAvailable {
                                Button { state.updateCBLauncher() } label: {
                                    Label("Update CB Launcher", systemImage: "arrow.down.circle.fill")
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(state.cbLauncherBusy || state.running == .iw7mod)
                            } else {
                                Button { state.checkCBLauncherUpdates(manual: true) } label: {
                                    Label(state.cbLauncherUpdateState == .checking ? "Checking…" : "Check for Updates",
                                          systemImage: "arrow.triangle.2.circlepath")
                                }
                                .buttonStyle(.bordered).tint(.white)
                                .disabled(state.cbLauncherBusy || state.cbLauncherUpdateState == .checking)
                            }
                            InfoButton(text: "Use Choose to select your game in macOS. Play sends that folder to CB Launcher automatically. You can also find Mac Home, Downloads and Infinite Warfare in the launcher's Desktop sidebar. Keep CB Launcher open for invites.")
                        }
                        if let note = state.cbLauncherStatusNote {
                            let isErr: Bool = { if case .error = state.cbLauncherUpdateState { return true }; return false }()
                            Label(note, systemImage: isErr ? "exclamationmark.triangle.fill" : "info.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(isErr ? Color(red: 1.0, green: 0.72, blue: 0.42) : .white.opacity(0.85))
                                .frame(maxWidth: 560, alignment: .leading)
                        }
                    }
                    .onAppear { state.refreshCBLauncherStatus(autoCheckUpdates: true) }
                }
                if game == .horizonmw && state.folderIsSteamLibrary(.horizonmw) {
                    Label("Detected automatically from the Steam Library: Horizon MW plays from its own APFS copy in Siliconium's folder (no extra disk space) so Steam's files stay untouched.",
                          systemImage: "checkmark.seal.fill")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if game == .horizonmw {
                    HStack(spacing: 10) {
                        Button { state.openHMWLauncher(forceUpdate: true) } label: {
                            Label("Update Horizon MW", systemImage: "arrow.triangle.2.circlepath")
                        }
                        InfoButton(text: "Downloads the latest HMW Launcher directly from horizonmw.org (replacing any older cached launcher) and opens it pre-pointed at your Modern Warfare Remastered folder so you can update/verify Horizon MW files for current online servers, or launch Multiplayer straight from it.")
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .disabled(state.running != nil || state.progress != nil)
                    if !state.hmwInstalled {
                        Label("hmw-mod.exe was not found in the selected folder yet. Click Open HMW Launcher above to install or verify Horizon MW files, then press Multiplayer.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                            .frame(maxWidth: 560, alignment: .leading)
                    } else {
                        Label("Launches Horizon MW (hmw-mod.exe -multiplayer -nosteam) in borderless fullscreen with Siliconium's DXMT tessellation fix, 1x display mode and native controller support. If servers do not appear or refuse connection, click Update Horizon MW to update via the latest HMW Launcher.",
                              systemImage: "info.circle")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: 560, alignment: .leading)
                    }
                }
                if game == .iw8mod {
                    let useGptk4 = state.bo7Status.gptk4Installed && state.settings["IW8MOD_GPTK4"] != "0"
                    let useFex = !useGptk4 && state.settings["IW8MOD_FEX"] != "0"
                    if !useGptk4 && !useFex && !state.iw8HasD3DMetal {
                        Label("DirectX 12 via Apple D3DMetal was not detected. Import Apple GPTK 4, install CrossOver in /Applications/CrossOver.app, or turn on FEX + Mullion in Fixes.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                            .frame(maxWidth: 560, alignment: .leading)
                    }
                    if state.iw8HasBrynhildr && !useGptk4 {
                        Label("brynhildr.sys (Ricochet kernel anti-cheat, MW 2019 v1.50+/v1.67) was detected in this folder. Under FEX + Mullion, Windows Ring-0 kernel drivers cannot load. For IW8-Mod Warzone with bots, use a pre-Ricochet build (v1.44) or import Apple GPTK 4.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11)).foregroundStyle(.orange)
                            .frame(maxWidth: 580, alignment: .leading)
                    }
                    if useGptk4 {
                        Label("Active engine: Native Rosetta 2 + Apple GPTK 4 (D3DMetal 4 + MetalFX + Bink2 cutscene fix). Turn off Native Rosetta 2 + Apple GPTK 4 in Settings to switch back to FEX + Mullion anytime.",
                              systemImage: "info.circle")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: 560, alignment: .leading)
                    } else if useFex {
                        Label("Active engine: FEX + Mullion (~1 min startup). Import Apple GPTK 4 (in Black Ops 7 or Modern Warfare settings) to unlock Native Rosetta 2 + D3DMetal 4.",
                              systemImage: "info.circle")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: 560, alignment: .leading)
                    } else {
                        Label("Startup takes ~8-10 minutes under legacy Rosetta 2 fallback while the game unpacks. The first launch may also take longer while shaders preload.",
                              systemImage: "info.circle")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: 560, alignment: .leading)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Label("Tested with Modern Warfare (2019) v1.44 and Nebula's IW8-Mod. Setup info is on our Discord.",
                              systemImage: "bubble.left.and.bubble.right")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        Button("Open Discord") { state.openDiscord() }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                }
                if game == .cod4x {
                    // the original 1.7 executable CoD4X needs asks for the game's key
                    // (Steam's own executable does not, so Steam never stores it)
                    Label("The first time you join a server, CoD4X asks for your Call of Duty 4 key code (only once). A Steam copy's key is in Steam: Library → right-click Call of Duty 4 → Manage → CD Keys.",
                          systemImage: "key.fill")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: 560, alignment: .leading)
                    // the server's own rule (sv_steamforce in CoD4X's server auth module):
                    // launch.sh starts Steam for Windows for CoD4X when it is set up (COD4X_STEAM)
                    Label("Some servers only let you in while Steam is running (\"Steam is not installed\" / \"Steam is not running\": the server's own setting). Set up Steam in the Steam section and sign in: Play CoD4X then starts it in the background for them. Every other server plays without Steam.",
                          systemImage: "info.circle")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if game == .iw4 {
                    HStack(spacing: 10) {
                        Button { state.updateIW4() } label: { Label("Update IW4X", systemImage: "arrow.triangle.2.circlepath") }
                        Button { state.backupIW4Stats() } label: { Label("Back Up Stats…", systemImage: "externaldrive.badge.plus") }
                        Button { state.restoreIW4Stats() } label: { Label("Restore Stats…", systemImage: "arrow.counterclockwise") }
                        InfoButton(text: "Update IW4X checks for the latest IW4X launcher and forces a full verification of IW4X's files (useful if your folder already had an older IW4X build). IW4X keeps your stats (XP, level, unlocks and challenges) in players/iw4x.stat inside the game folder. Back Up saves them in a zip you can keep or take to another Mac; Restore puts them back (close IW4X first: the stats it replaces go to the Trash). Your settings (iw4x_config.cfg) are not touched. Keep the zip private: it is your progress.")
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .disabled(state.running != nil || state.progress != nil)
                }
            }
        } else {
            SetupChecklist(game: game)
        }
    }
}

struct DeclassifiedCard: View {
    @EnvironmentObject var state: AppState
    var fullWidth = false
    @State private var confirmInstall = false
    @State private var confirmRemove = false

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "moon.stars.fill").font(.system(size: 22)).foregroundStyle(.white).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Zombies Declassified").font(.system(size: 14, weight: .bold))
                    InfoButton(text: "Zombies Declassified by Logo-2K (github.com/Logo-2K/zombies-declassified) is Black Ops II's unreleased \"DLC 5\": Nacht der Untoten, Verrückt, Shi No Numa, Der Riese, Kino der Toten, \"Five\", Ascension, Shangri-La and Moon, ported to Black Ops II as a Plutonium mod. It needs the full game with all DLC.\n\nInstalled with the mod's own installer: every file is checked against the release's SHA-256, and any game file it replaces is backed up.\n\nTo play it: in the game, Mods → dlc5.")
                }
                Text(statusText).font(.system(size: 11)).opacity(0.75)
            }
            .foregroundStyle(.white)
            Spacer()
            HStack(spacing: 8) {
                if state.zdInstalled == nil {
                    Button("Install…") { confirmInstall = true }
                } else {
                    if let l = state.zdLatest, l != state.zdInstalled { Button("Update to \(l)…") { confirmInstall = true } }
                    Button("Check files") { state.zombiesDeclassified("verify") }
                    Button("Remove…") { confirmRemove = true }
                }
            }
            .disabled(state.progress != nil || state.running != nil)
        }
        .padding(14)
        .frame(maxWidth: fullWidth ? .infinity : 620, alignment: .leading)
        .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Install Zombies Declassified?", isPresented: $confirmInstall) {
            Button("Install") { state.zombiesDeclassified("install") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Downloads about 9 GB from the mod's GitHub release (stopped downloads resume where they left off) into Black Ops II's sound folder and Plutonium's mods folder.")
        }
        .confirmationDialog("Remove Zombies Declassified?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { state.zombiesDeclassified("remove") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Moves the mod's files to the Trash and puts back any game file it had replaced.")
        }
        .task { state.refreshZD() }
    }

    private var statusText: String {
        if let v = state.zdInstalled { return "Installed (\(v)): BO1 and World at War zombies maps in Black Ops II" }
        return "BO1 and World at War zombies maps in Black Ops II · about 9 GB"
    }
}

struct BotWarfareCard: View {
    @EnvironmentObject var state: AppState
    let game: Game
    @State private var confirmInstall = false
    @State private var confirmRemove = false

    private static let cod4Maps: [(id: String, name: String)] = [
        ("mp_crash", "Crash"),
        ("mp_shipment", "Shipment"),
        ("mp_killhouse", "Killhouse"),
        ("mp_crossfire", "Crossfire"),
        ("mp_strike", "Strike"),
        ("mp_backlot", "Backlot"),
        ("mp_vacant", "Vacant"),
        ("mp_overgrown", "Overgrown"),
        ("mp_broadcast", "Broadcast"),
        ("mp_convoy", "Ambush"),
        ("mp_bloc", "Bloc"),
        ("mp_bog", "Bog"),
        ("mp_carentan", "Chinatown"),
        ("mp_countdown", "Countdown"),
        ("mp_creek", "Creek"),
        ("mp_citystreets", "District"),
        ("mp_farm", "Downpour"),
        ("mp_pipeline", "Pipeline"),
        ("mp_showdown", "Showdown"),
        ("mp_cargoship", "Wet Work"),
    ]
    private static let cod4Modes: [(id: String, name: String)] = [
        ("war", "Team Deathmatch"),
        ("dm", "Free-for-All"),
        ("dom", "Domination"),
        ("sd", "Search & Destroy"),
        ("koth", "Headquarters"),
        ("sab", "Sabotage"),
    ]

    private var installed: String? { state.bwInstalled(for: game) }
    private var latest: String? { state.bwLatest(for: game) }
    private var isCod4x: Bool { game == .cod4x }
    private var selectedMapName: String {
        Self.cod4Maps.first { $0.id == state.cod4xBotsMap }?.name ?? state.cod4xBotsMap
    }
    private var selectedModeName: String {
        Self.cod4Modes.first { $0.id == state.cod4xBotsMode }?.name ?? state.cod4xBotsMode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "cpu.fill").font(.system(size: 22)).foregroundStyle(.white).frame(width: 30)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Bot Warfare").font(.system(size: 14, weight: .bold))
                        InfoButton(text: infoText)
                    }
                    Text(statusText).font(.system(size: 11)).opacity(0.75)
                }
                .foregroundStyle(.white)
                Spacer()
                HStack(spacing: 8) {
                    if installed == nil {
                        Button("Install…") { confirmInstall = true }
                    } else {
                        if let l = latest, l != installed { Button("Update to \(l)…") { confirmInstall = true } }
                        Button("Play with Bots") {
                            state.play(game, mode: PlayMode(id: "bots", title: "Play with Bots", symbol: "cpu.fill"))
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Remove…") { confirmRemove = true }
                    }
                }
                .disabled(state.progress != nil || state.running != nil)
            }
            if isCod4x && installed != nil {
                HStack(spacing: 10) {
                    Spacer().frame(width: 34)
                    Menu {
                        ForEach(Self.cod4Maps, id: \.id) { m in
                            Button {
                                state.setCod4xBotsMap(m.id)
                            } label: {
                                if state.cod4xBotsMap == m.id { Label(m.name, systemImage: "checkmark") }
                                else { Text(m.name) }
                            }
                        }
                    } label: {
                        Label("Map: \(selectedMapName)", systemImage: "map")
                    }
                    .fixedSize()
                    Menu {
                        ForEach(Self.cod4Modes, id: \.id) { m in
                            Button {
                                state.setCod4xBotsMode(m.id)
                            } label: {
                                if state.cod4xBotsMode == m.id { Label(m.name, systemImage: "checkmark") }
                                else { Text(m.name) }
                            }
                        }
                    } label: {
                        Label(selectedModeName, systemImage: "flag.2.crossed")
                    }
                    .fixedSize()
                    Spacer()
                }
                .disabled(state.progress != nil || state.running != nil)
            }
        }
        .padding(14)
        .frame(maxWidth: 620, alignment: .leading)
        .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("Install Bot Warfare for \(game.client)?", isPresented: $confirmInstall) {
            Button("Install") { state.botWarfare("install", for: game) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(installMessage)
        }
        .confirmationDialog("Remove Bot Warfare?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { state.botWarfare("remove", for: game) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Moves Bot Warfare's files to the Trash. Your game files are not touched.")
        }
        .task(id: state.refreshToken) { state.refreshBotWarfare(for: game) }
    }

    private var statusText: String {
        if let v = installed {
            return isCod4x
                ? "Installed (\(v)): local bot server · Bot menu: both Grenade keys · Change map: Esc → Call Vote"
                : "Installed (\(v)): Combat Training AI bots for Private Match · Menu: press 5 (WASD / Space)"
        }
        return isCod4x
            ? "Combat Training AI bots for Call of Duty 4 (local CoD4x server) · about 8.5 MB"
            : "Combat Training AI bots for Modern Warfare 2 (Private Match & Mods) · about 2.5 MB"
    }

    private var installMessage: String {
        isCod4x
            ? "Downloads IW3 Bot Warfare and the official CoD4x local server (about 8.5 MB total, SHA-256 verified) into Siliconium's mods folder. Steam's files are never touched."
            : "Downloads IW4 Bot Warfare (about 2.5 MB, SHA-256 verified) into your IW4X folder's mods/mp_bots folder. Your game files are never modified."
    }

    private var infoText: String {
        if isCod4x {
            return "IW3 Bot Warfare by ineedbots (github.com/ineedbots/iw3_bot_warfare) adds full Combat Training AI bots to Call of Duty 4 Multiplayer: objectives, killstreaks, classes, waypoints for every map, and an in-game bot menu.\n\nPick a starting map and mode right on the card before pressing Play with Bots. While playing, you can switch maps or gametypes live via Esc → Call Vote, or in the console (~): /rcon login bots followed by /rcon map mp_shipment.\n\nIn-game bot menu: press Primary Grenade + Secondary Grenade together (ADS/Fire to navigate, Melee to select)."
        }
        return "IW4 Bot Warfare by ineedbots (github.com/ineedbots/iw4_bot_warfare) adds full Combat Training AI bots to Modern Warfare 2 (IW4X): objectives, killstreaks, custom classes, waypoints for stock and custom maps, and an in-game bot menu.\n\nDownloaded from GitHub and verified against its SHA-256 into mods/mp_bots without touching any game files.\n\nPress Play with Bots to launch IW4X with the mod already loaded (or choose Mods → mp_bots → Launch from the main menu), then start a Private Match. In-game bot menu: press 5 (Action Slot 2), WASD to navigate, Space to select."
    }
}

struct SetupChecklist: View {
    @EnvironmentObject var state: AppState
    let game: Game

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
            Check(done: state.rosettaInstalled, title: "Rosetta 2",
                  detail: "Run in Terminal: softwareupdate --install-rosetta --agree-to-license")
            Check(done: state.engineInstalled, title: "Siliconium engine",
                  detail: "Downloads our engine, built from open source, and adds our patches. About 330 MB.") {
                Button("Install") { state.installEngine() }.disabled(state.progress != nil)
            }
            if game == .iw5 {
                Check(done: state.iw5Usable, title: "IW5 - MW3 game folder",
                      detail: state.folderDetail(for: .iw5)) {
                    HStack {
                        Button("Choose…") { state.chooseFolder(for: .iw5) }
                        Button("Requires 32-bit game files") { state.showIW5FilesHelp() }
                    }
                    .disabled(state.progress != nil)
                }
            } else if game == .waw || game == .bo1 || game == .bo2 {
                Check(done: state.folderUsable(for: game), title: "\(game.title) game folder",
                      detail: state.folderDetail(for: game)) {
                    Button("Choose…") { state.chooseFolder(for: game) }
                        .disabled(state.progress != nil || state.running != nil)
                }
            }
            if game == .boiii {
                Check(done: state.folderUsable(for: .boiii), title: "Black Ops III game folder",
                      detail: state.folderDetail(for: .boiii)) {
                    Button("Choose…") { state.chooseFolder(for: .boiii) }
                }
                Check(done: state.prefixReady, title: "Wine prefix",
                      detail: "Where Windows programs keep their settings (shared with Black Ops and Black Ops II).") {
                    Button("Create") { state.createEmptyPrefix() }
                        .disabled(!state.engineInstalled || state.progress != nil)
                }
            } else if game == .cod4x || game == .iw7mod || game == .horizonmw || game == .iw8mod {
                // Steam's prefix is made by Play when missing (launch.sh), without Steam
                Check(done: state.folderUsable(for: game), title: "\(game.title) game folder",
                      detail: state.folderDetail(for: game)) {
                    Button("Choose…") { state.chooseFolder(for: game) }
                }
                if game == .iw7mod && state.engineInstalled {
                    HStack(spacing: 10) {
                        Button { state.openCBLauncher() } label: {
                            Label(state.cbLauncherRunning ? "Show CB Launcher" : "Open CB Launcher", systemImage: "person.2.fill")
                        }
                        .buttonStyle(.bordered).tint(.white)
                        .disabled(state.cbLauncherBusy || state.progress != nil)
                        Button { state.checkCBLauncherUpdates(manual: true) } label: {
                            Label(state.cbLauncherUpdateState == .checking ? "Checking…" : "Check for Updates",
                                  systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.bordered).tint(.white)
                        .disabled(state.cbLauncherBusy || state.cbLauncherUpdateState == .checking)
                    }
                    .padding(.top, 4)
                    .onAppear { state.refreshCBLauncherStatus(autoCheckUpdates: true) }
                    if let note = state.cbLauncherStatusNote {
                        Text(note)
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: 560, alignment: .leading)
                    }
                }
                if game == .iw8mod {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Label("Tested with Modern Warfare (2019) v1.44 and Nebula's IW8-Mod (v1.50+/v1.67 use Ricochet's kernel driver and cannot run on macOS). Setup info is on our Discord.",
                              systemImage: "bubble.left.and.bubble.right")
                            .font(.system(size: 11)).foregroundStyle(.white.opacity(0.8))
                        Button("Open Discord") { state.openDiscord() }
                            .buttonStyle(.link)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.top, 2)
                }
            } else if game == .iw4 {
                Check(done: state.folderUsable(for: .iw4), title: "\(game.title) game folder",
                      detail: state.folderDetail(for: .iw4)) {
                    Button("Choose…") { state.chooseFolder(for: .iw4) }
                }
                Check(done: state.prefixReady, title: "Wine prefix",
                      detail: "Where Windows programs keep their settings (shared with the other games).") {
                    Button("Create") { state.createEmptyPrefix() }
                        .disabled(!state.engineInstalled || state.progress != nil)
                }
            } else {
                Check(done: state.plutoniumSignedIn,
                      title: state.plutoniumInstalled ? "Plutonium sign-in" : "Plutonium setup",
                      detail: state.plutoniumSignedIn
                          ? "Signed in. Every Plutonium game uses this session."
                          : (state.plutoniumInstalled
                              ? "Plutonium is installed, but signed out. Open it to sign back in — Siliconium closes it automatically when you are in."
                              : "Sign in once in Plutonium. Siliconium closes it after sign-in and links this game folder.")) {
                    HStack {
                        if !state.prefixReady {
                            Button("Import…") { state.choosePrefixToImport() }
                                .disabled(!state.engineInstalled || state.progress != nil || state.running != nil)
                        }
                        Button(state.plutoniumInstalled ? "Sign in" : "Install") { state.setupPlutonium(game) }
                            .disabled(!state.engineInstalled || !state.folderUsable(for: game) ||
                                      state.progress != nil || state.running != nil)
                    }
                }
            }
        }
        .padding(20)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }
}

struct Check<Accessory: View>: View {
    let done: Bool
    let title: String
    let detail: String
    @ViewBuilder var accessory: () -> Accessory

    init(done: Bool, title: String, detail: String, @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() }) {
        self.done = done; self.title = title; self.detail = detail; self.accessory = accessory
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(done ? .green : .white.opacity(0.6))
                .font(.system(size: 18))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if !done { Text(detail).font(.system(size: 11)).opacity(0.7) }
            }
            .foregroundStyle(.white)
            Spacer()
            if !done { accessory() }
        }
    }
}

struct BO3View: View {
    @EnvironmentObject var state: AppState
    @State private var confirmInstall = false
    @State private var confirmSpoof = false
    @State private var confirmRemove = false

    static let spoofRisks = "Ranked spoofing (T7Patch's SPOOF_RANKED, part of BO3MacFix) makes the game treat community and modded matches as ranked, so the XP and rank you earn there count.\n\nRisks:\n• It modifies your original Steam stats for Black Ops III: your real rank, XP and stats change, also for Steam's official matchmaking, and the changes can't be undone.\n• Community servers that hand out ranks (some set you to max prestige or level 1000) then write them to your real profile too. With spoofing off, modded matches keep their stats in a separate profile that the game resets.\n• The BO3MacFix authors warn that it can get your account banned.\n\nUse it at your own risk. It is off unless you turn it on."

    private var spoofToggle: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { state.bo3SpoofRanked },
                                 set: { on in if on { confirmSpoof = true } else { state.setBO3SpoofRanked(false) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ranked spoofing (optional)").font(.system(size: 13, weight: .semibold))
                    Text("XP counts on community servers. Modifies your Steam stats; ban risk.")
                        .font(.system(size: 11)).opacity(0.75)
                }
            }
            .toggleStyle(.switch)
            InfoButton(text: Self.spoofRisks)
        }
        .foregroundStyle(.white)
        .alert("Turn on ranked spoofing?", isPresented: $confirmSpoof) {
            Button("Turn on", role: .destructive) { state.setBO3SpoofRanked(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(Self.spoofRisks)
        }
    }

    var body: some View {
        Group {
            if state.bo3Installed { installed } else { setup }
        }
        .confirmationDialog(state.bo3Installed ? "Update BO3 Mac Client?" : "Install BO3 Mac Client?",
                            isPresented: $confirmInstall) {
            Button(state.bo3Installed ? "Update" : "Install") { state.installBO3() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Installs BO3 Mac Client, which comes with Siliconium: BO3MacFix goes into your Black Ops III from Steam (Steam's launcher is kept as a backup), and its server browser opens when it is done.")
        }
        .task { state.refreshBO3() }
    }

    // Ready to play
    private var installed: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                BigButton(title: "Community Servers", symbol: "server.rack", primary: true) { state.openBO3() }
                    .disabled(state.progress != nil)
                BigButton(title: "Play on Steam", symbol: "gamecontroller.fill") { state.playBO3OnSteam() }
                    .disabled(state.progress != nil)
                BigButton(title: updateAvailable ? "Update" : "Reinstall", symbol: "arrow.down.circle") { confirmInstall = true }
                    .disabled(state.progress != nil || state.bo3GameState != "ready")
            }
            HStack(spacing: 10) {
                Menu {
                    let serversTarget = LaunchTarget(source: .bo3mac, gameId: "bo3", modeId: "servers")
                    let steamTarget = LaunchTarget(source: .bo3mac, gameId: "bo3", modeId: "steam")
                    Menu("Create App Shortcut…") {
                        Button("Community Servers") { ShortcutCreator.promptCreateApp(for: serversTarget, state: state) }
                        Button("Play on Steam") { ShortcutCreator.promptCreateApp(for: steamTarget, state: state) }
                    }
                    Menu("Copy Launch Link") {
                        Button("Community Servers") { ShortcutCreator.copyLink(for: serversTarget, state: state) }
                        Button("Play on Steam") { ShortcutCreator.copyLink(for: steamTarget, state: state) }
                    }
                } label: {
                    Label("Shortcut", systemImage: "arrow.up.forward.app")
                }
                .fixedSize()
                .help("Create a standalone macOS .app shortcut or copy a siliconium:// link")
            }
            Text(versionText).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
            spoofToggle
                .padding(12)
                .frame(maxWidth: 560, alignment: .leading)
                .background(.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 6) {
                Label("Community Servers opens the server list: type your player name, pick a server and press Join. It starts the game through Steam and connects you.", systemImage: "1.circle")
                Label("Play on Steam starts Black Ops III normally, for Steam's own matchmaking. BO3MacFix's fixes apply there too.", systemImage: "2.circle")
            }
            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.85))
            .frame(maxWidth: 560, alignment: .leading)
            Button { confirmRemove = true } label: {
                Label("Remove BO3 Mac Client…", systemImage: "trash").font(.system(size: 11, weight: .medium))
            }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.75))
                .disabled(state.progress != nil)
                .confirmationDialog("Remove BO3 Mac Client?", isPresented: $confirmRemove) {
                    Button("Remove", role: .destructive) { state.removeSetup("bo3") }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Puts Steam's own launcher back into Black Ops III and moves BO3MacFix and the server browser to the Trash. Your identity key (rank and VIP on community servers) is kept and comes back with the next install. The game itself is not touched.")
                }
        }
    }

    // Not installed yet
    private var setup: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Set up").font(.system(size: 18, weight: .bold)).foregroundStyle(.white)
            Check(done: state.steamInstalled, title: "Steam",
                  detail: "Install Steam from store.steampowered.com and sign in.")
            Check(done: state.bo3GameState == "ready", title: "Black Ops III (Steam version)",
                  detail: state.bo3GameState == "downloading"
                      ? "Black Ops III is still downloading in Steam. Come back when it has finished, open it once and close it."
                      : "Install Call of Duty: Black Ops III in Steam, open it once and close it.") {
                Button("Open Steam") { NSWorkspace.shared.open(URL(string: "steam://nav/games/details/311210")!) }
            }
            Check(done: false, title: "BO3 Mac Client",
                  detail: "BO3MacFix (T7Patch fixes, audio and stutter fixes, community servers) goes into the game, and the server browser opens.") {
                Button("Install") { confirmInstall = true }
                    .disabled(state.bo3GameState != "ready" || state.progress != nil)
            }
            Divider().overlay(.white.opacity(0.2))
            spoofToggle
            if let g = state.bo3["game"], !g.isEmpty {
                Text(g).font(.system(size: 10)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(20)
        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    private var updateAvailable: Bool {
        guard let l = state.bo3Latest, let v = state.bo3Version else { return false }
        return l != v
    }
    private var versionText: String {
        let installed = state.bo3Version ?? "not installed"
        if let l = state.bo3Latest, l != installed { return "BO3 Mac Client \(installed) · update available: \(l)" }
        return "BO3 Mac Client \(installed) · up to date"
    }
}


// MARK: - Steam Library

/// Steam for Windows in its own prefix: sign in once, download the games
/// there. Steam runs them from its own (original) files.
struct SteamLibraryView: View {
    @EnvironmentObject var state: AppState
    @State private var showStorageSheet = false

    private var steamInstalled: Bool { state.steamCampaign["steam"] == "installed" }
    private var signedIn: Bool { state.steamCampaign["signedin"] == "yes" }

    @ViewBuilder private var quitSteamButton: some View {
        if state.steamCampaign["running"] == "yes" {
            Button("Quit Steam") { state.quitSteam() }
                .disabled(!state.canQuitSteam)
                .help("Ask Steam for Windows to exit. Downloads pause until Steam reopens.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !(state.engineInstalled && steamInstalled && signedIn) {
                VStack(alignment: .leading, spacing: 14) {
                    Check(done: state.engineInstalled, title: "Siliconium engine",
                          detail: "Downloads our engine, built from open source, and adds our patches. About 330 MB.") {
                        Button("Install") { state.installEngine() }.disabled(state.progress != nil)
                    }
                    Check(done: steamInstalled, title: "Steam for Windows",
                          detail: "Downloads Valve's Steam installer and installs it in its own Wine prefix, apart from the other games.") {
                        Button("Install Steam") { state.setupSteam() }
                            .disabled(!state.engineInstalled || state.progress != nil)
                    }
                    Check(done: signedIn, title: "Signed in to Steam",
                          detail: "Sign in with your Steam account and tick Remember me, so Siliconium can open Steam in the background.") {
                        HStack {
                            Button("Open Steam") { state.openSteamLibrary() }.disabled(!steamInstalled)
                            quitSteamButton
                        }
                    }
                }
                .padding(18)
                .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            } else {
                HStack(spacing: 10) {
                    Button { state.openSteamLibrary() } label: {
                        Label("Open Steam", systemImage: "arrow.up.forward.app")
                    }
                    quitSteamButton
                    Button { state.syncSteamOwnership() } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(state.running != nil || state.progress != nil)
                    .help("Re-sync owned games with Steam (use after buying, refunding, or switching Steam accounts)")
                    Button {
                        state.refreshSteamStorage()
                        showStorageSheet = true
                    } label: {
                        Label("External Drives…", systemImage: "externaldrive")
                    }
                    .help("Install or detect Steam games on an external SSD or another folder")
                    if SteamTitle.catalog.contains(where: {
                        guard !$0.isBO7Kronos else { return false }
                        let e = state.steamLibrary[$0.id]
                        return (e?.state ?? "missing") == "missing" && e?.owned != false
                    }) {
                        Button { state.downloadAllSteamGames() } label: {
                            Label("Download all", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.progress != nil)
                        .help("Asks Steam to download every game you own here, with its multiplayer, zombies and DLC")
                    }
                    Text("Downloads keep going while Steam is open in the background.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            if !state.disconnectedSteamLibraries.isEmpty {
                let names = state.disconnectedSteamLibraries.map(\.label).joined(separator: ", ")
                HStack(spacing: 10) {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text("External drive disconnected (\(names)): plug it back in to see and play games stored on it.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Manage…") {
                        state.refreshSteamStorage()
                        showStorageSheet = true
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(SteamTitle.catalog) { title in
                        SteamTitleRow(title: title, steamReady: steamInstalled)
                    }
                }
                .padding(.bottom, 32)   // the last row can scroll clear of the edge
            }
        }
        .sheet(isPresented: $showStorageSheet) {
            SteamStorageSheet(close: { showStorageSheet = false })
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showBO7DownloadSheet) {
            BO7DownloadSheet()
                .environmentObject(state)
        }
        .sheet(isPresented: $state.showBO7GPTK4Sheet) {
            BO7GPTK4SetupSheet()
                .environmentObject(state)
        }
        .task {
            // Steam's downloads move on their own: poll faster (2s) while downloading so
            // Siliconium's inline progress bar updates smoothly, and 5s while idle.
            while !Task.isCancelled {
                // A refresh starts separate storage, drive, status, library
                // and BO7 probes. Keep downloads running and defer these
                // background probes until the player returns to the app.
                if NSApp.isActive || (state.running == nil && !state.bo2SessionActive) {
                    state.refreshSteamLibrary()
                }
                let activeDownload = !state.steamDownloadLaunching.isEmpty ||
                    state.steamLibrary.values.contains { $0.state == "downloading" }
                try? await Task.sleep(for: .seconds(activeDownload ? 2 : 5))
            }
        }
    }
}

struct SteamTitleRow: View {
    @EnvironmentObject var state: AppState
    let title: SteamTitle
    let steamReady: Bool
    @State private var showModInfo = false
    @State private var showBO3InstallNotice = false
    @State private var isGPTKDropTargeted = false
    @AppStorage("bo7GPTK4TrashDMG") private var bo7GPTK4TrashDMG: Bool = true

    private var entry: AppState.SteamEntry? { state.steamLibrary[title.id] }
    private var isLaunchingDownload: Bool { state.steamDownloadLaunching.contains(title.id) }
    private var isCancellingDownload: Bool { state.steamDownloadCancelling.contains(title.id) }
    private var gameState: String {
        if title.isBO7Kronos {
            if state.bo7Download != nil { return "downloading" }
            return state.bo7Status.installed ? "installed" : "missing"
        }
        return entry?.state ?? "missing"
    }
    private var resolvedFolder: String {
        title.isBO7Kronos ? state.bo7Status.folder : (entry?.folder ?? "")
    }
    private var notOwned: Bool { !title.isBO7Kronos && gameState == "missing" && entry?.owned == false }

    var body: some View {
        // The details and the buttons side by side, or the buttons under the
        // details when the window is too narrow for both (SteamRowLayout)
        SteamRowLayout(spacing: 14) {
            SteamTile(title: title, size: 44).opacity(notOwned ? 0.55 : 1)
            details
            HStack(spacing: 14) { actions }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isGPTKDropTargeted && title.isBO7Kronos ? Color.orange.opacity(0.16) : Color.white.opacity(notOwned ? 0.03 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isGPTKDropTargeted && title.isBO7Kronos ? Color.orange : Color.clear,
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])
                )
        )
        .onDrop(of: [.fileURL], isTargeted: $isGPTKDropTargeted) { providers in
            guard title.isBO7Kronos, !state.bo7GPTK4Importing else { return false }
            guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
                return false
            }
            let trashFlag = bo7GPTK4TrashDMG
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else if let str = item as? String {
                    url = URL(string: str)
                } else {
                    url = nil
                }
                guard let url else { return }
                let ext = url.pathExtension.lowercased()
                guard ext == "dmg" || ext == "framework" else { return }
                Task { @MainActor in
                    state.showBO7GPTK4Sheet = true
                    state.importBO7GPTK4(url: url, trashAfterImport: trashFlag)
                }
            }
            return true
        }
        .alert("Finish installing Black Ops III", isPresented: $showBO3InstallNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Wait for Steam to finish downloading Black Ops III, then select T7 Patch.")
        }
    }

    private var details: some View {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title.title).font(.system(size: 14, weight: .semibold)).opacity(notOwned ? 0.7 : 1)
                    Text(title.year).font(.system(size: 11).monospacedDigit()).opacity(0.5)
                    if title.isBO7Kronos {
                        let hasGPTK = state.bo7Status.gptk4Installed
                        Text(hasGPTK ? "Native · GPTK 4" : "GPTK 4 required")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(hasGPTK ? Color.green : Color.orange)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background((hasGPTK ? Color.green : Color.orange).opacity(0.22), in: Capsule())
                            .help(hasGPTK
                                  ? "Runs natively on Rosetta 2 + Wine 11.0 + Apple GPTK 4 (Metal 3 + MetalFX) + Bridgeplay 2x Frame Generation"
                                  : "Requires Apple Game Porting Toolkit 4 (D3DMetal 4) imported from your Apple Developer .dmg")
                    }
                    if entry?.owned == false && !title.isBO7Kronos {
                        Text("Not owned")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.white.opacity(0.10), in: Capsule())
                            .help("This game was not found in your signed-in Steam account's library")
                    }
                }
                HStack(spacing: 5) {
                    if isLaunchingDownload || isCancellingDownload || gameState == "downloading" {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .frame(width: 10, height: 10)
                    } else {
                        Circle().fill(dotColor).frame(width: 6, height: 6)
                    }
                    Text(statusText).font(.system(size: 11)).opacity(isLaunchingDownload || isCancellingDownload || gameState == "downloading" ? 0.9 : 0.65)
                    if gameState == "installed",
                       !resolvedFolder.isEmpty,
                       let driveName = state.steamStorageLabel(for: resolvedFolder) {
                        HStack(spacing: 3) {
                            Image(systemName: "externaldrive.fill").font(.system(size: 8.5))
                            Text(driveName).font(.system(size: 10, weight: .medium)).lineLimit(1)
                        }
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(.white.opacity(0.10), in: Capsule())
                        .help("Installed on external drive \"\(driveName)\"")
                    }
                }
                // Live inline download progress bar (BO7 Kronos DepotDownloader OR Steam appmanifest progress)
                if title.isBO7Kronos, let dl = state.bo7Download {
                    let depotPct = dl.displayDepotPercent
                    VStack(alignment: .leading, spacing: 3) {
                        if dl.depotTotal > 0 && depotPct > 0 {
                            ProgressView(value: depotPct, total: 100)
                                .progressViewStyle(.linear)
                                .tint(Color(red: 0.96, green: 0.48, blue: 0.16))
                                .frame(maxWidth: 280)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(Color(red: 0.96, green: 0.48, blue: 0.16))
                                .frame(maxWidth: 280)
                        }
                        Text(state.bo7AuthPrompt != nil ? "Waiting for Steam sign-in — click Show Progress… to continue" : dl.currentFile)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .padding(.top, 2)
                } else if !title.isBO7Kronos && gameState == "downloading" {
                    VStack(alignment: .leading, spacing: 2) {
                        if let frac = entry?.downloadFraction {
                            ProgressView(value: frac, total: 1.0)
                                .progressViewStyle(.linear)
                                .tint(Color(red: 0.35, green: 0.75, blue: 1.0))
                                .frame(maxWidth: 260)
                        } else {
                            ProgressView()
                                .progressViewStyle(.linear)
                                .tint(Color(red: 0.35, green: 0.75, blue: 1.0))
                                .frame(maxWidth: 260)
                        }
                    }
                    .padding(.top, 2)
                }
                if title.isBO7Kronos {
                    let bo7Parts = state.bo7Status.orderedParts
                    let activePack = state.bo7Download?.packId
                    HStack(spacing: 5) {
                        ForEach(bo7Parts, id: \.name) { part in
                            let partState: String = {
                                if let activePack,
                                   activePack == "everything" || activePack.caseInsensitiveCompare(part.name) == .orderedSame,
                                   part.state != "installed" {
                                    return "downloading"
                                }
                                return part.state
                            }()
                            PartChip(name: part.name, state: partState)
                        }
                        if !state.bo7Status.installedLanguages.isEmpty {
                            Text("+\(state.bo7Status.installedLanguages.count) Lang")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color(red: 0.76, green: 0.70, blue: 1).opacity(0.25), in: Capsule())
                                .help("Extra language packs downloaded via Kronos Depot Downloader")
                        }
                        Button {
                            state.refreshBO7Status()
                            state.showBO7GPTK4Sheet = true
                        } label: {
                            let hasGPTK = state.bo7Status.gptk4Installed
                            HStack(spacing: 3) {
                                Image(systemName: hasGPTK ? "bolt.shield.fill" : "plus.circle.fill")
                                    .font(.system(size: 8.5))
                                Text(hasGPTK ? "GPTK 4" : "Setup GPTK 4")
                                    .font(.system(size: 10, weight: .semibold))
                                    .lineLimit(1).fixedSize()
                            }
                            .foregroundStyle(hasGPTK ? Color.green : Color.orange)
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background((hasGPTK ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help(state.bo7Status.gptk4Installed
                              ? "Apple GPTK 4 ready (\(state.bo7Status.gptk4Version)). Click to manage or update from a newer Apple .dmg."
                              : "Import Apple Game Porting Toolkit 4 (D3DMetal 4) from your Apple Developer .dmg to run Black Ops 7.")
                    }
                    .padding(.top, 2)
                } else if let parts = entry?.parts, parts.count > 1 || (entry?.dlc ?? 0) > 0 {
                    HStack(spacing: 5) {
                        if parts.count > 1 {
                            ForEach(parts, id: \.name) { part in PartChip(name: part.name, state: part.state) }
                        }
                        if let dlc = entry?.dlc, dlc > 0 {
                            Text("+\(dlc) DLC")
                                .font(.system(size: 10, weight: .semibold))
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color(red: 0.76, green: 0.70, blue: 1).opacity(0.25), in: Capsule())
                                .help("DLC you own (map packs and more), downloaded by Steam with the game")
                        }
                    }
                    .padding(.top, 2)
                }
                if gameState == "installed", let note = title.note {
                    Text(note).font(.system(size: 10)).opacity(0.5)
                }
                if gameState == "installed", let avoid = title.avoid {
                    Label(avoid, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if gameState == "installed",
                   let folderPath = entry?.folder, !folderPath.isEmpty,
                   let modId = state.steamMod(title)?.id,
                   (modId == "iwpad" || modId == "mw2enhanced_iwpad" || modId == "cod1plus_iwpad"),
                   let iwPadWarn = AppState.iwPadIncompatibilityMessage(for: title.id, in: URL(fileURLWithPath: folderPath)) {
                    Label(iwPadWarn, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if gameState == "installed", let known = title.known {
                    Label(known, systemImage: "info.circle")
                        .font(.system(size: 10))
                        .opacity(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(.white)
    }

    @ViewBuilder private var actions: some View {
            if title.isBO7Kronos {
                bo7Actions
            } else {
                standardSteamActions
            }
    }

    @ViewBuilder private var bo7Actions: some View {
        switch gameState {
        case "downloading":
            Button("Cancel", role: .destructive) {
                state.cancelBO7Download()
            }
            .help("Cancel the current Black Ops 7 Depot Downloader transfer (already-verified depots are kept)")
            Button {
                state.showBO7DownloadSheet = true
            } label: {
                Label(state.bo7AuthPrompt != nil ? "Sign In…" : "Show Progress…",
                      systemImage: state.bo7AuthPrompt != nil ? "qrcode.viewfinder" : "arrow.down.circle")
            }
            .buttonStyle(.borderedProminent)
        case "installed":
            if !state.bo7Status.everythingInstalled {
                Button("Download more…") {
                    state.refreshBO7Status()
                    state.showBO7DownloadSheet = true
                }
                .help("Download additional Black Ops 7 packs (Campaign, Multiplayer, Zombies, Warzone) or Extra Languages via Kronos Depot Downloader")
                .disabled(state.running != nil || state.progress != nil)
            }
            if !state.bo7Status.gptk4Installed {
                Button {
                    state.refreshBO7Status()
                    state.showBO7GPTK4Sheet = true
                } label: {
                    Label("Import GPTK 4…", systemImage: "shippingbox.and.arrow.backward.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(state.running != nil || state.progress != nil)
                .help("Import Apple Game Porting Toolkit 4 (D3DMetal 4) from your Apple Developer .dmg to run Black Ops 7")
            } else {
                Button {
                    state.playBO7Kronos()
                } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.running != nil || state.progress != nil)
                .help("Launches Black Ops 7 via Native Rosetta 2 + Wine 11.0 + Apple GPTK 4 + Bridgeplay 2x Frame Generation, restoring your HiDPI desktop on exit")
            }
            Button {
                state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: false, folderPath: resolvedFolder)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.bordered)
            .help("Black Ops 7 settings (Bridgeplay 2x Frame Generation, MetalFX, Metal HUD)")
            Menu {
                Button("Apple GPTK 4 (D3DMetal 4)…") {
                    state.refreshBO7Status()
                    state.showBO7GPTK4Sheet = true
                }
                Button("Settings…") {
                    state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: false, folderPath: resolvedFolder)
                }
                Button(state.bo7Status.everythingInstalled ? "Extra Languages / Verify…" : "Download more packs…") {
                    state.refreshBO7Status()
                    state.showBO7DownloadSheet = true
                }
                Divider()
                let target = LaunchTarget(source: .steam, gameId: "bo7", modeId: "kronos")
                Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                Divider()
                if !resolvedFolder.isEmpty {
                    Button("Show the game's folder") { NSWorkspace.shared.open(URL(fileURLWithPath: resolvedFolder)) }
                }
                Button("Locate another BO7 folder…") { state.locateBO7Folder() }
                Button("Reset BO7 Wine prefix…") { state.resetBO7Runtime() }
                if steamReady {
                    Divider()
                    Button("Store page") { state.openSteamStore(title.id) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        default:
            Button {
                state.refreshBO7Status()
                state.showBO7DownloadSheet = true
            } label: {
                Label("Download", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .help("Choose Everything, Zombies, Multiplayer, Campaign, Warzone, or Extra Languages via Kronos Depot Downloader")
            Menu {
                Button("Locate existing BO7 folder…") { state.locateBO7Folder() }
                if steamReady {
                    Button("Store page") { state.openSteamStore(title.id) }
                }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
    }

    @ViewBuilder private var standardSteamActions: some View {
            // Keep T7 discoverable during download so we can explain the first launch.
            if title.id == "bo3" && gameState != "installed" && !notOwned { modPicker }
            switch gameState {
            case "installed":
                if entry?.parts.contains(where: { $0.state == "missing" }) == true {
                    if isLaunchingDownload {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Opening Steam…").font(.system(size: 11.5))
                            }
                            .foregroundStyle(.white.opacity(0.8))
                            Button("Cancel", role: .destructive) { state.cancelSteamDownload(title.id) }
                                .controlSize(.small)
                        }
                    } else {
                        Button("Download the rest") { state.downloadSteamGame(title.id) }
                            .help("Downloads the parts not in Steam yet (if your account owns them)")
                            .disabled(state.progress != nil)
                    }
                }
                if !title.mods.isEmpty { modPicker }
                let chosenFix = state.steamMod(title)?.id
                let firstPlayable = title.modes.first {
                    !isModeMissing($0) && SteamTitle.modeRestriction(title.id, $0.id, fix: chosenFix) == nil
                }
                ForEach(title.modes) { mode in
                    let restriction = SteamTitle.modeRestriction(title.id, mode.id, fix: chosenFix)
                    let partMissing = isModeMissing(mode)
                    let prominent = mode.id == firstPlayable?.id
                    let disabled = restriction != nil || partMissing || state.running != nil || state.progress != nil
                    let helpText = restriction ?? (partMissing ? "\(mode.title) is not downloaded in Steam yet. Press Download the rest to install it." : "")
                    if prominent {
                        Button { playSteamMode(mode) } label: { Label(mode.title, systemImage: mode.symbol) }
                            .buttonStyle(.borderedProminent)
                            .disabled(disabled)
                            .help(helpText)
                    } else {
                        Button { playSteamMode(mode) } label: { Label(mode.title, systemImage: mode.symbol) }
                            .disabled(disabled)
                            .help(helpText)
                    }
                }
                if title.workshop {
                    Button { state.openSteamWorkshop(title.id) } label: { Label("Workshop", systemImage: "puzzlepiece.extension") }
                        .help("The game's Steam Workshop: mods and maps. Steam downloads what you subscribe to; the game lists it in its Mods menu.")
                }
                if title.tools != nil { toolsButton }
                if let label = title.linkedButton, let game = title.linked, let folder = entry?.folder, !folder.isEmpty {
                    let linkedNeedsMP = title.id == "mwr" && entry?.parts.first(where: { $0.name == "Multiplayer" })?.state == "missing"
                    Button { state.openInLinkedGame(game, folder) } label: { Label(label, systemImage: game.symbol) }
                        .help(linkedNeedsMP
                              ? "Download Multiplayer (Download the rest) to play with \(game.client)."
                              : "Opens the \(game.title) tab (\(game.client)'s client). With no game folder of its own it uses this Steam download.")
                        .disabled(linkedNeedsMP || state.running != nil || state.progress != nil)
                }
                Button {
                    state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: false, folderPath: entry?.folder)
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .help("\(title.title) settings (frame-rate cap and patches)")
                Menu {
                    Button("Settings…") {
                        state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: false, folderPath: entry?.folder)
                    }
                    let readyModes = title.modes.filter {
                        !isModeMissing($0) && SteamTitle.modeRestriction(title.id, $0.id, fix: state.steamMod(title)?.id) == nil
                    }
                    let activeMod = state.steamMod(title)
                    if !readyModes.isEmpty {
                        Divider()
                        if readyModes.count == 1 && toolsState != "installed" {
                            let mode = readyModes[0]
                            let modeFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: mode.id, titleId: title.id) ? $0.id : nil }
                            let target = LaunchTarget(source: .steam, gameId: title.id, modeId: mode.id, fixOverride: modeFix)
                            Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                            Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                        } else {
                            Menu("Create App Shortcut…") {
                                ForEach(readyModes) { mode in
                                    let modeFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: mode.id, titleId: title.id) ? $0 : nil }
                                    let target = LaunchTarget(source: .steam, gameId: title.id, modeId: mode.id, fixOverride: modeFix?.id)
                                    let label = modeFix.map { "\(mode.title) (\($0.title))" } ?? mode.title
                                    Button(label) { ShortcutCreator.promptCreateApp(for: target, state: state) }
                                }
                                if toolsState == "installed" {
                                    Button("Mod Tools") {
                                        ShortcutCreator.promptCreateApp(for: LaunchTarget(source: .steam, gameId: title.id, modeId: "modtools"), state: state)
                                    }
                                }
                            }
                            Menu("Copy Launch Link") {
                                ForEach(readyModes) { mode in
                                    let modeFix = activeMod.flatMap { LaunchTarget.fixApplies($0, toMode: mode.id, titleId: title.id) ? $0 : nil }
                                    let target = LaunchTarget(source: .steam, gameId: title.id, modeId: mode.id, fixOverride: modeFix?.id)
                                    let label = modeFix.map { "\(mode.title) (\($0.title))" } ?? mode.title
                                    Button(label) { ShortcutCreator.copyLink(for: target, state: state) }
                                }
                                if toolsState == "installed" {
                                    Button("Mod Tools") {
                                        ShortcutCreator.copyLink(for: LaunchTarget(source: .steam, gameId: title.id, modeId: "modtools"), state: state)
                                    }
                                }
                            }
                        }
                        Divider()
                    }
                    if let f = entry?.folder, !f.isEmpty {
                        Button("Show the game's folder") { NSWorkspace.shared.open(URL(fileURLWithPath: f)) }
                    }
                    if let game = title.linked, let folder = entry?.folder, !folder.isEmpty {
                        Button("Use this download in \(game.client) (\(game.title) tab)") { state.useSteamFolder(game, folder) }
                    }
                    if toolsState == "installed" {
                        Button("Show my Mod Tools work (maps and mods)") { state.showBO3ModToolsWork() }
                    }
                    Button("Store page") { state.openSteamStore(title.id) }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            case "downloading":
                if isCancellingDownload {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Cancelling…").font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(.white.opacity(0.85))
                } else {
                    Button("Cancel", role: .destructive) { state.cancelSteamDownload(title.id) }
                        .disabled(state.running != nil || state.progress != nil)
                        .help("Cancels this Steam download and removes its incomplete download cache")
                    Button("Open Steam") { state.openSteamLibrary() }
                }
            default:
                if isLaunchingDownload {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Opening Steam…").font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                        Button("Cancel", role: .destructive) { state.cancelSteamDownload(title.id) }
                            .help("Cancel starting Steam for this download")
                    }
                } else if notOwned {
                    Button { state.openSteamStore(title.id) } label: {
                        Label("View in Store", systemImage: "bag")
                    }
                    .disabled(!steamReady)
                    Menu {
                        Button("Try Download anyway") { state.downloadSteamGame(title.id) }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .disabled(!steamReady || state.progress != nil)
                    .help("If you just bought this game or share it via Steam Family Sharing, reopen Steam or try downloading anyway")
                } else {
                    Button("Store") { state.openSteamStore(title.id) }.disabled(!steamReady)
                    Button("Download") { state.downloadSteamGame(title.id) }
                        .buttonStyle(.borderedProminent)
                        .disabled(!steamReady || state.progress != nil)
                }
            }
    }

    /// The game's Steam tools (Black Ops III: Mod Tools): Download (Steam's
    /// install dialog), then the download's progress in Steam, then Open
    private var toolsState: String { title.tools.flatMap { entry?.tools[$0] } ?? "missing" }
    @ViewBuilder private var toolsButton: some View {
        switch toolsState {
        case "installed":
            Button { state.openBO3ModTools() } label: { Label("Mod Tools", systemImage: "hammer.fill") }
                .help("Opens the Black Ops III Mod Tools launcher (Radiant, the Asset Editor, compile, light, link and run your map). Your maps and mods stay in Siliconium's Mod Tools workspace, never in Steam's folders, and show in Documents › Black Ops III Mod Tools on your Mac (⋯ › Show my Mod Tools work).")
                .disabled(state.running != nil || state.progress != nil)
        case "downloading":
            HStack(spacing: 6) {
                Button("Cancel", role: .destructive) { state.cancelSteamDownload("\(title.id):tool") }
                    .controlSize(.small)
                    .disabled(state.running != nil || state.progress != nil)
                Button { state.openSteamLibrary() } label: { Label("Mod Tools…", systemImage: "arrow.down.circle") }
                    .help("Steam is downloading the Black Ops III Mod Tools: this opens Steam to see its progress.")
            }
        default:
            if state.steamDownloadLaunching.contains("\(title.id):tool") {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Opening Steam…").font(.system(size: 11))
                    Button("Cancel", role: .destructive) { state.cancelSteamDownload("\(title.id):tool") }
                        .controlSize(.small)
                }
                .foregroundStyle(.white.opacity(0.8))
            } else {
                Button { state.downloadSteamTool(title.id) } label: { Label("Mod Tools", systemImage: "hammer") }
                    .help("Downloads Call of Duty: Black Ops III - Mod Tools (Steam app 455130, free with the game) to make your own maps and mods: about 25 GB (28 GB on disk). Steam asks to confirm. Their optional \"Additional Assets\" (about 100 GB) are not downloaded.")
                    .disabled(!steamReady || state.progress != nil)
            }
        }
    }

    // Check both selection and Play. A saved T7 preference can outlive an install.
    private func needsBO3Install(_ mod: SteamTitle.Mod?) -> Bool {
        title.id == "bo3" && mod?.id == "t7patch" && gameState != "installed"
    }

    private func playSteamMode(_ mode: SteamTitle.Mode) {
        if needsBO3Install(state.steamMod(title)) {
            showBO3InstallNotice = true
        } else {
            state.playSteam(title, mode)
        }
    }

    /// The community fix used when this game starts (None: the game as it is),
    /// and what each one does
    @ViewBuilder private var modPicker: some View {
        let chosen = state.steamMod(title)
        HStack(spacing: 4) {
            Menu {
                Button { state.setSteamMod(title, nil) } label: {
                    if chosen == nil { Label("None", systemImage: "checkmark") } else { Text("None") }
                }
                ForEach(title.mods.filter { !$0.opensLinked }) { mod in
                    Button {
                        if needsBO3Install(mod) { showBO3InstallNotice = true }
                        else { state.setSteamMod(title, mod) }
                    } label: {
                        if chosen?.id == mod.id { Label("\(mod.title) (\(mod.parts))", systemImage: "checkmark") }
                        else { Text("\(mod.title) (\(mod.parts))") }
                    }
                }
                if chosen?.id == "t7patch", gameState == "installed" {
                    let local = URL(fileURLWithPath: resolvedFolder).appendingPathComponent("t7patch.conf")
                    let saved = Paths.home.appendingPathComponent("mods/t7patch/t7patch.conf")
                    let settings = !resolvedFolder.isEmpty && FileManager.default.fileExists(atPath: local.path) ? local : saved
                    if FileManager.default.fileExists(atPath: settings.path) {
                        Divider()
                        Button("Show T7 Patch Settings") {
                            NSWorkspace.shared.activateFileViewerSelecting([settings])
                        }
                    }
                }
                let linked = title.mods.filter(\.opensLinked)
                if gameState == "installed", !linked.isEmpty, let game = title.linked, let folder = entry?.folder, !folder.isEmpty {
                    Divider()
                    ForEach(linked) { mod in
                        Button { state.openInLinkedGame(game, folder) } label: { Label(mod.title, systemImage: game.symbol) }
                    }
                }
            } label: {
                Label(chosen?.title ?? "No fix", systemImage: "wrench.and.screwdriver")
            }
            .fixedSize()
            .disabled(state.running != nil || state.progress != nil)
            .help("A community fix used when this game starts. None: the game exactly as Siliconium plays it.")
            Button { showModInfo.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .help("What each fix does")
                .popover(isPresented: $showModInfo, arrowEdge: .bottom) { SteamModInfo(title: title) }
        }
    }

    private var statusText: String {
        if isCancellingDownload {
            return "Cancelling download…"
        }
        if isLaunchingDownload {
            return "Opening Steam…"
        }
        if title.isBO7Kronos {
            if let dl = state.bo7Download {
                let speedSuffix = dl.liveStatsText.map { " · \($0)" } ?? ""
                let depotPct = dl.displayDepotPercent
                if dl.depotTotal > 0 {
                    let pctPart = depotPct > 0 ? String(format: " (%.1f%%)", depotPct) : ""
                    return "Downloading \(dl.packTitle) · Depot \(max(1, dl.depotIndex))/\(dl.depotTotal)\(pctPart)\(speedSuffix)"
                }
                return "Preparing \(dl.packTitle)…\(speedSuffix)"
            }
            if state.bo7Status.installed {
                if state.bo7Status.everythingInstalled {
                    return "Downloaded (All Packs) · Ready for Kronos Launcher"
                }
                let count = state.bo7Status.installedCorePackCount
                return count > 0 ? "Downloaded (\(count)/4 packs) · Ready for Kronos Launcher" : "Linked folder · Ready for Kronos Launcher"
            }
            return "Not downloaded · Kronos Depot Downloader"
        }
        switch gameState {
        case "installed":
            return entry?.owned == false ? "Downloaded · Not in your Steam library" : "Downloaded"
        case "downloading":
            return entry?.downloadProgressText ?? "Downloading in Steam"
        default:
            if notOwned { return "Not in your Steam library" }
            else if entry?.owned == true { return "In your Steam library · Not downloaded" }
            else { return "Not downloaded" }
        }
    }
    private var dotColor: Color {
        switch gameState {
        case "installed": Color(red: 0.30, green: 0.82, blue: 0.48)
        case "downloading": Color(red: 0.35, green: 0.75, blue: 1)
        default: notOwned ? .white.opacity(0.20) : .white.opacity(0.35)
        }
    }

    private func isModeMissing(_ mode: SteamTitle.Mode) -> Bool {
        guard let parts = entry?.parts, parts.count > 1 else { return false }
        let partName: String
        switch mode.id {
        case "sp": partName = "Campaign"
        case "mp": partName = "Multiplayer"
        case "zm": partName = parts.contains(where: { $0.name == "Zombies" }) ? "Zombies" : "Multiplayer"
        default: return false
        }
        return parts.first(where: { $0.name == partName })?.state == "missing"
    }
}

/// Sheet for managing Steam storage libraries and external drives.
struct SteamStorageSheet: View {
    @EnvironmentObject var state: AppState
    let close: () -> Void
    @State private var libraryToRemove: AppState.SteamStorageLibrary? = nil

    private var busy: Bool { state.running != nil || state.progress != nil }

    /// Mounted external drives that do not already have a registered Steam library on them.
    private var unregisteredDrives: [AppState.ExternalDriveInfo] {
        state.externalDrives.filter { drive in
            let mp = drive.mountPoint.hasSuffix("/") ? drive.mountPoint : drive.mountPoint + "/"
            return !state.steamStorage.contains { lib in
                lib.macPath == drive.mountPoint || lib.macPath.hasPrefix(mp)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "externaldrive.fill.badge.plus")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(Color(red: 0.42, green: 0.78, blue: 1.0))
                    .frame(width: 38, height: 38, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Steam Storage & External Drives")
                        .font(.system(size: 18, weight: .bold))
                    Text("Install or detect Steam games on an external SSD. Siliconium maps your drive for Steam automatically.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("STEAM LIBRARIES")
                            .font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                            .foregroundStyle(.secondary)
                        ForEach(state.steamStorage) { lib in
                            libraryRow(lib)
                        }
                    }

                    if !unregisteredDrives.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("CONNECTED EXTERNAL DRIVES")
                                .font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                                .foregroundStyle(.secondary)
                            ForEach(unregisteredDrives) { drive in
                                HStack(alignment: .center, spacing: 10) {
                                    Image(systemName: "externaldrive.fill")
                                        .font(.system(size: 16))
                                        .foregroundStyle(Color(red: 0.42, green: 0.78, blue: 1.0))
                                        .frame(width: 24, height: 24, alignment: .center)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(drive.name).font(.system(size: 13, weight: .semibold))
                                            Text(drive.letter)
                                                .font(.system(size: 10, weight: .semibold).monospaced())
                                                .padding(.horizontal, 5).padding(.vertical, 1)
                                                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                            if !drive.formattedFS.isEmpty {
                                                Text(drive.formattedFS)
                                                    .font(.system(size: 10, weight: .medium))
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Text(drive.freeSpaceText.isEmpty ? drive.mountPoint : "\(drive.freeSpaceText) available · \(drive.mountPoint)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer(minLength: 8)
                                    Button("Add to Steam") {
                                        state.addConnectedDriveToSteam(drive)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                    .disabled(busy)
                                }
                                .padding(10)
                                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.10), lineWidth: 1))
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        storageTipRow(icon: "arrow.down.circle",
                                      text: "When you press Download on any game, Steam's install window lets you pick your external drive from the \"Install to\" dropdown. To make it your default drive, open Steam → Settings → Storage → ⋯ → Make Default.")
                        storageTipRow(icon: "folder.badge.gearshape",
                                      text: "Already have a Windows SteamLibrary folder on an external drive? Click Choose Drive or Folder… and select it — existing Call of Duty installs are detected automatically without re-downloading.")
                        storageTipRow(icon: "info.circle",
                                      text: "Recommended format: APFS (fastest on Mac, and enables zero-extra-space clones for CoD4X, IW7-Mod, Horizon MW and BO3 Mod Tools). exFAT also works; NTFS is read-only on macOS.")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(11)
                    .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                }
            }

            if let p = state.progress {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(p).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            } else if state.running != nil {
                Label("Quit the running game before changing Steam storage libraries.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }

            HStack(spacing: 10) {
                Button("Open Steam") { state.openSteamLibrary() }
                Button {
                    state.refreshSteamStorage()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 14, height: 14, alignment: .center)
                }
                .help("Rescan connected external drives and Steam libraries")
                Spacer()
                Button("Choose Drive or Folder…") {
                    state.chooseAndAddSteamLibrary()
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
                Button("Done", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 610, height: 500)
        .confirmationDialog("Remove \"\(libraryToRemove?.label ?? "")\" from Steam?",
                            isPresented: Binding(get: { libraryToRemove != nil }, set: { if !$0 { libraryToRemove = nil } })) {
            Button("Remove from Steam", role: .destructive) {
                if let lib = libraryToRemove { state.removeSteamLibrary(lib) }
                libraryToRemove = nil
            }
            Button("Cancel", role: .cancel) { libraryToRemove = nil }
        } message: {
            Text("Unregisters this library from Steam's settings. Your downloaded game files on the drive are not deleted.")
        }
        .onAppear { state.refreshSteamStorage() }
    }

    private func storageTipRow(icon: String, text: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13))
                .frame(width: 20, height: 20, alignment: .center)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func libraryRow(_ lib: AppState.SteamStorageLibrary) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: lib.isExternal ? "externaldrive.fill" : "internaldrive.fill")
                .font(.system(size: 16))
                .foregroundStyle(lib.connected ? Color(red: 0.30, green: 0.82, blue: 0.48) : Color.orange)
                .frame(width: 24, height: 24, alignment: .center)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(lib.label).font(.system(size: 13, weight: .semibold))
                    if !lib.driveLetter.isEmpty {
                        Text(lib.driveLetter)
                            .font(.system(size: 10, weight: .semibold).monospaced())
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                    }
                    if lib.isBuiltIn {
                        Text("Built-in")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else if !lib.connected {
                        Text("Disconnected")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                    } else if !lib.formattedFS.isEmpty {
                        Text(lib.formattedFS)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                let subtitle: String = {
                    if !lib.connected { return "\(lib.winPath) · Plug the drive back in to use" }
                    let space = lib.freeSpaceText.isEmpty ? "" : "\(lib.freeSpaceText) free · "
                    return "\(space)\(lib.winPath)"
                }()
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(lib.macPath.isEmpty ? lib.winPath : lib.macPath)
            }
            Spacer(minLength: 8)
            if lib.connected && !lib.macPath.isEmpty {
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: lib.macPath))
                } label: {
                    Image(systemName: "folder")
                        .frame(width: 22, height: 22, alignment: .center)
                }
                .buttonStyle(.borderless)
                .help("Show folder in Finder")
            }
            if !lib.isBuiltIn {
                Button {
                    libraryToRemove = lib
                } label: {
                    Image(systemName: "minus.circle")
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22, alignment: .center)
                }
                .buttonStyle(.borderless)
                .disabled(busy)
                .help("Remove from Steam (keeps files on disk)")
            }
        }
        .padding(10)
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.10), lineWidth: 1))
    }
}

/// The ⓘ of a Steam game's fixes: what each does, its author's page and licence.
struct SteamModInfo: View {
    let title: SteamTitle

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Community fixes for \(title.title)").font(.headline)
            entry("None", "The game exactly as Siliconium plays it, with nothing added.", nil, nil, nil)
            ForEach(title.mods) { mod in
                entry("\(mod.title) · \(mod.parts)", mod.about, mod.warning, mod.source, mod.license)
            }
            Text("Fixes are made by their authors, not by Siliconium. They are added only while the game runs; the game's own files are never changed.")
                .font(.system(size: 10)).opacity(0.6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 380)
    }

    @ViewBuilder private func entry(_ name: String, _ about: String, _ warning: String?, _ source: String?, _ license: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.system(size: 12, weight: .semibold))
            Text(about).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let source, let url = URL(string: source) {
                HStack(spacing: 6) {
                    Link(url.host.map { "\($0)\(url.path)" } ?? source, destination: url).font(.system(size: 10))
                    if let license { Text("· \(license)").font(.system(size: 10)).opacity(0.6) }
                }
            }
        }
    }
}

/// A part of a Steam game (Campaign, Multiplayer, Zombies), each its own Steam app.
/// "What's new in Siliconium <version>": the release notes (CHANGELOG lines:
/// "**Heading**", "- item" with inline Markdown), once after an update
struct WhatsNewView: View {
    let version: String
    let notes: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What's new in Siliconium \(version)").font(.system(size: 20, weight: .bold))
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(notes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                        noteLine(line)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Continue") { close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 640, height: 560)
    }

    @ViewBuilder private func noteLine(_ line: String) -> some View {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            Color.clear.frame(height: 4)
        } else if text.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                Text(inline(String(text.dropFirst(2)))).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 13))
        } else {
            Text(inline(text)).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

/// Subtle top-right pill shown when a newer Siliconium release is available.
/// Never auto-installs or restarts the app without the player's confirmation.
struct UpdateAvailablePill: View {
    let version: String
    let onOpen: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onOpen) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.42, green: 0.78, blue: 1.0))
                    Text("Update \(version)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .padding(.leading, 11)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Siliconium \(version) is available — click to view changes and install")

            Rectangle()
                .fill(.white.opacity(0.14))
                .frame(width: 1, height: 14)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Hide update notice for now")
        }
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color(red: 0.10, green: 0.22, blue: 0.36).opacity(0.55), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// Confirmation sheet for installing a newer Siliconium release.
struct AppUpdateSheet: View {
    let release: AppState.Release
    let currentVersion: String
    let busy: Bool
    let onLater: () -> Void
    let onInstall: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red: 0.16, green: 0.17, blue: 0.20), Color(red: 0.06, green: 0.06, blue: 0.08)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.16)))
                    Text("Si")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(LinearGradient(colors: [Color(red: 0.62, green: 0.86, blue: 1), Color(red: 0.76, green: 0.70, blue: 1)],
                                                        startPoint: .topLeading, endPoint: .bottomTrailing))
                }
                .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Siliconium \(release.version) is available")
                        .font(.system(size: 18, weight: .bold))
                    Text("You are currently on \(currentVersion). Updating downloads the signed release, verifies its SHA-256 hash, and relaunches Siliconium.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !release.notes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(release.notes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            noteLine(line)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .padding(12)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 1))
            }

            if busy {
                Label("Finish the current setup or quit the running game before installing.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
            }

            HStack {
                Button("View on GitHub") { NSWorkspace.shared.open(release.releaseURL) }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                Spacer()
                Button("Later", action: onLater)
                    .keyboardShortcut(.cancelAction)
                Button("Install & Relaunch", action: onInstall)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
        .padding(22)
        .frame(width: 560, height: release.notes.isEmpty ? 210 : 440)
    }

    @ViewBuilder private func noteLine(_ line: String) -> some View {
        let text = line.trimmingCharacters(in: .whitespaces)
        if text.isEmpty {
            Color.clear.frame(height: 4)
        } else if text.hasPrefix("- ") {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("•")
                Text(inline(String(text.dropFirst(2)))).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12.5))
        } else {
            Text(inline(text)).font(.system(size: 13.5)).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(s)
    }
}

/// A Steam Library row: tile, details and buttons on one line when the details
/// keep at least their chips' width (and `minDetails`); otherwise the buttons
/// move under the details (a narrow window squeezed the chips letter by letter).
/// Subviews: tile, details, buttons.
struct SteamRowLayout: Layout {
    var spacing: CGFloat = 14
    var rowSpacing: CGFloat = 10
    var minDetails: CGFloat = 260

    private func oneLine(_ s: Subviews, width: CGFloat) -> Bool {
        guard s.count == 3, width.isFinite else { return true }
        let tile = s[0].sizeThatFits(.unspecified).width
        // narrowest width of the details: their fixed parts (chips, DLC) stay whole
        let details = max(minDetails, s[1].sizeThatFits(.init(width: 1, height: nil)).width)
        let buttons = s[2].sizeThatFits(.unspecified).width
        return tile + spacing + details + spacing + buttons <= width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews s: Subviews, cache: inout ()) -> CGSize {
        guard s.count == 3 else { return .zero }
        let width = proposal.width ?? .infinity
        let tile = s[0].sizeThatFits(.unspecified), buttons = s[2].sizeThatFits(.unspecified)
        if oneLine(s, width: width) {
            let detailsWidth: CGFloat? = width.isFinite ? max(0, width - tile.width - buttons.width - 2 * spacing) : nil
            let details = s[1].sizeThatFits(.init(width: detailsWidth, height: nil))
            return CGSize(width: width.isFinite ? width : tile.width + details.width + buttons.width + 2 * spacing,
                          height: max(tile.height, details.height, buttons.height))
        }
        let detailsWidth = max(0, width - tile.width - spacing)
        let details = s[1].sizeThatFits(.init(width: detailsWidth, height: nil))
        let below = s[2].sizeThatFits(.init(width: detailsWidth, height: nil))
        return CGSize(width: width, height: max(tile.height, details.height) + rowSpacing + below.height)
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews s: Subviews, cache: inout ()) {
        guard s.count == 3 else { return }
        let tile = s[0].sizeThatFits(.unspecified), buttons = s[2].sizeThatFits(.unspecified)
        if oneLine(s, width: b.width) {
            let detailsWidth = max(0, b.width - tile.width - buttons.width - 2 * spacing)
            let details = s[1].sizeThatFits(.init(width: detailsWidth, height: nil))
            s[0].place(at: CGPoint(x: b.minX, y: b.midY), anchor: .leading, proposal: .unspecified)
            s[1].place(at: CGPoint(x: b.minX + tile.width + spacing, y: b.midY), anchor: .leading,
                       proposal: .init(width: detailsWidth, height: details.height))
            s[2].place(at: CGPoint(x: b.maxX, y: b.midY), anchor: .trailing, proposal: .unspecified)
        } else {
            let detailsWidth = max(0, b.width - tile.width - spacing)
            let details = s[1].sizeThatFits(.init(width: detailsWidth, height: nil))
            let top = max(tile.height, details.height)
            s[0].place(at: CGPoint(x: b.minX, y: b.minY + top / 2), anchor: .leading, proposal: .unspecified)
            s[1].place(at: CGPoint(x: b.minX + tile.width + spacing, y: b.minY + top / 2), anchor: .leading,
                       proposal: .init(width: detailsWidth, height: details.height))
            s[2].place(at: CGPoint(x: b.minX + tile.width + spacing, y: b.minY + top + rowSpacing), anchor: .topLeading,
                       proposal: .init(width: detailsWidth, height: nil))
        }
    }
}

struct PartChip: View {
    let name: String
    let state: String
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: state == "installed" ? "checkmark" : state == "downloading" ? "arrow.down" : "minus")
                .font(.system(size: 8, weight: .bold))
            Text(name).font(.system(size: 10, weight: .semibold)).lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, 7).padding(.vertical, 2)
        .foregroundStyle(.white.opacity(state == "missing" ? 0.5 : 0.95))
        .background(color.opacity(0.25), in: Capsule())
    }
    private var color: Color {
        switch state {
        case "installed": Color(red: 0.30, green: 0.82, blue: 0.48)
        case "downloading": Color(red: 0.35, green: 0.75, blue: 1)
        default: .white.opacity(0.4)
        }
    }
}

/// The catalog game's tile, in the style of ElementTile.
struct SteamTile: View {
    let title: SteamTitle
    var size: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
        ZStack {
            shape.fill(LinearGradient(colors: [title.colors[0].opacity(0.92), title.colors[1]],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.fill(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center))
            shape.strokeBorder(.white.opacity(0.2), lineWidth: 1)
            Text(title.badge)
                .font(.system(size: size * (title.badge.count > 2 ? 0.30 : 0.38), weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, size * 0.08)
        }
        .frame(width: size, height: size)
    }
}

struct BigButton: View {
    let title: String
    let symbol: String
    var primary = false
    var outlined = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .bold))
            }
            .frame(width: 128, height: 84)
            .foregroundStyle(primary ? .black : .white)
            .background(primary ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.14)),
                        in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(primary ? 0 : outlined ? 0.95 : 0.25), lineWidth: outlined ? 2 : 1))
            .opacity(enabled ? 1 : 0.45)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Footer, settings, log

struct EngineFooter: View {
    @EnvironmentObject var state: AppState
    @Binding var showLog: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 4) {
                Text("Siliconium \(state.appVersion)")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                if let release = state.availableAppUpdate, !state.isInstallingAppUpdate {
                    Button("Update to \(release.version)") { state.openAppUpdatePrompt() }
                        .font(.system(size: 10)).buttonStyle(.link)
                }
            }
            if state.engineInstalled {
                let info = state.engineInfo
                let engine = (info["base"] ?? info["crossover"].map { "CrossOver \($0)" } ?? "?")
                    .replacingOccurrences(of: "own ", with: "")
                Text("Engine \(engine)")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                HStack(spacing: 4) {
                    Text("x87 \(info["x87sidecar"] ?? "?")").font(.system(size: 10)).foregroundStyle(.secondary)
                    if let latest = state.x87Latest,
                       AppState.isNewer(latest.trimmingCharacters(in: CharacterSet(charactersIn: "v")),
                                        than: (info["x87sidecar"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "v"))) {
                        Button("Update to \(latest)") { state.updateX87() }
                            .font(.system(size: 10)).buttonStyle(.link)
                    }
                }
            }
            if let info = state.display {
                Button {
                    state.showDisplayInfo = true
                } label: {
                    Label("\(info.runWidth)×\(info.runHeight) · \(info.runHz) Hz" + info.badgeModeText,
                          systemImage: "display")
                }
                .font(.system(size: 10)).buttonStyle(.link)
                .help("What the games use on this display")
            }
            HStack(spacing: 10) {
                Button("Show log") { showLog = true }
                Text("·").foregroundStyle(.tertiary)
                Button("Check for Updates") { state.checkForAppUpdate(manual: true) }
                Text("·").foregroundStyle(.tertiary)
                Button("Discord") { state.openDiscord() }
            }
            .font(.system(size: 10)).buttonStyle(.link)
        }
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
}

/// The main display and what a fullscreen game gets on it (DisplayInfo).
/// launch.sh decides it again at every start with the same rule, so this view
/// explains and confirms what will happen; it changes nothing itself.
struct DisplayInfoView: View {
    let info: DisplayInfo
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "display").font(.system(size: 24))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Display").font(.system(size: 17, weight: .bold))
                    if !info.name.isEmpty { Text(info.name).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Desktop").foregroundStyle(.secondary)
                    Text(info.desktopText)
                }
                GridRow {
                    Text("Games").foregroundStyle(.secondary)
                    Text(info.gameText).bold()
                }
                GridRow {
                    Text("Frame cap").foregroundStyle(.secondary)
                    Text(info.maxfps != nil ? "\(info.cap) FPS (your FPS setting)" : "\(info.cap) FPS (the refresh rate)")
                }
            }
            .font(.system(size: 12))
            Text(info.whyText).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Text("Siliconium checks your display settings at each launch. You can change them in System Settings or BetterDisplay between games. Ghosts runs borderless in your desktop mode. MW 2019, Warzone and BO7 may limit resolution based on your Mac’s GPU.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("OK", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 460)
    }
}

