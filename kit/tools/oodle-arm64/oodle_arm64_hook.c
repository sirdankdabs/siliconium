/*
 * Siliconium Native ARM64 Oodle (oo2core_8_win64.dll) Interposer for Wine 12 CrossArch
 * Copyright (c) 2026 Siliconium contributors
 * SPDX-License-Identifier: MIT
 *
 * Option A architecture (zero Windows cross-compiler, zero PE rebuild):
 *   1. Hooks libcrossarchitecture.so's _framework_init GOT slot to capture
 *      CrossArch's ec_bitmap (slots[7]), permission_tracker_add, and
 *      invalidate_region, plus ntdll.dll's CHPE __os_arm64x_dispatch_ret slot.
 *   2. Marks our static signed ARM64EC entry stub page (_sil_oodle_ec_entry_va)
 *      in ec_bitmap + permission_tracker_add (zero dynamic ARM64 executable pages!).
 *   3. Locates oo2core_8_win64.dll in guest memory, verifies the exact 20-byte
 *      position-independent prologue of OodleLZ_Decompress, and patches it to
 *      jump to a small x86-64 wrapper stub that invokes our ARM64EC Kraken
 *      decoder and falls back seamlessly to the relocated original x86-64
 *      prologue on any negative return (-1).
 *
 * Environment controls:
 *   SIL_OODLE_ARM64=0   Master kill switch (constructor exits as pure no-op)
 *   SIL_OODLE_DEBUG=1   Log hook installation and atexit decode/fallback stats
 *   SIL_OODLE_EXE=...   Optional comma-separated guest executable leaf allowlist
 */

#include "kraken_arm64.h"

#include <crt_externs.h>
#include <dlfcn.h>
#include <libkern/OSCacheControl.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <unistd.h>

typedef int  (*framework_init_fn)(uint32_t mach_thread, void *params);
typedef void (*perm_add_fn)(uint64_t addr, uint64_t size, uint32_t win_prot);
typedef void (*invalidate_region_fn)(uint32_t mach_thread, uint64_t addr, uint64_t size);
typedef int  (*is_ec_bitmap_fn)(uint64_t addr);

extern uint8_t sil_oodle_ec_stub_page[];
extern uint8_t sil_oodle_ec_entry_va[];

/* Read by _sil_oodle_ec_entry in oodle_arm64_tramp.S */
uint64_t *g_sil_arm64x_dispatch_ret_slot = NULL;

static framework_init_fn    g_orig_framework_init    = NULL;
static perm_add_fn          g_perm_tracker_add       = NULL;
static invalidate_region_fn g_orig_invalidate_region = NULL;
static is_ec_bitmap_fn      g_is_ec_bitmap           = NULL;
static uint64_t            *g_ec_bitmap              = NULL;

static const struct mach_header_64 *g_libca_mh = NULL;
static intptr_t                     g_libca_slide = 0;

static atomic_int      g_fi_hooked     = 0;
static atomic_int      g_ec_armed      = 0;
static atomic_int      g_oodle_patched = 0;
static int             g_debug         = 0;

/* Live telemetry (printed at exit when SIL_OODLE_DEBUG=1) */
static _Atomic uint64_t g_stat_native_hits    = 0;
static _Atomic uint64_t g_stat_native_bytes   = 0;
static _Atomic uint64_t g_stat_fb_args        = 0;
static _Atomic uint64_t g_stat_fb_header      = 0;
static _Atomic uint64_t g_stat_fb_decode      = 0;

static int env_flag_default(const char *name, int def_val) {
    const char *v = getenv(name);
    if (!v || !v[0]) return def_val;
    if (strcmp(v, "0") == 0 || strcasecmp(v, "false") == 0 || strcasecmp(v, "no") == 0) return 0;
    return 1;
}

static int safe_read(uint64_t addr, void *dst, size_t len) {
    mach_vm_size_t out_sz = 0;
    kern_return_t kr = mach_vm_read_overwrite(
        mach_task_self(), (mach_vm_address_t)addr, (mach_vm_size_t)len,
        (mach_vm_address_t)(uintptr_t)dst, &out_sz);
    return (kr == KERN_SUCCESS && out_sz == len);
}

static int patch_guest_bytes(uint64_t addr, const void *bytes, size_t len) {
    mach_vm_address_t page = addr & ~0xfffULL;
    mach_vm_size_t plen = ((addr + len + 0xfffULL) & ~0xfffULL) - page;
    kern_return_t kr = mach_vm_protect(
        mach_task_self(), page, plen, FALSE,
        VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) return 0;
    memcpy((void *)(uintptr_t)addr, bytes, len);
    sys_icache_invalidate((void *)(uintptr_t)addr, len);
    mach_vm_protect(mach_task_self(), page, plen, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    return 1;
}

/* =========================================================================
 * Native ARM64 Dispatcher invoked from _sil_oodle_ec_entry
 * ========================================================================= */
int64_t sil_oodle_arm64_dispatch(const uint8_t *compBuf, int64_t compBufSize,
                                 uint8_t *rawBuf, int64_t rawLen,
                                 const uint64_t *guest_rsp) {
    /* Fast sanity check on core pointer & length arguments */
    if (!compBuf || !rawBuf || compBufSize < 2 || rawLen <= 0 || !guest_rsp) {
        atomic_fetch_add_explicit(&g_stat_fb_args, 1, memory_order_relaxed);
        return -1;
    }

    /* Win64 stack arguments (relative to guest_rsp = S - 0x28):
     *   [+0x50] idx 10: fuzzSafe          (int)
     *   [+0x58] idx 11: checkCRC          (int)
     *   [+0x60] idx 12: verbosity         (int)
     *   [+0x68] idx 13: decBufBase        (void *)
     *   [+0x70] idx 14: decBufSize        (int64_t)
     *   [+0x78] idx 15: fpCallback        (void *)
     *   [+0x80] idx 16: callbackUserData  (void *)
     *   [+0x88] idx 17: decoderMemory     (void *)
     *   [+0x90] idx 18: decoderMemorySize (int64_t)
     *   [+0x98] idx 19: threadPhase       (int)
     */
    int32_t  checkCRC    = (int32_t)guest_rsp[11];
    uint64_t decBufBase  = guest_rsp[13];
    uint64_t fpCallback  = guest_rsp[15];
    int32_t  threadPhase = (int32_t)guest_rsp[19];

    /* Only offload standalone non-CRC, non-dictionary, non-callback full decodes.
     * threadPhase: OodleLZ_Decode_Unthreaded == 3 (also accept 0 for default callers). */
    if (checkCRC != 0 || decBufBase != 0 || fpCallback != 0 ||
        (threadPhase != 3 && threadPhase != 0)) {
        atomic_fetch_add_explicit(&g_stat_fb_args, 1, memory_order_relaxed);
        return -1;
    }

    if (!sil_kraken_header_supported(compBuf, (size_t)compBufSize)) {
        atomic_fetch_add_explicit(&g_stat_fb_header, 1, memory_order_relaxed);
        return -1;
    }

    int64_t res = sil_kraken_decompress(compBuf, (size_t)compBufSize,
                                        rawBuf, (size_t)rawLen);
    if (res == rawLen) {
        atomic_fetch_add_explicit(&g_stat_native_hits, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&g_stat_native_bytes, (uint64_t)rawLen, memory_order_relaxed);
        return res;
    }

    atomic_fetch_add_explicit(&g_stat_fb_decode, 1, memory_order_relaxed);
    return -1;
}

/* =========================================================================
 * Mach-O symbol & GOT lookup helpers
 * ========================================================================= */
static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *want) {
    if (!mh || mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    const struct segment_command_64 *linkedit = NULL;
    uint64_t text_vmaddr = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        } else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = seg;
            else if (strcmp(seg->segname, "__TEXT") == 0) text_vmaddr = seg->vmaddr;
        }
        lc_ptr += lc->cmdsize;
    }
    if (!symtab || !linkedit) return 0;
    (void)text_vmaddr;

    uintptr_t linkedit_base = (uintptr_t)slide + (uintptr_t)linkedit->vmaddr - (uintptr_t)linkedit->fileoff;
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkedit_base + symtab->symoff);
    const char *strs = (const char *)(linkedit_base + symtab->stroff);

    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        uint32_t strx = syms[i].n_un.n_strx;
        if (!strx || strx >= symtab->strsize) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        if (strcmp(strs + strx, want) == 0) {
            return (uint64_t)((uintptr_t)syms[i].n_value + (uintptr_t)slide);
        }
    }
    return 0;
}

static int hook_got_slot(const struct mach_header_64 *mh, intptr_t slide,
                         uint64_t target_addr, uint64_t replacement_addr) {
    uint64_t want = target_addr & 0x0000FFFFFFFFFFFFULL;
    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    int hooked = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            const struct section_64 *secs = (const struct section_64 *)(seg + 1);
            for (uint32_t s = 0; s < seg->nsects; s++) {
                uint32_t stype = secs[s].flags & SECTION_TYPE;
                if (stype != S_NON_LAZY_SYMBOL_POINTERS && stype != S_LAZY_SYMBOL_POINTERS &&
                    strncmp(secs[s].sectname, "__got", 16) != 0 &&
                    strncmp(secs[s].sectname, "__la_symbol_ptr", 16) != 0) continue;
                uint64_t *ptrs = (uint64_t *)((uintptr_t)secs[s].addr + (uintptr_t)slide);
                size_t cnt = (size_t)(secs[s].size / sizeof(uint64_t));
                for (size_t k = 0; k < cnt; k++) {
                    uint64_t cur = 0;
                    if (!safe_read((uint64_t)(uintptr_t)&ptrs[k], &cur, sizeof(cur))) continue;
                    if ((cur & 0x0000FFFFFFFFFFFFULL) == want) {
                        mach_vm_address_t page = ((uintptr_t)&ptrs[k]) & ~0xfffULL;
                        kern_return_t kr = mach_vm_protect(
                            mach_task_self(), page, 0x1000, FALSE,
                            VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                        if (kr == KERN_SUCCESS) {
                            ptrs[k] = replacement_addr;
                            hooked = 1;
                        }
                    }
                }
            }
        }
        lc_ptr += lc->cmdsize;
    }
    return hooked;
}

/* =========================================================================
 * Locate ntdll.dll's CHPE __os_arm64x_dispatch_ret slot (chpe[6])
 * ========================================================================= */
static uint64_t *find_ntdll_dispatch_ret_slot(void) {
    mach_vm_address_t addr = 0x100000000ULL;
    while (addr < 0x700000000000ULL) {
        mach_vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &sz, VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) {
            break;
        }
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000) {
            uint8_t hdr[0x400];
            if (safe_read(addr, hdr, sizeof(hdr)) && hdr[0] == 'M' && hdr[1] == 'Z') {
                uint32_t pe = 0;
                memcpy(&pe, hdr + 0x3c, 4);
                if (pe <= 0x200 && hdr[pe] == 'P' && hdr[pe + 1] == 'E' &&
                    hdr[pe + 2] == 0 && hdr[pe + 3] == 0) {
                    uint16_t magic = 0;
                    memcpy(&magic, hdr + pe + 24, 2);
                    if (magic == 0x20b) {
                        uint32_t exp_rva = 0, exp_sz = 0;
                        memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
                        memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
                        uint32_t exp_dir[10];
                        char nm[32] = {0};
                        if (exp_rva && exp_sz >= 40 &&
                            safe_read(addr + exp_rva, exp_dir, sizeof(exp_dir)) &&
                            safe_read(addr + exp_dir[3], nm, sizeof(nm) - 1) &&
                            strcasecmp(nm, "ntdll.dll") == 0) {
                            /* DataDirectory[10] = LoadConfig (opt + 112 + 80 = opt + 192) */
                            uint32_t lc_rva = 0, lc_sz = 0;
                            memcpy(&lc_rva, hdr + pe + 24 + 192, 4);
                            memcpy(&lc_sz,  hdr + pe + 24 + 196, 4);
                            if (lc_rva && lc_sz >= 0xd0) {
                                uint64_t chpe_va = 0;
                                if (safe_read(addr + lc_rva + 0xc8, &chpe_va, 8) && chpe_va > addr) {
                                    uint32_t chpe[8] = {0};
                                    if (safe_read(chpe_va, chpe, sizeof(chpe)) && chpe[6] != 0) {
                                        return (uint64_t *)(uintptr_t)(addr + chpe[6]);
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if (sz == 0) break;
        addr += sz;
    }
    return NULL;
}

/* =========================================================================
 * Patch oo2core_8_win64.dll!OodleLZ_Decompress -> x86 wrapper -> ARM64EC Kraken
 * ========================================================================= */
static const uint8_t kOodleDecompressPrologue[20] = {
    0x40, 0x55,                         /* push rbp          */
    0x53,                               /* push rbx          */
    0x56,                               /* push rsi          */
    0x57,                               /* push rdi          */
    0x41, 0x54,                         /* push r12          */
    0x41, 0x55,                         /* push r13          */
    0x41, 0x56,                         /* push r14          */
    0x41, 0x57,                         /* push r15          */
    0x48, 0x81, 0xec, 0xc8, 0x00, 0x00, 0x00 /* sub rsp, 0xc8 */
};

static int try_patch_oodle_at(uint64_t base) {
    if (atomic_load(&g_oodle_patched)) return 1;
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t magic = 0;
    memcpy(&magic, hdr + pe + 24, 2);
    if (magic != 0x20b) return 0;

    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz,  hdr + pe + 24 + 116, 4);
    if (!exp_rva || exp_sz < 40) return 0;

    uint32_t exp_dir[10];
    if (!safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) return 0;
    char dll_name[64];
    memset(dll_name, 0, sizeof(dll_name));
    if (!safe_read(base + exp_dir[3], dll_name, sizeof(dll_name) - 1)) return 0;
    if (strncasecmp(dll_name, "oo2core_8_win64", 15) != 0) return 0;

    uint32_t nnames = exp_dir[6];
    uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
    if (nnames == 0 || nnames > 1024) return 0;

    uint64_t va_decomp = 0;
    for (uint32_t i = 0; i < nnames; i++) {
        uint32_t nrva = 0;
        if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
        char fname[64];
        memset(fname, 0, sizeof(fname));
        if (!safe_read(base + nrva, fname, sizeof(fname) - 1)) continue;
        if (strcmp(fname, "OodleLZ_Decompress") == 0) {
            uint16_t ord = 0;
            uint32_t frva = 0;
            if (safe_read(base + ords_rva + i * 2, &ord, 2) &&
                safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) {
                va_decomp = base + frva;
            }
            break;
        }
    }
    if (!va_decomp) return 0;

    uint8_t pro[20];
    if (!safe_read(va_decomp, pro, sizeof(pro))) return 0;
    if (memcmp(pro, kOodleDecompressPrologue, sizeof(pro)) != 0) {
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] OodleLZ_Decompress prologue mismatch at 0x%llx; skipping safely\n",
                    (unsigned long long)va_decomp);
            fflush(stderr);
        }
        return 0;
    }

    /* Ensure ARM64EC dispatch_ret slot is populated before patching guest code */
    if (!g_sil_arm64x_dispatch_ret_slot || !*g_sil_arm64x_dispatch_ret_slot) {
        return 0;
    }

    /* Allocate 4 KB page for x86-64 wrapper + relocated original 20B prologue.
     * CrossArch JIT only reads x86 bytes (never natively executes them as ARM64),
     * and permission_tracker_add(..., 0x20) marks the page executable for guest x86. */
    uint8_t *stub = (uint8_t *)mmap(NULL, 0x1000, PROT_READ | PROT_WRITE,
                                    MAP_PRIVATE | MAP_ANON, -1, 0);
    if (stub == MAP_FAILED) return 0;

    uint64_t ec_entry = (uint64_t)(uintptr_t)&sil_oodle_ec_entry_va[0];
    uint64_t orig_resume = va_decomp + 20ULL;

    /* x86-64 wrapper stub:
     *   0x00: 48 89 4c 24 08        mov [rsp+0x08], rcx
     *   0x05: 48 89 54 24 10        mov [rsp+0x10], rdx
     *   0x0a: 4c 89 44 24 18        mov [rsp+0x18], r8
     *   0x0f: 4c 89 4c 24 20        mov [rsp+0x20], r9
     *   0x14: 48 83 ec 28           sub rsp, 0x28          ; 16B-align RSP before CALL
     *   0x18: 48 b8 <ec_entry>      mov rax, ec_entry_va
     *   0x22: ff d0                 call rax               ; enters ARM64EC fast-thunk!
     *   0x24: 48 83 c4 28           add rsp, 0x28
     *   0x28: 48 85 c0              test rax, rax
     *   0x2b: 78 01                 js .fallback (+1)
     *   0x2d: c3                    ret                    ; fast-path return!
     * .fallback (0x2e):
     *   0x2e: 48 8b 4c 24 08        mov rcx, [rsp+0x08]
     *   0x33: 48 8b 54 24 10        mov rdx, [rsp+0x10]
     *   0x38: 4c 8b 44 24 18        mov r8,  [rsp+0x18]
     *   0x3d: 4c 8b 4c 24 20        mov r9,  [rsp+0x20]
     *   0x42: <20B orig prologue>
     *   0x56: 48 b8 <orig_resume>   mov rax, orig + 20
     *   0x60: ff e0                 jmp rax
     */
    size_t p = 0;
    const uint8_t save_regs[] = {
        0x48, 0x89, 0x4c, 0x24, 0x08,
        0x48, 0x89, 0x54, 0x24, 0x10,
        0x4c, 0x89, 0x44, 0x24, 0x18,
        0x4c, 0x89, 0x4c, 0x24, 0x20,
        0x48, 0x83, 0xec, 0x28,
        0x48, 0xb8
    };
    memcpy(stub + p, save_regs, sizeof(save_regs)); p += sizeof(save_regs);
    memcpy(stub + p, &ec_entry, 8); p += 8;
    const uint8_t call_and_check[] = {
        0xff, 0xd0,
        0x48, 0x83, 0xc4, 0x28,
        0x48, 0x85, 0xc0,
        0x78, 0x01,
        0xc3,
        0x48, 0x8b, 0x4c, 0x24, 0x08,
        0x48, 0x8b, 0x54, 0x24, 0x10,
        0x4c, 0x8b, 0x44, 0x24, 0x18,
        0x4c, 0x8b, 0x4c, 0x24, 0x20
    };
    memcpy(stub + p, call_and_check, sizeof(call_and_check)); p += sizeof(call_and_check);
    memcpy(stub + p, kOodleDecompressPrologue, 20); p += 20;
    stub[p++] = 0x48; stub[p++] = 0xb8;
    memcpy(stub + p, &orig_resume, 8); p += 8;
    stub[p++] = 0xff; stub[p++] = 0xe0;

    mprotect(stub, 0x1000, PROT_READ);
    if (g_perm_tracker_add) {
        g_perm_tracker_add((uint64_t)(uintptr_t)stub, 0x1000ULL, 0x20U);
    }

    /* Patch OodleLZ_Decompress entry with 12B `mov rax, stub; jmp rax` + 8 NOPs */
    uint8_t jmp_patch[20];
    uint64_t stub_va = (uint64_t)(uintptr_t)stub;
    jmp_patch[0] = 0x48; jmp_patch[1] = 0xb8;
    memcpy(jmp_patch + 2, &stub_va, 8);
    jmp_patch[10] = 0xff; jmp_patch[11] = 0xe0;
    memset(jmp_patch + 12, 0x90, 8);

    if (!patch_guest_bytes(va_decomp, jmp_patch, sizeof(jmp_patch))) {
        return 0;
    }
    if (g_orig_invalidate_region) {
        uint64_t inv_start = va_decomp & ~0xfffULL;
        uint64_t inv_end   = (va_decomp + 20ULL + 0xfffULL) & ~0xfffULL;
        g_orig_invalidate_region(mach_thread_self(), inv_start, inv_end - inv_start);
    }

    atomic_store(&g_oodle_patched, 1);
    if (g_debug) {
        fprintf(stderr, "[sil-oodle] hooked oo2core_8_win64.dll!OodleLZ_Decompress @ 0x%llx -> stub=0x%llx -> ec_entry=0x%llx (dispatch_ret=0x%llx)\n",
                (unsigned long long)va_decomp, (unsigned long long)stub_va,
                (unsigned long long)ec_entry, (unsigned long long)*g_sil_arm64x_dispatch_ret_slot);
        fflush(stderr);
    }
    return 1;
}

static void scan_guest_vm_for_oodle(void) {
    mach_vm_address_t addr = 0x100000000ULL;
    while (addr < 0x700000000000ULL && !atomic_load(&g_oodle_patched)) {
        mach_vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (mach_vm_region(mach_task_self(), &addr, &sz, VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) {
            break;
        }
        if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && addr >= 0x100000000ULL) {
            try_patch_oodle_at(addr);
        }
        if (sz == 0) break;
        addr += sz;
    }
}

static void *oodle_watcher_thread(void *arg) {
    (void)arg;
    for (int attempt = 0; attempt < 400 && !atomic_load(&g_oodle_patched); attempt++) {
        if (!atomic_load(&g_ec_armed)) {
            usleep(5000);
            continue;
        }
        scan_guest_vm_for_oodle();
        if (!atomic_load(&g_oodle_patched)) {
            usleep(attempt < 80 ? 1000 : (attempt < 160 ? 25000 : 200000));
        }
    }
    return NULL;
}

/* =========================================================================
 * Hooked CrossArch framework_init: capture ec_bitmap + arm static EC page
 * ========================================================================= */
static void arm_ec_entry_page(void) {
    if (atomic_load(&g_ec_armed)) return;
    if (!g_ec_bitmap) {
        if (g_debug) { fprintf(stderr, "[sil-oodle] arm_ec: g_ec_bitmap is NULL\n"); fflush(stderr); }
        return;
    }

    uint64_t entry_va = (uint64_t)(uintptr_t)&sil_oodle_ec_entry_va[0];
    uint64_t entry_page = entry_va & ~0xfffULL;
    if (g_debug) {
        fprintf(stderr, "[sil-oodle] arm_ec: entry_va=0x%llx ec_bitmap=%p\n",
                (unsigned long long)entry_va, (void *)g_ec_bitmap);
        fflush(stderr);
    }
    if (entry_va > 0x7ffffffe0000ULL) {
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] ec_entry_va 0x%llx exceeds ec_bitmap range\n",
                    (unsigned long long)entry_va);
            fflush(stderr);
        }
        return;
    }

    uint64_t *slot = find_ntdll_dispatch_ret_slot();
    if (!slot) {
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] failed to locate ntdll.dll chpe[6] dispatch_ret slot\n");
            fflush(stderr);
        }
        return;
    }
    g_sil_arm64x_dispatch_ret_slot = slot;
    if (g_debug) {
        fprintf(stderr, "[sil-oodle] arm_ec: chpe6_slot=%p val=0x%llx\n",
                (void *)slot, (unsigned long long)*slot);
        fflush(stderr);
    }

    /* Set bit (entry_va >> 12) & 63 in ec_bitmap[entry_va >> 18] */
    uint64_t word_idx = entry_va >> 18;
    uint64_t bit_mask = 1ULL << ((entry_va >> 12) & 63U);
    uint64_t *word_ptr = &g_ec_bitmap[word_idx];
    uint64_t cur = 0;
    if (!safe_read((uint64_t)(uintptr_t)word_ptr, &cur, sizeof(cur))) {
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] ec_bitmap[%llu] unreadable at %p\n",
                    (unsigned long long)word_idx, (void *)word_ptr);
            fflush(stderr);
        }
        return;
    }
    mach_vm_address_t bm_page = ((uint64_t)(uintptr_t)word_ptr) & ~0xfffULL;
    mach_vm_protect(mach_task_self(), bm_page, 0x1000, FALSE, VM_PROT_READ | VM_PROT_WRITE);
    __atomic_fetch_or(word_ptr, bit_mask, __ATOMIC_SEQ_CST);

    if (g_perm_tracker_add) {
        g_perm_tracker_add(entry_page, 0x1000ULL, 0x20U);
    }

    int verified = g_is_ec_bitmap ? g_is_ec_bitmap(entry_va) : 1;
    if (!verified) {
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] is_host_region_ec_bitmap(0x%llx) returned 0!\n",
                    (unsigned long long)entry_va);
            fflush(stderr);
        }
        return;
    }

    atomic_store(&g_ec_armed, 1);
    if (g_debug) {
        fprintf(stderr, "[sil-oodle] armed static ARM64EC entry page @ 0x%llx (ec_bitmap=%p, chpe6_slot=%p)\n",
                (unsigned long long)entry_va, (void *)g_ec_bitmap, (void *)slot);
        fflush(stderr);
    }
}

static int my_framework_init(uint32_t mach_thread, void *params) {
    if (g_debug) {
        void **slots = (void **)params;
        fprintf(stderr, "[sil-oodle] my_framework_init params=%p slots[7]=%p orig=%p\n",
                params, params ? slots[7] : NULL, (void *)g_orig_framework_init);
        fflush(stderr);
    }
    if (params) {
        void **slots = (void **)params;
        if (slots[7] && !g_ec_bitmap) {
            g_ec_bitmap = (uint64_t *)slots[7];
        }
    }
    int rc = g_orig_framework_init(mach_thread, params);
    if (g_debug) {
        fprintf(stderr, "[sil-oodle] orig framework_init returned %d\n", rc);
        fflush(stderr);
    }
    arm_ec_entry_page();

    /* Immediate synchronous scan catches statically-imported oo2core_8_win64.dll
     * (like cod23-cod.exe) before guest main() runs; watcher catches LoadLibrary(). */
    if (atomic_load(&g_ec_armed) && !atomic_load(&g_oodle_patched)) {
        scan_guest_vm_for_oodle();
    }
    if (atomic_load(&g_ec_armed) && !atomic_load(&g_oodle_patched)) {
        pthread_t th;
        if (pthread_create(&th, NULL, oodle_watcher_thread, NULL) == 0) {
            pthread_detach(th);
        }
    }
    return rc;
}

static void on_dyld_image_added(const struct mach_header *mh, intptr_t slide) {
    if (!mh || mh->magic != MH_MAGIC_64) return;
    const struct mach_header_64 *mh64 = (const struct mach_header_64 *)mh;

    /* Find image path to match libcrossarchitecture.so and CrossArchitecture.framework */
    Dl_info dli;
    if (!dladdr((const void *)mh, &dli) || !dli.dli_fname) return;

    if (strcasestr(dli.dli_fname, "libcrossarchitecture.so") != NULL) {
        g_libca_mh = mh64;
        g_libca_slide = slide;
        uint64_t pa = find_macho_sym(mh64, slide, "__Z22permission_tracker_addyyj");
        if (pa) g_perm_tracker_add = (perm_add_fn)(uintptr_t)pa;
        uint64_t ie = find_macho_sym(mh64, slide, "__Z24is_host_region_ec_bitmapy");
        if (ie) g_is_ec_bitmap = (is_ec_bitmap_fn)(uintptr_t)ie;
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] saw libcrossarchitecture.so pa=%p ie=%p\n",
                    (void *)g_perm_tracker_add, (void *)g_is_ec_bitmap);
            fflush(stderr);
        }
    } else if (strcasestr(dli.dli_fname, "CrossArchitecture.framework") != NULL) {
        uint64_t p_fi = find_macho_sym(mh64, slide, "_framework_init");
        if (p_fi) g_orig_framework_init = (framework_init_fn)(uintptr_t)p_fi;
        uint64_t p_inv = find_macho_sym(mh64, slide, "_invalidate_region");
        if (p_inv) g_orig_invalidate_region = (invalidate_region_fn)(uintptr_t)p_inv;
        if (g_debug) {
            fprintf(stderr, "[sil-oodle] saw CrossArchitecture.framework fi=%p inv=%p\n",
                    (void *)g_orig_framework_init, (void *)g_orig_invalidate_region);
            fflush(stderr);
        }
    }

    if (g_libca_mh && !atomic_load(&g_fi_hooked)) {
        if (!g_orig_framework_init) {
            g_orig_framework_init = (framework_init_fn)dlsym(RTLD_DEFAULT, "framework_init");
        }
        if (!g_orig_invalidate_region) {
            g_orig_invalidate_region = (invalidate_region_fn)dlsym(RTLD_DEFAULT, "invalidate_region");
        }
        if (g_orig_framework_init) {
            if (hook_got_slot(g_libca_mh, g_libca_slide,
                              (uint64_t)(uintptr_t)g_orig_framework_init,
                              (uint64_t)(uintptr_t)&my_framework_init)) {
                atomic_store(&g_fi_hooked, 1);
                if (g_debug) {
                    fprintf(stderr, "[sil-oodle] hooked libcrossarchitecture.so framework_init GOT slot\n");
                    fflush(stderr);
                }
            }
        }
    }
}

static void on_process_exit(void) {
    if (!g_debug) return;
    uint64_t nh = atomic_load(&g_stat_native_hits);
    uint64_t nb = atomic_load(&g_stat_native_bytes);
    uint64_t fa = atomic_load(&g_stat_fb_args);
    uint64_t fh = atomic_load(&g_stat_fb_header);
    uint64_t fd = atomic_load(&g_stat_fb_decode);
    if (nh || fa || fh || fd) {
        fprintf(stderr, "[sil-oodle] stats: native_hits=%llu native_MB=%.2f fb_args=%llu fb_header=%llu fb_decode=%llu\n",
                (unsigned long long)nh, (double)nb / 1e6,
                (unsigned long long)fa, (unsigned long long)fh, (unsigned long long)fd);
        fflush(stderr);
    }
}

static int should_activate_for_process(void) {
    char ***argvp = _NSGetArgv();
    int *argcp = _NSGetArgc();
    if (!argvp || !*argvp || !argcp || *argcp <= 0) return 0;

    /* Reject known Wine/CoD helper processes */
    const char *rejects[] = {
        "wineserver", "wineboot", "services.exe", "winedevice", "conhost",
        "explorer.exe", "regedit", "sc.exe", "rundll32", "rpcss.exe",
        "svchost.exe", "plugplay.exe", "start.exe", "WerFault",
        "codCrashHandler", "CrashLogsGenerator", "bootstrapper", NULL
    };
    const char *allow = getenv("SIL_OODLE_EXE");
    int allow_matched = (allow == NULL || allow[0] == '\0');

    for (int i = 0; i < *argcp; i++) {
        const char *arg = (*argvp)[i];
        if (!arg) continue;
        const char *leaf = arg;
        for (const char *p = arg; *p; p++) {
            if (*p == '/' || *p == '\\') leaf = p + 1;
        }
        for (int r = 0; rejects[r]; r++) {
            if (strncasecmp(leaf, rejects[r], strlen(rejects[r])) == 0) return 0;
        }
        if (!allow_matched) {
            const char *cur = allow;
            while (*cur) {
                const char *comma = strchr(cur, ',');
                size_t len = comma ? (size_t)(comma - cur) : strlen(cur);
                if (len > 0 && strlen(leaf) == len && strncasecmp(leaf, cur, len) == 0) {
                    allow_matched = 1;
                    break;
                }
                if (!comma) break;
                cur = comma + 1;
            }
        }
    }
    return allow_matched;
}

__attribute__((constructor))
static void sil_oodle_arm64_ctor(void) {
    if (!env_flag_default("SIL_OODLE_ARM64", 1)) return;
    if (!should_activate_for_process()) return;

    g_debug = env_flag_default("SIL_OODLE_DEBUG", 0);
    if (g_debug) {
        fprintf(stderr, "[sil-oodle] ctor loaded pid=%d\n", (int)getpid());
        fflush(stderr);
    }
    atexit(on_process_exit);
    _dyld_register_func_for_add_image(on_dyld_image_added);
}
