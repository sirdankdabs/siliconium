#!/bin/bash
# Verify Hook 8 (Fix A: early_fragment_tests+write_texture_3d guard),
# Hook 9 (Fix B: 5-class fog/volumetric/scatter/deferred-effect NaN/Inf sanitizer),
# and Hook 10 (opt-in D3DMetal ICB threshold/force override) in libmw4-runtime-arm64.dylib.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
src_c="$root/kit/tools/mw4-runtime-arm64.c"
src_s="$root/kit/tools/mw4-runtime-arm64.S"
src_m="$root/kit/tools/mw4-direct-scanout-arm64.m"
payload_dylib="$root/kit/payload/mw4/libmw4-runtime-arm64.dylib"

[ -f "$src_c" ] && [ -f "$src_s" ] && [ -f "$src_m" ] && [ -f "$payload_dylib" ] || {
  echo "FAIL: missing mw4-runtime-arm64 sources or payload dylib" >&2
  exit 1
}
if [ "$(uname -m)" != "arm64" ]; then
  echo "SKIP: mw4-runtime-hooks requires Apple Silicon arm64"
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mw4-ir-hooks.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

dylib="$tmp/libmw4-runtime-arm64.dylib"

echo "==> 1. Build, codesign, static W^X, minos, and payload hygiene"
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libmw4-runtime-arm64.dylib" \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$dylib" "$src_c" "$src_s" "$src_m"
codesign -fs - "$dylib"

for bin in "$dylib" "$payload_dylib"; do
  codesign --verify --strict "$bin"
  lipo -verify_arch arm64 "$bin"
  if nm -u "$bin" | grep -Eq ' (_mmap|_mprotect)$'; then
    echo "FAIL: $bin must not import mmap/mprotect" >&2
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
  [ "$id_name" = "@rpath/libmw4-runtime-arm64.dylib" ] || {
    echo "FAIL: unexpected install_name in $bin: $id_name" >&2
    exit 1
  }
done
echo "PASS: fresh build and checked-in payload dylib pass hygiene checks"

echo "==> 2. Unit test 5-class Fix B shader classifier"
cat > "$tmp/test_classifier.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef uint32_t (*classify_fn)(const uint8_t *, size_t);

#define SAN_FOG_COMP         (1U << 0)
#define SAN_VOL_ACCUM        (1U << 1)
#define SAN_VOL_SCATTER      (1U << 2)
#define SAN_SKY_FOG          (1U << 3)
#define SAN_DEFERRED_EFFECT  (1U << 4)

static int check_case(classify_fn fn, const char *label, const uint8_t *buf, size_t len, uint32_t want)
{
    uint32_t got = fn(buf, len);
    if (got != want) {
        fprintf(stderr, "FAIL [%s]: got=0x%x want=0x%x\n", label, got, want);
        return 1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    if (argc < 2) return 2;
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) { fprintf(stderr, "FAIL: dlopen: %s\n", dlerror()); return 1; }
    classify_fn fn = (classify_fn)dlsym(h, "mw4_rt_classify_shader_bytes");
    if (!fn) { fprintf(stderr, "FAIL: missing mw4_rt_classify_shader_bytes\n"); return 1; }

    int errs = 0;
    uint8_t buf[20480];
    memset(buf, 'X', sizeof(buf));

    errs += check_case(fn, "null", NULL, 64, 0U);
    errs += check_case(fn, "too_small", buf, 16, 0U);
    errs += check_case(fn, "plain_shader", (const uint8_t *)"DXBC_plain_ps_main_no_fog_markers_here_0123456789", 49, 0U);

    const char *fog_only1 = "DXBC____GetFogCircleDistance____missing_second_marker";
    errs += check_case(fn, "fog_half1", (const uint8_t *)fog_only1, strlen(fog_only1), 0U);
    const char *fog_only2 = "DXBC____GetFog@@____missing_first_marker_padding_0000";
    errs += check_case(fn, "fog_half2", (const uint8_t *)fog_only2, strlen(fog_only2), 0U);
    const char *fog_both = "DXBC____GetFogCircleDistance____GetFog@@____padding";
    errs += check_case(fn, "fog_comp", (const uint8_t *)fog_both, strlen(fog_both), SAN_FOG_COMP);

    const char *accum = "DXBC____cs_volumetric_forwardplus_accumulate_01234567";
    errs += check_case(fn, "vol_accum", (const uint8_t *)accum, strlen(accum), SAN_VOL_ACCUM);

    const char *scatter = "DXBC____cs_volumetric_forwardplus_scatter_global_0123";
    errs += check_case(fn, "vol_scatter", (const uint8_t *)scatter, strlen(scatter), SAN_VOL_SCATTER);

    const char *ray = "DXBC____cs_fog_raymarching_air_0123456789abcdef012345";
    errs += check_case(fn, "sky_ray", (const uint8_t *)ray, strlen(ray), SAN_SKY_FOG);

    const char *moment = "DXBC____cs_moment_fog_temporal_reconstruct_0123456789";
    errs += check_case(fn, "sky_moment", (const uint8_t *)moment, strlen(moment), SAN_SKY_FOG);

    memcpy(buf + 64, "cs_lowpass", 10);
    errs += check_case(fn, "sky_lowpass_small", buf, 4096, SAN_SKY_FOG);
    errs += check_case(fn, "sky_lowpass_large", buf, 16384, 0U);

    const char *def_eff = "DXBC____cs_deferred_effect_lighting_1__GetFogCircleDistance__GetFog@@";
    errs += check_case(fn, "deferred_precedence", (const uint8_t *)def_eff, strlen(def_eff), SAN_DEFERRED_EFFECT);

    if (errs != 0) return 1;
    printf("PASS: all 13 classifier cases matched\n");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 "$tmp/test_classifier.c" -o "$tmp/test_classifier"
MW4_RUNTIME_GUARD=0 "$tmp/test_classifier" "$dylib"

echo "==> 2a. Regression test P1-1: fog-merge SSA dominance guard & Hook 8 EFT predicate"
cat > "$tmp/test_eft_pred.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>

typedef int (*eft_pred_fn)(uint32_t, uint32_t, int);
typedef int (*ag_name_fn)(const char *);

static int check_case(eft_pred_fn pred, ag_name_fn is_ag, const char *label,
                      uint32_t wrote3d, uint32_t rt_nops, const char *decl_name, int want)
{
    int has_ag = decl_name ? is_ag(decl_name) : 0;
    int got = pred(wrote3d, rt_nops, has_ag);
    if (got != want) {
        fprintf(stderr, "FAIL [%s]: wrote3d=%u rt_nops=%u decl=%s -> got=%d want=%d\n",
                label, wrote3d, rt_nops, decl_name ? decl_name : "(none)", got, want);
        return 1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    if (argc < 2) return 2;
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) { fprintf(stderr, "FAIL: dlopen: %s\n", dlerror()); return 1; }
    eft_pred_fn pred = (eft_pred_fn)dlsym(h, "mw4_rt_should_strip_eft");
    ag_name_fn is_ag = (ag_name_fn)dlsym(h, "mw4_rt_is_air_atomic_global_name");
    if (!pred || !is_ag) { fprintf(stderr, "FAIL: missing Hook 8 predicate exports\n"); return 1; }

    int errs = 0;
    /* (a) write_texture_3d (e059_lightvol) -> STRIP */
    errs += check_case(pred, is_ag, "w3d_0rt", 1U, 0U, "air.write_texture_3d.u.v4i32", 1);
    errs += check_case(pred, is_ag, "w3d_with_rt", 1U, 1U, "air.write_texture_3d.u.v4i32", 1);
    /* (b) 0RT + air.atomic.global.or (REND#16 / frustum-cluster UAV) -> STRIP */
    errs += check_case(pred, is_ag, "0rt_atomic_global_or", 0U, 0U, "air.atomic.global.or.s.i32", 1);
    errs += check_case(pred, is_ag, "0rt_atomic_global_add", 0U, 0U, "air.atomic.global.add.u.i32", 1);
    /* (c) 0RT depth-only (0 UAVs) -> UNTOUCHED */
    errs += check_case(pred, is_ag, "0rt_depth_only", 0U, 0U, NULL, 0);
    /* (d) 0RT + atomic_fetch_add_explicit_texture_2d_array (OIT K-buffer) -> UNTOUCHED */
    errs += check_case(pred, is_ag, "0rt_oit_tex2da_add", 0U, 0U, "air.atomic_fetch_add_explicit_texture_2d_array", 0);
    errs += check_case(pred, is_ag, "0rt_oit_tex2da_min", 0U, 0U, "air.atomic_fetch_min_explicit_texture_2d_array", 0);
    /* (e) color-RT + air.atomic.global.* -> UNTOUCHED */
    errs += check_case(pred, is_ag, "rt_atomic_global", 0U, 3U, "air.atomic.global.add.s.i32", 0);
    errs += check_case(pred, is_ag, "rt_unknown_tuple", 0U, UINT32_MAX, "air.atomic.global.or.s.i32", 0);

    if (errs != 0) return 1;
    printf("PASS: Hook 8 EFT predicate covers all 5 cases (w3d, 0RT+atomic.global, 0RT depth-only, OIT tex2da, color-RT+atomic.global)\n");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 "$tmp/test_eft_pred.c" -o "$tmp/test_eft_pred"
MW4_RUNTIME_GUARD=0 "$tmp/test_eft_pred" "$dylib"

cat > "$tmp/test_fog_dom.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>

typedef int (*dom_fn)(void *const[12], void *const[12]);

int main(int argc, char **argv)
{
    if (argc < 2) return 2;
    void *h = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h) { fprintf(stderr, "FAIL: dlopen: %s\n", dlerror()); return 1; }
    dom_fn check = (dom_fn)dlsym(h, "mw4_rt_check_fog_merge_dominance");
    if (!check) { fprintf(stderr, "FAIL: missing mw4_rt_check_fog_merge_dominance\n"); return 1; }

    int dummy_insts[12];
    int dummy_ext[12];
    void *insts[12];
    void *inputs[12];
    for (int i = 0; i < 12; i++) {
        insts[i] = &dummy_insts[i];
        inputs[i] = &dummy_ext[i];
    }

    if (check(insts, inputs) != 1) {
        fprintf(stderr, "FAIL: valid external inputs rejected\n");
        return 1;
    }

    /* Exact Codex P1-1 reproducer: i3 = fmul %vt0, %i0 (rs[0] == insts[0]) */
    inputs[2] = insts[0];
    if (check(insts, inputs) != 0) {
        fprintf(stderr, "FAIL: non-dominating rs[0]==insts[0] was not rejected\n");
        return 1;
    }
    inputs[2] = &dummy_ext[2];

    /* Check boundary internal definitions across all 12 window slots */
    for (int slot = 0; slot < 12; slot++) {
        inputs[slot] = insts[11 - slot];
        if (check(insts, inputs) != 0) {
            fprintf(stderr, "FAIL: internal def at slot %d was not rejected\n", slot);
            return 1;
        }
        inputs[slot] = &dummy_ext[slot];
    }

    /* NULL input must fail closed */
    inputs[7] = NULL;
    if (check(insts, inputs) != 0) {
        fprintf(stderr, "FAIL: NULL input was not rejected\n");
        return 1;
    }

    printf("PASS: P1-1 fog-merge dominance guard accepts external inputs and rejects all internal defs\n");
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 "$tmp/test_fog_dom.c" -o "$tmp/test_fog_dom"
MW4_RUNTIME_GUARD=0 "$tmp/test_fog_dom" "$dylib"

if [ -x /opt/homebrew/opt/llvm/bin/llvm-as ]; then
  cat > "$tmp/p1_1_bad_dom.ll" <<'EOF'
declare float @air.fast_saturate.f32(float)
define float @bad_dom(float %vt0, float %rt0) {
  %c_ge = fcmp oge float %i0, 0.0
  %c_le = fcmp ole float %i0, 6.500000e+04
  %c_ok = and i1 %c_ge, %c_le
  %c_s  = select i1 %c_ok, float %i0, float 0.0
  %i0 = fmul float %vt0, %rt0
  %i3 = fmul float %vt0, %c_s
  %s0 = call float @air.fast_saturate.f32(float %i0)
  %r  = fadd float %s0, %i3
  ret float %r
}
EOF
  cat > "$tmp/p1_1_good_fallback.ll" <<'EOF'
declare float @air.fast_saturate.f32(float)
define float @good_fallback(float %vt0, float %rt0) {
  %i0 = fmul float %vt0, %rt0
  %i3 = fmul float %vt0, %i0
  %g0 = fcmp oge float %i0, -1.000000e+06
  %l0 = fcmp ole float %i0, 1.000000e+06
  %ok = and i1 %g0, %l0
  %cs = select i1 %ok, float %i0, float 1.0
  %s0 = call float @air.fast_saturate.f32(float %cs)
  %r  = fadd float %s0, %i3
  ret float %r
}
EOF
  if /opt/homebrew/opt/llvm/bin/llvm-as "$tmp/p1_1_bad_dom.ll" -o /dev/null 2>"$tmp/p1_1_bad.err"; then
    echo "FAIL: llvm-as unexpectedly accepted non-dominating IR" >&2
    exit 1
  fi
  grep -q "Instruction does not dominate all uses" "$tmp/p1_1_bad.err" || {
    echo "FAIL: expected dominance error from llvm-as" >&2
    cat "$tmp/p1_1_bad.err" >&2
    exit 1
  }
  /opt/homebrew/opt/llvm/bin/llvm-as "$tmp/p1_1_good_fallback.ll" -o /dev/null
  echo "PASS: llvm-as confirms rejected non-dominating merge falls back to valid dominating IR"
fi

echo "==> 2b. Fail-closed LC_UUID check on mismatched mock libmetalirconverter.dylib & D3DMetal"
cat > "$tmp/mock_bad_ir.c" <<'EOF'
int dummy_bad_ir_symbol(void) { return 0; }
EOF
clang -O2 -dynamiclib -arch arm64 "$tmp/mock_bad_ir.c" -o "$tmp/libmetalirconverter.dylib"
codesign -fs - "$tmp/libmetalirconverter.dylib"
mkdir -p "$tmp/D3DMetal.framework/Versions/A"
clang -O2 -dynamiclib -arch arm64 "$tmp/mock_bad_ir.c" -o "$tmp/D3DMetal.framework/Versions/A/D3DMetal"
codesign -fs - "$tmp/D3DMetal.framework/Versions/A/D3DMetal"
cat > "$tmp/test_fail_closed.c" <<'EOF'
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int argc, char **argv)
{
    if (argc < 4) return 2;
    void *h1 = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h1) { fprintf(stderr, "FAIL: dlopen mock IR: %s\n", dlerror()); return 1; }
    void *h2 = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    if (!h2) { fprintf(stderr, "FAIL: dlopen mock D3DMetal: %s\n", dlerror()); return 1; }
    int *p_eft = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_eft_w3d_patched");
    int *p_fog = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_fog_san_patched");
    int *p_icb = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_icb_patched");
    if (!p_eft || !p_fog || !p_icb) { fprintf(stderr, "FAIL: missing symbols\n"); return 1; }
    if (*p_eft != 0 || *p_fog != 0 || *p_icb != 0) {
        fprintf(stderr, "FAIL: expected fail-closed 0/0/0, got %d/%d/%d\n", *p_eft, *p_fog, *p_icb);
        return 1;
    }
    const char *rtz = getenv("D3DM_FORCE_RTZ_TEXWRITE");
    if (!rtz || strcmp(rtz, argv[3]) != 0) {
        fprintf(stderr, "FAIL: expected D3DM_FORCE_RTZ_TEXWRITE=%s, got %s\n",
                argv[3], rtz ? rtz : "(null)");
        return 1;
    }
    if (argc >= 5 && argv[4][0]) {
        const char *sfx = getenv("DIRHELPER_USER_DIR_SUFFIX");
        if (!sfx || strcmp(sfx, argv[4]) != 0) {
            fprintf(stderr, "FAIL: expected DIRHELPER_USER_DIR_SUFFIX=%s, got %s\n",
                    argv[4], sfx ? sfx : "(null)");
            return 1;
        }
    }
    printf("PASS: fail-closed LC_UUID check + RTZ=%s (eft=0 fog=0 icb=0)\n", rtz);
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 "$tmp/test_fail_closed.c" -o "$tmp/mw4-runtime-test-fc"
mkdir -p "$tmp/fc_bin"
mv "$tmp/mw4-runtime-test-fc" "$tmp/fc_bin/mw4-runtime-test"
SIL_FOG_SAN_FIX=1 D3DM_FORCE_RTZ_TEXWRITE=0 DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.rtz0.eft1.fsan1" \
  MW4_ICB_THRESHOLD=4 MW4_FORCE_ICB=1 DYLD_INSERT_LIBRARIES="$dylib" \
  "$tmp/fc_bin/mw4-runtime-test" "$tmp/libmetalirconverter.dylib" "$tmp/D3DMetal.framework/Versions/A/D3DMetal" \
  "1" "io.siliconium.mw4.rtz0.eft1.fsan1.rtz1fb" 2>"$tmp/fc.err"
grep -q "libmetalirconverter LC_UUID mismatch" "$tmp/fc.err" || {
  echo "FAIL: expected libmetalirconverter LC_UUID mismatch on stderr" >&2
  cat "$tmp/fc.err" >&2
  exit 1
}
grep -q "D3DMetal LC_UUID mismatch" "$tmp/fc.err" || {
  echo "FAIL: expected D3DMetal LC_UUID mismatch on stderr" >&2
  cat "$tmp/fc.err" >&2
  exit 1
}
grep -q "restored D3DM_FORCE_RTZ_TEXWRITE=1" "$tmp/fc.err" || {
  echo "FAIL: expected runtime RTZ=1 fallback on Hook 9 fail-closed" >&2
  cat "$tmp/fc.err" >&2
  exit 1
}
# Respect explicit user override MW4_D3DM_FORCE_RTZ_TEXWRITE=0 while still isolating .fsan1 suffix
SIL_FOG_SAN_FIX=1 D3DM_FORCE_RTZ_TEXWRITE=0 MW4_D3DM_FORCE_RTZ_TEXWRITE=0 \
  DIRHELPER_USER_DIR_SUFFIX="io.siliconium.mw4.rtz0.fsan1" DYLD_INSERT_LIBRARIES="$dylib" \
  "$tmp/fc_bin/mw4-runtime-test" "$tmp/libmetalirconverter.dylib" "$tmp/D3DMetal.framework/Versions/A/D3DMetal" \
  "0" "io.siliconium.mw4.rtz0.fsan1.rtz1fb" 2>/dev/null
# Verify >=233-byte suffix truncates cleanly to 232 bytes + .rtz1fb (239 bytes) instead of skipping isolation
long_sfx=$(printf 'io.siliconium.mw4.%0212d.fsan1' 0)
want_long_sfx="${long_sfx:0:232}.rtz1fb"
SIL_FOG_SAN_FIX=1 D3DM_FORCE_RTZ_TEXWRITE=0 DIRHELPER_USER_DIR_SUFFIX="$long_sfx" \
  DYLD_INSERT_LIBRARIES="$dylib" \
  "$tmp/fc_bin/mw4-runtime-test" "$tmp/libmetalirconverter.dylib" "$tmp/D3DMetal.framework/Versions/A/D3DMetal" \
  "1" "$want_long_sfx" 2>/dev/null

echo "==> 3. Live GPTK 4.0b4 libmetalirconverter & D3DMetal hook verification"
ir_dylib="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/Versions/A/Resources/libmetalirconverter.dylib"
d3dm_bin="$HOME/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/Versions/A/D3DMetal"

if [ ! -f "$ir_dylib" ] || [ ! -f "$d3dm_bin" ]; then
  echo "SKIP: GPTK 4.0b4 cache not installed at $ir_dylib"
  echo "ALL MW4 RUNTIME HOOKS CHECKS PASSED"
  exit 0
fi

cat > "$tmp/probe_hooks.c" <<'EOF'
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <mach-o/dyld.h>
#include <mach-o/nlist.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

int main(int argc, char **argv)
{
    if (argc < 3) return 2;
    void *h_ir = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!h_ir) { fprintf(stderr, "FAIL: dlopen IR: %s\n", dlerror()); return 1; }
    void *h_dm = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    if (!h_dm) { fprintf(stderr, "FAIL: dlopen D3DMetal: %s\n", dlerror()); return 1; }

    int *p_eft = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_eft_w3d_patched");
    int *p_fog = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_fog_san_patched");
    int *p_icb = (int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_icb_patched");
    if (!p_eft || !p_fog || !p_icb) {
        fprintf(stderr, "FAIL: missing runtime hook state symbols\n");
        return 1;
    }

    const struct mach_header_64 *ir_mh = NULL;
    intptr_t ir_slide = 0;
    const struct mach_header_64 *dm_mh = NULL;
    intptr_t dm_slide = 0;
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = _dyld_get_image_name(i);
        if (nm && strstr(nm, "libmetalirconverter.dylib")) {
            ir_mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
            ir_slide = _dyld_get_image_vmaddr_slide(i);
        } else if (nm && strstr(nm, "/D3DMetal.framework/Versions/A/D3DMetal")) {
            dm_mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
            dm_slide = _dyld_get_image_vmaddr_slide(i);
        }
    }
    int rx_ok = 1;
    if (ir_mh && (*p_eft || *p_fog)) {
        uint64_t a1 = find_sym(ir_mh, ir_slide, "__ZN8DXIL2AIR7convertERK24DXIL2AIRCompilerSettingsR18IRShaderReflectionP8ABLayoutS6_RKNSt3__16vectorINS7_12basic_stringIcNS7_11char_traitsIcEENS7_9allocatorIcEEEENSC_ISE_EEEEPNS7_10unique_ptrI7IRErrorNS7_14default_deleteISK_EEEE");
        uint64_t a2 = find_sym(ir_mh, ir_slide, "__ZN10AIRBuilder7convertEP8ABLayoutS1_RKNSt3__16vectorINS2_12basic_stringIcNS2_11char_traitsIcEENS2_9allocatorIcEEEENS7_IS9_EEEEPNS2_10unique_ptrI7IRErrorNS2_14default_deleteISF_EEEE");
        uint64_t a3 = find_sym(ir_mh, ir_slide, "__ZN10AIRBuilder21patchTextureWriteCoreEPN4llvm6MDNodeERNS0_11InstructionERNSt3__112basic_stringIcNS5_11char_traitsIcEENS5_9allocatorIcEEEER12TexWriteInfo");
        if (!check_rx_prot(a1) || !check_rx_prot(a2) || (*p_eft && !check_rx_prot(a3))) {
            rx_ok = 0;
        }
    }
    uint32_t thr = 0;
    uint8_t thr_g = 0, frc = 0, frc_g = 0;
    if (dm_mh) {
        uint64_t a_thr   = find_sym(dm_mh, dm_slide, "__ZZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE32ICBBatchingCommandCountThreshold");
        uint64_t a_thr_g = find_sym(dm_mh, dm_slide, "__ZGVZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE32ICBBatchingCommandCountThreshold");
        uint64_t a_frc   = find_sym(dm_mh, dm_slide, "__ZZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE8ForceICB");
        uint64_t a_frc_g = find_sym(dm_mh, dm_slide, "__ZGVZN24D3D12CommandSignatureMPL15GetMPLSignatureEbjbjE8ForceICB");
        if (a_thr && a_thr_g && a_frc && a_frc_g) {
            thr   = *(const uint32_t *)(uintptr_t)a_thr;
            thr_g = *(const uint8_t *)(uintptr_t)a_thr_g;
            frc   = *(const uint8_t *)(uintptr_t)a_frc;
            frc_g = *(const uint8_t *)(uintptr_t)a_frc_g;
        }
    }

    printf("eft=%d fog=%d icb=%d rx=%d thr=%u thr_g=%u frc=%u frc_g=%u\n",
           *p_eft, *p_fog, *p_icb, rx_ok, thr, thr_g, frc, frc_g);
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch arm64 "$tmp/probe_hooks.c" -o "$tmp/mw4-runtime-test"

expect_probe() {
  local desc="$1"
  local want="$2"
  shift 2
  local got
  got=$(env "$@" DYLD_INSERT_LIBRARIES="$dylib" "$tmp/mw4-runtime-test" "$ir_dylib" "$d3dm_bin" 2>/dev/null)
  if [ "$got" != "$want" ]; then
    echo "FAIL [$desc]: got='$got' want='$want'" >&2
    exit 1
  fi
  echo "PASS [$desc]: $got"
}

expect_probe "default_on_icb_off"    "eft=1 fog=1 icb=0 rx=1 thr=0 thr_g=0 frc=0 frc_g=0"
expect_probe "optout_mw4_both"       "eft=0 fog=0 icb=0 rx=1 thr=0 thr_g=0 frc=0 frc_g=0" MW4_EFT_W3D_FIX=0 MW4_FOG_SAN_FIX=0
expect_probe "optout_sil_both"       "eft=0 fog=0 icb=0 rx=1 thr=0 thr_g=0 frc=0 frc_g=0" SIL_EFT_W3D_FIX=0 SIL_FOG_SAN_FIX=0
expect_probe "isolate_eft_only"      "eft=1 fog=0 icb=0 rx=1 thr=0 thr_g=0 frc=0 frc_g=0" SIL_EFT_W3D_FIX=1 SIL_FOG_SAN_FIX=0
expect_probe "isolate_fog_only"      "eft=0 fog=1 icb=0 rx=1 thr=0 thr_g=0 frc=0 frc_g=0" SIL_EFT_W3D_FIX=0 SIL_FOG_SAN_FIX=1
expect_probe "icb_optin_thr4_frc1"   "eft=1 fog=1 icb=1 rx=1 thr=4 thr_g=1 frc=1 frc_g=1" MW4_ICB_THRESHOLD=4 MW4_FORCE_ICB=1
expect_probe "icb_optin_thr8_only"   "eft=1 fog=1 icb=1 rx=1 thr=8 thr_g=1 frc=0 frc_g=0" MW4_ICB_THRESHOLD=8
expect_probe "icb_optin_frc0_only"   "eft=1 fog=1 icb=1 rx=1 thr=0 thr_g=0 frc=0 frc_g=1" MW4_FORCE_ICB=0

echo "ALL MW4 RUNTIME HOOKS CHECKS PASSED"
