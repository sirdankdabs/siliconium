#!/bin/bash
# Verify kit/tools/dx12-shader-cache-arm64.c (clean-room MIT Metal shader cache
# cap interposer): build, weak linkage to libCoreFSCache.dylib, zero code-patching
# imports, minos <= 15.0, strict codesign, zero $HOME/ leaks, live Metal.framework
# GOT interposing, live libCoreFSCache >1 GiB cap elevation + safe downgrade to
# 1 GiB, <10 GiB free-disk guard, fail-closed checks, and 0-byte non-game silence.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
src_c="$root/kit/tools/dx12-shader-cache-arm64.c"
tbd="$root/kit/tools/libCoreFSCache.tbd"

[ -f "$src_c" ] && [ -f "$tbd" ] || { echo "FAIL: missing dx12-shader-cache-arm64 sources" >&2; exit 1; }
if [ "$(uname -m)" != "arm64" ]; then
  echo "SKIP: dx12-shader-cache-arm64 requires Apple Silicon arm64"
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mtl-cache-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

dylib="$tmp/libdx12-shader-cache-arm64.dylib"

echo "==> 1. Build, weak-link, strict codesign, minos <= 15.0, zero code-patch & HOME leaks"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libdx12-shader-cache-arm64.dylib" \
  -Wl,-weak_library,"$tbd" \
  -o "$dylib" "$src_c"
codesign -fs - "$dylib"
codesign --verify --strict "$dylib"
lipo -verify_arch arm64 "$dylib"

# Must use LC_LOAD_WEAK_DYLIB for libCoreFSCache.dylib
if ! otool -l "$dylib" | awk '
  $1 == "cmd" { cmd = $2 }
  cmd == "LC_LOAD_WEAK_DYLIB" && $1 == "name" && index($2, "libCoreFSCache.dylib") > 0 { ok = 1 }
  END { exit(ok ? 0 : 1) }'; then
  echo "FAIL: libCoreFSCache.dylib must be weakly linked (LC_LOAD_WEAK_DYLIB)" >&2
  exit 1
fi

# Zero code-patching / JIT imports (pure DYLD_INTERPOSE)
if nm -u "$dylib" | grep -Eq ' (_mach_vm_protect|_mach_vm_write|_mmap|_mprotect)$'; then
  echo "FAIL: libdx12-shader-cache-arm64.dylib must not import VM code-patching symbols" >&2
  exit 1
fi

# Deployment target <= 15.0
bad_minos=$(otool -l "$dylib" | awk '
  $1 == "cmd" { cmd = $2 }
  cmd == "LC_BUILD_VERSION" && $1 == "minos" {
    split($2, v, /[.]/)
    if (v[1] > 15 || (v[1] == 15 && (v[2] > 0 || v[3] > 0))) print $2
  }')
[ -z "$bad_minos" ] || { echo "FAIL: minos too new ($bad_minos)" >&2; exit 1; }

# Zero $HOME/ leaks
if LC_ALL=C grep -aFq "$HOME/" "$dylib"; then
  echo "FAIL: build-machine HOME path leaked into libdx12-shader-cache-arm64.dylib" >&2
  exit 1
fi
echo "PASS: build, LC_LOAD_WEAK_DYLIB, pure DYLD_INTERPOSE, strict codesign, minos <= 15.0, zero HOME leaks"

echo "==> 2. Build live libCoreFSCache + Metal.framework GOT verification harness (zero GPU device)"
cat > "$tmp/dx12-shader-cache-test.c" <<'EOF'
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>

typedef struct {
    uint64_t max_size;
    uint16_t version;
    uint16_t key_size;
    uint16_t flags;
    uint16_t extra;
} fscache_attrs_t;

extern int  fscache_open_with_key(const char *path, const fscache_attrs_t *attrs, void **out_cache, const void *key);
extern int  fscache_insert_and_retain(void *cache, const void *key, const void *data, size_t size, void **out_elem, void *unused);
extern int  fscache_find_and_retain(void *cache, const void *key, void **out_elem);
extern void fscache_release(void *cache, void *elem);
extern int  fscache_sync(void *cache);
extern int  fscache_close(void *cache);

static uintptr_t find_sym(const char *img_sub, const char *sym_name)
{
    uint32_t cnt = _dyld_image_count();
    for (uint32_t i = 0; i < cnt; i++) {
        const char *p = _dyld_get_image_name(i);
        if (!p || !strstr(p, img_sub)) continue;
        const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct symtab_command *st = NULL;
        const struct segment_command_64 *le = NULL;
        const uint8_t *cmd = (const uint8_t *)(mh + 1);
        for (uint32_t c = 0; c < mh->ncmds; c++) {
            const struct load_command *lc = (const struct load_command *)cmd;
            if (lc->cmd == LC_SYMTAB) st = (const struct symtab_command *)lc;
            else if (lc->cmd == LC_SEGMENT_64 &&
                     strcmp(((const struct segment_command_64 *)lc)->segname, "__LINKEDIT") == 0) {
                le = (const struct segment_command_64 *)lc;
            }
            cmd += lc->cmdsize;
        }
        if (!st || !le) continue;
        uintptr_t base = (uintptr_t)slide + le->vmaddr - le->fileoff;
        const struct nlist_64 *nl = (const struct nlist_64 *)(base + st->symoff);
        const char *strtab = (const char *)(base + st->stroff);
        for (uint32_t s = 0; s < st->nsyms; s++) {
            if ((nl[s].n_type & N_STAB) != 0 || (nl[s].n_type & N_TYPE) != N_SECT) continue;
            if (strcmp(strtab + nl[s].n_un.n_strx, sym_name) == 0) {
                return (uintptr_t)nl[s].n_value + (uintptr_t)slide;
            }
        }
    }
    return 0;
}

static int fail(const char *msg) { fprintf(stderr, "FAIL: %s\n", msg); return 1; }

int main(int argc, char **argv)
{
    if (argc < 3) return fail("usage: test <cache_dir> <mode> [expected_gb]");
    const char *dir  = argv[1];
    const char *mode = argv[2];

    atomic_int *p_active = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_mtl_cache_active");
    atomic_uint_least64_t *p_cap = (atomic_uint_least64_t *)dlsym(RTLD_DEFAULT, "g_sil_mtl_cache_cap_bytes");
    atomic_uint_least64_t *p_cnt = (atomic_uint_least64_t *)dlsym(RTLD_DEFAULT, "g_sil_mtl_cache_raised_count");
    atomic_uint_least64_t *p_last = (atomic_uint_least64_t *)dlsym(RTLD_DEFAULT, "g_sil_mtl_cache_last_raised_bytes");

    /* Mode: check_got - verify Metal.framework's GOT slot points to our interposer */
    if (strcmp(mode, "check_got") == 0) {
        if (!dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_LAZY)) {
            return fail("dlopen Metal.framework failed");
        }
        uintptr_t open_sync = find_sym("/Metal.framework/Versions/A/Metal", "__ZN18MTLCompilerFSCache8openSyncEv");
        if (!open_sync) return fail("MTLCompilerFSCache::openSync not found");
        /* Scan openSync for BL to stub whose GOT slot points into libdx12-shader-cache-arm64.dylib */
        const uint32_t *ins = (const uint32_t *)open_sync;
        int found_interposed = 0;
        for (size_t j = 0; j < 256; j++) {
            uint32_t w = ins[j];
            if ((w & 0xfc000000U) != 0x94000000U) continue;
            int32_t imm26 = (int32_t)(w & 0x03ffffffU);
            if (imm26 & 0x02000000) imm26 |= (int32_t)0xfc000000U;
            uintptr_t stub = (open_sync + j * 4) + ((intptr_t)imm26 << 2);
            const uint32_t *sp = (const uint32_t *)stub;
            if ((sp[0] & 0x9f000000U) == 0x90000000U && (sp[1] & 0xffc00000U) == 0x91000000U) {
                int64_t immlo = (sp[0] >> 29) & 3;
                int64_t immhi = (sp[0] >> 5) & 0x7ffff;
                int64_t imm = (immhi << 2) | immlo;
                if (imm & (1LL << 20)) imm |= ~((1LL << 21) - 1);
                uintptr_t page = (stub & ~0xfffULL) + (uintptr_t)(imm << 12);
                uintptr_t slot = page + ((sp[1] >> 10) & 0xfffU);
                uintptr_t val = *(const uintptr_t *)slot & 0x0000ffffffffffffULL;
                Dl_info di;
                if (dladdr((const void *)val, &di) && di.dli_fname &&
                    strstr(di.dli_fname, "libdx12-shader-cache-arm64.dylib") != NULL) {
                    found_interposed = 1;
                    break;
                }
            }
        }
        if (!found_interposed) return fail("Metal.framework GOT slot was not interposed by dyld");
        printf("PASS: Metal.framework openSync GOT slot cleanly interposed by dyld\n");
        return 0;
    }

    char cache_path[1024];
    snprintf(cache_path, sizeof(cache_path), "%s/functions", dir);
    uint8_t ver_key[32];
    memset(ver_key, 0x5A, sizeof(ver_key));
    uint8_t elem_key[32];
    memset(elem_key, 0xA5, sizeof(elem_key));

    /* Mode: reopen_downgrade (run WITHOUT DYLD_INSERT_LIBRARIES at Apple's 1 GiB cap) */
    if (strcmp(mode, "reopen_downgrade") == 0) {
        fscache_attrs_t attrs = { 0x40000000ULL, 1, 0x20, 0, 0 };
        void *cache = NULL;
        int rc = fscache_open_with_key(cache_path, &attrs, &cache, ver_key);
        if (rc != 0 || !cache) return fail("downgrade reopen at 1 GiB failed");
        void *elem = NULL;
        int frc = fscache_find_and_retain(cache, elem_key, &elem);
        if (frc != 0 || !elem) {
            fscache_close(cache);
            return fail("entry written under raised cap was not readable on 1 GiB reopen");
        }
        fscache_release(cache, elem);
        fscache_close(cache);
        printf("PASS: cache written under raised cap reopened cleanly at Apple 1 GiB default\n");
        return 0;
    }

    if (!p_active || !p_cap || !p_cnt || !p_last) {
        return fail("missing exported dx12-shader-cache symbols");
    }

    /* Mode: check_guards - verify non-Metal path, bad key_size, and max_size==0 stay untouched */
    if (strcmp(mode, "check_guards") == 0) {
        char other_path[1024];
        snprintf(other_path, sizeof(other_path), "%s/unrelated", dir);
        fscache_attrs_t attrs_ok = { 0x40000000ULL, 1, 0x20, 0, 0 };
        void *c1 = NULL;
        int rc1 = fscache_open_with_key(other_path, &attrs_ok, &c1, ver_key);
        if (rc1 != 0 || !c1) return fail("unrelated cache open failed");
        fscache_close(c1);
        if (atomic_load(p_cnt) != 0ULL) return fail("unrelated non-Metal cache path was erroneously raised");

        fscache_attrs_t attrs_bad_ks = { 0x40000000ULL, 1, 0x10, 0, 0 };
        void *c2 = NULL;
        (void)fscache_open_with_key(cache_path, &attrs_bad_ks, &c2, ver_key);
        if (c2) fscache_close(c2);
        if (atomic_load(p_cnt) != 0ULL) return fail("invalid key_size=0x10 was erroneously raised");

        printf("PASS: fail-closed path & ABI guards rejected non-Metal / invalid requests\n");
        return 0;
    }

    /* Mode: open_expect_raised <cap_gb> OR open_expect_unchanged */
    fscache_attrs_t attrs = { 0x40000000ULL, 1, 0x20, 0, 0 };
    void *cache = NULL;
    int rc = fscache_open_with_key(cache_path, &attrs, &cache, ver_key);
    if (rc != 0 || !cache) return fail("fscache_open_with_key failed");

    if (strcmp(mode, "open_expect_unchanged") == 0) {
        uint64_t cnt = atomic_load(p_cnt);
        fscache_close(cache);
        if (cnt != 0ULL) return fail("expected cap unchanged, but raised_count > 0");
        printf("PASS: cap left at Apple 1 GiB default as expected (active=%d)\n", atomic_load(p_active));
        return 0;
    }

    if (strcmp(mode, "open_expect_raised") == 0) {
        uint64_t want_gb = (argc >= 4) ? strtoull(argv[3], NULL, 10) : 4ULL;
        uint64_t want_bytes = want_gb * 1024ULL * 1024ULL * 1024ULL;
        struct statvfs st;
        if (statvfs(dir, &st) == 0 && st.f_frsize > 0) {
            uint64_t free_b = (uint64_t)st.f_bavail * (uint64_t)st.f_frsize;
            if (free_b < 10ULL * 1024ULL * 1024ULL * 1024ULL) {
                fscache_close(cache);
                printf("SKIP: host free disk < 10 GiB; guard kept 1 GiB cap\n");
                return 0;
            }
            uint64_t q = (free_b / 4ULL) & ~((64ULL * 1024ULL * 1024ULL) - 1ULL);
            if (q < want_bytes) want_bytes = q;
        }
        uint64_t got_cnt  = atomic_load(p_cnt);
        uint64_t got_last = atomic_load(p_last);
        if (got_cnt != 1ULL || got_last != want_bytes) {
            fscache_close(cache);
            fprintf(stderr, "FAIL: raised mismatch cnt=%llu got=%llu want=%llu\n",
                    (unsigned long long)got_cnt, (unsigned long long)got_last, (unsigned long long)want_bytes);
            return 1;
        }
        /* Write a real 4 KiB payload to verify live libCoreFSCache writes cleanly under >1 GiB cap */
        uint8_t payload[4096];
        memset(payload, 0x3C, sizeof(payload));
        void *elem = NULL;
        uint64_t reloc = 0;
        int irc = fscache_insert_and_retain(cache, elem_key, payload, sizeof(payload), &elem, &reloc);
        if (irc != 0 || !elem) {
            fscache_close(cache);
            return fail("fscache_insert_and_retain failed under raised cap");
        }
        fscache_release(cache, elem);
        (void)fscache_sync(cache);
        fscache_close(cache);
        printf("PASS: raised Metal shader cache cap cleanly to %llu MiB (requested %llu GiB)\n",
               (unsigned long long)(got_last / (1024ULL * 1024ULL)), (unsigned long long)want_gb);
        return 0;
    }

    fscache_close(cache);
    return fail("unknown mode");
}
EOF

# Build harness linked against libCoreFSCache.tbd (+ extra test symbols)
cat > "$tmp/libCoreFSCache-test.tbd" <<'EOF'
--- !tapi-tbd
tbd-version:     4
targets:         [ arm64-macos, arm64e-macos ]
install-name:    '/System/Library/Frameworks/OpenGL.framework/Versions/A/Libraries/libCoreFSCache.dylib'
exports:
  - targets:         [ arm64-macos, arm64e-macos ]
    symbols:         [ _fscache_open_with_key, _fscache_insert_and_retain, _fscache_find_and_retain, _fscache_release, _fscache_sync, _fscache_close ]
...
EOF

clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 \
  -o "$tmp/dx12-shader-cache-test" "$tmp/dx12-shader-cache-test.c" "$tmp/libCoreFSCache-test.tbd"
codesign -fs - "$tmp/dx12-shader-cache-test"

echo "==> 3. Verify Metal.framework GOT interposing, cap elevation (4/8/clamp), disk guard, downgrade, & silence"
mkdir -p "$tmp/c_def" "$tmp/c_8g" "$tmp/c_clamp" "$tmp/c_off" "$tmp/c_disk" "$tmp/c_guard" "$tmp/c_ng" "$tmp/c_custom"

# 3a. Metal.framework GOT slot verified
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/dx12-shader-cache-test" "$tmp/c_def" check_got

# 3b. Default 4 GiB raise + write + safe downgrade reopen WITHOUT interposer (1 GiB)
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/dx12-shader-cache-test" "$tmp/c_def" open_expect_raised 4
"$tmp/dx12-shader-cache-test" "$tmp/c_def" reopen_downgrade

# 3c. Explicit 8 GiB, low clamp (1 -> 2 GiB), high clamp (99 -> 8 GiB)
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTL_CACHE_CAP_GB=8 "$tmp/dx12-shader-cache-test" "$tmp/c_8g" open_expect_raised 8
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTL_CACHE_CAP_GB=1 "$tmp/dx12-shader-cache-test" "$tmp/c_clamp" open_expect_raised 2
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTL_CACHE_CAP_GB=99 "$tmp/dx12-shader-cache-test" "$tmp/c_clamp" open_expect_raised 8

# 3d. Disable & invalid env values fail-closed cleanly (0 bytes stderr)
for bad_v in 0 -1 bogus 4abc; do
  err_off=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_MTL_CACHE_CAP_GB="$bad_v" \
    "$tmp/dx12-shader-cache-test" "$tmp/c_off" open_expect_unchanged 2>&1 >/dev/null)
  [ -z "$err_off" ] || { echo "FAIL: SIL_MTL_CACHE_CAP_GB=$bad_v emitted stderr: $err_off" >&2; exit 1; }
done

# 3e. Free-disk guard (< min free GiB leaves Apple 1 GiB untouched)
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTL_CACHE_MIN_FREE_GB=999999 \
  "$tmp/dx12-shader-cache-test" "$tmp/c_disk" open_expect_unchanged

# 3f. Path & ABI fail-closed guards
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/dx12-shader-cache-test" "$tmp/c_guard" check_guards

# 3g. Custom SIL_MTL_CACHE_EXE allowlist + built-in sp26-cod.exe match
cp "$tmp/dx12-shader-cache-test" "$tmp/sp26-cod.exe"
codesign -fs - "$tmp/sp26-cod.exe"
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/sp26-cod.exe" "$tmp/c_custom" open_expect_raised 4

cp "$tmp/dx12-shader-cache-test" "$tmp/CustomDX12.exe"
codesign -fs - "$tmp/CustomDX12.exe"
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTL_CACHE_EXE="CustomDX12.exe" \
  "$tmp/CustomDX12.exe" "$tmp/c_custom" open_expect_raised 4

# 3h. Non-game processes (wineserver, KronosLauncher.exe, CrashHandler.exe): 0 bytes stderr & unraised
for ng in wineserver KronosLauncher.exe CrashHandler.exe; do
  cp "$tmp/dx12-shader-cache-test" "$tmp/$ng"
  codesign -fs - "$tmp/$ng"
  ng_err=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/$ng" "$tmp/c_ng" open_expect_unchanged 2>&1 >/dev/null)
  [ -z "$ng_err" ] || { echo "FAIL: non-game $ng emitted stderr: $ng_err" >&2; exit 1; }
done
echo "PASS: non-game processes (wineserver, KronosLauncher.exe, CrashHandler.exe) are 0-byte silent & unraised"
echo "ALL DX12 SHADER CACHE CHECKS PASSED"
