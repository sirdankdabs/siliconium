#!/bin/bash
# Add native slices to Siliconium's staged BO3 tools. Keep the original Intel
# launcher for Steam environments that select x86_64. The game and in-process
# plug-ins remain Intel binaries.
set -euo pipefail
src=$(cd "$(dirname "$0")/.." && pwd)
bundle=${1:?path to the staged BO3MacFix folder}
original="$src/../../kit/payload/bo3/1 - Install/BO3MacFix"
[ "$bundle" -ef "$original" ] && { echo "Build only in staging" >&2; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
(cd "$bundle" && /usr/bin/shasum -a 256 -c SHA256SUMS)
build_host() {
  local tool=$1
  shift
  clang -O2 -arch arm64 -mmacosx-version-min=15.0 -fmacro-prefix-map="$src=." \
    -framework CoreFoundation -framework Foundation "$@" -o "$tmp/$tool"
  codesign -fs - "$tmp/$tool" 2>/dev/null
  lipo -create "$original/$tool" "$tmp/$tool" -output "$bundle/$tool"
  lipo -thin arm64 "$bundle/$tool" -output "$tmp/$tool.native"
  cmp "$tmp/$tool" "$tmp/$tool.native"
  lipo -thin x86_64 "$bundle/$tool" -output "$tmp/$tool.intel"
  cmp "$original/$tool" "$tmp/$tool.intel"
  codesign --verify --all-architectures --strict "$bundle/$tool"
}
build_host AppBundleExe "$src/launcher/launcher.m"
build_host Install_BO3MacFix "$src/installer/"{installer.c,utilities.c,native.m}
(cd "$bundle" && /usr/bin/shasum -a 256 BO3MacFix.dylib AppBundleExe ../BO3MacClient.dylib Install_BO3MacFix > SHA256SUMS)
