#!/bin/bash
# Siliconium: scope & macOS-version policy for ntdll.so's Rosetta 2 hot-pages
# runtime patcher (kit/patches/wine-ntdll-rosetta-hot-pages.patch).
#
# In-process patching of /usr/libexec/rosetta/runtime is needed for:
# - Plutonium r5417+'s Themida VM write-fault stalls (macOS 26+ by default)
# - Black Ops III Clean Ops 3.0+'s Themida-packed d3d11.dll write-fault stalls
#   (scope "cleanops", threshold X87_JIT_HOT_PAGES=16; rosetta.c fails closed
#   if a Rosetta runtime build is not recognized).
# Leave it OFF (SIL_ROSETTA_HOT_PAGES=0) by default on macOS < 26 for Plutonium
# and for all other classic launches (vanilla BO3, T7 Patch, BO3 Mod Tools
# without Clean Ops, Steam BO2, Steam Library, Own Files, Battle.net, IW4X,
# CoD4X, IW7-Mod, prewarm, prefix init), while always honoring an explicit
# SIL_ROSETTA_HOT_PAGES or X87_JIT_HOT_PAGES override from the environment or
# settings.conf.

_SIL_RHP_USER_CAPTURED=0
_SIL_RHP_USER_SIL=0
_SIL_RHP_USER_X87=0

sil_rosetta_hot_pages_macos_major() {
  local v="${SIL_MACOS_MAJOR:-}"
  if [ -z "$v" ]; then
    v=$(sw_vers -productVersion 2>/dev/null || true)
    v=${v%%.*}
  fi
  case "$v" in
    ''|*[!0-9]*) printf '0\n' ;;
    *) printf '%s\n' "$v" ;;
  esac
}

# Snapshot whether the caller or settings.conf explicitly set a hot-pages
# override so repeated policy resolution never mistakes an earlier default
# for a user override.
sil_rosetta_hot_pages_capture_user() {
  _SIL_RHP_USER_CAPTURED=1
  _SIL_RHP_USER_SIL=0
  _SIL_RHP_USER_X87=0
  [ -n "${SIL_ROSETTA_HOT_PAGES:-}" ] && _SIL_RHP_USER_SIL=1
  [ -n "${X87_JIT_HOT_PAGES:-}" ] && _SIL_RHP_USER_X87=1
  return 0
}

# Read SIL_ROSETTA_HOT_PAGES / X87_JIT_HOT_PAGES from $home/settings.conf when
# not already set in the environment (for scripts such as steam.sh, battlenet.sh,
# bo3-modtools.sh, and setup-prefix.sh that do not source settings.conf in full).
sil_rosetta_hot_pages_load_settings() {
  local conf="${1:-${home:-}/settings.conf}" line k v
  if [ -f "$conf" ]; then
    while IFS= read -r line || [ -n "${line:-}" ]; do
      line=${line%$'\r'}
      case "$line" in *=*) ;; *) continue ;; esac
      k=${line%%=*}
      v=${line#*=}
      k=${k//[[:space:]]/}
      case "$k" in
        SIL_ROSETTA_HOT_PAGES|X87_JIT_HOT_PAGES)
          v=${v%%#*}
          v=${v%"${v##*[![:space:]]}"}
          v=${v#"${v%%[![:space:]]*}"}
          if [ -z "${!k+x}" ]; then
            export "$k=$v"
          fi ;;
      esac
    done < "$conf"
  fi
  sil_rosetta_hot_pages_capture_user
}

# sil_rosetta_hot_pages_resolve <plutonium|cleanops|other>
# Exports SIL_ROSETTA_HOT_PAGES (0 when disabled by policy, 1 when enabled by
# policy, or verbatim when explicitly overridden) and, for Clean Ops, a lower
# hot-page threshold (X87_JIT_HOT_PAGES=16 unless explicitly overridden) so
# both the current Wine process and any child processes (via __CX_UNIX_*) get
# the exact intended mode.
sil_rosetta_hot_pages_resolve() {
  local scope=${1:-other} major
  [ "${_SIL_RHP_USER_CAPTURED:-0}" = 1 ] || sil_rosetta_hot_pages_capture_user
  if [ "${_SIL_RHP_USER_SIL:-0}" = 1 ] && [ -n "${SIL_ROSETTA_HOT_PAGES:-}" ]; then
    export SIL_ROSETTA_HOT_PAGES
    if [ "${_SIL_RHP_USER_X87:-0}" = 1 ] && [ -n "${X87_JIT_HOT_PAGES:-}" ]; then
      export X87_JIT_HOT_PAGES
    elif [ "$scope" = cleanops ] && [ "$SIL_ROSETTA_HOT_PAGES" != 0 ]; then
      export X87_JIT_HOT_PAGES=16
    fi
    return 0
  fi
  if [ "${_SIL_RHP_USER_X87:-0}" = 1 ] && [ -n "${X87_JIT_HOT_PAGES:-}" ]; then
    export X87_JIT_HOT_PAGES
    unset SIL_ROSETTA_HOT_PAGES
    return 0
  fi
  if [ "$scope" = cleanops ]; then
    export SIL_ROSETTA_HOT_PAGES=1
    export X87_JIT_HOT_PAGES=16
    return 0
  fi
  unset X87_JIT_HOT_PAGES
  major=$(sil_rosetta_hot_pages_macos_major)
  if [ "$scope" = plutonium ] && [ "$major" -ge 26 ] 2>/dev/null; then
    export SIL_ROSETTA_HOT_PAGES=1
  else
    export SIL_ROSETTA_HOT_PAGES=0
  fi
}
