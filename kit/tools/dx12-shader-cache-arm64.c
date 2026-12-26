/*
 * Siliconium: Clean-Room MIT Metal Shader Cache Cap Interposer (ARM64).
 *
 * Copyright (c) 2026 Siliconium Contributors.
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
 *
 * Background:
 *   macOS Metal.framework's MTLCompilerFSCache hard-clamps its per-app on-disk
 *   binary cache (functions.data / functions.list) to 1 GiB (0x40000000 bytes)
 *   before calling libCoreFSCache.dylib's fscache_open_with_key(), even when
 *   MTL_SHADER_CACHE_SIZE or FS_CACHE_SIZE is set higher. libCoreFSCache.dylib
 *   itself uses 64-bit max_size accounting and on-demand file-backed mmap
 *   slabs (clean pages remain VM-evictable under memory pressure), and cleanly
 *   trims entries back to 1 GiB if a >1 GiB cache is later reopened without
 *   this interposer.
 *
 * Mechanism:
 *   Uses Apple's standard __DATA,__interpose (DYLD_INTERPOSE) table linked
 *   weakly against libCoreFSCache.tbd (LC_LOAD_WEAK_DYLIB) so dyld rewrites
 *   Metal.framework's GOT slot for fscache_open_with_key() natively:
 *     - Zero code patching (no mach_vm_protect, no hardcoded offsets, PAC-safe)
 *     - Strictly process-scoped to DX12 game executables (0 bytes stderr on all
 *       non-game processes, launchers, crash handlers, and Wine helpers)
 *     - Fail-closed validation of fscache attributes (version 1..3, key_size
 *       == 32, 0 < max_size <= 1 GiB), Metal cache path, and free disk space
 *       (statvfs >= 10 GiB free; cap clamped to min(requested, free/4, 8 GiB))
 *
 * Environment controls:
 *   SIL_MTL_CACHE_CAP_GB      : Target cap in GiB (default 4; clamped 2..8;
 *                               0 disables cleanly; invalid values fail-closed)
 *   SIL_MTL_CACHE_MIN_FREE_GB : Minimum free disk GiB required to raise cap
 *                               (default 10; floor 1)
 *   SIL_MTL_CACHE_EXE         : Optional additional game basename(s) (comma /
 *                               colon / semicolon separated)
 *   SIL_MTL_CACHE_QUIET=1     : Suppress the one-line activation notice on stderr
 */

#include <crt_externs.h>
#include <limits.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/statvfs.h>

#if !defined(__aarch64__)
#error "dx12-shader-cache-arm64.c requires arm64"
#endif

#define SIL_GIB_BYTES            (1024ULL * 1024ULL * 1024ULL)
#define SIL_MIB64_ALIGN          (64ULL * 1024ULL * 1024ULL)
#define SIL_APPLE_DEFAULT_CAP    (1ULL * SIL_GIB_BYTES) /* 0x40000000 */
#define SIL_DEFAULT_CAP_GB       4ULL
#define SIL_MIN_CAP_GB           2ULL
#define SIL_MAX_CAP_GB           8ULL
#define SIL_DEFAULT_MIN_FREE_GB  10ULL
#define SIL_FSCACHE_KEY_SIZE     0x20U

typedef struct {
    uint64_t max_size;
    uint16_t version;
    uint16_t key_size;
    uint16_t flags;
    uint16_t extra;
} sil_fscache_attrs_t;

extern int fscache_open_with_key(const char *path,
                                 const sil_fscache_attrs_t *attrs,
                                 void **out_cache,
                                 const void *key) __attribute__((weak_import));

/* Exported telemetry/inspection state for offline unit verification */
__attribute__((visibility("default"))) atomic_int             g_sil_mtl_cache_active            = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t  g_sil_mtl_cache_cap_bytes         = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t  g_sil_mtl_cache_raised_count      = 0;
__attribute__((visibility("default"))) atomic_uint_least64_t  g_sil_mtl_cache_last_raised_bytes = 0;

static pthread_once_t g_init_once      = PTHREAD_ONCE_INIT;
static int            g_enabled        = 0;
static int            g_quiet          = 0;
static uint64_t       g_cap_bytes      = SIL_DEFAULT_CAP_GB * SIL_GIB_BYTES;
static uint64_t       g_min_free_bytes = SIL_DEFAULT_MIN_FREE_GB * SIL_GIB_BYTES;

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int env_is_one(const char *name)
{
    const char *v = getenv(name);
    return (v && v[0] == '1' && v[1] == '\0');
}

static int parse_u64_strict(const char *s, uint64_t *out)
{
    if (!s || !s[0]) return 0;
    if (s[0] < '0' || s[0] > '9') return 0;
    char *end = NULL;
    unsigned long long val = strtoull(s, &end, 10);
    if (end == s || !end || *end != '\0') return 0;
    *out = (uint64_t)val;
    return 1;
}

static int leaf_matches_exe_list(const char *leaf, const char *list)
{
    if (!leaf || !leaf[0] || !list || !list[0]) return 0;
    const char *p = list;
    while (*p) {
        while (*p == ',' || *p == ';' || *p == ':' || *p == ' ') p++;
        if (!*p) break;
        const char *st = p;
        while (*p && *p != ',' && *p != ';' && *p != ':' && *p != ' ') p++;
        size_t len = (size_t)(p - st);
        if (len > 0 && strlen(leaf) == len && strncasecmp(leaf, st, len) == 0) {
            return 1;
        }
    }
    return 0;
}

static int is_target_game_process(void)
{
    if (env_is_one("SIL_MTL_CACHE_ALLOW_ANY")) return 1;

    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) return 0;

    int argc = *argcp;
    char **argv = *argvp;
    const char *extra_exe = getenv("SIL_MTL_CACHE_EXE");
    int matched = 0;

    for (int i = 0; i < argc && i < 16; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "CrashHandler") ||
            strcasestr(leaf, "CrashLogsGenerator") ||
            strcasestr(leaf, "ReportCodBug") ||
            strcasestr(leaf, "bootstrapper") ||
            strcasestr(leaf, "MW4DialogueKeys") ||
            strcasestr(leaf, "KronosLauncher") ||
            strcasestr(leaf, "T9ModManager") ||
            strcasestr(leaf, "steamwebhelper") ||
            strcasestr(leaf, "winedevice") ||
            strcasestr(leaf, "wineboot") ||
            strcasestr(leaf, "services.exe") ||
            strcasestr(leaf, "regedit") ||
            strcasestr(leaf, "sc.exe") ||
            strcasestr(leaf, "conhost") ||
            strcasestr(leaf, "WerFault") ||
            strcasestr(leaf, "explorer.exe") ||
            strcasestr(leaf, "tasklist") ||
            strcasestr(leaf, "winedbg") ||
            strcasestr(leaf, "wineserver") ||
            strcasestr(leaf, "cmd.exe") ||
            strcasestr(leaf, "start.exe") ||
            strcasestr(leaf, "rundll32.exe") ||
            strcasestr(leaf, "msiexec") ||
            strcasestr(leaf, "winecfg") ||
            strcasestr(leaf, "winepath") ||
            strcasestr(leaf, "winemenubuilder") ||
            strcasestr(leaf, "plugplay") ||
            strcasestr(leaf, "rpcss") ||
            strcasestr(leaf, "svchost") ||
            strcasestr(leaf, "tabtip") ||
            strcasecmp(leaf, "cmd") == 0 ||
            strcasecmp(leaf, "start") == 0 ||
            strcasecmp(leaf, "rundll32") == 0) {
            return 0;
        }
        if (strcasecmp(leaf, "sp26-cod.exe") == 0 ||
            strcasecmp(leaf, "sp24-cod.exe") == 0 ||
            strcasecmp(leaf, "cod25-cod.exe") == 0 ||
            strcasecmp(leaf, "sp22-cod.exe") == 0 ||
            strcasecmp(leaf, "cod22-cod.exe") == 0 ||
            strcasecmp(leaf, "sp23-cod.exe") == 0 ||
            strcasecmp(leaf, "cod23-cod.exe") == 0 ||
            strcasecmp(leaf, "BlackOpsColdWar.exe") == 0 ||
            strcasecmp(leaf, "ModernWarfare.exe") == 0 ||
            strcasecmp(leaf, "dx12-shader-cache-test") == 0 ||
            leaf_matches_exe_list(leaf, extra_exe)) {
            matched = 1;
        }
    }
    return matched;
}

static void sil_mtl_cache_init_once(void)
{
    if (!is_target_game_process()) {
        g_enabled = 0;
        return;
    }

    uint64_t cap_gb = SIL_DEFAULT_CAP_GB;
    const char *cap_env = getenv("SIL_MTL_CACHE_CAP_GB");
    if (cap_env && cap_env[0]) {
        uint64_t parsed = 0;
        if (!parse_u64_strict(cap_env, &parsed) || parsed == 0ULL) {
            g_enabled = 0;
            return;
        }
        if (parsed < SIL_MIN_CAP_GB) parsed = SIL_MIN_CAP_GB;
        if (parsed > SIL_MAX_CAP_GB) parsed = SIL_MAX_CAP_GB;
        cap_gb = parsed;
    }

    uint64_t min_free_gb = SIL_DEFAULT_MIN_FREE_GB;
    const char *free_env = getenv("SIL_MTL_CACHE_MIN_FREE_GB");
    if (free_env && free_env[0]) {
        uint64_t parsed = 0;
        if (parse_u64_strict(free_env, &parsed) && parsed >= 1ULL) {
            if (parsed > (UINT64_MAX / SIL_GIB_BYTES)) {
                min_free_gb = UINT64_MAX / SIL_GIB_BYTES;
            } else {
                min_free_gb = parsed;
            }
        }
    }

    g_cap_bytes      = cap_gb * SIL_GIB_BYTES;
    g_min_free_bytes = min_free_gb * SIL_GIB_BYTES;
    g_quiet          = env_is_one("SIL_MTL_CACHE_QUIET");
    g_enabled        = 1;

    atomic_store_explicit(&g_sil_mtl_cache_cap_bytes, g_cap_bytes, memory_order_release);
    atomic_store_explicit(&g_sil_mtl_cache_active, 1, memory_order_release);
}

static int path_is_metal_shader_cache(const char *path)
{
    if (!path || !path[0]) return 0;
    const char *leaf = path_leaf(path);
    if (strncasecmp(leaf, "functions", 9) == 0) return 1;
    if (strstr(path, "shaders.cache") != NULL) return 1;
    return 0;
}

static int query_free_disk_bytes(const char *cache_path, uint64_t *out_free)
{
    if (!cache_path || !cache_path[0] || !out_free) return 0;
    size_t len = strlen(cache_path);
    if (len >= PATH_MAX) return 0;

    char dir[PATH_MAX];
    memcpy(dir, cache_path, len + 1);

    /* Walk up to 3 parent components until statvfs succeeds on an existing directory */
    for (int depth = 0; depth < 4; depth++) {
        char *slash = strrchr(dir, '/');
        if (!slash) break;
        if (slash == dir) {
            dir[1] = '\0';
        } else {
            *slash = '\0';
        }
        struct statvfs st;
        if (statvfs(dir, &st) == 0 && st.f_frsize > 0) {
            uint64_t bavail = (uint64_t)st.f_bavail;
            uint64_t frsize = (uint64_t)st.f_frsize;
            if (bavail > UINT64_MAX / frsize) {
                *out_free = UINT64_MAX;
            } else {
                *out_free = bavail * frsize;
            }
            return 1;
        }
        if (dir[0] == '/' && dir[1] == '\0') break;
    }
    return 0;
}

static int sil_fscache_open_with_key(const char *path,
                                     const sil_fscache_attrs_t *attrs,
                                     void **out_cache,
                                     const void *key)
{
    if (!fscache_open_with_key) {
        if (out_cache) *out_cache = NULL;
        return -1;
    }

    pthread_once(&g_init_once, sil_mtl_cache_init_once);

    if (!g_enabled || !path || !attrs) {
        return fscache_open_with_key(path, attrs, out_cache, key);
    }

    /* Fail-closed ABI & intent checks:
     * - version in 1..3 (macOS 10.15..27.x libCoreFSCache)
     * - key_size == 32 bytes (MTLUINT256_t)
     * - max_size in (0, 1 GiB] (respect explicit 0=disabled; skip if already >1 GiB)
     * - path belongs to a Metal shader cache (functions* / shaders.cache) */
    if (attrs->version < 1U || attrs->version > 3U ||
        attrs->key_size != SIL_FSCACHE_KEY_SIZE ||
        attrs->max_size == 0ULL ||
        attrs->max_size > SIL_APPLE_DEFAULT_CAP ||
        !path_is_metal_shader_cache(path)) {
        return fscache_open_with_key(path, attrs, out_cache, key);
    }

    uint64_t free_bytes = 0;
    if (!query_free_disk_bytes(path, &free_bytes) || free_bytes < g_min_free_bytes) {
        return fscache_open_with_key(path, attrs, out_cache, key);
    }

    uint64_t quarter_free = (free_bytes / 4ULL) & ~(SIL_MIB64_ALIGN - 1ULL);
    uint64_t target_bytes = (g_cap_bytes < quarter_free) ? g_cap_bytes : quarter_free;
    if (target_bytes <= attrs->max_size) {
        return fscache_open_with_key(path, attrs, out_cache, key);
    }

    sil_fscache_attrs_t raised = *attrs;
    raised.max_size = target_bytes;

    int rc = fscache_open_with_key(path, &raised, out_cache, key);
    if (rc == 0) {
        uint64_t prev = atomic_fetch_add_explicit(&g_sil_mtl_cache_raised_count, 1ULL, memory_order_relaxed);
        atomic_store_explicit(&g_sil_mtl_cache_last_raised_bytes, target_bytes, memory_order_release);
        if (!g_quiet && prev == 0ULL) {
            fprintf(stderr,
                    "[sil-mtl-cache] raised Metal shader cache cap %llu MiB -> %llu MiB (free=%llu GiB)\n",
                    (unsigned long long)(attrs->max_size / (1024ULL * 1024ULL)),
                    (unsigned long long)(target_bytes / (1024ULL * 1024ULL)),
                    (unsigned long long)(free_bytes / SIL_GIB_BYTES));
            fflush(stderr);
        }
    }
    return rc;
}

#define SIL_DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static const struct { \
        const void *replacement; \
        const void *replacee; \
    } _sil_interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(uintptr_t)&_replacement, \
        (const void *)(uintptr_t)&_replacee \
    }

SIL_DYLD_INTERPOSE(sil_fscache_open_with_key, fscache_open_with_key);
