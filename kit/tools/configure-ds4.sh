# Universal WineBus / SDL2 controller configuration for classic, Steam, Own,
# Plutonium, and Battle.net prefixes. Provides:
#   configure_ds4_env                     - export universal SDL2 HIDAPI + rumble + stick vars
#   configure_ds4_xinput [pfx] [wine] [log] - write WineBus registry (marker version=3)
#   configure_ds4_cx_env [pfx]            - mirror managed vars as __CX_UNIX_* into user.reg
#   sil_log_controller_preflight <log> <pad> [mod]

CONFIGURE_DS4_CX_VARS="SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS SDL_JOYSTICK_HIDAPI SDL_JOYSTICK_HIDAPI_PS4 SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS3 SDL_JOYSTICK_HIDAPI_SWITCH SDL_JOYSTICK_HIDAPI_JOY_CONS SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS SDL_JOYSTICK_HIDAPI_GAMECUBE SDL_JOYSTICK_HIDAPI_STADIA SDL_JOYSTICK_HIDAPI_LUNA SDL_JOYSTICK_HIDAPI_XBOX SDL_JOYSTICK_HIDAPI_PS4_RUMBLE SDL_JOYSTICK_HIDAPI_PS5_RUMBLE SDL_GAMECONTROLLER_USE_BUTTON_LABELS SDL_GAMECONTROLLERCONFIG_FILE SIL_BATCH_SDL_STICKS"

_sil_ds4_src="${BASH_SOURCE[0]}"
if [[ "$_sil_ds4_src" == */* ]]; then _sil_ds4_raw="${_sil_ds4_src%/*}"; else _sil_ds4_raw="."; fi
_sil_ds4_dir=$(cd "$_sil_ds4_raw" 2>/dev/null && pwd) || _sil_ds4_dir="${kit:-}/tools"
[ -f "$_sil_ds4_dir/gamecontrollerdb.sh" ] && . "$_sil_ds4_dir/gamecontrollerdb.sh"

# WineBus loads SDL inside background winedevice.exe (sometimes at prefix prewarm).
# Keep background joystick events active across Steam/game focus transitions,
# enable SDL's built-in HIDAPI drivers across PlayStation/Nintendo/Xbox/Stadia/
# Luna/GameCube controllers, leave PS4/PS5 rumble hints unset by default on Classic
# Wine (where sdl2-compat aliases both to SDL3's global SDL_JOYSTICK_ENHANCED_REPORTS
# and 3-layer async rumble is active, while honoring explicit SIL_PS4_BT_RUMBLE=0|1
# / SIL_PS5_BT_RUMBLE=0|1 overrides), keep positional ABXY on Nintendo controllers,
# and enable 1 kHz stick batching, while honoring explicit caller or global opt-outs.
configure_ds4_env() {
  local v val
  if [ -z "${SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS+x}" ]; then
    export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS=1
  else
    export SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS
  fi

  if [ -z "${SDL_JOYSTICK_HIDAPI+x}" ]; then
    export SDL_JOYSTICK_HIDAPI=1
  else
    export SDL_JOYSTICK_HIDAPI
  fi
  if [ "${SDL_JOYSTICK_HIDAPI:-1}" != 0 ]; then
    for v in SDL_JOYSTICK_HIDAPI_PS4 SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS3 \
             SDL_JOYSTICK_HIDAPI_SWITCH SDL_JOYSTICK_HIDAPI_JOY_CONS \
             SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS SDL_JOYSTICK_HIDAPI_GAMECUBE \
             SDL_JOYSTICK_HIDAPI_STADIA SDL_JOYSTICK_HIDAPI_LUNA SDL_JOYSTICK_HIDAPI_XBOX; do
      if eval "[ -z \"\${${v}+x}\" ]"; then
        export "$v=1"
        eval "_sil_ds4_def_${v}=1"
      else
        export "$v"
      fi
    done
  else
    for v in SDL_JOYSTICK_HIDAPI_PS4 SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS3 \
             SDL_JOYSTICK_HIDAPI_SWITCH SDL_JOYSTICK_HIDAPI_JOY_CONS \
             SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS SDL_JOYSTICK_HIDAPI_GAMECUBE \
             SDL_JOYSTICK_HIDAPI_STADIA SDL_JOYSTICK_HIDAPI_LUNA SDL_JOYSTICK_HIDAPI_XBOX; do
      eval "val=\${_sil_ds4_def_${v}:-}"
      if [ "$val" = 1 ]; then
        unset "$v"
        eval "unset _sil_ds4_def_${v}"
      fi
    done
  fi

  # Classic Wine ships sdl2-compat (2.32.64) -> libSDL3.0.dylib (SDL 3.4.8),
  # which aliases BOTH SDL_JOYSTICK_HIDAPI_PS4_RUMBLE and
  # SDL_JOYSTICK_HIDAPI_PS5_RUMBLE onto SDL3's single global hint
  # SDL_JOYSTICK_ENHANCED_REPORTS. Forcing either to 0 kills rumble on
  # Bluetooth DS4, Bluetooth DualSense/Edge, AND Nintendo Switch Pro/Joy-Con
  # (both USB and BT). Because Classic Wine already ships 3-layer async rumble
  # (xinput rumble_thread_proc + winebus.sys write_cs + SDL3 rumble thread),
  # leave both unset by default so configure_ds4_cx_env prunes any stale ="0"
  # entries from user.reg and CrossOver winebus.so enables enhanced reports.
  # Explicit opt-out/opt-in (SIL_PS4_BT_RUMBLE=0|1, SIL_PS5_BT_RUMBLE=0|1) and
  # caller SDL_JOYSTICK_HIDAPI_PS{4,5}_RUMBLE overrides are still honored.
  if [ -z "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE+x}" ] ||
     { [ "${_sil_ds4_def_ps4_rumble:-0}" = 1 ] && [ "${SDL_JOYSTICK_HIDAPI_PS4_RUMBLE:-}" = "${_sil_ds4_val_ps4_rumble:-}" ]; }; then
    case "${SIL_PS4_BT_RUMBLE:-}" in
      0|1)
        val=$SIL_PS4_BT_RUMBLE
        export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE="$val"
        _sil_ds4_def_ps4_rumble=1
        _sil_ds4_val_ps4_rumble=$val ;;
      *)
        unset SDL_JOYSTICK_HIDAPI_PS4_RUMBLE
        _sil_ds4_def_ps4_rumble=0
        _sil_ds4_val_ps4_rumble= ;;
    esac
  else
    export SDL_JOYSTICK_HIDAPI_PS4_RUMBLE
    _sil_ds4_def_ps4_rumble=0
  fi

  if [ -z "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE+x}" ] ||
     { [ "${_sil_ds4_def_ps5_rumble:-0}" = 1 ] && [ "${SDL_JOYSTICK_HIDAPI_PS5_RUMBLE:-}" = "${_sil_ds4_val_ps5_rumble:-}" ]; }; then
    case "${SIL_PS5_BT_RUMBLE:-}" in
      0|1)
        val=$SIL_PS5_BT_RUMBLE
        export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE="$val"
        _sil_ds4_def_ps5_rumble=1
        _sil_ds4_val_ps5_rumble=$val ;;
      *)
        unset SDL_JOYSTICK_HIDAPI_PS5_RUMBLE
        _sil_ds4_def_ps5_rumble=0
        _sil_ds4_val_ps5_rumble= ;;
    esac
  else
    export SDL_JOYSTICK_HIDAPI_PS5_RUMBLE
    _sil_ds4_def_ps5_rumble=0
  fi

  # Positional ABXY (bottom=A/Jump, right=B/Crouch) on Nintendo controllers
  # unless explicitly opted in via SIL_NINTENDO_BUTTON_LABELS=1.
  if [ -z "${SDL_GAMECONTROLLER_USE_BUTTON_LABELS+x}" ] ||
     { [ "${_sil_ds4_def_labels:-0}" = 1 ] && [ "${SDL_GAMECONTROLLER_USE_BUTTON_LABELS:-}" = "${_sil_ds4_val_labels:-}" ]; }; then
    val="${SIL_NINTENDO_BUTTON_LABELS:-0}"
    export SDL_GAMECONTROLLER_USE_BUTTON_LABELS="$val"
    _sil_ds4_def_labels=1
    _sil_ds4_val_labels=$val
  else
    export SDL_GAMECONTROLLER_USE_BUTTON_LABELS
    _sil_ds4_def_labels=0
  fi

  if declare -F sil_configure_sdl_gamecontrollerdb >/dev/null 2>&1; then
    sil_configure_sdl_gamecontrollerdb
  fi

  if [ -z "${SIL_BATCH_SDL_STICKS+x}" ] ||
     { [ "${_sil_ds4_def_batch:-0}" = 1 ] && [ "${SIL_BATCH_SDL_STICKS:-}" = "${_sil_ds4_val_batch:-}" ]; }; then
    if [ "${SDL_STICKS:-${SWITCH_STICKS:-1}}" = 0 ]; then
      val=0
    else
      val=1
    fi
    export SIL_BATCH_SDL_STICKS="$val"
    _sil_ds4_def_batch=1
    _sil_ds4_val_batch=$val
  else
    export SIL_BATCH_SDL_STICKS
    _sil_ds4_def_batch=0
  fi
}

# Apply defaults immediately when sourced (preserving top-level compatibility).
configure_ds4_env

# Mirror all managed SDL2 / stick-batching controller environment variables into
# <prefix>/user.reg [Environment] as __CX_UNIX_<VAR> so background winedevice.exe
# (winebus.so) always inherits them across prewarm, Steam, Own, and Plutonium.
# Safe and idempotent when wineserver is stopped; no-ops if user.reg is absent.
configure_ds4_cx_env() {   # [prefix]
  local pfx=${1:-${WINEPREFIX:-}} reg
  [ -n "$pfx" ] || return 1
  reg="$pfx/user.reg"
  [ -f "$reg" ] || return 0
  /usr/bin/python3 -I - "$reg" \
    SDL_JOYSTICK_ALLOW_BACKGROUND_EVENTS SDL_JOYSTICK_HIDAPI \
    SDL_JOYSTICK_HIDAPI_PS4 SDL_JOYSTICK_HIDAPI_PS5 SDL_JOYSTICK_HIDAPI_PS3 \
    SDL_JOYSTICK_HIDAPI_SWITCH SDL_JOYSTICK_HIDAPI_JOY_CONS \
    SDL_JOYSTICK_HIDAPI_COMBINE_JOY_CONS SDL_JOYSTICK_HIDAPI_GAMECUBE \
    SDL_JOYSTICK_HIDAPI_STADIA SDL_JOYSTICK_HIDAPI_LUNA SDL_JOYSTICK_HIDAPI_XBOX \
    SDL_JOYSTICK_HIDAPI_PS4_RUMBLE SDL_JOYSTICK_HIDAPI_PS5_RUMBLE \
    SDL_GAMECONTROLLER_USE_BUTTON_LABELS SDL_GAMECONTROLLERCONFIG_FILE \
    SIL_BATCH_SDL_STICKS <<'PY'
import os, sys, tempfile, time

reg_path = sys.argv[1]
var_names = sys.argv[2:]

def escape_reg_str(s):
    return s.replace("\\", "\\\\").replace('"', '\\"')

def parse_val_line(line):
    if not line.startswith('"'):
        return None
    i, n = 1, len(line)
    while i < n:
        c = line[i]
        if c == '\\' and i + 1 < n:
            i += 2
            continue
        if c == '"':
            if i + 1 < n and line[i + 1] == '=':
                return line[1:i], line[i + 2:]
            return None
        i += 1
    return None

try:
    with open(reg_path, "rb") as f:
        raw = f.read()
except OSError:
    sys.exit(1)

text = raw.decode("utf-8", errors="surrogateescape")
lines = text.splitlines()
if not lines or lines[0] != "WINE REGISTRY Version 2":
    sys.exit(1)

desired = {}
desired_order = []
for v in var_names:
    key = "__CX_UNIX_" + v
    klow = key.lower()
    val = os.environ.get(v)
    if val is not None and val != "":
        vline = '"%s"="%s"' % (key, escape_reg_str(val))
    else:
        vline = None
    desired[klow] = vline
    desired_order.append(klow)

out = []
cur_sec = None
handled_env = False
pending = {}

def flush_pending():
    global pending
    if not pending:
        return
    blanks = []
    while out and out[-1] == "":
        blanks.append(out.pop())
    for klow in desired_order:
        if klow in pending:
            vline = pending.pop(klow)
            if vline is not None:
                out.append(vline)
    out.extend(reversed(blanks))
    pending = {}

for line in lines:
    if line.startswith("["):
        flush_pending()
        r = line.rfind("]")
        cur_sec = line[1:r].replace("\\\\", "\\").lower() if r > 1 else None
        out.append(line)
        if cur_sec == "environment" and not handled_env:
            handled_env = True
            pending = dict(desired)
        continue
    if cur_sec == "environment" and line.startswith('"'):
        parsed = parse_val_line(line)
        if parsed is not None:
            klow = parsed[0].lower()
            if klow in pending:
                vline = pending.pop(klow)
                if vline is not None:
                    out.append(vline)
                continue
            if handled_env and klow in desired:
                continue
    out.append(line)

flush_pending()

if not handled_env:
    adds = [desired[k] for k in desired_order if desired[k] is not None]
    if adds:
        if out and out[-1] != "":
            out.append("")
        out.append("[Environment] %s" % int(time.time()))
        out.extend(adds)
        out.append("")

payload = ("\n".join(out) + "\n").encode("utf-8", errors="surrogateescape")
if payload == raw:
    sys.exit(0)

folder = os.path.dirname(os.path.abspath(reg_path))
fd, tmp = tempfile.mkstemp(prefix=".sil-cxenv-", dir=folder)
try:
    with os.fdopen(fd, "wb") as f:
        f.write(payload)
    try:
        os.chmod(tmp, os.stat(reg_path).st_mode & 0o777)
    except OSError:
        pass
    os.replace(tmp, reg_path)
except OSError:
    try:
        os.unlink(tmp)
    except OSError:
        pass
    sys.exit(1)
PY
}

# Wine normally prefers raw HID for Sony controllers and leaves global WineBus
# SDL/controller mapping implicit. Enable SDL + Map Controllers + DisableHidraw
# globally and disable per-device Hidraw for Sony and Nintendo PIDs so every
# controller (USB and Bluetooth) maps uniformly through SDL2 -> XInput.
# Call only when the prefix can be restarted and before starting its game.
configure_ds4_xinput() {   # [prefix] [wine] [log]
  local pfx=${1:-${WINEPREFIX:-}} wbin=${2:-${wine:-}} log=${3:-}
  local ws=${WINESERVER:-}
  if [ -z "$ws" ] && [ -n "$wbin" ]; then
    ws="$(dirname "$wbin")/wineserver"
  fi
  [ -n "$pfx" ] && [ -n "$wbin" ] && [ -n "$ws" ] || return 1

  local marker="$pfx/.sil-ds4-xinput" version=3 status staged
  # v1: DS4 only; v2: Sony 5 PIDs; v3: global WineBus SDL/DisableHidraw/Map Controllers + Sony/Nintendo PIDs.
  [ -f "$marker" ] && [ "$(cat "$marker" 2>/dev/null)" = "$version" ] && return 0

  if (
    export WINEPREFIX="$pfx" WINESERVER="$ws"
    local base='HKLM\System\CurrentControlSet\Services\WineBus'
    local key name dev result i
    local gnames=("Enable SDL" "DisableHidraw" "Map Controllers")
    local gexpected=()
    # Sony: PS3, DS4 v1, Access/Dongle, DS4 v2, DS4 USB Adapter, DualSense, DualSense Edge.
    # Nintendo: GameCube Adapter, Joy-Con L/R/Grip, Switch Pro, Online controllers.
    local devs=(
      054c/0268 054c/05c4 054c/05c5 054c/09cc 054c/0ba0 054c/0ce6 054c/0df2
      057e/0337 057e/2006 057e/2007 057e/2008 057e/2009 057e/200e
    )
    local dexpected=()

    for name in "${gnames[@]}"; do
      # Keep explicit overrides in imported or hand-configured prefixes.
      if result=$("$wbin" reg query "$base" /v "$name" 2>/dev/null); then
        grep -Eiq "^[[:space:]]*${name}[[:space:]]+REG_[[:alnum:]_]+" <<< "$result" || exit 1
      else
        "$wbin" reg add "$base" /v "$name" /t REG_DWORD /d 1 /f >/dev/null 2>&1 || exit 1
        result=$("$wbin" reg query "$base" /v "$name" 2>/dev/null) || exit 1
        grep -Eiq "^[[:space:]]*${name}[[:space:]]+REG_DWORD[[:space:]]+0x0*1[[:space:]]*$" <<< "$result" || exit 1
      fi
      gexpected+=("$result")
    done

    for dev in "${devs[@]}"; do
      key="${base}\\Devices\\${dev}"
      if result=$("$wbin" reg query "$key" /v Hidraw 2>/dev/null); then
        # Some broken Wine invocations succeed with no output and no effect.
        # Do not treat that as a saved value or mark the migration complete.
        grep -Eiq '^[[:space:]]*Hidraw[[:space:]]+REG_[[:alnum:]_]+' <<< "$result" || exit 1
      else
        "$wbin" reg add "$key" /v Hidraw /t REG_DWORD /d 0 /f >/dev/null 2>&1 || exit 1
        result=$("$wbin" reg query "$key" /v Hidraw 2>/dev/null) || exit 1
        grep -Eiq '^[[:space:]]*Hidraw[[:space:]]+REG_DWORD[[:space:]]+0x0+[[:space:]]*$' <<< "$result" || exit 1
      fi
      dexpected+=("$result")
    done

    # Flush, restart, and read back: a successful reg.exe exit alone does not
    # prove that the settings survived into the next WineBus session.
    "$ws" -k 2>/dev/null || exit 1
    "$ws" -w 2>/dev/null || exit 1
    for i in "${!gnames[@]}"; do
      result=$("$wbin" reg query "$base" /v "${gnames[$i]}" 2>/dev/null) || exit 1
      [ "$result" = "${gexpected[$i]}" ] || exit 1
    done
    for i in "${!devs[@]}"; do
      key="${base}\\Devices\\${devs[$i]}"
      result=$("$wbin" reg query "$key" /v Hidraw 2>/dev/null) || exit 1
      [ "$result" = "${dexpected[$i]}" ] || exit 1
    done
  ); then status=0; else status=1; fi

  # Stop the verification session on success or failure. WineBus must start
  # fresh for the game, and an incomplete migration must be retried next time.
  WINEPREFIX="$pfx" "$ws" -k 2>/dev/null || return 1
  WINEPREFIX="$pfx" "$ws" -w 2>/dev/null || return 1
  [ "$status" = 0 ] || return 1
  staged=$(mktemp "$marker.XXXXXX") || return 1
  if ! printf '%s\n' "$version" > "$staged" || ! mv -f "$staged" "$marker"; then
    rm -f "$staged"
    return 1
  fi
  if [ -n "$log" ]; then
    printf '%s\n' 'Siliconium: WineBus controller registry upgraded to v3 (Enable SDL, DisableHidraw, Map Controllers, Sony+Nintendo Hidraw=0).' >> "$log" 2>/dev/null || true
  fi
}

# Log a concise, privacy-safe 1-line controller preflight summary into a game
# session log using SIL_INPUT_MONITORING / SIL_CONTROLLERS passed by the app.
sil_log_controller_preflight() {   # <log> <pad_mode> [mod_name]
  local log=$1 pad=${2:-native} mod=${3:-none} im ctrls
  [ -n "$log" ] || return 0
  case "${SIL_INPUT_MONITORING:-}" in
    0|1) im=$SIL_INPUT_MONITORING ;;
    *)   im=unknown ;;
  esac
  ctrls=${SIL_CONTROLLERS:-}
  ctrls=${ctrls//$'\r'/}
  ctrls=${ctrls//$'\n'/ }
  ctrls=${ctrls//$'\t'/ }
  ctrls=${ctrls// /_}
  [ -n "$ctrls" ] || ctrls=none
  printf 'Siliconium: controller preflight (input_mon=%s controllers=%s pad=%s mod=%s)\n' \
    "$im" "$ctrls" "$pad" "$mod" >> "$log"
  # Match only the structured transport field emitted by Swift's
  # ControllerDiagnostics.summary (e.g. DualSense(054c:0ce6,BT,tcc=1)), never
  # product-name substrings like "BT" or "Bluetooth" on wired USB devices.
  if [ "$im" = 0 ]; then
    case "$ctrls" in
      *,BT,tcc=*|*,BT\)*)
        printf '%s\n' 'Siliconium: Bluetooth controller detected without macOS Input Monitoring; remove and re-add Siliconium in System Settings -> Privacy & Security -> Input Monitoring (wired USB works without it).' >> "$log" ;;
    esac
  fi
}
