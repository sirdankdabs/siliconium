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

# 3. Verify bo7_tune_profiles runs via stock /usr/bin/perl (zero python3 / Xcode CLT),
#    repairs ShaderQuality=Medium/Default -> Low on M5 Pro & M5 Max while preserving
#    user preferences, CRLF, and DxrMode@0/1 guards.
no_py_bin="$tmp/no-py-bin"
mkdir -p "$no_py_bin"
cat > "$no_py_bin/python3" <<'PYSTUB'
#!/bin/sh
echo "FAIL: python3 must not be invoked by BO7 launch/status paths" >&2
exit 99
PYSTUB
chmod +x "$no_py_bin/python3"

# Only the interactive Steam `download` subcommand (`bo7-depot.py`) may invoke python3;
# all launch/status/profile helpers must be 100% stock Perl/Bash.
py_lines=$(grep -n 'python3' "$kit/bo7-kronos.sh" || true)
test "$(printf '%s\n' "$py_lines" | grep -c 'python3')" -eq 1
printf '%s\n' "$py_lines" | grep -Fq 'exec /usr/bin/python3 -I "$kit/tools/bo7-depot.py"'

sed -n '/^bo7_tune_profiles() {/,/^}/p' "$kit/bo7-kronos.sh" > "$tmp/tune.sh"
test -s "$tmp/tune.sh"
cat > "$tmp/run-tune.sh" <<EOF
#!/bin/bash
set -euo pipefail
export PATH="$no_py_bin:\$PATH"
. "$tmp/tune.sh"
bo7_tune_profiles "\$@"
EOF
chmod +x "$tmp/run-tune.sh"

/usr/bin/python3 -I - "$tmp" <<'PY'
from pathlib import Path
import subprocess, sys

tmp = Path(sys.argv[1])
run_tune = str(tmp / "run-tune.sh")
for chip, ram, gpu, perf, tier in [(1, 16, 16, 8, 1), (5, 24, 20, 12, 2), (5, 64, 40, 16, 3)]:
    pfx = tmp / f"M{chip}_T{tier}"
    players = pfx / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
    players.mkdir(parents=True)
    cfg = players / "s.1.0.cod25.txt0"
    stamp = pfx / ".sil-bo7-native-preset-v5"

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
        "DLSSSharpnessMP@0;14317;40397 = 0.800000 // 0.000000 to 1.000000",
        "TextureFilter@0;63279;8284 = aniso 16x",
        "STLodSkip@0;52787;7764 = 0",
        "RendererWorkerCount@0;51989;59387 = 4",
        "VideoMemoryScaleMP@0;59710;7707 = 0.850000",
    ]).encode()
    cfg.write_bytes(raw)
    subprocess.run([run_tune, str(pfx),
                    "1800", "1169", str(ram), str(gpu), str(perf), str(tier), str(chip),
                    "crossarch", "1", "1", "auto"], check=True)
    out = cfg.read_bytes()
    assert b"ShaderQuality@0;19450;7764 = Low // one of Default, Medium, Low\r\n" in out, (chip, tier, out)
    assert b"ResolutionMultiplier@0;64786;30730 = 100 // 0 to 200\r\n" in out
    assert b"DxrMode@0;37334;7764 = Off // one of Off, On\r\n" in out
    assert b"DxrMode@1;8707;7764 = Off // one of Off, Low, Medium, High, Ultra\r\n" in out
    assert b"DxrMode@10;999;999 = KeepMe\r\n" in out
    assert b"Tessellation@0;27349;11445 = 0_Off\r\n" in out
    assert b"DLSSSharpnessMP@0;14317;40397 = 0.000000" in out
    expected_fg = b"true" if (tier >= 2 and ram >= 24) else b"false"
    assert (b"DLSSFrameGeneration@0;57752;48403 = " + expected_fg) in out
    if expected_fg == b"true":
        assert b"DLSSFrameGenerationmulti@0;61843;11445 = 1" in out

    # Existing migrated M5 Pro profile with ShaderQuality=Medium must repair to Low without clobbering TextureQuality.
    assert stamp.exists()
    import re as _re
    mutated = _re.sub(rb"ShaderQuality@0;19450;7764 = \S+", b"ShaderQuality@0;19450;7764 = Medium", out)
    mutated = _re.sub(rb"TextureQuality@0;61129;7764 = \d+", b"TextureQuality@0;61129;7764 = 3", mutated)
    cfg.write_bytes(mutated)
    subprocess.run([run_tune, str(pfx),
                    "1800", "1169", str(ram), str(gpu), str(perf), str(tier), str(chip),
                    "crossarch", "1", "1", "0"], check=True)
    out2 = cfg.read_bytes()
    assert b"ShaderQuality@0;19450;7764 = Low" in out2
    assert b"TextureQuality@0;61129;7764 = 3" in out2, "custom TextureQuality was overwritten"
    assert b"DLSSFrameGeneration@0;57752;48403 = false" in out2, "BO7_DLSS_FG=0 not enforced"

# 3b. Non-destructive v3 -> v5 & v4 -> v5 migrations across M1/8GB, M1 Pro/16GB, M3 Pro/18GB,
#     M4 Pro/24GB, M3/M4 Max/32-64GB, plus BO7_PERF_TUNE=0, BO7_VRAM_SCALE, BO7_WORKERS,
#     empty-stamp preservation, MetalFX=0 -> SMAA, and .sil-bo7-initial-v1.json snapshot.
import json as _json, os as _os

# Direct v3 -> v5 on M1 Pro 16 GB (cumulative v3->v4->v5 upgrade)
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
    "TextureFilter@0;63279;8284 = aniso 16x",
    "DLSSSharpnessMP@0;14317;40397 = 0.800000",
    "ShaderQuality@0;19450;7764 = Default",
]).encode())
g_v3.write_bytes("\r\n".join([
    "HTTPStreamLimitMBytes@0;29045;7764 = 0",
    "HTTPStreamUsageLimit@0;57752;48403 = false",
    "Volume@0;1;2 = 0.400000",
]).encode())
subprocess.run([run_tune, str(pfx_v3),
                "1920", "1080", "16", "16", "8", "1", "1", "crossarch", "1", "0", "auto"], check=True)
got_v3 = cfg_v3.read_bytes()
got_g3 = g_v3.read_bytes()
assert b"GPUUploadHeaps@0;57752;20945 = false" in got_v3
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.400000" in got_v3
assert b"CapFps@0;57752;20945 = true" in got_v3
assert b"MaxFpsInGame@0;13305;58861 = 250" in got_v3, "MaxFpsInGame must never be lowered"
assert b"MaxFpsInMenu@0;13305;27917 = 60" in got_v3
assert b"MaxFpsOutOfFocus@0;35936;15032 = 5" in got_v3
assert b"AATechniquePreferredMP@0;47961;48403 = SMAA" in got_v3
assert b"TextureQuality@0;61129;7764 = 1" in got_v3, "custom TextureQuality must survive v3->v5"
assert b"TextureFilter@0;63279;8284 = aniso 8x" in got_v3
assert b"DLSSSharpnessMP@0;14317;40397 = 0.000000" in got_v3
assert b"HTTPStreamUsageLimit@0;57752;48403 = true" in got_g3
assert b"HTTPStreamLimitMBytes@0;29045;7764 = 1024" in got_g3
assert b"Volume@0;1;2 = 0.400000" in got_g3
assert (pfx_v3 / ".sil-bo7-native-preset-v5").exists()
assert not (pfx_v3 / ".sil-bo7-native-preset-v3").exists()

# Same-Mac v4 -> v5 on M1 Pro 16 GB: migrates untouched v4 defaults, preserves custom DLSSSharpnessMP=0.3 & custom TextureQuality=1!
pfx_v4 = tmp / "v4_m1pro"
players_v4 = pfx_v4 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
(players_v4 / "12345").mkdir(parents=True)
(pfx_v4 / ".sil-bo7-native-preset-v4").write_text("res=1920x1080 mem_gb=16 gpu_cores=16 pcores=8 engine=crossarch chip_gen=1 gpu_tier=1\n")
cfg_v4 = players_v4 / "s.1.0.cod25.txt0"
g_v4 = players_v4 / "12345/g.cod25.1.0.l.txt0"
cfg_v4.write_bytes("\r\n".join([
    "VideoMemoryScaleMP@0;59710;7707 = 0.480000",
    "TextureQuality@0;61129;7764 = 1",
    "TextureFilter@0;63279;8284 = aniso 16x",
    "DLSSSharpnessMP@0;14317;40397 = 0.300000",
    "MaxFpsInGame@0;13305;58861 = 250",
    "RendererWorkerCount@0;51989;59387 = 6",
    "DLSSFrameGeneration@0;57752;48403 = true",
    "DLSSFrameGenerationmulti@0;61843;11445 = 3",
]).encode())
g_v4.write_bytes(b"HTTPStreamUsageLimit@0;57752;48403 = true\r\nHTTPStreamLimitMBytes@0;29045;7764 = 2048\r\n")
subprocess.run([run_tune, str(pfx_v4),
                "1920", "1080", "16", "16", "8", "1", "1", "crossarch", "1", "1", "auto"], check=True)
got_v4 = cfg_v4.read_bytes()
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.400000" in got_v4
assert b"TextureQuality@0;61129;7764 = 1" in got_v4
assert b"TextureFilter@0;63279;8284 = aniso 8x" in got_v4
assert b"DLSSSharpnessMP@0;14317;40397 = 0.300000" in got_v4, "custom DLSSSharpnessMP=0.300000 must be preserved"
assert b"MaxFpsInGame@0;13305;58861 = 250" in got_v4
assert b"DLSSFrameGeneration@0;57752;48403 = true" in got_v4, "user FG=true on 16GB must survive v4->v5"
assert b"DLSSFrameGenerationmulti@0;61843;11445 = 1" in got_v4, "DLSSFrameGenerationmulti must lock to 1 when FG is true"
assert b"HTTPStreamLimitMBytes@0;29045;7764 = 1024" in g_v4.read_bytes()
assert (pfx_v4 / ".sil-bo7-native-preset-v5").exists()
assert not (pfx_v4 / ".sil-bo7-native-preset-v4").exists()

# Same-Mac v4 -> v5 on M3 Pro 18 GB (Tier 2): clamps VRAM <=0.55, migrates untouched FG true->false, keeps aniso 16x & HTTP=2048
pfx_18 = tmp / "v4_18gb"
players_18 = pfx_18 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
(players_18 / "12345").mkdir(parents=True)
(pfx_18 / ".sil-bo7-native-preset-v4").write_text("res=2560x1440 mem_gb=18 gpu_cores=18 pcores=6 engine=crossarch chip_gen=3 gpu_tier=2\n")
cfg_18 = players_18 / "s.1.0.cod25.txt0"
cfg_18.write_bytes("\r\n".join([
    "VideoMemoryScaleMP@0;59710;7707 = 0.700000",
    "DLSSFrameGeneration@0;57752;48403 = true",
    "TextureFilter@0;63279;8284 = aniso 16x",
    "RendererWorkerCount@0;51989;59387 = 4",
]).encode())
subprocess.run([run_tune, str(pfx_18),
                "2560", "1440", "18", "18", "6", "2", "3", "crossarch", "1", "1", "auto"], check=True)
got_18 = cfg_18.read_bytes()
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.550000" in got_18, got_18
assert b"DLSSFrameGeneration@0;57752;48403 = false" in got_18, got_18
assert b"TextureFilter@0;63279;8284 = aniso 16x" in got_18

# 24 GB Mac must NOT clamp user VideoMemoryScaleMP, and gets 10P->7 workers on v4->v5
pfx_24 = tmp / "v4_24gb"
players_24 = pfx_24 / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
players_24.mkdir(parents=True)
(pfx_24 / ".sil-bo7-native-preset-v4").write_text("res=2560x1440 mem_gb=24 gpu_cores=20 pcores=10 engine=crossarch chip_gen=4 gpu_tier=2\n")
cfg_24 = players_24 / "s.1.0.cod25.txt0"
cfg_24.write_bytes(b"VideoMemoryScaleMP@0;59710;7707 = 0.850000\r\nShaderQuality@0;19450;7764 = Low\r\nRendererWorkerCount@0;51989;59387 = 6\r\n")
subprocess.run([run_tune, str(pfx_24),
                "2560", "1440", "24", "20", "10", "2", "4", "crossarch", "1", "1", "auto"], check=True)
got_24 = cfg_24.read_bytes()
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.850000" in got_24, "24 GB Mac should never be clamped"
assert b"RendererWorkerCount@0;51989;59387 = 7" in got_24, "10P Mac should migrate 6->7 workers"

# 7-bucket fresh matrix verification (8, 16, 18, 24, 32, 48, 64 GB) + 7-step worker ladder
for mem, pc, want_vram, want_tex, want_w, want_tf, want_lod, want_http in [
    (8,  4,  "0.350000", "3", "3",  "aniso 8x",  "1", "1024"),
    (16, 8,  "0.400000", "2", "6",  "aniso 8x",  "0", "1024"),
    (18, 6,  "0.500000", "1", "4",  "aniso 16x", "0", "2048"),
    (24, 10, "0.600000", "1", "7",  "aniso 16x", "0", "2048"),
    (32, 12, "0.680000", "0", "8",  "aniso 16x", "0", "4096"),
    (48, 14, "0.750000", "0", "8",  "aniso 16x", "0", "4096"),
    (64, 16, "0.800000", "0", "10", "aniso 16x", "0", "4096"),
]:
    bpfx = tmp / f"bucket_{mem}g"
    bp = bpfx / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
    (bp / "7").mkdir(parents=True)
    bcfg = bp / "s.1.0.cod25.txt0"
    bg = bp / "7/g.cod25.1.0.l.txt0"
    bcfg.write_bytes("\r\n".join([
        "VideoMemoryScaleMP@0;59710;7707 = 0.900000",
        "TextureQuality@0;61129;7764 = 0",
        "RendererWorkerCount@0;51989;59387 = 2",
        "TextureFilter@0;63279;8284 = aniso 16x",
        "STLodSkip@0;52787;7764 = 0",
    ]).encode())
    bg.write_bytes(b"HTTPStreamUsageLimit@0;57752;48403 = false\r\nHTTPStreamLimitMBytes@0;29045;7764 = 0\r\n")
    tier_b = 3 if mem >= 32 else (2 if mem >= 18 else 1)
    subprocess.run([run_tune, str(bpfx), "1920", "1080", str(mem), "16", str(pc), str(tier_b), "4",
                    "crossarch", "1", "1", "auto"], check=True)
    bt = bcfg.read_text("utf-8")
    assert f"VideoMemoryScaleMP@0;59710;7707 = {want_vram}" in bt, (mem, bt)
    assert f"TextureQuality@0;61129;7764 = {want_tex}" in bt, (mem, bt)
    assert f"RendererWorkerCount@0;51989;59387 = {want_w}" in bt, (mem, bt)
    assert f"TextureFilter@0;63279;8284 = {want_tf}" in bt, (mem, bt)
    assert f"STLodSkip@0;52787;7764 = {want_lod}" in bt, (mem, bt)
    assert f"HTTPStreamLimitMBytes@0;29045;7764 = {want_http}" in bg.read_text("utf-8"), mem

# Overrides: BO7_PERF_TUNE=0 skips perf tuning & VRAM clamp while keeping @always_kv safety;
# BO7_VRAM_SCALE & BO7_WORKERS bypass clamp when valid and fail closed on garbage.
pfx_ov = tmp / "override_16g"
pov = pfx_ov / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
pov.mkdir(parents=True)
cov = pov / "s.1.0.cod25.txt0"
cov.write_bytes(b"VideoMemoryScaleMP@0;59710;7707 = 0.720000\r\nRendererWorkerCount@0;51989;59387 = 9\r\nShaderQuality@0;19450;7764 = Default\r\nDxrMode@0;37334;7764 = On\r\n")
env_pt0 = dict(_os.environ, BO7_PERF_TUNE="0")
subprocess.run([run_tune, str(pfx_ov), "1920", "1080", "16", "16", "8", "1", "1", "crossarch", "1", "1", "auto"],
               check=True, env=env_pt0)
ov_txt = cov.read_text("utf-8")
assert "VideoMemoryScaleMP@0;59710;7707 = 0.720000" in ov_txt, "BO7_PERF_TUNE=0 should bypass VRAM clamp"
assert "ShaderQuality@0;19450;7764 = Low" in ov_txt, "BO7_PERF_TUNE=0 must keep ShaderQuality=Low safety guard"
assert "DxrMode@0;37334;7764 = Off" in ov_txt, "BO7_PERF_TUNE=0 must keep DxrMode=Off safety guard"

env_vw = dict(_os.environ, BO7_VRAM_SCALE="0.65", BO7_WORKERS="9")
subprocess.run([run_tune, str(pfx_ov), "1920", "1080", "16", "16", "8", "1", "1", "crossarch", "1", "1", "auto"],
               check=True, env=env_vw)
ov_txt2 = cov.read_text("utf-8")
assert "VideoMemoryScaleMP@0;59710;7707 = 0.650000" in ov_txt2, ov_txt2
assert "RendererWorkerCount@0;51989;59387 = 9" in ov_txt2, ov_txt2

# Empty-stamp Rosetta->CrossArch migration preservation through v3 -> v5
pfx_emp = tmp / "empty_stamp"
pemp = pfx_emp / "drive_c/users/player/AppData/Local/Activision/Call of Duty/players"
pemp.mkdir(parents=True)
(pfx_emp / ".sil-bo7-native-preset-v3").write_text("")
cemp = pemp / "s.1.0.cod25.txt0"
cemp.write_bytes(b"TextureQuality@0;61129;7764 = 0\r\nShaderQuality@0;19450;7764 = Default\r\n")
subprocess.run([run_tune, str(pfx_emp), "1920", "1080", "24", "20", "10", "2", "4", "crossarch", "1", "1", "auto"], check=True)
assert b"TextureQuality@0;61129;7764 = 0" in cemp.read_bytes()
assert b"ShaderQuality@0;19450;7764 = Low" in cemp.read_bytes()
assert (pfx_emp / ".sil-bo7-native-preset-v5").read_text() == ""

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
subprocess.run([run_tune, str(pfx_8),
                "1920", "1080", "8", "8", "4", "1", "1", "crossarch", "1", "1", "auto"], check=True)
assert b"VideoMemoryScaleMP@0;59710;7707 = 0.350000" in cfg_8.read_bytes()
assert b"TextureQuality@0;61129;7764 = 1" in cfg_8.read_bytes(), "Session 1 edit preserved via .sil-bo7-initial-v1.json"
assert b"GPUUploadHeaps@0;57752;20945 = false" in cfg_8.read_bytes()
assert b"Volume@0;1;2 = 0.300000" in g_8.read_bytes()
assert b"HTTPStreamUsageLimit@0;57752;48403 = true" in g_8.read_bytes()
assert b"HTTPStreamLimitMBytes@0;29045;7764 = 1024" in g_8.read_bytes()
assert not (pfx_8 / ".sil-bo7-initial-v1.json").exists()
print("PASS BO7 stock-Perl v5 profile matrix (7 RAM buckets, 7 worker tiers, v3/v4->v5 migration, overrides, empty stamp, snapshot, zero python3)")
PY

# 3c. Verify BO7 status & snapshot work with shadowed failing python3 in PATH
status_home="$tmp/status-home"
status_game="$status_home/games/Call of Duty Black Ops 7"
mkdir -p "$status_game/cod25" "$status_home/prefix-steam/drive_c/Program Files (x86)/Steam/config" \
         "$status_home/cache/bo7-depotdownloader/xdg/iso"
printf '{"packs":["zombies"],"languages":["spanish_latam"],"depots":{"4085097":"8274763178703616603"}}\n' > "$status_game/.siliconium-bo7-packs.json"
printf 'ok' > "$status_game/cod25/cod25-cod.exe"
cat > "$status_home/prefix-steam/drive_c/Program Files (x86)/Steam/config/loginusers.vdf" <<'VDF'
"users"
{
  "76561198000000001"
  {
    "AccountName" "older_user"
    "MostRecent" "0"
  }
  "76561198000000002"
  {
    "AccountName" "active_user"
    "MostRecent" "1"
  }
}
VDF
status_out=$(PATH="$no_py_bin:$PATH" SIL_HOME="$status_home" BO7_DIR="$status_game" /bin/bash "$kit/bo7-kronos.sh" status)
printf '%s\n' "$status_out" | grep -qx 'state=installed'
printf '%s\n' "$status_out" | grep -qx 'packs=Campaign:missing,Multiplayer:missing,Zombies:installed,Warzone:missing'
printf '%s\n' "$status_out" | grep -qx 'langs=spanish_latam'
printf '%s\n' "$status_out" | grep -qx 'cached_user=active_user'
printf '%s\n' "$status_out" | grep -qx 'has_saved_token=no'
printf '%s\n' "$status_out" | grep -qx 'engine=crossarch'
# Deprecated BO7_ENGINE=rosetta still reports engine=crossarch quietly in status,
# emits a deprecation notice on normal bo7_resolve_engine calls, and fails closed on launch
# without CrossArchitecture or on macOS < 27 (never falling back to Rosetta 2).
status_dep_err="$tmp/status-dep.err"
status_dep=$(PATH="$no_py_bin:$PATH" SIL_HOME="$status_home" BO7_DIR="$status_game" BO7_ENGINE=rosetta \
  /bin/bash "$kit/bo7-kronos.sh" status 2>"$status_dep_err")
printf '%s\n' "$status_dep" | grep -qx 'engine=crossarch'
test ! -s "$status_dep_err"
gptk_missing_out=$(PATH="$no_py_bin:$PATH" SIL_HOME="$status_home" BO7_ENGINE=rosetta \
  /bin/bash "$kit/bo7-kronos.sh" gptk-status 2>"$status_dep_err")
printf '%s\n' "$gptk_missing_out" | grep -qx 'gptk4=missing'
printf '%s\n' "$gptk_missing_out" | grep -qx 'engine=crossarch'
test ! -s "$status_dep_err"
printf 'stub\n' > "$status_game/KronosLauncher.exe"
mkdir -p "$status_home/cache/gptk4/D3DMetal.framework/Versions/A" \
  "$status_home/cache/gptk4/external" "$status_home/cache/gptk4/wine/x86_64-windows"
printf 'D3DMetal-4.0b4\n' > "$status_home/cache/gptk4/VERSION"
printf 'stub\n' > "$status_home/cache/gptk4/D3DMetal.framework/Versions/A/D3DMetal"
printf 'stub\n' > "$status_home/cache/gptk4/external/libd3dshared.dylib"
printf 'stub\n' > "$status_home/cache/gptk4/wine/x86_64-windows/d3d12.dll"
if SIL_HOME="$status_home" BO7_DIR="$status_game" BO7_OS_VERSION=27.3 BO7_ENGINE=rosetta \
     /bin/bash "$kit/bo7-kronos.sh" launch >"$tmp/bo7-noca.out" 2>&1; then
  echo "FAIL: bo7-kronos.sh launch should fail closed without CrossArchitecture.framework" >&2
  exit 1
fi
grep -Fq 'Ignoring deprecated BO7_ENGINE=rosetta' "$tmp/bo7-noca.out"
grep -Fq 'Black Ops 7 requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture)' "$tmp/bo7-noca.out"
test ! -e "$status_home/prefix-bo7-native"
if SIL_HOME="$status_home" BO7_DIR="$status_game" BO7_OS_VERSION=26.4 \
     /bin/bash "$kit/bo7-kronos.sh" launch >"$tmp/bo7-pre27.out" 2>&1; then
  echo "FAIL: bo7-kronos.sh launch should fail closed on macOS < 27" >&2
  exit 1
fi
grep -Fq 'Black Ops 7 requires macOS 27+ and Apple GPTK 4 (with CrossArchitecture)' "$tmp/bo7-pre27.out"
test ! -e "$status_home/prefix-bo7-native"

# Verify bo7_snapshot_fresh_defaults works under shadowed failing python3 & respects .sil-bo7-native-preset-v5
sed -n '/^bo7_snapshot_fresh_defaults() {/,/^}/p' "$kit/bo7-kronos.sh" > "$tmp/snap.sh"
snap_pfx="$tmp/snap-pfx"
mkdir -p "$snap_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/99"
printf 'VideoMemoryScaleMP@0;59710;7707 = 0.800000\r\n' > "$snap_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/s.1.0.cod25.txt0"
printf 'Volume@0;1;2 = 0.750000\r\n' > "$snap_pfx/drive_c/users/player/AppData/Local/Activision/Call of Duty/players/99/g.cod25.1.0.l.txt0"
PATH="$no_py_bin:$PATH" /bin/bash -eu -c '. "'"$tmp/snap.sh"'"; bo7_snapshot_fresh_defaults "'"$snap_pfx"'"'
grep -Fq '"VideoMemoryScaleMP":"0.800000"' "$snap_pfx/.sil-bo7-initial-v1.json"
grep -Fq '"Volume":"0.750000"' "$snap_pfx/.sil-bo7-initial-v1.json"
rm -f "$snap_pfx/.sil-bo7-initial-v1.json"
touch "$snap_pfx/.sil-bo7-native-preset-v5"
PATH="$no_py_bin:$PATH" /bin/bash -eu -c '. "'"$tmp/snap.sh"'"; bo7_snapshot_fresh_defaults "'"$snap_pfx"'"'
test ! -e "$snap_pfx/.sil-bo7-initial-v1.json"

# Verify BO7 pre-launch Carry-Forward guard & orphan sparse cleanup run cleanly under shadowed failing python3
sed -n '/# Shared pre-launch checks/,/^PERL$/p' "$kit/bo7-kronos.sh" | sed -n "/<<'PERL'/,/^PERL$/p" | sed '1d;$d' > "$tmp/prelaunch.pl"
test -s "$tmp/prelaunch.pl"
pl_game="$tmp/prelaunch-bo7"
mkdir -p "$pl_game/cod25/kronos" "$pl_game/.DepotDownloader"
printf '{"game":{"carryForward":true,"bo6Operators":true,"keep":42}}\n' > "$pl_game/cod25/kronos/settings.json"
printf '{"depots":{"4085097":"8274763178703616603"}}\n' > "$pl_game/.siliconium-bo7-packs.json"
: > "$pl_game/.DepotDownloader/9999999_1111111.manifest"
: > "$pl_game/.DepotDownloader/4085097_8274763178703616603.manifest"
# Create a 0-block sparse file via Perl truncate + a real non-zero file
/usr/bin/perl -e 'open my $f, ">", shift; truncate $f, 16384; close $f' "$pl_game/cod25/orphan.xpak"
printf 'REALDATA' > "$pl_game/cod25/real.xpak"
PATH="$no_py_bin:$PATH" PERL5LIB= PERL5OPT= /usr/bin/perl "$tmp/prelaunch.pl" "$pl_game" > "$tmp/prelaunch.out"
test ! -e "$pl_game/cod25/orphan.xpak"
test -f "$pl_game/cod25/real.xpak"
test ! -e "$pl_game/.DepotDownloader/9999999_1111111.manifest"
test -f "$pl_game/.DepotDownloader/4085097_8274763178703616603.manifest"
grep -Eq '"carryForward"[[:space:]]*:[[:space:]]*false' "$pl_game/cod25/kronos/settings.json"
grep -Eq '"bo6Operators"[[:space:]]*:[[:space:]]*false' "$pl_game/cod25/kronos/settings.json"
grep -Eq '"keep"[[:space:]]*:[[:space:]]*42' "$pl_game/cod25/kronos/settings.json"
echo "PASS BO7 status, VDF login user, fresh snapshot, sparse cleanup, and Carry-Forward guard run cleanly under shadowed failing python3"

# 4. Verify Rosetta + CrossArch D3DMetal/LLVM env defaults (M1-M5+ RTZ/RGB32/NaN/SNM safety triad),
#    .os<build> cache isolation, and Bridgeplay separation.
sed -n '/^bo7_launch_native() {/,/^}/p' "$kit/bo7-kronos.sh" |
  sed -n '/^  local nan_default="0"$/,/^  if \[ "\$fg_mode" != "0" \]/p' | sed '$d' > "$tmp/ros-env.sh"
sed -n '/^bo7_launch_crossarch() {/,/^}/p' "$kit/bo7-kronos.sh" |
  sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  if \[ "\$fg_mode" != "0" \]/p' | sed '$d' > "$tmp/ca-env.sh"
test -s "$tmp/ros-env.sh"
test -s "$tmp/ca-env.sh"

live_os_build=$(/usr/sbin/sysctl -n kern.osversion 2>/dev/null | LC_ALL=C /usr/bin/tr -cd 'A-Za-z0-9' || true)

run_ca_env() {
  local chip=$1 tier=$2
  shift 2
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    chip_gen='"$chip"' gpu_tier='"$tier"' ca_mtl4="${BO7_D3DM_MTL4:-1}" ca_mfx="${BO7_METALFX:-1}" ca_dlss_fg="${BO7_DLSS_FG:-auto}"
    bo7_crossarch_engine=/tmp/eng win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent kit="${TEST_KIT_DIR:-/tmp/kit}"
    f() {
      . "'"$tmp/ca-env.sh"'"
      printf "bc=%s nan=%s,%s snm=%s rgb=%s rtz=%s mlc=%s uat=%s rsc=%s ffn=%s coh=%s sbm=%s rm=%s ov=%s air=%s re=%s hoist=%s cache=%s fg=%s\n" \
        "$D3DM_BOUNDS_CHECK" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" \
        "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" \
        "${D3DM_SUPPORT_RGB32_TYPED_BUFFERS-<unset>}" \
        "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" \
        "${D3DM_MIN_LOD_CLAMP-<unset>}" \
        "${SIL_IR_UNALIGNED_TYPED-<unset>}" \
        "${SIL_IR_REDUCE_SINCOS-<unset>}" \
        "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" \
        "${SIL_IR_COHERENT_MASK-<unset>}" \
        "${SIL_BC_STAGE_MASK-<unset>}" \
        "${SIL_MTLFX_REACTIVE_MODE-<unset>}" \
        "$D3DM_EXE_OVERRIDE" \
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
      printf "bc=%s nan=%s,%s ov=%s air=%s re=%s hoist=%s cache=%s fg=%s\n" \
        "$D3DM_BOUNDS_CHECK" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" \
        "$D3DM_EXE_OVERRIDE" \
        "${AIR_DISCARD_FRAGMENT_NORETURN-<unset>}" \
        "${METALFE_EARLY_REASSOCIATE-<unset>}" \
        "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF-<unset>}" \
        "$DIRHELPER_USER_DIR_SUFFIX" "$fg_mode"
    }
    f
  '
}

gotg_ov_hash=$(printf '%s' 'gotg.exe' | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')
custom_ov_hash=$(printf '%s' 'custom.exe' | /usr/bin/shasum -a 256 | /usr/bin/awk '{print substr($1, 1, 6)}')

# Live kern.osversion is appended by default when BO7_OS_BUILD is unset (CrossArch defaults RGB32=1, RTZ=1, nan=1,1 across M1-M5+; Rosetta defaults gotg.exe).
out=$(run_ca_env 2 1)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1${live_os_build:+.os$live_os_build} fg=0"
out=$(run_ros_env 2 1)
test "$out" = "bc=1 nan=1,1 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.snan1.fnan1.ovgotgexe_${gotg_ov_hash}${live_os_build:+.os$live_os_build} fg=0"

# M2 Pro & M5 Pro (Apple8+): bounds=1, nan=1,1, rgb=1, rtz=1, LLVM unset even if ambient set, BO7_FRAMEGEN=2 ignored in CrossArch
for chip in 2 5; do
  out=$(run_ca_env "$chip" 2 BO7_OS_BUILD=26C62 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1 BO7_FRAMEGEN=2)
  test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62 fg=0"
  out=$(run_ros_env "$chip" 2 BO7_OS_BUILD=26C62 AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1)
  test "$out" = "bc=1 nan=1,1 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.snan1.fnan1.ovgotgexe_${gotg_ov_hash}.os26C62 fg=2"
done

# M1 Pro (Apple7): CrossArch defaults full-stage nan=1,1 + rgb=1 + rtz=1 (snm=<unset>, opt-in via BO7_SAMPLE_NAN_STAGE_MASK); Rosetta keeps legacy nan=0,0
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62)
test "$out" = "bc=1 nan=0,0 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.ovgotgexe_${gotg_ov_hash}.os26C62 fg=0"

# With libdx12-metal4-opt-arm64.dylib present: universal M1-M5+ safety triad (full-stage nan=1,1 with snm=<unset>, rgb=1, rtz=1, sbm=0x100, ffn=1, rm=0, coh=<unset>),
# explicit opt-in overrides, and clean opt-outs.
mock_m4_kit="$tmp/mock-m4-kit"
mkdir -p "$mock_m4_kit/payload/dx12"
ln -s "$kit/tools" "$mock_m4_kit/tools"
: > "$mock_m4_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
for chip in 1 2 3 4 5; do
  out=$(run_ca_env "$chip" 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62)
  test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62 fg=0"
done
# RTZ overrides: BO7_D3DM_FORCE_RTZ_TEXWRITE=0, D3DM_FORCE_RTZ_TEXWRITE=0, precedence, and off/unset
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_D3DM_FORCE_RTZ_TEXWRITE=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=0 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz0.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 D3DM_FORCE_RTZ_TEXWRITE=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=0 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz0.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_D3DM_FORCE_RTZ_TEXWRITE=0 D3DM_FORCE_RTZ_TEXWRITE=1)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=0 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz0.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_D3DM_FORCE_RTZ_TEXWRITE=off D3DM_FORCE_RTZ_TEXWRITE=1)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=<unset> mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.ffn1.os26C62 fg=0"
# SNM explicit overrides & clean opt-outs (M1 off, M5 explicit opt-in, symbolic mask, decimal vs hex, nan=0 keeps snm unset)
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_SAMPLE_NAN_STAGE_MASK=off SIL_SAMPLE_NAN_STAGE_MASK=0x100)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_SAMPLE_NAN_STAGE_MASK=compute,fragment)
test "$out" = "bc=1 nan=1,1 snm=compute,fragment rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.snm104.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 5 2 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_SAMPLE_NAN_STAGE_MASK=0x100)
test "$out" = "bc=1 nan=1,1 snm=0x100 rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.snm100.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 SIL_SAMPLE_NAN_STAGE_MASK=100)
test "$out" = "bc=1 nan=1,1 snm=100 rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.snm064.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=0)
test "$out" = "bc=1 nan=0,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.fnan1.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=1 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=1,0 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 D3DM_MIN_LOD_CLAMP=0 SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=0 uat=0 rsc=0 ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.mlc0.uat0.rsc0.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_IR_FLUSH_FRAG_NAN=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=0 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn0.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_IR_FLUSH_FRAG_NAN=off)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 D3DM_LOD_BIAS=0 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COMPAT_CLEAR_MASK=0x200)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=0x100 rm=0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ldb0.ftu0.ffn1.cm200.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_BC_STAGE_MASK="cs,fs" BO7_MTLFX_REACTIVE_MODE=1)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=cs,fs rm=1 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm104.snan1.fnan1.rgb1.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_STAGE_BC=0 BO7_MTLFX_REACTIVE_MODE=off BO7_D3DM_RGB32_TYPED_BUFFERS=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=0 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=1 coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb0.rtz1.ffn1.os26C62 fg=0"
out=$(run_ca_env 1 1 TEST_KIT_DIR="$mock_m4_kit" BO7_OS_BUILD=26C62 BO7_METAL4_OPT=0 BO7_SAMPLE_NAN_STAGE_MASK=0x104 SIL_SAMPLE_NAN_STAGE_MASK=0x104)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62 fg=0"

# Explicit NaN/Inf overrides (including asymmetric 1,0 vs 0,1 split) and OS build sanitization work in both paths.
out=$(run_ca_env 2 1 BO7_OS_BUILD="26C-62 / !@#" BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=0,0 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 2 1 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=1 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=1,0 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 2 1 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=1)
test "$out" = "bc=1 nan=0,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.fnan1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ros_env 2 1 BO7_OS_BUILD="" BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=0,0 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.ovgotgexe_${gotg_ov_hash} fg=0"
out=$(run_ros_env 2 1 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=1 BO7_D3DM_FLUSH_POS_INF_TO_NAN=0)
test "$out" = "bc=1 nan=1,0 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.snan1.ovgotgexe_${gotg_ov_hash}.os26C62 fg=0"
out=$(run_ros_env 2 1 BO7_OS_BUILD=26C62 BO7_D3DM_SAMPLE_NAN_TO_ZERO=0 BO7_D3DM_FLUSH_POS_INF_TO_NAN=1)
test "$out" = "bc=1 nan=0,1 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.fnan1.ovgotgexe_${gotg_ov_hash}.os26C62 fg=0"

# Explicit opt-in for LLVM/Bridgeplay/RGB32 isolates cache (distinct .hoist1 vs .reassoc1 vs .air1)
out=$(run_ca_env 5 2 BO7_OS_BUILD=26C62 BO7_AGX3_HOIST=1 BO7_CROSSARCH_BRIDGEPLAY=2)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=1 cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.hoist1.rgb1.rtz1.os26C62 fg=2"
out=$(run_ca_env 5 2 BO7_OS_BUILD=26C62 BO7_METALFE_REASSOCIATE=1)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=1 hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.reassoc1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_RGB32_TYPED_BUFFERS=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=0 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb0.rtz1.os26C62 fg=0"
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62 D3DM_SUPPORT_RGB32_TYPED_BUFFERS=0)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=0 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb0.rtz1.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62 D3DM_SUPPORT_RGB32_TYPED_BUFFERS=0)
test "$out" = "bc=1 nan=0,0 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.ovgotgexe_${gotg_ov_hash}.rgb0.os26C62 fg=0"

# M10: position invariance (.pi1) and D3DMetal executable profile (.ov<tag>_<hash>) never collide in Rosetta or CrossArch
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=1)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.pi1.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_EXE_OVERRIDE=gotg.exe)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.ovgotgexe_${gotg_ov_hash}.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=1 BO7_D3DM_EXE_OVERRIDE=gotg.exe)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.pi1.ovgotgexe_${gotg_ov_hash}.rgb1.rtz1.os26C62 fg=0"
out=$(run_ca_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_EXE_OVERRIDE=custom.exe)
test "$out" = "bc=1 nan=1,1 snm=<unset> rgb=1 rtz=1 mlc=<unset> uat=<unset> rsc=<unset> ffn=<unset> coh=<unset> sbm=<unset> rm=<unset> ov=custom.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.ovcustomexe_${custom_ov_hash}.rgb1.rtz1.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=1)
test "$out" = "bc=1 nan=0,0 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.pi1.ovgotgexe_${gotg_ov_hash}.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62 BO7_IR_FLUSH_FRAG_NAN=0)
test "$out" = "bc=1 nan=0,0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_EXE_OVERRIDE=KronosBO7-native-poc)
test "$out" = "bc=1 nan=0,0 ov=KronosBO7-native-poc air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_POSITION_INVARIANCE=1 BO7_D3DM_EXE_OVERRIDE=gotg.exe)
test "$out" = "bc=1 nan=0,0 ov=gotg.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.pi1.ovgotgexe_${gotg_ov_hash}.os26C62 fg=0"
out=$(run_ros_env 1 1 BO7_OS_BUILD=26C62 BO7_D3DM_EXE_OVERRIDE=custom.exe)
test "$out" = "bc=1 nan=0,0 ov=custom.exe air=<unset> re=<unset> hoist=<unset> cache=io.siliconium.bo7.rosetta.mtl1.bc1.ovcustomexe_${custom_ov_hash}.os26C62 fg=0"

# Verify CrossArch WINE_METAL_MAX_DRAWABLES defaults to 3 on >=16 GB Macs (prevents
# Direct Scanout + Metal 4 Frame Generation stalls) and 2 on <=12 GB Macs when FG is off.
run_ca_drawables() {
  local mem=$1 tier=$2
  shift 2
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    chip_gen=1 mem_gb='"$mem"' gpu_tier='"$tier"' ca_mtl4="${BO7_D3DM_MTL4:-1}" ca_mfx="${BO7_METALFX:-1}" ca_dlss_fg="${BO7_DLSS_FG:-auto}"
    bo7_crossarch_engine=/tmp/eng win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent kit=/tmp/kit
    f() {
      . "'"$tmp/ca-env.sh"'"
      printf "%s\n" "$WINE_METAL_MAX_DRAWABLES"
    }
    f
  '
}
test "$(run_ca_drawables 16 1)" = "3"
test "$(run_ca_drawables 24 2)" = "3"
test "$(run_ca_drawables 8 1)" = "2"
test "$(run_ca_drawables 12 1)" = "2"
test "$(run_ca_drawables 8 1 BO7_DLSS_FG=1)" = "3"
test "$(run_ca_drawables 16 1 BO7_MAX_DRAWABLES=2)" = "2"

# Verify Hook 5 universal SIL_VRAM_BUDGET_MB scaling across 8..64 GB Macs, overrides,
# precedence, fail-closed opt-outs, and zero shader-cache suffix drift.
run_ca_vram() {
  local mem=$1
  shift 1
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    chip_gen=1 mem_gb='"$mem"' gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto
    bo7_crossarch_engine=/tmp/eng win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent
    kit="${TEST_KIT_DIR:-'"$mock_m4_kit"'}"
    f() {
      . "'"$tmp/ca-env.sh"'"
      printf "vram=%s cache=%s\n" "${SIL_VRAM_BUDGET_MB-<unset>}" "$DIRHELPER_USER_DIR_SUFFIX"
    }
    f
  '
}
for spec in \
  "8:3584" "12:3584" "16:6144" "18:8192" "20:8192" "24:<unset>" "32:<unset>" "64:<unset>"; do
  IFS=: read -r ram want <<< "$spec"
  out=$(run_ca_vram "$ram" BO7_OS_BUILD=26C62)
  test "$out" = "vram=${want} cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
done
for off_val in 0 off OFF 1024 999999 abc; do
  test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 BO7_VRAM_BUDGET_MB="$off_val")" = \
    "vram=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
done
test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 SIL_VRAM_BUDGET_MB=0)" = \
  "vram=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 BO7_VRAM_BUDGET_MB=5120 SIL_VRAM_BUDGET_MB=4096)" = \
  "vram=5120 cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
test "$(run_ca_vram 32 BO7_OS_BUILD=26C62 BO7_VRAM_BUDGET_MB=5120)" = \
  "vram=5120 cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 SIL_VRAM_BUDGET_MB=4096)" = \
  "vram=4096 cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 BO7_METAL4_OPT=0)" = \
  "vram=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62"
test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 SIL_METAL4_OPT=0)" = \
  "vram=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62"
test "$(run_ca_vram 16 BO7_OS_BUILD=26C62 TEST_KIT_DIR="$tmp/no-m4-kit")" = \
  "vram=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62"
echo "PASS BO7 Rosetta + CrossArch D3DMetal safety triad (M1-M5+ RTZ=1, RGB32=1, full-stage nan=1,1, opt-in snm unset), >=16GB 3-drawable FG safety, Hook 5 VRAM scaling (8..64GB), .os<build> cache isolation, and Bridgeplay separation"

# 4b. Verify bo7_sync_shadercache rotates ONLY stale ppsod.dat -> ppsod.dat.sil-prev while
#     NEVER touching shipped *.psolib files, handles Metal 4 empty/incomplete/newer caches,
#     opt-outs, Metal 3 non-false-positive, and symlink safety.
sed -n '/^bo7_sync_shadercache() {/,/^}$/p' "$kit/bo7-kronos.sh" > "$tmp/bo7-sync-sc.sh"
test -s "$tmp/bo7-sync-sc.sh"
/bin/bash -eu -c '
  tmp="'"$tmp"'"
  croot="$tmp/bo7-darwin-cache"
  cod25="$tmp/bo7-game/cod25"
  sc="$cod25/shadercache"
  sc_log="$tmp/bo7-sync-sc.log"
  mkdir -p "$croot" "$sc"
  : > "$sc_log"
  printf "PSL\0A" > "$sc/cod25_mp.psolib"
  printf "PSL\0B" > "$sc/cod25_zm.psolib"
  printf "ppso-v1" > "$sc/ppsod.dat"
  step() { :; }
  . "'"$tmp/bo7-sync-sc.sh"'"

  mtl_dir_a="$croot/io.siliconium.bo7.crossarch.tagA/d3dm/cod25-cod.exe/shaders.cache/MTLGPUFamilyApple9"
  mkdir -p "$mtl_dir_a"
  /bin/dd if=/dev/zero of="$mtl_dir_a/stage_cache.bin" bs=1024 count=1100 2>/dev/null
  touch -t 202501010000 "$mtl_dir_a/version.bin"

  # 1. Healthy Metal 4 cache on first run stamps suffix and keeps ppsod.dat + *.psolib intact.
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagA" bo7_sync_shadercache "$cod25" "$sc_log"
  test -f "$sc/ppsod.dat" && test ! -e "$sc/ppsod.dat.sil-prev"
  test -f "$sc/cod25_mp.psolib" && test -f "$sc/cod25_zm.psolib"
  test "$(cat "$sc/.sil-metal-cache-suffix")" = "io.siliconium.bo7.crossarch.tagA"

  # 2. Same suffix keeps ppsod.dat intact.
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagA" bo7_sync_shadercache "$cod25" "$sc_log"
  test -f "$sc/ppsod.dat" && test ! -e "$sc/ppsod.dat.sil-prev"

  # 3. BO7_SYNC_SHADERCACHE=0 and SIL_SYNC_SHADERCACHE=0 opt-outs keep ppsod.dat intact across tag change.
  BO7_SYNC_SHADERCACHE=0 SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test -f "$sc/ppsod.dat" && test ! -e "$sc/ppsod.dat.sil-prev"
  SIL_SYNC_SHADERCACHE=0 SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test -f "$sc/ppsod.dat" && test ! -e "$sc/ppsod.dat.sil-prev"

  # 4. Suffix change rotates ONLY ppsod.dat -> ppsod.dat.sil-prev while preserving shipped *.psolib.
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test ! -e "$sc/ppsod.dat"
  test "$(cat "$sc/ppsod.dat.sil-prev")" = "ppso-v1"
  test -f "$sc/cod25_mp.psolib" && test -f "$sc/cod25_zm.psolib"
  test "$(cat "$sc/.sil-metal-cache-suffix")" = "io.siliconium.bo7.crossarch.tagB"
  grep -Fq "stashed stale ppsod.dat in ppsod.dat.sil-prev (preserved *.psolib)" "$sc_log"

  # 5. Missing Metal 4 stage_cache.bin on same suffix rotates ppsod.dat and preserves *.psolib.
  printf "ppso-v2" > "$sc/ppsod.dat"
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test ! -e "$sc/ppsod.dat"
  test "$(cat "$sc/ppsod.dat.sil-prev")" = "ppso-v2"
  test -f "$sc/cod25_mp.psolib" && test -f "$sc/cod25_zm.psolib"

  # 6. Incomplete (<1 MiB) stage_cache.bin rotates ppsod.dat and preserves *.psolib.
  mtl_dir_b="$croot/io.siliconium.bo7.crossarch.tagB/d3dm/cod25-cod.exe/shaders.cache/MTLGPUFamilyApple7"
  mkdir -p "$mtl_dir_b"
  printf "tiny" > "$mtl_dir_b/stage_cache.bin"
  printf "ppso-v3" > "$sc/ppsod.dat"
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test ! -e "$sc/ppsod.dat"
  test "$(cat "$sc/ppsod.dat.sil-prev")" = "ppso-v3"
  test -f "$sc/cod25_mp.psolib" && test -f "$sc/cod25_zm.psolib"

  # 7. Metal 3 (D3DM_MTL4=0) with same suffix and empty Metal 4 cache does NOT false-positive rotate.
  rm -f "$sc/ppsod.dat.sil-prev" "$mtl_dir_b/stage_cache.bin"
  printf "ppso-m3" > "$sc/ppsod.dat"
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=0 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test -f "$sc/ppsod.dat" && test ! -e "$sc/ppsod.dat.sil-prev"

  # 8. version.bin newer than ppsod.dat rotates ppsod.dat and preserves *.psolib.
  /bin/dd if=/dev/zero of="$mtl_dir_b/stage_cache.bin" bs=1024 count=1100 2>/dev/null
  touch -t 202501010000 "$sc/ppsod.dat"
  touch -t 202601010000 "$mtl_dir_b/version.bin"
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagB" bo7_sync_shadercache "$cod25" "$sc_log"
  test ! -e "$sc/ppsod.dat"
  test "$(cat "$sc/ppsod.dat.sil-prev")" = "ppso-m3"
  test -f "$sc/cod25_mp.psolib" && test -f "$sc/cod25_zm.psolib"

  # 9. Symlinked ppsod.dat fails closed without mutating target.
  printf "ext-secret" > "$tmp/ext-ppsod.dat"
  ln -s "$tmp/ext-ppsod.dat" "$sc/ppsod.dat"
  SIL_DARWIN_CACHE_DIR="$croot" D3DM_MTL4=1 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.tagC" bo7_sync_shadercache "$cod25" "$sc_log"
  test -L "$sc/ppsod.dat" && test "$(cat "$tmp/ext-ppsod.dat")" = "ext-secret"
'
echo "PASS BO7 bo7_sync_shadercache rotates stale ppsod.dat -> ppsod.dat.sil-prev while preserving *.psolib (healthy, tag-change, empty/incomplete/recreated Metal 4 cache, opt-outs, Metal 3, symlink-safe)"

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
printf '%s\n' "$ca_body" | grep -Fq 'bo7_sync_shadercache "$cod25_root" "$bo7_log"'
printf '%s\n' "$ca_body" | grep -Fq 'snm=${SIL_SAMPLE_NAN_STAGE_MASK:-off} rgb32=${D3DM_SUPPORT_RGB32_TYPED_BUFFERS:-1} rtz=${D3DM_FORCE_RTZ_TEXWRITE:-def}'
# Verify dm_watch_pid & launcher wait-loop use zero-fork kill -0 steady-state monitoring (no 0.3s ps|awk storm)
printf '%s\n' "$ca_body" | grep -Fq 'kill -0 "$_live_pid"'
printf '%s\n' "$ca_body" | grep -Fq 'kill -0 "$_live_cod"'
# Verify bo7_service_ready skips sc config when already RUNNING (keeps binPath refresh when stopped)
sed -n '/^bo7_sc_run() {/,/^bo7_pre_metal_ca_abort() {/p' "$kit/bo7-kronos.sh" | sed '$d' > "$tmp/bo7-sc.sh"
/bin/bash -eu -c '
  bo7_logs="'"$tmp"'"
  . "'"$tmp/bo7-sc.sh"'"
  sc_log="'"$tmp"'/sc-calls.log"
  : > "$sc_log"
  fake_wine="'"$tmp"'/fake-sc-wine"
  cat > "$fake_wine" <<'\''EOF'\''
#!/bin/bash
printf "%s\n" "$*" >> "'"$tmp"'/sc-calls.log"
if [ "${1:-}" = "sc" ] && [ "${2:-}" = "query" ]; then
  if [ "${SC_STATE:-RUNNING}" = "RUNNING" ]; then
    echo "STATE : 4 RUNNING"
    exit 0
  elif [ "${SC_STATE:-}" = "STOPPED" ]; then
    echo "STATE : 1 STOPPED"
    exit 0
  fi
  exit 1060
fi
if [ "${1:-}" = "sc" ] && [ "${2:-}" = "start" ]; then
  echo "STATE : 4 RUNNING"
  exit 0
fi
exit 0
EOF
  chmod +x "$fake_wine"
  SC_STATE=RUNNING bo7_service_ready "$fake_wine" lumen_randgrid_sat "Z:\\bo7\\Randgrid.sys"
  test "$(wc -l < "$sc_log" | tr -d " ")" -eq 1
  grep -Fq "sc query lumen_randgrid_sat" "$sc_log"
  : > "$sc_log"
  SC_STATE=STOPPED bo7_service_ready "$fake_wine" lumen_randgrid_sat "Z:\\bo7\\Randgrid.sys"
  grep -Fq "sc config lumen_randgrid_sat binPath=" "$sc_log"
  grep -Fq "sc start lumen_randgrid_sat" "$sc_log"
'
echo "PASS BO7 CrossArch clean wineboot --init + msync shim on regedit/launch, service self-heal, zero-fork kill -0 watcher, bo7_service_ready, GPTK 4 DLL engine sig, MetalFX guard, and 4.0b4+ warning"

# 6. H6 follow-up: Verify BO7 DepotDownloader prep is consolidated onto kit/tools/depotdownloader.sh
#    (pinned SHA-256 verification on every reuse, HTTPS-only redirects, zero recursive/unverified
#    quarantine removal, and inherited SIL_DEPOTDOWNLOADER_TEST_BIN ignored).
grep -Fq '. "$kit/tools/depotdownloader.sh"' "$kit/bo7-kronos.sh"
if grep -Fq 'xattr -dr com.apple.quarantine "$bo7_dd_dir"' "$kit/bo7-kronos.sh"; then
  echo "FAIL: bo7-kronos.sh still recursively strips quarantine from bo7_dd_dir" >&2
  exit 1
fi
dd_home="$tmp/bo7-dd-home"
mkdir -p "$dd_home/cache/bo7-depotdownloader" "$dd_home/cache/depotdownloader" "$dd_home/fakebin"
printf '#!/bin/bash\nexit 0\n' > "$dd_home/cache/bo7-depotdownloader/DepotDownloader"
chmod 755 "$dd_home/cache/bo7-depotdownloader/DepotDownloader"
printf '#!/bin/bash\nexit 0\n' > "$dd_home/cache/depotdownloader/DepotDownloader"
chmod 755 "$dd_home/cache/depotdownloader/DepotDownloader"
# Tampered cached binaries AND inherited SIL_DEPOTDOWNLOADER_TEST_BIN must all report depot_downloader=missing
st_tampered=$(SIL_HOME="$dd_home" SIL_DEPOTDOWNLOADER_TEST_BIN="$dd_home/cache/depotdownloader/DepotDownloader" \
  /bin/bash "$kit/bo7-kronos.sh" status)
printf '%s\n' "$st_tampered" | grep -qx 'depot_downloader=missing'

sed -n '/^bo7_ensure_depotdownloader() {/,/^}/p' "$kit/bo7-kronos.sh" > "$tmp/bo7-dd-fn.sh"
test -s "$tmp/bo7-dd-fn.sh"
/bin/bash -eu -c '
  kit="'"$kit"'"
  home="'"$dd_home"'"
  bo7_dd_dir="$home/cache/bo7-depotdownloader"
  bo7_dd_bin=""
  bo7_dd_xdg="$bo7_dd_dir/xdg-data"
  step() { :; }
  die() { printf "ERROR: %s\n" "$*" >&2; exit 1; }
  . "$kit/tools/depotdownloader.sh"
  . "'"$tmp/bo7-dd-fn.sh"'"

  # 1. Tampered cache + inherited SIL_DEPOTDOWNLOADER_TEST_BIN must NOT be accepted;
  #    must attempt HTTPS-only download (--proto =https --proto-redir =https) after removing tampered cache.
  curl_args_log="'"$tmp"'/bo7-curl-args.log"
  cat > "$home/fakebin/curl" <<EOF
#!/bin/bash
printf "%s\n" "\$*" > "$curl_args_log"
exit 22
EOF
  chmod +x "$home/fakebin/curl"
  if ( PATH="$home/fakebin:$PATH" SIL_DEPOTDOWNLOADER_TEST_BIN="$bo7_dd_dir/DepotDownloader" bo7_ensure_depotdownloader ) >/dev/null 2>&1; then
    echo "FAIL: bo7_ensure_depotdownloader accepted tampered cache or SIL_DEPOTDOWNLOADER_TEST_BIN" >&2
    exit 1
  fi
  test ! -e "$home/cache/depotdownloader/DepotDownloader"
  grep -Fq -- "--proto =https" "$curl_args_log"
  grep -Fq -- "--proto-redir =https" "$curl_args_log"

  # 2. Legacy verified arm64 BO7 binary migrates cleanly into shared verified cache
  stub_sha=$(/usr/bin/shasum -a 256 "$bo7_dd_dir/DepotDownloader" | awk "{print \$1}")
  SIL_DD_ARM64_BIN_SHA256="$stub_sha" bo7_ensure_depotdownloader
  test "$bo7_dd_bin" = "$home/cache/depotdownloader/DepotDownloader"
  test -x "$bo7_dd_bin"
  test -d "$bo7_dd_xdg"
'
echo "PASS BO7 DepotDownloader consolidated onto verified depotdownloader.sh (SHA-256 reuse, HTTPS-only redirects, zero unverified quarantine removal, test-bin isolated)"

# 7. User-supplied KronosLauncher.exe (never bundled in Siliconium):
#    - kit/payload/bo7/KronosLauncher.exe must never exist
#    - launch fails fast before Wine/GPTK when missing (even if a fake file exists in kit/payload/bo7)
#    - status reports kronos_launcher=missing|installed cleanly without python3
#    - symlinked KronosLauncher.exe in game dir is rejected
#    - shared $SIL_HOME/kronos/KronosLauncher.exe drop-in is discovered cleanly
test ! -e "$kit/payload/bo7/KronosLauncher.exe"
test ! -L "$kit/payload/bo7/KronosLauncher.exe"
k_kit="$tmp/kronos-kit"
mkdir -p "$k_kit/tools" "$k_kit/payload/bo7"
cp "$kit/bo7-kronos.sh" "$k_kit/"
cp "$kit/tools/migrate.sh" "$kit/tools/dx12-common.sh" "$kit/tools/dx12-display.sh" \
   "$kit/tools/crossarch-engine.sh" "$kit/tools/dl-progress.sh" "$kit/tools/depotdownloader.sh" "$k_kit/tools/"
[ -f "$kit/tools/crossarch-controllers.sh" ] && cp "$kit/tools/crossarch-controllers.sh" "$k_kit/tools/"
chmod +x "$k_kit/bo7-kronos.sh"
printf 'fake-bundled-kronos' > "$k_kit/payload/bo7/KronosLauncher.exe"
k_home="$tmp/kronos-home"
k_game="$tmp/kronos-bo7"
mkdir -p "$k_home" "$k_game/cod25"
printf 'cod25' > "$k_game/cod25/cod25-cod.exe"
st_k_miss=$(PATH="$no_py_bin:$PATH" SIL_HOME="$k_home" BO7_DIR="$k_game" /bin/bash "$k_kit/bo7-kronos.sh" status)
printf '%s\n' "$st_k_miss" | grep -qx 'kronos_launcher=missing'
if SIL_HOME="$k_home" BO7_DIR="$k_game" BO7_OS_VERSION=27.3 /bin/bash "$k_kit/bo7-kronos.sh" launch >"$tmp/bo7-k-miss.out" 2>&1; then
  echo "FAIL: bo7-kronos.sh launch should fail when user-supplied KronosLauncher.exe is missing (must ignore kit/payload/bo7)" >&2
  exit 1
fi
grep -Fq "KronosLauncher.exe is not installed yet" "$tmp/bo7-k-miss.out"
grep -Fq "Kronos Discord server" "$tmp/bo7-k-miss.out"
grep -Fq "https://discord.gg/4hpEXFqvNR" "$tmp/bo7-k-miss.out"
grep -Fq "Siliconium/kronos/KronosLauncher.exe" "$tmp/bo7-k-miss.out"
test ! -e "$k_game/KronosLauncher.exe"
# Symlinked KronosLauncher.exe in game dir must be rejected
printf 'external' > "$tmp/ext-kronos.exe"
ln -s "$tmp/ext-kronos.exe" "$k_game/kronoslauncher.exe"
if SIL_HOME="$k_home" BO7_DIR="$k_game" BO7_OS_VERSION=27.3 /bin/bash "$k_kit/bo7-kronos.sh" launch >"$tmp/bo7-k-sym.out" 2>&1; then
  echo "FAIL: symlinked KronosLauncher.exe in game dir must be rejected" >&2
  exit 1
fi
grep -Fq "Refusing to overwrite symlinked KronosLauncher.exe" "$tmp/bo7-k-sym.out"
rm -f "$k_game/kronoslauncher.exe"
# Shared drop-in $SIL_HOME/kronos/KronosLauncher.exe is detected cleanly by status (zero python3)
mkdir -p "$k_home/kronos"
printf 'user-kronos-shared' > "$k_home/kronos/KronosLauncher.exe"
st_k_shared=$(PATH="$no_py_bin:$PATH" SIL_HOME="$k_home" BO7_DIR="$k_game" /bin/bash "$k_kit/bo7-kronos.sh" status)
printf '%s\n' "$st_k_shared" | grep -qx 'kronos_launcher=installed'
printf '%s\n' "$st_k_shared" | grep -qx "kronos_launcher_path=$k_home/kronos/KronosLauncher.exe"
# Game-folder placement takes precedence over shared drop-in
printf 'user-kronos-local' > "$k_game/KronosLauncher.exe"
st_k_local=$(PATH="$no_py_bin:$PATH" SIL_HOME="$k_home" BO7_DIR="$k_game" /bin/bash "$k_kit/bo7-kronos.sh" status)
printf '%s\n' "$st_k_local" | grep -qx 'kronos_launcher=installed'
printf '%s\n' "$st_k_local" | grep -qx "kronos_launcher_path=$k_game/KronosLauncher.exe"
echo "PASS BO7 requires user-supplied KronosLauncher.exe (zero bundled payload, Discord guidance, symlink guard, shared drop-in)"

# 8. Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & arm64 LC_UUID preflight + DYLD injection
sed -n '/^bo7_launch_crossarch() {/,/^}/p' "$kit/bo7-kronos.sh" |
  sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  unset DYLD_INSERT_LIBRARIES$/p' |
  sed '$d' > "$tmp/bo7-ca-dyld-env.sh"
test -s "$tmp/bo7-ca-dyld-env.sh"

/usr/bin/perl -e '
  use File::Path qw(make_path);
  sub mkfat {
    my ($p, $x86, $arm, $aoff, $asz) = @_;
    $aoff //= 128; $asz //= 56;
    (my $d = $p) =~ s{/[^/]+$}{};
    make_path($d);
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("NN", 0xCAFEBABE, 2);
    print $fh pack("NNNNN", 0x01000007, 3, 64, 56, 3);
    print $fh pack("NNNNN", 0x0100000C, 0, $aoff, $asz, 3);
    print $fh ("\0" x 16);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x01000007, 3, 6, 1, 24, 0, 0, 0x1B, 24, $x86);
    print $fh ("\0" x 8);
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  }
  sub mkthin {
    my ($p, $arm) = @_;
    (my $d = $p) =~ s{/[^/]+$}{};
    make_path($d);
    open my $fh, ">", $p or die $!;
    binmode $fh;
    print $fh pack("VVVVVVVV VV H32", 0xFEEDFACF, 0x0100000C, 0, 6, 1, 24, 0, 0, 0x1B, 24, $arm);
    close $fh;
  }
  mkfat("$ARGV[0]/bo7-eng-ok/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "FB83BFE5000000000000000000000000", "2C8A7377716C33F79B43A553F437692A");
  mkthin("$ARGV[0]/bo7-eng-thin/lib/external/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib",
         "2C8A7377716C33F79B43A553F437692A");
  mkfat("$ARGV[0]/bo7-eng-bad/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "2C8A7377716C33F79B43A553F437692A", "DEADBEEF000040008000000000000001");
  mkfat("$ARGV[0]/bo7-eng-oob/lib/external/D3DMetal.framework/Resources/libmetalirconverter.dylib",
        "FB83BFE5000000000000000000000000", "2C8A7377716C33F79B43A553F437692A", 128, 9999);
' "$tmp"

run_bo7_hooks() {
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    chip_gen=1 mem_gb=16 gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto
    bo7_crossarch_engine="${TEST_ENG:-'"$tmp/bo7-eng-ok"'}"
    win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent
    kit="${TEST_KIT_DIR:-'"$mock_m4_kit"'}"
    sil_dx12_apply_maxfps() { :; }
    f() {
      . "'"$tmp/bo7-ca-dyld-env.sh"'"
      local has_m4=0
      case ":${bo7_ca_dyld}:" in *":${m4_opt_dylib}:"*) has_m4=1 ;; esac
      printf "cap=%s eft=%s m4=%s rtz=%s nan=%s,%s snm=%s ffn=%s cache=%s\n" \
        "${SIL_CAP_FIX-<unset>}" "${SIL_EFT_W3D_FIX-<unset>}" "$has_m4" \
        "${D3DM_FORCE_RTZ_TEXWRITE-<unset>}" "$D3DM_SAMPLE_NAN_TO_ZERO" "$D3DM_FLUSH_POS_INF_TO_NAN" \
        "${SIL_SAMPLE_NAN_STAGE_MASK-<unset>}" "${SIL_IR_FLUSH_FRAG_NAN-<unset>}" "$DIRHELPER_USER_DIR_SUFFIX"
    }
    f
  '
}
# Matching FAT32 & thin arm64 UUID -> cap=1, eft=1, .eft1, m4_opt_dylib injected, RTZ/NaN/FFN untouched
for good_e in "$tmp/bo7-eng-ok" "$tmp/bo7-eng-thin"; do
  out=$(run_bo7_hooks BO7_OS_BUILD=26C62 TEST_ENG="$good_e")
  test "$out" = "cap=1 eft=1 m4=1 rtz=1 nan=1,1 snm=<unset> ffn=1 cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.eft1.os26C62"
done
# BO7_METAL4_OPT=0 and SIL_METAL4_OPT=0 keep cap=1, eft=1, .eft1, and inject libdx12-metal4-opt-arm64.dylib
for opt0 in BO7_METAL4_OPT=0 SIL_METAL4_OPT=0; do
  out=$(run_bo7_hooks BO7_OS_BUILD=26C62 "$opt0")
  test "$out" = "cap=1 eft=1 m4=1 rtz=1 nan=1,1 snm=<unset> ffn=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.eft1.os26C62"
done
# Disabling M4 opt + CAP_FIX + EFT_W3D_FIX omits libdx12-metal4-opt-arm64.dylib completely
out=$(run_bo7_hooks BO7_OS_BUILD=26C62 BO7_METAL4_OPT=0 BO7_CAP_FIX=0 BO7_EFT_W3D_FIX=0)
test "$out" = "cap=0 eft=0 m4=0 rtz=1 nan=1,1 snm=<unset> ffn=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62"
# Mismatched / malformed / missing UUID fails closed to eft=0, NO .eft1 (even with BO7_EFT_W3D_FIX=1)
for bad_e in "$tmp/bo7-eng-bad" "$tmp/bo7-eng-oob" "$tmp/bo7-eng-missing"; do
  out=$(run_bo7_hooks BO7_OS_BUILD=26C62 TEST_ENG="$bad_e" BO7_EFT_W3D_FIX=1 SIL_EFT_W3D_FIX=1)
  test "$out" = "cap=1 eft=0 m4=1 rtz=1 nan=1,1 snm=<unset> ffn=1 cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.os26C62"
done
# Missing dylib fails closed to cap=0, eft=0, m4=0, NO .eft1
out=$(run_bo7_hooks BO7_OS_BUILD=26C62 TEST_KIT_DIR="$tmp/no-m4-kit")
test "$out" = "cap=0 eft=0 m4=0 rtz=1 nan=1,1 snm=<unset> ffn=<unset> cache=io.siliconium.bo7.crossarch.mtl1.bc1.snan1.fnan1.rgb1.rtz1.os26C62"
# Real host GPTK 4.0b4 libmetalirconverter.dylib check if present
host_gptk_fw="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework"
if [ -f "$host_gptk_fw/Versions/A/Resources/libmetalirconverter.dylib" ]; then
  mkdir -p "$tmp/bo7-eng-host/lib/external"
  ln -s "$host_gptk_fw" "$tmp/bo7-eng-host/lib/external/D3DMetal.framework"
  out=$(run_bo7_hooks BO7_OS_BUILD=26C62 TEST_ENG="$tmp/bo7-eng-host")
  test "$out" = "cap=1 eft=1 m4=1 rtz=1 nan=1,1 snm=<unset> ffn=1 cache=io.siliconium.bo7.crossarch.mtl1.bc1.sbm100.snan1.fnan1.rgb1.rtz1.ffn1.eft1.os26C62"
fi
echo "PASS BO7 Hook 7 (SIL_CAP_FIX) + Fix A (SIL_EFT_W3D_FIX + .eft1) & arm64 LC_UUID preflight verified"
