#include "cod3/dmac_vif_gif.hpp"
#include "cod3/gs.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <cstring>

namespace cod3 {

namespace {

// Tight inlined PACKED single-qword dispatcher (avoids per-qword virtual sink lookup!)
inline void dispatch_packed_fast(GsSink* sink, uint32_t& stq_q, uint8_t reg_desc,
                                 uint64_t lo, uint64_t hi) noexcept {
    switch (reg_desc) {
        case 0xEu: { // A+D (hottest setup / sprite format)
            const uint8_t reg_addr = static_cast<uint8_t>(hi & 0x7Fu);
            if (reg_addr != GsReg::NOP) {
                sink->write_reg(reg_addr, lo);
            }
            return;
        }
        case 0x2u: { // ST (latches Q = hi_lo32!)
            stq_q = static_cast<uint32_t>(hi);
            sink->write_reg(GsReg::ST, lo);
            return;
        }
        case 0x1u: { // RGBAQ
            const uint32_t w0 = static_cast<uint32_t>(lo);
            const uint32_t w1 = static_cast<uint32_t>(lo >> 32);
            const uint32_t w2 = static_cast<uint32_t>(hi);
            const uint32_t w3 = static_cast<uint32_t>(hi >> 32);
            const uint64_t rgbaq =
                (static_cast<uint64_t>(w0 & 0xFFu)) |
                (static_cast<uint64_t>(w1 & 0xFFu) << 8) |
                (static_cast<uint64_t>(w2 & 0xFFu) << 16) |
                (static_cast<uint64_t>(w3 & 0xFFu) << 24) |
                (static_cast<uint64_t>(stq_q) << 32);
            sink->write_reg(GsReg::RGBAQ, rgbaq);
            return;
        }
        case 0x5u: { // XYZ2 / XYZ3 (preserve full signed 32-bit VU1 FTOI4 screen coords)
            const uint32_t w0 = static_cast<uint32_t>(lo);
            const uint32_t w1 = static_cast<uint32_t>(lo >> 32);
            const uint32_t w2 = static_cast<uint32_t>(hi);
            const uint32_t w3 = static_cast<uint32_t>(hi >> 32);
            sink->submit_packed_xyz(((w3 >> 15) & 1u) == 0u, false,
                                    static_cast<int32_t>(w0), static_cast<int32_t>(w1), w2, 0u);
            return;
        }
        case 0x4u: { // XYZF2 / XYZF3 (preserve full signed 32-bit VU1 FTOI4 screen coords)
            const uint32_t w0 = static_cast<uint32_t>(lo);
            const uint32_t w1 = static_cast<uint32_t>(lo >> 32);
            const uint32_t w2 = static_cast<uint32_t>(hi);
            const uint32_t w3 = static_cast<uint32_t>(hi >> 32);
            sink->submit_packed_xyz(((w3 >> 15) & 1u) == 0u, true,
                                    static_cast<int32_t>(w0), static_cast<int32_t>(w1),
                                    (w2 >> 4) & 0xFFFFFFu, static_cast<uint8_t>((w3 >> 4) & 0xFFu));
            return;
        }
        case 0x3u: { // UV
            const uint32_t w0 = static_cast<uint32_t>(lo);
            const uint32_t w1 = static_cast<uint32_t>(lo >> 32);
            sink->write_reg(GsReg::UV,
                            static_cast<uint64_t>(w0 & 0x3FFFu) |
                            (static_cast<uint64_t>(w1 & 0x3FFFu) << 16));
            return;
        }
        case 0x0u: sink->write_reg(GsReg::PRIM, lo & 0x7FFu); return;
        case 0x6u: sink->write_reg(GsReg::TEX0_1, lo); return;
        case 0x7u: sink->write_reg(GsReg::TEX0_2, lo); return;
        case 0x8u: sink->write_reg(GsReg::CLAMP_1, lo); return;
        case 0x9u: sink->write_reg(GsReg::CLAMP_2, lo); return;
        case 0xAu: {
            const uint32_t w3 = static_cast<uint32_t>(hi >> 32);
            sink->write_reg(GsReg::FOG, static_cast<uint64_t>((w3 >> 4) & 0xFFu) << 56);
            return;
        }
        case 0xCu: { // XYZF3 (preserve full signed 32-bit VU1 FTOI4 screen coords)
            const uint32_t w0 = static_cast<uint32_t>(lo);
            const uint32_t w1 = static_cast<uint32_t>(lo >> 32);
            const uint32_t w2 = static_cast<uint32_t>(hi);
            const uint32_t w3 = static_cast<uint32_t>(hi >> 32);
            sink->submit_packed_xyz(false, true,
                                    static_cast<int32_t>(w0), static_cast<int32_t>(w1),
                                    (w2 >> 4) & 0xFFFFFFu, static_cast<uint8_t>((w3 >> 4) & 0xFFu));
            return;
        }
        case 0xDu: { // XYZ3 (preserve full signed 32-bit VU1 FTOI4 screen coords)
            const uint32_t w0 = static_cast<uint32_t>(lo);
            const uint32_t w1 = static_cast<uint32_t>(lo >> 32);
            const uint32_t w2 = static_cast<uint32_t>(hi);
            sink->submit_packed_xyz(false, false,
                                    static_cast<int32_t>(w0), static_cast<int32_t>(w1), w2, 0u);
            return;
        }
        case 0xFu:
        default:
            return;
    }
}

inline void load_qword_u64(const uint8_t* p, uint64_t& lo, uint64_t& hi) noexcept {
    std::memcpy(&lo, p, 8);
    std::memcpy(&hi, p + 8, 8);
}

inline void parse_gif_tag(GsSink* sink, GifTagState& tag, uint64_t lo, uint64_t hi, uint64_t& total_tags) noexcept {
    tag.nloop          = static_cast<uint16_t>(lo & 0x7FFFu);
    tag.eop            = ((lo >> 15) & 1u) != 0u;
    tag.pre            = ((lo >> 46) & 1u) != 0u;
    tag.prim           = static_cast<uint16_t>((lo >> 47) & 0x7FFu);
    tag.flg            = static_cast<uint8_t>((lo >> 58) & 3u);
    const uint8_t nr   = static_cast<uint8_t>((lo >> 60) & 0xFu);
    tag.nreg           = (nr == 0u) ? 16u : nr;
    tag.regs           = hi;
    tag.loop_remaining = tag.nloop;
    tag.reg_idx        = 0u;
    tag.reglist_odd    = false;
    total_tags++;

    if (tag.pre && (tag.flg == 0u || tag.flg == 1u) && sink) {
        sink->write_reg(GsReg::PRIM, tag.prim);
    }

    tag.active = (tag.nloop > 0u);
}

// High-speed burst processor for an active GifTagState over a contiguous slice of `avail_qwc` qwords!
// Returns exact number of qwords consumed from `ptr`.
size_t process_active_burst(GsSink* sink, GifTagState& tag, const uint8_t* ptr, size_t avail_qwc) noexcept {
    if (!tag.active || avail_qwc == 0u) return 0u;

    // 1. IMAGE mode (bulk HWREG upload)
    if (tag.flg == 2u || tag.flg == 3u) {
        const size_t chunk = std::min<size_t>(tag.loop_remaining, avail_qwc);
        if (sink) {
            if ((reinterpret_cast<uintptr_t>(ptr) & 7u) == 0u) {
                sink->write_hwreg_bulk(reinterpret_cast<const uint64_t*>(ptr), chunk * 2u);
            } else {
                // Copy into 8-byte-aligned stack staging buffer so Gs::write_hwreg_bulk fast-path still fires!
                uint64_t tmp[64];
                const uint8_t* p = ptr;
                size_t left = chunk;
                while (left > 0u) {
                    const size_t batch = std::min<size_t>(left, 32u);
                    std::memcpy(tmp, p, batch * 16u);
                    sink->write_hwreg_bulk(tmp, batch * 2u);
                    p    += batch * 16u;
                    left -= batch;
                }
            }
        }
        tag.loop_remaining = static_cast<uint16_t>(tag.loop_remaining - chunk);
        if (tag.loop_remaining == 0u) tag.active = false;
        return chunk;
    }

    // 2. PACKED mode
    if (tag.flg == 0u) {
        const uint8_t  nreg = tag.nreg;
        const uint64_t regs = tag.regs;

        // 2a. Specialized A+D burst (NREG=1, REGS[0]=0xE) — GS state/VQ setup!
        if (nreg == 1u && (regs & 0xFu) == 0xEu) {
            const size_t chunk = std::min<size_t>(tag.loop_remaining, avail_qwc);
            if (sink) {
                const uint8_t* p = ptr;
                for (size_t i = 0; i < chunk; ++i) {
                    uint64_t lo, hi;
                    load_qword_u64(p, lo, hi);
                    p += 16u;
                    const uint8_t reg_addr = static_cast<uint8_t>(hi & 0x7Fu);
                    if (__builtin_expect(reg_addr != GsReg::NOP, 1)) {
                        sink->write_reg(reg_addr, lo);
                    }
                }
            }
            tag.loop_remaining = static_cast<uint16_t>(tag.loop_remaining - chunk);
            if (tag.loop_remaining == 0u) tag.active = false;
            return chunk;
        }

        // 2b. Specialized 3-reg COD3 textured vertex loop: ST(2) -> RGBAQ(1) -> XYZ2(5) or XYZF2(4)!
        //     Hoists XYZF2/XYZ2 branch out of inner loop, uses 64-bit shift-reduced packing,
        //     branchless ADC register selection, and 2x vertex unrolling!
        static_assert((GsReg::XYZF2 | 8u) == GsReg::XYZF3 && (GsReg::XYZF2 & 8u) == 0u);
        static_assert((GsReg::XYZ2  | 8u) == GsReg::XYZ3  && (GsReg::XYZ2  & 8u) == 0u);
        const uint32_t regs12 = static_cast<uint32_t>(regs & 0xFFFu);
        if (nreg == 3u && tag.reg_idx == 0u && (regs12 == 0x512u || regs12 == 0x412u) && avail_qwc >= 3u) {
            const size_t verts = std::min<size_t>(tag.loop_remaining, avail_qwc / 3u);
            if (sink) {
                sink->submit_packed_3reg_burst(ptr, verts, regs12 == 0x412u, tag.stq_q);
            }
            tag.loop_remaining = static_cast<uint16_t>(tag.loop_remaining - verts);
            if (tag.loop_remaining == 0u) tag.active = false;
            return verts * 3u;
        }
        const uint32_t regs8 = static_cast<uint32_t>(regs & 0xFFu);
        if (nreg == 2u && tag.reg_idx == 0u && (regs8 == 0x53u || regs8 == 0x43u) && avail_qwc >= 2u) {
            const size_t verts = std::min<size_t>(tag.loop_remaining, avail_qwc / 2u);
            if (sink) {
                sink->submit_packed_2reg_uv_xyz_burst(ptr, verts, regs8 == 0x43u);
            }
            tag.loop_remaining = static_cast<uint16_t>(tag.loop_remaining - verts);
            if (tag.loop_remaining == 0u) tag.active = false;
            return verts * 2u;
        }

        // 2c. Generic PACKED tight loop (state hoisted into CPU registers!)
        const size_t rem_q = static_cast<size_t>(tag.loop_remaining) * nreg - tag.reg_idx;
        const size_t chunk = std::min<size_t>(rem_q, avail_qwc);
        uint8_t  ridx      = tag.reg_idx;
        uint16_t lrem      = tag.loop_remaining;
        uint32_t stq_q     = tag.stq_q;
        const uint8_t* p   = ptr;

        if (sink) {
            for (size_t i = 0; i < chunk; ++i) {
                uint64_t lo, hi;
                load_qword_u64(p, lo, hi);
                p += 16u;
                const uint8_t reg_desc = static_cast<uint8_t>((regs >> (ridx * 4u)) & 0xFu);
                dispatch_packed_fast(sink, stq_q, reg_desc, lo, hi);
                if (++ridx >= nreg) {
                    ridx = 0u;
                    lrem--;
                }
            }
        } else {
            const size_t total = static_cast<size_t>(ridx) + chunk;
            lrem = static_cast<uint16_t>(lrem - total / nreg);
            ridx = static_cast<uint8_t>(total % nreg);
        }

        tag.reg_idx        = ridx;
        tag.loop_remaining = lrem;
        tag.stq_q          = stq_q;
        if (lrem == 0u) tag.active = false;
        return chunk;
    }

    // 3. REGLIST mode (2 x 64-bit register values per 128-bit qword)
    {
        const uint8_t  nreg   = tag.nreg;
        const uint64_t regs   = tag.regs;
        const size_t   rem_v  = static_cast<size_t>(tag.loop_remaining) * nreg - tag.reg_idx;
        const size_t   rem_q  = (rem_v + 1u) / 2u;
        const size_t   chunk  = std::min<size_t>(rem_q, avail_qwc);
        uint8_t        ridx   = tag.reg_idx;
        uint16_t       lrem   = tag.loop_remaining;
        const uint8_t* p      = ptr;

        for (size_t i = 0; i < chunk; ++i) {
            uint64_t words[2];
            load_qword_u64(p, words[0], words[1]);
            p += 16u;
            for (int half = 0; half < 2; ++half) {
                if (lrem == 0u) break;
                const uint8_t reg_desc = static_cast<uint8_t>((regs >> (ridx * 4u)) & 0xFu);
                if (sink && reg_desc != 0xEu && reg_desc != 0xFu) {
                    sink->write_reg(reg_desc, words[half]);
                }
                if (++ridx >= nreg) {
                    ridx = 0u;
                    lrem--;
                }
            }
        }
        tag.reg_idx        = ridx;
        tag.loop_remaining = lrem;
        if (lrem == 0u) tag.active = false;
        return chunk;
    }
}

} // namespace

Gif::Gif(Machine& m) : machine_(m) {
    reset();
}

void Gif::reset() {
    for (auto& t : path_tag_) {
        t = GifTagState{};
    }
    ctrl_         = 0u;
    mode_         = 0u;
    stat_         = 0u;
    path3_masked_ = false;
    total_qwords_ = 0u;
    total_tags_   = 0u;
}

uint32_t Gif::read_reg(uint32_t addr) {
    const uint32_t off = addr & 0xFFu;
    switch (off) {
        case 0x20u: {
            uint32_t s = 0u;
            if (mode_ & 1u)    s |= (1u << 0);
            if (path3_masked_) s |= (1u << 1);
            if (mode_ & 4u)    s |= (1u << 2);
            if (ctrl_ & 8u)    s |= (1u << 3);
            return s;
        }
        case 0x40u: return static_cast<uint32_t>(path_tag_[2].nloop | (path_tag_[2].eop ? 0x8000u : 0u));
        case 0x50u: return static_cast<uint32_t>((path_tag_[2].pre ? (1u << 14) : 0u) |
                                                 (static_cast<uint32_t>(path_tag_[2].prim) << 15) |
                                                 (static_cast<uint32_t>(path_tag_[2].flg) << 26) |
                                                 (static_cast<uint32_t>(path_tag_[2].nreg & 0xFu) << 28));
        case 0x60u: return static_cast<uint32_t>(path_tag_[2].regs & 0xFFFFFFFFu);
        case 0x70u: return static_cast<uint32_t>(path_tag_[2].regs >> 32);
        case 0x80u: return static_cast<uint32_t>(path_tag_[2].loop_remaining);
        case 0x90u: return static_cast<uint32_t>(path_tag_[2].loop_remaining);
        case 0xA0u: return static_cast<uint32_t>(path_tag_[2].nloop | (path_tag_[2].eop ? 0x8000u : 0u));
        default:    return 0u;
    }
}

void Gif::write_reg(uint32_t addr, uint32_t val) {
    const uint32_t off = addr & 0xFFu;
    switch (off) {
        case 0x00u:
            if (val & 1u) reset();
            ctrl_ = val & 8u;
            break;
        case 0x10u: {
            const bool was_masked = path3_masked();
            mode_ = val & 5u;
            if (was_masked && !path3_masked()) {
                if (machine_.dmac && machine_.dmac->is_channel_active(DmaChannelId::GIF)) {
                    machine_.dmac->run_channel(DmaChannelId::GIF);
                }
            }
            break;
        }
        default:
            break;
    }
}

void Gif::set_path3_mask(bool masked) {
    const bool was_masked = path3_masked_ || ((mode_ & 1u) != 0u);
    path3_masked_ = masked;
    const bool now_masked = path3_masked_ || ((mode_ & 1u) != 0u);
    if (was_masked && !now_masked) {
        if (machine_.dmac && machine_.dmac->is_channel_active(DmaChannelId::GIF)) {
            machine_.dmac->run_channel(DmaChannelId::GIF);
        }
    }
}

void Gif::kick_path1(const uint8_t* vu1_data, uint32_t start_qword) {
    if (!vu1_data) return;

    GsSink* const sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);
    GifTagState& tag   = path_tag_[0];
    tag.active         = false;
    tag.eop            = false;

    uint32_t qw   = start_qword & 0x3FFu;
    uint32_t sent = 0u;
    while (sent < 16384u) {
        if (tag.active) {
            const uint32_t before_wrap = std::min<uint32_t>(1024u - qw, 16384u - sent);
            const size_t consumed = process_active_burst(sink, tag, vu1_data + (qw << 4), before_wrap);
            qw            = (qw + static_cast<uint32_t>(consumed)) & 0x3FFu;
            sent         += static_cast<uint32_t>(consumed);
            total_qwords_ += consumed;
            if (!tag.active && tag.eop) break;
            continue;
        }

        uint64_t lo = 0ULL, hi = 0ULL;
        load_qword_u64(vu1_data + (qw << 4), lo, hi);
        qw = (qw + 1u) & 0x3FFu;
        sent++;
        total_qwords_++;

        parse_gif_tag(sink, tag, lo, hi, total_tags_);
        if (!tag.active && tag.eop) break;
    }
}

void Gif::write_path2(const uint8_t* qwords, size_t qwc) {
    if (!qwords || qwc == 0) return;

    GsSink* const sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);
    GifTagState& tag   = path_tag_[1];

    size_t i = 0;
    while (i < qwc) {
        if (tag.active) {
            const size_t consumed = process_active_burst(sink, tag, qwords + i * 16u, qwc - i);
            i             += consumed;
            total_qwords_ += consumed;
            continue;
        }

        uint64_t lo = 0ULL, hi = 0ULL;
        load_qword_u64(qwords + i * 16u, lo, hi);
        ++i;
        total_qwords_++;
        parse_gif_tag(sink, tag, lo, hi, total_tags_);
    }
}

void Gif::write_path3(const uint8_t* qwords, size_t qwc) {
    if (!qwords || qwc == 0) return;

    GsSink* const sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);
    GifTagState& tag   = path_tag_[2];

    size_t i = 0;
    while (i < qwc) {
        if (tag.active) {
            const size_t consumed = process_active_burst(sink, tag, qwords + i * 16u, qwc - i);
            i             += consumed;
            total_qwords_ += consumed;
            continue;
        }

        uint64_t lo = 0ULL, hi = 0ULL;
        load_qword_u64(qwords + i * 16u, lo, hi);
        ++i;
        total_qwords_++;
        parse_gif_tag(sink, tag, lo, hi, total_tags_);
    }
}

void Gif::write_fifo128(const QWord& q) {
    write_path3(q.u8, 1u);
}

void Gif::feed_qword(GifPath /*path*/, GifTagState& tag, uint64_t lo, uint64_t hi) {
    total_qwords_++;
    GsSink* const sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);

    if (!tag.active) {
        tag.nloop          = static_cast<uint16_t>(lo & 0x7FFFu);
        tag.eop            = ((lo >> 15) & 1u) != 0u;
        tag.pre            = ((lo >> 46) & 1u) != 0u;
        tag.prim           = static_cast<uint16_t>((lo >> 47) & 0x7FFu);
        tag.flg            = static_cast<uint8_t>((lo >> 58) & 3u);
        const uint8_t nr   = static_cast<uint8_t>((lo >> 60) & 0xFu);
        tag.nreg           = (nr == 0u) ? 16u : nr;
        tag.regs           = hi;
        tag.loop_remaining = tag.nloop;
        tag.reg_idx        = 0u;
        tag.reglist_odd    = false;
        total_tags_++;

        if (tag.pre && (tag.flg == 0u || tag.flg == 1u) && sink) {
            sink->write_reg(GsReg::PRIM, tag.prim);
        }

        tag.active = (tag.nloop > 0u);
        return;
    }

    switch (tag.flg) {
        case 0u: {
            const uint8_t reg_desc = static_cast<uint8_t>((tag.regs >> (tag.reg_idx * 4u)) & 0xFu);
            dispatch_packed(tag, reg_desc, lo, hi);
            tag.reg_idx++;
            if (tag.reg_idx >= tag.nreg) {
                tag.reg_idx = 0u;
                tag.loop_remaining--;
                if (tag.loop_remaining == 0u) tag.active = false;
            }
            break;
        }
        case 1u: {
            const uint64_t vals[2] = {lo, hi};
            for (int half = 0; half < 2; ++half) {
                if (!tag.active) break;
                const uint8_t reg_desc = static_cast<uint8_t>((tag.regs >> (tag.reg_idx * 4u)) & 0xFu);
                dispatch_reglist(reg_desc, vals[half]);
                tag.reg_idx++;
                if (tag.reg_idx >= tag.nreg) {
                    tag.reg_idx = 0u;
                    tag.loop_remaining--;
                    if (tag.loop_remaining == 0u) tag.active = false;
                }
            }
            break;
        }
        case 2u:
        case 3u: {
            if (sink) {
                const uint64_t pair[2] = {lo, hi};
                sink->write_hwreg_bulk(pair, 2u);
            }
            tag.loop_remaining--;
            if (tag.loop_remaining == 0u) tag.active = false;
            break;
        }
    }
}

void Gif::dispatch_packed(GifTagState& tag, uint8_t reg_desc, uint64_t lo, uint64_t hi) {
    GsSink* const sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);
    if (!sink) return;
    dispatch_packed_fast(sink, tag.stq_q, reg_desc, lo, hi);
}

void Gif::dispatch_reglist(uint8_t reg_desc, uint64_t val) {
    GsSink* const sink = machine_.gs_sink ? machine_.gs_sink : static_cast<GsSink*>(machine_.gs);
    if (!sink) return;
    if (reg_desc == 0xEu || reg_desc == 0xFu) return;
    sink->write_reg(reg_desc, val);
}

void Gif::save_state(StateWriter& w) const {
    w.write_u32(1u); // GIF state version
    for (const auto& t : path_tag_) {
        w.write_u16(t.nloop);
        w.write_bool(t.eop);
        w.write_bool(t.pre);
        w.write_u16(t.prim);
        w.write_u8(t.flg);
        w.write_u8(t.nreg);
        w.write_u64(t.regs);
        w.write_u16(t.loop_remaining);
        w.write_u8(t.reg_idx);
        w.write_bool(t.active);
        w.write_bool(t.reglist_odd);
        w.write_u32(t.stq_q);
    }
    w.write_u32(ctrl_);
    w.write_u32(mode_);
    w.write_u32(stat_);
    w.write_bool(path3_masked_);
    w.write_u64(total_qwords_);
    w.write_u64(total_tags_);
}

bool Gif::load_state(StateReader& r) {
    const uint32_t ver = r.read_u32();
    if (!r.ok() || ver != 1u) return false;

    GifTagState tmp_tags[3]{};
    for (auto& t : tmp_tags) {
        t.nloop          = r.read_u16();
        t.eop            = r.read_bool();
        t.pre            = r.read_bool();
        t.prim           = r.read_u16();
        t.flg            = r.read_u8();
        t.nreg           = r.read_u8();
        t.regs           = r.read_u64();
        t.loop_remaining = r.read_u16();
        t.reg_idx        = r.read_u8();
        t.active         = r.read_bool();
        t.reglist_odd    = r.read_bool();
        t.stq_q          = r.read_u32();
        if (!r.ok() || t.flg > 3u || t.nreg > 16u || t.reg_idx > 16u ||
            (t.active && t.nreg == 0u)) {
            return false;
        }
    }
    const uint32_t ctrl   = r.read_u32();
    const uint32_t mode   = r.read_u32();
    const uint32_t stat   = r.read_u32();
    const bool     p3m    = r.read_bool();
    const uint64_t tq     = r.read_u64();
    const uint64_t tt     = r.read_u64();
    if (!r.ok()) return false;

    for (size_t i = 0; i < 3u; ++i) path_tag_[i] = tmp_tags[i];
    ctrl_         = ctrl;
    mode_         = mode;
    stat_         = stat;
    path3_masked_ = p3m;
    total_qwords_ = tq;
    total_tags_   = tt;
    return true;
}

} // namespace cod3
