#!/bin/bash
# Offline regression & live GPTK 4.0b4 verification for Hook 6 (SIL_CAP_FIX:
# D3D12Device::CheckFeatureSupport real MTLDevice caps) and Hook 7 (Fix A,
# SIL_EFT_W3D_FIX: libmetalirconverter early_fragment_tests + write_texture_3d)
# in libdx12-metal4-opt-arm64.dylib.
# Never launches any game or modifies user profiles / /Applications / dist/.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
src_c="$root/kit/tools/dx12-metal4-opt-arm64.c"
src_s="$root/kit/tools/dx12-metal4-opt-arm64.S"
payload_dylib="$root/kit/payload/dx12/libdx12-metal4-opt-arm64.dylib"

[ -f "$src_c" ] && [ -f "$src_s" ] && [ -f "$payload_dylib" ] || {
  echo "FAIL: missing dx12-metal4-opt sources or payload dylib" >&2
  exit 1
}
if [ "$(uname -m)" != "arm64" ]; then
  echo "SKIP: dx12-metal4-opt-hooks requires Apple Silicon arm64"
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-dx12-m4opt-hooks.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

dylib="$tmp/libdx12-metal4-opt-arm64.dylib"

echo "==> 1. Build, codesign, static W^X, minos, linkage, and payload hygiene"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libdx12-metal4-opt-arm64.dylib" \
  -o "$dylib" "$src_c" "$src_s"
codesign -fs - "$dylib" >/dev/null 2>&1

if LC_ALL=C grep -q "$(printf '\xe2\x80\x94')" "$src_c" "$src_s"; then
  echo "FAIL: em dash found in dx12-metal4-opt sources" >&2
  exit 1
fi

for bin in "$dylib" "$payload_dylib"; do
  codesign --verify --strict "$bin"
  lipo -verify_arch arm64 "$bin"
  if nm -u "$bin" | grep -Eq ' (_mmap|_mprotect|_pthread_jit_write_protect_np)$'; then
    echo "FAIL: $bin must not import mmap/mprotect/pthread_jit_write_protect_np" >&2
    exit 1
  fi
  bad_minos=$(otool -l "$bin" | awk '
    $1 == "cmd" { cmd = $2 }
    cmd == "LC_BUILD_VERSION" && $1 == "minos" {
      split($2, v, /[.]/)
      if (v[1] > 15 || (v[1] == 15 && (v[2] > 0 || v[3] > 0))) print $2
    }')
  [ -z "$bad_minos" ] || { echo "FAIL: $bin minos too new ($bad_minos)" >&2; exit 1; }
  if LC_ALL=C grep -aFq "$HOME/" "$bin"; then
    echo "FAIL: HOME path leaked into $bin" >&2
    exit 1
  fi
  id_name=$(otool -D "$bin" | tail -n 1)
  [ "$id_name" = "@rpath/libdx12-metal4-opt-arm64.dylib" ] || {
    echo "FAIL: unexpected install_name in $bin: $id_name" >&2
    exit 1
  }
  non_sys=$(otool -L "$bin" | tail -n +3 | awk '{print $1}' | grep -Ev '^/usr/lib/libSystem\.B\.dylib$' || true)
  [ -z "$non_sys" ] || {
    echo "FAIL: unexpected eager framework/dylib dependency in $bin: $non_sys" >&2
    exit 1
  }
done
echo "PASS  fresh build and checked-in payload dylib pass hygiene checks (arm64, minos 15.0, @rpath, strict codesign, static W^X, libSystem-only, zero HOME leak, zero em dash)"

# Helper to rewrite LC_UUID of a thin arm64 Mach-O dylib before ad-hoc signing
patch_macho_uuid() {
  local bin="$1"
  local hex_uuid="$2"
  /usr/bin/perl -e '
    use strict; use warnings;
    my ($path, $hex) = @ARGV;
    open my $fh, "+<", $path or die "open $path: $!";
    binmode $fh;
    local $/;
    my $buf = <$fh>;
    my ($magic, $cpu, $sub, $ft, $ncmds, $szcmds) = unpack("VVVVVV", substr($buf, 0, 24));
    die "not thin arm64 mach-o" unless $magic == 0xFEEDFACF && $cpu == 0x0100000C;
    my $off = 32;
    my $found = 0;
    for (my $i = 0; $i < $ncmds; $i++) {
      my ($cmd, $cmdsize) = unpack("VV", substr($buf, $off, 8));
      if ($cmd == 0x1B && $cmdsize >= 24) {
        substr($buf, $off + 8, 16) = pack("H32", $hex);
        $found = 1;
        last;
      }
      $off += $cmdsize;
    }
    die "LC_UUID not found in $path" unless $found;
    seek $fh, 0, 0 or die $!;
    print $fh $buf;
    close $fh;
  ' "$bin" "$hex_uuid"
  codesign -fs - "$bin" >/dev/null 2>&1
}

echo "==> 2. Hook 6 (SIL_CAP_FIX) unit, fail-closed LC_UUID/opcode, and ARM64 trampoline checks"
mkdir -p "$tmp/cfs_bad_uuid/D3DMetal.framework" \
         "$tmp/cfs_good/D3DMetal.framework" \
         "$tmp/cfs_bad_pro/D3DMetal.framework" \
         "$tmp/cfs_bad_f18/D3DMetal.framework"

cat > "$tmp/mock_cfs_good.S" <<'EOF'
.text
.p2align 4
.globl __ZN11D3D12Device19CheckFeatureSupportE13D3D12_FEATUREPvj
__ZN11D3D12Device19CheckFeatureSupportE13D3D12_FEATUREPvj:
    .long 0xaa0003e8 // 0x000: mov  x8, x0
    .long 0x52800ae0 // 0x004: mov  w0, #0x57
    .long 0x72b000e0 // 0x008: movk w0, #0x8007, lsl #16 (E_INVALIDARG)
    .long 0xb4003402 // 0x00c: cbz  x2, +0x68c (Lcfs_null_ret)
    .long 0xd10183ff // 0x010: sub  sp, sp, #0x60
    .long 0xf9001bf2 // 0x014: str  x18, [sp, #0x30]
    stp  x20, x19, [sp, #0x40] // 0x018
    stp  x29, x30, [sp, #0x50] // 0x01c
    mov  x19, x2               // 0x020
    cmp  w1, #18               // 0x024
    b.eq Lcfs_feat18           // 0x028
    cmp  w1, #37               // 0x02c
    b.eq Lcfs_feat37           // 0x030
    cmp  w1, #99               // 0x034
    b.eq Lcfs_feat99           // 0x038
    b    Lcfs_epilogue         // 0x03c
Lcfs_feat37:
    cmp  w3, #0x18             // 0x040
    b.ne Lcfs_epilogue         // 0x044
    mov  w0, #0                // 0x048
    movi.4s v0, #1             // 0x04c
    str  q0, [x19]             // 0x050
    mov  w9, #0x5555           // 0x054
    str  w9, [x19, #0x10]      // 0x058
    mov  w9, #0x6666           // 0x05c
    str  w9, [x19, #0x14]      // 0x060
    b    Lcfs_epilogue         // 0x064
Lcfs_feat99:
    cmp  w3, #0x8              // 0x068
    b.ne Lcfs_epilogue         // 0x06c
    mov  w0, #0                // 0x070
    mov  w9, #0x1234           // 0x074
    str  w9, [x19]             // 0x078
    mov  w9, #0x5678           // 0x07c
    str  w9, [x19, #0x4]       // 0x080
    b    Lcfs_epilogue         // 0x084
    .rept 10                   // 0x088..0x0ac
        nop
    .endr
Lcfs_feat18:
    .long 0x7100207f // 0x0b0: cmp     w3, #0x8
    .long 0x54002e41 // 0x0b4: b.ne    +0x67c (Lcfs_epilogue)
    .long 0x52800000 // 0x0b8: mov     w0, #0x0
    .long 0x0f000420 // 0x0bc: movi.2s v0, #0x1
    str  d0, [x19]   // 0x0c0
    b    Lcfs_epilogue // 0x0c4
    .rept 365        // 0x0c8..0x678
        nop
    .endr
Lcfs_epilogue:
    ldp  x29, x30, [sp, #0x50] // 0x67c
    ldp  x20, x19, [sp, #0x40] // 0x680
    ldr  x18, [sp, #0x30]      // 0x684
    add  sp, sp, #0x60         // 0x688
Lcfs_null_ret:
    ret                        // 0x68c
EOF

clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework/D3DMetal" \
  -o "$tmp/cfs_bad_uuid/D3DMetal.framework/D3DMetal" "$tmp/mock_cfs_good.S"
codesign -fs - "$tmp/cfs_bad_uuid/D3DMetal.framework/D3DMetal" >/dev/null 2>&1

cp "$tmp/cfs_bad_uuid/D3DMetal.framework/D3DMetal" "$tmp/cfs_good/D3DMetal.framework/D3DMetal"
patch_macho_uuid "$tmp/cfs_good/D3DMetal.framework/D3DMetal" "126A1E4C1CD2317EBBCA1CF13D87587E"

sed 's/0xaa0003e8/0xaa0003e9/' "$tmp/mock_cfs_good.S" > "$tmp/mock_cfs_bad_pro.S"
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework/D3DMetal" \
  -o "$tmp/cfs_bad_pro/D3DMetal.framework/D3DMetal" "$tmp/mock_cfs_bad_pro.S"
patch_macho_uuid "$tmp/cfs_bad_pro/D3DMetal.framework/D3DMetal" "126A1E4C1CD2317EBBCA1CF13D87587E"

sed 's/0x0f000420/0x0f000440/' "$tmp/mock_cfs_good.S" > "$tmp/mock_cfs_bad_f18.S"
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/D3DMetal.framework/D3DMetal" \
  -o "$tmp/cfs_bad_f18/D3DMetal.framework/D3DMetal" "$tmp/mock_cfs_bad_f18.S"
patch_macho_uuid "$tmp/cfs_bad_f18/D3DMetal.framework/D3DMetal" "126A1E4C1CD2317EBBCA1CF13D87587E"

# Mock libmetalirconverter.dylib (wrong UUID, and matching UUID missing LLVM symbols)
mkdir -p "$tmp/ir_bad_uuid" "$tmp/ir_bad_api"
cat > "$tmp/mock_ir_dummy.c" <<'EOF'
int dummy_mock_ir(void) { return 0; }
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmetalirconverter.dylib" \
  -o "$tmp/ir_bad_uuid/libmetalirconverter.dylib" "$tmp/mock_ir_dummy.c"
codesign -fs - "$tmp/ir_bad_uuid/libmetalirconverter.dylib" >/dev/null 2>&1

cp "$tmp/ir_bad_uuid/libmetalirconverter.dylib" "$tmp/ir_bad_api/libmetalirconverter.dylib"
patch_macho_uuid "$tmp/ir_bad_api/libmetalirconverter.dylib" "2C8A7377716C33F79B43A553F437692A"

# Mock MW4 sentinel dylib (verifies yield if libmw4-runtime-arm64 already patched)
cat > "$tmp/mock_mw4_yield.c" <<'EOF'
#include <stdatomic.h>
__attribute__((visibility("default"))) atomic_int g_mw4_rt_cfs_patched     = 1;
__attribute__((visibility("default"))) atomic_int g_mw4_rt_eft_w3d_patched = 1;
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -o "$tmp/libmw4-yield.dylib" "$tmp/mock_mw4_yield.c"
codesign -fs - "$tmp/libmw4-yield.dylib" >/dev/null 2>&1

# Unified C probe for offline mock + live GPTK 4.0b4 verification
cat > "$tmp/hooks_probe.c" <<'EOF'
#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int      (*fn_ver4)(const uint32_t[4], const uint32_t[4]);
typedef int      (*fn_ver6)(const uint32_t[6], const uint32_t[6]);
typedef int32_t  (*fn_post_cfs)(void *, uint32_t, void *, uint32_t, int32_t);
typedef int32_t  (*fn_d3d_cfs)(void *, uint32_t, void *, uint32_t);
typedef uint64_t (*fn_d2a_enter)(void);
typedef void     (*fn_d2a_exit)(uint64_t);
typedef void     (*fn_mark_3d)(void);
typedef int      (*fn_should_strip)(uint32_t, int, int);
typedef void     (*fn_post_ab)(void *, uint32_t);

typedef struct {
    const char *data;
    size_t      len;
} test_strref_t;

typedef struct {
    uint64_t lhs[2];
    uint64_t rhs[2];
    uint8_t  lhs_kind;
    uint8_t  rhs_kind;
    uint8_t  pad[6];
} test_twine_t;

static test_twine_t make_twine(const char *s)
{
    test_twine_t t;
    memset(&t, 0, sizeof(t));
    t.lhs[0] = (uint64_t)(uintptr_t)s;
    t.lhs_kind = 3U;
    t.rhs_kind = 1U;
    return t;
}

static test_strref_t make_sr(const char *s)
{
    test_strref_t sr = { s, strlen(s) };
    return sr;
}

static int check_rx_prot(uint64_t addr)
{
    if (!addr) return 0;
    mach_vm_address_t raddr = (mach_vm_address_t)addr;
    mach_vm_size_t rsize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t obj = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &raddr, &rsize,
                                      VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&info, &cnt, &obj);
    if (obj != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), obj);
    if (kr != KERN_SUCCESS) return 0;
    return (info.protection == (VM_PROT_READ | VM_PROT_EXECUTE)) ? 1 : 0;
}

static uint64_t find_sym(const struct mach_header_64 *mh, intptr_t slide, const char *name)
{
    const uint8_t *p = (const uint8_t *)(mh + 1);
    const struct symtab_command *sc = NULL;
    const struct segment_command_64 *linkedit = NULL;
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)p;
        if (lc->cmd == LC_SYMTAB) sc = (const struct symtab_command *)lc;
        else if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
            if (strcmp(seg->segname, "__LINKEDIT") == 0) linkedit = seg;
        }
        p += lc->cmdsize;
    }
    if (!sc || !linkedit) return 0;
    uintptr_t le_base = (uintptr_t)((intptr_t)(linkedit->vmaddr - linkedit->fileoff) + slide);
    const struct nlist_64 *syms = (const struct nlist_64 *)(le_base + sc->symoff);
    const char *strs = (const char *)(le_base + sc->stroff);
    for (uint32_t i = 0; i < sc->nsyms; i++) {
        uint32_t off = syms[i].n_un.n_strx;
        if (off && strcmp(strs + off, name) == 0) {
            return (uint64_t)((intptr_t)syms[i].n_value + slide);
        }
    }
    return 0;
}

static void probe_hw_metal_caps(int *out_db, int *out_a64)
{
    *out_db = 1;
    *out_a64 = 1;
    typedef void *(*fn_create_t)(void);
    typedef void *(*fn_sel_t)(const char *);
    typedef uint8_t (*fn_resp_t)(void *, void *, void *);
    typedef uint8_t (*fn_bool_t)(void *, void *);
    typedef void (*fn_rel_t)(void *, void *);
    void *hm = dlopen("/System/Library/Frameworks/Metal.framework/Metal", RTLD_LAZY | RTLD_LOCAL);
    void *ho = dlopen("/usr/lib/libobjc.A.dylib", RTLD_LAZY | RTLD_LOCAL);
    if (!hm || !ho) return;
    fn_create_t fn_create = (fn_create_t)dlsym(hm, "MTLCreateSystemDefaultDevice");
    fn_sel_t fn_sel       = (fn_sel_t)dlsym(ho, "sel_registerName");
    void *fn_msg          = dlsym(ho, "objc_msgSend");
    if (!fn_create || !fn_sel || !fn_msg) return;
    void *dev = fn_create();
    if (!dev) return;
    fn_resp_t msg_resp = (fn_resp_t)fn_msg;
    fn_bool_t msg_bool = (fn_bool_t)fn_msg;
    fn_rel_t  msg_rel  = (fn_rel_t)fn_msg;
    void *s_resp = fn_sel("respondsToSelector:");
    void *s_db   = fn_sel("supportsDepthBoundsTesting");
    void *s_a64  = fn_sel("supportsAtomicUlongVoidMinMax");
    if (s_resp) {
        if (s_db && msg_resp(dev, s_resp, s_db))   *out_db  = msg_bool(dev, s_db)  ? 1 : 0;
        if (s_a64 && msg_resp(dev, s_resp, s_a64)) *out_a64 = msg_bool(dev, s_a64) ? 1 : 0;
    }
    void *s_rel = fn_sel("release");
    if (s_rel) msg_rel(dev, s_rel);
}

typedef struct {
    fn_d2a_enter enter;
    fn_d2a_exit  exit;
    fn_mark_3d   mark3d;
    atomic_int  *errs;
} tls_arg_t;

static void *tls_worker(void *p)
{
    tls_arg_t *a = (tls_arg_t *)p;
    for (int i = 0; i < 64; i++) {
        uint64_t outer = a->enter();
        if (outer != 0ULL) atomic_fetch_add(a->errs, 1);
        a->mark3d();
        uint64_t inner = a->enter();
        if (inner != 1ULL) atomic_fetch_add(a->errs, 1);
        a->exit(inner);
        /* Nested enter again must observe restored 1 */
        uint64_t check = a->enter();
        if (check != 1ULL) atomic_fetch_add(a->errs, 1);
        a->exit(check);
        a->exit(outer);
    }
    return NULL;
}

static int fail(const char *msg)
{
    fprintf(stderr, "FAIL: %s\n", msg);
    return 1;
}

int main(int argc, char **argv)
{
    (void)argc; (void)argv;
    const char *mode      = getenv("TEST_MODE");
    const char *d3dm_path = getenv("TEST_D3DM_PATH");
    const char *ir_path   = getenv("TEST_IR_PATH");
    if (!mode) mode = "stat";

    atomic_int *p_bc   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_stage_bc_patched");
    atomic_int *p_rmp  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_reactive_patched");
    atomic_int *p_vc   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_vram_cap_patched");
    atomic_int *p_cfs  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_cfs_patched");
    atomic_int *p_eft  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_eft_w3d_patched");
    atomic_int *p_dbov = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_cap_depth_bounds_override");
    atomic_int *p_a6ov = (atomic_int *)dlsym(RTLD_DEFAULT, "g_sil_m4_cap_atomic64_override");
    fn_ver4 ver4       = (fn_ver4)dlsym(RTLD_DEFAULT, "sil_m4_verify_words4");
    fn_ver6 ver6       = (fn_ver6)dlsym(RTLD_DEFAULT, "sil_m4_verify_words6");
    fn_post_cfs post_cfs = (fn_post_cfs)dlsym(RTLD_DEFAULT, "sil_m4_post_check_feature_support");
    fn_d2a_enter d2a_en  = (fn_d2a_enter)dlsym(RTLD_DEFAULT, "sil_m4_dxil2air_convert_enter");
    fn_d2a_exit  d2a_ex  = (fn_d2a_exit)dlsym(RTLD_DEFAULT, "sil_m4_dxil2air_convert_exit");
    fn_mark_3d   mark_3d = (fn_mark_3d)dlsym(RTLD_DEFAULT, "sil_m4_mark_wrote_tex3d_c");
    fn_should_strip should_strip = (fn_should_strip)dlsym(RTLD_DEFAULT, "sil_m4_should_strip_eft");
    fn_post_ab   post_ab = (fn_post_ab)dlsym(RTLD_DEFAULT, "sil_m4_post_airbuilder_convert_c");
    atomic_uint_least64_t *p_eft_cnt =
        (atomic_uint_least64_t *)dlsym(RTLD_DEFAULT, "g_sil_m4_eft_w3d_stripped_cnt");

    if (!p_bc || !p_rmp || !p_vc || !p_cfs || !p_eft || !p_dbov || !p_a6ov ||
        !ver4 || !ver6 || !post_cfs || !d2a_en || !d2a_ex || !mark_3d ||
        !should_strip || !post_ab || !p_eft_cnt) {
        return fail("missing exported Hook 6/7 symbols");
    }

    if (strcmp(mode, "unit") == 0) {
        const int32_t kEInvalidArg = (int32_t)0x80070057U;
        uint32_t f18[2];
        uint32_t f37[6];

        /* Feature 18 (D3D12_OPTIONS2) */
        atomic_store(p_dbov, 0);
        atomic_store(p_a6ov, 1);
        f18[0] = 1U; f18[1] = 2U;
        if (post_cfs((void *)0x1, 18U, f18, 8U, 0) != 0 || f18[0] != 0U || f18[1] != 2U)
            return fail("post_cfs F18 db=0");
        atomic_store(p_dbov, 1);
        f18[0] = 1U; f18[1] = 2U;
        if (post_cfs((void *)0x1, 18U, f18, 8U, 0) != 0 || f18[0] != 1U || f18[1] != 2U)
            return fail("post_cfs F18 db=1");
        atomic_store(p_dbov, 0);
        f18[0] = 1U; f18[1] = 2U;
        if (post_cfs((void *)0x1, 18U, f18, 4U, 0) != 0 || f18[0] != 1U || f18[1] != 2U)
            return fail("post_cfs F18 short-size");
        if (post_cfs((void *)0x1, 18U, f18, 8U, kEInvalidArg) != kEInvalidArg || f18[0] != 1U)
            return fail("post_cfs F18 hr!=0");
        if (post_cfs((void *)0x1, 18U, NULL, 8U, 0) != 0)
            return fail("post_cfs F18 NULL");

        /* Feature 37 (D3D12_OPTIONS9) */
        atomic_store(p_dbov, 1);
        atomic_store(p_a6ov, 0);
        f37[0] = 1U; f37[1] = 1U; f37[2] = 1U; f37[3] = 1U; f37[4] = 0xAAAAU; f37[5] = 0xBBBBU;
        if (post_cfs((void *)0x1, 37U, f37, 24U, 0) != 0 ||
            f37[0] != 1U || f37[1] != 1U || f37[2] != 0U || f37[3] != 0U ||
            f37[4] != 0xAAAAU || f37[5] != 0xBBBBU)
            return fail("post_cfs F37 a64=0");
        f37[0] = 7U; f37[1] = 8U; f37[2] = 1U; f37[3] = 1U; f37[4] = 0xCCCCU; f37[5] = 0xDDDDU;
        if (post_cfs((void *)0x1, 37U, f37, 16U, 0) != 0 ||
            f37[0] != 7U || f37[1] != 8U || f37[2] != 0U || f37[3] != 0U ||
            f37[4] != 0xCCCCU || f37[5] != 0xDDDDU)
            return fail("post_cfs F37 sz=16 boundary");
        atomic_store(p_a6ov, 1);
        f37[2] = 1U; f37[3] = 1U;
        if (post_cfs((void *)0x1, 37U, f37, 24U, 0) != 0 || f37[2] != 1U || f37[3] != 1U)
            return fail("post_cfs F37 a64=1");
        atomic_store(p_a6ov, 0);
        if (post_cfs((void *)0x1, 37U, f37, 12U, 0) != 0 || f37[2] != 1U || f37[3] != 1U)
            return fail("post_cfs F37 short-size");
        if (post_cfs((void *)0x1, 37U, f37, 24U, kEInvalidArg) != kEInvalidArg || f37[2] != 1U)
            return fail("post_cfs F37 hr!=0");
        f37[0] = 9U; f37[1] = 9U; f37[2] = 9U; f37[3] = 9U;
        if (post_cfs((void *)0x1, 40U, f37, 24U, 0) != 0 || f37[0] != 9U || f37[2] != 9U)
            return fail("post_cfs unrelated feature");

        /* 1-bit flip verifier checks */
        const uint32_t exp6[6] = {
            0xaa0003e8U, 0x52800ae0U, 0x72b000e0U, 0xb4003402U, 0xd10183ffU, 0xf9001bf2U
        };
        if (ver6(exp6, exp6) != 1) return fail("ver6 rejected identical");
        for (int i = 0; i < 6; i++) {
            uint32_t bad[6]; memcpy(bad, exp6, sizeof(bad)); bad[i] ^= 1U;
            if (ver6(bad, exp6) != 0) return fail("ver6 accepted 1-bit flip");
        }
        const uint32_t exp4[4] = { 0x7100207fU, 0x54002e41U, 0x52800000U, 0x0f000420U };
        if (ver4(exp4, exp4) != 1) return fail("ver4 rejected identical");
        for (int i = 0; i < 4; i++) {
            uint32_t bad[4]; memcpy(bad, exp4, sizeof(bad)); bad[i] ^= 1U;
            if (ver4(bad, exp4) != 0) return fail("ver4 accepted 1-bit flip");
        }

        /* Hook 7 surgical 5-case predicate unit checks:
         * (a) write_texture_3d -> strip
         * (b) 0RT + air.atomic.global.* -> strip
         * (c) 0RT depth-only (0 UAVs) -> untouched
         * (d) 0RT + OIT texture atomic (no air.atomic.global.) -> untouched
         * (e) color-RT + air.atomic.global.* -> untouched */
        if (should_strip(1U, 1, 0) != 1 || should_strip(1U, 0, 0) != 1 || should_strip(1U, 1, 1) != 1)
            return fail("should_strip case (a) write_texture_3d");
        if (should_strip(0U, 1, 1) != 1)
            return fail("should_strip case (b) 0RT + atomic.global");
        if (should_strip(0U, 1, 0) != 0)
            return fail("should_strip case (c/d) 0RT depth-only or OIT");
        if (should_strip(0U, 0, 1) != 0)
            return fail("should_strip case (e) color-RT + atomic.global");
        if (should_strip(0U, 0, 0) != 0)
            return fail("should_strip color-RT plain");

        /* Multi-thread TLS nesting check for Hook 7 */
        pthread_t tids[4];
        atomic_int errs = 0;
        tls_arg_t ta = { d2a_en, d2a_ex, mark_3d, &errs };
        for (int t = 0; t < 4; t++) pthread_create(&tids[t], NULL, tls_worker, &ta);
        for (int t = 0; t < 4; t++) pthread_join(tids[t], NULL);
        if (atomic_load(&errs) != 0) return fail("Hook 7 TLS nesting check failed");

        printf("PASS_UNIT\n");
        return 0;
    }

    void *h_ir = NULL, *h_dm = NULL;
    if (ir_path && ir_path[0]) {
        h_ir = dlopen(ir_path, RTLD_NOW | RTLD_LOCAL);
        if (!h_ir) { fprintf(stderr, "dlopen ir failed: %s\n", dlerror()); return 2; }
    }
    if (d3dm_path && d3dm_path[0]) {
        h_dm = dlopen(d3dm_path, RTLD_NOW | RTLD_LOCAL);
        if (!h_dm) { fprintf(stderr, "dlopen d3dm failed: %s\n", dlerror()); return 3; }
    }

    /* Check RX protections on patched pages */
    int rx_ok = 1;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (!nm) continue;
        const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
        intptr_t sl = _dyld_get_image_vmaddr_slide(i);
        if (strstr(nm, "D3DMetal.framework") && !strstr(nm, "libmetalirconverter") &&
            !strstr(nm, "libdxcompiler") && !strstr(nm, "libdxilconv") && !strstr(nm, "libdxccontainer")) {
            if (atomic_load(p_cfs)) {
                uint64_t a = find_sym(mh, sl, "__ZN11D3D12Device19CheckFeatureSupportE13D3D12_FEATUREPvj");
                if (!check_rx_prot(a)) rx_ok = 0;
            }
        } else if (strstr(nm, "libmetalirconverter.dylib")) {
            if (atomic_load(p_eft)) {
                uint64_t a1 = find_sym(mh, sl, "__ZN8DXIL2AIR7convertERK24DXIL2AIRCompilerSettingsR18IRShaderReflectionP8ABLayoutS6_RKNSt3__16vectorINS7_12basic_stringIcNS7_11char_traitsIcEENS7_9allocatorIcEEEENSC_ISE_EEEEPNS7_10unique_ptrI7IRErrorNS7_14default_deleteISK_EEEE");
                uint64_t a2 = find_sym(mh, sl, "__ZN10AIRBuilder7convertEP8ABLayoutS1_RKNSt3__16vectorINS2_12basic_stringIcNS2_11char_traitsIcEENS2_9allocatorIcEEEENS7_IS9_EEEEPNS2_10unique_ptrI7IRErrorNS2_14default_deleteISF_EEEE");
                uint64_t a3 = find_sym(mh, sl, "__ZN10AIRBuilder21patchTextureWriteCoreEPN4llvm6MDNodeERNS0_11InstructionERNSt3__112basic_stringIcNS5_11char_traitsIcEENS5_9allocatorIcEEEER12TexWriteInfo");
                if (!check_rx_prot(a1) || !check_rx_prot(a2) || !check_rx_prot(a3)) rx_ok = 0;
            }
        }
    }

    if (strcmp(mode, "cfs_mock_tramp") == 0) {
        if (atomic_load(p_cfs) != 1 || !rx_ok) return fail("cfs_mock_tramp not patched or non-RX");
        fn_d3d_cfs fn_cfs = (fn_d3d_cfs)dlsym(h_dm, "_ZN11D3D12Device19CheckFeatureSupportE13D3D12_FEATUREPvj");
        if (!fn_cfs) return fail("missing mock CheckFeatureSupport");
        const int32_t kEInvalidArg = (int32_t)0x80070057U;
        uint64_t x18_b = 0, x18_a = 0;
        __asm__ volatile("mov %0, x18" : "=r"(x18_b));
        if (fn_cfs((void *)0x1, 18U, NULL, 8U) != kEInvalidArg) return fail("tramp NULL relay");
        uint32_t f18[2] = { 0xdeadU, 0xbeefU };
        atomic_store(p_dbov, 0); atomic_store(p_a6ov, 0);
        if (fn_cfs((void *)0x1, 18U, f18, 8U) != 0 || f18[0] != 0U || f18[1] != 1U)
            return fail("tramp F18 db=0");
        atomic_store(p_dbov, 1);
        if (fn_cfs((void *)0x1, 18U, f18, 8U) != 0 || f18[0] != 1U || f18[1] != 1U)
            return fail("tramp F18 db=1");
        atomic_store(p_dbov, 0);
        f18[0] = 0x1111U; f18[1] = 0x2222U;
        if (fn_cfs((void *)0x1, 18U, f18, 4U) != kEInvalidArg || f18[0] != 0x1111U)
            return fail("tramp F18 bad size");
        uint32_t f37[6] = {0};
        if (fn_cfs((void *)0x1, 37U, f37, 24U) != 0 ||
            f37[0] != 1U || f37[1] != 1U || f37[2] != 0U || f37[3] != 0U ||
            f37[4] != 0x5555U || f37[5] != 0x6666U)
            return fail("tramp F37 a64=0");
        atomic_store(p_a6ov, 1);
        memset(f37, 0, sizeof(f37));
        if (fn_cfs((void *)0x1, 37U, f37, 24U) != 0 ||
            f37[0] != 1U || f37[1] != 1U || f37[2] != 1U || f37[3] != 1U ||
            f37[4] != 0x5555U || f37[5] != 0x6666U)
            return fail("tramp F37 a64=1");
        atomic_store(p_a6ov, 0);
        f18[0] = 0U; f18[1] = 0U;
        if (fn_cfs((void *)0x1, 99U, f18, 8U) != 0 || f18[0] != 0x1234U || f18[1] != 0x5678U)
            return fail("tramp F99 passthrough");
        __asm__ volatile("mov %0, x18" : "=r"(x18_a));
        if (x18_a != x18_b) return fail("tramp clobbered x18");
        printf("PASS_CFS_MOCK_TRAMP rx=%d\n", rx_ok);
        return 0;
    }

    if (strcmp(mode, "cfs_live") == 0) {
        fn_d3d_cfs fn_cfs = (fn_d3d_cfs)dlsym(h_dm, "_ZN11D3D12Device19CheckFeatureSupportE13D3D12_FEATUREPvj");
        if (!fn_cfs) return fail("missing live D3DMetal CheckFeatureSupport");
        int hw_db = 1, hw_a64 = 1;
        probe_hw_metal_caps(&hw_db, &hw_a64);
        const int32_t kEInvalidArg = (int32_t)0x80070057U;
        int patched = atomic_load(p_cfs);

        uint64_t x18_b = 0, x18_a = 0;
        __asm__ volatile("mov %0, x18" : "=r"(x18_b));
        if (fn_cfs((void *)0x1, 18U, NULL, 8U) != kEInvalidArg) return fail("live NULL relay");

        uint32_t f18[2] = { 0xdeadU, 0xbeefU };
        uint32_t f37[6] = { 0xdeadU, 0xdeadU, 0xdeadU, 0xdeadU, 0xdeadU, 0xdeadU };
        if (fn_cfs((void *)0x1, 18U, f18, 8U) != 0) return fail("live F18 call failed");
        if (fn_cfs((void *)0x1, 37U, f37, 24U) != 0) return fail("live F37 call failed");
        if (fn_cfs((void *)0x1, 18U, f18, 4U) != kEInvalidArg) return fail("live F18 bad size");
        __asm__ volatile("mov %0, x18" : "=r"(x18_a));
        if (x18_a != x18_b) return fail("live CheckFeatureSupport clobbered x18");

        uint32_t exp_db  = patched ? (uint32_t)hw_db  : 1U;
        uint32_t exp_a64 = patched ? (uint32_t)hw_a64 : 1U;
        if (f18[0] != exp_db || f18[1] != 1U) {
            fprintf(stderr, "FAIL: live F18 got=(%u,%u) want=(%u,1) patched=%d\n",
                    f18[0], f18[1], exp_db, patched);
            return 1;
        }
        if (f37[0] != 1U || f37[1] != 1U || f37[2] != exp_a64 || f37[3] != exp_a64) {
            fprintf(stderr, "FAIL: live F37 got=(%u,%u,%u,%u) want=(1,1,%u,%u) patched=%d\n",
                    f37[0], f37[1], f37[2], f37[3], exp_a64, exp_a64, patched);
            return 1;
        }

        /* When patched, also confirm simulated M5+ (ov=1,1) leaves native values untouched */
        int m5_ok = 1;
        if (patched) {
            atomic_store(p_dbov, 1);
            atomic_store(p_a6ov, 1);
            uint32_t m5_18[2] = {0}, m5_37[6] = {0};
            if (fn_cfs((void *)0x1, 18U, m5_18, 8U) != 0 || m5_18[0] != 1U || m5_18[1] != 1U ||
                fn_cfs((void *)0x1, 37U, m5_37, 24U) != 0 || m5_37[2] != 1U || m5_37[3] != 1U) {
                m5_ok = 0;
            }
            atomic_store(p_dbov, -1);
            atomic_store(p_a6ov, -1);
        }

        printf("LIVE_CFS bc=%d rmp=%d vc=%d cfs=%d eft=%d rx=%d hw_db=%d hw_a64=%d f18=%u,%u f37=%u,%u,%u,%u m5_ok=%d\n",
               atomic_load(p_bc), atomic_load(p_rmp), atomic_load(p_vc),
               patched, atomic_load(p_eft), rx_ok, hw_db, hw_a64,
               f18[0], f18[1], f37[0], f37[1], f37[2], f37[3], m5_ok);
        return m5_ok ? 0 : 1;
    }

    if (strcmp(mode, "eft_matrix_live") == 0) {
        /* Live 5-case LLVM IR Module test against REAL GPTK 4.0b4 libmetalirconverter.dylib:
         * (a) write_texture_3d -> stripped
         * (b) 0RT + air.atomic.global.or.s.i32 -> stripped
         * (c) 0RT depth-only (0 UAVs) -> untouched
         * (d) 0RT + air.atomic_fetch_add_explicit_texture_2d_array (OIT) -> untouched
         * (e) color-RT + air.atomic.global.or.s.i32 -> untouched */
        if (atomic_load(p_eft) != 1 || !rx_ok) return fail("eft_matrix_live not patched or non-RX");
        const struct mach_header_64 *ir_mh = NULL;
        intptr_t ir_sl = 0;
        for (uint32_t i = 0; i < n; i++) {
            const char *nm = _dyld_get_image_name(i);
            if (nm && strstr(nm, "libmetalirconverter.dylib")) {
                ir_mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
                ir_sl = _dyld_get_image_vmaddr_slide(i);
                break;
            }
        }
        if (!ir_mh) return fail("eft_matrix_live missing libmetalirconverter image");

        typedef void  (*fn_ctx_ctor)(void *);
        typedef void  (*fn_mod_ctor)(void *, test_strref_t, void *);
        typedef void *(*fn_void_ty)(void *);
        typedef void *(*fn_fnty_get)(void *, bool);
        typedef void *(*fn_fn_create)(void *, uint32_t, const test_twine_t *, void *);
        typedef void *(*fn_vam_get)(void *);
        typedef void *(*fn_mdstr_get)(void *, test_strref_t);
        typedef void *(*fn_mdtup_get)(void *, void *const *, size_t, uint32_t, bool);
        typedef void *(*fn_mod_nmd)(void *, test_strref_t);
        typedef void  (*fn_nmd_add)(void *, void *);
        typedef void *(*fn_nmd_get)(const void *, uint32_t);
        typedef test_strref_t (*fn_mdstr_str)(const void *);

        fn_ctx_ctor  ctx_ctor  = (fn_ctx_ctor)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm11LLVMContextC1Ev");
        fn_mod_ctor  mod_ctor  = (fn_mod_ctor)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm6ModuleC1ENS_9StringRefERNS_11LLVMContextE");
        fn_void_ty   void_ty   = (fn_void_ty)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm4Type9getVoidTyERNS_11LLVMContextE");
        fn_fnty_get  fnty_get  = (fn_fnty_get)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm12FunctionType3getEPNS_4TypeEb");
        fn_fn_create fn_create = (fn_fn_create)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm8Function6CreateEPNS_12FunctionTypeENS_11GlobalValue12LinkageTypesERKNS_5TwineERNS_6ModuleE");
        fn_vam_get   vam_get   = (fn_vam_get)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm15ValueAsMetadata3getEPNS_5ValueE");
        fn_mdstr_get mdstr_get = (fn_mdstr_get)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm8MDString3getERNS_11LLVMContextENS_9StringRefE");
        fn_mdtup_get mdtup_get = (fn_mdtup_get)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm7MDTuple7getImplERNS_11LLVMContextENS_8ArrayRefIPNS_8MetadataEEENS4_11StorageTypeEb");
        fn_mod_nmd   mod_nmd   = (fn_mod_nmd)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm6Module24getOrInsertNamedMetadataENS_9StringRefE");
        fn_nmd_add   nmd_add   = (fn_nmd_add)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZN4llvm11NamedMDNode10addOperandEPNS_6MDNodeE");
        fn_nmd_get   nmd_get   = (fn_nmd_get)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZNK4llvm11NamedMDNode10getOperandEj");
        fn_mdstr_str mdstr_str = (fn_mdstr_str)(uintptr_t)find_sym(ir_mh, ir_sl, "__ZNK4llvm8MDString9getStringEv");
        if (!ctx_ctor || !mod_ctor || !void_ty || !fnty_get || !fn_create ||
            !vam_get || !mdstr_get || !mdtup_get || !mod_nmd || !nmd_add ||
            !nmd_get || !mdstr_str) {
            return fail("eft_matrix_live missing LLVM builder symbols");
        }

        const struct {
            const char *label;
            int         wrote3d;
            int         has_color_rt;
            const char *extra_decl;
            int         want_stripped;
        } cases[5] = {
            { "a_write_tex3d",   1, 0, NULL,                                            1 },
            { "b_0rt_atomic_gl", 0, 0, "air.atomic.global.or.s.i32",                    1 },
            { "c_0rt_depthonly", 0, 0, NULL,                                            0 },
            { "d_0rt_oit_tex",   0, 0, "air.atomic_fetch_add_explicit_texture_2d_array", 0 },
            { "e_rt_atomic_gl",  0, 1, "air.atomic.global.or.s.i32",                    0 },
        };

        void *ctx = calloc(1, 4096);
        ctx_ctor(ctx);
        void *vty = void_ty(ctx);
        void *fty = fnty_get(vty, false);

        for (int ci = 0; ci < 5; ci++) {
            void *mod = calloc(1, 4096);
            mod_ctor(mod, make_sr(cases[ci].label), ctx);

            test_twine_t ps_nm = make_twine("ps_main");
            void *ps_fn = fn_create(fty, 0U, &ps_nm, mod);
            if (cases[ci].extra_decl) {
                test_twine_t ex_nm = make_twine(cases[ci].extra_decl);
                (void)fn_create(fty, 0U, &ex_nm, mod);
            }

            void *ps_md   = vam_get(ps_fn);
            void *empty_t = mdtup_get(ctx, NULL, 0, 0U, true);
            void *out_t   = empty_t;
            if (cases[ci].has_color_rt) {
                void *rt_s = mdstr_get(ctx, make_sr("air.render_target"));
                void *rt_elems[1] = { rt_s };
                void *rt_desc = mdtup_get(ctx, rt_elems, 1, 0U, true);
                void *out_elems[1] = { rt_desc };
                out_t = mdtup_get(ctx, out_elems, 1, 0U, true);
            }
            void *eft_s = mdstr_get(ctx, make_sr("early_fragment_tests"));
            void *frag_elems[4] = { ps_md, out_t, empty_t, eft_s };
            void *frag_t = mdtup_get(ctx, frag_elems, 4, 0U, true);
            void *nmd = mod_nmd(mod, make_sr("air.fragment"));
            nmd_add(nmd, frag_t);

            uint8_t fake_ab[0x100];
            memset(fake_ab, 0, sizeof(fake_ab));
            *(void **)(fake_ab + 0xa8) = mod;
            *(void **)(fake_ab + 0xb0) = ctx;

            uint64_t cnt_before = atomic_load(p_eft_cnt);
            uint64_t prev_tls = d2a_en();
            if (cases[ci].wrote3d) mark_3d();
            post_ab(fake_ab, 1U);
            d2a_ex(prev_tls);
            uint64_t cnt_after = atomic_load(p_eft_cnt);

            void *res_t = nmd_get(nmd, 0U);
            uint32_t res_nops = *(const uint32_t *)((const uint8_t *)res_t + 0x08);
            void *const *res_ops = (void *const *)((const uint8_t *)res_t - (size_t)res_nops * 8ULL);
            int still_has_eft = 0;
            for (uint32_t j = 0; j < res_nops; j++) {
                if (res_ops[j] && *(const uint8_t *)res_ops[j] == 0U) {
                    test_strref_t sr = mdstr_str(res_ops[j]);
                    if (sr.data && sr.len == 20 && memcmp(sr.data, "early_fragment_tests", 20) == 0) {
                        still_has_eft = 1;
                    }
                }
            }
            int got_stripped = !still_has_eft;
            uint64_t delta = cnt_after - cnt_before;
            if (got_stripped != cases[ci].want_stripped || delta != (uint64_t)cases[ci].want_stripped) {
                fprintf(stderr, "FAIL [%s]: stripped=%d want=%d delta=%llu nops=%u\n",
                        cases[ci].label, got_stripped, cases[ci].want_stripped,
                        (unsigned long long)delta, res_nops);
                return 1;
            }
        }
        printf("PASS_EFT_5CASE_LIVE a=strip b=strip c=keep d=keep e=keep rx=%d\n", rx_ok);
        return 0;
    }

    printf("STAT bc=%d rmp=%d vc=%d cfs=%d eft=%d rx=%d sfx=%s\n",
           atomic_load(p_bc), atomic_load(p_rmp), atomic_load(p_vc),
           atomic_load(p_cfs), atomic_load(p_eft), rx_ok,
           getenv("DIRHELPER_USER_DIR_SUFFIX") ? getenv("DIRHELPER_USER_DIR_SUFFIX") : "");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/hooks_probe" "$tmp/hooks_probe.c"
codesign -fs - "$tmp/hooks_probe" >/dev/null 2>&1

# 2a. Pure C unit tests + TLS nesting
out_u=$(DYLD_INSERT_LIBRARIES="$dylib" TEST_MODE=unit "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
test "$out_u" = "PASS_UNIT"

# 2b. Mock D3DMetal wrong LC_UUID -> fail closed
out_bu=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 TEST_D3DM_PATH="$tmp/cfs_bad_uuid/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/bu.err")
echo "$out_bu" | grep -Fq "cfs=0" || { echo "FAIL: bad UUID D3DMetal patched: $out_bu" >&2; exit 1; }
grep -Fq "D3DMetal LC_UUID mismatch" "$tmp/bu.err" || { echo "FAIL: missing D3DMetal LC_UUID mismatch log" >&2; exit 1; }

# 2c. Mock D3DMetal matching LC_UUID + drifted prologue / drifted Feature 18 -> fail closed
out_bp=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 TEST_D3DM_PATH="$tmp/cfs_bad_pro/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/bp.err")
echo "$out_bp" | grep -Fq "cfs=0" || { echo "FAIL: bad prologue patched: $out_bp" >&2; exit 1; }
grep -Fq "CheckFeatureSupport prologue mismatch" "$tmp/bp.err"

out_bf=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 TEST_D3DM_PATH="$tmp/cfs_bad_f18/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/bf.err")
echo "$out_bf" | grep -Fq "cfs=0" || { echo "FAIL: bad Feature 18 patched: $out_bf" >&2; exit 1; }
grep -Fq "CheckFeatureSupport Feature 18 mismatch" "$tmp/bf.err"

# 2d. Mock D3DMetal matching LC_UUID + exact CheckFeatureSupport -> trampoline + static relay + x18 + RX
out_ok=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 TEST_MODE=cfs_mock_tramp \
  TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/ok.err")
test "$out_ok" = "PASS_CFS_MOCK_TRAMP rx=1"
echo "PASS  Hook 6 (SIL_CAP_FIX) unit tests, 1-bit-flip verifiers, LC_UUID/prologue/Feature18 fail-closed, and ARM64 static relay trampoline"

echo "==> 3. Hook 7 (SIL_EFT_W3D_FIX) fail-closed LC_UUID & LLVM API checks"
out_iru=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_EFT_W3D_FIX=1 TEST_IR_PATH="$tmp/ir_bad_uuid/libmetalirconverter.dylib" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/iru.err")
echo "$out_iru" | grep -Fq "eft=0" || { echo "FAIL: bad UUID IR patched: $out_iru" >&2; exit 1; }
grep -Fq "libmetalirconverter LC_UUID mismatch" "$tmp/iru.err"

out_ira=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_EFT_W3D_FIX=1 TEST_IR_PATH="$tmp/ir_bad_api/libmetalirconverter.dylib" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/ira.err")
echo "$out_ira" | grep -Fq "eft=0" || { echo "FAIL: bad LLVM API IR patched: $out_ira" >&2; exit 1; }
grep -Fq "LLVM metadata API/layout mismatch" "$tmp/ira.err"

# Runtime fail-closed .eft1 -> .eft0fb suffix isolation (normal + >=233-byte truncation boundary)
out_sfx=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_EFT_W3D_FIX=1 \
  DIRHELPER_USER_DIR_SUFFIX="io.siliconium.bo7.crossarch.mtl1.eft1.os26C62" \
  TEST_IR_PATH="$tmp/ir_bad_uuid/libmetalirconverter.dylib" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
echo "$out_sfx" | grep -Fq "sfx=io.siliconium.bo7.crossarch.mtl1.eft1.os26C62.eft0fb" || {
  echo "FAIL: Hook 7 fail-closed did not append .eft0fb: $out_sfx" >&2; exit 1
}
long_sfx="io.siliconium.bo7.eft1.$(printf 'a%.0s' {1..213})"
out_lsfx=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_EFT_W3D_FIX=1 \
  DIRHELPER_USER_DIR_SUFFIX="$long_sfx" \
  TEST_IR_PATH="$tmp/ir_bad_uuid/libmetalirconverter.dylib" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
got_lsfx="${out_lsfx##*sfx=}"
test "${#got_lsfx}" -eq 239 && case "$got_lsfx" in *.eft0fb) true ;; *) false ;; esac
echo "PASS  Hook 7 (SIL_EFT_W3D_FIX) fail-closed LC_UUID, LLVM metadata API, and .eft0fb cache-suffix isolation checks"

echo "==> 4. Fleet target scoping, MW4 sp26-cod.exe denial, and #272 env contract"
# Deny-first: sp26-cod.exe, start.exe wrapper, wineserver -> 0-byte stderr & cfs=0 eft=0 even with SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=1
for denied in 'C:\mw4\sp26-cod.exe' 'C:\windows\system32\wineserver' 'C:\bo7\KronosLauncher.exe' 'C:\T9\T9ModManager.exe'; do
  out_d=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=1 \
    TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
    TEST_IR_PATH="$tmp/ir_bad_uuid/libmetalirconverter.dylib" \
    "$tmp/hooks_probe" "$denied" 2>"$tmp/den.err")
  test ! -s "$tmp/den.err" || { echo "FAIL: non-empty stderr on denied $denied: $(cat "$tmp/den.err")" >&2; exit 1; }
  echo "$out_d" | grep -Fq "STAT bc=0 rmp=0 vc=0 cfs=0 eft=0" || { echo "FAIL: denied $denied activated: $out_d" >&2; exit 1; }
done
out_wrap=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=1 \
  TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\windows\system32\start.exe' 'C:\bo7\cod25-cod.exe' 2>"$tmp/wrap.err")
test ! -s "$tmp/wrap.err"
echo "$out_wrap" | grep -Fq "STAT bc=0 rmp=0 vc=0 cfs=0 eft=0"

# Default unset env -> cfs=0 eft=0
out_def=$(DYLD_INSERT_LIBRARIES="$dylib" TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
echo "$out_def" | grep -Fq "cfs=0 eft=0"

# SIL_METAL4_OPT=0 with unset CAP/EFT -> 0-byte stderr, all hooks 0
out_m0=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_METAL4_OPT=0 TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>"$tmp/m0.err")
test ! -s "$tmp/m0.err"
echo "$out_m0" | grep -Fq "STAT bc=0 rmp=0 vc=0 cfs=0 eft=0"

# SIL_METAL4_OPT=0 WITH explicit SIL_CAP_FIX=1 -> Hooks 1-5 OFF, Hook 6 ON
out_m0c1=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_METAL4_OPT=0 SIL_CAP_FIX=1 \
  TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
echo "$out_m0c1" | grep -Fq "STAT bc=0 rmp=0 vc=0 cfs=1 eft=0 rx=1"

# Every fleet target (BO7, BO6, Cold War, MWII, MWIII, Vanguard, MW19, IW8-Mod) activates Hook 6 with SIL_CAP_FIX=1
# and honors per-title *_CAP_FIX=0 opt-outs (and <TITLE>_METAL4_OPT=0 keeps SIL_CAP_FIX=1 active).
for spec in \
  'C:\bo7\cod25-cod.exe|BO7|' \
  'C:\bo6\sp24-cod.exe|BO6|' \
  'C:\cw\BlackOpsColdWar.exe|COLDWAR|' \
  'C:\mwii\sp22-cod.exe|MWII|' \
  'C:\mwiii\sp23-cod.exe|MWIII|' \
  'C:\vg\Vanguard.exe|VANGUARD|' \
  'C:\mw19\ModernWarfare.exe|MW19|mw19' \
  'C:\iw8\ModernWarfare.exe|IW8MOD|iw8mod' \
  'C:\iw8\iw8-mod.exe|IW8MOD|iw8mod'; do
  IFS='|' read -r exe pfx app <<< "$spec"
  out_on=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 SIL_REFLEX_APP="$app" \
    TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
    "$tmp/hooks_probe" "$exe" 2>/dev/null)
  echo "$out_on" | grep -Fq "cfs=1" || { echo "FAIL: $exe did not activate SIL_CAP_FIX=1: $out_on" >&2; exit 1; }
  out_off=$(env DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 "${pfx}_CAP_FIX=0" SIL_REFLEX_APP="$app" \
    TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
    "$tmp/hooks_probe" "$exe" 2>/dev/null)
  echo "$out_off" | grep -Fq "cfs=0" || { echo "FAIL: $exe ${pfx}_CAP_FIX=0 failed: $out_off" >&2; exit 1; }
  out_mo=$(env DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 "${pfx}_METAL4_OPT=0" SIL_REFLEX_APP="$app" \
    TEST_D3DM_PATH="$tmp/cfs_good/D3DMetal.framework/D3DMetal" \
    "$tmp/hooks_probe" "$exe" 2>/dev/null)
  echo "$out_mo" | grep -Fq "STAT bc=0 rmp=0 vc=0 cfs=1 eft=0 rx=1" || {
    echo "FAIL: $exe ${pfx}_METAL4_OPT=0 + SIL_CAP_FIX=1 mismatch: $out_mo" >&2; exit 1
  }
done
echo "PASS  fleet scoping (BO7/BO6/Cold War/MWII/MWIII/Vanguard/MW19/IW8-Mod), sp26-cod.exe denial, and #272 env contract"

echo "==> 5. Live GPTK 4.0b4 real D3DMetal & libmetalirconverter.dylib verification"
gptk_d3dm="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/Versions/A/D3DMetal"
gptk_ir="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib"

if [ ! -f "$gptk_d3dm" ] || [ ! -f "$gptk_ir" ]; then
  echo "SKIP  GPTK 4.0b4 cache not installed at $gptk_d3dm"
  echo "ALL DX12 METAL 4 OPT HOOKS CHECKS PASSED"
  exit 0
fi

# 5a. Live D3DMetal Hook 6: SIL_CAP_FIX=1 (real CheckFeatureSupport call + M5+ override check + RX)
out_lc1=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=1 TEST_MODE=cfs_live \
  TEST_D3DM_PATH="$gptk_d3dm" TEST_IR_PATH="$gptk_ir" \
  "$tmp/hooks_probe" 'C:\vg\Vanguard.exe' 2>"$tmp/lc1.err")
echo "  live enabled: $out_lc1"
echo "$out_lc1" | grep -Fq "cfs=1 eft=1 rx=1" || { echo "FAIL: live Hook 6+7 did not patch: $out_lc1 ($(cat "$tmp/lc1.err"))" >&2; exit 1; }
echo "$out_lc1" | grep -Fq "m5_ok=1" || { echo "FAIL: live M5+ passthrough failed: $out_lc1" >&2; exit 1; }
grep -Fq "[dx12-m4opt] guarded D3D12Device::CheckFeatureSupport" "$tmp/lc1.err"
grep -Fq "[dx12-m4opt] guarded early_fragment_tests+write_texture_3d (libmetalirconverter)" "$tmp/lc1.err"

# 5b. Live D3DMetal Hook 6 opt-out (SIL_CAP_FIX=0 + SIL_EFT_W3D_FIX=0 -> native untouched {1,1} & {1,1,1,1})
out_lc0=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CAP_FIX=0 SIL_EFT_W3D_FIX=0 TEST_MODE=cfs_live \
  TEST_D3DM_PATH="$gptk_d3dm" TEST_IR_PATH="$gptk_ir" \
  "$tmp/hooks_probe" 'C:\vg\Vanguard.exe' 2>/dev/null)
echo "  live opt-out: $out_lc0"
echo "$out_lc0" | grep -Fq "cfs=0 eft=0 rx=1"
echo "$out_lc0" | grep -Fq "f18=1,1 f37=1,1,1,1"

# 5c. Live SIL_METAL4_OPT=0 + SIL_CAP_FIX=1 + SIL_EFT_W3D_FIX=1 -> Hooks 1-5 OFF, Hooks 6+7 ON
out_lm0=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_METAL4_OPT=0 SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=1 TEST_MODE=cfs_live \
  TEST_D3DM_PATH="$gptk_d3dm" TEST_IR_PATH="$gptk_ir" \
  "$tmp/hooks_probe" 'C:\mwii\sp22-cod.exe' 2>/dev/null)
echo "  live m4opt=0: $out_lm0"
echo "$out_lm0" | grep -Fq "bc=0 rmp=0 vc=0 cfs=1 eft=1 rx=1"

# 5d. Live 5-case Hook 7 LLVM IR Module matrix against real GPTK 4.0b4 libmetalirconverter.dylib:
#     (a) write_texture_3d stripped, (b) 0RT+air.atomic.global.* stripped,
#     (c) 0RT depth-only kept, (d) 0RT+OIT texture atomic kept, (e) color-RT+atomic.global kept
out_eft5=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_EFT_W3D_FIX=1 TEST_MODE=eft_matrix_live \
  TEST_IR_PATH="$gptk_ir" "$tmp/hooks_probe" 'C:\mwii\sp22-cod.exe' 2>/dev/null)
echo "  live eft5   : $out_eft5"
test "$out_eft5" = "PASS_EFT_5CASE_LIVE a=strip b=strip c=keep d=keep e=keep rx=1" || {
  echo "FAIL: live 5-case Hook 7 matrix failed: $out_eft5" >&2; exit 1
}

# 5e. Live MW4 sentinel yield: yields cleanly when libmw4-runtime-arm64 already patched
out_ly=$(DYLD_INSERT_LIBRARIES="$tmp/libmw4-yield.dylib:$dylib" SIL_CAP_FIX=1 SIL_EFT_W3D_FIX=1 \
  TEST_D3DM_PATH="$gptk_d3dm" TEST_IR_PATH="$gptk_ir" \
  "$tmp/hooks_probe" 'C:\bo7\cod25-cod.exe' 2>/dev/null)
echo "$out_ly" | grep -Fq "cfs=0 eft=0 rx=1" || { echo "FAIL: did not yield to MW4 sentinels: $out_ly" >&2; exit 1; }
echo "PASS  live GPTK 4.0b4 real D3DMetal CheckFeatureSupport + libmetalirconverter Hook 6/7 (5-case EFT matrix) + RX + opt-out + MW4 yield"

# 6. Real DXBC shader conversion proof (runs when SIL_TEST_DXBC_DIR provides e059_lightvol & ctrl_eft_ps DXBC)
dxbc_dir="${SIL_TEST_DXBC_DIR:-}"
if [ -n "$dxbc_dir" ] && [ -f "$dxbc_dir/e059_lightvol_0.dxbc" ] && [ -f "$dxbc_dir/ctrl_eft_ps.dxbc" ]; then
  echo "==> 6. Live GPTK 4.0b4 libmetalirconverter real DXBC shader conversion (Fix A + 8T concurrency + Metal RPS)"
  cat > "$tmp/verify_eft_shader.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <CommonCrypto/CommonDigest.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void *(*fn_ir_create)(void);
typedef void  (*fn_ir_destroy)(void *);
typedef void  (*fn_ir_ignore_rs)(void *, bool);
typedef void  (*fn_ir_compat)(void *, uint64_t);
typedef void *(*fn_ir_obj_dxil)(const uint8_t *, size_t, uint32_t);
typedef void  (*fn_ir_obj_destroy)(void *);
typedef uint32_t (*fn_ir_obj_stage)(const void *);
typedef void *(*fn_ir_compile)(void *, const char *, const void *, void **);
typedef void *(*fn_ir_mlib_create)(void);
typedef void  (*fn_ir_mlib_destroy)(void *);
typedef bool  (*fn_ir_obj_mlib)(const void *, uint32_t, void *);
typedef dispatch_data_t (*fn_ir_mlib_data)(const void *);
typedef void  (*fn_ir_err_destroy)(void *);

static struct {
    fn_ir_create       create;
    fn_ir_destroy      destroy;
    fn_ir_ignore_rs    ignore_rs;
    fn_ir_compat       compat;
    fn_ir_obj_dxil     obj_dxil;
    fn_ir_obj_destroy  obj_destroy;
    fn_ir_obj_stage    obj_stage;
    fn_ir_compile      compile;
    fn_ir_mlib_create  mlib_create;
    fn_ir_mlib_destroy mlib_destroy;
    fn_ir_obj_mlib     obj_mlib;
    fn_ir_mlib_data    mlib_data;
    fn_ir_err_destroy  err_destroy;
} g_ir;

static uint8_t *read_file(const char *p, size_t *out_sz)
{
    FILE *f = fopen(p, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0) { fclose(f); return NULL; }
    uint8_t *b = malloc((size_t)sz);
    if (!b || fread(b, 1, (size_t)sz, f) != (size_t)sz) { free(b); fclose(f); return NULL; }
    fclose(f);
    *out_sz = (size_t)sz;
    return b;
}

static dispatch_data_t convert_one(const uint8_t *dxbc, size_t sz)
{
    void *c = g_ir.create();
    if (!c) return NULL;
    g_ir.ignore_rs(c, true);
    if (g_ir.compat) g_ir.compat(c, 0x201ULL);
    void *in_obj = g_ir.obj_dxil(dxbc, sz, 1U);
    if (!in_obj) { g_ir.destroy(c); return NULL; }
    void *err = NULL;
    void *out_obj = g_ir.compile(c, NULL, in_obj, &err);
    g_ir.obj_destroy(in_obj);
    if (!out_obj) {
        if (err && g_ir.err_destroy) g_ir.err_destroy(err);
        g_ir.destroy(c);
        return NULL;
    }
    uint32_t stage = g_ir.obj_stage(out_obj);
    void *mlib = g_ir.mlib_create();
    dispatch_data_t res = NULL;
    if (mlib && g_ir.obj_mlib(out_obj, stage, mlib)) {
        dispatch_data_t dd = g_ir.mlib_data(mlib);
        if (dd) {
            const void *ptr = NULL;
            size_t msz = 0;
            dispatch_data_t mapped = dispatch_data_create_map(dd, &ptr, &msz);
            if (mapped && ptr && msz > 0) {
                res = dispatch_data_create(ptr, msz, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
            }
        }
    }
    if (mlib) g_ir.mlib_destroy(mlib);
    g_ir.obj_destroy(out_obj);
    g_ir.destroy(c);
    return res;
}

static void sha256_hex(const uint8_t *buf, size_t sz, char out[65])
{
    uint8_t dig[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(buf, (CC_LONG)sz, dig);
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) {
        snprintf(out + i * 2, 3, "%02x", dig[i]);
    }
    out[64] = '\0';
}

typedef struct {
    const char *label;
    uint8_t    *dxbc;
    size_t      sz;
    char        sha[65];
} sh_item_t;

typedef struct {
    const sh_item_t *items;
    int              n;
    int              tid;
    atomic_int      *fails;
} stress_t;

static void *stress_fn(void *p)
{
    stress_t *s = (stress_t *)p;
    for (int it = 0; it < 10; it++) {
        const sh_item_t *itp = &s->items[(it + s->tid) % s->n];
        dispatch_data_t dd = convert_one(itp->dxbc, itp->sz);
        if (!dd) { atomic_fetch_add(s->fails, 1); continue; }
        const void *ptr = NULL; size_t msz = 0;
        dispatch_data_t mapped = dispatch_data_create_map(dd, &ptr, &msz);
        (void)mapped;
        char got[65];
        sha256_hex((const uint8_t *)ptr, msz, got);
        if (strcmp(got, itp->sha) != 0) atomic_fetch_add(s->fails, 1);
    }
    return NULL;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 4) return 2;
        const char *ir_path = argv[1];
        const char *out_dir = argv[2];
        void *h = dlopen(ir_path, RTLD_NOW);
        if (!h) { fprintf(stderr, "dlopen IR failed: %s\n", dlerror()); return 1; }
        g_ir.create       = dlsym(h, "IRCompilerCreate");
        g_ir.destroy      = dlsym(h, "IRCompilerDestroy");
        g_ir.ignore_rs    = dlsym(h, "IRCompilerIgnoreRootSignature");
        g_ir.compat       = dlsym(h, "IRCompilerSetCompatibilityFlags");
        g_ir.obj_dxil     = dlsym(h, "IRObjectCreateFromDXIL");
        g_ir.obj_destroy  = dlsym(h, "IRObjectDestroy");
        g_ir.obj_stage    = dlsym(h, "IRObjectGetMetalIRShaderStage");
        g_ir.compile      = dlsym(h, "IRCompilerAllocCompileAndLink");
        g_ir.mlib_create  = dlsym(h, "IRMetalLibBinaryCreate");
        g_ir.mlib_destroy = dlsym(h, "IRMetalLibBinaryDestroy");
        g_ir.obj_mlib     = dlsym(h, "IRObjectGetMetalLibBinary");
        g_ir.mlib_data    = dlsym(h, "IRMetalLibGetBytecodeData");
        g_ir.err_destroy  = dlsym(h, "IRErrorDestroy");
        if (!g_ir.create || !g_ir.obj_dxil || !g_ir.compile || !g_ir.mlib_data) return 1;

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return 1;
        NSError *err = nil;
        NSString *vsSrc =
            @"#include <metal_stdlib>\n"
             "using namespace metal;\n"
             "struct VOut { float4 pos [[position]]; uint tc0 [[user(texcoord0), flat]]; uint tc1 [[user(texcoord1), flat]]; };\n"
             "vertex VOut vs_stub(uint vid [[vertex_id]]) { VOut o; o.pos = float4(0,0,0,1); o.tc0 = 0; o.tc1 = 0; return o; }\n";
        id<MTLLibrary> vlib = [dev newLibraryWithSource:vsSrc options:nil error:&err];
        id<MTLFunction> vfn = [vlib newFunctionWithName:@"vs_stub"];
        if (!vfn) return 1;

        int n = argc - 3;
        sh_item_t *items = calloc((size_t)n, sizeof(sh_item_t));
        for (int i = 0; i < n; i++) {
            const char *arg = argv[i + 3];
            const char *col = strchr(arg, ':');
            if (!col) return 2;
            char *lbl = strndup(arg, (size_t)(col - arg));
            size_t dsz = 0;
            uint8_t *dxbc = read_file(col + 1, &dsz);
            if (!dxbc) return 1;
            dispatch_data_t dd = convert_one(dxbc, dsz);
            if (!dd) return 1;
            const void *ptr = NULL; size_t msz = 0;
            dispatch_data_t mapped = dispatch_data_create_map(dd, &ptr, &msz);
            (void)mapped;
            sha256_hex((const uint8_t *)ptr, msz, items[i].sha);
            items[i].label = lbl; items[i].dxbc = dxbc; items[i].sz = dsz;

            char outp[512];
            snprintf(outp, sizeof(outp), "%s/%s.mtlb", out_dir, lbl);
            FILE *f = fopen(outp, "wb");
            if (!f || fwrite(ptr, 1, msz, f) != msz) return 1;
            fclose(f);

            id<MTLLibrary> lib = [dev newLibraryWithData:dd error:&err];
            if (!lib || [[lib functionNames] count] == 0) {
                fprintf(stderr, "FAIL [%s]: newLibraryWithData failed\n", lbl);
                return 1;
            }
            id<MTLFunction> fn = [lib newFunctionWithName:[lib functionNames][0]];
            MTLRenderPipelineDescriptor *rpd = [[MTLRenderPipelineDescriptor alloc] init];
            rpd.vertexFunction = vfn;
            rpd.fragmentFunction = fn;
            if (strstr(lbl, "e059") != NULL) {
                rpd.depthAttachmentPixelFormat = MTLPixelFormatDepth32Float;
            } else {
                rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
            }
            err = nil;
            id<MTLRenderPipelineState> rps = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
            if (!rps) {
                rpd.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA16Float;
                err = nil;
                rps = [dev newRenderPipelineStateWithDescriptor:rpd error:&err];
            }
            if (!rps) {
                fprintf(stderr, "FAIL [%s]: RPS failed: %s\n", lbl, err ? [[err localizedDescription] UTF8String] : "?");
                return 1;
            }
        }

        atomic_int *p_eft = dlsym(RTLD_DEFAULT, "g_sil_m4_eft_w3d_patched");
        atomic_uint_least64_t *p_cnt = dlsym(RTLD_DEFAULT, "g_sil_m4_eft_w3d_stripped_cnt");
        uint64_t single_cnt = p_cnt ? atomic_load(p_cnt) : 0ULL;

        int stress_fails = 0;
        if (getenv("TEST_STRESS_8T") && strcmp(getenv("TEST_STRESS_8T"), "1") == 0) {
            pthread_t tids[8];
            stress_t sa[8];
            atomic_int fails = 0;
            for (int t = 0; t < 8; t++) {
                sa[t] = (stress_t){ items, n, t, &fails };
                pthread_create(&tids[t], NULL, stress_fn, &sa[t]);
            }
            for (int t = 0; t < 8; t++) pthread_join(tids[t], NULL);
            stress_fails = atomic_load(&fails);
        }

        printf("SHADER_RUN eft_patched=%d stripped=%llu stress_fails=%d\n",
               p_eft ? atomic_load(p_eft) : -1,
               (unsigned long long)single_cnt,
               stress_fails);
        return stress_fails == 0 ? 0 : 1;
    }
}
EOF
  clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
    -framework Foundation -framework Metal \
    -o "$tmp/verify_eft_shader" "$tmp/verify_eft_shader.m"
  codesign -fs - "$tmp/verify_eft_shader" >/dev/null 2>&1

  mkdir -p "$tmp/sh_base" "$tmp/sh_fixed" "$tmp/sh_optout" "$tmp/sh_unset"
  sh_args=("e059_lightvol_0:$dxbc_dir/e059_lightvol_0.dxbc" "ctrl_eft_ps:$dxbc_dir/ctrl_eft_ps.dxbc")
  want_strip=1
  if [ -f "$dxbc_dir/e059_lightvol_1.dxbc" ]; then
    sh_args+=("e059_lightvol_1:$dxbc_dir/e059_lightvol_1.dxbc")
    want_strip=2
  fi

  # Run baseline (no interposer), fixed (SIL_EFT_W3D_FIX=1 + 8T stress), opt-out (SIL_EFT_W3D_FIX=0), and unset
  out_sb=$("$tmp/verify_eft_shader" "$gptk_ir" "$tmp/sh_base" "${sh_args[@]}" 2>/dev/null)
  out_sf=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_METAL4_OPT_EXE=verify_eft_shader SIL_EFT_W3D_FIX=1 TEST_STRESS_8T=1 \
    "$tmp/verify_eft_shader" "$gptk_ir" "$tmp/sh_fixed" "${sh_args[@]}" 2>"$tmp/sh_fix.err")
  out_s0=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_METAL4_OPT_EXE=verify_eft_shader SIL_EFT_W3D_FIX=0 \
    "$tmp/verify_eft_shader" "$gptk_ir" "$tmp/sh_optout" "${sh_args[@]}" 2>/dev/null)
  out_su=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_METAL4_OPT_EXE=verify_eft_shader \
    "$tmp/verify_eft_shader" "$gptk_ir" "$tmp/sh_unset" "${sh_args[@]}" 2>/dev/null)

  echo "  base  : $out_sb"
  echo "  fixed : $out_sf"
  echo "  optout: $out_s0"
  echo "  unset : $out_su"

  echo "$out_sf" | grep -Fq "SHADER_RUN eft_patched=1 stripped=${want_strip} stress_fails=0" || {
    echo "FAIL: fixed shader run mismatch: $out_sf (err=$(cat "$tmp/sh_fix.err"))" >&2; exit 1
  }
  echo "$out_s0" | grep -Fq "SHADER_RUN eft_patched=0 stripped=0 stress_fails=0"
  echo "$out_su" | grep -Fq "SHADER_RUN eft_patched=0 stripped=0 stress_fails=0"

  # Control EFT PS must be byte-for-byte identical to baseline!
  cmp -s "$tmp/sh_base/ctrl_eft_ps.mtlb" "$tmp/sh_fixed/ctrl_eft_ps.mtlb" || {
    echo "FAIL: ctrl_eft_ps.mtlb was modified by Hook 7" >&2; exit 1
  }
  # Opt-out and unset must be byte-for-byte identical to baseline for ALL shaders!
  for lbl in e059_lightvol_0 ctrl_eft_ps $( [ "$want_strip" -eq 2 ] && echo e059_lightvol_1 ); do
    cmp -s "$tmp/sh_base/${lbl}.mtlb" "$tmp/sh_optout/${lbl}.mtlb" || {
      echo "FAIL: SIL_EFT_W3D_FIX=0 altered ${lbl}.mtlb" >&2; exit 1
    }
    cmp -s "$tmp/sh_base/${lbl}.mtlb" "$tmp/sh_unset/${lbl}.mtlb" || {
      echo "FAIL: unset SIL_EFT_W3D_FIX altered ${lbl}.mtlb" >&2; exit 1
    }
  done

  # Verify early_fragment_tests was present in baseline e059_lightvol & ctrl_eft_ps,
  # stripped from fixed e059_lightvol, and preserved in fixed ctrl_eft_ps (raw + llvm-dis when available)
  /usr/bin/python3 -I - "$tmp" "$want_strip" <<'PYEFT'
import os, struct, subprocess, sys
tmp, want_strip = sys.argv[1], int(sys.argv[2])
llvm_dis = "/opt/homebrew/opt/llvm/bin/llvm-dis"
has_dis = os.path.isfile(llvm_dis) and os.access(llvm_dis, os.X_OK)

def check_mtlb(path, expect_eft):
    b = open(path, "rb").read()
    raw_has = b"early_fragment_tests" in b
    if raw_has != expect_eft:
        sys.exit(f"FAIL: raw early_fragment_tests={raw_has} want={expect_eft} in {path}")
    if has_dis:
        bc_off, bc_sz = struct.unpack_from("<QQ", b, 0x48)
        r = subprocess.run([llvm_dis, "-", "-o", "-"], input=b[bc_off:bc_off+bc_sz], capture_output=True)
        if r.returncode != 0:
            sys.exit(f"FAIL: llvm-dis rc={r.returncode} on {path}")
        ir = r.stdout.decode("utf-8", "replace")
        dis_has = '!"early_fragment_tests"' in ir
        if dis_has != expect_eft:
            sys.exit(f"FAIL: llvm-dis early_fragment_tests={dis_has} want={expect_eft} in {path}")
        if "!air.fragment" not in ir:
            sys.exit(f"FAIL: missing !air.fragment in {path}")

targets = ["e059_lightvol_0"] + (["e059_lightvol_1"] if want_strip == 2 else [])
for t in targets:
    check_mtlb(os.path.join(tmp, "sh_base", f"{t}.mtlb"), True)
    check_mtlb(os.path.join(tmp, "sh_fixed", f"{t}.mtlb"), False)
check_mtlb(os.path.join(tmp, "sh_base", "ctrl_eft_ps.mtlb"), True)
check_mtlb(os.path.join(tmp, "sh_fixed", "ctrl_eft_ps.mtlb"), True)
print(f"PASS  real DXBC->MTLB AIR verification (llvm_dis={has_dis}): e059_lightvol stripped, ctrl_eft_ps & opt-outs byte-identical, 8-thread stress=0 fails")
PYEFT
fi

echo "ALL DX12 METAL 4 OPT HOOKS CHECKS PASSED"
