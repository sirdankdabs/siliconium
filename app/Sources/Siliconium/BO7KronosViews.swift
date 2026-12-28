import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Interactive Kronos Depot Downloader sheet for Call of Duty: Black Ops 7 (AppID 1938090).
/// Mirrors the modular Kronos Depot Downloader packs (Everything, Zombies, Multiplayer,
/// Campaign, Warzone, and Extra Languages) using native Apple Silicon arm64 DepotDownloader,
/// and automatically links the downloaded cod25 folder to Kronos Launcher.
struct BO7DownloadSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPackId: String = "everything"
    @State private var installDir: String = ""
    @State private var authMode: String = "qr"          // "qr" | "credentials"
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var useManual2FA: Bool = false
    @State private var showLanguages: Bool = false
    @State private var revalidate: Bool = false
    @State private var authCodeInput: String = ""
    @State private var didInitFields: Bool = false

    private var bo7Title: SteamTitle {
        SteamTitle.catalog.first { $0.isBO7Kronos } ?? SteamTitle.catalog.last!
    }
    private var status: AppState.BO7Status { state.bo7Status }
    private var isDownloading: Bool { state.bo7Download != nil }
    private var allCoreInstalled: Bool { status.everythingInstalled }

    private var availableCorePacks: [BO7Pack] {
        BO7Pack.corePacks.filter { !status.isPackInstalled($0.id) }
    }

    private var selectedPackTitle: String {
        if selectedPackId == BO7Pack.everything.id { return "Everything" }
        if let p = BO7Pack.corePacks.first(where: { $0.id == selectedPackId }) { return p.title }
        if selectedPackId.hasPrefix("lang:") {
            let key = String(selectedPackId.dropFirst(5))
            if let l = BO7Language.all.first(where: { $0.id == key }) { return l.title }
        }
        return "Black Ops 7"
    }

    private var canStartDownload: Bool {
        guard !isDownloading, !installDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if allCoreInstalled && !revalidate && !selectedPackId.hasPrefix("lang:") {
            return false
        }
        if authMode == "credentials" {
            let u = username.trimmingCharacters(in: .whitespacesAndNewlines)
            if u.isEmpty { return false }
            if password.isEmpty && !(status.hasSavedToken && u.caseInsensitiveCompare(status.cachedUser) == .orderedSame) {
                return false
            }
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            ScrollView {
                if let dl = state.bo7Download {
                    activeDownloadView(dl)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        if let err = state.bo7DownloadError {
                            errorBanner(err)
                        }
                        packSelectionSection
                        destinationSection
                        if !allCoreInstalled || revalidate || selectedPackId.hasPrefix("lang:") {
                            authSection
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .id(isDownloading) // Start each step at the top, including Steam sign-in and errors.

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 600, height: isDownloading ? 540 : 600)
        .onAppear {
            state.refreshBO7Status()
            state.refreshSteamStorage()
            syncInitialFields()
        }
        .onChange(of: state.bo7Status) { _, _ in
            syncInitialFields()
        }
    }

    private func syncInitialFields() {
        if installDir.isEmpty {
            let best = !status.folder.isEmpty ? status.folder : status.defaultDir
            if !best.isEmpty { installDir = best }
        }
        if !didInitFields {
            if !status.cachedUser.isEmpty {
                username = status.cachedUser
                if status.hasSavedToken {
                    authMode = "credentials"
                }
            }
            if allCoreInstalled {
                showLanguages = true
                if let firstLang = BO7Language.all.first(where: { !status.installedLanguages.contains($0.id) }) {
                    selectedPackId = "lang:\(firstLang.id)"
                }
            } else if status.installedCorePackCount > 0, let nextPack = availableCorePacks.first {
                selectedPackId = nextPack.id
            } else {
                selectedPackId = BO7Pack.everything.id
            }
            if !status.defaultDir.isEmpty || !status.folder.isEmpty {
                didInitFields = true
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            SteamTile(title: bo7Title, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text("Black Ops 7 · Kronos Depot Downloader")
                    .font(.system(size: 16, weight: .bold))
                Text("Downloads your Black Ops 7 files automatically. Place KronosLauncher.exe inside your Black Ops 7 folder to launch.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func errorBanner(_ msg: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .padding(.top, 1)
            Text(msg)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button { state.bo7DownloadError = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Dismiss download error")
            .help("Dismiss download error")
        }
        .padding(10)
        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
    }

    // MARK: Pack Selection

    private var packSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Choose a pack")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if status.installed {
                    Toggle("Re-verify existing files", isOn: $revalidate)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            if allCoreInstalled && !revalidate {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("All Black Ops 7 core packs are installed")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text("Warzone, Campaign, Multiplayer and Zombies are ready. Open Kronos Launcher to play, or add an extra language below.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(11)
                .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.green.opacity(0.32), lineWidth: 1))
            } else {
                // "Download Everything" card (hidden once all 4 core packs are installed unless re-verifying)
                packCard(
                    id: BO7Pack.everything.id,
                    title: BO7Pack.everything.title,
                    subtitle: BO7Pack.everything.subtitle,
                    symbol: BO7Pack.everything.symbol,
                    detail: "\(BO7Pack.everything.depotCount) depots · Full game",
                    installed: allCoreInstalled,
                    accent: Color(red: 0.96, green: 0.36, blue: 0.08)
                )

                // Individual core pack grid (already-installed packs show green checkmark and are disabled unless re-verifying)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    ForEach(BO7Pack.corePacks) { pack in
                        let done = status.isPackInstalled(pack.id)
                        packCard(
                            id: pack.id,
                            title: pack.title,
                            subtitle: pack.subtitle,
                            symbol: pack.symbol,
                            detail: "\(pack.depotCount) depot\(pack.depotCount == 1 ? "" : "s")",
                            installed: done,
                            accent: Color.accentColor
                        )
                    }
                }
            }

            // Collapsible Extra Languages section (14 languages from install_EXTRA LANGS.bat)
            DisclosureGroup(isExpanded: $showLanguages) {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(BO7Language.all) { lang in
                        let langPackId = "lang:\(lang.id)"
                        let installed = status.installedLanguages.contains(lang.id)
                        let selected = selectedPackId == langPackId
                        Button {
                            selectedPackId = langPackId
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: installed ? "checkmark.circle.fill" : (selected ? "largecircle.fill.circle" : "circle"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(installed ? .green : (selected ? Color.accentColor : .secondary))
                                    .accessibilityHidden(true)
                                Text(lang.title)
                                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .background(
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .strokeBorder(selected ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.10), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(installed ? "Installed" : "")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.system(size: 11))
                    Text("Additional languages (\(BO7Language.all.count))")
                        .font(.system(size: 12, weight: .medium))
                    if !status.installedLanguages.isEmpty {
                        Text("\(status.installedLanguages.count) installed")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.green.opacity(0.15), in: Capsule())
                    }
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func packCard(id: String, title: String, subtitle: String, symbol: String,
                          detail: String, installed: Bool, accent: Color) -> some View {
        let disabled = installed && !revalidate
        let selected = selectedPackId == id && !disabled
        return Button {
            if !disabled { selectedPackId = id }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: installed ? "checkmark.circle.fill" : symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(installed ? .green : (selected ? accent : .secondary))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(title)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if installed {
                            Text("Downloaded")
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1).fixedSize()
                                .foregroundStyle(.green)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.green.opacity(0.16), in: Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        Text(detail)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                        if id == "warzone" {
                            Label("May crash", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1).fixedSize()
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                        }
                    }
                }
                Spacer(minLength: 0)
                if !disabled {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14))
                        .foregroundStyle(selected ? accent : .secondary.opacity(0.5))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(selected ? accent.opacity(0.15) : Color.primary.opacity(0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(selected ? accent.opacity(0.75) : Color.primary.opacity(0.10), lineWidth: selected ? 1.5 : 1)
            )
            .opacity(disabled ? 0.6 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Install Destination

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Install folder")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Locate existing BO7 folder…") {
                    let previous = installDir
                    state.locateBO7Folder { linkedFolder in
                        if installDir == previous { installDir = linkedFolder }
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                .disabled(state.progress != nil || state.running != nil)
            }

            HStack(spacing: 8) {
                Text(installDir.isEmpty ? "Choose a destination folder…" : installDir)
                    .font(.system(size: 11.5))
                    .foregroundStyle(installDir.isEmpty ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                    .help(installDir.isEmpty ? "Choose a destination folder" : installDir)
                Button("Choose…") { chooseInstallFolder() }
                    .controlSize(.small)
                    .accessibilityLabel("Choose download folder")
            }

            // Quick-select chips for connected external drives / Steam libraries (handy for 100+ GB BO7!)
            let driveTargets: [(label: String, path: String, free: String)] = {
                var items: [(String, String, String)] = []
                for lib in state.steamStorage where lib.connected && !lib.macPath.isEmpty {
                    let target = URL(fileURLWithPath: lib.macPath)
                        .appendingPathComponent("steamapps/common/Call of Duty Black Ops 7").path
                    items.append((lib.label, target, lib.freeSpaceText))
                }
                for drv in state.externalDrives {
                    let already = items.contains { $0.1.hasPrefix(drv.mountPoint + "/") }
                    if !already {
                        let target = URL(fileURLWithPath: drv.mountPoint)
                            .appendingPathComponent("Call of Duty Black Ops 7").path
                        items.append((drv.name, target, drv.freeSpaceText))
                    }
                }
                return items
            }()
            if !driveTargets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(driveTargets, id: \.path) { item in
                            let active = installDir == item.path
                            Button {
                                installDir = item.path
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "externaldrive.fill").font(.system(size: 9.5))
                                    Text(item.free.isEmpty ? item.label : "\(item.label) (\(item.free) free)")
                                        .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                }
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .background(active ? Color.accentColor.opacity(0.20) : Color.primary.opacity(0.06), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(item.path)
                            .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }

    private func chooseInstallFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Download Here"
        panel.message = "Choose where to download Call of Duty: Black Ops 7 (an external SSD with 150+ GB free is recommended for Everything)."
        if !installDir.isEmpty {
            let parent = URL(fileURLWithPath: installDir).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                panel.directoryURL = parent
            }
        }
        if panel.runModal() == .OK, let url = panel.url {
            let name = url.lastPathComponent
            if name.localizedCaseInsensitiveContains("black ops 7") || name.localizedCaseInsensitiveContains("bo7") || name == "cod25" {
                installDir = url.path
            } else {
                installDir = url.appendingPathComponent("Call of Duty Black Ops 7").path
            }
        }
    }

    // MARK: Steam Sign-In Section

    private var authSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sign in to Steam")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if status.hasSavedToken && !status.cachedUser.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.green).font(.system(size: 11))
                        Text("Saved login: \(status.cachedUser)")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Clear") { state.clearBO7SavedAuth() }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                            .accessibilityLabel("Clear saved Steam login")
                    }
                }
            }

            Picker("Sign-in method", selection: $authMode) {
                Text("Steam QR Code").tag("qr")
                Text("Username & Password").tag("credentials")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if authMode == "qr" {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Start the download, then scan the QR code with the Steam mobile app.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text("Steam username (optional)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("Account name", text: $username)
                            .textFieldStyle(.roundedBorder)
                            .help("Enter your Steam username to reuse this login across downloads.")
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        TextField("Steam username", text: $username)
                            .textFieldStyle(.roundedBorder)
                        SecureField(
                            status.hasSavedToken && username.caseInsensitiveCompare(status.cachedUser) == .orderedSame
                                ? "Password (saved session)"
                                : "Steam password",
                            text: $password
                        )
                        .textFieldStyle(.roundedBorder)
                    }
                    Toggle("Enter a Steam Guard code instead of approving on my phone", isOn: $useManual2FA)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("Siliconium passes your password to DepotDownloader without saving it to disk or logging it.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 9))
    }

    // MARK: Active Download & Auth View

    private func activeDownloadView(_ dl: AppState.BO7DownloadProgress) -> some View {
        let depotPct = dl.displayDepotPercent
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.bo7AuthPrompt == nil ? "Downloading \(dl.packTitle)" : "Waiting for Steam sign-in")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if dl.depotTotal > 0 {
                        let cur = max(1, dl.depotIndex)
                        Text(depotPct > 0
                             ? String(format: "Depot %d of %d · %.1f%%", cur, dl.depotTotal, depotPct)
                             : "Depot \(cur) of \(dl.depotTotal)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                if dl.depotTotal > 0 && depotPct > 0 {
                    ProgressView(value: depotPct, total: 100)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Current depot")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Preparing download")
                }
                HStack(spacing: 8) {
                    Text(dl.currentFile)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(dl.currentFile)
                    Spacer(minLength: 6)
                    if let stats = dl.liveStatsText {
                        Text(stats)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(dl.phase == "downloading" ? Color.green : Color.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if dl.depotTotal > 1 {
                    // Per-depot progress pills so users clearly see which depots are complete vs active
                    HStack(spacing: 4) {
                        ForEach(1...dl.depotTotal, id: \.self) { step in
                            let done = step < max(1, dl.depotIndex)
                            let active = step == max(1, dl.depotIndex)
                            RoundedRectangle(cornerRadius: 2.5)
                                .fill(done ? Color.green : (active ? Color(red: 0.96, green: 0.48, blue: 0.16) : Color.primary.opacity(0.14)))
                                .frame(height: 4)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            // Interactive authentication area (QR Code / Mobile Approval / 2FA Code)
            if let prompt = state.bo7AuthPrompt {
                authPromptCard(prompt)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("You can hide this window. Choose Show Progress next to Black Ops 7 to return.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
        }
    }

    @ViewBuilder
    private func authPromptCard(_ prompt: AppState.BO7AuthPrompt) -> some View {
        switch prompt {
        case let .qr(width, height, bits):
            HStack(spacing: 18) {
                BO7QRCodeView(width: width, height: height, bits: bits)
                    .frame(width: 210, height: 210)
                    .accessibilityLabel("Steam sign-in QR code")
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 8) {
                    Label("Scan with Steam", systemImage: "qrcode.viewfinder")
                        .font(.system(size: 14, weight: .bold))
                    Text("Open Steam on your phone, tap the shield icon and scan this code. Tap Sign In to start your download.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))

        case let .mobileApproval(msg):
            HStack(spacing: 12) {
                ProgressView().controlSize(.regular)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Steam Guard Mobile Confirmation")
                        .font(.system(size: 13, weight: .semibold))
                    Text(msg)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

        case let .code(msg):
            VStack(alignment: .leading, spacing: 8) {
                Label("Steam Guard Code Required", systemImage: "lock.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    TextField("Enter 5-character code", text: $authCodeInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { sendAuthInput() }
                    Button("Submit") { sendAuthInput() }
                        .buttonStyle(.borderedProminent)
                        .disabled(authCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(14)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))

        case let .password(msg):
            VStack(alignment: .leading, spacing: 8) {
                Label("Steam Password Required", systemImage: "key.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(msg)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    SecureField("Enter Steam password", text: $authCodeInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { sendAuthInput() }
                    Button("Submit") { sendAuthInput() }
                        .buttonStyle(.borderedProminent)
                        .disabled(authCodeInput.isEmpty)
                }
            }
            .padding(14)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func sendAuthInput() {
        let code = authCodeInput
        guard !code.isEmpty else { return }
        authCodeInput = ""
        state.submitBO7AuthInput(code)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if isDownloading {
                Button("Cancel Download", role: .destructive) {
                    state.cancelBO7Download()
                }
                Spacer()
                Button(state.bo7AuthPrompt == nil ? "Hide and Keep Downloading" : "Hide Sign-In") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            } else {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if status.installed {
                    let bo7MacOS27 = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                    let bo7CrossArchReady = bo7MacOS27 && (status.crossArchInstalled || state.snapshot.coldWarCrossArchKit)
                    if bo7CrossArchReady {
                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(250))
                                guard state.bo7Download == nil else { return }
                                state.playBO7Kronos()
                            }
                        } label: {
                            Label("Play Black Ops 7", systemImage: "play.fill")
                        }
                        .disabled(state.running != nil || state.progress != nil || isDownloading)
                    } else {
                        Button {
                            dismiss()
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(250))
                                state.showBO7GPTK4Sheet = true
                            }
                        } label: {
                            Label("Import GPTK 4…", systemImage: "shippingbox.and.arrow.backward.fill")
                        }
                        .tint(.orange)
                        .disabled(!bo7MacOS27 || state.running != nil || state.progress != nil)
                    }
                }
                if !allCoreInstalled || revalidate || selectedPackId.hasPrefix("lang:") {
                    if selectedPackId == "warzone" {
                        Label("Warzone may crash", systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.orange)
                    }
                    Button {
                        let pw = password
                        password = ""
                        state.startBO7Download(
                            packId: selectedPackId,
                            packTitle: selectedPackTitle,
                            installDir: installDir,
                            authMode: authMode,
                            username: username,
                            password: pw,
                            noMobile: useManual2FA,
                            revalidate: revalidate
                        )
                    } label: {
                        Label("Download \(selectedPackTitle)", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStartDownload)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
    }
}

/// Renders DepotDownloader's captured QR bitmatrix as a razor-sharp native vector Canvas.
struct BO7QRCodeView: View {
    let width: Int
    let height: Int
    let bits: String

    var body: some View {
        Canvas { context, size in
            guard width > 0, height > 0 else { return }
            let chars = Array(bits)
            let cellW = size.width / CGFloat(width)
            let cellH = size.height / CGFloat(height)
            let side = min(cellW, cellH)
            let offsetX = (size.width - side * CGFloat(width)) / 2
            let offsetY = (size.height - side * CGFloat(height)) / 2

            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var dark = Path()
            for y in 0..<height {
                for x in 0..<width {
                    let idx = y * width + x
                    if idx < chars.count && chars[idx] == "1" {
                        // Slight 0.25pt overlap eliminates hairline gaps on Retina displays
                        dark.addRect(CGRect(
                            x: offsetX + CGFloat(x) * side,
                            y: offsetY + CGFloat(y) * side,
                            width: side + 0.25,
                            height: side + 0.25
                        ))
                    }
                }
            }
            context.fill(dark, with: .color(.black))
        }
    }
}

/// Reusable card to download from Apple Developer and drag-and-drop / import
/// Apple Game Porting Toolkit 4 (D3DMetal 4) locally into Siliconium.
/// Siliconium never bundles or redistributes Apple's proprietary binaries; each user
/// imports D3DMetal.framework from their own Apple Developer .dmg.
struct BO7GPTK4Card: View {
    @EnvironmentObject var state: AppState
    var compact: Bool = false
    var gameLabel: String = "Black Ops 7"
    var requiresCrossArch: Bool = true

    @AppStorage("bo7GPTK4TrashDMG") private var trashAfterImport: Bool = true
    @State private var isDropTargeted: Bool = false
    @State private var confirmRemoval = false

    private var isBO7: Bool { gameLabel == "Black Ops 7" }
    private var isMW19: Bool { gameLabel == "Call of Duty: Modern Warfare" }
    private var installed: Bool {
        if !requiresCrossArch { return state.snapshot.mw2EnhancedDX12Kit || state.bo7Status.gptk4Installed }
        if isBO7 { return state.bo7Status.gptk4Installed || state.snapshot.coldWarCrossArchKit }
        if isMW19 { return state.bo7Status.gptk4Installed || state.snapshot.iw8CrossArchKit }
        return state.bo7Status.gptk4Installed || state.snapshot.coldWarCrossArchKit
    }
    private var versionText: String {
        state.bo7Status.gptk4Version.isEmpty ? "D3DMetal 4" : state.bo7Status.gptk4Version
    }
    private var hasRequiredCrossArch: Bool {
        if !requiresCrossArch { return state.snapshot.mw2EnhancedDX12Kit }
        if isBO7 { return state.bo7Status.crossArchInstalled || state.snapshot.coldWarCrossArchKit }
        if isMW19 { return state.snapshot.iw8CrossArchKit }
        return state.snapshot.coldWarCrossArchKit
    }
    private var missingCrossArchForOwn: Bool { installed && !hasRequiredCrossArch }
    private var installedDescription: String {
        if !requiresCrossArch {
            if !state.snapshot.mw2EnhancedDX12Kit {
                return "\(gameLabel) requires the full GPTK 4 disk image (with D3DMetal 4 and Wine DirectX 12 DLLs)."
            }
            if !state.snapshot.mw2EnhancedMetalFXKit {
                return "D3DMetal 4 is ready for \(gameLabel), but Apple MetalFX upscaling requires GPTK 4.0b4 or later."
            }
            return "D3DMetal 4 and Apple MetalFX upscaling are available for \(gameLabel) (macOS 15 or later)."
        }
        if missingCrossArchForOwn {
            return "\(gameLabel) requires CrossArchitecture. Import the full GPTK 4 disk image on macOS 27 or later."
        }
        return "Wine 12 ARM64, CrossArchitecture and Metal 4 are available for \(gameLabel)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 9 : 12) {
            if let err = state.bo7GPTK4Error {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 11))
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button { state.bo7GPTK4Error = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Dismiss import error")
                    .help("Dismiss import error")
                }
                .padding(8)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
            }

            if state.bo7GPTK4Importing {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Importing Apple Game Porting Toolkit 4…")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Checking D3DMetal 4 and copying the files to Siliconium.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            } else if installed {
                HStack(spacing: 10) {
                    Image(systemName: missingCrossArchForOwn ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .font(.system(size: compact ? 18 : 22))
                        .foregroundStyle(missingCrossArchForOwn ? .orange : .green)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(missingCrossArchForOwn
                                 ? (requiresCrossArch ? "CrossArchitecture missing" : "Wine DX12 DLLs missing")
                                 : "GPTK 4 is ready")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(versionText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .lineLimit(1)
                                .help(versionText)
                                .foregroundStyle(missingCrossArchForOwn ? .orange : .green)
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background((missingCrossArchForOwn ? Color.orange : Color.green).opacity(0.16), in: Capsule())
                        }
                        Text(installedDescription)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(isDropTargeted ? Color.accentColor.opacity(0.18) : (missingCrossArchForOwn ? Color.orange : Color.green).opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : (missingCrossArchForOwn ? Color.orange : Color.green).opacity(0.32),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.8 : 1, dash: isDropTargeted ? [5, 3] : [])
                        )
                )

                HStack(spacing: 8) {
                    Button {
                        state.promptImportBO7GPTK4(trashAfterImport: trashAfterImport)
                    } label: {
                        Label("Import .dmg…", systemImage: "arrow.down.doc")
                    }
                    .controlSize(.small)
                    Button {
                        state.openAppleGPTK4Page()
                    } label: {
                        Label("Apple’s GPTK page", systemImage: "safari")
                    }
                    .controlSize(.small)
                    Spacer(minLength: 0)
                    Button("Remove…", role: .destructive) {
                        confirmRemoval = true
                    }
                    .controlSize(.small)
                    .disabled(state.running != nil)
                    .accessibilityLabel("Remove shared GPTK 4")
                    .confirmationDialog("Remove GPTK 4 from Siliconium?", isPresented: $confirmRemoval, titleVisibility: .visible) {
                        Button("Remove GPTK 4", role: .destructive) { state.removeBO7GPTK4() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the toolkit for every game in Siliconium. Games that require it will need another import. Your game files will stay in place.")
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Download Game Porting Toolkit 4 from Apple. Sign in if prompted, then import the .dmg here.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    // Drag-and-drop target zone
                    VStack(spacing: 6) {
                        Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "shippingbox.and.arrow.backward.fill")
                            .font(.system(size: compact ? 20 : 24))
                            .foregroundStyle(isDropTargeted ? Color.accentColor : .orange)
                        Text(isDropTargeted ? "Drop to import GPTK 4" : "Drop the GPTK 4 disk image here")
                            .font(.system(size: 12, weight: .semibold))
                        Text(requiresCrossArch
                             ? "\(gameLabel) requires the full .dmg with CrossArchitecture and macOS 27 or later."
                             : "\(gameLabel) uses Apple GPTK 4 (D3DMetal 4 + MetalFX) on macOS 15 or later.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, compact ? 12 : 16)
                    .padding(.horizontal, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isDropTargeted ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.04))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(
                                isDropTargeted ? Color.accentColor : Color.orange.opacity(0.45),
                                style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [6, 4])
                            )
                    )

                    HStack(spacing: 8) {
                        Button {
                            state.openAppleGPTK4Page()
                        } label: {
                            Label("1. Open Apple’s GPTK page", systemImage: "safari.fill")
                        }
                        .controlSize(compact ? .small : .regular)

                        Button {
                            state.promptImportBO7GPTK4(trashAfterImport: trashAfterImport)
                        } label: {
                            Label("2. Import .dmg…", systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(compact ? .small : .regular)
                    }
                }
            }

            Toggle("Move .dmg to Trash automatically after import", isOn: $trashAfterImport)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .disabled(state.bo7GPTK4Importing)

            Text("By importing, you accept Apple’s Game Porting Toolkit evaluation license. Siliconium keeps the toolkit on this Mac.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !state.bo7GPTK4Importing else { return false }
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        let trashFlag = trashAfterImport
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
            Task { @MainActor in
                state.importBO7GPTK4(url: url, trashAfterImport: trashFlag)
            }
        }
        return true
    }
}

/// The Steam and Own Files sections share this sheet, but each game needs a different import.
struct BO7GPTK4SetupSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    var ownTitle: OwnGameTitle? = nil
    var steamTitle: SteamTitle? = nil
    var requiresCrossArch: Bool = true

    private var gameTitle: SteamTitle {
        if let steamTitle { return steamTitle }
        if let ownTitle {
            return SteamTitle(id: ownTitle.id, title: ownTitle.title, year: ownTitle.year,
                              badge: ownTitle.badge, colors: ownTitle.colors, mods: [])
        }
        return SteamTitle.catalog.first { $0.isBO7Kronos } ?? SteamTitle.catalog.last!
    }

    private var subtitle: String {
        if !requiresCrossArch {
            let short = (steamTitle?.title ?? ownTitle?.title ?? "Modern Warfare 2")
                .replacingOccurrences(of: "Call of Duty: ", with: "")
            return "\(short) · D3DMetal 4 and Apple MetalFX"
        }
        if let ownTitle {
            let short = ownTitle.title.replacingOccurrences(of: "Call of Duty: ", with: "")
            return "\(short) · D3DMetal 4 and CrossArchitecture"
        }
        return "Black Ops 7 · D3DMetal 4 and CrossArchitecture"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SteamTile(title: gameTitle, size: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Game Porting Toolkit 4")
                        .font(.system(size: 15.5, weight: .bold))
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            let card = BO7GPTK4Card(gameLabel: steamTitle?.title ?? ownTitle?.title ?? "Black Ops 7",
                                    requiresCrossArch: requiresCrossArch)
            if state.bo7GPTK4Error != nil {
                // Import errors can include multiple lines of tool output.
                ScrollView { card }
                    .frame(height: 390)
            } else {
                card
            }

            Divider()
            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if ownTitle == nil && steamTitle == nil && requiresCrossArch && state.bo7Status.installed
                    && ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
                    && (state.bo7Status.crossArchInstalled || state.snapshot.coldWarCrossArchKit) {
                    Button {
                        dismiss()
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(250))
                            state.playBO7Kronos()
                        }
                    } label: {
                        Label("Play Black Ops 7", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(state.running != nil || state.progress != nil)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .onAppear { state.refreshBO7Status() }
    }
}

/// Sidebar Game Client tab for Call of Duty: Black Ops 7 (Kronos Launcher).
/// Uses the same card, missing-client banner, Discord card, and content-list layout
/// as Black Ops 6 (`BO6T10ModTabView`), while staying synced with Steam Library's
/// Kronos Depot Downloader.
struct BO7KronosShortcutView: View {
    @EnvironmentObject var state: AppState
    @State private var importError: String? = nil

    private var status: AppState.BO7Status { state.bo7Status }
    private var isDownloading: Bool { state.bo7Download != nil }
    private var bo7Title: SteamTitle {
        SteamTitle.catalog.first { $0.isBO7Kronos } ?? SteamTitle.catalog.last!
    }

    private var bo7FolderURL: URL? {
        status.folder.isEmpty ? state.bo7GameFolder() : URL(fileURLWithPath: status.folder)
    }

    private var activeKronosPath: String? {
        state.kronosLauncherPath(for: bo7FolderURL)
    }

    private var clientConflictDetail: String? {
        state.userClientConflictDetail(for: .kronos, in: bo7FolderURL)
    }

    private var bo7MacOS27: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27
    }

    private var bo7CrossArchReady: Bool {
        bo7MacOS27 && (status.crossArchInstalled || state.snapshot.coldWarCrossArchKit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let dl = state.bo7Download {
                downloadingCard(dl)
            } else if status.installed {
                installedCard
            } else {
                notDownloadedCard
            }

            if status.installed && state.bo7RequiresKronosLauncher(in: bo7FolderURL) && activeKronosPath == nil {
                missingKronosBanner(folder: bo7FolderURL)
            }

            if let err = importError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .padding(.top, 1)
                    Text(err)
                        .font(.system(size: 11.5))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { importError = nil } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .accessibilityLabel("Dismiss import error")
                }
                .padding(10)
                .background(Color.red.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.38), lineWidth: 1))
            }

            Divider()

            aboutSection
        }
        .foregroundStyle(.white)
        .onAppear {
            state.refreshBO7Status()
            state.refreshSteamStorage()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshBO7Status()
        }
        .sheet(isPresented: $state.showBO7DownloadSheet) {
            BO7DownloadSheet().environmentObject(state)
        }
        .sheet(isPresented: $state.showBO7GPTK4Sheet) {
            BO7GPTK4SetupSheet().environmentObject(state)
        }
    }

    private func missingKronosBanner(folder: URL?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 5) {
                Text("KronosLauncher.exe not detected yet")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("Download KronosLauncher.exe from the Kronos Discord server and place it inside your Black Ops 7 game folder (or in ~/Library/Application Support/Siliconium/kronos/KronosLauncher.exe) before launching. More information is available in the Siliconium Discord.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.86))
                    .fixedSize(horizontal: false, vertical: true)
                if let conflict = clientConflictDetail, !conflict.isEmpty {
                    Text(conflict)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let folder {
                        Button("Open Game Folder") {
                            NSWorkspace.shared.open(folder)
                        }
                        .buttonStyle(.bordered).tint(.orange)
                        .controlSize(.small)
                    }
                    Button("Import KronosLauncher.exe…") {
                        importError = nil
                        switch state.promptImportUserClient(for: .kronos, into: folder) {
                        case .success:
                            importError = nil
                        case .failure(let err):
                            let msg = err.localizedDescription
                            if !msg.isEmpty { importError = msg }
                        }
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .controlSize(.small)
                    Button("Siliconium Discord") {
                        state.openDiscord()
                    }
                    .buttonStyle(.bordered).tint(.white)
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.orange.opacity(0.35), lineWidth: 1))
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("About Kronos Launcher", systemImage: "play.rectangle.fill")
                    .font(.headline)
                Text("Kronos Launcher runs your Steam Library installation of Call of Duty: Black Ops 7 on Wine 12 ARM64 CrossArchitecture with Apple GPTK 4 on macOS 27 or later. Siliconium does not bundle third-party clients: place KronosLauncher.exe from the Kronos Discord server inside your Black Ops 7 game folder (or in ~/Library/Application Support/Siliconium/kronos/KronosLauncher.exe).")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.84))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(Color(red: 0.45, green: 0.65, blue: 1.0))
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(UserClientRequirement.kronos.discordInfoText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                    Link(UserClientRequirement.siliconiumDiscordURLString,
                         destination: UserClientRequirement.siliconiumDiscordURL)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 0.55, green: 0.78, blue: 1.0))
                }
                Spacer(minLength: 8)
                Button("Siliconium Discord") {
                    state.openDiscord()
                }
                .buttonStyle(.bordered).tint(.white)
                .controlSize(.small)
            }
            .padding(12)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.12), lineWidth: 1))

            VStack(alignment: .leading, spacing: 8) {
                Label("Available Content Packs", systemImage: "checklist")
                    .font(.system(size: 13, weight: .semibold))
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(BO7Pack.corePacks) { pack in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(pack.title)
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.95))
                                .frame(width: 112, alignment: .leading)
                            Text(pack.subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.80))
                            if pack.id == "warzone" {
                                Text("May crash")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.orange.opacity(0.95))
                                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                                    .background(Color.orange.opacity(0.16), in: Capsule())
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
                Text("14 additional language packs are also available in Kronos Depot Downloader. Downloads are shared with Steam Library.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.top, 2)
            }
            .padding(14)
            .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.10), lineWidth: 1))
        }
    }

    private var installedHeaderTitle: String {
        if status.everythingInstalled {
            return "Detected from Steam Library (All Packs)"
        }
        if status.installedCorePackCount > 0 {
            return "Detected from Steam Library (\(status.installedCorePackCount)/4 packs)"
        }
        return "Detected from Steam Library"
    }

    private var installedCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                Text(installedHeaderTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                if !status.folder.isEmpty,
                   let driveName = state.steamStorageLabel(for: status.folder) {
                    HStack(spacing: 3) {
                        Image(systemName: "externaldrive.fill").font(.system(size: 9))
                        Text(driveName).font(.system(size: 10.5, weight: .medium)).lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.80))
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.white.opacity(0.12), in: Capsule())
                }
                if let kronosPath = activeKronosPath {
                    Label("KronosLauncher.exe ready", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color(red: 0.30, green: 0.82, blue: 0.48))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.green.opacity(0.16), in: Capsule())
                        .help(kronosPath)
                }
            }

            if let folder = bo7FolderURL {
                HStack(spacing: 6) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.65))
                    Text(folder.path)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(folder.path)
                }
            }

            if !status.orderedParts.isEmpty || !status.installedLanguages.isEmpty {
                WrappingRow(spacing: 5, lineSpacing: 5) {
                    ForEach(status.orderedParts, id: \.name) { part in
                        PartChip(name: part.name, state: part.state)
                    }
                    if !status.installedLanguages.isEmpty {
                        Text("+\(status.installedLanguages.count) Lang")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Color(red: 0.76, green: 0.70, blue: 1).opacity(0.25), in: Capsule())
                    }
                }
            }

            if !bo7MacOS27 {
                Label("Black Ops 7 requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                if bo7MacOS27 && !bo7CrossArchReady {
                    BigButton(title: "Import GPTK 4…", symbol: "shippingbox.and.arrow.backward.fill", primary: true) {
                        state.refreshBO7Status()
                        state.showBO7GPTK4Sheet = true
                    }
                    .disabled(state.running != nil || state.progress != nil)
                } else {
                    BigButton(title: "Play Black Ops 7", symbol: "play.fill", primary: true) {
                        state.playBO7Kronos()
                    }
                    .disabled(!bo7CrossArchReady || state.running != nil || state.progress != nil || isDownloading)
                }

                BigButton(title: "Settings", symbol: "slider.horizontal.3", outlined: true) {
                    state.steamSettingsTarget = SteamSettingsTarget(
                        id: "bo7",
                        title: bo7Title.title,
                        isOffline: false,
                        folderPath: status.folder.isEmpty ? nil : status.folder
                    )
                }
                .help("Black Ops 7 settings")

                if state.runningBO7 {
                    Button { state.stop() } label: { Label("Stop the game", systemImage: "stop.fill") }
                        .buttonStyle(.bordered).tint(.white)
                }
            }

            WrappingRow(spacing: 10, lineSpacing: 8) {
                let target = LaunchTarget(source: .steam, gameId: "bo7", modeId: "kronos")
                Menu {
                    Button("Create App Shortcut…") { ShortcutCreator.promptCreateApp(for: target, state: state) }
                    Button("Copy Launch Link") { ShortcutCreator.copyLink(for: target, state: state) }
                } label: {
                    Label("Shortcut", systemImage: "arrow.up.forward.app")
                }
                .fixedSize()

                Button(status.everythingInstalled ? "Manage Packs…" : "Download More…") {
                    state.refreshBO7Status()
                    state.showBO7DownloadSheet = true
                }
                .disabled(state.running != nil || state.progress != nil)

                Button("Change Folder…") {
                    state.locateBO7Folder()
                }
                .disabled(state.running != nil || state.progress != nil)
                .help("Locate an existing Call of Duty: Black Ops 7 game folder.")

                if let folder = bo7FolderURL {
                    Button("Open Game Folder") {
                        NSWorkspace.shared.open(folder)
                    }
                }

                Button("Steam Library") { state.goTo = .steam }
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private func downloadingCard(_ dl: AppState.BO7DownloadProgress) -> some View {
        let depotPct = dl.displayDepotPercent
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Downloading \(dl.packTitle) in Steam Library…")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if dl.depotTotal > 0 {
                    Text(depotPct > 0
                         ? String(format: "Depot %d/%d · %.1f%%", max(1, dl.depotIndex), dl.depotTotal, depotPct)
                         : "Depot \(max(1, dl.depotIndex))/\(dl.depotTotal)")
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.78))
                }
            }
            if dl.depotTotal > 0 && depotPct > 0 {
                ProgressView(value: depotPct, total: 100)
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.96, green: 0.48, blue: 0.16))
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.96, green: 0.48, blue: 0.16))
            }
            Text(state.bo7AuthPrompt != nil ? "Choose Sign In to continue the download." : dl.currentFile)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1).truncationMode(.middle)
            HStack(spacing: 12) {
                BigButton(
                    title: state.bo7AuthPrompt != nil ? "Sign In…" : "Show Progress…",
                    symbol: state.bo7AuthPrompt != nil ? "qrcode.viewfinder" : "arrow.down.circle",
                    primary: true
                ) {
                    state.showBO7DownloadSheet = true
                }
                Button("Cancel", role: .destructive) { state.cancelBO7Download() }
                    .buttonStyle(.bordered).tint(.red)
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }

    private var notDownloadedCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 22))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Black Ops 7 is not downloaded yet")
                        .font(.system(size: 15, weight: .semibold))
                    Text("Download Black Ops 7 using Kronos Depot Downloader or locate an existing folder, then place KronosLauncher.exe from the Kronos Discord server inside it to play.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !bo7MacOS27 {
                Label("Black Ops 7 requires macOS 27 or later with Apple GPTK 4 (CrossArchitecture).", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(AlignedNoteStyle(iconWidth: 16, spacing: 6))
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                BigButton(title: "Download Black Ops 7…", symbol: "arrow.down.circle.fill", primary: true) {
                    state.refreshBO7Status()
                    state.showBO7DownloadSheet = true
                }
                .disabled(state.running != nil || state.progress != nil)

                BigButton(title: "Steam Library", symbol: "cart.fill", outlined: true) {
                    state.goTo = .steam
                }
            }

            WrappingRow(spacing: 10, lineSpacing: 8) {
                Button("Locate Existing Folder…") {
                    state.locateBO7Folder()
                }
                .disabled(state.running != nil || state.progress != nil)
                .help("Link an existing Call of Duty: Black Ops 7 folder on your Mac or external drive.")
            }
        }
        .padding(18)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
    }
}
