import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Native macOS sheet for downloading the official 32-bit Modern Warfare 3
/// Dedicated Server files from Steam (Depots 42682 and 42683) for Plutonium IW5.
struct MW3DownloadSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var installDir: String = ""
    @State private var revalidate: Bool = false
    @State private var authCodeInput: String = ""
    @State private var didInitFields: Bool = false

    private static let requiredBytes: Int64 = 18_390_000_000 // ~17.1 GiB (2 depots + 2 GiB headroom)

    private var status: AppState.MW3Status { state.mw3Status }
    private var isDownloading: Bool { state.mw3Download != nil || state.mw3DownloadCancelling }
    private var isCancelling: Bool { state.mw3DownloadCancelling }
    private var isResuming: Bool {
        status.completedDepots == 1 && !status.resumableDir.isEmpty && installDir == status.resumableDir
    }
    private var hasExistingBrokenIW5: Bool {
        state.folder(for: .iw5) != nil && !state.iw5Usable
    }
    private var canOfferRevalidate: Bool {
        state.iw5Usable || hasExistingBrokenIW5 || FileManager.default.fileExists(atPath: installDir)
    }
    private var destinationProblem: String? {
        Self.destinationValidationProblem(for: installDir)
    }
    private var availableSpaceBytes: Int64? {
        Self.freeSpaceBytes(for: installDir)
    }
    private var hasLowSpace: Bool {
        guard let avail = availableSpaceBytes else { return false }
        let needed: Int64 = isResuming ? 10_000_000_000 : Self.requiredBytes
        return avail < needed
    }
    private var canStart: Bool {
        !isDownloading &&
        !isCancelling &&
        !state.loggingOutSteam &&
        !installDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        destinationProblem == nil &&
        state.running == nil &&
        state.progress == nil &&
        !hasLowSpace
    }
    private var primaryButtonTitle: String {
        if isResuming { return "Resume Download" }
        if revalidate && hasExistingBrokenIW5 { return "Verify & Repair" }
        if revalidate { return "Verify & Download" }
        if hasExistingBrokenIW5 { return "Download / Repair Game Files" }
        return "Download Game Files"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header

            ScrollView {
                if let dl = state.mw3Download {
                    activeDownloadView(dl)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        if let err = state.mw3DownloadError {
                            errorBanner(err)
                        }
                        destinationSection
                        steamSignInSection
                    }
                    .padding(.vertical, 2)
                }
            }
            .id(isDownloading)

            Divider()
            footer
        }
        .padding(22)
        .frame(width: 560, height: isDownloading ? 460 : 450)
        .onAppear {
            state.refreshMW3Status()
            state.refreshSteamStorage()
            syncInitialFields()
        }
        .onChange(of: state.mw3Status) { _, _ in
            syncInitialFields()
        }
    }

    private func syncInitialFields() {
        if installDir.isEmpty {
            if !status.resumableDir.isEmpty {
                installDir = status.resumableDir
            } else if let existing = state.folder(for: .iw5),
                      Self.destinationValidationProblem(for: existing.path) == nil {
                installDir = existing.path
            } else if !status.defaultDir.isEmpty {
                installDir = status.defaultDir
            }
        }
        if !didInitFields && (!status.defaultDir.isEmpty || !status.resumableDir.isEmpty) {
            if (state.iw5Usable || hasExistingBrokenIW5) && !isResuming {
                revalidate = true
            }
            didInitFields = true
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            ElementTile(game: .iw5, size: 42).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Modern Warfare 3")
                    .font(.system(size: 16, weight: .bold))
                Text("Official 32-bit Dedicated Server files from Steam (2 depots, ~15 GB).")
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
            Button { state.mw3DownloadError = nil } label: {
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

    // MARK: Destination

    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Destination folder")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let avail = availableSpaceBytes {
                    let freeText = ByteCountFormatter.string(fromByteCount: avail, countStyle: .file)
                    HStack(spacing: 4) {
                        Image(systemName: hasLowSpace ? "exclamationmark.triangle.fill" : "internaldrive")
                            .font(.system(size: 10))
                        Text(hasLowSpace ? "\(freeText) free (need ~17 GB)" : "\(freeText) free")
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                    }
                    .foregroundStyle(hasLowSpace ? .orange : .secondary)
                }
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
                Button("Browse…") { chooseInstallFolder() }
                    .controlSize(.small)
                    .accessibilityLabel("Browse destination folder")
            }

            let driveTargets = quickDestinationTargets()
            if !driveTargets.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(driveTargets, id: \.path) { item in
                            let active = installDir == item.path
                            Button {
                                installDir = item.path
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: item.symbol).font(.system(size: 9.5))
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

            if let destErr = destinationProblem {
                Label(destErr, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isResuming {
                Label("Depot 1 of 2 is already staged. Starting will resume with Depot 2.", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.green)
            } else {
                Text("Files download into a private staging folder and merge after 32-bit verification, leaving unrelated files untouched.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    private func quickDestinationTargets() -> [(label: String, path: String, free: String, symbol: String)] {
        var items: [(String, String, String, String)] = []
        if !status.defaultDir.isEmpty {
            let freeStr = Self.freeSpaceBytes(for: status.defaultDir)
                .map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            items.append(("Siliconium Games", status.defaultDir, freeStr, "internaldrive"))
        }
        for drv in state.externalDrives {
            let target = URL(fileURLWithPath: drv.mountPoint)
                .appendingPathComponent("Call of Duty Modern Warfare 3").path
            items.append((drv.name, target, drv.freeSpaceText, "externaldrive.fill"))
        }
        return items
    }

    private func chooseInstallFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Download Here"
        panel.message = "Choose where to save Modern Warfare 3 (~15 GB, outside Steam's steamapps/common folder)."
        if !installDir.isEmpty {
            let parent = URL(fileURLWithPath: installDir).deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                panel.directoryURL = parent
            }
        }
        if panel.runModal() == .OK, let url = panel.url {
            let name = url.lastPathComponent
            if name.localizedCaseInsensitiveContains("modern warfare 3") || name.localizedCaseInsensitiveContains("mw3") || name.localizedCaseInsensitiveContains("iw5") {
                installDir = url.path
            } else {
                installDir = url.appendingPathComponent("Call of Duty Modern Warfare 3").path
            }
        }
    }

    // MARK: Steam Sign-In Section

    private var steamSignInSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "qrcode")
                    .foregroundStyle(Color.accentColor)
                Text("Signs in once with the Steam mobile app QR code to download both 32-bit depots. Your Steam account name is never passed in process arguments or written to logs.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            if canOfferRevalidate {
                Toggle("Re-verify and repair existing files", isOn: $revalidate)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Active Download View

    private func activeDownloadView(_ dl: AppState.MW3DownloadProgress) -> some View {
        let overallPct = dl.displayOverallPercent
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text(activeTitle(dl))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if dl.stage == "downloading" && dl.depotIndex > 0 {
                        Text(overallPct > 0
                             ? String(format: "Depot %d of %d · %.1f%%", dl.depotIndex, dl.depotTotal, overallPct)
                             : "Depot \(dl.depotIndex) of \(dl.depotTotal)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                if dl.stage == "downloading" && overallPct > 0 {
                    ProgressView(value: overallPct, total: 100)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Download progress")
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityLabel(dl.stageMessage)
                }

                // 2-depot progress bar segments
                HStack(spacing: 6) {
                    depotPill(index: 1, title: "1. Base Content (~7.9 GB)", dl: dl)
                    depotPill(index: 2, title: "2. English Files (~7.3 GB)", dl: dl)
                }
                .padding(.top, 2)

                HStack(spacing: 8) {
                    Text(dl.currentFile.isEmpty ? dl.stageMessage : dl.currentFile)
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
            }
            .padding(12)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))

            if let prompt = state.mw3AuthPrompt {
                authPromptCard(prompt)
            } else if dl.stage == "waiting_signin" {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.regular)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Sign in to Steam")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Sign in to Steam and tick Remember me. Siliconium will close Steam and start downloading automatically.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Button("Open Steam Again") { state.openSteamLibrary() }
                        .controlSize(.small)
                        .disabled(!state.canOpenSteam)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1))
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("You can close this window and keep downloading in the background.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private func activeTitle(_ dl: AppState.MW3DownloadProgress) -> String {
        if dl.stage == "cancelling" || isCancelling { return "Cancelling download" }
        if state.mw3AuthPrompt != nil { return "Waiting for Steam sign-in" }
        switch dl.stage {
        case "waiting_signin": return "Waiting for Steam sign-in"
        case "installing_steam": return "Installing Steam for Windows"
        case "closing_steam": return "Closing Steam"
        case "verifying": return "Verifying Modern Warfare 3 files"
        case "downloading":
            if !dl.depotLabel.isEmpty { return dl.depotLabel }
            return "Downloading Modern Warfare 3"
        default:
            return "Preparing download"
        }
    }

    private func depotPill(index: Int, title: String, dl: AppState.MW3DownloadProgress) -> some View {
        let done = dl.stage == "verifying" || dl.stage == "done" || (dl.depotIndex > index)
        let active = dl.stage == "downloading" && dl.depotIndex == index
        let barColor: Color = done ? .green : (active ? Color.accentColor : Color.primary.opacity(0.14))
        return VStack(alignment: .leading, spacing: 3) {
            RoundedRectangle(cornerRadius: 2.5)
                .fill(barColor)
                .frame(height: 4)
            HStack(spacing: 4) {
                if done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(.green)
                }
                Text(title)
                    .font(.system(size: 10, weight: active ? .semibold : .regular))
                    .foregroundStyle(done ? .primary : (active ? .primary : .secondary))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func authPromptCard(_ prompt: AppState.MW3AuthPrompt) -> some View {
        switch prompt {
        case let .qr(width, height, bits):
            HStack(spacing: 16) {
                BO7QRCodeView(width: width, height: height, bits: bits)
                    .frame(width: 176, height: 176)
                    .accessibilityLabel("Steam sign-in QR code")
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                qrInstructions
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1))

        case let .qrURL(url):
            HStack(spacing: 16) {
                MW3URLQRCodeView(url: url)
                    .frame(width: 176, height: 176)
                    .accessibilityLabel("Steam sign-in QR code")
                    .padding(10)
                    .background(.white, in: RoundedRectangle(cornerRadius: 12))
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                qrInstructions
                Spacer(minLength: 0)
            }
            .padding(12)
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
            .padding(12)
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
            .padding(12)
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
            .padding(12)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var qrInstructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Scan with Steam", systemImage: "qrcode.viewfinder")
                .font(.system(size: 14, weight: .bold))
            Text("Open the Steam app on your phone, tap the shield icon and scan this code. Tap Sign In to start downloading.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sendAuthInput() {
        let code = authCodeInput
        guard !code.isEmpty else { return }
        authCodeInput = ""
        state.submitMW3AuthInput(code)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if isDownloading {
                Button(isCancelling ? "Cancelling…" : "Cancel Download", role: .destructive) {
                    state.cancelMW3Download()
                }
                .disabled(isCancelling)
                Spacer()
                Button("Hide and Keep Downloading") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isCancelling)
            } else {
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    state.startMW3Download(installDir: installDir, useQR: true, revalidate: revalidate)
                } label: {
                    Label(primaryButtonTitle, systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: Destination Validation & Disk Space Helpers

    private static func destinationValidationProblem(for path: String) -> String? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let url = URL(fileURLWithPath: trimmed).standardizedFileURL.resolvingSymlinksInPath()
        let low = url.path.lowercased()
        if low == "/" {
            return "Choose a dedicated subfolder, not the root directory."
        }
        if low.contains("/steamapps/common/") || low.hasSuffix("/steamapps/common") {
            return "Choose a folder outside Steam's steamapps/common directory so Steam cannot overwrite these 32-bit files."
        }
        let forbiddenPrefixes = ["/system", "/library", "/applications", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/dev"]
        for pref in forbiddenPrefixes {
            if low == pref || low.hasPrefix(pref + "/") {
                return "Choose a user or external drive folder outside macOS system directories."
            }
        }
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            for x64 in ["bink2w64.dll", "steam_api64.dll", "iw5mp_server.exe"] {
                if fm.fileExists(atPath: url.appendingPathComponent(x64).path) {
                    return "That folder contains Steam's 64-bit Modern Warfare 3 (\(x64)). Choose a separate folder."
                }
            }
        }
        return nil
    }

    private static func freeSpaceBytes(for path: String) -> Int64? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var url = URL(fileURLWithPath: trimmed)
        let fm = FileManager.default
        while !fm.fileExists(atPath: url.path) {
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            url = parent
        }
        if let vals = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            if let imp = vals.volumeAvailableCapacityForImportantUsage, imp > 0 {
                return imp
            }
            if let cap = vals.volumeAvailableCapacity, cap > 0 {
                return Int64(cap)
            }
        }
        return nil
    }
}

/// Renders a Steam QR URL using macOS CoreImage CIFilter.qrCodeGenerator().
private struct MW3URLQRCodeView: View {
    let url: String

    var body: some View {
        if let nsImage = Self.generateQRImage(from: url) {
            Image(nsImage: nsImage)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "qrcode")
                .font(.system(size: 64))
                .foregroundStyle(.black)
        }
    }

    private static func generateQRImage(from text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}
