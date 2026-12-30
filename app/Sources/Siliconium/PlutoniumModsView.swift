import AppKit
import SwiftUI

/// Unified Plutonium Mod Browser sheet for a single Plutonium game (T4, T5, T6, or IW5).
/// Displays curated GitHub-verified mods with 1-click install/remove, Zombies Declassified
/// natively styled as a first-class BO2 mod card, featured community mods (such as
/// Ashes of the Damned), live download/script progress, and a smart local `.zip` importer.
struct PlutoniumModsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let game: Game

    @State private var searchText = ""
    @State private var selectedFilter: ModFilter = .all
    @State private var pendingRemoval: InstalledPlutoniumMod?
    @State private var confirmZDInstall = false
    @State private var confirmZDRemove = false

    private enum ModFilter: Hashable {
        case all
        case installed
        case category(PlutoniumModCategory)

        var title: String {
            switch self {
            case .all: "All"
            case .installed: "Installed"
            case .category(let cat): cat.rawValue
            }
        }
    }

    private var catalogEntries: [PlutoniumModEntry] {
        PlutoniumModCatalog.entries(for: game, from: state.plutoniumModCatalog)
    }

    private var installedList: [InstalledPlutoniumMod] {
        state.installedMods(for: game)
    }

    private var installedByID: [String: InstalledPlutoniumMod] {
        Dictionary(uniqueKeysWithValues: installedList.map { ($0.id, $0) })
    }

    private var localImports: [InstalledPlutoniumMod] {
        installedList.filter { $0.isLocalImport }
    }

    private var availableCategories: [PlutoniumModCategory] {
        var seen = Set<PlutoniumModCategory>()
        var list: [PlutoniumModCategory] = []
        if game == .bo2 {
            seen.insert(.overhaul)
            list.append(.overhaul)
        }
        for entry in catalogEntries {
            if seen.insert(entry.category).inserted {
                list.append(entry.category)
            }
        }
        return list
    }

    private var filteredEntries: [PlutoniumModEntry] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return catalogEntries.filter { entry in
            switch selectedFilter {
            case .all: break
            case .installed:
                guard installedByID[entry.id] != nil else { return false }
            case .category(let cat):
                guard entry.category == cat else { return false }
            }
            guard !q.isEmpty else { return true }
            return entry.name.lowercased().contains(q)
                || entry.author.lowercased().contains(q)
                || entry.summary.lowercased().contains(q)
                || entry.tags.contains { $0.lowercased().contains(q) }
        }
    }

    private var showDeclassified: Bool {
        guard game == .bo2 else { return false }
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch selectedFilter {
        case .all: break
        case .installed:
            guard state.zdInstalled != nil else { return false }
        case .category(let cat):
            guard cat == .overhaul || cat == .zombies else { return false }
        }
        if q.isEmpty { return true }
        return "zombies declassified dlc5 bo1 waw maps logo-2k nacht verruckt shi no numa der riese kino five ascension shangri-la moon".contains(q)
    }

    private var isThisGameRunning: Bool {
        state.running == game
    }

    /// Standard Plutonium catalog installs only need the prefix ready and THIS game not running.
    private var modActionsLocked: Bool {
        !state.prefixReady || state.plutoniumModProgress != nil || state.zdProgress != nil || isThisGameRunning
    }

    /// Zombies Declassified also requires the Black Ops II game folder to be configured.
    private var declassifiedLocked: Bool {
        modActionsLocked || !state.folderUsable(for: .bo2)
    }

    private var lockBannerMessage: String? {
        if !state.prefixReady {
            return "Finish Plutonium setup first before installing or importing mods."
        }
        if isThisGameRunning {
            return "Close \(game.title) to install, import, or remove \(game.title) mods."
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.2)

            if let prog = state.plutoniumModProgress {
                modProgressBanner(prog)
                Divider().opacity(0.15)
            } else if let zdProg = state.zdProgress {
                zdProgressBanner(zdProg)
                Divider().opacity(0.15)
            } else if let scriptProgress = state.progress {
                scriptProgressBanner(scriptProgress)
                Divider().opacity(0.15)
            }

            if let banner = lockBannerMessage {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.26))
                    Text(banner)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 9)
                .background(Color(red: 0.96, green: 0.77, blue: 0.26).opacity(0.12))
                Divider().opacity(0.15)
            }

            if let err = state.plutoniumModError ?? state.error {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Dismiss") {
                        state.plutoniumModError = nil
                        state.error = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(.orange.opacity(0.14))
                Divider().opacity(0.15)
            }

            filterBar
                .padding(.horizontal, 20)
                .padding(.vertical, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if showDeclassified {
                        declassifiedUnifiedCard
                    }

                    ForEach(filteredEntries) { entry in
                        PlutoniumModCard(
                            entry: entry,
                            installed: installedByID[entry.id],
                            isDisabled: modActionsLocked,
                            onInstall: { state.installPlutoniumMod(entry, for: game) },
                            onRemove: { if let inst = installedByID[entry.id] { pendingRemoval = inst } },
                            onImportZip: { state.importPlutoniumModZip(for: game) }
                        )
                    }

                    if !localImports.isEmpty && (selectedFilter == .all || selectedFilter == .installed) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Imported Local Mods")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.7))
                                .padding(.top, 6)
                            ForEach(localImports) { mod in
                                importedModRow(mod)
                            }
                        }
                    }

                    if filteredEntries.isEmpty && !showDeclassified && localImports.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "shippingbox")
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.35))
                            Text("No matching mods")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.8))
                            Text("Try another filter or import any downloaded .zip mod with Import ZIP…")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.6))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 22)
            }
        }
        .frame(width: 760, height: 610)
        .background(Color(red: 0.10, green: 0.11, blue: 0.14))
        .preferredColorScheme(.dark)
        .onAppear {
            state.refreshPlutoniumMods(for: game)
            if game == .bo2 { state.refreshZD() }
        }
        .confirmationDialog(
            "Remove \(pendingRemoval?.name ?? "mod")?",
            isPresented: Binding(
                get: { pendingRemoval != nil },
                set: { if !$0 { pendingRemoval = nil } }
            )
        ) {
            Button("Remove Mod", role: .destructive) {
                if let mod = pendingRemoval {
                    state.uninstallPlutoniumMod(mod, for: game)
                }
                pendingRemoval = nil
            }
            Button("Cancel", role: .cancel) { pendingRemoval = nil }
        } message: {
            if let mod = pendingRemoval {
                Text("Deletes \(mod.ownedRelativePaths.joined(separator: ", ")) from \(game.title)'s Plutonium storage. Your base game files are not touched.")
            }
        }
        .confirmationDialog("Install Zombies Declassified?", isPresented: $confirmZDInstall) {
            Button(state.zdInstalled == nil ? "Install (~9 GB)" : "Update / Repair") {
                state.zombiesDeclassified("install")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Downloads about 9 GB from Logo-2K's official GitHub release (resumes if interrupted), verifies every file via SHA-256, and backs up any replaced Black Ops II sound file.")
        }
        .confirmationDialog("Remove Zombies Declassified?", isPresented: $confirmZDRemove) {
            Button("Remove Mod", role: .destructive) {
                state.zombiesDeclassified("remove")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Moves Zombies Declassified's files to the Trash and restores any original Black Ops II files it replaced.")
        }
    }

    // MARK: - Unified Zombies Declassified Card (Same Design Language as All Other Mod Cards)

    private var declassifiedUnifiedCard: some View {
        let installedVersion = state.zdInstalled
        let latestVersion = state.zdLatest
        let hasUpdate = installedVersion != nil && latestVersion != nil && latestVersion != installedVersion
        let displayVersion = installedVersion ?? latestVersion ?? "Official Release"
        let sourceURL = URL(string: "https://github.com/Logo-2K/zombies-declassified")!

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "moon.stars.fill")
                    .font(.system(size: 17))
                    .foregroundStyle(Color(red: 0.96, green: 0.77, blue: 0.26))
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text("Zombies Declassified (DLC 5)")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        Label("Popular", systemImage: "star.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .foregroundStyle(Color(red: 0.98, green: 0.82, blue: 0.32))
                            .background(Color(red: 0.96, green: 0.77, blue: 0.26).opacity(0.15), in: Capsule())
                        if let v = installedVersion {
                            Label("Installed (\(v))", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(Color(red: 0.30, green: 0.84, blue: 0.50))
                                .background(Color(red: 0.30, green: 0.84, blue: 0.50).opacity(0.16), in: Capsule())
                        }
                        if hasUpdate, let latest = latestVersion {
                            Label("Update \(latest)", systemImage: "arrow.up.circle.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(Color(red: 0.35, green: 0.75, blue: 1))
                                .background(Color(red: 0.35, green: 0.75, blue: 1).opacity(0.16), in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        Text("by Logo-2K")
                        Text("·")
                        Text(displayVersion)
                        Text("·")
                        Text("~9 GB")
                        Text("·")
                        Text("Overhaul")
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))

                    Text("Black Ops II's unreleased \"DLC 5\": Nacht der Untoten, Verrückt, Shi No Numa, Der Riese, Kino der Toten, \"Five\", Ascension, Shangri-La, and Moon ported to Black Ops II. Verified via SHA-256 with resumable downloads and automatic backups (requires full BO2 with DLC).")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)

                    HStack(spacing: 5) {
                        Image(systemName: "play.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                        Text("Launch Black Ops II (Zombies) → Mods → dlc5.")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.68))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 6) {
                    if installedVersion == nil {
                        Button { confirmZDInstall = true } label: {
                            Label("Install", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(declassifiedLocked)
                    } else {
                        if hasUpdate {
                            Button { confirmZDInstall = true } label: {
                                Label("Update", systemImage: "arrow.up.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(declassifiedLocked)
                        }
                        HStack(spacing: 6) {
                            Button("Verify") { state.zombiesDeclassified("verify") }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(declassifiedLocked)
                            Button("Remove…", role: .destructive) { confirmZDRemove = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(declassifiedLocked)
                        }
                    }

                    Button { NSWorkspace.shared.open(sourceURL) } label: {
                        Label("Source", systemImage: "link")
                            .font(.system(size: 10.5))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.55))
                    .help(sourceURL.absoluteString)
                }
            }
        }
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Header & Banners

    private var header: some View {
        HStack(spacing: 14) {
            ElementTile(game: game, size: 38).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(game.title) Mods")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                Text("storage/\(game.plutoniumID ?? "")/mods · Verified safe archives")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { state.refreshRemotePlutoniumCatalog(force: true) } label: {
                if state.plutoniumCatalogRefreshing {
                    ProgressView().controlSize(.small).frame(width: 14, height: 14)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.bordered)
            .disabled(state.plutoniumCatalogRefreshing)
            .accessibilityLabel("Refresh mod catalog")
            .help("Fetch the latest plutonium-mods.json catalog from GitHub.")

            Button { state.importPlutoniumModZip(for: game) } label: {
                Label("Import ZIP…", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
            .disabled(modActionsLocked)
            .help("Import a downloaded .zip mod (Ashes of the Damned, UGX-Mods, Plutonium Forum) into \(game.title).")

            Button { state.openPlutoniumModsFolder(for: game) } label: {
                Label("Mods Folder", systemImage: "folder")
            }
            .buttonStyle(.bordered)
            .disabled(!state.prefixReady)
            .help("Open \(game.title)'s Plutonium mods folder in Finder.")

            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func modProgressBanner(_ prog: PlutoniumModInstallProgress) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("\(prog.modName) — \(prog.stage)")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if prog.bytesDownloaded > 0 {
                        let got = ByteCountFormatter.string(fromByteCount: prog.bytesDownloaded, countStyle: .file)
                        let speedText = prog.bytesPerSecond >= 1024
                            ? " · \(ByteCountFormatter.string(fromByteCount: Int64(prog.bytesPerSecond), countStyle: .file))/s"
                            : ""
                        if prog.bytesTotal > 0 {
                            let tot = ByteCountFormatter.string(fromByteCount: prog.bytesTotal, countStyle: .file)
                            Text("\(got) / \(tot)\(speedText)")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        } else {
                            Text("\(got)\(speedText)")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.75))
                        }
                    }
                }
                if let frac = prog.fraction {
                    ProgressView(value: frac, total: 1.0)
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0.35, green: 0.75, blue: 1))
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(Color(red: 0.35, green: 0.75, blue: 1))
                }
            }
            Button("Cancel") { state.cancelPlutoniumModInstall() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.white.opacity(0.05))
    }

    private func zdProgressBanner(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).tint(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text("Zombies Declassified")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                Text(text)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Cancel") { state.cancelZombiesDeclassified() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.white.opacity(0.05))
    }

    private func scriptProgressBanner(_ text: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small).tint(.white)
            Text(text)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer()
            if state.running == nil {
                Button("Cancel") { state.cancelActiveSetupTask() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(.white.opacity(0.05))
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.5))
                TextField("Search \(game.title) mods…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
            .frame(maxWidth: 220)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    filterChip(.all)
                    filterChip(.installed, badge: installedCountForGame)
                    ForEach(availableCategories) { cat in
                        filterChip(.category(cat))
                    }
                }
            }
        }
    }

    private var installedCountForGame: Int {
        installedList.count + (game == .bo2 && state.zdInstalled != nil ? 1 : 0)
    }

    private func filterChip(_ filter: ModFilter, badge: Int? = nil) -> some View {
        let active = selectedFilter == filter
        return Button { selectedFilter = filter } label: {
            HStack(spacing: 4) {
                Text(filter.title)
                if let badge, badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.white.opacity(active ? 0.25 : 0.12), in: Capsule())
                }
            }
            .font(.system(size: 11, weight: active ? .semibold : .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .foregroundStyle(active ? .white : .white.opacity(0.75))
            .background(active ? Color.accentColor.opacity(0.85) : .white.opacity(0.07), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func importedModRow(_ mod: InstalledPlutoniumMod) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "doc.zipper")
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 28, height: 28)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(mod.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Local Import")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.white.opacity(0.10), in: Capsule())
                        .foregroundStyle(.white.opacity(0.75))
                }
                Text(mod.howToPlay)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.68))
            }
            Spacer()
            Button("Remove…", role: .destructive) { pendingRemoval = mod }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(modActionsLocked)
        }
        .padding(12)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct PlutoniumModCard: View {
    let entry: PlutoniumModEntry
    let installed: InstalledPlutoniumMod?
    let isDisabled: Bool
    let onInstall: () -> Void
    let onRemove: () -> Void
    let onImportZip: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: entry.category.symbol)
                    .font(.system(size: 17))
                    .foregroundStyle(entry.featured ? Color(red: 0.96, green: 0.77, blue: 0.26) : .white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(entry.name)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                        if entry.featured {
                            Label("Popular", systemImage: "star.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(Color(red: 0.98, green: 0.82, blue: 0.32))
                                .background(Color(red: 0.96, green: 0.77, blue: 0.26).opacity(0.15), in: Capsule())
                        }
                        if installed != nil {
                            Label("Installed", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .foregroundStyle(Color(red: 0.30, green: 0.84, blue: 0.50))
                                .background(Color(red: 0.30, green: 0.84, blue: 0.50).opacity(0.16), in: Capsule())
                        }
                    }

                    HStack(spacing: 6) {
                        Text("by \(entry.author)")
                        Text("·")
                        Text(entry.version)
                        Text("·")
                        Text(entry.sizeText)
                        Text("·")
                        Text(entry.category.rawValue)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))

                    Text(entry.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.86))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)

                    HStack(spacing: 5) {
                        Image(systemName: "play.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(entry.howToPlay)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.68))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 2)
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 6) {
                    if installed != nil {
                        Button("Remove…", role: .destructive) { onRemove() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(isDisabled)
                    } else if entry.isExternal {
                        Button {
                            if let url = URL(string: entry.sourceURL) {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Label("Get Download", systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button { onImportZip() } label: {
                            Label("Import ZIP…", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(isDisabled)
                    } else {
                        Button { onInstall() } label: {
                            Label("Install", systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(isDisabled)
                    }

                    if !entry.isExternal, let url = URL(string: entry.sourceURL) {
                        Button { NSWorkspace.shared.open(url) } label: {
                            Label("Source", systemImage: "link")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.white.opacity(0.55))
                        .help(entry.sourceURL)
                    }
                }
            }
        }
        .padding(14)
        .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
    }
}
