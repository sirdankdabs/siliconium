#include "cod3/kernel_iop.hpp"
#include "cod3/dmac_vif_gif.hpp"
#include "cod3/gs.hpp"
#include "cod3/memory.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <cstring>
#include <deque>
#include <vector>

namespace cod3 {

namespace {

// Thread status bitmask (exact PS2 EE Kernel THS_* constants)
constexpr uint32_t THS_RUN         = 0x01;
constexpr uint32_t THS_READY       = 0x02;
constexpr uint32_t THS_WAIT        = 0x04;
constexpr uint32_t THS_SUSPEND     = 0x08;
constexpr uint32_t THS_WAITSUSPEND = 0x0C;
constexpr uint32_t THS_DORMANT     = 0x10;

// Wait types
constexpr uint32_t TSW_NONE  = 0;
constexpr uint32_t TSW_SLEEP = 1;
constexpr uint32_t TSW_SEMA  = 2;

// Reserved kernel scratch addresses in low EE RAM (0x00000000..0x0000FFFF)
constexpr uint32_t kExitTrampolineVa = 0x00000100u; // addiu $v1, $0, 0x23; syscall
constexpr uint32_t kIrqReturnVa      = 0x00000110u; // Sentinel PC returned to by INTC/DMAC/Alarm ISRs
constexpr uint32_t kSyscallTablePa   = 0x00008000u; // 256 x uint32_t syscall table (KSEG0: 0x80008000)
constexpr uint32_t kIrqStackTopVa    = 0x0000F800u; // Dedicated ISR stack

constexpr size_t kMaxThreads = 256;
constexpr size_t kMaxSemas   = 256;

struct SavedCpuContext {
    QWord    gpr[32]  = {};
    uint64_t lo       = 0;
    uint64_t lo1      = 0;
    uint64_t hi       = 0;
    uint64_t hi1      = 0;
    uint32_t sa       = 0;
    uint32_t fcr31    = 0;
    FprReg   fpu_acc  = {};
    FprReg   fpr[32]  = {};
    uint32_t pc       = 0;
    uint32_t next_pc  = 0;
    uint8_t  in_delay = 0;

    void capture(const EeState& s) noexcept {
        std::memcpy(gpr, s.gpr, sizeof(gpr));
        lo = s.lo; lo1 = s.lo1;
        hi = s.hi; hi1 = s.hi1;
        sa = s.sa;
        fcr31 = s.fcr31;
        fpu_acc = s.fpu_acc;
        std::memcpy(fpr, s.fpr, sizeof(fpr));
        pc = s.pc;
        next_pc = s.next_pc;
        in_delay = s.in_delay_slot;
    }

    void restore(EeState& s) const noexcept {
        std::memcpy(s.gpr, gpr, sizeof(gpr));
        s.gpr[0] = QWord::zero();
        s.lo = lo; s.lo1 = lo1;
        s.hi = hi; s.hi1 = hi1;
        s.sa = sa;
        s.fcr31 = fcr31;
        s.fpu_acc = fpu_acc;
        std::memcpy(s.fpr, fpr, sizeof(fpr));
        s.pc = pc;
        s.next_pc = next_pc;
        s.in_delay_slot = in_delay;
    }
};

struct EeThread {
    bool            used         = false;
    int32_t         id           = 0;
    uint32_t        status       = THS_DORMANT;
    uint32_t        entry_pc     = 0;
    uint32_t        stack_base   = 0;
    uint32_t        stack_size   = 0;
    uint32_t        gp           = 0;
    int32_t         init_prio    = 64;
    int32_t         cur_prio     = 64;
    uint32_t        attr         = 0;
    uint32_t        option       = 0;
    uint32_t        wait_type    = TSW_NONE;
    int32_t         wait_id      = 0;
    int32_t         wakeup_count = 0;
    int32_t         suspend_count = 0;
    SavedCpuContext ctx{};
};

struct EeSema {
    bool                used       = false;
    int32_t             id         = 0;
    int32_t             count      = 0;
    int32_t             init_count = 0;
    int32_t             max_count  = 1;
    uint32_t            attr       = 0;
    uint32_t            option     = 0;
    std::deque<int32_t> wait_queue;
};

struct IrqHandler {
    int32_t  id      = 0;
    uint32_t func_va = 0;
    uint32_t arg     = 0;
    uint32_t gp      = 0;
};

struct EeAlarm {
    int32_t  id           = 0;
    uint64_t target_cycle = 0;
    uint16_t schedule_hb  = 0;
    uint32_t callback_va  = 0;
    uint32_t common_arg   = 0;
    uint32_t gp           = 0;
    bool     active       = false;
};

struct HwTimer {
    uint32_t count    = 0; // 16-bit counter
    uint32_t mode     = 0; // Tn_MODE
    uint32_t comp     = 0; // 16-bit compare
    uint32_t hold     = 0; // T0/T1 hold
    uint64_t frac_cyc = 0; // Remainder EE cycles for divider
};

inline int32_t arg_i32(const EeState& s, int reg) noexcept {
    return static_cast<int32_t>(s.gpr[reg].u32[0]);
}

inline uint32_t arg_u32(const EeState& s, int reg) noexcept {
    return s.gpr[reg].u32[0];
}

inline void set_ret_i32(EeState& s, int32_t v) noexcept {
    s.gpr[2].i64[0] = static_cast<int64_t>(v);
    s.gpr[2].u64[1] = 0;
}

inline void set_ret_u32(EeState& s, uint32_t v) noexcept {
    s.gpr[2].u64[0] = static_cast<uint64_t>(v);
    s.gpr[2].u64[1] = 0;
}

} // namespace

struct Kernel::Impl {
    std::array<EeThread, kMaxThreads> threads{};
    std::array<EeSema, kMaxSemas>     semas{};
    std::array<std::deque<int32_t>, 128> ready_queues{};

    int32_t  cur_tid          = 0;
    int32_t  main_tid         = 1;
    uint32_t main_stack_base  = 0x01F00000u;
    uint32_t heap_end         = 0x01F00000u;
    bool     dispatch_enabled = true;
    bool     in_irq_context   = false;
    bool     need_reschedule  = false;

    // INTC & DMAC state
    uint32_t intc_stat = 0;
    uint32_t intc_mask = 0;
    uint32_t dmac_pending = 0; // Channels with pending IRQ to dispatch via kernel handlers
    std::array<std::vector<IrqHandler>, 16> intc_handlers{};
    std::array<std::vector<IrqHandler>, 10> dmac_handlers{};
    std::vector<IrqHandler>                 sbus_handlers;
    int32_t next_handler_id = 1;

    // Alarms & Hardware Timers (T0..T3)
    std::vector<EeAlarm> alarms;
    int32_t  next_alarm_id   = 1;
    uint64_t total_ee_cycles = 0;
    uint64_t hblank_accum    = 0;
    uint64_t vblank_cnt      = 0;
    HwTimer  timers[4]{};

    // GS / VSync / OSD state
    uint32_t gs_imr      = 0xFF00u;
    uint32_t vsync_ptr1  = 0;
    uint32_t vsync_ptr2  = 0;
    uint32_t osd_config  = 0x00000100u; // English, NTSC, 16:9-friendly standard OSD

    // Custom syscalls installed via SetSyscall (0x74)
    std::array<uint32_t, 256> custom_syscalls{};

    void enqueue_ready(int32_t tid) {
        if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads)) return;
        EeThread& th = threads[static_cast<size_t>(tid)];
        const int32_t p = std::clamp<int32_t>(th.cur_prio, 0, 127);
        auto& q = ready_queues[static_cast<size_t>(p)];
        if (std::find(q.begin(), q.end(), tid) == q.end()) {
            q.push_back(tid);
        }
        th.status = THS_READY;
        th.wait_type = TSW_NONE;
        th.wait_id = 0;
    }

    void remove_from_ready(int32_t tid) {
        for (auto& q : ready_queues) {
            auto it = std::find(q.begin(), q.end(), tid);
            if (it != q.end()) q.erase(it);
        }
    }

    void remove_from_sema_wait(int32_t tid, int32_t sid) {
        if (sid <= 0 || sid >= static_cast<int32_t>(kMaxSemas)) return;
        auto& wq = semas[static_cast<size_t>(sid)].wait_queue;
        auto it = std::find(wq.begin(), wq.end(), tid);
        if (it != wq.end()) wq.erase(it);
    }

    int32_t pick_highest_ready() const {
        for (size_t p = 0; p < 128; ++p) {
            if (!ready_queues[p].empty()) {
                return ready_queues[p].front();
            }
        }
        return 0;
    }

    bool do_schedule(EeState& s, bool force_switch = false) {
        if (!dispatch_enabled && !force_switch && cur_tid > 0 &&
            threads[static_cast<size_t>(cur_tid)].status == THS_RUN) {
            return false;
        }

        const int32_t best = pick_highest_ready();

        // If current thread is still runnable, only preempt if a strictly higher-priority thread is ready
        if (cur_tid > 0 && threads[static_cast<size_t>(cur_tid)].status == THS_RUN) {
            if (best == 0) return false;
            const int32_t cur_p = threads[static_cast<size_t>(cur_tid)].cur_prio;
            const int32_t best_p = threads[static_cast<size_t>(best)].cur_prio;
            if (!force_switch && best_p >= cur_p) {
                return false;
            }
            // Preempt current thread back to ready queue
            threads[static_cast<size_t>(cur_tid)].ctx.capture(s);
            enqueue_ready(cur_tid);
        } else if (cur_tid > 0 && threads[static_cast<size_t>(cur_tid)].used) {
            threads[static_cast<size_t>(cur_tid)].ctx.capture(s);
        }

        const int32_t next = pick_highest_ready();
        if (next == 0) {
            cur_tid = 0;
            s.exit_requested = 1;
            return false;
        }

        auto& nq = ready_queues[static_cast<size_t>(std::clamp(threads[static_cast<size_t>(next)].cur_prio, 0, 127))];
        nq.pop_front();
        cur_tid = next;
        EeThread& nth = threads[static_cast<size_t>(next)];
        nth.status = THS_RUN;
        nth.ctx.restore(s);
        s.exit_requested = 1; // Break current JIT/interp block so execution resumes cleanly at new PC
        return true;
    }

    void write_kernel_trampolines(Memory* mem) {
        if (!mem || !mem->ram()) return;
        // 0x00000100: ExitThread trampoline: addiu $v1, $0, 0x23; syscall; jr $ra; nop
        const uint32_t exit_code[4] = {
            0x24030023u, // addiu v1, zero, 0x23
            0x0000000Cu, // syscall
            0x03E00008u, // jr ra
            0x00000000u  // nop
        };
        mem->write_ram_bulk(kExitTrampolineVa, exit_code, sizeof(exit_code));

        // 0x00000110: IRQ return trampoline (so EeJit exits run_mips_isr cleanly on jr $ra!):
        //   addiu $v1, $zero, 0xFE; syscall; nop; nop
        const uint32_t irq_ret[4] = {
            0x240300FEu, // addiu v1, zero, 0xFE
            0x0000000Cu, // syscall
            0x00000000u, // nop
            0x00000000u  // nop
        };
        mem->write_ram_bulk(kIrqReturnVa, irq_ret, sizeof(irq_ret));
        mem->invalidate_code_range(kIrqReturnVa, sizeof(irq_ret));

        // 0x00008000: 256-entry BIOS syscall table (scanned by COD3 CRT0 _InitSys @ 0x004137C0!)
        uint32_t tbl[256];
        for (uint32_t i = 0; i < 256; ++i) {
            tbl[i] = custom_syscalls[i] ? custom_syscalls[i] : (0x80001000u + i * 16u);
        }
        mem->write_ram_bulk(kSyscallTablePa, tbl, sizeof(tbl));
    }

    void run_mips_isr(Machine& machine, EeState& s, uint32_t handler_va,
                      uint32_t a0, uint32_t a1, uint32_t a2, uint32_t gp) {
        const bool use_jit = (machine.ee_jit && machine.ee_jit->is_enabled());
        if (handler_va == 0 || (!use_jit && !machine.ee_interp)) return;

        SavedCpuContext saved;
        saved.capture(s);
        const int64_t prev_cycles_rem = s.cycles_remaining;
        const uint8_t prev_exit = s.exit_requested;
        const uint8_t prev_halted = s.halted;
        const bool prev_in_irq = in_irq_context;
        in_irq_context = true;

        s.gpr[0] = QWord::zero();
        s.gpr[4].u64[0] = a0; s.gpr[4].u64[1] = 0;
        s.gpr[5].u64[0] = a1; s.gpr[5].u64[1] = 0;
        s.gpr[6].u64[0] = a2; s.gpr[6].u64[1] = 0;
        if (gp != 0) {
            s.gpr[28].u64[0] = gp; s.gpr[28].u64[1] = 0;
        }
        s.gpr[29].u64[0] = kIrqStackTopVa; s.gpr[29].u64[1] = 0;
        s.gpr[31].u64[0] = kIrqReturnVa;   s.gpr[31].u64[1] = 0;
        s.pc = handler_va;
        s.next_pc = handler_va + 4;
        s.in_delay_slot = 0;
        s.irq_pending = 0;
        s.exit_requested = 0;
        s.halted = 0;

        // Run ISR via ARM64 EeJit when enabled (exits via 0xFE trampoline at kIrqReturnVa),
        // or fall back cleanly to EeInterp for --no-ee-jit. Hard safety bound prevents infinite ISR.
        constexpr uint32_t kMaxIsrSteps = 200000u;
        if (use_jit) {
            uint64_t steps = 0;
            while (steps < kMaxIsrSteps && s.pc != kIrqReturnVa && !s.halted) {
                s.exit_requested = 0;
                s.irq_pending = 0;
                const uint64_t ran = machine.ee_jit->run(s, static_cast<int64_t>(kMaxIsrSteps - steps));
                steps += (ran > 0u) ? ran : 1u;
            }
        } else {
            for (uint32_t step = 0; step < kMaxIsrSteps; ++step) {
                if (s.pc == kIrqReturnVa || s.halted) break;
                machine.ee_interp->step(s);
            }
        }

        in_irq_context = prev_in_irq;
        saved.restore(s);
        s.cycles_remaining = prev_cycles_rem;
        s.exit_requested = prev_exit;
        s.halted = prev_halted;
    }

    void update_irq_pending_flag(Machine& machine) {
        if (!machine.ee_state) return;
        if (in_irq_context) {
            // Hardware EXL=1 masks nested IRQs during an ISR (prevents EeJit::run early-exit on sync DMAC IRQs)
            machine.ee_state->irq_pending = 0;
            return;
        }
        const uint32_t st = machine.ee_state->cop0[12];
        const bool irqs_enabled = ((st & 0x00010001u) == 0x00010001u) && ((st & 0x00000006u) == 0u);
        if (!irqs_enabled) {
            machine.ee_state->irq_pending = 0;
            return;
        }
        const bool has_intc = (intc_stat & intc_mask) != 0;
        const uint32_t dmac_mask = machine.dmac ? ((machine.dmac->stat() >> 16) & 0x3FFu) : 0x3FFu;
        const bool has_dmac = (dmac_pending & dmac_mask) != 0;
        bool has_alarm = false;
        for (const auto& al : alarms) {
            if (al.active && total_ee_cycles >= al.target_cycle) {
                has_alarm = true;
                break;
            }
        }
        machine.ee_state->irq_pending = (has_intc || has_dmac || has_alarm) ? 1 : 0;
    }
};

Kernel::Kernel(Machine& m) : machine_(m), impl_(std::make_unique<Impl>()) {
    reset();
}

Kernel::~Kernel() = default;

void Kernel::reset() {
    impl_->threads = {};
    impl_->semas = {};
    for (auto& q : impl_->ready_queues) q.clear();
    impl_->cur_tid = 0;
    impl_->main_tid = 1;
    impl_->main_stack_base = 0x01F00000u;
    impl_->heap_end = 0x01F00000u;
    impl_->dispatch_enabled = true;
    impl_->in_irq_context = false;
    impl_->need_reschedule = false;
    impl_->intc_stat = 0;
    impl_->intc_mask = 0;
    impl_->dmac_pending = 0;
    for (auto& v : impl_->intc_handlers) v.clear();
    for (auto& v : impl_->dmac_handlers) v.clear();
    impl_->sbus_handlers.clear();
    impl_->next_handler_id = 1;
    impl_->alarms.clear();
    impl_->next_alarm_id = 1;
    impl_->total_ee_cycles = 0;
    impl_->hblank_accum = 0;
    impl_->vblank_cnt = 0;
    for (auto& t : impl_->timers) t = HwTimer{};
    impl_->gs_imr = 0xFF00u;
    impl_->vsync_ptr1 = 0;
    impl_->vsync_ptr2 = 0;
    impl_->osd_config = 0x00000100u;
    impl_->custom_syscalls.fill(0);
    impl_->write_kernel_trampolines(machine_.mem);
}

void Kernel::init_main_thread(uint32_t entry_pc, uint32_t sp, uint32_t gp, uint32_t heap_start) {
    reset();

    impl_->main_tid = 1;
    impl_->cur_tid = 1;
    impl_->main_stack_base = (sp > 0x00100000u) ? (sp - 0x00100000u) : 0x01E00000u;
    impl_->heap_end = (heap_start < impl_->main_stack_base) ? impl_->main_stack_base : (sp & ~0xFu);

    EeThread& main_th = impl_->threads[1];
    main_th.used = true;
    main_th.id = 1;
    main_th.status = THS_RUN;
    main_th.entry_pc = entry_pc;
    main_th.stack_base = impl_->main_stack_base;
    main_th.stack_size = (sp > impl_->main_stack_base) ? (sp - impl_->main_stack_base) : 0x00100000u;
    main_th.gp = gp;
    main_th.init_prio = 0;
    main_th.cur_prio = 0;
    main_th.ctx = {};
    main_th.ctx.pc = entry_pc;
    main_th.ctx.next_pc = entry_pc + 4;
    main_th.ctx.gpr[28].u64[0] = gp;
    main_th.ctx.gpr[29].u64[0] = sp;
    main_th.ctx.gpr[31].u64[0] = kExitTrampolineVa;

    if (machine_.ee_state) {
        main_th.ctx.restore(*machine_.ee_state);
        // Enable IE + EIE in COP0 Status so interrupts can fire once handlers are installed
        machine_.ee_state->cop0[12] |= 0x00010001u;
    }
}

void Kernel::handle_syscall(EeState& s) {
    const int32_t sc = static_cast<int32_t>(s.gpr[3].i32[0]); // $v1
    handle_syscall_num(s, sc);
}

void Kernel::handle_syscall_num(EeState& s, int32_t syscall_num) {
    const bool is_i = (syscall_num < 0);
    const uint32_t u_sc = static_cast<uint32_t>(syscall_num);
    const uint32_t num = (is_i ? (0u - u_sc) : u_sc) & 0xFFu;
    Memory* mem = machine_.mem;

    // Internal IRQ-return sentinel syscall at kIrqReturnVa (0x00000110) for EeJit ISR execution
    if (num == 0xFEu && impl_->in_irq_context) {
        s.pc = kIrqReturnVa;
        s.next_pc = kIrqReturnVa + 4u;
        s.exit_requested = 1;
        return;
    }

    // Check custom CRT0-installed kernel patch syscalls first (SetSyscall 0x74)
    if (num == 0x5Au && impl_->custom_syscalls[0x5Au] != 0) {
        // COD3 _InitSys kCopy(dst=$a0, src=$a1, bytes=$a2)
        const uint32_t dst = arg_u32(s, 4) & EE_RAM_MASK;
        const uint32_t src = arg_u32(s, 5) & EE_RAM_MASK;
        const uint32_t len = arg_u32(s, 6);
        if (mem && mem->ram() && len > 0 &&
            static_cast<uint64_t>(dst) + len <= EE_RAM_SIZE &&
            static_cast<uint64_t>(src) + len <= EE_RAM_SIZE) {
            std::memmove(mem->ram() + dst, mem->ram() + src, len);
            mem->invalidate_code_range(dst, len);
        }
        set_ret_i32(s, 0);
        return;
    }

    if (num == 0x83u && impl_->custom_syscalls[0x83u] != 0) {
        // COD3 _InitSys @ 0x00413768: search [a0, a1) in kernel RAM for 32-bit word a2
        uint32_t start = arg_u32(s, 4);
        const uint32_t end = arg_u32(s, 5);
        const uint32_t needle = arg_u32(s, 6);
        uint32_t found = 0;
        if (mem && mem->ram()) {
            const uint32_t hi_bits = start & 0xFE000000u;
            uint64_t cur = static_cast<uint64_t>(start & ~3u);
            const uint64_t end64 = std::min<uint64_t>(static_cast<uint64_t>(end), cur + EE_RAM_SIZE);
            while (cur < end64) {
                const uint32_t pa = static_cast<uint32_t>(cur) & EE_RAM_MASK;
                uint32_t w = 0;
                std::memcpy(&w, mem->ram() + pa, 4);
                if (w == needle) {
                    found = hi_bits | pa;
                    break;
                }
                cur += 4ULL;
            }
        }
        set_ret_u32(s, found);
        return;
    }

    if (num == 0x5Bu && impl_->custom_syscalls[0x5Bu] != 0) {
        // GetSyscallHandler(num=$a0)
        const uint32_t idx = arg_u32(s, 4) & 0xFFu;
        uint32_t val = 0x80001000u + idx * 16u;
        if (mem && mem->ram()) {
            std::memcpy(&val, mem->ram() + kSyscallTablePa + idx * 4u, 4);
        }
        set_ret_u32(s, val);
        return;
    }

    switch (num) {
        case 0x00: // RFU000_FullReset
        case 0x01: // ResetEE
            set_ret_i32(s, 0);
            break;

        case 0x02: { // SetGsCrt(interlace, mode, field)
            const uint32_t interlace = arg_u32(s, 4) & 1u;
            const uint32_t field = arg_u32(s, 6) & 1u;
            if (machine_.gs) {
                const uint64_t smode2 = static_cast<uint64_t>(interlace | (field << 1));
                machine_.gs->write_priv(GsPriv::SMODE2, smode2);
            }
            set_ret_i32(s, 0);
            break;
        }

        case 0x04: // Exit
        case 0x06: // LoadExecPS2
        case 0x07: // ExecPS2
            log_msg(LogLevel::Info, "kernel", "Exit/Exec syscall 0x%02X invoked (a0=0x%08X)", num, arg_u32(s, 4));
            s.halted = 1;
            s.exit_requested = 1;
            set_ret_i32(s, 0);
            break;

        case 0x0D: { // AddSbusIntcHandler(cause, func)
            IrqHandler h{};
            h.id = impl_->next_handler_id++;
            h.func_va = arg_u32(s, 5);
            h.arg = arg_u32(s, 4);
            h.gp = s.gpr[28].u32[0];
            impl_->sbus_handlers.push_back(h);
            set_ret_i32(s, h.id);
            break;
        }

        case 0x0E: { // RemoveSbusIntcHandler(cause)
            const uint32_t cause = arg_u32(s, 4);
            auto& v = impl_->sbus_handlers;
            v.erase(std::remove_if(v.begin(), v.end(), [&](const IrqHandler& h) { return h.arg == cause; }), v.end());
            set_ret_i32(s, 0);
            break;
        }

        case 0x0F: // Interrupt2Iop
            set_ret_i32(s, 0);
            break;

        case 0x10: { // AddIntcHandler / AddIntcHandler2(cause, handler, next, arg, flag)
            const uint32_t cause = arg_u32(s, 4);
            if (cause >= 16u) { set_ret_i32(s, -1); break; }
            IrqHandler h{};
            h.id = impl_->next_handler_id++;
            h.func_va = arg_u32(s, 5);
            const int32_t next = arg_i32(s, 6);
            h.arg = arg_u32(s, 7);
            h.gp = s.gpr[28].u32[0];
            auto& list = impl_->intc_handlers[cause];
            if (next == 0) {
                list.insert(list.begin(), h);
            } else {
                list.push_back(h);
            }
            set_ret_i32(s, h.id);
            break;
        }

        case 0x11: { // RemoveIntcHandler(cause, id)
            const uint32_t cause = arg_u32(s, 4);
            const int32_t hid = arg_i32(s, 5);
            if (cause >= 16u) { set_ret_i32(s, -1); break; }
            auto& list = impl_->intc_handlers[cause];
            const size_t before = list.size();
            list.erase(std::remove_if(list.begin(), list.end(), [&](const IrqHandler& h) { return h.id == hid; }), list.end());
            set_ret_i32(s, (list.size() < before) ? static_cast<int32_t>(list.size()) : -1);
            break;
        }

        case 0x12: { // AddDmacHandler / AddDmacHandler2(channel, handler, next, arg, flag)
            const uint32_t ch = arg_u32(s, 4);
            if (ch >= 10u) { set_ret_i32(s, -1); break; }
            IrqHandler h{};
            h.id = impl_->next_handler_id++;
            h.func_va = arg_u32(s, 5);
            const int32_t next = arg_i32(s, 6);
            h.arg = arg_u32(s, 7);
            h.gp = s.gpr[28].u32[0];
            auto& list = impl_->dmac_handlers[ch];
            if (next == 0) {
                list.insert(list.begin(), h);
            } else {
                list.push_back(h);
            }
            set_ret_i32(s, h.id);
            break;
        }

        case 0x13: { // RemoveDmacHandler(channel, id)
            const uint32_t ch = arg_u32(s, 4);
            const int32_t hid = arg_i32(s, 5);
            if (ch >= 10u) { set_ret_i32(s, -1); break; }
            auto& list = impl_->dmac_handlers[ch];
            const size_t before = list.size();
            list.erase(std::remove_if(list.begin(), list.end(), [&](const IrqHandler& h) { return h.id == hid; }), list.end());
            set_ret_i32(s, (list.size() < before) ? static_cast<int32_t>(list.size()) : -1);
            break;
        }

        case 0x14:   // _EnableIntc
        case 0x1A: { // _iEnableIntc
            const uint32_t cause = arg_u32(s, 4);
            if (cause >= 16u) { set_ret_i32(s, 0); break; }
            const uint32_t bit = 1u << cause;
            const int32_t prev = (impl_->intc_mask & bit) ? 1 : 0;
            impl_->intc_mask |= bit;
            impl_->update_irq_pending_flag(machine_);
            set_ret_i32(s, prev);
            break;
        }

        case 0x15:   // _DisableIntc
        case 0x1B: { // _iDisableIntc
            const uint32_t cause = arg_u32(s, 4);
            if (cause >= 16u) { set_ret_i32(s, 0); break; }
            const uint32_t bit = 1u << cause;
            const int32_t prev = (impl_->intc_mask & bit) ? 1 : 0;
            impl_->intc_mask &= ~bit;
            impl_->update_irq_pending_flag(machine_);
            set_ret_i32(s, prev);
            break;
        }

        case 0x16:   // _EnableDmac
        case 0x1C: { // _iEnableDmac
            const uint32_t ch = arg_u32(s, 4);
            if (ch >= 10u) { set_ret_i32(s, 0); break; }
            int32_t prev = 0;
            if (machine_.dmac) {
                const uint32_t mask_bit = 1u << (16u + ch);
                const uint32_t stat = machine_.dmac->stat();
                prev = (stat & mask_bit) ? 1 : 0;
                if (!prev) {
                    // D_STAT upper 16 bits toggle on write-1
                    machine_.dmac->write_reg(0x1000E010u, mask_bit);
                }
            }
            impl_->update_irq_pending_flag(machine_);
            set_ret_i32(s, prev);
            break;
        }

        case 0x17:   // _DisableDmac
        case 0x1D: { // _iDisableDmac
            const uint32_t ch = arg_u32(s, 4);
            if (ch >= 10u) { set_ret_i32(s, 0); break; }
            int32_t prev = 0;
            if (machine_.dmac) {
                const uint32_t mask_bit = 1u << (16u + ch);
                const uint32_t stat = machine_.dmac->stat();
                prev = (stat & mask_bit) ? 1 : 0;
                if (prev) {
                    machine_.dmac->write_reg(0x1000E010u, mask_bit);
                }
            }
            impl_->update_irq_pending_flag(machine_);
            set_ret_i32(s, prev);
            break;
        }

        case 0x18:   // SetAlarm(time_hblanks, callback, common)
        case 0x1E:   // iSetAlarm
        case 0xFC: { // Patched SetAlarm
            const uint16_t hb = static_cast<uint16_t>(arg_u32(s, 4) & 0xFFFFu);
            const uint32_t cb = arg_u32(s, 5);
            const uint32_t arg = arg_u32(s, 6);
            EeAlarm al{};
            al.id = impl_->next_alarm_id++;
            al.schedule_hb = hb;
            al.target_cycle = impl_->total_ee_cycles + std::max<uint64_t>(1ULL, static_cast<uint64_t>(hb)) * EE_CYCLES_PER_HBLANK;
            al.callback_va = cb;
            al.common_arg = arg;
            al.gp = s.gpr[28].u32[0];
            al.active = true;
            impl_->alarms.push_back(al);
            set_ret_i32(s, al.id);
            break;
        }

        case 0x19:   // ReleaseAlarm(id)
        case 0x1F:   // iReleaseAlarm
        case 0xFD: { // Patched ReleaseAlarm
            const int32_t aid = arg_i32(s, 4);
            int32_t found = -1;
            for (auto& al : impl_->alarms) {
                if (al.active && al.id == aid) {
                    al.active = false;
                    found = aid;
                    break;
                }
            }
            set_ret_i32(s, found);
            break;
        }

        // ==================== Thread Management ====================

        case 0x20: { // CreateThread(ee_thread_t* param)
            const uint32_t param_va = arg_u32(s, 4);
            if (!mem) { set_ret_i32(s, -1); break; }
            int32_t free_id = -1;
            for (size_t i = 1; i < kMaxThreads; ++i) {
                if (!impl_->threads[i].used) { free_id = static_cast<int32_t>(i); break; }
            }
            if (free_id < 0) { set_ret_i32(s, -1); break; }

            EeThread& th = impl_->threads[static_cast<size_t>(free_id)];
            th = EeThread{};
            th.used       = true;
            th.id         = free_id;
            th.status     = THS_DORMANT;
            th.entry_pc   = mem->read32(param_va + 4);
            th.stack_base = mem->read32(param_va + 8);
            th.stack_size = mem->read32(param_va + 12);
            th.gp         = mem->read32(param_va + 16);
            th.init_prio  = static_cast<int32_t>(mem->read32(param_va + 20));
            th.cur_prio   = std::clamp<int32_t>(th.init_prio, 0, 127);
            th.attr       = mem->read32(param_va + 28);
            th.option     = mem->read32(param_va + 32);
            set_ret_i32(s, free_id);
            break;
        }

        case 0x21: { // DeleteThread(tid)
            const int32_t tid = arg_i32(s, 4);
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used || tid == impl_->cur_tid) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            impl_->remove_from_ready(tid);
            if (th.wait_type == TSW_SEMA) impl_->remove_from_sema_wait(tid, th.wait_id);
            th.used = false;
            set_ret_i32(s, tid);
            break;
        }

        case 0x22: { // StartThread(tid, arg)
            const int32_t tid = arg_i32(s, 4);
            const uint32_t arg = arg_u32(s, 5);
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            th.cur_prio = std::clamp<int32_t>(th.init_prio, 0, 127);
            th.wakeup_count = 0;
            th.suspend_count = 0;
            th.ctx = {};
            th.ctx.pc = th.entry_pc;
            th.ctx.next_pc = th.entry_pc + 4;
            th.ctx.gpr[4].u64[0] = arg;
            th.ctx.gpr[28].u64[0] = th.gp;
            const uint32_t sp = (th.stack_base + th.stack_size - 16u) & ~0xFu;
            th.ctx.gpr[29].u64[0] = sp;
            th.ctx.gpr[31].u64[0] = kExitTrampolineVa;

            set_ret_i32(s, tid);
            impl_->enqueue_ready(tid);
            if (!is_i && !impl_->in_irq_context) {
                impl_->do_schedule(s, false);
            }
            break;
        }

        case 0x23: { // ExitThread()
            if (impl_->cur_tid > 0) {
                EeThread& th = impl_->threads[static_cast<size_t>(impl_->cur_tid)];
                th.status = THS_DORMANT;
                th.wait_type = TSW_NONE;
                impl_->do_schedule(s, true);
            }
            break;
        }

        case 0x24: { // ExitDeleteThread()
            if (impl_->cur_tid > 0) {
                EeThread& th = impl_->threads[static_cast<size_t>(impl_->cur_tid)];
                th.status = THS_DORMANT;
                th.used = false;
                impl_->cur_tid = 0;
                impl_->do_schedule(s, true);
            }
            break;
        }

        case 0x25:   // TerminateThread
        case 0x26: { // iTerminateThread
            const int32_t tid = arg_i32(s, 4);
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used || tid == impl_->cur_tid) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            impl_->remove_from_ready(tid);
            if (th.wait_type == TSW_SEMA) impl_->remove_from_sema_wait(tid, th.wait_id);
            th.status = THS_DORMANT;
            th.wait_type = TSW_NONE;
            th.wait_id = 0;
            set_ret_i32(s, tid);
            break;
        }

        case 0x27: // DisableDispatchThread
            impl_->dispatch_enabled = false;
            set_ret_i32(s, 0);
            break;

        case 0x28: // EnableDispatchThread
            impl_->dispatch_enabled = true;
            set_ret_i32(s, 0);
            if (!impl_->in_irq_context) impl_->do_schedule(s, false);
            break;

        case 0x29:   // ChangeThreadPriority
        case 0x2A: { // iChangeThreadPriority
            int32_t tid = arg_i32(s, 4);
            const int32_t new_prio = std::clamp<int32_t>(arg_i32(s, 5), 0, 127);
            if (tid == 0) tid = impl_->cur_tid;
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            const int32_t old_prio = th.cur_prio;
            const bool was_ready = (th.status == THS_READY);
            if (was_ready) impl_->remove_from_ready(tid);
            th.cur_prio = new_prio;
            if (was_ready) impl_->enqueue_ready(tid);
            set_ret_i32(s, old_prio);
            if (!is_i && !impl_->in_irq_context) {
                impl_->do_schedule(s, false);
            }
            break;
        }

        case 0x2B:   // RotateThreadReadyQueue(prio)
        case 0x2C: { // iRotateThreadReadyQueue(prio)
            const int32_t prio = arg_i32(s, 4);
            if (prio < 0 || prio >= 128) { set_ret_i32(s, -1); break; }
            set_ret_i32(s, prio);
            auto& q = impl_->ready_queues[static_cast<size_t>(prio)];
            if (impl_->cur_tid > 0 && impl_->threads[static_cast<size_t>(impl_->cur_tid)].cur_prio == prio && !q.empty()) {
                // Move current running thread to back of its priority queue and yield to next
                if (!is_i && !impl_->in_irq_context) {
                    impl_->do_schedule(s, true);
                }
            } else if (q.size() > 1) {
                const int32_t front = q.front();
                q.pop_front();
                q.push_back(front);
            }
            break;
        }

        case 0x2D:   // ReleaseWaitThread
        case 0x2E: { // iReleaseWaitThread
            const int32_t tid = arg_i32(s, 4);
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            if (!(th.status & THS_WAIT)) { set_ret_i32(s, -1); break; }
            if (th.wait_type == TSW_SEMA) impl_->remove_from_sema_wait(tid, th.wait_id);
            th.wait_type = TSW_NONE;
            th.wait_id = 0;
            th.ctx.gpr[2].i64[0] = -1;
            if (th.status == THS_WAITSUSPEND) {
                th.status = THS_SUSPEND;
            } else {
                impl_->enqueue_ready(tid);
            }
            set_ret_i32(s, tid);
            if (!is_i && !impl_->in_irq_context) impl_->do_schedule(s, false);
            break;
        }

        case 0x2F: // GetThreadId
            set_ret_i32(s, impl_->cur_tid);
            break;

        case 0x30:   // ReferThreadStatus
        case 0x31: { // iReferThreadStatus
            int32_t tid = arg_i32(s, 4);
            const uint32_t out_va = arg_u32(s, 5);
            if (tid == 0) tid = impl_->cur_tid;
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, 0);
                break;
            }
            const EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            if (mem && out_va != 0) {
                mem->write32(out_va + 0,  th.status);
                mem->write32(out_va + 4,  th.entry_pc);
                mem->write32(out_va + 8,  th.stack_base);
                mem->write32(out_va + 12, th.stack_size);
                mem->write32(out_va + 16, th.gp);
                mem->write32(out_va + 20, static_cast<uint32_t>(th.init_prio));
                mem->write32(out_va + 24, static_cast<uint32_t>(th.cur_prio));
                mem->write32(out_va + 28, th.attr);
                mem->write32(out_va + 32, th.option);
                mem->write32(out_va + 36, th.wait_type);
                mem->write32(out_va + 40, static_cast<uint32_t>(th.wait_id));
                mem->write32(out_va + 44, static_cast<uint32_t>(th.wakeup_count));
            }
            set_ret_i32(s, static_cast<int32_t>(th.status));
            break;
        }

        case 0x32: { // SleepThread()
            if (impl_->cur_tid <= 0) { set_ret_i32(s, -1); break; }
            EeThread& th = impl_->threads[static_cast<size_t>(impl_->cur_tid)];
            if (th.wakeup_count > 0) {
                th.wakeup_count--;
                set_ret_i32(s, 0);
            } else {
                set_ret_i32(s, 0);
                th.status = THS_WAIT;
                th.wait_type = TSW_SLEEP;
                th.wait_id = 0;
                impl_->do_schedule(s, true);
            }
            break;
        }

        case 0x33:   // WakeupThread
        case 0x34: { // iWakeupThread
            const int32_t tid = arg_i32(s, 4);
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            if ((th.status & THS_WAIT) && th.wait_type == TSW_SLEEP) {
                th.wait_type = TSW_NONE;
                if (th.status == THS_WAITSUSPEND) {
                    th.status = THS_SUSPEND;
                } else {
                    impl_->enqueue_ready(tid);
                }
                set_ret_i32(s, tid);
                if (!is_i && !impl_->in_irq_context) impl_->do_schedule(s, false);
                else impl_->need_reschedule = true;
            } else {
                th.wakeup_count++;
                set_ret_i32(s, tid);
            }
            break;
        }

        case 0x35:   // CancelWakeupThread
        case 0x36: { // iCancelWakeupThread
            int32_t tid = arg_i32(s, 4);
            if (tid == 0) tid = impl_->cur_tid;
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            const int32_t prev = th.wakeup_count;
            th.wakeup_count = 0;
            set_ret_i32(s, prev);
            break;
        }

        case 0x37:   // SuspendThread
        case 0x38: { // iSuspendThread
            int32_t tid = arg_i32(s, 4);
            if (tid == 0) tid = impl_->cur_tid;
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            th.suspend_count++;
            if (th.status == THS_READY) {
                impl_->remove_from_ready(tid);
                th.status = THS_SUSPEND;
            } else if (th.status == THS_WAIT) {
                th.status = THS_WAITSUSPEND;
            } else if (th.status == THS_RUN) {
                th.status = THS_SUSPEND;
                set_ret_i32(s, tid);
                if (!is_i && !impl_->in_irq_context) impl_->do_schedule(s, true);
                break;
            }
            set_ret_i32(s, tid);
            break;
        }

        case 0x39:   // ResumeThread
        case 0x3A: { // iResumeThread
            const int32_t tid = arg_i32(s, 4);
            if (tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads) || !impl_->threads[static_cast<size_t>(tid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeThread& th = impl_->threads[static_cast<size_t>(tid)];
            if (th.suspend_count > 0) th.suspend_count--;
            if (th.suspend_count == 0) {
                if (th.status == THS_WAITSUSPEND) {
                    th.status = THS_WAIT;
                } else if (th.status == THS_SUSPEND) {
                    impl_->enqueue_ready(tid);
                }
            }
            set_ret_i32(s, tid);
            if (!is_i && !impl_->in_irq_context) impl_->do_schedule(s, false);
            else impl_->need_reschedule = true;
            break;
        }

        case 0x3C: { // InitMainThread (RFU060): (gp, stack, stack_size, args, root)
            const uint32_t gp = arg_u32(s, 4);
            const uint32_t stack = arg_u32(s, 5);
            const uint32_t stack_size = arg_u32(s, 6);
            uint32_t stack_top = (stack == 0xFFFFFFFFu)
                ? (EE_RAM_SIZE - 0x10u)
                : ((stack + stack_size) & ~0xFu);
            const uint32_t stack_base = (stack == 0xFFFFFFFFu)
                ? ((EE_RAM_SIZE - stack_size) & ~0xFu)
                : stack;
            impl_->main_stack_base = stack_base;
            impl_->heap_end = stack_base;
            if (impl_->cur_tid > 0) {
                EeThread& th = impl_->threads[static_cast<size_t>(impl_->cur_tid)];
                th.gp = gp;
                th.stack_base = stack_base;
                th.stack_size = stack_size;
            }
            set_ret_u32(s, stack_top);
            break;
        }

        case 0x3D: { // InitHeap (RFU061): (heap, heap_size)
            const uint32_t heap = arg_u32(s, 4);
            const uint32_t size = arg_u32(s, 5);
            if (size == 0xFFFFFFFFu) {
                impl_->heap_end = impl_->main_stack_base;
            } else {
                impl_->heap_end = heap + size;
            }
            set_ret_u32(s, impl_->heap_end);
            break;
        }

        case 0x3E: // EndOfHeap
            set_ret_u32(s, impl_->heap_end);
            break;

        // ==================== Semaphores ====================

        case 0x40: { // CreateSema(ee_sema_t* param)
            const uint32_t pva = arg_u32(s, 4);
            if (!mem) { set_ret_i32(s, -1); break; }
            int32_t sid = -1;
            for (size_t i = 1; i < kMaxSemas; ++i) {
                if (!impl_->semas[i].used) { sid = static_cast<int32_t>(i); break; }
            }
            if (sid < 0) { set_ret_i32(s, -1); break; }

            EeSema& sm = impl_->semas[static_cast<size_t>(sid)];
            sm = EeSema{};
            sm.used       = true;
            sm.id         = sid;
            // Exact PS2 SDK ee_sema_t layout (verified in SLUS_214.26 @ 0x00410588):
            //   +0 count, +4 max_count, +8 init_count, +12 wait_threads, +16 attr, +20 option
            sm.max_count  = static_cast<int32_t>(mem->read32(pva + 4));
            sm.init_count = static_cast<int32_t>(mem->read32(pva + 8));
            sm.count      = sm.init_count;
            sm.attr       = mem->read32(pva + 16);
            sm.option     = mem->read32(pva + 20);
            if (sm.max_count <= 0) sm.max_count = 1;
            set_ret_i32(s, sid);
            break;
        }

        case 0x41: { // DeleteSema(sid)
            const int32_t sid = arg_i32(s, 4);
            if (sid <= 0 || sid >= static_cast<int32_t>(kMaxSemas) || !impl_->semas[static_cast<size_t>(sid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeSema& sm = impl_->semas[static_cast<size_t>(sid)];
            while (!sm.wait_queue.empty()) {
                const int32_t wtid = sm.wait_queue.front();
                sm.wait_queue.pop_front();
                EeThread& wth = impl_->threads[static_cast<size_t>(wtid)];
                wth.wait_type = TSW_NONE;
                wth.wait_id = 0;
                wth.ctx.gpr[2].i64[0] = -1;
                if (wth.status == THS_WAITSUSPEND) wth.status = THS_SUSPEND;
                else impl_->enqueue_ready(wtid);
            }
            sm.used = false;
            set_ret_i32(s, sid);
            if (!is_i && !impl_->in_irq_context) impl_->do_schedule(s, false);
            break;
        }

        case 0x42:   // SignalSema
        case 0x43: { // iSignalSema
            const int32_t sid = arg_i32(s, 4);
            if (sid <= 0 || sid >= static_cast<int32_t>(kMaxSemas) || !impl_->semas[static_cast<size_t>(sid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeSema& sm = impl_->semas[static_cast<size_t>(sid)];
            if (!sm.wait_queue.empty()) {
                const int32_t wtid = sm.wait_queue.front();
                sm.wait_queue.pop_front();
                EeThread& wth = impl_->threads[static_cast<size_t>(wtid)];
                wth.wait_type = TSW_NONE;
                wth.wait_id = 0;
                wth.ctx.gpr[2].i64[0] = sid;
                if (wth.status == THS_WAITSUSPEND) {
                    wth.status = THS_SUSPEND;
                } else {
                    impl_->enqueue_ready(wtid);
                }
                set_ret_i32(s, sid);
                if (!is_i && !impl_->in_irq_context) impl_->do_schedule(s, false);
                else impl_->need_reschedule = true;
            } else {
                if (sm.count < sm.max_count) {
                    sm.count++;
                    set_ret_i32(s, sid);
                } else {
                    set_ret_i32(s, -1);
                }
            }
            break;
        }

        case 0x44: { // WaitSema(sid)
            const int32_t sid = arg_i32(s, 4);
            if (sid <= 0 || sid >= static_cast<int32_t>(kMaxSemas) || !impl_->semas[static_cast<size_t>(sid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeSema& sm = impl_->semas[static_cast<size_t>(sid)];
            if (sm.count > 0) {
                sm.count--;
                set_ret_i32(s, sid);
            } else if (impl_->cur_tid > 0) {
                EeThread& th = impl_->threads[static_cast<size_t>(impl_->cur_tid)];
                set_ret_i32(s, sid);
                th.status = THS_WAIT;
                th.wait_type = TSW_SEMA;
                th.wait_id = sid;
                sm.wait_queue.push_back(impl_->cur_tid);
                impl_->do_schedule(s, true);
            } else {
                set_ret_i32(s, -1);
            }
            break;
        }

        case 0x45:   // PollSema
        case 0x46: { // iPollSema
            const int32_t sid = arg_i32(s, 4);
            if (sid <= 0 || sid >= static_cast<int32_t>(kMaxSemas) || !impl_->semas[static_cast<size_t>(sid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            EeSema& sm = impl_->semas[static_cast<size_t>(sid)];
            if (sm.count > 0) {
                sm.count--;
                set_ret_i32(s, sid);
            } else {
                set_ret_i32(s, -1);
            }
            break;
        }

        case 0x47:   // ReferSemaStatus
        case 0x48: { // iReferSemaStatus
            const int32_t sid = arg_i32(s, 4);
            const uint32_t out_va = arg_u32(s, 5);
            if (sid <= 0 || sid >= static_cast<int32_t>(kMaxSemas) || !impl_->semas[static_cast<size_t>(sid)].used) {
                set_ret_i32(s, -1);
                break;
            }
            const EeSema& sm = impl_->semas[static_cast<size_t>(sid)];
            if (mem && out_va != 0) {
                mem->write32(out_va + 0,  static_cast<uint32_t>(sm.count));
                mem->write32(out_va + 4,  static_cast<uint32_t>(sm.max_count));
                mem->write32(out_va + 8,  static_cast<uint32_t>(sm.init_count));
                mem->write32(out_va + 12, static_cast<uint32_t>(sm.wait_queue.size()));
                mem->write32(out_va + 16, sm.attr);
                mem->write32(out_va + 20, sm.option);
            }
            set_ret_i32(s, sid);
            break;
        }

        // ==================== OSD / GS / Cache / TLB / SIF ====================

        case 0x4A: // SetOsdConfigParam
            impl_->osd_config = arg_u32(s, 4);
            set_ret_i32(s, 0);
            break;

        case 0x4B: { // GetOsdConfigParam(u32* out)
            const uint32_t out_va = arg_u32(s, 4);
            if (mem && out_va != 0) mem->write32(out_va, impl_->osd_config);
            set_ret_i32(s, 0);
            break;
        }

        case 0x4C: // GetGsHParam
        case 0x4D: // GetGsVParam
        case 0x4E: // SetGsHParam
        case 0x4F: // SetGsVParam
        case 0x54: // Patched TLB/Kernel helpers
        case 0x55:
        case 0x56: // PutTLBEntry
        case 0x57:
        case 0x58:
        case 0x59:
        case 0x82: // InitTLB
            set_ret_i32(s, 0);
            break;

        case 0x64:   // FlushCache
        case 0x68: { // iFlushCache
            const uint32_t mode = arg_u32(s, 4);
            // mode & 2 = instruction cache invalidate
            if (mode & 2u) {
                if (mem) mem->invalidate_all_code();
                if (machine_.ee_jit) machine_.ee_jit->invalidate_all();
            }
            set_ret_i32(s, 0);
            break;
        }

        case 0x6B:   // GsGetIMR (SDK alias)
        case 0x6C:   // iGsGetIMR
        case 0x70: { // GsGetIMR
            uint32_t imr = impl_->gs_imr;
            if (machine_.gs) imr = static_cast<uint32_t>(machine_.gs->read_priv(GsPriv::IMR));
            set_ret_u32(s, imr);
            break;
        }

        case 0x6D:   // GsPutIMR (SDK alias)
        case 0x6E:   // iGsPutIMR
        case 0x71: { // GsPutIMR
            const uint32_t prev = impl_->gs_imr;
            impl_->gs_imr = arg_u32(s, 4);
            if (machine_.gs) machine_.gs->write_priv(GsPriv::IMR, impl_->gs_imr);
            set_ret_u32(s, prev);
            break;
        }

        case 0x73: // SetVSyncFlag(ptr1, ptr2)
            impl_->vsync_ptr1 = arg_u32(s, 4);
            impl_->vsync_ptr2 = arg_u32(s, 5);
            set_ret_i32(s, 0);
            break;

        case 0x74: { // SetSyscall(num, addr)
            const uint32_t idx = arg_u32(s, 4) & 0xFFu;
            const uint32_t addr = arg_u32(s, 5);
            impl_->custom_syscalls[idx] = addr;
            if (mem && mem->ram()) {
                std::memcpy(mem->ram() + kSyscallTablePa + idx * 4u, &addr, 4);
            }
            set_ret_i32(s, 0);
            break;
        }

        case 0x76: { // SifDmaStat(id)
            const int32_t id = arg_i32(s, 4);
            const int32_t st = machine_.iop ? machine_.iop->sif_dma_stat(id) : -1;
            set_ret_i32(s, st);
            break;
        }

        case 0x77: { // SifSetDma / iSifSetDma(SifDmaTransfer_t* list, int count)
            const uint32_t list_va = arg_u32(s, 4);
            const int32_t count = arg_i32(s, 5);
            const int32_t id = machine_.iop ? machine_.iop->sif_set_dma_list(list_va, count) : 1;
            set_ret_i32(s, id);
            break;
        }

        case 0x78: { // SifSetDChain / iSifSetDChain()
            if (machine_.dmac) {
                // Arm DMAC CH5 (SIF0) in Chain Mode (MOD=1, STR=1, TIE=1)
                machine_.dmac->write_reg(0x1000C000u, 0x00000184u);
                if (machine_.iop && machine_.iop->has_sif0_data()) {
                    machine_.dmac->kick_sif0();
                }
            }
            set_ret_i32(s, 0);
            break;
        }

        case 0x79: { // SifSetReg(reg, val)
            if (machine_.iop) machine_.iop->sif_set_reg(arg_u32(s, 4), arg_u32(s, 5));
            set_ret_i32(s, 1);
            break;
        }

        case 0x7A: { // SifGetReg(reg)
            const uint32_t v = machine_.iop ? machine_.iop->sif_get_reg(arg_u32(s, 4)) : 0u;
            set_ret_u32(s, v);
            break;
        }

        case 0x7C: // Deci2Call (debug monitor / TTY output)
            set_ret_i32(s, 0);
            break;

        case 0x7D: // PSMode
        case 0x7E: // MachineType (0 = PS2)
            set_ret_i32(s, 0);
            break;

        case 0x7F: // GetMemorySize -> 32 MiB
            set_ret_u32(s, EE_RAM_SIZE);
            break;

        case 0x80: { // GsGetGParam / sceGsGetOffset (mode, &p1, &p2, &p3, &p4)
            if (mem) {
                const uint32_t p1 = arg_u32(s, 5);
                const uint32_t p2 = arg_u32(s, 6);
                const uint32_t p3 = arg_u32(s, 7);
                const uint32_t p4 = arg_u32(s, 8);
                if (p1) mem->write32(p1, 0);
                if (p2) mem->write32(p2, 0);
                if (p3) mem->write32(p3, 0);
                if (p4) mem->write32(p4, 0);
            }
            set_ret_i32(s, 0);
            break;
        }

        default:
            log_msg(LogLevel::Debug, "kernel", "Unhandled EE syscall %d (0x%02X) at PC=0x%08X",
                    syscall_num, num, s.pc);
            set_ret_i32(s, 0);
            break;
    }
}

void Kernel::tick_timers(uint64_t ee_cycles) {
    impl_->total_ee_cycles += ee_cycles;

    // Count HBlanks elapsed in this slice
    impl_->hblank_accum += ee_cycles;
    uint64_t hblanks = 0;
    if (impl_->hblank_accum >= EE_CYCLES_PER_HBLANK) {
        hblanks = impl_->hblank_accum / EE_CYCLES_PER_HBLANK;
        impl_->hblank_accum %= EE_CYCLES_PER_HBLANK;
    }

    for (uint32_t i = 0; i < 4; ++i) {
        HwTimer& t = impl_->timers[i];
        if ((t.mode & 0x80u) == 0u) continue; // CUE = 0 (stopped)

        const uint32_t clks = t.mode & 3u;
        uint64_t ticks = 0;
        if (clks == 3u) {
            ticks = hblanks;
        } else {
            static constexpr uint64_t kDiv[3] = { 2ULL, 32ULL, 512ULL }; // EE/2, EE/32, EE/512
            t.frac_cyc += ee_cycles;
            ticks = t.frac_cyc / kDiv[clks];
            t.frac_cyc %= kDiv[clks];
        }
        if (ticks == 0) continue;

        const uint32_t old_cnt = t.count & 0xFFFFu;
        const uint64_t next_cnt = static_cast<uint64_t>(old_cnt) + ticks;
        const uint32_t comp = t.comp & 0xFFFFu;

        // Compare match check
        bool hit_comp = false;
        if (comp > old_cnt && next_cnt >= comp) {
            hit_comp = true;
        } else if (comp <= old_cnt && next_cnt >= static_cast<uint64_t>(comp) + 0x10000ULL) {
            hit_comp = true;
        }

        if (hit_comp) {
            t.mode |= (1u << 10); // EQUF
            if (t.mode & (1u << 8)) { // CMPE
                raise_intc(IntcCause::TIM0 + i);
            }
            if (t.mode & (1u << 6)) { // ZRET
                t.count = (comp > 0) ? static_cast<uint32_t>((next_cnt - comp) % comp) : 0u;
                continue;
            }
        }

        // 16-bit overflow check
        if (next_cnt >= 0x10000ULL) {
            t.mode |= (1u << 11); // OVFF
            if (t.mode & (1u << 9)) { // OVFE
                raise_intc(IntcCause::TIM0 + i);
            }
        }
        t.count = static_cast<uint32_t>(next_cnt & 0xFFFFu);
    }

    impl_->update_irq_pending_flag(machine_);
}

void Kernel::on_vblank_start() {
    impl_->vblank_cnt++;
    const bool odd_field = (impl_->vblank_cnt & 1ULL) != 0;
    if (machine_.gs) {
        machine_.gs->vblank(odd_field);
    }
    if (machine_.mem) {
        if (impl_->vsync_ptr1) {
            machine_.mem->write32(impl_->vsync_ptr1, 1);
        }
        if (impl_->vsync_ptr2) {
            // PS2 kernel SetVSyncFlag writes 64-bit GS_CSR to *ptr2 (SLUS_214.26 @ 0x003EF1B0 extracts bit 13 FIELD)
            const uint64_t csr = machine_.gs
                ? machine_.gs->read_priv(GsPriv::CSR)
                : (odd_field ? (1ULL << 13) : 0ULL);
            machine_.mem->write64(impl_->vsync_ptr2, csr);
        }
    }
    if (machine_.iop) {
        machine_.iop->on_vblank();
    }
    raise_intc(IntcCause::VBLANK_START);
}

void Kernel::on_vblank_end() {
    raise_intc(IntcCause::VBLANK_END);
}

void Kernel::raise_intc(uint32_t cause) {
    if (cause >= 16u) return;
    impl_->intc_stat |= (1u << cause);
    impl_->update_irq_pending_flag(machine_);
}

void Kernel::raise_dmac(uint32_t channel) {
    if (channel >= 10u) return;
    impl_->dmac_pending |= (1u << channel);
    impl_->update_irq_pending_flag(machine_);
}

void Kernel::dispatch_interrupts(EeState& s) {
    // Respect COP0 Status IE (bit 0) & EIE (bit 16) unless all threads are idle waiting for an IRQ
    const uint32_t status = s.cop0[12];
    const bool irqs_enabled = ((status & 0x00010001u) == 0x00010001u) && ((status & 0x00000006u) == 0u);
    if (!irqs_enabled && !all_threads_waiting()) {
        s.irq_pending = 0;
        return;
    }

    impl_->need_reschedule = false;

    // 1. Fire expired Alarms (zero-malloc 16-slot stack snapshot + rare >16 heap fallback so
    //    iSetAlarm/iReleaseAlarm inside a callback cannot reallocate/UAF!)
    bool any_alarm_expired = false;
    for (const auto& al : impl_->alarms) {
        if (al.active && impl_->total_ee_cycles >= al.target_cycle) {
            any_alarm_expired = true;
            break;
        }
    }
    if (any_alarm_expired) {
        EeAlarm fired_inline[16];
        size_t fired_inline_n = 0;
        std::vector<EeAlarm> fired_overflow;
        for (auto& al : impl_->alarms) {
            if (al.active && impl_->total_ee_cycles >= al.target_cycle) {
                al.active = false;
                if (fired_inline_n < 16u) {
                    fired_inline[fired_inline_n++] = al;
                } else {
                    fired_overflow.push_back(al);
                }
            }
        }
        impl_->alarms.erase(
            std::remove_if(impl_->alarms.begin(), impl_->alarms.end(),
                           [](const EeAlarm& a) { return !a.active; }),
            impl_->alarms.end());
        for (size_t i = 0; i < fired_inline_n; ++i) {
            const auto& al = fired_inline[i];
            impl_->run_mips_isr(machine_, s, al.callback_va,
                                static_cast<uint32_t>(al.id),
                                static_cast<uint32_t>(al.schedule_hb),
                                al.common_arg, al.gp);
        }
        for (const auto& al : fired_overflow) {
            impl_->run_mips_isr(machine_, s, al.callback_va,
                                static_cast<uint32_t>(al.id),
                                static_cast<uint32_t>(al.schedule_hb),
                                al.common_arg, al.gp);
        }
    }

    // 2. Dispatch pending enabled INTC causes (zero-malloc 16-slot stack snapshot + >16 heap fallback)
    uint32_t pending_intc = (impl_->intc_stat & impl_->intc_mask) & 0xFFFFu;
    while (pending_intc != 0u) {
        const uint32_t cause = static_cast<uint32_t>(__builtin_ctz(pending_intc));
        const uint32_t bit = 1u << cause;
        impl_->intc_stat &= ~bit;
        pending_intc &= ~bit;

        const auto& src = impl_->intc_handlers[cause];
        const size_t n = src.size();
        if (n == 0u) continue;
        if (n == 1u) {
            const IrqHandler h = src[0];
            impl_->run_mips_isr(machine_, s, h.func_va, cause, h.arg, 0, h.gp);
        } else if (n <= 16u) {
            IrqHandler snap[16];
            for (size_t i = 0; i < n; ++i) snap[i] = src[i];
            for (size_t i = 0; i < n; ++i) {
                impl_->run_mips_isr(machine_, s, snap[i].func_va, cause, snap[i].arg, 0, snap[i].gp);
            }
        } else {
            std::vector<IrqHandler> snap(src.begin(), src.end());
            for (const auto& h : snap) {
                impl_->run_mips_isr(machine_, s, h.func_va, cause, h.arg, 0, h.gp);
            }
        }
    }

    // 3. Dispatch pending DMAC channel handlers (zero-malloc 16-slot stack snapshot + >16 heap fallback)
    if (impl_->dmac_pending != 0u) {
        const uint32_t dmac_mask = machine_.dmac ? ((machine_.dmac->stat() >> 16) & 0x3FFu) : 0x3FFu;
        uint32_t pending_dmac = impl_->dmac_pending & dmac_mask;
        while (pending_dmac != 0u) {
            const uint32_t ch = static_cast<uint32_t>(__builtin_ctz(pending_dmac));
            const uint32_t bit = 1u << ch;
            impl_->dmac_pending &= ~bit;
            pending_dmac &= ~bit;

            const auto& src = impl_->dmac_handlers[ch];
            const size_t n = src.size();
            if (n == 0u) continue;
            if (n == 1u) {
                const IrqHandler h = src[0];
                impl_->run_mips_isr(machine_, s, h.func_va, ch, h.arg, 0, h.gp);
            } else if (n <= 16u) {
                IrqHandler snap[16];
                for (size_t i = 0; i < n; ++i) snap[i] = src[i];
                for (size_t i = 0; i < n; ++i) {
                    impl_->run_mips_isr(machine_, s, snap[i].func_va, ch, snap[i].arg, 0, snap[i].gp);
                }
            } else {
                std::vector<IrqHandler> snap(src.begin(), src.end());
                for (const auto& h : snap) {
                    impl_->run_mips_isr(machine_, s, h.func_va, ch, h.arg, 0, h.gp);
                }
            }
        }
    }

    impl_->update_irq_pending_flag(machine_);

    if (impl_->need_reschedule || impl_->cur_tid == 0) {
        impl_->do_schedule(s, false);
    }
}

bool Kernel::schedule(EeState& s) {
    return impl_->do_schedule(s, false);
}

uint32_t Kernel::read_timer_reg(uint32_t addr) {
    const uint32_t idx = (addr >> 11) & 3u;
    const uint32_t reg = addr & 0x30u;
    const HwTimer& t = impl_->timers[idx];
    switch (reg) {
        case 0x00: return t.count & 0xFFFFu;
        case 0x10: return t.mode;
        case 0x20: return t.comp & 0xFFFFu;
        case 0x30: return (idx < 2u) ? (t.hold & 0xFFFFu) : 0u;
        default:   return 0;
    }
}

void Kernel::write_timer_reg(uint32_t addr, uint32_t val) {
    const uint32_t idx = (addr >> 11) & 3u;
    const uint32_t reg = addr & 0x30u;
    HwTimer& t = impl_->timers[idx];
    switch (reg) {
        case 0x00:
            t.count = val & 0xFFFFu;
            t.frac_cyc = 0;
            break;
        case 0x10: {
            // Bits 10 (EQUF) and 11 (OVFF) are write-1-to-clear!
            const uint32_t w1c = val & 0x0C00u;
            t.mode = (t.mode & ~w1c & 0x0C00u) | (val & 0x03FFu);
            break;
        }
        case 0x20:
            t.comp = val & 0xFFFFu;
            break;
        case 0x30:
            if (idx < 2u) t.hold = val & 0xFFFFu;
            break;
        default:
            break;
    }
}

uint32_t Kernel::read_intc_reg(uint32_t addr) {
    if ((addr & 0x10u) == 0u) return impl_->intc_stat;
    return impl_->intc_mask;
}

void Kernel::write_intc_reg(uint32_t addr, uint32_t val) {
    if ((addr & 0x10u) == 0u) {
        // I_STAT: write-1-to-clear
        impl_->intc_stat &= ~val;
    } else {
        // I_MASK: write-1-to-toggle!
        impl_->intc_mask ^= val;
    }
    impl_->update_irq_pending_flag(machine_);
}

bool Kernel::all_threads_waiting() const {
    if (impl_->cur_tid > 0 && impl_->threads[static_cast<size_t>(impl_->cur_tid)].status == THS_RUN) {
        return false;
    }
    return impl_->pick_highest_ready() == 0;
}

bool Kernel::only_current_thread_ready() const {
    return impl_->pick_highest_ready() == 0;
}

uint64_t Kernel::cycles_until_next_event() const {
    uint64_t best = EE_CYCLES_PER_FRAME;

    // 1. Check active alarms
    for (const auto& al : impl_->alarms) {
        if (al.active) {
            const uint64_t rem = (al.target_cycle > impl_->total_ee_cycles)
                ? (al.target_cycle - impl_->total_ee_cycles) : 1ULL;
            if (rem < best) best = rem;
        }
    }

    // 2. Check enabled, unmasked EE hardware timers (T0..T3) so spin-wait fast-forward never skips a timer IRQ
    static constexpr uint64_t kDiv[3] = { 2ULL, 32ULL, 512ULL };
    for (uint32_t i = 0; i < 4u; ++i) {
        const HwTimer& t = impl_->timers[i];
        if ((t.mode & 0x80u) == 0u) continue; // CUE = 0 (stopped)
        const bool cmpe = (t.mode & 0x100u) != 0u;
        const bool ovfe = (t.mode & 0x200u) != 0u;
        if (!cmpe && !ovfe) continue;
        if ((impl_->intc_mask & (1u << (IntcCause::TIM0 + i))) == 0u) continue;

        const uint32_t cur = t.count & 0xFFFFu;
        uint64_t ticks_needed = UINT64_MAX;
        if (cmpe) {
            const uint32_t comp = t.comp & 0xFFFFu;
            const uint64_t d = (comp > cur) ? static_cast<uint64_t>(comp - cur)
                                            : (0x10000ULL - static_cast<uint64_t>(cur) + static_cast<uint64_t>(comp));
            if (d < ticks_needed) ticks_needed = d;
        }
        if (ovfe) {
            const uint64_t d = 0x10000ULL - static_cast<uint64_t>(cur);
            if (d < ticks_needed) ticks_needed = d;
        }
        if (ticks_needed == 0 || ticks_needed == UINT64_MAX) continue;

        const uint32_t clks = t.mode & 3u;
        uint64_t cyc = 0;
        if (clks == 3u) {
            const uint64_t to_first_hb = (impl_->hblank_accum < EE_CYCLES_PER_HBLANK)
                ? (EE_CYCLES_PER_HBLANK - impl_->hblank_accum) : 1ULL;
            cyc = to_first_hb + (ticks_needed - 1ULL) * EE_CYCLES_PER_HBLANK;
        } else {
            const uint64_t div = kDiv[clks];
            const uint64_t to_first = (t.frac_cyc < div) ? (div - t.frac_cyc) : 1ULL;
            cyc = to_first + (ticks_needed - 1ULL) * div;
        }
        if (cyc < best) best = cyc;
    }

    return best;
}

uint64_t Kernel::vblank_count() const {
    return impl_->vblank_cnt;
}

int32_t Kernel::current_thread_id() const {
    return impl_->cur_tid;
}

uint32_t Kernel::gs_imr() const {
    return impl_->gs_imr;
}

void Kernel::set_gs_imr(uint32_t imr) {
    impl_->gs_imr = imr;
}

void Kernel::save_state(StateWriter& w) const {
    static_assert(std::is_trivially_copyable_v<SavedCpuContext>, "SavedCpuContext must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<EeThread>, "EeThread must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<IrqHandler>, "IrqHandler must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<EeAlarm>, "EeAlarm must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<HwTimer>, "HwTimer must be trivially copyable");

    constexpr uint32_t kKernelStateVer = 1u;
    w.write_u32(kKernelStateVer);

    // 1. Active threads (sparse by slot index)
    uint32_t used_threads = 0;
    for (const auto& th : impl_->threads) {
        if (th.used) ++used_threads;
    }
    w.write_u32(used_threads);
    for (uint32_t i = 0; i < kMaxThreads; ++i) {
        if (!impl_->threads[i].used) continue;
        w.write_u32(i);
        w.write_pod(impl_->threads[i]);
    }

    // 2. Active semaphores (with wait_queue)
    uint32_t used_semas = 0;
    for (const auto& sm : impl_->semas) {
        if (sm.used) ++used_semas;
    }
    w.write_u32(used_semas);
    for (uint32_t i = 0; i < kMaxSemas; ++i) {
        const auto& sm = impl_->semas[i];
        if (!sm.used) continue;
        w.write_u32(i);
        w.write_i32(sm.id);
        w.write_i32(sm.count);
        w.write_i32(sm.init_count);
        w.write_i32(sm.max_count);
        w.write_u32(sm.attr);
        w.write_u32(sm.option);
        w.write_u32(static_cast<uint32_t>(sm.wait_queue.size()));
        for (int32_t tid : sm.wait_queue) {
            w.write_i32(tid);
        }
    }

    // 3. Ready queues (sparse by priority 0..127)
    uint32_t non_empty_rq = 0;
    for (const auto& q : impl_->ready_queues) {
        if (!q.empty()) ++non_empty_rq;
    }
    w.write_u32(non_empty_rq);
    for (uint32_t p = 0; p < 128u; ++p) {
        const auto& q = impl_->ready_queues[p];
        if (q.empty()) continue;
        w.write_u32(p);
        w.write_u32(static_cast<uint32_t>(q.size()));
        for (int32_t tid : q) {
            w.write_i32(tid);
        }
    }

    // 4. Scheduler, INTC/DMAC, clock & OSD scalars
    w.write_i32(impl_->cur_tid);
    w.write_i32(impl_->main_tid);
    w.write_u32(impl_->main_stack_base);
    w.write_u32(impl_->heap_end);
    w.write_bool(impl_->dispatch_enabled);
    w.write_bool(impl_->in_irq_context);
    w.write_bool(impl_->need_reschedule);

    w.write_u32(impl_->intc_stat);
    w.write_u32(impl_->intc_mask);
    w.write_u32(impl_->dmac_pending);
    w.write_i32(impl_->next_handler_id);

    auto write_handlers = [&](const std::vector<IrqHandler>& v) {
        w.write_u32(static_cast<uint32_t>(v.size()));
        for (const auto& h : v) w.write_pod(h);
    };
    for (const auto& v : impl_->intc_handlers) write_handlers(v);
    for (const auto& v : impl_->dmac_handlers) write_handlers(v);
    write_handlers(impl_->sbus_handlers);

    // 5. Alarms & Hardware Timers (T0..T3)
    w.write_u32(static_cast<uint32_t>(impl_->alarms.size()));
    for (const auto& al : impl_->alarms) w.write_pod(al);
    w.write_i32(impl_->next_alarm_id);
    w.write_u64(impl_->total_ee_cycles);
    w.write_u64(impl_->hblank_accum);
    w.write_u64(impl_->vblank_cnt);
    for (const auto& t : impl_->timers) w.write_pod(t);

    // 6. GS / VSync / OSD & custom syscall table
    w.write_u32(impl_->gs_imr);
    w.write_u32(impl_->vsync_ptr1);
    w.write_u32(impl_->vsync_ptr2);
    w.write_u32(impl_->osd_config);
    w.write_bytes(impl_->custom_syscalls.data(), impl_->custom_syscalls.size() * sizeof(uint32_t));
}

bool Kernel::load_state(StateReader& r) {
    constexpr uint32_t kKernelStateVer = 1u;
    constexpr uint32_t kMaxSavedHandlers = 4096u;
    constexpr uint32_t kMaxSavedAlarms   = 4096u;

    const uint32_t ver = r.read_u32();
    if (!r.ok() || ver != kKernelStateVer) return false;

    auto next = std::make_unique<Impl>();

    // 1. Active threads
    const uint32_t used_threads = r.read_u32();
    if (!r.ok() || used_threads > kMaxThreads) return false;
    for (uint32_t k = 0; k < used_threads; ++k) {
        const uint32_t idx = r.read_u32();
        if (!r.ok() || idx >= kMaxThreads) return false;
        EeThread th{};
        if (!r.read_pod(th)) return false;
        th.used = true;
        th.id = static_cast<int32_t>(idx);
        th.ctx.gpr[0] = QWord::zero();
        next->threads[idx] = th;
    }

    // 2. Active semaphores
    const uint32_t used_semas = r.read_u32();
    if (!r.ok() || used_semas > kMaxSemas) return false;
    for (uint32_t k = 0; k < used_semas; ++k) {
        const uint32_t idx = r.read_u32();
        if (!r.ok() || idx >= kMaxSemas) return false;
        EeSema& sm = next->semas[idx];
        sm.used       = true;
        sm.id         = r.read_i32();
        sm.count      = r.read_i32();
        sm.init_count = r.read_i32();
        sm.max_count  = r.read_i32();
        sm.attr       = r.read_u32();
        sm.option     = r.read_u32();
        const uint32_t wq_n = r.read_u32();
        if (!r.ok() || wq_n > kMaxThreads) return false;
        for (uint32_t j = 0; j < wq_n; ++j) {
            const int32_t tid = r.read_i32();
            if (!r.ok() || tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads)) return false;
            sm.wait_queue.push_back(tid);
        }
    }

    // 3. Ready queues
    const uint32_t non_empty_rq = r.read_u32();
    if (!r.ok() || non_empty_rq > 128u) return false;
    for (uint32_t k = 0; k < non_empty_rq; ++k) {
        const uint32_t p = r.read_u32();
        const uint32_t qn = r.read_u32();
        if (!r.ok() || p >= 128u || qn > kMaxThreads) return false;
        for (uint32_t j = 0; j < qn; ++j) {
            const int32_t tid = r.read_i32();
            if (!r.ok() || tid <= 0 || tid >= static_cast<int32_t>(kMaxThreads)) return false;
            next->ready_queues[p].push_back(tid);
        }
    }

    // 4. Scheduler, INTC/DMAC, clock & OSD scalars
    next->cur_tid          = r.read_i32();
    next->main_tid         = r.read_i32();
    next->main_stack_base  = r.read_u32();
    next->heap_end         = r.read_u32();
    next->dispatch_enabled = r.read_bool();
    next->in_irq_context   = r.read_bool();
    next->need_reschedule  = r.read_bool();
    if (!r.ok() ||
        next->cur_tid < 0 || next->cur_tid >= static_cast<int32_t>(kMaxThreads) ||
        next->main_tid < 0 || next->main_tid >= static_cast<int32_t>(kMaxThreads)) {
        return false;
    }

    next->intc_stat       = r.read_u32();
    next->intc_mask       = r.read_u32();
    next->dmac_pending    = r.read_u32();
    next->next_handler_id = r.read_i32();

    auto read_handlers = [&](std::vector<IrqHandler>& v) -> bool {
        const uint32_t n = r.read_u32();
        if (!r.ok() || n > kMaxSavedHandlers) return false;
        v.resize(n);
        for (uint32_t i = 0; i < n; ++i) {
            if (!r.read_pod(v[i])) return false;
        }
        return true;
    };
    for (auto& v : next->intc_handlers) {
        if (!read_handlers(v)) return false;
    }
    for (auto& v : next->dmac_handlers) {
        if (!read_handlers(v)) return false;
    }
    if (!read_handlers(next->sbus_handlers)) return false;

    // 5. Alarms & Hardware Timers
    const uint32_t num_alarms = r.read_u32();
    if (!r.ok() || num_alarms > kMaxSavedAlarms) return false;
    next->alarms.resize(num_alarms);
    for (uint32_t i = 0; i < num_alarms; ++i) {
        if (!r.read_pod(next->alarms[i])) return false;
    }
    next->next_alarm_id   = r.read_i32();
    next->total_ee_cycles = r.read_u64();
    next->hblank_accum    = r.read_u64();
    next->vblank_cnt      = r.read_u64();
    for (auto& t : next->timers) {
        if (!r.read_pod(t)) return false;
    }

    // 6. GS / VSync / OSD & custom syscall table
    next->gs_imr     = r.read_u32();
    next->vsync_ptr1 = r.read_u32();
    next->vsync_ptr2 = r.read_u32();
    next->osd_config = r.read_u32();
    if (!r.read_bytes(next->custom_syscalls.data(), next->custom_syscalls.size() * sizeof(uint32_t))) {
        return false;
    }
    if (!r.ok()) return false;

    impl_ = std::move(next);
    impl_->update_irq_pending_flag(machine_);
    return true;
}

} // namespace cod3
