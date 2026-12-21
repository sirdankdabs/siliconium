#!/bin/bash
# Siliconium: Plutonium Modern Warfare 3 (IW5) Dedicated Server depot downloader.
#
#   mw3-depot.sh status                             key=value readiness & resume status
#   mw3-depot.sh download <dir> [--qr] [--revalidate]
#                                                   downloads official 32-bit MW3 depots
#                                                   (42682 + 42683) into one unified folder
#
# Progress lines start with "MW3_EVENT|" or "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
. "$kit/tools/migrate.sh"
. "$kit/tools/external-drives.sh"
. "$kit/tools/dl-progress.sh"
. "$kit/tools/depotdownloader.sh"

engine="$home/engine"
wine="$engine/lib/wine/x86_64-unix/wine"
export WINEPREFIX="$home/prefix-steam"
steamdir="$WINEPREFIX/drive_c/Program Files (x86)/Steam"
. "$kit/tools/steam-session.sh"

step() { printf '==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
emit_stage() { printf 'MW3_EVENT|STAGE|%s|%s\n' "$1" "$2"; }

default_mw3_dir="$home/games/Call of Duty Modern Warfare 3"
settings_conf="$home/settings.conf"
plutonium_root="$home/prefix/drive_c/users/crossover/AppData/Local/Plutonium"

saved_iw5_dir() {
  [ -f "$settings_conf" ] || return 0
  sed -n 's/^IW5_DIR=//p' "$settings_conf" 2>/dev/null | tail -n 1
}

count_completed_depots() {
  local dir=$1
  [ -f "$dir/.siliconium-iw5-depots.json" ] || { printf '0\n'; return 0; }
  /usr/bin/python3 -I - "$dir" <<'PY' 2>/dev/null || printf '0\n'
import json, os, sys
d = sys.argv[1]
p = os.path.join(d, ".siliconium-iw5-depots.json")
try:
    data = json.load(open(p, "r", encoding="utf-8"))
    depots = data.get("depots", {}) if isinstance(data, dict) else {}
except Exception:
    print(0)
    sys.exit(0)
expected = {
    "42682": "2661317971072643596",
    "42683": "1595601894688570808",
}
done = 0
for dep_id, man_id in expected.items():
    if depots.get(dep_id) == man_id and os.path.isfile(os.path.join(d, ".DepotDownloader", f"{dep_id}_{man_id}.manifest")):
        done += 1
print(done)
PY
}

has_valid_steam_token() {
  /usr/bin/python3 -I "$kit/tools/mw3-depot.py" --check-steam-token "$WINEPREFIX" >/dev/null 2>&1
}

resolve_real_path() {
  local p=$1 tail="" parent
  while [ ! -e "$p" ]; do
    parent=$(dirname -- "$p")
    [ "$parent" != "$p" ] || break
    if [ -n "$tail" ]; then
      tail="$(basename -- "$p")/$tail"
    else
      tail="$(basename -- "$p")"
    fi
    p=$parent
  done
  if [ -d "$p" ]; then
    p=$(cd -P -- "$p" 2>/dev/null && pwd -P) || true
  fi
  if [ -n "$tail" ]; then
    printf '%s/%s\n' "${p%/}" "$tail"
  else
    printf '%s\n' "$p"
  fi
}

validate_target_dir() {
  local raw=$1 real_target steam_common probe mi m_mp m_fs m_ro m_tot m_avail m_ext
  [ -n "$raw" ] || die "Choose a destination folder for Modern Warfare 3."
  real_target=$(resolve_real_path "$raw")
  # Never install inside Steam's steamapps/common so Steam cannot overwrite the 32-bit files with its 64-bit build.
  case "$real_target/" in
    */steamapps/common/*|*/SteamApps/common/*)
      die "Choose a folder outside Steam's steamapps/common directory so Steam does not overwrite the 32-bit files with its 64-bit update."
      ;;
  esac
  if [ -d "$steamdir" ]; then
    steam_common=$(resolve_real_path "$steamdir/steamapps/common")
    case "$real_target/" in
      "$steam_common/"*)
        die "Choose a folder outside Steam's library folder so Steam does not overwrite the 32-bit files."
        ;;
    esac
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
  probe="$raw/.siliconium-write-test.$$"
  if ! : > "$probe" 2>/dev/null; then
    die "Siliconium cannot write to the selected destination folder. Check drive permissions and try again."
  fi
  rm -f "$probe"
}

case "${1:-}" in
status)
  [ -f "$steamdir/Steam.exe" ] && echo "steam_installed=yes" || echo "steam_installed=no"
  steam_logged_on && echo "steam_signedin=yes" || echo "steam_signedin=no"
  has_valid_steam_token && echo "steam_has_token=yes" || echo "steam_has_token=no"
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
    if [ "$c" -gt 0 ] && [ "$c" -lt 2 ]; then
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

  use_qr=0
  revalidate=0
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --qr) use_qr=1 ;;
      --revalidate) revalidate=1 ;;
      *) die "unknown option: $1" ;;
    esac
    shift
  done

  validate_target_dir "$target_dir"

  if ! sil_dd_is_installed; then
    emit_stage preparing "Downloading DepotDownloader v${SIL_DD_VERSION}..."
  fi
  sil_ensure_depotdownloader || die "Could not prepare DepotDownloader."

  # Exit immediately if cancelled while waiting for Steam sign-in.
  trap 'exit 143' TERM
  trap 'exit 130' INT

  if [ "$use_qr" -eq 0 ]; then
    has_tok=0
    has_valid_steam_token && has_tok=1 || true

    if [ "$has_tok" -ne 1 ]; then
      if [ ! -f "$steamdir/Steam.exe" ]; then
        if [ -x "$wine" ]; then
          emit_stage installing_steam "Installing Steam for Windows..."
          /bin/bash "$kit/steam.sh" setup || die "Could not install Steam for Windows."
        else
          emit_stage qr "Steam Library is not installed yet. Sign in with the Steam mobile app QR code."
          use_qr=1
        fi
      fi

      if [ "$use_qr" -eq 0 ]; then
        wait_mark="0:0"
        if ! steam_client_running; then
          wait_mark=$(steam_connection_mark)
        fi
        emit_stage waiting_signin "Sign in to Steam and tick Remember me. Siliconium will close Steam and start downloading automatically."
        /bin/bash "$kit/steam.sh" open >/dev/null 2>&1 || true

        poll_step=${SIL_MW3_SIGNIN_POLL_STEP:-0.5}
        max_polls=${SIL_MW3_SIGNIN_MAX_POLLS:-1200}
        token_grace_polls=${SIL_MW3_TOKEN_GRACE_POLLS:-30}
        logged_polls=0
        i=0
        signed_ready=0
        while [ "$i" -lt "$max_polls" ]; do
          if has_valid_steam_token && steam_logged_on "$wait_mark"; then
            signed_ready=1
            break
          fi
          if steam_logged_on "$wait_mark"; then
            logged_polls=$((logged_polls + 1))
            if [ "$logged_polls" -ge "$token_grace_polls" ]; then
              emit_stage qr "No saved Steam token found (Remember me may be unchecked). Switching to Steam QR sign-in."
              use_qr=1
              signed_ready=1
              break
            fi
          else
            logged_polls=0
          fi
          sleep "$poll_step"
          i=$((i + 1))
        done

        if [ "$signed_ready" -ne 1 ]; then
          die "Timed out waiting for Steam sign-in. Sign in to Steam (tick Remember me) and try again, or use QR sign-in."
        fi
      fi
    fi

    # Close running Steam cleanly before launching DepotDownloader so Steam
    # flushes local.vdf and releases its CM session.
    if steam_client_running; then
      emit_stage closing_steam "Closing Steam before starting download..."
      /bin/bash "$kit/steam.sh" quit || die "Could not close Steam. Close Steam manually and try again."
      post_quit_sleep=${SIL_MW3_POST_QUIT_SLEEP:-1}
      [ "$post_quit_sleep" = "0" ] || sleep "$post_quit_sleep"
    fi

    # Re-check token once after shutdown; if still missing, fall back cleanly to QR.
    if [ "$use_qr" -eq 0 ] && ! has_valid_steam_token; then
      emit_stage qr "No saved Steam token found. Switching to Steam QR sign-in."
      use_qr=1
    fi
  fi

  py_args=(
    --dd "$SIL_DD_BIN"
    --dir "$target_dir"
    --steam-prefix "$WINEPREFIX"
    --cache-dir "$home/cache"
    --settings "$settings_conf"
    --plutonium-root "$plutonium_root"
    --kit "$kit"
  )
  [ "$use_qr" -eq 1 ] && py_args+=(--qr)
  [ "$revalidate" -eq 1 ] && py_args+=(--revalidate)

  exec /usr/bin/python3 -I "$kit/tools/mw3-depot.py" "${py_args[@]}"
  ;;

*)
  die "usage: mw3-depot.sh status | download <target_dir> [--qr] [--revalidate]"
  ;;
esac
