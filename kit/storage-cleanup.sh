#!/bin/bash
# Siliconium: Smart Storage & Shader Cleanup wrapper.
#
#   storage-cleanup.sh --scan [--json] [--stale-days N]
#   storage-cleanup.sh --policy [--set KEY=VALUE ...] [--json]
#   storage-cleanup.sh --clean --scope <shaders|engines|orphans|logs|build-cache|game-parts|full|auto> \
#       [--game <id>] [--parts <shaders,engine,prefix,logs,build-cache,config,game-files>] [--dry-run] [--auto] [--force] [--trash] \
#       [--from-uninstall] [--include-game-files --confirm-game-files <id>] [--json]
#
# Progress lines start with "==> "; errors with "ERROR: ".
set -uo pipefail
kit=$(cd -- "$(dirname -- "$0")" && pwd)
home=${SIL_HOME:-"$HOME/Library/Application Support/Siliconium"}
if [ -f "$kit/tools/migrate.sh" ]; then
  . "$kit/tools/migrate.sh"
fi

tool="$kit/tools/storage-cleanup.py"
if [ ! -f "$tool" ] || [ -L "$tool" ]; then
  printf 'ERROR: Missing storage cleanup engine (%s)\n' "$tool" >&2
  exit 1
fi

py="/usr/bin/python3"
if [ ! -x "$py" ]; then
  py=$(command -v python3 2>/dev/null || true)
fi
if [ -z "$py" ] || [ ! -x "$py" ]; then
  printf 'ERROR: python3 is required for storage cleanup\n' >&2
  exit 1
fi

export SIL_HOME="$home"
exec "$py" -IB "$tool" "$@"
