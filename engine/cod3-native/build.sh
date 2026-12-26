#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

JOBS="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
CLEAN=0
RUN_TESTS=0
TARGET="SiliconiumCOD3"

for arg in "$@"; do
  case "$arg" in
    --clean) CLEAN=1 ;;
    --test)  RUN_TESTS=1 ;;
    --all)   RUN_TESTS=1; TARGET="SiliconiumCOD3" ;;
    --headers) make check-headers; exit 0 ;;
    *) TARGET="$arg" ;;
  esac
done

if [[ "$CLEAN" -eq 1 ]]; then
  make clean
fi

make -j"$JOBS" "$TARGET"

if [[ "$RUN_TESTS" -eq 1 ]]; then
  make -j"$JOBS" test_ee test_vu_bus test_sys test_gs_metal
  ./build/bin/test_ee
  ./build/bin/test_vu_bus
  ./build/bin/test_sys
  ./build/bin/test_gs_metal
fi
