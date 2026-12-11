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
        if selectedPackId == BO7Pack.everything.id { return BO7Pack.everything.title }
        if let p = BO7Pack.corePacks.first(where: { $0.id == selectedPackId }) { return p.title }
        if selectedPackId.hasPrefix("lang:") {
            let key = String(selectedPackId.dropFirst(5))
            if let l = BO7Language.all.first(where: { $0.id == key }) { return "\(l.title) Language" }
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

            if let dl = state.bo7Download {
                activeDownloadView(dl)
            } else {
                ScrollView {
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

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 600, height: isDownloading ? 500 : 620)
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
                Text("Call of Duty: Black Ops 7 · Kronos Depot Downloader")
                    .font(.system(size: 16, weight: .bold))
                Text("Downloads the Kronos-compatible BO7 depots (AppID 1938090) and links them automatically to Kronos Launcher.")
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
            Spacer(minLength: 0)
            Button { state.bo7DownloadError = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
    }

    // MARK: Pack Selection

    private var packSelectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("SELECT PACK TO DOWNLOAD")
                    .font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(.secondary)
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
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "globe")
                        .font(.system(size: 11))
                    Text("Extra Languages (optional · \(BO7Language.all.count) languages)")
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
                        .lineLimit(1)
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
    }

    // MARK: Install Destination

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("INSTALL FOLDER")
                    .font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Locate existing BO7 folder…") {
                    state.locateBO7Folder()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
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
                Button("Choose…") { chooseInstallFolder() }
                    .controlSize(.small)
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
                Text("STEAM ACCOUNT SIGN-IN")
                    .font(.system(size: 10.5, weight: .semibold)).kerning(0.6)
                    .foregroundStyle(.secondary)
                Spacer()
                if status.hasSavedToken && !status.cachedUser.isEmpty {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield.fill").foregroundStyle(.green).font(.system(size: 11))
                        Text("Saved login: \(status.cachedUser)")
                            .font(.system(size: 10.5, weight: .medium))
                        Button("Clear") { state.clearBO7SavedAuth() }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                    }
                }
            }

            Picker("Sign-in method", selection: $authMode) {
                Text("Steam QR Code (Recommended)").tag("qr")
                Text("Username & Password").tag("credentials")
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if authMode == "qr" {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Click Start Download to display a Steam QR code right here. Scan it once with the Steam Mobile App on your phone — your password is never entered.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text("Steam username (optional, reuses login across depots):")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("Account name", text: $username)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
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
                    Toggle("Enter Steam Guard 2FA code manually instead of Mobile App approval", isOn: $useManual2FA)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("Your password is sent directly to SteamRE's DepotDownloader and is never saved to disk or written to logs.")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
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
                    Text("Downloading \(dl.packTitle)")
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
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
                HStack(spacing: 8) {
                    Text(dl.currentFile)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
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
                    Text("DepotDownloader is running natively on Apple Silicon. You can hide this window and watch progress on the Black Ops 7 row.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }

            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func authPromptCard(_ prompt: AppState.BO7AuthPrompt) -> some View {
        switch prompt {
        case let .qr(width, height, bits):
            HStack(spacing: 18) {
                BO7QRCodeView(width: width, height: height, bits: bits)
                    .frame(width: 210, height: 210)
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 8) {
                    Label("Scan with Steam Mobile App", systemImage: "qrcode.viewfinder")
                        .font(.system(size: 14, weight: .bold))
                    Text("1. Open the Steam app on your phone.\n2. Tap the Shield / QR scanner tab.\n3. Point your camera at this QR code and tap Sign In.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Your download starts automatically as soon as you approve.")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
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
                Button("Hide (Keep Downloading)") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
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
                        Label("Start \(selectedPackTitle)", systemImage: "arrow.down.circle.fill")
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

    @AppStorage("bo7GPTK4TrashDMG") private var trashAfterImport: Bool = true
    @State private var isDropTargeted: Bool = false

    private var installed: Bool { state.bo7Status.gptk4Installed }
    private var versionText: String {
        state.bo7Status.gptk4Version.isEmpty ? "D3DMetal 4" : state.bo7Status.gptk4Version
    }
    private var isBO7: Bool { gameLabel == "Black Ops 7" }
    private var isActiveBackend: Bool { installed }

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
                    Spacer(minLength: 0)
                    Button { state.bo7GPTK4Error = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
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
                        Text("Mounting disk image, verifying D3DMetal 4, and staging into Siliconium.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
            } else if installed {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: compact ? 18 : 22))
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Apple GPTK 4 Ready")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(versionText)
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6).padding(.vertical, 1.5)
                                .background(Color.green.opacity(0.16), in: Capsule())
                        }
                        Text(isBO7
                             ? "Active for Black Ops 7 via Native Rosetta 2 + Apple GPTK 4 + Bridgeplay 2x Frame Generation. Drop a newer .dmg here anytime to update."
                             : "Active for \(gameLabel) via Native Rosetta 2 + Apple GPTK 4 (D3DMetal 4). Drop a newer .dmg here anytime to update.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 9)
                        .fill(isDropTargeted ? Color.accentColor.opacity(0.18) : Color.green.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .strokeBorder(
                            isDropTargeted ? Color.accentColor : Color.green.opacity(0.32),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 1.8 : 1, dash: isDropTargeted ? [5, 3] : [])
                        )
                )

                HStack(spacing: 8) {
                    Button {
                        state.promptImportBO7GPTK4(trashAfterImport: trashAfterImport)
                    } label: {
                        Label("Import Newer .dmg…", systemImage: "arrow.down.doc")
                    }
                    .controlSize(.small)
                    Button {
                        state.openAppleGPTK4DownloadPage()
                    } label: {
                        Label("Apple Developer", systemImage: "safari")
                    }
                    .controlSize(.small)
                    Spacer(minLength: 0)
                    Button("Remove", role: .destructive) {
                        state.removeBO7GPTK4()
                    }
                    .controlSize(.small)
                    .disabled(state.running != nil)
                }
            } else {
                VStack(alignment: .leading, spacing: 9) {
                    Text("For the best \(gameLabel) stability and performance, import Apple's Game Porting Toolkit 4 (D3DMetal 4). Apple's license requires downloading the .dmg from your own Apple Developer account — Siliconium never bundles Apple's binaries.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    // Drag-and-drop target zone
                    VStack(spacing: 6) {
                        Image(systemName: isDropTargeted ? "arrow.down.circle.fill" : "shippingbox.and.arrow.backward.fill")
                            .font(.system(size: compact ? 20 : 24))
                            .foregroundStyle(isDropTargeted ? Color.accentColor : .orange)
                        Text(isDropTargeted ? "Drop to import Apple GPTK 4" : "Drop Game_Porting_Toolkit_4.0*.dmg here")
                            .font(.system(size: 12, weight: .semibold))
                        Text("Accepts Apple's outer GPTK 4 .dmg, Evaluation environment 4.0 .dmg, or D3DMetal.framework")
                            .font(.system(size: 10))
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
                            state.openAppleGPTK4DownloadPage()
                        } label: {
                            Label("1. Download from Apple Developer", systemImage: "safari.fill")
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

            Text("Siliconium extracts Apple's D3DMetal 4 runtime files locally into Application Support/Siliconium/cache/gptk4 and cleans up mounts automatically. Importing accepts Apple's Game Porting Toolkit evaluation license.")
                .font(.system(size: 9.5))
                .foregroundStyle(.tertiary)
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

/// Dedicated sheet reachable right from the Black Ops 7 row for one-step Apple GPTK 4 setup.
struct BO7GPTK4SetupSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    private var bo7Title: SteamTitle {
        SteamTitle.catalog.first { $0.isBO7Kronos } ?? SteamTitle.catalog.last!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SteamTile(title: bo7Title, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Apple Game Porting Toolkit 4 (D3DMetal 4)")
                        .font(.system(size: 15.5, weight: .bold))
                    Text("Recommended DirectX 12 renderer for Call of Duty: Black Ops 7 (Native Rosetta 2 + Bridgeplay 2x FG).")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            BO7GPTK4Card(compact: false)

            Divider()
            HStack {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if state.bo7Status.installed && state.bo7Status.gptk4Installed {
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
