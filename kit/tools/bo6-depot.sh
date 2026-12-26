#!/bin/bash
# Siliconium: thin runner for Black Ops 6 Steam DepotDownloader orchestrator (kit/tools/bo6-depot.py).
# Kept separate from kit/bo6.sh so BO6 launch/status/detect/profile stay 100% free of python3 references.
set -uo pipefail
tools_dir=$(cd -- "$(dirname -- "$0")" && pwd)
exec /usr/bin/python3 -I "$tools_dir/bo6-depot.py" "$@"
