# Setting up Siliconium

[Overview](../README.md) · [Libraries](#libraries) · [Game folders](#game-folders) · [Modern Warfare and Warzone](#modern-warfare-and-warzone) · [FAQ](#faq) · [Building from source](#building-from-source)

## First launch

Use an Apple silicon Mac with macOS 15 or later, Rosetta 2 and your own game files or store licenses. [Download the DMG](https://github.com/sirdankdabs/siliconium/releases/latest), drag Siliconium into Applications and open it. Install the engine when prompted. Siliconium manages Wine for you. CrossOver is optional.

<p align="center">
  <a href="assets/welcome.png"><img src="assets/welcome.png" width="440" alt="Choose a library, configure permissions or skip the welcome guide"></a>
</p>

The welcome guide appears on first launch. **Permissions** lets you set up the microphone for voice chat and Input Monitoring for Bluetooth controllers and direct mouse input. You can skip both and return through **Help → Welcome to Siliconium…**.

## Libraries

**Steam Library and Battle.net.** Install the store, sign in and download a game. Keep the store open until all required packs finish downloading. Choose **External Drives…** to check disk space and locate a library on another drive. In Battle.net, choose the drive letter in **Install Location** or use **Locate the game**.

**Plutonium.** Install the launcher, sign in with a free [Plutonium account](https://plutonium.pw) and choose your game folders. One sign-in covers World at War, Black Ops, Black Ops II and Modern Warfare 3.

**Your Own Game Files.** Choose the installed Windows game folder for offline play. Some community clients and fixes need a connection for the first setup. Use **⌘F** here or in Steam Library and type a title, abbreviation or release year. **Esc** clears the search.

**Game Clients.** CoD4X, IW4X, BOIII, IW7-Mod and Horizon MW can detect supported Steam installations. For the optional Mac version of Black Ops III, choose **View → Show Black Ops III for Mac (Steam)**. T7 Patch for the Windows version is experimental on Wine.

## Game folders

Choose the complete game folder. These files help identify the right one.

| Game / Client | Required inside folder |
|---|---|
| World at War, Black Ops, Black Ops II | `zone/` (and `main/`) |
| Modern Warfare 3 (Plutonium IW5) | **32-bit** copy with `main/` (`iw_00.iwd`…), `zone/`, `mss32.dll` |
| Modern Warfare 2 (IW4X) | `main/`, `zone/` *(Siliconium fetches `iw4x-launcher.exe`)* |
| Call of Duty 4 (CoD4X) | `iw3mp.exe`, `main/`, `zone/` |
| Infinite Warfare (IW7-Mod) | `iw7_ship.exe`, `common.ff`, `main/` |
| Modern Warfare Remastered (Horizon MW) | `h1_mp64_ship.exe`, `main/` or `zone/` *(HMW Launcher 2.x built in)* |
| Modern Warfare 2019 (IW8-Mod) | `ModernWarfare.exe`, plus `_StartGame.bat` if required by your build. Place your own user-supplied `version.dll` from the Nebula Discord server next to `ModernWarfare.exe` (or in `~/Library/Application Support/Siliconium/iw8mod/version.dll`); Siliconium installs `Bots.gsc` and the in-game Bot Manager pause-menu addon when you play. Requires macOS 27+ and a full local GPTK 4 import (with CrossArchitecture). |
| Black Ops III (BOIII / Ezz) | `BlackOps3.exe`, `zone/` *(use Ezz’s launcher)* |
| Call of Duty, United Offensive, CoD 2 | `CoDSP.exe`, `CoDUOSP.exe`, `CoD2SP_s.exe` or `CoD2SP.exe` |
| CoD 4, World at War, MW2, MW3 | `iw3sp.exe`, `CoDWaW.exe`, `iw4sp.exe`, `iw5sp.exe` |
| Black Ops II, Ghosts, Advanced Warfare | `t6sp.exe`, `iw6sp64_ship.exe`, `s1_sp64_ship.exe` |
| Modern Warfare Remastered, WWII | `h1_sp64_ship.exe`, `s2_sp64_ship.exe` |
| Modern Warfare (2019) Offline | `ModernWarfare.exe` |
| MW2 Campaign Remastered | `MW2CR.exe` or `h2_sp64_bnet_ship.exe` |
| Modern Warfare 4 | `sp26/sp26-cod.exe` or the `sp26` folder containing `sp26-cod.exe` |

On the same APFS volume, CoD4X, COD1Plus, IW7-Mod and Horizon MW can use clones to keep changes separate from the Steam installation. For IW7-Mod custom maps, use `usermaps/`.

## Graphics and engines

Siliconium chooses rendering settings for your Mac. Classic Direct3D 9 titles use [mtld3d](https://github.com/athei/mtld3d), with GLDirect for Call of Duty and United Offensive. Direct3D 11 titles use [DXMT](https://github.com/3Shain/dxmt). Smart HiDPI adjusts the display mode for each game and restores your desktop when you quit.

For newer games, download [Game Porting Toolkit 4 from Apple](https://developer.apple.com/games/game-porting-toolkit/). Open the game's settings and choose **Import .dmg…**. The toolkit is shared between games and comes separately from Siliconium. Import the complete disk image on macOS 27 or later to enable **CrossArch**, which runs Wine 12 ARM64 with Apple CrossArchitecture.

**Black Ops 7.** In Steam Library, use the Kronos downloader to select game modes, languages and an installation folder, and place your user-supplied `KronosLauncher.exe` in the game folder (or `~/Library/Application Support/Siliconium/kronos/KronosLauncher.exe`). Black Ops 7 runs exclusively on macOS 27+ with Wine 12 ARM64 CrossArch, MetalFX Temporal and native Metal 4 DLSS Frame Generation. [Black Ops 7 settings](assets/settings-bo7.png)

**Modern Warfare 4.** Select the campaign folder in Your Own Game Files. Allow a minute or two for the first launch. The game uses CrossArch, MetalFX Temporal, optional Metal 4 frame generation, and optional **High-Res Textures** streaming, local caching, or local mirror packs. [MW4 settings](assets/settings-mw4.png)

**MW4 dialogue keys.** If all three buttons in Dunn’s MAYHEM dialogue look like coloured static, open **Modern Warfare 4 Runtime** and enable **Show keyboard labels over corrupted dialogue icons**. Allow Screen Recording for Siliconium if prompted, then relaunch MW4. This optional overlay shows the default keys **3**, **4** and **5** in fullscreen on a 16:9 main display. Leave it off with a controller or remapped keys. While MW4 is active, the helper checks a narrow strip of the game window four times a second. It saves no images and captures no audio.

**MW4 reflections.** Under **Reflection updates**, choose **Two stages** to spread reflection probe updates over time. In the same stationary supermarket view on an M1 Pro, a pair of 40-second samples averaged 34.97 FPS with one stage and 37.04 FPS with two. The resolution and texture settings were unchanged. Reflections may respond more slowly to lighting changes. Select **One stage (original)** and launch once to restore the original value. **Keep current game setting** leaves the existing value in place.

[Dialogue overlay example](assets/mw4-dialogue.png)

## Modern Warfare and Warzone

**Modern Warfare (2019) Steam & Offline 1.67.** Modern Warfare (2019) runs exclusively on **macOS 27+ Wine 12 ARM64 CrossArch** with Apple GPTK 4 (Metal 3 default and Metal Direct scanout). In Local Games, create a match before opening Weapons. Steam Library launches require confirming the mandatory ban-risk warning (`Yes` → **Accept**). Siliconium logs session status under `logs/mw19/`. [Engine and graphics settings](assets/settings-mw19.png)

On the 16 GB M1 Pro, **Frame buffering → 2 buffers** reduced long frames during camera turns in Hackney Yard. In one comparison, 6 frames took over 100 ms with two buffers compared with 22 with three. Campaign testing showed no similar benefit. Leave frame buffering on **Automatic** for campaign. Changes apply on the next launch.

**Warzone with IW8-Mod.** Open **MW2019 Warzone** in the sidebar and select your Warzone folder containing `ModernWarfare.exe`. Siliconium remembers this folder for Play and shortcuts. Use a separate folder for MW2019 Offline. For Verdansk 1.44, you can also select the parent folder if it contains exactly one installation. Siliconium reads the active version in `.build.info` and keeps the Verdansk and Caldera profiles and shader caches separate.

**IW8-Mod client.** Siliconium never bundles `version.dll`. Download `version.dll` from the Nebula Discord server (see the Siliconium Discord for more information) and place it next to `ModernWarfare.exe` (or in `~/Library/Application Support/Siliconium/iw8mod/version.dll`, or import it directly from Siliconium’s Missing Client prompt). If an empty file, folder, invalid binary, or symbolic link occupies that name, replace it and click **Check again**.

**Engine and graphics for Warzone (IW8-Mod).** IW8-Mod requires **macOS 27 or later** and a full **Apple GPTK 4** import (with CrossArchitecture), running exclusively on **Wine 12 ARM64 CrossArch** with **Metal Direct scanout** enabled by default (microphone capture is suppressed by default to avoid macOS's orange mic indicator; enable **Allow microphone input** in IW8-Mod Settings if you need voice chat). Verdansk `1.44.0.10435696` and `v1.38` default to Metal 3 with GPTK 4.0b4+ Tier-B compatibility hooks, Reflex Sleep pacing, MetalFX Temporal, hardened Bink 2 cutscene decoding, fullscreen resolution and frame-buffering controls, and the built-in **IW8-Mod Graphics Config** editor (`config.cfg` with automatic backups).

**Caldera.** Caldera 1.64 uses CrossArch + GPTK 4 on macOS 27+ (Metal 4 default). The 3D scene can still disappear while the HUD stays visible. Siliconium detects IW8-Mod 1.67, but Warzone gameplay on that build is unverified. MW2019 Offline 1.67 is a separate configuration.

**Starting a private match in Verdansk.** Leave the title screen open until shaders finish installing. Choose **Warzone → Private Match & Practice → Warzone Private Match → Battle Royale → BR Solos → Start Match**. If the game replaces the preset, quit and reopen it once.

**In-Game Bot Manager in IW8-Mod.** Siliconium installs `Bots.gsc` in `.iw8-mod/custom_scripts/` and the pause-menu LUI addon `LUIRoot.lua` in `.iw8-mod/assets/lua_addon/ui/` inside the selected Warzone folder. Each launch restores missing or empty files, automatically upgrades unmodified stock `Bots.gsc` copies, and keeps any custom edits. Resetting IW8-Mod leaves your scripts in place.

During a match, press **Esc** (or **Options / Start** on a controller) to open the pause menu and choose **Bot Manager** (or press **RB / R1** or **F6** on the pause screen). From the menu you can add or remove bots, choose difficulty (`Recruit`, `Regular`, `Hardened`, `Veteran`, `Mixed`), choose target team, update the difficulty of active bots without kicking them, apply one-click presets, enable auto-spawn on match start, and toggle AI behavior modifiers (Freeze AI, Pacifist / No Firing, Stationary, No Grenades, No Killstreaks, No Target, Invulnerable Bots, Skip Killcams).

If you prefer console commands, the classic commands still work in the IW8-Mod console:

| Command | Effect |
|---|---|
| `botdifficulty 3` | Set difficulty for new bots: `0` Recruit (default), `1` Regular, `2` Hardened, `3` Veteran, or `4` Mixed. |
| `addbot 20` | Add 20 bots at the selected difficulty. |
| `removebot 20` | Remove up to 20 bots. |
| `removeallbots 1` | Remove all bots from the match. |

**Keeping your Modern Warfare settings.** With performance tuning enabled, Siliconium answers **No** to the English “Set Optimal Settings?” hardware-change prompt for up to two minutes after starting MW2019 Offline or IW8-Mod with GPTK 4. For Verdansk v1.44, Siliconium watches for the prompt for up to 15 minutes to cover the longer startup. If the prompt stays open, choose **No** to keep your preset. Choosing **Yes** lets the game replace graphics settings and leaves controls unchanged.

## Performance notes

See [games and performance](../README.md#games-and-performance) for the full library. The following four tests used a 16 GB M1 Pro with 1080p output and about two minutes of gameplay per scene. Internal resolution varies by preset.

| Scene | Runtime | Earlier FPS | Average FPS |
|:---|:---|---:|---:|
| Verdansk 1.44, Karst Bridge | CrossArch | 30 | **87.6** |
| Caldera 1.64, Industrial Docks | Rosetta 2 *(earlier test)* | - | **58.8** |
| MW2019, Hackney Yard with three bots | Rosetta 2 | 23.3 | **72.0** |
| MW2019, Fog of War | Rosetta 2 | 19.4 | **68.6** |

The earlier Verdansk figure is the player’s estimate. Caldera had no earlier test. The MW2019 samples before optimization lasted 8–16 seconds. Earlier and current results cover different routes and are approximate comparisons.

**Verdansk 1.44 on M1 Pro.** With automatic tuning, CrossArch uses three presentation buffers on Macs with 16 GB or more memory (two on 8–12 GB Macs) and adapts to the display refresh rate, memory and performance core count. On the 16 GB test model with eight performance cores the profile used six workers, High textures and 85% render scale at 1080p. It keeps both shadow caches enabled and respects the player's Reflex setting. Frame times still vary during drops and when entering new areas.

**Caldera 1.64.** The first two-minute ground test averaged 58.8 FPS at Industrial Docks with Normal textures and 85% render scale.

**MW2019 1.67.** Two-minute Rosetta 2 runs averaged 68.6 FPS in Fog of War and 72.0 FPS in Hackney Yard with three local bots. The longest frames took 340 and 364 ms respectively. Occasional stutters remain.

**Black Ops 7 and MW4.** Short CrossArch tests in Astra Malorum went from 29.5 to 36.0 FPS with optimizations and a warm cache, with frame generation off. A warm-cache test in MW4’s MAYHEM campaign recorded 34.5–37.3 FPS. These figures cover individual scenes.

<details>
<summary><b>Earlier M1 Pro measurements for the rest of the library</b></summary>

Tests used a 2560 × 1440 display at 160 Hz unless otherwise noted. Performance depends on the map, settings and game mode.

| Game | Performance |
|:---|:---|
| **Call of Duty** (2003) | **159–160 FPS** (`GLDirect → mtld3d`) |
| **United Offensive** (2004) | **Up to 160 FPS** (`GLDirect → mtld3d`) |
| **Call of Duty 2** (2005) | **160 FPS** (`mtld3d`, up to 307 uncapped) |
| **Call of Duty 4** (2007) | **144–160 FPS** (`mtld3d`) |
| **World at War** (2008) | **143–160 FPS** (`mtld3d`) |
| **Modern Warfare 2** (2009) | **155–160 FPS** (`mtld3d`) |
| **Black Ops** (2010) | **145–160 FPS** (`mtld3d`) · Steam MP capped at about 91 FPS |
| **Modern Warfare 3** (2011) | **148–160 FPS** (`mtld3d`) |
| **Black Ops II** (2012) | **158–160 FPS** (`DXMT`) |
| **Ghosts** (2013) | **150–154 FPS** (`DXMT`) |
| **Advanced Warfare** (2014) | **108 FPS** avg (`DXMT`) |
| **Black Ops III** (2015) | **71–81 FPS** (80% scale) |
| **Infinite Warfare** (2016) | **55–70 FPS** (`DXMT`) |
| **Modern Warfare Remastered** (2016) | **150–160 FPS** (player report, resolution unspecified) |
| **WWII** (2017) | **70–78 FPS** (`DXMT`) |
| **Black Ops 4** (2018) | **~62 FPS** (1080p scale) |
| **Modern Warfare 2 Remastered** (2020) | **~100 FPS** (`DXMT`) |

</details>

## FAQ

**How do I prepare MW2 Campaign Remastered for offline play?** Finish downloading the campaign and language pack. Start H2-Mod once while connected, then select **Check offline files** from Battle.net or Your Own Game Files.

**Why isn't my controller detected?** Connect the controller before launch. For Bluetooth, allow Siliconium under **System Settings → Privacy & Security → Input Monitoring** and relaunch. In newer games, select **Controller** as the input device. In older titles, check the game's mapping or IW-Pad options. For **Nintendo Switch 2** controllers (Pro Controller 2, Joy-Con 2, NSO GameCube), run [Finally the Controller Works (`switch2mac`)](https://github.com/Peterksharma/switch2mac) first so macOS sees the controller as a virtual gamepad; Siliconium maps it automatically across every game. For other custom controllers, add SDL mappings to `~/Library/Application Support/Siliconium/gamecontrollerdb.txt` (see [controller compatibility](../COMPATIBILITY.md#controllers)).

**Why does a new map stutter?** The first visit compiles shaders. For Black Ops II in Plutonium, use **Settings → Shaders → Prepare a map**. World at War, Black Ops and IW4X also offer **Prepare all maps**.

**How do I stream a game?** Share the screen or turn off **Settings → Hide fullscreen game on Cmd+Tab** to keep the window visible to Discord and OBS.

**Where is my CoD4X key?** Right-click Call of Duty 4 in Steam and choose **Manage → CD Keys**.

**How do I change or reset settings?** Use **Restore Defaults** and **Save** to reset a game's preferences. Resetting an entire runtime can move profiles and saves to the Trash. Read the confirmation before proceeding.

**Where are logs and settings?** Choose **Siliconium → Show Logs**. Siliconium stores the engine, Wine environments, shader caches and logs under `~/Library/Application Support/Siliconium`.

**How do I update?** When a release is available, click **Update** to read the notes. Select **Install & Relaunch** when ready.

## Building from source

Install Xcode Command Line Tools with the macOS 14 SDK or newer. Run `./build-app.sh` at the repository root to build `dist/Siliconium.app`. Xcode 26 or later compiles the layered [app icon](../app/AppIcon.icon). Command Line Tools alone use the [default icon](assets/icon.png).

[Engine builds](../engine/) · [Patches](../kit/patches/) · [Architecture](../ARCHITECTURE.md) · [Optimization notes](OPTIMIZATION-NOTES.md) · [Testing](../TESTING.md)

## Credits

**Clients and tools**

**Plutonium**, **IW4X** (GPL-3.0), **CoD4X** ([cod4x.ovh](https://cod4x.ovh)), **Ezz / BOIII** ([boiii-free](https://github.com/Ezz-lol/boiii-free), built on momo5502's BOIII), **CBServers** ([IW7-Mod](https://github.com/CBServers/iw7-mod) & **CB Launcher**, fork of AuroraMod's IW7-Mod, GPL-3.0), **Horizon MW** ([horizonmw.org](https://horizonmw.org)), **H2-Mod** ([alicealys/h2-mod](https://github.com/alicealys/h2-mod), GPL-3.0), **IW8-Mod** (Nebula), **Kronos** (Kronos Launcher for Black Ops 7), **SteamRE** ([DepotDownloader](https://github.com/SteamRE/DepotDownloader)).

**Optional fixes**

**wsx** ([COD1Plus](https://github.com/cod1plus/client)), **JerryALT** ([IW3SP-MOD](https://gitea.com/JerryALT/iw3sp_mod)), **JBShady** ([T4M Enhanced](https://github.com/JBShady/T4M-Enhanced)), **GalvarinoDev** ([IW-Pad](https://github.com/GalvarinoDev/IW-Pad)), **stxlvn** ([MW2 Enhanced](https://github.com/stxlvn/mw2_enhanced)), **Rattpak** ([T6SP-Mod](https://github.com/Rattpak/T6SP-Mod-Release)), **nxghtwolf** ([Clean Ops](https://cleanops.dev)), **Scroptss** and **shiversoftdev** ([T7 Patch](https://github.com/Scroptss/T7Patch)), **project-bo4** ([Shield](https://github.com/project-bo4/shield-development), build R2 by **Scroptss**), **Logo-2K** ([Zombies Declassified](https://github.com/Logo-2K/zombies-declassified)), **ineedbots** ([IW3 Bot Warfare](https://github.com/ineedbots/iw3_bot_warfare), [IW4 Bot Warfare](https://github.com/ineedbots/iw4_bot_warfare)).

**Graphics, Wine and emulation**

**Apple** (Game Porting Toolkit 4 / D3DMetal 4, user-imported, never shipped), **Turing Software LLC** (Bridgeplay 2x Frame Generation / Metal 4 overlay shim, MIT), **athei** ([mtld3d](https://github.com/athei/mtld3d), [x87sidecar](https://github.com/athei/x87sidecar)), **Lifeisawful** ([rosettax87](https://github.com/Lifeisawful/rosettax87)), **3Shain** ([DXMT](https://github.com/3Shain/dxmt)), **MetalSharp** ([MetalSharp-Wine](https://github.com/MetalSharp/MetalSharp-Wine), FEX, Mullion & voile), **DXVK** (Philip Rebohle & contributors), **Sporif** (dxvk-async), **Khronos** (MoltenVK), **The Wine Project**, **CodeWeavers** (open-source CrossOver Wine), **WineHQ** (Mono, Gecko), **Sikarugir** (Gcenx & contributors), **GStreamer**, **SciTech Software / MrRendroc / Brian Paul** (GLDirect 5 / Mesa 6.0, MIT).

**BO3 Mac and testing**

**Emma / InvoxiPlayGames** and **Anthony / serious** (BO3MacFix), **T7Patch** authors, **kopyl**, **cothromachd**, and **Andytizer**.

## License

Siliconium is independent of the publishers, studios, stores and community clients listed here. All trademarks belong to their respective owners. The application and scripts use the [MIT license](../LICENSE). Patches follow their upstream licenses, including LGPL-2.1+ for Wine and zlib for mtld3d and DXVK.
