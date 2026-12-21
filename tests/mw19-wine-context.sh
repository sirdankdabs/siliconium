#!/bin/bash
# Exercise the bundled Wine delta and private engine cache without starting Wine.
set -euo pipefail
kit=${KIT:-$(cd "$(dirname "$0")/../kit" && pwd)}
tmp=$(mktemp -d "${TMPDIR:-/tmp}/mw19-context.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
. "$kit/tools/digest.sh"
. "$kit/tools/iw8-crossarch-abi.sh"
. "$kit/tools/mw19-wine-context.sh"
. "$kit/tools/engine-swap.sh"
unset MW19_ARM64EC_CONTEXT

reject() {
  if "$@"; then echo "Unexpected success: $*" >&2; exit 1; fi
}
module=lib/wine/aarch64-windows/ntoskrnl.exe
delta="$kit/payload/mw19/wine-arm64ec-guest-context.bsdiff"
base="$tmp/base"
/usr/bin/tar -xOJf "$kit/payload/bo7/crossarch-overlay.tar.xz" "./$module" > "$base"
test "$(sil_digest_file "$base")" = "$sil_mw19_original_kernel"
test "$(sil_digest_file "$delta")" = "$sil_mw19_context_delta"
stage=$(mktemp -d "$tmp/mw19-crossarch-engine.tmp.XXXXXX")
top="$stage/Wine Test"
kernel="$top/$module"
mkdir -p "${kernel%/*}"
cp "$base" "$kernel"

# Every link points to valid data. Reject it even when the digest matches.
for path in "$stage" "$top" "$top/lib" "$top/lib/wine" "${kernel%/*}" "$kernel"; do
  mv "$path" "$tmp/original"
  ln -s "$tmp/original" "$path"
  reject sil_mw19_stage_wine_context "$top" "$delta"
  test -L "$path"
  rm "$path"
  mv "$tmp/original" "$path"
  cmp "$base" "$kernel"
done
cp "$delta" "$tmp/copy.bsdiff"
ln -s "$tmp/copy.bsdiff" "$tmp/linked.bsdiff"
reject sil_mw19_stage_wine_context "$top" "$tmp/linked.bsdiff"
mv "$stage" "$tmp/bo7-crossarch-engine.tmp.abc123"
reject sil_mw19_stage_wine_context "$tmp/bo7-crossarch-engine.tmp.abc123/Wine Test" "$delta"
mv "$tmp/bo7-crossarch-engine.tmp.abc123" "$stage"
printf x >> "$tmp/copy.bsdiff"
reject sil_mw19_stage_wine_context "$top" "$tmp/copy.bsdiff"
cmp "$base" "$kernel"
printf x >> "$kernel"
bad=$(sil_digest_file "$kernel")
reject sil_mw19_stage_wine_context "$top" "$delta"
test "$(sil_digest_file "$kernel")" = "$bad"
cp "$base" "$kernel"
sil_mw19_context_kernel=invalid reject sil_mw19_stage_wine_context "$top" "$delta"
cmp "$base" "$kernel"
test -z "$(find "$top" -name '.context.*' -print)"
echo 'PASS MW19 rejects linked files, foreign stages and bad input or output hashes'

prefix="$tmp/isolated prefix"
sys="$prefix/drive_c/windows/system32"
sil_mw19_prefix_dirs "$prefix"
mkdir -p "$sys" "$tmp/shared"
sil_mw19_prefix_dirs "$prefix"
mv "$sys" "$tmp/empty"
ln -s "$tmp/shared" "$sys"
reject sil_mw19_prefix_dirs "$prefix"
rm "$sys"
mv "$tmp/empty" "$sys"
echo before > "$tmp/shared/module"
ln -s "$tmp/shared/module" "$sys/module"
reject sil_mw19_sync_module "$base" "$sys/module"
rm "$sys/module"
ln "$tmp/shared/module" "$sys/module"
sil_mw19_sync_module "$base" "$sys/module"
grep -qx before "$tmp/shared/module"
cmp "$base" "$sys/module"
reject sil_mw19_sync_module "$tmp/missing" "$sys/module"
cmp "$base" "$sys/module"
test -z "$(find "$sys" -name '.mw19-module.*' -print)"
echo 'PASS MW19 checks prefix directories and replaces private copies without following links'

# Run just the launcher staging function. A tiny local archive supplies a fake
# loader and the overlay fixture installs the real module extracted above.
(
  source_kit=$kit
  kit="$tmp/fixture kit"
  home="$tmp/private home"
  mw19_ca_engine="$home/cache/mw19-crossarch-engine"
  mw19_gptk4_dir="$home/cache/gptk4"
  mw19_gptk4_fw="$mw19_gptk4_dir/D3DMetal.framework"
  mw19_gptk4_ca_fw="$mw19_gptk4_dir/CrossArchitecture.framework"
  mw19_ca_overlay="$base"
  game="$tmp/ModernWarfare.exe"
  steam_game="$tmp/ModernWarfare-steam.exe"
  archive="$home/cache/bo7-crossarch-downloads/wine-macfixes-11.23-build8-macos-arm64.tar.xz"
  mkdir -p "$kit/tools" "$kit/payload/mw19" "${archive%/*}" "$mw19_gptk4_fw" "$mw19_gptk4_ca_fw" \
    "$mw19_gptk4_dir"/{external,wine/aarch64-unix,wine/aarch64-windows}
  touch "$game" "$steam_game" "$tmp/other.exe" "$mw19_gptk4_dir/external/libd3dshared.dylib" \
    "$mw19_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so" \
    "$mw19_gptk4_dir/wine/aarch64-windows/"{libcrossarchitecture,d3d12}.dll
  cp "$delta" "$kit/payload/mw19/"
  cp "$source_kit/tools/"{mw19-wine-context,iw8-crossarch-abi,engine-swap}.sh "$kit/tools/"
  cat > "$kit/tools/digest.sh" <<'SH'
. "$source_kit/tools/digest.sh"
sil_digest_file() (
  if [ "$1" -ef "$game" ]; then
    echo f2db05ac8b69e6a4042c896a8cabe03b3074e2df72cf610de606b76f6bdd192a
  elif [ "$1" -ef "$steam_game" ]; then
    echo f9d5ea88b4537e2e5eb4ada4f678362e5689698e7a76bd0ea80c74fe15dd9b8b
  else
    . "$source_kit/tools/digest.sh"
    sil_digest_file "$1"
  fi
)
SH
  cat > "$kit/tools/crossarch-overlay.sh" <<'SH'
cp "$1" "$2/lib/wine/aarch64-windows/ntoskrnl.exe"
SH
  mkdir -p "$tmp/wine/bin" "$tmp/wine/lib/wine/"{aarch64-windows,aarch64-unix/wine.app}
  touch "$tmp/wine/bin/"{wine,wineserver}
  chmod +x "$tmp/wine/bin/"{wine,wineserver}
  /usr/bin/tar -cJf "$archive" -C "$tmp" wine
  mw19_ca_wine_sha256=$(sil_digest_file "$archive")
  mw19_has_gptk4_crossarch() { return 0; }
  sil_curl_progress() { return 1; }
  step() { :; }
  die() { echo "$*" >&2; exit 1; }
  sed -n '/^mw19_ensure_crossarch_engine() (/,/^)/p' "$source_kit/mw19.sh" > "$tmp/engine.sh"
  . "$tmp/engine.sh"
  mw19_ensure_crossarch_engine "$game"
  output="$mw19_ca_engine/$module"
  test -x "$output"
  test "$(/usr/bin/shasum -a 256 < "$output" | awk '{print $1}')" = "$sil_mw19_context_kernel"
  touch "$mw19_ca_engine/keep"
  mw19_ensure_crossarch_engine "$game"
  test -f "$mw19_ca_engine/keep"
  # An unchanged signature must not preserve a corrupt module. If rebuilding
  # fails, the last installation must remain in place.
  echo damaged > "$output"
  echo damaged > "$kit/payload/mw19/${delta##*/}"
  reject mw19_ensure_crossarch_engine "$game" 2>"$tmp/rejected"
  grep -q 'Could not verify or apply' "$tmp/rejected"
  test -f "$mw19_ca_engine/keep"
  cp "$delta" "$kit/payload/mw19/"
  mw19_ensure_crossarch_engine "$game"
  test ! -e "$mw19_ca_engine/keep"
  sil_mw19_kernel_matches "$mw19_ca_engine" "$sil_mw19_context_kernel"
  MW19_ARM64EC_CONTEXT=0 mw19_ensure_crossarch_engine "$game"
  cmp "$base" "$output"
  mw19_ensure_crossarch_engine "$tmp/other.exe"
  cmp "$base" "$output"
  mw19_ensure_crossarch_engine "$steam_game"
  test "$(/usr/bin/shasum -a 256 < "$output" | awk '{print $1}')" = "$sil_mw19_context_kernel"
  ln -s "$game" "$tmp/linked.exe"
  mw19_ensure_crossarch_engine "$tmp/linked.exe"
  cmp "$base" "$output"
)
echo 'PASS MW19 launcher, real bspatch output SHA-256, cache reuse, opt-out and build selection'

check_swap() (
  local live="$tmp/live" staged="$tmp/new" marker=${1:-siliconium.version} loader=${2:-lib/wine/x86_64-unix/wine}
  mkdir -p "$live" "$staged/${loader%/*}"
  echo old > "$live/$marker"
  echo new > "$staged/$marker"
  touch "$staged/$loader"
  reject sil_replace_engine "$live" "$staged" "$@"
  chmod +x "$staged/$loader"
  mv() {
    if [ "$1" = "$tmp/new" ]; then return 1; fi
    command mv "$@"
  }
  reject sil_replace_engine "$live" "$staged" "$@"
  grep -qx old "$live/$marker"
  test ! -e "$live.old"
  unset -f mv
  sil_replace_engine "$live" "$staged" "$@"
  grep -qx new "$live/$marker"
  test ! -e "$live.old"
)
check_swap .sil-mw19-ca-sig bin/wine
check_swap
echo 'PASS MW19 ARM64 and default Wine loader rejection, rollback and successful swap'
