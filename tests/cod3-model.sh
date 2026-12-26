#!/bin/bash
# Run the application model against a disposable home, ISO header and fake
# launcher. Never boot a real game or contact a game service.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
scratch=${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}
tmp=$(cd "$(mktemp -d "${scratch%/}/cod3-model.XXXXXXXX")" && pwd -P)
trap 'rm -r "$tmp"' EXIT
export SIL_HOME="$tmp/model test" SIL_KIT="$tmp/fake kit/Contents/Resources/kit"
unset SIL_PICKER_DOWNLOADS
mkdir -p "$SIL_HOME" "$SIL_KIT"
echo DISCORD_PRESENCE=0 > "$SIL_HOME/settings.conf"
echo 1 > "$SIL_KIT/VERSION"
for script in install-engine launch; do
    echo 'echo "unexpected Wine command" >> "$SIL_HOME/wine"' > "$SIL_KIT/$script.sh"
done
cat > "$SIL_KIT/cod3.sh" <<'SH'
trap 'exit 130' TERM
printf '%s\n' "$$" > "$SIL_HOME/launcher-pid"
if [ "${11}" = native ] && [ "$3" = 2 ]; then
    echo "COD3_PROGRESS|compile|55|60|120|18|18|Building the native game…"
    echo "==> Building the native game…"
fi
printf '%s\n' "$@" > "$SIL_HOME/arguments.tmp"
mv "$SIL_HOME/arguments.tmp" "$SIL_HOME/arguments"
if [ "${11}" = native ] && [ "$3" = 2 ]; then
    # Bash defers trapped TERM until this foreground child exits.
    /bin/bash -c 'echo "$$" > "$SIL_HOME/build-pid"; exec /bin/sleep 20'
    exit 1
fi
exec /bin/sleep 20
SH
cp "$root/kit/cod3-native.py" "$SIL_KIT/cod3-native.py"
cp -R "$root/kit/cod3-patches" "$SIL_KIT/cod3-patches"
expected_digest=$(
    kit="$root/kit"
    . "$kit/cod3-native.sh"
    kit="$SIL_KIT"
    native_patch_digest
)
[[ "$expected_digest" =~ ^[0-9a-f]{64}$ ]]
export SIL_EXPECTED_COD3_PATCH_DIGEST="$expected_digest"
sources="$root/app/Sources/Siliconium"
sed 's/^@main$//' "$sources/Views.swift" > "$tmp/Views.swift"
args=(-j4 -parse-as-library -target arm64-apple-macosx15.0)
plugins=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins
if [ -d "$plugins" ]; then args+=(-plugin-path "$plugins"); fi
for source in "$sources"/*.swift; do
    if [ "$source" != "$sources/Views.swift" ]; then args+=("$source"); fi
done
swiftc "${args[@]}" "$tmp/Views.swift" "$root/tests/cod3-model.swift" -o "$tmp/check"
"$tmp/check"
