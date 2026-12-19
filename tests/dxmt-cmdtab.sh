#!/bin/bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WINEMETAL="$ROOT/kit/payload/dxmt/x86_64-unix/winemetal.so"
IW6_FOCUS="$ROOT/kit/payload/iw6/iw6-focus"
PATCH="$ROOT/kit/patches/dxmt-occlusion-cmdtab-v0.80.patch"
OLD_WINEMETAL_UUID="6AADCFDF-34D0-392A-894D-F4C0B2972826"
PREV_WINEMETAL_UUID="FA95B6F0-A36F-325B-BBE0-D17BFAC34DD3"
PRIOR_WINEMETAL_UUID="44AFFB2D-D50B-3D0C-A7C5-52FD1E148C77"
PREV2_WINEMETAL_UUID="3853386B-8363-3F17-9C70-E4B7487747F1"

pass() { printf '  PASS: %s\n' "$1"; }
fail() { printf '  FAIL: %s\n' "$1" >&2; exit 1; }

echo "=== Part 1: Binary, patch, and metadata invariants ==="

[ -f "$PATCH" ] && [ -s "$PATCH" ] || fail "missing or empty $PATCH"
grep -Fq 'src/winemetal/unix/winemetal_unix.c' "$PATCH" || fail "patch does not touch winemetal_unix.c"
grep -Fq 'SIL_DXMT_OCCLUSION_GUARD' "$PATCH" || fail "patch missing SIL_DXMT_OCCLUSION_GUARD"
grep -Fq 'NSApplicationWillHideNotification' "$PATCH" || fail "patch missing NSApplicationWillHideNotification"
pass "dxmt-occlusion-cmdtab-v0.80.patch present and well-formed (includes WillHide)"

[ -x "$WINEMETAL" ] || fail "$WINEMETAL missing or not executable"
lipo -verify_arch x86_64 "$WINEMETAL" || fail "winemetal.so is not x86_64"
[[ "$(lipo -info "$WINEMETAL")" == *"Non-fat file:"*"is architecture: x86_64" ]] || fail "winemetal.so must be thin x86_64"
pass "winemetal.so is thin x86_64 and executable"

wm_id=$(otool -D "$WINEMETAL" | tail -n 1)
[ "$wm_id" = "@rpath/winemetal.so" ] || fail "winemetal.so install_name='$wm_id' (expected @rpath/winemetal.so)"
pass "winemetal.so install_name is @rpath/winemetal.so"

wm_minos=$(otool -l "$WINEMETAL" | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos/{print $2; exit}')
[ -n "$wm_minos" ] || fail "could not read winemetal.so minos"
awk -v v="$wm_minos" 'BEGIN { exit !(v + 0 <= 15.0) }' || fail "winemetal.so minos=$wm_minos (> 15.0)"
pass "winemetal.so minos=$wm_minos (<= 15.0)"

wm_uuid=$(otool -l "$WINEMETAL" | awk '/cmd LC_UUID/{f=1} f && /uuid/{print $2; exit}')
[ -n "$wm_uuid" ] || fail "could not read winemetal.so LC_UUID"
[ "$wm_uuid" != "$OLD_WINEMETAL_UUID" ] && [ "$wm_uuid" != "$PREV_WINEMETAL_UUID" ] && [ "$wm_uuid" != "$PRIOR_WINEMETAL_UUID" ] && [ "$wm_uuid" != "$PREV2_WINEMETAL_UUID" ] || fail "winemetal.so LC_UUID unchanged ($wm_uuid)"
wm_uuid_hex=$(printf '%s' "$wm_uuid" | tr -d '-' | tr '[:upper:]' '[:lower:]')
prev2_uuid_hex=$(printf '%s' "$PREV2_WINEMETAL_UUID" | tr -d '-' | tr '[:upper:]' '[:lower:]')
grep -Fq "$prev2_uuid_hex" "$ROOT/kit/tools/sync-dxmt.sh" || fail "sync-dxmt.sh missing prior winemetal.so UUID $prev2_uuid_hex"
grep -Fq "$wm_uuid_hex" "$ROOT/kit/tools/sync-dxmt.sh" || fail "sync-dxmt.sh missing current winemetal.so UUID $wm_uuid_hex"
pass "winemetal.so LC_UUID changed ($PREV2_WINEMETAL_UUID -> $wm_uuid) and allowlisted in sync-dxmt.sh"

codesign --verify --strict "$WINEMETAL" || fail "winemetal.so codesign --verify --strict failed"
pass "winemetal.so strict ad-hoc codesign valid"

wm_leaks=$(strings -a "$WINEMETAL" | grep -E '/Users/|/private/' || true)
[ -z "$wm_leaks" ] || fail "winemetal.so contains path leaks: $wm_leaks"
pass "winemetal.so has zero /Users/ or /private/ path leaks"

LC_ALL=C grep -aFq 'SIL_DXMT_OCCLUSION_GUARD' "$WINEMETAL" || fail "winemetal.so missing SIL_DXMT_OCCLUSION_GUARD"
wm_exports=$(nm -gU "$WINEMETAL")
for sym in ___wine_unix_call_funcs ___wine_unix_call_wow64_funcs _SM50Initialize _SM50Compile _air_msad _air_samplepos _air_tessellation; do
  grep -Eq " ${sym}\$" <<< "$wm_exports" || fail "winemetal.so missing export $sym"
done
wm_imports=$(nm -u "$WINEMETAL")
for sym in _NSApplicationWillHideNotification _NSApplicationDidHideNotification _NSApplicationWillUnhideNotification _NSApplicationDidUnhideNotification _NSApplicationDidResignActiveNotification _NSApplicationWillBecomeActiveNotification _NSApplicationDidBecomeActiveNotification _NSWindowDidChangeOcclusionStateNotification _NSWindowWillCloseNotification; do
  grep -Eq "^${sym}\$" <<< "$wm_imports" || fail "winemetal.so missing AppKit import $sym"
done
pass "winemetal.so exports, AppKit lifecycle imports (incl. WillHide), and SIL_DXMT_OCCLUSION_GUARD verified"

[ -x "$IW6_FOCUS" ] || fail "$IW6_FOCUS missing or not executable"
lipo -verify_arch arm64 "$IW6_FOCUS" || fail "iw6-focus is not arm64"
[[ "$(lipo -info "$IW6_FOCUS")" == *"Non-fat file:"*"is architecture: arm64" ]] || fail "iw6-focus must be thin arm64"
iw_minos=$(otool -l "$IW6_FOCUS" | awk '/cmd LC_BUILD_VERSION/{f=1} f && /minos/{print $2; exit}')
[ -n "$iw_minos" ] || fail "could not read iw6-focus minos"
awk -v v="$iw_minos" 'BEGIN { exit !(v + 0 <= 15.0) }' || fail "iw6-focus minos=$iw_minos (> 15.0)"
codesign --verify --strict "$IW6_FOCUS" || fail "iw6-focus codesign --verify --strict failed"
iw_leaks=$(strings -a "$IW6_FOCUS" | grep -E '/Users/|/private/' || true)
[ -z "$iw_leaks" ] || fail "iw6-focus contains path leaks: $iw_leaks"
LC_ALL=C grep -aFq 'SIL_HIDE_ON_DEACTIVATE' "$IW6_FOCUS" || fail "iw6-focus missing SIL_HIDE_ON_DEACTIVATE"
pass "iw6-focus arm64, minos=$iw_minos, strict codesign, 0 leaks, SIL_HIDE_ON_DEACTIVATE verified"

echo "=== Part 2: Runtime x86_64 dlopen harness against winemetal.so ==="

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/ntdll_stub.c" <<'EOF'
#include <stdint.h>
int NtSetEvent(void *handle, int32_t *prev) {
  (void)handle;
  if (prev) *prev = 0;
  return 0;
}
EOF

cat > "$TMP/winemac_stub.c" <<'EOF'
/* Empty stub for @rpath/winemac.so; harness exports macdrv_functions via RTLD_DEFAULT. */
void _sil_winemac_stub_anchor(void) {}
EOF

cat > "$TMP/harness.m" <<'EOF'
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

typedef int NTSTATUS;
typedef uint64_t obj_handle_t;
typedef NTSTATUS (*unixcall_fn)(void *);

#pragma pack(push, 8)
struct unixcall_generic_obj_noret {
  obj_handle_t handle;
};
struct unixcall_generic_obj_obj_ret {
  obj_handle_t handle;
  obj_handle_t ret;
};
struct unixcall_generic_obj_obj_double_noret {
  obj_handle_t handle;
  obj_handle_t arg0;
  double arg1;
};
struct unixcall_create_metal_view_from_hwnd {
  uint64_t hwnd;
  obj_handle_t device;
  obj_handle_t ret_view;
  obj_handle_t ret_layer;
};
#pragma pack(pop)

@interface MockWindow : NSWindow
@property (nonatomic, assign) NSWindowOcclusionState mockOcclusion;
@end
@implementation MockWindow
- (NSWindowOcclusionState)occlusionState {
  return self.mockOcclusion;
}
@end

@interface MockView : NSView
@property (nonatomic, assign) MockWindow *mockWin;
@property (nonatomic, assign) id mockLayer;
@end
@implementation MockView
- (NSWindow *)window {
  return self.mockWin;
}
@end

@interface MockLayer : NSObject
@property (nonatomic, assign) int nextDrawableCalls;
@property (nonatomic, assign) id sentinelDrawable;
- (id)nextDrawable;
@end
@implementation MockLayer
- (id)nextDrawable {
  self.nextDrawableCalls++;
  return self.sentinelDrawable;
}
@end

@interface MockCmdBuf : NSObject
@property (nonatomic, assign) int plainPresentCalls;
@property (nonatomic, assign) int minDurationPresentCalls;
@property (nonatomic, assign) double lastDuration;
- (void)presentDrawable:(id)drawable;
- (void)presentDrawable:(id)drawable afterMinimumDuration:(CFTimeInterval)duration;
@end
@implementation MockCmdBuf
- (void)presentDrawable:(id)drawable {
  (void)drawable;
  self.plainPresentCalls++;
}
- (void)presentDrawable:(id)drawable afterMinimumDuration:(CFTimeInterval)duration {
  (void)drawable;
  self.minDurationPresentCalls++;
  self.lastDuration = duration;
}
@end

struct macdrv_win_data {
  void *hwnd;
  void *cocoa_window;
  void *cocoa_view;
  void *client_cocoa_view;
};
struct macdrv_functions_t {
  void (*macdrv_init_display_devices)(int);
  struct macdrv_win_data *(*get_win_data)(void *hwnd);
  void (*release_win_data)(struct macdrv_win_data *data);
  void *(*macdrv_get_cocoa_window)(void *hwnd, int require_on_screen);
  void *(*macdrv_create_metal_device)(void);
  void (*macdrv_release_metal_device)(void *d);
  void *(*macdrv_view_create_metal_view)(void *v, void *d);
  void *(*macdrv_view_get_metal_layer)(void *v);
  void (*macdrv_view_release_metal_view)(void *v);
  void (*on_main_thread)(dispatch_block_t b);
};

static struct macdrv_win_data g_win_data;
static MockView *g_mock_view = nil;
static int g_release_view_calls = 0;

static struct macdrv_win_data *mock_get_win_data(void *hwnd) {
  g_win_data.hwnd = hwnd;
  g_win_data.client_cocoa_view = g_mock_view;
  return &g_win_data;
}
static void mock_release_win_data(struct macdrv_win_data *data) { (void)data; }
static void *mock_create_metal_view(void *v, void *d) { (void)d; return v; }
static void *mock_get_metal_layer(void *v) { return ((MockView *)v).mockLayer; }
static void mock_release_metal_view(void *v) { (void)v; g_release_view_calls++; }

__attribute__((visibility("default")))
struct macdrv_functions_t macdrv_functions = {
  .get_win_data = mock_get_win_data,
  .release_win_data = mock_release_win_data,
  .macdrv_view_create_metal_view = mock_create_metal_view,
  .macdrv_view_get_metal_layer = mock_get_metal_layer,
  .macdrv_view_release_metal_view = mock_release_metal_view,
};

static double now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static void *unhide_after_3ms(void *arg) {
  (void)arg;
  usleep(3000);
  [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillUnhideNotification object:nil];
  return NULL;
}

#define CHECK(cond, msg) do { \
  if (!(cond)) { \
    fprintf(stderr, "ASSERT FAILED: %s (line %d)\n", (msg), __LINE__); \
    return 1; \
  } \
} while (0)

int main(int argc, char **argv) {
  @autoreleasepool {
    if (argc < 3) {
      fprintf(stderr, "usage: %s <winemetal.so> <guard|bypass>\n", argv[0]);
      return 2;
    }
    const char *so_path = argv[1];
    int expect_bypass = (strcmp(argv[2], "bypass") == 0);

    void *h = dlopen(so_path, RTLD_NOW | RTLD_LOCAL);
    if (!h) {
      fprintf(stderr, "dlopen(%s) failed: %s\n", so_path, dlerror());
      return 1;
    }
    unixcall_fn *funcs = (unixcall_fn *)dlsym(h, "__wine_unix_call_funcs");
    CHECK(funcs != NULL, "dlsym __wine_unix_call_funcs");

    unixcall_fn fn_present_min = funcs[48];
    unixcall_fn fn_next_drawable = funcs[67];
    unixcall_fn fn_create_view = funcs[72];
    unixcall_fn fn_release_view = funcs[73];
    CHECK(fn_present_min && fn_next_drawable && fn_create_view && fn_release_view, "unixcall slots non-null");

    /* Create mock window/view/layer/cmdbuf on main thread */
    MockWindow *win = [[MockWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100)
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered
                                                        defer:YES];
    win.mockOcclusion = NSWindowOcclusionStateVisible;
    NSObject *sentinel = [[NSObject alloc] init];
    MockLayer *layer = [[MockLayer alloc] init];
    layer.sentinelDrawable = sentinel;
    MockView *view = [[MockView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
    view.mockWin = win;
    view.mockLayer = layer;
    g_mock_view = view;
    MockCmdBuf *cmdbuf = [[MockCmdBuf alloc] init];

    /* Register layer/view through real _CreateMetalViewFromHWND (on main thread -> synchronous observer attach) */
    struct unixcall_create_metal_view_from_hwnd cv = { .hwnd = 0x1234, .device = 0x5678, .ret_view = 0, .ret_layer = 0 };
    CHECK(fn_create_view(&cv) == 0, "CreateMetalViewFromHWND status");
    CHECK(cv.ret_view == (obj_handle_t)view, "CreateMetalViewFromHWND ret_view");
    CHECK(cv.ret_layer == (obj_handle_t)layer, "CreateMetalViewFromHWND ret_layer");

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];

    /* 1. Optimistic visible + active: real nextDrawable and real presentDrawable:afterMinimumDuration: */
    struct unixcall_generic_obj_obj_ret nd = { .handle = (obj_handle_t)layer, .ret = 0 };
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable visible status");
    CHECK(nd.ret == (obj_handle_t)sentinel, "nextDrawable visible returns sentinel");
    CHECK(layer.nextDrawableCalls == 1, "nextDrawable visible called real selector");

    struct unixcall_generic_obj_obj_double_noret pm = { .handle = (obj_handle_t)cmdbuf, .arg0 = (obj_handle_t)sentinel, .arg1 = 0.00575 };
    CHECK(fn_present_min(&pm) == 0, "presentMin active status");
    CHECK(cmdbuf.minDurationPresentCalls == 1 && cmdbuf.plainPresentCalls == 0, "presentMin active uses afterMinimumDuration");

    if (expect_bypass) {
      /* Kill switch SIL_DXMT_OCCLUSION_GUARD=0: will-hide + hidden + occluded + inactive MUST all bypass */
      [nc postNotificationName:NSApplicationWillHideNotification object:nil];
      [nc postNotificationName:NSApplicationDidHideNotification object:nil];
      [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
      win.mockOcclusion = 0;
      [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];

      nd.ret = 0;
      CHECK(fn_next_drawable(&nd) == 0, "bypass nextDrawable status");
      CHECK(nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 2, "bypass calls real nextDrawable even when hidden/occluded");
      CHECK(fn_present_min(&pm) == 0, "bypass presentMin status");
      CHECK(cmdbuf.minDurationPresentCalls == 2 && cmdbuf.plainPresentCalls == 0, "bypass keeps afterMinimumDuration even when inactive");
      printf("  HARNESS PASS: SIL_DXMT_OCCLUSION_GUARD=0 bypass verified\n");
      return 0;
    }

    /* 2. App hidden: returns 0 without calling real nextDrawable, bounded backoff (< 50 ms) */
    [nc postNotificationName:NSApplicationDidHideNotification object:nil];
    double t0 = now_ms();
    nd.ret = 0xdeadbeef;
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable hidden status");
    double dt = now_ms() - t0;
    CHECK(nd.ret == 0, "nextDrawable hidden returns 0");
    CHECK(layer.nextDrawableCalls == 1, "nextDrawable hidden skipped real selector");
    CHECK(dt >= 5.0 && dt < 150.0, "nextDrawable hidden bounded backoff 5..150ms");

    /* 2b. Refocus early wakeup mid-backoff (WillUnhide wakes within <= 2 ms and acquires real drawable) */
    pthread_t tid;
    CHECK(pthread_create(&tid, NULL, unhide_after_3ms, NULL) == 0, "spawn unhide thread");
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable unhide-wakeup status");
    pthread_join(tid, NULL);
    CHECK(nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 2, "nextDrawable woke early on WillUnhide and returned sentinel");

    /* 2c. WillHide while active (Cmd+H / game.hide() teardown race): MUST skip immediately BEFORE DidHide/DidResignActive,
           and DidUnhide + DidBecomeActive MUST immediately restore real drawables (< 2 ms). */
    [nc postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 3, "active before WillHide acquires drawable");
    [nc postNotificationName:NSApplicationWillHideNotification object:nil];
    t0 = now_ms();
    nd.ret = 0xdeadbeef;
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable will-hide status");
    dt = now_ms() - t0;
    CHECK(nd.ret == 0, "nextDrawable will-hide returns 0");
    CHECK(layer.nextDrawableCalls == 3, "nextDrawable will-hide skipped real selector immediately");
    CHECK(dt >= 5.0 && dt < 150.0, "nextDrawable will-hide bounded backoff 5..150ms");
    [nc postNotificationName:NSApplicationDidUnhideNotification object:nil];
    [nc postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    t0 = now_ms();
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable post-will-hide refocus status");
    dt = now_ms() - t0;
    CHECK(nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 4, "DidUnhide+DidBecomeActive restores real drawable");
    CHECK(dt < 2.0, "post-will-hide refocus does not enter backoff (< 2 ms)");

    /* 3. Genuine per-window occlusion while INACTIVE + unhidden */
    [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
    win.mockOcclusion = 0;
    [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];
    nd.ret = 0xdeadbeef;
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable inactive+occluded status");
    CHECK(nd.ret == 0 && layer.nextDrawableCalls == 4, "nextDrawable inactive+occluded returns 0 without blocking");

    /* 3b. WillBecomeActive clears occlusion optimistically for instant first refocus frame */
    [nc postNotificationName:NSApplicationWillBecomeActiveNotification object:nil];
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0, "nextDrawable refocus status");
    CHECK(nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 5, "WillBecomeActive restores immediate nextDrawable");

    /* 3c. Direct un-occlusion via NSWindowDidChangeOcclusionStateNotification while still inactive */
    [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
    win.mockOcclusion = 0;
    [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];
    nd.ret = 0xdeadbeef;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == 0, "re-occluded while inactive returns 0");
    win.mockOcclusion = NSWindowOcclusionStateVisible;
    [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 6, "un-occluded restores nextDrawable");

    /* 3d. REGRESSION (#249): stale NSWindowDidChangeOcclusionState(0) arriving AFTER DidBecomeActive
           MUST NEVER skip/sleep while active AND MUST NOT poison the slot for a later ResignActive! */
    [nc postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    win.mockOcclusion = 0;
    [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];
    t0 = now_ms();
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0, "stale occlusion while active status");
    dt = now_ms() - t0;
    CHECK(nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 7, "stale occlusion while active STILL acquires real drawable");
    CHECK(dt < 2.0, "stale occlusion while active does NOT enter usleep backoff");
    [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 8, "stale occlusion while active did NOT poison subsequent ResignActive");

    /* 4. Inactive + visible (e.g. HIDE_ON_CMDTAB=0 / OBS / Discord): nextDrawable still runs, presentMin downgrades to plain presentDrawable */
    win.mockOcclusion = NSWindowOcclusionStateVisible;
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 9, "inactive+visible keeps calling nextDrawable");
    CHECK(fn_present_min(&pm) == 0, "presentMin inactive status");
    CHECK(cmdbuf.plainPresentCalls == 1 && cmdbuf.minDurationPresentCalls == 1, "inactive+visible downgrades afterMinimumDuration to plain presentDrawable");

    /* 4b. Reactivate restores presentDrawable:afterMinimumDuration: */
    [nc postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    CHECK(fn_present_min(&pm) == 0, "presentMin reactivated status");
    CHECK(cmdbuf.minDurationPresentCalls == 2 && cmdbuf.plainPresentCalls == 1, "reactivated restores afterMinimumDuration");

    /* 4c. Self-heal late window attach + initial [win occlusionState] seeding on inactive nil drawable */
    MockWindow *lateWin = [[MockWindow alloc] initWithContentRect:NSMakeRect(0, 0, 100, 100)
                                                        styleMask:NSWindowStyleMaskBorderless
                                                          backing:NSBackingStoreBuffered
                                                            defer:YES];
    lateWin.mockOcclusion = 0;
    MockLayer *lateLayer = [[MockLayer alloc] init];
    lateLayer.sentinelDrawable = nil;
    MockView *lateView = [[MockView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
    lateView.mockWin = nil;
    lateView.mockLayer = lateLayer;
    g_mock_view = lateView;
    struct unixcall_create_metal_view_from_hwnd cv2 = { .hwnd = 0x2234, .device = 0x5678, .ret_view = 0, .ret_layer = 0 };
    CHECK(fn_create_view(&cv2) == 0 && cv2.ret_layer == (obj_handle_t)lateLayer, "late-attach CreateMetalViewFromHWND");
    lateView.mockWin = lateWin;
    [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
    struct unixcall_generic_obj_obj_ret nd2 = { .handle = (obj_handle_t)lateLayer, .ret = 0xdeadbeef };
    CHECK(fn_next_drawable(&nd2) == 0 && nd2.ret == 0 && lateLayer.nextDrawableCalls == 1, "inactive nil drawable triggers late observer attach");
    lateLayer.sentinelDrawable = sentinel;
    nd2.ret = 0xdeadbeef;
    CHECK(fn_next_drawable(&nd2) == 0 && nd2.ret == 0 && lateLayer.nextDrawableCalls == 1, "self-healed observer seeded occluded=1 and skipped real selector");
    [nc postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    t0 = now_ms();
    nd2.ret = 0;
    CHECK(fn_next_drawable(&nd2) == 0 && nd2.ret == (obj_handle_t)sentinel && lateLayer.nextDrawableCalls == 2, "activation overrides seeded late-attach occlusion");
    CHECK(now_ms() - t0 < 2.0, "late-attach activation immediate (< 2 ms)");
    struct unixcall_generic_obj_noret rv2 = { .handle = (obj_handle_t)lateView };
    CHECK(fn_release_view(&rv2) == 0 && g_release_view_calls == 1, "ReleaseMetalView unregisters lateView cleanly");
    g_mock_view = view;

    /* 4d. Premature WillUnhide/DidUnhide while !active MUST stay occluded until DidBecomeActive */
    [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
    win.mockOcclusion = 0;
    [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];
    [nc postNotificationName:NSApplicationWillHideNotification object:nil];
    [nc postNotificationName:NSApplicationDidHideNotification object:nil];
    [nc postNotificationName:NSApplicationWillUnhideNotification object:nil];
    [nc postNotificationName:NSApplicationDidUnhideNotification object:nil];
    nd.ret = 0xdeadbeef;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == 0 && layer.nextDrawableCalls == 9, "premature WillUnhide/DidUnhide while !active stays occluded and skips real nextDrawable");
    [nc postNotificationName:NSApplicationDidBecomeActiveNotification object:nil];
    t0 = now_ms();
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 10, "DidBecomeActive after premature unhide immediately restores nextDrawable");
    CHECK(now_ms() - t0 < 2.0, "DidBecomeActive after premature unhide immediate (< 2 ms)");

    /* 5. Clean unregister via _ReleaseMetalView: window notifications afterward must not crash or occlude */
    struct unixcall_generic_obj_noret rv = { .handle = (obj_handle_t)view };
    CHECK(fn_release_view(&rv) == 0 && g_release_view_calls == 2, "ReleaseMetalView unregisters cleanly");
    [nc postNotificationName:NSApplicationDidResignActiveNotification object:nil];
    win.mockOcclusion = 0;
    [nc postNotificationName:NSWindowDidChangeOcclusionStateNotification object:win];
    [nc postNotificationName:NSWindowWillCloseNotification object:win];
    nd.ret = 0;
    CHECK(fn_next_drawable(&nd) == 0 && nd.ret == (obj_handle_t)sentinel && layer.nextDrawableCalls == 11, "unregistered layer unaffected by stale window notifications");

    printf("  HARNESS PASS: all 9 runtime guard cases verified (hidden/early-wakeup/will-hide-active/inactive-occluded/stale-active-occlusion/inactive-downgrade/late-attach-self-heal/premature-unhide-inactive/unregister)\n");
    return 0;
  }
}
EOF

clang -arch x86_64 -mmacosx-version-min=14.0 -dynamiclib \
  -Wl,-install_name,@rpath/ntdll.so \
  -o "$TMP/ntdll.so" "$TMP/ntdll_stub.c"
clang -arch x86_64 -mmacosx-version-min=14.0 -dynamiclib \
  -Wl,-install_name,@rpath/winemac.so \
  -o "$TMP/winemac.so" "$TMP/winemac_stub.c"
clang -arch x86_64 -mmacosx-version-min=14.0 -O2 -ObjC -fblocks \
  -Wall -Wextra -Werror \
  -framework Cocoa -framework QuartzCore \
  -Wl,-rpath,"$TMP" \
  -o "$TMP/harness" "$TMP/harness.m"

codesign -fs - "$TMP/ntdll.so" "$TMP/winemac.so" "$TMP/harness" >/dev/null 2>&1

arch -x86_64 "$TMP/harness" "$WINEMETAL" guard
SIL_DXMT_OCCLUSION_GUARD=0 arch -x86_64 "$TMP/harness" "$WINEMETAL" bypass

pass "runtime x86_64 dlopen harness passed (guard + kill switch)"
echo "ALL CHECKS PASSED"
