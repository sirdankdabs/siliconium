import SwiftUI
import AppKit
import AVFoundation
import IOKit.hid

/// Routes through the same selection as the sidebar. Choosing a library never installs it.
struct WelcomeView: View {
    let display: DisplayInfo?
    let finish: (Game?) -> Void
    private enum Page { case start, privacy, clients }
    @State private var page = Page.start
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var headline: String {
        switch page {
        case .start: "Welcome to Siliconium"
        case .privacy: "Optional permissions"
        case .clients: "Game Clients"
        }
    }
    private var introduction: String {
        switch page {
        case .start: "Choose where to start. You can switch at any time."
        case .privacy: "Set up voice chat and controllers now or when you play."
        case .clients: "Choose a game to see how to set it up."
        }
    }
    @AppStorage("showBO3ForMac") private var showBO3ForMac = false
    @State private var hovered: String?
    private let width: CGFloat = 508

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            HStack(spacing: 15) {
                SiliconiumMark(size: 52)
                VStack(alignment: .leading, spacing: 4) {
                    Text(headline)
                        .font(.system(size: 23, weight: .bold)).accessibilityAddTraits(.isHeader)
                    Text(introduction)
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
            }
            Group {
                switch page {
                case .start: destinations
                case .privacy: WelcomePermissions()
                case .clients: clientList
                }
            }
            .frame(maxWidth: .infinity, minHeight: 306, alignment: .topLeading)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: page)
            HStack(spacing: 12) {
                if page == .start {
                    Button { page = .privacy } label: {
                        Label("Permissions", systemImage: "hand.raised")
                    }
                    .help("Set up optional access for voice chat and Bluetooth controllers")
                    Spacer()
                    Button("Skip for now") { finish(nil) }
                        .keyboardShortcut(.cancelAction)
                        .help("Explore the library. Reopen this guide from Help.")
                } else {
                    Button { page = .start } label: { Label("Back", systemImage: "chevron.left") }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                }
            }
            .controlSize(.large)
            .modifier(WelcomeControls())
        }
        .padding(26).frame(width: width, alignment: .leading)
        .background {
            RadialGradient(colors: [Color.blue.opacity(0.12), .clear], center: .topLeading,
                           startRadius: 0, endRadius: 330)
        }
        .preferredColorScheme(.dark)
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
                    .frame(height: games.count > 6 ? 43 : 50)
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
        case .boiii: "BOIII / Ezz"
        case .iw7mod: "IW7-Mod"
        default: game.tileClient
        }
    }

    private func subtitle(for game: Game) -> String {
        switch game {
        case .steam: "Install or play games from your Steam account"
        case .battlenet: "Black Ops 4 and MW2 Campaign Remastered"
        case .plutonium: "World at War, Black Ops, Black Ops II and MW3"
        case .ownFiles: "Play offline from a Windows game folder"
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

private struct WelcomePermissions: View {
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @State private var input = BluetoothControllerAccess.status
    @State private var requesting = false

    private func refresh() {
        microphone = AVCaptureDevice.authorizationStatus(for: .audio)
        input = BluetoothControllerAccess.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            permission("mic", "Microphone", "Use voice chat in multiplayer and Zombies. You can still play without it.") {
                switch microphone {
                case .authorized: allowed
                case .restricted: Text("Restricted").foregroundStyle(.secondary)
                case .denied:
                    Button("Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                            NSWorkspace.shared.open(url)
                        }
                    }.accessibilityLabel("Open microphone settings")
                case .notDetermined:
                    Button("Set Up…") {
                        requesting = true
                        Task { @MainActor in
                            _ = await AVCaptureDevice.requestAccess(for: .audio)
                            refresh()
                            requesting = false
                        }
                    }.accessibilityLabel("Set up microphone access")
                @unknown default: Text("Unavailable").foregroundStyle(.secondary)
                }
            }
            permission("gamecontroller", "Bluetooth controllers and mouse", "Input Monitoring enables Bluetooth gamepads and direct mouse input. USB gamepads work without it.") {
                if input == kIOHIDAccessTypeGranted {
                    allowed
                } else if input == kIOHIDAccessTypeDenied {
                    Button("Settings…") {
                        AppState.shared.didOfferBluetoothAccess = true
                        BluetoothControllerAccess.openSettings()
                    }.accessibilityLabel("Open Input Monitoring settings")
                } else {
                    Button("Set Up…") {
                        AppState.shared.didOfferBluetoothAccess = true
                        requesting = true
                        Task { @MainActor in
                            _ = await BluetoothControllerAccess.requestAccess()
                            refresh()
                            requesting = false
                        }
                    }.accessibilityLabel("Set up Input Monitoring for Bluetooth controllers")
                }
            }
            permission("externaldrive", "Game folders", "macOS may ask for access when you select a folder on an external drive.") { EmptyView() }
            permission("rectangle.dashed.badge.record", "Screen Recording", "Enable key labels in Siliconium’s MW4 settings to replace unreadable dialogue icons. No images or audio are saved.") { EmptyView() }
            Text("Manage access in System Settings › Privacy & Security. If macOS asks, reopen Siliconium before playing.")
                .font(.system(size: 12)).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 303, alignment: .leading)
        .disabled(requesting)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private var allowed: some View {
        Label("Allowed", systemImage: "checkmark.circle.fill")
            .foregroundStyle(.green).font(.system(size: 12, weight: .medium))
    }

    private func permission<Control: View>(_ icon: String, _ name: String, _ reason: String,
                                           @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: icon).font(.system(size: 17)).frame(width: 27, height: 21)
                .foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 14, weight: .semibold))
                Text(reason).font(.system(size: 12)).foregroundStyle(.white.opacity(0.72)).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control().fixedSize().modifier(WelcomeControls())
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
