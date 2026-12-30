# Siliconium: Unified controller environment, SDL2 winebus verification, and
# diagnostic logging for DX12 / GPTK 4 CrossArchitecture & Rosetta pipelines.
#
# Why SDL_JOYSTICK_HIDAPI is NEVER forced to 0:
#   - Wine 12's background winedevice.exe runs with LSUIElement=1 and no
#     NSApplication; SDL 2.32.10's MFI (GCController) backend cannot discover
#     Bluetooth pads without an active app lifecycle, while DARWIN IOKit skips
#     controllers supported by GCController.
#   - When macOS Input Monitoring is absent, SDL2's HIDAPI driver fails
#     IOHIDDeviceOpen cleanly on Bluetooth (leaving device->driver == NULL)
#     without blocking wired USB controllers. Forcing SDL_JOYSTICK_HIDAPI=0
#     needlessly breaks wired USB PS4/PS5/Switch controllers too.
#   - PS4 Bluetooth rumble (report 0x11) and PS5 DualSense / Edge Bluetooth
#     enhanced mode & rumble (report 0x31) default ON (1) to prevent SDL
#     2.32.10's 500 ms BT DualSense idle disconnect bug, fix the USB >16 ms
#     cold-open race, and restore Bluetooth rumble via SDL's async
#     _SDL_HIDAPI_RumbleThread. Opt out via SIL_PS_BT_RUMBLE=0,
#     SIL_PS4_BT_RUMBLE=0, SIL_PS5_BT_RUMBLE=0, or explicit
#     SDL_JOYSTICK_HIDAPI_PS{4,5}_RUMBLE=0 (for third-party DS4 clones).

_sil_ca_src="${BASH_SOURCE[0]}"
if [[ "$_sil_ca_src" == */* ]]; then _sil_ca_raw="${_sil_ca_src%/*}"; else _sil_ca_raw="."; fi
_sil_ca_dir=$(cd "$_sil_ca_raw" 2>/dev/null && pwd) || _sil_ca_dir="${kit:-}/tools"
[ -f "$_sil_ca_dir/gamecontrollerdb.sh" ] && . "$_sil_ca_dir/gamecontrollerdb.sh"

sil_ca_probe_input_monitoring() {
  case "${SIL_INPUT_MONITORING:-}" in
    0|1) printf '%s\n' "$SIL_INPUT_MONITORING"; return 0 ;;
  esac
  local xs="${SIL_XCODE_SELECT_BIN:-/usr/bin/xcode-select}"
  local py="${SIL_PYTHON3_BIN:-/usr/bin/python3}"
  # /usr/bin/python3 on macOS is an xcselect shim; guard with xcode-select -p
  # so Macs without Xcode Command Line Tools never hit a failing stub or prompt.
  if [ -x "$xs" ] && "$xs" -p >/dev/null 2>&1 && [ -x "$py" ]; then
    if "$py" -I -c 'import ctypes, sys; cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics"); cg.CGPreflightListenEventAccess.restype = ctypes.c_bool; sys.exit(0 if cg.CGPreflightListenEventAccess() else 1)' 2>/dev/null; then
      printf '1\n'
      return 0
    fi
    printf '0\n'
    return 0
  fi
  printf 'unknown\n'
}

sil_ca_setup_controller_env() {
  local im
  im=$(sil_ca_probe_input_monitoring)
  export SIL_INPUT_MONITORING="$im"

  export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS="${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS:-1}"
  if declare -F sil_configure_sdl_gamecontrollerdb >/dev/null 2>&1; then
    sil_configure_sdl_gamecontrollerdb
  fi

  # Use physical Xbox/PlayStation button positions on Nintendo Switch / GameCube /
  # 8BitDo Switch-mode pads by default (matches CoD prompts & muscle memory);
  # opt into printed Nintendo A/B & X/Y labels via SIL_NINTENDO_BUTTON_LABELS=1
  # or an explicit SDL_GAMECONTROLLER_USE_BUTTON_LABELS override. Zero effect on PS/Xbox.
  if [ -n "${SDL_GAMECONTROLLER_USE_BUTTON_LABELS:-}" ]; then
    export SDL_GAMECONTROLLER_USE_BUTTON_LABELS
  elif [ "${SIL_NINTENDO_BUTTON_LABELS:-0}" = "1" ]; then
    export SDL_GAMECONTROLLER_USE_BUTTON_LABELS=1
  else
    export SDL_GAMECONTROLLER_USE_BUTTON_LABELS=0
  fi

  # Never force SDL_JOYSTICK_HIDAPI=0; only honor an explicit caller override.
  # Keep SDL_JOYSTICK_MFI and SDL_JOYSTICK_IOKIT untouched so macOS-native MFi/BLE
  # controllers retain fallback support.
  if [ "${SDL_JOYSTICK_HIDAPI:-}" != "0" ]; then
    export SDL_JOYSTICK_HIDAPI_PS3="${SDL_JOYSTICK_HIDAPI_PS3:-1}"
    export SDL_JOYSTICK_HIDAPI_PS4="${SDL_JOYSTICK_HIDAPI_PS4:-1}"
    export SDL_JOYSTICK_HIDAPI_PS5="${SDL_JOYSTICK_HIDAPI_PS5:-1}"
    export SDL_JOYSTICK_HIDAPI_SWITCH="${SDL_JOYSTICK_HIDAPI_SWITCH:-1}"
    export SDL_JOYSTICK_HIDAPI_JOY_CONS="${SDL_JOYSTICK_HIDAPI_JOY_CONS:-1}"
    export SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS="${SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS:-1}"
    export SDL_JOYSTICK_HIDAPI_GAMECUBE="${SDL_JOYSTICK_HIDAPI_GAMECUBE:-1}"
    export SDL_JOYSTICK_HIDAPI_STADIA="${SDL_JOYSTICK_HIDAPI_STADIA:-1}"
    export SDL_JOYSTICK_HIDAPI_LUNA="${SDL_JOYSTICK_HIDAPI_LUNA:-1}"
    export SDL_JOYSTICK_HIDAPI_XBOX="${SDL_JOYSTICK_HIDAPI_XBOX:-1}"

    # PS4 BT rumble (report 0x11) defaults ON (1) to restore DS4 Bluetooth
    # haptics via SDL 2.32.10's async _SDL_HIDAPI_RumbleThread. Opt out via
    # SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=0, SIL_PS4_BT_RUMBLE=0, or
    # SIL_PS_BT_RUMBLE=0 (for third-party DS4 clones that reject 0x11 reports).
    local ps4_bt="${SIL_PS4_BT_RUMBLE:-${SIL_PS_BT_RUMBLE:-1}}"
    if [ -n "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ]; then
      export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE
    elif [ "$ps4_bt" = "0" ]; then
      unset SDL_JOYSTICK_HIDAPI_PS4_RUMBLE
    else
      export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE=1
    fi

    # PS5 DualSense / Edge BT enhanced mode & rumble (report 0x31) defaults ON (1):
    # fixes SDL 2.32.10's 500 ms BT idle disconnect bug (HIDAPI_DriverPS5_UpdateDevice),
    # fixes the wired USB >16 ms first-packet misclassification race, and enables BT
    # rumble via async _SDL_HIDAPI_RumbleThread. Opt out via
    # SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=0, SIL_PS5_BT_RUMBLE=0, or SIL_PS_BT_RUMBLE=0.
    local ps5_bt="${SIL_PS5_BT_RUMBLE:-${SIL_PS_BT_RUMBLE:-1}}"
    if [ -n "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ]; then
      export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE
    elif [ "$ps5_bt" = "0" ]; then
      unset SDL_JOYSTICK_HIDAPI_PS5_RUMBLE
    else
      export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE=1
    fi
  fi
}

sil_ca_winebus_has_sdl() {   # <engine_dir>
  local wb="${1:-}/lib/wine/aarch64-unix/winebus.so"
  [ -f "$wb" ] || return 1
  # Guard LHS with || true so grep -Fq's early exit never triggers SIGPIPE under set -o pipefail.
  { /usr/bin/strings "$wb" 2>/dev/null || true; } | grep -Fq 'SDL_Init'
}

sil_ca_controller_log_summary() {   # [engine_dir]
  local eng="${1:-}" im hid ps4r ps5r wbs="missing" ctrls
  im="${SIL_INPUT_MONITORING:-}"
  case "$im" in
    0|1|unknown) ;;
    *) im=$(sil_ca_probe_input_monitoring) ;;
  esac
  if [ -n "${SDL_JOYSTICK_HIDAPI+x}" ] && [ -n "${SDL_JOYSTICK_HIDAPI}" ]; then
    hid="$SDL_JOYSTICK_HIDAPI"
  else
    hid="auto"
  fi
  ps4r="${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:-0}"
  ps5r="${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE:-0}"
  if [ -n "$eng" ]; then
    if [ -f "$eng/lib/wine/aarch64-unix/winebus.so" ]; then
      if sil_ca_winebus_has_sdl "$eng"; then
        wbs="1"
      else
        wbs="0"
      fi
    elif [ -f "$eng/lib/wine/x86_64-unix/winebus.so" ]; then
      if { /usr/bin/strings "$eng/lib/wine/x86_64-unix/winebus.so" 2>/dev/null || true; } | grep -Fq 'SDL_Init'; then
        wbs="1"
      else
        wbs="0"
      fi
    fi
  fi
  printf 'input_mon=%s sdl_hidapi=%s ps4_rumble=%s ps5_rumble=%s winebus_sdl=%s' "$im" "$hid" "$ps4r" "$ps5r" "$wbs"
  ctrls="${SIL_CONTROLLERS:-}"
  if [ -n "$ctrls" ]; then
    # Sanitize control/whitespace characters in pure Bash 3.2 (no external deps).
    ctrls=${ctrls//$'\r'/}
    ctrls=${ctrls//$'\n'/ }
    ctrls=${ctrls//$'\t'/ }
    ctrls=${ctrls// /_}
    printf ' controllers=%s' "$ctrls"
  fi
}
