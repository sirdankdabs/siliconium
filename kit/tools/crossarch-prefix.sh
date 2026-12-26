# Siliconium: Shared Wine 12 ARM64 CrossArchitecture prefix service health helpers.
#
# Pre-starting a persistent wineserver (`wineserver -p*`) on an empty WINEPREFIX
# before `wineboot --init` causes `services.exe` to fail with ERROR_DIRECTORY (267),
# silently dropping all 22 Wine Windows services (MountMgr, PlugPlay, winebus,
# winehid, ...). Later regedit imports then leave only a hollow `Services\winebus`
# key without `ImagePath`/`Start`/`Type`, preventing HID/XInput controller discovery.
#
# These helpers detect that broken state non-destructively (zero effect on healthy
# prefixes) and repair only the missing services while preserving all user saves,
# Documents, game configs, and drive mappings.

sil_ca_stop_wineserver_bounded() {  # <prefix> <wineserver_bin> [max_ticks]
  local pfx=$1 ws=$2 max_ticks=${3:-25} wait_pid="" i=0
  [ -n "$ws" ] && [ -x "$ws" ] && [ ! -L "$ws" ] || return 0
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 0
  env -u DYLD_INSERT_LIBRARIES WINEPREFIX="$pfx" "$ws" -k </dev/null >/dev/null 2>&1 || true
  env -u DYLD_INSERT_LIBRARIES WINEPREFIX="$pfx" "$ws" -w </dev/null >/dev/null 2>&1 &
  wait_pid=$!
  while [ "$i" -lt "$max_ticks" ] && kill -0 "$wait_pid" 2>/dev/null; do
    sleep 0.1
    i=$((i + 1))
  done
  if kill -0 "$wait_pid" 2>/dev/null; then
    env -u DYLD_INSERT_LIBRARIES WINEPREFIX="$pfx" "$ws" -k9 </dev/null >/dev/null 2>&1 || true
    kill -TERM "$wait_pid" 2>/dev/null || true
  fi
  wait "$wait_pid" 2>/dev/null || true
}

# Returns 0 (needs repair) ONLY when an existing prefix's system.reg lacks
# Services\PlugPlay, lacks winebus.sys ImagePath under Services\winebus, OR
# has a missing/hollow Services\winehid (without winehid.sys ImagePath).
# Never requires Services\xinput (created dynamically by PlugPlay on first XInput attach).
# Healthy prefixes (and uninitialized/symlinked paths) return 1 cleanly.
sil_ca_prefix_needs_service_repair() {  # <prefix>
  local pfx=$1 reg="$1/system.reg"
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 1
  [ -f "$reg" ] && [ ! -L "$reg" ] || return 1
  LC_ALL=C grep -Fq '[System\\ControlSet001\\Services\\PlugPlay]' "$reg" || return 0
  if ! LC_ALL=C awk '
    BEGIN { in_wb = 0; found = 0 }
    /^\[System\\\\ControlSet001\\\\Services\\\\winebus\]/ { in_wb = 1; next }
    /^\[/ { if (in_wb) exit !found; next }
    in_wb && tolower($0) ~ /^"imagepath"=str\(2\):"c:\\\\windows\\\\system32\\\\drivers\\\\winebus\.sys"/ {
      found = 1
      exit 0
    }
    END { exit !found }
  ' "$reg"; then
    return 0
  fi
  # Validate Services\winehid whenever the section exists (hollow-key guard) OR when
  # system.reg is a full Wine hive (has MountMgr, present in all real Wine prefixes).
  if LC_ALL=C grep -Fq '[System\\ControlSet001\\Services\\winehid]' "$reg" ||
     LC_ALL=C grep -Fq '[System\\ControlSet001\\Services\\MountMgr]' "$reg"; then
    if ! LC_ALL=C awk '
      BEGIN { in_wh = 0; found = 0 }
      /^\[System\\\\ControlSet001\\\\Services\\\\winehid\]/ { in_wh = 1; next }
      /^\[/ { if (in_wh) exit !found; next }
      in_wh && tolower($0) ~ /^"imagepath"=str\(2\):"c:\\\\windows\\\\system32\\\\drivers\\\\winehid\.sys"/ {
        found = 1
        exit 0
      }
      END { exit !found }
    ' "$reg"; then
      return 0
    fi
  fi
  return 1
}

# Non-destructively repairs a broken CrossArch prefix whose Wine Windows services
# (PlugPlay, winebus, winehid, MountMgr, ...) were skipped during initial wineboot.
# Preserves drive_c/users/* saves, Documents, configs, and symlinks; invalidates
# the caller's reg stamp so *-arm64.reg re-merges DisableHidraw/SDL/Hidraw=0 keys
# on top of the repaired winebus service.
sil_ca_repair_prefix_services() {  # <prefix> <wine_bin> <wineserver_bin> <log_file> [reg_stamp]
  local pfx=$1 wbin=$2 ws=$3 log=$4 reg_stamp=${5:-}
  [ -n "$pfx" ] && [ -d "$pfx" ] && [ ! -L "$pfx" ] || return 1
  [ -x "$wbin" ] && [ ! -L "$wbin" ] || return 1
  [ -x "$ws" ] && [ ! -L "$ws" ] || return 1
  [ ! -L "$pfx/.update-timestamp" ] || return 1
  [ -z "$log" ] || [ ! -L "$log" ] || return 1
  sil_ca_prefix_needs_service_repair "$pfx" || return 0

  sil_ca_stop_wineserver_bounded "$pfx" "$ws"

  # Remove ONLY the orphan broken PnP/service stubs left behind by the failed init
  # so `wineboot -u` re-runs winebus.inf & winehid.inf via PlugPlay.
  env -u DYLD_INSERT_LIBRARIES \
    WINEPREFIX="$pfx" WINESERVER="$ws" WINEMSYNC=0 WINEESYNC=0 \
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
    "$wbin" reg delete 'HKLM\System\CurrentControlSet\Enum\ROOT\WINE' /f \
    </dev/null >>"${log:-/dev/null}" 2>&1 || true
  env -u DYLD_INSERT_LIBRARIES \
    WINEPREFIX="$pfx" WINESERVER="$ws" WINEMSYNC=0 WINEESYNC=0 \
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
    "$wbin" reg delete 'HKLM\System\CurrentControlSet\Services\winebus' /f \
    </dev/null >>"${log:-/dev/null}" 2>&1 || true
  env -u DYLD_INSERT_LIBRARIES \
    WINEPREFIX="$pfx" WINESERVER="$ws" WINEMSYNC=0 WINEESYNC=0 \
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
    "$wbin" reg delete 'HKLM\System\CurrentControlSet\Services\winehid' /f \
    </dev/null >>"${log:-/dev/null}" 2>&1 || true
  env -u DYLD_INSERT_LIBRARIES WINEPREFIX="$pfx" "$ws" -w </dev/null >>"${log:-/dev/null}" 2>&1 || true

  rm -f "$pfx/.update-timestamp"

  # Run wineboot -u WITHOUT pre-starting wineserver -p* (and with WINEMSYNC=0 so the
  # short-lived auto-spawned wineserver never enters msync's _get_shm() path).
  env -u DYLD_INSERT_LIBRARIES \
    WINEPREFIX="$pfx" WINESERVER="$ws" WINEMSYNC=0 WINEESYNC=0 \
    WINEDEBUG="-all,+err" WINEDLLOVERRIDES="mscoree,mshtml,winemenubuilder.exe=" \
    "$wbin" wineboot -u </dev/null >>"${log:-/dev/null}" 2>&1 || return 1
  env -u DYLD_INSERT_LIBRARIES WINEPREFIX="$pfx" "$ws" -w </dev/null >>"${log:-/dev/null}" 2>&1 || true

  if [ -n "$reg_stamp" ] && [ ! -L "$reg_stamp" ]; then
    rm -f "$reg_stamp" 2>/dev/null || true
  fi
  return 0
}
