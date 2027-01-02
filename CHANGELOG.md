# Changelog

## 1.7.12

### IW8x (Modern Warfare 2019 Multiplayer & Warzone Online)

- Added support for IW8x under Game Clients, the first Modern Warfare (2019) client to run Multiplayer and Warzone online (requires macOS 27+, Apple GPTK 4, and user-supplied `IW8x.msi`).
- Added in-app Graphics Settings editor (resolution, FOV, `config.cfg` presets).

### IW8-Mod (Modern Warfare 2019)

- Updated launch from `version.dll` to user-supplied `iw8-mod.exe` (1.38, 1.44, and 1.64/1.67 builds) with direct import.

### All games

- Fixed external monitors blacking out for 3-5 seconds and built-in Mac displays turning off on launch.
- Fixed Cmd+Tab cursor trapping and stuck macOS menu bar in fullscreen DX12 games.
- Added Mac folders and external drives to the CB Launcher file picker.

## 1.7.11

### Plutonium & Classic Games

- Fixed Plutonium games hanging on startup on macOS Tahoe.
- Fixed x87 acceleration breaking when Siliconium is opened directly from Downloads instead of Applications.

## 1.7.10

### Plutonium Mods

- Added a built-in Mods browser for World at War, Black Ops, Black Ops II, and Modern Warfare 3 to download, install, and remove mods directly from Siliconium.
- Added popular community mods (BO2 and BO1 Reimagined, T6 Quality of Life, WaW Zombies Remastered, Any-Player Easter Eggs, Grief Promod, Bot Warfare, and Ashes of the Damned).
- Moved Zombies Declassified into the Black Ops II Mods browser with live progress and cancel support.
- Added a Mods Folder button for every Plutonium game to open its mods folder in Finder.
- Added Import ZIP to install downloaded mods and custom maps automatically.

## 1.7.9

### Modern Warfare 4 (2026)

- Fixed dark missions and Night Vision rendering pitch-black on M4 and M5 Macs under macOS 27 Metal 4.
- Fixed black blocks on skies, horizons, fog, and fire on M3-M5 Macs.
- Fixed water visual glitches.
- Fixed Metal 4 freezes and crashes when switching windows or changing displays.

### MWII, MWIII, Black Ops 6, Black Ops 7, Vanguard, Cold War & MW2019 / Warzone

- Ported the M4/M5 dark-scene lighting fix and Metal 4 window-switch crash fix across the DX12 games.
- Improved Metal 4 shader stability for MW2019 / Warzone and Vanguard.
- Fixed the Black Ops Cold War main-menu freeze across more game builds.

### Live Server Browser & FastDL

- Added Native FastDL and Instant Join for Plutonium, IW4X, BOIII/Ezz, Horizon MW, and CoD4X (downloads missing mods and custom maps before launch and loads mods automatically).
- Added Favorite Servers, direct Connect by IP:Port, and Mod / Map Mod badges in the server browser.

### Controllers

- Added automatic Nintendo Switch 2 controller support (Pro Controller 2, Joy-Con 2, and NSO GameCube via Finally the Controller Works / `switch2mac`) and universal macOS controller mappings across every game.

## 1.7.8

### Modern Warfare 4 (2026)

- Improved FPS, frame pacing, and RAM usage on Apple silicon.
- Fixed High-Resolution Texture streaming.
- Added 4K, Native Retina / HiDPI, and effective MetalFX resolution readout to MW4 Settings.
- Improved Metal 4 shader stability across M1-M5+ (native MetalFX reactive mask, RTZ/RGB32/NaN guards, and accurate D3D12 capability reporting).
- Improved DualSense and DualShock 4 controller setup over USB and Bluetooth.

### MWII (2022), MWIII (2023), Black Ops 6, Black Ops 7 & Cold War

- Enabled Metal 4 / GPTK 4 shader stability guards and safer water/SSR/DoF defaults across M1-M5+ to reduce flickering and black surface artifacts.
- Added automatic shader cache sync for Black Ops 6 and Black Ops 7.

### Call of Duty 4 & General

- Hardened display mode switching on external monitors and Mac mini setups.
- Fixed background Wine processes staying stuck at high CPU after closing a game.

## 1.7.7

### Modern Warfare 2 Enhanced (Steam)

- Fixed startup crash and soft-lock after enabling upscaling or DirectX 12 without Apple GPTK 4 ([#11](https://github.com/sirdankdabs/siliconium/issues/11), reported by [@Wintermute21](https://github.com/Wintermute21)).
- Added optional DirectX 12 and Apple MetalFX upscaling (DLSS / FSR 3) in MW2 Settings using user-imported Apple GPTK 4 (macOS 15+, no NVIDIA binaries, no Steam restart).
- Added x86_64 Direct Scanout guard (`libdx12-direct-scanout-x86_64.dylib`), automatic 1x display switching, and per-chip Apple Silicon tuning (Metal 3/4, drawables, and initial upscaling presets).
- Persisted `mw2coop/shadercache/` between sessions for much faster repeat level shader loading.

### Black Ops III (Clean Ops)

- Updated Clean Ops fallback to 3.0.1 and added an automatic pre-launch updater (`cleanops.py`) with ETag hotfix checks, PE32+ verification, and offline fallback.
- Enabled Rosetta 2 hot-pages patching (`X87_JIT_HOT_PAGES=16`) automatically for Clean Ops 3.0+ (Steam and Mod Tools) to prevent Themida stalls.
- Fixed duplicate focus helper instances when Clean Ops restarts Black Ops III after an update.

## 1.7.6

### Modern Warfare 2 (Steam)

- Switched 64-bit Steam MW2 to `mtld3d v0.15.5` by default, matching IW4X (background shader pre-warming, VBlank guard, Cmd+Tab occlusion fix, DXSO float clamp, Smart HiDPI).
- Fixed maps appearing dark and loading surfaces progressively on first entry by enabling `r_preloadShaders` under `mtld3d`.
- Enabled `r_multiGpu 1`, `in_gpuSync 0`, `r_gpuSync off`, `r_gpuSync2 0`, `r_vsync 0`, and `r_aspectRatio auto` in both config and command-line arguments (honoring `IW_PRELOAD=0` and `IW4_VSYNC=1`).
- Added first-start graphics defaults (`r_aaSamples 4`, `r_picmip_manual 0`, `r_texFilterAnisoMax 16`) without overwriting existing profiles.
- Fixed `mtld3d_shaders.bin` cross-seeding between Campaign, Multiplayer, Own Files, and IW4X.
- Added the Direct Metal renderer (`mtld3d`) toggle (`STEAM_MW2_D3D9_MTLD3D`) in per-game Settings for DXVK64 fallback.

### Modern Warfare 3 (Steam)

- Switched 64-bit Steam MW3 to `mtld3d v0.15.5` by default, matching Plutonium IW5.
- Enabled `r_preloadShaders`, `r_vsync 0`, and `r_aspectRatio auto` in both config and command-line arguments (honoring `IW_PRELOAD=0` and `IW5_VSYNC=1`).
- Added first-start graphics defaults (`r_aaSamples 2`, `r_picmip_manual 0`, `r_texFilterAnisoMax 16`) without overwriting existing profiles.
- Fixed `mtld3d_shaders.bin` cross-seeding between Campaign, Multiplayer, Own Files, and Plutonium IW5.
- Added the Direct Metal renderer (`mtld3d`) toggle (`STEAM_MW3_D3D9_MTLD3D`) in per-game Settings for DXVK64 fallback.

### Black Ops (Steam)

- Fixed `BO1_WARM=0` not writing `r_shaderWarming 0` under DXVK fallback.
- Added `+set r_vsync 0` on the command line when frame-capped (honoring `BO1_VSYNC=1`).

### World at War (Steam)

- Added `+set r_shaderWarming` on the command line so the first launch warms shaders before the profile is created (honoring `WAW_WARM=0`).

## 1.7.5

### Modern Warfare 2 Enhanced (Steam)

- Fixed Modern Warfare 2 crashing right after the intro when launching with MW2 Enhanced on Apple silicon (thanks to [@Wintermute21](https://github.com/Wintermute21) for reporting [#10](https://github.com/sirdankdabs/siliconium/issues/10)).
- MW2 Enhanced now updates automatically in the background from `stxlvn/mw2_enhanced` when Siliconium opens (with GitHub rate-limit fallback and SHA-256 verification).
- Fixed controller input, rumble, and button prompt conflicts when pairing MW2 Enhanced v1.8.6+ with IW-Pad, while preserving MW2 Enhanced's native controller support in standalone and Split Screen mode.
- Added automatic native 64-bit XAudio2 support for MW2 Enhanced reverb and equalizer effects, plus full state persistence and clean recovery across updates.

### App

- Returning to Siliconium after closing a game now stays on the tab and scroll position you launched from instead of jumping to another sidebar tab.

## 1.7.4

### New Game Clients

- Added Ghosts (IW6X) and Advanced Warfare (S1X Client) tabs under Game Clients.

### Ghosts & Advanced Warfare Online

- Fixed Ghosts and Advanced Warfare Multiplayer and Exo Zombies getting stuck on "Connecting to online services" on Apple silicon (Steam, IW6X, and S1X Client).

### Black Ops III

- Fixed "Could not verify T7 Patch" errors caused by the v.3.13 release tag format on GitHub.

### CB Launcher

- Clicking Play now brings the CB Launcher window to the front above Siliconium.
- Updated Ghosts and Advanced Warfare setup notes to guide downloading through CB Launcher and linking your game folder.

## 1.7.3

### Live Server Browser

- Double-click any server (or click Play) to launch and join it directly.
- Added a search bar to filter servers by name, map, mode, country, IP, or player name.
- Shows all servers, keeping active servers at the top with a toggle for empty servers.
- Added live ping (ms) and server country flags.
- Added an automatic fallback to GameServe.rs if Plutonium's server list is unavailable.

### App

- Added a Release Notes history viewer so you can browse changes from previous versions.
- Fixed sidebar player counts wrapping game labels onto two lines.

### Controllers & World at War

- Restored controller rumble on Bluetooth PS4/PS5 and Nintendo Switch controllers (USB and Bluetooth) in classic games.
- Fixed overlapping text spacing on weapon pickup prompts in World at War.
- Fixed World at War melee and firing rumble reliability.

## 1.7.2

### Live Online Players

- **Added a real-time player count and server list** for **Plutonium** (WaW, BO1, BO2, MW3), **CoD4X**, **IW4X**, **BOIII / Ezz**, and **Horizon MW** (bots excluded). Click the copy button on any server to copy its `/connect` command, then once you're in the game press tilde (`~`, the key to the left of `1`) to open the console and paste it to join.

### Modern Warfare (2019) (Steam)

- **Fixed the 5-6 minute online crash (exit 9):** Fixed a Wine 12 CrossArch issue that caused Modern Warfare (2019) on Steam to close after a few minutes in lobbies or matches. Thanks to [@jonstuartcharles-a11y](https://github.com/jonstuartcharles-a11y) for reporting and testing this fix.

## 1.7.1

### Black Ops: Cold War (Steam)

- **Fixed Cold War failing to start from Steam:** Waits for Steam to finish initializing before launching `BlackOpsColdWar.exe`, retries automatically if Steam drops the first launch command, and surfaces Steam when a first-run EULA or prompt needs approval.
- **Fixed false Steam handoff errors:** Resolved a macOS shutdown check race that could fail with *"Could not verify Steam shutdown"* when handing off Steam to Cold War or other Steam DX12 titles.
- **Cleaner stops & logs:** Removed raw shell termination output when stopping Cold War or T9-Mod, and included Steam launch details in `logs/coldwar/latest.log` if a launch fails.

## 1.7.0

Siliconium now supports **every mainline Call of Duty title** (all 26 games, from Call of Duty 2003 to Modern Warfare 4) on Apple silicon, adding 4 new games, Black Ops: Cold War on Steam, Black Ops 6 T10-Mod, Modern Warfare 4 High-Res Textures streaming and caching, a built-in native ARM64 Oodle decompressor, a Storage & Shaders manager, shared DX12 engines (~8.9 GB saved), a universal controller and audio overhaul, a Steam minimize fix, and broad stability improvements.

### New Games

- **Added Call of Duty 3 (PS2)** *(Your Own Game Files)*: Powered by Siliconium's built-in native Apple silicon engine (`SiliconiumCOD3`), bundled directly in the app.
  - Instant launch for the US v1.01 disc image (verifies the ISO in ~0.01s with no Xcode Command Line Tools, no extra downloads, and no first-time compile).
  - Supports up to native **4K (6x)**, **60-160+ Hz** high refresh at true 1.00x speed with normal 48 kHz audio, and **16:9 / 21:9 / 32:9** ultrawide and Fill Screen in borderless fullscreen on your primary display.
  - Includes direct raw-mouse aiming, Apple CoreHaptics controller rumble, **Modern FPS (`LT`/`RT`) Aim & Fire** by default, extended draw distance (no pop-in), and fixes for stretched polygons, wide-FOV coordinate glitches, and slow-motion physics on high-refresh displays.
  - Built-in **`F1` in-game menu** with **10 save-state slots** (plus `F5`/`F9` quick save and load with safe rollback), live **Camera FOV** slider, Keyboard/Mouse and Controller keybind remapping, controller sensitivity slider, `F11` fullscreen, clean `Cmd+Tab` pause, optional performance stats in Logs, and an `F1` menu hint directly on the launcher row.
  - Keeps European PAL disc support, the **Start at Saint-Lo** practice checkpoint, and optional PCSX2 (each with separate memory cards).
- **Added Call of Duty: Vanguard** *(Your Own Game Files)*: Campaign and Zombies running natively on Wine 12 ARM64 CrossArch + Metal 4 (zero Rosetta 2) with MetalFX upscaling (DLSS), Direct scanout, 60 FPS menu / 5 FPS background caps, Tessellation off, primary-monitor auto-sync, and outer-folder detection. Eliminated alignment faults and driver stalls (~93 FPS Campaign, ~73 FPS Zombies at 1080p on M1 Pro 16 GB).
- **Added Call of Duty: Modern Warfare III (2023)** *(Your Own Game Files)*: Campaign and Multiplayer with bots on native Wine 12 ARM64 CrossArch + Metal 4 (~50-51 FPS Campaign, ~58-60 FPS 6v6 MP with bots at 1080p on M1 Pro 16 GB).
  - Automatically defaults Campaign to English (fixing repacks that launch in Japanese), enables MetalFX (DLSS) in both Campaign and MP, adds a **Frame Generation (`Automatic / On / Off`)** picker in Settings, caps menus at 60 FPS with sharp briefings, and auto-syncs your primary monitor.
  - Major CPU, streaming, and memory optimization pass: runs Siliconium's native ARM64 Oodle Kraken decompressor by default, eliminates ~60k/s wineserver IPC stalls and a runaway Discord SDK hotkey thread, adds 16 GB unified-memory safety guards, upgrades Metal 4 shader defaults, disables DX12 Steam overlay hooks cleanly, skips unused Vulkan/XeSS startup loads, enables faster ARM64 CRT libraries, prunes stale shader caches, and cleans up orphaned classic `winedevice.exe` processes during prewarm.
- **Added Call of Duty: Modern Warfare II (2022) Campaign** *(Your Own Game Files)*: Runs natively on Wine 12 ARM64 CrossArch + Metal 4 with MetalFX upscaling and Direct scanout (**90-118 FPS** in *Strike* at 1080p on M1 Pro 16 GB).
  - Fixed all 5 startup and shader-preloading crashes, cut cold startup time by ~6 seconds, added auto-retry for rare startup hangs, enabled native ARM64 Oodle Kraken decompression by default, and fixed pixelated/stuttering Bink2 cutscenes so cinematics play cleanly without triggering anti-tamper exits.
  - Auto-detects outer wrapper folders and repairs missing or repack Japanese language files while keeping existing user languages. Locked to Campaign in the UI because common offline repacks ship a mismatched Multiplayer DLL.

### New Features

- **Added Black Ops: Cold War to Steam Library**: Download and play Cold War through Steam (`AppID 1985810`) on Wine 12 ARM64 CrossArch + Metal 4 with Steam-specific CrossArch stability fixes, clearer Steam launch error messages, and automatic **T9-Mod** linking and switching between Steam and Own Files copies.
- **Added Black Ops 6 T10-Mod (Multiplayer) & Updated Client Tabs**:
  - New **T10-Mod** sidebar tab under **Clients** with Smart Build Detection for supported Nebula full builds (Beta through Season 6) using your own `t10-mod.exe`, while leaving offline `< 60 GB` Campaign builds untouched.
  - Added a dedicated **Kronos Launcher** tab for Black Ops 7 under **Clients**, redesigned to match the Black Ops 6 tab layout with direct `Import KronosLauncher.exe…`, Discord info card, and content-pack overview. Renamed **T9 Mod** to **T9-Mod**.
- **Added Modern Warfare 4 High-Res Textures Manager & Graphics Options**:
  - New **High-Res Textures...** sheet in MW4 Settings with 4 modes: **Off**, **Local pack / mirror only**, **Stream on demand**, and **Stream + Cache locally** (powered by the new `MW4Textures` helper with dual-stack IPv4/IPv6 routing).
  - Choose an internal or external SSD cache folder (with live free-space readout), set a cache limit (8-128 GB, keeping a 10 GB free-space floor), use validated read-only local mirrors, or clear the cache in one click without touching your game folder or saves. All config and symlink changes revert cleanly on disable or uninstall while keeping custom user edits.
  - Added **Upscaling quality (MetalFX / DLSS)** and **Texture quality** pickers in MW4 Settings.
  - Fixed black compute-tile shader artifacts on Apple M1 (and all M1-M5+ Macs), added automatic primary-monitor sync, added non-intrusive controller config diagnostics, and added bounded retries for optional dialogue key hints.
- **Added Storage & Shaders Manager**:
  - Open **Storage & Shaders...** from the menu, footer, or any game's Settings to inspect and reclaim space across Metal, D3DMetal, MoltenVK, DXMT, `mtld3d`, and COD3 shader caches, orphaned caches, recreatable **Runtime Engines** (strictly separated from save-bearing **Wine Prefixes & Saves**, PS2 memory cards, and BO6/BO7 Steam QR sign-ins), build caches, and logs.
  - Supports **Shaders Only** cleanup, per-game granular selection, **Move to Trash**, active-game safety guards, automatic per-game shader sweeps on uninstall or reset, and an optional startup auto-cleanup policy with 4/8/16 GB caps and stale-age limits.

### Performance & Runtime

- **Built-in Native ARM64 Oodle Kraken Decompressor**: Intercepts `OodleLZ_Decompress` with zero writes to game memory and runs native Apple silicon ARM64 decompression by default in Modern Warfare II and Modern Warfare III for faster asset streaming and lower CPU overhead.
- **Black Ops 6 Hardware-Decoupled Graphics & Profile Overhaul**: Decoupled Apple silicon GPU tiers (M1 through M6+) from unified-memory budgets (8-64+ GB) so stronger GPUs are not held back while 8-16 GB Macs stay protected with an always-on VRAM ceiling. Added smart P-core worker caps, 1x display-mode validation, first-boot default snapshotting (preserving custom edits while fixing blurry stock render scale on first tune), mandatory Metal and audio stability guards, Metal 4 compute-only bounds checks, skipped unused Vulkan/XeSS loads, and clean `SteamOverlayDisableDX12=1`.
- **Shared CrossArch Engine Base (~8.9 GB saved)**: Deduplicated the ~1.5 GB Wine 12 ARM64 base once across all DX12 titles, shrinking each per-game engine to ~14-17 MB (~99% smaller) and cutting second-title setup from ~18s to ~1s, with automatic migration and lock-safe staging.
- **Fixed DX12 hidden-cursor FPS drops**: Stopped macOS from dropping frame rates during center-warp mouselook when the cursor is hidden across DX12 games.
- **Cleaner shader caches & Direct scanout stability**: Automatically prunes stale shader caches after macOS or GPTK updates and prevents off-main-thread AppKit menu bar crashes in Direct scanout.

### Controllers & Audio

- **Universal Controller Overhaul (`IW-Pad v2`, `pad-mapper`, WineBus v3)**:
  - Fixed World at War and MW2 right-stick camera yaw stalls and 5-axis Wine controller bugs.
  - Fixed garbled or missing weapon pickup button prompts in World at War and MW2.
  - Added smooth async **controller vibration (rumble)** across IW-Pad titles (CoD 1, UO, CoD 2, WaW, MW2, MW3) without frame-time hitches.
  - Added **6 button layouts** (including **Bumper Jumper Tactical**) and **4 stick layouts**, configurable both in-game and in Siliconium Settings alongside Sensitivity, Deadzone, Invert Look, and Rumble.
  - Improved gradual analog trigger switching, added PlayStation button-icon detection for 14 third-party PlayStation controllers, added self-healing updates for older IW-Pad binaries, and improved automatic fallback to `pad-mapper` on unsupported builds.
  - Upgraded `pad-mapper.exe` with 4-slot XInput, armed trigger switching, and 5-axis HID fallback.
  - Unified WineBus/SDL2 HIDAPI support across classic, Steam, Battle.net, Plutonium, and DX12 games (PS3, PS4, PS5, DualSense Edge, Switch Pro, Joy-Con, GameCube, Xbox, Stadia, Luna), using natural Xbox/PlayStation button positions on Nintendo controllers, keeping PS4/PS5 Bluetooth rumble off by default to prevent disconnects, suppressing conflicting `GameInput` on DX12, and fixing duplicate physical device entries and Input Monitoring checks in Controller Diagnostics.
- **External Audio Interfaces & Live Output Switching for Black Ops III**:
  - Fixed audio on USB/Thunderbolt audio interfaces, DACs, multi-channel (>2/>8 ch), and high-sample-rate (>48 kHz) setups in Black Ops III (Steam, EZZ/BOIII, and Mod Tools).
  - Added an **Audio** output menu in Black Ops III and **Settings -> Audio**: **Automatic** follows macOS Default Output live (including hot-plugging), or pin a specific interface with clean fallback if unplugged. Added a live `Audio:` status line in Logs, cleaned stale registry pins, preserved exact CoreAudio UIDs, and kept BO3 audio isolated from all other games.

### Game & Client Fixes

- **Fixed Steam for Windows minimizing on macOS**: Fixed Steam's borderless window failing to minimize cleanly to the Dock or leaving frozen ghost windows on screen, with clean opacity, shadow, mouse, and redraw restoration on reopen. Opening Steam now upgrades `winemac.so` automatically.
- **Black Ops 6 T10-Mod runtime fixes**: Added a zero-game-write shim for missing Wine `IPHLPAPI.DLL` network connectivity-hint imports required by Season 6 / T10-Mod builds, fixed the UAC crash right after "Unpacking", bundled a zero-dependency Windows `tar.exe` ZIP extractor for T10-Mod script bundles, improved child/self-update waiting and driver teardown, surfaced `[ERROR]` diagnostics directly, respected mic-off privacy precedence, and fixed a Play button race during build detection.
- **Plutonium updater hardening**: Added redirect domain allowlisting and atomic staging with rollback so interrupted Plutonium updates never leave mixed revisions.
- **Black Ops III Clean Ops & Mod Tools safety**: Preserves DXMT across Clean Ops 3.0.0 self-updates, keeps pre-existing user backups on uninstall, lets Steam finish first-time setup, and protects BO3 Mod Tools author-created files and edited Steam sample files during workspace refreshes and releases.
- **Horizon MW**: Preserves a working cached HMW Launcher 2.x if the update API is down instead of downgrading, uses safe rollback during updates, and detects Steam folders case-insensitively.
- **CoD4X**: Fixed case-insensitive and symlinked Steam and Own Files folder detection.
- **MW2 Enhanced**: Automatically disables conflicting SDL pad handling when paired with IW-Pad.
- **Classic 32-bit MW2 & MW3**: Fixed 32-bit executable routing so classic 32-bit installs get full `mtld3d` and `x87` acceleration.
- **Battle.net**: Verifies current-session sign-in before downloads and shows a clearer error if Battle.net has not finished signing in.
- **Warzone (IW8-Mod)**: Updated build labels to cover 1.38 (MP + Warzone), 1.44, 1.64, and 1.67, and surfaced `config.cfg` graphics-stamp save errors clearly.
- **Black Ops 7**: Fixed download cancel and restart race conditions.

### Important Changes

- **All 9 Direct3D 12 games now require macOS 27+ (100% Native ARM64 CrossArch + GPTK 4)**: MW2019 (Steam & Offline), Warzone (IW8-Mod), Cold War (Steam, Offline & T9-Mod), Vanguard, MWII, MWIII, BO6, MW4, and BO7 now run exclusively on Wine 12 ARM64 CrossArch + Apple GPTK 4. Removed DX12 Rosetta 2 defaults, silent fallbacks, and Rosetta UI pickers. Classic titles (CoD 1 through MW2CR) and Call of Duty 3 (PS2) still run on macOS 15+.
- **Third-party client binaries are now user-supplied**: Siliconium no longer bundles `version.dll` (Warzone IW8-Mod), `t10-mod.exe` (Black Ops 6), or `KronosLauncher.exe` (Black Ops 7). Clicking Play without the file opens a guided popup explaining where to download it (Nebula / Kronos Discord + Siliconium Discord link) with one-click **Open Game Folder** and **Import...** buttons (plus shared drop-in folders in `~/Library/Application Support/Siliconium/{iw8mod,t10mod,kronos}/`). Siliconium still installs `Bots.gsc` and the in-game Bot Manager pause menu (`LUIRoot.lua`) for Warzone.
- **Black Ops 6 removed from Steam Library**: Steam's current standalone BO6 build is newer than what `t10-mod` supports. Use **Your Own Game Files** or the **T10-Mod** tab with a supported Nebula build instead (existing Steam BO6 cache/prefix cleanup remains available in **Storage & Shaders...**).
- **Mandatory Steam ban-risk confirmation (MW2019 & Cold War)**: Every Steam Play, Download (including Download All), Dock Quick Play, and shortcut launch for MW2019 or Cold War now requires typing `Yes` to acknowledge Activision's anti-cheat risk on macOS.

### App, UI & Stability

- **Discord Activity**: Expanded to all 26 supported titles, adding Call of Duty 3, Vanguard, Modern Warfare II, Modern Warfare III, T10-Mod, and Kronos.
- **Crash Monitor & Log Viewer**: Added crash and retry-log coverage for CoD 3, Vanguard, MWII, and MWIII; upgraded LogView with faster bounded 256 KiB async tail reading, cached redaction, and recent-log fallback after dismissing alerts.
- **App Shortcuts & Launch Links**: Added shortcuts and `siliconium://` links for CoD 3, Vanguard, MWII, MWIII, T10-Mod, and Kronos; fixed `bo6` and `t9mod` links; hardened shortcut creation with atomic replacement, codesign checks, and 10s launch-timeout alerts; filtered unavailable offline MW2019 entries from Dock Quick Play.
- **Search, Welcome & Reliability**: Added search shortcuts (`cod3`, `vg`, `mw22`, `mw23`, `t10`, `slus21426`), updated the Welcome screen for PS2 ISOs, moved MW3 stage checks off the main thread, hardened MW3 depot cleanup and validation, preserved trailing spaces in CoreAudio UIDs and folder paths in `settings.conf`, added external-drive Volume UUID checks, protected shared folders (such as CoD 1 + United Offensive) and legacy save prefixes during cleanup/uninstall, and hardened `install-engine.sh` archive, Game Mode plist, and codesign checks.

### Support Siliconium

Siliconium is free, open-source, and has no locked features or subscriptions. If this update has been useful and you would like to support ongoing development, optional donations are welcome via [GitHub Sponsors](https://github.com/sponsors/sirdankdabs), [Buy Me a Coffee](https://buymeacoffee.com/sirdankdabs), or **Help -> Support Siliconium...** inside the app.

## 1.6.8

### Plutonium

- **Fast Plutonium launches:** Fixed the long loading times and freezes on the latest Plutonium updates (r5417+). Existing engines update automatically on next launch.
- **Cleaner Plutonium updates:** Improved the built-in Plutonium updater to remove obsolete files automatically while keeping your configs, shaders, mods, and saves untouched.

## 1.6.7

### Plutonium Auto-Update

- **Automatic Plutonium updates:** Siliconium now checks Plutonium's official CDN manifest (`prod.json` → `info.json`) and updates changed files by SHA-1 before opening Plutonium or launching an online game, without needing Wine/.NET `plutonium.exe`. Falls back cleanly to the installed version if offline (`PLUTONIUM_AUTO_UPDATE=0` to opt out).
- **Check for Updates & revision badge:** Added a **Check for Updates** button in the Plutonium Launcher view and a live revision pill (e.g. `r5417`) next to the **Plutonium** title header.
- **Preserves user & Siliconium files:** Updates never overwrite `config.json`, `dxvk.conf`, `mtld3d_shaders.bin`, `games/`, `players/` or `mods/`.

## 1.6.6

### Cmd+Tab (All Games)

- **Instant Cmd+Tab with zero freezes:** Fixed the 2-3 second Cmd+Tab freeze caused by spurious Wine display-change storms across all classic games, Battle.net, and CrossArch DX12 titles (`Warzone`, `MW2019`, `Cold War`, `BO6`, `BO7`, `MW4`).
- **Focus stays on your previous app:** Kept Wine console helpers (`conhost.exe`) out of the Cmd+Tab switcher and fixed macOS 27 stealing focus away from your previous window when hiding the game, so no extra click is needed.

### World at War & Classic Stability

- **Fixed Plutonium World at War audio:** `Open Plutonium` now installs `XAudio2 2.0` properly, switching between BO1/BO2/MW3 no longer removes it, and the **Original music & sound fix (XAudio2 2.0)** toggle is now available in Plutonium WaW Settings.
- **Classic & Battle.net smoothness fix:** Restored opt-in thread QoS in classic and Battle.net `ntdll.so` (fixing a 1.6.1 regression that elevated background Wine threads and hurt 1% lows).

### Controllers & Your Own Game Files

- **Better MW3 / MW2 / classic `IW-Pad` reliability:** Fixed `IWPAD_EXE` launch handling across all `IW-Pad` titles (`CoD 1`, `UO`, `CoD 2`, `WaW`, `MW2`, `MW3`), added safe runtime fallback to `pad-mapper` when an offline build is unsupported, and preserved PlayStation/Switch HIDAPI settings across active Wine sessions.
- **Clearer Bluetooth Input Monitoring guidance:** Updated the `Your Own Game Files` banner so Bluetooth controller users on all games (including MW3) get clear instructions to re-add Siliconium in Input Monitoring after updating.

## 1.6.5

### Warzone (IW8-Mod 1.44 & 1.64)

- **macOS 27+ CrossArch-only runtime:** Removed legacy Rosetta 2 and FEX + Mullion paths from Warzone (IW8-Mod) so it runs natively on Wine 12 ARM64 CrossArchitecture + Apple GPTK 4 on macOS 27+, with clearer macOS 27+ and CrossArchitecture setup checks and simplified graphics settings.
- **Direct scanout & cutscene fix:** Disabled unused microphone capture by default to remove macOS's orange mic dot and unlock Metal Direct scanout with post-Cmd+Tab recovery (turn **Allow microphone input** on in Settings if you need voice chat), and fixed pixelated Bink 2 cutscenes with hardened synchronous CPU decoding.
- **Verdansk DX12, MetalFX & Reflex gains:** Added full DX12 settings parity (fullscreen resolution, frame buffering, Metal Performance HUD, dynamic VRAM limits, startup crash retry), tuned Verdansk 1.44 / 1.38.3 shaders on Metal 3 (Compute-only bounds check and coherence across all Apple Silicon Macs plus Apple M1 fast shader defaults — +17–27% FPS and ~350 MB less Metal memory on M1 Pro with zero shader cache limit warnings), tuned MetalFX Temporal for crisp in-game NVIDIA DLSS Quality (-6% GPU time, zero ghosting), and enabled automatic Reflex real-time thread boost while focused.

### Modern Warfare (2019) (Steam & Offline)

- **Fixed CrossArch `code 9` crash across Apple M1–M5:** Fixed shadow PE address-reuse crashes in the CrossArch interposer with a pre-filtered `SIGSEGV` safety net and richer passive crash diagnostics — without modifying game files or game memory (Ricochet-safe).
- **16 GB memory protection & display fixes:** Added dynamic VRAM limits, Compute-only bounds check, MetalFX tuning, triple buffering on all 16 GB+ Macs, and automatic Reflex boost on CrossArch; defaulted Rosetta 2 MW2019 to Metal 3 on 16 GB and smaller Macs (keeping Metal 4 on 18 GB+ Macs on macOS 27+) to prevent macOS out-of-memory kills; and eliminated 3-second startup stalls on notched MacBook displays.

### Black Ops II Campaign (Your Own Game Files & Steam)

- **Fixed `R_Init` crash & black-screen hang:** Enabled native Microsoft `XAudio2_7` audio by default for Black Ops II Campaign alongside Zombies and Multiplayer so Campaign starts reliably on every Mac.
- **Offline folder preflight & `T6SP-Mod` reliability:** Added case-insensitive folder and `localization.txt` detection with automatic repair, clear error messages when required sound banks or campaign fastfiles are missing, Steam Library guidance for Steam-managed folders, canonical path matching on symlinked volumes, and clean display-hold and safe-mode marker handling for `T6SP-Mod`.

### Black Ops 7 & Modern Warfare 4

- **Accurate SDR colors & Direct scanout:** Preserved `BGRA8Unorm_sRGB` hardware linear-to-sRGB gamma encoding during Direct scanout promotion across DX12 titles so SDR colors stay accurate without washed-out or crushed tones.
- **Shader & visual stability:** Added fragment NaN-to-zero flushing by default in Black Ops 7 to prevent bright/dark NaN blocks on water and bloom, restored Apple's default IR compiler flags in Black Ops 7 and Modern Warfare 4 for clean water, reflections, and shaders, and updated Modern Warfare 4's first-run preset (`v7`) to preserve your atmosphere and reflection tweaks while scaling higher-tier Macs cleanly.

## 1.6.4

### Steam Library: Modern Warfare (2019)

- **Modern Warfare (2019) on Steam (Online supported):** Added MW2019 to the Steam Library with online play supported, using Wine 12 ARM64 CrossArch, Apple GPTK 4, MetalFX, and Direct scanout by default on macOS 27+ (Rosetta 2 fallback on macOS 15-26).
- **Isolated Steam & Ricochet setup:** Includes Ricochet driver support, automatic Steam Client Service sync, and saved Steam sign-in without modifying game files or game memory, plus an anti-cheat risk notice.
- **MW2019 stability & mic toggle:** Added CrossArch crash fixes, startup retry, and an **Allow microphone input** option in settings (off by default to keep Direct scanout active).

### Classic Games & Controllers

- **Universal 64-bit & 32-bit IW-Pad:** Expanded controller support across 64-bit and 32-bit MW3 and MW2, IW4X SP, CoD 2, United Offensive, and World at War (Steam and Own Files).
- **MW3 bindings & third-party pads:** Automatically restores MW3 controller bindings when reset by `config.cfg`, improves trigger switching, and adds support for third-party USB PS4 and generic 6-axis controllers.
- **Controller focus reliability:** Enabled PlayStation/Nintendo SDL HIDAPI drivers and background joystick input by default so USB and Bluetooth controllers stay responsive across Steam and game window switches.

## 1.6.3

### DX12 & Runtime

- **Lower DX12 input latency:** Added Siliconium Metal Reflex frame pacing with real GPU timing, active-window boost, automatic Frame Generation handoff, and live latency reporting across Black Ops 7, Black Ops 6, Modern Warfare 4, Cold War, MW2019, and Warzone (-30% latency in BO7, -38% in MW4 on M1 Pro).
- **BO7 & MW4 shader optimizations:** Faster FPS and map loads (+4.8% FPS / +8.2% with Frame Generation and 85 s to 62 s cold map loads in BO7; +1.3% FPS and ~440 MiB less RAM in MW4) with isolated DX12 shader caches across renderer, compiler, executable profile, and macOS build settings.
- **CrossArch Wine 12 update:** Lower background CPU usage, smoother mouse/controller input and audio timing, and more reliable networking across all CrossArch titles.
- **Cmd+Tab fullscreen recovery:** Improved direct fullscreen display recovery after Cmd+Tab on ARM64 DX12 games.

### Steam Library, Plutonium & Controllers

- **Steam Library:** Added **Open Steam Console** and **Log Out** next to **Open Steam** (keeps installed games, external libraries, and saves untouched).
- **Plutonium MW3 downloader:** Added **Download / Repair Game Files** to download, verify, resume, and auto-link the official 32-bit MW3 files from Steam via QR code, with safe staging/rollback and complete 32-bit archive validation (including MW3's official 22-byte empty patch `.iwd` files).
- **MW4 controller fix:** Disabled bundled `GameInputRedist.dll` by default so PlayStation (wired and Bluetooth) and other controllers use Direct XInput like BO6 and BO7, and enabled controller aiming automatically once on new profiles without changing existing profiles.

### Classic Games & FPS

- **Classic responsiveness & launch fix:** Boosted D3D9, DX11, and Rosetta thread priority lazily on classic launches (including Battle.net and CB Launcher), and fixed a launch tracking bug that could close prewarmed Plutonium or classic games (such as MW3) shortly after opening.
- **CoD 1, United Offensive, and COD1Plus:** Updated WineMetalGL to 4.9.1 with smoother pacing and better window resizing while keeping direct display output, 1x scaling, and right-stick look.
- **Rosetta mouse & `40` FPS preset:** Refined Rosetta raw mouse input and focus priority, and added a `40` FPS option for ProMotion / VRR displays alongside `60`, `80`, `120`, `160`, and `240` FPS.

## 1.6.2

### DX12 performance, Metal 4, and memory

- **Modern Warfare 4:** Major performance and graphics overhaul with direct fullscreen display output and Metal 4 shader optimizations, reaching 32+ FPS native and 52+ FPS with Frame Generation at 1080p on an M1 Pro (16 GB).
- **Black Ops 7:** Major Metal 4 and memory optimization update, jumping from 35–45 FPS to 60+ FPS (up to 72 FPS) with Frame Generation at 1080p on an M1 Pro (16 GB) while using over 3 GB less memory to eliminate swap stutters.
- **Black Ops: Cold War:** Upgraded direct fullscreen display and Metal 4 optimizations, reaching 75+ FPS in zombies at 1080p on an M1 Pro (16 GB) while eliminating multi-gigabyte background `msync` log spam.
- **Black Ops 6:** Updated with Metal 4 shader optimizations, adaptive memory limits for 8–20 GB Macs, smoother fullscreen display, larger shader caching and automatic Frame Generation recovery.
- **Modern Warfare (2019) / Warzone (IW8-Mod):** Added experimental v1.38 support (Multiplayer and Rebirth Island), a built-in Graphics Config Editor with automatic backups, smoother fullscreen display and expanded shader caching across v1.38, v1.44, v1.64 and v1.67.
- **All-Mac tuning & shader cache:** Expanded automatic graphics, texture and memory limits across 7 unified-memory tiers from 8 GB to 64 GB+ Macs (M1–M5), leaving 24 GB+ Macs uncapped, and raised the Metal shader cache cap from 1 GB to 4–8 GB to reduce map-to-map stutters.

### Frame Generation, Cmd+Tab, and macOS 27 stability

- Fixed persistent Frame Generation stuttering after Cmd+Tab or switching displays across DX12 games.
- Resolved fullscreen Frame Generation frame-rate lockups and fixed macOS 27 window-transition and off-main-thread AppKit menu bar crashes in direct display mode.
- Added automatic cleanup of orphaned background Wine processes on exit.

### Controllers, permissions, and launch reliability

- Improved PlayStation and Bluetooth controller support with built-in diagnostics and clearer macOS Input Monitoring and Microphone setup prompts (avoiding mid-game microphone permission interrupts).
- Removed the Xcode Command Line Tools (`python3`) requirement from DX12 game launches.

## 1.6.1

### Performance, Borderless Fullscreen, and HiDPI

- Borderless Fullscreen now runs with direct display output and macOS Game Mode across classic and DX11 titles, matching Fullscreen FPS (including notched MacBooks).
- Fixed a HiDPI bug where macOS quietly expanded game surfaces to 5K on scaled monitors across D3D9, DX11, and OpenGL games.
- Improved D3D9 (`mtld3d`) smoothness with a 0.5 ms VBlank guard, better pacing above 90 Hz, and background shader pre-warming while maps load (keeping fast map entry).
- Stopped `x87sidecar` from attaching to 64-bit games like IW4X, enabled IW4X's persistent `mtld3d` shader cache, and turned off `r_gpuSync` on IW4X and 32-bit MW2.

### Cmd+Tab and windows

- Fixed 5 to 10 second freezes when returning from Cmd+Tab across `mtld3d`, DXMT, WineMetalGL, the focus helper, and multi-monitor setups.
- Direct display mode now recovers cleanly after hiding and unhiding a game on both Rosetta and CrossArch.
- Windowed games and sessions with Hide on Cmd+Tab turned off (for OBS or Discord capture) now stay visible behind other apps.

### Controllers (PS4, PS5, Switch)

- Fixed DualShock 4 Bluetooth and wired USB controller detection on Macs without Xcode Command Line Tools across MW4, BO6, BO7, MW2019, IW8-Mod, and Cold War.
- Siliconium now alerts you before launch if macOS turned off Input Monitoring after an app update and walks you through re-enabling it.
- Turned off PS4 Bluetooth rumble by default to prevent disconnects and improve third-party controller support, and fixed `DisableHidraw` in IW8-Mod.

### Game fixes and cross-version parity

- **Black Ops II:** Fixed double frame pacing across Plutonium (including `plutonium:online` and mod folders), Steam MP/ZM, and Steam Campaign, fixed a Steam Campaign launch crash, and added MP/ZM hardware profile seeding.
- **MWR & MW2 Remastered:** Added a "Preload shaders during loading" toggle in Settings without overwriting your in-game choices, preserved custom resolutions, and matched Steam, Battle.net, Own Files, and Horizon MW patches.
- **Infinite Warfare & IW7-Mod:** Fixed global Async Shaders and Frame Pacing inheritance on Steam, isolated IW7-Mod settings from Steam IW, fixed the disappearing cursor and stuck HUD in CB Launcher, and improved missing-file error messages.
- **All 64-bit DX11 games (WWII, Ghosts, BO3, BO4, AW, IW, MWR, MW2R):** Unified all 9 DXMT patches across every title and protected rollbacks from crashes or stale shader caches.
- **Call of Duty (2003) & United Offensive:** Added direct display output, 1x HiDPI scaling, and Cmd+Tab protection to WineMetalGL, plus right-stick look in United Offensive Multiplayer.
- **World at War:** Enabled Apple Silicon CPU tuning and Smart HiDPI on the Steam version too, and fixed T4M-Enhanced under `mtld3d`.
- **BO3, Mod Tools, Ghosts, and Steam classics:** Fixed Steam BO3's display toggle and shared shader cache, updated BO3 Mod Tools settings and engine sync, stopped Ghosts from overriding windowed mode, fixed `MAXFPS=0` uncapped FPS, and fixed a Steam installer check that could delete `SteamSetup.exe`.

### DX12, app UI, and stability

- Hid the macOS mic indicator in single-player MW4 and MW2019 to keep direct display output active (multiplayer voice chat stays on in BO7 and IW8-Mod).
- Enforced 12 GB and 16 GB VRAM limits on existing MW4 and BO6 profiles, fixed HiDPI and Game Mode restore on exit in BO7, MW2019, and IW8-Mod, improved CrossArch startup retries, and separated MW2019 and IW8-Mod Reflex toggles.
- Fixed the BO7 Frame Generation picker (Automatic, On 2x, Off), MW4 status and Stop button on CrossArch-only setups, BO7 in Dock Quick Play, Cold War crash monitoring, multi-monitor display restore, Rosetta audio/Reflex/VRAM fixes, and strict signing on all 94 bundled binaries.
- Fixed BO2 Campaign uninstall so it never touches shared Wine server files, and kept imported GPTK 4 and game folders safe during resets.

## 1.6.0 - Black Ops 6, Black Ops: Cold War, Discord Activity, Reflex pacing and controller fixes

### Black Ops 6 (Campaign)

Play the **Black Ops 6 offline campaign** from **Your Own Game Files** on Wine 12 ARM64 through Apple CrossArchitecture and GPTK 4 (Metal 4 + MetalFX Temporal). Requires macOS 27 or later and a full GPTK 4 disk image import.

Siliconium applies hardware-adaptive graphics and memory defaults for 16 GB and higher Macs (disabling GPU upload heaps, bounding virtual texturing and texture streaming, and keeping ray tracing, tessellation, HDR and VRS safely configured), suppresses unnecessary microphone capture by default to remove the macOS mic indicator and enable Metal Direct scanout (`BO6_MIC_CAPTURE=1` re-enables mic input), and declines Safe Mode / Optimal Settings prompts automatically. Measured on a 16 GB M1 Pro at 1080p with MetalFX Temporal: **42–49 FPS** in *Most Wanted*, **60 FPS** in Mission Select, and **5 FPS** unfocused.

### Black Ops: Cold War and T9 Mod Manager

Added **Black Ops: Cold War** under **Your Own Game Files** alongside a dedicated **T9 Mod** tab on Wine 12 ARM64 through Apple CrossArchitecture and GPTK 4 (requires macOS 27 or later and a full GPTK 4 import). **Play** opens Cold War together with [T9 Mod Manager](https://github.com/FanaticSoftware/T9ModManager/releases) in a shared Wine session, or choose **Play without T9 Mod** from the game's More menu.

Includes hardware-adaptive MetalFX Temporal defaults, ARM64 runtime stability fixes (unaligned 64-bit locks, video playback teardown, `discord_game_sdk.dll`, surface-flush deadlocks, and mic suppression), and automatic menu/background frame pacing (60 FPS in menus and 15 FPS when unfocused) while preserving your custom settings.

### Discord Activity

Siliconium now updates your **native macOS Discord status** across all 22 supported games—no Windows Discord inside Wine needed. Displays the active game and elapsed playtime directly over Discord's local macOS connection, clears automatically when you quit, and can be toggled globally under **Settings → Discord** (`DISCORD_PRESENCE=0`).

### DX12 Reflex Sleep pacing

Added native **NVIDIA Reflex Sleep and frame pacing** across all five Direct3D 12 titles (Black Ops 6, Cold War, Black Ops 7, Modern Warfare 4, and MW2019 / Warzone) on both CrossArch and Rosetta 2. Menus stay cool at **60 FPS** and unfocused windows drop to **5–15 FPS** with instant refocus recovery, while in-game frame limits stay untouched and pacing automatically yields whenever Metal 3 or Metal 4 Frame Generation is active. Each game includes a **Reflex Sleep FPS pacing (GPTK 4)** toggle in settings.

### CrossArch controller fix

Fixed a Wine 12 prefix setup bug across all six CrossArch launchers (Black Ops 6, Cold War, Modern Warfare 4, Black Ops 7, MW2019, and IW8-Mod) where starting `wineserver` too early prevented Wine from registering its `PlugPlay`, `winebus`, and `winehid` controller services on newly created prefixes. Any existing affected prefixes repair themselves automatically on next launch without touching saves, game settings, or healthy prefixes.

### macOS 27.3, M2–M5+ and DX12 improvements

- **Per-OS shader caches & newer Apple Silicon**: All five DX12 titles isolate Metal shader caches per macOS build so OS updates (such as 27.2 → 27.3) recompile cleanly without stale-cache crashes, and enable D3DMetal NaN/Inf shader guards across M2 and newer GPUs.
- **Black Ops 7 and Modern Warfare 4**: Disabled GPU upload heaps in Black Ops 7, added 12 GB and 16 GB VRAM memory clamps (without throttling 24–128 GB Macs), added SMAA fallback when MetalFX is turned off, enabled 60 FPS menu and 5 FPS unfocused defaults, and added **Frame-rate cap** and **Smart display mode** controls to Black Ops 7 settings.
- **MW2019 and Warzone (IW8-Mod)**: Ported Verdansk 1.44 crash fixes to Rosetta 2, disabled on-demand HTTP texture streaming and telemetry in IW8-Mod, added macOS background controller and Input Monitoring guards to IW8-Mod, and handled missing MetalFX libraries gracefully.
- **Startup and shutdown reliability**: Restored desktop HiDPI display mode before Wine shutdown, scoped process stops strictly to Siliconium's own session, added an automatic startup retry for intermittent CrossArch unpack aborts, and made runtime hooks fail closed on future GPTK updates.
- **macOS 15–26 vs macOS 27+**: MW2019, Warzone, and Black Ops 7 run on macOS 15–26 via Rosetta 2 and D3DMetal (Metal 3) as well as macOS 27+ CrossArch, while Cold War, Black Ops 6, and Modern Warfare 4 require macOS 27+ for Apple's CrossArchitecture framework and Wine 12 ARM64EC support.

### Classic Direct3D 9 games (`mtld3d` Cmd+Tab freeze fix)

Extended the `1.5.8` IW4X window-switching fix to every classic `mtld3d` game (Call of Duty through Modern Warfare 3). Windowed, borderless, or uncovered fullscreen sessions automatically switch to unpaced presentation with engine-safe frame caps to eliminate multi-second Cmd+Tab freezes.

### App, Crash Monitor and resets

- **Modern Warfare 4** no longer requires installing the Rosetta engine on CrossArch-only setups, enforces the macOS 27+ requirement consistently, and skips unnecessary microphone prompts.
- **Cold War** now detects its main 3D game window cleanly so splash screens and T9 Mod Manager never steal focus.
- **Crash Monitor** captures sanitized CrossArchitecture, `D3DMetal`, and `MTLCompilerService` crash details across all DX12 session logs.
- **Runtime resets** now clean up all five DX12 runtimes and shader caches reliably while keeping your game folders, Steam library, and Battle.net installs untouched.

## 1.5.8 - IW4X window-switching fix and broader controller detection

### Modern Warfare 4 and Black Ops 7

Improved controller detection for DualShock 4, 8BitDo, and other third-party controllers on the CrossArch and Rosetta runtimes. Wine now disables raw IOHID hijacking globally so all controllers route cleanly through SDL2 to XInput, enables macOS background `GameController` event delivery for `winedevice.exe`, and falls back automatically to Apple's `GameController` framework when macOS Input Monitoring is not granted.

*Note for 8BitDo Ultimate 2.4 GHz dongle users:* macOS does not include a driver for USB X-Input dongles; switch the controller/dongle to **D-Input** or **Bluetooth** mode, and select **Controller** under **Settings → Controller → Aiming Input Device** in game.

### Modern Warfare 2 (IW4X)

Fixed multi-second freezes when switching windows or tabs with IW4X open in windowed or borderless mode under `mtld3d` by using unpaced presentation with in-engine frame capping (`com_maxfps`) instead of paced presents that stall while covered. New IW4X installs also default cleanly to `r_displayMode "fullscreen"`.

## 1.5.7 - MW4 icons and unpacking, BO7 Metal 4 fixes and Warzone Bot Manager

### Modern Warfare 4

Fixed corrupted multicolor keycap icons across campaign gameplay and dialogue prompts by enabling D3DMetal bounds checking on the CrossArch path. Native key icons now render cleanly by default; **Show MAYHEM dialogue keys in game** remains available in settings if you still want the optional **3, 4, 5** overlay.

Fixed a `wineserver` virtual-memory mapping stall (`msync`) that could leave **Unpacking** hanging for several minutes, added a live elapsed timer during unpacking, and improved automatic startup stall recovery before Metal initializes. Graphics presets now adapt to your Apple Silicon tier while preserving `ShaderQuality` and `ShadingQuality` safeguards for clean faces and eyes. Triple buffering improves 1% lows and reduces hitches during heavy firefights, and a new resolution picker lets you choose **Automatic**, **1920 × 1080**, **2560 × 1440**, or **Keep desktop resolution** with reliable HiDPI and refresh-rate restoration on exit.

### Black Ops 7

Addressed black character shading and `MTLCompilerService` compute-shader crashes reported on newer Apple Silicon (including M5 Pro on macOS 27.3 beta). Removed experimental LLVM/AIR compiler overrides by default, enabled D3DMetal bounds checking and NaN/Inf guards on M3 and newer GPUs with isolated shader caches, and kept `ShaderQuality = Low` and `DxrMode = Off` enforced on every launch, including migrated profiles.

Fixed a deterministic benchmark crash on CrossArch Metal 4 (`PresentMTL4` / `FGProxyDrawable`) by adding Metal 4 drawable and command-queue hooks and keeping the Bridgeplay overlay separated for Rosetta 2 only, while CrossArch uses native Metal 4 frame generation. Added **GPTK 4 renderer** (**Automatic**, **Metal 4**, **Metal 3**) and **Frame generation (DLSS)** (**Automatic**, **On**, **Off**) selectors in settings, added the `wineserver` `msync` guard, improved `wineserver` shutdown when switching runtimes, and updated runtime reset to clear all new BO7 settings cleanly.

### Warzone and Modern Warfare (2019)

Added an **In-Game Bot Manager** directly to the IW8-Mod pause menu (**Esc** on keyboard, **Options / Start** on controller, or **RB / R1** or **F6** on the pause screen) with full controller navigation and a quick notice in Siliconium. Adjust bot counts, difficulty (**Recruit** through **Veteran** or **Mixed**), target team, one-click presets, auto-spawn on match start, and AI behavior toggles without typing console commands. When missing, Siliconium now installs and updates the bundled IW8-Mod client (`version.dll`), `Bots.gsc`, and `LUIRoot.lua` automatically while preserving your custom edits.

Fixed two Verdansk 1.44 CrossArch crashes during Pre-Match to helicopter infiltration transitions and dynamic map streaming (unloaded Havok geometry raycasts and concurrent `Mem_Paged` fastfile writes), and enabled the `wineserver` `msync` recovery shim across both Warzone and MW2019 CrossArch. Improved Warzone bot stability and pacing by enforcing the Warzone bot cap cleanly, reclaiming dead/spectator slots, routing behavior toggles through a non-cheat bridge, and upgrading Warzone bots so they spawn armed and engage actively according to their selected difficulty.

### World at War

Expanded **IW-Pad** support across all 32-bit World at War Campaign and Zombies builds (**1.0–1.7**, Steam and Offline) for wired and Bluetooth controllers (Xbox, PlayStation, Switch, 8BitDo, Logitech and generic XInput/DirectInput pads), with full console aim assist and lock-on, proper handling alongside **T4M-Enhanced**, clean fallback to native 1.2+ controller support when needed, and smarter automatic PlayStation vs. Xbox button icon detection.

### App updates and interface

Unified Markdown rendering between the **Update Available** popup and the **What’s new** sheet so headings (`##`, `###`), bold text, inline code, lists, and tables format consistently everywhere.

## 1.5.6 - Modern Warfare 4, ARM64 and performance improvements

### Modern Warfare 4

Play the **offline campaign** from **Your Own Game Files**. MW4 runs on Wine 12 ARM64 through Apple CrossArchitecture, with MetalFX Temporal upscaling and optional Metal 4 frame generation. Requires macOS 27 or later and a full GPTK 4 import.

Two-stage reflections reduce GPU load. An optional overlay shows the default keys **3, 4 and 5** when dialogue icons appear corrupted in MAYHEM. It requires 16:9 fullscreen and Screen Recording permission. No images or audio are saved.

### Warzone and Modern Warfare (2019)

**IW8-Mod adds Caldera for Warzone 1.64+**, tested on 1.64. **Verdansk 1.44** starts faster with CrossArch and has smoother frame pacing. Each map keeps its own graphics profile and shader cache.

**MW2019 1.67** now supports campaign and local multiplayer with bots on experimental Wine 12 ARM64. New CrossArch profiles can import Rosetta settings, controls and progress. Rosetta 2 remains the default for MW2019 and Warzone with GPTK 4.

Reduced Rosetta stalls, cutscene artifacts and unwanted graphics resets. Added controls for Metal 3, Metal 4, MetalFX and frame buffering.

### Performance on M1 Pro

| Scene | Runtime | Earlier FPS | Current average FPS |
|:---|:---|---:|---:|
| Verdansk 1.44, Karst Bridge | CrossArch | 30 | **87.6** |
| Caldera 1.64, Industrial Docks | Rosetta 2 | - | **58.8** |
| MW2019, Hackney Yard with three bots | Rosetta 2 | 23.3 | **72.0** |
| MW2019, Fog of War | Rosetta 2 | 19.4 | **68.6** |

Current averages cover about two minutes per scene at 1080p output on a 16 GB M1 Pro. The earlier 30 FPS in Verdansk is a player estimate. Caldera had no previous test. The early MW2019 samples lasted 8–16 seconds on different routes, so comparisons are approximate.

In a separate Hackney Yard test on CrossArch, switching from three buffers to two cut the number of frames over 100 ms during camera turns **from 22 to 6**.

### Black Ops 7

Fixed a Kronos issue that prevented Mac and Windows players from joining the same squad. Fixed a freeze when switching apps on CrossArch.

On compatible Macs, **Automatic** selects Wine 12 ARM64 and Metal 4, with Rosetta 2 as a fallback. Player settings carry over. Improved shader caching, audio defaults and input latency. MetalFX frame generation adapts to your GPU.

### A new look for Siliconium

The new icon supports Light, Dark, Clear and Tinted appearances. The redesigned sidebar groups Plutonium with Steam and Battle.net under **Libraries**. Press **⌘F** in Steam Library or Your Own Game Files to search by title, abbreviation or year.

The optional welcome guide lets you choose a library, check your display and set up voice chat or Bluetooth controllers. Reopen it from **Help → Welcome to Siliconium…**.

### Controllers and launchers

Improved USB and Bluetooth detection and button mapping in MW4, BO7, MW2019 and Warzone for DualShock 4, DualSense, DualSense Edge, Xbox, Switch Pro, Joy-Con and 8BitDo controllers.

**Plutonium** downloads its installer while Wine sets up, shows progress in MB and MB/s and waits for the launcher to open before prompting for sign-in. **Battle.net** refreshes its library and status in parallel and offers clearer guidance for external drives.

**MW2 Campaign Remastered** adds **Check offline files** in Battle.net and Your Own Game Files. Fixed a folder link that could hide missions from H2-Mod. First-time setup still requires an internet connection.

### Settings and stability

Graphics presets adapt to your Mac. Added per-game **Restore Defaults**, clearer accessibility labels and better layouts for small windows. CoD 1 and United Offensive now validate custom resolutions before saving.

Improved HiDPI and refresh rate restoration, runtime resets and crash reports. Fixed the link to [Apple’s GPTK 4 page](https://developer.apple.com/games/game-porting-toolkit/).

### Known issues

Occasional stutters and startup failures remain. Caldera 1.64 can lose the 3D scene while the HUD stays visible. IW8-Mod detects 1.67, but Warzone gameplay on that build remains unverified.

## 1.5.5 - T7 Patch, game fixes and faster library scans

**Black Ops III on Steam**

- You can use [T7 Patch](https://github.com/Scroptss/T7Patch) on your first launch. Once Steam finishes installing the game, select **T7 Patch** below **Clean Ops** and press **Play**. Steam handles any remaining setup, including DirectX.
- Siliconium checks for stable updates at launch, keeps your settings and uses the last verified version offline.
- If BO3 exits after certain startup crashes, Siliconium retries once with T7 Patch enabled. Pressing **Play** twice no longer interrupts a running game.

**T7 Patch is experimental on Wine.**

**Mods and multiplayer**

- Fixed an issue that prevented players from joining certain **IW4X Zombies** servers.
- **Infinite Warfare** now opens CB Launcher when you press **Play** with IW7-Mod, so you can use your friends list and send invites.

**Game fixes**

- Fixed a microphone capture bug in **Black Ops 7** and added local logs for party connection issues.
- In **Black Ops II**, you can prepare shaders for individual Plutonium maps under **Settings → Shaders → Prepare a map**. This update also improves shader cache sharing and fixes a bug that made objects disappear during shader compilation.
- Fixed unresponsive buttons in **World at War** on copies where only the sticks worked. IW-Pad now offers Xbox and PlayStation button icons.
- Improved IW-Pad menu navigation in **Call of Duty (2003)**. COD1Plus Multiplayer now uses your Campaign sensitivity, deadzone and invert settings for the right stick.
- Improved first-time Steam CD key registration for **CoD 1, United Offensive and CoD 2**. Added an audio fallback for CoD 1 and United Offensive if sound fails to start.

**Performance and stability**

- Steam and Battle.net libraries scan faster. On an M1 Pro, the median scan time for a Steam test library fell from **8.23 seconds to 0.15 seconds**.
- Added a Wine startup fix for **Modern Warfare (2019), IW8-Mod and Black Ops 7** on macOS versions before 27.
- Fixed a freeze during game launches and added automatic recovery after interrupted engine updates.

**App improvements**

- Added **Quit Steam**. Canceling an incomplete Steam download now preserves installed games and updates.
- Improved Nintendo Switch Pro Controller detection.
- Updated the **Smart HiDPI** guide to explain when Black Ops 7, Warzone and World at War switch to 1× display mode.
- Added local crash reports under **Siliconium → Show Logs**. Reports stay on your Mac.

## 1.5.4 - Black Ops 7 (Kronos), MW2019 Offline & World at War Updates

**New**
- **Black Ops 7 (Kronos):** Added to Steam Library with Kronos Depot Downloader and Kronos Launcher built in. You can download packs individually (Campaign, Multiplayer, Zombies, Warzone, or Everything) plus extra languages, and install straight to an external drive. Runs with Rosetta 2, Wine 11.0, your imported Apple GPTK 4 (D3DMetal 4), Bridgeplay 2x Frame Generation, and MetalFX, with automatic HiDPI desktop restore on exit. Note: Warzone may crash.
- **Modern Warfare (2019) Offline:** Added to Offline -> Your Own Game Files using Rosetta 2, Wine 11.0, and Apple GPTK 4 (D3DMetal 4). IW8-Mod (Warzone) now supports Apple GPTK 4 too. Note: Offline Multiplayer in MW2019 may crash right now, still working on it.
- **World at War Offline & 1.0 controller support:** Added to Offline -> Your Own Game Files with a 32-bit IW-Pad auto-scanner so retail 1.0 copies get native controller support and aim assist, plus smoother Metal D3D9 frame pacing.

**Improved & Fixed**
- **Call of Duty (2003) & United Offensive:** Added a combined `COD1Plus+IWPad` option (COD1Plus for Multiplayer, IW-Pad for Campaign), fixed a WineMetalGL VBO crash/stutter, and added classic UI packs for CoD 1, UO, and CoD 2.
- **Infinite Warfare (IW7-Mod):** Integrated CB Launcher for accounts and friends.
- **Display restore:** More reliable HiDPI restore when games exit or launch scripts close.

## 1.5.3 — External Drive Support & Update Prompt

**New**
- **External drives for Steam & Battle.net:** connected external SSDs/drives are now automatically mapped to persistent drive letters (`D:`, `E:`, etc.) so Steam and Battle.net can see them and install games there.
- **External Drives manager:** added an **External Drives…** button in both Steam Library and Battle.net to add or remove external Steam libraries, map drives, check free space, and warn when a drive is unplugged. Community clients (`CoD4X`, `COD1Plus`, `IW7-Mod`, `Horizon MW`, `BO3 Mod Tools`) keep their zero-space copies on the same external drive.

**Changed**
- **Updates now ask before installing:** Siliconium checks for new releases quietly and shows a small `Update` pill in the top-right corner with the release notes and an **Install & Relaunch** button, instead of updating and restarting on its own.

## 1.5.2 — CoD 1 Custom Resolutions & Stutter Fix, Universal 32-bit MW3 IW-Pad & IW4X Fixes

**New**
- **CoD 1 & United Offensive custom/4:3 resolutions:** choose `Native`, `1440×1080`, `1280×960`, `1024×768`, or a custom size with `Stretched` or `Black bars` scaling in per-game settings.
- **Universal 32-bit MW3 support in IW-Pad:** automatically detects and hooks older/offline 32-bit `iw5sp.exe` builds (`1.4.382`–`1.9.461`, `iw5-mod.exe`), alongside Steam 64-bit.

**Fixed**
- **CoD 1 & UO mid-match stutters (WineMetalGL `4.6.0-sil2`):** eliminated shader compilation hitches from dynamic lights and fog.
- **IW4X (`r5510`) fastfile conversion loop:** automatically quarantines corrupted legacy `oilrig_load.ff` files from old MW2 packs and fixes the false `"first start"` status on every launch.
- **IW-Pad build warnings:** displays a clear warning if an unsupported MW2/MW3 build is detected instead of silently falling back.

## 1.5.1 — Faster Call of Duty (2003) & United Offensive (Direct OpenGL → Metal)

**Improved**
- **Call of Duty (2003) & United Offensive now run directly on Metal (WineMetalGL 4.6.0):** replaces the GLDirect → D3D9 hop on macOS 15+ with direct OpenGL → Metal, hardware GPU VBOs, and a persistent shader/pipeline cache. On an M1 Pro (1080p, 17-player Timedemo1), averages jump from **61 FPS to 186 FPS (~3x)**. You can still switch back to GLDirect anytime from per-game settings.
- **250 FPS option for CoD 1 / COD1Plus:** added `250 (max COD1Plus)` to per-game settings, and choosing `No cap` with COD1Plus now uses 250 FPS (the competitive ruleset limit) instead of falling back to your monitor's refresh rate.

**Fixed**
- **Settings Save button hidden below scroll:** pinned the `Cancel` / `Save` bar to the bottom of the Settings sheets so it stays visible without scrolling.

## 1.5.0 - MWR (Horizon MW), MW2 Remastered, MW 2019 (IW8-Mod), App Shortcuts & More

**New**
- **Modern Warfare Remastered (2016) & Horizon MW:** added to Steam Library (Campaign and Multiplayer), Offline (Your Own Game Files), and a dedicated **Horizon MW** tab. Includes the built-in HMW Launcher 2.x updater, automatic Steam detection with zero-space APFS copies (Steam files stay untouched), borderless fullscreen, and Siliconium's DXMT tessellation fixes.
- **Modern Warfare 2 Campaign Remastered (2020):** added to **Battle.net** (with optional **H2-Mod** fix for offline play without Battle.net) and **Offline -> Your Own Game Files** (via H2-Mod without touching your game folder). Includes Siliconium's Rosetta 2 Arxan TLS startup fix (`h2-dwmapi.dll`), Apple silicon VRAM/GPU tuning, and DXMT indirect tessellation fixes (`dxmt-ts-indirect-v0.80.patch`) for missing terrain patches and Metal memory errors.
- **Modern Warfare (2019) via IW8-Mod (Warzone with bots):** new dedicated **IW8-Mod** tab using an isolated FEX + Mullion DX12 runtime (MetalSharp-Wine 14.0 plus Siliconium's FEX, Mullion, and wsd performance/input patches downloaded on demand with SHA-256 verification). Includes automatic VRAM/graphics tuning for your Mac, Retina resolution scaling, persistent shader and FEX code caches, direct HID mouse input with lossless 250 Hz coalescing, and a Rosetta 2 + D3DMetal fallback. Tested with MW (2019) v1.44 and Nebula's IW8-Mod (builds v1.50+/v1.67 include Ricochet's kernel driver and cannot run on macOS/Wine). Setup info is available on our [Discord](https://discord.gg/4hpEXFqvNR).
- **macOS App Shortcuts, Launch Links & Dock Quick Play:** create standalone `.app` shortcuts with custom icons for your Dock, Spotlight, or Launchpad from any game menu, copy `siliconium://play/...` links for Apple Shortcuts or CLI (`--play`), or right-click Siliconium in the Dock to launch any installed game directly with a minimal floating HUD.
- **Per-game settings for Steam, Battle.net & Offline:** every title row now has its own settings button to override the frame-rate cap (including 125 FPS for CoD 1, UO, and CoD 2) and toggle patches individually without changing your global defaults.
- **COD1Plus (1.6X) for Call of Duty (2003):** added to the Fixes menu for Call of Duty Multiplayer (Steam and Offline folders with `CoDMP.exe`). Auto-updates from GitHub and runs in an APFS clone so your original files and Campaign stay untouched.
- **MW2 Enhanced (and MW2 Enhanced + IW-Pad) for Modern Warfare 2 (2009):** added to Steam MW2's Fixes menu for 2-player online and split-screen campaign co-op, developer console, weapon FOV, and raw mouse input, with optional IW-Pad controller support combined. Auto-updates with SHA-256 verification and cleans up on exit.

**Fixed & Improved**
- **Black Ops III (BOIII / Ezz) custom maps & Workshop not showing (#6):** fixed the Steam drive mapping (`winpath.sh`) so BOIII can resolve `steamapps/workshop/content/311210` while keeping BO2's short-path fix intact, and automatically migrates existing setups from 1.4.2-1.4.5.
- **Call of Duty (2003) & United Offensive graphics and brightness:** GLDirect now applies in-game gamma in a GPU shader pass instead of changing macOS display gamma (no more washed-out desktop or other apps), fixes black 24-bit menu/lightmap textures under `mtld3d`, enables 16x anisotropic filtering, and prevents first-run auto-detect from lowering texture quality.
- **Automatic Steam CD key registration:** CoD 1, United Offensive, and CoD 2 now automatically register your Steam CD key into the prefix on first launch if it is missing.
- **Partial Steam installs:** multi-part games like MWR can now be played as soon as one part is installed (for example, Multiplayer only for Horizon MW).
- **IW-Pad 64-bit reliability:** checks the executable build before injecting and no longer wraps 64-bit Steam MW2/MW3 with `x87sidecar`.

## 1.4.5: Bot Warfare for CoD4X & IW4X

**New**
- **Bot Warfare for CoD4X (Call of Duty 4):** install [IW3 Bot Warfare](https://github.com/ineedbots/iw3_bot_warfare) (`v2.2.0`) and the CoD4x local server straight from the CoD4X tab (SHA-256 verified, ~8.5 MB, Steam files stay untouched). Pick any of the 20 stock maps and game modes on the card and hit **Play with Bots**. Siliconium starts the local server, connects you automatically, lets you change maps mid-game (`Esc → Call Vote` or `/rcon`), and closes the server when you quit.
- **Bot Warfare for IW4X (Modern Warfare 2):** install [IW4 Bot Warfare](https://github.com/ineedbots/iw4_bot_warfare) (`v2.3.0`, SHA-256 verified, ~2.5 MB) straight from the IW4X tab and launch straight into it with **Play with Bots** (or through **Mods → `mp_bots`**) for Private Match with bots.

## 1.4.4 — Smoother 60–160 Hz Frame Pacing, Mouse Fix, 5 New Offline Campaigns & Fixes

**New**
- **5 new games in Offline → Your Own Game Files**: added **Call of Duty (2003)**, **United Offensive (2004)**, **Call of Duty 2 (2005)**, **Advanced Warfare (2014)**, and **WWII (2017)** (10 offline campaigns total), all with Siliconium's full patches.
- **Easier offline folder selection**: **Your Own Game Files** now only checks for the game's `.exe`, so different retail/offline folder layouts work out of the box (and CoD 1 + United Offensive auto-link if they share a folder).

**Improved**
- **Much smoother 60 Hz & 120–160 Hz gameplay**: lower input latency and steadier frame pacing across every Direct3D 11 and Direct3D 9 game (up to **~60% less input lag at 60 Hz** and smoother aiming with high-polling-rate mice).
- **Direct HID mouse input**: eliminates camera jumps when aiming and shooting rapidly if third-party mouse/window apps are running on macOS, with an automatic in-app helper if a conflict is detected.
- **Plutonium Online launcher**: launching directly from Plutonium's own window now gets the same fixes (Cmd+Tab, mouse, pacing, fullscreen, and audio).

**Fixed**
- **Call of Duty (2003) & United Offensive black screen on fresh installs**: now automatically fetches Microsoft's native `d3dx9_43.dll` and `d3dcompiler_43.dll` (falls back to Apple OpenGL if offline).
- **Black Ops (Plutonium / external folders) missing gunfire audio**: now automatically fetches Microsoft's native `xaudio2_7.dll` when the game folder doesn't include a DirectX redistributable.
- **Plutonium logout loop**: signing out of Plutonium now simply asks you to sign in again instead of marking it as missing and re-downloading it.
- **Dual-monitor setups (Infinite Warfare & WWII)**: games now open on your chosen macOS primary display instead of forcing the built-in screen.

## 1.4.3 — Native Metal for CoD 1, UO & CoD 2, Steam Ownership & Forced IW4X Updates

**New**
- **Native Metal D3D9 (`mtld3d`) for CoD 2**: patched `mtld3d v0.15.5` for PECompact2 executables with Smart HiDPI and sub-ms pacing — **+31.3% SP** (`233.7 → 306.7 FPS`) and **+10.3% MP** (`191.1 → 210.8 FPS`) uncapped at 1440p 4× MSAA, **locked 160 FPS** (`1% low 63–80 → 160 FPS`, **+100–153%**), **−69% GPU**, **−44–71% CPU**, and **−106–179 MB Metal RAM** (`D3D9_MTLD3D=0` restores DXVK).
- **Native Metal (`GLDirect → mtld3d`) for CoD 1 & United Offensive**: **locked 160 FPS** at 1440p (`1% low 70–80 → 160 FPS`, **+100%**), **−34–55% GPU**, **−45–69% CPU**, and **−41–60% Metal RAM**, with Smart HiDPI, shared CoD 1/UO shader cache, and GLDirect foliage/fog fixes intact.
- **Steam Library ownership check**: reads Steam's local `packageinfo.vdf` offline (works with private profiles) to badge unowned games (`Not owned` + **View in Store**) and skip them in **Download all**, automatically refreshing stale caches after purchases, refunds, or account switches (plus a manual **Refresh** button).

**Improved**
- **Forced IW4X launcher & file updates**: auto-updates missing, outdated, or unverified `iw4x-launcher.exe` to the latest GitHub release, clears stale `cache/iw4x.db` so pre-existing MW2+IW4X folders re-verify all files, and adds a manual **Update IW4X** button.

## 1.4.2 — Black Ops II Long Path Fix

**Fixed**
- **Black Ops II (Plutonium) blank menus and crash when installed through Steam Library (#3)**: when Black Ops II was installed inside Siliconium's Steam prefix and launched through Plutonium's prefix via `Z:\Users\...\prefix-steam\drive_c\Program Files (x86)\Steam\steamapps\common\Call of Duty Black Ops II`, the ~167-character `.ipak` path overflowed BO2's image-pack path buffer (`ipak file not found: base`, missing menu textures/text, then crash). `winpath.sh` now automatically maps long game directories (`> 80` Windows characters) through a shared Wine drive letter (e.g. `P:\Call of Duty Black Ops II`) for Plutonium (T4, T5, T6, IW5), BOIII, and offline/custom folders, and refreshes previously saved long paths on launch or when opening Plutonium. Thanks to **Andytizer** for the detailed diagnosis and reproduction in #3.

## 1.4.1 — Improved Logs & Special-Character Home Folder Fix

**Improved**
- **Better logs for troubleshooting**: Show Log and Copy now include a non-identifying system summary at the top (Siliconium version, macOS version and build, Apple silicon chip, RAM, Rosetta 2 status, engine/x87sidecar versions, display mode, prefix status, and free disk space) and automatically attach the newest error log when a setup step fails without naming a specific file.
- **User privacy in logs**: automatically redacts the user's macOS home directory and username (both Unix `/Users/<name>` and Wine `Z:\Users\<name>` paths) before displaying or copying logs, and removes full paths from engine install messages.

**Fixed**
- **macOS home folders ending in a dot or space (e.g. `/Users/<name>.`)**: Wine strips trailing dots and spaces from path components, which broke every prefix, Steam, and Plutonium launch with `could not load kernel32.dll, status c0000135`. Siliconium now automatically detects this and uses a private `0700` Wine-safe data directory outside the user's home folder, migrating any already-downloaded engine automatically.

## 1.4.0 — Native Metal D3D9, SIMD Audio & Lighter App

**New**
- **Native Direct3D 9 → Metal (`mtld3d v0.15.5`)**: replaces DXVK + MoltenVK on 32-bit CoD 4, CoD4X, World at War, Black Ops, MW2 / IW4X, and MW3 — delivering locked **150–160 FPS at 2560×1440** (up to **+45% higher FPS** on WaW Zombies and CoD4X, plus a custom DXSO float-clamp fix for *Call of the Dead* frost shaders). `D3D9_MTLD3D=0` keeps DXVK + MoltenVK if needed.
- **Custom SSE2 + SIMD 32-bit Audio (`dsound.dll`)**: **7.1× faster** audio mixing (**−86% audio CPU** under 24-voice load; **14× less audio-thread CPU** live in MW2 32-bit) with zero dropouts (`DSOUND_SSE=0` restores stock Wine `dsound.dll`).
- **Unified Plutonium Launcher & Offline *Your Own Game Files***: World at War, Black Ops, Black Ops II, and Modern Warfare 3 now live in one unified **Plutonium Launcher** sidebar section, while **Offline → Your Own Game Files** plays your own CoD 4, MW2, MW3, BO2 (with **T6SP-Mod** on by default), and Ghosts folders directly without Steam — with **IW-Pad v0.1.3** (32-bit & 64-bit), **IW3SP-MOD**, and automatic folder linking to Plutonium, IW4X, and CoD4X.
- **Live download speed & ETA**: real-time MB/s and remaining time for Plutonium, IW4X, BOIII, IW7-Mod, and engine setup.
- **Smart HiDPI & Pre-warmed Wine engine**: keeps sharp HiDPI on D3D9 (`mtld3d`) and BO2 with zero display mode switch; pre-warms `wineserver` in the background to cut cold launches by **~4 seconds**.
- **Screenshots & streaming**: macOS screenshots and screen recordings (`Cmd+Shift+3/4/5`) no longer minimize fullscreen games, and a new **Hide fullscreen game on Cmd+Tab** toggle supports Discord/OBS window capture.

**Changed**
- **23% smaller app (`144 MB → 111 MB`)**: unified the tessellation-fixed DXMT translator (`winemetal.so`) engine-wide across every Direct3D 11 game, eliminated the separate `cache/aw-engine` clone, and removed unused payload DLLs.
- **Apple Silicon D3D11 tuning**: **+18% FPS**, **−62% frame-time spikes (p99)**, and **−280 MB RAM** on **WWII**; **+10–30% FPS** and **−570 MB RAM** on **Black Ops III** with balanced first-start render scale (keeping crisp native menus/HUD); **−230 MB RAM** and smooth first-start render scaling on **Black Ops 4** for base & Pro Apple silicon Macs.
- **Bundled `x87sidecar v1.9.1.2`**: includes upstream SMC memory-leak and `fild m64` fixes, auto-upgraded on existing engines.
- **Smoother SwiftUI app**: moved log streaming and filesystem status checks off the main thread so script output never causes UI redraws.

**Fixed**
- Fixed a macOS BSD `awk` first-launch bug in `cfg_batch()` that silently skipped initial defaults on brand-new Plutonium and IW4X installs (leaving BO1 at `800×600` on first launch).
- Fixed orphaned `winedevice.exe` background processes surviving game exit and case-sensitive window tracking for `BlackOps4.exe`, `BlackOps3.exe`, `BlackOps.exe`, `CoDWaW.exe`, and `T6SP-Mod.exe`.
- Fixed BO2 offline black-screen hangs on mismatched `localization.txt` (automatic repair with backup) and enabled bidirectional local `mtld3d` shader cross-seeding across sibling D3D9 installs.

## 1.3.2

**Changed**
- **Fullscreen no longer captures the display**, in every game and launcher (Plutonium, IW4X, BOIII, the Steam Library, Battle.net, the BO3 Mod Tools' map tests): the screen can be recorded while you play, a windowed game no longer has black behind it, and Cmd-Tab no longer waits for the display to be released. Games still start in real fullscreen, in the same display mode as before. The "Direct fullscreen" switch is gone (`CAPTURE_DISPLAY=2` in settings.conf brings the capture back, for comparisons).
- **Every game follows your Mac's resolution**: each start puts the game in fullscreen at the desktop's own size and refresh rate, so changing the Mac's resolution (for example from 1920x1080 to 2560x1440) needs nothing else. An unscaled HiDPI desktop (for example "looks like 1920x1080" on a 4K display) keeps its mode; a scaled one (for example "looks like 2560x1440" on a 4K display, drawn at 5K) runs at the 1x mode of its size while you play, as macOS would otherwise redraw every frame at 5K, and comes back when the game ends (`KEEP_HIDPI=2` keeps a scaled one too; `KEEP_HIDPI=0`: every HiDPI desktop at 1x). Launchers and tools (Steam, Battle.net, BOIII's launcher, the BO3 Mod Tools) stay windowed.
- BO3 Mod Tools: map tests (Run) start in macOS Game Mode as the Steam Library's games do (`MODTOOLS_GAME_MODE=0`: off), and the launcher's window comes to the front and back after Cmd-Tab like a game's.
- **Display check in the app**: Siliconium shows your main display's mode and what the games will use on it (resolution, refresh rate, HiDPI kept or 1x, frame cap) when it opens for the first time and whenever you change the display's settings; the display line at the bottom of the sidebar shows it again. It reports the same rule each game start applies.

**Fixed**
- **Black screen with sound for minutes at a game's start (intro and menu not drawn)**, in the Direct3D 9 games (Black Ops, World at War, Modern Warfare 2 and 3, IW4X, CoD4X, the Steam Library's older games): our shader cache read its saved shaders one at a time before the game could draw anything, which took minutes whenever macOS's own shader cache no longer held them (for example after a macOS update). It now reads them in the background, side by side, and the game no longer waits for it.
- **A game started from Siliconium comes to the front when its window appears**, also if you switched to another app while it loaded (until now it stayed behind that app, and Black Ops showed only black until a click). Once per start; switching away later is yours.
- **Back from Cmd-Tab, the game takes clicks, keys and the controller at once** in every game (Black Ops came back on screen but took no click until a second Cmd-Tab): the restored window is made the foreground window, as it already was for WWII.
- **Modern Warfare 3 (Plutonium) runs at the display's real refresh rate after a display change**: it kept a refresh rate saved for an earlier display setting (for example 160 Hz with the display at 144 Hz, against its vsync), and a start right after Siliconium put the desktop's mode back could read the old mode's rate. Every start now uses the rate of the mode the display is really in.
- **Cmd-Tab is stable in every game and every display mode (fullscreen, fullscreen window, windowed), also after changing it in the game's options**: a game you leave can no longer bring itself back in front (Black Ops II came back by itself a few milliseconds after each Cmd-Tab), and when you come back the game's window is restored and made the active window at once, inside the game, as a taskbar click does on Windows (a game that had minimized itself, such as Black Ops II, sometimes took no click or key until another Cmd-Tab). As on Windows, only you bring it back: Cmd-Tab, a click on it or the Dock.
- **Black Ops II (Plutonium and Steam) starts at your Mac's resolution**: it took the resolution of the previous game from its own hardware profile (not from its settings file), opened at that size and switched the display while it ran. Your display mode choice in its options (fullscreen, fullscreen window, windowed) is kept: it is no longer turned into fullscreen at each start. `BO2_SCREEN=0` leaves the resolution to the game.
- **Cmd-Tab out of a game no longer leaves a black screen behind the other app**, in every game and launcher: without display capture, macOS only deactivated the game and its fullscreen window stayed on screen. The game now hides itself when you switch to another app (as on Windows with Alt-Tab, and as before when the display was captured) and comes back with Cmd-Tab. The game keeps its 1x display mode until it quits (no display switch at each Cmd-Tab; `CMDTAB_DESKTOP_MODE=1` in settings.conf gives a HiDPI desktop its own mode back while the game is hidden, with a short display switch each way). Only for a window that covers the screen (a launcher, Steam or the Mod Tools' editors never hide) and only from the game's third second in front. `HIDE_ON_CMDTAB=0` in settings.conf turns it off.
- **The microphone is asked for once**, when Siliconium first opens, for every game, with a short reason. macOS asked again game after game (and after each update), because the answer was tied to each build of the app; it now holds across games, builds and updates.
- BO3 Mod Tools map tests: fullscreen at the desktop's size and refresh rate (no display-mode switch: seconds of black screen at each Cmd-Tab), and the window comes back at once after Cmd-Tab, as in the Steam Library.
- **Every game's refresh rate and frame cap now come from the mode the display is really in while it plays**, on any resolution, refresh rate or HiDPI setting: the frame cap, the games' refresh setting and the display hold now use one rule (a 1x desktop below its size's best rate is switched to that rate while the game runs, as the games asked for it anyway; panels that report no refresh rate get their real one instead of 0). A game started right after another one could read the previous game's display mode.
- Modern Warfare 3 (Plutonium) follows the desktop's resolution at every start, as the other games (only its first start set it), in both modes.
- A refresh rate you change while a game runs (same resolution) stays after the game ends; the display is no longer put back to the rate it had when the game started.
- BO3 Mod Tools: map tests use the refresh rate of the mode their display hold uses (as the Steam Library's Black Ops III).

## 1.3.0 — Black Ops 4 & WWII

**New**
- **Battle.net** section, below the Steam Library: Siliconium installs Battle.net for Windows in its own prefix, and **Black Ops 4** plays from it, with two Wine fixes of our own for Battle.net's games only.
- Black Ops 4: **Shield (Project-BO4)** in its **Fixes** menu: the game without Battle.net's online services (Shield's own Demonware server emulator), with an in-game console and GSC and Lua mods. Siliconium uses Build R2, the community's update for the game's current version, downloads it from GitHub the first time and takes it out of the game's folder when the game quits, with Shield's settings and log: the game's own files are never changed.
- Steam Library: **Call of Duty: WWII** (campaign, Multiplayer, Nazi Zombies). Our fixes make online Multiplayer about twice as fast (~60 FPS on an M1 Pro) and campaign missions load about 45 s sooner.
- Steam Library: a **BO3 Mod Tools** button for Black Ops III downloads Treyarch's Mod Tools; launcher, Radiant, compiling, lighting and linking work, in a workspace that never changes Steam's files, and the launcher opens in macOS Game Mode.
- Steam Library: **Clean Ops** in Black Ops III's **Fixes** menu, the community patch for Black Ops III's Multiplayer (protection against exploits and crashes, its cheater blacklist, peer-to-peer hosting with its own server browser, an in-game menu). Siliconium downloads it from its author the first time, keeps its updates and settings between games, and takes it out of the game's folder when the game quits; Steam's files are never changed. It connects to its own server with your Steam ID. Its menu key is Insert: on a Mac keyboard choose End (fn+→) in its menu. It also works in the map tests the **BO3 Mod Tools** start (Run).
- **macOS Game Mode in every game**, also Plutonium, IW4X and the 32-bit Steam games (WWII campaign: ~76 FPS instead of 53-54). `GAME_MODE=0` in settings.conf turns it off.
- Every game **comes to the front by itself** when it starts: the menu bar no longer stays over it until a click. Only once, and only while Siliconium, Steam, Battle.net or the game's launcher is in front, never over another app.

**Changed**
- **Your Mac keeps its display mode while you play** when the desktop is an unscaled HiDPI mode at the game's size (for example "looks like 1920x1080" on a 4K display): no mode switch when a game starts, ends or is left with Cmd-Tab. A scaled desktop (one that macOS draws larger than the panel) is still held in a 1x mode while the game runs. `KEEP_HIDPI=0` in settings.conf holds every fullscreen game in a 1x mode as before.
- **Steam Library: every game starts in fullscreen at your display's size, every time** (now also the profiles of Call of Duty 2, World at War, Modern Warfare 2 and 3, Advanced Warfare and WWII, whose multiplayer profile had turned windowed). `STEAM_SCREEN=0` (or `WW2_SCREEN=0` for WWII only) in settings.conf keeps a window you chose in a game's options.
- **Black Ops (all modes, Plutonium and Steam): a map you never played loads about 3x faster and no longer freezes** for 0.4-1 s when something new is drawn (on an M1 Pro: a new multiplayer map 38 s → 12 s on its loading screen; worst frame in play 56-69 ms instead of 831 ms). `BO1_ASYNC_LEVEL=1` in settings.conf brings back the old behaviour.
- **Modern Warfare 3 (Plutonium and Steam): no more freeze when a map you never played starts** (274-331 ms as play began): its shaders are prepared on the loading screen. `IW5_PRELOAD=0` in settings.conf turns it off.

**Fixed**
- **Back from Cmd-Tab within about a second**: the window-restore helper now waits in the background from the game's start (starting it took seconds of black screen, 6-8 s in Black Ops 4).
- Steam Library: a game whose campaign and multiplayer are two Steam apps in one folder (Modern Warfare 2, Modern Warfare 3) showed both parts as downloaded when only one was; games whose files were deleted showed as installed (Download now asks Steam to check them, which downloads their files again).
- Black Ops and Black Ops II (Plutonium) held the display at the resolution saved in their profiles instead of the desktop's.
- Modern Warfare 3 (Plutonium): the display is handled as in the other games (its multiplayer had no 1x mode on a scaled desktop, and the other mode's never worked).
- Steam's World at War: Siliconium's settings are written to the profile the game reads (they went to a file in the game's folder that it ignores).
- A display mode left behind by a game that crashed or was forced to quit is put back when Siliconium opens and when a game starts or stops, unless you chose another mode since.
- Black Ops' gunfire sound fix (Plutonium and Steam) also finds Microsoft's XAudio2 in Black Ops II's folder or Steam's Black Ops / Black Ops II.
- The progress notice at the bottom of the Steam Library and Battle.net pages was cut off by the window's edge.
- On a scaled desktop, the display stays in the game's 1x mode after Cmd-Tab (macOS put the scaled mode back and the game then drew at 5K: Black Ops 4 fell from 115 to 52 FPS).

## 1.2.1

**Removed**
- The Offline Black Ops II campaign section.

## 1.2.0 — Infinite Warfare

**New**
- Steam Library: **Call of Duty: Infinite Warfare**: campaign, multiplayer and Zombies from one Play button, fullscreen at your display's size and refresh rate, with the two DXMT fixes made for Advanced Warfare. The first start prepares its shaders once (about 3.5 minutes); later starts reach the menu in seconds.
- **IW7-Mod (CBServers)** section: Infinite Warfare through [CBServers' community client](https://github.com/CBServers/iw7-mod) (their servers, custom maps in `usermaps`). It finds your Steam download by itself or uses the folder you choose; Steam's files are never changed (it plays from an APFS copy that takes no extra space) and it shares its shader caches with Steam's game. Zombies: 55–70 FPS at High settings on an M1 Pro.
- Infinite Warfare's **Fixes** menu in the Steam Library: play the normal game or IW7-Mod (CBServers).
- **AlterWare** section: why AlterWare's Ghosts and Advanced Warfare clients cannot run on Apple silicon (nothing is installed).

**Fixed**
- Steam's **Call of Duty 4, Modern Warfare 2 and Modern Warfare 3** (campaign and multiplayer) and **CoD4X** did not start in 1.1.0 and 1.1.1 with controller mapping on (the default).
- CoD4X: servers that require Steam work now: Siliconium starts Steam for Windows in the background when it is set up (Settings → "Steam for servers that require it").
- BOIII and Steam's Black Ops III share Metal's compiled shaders, so the second one no longer compiles them again.
- CoD4X and IW7-Mod no longer keep a second copy of the game between games: uninstalling it in Steam gives all its space back, Time Machine never backs it up twice, and they start faster.
- Install downloads (about 270 MB) are no longer kept after setup.
- Siliconium's game logs no longer grow without limit.

## 1.1.1 — United Offensive

**New**
- Steam Library: **Call of Duty: United Offensive** (campaign and multiplayer), listed after Call of Duty, with Call of Duty's setup: GLDirect (OpenGL on Direct3D 9, sharing Call of Duty's compiled effects), fullscreen at your display's size and refresh rate, brightness kept after Cmd+Tab, controller mapping and the x87 accelerator. It installs into Call of Duty's folder, as on Windows; Steam needs Call of Duty in the same account.

**Fixed**
- Call of Duty and United Offensive (GLDirect): foliage now draws as with OpenGL — tree branches and leaves were missing and distant treelines showed as grey walls; lit models such as pine trees were drawn almost black; distant scenery had too little fog. Call of Duty's official timedemo: 138-139 FPS at 2560x1440 on an M1 Pro (141-142 before, with the trees missing). The first start after updating rebuilds some of GLDirect's compiled effects once.
- Black Ops II Zombies and Multiplayer (Plutonium and Steam): on some Macs gunfire and most weapon sounds were silent with Wine's XAudio2. Siliconium now uses Microsoft's XAudio2 2.7 from the game's own DirectX redistributable (for Plutonium, if the game folder has none: from Black Ops' folder or Black Ops / Black Ops II in Siliconium's Steam Library), as it already did for Black Ops. It can be turned off with "Gunfire sound fix" in Black Ops II's settings (Plutonium tab; Steam's Zombies and Multiplayer follow it). Steam's Black Ops II Zombies and Multiplayer are not tested in game with it yet. Thanks to [xsoapy69](https://github.com/xsoapy69) for the report and fix (issue #2).

**Not tested yet**
- United Offensive multiplayer (the campaign is verified: about 122 FPS on average in Bastogne's snow forest), and Steam's Black Ops II Zombies and Multiplayer with the new sound fix. See COMPATIBILITY.md.

**Details**

See COMPATIBILITY.md for what is verified per game.

## 1.1.0 — Steam Library

**New**
- **Steam Library**: play the Steam versions of Call of Duty, Call of Duty 2, Call of Duty 4, World at War, Modern Warfare 2, Black Ops, Modern Warfare 3, Black Ops II, Ghosts, Advanced Warfare and Black Ops III from Steam's own files, with Siliconium's setup: fullscreen at your display's size and refresh rate, controller support (also for the games without it on PC), shader caches, and no "Set Optimal Settings?" or "Safe Mode" prompts.
- **CoD4X**: a new section for Call of Duty 4 multiplayer through the CoD4X client, installed without any installer windows. With Steam's Call of Duty 4 it plays from its own copy, so Steam's files never change.
- **Fixes** menu for each Steam game: optional community fixes (IW3SP-MOD, T4Me, IW-Pad, T6SP-Mod), downloaded from their authors and checked before use. Off by default.
- IW4X, CoD4X and BOIII find your Steam downloads of Modern Warfare 2, Call of Duty 4 and Black Ops III by themselves; Settings → Change… picks another folder.
- Call of Duty runs through Siliconium's own GLDirect build (OpenGL on Direct3D 9): 137-159 FPS at 2560x1440 on an M1 Pro, about 45 before.
- Advanced Warfare: the freeze in gameplay and the crash after the first cutscene are fixed (long-session testing still in progress).
- A game's own Multiplayer or Zombies button starts the other part through Siliconium.
- Sidebar: Steam, Plutonium, CoD4X, IW4X, BOIII/EZZ, Offline.
- This window: what's new, once after each update.

**Fixed**
- BOIII (Ezz) v3.1.0 closed as the lobby loaded with Siliconium's default player name: the name is no longer padded with "^7", and the default name is now "Siliconium".
- Ghosts (also Siliconium's own): Ambient Occlusion and Tessellation are turned off at every start (both could freeze the GPU).
- Black Ops III: its "Safe mode" box no longer stops the start.
- Steam Library rows keep their buttons readable in a narrow window.

**Not tested yet**
- See COMPATIBILITY.md: the multiplayer parts of several Steam games; Modern Warfare 3 and Advanced Warfare multiplayer stay at "Connecting to online services".

**Details**

See COMPATIBILITY.md for what is verified per game.

**New (details)**
- A Steam section: Steam for Windows in its own prefix, the ten Call of Duty games with their parts and DLC, Play through Steam's own files with Siliconium's setup (direct launch with the Steam app id, per-game DXVK caches and settings, 1x display mode, display capture per game).
- 64-bit DXVK for Modern Warfare 2 and 3 (Steam's 64-bit executables), with async level 2 (`dxvk-x64-async2.patch`).
- Controller support for the games without it on PC (pad mapper: every button holds a key bound to the exact command).
- "Set Optimal Settings?" / "Safe Mode" answered No automatically (dialog guard).
- Settings files written before every start (resolution, refresh rate, frame cap, no vsync where needed), including Call of Duty and Call of Duty 2 profiles.
- Black Ops III from the Steam Library: its own setup (BOIII's settings in Steam's `players/config.ini`: first-start detail once, fullscreen at the display's size and refresh rate with the frame cap every start; 1x display mode; Media Foundation video decoders). A Workshop button (Steam's Workshop page for mods and maps) and "Play with BOIII", which opens the Black Ops III tab; BOIII uses Steam's Black Ops III folder by itself when it has no folder of its own.
- Depth of Field warning on Black Ops II (Plutonium, offline and Steam): it makes the game lag badly on a Mac.
- Sidebar: "Campaigns" is now "Offline" (Ghosts, Black Ops II); the Steam Black Ops II campaign tile is gone (the Steam Library plays it).
- Fixes picker per Steam game (one choice per game, off by default): IW3SP-MOD (CoD 4 campaign), T4Me (World at War campaign and zombies), IW-Pad (Modern Warfare 2 and 3 campaigns), T6SP-Mod (Black Ops II campaign). Each is downloaded once from its author's official source and checked against pinned SHA-256s (never shipped in the app); its files go into the game's folder only while that part runs and only where the game has no file of that name, and are removed when it quits.
- A game's own Multiplayer / Zombies button now starts the other part through Siliconium (Steam launch option `silrelay.exe %command%` + `steam-relay.sh`), so it gets its setup instead of Steam's plain start. Verified: Advanced Warfare campaign → Exo Zombies. Other games' buttons not tested yet.
- New **CoD4X** section: Call of Duty 4 multiplayer through the CoD4X community client (cod4x.ovh). Siliconium installs it from CoD4X's official releases (checked against pinned SHA-256s; no installer dialogs) and starts it with the Steam Library's Call of Duty 4 setup (DXVK, x87 accelerator, display mode, controller mapping), without Steam. CoD4X replaces two of the game's files (iw3mp.exe, mss32.dll), so with Steam's download it plays from its own copy in Siliconium's folder (APFS clones: no extra disk space); Steam's files are never changed. Verified: installs and starts without dialogs, a CoD4X server joined (the game asks once for the Call of Duty 4 key code, which Steam shows under Manage → CD Keys), 83-120 FPS in play at 2560x1440 (about 120 once its shaders were compiled; M1 Pro); Steam's folder identical afterwards.
- Sidebar order: Steam, Plutonium, CoD4X, IW4X, BOIII/EZZ, Offline.
- IW4X and CoD4X use Steam's Modern Warfare 2 / Call of Duty 4 when their tab has no game folder (as BOIII does with Black Ops III), with a note on the page; Settings has "Change…" for the game folder of IW4X, CoD4X and BOIII. The Fixes menus of Modern Warfare 2 and Call of Duty 4 open the IW4X / CoD4X tab.

**Fixed (details)**
- Black Ops III's own "Safe mode" box (after a game that did not quit properly) stopped the start: the dialog guard now matches its title.
- Modern Warfare 2: menu pointer no longer jumps to the centre (winemac mouse-look position patch, `WINE_MAC_MOUSELOOK=2`).
- Black Ops: Plutonium's T5 setup ported (shader warming, shipped pipelines, XAudio2, video memory, mouse dvars); audio crackle (`wine-coreaudio-bo1-steam.patch`); multiplayer renderer as native DLL.
- Call of Duty: "Failed to find Steam." (Steam's folder on its search path).
- Call of Duty: draws through our GLDirect build (OpenGL on Direct3D 9, then DXVK) instead of Apple's OpenGL: ~45 → 137-159 FPS at 2560x1440. GLDirect fixes: compiled-effect cache (d3dcompiler_43), direct glDrawElements, effect table bound (a full table crashed), fewer effect variants (disabled texture units and lights out of the key, sampler states set on the device: −63 % effects), effects compiled on a worker thread (no hitch on a new state), intro movies visible on non-4:3 displays (the game covers them with a black quad there, Apple's OpenGL included). `COD1_GLDIRECT=0` goes back to Apple's OpenGL. Source: `patches/gldirect-cod1.patch` on GLDirect 5 (MIT, notices in `payload/steam/cod1-gl/LICENSE.txt`).
- Call of Duty: brightness halved after Cmd+Tab or minimize (Wine restored macOS's gamma when the game lost focus; the game sets its ramp once): winemac applies the game's ramp again (`wine-winemac-reapply-gamma.patch`, `SIL_REAPPLY_GAMMA`, Call of Duty only).
- Call of Duty and Call of Duty 2 campaigns: black screen / lost mouse and keyboard after Cmd+Tab (the focus helper watched Wine's start.exe instead of the game); the game now starts in front, fullscreen, without the menu bar (Siliconium did not recognise their fullscreen window and stayed in front).
- Steam Library, every part gets its sibling's setup (not yet tested in game): Call of Duty Multiplayer draws through GLDirect like the campaign; Call of Duty and Call of Duty 2 Multiplayer get the campaigns' focus and fullscreen fixes; World at War Multiplayer gets the shipped pipeline list and the controller layout fix; Ghosts Multiplayer gets the campaign's settings (Ambient Occlusion and Tessellation off at every start) and focus helper.
- Call of Duty 2: menus drawn (own bindings for the 3D/cube variants of shader-model-1 samplers, `dxvk-d3d9-sm1-samplers.patch`, Call of Duty 2 only); random freeze at the start (startup cinematics skipped, `com_introPlayed 1`); new profiles open at the display's size and refresh rate, with trilinear texture filtering (the game's first-start detection picks bilinear).
- Black Ops II: stutter in Steam's BO2 → held at the display's 1x mode like Plutonium's BO2 (it ran on the scaled desktop).
- Black Ops II: Steam's parts share Plutonium's BO2 shader caches (DXMT database via `DXMT_SHADER_CACHE_PATH`, Metal's cache folder linked); they started cold and froze ~1 s at the first shot of a new effect (`BO2_SHARED_CACHE=0` keeps them apart).
- Ghosts: Ambient Occlusion and Tessellation are turned off at every start (both froze the GPU within minutes; Tessellation was only turned off the first time), also for Siliconium's own Ghosts; the Steam tile warns about them.
- Advanced Warfare: its own setup (it had inherited Ghosts' settings, whose names AW does not have); its profile is written before each start so it opens at the display's size and 1x refresh rate instead of 3840x2160 at 60 Hz.
- Advanced Warfare: the campaign closed after the first cutscene (Metal assertion in DXMT 0.80's tessellation pipeline) → upstream DXMT fix ab984cf backported for AW only (verified: the cutscene ends).
- Advanced Warfare: no longer freezes in gameplay. DXMT's emulated tessellation wrote one mesh workload past its payload when a patch's two inner tessellation factors differed (8 and 7), and dispatched more mesh threadgroups than declared (GPU page fault); fixed with two related bugs in the same code, for AW only (`aw-winemetal.so`, its own shader-translation cache; `dxmt-airconv-ts-workloads-v0.80.patch`). The three bugs are still in upstream DXMT (main, 2026-11-10).
- The app opens on the sidebar row that was selected when it was last closed (`-openSettings <game>` still wins).
- Steam Library: a game started with no extra arguments stopped the launcher (empty list under `set -u` in macOS's bash 3.2).
- Steam re-installed itself or refused games: overlay turned off in Steam's settings instead of moving its DLLs.

## 1.0.0 — Siliconium

The project has a new name and a new look. An existing installation moves over on its own the first time the app opens: the engine, Wine prefixes, Plutonium sign-in, shader caches and every game's settings stay as they were.

**New**
- New name, icon and interface. Every game sits in one sidebar, grouped by client, each shown as a tile with its engine code (T4, T5, T6, T7, IW4, IW5, IW6).
- Black Ops III for Mac (Steam's Mac version) is now optional and hidden. Ezz is the recommended way to play Black Ops III; turn the Mac version on in **View → Show Black Ops III for Mac (Steam)**.
- **Prepare all maps** (Settings → Shaders) for World at War, Black Ops, Black Ops II and Modern Warfare 2. It loads every map once, offline, so the first real visit to a map is complete: no late weapons or textures.
- Games open fullscreen at your display's size and its real refresh rate. A HiDPI desktop limited to 154 Hz now gets the 160 Hz of its native mode.

**Fixed**
- World at War, Black Ops, Modern Warfare 2 and Modern Warfare 3 open again on macOS 15. MoltenVK 1.4.0 rejected the memory 32-bit games use; the engine now uses 1.4.1 there and updates older engines by itself.
- Ghosts:
  - no longer freezes after a few minutes (its ambient occlusion pass read outside its buffer on the GPU);
  - no longer lags (character subdivision);
  - streams full-resolution textures;
  - no longer asks "Run In Safe Mode?" after being stopped.
- Black Ops III (Ezz):
  - no longer crashes when a match starts with a player name shorter than 16 characters;
  - no longer stops at 60 FPS (Ezz's `com_maxfps`);
  - starts the version chosen in the Ezz launcher, Stable or Beta.
- "Set Optimal Settings?" no longer waits hidden behind the game (Modern Warfare 2 looked frozen), and answering Yes keeps your settings, as No does.
- Modern Warfare 3 says right away when the game folder is missing its data (`main/iw_00.iwd`).
- Plutonium installs again when a folder in the path ends in a space. Siliconium now downloads `plutonium.exe` itself.
- "winemetal.so Not Opened": the engine no longer inherits the quarantine flag of a browser-downloaded app.
- Games start in about 8 s instead of 18: registry settings are written in one pass.
- Intro movies are skipped in World at War, Black Ops and Black Ops II.

## 0.9.5
- Plutonium installs again when the game folders sit below a folder whose name ends in a space or a dot.
- `plutonium.exe` is downloaded from plutonium.pw.
- Games run at the highest macOS priority (performance cores), and the app no longer naps while a game runs.
- macOS 26 and later: Black Ops II's cursor fix (a 1000 Hz mouse no longer lowers the frame rate) applies to every game.
- Ghosts: NVIDIA-only libraries are never loaded; tessellation and motion blur start off.
- Bluetooth controllers: Xbox Series (Bluetooth LE), Switch Pro, Joy-Con and 8BitDo are recognised for Input Monitoring.

## 0.9.4
- PlayStation controller detection in Wine games: DualSense and DualSense Edge over USB and Bluetooth. Thanks to cothromachd for the report.

## 0.9.3
- Ghosts (Campaign, Offline).
- DualShock 4 support; better Bluetooth controller responsiveness.
- Performance and bug fixes for World at War, Black Ops, Black Ops II, Modern Warfare 2 and Modern Warfare 3.
- Black Ops audio no longer crackles.
