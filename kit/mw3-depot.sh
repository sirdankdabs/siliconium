#!/bin/bash
# Siliconium: Plutonium Modern Warfare 3 (IW5) Dedicated Server depot downloader.
#
#   mw3-depot.sh status                             key=value readiness & resume status
#   mw3-depot.sh download <dir> [--qr] [--revalidate]
#                                                   downloads official 32-bit MW3 depots
#                                                   (42682 + 42683) into a private staging
#                                                   subfolder, verifies PE32 + manifests,
#                                                   and merges into <dir>
#
# Progress lines start with "MW3_EVENT|" or "==> "; errors with "ERROR: ".
set -uo pipefail

MW3_TEMP_PROBE=""
MW3_CLEANUP_DONE=0
_mw3_cleanup() {
  [ "$MW3_CLEANUP_DONE" -eq 0 ] || return 0
  MW3_CLEANUP_DONE=1
  if declare -F sil_dd_cleanup_prep >/dev/null 2>&1; then
    sil_dd_cleanup_prep
  elif declare -F sil_curl_progress_cleanup >/dev/null 2>&1; then
    sil_curl_progress_cleanup
  fi
  if [ -n "${MW3_TEMP_PROBE:-}" ] && [ -e "$MW3_TEMP_PROBE" ]; then
    rm -f "$MW3_TEMP_PROBE" 2>/dev/null || true
  fi
  if [ -n "${home:-}" ]; then
    local dd_dir="${SIL_DEPOTDOWNLOADER_DIR:-$home/cache/depotdownloader}"
    rm -rf "$dd_dir/DepotDownloader.zip.part.$$" "$dd_dir/.stage.$$" "$dd_dir/.DepotDownloader.copy.$$" 2>/dev/null || true
  fi
}
_mw3_on_signal() {
  local code=$1
  _mw3_cleanup
  exit "$code"
}
trap '_mw3_cleanup' EXIT
trap '_mw3_on_signal 143' TERM
trap '_mw3_on_signal 130' INT
trap '_mw3_on_signal 129' HUP

kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
. "$kit/tools/external-drives.sh"
. "$kit/tools/dl-progress.sh"
. "$kit/tools/depotdownloader.sh"

export WINEPREFIX="$home/prefix-steam"
steamdir="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
. "$kit/tools/steam-session.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
emit_stage() { printf 'MW3_EVENT|STAGE|%s|%s\n' "$1" "$2"; }

default_mw3_dir="$home/games/Call of Duty Modern Warfare 3"
settings_conf="$home/settings.conf"
plutonium_prefix="$home/prefix"
plutonium_root="$plutonium_prefix/drive_c/users/crossover/AppData/Local/Plutonium"

saved_iw5_dir() {
  [ -f "$settings_conf" ] || return 0
  sed -n 's/^IW5_DIR=//p' "$settings_conf" 2>/dev/null | tail -n 1
}

count_completed_depots() {
  local dir=$1
  [ -d "$dir/.siliconium-mw3-stage" ] || { printf '0\n'; return 0; }
  /usr/bin/python3 -I "$kit/tools/mw3-depot.py" --count-completed "$dir" 2>/dev/null || printf '0\n'
}

has_resumable_stage() {
  local dir=$1
  [ -d "$dir/.siliconium-mw3-stage" ] || return 1
  /usr/bin/python3 -I "$kit/tools/mw3-depot.py" --is-resumable "$dir" >/dev/null 2>&1
}

validate_target_dir() {
  local raw=$1 val_out val_rc=0 probe parent mi m_mp m_fs m_ro m_tot m_avail m_ext
  [ -n "$raw" ] || die "Choose a destination folder for Modern Warfare 3."

  # Single source of truth for canonical path, symlink, system dir, and steamapps/common checks.
  val_out=$(/usr/bin/python3 -I "$kit/tools/mw3-depot.py" --validate-dir "$raw" --steam-prefix "$WINEPREFIX" 2>&1) || val_rc=$?
  if [ "$val_rc" -ne 0 ]; then
    val_out=${val_out#ERROR: }
    die "${val_out:-Choose a valid destination folder for Modern Warfare 3.}"
  fi

  # Check nearest existing parent for read-only filesystem or missing permissions.
  probe=$raw
  while [ ! -d "$probe" ]; do
    parent=$(dirname -- "$probe")
    [ "$parent" != "$probe" ] || break
    probe=$parent
  done
  if [ -d "$probe" ]; then
    mi=$(sil_ext_mount_info "$probe" 2>/dev/null || true)
    if [ -n "$mi" ]; then
      IFS='|' read -r m_mp m_fs m_ro m_tot m_avail m_ext <<< "$mi"
      if [ "$m_ro" = "1" ]; then
        if [ "$m_fs" = "ntfs" ]; then
          die "This drive is formatted as NTFS, which is read-only on macOS. Choose an APFS or exFAT drive."
        fi
        die "This drive is read-only. Choose a writable destination folder."
      fi
    fi
  fi

  mkdir -p "$raw" 2>/dev/null ||
    die "Siliconium cannot create the destination folder. Check folder permissions and try again."
  MW3_TEMP_PROBE="$raw/.siliconium-write-test.$$"
  if ! : > "$MW3_TEMP_PROBE" 2>/dev/null; then
    MW3_TEMP_PROBE=""
    die "Siliconium cannot write to the selected destination folder. Check drive permissions and try again."
  fi
  rm -f "$MW3_TEMP_PROBE"
  MW3_TEMP_PROBE=""
}

case "${1:-}" in
status)
  [ -f "$steamdir/Steam.exe" ] && echo "steam_installed=yes" || echo "steam_installed=no"
  steam_logged_on && echo "steam_signedin=yes" || echo "steam_signedin=no"
  echo "steam_has_token=no"
  steam_client_running && echo "steam_running=yes" || echo "steam_running=no"
  sil_dd_is_installed && echo "depot_downloader=installed" || echo "depot_downloader=missing"
  printf 'default_dir=%s\n' "$default_mw3_dir"
  cur_iw5=$(saved_iw5_dir)
  printf 'iw5_dir=%s\n' "$cur_iw5"

  resumable_dir=""
  completed=0
  for cand in "$cur_iw5" "$default_mw3_dir"; do
    [ -n "$cand" ] && [ -d "$cand" ] || continue
    c=$(count_completed_depots "$cand")
    if [ "$c" -gt 0 ] || has_resumable_stage "$cand"; then
      resumable_dir=$cand
      completed=$c
      break
    fi
  done
  printf 'resumable_dir=%s\n' "$resumable_dir"
  printf 'completed_depots=%s\n' "$completed"
  ;;

download)
  shift
  target_dir=${1:-}
  [ -n "$target_dir" ] || die "usage: mw3-depot.sh download <target_dir> [--qr] [--revalidate]"
  shift || true

  revalidate=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --qr) ;; # QR authentication is always used (zero Steam usernames in argv).
      --revalidate) revalidate=1 ;;
      *) die "unknown option: $1" ;;
    esac
    shift
  done

  # Sweep abandoned private session directories immediately at startup, BEFORE
  # destination validation, downloader preparation, or disk-space checks (H7).
  sweep_rc=0
  /usr/bin/python3 -I "$kit/tools/mw3-depot.py" --sweep-sessions --cache-dir "$home/cache" || sweep_rc=$?
  if [ "$sweep_rc" -ne 0 ]; then
    printf '==> Warning: could not clean up all prior temporary Steam sessions (exit %s).\n' "$sweep_rc" >&2
  fi

  validate_target_dir "$target_dir"

  if ! sil_dd_is_installed; then
    emit_stage preparing "Downloading DepotDownloader v${SIL_DD_VERSION}..."
  fi
  sil_ensure_depotdownloader || die "Could not prepare DepotDownloader."

  py_args=(
    --dd "$SIL_DD_BIN"
    --dir "$target_dir"
    --steam-prefix "$WINEPREFIX"
    --cache-dir "$home/cache"
    --settings "$settings_conf"
    --plutonium-root "$plutonium_root"
    --plutonium-prefix "$plutonium_prefix"
    --kit "$kit"
    --qr
  )
  [ "$revalidate" -eq 1 ] && py_args+=(--revalidate)

  exec /usr/bin/python3 -I "$kit/tools/mw3-depot.py" "${py_args[@]}"
  ;;

*)
  die "usage: mw3-depot.sh status | download <target_dir> [--qr] [--revalidate]"
  ;;
esac
