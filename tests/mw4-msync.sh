#!/bin/bash
# Verify libmw4-msync-vmmap.dylib KERN_NO_SPACE recovery and MW4 D3DMetal env defaults.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
kit=${KIT:-$root/kit}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Build and test the real ARM64 mach_vm_map interposer against macOS's kernel.
dylib="$tmp/libmw4-msync-vmmap.dylib"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -install_name "@rpath/libmw4-msync-vmmap.dylib" \
  -o "$dylib" "$root/kit/tools/mw4-msync-vmmap.c"
codesign -fs - "$dylib" 2>/dev/null

cat > "$tmp/probe.c" <<'C'
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    int expect_recover = (argc > 1 && argv[1][0] == '1');
    mach_vm_size_t sz = 16384;
    mach_vm_address_t src = 0;
    kern_return_t kr = mach_vm_allocate(mach_task_self(), &src, sz, VM_FLAGS_ANYWHERE);
    if (kr != KERN_SUCCESS) { fprintf(stderr, "alloc failed: %d\n", kr); return 2; }
    memory_object_size_t msz = sz;
    mach_port_t mem = MACH_PORT_NULL;
    kr = mach_make_memory_entry_64(mach_task_self(), &msz, src, VM_PROT_READ | VM_PROT_WRITE, &mem, MACH_PORT_NULL);
    if (kr != KERN_SUCCESS) { fprintf(stderr, "entry failed: %d\n", kr); return 3; }

    /* Case A: VM_FLAGS_ANYWHERE with uninitialized high stack garbage ("hid.") */
    mach_vm_address_t addr = 0x2e64696800000000ULL;
    kr = mach_vm_map(mach_task_self(), &addr, sz, 0, VM_FLAGS_ANYWHERE,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (expect_recover) {
        if (kr != KERN_SUCCESS || addr == 0) {
            fprintf(stderr, "expected recovery, got kr=%d addr=0x%llx\n", kr, (unsigned long long)addr);
            return 4;
        }
        mach_vm_deallocate(mach_task_self(), addr, sz);
    } else {
        if (kr != KERN_NO_SPACE) {
            fprintf(stderr, "expected KERN_NO_SPACE without interposer, got kr=%d\n", kr);
            return 5;
        }
    }

    /* Case A2: VM_FLAGS_ANYWHERE with wrap-around garbage hint (KERN_INVALID_ADDRESS / KERN_NO_SPACE) */
    mach_vm_address_t wrap = 0xfffffffffffff000ULL;
    kr = mach_vm_map(mach_task_self(), &wrap, sz, 0, VM_FLAGS_ANYWHERE,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (expect_recover) {
        if (kr != KERN_SUCCESS || wrap == 0) {
            fprintf(stderr, "expected wrap recovery, got kr=%d addr=0x%llx\n", kr, (unsigned long long)wrap);
            return 8;
        }
        mach_vm_deallocate(mach_task_self(), wrap, sz);
    } else if (kr == KERN_SUCCESS) {
        fprintf(stderr, "expected failure without interposer on wrap hint\n");
        return 9;
    }

    /* Case B: VM_FLAGS_FIXED must never be rewritten even with interposer loaded */
    mach_vm_address_t fixed = 0x2e64696800000000ULL;
    kr = mach_vm_map(mach_task_self(), &fixed, sz, 0, VM_FLAGS_FIXED,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (kr == KERN_SUCCESS) {
        fprintf(stderr, "VM_FLAGS_FIXED unexpectedly succeeded\n");
        return 6;
    }

    /* Case C: Normal zero-initialized VM_FLAGS_ANYWHERE always succeeds */
    mach_vm_address_t zero = 0;
    kr = mach_vm_map(mach_task_self(), &zero, sz, 0, VM_FLAGS_ANYWHERE,
                     mem, 0, FALSE, VM_PROT_READ | VM_PROT_WRITE,
                     VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    if (kr != KERN_SUCCESS || zero == 0) {
        fprintf(stderr, "zero-initialized call failed: kr=%d\n", kr);
        return 7;
    }
    mach_vm_deallocate(mach_task_self(), zero, sz);
    mach_port_deallocate(mach_task_self(), mem);
    mach_vm_deallocate(mach_task_self(), src, sz);
    return 0;
}
C
clang -O2 -Wall -Wextra -Werror -arch arm64 -mmacosx-version-min=15.0 -o "$tmp/probe" "$tmp/probe.c"
codesign -fs - "$tmp/probe" 2>/dev/null

"$tmp/probe" 0
MW4_MSYNC_LOG=1 DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe" 1 2>"$tmp/msync.err"
grep -q 'recovered mach_vm_map KERN_NO_SPACE (hint 0x2e64696800000000 ->' "$tmp/msync.err"
DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe" 1 2>"$tmp/msync-quiet.err"
test ! -s "$tmp/msync-quiet.err"
echo 'PASS libmw4-msync-vmmap.dylib recovers VM_FLAGS_ANYWHERE KERN_NO_SPACE and preserves VM_FLAGS_FIXED'

# Verify all four CrossArch Wine 12 launchers wire the msync interposer onto wineserver.
for launcher in "$kit/mw4.sh" "$kit/tools/iw8mod.sh" "$kit/mw19.sh" "$kit/bo7-kronos.sh"; do
  grep -q 'libmw4-msync-vmmap\.dylib' "$launcher" || { echo "FAIL: missing msync shim in $launcher" >&2; exit 1; }
done
echo 'PASS all CrossArch Wine 12 launchers wire libmw4-msync-vmmap.dylib onto wineserver'

# 2. Verify MW4 D3DMetal defaults, LLVM/AIR unset hygiene, cache isolation, and drawables.
sed -n '/^  export CX_ACTIVE_GRAPHICS_BACKEND=d3dmetal$/,/^  \[ -x "\$gpctl" \]/p' "$kit/mw4.sh" |
  sed '$d' > "$tmp/env.sh"
test -s "$tmp/env.sh"

run_env() {
  env -i PATH=/usr/bin:/bin "$@" /bin/bash -eu -c '
    mw4_ca_engine=/tmp/eng ca_mtl4="${MW4_D3DM_MTL4:-1}" ca_mfx="${MW4_METALFX:-1}"
    f() {
      . "'"$tmp/env.sh"'"
      printf "bc=%s draw=%s cache=%s air=%s re=%s hoist=%s\n" \
        "$D3DM_BOUNDS_CHECK" "$WINE_METAL_MAX_DRAWABLES" "$DIRHELPER_USER_DIR_SUFFIX" \
        "${AIR_DISCARD_FRAGMENT_NORETURN-<unset>}" \
        "${METALFE_EARLY_REASSOCIATE-<unset>}" \
        "${LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF-<unset>}"
    }
    f
  '
}

out=$(run_env)
test "$out" = "bc=1 draw=3 cache=io.siliconium.mw4.crossarch.mtl1.bc1 air=<unset> re=<unset> hoist=<unset>"

# Pre-existing ambient LLVM vars must be unset when MW4_* defaults to 0.
out=$(run_env AIR_DISCARD_FRAGMENT_NORETURN=1 METALFE_EARLY_REASSOCIATE=1 LLVM_AGX3_HOIST_THEN_ELSE_CODE_TO_IF=1)
test "$out" = "bc=1 draw=3 cache=io.siliconium.mw4.crossarch.mtl1.bc1 air=<unset> re=<unset> hoist=<unset>"

# Explicit opt-in exports only the requested flag and isolates the shader cache.
out=$(run_env MW4_D3DM_BOUNDS_CHECK=0 MW4_AGX3_HOIST=1 MW4_MAX_DRAWABLES=2)
test "$out" = "bc=0 draw=2 cache=io.siliconium.mw4.crossarch.mtl1.bc0.opt1 air=<unset> re=<unset> hoist=1"

# Metal 3 backend and explicit cache suffix override stay isolated.
out=$(run_env MW4_D3DM_MTL4=0)
test "$out" = "bc=1 draw=3 cache=io.siliconium.mw4.crossarch.mtl0.bc1 air=<unset> re=<unset> hoist=<unset>"

out=$(run_env MW4_CACHE_SUFFIX=io.siliconium.mw4.custom)
test "$out" = "bc=1 draw=3 cache=io.siliconium.mw4.custom air=<unset> re=<unset> hoist=<unset>"
echo 'PASS MW4 defaults to bounds-checked Metal shaders, unsets LLVM/AIR overrides, and isolates shader caches'
