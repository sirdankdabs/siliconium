#!/bin/bash
# Wave C classic stack verification:
# - WineMetalGL 4.9.1-sil1 (libwinemetalgl.dylib, winemetalgl.so, winemetalgl.dll, patches, Rosetta dlopen)
# - Rosetta winemac.so polish (CGEventGetIntegerValueField fallback, focus-scoped NSActivityLatencyCritical, allowlist)
# - Release gates across classic payloads (minos <= 15.0, MTLB <= MSL 3.2, strict codesign, zero $HOME leaks)
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
kit="$root/kit"
wmgl="$kit/payload/steam/cod1-wmgl"
winemac="$kit/payload/x86_64-unix/winemac.so"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

pass() { printf '  PASS: %s\n' "$*"; }
fail() { printf '  FAIL: %s\n' "$*" >&2; exit 1; }

echo "=== Part 1: WineMetalGL 4.9.1-sil1 binaries, patches & invariants ==="
[ "$(cat "$wmgl/VERSION")" = "4.9.1-sil1" ] || fail "cod1-wmgl/VERSION is not 4.9.1-sil1"
pass "cod1-wmgl/VERSION is 4.9.1-sil1"

for p in winemetalgl-cod1-v4.9.1.patch winemetalgl-cod1-stick-v4.9.1.patch winemetalgl-cod1-direct-cmdtab-v4.9.1.patch; do
  [ -s "$kit/patches/$p" ] || fail "missing $p"
done
grep -Fq 'NSViewLayerContentScaleDelegate' "$kit/patches/winemetalgl-cod1-direct-cmdtab-v4.9.1.patch" || fail "missing Inv #8 scale delegate in WMGL patch"
grep -Fq 'Do not clear window occlusion on premature DidUnhide while !active' "$kit/patches/winemetalgl-cod1-direct-cmdtab-v4.9.1.patch" || fail "missing Inv #9 premature DidUnhide guard in WMGL patch"
pass "all 3 v4.9.1 patches present with Inv #8/#9 invariants"

for bin in "$wmgl/libwinemetalgl.dylib" "$wmgl/winemetalgl.so"; do
  lipo -verify_arch x86_64 "$bin" || fail "$bin is not x86_64"
  codesign --verify --strict "$bin" || fail "$bin failed strict codesign"
  if grep -qaF "$HOME/" "$bin" || grep -qaF "/Users/" "$bin"; then
    fail "$bin leaks build-machine path"
  fi
done
[ "$(otool -D "$wmgl/libwinemetalgl.dylib" | tail -n 1)" = "@rpath/libwinemetalgl.dylib" ] || fail "bad install_name on libwinemetalgl.dylib"
[ "$(otool -D "$wmgl/winemetalgl.so" | tail -n 1)" = "@rpath/winemetalgl.so" ] || fail "bad install_name on winemetalgl.so"
pass "libwinemetalgl.dylib & winemetalgl.so are x86_64, @rpath, strictly signed, 0 path leaks"

/usr/bin/python3 -I - "$wmgl/winemetalgl.dll" <<'PY' || fail "winemetalgl.dll invalid Wine builtin PE32"
import struct, sys
b = open(sys.argv[1], "rb").read()
assert b[:2] == b"MZ"
e_lfanew = struct.unpack_from("<I", b, 60)[0]
assert e_lfanew >= 96 and b[64:80] == b"Wine builtin DLL"
assert struct.unpack_from("<IH", b, e_lfanew) == (0x4550, 0x014c)
assert b"SIL_COD1_MP_STICK" in b
PY
pass "winemetalgl.dll is i386 PE32 Wine builtin DLL with SIL_COD1_MP_STICK"

echo "=== Part 2: Rosetta x86_64 runtime harness for WineMetalGL 4.9.1 ==="
cat > "$tmp/wmgl_probe.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <objc/runtime.h>
#include <stdio.h>
#include <stdlib.h>

typedef void (*wmgl_version_fn)(int *, int *, int *);
typedef int (*wmgl_guard_fn)(void);

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    void *core = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!core) { fprintf(stderr, "dlopen core failed: %s\n", dlerror()); return 1; }
    wmgl_version_fn ver = (wmgl_version_fn)dlsym(core, "wmgl_version");
    void *set_refresh = dlsym(core, "wmgl_surface_set_refresh");
    if (!ver || !set_refresh) { fprintf(stderr, "missing 4.9.1 symbols in core\n"); return 1; }
    int maj = 0, min = 0, pat = 0;
    ver(&maj, &min, &pat);
    if (maj != 4 || min != 9 || pat != 1) {
        fprintf(stderr, "unexpected core version: %d.%d.%d\n", maj, min, pat);
        return 1;
    }

    void *mod = dlopen(argv[2], RTLD_LAZY | RTLD_LOCAL);
    if (!mod) { fprintf(stderr, "dlopen unix module failed: %s\n", dlerror()); return 1; }
    wmgl_guard_fn guard = (wmgl_guard_fn)dlsym(mod, "wmgl_occlusion_guard_enabled");
    void *skip_fn = dlsym(mod, "wmgl_window_should_skip_present");
    void *wait_fn = dlsym(mod, "wmgl_window_wait_while_skipped");
    void *ref_fn = dlsym(mod, "wmgl_window_refresh_period");
    if (!guard || !skip_fn || !wait_fn || !ref_fn) {
        fprintf(stderr, "missing expected unix module symbols\n");
        return 1;
    }
    int want = (getenv("SIL_WMGL_OCCLUSION_GUARD") && getenv("SIL_WMGL_OCCLUSION_GUARD")[0] == '0') ? 0 : 1;
    if (guard() != want) {
        fprintf(stderr, "wmgl_occlusion_guard_enabled()=%d expected %d\n", guard(), want);
        return 1;
    }
    Class viewCls = objc_getClass("WineMetalGLView");
    Class layerCls = objc_getClass("WineMetalGLLayer");
    if (!viewCls || !layerCls) {
        fprintf(stderr, "missing WineMetalGLView or WineMetalGLLayer ObjC classes\n");
        return 1;
    }
    if (![viewCls instancesRespondToSelector:@selector(layer:shouldInheritContentsScale:fromWindow:)]) {
        fprintf(stderr, "WineMetalGLView missing Inv #8 shouldInheritContentsScale:\n");
        return 1;
    }
    if (![layerCls instancesRespondToSelector:@selector(nextDrawable)]) {
        fprintf(stderr, "WineMetalGLLayer missing nextDrawable\n");
        return 1;
    }
    printf("wmgl_probe OK: version=%d.%d.%d guard=%d Inv#8+Inv#9 verified\n", maj, min, pat, guard());
    return 0;
}
EOF
clang -arch x86_64 -mmacosx-version-min=15.0 -fobjc-arc "$tmp/wmgl_probe.m" \
  -framework AppKit -framework QuartzCore -o "$tmp/wmgl_probe"
arch -x86_64 "$tmp/wmgl_probe" "$wmgl/libwinemetalgl.dylib" "$wmgl/winemetalgl.so"
SIL_WMGL_OCCLUSION_GUARD=0 arch -x86_64 "$tmp/wmgl_probe" "$wmgl/libwinemetalgl.dylib" "$wmgl/winemetalgl.so"
pass "Rosetta x86_64 dlopen probe passed for WineMetalGL 4.9.1 (guard default=1 + kill-switch=0)"

echo "=== Part 3: Rosetta winemac.so polish, allowlist & invariants ==="
lipo -verify_arch x86_64 "$winemac" || fail "winemac.so is not x86_64"
codesign --verify --strict "$winemac" || fail "winemac.so failed strict codesign"
[ "$(otool -D "$winemac" | tail -n 1)" = "@rpath/winemac.so" ] || fail "bad install_name on winemac.so"
if grep -qaF "$HOME/" "$winemac" || grep -qaF "/Users/" "$winemac"; then
  fail "winemac.so leaks build-machine path"
fi
nm -u "$winemac" | grep -qx '_CGEventGetIntegerValueField' || fail "winemac.so missing CGEventGetIntegerValueField"
nm -u "$winemac" | grep -qx '_IOHIDManagerOpen' || fail "winemac.so missing IOHIDManagerOpen"
LC_ALL=C grep -aFq 'SIL_FOCUS_LATENCY_CRITICAL' "$winemac" || fail "winemac.so missing SIL_FOCUS_LATENCY_CRITICAL"
LC_ALL=C grep -aFq 'SIL_BORDERLESS_DIRECT' "$winemac" || fail "winemac.so missing SIL_BORDERLESS_DIRECT"
LC_ALL=C grep -aFq 'shouldInheritContentsScale:fromWindow:' "$winemac" || fail "winemac.so missing Inv #8 scale delegate"
grep -Fq '22b7ca4e6bab572c54bac7172944d2cf4dd196482cea16333a9b78a4282da1d8' "$kit/launch.sh" || fail "launch.sh missing prior winemac.so digest"
grep -Fq 'SIL_FOCUS_LATENCY_CRITICAL' "$kit/launch.sh" || fail "launch.sh missing SIL_FOCUS_LATENCY_CRITICAL propagation"
grep -Fq 'SIL_WMGL_OCCLUSION_GUARD' "$kit/launch.sh" || fail "launch.sh missing SIL_WMGL_OCCLUSION_GUARD propagation"
pass "winemac.so binary, symbols, Inv #8 scale delegate, and launch.sh allowlist/kill-switches verified"

echo "=== Part 4: Release gates (minos <= 15.0, MTLB <= MSL 3.2, strict codesign) ==="
/usr/bin/python3 -I - \
  "$wmgl/libwinemetalgl.dylib" "$wmgl/winemetalgl.so" "$winemac" \
  "$kit/payload/mtld3d/x86_64-unix/mtld3d.so" \
  "$kit/payload/dxmt/x86_64-unix/winemetal.so" \
  "$kit/payload/dxmt/x86_64-windows/d3d11.dll" \
  "$kit/payload/dxmt/i386-windows/d3d11.dll" \
  "$kit/payload/steam/aw-d3d11.dll" <<'PY' || fail "release gate check failed"
import os, struct, subprocess, sys

for p in sys.argv[1:]:
    assert os.path.isfile(p), f"missing {p}"
    b = open(p, "rb").read()
    # Embedded MTLB <= MSL 3.2 check (exact build-app.sh gate)
    i = b.find(b"MTLB")
    while i >= 0:
        j = b.find(b"VERS", i, i + 4096)
        if j > 0:
            _, _, maj, min_ = struct.unpack("<4H", b[j + 6:j + 14])
            assert (maj, min_) <= (3, 2), f"{p}: embedded MSL {maj}.{min_} > 3.2"
        i = b.find(b"MTLB", i + 4)
    # Mach-O checks
    if len(b) >= 4 and struct.unpack_from("<I", b, 0)[0] in (0xfeedfacf, 0xcffaedfe, 0xcafebabe, 0xbebafeca):
        subprocess.run(["codesign", "--verify", "--strict", p], check=True)
        out = subprocess.check_output(["otool", "-arch", "all", "-l", p], text=True)
        cmd = ""
        for line in out.splitlines():
            parts = line.split()
            if len(parts) >= 2 and parts[0] == "cmd":
                cmd = parts[1]
            elif len(parts) >= 2 and ((cmd == "LC_BUILD_VERSION" and parts[0] == "minos") or
                                      (cmd == "LC_VERSION_MIN_MACOSX" and parts[0] == "version")):
                v = tuple(int(x) for x in parts[1].split("."))
                v = (v + (0, 0, 0))[:3]
                assert v <= (15, 0, 0), f"{p}: minos {parts[1]} > 15.0"
print("All classic Mach-O & PE payloads passed minos <= 15.0, MTLB <= MSL 3.2, and strict codesign gates")
PY
pass "all release gates passed"
echo "ALL WAVE C CLASSIC CHECKS PASSED"
