#!/bin/bash
# Builds "Siliconium.app" (with the kit inside) into dist/.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")" && pwd)
# The app's own version. kit/VERSION is the version of the files the app
# installs (engine modules, BO3 client): a UI-only release does not change it,
# so the app does not reinstall those files when it is updated.
version=$(cat "$root/app/VERSION" 2>/dev/null || cat "$root/kit/VERSION")
app="$root/dist/Siliconium.app"
build="$root/.build"

echo "==> Compiling the app"
swift_args=(-c release -Xswiftc -file-prefix-map -Xswiftc "$root=." --package-path "$root/app" --scratch-path "$build/swift")
if [ -n "${SDKROOT:-}" ]; then swift_args+=(--sdk "$SDKROOT"); fi
swift build "${swift_args[@]}"
bin=$(swift build "${swift_args[@]}" --show-bin-path)/Siliconium

echo "==> Drawing the icon"
rm -rf "$build/AppIcon.iconset"
swiftc -O -o "$build/make-icon" "$root/app/make-icon.swift"
"$build/make-icon" "$build/AppIcon.iconset"
iconutil -c icns -o "$build/AppIcon.icns" "$build/AppIcon.iconset"

echo "==> Compiling the shortcut launcher"
clang -O2 -fobjc-arc -mmacosx-version-min=15.0 -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -framework AppKit -o "$build/ShortcutLauncher" "$root/app/shortcut-launcher.m"
strip -S "$build/ShortcutLauncher"

echo "==> Compiling BO7 Bridgeplay Metal Frame Generation shim"
clang -O2 -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -Wno-deprecated-declarations -Wno-unused-function -fno-objc-arc \
  -install_name "@rpath/libbo7-framegen-x86_64.dylib" \
  -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics \
  -o "$build/libbo7-framegen-x86_64.dylib" \
  "$root/kit/tools/bo7-framegen/overlay_shim.m"
strip -x "$build/libbo7-framegen-x86_64.dylib"

echo "==> Compiling BO7 Rosetta 2 3D audio listener workaround"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libbo7-rosetta-audio-x86_64.dylib" \
  -o "$build/libbo7-rosetta-audio-x86_64.dylib" \
  "$root/kit/tools/bo7-rosetta-audio.c"
strip -x "$build/libbo7-rosetta-audio-x86_64.dylib"

echo "==> Compiling MW (2019) Rosetta 2 HINT_NOP & Bink2 cutscene interposer"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libmw19-rosetta-nop-x86_64.dylib" \
  -o "$build/libmw19-rosetta-nop-x86_64.dylib" \
  "$root/kit/tools/mw19-rosetta-nop.c"
strip -x "$build/libmw19-rosetta-nop-x86_64.dylib"

echo "==> Assembling $app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Siliconium"
mkdir -p "$app/Contents/Helpers"
cp "${bin%/*}/SiliconiumCrashMonitor" "$app/Contents/Helpers/SiliconiumCrashMonitor"
# Xcode 26's MetalToolchain mounts under $HOME/Library/Developer/DVTDownloads
# and injects an LC_RPATH pointing there; strip any user-home LC_RPATH.
for executable in "$app/Contents/MacOS/Siliconium" "$app/Contents/Helpers/SiliconiumCrashMonitor"; do
  strip -S "$executable"
  while IFS= read -r rp; do
    [ -n "$rp" ] && install_name_tool -delete_rpath "$rp" "$executable" 2>/dev/null || true
  done < <(otool -l "$executable" | awk '/cmd LC_RPATH/{f=1;next} f && /path /{print $2; f=0}' | grep -F "$HOME/" || true)
done
cp "$build/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
cp "$build/ShortcutLauncher" "$app/Contents/Resources/ShortcutLauncher"
chmod 755 "$app/Contents/Resources/ShortcutLauncher"
cp "$root/CHANGELOG.md" "$app/Contents/Resources/CHANGELOG.md"   # "What's new" after an update
ditto "$root/kit" "$app/Contents/Resources/kit"
# Build into scratch space. Packaging must not rewrite the checked-in payloads.
mkdir -p "$app/Contents/Resources/kit/payload/mw19"
cp "$build"/libbo7-{framegen,rosetta-audio}-x86_64.dylib "$app/Contents/Resources/kit/payload/bo7/"
cp "$build/libmw19-rosetta-nop-x86_64.dylib" "$app/Contents/Resources/kit/payload/mw19/"
bo3_hosts="$app/Contents/Resources/kit/payload/bo3/1 - Install/BO3MacFix"
bash "$root/bo3/BO3MacFix/scripts/host-tools.sh" "$bo3_hosts"
# BO2 preparation and cache migration must work without a source checkout.
for resource in launch.sh prepare-shaders.sh tools/bo2-{cache.sh,maps.txt,map-state.awk,wine-load.awk} \
                payload/dxmt/i386-windows/{d3d11,dxgi,winemetal}.dll payload/dxmt/x86_64-unix/winemetal.so; do
  [ -s "$root/kit/$resource" ] && cmp -s "$root/kit/$resource" "$app/Contents/Resources/kit/$resource" ||
    { echo "Missing or mismatched BO2 resource $resource" >&2; exit 1; }
done
LC_ALL=C grep -aFq 'BO2 pipeline profile' "$app/Contents/Resources/kit/payload/dxmt/i386-windows/d3d11.dll" ||
  { echo "Missing BO2 renderer profile" >&2; exit 1; }
# Deployment targets alone cannot catch unguarded weak imports in Wine.
native_kit="$app/Contents/Resources/kit"
/usr/bin/python3 -I "$root/engine/native-wine-compat.py" "$native_kit"
for resource in tools/{native-wine,digest,engine-swap}.sh payload/bo7/party-check payload/bo7/native-wine/x86_64-unix/winecoreaudio.so; do
  [ -s "$native_kit/$resource" ] && cmp -s "$root/kit/$resource" "$native_kit/$resource" ||
    { echo "Missing or mismatched native Wine resource $resource" >&2; exit 1; }
done
[ -x "$native_kit/payload/bo7/party-check" ] || exit 1
# Finder metadata must not end up in the app (or its release zip)
find "$app" -name '.DS_Store' -delete
find "$app" -name '._*' -delete
# Python byte-code caches record the absolute path of the checkout they were
# made in (the build machine's home folder): they must not end up there either
find "$app" -name '__pycache__' -type d -prune -exec rm -rf {} +
find "$app" -name '*.pyc' -delete
cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Siliconium</string>
  <key>CFBundleDisplayName</key><string>Siliconium</string>
  <key>CFBundleIdentifier</key><string>io.github.siliconium</string>
  <key>CFBundleExecutable</key><string>Siliconium</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Asked once for all your games: their voice chat (multiplayer, zombies) uses the microphone. Siliconium will not ask again.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Needed so Siliconium, Steam, Battle.net and your games can read and install game libraries on external drives.</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key><string>io.github.siliconium.url</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>siliconium</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
EOF
# Every Mac binary must load on macOS 15 (DXMT's winemetal.so needs 15; the
# rest is built for 14): a binary linked for a newer macOS (the build
# machine's, by default) cannot be loaded there and Wine cannot start.
echo "==> Checking the minimum macOS of the kit's binaries"
too_new=$(find "$app/Contents/MacOS" "$app/Contents/Resources/kit" -type f | while IFS= read -r f; do
  file "$f" | grep -q Mach-O || continue
  m=$(otool -l "$f" | awk '/minos/{print $2; exit}')
  [ -n "$m" ] && [ "${m%%.*}" -gt 15 ] && echo "  $m ${f#"$app/"}"
done)
[ -z "$too_new" ] || { echo "binaries for a macOS newer than 15:" >&2; echo "$too_new" >&2; exit 1; }
# Metal libraries built into the kit's files (DXMT's command library) must be
# MSL 3.2 or older: macOS 15 refuses newer ones ("language version 4.1 is not
# supported on this OS"), and Xcode 26+ makes 4.1 unless told otherwise.
echo "==> Checking the Metal language version of embedded Metal libraries"
/usr/bin/python3 -I - "$app/Contents/Resources/kit" <<'PY' || exit 1
import os, struct, sys
bad = []
for root, _, files in os.walk(sys.argv[1]):
    for n in files:
        p = os.path.join(root, n)
        try:
            b = open(p, "rb").read()
        except OSError:
            continue
        i = b.find(b"MTLB")
        while i >= 0:
            j = b.find(b"VERS", i, i + 4096)
            if j > 0:
                air_maj, air_min, msl_maj, msl_min = struct.unpack("<4H", b[j + 6:j + 14])
                if (msl_maj, msl_min) > (3, 2):
                    bad.append("  MSL %d.%d %s" % (msl_maj, msl_min, os.path.relpath(p, sys.argv[1])))
            i = b.find(b"MTLB", i + 4)
if bad:
    print("Metal libraries newer than macOS 15 supports:", *sorted(set(bad)), sep="\n", file=sys.stderr)
    sys.exit(1)
PY
# The release is public: no file in the app may carry the build machine's home
# folder (Python caches, logs, debug paths, a scratch folder named after it).
echo "==> Checking the app for build-machine paths"
leaks=$(grep -rlaF -e "$HOME/" -e "$(printf %s "$HOME" | tr / -)-" "$app" 2>/dev/null || true)
if [ -n "$leaks" ]; then
  echo "files that contain this machine's home folder:" >&2
  printf '%s\n' "$leaks" | while IFS= read -r f; do echo "  ${f#"$app/"}" >&2; done
  exit 1
fi
xattr -cr "$app"   # Finder info and other extended attributes stop codesign
# Ad-hoc by default; SIL_SIGN_IDENTITY (e.g. "Developer ID Application: …")
# signs with a real identity. macOS ties the permissions the player grants
# (TCC: the microphone, which every game asks for through Siliconium) to the
# app's designated requirement: an ad-hoc one is the build's own hash, so every
# new build (and an older copy still running Steam) asked again, game after
# game ("Failed to match existing code requirement", 2026-11-24). The ad-hoc
# app names its identifier as its designated requirement instead: the answer
# holds across builds and updates.
codesign -fs "${SIL_SIGN_IDENTITY:--}" --deep "$app" 2>/dev/null
if [ -z "${SIL_SIGN_IDENTITY:-}" ]; then
  codesign -fs - -r='designated => identifier "io.github.siliconium"' "$app" 2>/dev/null
  codesign -dr - "$app" 2>&1 | grep -q 'designated => identifier "io.github.siliconium"' ||
    { echo "the app's designated requirement was not set" >&2; exit 1; }
fi
(cd "$bo3_hosts" && /usr/bin/shasum -a 256 -c SHA256SUMS)
echo "==> Built $app ($(du -sh "$app" | cut -f1))"
