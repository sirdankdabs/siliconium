#!/usr/bin/env python3
"""
Siliconium: Smart Storage & Shader Cleanup engine.

Dynamically discovers and classifies verified Siliconium, Wine, D3DMetal,
MoltenVK, DXMT, mtld3d, and COD3 shader caches, prefixes, build caches,
logs, and temporary artifacts across macOS's per-user Darwin cache/temp
directories and SIL_HOME.

Safety invariants:
  - Zero hardcoded user paths; resolves DARWIN_USER_CACHE_DIR,
    DARWIN_USER_TEMP_DIR, and SIL_HOME dynamically (with SIL_DARWIN_CACHE_DIR
    and SIL_DARWIN_TEMP_DIR overrides for deterministic testing).
  - Never touches unrelated macOS system caches or third-party app caches.
  - Strict allowlist + signature matching on every Darwin cache/temp entry.
  - Refuses symlinks at every root, intermediate directory, and target.
  - Sandbox isolation: custom non-default SIL_HOME never touches the host
    user's real DARWIN_USER_CACHE_DIR/DARWIN_USER_TEMP_DIR unless explicitly
    pointed there via SIL_DARWIN_CACHE_DIR / SIL_DARWIN_TEMP_DIR or located
    inside SIL_HOME.
  - Active-game process guard: blocks/skips cleanup while a Siliconium game
    or downloader is actively running.
  - Preserves user-imported Apple GPTK 4 (cache/gptk4), shared CrossArch Wine
    runtime base (cache/crossarch-base), external-drives.conf,
    campaign/wineserver, BO3 identity keys, and game install folders (game
    install folders are NEVER touched unless explicitly opted in with double
    confirmation --include-game-files --confirm-game-files <game_id>).
"""
from __future__ import annotations

import argparse
import dataclasses
import errno
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from typing import Any, Dict, Iterable, List, Optional, Sequence, Set, Tuple

SCHEMA_VERSION = 1

# Policy defaults & allowed values
DEFAULT_AUTO_CLEAN_UNINSTALL = True
DEFAULT_AUTO_MAINTENANCE = False
DEFAULT_SHADER_CAP_GB = 8
DEFAULT_STALE_DAYS = 30
AUTO_RUN_MIN_INTERVAL_SEC = 12 * 3600

VALID_SHADER_CAPS_GB = (0, 4, 8, 16)
VALID_STALE_DAYS = (0, 14, 30, 60, 90)

POLICY_KEYS = {
    "STORAGE_AUTO_CLEAN_UNINSTALL",
    "STORAGE_AUTO_MAINTENANCE",
    "STORAGE_SHADER_CAP_GB",
    "STORAGE_STALE_DAYS",
    "STORAGE_LAST_AUTO_RUN",
}

# Active game & downloader executables (aligned with Model.swift:5317 + COD3/BO3/DepotDownloader)
ACTIVE_GAME_EXE_RE = re.compile(
    r"(?i)(?:^|[\\/\s\"'])("
    r"codsp\.exe|codmp\.exe|coduosp\.exe|coduomp\.exe|"
    r"cod2sp(_s)?\.exe|cod2mp_s\.exe|"
    r"iw3sp\.exe|iw3sp_mod\.exe|iw3mp\.exe|cod4x18_dedrun\.exe|"
    r"codwaw\.exe|codwawmp\.exe|t4mp\.exe|t4sp\.exe|"
    r"iw4sp\.exe|iw4mp\.exe|iw4x(-sp|-launcher)?\.exe|"
    r"blackops\.exe|blackopsmp\.exe|t5mp\.exe|t5sp\.exe|"
    r"iw5sp\.exe|iw5-mod\.exe|iw5mp\.exe|"
    r"t6sp\.exe|t6sp-mod\.exe|t6mp\.exe|t6zm\.exe|"
    r"iw6sp64_ship\.exe|iw6mp64_ship\.exe|iw6x\.exe|"
    r"s1_sp64_ship\.exe|s1_mp64_ship\.exe|s1x\.exe|"
    r"boiii(-[A-Za-z0-9._-]+)?\.exe|blackops3\.exe|modlauncher\.exe|radiant_modtools\.exe|"
    r"iw7_ship\.exe|iw7-mod\.exe|cb-launcher\.exe|"
    r"h1_sp64_ship\.exe|h1_mp64_ship\.exe|hmw-mod\.exe|hmw launcher\.exe|"
    r"s2_sp64_ship\.exe|s2_mp64_ship\.exe|"
    r"blackops4\.exe|mw2cr\.exe|h2_sp64_bnet_ship\.exe|h2-mod\.exe|"
    r"modernwarfare\.exe|game_dx12_ship_replay\.exe|iw8-mod\.exe|iw8x\.exe|blackopscoldwar\.exe|t9modmanager\.exe|"
    r"vanguard\.exe|sp22-cod\.exe|cod22-cod\.exe|sp23-cod\.exe|cod23-cod\.exe|"
    r"sp24-cod\.exe|cod-cod24\.exe|cod24-cod\.exe|mp24-cod\.exe|t10-mod\.exe|"
    r"kronoslauncher\.exe|cod25-cod\.exe|sp26-cod\.exe|"
    r"plutonium-launcher-win32\.exe|plutonium-bootstrapper-win32\.exe|"
    r"steam\.exe|battle\.net\.exe|battle\.net launcher\.exe|"
    r"CoDBlkOps3_Exe|DepotDownloader"
    r")(?:[\s\"']|$)"
)
ACTIVE_BUNDLE_RE = re.compile(
    r"(?:Siliconium Game\.app/Contents/MacOS/wine|"
    r"/cod3/native/[^/]+/Call of Duty 3\.app/Contents/MacOS/COD3|"
    r"/cod3/PCSX2\.app/Contents/MacOS/PCSX2|"
    r"/Contents/Helpers/SiliconiumCOD3)(?:\s|$)"
)


@dataclasses.dataclass(frozen=True)
class GameSpec:
    id: str
    title: str
    folder_keys: Tuple[str, ...]
    config_prefixes: Tuple[str, ...]
    steam_app_ids: Tuple[int, ...] = ()
    plutonium_key: Optional[str] = None
    battlenet: bool = False
    darwin_sil_prefixes: Tuple[str, ...] = ()
    dxmt_exes: Tuple[str, ...] = ()
    d3dm_exes: Tuple[str, ...] = ()
    sil_shader_caches: Tuple[str, ...] = ()
    sil_prefixes: Tuple[str, ...] = ()
    sil_engines: Tuple[str, ...] = ()
    sil_extra_runtime: Tuple[str, ...] = ()
    sil_build_caches: Tuple[str, ...] = ()
    log_prefixes: Tuple[str, ...] = ()
    apfs_copy_names: Tuple[str, ...] = ()


GAME_SPECS: Tuple[GameSpec, ...] = (
    GameSpec(
        id="cod1",
        title="Call of Duty (2003)",
        folder_keys=("OWN_COD1_DIR",),
        config_prefixes=("STEAM_COD1_", "OWN_COD1_", "COD1_"),
        steam_app_ids=(2620,),
        sil_shader_caches=("cache/own-cod1", "cache/steam-cod1"),
        sil_extra_runtime=("cod1plus",),
        log_prefixes=("cod1", "steam-cod1", "own-cod1"),
        apfs_copy_names=("cod1plus",),
    ),
    GameSpec(
        id="uo",
        title="Call of Duty: United Offensive",
        folder_keys=("OWN_UO_DIR",),
        config_prefixes=("STEAM_UO_", "OWN_UO_", "UO_"),
        steam_app_ids=(2640,),
        sil_shader_caches=("cache/own-uo", "cache/steam-uo"),
        log_prefixes=("uo", "steam-uo", "own-uo"),
    ),
    GameSpec(
        id="cod2",
        title="Call of Duty 2",
        folder_keys=("OWN_COD2_DIR",),
        config_prefixes=("STEAM_COD2_", "OWN_COD2_", "COD2_"),
        steam_app_ids=(2630,),
        sil_shader_caches=("cache/own-cod2", "cache/steam-cod2"),
        log_prefixes=("cod2", "steam-cod2", "own-cod2"),
    ),
    GameSpec(
        id="cod3",
        title="Call of Duty 3 (PS2)",
        folder_keys=("OWN_COD3_ISO",),
        config_prefixes=("COD3_", "OWN_COD3_"),
        sil_shader_caches=("cod3/metal-cache",),
        sil_prefixes=(
            "cod3/engine-mc0",
            "cod3/mc0",
            "cod3/savestates",
            "cod3/controls.conf",
            "cod3/native",
            "cod3/memcards",
            "cod3/sstates",
            "cod3/checkpoints",
        ),
        sil_engines=("cod3/PCSX2.app",),
        sil_build_caches=("cod3/build-cache",),
        log_prefixes=("cod3",),
    ),
    GameSpec(
        id="cod4",
        title="Call of Duty 4 (CoD4X)",
        folder_keys=("COD4X_DIR", "OWN_COD4_DIR"),
        config_prefixes=("COD4X_", "STEAM_COD4_", "OWN_COD4_", "COD4_"),
        steam_app_ids=(7940,),
        sil_shader_caches=("cache/own-cod4", "cache/steam-cod4", "cache/cod4x"),
        sil_extra_runtime=("cod4x",),
        log_prefixes=("cod4", "cod4x", "steam-cod4", "own-cod4"),
        apfs_copy_names=("cod4x",),
    ),
    GameSpec(
        id="waw",
        title="World at War",
        folder_keys=("WAW_DIR", "OWN_WAW_DIR"),
        config_prefixes=("WAW_", "STEAM_WAW_", "OWN_WAW_"),
        steam_app_ids=(10090,),
        plutonium_key="t4Path",
        sil_shader_caches=("cache/t4", "cache/own-waw", "cache/steam-waw"),
        log_prefixes=("waw", "t4", "steam-waw", "own-waw", "iw-pad-waw"),
    ),
    GameSpec(
        id="mw2",
        title="Modern Warfare 2 (IW4X)",
        folder_keys=("IW4_DIR", "OWN_MW2_DIR"),
        config_prefixes=("IW4_", "IW4X_", "STEAM_MW2_", "OWN_MW2_", "MW2_", "MW2E_"),
        steam_app_ids=(10180, 10190),
        sil_shader_caches=("cache/iw4", "cache/iw4x.dxvk-cache", "cache/own-mw2", "cache/steam-mw2", "mods/mw2enhanced/state/shadercache"),
        sil_engines=("cache/mw2e-dx12-engine",),
        log_prefixes=("iw4", "mw2", "steam-mw2", "own-mw2"),
    ),
    GameSpec(
        id="bo1",
        title="Black Ops",
        folder_keys=("BO1_DIR", "OWN_BO1_DIR"),
        config_prefixes=("BO1_", "STEAM_BO1_", "OWN_BO1_"),
        steam_app_ids=(42700, 42710),
        plutonium_key="t5Path",
        sil_shader_caches=("cache/bo1", "cache/bo1-mp", "cache/own-bo1", "cache/steam-bo1"),
        log_prefixes=("bo1", "t5", "steam-bo1", "own-bo1"),
    ),
    GameSpec(
        id="mw3",
        title="Modern Warfare 3 (IW5)",
        folder_keys=("IW5_DIR", "OWN_MW3_DIR"),
        config_prefixes=("IW5_", "STEAM_MW3_", "OWN_MW3_", "MW3_"),
        steam_app_ids=(42680, 42690),
        plutonium_key="iw5Path",
        sil_shader_caches=("cache/iw5", "cache/own-mw3", "cache/steam-mw3"),
        log_prefixes=("iw5", "mw3", "steam-mw3", "own-mw3"),
    ),
    GameSpec(
        id="bo2",
        title="Black Ops II",
        folder_keys=("BO2_DIR", "OWN_BO2_DIR", "BO2C_DIR"),
        config_prefixes=("BO2_", "BO2C_", "STEAM_BO2_", "OWN_BO2_"),
        steam_app_ids=(202970, 202990, 212910),
        plutonium_key="t6Path",
        dxmt_exes=(
            "plutonium-bootstrapper-win32.exe",
            "t6sp.exe",
            "t6sp-mod.exe",
            "t6mp.exe",
            "t6zm.exe",
        ),
        sil_shader_caches=("cache/own-bo2", "cache/steam-bo2"),
        sil_prefixes=("prefix-bo2c", "prefix-steamless"),
        log_prefixes=("bo2", "t6", "steam-bo2", "own-bo2"),
    ),
    GameSpec(
        id="ghosts",
        title="Call of Duty: Ghosts",
        folder_keys=("IW6_DIR", "IW6X_DIR", "OWN_GHOSTS_DIR"),
        config_prefixes=("IW6_", "IW6X_", "STEAM_GHOSTS_", "OWN_GHOSTS_", "GHOSTS_"),
        steam_app_ids=(209160, 209170),
        dxmt_exes=("iw6sp64_ship.exe", "iw6mp64_ship.exe", "iw6x.exe"),
        sil_shader_caches=("cache/own-ghosts", "cache/steam-ghosts", "cache/iw6"),
        sil_prefixes=("prefix-iw6",),
        log_prefixes=("iw6", "iw6x", "ghosts", "steam-ghosts", "own-ghosts"),
    ),
    GameSpec(
        id="aw",
        title="Advanced Warfare",
        folder_keys=("S1X_DIR", "OWN_AW_DIR"),
        config_prefixes=("AW_", "S1X_", "STEAM_AW_", "OWN_AW_"),
        steam_app_ids=(209650, 209660),
        dxmt_exes=("s1_sp64_ship.exe", "s1_mp64_ship.exe", "s1x.exe"),
        sil_shader_caches=("cache/own-aw", "cache/steam-aw"),
        sil_engines=("cache/aw-engine",),
        log_prefixes=("aw", "s1x", "steam-aw", "own-aw"),
    ),
    GameSpec(
        id="bo3",
        title="Black Ops III (BOIII)",
        folder_keys=("BOIII_DIR", "OWN_BO3_DIR"),
        config_prefixes=("BO3_", "BOIII_", "STEAM_BO3_", "OWN_BO3_", "STEAM_MOD_BO3"),
        steam_app_ids=(311210,),
        dxmt_exes=("BlackOps3.exe", "boiii.exe", "Radiant_modtools.exe", "modlauncher.exe"),
        sil_shader_caches=("cache/steam-bo3", "cache/own-bo3", "cache/boiii"),
        log_prefixes=("bo3", "boiii", "steam-bo3", "own-bo3"),
        apfs_copy_names=("bo3-modtools",),
    ),
    GameSpec(
        id="iw",
        title="Infinite Warfare (IW7-Mod)",
        folder_keys=("IW7MOD_DIR", "OWN_IW_DIR"),
        config_prefixes=("IW7MOD_", "STEAM_IW_", "OWN_IW_", "STEAM_MOD_IW"),
        steam_app_ids=(292730,),
        dxmt_exes=("iw7_ship.exe", "iw7-mod.exe"),
        sil_shader_caches=("cache/steam-iw", "cache/own-iw"),
        sil_extra_runtime=("mods/iw7mod", "iw7mod"),
        log_prefixes=("iw7", "steam-iw", "own-iw"),
        apfs_copy_names=("iw7mod",),
    ),
    GameSpec(
        id="mwr",
        title="Modern Warfare Remastered (Horizon MW)",
        folder_keys=("HMW_DIR", "OWN_MWR_DIR"),
        config_prefixes=("HMW_", "MWR_", "STEAM_MWR_", "OWN_MWR_"),
        steam_app_ids=(393080, 393100),
        dxmt_exes=("h1_sp64_ship.exe", "h1_mp64_ship.exe", "hmw-mod.exe"),
        sil_shader_caches=("cache/steam-mwr", "cache/own-mwr"),
        sil_extra_runtime=("mods/horizonmw", "horizonmw"),
        log_prefixes=("hmw", "horizonmw", "mwr", "steam-mwr", "own-mwr"),
        apfs_copy_names=("horizonmw",),
    ),
    GameSpec(
        id="wwii",
        title="Call of Duty: WWII",
        folder_keys=("OWN_WWII_DIR",),
        config_prefixes=("WW2_", "WWII_", "STEAM_WWII_", "OWN_WWII_"),
        steam_app_ids=(476600, 476620),
        dxmt_exes=("s2_sp64_ship.exe", "s2_mp64_ship.exe"),
        sil_shader_caches=("cache/steam-wwii", "cache/own-wwii"),
        log_prefixes=("wwii", "ww2", "steam-wwii", "own-wwii"),
    ),
    GameSpec(
        id="bo4",
        title="Black Ops 4",
        folder_keys=(),
        config_prefixes=("BO4_", "STEAM_MOD_BO4"),
        battlenet=True,
        dxmt_exes=("BlackOps4.exe",),
        sil_shader_caches=("cache/battlenet-bo4",),
        log_prefixes=("battlenet-bo4", "bo4"),
    ),
    GameSpec(
        id="mw2r",
        title="MW2 Campaign Remastered",
        folder_keys=("OWN_MW2R_DIR",),
        config_prefixes=("MW2R_", "H2MOD_", "OWN_MW2R_", "STEAM_MOD_MW2R"),
        battlenet=True,
        dxmt_exes=("MW2CR.exe", "h2_sp64_bnet_ship.exe", "h2-mod.exe"),
        sil_shader_caches=("cache/battlenet-mw2r", "cache/own-mw2r"),
        log_prefixes=("battlenet-mw2r", "mw2r", "own-mw2r"),
    ),
    GameSpec(
        id="mw19",
        title="Modern Warfare (2019)",
        folder_keys=("OWN_MW19_DIR",),
        config_prefixes=("MW19_", "STEAM_MW19_", "OWN_MW19_"),
        steam_app_ids=(2000950,),
        darwin_sil_prefixes=("io.siliconium.mw19.",),
        d3dm_exes=("ModernWarfare.exe",),
        sil_shader_caches=("cache/mw19-crossarch", "cache/mw19-native"),
        sil_prefixes=(
            "prefix-mw19-crossarch",
            "prefix-mw19-native",
            "prefix-mw19-steam-crossarch",
            "prefix-mw19-steam-native",
        ),
        sil_engines=("cache/mw19-crossarch-engine", "cache/mw19-native-engine"),
        log_prefixes=("mw19",),
    ),
    GameSpec(
        id="iw8mod",
        title="Modern Warfare (2019) (IW8-Mod)",
        folder_keys=("IW8MOD_DIR",),
        config_prefixes=("IW8MOD_",),
        darwin_sil_prefixes=(
            "io.siliconium.iw8mod.",
            "io.siliconium.iw8.",
            "io.siliconium.warzone.",
        ),
        sil_shader_caches=("cache/iw8-crossarch", "cache/iw8-gptk4", "cache/warzone-crossarch"),
        sil_prefixes=(
            "prefix-iw8",
            "prefix-iw8-144",
            "prefix-iw8-138",
            "prefix-iw8-crossarch",
            "prefix-iw8-crossarch-144",
            "prefix-iw8-crossarch-138",
            "prefix-warzone-steam-crossarch",
        ),
        sil_engines=(
            "cache/iw8-crossarch-engine",
            "cache/iw8-gptk4-engine",
            "cache/iw8-engine",
            "cache/warzone-crossarch-engine",
        ),
        log_prefixes=("iw8", "iw8mod", "warzone"),
    ),
    GameSpec(
        id="iw8x",
        title="Modern Warfare (2019) (IW8x)",
        folder_keys=("IW8X_DIR",),
        config_prefixes=("IW8X_",),
        darwin_sil_prefixes=("io.siliconium.iw8x.",),
        d3dm_exes=("game_dx12_ship_replay.exe",),
        sil_shader_caches=("cache/iw8x-crossarch",),
        sil_prefixes=("prefix-iw8x-crossarch",),
        sil_engines=("cache/iw8x-crossarch-engine",),
        sil_extra_runtime=("iw8x",),
        log_prefixes=("iw8x",),
    ),
    GameSpec(
        id="coldwar",
        title="Black Ops: Cold War",
        folder_keys=("OWN_COLDWAR_DIR", "T9MOD_DIR"),
        config_prefixes=("COLDWAR_", "STEAM_COLDWAR_", "OWN_COLDWAR_", "T9MOD_"),
        steam_app_ids=(1985810,),
        darwin_sil_prefixes=("io.siliconium.coldwar.",),
        d3dm_exes=("BlackOpsColdWar.exe",),
        sil_shader_caches=("cache/coldwar-crossarch", "cache/coldwar-native"),
        sil_prefixes=("prefix-coldwar-crossarch", "prefix-coldwar-steam-crossarch", "prefix-coldwar-native"),
        sil_engines=("cache/coldwar-crossarch-engine", "cache/coldwar-native-engine", "cache/t9mod"),
        sil_extra_runtime=("t9mod",),
        log_prefixes=("coldwar", "t9mod"),
    ),
    GameSpec(
        id="vanguard",
        title="Call of Duty: Vanguard",
        folder_keys=("OWN_VANGUARD_DIR",),
        config_prefixes=("VANGUARD_", "STEAM_VANGUARD_", "OWN_VANGUARD_"),
        darwin_sil_prefixes=("io.siliconium.vanguard.",),
        d3dm_exes=("Vanguard.exe",),
        sil_shader_caches=("cache/vanguard-crossarch", "cache/vanguard-native"),
        sil_prefixes=("prefix-vanguard-crossarch", "prefix-vanguard-native"),
        sil_engines=("cache/vanguard-crossarch-engine", "cache/vanguard-native-engine"),
        log_prefixes=("vanguard",),
    ),
    GameSpec(
        id="mwii",
        title="Modern Warfare II",
        folder_keys=("OWN_MWII_DIR",),
        config_prefixes=("MWII_", "STEAM_MWII_", "OWN_MWII_"),
        darwin_sil_prefixes=("io.siliconium.mwii.",),
        d3dm_exes=("sp22-cod.exe", "cod22-cod.exe"),
        sil_shader_caches=("cache/mwii-crossarch", "cache/mwii-native"),
        sil_prefixes=("prefix-mwii-crossarch", "prefix-mwii-native"),
        sil_engines=("cache/mwii-crossarch-engine", "cache/mwii-native-engine"),
        log_prefixes=("mwii",),
    ),
    GameSpec(
        id="mwiii",
        title="Modern Warfare III",
        folder_keys=("OWN_MWIII_DIR",),
        config_prefixes=("MWIII_", "STEAM_MWIII_", "OWN_MWIII_"),
        darwin_sil_prefixes=("io.siliconium.mwiii.",),
        d3dm_exes=("sp23-cod.exe", "cod23-cod.exe"),
        sil_shader_caches=("cache/mwiii-crossarch", "cache/mwiii-native"),
        sil_prefixes=("prefix-mwiii-crossarch", "prefix-mwiii-native"),
        sil_engines=("cache/mwiii-crossarch-engine", "cache/mwiii-native-engine"),
        log_prefixes=("mwiii",),
    ),
    GameSpec(
        id="bo6",
        title="Black Ops 6",
        folder_keys=("OWN_BO6_DIR", "BO6_STEAM_DIR"),
        config_prefixes=("BO6_", "STEAM_BO6_", "OWN_BO6_", "OWN_MOD_BO6"),
        darwin_sil_prefixes=("io.siliconium.bo6.",),
        d3dm_exes=("sp24-cod.exe", "cod-cod24.exe", "cod24-cod.exe", "mp24-cod.exe", "t10-mod.exe"),
        sil_shader_caches=("cache/bo6-crossarch",),
        sil_prefixes=("prefix-bo6-crossarch", "prefix-bo6-steam-crossarch"),
        sil_engines=("cache/bo6-crossarch-engine",),
        sil_extra_runtime=("cache/bo6-depotdownloader",),
        log_prefixes=("bo6", "t10mod"),
    ),
    GameSpec(
        id="bo7",
        title="Black Ops 7",
        folder_keys=("BO7_DIR",),
        config_prefixes=("BO7_", "STEAM_BO7_"),
        darwin_sil_prefixes=("io.siliconium.bo7.",),
        d3dm_exes=("cod25-cod.exe",),
        sil_shader_caches=("cache/bo7-crossarch", "cache/bo7-native"),
        sil_prefixes=("prefix-bo7-crossarch", "prefix-bo7-native"),
        sil_engines=("cache/bo7-crossarch-engine", "cache/bo7-native-engine", "cache/bo7-kronos-wine"),
        sil_extra_runtime=("cache/bo7-depotdownloader",),
        log_prefixes=("bo7", "bo7-kronos"),
    ),
    GameSpec(
        id="mw4",
        title="Modern Warfare 4 (2026)",
        folder_keys=("OWN_MW4_DIR",),
        config_prefixes=("MW4_", "STEAM_MW4_", "OWN_MW4_"),
        darwin_sil_prefixes=("io.siliconium.mw4.",),
        d3dm_exes=("sp26-cod.exe",),
        sil_shader_caches=("cache/mw4-crossarch",),
        sil_prefixes=("prefix-mw4-crossarch",),
        sil_engines=("cache/mw4-crossarch-engine",),
        sil_extra_runtime=("cache/mw4-hd-textures",),
        log_prefixes=("mw4",),
    ),
)

GAME_BY_ID: Dict[str, GameSpec] = {g.id: g for g in GAME_SPECS}

GAME_ALIASES: Dict[str, str] = {
    "iw4": "mw2",
    "iw4x": "mw2",
    "iw5": "mw3",
    "iw6": "ghosts",
    "iw6x": "ghosts",
    "s1x": "aw",
    "cod4x": "cod4",
    "iw7mod": "iw",
    "horizonmw": "mwr",
    "hmw": "mwr",
    "boiii": "bo3",
    "bo2c": "bo2",
    "bo2s": "bo2",
    "t4": "waw",
    "t5": "bo1",
    "t6": "bo2",
    "t7": "bo3",
    "t9mod": "coldwar",
    "t10mod": "bo6",
    "kronos": "bo7",
    "iw8": "iw8mod",
    "warzone": "iw8mod",
}

# Build reverse lookup maps for allowlisted DXMT and D3DM exe subdirectories
DXMT_EXE_TO_GAME: Dict[str, str] = {}
for _g in GAME_SPECS:
    for _exe in _g.dxmt_exes:
        DXMT_EXE_TO_GAME[_exe.lower()] = _g.id

D3DM_EXE_TO_GAME: Dict[str, str] = {}
for _g in GAME_SPECS:
    for _exe in _g.d3dm_exes:
        D3DM_EXE_TO_GAME[_exe.lower()] = _g.id

DXMT_SHARED_STEAM_EXES = {"steam.exe", "steamsysinfo.exe", "steamwebhelper.exe"}
DXMT_PLUTONIUM_SHARED_EXES = {"plutonium-launcher-win32.exe"}
PLUTONIUM_GAME_IDS = {"waw", "bo1", "bo2", "mw3"}
DXMT_CBLAUNCHER_SHARED_EXES = {"cb-launcher.exe"}
CB_LAUNCHER_GAME_IDS = {"iw", "ghosts", "aw"}
DXMT_ORPHAN_TEST_EXES = {"bo2-draws.exe", "d3d11.exe"}
D3DM_SHARED_STEAM_EXES = {"steam.exe", "steamsysinfo.exe", "steamwebhelper.exe"}
D3DM_ORPHAN_TEST_EXES = {"smoke.exe", "texture-arm64ec.exe", "texture-x86_64.exe"}

# Stale/ephemeral prefixes under DARWIN_USER_CACHE_DIR (strictly Siliconium-owned)
SILICONIUM_EPHEMERAL_CACHE_PREFIXES = (
    "io.siliconium.lab.",
    "io.siliconium.verify-metal.",
    "io.siliconium.runtime-check.",
    "io.siliconium.graphics.",
    "io.github.siliconium.temp.",
    "io.github.siliconium.preview.",
    "io.github.siliconium.review",
    "io.github.siliconium.firstlaunchcheck.",
    "local.siliconium.",
)
SILICONIUM_EPHEMERAL_CACHE_EXACT = {
    "io.github.siliconium.gametest",
    "dev.siliconium.portingtool",
}

# Known diagnostic/benchmark suffixes attached to a game id in io.siliconium.<game>-<diag>.*
DIAG_GAME_SUFFIX_RE = re.compile(
    r"^io\.siliconium\.([a-z0-9]+)-"
    r"(?:play-[a-z0-9-]+|1080|winecheck|abi|context|interop|launch|"
    r"milestones|startup|localcrt|tls|replay|walk(?:-tail)?|align|"
    r"msync|repair|arm64x(?:-view)?|preserve|test[a-z0-9-]*|lab|bench)\b"
)
INLINE_LAB_TEST_RE = re.compile(r"\.(?:lab|test[0-9a-z_-]*)(?:\.|$)")
OS_BUILD_TAG_RE = re.compile(r"\.os([A-Za-z0-9]+)(?:\.|$)")


@dataclasses.dataclass
class StorageItem:
    id: str
    path: str
    name: str
    category: str          # shaders | orphans | engines | prefixes | logs | build_cache | shared
    part: str              # shaders | engine | prefix | logs | build_cache | shared | orphan
    location: str          # darwin_cache | darwin_temp | sil_home
    auth_root: str         # authorized root boundary for deletion containment checks
    bytes: int
    file_count: int
    last_modified: float
    age_days: float
    game_id: Optional[str] = None
    shader_engine: Optional[str] = None
    is_shader: bool = False
    is_orphan: bool = False
    is_stale_os: bool = False
    is_stale_variant: bool = False
    is_stale_age: bool = False
    is_orphaned_game: bool = False
    is_temp: bool = False
    reclaimable: bool = True
    protected: bool = False
    reason: str = ""
    apfs_copy_name: Optional[str] = None

    def to_dict(self) -> Dict[str, Any]:
        return {
            "id": self.id,
            "path": self.path,
            "name": self.name,
            "category": self.category,
            "part": self.part,
            "location": self.location,
            "bytes": self.bytes,
            "formatted_size": format_bytes(self.bytes),
            "file_count": self.file_count,
            "last_modified": int(self.last_modified),
            "age_days": round(self.age_days, 2),
            "game_id": self.game_id,
            "shader_engine": self.shader_engine,
            "is_shader": self.is_shader,
            "is_orphan": self.is_orphan,
            "is_stale_os": self.is_stale_os,
            "is_stale_variant": self.is_stale_variant,
            "is_stale_age": self.is_stale_age,
            "is_orphaned_game": self.is_orphaned_game,
            "is_temp": self.is_temp,
            "reclaimable": self.reclaimable,
            "protected": self.protected,
            "reason": self.reason,
        }


def format_bytes(num: int) -> str:
    val = float(max(0, num))
    for unit in ("B", "KB", "MB", "GB", "TB"):
        if val < 1024.0 or unit == "TB":
            if unit == "B":
                return f"{int(val)} B"
            if val >= 100:
                return f"{val:.0f} {unit}"
            if val >= 10:
                return f"{val:.1f} {unit}"
            return f"{val:.2f} {unit}"
        val /= 1024.0
    return f"{num} B"


def canonical_game_id(raw: Optional[str]) -> Optional[str]:
    if not raw:
        return None
    low = raw.strip().lower()
    if low == "all":
        return "all"
    if low in GAME_BY_ID:
        return low
    return GAME_ALIASES.get(low)


def _is_test_mode() -> bool:
    return os.environ.get("SIL_TEST_MODE", "") == "1"


def _has_wine_unsafe_component(path: str) -> bool:
    for comp in path.split("/"):
        if comp and comp not in (".", "..") and (comp.endswith(".") or comp.endswith(" ")):
            return True
    return False


def _run_getconf(key: str) -> Optional[str]:
    env = dict(os.environ)
    env.pop("DIRHELPER_USER_DIR_SUFFIX", None)
    try:
        res = subprocess.run(
            ["getconf", key],
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if res.returncode != 0:
        return None
    out = res.stdout.strip().rstrip("/")
    return out if out.startswith("/") else None


def _validate_non_symlink_dir(path: Optional[str]) -> Tuple[Optional[str], bool]:
    """
    Validate that `path` itself is an existing real directory (not a symlink).
    Returns (canonical_realpath, rejected_symlink).
    Note: macOS's /var -> /private/var ancestor is allowed; we inspect the leaf
    with lstat so a symlink passed as root is strictly rejected.
    """
    if not path:
        return None, False
    cleaned = path.rstrip("/")
    if not cleaned or not cleaned.startswith("/"):
        return None, False
    try:
        st = os.lstat(cleaned)
    except OSError:
        return None, False
    if stat.S_ISLNK(st.st_mode):
        return None, True
    if not stat.S_ISDIR(st.st_mode):
        return None, False
    try:
        return os.path.realpath(cleaned), False
    except OSError:
        return None, False


def _path_dev_ino(path: str) -> Optional[Tuple[int, int]]:
    try:
        st = os.stat(path)
        return (st.st_dev, st.st_ino)
    except OSError:
        return None


def _is_same_fs_entry(a: str, b: str) -> bool:
    try:
        ra = os.path.realpath(a)
        rb = os.path.realpath(b)
    except OSError:
        return False
    if ra == rb:
        return True
    ia = _path_dev_ino(ra)
    ib = _path_dev_ino(rb)
    if ia is not None and ib is not None:
        return ia == ib
    if sys.platform == "darwin":
        return ra.lower() == rb.lower()
    return False


def _is_within(path: str, root: str) -> bool:
    try:
        real_root = os.path.realpath(root)
        real_path = os.path.realpath(path)
    except OSError:
        return False
    if real_path == real_root or real_path.startswith(real_root + os.sep):
        return True
    root_id = _path_dev_ino(real_root)
    if root_id is not None and os.path.exists(real_path):
        cur = real_path
        while True:
            cur_id = _path_dev_ino(cur)
            if cur_id == root_id:
                return True
            parent = os.path.dirname(cur)
            if not parent or parent == cur:
                break
            cur = parent
        return False
    if sys.platform == "darwin":
        lr = real_root.lower()
        lp = real_path.lower()
        return lp == lr or lp.startswith(lr + os.sep)
    return False


def resolve_paths() -> Dict[str, Any]:
    user_home = os.path.expanduser("~")
    uid = os.getuid()
    default_homes = {
        os.path.join(user_home, "Library", "Application Support", "Siliconium"),
        f"/Users/Shared/Siliconium-{uid}",
    }

    sil_home_env = os.environ.get("SIL_HOME", "").strip()
    if sil_home_env:
        sil_home_raw = sil_home_env.rstrip("/")
    elif _has_wine_unsafe_component(user_home):
        shared_alt = f"/Users/Shared/Siliconium-{uid}"
        if os.path.isdir(shared_alt) and not os.path.islink(shared_alt):
            sil_home_raw = shared_alt
        else:
            sil_home_raw = os.path.join(user_home, "Library", "Application Support", "Siliconium")
    else:
        sil_home_raw = os.path.join(user_home, "Library", "Application Support", "Siliconium")

    sil_home, sil_symlink = _validate_non_symlink_dir(sil_home_raw)

    explicit_cache = os.environ.get("SIL_DARWIN_CACHE_DIR", "").strip()
    explicit_temp = os.environ.get("SIL_DARWIN_TEMP_DIR", "").strip()

    raw_cache = explicit_cache if explicit_cache else _run_getconf("DARWIN_USER_CACHE_DIR")
    raw_temp = explicit_temp if explicit_temp else _run_getconf("DARWIN_USER_TEMP_DIR")

    cache_dir, cache_symlink = _validate_non_symlink_dir(raw_cache)
    temp_dir, temp_symlink = _validate_non_symlink_dir(raw_temp)

    if cache_dir:
        default_homes.add(os.path.join(cache_dir, "Siliconium"))

    real_defaults = {os.path.realpath(p) for p in default_homes if os.path.exists(p)}
    # Also include normalized uncreated default paths
    for p in list(default_homes):
        real_defaults.add(os.path.normpath(p))

    is_default_sil_home = (
        not sil_home_env
        or os.path.normpath(sil_home_raw) in real_defaults
        or (sil_home is not None and sil_home in real_defaults)
    )

    darwin_sandboxed = False
    if not is_default_sil_home:
        if not explicit_cache and cache_dir:
            if not (sil_home and _is_within(cache_dir, sil_home)):
                cache_dir = None
                darwin_sandboxed = True
        if not explicit_temp and temp_dir:
            if not (sil_home and _is_within(temp_dir, sil_home)):
                temp_dir = None
                darwin_sandboxed = True

    return {
        "sil_home_raw": sil_home_raw,
        "sil_home": sil_home,
        "sil_symlink": sil_symlink,
        "darwin_cache_dir": cache_dir,
        "darwin_cache_symlink": cache_symlink,
        "darwin_temp_dir": temp_dir,
        "darwin_temp_symlink": temp_symlink,
        "darwin_sandboxed": darwin_sandboxed,
        "is_default_home": is_default_sil_home,
    }


def detect_os_build() -> str:
    if _is_test_mode():
        override = os.environ.get("SIL_STORAGE_TEST_OS_BUILD", "").strip()
        if override:
            return re.sub(r"[^A-Za-z0-9]", "", override)
    try:
        res = subprocess.run(
            ["/usr/sbin/sysctl", "-n", "kern.osversion"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=5,
            check=False,
        )
        if res.returncode == 0:
            return re.sub(r"[^A-Za-z0-9]", "", res.stdout.strip())
    except (OSError, subprocess.SubprocessError):
        pass
    return ""


def _read_settings(sil_home: Optional[str]) -> Dict[str, str]:
    result: Dict[str, str] = {}
    if not sil_home:
        return result
    conf_path = os.path.join(sil_home, "settings.conf")
    try:
        st = os.lstat(conf_path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            return result
        with open(conf_path, "rb") as fh:
            raw = fh.read()
    except OSError:
        return result
    text = raw.decode("utf-8", errors="surrogateescape")
    for line in text.splitlines():
        stripped = line.lstrip(" \t")
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        k, v = stripped.split("=", 1)
        k = k.strip()
        if not k.endswith("_DIR"):
            v = v.strip()
        result[k] = v
    return result


def _update_settings(
    sil_home: str,
    updates: Optional[Dict[str, Optional[str]]] = None,
    delete_prefixes: Sequence[str] = (),
    delete_keys: Iterable[str] = (),
) -> bool:
    """
    Atomically update settings.conf preserving unrelated lines and raw bytes.
    Refuses symlink settings.conf or symlink SIL_HOME.
    """
    if os.path.islink(sil_home) or not os.path.isdir(sil_home):
        return False
    conf_path = os.path.join(sil_home, "settings.conf")
    try:
        st = os.lstat(conf_path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            return False
        with open(conf_path, "rb") as fh:
            raw_lines = fh.read().splitlines()
    except FileNotFoundError:
        raw_lines = []
    except OSError:
        return False

    upd = dict(updates or {})
    del_key_set = set(delete_keys)
    written_keys: Set[str] = set()
    out_lines: List[bytes] = []

    for raw_line in raw_lines:
        line_str = raw_line.decode("utf-8", errors="surrogateescape")
        stripped = line_str.lstrip(" \t")
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            out_lines.append(raw_line)
            continue
        key = stripped.split("=", 1)[0].strip()
        if key in del_key_set or any(key.startswith(p) for p in delete_prefixes):
            continue
        if key in upd:
            val = upd[key]
            if val is not None and key not in written_keys:
                out_lines.append(f"{key}={val}".encode("utf-8", errors="surrogateescape"))
                written_keys.add(key)
            continue
        out_lines.append(raw_line)

    for key, val in upd.items():
        if val is not None and key not in written_keys:
            out_lines.append(f"{key}={val}".encode("utf-8", errors="surrogateescape"))
            written_keys.add(key)

    payload = b"\n".join(out_lines) + (b"\n" if out_lines else b"")
    fd, tmp_path = tempfile.mkstemp(prefix=".settings.conf.", dir=sil_home)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, conf_path)
        return True
    except OSError:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        return False


def _parse_bool(val: Optional[str], default: bool) -> bool:
    if val is None or val == "":
        return default
    low = val.strip().lower()
    if low in ("1", "true", "yes", "on"):
        return True
    if low in ("0", "false", "no", "off"):
        return False
    return default


def _parse_int(val: Optional[str], default: int, allowed: Optional[Sequence[int]] = None) -> int:
    if val is None or val == "":
        return default
    try:
        parsed = int(val.strip())
    except ValueError:
        return default
    if allowed is not None and parsed not in allowed:
        return default
    return max(0, parsed)


def load_policy(settings: Dict[str, str], stale_days_override: Optional[int] = None) -> Dict[str, Any]:
    auto_uninstall = _parse_bool(settings.get("STORAGE_AUTO_CLEAN_UNINSTALL"), DEFAULT_AUTO_CLEAN_UNINSTALL)
    auto_maint = _parse_bool(settings.get("STORAGE_AUTO_MAINTENANCE"), DEFAULT_AUTO_MAINTENANCE)
    shader_cap = _parse_int(settings.get("STORAGE_SHADER_CAP_GB"), DEFAULT_SHADER_CAP_GB, VALID_SHADER_CAPS_GB)
    stale_days = _parse_int(settings.get("STORAGE_STALE_DAYS"), DEFAULT_STALE_DAYS, VALID_STALE_DAYS)
    if stale_days_override is not None and stale_days_override >= 0:
        stale_days = stale_days_override
    last_run = _parse_int(settings.get("STORAGE_LAST_AUTO_RUN"), 0)
    return {
        "auto_clean_uninstall": auto_uninstall,
        "auto_maintenance": auto_maint,
        "shader_cap_gb": shader_cap,
        "stale_days": stale_days,
        "last_auto_run": last_run,
    }


IGNORED_PROCESS_BASENAMES = {
    "sh", "bash", "zsh", "dash", "ksh", "fish", "csh", "tcsh",
    "grep", "egrep", "fgrep", "rg", "awk", "sed", "cut", "tr", "sort", "head", "tail", "cat", "tee",
    "ps", "pgrep", "pkill", "lsof", "log", "find", "du", "ls", "stat",
    "git", "python", "python3", "perl", "ruby", "node",
    "swift", "swiftc", "clang", "clang++", "cc", "ld", "codesign", "otool", "nm", "strings",
}


def detect_active_games(sil_home: Optional[str]) -> List[str]:
    """
    Detect actively running Siliconium games, launchers, or DepotDownloader.
    Idle prewarmed wineservers and unrelated shell/inspection commands are
    intentionally ignored so cleanup works while Siliconium is open.
    """
    if _is_test_mode() and "SIL_STORAGE_TEST_ACTIVE_GAMES" in os.environ:
        raw = os.environ.get("SIL_STORAGE_TEST_ACTIVE_GAMES", "").strip()
        if not raw or raw.lower() == "none":
            return []
        return [tok.strip() for tok in raw.split(",") if tok.strip()]

    my_uid = str(os.getuid())
    my_pid = os.getpid()
    parent_pid = os.getppid()
    try:
        res = subprocess.run(
            ["/bin/ps", "-axww", "-o", "uid=,pid=,args="],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return ["Active process check unavailable"]
    if res.returncode != 0:
        return ["Active process check unavailable"]

    found: List[str] = []
    seen: Set[str] = set()
    for line in res.stdout.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) < 3:
            continue
        uid_s, pid_s, cmd = parts
        if uid_s != my_uid:
            continue
        try:
            pid = int(pid_s)
        except ValueError:
            continue
        if pid in (my_pid, parent_pid):
            continue
        if "storage-cleanup" in cmd:
            continue

        # macOS paths frequently contain spaces (e.g. "Application Support/Siliconium/..."),
        # so inspect both argv[0] and full executable path suffixes for bundled helpers.
        argv0 = cmd.split(None, 1)[0].strip("\"'")
        base0 = os.path.basename(argv0.replace("\\", "/")).lower()
        cmd_lower = cmd.lower()
        if base0 in IGNORED_PROCESS_BASENAMES and not (
            "mw3-depot.py" in cmd_lower
            or "bo6-depot.py" in cmd_lower
            or "depotdownloader" in cmd_lower
        ):
            continue

        bm = ACTIVE_BUNDLE_RE.search(cmd)
        if bm:
            if "COD3" in bm.group(0) or "SiliconiumCOD3" in bm.group(0):
                label = "Call of Duty 3"
            elif "PCSX2" in bm.group(0):
                label = "PCSX2"
            else:
                label = "Siliconium Game"
            if label.lower() not in seen:
                seen.add(label.lower())
                found.append(label)
            continue

        # Bundled SiliconiumCOD3 helper executable (including paths with spaces)
        if base0 == "siliconiumcod3" or "/helpers/siliconiumcod3" in cmd_lower:
            if "call of duty 3" not in seen:
                seen.add("call of duty 3")
                found.append("Call of Duty 3")
            continue

        # DepotDownloader binary or Siliconium depot orchestrators (including Application Support paths)
        if (
            base0 == "depotdownloader"
            or re.search(r"(?:^|[/\\])depotdownloader(?:\s|$)", cmd_lower)
            or "mw3-depot.py" in cmd_lower
            or "bo6-depot.py" in cmd_lower
        ):
            if "depotdownloader" not in seen:
                seen.add("depotdownloader")
                found.append("DepotDownloader")
            continue

        m = ACTIVE_GAME_EXE_RE.search(cmd)
        if m:
            label = m.group(1)
            key = label.lower()
            if key == "depotdownloader":
                continue
            if key not in seen:
                seen.add(key)
                found.append(label)
    return found


def has_live_wineserver() -> bool:
    if _is_test_mode() and "SIL_STORAGE_TEST_ACTIVE_GAMES" in os.environ:
        return bool(detect_active_games(None))
    my_uid = str(os.getuid())
    try:
        res = subprocess.run(
            ["/bin/ps", "-axww", "-o", "uid=,comm="],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
            timeout=5,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return False
    for line in res.stdout.splitlines():
        parts = line.strip().split(None, 1)
        if len(parts) == 2 and parts[0] == my_uid and parts[1].endswith("wineserver"):
            return True
    return False


def _allocated_size(st: os.stat_result) -> int:
    sz = max(0, int(st.st_size))
    blocks = max(0, int(getattr(st, "st_blocks", 0)))
    if sz == 0:
        return 0
    if blocks == 0:
        return sz if sz < 4096 else 0
    alloc = blocks * 512
    return alloc if alloc < sz else sz


def measure_path_no_symlinks(path: str) -> Tuple[int, int, float, bool]:
    """
    Measure (bytes, file_count, newest_mtime, is_symlink) without following symlinks.
    Symlinked files and directories (e.g. per-game CrossArch engine symlinks into
    cache/crossarch-base) contribute 0 bytes so shared runtimes are never double-counted.
    Internal hardlinks within the same directory tree are counted once per (st_dev, st_ino).
    """
    try:
        st = os.lstat(path)
    except OSError:
        return 0, 0, 0.0, False
    if stat.S_ISLNK(st.st_mode):
        return 0, 0, st.st_mtime, True
    if not stat.S_ISDIR(st.st_mode):
        return _allocated_size(st), 1, st.st_mtime, False

    total_bytes = 0
    file_count = 0
    newest_mtime = st.st_mtime
    seen_inodes: Set[Tuple[int, int]] = set()
    stack = [path]
    while stack:
        cur = stack.pop()
        try:
            with os.scandir(cur) as it:
                for entry in it:
                    try:
                        est = entry.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    if stat.S_ISLNK(est.st_mode):
                        continue
                    if est.st_mtime > newest_mtime:
                        newest_mtime = est.st_mtime
                    if stat.S_ISDIR(est.st_mode):
                        stack.append(entry.path)
                    elif stat.S_ISREG(est.st_mode):
                        if est.st_nlink > 1:
                            inode_key = (est.st_dev, est.st_ino)
                            if inode_key in seen_inodes:
                                continue
                            seen_inodes.add(inode_key)
                        total_bytes += _allocated_size(est)
                        file_count += 1
        except OSError:
            continue
    return total_bytes, file_count, newest_mtime, False


def _parse_steam_libraryfolders_vdf(
    vdf_path: str,
    dosdevices_dir: str,
    steam_app_to_game: Dict[int, str],
) -> Tuple[List[str], Set[str]]:
    """
    Safely parse Steam's libraryfolders.vdf (config/ or steamapps/).
    Returns (existing_steamapps_dirs, app_ids_mapped_to_games_from_vdf).
    Reading the "apps" blocks directly also preserves games installed on
    currently unplugged /Volumes/* external drives so their shaders are never
    misclassified as orphaned!
    """
    extra_steamapps: List[str] = []
    vdf_games: Set[str] = set()
    try:
        st = os.lstat(vdf_path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISREG(st.st_mode):
            return extra_steamapps, vdf_games
        with open(vdf_path, "r", encoding="utf-8", errors="replace") as fh:
            text = fh.read()
    except OSError:
        return extra_steamapps, vdf_games

    # Extract library paths ("path" "Z:\\Volumes\\..." or "D:\\SteamLibrary")
    for m in re.finditer(r'"path"\s*"([^"]+)"', text, flags=re.IGNORECASE):
        win_p = m.group(1).replace("\\\\", "\\").strip()
        mac_lib: Optional[str] = None
        if len(win_p) >= 2 and win_p[1] == ":":
            drv = win_p[0].lower() + ":"
            rest = win_p[2:].lstrip("\\/").replace("\\", "/")
            if drv == "z:":
                mac_lib = "/" + rest if rest else "/"
            else:
                dev_link = os.path.join(dosdevices_dir, drv)
                try:
                    if os.path.islink(dev_link):
                        target = os.readlink(dev_link)
                        if not target.startswith("/"):
                            target = os.path.normpath(os.path.join(dosdevices_dir, target))
                        mac_lib = os.path.join(target, rest) if rest else target
                    elif os.path.isdir(dev_link):
                        mac_lib = os.path.join(os.path.realpath(dev_link), rest) if rest else os.path.realpath(dev_link)
                except OSError:
                    mac_lib = None
        elif win_p.startswith("/"):
            mac_lib = win_p

        if mac_lib:
            sa = os.path.join(mac_lib, "steamapps")
            if os.path.isdir(sa) and not os.path.islink(sa):
                extra_steamapps.append(sa)

    # Parse "apps" { "<appid>" "<size>" ... } blocks so games on unplugged
    # external drives remain recognized as configured.
    in_apps = False
    apps_depth = 0
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not in_apps:
            if re.match(r'^"apps"\s*$', line, flags=re.IGNORECASE):
                in_apps = True
                apps_depth = 0
            elif re.match(r'^"apps"\s*\{', line, flags=re.IGNORECASE):
                in_apps = True
                apps_depth = 1
            continue
        if "{" in line:
            apps_depth += line.count("{")
        if "}" in line:
            apps_depth -= line.count("}")
            if apps_depth <= 0:
                in_apps = False
                continue
        if apps_depth >= 1:
            am = re.match(r'^"(\d+)"\s*"[^"]*"', line)
            if am:
                gid = steam_app_to_game.get(int(am.group(1)))
                if gid:
                    vdf_games.add(gid)

    return extra_steamapps, vdf_games


def _dir_has_any_entry(path: str) -> bool:
    try:
        st = os.lstat(path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            return False
        with os.scandir(path) as it:
            for _ in it:
                return True
    except OSError:
        return False
    return False


def _detect_installed_games(sil_home: Optional[str], settings: Dict[str, str]) -> Tuple[Set[str], Dict[str, str]]:
    """
    Determine which games are currently configured or installed (settings.conf,
    Plutonium config.json, Steam appmanifest_*.acf + libraryfolders.vdf,
    default BO6/BO7 Steam/games folders, Battle.net product.db).
    Preserves games configured on disconnected /Volumes/* external drives.
    Returns (configured_game_ids, primary_install_path_by_game_id).
    """
    configured: Set[str] = set()
    install_paths: Dict[str, str] = {}

    # 1. settings.conf folder keys (preserve raw path verbatim including trailing spaces)
    for spec in GAME_SPECS:
        for key in spec.folder_keys:
            val = settings.get(key, "")
            if not val or not val.strip():
                continue
            if val.startswith("/Volumes/"):
                configured.add(spec.id)
                install_paths.setdefault(spec.id, val)
            elif os.path.exists(val) and not os.path.islink(val):
                configured.add(spec.id)
                install_paths.setdefault(spec.id, val)

    if not sil_home:
        return configured, install_paths

    # 2. Plutonium config.json
    plut_cfg = os.path.join(
        sil_home, "prefix", "drive_c", "users", "crossover",
        "AppData", "Local", "Plutonium", "config.json"
    )
    try:
        if not os.path.islink(plut_cfg) and os.path.isfile(plut_cfg):
            with open(plut_cfg, "r", encoding="utf-8", errors="ignore") as fh:
                pdata = json.load(fh)
            if isinstance(pdata, dict):
                for spec in GAME_SPECS:
                    if spec.plutonium_key and pdata.get(spec.plutonium_key):
                        configured.add(spec.id)
    except (OSError, ValueError):
        pass

    # 3. Steam prefix appmanifest_*.acf + external libraries in libraryfolders.vdf
    steam_prefix = os.path.join(sil_home, "prefix-steam")
    steam_dir = os.path.join(steam_prefix, "drive_c", "Program Files (x86)", "Steam")
    dosdevices_dir = os.path.join(steam_prefix, "dosdevices")
    steam_apps_dirs: List[str] = []
    seen_sdirs: Set[str] = set()

    def _add_sdir(p: str) -> None:
        if os.path.isdir(p) and not os.path.islink(p):
            rp = os.path.realpath(p)
            if rp not in seen_sdirs:
                seen_sdirs.add(rp)
                steam_apps_dirs.append(p)

    _add_sdir(os.path.join(steam_dir, "steamapps"))

    steam_app_to_game: Dict[int, str] = {}
    for spec in GAME_SPECS:
        for appid in spec.steam_app_ids:
            steam_app_to_game[appid] = spec.id
    # Also recognize BO6 standalone AppID 4384550 & BO7/CoD HQ 1938090 if present in VDF
    steam_app_to_game[4384550] = "bo6"

    for vdf_rel in ("config/libraryfolders.vdf", "steamapps/libraryfolders.vdf"):
        vdf_path = os.path.join(steam_dir, vdf_rel)
        extra_dirs, vdf_games = _parse_steam_libraryfolders_vdf(vdf_path, dosdevices_dir, steam_app_to_game)
        configured.update(vdf_games)
        for ed in extra_dirs:
            _add_sdir(ed)

    for sdir in steam_apps_dirs:
        try:
            with os.scandir(sdir) as it:
                for entry in it:
                    m = re.match(r"^appmanifest_(\d+)\.acf$", entry.name)
                    if m:
                        appid = int(m.group(1))
                        gid = steam_app_to_game.get(appid)
                        if gid:
                            configured.add(gid)
        except OSError:
            pass

    # 4. Default BO6 & BO7 DepotDownloader folders when BO6_STEAM_DIR / BO7_DIR is unset
    #    (aligned with kit/bo6.sh bo6_resolve_steam_dir & kit/bo7-kronos.sh bo7_resolve_dir)
    default_depot_dirs = (
        (
            "bo6",
            (
                os.path.join(steam_dir, "steamapps", "common", "Call of Duty Black Ops 6"),
                os.path.join(sil_home, "games", "Call of Duty Black Ops 6"),
            ),
        ),
        (
            "bo7",
            (
                os.path.join(steam_dir, "steamapps", "common", "Call of Duty Black Ops 7"),
                os.path.join(sil_home, "games", "Call of Duty Black Ops 7"),
            ),
        ),
    )
    for gid, candidates in default_depot_dirs:
        if gid in configured:
            continue
        for cand in candidates:
            if _dir_has_any_entry(cand):
                configured.add(gid)
                install_paths.setdefault(gid, cand)
                break

    # 5. Battle.net prefix presence -> mark Battle.net titles as configured if product.db exists
    bnet_db = os.path.join(
        sil_home, "prefix-battlenet", "drive_c", "ProgramData", "Battle.net", "Agent", "product.db"
    )
    if os.path.isfile(bnet_db) and not os.path.islink(bnet_db):
        for spec in GAME_SPECS:
            if spec.battlenet:
                configured.add(spec.id)

    # 6. IW8x MSI installation inside prefix-iw8x-crossarch marks iw8x configured even without IW8X_DIR
    iw8x_exe = os.path.join(
        sil_home, "prefix-iw8x-crossarch", "drive_c", "Program Files", "IW8x", "IW8x.exe"
    )
    if os.path.isfile(iw8x_exe) and not os.path.islink(iw8x_exe):
        configured.add("iw8x")

    return configured, install_paths


def _extract_shader_engine(name: str) -> Optional[str]:
    low = name.lower()
    if ".crossarch." in low or low.endswith(".crossarch"):
        return "crossarch"
    if ".rosetta." in low or low.endswith(".rosetta"):
        return "rosetta"
    if ".native." in low or low.endswith(".native"):
        return "rosetta"
    return None


def _is_verified_winetemp_dir(path: str) -> bool:
    """
    Verify that a T/winetemp-* directory actually contains Wine/Siliconium
    launcher links (e.g., ntdll.so, wineboot.exe, explorer.exe, plutonium-*.exe)
    so we never touch an unrelated temp folder.
    """
    markers = {
        "ntdll.so", "wineboot.exe", "explorer.exe", "services.exe",
        "plugplay.exe", "rpcss.exe", "winedevice.exe",
        "plutonium-bootstrapper-win32.exe", "plutonium-launcher-win32.exe",
    }
    try:
        st = os.lstat(path)
        if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
            return False
        if st.st_uid != os.getuid():
            return False
        with os.scandir(path) as it:
            count = 0
            for e in it:
                count += 1
                if e.name.lower() in markers:
                    return True
                if count > 40:
                    break
    except OSError:
        return False
    return False


def _make_item_id(location: str, rel_name: str) -> str:
    return f"{location}:{rel_name}"


def scan_storage(
    paths: Dict[str, Any],
    settings: Dict[str, str],
    policy: Dict[str, Any],
    os_build: str,
    now_ts: Optional[float] = None,
) -> Dict[str, Any]:
    now = now_ts if now_ts is not None else time.time()
    sil_home: Optional[str] = paths["sil_home"]
    darwin_cache: Optional[str] = paths["darwin_cache_dir"]
    darwin_temp: Optional[str] = paths["darwin_temp_dir"]
    stale_days: int = policy["stale_days"]

    configured_games, install_paths = _detect_installed_games(sil_home, settings)
    active_games = detect_active_games(sil_home)
    wineserver_alive = has_live_wineserver()

    items: List[StorageItem] = []
    seen_paths: Set[str] = set()

    def add_item(item: StorageItem) -> None:
        key = os.path.normpath(item.path)
        if key in seen_paths:
            return
        seen_paths.add(key)
        items.append(item)

    # ------------------------------------------------------------------
    # 1. Scan DARWIN_USER_CACHE_DIR (strict allowlist!)
    # ------------------------------------------------------------------
    if darwin_cache and not paths["darwin_cache_symlink"]:
        # Track active io.siliconium.<game>.* entries to detect superseded variants
        sil_game_shader_items: List[StorageItem] = []

        try:
            with os.scandir(darwin_cache) as it:
                entries = sorted(it, key=lambda e: e.name)
        except OSError:
            entries = []

        for entry in entries:
            name = entry.name
            epath = entry.path
            try:
                est = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISLNK(est.st_mode):
                continue

            # (a) Ephemeral / diagnostic / lab Siliconium caches
            if name in SILICONIUM_EPHEMERAL_CACHE_EXACT or any(
                name.startswith(pref) for pref in SILICONIUM_EPHEMERAL_CACHE_PREFIXES
            ):
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                # Attribute lab.<tag>.<game> if possible
                matched_gid: Optional[str] = None
                for spec in GAME_SPECS:
                    if f".{spec.id}." in name or name.endswith(f".{spec.id}"):
                        matched_gid = spec.id
                        break
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_cache", name),
                        path=epath,
                        name=name,
                        category="orphans",
                        part="shaders" if matched_gid else "orphan",
                        location="darwin_cache",
                        auth_root=darwin_cache,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        game_id=matched_gid,
                        shader_engine=_extract_shader_engine(name),
                        is_shader=True,
                        is_orphan=True,
                        reason="Diagnostic or temporary Siliconium shader cache",
                    )
                )
                continue

            # (b) Diagnostic hyphenated game shader caches: io.siliconium.bo7-play-clean.*, bo7-1080.*, etc.
            diag_m = DIAG_GAME_SUFFIX_RE.match(name)
            if diag_m:
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                gid = canonical_game_id(diag_m.group(1))
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_cache", name),
                        path=epath,
                        name=name,
                        category="orphans",
                        part="shaders" if gid else "orphan",
                        location="darwin_cache",
                        auth_root=darwin_cache,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        game_id=gid,
                        shader_engine=_extract_shader_engine(name),
                        is_shader=True,
                        is_orphan=True,
                        reason="Temporary benchmark or test shader cache",
                    )
                )
                continue

            # (c) Per-game DX12 Metal shader caches: io.siliconium.<game>.*
            if name.startswith("io.siliconium."):
                matched_spec: Optional[GameSpec] = None
                for spec in GAME_SPECS:
                    if any(name.startswith(pref) for pref in spec.darwin_sil_prefixes):
                        matched_spec = spec
                        break
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0

                if matched_spec is None:
                    # Unknown io.siliconium.* suffix -> orphan shader cache
                    add_item(
                        StorageItem(
                            id=_make_item_id("darwin_cache", name),
                            path=epath,
                            name=name,
                            category="orphans",
                            part="orphan",
                            location="darwin_cache",
                            auth_root=darwin_cache,
                            bytes=sz,
                            file_count=fc,
                            last_modified=mt,
                            age_days=age,
                            game_id=None,
                            shader_engine=_extract_shader_engine(name),
                            is_shader=True,
                            is_orphan=True,
                            reason="Unrecognized legacy Siliconium shader cache",
                        )
                    )
                    continue

                is_lab_inline = bool(INLINE_LAB_TEST_RE.search(name))
                os_match = OS_BUILD_TAG_RE.search(name)
                tag_os = os_match.group(1) if os_match else ""
                is_stale_os = bool(tag_os and os_build and tag_os != os_build)
                is_orphaned_game = matched_spec.id not in configured_games
                is_stale_age = bool(stale_days > 0 and age >= float(stale_days))
                is_orphan = is_lab_inline or is_stale_os or is_orphaned_game or is_stale_age

                reasons: List[str] = []
                if is_lab_inline:
                    reasons.append("Lab/test shader variant")
                if is_stale_os:
                    reasons.append(f"Built for older macOS ({tag_os}, current {os_build})")
                if is_orphaned_game:
                    reasons.append("Game is not currently configured")
                if is_stale_age:
                    reasons.append(f"Unused for {int(age)} days")

                item = StorageItem(
                    id=_make_item_id("darwin_cache", name),
                    path=epath,
                    name=name,
                    category="orphans" if is_orphan else "shaders",
                    part="shaders",
                    location="darwin_cache",
                    auth_root=darwin_cache,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=matched_spec.id,
                    shader_engine=_extract_shader_engine(name),
                    is_shader=True,
                    is_orphan=is_orphan,
                    is_stale_os=is_stale_os,
                    is_stale_age=is_stale_age,
                    is_orphaned_game=is_orphaned_game,
                    reason="; ".join(reasons) if reasons else "Active Metal/D3DMetal shader cache",
                )
                sil_game_shader_items.append(item)
                add_item(item)
                continue

            # (d) COD3 Native ARM64 MetalGS / wgpu shader caches
            if name == "com.siliconium.cod3" or name.startswith("com.siliconium.cod3."):
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                is_extra = name != "com.siliconium.cod3"
                is_orphaned_game = "cod3" not in configured_games
                is_stale_age = bool(stale_days > 0 and age >= float(stale_days))
                is_orphan = is_extra or is_orphaned_game or is_stale_age
                reason = (
                    "COD3 benchmark/test shader cache"
                    if is_extra
                    else ("Game is not currently configured" if is_orphaned_game else "COD3 MetalGS shader cache")
                )
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_cache", name),
                        path=epath,
                        name=name,
                        category="orphans" if is_orphan else "shaders",
                        part="shaders",
                        location="darwin_cache",
                        auth_root=darwin_cache,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        game_id="cod3",
                        shader_engine="metalgs",
                        is_shader=True,
                        is_orphan=is_orphan,
                        is_stale_age=is_stale_age,
                        is_orphaned_game=is_orphaned_game,
                        reason=reason,
                    )
                )
                continue

            # (e) Shared "Siliconium Game" Wine app-bundle Metal shader pool
            if name == "io.github.siliconium.game":
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_cache", name),
                        path=epath,
                        name=name,
                        category="shaders",
                        part="shaders",
                        location="darwin_cache",
                        auth_root=darwin_cache,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        game_id=None,
                        shader_engine="wine-metal",
                        is_shader=True,
                        is_orphan=False,
                        reason="Shared Wine / Game Mode Metal shader cache",
                    )
                )
                continue

            # (f) DXMT per-executable shader caches (ONLY allowlisted CoD/Siliconium exes!)
            if name == "dxmt" and stat.S_ISDIR(est.st_mode):
                _scan_exe_cache_subdir(
                    parent_dir=epath,
                    auth_root=darwin_cache,
                    location="darwin_cache",
                    prefix_label="dxmt",
                    exe_to_game=DXMT_EXE_TO_GAME,
                    shared_exes=DXMT_SHARED_STEAM_EXES,
                    orphan_test_exes=DXMT_ORPHAN_TEST_EXES,
                    shader_engine="dxmt",
                    configured_games=configured_games,
                    stale_days=stale_days,
                    now=now,
                    add_item=add_item,
                )
                continue

            # (g) D3DMetal per-executable shader caches (ONLY allowlisted CoD/Siliconium exes!)
            if name == "d3dm" and stat.S_ISDIR(est.st_mode):
                _scan_exe_cache_subdir(
                    parent_dir=epath,
                    auth_root=darwin_cache,
                    location="darwin_cache",
                    prefix_label="d3dm",
                    exe_to_game=D3DM_EXE_TO_GAME,
                    shared_exes=D3DM_SHARED_STEAM_EXES,
                    orphan_test_exes=D3DM_ORPHAN_TEST_EXES,
                    shader_engine="d3dmetal",
                    configured_games=configured_games,
                    stale_days=stale_days,
                    now=now,
                    add_item=add_item,
                )
                continue

            # All other Darwin cache directories (clang, com.apple.*, com.codeweavers.*,
            # com.metalsharp.*, net.pcsx2.*, io.github.siliconium, etc.) are STRICTLY IGNORED.

        # Post-pass: detect superseded configuration variants for the same (game_id, shader_engine).
        # Keep the single most recently modified active cache per (game_id, engine, sub_variant)
        # and mark older duplicates as superseded variants (is_orphan=True) so auto-cleanup and
        # "Clean Orphaned & Stale" reclaim gigabytes without forcing a cold shader compile!
        by_lane: Dict[Tuple[str, str, str], List[StorageItem]] = {}
        for item in sil_game_shader_items:
            if item.is_orphan or not item.game_id:
                continue
            sub_tag = ""
            if ".144." in item.name:
                sub_tag = "144"
            elif ".138." in item.name:
                sub_tag = "138"
            lane = (item.game_id, item.shader_engine or "default", sub_tag)
            by_lane.setdefault(lane, []).append(item)

        for lane_items in by_lane.values():
            if len(lane_items) <= 1:
                continue
            # Prefer current-OS-tagged entries over untagged legacy entries, then newest mtime
            def _rank(it: StorageItem) -> Tuple[int, float]:
                has_cur_os = 1 if (os_build and f".os{os_build}" in it.name) else 0
                return (has_cur_os, it.last_modified)

            lane_items.sort(key=_rank, reverse=True)
            for older in lane_items[1:]:
                older.is_stale_variant = True
                older.is_orphan = True
                older.category = "orphans"
                older.reason = "Superseded shader cache variant (newer cache active)"

    # ------------------------------------------------------------------
    # 2. Scan DARWIN_USER_TEMP_DIR (strict allowlist!)
    # ------------------------------------------------------------------
    if darwin_temp and not paths["darwin_temp_symlink"]:
        try:
            with os.scandir(darwin_temp) as it:
                t_entries = sorted(it, key=lambda e: e.name)
        except OSError:
            t_entries = []

        for entry in t_entries:
            name = entry.name
            epath = entry.path
            try:
                est = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISLNK(est.st_mode) or not stat.S_ISDIR(est.st_mode):
                continue
            if est.st_uid != os.getuid():
                continue

            if name.startswith("cod3-checkpoint."):
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_temp", name),
                        path=epath,
                        name=name,
                        category="orphans",
                        part="logs",
                        location="darwin_temp",
                        auth_root=darwin_temp,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        game_id="cod3",
                        is_orphan=True,
                        is_temp=True,
                        reason="Temporary COD3 checkpoint staging folder",
                    )
                )
            elif name.startswith("winetemp-") and _is_verified_winetemp_dir(epath):
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age_sec = max(0.0, now - mt) if mt > 0 else 0.0
                # Never touch a freshly created winetemp dir while a prewarmed wineserver is alive
                if wineserver_alive and age_sec < 600.0:
                    continue
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_temp", name),
                        path=epath,
                        name=name,
                        category="logs",
                        part="logs",
                        location="darwin_temp",
                        auth_root=darwin_temp,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age_sec / 86400.0,
                        game_id=None,
                        is_orphan=True,
                        is_temp=True,
                        reason="Stale Wine temporary launcher directory",
                    )
                )
            elif name.startswith("siliconium-"):
                sz, fc, mt, is_lnk = measure_path_no_symlinks(epath)
                if is_lnk:
                    continue
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("darwin_temp", name),
                        path=epath,
                        name=name,
                        category="logs",
                        part="logs",
                        location="darwin_temp",
                        auth_root=darwin_temp,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        game_id=None,
                        is_orphan=True,
                        is_temp=True,
                        reason="Siliconium temporary directory",
                    )
                )

    # ------------------------------------------------------------------
    # 3. Scan SIL_HOME (shaders, prefixes, engines, build-cache, logs, shared)
    # ------------------------------------------------------------------
    if sil_home and not paths["sil_symlink"]:
        _scan_sil_home(
            sil_home=sil_home,
            configured_games=configured_games,
            stale_days=stale_days,
            now=now,
            add_item=add_item,
        )

    # ------------------------------------------------------------------
    # 4. Aggregate summaries, categories, and per-game breakdowns
    # ------------------------------------------------------------------
    return _build_scan_report(
        paths=paths,
        os_build=os_build,
        now=now,
        active_games=active_games,
        policy=policy,
        configured_games=configured_games,
        install_paths=install_paths,
        items=items,
    )


def _scan_exe_cache_subdir(
    parent_dir: str,
    auth_root: str,
    location: str,
    prefix_label: str,
    exe_to_game: Dict[str, str],
    shared_exes: Set[str],
    orphan_test_exes: Set[str],
    shader_engine: str,
    configured_games: Set[str],
    stale_days: int,
    now: float,
    add_item: Any,
) -> None:
    try:
        if os.path.islink(parent_dir) or not os.path.isdir(parent_dir):
            return
        with os.scandir(parent_dir) as it:
            sub_entries = sorted(it, key=lambda e: e.name)
    except OSError:
        return

    for sub in sub_entries:
        try:
            sst = sub.stat(follow_symlinks=False)
        except OSError:
            continue
        if stat.S_ISLNK(sst.st_mode):
            continue
        low = sub.name.lower()
        rel = f"{prefix_label}/{sub.name}"
        if low in exe_to_game:
            gid = exe_to_game[low]
            sz, fc, mt, is_lnk = measure_path_no_symlinks(sub.path)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            is_orphaned_game = gid not in configured_games
            is_stale_age = bool(stale_days > 0 and age >= float(stale_days))
            is_orphan = is_orphaned_game or is_stale_age
            reason = (
                "Game is not currently configured"
                if is_orphaned_game
                else (f"Unused for {int(age)} days" if is_stale_age else f"{shader_engine.upper()} shader cache")
            )
            add_item(
                StorageItem(
                    id=_make_item_id(location, rel),
                    path=sub.path,
                    name=rel,
                    category="orphans" if is_orphan else "shaders",
                    part="shaders",
                    location=location,
                    auth_root=auth_root,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=gid,
                    shader_engine=shader_engine,
                    is_shader=True,
                    is_orphan=is_orphan,
                    is_stale_age=is_stale_age,
                    is_orphaned_game=is_orphaned_game,
                    reason=reason,
                )
            )
        elif low in orphan_test_exes:
            sz, fc, mt, is_lnk = measure_path_no_symlinks(sub.path)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            add_item(
                StorageItem(
                    id=_make_item_id(location, rel),
                    path=sub.path,
                    name=rel,
                    category="orphans",
                    part="orphan",
                    location=location,
                    auth_root=auth_root,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=None,
                    shader_engine=shader_engine,
                    is_shader=True,
                    is_orphan=True,
                    reason=f"Diagnostic/test {shader_engine.upper()} shader cache",
                )
            )
        elif shader_engine == "dxmt" and low in DXMT_PLUTONIUM_SHARED_EXES:
            sz, fc, mt, is_lnk = measure_path_no_symlinks(sub.path)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            has_any_plut = bool(configured_games & PLUTONIUM_GAME_IDS)
            is_stale_age = bool(stale_days > 0 and age >= float(stale_days))
            is_orphan = (not has_any_plut) or is_stale_age
            add_item(
                StorageItem(
                    id=_make_item_id(location, rel),
                    path=sub.path,
                    name=rel,
                    category="orphans" if is_orphan else "shaders",
                    part="orphan" if is_orphan else "shaders",
                    location=location,
                    auth_root=auth_root,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=None,
                    shader_engine=shader_engine,
                    is_shader=True,
                    is_orphan=is_orphan,
                    is_stale_age=is_stale_age,
                    is_orphaned_game=not has_any_plut,
                    reason=(
                        "No Plutonium titles currently configured"
                        if not has_any_plut
                        else "Shared Plutonium launcher DXMT shader cache"
                    ),
                )
            )
        elif shader_engine == "dxmt" and low in DXMT_CBLAUNCHER_SHARED_EXES:
            sz, fc, mt, is_lnk = measure_path_no_symlinks(sub.path)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            has_any_cbl = bool(configured_games & CB_LAUNCHER_GAME_IDS)
            is_stale_age = bool(stale_days > 0 and age >= float(stale_days))
            is_orphan = (not has_any_cbl) or is_stale_age
            add_item(
                StorageItem(
                    id=_make_item_id(location, rel),
                    path=sub.path,
                    name=rel,
                    category="orphans" if is_orphan else "shaders",
                    part="orphan" if is_orphan else "shaders",
                    location=location,
                    auth_root=auth_root,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=None,
                    shader_engine=shader_engine,
                    is_shader=True,
                    is_orphan=is_orphan,
                    is_stale_age=is_stale_age,
                    is_orphaned_game=not has_any_cbl,
                    reason=(
                        "No CB Launcher titles currently configured"
                        if not has_any_cbl
                        else "Shared CB Launcher DXMT shader cache"
                    ),
                )
            )
        elif low in shared_exes:
            sz, fc, mt, is_lnk = measure_path_no_symlinks(sub.path)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            add_item(
                StorageItem(
                    id=_make_item_id(location, rel),
                    path=sub.path,
                    name=rel,
                    category="shaders",
                    part="shaders",
                    location=location,
                    auth_root=auth_root,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=None,
                    shader_engine=shader_engine,
                    is_shader=True,
                    is_orphan=False,
                    reason=f"Shared Steam helper {shader_engine.upper()} shader cache",
                )
            )


def _scan_sil_home(
    sil_home: str,
    configured_games: Set[str],
    stale_days: int,
    now: float,
    add_item: Any,
) -> None:
    def _exists_non_symlink(rel: str) -> Optional[str]:
        parts = [p for p in rel.split("/") if p]
        cur = sil_home
        for part in parts:
            nxt = os.path.join(cur, part)
            try:
                st = os.lstat(nxt)
            except OSError:
                return None
            if stat.S_ISLNK(st.st_mode):
                return None
            cur = nxt
        return cur

    # 3a. Per-game paths inside SIL_HOME
    claimed_rel_paths: Set[str] = set()
    for spec in GAME_SPECS:
        is_orphaned_game = spec.id not in configured_games

        for rel in spec.sil_shader_caches:
            full = _exists_non_symlink(rel)
            if not full:
                continue
            claimed_rel_paths.add(rel)
            sz, fc, mt, is_lnk = measure_path_no_symlinks(full)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            is_stale_age = bool(stale_days > 0 and age >= float(stale_days))
            is_orphan = is_orphaned_game or is_stale_age
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", rel),
                    path=full,
                    name=rel,
                    category="orphans" if is_orphan else "shaders",
                    part="shaders",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=spec.id,
                    shader_engine="metalgs" if rel == "cod3/metal-cache" else "sil-cache",
                    is_shader=True,
                    is_orphan=is_orphan,
                    is_stale_age=is_stale_age,
                    is_orphaned_game=is_orphaned_game,
                    reason=(
                        "Game is not currently configured"
                        if is_orphaned_game
                        else ("COD3 MetalGS shader binary archive cache" if rel == "cod3/metal-cache" else "Game shader cache")
                    ),
                )
            )

        for rel in spec.sil_prefixes:
            full = _exists_non_symlink(rel)
            if not full:
                continue
            claimed_rel_paths.add(rel)
            sz, fc, mt, is_lnk = measure_path_no_symlinks(full)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            if rel == "cod3/native":
                pfx_reason = "COD3 compiled native runtime & memory card saves"
            elif rel == "cod3/savestates":
                pfx_reason = "COD3 save states (slots 1-10; select explicitly to remove)"
            elif rel == "cod3/controls.conf":
                pfx_reason = "COD3 custom keyboard & controller bindings (select explicitly to remove)"
            elif rel.startswith("cod3/"):
                pfx_reason = "COD3 PS2 virtual memory cards & saves"
            elif is_orphaned_game:
                pfx_reason = "Wine prefix for unconfigured game (may contain saves; select explicitly to remove)"
            else:
                pfx_reason = "Isolated Wine prefix (contains Wine config & local saves)"
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", rel),
                    path=full,
                    name=rel,
                    category="prefixes",
                    part="prefix",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=spec.id,
                    is_orphan=False,
                    is_orphaned_game=is_orphaned_game,
                    reason=pfx_reason,
                )
            )

        for rel in spec.sil_engines:
            full = _exists_non_symlink(rel)
            if not full:
                continue
            claimed_rel_paths.add(rel)
            sz, fc, mt, is_lnk = measure_path_no_symlinks(full)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            has_shared_base = False
            try:
                base_marker = os.path.join(full, ".sil-ca-base")
                bm_st = os.lstat(base_marker)
                has_shared_base = stat.S_ISREG(bm_st.st_mode)
            except OSError:
                has_shared_base = False

            if rel == "cod3/PCSX2.app":
                eng_reason = "PCSX2 emulator bundle (safe to clean; re-downloaded on next launch, never touches saves)"
            elif rel == "cache/t9mod":
                eng_reason = "Per-game downloader/tool cache (safe to clean; auto-recreated on next use, never touches saves)"
            elif is_orphaned_game:
                eng_reason = "Per-game runtime engine for unconfigured game (safe to clean; never touches saves)"
            elif has_shared_base:
                eng_reason = "Per-game CrossArch engine (deduplicated via shared base; safe to clean, auto-recreated on next launch, never touches saves)"
            else:
                eng_reason = "Per-game runtime engine (safe to clean; auto-recreated on next launch, never touches saves)"
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", rel),
                    path=full,
                    name=rel,
                    category="engines",
                    part="engine",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=spec.id,
                    is_orphan=False,
                    is_orphaned_game=is_orphaned_game,
                    reason=eng_reason,
                )
            )

        for rel in spec.sil_extra_runtime:
            full = _exists_non_symlink(rel)
            if not full:
                continue
            claimed_rel_paths.add(rel)
            sz, fc, mt, is_lnk = measure_path_no_symlinks(full)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            apfs_name = rel if rel in spec.apfs_copy_names else None
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", rel),
                    path=full,
                    name=rel,
                    category="prefixes",
                    part="prefix",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=spec.id,
                    apfs_copy_name=apfs_name,
                    reason=(
                        "Saved Steam QR auth & downloader state (select Prefix explicitly to remove)"
                        if rel.endswith("-depotdownloader")
                        else "MW4 local High-Res Texture streaming cache (safe to clear; re-streams on demand)"
                        if rel == "cache/mw4-hd-textures"
                        else "Game mod/client runtime state (may contain profiles or configs)"
                    ),
                )
            )

        for rel in spec.sil_build_caches:
            full = _exists_non_symlink(rel)
            if not full:
                continue
            claimed_rel_paths.add(rel)
            sz, fc, mt, is_lnk = measure_path_no_symlinks(full)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", rel),
                    path=full,
                    name=rel,
                    category="build_cache",
                    part="build_cache",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=spec.id,
                    reason="Incremental native build & tool cache (safe to rebuild)",
                )
            )

    # 3b. MoltenVK shards inside engine/lib64/mvkcache.bin*
    lib64 = _exists_non_symlink("engine/lib64")
    if lib64 and os.path.isdir(lib64):
        try:
            with os.scandir(lib64) as it:
                for entry in sorted(it, key=lambda e: e.name):
                    if entry.name.startswith("mvkcache.bin") and not entry.is_symlink():
                        sz, fc, mt, is_lnk = measure_path_no_symlinks(entry.path)
                        if is_lnk:
                            continue
                        age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                        add_item(
                            StorageItem(
                                id=_make_item_id("sil_home", f"engine/lib64/{entry.name}"),
                                path=entry.path,
                                name=f"engine/lib64/{entry.name}",
                                category="shaders",
                                part="shaders",
                                location="sil_home",
                                auth_root=sil_home,
                                bytes=sz,
                                file_count=fc,
                                last_modified=mt,
                                age_days=age,
                                game_id=None,
                                shader_engine="moltenvk",
                                is_shader=True,
                                reason="MoltenVK pipeline shader cache shard",
                            )
                        )
        except OSError:
            pass

    # 3c. SIL_HOME/cache/dxmt (if present) + shared/orphan cache entries
    cache_dir = _exists_non_symlink("cache")
    if cache_dir and os.path.isdir(cache_dir):
        sil_dxmt = _exists_non_symlink("cache/dxmt")
        if sil_dxmt and os.path.isdir(sil_dxmt):
            _scan_exe_cache_subdir(
                parent_dir=sil_dxmt,
                auth_root=sil_home,
                location="sil_home",
                prefix_label="cache/dxmt",
                exe_to_game=DXMT_EXE_TO_GAME,
                shared_exes=DXMT_SHARED_STEAM_EXES,
                orphan_test_exes=DXMT_ORPHAN_TEST_EXES,
                shader_engine="dxmt",
                configured_games=configured_games,
                stale_days=stale_days,
                now=now,
                add_item=add_item,
            )

        try:
            with os.scandir(cache_dir) as it:
                c_entries = sorted(it, key=lambda e: e.name)
        except OSError:
            c_entries = []

        for entry in c_entries:
            name = entry.name
            rel = f"cache/{name}"
            if rel in claimed_rel_paths or name in ("dxmt", ".DS_Store"):
                continue
            try:
                est = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISLNK(est.st_mode):
                continue

            if name == "gptk4":
                sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", rel),
                        path=entry.path,
                        name=rel,
                        category="shared",
                        part="shared",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        reclaimable=False,
                        protected=True,
                        reason="User-imported Apple GPTK 4 (protected)",
                    )
                )
            elif name == "crossarch-base":
                sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                ver_count = 0
                if stat.S_ISDIR(est.st_mode):
                    try:
                        with os.scandir(entry.path) as bit:
                            for sub in bit:
                                if (
                                    not sub.name.startswith(".")
                                    and not sub.name.endswith((".lock", ".pid", ".old"))
                                    and ".tmp." not in sub.name
                                    and ".old." not in sub.name
                                    and sub.is_dir(follow_symlinks=False)
                                ):
                                    ver_count += 1
                    except OSError:
                        pass
                ver_note = f" ({ver_count} runtime version{'s' if ver_count != 1 else ''})" if ver_count > 0 else ""
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", rel),
                        path=entry.path,
                        name=rel,
                        category="shared",
                        part="shared",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        reclaimable=False,
                        protected=True,
                        reason=f"Shared CrossArch Wine runtime base{ver_note} (protected; shared by DX12 games)",
                    )
                )
            elif name.startswith("crossarch-base.") or name == "mw4-hd-state":
                # Reserved for crossarch-engine.sh shared-base locks / MW4 HD rollback metadata; never sweep as orphan.
                continue
            elif name in ("bo7-crossarch-downloads", "depotdownloader", "mtld3d-engine", "dx-redist", "plutonium-installer"):
                sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", rel),
                        path=entry.path,
                        name=rel,
                        category="shared",
                        part="shared",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        reclaimable=False,
                        protected=True,
                        reason="Shared Siliconium runtime/downloader component",
                    )
                )
            elif name == "plutonium-bootstrapper-win32.dxvk-cache" or name == "gstreamer-registry.bin":
                sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", rel),
                        path=entry.path,
                        name=rel,
                        category="shaders",
                        part="shaders",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        shader_engine="dxvk" if "dxvk" in name else "gstreamer",
                        is_shader=True,
                        reason="Shared classic shader/media cache",
                    )
                )
            elif name == "mw3-dl-sessions" and stat.S_ISDIR(est.st_mode):
                # Inspect individual ephemeral sessions inside cache/mw3-dl-sessions
                try:
                    with os.scandir(entry.path) as sit:
                        for sess in sorted(sit, key=lambda e: e.name):
                            if sess.is_symlink():
                                continue
                            sz, fc, mt, is_lnk = measure_path_no_symlinks(sess.path)
                            if is_lnk:
                                continue
                            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                            srel = f"cache/mw3-dl-sessions/{sess.name}"
                            add_item(
                                StorageItem(
                                    id=_make_item_id("sil_home", srel),
                                    path=sess.path,
                                    name=srel,
                                    category="logs",
                                    part="logs",
                                    location="sil_home",
                                    auth_root=sil_home,
                                    bytes=sz,
                                    file_count=fc,
                                    last_modified=mt,
                                    age_days=age,
                                    game_id="mw3",
                                    is_orphan=True,
                                    is_temp=True,
                                    reason="Ephemeral MW3 DepotDownloader session",
                                )
                            )
                except OSError:
                    pass
            elif (
                name.endswith(".old")
                or ".old." in name
                or ".tmp." in name
                or "-fex-engine" in name
                or name.endswith("-test")
            ):
                sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", rel),
                        path=entry.path,
                        name=rel,
                        category="orphans",
                        part="orphan",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        is_orphan=True,
                        reason="Legacy or interrupted engine staging folder",
                    )
                )

    # 3d. Orphaned / legacy prefixes directly inside SIL_HOME (e.g., prefix-*-fex*, prefix-*-test)
    # and shared core runtime environments (engine, prefix, prefix-steam, prefix-battlenet, battlenet)
    try:
        with os.scandir(sil_home) as it:
            top_entries = sorted(it, key=lambda e: e.name)
    except OSError:
        top_entries = []

    shared_protected = {
        "engine": "Core Siliconium Wine engine",
        "prefix": "Shared Plutonium / classic Wine prefix",
        "prefix-steam": "Shared Steam Library Wine prefix",
        "prefix-battlenet": "Shared Battle.net Wine prefix",
        "battlenet": "Battle.net Wine engine clone",
    }

    for entry in top_entries:
        name = entry.name
        if name in claimed_rel_paths:
            continue
        try:
            est = entry.stat(follow_symlinks=False)
        except OSError:
            continue
        if stat.S_ISLNK(est.st_mode):
            continue

        if name in shared_protected:
            sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", name),
                    path=entry.path,
                    name=name,
                    category="shared",
                    part="shared",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    reclaimable=False,
                    protected=True,
                    reason=shared_protected[name],
                )
            )
        elif name.startswith("prefix-") and (
            "-fex" in name or name.endswith("-test") or name.endswith(".linuxhost-home")
        ):
            # Legacy/test Wine prefixes may contain saves: classify as explicit prefixes,
            # never swept automatically by save-safe Orphan cleanup.
            sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", name),
                    path=entry.path,
                    name=name,
                    category="prefixes",
                    part="prefix",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    is_orphan=False,
                    reason="Legacy FEX or test Wine prefix (select explicitly; may contain saves)",
                )
            )
        elif name == "downloads" and stat.S_ISDIR(est.st_mode):
            sz, fc, mt, _ = measure_path_no_symlinks(entry.path)
            if sz > 0 or fc > 0:
                age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", name),
                        path=entry.path,
                        name=name,
                        category="logs",
                        part="logs",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        is_temp=True,
                        reason="Temporary downloads staging folder",
                    )
                )

    # 3e. Logs inside SIL_HOME/logs/
    logs_dir = _exists_non_symlink("logs")
    if logs_dir and os.path.isdir(logs_dir):
        try:
            with os.scandir(logs_dir) as it:
                l_entries = sorted(it, key=lambda e: e.name)
        except OSError:
            l_entries = []

        for entry in l_entries:
            name = entry.name
            if name == ".DS_Store":
                continue
            try:
                est = entry.stat(follow_symlinks=False)
            except OSError:
                continue
            if stat.S_ISLNK(est.st_mode):
                continue

            sz, fc, mt, is_lnk = measure_path_no_symlinks(entry.path)
            if is_lnk:
                continue
            age = max(0.0, (now - mt) / 86400.0) if mt > 0 else 0.0
            rel = f"logs/{name}"

            # Keep local Crash-*.txt reports protected from default log sweeps
            if name.startswith("Crash-") and name.endswith(".txt"):
                add_item(
                    StorageItem(
                        id=_make_item_id("sil_home", rel),
                        path=entry.path,
                        name=rel,
                        category="shared",
                        part="shared",
                        location="sil_home",
                        auth_root=sil_home,
                        bytes=sz,
                        file_count=fc,
                        last_modified=mt,
                        age_days=age,
                        reclaimable=False,
                        protected=True,
                        reason="Local crash report (preserved unless removed manually)",
                    )
                )
                continue

            low = name.lower()
            matched_gid: Optional[str] = None
            for spec in GAME_SPECS:
                for lp in spec.log_prefixes:
                    if low == lp or low.startswith(lp + ".") or low.startswith(lp + "-"):
                        matched_gid = spec.id
                        break
                if matched_gid:
                    break

            add_item(
                StorageItem(
                    id=_make_item_id("sil_home", rel),
                    path=entry.path,
                    name=rel,
                    category="logs",
                    part="logs",
                    location="sil_home",
                    auth_root=sil_home,
                    bytes=sz,
                    file_count=fc,
                    last_modified=mt,
                    age_days=age,
                    game_id=matched_gid,
                    reason="Game launcher/runtime log" if matched_gid else "Siliconium runtime log",
                )
            )


def select_auto_maintenance_items(items: Sequence[StorageItem], policy: Dict[str, Any]) -> List[StorageItem]:
    """
    Determine the exact items targeted by the Smart Auto-Cleanup Policy:
      1. Orphaned/superseded/diagnostic shader caches + stale temp dirs.
      2. Shader caches older than stale_days (if stale_days > 0).
      3. Oldest remaining shader caches (LRU by last_modified) until total
         remaining shader cache size is <= shader_cap_gb GiB (if shader_cap_gb > 0).
    """
    selected_ids: Set[str] = set()
    selected: List[StorageItem] = []

    def pick(it: StorageItem) -> None:
        if it.id not in selected_ids and it.reclaimable and not it.protected:
            selected_ids.add(it.id)
            selected.append(it)

    # Step 1: orphaned/superseded/diagnostic shader caches and temp dirs
    for it in items:
        if it.is_orphan and (it.is_shader or it.is_temp):
            pick(it)

    # Step 2: age threshold on shader caches
    stale_days = int(policy.get("stale_days", 0))
    if stale_days > 0:
        for it in items:
            if it.is_shader and it.age_days >= float(stale_days):
                pick(it)

    # Step 3: total shader cache cap (LRU eviction, oldest last_modified first)
    cap_gb = int(policy.get("shader_cap_gb", 0))
    if cap_gb > 0:
        cap_bytes = cap_gb * 1024 * 1024 * 1024
        remaining_shaders = [
            it for it in items
            if it.is_shader and it.reclaimable and not it.protected and it.id not in selected_ids
        ]
        total_remaining = sum(it.bytes for it in remaining_shaders)
        if total_remaining > cap_bytes:
            # Sort oldest first so actively played games' newest caches survive
            remaining_shaders.sort(key=lambda x: (x.last_modified, -x.bytes))
            for it in remaining_shaders:
                if total_remaining <= cap_bytes:
                    break
                pick(it)
                total_remaining -= it.bytes

    return selected


def _disk_stats(path: Optional[str]) -> Tuple[int, int]:
    probe = path if (path and os.path.exists(path)) else os.path.expanduser("~")
    try:
        st = os.statvfs(probe)
        free_b = int(st.f_bavail) * int(st.f_frsize)
        total_b = int(st.f_blocks) * int(st.f_frsize)
        return free_b, total_b
    except OSError:
        return 0, 0


def _build_scan_report(
    paths: Dict[str, Any],
    os_build: str,
    now: float,
    active_games: List[str],
    policy: Dict[str, Any],
    configured_games: Set[str],
    install_paths: Dict[str, str],
    items: List[StorageItem],
) -> Dict[str, Any]:
    cat_meta = [
        ("shaders", "Shaders & GPU Caches", True),
        ("orphans", "Orphaned & Stale Caches", True),
        ("engines", "Per-Game Runtime Engines", True),
        ("prefixes", "Wine Prefixes & Saves", True),
        ("logs", "Logs & Temp Files", True),
        ("build_cache", "Build Caches", True),
        ("shared", "Shared Runtimes & Protected", False),
    ]
    cat_totals: Dict[str, List[int]] = {cid: [0, 0, 0] for cid, _, _ in cat_meta}
    for it in items:
        bucket = cat_totals.get(it.category)
        if bucket is not None:
            bucket[0] += it.bytes
            bucket[1] += it.file_count
            bucket[2] += 1

    categories = []
    for cid, title, reclaimable in cat_meta:
        b, fc, ec = cat_totals[cid]
        categories.append(
            {
                "id": cid,
                "title": title,
                "bytes": b,
                "formatted_size": format_bytes(b),
                "file_count": fc,
                "entry_count": ec,
                "reclaimable": reclaimable,
            }
        )

    total_bytes = sum(it.bytes for it in items)
    reclaimable_bytes = sum(it.bytes for it in items if it.reclaimable and not it.protected)
    all_shaders_bytes = sum(it.bytes for it in items if it.is_shader and not it.protected)
    auto_items = select_auto_maintenance_items(items, policy)
    auto_reclaim_bytes = sum(it.bytes for it in auto_items)
    free_b, disk_total_b = _disk_stats(paths["sil_home"] or paths["darwin_cache_dir"])

    # Per-game breakdown
    items_by_game: Dict[str, List[StorageItem]] = {}
    for it in items:
        if it.game_id:
            items_by_game.setdefault(it.game_id, []).append(it)

    games_out: List[Dict[str, Any]] = []
    for spec in GAME_SPECS:
        g_items = items_by_game.get(spec.id, [])
        g_conf = spec.id in configured_games
        if not g_items and not g_conf:
            continue
        shaders_items = [x for x in g_items if x.is_shader]
        engine_items = [x for x in g_items if x.part == "engine"]
        prefix_items = [x for x in g_items if x.part == "prefix"]
        logs_items = [x for x in g_items if x.part == "logs"]
        bc_items = [x for x in g_items if x.part == "build_cache"]

        def _part_summary(arr: List[StorageItem]) -> Dict[str, Any]:
            b = sum(x.bytes for x in arr)
            fc = sum(x.file_count for x in arr)
            oldest = max((x.age_days for x in arr), default=0.0)
            newest = min((x.age_days for x in arr), default=0.0)
            return {
                "bytes": b,
                "formatted_size": format_bytes(b),
                "file_count": fc,
                "entry_count": len(arr),
                "oldest_age_days": round(oldest, 2),
                "newest_age_days": round(newest, 2),
            }

        shaders_b = sum(x.bytes for x in shaders_items)
        orphan_shaders_b = sum(x.bytes for x in shaders_items if x.is_orphan)
        engine_b = sum(x.bytes for x in engine_items)
        prefix_b = sum(x.bytes for x in prefix_items)
        logs_b = sum(x.bytes for x in logs_items)
        bc_b = sum(x.bytes for x in bc_items)
        g_total = sum(x.bytes for x in g_items)
        g_mt = max((x.last_modified for x in g_items), default=0.0)
        g_age = max(0.0, (now - g_mt) / 86400.0) if g_mt > 0 else 0.0

        games_out.append(
            {
                "id": spec.id,
                "title": spec.title,
                "configured": g_conf,
                "install_path": install_paths.get(spec.id),
                "total_bytes": g_total,
                "formatted_total": format_bytes(g_total),
                "shaders_bytes": shaders_b,
                "formatted_shaders": format_bytes(shaders_b),
                "orphan_shaders_bytes": orphan_shaders_b,
                "engine_bytes": engine_b,
                "formatted_engine": format_bytes(engine_b),
                "prefix_bytes": prefix_b,
                "formatted_prefix": format_bytes(prefix_b),
                "logs_bytes": logs_b,
                "build_cache_bytes": bc_b,
                "last_modified": int(g_mt),
                "age_days": round(g_age, 2),
                "parts": {
                    "shaders": _part_summary(shaders_items),
                    "engine": _part_summary(engine_items),
                    "prefix": _part_summary(prefix_items),
                    "logs": _part_summary(logs_items),
                    "build_cache": _part_summary(bc_items),
                },
                "items": [x.to_dict() for x in sorted(g_items, key=lambda x: -x.bytes)],
            }
        )

    games_out.sort(key=lambda g: (-g["total_bytes"], g["title"]))

    shared_shader_items = [it for it in items if it.game_id is None and it.is_shader and not it.is_orphan]
    orphan_items = [it for it in items if it.is_orphan]

    return {
        "schema_version": SCHEMA_VERSION,
        "scanned_at": int(now),
        "os_build": os_build,
        "paths": {
            "sil_home": paths["sil_home"] or paths["sil_home_raw"],
            "darwin_cache_dir": paths["darwin_cache_dir"] or "",
            "darwin_temp_dir": paths["darwin_temp_dir"] or "",
            "darwin_sandboxed": paths["darwin_sandboxed"],
        },
        "active_games": active_games,
        "can_clean": len(active_games) == 0,
        "policy": policy,
        "summary": {
            "total_bytes": total_bytes,
            "formatted_total": format_bytes(total_bytes),
            "reclaimable_bytes": reclaimable_bytes,
            "formatted_reclaimable": format_bytes(reclaimable_bytes),
            "active_shaders_bytes": cat_totals["shaders"][0],
            "all_shaders_bytes": all_shaders_bytes,
            "formatted_all_shaders": format_bytes(all_shaders_bytes),
            "orphans_bytes": cat_totals["orphans"][0],
            "formatted_orphans": format_bytes(cat_totals["orphans"][0]),
            "engines_bytes": cat_totals["engines"][0],
            "formatted_engines": format_bytes(cat_totals["engines"][0]),
            "prefixes_bytes": cat_totals["prefixes"][0],
            "formatted_prefixes": format_bytes(cat_totals["prefixes"][0]),
            "logs_temp_bytes": cat_totals["logs"][0],
            "build_cache_bytes": cat_totals["build_cache"][0],
            "shared_protected_bytes": cat_totals["shared"][0],
            "auto_maintenance_reclaimable_bytes": auto_reclaim_bytes,
            "formatted_auto_maintenance": format_bytes(auto_reclaim_bytes),
            "disk_free_bytes": free_b,
            "formatted_disk_free": format_bytes(free_b),
            "disk_total_bytes": disk_total_b,
        },
        "categories": categories,
        "games": games_out,
        "shared_shader_items": [x.to_dict() for x in sorted(shared_shader_items, key=lambda x: -x.bytes)],
        "orphan_items": [x.to_dict() for x in sorted(orphan_items, key=lambda x: -x.bytes)],
        "items": [x.to_dict() for x in sorted(items, key=lambda x: -x.bytes)],
        "_raw_items": items,
    }


# ----------------------------------------------------------------------
# Safe Deletion Primitives
# ----------------------------------------------------------------------

def _verify_no_symlink_chain(target: str, auth_root: str) -> bool:
    """
    Confirm target is strictly inside auth_root and neither auth_root, target,
    nor any intermediate path component between them is a symlink.
    """
    try:
        root_st = os.lstat(auth_root)
        if stat.S_ISLNK(root_st.st_mode) or not stat.S_ISDIR(root_st.st_mode):
            return False
        real_root = os.path.realpath(auth_root)
    except OSError:
        return False

    norm_target = os.path.normpath(target)
    if norm_target == real_root or norm_target == os.path.normpath(auth_root):
        return False
    if not norm_target.startswith(real_root + os.sep):
        # Also allow auth_root non-canonical prefix if its realpath matches
        norm_root = os.path.normpath(auth_root)
        if not norm_target.startswith(norm_root + os.sep):
            return False
        rel = norm_target[len(norm_root) + 1 :]
        cur = real_root
    else:
        rel = norm_target[len(real_root) + 1 :]
        cur = real_root

    parts = [p for p in rel.split(os.sep) if p and p != "."]
    if not parts or ".." in parts:
        return False
    for part in parts:
        cur = os.path.join(cur, part)
        try:
            st = os.lstat(cur)
        except FileNotFoundError:
            return False
        except OSError:
            return False
        if stat.S_ISLNK(st.st_mode):
            return False
    return True


def _open_dir_nofollow(parent_fd: int, name: str) -> Optional[int]:
    """
    Open a child directory relative to parent_fd with O_DIRECTORY | O_NOFOLLOW.
    Returns None if the entry vanished or was replaced by a symlink/non-directory
    (unlinking it directly in the latter case so symlinks are never traversed).
    """
    try:
        return os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
    except FileNotFoundError:
        return None
    except PermissionError:
        try:
            os.fchmod(parent_fd, 0o700)
        except OSError:
            pass
        try:
            est2 = os.lstat(name, dir_fd=parent_fd)
        except FileNotFoundError:
            return None
        if stat.S_ISLNK(est2.st_mode) or not stat.S_ISDIR(est2.st_mode):
            os.unlink(name, dir_fd=parent_fd)
            return None
        os.chmod(name, 0o700, dir_fd=parent_fd, follow_symlinks=False)
        try:
            return os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
        except FileNotFoundError:
            return None
        except OSError as exc:
            if exc.errno in (errno.ELOOP, errno.ENOTDIR):
                os.unlink(name, dir_fd=parent_fd)
                return None
            raise
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.ENOTDIR):
            os.unlink(name, dir_fd=parent_fd)
            return None
        raise


def _rmtree_dir_fd(dfd: int) -> None:
    """Recursively empty an open O_DIRECTORY | O_NOFOLLOW fd using only dir_fd ops."""
    try:
        entries = os.listdir(dfd)
    except PermissionError:
        os.fchmod(dfd, 0o700)
        entries = os.listdir(dfd)

    for name in entries:
        try:
            est = os.lstat(name, dir_fd=dfd)
        except FileNotFoundError:
            continue

        if stat.S_ISLNK(est.st_mode) or not stat.S_ISDIR(est.st_mode):
            try:
                os.unlink(name, dir_fd=dfd)
            except PermissionError:
                # Unlink permission is governed by the verified non-symlink parent dir fd.
                # Never chmod the entry itself (if it is a symlink, chmod would follow it!).
                os.fchmod(dfd, 0o700)
                os.unlink(name, dir_fd=dfd)
            except FileNotFoundError:
                continue
        else:
            child_fd = _open_dir_nofollow(dfd, name)
            if child_fd is None:
                continue
            try:
                _rmtree_dir_fd(child_fd)
            finally:
                os.close(child_fd)

            try:
                os.rmdir(name, dir_fd=dfd)
            except PermissionError:
                os.fchmod(dfd, 0o700)
                os.rmdir(name, dir_fd=dfd)
            except FileNotFoundError:
                continue


def _open_dir_chain_nofollow(parent: str) -> int:
    """
    Open an absolute directory path by walking every component from '/' with
    O_DIRECTORY | O_NOFOLLOW (only expanding macOS's standard /var, /tmp, /etc
    root symlinks) so a swapped ancestor symlink can never redirect deletion.
    """
    abs_parent = os.path.abspath(parent)
    for root_link, real_prefix in (("/var", "/private/var"), ("/tmp", "/private/tmp"), ("/etc", "/private/etc")):
        if abs_parent == root_link:
            abs_parent = real_prefix
            break
        if abs_parent.startswith(root_link + os.sep):
            abs_parent = real_prefix + abs_parent[len(root_link) :]
            break

    cur_fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY)
    try:
        for comp in [p for p in abs_parent.split(os.sep) if p and p != "."]:
            if comp == "..":
                raise ValueError(f"Refusing parent traversal in {parent!r}")
            nxt_fd = os.open(comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd)
            os.close(cur_fd)
            cur_fd = nxt_fd
        return cur_fd
    except Exception:
        os.close(cur_fd)
        raise


def _rmtree_no_symlinks(path: str) -> None:
    """
    Remove a file or directory tree without ever following symlinks.
    Walks every ancestor component from '/' with O_NOFOLLOW to open the
    immediate parent directory, then operates purely on relative entry names
    via dir_fd + O_NOFOLLOW.
    """
    norm = os.path.normpath(path)
    parent = os.path.dirname(norm) or "."
    base = os.path.basename(norm)
    if not base or base in (".", ".."):
        raise ValueError(f"Refusing to remove invalid path: {path!r}")

    pfd = _open_dir_chain_nofollow(parent)
    try:
        est = os.lstat(base, dir_fd=pfd)
        if stat.S_ISLNK(est.st_mode) or not stat.S_ISDIR(est.st_mode):
            try:
                os.unlink(base, dir_fd=pfd)
            except PermissionError:
                os.fchmod(pfd, 0o700)
                os.unlink(base, dir_fd=pfd)
            return

        dfd = _open_dir_nofollow(pfd, base)
        if dfd is None:
            return
        try:
            _rmtree_dir_fd(dfd)
        finally:
            os.close(dfd)

        try:
            os.rmdir(base, dir_fd=pfd)
        except PermissionError:
            os.fchmod(pfd, 0o700)
            os.rmdir(base, dir_fd=pfd)
    finally:
        os.close(pfd)


def _find_mount_root(path: str) -> Optional[str]:
    try:
        cur = os.path.realpath(path)
        dev = os.lstat(cur).st_dev
    except OSError:
        return None
    while True:
        parent = os.path.dirname(cur)
        if parent == cur:
            return cur
        try:
            if os.lstat(parent).st_dev != dev:
                return cur
        except OSError:
            return cur
        cur = parent


def _unique_trash_candidate(trash_dir: str, base: str) -> str:
    stamp = time.strftime("%Y-%m-%d %H.%M.%S")
    candidate = os.path.join(trash_dir, f"{base} (Siliconium {stamp})")
    n = 1
    while os.path.lexists(candidate):
        n += 1
        candidate = os.path.join(trash_dir, f"{base} (Siliconium {stamp}) {n}")
    return candidate


def _move_to_trash(path: str) -> str:
    src_st = os.lstat(path)
    if stat.S_ISLNK(src_st.st_mode):
        raise OSError(errno.ELOOP, "Refusing to trash symbolic link target", path)

    base = os.path.basename(path.rstrip("/"))
    trash_dir = os.path.join(os.path.expanduser("~"), ".Trash")
    if os.path.islink(trash_dir):
        raise OSError(errno.ELOOP, "Refusing to move item into symlinked ~/.Trash", trash_dir)
    os.makedirs(trash_dir, exist_ok=True)
    trash_st = os.lstat(trash_dir)

    # Same-volume atomic rename (fast, zero symlink dereference)
    if src_st.st_dev == trash_st.st_dev:
        candidate = _unique_trash_candidate(trash_dir, base)
        os.rename(path, candidate)
        return candidate

    # Cross-volume move: prefer macOS per-volume .Trashes/<uid> for atomic same-device rename
    mount_root = _find_mount_root(path)
    if mount_root and mount_root != "/":
        vol_trashes = os.path.join(mount_root, ".Trashes")
        vol_user_trash = os.path.join(vol_trashes, str(os.getuid()))
        if not os.path.islink(vol_trashes) and not os.path.islink(vol_user_trash):
            try:
                if os.path.isdir(vol_trashes):
                    os.makedirs(vol_user_trash, mode=0o700, exist_ok=True)
                    vt_st = os.lstat(vol_user_trash)
                    if (
                        not stat.S_ISLNK(vt_st.st_mode)
                        and stat.S_ISDIR(vt_st.st_mode)
                        and vt_st.st_dev == src_st.st_dev
                        and os.access(vol_user_trash, os.W_OK | os.X_OK)
                    ):
                        vol_candidate = _unique_trash_candidate(vol_user_trash, base)
                        os.rename(path, vol_candidate)
                        return vol_candidate
            except OSError:
                pass

    # Cross-volume fallback: preserve symlinks (symlinks=True, NEVER dereference!)
    candidate = _unique_trash_candidate(trash_dir, base)
    if stat.S_ISDIR(src_st.st_mode):
        shutil.copytree(path, candidate, symlinks=True, ignore_dangling_symlinks=True)
        _rmtree_no_symlinks(path)
    else:
        shutil.copy2(path, candidate, follow_symlinks=False)
        os.unlink(path)
    return candidate


def _unlink_mw19_steam_links(prefix_path: str) -> None:
    """Mirror uninstall.sh's unlink_mw19_steam_links so Steam prefix data is never referenced."""
    if os.path.islink(prefix_path) or not os.path.isdir(prefix_path):
        return
    drive_c = os.path.join(prefix_path, "drive_c")
    if os.path.islink(drive_c) or not os.path.isdir(drive_c):
        return
    pfx86 = os.path.join(drive_c, "Program Files (x86)")
    if not os.path.islink(pfx86) and os.path.isdir(pfx86):
        for rel in ("Steam", os.path.join("Common Files", "Steam")):
            p = os.path.join(pfx86, rel)
            if os.path.islink(p):
                try:
                    os.unlink(p)
                except OSError:
                    pass
    users = os.path.join(drive_c, "users")
    if not os.path.islink(users) and os.path.isdir(users):
        try:
            with os.scandir(users) as it:
                for u in it:
                    if u.is_symlink() or not u.is_dir(follow_symlinks=False):
                        continue
                    s = os.path.join(u.path, "AppData", "Local", "Steam")
                    if os.path.islink(s):
                        try:
                            os.unlink(s)
                        except OSError:
                            pass
        except OSError:
            pass


def _is_trusted_wineserver_path(sil_home: str, ws: str) -> bool:
    """
    Verify that a wineserver path resolves strictly inside sil_home/{engine,cache}/
    (allowing per-game CrossArch engine symlinks into cache/crossarch-base/* while
    rejecting any symlink escaping SIL_HOME).
    """
    try:
        real_sil = os.path.realpath(sil_home)
        real_ws = os.path.realpath(ws)
    except OSError:
        return False
    if not real_ws.startswith(real_sil + os.sep):
        return False
    rel = os.path.relpath(real_ws, real_sil)
    top = rel.split(os.sep, 1)[0]
    if top not in ("engine", "cache"):
        return False
    try:
        st = os.stat(real_ws)
    except OSError:
        return False
    return stat.S_ISREG(st.st_mode) and os.access(real_ws, os.X_OK)


def _stop_prefix_wineserver(sil_home: str, prefix_path: str, game_id: Optional[str]) -> None:
    """Politely stop an idle wineserver for a prefix before removing it or its engine."""
    if _is_test_mode() and "SIL_STORAGE_TEST_ACTIVE_GAMES" in os.environ:
        return
    candidates: List[str] = []
    if game_id:
        spec = GAME_BY_ID.get(game_id)
        if spec:
            for eng in spec.sil_engines:
                candidates.append(os.path.join(sil_home, eng, "bin", "wineserver"))
    candidates.append(os.path.join(sil_home, "engine", "bin", "wineserver"))

    for ws in candidates:
        if not _is_trusted_wineserver_path(sil_home, ws):
            continue
        env = dict(os.environ)
        env["WINEPREFIX"] = prefix_path
        try:
            subprocess.run(
                [ws, "-k"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=5,
                check=False,
            )
            return
        except (OSError, subprocess.SubprocessError):
            continue


def _release_apfs_steam_copy(copy_name: str) -> None:
    kit_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    script = os.path.join(kit_dir, "tools", "steam-copy.sh")
    if not os.path.isfile(script) or os.path.islink(script):
        return
    try:
        subprocess.run(
            ["/bin/bash", script, "release-all", copy_name],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        pass


def _validate_game_install_folder_for_removal(path: str, sil_home: Optional[str]) -> Optional[str]:
    """
    Ultra-strict safety check before moving an explicitly opted-in game install
    folder to Trash. Returns an error string if unsafe, or None if safe.
    """
    if not path or not path.startswith("/"):
        return "Game install path is empty or not absolute."
    try:
        st = os.lstat(path)
    except OSError:
        return "Game install folder does not exist."
    if stat.S_ISLNK(st.st_mode):
        return "Refusing to remove a symbolic link as a game install folder."
    if not stat.S_ISDIR(st.st_mode) and not path.lower().endswith(".iso"):
        return "Game install target is not a directory."

    real = os.path.realpath(path)
    user_home = os.path.realpath(os.path.expanduser("~"))
    forbidden = {
        "/", "/Users", "/Applications", "/System", "/Library", "/Volumes",
        "/private", "/tmp", "/private/tmp", "/var", "/private/var",
        user_home,
        os.path.join(user_home, "Desktop"),
        os.path.join(user_home, "Documents"),
        os.path.join(user_home, "Downloads"),
        os.path.join(user_home, "Library"),
    }
    if sil_home:
        real_sil = os.path.realpath(sil_home)
        real_sil_games = os.path.join(real_sil, "games")
        forbidden.add(real_sil)
        forbidden.add(real_sil_games)
        if _is_within(real_sil, real) and not _is_same_fs_entry(real_sil, real):
            return "Refusing to remove an ancestor directory of SIL_HOME."
        if _is_within(real, real_sil) and not _is_same_fs_entry(real, real_sil):
            if not _is_within(real, real_sil_games) or _is_same_fs_entry(real, real_sil_games):
                return "Refusing to remove a runtime directory inside SIL_HOME as a game folder."

    for fdir in forbidden:
        if _is_same_fs_entry(real, fdir):
            return f"Refusing to remove protected system/user directory ({real})."

    parts = [p for p in real.split(os.sep) if p]
    if len(parts) < 3:
        return f"Refusing to remove shallow path ({real})."
    if parts[0] == "Volumes" and len(parts) < 3:
        return f"Refusing to remove volume mount root ({real})."
    low = real.lower()
    if low.endswith("/steamapps") or low.endswith("/steamapps/common"):
        return "Refusing to remove Steam's steamapps library root."
    return None


def perform_clean(
    report: Dict[str, Any],
    paths: Dict[str, Any],
    settings: Dict[str, str],
    scope: str,
    game_raw: Optional[str] = None,
    parts_csv: Optional[str] = None,
    dry_run: bool = False,
    auto: bool = False,
    force: bool = False,
    use_trash: bool = False,
    include_game_files: bool = False,
    confirm_game_files: Optional[str] = None,
    confirm_game_files_path: Optional[str] = None,
    allow_shared_game_files: bool = False,
    from_uninstall: bool = False,
    now_ts: Optional[float] = None,
) -> Tuple[int, Dict[str, Any]]:
    now = now_ts if now_ts is not None else time.time()
    sil_home: Optional[str] = paths["sil_home"]
    policy: Dict[str, Any] = report["policy"]
    active_games: List[str] = report["active_games"]
    raw_items: List[StorageItem] = report["_raw_items"]

    # Honor STORAGE_AUTO_CLEAN_UNINSTALL when triggered by uninstall.sh
    if from_uninstall and not policy["auto_clean_uninstall"]:
        return 0, {
            "schema_version": SCHEMA_VERSION,
            "action": "clean",
            "scope": scope,
            "dry_run": dry_run,
            "skipped": True,
            "reason": "auto_clean_uninstall_disabled",
            "summary_message": "Skipped shader cleanup (auto-clean on uninstall is disabled).",
            "reclaimable_bytes": 0,
            "freed_bytes": 0,
            "removed": [],
            "errors": [],
        }

    # Auto-maintenance checks
    if auto or scope == "auto":
        if not policy["auto_maintenance"] and not force:
            return 0, {
                "schema_version": SCHEMA_VERSION,
                "action": "clean",
                "scope": "auto",
                "dry_run": dry_run,
                "skipped": True,
                "reason": "disabled",
                "summary_message": "Automatic shader maintenance is disabled.",
                "reclaimable_bytes": 0,
                "freed_bytes": 0,
                "removed": [],
                "errors": [],
            }
        if active_games:
            return 0, {
                "schema_version": SCHEMA_VERSION,
                "action": "clean",
                "scope": "auto",
                "dry_run": dry_run,
                "skipped": True,
                "reason": "active_game_running",
                "active_games": active_games,
                "summary_message": f"Skipped auto-cleanup while running: {', '.join(active_games)}.",
                "reclaimable_bytes": 0,
                "freed_bytes": 0,
                "removed": [],
                "errors": [],
            }
        last_run = int(policy.get("last_auto_run", 0))
        if not force and not dry_run and last_run > 0 and (now - last_run) < AUTO_RUN_MIN_INTERVAL_SEC:
            return 0, {
                "schema_version": SCHEMA_VERSION,
                "action": "clean",
                "scope": "auto",
                "dry_run": dry_run,
                "skipped": True,
                "reason": "recent_run",
                "summary_message": "Automatic shader maintenance already ran recently.",
                "reclaimable_bytes": 0,
                "freed_bytes": 0,
                "removed": [],
                "errors": [],
            }

    # Active-game safety guard for interactive cleanups (never block dry-run preview!)
    if not dry_run and not (auto or scope == "auto") and active_games:
        return 2, {
            "schema_version": SCHEMA_VERSION,
            "action": "clean",
            "scope": scope,
            "dry_run": False,
            "blocked": True,
            "reason": "active_game_running",
            "active_games": active_games,
            "error": f"Cannot clean storage while a game is running ({', '.join(active_games)}). Close the game first.",
            "reclaimable_bytes": 0,
            "freed_bytes": 0,
            "removed": [],
            "errors": [],
        }

    # Resolve canonical game id if supplied
    game_id: Optional[str] = None
    if game_raw:
        game_id = canonical_game_id(game_raw)
        if game_id is None:
            return 1, {
                "schema_version": SCHEMA_VERSION,
                "action": "clean",
                "scope": scope,
                "error": f"Unknown game id: {game_raw}",
            }

    targets: List[StorageItem] = []
    config_forget_spec: Optional[GameSpec] = None
    game_files_target_path: Optional[str] = None
    game_files_bytes = 0
    shared_other_games: List[str] = []
    requested_parts: Set[str] = set()

    if auto or scope == "auto":
        scope = "auto"
        targets = select_auto_maintenance_items(raw_items, policy)
    elif scope == "shaders":
        if game_id and game_id != "all":
            targets = [
                it for it in raw_items
                if it.is_shader and it.reclaimable and not it.protected and it.game_id == game_id
            ]
        else:
            targets = [
                it for it in raw_items
                if it.is_shader and it.reclaimable and not it.protected
            ]
    elif scope == "engines":
        if game_id and game_id != "all":
            targets = [
                it for it in raw_items
                if it.part == "engine" and it.reclaimable and not it.protected and it.game_id == game_id
            ]
        else:
            targets = [
                it for it in raw_items
                if it.part == "engine" and it.reclaimable and not it.protected
            ]
    elif scope == "orphans":
        targets = [
            it for it in raw_items
            if it.is_orphan and it.reclaimable and not it.protected
        ]
    elif scope == "logs":
        if game_id and game_id != "all":
            targets = [
                it for it in raw_items
                if (it.category == "logs" or it.part == "logs")
                and it.reclaimable
                and not it.protected
                and it.game_id == game_id
            ]
        else:
            targets = [
                it for it in raw_items
                if (it.category == "logs" or it.part == "logs")
                and it.reclaimable
                and not it.protected
            ]
    elif scope == "build-cache":
        if game_id and game_id != "all":
            targets = [
                it for it in raw_items
                if it.part == "build_cache" and it.reclaimable and not it.protected and it.game_id == game_id
            ]
        else:
            targets = [
                it for it in raw_items
                if it.part == "build_cache" and it.reclaimable and not it.protected
            ]
    elif scope in ("game-parts", "full"):
        if not game_id or game_id == "all":
            return 1, {
                "schema_version": SCHEMA_VERSION,
                "action": "clean",
                "scope": scope,
                "error": f"--scope {scope} requires --game <id>",
            }
        spec = GAME_BY_ID[game_id]
        if scope == "full":
            requested_parts = {"shaders", "engine", "prefix", "logs", "build-cache", "config"}
            if include_game_files:
                requested_parts.add("game-files")
        else:
            if not parts_csv:
                return 1, {
                    "schema_version": SCHEMA_VERSION,
                    "action": "clean",
                    "scope": scope,
                    "error": "--scope game-parts requires --parts <csv>",
                }
            for raw_p in parts_csv.split(","):
                p = raw_p.strip().lower().replace("_", "-")
                if p == "engines":
                    p = "engine"
                if p:
                    requested_parts.add(p)
            valid_parts = {"shaders", "engine", "prefix", "logs", "build-cache", "config", "game-files"}
            invalid = requested_parts - valid_parts
            if invalid:
                return 1, {
                    "schema_version": SCHEMA_VERSION,
                    "action": "clean",
                    "scope": scope,
                    "error": f"Unknown part(s): {', '.join(sorted(invalid))}",
                }

        for it in raw_items:
            if it.game_id != game_id or not it.reclaimable or it.protected:
                continue
            if it.is_shader and "shaders" in requested_parts:
                targets.append(it)
            elif it.part == "engine" and "engine" in requested_parts:
                targets.append(it)
            elif it.part == "prefix" and "prefix" in requested_parts:
                targets.append(it)
            elif it.part == "logs" and "logs" in requested_parts:
                targets.append(it)
            elif it.part == "build_cache" and "build-cache" in requested_parts:
                targets.append(it)

        if "config" in requested_parts:
            config_forget_spec = spec

        if "game-files" in requested_parts:
            confirm_norm = canonical_game_id(confirm_game_files) if confirm_game_files else None
            if not include_game_files or confirm_norm != game_id:
                return 1, {
                    "schema_version": SCHEMA_VERSION,
                    "action": "clean",
                    "scope": scope,
                    "error": (
                        "Removing game install files requires explicit double confirmation: "
                        f"--include-game-files --confirm-game-files {game_id}"
                    ),
                }
            # Resolve game install folder using the exact same install_path shown in scan/UI;
            # fall back to raw settings.conf key only if absent so symlink/invalid-path checks still run.
            game_entry = next((g for g in report["games"] if g["id"] == game_id), None)
            if game_entry and game_entry.get("install_path"):
                game_files_target_path = game_entry["install_path"]
            else:
                for fk in spec.folder_keys:
                    cand = settings.get(fk, "")
                    if cand and cand.strip():
                        game_files_target_path = cand
                        break
            if not game_files_target_path:
                if confirm_game_files_path is not None:
                    return 1, {
                        "schema_version": SCHEMA_VERSION,
                        "action": "clean",
                        "scope": scope,
                        "dry_run": dry_run,
                        "error": (
                            "Configured game folder is no longer available "
                            f"(expected {confirm_game_files_path!r}). Re-scan and confirm again."
                        ),
                    }
            if game_files_target_path:
                if confirm_game_files_path is not None and confirm_game_files_path != game_files_target_path:
                    return 1, {
                        "schema_version": SCHEMA_VERSION,
                        "action": "clean",
                        "scope": scope,
                        "dry_run": dry_run,
                        "error": (
                            "Configured game folder changed since preview "
                            f"(expected {confirm_game_files_path!r}, found {game_files_target_path!r}). Re-scan and confirm again."
                        ),
                    }
                err_msg = _validate_game_install_folder_for_removal(game_files_target_path, sil_home)
                if err_msg:
                    return 1, {
                        "schema_version": SCHEMA_VERSION,
                        "action": "clean",
                        "scope": scope,
                        "dry_run": dry_run,
                        "error": err_msg,
                    }
                # Detect shared/overlapping configured game folders (e.g. CoD 1 & United Offensive)
                target_norm = os.path.normpath(game_files_target_path)
                target_real = os.path.realpath(game_files_target_path) if os.path.exists(game_files_target_path) else target_norm
                shared_other_games = []
                for other_spec in GAME_SPECS:
                    if other_spec.id == game_id:
                        continue
                    for ofk in other_spec.folder_keys:
                        oval = settings.get(ofk, "")
                        if not oval or not oval.strip():
                            continue
                        onorm = os.path.normpath(oval)
                        oreal = os.path.realpath(oval) if os.path.exists(oval) else onorm
                        if (
                            onorm == target_norm
                            or _is_same_fs_entry(oreal, target_real)
                            or _is_within(oreal, target_real)
                            or _is_within(target_real, oreal)
                        ):
                            if other_spec.title not in shared_other_games:
                                shared_other_games.append(other_spec.title)
                            break
                if shared_other_games and not dry_run and not allow_shared_game_files:
                    return 1, {
                        "schema_version": SCHEMA_VERSION,
                        "action": "clean",
                        "scope": scope,
                        "dry_run": dry_run,
                        "error": (
                            f"Refusing to trash shared game folder used by {', '.join(shared_other_games)}. "
                            "Remove or unlink the shared title first."
                        ),
                    }
                game_files_bytes, _, _, _ = measure_path_no_symlinks(game_files_target_path)
    else:
        return 1, {
            "schema_version": SCHEMA_VERSION,
            "action": "clean",
            "scope": scope,
            "error": f"Unknown cleanup scope: {scope}",
        }

    # Never allow any cleanup target to equal, contain, or reside inside a configured game install directory.
    configured_install_roots: List[str] = []
    for _spec in GAME_SPECS:
        for _fk in _spec.folder_keys:
            _fv = settings.get(_fk, "")
            if _fv and _fv.strip():
                configured_install_roots.append(os.path.normpath(_fv))
                if os.path.exists(_fv):
                    configured_install_roots.append(os.path.realpath(_fv))
    for _g in report.get("games", []):
        _ip = _g.get("install_path")
        if _ip:
            configured_install_roots.append(os.path.normpath(_ip))
            if os.path.exists(_ip):
                configured_install_roots.append(os.path.realpath(_ip))

    def _overlaps_configured_install(cand_path: str) -> bool:
        cnorm = os.path.normpath(cand_path)
        creal = os.path.realpath(cand_path) if os.path.exists(cand_path) else cnorm
        for root_p in configured_install_roots:
            if (
                cnorm == root_p
                or creal == root_p
                or _is_within(cnorm, root_p)
                or _is_within(creal, root_p)
                or _is_within(root_p, cnorm)
                or _is_within(root_p, creal)
            ):
                return True
        return False

    # Deduplicate targets preserving deterministic order and excluding any path overlapping game installs
    dedup_targets: List[StorageItem] = []
    seen_ids: Set[str] = set()
    for t in targets:
        if t.id in seen_ids:
            continue
        if _overlaps_configured_install(t.path):
            continue
        seen_ids.add(t.id)
        dedup_targets.append(t)
    targets = dedup_targets

    reclaimable_bytes = sum(t.bytes for t in targets) + game_files_bytes
    total_files = sum(t.file_count for t in targets)

    if dry_run:
        return 0, {
            "schema_version": SCHEMA_VERSION,
            "action": "clean",
            "scope": scope,
            "game": game_id,
            "parts": sorted(requested_parts),
            "dry_run": True,
            "skipped": False,
            "reclaimable_bytes": reclaimable_bytes,
            "formatted_reclaimable": format_bytes(reclaimable_bytes),
            "freed_bytes": 0,
            "item_count": len(targets) + (1 if game_files_target_path else 0),
            "file_count": total_files,
            "would_forget_config": bool(config_forget_spec),
            "would_trash_game_files": game_files_target_path,
            "shared_game_files_titles": shared_other_games,
            "targets": [t.to_dict() for t in targets],
            "summary_message": (
                f"Would reclaim {format_bytes(reclaimable_bytes)} across "
                f"{len(targets)} item(s)."
                if targets or game_files_target_path
                else "Nothing to clean for this selection."
            ),
            "removed": [],
            "errors": [],
        }

    # Execute actual removal safely
    removed: List[Dict[str, Any]] = []
    errors: List[Dict[str, str]] = []
    freed_bytes = 0

    for item in targets:
        if _overlaps_configured_install(item.path):
            errors.append({"path": item.path, "error": "Refused path overlapping a configured game folder"})
            continue
        if not _verify_no_symlink_chain(item.path, item.auth_root):
            errors.append({"path": item.path, "error": "Refused symlink or out-of-bounds path"})
            continue

        # Prepare runtime-specific cleanup before removing engines, prefixes, or APFS copies
        if item.part == "engine" and sil_home and item.game_id:
            spec = GAME_BY_ID.get(item.game_id)
            if spec:
                for pfx_rel in spec.sil_prefixes:
                    if os.path.basename(pfx_rel).startswith("prefix-"):
                        pfx_path = os.path.join(sil_home, pfx_rel)
                        if not os.path.islink(pfx_path) and os.path.isdir(pfx_path):
                            _stop_prefix_wineserver(sil_home, pfx_path, item.game_id)
        elif item.part == "prefix" and sil_home:
            if item.apfs_copy_name:
                _release_apfs_steam_copy(item.apfs_copy_name)
            if os.path.basename(item.path).startswith("prefix-"):
                _stop_prefix_wineserver(sil_home, item.path, item.game_id)
            if os.path.basename(item.path) in (
                "prefix-mw19-steam-native",
                "prefix-mw19-steam-crossarch",
                "prefix-coldwar-steam-crossarch",
            ):
                _unlink_mw19_steam_links(item.path)

        try:
            if use_trash:
                _move_to_trash(item.path)
            else:
                _rmtree_no_symlinks(item.path)
            freed_bytes += item.bytes
            removed.append(
                {
                    "id": item.id,
                    "name": item.name,
                    "path": item.path,
                    "bytes": item.bytes,
                    "formatted_size": format_bytes(item.bytes),
                    "trashed": use_trash,
                }
            )
        except OSError as exc:
            errors.append({"path": item.path, "error": str(exc)})

    # Explicit double-confirmed game install folder removal (ALWAYS moves to Trash for safety).
    # Run BEFORE forgetting config keys so a failed Trash move never orphans/forgets the folder link.
    game_files_trashed_to: Optional[str] = None
    game_files_failed = False
    if game_files_target_path:
        try:
            game_files_trashed_to = _move_to_trash(game_files_target_path)
            freed_bytes += game_files_bytes
            removed.append(
                {
                    "id": f"game_files:{game_id}",
                    "name": os.path.basename(game_files_target_path),
                    "path": game_files_target_path,
                    "bytes": game_files_bytes,
                    "formatted_size": format_bytes(game_files_bytes),
                    "trashed": True,
                    "trash_destination": game_files_trashed_to,
                }
            )
            if sil_home and game_id in GAME_BY_ID:
                keys_to_drop = [
                    fk for fk in GAME_BY_ID[game_id].folder_keys
                    if settings.get(fk, "") == game_files_target_path
                ]
                if keys_to_drop:
                    _update_settings(sil_home, delete_keys=keys_to_drop)
        except OSError as exc:
            game_files_failed = True
            errors.append({"path": game_files_target_path, "error": str(exc)})

    # Optional config key removal (never deletes STORAGE_* or other games' keys).
    # If game-files Trash failed, preserve folder_keys so the user's install link is not lost.
    config_cleared = False
    if config_forget_spec and sil_home:
        del_keys = set() if game_files_failed else set(config_forget_spec.folder_keys)
        if game_files_failed:
            # Also exclude config_prefixes that match any folder key we are preserving.
            folder_key_set = set(config_forget_spec.folder_keys)
            keep_values = {k: settings[k] for k in folder_key_set if k in settings}
            config_cleared = _update_settings(
                sil_home,
                delete_prefixes=config_forget_spec.config_prefixes,
                delete_keys=del_keys,
                updates=keep_values if keep_values else None,
            )
        else:
            config_cleared = _update_settings(
                sil_home,
                delete_prefixes=config_forget_spec.config_prefixes,
                delete_keys=del_keys,
            )

    # Record auto-maintenance timestamp
    if scope == "auto" and sil_home:
        _update_settings(sil_home, updates={"STORAGE_LAST_AUTO_RUN": str(int(now))})

    if removed:
        verb = "Moved to Trash" if use_trash else "Reclaimed"
        summary = f"{verb} {format_bytes(freed_bytes)} ({len(removed)} item{'s' if len(removed) != 1 else ''})."
    elif config_cleared:
        summary = "Cleared saved per-game settings."
    elif errors:
        summary = f"Cleanup finished with {len(errors)} error(s)."
    else:
        summary = "Already clean — nothing to remove."

    rc = 0 if not errors else 1
    return rc, {
        "schema_version": SCHEMA_VERSION,
        "action": "clean",
        "scope": scope,
        "game": game_id,
        "parts": sorted(requested_parts),
        "dry_run": False,
        "skipped": False,
        "reclaimable_bytes": reclaimable_bytes,
        "freed_bytes": freed_bytes,
        "formatted_freed": format_bytes(freed_bytes),
        "removed_count": len(removed),
        "config_cleared": config_cleared,
        "game_files_trashed_to": game_files_trashed_to,
        "removed": removed,
        "errors": errors,
        "summary_message": summary,
    }


def handle_policy_command(
    paths: Dict[str, Any],
    settings: Dict[str, str],
    set_pairs: Sequence[str],
    as_json: bool,
) -> int:
    sil_home = paths["sil_home"]
    if set_pairs:
        if not sil_home and not paths["sil_symlink"]:
            raw_home = paths["sil_home_raw"]
            if raw_home and raw_home.startswith("/"):
                try:
                    os.makedirs(raw_home, mode=0o755, exist_ok=True)
                    sil_home, is_lnk = _validate_non_symlink_dir(raw_home)
                    if is_lnk:
                        sil_home = None
                except OSError:
                    sil_home = None
        if not sil_home:
            msg = "Cannot write policy: SIL_HOME does not exist or is a symbolic link."
            if as_json:
                print(json.dumps({"error": msg}))
            else:
                print(f"ERROR: {msg}", file=sys.stderr)
            return 1
        updates: Dict[str, Optional[str]] = {}
        for pair in set_pairs:
            if "=" not in pair:
                msg = f"Invalid --set argument (expected KEY=VALUE): {pair}"
                if as_json:
                    print(json.dumps({"error": msg}))
                else:
                    print(f"ERROR: {msg}", file=sys.stderr)
                return 1
            k, v = pair.split("=", 1)
            k = k.strip().upper()
            v = v.strip()
            if k not in POLICY_KEYS:
                msg = f"Unsupported policy key: {k}"
                if as_json:
                    print(json.dumps({"error": msg}))
                else:
                    print(f"ERROR: {msg}", file=sys.stderr)
                return 1
            if k in ("STORAGE_AUTO_CLEAN_UNINSTALL", "STORAGE_AUTO_MAINTENANCE"):
                updates[k] = "1" if _parse_bool(v, False) else "0"
            elif k == "STORAGE_SHADER_CAP_GB":
                val = _parse_int(v, -1, VALID_SHADER_CAPS_GB)
                if val < 0:
                    msg = f"Invalid STORAGE_SHADER_CAP_GB={v} (allowed: {', '.join(map(str, VALID_SHADER_CAPS_GB))})"
                    if as_json:
                        print(json.dumps({"error": msg}))
                    else:
                        print(f"ERROR: {msg}", file=sys.stderr)
                    return 1
                updates[k] = str(val)
            elif k == "STORAGE_STALE_DAYS":
                val = _parse_int(v, -1, VALID_STALE_DAYS)
                if val < 0:
                    msg = f"Invalid STORAGE_STALE_DAYS={v} (allowed: {', '.join(map(str, VALID_STALE_DAYS))})"
                    if as_json:
                        print(json.dumps({"error": msg}))
                    else:
                        print(f"ERROR: {msg}", file=sys.stderr)
                    return 1
                updates[k] = str(val)
            elif k == "STORAGE_LAST_AUTO_RUN":
                updates[k] = str(_parse_int(v, 0))

        if not _update_settings(sil_home, updates=updates):
            msg = "Failed to save storage policy to settings.conf."
            if as_json:
                print(json.dumps({"error": msg}))
            else:
                print(f"ERROR: {msg}", file=sys.stderr)
            return 1
        settings = _read_settings(sil_home)

    policy = load_policy(settings)
    if as_json:
        print(json.dumps({"schema_version": SCHEMA_VERSION, "policy": policy}, indent=2))
    else:
        print(f"auto_clean_uninstall={'1' if policy['auto_clean_uninstall'] else '0'}")
        print(f"auto_maintenance={'1' if policy['auto_maintenance'] else '0'}")
        print(f"shader_cap_gb={policy['shader_cap_gb']}")
        print(f"stale_days={policy['stale_days']}")
        print(f"last_auto_run={policy['last_auto_run']}")
    return 0


def _print_human_scan(report: Dict[str, Any]) -> None:
    s = report["summary"]
    print(f"Siliconium Storage & Shader Overview (macOS build {report['os_build'] or 'unknown'})")
    print(f"  Total tracked:       {s['formatted_total']}")
    print(f"  Reclaimable:         {s['formatted_reclaimable']}")
    print(f"  All shader caches:   {s['formatted_all_shaders']}")
    print(f"  Orphaned & stale:    {s['formatted_orphans']}")
    print(f"  Per-game engines:    {s['formatted_engines']}  (safe to clean; auto-recreated on launch)")
    print(f"  Wine prefixes:       {s['formatted_prefixes']}  (Wine config & saves)")
    print(f"  Auto-policy savings: {s['formatted_auto_maintenance']}")
    print(f"  Disk free:           {s['formatted_disk_free']}")
    if report["active_games"]:
        print(f"  Active games:        {', '.join(report['active_games'])} (cleanup paused)")
    print("\nBy category:")
    for c in report["categories"]:
        if c["entry_count"] == 0:
            continue
        tag = "reclaimable" if c["reclaimable"] else "protected"
        print(f"  - {c['title']:<28} {c['formatted_size']:>9}  ({c['entry_count']} entries, {tag})")
    if report["games"]:
        print("\nBy game:")
        for g in report["games"]:
            status = "configured" if g["configured"] else "orphaned"
            print(
                f"  - {g['title']:<38} {g['formatted_total']:>9}  "
                f"[shaders {g['formatted_shaders']}, engine {g['formatted_engine']}, prefix {g['formatted_prefix']}, {status}]"
            )


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="storage-cleanup.sh",
        description="Siliconium Smart Storage & Shader Cleanup utility.",
    )
    mode = p.add_mutually_exclusive_group(required=True)
    mode.add_argument("--scan", action="store_true", help="Scan and report storage and shader cache usage.")
    mode.add_argument("--clean", action="store_true", help="Preview (--dry-run) or execute cleanup.")
    mode.add_argument("--policy", action="store_true", help="Inspect or update auto-cleanup policy settings.")

    p.add_argument(
        "--scope",
        choices=("shaders", "engines", "orphans", "logs", "build-cache", "game-parts", "full", "auto"),
        default="shaders",
        help="Cleanup scope (with --clean).",
    )
    p.add_argument("--game", help="Target game id or alias (e.g. bo7, mw4, iw8mod, bo2, cod3, all).")
    p.add_argument("--parts", help="Comma-separated parts for --scope game-parts (shaders,engine,prefix,logs,build-cache,config,game-files).")
    p.add_argument("--dry-run", action="store_true", help="Preview exact items and reclaimable bytes without modifying disk.")
    p.add_argument("--auto", action="store_true", help="Run smart auto-cleanup policy (respects cap, stale age, active games).")
    p.add_argument("--force", action="store_true", help="Ignore disabled flag / recent-run throttle for --auto.")
    p.add_argument("--trash", action="store_true", help="Move removed items to ~/.Trash instead of unlinking immediately.")
    p.add_argument("--from-uninstall", action="store_true", help="Called from uninstall.sh; honors STORAGE_AUTO_CLEAN_UNINSTALL.")
    p.add_argument("--include-game-files", action="store_true", help="Opt-in to also move the game's install folder to Trash.")
    p.add_argument("--confirm-game-files", help="Must exactly match --game id when --include-game-files is set.")
    p.add_argument("--confirm-game-files-path", default=None, help="Optional exact previewed path binding for --include-game-files.")
    p.add_argument("--allow-shared-game-files", action="store_true", help="Allow trashing a folder shared by multiple configured titles.")
    p.add_argument("--stale-days", type=int, default=None, help="Override stale threshold in days for scan/clean.")
    p.add_argument("--set", action="append", default=[], metavar="KEY=VALUE", help="Update policy key(s) with --policy.")
    p.add_argument("--json", action="store_true", help="Emit machine-readable JSON output.")
    return p


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    paths = resolve_paths()
    settings = _read_settings(paths["sil_home"])

    if args.policy:
        return handle_policy_command(paths, settings, args.set, args.json)

    policy = load_policy(settings, stale_days_override=args.stale_days)
    os_build = detect_os_build()
    report = scan_storage(paths, settings, policy, os_build)

    if args.scan:
        out = {k: v for k, v in report.items() if k != "_raw_items"}
        if args.json:
            print(json.dumps(out))
        else:
            _print_human_scan(out)
        return 0

    if args.clean:
        scope = "auto" if args.auto else args.scope
        rc, result = perform_clean(
            report=report,
            paths=paths,
            settings=settings,
            scope=scope,
            game_raw=args.game,
            parts_csv=args.parts,
            dry_run=args.dry_run,
            auto=args.auto,
            force=args.force,
            use_trash=args.trash,
            include_game_files=args.include_game_files,
            confirm_game_files=args.confirm_game_files,
            confirm_game_files_path=args.confirm_game_files_path,
            allow_shared_game_files=args.allow_shared_game_files,
            from_uninstall=args.from_uninstall,
        )
        if args.json:
            print(json.dumps(result))
        else:
            if result.get("error"):
                print(f"ERROR: {result['error']}", file=sys.stderr)
            else:
                print(f"==> {result.get('summary_message', 'Done')}")
        return rc

    return 0


if __name__ == "__main__":
    sys.exit(main())
