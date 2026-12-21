#!/usr/bin/env bash
set -euo pipefail

# Comprehensive Wave A1 unit + live Metal 4/3 integration verification suite for
# "Siliconium Metal Reflex":
#   - Pure static W^X, minos 15.0, strict codesign, zero MAP_JIT/mmap, zero
#     hard macOS 26+ MTL4 symbol imports, zero leaked /Users/ paths
#   - JIT GPU-backpressure wake math (GPU-bound, CPU-bound, depth 1 & 0,
#     <= 100 ms clamp, FPS cap dominance, SIL_REFLEX_JIT=0, bLowLatencyMode=0,
#     Cmd+Tab app_active=0, stale feedback/submit failsafe)
#   - Adaptive slack & GPU bubble backoff / saturation decay + underflow safety
#   - 500 ms MetalFX FG yield suppression & recovery
#   - Real NvAPI_D3D_GetLatency 64-frame chronological ring & fail-closed version
#   - 500 FPS splash-screen clamp (< 2500 us -> display refresh interval, preserving 300/360 FPS caps)
#   - Optional ProMotion / refresh thermal-state divisor cap (SIL_THERMAL_CAP)
#   - Mach Tier-0 QoS boost (TASK_OVERRIDE_QOS_POLICY + USER_INTERACTIVE) &
#     resign-active restore
#   - Halved mach_wait_until() + yield/pause precision accuracy
#   - Live end-to-end ARM64 Metal 4 + Metal 3 feedback tap + coexistence with
#     libdx12-direct-scanout-arm64.dylib + 1s debug telemetry line
#   - Live end-to-end x86_64 Rosetta NvAPI_D3D_GetLatency (0x1a587f9c) hook

root="$(cd "$(dirname "$0")/.." && pwd)"
kit="${KIT:-$root/kit}"

dylib_arm="$kit/payload/dx12/libdx12-reflex-sleep-arm64.dylib"
dylib_x64="$kit/payload/dx12/libdx12-reflex-sleep-x86_64.dylib"

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "PASS: $*"; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1. Pure static W^X, minos <= 15.0, strict codesign, zero MAP_JIT/mmap/MTL4 hard imports
for spec in \
  "arm64:$dylib_arm" \
  "x86_64:$dylib_x64"; do
  arch="${spec%%:*}"; bin="${spec#*:}"
  [ -f "$bin" ] || fail "missing dylib: $bin"
  lipo -verify_arch "$arch" "$bin" || fail "$bin wrong arch"
  otool -l "$bin" | grep -q 'minos 15.0' || fail "$bin missing minos 15.0"
  codesign --verify --strict "$bin" 2>/dev/null || fail "$bin codesign invalid"
  otool -L "$bin" | grep -qE 'Metal\.framework.*weak' || fail "$bin missing weak Metal.framework link"
  if nm -u "$bin" | grep -qE '(^|[[:space:]])_(mmap|mprotect|pthread_jit_write_protect)($|[[:space:]])|MAP_JIT|OBJC_CLASS_\$_MTL4'; then
    fail "$bin contains forbidden dynamic-JIT or hard macOS 26+ MTL4 import"
  fi
  if strings "$bin" | grep -q '/Users/'; then
    fail "$bin leaks /Users/ path"
  fi
done
pass "W^X / minos 15.0 / strict codesign / zero MAP_JIT / zero hard MTL4 imports (arm64 + x86_64)"

# 2. Pure C deterministic unit test suite (compiled & executed on BOTH arm64 and x86_64)
cat > "$tmp/unit_test.c" <<'EOF'
#define SIL_REFLEX_UNIT_TEST 1
#include "kit/tools/dx12-reflex-sleep.c"

#include <assert.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <sys/wait.h>

static void reset_all_state(void)
{
    g_debug_enabled = 0;
    g_fg_recovery_enabled = 1;
    g_jit_enabled = 1;
    g_auto_present_jit = 0;
    g_jit_depth = 0;
    g_boost_enabled = 1;
    g_splash_clamp_enabled = 1;
    g_thermal_cap_enabled = 0;
    atomic_store(&g_reflex_base_min_us, 0U);
    atomic_store(&g_reflex_min_interval_us, 0U);
    atomic_store(&g_reflex_low_latency, 0U);
    atomic_store(&g_reflex_boost_req, 0U);
    atomic_store(&g_app_active, 1);
    atomic_store(&g_thermal_state, 0);
    atomic_store(&g_display_hz, 160U);
    atomic_store(&g_display_hz_known, 1);
    atomic_store(&g_display_hz_env_locked, 0);
    atomic_store(&g_reflex_next_wake_ns, 0ULL);
    atomic_store(&g_reflex_last_sleep_ns, 0ULL);
    atomic_store(&g_reflex_last_fg_ns, 0ULL);
    atomic_store(&g_inflight_gen, 1ULL);
    atomic_store(&g_presents_in_flight, 0);
    atomic_store(&g_last_present_submit_ns, 0ULL);
    atomic_store(&g_last_gpu_end_ns, 0ULL);
    atomic_store(&g_last_gpu_feedback_ns, 0ULL);
    atomic_store(&g_gpu_feedback_count, 0ULL);
    atomic_store(&g_ewma_gpu_cadence_ns, 0ULL);
    atomic_store(&g_ewma_gpu_active_ns, 0ULL);
    atomic_store(&g_ewma_cpu_prep_ns, 0ULL);
    atomic_store(&g_bubble_bonus_ns, 0ULL);
    atomic_store(&g_bubble_count, 0ULL);
    atomic_store(&g_pending_sim_start_ns, 0ULL);
    atomic_store(&g_last_present_head_ns, 0ULL);
    atomic_store(&g_present_head_seen, 0);
    g_last_present_id = 0ULL;
    atomic_store(&g_pending_jit_slept, 0U);
    atomic_store(&g_frame_id_counter, 1ULL);
    g_cpu_q_head = 0U;
    g_cpu_q_tail = 0U;
    memset(g_inflight_frames, 0, sizeof(g_inflight_frames));
    memset(g_retired_present_ids, 0, sizeof(g_retired_present_ids));
    g_retired_pid_head = 0U;
    memset(g_settled_ok_frames, 0, sizeof(g_settled_ok_frames));
    g_settled_ok_head = 0U;
    memset(g_render_probes, 0, sizeof(g_render_probes));
    atomic_store(&g_render_probe_done_epoch, 0ULL);
    memset(g_lat_ring, 0, sizeof(g_lat_ring));
    g_lat_ring_head = 0U;
    g_lat_ring_count = 0U;
    g_prev_completed_gpu_end_ns = 0ULL;
    t_active_present_id = 0ULL;
    dx12_reflex_sync_task_boost();
    dx12_reflex_sync_thread_qos();
}

static void test_jit_wake_math(void)
{
    /* Verify default g_jit_depth == 0 (true Reflex JIT for D3DMetal in_flight == 1). */
    assert(g_jit_depth == 0);

    /* Verify slack math: clamp(cpu_prep / 4, 1.5 ms, 3.5 ms) + min(bonus, 2.5 ms). */
    assert(dx12_reflex_compute_slack_ns(4000000ULL, 0ULL) == DX12_REFLEX_SLACK_MIN_NS);
    assert(dx12_reflex_compute_slack_ns(8550000ULL, 0ULL) == 8550000ULL / 4ULL);
    assert(dx12_reflex_compute_slack_ns(10000000ULL, 0ULL) == 2500000ULL);
    assert(dx12_reflex_compute_slack_ns(22000000ULL, 0ULL) == DX12_REFLEX_SLACK_BASE_MAX_NS);
    /* Bubble bonus MUST add cleanly on top of base max up to DX12_REFLEX_SLACK_MAX_NS. */
    assert(dx12_reflex_compute_slack_ns(22000000ULL, 1000000ULL) == DX12_REFLEX_SLACK_BASE_MAX_NS + 1000000ULL);
    assert(dx12_reflex_compute_slack_ns(22000000ULL, 9000000ULL) == DX12_REFLEX_SLACK_MAX_NS);

    Dx12JitInputs in;
    memset(&in, 0, sizeof(in));
    const uint64_t T0 = 10000000000ULL; /* 10.0 s */
    in.now_ns                 = T0;
    in.fps_cap_deadline_ns    = 0ULL;
    in.low_latency_mode       = 1U;
    in.jit_enabled            = 1;
    in.jit_depth              = 0;                /* default true Reflex JIT */
    in.app_active             = 1;
    in.fg_active              = 0;
    in.presents_in_flight     = 1;                /* D3DMetal steady-state (1 active on GPU) */
    in.last_gpu_end_ns        = T0;               /* previous frame just finished */
    in.last_gpu_feedback_ns   = T0;               /* fresh */
    in.last_present_submit_ns = T0 - 18000000ULL; /* fresh */
    in.gpu_cadence_ns         = 28000000ULL;      /* 28 ms true BO7 GPU cadence */
    in.cpu_prep_ns            = 8550000ULL;       /* 8.55 ms real BO7 cpu_prep */
    in.bubble_bonus_ns        = 0ULL;

    int used_jit = 0;

    /* 1. Default depth=0, in_flight=1 (BO7 steady state): wakes ~17.3 ms later! */
    uint64_t bo7_slack = dx12_reflex_compute_slack_ns(in.cpu_prep_ns, 0ULL);
    uint64_t wake_if1 = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1);
    assert(wake_if1 == T0 + 28000000ULL - (8550000ULL + bo7_slack));

    /* 1a. Metal feedback callback-delay invariance: if callback for frame N-1 has not
     *     fired yet (in_flight=2, last_gpu_end=T0-28ms), wake deadline is IDENTICAL! */
    in.presents_in_flight = 2;
    in.last_gpu_end_ns = T0 - 28000000ULL;
    uint64_t wake_race = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1 && wake_race == wake_if1);

    /* 1b. Stale last_gpu_end_ns (> 2x cadence ago) with in_flight=1 anchors to
     *     last_present_submit_ns (recent submit honors elapsed GPU time; overdue sleeps 0). */
    in.presents_in_flight = 1;
    in.last_gpu_end_ns = T0 - 100000000ULL;
    in.last_present_submit_ns = T0 - 5000000ULL; /* submitted 5 ms ago */
    uint64_t wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1);
    assert(wake == in.last_present_submit_ns + 28000000ULL - (8550000ULL + bo7_slack));
    in.last_present_submit_ns = T0 - 30000000ULL; /* already overdue (> 28 ms) -> sleep 0 */
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);

    /* 1c. Stale last_gpu_end_ns with depth=1, in_flight=2 falls back cleanly to now_ns */
    in.jit_depth = 1;
    in.presents_in_flight = 2;
    in.gpu_cadence_ns = 20000000ULL;
    in.cpu_prep_ns = 4000000ULL;
    in.last_present_submit_ns = T0 - 500000ULL;
    uint64_t slack = dx12_reflex_compute_slack_ns(in.cpu_prep_ns, 0ULL);
    assert(slack == DX12_REFLEX_SLACK_MIN_NS);
    in.last_gpu_end_ns = T0 - 2000000ULL;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1);
    assert(wake == in.last_gpu_end_ns + 20000000ULL - (4000000ULL + slack));
    in.last_gpu_end_ns = T0 - 45000000ULL;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1);
    assert(wake == T0 + 20000000ULL - (4000000ULL + slack));
    in.last_gpu_end_ns = T0 - 2000000ULL;

    /* 2. Concurrent feedback timestamp slightly > now_ns (multi-core ordering) stays fresh */
    in.last_gpu_feedback_ns = T0 + 500ULL;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1 && wake > T0);
    in.last_gpu_feedback_ns = T0 - 2000000ULL;

    /* 3. Optional depth=1 with in_flight=1: allows 1 queued frame -> sleeps 0 ns */
    in.presents_in_flight = 1;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);

    /* 4. depth=0 with in_flight=1: wakes before current GPU frame ends */
    in.jit_depth = 0;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1);
    assert(wake == in.last_gpu_end_ns + 20000000ULL - (4000000ULL + slack));
    in.jit_depth = 1;
    in.presents_in_flight = 2;

    /* 5. CPU-bound (cpu_prep > gpu_cadence): sleeps 0 ns */
    in.cpu_prep_ns = 22000000ULL;
    assert(dx12_reflex_compute_slack_ns(in.cpu_prep_ns, 0ULL) == DX12_REFLEX_SLACK_BASE_MAX_NS);
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
    in.cpu_prep_ns = 4000000ULL;

    /* 6. Sanity clamp <= 100 ms */
    in.gpu_cadence_ns = 150000000ULL;
    in.presents_in_flight = 3;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1 && wake == T0 + DX12_REFLEX_JIT_MAX_SLEEP_NS);
    in.gpu_cadence_ns = 20000000ULL;
    in.presents_in_flight = 2;

    /* 7. FPS cap deadline dominates when stricter than JIT */
    in.fps_cap_deadline_ns = T0 + 30000000ULL;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == T0 + 30000000ULL);
    in.fps_cap_deadline_ns = T0 + 5000000ULL;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 1 && wake == in.last_gpu_end_ns + 20000000ULL - (4000000ULL + slack));
    in.fps_cap_deadline_ns = 0ULL;

    /* 8. FG 500 ms yield suppression */
    in.fg_active = 1;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
    in.fg_active = 0;

    /* 9. Focus-loss (Cmd+Tab), SIL_REFLEX_JIT=0, bLowLatencyMode=0, stale feedback/submit */
    in.app_active = 0;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
    in.app_active = 1;

    in.jit_enabled = 0;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
    in.jit_enabled = 1;

    in.low_latency_mode = 0U;
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
    in.low_latency_mode = 1U;

    in.last_gpu_feedback_ns = T0 - 1000000001ULL; /* > 1 s stale */
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
    in.last_gpu_feedback_ns = T0 - 1000000ULL;

    in.last_present_submit_ns = T0 - 500000001ULL; /* > 500 ms stale */
    wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
    assert(used_jit == 0 && wake == 0ULL);
}

static void push_fake_cpu_frame(uint64_t fid, uint64_t sim_ns, uint64_t pres_start_ns,
                                uint64_t pres_end_ns, uint8_t jit_slept)
{
    os_unfair_lock_lock(&g_telemetry_lock);
    PendingFrameRecord *slot = &g_cpu_frame_q[g_cpu_q_tail & (DX12_CPU_FRAME_Q_SZ - 1U)];
    memset(slot, 0, sizeof(*slot));
    slot->frame_id = fid;
    slot->sim_start_ns = sim_ns;
    slot->present_start_ns = pres_start_ns;
    slot->present_end_ns = pres_end_ns;
    slot->jit_slept = jit_slept;
    g_cpu_q_tail++;
    os_unfair_lock_unlock(&g_telemetry_lock);
}

static void test_bubble_backoff_and_underflow(void)
{
    reset_all_state();
    uint64_t t = 50000000000ULL;

    /* Frame 1: seed baseline (no previous completed GPU end) */
    push_fake_cpu_frame(1, t - 4000000ULL, t - 500000ULL, t, 1);
    dx12_reflex_on_gpu_present_submitted(1, t);
    assert(atomic_load(&g_presents_in_flight) == 1);
    dx12_reflex_on_gpu_present_completed(1, t + 1000000ULL, t + 17000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 16000000ULL);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 16000000ULL);
    assert(atomic_load(&g_bubble_bonus_ns) == 0ULL);

    /* Extra completion callback must NEVER underflow presents_in_flight negative! */
    dx12_reflex_on_gpu_present_completed(999, t + 18000000ULL, t + 19000000ULL, 1);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 16000000ULL); /* error sample ignored */
    assert(atomic_load(&g_ewma_gpu_active_ns) == 16000000ULL);

    /* Frame 2: JIT slept and GPU had a 1.0 ms bubble (> 0.3 ms) -> bonus nudges +250 us,
     * AND cadence stays 16 ms (idle gap MUST NOT inflate g_ewma_gpu_cadence_ns!). */
    uint64_t t2 = t + 18000000ULL;
    push_fake_cpu_frame(2, t2 - 4000000ULL, t2 - 500000ULL, t2, 1);
    dx12_reflex_on_gpu_present_submitted(2, t2);
    dx12_reflex_on_gpu_present_completed(2, t + 18000000ULL, t + 34000000ULL, 0); /* 1.0 ms after 17ms */
    assert(atomic_load(&g_bubble_count) == 1ULL);
    assert(atomic_load(&g_bubble_bonus_ns) == DX12_REFLEX_BUBBLE_STEP_UP_NS);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 16000000ULL);

    /* Frame 3: Non-JIT gap (e.g. FPS-capped 5 ms gap) must NOT inflate bubble bonus OR cadence */
    uint64_t t3 = t + 39000000ULL;
    push_fake_cpu_frame(3, t3 - 4000000ULL, t3 - 500000ULL, t3, 0);
    dx12_reflex_on_gpu_present_submitted(3, t3);
    dx12_reflex_on_gpu_present_completed(3, t + 39000000ULL, t + 55000000ULL, 0);
    assert(atomic_load(&g_bubble_count) == 1ULL);
    assert(atomic_load(&g_bubble_bonus_ns) == DX12_REFLEX_BUBBLE_STEP_UP_NS);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 16000000ULL);

    /* Frame 4..13: Saturated frames (gap <= 300 us) decay bonus -25 us/frame back to 0 */
    uint64_t cur_end = t + 55000000ULL;
    for (uint64_t seq = 4; seq <= 13; seq++) {
        dx12_reflex_on_gpu_present_submitted(seq, cur_end);
        dx12_reflex_on_gpu_present_completed(seq, cur_end + 50000ULL, cur_end + 16050000ULL, 0);
        cur_end += 16050000ULL;
    }
    assert(atomic_load(&g_bubble_bonus_ns) == 0ULL);

    /* Overlapping split-queue cadence separation + split-queue bubble detection:
     * Feed 24 BO7-style split-queue frames with 49 ms overlapping gpu_active and 28 ms cadence. */
    reset_all_state();
    uint64_t sq_end = 80000000000ULL;
    for (uint64_t seq = 1; seq <= 24; seq++) {
        uint64_t sim_ns = sq_end - 56000000ULL;
        uint64_t sub_ns = sim_ns + 8500000ULL;
        uint64_t ren_ns = sq_end - 49000000ULL; /* overlaps prev_end by 21 ms! */
        uint64_t pres_ns = sq_end - 200000ULL;
        push_fake_cpu_frame(seq, sim_ns, sub_ns - 100000ULL, sub_ns, 0);
        dx12_reflex_on_gpu_present_submitted(seq, sub_ns);
        dx12_reflex_on_gpu_present_completed_ex(seq, ren_ns, pres_ns, sq_end, 0);
        sq_end += 28000000ULL;
    }
    uint64_t cad = atomic_load(&g_ewma_gpu_cadence_ns);
    uint64_t act = atomic_load(&g_ewma_gpu_active_ns);
    assert(cad >= 27500000ULL && cad <= 28500000ULL); /* true ~28 ms cadence, NOT 49 ms! */
    assert(act >= 48000000ULL && act <= 50000000ULL); /* active span still ~49 ms */
    assert(atomic_load(&g_bubble_count) == 0ULL);

    /* Split-queue late-submit bubble (render_start overlapped prev_end, yet CPU submitted
     * 1 ms AFTER prev_end following a JIT sleep and cadence widened to 30 ms): MUST bump
     * bubble_bonus_ns and MUST NOT inflate g_ewma_gpu_cadence_ns! */
    uint64_t prev_end_sq = sq_end - 28000000ULL;
    uint64_t late_sub = prev_end_sq + 1000000ULL;
    uint64_t wide_end = prev_end_sq + 30000000ULL;
    uint64_t cad_before = atomic_load(&g_ewma_gpu_cadence_ns);
    push_fake_cpu_frame(25, prev_end_sq - 8000000ULL, late_sub - 100000ULL, late_sub, 1);
    dx12_reflex_on_gpu_present_submitted(25, late_sub);
    dx12_reflex_on_gpu_present_completed_ex(25, prev_end_sq - 1000000ULL, wide_end - 200000ULL, wide_end, 0);
    assert(atomic_load(&g_bubble_count) == 1ULL);
    assert(atomic_load(&g_bubble_bonus_ns) == DX12_REFLEX_BUBBLE_STEP_UP_NS);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == cad_before);

    /* Splash-screen / CPU-bound idle gap (6.25 ms cap, 0.3 ms GPU): cadence tracks 0.3 ms, NOT 6.25 ms! */
    reset_all_state();
    uint64_t sp_t = 90000000000ULL;
    for (uint64_t seq = 1; seq <= 20; seq++) {
        dx12_reflex_on_gpu_present_submitted(seq, sp_t);
        dx12_reflex_on_gpu_present_completed(seq, sp_t + 100000ULL, sp_t + 400000ULL, 0); /* 0.3 ms GPU */
        sp_t += 6250000ULL; /* 160 FPS cap */
    }
    assert(atomic_load(&g_ewma_gpu_cadence_ns) <= 400000ULL);
}

static void test_get_latency_struct_and_ring(void)
{
    reset_all_state();

    /* Fail-closed version check: invalid versions must NOT touch a single byte! */
    NvLatencyResultParamsV1 bad;
    memset(&bad, 0x5a, sizeof(bad));
    bad.version = 0x13c27U;
    assert(dx12_nvapi_get_latency_c(NULL, &bad) == -1);
    assert(dx12_nvapi_get_latency_c(NULL, NULL) == -1);
    for (size_t i = 4; i < sizeof(bad); i++) {
        assert(((const uint8_t *)&bad)[i] == 0x5a);
    }

    /* Feed 10 frames and verify oldest->newest alignment ending at index 63 */
    uint64_t t = 20000000000ULL;
    for (uint64_t i = 1; i <= 10; i++) {
        push_fake_cpu_frame(100 + i, t, t + 3000000ULL, t + 3500000ULL, 1);
        dx12_reflex_on_gpu_present_submitted(i, t + 4000000ULL);
        dx12_reflex_on_gpu_present_completed(i, t + 5000000ULL, t + 21000000ULL, 0);
        t += 16000000ULL;
    }

    NvLatencyResultParamsV1 res;
    memset(&res, 0xcc, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    for (int i = 0; i < 54; i++) assert(res.frameReport[i].frameID == 0ULL);
    for (int i = 0; i < 32; i++) assert(res.rsvd[i] == 0xcc);
    assert(res.frameReport[54].frameID == 101ULL);
    assert(res.frameReport[63].frameID == 110ULL);
    const NvLatencyFrameReport *last = &res.frameReport[63];
    assert(last->simStartTime > 0ULL);
    assert(last->simStartTime <= last->presentStartTime);
    assert(last->presentStartTime <= last->presentEndTime);
    assert(last->presentEndTime <= last->gpuRenderStartTime);
    assert(last->gpuRenderStartTime <= last->gpuRenderEndTime);
    assert(last->gpuActiveRenderTimeUs == 16000U);
    assert(last->gpuFrameTimeUs == 16000U);

    /* Wraparound past 64 frames (total 100 frames): oldest at [0], newest at [63] */
    for (uint64_t i = 11; i <= 100; i++) {
        push_fake_cpu_frame(100 + i, t, t + 2000000ULL, t + 2500000ULL, 0);
        dx12_reflex_on_gpu_present_submitted(i, t + 3000000ULL);
        dx12_reflex_on_gpu_present_completed(i, t + 4000000ULL, t + 14000000ULL, 0);
        t += 10000000ULL;
    }
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[0].frameID == 137ULL);
    assert(res.frameReport[63].frameID == 200ULL);
}

static void test_causal_render_start_and_split_queue_monotonicity(void)
{
    reset_all_state();
    const uint64_t T = 30000000000ULL;

    /* 1. Causal rejection: poisoned render_start_ns (< rec.sim_start_ns) from a stray
     *    post-Present CommitSignalFeedback CB MUST fall back to present_start_ns! */
    push_fake_cpu_frame(501ULL, T + 10000000ULL, T + 14000000ULL, T + 14500000ULL, 1);
    dx12_reflex_on_gpu_present_submitted(1ULL, T + 14600000ULL);
    dx12_reflex_on_gpu_present_completed_ex(1ULL,
                                            T + 5000000ULL,   /* poisoned < sim_start (10ms) */
                                            T + 15000000ULL,  /* valid present CB start */
                                            T + 27000000ULL,  /* GPU end */
                                            0);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 12000000ULL); /* 27ms - 15ms, NOT 22ms! */
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 12000000ULL);

    NvLatencyResultParamsV1 res;
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    const NvLatencyFrameReport *r1 = &res.frameReport[63];
    assert(r1->frameID == 501ULL);
    assert(r1->gpuRenderStartTime == (T + 15000000ULL) / 1000ULL);
    assert(r1->gpuActiveRenderTimeUs == 12000U);

    /* 2. Normal split-queue DX12 frame where GPU rendering starts BEFORE Present1():
     *    sim=10ms, gpu_start=12ms, pres_start=14ms, pres_end=14.5ms, submit=14.6ms, gpu_end=28ms.
     *    Verify ALL NVAPI stage intervals stay strictly monotonic (no driverEnd < driverStart!). */
    const uint64_t T2 = T + 30000000ULL;
    push_fake_cpu_frame(502ULL, T2 + 10000000ULL, T2 + 14000000ULL, T2 + 14500000ULL, 1);
    dx12_reflex_on_gpu_present_submitted(2ULL, T2 + 14600000ULL);
    dx12_reflex_on_gpu_present_completed_ex(2ULL,
                                            T2 + 12000000ULL, /* valid render start (< pres_start!) */
                                            T2 + 26000000ULL, /* present CB start */
                                            T2 + 28000000ULL, /* GPU end */
                                            0);
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    const NvLatencyFrameReport *r2 = &res.frameReport[63];
    assert(r2->frameID == 502ULL);
    assert(r2->simStartTime == (T2 + 10000000ULL) / 1000ULL);
    assert(r2->presentStartTime == (T2 + 14000000ULL) / 1000ULL);
    assert(r2->presentEndTime == (T2 + 14500000ULL) / 1000ULL);
    assert(r2->gpuRenderStartTime == (T2 + 12000000ULL) / 1000ULL);
    assert(r2->gpuRenderEndTime == (T2 + 28000000ULL) / 1000ULL);
    assert(r2->gpuActiveRenderTimeUs == 16000U);
    assert(r2->simStartTime <= r2->simEndTime);
    assert(r2->renderSubmitStartTime <= r2->renderSubmitEndTime);
    assert(r2->presentStartTime <= r2->presentEndTime);
    assert(r2->presentEndTime <= r2->gpuRenderEndTime);
    assert(r2->simStartTime <= r2->driverStartTime);
    assert(r2->driverStartTime <= r2->driverEndTime);
    assert(r2->driverEndTime <= r2->osRenderQueueStartTime);
    assert(r2->osRenderQueueStartTime <= r2->osRenderQueueEndTime);
    assert(r2->osRenderQueueEndTime <= r2->gpuRenderStartTime);
    assert(r2->gpuRenderStartTime <= r2->gpuRenderEndTime);

    /* 3. Render-probe ring immunity: empty <50 us CommitSignalFeedback CB is dropped,
     *    pre-Sleep 100 us cleanup CB does NOT overwrite or block the real post-Sleep render CB! */
    const uint64_t T3 = T + 60000000ULL;
    atomic_store(&g_reflex_last_sleep_ns, T3 + 10000000ULL);
    atomic_store(&g_pending_sim_start_ns, 0ULL); /* Sleep has not exited yet for frame 3 */
    /* Probe A: 20 us empty CommitSignalFeedback fence CB -> ignored (<50 us) */
    dx12_reflex_on_gpu_render_probe(3ULL, T3 + 1000000ULL, T3 + 1020000ULL);
    assert(dx12_reflex_epoch_has_render_probe(3ULL) == 0);
    /* Probe B: 100 us pre-Sleep leftover cleanup CB -> stored, does NOT mark epoch done */
    dx12_reflex_on_gpu_render_probe(3ULL, T3 + 5000000ULL, T3 + 5100000ULL);
    assert(dx12_reflex_epoch_has_render_probe(3ULL) == 0);
    /* Frame 3 Sleep exits at T3+10ms -> real render CB starts at T3+11ms (15 ms dur) */
    atomic_store(&g_pending_sim_start_ns, T3 + 10000000ULL);
    dx12_reflex_on_gpu_render_probe(3ULL, T3 + 11000000ULL, T3 + 26000000ULL);
    assert(dx12_reflex_epoch_has_render_probe(3ULL) == 1);

    push_fake_cpu_frame(503ULL, T3 + 10000000ULL, T3 + 14000000ULL, T3 + 14500000ULL, 1);
    os_unfair_lock_lock(&g_telemetry_lock);
    g_cpu_frame_q[(g_cpu_q_tail - 1U) & (DX12_CPU_FRAME_Q_SZ - 1U)].has_sleep_sim = 1U;
    os_unfair_lock_unlock(&g_telemetry_lock);
    dx12_reflex_on_gpu_present_submitted(3ULL, T3 + 14600000ULL);
    /* Present CB itself is a tiny 200 us blit at T3+26.8ms..T3+27.0ms -> must merge T3+11ms render start! */
    dx12_reflex_on_gpu_present_completed(3ULL, T3 + 26800000ULL, T3 + 27000000ULL, 0);
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    const NvLatencyFrameReport *r3 = &res.frameReport[63];
    assert(r3->frameID == 503ULL);
    assert(r3->gpuRenderStartTime == (T3 + 11000000ULL) / 1000ULL);
    assert(r3->gpuRenderEndTime == (T3 + 27000000ULL) / 1000ULL);
    assert(r3->gpuActiveRenderTimeUs == 16000U); /* true 16ms frame, NOT 200us blit and NOT 22ms pre-Sleep! */
    assert(r3->driverStartTime <= r3->driverEndTime);
    assert(r3->driverEndTime <= r3->gpuRenderStartTime);
}

static void test_depth1_no_sawtooth_simulation(void)
{
    /* Closed-loop 60-frame simulation of 16 ms GPU / 4 ms CPU (with deterministic +/-0.5 ms
     * jitter) verifying depth=1 anchored to last_gpu_end_ns produces razor-flat ~16 ms cadence
     * with ZERO 2x (~31 ms) sawtooth hitches and 0% FPS loss. */
    uint64_t gpu_end_q[16];
    int q_head = 0, q_tail = 0;
    uint64_t now = 1000000000ULL;
    uint64_t last_gpu_end = now; /* previous frame completed at t=0 */
    uint64_t last_fb = now;
    uint64_t last_sub = now;
    uint64_t gpu_ewma = 16000000ULL;
    uint64_t cpu_ewma = 4000000ULL;
    uint64_t prev_wake = 0ULL;
    double max_dt_ms = 0.0;
    double sum_dt_ms = 0.0;
    int dt_cnt = 0;
    int max_inflight = 0;

    for (int f = 0; f < 60; f++) {
        /* Drain any GPU frames already completed by `now`. */
        while (q_head != q_tail && gpu_end_q[q_head & 15] <= now) {
            last_gpu_end = gpu_end_q[q_head & 15];
            last_fb = last_gpu_end;
            q_head++;
        }
        int inflight = q_tail - q_head;
        if (f >= 4 && inflight > max_inflight) max_inflight = inflight;

        Dx12JitInputs in;
        memset(&in, 0, sizeof(in));
        in.now_ns                 = now;
        in.low_latency_mode       = 1U;
        in.jit_enabled            = 1;
        in.jit_depth              = 1;
        in.app_active             = 1;
        in.presents_in_flight     = inflight;
        in.last_gpu_end_ns        = last_gpu_end;
        in.last_gpu_feedback_ns   = last_fb;
        in.last_present_submit_ns = last_sub;
        in.gpu_cadence_ns         = gpu_ewma;
        in.cpu_prep_ns            = cpu_ewma;

        int used_jit = 0;
        uint64_t wake = dx12_reflex_compute_jit_wake_ns(&in, &used_jit);
        if (wake > now) {
            now = wake;
            while (q_head != q_tail && gpu_end_q[q_head & 15] <= now) {
                last_gpu_end = gpu_end_q[q_head & 15];
                last_fb = last_gpu_end;
                q_head++;
            }
        }
        if (f >= 6 && prev_wake > 0ULL) {
            double dt_ms = (double)(now - prev_wake) / 1e6;
            if (dt_ms > max_dt_ms) max_dt_ms = dt_ms;
            sum_dt_ms += dt_ms;
            dt_cnt++;
        }
        prev_wake = now;

        /* Deterministic jitter in [-500 us, +500 us]. */
        int64_t cj = (((f * 37) % 11) - 5) * 100000LL;
        int64_t gj = (((f * 53) % 11) - 5) * 100000LL;
        uint64_t cpu_dur = (uint64_t)(4000000LL + cj);
        uint64_t gpu_dur = (uint64_t)(16000000LL + gj);
        now += cpu_dur;
        last_sub = now;
        cpu_ewma = (cpu_ewma * 7ULL + cpu_dur) / 8ULL;

        uint64_t prev_end = (q_head != q_tail) ? gpu_end_q[(q_tail - 1) & 15] : last_gpu_end;
        uint64_t g_start = (now > prev_end) ? now : prev_end;
        uint64_t g_end = g_start + gpu_dur;
        gpu_end_q[q_tail & 15] = g_end;
        q_tail++;
        gpu_ewma = (gpu_ewma * 7ULL + gpu_dur) / 8ULL;
    }

    double avg_dt_ms = sum_dt_ms / (double)dt_cnt;
    assert(max_dt_ms <= 20.0); /* Old max(last_gpu_end, now) spiked to ~31.3 ms! */
    assert(avg_dt_ms >= 15.2 && avg_dt_ms <= 16.8);
    assert(max_inflight <= 3);
}

typedef struct {
    double fps;
    double p95_ms;
    double p99_ms;
    double max_normal_ms;
    double sim_to_gpu_mean_ms;
    double jit_sleep_mean_ms;
    double end_gpu_cad_ms;
    double end_gpu_act_ms;
    uint64_t bubbles;
} Bo7SimResult;

typedef struct {
    uint64_t seq;
    uint64_t sim_start_ns;
    uint64_t gpu_submit_ns;
    uint64_t render_start_ns;
    uint64_t gpu_end_ns;
    uint8_t  jit_slept;
} SimInflight;

static Bo7SimResult run_bo7_closed_loop_sim(int use_jit,
                                            uint64_t cpu_base_ns,
                                            int64_t cpu_jit_min_ns,
                                            int64_t cpu_jit_max_ns,
                                            uint64_t tbdr_overlap_ns)
{
    reset_all_state();
    const int N = 400;
    const int WARMUP = 40;
    SimInflight q[16];
    int q_head = 0, q_tail = 0;
    uint64_t all_gpu_ends[512];
    uint64_t intervals_us[512];
    int iv_cnt = 0;
    double sim_to_gpu_sum_ms = 0.0;
    int stg_cnt = 0;
    double jit_sleep_sum_ms = 0.0;
    int js_cnt = 0;
    double max_normal_ms = 0.0;

    uint64_t now = 10000000000ULL; /* 10 s */
    uint64_t prev_true_end = 0ULL;
    uint64_t cpu_ewma = 0ULL;

    for (int i = 0; i < N; i++) {
        /* BO7 DXGI 2-frame fence: CPU cannot enter Sleep(i) until Frame(i-2) finished on GPU. */
        if (i >= 2 && now < all_gpu_ends[i - 2]) {
            now = all_gpu_ends[i - 2];
        }

        /* Simulate periodic 0.5% Metal callback delay race where callback for Frame(i-2)
         * arrives 0.2 ms after DXGI fence unblocks (so in_flight transiently reads 2). */
        int cb_race = ((i % 200) == 100);
        while (q_head != q_tail && q[q_head & 15].gpu_end_ns <= now) {
            if (cb_race && (q_tail - q_head) == 2 && q[q_head & 15].gpu_end_ns + 500000ULL >= now) {
                break;
            }
            SimInflight fr = q[q_head & 15];
            q_head++;
            dx12_reflex_on_gpu_present_completed_ex(fr.seq, fr.render_start_ns,
                                                    fr.gpu_end_ns - 200000ULL,
                                                    fr.gpu_end_ns, 0);
            if ((int)fr.seq > WARMUP) {
                sim_to_gpu_sum_ms += (double)(fr.gpu_end_ns - fr.sim_start_ns) / 1e6;
                stg_cnt++;
            }
        }

        uint64_t slept_ns = 0ULL;
        uint8_t used_jit_flag = 0U;
        if (use_jit) {
            Dx12JitInputs jin;
            memset(&jin, 0, sizeof(jin));
            jin.now_ns                 = now;
            jin.low_latency_mode       = 1U;
            jin.jit_enabled            = 1;
            jin.jit_depth              = g_jit_depth; /* default 0 */
            jin.app_active             = 1;
            jin.fg_active              = 0;
            jin.presents_in_flight     = atomic_load(&g_presents_in_flight);
            jin.last_gpu_end_ns        = atomic_load(&g_last_gpu_end_ns);
            /* Simulated clock freshness mirrors live CLOCK_UPTIME_RAW callback time */
            jin.last_gpu_feedback_ns   = (atomic_load(&g_last_gpu_end_ns) != 0ULL) ? atomic_load(&g_last_gpu_end_ns) : 0ULL;
            jin.last_present_submit_ns = atomic_load(&g_last_present_submit_ns);
            jin.gpu_cadence_ns         = atomic_load(&g_ewma_gpu_cadence_ns);
            jin.cpu_prep_ns            = cpu_ewma;
            jin.bubble_bonus_ns        = atomic_load(&g_bubble_bonus_ns);

            int uj = 0;
            uint64_t target = dx12_reflex_compute_jit_wake_ns(&jin, &uj);
            if (uj && target > now) {
                /* Simulate halved mach_wait_until + early abort if in_flight drops to 0. */
                uint64_t cur = now;
                while (cur < target) {
                    uint64_t rem = target - cur;
                    uint64_t step = (rem > DX12_REFLEX_HALVE_STOP_NS) ? (rem >> 1) : rem;
                    if (step > DX12_REFLEX_SLEEP_CHUNK_NS) step = DX12_REFLEX_SLEEP_CHUNK_NS;
                    cur += step;
                    while (q_head != q_tail && q[q_head & 15].gpu_end_ns <= cur) {
                        SimInflight fr = q[q_head & 15];
                        q_head++;
                        dx12_reflex_on_gpu_present_completed_ex(fr.seq, fr.render_start_ns,
                                                                fr.gpu_end_ns - 200000ULL,
                                                                fr.gpu_end_ns, 0);
                        if ((int)fr.seq > WARMUP) {
                            sim_to_gpu_sum_ms += (double)(fr.gpu_end_ns - fr.sim_start_ns) / 1e6;
                            stg_cnt++;
                        }
                    }
                    if (atomic_load(&g_presents_in_flight) <= 0) break;
                }
                slept_ns = cur - now;
                now = cur;
                used_jit_flag = (slept_ns > 0ULL) ? 1U : 0U;
            }
        }
        if (i >= WARMUP) {
            jit_sleep_sum_ms += (double)slept_ns / 1e6;
            js_cnt++;
        }

        uint64_t sim_start = now;
        /* Deterministic pseudo-random jitter matching BO7 telemetry */
        uint64_t h1 = (uint64_t)((i * 2654435761U) ^ (i * 40503U));
        uint64_t h2 = (uint64_t)((i * 2246822519U) ^ (i * 3266489917U));
        int64_t cspan = cpu_jit_max_ns - cpu_jit_min_ns + 1LL;
        int64_t cj = cpu_jit_min_ns + (int64_t)(h1 % (uint64_t)cspan);
        uint64_t cpu_dur = (uint64_t)((int64_t)cpu_base_ns + cj);
        if (cpu_ewma == 0ULL) {
            cpu_ewma = cpu_dur;
        } else if (cpu_dur > cpu_ewma) {
            cpu_ewma = (cpu_ewma * 3ULL + cpu_dur) / 4ULL;
        } else {
            cpu_ewma = (cpu_ewma * 7ULL + cpu_dur) / 8ULL;
        }

        int64_t gj = (int64_t)(h2 % 1600001ULL) - 800000LL; /* +/- 0.8 ms */
        uint64_t gpu_work = (uint64_t)(28000000LL + gj);
        int is_hitch = (i == 220); /* single 52 ms BO7 streaming/effect spike */
        if (is_hitch) gpu_work = 52000000ULL;

        uint64_t early_cb = sim_start + (cpu_dur * 78ULL) / 100ULL;
        now += cpu_dur;
        uint64_t gpu_submit = now;

        uint64_t gpu_exec_start = gpu_submit;
        if (prev_true_end > 0ULL) {
            uint64_t ready = gpu_submit + tbdr_overlap_ns;
            gpu_exec_start = (ready > prev_true_end) ? ready : prev_true_end;
        }
        uint64_t gpu_end = gpu_exec_start + gpu_work;
        /* Metal 4 split-queue: early render CB starts on GPU while previous frame finishes ->
         * without JIT, gpu_end - render_start spans ~49 ms across overlapping frames! */
        uint64_t render_start = (prev_true_end > 0ULL && early_cb < prev_true_end)
                                    ? early_cb
                                    : gpu_exec_start;

        uint64_t seq = (uint64_t)(i + 1);
        push_fake_cpu_frame(seq, sim_start, gpu_submit - 100000ULL, gpu_submit, used_jit_flag);
        dx12_reflex_on_gpu_present_submitted(seq, gpu_submit);

        all_gpu_ends[i] = gpu_end;
        if (prev_true_end > 0ULL && i >= WARMUP) {
            uint64_t iv_ns = gpu_end - prev_true_end;
            intervals_us[iv_cnt++] = iv_ns / 1000ULL;
            if (!is_hitch && (double)iv_ns / 1e6 > max_normal_ms) {
                max_normal_ms = (double)iv_ns / 1e6;
            }
        }
        prev_true_end = gpu_end;

        q[q_tail & 15].seq = seq;
        q[q_tail & 15].sim_start_ns = sim_start;
        q[q_tail & 15].gpu_submit_ns = gpu_submit;
        q[q_tail & 15].render_start_ns = render_start;
        q[q_tail & 15].gpu_end_ns = gpu_end;
        q[q_tail & 15].jit_slept = used_jit_flag;
        q_tail++;
    }

    while (q_head != q_tail) {
        SimInflight fr = q[q_head & 15];
        q_head++;
        dx12_reflex_on_gpu_present_completed_ex(fr.seq, fr.render_start_ns,
                                                fr.gpu_end_ns - 200000ULL,
                                                fr.gpu_end_ns, 0);
        if ((int)fr.seq > WARMUP) {
            sim_to_gpu_sum_ms += (double)(fr.gpu_end_ns - fr.sim_start_ns) / 1e6;
            stg_cnt++;
        }
    }

    uint64_t sum_us = 0ULL;
    for (int k = 0; k < iv_cnt; k++) sum_us += intervals_us[k];
    insertion_sort_u64(intervals_us, (uint32_t)iv_cnt);

    Bo7SimResult r;
    r.fps                = 1e6 / ((double)sum_us / (double)iv_cnt);
    r.p95_ms             = (double)intervals_us[(iv_cnt * 95) / 100] / 1000.0;
    r.p99_ms             = (double)intervals_us[(iv_cnt * 99) / 100] / 1000.0;
    r.max_normal_ms      = max_normal_ms;
    r.sim_to_gpu_mean_ms = sim_to_gpu_sum_ms / (double)stg_cnt;
    r.jit_sleep_mean_ms  = jit_sleep_sum_ms / (double)js_cnt;
    r.end_gpu_cad_ms     = (double)atomic_load(&g_ewma_gpu_cadence_ns) / 1e6;
    r.end_gpu_act_ms     = (double)atomic_load(&g_ewma_gpu_active_ns) / 1e6;
    r.bubbles            = atomic_load(&g_bubble_count);
    return r;
}

static void test_bo7_live_depth0_closed_loop_simulation(void)
{
    /* Exact BO7 Astra Malorum live conditions:
     *   in_flight=1, true gpu_cadence=28 ms (+/- 0.8 ms + 1-frame 52 ms hitch),
     *   overlapping Metal 4 split-queue gpu_active=~49 ms (no-JIT),
     *   cpu_prep=8.55 ms (+/- 1.2 ms), 1.0 ms TBDR overlap requirement. */
    Bo7SimResult base = run_bo7_closed_loop_sim(0, 8550000ULL, -1200000LL, 1200000LL, 1000000ULL);
    Bo7SimResult jit  = run_bo7_closed_loop_sim(1, 8550000ULL, -1200000LL, 1200000LL, 1000000ULL);
    double fps_delta_pct = (jit.fps - base.fps) / base.fps * 100.0;
    double lat_drop_ms   = base.sim_to_gpu_mean_ms - jit.sim_to_gpu_mean_ms;

    printf("BO7_LIVE_SIM base_fps=%.2f jit_fps=%.2f dFPS=%+.2f%% p99=%.2f->%.2f max_norm=%.2f "
           "sim2gpu=%.2f->%.2f (-%.2fms) cad=%.2fms act=%.2fms(base=%.2fms) sleep=%.2fms bub=%llu\n",
           base.fps, jit.fps, fps_delta_pct, base.p99_ms, jit.p99_ms, jit.max_normal_ms,
           base.sim_to_gpu_mean_ms, jit.sim_to_gpu_mean_ms, lat_drop_ms,
           jit.end_gpu_cad_ms, jit.end_gpu_act_ms, base.end_gpu_act_ms,
           jit.jit_sleep_mean_ms, (unsigned long long)jit.bubbles);

    /* Baseline confirms overlapping Metal 4 split-queue active span (~49 ms) vs 28 ms cadence! */
    assert(base.end_gpu_act_ms >= 47.0 && base.end_gpu_act_ms <= 52.0);
    assert(base.end_gpu_cad_ms >= 27.0 && base.end_gpu_cad_ms <= 29.0);
    /* JIT depth=0 holds true ~28 ms cadence, <= 0.5% FPS loss, zero sawtooth, >= 15 ms latency drop! */
    assert(jit.end_gpu_cad_ms >= 27.0 && jit.end_gpu_cad_ms <= 29.5);
    assert(fps_delta_pct >= -0.5);
    assert(jit.p99_ms <= base.p99_ms + 1.5);
    assert(jit.max_normal_ms <= 34.0);
    assert(lat_drop_ms >= 15.0);

    /* High-jitter stress: cpu_prep = 10 ms (8..12 ms + jitter), 1.0 ms TBDR overlap */
    Bo7SimResult sbase = run_bo7_closed_loop_sim(0, 10000000ULL, -2000000LL, 2000000LL, 1000000ULL);
    Bo7SimResult sjit  = run_bo7_closed_loop_sim(1, 10000000ULL, -2000000LL, 2000000LL, 1000000ULL);
    double sfps_delta = (sjit.fps - sbase.fps) / sbase.fps * 100.0;
    double slat_drop  = sbase.sim_to_gpu_mean_ms - sjit.sim_to_gpu_mean_ms;
    printf("BO7_JITTER_SIM base_fps=%.2f jit_fps=%.2f dFPS=%+.2f%% p99=%.2f->%.2f "
           "sim2gpu=%.2f->%.2f (-%.2fms) cad=%.2fms sleep=%.2fms bub=%llu\n",
           sbase.fps, sjit.fps, sfps_delta, sbase.p99_ms, sjit.p99_ms,
           sbase.sim_to_gpu_mean_ms, sjit.sim_to_gpu_mean_ms, slat_drop,
           sjit.end_gpu_cad_ms, sjit.jit_sleep_mean_ms, (unsigned long long)sjit.bubbles);
    assert(sfps_delta >= -0.5);
    assert(sjit.p99_ms <= sbase.p99_ms + 1.5);
    assert(sjit.max_normal_ms <= 34.0);
    assert(slat_drop >= 14.5);
}

static void test_splash_and_thermal_caps(void)
{
    /* Splash clamp: ONLY < 2500 us (>400 FPS) is clamped; 240/300/360 FPS stay untouched! */
    assert(dx12_reflex_apply_splash_clamp_us(2000U, 160U, 1) == 6250U);
    assert(dx12_reflex_apply_splash_clamp_us(2000U, 120U, 1) == 8333U);
    assert(dx12_reflex_apply_splash_clamp_us(2000U, 60U,  1) == 16667U);
    assert(dx12_reflex_apply_splash_clamp_us(2000U, 0U,   1) == 16667U);
    assert(dx12_reflex_apply_splash_clamp_us(2500U, 160U, 1) == 2500U);  /* 400 FPS boundary untouched */
    assert(dx12_reflex_apply_splash_clamp_us(2778U, 160U, 1) == 2778U);  /* 360 FPS untouched */
    assert(dx12_reflex_apply_splash_clamp_us(3333U, 160U, 1) == 3333U);  /* 300 FPS untouched */
    assert(dx12_reflex_apply_splash_clamp_us(3333U, 60U,  1) == 3333U);  /* 300 FPS untouched @ 60Hz */
    assert(dx12_reflex_apply_splash_clamp_us(4167U, 160U, 1) == 4167U);  /* 240 FPS untouched */
    assert(dx12_reflex_apply_splash_clamp_us(0U,    160U, 1) == 0U);     /* uncapped untouched */
    assert(dx12_reflex_apply_splash_clamp_us(2000U, 160U, 0) == 2000U);  /* kill-switch off */

    /* Early SetSleepMode(2000 us) before display Hz resolves: starts at 60 Hz fallback
     * (16667 us), stores unclamped base 2000 us, and updates to 6250 us once 160 Hz arrives
     * even when thermal cap is OFF! */
    reset_all_state();
    atomic_store(&g_display_hz, 60U);
    atomic_store(&g_display_hz_known, 0);
    atomic_store(&g_display_hz_env_locked, 0);
    g_thermal_cap_enabled = 0;
    NvSetSleepModeParamsV1 sp;
    memset(&sp, 0, sizeof(sp));
    sp.version = DX12_NV_SET_SLEEP_MODE_PARAMS_VER1;
    sp.bLowLatencyMode = 1;
    sp.minimumIntervalUs = 2000U;
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &sp) == 0);
    assert(atomic_load(&g_reflex_base_min_us) == 2000U);
    assert(atomic_load(&g_reflex_min_interval_us) == 16667U);
    dx12_reflex_on_display_hz_updated(160U);
    assert(atomic_load(&g_reflex_min_interval_us) == 6250U);
    dx12_reflex_on_display_hz_updated(120U);
    assert(atomic_load(&g_reflex_min_interval_us) == 8333U);

    /* Thermal divisor cap (default OFF) */
    assert(dx12_reflex_apply_thermal_cap_us(0U, 120U, 3, 0) == 0U);
    assert(dx12_reflex_apply_thermal_cap_us(0U, 120U, 0, 1) == 0U);
    assert(dx12_reflex_apply_thermal_cap_us(0U, 120U, 1, 1) == 0U);
    /* 120 Hz ProMotion 4.17 ms grid: Serious -> 80 FPS (12500 us), Critical -> 60 FPS (16667 us) */
    assert(dx12_reflex_apply_thermal_cap_us(0U, 120U, 2, 1) == 12500U);
    assert(dx12_reflex_apply_thermal_cap_us(0U, 120U, 3, 1) == 16667U);
    /* 160 Hz: Serious -> 80 FPS (12500 us), Critical -> 53.3 FPS (18750 us) */
    assert(dx12_reflex_apply_thermal_cap_us(0U, 160U, 2, 1) == 12500U);
    assert(dx12_reflex_apply_thermal_cap_us(0U, 160U, 3, 1) == 18750U);
    /* 60 Hz: floor 30 FPS (33333 us) */
    assert(dx12_reflex_apply_thermal_cap_us(0U, 60U,  2, 1) == 33333U);
    assert(dx12_reflex_apply_thermal_cap_us(0U, 60U,  3, 1) == 33333U);
    /* Never relaxes stricter out-of-focus 20 FPS (50000 us) cap */
    assert(dx12_reflex_apply_thermal_cap_us(50000U, 120U, 2, 1) == 50000U);
}

static void *qos_unspecified_worker(void *arg)
{
    (void)arg;
    /* Fresh default pthreads on macOS start at QOS_CLASS_UNSPECIFIED (0); verify
     * boost escalates to USER_INTERACTIVE and disabling restores QOS_CLASS_DEFAULT
     * instead of failing with EINVAL and sticking at USER_INTERACTIVE. */
    qos_class_t qc = QOS_CLASS_UNSPECIFIED;
    int rel = 0;
    assert(pthread_get_qos_class_np(pthread_self(), &qc, &rel) == 0);

    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = DX12_NV_SET_SLEEP_MODE_PARAMS_VER1;
    p.bLowLatencyMode = 1;
    p.bLowLatencyBoost = 1;
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);
    assert(t_thread_boost_applied == 1);
    assert(t_thread_saved_qos != QOS_CLASS_UNSPECIFIED);
    assert(pthread_get_qos_class_np(pthread_self(), &qc, &rel) == 0);
    assert(qc == QOS_CLASS_USER_INTERACTIVE);

    p.bLowLatencyBoost = 0;
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);
    assert(t_thread_boost_applied == 0);
    assert(pthread_get_qos_class_np(pthread_self(), &qc, &rel) == 0);
    assert(qc == QOS_CLASS_DEFAULT);
    return NULL;
}

static void test_boost_and_focus_lifecycle(void)
{
    reset_all_state();
    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = DX12_NV_SET_SLEEP_MODE_PARAMS_VER1;
    p.bLowLatencyMode = 1;
    p.bLowLatencyBoost = 1;
    p.minimumIntervalUs = 0;

    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);
    assert(atomic_load(&g_reflex_boost_applied) == 1);
    qos_class_t qc = QOS_CLASS_UNSPECIFIED;
    int rel = 0;
    assert(pthread_get_qos_class_np(pthread_self(), &qc, &rel) == 0);
    assert(qc == QOS_CLASS_USER_INTERACTIVE);

    /* Cmd+Tab resign active drops Mach Tier-0 boost immediately and clears in_flight */
    atomic_store(&g_presents_in_flight, 2);
    dx12_reflex_on_app_active_changed(0);
    assert(atomic_load(&g_reflex_boost_applied) == 0);
    assert(atomic_load(&g_presents_in_flight) == 0);

    /* Refocus restores Mach Tier-0 boost */
    dx12_reflex_on_app_active_changed(1);
    assert(atomic_load(&g_reflex_boost_applied) == 1);

    /* bLowLatencyBoost=0 restores default task + thread QoS when g_boost_on_ll=0 */
    p.bLowLatencyBoost = 0;
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);
    assert(atomic_load(&g_reflex_boost_applied) == 0);

    /* Optional SIL_REFLEX_BOOST_ON_LL=1: arms boost on bLowLatencyMode=1 even when bLowLatencyBoost=0,
     * drops cleanly on resign-active and when bLowLatencyMode=0. */
    g_boost_on_ll = 1;
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);
    assert(atomic_load(&g_reflex_boost_applied) == 1);
    dx12_reflex_on_app_active_changed(0);
    assert(atomic_load(&g_reflex_boost_applied) == 0);
    dx12_reflex_on_app_active_changed(1);
    assert(atomic_load(&g_reflex_boost_applied) == 1);
    p.bLowLatencyMode = 0;
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);
    assert(atomic_load(&g_reflex_boost_applied) == 0);
    g_boost_on_ll = 0;
    p.bLowLatencyMode = 1;

    /* Fresh pthread QOS_CLASS_UNSPECIFIED -> USER_INTERACTIVE -> QOS_CLASS_DEFAULT restore */
    pthread_t th;
    assert(pthread_create(&th, NULL, qos_unspecified_worker, NULL) == 0);
    assert(pthread_join(th, NULL) == 0);
    assert(atomic_load(&g_reflex_boost_applied) == 0);
}

static void test_halved_mach_wait_precision(void)
{
    reset_all_state();
    NvSetSleepModeParamsV1 p;
    memset(&p, 0, sizeof(p));
    p.version = DX12_NV_SET_SLEEP_MODE_PARAMS_VER1;
    p.bLowLatencyMode = 1;
    p.bLowLatencyBoost = 1;
    p.minimumIntervalUs = 8333U; /* 120 FPS */
    assert(dx12_nvapi_set_sleep_mode_c(NULL, &p) == 0);

    /* Anchor frame */
    assert(dx12_nvapi_sleep_c(NULL) == 0);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t errs_us[10];
    double max_err_ms = 0.0;
    for (int i = 0; i < 10; i++) {
        uint64_t f0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        assert(dx12_nvapi_sleep_c(NULL) == 0);
        uint64_t f1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        double dt_ms = (double)(f1 - f0) / 1e6;
        double err = fabs(dt_ms - 8.333);
        errs_us[i] = (uint64_t)(err * 1000.0 + 0.5);
        if (err > max_err_ms) max_err_ms = err;
    }
    double tot_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
    insertion_sort_u64(errs_us, 10U);
    double med_err_ms = (double)errs_us[5] / 1000.0;

    /* Clean restore */
    p.bLowLatencyBoost = 0;
    p.minimumIntervalUs = 0;
    (void)dx12_nvapi_set_sleep_mode_c(NULL, &p);

    printf("PRECISION_OK 10x8.333ms=%.2fms (expected 83.33ms, med_err=%.3fms max_err=%.3fms)\n",
           tot_ms, med_err_ms, max_err_ms);
    assert(tot_ms >= 81.5 && tot_ms <= 115.0);
    assert(med_err_ms < 1.5);
}

static void test_m1_generation_tagged_inflight(void)
{
    /* 1. Submit A -> Resign active -> Return -> Submit B -> Late completion of A:
     *    in_flight MUST stay 1 (not 0!) and stale telemetry from A MUST be rejected. */
    reset_all_state();
    uint64_t t = 40000000000ULL;
    push_fake_cpu_frame(701ULL, t - 4000000ULL, t - 500000ULL, t, 1);
    uint64_t genA = dx12_reflex_on_gpu_present_submitted(1ULL, t);
    assert(atomic_load(&g_presents_in_flight) == 1);

    /* Focus loss invalidates generation and clears outstanding count */
    dx12_reflex_on_app_active_changed(0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    dx12_reflex_on_app_active_changed(1);
    assert(atomic_load(&g_presents_in_flight) == 0);

    /* Submit B in new generation */
    uint64_t tB = t + 100000000ULL;
    push_fake_cpu_frame(702ULL, tB - 4000000ULL, tB - 500000ULL, tB, 1);
    uint64_t genB = dx12_reflex_on_gpu_present_submitted(2ULL, tB);
    assert(genB > genA);
    assert(atomic_load(&g_presents_in_flight) == 1);

    /* Late completion of A (both normal and error) MUST be ignored completely */
    dx12_reflex_on_gpu_present_completed(1ULL, t + 1000000ULL, t + 17000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_last_gpu_feedback_ns) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 0ULL);
    assert(g_lat_ring_count == 0U);

    dx12_reflex_on_gpu_present_completed_gen(1ULL, genA, 0ULL, t + 1000000ULL, t + 17000000ULL, 1);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_lat_ring_count == 0U);

    /* Completion of B succeeds exactly once */
    dx12_reflex_on_gpu_present_completed_gen(2ULL, genB, 0ULL, tB + 1000000ULL, tB + 16000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(atomic_load(&g_last_gpu_end_ns) == tB + 16000000ULL);
    assert(g_lat_ring_count == 1U);

    /* Duplicate completion of B is ignored (single-completion guard) */
    dx12_reflex_on_gpu_present_completed_gen(2ULL, genB, 0ULL, tB + 1000000ULL, tB + 20000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 1U);
    assert(atomic_load(&g_last_gpu_end_ns) == tB + 16000000ULL);

    /* 2. >= 500 ms submission gap also advances generation and rejects late A */
    reset_all_state();
    uint64_t g0 = dx12_reflex_on_gpu_present_submitted(10ULL, t);
    assert(atomic_load(&g_presents_in_flight) == 1);
    uint64_t g1 = dx12_reflex_on_gpu_present_submitted(11ULL, t + 600000000ULL); /* 600 ms gap */
    assert(g1 > g0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    dx12_reflex_on_gpu_present_completed(10ULL, t + 1000000ULL, t + 15000000ULL, 0);
    dx12_reflex_on_gpu_present_completed(10ULL, 0ULL, 0ULL, 1);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_lat_ring_count == 0U);
    dx12_reflex_on_gpu_present_completed(11ULL, t + 601000000ULL, t + 615000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 1U);

    /* 3. Same submit_seq reused across generations with explicit gen tag rejects stale callback */
    reset_all_state();
    uint64_t gen1 = dx12_reflex_on_gpu_present_submitted(5ULL, t);
    dx12_reflex_on_app_active_changed(0);
    dx12_reflex_on_app_active_changed(1);
    uint64_t gen2 = dx12_reflex_on_gpu_present_submitted(5ULL, t + 10000000ULL);
    assert(gen2 > gen1 && atomic_load(&g_presents_in_flight) == 1);
    dx12_reflex_on_gpu_present_completed_gen(5ULL, gen1, 0ULL, t + 1000000ULL, t + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 1 && g_lat_ring_count == 0U);
    dx12_reflex_on_gpu_present_completed_gen(5ULL, gen2, 0ULL, t + 11000000ULL, t + 25000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0 && g_lat_ring_count == 1U);

    /* 4. Exact outstanding count > 8 (no lossy saturation at 8 on increment);
     *    8-frame safety clamp applies ONLY inside dx12_reflex_compute_jit_wake_ns(). */
    reset_all_state();
    for (uint64_t s = 1; s <= 12; s++) {
        dx12_reflex_on_gpu_present_submitted(s, t + s * 2000000ULL);
    }
    assert(atomic_load(&g_presents_in_flight) == 12);

    Dx12JitInputs in8, in12;
    memset(&in8, 0, sizeof(in8));
    in8.now_ns                 = t + 30000000ULL;
    in8.low_latency_mode       = 1U;
    in8.jit_enabled            = 1;
    in8.jit_depth              = 0;
    in8.app_active             = 1;
    in8.presents_in_flight     = 8;
    in8.last_gpu_end_ns        = t + 28000000ULL;
    in8.last_gpu_feedback_ns   = t + 28000000ULL;
    in8.last_present_submit_ns = t + 24000000ULL;
    in8.gpu_cadence_ns         = 8000000ULL;
    in8.cpu_prep_ns            = 2000000ULL;
    in12 = in8;
    in12.presents_in_flight = 12;
    int uj8 = 0, uj12 = 0;
    assert(dx12_reflex_compute_jit_wake_ns(&in8, &uj8) ==
           dx12_reflex_compute_jit_wake_ns(&in12, &uj12));
    assert(uj8 == 1 && uj12 == 1);

    for (uint64_t s = 1; s <= 4; s++) {
        dx12_reflex_on_gpu_present_completed(s, t + s * 3000000ULL, t + s * 3000000ULL + 1000000ULL, 0);
    }
    assert(atomic_load(&g_presents_in_flight) == 8);
    for (uint64_t s = 5; s <= 12; s++) {
        dx12_reflex_on_gpu_present_completed(s, t + s * 3000000ULL, t + s * 3000000ULL + 1000000ULL, 0);
    }
    assert(atomic_load(&g_presents_in_flight) == 0);
}

typedef struct {
    dispatch_semaphore_t a_entered;
    dispatch_semaphore_t b_submitted;
    uint64_t id_a;
    uint64_t id_b;
    uint64_t sub_a_ns;
    uint64_t sub_b_ns;
} ReversedPresentCtx;

static void *reversed_present_thread_a(void *arg)
{
    ReversedPresentCtx *ctx = (ReversedPresentCtx *)arg;
    struct timespec ms2 = { 0, 2000000L };
    struct timespec ms4 = { 0, 4000000L };
    ctx->id_a = dx12_reflex_present_head_c();
    assert(ctx->id_a > 0ULL && t_active_present_id == ctx->id_a);
    dispatch_semaphore_signal(ctx->a_entered);
    dispatch_semaphore_wait(ctx->b_submitted, DISPATCH_TIME_FOREVER);
    nanosleep(&ms2, NULL);
    ctx->sub_a_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_submitted(11ULL, ctx->sub_a_ns);
    nanosleep(&ms4, NULL);
    dx12_reflex_present_tail_c(ctx->id_a, 0);
    assert(t_active_present_id == 0ULL);
    return NULL;
}

static void *reversed_present_thread_b(void *arg)
{
    ReversedPresentCtx *ctx = (ReversedPresentCtx *)arg;
    struct timespec ms2 = { 0, 2000000L };
    dispatch_semaphore_wait(ctx->a_entered, DISPATCH_TIME_FOREVER);
    nanosleep(&ms2, NULL);
    ctx->id_b = dx12_reflex_present_head_c();
    assert(ctx->id_b > ctx->id_a && t_active_present_id == ctx->id_b);
    ctx->sub_b_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_submitted(10ULL, ctx->sub_b_ns);
    dispatch_semaphore_signal(ctx->b_submitted);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(ctx->id_b, 0);
    assert(t_active_present_id == 0ULL);
    return NULL;
}

typedef struct {
    uint64_t seq;
    uint64_t sub_ns;
    uint64_t explicit_pid;
} OffThreadSubmitArg;

static void *off_thread_submit_worker(void *arg)
{
    OffThreadSubmitArg *a = (OffThreadSubmitArg *)arg;
    assert(t_active_present_id == 0ULL);
    dx12_reflex_on_gpu_present_submitted_ex(a->seq, a->sub_ns, a->explicit_pid);
    return NULL;
}

static void test_m2_present1_id_and_hr_retirement(void)
{
    struct timespec ms2 = { 0, 2000000L };
    NvLatencyResultParamsV1 res;

    /* 1. Submission-before-Present-return (direct same-thread attribution via
     *    t_active_present_id): Metal submits INSIDE Present1() before present_tail
     *    runs -> presentEndTime MUST still reflect the full Present interval! */
    reset_all_state();
    uint64_t id1 = dx12_reflex_present_head_c();
    assert(id1 > 0ULL && t_active_present_id == id1);
    nanosleep(&ms2, NULL);
    uint64_t sub1_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_submitted(1ULL, sub1_ns);
    assert(g_cpu_q_head == g_cpu_q_tail); /* promoted to in-flight ring! */
    assert(g_inflight_frames[1U & (DX12_INFLIGHT_RING_SZ - 1U)].submitted == 1U);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(id1, 0 /* S_OK */);
    assert(t_active_present_id == 0ULL);
    uint64_t end1_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_completed(1ULL, sub1_ns + 500000ULL, end1_ns + 5000000ULL, 0);

    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    const NvLatencyFrameReport *r1 = &res.frameReport[63];
    assert(r1->frameID == id1);
    assert(r1->presentEndTime > r1->presentStartTime);
    assert((r1->presentEndTime - r1->presentStartTime) >= 3000ULL);

    /* 2. Completion-before-Present-return: even if GPU completes before Present1 returns,
     *    tail updates the matching completed report while keeping presentEndTime <= gpuRenderEndTime. */
    uint64_t id2 = dx12_reflex_present_head_c();
    nanosleep(&ms2, NULL);
    uint64_t sub2_ns = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_submitted(2ULL, sub2_ns);
    dx12_reflex_on_gpu_present_completed(2ULL, sub2_ns + 100000ULL, sub2_ns + 1000000ULL, 0);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(id2, 0);
    assert(t_active_present_id == 0ULL);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    const NvLatencyFrameReport *r2 = &res.frameReport[63];
    assert(r2->frameID == id2);
    assert(r2->presentEndTime > r2->presentStartTime);
    assert(r2->presentEndTime <= r2->gpuRenderEndTime);

    /* 3. Reversed submission order across two threads (M2 direct attribution):
     *    Present A enters on Thread A, Present B enters on Thread B, B submits FIRST
     *    on Thread B -> B MUST get B's CPU record (NOT A's), and A MUST get A's! */
    reset_all_state();
    ReversedPresentCtx rctx;
    memset(&rctx, 0, sizeof(rctx));
    rctx.a_entered = dispatch_semaphore_create(0);
    rctx.b_submitted = dispatch_semaphore_create(0);
    pthread_t thA, thB;
    assert(pthread_create(&thA, NULL, reversed_present_thread_a, &rctx) == 0);
    assert(pthread_create(&thB, NULL, reversed_present_thread_b, &rctx) == 0);
    assert(pthread_join(thA, NULL) == 0);
    assert(pthread_join(thB, NULL) == 0);
    assert(g_cpu_q_head == g_cpu_q_tail);
    assert(atomic_load(&g_presents_in_flight) == 2);

    uint64_t comp_base = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 2000000ULL;
    dx12_reflex_on_gpu_present_completed(10ULL, comp_base, comp_base + 8000000ULL, 0);
    dx12_reflex_on_gpu_present_completed(11ULL, comp_base + 8000000ULL, comp_base + 16000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    const NvLatencyFrameReport *rB = &res.frameReport[62]; /* seq 10 (B submitted first) */
    const NvLatencyFrameReport *rA = &res.frameReport[63]; /* seq 11 (A submitted second) */
    assert(rB->frameID == rctx.id_b);
    assert(rA->frameID == rctx.id_a);
    assert(rB->presentStartTime > rA->presentStartTime); /* B entered AFTER A */
    assert(rA->presentEndTime > rB->presentEndTime);     /* A exited AFTER B */
    assert(rB->presentEndTime > rB->presentStartTime);
    assert(rA->presentEndTime > rA->presentStartTime);

    /* 4. Off-thread submission fallback (t_active_present_id == 0, explicit_pid == 0):
     *    pops the sole unambiguous pending CPU record while Present1 is still active. */
    reset_all_state();
    uint64_t idOff = dx12_reflex_present_head_c();
    nanosleep(&ms2, NULL);
    OffThreadSubmitArg oarg = { 15ULL, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), 0ULL };
    pthread_t thOff;
    assert(pthread_create(&thOff, NULL, off_thread_submit_worker, &oarg) == 0);
    assert(pthread_join(thOff, NULL) == 0);
    assert(g_cpu_q_head == g_cpu_q_tail);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(idOff, 0);
    dx12_reflex_on_gpu_present_completed(15ULL, oarg.sub_ns + 500000ULL, oarg.sub_ns + 10000000ULL, 0);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[63].frameID == idOff);
    assert(res.frameReport[63].presentEndTime > res.frameReport[63].presentStartTime);

    /* 4b. Reversed off-thread worker submission with explicit Metal marker present_id:
     *     A enters first, B enters second; worker submits B FIRST with explicit_pid=idB
     *     then A SECOND with explicit_pid=idA -> identities MUST NOT swap! */
    reset_all_state();
    uint64_t idWkrA = dx12_reflex_present_head_c();
    nanosleep(&ms2, NULL);
    uint64_t idWkrB = dx12_reflex_present_head_c();
    assert((g_cpu_q_tail - g_cpu_q_head) == 2U);
    uint64_t t_wkr = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg wkrB = { 16ULL, t_wkr, idWkrB };
    OffThreadSubmitArg wkrA = { 17ULL, t_wkr + 1000000ULL, idWkrA };
    pthread_t thWkrB, thWkrA;
    assert(pthread_create(&thWkrB, NULL, off_thread_submit_worker, &wkrB) == 0);
    assert(pthread_join(thWkrB, NULL) == 0);
    assert(pthread_create(&thWkrA, NULL, off_thread_submit_worker, &wkrA) == 0);
    assert(pthread_join(thWkrA, NULL) == 0);
    assert(g_cpu_q_head == g_cpu_q_tail);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(idWkrB, 0);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(idWkrA, 0);
    dx12_reflex_on_gpu_present_completed(16ULL, t_wkr + 500000ULL, t_wkr + 8000000ULL, 0);
    dx12_reflex_on_gpu_present_completed(17ULL, t_wkr + 8000000ULL, t_wkr + 16000000ULL, 0);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[62].frameID == idWkrB);
    assert(res.frameReport[63].frameID == idWkrA);
    assert(res.frameReport[62].presentStartTime > res.frameReport[63].presentStartTime);
    assert(res.frameReport[63].presentEndTime > res.frameReport[62].presentEndTime);

    /* 4c. Ambiguous off-thread submission (explicit_pid == 0 and t_active_present_id == 0)
     *     when multiple pending presentations exist MUST NOT consume either pending FIFO record
     *     AND MUST suppress telemetry publication when its GPU completion arrives! */
    reset_all_state();
    uint64_t idAmbA = dx12_reflex_present_head_c();
    uint64_t idAmbB = dx12_reflex_present_head_c();
    assert((g_cpu_q_tail - g_cpu_q_head) == 2U);
    uint64_t t_amb = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg ambArg = { 18ULL, t_amb, 0ULL };
    pthread_t thAmb;
    assert(pthread_create(&thAmb, NULL, off_thread_submit_worker, &ambArg) == 0);
    assert(pthread_join(thAmb, NULL) == 0);
    assert((g_cpu_q_tail - g_cpu_q_head) == 2U); /* neither A nor B was stolen! */
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_inflight_frames[18U & (DX12_INFLIGHT_RING_SZ - 1U)].frame_id != idAmbA);
    assert(g_inflight_frames[18U & (DX12_INFLIGHT_RING_SZ - 1U)].frame_id != idAmbB);
    assert(g_inflight_frames[18U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    /* GPU completion for ambiguous unresolved submission MUST decrement in_flight cleanly
     * and publish ZERO telemetry (latency ring, gpu_end, feedback count, EWMA untouched). */
    dx12_reflex_on_gpu_present_completed(18ULL, t_amb + 500000ULL, t_amb + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[18U & (DX12_INFLIGHT_RING_SZ - 1U)].published == 0U);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_last_gpu_feedback_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 0ULL);
    dx12_reflex_present_tail_c(idAmbA, (int32_t)0x087A0001U);
    dx12_reflex_present_tail_c(idAmbB, (int32_t)0x087A0001U);
    assert(g_cpu_q_head == g_cpu_q_tail);

    /* 4d. M2(b) delayed off-thread worker submission AFTER Present1 fails or returns
     *     DXGI_STATUS_OCCLUDED: captured explicit_present_id MUST be rejected (slot tagged
     *     retired, g_presents_in_flight untouched, GPU completion publishes ZERO telemetry).
     *     Also verify retired-ring eviction (>64 retires) still rejects stale explicit IDs,
     *     while delayed worker submission for a settled S_OK Present1 attributes cleanly. */
    reset_all_state();
    uint64_t idDelayFail = dx12_reflex_present_head_c();
    dx12_reflex_present_tail_c(idDelayFail, (int32_t)0x80004005U /* E_FAIL */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_df = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg dfArg = { 19ULL, t_df, idDelayFail };
    pthread_t thDf;
    assert(pthread_create(&thDf, NULL, off_thread_submit_worker, &dfArg) == 0);
    assert(pthread_join(thDf, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[19U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 1U);
    assert(g_inflight_frames[19U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    dx12_reflex_on_gpu_present_completed(19ULL, t_df + 500000ULL, t_df + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_last_gpu_feedback_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 0ULL);

    uint64_t idDelayOcc = dx12_reflex_present_head_c();
    dx12_reflex_present_tail_c(idDelayOcc, (int32_t)0x087A0001U /* DXGI_STATUS_OCCLUDED */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_do = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg doArg = { 22ULL, t_do, idDelayOcc };
    pthread_t thDo;
    assert(pthread_create(&thDo, NULL, off_thread_submit_worker, &doArg) == 0);
    assert(pthread_join(thDo, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[22U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 1U);
    assert(g_inflight_frames[22U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    dx12_reflex_on_gpu_present_completed(22ULL, t_do + 500000ULL, t_do + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_last_gpu_feedback_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 0ULL);

    /* Overflow g_retired_present_ids[64] with 70 additional failures: stale idDelayFail
     * MUST still be rejected rather than resurrected as a synthetic frame! */
    for (int r = 0; r < 70; r++) {
        uint64_t tmp_id = dx12_reflex_present_head_c();
        dx12_reflex_present_tail_c(tmp_id, (int32_t)0x80004005U);
    }
    OffThreadSubmitArg evArg = { 23ULL, t_do + 10000000ULL, idDelayFail };
    pthread_t thEv;
    assert(pthread_create(&thEv, NULL, off_thread_submit_worker, &evArg) == 0);
    assert(pthread_join(thEv, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[23U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 1U);
    dx12_reflex_on_gpu_present_completed(23ULL, t_do + 10500000ULL, t_do + 19000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);

    /* Positive control: Present1 returns S_OK BEFORE delayed worker submits explicit_pid ->
     * settled-OK handoff attributes accurately and publishes exactly 1 valid report. */
    uint64_t idDelayOk = dx12_reflex_present_head_c();
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(idDelayOk, 0 /* S_OK */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_dok = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg dokArg = { 24ULL, t_dok, idDelayOk };
    pthread_t thDok;
    assert(pthread_create(&thDok, NULL, off_thread_submit_worker, &dokArg) == 0);
    assert(pthread_join(thDok, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_inflight_frames[24U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 0U);
    assert(g_inflight_frames[24U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 0U);
    dx12_reflex_on_gpu_present_completed(24ULL, t_dok + 500000ULL, t_dok + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 1U);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[63].frameID == idDelayOk);
    assert(res.frameReport[63].presentEndTime > res.frameReport[63].presentStartTime);

    /* 4e. M2(b) zero-ID delayed submissions while Present1 tracking is active:
     *     An off-thread zero-ID Metal marker (explicit_pid == 0, t_active_present_id == 0)
     *     whose CPU Present1 fails or returns DXGI_STATUS_OCCLUDED before commit leaves the
     *     pending CPU queue empty; when the delayed zero-ID commit runs with Present1 tracking
     *     active (g_present_head_seen != 0), it MUST mark suppress_telemetry = 1 and publish
     *     ZERO telemetry on GPU completion (while keeping intentional GPU-only fallback when
     *     g_present_head_seen == 0 working as a positive control). */
    reset_all_state();
    uint64_t idZeroFail = dx12_reflex_present_head_c();
    assert(atomic_load(&g_present_head_seen) == 1);
    dx12_reflex_present_tail_c(idZeroFail, (int32_t)0x80004005U /* E_FAIL */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_zf = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg zfArg = { 25ULL, t_zf, 0ULL };
    pthread_t thZf;
    assert(pthread_create(&thZf, NULL, off_thread_submit_worker, &zfArg) == 0);
    assert(pthread_join(thZf, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_inflight_frames[25U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    dx12_reflex_on_gpu_present_completed(25ULL, t_zf + 500000ULL, t_zf + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[25U & (DX12_INFLIGHT_RING_SZ - 1U)].published == 0U);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_last_gpu_feedback_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 0ULL);

    /* Same zero-ID delayed commit after DXGI_STATUS_OCCLUDED with empty pending queue */
    uint64_t idZeroOcc = dx12_reflex_present_head_c();
    dx12_reflex_present_tail_c(idZeroOcc, (int32_t)0x087A0001U /* DXGI_STATUS_OCCLUDED */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_zo = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg zoArg = { 26ULL, t_zo, 0ULL };
    pthread_t thZo;
    assert(pthread_create(&thZo, NULL, off_thread_submit_worker, &zoArg) == 0);
    assert(pthread_join(thZo, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_inflight_frames[26U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    dx12_reflex_on_gpu_present_completed(26ULL, t_zo + 500000ULL, t_zo + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[26U & (DX12_INFLIGHT_RING_SZ - 1U)].published == 0U);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_last_gpu_feedback_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == 0ULL);
    assert(atomic_load(&g_ewma_gpu_active_ns) == 0ULL);

    /* Even if an earlier S_OK Present1 left a settled record without submitting,
     * a subsequent failed Present1 + delayed zero-ID commit MUST NOT steal the
     * earlier settled record! */
    uint64_t idPriorOk = dx12_reflex_present_head_c();
    dx12_reflex_present_tail_c(idPriorOk, 0 /* S_OK with no GPU commit */);
    uint64_t idZeroFailAfterOk = dx12_reflex_present_head_c();
    dx12_reflex_present_tail_c(idZeroFailAfterOk, (int32_t)0x80004005U /* E_FAIL */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_zfa = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg zfaArg = { 28ULL, t_zfa, 0ULL };
    pthread_t thZfa;
    assert(pthread_create(&thZfa, NULL, off_thread_submit_worker, &zfaArg) == 0);
    assert(pthread_join(thZfa, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_inflight_frames[28U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    dx12_reflex_on_gpu_present_completed(28ULL, t_zfa + 500000ULL, t_zfa + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);

    /* Settled S_OK Present1 followed by one zero-ID commit attributes once to that
     * settled record, and a second spurious zero-ID commit MUST suppress telemetry. */
    reset_all_state();
    uint64_t idZeroOk = dx12_reflex_present_head_c();
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(idZeroOk, 0 /* S_OK */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    uint64_t t_zok = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg zokArg1 = { 29ULL, t_zok, 0ULL };
    pthread_t thZok1;
    assert(pthread_create(&thZok1, NULL, off_thread_submit_worker, &zokArg1) == 0);
    assert(pthread_join(thZok1, NULL) == 0);
    assert(g_inflight_frames[29U & (DX12_INFLIGHT_RING_SZ - 1U)].frame_id == idZeroOk);
    assert(g_inflight_frames[29U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 0U);
    dx12_reflex_on_gpu_present_completed(29ULL, t_zok + 500000ULL, t_zok + 9000000ULL, 0);
    assert(g_lat_ring_count == 1U);
    assert(atomic_load(&g_gpu_feedback_count) == 1ULL);

    OffThreadSubmitArg zokArg2 = { 30ULL, t_zok + 10000000ULL, 0ULL };
    pthread_t thZok2;
    assert(pthread_create(&thZok2, NULL, off_thread_submit_worker, &zokArg2) == 0);
    assert(pthread_join(thZok2, NULL) == 0);
    assert(g_inflight_frames[30U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 1U);
    dx12_reflex_on_gpu_present_completed(30ULL, t_zok + 10500000ULL, t_zok + 19000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 1U);
    assert(atomic_load(&g_gpu_feedback_count) == 1ULL);

    /* Positive control: intentional GPU-only fallback when g_present_head_seen == 0
     * still publishes valid synthetic GPU telemetry on zero-ID commit & completion. */
    reset_all_state();
    assert(atomic_load(&g_present_head_seen) == 0);
    uint64_t t_gpu_only = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    OffThreadSubmitArg goArg = { 27ULL, t_gpu_only, 0ULL };
    pthread_t thGo;
    assert(pthread_create(&thGo, NULL, off_thread_submit_worker, &goArg) == 0);
    assert(pthread_join(thGo, NULL) == 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_inflight_frames[27U & (DX12_INFLIGHT_RING_SZ - 1U)].suppress_telemetry == 0U);
    dx12_reflex_on_gpu_present_completed(27ULL, t_gpu_only + 500000ULL, t_gpu_only + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[27U & (DX12_INFLIGHT_RING_SZ - 1U)].published == 1U);
    assert(g_lat_ring_count == 1U);
    assert(atomic_load(&g_gpu_feedback_count) == 1ULL);
    assert(atomic_load(&g_last_gpu_end_ns) == t_gpu_only + 9000000ULL);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) > 0ULL);

    /* 5. Failed Present1 BEFORE promotion retires ONLY that pending CPU record. */
    reset_all_state();
    uint64_t idFail1 = dx12_reflex_present_head_c();
    assert((g_cpu_q_tail - g_cpu_q_head) == 1U);
    dx12_reflex_present_tail_c(idFail1, (int32_t)0x80004005U /* E_FAIL */);
    assert(g_cpu_q_tail == g_cpu_q_head && t_active_present_id == 0ULL);

    uint64_t idKeep1 = dx12_reflex_present_head_c();
    uint64_t idFail2 = dx12_reflex_present_head_c();
    uint64_t idKeep2 = dx12_reflex_present_head_c();
    assert((g_cpu_q_tail - g_cpu_q_head) == 3U);
    dx12_reflex_present_tail_c(idFail2, (int32_t)0x887A0005U /* DXGI_ERROR_DEVICE_REMOVED */);
    assert((g_cpu_q_tail - g_cpu_q_head) == 2U);
    t_active_present_id = idKeep1;
    uint64_t t_k = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_submitted(20ULL, t_k);
    dx12_reflex_present_tail_c(idKeep1, 0);
    t_active_present_id = idKeep2;
    dx12_reflex_on_gpu_present_submitted(21ULL, t_k + 1000000ULL);
    dx12_reflex_present_tail_c(idKeep2, 0);
    assert(g_cpu_q_head == g_cpu_q_tail);
    dx12_reflex_on_gpu_present_completed(20ULL, t_k + 2000000ULL, t_k + 10000000ULL, 0);
    dx12_reflex_on_gpu_present_completed(21ULL, t_k + 10000000ULL, t_k + 18000000ULL, 0);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[62].frameID == idKeep1);
    assert(res.frameReport[63].frameID == idKeep2);

    /* 6. Failed Present1 AFTER promotion (already in g_inflight_frames!):
     *    MUST decrement g_presents_in_flight cleanly and mark slot retired so
     *    a late GPU completion callback is completely ignored (zero drift/telemetry). */
    reset_all_state();
    uint64_t t_p = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t idLive = dx12_reflex_present_head_c();
    dx12_reflex_on_gpu_present_submitted(30ULL, t_p);
    dx12_reflex_present_tail_c(idLive, 0);
    assert(atomic_load(&g_presents_in_flight) == 1);

    uint64_t idFailProm = dx12_reflex_present_head_c();
    dx12_reflex_on_gpu_present_submitted(31ULL, t_p + 1000000ULL);
    assert(g_cpu_q_head == g_cpu_q_tail);
    assert(atomic_load(&g_presents_in_flight) == 2);
    dx12_reflex_present_tail_c(idFailProm, (int32_t)0x887A0005U /* DXGI_ERROR_DEVICE_REMOVED */);
    assert(t_active_present_id == 0ULL);
    assert(atomic_load(&g_presents_in_flight) == 1); /* decremented 2 -> 1 immediately! */

    /* Late callback for retired seq 31 MUST be completely ignored */
    dx12_reflex_on_gpu_present_completed(31ULL, t_p + 2000000ULL, t_p + 15000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 1);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);

    /* Live seq 30 completes normally and is the ONLY latency ring entry */
    dx12_reflex_on_gpu_present_completed(30ULL, t_p + 2000000ULL, t_p + 16000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 1U);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[63].frameID == idLive);

    /* Failed Present AFTER promotion AND AFTER GPU completion MUST NOT underflow in_flight
     * AND MUST NOT publish the failed frame into g_lat_ring or GPU feedback / EWMA! */
    uint64_t saved_gpu_end   = atomic_load(&g_last_gpu_end_ns);
    uint64_t saved_gpu_fb    = atomic_load(&g_last_gpu_feedback_ns);
    uint64_t saved_fb_cnt    = atomic_load(&g_gpu_feedback_count);
    uint64_t saved_cad_ns    = atomic_load(&g_ewma_gpu_cadence_ns);
    uint64_t saved_act_ns    = atomic_load(&g_ewma_gpu_active_ns);
    uint32_t saved_ring_cnt  = g_lat_ring_count;
    uint64_t idFailDone = dx12_reflex_present_head_c();
    dx12_reflex_on_gpu_present_submitted(32ULL, t_p + 20000000ULL);
    dx12_reflex_on_gpu_present_completed(32ULL, t_p + 21000000ULL, t_p + 30000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    /* Still buffered awaiting Present1 tail disposition: not published yet! */
    assert(g_lat_ring_count == saved_ring_cnt);
    assert(atomic_load(&g_last_gpu_end_ns) == saved_gpu_end);
    assert(atomic_load(&g_gpu_feedback_count) == saved_fb_cnt);
    dx12_reflex_present_tail_c(idFailDone, (int32_t)0x80004005U);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[32U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 1U);
    assert(g_inflight_frames[32U & (DX12_INFLIGHT_RING_SZ - 1U)].published == 0U);
    assert(g_lat_ring_count == saved_ring_cnt);
    assert(atomic_load(&g_last_gpu_end_ns) == saved_gpu_end);
    assert(atomic_load(&g_last_gpu_feedback_ns) == saved_gpu_fb);
    assert(atomic_load(&g_gpu_feedback_count) == saved_fb_cnt);
    assert(atomic_load(&g_ewma_gpu_cadence_ns) == saved_cad_ns);
    assert(atomic_load(&g_ewma_gpu_active_ns) == saved_act_ns);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(res.frameReport[63].frameID == idLive);

    /* 7. DXGI_STATUS_OCCLUDED (0x087A0001) retirement across BOTH pending AND promoted
     *    in-flight rings (before AND after GPU completion), plus early S_OK without submit. */
    reset_all_state();
    uint64_t idOcc = dx12_reflex_present_head_c();
    assert((g_cpu_q_tail - g_cpu_q_head) == 1U);
    dx12_reflex_present_tail_c(idOcc, (int32_t)0x087A0001U /* DXGI_STATUS_OCCLUDED */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    assert(t_active_present_id == 0ULL);

    /* Promoted DXGI_STATUS_OCCLUDED BEFORE completion: decrements in_flight & ignores late CB */
    uint64_t t_occ = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t idOccProm = dx12_reflex_present_head_c();
    dx12_reflex_on_gpu_present_submitted(35ULL, t_occ);
    assert(atomic_load(&g_presents_in_flight) == 1);
    dx12_reflex_present_tail_c(idOccProm, (int32_t)0x087A0001U);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[35U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 1U);
    dx12_reflex_on_gpu_present_completed(35ULL, t_occ + 100000ULL, t_occ + 9000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);

    /* Promoted DXGI_STATUS_OCCLUDED AFTER GPU completion: never publishes telemetry or underflows */
    uint64_t idOccDone = dx12_reflex_present_head_c();
    dx12_reflex_on_gpu_present_submitted(36ULL, t_occ + 10000000ULL);
    dx12_reflex_on_gpu_present_completed(36ULL, t_occ + 11000000ULL, t_occ + 19000000ULL, 0);
    assert(atomic_load(&g_presents_in_flight) == 0);
    dx12_reflex_present_tail_c(idOccDone, (int32_t)0x087A0001U);
    assert(atomic_load(&g_presents_in_flight) == 0);
    assert(g_inflight_frames[36U & (DX12_INFLIGHT_RING_SZ - 1U)].retired == 1U);
    assert(g_inflight_frames[36U & (DX12_INFLIGHT_RING_SZ - 1U)].published == 0U);
    assert(g_lat_ring_count == 0U);
    assert(atomic_load(&g_last_gpu_end_ns) == 0ULL);
    assert(atomic_load(&g_gpu_feedback_count) == 0ULL);

    uint64_t idEarlyOk = dx12_reflex_present_head_c();
    assert((g_cpu_q_tail - g_cpu_q_head) == 1U);
    dx12_reflex_present_tail_c(idEarlyOk, 0 /* S_OK with no GPU submission */);
    assert(g_cpu_q_head == g_cpu_q_tail);
    assert(t_active_present_id == 0ULL);

    uint64_t idNext = dx12_reflex_present_head_c();
    nanosleep(&ms2, NULL);
    uint64_t t_n = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    dx12_reflex_on_gpu_present_submitted(40ULL, t_n);
    assert(g_cpu_q_head == g_cpu_q_tail);
    nanosleep(&ms2, NULL);
    dx12_reflex_present_tail_c(idNext, 0);
    dx12_reflex_on_gpu_present_completed(40ULL, t_n + 500000ULL, t_n + 12000000ULL, 0);
    memset(&res, 0, sizeof(res));
    res.version = DX12_NV_LATENCY_RESULT_PARAMS_VER1;
    assert(dx12_nvapi_get_latency_c(NULL, &res) == 0);
    assert(g_lat_ring_count == 1U);
    assert(res.frameReport[63].frameID == idNext);
    assert(res.frameReport[63].presentEndTime > res.frameReport[63].presentStartTime);
}

/* M11 mock ops with real target backing buffer & simulated protection state */
static uint8_t       g_mock_target[32];
static vm_prot_t     g_mock_cur_prot = VM_PROT_READ | VM_PROT_EXECUTE;
static int           g_mock_prot_calls = 0;
static vm_prot_t     g_mock_prot_log[8];
static kern_return_t g_mock_prot_ret[8];
static int           g_mock_read_calls = 0;
static kern_return_t g_mock_read_ret = KERN_SUCCESS;
static int           g_mock_write_calls = 0;
static kern_return_t g_mock_write_ret[4];
static int           g_mock_icache_calls = 0;
static int           g_mock_fatal_calls = 0;
static uint64_t      g_mock_fatal_addr = 0ULL;
static kern_return_t g_mock_fatal_kr = KERN_SUCCESS;
static const char   *g_mock_fatal_reason = NULL;

static void reset_patch_mocks(const uint8_t *orig, size_t len, vm_prot_t init_prot)
{
    memset(g_mock_target, 0, sizeof(g_mock_target));
    if (orig && len <= sizeof(g_mock_target)) {
        memcpy(g_mock_target, orig, len);
    }
    g_mock_cur_prot = init_prot;
    g_mock_prot_calls = 0;
    g_mock_read_calls = 0;
    g_mock_read_ret = KERN_SUCCESS;
    g_mock_write_calls = 0;
    g_mock_icache_calls = 0;
    g_mock_fatal_calls = 0;
    g_mock_fatal_addr = 0ULL;
    g_mock_fatal_kr = KERN_SUCCESS;
    g_mock_fatal_reason = NULL;
    for (int i = 0; i < 8; i++) {
        g_mock_prot_log[i] = 0;
        g_mock_prot_ret[i] = KERN_SUCCESS;
    }
    for (int i = 0; i < 4; i++) {
        g_mock_write_ret[i] = KERN_SUCCESS;
    }
}

static void mock_patch_fatal(const char *reason, uint64_t addr, kern_return_t kr)
{
    g_mock_fatal_calls++;
    g_mock_fatal_reason = reason;
    g_mock_fatal_addr = addr;
    g_mock_fatal_kr = kr;
}

static kern_return_t mock_vm_read(vm_map_t t, mach_vm_address_t a, mach_vm_size_t s,
                                  mach_vm_address_t dst, mach_vm_size_t *out_sz)
{
    (void)t; (void)a;
    g_mock_read_calls++;
    if (g_mock_read_ret != KERN_SUCCESS) return g_mock_read_ret;
    if (s > sizeof(g_mock_target)) return KERN_INVALID_ARGUMENT;
    memcpy((void *)(uintptr_t)dst, g_mock_target, (size_t)s);
    if (out_sz) *out_sz = s;
    return KERN_SUCCESS;
}

static kern_return_t mock_vm_protect(vm_map_t t, mach_vm_address_t a, mach_vm_size_t s,
                                     boolean_t set_max, vm_prot_t prot)
{
    (void)t; (void)a; (void)s; (void)set_max;
    int idx = g_mock_prot_calls++;
    kern_return_t ret = KERN_SUCCESS;
    if (idx < 8) {
        g_mock_prot_log[idx] = prot;
        ret = g_mock_prot_ret[idx];
    }
    if (ret == KERN_SUCCESS) {
        g_mock_cur_prot = prot & ~VM_PROT_COPY;
    }
    return ret;
}

static kern_return_t mock_vm_write(vm_map_t t, mach_vm_address_t a, vm_offset_t b,
                                   mach_msg_type_number_t l)
{
    (void)t; (void)a;
    int idx = g_mock_write_calls++;
    kern_return_t ret = (idx < 4) ? g_mock_write_ret[idx] : KERN_SUCCESS;
    if (ret != KERN_SUCCESS) return ret;
    if ((size_t)l > sizeof(g_mock_target)) return KERN_INVALID_ARGUMENT;
    memcpy(g_mock_target, (const void *)(uintptr_t)b, (size_t)l);
    return KERN_SUCCESS;
}

static void mock_icache_inval(void *addr, size_t len)
{
    (void)addr; (void)len;
    g_mock_icache_calls++;
}

static void test_m11_patch_bytes_rx_restore(void)
{
    const uint8_t orig[16]    = { 0xaa, 0xbb, 0xcc, 0xdd, 0x11, 0x22, 0x33, 0x44,
                                  0x55, 0x66, 0x77, 0x88, 0x99, 0x00, 0xfe, 0xed };
    const uint8_t payload[16] = { 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08,
                                  0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x10 };
    const uint64_t target_va  = (uint64_t)(uintptr_t)g_mock_target;
    const uint64_t resume_va  = target_va + 16ULL;
    uint64_t resume_slot      = 0ULL;

    /* 1. vm_write fails -> RX restored cleanly, target untouched, relay resume cleared, no fatal */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_write_ret[0] = KERN_PROTECTION_FAILURE;
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_CLEAN);
    assert(g_mock_read_calls == 1);
    assert(g_mock_prot_calls == 2);
    assert(g_mock_prot_log[0] == (VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY));
    assert(g_mock_prot_log[1] == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_cur_prot == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_write_calls == 1);
    assert(g_mock_fatal_calls == 0);
    assert(memcmp(g_mock_target, orig, sizeof(orig)) == 0);
    assert(resume_slot == 0ULL);

    /* 1b. vm_write fails AND RX restore fails -> invokes fatal handler & returns SIL_PATCH_ERR_DIRTY */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_write_ret[0] = KERN_PROTECTION_FAILURE;
    g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE;
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_DIRTY);
    assert(g_mock_fatal_calls == 1);
    assert(g_mock_fatal_addr == target_va);
    assert(g_mock_fatal_kr == KERN_PROTECTION_FAILURE);
    assert(g_mock_fatal_reason && strstr(g_mock_fatal_reason, "failed to restore RX protection") != NULL);
    assert(resume_slot == resume_va);

    /* 2. First RX restore fails -> original bytes rolled back & retry RX succeeds!
     *    Target MUST contain exact original bytes, stay RX executable, clear relay resume, no fatal! */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE; /* first RX restore fails */
    g_mock_prot_ret[2] = KERN_SUCCESS;            /* retry RX restore after rollback succeeds */
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_CLEAN);
    assert(g_mock_write_calls == 2); /* initial detour write + rollback write of saved bytes */
    assert(g_mock_prot_calls == 3);  /* RW, failed RX, retry RX */
    assert(g_mock_prot_log[1] == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_prot_log[2] == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_cur_prot == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_icache_calls == 1);
    assert(g_mock_fatal_calls == 0);
    assert(memcmp(g_mock_target, orig, sizeof(orig)) == 0);
    assert(resume_slot == 0ULL);

    /* 3. Irreversible RX restore failure (both RX attempts fail) -> invokes controlled fatal
     *    handler, returns SIL_PATCH_ERR_DIRTY when mock returns, AND preserves relay resume! */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE;
    g_mock_prot_ret[2] = KERN_PROTECTION_FAILURE;
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_DIRTY);
    assert(g_mock_write_calls == 2);
    assert(g_mock_prot_calls == 3);
    assert(g_mock_fatal_calls == 1);
    assert(g_mock_fatal_addr == target_va);
    assert(g_mock_fatal_kr == KERN_PROTECTION_FAILURE);
    assert(g_mock_fatal_reason && strstr(g_mock_fatal_reason, "failed to restore RX protection after patch") != NULL);
    assert(resume_slot == resume_va);

    /* 4. Rollback write failure after failed RX restore -> invokes controlled fatal handler,
     *    returns SIL_PATCH_ERR_DIRTY, AND preserves relay resume pointer! */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE;
    g_mock_write_ret[1] = KERN_PROTECTION_FAILURE;
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_DIRTY);
    assert(g_mock_fatal_calls == 1);
    assert(g_mock_fatal_addr == target_va);
    assert(memcmp(g_mock_target, payload, sizeof(payload)) == 0);
    assert(resume_slot == resume_va);

    /* 5. RW|COPY fails, fallback RW succeeds, write + RX succeed -> SIL_PATCH_OK, no fatal */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_prot_ret[0] = KERN_PROTECTION_FAILURE;
    resume_slot = 0ULL;
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_OK);
    assert(g_mock_prot_calls == 3);
    assert(g_mock_prot_log[1] == (VM_PROT_READ | VM_PROT_WRITE));
    assert(g_mock_prot_log[2] == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_cur_prot == (VM_PROT_READ | VM_PROT_EXECUTE));
    assert(g_mock_icache_calls == 1);
    assert(g_mock_fatal_calls == 0);
    assert(memcmp(g_mock_target, payload, sizeof(payload)) == 0);
    assert(resume_slot == resume_va);

    /* 6. Both RW attempts fail -> vm_write NOT called, returns SIL_PATCH_ERR_CLEAN, no fatal */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
    g_mock_prot_ret[0] = KERN_PROTECTION_FAILURE;
    g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE;
    assert(install_relay_hook_with_ops(target_va, resume_va, &resume_slot,
                                       payload, sizeof(payload),
                                       mock_vm_read, mock_vm_protect, mock_vm_write,
                                       mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_CLEAN);
    assert(g_mock_write_calls == 0);
    assert(g_mock_icache_calls == 0);
    assert(g_mock_fatal_calls == 0);
    assert(memcmp(g_mock_target, orig, sizeof(orig)) == 0);
    assert(resume_slot == 0ULL);

    /* 7. Non-exec write fails -> VM_PROT_READ restored, no icache, no fatal, SIL_PATCH_ERR_CLEAN */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ);
    g_mock_write_ret[0] = KERN_INVALID_ADDRESS;
    assert(patch_bytes_with_ops(target_va, payload, sizeof(payload), 0,
                                mock_vm_read, mock_vm_protect, mock_vm_write,
                                mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_CLEAN);
    assert(g_mock_prot_calls == 2);
    assert(g_mock_prot_log[1] == VM_PROT_READ);
    assert(g_mock_cur_prot == VM_PROT_READ);
    assert(g_mock_icache_calls == 0);
    assert(g_mock_fatal_calls == 0);
    assert(memcmp(g_mock_target, orig, sizeof(orig)) == 0);

    /* 7b. Non-exec double-R-restore failure does NOT invoke exec fatal handler */
    reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ);
    g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE;
    g_mock_prot_ret[2] = KERN_PROTECTION_FAILURE;
    assert(patch_bytes_with_ops(target_va, payload, sizeof(payload), 0,
                                mock_vm_read, mock_vm_protect, mock_vm_write,
                                mock_icache_inval, mock_patch_fatal) == SIL_PATCH_ERR_DIRTY);
    assert(g_mock_fatal_calls == 0);

    /* 8. Production sil_patch_fatal_abort in forked child: exits cleanly (70) with clear FATAL stderr */
    int pfd[2];
    assert(pipe(pfd) == 0);
    pid_t pid = fork();
    assert(pid >= 0);
    if (pid == 0) {
        close(pfd[0]);
        dup2(pfd[1], STDERR_FILENO);
        close(pfd[1]);
        reset_patch_mocks(orig, sizeof(orig), VM_PROT_READ | VM_PROT_EXECUTE);
        g_mock_prot_ret[1] = KERN_PROTECTION_FAILURE;
        g_mock_prot_ret[2] = KERN_PROTECTION_FAILURE;
        (void)patch_bytes_with_ops(target_va, payload, sizeof(payload), 1,
                                   mock_vm_read, mock_vm_protect, mock_vm_write,
                                   mock_icache_inval, sil_patch_fatal_abort);
        _exit(0); /* unreachable */
    }
    close(pfd[1]);
    char errbuf[512];
    memset(errbuf, 0, sizeof(errbuf));
    ssize_t nr = read(pfd[0], errbuf, sizeof(errbuf) - 1);
    close(pfd[0]);
    int cst = 0;
    assert(waitpid(pid, &cst, 0) == pid);
    assert(WIFEXITED(cst) && WEXITSTATUS(cst) == 70);
    assert(nr > 0 && strstr(errbuf, "[dx12-reflex] FATAL: failed to restore RX protection after patch") != NULL);
}

int main(void)
{
    test_jit_wake_math();
    test_bubble_backoff_and_underflow();
    test_m1_generation_tagged_inflight();
    test_m2_present1_id_and_hr_retirement();
    test_m11_patch_bytes_rx_restore();
    test_get_latency_struct_and_ring();
    test_causal_render_start_and_split_queue_monotonicity();
    test_depth1_no_sawtooth_simulation();
    test_bo7_live_depth0_closed_loop_simulation();
    test_splash_and_thermal_caps();
    test_boost_and_focus_lifecycle();
    test_halved_mach_wait_precision();
    printf("PURE_UNIT_OK\n");
    return 0;
}
EOF

for arch in arm64 x86_64; do
  clang -O2 -Wall -Wextra -Werror -Wno-unused-function -arch "$arch" -mmacosx-version-min=15.0 \
    -I"$root" -o "$tmp/unit_$arch" "$tmp/unit_test.c"
  codesign -fs - "$tmp/unit_$arch" >/dev/null 2>&1
  uout=$("$tmp/unit_$arch" 2>&1) || fail "pure unit test failed ($arch): $uout"
  echo "$uout" | grep -q 'PURE_UNIT_OK' || fail "pure unit test missing OK ($arch): $uout"
  echo "  [$arch] $(echo "$uout" | grep BO7_LIVE_SIM)"
  echo "  [$arch] $(echo "$uout" | grep BO7_JITTER_SIM)"
  echo "  [$arch] $(echo "$uout" | grep PRECISION_OK)"
done
pass "pure C unit tests on arm64 + x86_64 (JIT math, bubble backoff/decay, M1 generation-tagged in-flight, M2 Present1 ID/HRESULT retirement, M11 patch_bytes RX restore, FG yield, Cmd+Tab, GetLatency 64-frame ring/version guard, splash clamp, ProMotion thermal cap, Mach Tier-0 boost, halved mach_wait_until precision)"

# 2b. Deterministic ObjC Metal swizzle & queue-local M4 wait unit tests (H2, M4, M5) on BOTH arm64 and x86_64
cat > "$tmp/metal_swizzle_unit.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <assert.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdint.h>
#import <stdio.h>

/* Mock callbacks required by dx12-reflex-metal4-arm64.m */
static atomic_uint g_mock_submits = 0;
static atomic_uint g_mock_completes = 0;
static atomic_uint g_mock_probes = 0;
static atomic_uint g_mock_active_changes = 0;
static atomic_int  g_mock_last_active = -1;
static atomic_uint_least64_t g_mock_last_gen = 0;
static __thread uint64_t t_mock_present_id = 0ULL;
static os_unfair_lock g_mock_pid_lock = OS_UNFAIR_LOCK_INIT;
static uint64_t g_mock_submit_pids[64];
static uint32_t g_mock_submit_pid_cnt = 0U;

__attribute__((visibility("hidden")))
uint64_t dx12_reflex_get_active_present_id(void)
{
    return t_mock_present_id;
}

__attribute__((visibility("hidden")))
uint64_t dx12_reflex_on_gpu_present_submitted_ex(uint64_t submit_seq,
                                                 uint64_t submit_ns,
                                                 uint64_t explicit_present_id)
{
    (void)submit_seq; (void)submit_ns;
    os_unfair_lock_lock(&g_mock_pid_lock);
    if (g_mock_submit_pid_cnt < 64U) {
        g_mock_submit_pids[g_mock_submit_pid_cnt++] = explicit_present_id;
    }
    os_unfair_lock_unlock(&g_mock_pid_lock);
    atomic_fetch_add(&g_mock_submits, 1);
    return 42ULL;
}

__attribute__((visibility("hidden")))
void dx12_reflex_on_gpu_present_completed_gen(uint64_t submit_seq, uint64_t inflight_gen,
                                              uint64_t render_start_ns, uint64_t present_start_ns,
                                              uint64_t gpu_end_ns, int had_error)
{
    (void)submit_seq; (void)render_start_ns; (void)present_start_ns; (void)gpu_end_ns; (void)had_error;
    atomic_store(&g_mock_last_gen, inflight_gen);
    atomic_fetch_add(&g_mock_completes, 1);
}

__attribute__((visibility("hidden")))
void dx12_reflex_on_gpu_render_probe(uint64_t epoch, uint64_t gpu_start_ns, uint64_t gpu_end_ns)
{
    (void)epoch; (void)gpu_start_ns; (void)gpu_end_ns;
    atomic_fetch_add(&g_mock_probes, 1);
}

__attribute__((visibility("hidden")))
int dx12_reflex_epoch_has_render_probe(uint64_t epoch)
{
    (void)epoch;
    return 0;
}

__attribute__((visibility("hidden")))
void dx12_reflex_on_app_active_changed(int is_active)
{
    atomic_store(&g_mock_last_active, is_active);
    atomic_fetch_add(&g_mock_active_changes, 1);
}

__attribute__((visibility("hidden")))
void dx12_reflex_on_thermal_state_changed(int thermal_state) { (void)thermal_state; }

__attribute__((visibility("hidden")))
void dx12_reflex_on_display_hz_updated(uint32_t hz) { (void)hz; }

#import "kit/tools/dx12-reflex-metal4-arm64.m"

/* Synthetic Metal 4 feedback & options classes for deterministic H2/M4/M5 testing */
@interface SilMockFeedback : NSObject
@property (nonatomic) double GPUStartTime;
@property (nonatomic) double GPUEndTime;
@property (nonatomic, strong) NSError *error;
@end
@implementation SilMockFeedback
@end

@interface SilMockCommitOpts : NSObject {
    NSMutableArray *_handlers;
}
- (void)addFeedbackHandler:(void (^)(id))handler;
- (void)fireAll;
@end
@implementation SilMockCommitOpts
- (instancetype)init {
    self = [super init];
    if (self) _handlers = [NSMutableArray array];
    return self;
}
- (void)addFeedbackHandler:(void (^)(id))handler {
    if (handler) [_handlers addObject:[handler copy]];
}
- (void)fireAll {
    NSArray *copy = [_handlers copy];
    [_handlers removeAllObjects];
    SilMockFeedback *fb = [SilMockFeedback new];
    fb.GPUStartTime = 1.000;
    fb.GPUEndTime = 1.016;
    fb.error = nil;
    for (void (^blk)(id) in copy) blk(fb);
}
@end

static atomic_uint g_base_q3_calls = 0;
static atomic_uint g_base_q3_max_calls = 0;
static atomic_uint g_base_q4_calls = 0;
static atomic_uint g_base_q4_desc_calls = 0;
static atomic_uint g_partial_q4_calls = 0;
static atomic_uint g_super_sub_q3_calls = 0;
static atomic_uint g_q4_wait_calls = 0;
static atomic_uint g_q4_commit_opts_calls = 0;
static atomic_uint g_q4_deallocs = 0;
static atomic_uint g_cb3_deallocs = 0;
static atomic_uint g_assoc_teardowns = 0;
static const char  kTestDeallocObserverKey = 0;

@interface SilMockDeallocObserver : NSObject
@end
@implementation SilMockDeallocObserver
- (void)dealloc {
    atomic_fetch_add(&g_assoc_teardowns, 1);
}
@end

@interface SilMockQ4 : NSObject
- (void)waitForDrawable:(id)drawable;
- (void)commit:(const void *)cmdBufs count:(NSUInteger)count options:(id)options;
- (void)commit:(const void *)cmdBufs count:(NSUInteger)count;
@end
@implementation SilMockQ4
- (void)dealloc {
    atomic_fetch_add(&g_q4_deallocs, 1);
}
- (void)waitForDrawable:(__unused id)drawable {
    atomic_fetch_add(&g_q4_wait_calls, 1);
}
- (void)commit:(__unused const void *)cmdBufs count:(__unused NSUInteger)count options:(id)options {
    atomic_fetch_add(&g_q4_commit_opts_calls, 1);
    if ([options isKindOfClass:[SilMockCommitOpts class]]) {
        [(SilMockCommitOpts *)options fireAll];
    }
}
- (void)commit:(const void *)cmdBufs count:(NSUInteger)count {
    [self commit:cmdBufs count:count options:nil];
}
@end

@interface SilMockInheritedSubQ4 : SilMockQ4
@end
@implementation SilMockInheritedSubQ4
@end

@interface SilMockSuperSubQ4 : SilMockQ4
@end
@implementation SilMockSuperSubQ4
- (void)commit:(const void *)cmdBufs count:(NSUInteger)count options:(id)options {
    [super commit:cmdBufs count:count options:options];
}
@end

@interface SilMockQ3 : NSObject
@end
@implementation SilMockQ3
@end

@interface SilMockCB3 : NSObject {
    NSMutableArray *_handlers;
}
@property (nonatomic) double GPUStartTime;
@property (nonatomic) double GPUEndTime;
@property (nonatomic, strong) NSError *error;
- (void)presentDrawable:(id)drawable;
- (void)presentDrawable:(id)drawable atTime:(CFTimeInterval)t;
- (void)presentDrawable:(id)drawable afterMinimumDuration:(CFTimeInterval)d;
- (void)addCompletedHandler:(void (^)(id))handler;
- (void)commit;
@end
@implementation SilMockCB3
- (void)dealloc {
    atomic_fetch_add(&g_cb3_deallocs, 1);
}
- (instancetype)init {
    self = [super init];
    if (self) {
        _handlers = [NSMutableArray array];
        _GPUStartTime = 2.000;
        _GPUEndTime = 2.016;
    }
    return self;
}
- (void)presentDrawable:(__unused id)drawable {}
- (void)presentDrawable:(__unused id)drawable atTime:(__unused CFTimeInterval)t {}
- (void)presentDrawable:(__unused id)drawable afterMinimumDuration:(__unused CFTimeInterval)d {}
- (void)addCompletedHandler:(void (^)(id))handler {
    if (handler) [_handlers addObject:[handler copy]];
}
- (void)commit {
    NSArray *copy = [_handlers copy];
    [_handlers removeAllObjects];
    for (void (^blk)(id) in copy) blk(self);
}
@end

@interface SilMockBaseDev : NSObject
- (id)newCommandQueue;
- (id)newCommandQueueWithMaxCommandBufferCount:(NSUInteger)maxCount;
- (id)newMTL4CommandQueue;
- (id)newMTL4CommandQueueWithDescriptor:(id)desc error:(NSError *__autoreleasing *)err;
@end
@implementation SilMockBaseDev
- (id)newCommandQueue {
    atomic_fetch_add(&g_base_q3_calls, 1);
    return [SilMockQ3 new];
}
- (id)newCommandQueueWithMaxCommandBufferCount:(__unused NSUInteger)maxCount {
    atomic_fetch_add(&g_base_q3_max_calls, 1);
    return [SilMockQ3 new];
}
- (id)newMTL4CommandQueue {
    atomic_fetch_add(&g_base_q4_calls, 1);
    return [SilMockQ4 new];
}
- (id)newMTL4CommandQueueWithDescriptor:(__unused id)desc error:(__unused NSError *__autoreleasing *)err {
    atomic_fetch_add(&g_base_q4_desc_calls, 1);
    return [SilMockQ4 new];
}
@end

/* Subclass inheriting ALL factories from SilMockBaseDev (exact H2 repro!) */
@interface SilMockInheritedSubDev : SilMockBaseDev
@end
@implementation SilMockInheritedSubDev
@end

/* Subclass overriding ONLY newMTL4CommandQueue while inheriting newCommandQueue */
@interface SilMockPartialSubDev : SilMockBaseDev
@end
@implementation SilMockPartialSubDev
- (id)newMTL4CommandQueue {
    atomic_fetch_add(&g_partial_q4_calls, 1);
    return [SilMockInheritedSubQ4 new];
}
@end

/* Subclass overriding newCommandQueue and delegating via [super newCommandQueue] */
@interface SilMockSuperCallingSubDev : SilMockBaseDev
@end
@implementation SilMockSuperCallingSubDev
- (id)newCommandQueue {
    atomic_fetch_add(&g_super_sub_q3_calls, 1);
    return [super newCommandQueue];
}
@end

/* Reverse-order hierarchy: hook subclass FIRST, then base class SECOND */
@interface SilMockRevBaseDev : NSObject
- (id)newCommandQueue;
@end
@implementation SilMockRevBaseDev
- (id)newCommandQueue { return [SilMockQ3 new]; }
@end

@interface SilMockRevSubDev : SilMockRevBaseDev
@end
@implementation SilMockRevSubDev
@end

typedef struct {
    SilMockBaseDev *baseDev;
    SilMockInheritedSubDev *subDev;
    SilMockPartialSubDev *partDev;
    SilMockSuperCallingSubDev *supDev;
    atomic_int *null_failures;
} RaceArg;

static void *concurrent_swizzle_worker(void *arg)
{
    RaceArg *ra = (RaceArg *)arg;
    @autoreleasepool {
        for (int i = 0; i < 150; i++) {
            arm_device_and_probe_queues((id<MTLDevice>)ra->baseDev);
            arm_device_and_probe_queues((id<MTLDevice>)ra->subDev);
            arm_device_and_probe_queues((id<MTLDevice>)ra->partDev);
            arm_device_and_probe_queues((id<MTLDevice>)ra->supDev);
            if (![ra->baseDev newCommandQueue]) atomic_fetch_add(ra->null_failures, 1);
            if (![ra->subDev newCommandQueue]) atomic_fetch_add(ra->null_failures, 1);
            if (![ra->subDev newMTL4CommandQueue]) atomic_fetch_add(ra->null_failures, 1);
            if (![ra->partDev newCommandQueue]) atomic_fetch_add(ra->null_failures, 1);
            if (![ra->partDev newMTL4CommandQueue]) atomic_fetch_add(ra->null_failures, 1);
            if (![ra->supDev newCommandQueue]) atomic_fetch_add(ra->null_failures, 1);
        }
    }
    return NULL;
}

typedef struct {
    SilMockQ4 *queue;
    id drawable;
    uint64_t present_id;
    dispatch_semaphore_t waited;
} CrossThreadWaitArg;

static void *wait_on_thread_a(void *arg)
{
    CrossThreadWaitArg *wa = (CrossThreadWaitArg *)arg;
    @autoreleasepool {
        t_mock_present_id = wa->present_id;
        [wa->queue waitForDrawable:wa->drawable];
        t_mock_present_id = 0ULL;
        dispatch_semaphore_signal(wa->waited);
    }
    return NULL;
}

typedef struct {
    SilMockCB3 *cb;
    id drawable;
    uint64_t present_id;
    dispatch_semaphore_t marked;
} CrossThreadCb3Arg;

static void *present_cb3_on_thread(void *arg)
{
    CrossThreadCb3Arg *ca = (CrossThreadCb3Arg *)arg;
    @autoreleasepool {
        t_mock_present_id = ca->present_id;
        [ca->cb presentDrawable:ca->drawable];
        t_mock_present_id = 0ULL;
        dispatch_semaphore_signal(ca->marked);
    }
    return NULL;
}

int main(void)
{
    @autoreleasepool {
        dx12_reflex_metal_init(0);
        /* Point g_cls_mtl4_commit_options to our deterministic mock so M4/M5 tests
         * run identically on both arm64 and x86_64 across macOS 15-27! */
        g_cls_mtl4_commit_options = [SilMockCommitOpts class];

        /* --- 1. H2: Inheritance-safe device & queue swizzling (ZERO NULL shadow slots) --- */
        SilMockBaseDev *baseDev = [SilMockBaseDev new];
        SilMockInheritedSubDev *inhSub = [SilMockInheritedSubDev new];
        SilMockPartialSubDev *partSub = [SilMockPartialSubDev new];
        SilMockSuperCallingSubDev *supSub = [SilMockSuperCallingSubDev new];

        arm_device_and_probe_queues((id<MTLDevice>)baseDev);
        uint32_t cnt_after_base = atomic_load(&g_dev_hook_cnt);
        assert(cnt_after_base == 1U);

        /* Registering a subclass that inherits all hooked factories MUST NOT publish
         * a NULL shadow slot and MUST still invoke the real superclass factories! */
        arm_device_and_probe_queues((id<MTLDevice>)inhSub);
        assert(atomic_load(&g_dev_hook_cnt) == cnt_after_base);

        uint32_t q3_before = atomic_load(&g_base_q3_calls);
        uint32_t q3m_before = atomic_load(&g_base_q3_max_calls);
        uint32_t q4_before = atomic_load(&g_base_q4_calls);
        uint32_t q4d_before = atomic_load(&g_base_q4_desc_calls);
        id r1 = [inhSub newCommandQueue];
        id r2 = [inhSub newCommandQueueWithMaxCommandBufferCount:8];
        id r3 = [inhSub newMTL4CommandQueue];
        NSError *err = nil;
        id r4 = [inhSub newMTL4CommandQueueWithDescriptor:nil error:&err];
        assert(r1 != nil && atomic_load(&g_base_q3_calls) == q3_before + 1U);
        assert(r2 != nil && atomic_load(&g_base_q3_max_calls) == q3m_before + 1U);
        assert(r3 != nil && atomic_load(&g_base_q4_calls) == q4_before + 1U);
        assert(r4 != nil && atomic_load(&g_base_q4_desc_calls) == q4d_before + 1U);

        /* Partial override subclass: inherited newCommandQueue resolves to base,
         * overridden newMTL4CommandQueue resolves to subclass! */
        arm_device_and_probe_queues((id<MTLDevice>)partSub);
        uint32_t pq3_b = atomic_load(&g_base_q3_calls);
        uint32_t pq4_b = atomic_load(&g_partial_q4_calls);
        id pr1 = [partSub newCommandQueue];
        id pr2 = [partSub newMTL4CommandQueue];
        assert(pr1 != nil && atomic_load(&g_base_q3_calls) == pq3_b + 1U);
        assert(pr2 != nil && atomic_load(&g_partial_q4_calls) == pq4_b + 1U);

        /* Override subclass calling [super newCommandQueue]: zero recursion, invokes both! */
        arm_device_and_probe_queues((id<MTLDevice>)supSub);
        uint32_t sq3_sub_b = atomic_load(&g_super_sub_q3_calls);
        uint32_t sq3_base_b = atomic_load(&g_base_q3_calls);
        id sr1 = [supSub newCommandQueue];
        assert(sr1 != nil);
        assert(atomic_load(&g_super_sub_q3_calls) == sq3_sub_b + 1U);
        assert(atomic_load(&g_base_q3_calls) == sq3_base_b + 1U);

        /* Reverse registration order: subclass hooked FIRST, superclass hooked SECOND */
        SilMockRevSubDev *revSub = [SilMockRevSubDev new];
        SilMockRevBaseDev *revBase = [SilMockRevBaseDev new];
        arm_device_and_probe_queues((id<MTLDevice>)revSub);
        arm_device_and_probe_queues((id<MTLDevice>)revBase);
        assert([revSub newCommandQueue] != nil);
        assert([revBase newCommandQueue] != nil);

        /* Queue subclass inheritance (both inherited-only and [super ...] calling) */
        SilMockSuperSubQ4 *supQ4 = [SilMockSuperSubQ4 new];
        arm_mtl4_queue_class([SilMockInheritedSubQ4 class]);
        arm_mtl4_queue_class([SilMockSuperSubQ4 class]);
        const void *dummyBufs[1] = { (const void *)0x1 };
        id dummyDrw = [NSObject new];
        uint32_t sub_before = atomic_load(&g_mock_submits);
        [supQ4 waitForDrawable:dummyDrw];
        [supQ4 commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        assert(atomic_load(&g_mock_submits) == sub_before + 1U);
        assert(atomic_load(&g_mock_last_gen) == 42ULL);

        /* --- 2. M4: Concurrent multi-threaded registration + immediate reentrant calls --- */
        atomic_int null_failures = 0;
        RaceArg ra = { baseDev, inhSub, partSub, supSub, &null_failures };
        pthread_t threads[8];
        for (int t = 0; t < 8; t++) {
            assert(pthread_create(&threads[t], NULL, concurrent_swizzle_worker, &ra) == 0);
        }
        for (int t = 0; t < 8; t++) {
            assert(pthread_join(threads[t], NULL) == 0);
        }
        assert(atomic_load(&null_failures) == 0);

        /* --- 3. M5: Queue-local (NOT thread-local) waitForDrawable: tracking --- */
        SilMockQ4 *qA = [SilMockQ4 new];
        SilMockQ4 *qB = [SilMockQ4 new];
        arm_mtl4_queue_class([SilMockQ4 class]);

        /* 3a. Cross-thread M2(b) Metal 4 reversed worker commit:
         *     Thread A waits on qA with present_id=101, Thread B waits on qB with present_id=202;
         *     worker (main thread, t_mock_present_id=0) commits qB FIRST then qA SECOND ->
         *     explicit_present_id MUST ride on the ObjC associated object (202 then 101)! */
        uint32_t ct_sub_b = atomic_load(&g_mock_submits);
        uint32_t ct_cmp_b = atomic_load(&g_mock_completes);
        os_unfair_lock_lock(&g_mock_pid_lock);
        g_mock_submit_pid_cnt = 0U;
        os_unfair_lock_unlock(&g_mock_pid_lock);
        dispatch_semaphore_t semA = dispatch_semaphore_create(0);
        dispatch_semaphore_t semB = dispatch_semaphore_create(0);
        CrossThreadWaitArg waA = { qA, dummyDrw, 101ULL, semA };
        CrossThreadWaitArg waB = { qB, dummyDrw, 202ULL, semB };
        pthread_t wtA, wtB;
        assert(pthread_create(&wtA, NULL, wait_on_thread_a, &waA) == 0);
        assert(pthread_create(&wtB, NULL, wait_on_thread_a, &waB) == 0);
        dispatch_semaphore_wait(semA, DISPATCH_TIME_FOREVER);
        dispatch_semaphore_wait(semB, DISPATCH_TIME_FOREVER);
        pthread_join(wtA, NULL);
        pthread_join(wtB, NULL);
        assert(t_mock_present_id == 0ULL);
        [qB commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        [qA commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        assert(atomic_load(&g_mock_submits) == ct_sub_b + 2U);
        assert(atomic_load(&g_mock_completes) == ct_cmp_b + 2U);
        assert(g_mock_submit_pid_cnt == 2U);
        assert(g_mock_submit_pids[0] == 202ULL);
        assert(g_mock_submit_pids[1] == 101ULL);

        /* 3b. Interleaved two-queue on ONE thread:
         *     wait(qA), wait(qB), commit(qA) -> present #1, commit(qB) -> present #2,
         *     commit(qA) without wait -> non-present (NOT present #3)! */
        uint32_t il_sub_b = atomic_load(&g_mock_submits);
        uint32_t il_cmp_b = atomic_load(&g_mock_completes);
        [qA waitForDrawable:dummyDrw];
        [qB waitForDrawable:dummyDrw];
        [qA commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        assert(atomic_load(&g_mock_submits) == il_sub_b + 1U);
        assert(atomic_load(&g_mock_completes) == il_cmp_b + 1U);
        [qB commit:dummyBufs count:1]; /* commit:count: path must ALSO see qB's marker! */
        assert(atomic_load(&g_mock_submits) == il_sub_b + 2U);
        assert(atomic_load(&g_mock_completes) == il_cmp_b + 2U);
        /* Non-present follow-up commit on qA MUST NOT be misclassified as present */
        [qA commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        assert(atomic_load(&g_mock_submits) == il_sub_b + 2U);

        /* 3c. Deterministic M5 object-lifetime, dealloc, weak-nil, unique-identity, and
         *     supplemental address-reuse checks (zero dependence on allocator reuse!). */
        uint32_t reuse_sub_b = atomic_load(&g_mock_submits);
        uint32_t q4_dealloc_b = atomic_load(&g_q4_deallocs);
        uint32_t assoc_td_b = atomic_load(&g_assoc_teardowns);
        /* Deterministic unique object identity: waiting on qU1 never marks distinct live qU2 */
        @autoreleasepool {
            SilMockQ4 *qU1 = [SilMockQ4 new];
            SilMockQ4 *qU2 = [SilMockQ4 new];
            assert(qU1 != qU2);
            [qU1 waitForDrawable:dummyDrw];
            assert(mtl4_peek_wait_queue(qU1) == 1);
            assert(mtl4_peek_wait_queue(qU2) == 0);
            [qU2 commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
            assert(atomic_load(&g_mock_submits) == reuse_sub_b);
            assert(mtl4_peek_wait_queue(qU1) == 1);
            [qU1 commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
            assert(atomic_load(&g_mock_submits) == reuse_sub_b + 1U);
            assert(mtl4_peek_wait_queue(qU1) == 0);
            reuse_sub_b = atomic_load(&g_mock_submits);
        }
        assert(atomic_load(&g_q4_deallocs) == q4_dealloc_b + 2U);
        q4_dealloc_b = atomic_load(&g_q4_deallocs);

        /* Deterministic abandonment & ObjC association teardown + non-flaky supplemental reuse loop */
        uintptr_t abandoned_ptrs[256];
        int abandoned_cnt = 0;
        int reused_q4_hits = 0;
        for (int k = 0; k < 256; k++) {
            uintptr_t p_old = 0;
            __weak SilMockQ4 *weakAbandoned = nil;
            @autoreleasepool {
                __attribute__((objc_precise_lifetime)) SilMockQ4 *abandoned = [SilMockQ4 new];
                weakAbandoned = abandoned;
                p_old = (uintptr_t)(__bridge void *)abandoned;
                objc_setAssociatedObject(abandoned, &kTestDeallocObserverKey,
                                         [SilMockDeallocObserver new], OBJC_ASSOCIATION_RETAIN);
                [abandoned waitForDrawable:dummyDrw];
                assert(mtl4_peek_wait_queue(abandoned) == 1);
                assert(weakAbandoned != nil);
                (void)[abandoned self];
            }
            /* Dealloc & associated-object teardown MUST have run deterministically! */
            assert(weakAbandoned == nil);
            assert(atomic_load(&g_q4_deallocs) == q4_dealloc_b + (uint32_t)(k * 2 + 1));
            assert(atomic_load(&g_assoc_teardowns) == assoc_td_b + (uint32_t)(k + 1));
            abandoned_ptrs[abandoned_cnt++] = p_old;
            @autoreleasepool {
                SilMockQ4 *fresh = [SilMockQ4 new];
                uintptr_t p_new = (uintptr_t)(__bridge void *)fresh;
                for (int j = 0; j < abandoned_cnt; j++) {
                    if (abandoned_ptrs[j] == p_new) {
                        reused_q4_hits++;
                        break;
                    }
                }
                assert(mtl4_peek_wait_queue(fresh) == 0);
                [fresh commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
            }
            assert(atomic_load(&g_q4_deallocs) == q4_dealloc_b + (uint32_t)(k * 2 + 2));
        }
        assert(atomic_load(&g_mock_submits) == reuse_sub_b);

        /* 3d. Delayed commit (> 600 ms): ZERO arbitrary 500 ms TTL expiry loss! */
        uint32_t delay_sub_b = atomic_load(&g_mock_submits);
        uint32_t delay_cmp_b = atomic_load(&g_mock_completes);
        [qA waitForDrawable:dummyDrw];
        struct timespec delay650 = { 0, 650000000L }; /* 650 ms > old 500 ms TTL */
        nanosleep(&delay650, NULL);
        assert(mtl4_peek_wait_queue(qA) == 1);
        [qA commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        assert(atomic_load(&g_mock_submits) == delay_sub_b + 1U);
        assert(atomic_load(&g_mock_completes) == delay_cmp_b + 1U);

        /* 3e. Zero fixed-table eviction under 100 simultaneous live waited queues! */
        uint32_t live_sub_b = atomic_load(&g_mock_submits);
        [qA waitForDrawable:dummyDrw];
        NSMutableArray<SilMockQ4 *> *liveQueues = [NSMutableArray arrayWithCapacity:100];
        for (int k = 0; k < 100; k++) {
            SilMockQ4 *lq = [SilMockQ4 new];
            [lq waitForDrawable:dummyDrw];
            [liveQueues addObject:lq];
        }
        assert(mtl4_peek_wait_queue(qA) == 1);
        [qA commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        for (SilMockQ4 *lq in liveQueues) {
            [lq commit:dummyBufs count:1 options:[SilMockCommitOpts new]];
        }
        assert(atomic_load(&g_mock_submits) == live_sub_b + 101U);

        /* 3f. Metal 3 cross-thread M2(b) reversed worker commit + deterministic M5 lifetime/teardown */
        arm_mtl3_cmdbuf_class([SilMockCB3 class]);
        uint32_t m3_sub_b = atomic_load(&g_mock_submits);
        uint32_t m3_cmp_b = atomic_load(&g_mock_completes);
        @autoreleasepool {
            os_unfair_lock_lock(&g_mock_pid_lock);
            g_mock_submit_pid_cnt = 0U;
            os_unfair_lock_unlock(&g_mock_pid_lock);
            SilMockCB3 *cbA = [SilMockCB3 new];
            SilMockCB3 *cbB = [SilMockCB3 new];
            dispatch_semaphore_t csemA = dispatch_semaphore_create(0);
            dispatch_semaphore_t csemB = dispatch_semaphore_create(0);
            CrossThreadCb3Arg caA = { cbA, dummyDrw, 303ULL, csemA };
            CrossThreadCb3Arg caB = { cbB, dummyDrw, 404ULL, csemB };
            pthread_t ctA, ctB;
            assert(pthread_create(&ctA, NULL, present_cb3_on_thread, &caA) == 0);
            assert(pthread_create(&ctB, NULL, present_cb3_on_thread, &caB) == 0);
            dispatch_semaphore_wait(csemA, DISPATCH_TIME_FOREVER);
            dispatch_semaphore_wait(csemB, DISPATCH_TIME_FOREVER);
            pthread_join(ctA, NULL);
            pthread_join(ctB, NULL);
            assert(t_mock_present_id == 0ULL);
            [cbB commit];
            [cbA commit];
            assert(g_mock_submit_pid_cnt == 2U);
            assert(g_mock_submit_pids[0] == 404ULL);
            assert(g_mock_submit_pids[1] == 303ULL);
        }
        assert(atomic_load(&g_mock_submits) == m3_sub_b + 2U);
        assert(atomic_load(&g_mock_completes) == m3_cmp_b + 2U);

        uint32_t m3_reuse_sub_b = atomic_load(&g_mock_submits);
        uint32_t cb3_dealloc_b = atomic_load(&g_cb3_deallocs);
        uint32_t cb3_assoc_b = atomic_load(&g_assoc_teardowns);
        /* Deterministic unique object identity for Metal 3 command buffers */
        @autoreleasepool {
            SilMockCB3 *cbU1 = [SilMockCB3 new];
            SilMockCB3 *cbU2 = [SilMockCB3 new];
            assert(cbU1 != cbU2);
            [cbU1 presentDrawable:dummyDrw];
            [cbU2 commit];
            assert(atomic_load(&g_mock_submits) == m3_reuse_sub_b);
            [cbU1 commit];
            assert(atomic_load(&g_mock_submits) == m3_reuse_sub_b + 1U);
            m3_reuse_sub_b = atomic_load(&g_mock_submits);
        }
        assert(atomic_load(&g_cb3_deallocs) == cb3_dealloc_b + 2U);
        cb3_dealloc_b = atomic_load(&g_cb3_deallocs);

        uintptr_t abandoned_cb3[256];
        int abandoned_cb3_cnt = 0;
        int reused_cb3_hits = 0;
        for (int k = 0; k < 256; k++) {
            uintptr_t p_old = 0;
            __weak SilMockCB3 *weakCb = nil;
            @autoreleasepool {
                __attribute__((objc_precise_lifetime)) SilMockCB3 *abandoned = [SilMockCB3 new];
                weakCb = abandoned;
                p_old = (uintptr_t)(__bridge void *)abandoned;
                objc_setAssociatedObject(abandoned, &kTestDeallocObserverKey,
                                         [SilMockDeallocObserver new], OBJC_ASSOCIATION_RETAIN);
                [abandoned presentDrawable:dummyDrw];
                assert(weakCb != nil);
                (void)[abandoned self];
                /* Abandoned without commit -> dealloc must auto-free associated marker! */
            }
            assert(weakCb == nil);
            assert(atomic_load(&g_cb3_deallocs) == cb3_dealloc_b + (uint32_t)(k * 2 + 1));
            assert(atomic_load(&g_assoc_teardowns) == cb3_assoc_b + (uint32_t)(k + 1));
            abandoned_cb3[abandoned_cb3_cnt++] = p_old;
            @autoreleasepool {
                SilMockCB3 *fresh = [SilMockCB3 new];
                uintptr_t p_new = (uintptr_t)(__bridge void *)fresh;
                for (int j = 0; j < abandoned_cb3_cnt; j++) {
                    if (abandoned_cb3[j] == p_new) {
                        reused_cb3_hits++;
                        break;
                    }
                }
                /* Commit WITHOUT presentDrawable: must NOT inherit abandoned marker! */
                [fresh commit];
            }
            assert(atomic_load(&g_cb3_deallocs) == cb3_dealloc_b + (uint32_t)(k * 2 + 2));
        }
        assert(atomic_load(&g_mock_submits) == m3_reuse_sub_b);

        /* 100 simultaneous live Metal 3 command buffers -> ZERO eviction! */
        uint32_t m3_live_sub_b = atomic_load(&g_mock_submits);
        NSMutableArray<SilMockCB3 *> *liveCbs = [NSMutableArray arrayWithCapacity:100];
        for (int k = 0; k < 100; k++) {
            SilMockCB3 *cb = [SilMockCB3 new];
            [cb presentDrawable:dummyDrw];
            [liveCbs addObject:cb];
        }
        for (SilMockCB3 *cb in liveCbs) {
            [cb commit];
        }
        assert(atomic_load(&g_mock_submits) == m3_live_sub_b + 100U);

        printf("METAL_SWIZZLE_UNIT_OK h2_dev_hooks=%u submits=%u completes=%u reused_q4=%d reused_cb3=%d\n",
               (unsigned)atomic_load(&g_dev_hook_cnt),
               (unsigned)atomic_load(&g_mock_submits),
               (unsigned)atomic_load(&g_mock_completes),
               reused_q4_hits, reused_cb3_hits);
    }
    return 0;
}
EOF

for arch in arm64 x86_64; do
  clang -O2 -Wall -Wextra -Werror -Wno-unused-function -fobjc-arc -arch "$arch" \
    -mmacosx-version-min=15.0 -I"$root" -weak_framework Metal -framework Foundation \
    -o "$tmp/metal_swizzle_$arch" "$tmp/metal_swizzle_unit.m"
  codesign -fs - "$tmp/metal_swizzle_$arch" >/dev/null 2>&1
  msout=$("$tmp/metal_swizzle_$arch" 2>&1) || fail "metal swizzle unit test failed ($arch): $msout"
  echo "$msout" | grep -q 'METAL_SWIZZLE_UNIT_OK' || fail "metal swizzle unit missing OK ($arch): $msout"
  echo "  [$arch] $msout"
done
pass "ObjC Metal swizzle unit tests on arm64 + x86_64 (H2 superclass/subclass inheritance & [super ...] safety, M4 atomic concurrent swizzle stress, M5 cross-thread & interleaved two-queue waitForDrawable: tracking)"

# 3. Live End-to-End ARM64 Integration Test (Real Metal 4 + Metal 3 GPU commits + NvAPI_D3D_GetLatency + Debug 1s telemetry + Splash clamp)
mkdir -p "$tmp/arm_fw"
cat > "$tmp/fake_d3dm_arm_gl.S" <<'EOF'
.text
.p2align 4
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .long 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7100b11f, 0x5a9f03e0, 0xf84107f2, 0xd65f03c0

.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .long 0xf81f0ff2, 0xb9400028, 0x51404108, 0x7102211f, 0x540000e1, 0x52800000, 0x7900083f
    .long 0x3900183f, 0xb900083f, 0x3900303f, 0x14000002, 0x12800000, 0xf84107f2, 0xd65f03c0

.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .long 0xf81f0ff2, 0x52800000, 0xf84107f2, 0xd65f03c0

// Exact GPTK 4.0b4 arm64 NvAPI_D3D_GetLatency stub (15 words, word 8 is `bl _bzero`)
.p2align 4
.globl __ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS
__ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS:
    .long 0xb9400028, 0x51404d08, 0x7130a11f, 0x54000141
    .long 0xf81e0ff2, 0xa9017bfd, 0x91002020, 0x52878001
    bl    _bzero
    .long 0x52800000, 0xa9417bfd, 0xf84207f2, 0xd65f03c0
    .long 0x12800000, 0xd65f03c0

.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    .long 0xd10403ff, 0xf90053f2, 0x6d0b23e9, 0xa90c5ff8
    mov w0, #0
    ldp x24, x23, [sp, #0xc0]
    ldp d9, d8, [sp, #0xb0]
    ldr x18, [sp, #0xa0]
    add sp, sp, #0x100
    ret
EOF
clang -arch arm64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/arm_fw/D3DMetal.framework" "$tmp/fake_d3dm_arm_gl.S"
codesign -fs - "$tmp/arm_fw/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/live_metal_probe.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <objc/message.h>
#import <stdatomic.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

typedef struct {
    uint32_t version;
    uint8_t  bLowLatencyMode;
    uint8_t  bLowLatencyBoost;
    uint8_t  pad0[2];
    uint32_t minimumIntervalUs;
    uint8_t  bUseMarkersToOptimize;
    uint8_t  rsvd[31];
} NvSetSleepModeParamsV1;

typedef struct {
    uint64_t frameID;
    uint64_t inputSampleTime;
    uint64_t simStartTime;
    uint64_t simEndTime;
    uint64_t renderSubmitStartTime;
    uint64_t renderSubmitEndTime;
    uint64_t presentStartTime;
    uint64_t presentEndTime;
    uint64_t driverStartTime;
    uint64_t driverEndTime;
    uint64_t osRenderQueueStartTime;
    uint64_t osRenderQueueEndTime;
    uint64_t gpuRenderStartTime;
    uint64_t gpuRenderEndTime;
    uint32_t gpuActiveRenderTimeUs;
    uint32_t gpuFrameTimeUs;
    uint8_t  rsvd[120];
} NvLatencyFrameReport;

typedef struct {
    uint32_t             version;
    uint32_t             pad0;
    NvLatencyFrameReport frameReport[64];
    uint8_t              rsvd[32];
} NvLatencyResultParamsV1;

typedef int32_t (*set_sleep_fn)(void *, const void *);
typedef int32_t (*sleep_fn)(void *);
typedef int32_t (*get_lat_fn)(void *, void *);
typedef int32_t (*present1_fn)(void *, uint32_t, uint32_t, const void *);

static int32_t call2_x18_checked(void *fn, uint64_t a0, uint64_t a1, uint64_t sent, uint64_t *got_x18) {
    /* In a plain macOS binary without Wine's x18-preserve kernel flag, an async XNU
     * IRQ can zero x18 to 0x0; retry up to 4x on 0x0 while failing immediately on any
     * non-zero corruption (a trampoline bug would fail deterministically every try). */
    int32_t ret = 0;
    for (int attempt = 0; attempt < 4; attempt++) {
        register uint64_t r0 __asm__("x0") = a0;
        register uint64_t r1 __asm__("x1") = a1;
        uint64_t sv = 0, gt = 0;
        __asm__ volatile(
            "mov %[sv], x18\n mov x18, %[sn]\n blr %[fn]\n mov %[gt], x18\n mov x18, %[sv]\n"
            : "+r"(r0), "+r"(r1), [sv]"=&r"(sv), [gt]"=&r"(gt)
            : [fn]"r"(fn), [sn]"r"(sent)
            : "x2","x3","x4","x5","x6","x7","x8","x9","x10","x11","x12","x13","x14","x15","x16","x17","x30","memory","cc"
        );
        ret = (int32_t)r0;
        *got_x18 = gt;
        if (gt == sent || gt != 0ULL) break;
    }
    return ret;
}

int main(void) {
    @autoreleasepool {
        const char *fw = getenv("FAKE_FW");
        if (!fw) return 10;
        void *h = dlopen(fw, RTLD_NOW);
        if (!h) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 11; }

        set_sleep_fn fn_set = (set_sleep_fn)dlsym(h, "_ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
        sleep_fn     fn_slp = (sleep_fn)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
        get_lat_fn   fn_lat = (get_lat_fn)dlsym(h, "_ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS");
        present1_fn  fn_p1  = (present1_fn)dlsym(h, "_ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
        if (!fn_set || !fn_slp || !fn_lat || !fn_p1) return 12;

        /* 1. Verify GetLatency fail-closed on wrong version + x18 preservation */
        NvLatencyResultParamsV1 lat;
        memset(&lat, 0x77, sizeof(lat));
        lat.version = 0x99999U;
        uint64_t gx = 0;
        const uint64_t sent = 0x1122334455667788ULL;
        if (call2_x18_checked((void *)fn_lat, 0, (uint64_t)(uintptr_t)&lat, sent, &gx) != -1 || gx != sent) return 20;
        if (lat.frameReport[0].frameID != 0x7777777777777777ULL) return 21;

        /* 2. Verify 500 FPS Splash Clamp (2000 us -> clamped to 6250 us @ SIL_DISPLAY_HZ=160) */
        NvSetSleepModeParamsV1 p;
        memset(&p, 0, sizeof(p));
        p.version = 0x1002cU; p.bLowLatencyMode = 1; p.bLowLatencyBoost = 1; p.minimumIntervalUs = 2000U;
        if (fn_set(NULL, &p) != 0) return 22;
        if (fn_slp(NULL) != 0) return 23; /* anchor */
        uint64_t st0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        for (int i = 0; i < 4; i++) {
            if (fn_slp(NULL) != 0) return 24;
        }
        double splash_ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - st0) / 1e6;
        /* 4 * 6.25 ms = 25 ms (unclamped would be 4 * 2.0 ms = 8 ms!) */
        if (splash_ms < 20.0 || splash_ms > 42.0) {
            fprintf(stderr, "splash clamp mismatch: %.2f ms\n", splash_ms);
            return 25;
        }

        /* Switch to uncapped LowLatency + Boost for real Metal 4 & Metal 3 feedback tap test */
        p.minimumIntervalUs = 0U;
        if (fn_set(NULL, &p) != 0) return 26;

        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return 27;

        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = dev;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = YES;
        layer.drawableSize = CGSizeMake(64, 64);

        /* 3. Live Metal 4 test (if macOS 26+): single-use options + REUSED MTL4CommitOptions +
         *    interleaved empty CommitSignalFeedback fence CBs! */
        int m4_caller_cbs = 0;
        int m4_reused_cbs = 0;
        int m4_tested = 0;
        if (@available(macOS 26.0, *)) {
            if ([dev respondsToSelector:@selector(newMTL4CommandQueue)]) {
                m4_tested = 1;
                id<MTL4CommandQueue> q4 = [dev newMTL4CommandQueue];
                id<MTL4CommandAllocator> alloc = [dev newCommandAllocator];
                id<MTL4CommandBuffer> cb4 = [dev newCommandBuffer];
                __block atomic_int caller_done = 0;

                /* 3a. Single-use MTL4CommitOptions (6 frames) */
                for (int f = 0; f < 6; f++) {
                    @autoreleasepool {
                        fn_slp(NULL);
                        struct timespec work = { 0, 1000000L }; /* 1 ms simulated CPU prep */
                        nanosleep(&work, NULL);
                        fn_p1(NULL, 0, 0, NULL);

                        [alloc reset];
                        [cb4 beginCommandBufferWithAllocator:alloc];
                        [cb4 endCommandBuffer];

                        id<CAMetalDrawable> drw = [layer nextDrawable];
                        if (!drw) return 30;
                        /* Verify framebufferOnly was NEVER mutated! */
                        if (!layer.framebufferOnly) return 29;
                        [q4 waitForDrawable:drw];

                        MTL4CommitOptions *opts = [MTL4CommitOptions new];
                        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                        [opts addFeedbackHandler:^(__unused id<MTL4CommitFeedback> fb) {
                            atomic_fetch_add(&caller_done, 1);
                            dispatch_semaphore_signal(sem);
                        }];
                        const id<MTL4CommandBuffer> arr[1] = { cb4 };
                        [q4 commit:arr count:1 options:opts];
                        [q4 signalDrawable:drw];
                        [drw present];
                        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                    }
                }
                m4_caller_cbs = atomic_load(&caller_done);
                if (m4_caller_cbs != 6) return 31;

                /* 3b. REUSED MTL4CommitOptions across 5 frames + interleaved empty
                 *     CommitSignalFeedback-style non-present CBs (10 total commits on 1 options!).
                 *     Note: Apple Metal 4 drains MTL4CommitOptions feedback handlers on each
                 *     commit:count:options:, so re-adding caller feedback per commit exercises
                 *     both handler preservation and reused-options tracking without accumulation. */
                __block atomic_int shared_done = 0;
                dispatch_semaphore_t shared_sem = dispatch_semaphore_create(0);
                MTL4CommitOptions *sharedOpts = [MTL4CommitOptions new];
                for (int f = 0; f < 5; f++) {
                    @autoreleasepool {
                        /* Empty post-Present CommitSignalFeedback fence CB reusing sharedOpts */
                        [alloc reset];
                        [cb4 beginCommandBufferWithAllocator:alloc];
                        [cb4 endCommandBuffer];
                        [sharedOpts addFeedbackHandler:^(__unused id<MTL4CommitFeedback> fb) {
                            atomic_fetch_add(&shared_done, 1);
                            dispatch_semaphore_signal(shared_sem);
                        }];
                        const id<MTL4CommandBuffer> fenceArr[1] = { cb4 };
                        [q4 commit:fenceArr count:1 options:sharedOpts];
                        if (dispatch_semaphore_wait(shared_sem, dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC)) != 0) {
                            fprintf(stderr, "3b fence commit %d timed out\n", f);
                            return 43;
                        }

                        /* Real frame Present reusing the EXACT SAME sharedOpts */
                        fn_slp(NULL);
                        struct timespec work = { 0, 1000000L };
                        nanosleep(&work, NULL);
                        fn_p1(NULL, 0, 0, NULL);

                        [alloc reset];
                        [cb4 beginCommandBufferWithAllocator:alloc];
                        [cb4 endCommandBuffer];
                        id<CAMetalDrawable> drw = [layer nextDrawable];
                        if (!drw) return 38;
                        [q4 waitForDrawable:drw];
                        [sharedOpts addFeedbackHandler:^(__unused id<MTL4CommitFeedback> fb) {
                            atomic_fetch_add(&shared_done, 1);
                            dispatch_semaphore_signal(shared_sem);
                        }];
                        const id<MTL4CommandBuffer> presArr[1] = { cb4 };
                        [q4 commit:presArr count:1 options:sharedOpts];
                        [q4 signalDrawable:drw];
                        [drw present];
                        if (dispatch_semaphore_wait(shared_sem, dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC)) != 0) {
                            fprintf(stderr, "3b present commit %d timed out\n", f);
                            return 44;
                        }
                    }
                }
                m4_reused_cbs = atomic_load(&shared_done);
                if (m4_reused_cbs != 10) {
                    fprintf(stderr, "reused MTL4CommitOptions caller cbs=%d (expected 10)\n", m4_reused_cbs);
                    return 39;
                }

                /* 3c. Split two-queue Metal 4 (render queue via newMTL4CommandQueue + dedicated
                 *     present queue via newMTL4CommandQueueWithDescriptor:error:, matching host
                 *     GPTK D3DMetal) + options==nil + commit:count: coverage! */
                NSError *qerr = nil;
                MTL4CommandQueueDescriptor *qdesc = [MTL4CommandQueueDescriptor new];
                id<MTL4CommandQueue> q4_pres = [dev newMTL4CommandQueueWithDescriptor:qdesc error:&qerr];
                if (!q4_pres) {
                    fprintf(stderr, "newMTL4CommandQueueWithDescriptor failed: %s\n",
                            qerr ? qerr.localizedDescription.UTF8String : "nil");
                    return 41;
                }
                id<MTL4CommandAllocator> renAlloc = [dev newCommandAllocator];
                id<MTL4CommandBuffer> renCb = [dev newCommandBuffer];
                id<MTLBuffer> workBuf = [dev newBufferWithLength:(16U * 1024U * 1024U)
                                                         options:MTLResourceStorageModeShared];
                id<MTLSharedEvent> syncEv = [dev newSharedEvent];
                MTLSharedEventListener *evListener = [[MTLSharedEventListener alloc] init];
                uint64_t evVal = 0ULL;

                for (int f = 0; f < 4; f++) {
                    @autoreleasepool {
                        fn_slp(NULL);
                        struct timespec work = { 0, 1000000L };
                        nanosleep(&work, NULL);

                        /* Separate render queue executes real GPU fill work via commit:count: */
                        [renAlloc reset];
                        [renCb beginCommandBufferWithAllocator:renAlloc];
                        id<MTL4ComputeCommandEncoder> ce = [renCb computeCommandEncoder];
                        [ce fillBuffer:workBuf range:NSMakeRange(0, 16U * 1024U * 1024U) value:(uint8_t)(f + 1)];
                        [ce endEncoding];
                        [renCb endCommandBuffer];
                        const id<MTL4CommandBuffer> renArr[1] = { renCb };
                        [q4 commit:renArr count:1];
                        uint64_t renSig = ++evVal;
                        [q4 signalEvent:syncEv value:renSig];

                        fn_p1(NULL, 0, 0, NULL);

                        /* Dedicated present queue waits on render event and presents using
                         * options:nil (f=0,1) and commit:count: (f=2,3) */
                        [alloc reset];
                        [cb4 beginCommandBufferWithAllocator:alloc];
                        [cb4 endCommandBuffer];
                        id<CAMetalDrawable> drw = [layer nextDrawable];
                        if (!drw) return 42;
                        [q4_pres waitForEvent:syncEv value:renSig];
                        [q4_pres waitForDrawable:drw];
                        const id<MTL4CommandBuffer> presArr[1] = { cb4 };
                        if (f < 2) {
                            MTL4CommitOptions *nilOpts = nil;
                            [q4_pres commit:presArr count:1 options:nilOpts];
                        } else {
                            [q4_pres commit:presArr count:1];
                        }
                        [q4_pres signalDrawable:drw];
                        uint64_t presSig = ++evVal;
                        [q4_pres signalEvent:syncEv value:presSig];
                        [drw present];

                        dispatch_semaphore_t evSem = dispatch_semaphore_create(0);
                        [syncEv notifyListener:evListener atValue:presSig block:^(__unused id<MTLSharedEvent> e, __unused uint64_t v) {
                            dispatch_semaphore_signal(evSem);
                        }];
                        if (dispatch_semaphore_wait(evSem, dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC)) != 0) {
                            fprintf(stderr, "3c split-queue frame %d timed out\n", f);
                            return 45;
                        }
                    }
                }

                /* 3d. M5 live Metal 4 cross-thread wait/commit + interleaved two-queue test */
                @autoreleasepool {
                    fn_slp(NULL);
                    fn_p1(NULL, 0, 0, NULL);
                    [alloc reset];
                    [cb4 beginCommandBufferWithAllocator:alloc];
                    [cb4 endCommandBuffer];
                    id<CAMetalDrawable> ctDrw = [layer nextDrawable];
                    if (!ctDrw) return 46;
                    dispatch_semaphore_t ctWaitDone = dispatch_semaphore_create(0);
                    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                        [q4_pres waitForDrawable:ctDrw];
                        dispatch_semaphore_signal(ctWaitDone);
                    });
                    dispatch_semaphore_wait(ctWaitDone, DISPATCH_TIME_FOREVER);
                    MTL4CommitOptions *ctOpts = [MTL4CommitOptions new];
                    dispatch_semaphore_t ctDone = dispatch_semaphore_create(0);
                    [ctOpts addFeedbackHandler:^(__unused id<MTL4CommitFeedback> fb) {
                        dispatch_semaphore_signal(ctDone);
                    }];
                    const id<MTL4CommandBuffer> ctArr[1] = { cb4 };
                    [q4_pres commit:ctArr count:1 options:ctOpts];
                    [q4_pres signalDrawable:ctDrw];
                    [ctDrw present];
                    if (dispatch_semaphore_wait(ctDone, dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC)) != 0) {
                        fprintf(stderr, "3d cross-thread Metal 4 commit timed out\n");
                        return 47;
                    }
                }
                @autoreleasepool {
                    /* Interleaved wait(q4) -> wait(q4_pres) -> commit(q4) -> commit(q4_pres) on one thread */
                    fn_slp(NULL);
                    fn_p1(NULL, 0, 0, NULL);
                    [renAlloc reset];
                    [renCb beginCommandBufferWithAllocator:renAlloc];
                    [renCb endCommandBuffer];
                    [alloc reset];
                    [cb4 beginCommandBufferWithAllocator:alloc];
                    [cb4 endCommandBuffer];
                    id<CAMetalDrawable> drwA = [layer nextDrawable];
                    id<CAMetalDrawable> drwB = [layer nextDrawable];
                    if (!drwA || !drwB) return 48;
                    [q4 waitForDrawable:drwA];
                    [q4_pres waitForDrawable:drwB];
                    MTL4CommitOptions *optsA = [MTL4CommitOptions new];
                    MTL4CommitOptions *optsB = [MTL4CommitOptions new];
                    dispatch_semaphore_t semA = dispatch_semaphore_create(0);
                    dispatch_semaphore_t semB = dispatch_semaphore_create(0);
                    [optsA addFeedbackHandler:^(__unused id<MTL4CommitFeedback> fb) { dispatch_semaphore_signal(semA); }];
                    [optsB addFeedbackHandler:^(__unused id<MTL4CommitFeedback> fb) { dispatch_semaphore_signal(semB); }];
                    const id<MTL4CommandBuffer> arrA[1] = { renCb };
                    const id<MTL4CommandBuffer> arrB[1] = { cb4 };
                    [q4 commit:arrA count:1 options:optsA];
                    [q4 signalDrawable:drwA];
                    [drwA present];
                    if (dispatch_semaphore_wait(semA, dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC)) != 0) {
                        fprintf(stderr, "3d interleaved two-queue Metal 4 commit A timed out\n");
                        return 49;
                    }
                    fn_slp(NULL);
                    fn_p1(NULL, 0, 0, NULL);
                    [q4_pres commit:arrB count:1 options:optsB];
                    [q4_pres signalDrawable:drwB];
                    [drwB present];
                    if (dispatch_semaphore_wait(semB, dispatch_time(DISPATCH_TIME_NOW, 3LL * NSEC_PER_SEC)) != 0) {
                        fprintf(stderr, "3d interleaved two-queue Metal 4 commit B timed out\n");
                        return 49;
                    }
                }
            }
        }

        /* 4. Live Metal 3 fallback test */
        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        __block atomic_int m3_caller_done = 0;
        for (int f = 0; f < 4; f++) {
            @autoreleasepool {
                fn_slp(NULL);
                struct timespec work = { 0, 1000000L };
                nanosleep(&work, NULL);
                fn_p1(NULL, 0, 0, NULL);

                id<CAMetalDrawable> drw = [layer nextDrawable];
                if (!drw) return 32;
                id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                [cb3 addCompletedHandler:^(__unused id<MTLCommandBuffer> b) {
                    atomic_fetch_add(&m3_caller_done, 1);
                    dispatch_semaphore_signal(sem);
                }];
                [cb3 presentDrawable:drw];
                [cb3 commit];
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
            }
        }
        if (atomic_load(&m3_caller_done) != 4) return 33;

        /* Wait just past 1.0 s window and commit 1 more frame so stats 1s flushes */
        struct timespec w1s = { 1, 50000000L };
        nanosleep(&w1s, NULL);
        fn_slp(NULL);
        fn_p1(NULL, 0, 0, NULL);
        @autoreleasepool {
            id<CAMetalDrawable> drw = [layer nextDrawable];
            if (!drw) return 37;
            id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
            dispatch_semaphore_t sem = dispatch_semaphore_create(0);
            [cb3 addCompletedHandler:^(__unused id<MTLCommandBuffer> b) { dispatch_semaphore_signal(sem); }];
            [cb3 presentDrawable:drw];
            [cb3 commit];
            dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        }

        struct timespec settle = { 0, 20000000L };
        nanosleep(&settle, NULL);

        /* Verify NvAPI_D3D_GetLatency populated real monotonic timestamps + x18 intact */
        memset(&lat, 0, sizeof(lat));
        lat.version = 0x13c28U;
        if (call2_x18_checked((void *)fn_lat, 0, (uint64_t)(uintptr_t)&lat, sent, &gx) != 0 || gx != sent) return 34;

        int populated = 0;
        uint64_t prev_fid = 0ULL;
        for (int i = 0; i < 64; i++) {
            const NvLatencyFrameReport *r = &lat.frameReport[i];
            if (r->gpuRenderEndTime > 0ULL) {
                populated++;
                if (r->frameID <= prev_fid) {
                    fprintf(stderr, "non-increasing frameID at %d: %llu <= %llu\n",
                            i, (unsigned long long)r->frameID, (unsigned long long)prev_fid);
                    return 40;
                }
                prev_fid = r->frameID;
                if (r->simStartTime == 0ULL ||
                    r->simStartTime > r->simEndTime ||
                    r->presentStartTime > r->presentEndTime ||
                    r->driverStartTime > r->driverEndTime ||
                    r->driverEndTime > r->osRenderQueueStartTime ||
                    r->osRenderQueueStartTime > r->osRenderQueueEndTime ||
                    r->osRenderQueueEndTime > r->gpuRenderStartTime ||
                    r->gpuRenderStartTime > r->gpuRenderEndTime) {
                    fprintf(stderr, "monotonicity violation at %d: sim=%llu pres=%llu drv=%llu..%llu osq=%llu..%llu gpu=%llu..%llu\n",
                            i, (unsigned long long)r->simStartTime, (unsigned long long)r->presentStartTime,
                            (unsigned long long)r->driverStartTime, (unsigned long long)r->driverEndTime,
                            (unsigned long long)r->osRenderQueueStartTime, (unsigned long long)r->osRenderQueueEndTime,
                            (unsigned long long)r->gpuRenderStartTime, (unsigned long long)r->gpuRenderEndTime);
                    return 36;
                }
            }
        }
        const NvLatencyFrameReport *newest = &lat.frameReport[63];
        /* 6 single-use M4 + 5 reused-options M4 + 4 split-queue M4 + 3 M5 cross-thread/interleaved M4 + 4 M3 + 1 flush M3 = 23 frames on macOS 26+ */
        if (populated < (m4_tested ? 22 : 4)) {
            fprintf(stderr, "populated=%d too low (m4_tested=%d)\n", populated, m4_tested);
            return 35;
        }

        /* Verify resign-active notification drops boost cleanly and refocus restores it */
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationWillResignActiveNotification" object:nil];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationDidBecomeActiveNotification" object:nil];

        printf("LIVE_METAL_OK splash_ms=%.2f m4_tested=%d m4_cbs=%d m4_reused=%d m3_cbs=%d populated=%d sim_to_gpu_us=%llu fbOnly=%d x18=ok\n",
               splash_ms, m4_tested, m4_caller_cbs, m4_reused_cbs, atomic_load(&m3_caller_done),
               populated, (unsigned long long)(newest->gpuRenderEndTime - newest->simStartTime),
               (int)layer.framebufferOnly);
    }
    return 0;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=15.0 \
  -framework Foundation -framework Metal -framework QuartzCore \
  -o "$tmp/live_metal_probe" "$tmp/live_metal_probe.m"
codesign -fs - "$tmp/live_metal_probe" >/dev/null 2>&1

mout=$(FAKE_FW="$tmp/arm_fw/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib_arm" \
  SIL_DISPLAY_HZ=160 SIL_DX12_REFLEX_DEBUG=1 \
  "$tmp/live_metal_probe" 'C:\bo7\cod25-cod.exe' 2>&1) || fail "live Metal 4/3 arm64 probe failed: $mout"
echo "$mout" | grep -q 'getLatency=1 jit=1 boost=1 splashClamp=1 thermalCap=0 depth=0' || fail "missing hook flags: $mout"
echo "$mout" | grep -q 'LIVE_METAL_OK .* fbOnly=1 x18=ok' || fail "live Metal probe missing OK: $mout"
echo "$mout" | grep -q 'stats 1s: sim_to_gpu_p50_ms=.*sim_to_gpu_p95_ms=.*gpu_cad_ms=.*gpu_ms=.*cpu_prep_ms=.*jit_sleep_ms=.*in_flight=.*bubbles=.*boost=' \
  || fail "missing 1s debug telemetry line: $mout"
echo "$mout" | grep -q 'Mach Tier-0 QoS boost ENABLED' || fail "missing QoS boost ENABLED log: $mout"
echo "$mout" | grep -q 'Mach Tier-0 QoS boost RESTORED' || fail "missing resign-active QoS boost RESTORED log: $mout"
echo "  $(echo "$mout" | grep LIVE_METAL_OK)"
echo "  $(echo "$mout" | grep 'stats 1s:' | tail -n 1)"
pass "live ARM64 Metal 4 + Metal 3 end-to-end integration (caller feedback preserved, framebufferOnly untouched, NvAPI_D3D_GetLatency live timestamps, 500 FPS splash clamp, Mach Tier-0 boost/resign-active, 1s telemetry log)"

# 4. Verify splash clamp kill-switch (SIL_REFLEX_SPLASH_CLAMP=0 allows 2000 us unclamped)
cat > "$tmp/splash_off_probe.c" <<'EOF'
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
typedef struct { uint32_t version; uint8_t ll, boost, pad[2]; uint32_t minUs; uint8_t mark, rsvd[31]; } P;
typedef int32_t (*set_fn)(void *, const void *);
typedef int32_t (*slp_fn)(void *);
int main(void) {
    void *h = dlopen(getenv("FAKE_FW"), RTLD_NOW);
    set_fn fn_set = (set_fn)dlsym(h, "_ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS");
    slp_fn fn_slp = (slp_fn)dlsym(h, "_ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown");
    P p; memset(&p, 0, sizeof(p)); p.version = 0x1002cU; p.ll = 1; p.minUs = 2000U;
    fn_set(NULL, &p); fn_slp(NULL);
    uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    for (int i = 0; i < 4; i++) fn_slp(NULL);
    double ms = (double)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e6;
    printf("SPLASH_OFF_MS=%.2f\n", ms);
    return (ms >= 6.5 && ms <= 14.0) ? 0 : 1;
}
EOF
clang -arch arm64 -O2 -Wall -Wextra -Werror -mmacosx-version-min=15.0 -o "$tmp/splash_off_probe" "$tmp/splash_off_probe.c"
codesign -fs - "$tmp/splash_off_probe" >/dev/null 2>&1
sout=$(FAKE_FW="$tmp/arm_fw/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib_arm" \
  SIL_DISPLAY_HZ=160 SIL_REFLEX_SPLASH_CLAMP=0 \
  "$tmp/splash_off_probe" 'C:\bo7\cod25-cod.exe' 2>&1) || fail "splash clamp off check failed: $sout"
echo "$sout" | grep -q 'SPLASH_OFF_MS=' || fail "missing splash off output: $sout"
pass "SIL_REFLEX_SPLASH_CLAMP=0 kill-switch verified ($(echo "$sout" | grep SPLASH_OFF_MS))"

# 5. Live x86_64 Rosetta Metal 3 Telemetry + NvAPI_D3D_GetLatency (0x1a587f9c) + Focus-Loss Boost Restore (M3)
mkdir -p "$tmp/x64_fw"
cat > "$tmp/fake_d3dm_x64_gl.S" <<'EOF'
.text
.p2align 4
.globl _nvapi_QueryInterface
_nvapi_QueryInterface:
    .byte 0x41,0x57,0x41,0x56,0x41,0x55,0x41,0x54,0x56,0x57,0x55,0x53,0x48,0x81,0xec,0xd8,0x00,0x00,0x00
    xorl %eax, %eax
    addq $0xd8, %rsp
    popq %rbx; popq %rbp; popq %rdi; popq %rsi; popq %r12; popq %r13; popq %r14; popq %r15
    retq
.p2align 4
.globl __ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS
__ZN5nvapi24NvAPI_D3D_GetSleepStatusEP8IUnknownP27_NV_GET_SLEEP_STATUS_PARAMS:
    .byte 0xb8,0xff,0xff,0xff,0xff,0x81,0x3a,0x88,0x00,0x01,0x00,0x75,0x15,0x66,0xc7,0x42,0x04,0x00,0x00
    .byte 0x31,0xc0,0x88,0x42,0x06,0xc7,0x42,0x08,0x00,0x00,0x00,0x00,0x88,0x42,0x0c,0xc3
.globl __ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS
__ZN5nvapi22NvAPI_D3D_SetSleepModeEP8IUnknownP25_NV_SET_SLEEP_MODE_PARAMS:
    .byte 0x31,0xc0,0x81,0x3a,0x2c,0x00,0x01,0x00,0x0f,0x95,0xc0,0xf7,0xd8,0xc3
.p2align 4
.globl __ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown
__ZN5nvapi15NvAPI_D3D_SleepEP8IUnknown:
    .byte 0x31,0xc0,0xc3
.p2align 4
.globl __ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS
__ZN5nvapi20NvAPI_D3D_GetLatencyEP8IUnknownP25_NV_LATENCY_RESULT_PARAMS:
    .byte 0xb8,0xff,0xff,0xff,0xff,0x81,0x3a,0x28,0x3c,0x01,0x00,0x0f,0x85,0xa3,0x00,0x00
    .byte 0x00,0x56,0x57,0x48,0x81,0xec,0xa8,0x00,0x00,0x00,0x44,0x0f,0x29,0xbc,0x24,0x90
    .byte 0x00,0x00,0x00,0x44,0x0f,0x29,0xb4,0x24,0x80,0x00,0x00,0x00,0x44,0x0f,0x29,0x6c
    .byte 0x24,0x70,0x44,0x0f,0x29,0x64,0x24,0x60,0x44,0x0f,0x29,0x5c,0x24,0x50,0x44,0x0f
    .byte 0x29,0x54,0x24,0x40,0x44,0x0f,0x29,0x4c,0x24,0x30,0x44,0x0f,0x29,0x44,0x24,0x20
    .byte 0x0f,0x29,0x7c,0x24,0x10,0x0f,0x29,0x34,0x24,0x48,0x83,0xc2,0x08,0xbe,0x00,0x3c
    .byte 0x00,0x00,0x48,0x89,0xd7
    callq ___bzero
    .byte 0x31,0xc0,0x0f,0x28,0x34,0x24
    .byte 0x0f,0x28,0x7c,0x24,0x10,0x44,0x0f,0x28,0x44,0x24,0x20,0x44,0x0f,0x28,0x4c,0x24
    .byte 0x30,0x44,0x0f,0x28,0x54,0x24,0x40,0x44,0x0f,0x28,0x5c,0x24,0x50,0x44,0x0f,0x28
    .byte 0x64,0x24,0x60,0x44,0x0f,0x28,0x6c,0x24,0x70,0x44,0x0f,0x28,0xb4,0x24,0x80,0x00
    .byte 0x00,0x00,0x44,0x0f,0x28,0xbc,0x24,0x90,0x00,0x00,0x00,0x48,0x81,0xc4,0xa8,0x00
    .byte 0x00,0x00,0x5f,0x5e,0xc3
.p2align 4
.globl __ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS
__ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS:
    .byte 0x41,0x57,0x41,0x56,0x41,0x55,0x41,0x54,0x56,0x57,0x55,0x53,0x48,0x81,0xec,0x88,0x01,0x00,0x00
    xorl %eax, %eax
    addq $0x188, %rsp
    popq %rbx; popq %rbp; popq %rdi; popq %rsi; popq %r12; popq %r13; popq %r14; popq %r15
    retq
EOF
clang -arch x86_64 -dynamiclib -mmacosx-version-min=15.0 -install_name "@rpath/D3DMetal.framework" \
  -o "$tmp/x64_fw/D3DMetal.framework" "$tmp/fake_d3dm_x64_gl.S"
codesign -fs - "$tmp/x64_fw/D3DMetal.framework" >/dev/null 2>&1

cat > "$tmp/x64_gl_probe.m" <<'EOF'
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <stdatomic.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

typedef struct {
    uint32_t version;
    uint8_t  bLowLatencyMode;
    uint8_t  bLowLatencyBoost;
    uint8_t  pad0[2];
    uint32_t minimumIntervalUs;
    uint8_t  bUseMarkersToOptimize;
    uint8_t  rsvd[31];
} NvSetSleepModeParamsV1;

typedef struct {
    uint64_t frameID;
    uint64_t inputSampleTime;
    uint64_t simStartTime;
    uint64_t simEndTime;
    uint64_t renderSubmitStartTime;
    uint64_t renderSubmitEndTime;
    uint64_t presentStartTime;
    uint64_t presentEndTime;
    uint64_t driverStartTime;
    uint64_t driverEndTime;
    uint64_t osRenderQueueStartTime;
    uint64_t osRenderQueueEndTime;
    uint64_t gpuRenderStartTime;
    uint64_t gpuRenderEndTime;
    uint32_t gpuActiveRenderTimeUs;
    uint32_t gpuFrameTimeUs;
    uint8_t  rsvd[120];
} NvLatencyFrameReport;

typedef struct {
    uint32_t             version;
    uint32_t             pad0;
    NvLatencyFrameReport frameReport[64];
    uint8_t              rsvd[32];
} NvLatencyResultParamsV1;

typedef void   *(__attribute__((ms_abi)) *qi_fn)(uint32_t);
typedef int32_t (__attribute__((ms_abi)) *set_fn)(void *, const void *);
typedef int32_t (__attribute__((ms_abi)) *slp_fn)(void *);
typedef int32_t (__attribute__((ms_abi)) *gl_fn)(void *, void *);
typedef int32_t (__attribute__((ms_abi)) *p1_fn)(void *, uint32_t, uint32_t, const void *);

int main(void) {
    @autoreleasepool {
        void *h = dlopen(getenv("FAKE_FW"), RTLD_NOW);
        if (!h) return 9;
        qi_fn fn_qi = (qi_fn)dlsym(h, "nvapi_QueryInterface");
        p1_fn fn_p1 = (p1_fn)dlsym(h, "_ZN13DXGISwapChain8Present1EjjPK23DXGI_PRESENT_PARAMETERS");
        if (!fn_qi || !fn_p1) return 10;
        set_fn fn_set = (set_fn)fn_qi(0xac1ca9e0U);
        slp_fn fn_slp = (slp_fn)fn_qi(0x852cd1d2U);
        gl_fn  fn_gl  = (gl_fn)fn_qi(0x1a587f9cU);
        if (!fn_set || !fn_slp || !fn_gl) return 11;

        /* 1. Fail-closed version check */
        NvLatencyResultParamsV1 lat;
        memset(&lat, 0xaa, sizeof(lat));
        lat.version = 0x13c27U;
        if (fn_gl(NULL, &lat) != -1 || lat.frameReport[0].frameID != 0xaaaaaaaaaaaaaaaaULL) return 12;

        /* 2. Enable LowLatency + Boost to trigger live Metal 3 bridge + Mach Tier-0 boost */
        NvSetSleepModeParamsV1 sp;
        memset(&sp, 0, sizeof(sp));
        sp.version = 0x1002cU;
        sp.bLowLatencyMode = 1;
        sp.bLowLatencyBoost = 1;
        sp.minimumIntervalUs = 0;
        if (fn_set(NULL, &sp) != 0) return 13;

        /* 3. Submit live Metal 3 frames under Rosetta x86_64 */
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return 14;
        CAMetalLayer *layer = [CAMetalLayer layer];
        layer.device = dev;
        layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        layer.framebufferOnly = YES;
        layer.drawableSize = CGSizeMake(64, 64);

        id<MTLCommandQueue> q3 = [dev newCommandQueue];
        if (!q3) return 15;
        __block atomic_int caller_done = 0;
        for (int f = 0; f < 5; f++) {
            @autoreleasepool {
                fn_slp(NULL);
                struct timespec work = { 0, 1000000L };
                nanosleep(&work, NULL);
                fn_p1(NULL, 0, 0, NULL);

                id<CAMetalDrawable> drw = [layer nextDrawable];
                if (!drw || !layer.framebufferOnly) return 16;
                id<MTLCommandBuffer> cb3 = [q3 commandBuffer];
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                [cb3 addCompletedHandler:^(__unused id<MTLCommandBuffer> b) {
                    atomic_fetch_add(&caller_done, 1);
                    dispatch_semaphore_signal(sem);
                }];
                [cb3 presentDrawable:drw];
                [cb3 commit];
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
            }
        }
        if (atomic_load(&caller_done) != 5) return 17;

        struct timespec settle = { 0, 20000000L };
        nanosleep(&settle, NULL);

        /* 4. Verify LIVE populated monotonic GetLatency reports under Rosetta x86_64 */
        memset(&lat, 0xaa, sizeof(lat));
        lat.version = 0x13c28U;
        if (fn_gl(NULL, &lat) != 0) return 18;
        if (lat.rsvd[0] != 0xaa) return 19;

        int populated = 0;
        uint64_t prev_fid = 0ULL;
        for (int i = 0; i < 64; i++) {
            const NvLatencyFrameReport *r = &lat.frameReport[i];
            if (r->gpuRenderEndTime > 0ULL) {
                populated++;
                if (r->frameID <= prev_fid) return 20;
                prev_fid = r->frameID;
                if (r->simStartTime == 0ULL ||
                    r->simStartTime > r->simEndTime ||
                    r->presentStartTime > r->presentEndTime ||
                    r->driverStartTime > r->driverEndTime ||
                    r->driverEndTime > r->osRenderQueueStartTime ||
                    r->osRenderQueueStartTime > r->osRenderQueueEndTime ||
                    r->osRenderQueueEndTime > r->gpuRenderStartTime ||
                    r->gpuRenderStartTime > r->gpuRenderEndTime) {
                    return 21;
                }
            }
        }
        if (populated < 5) {
            fprintf(stderr, "x64 populated=%d (expected >= 5)\n", populated);
            return 22;
        }

        /* 5. Verify live focus-loss boost restoration and refocus re-enable under Rosetta x86_64 */
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationWillResignActiveNotification" object:nil];
        [[NSNotificationCenter defaultCenter] postNotificationName:@"NSApplicationDidBecomeActiveNotification" object:nil];

        const NvLatencyFrameReport *newest = &lat.frameReport[63];
        printf("X64_LIVE_METAL_OK populated=%d m3_cbs=%d sim_to_gpu_us=%llu fbOnly=%d\n",
               populated, atomic_load(&caller_done),
               (unsigned long long)(newest->gpuRenderEndTime - newest->simStartTime),
               (int)layer.framebufferOnly);
    }
    return 0;
}
EOF
clang -arch x86_64 -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=15.0 \
  -framework Foundation -framework Metal -framework QuartzCore \
  -o "$tmp/x64_gl_probe" "$tmp/x64_gl_probe.m"
codesign -fs - "$tmp/x64_gl_probe" >/dev/null 2>&1
xout=$(FAKE_FW="$tmp/x64_fw/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$dylib_x64" \
  SIL_DISPLAY_HZ=160 SIL_DX12_REFLEX_DEBUG=1 \
  "$tmp/x64_gl_probe" 'C:\mw19\ModernWarfare.exe' 2>&1) || fail "x64 live Metal 3 / GetLatency probe failed: $xout"
echo "$xout" | grep -q 'getLatency=1 jit=1 boost=1 splashClamp=1 thermalCap=0 depth=0' || fail "x64 did not log full Reflex flags: $xout"
echo "$xout" | grep -q 'X64_LIVE_METAL_OK .* fbOnly=1' || fail "x64 live Metal output invalid: $xout"
echo "$xout" | grep -q 'Mach Tier-0 QoS boost ENABLED' || fail "x64 missing QoS boost ENABLED log: $xout"
echo "$xout" | grep -q 'Mach Tier-0 QoS boost RESTORED' || fail "x64 missing resign-active QoS boost RESTORED log: $xout"
echo "  $(echo "$xout" | grep X64_LIVE_METAL_OK)"
pass "x86_64 Rosetta live Metal 3 telemetry + populated NvAPI_D3D_GetLatency (0x1a587f9c) + focus-loss Mach QoS boost restore verified"

# 6. Coexistence test with libdx12-direct-scanout-arm64.dylib in BOTH load orders
ds_src="$root/kit/tools/dx12-direct-scanout-arm64.m"
if [ -f "$ds_src" ]; then
  clang -O2 -Wall -Wextra -Werror -dynamiclib -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 \
    -framework AppKit -framework QuartzCore -framework Metal \
    -o "$tmp/libdx12-direct-scanout-arm64.dylib" "$ds_src"
  codesign -fs - "$tmp/libdx12-direct-scanout-arm64.dylib" >/dev/null 2>&1
  for pair in \
    "$dylib_arm:$tmp/libdx12-direct-scanout-arm64.dylib" \
    "$tmp/libdx12-direct-scanout-arm64.dylib:$dylib_arm"; do
    cout=$(FAKE_FW="$tmp/arm_fw/D3DMetal.framework" DYLD_INSERT_LIBRARIES="$pair" \
      SIL_DISPLAY_HZ=160 SIL_DX12_REFLEX_DEBUG=1 \
      "$tmp/live_metal_probe" 'C:\bo7\cod25-cod.exe' 2>&1) || fail "coexistence failed ($pair): $cout"
    echo "$cout" | grep -q 'LIVE_METAL_OK .* fbOnly=1 x18=ok' || fail "coexistence missing OK ($pair): $cout"
    echo "$cout" | grep -q '\[dx12-ds\] armed Direct Scanout guard' || fail "ds not armed ($pair): $cout"
  done
  pass "CAMetalLayer swizzle coexistence with libdx12-direct-scanout-arm64.dylib verified in both load orders"
fi

echo "ALL DX12 REFLEX JIT UNIT & LIVE METAL 4/3 TESTS PASSED"
