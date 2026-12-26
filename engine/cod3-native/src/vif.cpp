#include "cod3/dmac_vif_gif.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/savestate.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <arm_neon.h>
#include <array>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <unordered_map>

namespace cod3 {

namespace {

// RAII VU FPCR batching guard: eliminates 2x serializing MSR FPCR per MSCAL/MSCNT across
// VIF1 DMA chains in MTGS mode (active ONLY when VU1 MTGS ring is live so --no-mtgs Gs
// synchronous float math retains exact host RN rounding!).
struct ScopedVuFpcr {
    uint64_t saved_fpcr = 0;
    bool     changed    = false;

    explicit ScopedVuFpcr(bool enable) noexcept {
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

    ~ScopedVuFpcr() noexcept {
#if defined(__aarch64__)
        if (changed) {
            asm volatile("msr fpcr, %0" : : "r"(saved_fpcr) : "memory");
        }
#endif
    }

    ScopedVuFpcr(const ScopedVuFpcr&) = delete;
    ScopedVuFpcr& operator=(const ScopedVuFpcr&) = delete;
};

inline bool should_batch_vu_fpcr(const VifState& st, const Machine& machine) noexcept {
    if (st.id != 1 || !machine.vu1_state || !machine.vu1_state->mtgs_ring) return false;
    return machine.vu_jit && machine.vu_jit->is_enabled();
}

// Constexpr 256-entry byte-mask LUT (1 cache line / 64 B per STMASK byte -> 16 KiB total!)
// Eliminates build_unpack_mask_tables completely on Tier-2 masked UNPACKs even when STROW/STCOL changes!
struct alignas(64) MaskByteLutEntry {
    uint32_t and_m[4]; // mk == 0 ? ~0u : 0u
    uint32_t row_m[4]; // mk == 1 ? ~0u : 0u
    uint32_t col_m[4]; // mk == 2 ? ~0u : 0u
    uint32_t wm_m[4];  // mk != 3 ? ~0u : 0u
};

constexpr std::array<MaskByteLutEntry, 256> make_mask_byte_lut() noexcept {
    std::array<MaskByteLutEntry, 256> lut{};
    for (uint32_t m = 0; m < 256u; ++m) {
        for (uint32_t c = 0; c < 4u; ++c) {
            const uint32_t mk = (m >> (c * 2u)) & 3u;
            lut[m].and_m[c] = (mk == 0u) ? 0xFFFFFFFFu : 0u;
            lut[m].row_m[c] = (mk == 1u) ? 0xFFFFFFFFu : 0u;
            lut[m].col_m[c] = (mk == 2u) ? 0xFFFFFFFFu : 0u;
            lut[m].wm_m[c]  = (mk != 3u) ? 0xFFFFFFFFu : 0u;
        }
    }
    return lut;
}

constexpr std::array<uint8_t, 256> make_mask_byte_wp() noexcept {
    std::array<uint8_t, 256> wp{};
    for (uint32_t m = 0; m < 256u; ++m) {
        bool has = false;
        for (uint32_t c = 0; c < 4u; ++c) {
            if (((m >> (c * 2u)) & 3u) == 3u) has = true;
        }
        wp[m] = has ? 1u : 0u;
    }
    return wp;
}

alignas(64) constexpr auto kMaskByteLut   = make_mask_byte_lut();
alignas(64) constexpr auto kMaskByteHasWp = make_mask_byte_wp();

inline void execute_mscal_fast(VifState& st, Machine& machine, uint32_t byte_pc, bool is_mscnt) {
    st.itop = st.itops;
    if (st.id == 1) {
        st.top  = st.tops;
        st.dbf  = !st.dbf;
        st.tops = (st.base + (st.dbf ? st.ofst : 0u)) & 0x3FFu;
    }

    VuState* vu = (st.id == 0) ? machine.vu0_state : machine.vu1_state;
    if (!vu) return;

    vu->itop = static_cast<uint16_t>(st.itop & 0x3FFu);
    if (st.id == 1) {
        vu->top = static_cast<uint16_t>(st.top & 0x3FFu);
    }

    const uint32_t run_pc = is_mscnt ? (vu->tpc << 3) : byte_pc;
    if (machine.vu_jit && machine.vu_jit->is_enabled()) {
        machine.vu_jit->run_micro(*vu, run_pc, 4000000u);
    } else if (machine.vu_interp) {
        machine.vu_interp->run_micro(*vu, run_pc, 4000000u);
    }
}

// Precomputed per-cycle NEON mask tables — depends ONLY on (st.mask, masked, wl)!
// Decoupled from st.row / st.col / eff_mode so STROW / STCOL / STMOD==2 NEVER bust the cache!
struct UnpackMaskTables {
    uint32x4_t and_v[4];          // mk==0 ? ~0u : 0u
    uint32x4_t row_m[4];          // mk==1 ? ~0u : 0u
    uint32x4_t col_m[4];          // mk==2 ? ~0u : 0u
    uint32x4_t wmask_v[4];        // mk!=3 ? ~0u : 0u
    uint32x4_t row_sel_v[4];      // mk==0 || mk==1 ? ~0u : 0u  (for STMOD==2 & fill cycles)
    bool       has_write_prot;    // true if ANY lane in ANY active cycle has mk==3
};

// Zero-copy POD pending buffer + cached NEON UnpackMaskTables per Vif instance!
// Eliminates std::vector::__insert_with_size/__bzero AND mask-table rebuilds on STROW/STCOL.
struct VifStallBuf {
    uint32_t* buf_data      = nullptr;
    size_t    buf_size      = 0;
    size_t    buf_cap       = 0;
    size_t    pending_head  = 0;
    bool      irq_after_cmd = false;
    bool      stalled       = false;
    bool      draining      = false;
    bool      mpg_dirty     = false;

    UnpackMaskTables cached_tbl{};
    uint64_t         cached_key = UINT64_MAX;

    VifStallBuf() = default;
    ~VifStallBuf() {
        std::free(buf_data);
    }
    VifStallBuf(const VifStallBuf&) = delete;
    VifStallBuf& operator=(const VifStallBuf&) = delete;

    void clear() noexcept {
        buf_size      = 0;
        pending_head  = 0;
        irq_after_cmd = false;
        stalled       = false;
        draining      = false;
        mpg_dirty     = false;
        cached_key    = UINT64_MAX;
    }

    bool has_pending() const noexcept {
        return pending_head < buf_size;
    }

    size_t pending_count() const noexcept {
        return buf_size - pending_head;
    }

    const uint32_t* pending_ptr() const noexcept {
        return buf_data + pending_head;
    }

    void append(const uint32_t* words, size_t n) noexcept {
        if (n == 0u) return;
        if (pending_head == buf_size) {
            buf_size     = 0;
            pending_head = 0;
        } else if (pending_head > 65536u && pending_head * 2u >= buf_size) {
            const size_t rem = buf_size - pending_head;
            std::memmove(buf_data, buf_data + pending_head, rem * sizeof(uint32_t));
            buf_size     = rem;
            pending_head = 0;
        }
        const size_t need = buf_size + n;
        if (__builtin_expect(need > buf_cap, 0)) {
            size_t new_cap = (buf_cap == 0u) ? 65536u : (buf_cap * 2u);
            while (new_cap < need) new_cap *= 2u;
            uint32_t* p = static_cast<uint32_t*>(std::realloc(buf_data, new_cap * sizeof(uint32_t)));
            if (!p) return;
            buf_data = p;
            buf_cap  = new_cap;
        }
        std::memcpy(buf_data + buf_size, words, n * sizeof(uint32_t));
        buf_size = need;
    }

    void consume(size_t n) noexcept {
        pending_head += n;
        if (pending_head >= buf_size) {
            buf_size     = 0;
            pending_head = 0;
        }
    }
};

// Thread-safe, zero-lock-hot-path O(1) stall/cache lookup:
// Per-thread 2-slot inline pointer cache (1 pointer compare, ZERO hash/mutex in steady state!)
// backed by a mutex-guarded node-stable map when multiple Vif instances/threads coexist (MTVU).
struct VifFastSlot {
    const Vif*   owner = nullptr;
    VifStallBuf* buf   = nullptr;
};

thread_local VifFastSlot tls_vif_fast[2];
std::mutex g_vif_stall_mtx;
std::unordered_map<const Vif*, VifStallBuf> g_vif_stall_map;

inline VifStallBuf& stall_buf_for(const Vif* vif, int id) {
    VifFastSlot& slot = tls_vif_fast[id & 1];
    if (__builtin_expect(slot.owner == vif && slot.buf != nullptr, 1)) {
        return *slot.buf;
    }
    VifStallBuf* bptr = nullptr;
    {
        std::lock_guard<std::mutex> lk(g_vif_stall_mtx);
        bptr = &g_vif_stall_map[vif];
    }
    slot.owner = vif;
    slot.buf   = bptr;
    return *bptr;
}

inline uint32_t unpack_elem_bytes(uint32_t vn, uint32_t vl) noexcept {
    if (vn == 3u && vl == 3u) return 2u; // V4-5 (RGBA5551 = 16 bits)
    const uint32_t comps = vn + 1u;      // 1..4
    const uint32_t csize = 4u >> vl;     // 4, 2, 1 bytes
    return comps * csize;
}

inline uint32_t decode_unpack_comp(const uint8_t* p, uint32_t vl, bool usn) noexcept {
    switch (vl) {
        case 0u: {
            uint32_t v;
            std::memcpy(&v, p, 4);
            return v;
        }
        case 1u: {
            uint16_t v;
            std::memcpy(&v, p, 2);
            return usn ? static_cast<uint32_t>(v)
                       : static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(v)));
        }
        case 2u: {
            const uint8_t v = p[0];
            return usn ? static_cast<uint32_t>(v)
                       : static_cast<uint32_t>(static_cast<int32_t>(static_cast<int8_t>(v)));
        }
        default:
            return 0u;
    }
}

inline void decode_unpack_element(const uint8_t* p, uint32_t vn, uint32_t vl, bool usn,
                                  uint32_t out_xyzw[4]) noexcept {
    if (vn == 3u && vl == 3u) {
        uint16_t v;
        std::memcpy(&v, p, 2);
        out_xyzw[0] = static_cast<uint32_t>((v & 0x001Fu) << 3);
        out_xyzw[1] = static_cast<uint32_t>(((v >> 5) & 0x001Fu) << 3);
        out_xyzw[2] = static_cast<uint32_t>(((v >> 10) & 0x001Fu) << 3);
        out_xyzw[3] = static_cast<uint32_t>(((v >> 15) & 0x0001u) << 7);
        return;
    }

    const uint32_t csize = 4u >> vl;
    switch (vn) {
        case 0u: {
            const uint32_t x = decode_unpack_comp(p, vl, usn);
            out_xyzw[0] = x; out_xyzw[1] = x; out_xyzw[2] = x; out_xyzw[3] = x;
            break;
        }
        case 1u: {
            out_xyzw[0] = decode_unpack_comp(p + 0u * csize, vl, usn);
            out_xyzw[1] = decode_unpack_comp(p + 1u * csize, vl, usn);
            out_xyzw[2] = 0u; out_xyzw[3] = 0u;
            break;
        }
        case 2u: {
            out_xyzw[0] = decode_unpack_comp(p + 0u * csize, vl, usn);
            out_xyzw[1] = decode_unpack_comp(p + 1u * csize, vl, usn);
            out_xyzw[2] = decode_unpack_comp(p + 2u * csize, vl, usn);
            out_xyzw[3] = 0u;
            break;
        }
        case 3u: {
            out_xyzw[0] = decode_unpack_comp(p + 0u * csize, vl, usn);
            out_xyzw[1] = decode_unpack_comp(p + 1u * csize, vl, usn);
            out_xyzw[2] = decode_unpack_comp(p + 2u * csize, vl, usn);
            out_xyzw[3] = decode_unpack_comp(p + 3u * csize, vl, usn);
            break;
        }
        default:
            break;
    }
}

// ============================================================================
// ARM64 NEON Unified Bulk VIF UNPACK Engine
//   Covers ALL 13 PS2 UNPACK formats (S/V2/V3/V4 x 32/16/8 + V4-5),
//   BOTH unmasked (M=0) and masked (M=1 with STMASK/ROW/COL/write-protect),
//   ALL STMOD modes (0=normal, 1=offset, 2=difference), and
//   ALL STCYCL modes (linear, skipping CL>WL, and filling CL<WL)!
// ============================================================================

template <uint32_t FMT, bool USN>
inline uint32x4_t decode_elem_neon(const uint8_t* p) noexcept {
    // Zero-stack pure-register ARM64 NEON element decoders (FMT = (vn << 2) | vl)
    if constexpr (FMT == 0u) { // S-32 (4 B)
        uint32_t x;
        std::memcpy(&x, p, 4);
        return vdupq_n_u32(x);
    } else if constexpr (FMT == 1u) { // S-16 (2 B)
        uint16_t x;
        std::memcpy(&x, p, 2);
        const uint32_t v = USN ? static_cast<uint32_t>(x)
                               : static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(x)));
        return vdupq_n_u32(v);
    } else if constexpr (FMT == 2u) { // S-8 (1 B)
        const uint32_t v = USN ? static_cast<uint32_t>(p[0])
                               : static_cast<uint32_t>(static_cast<int32_t>(static_cast<int8_t>(p[0])));
        return vdupq_n_u32(v);
    } else if constexpr (FMT == 4u) { // V2-32 (8 B)
        uint64_t q;
        std::memcpy(&q, p, 8);
        return vcombine_u32(vreinterpret_u32_u64(vcreate_u64(q)), vdup_n_u32(0u));
    } else if constexpr (FMT == 5u) { // V2-16 (4 B) — zero stack!
        uint32_t w;
        std::memcpy(&w, p, 4);
        const uint16x4_t h16 = vreinterpret_u16_u32(vset_lane_u32(w, vdup_n_u32(0u), 0));
        if constexpr (USN) {
            return vmovl_u16(h16);
        } else {
            return vreinterpretq_u32_s32(vmovl_s16(vreinterpret_s16_u16(h16)));
        }
    } else if constexpr (FMT == 6u) { // V2-8 (2 B) — zero stack!
        uint16_t h;
        std::memcpy(&h, p, 2);
        const uint8x8_t b8 = vreinterpret_u8_u16(vset_lane_u16(h, vdup_n_u16(0u), 0));
        if constexpr (USN) {
            return vmovl_u16(vget_low_u16(vmovl_u8(b8)));
        } else {
            return vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(vmovl_s8(vreinterpret_s8_u8(b8)))));
        }
    } else if constexpr (FMT == 8u) { // V3-32 (12 B) — zero stack!
        uint64_t lo;
        uint32_t z;
        std::memcpy(&lo, p, 8);
        std::memcpy(&z, p + 8, 4);
        return vcombine_u32(vreinterpret_u32_u64(vcreate_u64(lo)),
                            vset_lane_u32(z, vdup_n_u32(0u), 0));
    } else if constexpr (FMT == 9u) { // V3-16 (6 B) — zero stack!
        uint32_t w0;
        uint16_t h2;
        std::memcpy(&w0, p, 4);
        std::memcpy(&h2, p + 4, 2);
        uint16x4_t h16 = vreinterpret_u16_u32(vset_lane_u32(w0, vdup_n_u32(0u), 0));
        h16 = vset_lane_u16(h2, h16, 2);
        if constexpr (USN) {
            return vmovl_u16(h16);
        } else {
            return vreinterpretq_u32_s32(vmovl_s16(vreinterpret_s16_u16(h16)));
        }
    } else if constexpr (FMT == 10u) { // V3-8 (3 B) — zero stack!
        uint16_t h01;
        std::memcpy(&h01, p, 2);
        uint8x8_t b8 = vreinterpret_u8_u16(vset_lane_u16(h01, vdup_n_u16(0u), 0));
        b8 = vset_lane_u8(p[2], b8, 2);
        if constexpr (USN) {
            return vmovl_u16(vget_low_u16(vmovl_u8(b8)));
        } else {
            return vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(vmovl_s8(vreinterpret_s8_u8(b8)))));
        }
    } else if constexpr (FMT == 12u) { // V4-32 (16 B)
        uint32x4_t v;
        std::memcpy(&v, p, 16);
        return v;
    } else if constexpr (FMT == 13u) { // V4-16 (8 B) — zero stack!
        uint64_t q;
        std::memcpy(&q, p, 8);
        const uint16x4_t h16 = vreinterpret_u16_u64(vcreate_u64(q));
        if constexpr (USN) {
            return vmovl_u16(h16);
        } else {
            return vreinterpretq_u32_s32(vmovl_s16(vreinterpret_s16_u16(h16)));
        }
    } else if constexpr (FMT == 14u) { // V4-8 (4 B)
        uint32_t w;
        std::memcpy(&w, p, 4);
        const uint8x8_t b8 = vreinterpret_u8_u32(vdup_n_u32(w));
        if constexpr (USN) {
            const uint16x8_t h16 = vmovl_u8(b8);
            return vmovl_u16(vget_low_u16(h16));
        } else {
            const int16x8_t h16 = vmovl_s8(vreinterpret_s8_u8(b8));
            return vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h16)));
        }
    } else if constexpr (FMT == 15u) { // V4-5 (2 B) — pure-register NEON (zero stack!)
        uint16_t v;
        std::memcpy(&v, p, 2);
        static constexpr int32_t  kRShift[4] = {0, -5, -10, -15};
        static constexpr uint32_t kMask[4]   = {0x1Fu, 0x1Fu, 0x1Fu, 0x01u};
        static constexpr int32_t  kLShift[4] = {3, 3, 3, 7};
        const uint32x4_t vv = vshlq_u32(vdupq_n_u32(static_cast<uint32_t>(v)), vld1q_s32(kRShift));
        return vshlq_u32(vandq_u32(vv, vld1q_u32(kMask)), vld1q_s32(kLShift));
    } else {
        return vdupq_n_u32(0u);
    }
}

// 4-element wide NEON batch decoder for hot COD3 vertex formats (V4-8, V4-16, V3-16, V2-16, V2-8, V4-5):
//   V4-8:  1x 16B load -> 4 quadwords (64 B)
//   V4-16: 2x 16B loads -> 4 quadwords (64 B)
//   V3-16: 1x 16B + 1x 8B loads (exact 24 B, zero over-read) -> 2x TBL + widen -> 4 quadwords (64 B)
//   V2-16: 1x 16B load -> 4 quadwords (64 B)
//   V2-8:  1x 8B load -> 4 quadwords (64 B)
template <uint32_t FMT, bool USN>
inline void decode_4elems_neon(const uint8_t* p,
                               uint32x4_t& v0, uint32x4_t& v1,
                               uint32x4_t& v2, uint32x4_t& v3) noexcept {
    if constexpr (FMT == 14u) { // V4-8 (16 B -> 64 B)
        if constexpr (USN) {
            const uint8x16_t b16 = vld1q_u8(p);
            const uint16x8_t h01 = vmovl_u8(vget_low_u8(b16));
            const uint16x8_t h23 = vmovl_high_u8(b16);
            v0 = vmovl_u16(vget_low_u16(h01));
            v1 = vmovl_high_u16(h01);
            v2 = vmovl_u16(vget_low_u16(h23));
            v3 = vmovl_high_u16(h23);
        } else {
            const int8x16_t b16 = vld1q_s8(reinterpret_cast<const int8_t*>(p));
            const int16x8_t h01 = vmovl_s8(vget_low_s8(b16));
            const int16x8_t h23 = vmovl_high_s8(b16);
            v0 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h01)));
            v1 = vreinterpretq_u32_s32(vmovl_high_s16(h01));
            v2 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h23)));
            v3 = vreinterpretq_u32_s32(vmovl_high_s16(h23));
        }
    } else if constexpr (FMT == 13u) { // V4-16 (32 B -> 64 B)
        if constexpr (USN) {
            uint16x8_t h01, h23;
            std::memcpy(&h01, p, 16);
            std::memcpy(&h23, p + 16, 16);
            v0 = vmovl_u16(vget_low_u16(h01));
            v1 = vmovl_high_u16(h01);
            v2 = vmovl_u16(vget_low_u16(h23));
            v3 = vmovl_high_u16(h23);
        } else {
            int16x8_t h01, h23;
            std::memcpy(&h01, p, 16);
            std::memcpy(&h23, p + 16, 16);
            v0 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h01)));
            v1 = vreinterpretq_u32_s32(vmovl_high_s16(h01));
            v2 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h23)));
            v3 = vreinterpretq_u32_s32(vmovl_high_s16(h23));
        }
    } else if constexpr (FMT == 5u) { // V2-16 (16 B -> 64 B)
        const uint32x2_t zero2 = vdup_n_u32(0u);
        if constexpr (USN) {
            uint16x8_t h;
            std::memcpy(&h, p, 16);
            const uint32x4_t w01 = vmovl_u16(vget_low_u16(h));
            const uint32x4_t w23 = vmovl_high_u16(h);
            v0 = vcombine_u32(vget_low_u32(w01),  zero2);
            v1 = vcombine_u32(vget_high_u32(w01), zero2);
            v2 = vcombine_u32(vget_low_u32(w23),  zero2);
            v3 = vcombine_u32(vget_high_u32(w23), zero2);
        } else {
            int16x8_t h;
            std::memcpy(&h, p, 16);
            const uint32x4_t w01 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h)));
            const uint32x4_t w23 = vreinterpretq_u32_s32(vmovl_high_s16(h));
            v0 = vcombine_u32(vget_low_u32(w01),  zero2);
            v1 = vcombine_u32(vget_high_u32(w01), zero2);
            v2 = vcombine_u32(vget_low_u32(w23),  zero2);
            v3 = vcombine_u32(vget_high_u32(w23), zero2);
        }
    } else if constexpr (FMT == 9u) { // V3-16 (exact 24 B -> 64 B, zero over-read via 16B + 8B + TBL2!)
        const uint8x16_t b0 = vld1q_u8(p);
        uint64_t tail8;
        std::memcpy(&tail8, p + 16, 8);
        const uint8x16_t b1 = vreinterpretq_u8_u64(vcombine_u64(vcreate_u64(tail8), vdup_n_u64(0ULL)));
        const uint8x16x2_t tbl = {b0, b1};
        static constexpr uint8_t kIdx01[16] = {
            0, 1, 2, 3, 4, 5, 255, 255,
            6, 7, 8, 9, 10, 11, 255, 255,
        };
        static constexpr uint8_t kIdx23[16] = {
            12, 13, 14, 15, 16, 17, 255, 255,
            18, 19, 20, 21, 22, 23, 255, 255,
        };
        const uint8x16_t s01 = vqtbl2q_u8(tbl, vld1q_u8(kIdx01));
        const uint8x16_t s23 = vqtbl2q_u8(tbl, vld1q_u8(kIdx23));
        if constexpr (USN) {
            const uint16x8_t h01 = vreinterpretq_u16_u8(s01);
            const uint16x8_t h23 = vreinterpretq_u16_u8(s23);
            v0 = vmovl_u16(vget_low_u16(h01));
            v1 = vmovl_high_u16(h01);
            v2 = vmovl_u16(vget_low_u16(h23));
            v3 = vmovl_high_u16(h23);
        } else {
            const int16x8_t h01 = vreinterpretq_s16_u8(s01);
            const int16x8_t h23 = vreinterpretq_s16_u8(s23);
            v0 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h01)));
            v1 = vreinterpretq_u32_s32(vmovl_high_s16(h01));
            v2 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h23)));
            v3 = vreinterpretq_u32_s32(vmovl_high_s16(h23));
        }
    } else if constexpr (FMT == 6u) { // V2-8 (8 B -> 64 B)
        uint64_t q8;
        std::memcpy(&q8, p, 8);
        const uint32x2_t zero2 = vdup_n_u32(0u);
        if constexpr (USN) {
            const uint16x8_t h   = vmovl_u8(vreinterpret_u8_u64(vcreate_u64(q8)));
            const uint32x4_t w01 = vmovl_u16(vget_low_u16(h));
            const uint32x4_t w23 = vmovl_high_u16(h);
            v0 = vcombine_u32(vget_low_u32(w01),  zero2);
            v1 = vcombine_u32(vget_high_u32(w01), zero2);
            v2 = vcombine_u32(vget_low_u32(w23),  zero2);
            v3 = vcombine_u32(vget_high_u32(w23), zero2);
        } else {
            const int16x8_t  h   = vmovl_s8(vreinterpret_s8_u64(vcreate_u64(q8)));
            const uint32x4_t w01 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h)));
            const uint32x4_t w23 = vreinterpretq_u32_s32(vmovl_high_s16(h));
            v0 = vcombine_u32(vget_low_u32(w01),  zero2);
            v1 = vcombine_u32(vget_high_u32(w01), zero2);
            v2 = vcombine_u32(vget_low_u32(w23),  zero2);
            v3 = vcombine_u32(vget_high_u32(w23), zero2);
        }
    } else if constexpr (FMT == 4u) { // V2-32 (32 B -> 64 B)
        const uint32x4_t q01   = vld1q_u32(reinterpret_cast<const uint32_t*>(p + 0));
        const uint32x4_t q23   = vld1q_u32(reinterpret_cast<const uint32_t*>(p + 16));
        const uint32x2_t zero2 = vdup_n_u32(0u);
        v0 = vcombine_u32(vget_low_u32(q01),  zero2);
        v1 = vcombine_u32(vget_high_u32(q01), zero2);
        v2 = vcombine_u32(vget_low_u32(q23),  zero2);
        v3 = vcombine_u32(vget_high_u32(q23), zero2);
    } else if constexpr (FMT == 8u) { // V3-32 (exact 48 B -> 64 B, 0 over-read via 3x16B + EXT)
        const uint32x4_t q0 = vld1q_u32(reinterpret_cast<const uint32_t*>(p + 0));
        const uint32x4_t q1 = vld1q_u32(reinterpret_cast<const uint32_t*>(p + 16));
        const uint32x4_t q2 = vld1q_u32(reinterpret_cast<const uint32_t*>(p + 32));
        v0 = vsetq_lane_u32(0u, q0, 3);
        v1 = vsetq_lane_u32(0u, vextq_u32(q0, q1, 3), 3);
        v2 = vsetq_lane_u32(0u, vextq_u32(q1, q2, 2), 3);
        v3 = vsetq_lane_u32(0u, vextq_u32(q2, q2, 1), 3);
    } else if constexpr (FMT == 15u) { // V4-5 RGBA5551 (8 B -> 64 B, pure NEON 4x4 transpose!)
        uint64_t q8;
        std::memcpy(&q8, p, 8);
        const uint32x4_t raw = vmovl_u16(vreinterpret_u16_u64(vcreate_u64(q8)));
        const uint32x4_t m5  = vdupq_n_u32(0x1Fu);
        const uint32x4_t r   = vshlq_n_u32(vandq_u32(raw, m5), 3);
        const uint32x4_t g   = vshlq_n_u32(vandq_u32(vshrq_n_u32(raw, 5), m5), 3);
        const uint32x4_t b   = vshlq_n_u32(vandq_u32(vshrq_n_u32(raw, 10), m5), 3);
        const uint32x4_t a   = vshlq_n_u32(vshrq_n_u32(raw, 15), 7);
        const uint32x4_t rg_lo = vzip1q_u32(r, g);
        const uint32x4_t rg_hi = vzip2q_u32(r, g);
        const uint32x4_t ba_lo = vzip1q_u32(b, a);
        const uint32x4_t ba_hi = vzip2q_u32(b, a);
        v0 = vreinterpretq_u32_u64(vzip1q_u64(vreinterpretq_u64_u32(rg_lo), vreinterpretq_u64_u32(ba_lo)));
        v1 = vreinterpretq_u32_u64(vzip2q_u64(vreinterpretq_u64_u32(rg_lo), vreinterpretq_u64_u32(ba_lo)));
        v2 = vreinterpretq_u32_u64(vzip1q_u64(vreinterpretq_u64_u32(rg_hi), vreinterpretq_u64_u32(ba_hi)));
        v3 = vreinterpretq_u32_u64(vzip2q_u64(vreinterpretq_u64_u32(rg_hi), vreinterpretq_u64_u32(ba_hi)));
    }
}

// 8x NEON V2-8 (FMT=6) raw XY pairs (zero vcombine): 16B load -> 4x uint32x4_t ([x0,y0,x1,y1] ...)
template <bool USN>
inline void decode_8elems_v2_8_xy(const uint8_t* p,
                                  uint32x4_t& w01, uint32x4_t& w23,
                                  uint32x4_t& w45, uint32x4_t& w67) noexcept {
    if constexpr (USN) {
        const uint8x16_t b  = vld1q_u8(p);
        const uint16x8_t h0 = vmovl_u8(vget_low_u8(b));
        const uint16x8_t h1 = vmovl_high_u8(b);
        w01 = vmovl_u16(vget_low_u16(h0));
        w23 = vmovl_high_u16(h0);
        w45 = vmovl_u16(vget_low_u16(h1));
        w67 = vmovl_high_u16(h1);
    } else {
        const int8x16_t  b  = vld1q_s8(reinterpret_cast<const int8_t*>(p));
        const int16x8_t  h0 = vmovl_s8(vget_low_s8(b));
        const int16x8_t  h1 = vmovl_high_s8(b);
        w01 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h0)));
        w23 = vreinterpretq_u32_s32(vmovl_high_s16(h0));
        w45 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h1)));
        w67 = vreinterpretq_u32_s32(vmovl_high_s16(h1));
    }
}

// 8x NEON V2-16 (FMT=5) raw XY pairs (zero vcombine): 32B load -> 4x uint32x4_t ([x0,y0,x1,y1] ...)
template <bool USN>
inline void decode_8elems_v2_16_xy(const uint8_t* p,
                                   uint32x4_t& w01, uint32x4_t& w23,
                                   uint32x4_t& w45, uint32x4_t& w67) noexcept {
    if constexpr (USN) {
        uint16x8_t h0, h1;
        std::memcpy(&h0, p, 16);
        std::memcpy(&h1, p + 16, 16);
        w01 = vmovl_u16(vget_low_u16(h0));
        w23 = vmovl_high_u16(h0);
        w45 = vmovl_u16(vget_low_u16(h1));
        w67 = vmovl_high_u16(h1);
    } else {
        int16x8_t h0, h1;
        std::memcpy(&h0, p, 16);
        std::memcpy(&h1, p + 16, 16);
        w01 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h0)));
        w23 = vreinterpretq_u32_s32(vmovl_high_s16(h0));
        w45 = vreinterpretq_u32_s32(vmovl_s16(vget_low_s16(h1)));
        w67 = vreinterpretq_u32_s32(vmovl_high_s16(h1));
    }
}

// 4x NEON V3-16 (FMT=9) exact 24B -> 4x uint32x4_t (0 over-read via overlapping 16B loads at +0 and +8!)
template <bool USN>
inline void decode_4elems_v3_16(const uint8_t* p,
                                uint32x4_t& v0, uint32x4_t& v1,
                                uint32x4_t& v2, uint32x4_t& v3) noexcept {
    if constexpr (USN) {
        uint16x8_t h0, h1;
        std::memcpy(&h0, p + 0, 16);
        std::memcpy(&h1, p + 8, 16);
        const uint16x4_t h0l = vget_low_u16(h0), h0h = vget_high_u16(h0);
        const uint16x4_t h1l = vget_low_u16(h1), h1h = vget_high_u16(h1);
        v0 = vsetq_lane_u32(0u, vmovl_u16(h0l), 3);
        v1 = vsetq_lane_u32(0u, vmovl_u16(vext_u16(h0l, h0h, 3)), 3);
        v2 = vsetq_lane_u32(0u, vmovl_u16(vext_u16(h1l, h1h, 2)), 3);
        v3 = vsetq_lane_u32(0u, vmovl_u16(vext_u16(h1h, h1h, 1)), 3);
    } else {
        int16x8_t h0, h1;
        std::memcpy(&h0, p + 0, 16);
        std::memcpy(&h1, p + 8, 16);
        const int16x4_t h0l = vget_low_s16(h0), h0h = vget_high_s16(h0);
        const int16x4_t h1l = vget_low_s16(h1), h1h = vget_high_s16(h1);
        v0 = vsetq_lane_u32(0u, vreinterpretq_u32_s32(vmovl_s16(h0l)), 3);
        v1 = vsetq_lane_u32(0u, vreinterpretq_u32_s32(vmovl_s16(vext_s16(h0l, h0h, 3))), 3);
        v2 = vsetq_lane_u32(0u, vreinterpretq_u32_s32(vmovl_s16(vext_s16(h1l, h1h, 2))), 3);
        v3 = vsetq_lane_u32(0u, vreinterpretq_u32_s32(vmovl_s16(vext_s16(h1h, h1h, 1))), 3);
    }
}

// 8x NEON V2-8 (FMT=6): single 16B vld1q -> 8 quadwords (128 B) per iteration (#1 COD3 UNPACK!)
template <bool USN>
inline void decode_8elems_v2_8_neon(const uint8_t* p,
                                    uint32x4_t& v0, uint32x4_t& v1,
                                    uint32x4_t& v2, uint32x4_t& v3,
                                    uint32x4_t& v4, uint32x4_t& v5,
                                    uint32x4_t& v6, uint32x4_t& v7) noexcept {
    uint32x4_t w01, w23, w45, w67;
    decode_8elems_v2_8_xy<USN>(p, w01, w23, w45, w67);
    const uint32x2_t zero2 = vdup_n_u32(0u);
    v0 = vcombine_u32(vget_low_u32(w01),  zero2);
    v1 = vcombine_u32(vget_high_u32(w01), zero2);
    v2 = vcombine_u32(vget_low_u32(w23),  zero2);
    v3 = vcombine_u32(vget_high_u32(w23), zero2);
    v4 = vcombine_u32(vget_low_u32(w45),  zero2);
    v5 = vcombine_u32(vget_high_u32(w45), zero2);
    v6 = vcombine_u32(vget_low_u32(w67),  zero2);
    v7 = vcombine_u32(vget_high_u32(w67), zero2);
}

// 8x NEON generic helper for V4-8 (FMT=14), V4-16 (FMT=13), V2-16 (FMT=5), V4-5 (FMT=15)
template <uint32_t FMT, bool USN>
inline void decode_8elems_neon(const uint8_t* p,
                               uint32x4_t& v0, uint32x4_t& v1,
                               uint32x4_t& v2, uint32x4_t& v3,
                               uint32x4_t& v4, uint32x4_t& v5,
                               uint32x4_t& v6, uint32x4_t& v7) noexcept {
    if constexpr (FMT == 6u) {
        decode_8elems_v2_8_neon<USN>(p, v0, v1, v2, v3, v4, v5, v6, v7);
    } else if constexpr (FMT == 5u) {
        uint32x4_t w01, w23, w45, w67;
        decode_8elems_v2_16_xy<USN>(p, w01, w23, w45, w67);
        const uint32x2_t zero2 = vdup_n_u32(0u);
        v0 = vcombine_u32(vget_low_u32(w01),  zero2);
        v1 = vcombine_u32(vget_high_u32(w01), zero2);
        v2 = vcombine_u32(vget_low_u32(w23),  zero2);
        v3 = vcombine_u32(vget_high_u32(w23), zero2);
        v4 = vcombine_u32(vget_low_u32(w45),  zero2);
        v5 = vcombine_u32(vget_high_u32(w45), zero2);
        v6 = vcombine_u32(vget_low_u32(w67),  zero2);
        v7 = vcombine_u32(vget_high_u32(w67), zero2);
    } else {
        constexpr uint32_t STEP4 = ((FMT == 15u) ? 2u : (((FMT >> 2) + 1u) * (4u >> (FMT & 3u)))) * 4u;
        decode_4elems_neon<FMT, USN>(p,         v0, v1, v2, v3);
        decode_4elems_neon<FMT, USN>(p + STEP4, v4, v5, v6, v7);
    }
}

template <uint32_t FMT>
constexpr uint32_t fmt_elem_bytes() noexcept {
    if constexpr (FMT == 15u) return 2u;
    return ((FMT >> 2) + 1u) * (4u >> (FMT & 3u));
}

inline void build_unpack_mask_tables(const VifState& st, bool masked, uint32_t wl,
                                     UnpackMaskTables& t) noexcept {
    t.has_write_prot      = false;
    const uint32_t max_mc = (wl == 1u) ? 1u : 4u;

    for (uint32_t mc = 0; mc < 4u; ++mc) {
        const uint32_t mbyte      = masked ? ((st.mask >> (mc * 8u)) & 0xFFu) : 0u;
        const MaskByteLutEntry& e = kMaskByteLut[mbyte];
        const uint32x4_t and_v    = vld1q_u32(e.and_m);
        const uint32x4_t row_m    = vld1q_u32(e.row_m);
        t.and_v[mc]     = and_v;
        t.row_m[mc]     = row_m;
        t.col_m[mc]     = vld1q_u32(e.col_m);
        t.wmask_v[mc]   = vld1q_u32(e.wm_m);
        t.row_sel_v[mc] = vorrq_u32(and_v, row_m); // mk <= 1 ? ~0u : 0u
        if (kMaskByteHasWp[mbyte] && mc < max_mc) t.has_write_prot = true;
    }
}

inline const UnpackMaskTables& get_cached_mask_tables(const VifState& st, VifStallBuf& sb,
                                                      bool masked, uint32_t wl) noexcept {
    const uint64_t key = (static_cast<uint64_t>(masked ? st.mask : 0u) << 8) |
                         (static_cast<uint64_t>(wl == 1u ? 1u : 0u) << 1) |
                         static_cast<uint64_t>(masked);
    if (__builtin_expect(sb.cached_key != key, 0)) {
        build_unpack_mask_tables(st, masked, wl, sb.cached_tbl);
        sb.cached_key = key;
    }
    return sb.cached_tbl;
}

template <uint32_t FMT, bool USN, bool UPDATE_STATE = true>
void run_bulk_unpack_typed(VifState& st, VifStallBuf& sb, uint8_t* dmem, const uint8_t* p,
                           uint32_t elems_to_decode, bool masked, uint32_t eff_mode,
                           uint32_t start_addr_qw = 0u, uint32_t total_count = 0u) noexcept {
    constexpr uint32_t EBYTES = fmt_elem_bytes<FMT>();
    constexpr bool     HAS_4X = (FMT == 4u || FMT == 5u || FMT == 6u || FMT == 8u ||
                                 FMT == 9u || FMT == 13u || FMT == 14u || FMT == 15u);
    constexpr bool     HAS_8X = (FMT == 5u || FMT == 6u || FMT == 13u || FMT == 14u || FMT == 15u);

    const uint32_t cl     = st.cycle & 0xFFu;
    const uint32_t wl     = (st.cycle >> 8) & 0xFFu;
    const bool     fill   = (wl > 0u && cl < wl);
    const bool     linear = (wl == 0u || cl == wl);
    const uint32_t skip   = (wl > 0u && cl > wl) ? (cl - wl) : 0u;
    const uint32_t qmask  = (st.id == 0) ? 0xFFu : 0x3FFu;

    uint32_t addr        = (UPDATE_STATE ? st.unpack_addr_qw : start_addr_qw) & qmask;
    uint32_t cpos        = UPDATE_STATE ? st.unpack_cycle_pos : 0u;
    uint32_t done        = UPDATE_STATE ? st.unpack_done : 0u;
    const uint32_t count = UPDATE_STATE ? st.unpack_count : total_count;

    // ------------------------------------------------------------------------
    // FAST TIER 1: Unmasked, STMOD == 0, Linear or Skipping (NO read-modify-write!)
    // ------------------------------------------------------------------------
    if (!masked && eff_mode == 0u && !fill) {
        if constexpr (FMT == 12u) { // V4-32 contiguous memcpy fast-path!
            if (linear) {
                uint32_t left = elems_to_decode;
                while (left > 0u) {
                    const uint32_t chunk = std::min<uint32_t>(left, (qmask + 1u) - addr);
                    std::memcpy(dmem + (addr << 4), p, static_cast<size_t>(chunk) * 16u);
                    addr = (addr + chunk) & qmask;
                    p    += static_cast<size_t>(chunk) * 16u;
                    left -= chunk;
                }
                if constexpr (UPDATE_STATE) {
                    st.unpack_addr_qw = addr;
                    st.unpack_done    = done + elems_to_decode;
                    if (wl > 0u) st.unpack_cycle_pos = (cpos + elems_to_decode) % wl;
                }
                return;
            }
        }
        if (linear) {
            uint32_t i = 0;
            if constexpr (HAS_8X) {
                while (i + 8u <= elems_to_decode && addr + 8u <= qmask + 1u) {
                    uint32x4_t v0, v1, v2, v3, v4, v5, v6, v7;
                    decode_8elems_neon<FMT, USN>(p, v0, v1, v2, v3, v4, v5, v6, v7);
                    uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                    vst1q_u32(dst +  0, v0); vst1q_u32(dst +  4, v1);
                    vst1q_u32(dst +  8, v2); vst1q_u32(dst + 12, v3);
                    vst1q_u32(dst + 16, v4); vst1q_u32(dst + 20, v5);
                    vst1q_u32(dst + 24, v6); vst1q_u32(dst + 28, v7);
                    p   += EBYTES * 8u;
                    addr = (addr + 8u) & qmask;
                    i   += 8u;
                }
            }
            if constexpr (HAS_4X) {
                while (i + 4u <= elems_to_decode) {
                    if (__builtin_expect(addr + 4u > qmask + 1u, 0)) {
                        const uint32x4_t v = decode_elem_neon<FMT, USN>(p);
                        vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), v);
                        p   += EBYTES;
                        addr = (addr + 1u) & qmask;
                        ++i;
                        continue;
                    }
                    uint32x4_t v0, v1, v2, v3;
                    decode_4elems_neon<FMT, USN>(p, v0, v1, v2, v3);
                    uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                    vst1q_u32(dst +  0, v0);
                    vst1q_u32(dst +  4, v1);
                    vst1q_u32(dst +  8, v2);
                    vst1q_u32(dst + 12, v3);
                    p   += EBYTES * 4u;
                    addr = (addr + 4u) & qmask;
                    i   += 4u;
                }
            }
            for (; i < elems_to_decode; ++i) {
                const uint32x4_t v = decode_elem_neon<FMT, USN>(p);
                vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), v);
                p   += EBYTES;
                addr = (addr + 1u) & qmask;
            }
            if constexpr (UPDATE_STATE) {
                st.unpack_addr_qw = addr;
                st.unpack_done    = done + elems_to_decode;
                if (wl > 0u) st.unpack_cycle_pos = (cpos + elems_to_decode) % wl;
            }
            return;
        }
        // Skipping write (CL > WL): 8x/4x NEON fast-path for COD3 interleaved WL==1 streams!
        uint32_t i = 0;
        if constexpr (HAS_8X) {
            if (wl == 1u && cpos == 0u) {
                const size_t stride_u32 = static_cast<size_t>(cl) * 4u;
                while (i + 8u <= elems_to_decode && addr + 7u * cl <= qmask) {
                    uint32x4_t v0, v1, v2, v3, v4, v5, v6, v7;
                    decode_8elems_neon<FMT, USN>(p, v0, v1, v2, v3, v4, v5, v6, v7);
                    uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                    vst1q_u32(dst + 0u * stride_u32, v0); vst1q_u32(dst + 1u * stride_u32, v1);
                    vst1q_u32(dst + 2u * stride_u32, v2); vst1q_u32(dst + 3u * stride_u32, v3);
                    vst1q_u32(dst + 4u * stride_u32, v4); vst1q_u32(dst + 5u * stride_u32, v5);
                    vst1q_u32(dst + 6u * stride_u32, v6); vst1q_u32(dst + 7u * stride_u32, v7);
                    p   += EBYTES * 8u;
                    addr = (addr + 8u * cl) & qmask;
                    i   += 8u;
                }
            }
        }
        if constexpr (HAS_4X) {
            if (wl == 1u && cpos == 0u) {
                const size_t stride_u32 = static_cast<size_t>(cl) * 4u;
                while (i + 4u <= elems_to_decode) {
                    if (__builtin_expect(addr + 3u * cl > qmask, 0)) {
                        const uint32x4_t v = decode_elem_neon<FMT, USN>(p);
                        vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), v);
                        p   += EBYTES;
                        addr = (addr + cl) & qmask;
                        ++i;
                        continue;
                    }
                    uint32x4_t v0, v1, v2, v3;
                    decode_4elems_neon<FMT, USN>(p, v0, v1, v2, v3);
                    uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                    vst1q_u32(dst + 0u * stride_u32, v0);
                    vst1q_u32(dst + 1u * stride_u32, v1);
                    vst1q_u32(dst + 2u * stride_u32, v2);
                    vst1q_u32(dst + 3u * stride_u32, v3);
                    p   += EBYTES * 4u;
                    addr = (addr + 4u * cl) & qmask;
                    i   += 4u;
                }
            }
        }
        for (; i < elems_to_decode; ++i) {
            const uint32x4_t v = decode_elem_neon<FMT, USN>(p);
            vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), v);
            p   += EBYTES;
            addr = (addr + 1u) & qmask;
            if (++cpos >= wl) {
                addr = (addr + skip) & qmask;
                cpos = 0u;
            }
        }
        if constexpr (UPDATE_STATE) {
            st.unpack_addr_qw   = addr;
            st.unpack_cycle_pos = cpos;
            st.unpack_done      = done + elems_to_decode;
        }
        return;
    }

    // ------------------------------------------------------------------------
    // FAST TIER 2: Uniform-mask / WL=1, STMOD == 0 or 1, Linear or Skipping!
    //   Zero-rebuild 4-NEON-op setup from constexpr kMaskByteLut[m0] (bypasses
    //   get_cached_mask_tables / build_unpack_mask_tables even on STROW/STCOL!)
    // ------------------------------------------------------------------------
    if (!fill && eff_mode != 2u) {
        const uint32_t m0 = masked ? (st.mask & 0xFFu) : 0u;
        const bool uniform_cycle =
            (!masked) || (wl == 1u) ||
            (((st.mask == (m0 * 0x01010101u))) &&
             ((((m0 & 0xAAu) & ~(m0 << 1)) == 0u) ||
              (st.col[0] == st.col[1] && st.col[0] == st.col[2] && st.col[0] == st.col[3])));

        if (uniform_cycle) {
            // Ultra-fast zero-RMW 64-bit XY-only store for V2-8 / V2-16 with STMASK=0xF0/0xD0 & STMOD=0/1!
            if constexpr (FMT == 6u || FMT == 5u) {
                if ((m0 == 0xF0u || m0 == 0xD0u) && (linear || (wl == 1u && cpos == 0u))) {
                    const uint32_t   step_qw    = linear ? 1u : cl;
                    const size_t     stride_u32 = static_cast<size_t>(step_qw) * 4u;
                    const bool       write_z    = (m0 == 0xD0u);
                    const uint32_t   row_z      = st.row[2];
                    const bool       is_add_xy  = (eff_mode == 1u);
                    const uint32x2_t row2       = vld1_u32(st.row);
                    const uint32x4_t row_xy     = vcombine_u32(row2, row2);
                    uint32_t i = 0;
                    while (i + 8u <= elems_to_decode && addr + 7u * step_qw <= qmask) {
                        uint32x4_t w01, w23, w45, w67;
                        if constexpr (FMT == 6u) decode_8elems_v2_8_xy<USN>(p, w01, w23, w45, w67);
                        else                     decode_8elems_v2_16_xy<USN>(p, w01, w23, w45, w67);
                        if (is_add_xy) {
                            w01 = vaddq_u32(w01, row_xy); w23 = vaddq_u32(w23, row_xy);
                            w45 = vaddq_u32(w45, row_xy); w67 = vaddq_u32(w67, row_xy);
                        }
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1_u32(dst + 0u * stride_u32, vget_low_u32(w01));
                        vst1_u32(dst + 1u * stride_u32, vget_high_u32(w01));
                        vst1_u32(dst + 2u * stride_u32, vget_low_u32(w23));
                        vst1_u32(dst + 3u * stride_u32, vget_high_u32(w23));
                        vst1_u32(dst + 4u * stride_u32, vget_low_u32(w45));
                        vst1_u32(dst + 5u * stride_u32, vget_high_u32(w45));
                        vst1_u32(dst + 6u * stride_u32, vget_low_u32(w67));
                        vst1_u32(dst + 7u * stride_u32, vget_high_u32(w67));
                        if (write_z) {
                            dst[0u * stride_u32 + 2] = row_z; dst[1u * stride_u32 + 2] = row_z;
                            dst[2u * stride_u32 + 2] = row_z; dst[3u * stride_u32 + 2] = row_z;
                            dst[4u * stride_u32 + 2] = row_z; dst[5u * stride_u32 + 2] = row_z;
                            dst[6u * stride_u32 + 2] = row_z; dst[7u * stride_u32 + 2] = row_z;
                        }
                        p   += EBYTES * 8u;
                        addr = (addr + 8u * step_qw) & qmask;
                        i   += 8u;
                    }
                    for (; i < elems_to_decode; ++i) {
                        uint32x2_t xy = vget_low_u32(decode_elem_neon<FMT, USN>(p));
                        if (is_add_xy) xy = vadd_u32(xy, row2);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1_u32(dst, xy);
                        if (write_z) dst[2] = row_z;
                        p   += EBYTES;
                        addr = (addr + step_qw) & qmask;
                    }
                    if constexpr (UPDATE_STATE) {
                        st.unpack_addr_qw = addr;
                        st.unpack_done    = done + elems_to_decode;
                        if (wl > 0u) st.unpack_cycle_pos = linear ? ((cpos + elems_to_decode) % wl) : 0u;
                    }
                    return;
                }
            }

            // Ultra-fast unmasked STMOD == 1 (pure vaddq_u32(r, row_v), 0 mask lookup, 0 vbslq!)
            if (m0 == 0u && eff_mode == 1u && (linear || (wl == 1u && cpos == 0u))) {
                const uint32_t   step_qw    = linear ? 1u : cl;
                const size_t     stride_u32 = static_cast<size_t>(step_qw) * 4u;
                const uint32x4_t row_v      = vld1q_u32(st.row);
                uint32_t i = 0;
                if constexpr (HAS_8X) {
                    while (i + 8u <= elems_to_decode && addr + 7u * step_qw <= qmask) {
                        uint32x4_t r0, r1, r2, r3, r4, r5, r6, r7;
                        decode_8elems_neon<FMT, USN>(p, r0, r1, r2, r3, r4, r5, r6, r7);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1q_u32(dst + 0u * stride_u32, vaddq_u32(r0, row_v));
                        vst1q_u32(dst + 1u * stride_u32, vaddq_u32(r1, row_v));
                        vst1q_u32(dst + 2u * stride_u32, vaddq_u32(r2, row_v));
                        vst1q_u32(dst + 3u * stride_u32, vaddq_u32(r3, row_v));
                        vst1q_u32(dst + 4u * stride_u32, vaddq_u32(r4, row_v));
                        vst1q_u32(dst + 5u * stride_u32, vaddq_u32(r5, row_v));
                        vst1q_u32(dst + 6u * stride_u32, vaddq_u32(r6, row_v));
                        vst1q_u32(dst + 7u * stride_u32, vaddq_u32(r7, row_v));
                        p   += EBYTES * 8u;
                        addr = (addr + 8u * step_qw) & qmask;
                        i   += 8u;
                    }
                }
                if constexpr (HAS_4X) {
                    while (i + 4u <= elems_to_decode && addr + 3u * step_qw <= qmask) {
                        uint32x4_t r0, r1, r2, r3;
                        decode_4elems_neon<FMT, USN>(p, r0, r1, r2, r3);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1q_u32(dst + 0u * stride_u32, vaddq_u32(r0, row_v));
                        vst1q_u32(dst + 1u * stride_u32, vaddq_u32(r1, row_v));
                        vst1q_u32(dst + 2u * stride_u32, vaddq_u32(r2, row_v));
                        vst1q_u32(dst + 3u * stride_u32, vaddq_u32(r3, row_v));
                        p   += EBYTES * 4u;
                        addr = (addr + 4u * step_qw) & qmask;
                        i   += 4u;
                    }
                }
                for (; i < elems_to_decode; ++i) {
                    const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                    vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), vaddq_u32(raw, row_v));
                    p   += EBYTES;
                    addr = (addr + step_qw) & qmask;
                }
                if constexpr (UPDATE_STATE) {
                    st.unpack_addr_qw = addr;
                    st.unpack_done    = done + elems_to_decode;
                    if (wl > 0u) st.unpack_cycle_pos = linear ? ((cpos + elems_to_decode) % wl) : 0u;
                }
                return;
            }

            const MaskByteLutEntry& e = kMaskByteLut[m0];
            const uint32x4_t row_v = vld1q_u32(st.row);
            const uint32x4_t col_v = vdupq_n_u32(st.col[0]);
            const uint32x4_t and0  = vld1q_u32(e.and_m);
            const uint32x4_t add0  = (eff_mode == 1u) ? vandq_u32(row_v, and0) : vdupq_n_u32(0u);
            const uint32x4_t or0   = vorrq_u32(vandq_u32(row_v, vld1q_u32(e.row_m)),
                                               vandq_u32(col_v, vld1q_u32(e.col_m)));
            const bool is_add = (eff_mode == 1u);
            auto mix_lane = [&](uint32x4_t r) noexcept -> uint32x4_t {
                return is_add ? vbslq_u32(and0, vaddq_u32(r, add0), or0)
                              : vbslq_u32(and0, r, or0);
            };

            if (!kMaskByteHasWp[m0]) {
                if (linear) {
                    uint32_t i = 0;
                    if constexpr (HAS_8X) {
                        while (i + 8u <= elems_to_decode && addr + 8u <= qmask + 1u) {
                            uint32x4_t r0, r1, r2, r3, r4, r5, r6, r7;
                            decode_8elems_neon<FMT, USN>(p, r0, r1, r2, r3, r4, r5, r6, r7);
                            uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                            vst1q_u32(dst +  0, mix_lane(r0)); vst1q_u32(dst +  4, mix_lane(r1));
                            vst1q_u32(dst +  8, mix_lane(r2)); vst1q_u32(dst + 12, mix_lane(r3));
                            vst1q_u32(dst + 16, mix_lane(r4)); vst1q_u32(dst + 20, mix_lane(r5));
                            vst1q_u32(dst + 24, mix_lane(r6)); vst1q_u32(dst + 28, mix_lane(r7));
                            p   += EBYTES * 8u;
                            addr = (addr + 8u) & qmask;
                            i   += 8u;
                        }
                    }
                    if constexpr (HAS_4X) {
                        while (i + 4u <= elems_to_decode) {
                            if (__builtin_expect(addr + 4u > qmask + 1u, 0)) {
                                const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                                vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), mix_lane(raw));
                                p   += EBYTES;
                                addr = (addr + 1u) & qmask;
                                ++i;
                                continue;
                            }
                            uint32x4_t r0, r1, r2, r3;
                            decode_4elems_neon<FMT, USN>(p, r0, r1, r2, r3);
                            uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                            vst1q_u32(dst +  0, mix_lane(r0));
                            vst1q_u32(dst +  4, mix_lane(r1));
                            vst1q_u32(dst +  8, mix_lane(r2));
                            vst1q_u32(dst + 12, mix_lane(r3));
                            p   += EBYTES * 4u;
                            addr = (addr + 4u) & qmask;
                            i   += 4u;
                        }
                    }
                    for (; i < elems_to_decode; ++i) {
                        const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                        vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), mix_lane(raw));
                        p   += EBYTES;
                        addr = (addr + 1u) & qmask;
                    }
                    if constexpr (UPDATE_STATE) {
                        st.unpack_addr_qw = addr;
                        st.unpack_done    = done + elems_to_decode;
                        if (wl > 0u) st.unpack_cycle_pos = (cpos + elems_to_decode) % wl;
                    }
                    return;
                }
                uint32_t i = 0;
                if constexpr (HAS_8X) {
                    if (wl == 1u && cpos == 0u) {
                        const size_t stride_u32 = static_cast<size_t>(cl) * 4u;
                        while (i + 8u <= elems_to_decode && addr + 7u * cl <= qmask) {
                            uint32x4_t r0, r1, r2, r3, r4, r5, r6, r7;
                            decode_8elems_neon<FMT, USN>(p, r0, r1, r2, r3, r4, r5, r6, r7);
                            uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                            vst1q_u32(dst + 0u * stride_u32, mix_lane(r0));
                            vst1q_u32(dst + 1u * stride_u32, mix_lane(r1));
                            vst1q_u32(dst + 2u * stride_u32, mix_lane(r2));
                            vst1q_u32(dst + 3u * stride_u32, mix_lane(r3));
                            vst1q_u32(dst + 4u * stride_u32, mix_lane(r4));
                            vst1q_u32(dst + 5u * stride_u32, mix_lane(r5));
                            vst1q_u32(dst + 6u * stride_u32, mix_lane(r6));
                            vst1q_u32(dst + 7u * stride_u32, mix_lane(r7));
                            p   += EBYTES * 8u;
                            addr = (addr + 8u * cl) & qmask;
                            i   += 8u;
                        }
                    }
                }
                if constexpr (HAS_4X) {
                    if (wl == 1u && cpos == 0u) {
                        const size_t stride_u32 = static_cast<size_t>(cl) * 4u;
                        while (i + 4u <= elems_to_decode) {
                            if (__builtin_expect(addr + 3u * cl > qmask, 0)) {
                                const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                                vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), mix_lane(raw));
                                p   += EBYTES;
                                addr = (addr + cl) & qmask;
                                ++i;
                                continue;
                            }
                            uint32x4_t r0, r1, r2, r3;
                            decode_4elems_neon<FMT, USN>(p, r0, r1, r2, r3);
                            uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                            vst1q_u32(dst + 0u * stride_u32, mix_lane(r0));
                            vst1q_u32(dst + 1u * stride_u32, mix_lane(r1));
                            vst1q_u32(dst + 2u * stride_u32, mix_lane(r2));
                            vst1q_u32(dst + 3u * stride_u32, mix_lane(r3));
                            p   += EBYTES * 4u;
                            addr = (addr + 4u * cl) & qmask;
                            i   += 4u;
                        }
                    }
                }
                for (; i < elems_to_decode; ++i) {
                    const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                    vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), mix_lane(raw));
                    p   += EBYTES;
                    addr = (addr + 1u) & qmask;
                    if (++cpos >= wl) {
                        addr = (addr + skip) & qmask;
                        cpos = 0u;
                    }
                }
                if constexpr (UPDATE_STATE) {
                    st.unpack_addr_qw   = addr;
                    st.unpack_cycle_pos = cpos;
                    st.unpack_done      = done + elems_to_decode;
                }
                return;
            }

            const uint32x4_t wm0 = vld1q_u32(e.wm_m);
            if (linear) {
                uint32_t i = 0;
                if constexpr (HAS_8X) {
                    while (i + 8u <= elems_to_decode && addr + 8u <= qmask + 1u) {
                        uint32x4_t r0, r1, r2, r3, r4, r5, r6, r7;
                        decode_8elems_neon<FMT, USN>(p, r0, r1, r2, r3, r4, r5, r6, r7);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1q_u32(dst +  0, vbslq_u32(wm0, mix_lane(r0), vld1q_u32(dst +  0)));
                        vst1q_u32(dst +  4, vbslq_u32(wm0, mix_lane(r1), vld1q_u32(dst +  4)));
                        vst1q_u32(dst +  8, vbslq_u32(wm0, mix_lane(r2), vld1q_u32(dst +  8)));
                        vst1q_u32(dst + 12, vbslq_u32(wm0, mix_lane(r3), vld1q_u32(dst + 12)));
                        vst1q_u32(dst + 16, vbslq_u32(wm0, mix_lane(r4), vld1q_u32(dst + 16)));
                        vst1q_u32(dst + 20, vbslq_u32(wm0, mix_lane(r5), vld1q_u32(dst + 20)));
                        vst1q_u32(dst + 24, vbslq_u32(wm0, mix_lane(r6), vld1q_u32(dst + 24)));
                        vst1q_u32(dst + 28, vbslq_u32(wm0, mix_lane(r7), vld1q_u32(dst + 28)));
                        p   += EBYTES * 8u;
                        addr = (addr + 8u) & qmask;
                        i   += 8u;
                    }
                }
                if constexpr (HAS_4X) {
                    while (i + 4u <= elems_to_decode) {
                        if (__builtin_expect(addr + 4u > qmask + 1u, 0)) {
                            uint32_t* dst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                            const uint32x4_t cur = vld1q_u32(dst);
                            const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                            vst1q_u32(dst, vbslq_u32(wm0, mix_lane(raw), cur));
                            p   += EBYTES;
                            addr = (addr + 1u) & qmask;
                            ++i;
                            continue;
                        }
                        uint32x4_t r0, r1, r2, r3;
                        decode_4elems_neon<FMT, USN>(p, r0, r1, r2, r3);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        const uint32x4_t c0 = vld1q_u32(dst +  0);
                        const uint32x4_t c1 = vld1q_u32(dst +  4);
                        const uint32x4_t c2 = vld1q_u32(dst +  8);
                        const uint32x4_t c3 = vld1q_u32(dst + 12);
                        vst1q_u32(dst +  0, vbslq_u32(wm0, mix_lane(r0), c0));
                        vst1q_u32(dst +  4, vbslq_u32(wm0, mix_lane(r1), c1));
                        vst1q_u32(dst +  8, vbslq_u32(wm0, mix_lane(r2), c2));
                        vst1q_u32(dst + 12, vbslq_u32(wm0, mix_lane(r3), c3));
                        p   += EBYTES * 4u;
                        addr = (addr + 4u) & qmask;
                        i   += 4u;
                    }
                }
                for (; i < elems_to_decode; ++i) {
                    uint32_t* dst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                    const uint32x4_t cur = vld1q_u32(dst);
                    const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                    vst1q_u32(dst, vbslq_u32(wm0, mix_lane(raw), cur));
                    p   += EBYTES;
                    addr = (addr + 1u) & qmask;
                }
                if constexpr (UPDATE_STATE) {
                    st.unpack_addr_qw = addr;
                    st.unpack_done    = done + elems_to_decode;
                    if (wl > 0u) st.unpack_cycle_pos = (cpos + elems_to_decode) % wl;
                }
                return;
            }
            uint32_t i = 0;
            if constexpr (HAS_8X) {
                if (wl == 1u && cpos == 0u) {
                    const size_t stride_u32 = static_cast<size_t>(cl) * 4u;
                    while (i + 8u <= elems_to_decode && addr + 7u * cl <= qmask) {
                        uint32x4_t r0, r1, r2, r3, r4, r5, r6, r7;
                        decode_8elems_neon<FMT, USN>(p, r0, r1, r2, r3, r4, r5, r6, r7);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1q_u32(dst + 0u * stride_u32, vbslq_u32(wm0, mix_lane(r0), vld1q_u32(dst + 0u * stride_u32)));
                        vst1q_u32(dst + 1u * stride_u32, vbslq_u32(wm0, mix_lane(r1), vld1q_u32(dst + 1u * stride_u32)));
                        vst1q_u32(dst + 2u * stride_u32, vbslq_u32(wm0, mix_lane(r2), vld1q_u32(dst + 2u * stride_u32)));
                        vst1q_u32(dst + 3u * stride_u32, vbslq_u32(wm0, mix_lane(r3), vld1q_u32(dst + 3u * stride_u32)));
                        vst1q_u32(dst + 4u * stride_u32, vbslq_u32(wm0, mix_lane(r4), vld1q_u32(dst + 4u * stride_u32)));
                        vst1q_u32(dst + 5u * stride_u32, vbslq_u32(wm0, mix_lane(r5), vld1q_u32(dst + 5u * stride_u32)));
                        vst1q_u32(dst + 6u * stride_u32, vbslq_u32(wm0, mix_lane(r6), vld1q_u32(dst + 6u * stride_u32)));
                        vst1q_u32(dst + 7u * stride_u32, vbslq_u32(wm0, mix_lane(r7), vld1q_u32(dst + 7u * stride_u32)));
                        p   += EBYTES * 8u;
                        addr = (addr + 8u * cl) & qmask;
                        i   += 8u;
                    }
                }
            }
            if constexpr (HAS_4X) {
                if (wl == 1u && cpos == 0u) {
                    const size_t stride_u32 = static_cast<size_t>(cl) * 4u;
                    while (i + 4u <= elems_to_decode) {
                        if (__builtin_expect(addr + 3u * cl > qmask, 0)) {
                            uint32_t* dst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                            const uint32x4_t cur = vld1q_u32(dst);
                            const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                            vst1q_u32(dst, vbslq_u32(wm0, mix_lane(raw), cur));
                            p   += EBYTES;
                            addr = (addr + cl) & qmask;
                            ++i;
                            continue;
                        }
                        uint32x4_t r0, r1, r2, r3;
                        decode_4elems_neon<FMT, USN>(p, r0, r1, r2, r3);
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        const uint32x4_t c0 = vld1q_u32(dst + 0u * stride_u32);
                        const uint32x4_t c1 = vld1q_u32(dst + 1u * stride_u32);
                        const uint32x4_t c2 = vld1q_u32(dst + 2u * stride_u32);
                        const uint32x4_t c3 = vld1q_u32(dst + 3u * stride_u32);
                        vst1q_u32(dst + 0u * stride_u32, vbslq_u32(wm0, mix_lane(r0), c0));
                        vst1q_u32(dst + 1u * stride_u32, vbslq_u32(wm0, mix_lane(r1), c1));
                        vst1q_u32(dst + 2u * stride_u32, vbslq_u32(wm0, mix_lane(r2), c2));
                        vst1q_u32(dst + 3u * stride_u32, vbslq_u32(wm0, mix_lane(r3), c3));
                        p   += EBYTES * 4u;
                        addr = (addr + 4u * cl) & qmask;
                        i   += 4u;
                    }
                }
            }
            for (; i < elems_to_decode; ++i) {
                uint32_t* dst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                const uint32x4_t cur = vld1q_u32(dst);
                const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
                vst1q_u32(dst, vbslq_u32(wm0, mix_lane(raw), cur));
                p   += EBYTES;
                addr = (addr + 1u) & qmask;
                if (++cpos >= wl) {
                    addr = (addr + skip) & qmask;
                    cpos = 0u;
                }
            }
            if constexpr (UPDATE_STATE) {
                st.unpack_addr_qw   = addr;
                st.unpack_cycle_pos = cpos;
                st.unpack_done      = done + elems_to_decode;
            }
            return;
        }
    }

    // ------------------------------------------------------------------------
    // FAST TIER 2b: STMOD == 2 (Difference Decompression — 55% of ALL COD3 UNPACKs!)
    //   8x/4x NEON tree prefix-sum + ZERO-RMW partial stores for:
    //     - Unmasked m0==0x00 (V4-8 / V4-16 / V4-32: 8.5M elems)
    //     - V2-8 / V2-16 with m0==0xF0 (XY=DATA, ZW=WP: 8.6M elems) & m0==0xD0 (+Z=ROW: 1.8M elems)
    //     - V3-16 with m0==0xC0 (XYZ=DATA, W=WP: 1.23M elems)
    // ------------------------------------------------------------------------
    if (!fill && eff_mode == 2u && (linear || (wl == 1u && cpos == 0u))) {
        const uint32_t m0 = masked ? (st.mask & 0xFFu) : 0u;
        const bool uniform_m2 = (!masked) || (wl == 1u) || (st.mask == (m0 * 0x01010101u));
        if (uniform_m2) {
            const uint32_t step_qw    = linear ? 1u : cl;
            const size_t   stride_u32 = static_cast<size_t>(step_qw) * 4u;

            // Sub-path A: Unmasked STMOD==2 (V4-8 / V4-16 / V4-32, 8x NEON tree prefix sum!)
            if (m0 == 0u) {
                uint32x4_t row_v = vld1q_u32(st.row);
                uint32_t i = 0;
                if constexpr (HAS_8X) {
                    while (i + 8u <= elems_to_decode && addr + 7u * step_qw <= qmask) {
                        uint32x4_t r0, r1, r2, r3, r4, r5, r6, r7;
                        decode_8elems_neon<FMT, USN>(p, r0, r1, r2, r3, r4, r5, r6, r7);
                        // Parallel tree prefix-sum (cuts serial chain from 8 -> 4 cycles!)
                        const uint32x4_t s01 = vaddq_u32(r0, r1);
                        const uint32x4_t s23 = vaddq_u32(r2, r3);
                        const uint32x4_t s45 = vaddq_u32(r4, r5);
                        const uint32x4_t s67 = vaddq_u32(r6, r7);
                        const uint32x4_t p0  = vaddq_u32(row_v, r0);
                        const uint32x4_t p1  = vaddq_u32(row_v, s01);
                        const uint32x4_t p2  = vaddq_u32(p1, r2);
                        const uint32x4_t p3  = vaddq_u32(p1, s23);
                        const uint32x4_t p4  = vaddq_u32(p3, r4);
                        const uint32x4_t p5  = vaddq_u32(p3, s45);
                        const uint32x4_t p6  = vaddq_u32(p5, r6);
                        const uint32x4_t p7  = vaddq_u32(p5, s67);
                        row_v = p7;
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1q_u32(dst + 0u * stride_u32, p0);
                        vst1q_u32(dst + 1u * stride_u32, p1);
                        vst1q_u32(dst + 2u * stride_u32, p2);
                        vst1q_u32(dst + 3u * stride_u32, p3);
                        vst1q_u32(dst + 4u * stride_u32, p4);
                        vst1q_u32(dst + 5u * stride_u32, p5);
                        vst1q_u32(dst + 6u * stride_u32, p6);
                        vst1q_u32(dst + 7u * stride_u32, p7);
                        p   += EBYTES * 8u;
                        addr = (addr + 8u * step_qw) & qmask;
                        i   += 8u;
                    }
                }
                if constexpr (HAS_4X) {
                    while (i + 4u <= elems_to_decode && addr + 3u * step_qw <= qmask) {
                        uint32x4_t r0, r1, r2, r3;
                        decode_4elems_neon<FMT, USN>(p, r0, r1, r2, r3);
                        const uint32x4_t s01 = vaddq_u32(r0, r1);
                        const uint32x4_t s23 = vaddq_u32(r2, r3);
                        const uint32x4_t p0  = vaddq_u32(row_v, r0);
                        const uint32x4_t p1  = vaddq_u32(row_v, s01);
                        const uint32x4_t p2  = vaddq_u32(p1, r2);
                        const uint32x4_t p3  = vaddq_u32(p1, s23);
                        row_v = p3;
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1q_u32(dst + 0u * stride_u32, p0);
                        vst1q_u32(dst + 1u * stride_u32, p1);
                        vst1q_u32(dst + 2u * stride_u32, p2);
                        vst1q_u32(dst + 3u * stride_u32, p3);
                        p   += EBYTES * 4u;
                        addr = (addr + 4u * step_qw) & qmask;
                        i   += 4u;
                    }
                }
                for (; i < elems_to_decode; ++i) {
                    row_v = vaddq_u32(row_v, decode_elem_neon<FMT, USN>(p));
                    vst1q_u32(reinterpret_cast<uint32_t*>(dmem + (addr << 4)), row_v);
                    p   += EBYTES;
                    addr = (addr + step_qw) & qmask;
                }
                vst1q_u32(st.row, row_v);
                vst1q_u32(st.unpack_prev, row_v);
                if constexpr (UPDATE_STATE) {
                    st.unpack_addr_qw = addr;
                    st.unpack_done    = done + elems_to_decode;
                    if (wl > 0u) st.unpack_cycle_pos = linear ? ((cpos + elems_to_decode) % wl) : 0u;
                }
                return;
            }

            // Sub-path B: V2-8 / V2-16 STMOD==2 with m0==0xF0 (XY=DATA, ZW=WP) or m0==0xD0 (+Z=ROW)!
            if constexpr (FMT == 6u || FMT == 5u) {
                if (m0 == 0xF0u || m0 == 0xD0u) {
                    const bool     write_z = (m0 == 0xD0u);
                    const uint32_t row_z   = st.row[2];
                    uint32x2_t prev_xy = vld1_u32(st.row);
                    uint32_t i = 0;
                    while (i + 8u <= elems_to_decode && addr + 7u * step_qw <= qmask) {
                        uint32x4_t w01, w23, w45, w67;
                        if constexpr (FMT == 6u) decode_8elems_v2_8_xy<USN>(p, w01, w23, w45, w67);
                        else                     decode_8elems_v2_16_xy<USN>(p, w01, w23, w45, w67);
                        const uint32x2_t d0 = vget_low_u32(w01), d1 = vget_high_u32(w01);
                        const uint32x2_t d2 = vget_low_u32(w23), d3 = vget_high_u32(w23);
                        const uint32x2_t d4 = vget_low_u32(w45), d5 = vget_high_u32(w45);
                        const uint32x2_t d6 = vget_low_u32(w67), d7 = vget_high_u32(w67);
                        const uint32x2_t s01 = vadd_u32(d0, d1);
                        const uint32x2_t s23 = vadd_u32(d2, d3);
                        const uint32x2_t s45 = vadd_u32(d4, d5);
                        const uint32x2_t s67 = vadd_u32(d6, d7);
                        const uint32x2_t p0 = vadd_u32(prev_xy, d0);
                        const uint32x2_t p1 = vadd_u32(prev_xy, s01);
                        const uint32x2_t p2 = vadd_u32(p1, d2);
                        const uint32x2_t p3 = vadd_u32(p1, s23);
                        const uint32x2_t p4 = vadd_u32(p3, d4);
                        const uint32x2_t p5 = vadd_u32(p3, s45);
                        const uint32x2_t p6 = vadd_u32(p5, d6);
                        const uint32x2_t p7 = vadd_u32(p5, s67);
                        prev_xy = p7;
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1_u32(dst + 0u * stride_u32, p0);
                        vst1_u32(dst + 1u * stride_u32, p1);
                        vst1_u32(dst + 2u * stride_u32, p2);
                        vst1_u32(dst + 3u * stride_u32, p3);
                        vst1_u32(dst + 4u * stride_u32, p4);
                        vst1_u32(dst + 5u * stride_u32, p5);
                        vst1_u32(dst + 6u * stride_u32, p6);
                        vst1_u32(dst + 7u * stride_u32, p7);
                        if (write_z) {
                            dst[0u * stride_u32 + 2] = row_z; dst[1u * stride_u32 + 2] = row_z;
                            dst[2u * stride_u32 + 2] = row_z; dst[3u * stride_u32 + 2] = row_z;
                            dst[4u * stride_u32 + 2] = row_z; dst[5u * stride_u32 + 2] = row_z;
                            dst[6u * stride_u32 + 2] = row_z; dst[7u * stride_u32 + 2] = row_z;
                        }
                        p   += EBYTES * 8u;
                        addr = (addr + 8u * step_qw) & qmask;
                        i   += 8u;
                    }
                    for (; i < elems_to_decode; ++i) {
                        prev_xy = vadd_u32(prev_xy, vget_low_u32(decode_elem_neon<FMT, USN>(p)));
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1_u32(dst, prev_xy);
                        if (write_z) dst[2] = row_z;
                        p   += EBYTES;
                        addr = (addr + step_qw) & qmask;
                    }
                    vst1_u32(st.row, prev_xy);
                    vst1q_u32(st.unpack_prev, vld1q_u32(st.row));
                    if constexpr (UPDATE_STATE) {
                        st.unpack_addr_qw = addr;
                        st.unpack_done    = done + elems_to_decode;
                        if (wl > 0u) st.unpack_cycle_pos = linear ? ((cpos + elems_to_decode) % wl) : 0u;
                    }
                    return;
                }
            }

            // Sub-path C: V3-16 STMOD==2 with m0==0xC0 (XYZ=DATA, W=WP -> ZERO DMEM reads!)
            if constexpr (FMT == 9u) {
                if (m0 == 0xC0u) {
                    uint32x4_t row_v = vld1q_u32(st.row);
                    uint32_t i = 0;
                    while (i + 4u <= elems_to_decode && addr + 3u * step_qw <= qmask) {
                        uint32x4_t r0, r1, r2, r3;
                        decode_4elems_v3_16<USN>(p, r0, r1, r2, r3);
                        const uint32x4_t s01 = vaddq_u32(r0, r1);
                        const uint32x4_t s23 = vaddq_u32(r2, r3);
                        const uint32x4_t p0  = vaddq_u32(row_v, r0);
                        const uint32x4_t p1  = vaddq_u32(row_v, s01);
                        const uint32x4_t p2  = vaddq_u32(p1, r2);
                        const uint32x4_t p3  = vaddq_u32(p1, s23);
                        row_v = p3;
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1_u32(dst + 0u * stride_u32, vget_low_u32(p0)); dst[0u * stride_u32 + 2] = vgetq_lane_u32(p0, 2);
                        vst1_u32(dst + 1u * stride_u32, vget_low_u32(p1)); dst[1u * stride_u32 + 2] = vgetq_lane_u32(p1, 2);
                        vst1_u32(dst + 2u * stride_u32, vget_low_u32(p2)); dst[2u * stride_u32 + 2] = vgetq_lane_u32(p2, 2);
                        vst1_u32(dst + 3u * stride_u32, vget_low_u32(p3)); dst[3u * stride_u32 + 2] = vgetq_lane_u32(p3, 2);
                        p   += EBYTES * 4u;
                        addr = (addr + 4u * step_qw) & qmask;
                        i   += 4u;
                    }
                    for (; i < elems_to_decode; ++i) {
                        row_v = vaddq_u32(row_v, decode_elem_neon<FMT, USN>(p));
                        uint32_t* dst = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                        vst1_u32(dst, vget_low_u32(row_v));
                        dst[2] = vgetq_lane_u32(row_v, 2);
                        p   += EBYTES;
                        addr = (addr + step_qw) & qmask;
                    }
                    vst1q_u32(st.row, row_v);
                    vst1q_u32(st.unpack_prev, row_v);
                    if constexpr (UPDATE_STATE) {
                        st.unpack_addr_qw = addr;
                        st.unpack_done    = done + elems_to_decode;
                        if (wl > 0u) st.unpack_cycle_pos = linear ? ((cpos + elems_to_decode) % wl) : 0u;
                    }
                    return;
                }
            }
        }
    }

    // Tier-3 cached NEON mask tables (keyed ONLY on mask/wl; ROW/COL folded in registers!)
    const UnpackMaskTables& tbl = get_cached_mask_tables(st, sb, masked, wl);

    // ------------------------------------------------------------------------
    // FAST TIER 3: Multi-cycle STMASK (m0..m3), STMOD == 2 (difference), & CL < WL (filling)!
    // ------------------------------------------------------------------------
    auto advance_cycle = [&]() noexcept {
        addr = (addr + 1u) & qmask;
        done++;
        cpos++;
        if (fill) {
            if (cpos >= wl) cpos = 0u;
        } else if (wl > 0u && cl > wl) {
            if (cpos >= wl) {
                addr = (addr + skip) & qmask;
                cpos = 0u;
            }
        } else if (wl > 0u && cl == wl) {
            if (cpos >= wl) cpos = 0u;
        }
    };

    const uint32x4_t row_init = vld1q_u32(st.row);
    uint32x4_t col_v[4];
    for (uint32_t mc = 0; mc < 4u; ++mc) col_v[mc] = vdupq_n_u32(st.col[mc]);

    if (eff_mode != 2u) {
        const uint32x4_t zero_v = vdupq_n_u32(0u);
        uint32x4_t add_v[4], or_v[4], fill_v[4];
        for (uint32_t mc = 0; mc < 4u; ++mc) {
            add_v[mc] = (eff_mode == 1u) ? vandq_u32(row_init, tbl.and_v[mc]) : zero_v;
            or_v[mc]  = vorrq_u32(vandq_u32(row_init, tbl.row_m[mc]),
                                  vandq_u32(col_v[mc], tbl.col_m[mc]));
            if (fill) fill_v[mc] = vbslq_u32(tbl.row_sel_v[mc], row_init, col_v[mc]);
        }

        for (uint32_t i = 0; i < elems_to_decode; ++i) {
            const uint32_t mc    = (cpos < 3u) ? cpos : 3u;
            uint32_t* dst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
            const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
            const uint32x4_t val = vorrq_u32(vandq_u32(vaddq_u32(raw, add_v[mc]), tbl.and_v[mc]), or_v[mc]);
            if (tbl.has_write_prot) {
                vst1q_u32(dst, vbslq_u32(tbl.wmask_v[mc], val, vld1q_u32(dst)));
            } else {
                vst1q_u32(dst, val);
            }
            p += EBYTES;
            advance_cycle();

            if (fill) {
                while (done < count && cpos >= cl) {
                    const uint32_t fmc = (cpos < 3u) ? cpos : 3u;
                    uint32_t* fdst     = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                    if (tbl.has_write_prot) {
                        vst1q_u32(fdst, vbslq_u32(tbl.wmask_v[fmc], fill_v[fmc], vld1q_u32(fdst)));
                    } else {
                        vst1q_u32(fdst, fill_v[fmc]);
                    }
                    advance_cycle();
                }
            }
        }
        if constexpr (UPDATE_STATE) {
            st.unpack_addr_qw   = addr;
            st.unpack_cycle_pos = cpos;
            st.unpack_done      = done;
        }
        return;
    }

    // STMOD == 2 (Difference decompression — updates live row_v in NEON, ZERO cache bust!)
    uint32x4_t row_v = row_init;
    for (uint32_t i = 0; i < elems_to_decode; ++i) {
        const uint32_t mc    = (cpos < 3u) ? cpos : 3u;
        uint32_t* dst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
        const uint32x4_t raw = decode_elem_neon<FMT, USN>(p);
        row_v                = vaddq_u32(row_v, vandq_u32(raw, tbl.and_v[mc]));
        const uint32x4_t val = vbslq_u32(tbl.row_sel_v[mc], row_v, col_v[mc]);
        if (tbl.has_write_prot) {
            vst1q_u32(dst, vbslq_u32(tbl.wmask_v[mc], val, vld1q_u32(dst)));
        } else {
            vst1q_u32(dst, val);
        }
        p += EBYTES;
        advance_cycle();

        if (fill) {
            while (done < count && cpos >= cl) {
                const uint32_t fmc    = (cpos < 3u) ? cpos : 3u;
                uint32_t* fdst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                const uint32x4_t fval = vbslq_u32(tbl.row_sel_v[fmc], row_v, col_v[fmc]);
                if (tbl.has_write_prot) {
                    vst1q_u32(fdst, vbslq_u32(tbl.wmask_v[fmc], fval, vld1q_u32(fdst)));
                } else {
                    vst1q_u32(fdst, fval);
                }
                advance_cycle();
            }
        }
    }
    vst1q_u32(st.row, row_v);
    vst1q_u32(st.unpack_prev, row_v);
    if constexpr (UPDATE_STATE) {
        st.unpack_addr_qw   = addr;
        st.unpack_cycle_pos = cpos;
        st.unpack_done      = done;
    }
}

template <bool UPDATE_STATE>
inline void dispatch_unpack_fmt(VifState& st, VifStallBuf& sb, uint8_t* dmem, const uint8_t* p_src,
                                uint32_t fmt, bool usn, uint32_t elems_to_decode, bool masked,
                                uint32_t eff_md, uint32_t start_addr_qw = 0u, uint32_t total_count = 0u) noexcept {
    switch (fmt) {
        case 0u:  run_bulk_unpack_typed<0u,  false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count); break;
        case 1u:
            if (usn) run_bulk_unpack_typed<1u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<1u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 2u:
            if (usn) run_bulk_unpack_typed<2u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<2u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 4u:  run_bulk_unpack_typed<4u,  false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count); break;
        case 5u:
            if (usn) run_bulk_unpack_typed<5u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<5u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 6u:
            if (usn) run_bulk_unpack_typed<6u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<6u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 8u:  run_bulk_unpack_typed<8u,  false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count); break;
        case 9u:
            if (usn) run_bulk_unpack_typed<9u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<9u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 10u:
            if (usn) run_bulk_unpack_typed<10u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<10u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 12u: run_bulk_unpack_typed<12u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count); break;
        case 13u:
            if (usn) run_bulk_unpack_typed<13u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<13u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 14u:
            if (usn) run_bulk_unpack_typed<14u, true,  UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            else     run_bulk_unpack_typed<14u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, eff_md, start_addr_qw, total_count);
            break;
        case 15u: run_bulk_unpack_typed<15u, false, UPDATE_STATE>(st, sb, dmem, p_src, elems_to_decode, masked, 0u, start_addr_qw, total_count); break;
        default:  break;
    }
}

// High-speed unified bulk UNPACK entry point covering ALL 13 formats, M=0/1, STMOD=0/1/2, CL/WL!
// Returns exact number of 32-bit input words consumed.
size_t bulk_unpack_fast(VifState& st, VuState* vu, VifStallBuf& sb,
                        const uint32_t* src, size_t avail_words) noexcept {
    if (!vu || !vu->data_mem || st.unpack_buf_len != 0u || avail_words == 0u || st.words_remaining == 0u) {
        return 0u;
    }

    const uint32_t vn  = (st.unpack_cmd >> 2) & 3u;
    const uint32_t vl  = st.unpack_cmd & 3u;
    const uint32_t fmt = (vn << 2) | vl;
    if (vl == 3u && vn != 3u) return 0u;

    const bool     masked = ((st.unpack_cmd >> 4) & 1u) != 0u;
    const bool     usn    = ((st.unpack_imm >> 14) & 1u) != 0u;
    const bool     is_v45 = (fmt == 15u);
    const uint32_t eff_md = (is_v45 || st.mode >= 3u) ? 0u : st.mode;

    const uint32_t rem_q = (st.unpack_count > st.unpack_done) ? (st.unpack_count - st.unpack_done) : 0u;
    if (rem_q == 0u) {
        const size_t skip_w = std::min<size_t>(avail_words, st.words_remaining);
        st.words_remaining -= static_cast<uint32_t>(skip_w);
        if (st.words_remaining == 0u) {
            st.active_cmd = 0u;
            st.num        = 0u;
        }
        return skip_w;
    }

    const uint32_t cl   = st.cycle & 0xFFu;
    const uint32_t wl   = (st.cycle >> 8) & 0xFFu;
    const bool     fill = (wl > 0u && cl < wl);

    uint32_t rem_in = rem_q;
    if (fill) {
        rem_in = 0u;
        uint32_t q  = rem_q;
        uint32_t cp = st.unpack_cycle_pos;
        if (cp > 0u) {
            const uint32_t tail = std::min<uint32_t>(q, wl - cp);
            if (cp < cl) rem_in += std::min<uint32_t>(tail, cl - cp);
            q -= tail;
        }
        const uint32_t full = q / wl;
        const uint32_t rem  = q % wl;
        rem_in += full * cl + std::min<uint32_t>(rem, cl);
    }

    const size_t avail_w  = std::min<size_t>(avail_words, st.words_remaining);
    const uint32_t ebytes = unpack_elem_bytes(vn, vl);
    uint32_t elems_to_decode = 0u;
    size_t   consumed_w      = 0u;

    if (avail_w == st.words_remaining) {
        if (static_cast<size_t>(rem_in) * ebytes > avail_w * 4u) return 0u;
        elems_to_decode = rem_in;
        consumed_w      = avail_w;
    } else {
        uint32_t stride_w = 1u, stride_e = 1u;
        switch (ebytes) {
            case 1u:  stride_w = 1u; stride_e = 4u; break;
            case 2u:  stride_w = 1u; stride_e = 2u; break;
            case 3u:  stride_w = 3u; stride_e = 4u; break;
            case 4u:  stride_w = 1u; stride_e = 1u; break;
            case 6u:  stride_w = 3u; stride_e = 2u; break;
            case 8u:  stride_w = 2u; stride_e = 1u; break;
            case 12u: stride_w = 3u; stride_e = 1u; break;
            case 16u: stride_w = 4u; stride_e = 1u; break;
            default:  return 0u;
        }
        const size_t groups = std::min<size_t>(avail_w / stride_w, rem_in / stride_e);
        if (groups == 0u) return 0u;
        elems_to_decode = static_cast<uint32_t>(groups * stride_e);
        consumed_w      = groups * stride_w;
    }

    const uint8_t* const p_src = reinterpret_cast<const uint8_t*>(src);
    uint8_t* const       dmem  = vu->data_mem;

    if (elems_to_decode > 0u) {
        dispatch_unpack_fmt<true>(st, sb, dmem, p_src, fmt, usn, elems_to_decode, masked, eff_md);
    }

    st.words_remaining -= static_cast<uint32_t>(consumed_w);
    st.num = (st.unpack_count > st.unpack_done) ? (st.unpack_count - st.unpack_done) : 0u;
    if (st.words_remaining == 0u) {
        if (fill && st.unpack_done < st.unpack_count) {
            const UnpackMaskTables& tbl = get_cached_mask_tables(st, sb, masked, wl);
            const uint32_t qmask = (st.id == 0) ? 0xFFu : 0x3FFu;
            uint32_t addr = st.unpack_addr_qw & qmask;
            uint32_t cpos = st.unpack_cycle_pos;
            const uint32x4_t row_v = vld1q_u32(st.row);
            uint32x4_t col_v[4];
            for (uint32_t mc = 0; mc < 4u; ++mc) col_v[mc] = vdupq_n_u32(st.col[mc]);
            while (st.unpack_done < st.unpack_count) {
                const uint32_t fmc    = (cpos < 3u) ? cpos : 3u;
                uint32_t* fdst        = reinterpret_cast<uint32_t*>(dmem + (addr << 4));
                const uint32x4_t fval = vbslq_u32(tbl.row_sel_v[fmc], row_v, col_v[fmc]);
                if (tbl.has_write_prot) {
                    vst1q_u32(fdst, vbslq_u32(tbl.wmask_v[fmc], fval, vld1q_u32(fdst)));
                } else {
                    vst1q_u32(fdst, fval);
                }
                st.unpack_done++;
                addr = (addr + 1u) & qmask;
                if (++cpos >= wl) cpos = 0u;
            }
            st.unpack_addr_qw   = addr;
            st.unpack_cycle_pos = cpos;
        }
        st.unpack_buf_len = 0u;
        st.active_cmd     = 0u;
        st.num            = 0u;
    }
    return consumed_w;
}

inline void maybe_raise_cmd_irq(VifState& st, Machine& machine, VifStallBuf& sb) noexcept {
    if (st.words_remaining == 0u && sb.irq_after_cmd) {
        sb.irq_after_cmd = false;
        sb.stalled       = true;
        st.stat         |= (1u << 11);
        if (st.id == 1 && machine.vif1_irq_hook) {
            machine.vif1_irq_hook(machine.vif1_irq_ctx);
        } else if (machine.kernel) {
            machine.kernel->raise_intc(st.id == 0 ? IntcCause::VIF0 : IntcCause::VIF1);
        }
    }
}

// Register-resident stream consumer: runs consecutive fast-path VIF commands
// (UNPACK, NOP, STCYCL, STMOD, STMASK, STROW, STCOL, ITOP, MSCAL/MSCNT, DIRECT, MPG)
// directly in CPU registers with ZERO per-command sb.consume() or dead VifState::unpack_* churn!
inline size_t consume_vif_stream_fast(VifState& st, Machine& machine, VifStallBuf& sb,
                                      const uint32_t* const base_ptr, const size_t total_avail) noexcept {
    const uint32_t* ptr = base_ptr;
    size_t avail        = total_avail;
    VuState* const vu   = (st.id == 0) ? machine.vu0_state : machine.vu1_state;
    const uint32_t qmask = (st.id == 0) ? 0xFFu : 0x3FFu;

    while (avail > 0u && !sb.stalled) {
        if (__builtin_expect(st.words_remaining > 0u, 0)) {
            if (st.active_cmd >= 0x60u && st.active_cmd <= 0x7Fu) {
                const size_t consumed = bulk_unpack_fast(st, vu, sb, ptr, avail);
                if (consumed > 0u) {
                    maybe_raise_cmd_irq(st, machine, sb);
                    ptr   += consumed;
                    avail -= consumed;
                    continue;
                }
                break;
            }

            if ((st.active_cmd == 0x50u || st.active_cmd == 0x51u) &&
                st.direct_word_idx == 0u && st.words_remaining >= 4u && avail >= 4u) {
                const size_t full_qwc = std::min<size_t>(st.words_remaining, avail) / 4u;
                if (full_qwc > 0u) {
                    if (st.id == 1 && machine.gif) {
                        machine.gif->write_path2(reinterpret_cast<const uint8_t*>(ptr), full_qwc);
                    }
                    const uint32_t consumed = static_cast<uint32_t>(full_qwc * 4u);
                    st.words_remaining -= consumed;
                    st.num = st.words_remaining / 4u;
                    if (st.words_remaining == 0u) {
                        st.active_cmd = 0u;
                        maybe_raise_cmd_irq(st, machine, sb);
                    }
                    ptr   += consumed;
                    avail -= consumed;
                    continue;
                }
                break;
            }

            if (st.active_cmd == 0x4Au) {
                const size_t take = std::min<size_t>(st.words_remaining, avail);
                if (vu && vu->micro_mem) {
                    size_t left = take;
                    const uint32_t* p = ptr;
                    while (left > 0u) {
                        const uint32_t off_b = st.mpg_addr & vu->micro_mask;
                        const size_t chunk_w = std::min<size_t>(left, (vu->micro_size - off_b) / 4u);
                        const size_t chunk_b = chunk_w * 4u;
                        uint8_t* dst = vu->micro_mem + off_b;
                        if (sb.mpg_dirty) {
                            std::memcpy(dst, p, chunk_b);
                        } else if (std::memcmp(dst, p, chunk_b) != 0) {
                            std::memcpy(dst, p, chunk_b);
                            sb.mpg_dirty = true;
                        }
                        st.mpg_addr = (st.mpg_addr + static_cast<uint32_t>(chunk_b)) & vu->micro_mask;
                        p += chunk_w;
                        left -= chunk_w;
                    }
                }
                st.words_remaining -= static_cast<uint32_t>(take);
                st.num = (st.words_remaining + 1u) / 2u;
                if (st.words_remaining == 0u) {
                    if (vu && sb.mpg_dirty) vu->micro_gen++;
                    sb.mpg_dirty  = false;
                    st.active_cmd = 0u;
                    maybe_raise_cmd_irq(st, machine, sb);
                }
                ptr   += take;
                avail -= take;
                continue;
            }

            break;
        }

        const uint32_t w = *ptr;
        if (__builtin_expect((w & 0x80000000u) != 0u, 0)) break; // I-bit -> scalar path

        const uint32_t cmd = (w >> 24) & 0x7Fu;
        if (cmd >= 0x60u) {
            const uint32_t vn = (cmd >> 2) & 3u;
            const uint32_t vl = cmd & 3u;
            if (__builtin_expect(vl == 3u && vn != 3u, 0)) break;
            const uint32_t num   = (w >> 16) & 0xFFu;
            const uint32_t imm   = w & 0xFFFFu;
            const bool     flg   = (st.id == 1) && (((imm >> 15) & 1u) != 0u);
            const uint32_t count = (num == 0u) ? 256u : num;
            const uint32_t cl    = st.cycle & 0xFFu;
            const uint32_t wl    = (st.cycle >> 8) & 0xFFu;
            const bool     fill  = (wl > 0u && cl < wl);
            uint32_t input_elems = count;
            if (__builtin_expect(fill, 0)) {
                input_elems = (count / wl) * cl + std::min(count % wl, cl);
            }
            const uint32_t total_words = (input_elems * unpack_elem_bytes(vn, vl) + 3u) >> 2;
            if (__builtin_expect(total_words == 0u, 0)) break;

            const uint32_t start_addr = ((imm & 0x3FFu) + (flg ? st.tops : 0u)) & qmask;

            // Ultra-fast complete-in-buffer direct UNPACK (~99.5% of UNPACKs):
            // Bypasses all 12 dead VifState::unpack_* stores & bulk_unpack_fast!
            if (__builtin_expect(!fill && avail > total_words && vu && vu->data_mem, 1)) {
                const uint32_t fmt    = (vn << 2) | vl;
                const bool     masked = ((cmd >> 4) & 1u) != 0u;
                const bool     usn    = ((imm >> 14) & 1u) != 0u;
                const uint32_t eff_md = (fmt == 15u || st.mode >= 3u) ? 0u : st.mode;
                st.code = w;
                dispatch_unpack_fmt<false>(st, sb, vu->data_mem,
                                           reinterpret_cast<const uint8_t*>(ptr + 1),
                                           fmt, usn, count, masked, eff_md, start_addr, count);
                const size_t step = 1u + static_cast<size_t>(total_words);
                ptr   += step;
                avail -= step;
                continue;
            }

            // Partial or filling UNPACK: populate VifState and delegate to bulk_unpack_fast
            st.code             = w;
            st.unpack_cmd       = cmd;
            st.unpack_imm       = imm;
            st.unpack_addr_qw   = start_addr;
            st.unpack_count     = count;
            st.unpack_done      = 0u;
            st.unpack_cycle_pos = 0u;
            st.unpack_byte_pos  = 0u;
            st.unpack_buf_len   = 0u;
            st.num              = count;
            st.active_cmd       = static_cast<uint8_t>(cmd);
            st.words_remaining  = total_words;
            if (st.mode == 2u) {
                std::memcpy(st.unpack_prev, st.row, 16u);
            }
            ptr++;
            avail--;
            if (avail > 0u) {
                const size_t consumed = bulk_unpack_fast(st, vu, sb, ptr, avail);
                ptr   += consumed;
                avail -= consumed;
            }
            continue;
        }

        switch (cmd) {
            case 0x00u: { // NOP (coalesce consecutive NOP alignment words!)
                st.code = w;
                ptr++;
                avail--;
                while (avail > 0u && (*ptr & 0xFF000000u) == 0u) {
                    st.code = *ptr++;
                    avail--;
                }
                continue;
            }
            case 0x01u: // STCYCL
                st.code  = w;
                st.cycle = w & 0xFFFFu;
                ptr++; avail--;
                continue;
            case 0x02u: // OFFSET
                st.code = w;
                if (st.id == 1) {
                    st.ofst = w & 0x3FFu;
                    st.dbf  = false;
                    st.tops = st.base;
                }
                ptr++; avail--;
                continue;
            case 0x03u: // BASE
                st.code = w;
                if (st.id == 1) st.base = w & 0x3FFu;
                ptr++; avail--;
                continue;
            case 0x04u: // ITOP
                st.code  = w;
                st.itops = w & 0x3FFu;
                ptr++; avail--;
                continue;
            case 0x05u: // STMOD
                st.code = w;
                st.mode = w & 3u;
                ptr++; avail--;
                continue;
            case 0x10u: // FLUSHE
            case 0x11u: // FLUSH
            case 0x13u: // FLUSHA
                st.code = w;
                ptr++; avail--;
                continue;
            case 0x14u: // MSCAL
            case 0x15u: // MSCALF
                st.code = w;
                ptr++; avail--;
                execute_mscal_fast(st, machine, (w & 0xFFFFu) << 3, false);
                continue;
            case 0x17u: // MSCNT
                st.code = w;
                ptr++; avail--;
                execute_mscal_fast(st, machine, 0u, true);
                continue;
            case 0x20u: // STMASK + 1 word
                if (avail >= 2u) {
                    st.code = w;
                    st.mask = ptr[1];
                    ptr += 2u; avail -= 2u;
                    continue;
                }
                goto done_stream;
            case 0x30u: // STROW + 4 words
                if (avail >= 5u) {
                    st.code = w;
                    std::memcpy(st.row, ptr + 1, 16u);
                    ptr += 5u; avail -= 5u;
                    continue;
                }
                goto done_stream;
            case 0x31u: // STCOL + 4 words
                if (avail >= 5u) {
                    st.code = w;
                    std::memcpy(st.col, ptr + 1, 16u);
                    ptr += 5u; avail -= 5u;
                    continue;
                }
                goto done_stream;
            case 0x4Au: { // MPG (handle inline in stream loop without scalar bail!)
                const uint32_t num   = (w >> 16) & 0xFFu;
                const uint32_t imm   = w & 0xFFFFu;
                const uint32_t count = (num == 0u) ? 256u : num;
                const uint32_t mask  = vu ? vu->micro_mask : (st.id == 0 ? (VU0_CODE_SIZE - 1u) : (VU1_CODE_SIZE - 1u));
                st.code            = w;
                st.active_cmd      = 0x4Au;
                st.mpg_addr        = (imm << 3) & mask;
                st.words_remaining = count * 2u;
                st.num             = count;
                st.mpg_has_lo      = false;
                sb.mpg_dirty       = false;
                ptr++; avail--;
                continue;
            }
            case 0x50u:
            case 0x51u: { // DIRECT / DIRECTHL (VIF1 -> GIF PATH2)
                if (st.id == 1) {
                    const uint32_t imm = w & 0xFFFFu;
                    const uint32_t qwc = (imm == 0u) ? 65536u : imm;
                    st.code            = w;
                    st.active_cmd      = static_cast<uint8_t>(cmd);
                    st.words_remaining = qwc * 4u;
                    st.num             = qwc;
                    st.direct_word_idx = 0u;
                    ptr++; avail--;
                    continue;
                }
                st.code = w;
                ptr++; avail--;
                continue;
            }
            default:
                goto done_stream;
        }
    }
done_stream:
    return static_cast<size_t>(ptr - base_ptr);
}

// Shared bulk pending-buffer drainer (used by both FBRST.STC and write_fifo without mutating STAT.MRK/FBRST!)
template <typename ProcessWordFn>
void drain_pending_buffer(VifState& st, Machine& machine, VifStallBuf& sb, ProcessWordFn&& process_word_fn) {
    if (sb.stalled || sb.draining || !sb.has_pending()) return;
    sb.draining = true;
    while (!sb.stalled && sb.has_pending()) {
        const uint32_t* ptr = sb.pending_ptr();
        const size_t avail  = sb.pending_count();

        const size_t fast = consume_vif_stream_fast(st, machine, sb, ptr, avail);
        if (fast > 0u) {
            sb.consume(fast);
            continue;
        }

        const uint32_t w = *ptr;
        sb.consume(1u);
        process_word_fn(w);
    }
    sb.draining = false;
}

} // namespace

Vif::Vif(int id, Machine& m) : machine_(m) {
    st_.id = id;
    reset();
}

void Vif::reset() {
    const int saved_id = st_.id;
    st_    = VifState{};
    st_.id = saved_id;

    stall_buf_for(this, st_.id).clear();

    if (st_.id == 1 && machine_.gif) {
        machine_.gif->set_path3_mask(false);
    }
}

uint32_t Vif::read_reg(uint32_t addr) {
    const uint32_t off = addr & 0x3FFu;
    switch (off) {
        case 0x00u: {
            uint32_t s = st_.stat & ~(1u << 7);
            if (st_.id == 1 && st_.dbf) s |= (1u << 7);
            return s;
        }
        case 0x10u: return st_.fbrst;
        case 0x20u: return st_.err;
        case 0x30u: return st_.mark;
        case 0x40u: return st_.cycle;
        case 0x50u: return st_.mode;
        case 0x60u: return st_.num;
        case 0x70u: return st_.mask;
        case 0x80u: return st_.code;
        case 0x90u: return st_.itops;
        case 0xA0u: return (st_.id == 1) ? st_.base : 0u;
        case 0xB0u: return (st_.id == 1) ? st_.ofst : 0u;
        case 0xC0u: return (st_.id == 1) ? st_.tops : 0u;
        case 0xD0u: return st_.itop;
        case 0xE0u: return (st_.id == 1) ? st_.top : 0u;
        case 0x100u: return st_.row[0];
        case 0x110u: return st_.row[1];
        case 0x120u: return st_.row[2];
        case 0x130u: return st_.row[3];
        case 0x140u: return st_.col[0];
        case 0x150u: return st_.col[1];
        case 0x160u: return st_.col[2];
        case 0x170u: return st_.col[3];
        default:     return 0u;
    }
}

void Vif::write_reg(uint32_t addr, uint32_t val) {
    const uint32_t off = addr & 0x3FFu;
    switch (off) {
        case 0x10u: { // FBRST
            st_.fbrst = val;
            if (val & 1u) { // RST
                reset();
                return;
            }
            if (val & 8u) { // STC: clear stall & resume buffered FIFO through bulk fast-path!
                st_.stat &= ~((1u << 6) | (1u << 10) | (1u << 11) | (1u << 12) | (1u << 13));
                VifStallBuf& sb = stall_buf_for(this, st_.id);
                sb.stalled = false;
                ScopedVuFpcr vu_fpcr(should_batch_vu_fpcr(st_, machine_));
                drain_pending_buffer(st_, machine_, sb, [this](uint32_t w) { process_word(w); });
            }
            break;
        }
        case 0x20u: st_.err = val & 7u; break;
        case 0x30u:
            st_.mark  = val & 0xFFFFu;
            st_.stat &= ~(1u << 6);
            break;
        default: break;
    }
}

void Vif::flush_vu() {}

void Vif::write_fifo(const uint32_t* words, size_t word_count) {
    if (!words || word_count == 0) return;

    ScopedVuFpcr vu_fpcr(should_batch_vu_fpcr(st_, machine_));
    VifStallBuf& sb = stall_buf_for(this, st_.id);

    if (sb.stalled || sb.draining || sb.has_pending()) {
        sb.append(words, word_count);
        drain_pending_buffer(st_, machine_, sb, [this](uint32_t w) { process_word(w); });
        return;
    }

    size_t i = 0;
    while (i < word_count) {
        if (sb.stalled) {
            sb.append(words + i, word_count - i);
            return;
        }

        const size_t fast = consume_vif_stream_fast(st_, machine_, sb, words + i, word_count - i);
        if (fast > 0u) {
            i += fast;
            continue;
        }

        process_word(words[i++]);
    }
}

void Vif::write_fifo128(const QWord& q) {
    write_fifo(q.u32, 4);
}

void Vif::process_word(uint32_t w) {
    VifStallBuf& sb = stall_buf_for(this, st_.id);

    if (st_.words_remaining == 0u) {
        begin_command(w);
        maybe_raise_cmd_irq(st_, machine_, sb);
        return;
    }

    switch (st_.active_cmd) {
        case 0x20u:
            st_.mask            = w;
            st_.words_remaining = 0u;
            st_.active_cmd      = 0u;
            break;

        case 0x30u:
            if (st_.cmd_words_done < 4u) st_.row[st_.cmd_words_done] = w;
            st_.cmd_words_done++;
            st_.words_remaining--;
            if (st_.words_remaining == 0u) st_.active_cmd = 0u;
            break;

        case 0x31u:
            if (st_.cmd_words_done < 4u) st_.col[st_.cmd_words_done] = w;
            st_.cmd_words_done++;
            st_.words_remaining--;
            if (st_.words_remaining == 0u) st_.active_cmd = 0u;
            break;

        case 0x4Au: {
            VuState* vu = (st_.id == 0) ? machine_.vu0_state : machine_.vu1_state;
            auto& sb = stall_buf_for(this, st_.id);
            if (vu && vu->micro_mem) {
                const uint32_t off = st_.mpg_addr & vu->micro_mask;
                uint32_t old_w = 0u;
                std::memcpy(&old_w, vu->micro_mem + off, 4);
                if (old_w != w) {
                    std::memcpy(vu->micro_mem + off, &w, 4);
                    sb.mpg_dirty = true;
                }
                st_.mpg_addr = (st_.mpg_addr + 4u) & vu->micro_mask;
            }
            st_.words_remaining--;
            st_.num = (st_.words_remaining + 1u) / 2u;
            if (st_.words_remaining == 0u) {
                if (vu && sb.mpg_dirty) vu->micro_gen++;
                sb.mpg_dirty    = false;
                st_.active_cmd  = 0u;
            }
            break;
        }

        case 0x50u:
        case 0x51u:
            st_.direct_qword[st_.direct_word_idx++] = w;
            st_.words_remaining--;
            st_.num = (st_.words_remaining + 3u) / 4u;
            if (st_.direct_word_idx == 4u) {
                st_.direct_word_idx = 0u;
                if (st_.id == 1 && machine_.gif) {
                    machine_.gif->write_path2(reinterpret_cast<const uint8_t*>(st_.direct_qword), 1u);
                }
            }
            if (st_.words_remaining == 0u) {
                st_.direct_word_idx = 0u;
                st_.active_cmd      = 0u;
            }
            break;

        default:
            if (st_.active_cmd >= 0x60u && st_.active_cmd <= 0x7Fu) {
                feed_unpack_word(w);
            } else {
                st_.words_remaining = 0u;
                st_.active_cmd      = 0u;
            }
            break;
    }

    maybe_raise_cmd_irq(st_, machine_, sb);
}

void Vif::begin_command(uint32_t vifcode) {
    st_.code = vifcode;
    const uint32_t cmd  = (vifcode >> 24) & 0x7Fu;
    const uint32_t num  = (vifcode >> 16) & 0xFFu;
    const uint32_t imm  = vifcode & 0xFFFFu;
    const bool     intr = (vifcode & 0x80000000u) != 0u;

    if (intr && ((st_.err & 1u) == 0u)) {
        stall_buf_for(this, st_.id).irq_after_cmd = true;
    }

    if (cmd >= 0x60u && cmd <= 0x7Fu) {
        begin_unpack(vifcode);
        return;
    }

    switch (cmd) {
        case 0x00u: break;
        case 0x01u: st_.cycle = imm; break;
        case 0x02u:
            if (st_.id == 1) {
                st_.ofst = imm & 0x3FFu;
                st_.dbf  = false;
                st_.tops = st_.base;
            }
            break;
        case 0x03u:
            if (st_.id == 1) st_.base = imm & 0x3FFu;
            break;
        case 0x04u: st_.itops = imm & 0x3FFu; break;
        case 0x05u: st_.mode  = imm & 3u; break;
        case 0x06u:
            if (st_.id == 1) {
                st_.mskpath3 = ((imm >> 15) & 1u) != 0u;
                if (machine_.gif) machine_.gif->set_path3_mask(st_.mskpath3);
            }
            break;
        case 0x07u:
            st_.mark  = imm;
            st_.stat |= (1u << 6);
            break;
        case 0x10u:
        case 0x11u:
        case 0x13u:
            flush_vu();
            break;
        case 0x14u:
        case 0x15u:
            execute_mscal((imm & 0xFFFFu) << 3, false);
            break;
        case 0x17u:
            execute_mscal(0u, true);
            break;
        case 0x20u:
            st_.active_cmd      = 0x20u;
            st_.words_remaining = 1u;
            st_.cmd_words_done  = 0u;
            break;
        case 0x30u:
            st_.active_cmd      = 0x30u;
            st_.words_remaining = 4u;
            st_.cmd_words_done  = 0u;
            break;
        case 0x31u:
            st_.active_cmd      = 0x31u;
            st_.words_remaining = 4u;
            st_.cmd_words_done  = 0u;
            break;
        case 0x4Au: {
            const uint32_t count = (num == 0u) ? 256u : num;
            VuState* vu = (st_.id == 0) ? machine_.vu0_state : machine_.vu1_state;
            const uint32_t mask = vu ? vu->micro_mask : (st_.id == 0 ? (VU0_CODE_SIZE - 1u) : (VU1_CODE_SIZE - 1u));
            st_.active_cmd      = 0x4Au;
            st_.mpg_addr        = ((imm & 0xFFFFu) << 3) & mask;
            st_.words_remaining = count * 2u;
            st_.num             = count;
            st_.mpg_has_lo      = false;
            stall_buf_for(this, st_.id).mpg_dirty = false;
            break;
        }
        case 0x50u:
        case 0x51u:
            if (st_.id == 1) {
                const uint32_t qwc  = (imm == 0u) ? 65536u : imm;
                st_.active_cmd      = static_cast<uint8_t>(cmd);
                st_.words_remaining = qwc * 4u;
                st_.num             = qwc;
                st_.direct_word_idx = 0u;
            }
            break;
        default:
            break;
    }
}

void Vif::execute_mscal(uint32_t byte_pc, bool is_mscnt) {
    execute_mscal_fast(st_, machine_, byte_pc, is_mscnt);
}

void Vif::begin_unpack(uint32_t vifcode) {
    const uint32_t cmd = (vifcode >> 24) & 0x7Fu;
    const uint32_t num = (vifcode >> 16) & 0xFFu;
    const uint32_t imm = vifcode & 0xFFFFu;

    const uint32_t vn  = (cmd >> 2) & 3u;
    const uint32_t vl  = cmd & 3u;
    if (vl == 3u && vn != 3u) {
        // Reject reserved UNPACK encodings (0,3), (1,3), (2,3) cleanly without zero-filling VU mem
        st_.active_cmd      = 0u;
        st_.words_remaining = 0u;
        st_.num             = 0u;
        return;
    }
    const bool     flg = (st_.id == 1) && (((imm >> 15) & 1u) != 0u);

    const uint32_t count = (num == 0u) ? 256u : num;
    const uint32_t cl    = st_.cycle & 0xFFu;
    const uint32_t wl    = (st_.cycle >> 8) & 0xFFu;

    uint32_t input_elems = count;
    if (wl > 0u && cl < wl) {
        const uint32_t full_blocks = count / wl;
        const uint32_t rem         = count % wl;
        input_elems = full_blocks * cl + std::min(rem, cl);
    }

    const uint32_t elem_bytes  = unpack_elem_bytes(vn, vl);
    const uint32_t total_bytes = input_elems * elem_bytes;
    const uint32_t total_words = (total_bytes + 3u) / 4u;

    st_.unpack_cmd       = cmd;
    st_.unpack_imm       = imm;
    st_.unpack_addr_qw   = ((imm & 0x3FFu) + (flg ? st_.tops : 0u)) & (st_.id == 0 ? 0xFFu : 0x3FFu);
    st_.unpack_count     = count;
    st_.unpack_done      = 0u;
    st_.unpack_cycle_pos = 0u;
    st_.unpack_byte_pos  = 0u;
    st_.unpack_buf_len   = 0u;
    st_.num              = count;

    for (int c = 0; c < 4; ++c) st_.unpack_prev[c] = st_.row[c];

    if (total_words == 0u) {
        const bool masked = ((cmd >> 4) & 1u) != 0u;
        const uint32_t zeros[4] = {0u, 0u, 0u, 0u};
        while (st_.unpack_done < st_.unpack_count) {
            write_unpack_qword(zeros, masked);
        }
        st_.active_cmd      = 0u;
        st_.words_remaining = 0u;
        st_.num             = 0u;
        return;
    }

    st_.active_cmd      = static_cast<uint8_t>(cmd);
    st_.words_remaining = total_words;
}

void Vif::write_unpack_qword(const uint32_t raw_xyzw[4], bool masked) {
    VuState* vu = (st_.id == 0) ? machine_.vu0_state : machine_.vu1_state;
    const uint32_t cl = st_.cycle & 0xFFu;
    const uint32_t wl = (st_.cycle >> 8) & 0xFFu;
    const bool filling_write = (wl > 0u && cl < wl);
    const bool is_fill_cycle = filling_write && (st_.unpack_cycle_pos >= cl);

    const uint32_t vn     = (st_.unpack_cmd >> 2) & 3u;
    const uint32_t vl     = st_.unpack_cmd & 3u;
    const bool     is_v45 = (vn == 3u && vl == 3u);

    const uint32_t mask_cycle = std::min<uint32_t>(st_.unpack_cycle_pos, 3u);
    const uint32_t qmask      = (st_.id == 0) ? 0xFFu : 0x3FFu;
    const uint32_t byte_off   = (st_.unpack_addr_qw & qmask) << 4;

    uint32_t dst_words[4] = {0u, 0u, 0u, 0u};
    if (vu && vu->data_mem) {
        std::memcpy(dst_words, vu->data_mem + (byte_off & vu->data_mask), 16);
    }

    for (uint32_t c = 0; c < 4u; ++c) {
        const uint32_t mk = masked ? ((st_.mask >> (2u * (mask_cycle * 4u + c))) & 3u) : 0u;

        if (is_fill_cycle) {
            if (!masked) {
                dst_words[c] = st_.row[c];
            } else {
                switch (mk) {
                    case 0u: dst_words[c] = st_.row[c]; break;
                    case 1u: dst_words[c] = st_.row[c]; break;
                    case 2u: dst_words[c] = st_.col[mask_cycle]; break;
                    case 3u: break;
                }
            }
        } else {
            switch (mk) {
                case 0u: {
                    uint32_t v = raw_xyzw[c];
                    if (!is_v45) {
                        if (st_.mode == 1u) {
                            v = v + st_.row[c];
                        } else if (st_.mode == 2u) {
                            st_.row[c]         = v + st_.row[c];
                            st_.unpack_prev[c] = st_.row[c];
                            v                  = st_.row[c];
                        }
                    }
                    dst_words[c] = v;
                    break;
                }
                case 1u: dst_words[c] = st_.row[c]; break;
                case 2u: dst_words[c] = st_.col[mask_cycle]; break;
                case 3u: break;
            }
        }
    }

    if (vu && vu->data_mem) {
        std::memcpy(vu->data_mem + (byte_off & vu->data_mask), dst_words, 16);
    }

    st_.unpack_done++;
    st_.unpack_addr_qw = (st_.unpack_addr_qw + 1u) & qmask;
    st_.unpack_cycle_pos++;

    if (filling_write) {
        if (st_.unpack_cycle_pos >= wl) st_.unpack_cycle_pos = 0u;
    } else if (wl > 0u && cl > wl) {
        if (st_.unpack_cycle_pos >= wl) {
            st_.unpack_addr_qw   = (st_.unpack_addr_qw + (cl - wl)) & qmask;
            st_.unpack_cycle_pos = 0u;
        }
    } else if (wl > 0u && cl == wl) {
        if (st_.unpack_cycle_pos >= wl) st_.unpack_cycle_pos = 0u;
    }
}

void Vif::feed_unpack_word(uint32_t w) {
    const uint32_t vn     = (st_.unpack_cmd >> 2) & 3u;
    const uint32_t vl     = st_.unpack_cmd & 3u;
    const bool     masked = ((st_.unpack_cmd >> 4) & 1u) != 0u;
    const bool     usn    = ((st_.unpack_imm >> 14) & 1u) != 0u;
    const uint32_t cl     = st_.cycle & 0xFFu;
    const uint32_t wl     = (st_.cycle >> 8) & 0xFFu;
    const bool filling_write = (wl > 0u && cl < wl);

    const uint32_t elem_bytes = unpack_elem_bytes(vn, vl);

    uint8_t wbytes[4];
    std::memcpy(wbytes, &w, 4);
    for (int b = 0; b < 4; ++b) {
        if (st_.unpack_done >= st_.unpack_count) break;
        st_.unpack_buf[st_.unpack_buf_len++] = wbytes[b];

        if (st_.unpack_buf_len == elem_bytes) {
            uint32_t xyzw[4];
            decode_unpack_element(st_.unpack_buf, vn, vl, usn, xyzw);
            st_.unpack_buf_len = 0u;

            write_unpack_qword(xyzw, masked);

            if (filling_write) {
                const uint32_t zeros[4] = {0u, 0u, 0u, 0u};
                while (st_.unpack_done < st_.unpack_count && st_.unpack_cycle_pos >= cl) {
                    write_unpack_qword(zeros, masked);
                }
            }
        }
    }

    st_.words_remaining--;
    st_.num = (st_.unpack_count > st_.unpack_done) ? (st_.unpack_count - st_.unpack_done) : 0u;

    if (st_.words_remaining == 0u) {
        if (filling_write) {
            const uint32_t zeros[4] = {0u, 0u, 0u, 0u};
            while (st_.unpack_done < st_.unpack_count) {
                write_unpack_qword(zeros, masked);
            }
        }
        st_.unpack_buf_len = 0u;
        st_.active_cmd     = 0u;
        st_.num            = 0u;
    }
}

void Vif::save_state(StateWriter& w) const {
    w.write_u32(1u); // VIF state version
    w.write_u32(st_.stat);
    w.write_u32(st_.fbrst);
    w.write_u32(st_.err);
    w.write_u32(st_.mark);
    w.write_u32(st_.cycle);
    w.write_u32(st_.mode);
    w.write_u32(st_.num);
    w.write_u32(st_.mask);
    w.write_u32(st_.code);
    w.write_u32(st_.itops);
    w.write_u32(st_.base);
    w.write_u32(st_.ofst);
    w.write_u32(st_.tops);
    w.write_u32(st_.itop);
    w.write_u32(st_.top);
    for (uint32_t v : st_.row) w.write_u32(v);
    for (uint32_t v : st_.col) w.write_u32(v);
    w.write_bool(st_.dbf);
    w.write_bool(st_.mskpath3);

    w.write_u8(st_.active_cmd);
    w.write_u32(st_.words_remaining);
    w.write_u32(st_.cmd_words_done);

    w.write_u32(st_.mpg_addr);
    w.write_u32(st_.mpg_half_word);
    w.write_bool(st_.mpg_has_lo);

    for (uint32_t v : st_.direct_qword) w.write_u32(v);
    w.write_u32(st_.direct_word_idx);

    w.write_u32(st_.unpack_cmd);
    w.write_u32(st_.unpack_imm);
    w.write_u32(st_.unpack_addr_qw);
    w.write_u32(st_.unpack_count);
    w.write_u32(st_.unpack_done);
    w.write_u32(st_.unpack_cycle_pos);
    w.write_u32(st_.unpack_byte_pos);
    w.write_bytes(st_.unpack_buf, sizeof(st_.unpack_buf));
    w.write_u32(st_.unpack_buf_len);
    for (uint32_t v : st_.unpack_prev) w.write_u32(v);

    // Also serialize VIF I-bit stall queue & IRQ latch (read-only lookup under mutex!)
    {
        std::lock_guard<std::mutex> lk(g_vif_stall_mtx);
        auto it = g_vif_stall_map.find(this);
        if (it != g_vif_stall_map.end()) {
            const VifStallBuf& sb = it->second;
            w.write_bool(sb.irq_after_cmd);
            w.write_bool(sb.stalled);
            const uint32_t pend = static_cast<uint32_t>(
                std::min<size_t>(sb.pending_count(), 4u * 1024u * 1024u));
            w.write_u32(pend);
            if (pend > 0u) {
                w.write_bytes(sb.pending_ptr(), static_cast<size_t>(pend) * sizeof(uint32_t));
            }
        } else {
            w.write_bool(false);
            w.write_bool(false);
            w.write_u32(0u);
        }
    }
}

bool Vif::load_state(StateReader& r) {
    const uint32_t ver = r.read_u32();
    if (!r.ok() || ver != 1u) return false;

    VifState tmp{};
    tmp.id       = st_.id; // Preserve immutable VIF0/VIF1 identity
    tmp.stat     = r.read_u32();
    tmp.fbrst    = r.read_u32();
    tmp.err      = r.read_u32();
    tmp.mark     = r.read_u32();
    tmp.cycle    = r.read_u32();
    tmp.mode     = r.read_u32();
    tmp.num      = r.read_u32();
    tmp.mask     = r.read_u32();
    tmp.code     = r.read_u32();
    tmp.itops    = r.read_u32();
    tmp.base     = r.read_u32();
    tmp.ofst     = r.read_u32();
    tmp.tops     = r.read_u32();
    tmp.itop     = r.read_u32();
    tmp.top      = r.read_u32();
    for (uint32_t& v : tmp.row) v = r.read_u32();
    for (uint32_t& v : tmp.col) v = r.read_u32();
    tmp.dbf      = r.read_bool();
    tmp.mskpath3 = r.read_bool();

    tmp.active_cmd      = r.read_u8();
    tmp.words_remaining = r.read_u32();
    tmp.cmd_words_done  = r.read_u32();

    tmp.mpg_addr      = r.read_u32();
    tmp.mpg_half_word = r.read_u32();
    tmp.mpg_has_lo    = r.read_bool();

    for (uint32_t& v : tmp.direct_qword) v = r.read_u32();
    tmp.direct_word_idx = r.read_u32();

    tmp.unpack_cmd       = r.read_u32();
    tmp.unpack_imm       = r.read_u32();
    tmp.unpack_addr_qw   = r.read_u32();
    tmp.unpack_count     = r.read_u32();
    tmp.unpack_done      = r.read_u32();
    tmp.unpack_cycle_pos = r.read_u32();
    tmp.unpack_byte_pos  = r.read_u32();
    if (!r.read_bytes(tmp.unpack_buf, sizeof(tmp.unpack_buf))) return false;
    tmp.unpack_buf_len   = r.read_u32();
    for (uint32_t& v : tmp.unpack_prev) v = r.read_u32();

    const bool     irq_after = r.read_bool();
    const bool     stalled   = r.read_bool();
    const uint32_t pend_cnt  = r.read_u32();
    if (!r.ok() || tmp.direct_word_idx > 4u || tmp.unpack_buf_len > 16u ||
        pend_cnt > 4u * 1024u * 1024u) {
        return false;
    }
    std::vector<uint32_t> pend_words(pend_cnt);
    if (pend_cnt > 0u && !r.read_bytes(pend_words.data(), static_cast<size_t>(pend_cnt) * sizeof(uint32_t))) {
        return false;
    }
    if (!r.ok()) return false;

    st_ = tmp;
    VifStallBuf& sb = stall_buf_for(this, st_.id);
    sb.clear();
    sb.irq_after_cmd = irq_after;
    sb.stalled       = stalled;
    if (pend_cnt > 0u) {
        sb.append(pend_words.data(), pend_cnt);
    }
    return true;
}

} // namespace cod3
