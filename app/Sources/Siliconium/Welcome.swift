import SwiftUI
import AppKit

/// First-launch onboarding: starts with optional macOS permissions so players
/// know upfront what each permission is for (and can explicitly keep Microphone
/// off with zero mid-game prompts), then routes to the same libraries as the
/// sidebar. Choosing a library never installs it.
struct WelcomeView: View {
    let display: DisplayInfo?
    let finish: (Game?) -> Void
    private enum Page { case permissions, start, clients }
    @State private var page = Page.permissions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var headline: String {
        switch page {
        case .permissions: "Welcome to Siliconium"
        case .start: "Choose where to start"
        case .clients: "Game Clients"
        }
    }

    private var introduction: String {
        switch page {
        case .permissions: "Review optional macOS permissions below. You can change these anytime in Siliconium → Permissions…"
        case .start: "Pick a library or client to set up. You can switch at any time."
        case .clients: "Choose a game client to see how to set it up."
        }
    }

    @AppStorage("showBO3ForMac") private var showBO3ForMac = false
    @State private var hovered: String?
    private let width: CGFloat = 560

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                SiliconiumMark(size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(headline)
                        .font(.system(size: 22, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text(introduction)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if page != .clients {
                HStack(spacing: 8) {
                    stepPill(number: 1, title: "Permissions", active: page == .permissions) {
                        page = .permissions
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    stepPill(number: 2, title: "Choose Library", active: page == .start) {
                        page = .start
                    }
                    Spacer()
                }
            }

            Group {
                switch page {
                case .permissions: PermissionsPanelContent()
                case .start: destinations
                case .clients: clientList
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: page)

            HStack(spacing: 12) {
                switch page {
                case .permissions:
                    Button("Skip for now") { finish(nil) }
                        .keyboardShortcut(.cancelAction)
                        .modifier(WelcomeControls())
                        .help("Go straight to the library. Skipped permissions stay off and will not interrupt games.")
                    Spacer()
                    Button("Continue") { page = .start }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                case .start:
                    Button { page = .permissions } label: {
                        Label("Permissions", systemImage: "chevron.left")
                    }
                    .modifier(WelcomeControls())
                    Spacer()
                    Button("Explore Library") { finish(nil) }
                        .keyboardShortcut(.cancelAction)
                        .modifier(WelcomeControls())
                        .help("Explore the library. Reopen this guide from Help.")
                case .clients:
                    Button { page = .start } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    .keyboardShortcut(.cancelAction)
                    .modifier(WelcomeControls())
                    Spacer()
                }
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: width, alignment: .leading)
        .background {
            RadialGradient(colors: [Color.blue.opacity(0.12), .clear], center: .topLeading,
                           startRadius: 0, endRadius: 350)
        }
        .preferredColorScheme(.dark)
    }

    private func stepPill(number: Int, title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("\(number)")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .frame(width: 16, height: 16)
                    .background(active ? Color.accentColor : .white.opacity(0.14), in: Circle())
                    .foregroundStyle(.white)
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? .white : .secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(active ? .white.opacity(0.10) : .white.opacity(0.04), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(active ? 0.18 : 0.06)))
        }
        .buttonStyle(.plain)
    }

    private var destinations: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 0) {
                ForEach(GameTab.libraries.games) { game in
                    Button { finish(game) } label: {
                        entry(game.title, subtitle(for: game), id: game.rawValue) {
                            ElementTile(game: game, size: 34)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(game.title)
                    .accessibilityHint(subtitle(for: game))
                    Divider().padding(.leading, 60)
                }
                Button { page = .clients } label: {
                    entry("Game Clients", "Warzone with bots, IW4X, BOIII and more", id: "clients") {
                        Image(systemName: "square.grid.2x2.fill")
                            .font(.system(size: 17, weight: .medium))
                            .frame(width: 34, height: 34)
                            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Game Clients")
                .accessibilityHint("Choose a game client")
            }
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.08)))
            HStack(spacing: 7) {
                Image(systemName: "display")
                if let display {
                    Text("\(display.runWidth)×\(display.runHeight) · \(display.runHz) Hz" + display.badgeModeText)
                } else {
                    Text("Display settings adjust automatically for each game.")
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    private var clientList: some View {
        let games = GameTab.clients.sidebarGames(showBO3ForMac: showBO3ForMac)
        return VStack(spacing: 0) {
            ForEach(games) { game in
                Button { finish(game) } label: {
                    HStack(spacing: 11) {
                        ElementTile(game: game, size: 29).accessibilityHidden(true)
                        Text(game.title).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 3)
                        Text(clientName(for: game)).font(.system(size: 12)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: games.count > 8 ? 38 : (games.count > 6 ? 43 : 50))
                    .background(.white.opacity(hovered == game.id ? 0.075 : 0))
                    .contentShape(Rectangle())
                    .onHover { active in
                        if active { hovered = game.id } else if hovered == game.id { hovered = nil }
                    }
                }
                .buttonStyle(.plain)
                if game != games.last { Divider().padding(.leading, 54) }
            }
        }
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.08)))
    }

    private func clientName(for game: Game) -> String {
        switch game {
        case .iw6x: "IW6X"
        case .s1x: "S1X Client"
        case .boiii: "BOIII / Ezz"
        case .iw7mod: "IW7-Mod"
        case .kronos: "Kronos Launcher"
        default: game.tileClient
        }
    }

    private func subtitle(for game: Game) -> String {
        switch game {
        case .steam: "Install or play games from your Steam account"
        case .battlenet: "Black Ops 4 and MW2 Campaign Remastered"
        case .plutonium: "World at War, Black Ops, Black Ops II and MW3"
        case .ownFiles: "Play from a Windows game folder or a Call of Duty 3 PS2 disc image"
        default: game.subtitle
        }
    }

    private func entry<Icon: View>(_ title: String, _ subtitle: String, id: String,
                                  @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 12) {
            icon().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.white.opacity(0.69))
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 55, alignment: .leading)
        .background(.white.opacity(hovered == id ? 0.075 : 0))
        .contentShape(Rectangle())
        .onHover { active in
            if active { hovered = id } else if hovered == id { hovered = nil }
        }
    }
}

/// Standalone Permissions sheet reachable anytime from Siliconium → Permissions…,
/// Help → Permissions…, the sidebar footer, and game Settings.
struct PermissionsSheet: View {
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 13) {
                Image(systemName: "hand.raised.circle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Permissions")
                        .font(.system(size: 20, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Every macOS permission below is optional. Skipping keeps games uninterrupted.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            PermissionsPanelContent()

            HStack {
                Button("Open Privacy & Security…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 12))
                Spacer()
                Button("Done", action: close)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .padding(24)
        .frame(width: 560, alignment: .leading)
        .background {
            RadialGradient(colors: [Color.blue.opacity(0.10), .clear], center: .topLeading,
                           startRadius: 0, endRadius: 340)
        }
        .preferredColorScheme(.dark)
        .onExitCommand { close() }
    }
}

/// Shared Permissions cards used by both first-launch onboarding (`WelcomeView`)
/// and the always-reachable `PermissionsSheet`.
struct PermissionsPanelContent: View {
    @EnvironmentObject private var state: AppState
    @State private var microphone: MicAuthorizationState = MicrophoneAccess.state
    @State private var diagnosis: ControllerAccessDiagnosis = BluetoothControllerAccess.diagnosis
    @State private var controllers: [ConnectedController] = []
    @State private var requesting = false
    @State private var requestedInput = false
    @State private var skippedBluetooth = false

    private func refresh() {
        microphone = MicrophoneAccess.state
        diagnosis = BluetoothControllerAccess.diagnosis
        controllers = BluetoothControllerAccess.connectedAll()
    }

    private var micPolicy: MicPermissionPolicy { state.micPermissionPolicy }

    private var bluetoothBadge: (text: String, color: Color) {
        switch diagnosis {
        case .ready:
            return ("Allowed", .green)
        case .moveAppToApplications:
            return ("Move to /Applications", .orange)
        case .accessibilityInsteadOfInputMonitoring:
            return ("Wrong toggle", .orange)
        case .needsInputMonitoringReadd:
            return ("Needs refresh", .orange)
        case .needsInputMonitoring:
            return skippedBluetooth ? ("Skipped · USB works", .secondary) : ("Optional", .secondary)
        }
    }

    private var bluetoothReason: String {
        switch diagnosis {
        case .moveAppToApplications:
            return "Move Siliconium.app into /Applications first so macOS can save Input Monitoring for Bluetooth controllers. Wired USB controllers work without it."
        case .accessibilityInsteadOfInputMonitoring:
            return "Accessibility is turned on, but Bluetooth PlayStation, Xbox and Switch controllers require Input Monitoring (labeled “Keystroke Receiving” by macOS), not Accessibility."
        case .needsInputMonitoringReadd:
            return "Input Monitoring is off or outdated after an update. Remove Siliconium (“−”) and re-add /Applications/Siliconium.app (“+”) in Input Monitoring, then Quit & Reopen."
        case .needsInputMonitoring:
            return "Optional — wired USB works without it. Needed for Bluetooth PlayStation (DualShock 4 / DualSense), Xbox and Switch controllers and direct mouse input. macOS calls this “Keystroke Receiving”."
        case .ready:
            return "Input Monitoring is active for Bluetooth PlayStation, Xbox and Switch controllers and direct mouse input. Wired USB controllers also work."
        }
    }

    private var micBadge: (text: String, color: Color) {
        if micPolicy == .skip {
            return ("Kept off", .secondary)
        }
        switch microphone {
        case .authorized: return ("Allowed", .green)
        case .denied: return ("Off in macOS", .orange)
        case .restricted: return ("Restricted", .secondary)
        case .notDetermined: return ("Optional", .secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            permissionCard(
                icon: "gamecontroller.fill",
                title: "Bluetooth controllers & mouse (Input Monitoring)",
                badge: bluetoothBadge,
                reason: bluetoothReason
            ) {
                bluetoothControls
            } extra: {
                if !controllers.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(controllers.prefix(2)) { pad in
                            let ok = !pad.requiresInputMonitoring || diagnosis == .ready
                            HStack(spacing: 4) {
                                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(ok ? .green : .orange)
                                Text("\(pad.displayName) · \(pad.connectionLabel)")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.white.opacity(0.84))
                            }
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(.white.opacity(0.06), in: Capsule())
                        }
                        Spacer()
                        Button("Refresh") { refresh() }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                    }
                    .padding(.top, 2)
                }
            }

            permissionCard(
                icon: "mic.fill",
                title: "Microphone (voice chat)",
                badge: micBadge,
                reason: "Optional — multiplayer and Zombies only; offline campaigns (BO6, MW4, Cold War, MW 2019) and Warzone with bots never need it. If skipped or kept off, Siliconium disables game microphone input so macOS never interrupts or freezes a game mid-session."
            ) {
                microphoneControls
            } extra: {
                EmptyView()
            }

            VStack(alignment: .leading, spacing: 7) {
                reassuranceRow(
                    icon: "checkmark.shield",
                    lead: "Accessibility is not required.",
                    detail: "Siliconium never needs Accessibility permission — Bluetooth controllers use Input Monitoring above."
                )
                reassuranceRow(
                    icon: "rectangle.dashed.badge.record",
                    lead: "Screen Recording is opt-in only.",
                    detail: "Only needed if you turn on legacy MW4 MAYHEM dialogue overlays in MW4 Settings (off by default)."
                )
                reassuranceRow(
                    icon: "externaldrive",
                    lead: "External Drives & Local Network",
                    detail: "Requested automatically by macOS only if you pick an external game folder or play LAN."
                )
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.06)))
        }
        .disabled(requesting)
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    @ViewBuilder
    private var bluetoothControls: some View {
        switch diagnosis {
        case .ready:
            Label("Allowed", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.system(size: 11.5, weight: .medium))

        case .moveAppToApplications:
            Button("Open Applications") {
                BluetoothControllerAccess.openApplicationsFolder()
            }
            .modifier(WelcomeControls())
            .accessibilityLabel("Open Applications folder")

        case .accessibilityInsteadOfInputMonitoring, .needsInputMonitoringReadd:
            HStack(spacing: 6) {
                Button("Open Input Monitoring") {
                    requestedInput = true
                    state.openInputMonitoringSettingsFromUI()
                }
                .modifier(WelcomeControls())
                .accessibilityLabel("Open Input Monitoring settings")
                Button("Quit & Reopen") {
                    state.relaunchForBluetoothController()
                }
                .modifier(WelcomeControls())
                .accessibilityLabel("Quit and reopen Siliconium")
            }

        case .needsInputMonitoring:
            HStack(spacing: 6) {
                Button("Allow") {
                    skippedBluetooth = false
                    requestedInput = true
                    requesting = true
                    state.didRequestBluetoothAccess = true
                    state.awaitingInputMonitoringRelaunch = true
                    Task { @MainActor in
                        let granted = await BluetoothControllerAccess.requestAccess()
                        refresh()
                        requesting = false
                        if granted || BluetoothControllerAccess.isGranted {
                            state.relaunchForBluetoothController()
                        } else {
                            state.waitForInputMonitoring()
                        }
                    }
                }
                .modifier(WelcomeControls())
                .accessibilityLabel("Allow Input Monitoring for Bluetooth controllers")

                if requestedInput || state.awaitingInputMonitoringRelaunch {
                    Button("Quit & Reopen") {
                        state.relaunchForBluetoothController()
                    }
                    .modifier(WelcomeControls())
                    .accessibilityLabel("Quit and reopen Siliconium")
                } else if !skippedBluetooth {
                    Button("Skip for now") {
                        skippedBluetooth = true
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            }
        }
    }

    @ViewBuilder
    private var microphoneControls: some View {
        if micPolicy == .skip {
            HStack(spacing: 8) {
                Label("Kept off", systemImage: "mic.slash.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Button("Allow") {
                    allowMicrophone()
                }
                .modifier(WelcomeControls())
                .accessibilityLabel("Allow microphone access")
            }
        } else {
            switch microphone {
            case .authorized:
                HStack(spacing: 8) {
                    Label("Allowed", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 11.5, weight: .medium))
                    Button("Keep off") {
                        state.micPermissionPolicy = .skip
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            case .notDetermined:
                HStack(spacing: 8) {
                    Button("Allow") {
                        allowMicrophone()
                    }
                    .modifier(WelcomeControls())
                    .accessibilityLabel("Allow microphone access")
                    Button("No thanks (keep off)") {
                        state.micPermissionPolicy = .skip
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            case .denied:
                HStack(spacing: 8) {
                    Button("Microphone Settings…") {
                        MicrophoneAccess.openSettings()
                    }
                    .modifier(WelcomeControls())
                    .accessibilityLabel("Open microphone settings")
                    Button("Keep off") {
                        state.micPermissionPolicy = .skip
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11.5))
                }
            case .restricted:
                Text("Restricted")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func allowMicrophone() {
        let current = MicrophoneAccess.state
        switch current {
        case .authorized:
            state.micPermissionPolicy = .allow
            refresh()
        case .denied:
            state.micPermissionPolicy = .ask
            MicrophoneAccess.openSettings()
            refresh()
        case .restricted:
            refresh()
        case .notDetermined:
            requesting = true
            Task { @MainActor in
                let granted = await MicrophoneAccess.requestAccess()
                state.micPermissionPolicy = granted ? .allow : .ask
                refresh()
                requesting = false
            }
        }
    }

    private func permissionCard<Controls: View, Extra: View>(
        icon: String,
        title: String,
        badge: (text: String, color: Color),
        reason: String,
        @ViewBuilder controls: () -> Controls,
        @ViewBuilder extra: () -> Extra
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                Text(badge.text)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(badge.color.opacity(0.14), in: Capsule())
                Spacer(minLength: 4)
            }
            Text(reason)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.74))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                controls().controlSize(.small)
                Spacer(minLength: 0)
            }
            extra()
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.white.opacity(0.08)))
    }

    private func reassuranceRow(icon: String, lead: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)
                .padding(.top, 1)
                .accessibilityHidden(true)
            (Text(lead).fontWeight(.semibold).foregroundColor(.white.opacity(0.88))
                + Text(" " + detail).foregroundColor(.white.opacity(0.68)))
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct WelcomeControls: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}
