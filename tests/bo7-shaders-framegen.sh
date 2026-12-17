#!/bin/bash
# Verify BO7 Metal 4 Bridgeplay FGProxyDrawable crash fix, BO7 shader/cache defaults
# across M1..M5+, and CrossArch/Rosetta frame generation separation.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Syntax check
bash -n "$kit/bo7-kronos.sh" "$kit/uninstall.sh"

# 2. Build arm64 + x86_64 Bridgeplay dylibs and run a real Metal/ObjC probe against FGProxyDrawable.
fg_arm64="$tmp/libbo7-framegen-arm64.dylib"
fg_x86="$tmp/libbo7-framegen-x86_64.dylib"
clang -O2 -Wall -Wextra -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -Wno-deprecated-declarations -Wno-unused-function -fno-objc-arc \
  -install_name "@rpath/libbo7-framegen-arm64.dylib" \
  -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics \
  -o "$fg_arm64" "$root/kit/tools/bo7-framegen/overlay_shim.m"
clang -O2 -Wall -Wextra -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -Wno-deprecated-declarations -Wno-unused-function -fno-objc-arc \
  -install_name "@rpath/libbo7-framegen-x86_64.dylib" \
  -framework Foundation -framework Metal -framework QuartzCore -framework CoreGraphics \
  -o "$fg_x86" "$root/kit/tools/bo7-framegen/overlay_shim.m"
codesign -fs - "$fg_arm64" "$fg_x86" 2>/dev/null

cat > "$tmp/probe_fg.m" <<'M'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdio.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) return 2;
        if (!dlopen(argv[1], RTLD_NOW)) {
            fprintf(stderr, "dlopen failed: %s\n", dlerror());
            return 3;
        }
        Class cls = objc_getClass("FGProxyDrawable");
        if (!cls) {
            fprintf(stderr, "FGProxyDrawable class missing\n");
            return 4;
        }
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        id<MTLTexture> tex = nil;
        CAMetalLayer *layer = [CAMetalLayer layer];
        if (dev) {
            MTLTextureDescriptor *td = [MTLTextureDescriptor
                texture2DDescriptorWithPixelFormat:MTLPixelFormatRGB10A2Unorm
                                             width:64 height:64 mipmapped:NO];
            td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            tex = [dev newTextureWithDescriptor:td];
            layer.device = dev;
        }
        id proxy = ((id (*)(id, SEL, id, id, NSUInteger))objc_msgSend)(
            [cls alloc], sel_registerName("initWithTexture:layer:drawableID:"),
            tex, layer, (NSUInteger)42);
        if (!proxy) return 6;

        id queue = nil;
        if (dev && [dev respondsToSelector:sel_registerName("newMTL4CommandQueue")]) {
            queue = ((id (*)(id, SEL))objc_msgSend)(dev, sel_registerName("newMTL4CommandQueue"));
        }
        // Reproduce the exact D3DMCommandQueue::PresentMTL4 calls that crashed on M5 Pro.
        if (![proxy respondsToSelector:sel_registerName("waitOnCommandQueue:")]) return 8;
        if (![proxy respondsToSelector:sel_registerName("signalOnCommandQueue:")]) return 9;
        ((void (*)(id, SEL, id))objc_msgSend)(proxy, sel_registerName("waitOnCommandQueue:"), queue);
        ((void (*)(id, SEL, id))objc_msgSend)(proxy, sel_registerName("signalOnCommandQueue:"), queue);
        if (queue && [queue respondsToSelector:sel_registerName("waitForDrawable:")]) {
            ((void (*)(id, SEL, id))objc_msgSend)(queue, sel_registerName("waitForDrawable:"), proxy);
        }
        if (queue && [queue respondsToSelector:sel_registerName("signalDrawable:")]) {
            ((void (*)(id, SEL, id))objc_msgSend)(queue, sel_registerName("signalDrawable:"), proxy);
        }
        ((void (*)(id, SEL))objc_msgSend)(proxy, sel_registerName("present"));
        ((void (*)(id, SEL, CFTimeInterval))objc_msgSend)(proxy, sel_registerName("presentAfterMinimumDuration:"), 0.016);
        ((void (*)(id, SEL, CFTimeInterval))objc_msgSend)(proxy, sel_registerName("presentAtTime:"), 0.0);
        ((void (*)(id, SEL, id))objc_msgSend)(proxy, sel_registerName("presentWithOptions:"), nil);
        __block int sched = 0;
        ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(
            proxy, sel_registerName("addPresentScheduledHandler:"), ^(id d) { if (d == proxy) sched = 1; });
        if (!sched) return 7;
        (void)((id (*)(id, SEL))objc_msgSend)(proxy, sel_registerName("sharedEvent"));
        printf("PASS FGProxyDrawable Metal 4 selectors%s\n", queue ? " and live MTL4 queue hooks" : "");
    }
    return 0;
}
M
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
  -framework Foundation -framework Metal -framework QuartzCore \
  -o "$tmp/probe_fg" "$tmp/probe_fg.m"
codesign -fs - "$tmp/probe_fg" 2>/dev/null
"$tmp/probe_fg" "$fg_arm64"

# 3. Verify bo7_tune_profiles repairs ShaderQuality=Medium/Default -> Low on M5 Pro & M5 Max
#    while preserving user preferences, CRLF, and DxrMode@0/1 guards.
sed -n '/^bo7_tune_profiles() {/,/^}/p' "$kit/bo7-kronos.sh" |
  sed -n '/^import glob, os, re, sys$/,/^PY$/p' | sed '$d' > "$tmp/tune.py"
test -s "$tmp/tune.py"

/usr/bin/python3 -I - "$tmp" <<'PY'
from pathlib import Path
import subprocess, sys

tmp = Path(sys.argv[1])
for chip, ram, gpu, perf, tier in [(1, 16, 16, 8, 1), (5, 24, 20, 12, 2), (5, 64, 40, 16, 3)]:
    pfx = tmp / f"M{chip}_T{tier}"
    players = pfx / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
    players.mkdir(parents=True)
    cfg = players / "s.1.0.cod25.txt0"
    stamp = pfx / ".sil-bo7-native-preset-v3"

    raw = "\r\n".join([
        "\ufeffResolution@0;56178;35888 = 1800x1125",
        "ResolutionMultiplier@0;64786;30730 = 59 // 0 to 200",
        "TextureQuality@0;61129;7764 = 1 // 0 to 3",
        "ShaderQuality@0;19450;7764 = Default // one of Default, Medium, Low",
        "DxrMode@0;37334;7764 = On // one of Off, On",
        "DxrMode@1;8707;7764 = High // one of Off, Low, Medium, High, Ultra",
        "DxrMode@10;999;999 = KeepMe",
        "Tessellation@0;27349;11445 = 1_Near",
        "DLSSFrameGeneration@0;57752;48403 = false",
        "DLSSFrameGenerationmulti@0;61843;11445 = 2",
        "DLSSPerfModeMP@0;27441;8284 = Ultra Performance",
    ]).encode()
    cfg.write_bytes(raw)
    subprocess.run([sys.executable, "-I", str(tmp / "tune.py"), str(pfx),
                    "1800", "1169", str(ram), str(gpu), str(perf), str(tier), str(chip),
                    "crossarch", "1", "1", "auto"], check=True)
    out = cfg.read_bytes()
    assert b"ShaderQuality@0;19450;7764 = Low // one of Default, Medium, Low\r\n" in out, (chip, tier, out)
    assert b"ResolutionMultiplier@0;64786;30730 = 100 // 0 to 200\r\n" in out
    assert b"DxrMode@0;37334;7764 = Off // one of Off, On\r\n" in out
    assert b"DxrMode@1;8707;7764 = Off // one of Off, Low, Medium, High, Ultra\r\n" in out
    assert b"DxrMode@10;999;999 = KeepMe\r\n" in out
    assert b"Tessellation@0;27349;11445 = 0_Off\r\n" in out
    expected_fg = b"true" if tier >= 2 else b"false"
    assert (b"DLSSFrameGeneration@0;57752;48403 = " + expected_fg) in out

    # Existing migrated M5 Pro profile with ShaderQuality=Medium must repair to Low without clobbering TextureQuality.
    assert stamp.exists()
    import re as _re
    mutated = _re.sub(rb"ShaderQuality@0;19450;7764 = \S+", b"ShaderQuality@0;19450;7764 = Medium", out)
    mutated = _re.sub(rb"TextureQuality@0;61129;7764 = \d+", b"TextureQuality@0;61129;7764 = 3", mutated)
    cfg.write_bytes(mutated)
    subprocess.run([sys.executable, "-I", str(tmp / "tune.py"), str(pfx),
                    "1800", "1169", str(ram), str(gpu), str(perf), str(tier), str(chip),
                    "crossarch", "1", "1", "0"], check=True)
    out2 = cfg.read_bytes()
    assert b"ShaderQuality@0;19450;7764 = Low" in out2
    assert b"TextureQuality@0;61129;7764 = 3" in out2, "custom TextureQuality was overwritten"
    assert b"DLSSFrameGeneration@0;57752;48403 = false" in out2, "BO7_DLSS_FG=0 not enforced"
print("PASS BO7 profile shader repair, DxrMode guards, CRLF preservation, and BO7_DLSS_FG")
PY

# 4. Verify CrossArch D3DMetal/LLVM env defaults, cache isolation, and Bridgeplay separation.
sed -n '/^  local nan_default="0"$/,/^  if \[ "\$fg_mode" != "0" \]/p' "$kit/bo7-kronos.sh" |
  awk '/^  local nan_default="0"$/ { seen++ } seen == 2' | sed '$d' > "$tmp/ca-env.sh"
test -s "$tmp/ca-env.sh"

run_ca_env() {
  local chip=$1 tier=$2
  shift 2
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    chip_gen='"$chip"' gpu_tier='"$tier"' ca_mtl4="${BO7_D3DM_MTL4:-1}" ca_mfx="${BO7_METALFX:-1}" ca_dlss_fg="${BO7_DLSS_FG:-auto}"
    bo7_crossarch_engine=/tmp/eng win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent kit=/tmp/kit
    f() {
      . "'"$tmp/ca-env.sh"'"
      printf "bc=%s nan=%s,%s air=%s re=%s hoist=%s cache=%s fg=%s\n" \
        "$D3DM_BOUNDS_CHECK" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" \
        "${AIR_DISCARD_FRAGMENT_NORETURN-<unset>}" \
        "${METALFE_EARLY_REASSOCIATE-<unset>}" \
        "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF-<unset>}" \
        "$DIRHELPER_USER_DIR_SUFFIX" "$fg_mode"
    }
    f
  '
}

# M5 Pro: bounds=1, nan=1,1, LLVM unset even if ambient set, BO7_FRAMEGEN=2 ignored in CrossArch
out=$(run_ca_env 5 2 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 BO7_FRAMEGEN=2)
test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.nan1 fg=0"

# M1 Pro: bounds=1, nan=0,0, LLVM unset, separate cache tag
out=$(run_ca_env 1 1)
test "$out" = "bc=1 nan=0,0 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1 fg=0"

# Explicit opt-in for LLVM/Bridgeplay isolates cache
out=$(run_ca_env 5 2 BO7_AGX3_HOIST=1 BO7_CROSSARCH_BRIDGEPLAY=2)
test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=1 cache=io.siliconium.bo7.crossarch.mtl1.bc1.nan1.opt1 fg=2"
echo "PASS BO7 CrossArch D3DMetal defaults, cache isolation, and Bridgeplay separation"
