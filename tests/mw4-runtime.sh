#!/bin/bash
# Verify kit/tools/mw4-runtime-arm64.{c,S} compilation, static W^X (zero mmap),
# minos <= 15.0, strict codesign, zero $HOME/ leaks, real GPTK 4 / CrossArch
# binary opcode verification, live hooking of all 4 guards, fail-closed rejection,
# opt-out switches, and non-game process silence.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
src_c="$root/kit/tools/mw4-runtime-arm64.c"
src_s="$root/kit/tools/mw4-runtime-arm64.S"
src_m="$root/kit/tools/mw4-direct-scanout-arm64.m"
overlay="$root/kit/payload/bo7/crossarch-overlay.tar.xz"

[ -f "$src_c" ] && [ -f "$src_s" ] && [ -f "$src_m" ] || { echo "FAIL: missing mw4-runtime-arm64 sources" >&2; exit 1; }
if [ "$(uname -m)" != "arm64" ]; then
  echo "SKIP: mw4-runtime-arm64 requires Apple Silicon arm64"
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/sil-mw4-rt-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

dylib="$tmp/libmw4-runtime-arm64.dylib"

echo "==> 1. Build, sign, static W^X, minos, and privacy checks"
clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libmw4-runtime-arm64.dylib" \
  -framework AppKit -framework QuartzCore -framework Metal \
  -o "$dylib" "$src_c" "$src_s" "$src_m"
codesign -fs - "$dylib"
codesign --verify --strict "$dylib"
lipo -verify_arch arm64 "$dylib"

# Pure static W^X check: zero mmap / mprotect imports
if nm -u "$dylib" | grep -Eq ' (_mmap|_mprotect)$'; then
  echo "FAIL: libmw4-runtime-arm64.dylib must not import mmap/mprotect (pure static W^X required)" >&2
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
  echo "FAIL: build-machine HOME path leaked into libmw4-runtime-arm64.dylib" >&2
  exit 1
fi
echo "PASS: build, strict codesign, static W^X (zero mmap), minos <= 15.0, zero HOME leaks"

echo "==> 2. Verify real CrossArch overlay winemac.so & win32u.so exact signatures"
tar -xJf "$overlay" -C "$tmp" ./lib/wine/aarch64-unix/winemac.so ./lib/wine/aarch64-unix/win32u.so
/usr/bin/perl -e '
  use strict; use warnings;
  my ($wm, $w32) = @ARGV;

  # Check win32u.so _NtUserShowWindow 4-word prologue matches expected static W^X words
  my $nm32 = `nm -n "$w32"`;
  my ($sw_hex) = ($nm32 =~ /^([0-9a-f]+)\s+T\s+_NtUserShowWindow$/m)
    or die "FAIL: _NtUserShowWindow missing in overlay win32u.so\n";
  my $dis32 = `objdump -d --start-address=0x$sw_hex --stop-address=@{[sprintf("0x%x", hex($sw_hex)+16)]} "$w32"`;
  my @w32 = ($dis32 =~ /^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s/mg);
  my $got32 = join(" ", @w32);
  die "FAIL: win32u.so _NtUserShowWindow prologue drift: got=$got32\n"
    unless $got32 eq "a9bc5ff8 a90157f6 a9024ff4 a9037bfd";

  # Check winemac.so _macdrv_surface_flush AB-BA site + _release_win_data adrp+add
  my $nm_wm = `nm -n "$wm"`;
  my ($p_get) = ($nm_wm =~ /^([0-9a-f]+)\s+[Tt]\s+_get_win_data$/m) or die "FAIL: _get_win_data missing\n";
  my ($p_rel) = ($nm_wm =~ /^([0-9a-f]+)\s+[Tt]\s+_release_win_data$/m) or die "FAIL: _release_win_data missing\n";
  my ($p_hid) = ($nm_wm =~ /^([0-9a-f]+)\s+[Tt]\s+_macdrv_set_view_hidden$/m) or die "FAIL: _macdrv_set_view_hidden missing\n";
  my $dis_rel = `objdump -d --start-address=0x$p_rel --stop-address=@{[sprintf("0x%x", hex($p_rel)+12)]} "$wm"`;
  my @rel_w = ($dis_rel =~ /^\s*[0-9a-f]+:\s+([0-9a-f]{8})\s/mg);
  die "FAIL: _release_win_data adrp+add drift\n"
    unless @rel_w >= 3 && ((hex($rel_w[1]) & 0x9F00001F) == 0x90000000) && ((hex($rel_w[2]) & 0xFFC003FF) == 0x91000000);
  # Scan winemac.so __text dynamically (mirroring find_winemac_flush_site in mw4-runtime-arm64.c)
  my ($g_addr, $h_addr, $r_addr) = (hex($p_get), hex($p_hid), hex($p_rel));
  my $dis_all = `objdump -d "$wm"`;
  my @insns;
  while ($dis_all =~ /^\s*([0-9a-f]+):\s+([0-9a-f]{8})\s/mg) {
    push @insns, [hex($1), hex($2)];
  }
  my $sext26 = sub { my $v = $_[0] & 0x03FFFFFF; return ($v & 0x02000000) ? ($v - 0x04000000) : $v; };
  my $flush_site;
  for (my $i = 0; $i + 10 < @insns; $i++) {
    my ($addr, $w0) = @{$insns[$i]};
    next unless ($w0 & 0xFC000000) == 0x94000000;
    next unless $addr + $sext26->($w0) * 4 == $g_addr;
    next unless $insns[$i+1][1] == 0xb4000140 && $insns[$i+2][1] == 0xf9400808 && $insns[$i+3][1] == 0xb40000e8;
    my ($w7, $w10) = ($insns[$i+7][1], $insns[$i+10][1]);
    next unless ($w7 & 0xFC000000) == 0x94000000 && ($w10 & 0xFC000000) == 0x94000000;
    next unless $addr + 28 + $sext26->($w7) * 4 == $h_addr && $addr + 40 + $sext26->($w10) * 4 == $r_addr;
    $flush_site = sprintf("0x%x", $addr);
    last;
  }
  die "FAIL: winemac.so AB-BA flush site not found\n" unless defined $flush_site;
  print "PASS: crossarch-overlay winemac.so ($flush_site AB-BA site) & win32u.so (_NtUserShowWindow prologue) verified\n";
' "$tmp/lib/wine/aarch64-unix/winemac.so" "$tmp/lib/wine/aarch64-unix/win32u.so"

echo "==> 3. Build mock Wine modules (winemac.so, ntdll.so, libcrossarchitecture.so, win32u.so) + live harness"
# Mock winemac.so matching exact ARM64 instructions of Wine 12 winemac.so
cat > "$tmp/mock_winemac.c" <<'EOF'
#include <pthread.h>
#include <stdint.h>

pthread_mutex_t g_mock_win_data_mutex;
void *g_mock_win_data_buf[8];
int g_mock_hide_calls = 0;

__attribute__((constructor))
static void init_mock_wm_mutex(void) {
    pthread_mutexattr_t attr;
    pthread_mutexattr_init(&attr);
    pthread_mutexattr_settype(&attr, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&g_mock_win_data_mutex, &attr);
    pthread_mutexattr_destroy(&attr);
}

void *get_win_data(void *hwnd) {
    (void)hwnd;
    pthread_mutex_lock(&g_mock_win_data_mutex);
    return (void *)g_mock_win_data_buf;
}
void macdrv_set_view_hidden(void *view, int hidden) {
    if (view && hidden == 1) g_mock_hide_calls++;
}
/* Exact _release_win_data signature: cbz x0, +0x10; adrp x0, mutex; add x0, x0, off; b _pthread_mutex_unlock */
__asm__(
    ".text\n"
    ".p2align 4\n"
    ".globl _release_win_data\n"
    "_release_win_data:\n"
    "    cbz x0, 1f\n"
    "    adrp x0, _g_mock_win_data_mutex@PAGE\n"
    "    add  x0, x0, _g_mock_win_data_mutex@PAGEOFF\n"
    "    b    _pthread_mutex_unlock\n"
    "1:  ret\n"
    ".p2align 4\n"
    ".globl _mock_macdrv_surface_flush\n"
    "_mock_macdrv_surface_flush:\n"
    "    stp x29, x30, [sp, #-32]!\n"
    "    mov x29, sp\n"
    "    str x19, [sp, #16]\n"
    "    bl  _get_win_data\n"
    "    cbz x0, Ldone\n"
    "    ldr x8, [x0, #0x10]\n"
    "    cbz x8, Lrel\n"
    "    mov x19, x0\n"
    "    mov x0, x8\n"
    "    mov w1, #1\n"
    "    bl  _macdrv_set_view_hidden\n"
    "    mov x0, x19\n"
    "    str xzr, [x19, #0x10]\n"
    "Lrel:\n"
    "    bl  _release_win_data\n"
    "Ldone:\n"
    "    mov w0, #1\n"
    "    ldr x19, [sp, #16]\n"
    "    ldp x29, x30, [sp], #32\n"
    "    ret\n"
);
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/winemac.so" "$tmp/mock_winemac.c"
codesign -fs - "$tmp/winemac.so"

# Mock ntdll.so + libcrossarchitecture.so matching exact ARM64 SIGUSR1 guard instructions
cat > "$tmp/mock_ntdll.S" <<'EOF'
.text
.p2align 4
.globl _is_emulated_code
_is_emulated_code:
    mov w0, #1
    ret

.p2align 4
.globl _usr1_handler
_usr1_handler:
    sub sp, sp, #0x60
    nop
    nop
    nop
    stp x20, x19, [sp, #0x40]
    stp x29, x30, [sp, #0x50]
    add x29, sp, #0x50
    bl  _restore_context
    ldp x29, x30, [sp, #0x50]
    ldp x20, x19, [sp, #0x40]
    add sp, sp, #0x60
    ret

.p2align 4
.globl _restore_context
_restore_context:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    nop
    nop
    nop
    nop
    nop
    /* Exact +0x1c site (4 words): ldr x0,[x1,#0x108]; bl _is_emulated_code; ldr x8,[x21,#0x100]; cbz w0, .Ldirect */
    ldr x0, [x1, #0x108]
    bl  _is_emulated_code
    ldr x8, [x21, #0x100]
    cbz w0, Ldirect
    mov w0, #0xEE
    ldp x29, x30, [sp], #32
    ret
Ldirect:
    mov w0, #0xDD
    ldp x29, x30, [sp], #32
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/ntdll.so" "$tmp/mock_ntdll.S"
codesign -fs - "$tmp/ntdll.so"

cat > "$tmp/mock_libca.S" <<'EOF'
.text
.p2align 4
.globl _mock_libca_park
_mock_libca_park:
    stp x29, x30, [sp, #-32]!
    mov x29, sp
    /* Exact 4-word libcrossarchitecture.so pattern: blr x8; ldr x8,[x21,#0x1788]; cbz x8,1f; strb w24,[x8] */
    blr x8
    ldr x8, [x21, #0x1788]
    cbz x8, 1f
    strb w24, [x8]
1:
    ldp x29, x30, [sp], #32
    ret
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/libcrossarchitecture.so" "$tmp/mock_libca.S"
codesign -fs - "$tmp/libcrossarchitecture.so"

# Mock win32u.so matching exact ARM64 _NtUserShowWindow 4-word prologue
cat > "$tmp/mock_win32u.c" <<'EOF'
#include <stdint.h>
#include <string.h>

typedef struct {
    uint16_t Length;
    uint16_t MaximumLength;
    uint32_t pad;
    uint16_t *Buffer;
} WinUnicodeString;

uint32_t g_mock_post_msg_calls = 0;
uint32_t g_mock_post_msg_id    = 0;
uintptr_t g_mock_post_msg_wp   = 0;
uint32_t g_mock_set_fg_calls   = 0;
const char *g_mock_next_class  = "#32770";
const char *g_mock_next_title  = "Run in Safe Mode?";

int NtUserInternalGetWindowText(void *hwnd, uint16_t *buf, int maxc) {
    (void)hwnd;
    int i = 0;
    for (; g_mock_next_title[i] && i < maxc; i++) buf[i] = (uint8_t)g_mock_next_title[i];
    return i;
}
int NtUserGetClassName(void *hwnd, int real, WinUnicodeString *name) {
    (void)hwnd; (void)real;
    int maxc = (int)(name->MaximumLength / 2);
    int i = 0;
    for (; g_mock_next_class[i] && i < maxc; i++) name->Buffer[i] = (uint8_t)g_mock_next_class[i];
    name->Length = (uint16_t)(i * 2);
    return i;
}
int NtUserPostMessage(void *hwnd, uint32_t msg, uintptr_t wp, intptr_t lp) {
    (void)hwnd; (void)lp;
    g_mock_post_msg_calls++;
    g_mock_post_msg_id = msg;
    g_mock_post_msg_wp = wp;
    return 1;
}
int NtUserSetForegroundWindow(void *hwnd) {
    (void)hwnd;
    g_mock_set_fg_calls++;
    return 1;
}
__asm__(
    ".text\n"
    ".p2align 4\n"
    ".globl _NtUserShowWindow\n"
    "_NtUserShowWindow:\n"
    "    stp x24, x23, [sp, #-0x40]!\n"
    "    stp x22, x21, [sp, #0x10]\n"
    "    stp x20, x19, [sp, #0x20]\n"
    "    stp x29, x30, [sp, #0x30]\n"
    "    add x29, sp, #0x30\n"
    "    mov w0, #42\n"
    "    ldp x29, x30, [sp, #0x30]\n"
    "    ldp x20, x19, [sp, #0x20]\n"
    "    ldp x22, x21, [sp, #0x10]\n"
    "    ldp x24, x23, [sp], #0x40\n"
    "    ret\n"
);
EOF
clang -O2 -dynamiclib -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/win32u.so" "$tmp/mock_win32u.c"
codesign -fs - "$tmp/win32u.so"

# Main test binary (allowlisted leaf name: mw4-runtime-test)
cat > "$tmp/mw4-runtime-test.c" <<'EOF'
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef void *(*fn_IRCompilerCreate)(void);
typedef void  (*fn_IRCompilerSetCompatibilityFlags)(void *, uint64_t);
typedef void  (*fn_IRCompilerSetBool)(void *, uint8_t);
typedef void  (*fn_IRCompilerDestroy)(void *);
typedef void  (*fn_apply_c)(void *, uint32_t);
typedef int   (*fn_verify4)(const uint32_t[4], const uint32_t[4]);
typedef int   (*fn_verify2)(const uint32_t[2], const uint32_t[2]);
typedef int   (*fn_verify_ct)(const uint32_t[11]);
typedef int   (*fn_verify_rm)(const uint32_t[20]);
typedef int   (*fn_reactive_mode)(void);
typedef int   (*fn_show_win)(void *, int);
typedef int   (*fn_flush)(void *);

struct TrampObserved {
    uint64_t x0, x1, x2, x3, x4, x5, x6, x7, x8, x18;
    uint64_t saved_x26, saved_x25, saved_x24, saved_x23, saved_x22, saved_x21;
    uint64_t sp_delta;
    uint8_t  bc_byte;
    uint8_t  nan_byte;
    uint8_t  rsc_byte;
    uint8_t  coh_byte;
    uint8_t  uat_byte;
    uint8_t  ftu_byte;
    uint8_t  cm7_byte;
    uint8_t  cm8_byte;
    uint8_t  cm9_byte;
    uint8_t  cm10_byte;
    uint8_t  ffn_byte;
};
struct TrampObserved g_obs;
uint64_t g_saved_sp_before = 0;

extern uint64_t call_tramp_with_sentinels(void *tramp_addr, void *ir_compiler, uint64_t stage);
extern void mock_compile_resume(void);

__asm__(
    ".text\n"
    ".p2align 4\n"
    ".globl _call_tramp_with_sentinels\n"
    "_call_tramp_with_sentinels:\n"
    "    stp x29, x30, [sp, #-64]!\n"
    "    mov x29, sp\n"
    "    stp x21, x22, [sp, #16]\n"
    "    stp x23, x24, [sp, #32]\n"
    "    stp x25, x26, [sp, #48]\n"
    "    mov x17, x0\n"
    "    mov x4,  x2\n"
    "    mov x0,  #0x1111\n"
    "    mov x2,  #0x2222\n"
    "    mov x3,  #0x3333\n"
    "    mov x5,  #0x5555\n"
    "    mov x6,  #0x6666\n"
    "    mov x7,  #0x7777\n"
    "    mov x8,  #0x8888\n"
    "    mov x21, #0x2121\n"
    "    mov x22, #0x2222\n"
    "    mov x23, #0x2323\n"
    "    mov x24, #0x2424\n"
    "    mov x25, #0x2525\n"
    "    mov x26, #0x2626\n"
    "    adrp x9, _g_saved_sp_before@PAGE\n"
    "    mov  x10, sp\n"
    "    str  x10, [x9, _g_saved_sp_before@PAGEOFF]\n"
    "    blr  x17\n"
    "    ldp x25, x26, [sp, #48]\n"
    "    ldp x23, x24, [sp, #32]\n"
    "    ldp x21, x22, [sp, #16]\n"
    "    ldp x29, x30, [sp], #64\n"
    "    ret\n"
    ".p2align 4\n"
    ".globl _mock_compile_resume\n"
    "_mock_compile_resume:\n"
    "    adrp x9, _g_obs@PAGE\n"
    "    add  x9, x9, _g_obs@PAGEOFF\n"
    "    stp  x0, x1, [x9, #0]\n"
    "    stp  x2, x3, [x9, #16]\n"
    "    stp  x4, x5, [x9, #32]\n"
    "    stp  x6, x7, [x9, #48]\n"
    "    stp  x8, x18, [x9, #64]\n"
    "    ldp  x10, x11, [sp, #0x50]\n"
    "    stp  x10, x11, [x9, #80]\n"
    "    ldp  x10, x11, [sp, #0x60]\n"
    "    stp  x10, x11, [x9, #96]\n"
    "    ldp  x10, x11, [sp, #0x70]\n"
    "    stp  x10, x11, [x9, #112]\n"
    "    adrp x12, _g_saved_sp_before@PAGE\n"
    "    ldr  x12, [x12, _g_saved_sp_before@PAGEOFF]\n"
    "    mov  x13, sp\n"
    "    sub  x12, x12, x13\n"
    "    str  x12, [x9, #128]\n"
    "    ldrb w14, [x1, #0x64]\n"
    "    strb w14, [x9, #136]\n"
    "    ldrb w14, [x1, #0x66]\n"
    "    strb w14, [x9, #137]\n"
    "    ldrb w14, [x1, #0x9c]\n"
    "    strb w14, [x9, #138]\n"
    "    ldrb w14, [x1, #0x9d]\n"
    "    strb w14, [x9, #139]\n"
    "    ldrb w14, [x1, #0x9e]\n"
    "    strb w14, [x9, #140]\n"
    "    ldrb w14, [x1, #0xa1]\n"
    "    strb w14, [x9, #141]\n"
    "    ldrb w14, [x1, #0x6a]\n"
    "    strb w14, [x9, #142]\n"
    "    ldrb w14, [x1, #0x6b]\n"
    "    strb w14, [x9, #143]\n"
    "    ldrb w14, [x1, #0x6c]\n"
    "    strb w14, [x9, #144]\n"
    "    ldrb w14, [x1, #0x6d]\n"
    "    strb w14, [x9, #145]\n"
    "    ldrb w14, [x1, #0x9b]\n"
    "    strb w14, [x9, #146]\n"
    "    add  sp, sp, #0xa0\n"
    "    mov  x0, #0xACED\n"
    "    ret\n"
);

struct HolderArgs {
    pthread_mutex_t *mtx;
    atomic_int locked;
    atomic_int release;
};
static void *mutex_holder_thread(void *p) {
    struct HolderArgs *a = (struct HolderArgs *)p;
    pthread_mutex_lock(a->mtx);
    atomic_store(&a->locked, 1);
    while (!atomic_load(&a->release)) {
        struct timespec ts = { 0, 1000000 };
        nanosleep(&ts, NULL);
    }
    pthread_mutex_unlock(a->mtx);
    return NULL;
}

static int fail(const char *m) { fprintf(stderr, "FAIL: %s\n", m); return 1; }

int main(int argc, char **argv) {
    if (argc < 3) return fail("usage: mw4-runtime-test <tmp_dir> <mode> [mask] [nan_mask]");
    const char *tdir = argv[1];
    const char *mode = argv[2];

    atomic_int *p_bc   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_stage_bc_patched");
    atomic_int *p_ir   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_verified");
    atomic_int *p_irn  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_nan_verified");
    atomic_int *p_irct = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_compat_tail_verified");
    atomic_int *p_iru  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_unaligned_verified");
    atomic_int *p_irs  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_sincos_verified");
    atomic_int *p_irf  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_ftu_verified");
    atomic_int *p_irc  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_coherent_verified");
    atomic_int *p_irff = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_ffn_verified");
    atomic_int *p_rmp  = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_reactive_patched");
    atomic_int *p_wm   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_wm_flush_patched");
    atomic_int *p_rc   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ntdll_rc_patched");
    atomic_int *p_sw   = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_show_win_patched");
    uint64_t   *p_res  = (uint64_t   *)dlsym(RTLD_DEFAULT, "g_mw4_rt_orig_compile_resume");
    uint32_t   *p_mask = (uint32_t   *)dlsym(RTLD_DEFAULT, "g_mw4_rt_stage_bc_mask");
    uint32_t   *p_cm   = (uint32_t   *)dlsym(RTLD_DEFAULT, "g_mw4_rt_compat_clear_mask");
    uint32_t   *p_cms  = (uint32_t   *)dlsym(RTLD_DEFAULT, "g_mw4_rt_compat_stage_mask");
    int        *p_uat  = (int        *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_unaligned_typed");
    int        *p_rsc  = (int        *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_reduce_sincos");
    int        *p_ftu  = (int        *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_float_to_unorm");
    int        *p_ffn  = (int        *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_flush_frag_nan");
    int        *p_coha = (int        *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_coherent_active");
    uint32_t   *p_cohm = (uint32_t   *)dlsym(RTLD_DEFAULT, "g_mw4_rt_ir_coherent_mask");
    int        *p_rmm  = (int        *)dlsym(RTLD_DEFAULT, "g_mw4_rt_reactive_mode");
    void       *p_tr   = dlsym(RTLD_DEFAULT, "mw4_rt_stage_bc_tramp");
    fn_verify4  ver4   = (fn_verify4)dlsym(RTLD_DEFAULT, "mw4_rt_verify_words4");
    fn_verify2  ver2   = (fn_verify2)dlsym(RTLD_DEFAULT, "mw4_rt_verify_words2");
    fn_verify_ct ver_ct = (fn_verify_ct)dlsym(RTLD_DEFAULT, "mw4_rt_verify_compat_tail");
    fn_verify_rm ver_rm = (fn_verify_rm)dlsym(RTLD_DEFAULT, "mw4_rt_verify_reactive_mode_body");
    if (!p_bc || !p_ir || !p_irct || !p_iru || !p_irs || !p_irf || !p_irc || !p_irff || !p_rmp ||
        !p_wm || !p_rc || !p_sw || !p_res || !p_mask || !p_cm || !p_cms ||
        !p_uat || !p_rsc || !p_ftu || !p_ffn || !p_coha || !p_cohm || !p_rmm ||
        !p_tr || !ver4 || !ver2 || !ver_ct || !ver_rm) {
        return fail("missing exported mw4-runtime symbols");
    }

    char path[1024];
    snprintf(path, sizeof(path), "%s/winemac.so", tdir);
    void *hwm = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    snprintf(path, sizeof(path), "%s/ntdll.so", tdir);
    void *hnt = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    snprintf(path, sizeof(path), "%s/libcrossarchitecture.so", tdir);
    void *hca = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    snprintf(path, sizeof(path), "%s/win32u.so", tdir);
    void *h32 = dlopen(path, RTLD_NOW | RTLD_GLOBAL);
    if (!hwm || !hnt || !hca || !h32) return fail("dlopen mock Wine modules failed");

    const char *home = getenv("HOME");
    int has_d3dm = 0;
    if (home) {
        snprintf(path, sizeof(path),
                 "%s/Library/Application Support/Siliconium/cache/gptk4/D3DMetal.framework/D3DMetal",
                 home);
        if (dlopen(path, RTLD_NOW | RTLD_GLOBAL) != NULL) has_d3dm = 1;
    }

    if (strcmp(mode, "unhooked") == 0) {
        if (atomic_load(p_bc) || atomic_load(p_rmp) || atomic_load(p_wm) || atomic_load(p_rc) || atomic_load(p_sw)) {
            return fail("expected all hooks inactive");
        }
        printf("PASS: all hooks inactive as expected\n");
        return 0;
    }

    if (strcmp(mode, "reactive_only") == 0) {
        if (atomic_load(p_bc)) return fail("expected stage_bc inactive in reactive_only mode");
        int want_rm = (argc >= 4) ? atoi(argv[3]) : -1;
        if (*p_rmm != want_rm) return fail("g_mw4_rt_reactive_mode mismatch");
        if (has_d3dm) {
            fn_reactive_mode fn_rm = (fn_reactive_mode)dlsym(RTLD_DEFAULT, "_ZN3ngx16reactiveMaskModeEv");
            if (!fn_rm) return fail("missing D3DMetal ngx::reactiveMaskMode symbol");
            if (want_rm >= 0) {
                if (atomic_load(p_rmp) != 1) return fail("ngx::reactiveMaskMode was not patched");
                int got_rm = fn_rm();
                if (got_rm != want_rm) {
                    fprintf(stderr, "FAIL: ngx::reactiveMaskMode returned %d want %d\n", got_rm, want_rm);
                    return 1;
                }
            } else {
                if (atomic_load(p_rmp) != 0) return fail("ngx::reactiveMaskMode unexpectedly patched when unset/invalid");
                int got_rm = fn_rm();
                if (got_rm != 0 && got_rm != 2) {
                    fprintf(stderr, "FAIL: default ngx::reactiveMaskMode returned unexpected %d\n", got_rm);
                    return 1;
                }
            }
        }
        printf("PASS: SIL_MTLFX_REACTIVE_MODE verified (d3dmetal_live=%d mode=%d patched=%d)\n",
               has_d3dm, want_rm, atomic_load(p_rmp));
        return 0;
    }

    if (strcmp(mode, "perftune0") == 0) {
        if (!atomic_load(p_sw)) return fail("expected show_win patched (auto-focus still ON)");
        fn_show_win sw = (fn_show_win)dlsym(h32, "NtUserShowWindow");
        uint32_t *p_pm = (uint32_t *)dlsym(h32, "g_mock_post_msg_calls");
        if (sw((void *)0x1234, 5) != 42) return fail("NtUserShowWindow return value corrupted");
        if (*p_pm != 0) return fail("MW4_PERF_TUNE=0 should NOT auto-dismiss #32770 dialog");
        printf("PASS: MW4_PERF_TUNE=0 disables #32770 auto-dismiss while preserving ShowWindow return\n");
        return 0;
    }

    if (strcmp(mode, "optout") == 0) {
        if (atomic_load(p_bc) || atomic_load(p_wm) || atomic_load(p_rc) || atomic_load(p_sw)) {
            return fail("individual opt-outs failed to suppress all 4 hooks");
        }
        printf("PASS: individual opt-outs suppress all 4 hooks cleanly\n");
        return 0;
    }

    /* Full mode */
    uint32_t want_mask = (argc >= 4) ? (uint32_t)strtoul(argv[3], NULL, 0) : 0x100U;
    int check_nan = (argc >= 5);
    uint32_t want_nan_mask = check_nan ? (uint32_t)strtoul(argv[4], NULL, 0) : 0x1FEU;

    /* 1-bit flip fail-closed check (4-word prologue & 2-word IR setters) */
    const uint32_t exp4[4] = { 0xd10283ffU, 0xa90567faU, 0xa9065ff8U, 0xa90757f6U };
    if (ver4(exp4, exp4) != 1) return fail("verify_words4 rejected identical words");
    for (int i = 0; i < 4; i++) {
        uint32_t bad[4];
        memcpy(bad, exp4, sizeof(bad));
        bad[i] ^= 1U;
        if (ver4(bad, exp4) != 0) return fail("verify_words4 accepted 1-bit-flipped word");
    }
    const uint32_t exp2[2] = { 0x39027801U, 0xd65f03c0U };
    if (ver2(exp2, exp2) != 1) return fail("verify_words2 rejected identical words");
    for (int i = 0; i < 2; i++) {
        uint32_t bad[2];
        memcpy(bad, exp2, sizeof(bad));
        bad[i] ^= 1U;
        if (ver2(bad, exp2) != 0) return fail("verify_words2 accepted 1-bit-flipped word");
    }
    const uint32_t exp_ct[11] = {
        0x53041028U, 0x3901a408U, 0x53071c28U, 0x3901a808U,
        0x53082028U, 0x3901ac08U, 0x53092428U, 0x3901b008U,
        0x530a2828U, 0x3901b408U, 0xd65f03c0U
    };
    if (ver_ct(exp_ct) != 1) return fail("verify_compat_tail rejected valid 11-word tail");
    for (int i = 0; i < 11; i++) {
        uint32_t bad[11];
        memcpy(bad, exp_ct, sizeof(bad));
        bad[i] ^= 1U;
        if (ver_ct(bad) != 0) return fail("verify_compat_tail accepted 1-bit-flipped word");
    }
    const uint32_t exp_rm[20] = {
        0xa9be4ff4U, 0xa9017bfdU, 0x90001328U, 0x911f2108U,
        0x38bfc108U, 0x90001333U, 0x360000a8U, 0xb947c260U,
        0xa9417bfdU, 0xa8c24ff4U, 0xd65f03c0U, 0x90001320U,
        0x911f2000U, 0x94039ed5U, 0x34ffff20U, 0x52834020U,
        0x97f92183U, 0x52800048U, 0x7100001fU, 0x1a9f1108U
    };
    if (ver_rm(exp_rm) != 1) return fail("verify_reactive_mode_body rejected valid D3DMetal body");
    static const int rm_fixed_idx[] = { 0, 1, 4, 6, 8, 9, 10, 15, 17, 18, 19 };
    for (size_t k = 0; k < sizeof(rm_fixed_idx) / sizeof(rm_fixed_idx[0]); k++) {
        uint32_t bad[20];
        memcpy(bad, exp_rm, sizeof(bad));
        bad[rm_fixed_idx[k]] ^= 1U;
        if (ver_rm(bad) != 0) return fail("verify_reactive_mode_body accepted 1-bit-flipped word");
    }

    /* Verify Hook 2 (winemac.so AB-BA guard) live execution */
    if (atomic_load(p_wm) != 1) return fail("Hook 2 (winemac.so AB-BA) did not patch");
    fn_flush do_flush = (fn_flush)dlsym(hwm, "mock_macdrv_surface_flush");
    void **wbuf = (void **)dlsym(hwm, "g_mock_win_data_buf");
    int *hide_calls = (int *)dlsym(hwm, "g_mock_hide_calls");
    pthread_mutex_t *wm_mtx = (pthread_mutex_t *)dlsym(hwm, "g_mock_win_data_mutex");
    wbuf[2] = (void *)0xBEEF; /* +0x10 = view */
    *hide_calls = 0;
    if (do_flush((void *)0x1) != 1 || *hide_calls != 1 || wbuf[2] != NULL) {
        return fail("Hook 2 (winemac.so) unlocked path failed");
    }
    /* Cross-thread contention on recursive win_data_mutex: trylock must return EBUSY and skip without deadlocking */
    struct HolderArgs hargs = { wm_mtx, 0, 0 };
    pthread_t htid;
    pthread_create(&htid, NULL, mutex_holder_thread, &hargs);
    while (!atomic_load(&hargs.locked)) {
        struct timespec ts = { 0, 1000000 };
        nanosleep(&ts, NULL);
    }
    wbuf[2] = (void *)0xCAFE;
    int rc_busy = do_flush((void *)0x1);
    atomic_store(&hargs.release, 1);
    pthread_join(htid, NULL);
    if (rc_busy != 1 || *hide_calls != 1 || wbuf[2] != (void *)0xCAFE) {
        return fail("Hook 2 (winemac.so) contended trylock did not avoid deadlock");
    }

    /* Verify Hook 3 (ntdll.so SIGUSR1 guard) patched */
    if (atomic_load(p_rc) != 1) return fail("Hook 3 (ntdll.so SIGUSR1) did not patch");

    /* Verify Hook 4 (win32u.so _NtUserShowWindow static W^X) live execution */
    if (atomic_load(p_sw) != 1) return fail("Hook 4 (win32u.so _NtUserShowWindow) did not patch");
    fn_show_win sw = (fn_show_win)dlsym(h32, "NtUserShowWindow");
    uint32_t *p_pm = (uint32_t *)dlsym(h32, "g_mock_post_msg_calls");
    uint32_t *p_pm_id = (uint32_t *)dlsym(h32, "g_mock_post_msg_id");
    uintptr_t *p_pm_wp = (uintptr_t *)dlsym(h32, "g_mock_post_msg_wp");
    uint32_t *p_fg = (uint32_t *)dlsym(h32, "g_mock_set_fg_calls");
    const char **p_cls = (const char **)dlsym(h32, "g_mock_next_class");
    const char **p_ttl = (const char **)dlsym(h32, "g_mock_next_title");
    /* 4a. #32770 "Run in Safe Mode?" -> IDNO */
    *p_cls = "#32770"; *p_ttl = "Run in Safe Mode?";
    if (sw((void *)0x1001, 5) != 42 || *p_pm != 1 || *p_pm_id != 0x0111U || *p_pm_wp != 7U) {
        return fail("Hook 4 Safe Mode #32770 dismiss failed");
    }
    /* 4b. ConsoleWindowClass (rex_sp conhost) -> must NOT focus */
    *p_cls = "ConsoleWindowClass"; *p_ttl = "Call of Duty";
    if (sw((void *)0x1002, 5) != 42 || *p_fg != 0) {
        return fail("Hook 4 incorrectly focused ConsoleWindowClass");
    }
    /* 4c. IW9 game window -> auto-focus */
    *p_cls = "IW9"; *p_ttl = "Call of Duty: Modern Warfare 4 SP";
    if (sw((void *)0x1003, 5) != 42 || *p_fg != 1) {
        return fail("Hook 4 failed to auto-focus MW4 game window");
    }

    /* Verify Hook 1 (D3DMetal + libmetalirconverter) when host GPTK 4 is present */
    if (has_d3dm) {
        if (atomic_load(p_ir) != 1 || atomic_load(p_bc) != 1) {
            return fail("Hook 1 (D3DMetal stage BC) did not patch live host D3DMetal");
        }
        if (*p_mask != want_mask) {
            fprintf(stderr, "FAIL: stage mask got=0x%03x want=0x%03x\n", *p_mask, want_mask);
            return 1;
        }
        if (check_nan && atomic_load(p_irn) != 1) {
            return fail("libmetalirconverter +0x66 SAMPLE_NAN verification failed");
        }
        if (atomic_load(p_irct) != 1 ||
            atomic_load(p_iru) != 1 || atomic_load(p_irs) != 1 ||
            atomic_load(p_irf) != 1 || atomic_load(p_irc) != 1 ||
            atomic_load(p_irff) != 1) {
            return fail("libmetalirconverter opt-in IR setter (+0x6a..+0x6d/+0x9b/+0x9c/+0x9d/+0x9e/+0xa1) verification failed");
        }
        fn_IRCompilerCreate ir_create = (fn_IRCompilerCreate)dlsym(RTLD_DEFAULT, "IRCompilerCreate");
        fn_IRCompilerSetCompatibilityFlags ir_compat =
            (fn_IRCompilerSetCompatibilityFlags)dlsym(RTLD_DEFAULT, "IRCompilerSetCompatibilityFlags");
        fn_IRCompilerSetBool ir_set_uat =
            (fn_IRCompilerSetBool)dlsym(RTLD_DEFAULT, "_Z38IRCompilerSupportUnAlignedTypedBuffersP10IRCompilerb");
        fn_IRCompilerSetBool ir_set_rsc =
            (fn_IRCompilerSetBool)dlsym(RTLD_DEFAULT, "_Z36IRCompilerReduceLargeSinCosArgumentsP10IRCompilerb");
        fn_IRCompilerSetBool ir_set_ftu =
            (fn_IRCompilerSetBool)dlsym(RTLD_DEFAULT, "_Z27IRCompilerPatchFloatToUnormP10IRCompilerb");
        fn_IRCompilerSetBool ir_set_coh =
            (fn_IRCompilerSetBool)dlsym(RTLD_DEFAULT, "_Z33IRCompilerSupportGloballyCoherentP10IRCompilerb");
        fn_IRCompilerSetBool ir_set_ffn =
            (fn_IRCompilerSetBool)dlsym(RTLD_DEFAULT, "_Z37IRCompilerFlushFragmentColorNanToZeroP10IRCompilerb");
        fn_IRCompilerDestroy ir_destroy = (fn_IRCompilerDestroy)dlsym(RTLD_DEFAULT, "IRCompilerDestroy");
        if (!ir_create || !ir_compat || !ir_destroy ||
            !ir_set_uat || !ir_set_rsc || !ir_set_ftu || !ir_set_coh || !ir_set_ffn) {
            return fail("missing libmetalirconverter IRCompiler setter symbols");
        }
        void *comp = ir_create();
        uint64_t saved_resume = *p_res;
        *p_res = (uint64_t)(uintptr_t)&mock_compile_resume;
        uint64_t x18_before = 0;
        __asm__ volatile("mov %0, x18" : "=r"(x18_before));

        int bc_untouched = (strcmp(mode, "ir_only") == 0);
        for (uint32_t st = 1; st <= 8; st++) {
            uint8_t exp_bc  = bc_untouched ? (uint8_t)(st & 1U) : (((want_mask >> st) & 1U) ? 1U : 0U);
            uint8_t exp_nan = ((want_nan_mask >> st) & 1U) ? 1U : 0U;
            /* Seed each opt-in byte with an alternating/opposite sentinel so we prove:
             * - active knobs force the exact requested value;
             * - unset knobs leave the byte 100% untouched. */
            uint8_t init_uat = (*p_uat >= 0) ? (uint8_t)(!*p_uat) : (uint8_t)(st & 1U);
            uint8_t init_rsc = (*p_rsc >= 0) ? (uint8_t)(!*p_rsc) : (uint8_t)((st + 1U) & 1U);
            uint8_t init_ftu = (*p_ftu >= 0) ? (uint8_t)(!*p_ftu) : (uint8_t)(st & 1U);
            uint8_t init_ffn = (*p_ffn >= 0) ? (uint8_t)(!*p_ffn) : (uint8_t)((st + 1U) & 1U);
            uint8_t want_coh = (*p_coha) ? (((*p_cohm >> st) & 1U) ? 1U : 0U) : (uint8_t)((st + 1U) & 1U);
            uint8_t init_coh = (*p_coha) ? (uint8_t)(!want_coh) : want_coh;
            uint8_t exp_uat  = (*p_uat >= 0) ? (uint8_t)(*p_uat) : init_uat;
            uint8_t exp_rsc  = (*p_rsc >= 0) ? (uint8_t)(*p_rsc) : init_rsc;
            uint8_t exp_ftu  = (*p_ftu >= 0) ? (uint8_t)(*p_ftu) : init_ftu;
            uint8_t exp_ffn  = (*p_ffn >= 0) ? (uint8_t)(*p_ffn) : init_ffn;

            uint64_t init_flags = (bc_untouched ? (uint64_t)exp_bc : (exp_bc ? 0ULL : 1ULL)) |
                                  (check_nan ? (exp_nan ? 0ULL : (1ULL << 5)) : (1ULL << 5)) |
                                  0x780ULL; /* seed compat bits 7..10 = 1 */
            ir_compat(comp, init_flags);
            ir_set_uat(comp, init_uat);
            ir_set_rsc(comp, init_rsc);
            ir_set_ftu(comp, init_ftu);
            ir_set_coh(comp, init_coh);
            ir_set_ffn(comp, init_ffn);
            memset(&g_obs, 0, sizeof(g_obs));
            uint64_t r = call_tramp_with_sentinels(p_tr, comp, st);
            if (r != 0xACEDULL) return fail("Hook 1 trampoline return mismatch");
            if (g_obs.x0 != 0x1111 || g_obs.x1 != (uint64_t)(uintptr_t)comp ||
                g_obs.x2 != 0x2222 || g_obs.x3 != 0x3333 || g_obs.x4 != st ||
                g_obs.x5 != 0x5555 || g_obs.x6 != 0x6666 || g_obs.x7 != 0x7777 ||
                g_obs.x8 != 0x8888 || g_obs.x18 != x18_before ||
                g_obs.sp_delta != 0xa0ULL || g_obs.bc_byte != exp_bc) {
                fprintf(stderr, "FAIL: Hook 1 trampoline mismatch at stage=%u (bc=%u want=%u)\n",
                        st, g_obs.bc_byte, exp_bc);
                return 1;
            }
            if (check_nan && g_obs.nan_byte != exp_nan) {
                fprintf(stderr, "FAIL: Hook 1 sample-nan mismatch at stage=%u (got=%u want=%u)\n",
                        st, g_obs.nan_byte, exp_nan);
                return 1;
            }
            if (g_obs.uat_byte != exp_uat || g_obs.rsc_byte != exp_rsc ||
                g_obs.ftu_byte != exp_ftu || g_obs.coh_byte != want_coh ||
                g_obs.ffn_byte != exp_ffn) {
                fprintf(stderr,
                        "FAIL: Hook 1 opt-in IR mismatch at stage=%u (uat=%u/%u rsc=%u/%u ftu=%u/%u coh=%u/%u ffn=%u/%u)\n",
                        st, g_obs.uat_byte, exp_uat, g_obs.rsc_byte, exp_rsc,
                        g_obs.ftu_byte, exp_ftu, g_obs.coh_byte, want_coh,
                        g_obs.ffn_byte, exp_ffn);
                return 1;
            }
            int cm_applies = (*p_cm != 0U) && (((*p_cms >> st) & 1U) != 0U);
            uint8_t exp_cm7  = (cm_applies && (*p_cm & 0x080U)) ? 0U : 1U;
            uint8_t exp_cm8  = (cm_applies && (*p_cm & 0x100U)) ? 0U : 1U;
            uint8_t exp_cm9  = (cm_applies && (*p_cm & 0x200U)) ? 0U : 1U;
            uint8_t exp_cm10 = (cm_applies && (*p_cm & 0x400U)) ? 0U : 1U;
            if (g_obs.cm7_byte != exp_cm7 || g_obs.cm8_byte != exp_cm8 ||
                g_obs.cm9_byte != exp_cm9 || g_obs.cm10_byte != exp_cm10) {
                fprintf(stderr,
                        "FAIL: Hook 1 compat-clear mismatch at stage=%u cm=0x%x cms=0x%03x (got %u,%u,%u,%u want %u,%u,%u,%u)\n",
                        st, *p_cm, *p_cms,
                        g_obs.cm7_byte, g_obs.cm8_byte, g_obs.cm9_byte, g_obs.cm10_byte,
                        exp_cm7, exp_cm8, exp_cm9, exp_cm10);
                return 1;
            }
        }
        *p_res = saved_resume;
        ir_destroy(comp);

        /* Verify SIL_MTLFX_REACTIVE_MODE state in full mode (untouched when unset, exact return when 0/1/2) */
        fn_reactive_mode fn_rm = (fn_reactive_mode)dlsym(RTLD_DEFAULT, "_ZN3ngx16reactiveMaskModeEv");
        if (!fn_rm) return fail("missing D3DMetal ngx::reactiveMaskMode symbol");
        if (*p_rmm >= 0) {
            if (atomic_load(p_rmp) != 1 || fn_rm() != *p_rmm) {
                return fail("SIL_MTLFX_REACTIVE_MODE override mismatch in full mode");
            }
        } else {
            if (atomic_load(p_rmp) != 0) return fail("ngx::reactiveMaskMode patched when SIL_MTLFX_REACTIVE_MODE unset");
            int def_rm = fn_rm();
            if (def_rm != 0 && def_rm != 2) return fail("untouched ngx::reactiveMaskMode returned unexpected value");
        }
    }

    printf("PASS: all 4 mw4-runtime-arm64 hooks verified (d3dmetal_live=%d mask=0x%03x nan_test=%d)\n",
           has_d3dm, want_mask, check_nan);
    return 0;
}
EOF

clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/mw4-runtime-test" "$tmp/mw4-runtime-test.c"
codesign -fs - "$tmp/mw4-runtime-test"

echo "==> 4. Live execution across default (0x100), custom masks, opt-outs, and non-game silence"
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_BC_STAGE_MASK=0x104 "$tmp/mw4-runtime-test" "$tmp" full 0x104
DYLD_INSERT_LIBRARIES="$dylib" SIL_BC_STAGE_MASK=compute SIL_SAMPLE_NAN_STAGE_MASK=fragment "$tmp/mw4-runtime-test" "$tmp" full 0x100 0x004
DYLD_INSERT_LIBRARIES="$dylib" SIL_BC_STAGE_MASK=bogus_token "$tmp/mw4-runtime-test" "$tmp" full 0x1FE
# Opt-in IR A/B knobs (+0x9e, +0x9c, +0xa1, +0x9d): individual, combined, and with MW4_STAGE_BC=0 / D3DM_BOUNDS_CHECK=0
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_UNALIGNED_TYPED=0 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_REDUCE_SINCOS=0 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_FLOAT_TO_UNORM=0 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COHERENT_MASK=0x100 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_UNALIGNED_TYPED=0 SIL_IR_REDUCE_SINCOS=0 SIL_IR_FLOAT_TO_UNORM=0 SIL_IR_COHERENT_MASK=0x100 \
  "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 SIL_IR_UNALIGNED_TYPED=0 "$tmp/mw4-runtime-test" "$tmp" ir_only 0x100
DYLD_INSERT_LIBRARIES="$dylib" D3DM_BOUNDS_CHECK=0 SIL_IR_REDUCE_SINCOS=0 "$tmp/mw4-runtime-test" "$tmp" ir_only 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_UNALIGNED_TYPED=bogus SIL_IR_REDUCE_SINCOS=auto "$tmp/mw4-runtime-test" "$tmp" full 0x100
# Opt-in SIL_IR_FLUSH_FRAG_NAN=0|1 via exported IRCompilerFlushFragmentColorNanToZero (must stay armed when SIL_STAGE_BC=0 / MW4_STAGE_BC=0 / D3DM_BOUNDS_CHECK=0)
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_FLUSH_FRAG_NAN=0 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_FLUSH_FRAG_NAN=1 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_STAGE_BC=0 SIL_IR_FLUSH_FRAG_NAN=1 "$tmp/mw4-runtime-test" "$tmp" ir_only 0x100
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 SIL_IR_FLUSH_FRAG_NAN=0 "$tmp/mw4-runtime-test" "$tmp" ir_only 0x100
DYLD_INSERT_LIBRARIES="$dylib" D3DM_BOUNDS_CHECK=0 SIL_IR_FLUSH_FRAG_NAN=1 "$tmp/mw4-runtime-test" "$tmp" ir_only 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_FLUSH_FRAG_NAN=bogus "$tmp/mw4-runtime-test" "$tmp" full 0x100
# Opt-in CompatibilityFlags bit-clear knobs (+0x6a..+0x6d: bit 9=0x200 nnan|ninf, bit 10=0x400 Apple7/8 compute barriers)
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COMPAT_CLEAR_MASK=0x200 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COMPAT_CLEAR_MASK=0x400 SIL_IR_COMPAT_STAGE_MASK=cs "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COMPAT_CLEAR_MASK=0x600 SIL_IR_COMPAT_STAGE_MASK=graphics "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COMPAT_CLEAR_MASK=0x780 SIL_IR_COMPAT_STAGE_MASK=fs "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 SIL_IR_COMPAT_CLEAR_MASK=0x200 "$tmp/mw4-runtime-test" "$tmp" ir_only 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COMPAT_CLEAR_MASK=bogus "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_IR_COMPAT_CLEAR_MASK=-1 "$tmp/mw4-runtime-test" "$tmp" full 0x100
# Opt-in MetalFX reactive-mask override (SIL_MTLFX_REACTIVE_MODE=0|1|2; untouched when unset/invalid/guarded-off)
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTLFX_REACTIVE_MODE=0 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTLFX_REACTIVE_MODE=1 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" SIL_MTLFX_REACTIVE_MODE=2 "$tmp/mw4-runtime-test" "$tmp" full 0x100
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 SIL_MTLFX_REACTIVE_MODE=0 "$tmp/mw4-runtime-test" "$tmp" reactive_only 0
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 SIL_MTLFX_REACTIVE_MODE=3 "$tmp/mw4-runtime-test" "$tmp" reactive_only -1
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 SIL_MTLFX_REACTIVE_MODE=auto "$tmp/mw4-runtime-test" "$tmp" reactive_only -1
DYLD_INSERT_LIBRARIES="$dylib" MW4_RUNTIME_GUARD=0 SIL_MTLFX_REACTIVE_MODE=0 "$tmp/mw4-runtime-test" "$tmp" unhooked
DYLD_INSERT_LIBRARIES="$dylib" MW4_PERF_TUNE=0 "$tmp/mw4-runtime-test" "$tmp" perftune0
DYLD_INSERT_LIBRARIES="$dylib" MW4_RUNTIME_GUARD=0 "$tmp/mw4-runtime-test" "$tmp" unhooked
DYLD_INSERT_LIBRARIES="$dylib" MW4_RUNTIME_ARM64=0 "$tmp/mw4-runtime-test" "$tmp" unhooked
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 MW4_SURFACE_FLUSH_GUARD=0 MW4_SIGUSR1_GUARD=0 MW4_DIALOG_GUARD=0 MW4_AUTO_FOCUS=0 MW4_DIRECT_SCANOUT=0 \
  "$tmp/mw4-runtime-test" "$tmp" optout

# Coexistence test alongside libdx12-reflex-sleep-arm64.dylib in DYLD_INSERT_LIBRARIES
reflex_dylib="$root/kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
if [ -f "$reflex_dylib" ]; then
  DYLD_INSERT_LIBRARIES="$reflex_dylib:$dylib" SIL_REFLEX_EXE="mw4-runtime-test" \
    "$tmp/mw4-runtime-test" "$tmp" full 0x100
  echo "PASS: libmw4-runtime-arm64.dylib coexists cleanly with libdx12-reflex-sleep-arm64.dylib"
fi

echo "==> 5. Direct Scanout guard (SDR 90/94->80, sRGB 81 preserved, HDR restore, opt-outs, non-game silence)"
cat > "$tmp/mw4-ds-probe.m" <<'EOF'
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <stdatomic.h>
#import <stdio.h>
#import <string.h>

int main(int argc, char **argv)
{
    int expect_armed = (argc > 1 && strcmp(argv[1], "armed") == 0);
    int expect_bgra8 = (argc > 2 && strcmp(argv[2], "bgra8") == 0);

    atomic_int *p_armed = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_direct_scanout_armed");
    if (!p_armed) {
        fprintf(stderr, "FAIL: missing g_mw4_rt_direct_scanout_armed\n");
        return 1;
    }
    int got_armed = atomic_load(p_armed);
    if (got_armed != expect_armed) {
        fprintf(stderr, "FAIL: direct_scanout_armed=%d want=%d\n", got_armed, expect_armed);
        return 1;
    }

    CAMetalLayer *layer = [CAMetalLayer layer];
    layer.wantsExtendedDynamicRangeContent = NO;
    layer.pixelFormat = MTLPixelFormatRGB10A2Unorm; /* 90 */
    MTLPixelFormat sdr90 = layer.pixelFormat;

    /* Toggling HDR on must restore requested 90, and turning HDR off re-promotes to 80 */
    layer.wantsExtendedDynamicRangeContent = YES;
    MTLPixelFormat hdr90 = layer.pixelFormat;
    layer.wantsExtendedDynamicRangeContent = NO;
    MTLPixelFormat sdr90_again = layer.pixelFormat;

    layer.pixelFormat = MTLPixelFormatBGR10A2Unorm; /* 94 */
    MTLPixelFormat sdr94 = layer.pixelFormat;
    layer.pixelFormat = MTLPixelFormatBGRA8Unorm_sRGB; /* 81 */
    MTLPixelFormat sdr81 = layer.pixelFormat;
    layer.pixelFormat = MTLPixelFormatRGBA16Float; /* 115 */
    MTLPixelFormat f16 = layer.pixelFormat;

    MTLPixelFormat want90 = expect_bgra8 ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatRGB10A2Unorm;
    MTLPixelFormat want94 = expect_bgra8 ? MTLPixelFormatBGRA8Unorm : MTLPixelFormatBGR10A2Unorm;
    MTLPixelFormat want81 = MTLPixelFormatBGRA8Unorm_sRGB; /* Never downgrade _sRGB (81): preserves Metal ROP gamma */

    if (sdr90 != want90 || hdr90 != MTLPixelFormatRGB10A2Unorm || sdr90_again != want90 ||
        sdr94 != want94 || sdr81 != want81 || f16 != MTLPixelFormatRGBA16Float) {
        fprintf(stderr, "FAIL: pf mismatch sdr90=%lu hdr90=%lu again=%lu sdr94=%lu sdr81=%lu f16=%lu\n",
                (unsigned long)sdr90, (unsigned long)hdr90, (unsigned long)sdr90_again,
                (unsigned long)sdr94, (unsigned long)sdr81, (unsigned long)f16);
        return 1;
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework QuartzCore -framework Metal -o "$tmp/sp26-cod.exe" "$tmp/mw4-ds-probe.m"
codesign -fs - "$tmp/sp26-cod.exe"
cp "$tmp/sp26-cod.exe" "$tmp/ds-wineserver"
mv "$tmp/ds-wineserver" "$tmp/wineserver-ds"
codesign -fs - "$tmp/wineserver-ds"

# Default ON in sp26-cod.exe: armed=1, bgra8=1 (90/94 -> 80, sRGB 81 preserved, HDR restores 90, 115 untouched)
DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 MW4_SURFACE_FLUSH_GUARD=0 MW4_SIGUSR1_GUARD=0 MW4_DIALOG_GUARD=0 MW4_AUTO_FOCUS=0 \
  "$tmp/sp26-cod.exe" armed bgra8
# MW4_DIRECT_SCANOUT_BGRA8=0: armed=1, pixelFormat stays 90/94/81
DYLD_INSERT_LIBRARIES="$dylib" MW4_DIRECT_SCANOUT_BGRA8=0 MW4_STAGE_BC=0 MW4_SURFACE_FLUSH_GUARD=0 MW4_SIGUSR1_GUARD=0 MW4_DIALOG_GUARD=0 MW4_AUTO_FOCUS=0 \
  "$tmp/sp26-cod.exe" armed pass
# MW4_DIRECT_SCANOUT=0: armed=0, pixelFormat stays 90/94/81
ds_off_err=$(DYLD_INSERT_LIBRARIES="$dylib" MW4_DIRECT_SCANOUT=0 MW4_STAGE_BC=0 MW4_SURFACE_FLUSH_GUARD=0 MW4_SIGUSR1_GUARD=0 MW4_DIALOG_GUARD=0 MW4_AUTO_FOCUS=0 \
  "$tmp/sp26-cod.exe" off pass 2>&1)
[ -z "$ds_off_err" ] || { echo "FAIL: MW4_DIRECT_SCANOUT=0 emitted stderr: $ds_off_err" >&2; exit 1; }
# MW4_RUNTIME_GUARD=0: master kill switch suppresses Direct Scanout too (0 bytes stderr)
rg_off_err=$(DYLD_INSERT_LIBRARIES="$dylib" MW4_RUNTIME_GUARD=0 "$tmp/sp26-cod.exe" off pass 2>&1)
[ -z "$rg_off_err" ] || { echo "FAIL: MW4_RUNTIME_GUARD=0 emitted stderr: $rg_off_err" >&2; exit 1; }
# Non-game process silence + unhooked CAMetalLayer
ds_ng_err=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/wineserver-ds" off pass 2>&1)
[ -z "$ds_ng_err" ] || { echo "FAIL: non-game wineserver-ds emitted stderr: $ds_ng_err" >&2; exit 1; }
echo "PASS: Direct Scanout guard (SDR 90/94->80, sRGB 81 preserved, HDR restore, opt-outs, non-game 0-byte silence)"

# Non-game process silence check
cp "$tmp/mw4-runtime-test" "$tmp/wineserver"
codesign -fs - "$tmp/wineserver"
err_out=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/wineserver" "$tmp" unhooked 2>&1 >/dev/null || true)
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/wineserver" "$tmp" unhooked
if [ -n "$err_out" ]; then
  echo "FAIL: non-game wineserver produced stderr output: $err_out" >&2
  exit 1
fi
echo "PASS: non-game wineserver is completely silent (0 bytes stderr) and unhooked"

echo "==> 6. CrossArch winemac.so DISPLAYS_CHANGED dedup + conhost.exe Accessory swizzle (libmw4-runtime-arm64.dylib)"
cat > "$tmp/mock_mw4_wm_cmdtab.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <stdint.h>

int g_mw4_mock_send_displays = 0;
int g_mw4_mock_did_become_active = 0;
int g_mw4_mock_transform_fg = 0;
int g_mw4_mock_try_activate = 0;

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
    if (self) { latentDisplayModes = [[NSMutableDictionary alloc] init]; }
    return self;
}
- (void)sendDisplaysChanged:(BOOL)activating {
    (void)activating;
    g_mw4_mock_send_displays++;
}
- (void)applicationDidBecomeActive:(NSNotification *)note {
    (void)note;
    g_mw4_mock_did_become_active++;
    [latentDisplayModes removeAllObjects];
    [self sendDisplaysChanged:YES];
}
- (void)cgDisplay:(uint32_t)display wasReconfiguredWithFlags:(uint32_t)flags {
    (void)display; (void)flags;
    [self sendDisplaysChanged:NO];
}
- (void)transformProcessToForeground:(BOOL)activateIfTransformed {
    g_mw4_mock_transform_fg++;
    if (NSApp) { [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular]; }
    if (activateIfTransformed) { [self tryToActivateIgnoringOtherApps:YES]; }
}
- (void)tryToActivateIgnoringOtherApps:(BOOL)ignore {
    (void)ignore;
    g_mw4_mock_try_activate++;
}
@end
EOF
mkdir -p "$tmp/wm-cmdtab"
clang -O2 -Wall -Wextra -Werror -fobjc-arc -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -install_name "@rpath/winemac.so" \
  -o "$tmp/wm-cmdtab/winemac.so" "$tmp/mock_mw4_wm_cmdtab.m"
codesign -fs - "$tmp/wm-cmdtab/winemac.so" >/dev/null 2>&1

cat > "$tmp/probe_mw4_wm_cmdtab.m" <<'EOF'
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>

static NSApplicationActivationPolicy g_pol = NSApplicationActivationPolicyProhibited;
static NSApplicationActivationPolicy sim_pol(id self, SEL _cmd) { (void)self; (void)_cmd; return g_pol; }
static BOOL sim_set_pol(id self, SEL _cmd, NSApplicationActivationPolicy p) { (void)self; (void)_cmd; g_pol = p; return YES; }

int main(void) {
    @autoreleasepool {
        const char *wm_path = getenv("TEST_MW4_WM");
        const char *mode = getenv("TEST_MW4_WM_MODE");
        if (!wm_path || !mode) return 2;

        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(activationPolicy)), (IMP)sim_pol);
        method_setImplementation(class_getInstanceMethod([NSApplication class], @selector(setActivationPolicy:)), (IMP)sim_set_pol);
        [NSApplication sharedApplication];

        void *h = dlopen(wm_path, RTLD_NOW | RTLD_GLOBAL);
        if (!h) return 3;
        [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationWillFinishLaunchingNotification object:NSApp];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];

        Class cls = objc_getClass("WineApplicationController");
        if (!cls) return 4;
        id ctrl = [[cls alloc] init];
        int *p_send = (int *)dlsym(h, "g_mw4_mock_send_displays");
        int *p_act  = (int *)dlsym(h, "g_mw4_mock_did_become_active");
        int *p_tf   = (int *)dlsym(h, "g_mw4_mock_transform_fg");
        int *p_try  = (int *)dlsym(h, "g_mw4_mock_try_activate");
        if (!p_send || !p_act || !p_tf || !p_try) return 5;

        if (strcmp(mode, "dedup") == 0) {
            for (int i = 0; i < 4; i++) {
                ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel_registerName("applicationDidBecomeActive:"), nil);
                ((void (*)(id, SEL, uint32_t, uint32_t))objc_msgSend)(
                    ctrl, sel_registerName("cgDisplay:wasReconfiguredWithFlags:"), 1U, 0U);
            }
            int noop = *p_send;
            Ivar iv = class_getInstanceVariable(cls, "latentDisplayModes");
            NSMutableDictionary *latent = iv ? object_getIvar(ctrl, iv) : nil;
            if (latent) latent[@(1)] = @"mode";
            ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel_registerName("applicationDidBecomeActive:"), nil);
            int after_latent = *p_send;
            ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel_registerName("applicationDidBecomeActive:"), nil);
            int after_latent_noop = *p_send;
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sel_registerName("transformProcessToForeground:"), YES);
            printf("MW4_WM dedup noop=%d act=%d latent=%d latent_noop=%d tf=%d try=%d pol=%ld\n",
                   noop, *p_act, after_latent, after_latent_noop, *p_tf, *p_try, (long)g_pol);
        } else {
            atomic_int *p_ds = (atomic_int *)dlsym(RTLD_DEFAULT, "g_mw4_rt_direct_scanout_armed");
            int ds_armed = p_ds ? atomic_load(p_ds) : -1;
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sel_registerName("transformProcessToForeground:"), YES);
            ((void (*)(id, SEL, BOOL))objc_msgSend)(ctrl, sel_registerName("tryToActivateIgnoringOtherApps:"), YES);
            printf("MW4_WM console ds=%d tf=%d try=%d pol=%ld\n",
                   ds_armed, *p_tf, *p_try, (long)g_pol);
        }
    }
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
  -framework AppKit -o "$tmp/wm-cmdtab/sp26-cod.exe" "$tmp/probe_mw4_wm_cmdtab.m"
codesign -fs - "$tmp/wm-cmdtab/sp26-cod.exe" >/dev/null 2>&1
for cname in conhost.exe wineconsole.exe cmd.exe; do
  cp -f "$tmp/wm-cmdtab/sp26-cod.exe" "$tmp/wm-cmdtab/$cname"
  codesign -fs - "$tmp/wm-cmdtab/$cname" >/dev/null 2>&1
done

# Game process (sp26-cod.exe): dedup active, latent pass-through, opt-out works
out_m_dd=$(TEST_MW4_WM="$tmp/wm-cmdtab/winemac.so" TEST_MW4_WM_MODE=dedup \
  DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 MW4_SURFACE_FLUSH_GUARD=0 MW4_SIGUSR1_GUARD=0 MW4_DIALOG_GUARD=0 MW4_AUTO_FOCUS=0 \
  "$tmp/wm-cmdtab/sp26-cod.exe" 2>/dev/null)
printf '%s\n' "$out_m_dd" | grep -Fq 'MW4_WM dedup noop=0 act=6 latent=1 latent_noop=1 tf=1 try=1 pol=0' \
  || { echo "FAIL: mw4-runtime DISPLAYS_CHANGED dedup failed: $out_m_dd" >&2; exit 1; }

out_m_alw=$(TEST_MW4_WM="$tmp/wm-cmdtab/winemac.so" TEST_MW4_WM_MODE=dedup \
  SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1 \
  DYLD_INSERT_LIBRARIES="$dylib" MW4_STAGE_BC=0 MW4_SURFACE_FLUSH_GUARD=0 MW4_SIGUSR1_GUARD=0 MW4_DIALOG_GUARD=0 MW4_AUTO_FOCUS=0 \
  "$tmp/wm-cmdtab/sp26-cod.exe" 2>/dev/null)
printf '%s\n' "$out_m_alw" | grep -Fq 'MW4_WM dedup noop=8 act=6 latent=9 latent_noop=10 tf=1 try=1 pol=0' \
  || { echo "FAIL: mw4-runtime SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED=1 failed: $out_m_alw" >&2; exit 1; }

# Console helpers (conhost.exe, wineconsole.exe, cmd.exe): Accessory (1), ds=0, 0-byte stderr
for cname in conhost.exe wineconsole.exe cmd.exe; do
  out_m_c=$(TEST_MW4_WM="$tmp/wm-cmdtab/winemac.so" TEST_MW4_WM_MODE=console \
    DYLD_INSERT_LIBRARIES="$dylib" "$tmp/wm-cmdtab/$cname" 2>"$tmp/wm-cmdtab/c.err")
  printf '%s\n' "$out_m_c" | grep -Fq 'MW4_WM console ds=0 tf=0 try=0 pol=1' \
    || { echo "FAIL: mw4-runtime $cname Accessory failed: $out_m_c" >&2; exit 1; }
  [ ! -s "$tmp/wm-cmdtab/c.err" ] || { echo "FAIL: mw4-runtime $cname emitted stderr: $(cat "$tmp/wm-cmdtab/c.err")" >&2; exit 1; }
done

# Opt-out SIL_WINEMAC_REGULAR_CONHOST=1 restores Regular (0) policy
out_m_reg=$(TEST_MW4_WM="$tmp/wm-cmdtab/winemac.so" TEST_MW4_WM_MODE=console \
  SIL_WINEMAC_REGULAR_CONHOST=1 \
  DYLD_INSERT_LIBRARIES="$dylib" "$tmp/wm-cmdtab/conhost.exe" 2>"$tmp/wm-cmdtab/cr.err")
printf '%s\n' "$out_m_reg" | grep -Fq 'MW4_WM console ds=0 tf=1 try=2 pol=0' \
  || { echo "FAIL: mw4-runtime SIL_WINEMAC_REGULAR_CONHOST=1 failed: $out_m_reg" >&2; exit 1; }
[ ! -s "$tmp/wm-cmdtab/cr.err" ] || { echo "FAIL: mw4-runtime SIL_WINEMAC_REGULAR_CONHOST=1 emitted stderr" >&2; exit 1; }

# Also verify staged kit/payload/mw4/libmw4-runtime-arm64.dylib binary invariants (if present)
staged_mw4="$root/kit/payload/mw4/libmw4-runtime-arm64.dylib"
if [ -f "$staged_mw4" ]; then
  codesign --verify --strict "$staged_mw4"
  lipo -verify_arch arm64 "$staged_mw4"
  ! nm -u "$staged_mw4" | grep -Eq ' (_mmap|_mprotect)$'
  ! LC_ALL=C grep -aFq "$HOME/" "$staged_mw4"
  LC_ALL=C grep -aFq 'SIL_WINEMAC_ALWAYS_DISPLAYS_CHANGED' "$staged_mw4"
  LC_ALL=C grep -aFq 'SIL_WINEMAC_REGULAR_CONHOST' "$staged_mw4"
fi
echo "PASS: CrossArch winemac.so DISPLAYS_CHANGED dedup + conhost/wineconsole/cmd Accessory swizzle verified"
echo "ALL MW4 RUNTIME CHECKS PASSED"
