/*
 * Siliconium: Call of Duty: Modern Warfare (2019) Rosetta 2, Bink2, and
 * D3DMetal fragment-NaN runtime interposer for Native Rosetta 2 + Wine 11.0 +
 * Apple GPTK 4 (D3DMetal 4).
 *
 * Strictly scoped to ModernWarfare.exe (never activates in wineserver, sc.exe,
 * bootstrapper, CrashHandler, or any other process). No game files or Windows
 * system DLLs modified. The offline 1.67 launcher also opts in to canonical
 * encoding of hot NOPs in private memory for the lifetime of the game.
 *
 * Fixes:
 *   1. Rosetta 2 HINT_NOP SIGILL interposer:
 *      ModernWarfare.exe executes register-form HINT_NOP encodings (0F 18..1F,
 *      0F 0D) that Rosetta 2 rejects with SIGILL. Under a Windows VEH DLL,
 *      ModernWarfare.exe's dynamic Arxan first-position VEH races with HINT_NOP
 *      on other threads and crashes with ACCESS_VIOLATION -> FAST_FAIL.
 *      Interposing POSIX sigaction(SIGILL) advances RIP past HINT_NOP before
 *      Wine converts it to a Windows exception, eliminating the VEH race,
 *      keeping hid.dll/dwmapi.dll 100% stock Wine builtin, and forwarding
 *      intentional UD2 (0F 0B) exceptions untouched to Wine/Arxan.
 *
 *   2. D3DMetal timestamp DIV/IDIV SIGFPE interposer:
 *      Handles FPE_INTDIV on F6/F7 DIV/IDIV instructions if D3DMetal returns 0
 *      for ID3D12CommandQueue::GetTimestampFrequency().
 *
 *   3. Bink2 cutscene pixelated-block fix (disable with MW19_BINK_FIX=0):
 *      Dynamically locates bink2w64.dll's PE export table in memory (no
 *      hardcoded addresses, zero disk modification) and applies three surgical
 *      in-memory patches:
 *        - BinkGetGPUDataBuffersInfo -> return 0 (use clean CPU Bink2 decode
 *          instead of BinkGPU D3D12 compute shaders)
 *        - BinkShouldSkip -> return 0 (never drop predicted delta frames)
 *        - BinkDoFrameAsyncMulti -> synchronous BinkDoFrame + return 1
 *          (guarantees Y/Cr/Cb planes finish decoding before GPU upload,
 *          eliminating corrupted magenta/red/blue/white 16x16 macroblocks)
 *
 *   4. D3DMetal fragment shader NaN-to-zero flush (disable with MW19_FLUSH_FRAG_NAN=0):
 *      Uses _dyld_register_func_for_add_image (native macOS side only, invisible
 *      to Windows/Arxan) so when D3DMetal loads libmetalirconverter.dylib,
 *      IRCompilerFlushFragmentColorNanToZero(compiler, enable) always sets the
 *      flush-NaN-to-zero flag to true (reading the struct offset dynamically
 *      from the live binary). Eliminates glowing black/cyan NaN pixel blocks on
 *      character faces (SSS), bright NVG lights, and HDR bloom/SMAA T2x passes
 *      at ~1% GPU cost without enabling heavy D3DM_BOUNDS_CHECK / SAMPLE_NAN.
 */

#include <crt_externs.h>
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/ucontext.h>
#include <unistd.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(unsigned long)&_replacement, \
        (const void *)(unsigned long)&_replacee \
    };

static struct sigaction g_wine_sigill;
static int g_have_wine_sigill = 0;
static struct sigaction g_wine_sigfpe;
static int g_have_wine_sigfpe = 0;
static int g_is_mw19 = -1;

static const char *path_leaf(const char *s)
{
    const char *leaf = s;
    for (const char *p = s; *p; p++) {
        if (*p == '/' || *p == '\\') leaf = p + 1;
    }
    return leaf;
}

static int is_mw19_process(void)
{
    if (g_is_mw19 >= 0) return g_is_mw19;
    int *argcp = _NSGetArgc();
    char ***argvp = _NSGetArgv();
    if (!argcp || !argvp || !*argvp) {
        g_is_mw19 = 0;
        return 0;
    }
    int argc = *argcp;
    char **argv = *argvp;
    int matched = 0;
    for (int i = 0; i < argc && i < 12; i++) {
        if (!argv[i]) continue;
        const char *leaf = path_leaf(argv[i]);
        if (strcasestr(leaf, "CrashHandler") || strcasestr(leaf, "bootstrapper")) {
            g_is_mw19 = 0;
            return 0;
        }
        if (strcasecmp(leaf, "ModernWarfare.exe") == 0) {
            matched = 1;
        }
    }
    g_is_mw19 = matched;
    return matched;
}

/* Decode x86-64 ModRM + optional SIB + displacement starting at p[i] within max_len. */
static int decode_modrm(const uint8_t *p, int i, int max_len)
{
    if (i >= max_len) return 0;
    uint8_t modrm = p[i++];
    uint8_t mod = (modrm >> 6) & 3;
    uint8_t rm  = modrm & 7;
    if (mod == 3) return i;
    if (rm == 4) {
        if (i >= max_len) return 0;
        uint8_t sib = p[i++];
        if (mod == 0 && (sib & 7) == 5) i += 4;
    } else if (mod == 0 && rm == 5) {
        i += 4;
    }
    if (mod == 1) i += 1;
    else if (mod == 2) i += 4;
    return (i <= max_len) ? i : 0;
}

/* Decode x86-64 HINT_NOP (0F 18..1F, 0F 0D) length in bytes; 0 otherwise. */
static int decode_hint_nop(const uint8_t *p, int max_len)
{
    int i = 0;
    while (i < 10 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66 || b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
            b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65) {
            i++;
        } else {
            break;
        }
    }
    if (i < max_len && (p[i] & 0xF0) == 0x40) i++;
    if (i + 2 >= max_len) return 0;
    if (p[i] != 0x0F) return 0;
    uint8_t op2 = p[i + 1];
    if (!((op2 >= 0x18 && op2 <= 0x1F) || op2 == 0x0D)) return 0;
    i += 2;
    return decode_modrm(p, i, max_len);
}

/* Decode x86-64 DIV / IDIV (F6 /6|/7, F7 /6|/7) length in bytes; 0 otherwise. */
static int decode_div_idiv(const uint8_t *p, int max_len, int *op_kind)
{
    int i = 0, has_66 = 0, has_rex_w = 0;
    while (i < 10 && i < max_len) {
        uint8_t b = p[i];
        if (b == 0x66) {
            has_66 = 1;
            i++;
        } else if (b == 0x67 || b == 0xF0 || b == 0xF2 || b == 0xF3 ||
                   b == 0x26 || b == 0x2E || b == 0x36 || b == 0x3E || b == 0x64 || b == 0x65) {
            i++;
        } else {
            break;
        }
    }
    if (i < max_len && (p[i] & 0xF0) == 0x40) {
        if (p[i] & 0x08) has_rex_w = 1;
        i++;
    }
    if (i + 1 >= max_len) return 0;
    uint8_t op = p[i];
    if (op != 0xF6 && op != 0xF7) return 0;
    uint8_t reg = (p[i + 1] >> 3) & 7;
    if (reg != 6 && reg != 7) return 0;
    i++;
    if (op == 0xF6) *op_kind = 1;
    else if (has_66 && !has_rex_w) *op_kind = 2;
    else *op_kind = 3;
    return decode_modrm(p, i, max_len);
}

static int safe_read(uint64_t addr, void *dst, size_t sz);
#include "mw19-hot-nop.h"

static void chain_saved_sigaction(int sig, siginfo_t *info, void *uap,
                                  const struct sigaction *saved, int have_saved)
{
    if (have_saved) {
        if ((saved->sa_flags & SA_SIGINFO) && saved->sa_sigaction) {
            saved->sa_sigaction(sig, info, uap);
            return;
        }
        if (!(saved->sa_flags & SA_SIGINFO)) {
            if (saved->sa_handler == SIG_IGN) {
                return;
            }
            if (saved->sa_handler != SIG_DFL) {
                saved->sa_handler(sig);
                return;
            }
        }
    }
    struct sigaction dfl;
    memset(&dfl, 0, sizeof(dfl));
    dfl.sa_handler = SIG_DFL;
    sigaction(sig, &dfl, NULL);
    sigset_t unblock;
    sigemptyset(&unblock);
    sigaddset(&unblock, sig);
    pthread_sigmask(SIG_UNBLOCK, &unblock, NULL);
    raise(sig);
}

static int safe_read_insn(uint64_t rip, uint8_t buf[16])
{
    if (safe_read(rip, buf, 16)) return 16;
    size_t to_page_end = (size_t)(0x1000ULL - (rip & 0xFFFULL));
    if (to_page_end > 16) to_page_end = 16;
    if (to_page_end > 0 && safe_read(rip, buf, to_page_end)) return (int)to_page_end;
    return 0;
}

static void mw19_sigill_handler(int sig, siginfo_t *info, void *uap)
{
    ucontext_t *uc = (ucontext_t *)uap;
    if (uc && uc->uc_mcontext) {
        uint64_t rip = uc->uc_mcontext->__ss.__rip;
        if (rip >= 0x10000ULL && rip < 0x7fffffffffffULL) {
            uint8_t insn[16];
            int avail = safe_read_insn(rip, insn);
            int len = avail > 0 ? decode_hint_nop(insn, avail) : 0;
            if (len > 0) {
                count_nop(rip, len);
                uc->uc_mcontext->__ss.__rip = rip + (uint64_t)len;
                return;
            }
        }
    }
    chain_saved_sigaction(sig, info, uap, &g_wine_sigill, g_have_wine_sigill);
}

static void mw19_sigfpe_handler(int sig, siginfo_t *info, void *uap)
{
    ucontext_t *uc = (ucontext_t *)uap;
    if (uc && uc->uc_mcontext && info && info->si_code == FPE_INTDIV) {
        uint64_t rip = uc->uc_mcontext->__ss.__rip;
        if (rip >= 0x10000ULL && rip < 0x7fffffffffffULL) {
            uint8_t insn[16];
            int avail = safe_read_insn(rip, insn);
            int op_kind = 0;
            int len = avail > 0 ? decode_div_idiv(insn, avail, &op_kind) : 0;
            if (len > 0) {
                if (op_kind == 1) {
                    uc->uc_mcontext->__ss.__rax &= ~0xFFFFULL;
                } else if (op_kind == 2) {
                    uc->uc_mcontext->__ss.__rax &= ~0xFFFFULL;
                    uc->uc_mcontext->__ss.__rdx &= ~0xFFFFULL;
                } else {
                    uc->uc_mcontext->__ss.__rax = 0;
                    uc->uc_mcontext->__ss.__rdx = 0;
                }
                uc->uc_mcontext->__ss.__rip = rip + (uint64_t)len;
                return;
            }
        }
    }
    chain_saved_sigaction(sig, info, uap, &g_wine_sigfpe, g_have_wine_sigfpe);
}

static int my_sigaction(int sig, const struct sigaction *act, struct sigaction *oact)
{
    if (!is_mw19_process()) {
        return sigaction(sig, act, oact);
    }

    struct sigaction *saved = NULL;
    int *have = NULL;
    void (*handler)(int, siginfo_t *, void *) = NULL;

    if (sig == SIGILL) {
        saved = &g_wine_sigill;
        have = &g_have_wine_sigill;
        handler = mw19_sigill_handler;
    } else if (sig == SIGFPE) {
        saved = &g_wine_sigfpe;
        have = &g_have_wine_sigfpe;
        handler = mw19_sigfpe_handler;
    } else {
        return sigaction(sig, act, oact);
    }

    if (!act) {
        if (oact && *have) {
            *oact = *saved;
            return 0;
        }
        return sigaction(sig, NULL, oact);
    }
    struct sigaction prev_saved = *saved;
    int had_prev = *have;
    *saved = *act;
    *have = 1;

    struct sigaction wrapped = *act;
    wrapped.sa_flags |= SA_SIGINFO;
    wrapped.sa_sigaction = handler;
    int rc = sigaction(sig, &wrapped, oact);
    if (rc != 0) {
        *saved = prev_saved;
        *have = had_prev;
        return rc;
    }
    if (oact && had_prev) {
        *oact = prev_saved;
    }
    return 0;
}

DYLD_INTERPOSE(my_sigaction, sigaction)

/* --- Shared safe VM read / CoW patch helpers --- */

static int safe_read(uint64_t addr, void *dst, size_t sz)
{
    mach_vm_size_t got = 0;
    return mach_vm_read_overwrite(mach_task_self(), addr, sz,
                                  (mach_vm_address_t)dst, &got) == KERN_SUCCESS && got == sz;
}

static int patch_code(uint64_t addr, const uint8_t *bytes, size_t len)
{
    uint64_t pg = addr & ~0xFFFULL;
    size_t span = ((((addr + len - 1) & ~0xFFFULL) - pg) + 0x1000);
    kern_return_t kr = mach_vm_protect(mach_task_self(), pg, span, FALSE,
                                       VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    if (kr != KERN_SUCCESS) {
        kr = mach_vm_protect(mach_task_self(), pg, span, FALSE,
                             VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE);
    }
    if (kr != KERN_SUCCESS) return 0;
    if (mach_vm_write(mach_task_self(), addr, (vm_offset_t)bytes, (mach_msg_type_number_t)len) != KERN_SUCCESS) {
        return 0;
    }
    mach_vm_protect(mach_task_self(), pg, span, FALSE, VM_PROT_READ | VM_PROT_EXECUTE);
    return 1;
}

/* --- D3DMetal native macOS fixes (invisible to Windows/Arxan) --- */

static int g_mlir_patched = 0;
static int g_tess_patched = 0;

static uint64_t find_macho_sym(const struct mach_header_64 *mh, intptr_t slide, const char *target)
{
    if (!mh || mh->magic != MH_MAGIC_64) return 0;
    const uint8_t *lc_ptr = (const uint8_t *)(mh + 1);
    const struct symtab_command *symtab = NULL;
    uint64_t linkedit_vmaddr = 0, linkedit_fileoff = 0;
    int have_linkedit = 0;

    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)lc_ptr;
        if (lc->cmdsize < sizeof(*lc)) break;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, SEG_LINKEDIT) == 0) {
                linkedit_vmaddr = seg->vmaddr;
                linkedit_fileoff = seg->fileoff;
                have_linkedit = 1;
            }
        } else if (lc->cmd == LC_SYMTAB) {
            symtab = (const struct symtab_command *)lc;
        }
        lc_ptr += lc->cmdsize;
    }
    if (!symtab || !have_linkedit || !symtab->nsyms) return 0;

    uintptr_t linkedit_base = (uintptr_t)((intptr_t)linkedit_vmaddr + slide - (intptr_t)linkedit_fileoff);
    const struct nlist_64 *syms = (const struct nlist_64 *)(linkedit_base + symtab->symoff);
    const char *strs = (const char *)(linkedit_base + symtab->stroff);

    for (uint32_t i = 0; i < symtab->nsyms; i++) {
        uint32_t strx = syms[i].n_un.n_strx;
        if (!strx || strx >= symtab->strsize) continue;
        if ((syms[i].n_type & N_TYPE) != N_SECT) continue;
        if (strcmp(strs + strx, target) == 0) {
            return (uint64_t)((intptr_t)syms[i].n_value + slide);
        }
    }
    return 0;
}

static void on_dyld_image_added(const struct mach_header *mh, intptr_t slide)
{
    if (!mh || mh->magic != MH_MAGIC_64) return;
    if (g_mlir_patched && g_tess_patched) return;

    Dl_info dli;
    if (!dladdr(mh, &dli) || !dli.dli_fname) return;

    /* 1. Force IRCompilerFlushFragmentColorNanToZero(compiler, true) in libmetalirconverter.dylib */
    if (!g_mlir_patched && strcasestr(dli.dli_fname, "libmetalirconverter.dylib")) {
        const char *env = getenv("MW19_FLUSH_FRAG_NAN");
        if (!env || env[0] != '0') {
            uint64_t sym = find_macho_sym((const struct mach_header_64 *)mh, slide,
                                          "__Z37IRCompilerFlushFragmentColorNanToZeroP10IRCompilerb");
            if (sym) {
                uint8_t orig[8];
                if (safe_read(sym, orig, sizeof(orig)) &&
                    orig[0] == 0x40 && orig[1] == 0x88 && orig[2] == 0xB7 && orig[7] == 0xC3) {
                    uint8_t repl[8] = {
                        0xC6, 0x87, orig[3], orig[4], orig[5], orig[6], 0x01, /* movb $1, off32(%rdi) */
                        0xC3                                                  /* retq */
                    };
                    if (patch_code(sym, repl, sizeof(repl))) {
                        uint32_t off = 0;
                        memcpy(&off, orig + 3, 4);
                        fprintf(stderr, "[mw19-mlir] enabled IRCompilerFlushFragmentColorNanToZero (offset 0x%x)\n", off);
                        fflush(stderr);
                        g_mlir_patched = 1;
                    }
                }
            }
        }
    }

    /* 2. Short-circuit D3DMStageCache::CompileHull -> NULL in D3DMetal.framework.
     *    IW8 precompiles 65-116 tessellation (HS+DS) PSOs even when tessellation is Off;
     *    Apple's AGX ObjectProgramKey compiler crashes MTLCompilerService 10x per PSO
     *    (thousands of XPC failures), freezing map/MP loads for 40-50s and killing
     *    concurrent innocent vs+fs PSOs with XPC_ERROR_CONNECTION_INTERRUPTED.
     *    Returning NULL takes D3DMetal's own clean no-op PSO path in nanoseconds. */
    if (!g_tess_patched && strcasestr(dli.dli_fname, "D3DMetal.framework")) {
        const char *env = getenv("MW19_SKIP_TESS");
        if (!env || env[0] != '0') {
            uint64_t sym = find_macho_sym(
                (const struct mach_header_64 *)mh, slide,
                "__ZN14D3DMStageCache11CompileHullERK18D3DMShaderBytecodeRK17D3DMRootSignatureb15IRStripCutIndex");
            if (sym) {
                /* Verify exact GPTK 4.0b4 x86_64 CompileHull prologue before patching:
                 *   push rbp; push r15; push r14; push r13; push r12; push rbx; sub rsp, 0xa8 */
                static const uint8_t expected_hull[17] = {
                    0x55,
                    0x41, 0x57,
                    0x41, 0x56,
                    0x41, 0x55,
                    0x41, 0x54,
                    0x53,
                    0x48, 0x81, 0xEC, 0xA8, 0x00, 0x00, 0x00
                };
                uint8_t got_hull[17];
                static const uint8_t ret_null[3] = { 0x31, 0xC0, 0xC3 }; /* xor eax, eax; ret */
                if (safe_read(sym, got_hull, sizeof(got_hull)) &&
                    memcmp(got_hull, expected_hull, sizeof(expected_hull)) == 0 &&
                    patch_code(sym, ret_null, sizeof(ret_null))) {
                    fprintf(stderr, "[mw19-d3dm] skipped D3DMStageCache::CompileHull (prevents MTLCompilerService crashes)\n");
                    fflush(stderr);
                    g_tess_patched = 1;
                }
            }
        }
    }
}

/* --- Bink2 cutscene macroblock-corruption fix --- */

static int try_patch_bink_at(uint64_t base)
{
    uint8_t hdr[0x400];
    if (!safe_read(base, hdr, sizeof(hdr))) return 0;
    if (hdr[0] != 'M' || hdr[1] != 'Z') return 0;
    uint32_t pe = 0;
    memcpy(&pe, hdr + 0x3c, 4);
    if (pe > 0x200) return 0;
    if (hdr[pe] != 'P' || hdr[pe + 1] != 'E' || hdr[pe + 2] != 0 || hdr[pe + 3] != 0) return 0;
    uint16_t magic = 0;
    memcpy(&magic, hdr + pe + 24, 2);
    if (magic != 0x20b) return 0; /* PE32+ */

    uint32_t exp_rva = 0, exp_sz = 0;
    memcpy(&exp_rva, hdr + pe + 24 + 112, 4);
    memcpy(&exp_sz, hdr + pe + 24 + 116, 4);
    if (!exp_rva || exp_sz < 40) return 0;

    uint32_t exp_dir[10];
    if (!safe_read(base + exp_rva, exp_dir, sizeof(exp_dir))) return 0;
    char dll_name[64];
    memset(dll_name, 0, sizeof(dll_name));
    if (!safe_read(base + exp_dir[3], dll_name, sizeof(dll_name) - 1)) return 0;
    if (strncasecmp(dll_name, "bink2w64", 8) != 0) return 0;

    uint32_t nnames = exp_dir[6];
    uint32_t funcs_rva = exp_dir[7], names_rva = exp_dir[8], ords_rva = exp_dir[9];
    if (nnames == 0 || nnames > 512) return 0;

    uint64_t va_gpu = 0, va_doframe = 0, va_asyncmulti = 0, va_skip = 0;
    for (uint32_t i = 0; i < nnames; i++) {
        uint32_t nrva = 0;
        if (!safe_read(base + names_rva + i * 4, &nrva, 4)) continue;
        char fname[64];
        memset(fname, 0, sizeof(fname));
        if (!safe_read(base + nrva, fname, sizeof(fname) - 1)) continue;
        uint16_t ord = 0;
        uint32_t frva = 0;
        if (!safe_read(base + ords_rva + i * 2, &ord, 2)) continue;
        if (!safe_read(base + funcs_rva + (uint32_t)ord * 4, &frva, 4)) continue;
        if (strcmp(fname, "BinkGetGPUDataBuffersInfo") == 0) va_gpu = base + frva;
        else if (strcmp(fname, "BinkDoFrame") == 0) va_doframe = base + frva;
        else if (strcmp(fname, "BinkDoFrameAsyncMulti") == 0) va_asyncmulti = base + frva;
        else if (strcmp(fname, "BinkShouldSkip") == 0) va_skip = base + frva;
    }
    if (!va_doframe || !va_asyncmulti) return 0;

    static const uint8_t ret0[3] = { 0x31, 0xC0, 0xC3 }; /* xor eax, eax; ret */
    int patched = 0;
    if (va_gpu && patch_code(va_gpu, ret0, sizeof(ret0))) patched++;
    if (va_skip && patch_code(va_skip, ret0, sizeof(ret0))) patched++;

    int64_t rel = (int64_t)va_doframe - (int64_t)(va_asyncmulti + 9);
    if (rel >= -2147483647LL && rel <= 2147483647LL) {
        int32_t rel32 = (int32_t)rel;
        uint8_t stub[19] = {
            0x48, 0x83, 0xEC, 0x28,       /* sub rsp, 0x28 */
            0xE8, 0, 0, 0, 0,             /* call BinkDoFrame */
            0x48, 0x83, 0xC4, 0x28,       /* add rsp, 0x28 */
            0xB8, 0x01, 0x00, 0x00, 0x00, /* mov eax, 1 */
            0xC3                          /* ret */
        };
        memcpy(stub + 5, &rel32, 4);
        if (patch_code(va_asyncmulti, stub, sizeof(stub))) patched++;
    } else {
        uint8_t stub[26] = {
            0x48, 0x83, 0xEC, 0x28,             /* sub rsp, 0x28 */
            0x48, 0xB8, 0, 0, 0, 0, 0, 0, 0, 0, /* movabs rax, BinkDoFrame */
            0xFF, 0xD0,                         /* call rax */
            0x48, 0x83, 0xC4, 0x28,             /* add rsp, 0x28 */
            0xB8, 0x01, 0x00, 0x00, 0x00,       /* mov eax, 1 */
            0xC3                                /* ret */
        };
        memcpy(stub + 6, &va_doframe, 8);
        if (patch_code(va_asyncmulti, stub, sizeof(stub))) patched++;
    }

    if (patched > 0) {
        fprintf(stderr, "[mw19-bink] applied %d Bink2 cutscene fixes (CPU sync decode)\n", patched);
        return 1;
    }
    return 0;
}

static void *bink_patch_thread(void *arg)
{
    (void)arg;
    for (int attempt = 0; attempt < 1200; attempt++) {
        mach_vm_address_t addr = 0x100000000ULL;
        while (addr < 0x700000000000ULL) {
            mach_vm_size_t sz = 0;
            vm_region_basic_info_data_64_t info;
            mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
            mach_port_t obj = MACH_PORT_NULL;
            kern_return_t kr = mach_vm_region(mach_task_self(), &addr, &sz,
                                              VM_REGION_BASIC_INFO_64,
                                              (vm_region_info_t)&info, &cnt, &obj);
            if (kr != KERN_SUCCESS) break;
            if ((info.protection & VM_PROT_READ) && sz >= 0x1000 && addr >= 0x100000000ULL) {
                if (try_patch_bink_at(addr)) return NULL;
            }
            if (sz == 0) break;
            addr += sz;
        }
        usleep(50000);
    }
    return NULL;
}

__attribute__((constructor))
static void mw19_init(void)
{
    if (!is_mw19_process()) return;
    _dyld_register_func_for_add_image(on_dyld_image_added);
    start_nop_worker();
    const char *env = getenv("MW19_BINK_FIX");
    if (env && env[0] == '0') return;
    pthread_t th;
    if (pthread_create(&th, NULL, bink_patch_thread, NULL) == 0) {
        pthread_detach(th);
    }
}
