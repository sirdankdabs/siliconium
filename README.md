<p align="center">
  <img src="docs/assets/icon.png" width="120" alt="Siliconium">
</p>

<h1 align="center">Siliconium</h1>

<p align="center">
  <b>19 Call of Duty games on Apple silicon: native Metal performance, one app, zero Terminal.</b><br>
  Steam Library · Battle.net · Plutonium · IW4X · CoD4X · BOIII (Ezz) · IW7-Mod · Horizon MW · IW8-Mod · Project-BO4 · Black Ops 7 · Offline
</p>

<p align="center">
  <a href="https://github.com/sirdankdabs/siliconium/releases/latest"><b>Download</b></a> ·
  <a href="#supported-games">Games</a> ·
  <a href="#why-siliconium">Highlights</a> ·
  <a href="#quick-start">Quick Start</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="https://discord.gg/4hpEXFqvNR">Discord</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

---

**Siliconium** is a self-contained macOS app (`~132 MB`) with its own open-source engine built specifically for Call of Duty on Apple silicon. Sign in to **Steam** or **Battle.net**, or point it at your own game folders for **Plutonium**, **IW4X**, **CoD4X**, **BOIII**, **IW7-Mod**, **Horizon MW**, **IW8-Mod**, **Black Ops 7**, or **Offline**, then press **Play**. No CrossOver, no Wine setup, no config editing.

<p align="center">
  <a href="docs/assets/showcase.mp4"><img src="docs/assets/showcase-poster.jpg" width="820" alt="Siliconium showcase video"></a><br>
  <a href="docs/assets/showcase.mp4"><b>▶ Watch the 1-minute showcase</b></a> (recorded on a MacBook Pro M1 Pro)
</p>

<p align="center">
  <a href="docs/assets/plutonium-launcher.jpg"><img src="docs/assets/plutonium-launcher.jpg" width="820" alt="Siliconium: Unified Plutonium Launcher"></a>
</p>

<p align="center">
  <img src="docs/assets/bo3-zombies.jpg" width="270" alt="Black Ops III Zombies">
  <img src="docs/assets/bo3-zombies-snow.jpg" width="270" alt="Black Ops III Zombies, Der Eisendrache">
  <img src="docs/assets/bo1-multiplayer.jpg" width="270" alt="Black Ops Multiplayer">
</p>

<p align="center">
  <img src="docs/assets/cod2-demolition-mtld3d.jpg" width="270" alt="Call of Duty 2 on Metal (mtld3d, 160 FPS)">
  <img src="docs/assets/cod1-brecourt-mtld3d.jpg" width="270" alt="Call of Duty (2003) Brecourt on Metal (mtld3d, 160 FPS)">
  <img src="docs/assets/cod1-berlin-mtld3d.jpg" width="270" alt="Call of Duty (2003) Berlin on Metal (mtld3d, 160 FPS)">
</p>

## Why Siliconium

- **Direct-to-Metal graphics:** all classic 32-bit Direct3D 9 Call of Duty titles — including CoD 2 and CoD 1 / United Offensive (via patched GLDirect) — translate straight to Metal via [`mtld3d`](https://github.com/athei/mtld3d) (**150–160 FPS** at 1440p), and Direct3D 11 runs on unified low-latency [`DXMT`](https://github.com/3Shain/dxmt) with smooth 60–160 Hz frame pacing.
- **Built for Apple silicon:** native ARM x87 acceleration ([`x87sidecar`](https://github.com/athei/x87sidecar)), custom **SSE2 + SIMD 32-bit audio** (`dsound.dll`, **7.1× faster** mixing), pre-warmed Wine launches (~4 s faster), and automatic shader caching.
- **Native macOS polish:** **macOS Game Mode** on every title, **Smart HiDPI** (zero mode switch on `mtld3d` & BO2), true monitor refresh rates, direct HID mouse input, instant `Cmd+Tab`, fullscreen screenshots/recording (`Cmd+Shift+3/4/5`), per-game settings, standalone macOS **App Shortcuts** (`siliconium://` + Dock Quick Play), and live download speed + ETA.
- **Plug-and-play controllers:** Xbox, DualSense, DualShock 4, Switch Pro, Joy-Con and 8BitDo (wired or Bluetooth), with built-in gamepad mapping for older PC titles, console aim assist, and one-click community fixes (**COD1Plus**, **COD1Plus+IWPad**, **IW-Pad v0.1.3**, **MW2 Enhanced**, **IW3SP-MOD**, **T6SP-Mod**, **T4Me**, **Clean Ops**, **T7 Patch** (experimental), **Shield**, **H2-Mod**).
- **Hands-off & self-updating:** keeps the app, engine, Plutonium, IW4X, CoD4X, BOIII and `x87sidecar` up to date automatically, and never alters your Steam game files.

## Supported Games

Measured on a **MacBook Pro M1 Pro** (macOS 15+, **2560×1440 @ 160 Hz**). Full per-mode test details: [COMPATIBILITY.md](COMPATIBILITY.md) · Known issues: [KNOWN_ISSUES.md](KNOWN_ISSUES.md).

| Game | Sources & Clients | Performance (1440p) | Notes |
|---|---|---|---|
| **Call of Duty** (2003) | Steam · Offline | **159–160 FPS** (`GLDirect → mtld3d`) | Custom GLDirect → Metal renderer; **COD1Plus (1.6X)** built in |
| **United Offensive** (2004) | Steam · Offline | **Up to 160 FPS** (`GLDirect → mtld3d`) | Installs into CoD 1 folder via Steam |
| **Call of Duty 2** (2005) | Steam · Offline | **160 FPS** (`mtld3d`, up to 307 uncapped) | Fullscreen & controller support |
| **Call of Duty 4** (2007) | Steam · **CoD4X** · Offline | **144–160 FPS** (`mtld3d`) | **IW3SP-MOD** & **Bot Warfare** built in |
| **World at War** (2008) | **Plutonium (T4)** · Steam · Offline | **143–160 FPS** (`mtld3d`) | Optional **T4Me** (Steam) & **IW-Pad 1.0** (Offline) |
| **Modern Warfare 2** (2009) | **IW4X** · Steam · Offline | **155–160 FPS** (`mtld3d`) | **IW-Pad v0.1.3**, **MW2 Enhanced** & **Bot Warfare** built in |
| **Black Ops** (2010) | **Plutonium (T5)** · Steam | **145–160 FPS** (`mtld3d`) | ~91 FPS Steam MP (game cap) |
| **Modern Warfare 3** (2011) | **Plutonium (IW5)** · Steam · Offline | **148–160 FPS** (`mtld3d`) | Plutonium requires 32-bit files; **IW-Pad** |
| **Black Ops II** (2012) | **Plutonium (T6)** · Steam · Offline | **158–160 FPS** (`DXMT`) | **T6SP-Mod** & **Zombies Declassified** built in |
| **Ghosts** (2013) | Steam · Offline | **150–154 FPS** (`DXMT`) | Campaign only (AlterWare blocked by Rosetta 2) |
| **Advanced Warfare** (2014) | Steam · Offline | **108 FPS** avg (`DXMT`) | Campaign playable; online MP/Exo blocked |
| **Black Ops III** (2015) | **Ezz (BOIII)** · Steam · Mod Tools | **71–81 FPS** (80% scale) | **Clean Ops**, [T7 Patch](https://github.com/Scroptss/T7Patch) (experimental), **BO3 Mod Tools** |
| **Infinite Warfare** (2016) | **IW7-Mod (CBServers)** · Steam | **55–70 FPS** (`DXMT`) | Built-in **CB Launcher** & custom maps via `usermaps/` |
| **Modern Warfare Remastered** (2016) | **Horizon MW** · Steam · Offline | `DXMT` | Built-in **HMW Launcher 2.x** & tessellation fixes |
| **WWII** (2017) | Steam · Offline | **70–78 FPS** (`DXMT`) | Campaign, Multiplayer & Nazi Zombies |
| **Black Ops 4** (2018) | **Battle.net** · **Shield (Project-BO4)** | **~62 FPS** (1080p scale) | Offline Zombies/MP/Blackout via **Shield** |
| **Modern Warfare** (2019) | **Offline** · **IW8-Mod** | `Rosetta 2 + GPTK 4` / `FEX` | Offline Campaign via Apple GPTK 4 (MP may crash); Warzone bots via IW8-Mod |
| **Modern Warfare 2 Remastered** (2020) | **Battle.net** · **H2-Mod** · Offline | **~100 FPS** (`DXMT`) | Campaign; Rosetta 2 TLS fix & indirect tessellation fixes |
| **Black Ops 7** (2025) | **Kronos** (Steam) | `Rosetta 2 + GPTK 4` | **Kronos Depot Downloader**, **Bridgeplay 2x FrameGen** & **MetalFX** (requires GPTK 4; Warzone may crash) |

> **Black Ops III for Mac (Steam):** also supported via BO3 Mac Client + BO3MacFix (hidden by default in favor of Ezz / BOIII). Enable under **View → Show Black Ops III for Mac (Steam)**.

## Quick Start

**Requirements:** Apple silicon Mac (M1 or newer) · **macOS 15 Sequoia+** · Rosetta 2 · your own copies of the games (plus a free [Plutonium](https://plutonium.pw) account for Plutonium online play).

1. Download **`Siliconium.dmg`** from [Releases](https://github.com/sirdankdabs/siliconium/releases/latest) and drag **Siliconium** to **Applications**. *(First launch: right-click → **Open**, or allow in System Settings → Privacy & Security.)*
2. Open Siliconium and click **Install** to download the engine.
3. Choose how you want to play:
   - **Steam Library / Battle.net:** click **Install Steam** or **Install Battle.net**, sign in (*Remember me*), download your games, and press **Play**.
   - **Plutonium / IW4X / CoD4X / BOIII / IW7-Mod / Offline:** pick your game folder (or let Siliconium auto-link your Steam or offline folders) and press **Play**.

<details>
<summary><b>Expected folder contents for manual / offline setups</b></summary>

| Game / Client | Required inside folder |
|---|---|
| World at War, Black Ops, Black Ops II | `zone/` (and `main/`) |
| Modern Warfare 3 (Plutonium IW5) | **32-bit** copy: `main/` (`iw_00.iwd`…), `zone/`, `mss32.dll` |
| Modern Warfare 2 (IW4X) | `main/`, `zone/` *(Siliconium fetches `iw4x-launcher.exe`)* |
| Call of Duty 4 (CoD4X) | `iw3mp.exe`, `main/`, `zone/` |
| Infinite Warfare (IW7-Mod) | `iw7_ship.exe`, `common.ff`, `main/` |
| Modern Warfare Remastered (Horizon MW) | `h1_mp64_ship.exe`, `main/` or `zone/` *(HMW Launcher 2.x built in)* |
| Modern Warfare 2019 (IW8-Mod) | `ModernWarfare.exe`, `_StartGame.bat` / `version.dll` *(tested on v1.44 + Nebula's IW8-Mod)* |
| Offline (*Your Own Game Files*) | Only the game's executable (`CoDSP.exe`, `CoDUOSP.exe`, `CoD2SP_s.exe`, `iw3sp.exe`, `CoDWaW.exe`, `iw4sp.exe`, `iw5sp.exe`, `t6sp.exe`, `iw6sp64_ship.exe`, `s1_sp64_ship.exe`, `h1_sp64_ship.exe`, `s2_sp64_ship.exe`, `ModernWarfare.exe`, or `MW2CR.exe`) |
| Black Ops III (BOIII / Ezz) | `BlackOps3.exe`, `zone/` *(pick **Beta** in Ezz's launcher)* |

Steam downloads are automatically detected by IW4X, CoD4X, BOIII, IW7-Mod and Horizon MW without touching Steam's files (CoD4X, COD1Plus, IW7-Mod and Horizon MW run from zero-extra-space APFS clones).

</details>

## FAQ

<details>
<summary><b>Bluetooth controller isn't detected</b></summary>
Allow Siliconium in <b>System Settings → Privacy & Security → Input Monitoring</b>, then restart the game. Wired controllers and USB dongles work immediately.
</details>

<details>
<summary><b>A map hitches or looks incomplete the first time</b></summary>
Shaders are compiling on first visit; every later visit is instant. You can also run <b>Settings → Shaders → Prepare all maps</b> once ahead of time.
</details>

<details>
<summary><b>macOS says a file "could not be verified"</b></summary>
Never choose "Move to Trash". Reopen Siliconium and launch the game again: the app clears the download quarantine automatically.
</details>

<details>
<summary><b>Streaming a game window in Discord or OBS</b></summary>
Share your screen (<b>Screens</b>), or disable <b>Settings → Hide fullscreen game on Cmd+Tab</b> so the game window stays visible in Discord's <b>Applications</b> picker.
</details>

<details>
<summary><b>CoD4X asks for a key code / Where are Siliconium's files stored?</b></summary>
CoD4X asks once for your CoD 4 key (in Steam: <b>Manage → CD Keys</b>). All Siliconium data (engine, Wine prefixes, Plutonium, shader caches, capped logs) lives in <code>~/Library/Application Support/Siliconium</code>. Your game folders stay untouched.
</details>

## Building from Source

Requires Xcode Command Line Tools (macOS 14+ SDK):

```bash
./build-app.sh
```

Builds `dist/Siliconium.app`. Engine build scripts live in [`engine/`](engine/), patches in [`kit/patches/`](kit/patches/), and technical deep dives in [`ARCHITECTURE.md`](ARCHITECTURE.md) and [`docs/OPTIMIZATION-NOTES.md`](docs/OPTIMIZATION-NOTES.md).

<details>
<summary><b>Credits & Third-Party Components</b></summary>

- **Clients & Tools:** **Plutonium**, **IW4X** (GPL-3.0), **CoD4X** ([cod4x.ovh](https://cod4x.ovh)), **Ezz / BOIII** ([boiii-free](https://github.com/Ezz-lol/boiii-free), built on momo5502's BOIII), **CBServers** ([IW7-Mod](https://github.com/CBServers/iw7-mod) & **CB Launcher**, fork of AuroraMod's IW7-Mod, GPL-3.0), **Horizon MW** ([horizonmw.org](https://horizonmw.org)), **H2-Mod** ([alicealys/h2-mod](https://github.com/alicealys/h2-mod), GPL-3.0), **IW8-Mod** (Nebula), **Kronos** (Kronos Launcher for Black Ops 7), **SteamRE** ([DepotDownloader](https://github.com/SteamRE/DepotDownloader)).
- **Optional fixes** *(downloaded on demand from authors, never shipped)*: **wsx** ([COD1Plus](https://github.com/cod1plus/client)), **JerryALT** ([IW3SP-MOD](https://gitea.com/JerryALT/iw3sp_mod)), **JBShady** ([T4M Enhanced](https://github.com/JBShady/T4M-Enhanced)), **GalvarinoDev** ([IW-Pad](https://github.com/GalvarinoDev/IW-Pad)), **stxlvn** ([MW2 Enhanced](https://github.com/stxlvn/mw2_enhanced)), **Rattpak** ([T6SP-Mod](https://github.com/Rattpak/T6SP-Mod-Release)), **nxghtwolf** ([Clean Ops](https://cleanops.dev)), **Scroptss** and **shiversoftdev** ([T7 Patch](https://github.com/Scroptss/T7Patch)), **project-bo4** ([Shield](https://github.com/project-bo4/shield-development); Build R2 by **Scroptss**), **Logo-2K** ([Zombies Declassified](https://github.com/Logo-2K/zombies-declassified)), **ineedbots** ([IW3 Bot Warfare](https://github.com/ineedbots/iw3_bot_warfare), [IW4 Bot Warfare](https://github.com/ineedbots/iw4_bot_warfare)).
- **Graphics, Wine & Emulation:** **Apple** (Game Porting Toolkit 4 / D3DMetal 4, user-imported, never shipped), **Turing Software LLC** (Bridgeplay 2x Frame Generation / Metal 4 overlay shim, MIT), **athei** ([mtld3d](https://github.com/athei/mtld3d), [x87sidecar](https://github.com/athei/x87sidecar)), **Lifeisawful** ([rosettax87](https://github.com/Lifeisawful/rosettax87)), **3Shain** ([DXMT](https://github.com/3Shain/dxmt)), **MetalSharp** ([MetalSharp-Wine](https://github.com/MetalSharp/MetalSharp-Wine), FEX, Mullion & voile), **DXVK** (Philip Rebohle & contributors), **Sporif** (dxvk-async), **Khronos** (MoltenVK), **The Wine Project**, **CodeWeavers** (open-source CrossOver Wine), **WineHQ** (Mono, Gecko), **Sikarugir** (Gcenx & contributors), **GStreamer**, **SciTech Software / MrRendroc / Brian Paul** (GLDirect 5 / Mesa 6.0, MIT).
- **BO3 Mac & Testing:** **Emma / InvoxiPlayGames** and **Anthony / serious** (BO3MacFix), **T7Patch** authors, **kopyl**, **cothromachd**, and **Andytizer**.

</details>

## Legal & License

Siliconium ships **no game files, Steam, or Steam API replacements**; you must own the games you play. Not affiliated with Activision, Blizzard, Treyarch, Infinity Ward, Sledgehammer Games, Aspyr, Valve, CodeWeavers, Plutonium, IW4X, CoD4X, or Ezz. All trademarks belong to their respective owners.

App and scripts are **MIT** ([LICENSE](LICENSE)). Patches follow their upstream licenses (Wine: LGPL-2.1+, mtld3d: Zlib, DXVK: zlib, DXMT: upstream license).
