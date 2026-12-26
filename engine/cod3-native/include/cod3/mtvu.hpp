#pragma once

// ============================================================================
// MTVU: Multi-Threaded VIF1 + VU1 Execution Engine (3-Stage Lock-Free SPSC)
//
// Strict single-producer / single-consumer 3-core pipeline:
//   Core 1 (Main / EE) -> MtvuEngine (32 MiB SPSC ring)
//   Core 2 (MTVU)      -> runs real VIF1 UNPACK/DIRECT/MPG + VuJitArm64 VU1
//                         and acts as the SOLE SPSC producer to MtgsEngine!
//   Core 3 (MTGS)      -> runs GIF + GS + MetalRenderer + MetalFX
//
// Zero mutexes on the hot path. All cross-subsystem visibility barriers
// (EE -> VU1 memory, VU0 <-> VU1 peer access, VIF1 reg reads, CH1 DIR=0,
// GS_CSR FINISH poll, savestate/capture) sync deterministically via SyncFence.
// ============================================================================

#include "cod3/dmac_vif_gif.hpp"
#include "cod3/ee_cpu.hpp"
#include "cod3/gs.hpp"
#include "cod3/mtgs.hpp"
#include "cod3/types.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

#ifdef __APPLE__
#include <os/os_sync_wait_on_address.h>
#include <pthread.h>
#endif

namespace cod3 {

enum class MtvuOp : uint8_t {
    WrapSkip        = 0,
    Vif1Fifo        = 1,  // payload = N * 4 bytes (VIF1 32-bit words)
    Vif1WriteReg    = 2,  // aux = addr & 0xFF, arg1 = val
    Vif1Reset       = 3,
    GifPath3        = 4,  // payload = N * 16 bytes (PATH3 qwords)
    GifWriteReg     = 5,  // aux = addr & 0xFF, arg1 = val
    GifSetPath3Mask = 6,  // aux = masked (0/1)
    GifReset        = 7,
    GsWriteReg      = 8,  // aux = reg, arg1 = val
    GsWriteHwreg    = 9,  // arg1 = val
    GsWriteHwBulk   = 10, // payload = N * 8 bytes
    GsWritePriv     = 11, // aux = addr & 0x1FF0, arg1 = val, optional 8B payload = csr_clear_epoch
    GsFlushDraws    = 12,
    GsVblank        = 13, // aux = (odd ? 1 : 0) | (suppress ? 2 : 0), arg1 = fseq
    GsPresentFlip   = 14, // arg1 = fseq
    MtgsResize      = 15, // arg1 = (uint64_t(w) << 32) | h
    MtgsSetPaused   = 16, // aux = paused (0/1)
    SyncFence       = 17, // arg1 = fence_seq
    Quit            = 18,
};

struct alignas(16) MtvuHeader {
    uint8_t  op            = 0;
    uint8_t  pad_          = 0;
    uint16_t aux           = 0;
    uint32_t payload_bytes = 0;
    uint64_t arg1          = 0;
};
static_assert(sizeof(MtvuHeader) == 16, "MtvuHeader must be 16 bytes");

class MtvuEngine {
public:
    static constexpr size_t   kRingSize          = 32u * 1024u * 1024u; // 32 MiB
    static constexpr size_t   kRingMask          = kRingSize - 1u;
    static constexpr size_t   kMaxChunkBytes     = 4u * 1024u * 1024u;  // 4 MiB max single payload
    static constexpr uint64_t kMaxFramesInFlight = 2ULL;

    MtvuEngine(Machine& ee_machine, MtgsEngine& mtgs, VuState& vu1_state, bool use_vu_jit)
        : mtgs_(mtgs),
          vu1_state_(vu1_state),
          use_vu_jit_(use_vu_jit),
          ee_async_exit_(ee_machine.ee_state ? &ee_machine.ee_state->async_exit_requested : nullptr),
          mtvu_machine_{},
          vu1_interp_(),
          vu1_jit_(),
          internal_gif_(*this),
          real_vif1_(1, mtvu_machine_),
          vif1_proxy_(*this, ee_machine),
          gif_proxy_(*this, ee_machine),
          gs_proxy_(*this) {
        wire_mtvu_machine();
    }

    ~MtvuEngine() {
        stop();
    }

    MtvuEngine(const MtvuEngine&) = delete;
    MtvuEngine& operator=(const MtvuEngine&) = delete;

    bool start() {
        if (running_.load(std::memory_order_acquire)) return true;

        if (!ring_) {
            void* mem = nullptr;
            if (posix_memalign(&mem, 4096, kRingSize) != 0 || !mem) {
                return false;
            }
            ring_ = static_cast<uint8_t*>(mem);
        }

        vu1_jit_.attach_interp(&vu1_interp_);
        if (use_vu_jit_) {
            if (!vu1_jit_.init(16u * 1024u * 1024u)) {
                log_msg(LogLevel::Warn, "mtvu", "MTVU VuJitArm64 init failed; falling back to VU1 interpreter");
                vu1_jit_.set_enabled(false);
            }
        } else {
            vu1_jit_.set_enabled(false);
        }

        wire_mtvu_machine();
        vu1_state_.gif_ptr     = &mtgs_.gif_proxy();
        vu1_state_.mtgs_ring   = mtgs_.ring_view();
        vu1_state_.machine_ptr = &mtvu_machine_;

        mtgs_.set_mtvu_producer_mode(true);
        mtgs_.gs_proxy().on_display_flip = nullptr;
        mtgs_.gs_proxy().on_irq = [this](GsIrqEvent ev, uint32_t) {
            if (ev == GsIrqEvent::SIGNAL) {
                gs_csr_atomic_.fetch_or(1ULL, std::memory_order_seq_cst);
                gs_irq_pending_.store(true, std::memory_order_seq_cst);
                if (ee_async_exit_) {
                    __atomic_store_n(ee_async_exit_, 1u, __ATOMIC_RELEASE);
                }
                wake_ee_waiter();
            } else if (ev == GsIrqEvent::FINISH) {
                gs_csr_atomic_.fetch_or(2ULL, std::memory_order_seq_cst);
                gs_irq_pending_.store(true, std::memory_order_seq_cst);
                if (ee_async_exit_) {
                    __atomic_store_n(ee_async_exit_, 1u, __ATOMIC_RELEASE);
                }
                wake_ee_waiter();
            }
        };

        real_vif1_.reset();
        vif1_proxy_.reset_local();
        gif_proxy_.reset_local();
        gs_proxy_.reset_local();
        deferred_path3_.clear();
        mtvu_path3_masked_  = false;
        mtvu_gif_mode_      = 0;
        sync_next_vif1_stc_ = false;

        write_pos_.store(0, std::memory_order_relaxed);
        read_pos_.store(0, std::memory_order_relaxed);
        consumer_sleeping_.store(false, std::memory_order_relaxed);
        wake_seq_.store(0, std::memory_order_relaxed);
        ee_waiting_.store(false, std::memory_order_relaxed);
        ee_wake_seq_.store(0, std::memory_order_relaxed);
        vif1_irq_count_.store(0, std::memory_order_relaxed);
        vif1_stalled_.store(false, std::memory_order_relaxed);
        gs_irq_pending_.store(false, std::memory_order_relaxed);
        gs_csr_atomic_.store(0, std::memory_order_relaxed);
        csr_clear_applied_epoch_.store(0, std::memory_order_relaxed);
        csr_clear_epoch_        = 0;
        csr_pending_clear_mask_ = 0;

        local_write_pos_ = 0;
        cached_read_pos_ = 0;
        frames_sent_     = 0;
        frames_done_.store(0, std::memory_order_relaxed);
        fence_sent_      = 0;
        fence_done_.store(0, std::memory_order_relaxed);

        running_.store(true, std::memory_order_release);
        worker_ = std::thread([this]() { consumer_loop(); });
        return true;
    }

    void stop() {
        if (!running_.load(std::memory_order_acquire)) {
            if (ring_) {
                std::free(ring_);
                ring_ = nullptr;
            }
            return;
        }
        push_cmd(MtvuOp::Quit, 0, 0, true);
        if (worker_.joinable()) {
            worker_.join();
        }
        running_.store(false, std::memory_order_release);
        mtgs_.gs_proxy().on_irq = nullptr;
        mtgs_.set_mtvu_producer_mode(false);
        vu1_jit_.shutdown();
        if (ring_) {
            std::free(ring_);
            ring_ = nullptr;
        }
    }

    bool is_running() const noexcept {
        return running_.load(std::memory_order_acquire);
    }

    static void sync_trampoline(void* ctx) {
        if (ctx) static_cast<MtvuEngine*>(ctx)->sync();
    }

    // Drain all queued VIF1/VU1/GIF/GS commands on MTVU thread (does NOT stall for Metal GPU!)
    void sync() {
        if (!is_running()) return;
        const uint64_t seq = ++fence_sent_;
        push_cmd(MtvuOp::SyncFence, 0, seq, true);
        std::unique_lock<std::mutex> lk(fence_mtx_);
        fence_cv_.wait(lk, [&]() {
            return fence_done_.load(std::memory_order_acquire) >= seq ||
                   !running_.load(std::memory_order_acquire);
        });
    }

    bool has_pending_work() const noexcept {
        return local_write_pos_ > read_pos_.load(std::memory_order_acquire);
    }

    bool is_vif1_stalled() const noexcept {
        return vif1_stalled_.load(std::memory_order_acquire);
    }

    bool has_pending_irq() const noexcept {
        return vif1_irq_count_.load(std::memory_order_acquire) != 0u ||
               gs_irq_pending_.load(std::memory_order_acquire);
    }

    bool take_vif1_irq() noexcept {
        uint32_t cur = vif1_irq_count_.load(std::memory_order_acquire);
        while (cur > 0u) {
            if (vif1_irq_count_.compare_exchange_weak(cur, cur - 1u,
                                                      std::memory_order_acq_rel,
                                                      std::memory_order_acquire)) {
                return true;
            }
        }
        return false;
    }

    bool take_gs_irq() noexcept {
        if (!gs_irq_pending_.load(std::memory_order_acquire)) return false;
        return gs_irq_pending_.exchange(false, std::memory_order_acq_rel);
    }

    // Called by EE thread when hitting idle spin (0x0035CBD0 / 0x00369608) or all_threads_waiting()
    // while MTVU still has packets in flight: wakes MTVU and blocks only until an IRQ
    // (VIF1 I-bit or GS SIGNAL/FINISH) arrives OR the MTVU ring empties.
    void wait_for_irq_or_idle() {
        if (!is_running()) return;
        if (has_pending_irq()) {
            return;
        }
        if (read_pos_.load(std::memory_order_acquire) >= local_write_pos_) {
            return;
        }
        for (int s = 0; s < 512; ++s) {
#if defined(__aarch64__)
            __asm__ volatile("yield");
#endif
            if (has_pending_irq() ||
                read_pos_.load(std::memory_order_acquire) >= local_write_pos_) {
                return;
            }
        }
        const uint32_t seen = ee_wake_seq_.load(std::memory_order_acquire);
        ee_waiting_.store(true, std::memory_order_seq_cst);
        const bool done =
            (vif1_irq_count_.load(std::memory_order_seq_cst) != 0u) ||
            gs_irq_pending_.load(std::memory_order_seq_cst) ||
            read_pos_.load(std::memory_order_seq_cst) >= local_write_pos_ ||
            !running_.load(std::memory_order_seq_cst);
        if (!done) {
            futex_wait_u32(ee_wake_seq_, seen);
        }
        ee_waiting_.store(false, std::memory_order_relaxed);
    }

    void push_resize(uint32_t w, uint32_t h) {
        if (!is_running()) {
            mtgs_.push_resize(w, h);
            return;
        }
        const uint64_t packed = (static_cast<uint64_t>(w) << 32) | static_cast<uint64_t>(h);
        push_cmd(MtvuOp::MtgsResize, 0, packed, true);
    }

    void push_set_paused(bool paused) {
        if (!is_running()) {
            mtgs_.push_set_paused(paused);
            return;
        }
        push_cmd(MtvuOp::MtgsSetPaused, paused ? 1u : 0u, 0, true);
    }

    void set_suppress_vblank_present(bool suppress) noexcept {
        suppress_vblank_present_ = suppress;
    }

    void set_max_frames_in_flight(uint64_t depth) noexcept {
        max_frames_in_flight_ = std::clamp<uint64_t>(depth, 1ULL, kMaxFramesInFlight);
    }

    void present_flip() {
        if (!is_running()) {
            mtgs_.present_flip();
            return;
        }
        wait_frame_slot();
        const uint64_t fseq = ++frames_sent_;
        push_cmd(MtvuOp::GsPresentFlip, 0, fseq, true);
    }

    void set_on_dispfb1_write(std::function<void(uint64_t)> cb) {
        on_dispfb1_write_ = std::move(cb);
    }

    Vif& vif1_proxy() noexcept { return vif1_proxy_; }
    Gif& gif_proxy() noexcept  { return gif_proxy_; }
    Gs&  gs_proxy() noexcept   { return gs_proxy_; }

    // Safe to inspect after sync() or stop()
    Vif&       real_vif1() noexcept       { return real_vif1_; }
    const Vif& real_vif1() const noexcept { return real_vif1_; }
    const VuStats& vu1_stats() const noexcept { return vu1_jit_.stats(); }

    // Call ONLY after mtvu->sync() + mtgs->sync() + mtgs->sync_proxies_after_load()
    void sync_proxies_after_load() {
        gs_proxy_.sync_from(mtgs_.real_gs());
        gif_proxy_.sync_from(mtgs_.real_gif());
        vif1_proxy_.reset_local();
        deferred_path3_.clear();
        mtvu_path3_masked_  = real_vif1_.mskpath3();
        mtvu_gif_mode_      = mtgs_.real_gif().read_reg(0x10003020u) & 5u;
        sync_next_vif1_stc_ = false;
        gs_csr_atomic_.store(mtgs_.real_gs().read_priv(GsPriv::CSR) & 3ULL, std::memory_order_release);
        csr_clear_epoch_        = 0;
        csr_pending_clear_mask_ = 0;
        csr_clear_applied_epoch_.store(0, std::memory_order_release);
        vif1_irq_count_.store(0, std::memory_order_release);
        vif1_stalled_.store((real_vif1_.state().stat & (1u << 11)) != 0u, std::memory_order_release);
        gs_irq_pending_.store(false, std::memory_order_release);
        vu1_jit_.invalidate_all();
        vu1_state_.micro_gen++;
        vu1_state_.gif_ptr     = &mtgs_.gif_proxy();
        vu1_state_.mtgs_ring   = mtgs_.ring_view();
        vu1_state_.machine_ptr = &mtvu_machine_;
    }

private:
    void wire_mtvu_machine() noexcept {
        mtvu_machine_               = Machine{};
        mtvu_machine_.vu1_state     = &vu1_state_;
        mtvu_machine_.vu_interp     = &vu1_interp_;
        mtvu_machine_.vu_jit        = &vu1_jit_;
        mtvu_machine_.vif1          = &real_vif1_;
        mtvu_machine_.gif           = &internal_gif_;
        mtvu_machine_.gs_sink       = &mtgs_.gs_proxy();
        mtvu_machine_.gs            = &mtgs_.gs_proxy();
        mtvu_machine_.vif1_irq_hook = &MtvuEngine::vif1_irq_trampoline;
        mtvu_machine_.vif1_irq_ctx  = this;
    }

    static void vif1_irq_trampoline(void* ctx) {
        if (!ctx) return;
        auto* self = static_cast<MtvuEngine*>(ctx);
        self->vif1_stalled_.store(true, std::memory_order_seq_cst);
        self->vif1_irq_count_.fetch_add(1u, std::memory_order_seq_cst);
        if (self->ee_async_exit_) {
            __atomic_store_n(self->ee_async_exit_, 1u, __ATOMIC_RELEASE);
        }
        self->wake_ee_waiter();
    }

    bool is_mtvu_path3_masked() const noexcept {
        return mtvu_path3_masked_ || ((mtvu_gif_mode_ & 1u) != 0u);
    }

    void flush_deferred_path3() {
        if (deferred_path3_.empty()) return;
        mtgs_.gif_proxy().write_path3(deferred_path3_.data(), deferred_path3_.size() >> 4);
        deferred_path3_.clear();
    }

    // Internal GIF sink attached to mtvu_machine_.gif (runs EXCLUSIVELY on MTVU thread)
    class MtvuInternalGif final : public Gif {
    public:
        explicit MtvuInternalGif(MtvuEngine& owner) : Gif(owner.mtvu_machine_), owner_(owner) {}

        void reset() override {
            owner_.mtvu_path3_masked_ = false;
            owner_.mtvu_gif_mode_     = 0;
            owner_.mtgs_.gif_proxy().reset();
            owner_.flush_deferred_path3();
        }
        uint32_t read_reg(uint32_t addr) override {
            return owner_.mtgs_.gif_proxy().read_reg(addr);
        }
        void write_reg(uint32_t addr, uint32_t val) override {
            owner_.mtgs_.gif_proxy().write_reg(addr, val);
        }
        void kick_path1(const uint8_t* vu1_data, uint32_t start_qword) override {
            owner_.mtgs_.gif_proxy().kick_path1(vu1_data, start_qword);
        }
        void write_path2(const uint8_t* qwords, size_t qwc) override {
            owner_.mtgs_.gif_proxy().write_path2(qwords, qwc);
        }
        void write_path3(const uint8_t* qwords, size_t qwc) override {
            owner_.mtgs_.gif_proxy().write_path3(qwords, qwc);
        }
        void write_fifo128(const QWord& q) override {
            owner_.mtgs_.gif_proxy().write_fifo128(q);
        }
        void set_path3_mask(bool masked) override {
            const bool was = owner_.is_mtvu_path3_masked();
            owner_.mtvu_path3_masked_ = masked;
            owner_.mtgs_.gif_proxy().set_path3_mask(masked);
            if (was && !owner_.is_mtvu_path3_masked()) {
                owner_.flush_deferred_path3();
            }
        }

    private:
        MtvuEngine& owner_;
    };

    class MtvuVif1Proxy final : public Vif {
    public:
        MtvuVif1Proxy(MtvuEngine& owner, Machine& ee_machine)
            : Vif(1, ee_machine), owner_(owner) {}

        void reset_local() {
            Vif::reset();
        }

        void reset() override {
            owner_.sync();
            owner_.real_vif1_.reset();
        }

        uint32_t read_reg(uint32_t addr) override {
            owner_.sync();
            return owner_.real_vif1_.read_reg(addr);
        }

        void write_reg(uint32_t addr, uint32_t val) override {
            const uint32_t off = addr & 0xFFu;
            if (off == 0x10u && (val & 1u) != 0u) {
                // VIF1_FBRST RST: synchronous reset barrier
                owner_.sync_next_vif1_stc_ = false;
                owner_.sync();
                owner_.real_vif1_.write_reg(addr, val);
                return;
            }
            // VIF1_FBRST STC/FBK/STP, VIF1_ERR, VIF1_MARK: non-blocking in-order push!
            // Post-DISPFB1/2 end-of-frame STC drains any trailing frame-tail I-bit before EE
            // queues the next frame's VIF1 callback list (prevents 1-slot callback/texture drift).
            const bool is_stc    = (off == 0x10u) && ((val & 8u) != 0u);
            const bool flush_now = (off == 0x10u);
            owner_.push_cmd(MtvuOp::Vif1WriteReg, static_cast<uint16_t>(off), val, flush_now);
            if (is_stc && owner_.sync_next_vif1_stc_) {
                owner_.sync();
                if (!owner_.is_vif1_stalled()) {
                    owner_.sync_next_vif1_stc_ = false;
                }
            }
        }

        void write_fifo(const uint32_t* words, size_t word_count) override {
            if (!words || word_count == 0) return;
            owner_.sync_next_vif1_stc_ = false;
            constexpr size_t kMaxWords = kMaxChunkBytes / sizeof(uint32_t);
            size_t off = 0;
            while (off < word_count) {
                const size_t n = std::min<size_t>(word_count - off, kMaxWords);
                owner_.push_payload(MtvuOp::Vif1Fifo, 0, 0, words + off, n * sizeof(uint32_t), false);
                off += n;
            }
        }

        void write_fifo128(const QWord& q) override {
            write_fifo(q.u32, 4u);
        }

        void flush_vu() override {
            owner_.sync();
            owner_.real_vif1_.flush_vu();
        }

    private:
        MtvuEngine& owner_;
    };

    class MtvuGifProxy final : public Gif {
    public:
        MtvuGifProxy(MtvuEngine& owner, Machine& ee_machine)
            : Gif(ee_machine), owner_(owner) {}

        void reset_local() {
            Gif::reset();
        }

        void sync_from(Gif& src) {
            reset_local();
            const uint32_t stat = src.read_reg(0x10003020u);
            Gif::write_reg(0x10003010u, stat & 5u);
            Gif::write_reg(0x10003000u, stat & 8u);
            Gif::set_path3_mask((stat & 2u) != 0u);
        }

        void reset() override {
            Gif::reset();
            owner_.push_cmd(MtvuOp::GifReset, 0, 0, false);
        }

        uint32_t read_reg(uint32_t addr) override {
            return Gif::read_reg(addr);
        }

        void write_reg(uint32_t addr, uint32_t val) override {
            Gif::write_reg(addr, val);
            owner_.push_cmd(MtvuOp::GifWriteReg, static_cast<uint16_t>(addr & 0xFFu), val, false);
        }

        void set_path3_mask(bool masked) override {
            Gif::set_path3_mask(masked);
            owner_.push_cmd(MtvuOp::GifSetPath3Mask, masked ? 1u : 0u, 0, false);
        }

        void kick_path1(const uint8_t* vu1_data, uint32_t start_qword) override {
            owner_.sync();
            owner_.mtgs_.gif_proxy().kick_path1(vu1_data, start_qword);
        }

        void write_path2(const uint8_t* qwords, size_t qwc) override {
            owner_.sync();
            owner_.mtgs_.gif_proxy().write_path2(qwords, qwc);
        }

        void write_path3(const uint8_t* qwords, size_t qwc) override {
            if (!qwords || qwc == 0) return;
            constexpr size_t kMaxQwc = kMaxChunkBytes / 16u;
            size_t off = 0;
            while (off < qwc) {
                const size_t n = std::min<size_t>(qwc - off, kMaxQwc);
                owner_.push_payload(MtvuOp::GifPath3, 0, 0, qwords + off * 16u, n * 16u, false);
                off += n;
            }
        }

        void write_fifo128(const QWord& q) override {
            write_path3(q.u8, 1u);
        }

    private:
        MtvuEngine& owner_;
    };

    class MtvuGsProxy final : public Gs {
    public:
        explicit MtvuGsProxy(MtvuEngine& owner) : Gs(nullptr), owner_(owner) {}

        void reset_local() {
            Gs::reset();
            csr_poll_streak_ = 0;
        }

        void sync_from(Gs& src) {
            Gs::reset();
            csr_poll_streak_ = 0;
            static constexpr uint32_t kPrivRegs[] = {
                GsPriv::PMODE,    GsPriv::SMODE1,   GsPriv::SMODE2,   GsPriv::SRFSH,
                GsPriv::SYNCH1,   GsPriv::SYNCH2,   GsPriv::SYNCV,    GsPriv::DISPFB1,
                GsPriv::DISPLAY1, GsPriv::DISPFB2,  GsPriv::DISPLAY2, GsPriv::EXTBUF,
                GsPriv::EXTDATA,  GsPriv::EXTWRITE, GsPriv::BGCOLOR,  GsPriv::IMR,
                GsPriv::BUSDIR,   GsPriv::SIGLBLID,
            };
            for (uint32_t reg : kPrivRegs) {
                Gs::write_priv(reg, src.read_priv(reg));
            }
        }

        void write_reg(uint8_t reg, uint64_t val) override {
            if (reg >= GsReg::SIGNAL && reg <= GsReg::LABEL) {
                Gs::write_reg(reg, val);
            }
            owner_.push_cmd(MtvuOp::GsWriteReg, reg, val, false);
        }

        void write_hwreg(uint64_t val) override {
            owner_.push_cmd(MtvuOp::GsWriteHwreg, 0, val, false);
        }

        void write_hwreg_bulk(const uint64_t* words_64bit, size_t words_64bit_count) override {
            if (!words_64bit || words_64bit_count == 0) return;
            constexpr size_t kMaxWords = kMaxChunkBytes / sizeof(uint64_t);
            size_t off = 0;
            while (off < words_64bit_count) {
                const size_t n = std::min<size_t>(words_64bit_count - off, kMaxWords);
                owner_.push_payload(MtvuOp::GsWriteHwBulk, 0, 0, words_64bit + off, n * sizeof(uint64_t), false);
                off += n;
            }
        }

        uint64_t read_hwreg() override {
            owner_.sync();
            return owner_.mtgs_.gs_proxy().read_hwreg();
        }

        void write_priv(uint32_t addr, uint64_t val) override {
            Gs::write_priv(addr, val);
            csr_poll_streak_ = 0;
            const uint16_t off = static_cast<uint16_t>(addr & 0x1FF0u);
            if (off == GsPriv::CSR && (val & 3ULL) != 0ULL) {
                const uint64_t epoch = ++owner_.csr_clear_epoch_;
                owner_.csr_pending_clear_mask_ |= (val & 3ULL);
                owner_.push_payload(MtvuOp::GsWritePriv, off, val, &epoch, sizeof(epoch), false);
            } else {
                owner_.push_cmd(MtvuOp::GsWritePriv, off, val, false);
            }
            if (off == GsPriv::DISPFB1 || off == GsPriv::DISPFB2) {
                owner_.sync_next_vif1_stc_ = true;
            }
            if (off == GsPriv::DISPFB1) {
                if (owner_.on_dispfb1_write_) {
                    owner_.on_dispfb1_write_(val);
                }
            }
        }

        uint64_t read_priv(uint32_t addr) override {
            const uint16_t off = static_cast<uint16_t>(addr & 0x1FF0u);
            if (off == GsPriv::SIGLBLID) {
                csr_poll_streak_ = 0;
                if (owner_.has_pending_work()) {
                    owner_.sync();
                }
                return owner_.mtgs_.gs_proxy().read_priv(addr);
            }
            if (off == GsPriv::CSR) {
                auto read_merged = [&]() -> uint64_t {
                    uint64_t val = Gs::read_priv(addr);
                    const uint64_t applied = owner_.csr_clear_applied_epoch_.load(std::memory_order_acquire);
                    if (applied >= owner_.csr_clear_epoch_) {
                        owner_.csr_pending_clear_mask_ = 0ULL;
                        val |= (owner_.gs_csr_atomic_.load(std::memory_order_acquire) & 3ULL);
                    } else {
                        val |= (owner_.gs_csr_atomic_.load(std::memory_order_acquire) &
                                (3ULL & ~owner_.csr_pending_clear_mask_));
                    }
                    return val;
                };
                uint64_t val = read_merged();
                if ((val & 2ULL) == 0ULL && owner_.has_pending_work()) {
                    if (++csr_poll_streak_ >= 4u) {
                        csr_poll_streak_ = 0;
                        owner_.sync();
                        val = read_merged();
                    }
                } else {
                    csr_poll_streak_ = 0;
                }
                return val;
            }
            csr_poll_streak_ = 0;
            return Gs::read_priv(addr);
        }

        void vblank(bool odd_field) override {
            const bool suppress = owner_.suppress_vblank_present_;
            if (!suppress) {
                owner_.wait_frame_slot();
            }
            // Runs on EE thread (renderer_==nullptr): updates CSR.FIELD/VSINT,
            // raises GS INTC on EE thread, and fires on_display_flip (Cod3Patches).
            Gs::vblank(odd_field);
            const uint16_t aux = static_cast<uint16_t>((odd_field ? 1u : 0u) | (suppress ? 2u : 0u));
            const uint64_t fseq = suppress ? owner_.frames_sent_ : (++owner_.frames_sent_);
            owner_.push_cmd(MtvuOp::GsVblank, aux, fseq, true);
        }

        void flush_draws() override {
            owner_.push_cmd(MtvuOp::GsFlushDraws, 0, 0, true);
        }

    private:
        MtvuEngine& owner_;
        uint32_t    csr_poll_streak_ = 0;
    };

    void wait_ring_space(size_t need_bytes) {
        if ((local_write_pos_ - cached_read_pos_) + need_bytes <= kRingSize) {
            return;
        }
        publish();
        int spins = 0;
        for (;;) {
            cached_read_pos_ = read_pos_.load(std::memory_order_acquire);
            if ((local_write_pos_ - cached_read_pos_) + need_bytes <= kRingSize) {
                return;
            }
            if (spins < 128) {
#if defined(__aarch64__)
                __asm__ volatile("yield");
#endif
                ++spins;
            } else {
                std::this_thread::yield();
            }
        }
    }

    uint8_t* begin_packet(MtvuOp op, uint16_t aux, uint64_t arg1, uint32_t payload_bytes) {
        if (!ring_ || payload_bytes > kMaxChunkBytes) return nullptr;
        const size_t aligned_payload = (static_cast<size_t>(payload_bytes) + 15u) & ~size_t(15u);
        const size_t total           = sizeof(MtvuHeader) + aligned_payload;
        const size_t offset          = static_cast<size_t>(local_write_pos_ & kRingMask);

        if (offset + total > kRingSize) {
            const size_t tail = kRingSize - offset;
            wait_ring_space(tail);
            MtvuHeader wrap{};
            wrap.op            = static_cast<uint8_t>(MtvuOp::WrapSkip);
            wrap.payload_bytes = static_cast<uint32_t>(tail - sizeof(MtvuHeader));
            std::memcpy(ring_ + offset, &wrap, sizeof(wrap));
            local_write_pos_ += tail;
        }

        wait_ring_space(total);
        const size_t pos = static_cast<size_t>(local_write_pos_ & kRingMask);
        MtvuHeader hdr{};
        hdr.op            = static_cast<uint8_t>(op);
        hdr.aux           = aux;
        hdr.payload_bytes = payload_bytes;
        hdr.arg1          = arg1;
        std::memcpy(ring_ + pos, &hdr, sizeof(hdr));
        return ring_ + pos + sizeof(MtvuHeader);
    }

    void commit_packet(uint32_t payload_bytes, bool /*flush_now*/) {
        const size_t aligned_payload = (static_cast<size_t>(payload_bytes) + 15u) & ~size_t(15u);
        const size_t total           = sizeof(MtvuHeader) + aligned_payload;
        local_write_pos_ += total;
        // Always publish EE->MTVU ring pointer (~2ns STLR, zero ulock_wake when MTVU is awake):
        // guarantees small (<32 KiB) VIF1 I-bit packets never stall unpublished until next VBlank!
        publish();
    }

    void push_cmd(MtvuOp op, uint16_t aux, uint64_t arg1, bool flush_now) {
        if (!begin_packet(op, aux, arg1, 0u)) return;
        commit_packet(0u, flush_now);
    }

    void push_payload(MtvuOp op, uint16_t aux, uint64_t arg1,
                      const void* data, size_t bytes, bool flush_now) {
        const uint32_t b32 = static_cast<uint32_t>(bytes);
        uint8_t* dst = begin_packet(op, aux, arg1, b32);
        if (!dst) return;
        if (bytes > 0u) {
            std::memcpy(dst, data, bytes);
        }
        commit_packet(b32, flush_now);
    }

    static void futex_wait_u32(std::atomic<uint32_t>& atom, uint32_t expected) noexcept {
#ifdef __APPLE__
        static_assert(sizeof(std::atomic<uint32_t>) == sizeof(uint32_t), "atomic<uint32_t> must be 4 bytes");
        os_sync_wait_on_address(reinterpret_cast<void*>(&atom), expected, sizeof(uint32_t),
                                OS_SYNC_WAIT_ON_ADDRESS_NONE);
#else
        atom.wait(expected, std::memory_order_acquire);
#endif
    }

    static void futex_wake_u32(std::atomic<uint32_t>& atom) noexcept {
#ifdef __APPLE__
        os_sync_wake_by_address_any(reinterpret_cast<void*>(&atom), sizeof(uint32_t),
                                    OS_SYNC_WAKE_BY_ADDRESS_NONE);
#else
        atom.notify_one();
#endif
    }

    void wake_consumer_fast() noexcept {
        wake_seq_.fetch_add(1u, std::memory_order_release);
        futex_wake_u32(wake_seq_);
    }

    void wake_ee_waiter() noexcept {
        if (__builtin_expect(ee_waiting_.load(std::memory_order_seq_cst), 0)) {
            if (ee_waiting_.exchange(false, std::memory_order_acq_rel)) {
                ee_wake_seq_.fetch_add(1u, std::memory_order_release);
                futex_wake_u32(ee_wake_seq_);
            }
        }
    }

    void publish() {
        write_pos_.store(local_write_pos_, std::memory_order_seq_cst);
        if (__builtin_expect(consumer_sleeping_.load(std::memory_order_seq_cst), 0)) {
            if (consumer_sleeping_.exchange(false, std::memory_order_acq_rel)) {
                wake_consumer_fast();
            }
        }
    }

    void wait_frame_slot() {
        const uint64_t limit = max_frames_in_flight_;
        if (frames_sent_ - frames_done_.load(std::memory_order_acquire) < limit) {
            return;
        }
        publish();
        std::unique_lock<std::mutex> lk(frame_mtx_);
        frame_cv_.wait(lk, [&]() {
            return (frames_sent_ - frames_done_.load(std::memory_order_acquire) < limit) ||
                   !running_.load(std::memory_order_acquire);
        });
    }

    bool is_real_vif1_stalled() const noexcept {
        return (real_vif1_.state().stat & (1u << 11)) != 0u;
    }

    void execute_mtvu_op(const MtvuHeader& hdr, const uint8_t* payload) {
        switch (static_cast<MtvuOp>(hdr.op)) {
            case MtvuOp::WrapSkip:
                break;
            case MtvuOp::Vif1Fifo:
                real_vif1_.write_fifo(reinterpret_cast<const uint32_t*>(payload),
                                      hdr.payload_bytes >> 2);
                vif1_stalled_.store(is_real_vif1_stalled(), std::memory_order_release);
                break;
            case MtvuOp::Vif1WriteReg:
                if (hdr.aux == 0x10u && ((hdr.arg1 & 9u) != 0u)) {
                    vif1_stalled_.store(false, std::memory_order_release);
                }
                real_vif1_.write_reg(0x10003C00u | hdr.aux, static_cast<uint32_t>(hdr.arg1));
                vif1_stalled_.store(is_real_vif1_stalled(), std::memory_order_release);
                break;
            case MtvuOp::Vif1Reset:
                real_vif1_.reset();
                vif1_stalled_.store(false, std::memory_order_release);
                break;
            case MtvuOp::GifPath3:
                if (is_mtvu_path3_masked()) {
                    deferred_path3_.insert(deferred_path3_.end(), payload, payload + hdr.payload_bytes);
                } else {
                    mtgs_.gif_proxy().write_path3(payload, hdr.payload_bytes >> 4);
                }
                break;
            case MtvuOp::GifWriteReg: {
                const bool was = is_mtvu_path3_masked();
                if (hdr.aux == 0x00u && (hdr.arg1 & 1u) != 0u) {
                    mtvu_path3_masked_ = false;
                    mtvu_gif_mode_     = 0;
                } else if (hdr.aux == 0x10u) {
                    mtvu_gif_mode_ = static_cast<uint32_t>(hdr.arg1) & 5u;
                }
                mtgs_.gif_proxy().write_reg(0x10003000u | hdr.aux, static_cast<uint32_t>(hdr.arg1));
                if (was && !is_mtvu_path3_masked()) {
                    flush_deferred_path3();
                }
                break;
            }
            case MtvuOp::GifSetPath3Mask:
                internal_gif_.set_path3_mask(hdr.aux != 0u);
                break;
            case MtvuOp::GifReset:
                internal_gif_.reset();
                break;
            case MtvuOp::GsWriteReg:
                mtgs_.gs_proxy().write_reg(static_cast<uint8_t>(hdr.aux), hdr.arg1);
                break;
            case MtvuOp::GsWriteHwreg:
                mtgs_.gs_proxy().write_hwreg(hdr.arg1);
                break;
            case MtvuOp::GsWriteHwBulk:
                mtgs_.gs_proxy().write_hwreg_bulk(reinterpret_cast<const uint64_t*>(payload),
                                                  hdr.payload_bytes >> 3);
                break;
            case MtvuOp::GsWritePriv:
                if (hdr.aux == GsPriv::CSR && (hdr.arg1 & 3ULL) != 0ULL) {
                    gs_csr_atomic_.fetch_and(~(hdr.arg1 & 3ULL), std::memory_order_seq_cst);
                    if (hdr.payload_bytes == sizeof(uint64_t)) {
                        uint64_t epoch = 0;
                        std::memcpy(&epoch, payload, sizeof(epoch));
                        csr_clear_applied_epoch_.store(epoch, std::memory_order_release);
                    }
                }
                mtgs_.gs_proxy().write_priv(hdr.aux, hdr.arg1);
                break;
            case MtvuOp::GsFlushDraws:
                mtgs_.gs_proxy().flush_draws();
                break;
            case MtvuOp::GsVblank: {
                const bool suppress = (hdr.aux & 2u) != 0u;
                mtgs_.set_suppress_vblank_present(suppress);
                mtgs_.gs_proxy().vblank((hdr.aux & 1u) != 0u);
                if (!suppress) {
                    frames_done_.store(hdr.arg1, std::memory_order_release);
                    {
                        std::lock_guard<std::mutex> lk(frame_mtx_);
                        frame_cv_.notify_all();
                    }
                }
                break;
            }
            case MtvuOp::GsPresentFlip:
                mtgs_.present_flip();
                frames_done_.store(hdr.arg1, std::memory_order_release);
                {
                    std::lock_guard<std::mutex> lk(frame_mtx_);
                    frame_cv_.notify_all();
                }
                break;
            case MtvuOp::MtgsResize:
                mtgs_.push_resize(static_cast<uint32_t>(hdr.arg1 >> 32),
                                  static_cast<uint32_t>(hdr.arg1 & 0xFFFFFFFFu));
                break;
            case MtvuOp::MtgsSetPaused:
                mtgs_.push_set_paused(hdr.aux != 0u);
                break;
            default:
                break;
        }
    }

    void consumer_loop() {
#ifdef __APPLE__
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
#if defined(__aarch64__)
        // Keep ARM64 FPCR permanently in VU mode (FZ=1 | RZ) on the dedicated MTVU thread so
        // ScopedVuFpcr in Vif::write_fifo and VuJitArm64 prologue/epilogue execute 0 MSR FPCR!
        uint64_t saved_fpcr = 0;
        asm volatile("mrs %0, fpcr" : "=r"(saved_fpcr) : : "memory");
        const uint64_t vu_fpcr = saved_fpcr | 0x01C00000ULL;
        if (vu_fpcr != saved_fpcr) {
            asm volatile("msr fpcr, %0" : : "r"(vu_fpcr) : "memory");
        }
        struct RestoreFpcrGuard {
            uint64_t orig;
            bool     changed;
            ~RestoreFpcrGuard() noexcept {
                if (changed) asm volatile("msr fpcr, %0" : : "r"(orig) : "memory");
            }
        } fpcr_guard{saved_fpcr, vu_fpcr != saved_fpcr};
#endif
        uint64_t local_read_pos = 0;
        size_t   unreleased     = 0;

        for (;;) {
            uint64_t wpos = write_pos_.load(std::memory_order_acquire);
            if (local_read_pos == wpos) {
                if (unreleased > 0) {
                    read_pos_.store(local_read_pos, std::memory_order_seq_cst);
                    unreleased = 0;
                    wake_ee_waiter();
                }
                bool got_work = false;
                for (int s = 0; s < 2048; ++s) {
#if defined(__aarch64__)
                    __asm__ volatile("yield");
#endif
                    wpos = write_pos_.load(std::memory_order_acquire);
                    if (local_read_pos != wpos) {
                        got_work = true;
                        break;
                    }
                }
                if (!got_work) {
                    const uint32_t seen_seq = wake_seq_.load(std::memory_order_acquire);
                    consumer_sleeping_.store(true, std::memory_order_seq_cst);
                    wpos = write_pos_.load(std::memory_order_seq_cst);
                    if (local_read_pos == wpos) {
                        futex_wait_u32(wake_seq_, seen_seq);
                    }
                    consumer_sleeping_.store(false, std::memory_order_relaxed);
                    wpos = write_pos_.load(std::memory_order_acquire);
                }
            }

            while (local_read_pos < wpos) {
                const size_t pos = static_cast<size_t>(local_read_pos & kRingMask);
                MtvuHeader hdr{};
                std::memcpy(&hdr, ring_ + pos, sizeof(hdr));
                const uint8_t* payload = ring_ + pos + sizeof(MtvuHeader);
                const size_t aligned_payload = (static_cast<size_t>(hdr.payload_bytes) + 15u) & ~size_t(15u);
                const size_t total           = sizeof(MtvuHeader) + aligned_payload;

                const MtvuOp op = static_cast<MtvuOp>(hdr.op);
                if (op == MtvuOp::SyncFence) {
                    fence_done_.store(hdr.arg1, std::memory_order_release);
                    {
                        std::lock_guard<std::mutex> lk(fence_mtx_);
                        fence_cv_.notify_all();
                    }
                } else if (op == MtvuOp::Quit) {
                    local_read_pos += total;
                    read_pos_.store(local_read_pos, std::memory_order_seq_cst);
                    wake_ee_waiter();
                    fence_done_.store(UINT64_MAX, std::memory_order_release);
                    {
                        std::lock_guard<std::mutex> lk(fence_mtx_);
                        fence_cv_.notify_all();
                    }
                    frames_done_.store(UINT64_MAX, std::memory_order_release);
                    {
                        std::lock_guard<std::mutex> lk(frame_mtx_);
                        frame_cv_.notify_all();
                    }
                    return;
                } else {
                    execute_mtvu_op(hdr, payload);
                }

                local_read_pos += total;
                unreleased     += total;
                if (unreleased >= 16384u) {
                    read_pos_.store(local_read_pos, std::memory_order_seq_cst);
                    unreleased = 0;
                    wake_ee_waiter();
                }
            }
            if (unreleased > 0) {
                read_pos_.store(local_read_pos, std::memory_order_seq_cst);
                unreleased = 0;
                wake_ee_waiter();
            }
        }
    }

    MtgsEngine&      mtgs_;
    VuState&         vu1_state_;
    bool             use_vu_jit_        = true;
    uint32_t*        ee_async_exit_     = nullptr;
    Machine          mtvu_machine_;
    VuInterp         vu1_interp_;
    VuJitArm64       vu1_jit_;
    MtvuInternalGif  internal_gif_;
    Vif              real_vif1_;
    MtvuVif1Proxy    vif1_proxy_;
    MtvuGifProxy     gif_proxy_;
    MtvuGsProxy      gs_proxy_;

    std::vector<uint8_t>    deferred_path3_;
    bool                    mtvu_path3_masked_  = false;
    uint32_t                mtvu_gif_mode_      = 0;
    bool                    sync_next_vif1_stc_ = false;

    uint8_t*       ring_                   = nullptr;
    uint64_t       local_write_pos_        = 0;
    uint64_t       cached_read_pos_        = 0;
    uint64_t       frames_sent_            = 0;
    uint64_t       max_frames_in_flight_   = kMaxFramesInFlight;
    uint64_t       fence_sent_             = 0;
    uint64_t       csr_clear_epoch_        = 0;
    uint64_t       csr_pending_clear_mask_ = 0;
    bool           suppress_vblank_present_= false;
    std::function<void(uint64_t)> on_dispfb1_write_;

    alignas(64) std::atomic<uint64_t> write_pos_{0};
    alignas(64) std::atomic<uint64_t> read_pos_{0};
    alignas(64) std::atomic<bool>     consumer_sleeping_{false};
    alignas(64) std::atomic<uint32_t> wake_seq_{0};
    alignas(64) std::atomic<bool>     ee_waiting_{false};
    alignas(64) std::atomic<uint32_t> ee_wake_seq_{0};
    alignas(64) std::atomic<uint32_t> vif1_irq_count_{0};
    alignas(64) std::atomic<bool>     vif1_stalled_{false};
    alignas(64) std::atomic<bool>     gs_irq_pending_{false};
    alignas(64) std::atomic<uint64_t> gs_csr_atomic_{0};
    alignas(64) std::atomic<uint64_t> csr_clear_applied_epoch_{0};
    alignas(64) std::atomic<bool>     running_{false};
    alignas(64) std::atomic<uint64_t> frames_done_{0};
    alignas(64) std::atomic<uint64_t> fence_done_{0};

    std::mutex              frame_mtx_;
    std::condition_variable frame_cv_;
    std::mutex              fence_mtx_;
    std::condition_variable fence_cv_;
    std::thread             worker_;
};

} // namespace cod3
