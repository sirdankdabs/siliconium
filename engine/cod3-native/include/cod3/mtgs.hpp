#pragma once

#include "cod3/dmac_vif_gif.hpp"
#include "cod3/gs.hpp"
#include "cod3/metal_renderer.hpp"
#include "cod3/types.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <mutex>
#include <thread>

#ifdef __APPLE__
#include <pthread/qos.h>
#endif

namespace cod3 {

// ============================================================================
// Clean-Room Apple Silicon Lock-Free SPSC MTGS (Multi-Threaded GS + Metal)
//   - Decouples EE / DMAC / VIF / VU1 (P-Core #1) from GIF / GS VRAM / Metal
//     command encoding & presentation (P-Core #2, QOS_CLASS_USER_INTERACTIVE).
//   - 32 MiB cache-line-padded SPSC ring buffer with 16-byte aligned packets.
//   - Exact EE-thread shadows for GS privileged regs (CSR/IMR/SIGLBLID/DISPFB),
//     GIF MODE/PATH3 mask, SIGNAL/FINISH/LABEL A+D control events, and
//     on_display_flip/on_irq callbacks (zero cross-thread Kernel/Memory races).
//   - Exact SyncFence barrier for LOCAL->HOST read_hwreg(), capture_png(), and
//     clean shutdown; bounded 2-frame pipeline depth prevents latency runaway.
// ============================================================================

enum class MtgsOp : uint8_t {
    WrapSkip      = 0,
    Path1         = 1,  // Flattened EOP-terminated VU1 XGKICK (<= 1024 qwords)
    Path1Full     = 2,  // Full 16 KiB VU1 data_mem snapshot (aux = start_qword)
    Path2         = 3,  // VIF1 DIRECT / DIRECTHL qwords
    Path3         = 4,  // GIF DMA / FIFO128 qwords
    GifReset      = 5,
    GifWriteReg   = 6,  // aux = addr & 0xFF, arg1 = val
    SetPath3Mask  = 7,  // aux = masked (0/1)
    GsWriteReg    = 8,  // aux = reg, arg1 = val
    GsWriteHwreg  = 9,  // arg1 = val
    GsWriteHwBulk = 10, // payload = 64-bit HWREG words
    GsWritePriv   = 11, // aux = addr & 0x1FF0, arg1 = val
    GsFlushDraws  = 12,
    VBlank        = 13, // aux = odd_field, arg1 = frame_seq
    Resize        = 14, // arg1 = (uint64_t(w) << 32) | h
    SetPaused     = 15, // aux = paused (0/1)
    SyncFence     = 16, // arg1 = fence_seq
    Quit          = 17,
    PresentFlip   = 18, // Decoupled high-Hz DISPFB1 flip presentation (arg1 = frame_seq)
};

struct alignas(16) MtgsHeader {
    uint8_t  op            = 0;
    uint8_t  pad_          = 0;
    uint16_t aux           = 0;
    uint32_t payload_bytes = 0;
    uint64_t arg1          = 0;
};
static_assert(sizeof(MtgsHeader) == 16, "MtgsHeader must be 16 bytes");

class MtgsEngine {
public:
    static constexpr size_t   kRingSize          = 32u * 1024u * 1024u; // 32 MiB
    static constexpr size_t   kRingMask          = kRingSize - 1u;
    static constexpr size_t   kMaxChunkBytes     = 4u * 1024u * 1024u;  // 4 MiB max single payload
    static constexpr size_t   kFlushThreshold    = 64u * 1024u;         // 64 KiB producer batching
    static constexpr uint64_t kMaxFramesInFlight = 2ULL;

    MtgsEngine(Machine& ee_machine, MetalRenderer& renderer)
        : renderer_(renderer),
          ee_dmac_(ee_machine.dmac),
          proxy_machine_{},
          mtgs_machine_{},
          real_gif_(mtgs_machine_),
          real_gs_(&mtgs_machine_),
          gif_proxy_(*this, proxy_machine_),
          gs_proxy_(*this) {
        proxy_machine_.dmac    = ee_dmac_;
        mtgs_machine_.gif      = &real_gif_;
        mtgs_machine_.gs_sink  = &real_gs_;
        mtgs_machine_.gs       = &real_gs_;
        mtgs_machine_.renderer = &renderer_;
    }

    ~MtgsEngine() {
        stop();
    }

    MtgsEngine(const MtgsEngine&) = delete;
    MtgsEngine& operator=(const MtgsEngine&) = delete;

    bool start() {
        if (running_.load(std::memory_order_acquire)) return true;

        if (!ring_) {
            void* mem = nullptr;
            if (posix_memalign(&mem, 4096, kRingSize) != 0 || !mem) {
                return false;
            }
            ring_ = static_cast<uint8_t*>(mem);
        }

        real_gif_.reset();
        real_gs_.reset();
        real_gs_.attach_renderer(&renderer_);
        real_gs_.on_irq          = nullptr; // Handled synchronously on EE thread via gs_proxy_
        real_gs_.on_display_flip = nullptr; // Handled synchronously on EE thread via gs_proxy_

        gif_proxy_.reset_local();
        gs_proxy_.reset_local();

        write_pos_.store(0, std::memory_order_relaxed);
        read_pos_.store(0, std::memory_order_relaxed);
        consumer_sleeping_.store(false, std::memory_order_relaxed);
        wake_seq_.store(0, std::memory_order_relaxed);
        local_write_pos_ = 0;
        cached_read_pos_ = 0;
        unflushed_bytes_ = 0;
        frames_sent_     = 0;
        frames_done_.store(0, std::memory_order_relaxed);
        fence_sent_      = 0;
        fence_done_.store(0, std::memory_order_relaxed);

        running_.store(true, std::memory_order_release);
        ring_view_.ring            = ring_;
        ring_view_.ring_size       = kRingSize;
        ring_view_.ring_mask       = kRingMask;
        ring_view_.local_wpos      = &local_write_pos_;
        ring_view_.cached_rpos     = &cached_read_pos_;
        ring_view_.unflushed_bytes = &unflushed_bytes_;
        ring_view_.rpos_atomic     = &read_pos_;
        ring_view_.wpos_atomic     = &write_pos_;
        ring_view_.sleeping_atomic = &consumer_sleeping_;
        ring_view_.flush_threshold = kFlushThreshold;
        ring_view_.wake_fn         = &MtgsEngine::wake_consumer_trampoline;
        ring_view_.wake_ctx        = this;
        ring_view_.op_path1        = static_cast<uint32_t>(MtgsOp::Path1);
        ring_view_.pad_            = 0;

        worker_ = std::thread([this]() { consumer_loop(); });
        return true;
    }

    void stop() {
        ring_view_.ring = nullptr;
        if (!running_.load(std::memory_order_acquire)) {
            if (ring_) {
                std::free(ring_);
                ring_ = nullptr;
            }
            return;
        }
        push_cmd(MtgsOp::Quit, 0, 0, true);
        if (worker_.joinable()) {
            worker_.join();
        }
        running_.store(false, std::memory_order_release);
        if (ring_) {
            std::free(ring_);
            ring_ = nullptr;
        }
    }

    bool is_running() const noexcept {
        return running_.load(std::memory_order_acquire);
    }

    void sync() {
        if (!is_running()) return;
        const uint64_t seq = ++fence_sent_;
        push_cmd(MtgsOp::SyncFence, 0, seq, true);
        std::unique_lock<std::mutex> lk(fence_mtx_);
        fence_cv_.wait(lk, [&]() {
            return fence_done_.load(std::memory_order_acquire) >= seq ||
                   !running_.load(std::memory_order_acquire);
        });
    }

    void push_resize(uint32_t w, uint32_t h) {
        if (!is_running()) {
            renderer_.resize(w, h);
            return;
        }
        const uint64_t packed = (static_cast<uint64_t>(w) << 32) | static_cast<uint64_t>(h);
        push_cmd(MtgsOp::Resize, 0, packed, true);
    }

    void push_set_paused(bool paused) {
        if (!is_running()) {
            renderer_.set_paused(paused);
            return;
        }
        push_cmd(MtgsOp::SetPaused, paused ? 1u : 0u, 0, true);
    }

    // Decoupled high-Hz (>60 Hz) DISPFB1 flip presentation & VBlank suppression
    void set_suppress_vblank_present(bool suppress) noexcept {
        suppress_vblank_present_ = suppress;
    }

    void present_flip() {
        if (!is_running()) {
            real_gs_.flush_draws();
            renderer_.present_frame(real_gs_, real_gs_.current_display_info());
            return;
        }
        wait_frame_slot();
        const uint64_t fseq = ++frames_sent_;
        push_cmd(MtgsOp::PresentFlip, 0, fseq, true);
    }

    void set_on_dispfb1_write(std::function<void(uint64_t)> cb) {
        on_dispfb1_write_ = std::move(cb);
    }

    // When MtvuEngine is the sole producer to MtgsEngine, detach EE DMAC kick from gif_proxy_
    // so MTVU thread never races on EE's Dmac instance.
    void set_mtvu_producer_mode(bool enabled) noexcept {
        proxy_machine_.dmac = enabled ? nullptr : ee_dmac_;
    }

    Gif& gif_proxy() noexcept { return gif_proxy_; }
    Gs&  gs_proxy() noexcept  { return gs_proxy_; }

    // Direct POD SPSC ring view for pure-GPR VU1 XGKICK fastpath (valid while running)
    VuMtgsRingView* ring_view() noexcept { return ring_view_.ring ? &ring_view_ : nullptr; }

    // Safe to inspect after sync() or stop()
    const Gif& real_gif() const noexcept { return real_gif_; }
    Gif&       real_gif() noexcept       { return real_gif_; }
    const Gs&  real_gs() const noexcept  { return real_gs_; }
    Gs&        real_gs() noexcept        { return real_gs_; }

    // Resynchronize EE-side shadow proxies from real_gs_/real_gif_ (call ONLY after sync())
    void sync_proxies_after_load() {
        gs_proxy_.sync_from(real_gs_);
        gif_proxy_.sync_from(real_gif_);
    }

private:
    // Fast EE-side GIF A+D scanner: O(1) skip for IMAGE/REGLIST/vertex bursts,
    // intercepts SIGNAL (0x60), FINISH (0x61), and LABEL (0x62) in exact program order.
    struct GifPathScanner {
        bool     active         = false;
        uint8_t  flg            = 0;
        uint8_t  nreg           = 0;
        uint8_t  reg_idx        = 0;
        bool     has_ad         = false;
        uint16_t loop_remaining = 0;
        uint64_t regs           = 0;

        void reset() noexcept {
            active = false;
            flg = 0;
            nreg = 0;
            reg_idx = 0;
            has_ad = false;
            loop_remaining = 0;
            regs = 0;
        }

        static inline bool regs_contain_ad(uint64_t regs_hi, uint8_t nreg_val) noexcept {
            for (uint8_t r = 0; r < nreg_val; ++r) {
                if (((regs_hi >> (r * 4u)) & 0xFu) == 0xEu) return true;
            }
            return false;
        }

        template <typename Fn>
        void scan(const uint8_t* qwords, size_t qwc, Fn&& on_ctrl_reg) noexcept {
            size_t i = 0;
            while (i < qwc) {
                if (!active) {
                    uint64_t lo = 0, hi = 0;
                    std::memcpy(&lo, qwords + i * 16u, 8u);
                    std::memcpy(&hi, qwords + i * 16u + 8u, 8u);
                    ++i;
                    const uint16_t nloop = static_cast<uint16_t>(lo & 0x7FFFu);
                    if (nloop == 0u) continue;
                    flg            = static_cast<uint8_t>((lo >> 58) & 3u);
                    const uint8_t nr = static_cast<uint8_t>((lo >> 60) & 0xFu);
                    nreg           = (nr == 0u) ? 16u : nr;
                    regs           = hi;
                    loop_remaining = nloop;
                    reg_idx        = 0u;
                    has_ad         = (flg == 0u) && regs_contain_ad(regs, nreg);
                    active         = true;
                    continue;
                }

                if (flg >= 2u) {
                    // IMAGE mode: O(1) skip
                    const size_t skip = std::min<size_t>(qwc - i, loop_remaining);
                    i += skip;
                    loop_remaining = static_cast<uint16_t>(loop_remaining - skip);
                    if (loop_remaining == 0u) active = false;
                    continue;
                }

                if (flg == 1u) {
                    // REGLIST mode: cannot target SIGNAL/FINISH/LABEL (0x60..0x62); O(1) skip
                    const size_t rem_v = static_cast<size_t>(loop_remaining) * nreg - reg_idx;
                    const size_t rem_q = (rem_v + 1u) >> 1;
                    const size_t skip  = std::min<size_t>(qwc - i, rem_q);
                    i += skip;
                    const size_t consumed_v = std::min<size_t>(rem_v, skip * 2u);
                    const size_t left_v     = rem_v - consumed_v;
                    if (left_v == 0u) {
                        active = false;
                    } else {
                        loop_remaining = static_cast<uint16_t>((left_v + nreg - 1u) / nreg);
                        const size_t rem_in_loop = left_v % nreg;
                        reg_idx = (rem_in_loop == 0u) ? 0u : static_cast<uint8_t>(nreg - rem_in_loop);
                    }
                    continue;
                }

                // PACKED mode
                const size_t rem_q = static_cast<size_t>(loop_remaining) * nreg - reg_idx;
                const size_t chunk = std::min<size_t>(qwc - i, rem_q);
                if (!has_ad) {
                    // Vertex / attribute burst without A+D: O(1) skip
                    i += chunk;
                    const size_t left_q = rem_q - chunk;
                    if (left_q == 0u) {
                        active = false;
                    } else {
                        loop_remaining = static_cast<uint16_t>((left_q + nreg - 1u) / nreg);
                        const size_t rem_in_loop = left_q % nreg;
                        reg_idx = (rem_in_loop == 0u) ? 0u : static_cast<uint8_t>(nreg - rem_in_loop);
                    }
                    continue;
                }

                // PACKED mode containing A+D (typically small setup packets)
                const uint8_t* p = qwords + i * 16u;
                uint8_t  ridx = reg_idx;
                uint16_t lrem = loop_remaining;
                for (size_t k = 0; k < chunk; ++k) {
                    if (((regs >> (ridx * 4u)) & 0xFu) == 0xEu) {
                        const uint8_t gs_reg = p[8] & 0x7Fu;
                        if (gs_reg >= GsReg::SIGNAL && gs_reg <= GsReg::LABEL) {
                            uint64_t lo = 0;
                            std::memcpy(&lo, p, 8u);
                            on_ctrl_reg(gs_reg, lo);
                        }
                    }
                    p += 16u;
                    if (++ridx >= nreg) {
                        ridx = 0u;
                        --lrem;
                    }
                }
                i += chunk;
                reg_idx = ridx;
                loop_remaining = lrem;
                if (lrem == 0u) active = false;
            }
        }
    };

    class MtgsGsProxy final : public Gs {
    public:
        explicit MtgsGsProxy(MtgsEngine& owner) : Gs(nullptr), owner_(owner) {}

        void reset_local() {
            Gs::reset();
        }

        void sync_from(Gs& src) {
            Gs::reset();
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

        void apply_ad_control_reg(uint8_t reg, uint64_t val) {
            // Updates shadow CSR / SIGLBLID and fires on_irq directly on the EE thread
            Gs::write_reg(reg, val);
        }

        void write_reg(uint8_t reg, uint64_t val) override {
            if (reg >= GsReg::SIGNAL && reg <= GsReg::LABEL) {
                Gs::write_reg(reg, val);
            }
            owner_.push_cmd(MtgsOp::GsWriteReg, reg, val, false);
        }

        void write_hwreg(uint64_t val) override {
            owner_.push_cmd(MtgsOp::GsWriteHwreg, 0, val, false);
        }

        void write_hwreg_bulk(const uint64_t* words_64bit, size_t words_64bit_count) override {
            if (!words_64bit || words_64bit_count == 0) return;
            constexpr size_t kMaxWords = kMaxChunkBytes / sizeof(uint64_t);
            size_t off = 0;
            while (off < words_64bit_count) {
                const size_t n = std::min<size_t>(words_64bit_count - off, kMaxWords);
                owner_.push_payload(MtgsOp::GsWriteHwBulk, 0, 0, words_64bit + off, n * sizeof(uint64_t), false);
                off += n;
            }
        }

        uint64_t read_hwreg() override {
            owner_.sync();
            return owner_.real_gs_.read_hwreg();
        }

        void write_priv(uint32_t addr, uint64_t val) override {
            Gs::write_priv(addr, val);
            const uint16_t off = static_cast<uint16_t>(addr & 0x1FF0u);
            owner_.push_cmd(MtgsOp::GsWritePriv, off, val, false);
            if (off == GsPriv::DISPFB1 && owner_.on_dispfb1_write_) {
                owner_.on_dispfb1_write_(val);
            }
        }

        uint64_t read_priv(uint32_t addr) override {
            return Gs::read_priv(addr);
        }

        void vblank(bool odd_field) override {
            const bool suppress = owner_.suppress_vblank_present_;
            if (!suppress) {
                owner_.wait_frame_slot();
            }
            // Runs on EE thread with renderer_==nullptr: updates CSR.FIELD/VSINT,
            // raises GS INTC on EE thread, and fires on_display_flip (Cod3Patches).
            Gs::vblank(odd_field);
            const uint16_t aux = static_cast<uint16_t>((odd_field ? 1u : 0u) | (suppress ? 2u : 0u));
            const uint64_t fseq = suppress ? owner_.frames_sent_ : (++owner_.frames_sent_);
            owner_.push_cmd(MtgsOp::VBlank, aux, fseq, true);
        }

        void flush_draws() override {
            owner_.push_cmd(MtgsOp::GsFlushDraws, 0, 0, true);
        }

    private:
        MtgsEngine& owner_;
    };

    class MtgsGifProxy final : public Gif {
    public:
        MtgsGifProxy(MtgsEngine& owner, Machine& ee_machine)
            : Gif(ee_machine), owner_(owner) {}

        void reset_local() {
            Gif::reset();
            p2_scan_.reset();
            p3_scan_.reset();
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
            p2_scan_.reset();
            p3_scan_.reset();
            owner_.push_cmd(MtgsOp::GifReset, 0, 0, false);
        }

        uint32_t read_reg(uint32_t addr) override {
            return Gif::read_reg(addr);
        }

        void write_reg(uint32_t addr, uint32_t val) override {
            const uint32_t off = addr & 0xFFu;
            if (off == 0x00u && (val & 1u)) {
                p2_scan_.reset();
                p3_scan_.reset();
            }
            // Handles EE-side mode_/ctrl_/path3_masked_ & unmasked GIF DMA restart
            Gif::write_reg(addr, val);
            owner_.push_cmd(MtgsOp::GifWriteReg, static_cast<uint16_t>(off), val, false);
        }

        void set_path3_mask(bool masked) override {
            Gif::set_path3_mask(masked);
            owner_.push_cmd(MtgsOp::SetPath3Mask, masked ? 1u : 0u, 0, false);
        }

        void kick_path1(const uint8_t* vu1_data, uint32_t start_qword) override {
            if (!vu1_data) return;

            // Measure exact EOP-terminated packet length in vu1_data (wrapping at 1024 qwords)
            const uint32_t start = start_qword & 0x3FFu;
            uint32_t qw   = start;
            uint32_t sent = 0u;
            bool     done = false;
            while (sent < 16384u) {
                uint64_t lo = 0, hi = 0;
                std::memcpy(&lo, vu1_data + (qw << 4), 8u);
                std::memcpy(&hi, vu1_data + (qw << 4) + 8u, 8u);
                qw = (qw + 1u) & 0x3FFu;
                ++sent;

                const uint16_t nloop = static_cast<uint16_t>(lo & 0x7FFFu);
                const bool     eop   = ((lo >> 15) & 1u) != 0u;
                const uint8_t  flg   = static_cast<uint8_t>((lo >> 58) & 3u);
                const uint8_t  nr    = static_cast<uint8_t>((lo >> 60) & 0xFu);
                const uint8_t  nreg  = (nr == 0u) ? 16u : nr;

                uint32_t data_qwc = 0u;
                if (nloop > 0u) {
                    if (flg == 0u) {
                        data_qwc = static_cast<uint32_t>(nloop) * nreg;
                        if (GifPathScanner::regs_contain_ad(hi, nreg)) {
                            const uint32_t check_n = std::min<uint32_t>(data_qwc, 16384u - sent);
                            uint32_t sqw = qw;
                            uint8_t ridx = 0u;
                            for (uint32_t k = 0; k < check_n; ++k) {
                                if (((hi >> (ridx * 4u)) & 0xFu) == 0xEu) {
                                    const uint8_t* p = vu1_data + (sqw << 4);
                                    const uint8_t gs_reg = p[8] & 0x7Fu;
                                    if (gs_reg >= GsReg::SIGNAL && gs_reg <= GsReg::LABEL) {
                                        uint64_t vlo = 0;
                                        std::memcpy(&vlo, p, 8u);
                                        owner_.gs_proxy_.apply_ad_control_reg(gs_reg, vlo);
                                    }
                                }
                                sqw = (sqw + 1u) & 0x3FFu;
                                if (++ridx >= nreg) ridx = 0u;
                            }
                        }
                    } else if (flg == 1u) {
                        data_qwc = (static_cast<uint32_t>(nloop) * nreg + 1u) >> 1;
                    } else {
                        data_qwc = nloop;
                    }
                    const uint32_t step = std::min<uint32_t>(data_qwc, 16384u - sent);
                    qw   = (qw + step) & 0x3FFu;
                    sent += step;
                }
                if (eop) {
                    done = true;
                    break;
                }
            }

            if (done && sent <= 1024u) {
                const uint32_t bytes = sent * 16u;
                uint8_t* dst = owner_.begin_packet(MtgsOp::Path1, 0, 0, bytes);
                if (!dst) return;
                const uint32_t first_qwc = std::min<uint32_t>(sent, 1024u - start);
                std::memcpy(dst, vu1_data + (start << 4), first_qwc * 16u);
                if (sent > first_qwc) {
                    std::memcpy(dst + first_qwc * 16u, vu1_data, (sent - first_qwc) * 16u);
                }
                owner_.commit_packet(bytes, false);
            } else {
                // Packet wrapped past 1024 qwords or lacked EOP: snapshot full 16 KiB VU1 data_mem
                owner_.push_payload(MtgsOp::Path1Full, static_cast<uint16_t>(start), 0, vu1_data, 16384u, false);
            }
        }

        void write_path2(const uint8_t* qwords, size_t qwc) override {
            if (!qwords || qwc == 0) return;
            p2_scan_.scan(qwords, qwc, [&](uint8_t reg, uint64_t val) {
                owner_.gs_proxy_.apply_ad_control_reg(reg, val);
            });
            constexpr size_t kMaxQwc = kMaxChunkBytes / 16u;
            size_t off = 0;
            while (off < qwc) {
                const size_t n = std::min<size_t>(qwc - off, kMaxQwc);
                owner_.push_payload(MtgsOp::Path2, 0, 0, qwords + off * 16u, n * 16u, false);
                off += n;
            }
        }

        void write_path3(const uint8_t* qwords, size_t qwc) override {
            if (!qwords || qwc == 0) return;
            p3_scan_.scan(qwords, qwc, [&](uint8_t reg, uint64_t val) {
                owner_.gs_proxy_.apply_ad_control_reg(reg, val);
            });
            constexpr size_t kMaxQwc = kMaxChunkBytes / 16u;
            size_t off = 0;
            while (off < qwc) {
                const size_t n = std::min<size_t>(qwc - off, kMaxQwc);
                owner_.push_payload(MtgsOp::Path3, 0, 0, qwords + off * 16u, n * 16u, false);
                off += n;
            }
        }

        void write_fifo128(const QWord& q) override {
            write_path3(q.u8, 1u);
        }

    private:
        MtgsEngine&    owner_;
        GifPathScanner p2_scan_{};
        GifPathScanner p3_scan_{};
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

    uint8_t* begin_packet(MtgsOp op, uint16_t aux, uint64_t arg1, uint32_t payload_bytes) {
        if (!ring_ || payload_bytes > kMaxChunkBytes) return nullptr;
        const size_t aligned_payload = (static_cast<size_t>(payload_bytes) + 15u) & ~size_t(15u);
        const size_t total           = sizeof(MtgsHeader) + aligned_payload;
        const size_t offset          = static_cast<size_t>(local_write_pos_ & kRingMask);

        if (offset + total > kRingSize) {
            const size_t tail = kRingSize - offset;
            wait_ring_space(tail);
            MtgsHeader wrap{};
            wrap.op            = static_cast<uint8_t>(MtgsOp::WrapSkip);
            wrap.payload_bytes = static_cast<uint32_t>(tail - sizeof(MtgsHeader));
            std::memcpy(ring_ + offset, &wrap, sizeof(wrap));
            local_write_pos_ += tail;
            unflushed_bytes_ += tail;
        }

        wait_ring_space(total);
        const size_t pos = static_cast<size_t>(local_write_pos_ & kRingMask);
        MtgsHeader hdr{};
        hdr.op            = static_cast<uint8_t>(op);
        hdr.aux           = aux;
        hdr.payload_bytes = payload_bytes;
        hdr.arg1          = arg1;
        std::memcpy(ring_ + pos, &hdr, sizeof(hdr));
        return ring_ + pos + sizeof(MtgsHeader);
    }

    void commit_packet(uint32_t payload_bytes, bool flush_now) {
        const size_t aligned_payload = (static_cast<size_t>(payload_bytes) + 15u) & ~size_t(15u);
        const size_t total           = sizeof(MtgsHeader) + aligned_payload;
        local_write_pos_ += total;
        unflushed_bytes_ += total;
        if (flush_now || unflushed_bytes_ >= kFlushThreshold) {
            publish();
        }
    }

    void push_cmd(MtgsOp op, uint16_t aux, uint64_t arg1, bool flush_now) {
        if (!begin_packet(op, aux, arg1, 0u)) return;
        commit_packet(0u, flush_now);
    }

    void push_payload(MtgsOp op, uint16_t aux, uint64_t arg1,
                      const void* data, size_t bytes, bool flush_now) {
        const uint32_t b32 = static_cast<uint32_t>(bytes);
        uint8_t* dst = begin_packet(op, aux, arg1, b32);
        if (!dst) return;
        if (bytes > 0u) {
            std::memcpy(dst, data, bytes);
        }
        commit_packet(b32, flush_now);
    }

    void wake_consumer_fast() noexcept {
        wake_seq_.fetch_add(1u, std::memory_order_release);
        wake_seq_.notify_one();
    }

    static void wake_consumer_trampoline(void* ctx) {
        if (!ctx) return;
        static_cast<MtgsEngine*>(ctx)->wake_consumer_fast();
    }

    void publish() {
        write_pos_.store(local_write_pos_, std::memory_order_seq_cst);
        unflushed_bytes_ = 0;
        if (__builtin_expect(consumer_sleeping_.load(std::memory_order_seq_cst), 0)) {
            wake_consumer_fast();
        }
    }

    void wait_frame_slot() {
        if (frames_sent_ - frames_done_.load(std::memory_order_acquire) < kMaxFramesInFlight) {
            return;
        }
        publish();
        std::unique_lock<std::mutex> lk(frame_mtx_);
        frame_cv_.wait(lk, [&]() {
            return (frames_sent_ - frames_done_.load(std::memory_order_acquire) < kMaxFramesInFlight) ||
                   !running_.load(std::memory_order_acquire);
        });
    }

    void consumer_loop() {
#ifdef __APPLE__
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
        uint64_t local_read_pos = 0;
        size_t   unreleased     = 0;

        for (;;) {
            uint64_t wpos = write_pos_.load(std::memory_order_acquire);
            if (local_read_pos == wpos) {
                if (unreleased > 0) {
                    read_pos_.store(local_read_pos, std::memory_order_release);
                    unreleased = 0;
                }
                // Short 64-iter micro-spin before lock-free ulock_wait so intra-frame bursts wake in nanoseconds
                bool got_work = false;
                for (int s = 0; s < 64; ++s) {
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
                        wake_seq_.wait(seen_seq, std::memory_order_acquire);
                    }
                    consumer_sleeping_.store(false, std::memory_order_relaxed);
                    wpos = write_pos_.load(std::memory_order_acquire);
                }
            }

            while (local_read_pos < wpos) {
                const size_t pos = static_cast<size_t>(local_read_pos & kRingMask);
                MtgsHeader hdr{};
                std::memcpy(&hdr, ring_ + pos, sizeof(hdr));
                const uint8_t* payload = ring_ + pos + sizeof(MtgsHeader);
                const size_t aligned_payload = (static_cast<size_t>(hdr.payload_bytes) + 15u) & ~size_t(15u);
                const size_t total           = sizeof(MtgsHeader) + aligned_payload;

                switch (static_cast<MtgsOp>(hdr.op)) {
                    case MtgsOp::WrapSkip:
                        break;
                    case MtgsOp::Path1:
                        real_gif_.kick_path1(payload, 0u);
                        break;
                    case MtgsOp::Path1Full:
                        real_gif_.kick_path1(payload, hdr.aux);
                        break;
                    case MtgsOp::Path2:
                        real_gif_.write_path2(payload, hdr.payload_bytes >> 4);
                        break;
                    case MtgsOp::Path3:
                        real_gif_.write_path3(payload, hdr.payload_bytes >> 4);
                        break;
                    case MtgsOp::GifReset:
                        real_gif_.reset();
                        break;
                    case MtgsOp::GifWriteReg:
                        real_gif_.write_reg(0x10003000u | hdr.aux, static_cast<uint32_t>(hdr.arg1));
                        break;
                    case MtgsOp::SetPath3Mask:
                        real_gif_.set_path3_mask(hdr.aux != 0u);
                        break;
                    case MtgsOp::GsWriteReg:
                        real_gs_.write_reg(static_cast<uint8_t>(hdr.aux), hdr.arg1);
                        break;
                    case MtgsOp::GsWriteHwreg:
                        real_gs_.write_hwreg(hdr.arg1);
                        break;
                    case MtgsOp::GsWriteHwBulk:
                        real_gs_.write_hwreg_bulk(reinterpret_cast<const uint64_t*>(payload),
                                                  hdr.payload_bytes >> 3);
                        break;
                    case MtgsOp::GsWritePriv:
                        real_gs_.write_priv(hdr.aux, hdr.arg1);
                        break;
                    case MtgsOp::GsFlushDraws:
                        real_gs_.flush_draws();
                        break;
                    case MtgsOp::VBlank:
                        if ((hdr.aux & 2u) != 0u) {
                            // High-Hz DISPFB1 flip already presented: flush draws, update CSR/field, skip duplicate present
                            real_gs_.flush_draws();
                            real_gs_.attach_renderer(nullptr);
                            real_gs_.vblank((hdr.aux & 1u) != 0u);
                            real_gs_.attach_renderer(&renderer_);
                        } else {
                            real_gs_.vblank((hdr.aux & 1u) != 0u);
                            frames_done_.store(hdr.arg1, std::memory_order_release);
                            {
                                std::lock_guard<std::mutex> lk(frame_mtx_);
                                frame_cv_.notify_all();
                            }
                        }
                        break;
                    case MtgsOp::PresentFlip:
                        real_gs_.flush_draws();
                        renderer_.present_frame(real_gs_, real_gs_.current_display_info());
                        frames_done_.store(hdr.arg1, std::memory_order_release);
                        {
                            std::lock_guard<std::mutex> lk(frame_mtx_);
                            frame_cv_.notify_all();
                        }
                        break;
                    case MtgsOp::Resize:
                        renderer_.resize(static_cast<uint32_t>(hdr.arg1 >> 32),
                                         static_cast<uint32_t>(hdr.arg1 & 0xFFFFFFFFu));
                        break;
                    case MtgsOp::SetPaused:
                        renderer_.set_paused(hdr.aux != 0u);
                        break;
                    case MtgsOp::SyncFence:
                        fence_done_.store(hdr.arg1, std::memory_order_release);
                        {
                            std::lock_guard<std::mutex> lk(fence_mtx_);
                            fence_cv_.notify_all();
                        }
                        break;
                    case MtgsOp::Quit:
                        local_read_pos += total;
                        read_pos_.store(local_read_pos, std::memory_order_release);
                        // Unblock any waiters before exiting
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
                }

                local_read_pos += total;
                unreleased     += total;
                if (unreleased >= 16384u) {
                    read_pos_.store(local_read_pos, std::memory_order_release);
                    unreleased = 0;
                }
            }
            if (unreleased > 0) {
                read_pos_.store(local_read_pos, std::memory_order_release);
                unreleased = 0;
            }
        }
    }

    MetalRenderer& renderer_;
    Dmac*          ee_dmac_ = nullptr;
    Machine        proxy_machine_;
    Machine        mtgs_machine_;
    Gif            real_gif_;
    Gs             real_gs_;
    MtgsGifProxy   gif_proxy_;
    MtgsGsProxy    gs_proxy_;

    uint8_t*       ring_            = nullptr;
    uint64_t       local_write_pos_ = 0;
    uint64_t       cached_read_pos_ = 0;
    size_t         unflushed_bytes_ = 0;
    uint64_t       frames_sent_     = 0;
    uint64_t       fence_sent_      = 0;
    bool           suppress_vblank_present_ = false;
    std::function<void(uint64_t)> on_dispfb1_write_;
    VuMtgsRingView ring_view_{};

    alignas(64) std::atomic<uint64_t> write_pos_{0};
    alignas(64) std::atomic<uint64_t> read_pos_{0};
    alignas(64) std::atomic<bool>     consumer_sleeping_{false};
    alignas(64) std::atomic<uint32_t> wake_seq_{0};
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
