/*
 * Siliconium: IW8x WebView2 (msedgewebview2.exe) cross-process CALayerHost
 * presenter for Native ARM64 CrossArchitecture Wine 12 + macOS (winemac.drv).
 *
 * Strictly scoped to msedgewebview2.exe --type=gpu-process when
 * SIL_REFLEX_APP=iw8x and IW8X_WV2_PRESENT != 0. Never activates in IW8x.exe,
 * winebrowser.exe, game_dx12_ship_replay.exe, ModernWarfare.exe, wineserver,
 * wineboot, regedit, msiexec, or any other process.
 *
 * Problem solved:
 *   WebView2 embeds its browser window (Chrome_WidgetWin_1) into IW8x.exe's
 *   top-level NSWindow via cross-process SetParent. Under Wine's winemac.drv,
 *   cross-process child HWNDs have no local window_surface for GDI blits
 *   (StretchDIBits from SwiftShader's vk_swiftshader.dll is discarded), and
 *   winemac.so's Metal swapchain path explicitly rejects cross-process child
 *   windows. However, winemac.so already implements WM_MACDRV_CREATE_REMOTE_LAYER
 *   (0x80001002) and WM_MACDRV_RELEASE_REMOTE_LAYER (0x80001003) on the host
 *   top-level HWND to mount a remote CALayerHost sublayer directly inside the
 *   host NSWindow.
 *
 * Implementation:
 *   Dynamically locates win32u.so!_syscalls[NtGdiStretchDIBitsInternal] via
 *   _syscall_names (zero hardcoded offsets, zero executable code patching).
 *   When vk_swiftshader.dll presents a 32-bit BGRA frame to a cross-process
 *   child HWND (NtUserGetAncestor(hwnd, GA_ROOT) != hwnd), copies the frame
 *   into a double-buffered IOSurface attached to a CAContext CALayer and posts
 *   WM_MACDRV_CREATE_REMOTE_LAYER to the root HWND. Dynamically reallocates
 *   IOSurfaces on window resize/maximize and releases the remote layer cleanly
 *   on exit.
 *
 * Build:
 *   clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 \
 *     -mmacosx-version-min=15.0 -install_name @rpath/libiw8x-wv2-present-arm64.dylib \
 *     -framework Foundation -framework QuartzCore -framework IOSurface -framework CoreGraphics \
 *     -o kit/payload/iw8x/libiw8x-wv2-present-arm64.dylib \
 *     kit/tools/iw8x-wv2-present-arm64.m
 *   strip -x kit/payload/iw8x/libiw8x-wv2-present-arm64.dylib
 *   codesign -fs - kit/payload/iw8x/libiw8x-wv2-present-arm64.dylib
 */

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>
#import <CoreGraphics/CoreGraphics.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

#define WM_MACDRV_CREATE_REMOTE_LAYER  0x80001002U
#define WM_MACDRV_RELEASE_REMOTE_LAYER 0x80001003U
#define SIL_GA_ROOT                    2U
#define SIL_PIXFMT_BGRA                0x42475241U /* 'BGRA' */

@interface CAContext : NSObject
+ (instancetype)contextWithCGSConnection:(uint32_t)cid options:(NSDictionary *)dict;
@property (strong) CALayer *layer;
@property (readonly) uint32_t contextId;
- (void)invalidate;
@end

typedef struct __attribute__((packed)) {
    uint32_t biSize;
    int32_t  biWidth;
    int32_t  biHeight;
    uint16_t biPlanes;
    uint16_t biBitCount;
    uint32_t biCompression;
    uint32_t biSizeImage;
    int32_t  biXPelsPerMeter;
    int32_t  biYPelsPerMeter;
    uint32_t biClrUsed;
    uint32_t biClrImportant;
} WinBITMAPINFOHEADER;

typedef uint32_t (*cgs_main_conn_fn_t)(void);
typedef uintptr_t (*stretch_fn_t)(
    uintptr_t, uintptr_t, uintptr_t, uintptr_t,
    uintptr_t, uintptr_t, uintptr_t, uintptr_t,
    uintptr_t, uintptr_t, uintptr_t, uintptr_t,
    uintptr_t, uintptr_t, uintptr_t, uintptr_t);
typedef uintptr_t (*win_from_dc_fn_t)(uintptr_t hdc);
typedef uintptr_t (*get_ancestor_fn_t)(uintptr_t hwnd, uint32_t flags);
typedef int32_t   (*post_msg_fn_t)(uintptr_t hwnd, uint32_t msg, uintptr_t wp, uintptr_t lp);

static cgs_main_conn_fn_t g_cgs_main_conn = NULL;
static stretch_fn_t       g_orig_stretch  = NULL;
static win_from_dc_fn_t   g_win_from_dc   = NULL;
static get_ancestor_fn_t  g_get_ancestor  = NULL;
static post_msg_fn_t      g_post_msg      = NULL;
static atomic_int         g_hooked        = 0;
static int                g_verbose_log   = 0;

static pthread_mutex_t g_mu            = PTHREAD_MUTEX_INITIALIZER;
static uintptr_t       g_attached_root = 0;
static uint32_t        g_context_id    = 0;
static CAContext      *g_ca_ctx        = nil;
static CALayer        *g_ca_layer      = nil;
static IOSurfaceRef    g_surfaces[2]   = { NULL, NULL };
static int             g_surf_idx      = 0;
static int             g_surf_w        = 0;
static int             g_surf_h        = 0;
static uint64_t        g_frame_count   = 0;

static IOSurfaceRef make_surface(int w, int h)
{
    size_t bpr = (((size_t)w * 4U) + 63U) & ~63U;
    size_t alloc_sz = bpr * (size_t)h;
    NSDictionary *props = @{
        (__bridge id)kIOSurfaceWidth: @(w),
        (__bridge id)kIOSurfaceHeight: @(h),
        (__bridge id)kIOSurfaceBytesPerElement: @4,
        (__bridge id)kIOSurfaceBytesPerRow: @(bpr),
        (__bridge id)kIOSurfaceAllocSize: @(alloc_sz),
        (__bridge id)kIOSurfacePixelFormat: @(SIL_PIXFMT_BGRA),
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)props);
}

static void release_remote_locked(void)
{
    if (g_attached_root && g_context_id && g_post_msg) {
        g_post_msg(g_attached_root, WM_MACDRV_RELEASE_REMOTE_LAYER, 0, (uintptr_t)g_context_id);
    }
    g_attached_root = 0;
    g_context_id = 0;
    if (g_ca_ctx) {
        [g_ca_ctx setLayer:nil];
        [g_ca_ctx invalidate];
        g_ca_ctx = nil;
    }
    g_ca_layer = nil;
    for (int i = 0; i < 2; i++) {
        if (g_surfaces[i]) {
            CFRelease(g_surfaces[i]);
            g_surfaces[i] = NULL;
        }
    }
    g_surf_w = 0;
    g_surf_h = 0;
}

static void cleanup_remote_layer(void)
{
    pthread_mutex_lock(&g_mu);
    @autoreleasepool {
        release_remote_locked();
    }
    pthread_mutex_unlock(&g_mu);
}

__attribute__((destructor))
static void wv2_present_fini(void)
{
    if (atomic_load(&g_hooked)) {
        cleanup_remote_layer();
    }
}

static void signal_first_frame_ready(void)
{
    const char *ready_path = getenv("SIL_IW8X_READY_FILE");
    if (!ready_path || ready_path[0] != '/') return;

    char tmp_path[1024];
    int n = snprintf(tmp_path, sizeof(tmp_path), "%s.tmp.%d", ready_path, (int)getpid());
    if (n <= 0 || (size_t)n >= sizeof(tmp_path)) return;

    int fd = open(tmp_path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    if (fd < 0) return;
    static const char payload[] = "ready\n";
    ssize_t wr = write(fd, payload, sizeof(payload) - 1U);
    (void)wr;
    close(fd);

    if (rename(tmp_path, ready_path) != 0) {
        unlink(tmp_path);
    }
}

static void present_dib(uintptr_t root, const void *bits, const WinBITMAPINFOHEADER *bih)
{
    if (!bits || !bih || bih->biSize < 40U) return;
    if (bih->biBitCount != 32U) return;
    /* BI_RGB (0) or BI_BITFIELDS (3) only */
    if (bih->biCompression != 0U && bih->biCompression != 3U) return;

    int src_w = bih->biWidth;
    int src_h = bih->biHeight < 0 ? -bih->biHeight : bih->biHeight;
    int top_down = (bih->biHeight < 0);
    if (src_w <= 0 || src_h <= 0 || src_w > 8192 || src_h > 8192) return;

    pthread_mutex_lock(&g_mu);
    @autoreleasepool {
        if (!g_ca_ctx || g_attached_root != root) {
            release_remote_locked();
            Class ca_ctx_cls = NSClassFromString(@"CAContext");
            if (ca_ctx_cls && g_cgs_main_conn) {
                CALayer *layer = [CALayer layer];
                layer.anchorPoint = CGPointZero;
                layer.contentsScale = 1.0;
                layer.contentsGravity = kCAGravityResize;
                layer.opaque = YES;
                CGColorRef bg = CGColorCreateSRGB(11.0 / 255.0, 15.0 / 255.0, 23.0 / 255.0, 1.0);
                if (bg) {
                    layer.backgroundColor = bg;
                    CGColorRelease(bg);
                }
                layer.magnificationFilter = kCAFilterLinear;
                layer.minificationFilter = kCAFilterLinear;
                layer.bounds = CGRectMake(0, 0, src_w, src_h);
                layer.frame = CGRectMake(0, 0, src_w, src_h);

                uint32_t conn = g_cgs_main_conn();
                CAContext *ctx = [ca_ctx_cls contextWithCGSConnection:conn options:@{}];
                if (ctx) {
                    [ctx setLayer:layer];
                    uint32_t cid = [ctx contextId];
                    if (cid != 0) {
                        g_ca_layer = layer;
                        g_ca_ctx = ctx;
                        g_context_id = cid;
                        g_attached_root = root;
                        if (g_post_msg) {
                            g_post_msg(root, WM_MACDRV_CREATE_REMOTE_LAYER, 0, (uintptr_t)cid);
                        }
                        fprintf(stderr, "[iw8x-wv2-present] attached CALayerHost context=%u to root=0x%lx (%dx%d)\n",
                                cid, (unsigned long)root, src_w, src_h);
                        fflush(stderr);
                    } else {
                        [ctx setLayer:nil];
                        [ctx invalidate];
                    }
                }
            }
        }

        if (g_ca_ctx && g_ca_layer && (g_surf_w != src_w || g_surf_h != src_h || !g_surfaces[0] || !g_surfaces[1])) {
            IOSurfaceRef s0 = make_surface(src_w, src_h);
            IOSurfaceRef s1 = make_surface(src_w, src_h);
            if (s0 && s1) {
                for (int i = 0; i < 2; i++) {
                    if (g_surfaces[i]) {
                        CFRelease(g_surfaces[i]);
                        g_surfaces[i] = NULL;
                    }
                }
                g_surfaces[0] = s0;
                g_surfaces[1] = s1;
                g_surf_w = src_w;
                g_surf_h = src_h;
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                g_ca_layer.bounds = CGRectMake(0, 0, src_w, src_h);
                g_ca_layer.frame = CGRectMake(0, 0, src_w, src_h);
                [CATransaction commit];
            } else {
                if (s0) CFRelease(s0);
                if (s1) CFRelease(s1);
            }
        }

        if (g_ca_ctx && g_ca_layer && g_surfaces[0] && g_surfaces[1] &&
            g_surf_w == src_w && g_surf_h == src_h) {
            g_surf_idx ^= 1;
            IOSurfaceRef surf = g_surfaces[g_surf_idx];
            if (IOSurfaceLock(surf, 0, NULL) == kIOReturnSuccess) {
                uint8_t *dst = (uint8_t *)IOSurfaceGetBaseAddress(surf);
                size_t dst_bpr = IOSurfaceGetBytesPerRow(surf);
                size_t src_bpr = (size_t)src_w * 4U;
                const uint8_t *src = (const uint8_t *)bits;
                if (dst && dst_bpr >= src_bpr) {
                    if (top_down) {
                        for (int y = 0; y < src_h; y++) {
                            memcpy(dst + (size_t)y * dst_bpr, src + (size_t)y * src_bpr, src_bpr);
                        }
                    } else {
                        for (int y = 0; y < src_h; y++) {
                            memcpy(dst + (size_t)y * dst_bpr,
                                   src + (size_t)(src_h - 1 - y) * src_bpr, src_bpr);
                        }
                    }
                }
                IOSurfaceUnlock(surf, 0, NULL);

                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                g_ca_layer.contents = (__bridge id)surf;
                [CATransaction commit];
                [CATransaction flush];
                g_frame_count++;
                if (g_frame_count == 1) {
                    signal_first_frame_ready();
                    fprintf(stderr, "[iw8x-wv2-present] first frame presented (%dx%d)\n", src_w, src_h);
                    fflush(stderr);
                } else if (g_verbose_log && (g_frame_count <= 5 || (g_frame_count % 120) == 0)) {
                    fprintf(stderr, "[iw8x-wv2-present] frame #%llu (%dx%d)\n",
                            (unsigned long long)g_frame_count, src_w, src_h);
                    fflush(stderr);
                }
            }
        }
    }
    pthread_mutex_unlock(&g_mu);
}

static uintptr_t my_wrap_stretch_dibits(
    uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3,
    uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7,
    uintptr_t a8, uintptr_t a9, uintptr_t a10, uintptr_t a11,
    uintptr_t a12, uintptr_t a13, uintptr_t a14, uintptr_t a15)
{
    if (g_win_from_dc && g_get_ancestor && a9 && a10) {
        uintptr_t hwnd = g_win_from_dc(a0);
        if (hwnd) {
            uintptr_t root = g_get_ancestor(hwnd, SIL_GA_ROOT);
            if (root && root != hwnd) {
                present_dib(root, (const void *)a9, (const WinBITMAPINFOHEADER *)a10);
            }
        }
    }
    return g_orig_stretch(a0, a1, a2, a3, a4, a5, a6, a7,
                          a8, a9, a10, a11, a12, a13, a14, a15);
}

static int find_local_sym(const struct mach_header_64 *mh, intptr_t slide,
                          const char *target, void **out_addr)
{
    const uint8_t *p = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    uint64_t linkedit_vm = 0;
    uint64_t linkedit_off = 0;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) {
                linkedit_vm = seg->vmaddr;
                linkedit_off = seg->fileoff;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        }
        p += lc->cmdsize;
    }
    if (!symtab || !linkedit_vm) return 0;

    uintptr_t linkedit_base = (uintptr_t)(linkedit_vm - linkedit_off) + (uintptr_t)slide;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkedit_base + symtab->symoff);
    const char *strs = (const char *)(linkedit_base + symtab->stroff);
    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        if ((syms[i].n_type & N_STAB) != 0) continue;
        const char *name = strs + syms[i].n_un.n_strx;
        if (strcmp(name, target) == 0 && syms[i].n_value != 0) {
            *out_addr = (void *)(syms[i].n_value + (uint64_t)slide);
            return 1;
        }
    }
    return 0;
}

static void on_image_added(const struct mach_header *mh_in, intptr_t slide)
{
    if (atomic_load(&g_hooked)) return;
    const struct mach_header_64 *mh = (const struct mach_header_64 *)mh_in;
    if (mh->magic != MH_MAGIC_64) return;

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;
    const char *leaf = strrchr(dli.dli_fname, '/');
    leaf = leaf ? leaf + 1 : dli.dli_fname;
    if (strcmp(leaf, "win32u.so") != 0) return;

    void *syscalls_ptr = NULL;
    void *names_ptr = NULL;
    void *wrap_ptr = NULL;
    void *wfdc = NULL;
    void *ganc = NULL;
    void *pmsg = NULL;
    if (!find_local_sym(mh, slide, "_syscalls", &syscalls_ptr) ||
        !find_local_sym(mh, slide, "_syscall_names", &names_ptr) ||
        !find_local_sym(mh, slide, "_wrap_NtGdiStretchDIBitsInternal", &wrap_ptr) ||
        !find_local_sym(mh, slide, "_NtUserWindowFromDC", &wfdc) ||
        !find_local_sym(mh, slide, "_NtUserGetAncestor", &ganc) ||
        !find_local_sym(mh, slide, "_NtUserPostMessage", &pmsg)) {
        return;
    }

    g_win_from_dc = (win_from_dc_fn_t)wfdc;
    g_get_ancestor = (get_ancestor_fn_t)ganc;
    g_post_msg = (post_msg_fn_t)pmsg;

    void **table = (void **)syscalls_ptr;
    const char **names = (const char **)names_ptr;
    for (int i = 0; i < 2048; i++) {
        if (!names[i]) break;
        if (strcmp(names[i], "NtGdiStretchDIBitsInternal") == 0 && table[i] == wrap_ptr) {
            g_orig_stretch = (stretch_fn_t)table[i];
            table[i] = (void *)&my_wrap_stretch_dibits;
            atomic_store(&g_hooked, 1);
            atexit(cleanup_remote_layer);
            if (g_verbose_log) {
                fprintf(stderr, "[iw8x-wv2-present] hooked win32u.so!_syscalls[%d]\n", i);
                fflush(stderr);
            }
            return;
        }
    }
}

static int is_target_wv2_gpu_process(void)
{
    const char *app = getenv("SIL_REFLEX_APP");
    if (!app || strcasecmp(app, "iw8x") != 0) return 0;

    const char *en = getenv("IW8X_WV2_PRESENT");
    if (en && (strcmp(en, "0") == 0 || strcasecmp(en, "off") == 0 || strcasecmp(en, "disabled") == 0)) {
        return 0;
    }

    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;

    int argc = *argcp;
    char **argv = *argvp;
    int has_wv2 = 0;
    int has_gpu = 0;
    for (int i = 0; i < argc && i < 64; i++) {
        if (!argv[i]) continue;
        if (strcasestr(argv[i], "msedgewebview2.exe") || strcasestr(argv[i], "msedgewebview2")) {
            has_wv2 = 1;
        }
        if (strcmp(argv[i], "--type=gpu-process") == 0 || strstr(argv[i], "--type=gpu-process") != NULL) {
            has_gpu = 1;
        }
    }
    return has_wv2 && has_gpu;
}

__attribute__((constructor))
static void wv2_present_init(void)
{
    if (!is_target_wv2_gpu_process()) return;

    const char *vl = getenv("IW8X_WV2_PRESENT_LOG");
    if (vl && vl[0] != '\0' && strcmp(vl, "0") != 0) {
        g_verbose_log = 1;
    }

    g_cgs_main_conn = (cgs_main_conn_fn_t)dlsym(RTLD_DEFAULT, "CGSMainConnectionID");
    if (!g_cgs_main_conn) return;

    _dyld_register_func_for_add_image(on_image_added);
}
