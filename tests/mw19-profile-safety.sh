#!/bin/bash
# Synthetic Wine user trees only. Never source the actual launcher.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mw19-profiles.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
sed -n '/^mw19_profile_dirs() {/,/^}/p' "$kit/mw19.sh" > "$tmp/helper.sh"
. "$tmp/helper.sh"
. "$kit/tools/iw8-profile.sh"
game="Call of Duty Modern Warfare"
scratch=AppData/Roaming/r4v3n_steam_files
special=(Public Default 'dEfAuLt UsEr' 'All Users' .hidden)

fixture() {
  mkdir -p "$1/Documents/$game"/{report,players} "$1/$scratch"
  echo keep > "$1/Documents/$game/report/~crash"
  echo keep > "$1/$scratch/data"
}

untouched() {
  test "$(cat "$1/Documents/$game/report/~crash")" = keep
  test "$(cat "$1/$scratch/data")" = keep
  test -z "$(ls -A "$1/Documents/$game/players")"
}

for engine in native crossarch; do
  prefix="$tmp/prefix-mw19-$engine"
  users="$prefix/drive_c/users"
  user="$users/local user"
  outside="$tmp/outside $engine"
  for name in "${special[@]}"; do fixture "$users/$name"; done
  fixture "$outside"
  mkdir -p "$user"
  ln -s "$outside" "$users/link"
  ln -s "$outside/Documents" "$user/Documents"
  mw19_profile_dirs "$prefix" prepare
  test ! -L "$user/Documents"
  test -d "$user/Documents/$game/players"
  fixture "$user"
  ln -s "$outside" "$user/$scratch/link"
  other="$user/Documents/$game (1.64.5)"
  mkdir -p "$other"/{report,players}
  echo keep > "$other/report/~crash"
  mw19_profile_dirs "$prefix" prepare
  test ! -e "$user/Documents/$game/report/~crash"
  test -f "$user/$scratch/data"
  sil_iw8_tune_profiles "$prefix" .stamp current 1 1 16 0.50 4 1920x1080 85 1 Low 'SMAA 1x'
  test -s "$user/Documents/$game/players/config.cfg"
  echo again > "$user/Documents/$game/report/~crash"
  mw19_profile_dirs "$prefix" cleanup
  test ! -e "$user/Documents/$game/report/~crash"
  test ! -e "$user/$scratch"
  test -s "$user/Documents/$game/players/config.cfg"
  test "$(cat "$other/report/~crash")" = keep
  test -z "$(ls -A "$other/players")"
  for name in "${special[@]}"; do untouched "$users/$name"; done
  untouched "$outside"
  echo "PASS MW19 $engine isolates Documents, special users, linked users and versioned profiles"
done

# Swap one component at a time, including after launch. Neither cleanup
# target may escape the prefix. Reject redirected save locations on prepare.
for path in "$prefix" "$prefix/drive_c" "$users" "$user" "$user/Documents" \
            "$user/Documents/$game" "$user/Documents/$game/players" "$user/Documents/$game/report" \
            "$user/AppData" "$user/AppData/Roaming" "$user/$scratch"; do
  fixture "$user"
  mv "$path" "$tmp/redirect"
  ln -s "$tmp/redirect" "$path"
  case "$path" in
    "$prefix"|"$prefix/drive_c"|"$users"|"$user"|"$user/Documents/$game"|*/players)
      if mw19_profile_dirs "$prefix" prepare 2>/dev/null; then exit 1; fi ;;
  esac
  mw19_profile_dirs "$prefix" cleanup 2>/dev/null || true
  test -L "$path"
  rm "$path"
  mv "$tmp/redirect" "$path"
  case "$path" in
    */AppData|*/Roaming|*/r4v3n_steam_files) test -f "$user/$scratch/data" ;;
    */players) test -s "$user/Documents/$game/players/config.cfg" ;;
    *) test -f "$user/Documents/$game/report/~crash" ;;
  esac
done
untouched "$outside"
echo 'PASS MW19 never follows redirected profile or cleanup paths'
