# Siliconium: Shared Bash 3.2-safe DX12 displaymode & macOS Game Mode helpers.
# Sourced by bo7-kronos.sh, mw4.sh, mw19.sh, iw8mod.sh, bo6.sh, and coldwar.sh.
# Compatible with `set -euo pipefail`.
#
# Bash 3.2 trap safety rule:
#   Callers MUST keep dm_pid, dm_switched, dm_bin, and gpctl in script scope
#   (NEVER `local` inside a launching function), because macOS Bash 3.2 unwinds
#   function locals before executing EXIT traps.

sil_dx12_gamemode() {   # <on|auto> [gpctl_bin]
  local mode=${1:-auto}
  local gpctl="${2:-${SIL_GAMEPOLICYCTL_BIN:-/Applications/Xcode.app/Contents/Developer/usr/bin/gamepolicyctl}}"
  if [ -n "$gpctl" ] && [ -x "$gpctl" ]; then
    "$gpctl" game-mode set "$mode" >/dev/null 2>&1 || true
  fi
}

# Return 0 if a `stop` command should run displaymode/Game Mode restore
# (always on default Siliconium home, or in tests that stub SIL_DISPLAYMODE_BIN
# or already created displaymode.log).
sil_dx12_display_should_restore_on_stop() {   # <home_dir>
  local hdir=${1:-}
  [ "$hdir" = "$HOME/Library/Application Support/Siliconium" ] ||
    [ -n "${SIL_DISPLAYMODE_BIN:-}" ] ||
    { [ -n "$hdir" ] && [ -f "$hdir/logs/displaymode.log" ]; }
}

# Clear any orphaned displaymode hold before querying current desktop dimensions.
# mode: "always" (default for mw4/mw19/bo7/iw8) restores even if no hold was running;
#       "if_killed" (bo6/coldwar) restores only if an orphaned hold process was terminated.
sil_dx12_display_clear_stale() {   # <dm_bin> <home_dir> <kit_dir> [always|if_killed]
  local dm=${1:-} hdir=${2:-} kdir=${3:-} mode=${4:-always}
  [ -n "$dm" ] && [ -x "$dm" ] || return 0
  if [ "$hdir" = "$HOME/Library/Application Support/Siliconium" ] &&
     [ -n "$kdir" ] && [ "$dm" = "$kdir/tools/displaymode" ]; then
    if pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null; then
      sleep 0.2
      if [ -d "$hdir/logs" ] && [ ! -L "$hdir/logs" ] && [ ! -L "$hdir/logs/displaymode.log" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm" restore >> "$hdir/logs/displaymode.log" 2>&1 || true
      else
        env -u DYLD_INSERT_LIBRARIES "$dm" restore >/dev/null 2>&1 || true
      fi
    elif [ "$mode" = "always" ]; then
      if [ -d "$hdir/logs" ] && [ ! -L "$hdir/logs" ] && [ ! -L "$hdir/logs/displaymode.log" ]; then
        env -u DYLD_INSERT_LIBRARIES "$dm" restore >> "$hdir/logs/displaymode.log" 2>&1 || true
      else
        env -u DYLD_INSERT_LIBRARIES "$dm" restore >/dev/null 2>&1 || true
      fi
    fi
  fi
}

# Query current desktop dimensions into caller-scoped cur_w, cur_h, cur_hz.
sil_dx12_display_current() {   # <dm_bin>
  local dm=${1:-}
  cur_w=1920
  cur_h=1080
  cur_hz=60
  if [ -n "$dm" ] && [ -x "$dm" ]; then
    read -r cur_w cur_h cur_hz < <(env -u DYLD_INSERT_LIBRARIES "$dm" current 2>/dev/null || echo "1920 1080 60") || true
    case "${cur_w:-}" in ''|*[!0-9]*) cur_w=1920 ;; esac
    case "${cur_h:-}" in ''|*[!0-9]*) cur_h=1080 ;; esac
    case "${cur_hz:-}" in ''|*[!0-9]*) cur_hz=60 ;; esac
  fi
}

# Run `displaymode plan <w> <h>` with SIL_KEEP_UNSCALED=0.
# Sets caller-scoped sil_plan_w, sil_plan_h, sil_plan_hz, sil_plan_kind.
# Returns:
#   0 = 1x mode planned and available
#   2 = displaymode confirmed 1x unavailable (plan_kind=none)
#   1 = displaymode absent or plan invocation failed
sil_dx12_display_plan() {   # <dm_bin> <w> <h> [log_file] [title_label] [cur_w] [cur_h]
  local dm=${1:-} req_w=${2:-} req_h=${3:-} logf=${4:-} title=${5:-} cw=${6:-} ch=${7:-}
  local mode_plan=""
  sil_plan_w="" sil_plan_h="" sil_plan_hz="" sil_plan_kind=""
  [ -n "$dm" ] && [ -x "$dm" ] || return 1
  if ! mode_plan=$(env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm" plan "$req_w" "$req_h" 2>/dev/null); then
    return 1
  fi
  read -r sil_plan_w sil_plan_h sil_plan_hz sil_plan_kind _ <<< "$mode_plan"
  if [ "${sil_plan_kind:-none}" = "none" ]; then
    if [ -n "$title" ] && [ -n "$logf" ] && [ -d "${logf%/*}" ] && [ ! -L "${logf%/*}" ] && [ ! -L "$logf" ]; then
      printf '%s: %sx%s at 1x unavailable. Keeping %sx%s desktop.\n' \
        "$title" "$req_w" "$req_h" "${cw:-$req_w}" "${ch:-$req_h}" >> "$logf" 2>/dev/null || true
    fi
    return 2
  fi
  return 0
}

# Start a 1x displaymode hold in the background and poll `displaymode info`
# until desktop dimensions & 1x kind match (or up to 30 x 0.1s ticks).
# Updates script/caller-scoped dm_pid and dm_switched (NEVER declare them local!).
# check_mode: "wh" (default: check desktop_width, desktop_height, desktop_kind=1x)
#             "w"  (mw19/iw8: check desktop_width & desktop_kind=1x)
#             "1x" (bo7 direct: check desktop_kind=1x)
sil_dx12_display_hold() {   # <dm_bin> <w> <h> <log_file> [title_label] [parent_pid] [check_mode]
  local dm=${1:-} w=${2:-} h=${3:-} logf=${4:-} title=${5:-} ppid=${6:-$$} check_mode=${7:-wh}
  local i=0 ready=0 log_out="/dev/null"
  dm_pid=""
  dm_switched=0
  if [ -n "$logf" ] && [ -d "${logf%/*}" ] && [ ! -L "${logf%/*}" ] && [ ! -L "$logf" ]; then
    log_out="$logf"
  fi
  if [ -n "$dm" ] && [ -x "$dm" ]; then
    dm_switched=1
    env -u DYLD_INSERT_LIBRARIES SIL_KEEP_UNSCALED=0 "$dm" "$w" "$h" "$ppid" >> "$log_out" 2>&1 &
    dm_pid=$!
    while [ "$i" -lt 30 ]; do
      kill -0 "$dm_pid" 2>/dev/null || break
      if env -u DYLD_INSERT_LIBRARIES "$dm" info 2>/dev/null |
         awk -v w="$w" -v h="$h" -v cm="$check_mode" '
           $0 == "desktop_width=" w  { width = 1 }
           $0 == "desktop_height=" h { height = 1 }
           $0 == "desktop_kind=1x"   { unscaled = 1 }
           END {
             if (cm == "1x") exit !unscaled
             if (cm == "w")  exit !(width && unscaled)
             exit !(width && height && unscaled)
           }
         ' && kill -0 "$dm_pid" 2>/dev/null; then
        ready=1
        break
      fi
      sleep 0.1
      i=$((i + 1))
    done
  fi
  if [ "$ready" = 0 ] && [ -n "$title" ] && [ "$log_out" != "/dev/null" ]; then
    printf '%s could not confirm %sx%s at 1x. Continuing with the current display mode.\n' \
      "$title" "$w" "$h" >> "$log_out" 2>/dev/null || true
  fi
  return 0
}

# Quiesce Game Mode (auto) and any live default-home displaymode hold processes.
sil_dx12_display_quiesce() {   # <dm_bin> [gpctl_bin] [home_dir] [kit_dir] [dm_pid] [quiesce_global]
  local dm=${1:-} gpctl=${2:-} hdir=${3:-} kdir=${4:-} dpid=${5:-} qglobal=${6:-1}
  local ri=0
  sil_dx12_gamemode auto "$gpctl"
  if [ -n "$dpid" ] && kill -0 "$dpid" 2>/dev/null; then
    kill -TERM "$dpid" 2>/dev/null || true
    wait "$dpid" 2>/dev/null || true
  fi
  if [ "$qglobal" = 1 ] && [ -n "$dm" ] && [ -x "$dm" ] &&
     [ "$hdir" = "$HOME/Library/Application Support/Siliconium" ] &&
     [ -n "$kdir" ] && [ "$dm" = "$kdir/tools/displaymode" ]; then
    pkill -TERM -f '/tools/displaymode [0-9]' 2>/dev/null || true
    while [ "$ri" -lt 25 ]; do
      pgrep -qf '/tools/displaymode [0-9]' 2>/dev/null || break
      sleep 0.15
      ri=$((ri + 1))
    done
  fi
}

# Unified HiDPI-first restore BEFORE restore-gamma + Game Mode auto restore.
# Respects dm_switched_gate (default 1; pass 0 to skip displaymode calls when no
# mode switch occurred while still resetting Game Mode to auto).
sil_dx12_display_restore() {   # <dm_bin> [gpctl_bin] [home_dir] [kit_dir] [dm_pid] [dm_switched_gate] [quiesce_global]
  local dm=${1:-} gpctl=${2:-} hdir=${3:-} kdir=${4:-} dpid=${5:-} gate=${6:-1} qglobal=${7:-1}
  sil_dx12_display_quiesce "$dm" "$gpctl" "$hdir" "$kdir" "$dpid" "$qglobal"
  if [ "$gate" = 1 ] && [ -n "$dm" ] && [ -x "$dm" ]; then
    if [ -n "$hdir" ] && [ -d "$hdir/logs" ] && [ ! -L "$hdir/logs" ] && [ ! -L "$hdir/logs/displaymode.log" ]; then
      env -u DYLD_INSERT_LIBRARIES "$dm" restore >> "$hdir/logs/displaymode.log" 2>&1 || true
    else
      env -u DYLD_INSERT_LIBRARIES "$dm" restore >/dev/null 2>&1 || true
    fi
    env -u DYLD_INSERT_LIBRARIES "$dm" restore-gamma 2>/dev/null || true
  fi
}
