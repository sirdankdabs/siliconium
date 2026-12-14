import AppKit
import SwiftUI

// MARK: - Settings, Info, Log & Setup Note

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    let game: Game
    var close: () -> Void
    @State private var fps = "monitor"
    @State private var patches: [String: Bool] = [:]
    @State private var deadzone = 0.08
    @State private var name = "Player"
    @State private var mods = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(game.title) settings").font(.system(size: 15, weight: .bold))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close without saving")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            form
            Divider()
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button("Save") { save(); close() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 540, height: 560)
        .onAppear(perform: load)
    }

    private var form: some View {
        Form {
            if let folder = state.folder(for: game) {
                Section("Game folder") {
                    HStack {
                        Text(folder.path).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        if game.usesPlutonium || game == .iw4 || game == .cod4x || game == .iw7mod || game == .horizonmw || game == .iw8mod || game == .boiii {
                            Button("Change…") {
                                state.chooseFolder(for: game)
                                close()
                            }
                            .disabled(state.running != nil || state.progress != nil)
                        }
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    }
                }
            }
            Section("Play") {
                if !game.usesPlutonium && game != .cod4x && game != .iw7mod && game != .horizonmw && game != .iw8mod && game != .ownFiles {
                    TextField("Player name (offline)", text: $name)
                }
                Picker("Frame-rate cap", selection: $fps) {
                    Text("Monitor's refresh rate").tag("monitor")
                    Text("240").tag("240"); Text("160").tag("160"); Text("120").tag("120")
                    Text("80").tag("80"); Text("60").tag("60"); Text("No cap").tag("0")
                }
            }
            if game == .iw5 {
                Section("Display") {
                    Text("Resolution and anti-aliasing are in the game's Video options. Siliconium starts Modern Warfare 3 at your display's size with 2x anti-aliasing for smooth frame rates; raise them there if you want more detail.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(Patch.for(game)) { patch in
                    HStack(spacing: 6) {
                        Toggle(patch.title, isOn: Binding(get: { patches[patch.key] ?? true },
                                                         set: { patches[patch.key] = $0 }))
                        InfoButton(text: patch.info)
                    }
                }
            } header: {
                HStack {
                    Text("Patches")
                    Spacer()
                    Button("Turn all on") { for p in Patch.for(game) { patches[p.key] = true } }
                        .buttonStyle(.link).font(.system(size: 11))
                }
            } footer: {
                Text("All patches are on by default. Changes apply the next time the game starts.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if game == .bo2 {
                Section("Shaders") {
                    HStack {
                        Text("Open one map offline in Plutonium to cache common shaders. The game closes automatically. New areas and effects may still flash briefly.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        BO2ShaderMenu(folder: state.folder(for: game)) { map in
                            save()
                            close()
                            state.prepareShaders(.bo2, map: map)
                        }
                        .disabled(!state.plutoniumInstalled || !state.engineInstalled || state.running != nil || state.progress != nil)
                    }
                }
            }
            if game == .waw || game == .bo1 || game == .iw4 {
                Section("Shaders") {
                    HStack {
                        Text("Loads every map once, offline, so its shaders are ready: the first time you play a map, the map and the weapons appear complete. About 1–2 minutes per map; the game opens and closes by itself.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Prepare all maps") {
                            save()
                            close()
                            state.prepareShaders(game)
                        }
                        .disabled(state.running != nil || state.progress != nil || state.folder(for: game) == nil)
                    }
                }
            }
            Section("Controller") {
                if game == .iw5 {
                    Text("Plutonium supports Xbox controllers. Modern Warfare 3 keeps its stick settings in the game (Options → Controls → Gamepad).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .boiii {
                    Text("Connect the controller before starting BOIII. For Bluetooth, including Switch Pro, check Input Monitoring using the link below.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .iw4 {
                    Text("Modern Warfare 2 keeps its controller settings in the game (Options → Controls).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .iw7mod {
                    Text("Infinite Warfare has its own controller support: it asks to switch to the gamepad when one is connected, and keeps its controller settings in the game (Options → Controls).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .horizonmw {
                    Text("Modern Warfare Remastered (Horizon MW) has native controller support: connect an Xbox or PlayStation controller and configure its settings in-game (Options → Controls).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .iw8mod {
                    Text("Modern Warfare (2019) via IW8-Mod has native controller support: connect an Xbox or PlayStation controller and select Controller as your aiming input device in-game.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .cod4x {
                    Text("Call of Duty 4 has no controller support on PC: Siliconium plays your controller as keyboard and mouse, as for Steam's Call of Duty 4 (the keyboard keeps your own bindings).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                } else if game == .ownFiles {
                    Text("Call of Duty, United Offensive, Call of Duty 2, Call of Duty 4, Modern Warfare 2 and Modern Warfare 3 use Siliconium's controller mapping automatically (or native controller support with IW3SP-MOD / IW-Pad). World at War uses native controller support on patched 1.2+/1.7 builds, and Siliconium's controller mapping (or native controller support with console aim assist via IW-Pad) on original 1.0 retail builds. Black Ops II, Ghosts, Advanced Warfare, Modern Warfare Remastered, WWII, Modern Warfare (2019) and Modern Warfare 2 Remastered use native controller support.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    HStack {
                        Text("Stick deadzone (World at War, Black Ops II)")
                        Slider(value: $deadzone, in: 0.02...0.25, step: 0.01)
                        Text(String(format: "%.2f", deadzone)).monospacedDigit().frame(width: 36)
                    }
                } else {
                    HStack {
                        Text("Stick deadzone")
                        Slider(value: $deadzone, in: 0.02...0.25, step: 0.01)
                        Text(String(format: "%.2f", deadzone)).monospacedDigit().frame(width: 36)
                    }
                }
                Button("Bluetooth controller help…") { state.checkBluetoothController(force: true) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            if game.usesPlutonium {
                Section("LAN") {
                    TextField("LAN player name", text: $name)
                    if game == .bo2 {
                        TextField("Extra arguments, e.g. +set fs_game mods/dlc5", text: $mods)
                    }
                    Menu("Play on LAN") {
                        ForEach(game.modes) { mode in
                            Button(mode.title) {
                                save()
                                close()
                                state.play(game, mode: mode, lan: true)
                            }
                        }
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func load() {
        let s = state.settings
        fps = s["MAXFPS"] ?? "monitor"
        for p in Patch.for(game) { patches[p.key] = s[p.key] != p.offValue }
        deadzone = Double(s["STICK_DEADZONE"] ?? "") ?? 0.08
        name = s["PLAYER_NAME"] ?? "Player"
        mods = s["BO2_MODS"] ?? ""
    }

    private func save() {
        state.settings["MAXFPS"] = fps == "monitor" ? nil : fps
        for p in Patch.for(game) { state.settings[p.key] = (patches[p.key] ?? true) ? nil : p.offValue }
        state.settings["STICK_DEADZONE"] = String(format: "%.2f", deadzone)
        state.settings["PLAYER_NAME"] = name
        state.settings["BO2_MODS"] = mods
        state.settings.save()
        state.refreshStatusSnapshot()
    }
}

/// Per-title settings panel for Steam Library and Offline ("Your Own Game Files") games.
struct SteamTitleSettingsView: View {
    @EnvironmentObject var state: AppState
    let target: SteamSettingsTarget
    var close: () -> Void
    @State private var fps = "global"
    @State private var q3Res = "native"
    @State private var customWidth = ""
    @State private var customHeight = ""
    @State private var wmglStretch = "1"
    @State private var wawIcons = "auto"
    @State private var patches: [String: Bool] = [:]

    private var titlePatches: [SteamTitlePatch] {
        SteamTitlePatch.forTitle(target.id, isOffline: target.isOffline)
    }
    private var maxFpsKey: String { "STEAM_\(target.id.uppercased())_MAXFPS" }
    private var q3ResKey: String { "STEAM_\(target.id.uppercased())_Q3_RES" }
    private var wmglStretchKey: String { "STEAM_\(target.id.uppercased())_WMGL_STRETCH" }
    private var globalMaxFps: String? { state.settings["MAXFPS"] }
    private var isQ3Title: Bool { target.id == "cod1" || target.id == "uo" || target.id == "cod2" }
    private var isCoD1GLTitle: Bool { target.id == "cod1" || target.id == "uo" }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(target.title) settings").font(.system(size: 15, weight: .bold))
                Spacer()
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 20)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Close without saving")
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
            form
            Divider()
            HStack {
                Spacer()
                Button("Cancel", action: close)
                Button("Save") { save(); close() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 540, height: (target.id == "bo7" || target.id == "mw19") ? 640 : 560)
        .onAppear {
            load()
            if target.id == "bo7" || target.id == "mw19" { state.refreshBO7Status() }
        }
    }

    private var form: some View {
        Form {
            if let path = target.folderPath, !path.isEmpty {
                let folder = URL(fileURLWithPath: path)
                Section("Game folder") {
                    HStack {
                        Text(folder.path).font(.system(size: 11)).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        if target.id == "bo7" {
                            Button("Change…") { state.locateBO7Folder() }
                        }
                    }
                }
            }
            if target.id == "bo7" {
                Section("Apple Game Porting Toolkit 4 (D3DMetal 4)") {
                    BO7GPTK4Card(compact: true)
                }
            } else if target.id == "mw19" {
                Section("Apple Game Porting Toolkit 4 (D3DMetal 4)") {
                    BO7GPTK4Card(compact: true, gameLabel: "Call of Duty: Modern Warfare")
                }
            }
            if target.id != "bo7" {
            Section("Play") {
                Picker("Frame-rate cap", selection: $fps) {
                    if let g = globalMaxFps {
                        Text("Global default (\(g == "0" ? "No cap" : "\(g) FPS"))").tag("global")
                        Text("Monitor's refresh rate").tag("auto")
                    } else {
                        Text("Monitor's refresh rate").tag("global")
                    }
                    if isQ3Title { Text("250 (max COD1Plus)").tag("250") }
                    Text("240").tag("240")
                    Text("160").tag("160")
                    if isQ3Title { Text("125 (classic Q3)").tag("125") }
                    Text("120").tag("120")
                    Text("80").tag("80")
                    Text("60").tag("60")
                    Text("No cap").tag("0")
                }
                if target.id == "cod1" {
                    Text("When COD1Plus (1.6X) or COD1Plus+IWPad is selected for Multiplayer, competitive rulesets clamp com_maxfps to 43–250 (250 or No cap runs at the maximum 250 FPS; 125 or your display's refresh rate is also supported).")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if isCoD1GLTitle {
                    Picker("Resolution", selection: $q3Res) {
                        Text("Native (display size)").tag("native")
                        Text("1440×1080 (4:3)").tag("1440x1080")
                        Text("1280×960 (4:3)").tag("1280x960")
                        Text("1024×768 (4:3)").tag("1024x768")
                        Text("Custom…").tag("custom")
                    }
                    if q3Res == "custom" {
                        HStack(spacing: 8) {
                            Text("Custom size")
                            Spacer()
                            TextField("Width", text: $customWidth)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 74)
                            Text("×").foregroundStyle(.secondary)
                            TextField("Height", text: $customHeight)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 74)
                        }
                        Text("Enter any width × height (e.g. 1440 × 1080), or leave blank to keep whatever you set in-game or in config_mp.cfg.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    if q3Res != "native" {
                        Picker("4:3 scaling", selection: $wmglStretch) {
                            Text("Stretched (fullscreen)").tag("1")
                            Text("Black bars (keep aspect)").tag("0")
                        }
                    }
                }
            }
            }
            Section {
                ForEach(titlePatches) { patch in
                    HStack(spacing: 6) {
                        Toggle(patch.title, isOn: Binding(get: { patches[patch.key] ?? patch.defaultOn },
                                                         set: { patches[patch.key] = $0 }))
                        InfoButton(text: patch.info)
                    }
                }
            } header: {
                HStack {
                    Text("Patches")
                    Spacer()
                    Button("Reset to defaults") {
                        fps = "global"
                        q3Res = "native"
                        customWidth = ""
                        customHeight = ""
                        wmglStretch = "1"
                        for p in titlePatches { patches[p.key] = fallbackState(for: p, in: state.settings) }
                    }
                    .buttonStyle(.link).font(.system(size: 11))
                }
            } footer: {
                Text("Changes apply to \(target.title) on the next launch. Per-game toggles override global defaults only when changed.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Section("Controller") {
                if target.id == "waw" {
                    Picker("IW-Pad button icons", selection: $wawIcons) {
                        Text("Automatic").tag("auto")
                        Text("Xbox").tag("xbox")
                        Text("PlayStation").tag("playstation")
                    }
                }
                Text(controllerNote)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Button("Bluetooth controller help…") { state.checkBluetoothController(force: true) }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
            if target.id == "bo7" {
                Section("Black Ops 7 Runtime") {
                    Text("Runs in its own isolated Native Rosetta 2 + Wine 11.0 prefix (prefix-bo7-native) with Apple GPTK 4 (D3DMetal 4) and Bridgeplay 2x Frame Generation, without touching Modern Warfare (2019), IW8-Mod, Steam, or Plutonium.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Reset BO7 Wine Prefix…", role: .destructive) {
                        state.resetBO7Runtime()
                        close()
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            } else if target.id == "mw19" {
                Section("Modern Warfare (2019) Runtime") {
                    Text("Runs in its own isolated Native Rosetta 2 + Wine 11.0 prefix (prefix-mw19-native) with Apple GPTK 4 (D3DMetal 4) and Siliconium's Rosetta 2 HINT_NOP & Bink2 cutscene fixes, completely isolated from Black Ops 7, IW8-Mod (Warzone), Steam, and Plutonium. Your game folder is never modified.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("Reset MW2019 Wine Prefix…", role: .destructive) {
                        state.resetMW19Runtime()
                        close()
                    }
                    .disabled(state.running != nil || state.progress != nil)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private var controllerNote: String {
        switch target.id {
        case "cod1", "uo", "cod2":
            "Uses Siliconium's controller mapping by default, or native gamepad support with console aim assist, button prompts, and controller settings (Options > Controls > Look) when IW-Pad is selected for Campaign."
        case "cod4":
            "Call of Duty 4 uses Siliconium's controller mapping by default, or native gamepad support with aim assist when IW3SP-MOD is selected for Campaign."
        case "waw":
            "Button icons apply to IW-Pad in Campaign and Zombies on compatible older builds. Connect your controller before launch for automatic detection. Multiplayer and builds with built-in controller support use their usual prompts."
        case "bo3":
            "Connect your controller before opening Steam. For a Bluetooth Switch Pro, Xbox or PlayStation controller, check Input Monitoring using the link below. If input doubles, check whether Steam Input is also mapping the controller."
        case "mw2", "mw3":
            "Uses Siliconium's controller mapping by default, or native gamepad support with aim assist when IW-Pad is selected for Campaign."
        default:
            "\(target.title) has native controller support: connect an Xbox or PlayStation controller and configure gamepad options inside the game."
        }
    }

    private func isOn(_ value: String?, for patch: SteamTitlePatch) -> Bool {
        guard let value else { return patch.defaultOn }
        return value != patch.offValue
    }

    private func fallbackState(for patch: SteamTitlePatch, in s: Settings) -> Bool {
        guard let fb = patch.fallbackKey else { return patch.defaultOn }
        return isOn(s[fb], for: patch)
    }

    private func load() {
        let s = state.settings
        if target.id == "waw" {
            wawIcons = s["WAW_IWPAD_ICONS"] ?? "auto"
        }
        if let v = s[maxFpsKey] {
            fps = (v == "auto" && globalMaxFps == nil) ? "global" : v
        } else {
            fps = "global"
        }
        if isCoD1GLTitle {
            let savedRes = s[q3ResKey] ?? ""
            switch savedRes {
            case "", "native":
                q3Res = "native"; customWidth = ""; customHeight = ""
            case "1440x1080", "1280x960", "1024x768":
                q3Res = savedRes; customWidth = ""; customHeight = ""
            case "custom":
                q3Res = "custom"; customWidth = ""; customHeight = ""
            default:
                let parts = savedRes.split(separator: "x", maxSplits: 1)
                if parts.count == 2, Int(parts[0]) != nil, Int(parts[1]) != nil {
                    q3Res = "custom"
                    customWidth = String(parts[0])
                    customHeight = String(parts[1])
                } else {
                    q3Res = "native"; customWidth = ""; customHeight = ""
                }
            }
            wmglStretch = s[wmglStretchKey] == "0" ? "0" : "1"
        }
        for p in titlePatches {
            if let explicit = s[p.key] {
                patches[p.key] = isOn(explicit, for: p)
            } else {
                patches[p.key] = fallbackState(for: p, in: s)
            }
        }
    }

    private func save() {
        let s = state.settings
        if target.id == "waw" {
            state.settings["WAW_IWPAD_ICONS"] = wawIcons == "auto" ? nil : wawIcons
        }
        if fps == "global" {
            state.settings[maxFpsKey] = nil
        } else if fps == "auto" {
            state.settings[maxFpsKey] = globalMaxFps != nil ? "auto" : nil
        } else {
            state.settings[maxFpsKey] = fps
        }
        if isCoD1GLTitle {
            switch q3Res {
            case "native":
                state.settings[q3ResKey] = nil
                state.settings[wmglStretchKey] = nil
            case "custom":
                let w = Int(customWidth.trimmingCharacters(in: .whitespaces)) ?? 0
                let h = Int(customHeight.trimmingCharacters(in: .whitespaces)) ?? 0
                if w >= 320 && h >= 240 && w <= 7680 && h <= 4320 {
                    state.settings[q3ResKey] = "\(w)x\(h)"
                } else {
                    state.settings[q3ResKey] = "custom"
                }
                state.settings[wmglStretchKey] = wmglStretch == "0" ? "0" : nil
            default:
                state.settings[q3ResKey] = q3Res
                state.settings[wmglStretchKey] = wmglStretch == "0" ? "0" : nil
            }
        }
        for p in titlePatches {
            let desired = patches[p.key] ?? p.defaultOn
            let inherited = fallbackState(for: p, in: s)
            if desired == inherited {
                state.settings[p.key] = nil
            } else {
                state.settings[p.key] = desired ? p.onValue : p.offValue
            }
        }
        state.settings.save()
        state.refreshStatusSnapshot()
    }
}

struct InfoButton: View {
    let text: String
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "info.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(text)
        .popover(isPresented: $shown, arrowEdge: .trailing) {
            Text(text)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
                .padding(12)
        }
    }
}

struct LogView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var logStore: LogStore
    @Environment(\.dismiss) private var dismiss

    /// Privacy-safe system summary so bug reports immediately show OS, chip,
    /// RAM, Rosetta, engine/x87 versions, prefixes, and free disk space.
    private var diagnosticHeader: String {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let chip = Paths.cpuBrand()
        let ramGB = Int((Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0).rounded())
        let rosetta = state.rosettaInstalled ? "yes" : "no"
        let info = state.engineInfo
        let eng = state.engineInstalled ? (info["base"] ?? info["crossover"].map { "CrossOver \($0)" } ?? "installed") : "not installed"
        let kitV = info["kit"] ?? state.kitVersion ?? "?"
        let x87 = info["x87sidecar"] ?? "none"
        let disp: String = {
            guard let d = state.display else { return "unknown" }
            let mode = d.plan == "kept" ? (d.keepMode == "1" ? "Smart HiDPI" : "HiDPI") : d.plan
            return "\(d.gameWidth)x\(d.gameHeight) @ \(d.gameHz) Hz (\(mode))"
        }()
        let fm = FileManager.default
        let pMain = state.prefixReady ? "ready" : "none"
        let pSteam = fm.fileExists(atPath: Paths.steamPrefix.appendingPathComponent("system.reg").path) ? "ready" : "none"
        let pBnet = fm.fileExists(atPath: Paths.home.appendingPathComponent("prefix-battlenet/system.reg").path) ? "ready" : "none"
        let disk = Paths.freeDiskGB().map { "\($0) GB free" } ?? "unknown"
        var line3 = "Prefixes: main=\(pMain), steam=\(pSteam), battlenet=\(pBnet) · Disk: \(disk)"
        if Paths.usesIsolatedHome { line3 += " · Storage: isolated (special char in home path)" }
        return """
        Siliconium \(state.appVersion) · macOS \(os) · \(chip) · \(ramGB) GB RAM · Rosetta 2: \(rosetta)
        Engine: \(eng) (kit \(kitV)) · x87sidecar: \(x87) · Display: \(disp)
        \(line3)
        """
    }

    /// Most recent setup/error log modified in the last 10 minutes if an error
    /// message did not explicitly name a `logs/*.log` file (e.g. Steam setup).
    private var recentErrorLogName: String? {
        guard state.errorLog == nil, state.error != nil else { return nil }
        let logsDir = Paths.home.appendingPathComponent("logs")
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: logsDir, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles) else { return nil }
        let cutoff = Date().addingTimeInterval(-600)
        let newest = urls
            .filter { ($0.pathExtension == "log" || $0.pathExtension == "txt") && $0.lastPathComponent != "displaymode.log" }
            .compactMap { url -> (URL, Date)? in
                guard let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                      d >= cutoff else { return nil }
                return (url, d)
            }
            .max { $0.1 < $1.1 }
        return newest.map { "logs/\($0.0.lastPathComponent)" }
    }

    /// System summary, the app's own output, and the end of the relevant log
    /// file — automatically scrubbed of the user's home directory and username.
    private var text: String {
        var parts: [String] = [diagnosticHeader]
        if !logStore.lines.isEmpty { parts.append(logStore.lines.joined(separator: "\n")) }
        if let name = state.errorLog ?? recentErrorLogName {
            let url = Paths.home.appendingPathComponent(name)
            if let data = try? Data(contentsOf: url) {
                let t = String(decoding: data, as: UTF8.self)
                let lines = t.split(separator: "\n", omittingEmptySubsequences: false).suffix(300)
                parts.append("— \(name)\n" + (t.isEmpty ? "(empty)" : lines.joined(separator: "\n")))
            } else {
                parts.append("— \(name)\n(not found)")
            }
        }
        return Paths.redact(parts.joined(separator: "\n\n"))
    }

    var body: some View {
        VStack(alignment: .leading) {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(text)
                        .font(.system(size: 11, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id("end")
                }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Open Logs Folder") { Paths.showLogs() }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 700, height: 440)
    }
}

// MARK: - Setup note

struct SetupNoteView: View {
    @ObservedObject var model: SetupNoteModel
    var heightChanged: (CGFloat) -> Void
    var showApp: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ProgressView().controlSize(.small).padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text("Plutonium").font(.system(size: 12.5, weight: .semibold))
                Text(model.step)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                Text(model.hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(3)
                Button("Show Siliconium", action: showApp)
                    .buttonStyle(.link)
                    .font(.system(size: 10.5))
            }
        }
        .padding(14)
        .frame(width: 360, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heightChanged($0) }
    }
}

/// Only scan when the BO2 settings are open. The shell launcher uses the
/// same list of fastfiles and Zombies launch parameters.
private struct BO2ShaderMenu: View {
    let folder: URL?
    let prepare: (String) -> Void
    private struct Map: Identifiable, Sendable {
        let id: String
        let title: String
    }
    @State private var maps: [Map] = []

    var body: some View {
        Menu("Prepare a map") {
            ForEach(["mp_", "zm_"], id: \.self) { prefix in
                let choices = maps.filter { $0.id.hasPrefix(prefix) }
                if !choices.isEmpty {
                    Menu(prefix == "mp_" ? "Multiplayer" : "Zombies") {
                        ForEach(choices) { map in
                            Button(map.title) { prepare(map.id) }
                        }
                    }
                }
            }
        }
        .fixedSize()
        .disabled(maps.isEmpty)
        .task(id: folder) {
            guard let folder else { maps = []; return }
            let found = await Task.detached(priority: .utility) {
                Self.installedMaps(in: folder)
            }.value
            if !Task.isCancelled { maps = found }
        }
    }

    nonisolated private static func installedMaps(in folder: URL) -> [Map] {
        let fm = FileManager.default
        let list = Paths.kit.appendingPathComponent("tools/bo2-maps.txt")
        guard let text = try? String(contentsOf: list, encoding: .utf8) else { return [] }
        var files = Set<String>()
        for root in [folder, Paths.plutonium.appendingPathComponent("storage/t6")] {
            let zone = root.appendingPathComponent("zone")
            let entries = (try? fm.contentsOfDirectory(at: zone, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
            for entry in entries {
                if entry.pathExtension == "ff" {
                    files.insert(entry.lastPathComponent)
                } else if (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    files.formUnion((try? fm.contentsOfDirectory(atPath: entry.path)) ?? [])
                }
            }
        }
        var result: [Map] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let id = parts[0].split(separator: ":").first,
                  files.contains("\(id).ff") else { continue }
            // TranZit and the Survival starts share one fastfile. Keep
            // the location and mode in the selection sent to the launcher.
            result.append(Map(id: String(parts[0]), title: String(parts[1])))
        }
        return result.sorted { $0.title < $1.title }
    }
}
