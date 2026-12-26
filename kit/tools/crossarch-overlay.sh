#!/bin/bash
# Apply the signed app's Wine overlay to an unpacked, SHA-verified Wine base.
# Modules that require macOS 27 are built only in the external runtime stage.
set -euo pipefail
export LC_ALL=C
umask 022

fail() { printf 'CrossArchitecture overlay: %s\n' "$*" >&2; exit 1; }
[ "$#" -eq 2 ] || fail "expected overlay.tar.xz and the staging root"
overlay=$1
top=${2%/}
stage=${top%/*}
version=$(SYSTEM_VERSION_COMPAT=0 /usr/bin/sw_vers -productVersion)
major=${version%%.*}
[[ $major =~ ^[0-9]+$ && $major -ge 27 ]] || fail "requires macOS 27 or newer"
[[ ( ${stage##*/} == *-crossarch-engine.tmp.?????? || ${stage##*/} == crossarch-base-*.tmp.?????? ) && ! -L $stage &&
   ${top##*/} != . && ${top##*/} != .. && -d $top && ! -L $top ]] ||
  fail "expected a temporary CrossArchitecture engine"
[[ -f $overlay && ! -L $overlay ]] || fail "missing overlay"
top=$(cd -P "$top" && pwd)
unix=lib/wine/aarch64-unix
dirs=(bin "$unix" lib/wine/aarch64-windows lib/wine/i386-windows)
for dir in lib lib/wine "${dirs[@]}"; do
  [[ -d "$top/$dir" && ! -L "$top/$dir" ]] || fail "invalid Wine directory $dir"
done

# Keep the base intact until every patch, executable and signature checks out.
work=$(/usr/bin/mktemp -d "$top/.overlay.XXXXXX")
trap '/bin/rm -rf "$work"' EXIT
/usr/bin/tar -xJf "$overlay" -C "$work"
for dir in patches lib lib/wine "${dirs[@]}"; do
  [[ -d "$work/$dir" && ! -L "$work/$dir" ]] || fail "invalid overlay directory $dir"
done
modules=(dnsapi mountmgr nsiproxy ntdll opengl32 winebus winecoreaudio winevulkan ws2_32)
for name in "${modules[@]}"; do
  old="$top/$unix/$name.so"
  delta="$work/patches/$name.so.bsdiff"
  [[ -f $old && ! -L $old && -f $delta && ! -L $delta &&
     ! -e "$work/$unix/$name.so" && ! -L "$work/$unix/$name.so" ]] ||
    fail "invalid Wine base or patch for $name.so"
done

verify() {
  (cd "$1" && /usr/bin/shasum -a 256 --quiet --strict -c "$work/patches/$2.sha256") ||
    fail "SHA-256 mismatch in $2"
}
verify "$top" base
verify "$work" deltas
for name in "${modules[@]}"; do
  /usr/bin/bspatch "$top/$unix/$name.so" "$work/$unix/$name.so" "$work/patches/$name.so.bsdiff"
  /bin/chmod 700 "$work/$unix/$name.so"
done
verify "$work" output
/usr/bin/codesign --verify --strict "$work/bin/wineserver" "$work/$unix/"*.so

for dir in "${dirs[@]}"; do
  for file in "$work/$dir/"*; do
    target="$top/$dir/${file##*/}"
    [[ -f $file && ! -L $file && ! -L $target && ! -d $target ]] ||
      fail "invalid overlay destination in $dir"
  done
done
for dir in "${dirs[@]}"; do
  /bin/mv -f "$work/$dir/"* "$top/$dir/"
done
