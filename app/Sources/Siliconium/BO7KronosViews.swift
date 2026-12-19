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
                Text("Siliconium links the downloaded files to Kronos Launcher automatically.")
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
                    if status.gptk4Installed {
                        Button {
                            dismiss()
                            state.playBO7Kronos()
                        } label: {
                            Label("Play Black Ops 7", systemImage: "play.fill")
                        }
                        .disabled(state.running != nil || state.progress != nil)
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
                        .disabled(state.running != nil || state.progress != nil)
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
    var requiresCrossArch: Bool = false

    @AppStorage("bo7GPTK4TrashDMG") private var trashAfterImport: Bool = true
    @State private var isDropTargeted: Bool = false
    @State private var confirmRemoval = false

    private var isBO7: Bool { gameLabel == "Black Ops 7" }
    private var isMW4: Bool { gameLabel == "Call of Duty: Modern Warfare 4" }
    private var isBO6: Bool { gameLabel == "Call of Duty: Black Ops 6" }
    private var isCrossArchOwn: Bool { requiresCrossArch || isMW4 || isBO6 }
    private var isIW8: Bool { !isBO7 && !isCrossArchOwn }
    private var installed: Bool {
        if isBO6 { return state.bo7Status.gptk4Installed || state.snapshot.coldWarCrossArchKit }
        if isBO7 || isCrossArchOwn { return state.bo7Status.gptk4Installed }
        return state.snapshot.iw8NativeKit || state.snapshot.iw8CrossArchKit
    }
    private var versionText: String {
        state.bo7Status.gptk4Version.isEmpty ? "D3DMetal 4" : state.bo7Status.gptk4Version
    }
    private var hasRequiredCrossArch: Bool {
        isBO6 ? state.snapshot.coldWarCrossArchKit : state.bo7Status.crossArchInstalled
    }
    private var missingCrossArchForOwn: Bool { isCrossArchOwn && installed && !hasRequiredCrossArch }
    private var installedDescription: String {
        if missingCrossArchForOwn {
            return "\(gameLabel) needs CrossArchitecture. Import the full GPTK 4 disk image on macOS 27 or later."
        }
        if isIW8 {
            return state.snapshot.iw8NativeKit
                ? "Supports Metal 4 on macOS 27 or later and Metal 3 on earlier versions."
                : "Only experimental CrossArch is available. Import the full GPTK 4 disk image to use Rosetta 2."
        }
        return hasRequiredCrossArch
            ? "Wine 12 ARM64, CrossArchitecture and Metal 4 are available for \(gameLabel)."
            : "Rosetta 2 is available. To enable CrossArchitecture and Metal 4, import the full GPTK 4 disk image on macOS 27 or later."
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
                            Text(missingCrossArchForOwn ? "CrossArchitecture missing" : "GPTK 4 is ready")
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
                        Text(isCrossArchOwn ? "\(gameLabel) needs the full .dmg with CrossArchitecture and macOS 27 or later."
                                            : (isIW8 ? "Use the full disk image to include the Wine modules and D3DMetal 4."
                                                     : "For CrossArchitecture, use the full .dmg. You can also import the evaluation environment or D3DMetal.framework."))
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

    private var gameTitle: SteamTitle {
        if let ownTitle {
            return SteamTitle(id: ownTitle.id, title: ownTitle.title, year: ownTitle.year,
                              badge: ownTitle.badge, colors: ownTitle.colors, mods: [])
        }
        return SteamTitle.catalog.first { $0.isBO7Kronos } ?? SteamTitle.catalog.last!
    }

    private var subtitle: String {
        if let ownTitle {
            let short = ownTitle.title.replacingOccurrences(of: "Call of Duty: ", with: "")
            return "\(short) · D3DMetal 4 and CrossArchitecture"
        }
        return "Black Ops 7 · D3DMetal 4"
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

            let card = BO7GPTK4Card(gameLabel: ownTitle?.title ?? "Black Ops 7", requiresCrossArch: ownTitle != nil)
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
                if ownTitle == nil && state.bo7Status.installed && state.bo7Status.gptk4Installed {
                    Button {
                        dismiss()
                        state.playBO7Kronos()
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
