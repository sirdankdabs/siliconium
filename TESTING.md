# Testing

## Rules (they come from real mistakes)

- **Test from the app.** After any change in `kit/`: quit the game and the app, `./build-app.sh`, `rm -rf /Applications/Siliconium.app && ditto dist/Siliconium.app /Applications/Siliconium.app`, `codesign -v`. The app runs its bundled kit (a stale app caused a false "DirectX error" once).
- **One change at a time, measured before and after, same spot, same conditions.**
- **Measure with the game frontmost.** A game started from a background process (a terminal, a script) is never activated by macOS: no display capture, composited, throttled — CoD1 measured 17-55 FPS that way vs 44-55 frontmost. Either the player starts it from the app, or the test brings the game window to the front.
- **Back up the game's config before experiments.** Q3/IW games write changed cvars at once (a `+set` on the command line persists into the next run; a windowed test leaves `r_fullscreen 0`).
- `sample` (CPU profile) slows the game while it runs: take FPS first, sample afterwards.
- Never auto-close a game the player is using; a watchdog may only close a game that is frozen.
- Window-only screenshots (`screencapture -l <windowid>`), never the full screen.
- Launching from a terminal makes macOS ask the terminal for the microphone; that prompt steals focus (~61 FPS cap).

## DO NOT BREAK — Classic Cmd+Tab, Audio & Binary Invariants

**HARD RULE:** NEVER rebuild, patch, or replace any `kit/payload/x86_64-unix/*.so`, `kit/payload/iw6/iw6-focus`, `libdx12-direct-scanout-arm64.dylib`, or `libmw4-runtime-arm64.dylib` (or modify classic Plutonium audio overrides in `kit/launch.sh`) without passing **ALL** permanent verification gates:

```bash
bash tests/classic-binaries.sh
bash tests/classic-audio.sh
bash tests/bo3-audio.sh
bash tests/audio-output-ui.sh
bash tests/wine-patches.sh path/to/crossover-sources-26.3.0.tar.gz
bash tests/dx12-direct-scanout.sh
bash tests/mw4-runtime.sh
```

Protected invariants verified by these gates:

1. **`winemac.so` `DISPLAYS_CHANGED` dedup, coalescing & deferred latency-critical drop (`kit/patches/wine-winemac-displays-changed-dedup.patch`):** `_sil_capture_display_fingerprint` (ignoring `NSScreen.visibleFrame`, fail-open, diagnostic opt-out `SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1`), `-[WineEventQueue discardPendingDisplaysChanged]` (preserving `activating=TRUE` under `eventQueuesLock -> eventsLock`), and generation-guarded `sil_defer_end_latency_critical(600)` (re-armed in `applicationWillBecomeActive:`). Eliminates the 2–3 s `macdrv_UpdateDisplayDevices` / `WM_DISPLAYCHANGE` Cmd+Tab freeze.
2. **`winemac.so` + `iw6-focus` Cmd+Tab focus-out preservation (`kit/patches/wine-winemac-cmdtab-focus-preserve.patch`, `kit/tools/iw6-focus.swift`):** Keeps `conhost.exe`, `wineconsole.exe`, and `cmd.exe` at `NSApplicationActivationPolicyAccessory` (`_sil_is_console_helper_process`, opt-out `SIL_WINEMAC_REGULAR_CONHOST=1`) so console helpers never enter Cmd+Tab MRU, and preserves frontmost + key focus on the user's chosen previous Mac app across `[NSApp hide:nil]` (`_sil_restore_target_focus_if_hijacked`, `_sil_set_front_process_window` `0x200`, `_sil_live_frontmost_pid`, `_sil_front_window_for_pid`, `_sil_hide_restore_gen`; opt-out `SIL_WINEMAC_PRESERVE_HIDE_FOCUS=0`) and `iw6-focus` fallback `game.hide()` (`restoreTargetFocusIfHijacked`) while keeping `[NSApp hide:nil]` so `mtld3d`, `DXMT`, and `WineMetalGL` still receive synchronous `WillHide`/`DidHide` occlusion notifications.
3. **`ntdll.so` opt-in `BO_QOS`, 64-bit `x87sidecar` guard, Rosetta 2 hot-pages & upgrade allowlists (`kit/patches/wine-ntdll.patch`, `kit/patches/wine-ntdll-rosetta-hot-pages.patch`):** `_macos_set_thread_qos()` (`BO_QOS`) MUST stay strictly opt-in (`e && *e == '1'`, OFF by default), `x87_sidecar_exec` MUST keep its `machine == 0x014c` guard for 64-bit games (`iw4x.exe`), `_rosetta_init_hot_pages` / `_rosetta_clear_hot_pages` (`X87_JIT_HOT_PAGES` / `SIL_ROSETTA_HOT_PAGES`) MUST stay intact, and every rebuilt module's previous shipped SHA-256 MUST be added to BOTH `kit/launch.sh` (`install_own_engine_module`) AND `kit/bo3-modtools.sh` (`mt_sync_module`).
4. **Plutonium `xaudio2_0=native` preservation (`kit/launch.sh`, `tests/classic-audio.sh`):** `plutonium:online` MUST install/ensure `xaudio2_0.dll` + `xaudio2_0=native` alongside `xaudio2_7=native` (respecting `WAW_XAUDIO=0`), and non-T4 Plutonium launches (BO1/BO2/MW3) MUST NEVER delete `xaudio2_0=native` from `plutonium-bootstrapper-win32.exe`.
5. **CrossArch Wine 12 DX12 Cmd+Tab dedup & console-helper `Accessory` swizzle (`kit/tools/dx12-winemac-cmdtab-arm64.h`, `tests/dx12-direct-scanout.sh`, `tests/mw4-runtime.sh`):** Shared pure-ObjC lazy swizzle in `libdx12-direct-scanout-arm64.dylib` and `libmw4-runtime-arm64.dylib` (zero `mmap`/`mprotect`/`MAP_JIT`) deduplicates `WineApplicationController` `sendDisplaysChanged:` via hardware display-state fingerprinting (ignoring `NSScreen.visibleFrame`, passing through realized `latentDisplayModes`; opt-out `SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1`) and keeps `conhost.exe`, `wineconsole.exe`, and `cmd.exe` at `NSApplicationActivationPolicyAccessory` (opt-out `SIL_WINEMAC_REGULAR_CONHOST=1`) across Warzone/IW8-Mod, MW2019, Cold War, BO6, BO7, and MW4.
6. **Mach-O hygiene on every rebuilt binary (`tests/classic-binaries.sh`, `tests/dx12-direct-scanout.sh`, `tests/mw4-runtime.sh`):** Strict ad-hoc codesign (`codesign --verify --strict`), `minos <= 14.0` (engine modules & `iw6-focus`) / `<= 15.0` (app bundle & DX12 ARM64 dylibs), system-only dependencies, and zero STABS or `$HOME/` path leaks.

## Modern Warfare 4 (2026) campaign

Run `bash tests/mw4-shaders.sh`, `bash tests/mw4-display.sh`, `bash tests/mw4-startup.sh`, `bash tests/mw4-reflections.sh`, `bash tests/mw4-dialogue.sh`, `bash tests/mw4-msync.sh`, `bash tests/mw4-runtime.sh`, and `bash tests/dx12-metal4-opt.sh` (verified across both `C` and `es_ES.UTF-8`, including Apple7/M1 `nan=1,1` `.nan11.` defaults, `MW4_SAMPLE_NAN_STAGE_MASK`, and `.rtz0`/`.rtz1` cache isolation). For a live pass, use a disposable profile with separate copies of the game and saves. Keep the player's original checkpoints and bindings intact.

1. Launch **Automatic** on an M1 Pro from a 2560 × 1440 HiDPI desktop with Smart display mode enabled. Verify 1920 × 1080 at 1× and confirm the output size in the Metal HUD. Record the MetalFX input separately. Repeat with a saved windowed mode, a custom resolution and **Keep desktop resolution**. Check the desktop size, scale and refresh rate after exit and Stop.
2. Time launch to process start, first Metal frame and playable campaign separately. Check cold and warm launches. A slow launch, a visible game window, Stop and normal exit must never trigger a relaunch.
3. Change Shader Quality and Shading Quality in the copy. Relaunch with the preset off and compare the profile before the game writes to it. Both values should return to Low. Check custom graphics, audio and controls for unintended changes.
4. Resume **MAYHEM** in the supermarket. Inspect Dunn's face, eyes and hat, the soldier at the checkout and the shelf textures. Test the default dialogue keys 3, 4 and 5 with labels off, access denied and access granted. Check label placement at 1080p and 1440p, then switch focus and leave the dialogue. Check Sprint, Mount and equipment icons separately.
5. Repeat the **stadium firefight** from the same checkpoint. Record the camera position, combat state, frame generation, average FPS, 1% low, p99 frame time and hitches over 100 ms. Check for missing frame intervals and separate loads, pauses and deaths from gameplay. Keep the supermarket and stadium results separate.

## Modern Warfare III & Modern Warfare II (IW9 · CrossArch ARM64 & Metal 4)

Run all 13 offline/unit verification suites before and after any `kit/iw-dx12.sh`, `kit/tools/bo6-crossarch-{nop.c,tramp.S}`, or DX12 ARM64 shim change:

```bash
bash tests/iw-dx12.sh
bash tests/bo6-shim.sh
bash tests/bo6-launch.sh
bash tests/dx12-direct-scanout.sh
bash tests/dx12-metal4-opt.sh
bash tests/dx12-reflex-sleep.sh
bash tests/dx12-reflex-jit-unit.sh
bash tests/mw4-msync.sh
bash tests/mw4-shaders.sh
bash tests/crossarch-shared-base.sh
bash tests/catalog.sh
bash tests/classic-binaries.sh
bash tests/classic-audio.sh
```

For live foreground A/B measurements on a 16 GB unified-memory Mac (`<P>` = `MWIII` or `MWII`; change **one** variable at a time, game frontmost, rebuild & install `Siliconium.app` first after any `kit/` change):

1. **Baseline & UMA hygiene**: Back up `Documents/Call of Duty MWIII/players/options.4.cod23.cst` (or `Documents/{Call of Duty MWII,Call of Duty}/players/options.{3,4}.cod22.cst` on MWII; on virgin MWII Launch #1, confirm `iw_preseed_mwii_config` pre-seeds genuine `:0.0` keys into `options.3.cod22.cst` in both `players/` folders and gates `.sil-mwii-tune-v5` on `^Version:`) before testing. Confirm `$DARWIN_USER_CACHE_DIR/io.siliconium.{mwiii,mwii}.crossarch.*/d3dm/<exe>/shaders.cache` is already warm (`MTLCompilerService` at 0% CPU), close screen-capture apps (`Toma`, `replayd`) and heavy browsers so Metal Direct scanout stays active without `WindowServer` compositing copies and `vm_stat` `swapins` remain flat, and record steady-state FPS/frame times before running `sample`.
2. **ARM64 CrossArch IPC, Syscall, Splash-Gate & Poller A/B toggles** (no shader cache change):
   - `<P>_NTQIT_FAST=0|1` (`SIL_NTQIT_FAST`, optional 1 s telemetry `SIL_NTQIT_DEBUG=1`): toggles the `NtQueryInformationThread` Class 0/20 `TEB` self fast-path + 256-slot 2 ms seqlock remote cache (compare `wineserver` CPU %, CSW/s, and `RendererWorker` kernel time).
   - `<P>_CROSSARCH_SYSCALL_FAST=0|1` (also `MWII_SYSCALL_FAST=0|1` / `SIL_CROSSARCH_SYSCALL_FAST`; `1` default on both MWIII and MWII alongside `CA_FS_PROMOTE=1`): toggles the static W^X ARM64 ASM `slots[1]` `_bo6_syscall_handler_tramp` raw-`syscall` fast-path.
   - `<P>_CROSSARCH_RWX_ELIDE=0|1` (`SIL_CROSSARCH_RWX_ELIDE`, `1` default): toggles the `65,536`-slot (`256 MB`) race-free `RW`/`RX`/`RWX` `NtProtectVirtualMemory` cache (`g_rwx_mut_gen` + ~5 ns `permission_tracker_query(..., 0U)` oracle).
   - `<P>_ASYNC_KEY_GUARD=0|1` (`SIL_ASYNC_KEY_GUARD`): toggles adaptive throttling of runaway zero-sleep background `NtUserGetAsyncKeyState` polling threads in `win32u.so` (covering both `.r4v3n` and MWII MP Themida `discord_game_sdk.dll` pollers).
   - `SIL_TEB_16K=0|1` (`MWII_TEB_16K`, `1` default on `sp22-cod.exe` only): aligns `ntdll.so:_virtual_alloc_first_teb` 64-bit TEB/PEB stride `0x3000 -> 0x4000` (16 KB Apple Silicon page size) so `(PEB >> 12) & 0xF == 12` instead of `13`, eliminating the Thread `[2]` Arxan `0x053c3a85` (`SV_Main_SpawnServer + 5`) jump during shader preloading and Main Menu (`0x05A3AAA0` / `0x03149E52` / `0x02D82675` / `0x03277E45` / `rc=9`).
   - `SIL_SP22_SPLASH_GATE=0|1` (`1` default on `sp22-cod.exe` only): toggles the MWII Campaign Splash-to-MainWindow `NtDelayExecution` (`>= 10 ms`) + `NtQueryInformationThread` pacing gate (`MainThrd*`/`D3DM*`/`MPL*`/`wine_*`/`DB*`/`File*` exempt) and `NtUserGetForegroundWindow` startup guard.
3. **Overlay, Startup & ARM64X Module A/B toggles**:
   - `<P>_STEAM_OVERLAY_DISABLE_DX12=0|1` (exports `SteamOverlayDisableDX12=1` by default; **do not** set `<P>_DISABLE_OVERLAY=1` / `GameOverlayRenderer64=` on builds whose `steam_api64.dll` / `.r4v3n` requires `GameOverlayRenderer64.dll` to load).
   - `<P>_ARM64_CRT=0|1` (`1` default on MWIII `vcruntime140,msvcp140,dbghelp=b,n`; **`0` default on MWII** so all 4 MSVC CRT DLLs load native together, preventing `RVA 0x05C22CA8` Lua `readStats`), `<P>_SKIP_VULKAN=0|1` (`1` default: `vulkan-1=;winevulkan=` + `MVK_CONFIG_LOG_LEVEL=0`), `<P>_SKIP_XESS=0|1` (`libxess=`, skipping `68 MB` on MWIII / `155 MB` `libxess`+`igxess` on MWII), `MWII_CROSSARCH_DRV_HOST=1` (mandatory `1` default on `mwii|vanguard` for `atvi-hrist_sr_offline` `Randgrid.sys`), and `<P>_BINK_FIX=0|1` (`1` default on both MWIII and MWII; on `sp22-cod.exe` under `gptk4b4`, automatically uses zero-guest-write `SIL_BINK_JIT=1` via `CrossArchitecture.framework + 0x5af8` `decode_insn` so `bink2w64.dll` guest memory is never modified and Arxan `exit rc=9` never triggers).
4. **Metal 4 / D3DMetal IR, Pacing & 16 GB Config A/B toggles** (each IR knob automatically gets its own isolated `DIRHELPER_USER_DIR_SUFFIX` cache tag):
   - `<P>_METAL4_OPT=0|1` (`1` default on both MWIII and MWII using `<P>-native-opt` + `SIL_IR_FLUSH_FRAG_NAN=1` + `D3DM_SUPPORT_RGB32_TYPED_BUFFERS=0` + Apple7 `nan=0,0` / M2+ `nan=1,1` + `SIL_STAGE_BC=1` `sbm=0x100` + `SIL_IR_COHERENT_MASK=0x100` + `SIL_MTLFX_REACTIVE_MODE=0` + `6144 MiB` 16 GB VRAM cap), `<P>_D3DM_FAST_IR=0|1`, `<P>_STAGE_BC=0|1`, and opt-in `<P>_IR_UNALIGNED_TYPED=0|1`, `<P>_IR_REDUCE_SINCOS=0|1`, `<P>_SAMPLE_NAN_STAGE_MASK=<hex>`, `<P>_SKIP_TESS=0|1`.
   - `<P>_DIRECT_SCANOUT=0|1`, `<P>_REFLEX_SLEEP=0|1`, `<P>_REFLEX_JIT=0|1` (`SIL_REFLEX_METAL_TAP` defaults to `0` when `<P>_REFLEX_JIT=0`), `<P>_RENDERER_WORKERS=<1..16>` (`5` default on 8P Macs), `<P>_VRAM_SCALE=<0.25..0.95>`, `<P>_PERF_TUNE=0|1`, and `<P>_SAFETY_GUARDS=0|1`.
5. **Expected live post-optimization telemetry reference (16 GB Apple M1 Pro, macOS 27.3, GPTK 4.0b4 Metal 4, warm `310 MB` `.ovMWIIInativeopt_123ece` cache)**:
   - *Cold vs warm shader cache note*: Any first launch into a new `DIRHELPER_USER_DIR_SUFFIX` profile triggers a one-time ~3.5 min `MTLCompilerService` compile (`~520–600%` CPU building `310 MB` under `d3dm/cod23-cod.exe/shaders.cache/MTLGPUFamilyApple7_0/`) before `MTLCompilerService` drops to `0.0%` CPU; always wait for `MTLCompilerService` to settle to `0.0%` before sampling steady-state gameplay.
   - *Verified MWIII foreground steady-state criteria*: `wineserver` at **`4.9%–11.7%` CPU** (`~9.1k–9.7k` CSW/s, `96%` idle in `kevent`; down from `44–48%` CPU and `58k–61k` CSW/s), `cod23-cod.exe` at **`149%–279%` CPU** (`~20k–26k` CSW/s; down from `343%–444%` and `117k–120k` CSW/s), `wine_server_call` `<= 3.0%` of active samples with **`0.0%` IPC blocking across all 5 `RendererWorker` threads** (down from `28%–50%`), `SIL_NTQIT_DEBUG=1` showing `>= 98.5%` hit rate (`9.72M` RPCs eliminated in 4.5 min; `99.93%` self-hit rate), runaway `discord_game_sdk.dll` hotkey thread `< 0.2%` CPU (`37/37` `nanosleep` via `slots[1]` `_bo6_syscall_handler_tramp`; down from `97.5%`), `GameOverlayRenderer.log` showing `Couldn't find d3d12 device to detour` (`SteamOverlayDisableDX12=1`), `lsof` showing native `aarch64-windows/{msvcp140,dbghelp}.dll` and zero `libxess`/`vulkan-1`/`winevulkan`, zero `m4_swizzled`/`waitForDrawable` samples (`SIL_REFLEX_METAL_TAP=0`), **97% Apple GPU utilization** (`0` GPU recoveries), `-370 to -425 MB` lower compressed footprint, and **`0` swapins/s**.
   - *Verified MWII Campaign (`sp22/sp22-cod.exe`) Metal 4 cutscene & Strike gameplay telemetry*: every live MWII pass gate must verify **all six**: (a) `[bo6-ca] aligned ntdll.so _virtual_alloc_first_teb TEB/PEB stride 0x3000->0x4000`, (b) `[bo6-ca] armed zero-write JIT Bink2 sync decode fix` + `[bo6-ca] JIT-rewrote Bink2 BinkDoFrameAsyncMulti`, (c) `[dx12-m4opt] capped DXGI VRAM budget -> 6144 MiB` + `enabled per-stage D3DM_BOUNDS_CHECK (mask=0x100 ... +ffn=1 +coh=0x100)`, (d) `0` new crash zips or `~crashed` / `info.json` / `dump.dmp` artifacts under `AppData/Local/Temp/Activision/Call of Duty*`, (e) `[bo6-ca] sp22 splash gate disarmed (main_window+800ms, ...)`, and (f) active unsuspended rendering. Live verification on 16 GB M1 Pro (macOS 27.3, GPTK 4.0b4) confirmed **100% macroblock-free** Activision/IW intro & Al-Mazrah/Strike Bink2 cutscenes (`222–230 FPS`, `0.75–0.78 ms` GPU, `1.83 GB` Metal 4) and live **Strike** campaign gameplay at **89.9–117.8 FPS** (`5.16–11.01 ms` GPU, `8.49–11.12 ms` flat frame interval, **green `Direct` scanout**, `2.51–2.64 GB` Metal 4 / `5.67–5.69 GB` App, `0` swapouts, `0` crashes). Note all 9 DX12 titles enforce CrossArch-only (`<P>_ENGINE=rosetta` logs a deprecation notice and stays on CrossArch).

## IW4X Zombies

Run `/usr/bin/python3 -IB tests/iw4x-zombies.py` on macOS. Set `KIT=/Applications/Siliconium.app/Contents/Resources/kit` to test the installed helpers. The tests simulate a first download during play, a partial transfer, a new revision, deletion and reinstallation, and an upstream fix. They also check that the watcher exits with the launch script.

For a live check, join a server running `mods/mw2r_iw4x_zombies` through Play IW4X. Check `iw4-play.log` for compatibility updates and compare the server IWD's SHA-256 before and after. Siliconium writes only `zzz_iw4x_zombies_compat.iwd` in that mod folder. If IW4X already loaded the old files, reload the mod before rejoining. Once the server provides integer values in all affected fields, the generated IWD should disappear.

## Call of Duty (2003) and Plutonium

Run `bash tests/cod1-modes.sh` against disposable Steam and offline folders. This covers both play buttons for every fix, the Multiplayer copy, profile isolation, and simulated stick movement. Run `bash tests/steam-first-run.sh` for registration and reconnect behavior with simulated Steam and Wine.

In a packaged build, check Campaign with IW-Pad alone and with COD1Plus + IW-Pad. Navigate the main menu, pause menu and settings using the D-pad and each stick. Test slow and full turns at 60 Hz and at the display's highest refresh rate. Check that Multiplayer is disabled with IW-Pad alone and that the combined selection starts Multiplayer with only COD1Plus.

For CoD1 Multiplayer, save the controller sensitivity, deadzone and invert preference in Campaign under Options → Controls → Look. Exit Campaign and launch COD1Plus with WineMetalGL and controller support enabled. Move the right stick and check the latest launch in `steam-cod1-mp.log` or `own-cod1-mp.log` for both `reading right stick per frame` and `received right-stick movement in game coordinates`. The first message confirms that the mapper stopped sending mouse movement. The second confirms that a game cursor read received a nonzero stick delta. A line with only `keys q3 cod1-mp` confirms the selected profile, not delivery. Compare small movements, mid-stick turns, full turns, immediate stops, focus loss and unplugging. Check that mouse input still works and the Multiplayer profile's mouse settings remain unchanged. Original Multiplayer and other renderers retain the mouse mapper.

Rebuild the pair with `bash kit/patches/build-cod1-stick.sh`. For the offline Wine test, build `tests/cod1-stick-probe.c` with `i686-w64-mingw32-gcc -O2 -static -o CoDMP.exe tests/cod1-stick-probe.c -luser32` in a scratch directory using an absolute source path. Use a separate prefix and WineMetalGL engine copy. Put the rebuilt DLL in both the engine's i386-windows folder and the scratch directory, as the launcher does. Set `WINEDLLOVERRIDES=winemetalgl=b`, `SIL_WMGL_ALLOW_CUSTOM_MODES=1` and a unique `SIL_COD1_MP_STICK` value. Run the probe and then run a copy named `unrelated.exe` with the argument `unrelated`. The probe checks the library's cursor read and replays synthetic axes through the reader with simulated focus. It does not run the game or send input to the desktop.

Run `bash tests/plutonium-setup.sh` and `/usr/bin/python3 -B tests/setup-note.py` for the installer and panel simulations. For a live check, choose Install on a second display. The note should fit its text and retain the top-right corner as the message wraps or shortens and when Plutonium takes focus. Check Show Siliconium and confirm that completion or a failed download returns to the main window.

## Call of Duty 3 (PS2)

Keep COD3 scratch files, temporary `mc0` directories, and checkpoint copies under `.build/cod3-work/` or isolated `/tmp` dirs. Leave installed apps, user profiles, saves and the ISO untouched. The COD3 suites use disposable homes and mock players. Set `COD3_ISO` to an absolute path to include read-only retail image checks.

### Built-in `SiliconiumCOD3` ARM64 Engine (`engine/cod3-native/`)

Verify the standalone zero-dependency engine builds cleanly (`minos 15.0`, Apple-system-only `otool -L`, zero `/Users/` leaks, `0755` permissions even under `umask 0077`) and passes all four subsystem suites in both locales:

```bash
make -C engine/cod3-native check-headers
make -C engine/cod3-native -j8 SiliconiumCOD3
otool -L engine/cod3-native/build/bin/SiliconiumCOD3
vtool -show-build engine/cod3-native/build/bin/SiliconiumCOD3
for locale in C es_ES.UTF-8; do
    LC_ALL="$locale" make -C engine/cod3-native test-ee || exit 1
    LC_ALL="$locale" make -C engine/cod3-native test-vu-bus || exit 1
    LC_ALL="$locale" make -C engine/cod3-native test-sys || exit 1
    LC_ALL="$locale" make -C engine/cod3-native test-gs-metal || exit 1
done
MTL_DEBUG_LAYER=1 make -C engine/cod3-native test-gs-metal
```

- `test_ee` (14 checks with `COD3_ISO`, 13 without): R5900 interpreter vs ARM64 `MAP_JIT` parity, alignment-folded RAM/SPR fastpaths, per-site inline `JR`/`JALR`, branchless unaligned loads/stores, per-block `Vu0VfCache` + dead non-final FMAC elision, `COP1` `FprCache` + clamp elision, cross-page SMC, `0xFE` ISR JIT exit, `0x0035CBD0` idle spin hook, and real `SLUS_214.26` blocks.
- `test_vu_bus` (21 checks): VU0/VU1 NEON `MAP_JIT` bit-exact parity (`is_ind_delay` liveness across `JR`/`JALR`, top-6 `VI` register cache, `ScopedVuFpcr` elision, zero-`ADDV` sticky-only `STATUS`, inline `CLIPw.xyz`, pure-GPR 4× 64B `xgkick_mtgs_fast`), `Dmac::has_active_channel()` / MFIFO ring wrap / SIF0 stall resume, unified 13-format NEON bulk `VIF` unpack with `constexpr` 256-entry `kMaskByteLut` + inline `MSCAL`/`MSCNT`, and hoisted `GIF` bursts.
- `test_sys` (256 checks with `COD3_ISO`, 242 without): EE kernel syscalls/alarms/`0xFE` JIT ISRs/`only_current_thread_ready()`/`cycles_until_next_event()`, IOP/SIF RPCs (`LIQUID_F`, `MCMAN`, `PADMAN`, `CDVD`, `SDRDRV`), `mc0` symlink containment & root-delete rejection, ISO 9660 cycle/size bounds, and lock-free CoreAudio `SPU2` ADPCM stress.
- `test_gs_metal` (15 checks, also passes `MTL_DEBUG_LAYER=1`): 4K (`scale=6`) `eff_sy` invariance, `vram_gen()`/`clut_gen()` + `FastTexBindSlot[256]` + 64-bit `kCol32` swizzle/VQ fastpath, `GsPodBuffer` draw coalescing, algebraic `ABE`/`ATE` folding + Dual-Source `RevSub-Scale` PSO `10/11`, `fbw` RT shrink + 2× bloom RTT cap, skybox RTT hoisting + `is_z_clear_only` pass fusion, `MTLColorWriteMask` Early-Z HSR & HW ROPs, zero-blit `R8Unorm` `alpha_idx_tex` depth-fog post-process, `--fill-screen` & `--sharpen` Catmull-Rom presentation, `MTLBinaryArchive` atomic persistence, and `shutdown()` `dispatch_semaphore` drain.

For headless Saint-Lô visual & determinism verification (using isolated temp `--mc-dir` / `--cache-dir`), run `SiliconiumCOD3 --iso "$COD3_ISO" --headless --no-audio --scale <1|2|3|4|6> --aniso 8 --max-vblanks 6600 --bench-from-vblank 6100` and confirm identical EE cycles, GIF/GS/SPU2 counters, live audio peak (`win_audio_peak > 0.01`), and SHA-256 PNGs across `MTGS=ON`, `--no-mtgs`, and repeated runs.

### Packaged Bundle & Legacy Compatibility Suites

```bash
./build-app.sh
codesign --verify --strict --deep dist/Siliconium.app
export KIT="$PWD/dist/Siliconium.app/Contents/Resources/kit"
for locale in C es_ES.UTF-8; do
    LC_ALL="$locale" bash tests/cod3-model.sh || exit 1
    LC_ALL="$locale" bash tests/cod3-native-input.sh || exit 1
    LC_ALL="$locale" bash tests/cod3.sh || exit 1
    LC_ALL="$locale" bash tests/cod3-checkpoint.sh || exit 1
done
bash tests/catalog.sh
bash tests/controller-support.sh
bash tests/uninstall-matrix.sh
bash tests/bo7-shaders-framegen.sh
git diff --check
```

- Verify `dist/Siliconium.app/Contents/Helpers/SiliconiumCOD3` exists, is `arm64`, links only `/System/Library/` and `/usr/lib/`, has `minos <= 15.0`, and contains zero `/Users/` or `$HOME/` strings, and confirm no disc, ELF, memory card, or save state ships in the bundle.
- `tests/cod3.sh` verifies both the bundled `SiliconiumCOD3` instant-launch path for US NTSC (`SLUS-21426_5E843024`, including `6×` 4K, `--fill-screen`, `--sharpen`, `--hz`, `--mc-dir`, `--cache-dir`, and `es_ES.UTF-8` float parsing), PAL routing (`SLES-54167_247F025E` -> `launch_native`), and the legacy `ps2-native-recomp` patch/shader loop-cap gates (`tests/cod3-metal.py`, `tests/cod3-clear.cpp`, `--fuzz=0`).
- **Live foreground gameplay checks (when testing interactively on a Mac)**: Use a fresh `SIL_HOME`. Check ISO discovery, manual selection, 0.01 s verify, and instant launch via `--play own cod3 sp` on the primary display (`NSScreen.screens.firstObject`) in true edge-to-edge borderless fullscreen (`Cod3Window`). Test `2×` HD default, `3×` QHD, and `6×` Native 4K, `16:9` / `21:9` / `32:9` / Fill Screen, `8×`/`16×` AF, True `1.00×` high-refresh (`--high-hz-unlock`) + `48 kHz` audio pitch, PC-grade raw-mouse `viewangles` capture & unlock (`F1` / `Esc` / `Cmd+Tab`), `CoreHaptics` controller rumble & radial deadzone, `F11` fullscreen toggle, `Cmd+Tab` focus-loss pause & silent audio, `mc0` save/reload across launches, `Cmd+Q` / **Stop** clean flush, and `--show-stats` stdout telemetry (**Show Logs**). Repeat on PAL discs and PCSX2 mode before claiming coverage.

## Universal IW-Pad (32-bit & 64-bit) & Controller Tests

Across all IW-Pad Campaign titles (`cod1`, `uo`, `cod2`, `waw`, `mw2` 32/64-bit, `mw3` 32/64-bit), connect a controller (DualShock 4 USB/BT, DualSense, Xbox, Switch Pro, or third-party gamepad) and launch Campaign with IW-Pad (or `mw2enhanced_iwpad` / `cod1plus_iwpad`). Verify analog sticks, triggers (L2=ADS, R2=Fire — never swapped), face/bumper/Start/Select/Touchpad buttons persist even after `config.cfg` `unbindall` or map changes, and check automatic PlayStation vs Xbox glyphs (`IWPAD_ICONS` / `WAW_IWPAD_ICONS`). Under **World at War settings → Controller → IW-Pad button icons**, test Automatic, Xbox, and PlayStation across launches; confirm the selected family and `controller: bindings verified` in `iw-pad-<id>.log` after exit. Multiplayer and builds with native controller support should keep their usual input path.

Run the permanent offline controller and IW-Pad verification gates (all isolated in temporary directories; safe while live games are running):

```bash
bash tests/iwpad-universal.sh
bash tests/compatibility.sh
bash tests/classic-audio.sh
bash tests/controller-support.sh
bash tests/classic-binaries.sh
bash tests/cod1-modes.sh
```

Rebuild all three deterministic IW-Pad payloads (`iw-pad32-auto.dll`, `iw-pad64-auto.dll`, `iw-pad-auto.exe`) with `bash kit/patches/build-iw-pad.sh` using Homebrew MinGW-w64 GCC 16 (pass `IWPAD_ARCHIVE=/tmp/IW-Pad-0.1.3.tar.gz` for repeatable offline builds). The script verifies the pinned IW-Pad v0.1.3 archive and applies all 9 patches (MW3, WaW, CoD1, universal input/binds/glyphs/unpack retry, and bundled launcher) in order with `-Wl,--no-insert-timestamp` and zero static `WINMM.dll` import. Rebuild `kit/payload/steam/pad-mapper.exe` with `i686-w64-mingw32-gcc -std=c11 -O2 -Wall -Wextra -static -s -mwindows -Wl,--no-insert-timestamp -o kit/payload/steam/pad-mapper.exe kit/tools/pad-mapper.c -luser32 -lwinmm`. Whenever any IW-Pad binary is rebuilt, keep its prior SHA-256 in `steam_mod_iwpad_known_sha()` (`kit/tools/steam-mods.sh`) so existing installs and crash leftovers self-heal cleanly, then rebuild `dist/Siliconium.app` with `./build-app.sh` before live app testing.

## Crash reports

Open **Siliconium → Show Logs**, directly below **Check for Updates…**. The command opens the active data folder's `logs` directory, including when using `SIL_HOME`. Each new crash report has a name starting with `Crash-`. Existing launcher logs remain separate. Reports stay local. Share only the relevant crash report after reviewing it.

Run the macOS tests against the helper in a built app.

```sh
/usr/bin/python3 tests/crash-monitor.py dist/Siliconium.app/Contents/Helpers/SiliconiumCrashMonitor
```

The suite uses temporary folders, sample Wine output and disposable processes. It checks fatal signals, fresh and reused game logs, split debugger output, privacy, duplicate handling and monitor shutdown. Normal exits, nonzero return codes, Stop, Force Quit, launcher errors, handled exceptions and old log entries must produce zero new crash reports. A crash without a fatal signal on a watched process or attributable Wine exception output can go unreported.

## CrossArch-Only DX12 Enforcement & Retained `native-wine` Payload Fixtures

All 9 Direct3D 12 Call of Duty launchers (`kit/iw-dx12.sh`, `kit/mw19.sh`, `kit/bo7-kronos.sh`, `kit/tools/iw8mod.sh`, `kit/tools/coldwar-crossarch.sh`, `kit/tools/bo6-crossarch.sh`, `kit/mw4.sh`) and SwiftUI settings enforce **Wine 12 ARM64 + Apple GPTK 4 + CrossArchitecture (`macOS 27+`)** exclusively (`tests/iw-dx12.sh`, `tests/mw19-crossarch.sh`, `tests/mw19-steam.sh`, `tests/bo7-shaders-framegen.sh`, and `tests/catalog.sh` verify deprecated `*_ENGINE=rosetta` handling and pre-27 / missing-CrossArch fail-closed gates). Set `export KIT="$PWD/dist/Siliconium.app/Contents/Resources/kit"` and run `python3 engine/native-wine-compat.py "$KIT"` and `bash tests/native-wine.sh` to keep the retained `kit/payload/bo7/native-wine/` module fixtures verified offline without touching player prefixes.

The pre-27 module reuses Wine's existing pipe and close-on-exec code. A weak import for pipe2 remains in the symbol table. The check disassembles the code to rule out calls. Regenerate only from the pinned input with `python3 engine/native-wine-compat.py kit --generate`. For a new Wine build, apply `kit/patches/wine-ntdll-pipe2.patch` in the source and review the verification step before updating the payload.

Run `bash tests/bo7-party.sh "$KIT"` to check Play, shutdown, log filtering, offline mode and opt-out with a fake launcher, `bash tests/crossarch-controllers.sh` to check unified CrossArch/DX12 controller environment setup, `winebus.so` SDL2 verification, Bash 3.2 trap safety and 16 GB VRAM clamps, and `bash tests/dx12-shared-libs.sh` to check the shared DX12 helper libraries (`dx12-common.sh`, `dx12-display.sh`, `crossarch-engine.sh`). For the bundled Wine 11 capture driver, run `clang -arch x86_64 -O2 -framework AudioToolbox tests/bo7-capture.c -o .build/bo7-capture` and `.build/bo7-capture "$KIT/payload/bo7/native-wine/x86_64-unix/winecoreaudio.so"`. The fixture depends on this driver's private layout. Review the indices and offsets before using it with another driver.

For release validation on macOS 15, 26 and 27, use isolated test prefixes and each launcher's staged loader, server and DLL path. Verify first-run Wine initialization, `cmd.exe /d /c ver`, `sc.exe query RpcSs`, a test registry import and readback. Record host OS separately from the selected module. Confirm each game reaches its menu on systems with the game installed.

## Black Ops II checks

Run `bash tests/bo2-cache.sh`, `bash tests/bo2-launch.sh` and `bash tests/bo2-preparation.sh` on macOS. Set `KIT="$PWD/dist/Siliconium.app/Contents/Resources/kit"` in the environment to exercise a built bundle. The tests use temporary caches and launch stubs. They do not start a game.

### BO2 pipeline regression

Compile the offscreen test with `i686-w64-mingw32-g++ -std=c++17 -O2 -static -o bo2-draws.exe tests/bo2-draws.cpp -ld3d11 -ld3dcompiler`. Use an isolated Wine prefix, the kit's 32-bit D3D11 renderer and a fresh temporary `DXMT_SHADER_CACHE_PATH` for each run. Check the effective DXMT config in the log. A stale Wine HKCU environment entry can override the shell. Do not clear existing player caches.

Use `DXMT_CONFIG='d3d11.asyncPipelineCompile=True;d3d11.deferPipelineBinds=True;d3d11.maxFrameLatency=1;'` for the positive case. Set `BO2_TEST_TEXTURE=1` to sample a texture with six draw paths. Leave it unset for direct draws only. Use a fresh `BO2_TEST_BLUE` value from 1 to 255 for each new set of shaders, alternating order with the control where only `deferPipelineBinds` is False. The test compares each pixel to its expected value on the first batch and 100 repeats. Exit 0 means all 2,424 checks passed. Exit 1 indicates missing or incorrect pixels. Exit 2 indicates a setup or D3D11 failure. A warm control can pass. The first readback includes compilation cost. This test does not measure gameplay FPS.

The 32-bit profile selects t6mp, t6zm, t6sp and t6sp-mod by executable name. For the shared Plutonium bootstrapper it also checks that the first argument is t6mp or t6zm. Check for `BO2 pipeline profile` in a BO2 launch log. Other Plutonium games must leave the profile inactive. `BO2_DEFER_BINDS=0` selects the prior async behavior for comparison. `BO2_ASYNC=0` keeps the original blocking path.

For gameplay, record the Mac, macOS, display refresh rate, HiDPI scale, game resolution, quality settings, client, mode and map. Keep foreground focus, player count, spawn, camera path, and background load consistent. Separate launch, loading, spawn, and movement. Compare a first visit against the same route a second time. Keep existing caches intact and label a run cold only if the relevant caches were empty. Test Plutonium Multiplayer and Zombies separately from Steam campaign, Multiplayer, and Zombies. Stop after a hang or display failure and preserve the logs before another launch.

For an instrumented run, use the Metal HUD variables below. Copy only consecutive in-map HUD rows from the game log in `logs/` into a separate file. Unified logs may redact the pairs. Run `python3 tests/bo2-frametimes.py gameplay.log --hz 144` with the actual refresh rate. The tool uses nearest-rank percentiles and computes each low as 1000 divided by the mean of the slowest fraction of frame intervals, rounded up to a whole frame. Counts over 1.5 refresh periods describe long intervals. They do not identify the cause. Record loading time, app CPU and memory, system GPU load, visible artifacts and input behavior separately.

Check **Settings → Shaders → Prepare a map** with one installed map. For Town, select **Zombies → Town (Survival)**. The corresponding CLI argument is `zm_transit:town:zstandard`. The plain `zm_transit` argument still selects TranZit. Check for the Town fastfile, connection, a nonzero Zombies server LUI checksum and cache activity. A normal match ending after the in-map wait is distinct from a failed connection. Confirm Steam stays open and record any overlapping download or verification. Background Steam status polling should resume when Siliconium is active.

The optional offline pass waits for first-use pipelines. Expect hitches during this pass. Time ordinary gameplay separately, with the user's usual background compilation setting. A successful preparation only covers views and effects shown during that visit. Inspect previously unseen areas during movement.

## Black Ops III with T7 Patch

1. Choose **T7 Patch** below **Clean Ops** during a Steam download. Expect **Finish installing Black Ops III** and no change to the previous selection. A shortcut requesting T7 should also stop before any patch download.
2. Once Steam finishes, select **T7 Patch** on a fresh install with no `players` or `LPC` directory. Press **Play**. Allow Steam to complete any pending first-time setup. Verify the patch version on the title screen and continue to the main menu. Check that a second launch leaves the running game and its DLLs alone.
3. Select **Play Offline** and start a solo Zombies map. Confirm that the first round starts and that movement, pause and resume work. End the game and quit from the main menu.
4. Check that Siliconium removed the three DLLs it installed, retained `t7patch.conf` and ignored any old crash dumps. Repeat with **Play** and a T7 shortcut. Check the version on screen after each launch.
5. Run `tests/t7patch.py` to replay Steam setup, a Windows fail-fast exit, an access violation, an ordinary quit and a new crash dump. Only a confirmed early crash after the game process exits can trigger a retry, at most once and with T7 still selected.

## Tools

- `MVKCACHE_FPS=1` (settings.conf): `[fps] avg / median / 1% low / worst` every 5 s in `logs/<game>-<mode>.log` for D3D9/DXVK games. OpenGL games (CoD1): Wine's `+fps` channel (`WINEDEBUG=-all,+fps`, set by launch.sh when `MVKCACHE_FPS` is on).
- `GAME_ARGS="+devmap <map>"` / `DISPLAY_MODE=0` / `WINEDEBUG=…` in the environment of `launch.sh` reach the game (`launch.sh steam <id>-<part>`).
- Direct3D 11 games (DXMT: BO2, Ghosts, AW, BO3): `MTL_HUD_ENABLED=1` + `MTL_HUD_LOG_ENABLED=1` in settings.conf (quit the app first: it rewrites settings.conf from its memory). Apple's HUD then logs `metal-HUD: <frame>,<mem>,<mem>,<interval ms>,<GPU ms>,…` (one pair per frame) to the unified log; read it after the run with `log show --start "<time>" --predicate 'eventMessage CONTAINS "metal-HUD"'` (the process is the exe's name when the app starts the game, `wine` when a shell does). The HUD is visible on screen while on. Physical display mode changes: `log show --predicate 'process == "WindowServer" AND eventMessage CONTAINS "set digital mode"'`.
- GPU and per-thread CPU: `ioreg -r -d 1 -c IOAccelerator` ("Device Utilization %") + `ps -M`.
- CPU profile: `sample <game pid> 3 -file out.txt`. Pick the process whose `ps -o comm=` ends in the game's exe (not `start.exe`, not `iw6-focus`). Windows-side frames are unnamed; the unix-side libraries (opengl32.so, GLEngine, AppleMetalOpenGLRenderer, winevulkan, libMoltenVK) are named.
- Window state: `CGWindowListCopyWindowInfo` (owner, layer, on-screen, bounds). Layer 2147483630 + shield windows = display captured; `NSWorkspace.frontmostApplication` needs a run loop to be current.
- Win32 window state from the Mac side: a tiny EnumWindows probe (IsWindowVisible / IsIconic / GetWindowPlacement / GetForegroundWindow, filtered by the game's exe) run in the game's prefix with the same `WINEMSYNC=1` as the running wineserver (without it Wine exits 1 silently). WWII's black screen after Cmd+Tab was its window iconic at -32000,-32000; after the restore it was not the foreground window until `SetForegroundWindow`.
- WWII checks: campaign load = Resume on MISSION SELECT → first frame of play with GPU load (Metal HUD log), ~112 s on an M1 Pro for the first mission (~157 s with `WW2_PRELOAD=1`); `players2/user_config.cfg` must read `seta r_preloadShaders "0"` after a start. Minimized window: minimize the game's window (or switch apps while a mission or match loads), make the game the active app again: the log shows "restored the game window in Wine" and the window is back at 0,0 with the picture moving (EnumWindows probe above: `iconic=0`). A window that only moved off screen (-16000) is moved back instead.
- WWII multiplayer checks: after a start, `players2/user_config_mp.cfg` reads `seta com_maxfps "<display Hz>"` and the game's command line has no `com_maxfps`. Online (a private custom match, never a public one), Steam's prefix has `system32\wininet.dll` = `payload/steam/wwii-wininet.dll` and `system32\wininet_wine.dll` = the engine's `lib/wine/x86_64-windows/wininet.dll`, `HKCU\Software\Wine\AppDefaults\s2_mp64_ship.exe\DllOverrides` has `wininet`=`native` (`builtin` with `WW2_NETSTATE=0`), and the match runs at the GPU's pace (frame time median ~15 ms on an M1 Pro, not 27 ms). Build: `x86_64-w64-mingw32-gcc -shared -O2 -s -nostdlib -Wl,--entry,DllMain -o wwii-wininet.dll tools/wininet-netstate.c tools/wininet-netstate.def -lkernel32`; regenerate the `.def` from the engine's `wininet.dll` export table when the engine changes (named exports forwarded to `wininet_wine`, same ordinals; the four `InternetGetConnectedState*` names implemented). Other programs in the prefix keep Wine's built-in wininet (built-in first ignores the file in system32).
- Steam's launch questions: `logs/console_log.txt` in Steam's folder (`ExecuteSteamURL`, `waiting for user response to ShowLaunchOption / ShowGameArgs`).
- Focus/window events: `WINEDEBUG=-all,+event,+macdrv,+win` (APP_ACTIVATED/DEACTIVATED, ShowWindow, SetForegroundWindow).
- Q3 console log: `+set logfile 2` → `main/console.log` (CoD2) / `Main/console.log` (CoD1).
- DXVK shaders: `DXVK_SHADER_DUMP_PATH=Z:<folder>` dumps `.dxso`/`.spv`; check with `spirv-dis` / `spirv-cross --msl --msl-argument-buffers` (Homebrew).
- Methodology for the published games (cold caches etc.): `docs/OPTIMIZATION-NOTES.md`.
- Battle.net section: `kit/battlenet.sh status|library|state bo4` (no window). Battle.net's own logs are in `prefix-battlenet/drive_c/users/crossover/AppData/Local/Battle.net/Logs` (`battle.net-<UTC time>.log`, a new one per start; a sign-in writes `[BNLogin] … Logged into Battle.net successfully.`; `libcef-*.log` for its web view); its standard output (and Chromium's errors) in `logs/battlenet.log`; the game start in `logs/battlenet-<id>.log`. Installed games: `python3 -I kit/tools/battlenet-products.py [--dump] <prefix-battlenet>/drive_c/ProgramData/Battle.net/Agent/product.db`. A crash of one of its processes: `WINEDEBUG=-all,+loaddll,+seh` on `battlenet.sh start` gives the faulting address and every module's load address (Wine's crash dialog is off in that prefix and winedbg's backtrace does not reach the log).

## Building our binaries

- **32-bit DXVK** (`payload/i386-windows/d3d9.dll`, and `payload/steam/cod2-d3d9.dll`): base = CrossOver 26.3 sources `sources/dxvk` + `src/dxvk/dxvk_pipecompiler.{cpp,h}` from Gcenx DXVK-macOS commit `9c00fdf9` ("[dxvk] async"); then `patches/dxvk-d3d9.patch` applies cleanly (`patch -p1`). Build: `CXXFLAGS="-include cstdint" meson setup build32 --cross-file build-win32.txt --buildtype release` (no `b_ndebug`: the payload keeps libstdc++ assertions), `ninja -C build32 src/d3d9/d3d9.dll`, `i686-w64-mingw32-strip`. Verified: same size (3 358 720) and strings as the payload. For the engine copy write `"Wine builtin DLL\0"` at offset 64; a **native** copy must not carry that mark. CoD2's variant: also `patches/dxvk-d3d9-sm1-samplers.patch`.
- **64-bit DXVK** (`payload/dxvk64/d3d9.dll`): Gcenx DXVK-macOS 1.10.3-20230507 + `dxvk-d3d9-x64.patch` + `dxvk-x64-async2.patch`; `meson setup build64 --cross-file build-win64.txt --buildtype release -Db_ndebug=true`, `ninja -C build64 src/d3d9/d3d9.dll`, strip. x64 DXVK knows only async 1 and (with our patch) 2.
- **DXMT i386 BO2 renderer** uses 3Shain/dxmt v0.80 at 589adb7 with submodules. Apply the v0.80 patches in order with `patch -p1` for async-pipeline, render-targets, msaa-clamp, command-msl31, airconv-ts-workloads, low-latency-present and defer-pipeline-binds. Use the PE build below with build-win32.txt and i686-w64-mingw32 tools. Strip d3d11.dll and apply Wine's builtin DLL marker. Only ship the 32-bit d3d11.dll from this variant. The Unix translator, Winemetal ABI, DXGI and shader cache keys are unchanged. The local build linked against the shipped winemetal.dll exports using dlltool and reused the existing dxmt_command.metallib (SHA-256 `057463548dc89b5ba83f0de372a19b197df81dc31cd50fa25defab06324427fb`). Test the resulting DLL with the original winemetal.dll and dxgi.dll.
- **DXMT x64 PE side** (`payload/dxmt/x86_64-windows/d3d11.dll`, and `payload/steam/aw-d3d11.dll`): github 3Shain/dxmt tag `v0.80` (589adb7) + `git submodule update --init --recursive`; `patch -p1` in this order: `dxmt-async-pipeline`, `dxmt-render-targets`, `dxmt-command-msl31`, `dxmt-msaa-clamp` (`-v0.80.patch`); AW's variant also `dxmt-mesh-no-ps-v0.80.patch`. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` (Xcode with the Metal toolchain), `meson setup build64 --cross-file build-win64.txt --buildtype release -Dnative_llvm_path=<any dir with include/ and lib/> -Dwine_install_path=<DXMT CI's wine v8.16-3shain>` (only to configure: the unix side and airconv are not built), `ninja -C build64 src/d3d11/d3d11.dll` (Homebrew mingw-w64, GCC 16.2.0), `x86_64-w64-mingw32-strip`. Verified: same size (3 723 264) and identical code to the payload (disassembly differs only in addresses into `.data`, which is 0x80 bytes smaller because the embedded Metal library was compiled by Metal 32023.864 instead of 32023.922). The native AW copy keeps the DOS stub (no builtin mark). - **DXMT unix side** (`winemetal.so` with airconv): LLVM `llvmorg-15.0.7` built with DXMT CI's flags (`-DCMAKE_OSX_ARCHITECTURES=x86_64 -DLLVM_HOST_TRIPLE=x86_64-apple-darwin -DLLVM_ENABLE_ASSERTIONS=On -DLLVM_ENABLE_ZSTD=Off -DCMAKE_BUILD_TYPE=Release -DLLVM_TARGETS_TO_BUILD="" -DLLVM_BUILD_TOOLS=Off`, plus `-DCMAKE_POLICY_VERSION_MINIMUM=3.5` for CMake 4), then `meson setup … -Dnative_llvm_path=<llvm install> -Dwine_install_path=<wine v8.16-3shain>`, `ninja src/winemetal/unix/winemetal.so`, `strip -x`. Check: an unchanged v0.80 build has the same linkage, minos and all 40 DXMT/Wine interface exports as the release's winemetal.so (only LLVM/libc++ internals differ). The engine's copy is re-signed by install-engine, so compare the PE `winemetal.dll` to pair builds. `launch.sh` runs Advanced Warfare from a clone of the engine's `lib/wine` with its own translator (`kit/payload/steam/aw-winemetal.so` = v0.80 + `dxmt-airconv-ts-workloads-v0.80.patch`; `AW_DXMT_DIR=<dir>` for a whole build under test; `SIL_DXMT_SO=<winemetal.so> SIL_DXMT_CACHE=<absolute dir>` for any Steam D3D11 game). A translator change needs its own `DXMT_SHADER_CACHE_PATH` (DXMT keys translations by shader and variant only). GPU faults with no address: create command buffers with `MTLCommandBufferErrorOptionEncoderExecutionStatus` and label encoders / insert debug signposts in `winemetal_unix.c`; the error's `MTLCommandBufferEncoderInfoErrorKey` then lists each encoder's state (how the AW tessellation overflow was found).
- **Black Ops III Mod Tools' Direct3D 11** (`payload/bo3-modtools/d3d11.dll`, Radiant only): the DXMT x64 PE build above (same tag, same four patches in the same order) plus `dxmt-discard-flush-v0.80.patch` last; same `meson setup` / `ninja -C build64 src/d3d11/d3d11.dll` / strip (3 723 264 bytes). The patch adds `d3d11.discardRenamesPerFlush` (0 = off) and turns it on (1024) by DXMT's own app profile for `Radiant_modtools.exe` only. Check after a change: Radiant's Light step (`-ledSilent … P:/map_source/mp/<map>.map`) under a memory watchdog keeps a flat footprint; with the engine's DXMT it grows by 250-400 MB/s once "Probes...." starts. Diagnosis counters used to find it (Map types, renames, commits, draws, caller stack): private notes. The other Mod Tools files: `msvcr110.dll` from `tools/msvcr110-forward.c` + `.def` (also serializes the Concurrency Runtime's `FlushProcessWriteBuffers`), `embree64r.dll` from `tools/embree-forward.c` + `.def` (forwards to Steam's Embree, copied beside it as `embree64r_steam.dll`; working `SetThreadIdealProcessorEx`), both `x86_64-w64-mingw32-gcc -shared -O2 -s -nostdlib -Wl,--entry,DllMain -o <dll> <c> <def> -lkernel32`; `windowscodecs.dll` = Wine's with `patches/wine-windowscodecs-64bpprgba.patch`. `msvcr110-x86.dll` (the asset database's 32-bit tray, installed by the kit as Steam's prefix `syswow64\msvcr110.dll`) = the same `msvcr110-forward.c` built 32-bit: `i686-w64-mingw32-gcc -shared -O2 -s -nostdlib -Wl,--entry,_DllMain@12 -o msvcr110-x86.dll msvcr110-forward.c msvcr110-forward-x86.def -lkernel32` (the x86 `.def` = every export of Microsoft's 32-bit msvcr110, same ordinals). Check after a change to either: Radiant's Light step headless finishes ("All Probes Done", "Export Done") several runs in a row and Radiant then exits by itself with exit code 0; no "GdtDBTray.0.tmp has encountered a serious problem" window, and `bin\GdtDbTray.log` ends with "… gdtDb.exe /verbose /update] (…) - Process terminated" without "ReadDirectoryChangesW failed" lines.
- Advanced Warfare on DXVK instead of DXMT (development only): `AW_D3D=dxvk AW_DXVK_DIR=<folder with a 64-bit DXVK d3d11.dll and dxgi.dll>` makes them native for AW's exe from `prefix-steam/drive_c/windows/system32` (Gcenx DXVK-macOS 1.10.3-20230507 creates a feature level 11_0 device; MoltenVK then fails on AW's tessellation control shaders). A normal AW start removes the dxgi override again. `<GAME>_TESS_FACTOR=4..64` passes `d3d11.maxTessFactor` to DXMT builds that read it (upstream ef11653; none shipped).
- GPU profile without the screen or root: `xcrun xctrace record --instrument 'Metal Application' --instrument 'GPU' --instrument 'Metal GPU Counters' --attach <pid> --time-limit 4s` (Xcode's developer dir), then `xctrace export --xpath '/trace-toc/run[@number="1"]/data/table[@schema="metal-shader-profiler-intervals"]'`: GPU time per shader under DXMT's function names, limiter counters every 10 µs (`gpu-counter-value`), and `displayed-surfaces-interval` (direct-to-display or not, and why). The Metal HUD log can share lines with other output: keep only lines that start with a timestamp.
- `SIL_DXMT_SO=<winemetal.so> SIL_DXMT_CACHE=<absolute folder>` (development only): a Steam Library Direct3D 11 game runs from a clone of the engine with that DXMT translator and that translated-shader database.
- Metal debugging that worked: `MTL_SHADER_VALIDATION=1` (default fail mode zerofill: the game keeps running and every invalid access is logged; `MTL_SHADER_VALIDATION_THREADGROUP_MEMORY=0` keeps mesh shaders running), translated shaders from DXMT's cache (`shaders_*.db`, table `cache_18`: metallib → AIR bitcode → Homebrew `llvm-dis`), GPU faults in the kernel log via `/usr/bin/log` (zsh's `log` builtin hides it).
- **Wine modules** (`winemac.so`, `ntdll.so`, `winecoreaudio.so`, `winebus.so`): CrossOver 26.3.0 sources configured as `install-engine`'s engine; apply the full canonical patch series in `engine/wine-patches.sh` (including `winemac-borderless-direct-display`, `winemac-displays-changed-dedup`, and `winemac-cmdtab-focus-preserve` for `winemac.so`, `coreaudio-external-output` for `winecoreaudio.so`, and opt-in `BO_QOS` + `0x014c` `x87_sidecar_exec` guard in `wine-ntdll.patch` for `ntdll.so`). `MACOSX_DEPLOYMENT_TARGET=14.0 make dlls/<x>/<x>.so`, `strip -S`, `codesign -fs -`, add the previous shipped payload SHA-256 to BOTH `kit/launch.sh` (`install_own_engine_module`) AND `kit/bo3-modtools.sh` (`mt_sync_module`), and pass `bash tests/classic-binaries.sh`, `bash tests/classic-audio.sh`, `bash tests/bo3-audio.sh`, and `bash tests/wine-patches.sh <crossover-sources-26.3.0.tar.gz>`. Build deps (Homebrew): bison flex freetype sdl2 gnutls vulkan-headers mingw-w64 meson ninja.
- **Battle.net's Wine modules** (`payload/battlenet/ntdll.so`, `win32u.so`; used only by Battle.net's engine clone): in an APFS clone of the configured CrossOver 26.3 tree, apply `patches/wine-ntdll*.patch`, then `patches/battlenet/wine-ntdll-rosetta-privileged.patch`, `wine-ntdll-game-bundle.patch` (made on top of the previous ones: its context includes the x87 sidecar call) and `wine-win32u-memory-size.patch`; `MACOSX_DEPLOYMENT_TARGET=14.0 make dlls/ntdll/ntdll.so dlls/win32u/win32u.so` (without it the modules require macOS 15.5), `strip -S`; Siliconium signs them when it makes the clone. With the Xcode command line tools of macOS 15+, Wine's configure reads library names from `otool -L` output it no longer parses: in `include/config.h` set `SONAME_LIBFREETYPE "@rpath/libfreetype.6.dylib"` and `SONAME_LIBVULKAN "@rpath/libvulkan.1.dylib"`, and build with `make … "LDFLAGS=<the Makefile's LDFLAGS> -Wl,-rpath,@loader_path/../../../lib64"` (a Makefile edit is lost: make regenerates it). Check: `strings -a win32u.so | grep @rpath/lib` shows both names and `otool -l` lists the `../../../lib64` rpath, as in the engine's own modules (without them Battle.net finds no fonts and quits, and console programs crash dividing by zero). Note: both `patches/wine-ntdll.patch` and the engine's shipped `ntdll.so` are now aligned on strictly opt-in `BO_QOS` (`e && *e == '1'`) and the `0x014c` `x87_sidecar_exec` guard, enforced permanently by `tests/classic-binaries.sh`. Check the game bundle without a game: in Battle.net's prefix, `SIL_GAME_EXES=x.exe` and a program started by another (`wine cmd /c start "" x.exe`): its executable is `<Wine's temp folder>/winetemp-…/x.exe.app/Contents/MacOS/x.exe` (`lsof -p <pid> -Fn`), its command name stays `x.exe`, and other programs still run from Wine's links.
- Battle.net development switches (settings.conf): `BNET_ENGINE=<engine folder>` (Battle.net and its games on an engine under test), `BNET_WINEDEBUG=<channels>` (a Wine trace of Battle.net and its game in `logs/battlenet.log`), `GAME_MODE=0` (no app bundle, as for every game).
- **GLDirect** (`payload/steam/cod1-gl/opengl32.dll`, Call of Duty on Steam): github MrRendroc/gldirect commit `69ed709` + `git apply patches/gldirect-cod1.patch`. Homebrew mingw-w64 (GCC 16.2), `i686-w64-mingw32-gcc -O2 -msse2 -mfpmath=sse -march=pentium4 -fno-strict-aliasing -fcommon -w -std=gnu89 -fms-extensions -include src/mingw_compat.h`, defines `WIN32 NDEBUG _WINDOWS _USRDLL _WIN32 MESA_MINWARN __WIN32__ NO_LICENSE BUILD_GL32`, include dirs `src mesa/include mesa/src/mesa/{main,glapi,,x86,math}`; sources = the Release|Win32 file list of `gld9.vcxproj` + `MesaLib.vcxproj`, plus `src/gld_prof.c`. Link: `-shared … opengl32.def -static-libgcc -Wl,--enable-stdcall-fixup -Wl,--kill-at -Wl,--image-base=0x6aac0000 -ld3d9 -ld3dx9_43 -ldxguid -lwinmm -lgdi32 -luser32 -ladvapi32` (mingw's automatic image base depends on the output path). Check: with that image base, `.text` and `.data` are identical to the payload; only the PE timestamp, checksum and the `__TIME__` string differ.
- **Release builds of the unix half** (`aw-winemetal.so`): build LLVM and DXMT under a neutral folder (for example a disk image mounted at `/Volumes/dxmt-build`), as DXMT's CI does under `/Users/runner/work`. LLVM's assertion messages and the Metal compiler keep absolute source paths (the Metal compiler ignores `-ffile-prefix-map`), so a build in a home or temporary folder carries that folder's path. Check before shipping: `strings -a <file> | grep -E '/Users/|/private/'` lists only neutral paths.
- **Display rule without a game**: `kit/tools/displaymode plan [W H]` and `displaymode info` (with `SIL_KEEP_UNSCALED=0|1|2` as launch.sh passes for `KEEP_HIDPI`) print what a hold would do on the display as it is (no switch); a hold that keeps the mode can be checked with `SIL_HOME=<scratch> displaymode W H <pid of a short sleep>` (it only switches in the `1x` case). The app's Display sheet parses `info`.
- **Helpers**: `tools/iw6-restore.c`, `tools/dialog-guard.c` with `zig cc -target x86_64-windows-gnu` / `x86-windows-gnu`; `tools/pad-mapper.c` with `i686-w64-mingw32-gcc -std=c11 -O2 -Wall -Wextra -static -s -mwindows -Wl,--no-insert-timestamp -o kit/payload/steam/pad-mapper.exe kit/tools/pad-mapper.c -luser32 -lwinmm`; `tools/iw6-focus.swift` with `swiftc -target arm64-apple-macos14.0` + `codesign`. `tools/mvkcache.c` (the engine's `libMoltenVK.dylib`): `clang -arch x86_64 -O2 -dynamiclib -mmacosx-version-min=14.0 -install_name @rpath/libMoltenVK.dylib -Wl,-rpath,@loader_path -Wl,-reexport_library,<x86_64 slice of libMoltenVK.real.dylib> tools/mvkcache.c` + `codesign -fs -` (this reproduces the 1.0.0 payload's code exactly); when it changes, add the old payload's digest and the engine's re-signed copy's to `install_own_moltenvk` in launch.sh. Check it without a game: a headless program that loads it, creates a device (no surface) and compute pipelines from several threads with `MVKCACHE_FILE` on a copy of a shard set and `MTLSetShaderCachePath` on an empty folder (cold): the first pipeline must return in milliseconds, `MVKCACHE_LOG=1` shows each shard ready, `vkDestroyDevice` during the read waits for it.
- **x87-bundle** (`payload/x87/x87-bundle`, in front of x87sidecar for the Game Mode bundle): `clang -O2 -arch arm64 -mmacosx-version-min=14.0 -o kit/payload/x87/x87-bundle kit/tools/x87-bundle.c`, then `codesign -s - kit/payload/x87/x87-bundle`. Check after a change: a Plutonium game with `X87_LOGS=1` logs "starting … under …/x87-bundle" and "x87: acceleration on", and `ps -o command= -p <game pid>` shows the "Siliconium Game.app" loader.
- **Restore helper resident mode**: `iw6-restore.exe --wait [program]` restores the game's window once per line read on its standard input and answers `1` (restored) or `0`, and exits at end of input (iw6-focus keeps one running from the game's start). Check: back from Cmd-Tab the game's log shows "restored the game window in Wine" and the picture is back within about a second.

## Verified results

See COMPATIBILITY.md (per game) and KNOWN_ISSUES.md (open problems with their evidence).

## Offline launcher and engine checks

Build with `bash build-app.sh`. If the default Command Line Tools SDK cannot
load SwiftUI macros, select a compatible installed SDK just for these commands.
The release build was checked with `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk`
exported in the build shell. Keep the deployment target at macOS 15.

Run from the project root on Apple Silicon. The BO3 test requires Rosetta
and uses a synthetic Intel child inside a temporary directory. The test
suite below does not open Steam, a real Wine prefix or a game.

```bash
export KIT="$PWD/dist/Siliconium.app/Contents/Resources/kit"
codesign --verify --strict --deep dist/Siliconium.app
/usr/bin/python3 -B tests/library.py -v
bash tests/steam-first-run.sh
bash tests/cod1-modes.sh
bash tests/plutonium-setup.sh
bash tests/plutonium-update.sh
/usr/bin/python3 -B tests/setup-note.py
bash tests/catalog.sh
swift tests/discord-presence.swift
/usr/bin/python3 -B tests/welcome.py
bash tests/engine-install.sh
bash tests/native-wine.sh
bash tests/crossarch-controllers.sh
bash tests/crossarch-shared-base.sh
bash tests/dx12-shared-libs.sh
bash tests/bo6-profile.sh
bash tests/bo6-launch.sh
bash tests/bo6-depot.sh
bash tests/bo6-t10-detect.sh
bash tests/bo6-shim.sh
bash tests/dx12-direct-scanout.sh
bash tests/dx12-metal4-opt.sh
bash tests/dx12-reflex-sleep.sh
bash tests/dx12-reflex-jit-unit.sh
bash tests/mw4-msync.sh
bash tests/iw-dx12.sh
bash tests/iw8mod.sh
bash tests/iw8-cleanup.sh
bash tests/storage-cleanup.sh
bash tests/steam-logout.sh
bash tests/mwr-parity.sh
bash tests/variant-parity.sh
bash tests/classic-binaries.sh
bash tests/classic-audio.sh
bash tests/bo3-audio.sh
bash tests/audio-output-ui.sh
bash tests/mtld3d-cmdtab.sh
bash tests/dxmt-cmdtab.sh
bash tests/uninstall-matrix.sh
bash tests/path-and-drives.sh
/usr/bin/python3 -IB tests/t7patch.py
/usr/bin/python3 -B tests/bo3-host.py "$KIT/payload/bo3/1 - Install/BO3MacFix"
/usr/bin/python3 -B tests/architecture.py dist/Siliconium.app
/usr/bin/python3 -B tests/steam-minimize.py
tmp=$(mktemp -d)
swiftc app/Sources/Siliconium/ProcessOutput.swift tests/process-output.swift -o "$tmp/check"
"$tmp/check"
```

What the newer offline regression suites cover (all isolated in temporary directories with stubbed commands; never touching real `$HOME`, `/Volumes`, `/Applications/`, Steam libraries, or running games):

- `tests/crossarch-controllers.sh`: unified DX12/CrossArch controller environment (`kit/tools/crossarch-controllers.sh`), `winebus.so` SDL2 verification, Bash 3.2 trap/sync safety, and 16 GB VRAM clamps.
- `tests/dx12-shared-libs.sh`: unit tests for the shared DX12 Bash helper libraries (`kit/tools/dx12-common.sh`, `kit/tools/dx12-display.sh`, `kit/tools/crossarch-engine.sh`), covering settings CRLF/EOF/env precedence, Apple Silicon tier detection, subshell atomic module sync, HiDPI-first display restore, and `shlock`/`engine-swap`/`wineserver` handling.
- `tests/mwr-parity.sh`: Own MWR SP, Steam MWR SP/MP, and Horizon MW config/shader parity, `MWR_PRELOAD` (unset / `0` / `1`), `BO2_ASYNC`/`BO2_FRAME_PACING` inheritance, `STEAM_MWR_*` isolation, `DXMT_LATENCY_FIX=0` cache guards, and engine payload SHA-256 allowlists.
- `tests/variant-parity.sh`: 7-part multi-variant parity suite covering Battle.net vs. Your Own Game Files MW2 Remastered (`bnet_cfg_batch`, `MW2R_PRELOAD`, `r_mode`, `bnet_h2_args`), Steam/Own BO2, Ghosts, AW, WWII, BO3/BOIII/Mod Tools, IW/IW7-Mod, Horizon MW, CoD 1/UO (`CoDUOMP.exe` stick support), CoD 2, CoD 4/`iw3spmod`, WaW, MW2, BO1, and MW3.
- `tests/classic-binaries.sh`: permanent binary-invariant gate for `kit/payload/x86_64-unix/{ntdll,winemac,winecoreaudio,winebus}.so`, `kit/payload/battlenet/ntdll.so`, `kit/payload/i386-windows/dsound.dll`, and `kit/payload/iw6/iw6-focus`, verifying disassembly/symbols for `ntdll.so` opt-in `BO_QOS`, `0x014c` `x87_sidecar_exec` guard, and Rosetta 2 hot-pages (`_rosetta_init_hot_pages` / `_rosetta_clear_hot_pages` / `SIL_ROSETTA_HOT_PAGES`), `winemac.so` `DISPLAYS_CHANGED` dedup + queue coalescing + deferred latency-critical drop + console-helper `Accessory` policy + pre-hide Cmd+Tab target-focus preservation, `iw6-focus` target-focus preservation, strict codesigning, `minos`, zero STABS/`$HOME/` leaks, and SHA-256 allowlist coverage.
- `tests/classic-audio.sh`: behavioral audio & upgrade-allowlist regression suite covering `WAW_XAUDIO=1|0` across Plutonium T4, `plutonium:online`, Steam WaW, and Own Files WaW (ensuring BO1/BO2/MW3 Plutonium launches never delete `xaudio2_0=native`), `WAW_PERF_TUNE=0|1`, `BO1_XAUDIO=1|0`, `DSOUND_SSE=1|0`, `winemac.so`/`ntdll.so` SHA-256 allowlists in `kit/launch.sh` and `kit/bo3-modtools.sh`, and `__CX_UNIX_*` diagnostic opt-out propagation.
- `tests/bo3-audio.sh`: Black Ops III external CoreAudio output routing & isolation suite covering `winecoreaudio.so` binary symbols/imports/allowlist parity, UID-safe `settings.conf` parsing (`#`, spaces, `:`, `,`, `=`, quotes, backslashes), `__CX_UNIX_SIL_AUDIO_*` mirroring and stale `DefaultOutput`/`DefaultVoiceOutput` deletion across BO3 Steam, BO3 EZZ (BOIII), and BO3 Mod Tools (`bo3-modtools.sh`), plus non-BO3 isolation cleanup.
- `tests/audio-output-ui.sh`: SwiftUI & CoreAudio output-selection test suite (`tests/audio-output-ui.swift`) verifying name/UID sanitization, transport classification, automatic/pinned/disconnected-fallback state resolution, `Settings.load` / `readUTF8Value` CRLF/`\r\r\n` and raw-whitespace UID round-trips, live read-only CoreAudio HAL enumeration, and BO3 Steam / EZZ / `LogView` UI wiring.
- `tests/bo6-depot.sh`, `tests/bo6-t10-detect.sh`, `tests/bo6-profile.sh`, `tests/bo6-launch.sh`, `tests/bo6-shim.sh`: Black Ops 6 Steam AppID `4384550` DepotDownloader orchestrator, Smart Build Detection (`< 60 GB` Campaign-only preservation vs `>= 120 GB` / Steam exclusive user-supplied `t10-mod.exe`, `cod24-cod.exe`/`mp24-cod.exe` & `Randgrid.sys` parity, zero bundled `t10-mod.exe`), profile & launch isolation, and `libbo6-crossarch-arm64.dylib` Metal Reflex JIT v2 + `SIL_CROSSARCH_EXE` / `SIL_CROSSARCH_ABI` dynamic injection, `SIL_NTQIT_FAST`, `SIL_CROSSARCH_SYSCALL_FAST` (`_bo6_syscall_handler_tramp` + CHPE V2 `extract_pe_syscall_ssn()` native ARM64 & x64/ARM64EC redirect verification + non-faulting `safe_read`/`safe_write` + separate `g_bo6_orig_x86_resume`), `SIL_ASYNC_KEY_GUARD` (RW `__DATA` `patch_data_slot`), `65,536`-slot (`256 MB`) race-free `RWX_CACHE_SLOTS` `bo6_nt_protect_vm_c` (`g_rwx_mut_gen` + TLS `rwx_invalidate_range_ex` + ~5 ns `permission_tracker_query(..., 0U)` oracle), `activate_cocoa_app_main()` `[NSApp activate]` + `SIL_SP22_SPLASH_GATE` (`NtDelayExecution` `>= 10 ms` + `NtQueryInformationThread` pacing with `sp22_thread_exempt_from_gate()` + `NtUserGetForegroundWindow` startup guard), main-EXE-gated dual-mode 16 KB false-sharing tracking (`discover_main_exe_range()` `TEB->PEB->ImageBase` strict `<= 64 B` / `128`-hit main-EXE Arxan gate vs `FS_SLOTS=512` 64-bit per-256 B `dirty_mask`/`code_mask`/`vm_gen` DLL gate), O(1) `g_nonshadow_ranges[32]` pre-JIT cache, and unconditional 8-syscall VM lifecycle cache invalidation invariants (preserving Inv #13).
- `tests/dx12-metal4-opt.sh` & `tests/dx12-direct-scanout.sh`: ARM64 Metal 4 IR optimizer (`SIL_TARGET_MWIII` & opt-in `SIL_TARGET_MWII`, collision-safe `cod.exe` `SIL_REFLEX_APP=mwiii` vs `mwii` matching, `MWII_METAL4_OPT`/`MWIII_METAL4_OPT`, single-owner Hook 3/4 isolation across DYLD load orders + explicit overrides) and ARM64 Direct Scanout / CrossArch `winemac.so` Cmd+Tab swizzle (`MWII_DIRECT_SCANOUT*` / `MWIII_DIRECT_SCANOUT*`, `sp22-codCrashHandler.exe`/`CrashLogsGenerator.exe` helper exclusions, `execve` log dedup).
- `tests/iw-dx12.sh`: Modern Warfare II (Campaign `mwii-sp` / `mwii-play` + CLI `mwii-mp` with app UI locked to Campaign in `tests/catalog.sh`, outer wrapper auto-step-into, dual `Documents/{Call of Duty MWII,Call of Duty}/players` & `AppData/Local/Activision/{Call of Duty MWII,Call of Duty}/players`, `iw_prefix_wineserver_alive` + `iw_service_ready(..., fresh_server=1)` direct `sc.exe start` fast-path, `atvi-hrist_sr_offline` `hrist` driver detection + mandatory `MWII_CROSSARCH_DRV_HOST=1` + `"RelayInclude"=-` purge + `[-HKEY_CURRENT_USER\Software\Valve\Steam\ActiveProcess]`, `MWII_ARM64_CRT=0` native CRT default, `repair_only=1` `configs.user.ini` language safety, mismatched `.themida`-only `discord_game_sdk.dll` warning check, Arxan-safe `MWII_METAL4_OPT=0` + `D3DM_EXE_OVERRIDE=gotg.exe` + `MWII_D3DM_BOUNDS_CHECK=0` + `MWII_CROSSARCH_SYSCALL_FAST=0` + `MWII_CA_FS_PROMOTE=0` defaults, genuine `:0.0` `options.3.cod22.cst` pre-seed + 2-pass stale `:1.0`/`:0.1`/`:0.2`/`:2.0` dedup + `^Version:`-gated `.sil-mwii-tune-v5` + `.sil-mwii-firstboot.bak` + `AsyncCompute:0.0=false` + `MaxFpsOutOfFocus:0.0=60` + `RendererWorkerCount:0.0=5` + always-enforced `MWII_SAFETY_GUARDS=1`, `SteamOverlayDisableDX12=1`, `vulkan-1=;winevulkan=` + `MVK_CONFIG_LOG_LEVEL=0`, `libxess=`, `SIL_NTQIT_FAST`/`SIL_ASYNC_KEY_GUARD`/`SIL_CROSSARCH_RWX_ELIDE`/`SIL_CROSSARCH_ALIGN_JIT`/`SIL_SP22_SPLASH_GATE`, Arxan-safe `BO6_BINK_FIX=0` default), Modern Warfare III (dual Campaign `mwiii-sp` + MP/Zombies `mwiii-mp` + auto `mwiii-play`, outer wrapper auto-step-into, `Call of Duty MWIII` `doc_folder`, BO7-parity Metal 4 IR `MWIII-native-opt` + `SIL_IR_FLUSH_FRAG_NAN=1` + Apple7 `nan=0,0` + `SIL_IR_COHERENT_MASK=0x100` + `RGB32=0` with `MWIII_METAL4_OPT=0` fail-closed `gotg.exe` fallback, `.ov`/`.g<gptk>`/`.os<build>` cache isolation + `iw_prune_stale_metal_caches`, pure-AWK `.sil-mwiii-tune-v7` Launch-1 preseed + `.sil-mwiii-firstboot.bak` + `hw_sig` migration + `VirtualTexturingMemoryMode=Small` + `RendererWorkerCount=5` + always-enforced safety guards, `SteamOverlayDisableDX12=1`, `vulkan-1=;winevulkan=`/`libxess=`/ARM64X CRT, `SIL_NTQIT_FAST`/`SIL_CROSSARCH_SYSCALL_FAST`/`SIL_ASYNC_KEY_GUARD`, fast-pathed `atvi-sigrun_sr_offline` `iw_service_ready` `.sil-driver-path` scoping, `hdeyguxs3zaumvlgvybm2vyc` arg, Inv #13 single-Reflex CrossArch interposer on `sp23-cod.exe,cod23-cod.exe,cod.exe`, `MWIII_CROSSARCH_NOP=0` fallback, prefix-scoped crash-handler reaping), and Vanguard (100% Native Wine 12 ARM64 CrossArch + Metal 4 exclusively on macOS 27+ with CrossArch-only fail-closed gates and deprecated `VANGUARD_ENGINE=rosetta` ignored, `user32.GetSystemMetrics` relay isolation, `SIL_CROSSARCH_DRV_HOST=1` + `SIL_CROSSARCH_RWX_ELIDE=1` + `SIL_CROSSARCH_ALIGN_FAST=1` + `SIL_CROSSARCH_ALIGN_JIT=1`, pure-AWK `.sil-vanguard-tune-v3`, 3-entry-point `CODV/Call of Duty/Vanguard.exe` normalization preserving `../config.ini`, `geirdriful.sys` / `atvi-geirdriful` driver hosting, and `VanguardCrashHandler.exe` reaping) Own Files DX12 checks.
- `tests/iw8mod.sh` & `tests/iw8-cleanup.sh`: Warzone (IW8-Mod) user-supplied `version.dll` discovery (`<game_dir>/version.dll` and `$SIL_HOME/iw8mod/version.dll`, zero bundled client), `Bots.gsc`/`LUIRoot.lua` staging, and cleanup invariants.
- `tests/crossarch-shared-base.sh`: Shared CrossArch Wine 12 base deduplication suite (9 checks: single extraction into `cache/crossarch-base/<wine_version>-<overlay_sha12>/`, tarball-free reuse, `<10%` per-game engine footprint drop, byte-for-byte base immutability after MW19 `bspatch` + GPTK 4 staging, overlay `! -L` guard, concurrent `shlock` race + dead-PID reclaim, `.old` atomic recovery, legacy full-engine auto-migration preserving prefixes/saves, `uninstall.sh` sibling protection, and all 7 DX12 launchers wired).
- `tests/storage-cleanup.sh`: Smart Storage & Shader Cleanup suite (12 sections run in both `C` and `es_ES.UTF-8` locales with isolated `SIL_DARWIN_CACHE_DIR`/`SIL_DARWIN_TEMP_DIR` and `SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES=none`), covering allowlist/signature scanning, separate `part="engine"` vs `part="prefix"` classification (`--scope engines` preserving save prefixes and BO6/BO7 Steam QR auth), `lstat` non-double-counting and protection of `cache/crossarch-base`, bundled `SiliconiumCOD3` active-game guard + `cod3/metal-cache` / `cod3/engine-mc0`, external Steam `libraryfolders.vdf` resolution, `O_NOFOLLOW`/symlink rejection, atomic Trash moves, policy persistence, and LRU shader cap enforcement.
- `tests/plutonium-update.sh`: Direct Plutonium CDN manifest updater (`kit/tools/plutonium-update.py`), checking SHA-1/size verification, root-contained `yeet` cleanup, symlink-escape rejection, and user-file preservation.
- `tests/mtld3d-cmdtab.sh` and `tests/dxmt-cmdtab.sh`: `mtld3d v0.15.5` (DXSO float clamps, Cmd+Tab occlusion & premature-unhide guard, `-0.5 ms` VBlank guard, background shader pre-warming, Rosetta `dlopen`/ABI) and unified 9-patch DXMT v0.80 (`d3d11.dll` + `winemetal.so` occlusion guard).
- `tests/uninstall-matrix.sh`: full `kit/uninstall.sh` reset matrix (stubbed `wineserver`, `displaymode`, `pkill`, `getconf`, plus `SIL_TEST_MODE=1 SIL_STORAGE_TEST_ACTIVE_GAMES=none` for host live-game isolation), checking `bo2c` preservation of shared `campaign/` and `campaign/wineserver`, per-game classic (`waw`, `bo1`, `iw4`, `iw5`, `iw6`) and DX12 (`bo6`, `bo7`, `mw4`, `mw19`, `mwii`, `mwiii`, `vanguard`, `coldwar`, `iw8mod`) resets including `.t9-previous`/`.t9-recovered-*`, BO7 wineboot logs, preservation of `cache/bo7-crossarch-downloads` on single-game `bo7` reset, per-game shader sweeps (`sweep_game_shaders`), `all` cleanup of `prefix-iw6`/`battlenet` while keeping `cache/gptk4`, symlink guards, and user game/save preservation.
- `tests/path-and-drives.sh`: unit tests for `kit/tools/winpath.sh` (>80-char BO2 `.ipak` paths, BOIII Workshop `steamapps/` mapping & legacy migration, trailing dots/spaces), `kit/tools/external-drives.sh` (persistent drive letters, Volume UUID renames, stale/unplugged drive handling, non-destructive `libraryfolders.vdf` edits), and `kit/tools/steam-copy.sh` (APFS clone & symlink staging, client file carry-over, Time Machine xattr exclusion, interrupted-swap recovery, idle release/tidy).

Use `bash tests/wine-patches.sh path/to/crossover-sources-26.3.0.tar.gz`
with a local copy of the pinned source to verify the base series and the
isolated Steam experiment. The base engine build excludes the experiment.

## Open Steam regression

Only test while idle, outside a game session. Build the two passive window
probes with `swiftc tests/steam-windows.swift -o "$tmp/mac-probe"` and
`x86_64-w64-mingw32-gcc -O2 tests/steam-windows.c -o "$tmp/win-probe.exe"`.
Run the macOS probe and the Win32 probe under the Steam prefix's own Wine
loader for the same interval. Each takes a duration of 1–180 seconds.
The native log emits changes. Compare timestamps, process, window ID and
bounds across minimize, Dock restore and Exit. Check pixels, activation,
background activity and the Dock tile separately. A correct minimize must
leave no visible or clickable residual window. Check rapid restores, a
second Steam window, other Spaces, Stage Manager, and an ordinary Steam
game launch in a separate session. Stop if any unrelated window is affected.
