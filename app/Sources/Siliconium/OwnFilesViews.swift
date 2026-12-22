import AppKit
import SwiftUI

/// The "Your Own Game Files" section under Offline: play the campaigns of
/// Call of Duty, United Offensive, Call of Duty 2, Call of Duty 4, World at
/// War, Modern Warfare 2, Modern Warfare 3, Black Ops II, Ghosts, Advanced
/// Warfare, Modern Warfare Remastered, WWII, Modern Warfare (2019), Modern
/// Warfare 2 Remastered, Black Ops: Cold War, Black Ops 6 and Modern Warfare 4
/// from your own Windows game folders (disc / retail / offline copies) without
/// Steam, with Siliconium's patches and community fixes.
struct OwnFilesView: View {
    @EnvironmentObject var state: AppState
    var search = ""
    @State private var bannerDismissed = false
    @State private var connectedBT: [ConnectedController] = []
    @State private var controllerDiagnosis: ControllerAccessDiagnosis = .ready

    private var shouldShowControllerBanner: Bool {
        Self.shouldShowControllerBanner(
            isBusy: state.running != nil || state.progress != nil,
            diagnosis: controllerDiagnosis,
            hasBluetoothController: !connectedBT.isEmpty,
            awaitingRelaunch: state.awaitingInputMonitoringRelaunch,
            dismissed: bannerDismissed
        )
    }

    nonisolated static func shouldShowControllerBanner(
        isBusy: Bool,
        diagnosis: ControllerAccessDiagnosis,
        hasBluetoothController: Bool,
        awaitingRelaunch: Bool,
        dismissed: Bool
    ) -> Bool {
        guard !isBusy, diagnosis != .ready else { return false }
        if dismissed && !hasBluetoothController && !awaitingRelaunch { return false }
        return true
    }

    private func refreshControllerBanner() {
        let bt = BluetoothControllerAccess.connectedRequiringTCC()
        let diag = BluetoothControllerAccess.diagnosis
        if !bt.isEmpty && connectedBT.isEmpty {
            // Re-surface if a Bluetooth controller is connected after dismissing.
            bannerDismissed = false
        }
        connectedBT = bt
        controllerDiagnosis = diag
    }

    var body: some View {
        let results = OwnGameTitle.catalog.filter {
            LibrarySearch.matches(search, title: $0.title, id: $0.id, badge: $0.badge, year: $0.year)
        }
        VStack(alignment: .leading, spacing: 18) {
            if !state.engineInstalled && !state.runningColdWar && !state.runningBO6 && !state.runningMW4
                && state.running != .ownFiles
                && !(results.count == 1 && ["coldwar", "bo6", "mw4"].contains(results.first?.id ?? "")) {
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
                    if state.running == .ownFiles || state.running == .t9mod {
                        Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                            .buttonStyle(.bordered).tint(.white)
                    }
                    Text("Choose the Windows game folder for each title you want to play without Steam.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if shouldShowControllerBanner {
                BluetoothControllerBanner(
                    diagnosis: controllerDiagnosis,
                    bluetoothControllers: connectedBT,
                    awaitingRelaunch: state.awaitingInputMonitoringRelaunch,
                    onSetup: { state.checkBluetoothController(force: true) },
                    onOpenApplications: { BluetoothControllerAccess.openApplicationsFolder() },
                    onReopen: { state.relaunchForBluetoothController() },
                    onDismiss: { bannerDismissed = true }
                )
            }

            ScrollView {
                VStack(spacing: 8) {
                    if results.isEmpty { LibrarySearch.emptyResults }
                    ForEach(results) { title in
                        OwnGameRow(title: title)
                    }
                }
                .padding(.bottom, 32)   // the last row can scroll clear of the edge
            }
            .id(search)
        }
        .onAppear {
            state.refreshBO7Status()
            refreshControllerBanner()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshControllerBanner()
        }
        .onReceive(Timer.publish(every: 8, on: .main, in: .common).autoconnect()) { _ in
            refreshControllerBanner()
        }
        .sheet(item: $state.ownGPTK4SheetTitle) { title in
            BO7GPTK4SetupSheet(ownTitle: title).environmentObject(state)
        }
    }
}

private struct BluetoothControllerBanner: View {
    let diagnosis: ControllerAccessDiagnosis
    let bluetoothControllers: [ConnectedController]
    let awaitingRelaunch: Bool
    let onSetup: () -> Void
    let onOpenApplications: () -> Void
    let onReopen: () -> Void
    let onDismiss: () -> Void

    private var icon: String {
        switch diagnosis {
        case .moveAppToApplications: "folder.badge.questionmark"
        case .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd: "exclamationmark.triangle.fill"
        default: bluetoothControllers.isEmpty ? "gamecontroller.fill" : "exclamationmark.triangle.fill"
        }
    }

    private var accent: Color {
        switch diagnosis {
        case .moveAppToApplications, .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd:
            .orange
        default:
            (!bluetoothControllers.isEmpty || awaitingRelaunch) ? .orange : .white.opacity(0.85)
        }
    }

    private var message: String {
        if case .moveAppToApplications = diagnosis {
            return "Siliconium is running from a disk image or temporary folder. Move Siliconium.app to /Applications before allowing Input Monitoring for Bluetooth controllers."
        }
        if awaitingRelaunch {
            return "Turned on Input Monitoring in System Settings? Reopen Siliconium so all games inherit Bluetooth controller access."
        }
        if case .accessibilityInsteadOfInputMonitoring = diagnosis {
            return "Accessibility is on, but Bluetooth PlayStation, Xbox and Switch controllers require System Settings → Privacy & Security → Input Monitoring (not Accessibility) for all games."
        }
        if let pad = bluetoothControllers.first {
            if diagnosis == .needsInputMonitoringReadd {
                return "\(pad.displayName) over Bluetooth needs refreshed Input Monitoring for all games: in System Settings → Privacy & Security → Input Monitoring, select Siliconium, remove it with “−”, and re-add /Applications/Siliconium.app with “+”. Wired USB works without it."
            }
            return "\(pad.displayName) over Bluetooth needs macOS Input Monitoring to respond in all games (after updating Siliconium, remove it with “−” and re-add /Applications/Siliconium.app with “+” in System Settings → Privacy & Security → Input Monitoring). Wired USB works without it."
        }
        if diagnosis == .needsInputMonitoringReadd {
            return "Using a Bluetooth PlayStation, Xbox or Switch controller? After updating Siliconium, remove Siliconium with “−” and re-add /Applications/Siliconium.app with “+” in System Settings → Privacy & Security → Input Monitoring so all games receive controller input (wired USB works without it)."
        }
        return "Using a Bluetooth PlayStation, Xbox or Switch controller? Enable macOS Input Monitoring in System Settings → Privacy & Security → Input Monitoring so all games receive controller input (after updating Siliconium, remove with “−” and re-add with “+”; wired USB works without it)."
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if case .moveAppToApplications = diagnosis {
                Button("Open Applications", action: onOpenApplications)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
            } else if awaitingRelaunch {
                Button("Quit & Reopen", action: onReopen)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                Button("Help…", action: onSetup)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
            } else {
                Button(diagnosis == .needsInputMonitoring ? "Set Up…" : "Fix…", action: onSetup)
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
            if bluetoothControllers.isEmpty && !awaitingRelaunch {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss controller banner")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(accent.opacity(0.32), lineWidth: 1))
    }
}

/// The two launch modes share the game directory, but each has its own H2-Mod data.
struct MW2ROfflineCheck: View {
    @EnvironmentObject var state: AppState
    let folder: String
    let battleNet: Bool
    @State private var checking = false
    @State private var report = ""
    @State private var showReport = false

    var body: some View {
        Button {
            checking = true
            let arguments = [Paths.kit.appendingPathComponent("tools/h2mod.sh").path,
                             "check", folder, Paths.home.path, battleNet ? "battlenet" : "own"]
            Task {
                let output = await Task.detached(priority: .userInitiated) {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/bash")
                    process.arguments = arguments
                    return ProcessOutput.capture(process).trimmingCharacters(in: .whitespacesAndNewlines)
                }.value
                report = output.isEmpty ? "Could not check the game folder. Check disk access and try again." : output
                checking = false
                showReport = true
            }
        } label: {
            Label(checking ? "Checking files…" : "Check offline files", systemImage: "externaldrive.badge.checkmark")
                .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
        }
        .font(.system(size: 11))
        .buttonStyle(.link)
        .disabled(checking || state.running != nil || state.progress != nil)
        .alert("MW2 Remastered · H2-Mod", isPresented: $showReport) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(report)
        }
    }
}

struct OwnGameRow: View {
    @EnvironmentObject var state: AppState
    let title: OwnGameTitle
    @State private var showModInfo = false

    private var folder: URL? { state.ownFolder(for: title) }
    private var isMW19: Bool { title.id == "mw19" }
    private var isColdWar: Bool { title.id == "coldwar" }
    private var isBO6: Bool { title.id == "bo6" }
    private var isMW4: Bool { title.id == "mw4" }
    private var isCrossArch: Bool { isColdWar || isBO6 || isMW4 }
    private var missingGPTK4: Bool {
        if isCrossArch { return !state.snapshot.coldWarCrossArchKit }
        if isMW19 { return state.iw8Runtime(warzone: false) == .needsGPTK4 }
        return false
    }
    private var isReady: Bool {
        (isCrossArch || state.engineInstalled)
            && folder != nil
            && (!isCrossArch || ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27)
            && (isMW19 ? state.iw8RuntimeReady(warzone: false) : !missingGPTK4)
    }
    private var applicableMods: [SteamTitle.Mod] { state.ownApplicableMods(title) }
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
                    .help(isCrossArch ? (folder?.path ?? "") : "")
                if isMW19, isReady {
                    Text("· " + state.iw8Description(warzone: false))
                        .font(.system(size: 10)).opacity(0.75)
                    Image(systemName: "gamecontroller.fill").font(.system(size: 10)).opacity(0.7)
                        .accessibilityLabel(IW8Preferences.controllers)
                        .help(IW8Preferences.controllers)
                } else if let folder, !isMW19, !isCrossArch {
                    Text("· \(folder.lastPathComponent)")
                        .font(.system(size: 11)).opacity(0.65)
                        .lineLimit(1).truncationMode(.middle)
                        .help(folder.path)
                }
            }
            if folder != nil, let avoid = title.avoid {
                Label(avoid, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let folder,
               let modId = state.ownMod(title)?.id,
               (modId == "iwpad" || modId == "mw2enhanced_iwpad" || modId == "cod1plus_iwpad"),
               let iwPadWarn = AppState.iwPadIncompatibilityMessage(for: title.id, in: folder) {
                Label(iwPadWarn, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if folder != nil, !isColdWar, !isBO6, let known = title.known {
                Label(known, systemImage: "info.circle")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 11))
                    .opacity(0.7)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if title.id == "mw2r", let folder {
                MW2ROfflineCheck(folder: folder.path, battleNet: false)
            }
        }
        .foregroundStyle(.white)
    }

    private func shortcut(_ part: SteamTitle.Mode, mod: SteamTitle.Mod?, create: Bool) -> some View {
        let fix = mod.flatMap { LaunchTarget.fixApplies($0, toMode: part.id, titleId: title.id) ? $0 : nil }
        let target = LaunchTarget(source: .own, gameId: title.id, modeId: part.id, fixOverride: fix?.id)
        return Button(fix.map { "\(part.title) (\($0.title))" } ?? part.title) {
            if create { ShortcutCreator.promptCreateApp(for: target, state: state) }
            else { ShortcutCreator.copyLink(for: target, state: state) }
        }
    }

    @ViewBuilder private var actions: some View {
        if let folder {
            if !applicableMods.isEmpty { modPicker }
            let otherModes = title.additionalModes.filter { state.ownHasExecutable($0.exe, in: folder) }
            let chosenFix = state.ownMod(title)?.id
            let restriction = SteamTitle.modeRestriction(title.id, title.mode.id, fix: chosenFix)
            if (title.id == "coldwar" || isBO6 || isMW4) && ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 {
                Label("macOS 27 required", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            } else if missingGPTK4 {
                Button {
                    if isMW19 || title.id == "coldwar" {
                        state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: true, folderPath: folder.path)
                    } else {
                        state.ownGPTK4SheetTitle = title
                    }
                } label: {
                    Label("Import GPTK 4…", systemImage: "shippingbox.and.arrow.backward.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .disabled(state.running != nil || state.progress != nil)
                .accessibilityLabel("Import GPTK 4 for \(title.title)")
                .help("Import Apple Game Porting Toolkit 4 (D3DMetal 4\(isMW4 || isBO6 || title.id == "coldwar" ? " + CrossArchitecture" : "")) from your Apple Developer .dmg to run \(title.title)")
            } else if let restriction {
                Button { state.playOwn(title) } label: { Label(title.mode.title, systemImage: title.mode.symbol) }
                    .buttonStyle(.bordered)
                    .disabled(true)
                    .accessibilityLabel("\(title.mode.title), \(title.title)")
                    .accessibilityHint(restriction)
                    .help(restriction)
            } else {
                Button { state.playOwn(title) } label: { Label(title.mode.title, systemImage: title.mode.symbol) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!isReady || state.running != nil || state.progress != nil)
                    .accessibilityLabel("\(title.mode.title), \(title.title)")
            }
            if let part = otherModes.first {
                let reason = SteamTitle.modeRestriction(title.id, part.id, fix: chosenFix)
                let play = Button { state.playOwn(title, mode: part) } label: {
                    Label(part.title, systemImage: part.symbol)
                }
                .disabled(reason != nil || !isReady || state.running != nil || state.progress != nil)
                .accessibilityLabel("\(part.title), \(title.title)")
                .accessibilityHint(reason ?? "")
                .help(reason ?? "")
                if restriction != nil {
                    play.buttonStyle(.borderedProminent)
                } else {
                    play.buttonStyle(.bordered).tint(.white)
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
            .accessibilityLabel("Settings for \(title.title)")
            .help("Settings for \(title.title)")
            Menu {
                Button("Settings…") {
                    state.steamSettingsTarget = SteamSettingsTarget(id: title.id, title: title.title, isOffline: true, folderPath: folder.path)
                }
                if isReady {
                    if title.id == "coldwar" {
                        Button("Play without T9 Mod") { state.playOwn(title, withT9: false) }
                            .disabled(state.running != nil || state.progress != nil)
                    }
                    let activeMod = state.ownMod(title)
                    Divider()
                    if !otherModes.isEmpty {
                        let parts = ([title.mode] + otherModes).filter {
                            SteamTitle.modeRestriction(title.id, $0.id, fix: chosenFix) == nil
                        }
                        Menu("Create App Shortcut…") {
                            ForEach(parts) { part in
                                shortcut(part, mod: activeMod, create: true)
                            }
                        }
                        Menu("Copy Launch Link") {
                            ForEach(parts) { part in
                                shortcut(part, mod: activeMod, create: false)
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
                if title.id == "mw19" {
                    Button("Open MW2019 Warzone (IW8-Mod)") { state.goTo = .iw8mod }
                }
                Divider()
                Button("Forget folder", role: .destructive) { state.forgetOwnFolder(for: title) }
                    .disabled(state.running != nil || state.progress != nil)
                    .help("Remove this folder from Siliconium and keep the game files on disk.")
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More actions for \(title.title)")
            .help("More actions for \(title.title)")
        } else {
            Button { state.chooseOwnFolder(for: title) } label: {
                Label("Choose Folder…", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.running != nil || state.progress != nil)
            .accessibilityLabel("Choose folder for \(title.title)")
            .help("Choose your \(title.title) Windows game folder")
            if title.id == "mwr" {
                Button { state.openHorizonMW(fromOwnFolder: nil) } label: {
                    Label("Multiplayer (HMW)", systemImage: "person.3.fill")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open Horizon MW for Modern Warfare Remastered Multiplayer")
            }
            if title.id == "mw19" {
                Button { state.goTo = .iw8mod } label: {
                    Label("Warzone (IW8-Mod)", systemImage: "scope")
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .help("Open MW2019 Warzone (IW8-Mod) under Game Clients (macOS 27+ CrossArch)")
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
            .accessibilityLabel("Community fix for \(title.title)")
            .accessibilityValue(chosen?.title ?? "None")
            .help("Choose a community fix or select None to play without one.")
            Button { showModInfo.toggle() } label: { Image(systemName: "info.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("About community fixes for \(title.title)")
                .help("What each fix does")
                .popover(isPresented: $showModInfo, arrowEdge: .bottom) { SteamModInfo(title: steamTileProxy) }
        }
    }

    private var statusText: String {
        if folder != nil {
            if isCrossArch {
                if ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 27 { return "macOS 27 required" }
                return missingGPTK4
                    ? (state.bo7Status.gptk4Installed ? "CrossArch GPTK 4 required" : "GPTK 4 required")
                    : "Wine ARM64 · CrossArch"
            }
            if !state.engineInstalled { return "Engine required" }
            if missingGPTK4 {
                return "GPTK 4 required"
            }
            if isMW19 && !state.iw8RuntimeReady(warzone: false) { return "Rosetta 2 required" }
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

/// Both pages use the same title, folder selection, launch action and settings.
struct T9ModView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let title = OwnGameTitle.catalog.first(where: { $0.id == "coldwar" }) {
            VStack(alignment: .leading, spacing: 16) {
                OwnGameRow(title: title)
                HStack {
                    Label("Shared with Your Own Game Files", systemImage: "link")
                    Spacer()
                    if state.runningColdWar {
                        Button("Stop the game") { state.stop() }
                    }
                    Button("Your Own Game Files") { state.goTo = .ownFiles }
                }
                .font(.callout)
                Divider()
                Label("T9 Mod Manager", systemImage: "puzzlepiece.extension.fill").font(.headline)
                Text("Siliconium checks GitHub for updates when you play. The manager lives in your Siliconium folder and shares Cold War’s Wine session.")
                Text("Use mods only in solo or private Zombies matches. The developer warns that online use can result in an account ban.")
                    .foregroundStyle(.orange)
                Link("FanaticSoftware · Releases", destination: URL(string: "https://github.com/FanaticSoftware/T9ModManager/releases")!)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { state.refreshBO7Status() }
        }
    }
}
