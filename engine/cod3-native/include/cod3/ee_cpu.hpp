#pragma once

#include "cod3/types.hpp"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <type_traits>

namespace cod3 {

// ============================================================================
// PS2 Emotion Engine (MIPS R5900) CPU State, Interpreter & Direct ARM64 JIT
//   - Standard-layout alignas(16) EeState with fixed offsetof layout so
//     EeJit accesses all GPR/FPR/HI/LO/COP0/RAM/SPR/VU0 fields in 1 ARM64 insn
//     off X19 = &EeState.
// ============================================================================

struct EeStats {
    uint64_t jit_blocks_compiled = 0;
    uint64_t jit_cache_flushes   = 0;
    uint64_t jit_entries         = 0;
    uint64_t interp_fallbacks    = 0;
    uint64_t syscalls            = 0;
    uint64_t cop2_ops            = 0;
    uint64_t compile_us          = 0;
    size_t   jit_code_bytes      = 0;
};

// Optional PC hook (used by cod3_patches.cpp for 160 Hz unlock, mouse aim, ultrawide, probes).
// Return true if the hook handled/redirected control flow (changed s.pc) and the original
// instruction at pc should be skipped; return false to continue executing normally at pc.
using EePcHookFn = bool (*)(Machine& m, EeState& s, uint32_t pc, void* user);

struct alignas(16) EeState {
    // 32 x 128-bit GPRs at offset 0 (gpr[0] is ALWAYS 0)
    QWord    gpr[32];              // offset 0 .. 511

    // Contiguous 128-bit LO (lo, lo1) and HI (hi, hi1) registers
    uint64_t lo;                   // offset 512
    uint64_t lo1;                  // offset 520
    uint64_t hi;                   // offset 528
    uint64_t hi1;                  // offset 536

    // Shift Amount register (MFSA / MTSA / MTSAB / MTSAH / QFSRV)
    uint32_t sa;                   // offset 544
    uint32_t fcr0;                 // offset 548 (COP1 FPU implementation = 0x00002E00)
    uint32_t fcr31;                // offset 552 (COP1 FCSR; bit 23 = C flag)
    FprReg   fpu_acc;              // offset 556 (COP1 ACC register)

    // 32 x 32-bit COP1 single-precision FPU registers
    FprReg   fpr[32];              // offset 560 .. 687

    // COP0 registers (Count=9, Compare=11, Status=12, Cause=13, EPC=14, PRId=15, PCCR=25, ErrorEPC=30)
    uint32_t cop0[32];             // offset 688 .. 815
    uint32_t pcr[2];               // offset 816 .. 823 (COP0 r25 sel=1 PCR0, sel=3 PCR1)

    // Execution control
    uint32_t pc;                   // offset 824
    uint32_t next_pc;              // offset 828 (for interpreter delay slots)
    uint8_t  in_delay_slot;        // offset 832
    uint8_t  irq_pending;          // offset 833 (set when INTC/DMAC/Timer IRQ ready)
    uint8_t  halted;               // offset 834
    uint8_t  exit_requested;       // offset 835 (set on thread switch / ExitThread / pause)
    uint32_t last_exception;       // offset 836

    // Cycle & instruction counters
    uint64_t cycle;                // offset 840 (total EE cycles elapsed)
    int64_t  cycles_remaining;     // offset 848 (downcounted by JIT/interp; <= 0 exits run)
    uint64_t insn_count;           // offset 856

    // Cached raw pointers for 1-instruction ARM64 JIT fastpath
    uint8_t*  ram_ptr;             // offset 864 (32 MiB EE RAM)
    uint8_t*  spr_ptr;             // offset 872 (16 KiB Scratchpad)
    uint32_t* code_page_gen_ptr;   // offset 880 (8192 x uint32_t 4 KiB page generations)
    uint64_t* global_code_gen_ptr; // offset 888
    VuState*  vu0_ptr;             // offset 896 (for inline COP2 NEON math in JIT!)
    Memory*   mem_ptr;             // offset 904
    Machine*  machine_ptr;         // offset 912

    // Runtime-only high-Hz virtual EE clock scaling (not serialized in save states):
    // When count_scale_shift > 0, COP0 Count ($9) reads:
    //   count_scale_base + ((live_cycle - count_scale_base) >> count_scale_shift)
    // so COP0 Count stays strictly monotonic across K=4 high-Hz execution slices.
    uint64_t  count_scale_base;    // offset 920
    uint32_t  count_scale_shift;   // offset 928 (0 = 1:1 normal, 2 = K=4 high-Hz)
    // Host-side atomic async exit flag written by MTVU/GS/VIF1 worker threads and
    // consumed atomically at EE dispatch boundaries so packed guest flags stay EE-owned.
    uint32_t  async_exit_requested; // offset 932
};
static_assert(std::is_standard_layout_v<EeState>, "EeState must be standard-layout");
static_assert(offsetof(EeState, gpr) == 0, "EeState::gpr must be at offset 0");
static_assert(offsetof(EeState, async_exit_requested) < 1024, "EeState must fit within fast immediate offsets");

// ============================================================================
// EeInterp: Complete Bit-Accurate MIPS R5900 Reference Interpreter
// ============================================================================

class EeInterp {
public:
    explicit EeInterp(Machine& m);
    virtual ~EeInterp() = default;

    // Resets CPU state to entry_pc, stack pointer sp, global pointer gp, and wires cached pointers
    virtual void reset(EeState& s, uint32_t entry_pc, uint32_t sp, uint32_t gp);

    // Executes one instruction (or branch + delay slot). Returns EE cycles consumed.
    virtual uint32_t step(EeState& s);

    // Executes until cycles_remaining <= 0, halted, exit_requested, or irq_pending.
    // Returns total EE cycles executed during this call.
    virtual uint64_t run_cycles(EeState& s, int64_t max_cycles);

    // PC hook management (checked before fetching/executing instruction at pc)
    void register_pc_hook(uint32_t pc, EePcHookFn fn, void* user = nullptr);
    void clear_pc_hooks();
    bool check_pc_hook(EeState& s, uint32_t pc);

    // Static trampolines callable directly from EeJit generated ARM64 code
    static uint32_t jit_fallback_insn(EeState* s, uint32_t insn, uint32_t pc);
    static void     jit_syscall(EeState* s, uint32_t code);
    static void     jit_cache_op(EeState* s, uint32_t op, uint32_t addr);
    static void     jit_break(EeState* s, uint32_t code);
    static void     jit_cop2_macro(EeState* s, uint32_t insn);
    static uint32_t jit_cop2_cfc2(EeState* s, uint32_t reg);
    static void     jit_cop2_ctc2(EeState* s, uint32_t reg, uint32_t val);
    static bool     jit_pc_hook(EeState* s, uint32_t pc);

    const EeStats& stats() const noexcept { return stats_; }

private:
    Machine& machine_;
    EeStats  stats_{};

    struct HookEntry {
        uint32_t   pc;
        EePcHookFn fn;
        void*      user;
    };
    static constexpr size_t MAX_PC_HOOKS = 64;
    HookEntry hooks_[MAX_PC_HOOKS] = {};
    size_t    hook_count_ = 0;
};

// ============================================================================
// EeJit: Direct In-Memory Apple Silicon ARM64 MAP_JIT Recompiler
// ============================================================================

class EeJit {
public:
    explicit EeJit(Machine& m, size_t code_buffer_bytes = 64u * 1024u * 1024u);
    virtual ~EeJit();

    EeJit(const EeJit&) = delete;
    EeJit& operator=(const EeJit&) = delete;

    bool init();
    void shutdown();
    void reset();

    virtual void invalidate_page(uint32_t paddr);
    virtual void invalidate_range(uint32_t paddr, uint32_t byte_len);
    virtual void invalidate_all();

    // Runs compiled ARM64 basic blocks/superblocks until cycles_remaining <= 0,
    // exit_requested, halted, or irq_pending. Falls back cleanly to EeInterp if disabled.
    virtual uint64_t run(EeState& s, int64_t max_cycles);

    // PC hook notification so JIT emits a hook check / breaks block at hooked PCs
    void notify_pc_hooks_changed();

    // Optional idle-spin exit PC (e.g. verified SLUS_214.26 VBlank spin-wait 0x0035CBD0):
    // static exits targeting this PC terminate EeJit::run() after 1 iteration with
    // s.exit_requested = 1 so run_ee_span can fast-forward deterministically.
    void set_idle_spin_pc(uint32_t pc);
    uint32_t idle_spin_pc() const noexcept { return idle_spin_pc_; }

    bool is_enabled() const noexcept { return enabled_; }
    void set_enabled(bool en) noexcept { enabled_ = en; }

    const EeStats& stats() const noexcept { return stats_; }

private:
    struct Impl;
    Machine&              machine_;
    size_t                code_buffer_bytes_;
    std::unique_ptr<Impl> impl_;
    bool                  enabled_ = true;
    uint32_t              idle_spin_pc_ = 0u;
    EeStats               stats_{};
};

} // namespace cod3
