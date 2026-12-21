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
  local forbidden_re='(^|[[:space:]])(_mmap|_mprotect|_objc_msgSend|_pthread_create|_nanosleep)$'
  if nm -arch x86_64 -u "$bin" | grep -Eq "$forbidden_re"; then
    fail "$bin x86_64 must not import mmap/mprotect/objc_msgSend/pthread_create/nanosleep"
  fi
  # arm64 slice must be a pure 0-constructor, 0-interposer no-op
  if otool -arch arm64 -l "$bin" | grep -qE '__mod_init_func|__init_offsets|__interpose'; then
    fail "$bin arm64 slice must have zero constructors and zero interposers"
  fi
}

# Negative self-checks: confirm the forbidden-import regex catches bare
# _objc_msgSend and _pthread_create emitted by Apple nm -arch x86_64 -u.
cat > "$tmp/neg_objc.m" <<'EOF'
#import <Foundation/Foundation.h>
id sil_neg_objc_check(id obj) { return [obj description]; }
EOF
clang -O2 -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 -framework Foundation \
  -o "$tmp/neg_objc.dylib" "$tmp/neg_objc.m"
if ! nm -arch x86_64 -u "$tmp/neg_objc.dylib" | grep -Eq '(^|[[:space:]])(_mmap|_mprotect|_objc_msgSend|_pthread_create|_nanosleep)$'; then
  fail "forbidden-import regex failed negative self-check on ObjC dylib importing _objc_msgSend"
fi
cat > "$tmp/neg_pth.c" <<'EOF'
#include <pthread.h>
static void *fn(void *a) { return a; }
int sil_neg_pth_check(void) { pthread_t t; return pthread_create(&t, NULL, fn, NULL); }
EOF
clang -O2 -dynamiclib -arch x86_64 -mmacosx-version-min=15.0 \
  -o "$tmp/neg_pth.dylib" "$tmp/neg_pth.c"
if ! nm -arch x86_64 -u "$tmp/neg_pth.dylib" | grep -Eq '(^|[[:space:]])(_mmap|_mprotect|_objc_msgSend|_pthread_create|_nanosleep)$'; then
  fail "forbidden-import regex failed negative self-check on dylib importing _pthread_create"
fi
if [ -f "$kit/payload/steam/cod1-wmgl/winemetalgl.so" ]; then
  if ! nm -arch x86_64 -u "$kit/payload/steam/cod1-wmgl/winemetalgl.so" | grep -Eq '(^|[[:space:]])(_mmap|_mprotect|_objc_msgSend|_pthread_create|_nanosleep)$'; then
    fail "forbidden-import regex failed negative self-check on winemetalgl.so"
  fi
fi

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
    int force_eperm;
    unsigned int got_qos;
    int got_rel;
    uint32_t got_lat;
    uint32_t got_thr;
    int port_delta;
};

static int count_mach_ports(void);

static void *worker_fn(void *arg) {
    struct ThreadProbe *p = (struct ThreadProbe *)arg;
    if (p->force_eperm) {
        struct sched_param sp = { .sched_priority = 31 };
        (void)pthread_setschedparam(pthread_self(), SCHED_OTHER, &sp);
    }
    int ports_before = count_mach_ports();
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
    int ports_after = count_mach_ports();
    p->port_delta = ports_after - ports_before;
    if (p->force_eperm) {
        mach_port_t self_task = mach_task_self();
        thread_t th = mach_thread_self();
        thread_latency_qos_policy_data_t lq = { 0 };
        mach_msg_type_number_t lc = THREAD_LATENCY_QOS_POLICY_COUNT;
        boolean_t gd = FALSE;
        if (thread_policy_get(th, THREAD_LATENCY_QOS_POLICY, (thread_policy_t)&lq, &lc, &gd) == KERN_SUCCESS)
            p->got_lat = (uint32_t)lq.thread_latency_qos_tier;
        thread_throughput_qos_policy_data_t tq = { 0 };
        mach_msg_type_number_t tc = THREAD_THROUGHPUT_QOS_POLICY_COUNT;
        gd = FALSE;
        if (thread_policy_get(th, THREAD_THROUGHPUT_QOS_POLICY, (thread_policy_t)&tq, &tc, &gd) == KERN_SUCCESS)
            p->got_thr = (uint32_t)tq.thread_throughput_qos_tier;
        mach_port_deallocate(self_task, th);
    }
    return NULL;
}

static unsigned int probe_thread(const char *name, fn_setname_qos via_dlopen, int *delta_acc) {
    struct ThreadProbe tp = { name, via_dlopen, 0, 0, -99, 0, 0, 0 };
    pthread_t th;
    if (pthread_create(&th, NULL, worker_fn, &tp) != 0) return 0;
    pthread_join(th, NULL);
    if (delta_acc) *delta_acc += tp.port_delta;
    return tp.got_qos;
}

static struct ThreadProbe probe_thread_eperm(const char *name) {
    struct ThreadProbe tp = { name, NULL, 1, 0, -99, 0, 0, 0 };
    pthread_t th;
    if (pthread_create(&th, NULL, worker_fn, &tp) == 0) {
        pthread_join(th, NULL);
    }
    return tp;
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
    const char *mode = (argc >= 3) ? argv[2] : "full";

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
    _Atomic int *p_scn = (_Atomic int *)dlsym(RTLD_DEFAULT, "sil_classic_qos_excsrv_scans");

    /* Snapshot BEFORE any pthread_setname_np call to prove constructor is
     * pure config-only (zero threads spawned, zero Mach calls at load time). */
    struct ExcPolicyState st_pre = inspect_rosetta_excsrv();
    printf("PRE found=%d boosted=%d kr=(%d,%d,%d,%d) got=(lat=0x%x thr=0x%x prec=%d ts=%d) scans=%d\n",
           st_pre.found,
           p_exc ? atomic_load(p_exc) : -1,
           p_kl ? atomic_load(p_kl) : -9,
           p_kt ? atomic_load(p_kt) : -9,
           p_kp ? atomic_load(p_kp) : -9,
           p_ke ? atomic_load(p_ke) : -9,
           st_pre.lat, st_pre.thr, st_pre.prec, st_pre.timeshare,
           p_scn ? atomic_load(p_scn) : -1);

    int port_delta = 0;

    if (strcmp(mode, "generic") == 0) {
        unsigned int q_oth = probe_thread("generic-worker", NULL, &port_delta);
        struct ExcPolicyState st = inspect_rosetta_excsrv();
        printf("GENERIC active=%d oth=0x%x tcnt=%u\n",
               p_act ? *p_act : -1, q_oth, p_tcnt ? atomic_load(p_tcnt) : 0U);
        printf("EXC found=%d boosted=%d kr=(%d,%d,%d,%d) got=(lat=0x%x thr=0x%x prec=%d ts=%d) scans=%d port_delta=%d\n",
               st.found,
               p_exc ? atomic_load(p_exc) : -1,
               p_kl ? atomic_load(p_kl) : -9,
               p_kt ? atomic_load(p_kt) : -9,
               p_kp ? atomic_load(p_kp) : -9,
               p_ke ? atomic_load(p_ke) : -9,
               st.lat, st.thr, st.prec, st.timeshare,
               p_scn ? atomic_load(p_scn) : -1,
               port_delta);
        return 0;
    }

    if (strcmp(mode, "eperm") == 0) {
        struct ThreadProbe tp = probe_thread_eperm("dxmt-encode-thre");
        struct ExcPolicyState st = inspect_rosetta_excsrv();
        printf("EPERM active=%d lat=0x%x thr=0x%x tcnt=%u port_delta=%d\n",
               p_act ? *p_act : -1, tp.got_lat, tp.got_thr,
               p_tcnt ? atomic_load(p_tcnt) : 0U,
               tp.port_delta);
        printf("EXC found=%d boosted=%d kr=(%d,%d,%d,%d) got=(lat=0x%x thr=0x%x prec=%d ts=%d) scans=%d port_delta=%d\n",
               st.found,
               p_exc ? atomic_load(p_exc) : -1,
               p_kl ? atomic_load(p_kl) : -9,
               p_kt ? atomic_load(p_kt) : -9,
               p_kp ? atomic_load(p_kp) : -9,
               p_ke ? atomic_load(p_ke) : -9,
               st.lat, st.thr, st.prec, st.timeshare,
               p_scn ? atomic_load(p_scn) : -1,
               tp.port_delta);
        return 0;
    }

    unsigned int q_enc  = probe_thread("mtld3d-encoder", dl_fn, &port_delta);
    unsigned int q_sub  = probe_thread("mtld3d-submit", dl_fn, &port_delta);
    unsigned int q_pres = probe_thread("mtld3d-present", NULL, &port_delta);
    unsigned int q_comp = probe_thread("mtld3d-compile", NULL, &port_delta);
    unsigned int q_dx1  = probe_thread("dxmt-encode-thre", dl_fn, &port_delta);
    unsigned int q_dx2  = probe_thread("dxmt-finish-thre", dl_fn, &port_delta);
    unsigned int q_dx3  = probe_thread("dxmt-present", NULL, &port_delta);
    unsigned int q_prew = probe_thread("mtld3d-shader-prewarm", dl_fn, &port_delta);
    unsigned int q_save = probe_thread("mtld3d-native-state-save", NULL, &port_delta);
    unsigned int q_oth  = probe_thread("generic-worker", NULL, &port_delta);

    struct ExcPolicyState st = inspect_rosetta_excsrv();

    printf("QOS active=%d ui=0x%x def=0x%x enc=0x%x sub=0x%x pres=0x%x comp=0x%x dx1=0x%x dx2=0x%x dx3=0x%x prew=0x%x save=0x%x oth=0x%x tcnt=%u\n",
           p_act ? *p_act : -1,
           (unsigned int)QOS_CLASS_USER_INTERACTIVE,
           (unsigned int)QOS_CLASS_DEFAULT,
           q_enc, q_sub, q_pres, q_comp, q_dx1, q_dx2, q_dx3, q_prew, q_save, q_oth,
           p_tcnt ? atomic_load(p_tcnt) : 0U);
    printf("EXC found=%d boosted=%d kr=(%d,%d,%d,%d) got=(lat=0x%x thr=0x%x prec=%d ts=%d) scans=%d port_delta=%d\n",
           st.found,
           p_exc ? atomic_load(p_exc) : -1,
           p_kl ? atomic_load(p_kl) : -9,
           p_kt ? atomic_load(p_kt) : -9,
           p_kp ? atomic_load(p_kp) : -9,
           p_ke ? atomic_load(p_ke) : -9,
           st.lat, st.thr, st.prec, st.timeshare,
           p_scn ? atomic_load(p_scn) : -1,
           port_delta);
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch x86_64 -mmacosx-version-min=15.0 \
  -o "$tmp/probe_qos" "$tmp/probe_qos.c"
codesign -fs - "$tmp/probe_qos" >/dev/null 2>&1

# 4. Run full Rosetta x86_64 verification (zero ctor work + lazy boost + 0 leaked Mach ports)
out_full=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_qos" "$tmp/mock_backend.so" full 'C:\bo1\plutonium-bootstrapper-win32.exe' 2>"$tmp/full.err")
[ -z "$(cat "$tmp/full.err")" ] || fail "default non-verbose run emitted stderr: $(cat "$tmp/full.err")"
echo "$out_full" | grep -Fq 'PRE found=1 boosted=0 kr=(-1,-1,-1,-1) got=(lat=0x0 thr=0x0 prec=0 ts=1) scans=0' \
  || fail "constructor must not touch exceptionserver before first pthread_setname_np: $out_full"
echo "$out_full" | grep -Fq 'QOS active=1 ui=0x21 def=0x15 enc=0x21 sub=0x21 pres=0x21 comp=0x21 dx1=0x21 dx2=0x21 dx3=0x21 prew=0x15 save=0x15 oth=0x15 tcnt=7' \
  || fail "thread QoS elevation mismatch: $out_full"
echo "$out_full" | grep -Fq 'EXC found=1 boosted=1 kr=(0,0,0,0) got=(lat=0xff0001 thr=0xfe0001 prec=5 ts=0) scans=1 port_delta=0' \
  || fail "Rosetta exceptionserver lazy boost / port leak check failed: $out_full"

# Non-render-only process (e.g. OpenGL/DXVK) still lazily boosts exceptionserver once
out_gen=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_qos" "$tmp/mock_backend.so" generic 'C:\cod2\CoD2SP_s.exe' 2>"$tmp/gen.err")
[ -z "$(cat "$tmp/gen.err")" ] || fail "generic-only run emitted stderr: $(cat "$tmp/gen.err")"
echo "$out_gen" | grep -Fq 'PRE found=1 boosted=0 kr=(-1,-1,-1,-1) got=(lat=0x0 thr=0x0 prec=0 ts=1) scans=0' \
  || fail "generic-only pre-check failed: $out_gen"
echo "$out_gen" | grep -Fq 'GENERIC active=1 oth=0x15 tcnt=0' \
  || fail "generic-only thread QoS should remain default: $out_gen"
echo "$out_gen" | grep -Fq 'EXC found=1 boosted=1 kr=(0,0,0,0) got=(lat=0xff0001 thr=0xfe0001 prec=5 ts=0) scans=1 port_delta=0' \
  || fail "generic-only lazy exceptionserver boost failed: $out_gen"

# EPERM fallback for Wine ntdll.so threads that reject pthread_set_qos_class_self_np
out_ep=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_qos" "$tmp/mock_backend.so" eperm 'C:\bo2\plutonium-bootstrapper-win32.exe' 2>"$tmp/ep.err")
[ -z "$(cat "$tmp/ep.err")" ] || fail "eperm fallback run emitted stderr: $(cat "$tmp/ep.err")"
echo "$out_ep" | grep -Fq 'EPERM active=1 lat=0xff0001 thr=0xfe0001 tcnt=1 port_delta=0' \
  || fail "Mach Tier-0 fallback for EPERM Wine threads failed: $out_ep"
echo "$out_ep" | grep -Fq 'EXC found=1 boosted=1 kr=(0,0,0,0) got=(lat=0xff0001 thr=0xfe0001 prec=5 ts=0) scans=1 port_delta=0' \
  || fail "eperm run exceptionserver boost failed: $out_ep"
pass "Rosetta x86_64 live QoS (0-ctor-thread lazy boost, mtld3d+DXMT -> USER_INTERACTIVE, Wine EPERM Mach Tier-0 fallback, prewarm/other untouched, 0 leaked ports, 0-byte stderr)"

# 5. Verbose log check
err_log=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CLASSIC_QOS_LOG=1 "$tmp/probe_qos" "$tmp/mock_backend.so" full 'C:\waw\CoDWaW.exe' 2>&1 >/dev/null)
echo "$err_log" | grep -Fq '[classic-qos] armed (thread_qos=1 rosetta_excsrv=1)' \
  || fail "SIL_CLASSIC_QOS_LOG=1 missing arm log: $err_log"
echo "$err_log" | grep -Fq "[classic-qos] elevated thread 'mtld3d-encoder' -> USER_INTERACTIVE (rc=0)" \
  || fail "SIL_CLASSIC_QOS_LOG=1 missing mtld3d-encoder elevation log: $err_log"
echo "$err_log" | grep -Fq '[classic-qos] boosted com.apple.rosetta.exceptionserver (render-thread: lat=0 thr=0 prec=0 ext=0)' \
  || fail "SIL_CLASSIC_QOS_LOG=1 missing lazy exceptionserver boost log: $err_log"
pass "SIL_CLASSIC_QOS_LOG=1 diagnostic logging verified"

# 6. Master kill-switch (SIL_CLASSIC_QOS=0) + independent sub-switches
out_off=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CLASSIC_QOS=0 "$tmp/probe_qos" "$tmp/mock_backend.so" full 'C:\bo1\plutonium-bootstrapper-win32.exe' 2>"$tmp/off.err")
[ -z "$(cat "$tmp/off.err")" ] || fail "SIL_CLASSIC_QOS=0 emitted stderr: $(cat "$tmp/off.err")"
echo "$out_off" | grep -Fq 'QOS active=0 ui=0x21 def=0x15 enc=0x15 sub=0x15 pres=0x15 comp=0x15 dx1=0x15 dx2=0x15 dx3=0x15 prew=0x15 save=0x15 oth=0x15 tcnt=0' \
  || fail "SIL_CLASSIC_QOS=0 did not leave default QoS: $out_off"
echo "$out_off" | grep -Fq 'EXC found=1 boosted=0 kr=(-1,-1,-1,-1) got=(lat=0x0 thr=0x0 prec=0 ts=1) scans=0 port_delta=0' \
  || fail "SIL_CLASSIC_QOS=0 touched exceptionserver: $out_off"

out_not=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_CLASSIC_THREAD_QOS=0 "$tmp/probe_qos" "$tmp/mock_backend.so" full 'C:\bo3\BlackOps3.exe' 2>/dev/null)
echo "$out_not" | grep -Fq 'QOS active=1 ui=0x21 def=0x15 enc=0x15 sub=0x15 pres=0x15 comp=0x15 dx1=0x15 dx2=0x15 dx3=0x15 prew=0x15 save=0x15 oth=0x15 tcnt=0' \
  || fail "SIL_CLASSIC_THREAD_QOS=0 should disable thread QoS only: $out_not"
echo "$out_not" | grep -Fq 'EXC found=1 boosted=1 kr=(0,0,0,0)' \
  || fail "SIL_CLASSIC_THREAD_QOS=0 should keep exceptionserver boost: $out_not"

out_noe=$(DYLD_INSERT_LIBRARIES="$dylib" SIL_ROSETTA_EXCSRV_QOS=0 "$tmp/probe_qos" "$tmp/mock_backend.so" full 'C:\bo3\BlackOps3.exe' 2>/dev/null)
echo "$out_noe" | grep -Fq 'QOS active=1 ui=0x21 def=0x15 enc=0x21 sub=0x21 pres=0x21 comp=0x21 dx1=0x21 dx2=0x21 dx3=0x21 prew=0x15 save=0x15 oth=0x15 tcnt=7' \
  || fail "SIL_ROSETTA_EXCSRV_QOS=0 should keep thread QoS: $out_noe"
echo "$out_noe" | grep -Fq 'EXC found=1 boosted=0 kr=(-1,-1,-1,-1) got=(lat=0x0 thr=0x0 prec=0 ts=1) scans=0' \
  || fail "SIL_ROSETTA_EXCSRV_QOS=0 should leave exceptionserver untouched: $out_noe"
pass "kill-switch matrix (SIL_CLASSIC_QOS=0, SIL_CLASSIC_THREAD_QOS=0, SIL_ROSETTA_EXCSRV_QOS=0)"

# 7. Wine helper & launcher denylist (0-byte stderr, inactive)
for helper in \
  wineserver \
  'C:\windows\system32\wineboot.exe' \
  'C:\windows\system32\regedit.exe' \
  'C:\windows\system32\start.exe' \
  'C:\Program Files (x86)\Steam\Steam.exe' \
  'C:\Program Files (x86)\Steam\steamerrorreporter.exe' \
  'C:\Program Files (x86)\Battle.net\Battle.net.exe' \
  'C:\Program Files (x86)\Battle.net\BlizzardError.exe' \
  'C:\plutonium\bin\plutonium-launcher-win32.exe' \
  'C:\plutonium\bin\VibeCheck.exe' \
  'C:\iw4\iw4x-launcher.exe' \
  'C:\cod4x\cod4x18_dedrun.exe' \
  'C:\steam\dialog-guard.exe'; do
  out_h=$(DYLD_INSERT_LIBRARIES="$dylib" "$tmp/probe_qos" "$tmp/mock_backend.so" full "$helper" 2>"$tmp/h.err")
  [ -z "$(cat "$tmp/h.err")" ] || fail "helper $helper emitted stderr: $(cat "$tmp/h.err")"
  echo "$out_h" | grep -Fq 'QOS active=0 ' || fail "helper $helper unexpectedly activated: $out_h"
  echo "$out_h" | grep -Fq 'EXC found=1 boosted=0 ' || fail "helper $helper boosted exceptionserver: $out_h"
done
pass "helper/launcher denylist verified (13 helpers including VibeCheck.exe: inactive, 0-byte stderr)"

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

# 10. M7 SIP-boundary end-to-end verification: Battle.net (client, cmd, Shield, H2-Mod)
#     and CB Launcher (cold start + existing-client + sil_cbl_open) through real
#     /usr/bin/nohup and /usr/bin/env into an ad-hoc-signed x86_64 fake Wine binary.
if grep -Eq 'DYLD_INSERT_LIBRARIES=.*\b(bnet_play|sil_cbl_play_iw7|sil_cbl_open|nohup)\b' "$root/kit/launch.sh"; then
  fail "kit/launch.sh still assigns DYLD_INSERT_LIBRARIES before SIP-crossing launcher wrapper"
fi

cat > "$tmp/fake_wine.c" <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(int argc, char **argv) {
    const char *rec = getenv("SIL_FAKE_WINE_RECORD");
    if (!rec || !rec[0]) return 0;
    char tmp_path[1024];
    snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", rec);
    FILE *f = fopen(tmp_path, "w");
    if (!f) return 2;
    const char *dyld = getenv("DYLD_INSERT_LIBRARIES");
    const char *qos_log = getenv("SIL_CLASSIC_QOS_LOG");
    fprintf(f, "DYLD=%s\nLOG=%s\n", dyld ? dyld : "", qos_log ? qos_log : "");
    for (int i = 1; i < argc; i++) {
        fprintf(f, "ARG=%s\n", argv[i]);
    }
    fclose(f);
    rename(tmp_path, rec);
    return 0;
}
EOF
clang -O2 -Wall -Wextra -Werror -arch x86_64 -mmacosx-version-min=15.0 \
  -o "$tmp/fake_wine" "$tmp/fake_wine.c"
codesign -fs - "$tmp/fake_wine" >/dev/null 2>&1

# Confirm host SIP strips DYLD_INSERT_LIBRARIES set BEFORE /usr/bin/nohup,
# while passing it as an argument to /usr/bin/env AFTER /usr/bin/nohup preserves it.
rm -f "$tmp/sip.rec"
SIL_FAKE_WINE_RECORD="$tmp/sip.rec" DYLD_INSERT_LIBRARIES="$want_lib" \
  /usr/bin/nohup "$tmp/fake_wine" sip-before >/dev/null 2>&1
grep -Fxq "DYLD=" "$tmp/sip.rec" || fail "expected host /usr/bin/nohup to strip pre-nohup DYLD_INSERT_LIBRARIES"
rm -f "$tmp/sip.rec"
SIL_FAKE_WINE_RECORD="$tmp/sip.rec" \
  /usr/bin/nohup /usr/bin/env "DYLD_INSERT_LIBRARIES=$want_lib" "$tmp/fake_wine" sip-after >/dev/null 2>&1
grep -Fxq "DYLD=$want_lib" "$tmp/sip.rec" || fail "post-nohup env DYLD_INSERT_LIBRARIES did not survive"

# Prepare isolated Battle.net + CB Launcher fixtures sharing space_kit
ln -s "$root/kit/tools" "$space_kit/tools"
bnet_home="$tmp/bnet-home"
bnet_pfx="$bnet_home/prefix-battlenet"
bnet_app_dir="$bnet_pfx/drive_c/Program Files (x86)/Battle.net"
bnet_game_dir="$tmp/bnet-game"
mkdir -p "$bnet_home/logs" "$bnet_home/cache" "$bnet_app_dir" "$bnet_game_dir"
: > "$bnet_app_dir/Battle.net.exe"
: > "$bnet_pfx/.sil-battlenet-settings-1"

wait_rec() {
  local rec=$1 n
  for n in $(seq 1 100); do [ -f "$rec" ] && return 0; sleep 0.02; done
  fail "timed out waiting for fake_wine record: $rec"
}

# 10a. Battle.net client start (bnet_start_client), bnet_cmd, Shield & H2-Mod direct routes
/bin/bash -euo pipefail -c '
  kit="'"$space_kit"'"
  home="'"$bnet_home"'"
  engine="'"$tmp/fake-eng"'"
  WINEPREFIX="'"$bnet_pfx"'"
  wine="'"$tmp/fake_wine"'"
  '"$helper_src"'
  . "$kit/tools/battlenet-games.sh"

  # Standard Battle.net client start via real /usr/bin/nohup
  rec="'"$tmp/bnet-client.rec"'"
  rm -f "$rec"
  SIL_FAKE_WINE_RECORD="$rec" SIL_CLASSIC_QOS_LOG=1 SIL_CLASSIC_QOS_DYLD="$(sil_classic_qos_dyld)" \
    bnet_start_client --autostarted
  for _ in $(seq 1 100); do [ -f "$rec" ] && break; sleep 0.02; done
  grep -Fxq "DYLD='"$want_lib"'" "$rec"
  grep -Fxq "LOG=1" "$rec"

  # Opt-out SIL_CLASSIC_QOS=0 strips QoS dylib cleanly
  rec_off="'"$tmp/bnet-off.rec"'"
  rm -f "$rec_off"
  SIL_FAKE_WINE_RECORD="$rec_off" SIL_CLASSIC_QOS=0 SIL_CLASSIC_QOS_DYLD="$(SIL_CLASSIC_QOS=0 sil_classic_qos_dyld)" \
    bnet_start_client --autostarted
  for _ in $(seq 1 100); do [ -f "$rec_off" ] && break; sleep 0.02; done
  grep -Fxq "DYLD=" "$rec_off"

  # bnet_cmd route
  rec_cmd="'"$tmp/bnet-cmd.rec"'"
  rm -f "$rec_cmd"
  SIL_FAKE_WINE_RECORD="$rec_cmd" SIL_CLASSIC_QOS_DYLD="$(sil_classic_qos_dyld)" \
    bnet_cmd --exec="launch VIPR"
  for _ in $(seq 1 100); do [ -f "$rec_cmd" ] && break; sleep 0.02; done
  grep -Fxq "DYLD='"$want_lib"'" "$rec_cmd"
  grep -Fxq "ARG=--exec=launch VIPR" "$rec_cmd"

  # bnet_play Shield and H2-Mod direct routes (both execute real /usr/bin/nohup)
  log_cap() { :; }
  on() { return 1; }
  reg() { :; }
  reg_flush() { :; }
  die() { echo "DIE: $*" >&2; exit 1; }
  bnet_use_engine() { :; }
  bnet_config() { :; }
  bnet_prefix_settings() { :; }
  bnet_game_pids() {
    if [ ! -f "$poll_mark" ]; then
      : > "$poll_mark"
      echo "$$"
    fi
  }
  ps() { echo "99.0"; }
  sleep() { :; }

  for mod_case in "bo4:shield:BlackOps4.exe" "mw2r:h2mod:h2-mod.exe"; do
    IFS=: read -r bid modname bexe <<< "$mod_case"
    rec_m="'"$tmp"'/bnet-${modname}.rec"
    poll_mark="'"$tmp"'/bnet-${modname}.polled"
    rm -f "$rec_m" "$poll_mark"
    dir="'"$bnet_game_dir"'" b_id="$bid" b_exe="$bexe" b_name="$bid" b_code="VIPR"
    steam_mod_prepare() { m_mod="$modname"; m_dir=""; s_exe="$bexe"; return 0; }
    steam_mod_args() { :; }
    steam_mod_remove() { :; }
    # Override steam-mods.sh sourcing inside bnet_play with our stubbed mod state
    kit_mod="'"$tmp"'/bnet-kit-${modname}"
    mkdir -p "$kit_mod/tools" "$kit_mod/payload/lib64"
    cp "'"$want_lib"'" "$kit_mod/payload/lib64/libsil-classic-qos-x86_64.dylib"
    printf "steam_mod_prepare() { m_mod=%s; m_dir=; s_exe=%s; return 0; }\nsteam_mod_args() { :; }\nsteam_mod_remove() { :; }\n" "$modname" "$bexe" > "$kit_mod/tools/steam-mods.sh"
    old_kit="$kit"
    kit="$kit_mod"
    SIL_FAKE_WINE_RECORD="$rec_m" SIL_CLASSIC_QOS_DYLD="'"$want_lib"'" bnet_play
    kit="$old_kit"
    for _ in $(seq 1 100); do [ -f "$rec_m" ] && break; /bin/sleep 0.02; done
    grep -Fxq "DYLD='"$want_lib"'" "$rec_m"
    grep -Fxq "ARG=$bexe" "$rec_m"
  done
' || fail "Battle.net SIP-boundary classic QoS propagation test failed"

# 10b. CB Launcher cold start (-launch iw), existing-client (cbservers://play/iw),
#      and sil_cbl_open through real /usr/bin/nohup and /usr/bin/env
cbl_home="$tmp/cbl-home"
cbl_iw_dir="$tmp/My IW Game"
mkdir -p "$cbl_iw_dir/main" "$cbl_home/engine/bin" "$cbl_home/engine/lib/wine/x86_64-unix" \
  "$cbl_home/prefix-steam/drive_c/users/crossover/AppData/Local/cbservers/user" \
  "$cbl_home/prefix-steam/drive_c/users/crossover/AppData/Local/cbservers/data/cef/release" \
  "$cbl_home/prefix-steam/drive_c/users/crossover/Desktop" \
  "$cbl_home/prefix-steam/dosdevices" \
  "$cbl_home/mods/cb-launcher" "$cbl_home/logs"
: > "$cbl_iw_dir/iw7_ship.exe"
: > "$cbl_iw_dir/common.ff"
: > "$cbl_home/mods/cb-launcher/cb-launcher.exe"
: > "$cbl_home/prefix-steam/system.reg"
: > "$cbl_home/prefix-steam/drive_c/users/crossover/AppData/Local/cbservers/data/cef/release/libcef.dll"
printf '{}' > "$cbl_home/prefix-steam/drive_c/users/crossover/AppData/Local/cbservers/user/properties.json"
cp "$tmp/fake_wine" "$cbl_home/engine/lib/wine/x86_64-unix/wine"
printf '#!/bin/sh\nexit 0\n' > "$cbl_home/engine/bin/wineserver"
chmod +x "$cbl_home/engine/lib/wine/x86_64-unix/wine" "$cbl_home/engine/bin/wineserver"

/bin/bash -euo pipefail -c '
  kit="'"$space_kit"'"
  home="'"$cbl_home"'"
  engine="'"$cbl_home/engine"'"
  '"$helper_src"'
  . "$kit/tools/cblauncher.sh"
  sil_cbl_focus() { :; }

  # Cold start: sil_cbl_play_iw7 with running=0 (-launch iw)
  sil_cbl_is_running() { return 1; }
  rec_cold="'"$tmp/cbl-cold.rec"'"
  rm -f "$rec_cold"
  SIL_FAKE_WINE_RECORD="$rec_cold" SIL_CLASSIC_QOS_LOG=1 SIL_CLASSIC_QOS_DYLD="$(sil_classic_qos_dyld)" \
    sil_cbl_play_iw7 "'"$cbl_iw_dir"'" "'"$tmp/fake_wine"'" >/dev/null
  for _ in $(seq 1 100); do [ -f "$rec_cold" ] && break; sleep 0.02; done
  grep -Fxq "DYLD='"$want_lib"'" "$rec_cold"
  grep -Fxq "LOG=1" "$rec_cold"
  grep -Fxq "ARG=-launch" "$rec_cold"
  grep -Fxq "ARG=iw" "$rec_cold"

  # Existing-client route: sil_cbl_play_iw7 with running=1 (cbservers://play/iw)
  sil_cbl_is_running() { return 0; }
  rec_warm="'"$tmp/cbl-warm.rec"'"
  rm -f "$rec_warm"
  SIL_FAKE_WINE_RECORD="$rec_warm" SIL_CLASSIC_QOS_DYLD="$(sil_classic_qos_dyld)" \
    sil_cbl_play_iw7 "'"$cbl_iw_dir"'" "'"$tmp/fake_wine"'" >/dev/null
  for _ in $(seq 1 100); do [ -f "$rec_warm" ] && break; sleep 0.02; done
  grep -Fxq "DYLD='"$want_lib"'" "$rec_warm"
  grep -Fxq "ARG=cbservers://play/iw" "$rec_warm"

  # Opt-out SIL_CLASSIC_QOS=0 on CB Launcher
  rec_cbl_off="'"$tmp/cbl-off.rec"'"
  rm -f "$rec_cbl_off"
  SIL_FAKE_WINE_RECORD="$rec_cbl_off" SIL_CLASSIC_QOS=0 SIL_CLASSIC_QOS_DYLD="$(SIL_CLASSIC_QOS=0 sil_classic_qos_dyld)" \
    sil_cbl_play_iw7 "'"$cbl_iw_dir"'" "'"$tmp/fake_wine"'" >/dev/null
  for _ in $(seq 1 100); do [ -f "$rec_cbl_off" ] && break; sleep 0.02; done
  grep -Fxq "DYLD=" "$rec_cbl_off"

  # Standalone sil_cbl_open (cold start before user clicks Play in existing client)
  open_calls=0
  sil_cbl_is_running() {
    open_calls=$((open_calls + 1))
    [ "$open_calls" -gt 1 ]
  }
  sleep() { :; }
  rec_open="'"$tmp/cbl-open.rec"'"
  rm -f "$rec_open"
  SIL_FAKE_WINE_RECORD="$rec_open" SIL_CLASSIC_QOS_DYLD="$(sil_classic_qos_dyld)" \
    sil_cbl_open "'"$cbl_iw_dir"'" >/dev/null
  for _ in $(seq 1 100); do [ -f "$rec_open" ] && break; /bin/sleep 0.02; done
  grep -Fxq "DYLD='"$want_lib"'" "$rec_open"
  grep -Fxq "ARG=./cb-launcher.exe" "$rec_open"
' || fail "CB Launcher SIP-boundary classic QoS propagation test failed"
pass "M7 SIP-boundary propagation verified through real /usr/bin/nohup & /usr/bin/env (Battle.net client/cmd/Shield/H2-Mod + CB Launcher cold/warm/open + SIL_CLASSIC_QOS=0)"

# 11. Regression test for kit/launch.sh sil_wine_running + wait_wine_exit SIGPIPE
#     under `set -uo pipefail` (root cause of prewarmed Plutonium/MW3 termination
#     5.8 s after launcher handoff).
wine_running_src=$(sed -n '/^sil_wine_running() {/,/^}/p' "$root/kit/launch.sh")
wait_exit_src=$(sed -n '/^wait_wine_exit() {/,/^}/p' "$root/kit/launch.sh")
[ -n "$wine_running_src" ] || fail "could not extract sil_wine_running from kit/launch.sh"
[ -n "$wait_exit_src" ] || fail "could not extract wait_wine_exit from kit/launch.sh"
if printf '%s\n' "$wine_running_src" | grep -Eq 'rc=0;[[:space:]]*exit'; then
  fail "sil_wine_running must drain ps to EOF instead of early awk exit (SIGPIPE 141 under pipefail)"
fi
if grep -En 'ioreg.*awk.*exit\}|lsof.*head -1' "$root/kit/launch.sh"; then
  fail "kit/launch.sh still contains early-exit pipe under set -uo pipefail"
fi

# 11a. Large (>300 KB) ps stream SIGPIPE test + wait_wine_exit prewarm_active=1 flow
/bin/bash -uo pipefail -c '
  '"$wine_running_src"'
  '"$wait_exit_src"'

  # Emit a match on line 1 followed by 3500 filler lines (~350 KB >> 64 KB macOS pipe buffer).
  # An early awk exit causes ps to die with SIGPIPE (141) -> false under pipefail.
  poll_file="'"$tmp/ps-polls"'"
  events_file="'"$tmp/wait-events"'"
  : > "$poll_file"
  : > "$events_file"

  ps() {
    local count
    count=$(wc -l < "$poll_file" | tr -d " ")
    printf "poll\n" >> "$poll_file"
    if [ "$count" -lt 4 ]; then
      printf "C:\\plutonium\\bin\\plutonium-bootstrapper-win32.exe iw5mp C:\\mw3\n"
    else
      printf "/Applications/Siliconium.app/Contents/Resources/kit/payload/iw6/iw6-focus 0 wine iw6-restore.exe plutonium-bootstrapper-win32.exe\n"
    fi
    awk '\''BEGIN { for (i = 0; i < 3500; i++) printf "/usr/libexec/dummy-process-%04d --padding=0123456789abcdef0123456789abcdef0123456789abcdef\n", i }'\''
  }

  # Direct sil_wine_running check must return 0 (NOT 141)
  sil_wine_running '\''plutonium-bootstrapper-win32\.exe|plutonium-launcher-win32\.exe'\''
  rc=$?
  [ "$rc" -eq 0 ] || { echo "sil_wine_running returned $rc (expected 0)" >&2; exit 1; }

  # Now exercise wait_wine_exit with prewarm_active=1 and spawn=1 (exact MW3 online flow)
  prewarm_active=1
  WINEPREFIX="'"$tmp/fake-pfx"'"
  WINESERVER="'"$tmp/fake-wineserver"'"
  cat > "$WINESERVER" <<'\''EOF'\''
#!/bin/sh
printf "wineserver:%s\n" "$1" >> "'"$tmp/wait-events"'"
EOF
  chmod +x "$WINESERVER"
  release_displaymode() { printf "release_displaymode\n" >> "$events_file"; }
  mtld3d_save_cache() { printf "mtld3d_save_cache\n" >> "$events_file"; }
  stop_focus_helper() { printf "stop_focus_helper\n" >> "$events_file"; }
  prefix_wineserver_alive() { return 0; }
  reap_orphan_winedevices() { :; }
  sleep() { printf "sleep:%s\n" "$1" >> "$events_file"; }

  wait_wine_exit '\''plutonium-bootstrapper-win32\.exe|plutonium-launcher-win32\.exe'\'' 1

  # Must NOT have looped 20 times in the spawn wait (must have broken immediately on poll 1,
  # then waited in the `while` loop until poll 4 returned false, then restored display & killed wineserver).
  polls=$(wc -l < "$poll_file" | tr -d " ")
  [ "$polls" -eq 5 ] || { echo "unexpected poll count=$polls (expected 5: 1 direct + 1 spawn + 3 while)" >&2; exit 1; }
  grep -Fxq "sleep:1" "$events_file" || { echo "wait_wine_exit never waited in live-game loop" >&2; exit 1; }
  if grep -Fxq "sleep:0.25" "$events_file"; then
    echo "wait_wine_exit missed live game during spawn wait (SIGPIPE regression)" >&2
    exit 1
  fi
  grep -Fxq "release_displaymode" "$events_file" || exit 1
  grep -Fxq "wineserver:-k" "$events_file" || exit 1
' || fail "sil_wine_running / wait_wine_exit prewarm SIGPIPE regression test failed"

# 11b. Real host `ps -axww -o args=` test against an isolated dummy process
dummy_tag="sil-qos-test-dummy-iw5-$$.exe"
(exec -a "$dummy_tag" /bin/sleep 10) &
dummy_pid=$!
trap 'kill "$dummy_pid" 2>/dev/null || true; wait "$dummy_pid" 2>/dev/null || true; rm -rf "$tmp"' EXIT
/bin/bash -uo pipefail -c "
  $wine_running_src
  sil_wine_running '${dummy_tag//./\\.}'
" || fail "sil_wine_running failed on real host ps table under pipefail"
kill "$dummy_pid" 2>/dev/null || true
wait "$dummy_pid" 2>/dev/null || true
if /bin/bash -uo pipefail -c "
  $wine_running_src
  sil_wine_running '${dummy_tag//./\\.}'
"; then
  fail "sil_wine_running still matched exited dummy process"
fi
pass "kit/launch.sh sil_wine_running + wait_wine_exit prewarm SIGPIPE regression verified (mock >350 KB stream + real host ps)"

echo "ALL CLASSIC QOS TESTS PASSED"
