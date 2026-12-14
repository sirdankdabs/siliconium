#!/bin/bash
# Run registration against simulated processes, Steam connection states and registry.
set -euo pipefail
sourceKit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
kit="$tmp/kit" steamdir="$tmp/Steam" dir="$tmp/Game" log="$tmp/launch.log"
mkdir -p "$kit/tools" "$steamdir/logs" "$dir" "$tmp/other"
printf '#!/bin/bash\nexit 0\n' > "$kit/tools/displaymode"
chmod +x "$kit/tools/displaymode"
. "$sourceKit/tools/steam-games.sh"
. "$sourceKit/tools/steam-session.sh"
. "$sourceKit/tools/steam-registration.sh"
plain_wine=wine-stub s_client= live=0 scenario=normal
history="$steamdir/logs/connection_log.txt"
die() { echo "ERROR: $*" >&2; exit 1; }
ps() {
  if [ "$1" = -ww ]; then
    if [ "$3" = 2345 ] && [ "$scenario" != untagged ]; then
      echo "$ck_sp +set sil_registration $ck_token"
    else
      echo "$ck_sp +set sil_registration ${ck_token:-none}-unrelated"
    fi
    return
  fi
  printf '%s\n' ' 100 steamwebhelper.exe' ' 101 C:\Other\Steam.exe' ' 102 fakeSteam.exe'
  [ "$live" = 0 ] || echo ' 4321 Steam.exe'
  if [ -n "${ck_sp:-}" ]; then
    echo " 2344 $ck_sp"
    if [ -e "$tmp/request" ] && [ ! -e "$tmp/stopped" ]; then echo " 2345 C:\\Games\\$ck_sp"; fi
  fi
  return 0
}
lsof() {
  case "$4" in
    4321) echo "n$steamdir" ;;
    2345) echo "n$dir" ;;
    *) echo "n$tmp/other" ;;
  esac
}
kill() { printf '%s\n' "$*" >> "$tmp/stopped"; }
sleep() { if [ ! -e "$tmp/request" ] && [ "$1" = 0.25 ]; then /bin/sleep 0.01; fi; }
env() {
  shift 3
  case "$1 $2" in
    "reg query")
      case "$scenario" in
        cached) ;;
        alternate) [[ "$3" = HKCU* ]] || return 1 ;;
        missing) return 1 ;;
        *) [ -e "$tmp/request" ] || return 1 ;;
      esac
      printf '    %s   REG_SZ   TEST-ONLY-TEST-ONLY\r\n' "$5" ;;
    "reg add") echo "$3" > "$tmp/copied" ;;
    "Steam.exe -applaunch") printf '%s\n' "$*" > "$tmp/request" ;;
    *) return 1 ;;
  esac
}
reject() { if "$@"; then die "Unexpected success: $*"; fi; }
reject steam_ready
echo '[01] [Logged On, test]' > "$history"
reject steam_ready
live=1
steam_ready
mark=$(steam_connection_mark)
reject steam_logged_on "$mark"
echo '[02] [Logging Off, test]' >> "$history"
reject steam_ready
echo '[03] [Logged On, test]' >> "$history"
steam_wait_login "$mark" 1
mark=$(steam_connection_mark)
mv "$history" "$history.old"
echo '[04] [Logged On, after rotation]' > "$history"
steam_ready "$mark"
live=0
reject steam_wait_login 0:0 20
# Check the actual reuse/start/reconnect dispatcher without Wine or Steam.
(
  sed -n '/^ensure_running() {/,/^}/p' "$sourceKit/steam.sh" > "$tmp/ensure.sh"
  . "$tmp/ensure.sh"
  step() { echo "$*" >> "$tmp/progress"; }
  running() { steam_client_running; }
  steam_cmd() { exit 2; }
  start_steam() {
    [ "$1" = -silent ]
    echo started >> "$tmp/starts"
    live=1
    if [ "$scenario" = normal ]; then echo '[05] [Logged On, current]' >> "$history"; fi
  }
  sleep() { if [ "$1" = 0.25 ]; then live=0; fi; }
  # A historical login must not count when the child fails to sign in.
  scenario=failed
  if ensure_running optional; then exit 1; fi
  live=0 scenario=normal
  ensure_running silent
  ensure_running silent
  [ "$(wc -l < "$tmp/starts")" -eq 2 ]
  echo '[06] [Logging Off, shutdown]' >> "$history"
  ensure_running reconnect
  [ "$(wc -l < "$tmp/starts")" -eq 3 ]
  steam_ready
)
live=1
check_classic() {
  s_id=$1 s_part=$2
  steam_title "$s_id" "$s_part"
  rm -f "$tmp/request" "$tmp/stopped" "$tmp/copied"
  scenario=normal
  steam_register_classic > "$tmp/steps"
  grep -Eq "^Steam.exe -applaunch $s_app \\+set sil_registration sil[0-9]+-[0-9]+-[0-9]+$" "$tmp/request"
  printf '%s\n' '-TERM 2345' | cmp - "$tmp/stopped"
  grep -q 'Finishing first-time setup' "$tmp/steps"
  if grep -q TEST-ONLY "$log" "$tmp/steps"; then exit 1; fi
  rm "$tmp/request" "$tmp/stopped"
  scenario=cached
  steam_register_classic
  scenario=alternate
  steam_register_classic
  grep -Fq 'Wow6432Node' "$tmp/copied"
  [ ! -e "$tmp/request" ]
}
for game in cod1 uo cod2; do
  for part in sp mp; do check_classic "$game" "$part"; done
done
scenario=untagged
touch "$tmp/request"
if (steam_register_classic) > "$tmp/steps" 2>&1; then exit 1; fi
grep -q 'already running' "$tmp/steps"
[ ! -s "$tmp/request" ] && [ ! -e "$tmp/stopped" ] || exit 1
rm "$tmp/request"
if (steam_register_classic) > "$tmp/steps" 2>&1; then exit 1; fi
grep -q 'Close the first-time setup window' "$tmp/steps"
[ ! -e "$tmp/stopped" ]
rm "$tmp/request"
scenario=missing
if (steam_register_classic) > "$tmp/steps" 2>&1; then exit 1; fi
grep -q "Steam hasn't registered" "$tmp/steps"
rm "$tmp/request" "$tmp/stopped"
s_client=own
steam_register_classic
s_client= s_own=1
steam_register_classic
while IFS=: read -r s_id s_part; do
  case "$s_id" in cod1|uo|cod2) continue ;; esac
  steam_title "$s_id" "$s_part"
  steam_register_classic
done < <(sed -n 's/^ *\([a-z0-9]*:[a-z]*\)) *s_exe=.*/\1/p' "$sourceKit/tools/steam-games.sh")
[ ! -e "$tmp/request" ] && [ ! -e "$tmp/stopped" ] || exit 1
echo 'Steam session, first-run registration, cached keys and isolated shutdown passed'
