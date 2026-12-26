#!/bin/bash
# Check the Swift UI and actual launcher assignments together. TSV on stdout.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export SIL_HOME="$tmp/data"
swiftc "$root/app/Sources/Siliconium/GameCatalog.swift" "$root/app/Sources/Siliconium/IW8GraphicsConfig.swift" "$root/tests/catalog.swift" -o "$tmp/catalog"
"$tmp/catalog" > "$tmp/routes"
. "$kit/tools/steam-games.sh"
printf 'Source\tGame\tMode\tExecutable or action\tMods\tAppID\tAPI\tFamily\tInput\tAsync\tVia Steam\n'
while IFS=$'\t' read -r source game mode exe mods; do
  printf '%s\t%s\t%s\t%s\t%s' "$source" "$game" "$mode" "$exe" "$mods"
  case "$source:$game" in
    Own:cod3) [ "$mode:$exe" = "sp:Call of Duty 3 (USA).iso" ] && [ -f "$kit/cod3.sh" ] || exit 1 ;;
    Own:coldwar) [ "$mode:$exe" = "play:BlackOpsColdWar.exe" ] && [ -f "$kit/coldwar.sh" ] || exit 1 ;;
    Own:bo6) [ "$mode:$exe" = "play:sp24/sp24-cod.exe" ] && [ -f "$kit/bo6.sh" ] || exit 1 ;;
    Own:mw19) [ -f "$kit/mw19.sh" ] ;;
    Own:vanguard) [ "$mode" = "play" ] && [ -f "$kit/iw-dx12.sh" ] || exit 1 ;;
    Own:mwii|Own:mwiii) [ "$mode" = "sp" -o "$mode" = "mp" -o "$mode" = "play" ] && [ -f "$kit/iw-dx12.sh" ] || exit 1 ;;
    Own:mw4) [ -f "$kit/mw4.sh" ] ;;
    Steam:*|Own:*)
      steam_title "$game" "$mode" || { echo "Unknown $game-$mode" >&2; exit 1; }
      [ "$s_exe" = "$exe" ] || { echo "Mismatch for $game-$mode ($s_exe vs $exe)" >&2; exit 1; }
      printf '\t%s\t%s\t%s\t%s\t%s\t%s' "$s_app" "$s_api" "$s_kind" "$s_pad" "$s_async" "$s_own"
      ;;
    Tool:*) [ -f "$kit/bo3-modtools.sh" ] ;;
    Kronos:*) [ -f "$kit/bo7-kronos.sh" ] ;;
    Battle.net:*) [ -f "$kit/tools/battlenet-games.sh" ] ;;
  esac
  printf '\n'
done < "$tmp/routes"
