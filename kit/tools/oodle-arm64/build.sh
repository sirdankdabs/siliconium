#!/usr/bin/env bash
# Build Siliconium's clean-room Native ARM64 Oodle Kraken interposer & verifier.
# Requires ONLY stock macOS /usr/bin/clang (zero Windows cross-compiler!).
# SPDX-License-Identifier: MIT
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${1:-$DIR}"
mkdir -p "$OUT_DIR"

CFLAGS=(-arch arm64 -O3 -mcpu=apple-m1 -Wall -Wextra -Werror)

echo "[oodle-arm64] Building liboodle-arm64.dylib -> $OUT_DIR/liboodle-arm64.dylib"
/usr/bin/clang "${CFLAGS[@]}" -dynamiclib \
    -install_name "@rpath/liboodle-arm64.dylib" \
    -o "$OUT_DIR/liboodle-arm64.dylib" \
    "$DIR/kraken_arm64.c" \
    "$DIR/kraken_huff6_arm64.S" \
    "$DIR/oodle_arm64_hook.c" \
    "$DIR/oodle_arm64_tramp.S"

/usr/bin/codesign -s - --force "$OUT_DIR/liboodle-arm64.dylib" >/dev/null 2>&1 || true

echo "[oodle-arm64] Building test_kraken -> $OUT_DIR/test_kraken"
/usr/bin/clang "${CFLAGS[@]}" \
    -o "$OUT_DIR/test_kraken" \
    "$DIR/kraken_arm64.c" \
    "$DIR/kraken_huff6_arm64.S" \
    "$DIR/test_kraken.c"

echo "[oodle-arm64] Build complete."
