#!/usr/bin/env bash
set -euo pipefail

# Verification suite for Siliconium's classic Rosetta thread QoS + Rosetta
# com.apple.rosetta.exceptionserver Tier-0 Mach boost interposer
# (kit/tools/classic-qos-x86_64.c -> kit/payload/lib64/libsil-classic-qos-x86_64.dylib).
# Runs lightweight x86_64 Rosetta probes in mktemp (<5s CPU, zero GPU/game launch).

root="$(cd "$(dirname "$0")/.." && pwd)"
kit="${KIT:-$root/kit}"

src_c="$root/kit/tools/classic-qos-x86_64.c"
staged_dylib="$kit/payload/lib64/libsil-classic-qos-x86_64.dylib"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

[ -f "$src_c" ] || fail "missing source: $src_c"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Clean universal compile with exact build-app.sh flags (-O2 -Wall -Wextra -Werror)
built_dylib="$tmp/libsil-classic-qos-x86_64.dylib"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libsil-classic-qos-x86_64.dylib" \
  -o "$tmp/classic-qos.x86_64.dylib" "$src_c" || fail "x86_64 compile failed"
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch arm64 -mmacosx-version-min=15.0 \
  -fmacro-prefix-map="$root=." -fdebug-prefix-map="$root=." \
  -install_name "@rpath/libsil-classic-qos-x86_64.dylib" \
  -o "$tmp/classic-qos.arm64.dylib" "$src_c" || fail "arm64 no-op slice compile failed"
lipo -create -output "$built_dylib" "$tmp/classic-qos.x86_64.dylib" "$tmp/classic-qos.arm64.dylib"
strip -x "$built_dylib"
codesign -fs - "$built_dylib" >/dev/null 2>&1

check_binary_gates() {
  local bin="$1"
  lipo -verify_arch x86_64 "$bin" || fail "$bin missing x86_64 slice"
  lipo -verify_arch arm64 "$bin" || fail "$bin missing arm64 slice"
  local id_x64 id_arm
  id_x64=$(otool -arch x86_64 -D "$bin" | tail -n 1)
  id_arm=$(otool -arch arm64 -D "$bin" | tail -n 1)
  [ "$id_x64" = "@rpath/libsil-classic-qos-x86_64.dylib" ] || fail "$bin x86_64 install_name='$id_x64'"
  [ "$id_arm" = "@rpath/libsil-classic-qos-x86_64.dylib" ] || fail "$bin arm64 install_name='$id_arm'"
  # Both slices must target minos <= 15.0 (specifically 15.0)
  local bad_minos
  bad_minos=$(otool -arch all -l "$bin" | awk '
    $1 == "cmd" { cmd = $2 }
    (cmd == "LC_BUILD_VERSION" && $1 == "minos") || (cmd == "LC_VERSION_MIN_MACOSX" && $1 == "version") {
      split($2, v, /[.]/)
      if (v[1] > 15 || (v[1] == 15 && (v[2] > 0 || v[3] > 0))) print $2
    }')
  [ -z "$bad_minos" ] || fail "$bin minos too new: $bad_minos"
  otool -arch x86_64 -l "$bin" | grep -q 'minos 15.0' || fail "$bin x86_64 missing minos 15.0"
  otool -arch arm64  -l "$bin" | grep -q 'minos 15.0' || fail "$bin arm64 missing minos 15.0"
  codesign --verify --all-architectures --strict "$bin" 2>/dev/null || fail "$bin failed strict codesign"
  if strings -a "$bin" | grep -q '/Users/'; then
    fail "$bin leaked /Users/ path string"
  fi
  # Pure POSIX/Mach (libSystem only): zero mmap/mprotect/MAP_JIT/ObjC/AppKit/Foundation
  if otool -arch x86_64 -L "$bin" | tail -n +3 | grep -qv '/usr/lib/libSystem.B.dylib'; then
    fail "$bin x86_64 links unexpected library: $(otool -arch x86_64 -L "$bin")"
  fi
  if otool -arch arm64 -L "$bin" | tail -n +3 | grep -qv '/usr/lib/libSystem.B.dylib'; then
    fail "$bin arm64 links unexpected library: $(otool -arch arm64 -L "$bin")"
  fi
  if nm -arch x86_64 -u "$bin" | grep -Eq ' (_mmap|_mprotect|_objc_msgSend)$'; then
    fail "$bin x86_64 must not import mmap/mprotect/objc_msgSend"
  fi
  # arm64 slice must be a pure 0-constructor, 0-interposer no-op
  if otool -arch arm64 -l "$bin" | grep -qE '__mod_init_func|__init_offsets|__interpose'; then
    fail "$bin arm64 slice must have zero constructors and zero interposers"
  fi
}

check_binary_gates "$built_dylib"
if [ -f "$staged_dylib" ]; then
  check_binary_gates "$staged_dylib"
  dylib="$staged_dylib"
  pass "binary gates (staged + freshly compiled x86_64+arm64-noop, minos 15.0, @rpath, strict codesign, libSystem-only, zero /Users/ leaks)"
else
  dylib="$built_dylib"
  pass "binary gates (freshly compiled x86_64+arm64-noop, minos 15.0, @rpath, strict codesign, libSystem-only, zero /Users/ leaks)"
fi

# 2. Build mock dlopen'd backend .so (simulates mtld3d.so / ntdll.so calling pthread_setname_np)
cat > "$tmp/mock_backend.c" <<'EOF'
#include <pthread.h>
#include <pthread/qos.h>

unsigned int mock_setname_and_read_qos(const char *name) {
    (void)pthread_setname_np(name);
    qos_class_t qc = QOS_CLASS_UNSPECIFIED;
    int rel = 0;
    if (pthread_get_qos_class_np(pthread_self(), &qc, &rel) != 0) return 0;
    return (unsigned int)qc;
}
EOF
clang -O2 -Wall -Wextra -Werror -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -o "$tmp/mock_backend.so" "$tmp/mock_backend.c"
codesign -fs - "$tmp/mock_backend.so" >/dev/null 2>&1

# 3. Build Rosetta x86_64 live runtime probe
cat > "$tmp/probe_qos.c" <<'EOF'
#include <dlfcn.h>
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
#include <time.h>

typedef unsigned int (*fn_setname_qos)(const char *);

struct ThreadProbe {
    const char *name;
    fn_setname_qos via_dlopen;
    unsigned int got_qos;
    int got_rel;
};

static void *worker_fn(void *arg) {
    struct ThreadProbe *p = (struct ThreadProbe *)arg;
    if (p->via_dlopen) {
        p->got_qos = p->via_dlopen(p->name);
        qos_class_t qc = QOS_CLASS_UNSPECIFIED;
        pthread_get_qos_class_np(pthread_self(), &qc, &p->got_rel);
    } else {
        (void)pthread_setname_np(p->name);
        qos_class_t qc = QOS_CLASS_UNSPECIFIED;
        pthread_get_qos_class_np(pthread_self(), &qc, &p->got_rel);
        p->got_qos = (unsigned int)qc;
    }
    return NULL;
}

static unsigned int probe_thread(const char *name, fn_setname_qos via_dlopen) {
    struct ThreadProbe tp = { name, via_dlopen, 0, -99 };
    pthread_t th;
    if (pthread_create(&th, NULL, worker_fn, &tp) != 0) return 0;
    pthread_join(th, NULL);
    return tp.got_qos;
}

static int count_mach_ports(void) {
    mach_port_name_array_t names = NULL;
    mach_msg_type_number_t ncnt = 0;
    mach_port_type_array_t types = NULL;
    mach_msg_type_number_t tcnt = 0;
    if (mach_port_names(mach_task_self(), &names, &ncnt, &types, &tcnt) != KERN_SUCCESS) return -1;
    vm_deallocate(mach_task_self(), (vm_address_t)names, ncnt * sizeof(*names));
    vm_deallocate(mach_task_self(), (vm_address_t)types, tcnt * sizeof(*types));
    return (int)ncnt;
}

struct ExcPolicyState {
    int found;
    uint32_t lat;
    uint32_t thr;
    int prec;
    int timeshare;
};

static struct ExcPolicyState inspect_rosetta_excsrv(void) {
    struct ExcPolicyState st = { 0, 0, 0, -1, -1 };
    thread_act_array_t list = NULL;
    mach_msg_type_number_t count = 0;
    mach_port_t self_task = mach_task_self();
    if (task_threads(self_task, &list, &count) != KERN_SUCCESS) return st;

    for (mach_msg_type_number_t i = 0; i < count; i++) {
        thread_t th = list[i];
        thread_extended_info_data_t ext;
        mach_msg_type_number_t ec = THREAD_EXTENDED_INFO_COUNT;
        if (thread_info(th, THREAD_EXTENDED_INFO, (thread_info_t)&ext, &ec) == KERN_SUCCESS &&
            strstr(ext.pth_name, "com.apple.rosetta.exceptionserver") != NULL) {
            st.found = 1;
            thread_latency_qos_policy_data_t lq = { 0 };
            mach_msg_type_number_t lc = THREAD_LATENCY_QOS_POLICY_COUNT;
            boolean_t gd = FALSE;
            if (thread_policy_get(th, THREAD_LATENCY_QOS_POLICY, (thread_policy_t)&lq, &lc, &gd) == KERN_SUCCESS)
                st.lat = (uint32_t)lq.thread_latency_qos_tier;

            thread_throughput_qos_policy_data_t tq = { 0 };
            mach_msg_type_number_t tc = THREAD_THROUGHPUT_QOS_POLICY_COUNT;
            gd = FALSE;
            if (thread_policy_get(th, THREAD_THROUGHPUT_QOS_POLICY, (thread_policy_t)&tq, &tc, &gd) == KERN_SUCCESS)
                st.thr = (uint32_t)tq.thread_throughput_qos_tier;

            thread_precedence_policy_data_t pp = { 0 };
            mach_msg_type_number_t pc = THREAD_PRECEDENCE_POLICY_COUNT;
            gd = FALSE;
            if (thread_policy_get(th, THREAD_PRECEDENCE_POLICY, (thread_policy_t)&pp, &pc, &gd) == KERN_SUCCESS)
                st.prec = pp.importance;

            thread_extended_policy_data_t ep = { 0 };
            mach_msg_type_number_t xpc = THREAD_EXTENDED_POLICY_COUNT;
            gd = FALSE;
            if (thread_policy_get(th, THREAD_EXTENDED_POLICY, (thread_policy_t)&ep, &xpc, &gd) == KERN_SUCCESS)
                st.timeshare = ep.timeshare;
        }
        mach_port_deallocate(self_task, th);
    }
    vm_deallocate(self_task, (vm_address_t)list, count * sizeof(thread_act_t));
    return st;
}

int main(int argc, char **argv) {
    const char *so_path = (argc >= 2) ? argv[1] : NULL;
    int wait_deferred = (argc >= 3 && strcmp(argv[2], "wait") == 0);

    fn_setname_qos dl_fn = NULL;
    if (so_path && so_path[0]) {
        void *h = dlopen(so_path, RTLD_NOW);
        if (h) dl_fn = (fn_setname_qos)dlsym(h, "mock_setname_and_read_qos");
    }

    int *p_act = (int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_active");
    _Atomic unsigned int *p_tcnt = (_Atomic unsigned int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_threads_boosted");
    _Atomic int *p_exc = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_excsrv_boosted");
    _Atomic int *p_kl = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_excsrv_kr_lat");
    _Atomic int *p_kt = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_excsrv_kr_thr");
    _Atomic int *p_kp = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_excsrv_kr_prec");
    _Atomic int *p_ke = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_excsrv_kr_ext");
    _Atomic int *p_def = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_deferred_scans");

    /* Record port count after constructor scan, wait for deferred one-shot scan, then re-measure */
    int ports_before = count_mach_ports();
    if (wait_deferred) {
        struct timespec ts = { 0, 650000000L }; /* 650 ms (> 500 ms deferred scan) */
        nanosleep(&ts, NULL);
    }
    int ports_after = count_mach_ports();

    unsigned int q_enc  = probe_thread("mtld3d-encoder", dl_fn);
    unsigned int q_sub  = probe_thread("mtld3d-submit", dl_fn);
    unsigned int q_pres = probe_thread("mtld3d-present", NULL);
    unsigned int q_comp = probe_thread("mtld3d-compile", NULL);
    unsigned int q_dx1  = probe_thread("dxmt-encode-thre", dl_fn);
    unsigned int q_dx2  = probe_thread("dxmt-finish-thre", dl_fn);
    unsigned int q_dx3  = probe_thread("dxmt-present", NULL);
    unsigned int q_prew = probe_thread("mtld3d-shader-prewarm", dl_fn);
    unsigned int q_save = probe_thread("mtld3d-native-state-save", NULL);
    unsigned int q_oth  = probe_thread("generic-worker", NULL);

    struct ExcPolicyState st = inspect_rosetta_excsrv();

    printf("QOS active=%d ui=0x%x def=0x%x enc=0x%x sub=0x%x pres=0x%x comp=0x%x dx1=0x%x dx2=0x%x dx3=0x%x prew=0x%x save=0x%x oth=0x%x tcnt=%u\n",
           p_act ? *p_act : -1,
           (unsigned int)QOS_CLASS_USER_INTERACTIVE,
           (unsigned int)QOS_CLASS_DEFAULT,
           q_enc, q_sub, q_pres, q_comp, q_dx1, q_dx2, q_dx3, q_prew, q_save, q_oth,
           p_tcnt ? atomic_load(p_tcnt) : 0U);
    printf("EXC found=%d boosted=%d kr=(%d,%d,%d,%d) got=(lat=0x%x thr=0x%x prec=%d ts=%d) deferred=%d port_delta=%d\n",
           st.found,
           p_exc ? atomic_load(p_exc) : -1,
           p_kl ? atomic_load(p_kl) : -9,
           p_kt ? atomic_load(p_kt) : -9,
           p_kp ? atomic_load(p_kp) : -9,
           p_ke ? atomic_load(p_ke) : -9,
           st.lat, st.thr, st.prec, st.timeshare,
           p_def ? atomic_load(p_def) : -1,
           ports_after - ports_before);
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch x86_64 -mmacosx-version-min=15.0 \
  -o "$tmp/probe_qos" "$tmp/probe_qos.c"
codesign -fs - "$tmp/probe_qos" >/dev/null 2>&1

# 4. Run full Rosetta x86_64 verification (including deferred 500 ms scan + 0 leaked Mach ports)
out_full=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_qos" "$tmp/mock_backend.so" wait 'C:\bo1\plutonium-bootstrapper-win32.exe' 2>"$tmp/full.err")
[ -z "$(cat "$tmp/full.err")" ] || fail "default non-verbose run emitted stderr: $(cat "$tmp/full.err")"
echo "$out_full" | grep -Fq 'QOS active=1 ui=0x21 def=0x15 enc=0x21 sub=0x21 pres=0x21 comp=0x21 dx1=0x21 dx2=0x21 dx3=0x21 prew=0x15 save=0x15 oth=0x15 tcnt=7' \
  || fail "thread QoS elevation mismatch: $out_full"
echo "$out_full" | grep -Fq 'EXC found=1 boosted=1 kr=(0,0,0,0) got=(lat=0xff0001 thr=0xfe0001 prec=5 ts=0) deferred=1 port_delta=0' \
  || fail "Rosetta exceptionserver boost / port leak check failed: $out_full"
pass "Rosetta x86_64 live QoS (mtld3d+DXMT -> USER_INTERACTIVE, prewarm/other untouched, exceptionserver Tier-0 KERN_SUCCESS, deferred scan, 0 leaked ports, 0-byte stderr)"

# 5. Verbose log check
err_log=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CLASSIC_QOS_LOG=1 "$tmp/probe_qos" "$tmp/mock_backend.so" nowait 'C:\waw\CoDWaW.exe' 2>&1 >/dev/null)
echo "$err_log" | grep -Fq '[classic-qos] armed (thread_qos=1 rosetta_excsrv=1)' \
  || fail "SIL_CLASSIC_QOS_LOG=1 missing arm log: $err_log"
echo "$err_log" | grep -Fq "[classic-qos] elevated thread 'mtld3d-encoder' -> USER_INTERACTIVE (rc=0)" \
  || fail "SIL_CLASSIC_QOS_LOG=1 missing mtld3d-encoder elevation log: $err_log"
echo "$err_log" | grep -Fq '[classic-qos] boosted com.apple.rosetta.exceptionserver (ctor: lat=0 thr=0 prec=0 ext=0)' \
  || fail "SIL_CLASSIC_QOS_LOG=1 missing exceptionserver boost log: $err_log"
pass "SIL_CLASSIC_QOS_LOG=1 diagnostic logging verified"

# 6. Master kill-switch (SIL_CLASSIC_QOS=0) + independent sub-switches
out_off=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CLASSIC_QOS=0 "$tmp/probe_qos" "$tmp/mock_backend.so" nowait 'C:\bo1\plutonium-bootstrapper-win32.exe' 2>"$tmp/off.err")
[ -z "$(cat "$tmp/off.err")" ] || fail "SIL_CLASSIC_QOS=0 emitted stderr: $(cat "$tmp/off.err")"
echo "$out_off" | grep -Fq 'QOS active=0 ui=0x21 def=0x15 enc=0x15 sub=0x15 pres=0x15 comp=0x15 dx1=0x15 dx2=0x15 dx3=0x15 prew=0x15 save=0x15 oth=0x15 tcnt=0' \
  || fail "SIL_CLASSIC_QOS=0 did not leave default QoS: $out_off"
echo "$out_off" | grep -Fq 'EXC found=1 boosted=0 kr=(-1,-1,-1,-1) got=(lat=0x0 thr=0x0 prec=0 ts=1) deferred=0 port_delta=0' \
  || fail "SIL_CLASSIC_QOS=0 touched exceptionserver: $out_off"

out_not=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CLASSIC_THREAD_QOS=0 "$tmp/probe_qos" "$tmp/mock_backend.so" nowait 'C:\bo3\BlackOps3.exe' 2>/dev/null)
echo "$out_not" | grep -Fq 'QOS active=1 ui=0x21 def=0x15 enc=0x15 sub=0x15 pres=0x15 comp=0x15 dx1=0x15 dx2=0x15 dx3=0x15 prew=0x15 save=0x15 oth=0x15 tcnt=0' \
  || fail "SIL_CLASSIC_THREAD_QOS=0 should disable thread QoS only: $out_not"
echo "$out_not" | grep -Fq 'EXC found=1 boosted=1 kr=(0,0,0,0)' \
  || fail "SIL_CLASSIC_THREAD_QOS=0 should keep exceptionserver boost: $out_not"

out_noe=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_ROSETTA_EXCSRV_QOS=0 "$tmp/probe_qos" "$tmp/mock_backend.so" nowait 'C:\bo3\BlackOps3.exe' 2>/dev/null)
echo "$out_noe" | grep -Fq 'QOS active=1 ui=0x21 def=0x15 enc=0x21 sub=0x21 pres=0x21 comp=0x21 dx1=0x21 dx2=0x21 dx3=0x21 prew=0x15 save=0x15 oth=0x15 tcnt=7' \
  || fail "SIL_ROSETTA_EXCSRV_QOS=0 should keep thread QoS: $out_noe"
echo "$out_noe" | grep -Fq 'EXC found=1 boosted=0 kr=(-1,-1,-1,-1) got=(lat=0x0 thr=0x0 prec=0 ts=1)' \
  || fail "SIL_ROSETTA_EXCSRV_QOS=0 should leave exceptionserver untouched: $out_noe"
pass "kill-switch matrix (SIL_CLASSIC_QOS=0, SIL_CLASSIC_THREAD_QOS=0, SIL_ROSETTA_EXCSRV_QOS=0)"

# 7. Wine helper & launcher denylist (0-byte stderr, inactive)
for helper in \
  wineserver \
  'C:\windows\system32\wineboot.exe' \
  'C:\windows\system32\regedit.exe' \
  'C:\windows\system32\start.exe' \
  'C:\Program Files (x86)\Steam\Steam.exe' \
  'C:\Program Files (x86)\Battle.net\Battle.net.exe' \
  'C:\plutonium\bin\plutonium-launcher-win32.exe' \
  'C:\iw4\iw4x-launcher.exe' \
  'C:\cod4x\cod4x18_dedrun.exe' \
  'C:\steam\dialog-guard.exe'; do
  out_h=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_qos" "$tmp/mock_backend.so" nowait "$helper" 2>"$tmp/h.err")
  [ -z "$(cat "$tmp/h.err")" ] || fail "helper $helper emitted stderr: $(cat "$tmp/h.err")"
  echo "$out_h" | grep -Fq 'QOS active=0 ' || fail "helper $helper unexpectedly activated: $out_h"
  echo "$out_h" | grep -Fq 'EXC found=1 boosted=0 ' || fail "helper $helper boosted exceptionserver: $out_h"
done
pass "helper/launcher denylist verified (10 helpers: inactive, 0-byte stderr)"

# 8. Real x87-bundle & x87sidecar (arm64) compatibility with DYLD_INSERT_LIBRARIES
if [ -x "$kit/payload/x87/x87sidecar" ] && [ -x "$kit/payload/x87/x87-bundle" ]; then
  DYLD_INSERT_LIBRARIES="$dylib" "$kit/payload/x87/x87sidecar" --probe >/dev/null 2>"$tmp/x87.err" \
    || fail "x87sidecar --probe failed under DYLD_INSERT_LIBRARIES: $(cat "$tmp/x87.err")"
  SIL_X87_SIDECAR="$kit/payload/x87/x87sidecar" DYLD_INSERT_LIBRARIES="$dylib" \
    "$kit/payload/x87/x87-bundle" --probe >/dev/null 2>"$tmp/x87b.err" \
    || fail "x87-bundle --probe failed under DYLD_INSERT_LIBRARIES: $(cat "$tmp/x87b.err")"
  pass "x87-bundle & x87sidecar (arm64) DYLD_INSERT_LIBRARIES passthrough verified"
fi

# 9. Verify build-app.sh packaging + kit/launch.sh chaining / opt-out / space-safe wiring
grep -Fq 'classic_qos_x86_64=libsil-classic-qos-x86_64.dylib' "$root/build-app.sh" \
  || fail "build-app.sh missing libsil-classic-qos-x86_64.dylib rule"
grep -Fq 'kit/tools/classic-qos-x86_64.c' "$root/build-app.sh" \
  || fail "build-app.sh missing classic-qos-x86_64.c source reference"
grep -Fq 'codesign --verify --strict "$native_kit/payload/lib64/$classic_qos_x86_64"' "$root/build-app.sh" \
  || fail "build-app.sh missing codesign verification for libsil-classic-qos-x86_64.dylib"

bash -n "$root/kit/launch.sh" || fail "kit/launch.sh syntax error"
grep -Fq 'sil_classic_qos_dyld' "$root/kit/launch.sh" || fail "kit/launch.sh missing sil_classic_qos_dyld helper"
grep -Fq 'SIL_CLASSIC_QOS' "$root/kit/launch.sh" || fail "kit/launch.sh missing SIL_CLASSIC_QOS wiring"

# Unit test sil_classic_qos_dyld helper extracted directly from kit/launch.sh (including spaces in $kit)
space_kit="$tmp/Siliconium Kit With Spaces"
mkdir -p "$space_kit/payload/lib64"
cp "$dylib" "$space_kit/payload/lib64/libsil-classic-qos-x86_64.dylib"
helper_src=$(sed -n '/^sil_classic_qos_dyld() {/,/^}/p' "$root/kit/launch.sh")
[ -n "$helper_src" ] || fail "could not extract sil_classic_qos_dyld from kit/launch.sh"
out_sh=$(kit="$space_kit" /bin/bash -c "
set -euo pipefail
$helper_src
a=\$(DYLD_INSERT_LIBRARIES= SIL_CLASSIC_QOS=1 sil_classic_qos_dyld)
b=\$(DYLD_INSERT_LIBRARIES= SIL_CLASSIC_QOS=0 sil_classic_qos_dyld)
c=\$(DYLD_INSERT_LIBRARIES='/opt/other.dylib' SIL_CLASSIC_QOS=1 sil_classic_qos_dyld)
d=\$(DYLD_INSERT_LIBRARIES=\"\$kit/payload/lib64/libsil-classic-qos-x86_64.dylib\" SIL_CLASSIC_QOS=1 sil_classic_qos_dyld)
e=\$(DYLD_INSERT_LIBRARIES='/opt/other.dylib' SIL_CLASSIC_QOS=0 sil_classic_qos_dyld)
printf 'a=%s\nb=%s\nc=%s\nd=%s\ne=%s\n' \"\$a\" \"\$b\" \"\$c\" \"\$d\" \"\$e\"
")
want_lib="$space_kit/payload/lib64/libsil-classic-qos-x86_64.dylib"
printf '%s\n' "$out_sh" | grep -Fxq "a=$want_lib" || fail "helper default failed: $out_sh"
printf '%s\n' "$out_sh" | grep -Fxq "b=" || fail "helper SIL_CLASSIC_QOS=0 failed: $out_sh"
printf '%s\n' "$out_sh" | grep -Fxq "c=/opt/other.dylib:$want_lib" || fail "helper chaining failed: $out_sh"
printf '%s\n' "$out_sh" | grep -Fxq "d=$want_lib" || fail "helper dedup failed: $out_sh"
printf '%s\n' "$out_sh" | grep -Fxq "e=/opt/other.dylib" || fail "helper opt-out preserve failed: $out_sh"
pass "build-app.sh packaging + kit/launch.sh wiring (default, opt-out, chaining, dedup, spaces in path)"

echo "ALL CLASSIC QOS TESTS PASSED"
