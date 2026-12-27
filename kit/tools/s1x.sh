# Siliconium: Call of Duty: Advanced Warfare through S1X Client,
# sourced by launch.sh. S1X Client runs with Siliconium's Advanced Warfare
# setup (steam-games.sh aw:mp, s_kind s1: tessellation mesh-no-PS DXMT fix
# aw-d3d11.dll, isolated airconv-aw5 shader cache, cached wininet network-state
# fix wwii-wininet.dll, 1x display mode, resolution and refresh rate in
# players2/) in Steam's prefix so it shares CB Launcher's
# %LOCALAPPDATA%\cbservers account data and named pipe, without starting Steam.
# Its switches are its own (S1X_*).
#
# S1X Client strictly requires its own standalone Advanced Warfare game files
# (for example downloaded via CB Launcher), never a Steam Library installation
# under steamapps/common/.
#
# sil_s1x_use <game folder>: sets s_* variables, S1X_* switches and calls
# sil_s1x_prepare (sets s1x_dir; s1x_error says why it failed).

s1x_dir=
s1x_error=

sil_s1x_is_steam() {
  local raw=${1:-} p canon low
  [ -n "$raw" ] || return 1
  canon=$raw
  if [ -d "$raw" ]; then
    canon=$(cd -P -- "$raw" 2>/dev/null && pwd -P) || canon=$raw
  fi
  for p in "$raw" "$canon"; do
    low=$(printf '%s/' "$p" | tr '[:upper:]' '[:lower:]')
    case "$low" in */steamapps/common/*) return 0 ;; esac
  done
  return 1
}

sil_s1x_prepare() {   # <game folder>
  local src=${1:-}
  s1x_dir= s1x_error=
  if [ "$src" != "/" ]; then src=${src%/}; fi
  if [ -z "$src" ] || [ ! -d "$src" ]; then
    s1x_error="Choose your Advanced Warfare game folder (the one with s1_mp64_ship.exe or s1_sp64_ship.exe)."
    return 1
  fi
  if sil_s1x_is_steam "$src"; then
    s1x_error="S1X Client requires its own Advanced Warfare game files (for example downloaded via CB Launcher), not a Steam Library folder. Choose a standalone Advanced Warfare folder instead."
    return 1
  fi
  if [ ! -f "$src/s1_mp64_ship.exe" ] && [ ! -f "$src/s1_sp64_ship.exe" ]; then
    s1x_error="Choose your Advanced Warfare game folder (the one with s1_mp64_ship.exe or s1_sp64_ship.exe)."
    return 1
  fi
  s1x_dir=$src
  return 0
}

sil_s1x_use() {   # <game folder>
  steam_title aw mp || { s1x_error="unknown game: aw-mp"; return 1; }
  s_id=aw s_part=mp s_own=0 s_client=s1x s_name="S1X Client" s_exe=s1x.exe
  # The Advanced Warfare (S1X Client) tab's switches stand in for AW's switches.
  AW_DXMT_FIX=${S1X_DXMT_FIX:-1}
  AW_NETSTATE=${S1X_NETSTATE:-1}
  STEAM_SCREEN=${S1X_SCREEN:-1}
  DISPLAY_MODE=${S1X_DISPLAY_MODE:-1}
  AW_ASYNC=${S1X_ASYNC:-1}
  AW_FRAME_PACING=${S1X_FRAME_PACING:-1}
  AW_PRELOAD=${S1X_PRELOAD:-0}
  AW_MP_MAXFPS=${S1X_MP_MAXFPS:-1}
  AW_HWBP64=${S1X_HWBP64:-1}
  sil_s1x_prepare "${1:-}"
}
