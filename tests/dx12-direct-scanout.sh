#!/usr/bin/env bash
set -euo pipefail

# Verification suite for Siliconium's universal ARM64 CrossArch DX12 Direct
# Scanout guard (kit/tools/dx12-direct-scanout-arm64.m -> libdx12-direct-scanout-arm64.dylib).
# Read-only against repo/host caches; compiles & executes synthetic probes in mktemp.

root="$(cd "$(dirname "$0")/.." && pwd)"
kit="${KIT:-$root/kit}"

src_m="$root/kit/tools/dx12-direct-scanout-arm64.m"
staged_dylib="$kit/payload/dx12/libdx12-direct-scanout-arm64.dylib"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

[ -f "$src_m" ] || fail "missing source: $src_m"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Clean compile with exact build-app.sh flags (-O2 -Wall -Wextra -Werror -fobjc-arc)
built_dylib="$tmp/libdx12-direct-scanout-arm64.dylib"
clang -O2 -Wall -Wextra -Werror -fobjc-arc -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -framework QuartzCore -framework Metal \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libdx12-direct-scanout-arm64.dylib" \
  -o "$built_dylib" "$src_m" || fail "clean arm64 compile failed"
codesign -fs - "$built_dylib" >/dev/null 2>&1

check_binary_gates() {
  local bin="$1"
  lipo -verify_arch arm64 "$bin" || fail "$bin is not arm64"
  [ "$(lipo -archs "$bin")" = "arm64" ] || fail "$bin must be single-arch arm64"
  local got_id
  got_id=$(otool -D "$bin" | tail -n 1)
  [ "$got_id" = "@rpath/libdx12-direct-scanout-arm64.dylib" ] || fail "$bin install_name='$got_id'"
  otool -l "$bin" | grep -q 'minos 15.0' || fail "$bin missing minos 15.0"
  codesign --verify --strict "$bin" 2>/dev/null || fail "$bin failed codesign --verify --strict"
  if strings -a "$bin" | grep -q '/Users/'; then
    fail "$bin leaked /Users/ path string"
  fi
  nm -arch arm64 -gU "$bin" | grep -q ' _sil_dx12_direct_scanout_active$' \
    || fail "$bin missing exported sentinel _sil_dx12_direct_scanout_active"
}

check_binary_gates "$built_dylib"
if [ -f "$staged_dylib" ]; then
  check_binary_gates "$staged_dylib"
  dylib="$staged_dylib"
  pass "binary gates (staged + freshly compiled arm64, minos 15.0, @rpath, strict codesign, zero leaked paths, sentinel)"
else
  dylib="$built_dylib"
  pass "binary gates (freshly compiled arm64, minos 15.0, @rpath, strict codesign, zero leaked paths, sentinel)"
fi

# 2. Build synthetic arm64 CAMetalLayer runtime probe
cat > "$tmp/probe_ds.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <stdio.h>

int main(void) {
    @autoreleasepool {
        int *active_ptr = (int *)dlsym(RTLD_DEFAULT, "sil_dx12_direct_scanout_active");
        int active = active_ptr ? *active_ptr : -1;

        CAMetalLayer *sdr90 = [CAMetalLayer layer];
        sdr90.wantsExtendedDynamicRangeContent = NO;
        sdr90.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        MTLPixelFormat got_sdr90 = sdr90.pixelFormat;

        sdr90.wantsExtendedDynamicRangeContent = YES;
        MTLPixelFormat got_hdr90r = sdr90.pixelFormat;
        sdr90.wantsExtendedDynamicRangeContent = NO;
        MTLPixelFormat got_sdr90a = sdr90.pixelFormat;

        CAMetalLayer *sdr94 = [CAMetalLayer layer];
        sdr94.wantsExtendedDynamicRangeContent = NO;
        sdr94.pixelFormat = MTLPixelFormatBGR10A2Unorm;
        MTLPixelFormat got_sdr94 = sdr94.pixelFormat;
        sdr94.wantsExtendedDynamicRangeContent = YES;
        MTLPixelFormat got_hdr94r = sdr94.pixelFormat;

        CAMetalLayer *sdr81 = [CAMetalLayer layer];
        sdr81.wantsExtendedDynamicRangeContent = NO;
        sdr81.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB;
        MTLPixelFormat got_sdr81 = sdr81.pixelFormat;

        CAMetalLayer *hdr = [CAMetalLayer layer];
        hdr.wantsExtendedDynamicRangeContent = YES;
        hdr.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        MTLPixelFormat got_hdr = hdr.pixelFormat;

        CAMetalLayer *f16 = [CAMetalLayer layer];
        f16.pixelFormat = MTLPixelFormatRGBA16Float;
        MTLPixelFormat got_f16 = f16.pixelFormat;

        printf("DS active=%d sdr90=%lu hdr90r=%lu sdr90a=%lu sdr94=%lu hdr94r=%lu sdr81=%lu hdr=%lu f16=%lu\n",
               active,
               (unsigned long)got_sdr90, (unsigned long)got_hdr90r,
               (unsigned long)got_sdr90a, (unsigned long)got_sdr94,
               (unsigned long)got_hdr94r, (unsigned long)got_sdr81,
               (unsigned long)got_hdr, (unsigned long)got_f16);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$tmp/probe_ds" "$tmp/probe_ds.m"
codesign -fs - "$tmp/probe_ds" >/dev/null 2>&1

run_ds_check() {
  local exe="$1" want_stdout="$2" want_silent_err="$3"
  shift 3
  local out_file="$tmp/out.txt" err_file="$tmp/err.txt"
  (
    for kv in "$@"; do
      export "${kv%%=*}=${kv#*=}"
    done
    DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_ds" "$exe" >"$out_file" 2>"$err_file"
  ) || fail "probe crashed ($exe $*): $(cat "$err_file")"
  local out err
  out=$(cat "$out_file")
  err=$(cat "$err_file")
  echo "$out" | grep -Fq "$want_stdout" \
    || fail "expected '$want_stdout' for $exe ($*), got stdout='$out' stderr='$err'"
  if [ "$want_silent_err" = "silent" ]; then
    [ -z "$err" ] || fail "expected 0-byte stderr for $exe ($*), got: '$err'"
  else
    echo "$err" | grep -Fq '[dx12-ds] armed Direct Scanout guard' \
      || fail "expected arm log for $exe ($*), got stderr='$err'"
  fi
}

WANT_ACTIVE="DS active=1 sdr90=80 hdr90r=90 sdr90a=80 sdr94=80 hdr94r=94 sdr81=81 hdr=90 f16=115"
WANT_NO_BGRA8="DS active=1 sdr90=90 hdr90r=90 sdr90a=90 sdr94=94 hdr94r=94 sdr81=81 hdr=90 f16=115"
WANT_INACTIVE="DS active=0 sdr90=90 hdr90r=90 sdr90a=90 sdr94=94 hdr94r=94 sdr81=81 hdr=90 f16=115"

# 3. All 5 DX12 CrossArch titles activate + promote SDR 90/94->80 while preserving BGRA8Unorm_sRGB (81), HDR & RGBA16Float
for exe in \
  'C:\bo6\sp24\sp24-cod.exe' \
  'C:\bo7\cod25-cod.exe' \
  'C:\cw\BlackOpsColdWar.exe' \
  'C:\mw19\ModernWarfare.exe' \
  'C:\mw4\sp26\sp26-cod.exe'; do
  run_ds_check "$exe" "$WANT_ACTIVE" armed
done
# Custom SIL_DIRECT_SCANOUT_EXE override
run_ds_check 'Z:\custom\MyDX12Game.exe' "$WANT_ACTIVE" armed SIL_DIRECT_SCANOUT_EXE="MyDX12Game.exe"
run_ds_check 'C:\bo6\sp24\sp24-cod.exe' "$WANT_INACTIVE" silent SIL_DIRECT_SCANOUT_EXE="MyDX12Game.exe"
pass "all 5 DX12 titles armed (SDR 90/94->80, sRGB 81 preserved, HDR toggle restore, RGBA16Float untouched)"

# 4. Non-game & helper processes must stay 100% inactive with 0-byte stderr
for helper in \
  wineserver \
  'C:\windows\system32\wineboot.exe' \
  'C:\windows\system32\conhost.exe' \
  'C:\windows\system32\services.exe' \
  'C:\windows\system32\winedevice.exe' \
  'C:\windows\system32\regedit.exe' \
  'C:\windows\system32\sc.exe' \
  'C:\windows\system32\start.exe' \
  start \
  'C:\windows\system32\cmd.exe' \
  cmd \
  'C:\windows\system32\rundll32.exe' \
  rundll32 \
  'C:\windows\system32\tasklist.exe' \
  'C:\windows\system32\winedbg.exe' \
  'C:\windows\system32\msiexec.exe' \
  'C:\windows\system32\winecfg.exe' \
  'C:\windows\system32\winepath.exe' \
  'C:\windows\system32\winemenubuilder.exe' \
  'C:\windows\system32\tabtip.exe' \
  'C:\bo7\ReportCodBug.exe' \
  'C:\bo7\CrashHandler.exe' \
  'C:\bo6\sp24\codCrashHandler.exe' \
  'C:\mwii\sp22\sp22-codCrashHandler.exe' \
  'C:\mwii\CrashLogsGenerator.exe' \
  'C:\bo7\KronosLauncher.exe' \
  'C:\cw\T9ModManager.exe' \
  'C:\mw19\mw19-settings-guard.exe' \
  'C:\mw4\MW4DialogueKeys.exe'; do
  run_ds_check "$helper" "$WANT_INACTIVE" silent
done
# Wrapper invocation: wine start.exe cod25-cod.exe must stay 100% silent (prevents BO7 double-arming)
err_wrap=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_ds" 'C:\windows\system32\start.exe' 'C:\bo7\cod25\cod25-cod.exe' 2>&1 >/dev/null)
test -z "$err_wrap" || fail "start.exe wrapper emitted stderr: $err_wrap"
out_wrap=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_ds" 'C:\windows\system32\start.exe' 'C:\bo7\cod25\cod25-cod.exe' 2>/dev/null)
echo "$out_wrap" | grep -Fq "$WANT_INACTIVE" || fail "start.exe wrapper armed unexpectedly: $out_wrap"
pass "helper/non-game process exclusions (27 helpers + start.exe wrapper verified 0-byte stderr no-op)"

# 4b. Focus-return generation counter, weak-ref + 250 ms post-activation safety, splash-layer guard,
#     CALayer superclass isolation (macOS 27 SwiftUI.ImageLayer regression), and lazy MetalFX swizzle
cat > "$tmp/probe_focus.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <stdio.h>

@interface FakeSwiftUIImageLayer : CALayer
@end
@implementation FakeSwiftUIImageLayer
@end

int main(void) {
    @autoreleasepool {
        _Atomic uint64_t *genp = (_Atomic uint64_t *)dlsym(RTLD_DEFAULT, "sil_ds_focus_return_gen");
        if (!genp) { fprintf(stderr, "missing sil_ds_focus_return_gen\n"); return 2; }
        uint64_t g0 = atomic_load(genp);

        /* Regression: swizzling CAMetalLayer MUST NOT mutate CALayer's superclass IMP
         * (macOS 27 SwiftUI.ImageLayer calls setWantsExtendedDynamicRangeContent: on non-CAMetalLayer). */
        SEL selEDR = @selector(setWantsExtendedDynamicRangeContent:);
        IMP caImp = method_getImplementation(class_getInstanceMethod([CALayer class], selEDR));
        IMP mtlImp = method_getImplementation(class_getInstanceMethod([CAMetalLayer class], selEDR));
        if (!caImp || !mtlImp || caImp == mtlImp) {
            fprintf(stderr, "CALayer superclass IMP mutated (ca=%p mtl=%p)\n", (void *)caImp, (void *)mtlImp);
            return 4;
        }
        CALayer *plain = [CALayer layer];
        [plain setWantsExtendedDynamicRangeContent:YES];
        [plain setWantsExtendedDynamicRangeContent:NO];
        FakeSwiftUIImageLayer *imgLayer = [FakeSwiftUIImageLayer layer];
        [imgLayer setWantsExtendedDynamicRangeContent:YES];
        [imgLayer setWantsExtendedDynamicRangeContent:NO];

        @autoreleasepool {
            CAMetalLayer *big = [CAMetalLayer layer];
            big.pixelFormat = MTLPixelFormatRGB10A2Unorm;
            big.drawableSize = CGSizeMake(1920, 1080);
            CAMetalLayer *splash = [CAMetalLayer layer];
            splash.drawableSize = CGSizeMake(320, 200);
            splash.pixelFormat = MTLPixelFormatRGB10A2Unorm;
            if (big.pixelFormat != MTLPixelFormatBGRA8Unorm || splash.pixelFormat != MTLPixelFormatBGRA8Unorm) {
                fprintf(stderr, "SDR promotion mismatch\n"); return 3;
            }
            /* Re-test non-CAMetalLayer EDR toggle while big CAMetalLayer is tracked */
            [imgLayer setWantsExtendedDynamicRangeContent:YES];
            [imgLayer setWantsExtendedDynamicRangeContent:NO];
        }

        /* Regression (#235): NSWindowWillCloseNotification + dealloc while schedule_enforce_on_main
         * is queued MUST NOT trigger libobjc "Cannot form weak reference to ... NSWindow" abort. */
        [NSApplication sharedApplication];
        @autoreleasepool {
            NSWindow *closingWin = [[NSWindow alloc]
                initWithContentRect:NSMakeRect(0, 0, 1920, 1080)
                          styleMask:NSWindowStyleMaskBorderless
                            backing:NSBackingStoreBuffered
                              defer:NO];
            closingWin.releasedWhenClosed = NO;
            NSView *v = closingWin.contentView;
            CAMetalLayer *ml = [CAMetalLayer layer];
            v.layer = ml;
            v.wantsLayer = YES;
            ml.pixelFormat = MTLPixelFormatRGB10A2Unorm;
            ml.drawableSize = CGSizeMake(1920, 1080); /* queues schedule_enforce_on_main */
            [closingWin close];                        /* posts NSWindowWillCloseNotification */
            ml.drawableSize = CGSizeZero;              /* zero-size teardown must be skipped */
            closingWin = nil;
        }
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];

        /* Optional real MetalFX lazy swizzle check on host macOS */
        void *mfx = dlopen("/System/Library/Frameworks/MetalFX.framework/MetalFX", RTLD_NOW);
        (void)mfx;

        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];
        uint64_t g1 = atomic_load(genp);

        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        uint64_t g2 = atomic_load(genp);

        printf("FOCUS g0=%llu g1=%llu g2=%llu calayer=ok mfx=%d\n",
               (unsigned long long)g0, (unsigned long long)g1, (unsigned long long)g2, mfx ? 1 : 0);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$tmp/probe_focus" "$tmp/probe_focus.m"
codesign -fs - "$tmp/probe_focus" >/dev/null 2>&1

out_foc=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_focus" 'C:\bo7\cod25\cod25-cod.exe' 2>"$tmp/foc.err")
echo "$out_foc" | grep -Fq "FOCUS g0=0 g1=1 g2=2 calayer=ok" || fail "focus-return/CALayer check mismatch: $out_foc"
# Default non-verbose mode must not spam MetalFX lines (only the single arm line)
test "$(wc -l < "$tmp/foc.err" | tr -d ' ')" -eq 1 || fail "unexpected stderr lines without SIL_DIRECT_SCANOUT_LOG=1: $(cat "$tmp/foc.err")"

# With SIL_DIRECT_SCANOUT_LOG=1, verify DidBecomeActive logging & opt-out SIL_DX12_FG_FOCUS_RECOVERY=0
out_foc_log=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_DIRECT_SCANOUT_LOG=1 "$tmp/probe_focus" 'C:\bo7\cod25\cod25-cod.exe' 2>&1)
echo "$out_foc_log" | grep -Fq '[dx12-ds] did-become-active gen=1' || fail "missing did-become-active log: $out_foc_log"
out_foc_off=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_DIRECT_SCANOUT_LOG=1 SIL_DX12_FG_FOCUS_RECOVERY=0 "$tmp/probe_focus" 'C:\bo7\cod25\cod25-cod.exe' 2>&1)
if echo "$out_foc_off" | grep -Fq 'armed MetalFX focus-return history reset'; then
  fail "SIL_DX12_FG_FOCUS_RECOVERY=0 did not disable MetalFX swizzle: $out_foc_off"
fi
# Static guard: neither Direct Scanout source may declare a __weak NSWindow (prevents dealloc weak-ref abort)
if grep -Eq '^[[:space:]]*(static[[:space:]]+)?__weak[[:space:]]+NSWindow' "$root/kit/tools/dx12-direct-scanout-arm64.m" "$root/kit/tools/mw4-direct-scanout-arm64.m"; then
  fail "forbidden __weak NSWindow declaration found in Direct Scanout sources"
fi
pass "sil_ds_focus_return_gen, CALayer isolation, closing-window dealloc safety, and MetalFX opt-out"

# 5. Master & per-title kill switches (0-byte stderr no-op)
run_ds_check 'C:\bo6\sp24\sp24-cod.exe' "$WANT_INACTIVE" silent SIL_DIRECT_SCANOUT=0
run_ds_check 'C:\bo6\sp24\sp24-cod.exe' "$WANT_INACTIVE" silent BO6_DIRECT_SCANOUT=0
run_ds_check 'C:\bo7\cod25-cod.exe' "$WANT_INACTIVE" silent BO7_DIRECT_SCANOUT=0
run_ds_check 'C:\cw\BlackOpsColdWar.exe' "$WANT_INACTIVE" silent COLDWAR_DIRECT_SCANOUT=0
run_ds_check 'C:\mw19\ModernWarfare.exe' "$WANT_INACTIVE" silent MW19_DIRECT_SCANOUT=0
run_ds_check 'C:\mw19\ModernWarfare.exe' "$WANT_INACTIVE" silent SIL_REFLEX_APP=iw8mod IW8MOD_DIRECT_SCANOUT=0
run_ds_check 'C:\mw19\ModernWarfare.exe' "$WANT_ACTIVE" armed SIL_REFLEX_APP=mw19 IW8MOD_DIRECT_SCANOUT=0
run_ds_check 'C:\mwii\sp22\sp22-cod.exe' "$WANT_ACTIVE" armed
run_ds_check 'C:\mwii\cod22-cod.exe' "$WANT_ACTIVE" armed
run_ds_check 'C:\mwii\sp22\sp22-cod.exe' "$WANT_INACTIVE" silent MWII_DIRECT_SCANOUT=0
run_ds_check 'C:\mwii\cod22-cod.exe' "$WANT_INACTIVE" silent MWII_DIRECT_SCANOUT=0
run_ds_check 'C:\mwii\cod.exe' "$WANT_INACTIVE" silent SIL_DIRECT_SCANOUT_EXE=cod.exe SIL_REFLEX_APP=mwii MWII_DIRECT_SCANOUT=0
run_ds_check 'C:\mwii\cod.exe' "$WANT_ACTIVE" armed SIL_DIRECT_SCANOUT_EXE=cod.exe SIL_REFLEX_APP=mwii MWIII_DIRECT_SCANOUT=0
run_ds_check 'C:\mwiii\cod.exe' "$WANT_INACTIVE" silent SIL_DIRECT_SCANOUT_EXE=cod.exe SIL_REFLEX_APP=mwiii MWIII_DIRECT_SCANOUT=0
run_ds_check 'C:\mwiii\cod.exe' "$WANT_ACTIVE" armed SIL_DIRECT_SCANOUT_EXE=cod.exe SIL_REFLEX_APP=mwiii MWII_DIRECT_SCANOUT=0
run_ds_check 'C:\mw4\sp26\sp26-cod.exe' "$WANT_INACTIVE" silent MW4_DIRECT_SCANOUT=0
run_ds_check 'C:\mw4\sp26\sp26-cod.exe' "$WANT_INACTIVE" silent MW4_RUNTIME_GUARD=0
pass "master & per-title opt-out matrix (SIL/BO6/BO7/COLDWAR/MW19/IW8MOD/MWII/MWIII/MW4 + cod.exe non-collision)"

# 6. Master & per-title BGRA8 opt-outs (stays armed for backing clear + HideDock|HideMenuBar without format promotion)
run_ds_check 'C:\bo6\sp24\sp24-cod.exe' "$WANT_NO_BGRA8" armed SIL_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\bo6\sp24\sp24-cod.exe' "$WANT_NO_BGRA8" armed BO6_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\bo7\cod25-cod.exe' "$WANT_NO_BGRA8" armed BO7_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\cw\BlackOpsColdWar.exe' "$WANT_NO_BGRA8" armed COLDWAR_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\mw19\ModernWarfare.exe' "$WANT_NO_BGRA8" armed MW19_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\mw19\ModernWarfare.exe' "$WANT_NO_BGRA8" armed SIL_REFLEX_APP=iw8mod IW8MOD_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\mwii\cod22-cod.exe' "$WANT_NO_BGRA8" armed MWII_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\mwiii\cod23-cod.exe' "$WANT_NO_BGRA8" armed MWIII_DIRECT_SCANOUT_BGRA8=0
run_ds_check 'C:\mw4\sp26\sp26-cod.exe' "$WANT_NO_BGRA8" armed MW4_DIRECT_SCANOUT_BGRA8=0
pass "master & per-title BGRA8 opt-out matrix"

# 7. Double-install guard alongside libmw4-runtime-arm64.dylib (on sp26-cod.exe, mw4-runtime owns Direct Scanout)
if [ -f "$root/kit/tools/mw4-runtime-arm64.c" ] && [ -f "$root/kit/tools/mw4-direct-scanout-arm64.m" ]; then
  mw4_rt="$tmp/libmw4-runtime-arm64.dylib"
  clang -O2 -Wall -Wextra -Werror -fobjc-arc -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
    -framework AppKit -framework QuartzCore -framework Metal \
    -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
    -install_name "@rpath/libmw4-runtime-arm64.dylib" \
    -o "$mw4_rt" \
    "$root/kit/tools/mw4-runtime-arm64.c" "$root/kit/tools/mw4-runtime-arm64.S" "$root/kit/tools/mw4-direct-scanout-arm64.m"
  codesign -fs - "$mw4_rt" >/dev/null 2>&1
  out=$(DYLD_INSERT_LIBRARIES="$mw4_rt:$dylib" "$tmp/probe_ds" 'C:\mw4\sp26\sp26-cod.exe' 2>&1) \
    || fail "coexistence probe failed: $out"
  echo "$out" | grep -Fq '[mw4-rt] armed Direct Scanout guard' || fail "mw4-runtime should arm Direct Scanout: $out"
  if echo "$out" | grep -Fq '[dx12-ds] armed Direct Scanout guard'; then
    fail "dx12-direct-scanout double-installed alongside mw4-runtime: $out"
  fi
  echo "$out" | grep -Fq "DS active=0 sdr90=80 hdr90r=90 sdr90a=80 sdr94=80 hdr94r=94 sdr81=81 hdr=90 f16=115" \
    || fail "mw4-runtime SDR/HDR behavior broken in coexistence: $out"
  # Also verify libmw4-runtime-arm64.dylib does NOT mutate CALayer superclass IMP
  out_mw4_ca=$(DYLD_INSERT_LIBRARIES="$mw4_rt:$dylib" "$tmp/probe_focus" 'C:\mw4\sp26\sp26-cod.exe' 2>&1) \
    || fail "mw4-runtime CALayer superclass isolation failed: $out_mw4_ca"
  echo "$out_mw4_ca" | grep -Fq "calayer=ok" || fail "mw4-runtime mutated CALayer superclass IMP: $out_mw4_ca"
  pass "double-install guard + CALayer superclass isolation verified for both dx12-direct-scanout and mw4-runtime"
fi

# 8. Verify build-app.sh packaging + launcher wiring across all remaining DX12 CrossArch titles
grep -Fq 'dx12_direct_scanout_arm64=libdx12-direct-scanout-arm64.dylib' "$root/build-app.sh" \
  || fail "build-app.sh missing libdx12-direct-scanout-arm64.dylib compile step"
grep -Fq 'kit/tools/dx12-direct-scanout-arm64.m' "$root/build-app.sh" \
  || fail "build-app.sh missing dx12-direct-scanout-arm64.m source reference"
grep -Fq 'codesign --verify --strict "$native_kit/payload/dx12/$dx12_direct_scanout_arm64"' "$root/build-app.sh" \
  || fail "build-app.sh missing codesign verification for libdx12-direct-scanout-arm64.dylib"

for pair in \
  "kit/bo6.sh:BO6_DIRECT_SCANOUT" \
  "kit/bo7-kronos.sh:BO7_DIRECT_SCANOUT" \
  "kit/coldwar.sh:COLDWAR_DIRECT_SCANOUT" \
  "kit/mw19.sh:MW19_DIRECT_SCANOUT" \
  "kit/tools/iw8mod.sh:IW8MOD_DIRECT_SCANOUT"; do
  f="${pair%%:*}"
  var="${pair##*:}"
  grep -Fq 'libdx12-direct-scanout-arm64.dylib' "$root/$f" \
    || fail "$f missing libdx12-direct-scanout-arm64.dylib wiring"
  grep -Fq "$var" "$root/$f" \
    || fail "$f missing $var per-title opt-out"
  grep -Fq 'SIL_DIRECT_SCANOUT' "$root/$f" \
    || fail "$f missing SIL_DIRECT_SCANOUT master opt-out"
done
# Verify BO7 CrossArch unsets DYLD_INSERT_LIBRARIES before background helpers and only passes it to game launch
bo7_ca=$(sed -n '/^bo7_launch_crossarch() {/,/^}/p' "$root/kit/bo7-kronos.sh")
printf '%s\n' "$bo7_ca" | grep -Fq 'unset DYLD_INSERT_LIBRARIES' \
  || fail "bo7_launch_crossarch must unset DYLD_INSERT_LIBRARIES before background helpers"
printf '%s\n' "$bo7_ca" | grep -Fq 'DYLD_INSERT_LIBRARIES="$bo7_ca_dyld" "$wine_bin"' \
  || fail "bo7_launch_crossarch must pass DYLD_INSERT_LIBRARIES strictly on game launch"

# Also verify shared DX12 Metal Shader Cache interposer packaging & wiring across all 5 non-MW4 CrossArch launchers
grep -Fq 'dx12_shader_cache_arm64=libdx12-shader-cache-arm64.dylib' "$root/build-app.sh" \
  || fail "build-app.sh missing libdx12-shader-cache-arm64.dylib compile step"
grep -Fq 'libCoreFSCache.tbd' "$root/build-app.sh" \
  || fail "build-app.sh missing weak libCoreFSCache.tbd link flag"
grep -Fq 'codesign --verify --strict "$native_kit/payload/dx12/$dx12_shader_cache_arm64"' "$root/build-app.sh" \
  || fail "build-app.sh missing codesign verification for libdx12-shader-cache-arm64.dylib"
for pair in \
  "kit/bo6.sh:BO6_MTL_CACHE_CAP_GB" \
  "kit/bo7-kronos.sh:BO7_MTL_CACHE_CAP_GB" \
  "kit/coldwar.sh:COLDWAR_MTL_CACHE_CAP_GB" \
  "kit/mw19.sh:MW19_MTL_CACHE_CAP_GB" \
  "kit/tools/iw8mod.sh:IW8MOD_MTL_CACHE_CAP_GB"; do
  f="${pair%%:*}"
  var="${pair##*:}"
  grep -Fq 'libdx12-shader-cache-arm64.dylib' "$root/$f" \
    || fail "$f missing libdx12-shader-cache-arm64.dylib wiring"
  grep -Fq "$var" "$root/$f" \
    || fail "$f missing $var per-title cap override"
  grep -Fq 'SIL_MTL_CACHE_CAP_GB' "$root/$f" \
    || fail "$f missing SIL_MTL_CACHE_CAP_GB master cap control"
done
pass "build-app.sh packaging + launcher wiring verified across BO6, BO7, Cold War, MW19, and IW8-Mod (Direct Scanout + Shader Cache)"

# ----------------------------------------------------------------------------
# 8. macOS 27.3 AppKit NSMenuBarImpl / MenuBarAgent off-main-thread crash guard
# ----------------------------------------------------------------------------
cat > "$tmp/menubar_guard_probe.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];
        NSMenuItem *appItem = [[NSMenuItem alloc] initWithTitle:@"App" action:NULL keyEquivalent:@""];
        NSMenu *sub = [[NSMenu alloc] initWithTitle:@"App"];
        [sub addItemWithTitle:@"Quit" action:NULL keyEquivalent:@"q"];
        [appItem setSubmenu:sub];
        [mainMenu addItem:appItem];
        app.mainMenu = mainMenu;

        SEL pushSel = sel_registerName("_agent_pushMenuBarItems");
        if (!class_getInstanceMethod([NSMenu class], pushSel)) {
            printf("MENUBAR_SELECTOR_ABSENT\n");
            return 0;
        }

        __block int caught = 0;
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @try {
                ((void (*)(id, SEL))objc_msgSend)(mainMenu, pushSel);
            } @catch (NSException *ex) {
                caught = 1;
                printf("EXCEPTION=%s\n", [[ex name] UTF8String]);
            }
            dispatch_semaphore_signal(sem);
        });
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        // Pump main run loop briefly so the bounced dispatch_async completes on main thread
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
        printf("CAUGHT=%d\n", caught);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  "$tmp/menubar_guard_probe.m" -framework AppKit -o "$tmp/menubar_guard_probe"
codesign -s - "$tmp/menubar_guard_probe" >/dev/null 2>&1

cat > "$tmp/menubar_wq_probe.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

static void *wine_style_thread(void *arg) {
    NSMenu *mainMenu = (__bridge NSMenu *)arg;
    usleep(50000); /* Wait for thread 0 to exit so main queue drains on wqthread */
    @autoreleasepool {
        SEL pushSel = sel_registerName("_agent_pushMenuBarItems");
        if (!class_getInstanceMethod([NSMenu class], pushSel)) {
            printf("MENUBAR_SELECTOR_ABSENT\n");
            fflush(stdout);
            _exit(0);
        }
        ((void (*)(id, SEL))objc_msgSend)(mainMenu, pushSel);
        /* Give libdispatch worker thread time to drain dispatch_get_main_queue() */
        usleep(200000);
        printf("WQ_SURVIVED=1\n");
        fflush(stdout);
    }
    _exit(0);
}

int main(int argc, char **argv) {
    (void)argc; (void)argv;
    NSApplication *app = [NSApplication sharedApplication];
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];
    NSMenuItem *appItem = [[NSMenuItem alloc] initWithTitle:@"App" action:NULL keyEquivalent:@""];
    NSMenu *sub = [[NSMenu alloc] initWithTitle:@"App"];
    [sub addItemWithTitle:@"Quit" action:NULL keyEquivalent:@"q"];
    [appItem setSubmenu:sub];
    [mainMenu addItem:appItem];
    app.mainMenu = mainMenu;
    pthread_t th;
    if (pthread_create(&th, NULL, wine_style_thread, (__bridge_retained void *)mainMenu) != 0) return 1;
    pthread_detach(th);
    pthread_exit(NULL);
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  "$tmp/menubar_wq_probe.m" -framework AppKit -o "$tmp/menubar_wq_probe"
codesign -s - "$tmp/menubar_wq_probe" >/dev/null 2>&1

mb_raw=$("$tmp/menubar_guard_probe" "Z:\\cw\\BlackOpsColdWar.exe" 2>/dev/null)
if printf '%s\n' "$mb_raw" | grep -Fq 'MENUBAR_SELECTOR_ABSENT'; then
  pass "AppKit MenuBarAgent selector absent on this OS (fail-closed no-op)"
else
  printf '%s\n' "$mb_raw" | grep -Fq 'CAUGHT=1' \
    || fail "expected unguarded off-main _agent_pushMenuBarItems to throw on macOS 27.3: $mb_raw"

  mb_dx12=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/menubar_guard_probe" "Z:\\cw\\BlackOpsColdWar.exe" 2>"$tmp/mb_dx12.err")
  printf '%s\n' "$mb_dx12" | grep -Fq 'CAUGHT=0' \
    || fail "dx12-direct-scanout failed to prevent off-main MenuBarAgent exception: $mb_dx12 / $(cat "$tmp/mb_dx12.err")"
  grep -Fq '[dx12-ds] bounced off-main-thread AppKit MenuBar update to main queue' "$tmp/mb_dx12.err" \
    || fail "missing dx12-ds MenuBar bounce log: $(cat "$tmp/mb_dx12.err")"

  mb_wq_dx12=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/menubar_wq_probe" "Z:\\cw\\BlackOpsColdWar.exe" 2>"$tmp/mb_wq_dx12.err")
  printf '%s\n' "$mb_wq_dx12" | grep -Fq 'WQ_SURVIVED=1' \
    || fail "dx12-direct-scanout crashed when main queue drains on wqthread (Wine): $mb_wq_dx12 / $(cat "$tmp/mb_wq_dx12.err")"

  mb_optout=$(SIL_MENUBAR_MAINTHREAD_GUARD=0 DYLD_INSERT_LIBRARIES="$dylib" "$tmp/menubar_guard_probe" "Z:\\cw\\BlackOpsColdWar.exe" 2>/dev/null)
  printf '%s\n' "$mb_optout" | grep -Fq 'CAUGHT=1' \
    || fail "SIL_MENUBAR_MAINTHREAD_GUARD=0 should restore raw behavior: $mb_optout"

  # Also verify mw4-direct-scanout-arm64.m mirror prevents the exact same crash (both main-runloop and Wine wqthread)
  if [ -n "${mw4_rt:-}" ] && [ -f "$mw4_rt" ]; then
    mb_mw4=$(DYLD_INSERT_LIBRARIES="$mw4_rt" "$tmp/menubar_guard_probe" "Z:\\mw4\\sp26-cod.exe" 2>"$tmp/mb_mw4.err")
    printf '%s\n' "$mb_mw4" | grep -Fq 'CAUGHT=0' \
      || fail "mw4-direct-scanout failed to prevent off-main MenuBarAgent exception: $mb_mw4 / $(cat "$tmp/mb_mw4.err")"
    grep -Fq '[mw4-ds] bounced off-main-thread AppKit MenuBar update to main queue' "$tmp/mb_mw4.err" \
      || fail "missing mw4-ds MenuBar bounce log: $(cat "$tmp/mb_mw4.err")"
    mb_wq_mw4=$(DYLD_INSERT_LIBRARIES="$mw4_rt" "$tmp/menubar_wq_probe" "Z:\\mw4\\sp26-cod.exe" 2>"$tmp/mb_wq_mw4.err")
    printf '%s\n' "$mb_wq_mw4" | grep -Fq 'WQ_SURVIVED=1' \
      || fail "mw4-direct-scanout crashed when main queue drains on wqthread (Wine): $mb_wq_mw4 / $(cat "$tmp/mb_wq_mw4.err")"
  fi

  pass "macOS 27.3 AppKit MenuBarAgent off-main-thread crash guard verified (raw=exception -> dx12-ds & mw4-ds=0 exceptions + Wine wqthread + opt-out)"
fi

# ----------------------------------------------------------------------------
# 9. Post-Cmd+Tab Direct Scanout recovery ({0, 250, 750, 1500, 3000} ms,
#    NSWindowDidBecomeKey/Main, isActive/resign cancellation, backing re-clear)
# ----------------------------------------------------------------------------
cat > "$tmp/probe_cmdtab_recovery.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <stdio.h>

static BOOL g_sim_active = YES;
static NSApplicationPresentationOptions g_sim_pres = NSApplicationPresentationDefault;

static BOOL sim_isActive(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_active;
}
static NSApplicationPresentationOptions sim_presOptions(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_pres;
}
static void sim_setPresOptions(id self, SEL _cmd, NSApplicationPresentationOptions opts) {
    (void)self; (void)_cmd;
    g_sim_pres = opts;
}

@interface SimFullscreenWindow : NSWindow {
    NSRect _simFrame;
}
- (instancetype)initWithScreenFrame:(NSRect)sf;
@end

@implementation SimFullscreenWindow
- (instancetype)initWithScreenFrame:(NSRect)sf {
    self = [super initWithContentRect:sf
                            styleMask:NSWindowStyleMaskBorderless
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (self) {
        _simFrame = sf;
        self.releasedWhenClosed = NO;
    }
    return self;
}
- (BOOL)isVisible { return YES; }
- (BOOL)isMiniaturized { return NO; }
- (BOOL)isOnActiveSpace { return YES; }
- (NSRect)frame { return _simFrame; }
- (NSScreen *)screen { return [NSScreen mainScreen]; }
@end

static void dirty_window_backing(NSWindow *win, CALayer *contentLayer,
                                 CALayer *frameLayer, CAMetalLayer *metalLayer,
                                 id fakeSurface) {
    [win setBackgroundColor:[NSColor windowBackgroundColor]];
    metalLayer.opaque = NO;
    contentLayer.contents = fakeSurface;
    contentLayer.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
    contentLayer.masksToBounds = YES;
    frameLayer.contents = fakeSurface;
    frameLayer.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
    frameLayer.masksToBounds = YES;
}

static BOOL is_window_backing_clean(NSWindow *win, CALayer *contentLayer,
                                    CALayer *frameLayer, CAMetalLayer *metalLayer) {
    BOOL bgClear = (win.backgroundColor &&
                    [win.backgroundColor isEqual:[NSColor clearColor]]);
    return bgClear &&
           metalLayer.opaque &&
           contentLayer.contents == nil &&
           contentLayer.backgroundColor == NULL &&
           !contentLayer.masksToBounds &&
           frameLayer.contents == nil &&
           frameLayer.backgroundColor == NULL &&
           !frameLayer.masksToBounds;
}

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        NSScreen *scr = [NSScreen mainScreen];
        if (!scr) {
            printf("RECOVERY_SKIP_NO_SCREEN\n");
            return 0;
        }

        /* Isolate test from real WindowServer Dock/MenuBar while simulating active/resigned states. */
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(isActive)),
                                 (IMP)sim_isActive);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(presentationOptions)),
                                 (IMP)sim_presOptions);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(setPresentationOptions:)),
                                 (IMP)sim_setPresOptions);

        /* Synthetic window hierarchy mirroring CrossArch winemac.so:
         * frameView (NSNextStepFrame) -> contentView (WineContentView) -> metalView (WineMetalView) */
        SimFullscreenWindow *win = [[SimFullscreenWindow alloc] initWithScreenFrame:scr.frame];
        NSView *contentView = win.contentView;
        contentView.wantsLayer = YES;
        NSView *frameView = contentView.superview;
        frameView.wantsLayer = YES;

        NSView *metalView = [[NSView alloc] initWithFrame:contentView.bounds];
        CAMetalLayer *ml = [CAMetalLayer layer];
        ml.frame = metalView.bounds;
        ml.drawableSize = CGSizeMake(scr.frame.size.width, scr.frame.size.height);
        ml.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        metalView.layer = ml;
        metalView.wantsLayer = YES;
        [contentView addSubview:metalView];

        /* Ensure [NSApp windows] includes win (without showing onscreen). */
        NSArray *winArr = @[win];
        id (^windowsBlock)(id) = ^id(__unused id s) { return winArr; };
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(windows)),
                                 imp_implementationWithBlock(windowsBlock));

        CALayer *contentLayer = contentView.layer;
        CALayer *frameLayer = frameView.layer;
        id fakeSurface = [[NSObject alloc] init];

        /* Let initial AppKit layer tree & queued setDrawableSize enforce settle before simulating Cmd+Tab. */
        [win layoutIfNeeded];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

        /* Phase 1: DidBecomeActive cleans immediately at t=0 */
        g_sim_active = YES;
        dirty_window_backing(win, contentLayer, frameLayer, ml, fakeSurface);
        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        BOOL clean_t0 = is_window_backing_clean(win, contentLayer, frameLayer, ml);
        if (!clean_t0) {
            fprintf(stderr, "DEBUG t0: bgClear=%d mlOpaque=%d cCont=%d cBg=%d cMask=%d fCont=%d fBg=%d fMask=%d\n",
                    (win.backgroundColor && [win.backgroundColor isEqual:[NSColor clearColor]]),
                    ml.opaque, contentLayer.contents == nil, contentLayer.backgroundColor == NULL,
                    !contentLayer.masksToBounds, frameLayer.contents == nil,
                    frameLayer.backgroundColor == NULL, !frameLayer.masksToBounds);
        }
        BOOL pres_t0 = ((g_sim_pres & (NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar)) ==
                        (NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar));

        /* Phase 2: Re-dirty at t=350ms (AFTER legacy 250ms timer expired; reproduces Arm 1C FG ON bug!).
         * The new 750ms retry must re-clear win.backgroundColor, contentLayer.contents, and frameLayer.contents. */
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.30]];
        dirty_window_backing(win, contentLayer, frameLayer, ml, fakeSurface);
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.55]];
        BOOL clean_t750 = is_window_backing_clean(win, contentLayer, frameLayer, ml);

        /* Phase 3: User Cmd+Tabs away before 1500ms retry -> WillResignActive cancels pending retries
         * and restores presentationOptions; 1500ms timer must be a complete no-op while inactive. */
        dirty_window_backing(win, contentLayer, frameLayer, ml, fakeSurface);
        g_sim_active = NO;
        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillResignActiveNotification object:app];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.80]];
        BOOL untouched_inactive = (frameLayer.contents == fakeSurface &&
                                   contentLayer.contents == fakeSurface &&
                                   g_sim_pres == NSApplicationPresentationDefault);

        /* Phase 4: Standalone NSWindowDidBecomeKeyNotification while active triggers recovery + debounce
         * with paired NSWindowDidBecomeMainNotification. */
        g_sim_active = YES;
        dirty_window_backing(win, contentLayer, frameLayer, ml, fakeSurface);
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeKeyNotification object:win];
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeMainNotification object:win];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
        BOOL clean_key = is_window_backing_clean(win, contentLayer, frameLayer, ml);

        printf("RECOVERY t0=%d pres=%d t750=%d inactive_noop=%d key=%d\n",
               clean_t0, pres_t0, clean_t750, untouched_inactive, clean_key);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$tmp/probe_cmdtab_recovery" "$tmp/probe_cmdtab_recovery.m"
codesign -fs - "$tmp/probe_cmdtab_recovery" >/dev/null 2>&1

rec_dx12=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_DIRECT_SCANOUT_LOG=1 "$tmp/probe_cmdtab_recovery" 'C:\bo7\cod25\cod25-cod.exe' 2>"$tmp/rec_dx12.err")
if printf '%s\n' "$rec_dx12" | grep -Fq 'RECOVERY_SKIP_NO_SCREEN'; then
  pass "post-Cmd+Tab recovery skipped (no NSScreen available)"
else
  printf '%s\n' "$rec_dx12" | grep -Fq 'RECOVERY t0=1 pres=1 t750=1 inactive_noop=1 key=1' \
    || fail "dx12-ds post-Cmd+Tab recovery failed: stdout='$rec_dx12' stderr='$(cat "$tmp/rec_dx12.err")'"
  grep -Fq '[dx12-ds] focus-return re-enforce +750ms (did-become-active)' "$tmp/rec_dx12.err" \
    || fail "dx12-ds missing +750ms focus-return log: $(cat "$tmp/rec_dx12.err")"
  if grep -Fq '+1500ms (did-become-active)' "$tmp/rec_dx12.err"; then
    fail "dx12-ds +1500ms retry fired despite WillResignActive cancellation: $(cat "$tmp/rec_dx12.err")"
  fi
  grep -Fq '[dx12-ds] window-did-become-key' "$tmp/rec_dx12.err" \
    || fail "dx12-ds missing window-did-become-key observer log: $(cat "$tmp/rec_dx12.err")"
  grep -Fq '[dx12-ds] window-did-become-main' "$tmp/rec_dx12.err" \
    || fail "dx12-ds missing window-did-become-main observer log: $(cat "$tmp/rec_dx12.err")"

  if [ -n "${mw4_rt:-}" ] && [ -f "$mw4_rt" ]; then
    rec_mw4=$(DYLD_INSERT_LIBRARIES="$mw4_rt" MW4_DIRECT_SCANOUT_LOG=1 "$tmp/probe_cmdtab_recovery" 'C:\mw4\sp26\sp26-cod.exe' 2>"$tmp/rec_mw4.err")
    printf '%s\n' "$rec_mw4" | grep -Fq 'RECOVERY t0=1 pres=1 t750=1 inactive_noop=1 key=1' \
      || fail "mw4-ds post-Cmd+Tab recovery failed: stdout='$rec_mw4' stderr='$(cat "$tmp/rec_mw4.err")'"
    grep -Fq '[mw4-rt][ds] focus-return re-enforce +750ms (did-become-active)' "$tmp/rec_mw4.err" \
      || fail "mw4-ds missing +750ms focus-return log: $(cat "$tmp/rec_mw4.err")"
    if grep -Fq '+1500ms (did-become-active)' "$tmp/rec_mw4.err"; then
      fail "mw4-ds +1500ms retry fired despite WillResignActive cancellation: $(cat "$tmp/rec_mw4.err")"
    fi
  fi
  pass "post-Cmd+Tab Direct Scanout recovery verified (dx12-ds & mw4-ds: t=0, +750ms post-250ms re-dirty recovery, resign/inactive no-op, DidBecomeKey/Main)"
fi

# ----------------------------------------------------------------------------
# 10. M6 regression: ancestor-delegate CAMetalLayer retained across window
#     close + same-size replacement fullscreen window must NEVER clear the
#     replacement window's backing contents until it owns its own live layer.
# ----------------------------------------------------------------------------
cat > "$tmp/probe_m6_ancestor_close.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <stdio.h>

static BOOL g_sim_active = YES;
static NSApplicationPresentationOptions g_sim_pres = NSApplicationPresentationDefault;
static NSArray *g_sim_windows = nil;

static BOOL sim_isActive(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_active;
}
static NSApplicationPresentationOptions sim_presOptions(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_pres;
}
static void sim_setPresOptions(id self, SEL _cmd, NSApplicationPresentationOptions opts) {
    (void)self; (void)_cmd;
    g_sim_pres = opts;
}
static NSArray *sim_windows(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_windows ?: @[];
}

@interface SimM6Window : NSWindow {
    NSRect _simFrame;
}
- (instancetype)initWithScreenFrame:(NSRect)sf;
@end

@implementation SimM6Window
- (instancetype)initWithScreenFrame:(NSRect)sf {
    self = [super initWithContentRect:sf
                            styleMask:NSWindowStyleMaskBorderless
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (self) {
        _simFrame = sf;
        self.releasedWhenClosed = NO;
    }
    return self;
}
- (BOOL)isVisible { return YES; }
- (BOOL)isMiniaturized { return NO; }
- (BOOL)isOnActiveSpace { return YES; }
- (NSRect)frame { return _simFrame; }
- (NSScreen *)screen { return [NSScreen mainScreen]; }
@end

static void dirty_backing(NSWindow *win, CALayer *contentLayer, CALayer *frameLayer, id surface) {
    [win setBackgroundColor:[NSColor windowBackgroundColor]];
    contentLayer.contents = surface;
    contentLayer.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
    contentLayer.masksToBounds = YES;
    frameLayer.contents = surface;
    frameLayer.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
    frameLayer.masksToBounds = YES;
}

static BOOL backing_is_clean(NSWindow *win, CALayer *contentLayer, CALayer *frameLayer, CAMetalLayer *ml) {
    BOOL bgClear = (win.backgroundColor && [win.backgroundColor isEqual:[NSColor clearColor]]);
    return bgClear && ml.opaque &&
           contentLayer.contents == nil && contentLayer.backgroundColor == NULL && !contentLayer.masksToBounds &&
           frameLayer.contents == nil && frameLayer.backgroundColor == NULL && !frameLayer.masksToBounds;
}

int main(void) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        NSScreen *scr = [NSScreen mainScreen];
        if (!scr) {
            printf("M6_SKIP_NO_SCREEN\n");
            return 0;
        }
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(isActive)),
                                 (IMP)sim_isActive);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(presentationOptions)),
                                 (IMP)sim_presOptions);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(setPresentationOptions:)),
                                 (IMP)sim_setPresOptions);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(windows)),
                                 (IMP)sim_windows);

        /* Window A with ancestor-delegate CAMetalLayer (mlA.delegate == nil;
         * wrapperLayer.delegate == nil; ancestor contentViewA.layer.delegate == contentViewA). */
        SimM6Window *winA = [[SimM6Window alloc] initWithScreenFrame:scr.frame];
        NSView *cvA = winA.contentView;
        cvA.wantsLayer = YES;
        NSView *fvA = cvA.superview;
        fvA.wantsLayer = YES;
        CALayer *wrapperA = [CALayer layer];
        wrapperA.frame = cvA.bounds;
        [cvA.layer addSublayer:wrapperA];

        CAMetalLayer *mlA = [CAMetalLayer layer];
        mlA.frame = wrapperA.bounds;
        mlA.bounds = wrapperA.bounds;
        [wrapperA addSublayer:mlA];
        mlA.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        mlA.drawableSize = scr.frame.size;

        g_sim_windows = @[winA];
        id surfA = [[NSObject alloc] init];
        [winA layoutIfNeeded];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        dirty_backing(winA, cvA.layer, fvA.layer, surfA);
        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
        BOOL winA_cleaned = backing_is_clean(winA, cvA.layer, fvA.layer, mlA);

        /* Close winA while renderer retains strong ref to mlA across recreation! */
        [winA close];
        g_sim_windows = @[];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

        /* Replacement fullscreen window B at exact same resolution, BEFORE winB gets its own Metal layer. */
        SimM6Window *winB = [[SimM6Window alloc] initWithScreenFrame:scr.frame];
        NSView *cvB = winB.contentView;
        cvB.wantsLayer = YES;
        NSView *fvB = cvB.superview;
        fvB.wantsLayer = YES;
        g_sim_windows = @[winB];
        [winB layoutIfNeeded];

        id surfB = [[NSObject alloc] init];
        dirty_backing(winB, cvB.layer, fvB.layer, surfB);

        /* Trigger focus on winB AND poke retained mlA (both attached to closed winA and detached). */
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeKeyNotification object:winB];
        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationDidBecomeActiveNotification object:app];
        mlA.drawableSize = scr.frame.size;
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.10]];
        BOOL winB_untouched_attached = (cvB.layer.contents == surfB &&
                                        fvB.layer.contents == surfB &&
                                        winB.backgroundColor &&
                                        ![winB.backgroundColor isEqual:[NSColor clearColor]]);

        [mlA removeFromSuperlayer];
        mlA.drawableSize = scr.frame.size;
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeMainNotification object:winB];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.10]];
        BOOL winB_untouched_detached = (cvB.layer.contents == surfB &&
                                        fvB.layer.contents == surfB &&
                                        winB.backgroundColor &&
                                        ![winB.backgroundColor isEqual:[NSColor clearColor]]);

        /* Once winB installs its own ancestor-delegate CAMetalLayer mlB, backing IS cleaned. */
        CALayer *wrapperB = [CALayer layer];
        wrapperB.frame = cvB.bounds;
        [cvB.layer addSublayer:wrapperB];
        CAMetalLayer *mlB = [CAMetalLayer layer];
        mlB.frame = wrapperB.bounds;
        mlB.bounds = wrapperB.bounds;
        [wrapperB addSublayer:mlB];
        mlB.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        mlB.drawableSize = scr.frame.size;
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.10]];
        BOOL winB_cleaned_own = backing_is_clean(winB, cvB.layer, fvB.layer, mlB);

        printf("M6 winA_clean=%d winB_safe_attached=%d winB_safe_detached=%d winB_own_clean=%d\n",
               winA_cleaned, winB_untouched_attached, winB_untouched_detached, winB_cleaned_own);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$tmp/probe_m6_ancestor_close" "$tmp/probe_m6_ancestor_close.m"
codesign -fs - "$tmp/probe_m6_ancestor_close" >/dev/null 2>&1

m6_dx12=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_m6_ancestor_close" 'C:\bo7\cod25\cod25-cod.exe' 2>"$tmp/m6_dx12.err")
if printf '%s\n' "$m6_dx12" | grep -Fq 'M6_SKIP_NO_SCREEN'; then
  pass "M6 ancestor-delegate close/replacement test skipped (no NSScreen available)"
else
  printf '%s\n' "$m6_dx12" | grep -Fq 'M6 winA_clean=1 winB_safe_attached=1 winB_safe_detached=1 winB_own_clean=1' \
    || fail "dx12-ds M6 ancestor-delegate close/replacement regression failed: stdout='$m6_dx12' stderr='$(cat "$tmp/m6_dx12.err")'"
  if [ -n "${mw4_rt:-}" ] && [ -f "$mw4_rt" ]; then
    m6_mw4=$(DYLD_INSERT_LIBRARIES="$mw4_rt" "$tmp/probe_m6_ancestor_close" 'C:\mw4\sp26\sp26-cod.exe' 2>"$tmp/m6_mw4.err")
    printf '%s\n' "$m6_mw4" | grep -Fq 'M6 winA_clean=1 winB_safe_attached=1 winB_safe_detached=1 winB_own_clean=1' \
      || fail "mw4-ds M6 ancestor-delegate close/replacement regression failed: stdout='$m6_mw4' stderr='$(cat "$tmp/m6_mw4.err")'"
  fi
  pass "M6 ancestor-delegate ownership + close eviction + replacement window safety verified (dx12-ds & mw4-ds)"
fi

# ----------------------------------------------------------------------------
# 11. M10 unit test: collision-free stage-mask cache normalization across
#     dx12-common.sh (sil_dx12_norm_mask) and all 6 DX12 launchers
#     (decimal 100 -> .coh64 vs hex 0x100 -> .coh100, octal 0100 -> .coh40).
# ----------------------------------------------------------------------------
(
  . "$kit/tools/dx12-common.sh"
  test "$(sil_dx12_norm_mask "100" stage)" = "64"
  test "$(sil_dx12_norm_mask "0x100" stage)" = "100"
  test "$(sil_dx12_norm_mask "0100" stage)" = "40"
  test "$(sil_dx12_norm_mask "0X1FF" stage)" = "1fe"
  test "$(sil_dx12_norm_mask "all" stage)" = "1fe"
  test "$(sil_dx12_norm_mask "none" stage)" = "0"
  test "$(sil_dx12_norm_mask "graphics" stage)" = "fe"
  test "$(sil_dx12_norm_mask "ps" stage)" = "4"
  test "$(sil_dx12_norm_mask "cs" stage)" = "100"
  test "$(sil_dx12_norm_mask "vs" stage)" = "2"
  test "$(sil_dx12_norm_mask "cs,fs" stage)" = "104"
  test "$(sil_dx12_norm_mask "0x0fe" stage3)" = "0fe"
  test "$(sil_dx12_norm_mask "100" stage3)" = "064"
  test "$(sil_dx12_norm_mask "0x100" stage3)" = "100"
  test "$(sil_dx12_norm_mask "100" sbm)" = "64"
  test "$(sil_dx12_norm_mask "0x100" sbm)" = "100"
  test "$(sil_dx12_norm_mask "cs,fs" sbm)" = "104"
  test "$(sil_dx12_norm_mask "vertex,fragment,compute" sbm)" = "106"
  test "$(sil_dx12_norm_mask "vertex,fragment,geometry" sbm)" = "86"
  test "$(sil_dx12_norm_mask "0x200" compat)" = "200"
  test "$(sil_dx12_norm_mask "512" compat)" = "200"
  test "$(sil_dx12_norm_mask "200" compat)" = "80"
  test "$(sil_dx12_norm_mask "0" compat)" = "0"
  test "$(sil_dx12_norm_mask "bogus" compat)" = "0"
) || fail "sil_dx12_norm_mask unit checks failed"

m10_bin="$tmp/m10-bin"
m10_kit="$tmp/m10-kit"
mkdir -p "$m10_bin" "$m10_kit/payload/dx12" "$m10_kit/payload/mw4"
ln -s "$kit/tools" "$m10_kit/tools"
: > "$m10_kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"
: > "$m10_kit/payload/mw4/libmw4-runtime-arm64.dylib"
cat > "$m10_bin/sysctl" <<'EOF'
#!/bin/bash
case "${2:-}" in
  machdep.cpu.brand_string) echo "Apple M1 Pro" ;;
  hw.memsize) echo "17179869184" ;;
  hw.perflevel0.physicalcpu) echo "8" ;;
  kern.osversion) echo "26C62" ;;
  *) echo "" ;;
esac
EOF
cat > "$m10_bin/ioreg" <<'EOF'
#!/bin/bash
echo '    "gpu-core-count" = 16'
EOF
cat > "$m10_bin/sw_vers" <<'EOF'
#!/bin/bash
echo "27.3"
EOF
chmod +x "$m10_bin/sysctl" "$m10_bin/ioreg" "$m10_bin/sw_vers"

# Extract BO7, MW4, MW19, IW8-Mod cache blocks and source BO6 & Cold War directly
sed -n '/^bo7_launch_crossarch() {/,/^}/p' "$kit/bo7-kronos.sh" |
  sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  if \[ "\$fg_mode" != "0" \]/p' |
  sed '$d' > "$tmp/m10-bo7.sh"
sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  export DIRHELPER_USER_DIR_SUFFIX=/p' "$kit/mw4.sh" > "$tmp/m10-mw4.sh"
sed -n '/^mw19_crossarch_metal() {/,/^}/p' "$kit/mw19.sh" > "$tmp/m10-mw19.sh"
sed -n '/^sil_iw8_os_build() {/,/^}/p; /^sil_iw8_crossarch_metal() {/,/^}/p' "$kit/tools/iw8mod.sh" > "$tmp/m10-iw8.sh"

m10_bo7() {
  env -i PATH="$m10_bin:/usr/bin:/bin" BO7_OS_BUILD=26C62 SIL_IR_COHERENT_MASK="$1" /bin/bash -eu -c '
    chip_gen=1 mem_gb=16 gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto
    bo7_crossarch_engine=/tmp/eng win_cod25="Z:\\bo7" WINEDLLOVERRIDES="ci=n" gpctl=/nonexistent
    kit="'"$m10_kit"'"
    f() { . "'"$tmp/m10-bo7.sh"'"; printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"; }
    f
  '
}
m10_mw4() {
  env -i PATH="$m10_bin:/usr/bin:/bin" MW4_OS_BUILD=26C62 SIL_IR_COHERENT_MASK="$1" /bin/bash -eu -c '
    . "'"$kit/tools/dx12-common.sh"'"
    chip_gen=1 mem_gb=16 gpu_tier=1 ca_mtl4=1 ca_mfx=1 ca_dlss_fg=auto gptk4_ver=D3DMetal-4.0b4
    mw4_ca_engine=/tmp/eng kit="'"$m10_kit"'"
    f() { . "'"$tmp/m10-mw4.sh"'"; printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"; }
    f
  '
}
m10_mw19() {
  env -i PATH="$m10_bin:/usr/bin:/bin" MW19_OS_BUILD=26C62 SIL_IR_COHERENT_MASK="$1" /bin/bash -eu -c '
    kit="'"$m10_kit"'" chip_gen=1 mem_gb=16 gpu_cores=16 pcores=8 flush_frag_nan=1
    . "'"$kit/tools/dx12-common.sh"'"
    . "'"$tmp/m10-mw19.sh"'"
    mw19_crossarch_metal
    printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
m10_bo6() {
  env -i PATH="$m10_bin:/usr/bin:/bin" SIL_IR_COHERENT_MASK="$1" /bin/bash -eu -c '
    kit="'"$m10_kit"'" home="'"$tmp"'" bo6_gptk4_dir="'"$tmp/no-gptk"'"
    . "'"$kit/tools/bo6-crossarch.sh"'"
    bo6_graphics
    printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
m10_cw() {
  env -i PATH="$m10_bin:/usr/bin:/bin" SIL_IR_COHERENT_MASK="$1" /bin/bash -eu -c '
    kit="'"$m10_kit"'" home="'"$tmp"'" gptk="'"$tmp/no-gptk"'"
    . "'"$kit/tools/coldwar-crossarch.sh"'"
    coldwar_graphics
    printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}
m10_iw8() {
  env -i PATH="$m10_bin:/usr/bin:/bin" IW8MOD_OS_BUILD=26C62 SIL_IR_COHERENT_MASK="$1" /bin/bash -eu -c '
    kit="'"$m10_kit"'" chip_gen=1 iw8_cache_id=io.siliconium.iw8mod iw8_profile_version=1.64.0 iw8_drawables=3 flush_frag_nan=1
    . "'"$kit/tools/dx12-common.sh"'"
    . "'"$tmp/m10-iw8.sh"'"
    sil_iw8_crossarch_metal
    printf "%s\n" "$DIRHELPER_USER_DIR_SUFFIX"
  '
}

for fn in m10_bo7 m10_mw4 m10_mw19 m10_bo6 m10_cw m10_iw8; do
  s_dec=$("$fn" "100")
  s_hex=$("$fn" "0x100")
  s_oct=$("$fn" "0100")
  printf '%s\n' "$s_dec" | grep -Fq '.coh64.' || fail "$fn(100) missing .coh64: $s_dec"
  printf '%s\n' "$s_hex" | grep -Fq '.coh100.' || fail "$fn(0x100) missing .coh100: $s_hex"
  printf '%s\n' "$s_oct" | grep -Fq '.coh40.' || fail "$fn(0100) missing .coh40: $s_oct"
  [ "$s_dec" != "$s_hex" ] || fail "$fn collided for 100 vs 0x100: $s_dec"
done
pass "M10 collision-free stage-mask normalization verified across all 6 DX12 launchers (.coh64 vs .coh100 vs .coh40)"

# ----------------------------------------------------------------------------
# 12. CrossArch Wine 12 winemac.so Cmd+Tab DISPLAYS_CHANGED dedup + conhost.exe
#     Accessory swizzle (both libdx12-direct-scanout-arm64.dylib & libmw4-runtime-arm64.dylib)
# ----------------------------------------------------------------------------
ca_overlay="$root/kit/payload/bo7/crossarch-overlay.tar.xz"
if [ -f "$ca_overlay" ]; then
  tar -xJf "$ca_overlay" -C "$tmp" ./lib/wine/aarch64-unix/winemac.so
  ca_wm="$tmp/lib/wine/aarch64-unix/winemac.so"
  nm "$ca_wm" > "$tmp/ca_nm.txt"
  for req_sym in \
    '-[WineApplicationController sendDisplaysChanged:]' \
    '-[WineApplicationController applicationDidBecomeActive:]' \
    '-[WineApplicationController transformProcessToForeground:]' \
    '-[WineApplicationController tryToActivateIgnoringOtherApps:]' \
    '_OBJC_IVAR_$_WineApplicationController.latentDisplayModes'; do
    grep -Fq -- "$req_sym" "$tmp/ca_nm.txt" || fail "CrossArch overlay winemac.so missing $req_sym"
  done
  pass "CrossArch overlay aarch64-unix/winemac.so WineApplicationController selectors & ivar verified"
fi

# Build a synthetic dlopen'able mock winemac.so defining WineApplicationController
# with exact Wine 12 ObjC signatures (v20@0:8B16, v24@0:8@16, latentDisplayModes ivar)
# to exercise lazy _dyld_register_func_for_add_image + WillFinishLaunching arming.
cat > "$tmp/mock_ca_winemac.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <stdint.h>

int g_mock_send_displays_calls = 0;
int g_mock_did_become_active_calls = 0;
int g_mock_transform_fg_calls = 0;
int g_mock_try_activate_calls = 0;

@interface WineApplicationController : NSObject {
@public
    NSMutableDictionary *latentDisplayModes;
}
- (void)sendDisplaysChanged:(BOOL)activating;
- (void)applicationDidBecomeActive:(NSNotification *)note;
- (void)cgDisplay:(uint32_t)display wasReconfiguredWithFlags:(uint32_t)flags;
- (void)transformProcessToForeground:(BOOL)activateIfTransformed;
- (void)tryToActivateIgnoringOtherApps:(BOOL)ignore;
@end

@implementation WineApplicationController
- (instancetype)init {
    self = [super init];
    if (self) {
        latentDisplayModes = [[NSMutableDictionary alloc] init];
    }
    return self;
}
- (void)sendDisplaysChanged:(BOOL)activating {
    (void)activating;
    g_mock_send_displays_calls++;
}
- (void)applicationDidBecomeActive:(NSNotification *)note {
    (void)note;
    g_mock_did_become_active_calls++;
    [latentDisplayModes removeAllObjects];
    [self sendDisplaysChanged:YES];
}
- (void)cgDisplay:(uint32_t)display wasReconfiguredWithFlags:(uint32_t)flags {
    (void)display; (void)flags;
    [self sendDisplaysChanged:NO];
}
- (void)transformProcessToForeground:(BOOL)activateIfTransformed {
    g_mock_transform_fg_calls++;
    if (NSApp) {
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    }
    if (activateIfTransformed) {
        [self tryToActivateIgnoringOtherApps:YES];
    }
}
- (void)tryToActivateIgnoringOtherApps:(BOOL)ignore {
    (void)ignore;
    g_mock_try_activate_calls++;
}
@end
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -install_name "@rpath/winemac.so" \
  -o "$tmp/winemac.so" "$tmp/mock_ca_winemac.m"
codesign -fs - "$tmp/winemac.so" >/dev/null 2>&1

# Probe harness (mocks NSApplication activationPolicy in-process so it NEVER touches WindowServer focus)
cat > "$tmp/probe_winemac_cmdtab.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

static NSApplicationActivationPolicy g_sim_policy = NSApplicationActivationPolicyProhibited;

static NSApplicationActivationPolicy sim_activationPolicy(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_policy;
}
static BOOL sim_setActivationPolicy(id self, SEL _cmd, NSApplicationActivationPolicy pol) {
    (void)self; (void)_cmd;
    g_sim_policy = pol;
    return YES;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        const char *wm_path = getenv("TEST_MOCK_WINEMAC");
        const char *mode = getenv("TEST_WM_MODE");
        if (!wm_path || !mode) {
            fprintf(stderr, "missing TEST_MOCK_WINEMAC / TEST_WM_MODE\n");
            return 2;
        }
        (void)argc; (void)argv;

        /* Stub activationPolicy BEFORE touching NSApplication so real WindowServer focus is untouched. */
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(activationPolicy)),
                                 (IMP)sim_activationPolicy);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(setActivationPolicy:)),
                                 (IMP)sim_setActivationPolicy);
        [NSApplication sharedApplication];

        void *h = dlopen(wm_path, RTLD_NOW | RTLD_GLOBAL);
        if (!h) {
            fprintf(stderr, "dlopen(%s) failed: %s\n", wm_path, dlerror());
            return 3;
        }
        /* Post WillFinishLaunching (as Wine's [NSApp run] does after dlopen("winemac.so")). */
        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillFinishLaunchingNotification
                                                            object:NSApp];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];

        Class cls = objc_getClass("WineApplicationController");
        if (!cls) {
            fprintf(stderr, "missing WineApplicationController\n");
            return 4;
        }
        id ctrl = [[cls alloc] init];
        int *p_send = (int *)dlsym(h, "g_mock_send_displays_calls");
        int *p_act  = (int *)dlsym(h, "g_mock_did_become_active_calls");
        int *p_tf   = (int *)dlsym(h, "g_mock_transform_fg_calls");
        int *p_try  = (int *)dlsym(h, "g_mock_try_activate_calls");
        if (!p_send || !p_act || !p_tf || !p_try) return 5;

        if (strcmp(mode, "dedup") == 0) {
            for (int i = 0; i < 5; i++) {
                ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel_registerName("applicationDidBecomeActive:"), nil);
                ((void (*)(id, SEL, uint32_t, uint32_t))objc_msgSend)(
                    ctrl, sel_registerName("cgDisplay:wasReconfiguredWithFlags:"), 1U, 0U);
            }
            int after_noop = *p_send;
            int act_calls = *p_act;

            /* Seed latentDisplayModes to verify realized latent modes ALWAYS pass through. */
            Ivar iv = class_getInstanceVariable(cls, "latentDisplayModes");
            NSMutableDictionary *latent = iv ? object_getIvar(ctrl, iv) : nil;
            if (latent) {
                latent[@(1)] = @"latent-mode";
            }
            ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel_registerName("applicationDidBecomeActive:"), nil);
            int after_latent = *p_send;

            /* Next call with empty latentDisplayModes must be deduplicated again. */
            ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel_registerName("applicationDidBecomeActive:"), nil);
            int after_latent_noop = *p_send;

            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sel_registerName("transformProcessToForeground:"), YES);
            printf("DEDUP noop=%d act=%d latent=%d latent_noop=%d tf=%d try=%d pol=%ld\n",
                   after_noop, act_calls, after_latent, after_latent_noop,
                   *p_tf, *p_try, (long)g_sim_policy);
        } else if (strcmp(mode, "console") == 0) {
            int *ds_ptr = (int *)dlsym(RTLD_DEFAULT, "sil_dx12_direct_scanout_active");
            int ds_active = ds_ptr ? *ds_ptr : 0;
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sel_registerName("transformProcessToForeground:"), YES);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sel_registerName("tryToActivateIgnoringOtherApps:"), YES);
            printf("CONSOLE ds=%d tf=%d try=%d pol=%ld\n",
                   ds_active, *p_tf, *p_try, (long)g_sim_policy);
        } else {
            return 6;
        }
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -o "$tmp/probe_winemac_cmdtab" "$tmp/probe_winemac_cmdtab.m"
codesign -fs - "$tmp/probe_winemac_cmdtab" >/dev/null 2>&1

# Copy executable to real console/loader basenames to test exact argv[0]/argv[1] detection
for name in conhost.exe wineconsole.exe cmd.exe wine; do
  cp -f "$tmp/probe_winemac_cmdtab" "$tmp/$name"
  codesign -fs - "$tmp/$name" >/dev/null 2>&1
done

# 12a. dx12-direct-scanout DISPLAYS_CHANGED dedup + latent pass-through + opt-out
out_dd=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=dedup \
  DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_winemac_cmdtab" 'C:\bo7\cod25-cod.exe' 2>"$tmp/dd.err")
printf '%s\n' "$out_dd" | grep -Fq 'DEDUP noop=0 act=5 latent=1 latent_noop=1 tf=1 try=1 pol=0' \
  || fail "dx12-ds DISPLAYS_CHANGED dedup failed: stdout='$out_dd' stderr='$(cat "$tmp/dd.err")'"

out_dd_always=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=dedup \
  SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1 \
  DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_winemac_cmdtab" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
printf '%s\n' "$out_dd_always" | grep -Fq 'DEDUP noop=10 act=5 latent=11 latent_noop=12 tf=1 try=1 pol=0' \
  || fail "SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1 opt-out failed: $out_dd_always"

# 12b. dx12-direct-scanout console helpers (conhost.exe, wineconsole.exe, cmd.exe, wine conhost.exe):
#      Accessory policy (1), 0 orig foreground/activate calls, DS inactive (0), 0-byte stderr!
for cname in conhost.exe wineconsole.exe cmd.exe; do
  out_c=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=console \
    DYLD_INSERT_LIBRARIES="$dylib" "$tmp/$cname" 2>"$tmp/c.err")
  printf '%s\n' "$out_c" | grep -Fq 'CONSOLE ds=0 tf=0 try=0 pol=1' \
    || fail "dx12-ds $cname Accessory swizzle failed: stdout='$out_c' stderr='$(cat "$tmp/c.err")'"
  [ ! -s "$tmp/c.err" ] || fail "dx12-ds $cname emitted unexpected stderr: $(cat "$tmp/c.err")"
done
out_wine_c=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=console \
  DYLD_INSERT_LIBRARIES="$dylib" "$tmp/wine" 'C:\windows\system32\conhost.exe' 2>"$tmp/wc.err")
printf '%s\n' "$out_wine_c" | grep -Fq 'CONSOLE ds=0 tf=0 try=0 pol=1' \
  || fail "dx12-ds wine+conhost.exe Accessory swizzle failed: stdout='$out_wine_c' stderr='$(cat "$tmp/wc.err")'"
[ ! -s "$tmp/wc.err" ] || fail "dx12-ds wine+conhost.exe emitted unexpected stderr: $(cat "$tmp/wc.err")"

# Opt-out SIL_WINEMAC_REGULAR_CONHOST=1 restores stock Regular (0) policy
out_c_reg=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=console \
  SIL_WINEMAC_REGULAR_CONHOST=1 \
  DYLD_INSERT_LIBRARIES="$dylib" "$tmp/conhost.exe" 2>"$tmp/cr.err")
printf '%s\n' "$out_c_reg" | grep -Fq 'CONSOLE ds=0 tf=1 try=2 pol=0' \
  || fail "SIL_WINEMAC_REGULAR_CONHOST=1 opt-out failed: $out_c_reg"
[ ! -s "$tmp/cr.err" ] || fail "SIL_WINEMAC_REGULAR_CONHOST=1 emitted stderr: $(cat "$tmp/cr.err")"

# 12c. Coexistence with libmw4-runtime-arm64.dylib (both loaded -> zero double-swizzle)
if [ -n "${mw4_rt:-}" ] && [ -f "$mw4_rt" ]; then
  out_co_dd=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=dedup \
    DYLD_INSERT_LIBRARIES="$mw4_rt:$dylib" "$tmp/probe_winemac_cmdtab" 'C:\mw4\sp26\sp26-cod.exe' 2>/dev/null)
  printf '%s\n' "$out_co_dd" | grep -Fq 'DEDUP noop=0 act=5 latent=1 latent_noop=1 tf=1 try=1 pol=0' \
    || fail "mw4+dx12 coexistence DISPLAYS_CHANGED dedup failed: $out_co_dd"

  out_co_c=$(TEST_MOCK_WINEMAC="$tmp/winemac.so" TEST_WM_MODE=console \
    DYLD_INSERT_LIBRARIES="$mw4_rt:$dylib" "$tmp/conhost.exe" 2>"$tmp/coc.err")
  printf '%s\n' "$out_co_c" | grep -Fq 'CONSOLE ds=0 tf=0 try=0 pol=1' \
    || fail "mw4+dx12 coexistence conhost Accessory failed: stdout='$out_co_c' stderr='$(cat "$tmp/coc.err")'"
  [ ! -s "$tmp/coc.err" ] || fail "mw4+dx12 coexistence conhost emitted stderr: $(cat "$tmp/coc.err")"
fi
pass "CrossArch winemac.so DISPLAYS_CHANGED dedup (noop/latent/opt-out) + conhost/wineconsole/cmd Accessory swizzle + mw4 coexistence verified"

# ----------------------------------------------------------------------------
# 13. MW4 Direct Scanout two-window boot race re-arming + diagnostic logging
#     (splash layerA/winA -> main game layerB/winB via nextDrawable without closing
#     winA re-arms {250, 1500, 5000} ms settle timers; tiny aux layer ignored;
#     MW4_DIRECT_SCANOUT_LOG=1 emits pixelFormat/colorspace/EDR/presentationOptions)
# ----------------------------------------------------------------------------
if [ -n "${mw4_rt:-}" ] && [ -f "$mw4_rt" ]; then
  cat > "$tmp/probe_mw4_two_window_boot.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <stdio.h>

static BOOL g_sim_active = YES;
static NSApplicationPresentationOptions g_sim_pres = NSApplicationPresentationDefault;
static NSArray *g_sim_windows = nil;

static BOOL sim_isActive(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_active;
}
static NSApplicationPresentationOptions sim_presOptions(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_pres;
}
static void sim_setPresOptions(id self, SEL _cmd, NSApplicationPresentationOptions opts) {
    (void)self; (void)_cmd;
    g_sim_pres = opts;
}
static NSArray *sim_windows(id self, SEL _cmd) {
    (void)self; (void)_cmd;
    return g_sim_windows ?: @[];
}

@interface SimBootWindow : NSWindow {
    NSRect _simFrame;
}
- (instancetype)initWithScreenFrame:(NSRect)sf;
@end

@implementation SimBootWindow
- (instancetype)initWithScreenFrame:(NSRect)sf {
    self = [super initWithContentRect:sf
                            styleMask:NSWindowStyleMaskBorderless
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (self) {
        _simFrame = sf;
        self.releasedWhenClosed = NO;
    }
    return self;
}
- (BOOL)isVisible { return YES; }
- (BOOL)isMiniaturized { return NO; }
- (BOOL)isOnActiveSpace { return YES; }
- (NSRect)frame { return _simFrame; }
- (NSScreen *)screen { return [NSScreen mainScreen]; }
@end

static void dirty_win(NSWindow *win, CALayer *cl, CALayer *fl, CAMetalLayer *ml, id surf) {
    [win setBackgroundColor:[NSColor windowBackgroundColor]];
    ml.opaque = NO;
    cl.contents = surf;
    cl.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
    cl.masksToBounds = YES;
    fl.contents = surf;
    fl.backgroundColor = CGColorGetConstantColor(kCGColorWhite);
    fl.masksToBounds = YES;
}

static BOOL is_win_clean(NSWindow *win, CALayer *cl, CALayer *fl, CAMetalLayer *ml) {
    BOOL bgClear = (win.backgroundColor && [win.backgroundColor isEqual:[NSColor clearColor]]);
    return bgClear && ml.opaque &&
           cl.contents == nil && cl.backgroundColor == NULL && !cl.masksToBounds &&
           fl.contents == nil && fl.backgroundColor == NULL && !fl.masksToBounds;
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        NSScreen *scr = [NSScreen mainScreen];
        if (!scr) {
            printf("TWOWIN_SKIP_NO_SCREEN\n");
            return 0;
        }
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(isActive)),
                                 (IMP)sim_isActive);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(presentationOptions)),
                                 (IMP)sim_presOptions);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(setPresentationOptions:)),
                                 (IMP)sim_setPresOptions);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(windows)),
                                 (IMP)sim_windows);

        /* Window A (splash/first window) with CAMetalLayer mlA */
        SimBootWindow *winA = [[SimBootWindow alloc] initWithScreenFrame:scr.frame];
        NSView *cvA = winA.contentView;
        cvA.wantsLayer = YES;
        NSView *fvA = cvA.superview;
        fvA.wantsLayer = YES;
        NSView *mvA = [[NSView alloc] initWithFrame:cvA.bounds];
        CAMetalLayer *mlA = [CAMetalLayer layer];
        mlA.frame = mvA.bounds;
        mlA.bounds = mvA.bounds;
        mlA.drawableSize = scr.frame.size;
        mlA.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        mvA.layer = mlA;
        mvA.wantsLayer = YES;
        [cvA addSubview:mvA];
        g_sim_windows = @[winA];
        [winA layoutIfNeeded];

        /* First nextDrawable on splash layerA arms initial settle timers */
        (void)[mlA nextDrawable];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.35]];

        /* Window B (main game window) opens WITHOUT closing Window A */
        SimBootWindow *winB = [[SimBootWindow alloc] initWithScreenFrame:scr.frame];
        NSView *cvB = winB.contentView;
        cvB.wantsLayer = YES;
        NSView *fvB = cvB.superview;
        fvB.wantsLayer = YES;
        NSView *mvB = [[NSView alloc] initWithFrame:cvB.bounds];
        CAMetalLayer *mlB = [CAMetalLayer layer];
        mlB.frame = mvB.bounds;
        mlB.bounds = mvB.bounds;
        mlB.drawableSize = scr.frame.size;
        mlB.pixelFormat = MTLPixelFormatRGB10A2Unorm;
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        if (srgb) {
            mlB.colorspace = srgb;
            CGColorSpaceRelease(srgb);
        }
        mvB.layer = mlB;
        mvB.wantsLayer = YES;
        [cvB addSubview:mvB];
        g_sim_windows = @[winA, winB];
        [winB layoutIfNeeded];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];

        id surfB = [[NSObject alloc] init];
        g_sim_pres = NSApplicationPresentationDefault;
        dirty_win(winB, cvB.layer, fvB.layer, mlB, surfB);

        /* nextDrawable on new main-window layerB MUST re-arm {0, 250, 1500, 5000} ms timers */
        (void)[mlB nextDrawable];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        BOOL clean_t0 = is_win_clean(winB, cvB.layer, fvB.layer, mlB);

        /* Simulate winemac.so re-dirtying winB at +80ms and a tiny aux layer calling nextDrawable.
         * The re-armed +250ms timer MUST re-clear winB backing and restore HideDock|HideMenuBar. */
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.04]];
        dirty_win(winB, cvB.layer, fvB.layer, mlB, surfB);
        g_sim_pres = NSApplicationPresentationDefault;

        CAMetalLayer *mlSmall = [CAMetalLayer layer];
        mlSmall.drawableSize = CGSizeMake(320, 200);
        (void)[mlSmall nextDrawable];

        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.30]];
        BOOL clean_t250 = is_win_clean(winB, cvB.layer, fvB.layer, mlB);
        BOOL pres_ok = ((g_sim_pres & (NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar)) ==
                        (NSApplicationPresentationHideDock | NSApplicationPresentationHideMenuBar));

        printf("TWOWIN t0=%d t250=%d pres=%d pf=%lu\n",
               clean_t0, clean_t250, pres_ok, (unsigned long)mlB.pixelFormat);
    }
    return 0;
}
EOF
  clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
    -framework AppKit -framework QuartzCore -framework Metal \
    -o "$tmp/probe_mw4_two_window_boot" "$tmp/probe_mw4_two_window_boot.m"
  codesign -fs - "$tmp/probe_mw4_two_window_boot" >/dev/null 2>&1

  tw_out=$(DYLD_INSERT_LIBRARIES="$mw4_rt" MW4_DIRECT_SCANOUT_LOG=1 "$tmp/probe_mw4_two_window_boot" 'C:\mw4\sp26\sp26-cod.exe' 2>"$tmp/tw.err")
  if printf '%s\n' "$tw_out" | grep -Fq 'TWOWIN_SKIP_NO_SCREEN'; then
    pass "MW4 two-window boot race test skipped (no NSScreen available)"
  else
    printf '%s\n' "$tw_out" | grep -Fq 'TWOWIN t0=1 t250=1 pres=1 pf=80' \
      || fail "MW4 two-window boot race re-arm failed: stdout='$tw_out' stderr='$(cat "$tmp/tw.err")'"
    grep -Fq '[mw4-rt][ds] arming settle timers (layer-changed' "$tmp/tw.err" \
      || fail "MW4 two-window boot missing layer-changed re-arm log: $(cat "$tmp/tw.err")"
    grep -Fq '[mw4-rt][ds] arming settle timers (window-changed' "$tmp/tw.err" \
      || fail "MW4 two-window boot missing window-changed re-arm log: $(cat "$tmp/tw.err")"
    grep -Fq '[mw4-rt][ds] window transitioned ' "$tmp/tw.err" \
      || fail "MW4 two-window boot missing window transition log: $(cat "$tmp/tw.err")"
    tw_250_count=$(grep -Ec '^\[mw4-rt\]\[ds\] settle re-enforce \+250ms \((layer-changed|window-changed)\)$' "$tmp/tw.err" || true)
    [ "$tw_250_count" -eq 1 ] \
      || fail "MW4 two-window boot expected exactly 1 superseded +250ms settle log (got $tw_250_count): $(cat "$tmp/tw.err")"
    grep -Eq '\[mw4-rt\]\[ds\] state:.*pixelFormat=80 colorspace=kCGColorSpaceSRGB wantsExtendedDynamicRangeContent=0 presentationOptions=0x' "$tmp/tw.err" \
      || fail "MW4 Direct Scanout state diagnostic log missing expected fields: $(cat "$tmp/tw.err")"
    pass "MW4 two-window boot race re-arm (layerA->layerB +250ms recovery, small aux ignored) and Direct Scanout diagnostic logging verified"
  fi
fi

# ----------------------------------------------------------------------------
# 14. CrossArch winemac.so setMode:forDisplay: no-mode-capture guard
#     (eliminates CGCaptureAllDisplays() / built-in display blackout) + iw8x opt-outs
# ----------------------------------------------------------------------------
run_ds_check 'C:\iw8x\game_dx12_ship_replay.exe' "$WANT_ACTIVE" armed SIL_DIRECT_SCANOUT_EXE="game_dx12_ship_replay.exe,ModernWarfare.exe" SIL_REFLEX_APP=iw8x
run_ds_check 'C:\iw8x\game_dx12_ship_replay.exe' "$WANT_INACTIVE" silent SIL_DIRECT_SCANOUT_EXE="game_dx12_ship_replay.exe,ModernWarfare.exe" SIL_REFLEX_APP=iw8x IW8X_DIRECT_SCANOUT=0
run_ds_check 'C:\iw8x\ModernWarfare.exe' "$WANT_INACTIVE" silent SIL_DIRECT_SCANOUT_EXE="game_dx12_ship_replay.exe,ModernWarfare.exe" SIL_REFLEX_APP=iw8x IW8X_DIRECT_SCANOUT=0
run_ds_check 'C:\iw8x\ModernWarfare.exe' "$WANT_NO_BGRA8" armed SIL_DIRECT_SCANOUT_EXE="game_dx12_ship_replay.exe,ModernWarfare.exe" SIL_REFLEX_APP=iw8x IW8X_DIRECT_SCANOUT_BGRA8=0

cat > "$tmp/probe_setmode_guard.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <stdio.h>

static int g_orig_setmode_calls = 0;

@interface WineApplicationController : NSObject
- (BOOL)setMode:(CGDisplayModeRef)mode forDisplay:(CGDirectDisplayID)displayID;
@end

@implementation WineApplicationController
- (BOOL)setMode:(CGDisplayModeRef)mode forDisplay:(CGDirectDisplayID)displayID {
    (void)mode;
    (void)displayID;
    g_orig_setmode_calls++;
    return YES;
}
@end

int main(void) {
    @autoreleasepool {
        CGDirectDisplayID mainDisp = CGMainDisplayID();
        CGDisplayModeRef cur = CGDisplayCopyDisplayMode(mainDisp);
        if (!cur) {
            printf("SETMODE_SKIP_NO_DISPLAY\n");
            return 0;
        }
        WineApplicationController *ctrl = [[WineApplicationController alloc] init];
        BOOL ok = [ctrl setMode:cur forDisplay:mainDisp];
        CGDisplayModeRelease(cur);
        printf("SETMODE ok=%d orig_calls=%d\n", ok ? 1 : 0, g_orig_setmode_calls);
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -framework CoreGraphics \
  -o "$tmp/probe_setmode_guard" "$tmp/probe_setmode_guard.m"
codesign -fs - "$tmp/probe_setmode_guard" >/dev/null 2>&1

sm_def=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_DIRECT_SCANOUT_LOG=1 "$tmp/probe_setmode_guard" 'C:\bo7\cod25\cod25-cod.exe' 2>"$tmp/sm_def.err")
if printf '%s\n' "$sm_def" | grep -Fq 'SETMODE_SKIP_NO_DISPLAY'; then
  pass "winemac setMode:forDisplay: guard test skipped (no active display)"
else
  printf '%s\n' "$sm_def" | grep -Fq 'SETMODE ok=1 orig_calls=0' \
    || fail "dx12-ds setMode:forDisplay: guard failed (expected orig_calls=0): stdout='$sm_def' stderr='$(cat "$tmp/sm_def.err")'"
  grep -Fq 'armed CrossArch winemac setMode:forDisplay: no-capture guard' "$tmp/sm_def.err" \
    || fail "dx12-ds missing setMode:forDisplay: arm log: $(cat "$tmp/sm_def.err")"

  sm_sup=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_WINEMAC_SUPPRESS_MODE_SET=1 "$tmp/probe_setmode_guard" 'C:\bo7\cod25\cod25-cod.exe' 2>/dev/null)
  printf '%s\n' "$sm_sup" | grep -Fq 'SETMODE ok=1 orig_calls=0' \
    || fail "SIL_WINEMAC_SUPPRESS_MODE_SET=1 failed: $sm_sup"

  sm_allow=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_WINEMAC_ALLOW_MODE_CAPTURE=1 "$tmp/probe_setmode_guard" 'C:\bo7\cod25\cod25-cod.exe' 2>/dev/null)
  printf '%s\n' "$sm_allow" | grep -Fq 'SETMODE ok=1 orig_calls=1' \
    || fail "SIL_WINEMAC_ALLOW_MODE_CAPTURE=1 opt-out failed: $sm_allow"

  if [ -n "${mw4_rt:-}" ] && [ -f "$mw4_rt" ]; then
    sm_mw4=$(DYLD_INSERT_LIBRARIES="$mw4_rt" MW4_DIRECT_SCANOUT_LOG=1 "$tmp/probe_setmode_guard" 'C:\mw4\sp26\sp26-cod.exe' 2>"$tmp/sm_mw4.err")
    printf '%s\n' "$sm_mw4" | grep -Fq 'SETMODE ok=1 orig_calls=0' \
      || fail "mw4-rt setMode:forDisplay: guard failed: stdout='$sm_mw4' stderr='$(cat "$tmp/sm_mw4.err")'"
  fi
  pass "CrossArch winemac setMode:forDisplay: no-capture guard (dx12-ds + mw4-rt + suppress + opt-out) and iw8x opt-outs verified"
fi

echo "ALL DX12 DIRECT SCANOUT TESTS PASSED"
