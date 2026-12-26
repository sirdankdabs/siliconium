#include "cod3/dmac_vif_gif.hpp"
#include "cod3/gs.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/memory.hpp"
#include "cod3/savestate.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <cstring>
#include <vector>

namespace cod3 {

namespace {

// RAII VU FPCR batching across entire VIF1 DMA Source Chains in MTGS mode:
// eliminates 2x serializing MSR FPCR per tag/MSCNT (~6,000/frame -> 2/chain!)
// while staying a no-op when mtgs_ring == nullptr (--no-mtgs synchronous Gs RN parity).
struct ScopedDmaVuFpcr {
    uint64_t saved_fpcr = 0;
    bool     changed    = false;

    explicit ScopedDmaVuFpcr(bool enable) noexcept {
#if defined(__aarch64__)
        if (enable) {
            uint64_t cur = 0;
            asm volatile("mrs %0, fpcr" : "=r"(cur) : : "memory");
            const uint64_t target = cur | 0x01C00000ULL; // FZ=1, RMode=RZ
            if (target != cur) {
                saved_fpcr = cur;
                asm volatile("msr fpcr, %0" : : "r"(target) : "memory");
                changed = true;
            }
        }
#else
        (void)enable;
#endif
    }

    ~ScopedDmaVuFpcr() noexcept {
#if defined(__aarch64__)
        if (changed) {
            asm volatile("msr fpcr, %0" : : "r"(saved_fpcr) : "memory");
        }
#endif
    }

    ScopedDmaVuFpcr(const ScopedDmaVuFpcr&) = delete;
    ScopedDmaVuFpcr& operator=(const ScopedDmaVuFpcr&) = delete;
};

inline constexpr uint32_t kChcrDir      = 1u << 0;
inline constexpr uint32_t kChcrAspShift = 4u;
inline constexpr uint32_t kChcrAspMask = 3u << 4;
inline constexpr uint32_t kChcrTte = 1u << 6;
inline constexpr uint32_t kChcrTie = 1u << 7;
inline constexpr uint32_t kChcrStr = 1u << 8;

inline uint32_t chcr_mod(uint32_t chcr) noexcept { return (chcr >> 2) & 3u; }
inline uint32_t chcr_asp(uint32_t chcr) noexcept { return (chcr >> 4) & 3u; }
inline void set_chcr_asp(uint32_t& chcr, uint32_t asp) noexcept {
    chcr = (chcr & ~kChcrAspMask) | ((asp & 3u) << kChcrAspShift);
}

inline int channel_index_from_addr(uint32_t addr) noexcept {
    const uint32_t base = addr & 0xFFFFFF00u;
    switch (base) {
        case 0x10008000u: return static_cast<int>(DmaChannelId::VIF0);
        case 0x10009000u: return static_cast<int>(DmaChannelId::VIF1);
        case 0x1000A000u: return static_cast<int>(DmaChannelId::GIF);
        case 0x1000B000u: return static_cast<int>(DmaChannelId::FROM_IPU);
        case 0x1000B400u: return static_cast<int>(DmaChannelId::TO_IPU);
        case 0x1000C000u: return static_cast<int>(DmaChannelId::SIF0);
        case 0x1000C400u: return static_cast<int>(DmaChannelId::SIF1);
        case 0x1000C800u: return static_cast<int>(DmaChannelId::SIF2);
        case 0x1000D000u: return static_cast<int>(DmaChannelId::FROM_SPR);
        case 0x1000D400u: return static_cast<int>(DmaChannelId::TO_SPR);
        default:          return -1;
    }
}

inline bool is_spr_dma_addr(uint32_t addr) noexcept {
    return (addr & 0x80000000u) != 0u || Memory::is_scratchpad_va(addr);
}

inline uint32_t mask_dma_addr(uint32_t addr, bool spr) noexcept {
    if (spr) {
        return (addr & 0x3FF0u) | 0x80000000u;
    }
    return addr & 0x01FFFFF0u;
}

inline uint8_t* resolve_dma_ptr(Memory& mem, uint32_t addr) noexcept {
    const bool spr = is_spr_dma_addr(addr);
    return mem.dma_ptr(addr & (spr ? 0x3FF0u : 0x01FFFFF0u), spr);
}

inline uint32_t max_qwc_before_wrap(uint32_t addr) noexcept {
    const bool spr = is_spr_dma_addr(addr);
    const uint32_t limit = spr ? EE_SCRATCHPAD_SIZE : EE_RAM_SIZE;
    const uint32_t off   = addr & (spr ? 0x3FF0u : 0x01FFFFF0u);
    return (limit - off) >> 4;
}

} // namespace

Dmac::Dmac(Machine& m) : machine_(m) {
    reset();
}

void Dmac::reset() {
    for (auto& c : ch_) {
        c = DmaChannel{};
    }
    // Post-BIOS PS2 state has DMAE=1 enabled
    d_ctrl_           = 1u;
    d_stat_           = 0u;
    d_pcr_            = 0u;
    d_sqwc_           = 0u;
    d_rbsr_           = 0u;
    d_rbor_           = 0u;
    d_stadr_          = 0u;
    d_enable_         = 0u;
    to_ipu_chain_end_ = false;
    in_to_ipu_        = false;
}

bool Dmac::has_irq() const noexcept {
    const uint32_t cis = d_stat_ & 0x0000FFFFu;
    const uint32_t cim = (d_stat_ >> 16) & 0x0000FFFFu;
    return (cis & cim) != 0u;
}

bool Dmac::is_channel_active(DmaChannelId ch) const noexcept {
    const size_t idx = static_cast<size_t>(ch);
    if (idx >= static_cast<size_t>(DmaChannelId::COUNT)) return false;
    return (ch_[idx].chcr & kChcrStr) != 0u;
}

bool Dmac::has_active_channel() const noexcept {
    for (size_t i = 0; i < static_cast<size_t>(DmaChannelId::COUNT); ++i) {
        if ((ch_[i].chcr & kChcrStr) == 0u) continue;
        if (i == static_cast<size_t>(DmaChannelId::SIF0)) {
            // SIF0 (CH5) is normally kept armed (STR=1) waiting for async IOP packets;
            // only count it as actively running if mid-payload or IOP has queued data.
            if (ch_[i].qwc == 0u && (!machine_.iop || !machine_.iop->has_sif0_data())) {
                continue;
            }
        }
        return true;
    }
    return false;
}

uint32_t Dmac::read_reg(uint32_t addr) {
    if (addr == 0x1000F520u || addr == 0x1000F590u) {
        return d_enable_;
    }
    if (addr >= 0x1000E000u && addr < 0x1000E070u) {
        switch (addr & 0xFFu) {
            case 0x00u: return d_ctrl_;
            case 0x10u: return d_stat_;
            case 0x20u: return d_pcr_;
            case 0x30u: return d_sqwc_;
            case 0x40u: return d_rbsr_;
            case 0x50u: return d_rbor_;
            case 0x60u: return d_stadr_;
            default:    return 0u;
        }
    }
    const int idx = channel_index_from_addr(addr);
    if (idx >= 0) {
        const DmaChannel& c = ch_[idx];
        switch (addr & 0xFFu) {
            case 0x00u: return c.chcr;
            case 0x10u: return c.madr;
            case 0x20u: return c.qwc;
            case 0x30u: return c.tadr;
            case 0x40u: return c.asr0;
            case 0x50u: return c.asr1;
            case 0x80u: return c.sadr;
            default:    return 0u;
        }
    }
    return 0u;
}

void Dmac::write_reg(uint32_t addr, uint32_t val) {
    if (addr == 0x1000F590u) {
        const bool was_disabled = (d_enable_ & 0x10000u) != 0u;
        d_enable_ = val;
        if (was_disabled && ((d_enable_ & 0x10000u) == 0u)) {
            poll_stall();
        }
        return;
    }
    if (addr >= 0x1000E000u && addr < 0x1000E070u) {
        switch (addr & 0xFFu) {
            case 0x00u: {
                const bool was_en = (d_ctrl_ & 1u) != 0u;
                d_ctrl_ = val;
                if (!was_en && (d_ctrl_ & 1u)) {
                    poll_stall();
                }
                break;
            }
            case 0x10u: {
                // PS2 D_STAT: lower 16 bits are W1C (clear status), upper 16 bits are W1T (toggle mask)!
                const uint32_t clear_bits  = val & 0x0000FFFFu;
                const uint32_t toggle_bits = val & 0xFFFF0000u;
                d_stat_ = (d_stat_ & ~clear_bits) ^ toggle_bits;
                if (has_irq() && machine_.kernel) {
                    const uint32_t active_irqs = (d_stat_ & 0x3FFu) & ((d_stat_ >> 16) & 0x3FFu);
                    for (uint32_t i = 0; i < 10u; ++i) {
                        if (active_irqs & (1u << i)) {
                            machine_.kernel->raise_dmac(i);
                        }
                    }
                }
                break;
            }
            case 0x20u: d_pcr_  = val; break;
            case 0x30u: d_sqwc_ = val; break;
            case 0x40u: d_rbsr_ = val & 0x01FFFFF0u; break;
            case 0x50u: d_rbor_ = val & 0x01FFFFF0u; break;
            case 0x60u:
                d_stadr_ = val & 0x01FFFFF0u;
                poll_stall();
                break;
            default: break;
        }
        return;
    }

    const int idx = channel_index_from_addr(addr);
    if (idx < 0) return;

    DmaChannel& c = ch_[idx];
    switch (addr & 0xFFu) {
        case 0x00u: {
            c.chcr = val;
            if (idx == static_cast<int>(DmaChannelId::TO_IPU) && (c.chcr & kChcrStr) == 0u) {
                to_ipu_chain_end_ = false;
            }
            if (c.chcr & kChcrStr) {
                run_channel(static_cast<DmaChannelId>(idx));
            }
            break;
        }
        case 0x10u: c.madr = val & 0x81FFFFF0u; break;
        case 0x20u: c.qwc  = val & 0x0000FFFFu; break;
        case 0x30u: c.tadr = val & 0x81FFFFF0u; break;
        case 0x40u: c.asr0 = val & 0x81FFFFF0u; break;
        case 0x50u: c.asr1 = val & 0x81FFFFF0u; break;
        case 0x80u: c.sadr = val & 0x00003FF0u; break;
        default: break;
    }
}

void Dmac::poll_stall() {
    if ((d_ctrl_ & 1u) == 0u || (d_enable_ & 0x10000u) != 0u) return;
    for (uint32_t i = 0; i < static_cast<uint32_t>(DmaChannelId::COUNT); ++i) {
        if (ch_[i].chcr & kChcrStr) {
            run_channel(static_cast<DmaChannelId>(i));
        }
    }
}

void Dmac::kick_sif0() {
    if (is_channel_active(DmaChannelId::SIF0)) {
        run_channel(DmaChannelId::SIF0);
    }
}

void Dmac::kick_from_ipu() {
    if (is_channel_active(DmaChannelId::FROM_IPU)) {
        run_channel(DmaChannelId::FROM_IPU);
    }
}

void Dmac::kick_to_ipu() {
    if (!in_to_ipu_ && is_channel_active(DmaChannelId::TO_IPU)) {
        run_channel(DmaChannelId::TO_IPU);
    }
}

void Dmac::run_channel(DmaChannelId ch_id) {
    const uint32_t idx = static_cast<uint32_t>(ch_id);
    if (idx >= static_cast<uint32_t>(DmaChannelId::COUNT)) return;
    if ((d_ctrl_ & 1u) == 0u || (d_enable_ & 0x10000u) != 0u) return;
    if (!machine_.mem) return;

    DmaChannel& ch = ch_[idx];
    if ((ch.chcr & kChcrStr) == 0u) return;

    // When MTVU is active, VIF1/VU1 runs on the MTVU thread so EE does NOT need MSR FPCR.
    const bool batch_vif1_fpcr =
        (machine_.mtvu_sync_fn == nullptr) &&
        (ch_id == DmaChannelId::VIF1) && ((ch.chcr & kChcrDir) != 0u) &&
        (machine_.vu1_state != nullptr) && (machine_.vu1_state->mtgs_ring != nullptr) &&
        (machine_.vu_jit != nullptr) && machine_.vu_jit->is_enabled();
    ScopedDmaVuFpcr dma_vu_fpcr(batch_vif1_fpcr);

    Memory& mem = *machine_.mem;
    const uint32_t mod = chcr_mod(ch.chcr);

    // Check MFIFO ring-buffer enable for VIF1 (MFD=2) or GIF (MFD=3)
    const uint32_t mfd = (d_ctrl_ >> 2) & 3u;
    const bool use_mfifo = (d_rbsr_ != 0u) &&
                           ((mfd == 2u && ch_id == DmaChannelId::VIF1) ||
                            (mfd == 3u && ch_id == DmaChannelId::GIF));

    auto wrap_mfifo = [&](uint32_t addr) noexcept -> uint32_t {
        if (!use_mfifo || is_spr_dma_addr(addr)) return addr;
        return (d_rbor_ | (addr & d_rbsr_)) & 0x01FFFFF0u;
    };

    // Stall Drain (STD) channel check
    const uint32_t std_mode = (d_ctrl_ >> 6) & 3u;
    const bool is_std_channel = (std_mode == 1u && ch_id == DmaChannelId::VIF1) ||
                                (std_mode == 2u && ch_id == DmaChannelId::GIF)  ||
                                (std_mode == 3u && ch_id == DmaChannelId::SIF1);

    // Stall Source (STS) channel check
    const uint32_t sts_mode = (d_ctrl_ >> 4) & 3u;
    const bool is_sts_channel = (sts_mode == 1u && ch_id == DmaChannelId::SIF0)     ||
                                (sts_mode == 2u && ch_id == DmaChannelId::FROM_SPR) ||
                                (sts_mode == 3u && ch_id == DmaChannelId::FROM_IPU);

    auto finish_channel = [&]() {
        ch.chcr &= ~kChcrStr;
        if (is_sts_channel) {
            d_stadr_ = ch.madr & 0x01FFFFF0u;
        }
        d_stat_ |= (1u << idx);
        if ((d_stat_ & (1u << (16u + idx))) && machine_.kernel) {
            machine_.kernel->raise_dmac(idx);
        }
        if (is_sts_channel) {
            // Wake any channel stalled on STADR
            if (std_mode == 1u && is_channel_active(DmaChannelId::VIF1)) run_channel(DmaChannelId::VIF1);
            if (std_mode == 2u && is_channel_active(DmaChannelId::GIF))  run_channel(DmaChannelId::GIF);
            if (std_mode == 3u && is_channel_active(DmaChannelId::SIF1)) run_channel(DmaChannelId::SIF1);
        }
    };

    // GIF PATH3 mask backpressure: pause CH2 if GIF PATH3 is masked
    if (ch_id == DmaChannelId::GIF && machine_.gif && machine_.gif->path3_masked()) {
        return;
    }

    // ------------------------------------------------------------------------
    // Special Channel: CH5 SIF0 (IOP -> EE RAM, Destination Chain or Normal)
    // ------------------------------------------------------------------------
    if (ch_id == DmaChannelId::SIF0) {
        if (!machine_.iop) {
            finish_channel();
            return;
        }
        if (mod == 0u) {
            // Normal mode: pull QWC*16 raw bytes into MADR
            if (ch.qwc == 0u) {
                finish_channel();
                return;
            }
            while (ch.qwc > 0u && machine_.iop->has_sif0_data()) {
                const uint32_t chunk = std::min<uint32_t>(ch.qwc, max_qwc_before_wrap(ch.madr));
                uint8_t* dst = resolve_dma_ptr(mem, ch.madr);
                const size_t got = machine_.iop->pull_sif0_dma(dst, static_cast<size_t>(chunk) * 16u);
                if (got == 0) return; // Wait for more IOP data
                const uint32_t got_qwc = static_cast<uint32_t>(got / 16u);
                if (!is_spr_dma_addr(ch.madr)) {
                    mem.invalidate_code_range(ch.madr & EE_RAM_MASK, got_qwc * 16u);
                }
                ch.madr = mask_dma_addr(ch.madr + got_qwc * 16u, is_spr_dma_addr(ch.madr));
                ch.qwc -= got_qwc;
            }
            if (ch.qwc == 0u) finish_channel();
            return;
        }

        // Destination Chain mode (MOD=1): pull 16-byte DMAtag + QWC*16 payload from IOP
        uint32_t tag_guard = 0;
        while (tag_guard++ < 65536u) {
            // Drain any remaining QWC from a previously stalled tag (CHCR[31:28] preserves IRQ & ID!)
            if (ch.qwc > 0u) {
                while (ch.qwc > 0u) {
                    if (!machine_.iop->has_sif0_data()) return;
                    const uint32_t chunk = std::min<uint32_t>(ch.qwc, max_qwc_before_wrap(ch.madr));
                    uint8_t* dst = resolve_dma_ptr(mem, ch.madr);
                    const size_t got = machine_.iop->pull_sif0_dma(dst, static_cast<size_t>(chunk) * 16u);
                    if (got == 0) return;
                    const uint32_t got_qwc = static_cast<uint32_t>(got / 16u);
                    if (!is_spr_dma_addr(ch.madr)) {
                        mem.invalidate_code_range(ch.madr & EE_RAM_MASK, got_qwc * 16u);
                    }
                    ch.madr = mask_dma_addr(ch.madr + got_qwc * 16u, is_spr_dma_addr(ch.madr));
                    ch.qwc -= got_qwc;
                }
                const uint32_t prev_id  = (ch.chcr >> 28) & 7u;
                const bool     prev_irq = (ch.chcr & 0x80000000u) != 0u;
                if (prev_id == 0u && is_sts_channel) { // CNTS updates STADR
                    d_stadr_ = ch.madr & 0x01FFFFF0u;
                }
                if (prev_id == 7u || ((ch.chcr & kChcrTie) && prev_irq)) {
                    finish_channel();
                    return;
                }
            }

            if (!machine_.iop->has_sif0_data()) return;

            uint8_t tag_bytes[16] = {};
            if (machine_.iop->pull_sif0_dma(tag_bytes, 16u) < 16u) return;

            uint32_t tag_lo = 0, tag_hi = 0;
            std::memcpy(&tag_lo, tag_bytes + 0, 4);
            std::memcpy(&tag_hi, tag_bytes + 4, 4);

            const uint32_t qwc = tag_lo & 0xFFFFu;
            const uint32_t id  = (tag_lo >> 28) & 7u;
            const bool     irq = (tag_lo & 0x80000000u) != 0u;
            ch.chcr = (ch.chcr & 0x0000FFFFu) | (tag_lo & 0xFFFF0000u);
            ch.madr = tag_hi & 0x81FFFFF0u;
            ch.qwc  = qwc;

            // Pull payload for this tag
            while (ch.qwc > 0u) {
                if (!machine_.iop->has_sif0_data()) return;
                const uint32_t chunk = std::min<uint32_t>(ch.qwc, max_qwc_before_wrap(ch.madr));
                uint8_t* dst = resolve_dma_ptr(mem, ch.madr);
                const size_t got = machine_.iop->pull_sif0_dma(dst, static_cast<size_t>(chunk) * 16u);
                if (got == 0) return;
                const uint32_t got_qwc = static_cast<uint32_t>(got / 16u);
                if (!is_spr_dma_addr(ch.madr)) {
                    mem.invalidate_code_range(ch.madr & EE_RAM_MASK, got_qwc * 16u);
                }
                ch.madr = mask_dma_addr(ch.madr + got_qwc * 16u, is_spr_dma_addr(ch.madr));
                ch.qwc -= got_qwc;
            }

            if (id == 0u && is_sts_channel) { // CNTS updates STADR
                d_stadr_ = ch.madr & 0x01FFFFF0u;
            }
            if (id == 7u || ((ch.chcr & kChcrTie) && irq)) {
                finish_channel();
                return;
            }
        }
        return;
    }

    // ------------------------------------------------------------------------
    // Special Channel: CH3 FROM_IPU (IPU -> EE RAM)
    // ------------------------------------------------------------------------
    if (ch_id == DmaChannelId::FROM_IPU) {
        if (!machine_.ipu) {
            finish_channel();
            return;
        }
        while (ch.qwc > 0u && machine_.ipu->out_fifo_qwc() > 0) {
            const uint32_t chunk = std::min<uint32_t>(ch.qwc, max_qwc_before_wrap(ch.madr));
            uint8_t* dst = resolve_dma_ptr(mem, ch.madr);
            const size_t got_qwc = machine_.ipu->read_out_fifo(dst, chunk);
            if (got_qwc == 0) return;
            if (!is_spr_dma_addr(ch.madr)) {
                mem.invalidate_code_range(ch.madr & EE_RAM_MASK, static_cast<uint32_t>(got_qwc * 16u));
            }
            ch.madr = mask_dma_addr(ch.madr + static_cast<uint32_t>(got_qwc * 16u), is_spr_dma_addr(ch.madr));
            ch.qwc -= static_cast<uint32_t>(got_qwc);
        }
        if (ch.qwc == 0u) {
            finish_channel();
        }
        return;
    }

    // ------------------------------------------------------------------------
    // Special Channel: CH4 TO_IPU (EE RAM -> IPU IN FIFO, Hardware-Throttled!)
    //   Enforces exact IPU 10-qword FIFO backpressure so sceIpuStopDMA /
    //   sceIpuRestartDMA observe accurate MADR / QWC / (FP + IFC).
    // ------------------------------------------------------------------------
    if (ch_id == DmaChannelId::TO_IPU) {
        if (in_to_ipu_) return;
        if (!machine_.ipu) {
            to_ipu_chain_end_ = false;
            finish_channel();
            return;
        }

        struct ScopedToIpuGuard {
            bool& flag;
            explicit ScopedToIpuGuard(bool& f) noexcept : flag(f) { flag = true; }
            ~ScopedToIpuGuard() noexcept { flag = false; }
        } guard(in_to_ipu_);

        // Release in_to_ipu_ BEFORE finish_channel() so a synchronous D4 ISR that immediately
        // re-arms D4_MADR/D4_QWC/D4_CHCR=0x101 for the next chunk runs cleanly without stalling!
        auto finish_to_ipu = [&]() {
            to_ipu_chain_end_ = false;
            in_to_ipu_        = false;
            finish_channel();
        };

        auto push_qwc_throttled = [&]() -> bool {
            while (ch.qwc > 0u) {
                if ((ch.chcr & kChcrStr) == 0u || (d_ctrl_ & 1u) == 0u || (d_enable_ & 0x10000u) != 0u) {
                    return false;
                }
                const size_t free_qwc = machine_.ipu->in_fifo_free_qwc();
                if (free_qwc == 0u) {
                    return false; // Stall keeping STR=1, MADR, QWC intact
                }
                const uint32_t avail = max_qwc_before_wrap(ch.madr);
                const uint32_t chunk = static_cast<uint32_t>(
                    std::min<size_t>({static_cast<size_t>(ch.qwc), free_qwc, static_cast<size_t>(avail)}));
                if (chunk == 0u) return false;

                const uint8_t* src = resolve_dma_ptr(mem, ch.madr);
                const bool spr     = is_spr_dma_addr(ch.madr);
                // Update MADR and QWC BEFORE calling write_in_fifo so re-entrant/IPU observers see exact DMA state
                ch.madr = mask_dma_addr(ch.madr + chunk * 16u, spr);
                ch.qwc -= chunk;

                machine_.ipu->write_in_fifo(src, chunk);
            }
            return true;
        };

        if (mod == 0u) {
            // Normal mode
            if (!push_qwc_throttled()) return;
            finish_to_ipu();
            return;
        }

        // Source Chain mode (MOD == 1)
        if (ch.qwc > 0u) {
            if (!push_qwc_throttled()) return;
            if (to_ipu_chain_end_) {
                finish_to_ipu();
                return;
            }
        }

        const bool tie = (ch.chcr & kChcrTie) != 0u;
        uint32_t tag_guard = 0;
        while (tag_guard++ < 131072u) {
            if ((ch.chcr & kChcrStr) == 0u || (d_ctrl_ & 1u) == 0u || (d_enable_ & 0x10000u) != 0u) {
                return;
            }
            if (to_ipu_chain_end_) {
                finish_to_ipu();
                return;
            }

            const uint32_t tag_addr = ch.tadr;
            const uint8_t* tag_ptr  = resolve_dma_ptr(mem, tag_addr);
            uint32_t tag_lo = 0u, tag_hi = 0u;
            std::memcpy(&tag_lo, tag_ptr + 0, 4);
            std::memcpy(&tag_hi, tag_ptr + 4, 4);

            const uint32_t qwc  = tag_lo & 0xFFFFu;
            const uint32_t id   = (tag_lo >> 28) & 7u;
            const bool     irq  = (tag_lo & 0x80000000u) != 0u;
            const uint32_t addr = tag_hi & 0x81FFFFF0u;

            // Hardware DREQ stall: if next tag has payload qwords and IPU FIFO is full, wait before consuming tag
            if (qwc > 0u && machine_.ipu->in_fifo_free_qwc() == 0u) {
                return;
            }

            ch.chcr = (ch.chcr & 0x0000FFFFu) | (tag_lo & 0xFFFF0000u);
            ch.qwc  = qwc;

            const bool tag_spr        = is_spr_dma_addr(tag_addr);
            const uint32_t next_after = mask_dma_addr(tag_addr + 16u, tag_spr);
            bool end_chain = false;

            switch (id) {
                case 0u: // REFE
                    ch.madr   = addr;
                    ch.tadr   = next_after;
                    end_chain = true;
                    break;
                case 1u: // CNT
                    ch.madr = next_after;
                    ch.tadr = mask_dma_addr(next_after + qwc * 16u, tag_spr);
                    break;
                case 2u: // NEXT
                    ch.madr = next_after;
                    ch.tadr = addr;
                    break;
                case 3u: // REF
                case 4u: // REFS
                    ch.madr = addr;
                    ch.tadr = next_after;
                    break;
                case 5u: { // CALL
                    ch.madr = next_after;
                    const uint32_t ret_addr = mask_dma_addr(next_after + qwc * 16u, tag_spr);
                    const uint32_t asp = chcr_asp(ch.chcr);
                    if (asp == 0u) {
                        ch.asr0 = ret_addr;
                        set_chcr_asp(ch.chcr, 1u);
                    } else if (asp == 1u) {
                        ch.asr1 = ret_addr;
                        set_chcr_asp(ch.chcr, 2u);
                    }
                    ch.tadr = addr;
                    break;
                }
                case 6u: { // RET
                    ch.madr = next_after;
                    const uint32_t asp = chcr_asp(ch.chcr);
                    if (asp == 2u) {
                        ch.tadr = ch.asr1;
                        set_chcr_asp(ch.chcr, 1u);
                    } else if (asp == 1u) {
                        ch.tadr = ch.asr0;
                        set_chcr_asp(ch.chcr, 0u);
                    } else {
                        end_chain = true;
                    }
                    break;
                }
                case 7u: // END
                default:
                    ch.madr   = next_after;
                    ch.tadr   = next_after;
                    end_chain = true;
                    break;
            }

            to_ipu_chain_end_ = end_chain || (tie && irq);

            if (ch.qwc > 0u) {
                if (!push_qwc_throttled()) return; // Keep STR=1 and to_ipu_chain_end_ intact
            }

            if (to_ipu_chain_end_) {
                finish_to_ipu();
                return;
            }
        }

        finish_to_ipu();
        return;
    }

    // ------------------------------------------------------------------------
    // Special Channel: CH1 VIF1 DIR=0 (GS LOCAL->HOST readback -> EE RAM)
    // ------------------------------------------------------------------------
    if (ch_id == DmaChannelId::VIF1 && (ch.chcr & kChcrDir) == 0u) {
        machine_.sync_mtvu();
        GsSink* sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);
        while (ch.qwc > 0u) {
            uint8_t* dst = resolve_dma_ptr(mem, ch.madr);
            uint64_t lo = sink ? sink->read_hwreg() : 0ULL;
            uint64_t hi = sink ? sink->read_hwreg() : 0ULL;
            std::memcpy(dst + 0, &lo, 8);
            std::memcpy(dst + 8, &hi, 8);
            if (!is_spr_dma_addr(ch.madr)) {
                mem.invalidate_code_range(ch.madr & EE_RAM_MASK, 16u);
            }
            ch.madr = mask_dma_addr(ch.madr + 16u, is_spr_dma_addr(ch.madr));
            ch.qwc--;
        }
        finish_channel();
        return;
    }

    // ------------------------------------------------------------------------
    // Special Channel: CH8 FROM_SPR (Scratchpad -> EE RAM)
    // ------------------------------------------------------------------------
    if (ch_id == DmaChannelId::FROM_SPR) {
        auto copy_spr_to_ram = [&](uint32_t qwc) {
            while (qwc > 0u) {
                const uint32_t spr_off = ch.sadr & 0x3FF0u;
                const uint32_t ram_off = ch.madr & 0x01FFFFF0u;
                const uint32_t s_avail = (EE_SCRATCHPAD_SIZE - spr_off) >> 4;
                const uint32_t r_avail = (EE_RAM_SIZE - ram_off) >> 4;
                const uint32_t n = std::min({qwc, s_avail, r_avail});
                std::memcpy(mem.ram() + ram_off, mem.scratchpad() + spr_off, n * 16u);
                mem.invalidate_code_range(ram_off, n * 16u);
                ch.sadr = (spr_off + n * 16u) & 0x3FF0u;
                ch.madr = (ram_off + n * 16u) & 0x01FFFFF0u;
                qwc -= n;
            }
        };

        if (mod == 0u) {
            copy_spr_to_ram(ch.qwc);
            ch.qwc = 0u;
        } else if (mod == 2u) {
            // Interleave mode: transfer TQWC, skip SQWC in EE RAM
            const uint32_t sqwc = d_sqwc_ & 0xFFu;
            const uint32_t tqwc = (d_sqwc_ >> 16) & 0xFFu;
            const uint32_t step = (tqwc == 0u) ? ch.qwc : tqwc;
            while (ch.qwc > 0u) {
                const uint32_t n = std::min(ch.qwc, step);
                copy_spr_to_ram(n);
                ch.qwc -= n;
                if (ch.qwc > 0u) {
                    ch.madr = (ch.madr + sqwc * 16u) & 0x01FFFFF0u;
                }
            }
        } else {
            // Destination Chain mode: tags read from Scratchpad (SADR)
            uint32_t guard = 0;
            while (guard++ < 65536u) {
                uint32_t tag_lo = 0, tag_hi = 0;
                const uint32_t spr_off = ch.sadr & 0x3FF0u;
                std::memcpy(&tag_lo, mem.scratchpad() + spr_off + 0, 4);
                std::memcpy(&tag_hi, mem.scratchpad() + spr_off + 4, 4);
                ch.sadr = (spr_off + 16u) & 0x3FF0u;

                const uint32_t qwc = tag_lo & 0xFFFFu;
                const uint32_t id  = (tag_lo >> 28) & 7u;
                const bool     irq = (tag_lo & 0x80000000u) != 0u;
                ch.chcr = (ch.chcr & 0x0000FFFFu) | (tag_lo & 0xFFFF0000u);
                ch.madr = tag_hi & 0x01FFFFF0u;
                ch.qwc  = qwc;

                copy_spr_to_ram(qwc);
                ch.qwc = 0u;

                if (id == 0u && is_sts_channel) {
                    d_stadr_ = ch.madr & 0x01FFFFF0u;
                }
                if (id == 7u || ((ch.chcr & kChcrTie) && irq)) {
                    break;
                }
            }
        }
        finish_channel();
        return;
    }

    // ------------------------------------------------------------------------
    // Generic Payload Sink for Source-to-Peripheral Channels:
    //   CH0 VIF0, CH1 VIF1 (DIR=1), CH2 GIF, CH4 TO_IPU, CH6 SIF1, CH7 SIF2, CH9 TO_SPR
    // ------------------------------------------------------------------------
    auto send_tte64 = [&](const uint8_t* tag_upper8) {
        switch (ch_id) {
            case DmaChannelId::VIF0:
                if (machine_.vif0) {
                    uint32_t w[2];
                    std::memcpy(w, tag_upper8, 8);
                    machine_.vif0->write_fifo(w, 2);
                }
                break;
            case DmaChannelId::VIF1:
                if (machine_.vif1) {
                    uint32_t w[2];
                    std::memcpy(w, tag_upper8, 8);
                    machine_.vif1->write_fifo(w, 2);
                }
                break;
            case DmaChannelId::SIF1:
                if (machine_.iop) {
                    machine_.iop->on_sif1_dma(tag_upper8, 8u);
                }
                break;
            default:
                break;
        }
    };

    auto send_payload_qwords = [&](uint32_t& addr, uint32_t qwc, bool wrap_in_mfifo) -> bool {
        const uint32_t ring_mask = d_rbsr_ & 0x01FFFFF0u;
        const uint32_t ring_size = ring_mask + 16u;
        while (qwc > 0u) {
            const bool spr = is_spr_dma_addr(addr);
            uint32_t avail = max_qwc_before_wrap(addr);
            if (wrap_in_mfifo && !spr) {
                const uint32_t ring_off    = addr & ring_mask;
                const uint32_t mfifo_avail = (ring_size - ring_off) >> 4;
                avail = std::min(avail, std::max<uint32_t>(1u, mfifo_avail));
            }
            const uint32_t n = std::min(qwc, avail);
            const uint8_t* src = resolve_dma_ptr(mem, addr);

            switch (ch_id) {
                case DmaChannelId::VIF0:
                    if (machine_.vif0) {
                        machine_.vif0->write_fifo(reinterpret_cast<const uint32_t*>(src),
                                                  static_cast<size_t>(n) * 4u);
                    }
                    break;
                case DmaChannelId::VIF1:
                    if (machine_.vif1) {
                        machine_.vif1->write_fifo(reinterpret_cast<const uint32_t*>(src),
                                                  static_cast<size_t>(n) * 4u);
                    }
                    break;
                case DmaChannelId::GIF:
                    if (machine_.gif) {
                        machine_.gif->write_path3(src, n);
                    }
                    break;
                case DmaChannelId::TO_IPU:
                    if (machine_.ipu) {
                        machine_.ipu->write_in_fifo(src, n);
                    }
                    break;
                case DmaChannelId::SIF1:
                    if (machine_.iop) {
                        machine_.iop->on_sif1_dma(src, static_cast<size_t>(n) * 16u);
                    }
                    break;
                case DmaChannelId::SIF2:
                    break;
                case DmaChannelId::TO_SPR: {
                    uint32_t rem = n;
                    const uint8_t* p = src;
                    while (rem > 0u) {
                        const uint32_t spr_off = ch.sadr & 0x3FF0u;
                        const uint32_t s_avail = (EE_SCRATCHPAD_SIZE - spr_off) >> 4;
                        const uint32_t c = std::min(rem, s_avail);
                        std::memcpy(mem.scratchpad() + spr_off, p, c * 16u);
                        ch.sadr = (spr_off + c * 16u) & 0x3FF0u;
                        p += c * 16u;
                        rem -= c;
                    }
                    break;
                }
                default:
                    break;
            }

            addr = mask_dma_addr(addr + n * 16u, spr);
            if (wrap_in_mfifo && !spr) {
                addr = wrap_mfifo(addr);
            }
            qwc -= n;
        }
        return true;
    };

    if (mod == 0u) {
        // Normal mode
        if (ch.qwc > 0u) {
            send_payload_qwords(ch.madr, ch.qwc, use_mfifo);
            ch.qwc = 0u;
        }
        finish_channel();
        return;
    }

    if (mod == 2u) {
        // Interleave mode (e.g., TO_SPR)
        const uint32_t sqwc = d_sqwc_ & 0xFFu;
        const uint32_t tqwc = (d_sqwc_ >> 16) & 0xFFu;
        const uint32_t step = (tqwc == 0u) ? ch.qwc : tqwc;
        while (ch.qwc > 0u) {
            const uint32_t n = std::min(ch.qwc, step);
            send_payload_qwords(ch.madr, n, false);
            ch.qwc -= n;
            if (ch.qwc > 0u) {
                const bool spr = is_spr_dma_addr(ch.madr);
                ch.madr = mask_dma_addr(ch.madr + sqwc * 16u, spr);
            }
        }
        finish_channel();
        return;
    }

    // Source Chain mode (MOD == 1)
    // First drain any leftover QWC in MADR before fetching next tag at TADR
    if (ch.qwc > 0u) {
        send_payload_qwords(ch.madr, ch.qwc, use_mfifo);
        ch.qwc = 0u;
    }

    const bool tte = (ch.chcr & kChcrTte) != 0u;
    const bool tie = (ch.chcr & kChcrTie) != 0u;

    uint32_t tag_guard = 0;
    while (tag_guard++ < 131072u) {
        if (ch_id == DmaChannelId::GIF && machine_.gif && machine_.gif->path3_masked()) {
            // Stalled on VIF1 MSKPATH3; keep STR=1 and resume when unmasked
            return;
        }

        const uint32_t tag_addr = use_mfifo ? wrap_mfifo(ch.tadr) : ch.tadr;
        const uint8_t* tag_ptr  = resolve_dma_ptr(mem, tag_addr);

        uint32_t tag_lo = 0u, tag_hi = 0u;
        uint8_t  tag_upper8[8];
        std::memcpy(&tag_lo, tag_ptr + 0, 4);
        std::memcpy(&tag_hi, tag_ptr + 4, 4);
        std::memcpy(tag_upper8, tag_ptr + 8, 8);

        const uint32_t qwc  = tag_lo & 0xFFFFu;
        const uint32_t id   = (tag_lo >> 28) & 7u;
        const bool     irq  = (tag_lo & 0x80000000u) != 0u;
        const uint32_t addr = tag_hi & 0x81FFFFF0u;

        // Check REFS stall condition BEFORE advancing TADR / sending payload
        if (id == 4u && is_std_channel && !is_spr_dma_addr(addr)) {
            const uint32_t end_addr = (addr & 0x01FFFFF0u) + qwc * 16u;
            if (end_addr > d_stadr_) {
                // Stall on STADR: keep STR=1 and signal SIS
                d_stat_ |= (1u << 13);
                return;
            }
        }

        // Update CHCR.TAG (upper 16 bits)
        ch.chcr = (ch.chcr & 0x0000FFFFu) | (tag_lo & 0xFFFF0000u);
        ch.qwc  = qwc;

        const bool tag_spr  = is_spr_dma_addr(tag_addr);
        uint32_t next_after = mask_dma_addr(tag_addr + 16u, tag_spr);
        if (use_mfifo && !tag_spr) next_after = wrap_mfifo(next_after);

        bool end_chain = false;
        switch (id) {
            case 0u: // REFE: transfer from ADDR, TADR += 16, END
                ch.madr   = addr;
                ch.tadr   = next_after;
                end_chain = true;
                break;
            case 1u: // CNT: transfer from TADR+16, TADR = MADR + QWC*16
                ch.madr = next_after;
                ch.tadr = mask_dma_addr(next_after + qwc * 16u, tag_spr);
                if (use_mfifo && !tag_spr) ch.tadr = wrap_mfifo(ch.tadr);
                break;
            case 2u: // NEXT: transfer from TADR+16, TADR = ADDR
                ch.madr = next_after;
                ch.tadr = addr;
                break;
            case 3u: // REF: transfer from ADDR, TADR += 16
            case 4u: // REFS: transfer from ADDR (with stall check), TADR += 16
                ch.madr = addr;
                ch.tadr = next_after;
                break;
            case 5u: { // CALL: transfer from TADR+16, push return addr, TADR = ADDR
                ch.madr = next_after;
                uint32_t ret_addr = mask_dma_addr(next_after + qwc * 16u, tag_spr);
                if (use_mfifo && !tag_spr) ret_addr = wrap_mfifo(ret_addr);
                const uint32_t asp = chcr_asp(ch.chcr);
                if (asp == 0u) {
                    ch.asr0 = ret_addr;
                    set_chcr_asp(ch.chcr, 1u);
                } else if (asp == 1u) {
                    ch.asr1 = ret_addr;
                    set_chcr_asp(ch.chcr, 2u);
                }
                ch.tadr = addr;
                break;
            }
            case 6u: { // RET: transfer from TADR+16, pop return addr (or END if ASP==0)
                ch.madr = next_after;
                const uint32_t asp = chcr_asp(ch.chcr);
                if (asp == 2u) {
                    ch.tadr = ch.asr1;
                    set_chcr_asp(ch.chcr, 1u);
                } else if (asp == 1u) {
                    ch.tadr = ch.asr0;
                    set_chcr_asp(ch.chcr, 0u);
                } else {
                    end_chain = true;
                }
                break;
            }
            case 7u: // END: transfer from TADR+16, END
            default:
                ch.madr   = next_after;
                ch.tadr   = next_after;
                end_chain = true;
                break;
        }

        if (tte) {
            send_tte64(tag_upper8);
        }
        if (ch.qwc > 0u) {
            // Only inline chain payloads (CNT/NEXT/CALL/RET/END) reside in the MFIFO ring;
            // REFE/REF/REFS point to external EE RAM/SPR addresses!
            const bool payload_in_mfifo = use_mfifo && !tag_spr && (id != 0u && id != 3u && id != 4u);
            send_payload_qwords(ch.madr, ch.qwc, payload_in_mfifo);
            ch.qwc = 0u;
        }

        if (end_chain || (tie && irq)) {
            finish_channel();
            return;
        }
    }

    // Tag safety cap hit -> end gracefully
    finish_channel();
}

void Dmac::save_state(StateWriter& w) const {
    w.write_u32(1u); // DMAC state version
    w.write_u32(static_cast<uint32_t>(DmaChannelId::COUNT));
    for (const auto& c : ch_) {
        w.write_u32(c.chcr);
        w.write_u32(c.madr);
        w.write_u32(c.qwc);
        w.write_u32(c.tadr);
        w.write_u32(c.asr0);
        w.write_u32(c.asr1);
        w.write_u32(c.sadr);
    }
    w.write_u32(d_ctrl_);
    w.write_u32(d_stat_);
    w.write_u32(d_pcr_);
    w.write_u32(d_sqwc_);
    w.write_u32(d_rbsr_);
    w.write_u32(d_rbor_);
    w.write_u32(d_stadr_);
    w.write_u32(d_enable_);
    w.write_bool(to_ipu_chain_end_);
}

bool Dmac::load_state(StateReader& r) {
    const uint32_t ver   = r.read_u32();
    const uint32_t count = r.read_u32();
    if (!r.ok() || ver != 1u || count != static_cast<uint32_t>(DmaChannelId::COUNT)) {
        return false;
    }
    DmaChannel tmp_ch[static_cast<size_t>(DmaChannelId::COUNT)]{};
    for (auto& c : tmp_ch) {
        c.chcr = r.read_u32();
        c.madr = r.read_u32();
        c.qwc  = r.read_u32();
        c.tadr = r.read_u32();
        c.asr0 = r.read_u32();
        c.asr1 = r.read_u32();
        c.sadr = r.read_u32();
    }
    const uint32_t ctrl    = r.read_u32();
    const uint32_t stat    = r.read_u32();
    const uint32_t pcr     = r.read_u32();
    const uint32_t sqwc    = r.read_u32();
    const uint32_t rbsr    = r.read_u32();
    const uint32_t rbor    = r.read_u32();
    const uint32_t stadr   = r.read_u32();
    const uint32_t enable  = r.read_u32();
    const bool     ipu_end = r.read_bool();
    if (!r.ok()) return false;

    for (size_t i = 0; i < static_cast<size_t>(DmaChannelId::COUNT); ++i) {
        ch_[i] = tmp_ch[i];
    }
    d_ctrl_           = ctrl;
    d_stat_           = stat;
    d_pcr_            = pcr;
    d_sqwc_           = sqwc;
    d_rbsr_           = rbsr;
    d_rbor_           = rbor;
    d_stadr_          = stadr;
    d_enable_         = enable;
    to_ipu_chain_end_ = ipu_end;
    in_to_ipu_        = false;
    return true;
}

} // namespace cod3
