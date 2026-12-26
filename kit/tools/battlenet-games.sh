# Siliconium: the Battle.net section's games and Battle.net itself, sourced by
# battlenet.sh (needs WINEPREFIX, wine, home, kit).
#
# The catalog: <id> <Battle.net product (its Agent's uid)> <launch code>
# <executable> <name>. Battle.net starts a game from its launch code
# (Battle.net.exe --exec="launch <code>", with the app open and signed in).
bnet_catalog() {
  cat <<'EOF'
bo4 viper VIPR BlackOps4.exe Call of Duty: Black Ops 4
mw2r lazr LAZR MW2CR.exe Call of Duty: Modern Warfare 2 Campaign Remastered
EOF
}
# bnet_field <id> <n>: a catalog column (5 = the name, which has spaces)
bnet_field() { bnet_catalog | awk -v id="$1" -v n="$2" '$1 == id { if (n < 5) print $n; else { $1 = $2 = $3 = $4 = ""; sub(/^ +/, ""); print } }'; }

bnet_dir="$WINEPREFIX/drive_c/Program Files (x86)/Battle.net"
bnet_data="$WINEPREFIX/drive_c/ProgramData/Battle.net"
bnet_installed() { [ -f "$bnet_dir/Battle.net.exe" ] || [ -f "$bnet_dir/Battle.net Launcher.exe" ]; }
# Battle.net's app is open (its command line names it with \ or /: the
# installer started it as C:/Program Files (x86)/Battle.net/Battle.net.exe)
bnet_running() { pgrep -f 'Battle\.net[\\/]Battle\.net(\.[0-9]+[\\/]Battle\.net)?\.exe' > /dev/null 2>&1; }

bnet_local="$WINEPREFIX/drive_c/users/crossover/AppData/Local"
# Signed in: Battle.net's newest log (a new one at every start) says
# "[BNLogin] … Logged into Battle.net successfully." (2.53.8, 2026-11-22).
# bnet_signed_in <file>: only a log written after <file> (made just before a
# start) counts, so a launch command never goes to a Battle.net still signing in
bnet_signed_in() {
  local f
  f=$(ls -t "$bnet_local/Battle.net/Logs"/battle.net-*.log 2> /dev/null | head -1)
  [ -n "$f" ] || return 1
  [ -z "${1:-}" ] || [ "$f" -nt "$1" ] || return 1
  grep -aq '\[BNLogin\].*Logged into Battle.net successfully' "$f"
}

# The Agent's database of installed games (ProgramData/Battle.net/Agent/product.db):
# <uid>|<install folder (Windows)>|<installed 0/1>|<playable 0/1>|<installed version>, one per game
bnet_products() {
  [ -f "$bnet_data/Agent/product.db" ] || return 0
  /usr/bin/python3 -I "$kit/tools/battlenet-products.py" "$bnet_data/Agent/product.db" 2> /dev/null
}
# A Windows folder (C:/… or C:\…) as a Mac path in this prefix's drives
bnet_macpath() {
  local p=${1//\\//} d rest
  d=$(printf '%s' "${p%%:*}" | tr 'A-Z' 'a-z'); rest=${p#*:}
  [ -e "$WINEPREFIX/dosdevices/$d:" ] || return 0
  printf '%s\n' "$(cd "$WINEPREFIX/dosdevices/$d:" 2> /dev/null && pwd -P)$rest"
}
# installed = its download finished (Battle.net recorded the installed version)
# and the game's program is in its folder; downloading = it is in Battle.net's
# list but its first download has not finished.
# The "playable" flag alone is insufficient: under Wine the Agent clears it at every
# start after the install, "Build marked non-playable for viper: Permissions
# check failure (2123)" (it cannot check or fix the folder's permissions: its
# helper service fails, "validate_helper_service … Failed Install Handler -
# 2110"), with the game complete and current (local_version = current_version);
# Battle.net still starts it (`--exec="launch VIPR"`, measured 2026-11-22). The
# version stays empty during the first download (Agent log: local_version "").
# Resolve both columns against the same Agent snapshot. product.db can
# change between polls, including during the first download.
bnet_read_product() {
  local uid=$1 exe=$2 products=$3 key win installed playable version path
  bnet_status=missing bnet_folder= bnet_initial_download=0
  while IFS='|' read -r key win installed playable version; do
    case "$uid:$key" in
      lazr:lazarus|lazr:[Ll][Aa][Zz][Rr]|"$uid:$uid") ;;
      *) continue ;;
    esac
    bnet_status=downloading
    path=$(bnet_macpath "$win")
    if [ -n "$path" ] && [ -f "$path/$exe" ]; then
      bnet_folder=$path
      # Playable can be true before all offline campaign data is installed.
      # Keep the normal Play action available. The H2-Mod check reports this.
      if [ "$installed" = 0 ] && [ -z "$version" ]; then bnet_initial_download=1; fi
      if [ "$playable" = 1 ] || { [ "$installed" = 1 ] && [ -n "$version" ]; }; then
        bnet_status=installed
      fi
    fi
    break
  done <<< "$products"
}
bnet_lookup() {
  local id uid code exe name
  bnet_status=missing bnet_folder=
  while read -r id uid code exe name; do
    [ "$id" = "$1" ] || continue
    bnet_read_product "$uid" "$exe" "$(bnet_products)"
    break
  done < <(bnet_catalog)
}
bnet_state() { bnet_lookup "$1"; echo "$bnet_status"; }
bnet_gamedir() { bnet_lookup "$1"; if [ -n "$bnet_folder" ]; then printf '%s\n' "$bnet_folder"; fi; }

# Battle.net's app: Battle.net.exe in its folder starts the newest version it
# keeps beside it (Battle.net.<build>\Battle.net.exe; 2.53.8, 32-bit, with
# Chromium 108 for its windows). Two things it needs under Wine (measured
# 2026-11-22, Siliconium's notes):
# - WINE_SIMULATE_WRITECOPY=1 (CrossOver's hack 22996 in our ntdll): Chromium
#   makes some of libcef.dll's data read-only and checks the page was
#   read-write before (VirtualProtect); Wine reported it copy-on-write, so its
#   page process stopped itself at that check every ~5 s (int3 at libcef+0x16d00e1)
#   and the login never showed. Battle.net's processes (and the game it starts,
#   which inherits it) see read-write, as on Windows.
# - --in-process-gpu: Chromium's GPU work runs in Battle.net's own process; in
#   its own process it could not draw into Battle.net's window ("cross-process
#   swapchain not supported yet") and the login stayed black.
bnet_exe() { if [ -f "$bnet_dir/Battle.net.exe" ]; then echo "$bnet_dir/Battle.net.exe"; else echo "$bnet_dir/Battle.net Launcher.exe"; fi; }

# Battle.net's engine: a clone of the engine with two Wine modules of our own,
# for the Battle.net section only (payload/battlenet/, from patches/battlenet/;
# the engine and every other game are unchanged). Measured with Black Ops 4,
# 2026-11-22:
# - ntdll.so (wine-ntdll-rosetta-privileged.patch): Rosetta raises "invalid
#   opcode" for privileged instructions where an x86 CPU raises a protection
#   fault; Windows reports those as privileged instructions. Black Ops 4's
#   anti-debugging reads a debug register (mov rax, dr0) on its own stack and
#   handles only that code: Wine reported an illegal instruction instead, could
#   not dispatch it on that stack and ended the game 2-8 s into fullscreen.
# - win32u.so (wine-win32u-memory-size.patch): the GPU's memory in the display
#   registry (HardwareInformation.MemorySize, 32 bits) was written as 0 when it
#   is a multiple of 4 GB (Wine used the Mac's 64-bit ULONG_MAX); Windows clamps
#   it. Black Ops 4 read 0: its "at least 2 GB of video memory" warning.
# The clone is made again (APFS: ~0.3 s, no disk space) whenever Battle.net is
# started, so it always follows the engine. Only over our own engine build.
bnet_engine="$home/battlenet/engine"
bnet_engine_prepare() {
  local new="$bnet_engine.new" entry stamp sig
  grep -Fxq 'base=own 0.2.3' "$engine/siliconium.version" 2> /dev/null || return 1
  [ -f "$kit/payload/battlenet/ntdll.so" ] && [ -f "$kit/payload/battlenet/win32u.so" ] || return 1
  # (a Battle.net still open keeps the clone it runs from)
  if bnet_running && [ -x "$bnet_engine/lib/wine/x86_64-unix/wine" ]; then return 0; fi
  # Persistent stamped clone: avoids re-cloning lib/wine, re-signing, and
  # invalidating macOS LaunchServices / Metal shader caches on every launch.
  stamp="$bnet_engine/.sil-stamp"
  sig=$(stat -f '%m:%z' \
    "$engine/siliconium.version" \
    "$engine/lib/wine/x86_64-unix/winemac.so" \
    "$engine/lib/wine/x86_64-unix/winecoreaudio.so" \
    "$engine/lib/wine/x86_64-unix/winebus.so" \
    "$engine/lib/wine/x86_64-unix/winemetal.so" \
    "$engine/lib/wine/x86_64-windows/winemetal.dll" \
    "$engine/lib/wine/x86_64-windows/d3d11.dll" \
    "$engine/lib/wine/x86_64-windows/winebus.sys" \
    "$engine/lib/wine/i386-windows/winemetal.dll" \
    "$engine/lib/wine/i386-windows/d3d11.dll" \
    "$engine/lib/wine/i386-windows/dsound.dll" \
    "$engine/lib/wine/i386-windows/xinput1_3.dll" \
    "$kit/payload/battlenet/ntdll.so" \
    "$kit/payload/battlenet/win32u.so" 2>/dev/null | tr '\n' ';')
  if [ -x "$bnet_engine/lib/wine/x86_64-unix/wine" ] && [ -f "$stamp" ] &&
     [ "$(cat "$stamp" 2>/dev/null)" = "$sig" ]; then
    return 0
  fi
  rm -rf "$new"; mkdir -p "$new/lib" || return 1
  for entry in "$engine"/*; do [ "${entry##*/}" = lib ] || ln -s "$entry" "$new/"; done
  for entry in "$engine/lib"/*; do [ "${entry##*/}" = wine ] || ln -s "$entry" "$new/lib/"; done
  if cp -cRp "$engine/lib/wine" "$new/lib/wine" &&
     cp "$kit/payload/battlenet/ntdll.so" "$new/lib/wine/x86_64-unix/ntdll.so" &&
     cp "$kit/payload/battlenet/win32u.so" "$new/lib/wine/x86_64-unix/win32u.so" &&
     codesign -fs - "$new/lib/wine/x86_64-unix/ntdll.so" "$new/lib/wine/x86_64-unix/win32u.so" 2> /dev/null &&
     printf '%s' "$sig" > "$new/.sil-stamp"; then
    rm -rf "$bnet_engine" && mv "$new" "$bnet_engine"
  else
    rm -rf "$new"; return 1
  fi
}
# bnet_use_engine: Wine for Battle.net and its games (BNET_ENGINE=<folder>,
# development only: an engine folder under test instead)
bnet_use_engine() {
  local root=${BNET_ENGINE:-}
  if [ -z "$root" ] || [ ! -x "$root/lib/wine/x86_64-unix/wine" ]; then
    root=$engine
    if bnet_engine_prepare; then root=$bnet_engine
    else printf '%s\n' "Warning: Battle.net's engine fixes are missing; Black Ops 4 may close right after it starts." >&2; fi
  fi
  export CX_ROOT="$root" WINEDLLPATH="$root/lib/wine/x86_64-windows:$root/lib/wine/x86_64-unix"
  # macOS Game Mode: Battle.net and its games from this engine's bundle
  # (tools/game-bundle.sh; GAME_MODE=0: off)
  . "$kit/tools/game-bundle.sh" && use_wine "$root/lib/wine/x86_64-unix/wine" ||
    { unset WINELOADER; wine="$root/lib/wine/x86_64-unix/wine"; }
}
# Resolve classic QoS DYLD_INSERT_LIBRARIES for Battle.net and its games.
# Passed as an explicit `env` argument AFTER SIP-protected /usr/bin/nohup so
# macOS dyld does not strip it before Wine launches.
bnet_qos_dyld() {
  if [ "${SIL_CLASSIC_QOS_DYLD+x}" = x ]; then
    printf '%s' "$SIL_CLASSIC_QOS_DYLD"
    return 0
  fi
  if declare -F sil_classic_qos_dyld >/dev/null 2>&1; then
    sil_classic_qos_dyld
    return 0
  fi
  local cur="${DYLD_INSERT_LIBRARIES:-}" lib="${kit:-}/payload/lib64/libsil-classic-qos-x86_64.dylib"
  if [ "${SIL_CLASSIC_QOS:-1}" = 0 ] || [ -z "${kit:-}" ] || [ ! -f "$lib" ]; then
    printf '%s' "$cur"
    return 0
  fi
  case ":$cur:" in
    *":$lib:"*) printf '%s' "$cur" ;;
    "::")       printf '%s' "$lib" ;;
    *)          printf '%s:%s' "$cur" "$lib" ;;
  esac
}
bnet_start_client() {
  local exe dyld qos_kv=()
  exe=$(bnet_exe)
  dyld=$(bnet_qos_dyld)
  [ -n "$dyld" ] && qos_kv=("DYLD_INSERT_LIBRARIES=$dyld")
  (cd "$bnet_dir" && \
    nohup env -u SIL_CLASSIC_QOS_DYLD "WINE_SIMULATE_WRITECOPY=${WINE_SIMULATE_WRITECOPY:-1}" \
      ${qos_kv[@]+"${qos_kv[@]}"} \
      "$wine" "$exe" --in-process-gpu ${BNET_ARGS:-} "$@" > "$home/logs/battlenet.log" 2>&1 &)
}
# a command for the Battle.net that is open (Battle.net.exe hands it over)
# (with the same settings, in case it starts Battle.net itself)
bnet_cmd() {
  local exe dyld qos_kv=()
  exe=$(bnet_exe)
  dyld=$(bnet_qos_dyld)
  [ -n "$dyld" ] && qos_kv=("DYLD_INSERT_LIBRARIES=$dyld")
  (cd "$bnet_dir" && \
    env -u SIL_CLASSIC_QOS_DYLD "WINE_SIMULATE_WRITECOPY=${WINE_SIMULATE_WRITECOPY:-1}" \
      ${qos_kv[@]+"${qos_kv[@]}"} \
      "$wine" "$exe" --in-process-gpu "$@" > /dev/null 2>&1 &)
}
# A Battle.net that is starting ignores commands: start it if needed, wait for
# a verified current-session login, and propagate timeout failures cleanly.
bnet_ensure_running() {
  local mark="$home/cache/.battlenet-start" ready=0
  mkdir -p "$home/cache"
  if bnet_running; then
    # If Battle.net was already started by Siliconium this session and finished
    # signing in after the start marker, return immediately; otherwise wait
    # briefly for an in-progress startup to finish signing in.
    if [ -f "$mark" ] && bnet_signed_in "$mark"; then
      return 0
    fi
    if [ ! -f "$mark" ] && bnet_signed_in; then
      return 0
    fi
    for _ in $(seq 1 120); do
      if [ -f "$mark" ]; then
        bnet_signed_in "$mark" && { ready=1; break; }
      else
        bnet_signed_in && { ready=1; break; }
      fi
      bnet_running || break
      sleep 0.5
    done
    [ "$ready" = 1 ] && return 0
    bnet_running && return 1
  fi
  : > "$mark"
  bnet_start_client
  for _ in $(seq 1 360); do
    bnet_signed_in "$mark" && { ready=1; break; }
    sleep 0.5
  done
  [ "$ready" = 1 ] || return 1
  sleep 2
  return 0
}

# --- Playing (sourced by launch.sh: t=bnet) -----------------------------------
# bnet_title <id>: the game's table entry for launch.sh
#   b_id b_uid b_code b_exe b_name
#   b_dxmt  the DXMT switches' prefix in settings.conf (<b_dxmt>_ASYNC, _FRAME_PACING)
bnet_title() {
  local line
  line=$(bnet_catalog | awk -v id="$1" '$1 == id') || return 1
  [ -n "$line" ] || return 1
  b_id=$1 b_uid=$(bnet_field "$1" 2) b_code=$(bnet_field "$1" 3) b_exe=$(bnet_field "$1" 4) b_name=$(bnet_field "$1" 5)
  case "$1" in bo4) b_dxmt=BO4 ;; mw2r) b_dxmt=H2 ;; *) b_dxmt=BNET ;; esac
}
# bnet_play: launch.sh's start of a Battle.net game (everything it set up above
# is in this shell: the environment, reg/reg_flush, the 1x display mode hold).
# Battle.net was stopped with everything in its prefix (stop_all): started
# again here, it and the game it starts get this environment. Returns when the
# game has quit; Battle.net stays open in the background (downloads, friends).
bnet_play() {
  local log="$home/logs/battlenet-$b_id.log" capture game_pid cpu pid orig_dir=$dir
  log_cap "$log"
  # A community fix chosen in the app (settings.conf STEAM_MOD_<GAME>, the
  # Steam Library's fixes: tools/steam-mods.sh): checked and put into the
  # game's folder only while it runs, taken out when it quits (or, after a
  # crash, at its next start). Shield and H2-Mod start the game directly
  # without Battle.net.
  local s_id=$b_id s_part=all s_exe=$b_exe s_argv=()
  m_mod=none m_error= m_dir=
  if . "$kit/tools/steam-mods.sh"; then
    steam_mod_prepare "$orig_dir" || die "$m_error"
    if [ -n "${m_dir:-}" ]; then
      dir=$m_dir
      b_exe=$s_exe
    fi
    steam_mod_args "$dir"
  fi
  # no display capture (launch.sh, Wine settings; CAPTURE_DISPLAY=2: as before)
  if [ "${CAPTURE_DISPLAY:-0}" = 2 ]; then capture=y; else capture=n; fi
  reg add "HKCU\\Software\\Wine\\AppDefaults\\$b_exe\\Mac Driver" /v CaptureDisplaysForFullscreen /d "$capture" /f
  # Modern Warfare 2 Campaign Remastered (mw2r): depth-only tessellation mesh
  # pipelines need aw-d3d11.dll (dxmt-mesh-no-ps-v0.80.patch) for MW2CR.exe /
  # h2-mod.exe alone; when running through H2-Mod, h2-dwmapi.dll also guards
  # MW2CR.exe's Arxan TLS callback during Rosetta 2 unpacking.
  if [ "$b_id" = mw2r ]; then
    local s32="$WINEPREFIX/drive_c/windows/system32"
    if on H2_DXMT_FIX && [ "${DXMT_LATENCY_FIX:-1}" != 0 ] && [ "${WINEMETAL_FIX:-1}" != 0 ] &&
       [ -f "$kit/payload/steam/aw-d3d11.dll" ]; then
      cmp -s "$kit/payload/steam/aw-d3d11.dll" "$s32/d3d11.dll" ||
        cp "$kit/payload/steam/aw-d3d11.dll" "$s32/d3d11.dll"
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$b_exe\\DllOverrides" /v d3d11 /d native /f
    else
      reg add "HKCU\\Software\\Wine\\AppDefaults\\$b_exe\\DllOverrides" /v d3d11 /d builtin /f
    fi
    if [ "$b_exe" = h2-mod.exe ]; then
      local dw_src="$engine/lib/wine/x86_64-windows/dwmapi.dll"
      if on H2_TLS_FIX && [ -f "$kit/payload/steam/h2-dwmapi.dll" ] && [ -f "$dw_src" ] &&
         { cmp -s "$dw_src" "$s32/dwmapi_wine.dll" || cp "$dw_src" "$s32/dwmapi_wine.dll"; } &&
         { cmp -s "$kit/payload/steam/h2-dwmapi.dll" "$s32/dwmapi.dll" || cp "$kit/payload/steam/h2-dwmapi.dll" "$s32/dwmapi.dll"; }; then
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$b_exe\\DllOverrides" /v dwmapi /d native /f
      else
        reg add "HKCU\\Software\\Wine\\AppDefaults\\$b_exe\\DllOverrides" /v dwmapi /d builtin /f
      fi
    fi
  fi
  reg_flush
  # Wine's mouse look as for the Steam Library's Black Ops III (the game draws
  # its own menu pointer: 2 keeps Wine's cursor where it was)
  export WINE_MAC_MOUSELOOK="${WINE_MAC_MOUSELOOK:-2}"
  # BNET_WINEDEBUG (settings.conf, development only): a Wine trace for
  # Battle.net and its game only (logs/battlenet.log), e.g. -all,+seh,+process
  [ -n "${BNET_WINEDEBUG:-}" ] && export WINEDEBUG="$BNET_WINEDEBUG"
  # Battle.net's engine (bnet_use_engine: the clone with our two modules)
  bnet_use_engine
  [ -n "${BNET_ENGINE:-}" ] && printf 'Engine under test: %s\n' "$BNET_ENGINE" >> "$log"
  printf '\n--- %s: Battle.net start for %s\n' "$(date)" "$b_name" >> "$log"
  # Clear stale "did not quit normally" markers so the game never offers Safe
  # Mode (which lowers every graphics setting).
  [ "$b_id" = bo4 ] && rm -f "$dir/BlackOps4.start"
  [ "$b_id" = mw2r ] && rm -f "$dir/__h2Exe" "$dir/__MW2CR"
  local bnet_first=0
  if [ "$b_id" = mw2r ] && [ "$m_mod" = h2mod ]; then
    local _h2_p2 _h2_cfg
    _h2_p2=$(bnet_subdir "$dir" players2)
    _h2_cfg="$_h2_p2/h2-mod/config.cfg"
    if ! grep -Eiq '^[[:space:]]*seta[[:space:]]+(0x118929AD|r_mode)[[:space:]]+"[0-9]' "$_h2_cfg" 2>/dev/null; then
      bnet_first=1
    fi
  fi
  bnet_config "$dir" "${dw:-}" "${dh:-}" "${hz:-}" "${maxfps:-${hz:-}}"
  bnet_prefix_settings
  local mark="$home/cache/.battlenet-start"
  : > "$mark"
  # macOS Game Mode for the game Battle.net starts: our ntdll.so
  # (patches/battlenet/wine-ntdll-game-bundle.patch) runs the programs
  # SIL_GAME_EXES names from a copy of Wine's loader inside an app bundle of the
  # games category (gamepolicyd's condition), not from Wine's bare link, so
  # Game Mode can be on while the game plays fullscreen (WWII's campaign: +40 %
  # FPS with it, 2026-11-23). Battle.net passes its environment to the game.
  if [ "${GAME_MODE:-1}" != 0 ]; then export SIL_GAME_EXES="$b_exe"; else unset SIL_GAME_EXES; fi
  if [ "$m_mod" != shield ] && [ "$m_mod" != h2mod ]; then
    # In the background, as Steam (-silent): --autostarted is what Windows' log-in
    # start passes, and Battle.net then keeps its window minimized when its "start
    # minimized" setting is on (its default, Client.AutoStartMinimized)
    bnet_start_client --autostarted
    # Battle.net hands a launch command over only once it is signed in (this start's log)
    local signed=0
    for _ in $(seq 1 360); do bnet_signed_in "$mark" && { signed=1; break; }; sleep 0.5; done
    if [ "$signed" = 0 ]; then
      die "Battle.net is not signed in: sign in in its window (tick Keep me logged in), then press Play again"
    fi
    sleep 2
  fi
  # The game's questions in Windows message boxes (tools/bnet-guard.c): "Yes"
  # to Black Ops 4's minimum-requirements warning (seen while Wine reported the
  # GPU's memory as 0; kept for Macs whose GPU memory is still read low), "No"
  # to Safe Mode; it ends with the game. Non-local globals so Bash 3.2 EXIT
  # traps still see them after function unwinding.
  bnet_guard_pid=
  bnet_focus_pid=
  bnet_cleanup_orig_dir=$orig_dir
  bnet_cleanup_mod=$m_mod
  bnet_play_cleanup() {
    local _gp _gcwd
    if [ -n "${bnet_focus_pid:-}" ]; then
      kill "$bnet_focus_pid" 2> /dev/null || true
      bnet_focus_pid=
    fi
    if [ -n "${bnet_guard_pid:-}" ]; then
      kill "$bnet_guard_pid" 2> /dev/null || true
      bnet_guard_pid=
    fi
    for _gp in $(pgrep -if 'bnet-guard\.exe' 2>/dev/null || true); do
      _gcwd=$(lsof -a -p "$_gp" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -1)
      case "$_gcwd/" in "${WINEPREFIX:-/nonexistent}/"*|"${bnet_cleanup_orig_dir:-/nonexistent}/"*) kill -TERM "$_gp" 2>/dev/null || true ;; esac
    done
    if [ "${bnet_cleanup_mod:-none}" != none ] && [ -n "${bnet_cleanup_orig_dir:-}" ] &&
       declare -F steam_mod_remove >/dev/null 2>&1; then
      steam_mod_remove "$bnet_cleanup_orig_dir"
      bnet_cleanup_mod=none
    fi
    true
  }
  local _bnet_prev_exit
  _bnet_prev_exit=$(trap -p EXIT | sed -E "s/^trap -- '(.*)' EXIT$/\1/")
  trap "bnet_play_cleanup${_bnet_prev_exit:+; $_bnet_prev_exit}" EXIT
  if [ -f "$kit/payload/battlenet/bnet-guard.exe" ]; then
    env -u WINELOADER "${CX_ROOT:-$engine}/lib/wine/x86_64-unix/wine" "$kit/payload/battlenet/bnet-guard.exe" 21600 >> "$log" 2> /dev/null &
    bnet_guard_pid=$!
  fi
  local bnet_qos_dyld_val="" bnet_qos_kv=()
  bnet_qos_dyld_val=$(bnet_qos_dyld)
  [ -n "$bnet_qos_dyld_val" ] && bnet_qos_kv=("DYLD_INSERT_LIBRARIES=$bnet_qos_dyld_val")
  if [ "$m_mod" = shield ]; then
    # Shield: the game started as its instructions say (BlackOps4.exe, no
    # Battle.net: its own Demonware emulator), with this same environment
    local shield_argv=()
    # shellcheck disable=SC2206
    [ -n "${GAME_ARGS:-}" ] && shield_argv+=($GAME_ARGS)
    printf 'Fix %s: %s started directly, without Battle.net\n' "$m_mod" "$b_exe" >> "$log"
    (cd "$dir" && \
      nohup env -u SIL_CLASSIC_QOS_DYLD "WINE_SIMULATE_WRITECOPY=${WINE_SIMULATE_WRITECOPY:-1}" \
        ${bnet_qos_kv[@]+"${bnet_qos_kv[@]}"} \
        "$wine" "$b_exe" ${shield_argv[@]+"${shield_argv[@]}"} >> "$log" 2>&1 &)
  elif [ "$m_mod" = h2mod ]; then
    # H2-Mod: offline Campaign without Battle.net (-singleplayer skips MSHTML UI),
    # with full CLI dvar parity with Your Own Game Files (own:mw2r).
    bnet_h2_args "$bnet_first" "${dw:-}" "${dh:-}" "${hz:-}"
    printf 'Fix %s: %s %s started directly, without Battle.net\n' "$m_mod" "$b_exe" "${bnet_h2_argv[*]}" >> "$log"
    (cd "$dir" && \
      nohup env -u SIL_CLASSIC_QOS_DYLD "WINE_SIMULATE_WRITECOPY=${WINE_SIMULATE_WRITECOPY:-1}" \
        ${bnet_qos_kv[@]+"${bnet_qos_kv[@]}"} \
        "$wine" "$b_exe" "${bnet_h2_argv[@]}" >> "$log" 2>&1 &)
  else
    bnet_cmd --exec="launch $b_code"
    printf 'Asked Battle.net: --exec="launch %s"\n' "$b_code" >> "$log"
  fi
  # The game is running when its executable works the CPU. Battle.net may first
  # update it or ask something in its window (up to 10 minutes)
  game_pid=
  for _ in $(seq 1 2400); do
    for pid in $(bnet_game_pids); do
      cpu=$(ps -o %cpu= -p "$pid" 2> /dev/null | tr -d ' '); cpu=${cpu%%.*}
      [ "${cpu:-0}" -gt 20 ] && { game_pid=$pid; break 2; }
    done
    sleep 0.25
  done
  if [ -z "$game_pid" ]; then
    if [ "$m_mod" = shield ] || [ "$m_mod" = h2mod ]; then
      steam_mod_remove "$orig_dir"
      die "$b_name did not start with $m_mod: choose No fix in its Fixes menu to play through Battle.net"
    fi
    bnet_cmd
    die "Battle.net did not start $b_name: look at Battle.net's window (an update, a question, or the licence)"
  fi
  printf 'Game running: pid %s\n' "$game_pid" >> "$log"
  # Back from another app (Cmd-Tab, or minimized): Wine left the fullscreen
  # window minimized and the screen black, as Call of Duty 2's; Ghosts' helper
  # restores it when the game's Mac app is active again (restore only).
  # SIL_FOCUS_FROM: macOS does not bring forward a game that Battle.net starts
  # (keys went to Siliconium, Game Mode stayed off until a click, 4 of 4 starts
  # 2026-11-23): the helper makes it the active app once its window is up, only
  # if Siliconium or Battle.net is in front then (never over another app)
  local bnet_hide=1
  [ "${HIDE_ON_CMDTAB:-1}" = 0 ] && bnet_hide=0
  if [ -x "$kit/payload/iw6/iw6-focus" ] && [ -f "$kit/payload/iw6/iw6-restore.exe" ]; then
    SIL_FOCUS_FROM="io.github.siliconium:Battle.net.exe:Battle.net Launcher.exe" \
    SIL_HIDE_ON_DEACTIVATE="$bnet_hide" \
      "$kit/payload/iw6/iw6-focus" "$game_pid" "$wine" "$kit/payload/iw6/iw6-restore.exe" "$b_exe" >> "$log" 2>&1 &
    bnet_focus_pid=$!
  fi
  while [ -n "$(bnet_game_pids)" ]; do sleep 2; done
  bnet_play_cleanup
  printf -- '--- %s: %s quit\n' "$(date)" "$b_name" >> "$log"
  return 0
}
# The game's Mac processes, by their exact name (a command line that merely
# mentions the executable, as a shell's, is not the game). pgrep's name of a
# Wine process is its Windows program as started: "BlackOps4.exe" when
# Battle.net starts it, a full "C:\…\BlackOps4.exe" when another program
# names the path (measured 2026-11-23) — both match. Names longer than macOS
# keeps (16 characters): by command line
bnet_game_pids() {
  if [ "${#b_exe}" -le 16 ]; then pgrep -x "(.*[\\/])?${b_exe//./\\.}"; else pgrep -f "${b_exe//./\\.}"; fi
}

# Settings of Battle.net's prefix, once (a marker per version of this list):
# - Wine's crash dialog off: Battle.net's web view restarts a crashed helper
#   by itself, and the dialog ("Battle.net.exe has encountered a serious
#   problem") took the screen; the crash's backtrace goes to the log instead
bnet_prefix_settings() {
  local mark="$WINEPREFIX/.sil-battlenet-settings-1"
  [ -f "$mark" ] && return 0
  env -u WINELOADER "${CX_ROOT:-$engine}/lib/wine/x86_64-unix/wine" reg add 'HKCU\Software\Wine\WineDbg' /v ShowCrashDialog /t REG_DWORD /d 0 /f > /dev/null 2>&1 &&
    : > "$mark"
}

# bnet_ini_batch <file> key=value ...: single-pass awk update of Black Ops 4's
# config.ini (`key = "value" // comment`), preserving trailing comments.
bnet_ini_batch() {
  local f=$1 tmp
  shift
  [ $# -gt 0 ] || return 0
  tmp=$(mktemp "$f.XXXXXX") || return 0
  if awk -v n="$#" '
    BEGIN {
      for (i = 1; i <= n; i++) {
        kv = ARGV[i]; ARGV[i] = ""
        p = index(kv, "=")
        k = substr(kv, 1, p - 1); v = substr(kv, p + 1)
        order[i] = k; want[k] = v
      }
    }
    {
      eq = index($0, " = \"")
      if (eq > 1) {
        k = substr($0, 1, eq - 1)
        if (k in want) {
          if (!(k in seen)) {
            rest = substr($0, eq + 4); q = index(rest, "\"")
            tail = q ? substr(rest, q + 1) : ""
            print k " = \"" want[k] "\"" tail
            seen[k] = 1
          }
          next
        }
      }
      print
    }
    END {
      for (i = 1; i <= n; i++) {
        k = order[i]
        if (!(k in seen)) { printf "%s = \"%s\"\n", k, want[k]; seen[k] = 1 }
      }
    }
  ' "$@" "$f" > "$tmp"; then
    cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
  else
    rm -f "$tmp"
  fi
}
# Resolve an existing subdirectory case-insensitively (matching steam_subdir).
bnet_subdir() {   # <parent> <preferred name>
  local parent=$1 want=$2 found
  if [ -d "$parent/$want" ]; then printf '%s' "$parent/$want"; return 0; fi
  found=$(find "$parent" -maxdepth 1 -mindepth 1 -type d -iname "$want" -print -quit 2>/dev/null || true)
  if [ -n "$found" ]; then printf '%s' "$found"; else printf '%s' "$parent/$want"; fi
}
# Build H2-Mod command-line arguments matching Your Own Game Files (own:mw2r).
bnet_h2_args() {   # <first: 1|0> <width> <height> <hz>
  local first=${1:-0} w=${2:-} h=${3:-} hz=${4:-}
  bnet_h2_argv=(-singleplayer)
  if [ "${STEAM_SCREEN:-1}" != 0 ]; then
    bnet_h2_argv+=(+set 0x72C6D8D9 1 +set 0x6613E175 1)
    [ -n "${SIL_MAIN_MONITOR:-}" ] && bnet_h2_argv+=(+set 0x5BFB3A52 "$SIL_MAIN_MONITOR")
    [ -n "$hz" ] && bnet_h2_argv+=(+set 0xDB27C739 "$hz.00 Hz")
    if [ "$first" = 1 ] && [ -n "$w" ] && [ -n "$h" ]; then
      bnet_h2_argv+=(+set r_mode "${w}x$h")
    fi
  fi
  [ "${MW2R_AUTO_UPDATE:-0}" != 1 ] && bnet_h2_argv+=(+set cg_auto_update 0)
  # shellcheck disable=SC2206
  [ -n "${GAME_ARGS:-}" ] && bnet_h2_argv+=($GAME_ARGS)
  return 0
}
# bnet_config <game folder> <width> <height> <Hz> <frame cap>: the game's
# settings before every start (launch.sh's environment: on, home)
bnet_config() {
  local dir=$1 w=$2 h=$3 hz=$4 cap=$5 marks="$home/cache/battlenet-$b_id" f pairs
  case "$b_id" in
    bo4)
      mkdir -p "$marks"
      local bo4_players
      bo4_players=$(bnet_subdir "$dir" players)
      while IFS= read -r f; do
        [ -f "$f" ] || continue
        pairs=()
        local mark="$marks/.defaults-$(printf '%s' "$f" | shasum | cut -c1-12)"
        if on BO4_GRAPHICS && [ ! -f "$mark" ]; then
          local bo4_vmem=0.95 bo4_tex=0 bo4_res=100 bo4_thr="${SIL_P_CORES:-8}"
          [ "${SIL_RAM_GB:-16}" -le 8 ] && { bo4_vmem=0.75; bo4_tex=2; }
          if [ "${w:-0}" -ge 3200 ] && [ "${SIL_GPU_CORES:-16}" -le 20 ]; then bo4_res=65
          elif [ "${w:-0}" -ge 2000 ] && [ "${SIL_GPU_CORES:-16}" -le 20 ]; then bo4_res=75
          elif [ "${w:-0}" -ge 1900 ] && [ "${SIL_GPU_CORES:-16}" -le 10 ]; then bo4_res=85
          fi
          [ "$bo4_thr" -lt 4 ] && bo4_thr=4
          # Live-verified on Apple Silicon + DXMT: threaded_rendering must stay 0
          # (+4.6 ms GPU regression if 1 due to TBDR deferred-context splits);
          # backbuffer_count=3 + oit_layers=8 + SSS/viewmodel-shadow off save ~230 MB RAM.
          pairs+=("resolution_percent=$bo4_res" "video_memory=$bo4_vmem" "worker_threads=$bo4_thr"
                  threaded_rendering=0 backbuffer_count=3 oit_layers=8
                  vsync=0 vsync_menu=0 mesh_quality=0 texture_filter=2 "texture_quality=$bo4_tex"
                  texture_quality_fx=0 texture_quality_probes=0 texture_quality_baked_sun_shadows=0
                  disable_dynamic_light_shadows=0 disable_dynamic_sun_shadows=0
                  spot_shadow_texture_size=1024 shadow_viewmodel_self=Off shadow_filtering=1
                  "ssao_technique=GTAO Medium Quality" "aa_technique=Filmic SMAA 1x" motion_blur=Off
                  subsurface_scattering=0 volumetric_light_quality=0 local_ambient_lighting=0)
          : > "$mark"
        fi
        if on BO4_SCREEN && [ -n "$w" ] && [ -n "$h" ]; then
          pairs+=(fullscreen_mode=1 fullscreen_preferred_mode=1 "fullscreen_resolution=${w}x$h")
          [ -n "$hz" ] && pairs+=("refresh_rate=$hz")
          [ -n "$cap" ] && pairs+=("max_fps=$cap")
        fi
        if on SKIP_INTRO; then pairs+=(play_intro_movies=0); else pairs+=(play_intro_movies=1); fi
        bnet_ini_batch "$f" "${pairs[@]}"
      done < <(find "$bo4_players" -maxdepth 3 -name config.ini 2> /dev/null)
      ;;
    mw2r)
      # Modern Warfare 2 Campaign Remastered (H2 engine): applies the exact same
      # Apple Silicon VRAM-safe & GPU performance tuning as Offline H2-Mod
      # (steam-games.sh). Vanilla MW2CR.exe uses players2/config.cfg with hashed
      # dvar names; H2-Mod uses players2/h2-mod/config.cfg with unhashed core names.
      mkdir -p "$marks"
      local p2 use_h2mod=0
      p2=$(bnet_subdir "$dir" players2)
      [ "${m_mod:-none}" = h2mod ] && use_h2mod=1
      if [ "$use_h2mod" = 1 ]; then
        mkdir -p "$p2/h2-mod" || return 0
        f="$p2/h2-mod/config.cfg"
      else
        mkdir -p "$p2" || return 0
        f="$p2/config.cfg"
      fi
      [ -f "$f" ] || : > "$f"
      local k_mode=0x118929AD k_vsync=0x6012A6FF k_aniso=0x168987A1
      local k_prepass=0xA42A64D5 k_aa=0x2CF72D9E k_sun=0x99435B40 k_spot=0xAA43BEFB
      local mark_name=".defaults-bnet-mw2r-v3"
      if [ "$use_h2mod" = 1 ]; then
        k_mode=r_mode k_vsync=r_vsync k_aniso=r_texFilterAnisoMax
        k_prepass=r_depthPrepass k_aa=r_postAA k_sun=sm_cacheSunShadow k_spot=sm_cacheSpotShadows
        mark_name=".defaults-bnet-mw2r-h2mod-v3"
      fi
      pairs=()
      if [ "${STEAM_SCREEN:-1}" != 0 ]; then
        [ -n "${SIL_MAIN_MONITOR:-}" ] && pairs+=("0x5BFB3A52=$SIL_MAIN_MONITOR")
        if [ -n "$w" ] && [ -n "$h" ] && ! grep -Eiq '^[[:space:]]*seta[[:space:]]+(0x118929AD|r_mode)[[:space:]]+"[0-9]' "$f" 2>/dev/null; then
          pairs+=("$k_mode=${w}x$h")
        fi
        [ -n "$hz" ] && pairs+=("0xDB27C739=$hz.00 Hz")
        pairs+=(0x72C6D8D9=1 0x6613E175=1)
      fi
      # MW2R_PRELOAD=1 enables both pre-level & post-cinematic shader preload;
      # MW2R_PRELOAD=0 enforces off; unset seeds off once so in-game choices stay.
      if [ "${MW2R_PRELOAD:-}" = 1 ]; then
        pairs+=(0x2950CB6D=1 0x8BF035B2=1)
      elif [ "${MW2R_PRELOAD:-}" = 0 ]; then
        pairs+=(0x2950CB6D=0 0x8BF035B2=0)
      fi
      [ "$use_h2mod" = 1 ] && [ "${MW2R_AUTO_UPDATE:-0}" != 1 ] && pairs+=(cg_auto_update=0)
      pairs+=(0x2F6F0B0F=0)
      if [ ! -f "$marks/$mark_name" ]; then
        local h2_vmem=0.70 h2_picmip=0 h2_shadow=Normal h2_ssao=1 h2_scale=1.0 h2_native=1 h2_mp=""
        if [ "${SIL_RAM_GB:-16}" -le 8 ]; then
          h2_vmem=0.45 h2_picmip=2 h2_shadow=Low h2_ssao=0
        elif [ "${SIL_RAM_GB:-16}" -le 18 ]; then
          h2_vmem=0.55 h2_picmip=1 h2_shadow=Normal
          [ "${SIL_GPU_CORES:-16}" -le 10 ] && h2_ssao=0
        fi
        if [ -n "$w" ] && [ -n "$h" ]; then
          if [ "${w:-0}" -ge 3200 ] && [ "${SIL_GPU_CORES:-16}" -le 20 ]; then
            h2_scale=0.65 h2_native=0
          elif [ "${w:-0}" -ge 2000 ] && [ "${SIL_GPU_CORES:-16}" -le 20 ]; then
            h2_scale=0.75 h2_native=0
          elif [ "${w:-0}" -ge 1900 ] && [ "${SIL_GPU_CORES:-16}" -le 10 ]; then
            h2_scale=0.85 h2_native=0
          fi
          h2_mp=$(awk -v w="$w" -v h="$h" -v s="$h2_scale" 'BEGIN { printf "%.4f", (w * s * h * s) / 1000000.0 }')
          [ -n "$h2_mp" ] && pairs+=("0x2A70F30B=$h2_native" "0x4675958A=$h2_mp")
        fi
        [ -z "${MW2R_PRELOAD+x}" ] && pairs+=(0x2950CB6D=0 0x8BF035B2=0)
        pairs+=("$k_vsync=0" "$k_aniso=8"
                "$k_prepass=All" "$k_aa=FXAA"
                "$k_sun=Disabled" "$k_spot=Disabled"
                0xED3C2D60=0 0x559BE264=4
                "0xE6D365B0=$h2_shadow" "0x4996A1BD=$h2_ssao"
                0xBC06745C=0 0x78FF9C00=0 0x7B0FAEDC=0 0x4A2D6B61=0
                "0xE6B7FE18=$h2_picmip" "0x74AC4725=$h2_picmip" "0x5AC2DFA2=$h2_picmip"
                "0xFD7E2506=$h2_vmem")
        [ "$use_h2mod" = 1 ] && pairs+=(com_maxfps=0)
        : > "$marks/$mark_name"
      fi
      bnet_cfg_batch "$f" "${pairs[@]}"
      ;;
  esac
  return 0
}
# bnet_cfg_batch <file> key=value ...: single-pass case-insensitive awk update
# of IW/H2 `seta key "value"` config files (matching steam_cfg_batch: chmod u+w,
# canonical key case preservation, CRLF line endings).
bnet_cfg_batch() {
  local f=$1 tmp
  shift
  [ $# -gt 0 ] || return 0
  [ -f "$f" ] && [ ! -w "$f" ] && chmod u+w "$f" 2>/dev/null || true
  tmp=$(mktemp "$f.XXXXXX") || return 0
  if awk -v n="$#" '
    BEGIN {
      for (i = 1; i <= n; i++) {
        kv = ARGV[i]; ARGV[i] = ""
        p = index(kv, "=")
        k = substr(kv, 1, p - 1); v = substr(kv, p + 1)
        lk = tolower(k); order[i] = lk; orig[lk] = k; want[lk] = v
      }
    }
    tolower($1) == "seta" && (tolower($2) in want) {
      lk = tolower($2)
      if (!(lk in seen)) { printf "seta %s \"%s\"\r\n", orig[lk], want[lk]; seen[lk] = 1 }
      next
    }
    { print }
    END {
      for (i = 1; i <= n; i++) {
        lk = order[i]
        if (!(lk in seen)) { printf "seta %s \"%s\"\r\n", orig[lk], want[lk]; seen[lk] = 1 }
      }
    }
  ' "$@" "$f" > "$tmp"; then
    cmp -s "$tmp" "$f" && rm -f "$tmp" || mv -f "$tmp" "$f"
  else
    rm -f "$tmp"
  fi
}
