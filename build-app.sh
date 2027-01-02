#!/bin/bash
# Builds "Siliconium.app" (with the kit inside) into dist/.
set -euo pipefail
umask 022
root=$(cd -- "$(dirname -- "$0")" && pwd)
# The app's own version. kit/VERSION is the version of the files the app
# installs (engine modules, BO3 client): a UI-only release does not change it,
# so the app does not reinstall those files when it is updated.
version=$(cat "$root/app/VERSION" 2>/dev/null || cat "$root/kit/VERSION")
app="${SIL_BUILD_APP_OUT:-$root/dist/Siliconium.app}"
build="$root/.build"
sign_id="${SIL_SIGN_IDENTITY:--}"

# Swift's driver (`swift`, `swift build`, `swiftc`) can leave O_NONBLOCK on
# inherited pipe open file descriptions in non-TTY subshells, which triggers
# EAGAIN / `make: write error` in downstream tools.
clear_stdio_nonblock() {
  /usr/bin/python3 -I -c '
import fcntl, os
for fd in (0, 1, 2):
    try:
        fl = fcntl.fcntl(fd, fcntl.F_GETFL)
        if fl & os.O_NONBLOCK:
            fcntl.fcntl(fd, fcntl.F_SETFL, fl & ~os.O_NONBLOCK)
    except OSError:
        pass
'
}

echo "==> Compiling the app"
swift_args=(-c release -Xswiftc -file-prefix-map -Xswiftc "$root=." --package-path "$root/app" --scratch-path "$build/swift")
if [ -n "${SDKROOT:-}" ]; then swift_args+=(--sdk "$SDKROOT"); fi
# On macOS 27+ CommandLineTools, SwiftUI headers reference SwiftUIMacros which ships inside Xcode's MacOSX.platform
if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins" ]; then
  swift_args+=(-Xswiftc -plugin-path -Xswiftc "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/usr/lib/swift/host/plugins")
fi
swift build "${swift_args[@]}"
bin=$(swift build "${swift_args[@]}" --show-bin-path)/Siliconium
clear_stdio_nonblock

echo "==> Compiling the app icon"
# Keep Swift and the other tools on the user's selected toolchain. Only the
# layered icon requires Xcode 26 or later.
icon_dev="${DEVELOPER_DIR:-$(xcode-select -p)}"
if [[ ! -x "$icon_dev/usr/bin/actool" && -z "${DEVELOPER_DIR:-}" ]]; then
  icon_dev=/Applications/Xcode.app/Contents/Developer
fi
icon_name=
if [[ -x "$icon_dev/usr/bin/actool" && -d "$icon_dev/../Applications/Icon Composer.app" ]]; then
  DEVELOPER_DIR="$icon_dev" xcrun actool "$root/app/AppIcon.icon" --compile "$build" \
    --app-icon AppIcon --output-partial-info-plist "$build/icon-info.plist" \
    --platform macosx --target-device mac --minimum-deployment-target 15.0 \
    --warnings --errors --notices --output-format human-readable-text
  icon_name='<key>CFBundleIconName</key><string>AppIcon</string>'
else
  echo "    Using the classic icon (Icon Composer unavailable)"
  swift "$root/app/make-icon.swift" "$root/docs/assets/icon.png" "$build/AppIcon.iconset"
  clear_stdio_nonblock
  iconutil -c icns -o "$build/AppIcon.icns" "$build/AppIcon.iconset"
fi

echo "==> Compiling the shortcut launcher"
clang -O2 -fobjc-arc -mmacosx-version-min=15.0 -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -framework AppKit -o "$build/ShortcutLauncher" "$root/app/shortcut-launcher.m"
strip -S "$build/ShortcutLauncher"
codesign -fs "$sign_id" "$build/ShortcutLauncher"

echo "==> Compiling BO7 Bridgeplay Metal Frame Generation shims (x86_64 + arm64)"
clang -O2 -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -Wno-deprecated-declarations -Wno-unused-function -fno-objc-arc \
  -install_name "@rpath/libbo7-framegen-x86_64.dylib" \
  -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics \
  -o "$build/libbo7-framegen-x86_64.dylib" \
  "$root/kit/tools/bo7-framegen/overlay_shim.m"
strip -x "$build/libbo7-framegen-x86_64.dylib"
codesign -fs "$sign_id" "$build/libbo7-framegen-x86_64.dylib"
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -Wno-deprecated-declarations -Wno-unused-function -fno-objc-arc \
  -install_name "@rpath/libbo7-framegen-arm64.dylib" \
  -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics \
  -o "$build/libbo7-framegen-arm64.dylib" \
  "$root/kit/tools/bo7-framegen/overlay_shim.m"
strip -x "$build/libbo7-framegen-arm64.dylib"
codesign -fs "$sign_id" "$build/libbo7-framegen-arm64.dylib"

echo "==> Compiling BO7 Rosetta 2 3D audio listener workaround"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libbo7-rosetta-audio-x86_64.dylib" \
  -o "$build/libbo7-rosetta-audio-x86_64.dylib" \
  "$root/kit/tools/bo7-rosetta-audio.c"
strip -x "$build/libbo7-rosetta-audio-x86_64.dylib"
codesign -fs "$sign_id" "$build/libbo7-rosetta-audio-x86_64.dylib"

echo "==> Compiling MW (2019) Rosetta 2 HINT_NOP & Bink2 cutscene interposer"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libmw19-rosetta-nop-x86_64.dylib" \
  -o "$build/libmw19-rosetta-nop-x86_64.dylib" \
  "$root/kit/tools/mw19-rosetta-nop.c"
strip -x "$build/libmw19-rosetta-nop-x86_64.dylib"
codesign -fs "$sign_id" "$build/libmw19-rosetta-nop-x86_64.dylib"

echo "==> Compiling the MW (2019) and IW8-Mod ARM64 interposer"
mw19_arm64=libmw19-crossarch-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$mw19_arm64" \
  -o "$build/$mw19_arm64" "$root/kit/tools/mw19-crossarch-nop.c" "$root/kit/tools/mw19-crossarch-tramp.S"
codesign -fs "$sign_id" "$build/$mw19_arm64"

echo "==> Compiling the IW8x WebView2 CALayerHost ARM64 presenter"
iw8x_wv2_present_arm64=libiw8x-wv2-present-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$iw8x_wv2_present_arm64" \
  -framework Foundation -framework QuartzCore -framework IOSurface -framework CoreGraphics \
  -o "$build/$iw8x_wv2_present_arm64" "$root/kit/tools/iw8x-wv2-present-arm64.m"
strip -x "$build/$iw8x_wv2_present_arm64"
codesign -fs "$sign_id" "$build/$iw8x_wv2_present_arm64"

echo "==> Compiling the Black Ops: Cold War ARM64 interposer"
coldwar_arm64=libcoldwar-crossarch-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$coldwar_arm64" \
  -o "$build/$coldwar_arm64" "$root/kit/tools/coldwar-crossarch-nop.c" "$root/kit/tools/coldwar-crossarch-tramp.S"
codesign -fs "$sign_id" "$build/$coldwar_arm64"

echo "==> Compiling the Black Ops 6 ARM64 interposer"
bo6_arm64=libbo6-crossarch-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -DSIL_BO6_EMBEDDED_REFLEX=1 \
  -DSIL_BO6_EMBEDDED_OODLE=1 \
  -I"$root/kit/tools/oodle-arm64" \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$bo6_arm64" \
  -weak_framework Metal -framework Foundation \
  -o "$build/$bo6_arm64" \
  "$root/kit/tools/bo6-crossarch-nop.c" \
  "$root/kit/tools/bo6-crossarch-tramp.S" \
  "$root/kit/tools/dx12-reflex-sleep.c" \
  "$root/kit/tools/dx12-reflex-metal4-arm64.m" \
  "$root/kit/tools/oodle-arm64/kraken_arm64.c" \
  "$root/kit/tools/oodle-arm64/kraken_huff6_arm64.S" \
  "$root/kit/tools/oodle-arm64/oodle_arm64_tramp.S"
codesign -fs "$sign_id" "$build/$bo6_arm64"

echo "==> Compiling the MW4 ARM64 wineserver msync interposer"
mw4_msync=libmw4-msync-vmmap.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$mw4_msync" \
  -o "$build/$mw4_msync" "$root/kit/tools/mw4-msync-vmmap.c"
codesign -fs "$sign_id" "$build/$mw4_msync"

echo "==> Compiling the MW4 ARM64 wineserver network interposer"
mw4_ws_net=libmw4-wineserver-net-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$mw4_ws_net" \
  -o "$build/$mw4_ws_net" "$root/kit/tools/mw4-wineserver-net-arm64.c"
codesign -fs "$sign_id" "$build/$mw4_ws_net"

echo "==> Compiling the MW4 ARM64 native runtime interposer"
mw4_runtime=libmw4-runtime-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$mw4_runtime" \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$build/$mw4_runtime" \
  "$root/kit/tools/mw4-runtime-arm64.c" \
  "$root/kit/tools/mw4-runtime-arm64.S" \
  "$root/kit/tools/mw4-direct-scanout-arm64.m"
codesign -fs "$sign_id" "$build/$mw4_runtime"

echo "==> Compiling DX12 Reflex sleep pacing interposers (arm64 + x86_64)"
dx12_reflex_arm64=libdx12-reflex-sleep-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_reflex_arm64" \
  -weak_framework Metal -framework Foundation \
  -o "$build/$dx12_reflex_arm64" \
  "$root/kit/tools/dx12-reflex-sleep.c" \
  "$root/kit/tools/dx12-reflex-sleep-arm64.S" \
  "$root/kit/tools/dx12-reflex-metal4-arm64.m"
codesign -fs "$sign_id" "$build/$dx12_reflex_arm64"
dx12_reflex_x86_64=libdx12-reflex-sleep-x86_64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_reflex_x86_64" \
  -weak_framework Metal -framework Foundation \
  -o "$build/$dx12_reflex_x86_64" \
  "$root/kit/tools/dx12-reflex-sleep.c" \
  "$root/kit/tools/dx12-reflex-sleep-x86_64.S" \
  "$root/kit/tools/dx12-reflex-metal4-arm64.m"
codesign -fs "$sign_id" "$build/$dx12_reflex_x86_64"

echo "==> Compiling shared DX12 Rosetta NOP/RWX interposer (x86_64)"
dx12_rosetta_nop_x86_64=libdx12-rosetta-nop-x86_64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_rosetta_nop_x86_64" \
  -o "$build/$dx12_rosetta_nop_x86_64" "$root/kit/tools/dx12-rosetta-nop.c"
codesign -fs "$sign_id" "$build/$dx12_rosetta_nop_x86_64"

echo "==> Compiling shared DX12 Direct Scanout ARM64 interposer"
dx12_direct_scanout_arm64=libdx12-direct-scanout-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_direct_scanout_arm64" \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$build/$dx12_direct_scanout_arm64" "$root/kit/tools/dx12-direct-scanout-arm64.m"
codesign -fs "$sign_id" "$build/$dx12_direct_scanout_arm64"

echo "==> Compiling shared DX12 Direct Scanout Rosetta (x86_64) interposer"
dx12_direct_scanout_x86_64=libdx12-direct-scanout-x86_64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_direct_scanout_x86_64" \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$build/${dx12_direct_scanout_x86_64}.x86_64" "$root/kit/tools/dx12-direct-scanout-x86_64.m"
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_direct_scanout_x86_64" \
  -o "$build/${dx12_direct_scanout_x86_64}.arm64" "$root/kit/tools/dx12-direct-scanout-x86_64.m"
lipo -create -output "$build/$dx12_direct_scanout_x86_64" \
  "$build/${dx12_direct_scanout_x86_64}.x86_64" "$build/${dx12_direct_scanout_x86_64}.arm64"
rm -f "$build/${dx12_direct_scanout_x86_64}.x86_64" "$build/${dx12_direct_scanout_x86_64}.arm64"
strip -x "$build/$dx12_direct_scanout_x86_64"
codesign -fs "$sign_id" "$build/$dx12_direct_scanout_x86_64"

echo "==> Compiling shared DX12 Metal Shader Cache ARM64 interposer"
dx12_shader_cache_arm64=libdx12-shader-cache-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_shader_cache_arm64" \
  -Wl,-weak_library,"$root/kit/tools/libCoreFSCache.tbd" \
  -o "$build/$dx12_shader_cache_arm64" "$root/kit/tools/dx12-shader-cache-arm64.c"
codesign -fs "$sign_id" "$build/$dx12_shader_cache_arm64"

echo "==> Compiling shared DX12 Metal 4 Optimizer ARM64 interposer"
dx12_metal4_opt_arm64=libdx12-metal4-opt-arm64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$dx12_metal4_opt_arm64" \
  -o "$build/$dx12_metal4_opt_arm64" \
  "$root/kit/tools/dx12-metal4-opt-arm64.c" "$root/kit/tools/dx12-metal4-opt-arm64.S"
codesign -fs "$sign_id" "$build/$dx12_metal4_opt_arm64"

echo "==> Compiling classic Rosetta thread QoS & exceptionserver interposer"
classic_qos_x86_64=libsil-classic-qos-x86_64.dylib
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$classic_qos_x86_64" \
  -o "$build/${classic_qos_x86_64}.x86_64" "$root/kit/tools/classic-qos-x86_64.c"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/$classic_qos_x86_64" \
  -o "$build/${classic_qos_x86_64}.arm64" "$root/kit/tools/classic-qos-x86_64.c"
lipo -create -output "$build/$classic_qos_x86_64" \
  "$build/${classic_qos_x86_64}.x86_64" "$build/${classic_qos_x86_64}.arm64"
rm -f "$build/${classic_qos_x86_64}.x86_64" "$build/${classic_qos_x86_64}.arm64"
strip -x "$build/$classic_qos_x86_64"
codesign -fs "$sign_id" "$build/$classic_qos_x86_64"

# Check before copying the kit. Wine's compressed overlay must pass the same
# deployment, shader and privacy gates as the unpacked files in the app.
echo "==> Checking for Apple GPTK components and inspecting the Wine overlay"
overlay=payload/bo7/crossarch-overlay.tar.xz
overlay_check=$(mktemp -d "$build/overlay-check.XXXXXX")
trap 'rm -rf "$overlay_check"' EXIT
/usr/bin/python3 -I - "$root/kit" "$overlay_check" <<'PYKIT'
import os, shutil, sys, tarfile
from pathlib import Path

kit, scratch = map(Path, sys.argv[1:])
home = os.environ["HOME"]
forbidden = {"d3dmetal.framework", "crossarchitecture.framework", "libd3dshared.dylib",
             "d3dmetal", "crossarchitecture", "libcrossarchitecture.so", "libcrossarchitecture.dll",
             "nvngx-on-metalfx.dll", "nvngx-on-metalfx.so"}
forbidden_clients = {"version.dll", "t10-mod.exe", "kronoslauncher.exe", "iw8-mod.exe", "iw8x.msi", "iw8x.exe"}
allowed_wine_builtin = (
    "payload/bo7/crossarch-overlay.tar.xz",
    "lib/wine/aarch64-windows/version.dll",
    "a7ffdce29622ca321a84ca8f6934926a266c54e82f97f93a1885a5bbaf6043d6",
)

def check_name(path, *, archive_rel=None, data_sha256=None):
    if any(part.casefold() in forbidden for part in path.parts):
        sys.exit(f"Apple GPTK component cannot be packaged: {path}")
    if path.name.casefold() in forbidden_clients:
        if (
            archive_rel is not None
            and archive_rel.as_posix() == allowed_wine_builtin[0]
            and path.as_posix() == allowed_wine_builtin[1]
            and data_sha256 == allowed_wine_builtin[2]
        ):
            return
        label = f"{archive_rel}/{path}" if archive_rel is not None else str(path)
        sys.exit(f"Forbidden third-party binary cannot be packaged: {label}")

for path in kit.rglob("*"):
    rel = path.relative_to(kit)
    check_name(rel)
    if path.is_symlink():
        check_name(Path(os.readlink(path)))
    if not path.name.lower().endswith(".tar.xz"):
        continue
    with tarfile.open(path, "r|xz") as archive:
        for entry in archive:
            name = Path(entry.name)
            if name.name.casefold() not in forbidden_clients:
                check_name(name)
            metadata = (entry.name, entry.linkname, *entry.pax_headers.values())
            if any(home + "/" in v or home.replace("/", "-") + "-" in v for v in metadata):
                sys.exit(f"Build-machine path in archive metadata: {rel}")
            if entry.uid != 0 or entry.gid != 0 or entry.uname or entry.gname:
                sys.exit(
                    f"Build-machine owner metadata in archive {rel}/{name}: "
                    f"uid={entry.uid} gid={entry.gid} uname={entry.uname!r} gname={entry.gname!r}"
                )
            if name.is_absolute() or ".." in name.parts or not (entry.isfile() or entry.isdir()):
                sys.exit(f"Invalid archive member: {rel}/{name}")
            if entry.isdir():
                continue
            # Extract regular files only, never links or archive permissions.
            dest = scratch / rel / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            import hashlib
            h = hashlib.sha256()
            with archive.extractfile(entry) as src, dest.open("xb") as out:
                while True:
                    chunk = src.read(65536)
                    if not chunk:
                        break
                    h.update(chunk)
                    out.write(chunk)
            check_name(name, archive_rel=rel, data_sha256=h.hexdigest())
PYKIT

echo "==> Assembling $app"
if [ -L "$app" ]; then
  echo "Refusing symlink build output path: $app" >&2
  exit 1
fi
case "$app" in
  *.app) ;;
  *)
    echo "Refusing build output path that is not a .app bundle: $app" >&2
    exit 1
    ;;
esac
if [ -e "$app" ]; then
  if [ ! -d "$app" ] || { [ ! -e "$app/Contents/MacOS/Siliconium" ] && ! /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null | grep -qx 'io\.github\.siliconium'; }; then
    echo "Refusing to replace existing non-Siliconium path: $app" >&2
    exit 1
  fi
fi
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Siliconium"
mkdir -p "$app/Contents/Helpers"
cp "${bin%/*}/SiliconiumCrashMonitor" "$app/Contents/Helpers/SiliconiumCrashMonitor"
swiftc -O -target arm64-apple-macosx15.0 -file-prefix-map "$root=." \
  "$root/app/MW4DialogueKeys/Detector.swift" "$root/app/MW4DialogueKeys/Prompts.swift" \
  -o "$app/Contents/Helpers/MW4DialogueKeys"
swiftc -O -target arm64-apple-macosx15.0 -file-prefix-map "$root=." \
  "$root/app/MW4Textures/main.swift" \
  "$root/app/MW4Textures/Inspect.swift" \
  "$root/app/MW4Textures/CacheDB.swift" \
  "$root/app/MW4Textures/ProxyServer.swift" \
  -lsqlite3 \
  -o "$app/Contents/Helpers/MW4Textures"
swiftc -O -target arm64-apple-macosx15.0 -file-prefix-map "$root=." \
  "$root/app/Sources/Siliconium/COD3Files.swift" "$root/app/COD3Disc/main.swift" \
  -o "$app/Contents/Helpers/COD3Disc"
clear_stdio_nonblock
echo "==> Compiling SiliconiumCOD3 native ARM64 engine"
cod3_jobs=$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || echo 4)
make -C "$root/engine/cod3-native" -j"$cod3_jobs" \
  BUILD_DIR="$build/cod3-native" \
  MINOS_FLAGS="-mmacosx-version-min=15.0" \
  FILE_PREFIX_FLAGS="-ffile-prefix-map=$root=." \
  SiliconiumCOD3
cp "$build/cod3-native/bin/SiliconiumCOD3" "$app/Contents/Helpers/SiliconiumCOD3"
chmod 755 "$app/Contents/Helpers/SiliconiumCOD3"
# Xcode 26's MetalToolchain mounts under $HOME/Library/Developer/DVTDownloads
# and injects an LC_RPATH pointing there; strip any user-home LC_RPATH.
for executable in "$app/Contents/MacOS/Siliconium" "$app/Contents/Helpers/"*; do
  strip -S "$executable"
  while IFS= read -r rp; do
    [ -n "$rp" ] && install_name_tool -delete_rpath "$rp" "$executable" 2>/dev/null || true
  done < <(otool -l "$executable" | awk '/cmd LC_RPATH/{f=1;next} f && /path /{print $2; f=0}' | grep -F "$HOME/" || true)
done
cp "$build/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
if [[ -n "$icon_name" ]]; then
  cp "$build/Assets.car" "$app/Contents/Resources/Assets.car"
fi
cp "$build/ShortcutLauncher" "$app/Contents/Resources/ShortcutLauncher"
chmod 755 "$app/Contents/Resources/ShortcutLauncher"
cp "$root/CHANGELOG.md" "$app/Contents/Resources/CHANGELOG.md"   # "What's new" after an update
ditto "$root/kit" "$app/Contents/Resources/kit"
# Build into scratch space. Packaging must not rewrite the checked-in payloads.
mkdir -p "$app/Contents/Resources/kit/payload/mw19" "$app/Contents/Resources/kit/payload/iw8x" "$app/Contents/Resources/kit/payload/mw4" "$app/Contents/Resources/kit/payload/coldwar" "$app/Contents/Resources/kit/payload/bo6" "$app/Contents/Resources/kit/payload/dx12" "$app/Contents/Resources/kit/payload/lib64"
cp "$build"/libbo7-framegen-{x86_64,arm64}.dylib "$build"/libbo7-rosetta-audio-x86_64.dylib "$app/Contents/Resources/kit/payload/bo7/"
cp "$build/libmw19-rosetta-nop-x86_64.dylib" "$build/$mw19_arm64" "$app/Contents/Resources/kit/payload/mw19/"
cp "$build/$iw8x_wv2_present_arm64" "$app/Contents/Resources/kit/payload/iw8x/"
cp "$build/$coldwar_arm64" "$app/Contents/Resources/kit/payload/coldwar/"
cp "$build/$bo6_arm64" "$app/Contents/Resources/kit/payload/bo6/"
cp "$build/$mw4_msync" "$build/$mw4_ws_net" "$build/$mw4_runtime" "$app/Contents/Resources/kit/payload/mw4/"
cp "$build/$dx12_reflex_arm64" "$build/$dx12_reflex_x86_64" "$build/$dx12_rosetta_nop_x86_64" "$build/$dx12_direct_scanout_arm64" "$build/$dx12_direct_scanout_x86_64" "$build/$dx12_shader_cache_arm64" "$build/$dx12_metal4_opt_arm64" "$app/Contents/Resources/kit/payload/dx12/"
cp "$build/$classic_qos_x86_64" "$app/Contents/Resources/kit/payload/lib64/"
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
for resource in "$overlay" bo7-kronos.sh mw4.sh mw19.sh coldwar.sh bo6.sh iw-dx12.sh iw8x.sh uninstall.sh \
                tools/{native-wine,digest,engine-swap,iw8-profile,iw8mod,iw8-crossarch-abi,mw19-import-players,mw19-wine-context,coldwar-crossarch,coldwar-crossarch-abi,coldwar-profile,coldwar-start,coldwar-steam,bo6-crossarch,bo6-crossarch-abi,bo6-profile,crossarch-overlay,crossarch-prefix,crossarch-controllers,crossarch-engine,dx12-common,dx12-display,sync-dxmt,steam-games,steam-mods,gamecontrollerdb}.sh \
                tools/gamecontrollerdb.txt tools/coldwar-arm64.reg tools/bo6-arm64.reg tools/iw8-defaults.py payload/iw8mod/Bots.gsc payload/iw8mod/lua_addon/ui/LUIRoot.lua \
                payload/steam/iw-pad32-auto.dll payload/steam/iw-pad64-auto.dll \
                payload/steam/iw-pad-auto.exe payload/steam/pad-mapper.exe \
                payload/mtld3d/x86_64-unix/mtld3d.so payload/iw6/iw6-focus \
                payload/mw19/mw19-settings-guard.exe payload/mw19/wine-arm64ec-guest-context.bsdiff \
                payload/bo6/tar.exe \
                payload/bo7/party-check payload/bo7/native-wine/x86_64-unix/winecoreaudio.so; do
  [ -s "$native_kit/$resource" ] && cmp -s "$root/kit/$resource" "$native_kit/$resource" ||
    { echo "Missing or mismatched native Wine resource $resource" >&2; exit 1; }
done
for forbidden in payload/iw8mod/version.dll payload/iw8mod/iw8-mod.exe payload/iw8x/IW8x.msi payload/iw8x/IW8x.exe payload/bo6/t10-mod.exe payload/bo7/KronosLauncher.exe; do
  [ ! -e "$native_kit/$forbidden" ] && [ ! -L "$native_kit/$forbidden" ] ||
    { echo "Forbidden third-party binary bundled in app: $forbidden" >&2; exit 1; }
done
bad_bundled_clients=$(find "$app" \( -iname 'version.dll' -o -iname 'iw8-mod.exe' -o -iname 'iw8x.msi' -o -iname 'iw8x.exe' -o -iname 't10-mod.exe' -o -iname 'KronosLauncher.exe' \) -print 2>/dev/null || true)
[ -z "$bad_bundled_clients" ] ||
  { echo "Forbidden third-party binary found in assembled bundle:" >&2; printf '%s\n' "$bad_bundled_clients" >&2; exit 1; }
[ -x "$native_kit/iw8x.sh" ] || exit 1
[ -x "$native_kit/payload/bo7/party-check" ] || exit 1
[ -x "$native_kit/payload/iw6/iw6-focus" ] || exit 1
[ -x "$app/Contents/Helpers/MW4DialogueKeys" ] || exit 1
[ -x "$app/Contents/Helpers/MW4Textures" ] || { echo "Missing MW4Textures helper" >&2; exit 1; }
lipo -verify_arch arm64 "$app/Contents/Helpers/MW4Textures"
mw4_tex_bad_deps=$(otool -L "$app/Contents/Helpers/MW4Textures" | tail -n +2 | awk '{print $1}' |
  grep -Ev '^(/System/Library/|/usr/lib/)' || true)
[ -z "$mw4_tex_bad_deps" ] || { echo "MW4Textures links non-system libraries:" >&2; echo "$mw4_tex_bad_deps" >&2; exit 1; }
mw4_tex_minos=$(vtool -show-build "$app/Contents/Helpers/MW4Textures" | awk '/minos / { print $2; exit }')
[ -n "$mw4_tex_minos" ] && LC_ALL=C awk -v m="$mw4_tex_minos" 'BEGIN { split(m, v, /[.-]/); exit !(v[1] < 15 || (v[1] == 15 && v[2] + 0 == 0 && v[3] + 0 == 0)) }' ||
  { echo "MW4Textures minos exceeds 15.0: ${mw4_tex_minos:-unknown}" >&2; exit 1; }
[ -x "$app/Contents/Helpers/COD3Disc" ] || exit 1
[ -x "$app/Contents/Helpers/SiliconiumCOD3" ] || { echo "Missing SiliconiumCOD3 helper" >&2; exit 1; }
lipo -verify_arch arm64 "$app/Contents/Helpers/SiliconiumCOD3"
cod3_bad_deps=$(otool -L "$app/Contents/Helpers/SiliconiumCOD3" | tail -n +2 | awk '{print $1}' |
  grep -Ev '^(/System/Library/|/usr/lib/)' || true)
[ -z "$cod3_bad_deps" ] || { echo "SiliconiumCOD3 links non-system libraries:" >&2; echo "$cod3_bad_deps" >&2; exit 1; }
cod3_minos=$(vtool -show-build "$app/Contents/Helpers/SiliconiumCOD3" | awk '/minos / { print $2; exit }')
[ -n "$cod3_minos" ] && LC_ALL=C awk -v m="$cod3_minos" 'BEGIN { split(m, v, /[.-]/); exit !(v[1] < 15 || (v[1] == 15 && v[2] + 0 == 0 && v[3] + 0 == 0)) }' ||
  { echo "SiliconiumCOD3 minos exceeds 15.0: ${cod3_minos:-unknown}" >&2; exit 1; }
cmp "$build/libbo7-framegen-x86_64.dylib" "$native_kit/payload/bo7/libbo7-framegen-x86_64.dylib"
lipo -verify_arch x86_64 "$native_kit/payload/bo7/libbo7-framegen-x86_64.dylib"
codesign --verify --strict "$native_kit/payload/bo7/libbo7-framegen-x86_64.dylib"
cmp "$build/libbo7-framegen-arm64.dylib" "$native_kit/payload/bo7/libbo7-framegen-arm64.dylib"
lipo -verify_arch arm64 "$native_kit/payload/bo7/libbo7-framegen-arm64.dylib"
codesign --verify --strict "$native_kit/payload/bo7/libbo7-framegen-arm64.dylib"
cmp "$build/libbo7-rosetta-audio-x86_64.dylib" "$native_kit/payload/bo7/libbo7-rosetta-audio-x86_64.dylib"
lipo -verify_arch x86_64 "$native_kit/payload/bo7/libbo7-rosetta-audio-x86_64.dylib"
codesign --verify --strict "$native_kit/payload/bo7/libbo7-rosetta-audio-x86_64.dylib"
cmp "$build/libmw19-rosetta-nop-x86_64.dylib" "$native_kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"
lipo -verify_arch x86_64 "$native_kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"
codesign --verify --strict "$native_kit/payload/mw19/libmw19-rosetta-nop-x86_64.dylib"
cmp "$build/$mw19_arm64" "$native_kit/payload/mw19/$mw19_arm64"
lipo -verify_arch arm64 "$native_kit/payload/mw19/$mw19_arm64"
codesign --verify --strict "$native_kit/payload/mw19/$mw19_arm64"
cmp "$build/$iw8x_wv2_present_arm64" "$native_kit/payload/iw8x/$iw8x_wv2_present_arm64"
lipo -verify_arch arm64 "$native_kit/payload/iw8x/$iw8x_wv2_present_arm64"
codesign --verify --strict "$native_kit/payload/iw8x/$iw8x_wv2_present_arm64"
iw8x_wv2_bad_deps=$(otool -L "$native_kit/payload/iw8x/$iw8x_wv2_present_arm64" | tail -n +3 | awk '{print $1}' |
  grep -Ev '^(/System/Library/|/usr/lib/)' || true)
[ -z "$iw8x_wv2_bad_deps" ] || { echo "libiw8x-wv2-present-arm64.dylib links non-system libraries:" >&2; echo "$iw8x_wv2_bad_deps" >&2; exit 1; }
cmp "$build/$coldwar_arm64" "$native_kit/payload/coldwar/$coldwar_arm64"
lipo -verify_arch arm64 "$native_kit/payload/coldwar/$coldwar_arm64"
codesign --verify --strict "$native_kit/payload/coldwar/$coldwar_arm64"
cmp "$build/$bo6_arm64" "$native_kit/payload/bo6/$bo6_arm64"
lipo -verify_arch arm64 "$native_kit/payload/bo6/$bo6_arm64"
codesign --verify --strict "$native_kit/payload/bo6/$bo6_arm64"
cmp "$build/$mw4_msync" "$native_kit/payload/mw4/$mw4_msync"
lipo -verify_arch arm64 "$native_kit/payload/mw4/$mw4_msync"
codesign --verify --strict "$native_kit/payload/mw4/$mw4_msync"
cmp "$build/$mw4_ws_net" "$native_kit/payload/mw4/$mw4_ws_net"
lipo -verify_arch arm64 "$native_kit/payload/mw4/$mw4_ws_net"
codesign --verify --strict "$native_kit/payload/mw4/$mw4_ws_net"
cmp "$build/$mw4_runtime" "$native_kit/payload/mw4/$mw4_runtime"
lipo -verify_arch arm64 "$native_kit/payload/mw4/$mw4_runtime"
codesign --verify --strict "$native_kit/payload/mw4/$mw4_runtime"
cmp "$build/$dx12_reflex_arm64" "$native_kit/payload/dx12/$dx12_reflex_arm64"
lipo -verify_arch arm64 "$native_kit/payload/dx12/$dx12_reflex_arm64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_reflex_arm64"
cmp "$build/$dx12_reflex_x86_64" "$native_kit/payload/dx12/$dx12_reflex_x86_64"
lipo -verify_arch x86_64 "$native_kit/payload/dx12/$dx12_reflex_x86_64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_reflex_x86_64"
cmp "$build/$dx12_rosetta_nop_x86_64" "$native_kit/payload/dx12/$dx12_rosetta_nop_x86_64"
lipo -verify_arch x86_64 "$native_kit/payload/dx12/$dx12_rosetta_nop_x86_64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_rosetta_nop_x86_64"
cmp "$build/$dx12_direct_scanout_arm64" "$native_kit/payload/dx12/$dx12_direct_scanout_arm64"
lipo -verify_arch arm64 "$native_kit/payload/dx12/$dx12_direct_scanout_arm64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_direct_scanout_arm64"
cmp "$build/$dx12_direct_scanout_x86_64" "$native_kit/payload/dx12/$dx12_direct_scanout_x86_64"
lipo -verify_arch x86_64 "$native_kit/payload/dx12/$dx12_direct_scanout_x86_64"
lipo -verify_arch arm64 "$native_kit/payload/dx12/$dx12_direct_scanout_x86_64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_direct_scanout_x86_64"
cmp "$build/$dx12_shader_cache_arm64" "$native_kit/payload/dx12/$dx12_shader_cache_arm64"
lipo -verify_arch arm64 "$native_kit/payload/dx12/$dx12_shader_cache_arm64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_shader_cache_arm64"
cmp "$build/$dx12_metal4_opt_arm64" "$native_kit/payload/dx12/$dx12_metal4_opt_arm64"
lipo -verify_arch arm64 "$native_kit/payload/dx12/$dx12_metal4_opt_arm64"
codesign --verify --strict "$native_kit/payload/dx12/$dx12_metal4_opt_arm64"
cmp "$build/$classic_qos_x86_64" "$native_kit/payload/lib64/$classic_qos_x86_64"
lipo -verify_arch x86_64 "$native_kit/payload/lib64/$classic_qos_x86_64"
lipo -verify_arch arm64 "$native_kit/payload/lib64/$classic_qos_x86_64"
codesign --verify --strict "$native_kit/payload/lib64/$classic_qos_x86_64"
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
  $icon_name
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.games</string>
  <key>LSSupportsGameMode</key><true/>
  <key>GCSupportsGameMode</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Your games use the microphone for voice chat in multiplayer and Zombies. You can play without voice chat.</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Needed so Siliconium, Steam, Battle.net and your games can read and install game libraries on external drives.</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key><true/>
  </dict>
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
# Check every slice, including the helper and the shortcut launcher. A deployment
# target of 15.1 is already too new for a player running 15.0.
echo "==> Checking the minimum macOS of the kit's binaries"
too_new=$(find "$app/Contents" "$overlay_check" -type f -print0 | while IFS= read -r -d '' f; do
  file -b "$f" | grep -F Mach-O >/dev/null || continue
  otool -arch all -l "$f" | awk -v file="${f#"$app/"}" '
    $1 == "cmd" { cmd = $2 }
    (cmd == "LC_BUILD_VERSION" && $1 == "minos") || (cmd == "LC_VERSION_MIN_MACOSX" && $1 == "version") {
      split($2, v, /[.]/)
      if (v[1] > 15 || (v[1] == 15 && (v[2] > 0 || v[3] > 0))) print "  " $2 " " file
    }'
done)
[ -z "$too_new" ] || { echo "binaries for a macOS newer than 15.0:" >&2; echo "$too_new" >&2; exit 1; }
# Metal libraries built into the kit's files (DXMT's command library) must be
# MSL 3.2 or older: macOS 15 refuses newer ones ("language version 4.1 is not
# supported on this OS"), and Xcode 26+ makes 4.1 unless told otherwise.
echo "==> Checking the Metal language version of embedded Metal libraries"
/usr/bin/python3 -I - "$app/Contents/Resources/kit" "$overlay_check" <<'PY' || exit 1
import itertools, os, struct, sys
bad = []
for root, _, files in itertools.chain.from_iterable(map(os.walk, sys.argv[1:])):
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
leaks=$(grep -rlaF -e "$HOME/" -e "$(printf %s "$HOME" | tr / -)-" "$app" "$overlay_check" || [ "$?" = 1 ])
if [ -n "$leaks" ]; then
  echo "files that contain this machine's home folder:" >&2
  printf '%s\n' "$leaks" | while IFS= read -r f; do echo "  ${f#"$app/"}" >&2; done
  exit 1
fi
chmod -R u+w,a+rX "$app"
xattr -cr "$app"   # Finder info and other extended attributes stop codesign
# Sign every Mach-O binary, dylib, and .so under Contents/Resources/ (including
# ShortcutLauncher and prebuilt kit payloads), because `codesign --deep` only
# signs nested code directories (Contents/MacOS and Contents/Helpers). Preserve
# BO3MacFix's already-signed universal binaries in ad-hoc mode so SHA256SUMS
# stays intact; under a real SIL_SIGN_IDENTITY re-sign them and refresh SHA256SUMS.
echo "==> Signing bundled resources and app"
while IFS= read -r -d '' f; do
  file -b "$f" | grep -F Mach-O >/dev/null || continue
  if [ -z "${SIL_SIGN_IDENTITY:-}" ]; then
    case "$f" in
      "$app/Contents/Resources/kit/payload/bo3/1 - Install/"*)
        codesign --verify --all-architectures --strict "$f" 2>/dev/null && continue
        ;;
    esac
  fi
  codesign -fs "$sign_id" "$f"
  codesign --verify --strict "$f"
done < <(find "$app/Contents/Resources" -type f -print0)
if [ -n "${SIL_SIGN_IDENTITY:-}" ]; then
  (cd "$bo3_hosts" && /usr/bin/shasum -a 256 BO3MacFix.dylib AppBundleExe ../BO3MacClient.dylib Install_BO3MacFix > SHA256SUMS)
fi
# Ad-hoc by default; SIL_SIGN_IDENTITY (e.g. "Developer ID Application: …")
# signs with a real identity. macOS ties the permissions the player grants
# (TCC: the microphone, which every game asks for through Siliconium) to the
# app's designated requirement: an ad-hoc one is the build's own hash, so every
# new build (and an older copy still running Steam) asked again, game after
# game ("Failed to match existing code requirement", 2026-11-24). The ad-hoc
# app names its identifier as its designated requirement instead: the answer
# holds across builds and updates.
codesign -fs "$sign_id" --deep "$app"
if [ -z "${SIL_SIGN_IDENTITY:-}" ]; then
  codesign -fs - -r='designated => identifier "io.github.siliconium"' "$app"
  codesign -dr - "$app" 2>&1 | grep -q 'designated => identifier "io.github.siliconium"' ||
    { echo "the app's designated requirement was not set" >&2; exit 1; }
fi
codesign --verify --deep --strict "$app"
(cd "$bo3_hosts" && /usr/bin/shasum -a 256 -c SHA256SUMS)
echo "==> Built $app ($(du -sh "$app" | cut -f1))"
