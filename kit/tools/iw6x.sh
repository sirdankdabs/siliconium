# Siliconium: Call of Duty: Ghosts through IW6X, sourced by
# launch.sh. IW6X runs with Siliconium's Ghosts setup (steam-games.sh ghosts:mp,
# s_kind iw6: AMD Radeon GPU ID spoof for full-resolution texture streaming,
# GPU page-fault tuning disabling SSAO/Tessellation/subdivision/NVIDIA libs,
# borderless fullscreen, 1x display mode, console aim) in Steam's prefix so it
# shares CB Launcher's %LOCALAPPDATA%\cbservers account data and named pipe,
# without starting Steam. Its switches are its own (IW6X_*).
#
# IW6X strictly requires its own standalone Ghosts game files (for example
# downloaded via CB Launcher), never a Steam Library installation under
# steamapps/common/.
#
# sil_iw6x_use <game folder>: sets s_* variables, IW6X_* switches and calls
# sil_iw6x_prepare (sets iw6x_dir; iw6x_error says why it failed).

iw6x_dir=
iw6x_error=

sil_iw6x_is_steam() {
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

sil_iw6x_prepare() {   # <game folder>
  local src=${1:-}
  iw6x_dir= iw6x_error=
  if [ "$src" != "/" ]; then src=${src%/}; fi
  if [ -z "$src" ] || [ ! -d "$src" ]; then
    iw6x_error="Choose your Ghosts game folder (the one with iw6mp64_ship.exe or iw6sp64_ship.exe)."
    return 1
  fi
  if sil_iw6x_is_steam "$src"; then
    iw6x_error="IW6X requires its own Ghosts game files (for example downloaded via CB Launcher), not a Steam Library folder. Choose a standalone Ghosts folder instead."
    return 1
  fi
  if [ ! -f "$src/iw6mp64_ship.exe" ] && [ ! -f "$src/iw6sp64_ship.exe" ]; then
    iw6x_error="Choose your Ghosts game folder (the one with iw6mp64_ship.exe or iw6sp64_ship.exe)."
    return 1
  fi
  iw6x_dir=$src
  return 0
}

sil_iw6x_use() {   # <game folder>
  steam_title ghosts mp || { iw6x_error="unknown game: ghosts-mp"; return 1; }
  s_id=ghosts s_part=mp s_own=0 s_client=iw6x s_name=IW6X s_exe=iw6x.exe
  # The Ghosts (IW6X) tab's switches stand in for the shared Ghosts switches.
  IW6_TUNE=${IW6X_TUNE:-1}
  IW6_GPU_ID=${IW6X_GPU_ID:-1}
  IW6_SCREEN=${IW6X_SCREEN:-1}
  STEAM_SCREEN=${IW6X_SCREEN:-1}
  DISPLAY_MODE=${IW6X_DISPLAY_MODE:-1}
  IW6_ASYNC=${IW6X_ASYNC:-1}
  IW6_FRAME_PACING=${IW6X_FRAME_PACING:-1}
  IW6_HWBP64=${IW6X_HWBP64:-1}
  sil_iw6x_prepare "${1:-}"
}
