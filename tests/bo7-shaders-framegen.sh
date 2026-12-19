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
    stamp = pfx / ".sil-bo7-native-preset-v4"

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

# 3b. Non-destructive v3 -> v4 migration: GPUUploadHeaps=false, <=16GB VRAM clamp,
#     thermal menu/OOF caps & HTTPStream cap (leaving MaxFpsInGame=250 & custom caps intact),
#     24GB+ unclamped, <=12GB safety tier, MetalFX=0 -> SMAA, and .sil-bo7-initial-v1.json snapshot.
import json as _json
pfx_v3 = tmp / "v3_m1pro"
players_v3 = pfx_v3 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
(players_v3 / "12345").mkdir(parents=True)
(pfx_v3 / ".sil-bo7-native-preset-v3").write_text("res=1920x1080 mem_gb=16 gpu_cores=16 pcores=8 engine=crossarch\n")
cfg_v3 = players_v3 / "s.1.0.cod25.txt0"
g_v3 = players_v3 / "12345/g.cod25.1.0.l.txt0"
cfg_v3.write_bytes("\r\n".join([
    "GPUUploadHeaps@0;57752;20945 = true",
    "VideoMemoryScaleMP@0;59710;7707 = 0.900000 // 0.000000 to 2.000000",
    "CapFps@0;57752;20945 = false",
    "MaxFpsInGame@0;13305;58861 = 250 // 30 to 300",
    "MaxFpsInMenu@0;13305;27917 = 120 // 30 to 300",
    "MaxFpsOutOfFocus@0;35936;15032 = 30 // 5 to 300",
    "AATechniquePreferredMP@0;47961;48403 = DLSS // one of SMAA, DLSS, XeSS, FSR AA",
    "TextureQuality@0;61129;7764 = 1",
    "ShaderQuality@0;19450;7764 = Default",
]).encode())
g_v3.write_bytes("\r\n".join([
    "HTTPStreamLimitMBytes@0;29045;7764 = 0",
    "HTTPStreamUsageLimit@0;57752;48403 = false",
    "Volume@0;1;2 = 0.400000",
]).encode())
subprocess.run([sys.executable, "-I", str(tmp / "tune.py"), str(pfx_v3),
                "1920", "1080", "16", "16", "8", "1", "1", "crossarch", "1", "0", "auto"], check=True)
got_v3 = cfg_v3.read_bytes()
got_g3 = g_v3.read_bytes()
assert b"GPUUploadHeaps@0;57752;20945 = false" in got_v3
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.480000" in got_v3
assert b"CapFps@0;57752;20945 = true" in got_v3
assert b"MaxFpsInGame@0;13305;58861 = 250" in got_v3, "MaxFpsInGame must never be lowered"
assert b"MaxFpsInMenu@0;13305;27917 = 60" in got_v3
assert b"MaxFpsOutOfFocus@0;35936;15032 = 5" in got_v3
assert b"AATechniquePreferredMP@0;47961;48403 = SMAA" in got_v3
assert b"TextureQuality@0;61129;7764 = 1" in got_v3, "custom TextureQuality must survive v3->v4"
assert b"HTTPStreamUsageLimit@0;57752;48403 = true" in got_g3
assert b"HTTPStreamLimitMBytes@0;29045;7764 = 2048" in got_g3
assert b"Volume@0;1;2 = 0.400000" in got_g3
assert (pfx_v3 / ".sil-bo7-native-preset-v4").exists()

# 24 GB Mac must NOT clamp user VideoMemoryScaleMP, and <= 12 GB gets 0.45 / 1024 MB tier.
pfx_24 = tmp / "v4_24gb"
players_24 = pfx_24 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
players_24.mkdir(parents=True)
(pfx_24 / ".sil-bo7-native-preset-v4").write_text("res=2560x1440 mem_gb=24 gpu_cores=20 pcores=10 engine=crossarch chip_gen=4 gpu_tier=2\n")
cfg_24 = players_24 / "s.1.0.cod25.txt0"
cfg_24.write_bytes(b"VideoMemoryScaleMP@0;59710;7707 = 0.850000\r\nShaderQuality@0;19450;7764 = Low\r\n")
subprocess.run([sys.executable, "-I", str(tmp / "tune.py"), str(pfx_24),
                "2560", "1440", "24", "20", "10", "2", "4", "crossarch", "1", "1", "auto"], check=True)
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.850000" in cfg_24.read_bytes(), "24 GB Mac should never be clamped"

pfx_8 = tmp / "fresh_8gb"
players_8 = pfx_8 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
(players_8 / "12345").mkdir(parents=True)
cfg_8 = players_8 / "s.1.0.cod25.txt0"
g_8 = players_8 / "12345/g.cod25.1.0.l.txt0"
(pfx_8 / ".sil-bo7-initial-v1.json").write_text(_json.dumps({
    "graphics": {"VideoMemoryScaleMP": "0.800000", "TextureQuality": "0", "GPUUploadHeaps": "true"},
    "audio": {"Volume": "0.800000", "HTTPStreamUsageLimit": "false", "HTTPStreamLimitMBytes": "0"},
}))
cfg_8.write_bytes(b"VideoMemoryScaleMP@0;59710;7707 = 0.800000\r\nTextureQuality@0;61129;7764 = 1\r\nGPUUploadHeaps@0;57752;20945 = true\r\n")
g_8.write_bytes(b"Volume@0;1;2 = 0.300000\r\nHTTPStreamUsageLimit@0;57752;48403 = false\r\nHTTPStreamLimitMBytes@0;29045;7764 = 0\r\n")
subprocess.run([sys.executable, "-I", str(tmp / "tune.py"), str(pfx_8),
                "1920", "1080", "8", "8", "4", "1", "1", "crossarch", "1", "1", "auto"], check=True)
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.450000" in cfg_8.read_bytes()
assert b"TextureQuality@0;61129;7764 = 1" in cfg_8.read_bytes(), "Session 1 edit preserved via .sil-bo7-initial-v1.json"
assert b"GPUUploadHeaps@0;57752;20945 = false" in cfg_8.read_bytes()
assert b"Volume@0;1;2 = 0.300000" in g_8.read_bytes()
assert b"HTTPStreamUsageLimit@0;57752;48403 = true" in g_8.read_bytes()
assert b"HTTPStreamLimitMBytes@0;29045;7764 = 1024" in g_8.read_bytes()
assert not (pfx_8 / ".sil-bo7-initial-v1.json").exists()
print("PASS BO7 profile shader repair, v3->v4 migration, low-RAM clamp, MetalFX=0 SMAA, snapshot, and BO7_DLSS_FG")
PY

# 4. Verify Rosetta + CrossArch D3DMetal/LLVM env defaults (M1 vs M2+), .os<build> cache isolation, and Bridgeplay separation.
sed -n '/^  local nan_default="0"$/,/^  if \[ "\$fg_mode" != "0" \]/p' "$kit/bo7-kronos.sh" |
  awk '/^  local nan_default="0"$/ { seen++ } seen == 1' | sed '$d' > "$tmp/ros-env.sh"
sed -n '/^  local nan_default="0"$/,/^  if \[ "\$fg_mode" != "0" \]/p' "$kit/bo7-kronos.sh" |
  awk '/^  local nan_default="0"$/ { seen++ } seen == 2' | sed '$d' > "$tmp/ca-env.sh"
test -s "$tmp/ros-env.sh"
test -s "$tmp/ca-env.sh"

live_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' || true)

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

run_ros_env() {
  local chip=$1 tier=$2
  shift 2
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    chip_gen='"$chip"' gpu_tier='"$tier"' mtl4_default="${BO7_D3DM_MTL4:-1}" nat_mfx="${BO7_METALFX:-1}"
    bo7_gptk4_dir=/tmp/gptk4 gpctl=/nonexistent kit=/tmp/kit
    f() {
      . "'"$tmp/ros-env.sh"'"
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

# Live kern.osversion is appended by default when BO7_OS_BUILD is unset.
out=$(run_ca_env 2 1)
test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.nan1${live_os_build:+.os$live_os_build} fg=0"
out=$(run_ros_env 2 1)
test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.nan1${live_os_build:+.os$live_os_build} fg=0"

# M2 Pro & M5 Pro (Apple8+): bounds=1, nan=1,1, LLVM unset even if ambient set, BO7_FRAMEGEN=2 ignored in CrossArch
for chip in 2 5; do
  out=$(run_ca_env "$chip" 2 BO7_OS_BUILD=26C62 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 BO7_FRAMEGEN=2)
  test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.nan1.os26C62 fg=0"
  out=$(run_ros_env "$chip" 2 BO7_OS_BUILD=26C62 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1)
  test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.nan1.os26C62 fg=2"
done

# M1 Pro (Apple7): bounds=1, nan=0,0, LLVM unset, separate cache tag in both Rosetta and CrossArch
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62)
test "$out" = "bc=1 nan=0,0 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62)
test "$out" = "bc=1 nan=0,0 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.os26C62 fg=0"

# Explicit NaN/Inf overrides and OS build sanitization work in both paths.
out=$(run_ca_env 2 1 BO7_OS_BUILD="26C-62 / !@#" BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=0,0 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.os26C62 fg=0"
out=$(run_ros_env 2 1 BO7_OS_BUILD="" BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=0,0 air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1 fg=0"

# Explicit opt-in for LLVM/Bridgeplay isolates cache
out=$(run_ca_env 5 2 BO7_OS_BUILD=26C62 BO7_AGX3_HOIST=1 BO7_CROSSARCH_BRIDGEPLAY=2)
test "$out" = "bc=1 nan=1,1 air=<unset> re=<unset> hoist=1 cache=io.siliconium.bo7.crossarch.mtl1.bc1.nan1.opt1.os26C62 fg=2"
echo "PASS BO7 Rosetta + CrossArch D3DMetal defaults (M2+ NaN guards), .os<build> cache isolation, and Bridgeplay separation"

# 5. Verify BO7 CrossArch msync shim wiring on wineboot/regedit/launch, GPTK 4 DLL engine sig,
#    MetalFX guard, and GPTK 4 < 4.0b4 warning on macOS 27.3+.
sed -n '/^bo7_macos_version() {/,/^bo7_save_setting() {/p' "$kit/bo7-kronos.sh" | sed '$d' > "$tmp/bo7-helpers.sh"
sed -n '/^bo7_start_crossarch_wineserver() {/,/^bo7_stop_wineserver() {/p' "$kit/bo7-kronos.sh" | sed '$d' >> "$tmp/bo7-helpers.sh"
sed -n '/^bo7_gptk4_bin() {/,/^bo7_attach_dmg_ro() {/p' "$kit/bo7-kronos.sh" | sed '$d' >> "$tmp/bo7-helpers.sh"
sed -n '/^bo7_has_gptk4_crossarch() {/,/^bo7_ensure_crossarch_engine() {/p' "$kit/bo7-kronos.sh" | sed '$d' >> "$tmp/bo7-helpers.sh"
test -s "$tmp/bo7-helpers.sh"

/bin/bash -eu -c '
  kit="'"$kit"'"
  home="'"$tmp/bo7-home"'"
  bo7_ca_wine_sha256="deadbeef"
  bo7_ca_overlay="'"$tmp"'/bo7-overlay.tar.xz"
  bo7_gptk4_dir="$home/cache/gptk4"
  bo7_gptk4_fw="$bo7_gptk4_dir/D3DMetal.framework"
  bo7_gptk4_ca_fw="$bo7_gptk4_dir/CrossArchitecture.framework"
  sys32="$home/prefix-bo7-crossarch/drive_c/windows/system32"
  mkdir -p "$home/logs" "$sys32" "$bo7_gptk4_fw/Versions/A" "$bo7_gptk4_ca_fw/Versions/A" \
    "$bo7_gptk4_dir/external" "$bo7_gptk4_dir/wine/aarch64-unix" "$bo7_gptk4_dir/wine/aarch64-windows"
  step() { printf "==> %s\n" "$*"; }
  . "$kit/tools/digest.sh"
  . "'"$tmp/bo7-helpers.sh"'"

  printf "overlay-v1\n" > "$bo7_ca_overlay"
  printf "D3DMetal-4.0b4\n" > "$bo7_gptk4_dir/VERSION"
  printf "d3dmetal-bin\n" > "$bo7_gptk4_fw/Versions/A/D3DMetal"
  printf "ca-bin-v1\n" > "$bo7_gptk4_ca_fw/Versions/A/CrossArchitecture"
  printf "d3dshared\n" > "$bo7_gptk4_dir/external/libd3dshared.dylib"
  printf "ca-so\n" > "$bo7_gptk4_dir/wine/aarch64-unix/libcrossarchitecture.so"
  for dll in libcrossarchitecture.dll d3d12.dll d3d12core.dll dxgi.dll nvapi64.dll nvngx-on-metalfx.dll; do
    printf "%s-v1\n" "$dll" > "$bo7_gptk4_dir/wine/aarch64-windows/$dll"
  done
  cp "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/nvngx.dll"
  cp "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll" "$sys32/_nvngx.dll"

  BO7_OS_VERSION=27.3 bo7_has_gptk4_crossarch
  bo7_has_metalfx_dll "aarch64-windows" "$bo7_gptk4_dir" "$sys32"

  # Changing any GPTK 4 DLL must invalidate bo7_crossarch_engine_sig.
  sig0=$(bo7_crossarch_engine_sig)
  for dll in d3d12.dll d3d12core.dll dxgi.dll nvapi64.dll nvngx-on-metalfx.dll; do
    f="$bo7_gptk4_dir/wine/aarch64-windows/$dll"
    cp "$f" "$f.orig"
    printf "updated\n" >> "$f"
    sig1=$(bo7_crossarch_engine_sig)
    test "$sig1" != "$sig0"
    mv "$f.orig" "$f"
  done
  rm -f "$bo7_gptk4_dir/wine/aarch64-windows/nvngx-on-metalfx.dll"
  test "$(bo7_crossarch_engine_sig)" != "$sig0"
  if bo7_has_metalfx_dll "aarch64-windows" "$bo7_gptk4_dir" "$sys32"; then
    echo "FAIL: bo7_has_metalfx_dll should fail when nvngx-on-metalfx.dll is missing" >&2
    exit 1
  fi

  # GPTK 4 < 4.0b4 warning on macOS 27.3+ into logs/bo7-kronos.log.
  wlog="$home/logs/bo7-kronos.log"
  : > "$wlog"
  out=$(bo7_gptk4_warn_if_old "D3DMetal-4.0b3" "$wlog" "27.3")
  printf "%s\n" "$out" | grep -q "==> Warning: Imported Apple GPTK 4 (D3DMetal-4.0b3) is older than 4.0b4 on macOS 27.3"
  grep -q "D3DMetal-4.0b3" "$wlog"
  : > "$wlog"
  if bo7_gptk4_warn_if_old "D3DMetal-4.0b4" "$wlog" "27.3" >/dev/null; then exit 1; fi
  if bo7_gptk4_warn_if_old "D3DMetal-4.0" "$wlog" "27.3" >/dev/null; then exit 1; fi
  if bo7_gptk4_warn_if_old "D3DMetal-4.0b3" "$wlog" "27.2.1" >/dev/null; then exit 1; fi
  test ! -s "$wlog"

  # bo7_start_crossarch_wineserver injects libmw4-msync-vmmap.dylib unless BO7_MSYNC_FIX=0.
  fake_ws() {
    printf "dyld=%s args=%s\n" "${DYLD_INSERT_LIBRARIES:-<unset>}" "$*" > "'"$tmp"'/ws-call"
  }
  fake_kit="'"$tmp"'/fake-kit"
  mkdir -p "$fake_kit/payload/mw4"
  : > "$fake_kit/payload/mw4/libmw4-msync-vmmap.dylib"
  WINESERVER=fake_ws
  ( kit="$fake_kit"; bo7_start_crossarch_wineserver )
  grep -q "libmw4-msync-vmmap\.dylib args=-p60" "'"$tmp"'/ws-call"
  ( kit="$fake_kit"; unset DYLD_INSERT_LIBRARIES; BO7_MSYNC_FIX=0 bo7_start_crossarch_wineserver )
  grep -q "dyld=<unset> args=-p60" "'"$tmp"'/ws-call"
  rm -f "$fake_kit/payload/mw4/libmw4-msync-vmmap.dylib"
  ( kit="$fake_kit"; unset DYLD_INSERT_LIBRARIES; bo7_start_crossarch_wineserver )
  grep -q "dyld=<unset> args=-p60" "'"$tmp"'/ws-call"
'

# Verify bo7_launch_crossarch does NOT pre-start wineserver ahead of wineboot --init
# (prevents services.exe error 267), while keeping msync-shimmed wineserver for regedit and launch.
ca_body=$(sed -n '/^bo7_launch_crossarch() {/,/^}/p' "$kit/bo7-kronos.sh")
test "$(printf '%s\n' "$ca_body" | grep -c 'bo7_start_crossarch_wineserver')" -eq 2
printf '%s\n' "$ca_body" | awk '
  /bo7_start_crossarch_wineserver/ { seen = 1 }
  /wineboot --init/ { if (seen) exit 1; ok_boot = 1 }
  /regedit/ { if (!seen) exit 1; ok_reg = 1 }
  END { exit !(ok_boot && ok_reg) }
'
printf '%s\n' "$ca_body" | grep -Fq 'sil_ca_repair_prefix_services'
echo "PASS BO7 CrossArch clean wineboot --init + msync shim on regedit/launch, service self-heal, GPTK 4 DLL engine sig, MetalFX guard, and 4.0b4+ warning"
