<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/icon-dark.png">
    <img src="docs/assets/icon-light.png" width="100" height="100" alt="Siliconium app icon">
  </picture>
</p>

<h1 align="center">Siliconium</h1>

<p align="center">
  <b>Play 22 Call of Duty titles on Apple silicon.</b><br>
  From the original Call of Duty to Modern Warfare 4, all in one Mac app.
</p>

<p align="center">
  <a href="https://github.com/sirdankdabs/siliconium/releases/latest"><b>Download for Mac</b></a> ·
  <a href="#quick-start">Quick start</a> ·
  <a href="#macos-compatibility">macOS compatibility</a> ·
  <a href="#games-and-performance">Games &amp; FPS</a> ·
  <a href="#screenshots">Screenshots</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="https://discord.gg/4hpEXFqvNR">Discord</a>
</p>

<p align="center">
  <a href="docs/assets/library-steam.png"><img src="docs/assets/library-steam.png" width="840" alt="Siliconium showing Black Ops in Steam Library with launch options for each game mode"></a><br>
  <sub>Steam Library with sample data · Press ⌘F to search by title, abbreviation or year.</sub>
</p>

**Siliconium** is an open-source Mac app for playing Call of Duty on Apple silicon. Sign in to Steam, Battle.net or Plutonium, or select your own game folders. Siliconium sets up Wine, graphics and controls for each game. You can play without CrossOver or Terminal.

<p align="center">
  <a href="docs/assets/showcase.mp4"><b>Watch the 1-minute showcase</b></a> ·
  <a href="docs/SCREENSHOTS.md">Browse the gallery</a>
</p>

## Why Siliconium

**Stores and community clients.** Install games on internal or external drives, download individual packs and track progress. Launch a campaign, join community servers or play with local bots. Siliconium checks for app, engine and client updates.

**Metal graphics.** Classic games run through [mtld3d](https://github.com/athei/mtld3d). Direct3D 11 games use [DXMT](https://github.com/3Shain/dxmt). Supported Direct3D 12 titles use Apple’s Game Porting Toolkit 4, with MetalFX options on compatible Macs.

**Mac controls and shortcuts.** Use Game Mode, Smart HiDPI, direct mouse input and ⌘Tab in fullscreen. Launch an installed game from the Dock with Quick Play or create a standalone app shortcut. Siliconium restores your display when you quit.

**Controllers.** Connect an Xbox, DualShock 4, DualSense, DualSense Edge, Switch Pro, Joy-Con or 8BitDo controller over USB or Bluetooth. Older PC games can use button mapping or IW-Pad, with aim assist in supported titles.

**Discord Activity.** Optionally show which of the 22 titles you are playing in your native macOS Discord status, with no Windows Discord needed inside Wine (toggle under **Settings → Discord**).

<details>
<summary><b>Engine, community fixes and macOS integration</b></summary>

**Classic games.** Call of Duty and United Offensive use GLDirect with mtld3d. The engine accelerates x87 instructions on ARM through [x87sidecar](https://github.com/athei/x87sidecar), uses SIMD audio mixing for 32-bit games and caches shaders. Earlier engine tests measured 7.1× faster mixing under a 24-voice load and about four seconds saved by starting Wine early.

**Community clients.** Link a Steam installation to CoD4X, IW4X, BOIII, IW7-Mod or Horizon MW. CoD4X, COD1Plus, IW7-Mod and Horizon MW can use APFS clones on the same volume to keep changes separate from Steam’s files. Options vary by game and include Bot Warfare, Clean Ops, T7 Patch, Shield and H2-Mod.

**Shortcuts.** In a game’s menu, choose **Create App Shortcut…** for the Dock or Spotlight, or **Copy Launch Link** for Apple Shortcuts. For example, `siliconium://play/plutonium/bo2/zombies` opens Black Ops II Zombies. Use **⇧⌘3**, **⇧⌘4** or **⇧⌘5** for screenshots and recording.

</details>

## Quick start

You’ll need an **Apple silicon Mac** (M1 or newer), **macOS 15 or later**, Rosetta 2 and your own copies of the games.

1. [Download Siliconium.dmg](https://github.com/sirdankdabs/siliconium/releases/latest) and drag **Siliconium** to **Applications**.
2. Open Siliconium, choose a library in the [welcome guide](docs/assets/welcome.png) and click **Install** to set up the engine.
3. Install a game through its store or choose its folder, select a mode and press **Play**.

[Steam](docs/assets/library-steam.png) · [Battle.net](docs/assets/library-battlenet.png) · [Plutonium](docs/assets/library-plutonium.png) · [Your Own Game Files](docs/assets/library-offline.png) · [Setup guide](docs/SETUP.md)

<details>
<summary><b>Stores, external drives and offline play</b></summary>

**Steam and Battle.net.** Choose **Install Steam** or **Install Battle.net**, sign in and download the games you own. Use **External Drives…** to add a library or check available space. Keep the store open until the required packs finish downloading.

**Plutonium.** Sign in with a free [Plutonium account](https://plutonium.pw), then choose folders for World at War, Black Ops, Black Ops II or Modern Warfare 3.

**Offline.** Select **Your Own Game Files** and choose an installed Windows game folder. Some fixes require a connection during first setup. For MW2 Campaign Remastered, run H2-Mod once online and then choose **Check offline files**.

</details>

<details>
<summary><b>Which folder should I select?</b></summary>

Choose the full installation folder. Use these files to identify it.

| Game / Client | Required inside folder |
|---|---|
| World at War, Black Ops, Black Ops II | `zone/` (and `main/`) |
| Modern Warfare 3 (Plutonium IW5) | **32-bit** copy with `main/` (`iw_00.iwd`…), `zone/`, `mss32.dll` |
| Modern Warfare 2 (IW4X) | `main/`, `zone/` *(Siliconium fetches `iw4x-launcher.exe`)* |
| Call of Duty 4 (CoD4X) | `iw3mp.exe`, `main/`, `zone/` |
| Infinite Warfare (IW7-Mod) | `iw7_ship.exe`, `common.ff`, `main/` |
| Modern Warfare Remastered (Horizon MW) | `h1_mp64_ship.exe`, `main/` or `zone/` *(HMW Launcher 2.x built in)* |
| Modern Warfare 2019 (IW8-Mod) | `ModernWarfare.exe`, plus `_StartGame.bat` if required by your build. Siliconium installs missing copies of `version.dll`, `Bots.gsc`, and the in-game Bot Manager pause-menu addon when you play. Requires macOS 27+ and a full local GPTK 4 import (with CrossArchitecture). |
| Black Ops III (BOIII / Ezz) | `BlackOps3.exe`, `zone/` *(use Ezz’s launcher)* |
| Call of Duty, United Offensive, CoD 2 | `CoDSP.exe`, `CoDUOSP.exe`, `CoD2SP_s.exe` or `CoD2SP.exe` |
| CoD 4, World at War, MW2, MW3 | `iw3sp.exe`, `CoDWaW.exe`, `iw4sp.exe`, `iw5sp.exe` |
| Black Ops II, Ghosts, Advanced Warfare | `t6sp.exe`, `iw6sp64_ship.exe`, `s1_sp64_ship.exe` |
| Modern Warfare Remastered, WWII | `h1_sp64_ship.exe`, `s2_sp64_ship.exe` |
| Modern Warfare (2019) Offline | `ModernWarfare.exe` |
| MW2 Campaign Remastered | `MW2CR.exe` or `h2_sp64_bnet_ship.exe` |
| Black Ops: Cold War | `BlackOpsColdWar.exe` |
| Black Ops 6 | `sp24/sp24-cod.exe` (or the folder containing `cod.exe` and `sp24/`) |
| Modern Warfare 4 | `sp26/sp26-cod.exe` or the `sp26` folder containing `sp26-cod.exe` |

</details>

## macOS compatibility

**Warzone (IW8-Mod), Black Ops: Cold War, Black Ops 6 and Modern Warfare 4 require macOS 27 or later.** On macOS 15 and 26, Modern Warfare (2019) and Black Ops 7 can use Rosetta 2 with [Game Porting Toolkit 4](https://developer.apple.com/games/game-porting-toolkit/) (GPTK 4).

| Game | macOS 15 and 26 | macOS 27+ |
|:---|:---|:---|
| Modern Warfare (2019) | Rosetta 2 | **CrossArch** (Steam) · **Rosetta 2** or CrossArch (Offline) |
| Warzone · Verdansk 1.44 (IW8-Mod) | Unavailable | **CrossArch** only |
| Warzone · Caldera 1.64 (IW8-Mod) | Unavailable | **CrossArch** only |
| Black Ops: Cold War | Unavailable | **CrossArch** only |
| Black Ops 6 | Unavailable | **CrossArch** only |
| Black Ops 7 | Rosetta 2 | **CrossArch** or Rosetta 2 |
| Modern Warfare 4 | Unavailable | **CrossArch** only |

To enable CrossArch on macOS 27+, import the full GPTK 4 disk image once in any supported game’s settings. **Automatic** then selects the engine in **bold**.

**Why macOS 27+ is required for Warzone (IW8-Mod), Cold War, Black Ops 6 and Modern Warfare 4:** Apple’s `CrossArchitecture.framework` requires macOS 27+ (`minos 27.0`), and these titles rely on Wine 12 ARM64EC kernel support (`Randgrid.sys` / `brynhildr.sys`), Metal Direct scanout, and/or CrossArch JIT single-step and instruction-rewrite hooks that Rosetta 2 does not expose.  
**Why MW2019 and Black Ops 7 also run on macOS 15–26:** Apple’s `D3DMetal.framework` supports macOS 14+ (`minos 14.0`), so those titles can run under Rosetta 2 with Wine 11 x86_64 and Metal 3 on macOS 15–26, and use CrossArch on macOS 27+.

CrossArch is experimental for MW2019 Offline (1.67); Steam MW2019 and Warzone (IW8-Mod) use CrossArch with Metal Direct scanout by default on macOS 27+. [Engine setup](docs/SETUP.md#graphics-and-engines)

## Games and performance

**22 titles** across Steam, Battle.net, Plutonium, community clients and offline play. Tests used a MacBook Pro with M1 Pro at 1440p and 160 Hz unless marked otherwise. Results vary by mode, map and settings.

| Game | Sources and clients | M1 Pro FPS | Modes and options |
|:---|:---|---:|:---|
| **Call of Duty** (2003) | Steam · Offline | **159–160** | GLDirect, COD1Plus and IW-Pad |
| **United Offensive** (2004) | Steam · Offline | **Up to 160** | Expansion in the original game folder |
| **Call of Duty 2** (2005) | Steam · Offline | **160** | Controller mapping, up to 307 FPS uncapped |
| **Call of Duty 4** (2007) | CoD4X · Steam · Offline | **144–160** | IW3SP-MOD and Bot Warfare |
| **World at War** (2008) | Plutonium T4 · Steam · Offline | **143–160** | T4Me on Steam, IW-Pad offline |
| **Modern Warfare 2** (2009) | IW4X · Steam · Offline | **155–160** | MW2 Enhanced, IW-Pad and Bot Warfare |
| **Black Ops** (2010) | Plutonium T5 · Steam | **145–160** | Steam Multiplayer caps at about 91 FPS |
| **Modern Warfare 3** (2011) | Plutonium IW5 · Steam · Offline | **148–160** | IW-Pad. Plutonium needs 32-bit files |
| **Black Ops II** (2012) | Plutonium T6 · Steam · Offline | **158–160** | T6SP-Mod and Zombies Declassified |
| **Ghosts** (2013) | Steam · Offline | **150–154** | Campaign only |
| **Advanced Warfare** (2014) | Steam · Offline | **108** avg | Campaign only |
| **Black Ops III** (2015) | BOIII / Ezz · Steam | **71–81** | 80% scale. Clean Ops, T7 Patch and Mod Tools |
| **Infinite Warfare** (2016) | IW7-Mod · Steam | **55–70** | Zombies, CB Launcher and custom maps |
| **Modern Warfare Remastered** (2016) | Horizon MW · Steam · Offline | **150–160** | Campaign, Multiplayer and HMW Launcher 2.x |
| **WWII** (2017) | Steam · Offline | **70–78** | Campaign, Multiplayer and Nazi Zombies |
| **Black Ops 4** (2018) | Battle.net · Shield | **≈62** | 1080p scale. Offline Zombies, Multiplayer and Blackout |
| **Modern Warfare** (2019) | Steam · Offline · IW8-Mod | **68.6**&nbsp;/&nbsp;**72.0** | 1080p campaign / local bots. Warzone below |
| **MW2 Campaign Remastered** (2020) | Battle.net · H2-Mod · Offline | **≈100** | Campaign and offline file check |
| **Black Ops: Cold War** (2020) | Offline · T9 Mod | **79–84** | 1080p with CrossArch, MetalFX and T9 Mod Manager |
| **Black Ops 6** (2024) | Offline | **50** | 1080p campaign with CrossArch and MetalFX |
| **Black Ops 7** (2025) | Kronos in Steam Library | **36.0** | 1080p Zombies sample. Select packs and languages |
| **Modern Warfare 4** (2026) | Offline | **34.5–37.3** | 1080p campaign with CrossArch and MetalFX |

**Warzone on IW8-Mod** (macOS 27+ CrossArch) averaged **87.6 FPS** in [Verdansk](docs/assets/warzone-verdansk.jpg) at 1080p with Metal Direct scanout; an earlier Caldera 1.64 test averaged **58.8 FPS** in [Caldera](docs/assets/warzone-caldera.jpg). Each build has its own CrossArch prefix, settings and shader cache.

<details>
<summary><b>Test conditions, game modes and known limits</b></summary>

**Classic games.** The original games through Modern Warfare 3 use mtld3d. Direct3D 11 titles starting with Black Ops II use DXMT. For Infinite Warfare, place custom maps in `usermaps/`.

**Black Ops III.** T7 Patch is experimental on Wine. To use BO3 Mac Client and BO3MacFix, enable **View → Show Black Ops III for Mac (Steam)**.

**Modern Warfare Remastered.** The player reported 150–160 FPS. Resolution and graphics settings were not recorded.

**Modern Warfare (2019) and Warzone.** Each average covers about two minutes at 1080p on a 16 GB M1 Pro. MW2019 Offline ran Fog of War and Hackney Yard with three bots on Rosetta 2; CrossArch ran Verdansk 1.44 at Karst Bridge (the earlier Caldera 1.64 sample at Industrial Docks predates IW8-Mod moving exclusively to macOS 27+ CrossArch). Stutters can occur. Caldera can lose the 3D scene while the HUD stays visible. Warzone gameplay on 1.67 is unverified.

**Black Ops: Cold War.** The Die Maschine figures come from 1080p Zombies play on a 16 GB M1 Pro with CrossArch, Metal 4 and MetalFX Temporal (Quality), standalone or alongside T9 Mod Manager. Menus pace at 60 FPS and inactive windows drop to 15 FPS via Siliconium’s Reflex sleep hook.

**Black Ops 6.** The Most Wanted figures come from 1080p campaign play on a 16 GB M1 Pro with CrossArch, Metal 4 and MetalFX Temporal. The offline campaign requires CrossArch. Menus pace at 60 FPS and unfocused windows drop to 5 FPS via Siliconium’s Reflex sleep hook.

**Black Ops 7.** The Astra Malorum sample used a warm shader cache with frame generation off. Kronos supports individual packs and languages. The [graphics settings](docs/assets/settings-bo7.png) include MetalFX Temporal and Bridgeplay 2x frame generation. Automatic uses Wine 12 ARM64 and Metal 4 on compatible Macs, with Rosetta 2 as a fallback. Warzone in Black Ops 7 can still crash.

**Modern Warfare 4.** The MAYHEM figures come from a short warm-cache run. The offline campaign requires CrossArch. [Runtime options](docs/assets/settings-mw4.png) include MetalFX Temporal, reflection updates and optional keyboard labels for dialogue choices.

</details>

[Compatibility by mode](COMPATIBILITY.md) · [Test details](docs/SETUP.md#performance-notes) · [Known issues](KNOWN_ISSUES.md)

## Screenshots

Select a screenshot for the full-size view. These images include frames from Siliconium gameplay recordings.

<p align="center">
  <a href="docs/assets/cod1-brecourt-mtld3d.jpg"><img src="docs/assets/cod1-brecourt-mtld3d.jpg" width="32%" alt="Call of Duty"></a>
  <a href="docs/assets/cod2-demolition-mtld3d.jpg"><img src="docs/assets/cod2-demolition-mtld3d.jpg" width="32%" alt="Call of Duty 2"></a>
  <a href="docs/assets/cod4-training.jpg"><img src="docs/assets/cod4-training.jpg" width="32%" alt="Call of Duty 4"></a><br>
  <sub>Call of Duty · Call of Duty 2 · Call of Duty 4</sub>
</p>

<p align="center">
  <a href="docs/assets/waw-der-riese.jpg"><img src="docs/assets/waw-der-riese.jpg" width="32%" alt="World at War"></a>
  <a href="docs/assets/mw2-scrapyard.jpg"><img src="docs/assets/mw2-scrapyard.jpg" width="32%" alt="Modern Warfare 2"></a>
  <a href="docs/assets/bo1-multiplayer.jpg"><img src="docs/assets/bo1-multiplayer.jpg" width="32%" alt="Black Ops"></a><br>
  <sub>World at War · Modern Warfare 2 · Black Ops</sub>
</p>

<p align="center">
  <a href="docs/assets/mw3-manhattan.jpg"><img src="docs/assets/mw3-manhattan.jpg" width="32%" alt="Modern Warfare 3"></a>
  <a href="docs/assets/bo2-origins.jpg"><img src="docs/assets/bo2-origins.jpg" width="32%" alt="Black Ops II"></a>
  <a href="docs/assets/aw-campaign.jpg"><img src="docs/assets/aw-campaign.jpg" width="32%" alt="Advanced Warfare"></a><br>
  <sub>Modern Warfare 3 · Black Ops II · Advanced Warfare</sub>
</p>

<p align="center">
  <a href="docs/assets/bo3-zombies-snow.jpg"><img src="docs/assets/bo3-zombies-snow.jpg" width="32%" alt="Black Ops III"></a>
  <a href="docs/assets/iw-campaign.jpg"><img src="docs/assets/iw-campaign.jpg" width="32%" alt="Infinite Warfare"></a>
  <a href="docs/assets/mwr-horizon.jpg"><img src="docs/assets/mwr-horizon.jpg" width="32%" alt="Modern Warfare Remastered"></a><br>
  <sub>Black Ops III · Infinite Warfare · Modern Warfare Remastered</sub>
</p>

<p align="center">
  <a href="docs/assets/wwii-east-cliffside.jpg"><img src="docs/assets/wwii-east-cliffside.jpg" width="32%" alt="WWII"></a>
  <a href="docs/assets/mw19-campaign.jpg"><img src="docs/assets/mw19-campaign.jpg" width="32%" alt="Modern Warfare (2019) campaign in Fog of War"></a>
  <a href="docs/assets/mw19-mp-bots.jpg"><img src="docs/assets/mw19-mp-bots.jpg" width="32%" alt="Modern Warfare (2019) with bots in Hackney Yard"></a><br>
  <sub>WWII · Modern Warfare (2019) campaign · Modern Warfare (2019) multiplayer</sub>
</p>

<p align="center">
  <a href="docs/assets/mw2cr-the-pit.jpg"><img src="docs/assets/mw2cr-the-pit.jpg" width="32%" alt="MW2 Campaign Remastered"></a>
  <a href="docs/assets/bo6-gameplay-metal4.jpg"><img src="docs/assets/bo6-gameplay-metal4.jpg" width="32%" alt="Black Ops 6"></a>
  <a href="docs/assets/bo7-zombies-astra-metal4.jpg"><img src="docs/assets/bo7-zombies-astra-metal4.jpg" width="32%" alt="Black Ops 7"></a><br>
  <sub>MW2 Campaign Remastered · Black Ops 6 · Black Ops 7</sub>
</p>

<p align="center">
  <a href="docs/assets/mw4-gameplay-metal4.jpg"><img src="docs/assets/mw4-gameplay-metal4.jpg" width="32%" alt="Modern Warfare 4"></a>
  <a href="docs/assets/warzone-verdansk.jpg"><img src="docs/assets/warzone-verdansk.jpg" width="32%" alt="Warzone in Verdansk"></a>
  <a href="docs/assets/warzone-caldera.jpg"><img src="docs/assets/warzone-caldera.jpg" width="32%" alt="Warzone in Caldera"></a><br>
  <sub>Modern Warfare 4 · Warzone in Verdansk · Warzone in Caldera</sub>
</p>

[Full gallery](docs/SCREENSHOTS.md) · [Library and settings previews](docs/SCREENSHOTS.md#libraries) · [Gameplay video](docs/assets/showcase.mp4)

## FAQ

<details>
<summary><b>How do I connect a controller?</b></summary>

Connect it before launching the game. For Bluetooth, allow Siliconium under **System Settings → Privacy & Security → Input Monitoring** and relaunch. Choose **Controller** in newer titles or check the game’s mapping and IW-Pad settings. Reopen the guide from **Help → Welcome to Siliconium…**.

</details>

<details>
<summary><b>Why does a new map stutter?</b></summary>

Shaders compile on first use. In Plutonium for Black Ops II, choose **Settings → Shaders → Prepare a map**. World at War, Black Ops and IW4X also offer **Prepare all maps**.

</details>

<details>
<summary><b>How do I stream to Discord or OBS?</b></summary>

Share your screen or turn off **Settings → Hide fullscreen game on Cmd+Tab** to keep the game visible when you switch apps.

</details>

<details>
<summary><b>Where do I find my CoD4X key?</b></summary>

Right-click Call of Duty 4 in Steam and choose **Manage → CD Keys**. Enter your key when CoD4X asks for it.

</details>

<details>
<summary><b>Which settings should I use for Warzone, MW2019, Cold War, Black Ops 6, Black Ops 7 or MW4?</b></summary>

Start with Automatic. See the [engine guide](docs/SETUP.md#graphics-and-engines) for Black Ops 7 and MW4, or the [MW2019 and Warzone guide](docs/SETUP.md#modern-warfare-and-warzone) for version requirements, engines and private matches.

</details>

<details>
<summary><b>Where are settings, saves and logs stored?</b></summary>

The engine, Wine environments, shader caches and logs are under `~/Library/Application Support/Siliconium`. Choose **Siliconium → Show Logs** to open the log folder. Use **Restore Defaults** for game settings. Resetting an entire runtime can move profiles and saves to the Trash.

</details>

[More setup help](docs/SETUP.md#faq) · [Known issues](KNOWN_ISSUES.md) · [Discord](https://discord.gg/4hpEXFqvNR)

## Building from source

Install Xcode Command Line Tools with the macOS 14 SDK or newer. From the repository root, run

```bash
./build-app.sh
```

The build creates `dist/Siliconium.app`. Xcode 26 or later builds the [layered icon](app/AppIcon.icon) for Light, Dark, Clear and Tinted appearances. Command Line Tools alone use the [default icon](docs/assets/icon.png).

[Architecture](ARCHITECTURE.md) · [Engine](engine/) · [Patches](kit/patches/) · [Optimizations](docs/OPTIMIZATION-NOTES.md) · [Testing](TESTING.md)

<details>
<summary><b>Credits and third-party components</b></summary>

**Clients and tools**

**Plutonium**, **IW4X** (GPL-3.0), **CoD4X** ([cod4x.ovh](https://cod4x.ovh)), **Ezz / BOIII** ([boiii-free](https://github.com/Ezz-lol/boiii-free), built on momo5502's BOIII), **CBServers** ([IW7-Mod](https://github.com/CBServers/iw7-mod) & **CB Launcher**, fork of AuroraMod's IW7-Mod, GPL-3.0), **Horizon MW** ([horizonmw.org](https://horizonmw.org)), **H2-Mod** ([alicealys/h2-mod](https://github.com/alicealys/h2-mod), GPL-3.0), **IW8-Mod** (Nebula), **Kronos** (Kronos Launcher for Black Ops 7), **SteamRE** ([DepotDownloader](https://github.com/SteamRE/DepotDownloader)).

**Optional fixes**

**wsx** ([COD1Plus](https://github.com/cod1plus/client)), **JerryALT** ([IW3SP-MOD](https://gitea.com/JerryALT/iw3sp_mod)), **JBShady** ([T4M Enhanced](https://github.com/JBShady/T4M-Enhanced)), **GalvarinoDev** ([IW-Pad](https://github.com/GalvarinoDev/IW-Pad)), **stxlvn** ([MW2 Enhanced](https://github.com/stxlvn/mw2_enhanced)), **Rattpak** ([T6SP-Mod](https://github.com/Rattpak/T6SP-Mod-Release)), **nxghtwolf** ([Clean Ops](https://cleanops.dev)), **Scroptss** and **shiversoftdev** ([T7 Patch](https://github.com/Scroptss/T7Patch)), **project-bo4** ([Shield](https://github.com/project-bo4/shield-development), build R2 by **Scroptss**), **Logo-2K** ([Zombies Declassified](https://github.com/Logo-2K/zombies-declassified)), **ineedbots** ([IW3 Bot Warfare](https://github.com/ineedbots/iw3_bot_warfare), [IW4 Bot Warfare](https://github.com/ineedbots/iw4_bot_warfare)).

**Graphics, Wine and emulation**

**Apple** (Game Porting Toolkit 4 / D3DMetal 4, user-imported, never shipped), **Turing Software LLC** (Bridgeplay 2x Frame Generation / Metal 4 overlay shim, MIT), **athei** ([mtld3d](https://github.com/athei/mtld3d), [x87sidecar](https://github.com/athei/x87sidecar)), **Lifeisawful** ([rosettax87](https://github.com/Lifeisawful/rosettax87)), **3Shain** ([DXMT](https://github.com/3Shain/dxmt)), **MetalSharp** ([MetalSharp-Wine](https://github.com/MetalSharp/MetalSharp-Wine), FEX, Mullion & voile), **DXVK** (Philip Rebohle & contributors), **Sporif** (dxvk-async), **Khronos** (MoltenVK), **The Wine Project**, **CodeWeavers** (open-source CrossOver Wine), **WineHQ** (Mono, Gecko), **Sikarugir** (Gcenx & contributors), **GStreamer**, **SciTech Software / MrRendroc / Brian Paul** (GLDirect 5 / Mesa 6.0, MIT).

**BO3 Mac and testing**

**Emma / InvoxiPlayGames** and **Anthony / serious** (BO3MacFix), **T7Patch** authors, **kopyl**, **cothromachd**, and **Andytizer**.

</details>

## License

Siliconium is an independent project. You must own the games you play. The app includes no games, Steam client or Steam API replacements. All trademarks belong to their respective owners.

The app and scripts use the [MIT license](LICENSE). Patches follow their upstream licenses, including LGPL-2.1+ for Wine and zlib for mtld3d and DXVK.
