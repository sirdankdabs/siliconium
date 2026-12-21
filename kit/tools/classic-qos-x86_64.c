/*
 * classic-qos-x86_64.c -> libsil-classic-qos-x86_64.dylib
 *
 * Clean-room MIT Rosetta 2 / Classic CoD thread-QoS and exceptionserver boost
 * interposer for Siliconium (x86_64 Wine + mtld3d v0.15.5 + DXMT).
 *
 * Two independent, unprivileged mechanisms (zero Rust/DXMT rebuild required):
 *   1. DYLD_INTERPOSE on pthread_setname_np():
 *      Elevates frame-critical mtld3d (mtld3d-encoder, mtld3d-submit,
 *      mtld3d-present, mtld3d-compile) and DXMT (dxmt-encode*, dxmt-finish*,
 *      dxmt-present*, dxmt-submit*, dxmt-compile*) worker threads to
 *      QOS_CLASS_USER_INTERACTIVE (relative priority 0) the moment they name
 *      themselves, while leaving background shader-prewarm / cache-save
 *      threads untouched.
 *   2. Lazy Rosetta 2 com.apple.rosetta.exceptionserver Tier-0 Mach QoS boost:
 *      Triggered lazily from interposed pthread_setname_np() once Wine/WoW64
 *      and x87_sidecar_handshake() have finished booting (zero pthread_create
 *      and zero Mach calls inside __attribute__((constructor)), staying 100%
 *      fork-safe and single-threaded during x87sidecar Rosetta patching).
 *      Scans task_threads(mach_task_self()) using THREAD_EXTENDED_INFO (plus
 *      pthread_from_mach_thread_np fallback) for
 *      "com.apple.rosetta.exceptionserver" and applies unprivileged
 *      THREAD_LATENCY_QOS_POLICY (LATENCY_QOS_TIER_0),
 *      THREAD_THROUGHPUT_QOS_POLICY (THROUGHPUT_QOS_TIER_0),
 *      THREAD_PRECEDENCE_POLICY (+5), and THREAD_EXTENDED_POLICY
 *      (timeshare=0). Every returned thread port is deallocated via
 *      mach_port_deallocate and the thread list is freed via vm_deallocate
 *      (zero Mach port leaks).
 *
 * Universal arm64 no-op slice:
 *   Wine's x87sidecar integration (ntdll.so -> x87-bundle -> x87sidecar ->
 *   wine) executes two arm64 trampoline binaries with Wine's environment
 *   intact before re-entering the x86_64 game process. Compiling a tiny
 *   zero-constructor, zero-interposer arm64 slice into the fat dylib ensures
 *   DYLD_INSERT_LIBRARIES passes cleanly through x87-bundle and x87sidecar
 *   into accelerated 32-bit Rosetta games without dyld architecture mismatch.
 *
 * Environment switches:
 *   SIL_CLASSIC_QOS=0          Master kill-switch (complete no-op, 0-byte stderr)
 *   SIL_CLASSIC_THREAD_QOS=0   Disable pthread_setname_np QoS elevation
 *   SIL_ROSETTA_EXCSRV_QOS=0   Disable Rosetta exceptionserver Mach policy boost
 *   SIL_CLASSIC_QOS_LOG=1      Verbose [classic-qos] diagnostics on stderr
 */

#if defined(__x86_64__)

#include <crt_externs.h>
#include <mach/mach.h>
#include <mach/thread_info.h>
#include <mach/thread_policy.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

/* Exported diagnostic state for runtime verification tests. */
__attribute__((visibility("default"))) int sil_classic_qos_active = 0;
__attribute__((visibility("default"))) int sil_classic_qos_thread_qos_enabled = 0;
__attribute__((visibility("default"))) int sil_classic_qos_excsrv_enabled = 0;
__attribute__((visibility("default"))) _Atomic unsigned int sil_classic_qos_threads_boosted = 0;
__attribute__((visibility("default"))) _Atomic int sil_classic_qos_excsrv_boosted = 0;
__attribute__((visibility("default"))) _Atomic int sil_classic_qos_excsrv_kr_lat = -1;
__attribute__((visibility("default"))) _Atomic int sil_classic_qos_excsrv_kr_thr = -1;
__attribute__((visibility("default"))) _Atomic int sil_classic_qos_excsrv_kr_prec = -1;
__attribute__((visibility("default"))) _Atomic int sil_classic_qos_excsrv_kr_ext = -1;
__attribute__((visibility("default"))) _Atomic int sil_classic_qos_excsrv_scans = 0;

static pthread_once_t g_cfg_once = PTHREAD_ONCE_INIT;
static atomic_int g_thread_qos_enabled = 0;
static atomic_int g_excsrv_qos_enabled = 0;
static atomic_int g_log_enabled = 0;
static atomic_int g_excsrv_scan_lock = 0;
static atomic_int g_excsrv_lazy_tried = 0;
static atomic_int g_excsrv_render_tried = 0;

static int env_is_zero(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '0' && v[1] == '\0') ? 1 : 0;
}

static int env_is_truthy(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] != '\0' && strcmp(v, "0") != 0) ? 1 : 0;
}

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int is_disallowed_helper(const char *arg)
{
    const char *leaf = path_leaf(arg);
    static const char *const kHelpers[] = {
        "wineserver",
        "wineboot.exe",
        "wineboot",
        "conhost.exe",
        "conhost",
        "services.exe",
        "winedevice.exe",
        "winedevice-ec.exe",
        "regedit.exe",
        "regedit",
        "regsvr32.exe",
        "regsvr32",
        "reg.exe",
        "reg",
        "sc.exe",
        "cmd.exe",
        "cmd",
        "start.exe",
        "start",
        "rundll32.exe",
        "rundll32",
        "explorer.exe",
        "rpcss.exe",
        "rpcss",
        "plugplay.exe",
        "plugplay",
        "svchost.exe",
        "svchost",
        "tasklist.exe",
        "tasklist",
        "winedbg.exe",
        "winedbg",
        "msiexec.exe",
        "msiexec",
        "winecfg.exe",
        "winecfg",
        "winepath.exe",
        "winepath",
        "winemenubuilder.exe",
        "winemenubuilder",
        "tabtip.exe",
        "tabtip",
        "WerFault.exe",
        "WerFault",
        "CrashHandler.exe",
        "CrashHandler",
        "codCrashHandler.exe",
        "ReportCodBug.exe",
        "ReportCodBug",
        "dialog-guard.exe",
        "bnet-guard.exe",
        "pad-mapper.exe",
        "iw6-restore.exe",
        "miles-waveout.exe",
        "cod4x18_dedrun.exe",
        "steamwebhelper.exe",
        "Steam.exe",
        "steamerrorreporter.exe",
        "steamservice.exe",
        "Battle.net.exe",
        "Battle.net Helper.exe",
        "BlizzardError.exe",
        "BlizzardBrowser.exe",
        "Agent.exe",
        "plutonium-launcher-win32.exe",
        "VibeCheck.exe",
        "VibeCheck",
        "iw4x-launcher.exe",
        "cb-launcher.exe",
        "HMW Launcher.exe",
        "HMW Updater.exe",
        "steamcmd-bridge.exe",
    };
    for (size_t i = 0; i < sizeof(kHelpers) / sizeof(kHelpers[0]); i++) {
        if (strcasecmp(leaf, kHelpers[i]) == 0) return 1;
    }
    return 0;
}

static int process_is_helper(void)
{
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;
    int argc = *argcp;
    char **argv = *argvp;
    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        if (is_disallowed_helper(argv[i])) return 1;
    }
    return 0;
}

static void init_config_once(void)
{
    if (env_is_zero("SIL_CLASSIC_QOS")) return;
    if (process_is_helper()) return;

    int thr_on = !env_is_zero("SIL_CLASSIC_THREAD_QOS");
    int exc_on = !env_is_zero("SIL_ROSETTA_EXCSRV_QOS");
    int log_on = env_is_truthy("SIL_CLASSIC_QOS_LOG");

    atomic_store_explicit(&g_thread_qos_enabled, thr_on, memory_order_release);
    atomic_store_explicit(&g_excsrv_qos_enabled, exc_on, memory_order_release);
    atomic_store_explicit(&g_log_enabled, log_on, memory_order_release);

    sil_classic_qos_thread_qos_enabled = thr_on;
    sil_classic_qos_excsrv_enabled = exc_on;
    sil_classic_qos_active = (thr_on || exc_on) ? 1 : 0;
}

static void ensure_config_init(void)
{
    (void)pthread_once(&g_cfg_once, init_config_once);
}

static int is_classic_render_thread_name(const char *name)
{
    if (!name || !name[0]) return 0;

    /* mtld3d v0.15.5 frame-critical threads (mirrors upstream v0.19 scheduling.rs).
     * Excludes background prewarm/cache-save threads (mtld3d-shader-prewarm,
     * mtld3d-native-state-*). */
    if (strcmp(name, "mtld3d-encoder") == 0 ||
        strcmp(name, "mtld3d-submit") == 0 ||
        strcmp(name, "mtld3d-present") == 0 ||
        strcmp(name, "mtld3d-compile") == 0) {
        return 1;
    }

    /* DXMT D3D11 CommandQueue & render/present worker threads.
     * d3d11.dll names its worker threads "dxmt-encode-thre" / "dxmt-finish-thre"
     * via SetThreadDescription -> Wine ntdll.so _set_native_thread_name ->
     * pthread_setname_np; prefix matching also covers full/future names. */
    if (strncmp(name, "dxmt-encode", 11) == 0 ||
        strncmp(name, "dxmt-finish", 11) == 0 ||
        strncmp(name, "dxmt-present", 12) == 0 ||
        strncmp(name, "dxmt-submit", 11) == 0 ||
        strncmp(name, "dxmt-compile", 12) == 0) {
        return 1;
    }

    return 0;
}

static void maybe_boost_rosetta_exceptionserver_lazy(int is_render);

static int sil_interposed_pthread_setname_np(const char *name)
{
    int rc = pthread_setname_np(name);
    ensure_config_init();
    if (rc != 0) return rc;

    int is_render = is_classic_render_thread_name(name);

    if (atomic_load_explicit(&g_thread_qos_enabled, memory_order_acquire) && is_render) {
        int qrc = pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        int boosted = (qrc == 0);
        int kr_lat = -1, kr_thr = -1;
        if (!boosted) {
            /* Wine ntdll.so threads may reject pthread_set_qos_class_self_np
             * with EPERM (1) when created with custom scheduling state; fall
             * back to unprivileged Mach Tier-0 latency/throughput QoS. */
            mach_port_t self_task = mach_task_self();
            thread_t self_th = mach_thread_self();
            thread_latency_qos_policy_data_t lat_pol;
            lat_pol.thread_latency_qos_tier = LATENCY_QOS_TIER_0;
            kr_lat = (int)thread_policy_set(
                self_th, THREAD_LATENCY_QOS_POLICY,
                (thread_policy_t)&lat_pol, THREAD_LATENCY_QOS_POLICY_COUNT);
            thread_throughput_qos_policy_data_t thr_pol;
            thr_pol.thread_throughput_qos_tier = THROUGHPUT_QOS_TIER_0;
            kr_thr = (int)thread_policy_set(
                self_th, THREAD_THROUGHPUT_QOS_POLICY,
                (thread_policy_t)&thr_pol, THREAD_THROUGHPUT_QOS_POLICY_COUNT);
            (void)mach_port_deallocate(self_task, self_th);
            if (kr_lat == KERN_SUCCESS || kr_thr == KERN_SUCCESS) {
                boosted = 1;
            }
        }
        if (boosted) {
            atomic_fetch_add_explicit(&sil_classic_qos_threads_boosted, 1U,
                                      memory_order_relaxed);
        }
        if (atomic_load_explicit(&g_log_enabled, memory_order_relaxed)) {
            if (qrc == 0) {
                fprintf(stderr, "[classic-qos] elevated thread '%s' -> USER_INTERACTIVE (rc=0)\n",
                        name);
            } else {
                fprintf(stderr,
                        "[classic-qos] elevated thread '%s' -> Mach Tier-0 fallback (qos_rc=%d lat=%d thr=%d)\n",
                        name, qrc, kr_lat, kr_thr);
            }
            fflush(stderr);
        }
    }

    maybe_boost_rosetta_exceptionserver_lazy(is_render);
    return rc;
}

#define SIL_DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _sil_interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

SIL_DYLD_INTERPOSE(sil_interposed_pthread_setname_np, pthread_setname_np)

static int boost_rosetta_exceptionserver(const char *phase)
{
    mach_port_t self_task = mach_task_self();
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t count = 0;

    kern_return_t kr = task_threads(self_task, &threads, &count);
    if (kr != KERN_SUCCESS || !threads || count == 0) {
        return 0;
    }

    int boosted = 0;
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        thread_t th = threads[i];
        char name[128];
        name[0] = '\0';

        /* Primary lookup: Mach THREAD_EXTENDED_INFO.
         * Under Rosetta 2, com.apple.rosetta.exceptionserver is a raw Mach
         * thread where pthread_from_mach_thread_np() returns NULL, while
         * THREAD_EXTENDED_INFO reliably reports ext.pth_name. */
        thread_extended_info_data_t ext;
        mach_msg_type_number_t ext_cnt = THREAD_EXTENDED_INFO_COUNT;
        if (thread_info(th, THREAD_EXTENDED_INFO, (thread_info_t)&ext, &ext_cnt) == KERN_SUCCESS &&
            ext.pth_name[0] != '\0') {
            strncpy(name, ext.pth_name, sizeof(name) - 1);
            name[sizeof(name) - 1] = '\0';
        } else {
            pthread_t pt = pthread_from_mach_thread_np(th);
            if (pt) {
                (void)pthread_getname_np(pt, name, sizeof(name));
            }
        }

        if (name[0] != '\0' && strstr(name, "com.apple.rosetta.exceptionserver") != NULL) {
            thread_latency_qos_policy_data_t lat_pol;
            lat_pol.thread_latency_qos_tier = LATENCY_QOS_TIER_0;
            kern_return_t kr_lat = thread_policy_set(
                th, THREAD_LATENCY_QOS_POLICY,
                (thread_policy_t)&lat_pol, THREAD_LATENCY_QOS_POLICY_COUNT);

            thread_throughput_qos_policy_data_t thr_pol;
            thr_pol.thread_throughput_qos_tier = THROUGHPUT_QOS_TIER_0;
            kern_return_t kr_thr = thread_policy_set(
                th, THREAD_THROUGHPUT_QOS_POLICY,
                (thread_policy_t)&thr_pol, THREAD_THROUGHPUT_QOS_POLICY_COUNT);

            thread_precedence_policy_data_t prec_pol;
            prec_pol.importance = 5;
            kern_return_t kr_prec = thread_policy_set(
                th, THREAD_PRECEDENCE_POLICY,
                (thread_policy_t)&prec_pol, THREAD_PRECEDENCE_POLICY_COUNT);

            thread_extended_policy_data_t ext_pol;
            ext_pol.timeshare = 0;
            kern_return_t kr_ext = thread_policy_set(
                th, THREAD_EXTENDED_POLICY,
                (thread_policy_t)&ext_pol, THREAD_EXTENDED_POLICY_COUNT);

            atomic_store_explicit(&sil_classic_qos_excsrv_kr_lat, (int)kr_lat,
                                  memory_order_release);
            atomic_store_explicit(&sil_classic_qos_excsrv_kr_thr, (int)kr_thr,
                                  memory_order_release);
            atomic_store_explicit(&sil_classic_qos_excsrv_kr_prec, (int)kr_prec,
                                  memory_order_release);
            atomic_store_explicit(&sil_classic_qos_excsrv_kr_ext, (int)kr_ext,
                                  memory_order_release);

            if (kr_lat == KERN_SUCCESS || kr_thr == KERN_SUCCESS ||
                kr_prec == KERN_SUCCESS || kr_ext == KERN_SUCCESS) {
                boosted = 1;
                atomic_store_explicit(&sil_classic_qos_excsrv_boosted, 1,
                                      memory_order_release);
            }

            if (atomic_load_explicit(&g_log_enabled, memory_order_relaxed)) {
                fprintf(stderr,
                        "[classic-qos] boosted %s (%s: lat=%d thr=%d prec=%d ext=%d)\n",
                        name, phase, (int)kr_lat, (int)kr_thr, (int)kr_prec, (int)kr_ext);
                fflush(stderr);
            }
        }

        /* Release every thread send right unconditionally (zero port leaks). */
        (void)mach_port_deallocate(self_task, th);
    }

    (void)vm_deallocate(self_task, (vm_address_t)threads,
                        (vm_size_t)count * sizeof(thread_act_t));
    return boosted;
}

static void maybe_boost_rosetta_exceptionserver_lazy(int is_render)
{
    if (!atomic_load_explicit(&g_excsrv_qos_enabled, memory_order_acquire))
        return;
    if (atomic_load_explicit(&sil_classic_qos_excsrv_boosted, memory_order_acquire))
        return;

    if (is_render) {
        if (atomic_load_explicit(&g_excsrv_render_tried, memory_order_acquire))
            return;
    } else {
        if (atomic_load_explicit(&g_excsrv_lazy_tried, memory_order_acquire))
            return;
    }

    if (atomic_exchange_explicit(&g_excsrv_scan_lock, 1, memory_order_acq_rel) != 0)
        return;

    if (!atomic_load_explicit(&sil_classic_qos_excsrv_boosted, memory_order_acquire)) {
        int do_scan = 0;
        if (is_render && !atomic_load_explicit(&g_excsrv_render_tried, memory_order_relaxed)) {
            atomic_store_explicit(&g_excsrv_render_tried, 1, memory_order_release);
            do_scan = 1;
        } else if (!is_render && !atomic_load_explicit(&g_excsrv_lazy_tried, memory_order_relaxed)) {
            atomic_store_explicit(&g_excsrv_lazy_tried, 1, memory_order_release);
            do_scan = 1;
        }
        if (do_scan) {
            (void)boost_rosetta_exceptionserver(is_render ? "render-thread" : "lazy");
            atomic_fetch_add_explicit(&sil_classic_qos_excsrv_scans, 1, memory_order_release);
        }
    }

    atomic_store_explicit(&g_excsrv_scan_lock, 0, memory_order_release);
}

/* Pure config-only constructor: zero pthread_create, zero Mach/thread calls
 * before Wine main(), fork(), and x87_sidecar_handshake() finish. */
__attribute__((constructor))
static void sil_classic_qos_init(void)
{
    ensure_config_init();
    if (!sil_classic_qos_active) return;

    if (atomic_load_explicit(&g_log_enabled, memory_order_relaxed)) {
        fprintf(stderr, "[classic-qos] armed (thread_qos=%d rosetta_excsrv=%d)\n",
                sil_classic_qos_thread_qos_enabled, sil_classic_qos_excsrv_enabled);
        fflush(stderr);
    }
}

#else /* arm64 no-op slice for x87-bundle / x87sidecar DYLD_INSERT_LIBRARIES passthrough */

__attribute__((visibility("default")))
int sil_classic_qos_arm64_noop(void)
{
    return 0;
}

#endif
