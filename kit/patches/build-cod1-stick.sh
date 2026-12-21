#!/bin/bash
# Rebuild only the i386 WineMetalGL PE module and companion controller mapper.
# Set WMGL_SOURCE to an existing WineMetalGL git checkout for offline builds.
set -euo pipefail
kit=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
rev=3fe8452e249204bbe490cfedf0008a47b5983192
repo_url=https://github.com/metalsharp/WineMetalGL.git
if [ -z "${WMGL_SOURCE:-}" ]; then
    WMGL_SOURCE="$work/upstream"
    git init --quiet "$WMGL_SOURCE"
    git -C "$WMGL_SOURCE" remote add origin "$repo_url"
    if ! git -C "$WMGL_SOURCE" fetch --quiet --depth 1 origin "$rev" 2>/dev/null; then
        git -C "$WMGL_SOURCE" fetch --quiet origin
    fi
fi
mkdir "$work/src" "$work/pe"
git -C "$WMGL_SOURCE" archive "$rev" | tar -xf - -C "$work/src"
cd "$work/src"
git apply "$kit/patches/winemetalgl-cod1-v4.9.1.patch"
git apply "$kit/patches/winemetalgl-cod1-stick-v4.9.1.patch"
python3 tools/gen/wine_gen.py --registry third_party/khronos/gl.xml \
    --extensions tools/gen/extensions.txt --out "$work/pe"
cc=i686-w64-mingw32-gcc
for f in src/wine/pe/*.c "$work/pe/wine_gl_pe.gen.c"; do
    "$cc" -O2 -Wall -Werror -c -Isrc/wine/include -Isrc/wine/pe -I"$work/pe" \
        -I"$kit/tools" "$f" -o "$work/pe/$(basename "$f" .c).o"
done
dll="$work/pe/winemetalgl.dll"
"$cc" -shared -static -s -o "$dll" "$work"/pe/*.o "$work/pe/winemetalgl.def" \
    -lgdi32 -luser32 -lkernel32 -lntdll \
    -Wl,--kill-at,--enable-stdcall-fixup,--no-insert-timestamp,--image-base,0x66780000
# As in upstream scripts/build-wine-module.sh, Wine needs the builtin marker
# to associate this DLL with the existing Unix side of the same version.
python3 - "$dll" <<'PY'
import struct, sys
with open(sys.argv[1], "r+b") as f:
    header = f.read(64)
    assert header[:2] == b"MZ" and struct.unpack_from("<I", header, 60)[0] >= 96
    f.write(b"Wine builtin DLL".ljust(32, b"\0"))
PY
"$cc" -std=c11 -O2 -Wall -static -s -mwindows -Wl,--no-insert-timestamp \
    -o "$work/pad-mapper.exe" "$kit/tools/pad-mapper.c" -luser32 -lwinmm
install -m 755 "$dll" "$kit/payload/steam/cod1-wmgl/winemetalgl.dll"
install -m 755 "$work/pad-mapper.exe" "$kit/payload/steam/pad-mapper.exe"
