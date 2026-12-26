#include "cod3/vu.hpp"
#include "cod3/vu_pipeline.hpp"
#include "cod3/dmac_vif_gif.hpp"

#include <algorithm>
#include <arm_acle.h>
#include <array>
#include <chrono>
#include <cmath>
#include <cstring>
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/mman.h>
#include <unordered_map>
#include <vector>

namespace cod3 {

namespace {

// ============================================================================
// Constant 128-bit Write-Mask Table for ARM64 NEON `BIT` (dest = 0..15)
//   dest bit 3 (8) = X, bit 2 (4) = Y, bit 1 (2) = Z, bit 0 (1) = W
// ============================================================================

alignas(64) constexpr uint32_t kDestMaskTable[23][4] = {
    {0x00000000u, 0x00000000u, 0x00000000u, 0x00000000u}, // 0x0: ----
    {0x00000000u, 0x00000000u, 0x00000000u, 0xFFFFFFFFu}, // 0x1: ---w
    {0x00000000u, 0x00000000u, 0xFFFFFFFFu, 0x00000000u}, // 0x2: --z-
    {0x00000000u, 0x00000000u, 0xFFFFFFFFu, 0xFFFFFFFFu}, // 0x3: --zw
    {0x00000000u, 0xFFFFFFFFu, 0x00000000u, 0x00000000u}, // 0x4: -y--
    {0x00000000u, 0xFFFFFFFFu, 0x00000000u, 0xFFFFFFFFu}, // 0x5: -y-w
    {0x00000000u, 0xFFFFFFFFu, 0xFFFFFFFFu, 0x00000000u}, // 0x6: -yz-
    {0x00000000u, 0xFFFFFFFFu, 0xFFFFFFFFu, 0xFFFFFFFFu}, // 0x7: -yzw
    {0xFFFFFFFFu, 0x00000000u, 0x00000000u, 0x00000000u}, // 0x8: x---
    {0xFFFFFFFFu, 0x00000000u, 0x00000000u, 0xFFFFFFFFu}, // 0x9: x--w
    {0xFFFFFFFFu, 0x00000000u, 0xFFFFFFFFu, 0x00000000u}, // 0xA: x-z-
    {0xFFFFFFFFu, 0x00000000u, 0xFFFFFFFFu, 0xFFFFFFFFu}, // 0xB: x-zw
    {0xFFFFFFFFu, 0xFFFFFFFFu, 0x00000000u, 0x00000000u}, // 0xC: xy--
    {0xFFFFFFFFu, 0xFFFFFFFFu, 0x00000000u, 0xFFFFFFFFu}, // 0xD: xy-w
    {0xFFFFFFFFu, 0xFFFFFFFFu, 0xFFFFFFFFu, 0x00000000u}, // 0xE: xyz-
    {0xFFFFFFFFu, 0xFFFFFFFFu, 0xFFFFFFFFu, 0xFFFFFFFFu}, // 0xF: xyzw
    {0x7F800000u, 0x7F800000u, 0x7F800000u, 0x7F800000u}, // [16] +256: EXP_MASK
    {0x80000000u, 0x80000000u, 0x80000000u, 0x80000000u}, // [17] +272: SIGN_MASK / INT32_MIN
    {0x00000008u, 0x00000004u, 0x00000002u, 0x00000001u}, // [18] +288: MAC_LANE_BITS
    {0x00000001u, 0x00000004u, 0x00000010u, 0x00000000u}, // [19] +304: CLIP_POS_BITS
    {0x4F000000u, 0x4F000000u, 0x4F000000u, 0x4F000000u}, // [20] +320: +2147483648.0f (FTOI upper bound)
    {0x7F7FFFFFu, 0x7F7FFFFFu, 0x7F7FFFFFu, 0x7F7FFFFFu}, // [21] +336: +FMAX (paired ldp_q with -FMAX)
    {0xFF7FFFFFu, 0xFF7FFFFFu, 0xFF7FFFFFu, 0xFF7FFFFFu}, // [22] +352: -FMAX
};

constexpr uint32_t kTblOffExpMask     = 256u;
constexpr uint32_t kTblOffSignMask    = 272u;
constexpr uint32_t kTblOffMacLaneBits = 288u;
constexpr uint32_t kTblOffClipPosBits = 304u;
constexpr uint32_t kTblOffFtoiLimit   = 320u;
constexpr uint32_t kTblOffFmax        = 336u;

inline constexpr uint32_t kFmaxBits = 0x7F7FFFFFu;

// ============================================================================
// C-ABI Runtime Helpers (Only for XGKICK, rare EFU, and VU0->VU1 peer >= 0x400)
//   DIV/SQRT/RSQRT, CLIPw.xyz, MAC/STATUS flags, and flag pipe shifts are ALL
//   100% inline/zero-spill native ARM64 NEON+FP!
// ============================================================================

inline float jit_sanitize_in(uint32_t u) noexcept {
    const uint32_t exp = u & 0x7F800000u;
    if (exp == 0u) return u32_to_f32(u & 0x80000000u);
    if (exp == 0x7F800000u) return u32_to_f32((u & 0x80000000u) | kFmaxBits);
    return u32_to_f32(u);
}

static thread_local uint64_t* tl_jit_xgkick_counter = nullptr;

static void jit_helper_xgkick(VuState* s, uint32_t start_qword) noexcept {
    if (tl_jit_xgkick_counter) {
        (*tl_jit_xgkick_counter)++;
    }
    const uint32_t qw = start_qword & 0x3FFu;
    s->xgkick_addr = qw;
    if (s->xgkick_cb) {
        s->xgkick_cb(s, qw, s->xgkick_user);
    } else if (s->gif_ptr) {
        s->gif_ptr->kick_path1(s->data_mem, qw);
    } else if (s->machine_ptr && s->machine_ptr->gif) {
        s->machine_ptr->gif->kick_path1(s->data_mem, qw);
    }
}

struct ScopedHelperRoundZero {
    uint64_t saved_fpcr = 0;
    bool     changed    = false;

    ScopedHelperRoundZero() noexcept {
#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(saved_fpcr) : : "memory");
        const uint64_t rz = saved_fpcr | (3ULL << 22);
        if (rz != saved_fpcr) {
            asm volatile("msr fpcr, %0" : : "r"(rz) : "memory");
            changed = true;
        }
#endif
    }

    ~ScopedHelperRoundZero() noexcept {
#if defined(__aarch64__)
        if (changed) {
            asm volatile("msr fpcr, %0" : : "r"(saved_fpcr) : "memory");
        }
#endif
    }
};

static uint32_t jit_helper_efu(VuState* s, uint32_t sp2, uint32_t fs_reg, uint32_t fsf) noexcept {
    ScopedHelperRoundZero rz_guard;
    if (!s->is_vu1) return 0u;
    const Vec4f& v = s->vf[fs_reg];
    uint32_t res   = 0u;
    int32_t  delay = 12;

    auto atan_poly = [](float t) noexcept -> float {
        const float t2 = t * t;
        const float p =
            0.9999993443489075f + t2 * (
           -0.33329856395721436f + t2 * (
            0.19946536421775818f + t2 * (
           -0.1390853375196457f + t2 * (
            0.0964200422167778f + t2 * (
           -0.055909886956214905f + t2 * (
            0.021861229091882706f + t2 * (
           -0.004054057877510786f)))))));
        return 0.7853981633974483f + t * p;
    };
    auto atan_ratio = [&](float y, float x) noexcept -> uint32_t {
        const float d = y + x;
        if (d == 0.0f) return ps2_clamp_u32(f32_to_u32(std::atan2(y, x)));
        return ps2_clamp_u32(f32_to_u32(atan_poly((y - x) / d)));
    };

    switch (sp2) {
        case 0x70u: {
            const float x = jit_sanitize_in(v.u[0]), y = jit_sanitize_in(v.u[1]), z = jit_sanitize_in(v.u[2]);
            res = ps2_clamp_u32(f32_to_u32(x * x + y * y + z * z));
            delay = 11;
            break;
        }
        case 0x71u: {
            const float x = jit_sanitize_in(v.u[0]), y = jit_sanitize_in(v.u[1]), z = jit_sanitize_in(v.u[2]);
            const float sum = x * x + y * y + z * z;
            res = (sum == 0.0f) ? kFmaxBits : ps2_clamp_u32(f32_to_u32(1.0f / sum));
            delay = 18;
            break;
        }
        case 0x72u: {
            const float x = jit_sanitize_in(v.u[0]), y = jit_sanitize_in(v.u[1]), z = jit_sanitize_in(v.u[2]);
            res = ps2_clamp_u32(f32_to_u32(std::sqrt(x * x + y * y + z * z)));
            delay = 18;
            break;
        }
        case 0x73u: {
            const float x = jit_sanitize_in(v.u[0]), y = jit_sanitize_in(v.u[1]), z = jit_sanitize_in(v.u[2]);
            const float l = std::sqrt(x * x + y * y + z * z);
            res = (l == 0.0f) ? kFmaxBits : ps2_clamp_u32(f32_to_u32(1.0f / l));
            delay = 24;
            break;
        }
        case 0x74u:
            res = atan_ratio(jit_sanitize_in(v.u[1]), jit_sanitize_in(v.u[0]));
            delay = 54;
            break;
        case 0x75u:
            res = atan_ratio(jit_sanitize_in(v.u[2]), jit_sanitize_in(v.u[0]));
            delay = 54;
            break;
        case 0x76u: {
            const float sum = jit_sanitize_in(v.u[0]) + jit_sanitize_in(v.u[1]) +
                              jit_sanitize_in(v.u[2]) + jit_sanitize_in(v.u[3]);
            res = ps2_clamp_u32(f32_to_u32(sum));
            delay = 12;
            break;
        }
        case 0x78u: {
            const uint32_t ub = ps2_clamp_u32(v.u[fsf]);
            const uint32_t sign = ub & 0x80000000u;
            res = ((ub & 0x7FFFFFFFu) == 0u) ? (sign | kFmaxBits)
                                             : ps2_clamp_u32(f32_to_u32(1.0f / u32_to_f32(ub)));
            delay = 12;
            break;
        }
        case 0x79u: {
            const uint32_t ub = ps2_clamp_u32(v.u[fsf]) & 0x7FFFFFFFu;
            res = (ub == 0u) ? 0u : ps2_clamp_u32(f32_to_u32(std::sqrt(u32_to_f32(ub))));
            delay = 12;
            break;
        }
        case 0x7Au: {
            const uint32_t ub = ps2_clamp_u32(v.u[fsf]) & 0x7FFFFFFFu;
            res = (ub == 0u) ? kFmaxBits : ps2_clamp_u32(f32_to_u32(1.0f / std::sqrt(u32_to_f32(ub))));
            delay = 18;
            break;
        }
        case 0x7Cu: {
            const float x  = jit_sanitize_in(v.u[fsf]);
            const float x2 = x * x;
            const float sv = x * (1.0f + x2 * (-0.16666656732559204f + x2 * (0.008333025500178337f +
                             x2 * (-0.00019807413627859205f + x2 * 0.000002601886990305502f))));
            res = ps2_clamp_u32(f32_to_u32(sv));
            delay = 29;
            break;
        }
        case 0x7Du:
            res = atan_ratio(jit_sanitize_in(v.u[fsf]), 1.0f);
            delay = 54;
            break;
        case 0x7Eu: {
            const float x = jit_sanitize_in(v.u[fsf]);
            const float p = 1.0f + x * (0.24999868869781494f + x * (0.03125758320093155f +
                            x * (0.002591371178627014f + x * (0.00017156200192403048f +
                            x * (0.000005430199962574989f + x * 0.0000006906000183371361f)))));
            const float p2 = p * p;
            const float p4 = p2 * p2;
            res = (p4 == 0.0f) ? kFmaxBits : ps2_clamp_u32(f32_to_u32(1.0f / p4));
            delay = 44;
            break;
        }
        default:
            return 0u;
    }

    s->p_pending = res;
    s->p_delay   = delay;
    return static_cast<uint32_t>(delay);
}

static void jit_helper_vu0_peer_load(const VuState* s, uint32_t qaddr, Vec4f* out) noexcept {
    std::memset(out, 0, sizeof(Vec4f));
    if (!s->vu1_peer) {
        std::memcpy(out, s->data_mem + ((qaddr << 4) & s->data_mask), 16);
        return;
    }
    if (s->machine_ptr) s->machine_ptr->sync_mtvu();
    const uint32_t reg = qaddr & 0x3Fu;
    const VuState& v1  = *s->vu1_peer;
    if (reg < 32u) {
        *out = v1.vf[reg];
    } else if (reg < 48u) {
        out->u[0] = v1.vi[reg - 32u];
    } else {
        switch (reg) {
            case 48: out->u[0] = v1.status; break;
            case 49: out->u[0] = v1.mac; break;
            case 50: out->u[0] = v1.clip; break;
            case 52: out->u[0] = v1.r; break;
            case 53: out->u[0] = v1.i; break;
            case 54: out->u[0] = v1.q; break;
            case 55: out->u[0] = v1.p; break;
            case 58: out->u[0] = v1.tpc; break;
            default: break;
        }
    }
}

static void jit_helper_vu0_peer_store(VuState* s, uint32_t qaddr, const Vec4f* val, uint32_t dest) noexcept {
    if (dest == 0u) return;
    if (!s->vu1_peer) {
        const uint32_t byte_off = (qaddr << 4) & s->data_mask;
        uint32_t cur[4];
        std::memcpy(cur, s->data_mem + byte_off, 16);
        for (int k = 0; k < 4; ++k) {
            if (dest & (8u >> k)) cur[k] = val->u[k];
        }
        std::memcpy(s->data_mem + byte_off, cur, 16);
        return;
    }
    if (s->machine_ptr) s->machine_ptr->sync_mtvu();
    const uint32_t reg = qaddr & 0x3Fu;
    VuState& v1        = *s->vu1_peer;
    if (reg >= 1u && reg < 32u) {
        for (int k = 0; k < 4; ++k) {
            if (dest & (8u >> k)) v1.vf[reg].u[k] = val->u[k];
        }
    } else if (reg >= 33u && reg < 48u) {
        if (dest & 8u) v1.vi[reg - 32u] = static_cast<uint16_t>(val->u[0]);
    } else if (reg == 50u && (dest & 8u)) {
        v1.clip = val->u[0] & 0xFFFFFFu;
    } else if (reg == 52u && (dest & 8u)) {
        v1.r = 0x3F800000u | (val->u[0] & 0x7FFFFFu);
    } else if (reg == 53u && (dest & 8u)) {
        v1.i = val->u[0];
    } else if (reg == 54u && (dest & 8u)) {
        v1.q = val->u[0];
    }
}

static uint32_t jit_helper_vu0_peer_ilw(const VuState* s, uint32_t qaddr, uint32_t dest) noexcept {
    Vec4f q{};
    jit_helper_vu0_peer_load(s, qaddr, &q);
    if (dest & 8u) return q.u[0] & 0xFFFFu;
    if (dest & 4u) return q.u[1] & 0xFFFFu;
    if (dest & 2u) return q.u[2] & 0xFFFFu;
    if (dest & 1u) return q.u[3] & 0xFFFFu;
    return 0u;
}

static void jit_helper_vu0_peer_isw(VuState* s, uint32_t qaddr, uint32_t dest, uint32_t val) noexcept {
    Vec4f v{};
    const uint32_t w = val & 0xFFFFu;
    v.u[0] = v.u[1] = v.u[2] = v.u[3] = w;
    jit_helper_vu0_peer_store(s, qaddr, &v, dest);
}

// ============================================================================
// Direct ARM64 + NEON + Scalar FP Machine Code Emitter
// ============================================================================

class Arm64Asm {
public:
    Arm64Asm(uint32_t* buf, size_t max_words) : buf_(buf), max_(max_words), pos_(0) {}

    bool      overflowed() const noexcept { return overflow_; }
    size_t    pos() const noexcept { return pos_; }
    uint32_t* data() const noexcept { return buf_; }
    uint32_t* cur_ptr() const noexcept { return buf_ + pos_; }

    void emit(uint32_t insn) noexcept {
        if (pos_ < max_) {
            buf_[pos_++] = insn;
        } else {
            overflow_ = true;
        }
    }

    void patch(size_t idx, uint32_t insn) noexcept {
        if (idx < max_) buf_[idx] = insn;
    }

    // Control flow
    void nop() noexcept { emit(0xD503201Fu); }
    void ret() noexcept { emit(0xD65F03C0u); }
    void br(uint32_t rn) noexcept { emit(0xD61F0000u | (rn << 5)); }
    void blr(uint32_t rn) noexcept { emit(0xD63F0000u | (rn << 5)); }

    void b(int32_t rel_words) noexcept {
        emit(0x14000000u | (static_cast<uint32_t>(rel_words) & 0x03FFFFFFu));
    }
    void bl(int32_t rel_words) noexcept {
        emit(0x94000000u | (static_cast<uint32_t>(rel_words) & 0x03FFFFFFu));
    }
    void bl_to(const uint32_t* target) noexcept {
        const ptrdiff_t diff = target - cur_ptr();
        bl(static_cast<int32_t>(diff));
    }
    void b_cond(uint32_t cond, int32_t rel_words) noexcept {
        emit(0x54000000u | ((static_cast<uint32_t>(rel_words) & 0x7FFFFu) << 5) | (cond & 0xFu));
    }
    void cbz_w(uint32_t rt, int32_t rel_words) noexcept {
        emit(0x34000000u | ((static_cast<uint32_t>(rel_words) & 0x7FFFFu) << 5) | rt);
    }
    void cbnz_w(uint32_t rt, int32_t rel_words) noexcept {
        emit(0x35000000u | ((static_cast<uint32_t>(rel_words) & 0x7FFFFu) << 5) | rt);
    }
    void cbz_x(uint32_t rt, int32_t rel_words) noexcept {
        emit(0xB4000000u | ((static_cast<uint32_t>(rel_words) & 0x7FFFFu) << 5) | rt);
    }
    void cbnz_x(uint32_t rt, int32_t rel_words) noexcept {
        emit(0xB5000000u | ((static_cast<uint32_t>(rel_words) & 0x7FFFFu) << 5) | rt);
    }
    void tbz_w(uint32_t rt, uint32_t bit, int32_t rel_words) noexcept {
        emit(0x36000000u | ((bit & 31u) << 19) | ((static_cast<uint32_t>(rel_words) & 0x3FFFu) << 5) | rt);
    }
    void tbnz_w(uint32_t rt, uint32_t bit, int32_t rel_words) noexcept {
        emit(0x37000000u | ((bit & 31u) << 19) | ((static_cast<uint32_t>(rel_words) & 0x3FFFu) << 5) | rt);
    }

    static constexpr uint32_t COND_EQ = 0;
    static constexpr uint32_t COND_NE = 1;
    static constexpr uint32_t COND_HS = 2;
    static constexpr uint32_t COND_LO = 3;
    static constexpr uint32_t COND_HI = 8;
    static constexpr uint32_t COND_LS = 9;
    static constexpr uint32_t COND_GE = 10;
    static constexpr uint32_t COND_LT = 11;
    static constexpr uint32_t COND_GT = 12; // Signed / FP >
    static constexpr uint32_t COND_LE = 13;

    // Moves & Immediates
    void movz_w(uint32_t rd, uint16_t imm, uint32_t hw = 0) noexcept {
        emit(0x52800000u | ((hw & 1u) << 21) | (static_cast<uint32_t>(imm) << 5) | rd);
    }
    void movk_w(uint32_t rd, uint16_t imm, uint32_t hw = 0) noexcept {
        emit(0x72800000u | ((hw & 1u) << 21) | (static_cast<uint32_t>(imm) << 5) | rd);
    }
    void movz_x(uint32_t rd, uint16_t imm, uint32_t hw = 0) noexcept {
        emit(0xD2800000u | ((hw & 3u) << 21) | (static_cast<uint32_t>(imm) << 5) | rd);
    }
    void movk_x(uint32_t rd, uint16_t imm, uint32_t hw = 0) noexcept {
        emit(0xF2800000u | ((hw & 3u) << 21) | (static_cast<uint32_t>(imm) << 5) | rd);
    }
    void mov_imm32(uint32_t rd, uint32_t imm) noexcept {
        if ((imm & 0xFFFFu) == 0u && imm != 0u) {
            movz_w(rd, static_cast<uint16_t>(imm >> 16), 1);
            return;
        }
        movz_w(rd, static_cast<uint16_t>(imm & 0xFFFFu), 0);
        if (imm >> 16) movk_w(rd, static_cast<uint16_t>(imm >> 16), 1);
    }
    void mov_imm64(uint32_t rd, uint64_t imm) noexcept {
        movz_x(rd, static_cast<uint16_t>(imm & 0xFFFFu), 0);
        if ((imm >> 16) & 0xFFFFu) movk_x(rd, static_cast<uint16_t>((imm >> 16) & 0xFFFFu), 1);
        if ((imm >> 32) & 0xFFFFu) movk_x(rd, static_cast<uint16_t>((imm >> 32) & 0xFFFFu), 2);
        if ((imm >> 48) & 0xFFFFu) movk_x(rd, static_cast<uint16_t>((imm >> 48) & 0xFFFFu), 3);
    }
    void mov_x(uint32_t rd, uint32_t rm) noexcept { emit(0xAA0003E0u | (rm << 16) | rd); }
    void mov_w(uint32_t rd, uint32_t rm) noexcept { emit(0x2A0003E0u | (rm << 16) | rd); }

    // GPR Arithmetic & Bitwise
    void add_x_imm(uint32_t rd, uint32_t rn, uint32_t imm12) noexcept {
        emit(0x91000000u | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void sub_x_imm(uint32_t rd, uint32_t rn, uint32_t imm12) noexcept {
        emit(0xD1000000u | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void tst_w_nibble(uint32_t rn, uint32_t nibble_idx) noexcept {
        // tst wn, #(0xF << (nibble_idx * 4)): verified encodings for nibbles 0..3
        static constexpr uint32_t kImm[4] = {0x72000C1Fu, 0x721C0C1Fu, 0x72180C1Fu, 0x72140C1Fu};
        emit(kImm[nibble_idx & 3u] | (rn << 5));
    }
    void add_w_imm(uint32_t rd, uint32_t rn, uint32_t imm12) noexcept {
        emit(0x11000000u | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void sub_w_imm(uint32_t rd, uint32_t rn, uint32_t imm12) noexcept {
        emit(0x51000000u | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void subs_w_imm(uint32_t rd, uint32_t rn, uint32_t imm12) noexcept {
        emit(0x71000000u | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void add_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x0B000000u | (rm << 16) | (rn << 5) | rd);
    }
    void sub_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x4B000000u | (rm << 16) | (rn << 5) | rd);
    }
    void sub_w_lsl(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t shift) noexcept {
        emit(0x4B000000u | (rm << 16) | ((shift & 31u) << 10) | (rn << 5) | rd);
    }
    void add_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x8B000000u | (rm << 16) | (rn << 5) | rd);
    }
    void sub_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0xCB000000u | (rm << 16) | (rn << 5) | rd);
    }
    void and_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x0A000000u | (rm << 16) | (rn << 5) | rd);
    }
    void and_w_exp(uint32_t rd, uint32_t rn) noexcept      { emit(0x12091C00u | (rn << 5) | rd); } // & 0x7F800000
    void ubfx_w_exp(uint32_t rd, uint32_t rn) noexcept     { emit(0x53177800u | (rn << 5) | rd); } // UBFX wD, wN, #23, #8
    void and_w_abs(uint32_t rd, uint32_t rn) noexcept      { emit(0x12007800u | (rn << 5) | rd); } // & 0x7FFFFFFF
    void and_w_sign(uint32_t rd, uint32_t rn) noexcept     { emit(0x12010000u | (rn << 5) | rd); } // & 0x80000000
    void and_w_clear_id(uint32_t rd, uint32_t rn) noexcept { emit(0x121A7400u | (rn << 5) | rd); } // & ~0x30
    void and_w_mask12(uint32_t rd, uint32_t rn) noexcept   { emit(0x12002C00u | (rn << 5) | rd); } // & 0xFFF
    void and_w_mask_imm(uint32_t rd, uint32_t rn, uint32_t low_bits) noexcept {
        // Low contiguous 1-bit mask of width `low_bits` (1..31): e.g. 10 -> 0x3FF, 24 -> 0xFFFFFF
        emit(0x12000000u | (((low_bits - 1u) & 0x3Fu) << 10) | (rn << 5) | rd);
    }
    void and_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x8A000000u | (rm << 16) | (rn << 5) | rd);
    }
    void and_x_lsr(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t shift) noexcept {
        emit(0x8A400000u | (rm << 16) | ((shift & 63u) << 10) | (rn << 5) | rd);
    }
    void bic_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x8A200000u | (rm << 16) | (rn << 5) | rd);
    }
    void lslv_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x9AC02000u | (rm << 16) | (rn << 5) | rd);
    }
    void tst_x_nibble_lsb(uint32_t rn) noexcept {
        // TST Xn, #0x1111111111111111 (hardware-verified via clang/objdump)
        emit(0xF200E01Fu | (rn << 5));
    }
    void mul_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x1B007C00u | (rm << 16) | (rn << 5) | rd);
    }
    void orr_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x2A000000u | (rm << 16) | (rn << 5) | rd);
    }
    void eor_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0x4A000000u | (rm << 16) | (rn << 5) | rd);
    }
    void orr_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept {
        emit(0xAA000000u | (rm << 16) | (rn << 5) | rd);
    }
    void cmp_w(uint32_t rn, uint32_t rm) noexcept {
        emit(0x6B00001Fu | (rm << 16) | (rn << 5));
    }
    void cmp_x(uint32_t rn, uint32_t rm) noexcept {
        emit(0xEB00001Fu | (rm << 16) | (rn << 5));
    }
    void cmp_w_imm(uint32_t rn, uint32_t imm12) noexcept {
        emit(0x7100001Fu | ((imm12 & 0xFFFu) << 10) | (rn << 5));
    }
    void cset_w(uint32_t rd, uint32_t cond) noexcept {
        emit(0x1A9F07E0u | (((cond ^ 1u) & 0xFu) << 12) | rd);
    }
    void sxth_w(uint32_t rd, uint32_t rn) noexcept {
        emit(0x13003C00u | (rn << 5) | rd);
    }
    void uxth_w(uint32_t rd, uint32_t rn) noexcept {
        emit(0x53003C00u | (rn << 5) | rd);
    }
    void lsl_w(uint32_t rd, uint32_t rn, uint32_t shift) noexcept {
        if (shift == 0u) { if (rd != rn) mov_w(rd, rn); return; }
        const uint32_t immr = (32u - shift) & 31u;
        const uint32_t imms = (31u - shift) & 31u;
        emit(0x53000000u | (immr << 16) | (imms << 10) | (rn << 5) | rd);
    }
    void ubfiz_w(uint32_t rd, uint32_t rn, uint32_t lsb, uint32_t width) noexcept {
        // UBFIZ Wd, Wn, #lsb, #width == UBFM Wd, Wn, #(32 - lsb) & 31, #(width - 1)
        const uint32_t immr = (32u - lsb) & 31u;
        const uint32_t imms = (width - 1u) & 31u;
        emit(0x53000000u | (immr << 16) | (imms << 10) | (rn << 5) | rd);
    }
    void lsr_w(uint32_t rd, uint32_t rn, uint32_t shift) noexcept {
        if (shift == 0u) { if (rd != rn) mov_w(rd, rn); return; }
        emit(0x53007C00u | ((shift & 31u) << 16) | (rn << 5) | rd);
    }
    void lsl_x(uint32_t rd, uint32_t rn, uint32_t shift) noexcept {
        if (shift == 0u) { if (rd != rn) mov_x(rd, rn); return; }
        const uint32_t immr = (64u - shift) & 63u;
        const uint32_t imms = (63u - shift) & 63u;
        emit(0xD3400000u | (immr << 16) | (imms << 10) | (rn << 5) | rd);
    }
    void lsr_x(uint32_t rd, uint32_t rn, uint32_t shift) noexcept {
        if (shift == 0u) { if (rd != rn) mov_x(rd, rn); return; }
        emit(0xD340FC00u | ((shift & 63u) << 16) | (rn << 5) | rd);
    }

    // System FPCR + single-instruction FPCR bitmask helpers (verified via clang/objdump)
    void mrs_fpcr(uint32_t rt) noexcept { emit(0xD53B4400u | rt); }
    void msr_fpcr(uint32_t rt) noexcept { emit(0xD51B4400u | rt); }
    void and_x_clear_fz(uint32_t rd, uint32_t rn) noexcept { emit(0x9267F800u | (rn << 5) | rd); } // ~0x01000000
    void orr_x_set_rz(uint32_t rd, uint32_t rn) noexcept   { emit(0xB26A0400u | (rn << 5) | rd); } // | 0x00C00000
    void orr_x_set_fz_rz(uint32_t rd, uint32_t rn) noexcept { emit(0xB26A0800u | (rn << 5) | rd); } // | 0x01C00000

    // Scalar Single-Precision FP (for zero-spill inline DIV/SQRT/RSQRT and CLIP stubs!)
    void fmov_s_w(uint32_t sd, uint32_t wn) noexcept { emit(0x1E270000u | (wn << 5) | sd); }
    void fmov_w_s(uint32_t wd, uint32_t sn) noexcept { emit(0x1E260000u | (sn << 5) | wd); }
    void fmov_s_1(uint32_t sd) noexcept              { emit(0x1E2E1000u | (sd & 31u)); } // FMOV sD, #1.0
    void dup_s_elem(uint32_t sd, uint32_t vn, uint32_t idx) noexcept {
        emit(0x5E040400u | ((idx & 3u) << 19) | ((vn & 31u) << 5) | (sd & 31u)); // MOV sD, vN.s[idx]
    }
    void dup_d_elem(uint32_t dd, uint32_t vn, uint32_t idx) noexcept {
        emit(0x5E080400u | ((idx & 1u) << 20) | ((vn & 31u) << 5) | (dd & 31u)); // MOV dD, vN.d[idx]
    }
    void fdiv_s(uint32_t sd, uint32_t sn, uint32_t sm) noexcept {
        emit(0x1E201800u | (sm << 16) | (sn << 5) | sd);
    }
    void fsqrt_s(uint32_t sd, uint32_t sn) noexcept { emit(0x1E21C000u | (sn << 5) | sd); }
    void fneg_s(uint32_t sd, uint32_t sn) noexcept  { emit(0x1E214000u | (sn << 5) | sd); }
    void fcmp_s(uint32_t sn, uint32_t sm) noexcept  { emit(0x1E202000u | (sm << 16) | (sn << 5)); }
    void str_s(uint32_t st, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0xBD000000u | (((byte_off >> 2) & 0xFFFu) << 10) | ((rn & 31u) << 5) | (st & 31u));
    }
    void str_s_reg(uint32_t st, uint32_t rn, uint32_t rm) noexcept {
        emit(0xBC206800u | (rm << 16) | (rn << 5) | st);
    }
    void str_d(uint32_t dt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0xFD000000u | (((byte_off >> 3) & 0xFFFu) << 10) | ((rn & 31u) << 5) | (dt & 31u));
    }
    void str_d_reg(uint32_t dt, uint32_t rn, uint32_t rm) noexcept {
        emit(0xFC206800u | (rm << 16) | (rn << 5) | dt);
    }

    // Memory Loads / Stores (incl. ARMv8-A Acquire/Release atomics for SPSC MTGS ring)
    void ldrb(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0x39400000u | ((byte_off & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void ldar_x(uint32_t rt, uint32_t rn) noexcept  { emit(0xC8DFFC00u | (rn << 5) | rt); }
    void stlr_x(uint32_t rt, uint32_t rn) noexcept  { emit(0xC89FFC00u | (rn << 5) | rt); }
    void ldarb_w(uint32_t rt, uint32_t rn) noexcept { emit(0x08DFFC00u | (rn << 5) | rt); }
    void ldrh(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0x79400000u | (((byte_off >> 1) & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void strh(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0x79000000u | (((byte_off >> 1) & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void ldr_w(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0xB9400000u | (((byte_off >> 2) & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void str_w(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0xB9000000u | (((byte_off >> 2) & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void ldr_x(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0xF9400000u | (((byte_off >> 3) & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void str_x(uint32_t rt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0xF9000000u | (((byte_off >> 3) & 0xFFFu) << 10) | (rn << 5) | rt);
    }
    void ldr_x_idx_lsl3(uint32_t rt, uint32_t rn, uint32_t rm) noexcept {
        emit(0xF8607800u | (rm << 16) | (rn << 5) | rt);
    }
    void ldr_q(uint32_t qt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0x3DC00000u | (((byte_off >> 4) & 0xFFFu) << 10) | (rn << 5) | qt);
    }
    void str_q(uint32_t qt, uint32_t rn, uint32_t byte_off) noexcept {
        emit(0x3D800000u | (((byte_off >> 4) & 0xFFFu) << 10) | (rn << 5) | qt);
    }
    void ldr_q_reg(uint32_t qt, uint32_t rn, uint32_t rm) noexcept {
        emit(0x3CE06800u | (rm << 16) | (rn << 5) | qt);
    }
    void str_q_reg(uint32_t qt, uint32_t rn, uint32_t rm) noexcept {
        emit(0x3CA06800u | (rm << 16) | (rn << 5) | qt);
    }
    void stp_x_pre(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xA9800000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }
    void stp_x_post(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xA8800000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }
    void ldp_x_post(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xA8C00000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }
    void stp_x(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xA9000000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }
    void ldp_x(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xA9400000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }
    void stp_d(uint32_t dt1, uint32_t dt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0x6D000000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (dt2 << 10) | (rn << 5) | dt1);
    }
    void ldp_d(uint32_t dt1, uint32_t dt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0x6D400000u | ((static_cast<uint32_t>(byte_off >> 3) & 0x7Fu) << 15) | (dt2 << 10) | (rn << 5) | dt1);
    }
    void stp_q(uint32_t qt1, uint32_t qt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xAD000000u | ((static_cast<uint32_t>(byte_off >> 4) & 0x7Fu) << 15) | (qt2 << 10) | (rn << 5) | qt1);
    }
    void ldp_q(uint32_t qt1, uint32_t qt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xAD400000u | ((static_cast<uint32_t>(byte_off >> 4) & 0x7Fu) << 15) | (qt2 << 10) | (rn << 5) | qt1);
    }
    void stp_q_post(uint32_t qt1, uint32_t qt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xAC800000u | ((static_cast<uint32_t>(byte_off >> 4) & 0x7Fu) << 15) | (qt2 << 10) | (rn << 5) | qt1);
    }
    void ldp_q_post(uint32_t qt1, uint32_t qt2, uint32_t rn, int32_t byte_off) noexcept {
        emit(0xACC00000u | ((static_cast<uint32_t>(byte_off >> 4) & 0x7Fu) << 15) | (qt2 << 10) | (rn << 5) | qt1);
    }

    // ARM64 NEON 128-bit Vector SIMD (.4S / .16B)
    void mov_v(uint32_t vd, uint32_t vn) noexcept {
        if (vd == vn) return;
        emit(0x4EA01C00u | (vn << 16) | (vn << 5) | vd);
    }
    void orr_v(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA01C00u | (vm << 16) | (vn << 5) | vd);
    }
    void bit_v(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x6EA01C00u | (vm << 16) | (vn << 5) | vd);
    }
    void cmeq_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x6EA08C00u | (vm << 16) | (vn << 5) | vd);
    }
    void cmeq_4s_zero(uint32_t vd, uint32_t vn) noexcept { emit(0x4EA09800u | (vn << 5) | vd); }
    void cmlt_4s_zero(uint32_t vd, uint32_t vn) noexcept { emit(0x4EA0A800u | (vn << 5) | vd); }
    void cmtst_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA08C00u | (vm << 16) | (vn << 5) | vd);
    }
    void fcmgt_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x6EA0E400u | (vm << 16) | (vn << 5) | vd);
    }
    void fabs_4s(uint32_t vd, uint32_t vn) noexcept { emit(0x4EA0F800u | (vn << 5) | vd); }
    void add_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA08400u | (vm << 16) | (vn << 5) | vd);
    }
    void addv_4s(uint32_t sd, uint32_t vn) noexcept { emit(0x4EB1B800u | (vn << 5) | sd); }
    void fadd_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4E20D400u | (vm << 16) | (vn << 5) | vd);
    }
    void fsub_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA0D400u | (vm << 16) | (vn << 5) | vd);
    }
    void fmul_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x6E20DC00u | (vm << 16) | (vn << 5) | vd);
    }
    void fmul_4s_elem(uint32_t vd, uint32_t vn, uint32_t vm, uint32_t idx) noexcept {
        const uint32_t l = idx & 1u;
        const uint32_t h = (idx >> 1) & 1u;
        const uint32_t m = (vm >> 4) & 1u;
        emit(0x4F809000u | (l << 21) | (m << 20) | ((vm & 0xFu) << 16) | (h << 11) | (vn << 5) | vd);
    }
    void fmaxnm_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4E20C400u | (vm << 16) | (vn << 5) | vd);
    }
    void fminnm_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA0C400u | (vm << 16) | (vn << 5) | vd);
    }
    void sshr_4s_31(uint32_t vd, uint32_t vn) noexcept { emit(0x4F210400u | (vn << 5) | vd); }
    void ushr_4s_1(uint32_t vd, uint32_t vn) noexcept  { emit(0x6F3F0400u | (vn << 5) | vd); }
    void ushr_4s_31(uint32_t vd, uint32_t vn) noexcept { emit(0x6F210400u | (vn << 5) | vd); }
    void eor_v(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x6E201C00u | (vm << 16) | (vn << 5) | vd);
    }
    void and_v(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4E201C00u | (vm << 16) | (vn << 5) | vd);
    }
    void bic_v(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4E601C00u | (vm << 16) | (vn << 5) | vd);
    }
    void smax_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA06400u | (vm << 16) | (vn << 5) | vd);
    }
    void smin_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept {
        emit(0x4EA06C00u | (vm << 16) | (vn << 5) | vd);
    }
    void fneg_4s(uint32_t vd, uint32_t vn) noexcept { emit(0x6EA0F800u | (vn << 5) | vd); }
    void dup_4s_elem(uint32_t vd, uint32_t vn, uint32_t idx) noexcept {
        const uint32_t imm5 = ((idx & 3u) << 3) | 4u;
        emit(0x4E000400u | (imm5 << 16) | (vn << 5) | vd);
    }
    void dup_4s_gpr(uint32_t vd, uint32_t rn) noexcept { emit(0x4E040C00u | (rn << 5) | vd); }
    void ins_s_elem(uint32_t vd, uint32_t dst_idx, uint32_t vn, uint32_t src_idx) noexcept {
        const uint32_t imm5 = ((dst_idx & 3u) << 3) | 4u;
        const uint32_t imm4 = (src_idx & 3u) << 2;
        emit(0x6E000400u | (imm5 << 16) | (imm4 << 11) | (vn << 5) | vd);
    }
    void ins_d_elem(uint32_t vd, uint32_t dst_idx, uint32_t vn, uint32_t src_idx) noexcept {
        const uint32_t imm5 = ((dst_idx & 1u) << 4) | 8u;
        const uint32_t imm4 = (src_idx & 1u) << 3;
        emit(0x6E000400u | (imm5 << 16) | (imm4 << 11) | (vn << 5) | vd);
    }
    void ins_s_gpr(uint32_t vd, uint32_t dst_idx, uint32_t rn) noexcept {
        const uint32_t imm5 = ((dst_idx & 3u) << 3) | 4u;
        emit(0x4E001C00u | (imm5 << 16) | (rn << 5) | vd);
    }
    void umov_w_s(uint32_t rd, uint32_t vn, uint32_t idx) noexcept {
        const uint32_t imm5 = ((idx & 3u) << 3) | 4u;
        emit(0x0E003C00u | (imm5 << 16) | (vn << 5) | rd);
    }
    void ext_16b(uint32_t vd, uint32_t vn, uint32_t vm, uint32_t imm4) noexcept {
        emit(0x6E000000u | (vm << 16) | ((imm4 & 0xFu) << 11) | (vn << 5) | vd);
    }
    void scvtf_4s(uint32_t vd, uint32_t vn) noexcept  { emit(0x4E21D800u | (vn << 5) | vd); }
    void fcvtzs_4s(uint32_t vd, uint32_t vn) noexcept { emit(0x4EA1B800u | (vn << 5) | vd); }

private:
    uint32_t* buf_;
    size_t    max_;
    size_t    pos_;
    bool      overflow_ = false;
};

// ============================================================================
// Register Allocation & Stack Frame Layout Constants
// ============================================================================

constexpr uint32_t REG_STATE    = 19; // x19 = VuState*
constexpr uint32_t REG_DMEM     = 20; // x20 = data_mem
constexpr uint32_t REG_MASKTBL  = 22; // x22 = kDestMaskTable
constexpr uint32_t REG_CYCLES   = 23; // w23 = cycles_done
constexpr uint32_t REG_MAXCYC   = 24; // w24 = max_cycles
constexpr uint32_t REG_NEXTPC   = 25; // w25 = next_pc / branch target
constexpr uint32_t REG_JMPTBL   = 26; // x26 = indirect jump table (free for VI when !uses_indirect)
constexpr uint32_t REG_QDELAY   = 27; // w27 = q_delay (free for VI when !uses_q)
constexpr uint32_t REG_PDELAY   = 28; // w28 = p_delay (free for VI when !uses_p)

constexpr uint32_t VREG_VF0     = 24; // (0, 0, 0, 1)
constexpr uint32_t VREG_ACC     = 25; // ACC
constexpr uint32_t VREG_FMAX    = 26; // (+FMAX, +FMAX, +FMAX, +FMAX)
constexpr uint32_t VREG_NFMAX   = 27; // (-FMAX, -FMAX, -FMAX, -FMAX)
constexpr uint32_t VREG_UP      = 28; // Upper staged result
constexpr uint32_t VREG_LO      = 29; // Lower staged result
constexpr uint32_t VREG_SCR0    = 30; // Scratch 0
constexpr uint32_t VREG_SCR1    = 31; // Scratch 1

constexpr int32_t kFrameSize     = 688;
constexpr int32_t kOffSavedFpcr  = 160;
constexpr int32_t kOffBranchCond = 168;
constexpr int32_t kOffViTmp      = 172;
constexpr int32_t kOffUpSave     = 176;
constexpr int32_t kOffPeerTmp    = 192;
constexpr int32_t kOffStickyVec  = 208; // 16B deferred 0-ADDV sticky (Z/S/U/O) OR-accumulator!
constexpr int32_t kOffXgkickSave = 224; // 224..671: 28 x 16B stack slots for fast XGKICK stp/ldp q!
constexpr int32_t kOffXgkickLr   = 672; // 672..679: saved LR (x30) for shared out-of-line xgkick_cold_stub!

// ============================================================================
// Shared Zero-Spill ARM64 Leaf Stubs (Emitted ONCE at offset 0 of MAP_JIT Arena!)
//   Preserves ALL v0..v27 (and VREG_UP where required), x3..x8 (cached VIs), and x19..x28!
//   ZERO NEON spills, ZERO FPCR switches, ZERO C++ call overhead!
// ============================================================================

struct SharedArenaStubs {
    const uint32_t* fmac_flags          = nullptr; // VREG_UP, w10=dest_mask -> exact MAC/STATUS + clamp
    const uint32_t* fmac_sticky         = nullptr; // VREG_UP, w10=dest_mask -> 0-ADDV sticky O/U/S/Z + clamp/flush
    const uint32_t* fmac_sticky_fz      = nullptr; // VREG_UP, w10=dest_mask -> lean FZ=1 sticky O/S/Z (0 underflow check!)
    const uint32_t* flush_sticky        = nullptr; // Reduces [sp+kOffStickyVec] into status_pipe[0][9:6] & zeroes
    const uint32_t* fdiv_div            = nullptr; // w11=ua, w12=ub -> exact q_pending, status_pipe[0], REG_QDELAY=7
    const uint32_t* fdiv_div_fz         = nullptr; // Zero-stack FP FZ=1|RZ fast DIV (updates status_pipe[0] I/D)
    const uint32_t* fdiv_div_fz_nostat  = nullptr; // Zero-stack FP FZ=1|RZ fast DIV (0 status RMW when !uses_mac_status!)
    const uint32_t* fdiv_inv_fz         = nullptr; // Zero-stack FP FZ=1|RZ fast 1.0f/ub (1 fmov, 1 branch!)
    const uint32_t* fdiv_inv_fz_nostat  = nullptr; // Zero-stack FP FZ=1|RZ fast 1.0f/ub (0 status RMW!)
    const uint32_t* fdiv_sqrt           = nullptr; // w12=ub -> exact q_pending, status_pipe[0], REG_QDELAY=7
    const uint32_t* fdiv_sqrt_fz        = nullptr; // Zero-stack FZ=1|RZ fast SQRT (updates status_pipe[0] I/D)
    const uint32_t* fdiv_sqrt_fz_nostat = nullptr; // Zero-stack FZ=1|RZ fast SQRT (0 status RMW)
    const uint32_t* fdiv_rsqrt          = nullptr; // w11=ua, w12=ub -> exact q_pending, status_pipe[0], REG_QDELAY=13
    const uint32_t* fdiv_rsqrt_fz       = nullptr; // Zero-stack FZ=1|RZ fast RSQRT (updates status_pipe[0] I/D)
    const uint32_t* fdiv_rsqrt_fz_nostat= nullptr; // Zero-stack FZ=1|RZ fast RSQRT (0 status RMW)
    const uint32_t* xgkick_mtgs_fast    = nullptr; // 128-bit NEON SPSC MTGS ring enqueue (preserves v0..v27 & cached VIs!)
    size_t          reserved_bytes      = 0;
};

struct JitWriteGuard {
    JitWriteGuard() noexcept { pthread_jit_write_protect_np(0); }
    ~JitWriteGuard() noexcept { pthread_jit_write_protect_np(1); }
    JitWriteGuard(const JitWriteGuard&) = delete;
    JitWriteGuard& operator=(const JitWriteGuard&) = delete;
};

static bool emit_shared_arena_stubs(uint8_t* code_base, size_t code_cap,
                                    uint64_t* xgkicks_ptr, SharedArenaStubs& out) {
    uint32_t* buf = reinterpret_cast<uint32_t*>(code_base);
    Arm64Asm a(buf, code_cap / 4u);

    // Helper: emit inline PS2 u32 clamp on register `reg` using w13=0x7F800000, w14=0x7F7FFFFF, w15=0x80000000, temp w16
    auto emit_clamp_u32_reg = [&](uint32_t reg) {
        a.and_w(16, reg, 13); // exp = reg & 0x7F800000
        const size_t not_sub = a.pos();
        a.nop(); // CBNZ w16, check_inf
        a.and_w(reg, reg, 15); // flush subnormal -> signed zero
        const size_t done_sub = a.pos();
        a.nop(); // B done
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - not_sub);
            a.patch(not_sub, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        a.cmp_w(16, 13);
        const size_t not_inf = a.pos();
        a.nop(); // B.NE done
        a.and_w(reg, reg, 15);
        a.orr_w(reg, reg, 14); // clamp Inf/NaN -> sign | FMAX
        const size_t end_pos = a.pos();
        {
            const int32_t r1 = static_cast<int32_t>(end_pos - done_sub);
            a.patch(done_sub, 0x14000000u | (static_cast<uint32_t>(r1) & 0x03FFFFFFu));
            const int32_t r2 = static_cast<int32_t>(end_pos - not_inf);
            a.patch(not_inf, 0x54000000u | ((static_cast<uint32_t>(r2) & 0x7FFFFu) << 5) | Arm64Asm::COND_NE);
        }
    };

    // Helper: finalize fdiv result in w11, status_id in w9, delay in `delay_val` (restores x15..x17)
    auto emit_fdiv_commit = [&](uint16_t delay_val) {
        a.str_w(11, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_pending)));
        a.movz_w(REG_QDELAY, delay_val);
        const uint32_t sp_off = static_cast<uint32_t>(offsetof(VuState, status_pipe));
        a.ldr_w(16, REG_STATE, sp_off);
        a.movz_w(17, 0x0FCFu); // clear I(4)/D(5), keep [11:6] & [3:0]
        a.and_w(16, 16, 17);
        a.orr_w(16, 16, 9);
        a.lsl_w(17, 9, 6);
        a.orr_w(16, 16, 17);
        a.movz_w(17, 0x0FFFu);
        a.and_w(16, 16, 17);
        a.str_w(16, REG_STATE, sp_off);
        a.ldr_x(17, 31, 16);
        a.ldp_x(15, 16, 31, 0);
        a.add_x_imm(31, 31, 32u);
        a.ret();
    };

    static_assert(offsetof(VuState, mac_pipe) % 16 == 0, "mac_pipe must be 16-byte aligned");
    static_assert(offsetof(VuState, status_pipe) % 16 == 0, "status_pipe must be 16-byte aligned");
    static_assert(offsetof(VuState, clip_pipe) % 16 == 0, "clip_pipe must be 16-byte aligned");

    // 1. Branchless 4-lane ARM64 NEON `fmac_flags` stub:
    //    VREG_UP (v28), w10 = dest_mask (0..15) -> exact MAC/STATUS + Inf/Subnormal clamp (ZERO branches!)
    //    Preserves ALL v0..v27; uses v29/v30/v31 + w9..w13!
    out.fmac_flags = a.cur_ptr();
    {
        // Load 4-lane enable mask into v29
        a.lsl_w(11, 10, 4);
        a.ldr_q_reg(29, REG_MASKTBL, 11);

        // (a) Sign bits S [7:4]: cmlt #0 & lane_en & {8,4,2,1} -> addv -> w9
        a.cmlt_4s_zero(30, VREG_UP);
        a.and_v(30, 30, 29);
        a.ldr_q(31, REG_MASKTBL, kTblOffMacLaneBits);
        a.and_v(30, 30, 31);
        a.addv_4s(30, 30);
        a.umov_w_s(9, 30, 0);
        a.lsl_w(9, 9, 4);

        // (b) Overflow bits O [15:12] + clamp Inf/NaN -> (sign | FMAX) on enabled lanes
        a.ldr_q(31, REG_MASKTBL, kTblOffExpMask);
        a.and_v(30, VREG_UP, 31);
        a.cmeq_4s(31, 30, 31);            // exp == 0x7F800000
        a.and_v(31, 31, 29);              // v31 = is_ovf & lane_en
        a.ldr_q(30, REG_MASKTBL, kTblOffSignMask);
        a.and_v(30, VREG_UP, 30);         // sign
        a.orr_v(30, 30, VREG_FMAX);       // sign | FMAX
        a.bit_v(VREG_UP, 30, 31);         // VREG_UP = is_ovf ? (sign | FMAX) : VREG_UP
        a.ldr_q(30, REG_MASKTBL, kTblOffMacLaneBits);
        a.and_v(31, 31, 30);
        a.addv_4s(31, 31);
        a.umov_w_s(11, 31, 0);
        a.lsl_w(11, 11, 12);
        a.orr_w(9, 9, 11);

        // (c) Zero bits Z [3:0] & Underflow bits U [11:8] + flush subnormals -> signed zero
        a.ldr_q(31, REG_MASKTBL, kTblOffExpMask);
        a.and_v(30, VREG_UP, 31);
        a.cmeq_4s_zero(30, 30);           // exp == 0
        a.and_v(30, 30, 29);              // v30 = is_zero & lane_en
        a.ldr_q(31, REG_MASKTBL, kTblOffMacLaneBits);
        a.and_v(31, 30, 31);
        a.addv_4s(31, 31);
        a.umov_w_s(11, 31, 0);
        a.orr_w(9, 9, 11);

        // Underflow = is_zero & ((v28 & 0x7FFFFFFF) != 0)
        a.ldr_q(31, REG_MASKTBL, kTblOffSignMask);
        a.and_v(29, VREG_UP, 31);         // v29 = sign_bits (lane_en already folded in v30)
        a.eor_v(31, VREG_UP, 29);         // v31 = |v28| (= mant where exp==0)
        a.cmtst_4s(31, 31, 31);           // mant != 0
        a.and_v(31, 31, 30);              // v31 = is_und & lane_en
        a.bit_v(VREG_UP, 29, 31);         // flush subnormal -> signed zero
        a.ldr_q(30, REG_MASKTBL, kTblOffMacLaneBits);
        a.and_v(31, 31, 30);
        a.addv_4s(31, 31);
        a.umov_w_s(11, 31, 0);
        a.lsl_w(11, 11, 8);
        a.orr_w(9, 9, 11);

        // (d) Write mac_pipe[0] & branchlessly update status_pipe[0]
        a.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, mac_pipe)));
        const uint32_t sp_off = static_cast<uint32_t>(offsetof(VuState, status_pipe));
        a.ldr_w(11, REG_STATE, sp_off);
        a.movz_w(12, 0x0FF0u);
        a.and_w(11, 11, 12);
        a.tst_w_nibble(9, 0);
        a.cset_w(12, Arm64Asm::COND_NE);
        a.tst_w_nibble(9, 1);
        a.cset_w(13, Arm64Asm::COND_NE);
        a.lsl_w(13, 13, 1);
        a.orr_w(12, 12, 13);
        a.tst_w_nibble(9, 2);
        a.cset_w(13, Arm64Asm::COND_NE);
        a.lsl_w(13, 13, 2);
        a.orr_w(12, 12, 13);
        a.tst_w_nibble(9, 3);
        a.cset_w(13, Arm64Asm::COND_NE);
        a.lsl_w(13, 13, 3);
        a.orr_w(12, 12, 13);
        a.orr_w(11, 11, 12);
        a.lsl_w(12, 12, 6);
        a.orr_w(11, 11, 12);
        a.movz_w(13, 0x0FFFu);
        a.and_w(11, 11, 13);
        a.str_w(11, REG_STATE, sp_off);
        a.ret();
    }

    // 2. Zero-spill native ARM64 FP `fdiv_div` stub: w11 = ua, w12 = ub -> q_pending, REG_QDELAY = 7
    //    Preserves VREG_UP (v28), ALL v0..v27, x0..x8, x15..x17, and x19..x28!
    out.fdiv_div = a.cur_ptr();
    {
        a.sub_x_imm(31, 31, 32u);
        a.stp_x(15, 16, 31, 0);
        a.str_x(17, 31, 16);
        a.mov_imm32(13, 0x7F800000u);
        a.mov_imm32(14, kFmaxBits);
        a.mov_imm32(15, 0x80000000u);
        emit_clamp_u32_reg(11); // ua clamped
        emit_clamp_u32_reg(12); // ub clamped

        a.movz_w(9, 0); // w9 = status_id
        a.mov_imm32(17, 0x7FFFFFFFu);
        a.and_w(16, 12, 17); // ub_mag
        const size_t b_nonzero = a.pos();
        a.nop(); // CBNZ w16, b_nonzero

        // b == 0: sign = (ua ^ ub) & 0x80000000
        a.eor_w(10, 11, 12);
        a.and_w(10, 10, 15);
        a.and_w(16, 11, 17); // ua_mag
        const size_t a_nonzero_div0 = a.pos();
        a.nop(); // CBNZ w16, x_div_0
        // 0 / 0 -> res = sign, status_id = 0x10 (I)
        a.mov_w(11, 10);
        a.movz_w(9, 0x10u);
        const size_t div_done0 = a.pos();
        a.nop(); // B commit
        // x / 0 -> res = sign | FMAX, status_id = 0x20 (D)
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - a_nonzero_div0);
            a.patch(a_nonzero_div0, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        a.orr_w(11, 10, 14);
        a.movz_w(9, 0x20u);
        const size_t div_done1 = a.pos();
        a.nop(); // B commit

        // b != 0 (99.99% fast path!):
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - b_nonzero);
            a.patch(b_nonzero, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        a.and_w(16, 11, 17); // ua_mag
        const size_t a_nonzero = a.pos();
        a.nop(); // CBNZ w16, do_fdiv
        // 0 / b -> sign = (ua ^ ub) & 0x80000000
        a.eor_w(11, 11, 12);
        a.and_w(11, 11, 15);
        const size_t div_done2 = a.pos();
        a.nop(); // B commit

        {
            const int32_t rel = static_cast<int32_t>(a.pos() - a_nonzero);
            a.patch(a_nonzero, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        a.fmov_s_w(30, 11);
        a.fmov_s_w(31, 12);
        a.fdiv_s(30, 30, 31);
        a.fmov_w_s(11, 30);
        emit_clamp_u32_reg(11);

        const size_t commit_pos = a.pos();
        {
            a.patch(div_done0, 0x14000000u | (static_cast<uint32_t>(commit_pos - div_done0) & 0x03FFFFFFu));
            a.patch(div_done1, 0x14000000u | (static_cast<uint32_t>(commit_pos - div_done1) & 0x03FFFFFFu));
            a.patch(div_done2, 0x14000000u | (static_cast<uint32_t>(commit_pos - div_done2) & 0x03FFFFFFu));
        }
        emit_fdiv_commit(7u);
    }

    // 6. Zero-spill native ARM64 FP `fdiv_sqrt` stub: w12 = ub -> q_pending, REG_QDELAY = 7
    out.fdiv_sqrt = a.cur_ptr();
    {
        a.sub_x_imm(31, 31, 32u);
        a.stp_x(15, 16, 31, 0);
        a.str_x(17, 31, 16);
        a.mov_imm32(13, 0x7F800000u);
        a.mov_imm32(14, kFmaxBits);
        a.mov_imm32(15, 0x80000000u);
        emit_clamp_u32_reg(12);

        a.movz_w(9, 0);
        a.mov_imm32(17, 0x7FFFFFFFu);
        a.and_w(16, 12, 17); // ub_mag
        const size_t b_nonzero = a.pos();
        a.nop(); // CBNZ w16, do_sqrt
        a.movz_w(11, 0);
        const size_t done0 = a.pos();
        a.nop(); // B commit

        {
            const int32_t rel = static_cast<int32_t>(a.pos() - b_nonzero);
            a.patch(b_nonzero, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        // If ub < 0 -> status_id = 0x10 (I)
        a.tbz_w(12, 31, 2);
        a.movz_w(9, 0x10u);
        a.fmov_s_w(31, 16); // |ub|
        a.fsqrt_s(30, 31);
        a.fmov_w_s(11, 30);
        emit_clamp_u32_reg(11);

        const size_t commit_pos = a.pos();
        a.patch(done0, 0x14000000u | (static_cast<uint32_t>(commit_pos - done0) & 0x03FFFFFFu));
        emit_fdiv_commit(7u);
    }

    // 7. Zero-spill native ARM64 FP `fdiv_rsqrt` stub: w11 = ua, w12 = ub -> q_pending, REG_QDELAY = 13
    out.fdiv_rsqrt = a.cur_ptr();
    {
        a.sub_x_imm(31, 31, 32u);
        a.stp_x(15, 16, 31, 0);
        a.str_x(17, 31, 16);
        a.mov_imm32(13, 0x7F800000u);
        a.mov_imm32(14, kFmaxBits);
        a.mov_imm32(15, 0x80000000u);
        emit_clamp_u32_reg(11);
        emit_clamp_u32_reg(12);

        a.movz_w(9, 0);
        a.and_w(10, 11, 15); // sign = ua & 0x80000000
        a.mov_imm32(17, 0x7FFFFFFFu);
        a.and_w(16, 12, 17); // ub_mag
        const size_t b_nonzero = a.pos();
        a.nop(); // CBNZ w16, b_nonzero

        // b == 0
        a.and_w(16, 11, 17); // ua_mag
        const size_t a_nonzero_0 = a.pos();
        a.nop(); // CBNZ w16, x_rsqrt_0
        a.mov_w(11, 10);
        a.movz_w(9, 0x10u);
        const size_t done0 = a.pos();
        a.nop();
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - a_nonzero_0);
            a.patch(a_nonzero_0, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        a.orr_w(11, 10, 14);
        a.movz_w(9, 0x20u);
        const size_t done1 = a.pos();
        a.nop();

        // b != 0
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - b_nonzero);
            a.patch(b_nonzero, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 16u);
        }
        a.tbz_w(12, 31, 2);
        a.movz_w(9, 0x10u);
        a.and_w(12, 11, 17); // ua_mag
        const size_t a_nonzero = a.pos();
        a.nop(); // CBNZ w12, do_rsqrt
        a.mov_w(11, 10);
        const size_t done2 = a.pos();
        a.nop();

        {
            const int32_t rel = static_cast<int32_t>(a.pos() - a_nonzero);
            a.patch(a_nonzero, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 12u);
        }
        a.fmov_s_w(30, 11); // ua
        a.fmov_s_w(31, 16); // |ub|
        a.fsqrt_s(31, 31);
        a.fdiv_s(30, 30, 31);
        a.fmov_w_s(11, 30);
        emit_clamp_u32_reg(11);

        const size_t commit_pos = a.pos();
        a.patch(done0, 0x14000000u | (static_cast<uint32_t>(commit_pos - done0) & 0x03FFFFFFu));
        a.patch(done1, 0x14000000u | (static_cast<uint32_t>(commit_pos - done1) & 0x03FFFFFFu));
        a.patch(done2, 0x14000000u | (static_cast<uint32_t>(commit_pos - done2) & 0x03FFFFFFu));
        emit_fdiv_commit(13u);
    }

    // 7b. Zero-stack FP-domain FZ=1|RZ fast FDIV/SQRT/RSQRT stubs (99.999% normal-divisor fastpath):
    //     Inputs: s30 = ua (kind != 1), s31 = ub — starts FP divide/sqrt IMMEDIATELY in parallel with
    //     exponent guard checks and stores s29 directly via STR s29 (0 NEON<->GPR critical-path stalls!).
    //     Falls back via direct B to exact fdiv_div/sqrt/rsqrt (with w11/w12 already loaded) on abnormal inputs.
    auto emit_b_to = [&](const uint32_t* target) {
        const ptrdiff_t diff = target - a.cur_ptr();
        a.b(static_cast<int32_t>(diff));
    };
    auto emit_fdiv_fz_variant = [&](int kind, bool update_status) -> const uint32_t* {
        // kind: 0 = DIV (s30/s31), 1 = SQRT (sqrt(s31)), 2 = RSQRT (s30/sqrt(s31)), 3 = INV (1.0f/s31)
        const uint32_t* entry = a.cur_ptr();
        const uint32_t* slow  = (kind == 0 || kind == 3) ? out.fdiv_div : ((kind == 1) ? out.fdiv_sqrt : out.fdiv_rsqrt);
        std::vector<std::pair<size_t, uint32_t>> slow_brs;
        // Kick off hardware FP unit immediately in parallel with GPR exponent validation!
        if (kind == 0) {
            a.fdiv_s(29, 30, 31);
        } else if (kind == 3) {
            a.fmov_s_1(30);
            a.fdiv_s(29, 30, 31);
        } else if (kind == 1) {
            a.fsqrt_s(29, 31);
        } else {
            a.fsqrt_s(29, 31);
            a.fdiv_s(29, 30, 29);
        }
        a.fmov_w_s(12, 31); // w12 = ub bits (also ready for slow fallback!)
        if (kind == 0 || kind == 2) {
            a.fmov_w_s(11, 30); // w11 = ua bits (also ready for slow fallback!)
        }
        if (kind == 1 || kind == 2) {
            // SQRT / RSQRT: negative ub sets I flag -> slow path
            slow_brs.emplace_back(a.pos(), 0x37000000u | (31u << 19) | 12u); // TBNZ w12, #31, slow
            a.nop();
        }
        // Single-branch normal-exponent check: exp in [1..254] iff (exp - 1) <= 253 unsigned!
        a.ubfx_w_exp(13, 12);
        a.sub_w_imm(13, 13, 1u);
        a.cmp_w_imm(13, 253u);
        slow_brs.emplace_back(a.pos(), 0x54000000u | Arm64Asm::COND_HI); // B.HI slow (0, subnormal, Inf, NaN)
        a.nop();
        if (kind == 0 || kind == 2) {
            a.ubfx_w_exp(13, 11);
            a.cmp_w_imm(13, 255u);
            slow_brs.emplace_back(a.pos(), 0x54000000u | Arm64Asm::COND_EQ); // B.EQ slow (ua Inf/NaN)
            a.nop();
        }
        a.str_s(29, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_pending)));
        a.movz_w(REG_QDELAY, (kind == 2) ? 13u : 7u);
        if (update_status) {
            const uint32_t sp_off = static_cast<uint32_t>(offsetof(VuState, status_pipe));
            a.ldr_w(13, REG_STATE, sp_off);
            a.and_w_clear_id(13, 13);
            a.str_w(13, REG_STATE, sp_off);
        }
        a.ret();

        const size_t slow_pos = a.pos();
        for (const auto& br : slow_brs) {
            const int32_t rel = static_cast<int32_t>(slow_pos) - static_cast<int32_t>(br.first);
            if ((br.second & 0x7E000000u) == 0x36000000u) {
                a.patch(br.first, br.second | ((static_cast<uint32_t>(rel) & 0x3FFFu) << 5));
            } else {
                a.patch(br.first, br.second | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5));
            }
        }
        if (kind == 3) {
            a.movz_w(11, 0x3F80u, 1); // w11 = 1.0f for fdiv_div slow path!
        }
        emit_b_to(slow);
        return entry;
    };
    out.fdiv_div_fz          = emit_fdiv_fz_variant(0, true);
    out.fdiv_div_fz_nostat   = emit_fdiv_fz_variant(0, false);
    out.fdiv_inv_fz          = emit_fdiv_fz_variant(3, true);
    out.fdiv_inv_fz_nostat   = emit_fdiv_fz_variant(3, false);
    out.fdiv_sqrt_fz         = emit_fdiv_fz_variant(1, true);
    out.fdiv_sqrt_fz_nostat  = emit_fdiv_fz_variant(1, false);
    out.fdiv_rsqrt_fz        = emit_fdiv_fz_variant(2, true);
    out.fdiv_rsqrt_fz_nostat = emit_fdiv_fz_variant(2, false);

    // 5. 128-bit NEON SPSC MTGS ring `xgkick_mtgs_fast` stub (Wave 3: zero NEON spills + post-inc 64B copy!):
    //    Inputs:  x19 = VuState*, x20 = data_mem (16 KiB), w13 = start_qword
    //    Preserves ALL v0..v27, x0..x8 & x15..x17 (all cached VIs!), x13, and x19..x28!
    //    (q28..q31 are dead at Step 4 of emit_single_cycle -> 0 NEON stack save/restore!)
    //    Returns: w9 == 0 (fast enqueued & done)
    //             w9 == 1 (cold bail — untouched, caller invokes jit_helper_xgkick(REG_STATE, w13))
    //             w9 == 2 (enqueued & published via STLR, consumer sleeping — caller invokes x11(x10) ONLY!)
    static_assert(sizeof(size_t) == sizeof(uint64_t), "VuMtgsRingView::unflushed_bytes must be 64-bit");
    out.xgkick_mtgs_fast = a.cur_ptr();
    {
        // Save cached VI registers x0..x8 & x15..x17 (96B, 16B aligned SP; ZERO NEON saves!)
        a.sub_x_imm(31, 31, 96u);
        a.stp_x(0, 1, 31, 0);
        a.stp_x(2, 3, 31, 16);
        a.stp_x(4, 5, 31, 32);
        a.stp_x(6, 7, 31, 48);
        a.stp_x(8, 15, 31, 64);
        a.stp_x(16, 17, 31, 80);

        std::vector<std::pair<size_t, uint32_t>> bail_patches;
        std::vector<size_t> epilogue_b_patches;
        auto bail_if_cbz_x = [&](uint32_t rt) {
            bail_patches.emplace_back(a.pos(), 0xB4000000u | rt);
            a.nop();
        };
        auto bail_if_cbnz_x = [&](uint32_t rt) {
            bail_patches.emplace_back(a.pos(), 0xB5000000u | rt);
            a.nop();
        };
        auto bail_if_cond = [&](uint32_t cond) {
            bail_patches.emplace_back(a.pos(), 0x54000000u | (cond & 0xFu));
            a.nop();
        };
        auto emit_b_epilogue = [&]() {
            epilogue_b_patches.push_back(a.pos());
            a.nop();
        };

        // Preconditions: xgkick_cb == nullptr && mtgs_ring != nullptr && mtgs_ring->ring != nullptr
        a.ldr_x(0, REG_STATE, static_cast<uint32_t>(offsetof(VuState, xgkick_cb)));
        bail_if_cbnz_x(0);
        a.ldr_x(1, REG_STATE, static_cast<uint32_t>(offsetof(VuState, mtgs_ring)));
        bail_if_cbz_x(1);
        a.ldr_x(2, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, ring)));
        bail_if_cbz_x(2);

        // Phase 1: Walk GIFtags up to 1024 qwords + EOP; allow COD3 single-reg A+D unless SIGNAL/FINISH/LABEL!
        a.and_w_mask_imm(3, 13, 10u); // w3 = start = start_qword & 0x3FF (preserved!)
        a.mov_w(4, 3);                // w4 = qw
        a.movz_w(5, 0);               // w5 = sent

        const size_t tag_loop = a.pos();
        a.lsl_w(6, 4, 4);
        a.add_x(6, REG_DMEM, 6);
        a.ldp_x(7, 8, 6, 0);          // x7 = tag.lo, x8 = tag.hi

        a.add_w_imm(4, 4, 1u);
        a.and_w_mask_imm(4, 4, 10u);
        a.add_w_imm(5, 5, 1u);
        a.cmp_w_imm(5, 1024u);
        bail_if_cond(Arm64Asm::COND_HI);

        a.and_w_mask_imm(9, 7, 15u);  // w9 = nloop = lo & 0x7FFF
        const size_t nloop_zero_br = a.pos();
        a.nop();                      // CBZ w9, check_eop

        a.lsr_x(10, 7, 58u);
        a.and_w_mask_imm(10, 10, 2u); // w10 = flg = (lo >> 58) & 3
        a.lsr_x(11, 7, 60u);          // w11 = nr = (lo >> 60) & 0xF
        a.cbnz_w(11, 2);
        a.movz_w(11, 16u);            // if (nr == 0) nreg = 16

        const size_t flg_not_packed_br = a.pos();
        a.nop();                      // CBNZ w10, flg_not_packed

        // flg == 0 (PACKED): data_qwc = nloop * nreg
        a.mul_w(12, 9, 11);
        a.add_w(14, 5, 12);
        a.cmp_w_imm(14, 1024u);
        bail_if_cond(Arm64Asm::COND_HI);

        // Single-reg A+D fastpath (COD3 TEX0/ALPHA/TEST/ZBUF setup tags) vs multi-reg vertex bursts
        a.cmp_w_imm(11, 1u);
        const size_t multi_reg_br = a.pos();
        a.nop();                      // B.NE multi_reg_check
        a.and_w_mask_imm(14, 8, 4u);  // low nibble of hi
        a.cmp_w_imm(14, 0xEu);
        const size_t single_non_ad_br = a.pos();
        a.nop();                      // B.NE advance_data_qwc

        // Single-reg A+D scan (w9 = nloop <= 1023): bail ONLY if SIGNAL(0x60)/FINISH(0x61)/LABEL(0x62)
        a.mov_w(14, 4);               // w14 = sqw
        a.mov_w(15, 9);               // w15 = remaining
        const size_t ad_scan_loop = a.pos();
        a.lsl_w(16, 14, 4);
        a.add_x(16, REG_DMEM, 16);
        a.ldrb(17, 16, 8u);           // p[8]
        a.and_w_mask_imm(17, 17, 7u); // gs_reg = p[8] & 0x7F
        a.sub_w_imm(17, 17, 0x60u);   // 0x60..0x62 -> 0..2 unsigned
        a.cmp_w_imm(17, 2u);
        bail_if_cond(Arm64Asm::COND_LS);
        a.add_w_imm(14, 14, 1u);
        a.and_w_mask_imm(14, 14, 10u);
        a.subs_w_imm(15, 15, 1u);
        a.b_cond(Arm64Asm::COND_NE, static_cast<int32_t>(ad_scan_loop) - static_cast<int32_t>(a.pos()));
        const size_t ad_done_br = a.pos();
        a.nop();                      // B advance_data_qwc

        // Multi-reg PACKED (nreg >= 2): branchless SWAR 0xE-nibble test across active nibbles [0..nreg-1]!
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - multi_reg_br);
            a.patch(multi_reg_br, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_NE);
        }
        a.movz_w(15, 64u);
        a.sub_w_lsl(15, 15, 11, 2u);     // w15 = 64 - 4*nreg (0..56)
        a.lslv_x(14, 8, 15);             // shift active nibbles to top; bottom (16-nreg) nibbles = 0x0 (!= 0xE)
        a.and_x_lsr(15, 14, 14, 1u);     // bit 4k+1 = b2 & b1
        a.and_x_lsr(15, 15, 14, 2u);     // bit 4k+1 = b3 & b2 & b1
        a.lsr_x(15, 15, 1u);             // bit 4k+0 = b3 & b2 & b1
        a.bic_x(15, 15, 14);             // bit 4k+0 = (b3 & b2 & b1) & ~b0  (1 iff nibble == 0b1110 = 0xE!)
        a.tst_x_nibble_lsb(15);          // TST x15, #0x1111111111111111 -> Z=0 iff ANY active nibble == 0xE!
        bail_if_cond(Arm64Asm::COND_NE);
        const size_t multi_done_br = a.pos();
        a.nop();                         // B advance_data_qwc

        // flg != 0 (REGLIST or IMAGE)
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - flg_not_packed_br);
            a.patch(flg_not_packed_br, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 10u);
        }
        a.cmp_w_imm(10, 1u);
        const size_t flg_image_br = a.pos();
        a.nop();                      // B.NE flg_image
        // flg == 1 (REGLIST): data_qwc = (nloop * nreg + 1) >> 1
        a.mul_w(12, 9, 11);
        a.add_w_imm(12, 12, 1u);
        a.lsr_w(12, 12, 1u);
        const size_t reglist_check_br = a.pos();
        a.nop();                      // B check_and_advance

        // flg >= 2 (IMAGE): data_qwc = nloop
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - flg_image_br);
            a.patch(flg_image_br, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_NE);
        }
        a.mov_w(12, 9);

        // check_and_advance: verify sent + data_qwc <= 1024
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - reglist_check_br);
            a.patch(reglist_check_br, 0x14000000u | (static_cast<uint32_t>(rel) & 0x03FFFFFFu));
        }
        a.add_w(14, 5, 12);
        a.cmp_w_imm(14, 1024u);
        bail_if_cond(Arm64Asm::COND_HI);

        // advance_data_qwc: qw = (qw + data_qwc) & 0x3FF; sent += data_qwc
        const size_t advance_pos = a.pos();
        {
            a.patch(single_non_ad_br, 0x54000000u | ((static_cast<uint32_t>(advance_pos - single_non_ad_br) & 0x7FFFFu) << 5) | Arm64Asm::COND_NE);
            a.patch(ad_done_br,       0x14000000u | (static_cast<uint32_t>(advance_pos - ad_done_br) & 0x03FFFFFFu));
            a.patch(multi_done_br,    0x14000000u | (static_cast<uint32_t>(advance_pos - multi_done_br) & 0x03FFFFFFu));
        }
        a.add_w(4, 4, 12);
        a.and_w_mask_imm(4, 4, 10u);
        a.add_w(5, 5, 12);

        // check_eop: loop until EOP (bit 15 of tag.lo) is set
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - nloop_zero_br);
            a.patch(nloop_zero_br, 0x34000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 9u);
        }
        a.tbz_w(7, 15u, static_cast<int32_t>(tag_loop) - static_cast<int32_t>(a.pos()));

        // Phase 2: SPSC Ring Space & Wrap Check
        a.lsl_w(6, 5, 4);                                                                  // x6 = payload_bytes = sent << 4
        a.add_x_imm(7, 6, 16u);                                                            // x7 = total = 16 + payload_bytes
        a.ldr_x(8, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, local_wpos)));        // x8 = &local_write_pos_
        a.ldr_x(9, 8, 0u);                                                                 // x9 = wpos
        a.ldr_x(10, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, ring_size)));        // x10 = ring_size
        a.ldr_x(11, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, ring_mask)));        // x11 = ring_mask
        a.and_x(12, 9, 11);                                                                // x12 = offset = wpos & ring_mask
        a.add_x(14, 12, 7);                                                                // x14 = offset + total
        a.cmp_x(14, 10);
        bail_if_cond(Arm64Asm::COND_HI);                                                   // ring end wrap -> bail cold (WrapSkip)

        a.ldr_x(14, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, cached_rpos)));      // x14 = &cached_read_pos_
        a.ldr_x(15, 14, 0u);                                                               // x15 = cached_rpos
        a.sub_x(16, 9, 15);
        a.add_x(16, 16, 7);                                                                // x16 = (wpos - cached_rpos) + total
        a.cmp_x(16, 10);
        const size_t have_space_br = a.pos();
        a.nop();                                                                           // B.LS have_space

        // Refresh cached_rpos via LDAR(rpos_atomic)
        a.ldr_x(16, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, rpos_atomic)));
        a.ldar_x(15, 16);
        a.str_x(15, 14, 0u);                                                               // *cached_rpos = fresh_rpos
        a.sub_x(16, 9, 15);
        a.add_x(16, 16, 7);
        a.cmp_x(16, 10);
        bail_if_cond(Arm64Asm::COND_HI);                                                   // ring full -> bail cold

        // Phase 3: Write 16B MtgsHeader + 4x Unrolled 64-Byte Cacheline Copy (handles 1024-qw VU1 DMEM wrap!)
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - have_space_br);
            a.patch(have_space_br, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_LS);
        }
        a.add_x(10, 2, 12);                                                                // x10 = dst = ring + offset
        a.ldr_w(14, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, op_path1)));         // hdr.op (1)
        a.lsl_x(15, 6, 32u);                                                               // hdr.payload_bytes << 32
        a.orr_x(14, 14, 15);                                                               // hdr_lo
        a.movz_x(15, 0u);                                                                  // hdr_hi = 0 (arg1 = 0)
        a.stp_x_post(14, 15, 10, 16);                                                      // write MtgsHeader, dst += 16

        // first_qwc = min(sent, 1024 - start), rem_qwc = sent - first_qwc
        a.movz_w(11, 1024u);
        a.sub_w(11, 11, 3);                                                                // w11 = 1024 - start (1..1024)
        a.cmp_w(5, 11);
        a.b_cond(Arm64Asm::COND_HI, 2);
        a.mov_w(11, 5);                                                                    // first_qwc = sent (no wrap)
        a.sub_w(12, 5, 11);                                                                // w12 = rem_qwc

        // Helper: 128-bit NEON 64B post-increment cacheline copy (2x ldp_q_post + 2x stp_q_post) + branchless tail!
        // Uses scratch q28..q31 (dead at Step 4 of emit_single_cycle); advances x16=src, x10=dst.
        auto emit_copy_qwords = [&](uint32_t cnt_reg) {
            a.cmp_w_imm(cnt_reg, 4u);
            const size_t tail_br = a.pos();
            a.nop();                                                                       // B.LO tail
            const size_t loop64 = a.pos();
            a.ldp_q_post(28, 29, 16, 32);
            a.ldp_q_post(30, 31, 16, 32);
            a.stp_q_post(28, 29, 10, 32);
            a.stp_q_post(30, 31, 10, 32);
            a.sub_w_imm(cnt_reg, cnt_reg, 4u);
            a.cmp_w_imm(cnt_reg, 4u);
            a.b_cond(Arm64Asm::COND_HS, static_cast<int32_t>(loop64) - static_cast<int32_t>(a.pos()));
            {
                const int32_t rel = static_cast<int32_t>(a.pos() - tail_br);
                a.patch(tail_br, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_LO);
            }
            // Branchless 2-bit tail (0..3 qwords remaining in cnt_reg):
            a.tbz_w(cnt_reg, 1u, 3);                                                       // skip 32B if bit 1 == 0
            a.ldp_q_post(30, 31, 16, 32);
            a.stp_q_post(30, 31, 10, 32);
            a.tbz_w(cnt_reg, 0u, 5);                                                       // skip 16B if bit 0 == 0
            a.ldr_q(30, 16, 0);
            a.str_q(30, 10, 0);
            a.add_x_imm(16, 16, 16u);
            a.add_x_imm(10, 10, 16u);
        };

        a.lsl_w(16, 3, 4);
        a.add_x(16, REG_DMEM, 16);                                                         // x16 = vu1_data + (start << 4)
        emit_copy_qwords(11);

        const size_t copy_done_br = a.pos();
        a.nop();                                                                           // CBZ w12, copy_done
        a.mov_x(16, REG_DMEM);                                                             // wrapped to qw 0!
        emit_copy_qwords(12);

        // Phase 4: Commit xgkick_addr, stats_.xgkicks, local_wpos, and threshold STLR + LDARB publish!
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - copy_done_br);
            a.patch(copy_done_br, 0x34000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 12u);
        }
        a.str_w(3, REG_STATE, static_cast<uint32_t>(offsetof(VuState, xgkick_addr)));
        if (xgkicks_ptr) {
            a.mov_imm64(14, reinterpret_cast<uint64_t>(xgkicks_ptr));
            a.ldr_x(15, 14, 0u);
            a.add_x_imm(15, 15, 1u);
            a.str_x(15, 14, 0u);
        }

        a.add_x(9, 9, 7);                                                                  // x9 = new_wpos = wpos + total
        a.str_x(9, 8, 0u);                                                                 // *local_wpos = new_wpos

        a.ldr_x(10, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, unflushed_bytes)));
        a.ldr_x(11, 10, 0u);
        a.add_x(11, 11, 7);                                                                // x11 = new_unflushed
        a.ldr_x(12, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, flush_threshold)));
        a.cmp_x(11, 12);
        const size_t publish_br = a.pos();
        a.nop();                                                                           // B.HS do_publish

        a.str_x(11, 10, 0u);                                                               // *unflushed_bytes = new_unflushed
        a.movz_w(9, 0u);
        emit_b_epilogue();

        // do_publish: zero *unflushed_bytes, STLR(wpos_atomic, new_wpos) strictly before LDARB(sleeping_atomic)
        {
            const int32_t rel = static_cast<int32_t>(a.pos() - publish_br);
            a.patch(publish_br, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_HS);
        }
        a.movz_x(14, 0u);
        a.str_x(14, 10, 0u);                                                               // *unflushed_bytes = 0
        a.ldr_x(15, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, wpos_atomic)));
        a.stlr_x(9, 15);                                                                   // write_pos_.store(new_wpos, seq_cst)
        a.ldr_x(16, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, sleeping_atomic)));
        a.cbz_x(16, 3);                                                                    // defensive: null -> mov w9,#0; b epilogue
        a.ldarb_w(17, 16);                                                                 // consumer_sleeping_.load(seq_cst)
        a.cbnz_w(17, 3);                                                                   // sleeping != 0 -> need_wake
        a.movz_w(9, 0u);
        emit_b_epilogue();

        // need_wake: load wake_fn (x11) & wake_ctx (x10); if wake_fn != nullptr return w9 = 2
        a.ldr_x(11, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, wake_fn)));
        a.cbz_x(11, 4);
        a.ldr_x(10, 1, static_cast<uint32_t>(offsetof(VuMtgsRingView, wake_ctx)));
        a.movz_w(9, 2u);
        emit_b_epilogue();
        a.movz_w(9, 0u);
        emit_b_epilogue();

        // bail: return w9 = 1 (untouched ring/state -> caller runs jit_helper_xgkick!)
        const size_t bail_pos = a.pos();
        for (const auto& bp : bail_patches) {
            const int32_t rel = static_cast<int32_t>(bail_pos) - static_cast<int32_t>(bp.first);
            a.patch(bp.first, bp.second | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5));
        }
        a.movz_w(9, 1u);

        // Shared epilogue: restore cached VI registers x0..x8, x15..x17 and return (0 NEON restores!)
        const size_t epilogue_pos = a.pos();
        for (size_t ep : epilogue_b_patches) {
            const int32_t rel = static_cast<int32_t>(epilogue_pos) - static_cast<int32_t>(ep);
            a.patch(ep, 0x14000000u | (static_cast<uint32_t>(rel) & 0x03FFFFFFu));
        }
        a.ldp_x(16, 17, 31, 80);
        a.ldp_x(8, 15, 31, 64);
        a.ldp_x(6, 7, 31, 48);
        a.ldp_x(4, 5, 31, 32);
        a.ldp_x(2, 3, 31, 16);
        a.ldp_x(0, 1, 31, 0);
        a.add_x_imm(31, 31, 96u);
        a.ret();
    }

    // 9. Zero-ADDV sticky-only FMAC stub (`fmac_sticky`):
    //    VREG_UP (v28), w10 = dest_mask -> clamps Inf/NaN & flushes subnormals on enabled lanes,
    //    and ORs per-lane 4-bit (O<<3 | U<<2 | S<<1 | Z) mask into [sp + kOffStickyVec].
    //    ZERO ADDV.4S, ZERO UMOV, ZERO TST/CSET, ZERO VuState flag memory accesses!
    //    Preserves ALL v0..v27, x3..x8, and x19..x28!
    out.fmac_sticky = a.cur_ptr();
    {
        a.lsl_w(11, 10, 4);
        a.ldr_q_reg(29, REG_MASKTBL, 11);             // v29 = lane_en

        // (a) Overflow (O = bit 3) + clamp Inf/NaN -> sign | FMAX
        a.ldr_q(31, REG_MASKTBL, kTblOffExpMask);
        a.and_v(30, VREG_UP, 31);                     // exp
        a.cmeq_4s(31, 30, 31);                        // exp == 0x7F800000
        a.and_v(31, 31, 29);                          // v31 = M_O
        a.ldr_q(30, REG_MASKTBL, kTblOffSignMask);
        a.and_v(30, VREG_UP, 30);                     // sign
        a.orr_v(30, 30, VREG_FMAX);                   // sign | FMAX
        a.bit_v(VREG_UP, 30, 31);                     // clamp Inf/NaN -> sign | FMAX
        a.ushr_4s_31(31, 31);                         // O (bit 0)
        a.add_4s(31, 31, 31);                         // 2*O
        a.add_4s(31, 31, 31);                         // 4*O
        a.add_4s(31, 31, 31);                         // v31 = 8*O (bit 3)

        // (b) Sign (S = bit 1)
        a.cmlt_4s_zero(30, VREG_UP);
        a.and_v(30, 30, 29);                          // M_S
        a.ushr_4s_31(30, 30);                         // S (bit 0)
        a.add_4s(30, 30, 30);                         // 2*S (bit 1)
        a.orr_v(31, 31, 30);                          // v31 = 8*O | 2*S

        // (c) Zero (Z = bit 0)
        a.ldr_q(30, REG_MASKTBL, kTblOffExpMask);
        a.and_v(30, VREG_UP, 30);
        a.cmeq_4s_zero(30, 30);                       // exp == 0
        a.and_v(29, 30, 29);                          // v29 = M_Z (lane_en consumed)
        a.ushr_4s_31(30, 29);                         // Z (bit 0)
        a.orr_v(31, 31, 30);                          // v31 = 8*O | 2*S | Z

        // (d) Underflow (U = bit 2) + fold into [sp + kOffStickyVec] + flush subnormals -> signed zero
        a.ldr_q(30, REG_MASKTBL, kTblOffSignMask);
        a.and_v(30, VREG_UP, 30);                     // sign
        a.eor_v(30, VREG_UP, 30);                     // |VREG_UP| (mantissa where exp==0)
        a.cmtst_4s(30, 30, 30);                       // mant != 0
        a.and_v(30, 30, 29);                          // M_U = M_Z & (mant != 0)
        a.ushr_4s_31(30, 30);                         // U (bit 0)
        a.add_4s(30, 30, 30);                         // 2*U
        a.add_4s(30, 30, 30);                         // 4*U (bit 2)
        a.orr_v(31, 31, 30);                          // v31 = 8*O | 4*U | 2*S | Z

        a.ldr_q(30, 31, static_cast<uint32_t>(kOffStickyVec));
        a.orr_v(31, 31, 30);
        a.str_q(31, 31, static_cast<uint32_t>(kOffStickyVec));

        a.ldr_q(30, REG_MASKTBL, kTblOffSignMask);
        a.and_v(30, VREG_UP, 30);                     // sign
        a.bit_v(VREG_UP, 30, 29);                     // flush subnormal -> signed zero (zeros keep sign)
        a.ret();
    }

    // 9b. Lean FZ=1 sticky-only FMAC stub (`fmac_sticky_fz`, Wave 4):
    //     Used when !needs_underflow_flag (hardware FZ=1 already flushes subnormals to signed zero!).
    //     Omits all underflow detection & manual subnormal flush -> 21 linear NEON insns!
    out.fmac_sticky_fz = a.cur_ptr();
    {
        a.lsl_w(11, 10, 4);
        a.ldr_q_reg(29, REG_MASKTBL, 11);             // v29 = lane_en

        // (a) Overflow (O = bit 3) + clamp Inf/NaN -> sign | FMAX
        a.ldr_q(31, REG_MASKTBL, kTblOffExpMask);
        a.and_v(30, VREG_UP, 31);                     // exp
        a.cmeq_4s(31, 30, 31);                        // exp == 0x7F800000
        a.and_v(31, 31, 29);                          // v31 = M_O
        a.ldr_q(30, REG_MASKTBL, kTblOffSignMask);
        a.and_v(30, VREG_UP, 30);                     // sign
        a.orr_v(30, 30, VREG_FMAX);                   // sign | FMAX
        a.bit_v(VREG_UP, 30, 31);                     // clamp Inf/NaN -> sign | FMAX
        a.ushr_4s_31(31, 31);                         // O (bit 0)
        a.add_4s(31, 31, 31);                         // 2*O
        a.add_4s(31, 31, 31);                         // 4*O
        a.add_4s(31, 31, 31);                         // v31 = 8*O (bit 3)

        // (b) Sign (S = bit 1)
        a.cmlt_4s_zero(30, VREG_UP);
        a.and_v(30, 30, 29);                          // M_S
        a.ushr_4s_31(30, 30);                         // S (bit 0)
        a.add_4s(30, 30, 30);                         // 2*S (bit 1)
        a.orr_v(31, 31, 30);                          // v31 = 8*O | 2*S

        // (c) Zero (Z = bit 0) + fold into [sp + kOffStickyVec]
        a.ldr_q(30, REG_MASKTBL, kTblOffExpMask);
        a.and_v(30, VREG_UP, 30);
        a.cmeq_4s_zero(30, 30);                       // exp == 0
        a.and_v(29, 30, 29);                          // v29 = M_Z
        a.ushr_4s_31(30, 29);                         // Z (bit 0)
        a.orr_v(31, 31, 30);                          // v31 = 8*O | 2*S | Z

        a.ldr_q(30, 31, static_cast<uint32_t>(kOffStickyVec));
        a.orr_v(31, 31, 30);
        a.str_q(31, 31, static_cast<uint32_t>(kOffStickyVec));
        a.ret();
    }

    // 10. Reduce deferred 128-bit sticky accumulator [sp + kOffStickyVec] -> status_pipe[0][9:6] and zero!
    //     Preserves ALL v0..v28, x3..x8, x19..x28; uses only v30, v31, w9, w10!
    out.flush_sticky = a.cur_ptr();
    {
        a.ldr_q(30, 31, static_cast<uint32_t>(kOffStickyVec));
        a.ext_16b(31, 30, 30, 8);
        a.orr_v(30, 30, 31);
        a.ext_16b(31, 30, 30, 4);
        a.orr_v(30, 30, 31);
        a.umov_w_s(9, 30, 0);
        a.cbz_w(9, 7);                                // Fast exit if nothing accumulated!
        a.lsl_w(9, 9, 6);                             // shift [3:0] -> [9:6] (ZS/SS/US/OS)
        const uint32_t sp_off = static_cast<uint32_t>(offsetof(VuState, status_pipe));
        a.ldr_w(10, REG_STATE, sp_off);
        a.orr_w(10, 10, 9);
        a.str_w(10, REG_STATE, sp_off);
        a.movz_x(9, 0u);
        a.stp_x(9, 9, 31, kOffStickyVec);             // zero [sp + kOffStickyVec]
        a.ret();
    }

    if (a.overflowed()) return false;
    out.reserved_bytes = (a.pos() * 4u + 15u) & ~15u;
    return out.reserved_bytes <= code_cap;
}

inline int32_t sign_ext11(uint32_t v) noexcept {
    const uint32_t x = v & 0x7FFu;
    return (x & 0x400u) ? static_cast<int32_t>(x | 0xFFFFF800u) : static_cast<int32_t>(x);
}

inline int32_t sign_ext5(uint32_t v) noexcept {
    const uint32_t x = v & 0x1Fu;
    return (x & 0x10u) ? static_cast<int32_t>(x | 0xFFFFFFE0u) : static_cast<int32_t>(x);
}

inline bool is_branch_lower(uint32_t up, uint32_t lo) noexcept {
    if (up & 0x80000000u) return false;
    const uint32_t op7 = lo >> 25;
    return op7 == 0x20u || op7 == 0x21u || op7 == 0x24u || op7 == 0x25u ||
           op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu);
}

inline bool is_fmac_upper(uint32_t up) noexcept {
    const uint32_t func = up & 0x3Fu;
    if (func < 0x3Cu) {
        // MAX/MIN (0x10..0x17, 0x1D, 0x1F, 0x2B, 0x2F) do NOT update MAC/STATUS
        if (func >= 0x10u && func <= 0x17u) return false;
        if (func == 0x1Du || func == 0x1Fu || func == 0x2Bu || func == 0x2Fu) return false;
        return func <= 0x2Eu;
    }
    const uint32_t sp2 = (((up >> 6) & 0x1Fu) << 2) | (func & 3u);
    if (sp2 <= 0x0Fu) return true; // ADDA/SUBA/MADDA/MSUBAbc
    if (sp2 >= 0x18u && sp2 <= 0x1Cu) return true; // MULAbc, MULAq
    if (sp2 == 0x1Eu) return true; // MULAi
    if (sp2 >= 0x20u && sp2 <= 0x2Eu && sp2 != 0x2Bu) return true; // ADDA*/SUBA*/MULA*/MADDA*/MSUBA*/OPMULA
    return false;
}

inline uint64_t hash_micro_bank(const uint8_t* mem, size_t size_bytes, bool is_vu1, bool has_vu0_peer) noexcept {
    // 4-way parallel hardware ARMv8 CRC32C (~15x faster than serial FNV-1a on Apple Silicon!)
    // Combines 4 independent 32-bit CRC32C lanes (128 bits of entropy) -> SplitMix64 finalizer.
    const uint32_t tag = is_vu1 ? 0x13579BDFu : (has_vu0_peer ? 0x2468ACE1u : 0x9E3779B9u);
    uint32_t c0 = tag ^ static_cast<uint32_t>(size_bytes);
    uint32_t c1 = tag ^ 0xA5A55A5Au;
    uint32_t c2 = tag ^ 0x3C6EF372u;
    uint32_t c3 = tag ^ 0xBB67AE85u;
    const uint64_t* words = reinterpret_cast<const uint64_t*>(mem);
    const size_t n = size_bytes / 8u;
    size_t i = 0u;
    for (; i + 4u <= n; i += 4u) {
        c0 = __crc32cd(c0, words[i + 0u]);
        c1 = __crc32cd(c1, words[i + 1u]);
        c2 = __crc32cd(c2, words[i + 2u]);
        c3 = __crc32cd(c3, words[i + 3u]);
    }
    for (; i < n; ++i) {
        c0 = __crc32cd(c0, words[i]);
    }
    uint64_t h0 = (static_cast<uint64_t>(c0) << 32) | static_cast<uint64_t>(c1);
    uint64_t h1 = (static_cast<uint64_t>(c2) << 32) | static_cast<uint64_t>(c3);
    h0 ^= (h0 >> 30);
    h0 *= 0xBF58476D1CE4E5B9ULL;
    h1 ^= (h1 >> 27);
    h1 *= 0x94D049BB133111EBULL;
    uint64_t h = h0 ^ (h1 * 0x9E3779B97F4A7C15ULL);
    h ^= (h >> 31);
    return h;
}

inline uint64_t mix_entry_hash(uint64_t bank_hash, uint32_t start_pc) noexcept {
    uint64_t h = bank_hash ^ (static_cast<uint64_t>(start_pc) * 0x9E3779B97F4A7C15ULL);
    h ^= (h >> 30);
    h *= 0xBF58476D1CE4E5B9ULL;
    return h;
}

using VuJitEntryFn = uint32_t (*)(VuState* s, uint32_t start_pc, uint32_t max_cycles, const void* mask_tbl);

struct CompiledProgram {
    VuJitEntryFn         fn                  = nullptr;
    size_t               code_bytes          = 0;
    bool                 is_interp_fallback  = false;
    bool                 track_mac_status    = true;
    bool                 track_clip          = true;
    bool                 uses_q              = true;
    bool                 uses_p              = true;
    uint16_t             fz_livein_no_u_mask = 0u; // VI bitmask requiring (s.vi[r] & 0x0F00) == 0 on entry for FZ=1
    std::vector<void*>   jump_table;
    std::vector<uint8_t> no_ind_entry;             // 1 if direct/JR entry at PC idx must bail to FZ=0 interpreter
};

struct FastCacheSlot {
    const uint8_t* micro_mem           = nullptr;
    uint64_t       micro_gen           = UINT64_MAX;
    uint64_t       entry_word          = 0;
    VuJitEntryFn   fn                  = nullptr;
    bool           is_interp_fallback  = false;
    bool           track_mac_status    = true;
    bool           track_clip          = true;
    bool           uses_q              = true;
    bool           uses_p              = true;
    uint16_t       fz_livein_no_u_mask = 0u;
    const uint8_t* no_ind_entry_ptr    = nullptr;
    uint32_t       no_ind_entry_len    = 0u;
};

struct ProgramAnalysis {
    std::vector<uint8_t>  reachable;
    std::vector<uint8_t>  pc_mac_live;      // 1 if FMAC at idx must compute MAC/STATUS
    std::vector<uint8_t>  pc_mac_pipe;      // 1 if cycle idx must shift mac_pipe/status_pipe
    std::vector<uint8_t>  pc_clip_pipe;     // 1 if cycle idx must shift clip_pipe
    std::vector<uint8_t>  pc_fmac_stall;    // 0..3 exact PS2 FMAC 4-cycle RAW stall cycles at this PC
    std::vector<uint8_t>  pc_q_live;        // 1 if forward CFG max_q_delay > 0 at cycle idx (else 0 Q checks!)
    std::vector<uint8_t>  pc_p_live;        // 1 if forward CFG max_p_delay > 0 at cycle idx (else 0 P checks!)
    std::vector<uint8_t>  pc_acc_live_out;  // 4-bit mask of ACC lanes live AFTER cycle idx
    std::vector<uint8_t>  pc_i_known;       // 1 if VuState::i is a compile-time constant entering cycle idx
    std::vector<uint32_t> pc_i_val;         // Compile-time constant value of VuState::i when pc_i_known[idx]==1
    std::vector<uint32_t> pc_vf_fin_xyz;    // Bitmask of VFs with proven-finite XYZ entering cycle idx
    std::vector<uint32_t> pc_vf_fin_w;      // Bitmask of VFs with proven-finite W entering cycle idx
    std::vector<uint8_t>  pc_acc_fin_xyz;   // 1 if ACC.xyz is proven-finite entering cycle idx
    std::vector<uint8_t>  pc_acc_fin_w;     // 1 if ACC.w is proven-finite entering cycle idx
    std::vector<uint8_t>  pc_q_fin;         // 1 if VuState::q is proven-finite entering cycle idx
    std::vector<uint8_t>  no_ind_entry;     // 1 if direct/JR entry into FMAND dominator interior must bail to FZ=0
    bool                  has_no_ind_entry = false;
    uint32_t              vf_use_count[32] = {};
    int8_t                vf_to_vreg[32]   = {};
    std::vector<uint8_t>  mapped_vfs;
    uint32_t              vf_written_mask  = 0u; // Bitmask of VF[1..31] actually written by program
    uint32_t              vf_ro_float_mask = 0u; // Read-only cached VFs read ONLY by FMACs (safe prologue clamp!)
    bool                  acc_written      = false;
    uint32_t              vi_use_count[16] = {};
    int8_t                vi_to_wreg[16]   = {}; // Up to all 15 VI[1..15] pinned in ARM64 GPRs!
    std::vector<uint8_t>  mapped_vis;
    bool                  uses_q               = false;
    bool                  uses_p               = false;
    bool                  uses_clip_reader     = false;
    bool                  writes_clip          = false;
    bool                  uses_mac_status      = false;
    bool                  writes_fsset         = false;
    bool                  needs_sticky_status  = false;
    bool                  needs_underflow_flag = false; // Only true when U/US bit is actually observable!
    uint16_t              fz_livein_no_u_mask  = 0u;    // VI bitmask relying on whole-bank global FMAND proof
    bool                  uses_indirect        = false;
    bool                  uses_jalr            = false;
    bool                  has_exotic           = false;
};

// Fast BFS probe (cold cache miss only): returns true iff start_pc can reach a JR/JALR instruction.
// Lets jr=0 entry points (9/11 COD3 shaders incl. XModel/Particles/HUD!) compile as lean per-entry
// micro-kernels without bank_cache hijacking them, while jr=1 entries still share one bank_cache entry!
static bool entry_reaches_indirect(const VuState& s, uint32_t start_pc_bytes) {
    const uint32_t num_insns = s.micro_size >> 3;
    std::vector<uint8_t> seen(num_insns, 0u);
    std::vector<uint32_t> queue;
    queue.reserve(128);
    const uint32_t start_idx = (start_pc_bytes & s.micro_mask) >> 3;
    seen[start_idx] = 1u;
    queue.push_back(start_idx);

    auto push = [&](uint32_t idx) {
        idx &= (num_insns - 1u);
        if (!seen[idx]) {
            seen[idx] = 1u;
            queue.push_back(idx);
        }
    };

    for (size_t qi = 0; qi < queue.size(); ++qi) {
        const uint32_t idx = queue[qi];
        uint32_t lo = 0u, up = 0u;
        std::memcpy(&lo, s.micro_mem + (idx << 3), 4);
        std::memcpy(&up, s.micro_mem + (idx << 3) + 4u, 4);
        const bool i_bit = (up & 0x80000000u) != 0u;
        const bool e_bit = (up & 0x40000000u) != 0u;
        bool is_br = false;
        if (!i_bit) {
            const uint32_t op7 = lo >> 25;
            if (op7 == 0x24u || op7 == 0x25u) return true; // JR / JALR
            if (op7 == 0x20u || op7 == 0x21u) {
                is_br = true;
                if (!e_bit) {
                    const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                    push(tgt);
                }
            } else if (op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu)) {
                is_br = true;
                if (!e_bit) {
                    const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                    push(tgt);
                    push(idx + 2u);
                }
            }
        }
        if (!e_bit && !is_br) push(idx + 1u);
    }
    return false;
}

static ProgramAnalysis analyze_program(const VuState& s, uint32_t start_pc_bytes) {
    ProgramAnalysis a{};
    const uint32_t num_insns = s.micro_size >> 3;
    a.reachable.assign(num_insns, 0u);
    a.pc_mac_live.assign(num_insns, 0u);
    a.pc_mac_pipe.assign(num_insns, 0u);
    a.pc_clip_pipe.assign(num_insns, 0u);
    a.pc_fmac_stall.assign(num_insns, 0u);
    a.pc_q_live.assign(num_insns, 0u);
    a.pc_p_live.assign(num_insns, 0u);
    a.pc_acc_live_out.assign(num_insns, 0xFu);
    a.pc_i_known.assign(num_insns, 0u);
    a.pc_i_val.assign(num_insns, 0u);
    a.pc_vf_fin_xyz.assign(num_insns, 1u);
    a.pc_vf_fin_w.assign(num_insns, 1u);
    a.pc_acc_fin_xyz.assign(num_insns, 0u);
    a.pc_acc_fin_w.assign(num_insns, 0u);
    a.pc_q_fin.assign(num_insns, 0u);
    a.no_ind_entry.assign(num_insns, 0u);
    for (int i = 0; i < 32; ++i) a.vf_to_vreg[i] = -1;
    for (int i = 0; i < 16; ++i) a.vi_to_wreg[i] = -1;

    uint32_t vf_non_fmac_use_mask = 0u;

    std::vector<uint32_t> queue;
    queue.reserve(256);
    const uint32_t start_idx = (start_pc_bytes & s.micro_mask) >> 3;
    a.reachable[start_idx]   = 1u;
    queue.push_back(start_idx);

    auto mark_pc = [&](uint32_t idx) {
        idx &= (num_insns - 1u);
        if (!a.reachable[idx]) {
            a.reachable[idx] = 1u;
            queue.push_back(idx);
        }
    };

    auto inspect_insn_usage = [&](uint32_t idx, uint32_t w = 1u) {
        idx &= (num_insns - 1u);
        uint32_t lo = 0u, up = 0u;
        std::memcpy(&lo, s.micro_mem + (idx << 3), 4);
        std::memcpy(&up, s.micro_mem + (idx << 3) + 4u, 4);

        const bool i_bit = (up & 0x80000000u) != 0u;
        const uint32_t u_ft   = (up >> 16) & 0x1Fu;
        const uint32_t u_fs   = (up >> 11) & 0x1Fu;
        const uint32_t u_fd   = (up >> 6)  & 0x1Fu;
        const uint32_t u_func = up & 0x3Fu;
        if (u_func < 0x3Cu) {
            if (u_fs) a.vf_use_count[u_fs] += w;
            if (u_ft) a.vf_use_count[u_ft] += w;
            if (u_fd) {
                a.vf_use_count[u_fd] += w;
                a.vf_written_mask |= (1u << u_fd);
            }
            if ((u_func >= 0x10u && u_func <= 0x17u) ||
                u_func == 0x1Du || u_func == 0x1Fu || u_func == 0x2Bu || u_func == 0x2Fu) {
                if (u_fs) vf_non_fmac_use_mask |= (1u << u_fs);
                if (u_ft) vf_non_fmac_use_mask |= (1u << u_ft);
            }
        } else {
            const uint32_t sp2 = (u_fd << 2) | (u_func & 3u);
            if (sp2 != 0x2Fu) {
                if (u_fs) a.vf_use_count[u_fs] += w;
                if (u_ft) a.vf_use_count[u_ft] += w;
                if ((sp2 >= 0x10u && sp2 <= 0x17u) || sp2 == 0x1Du) {
                    if (u_ft) a.vf_written_mask |= (1u << u_ft);
                    if (u_fs) vf_non_fmac_use_mask |= (1u << u_fs);
                } else if (sp2 == 0x1Fu) {
                    a.writes_clip = true;
                    if (u_fs) vf_non_fmac_use_mask |= (1u << u_fs);
                    if (u_ft) vf_non_fmac_use_mask |= (1u << u_ft);
                } else {
                    a.acc_written = true;
                }
            }
        }
        if (!i_bit) {
            const uint32_t op7 = lo >> 25;
            const uint32_t lft = (lo >> 16) & 0x1Fu;
            const uint32_t lfs = (lo >> 11) & 0x1Fu;
            const uint32_t lit = (lo >> 16) & 0xFu;
            const uint32_t lis = (lo >> 11) & 0xFu;
            const uint32_t lid = (lo >> 6)  & 0xFu;
            if (op7 == 0x00u) {
                if (lft) {
                    a.vf_use_count[lft] += w;
                    a.vf_written_mask |= (1u << lft);
                }
                if (lis) a.vi_use_count[lis] += w;
            } else if (op7 == 0x01u) {
                if (lfs) {
                    a.vf_use_count[lfs] += w;
                    vf_non_fmac_use_mask |= (1u << lfs);
                }
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x04u || op7 == 0x05u || op7 == 0x08u || op7 == 0x09u) {
                if (lis) a.vi_use_count[lis] += w;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x11u) { // FCSET
                a.writes_clip = true;
            } else if (op7 == 0x10u || op7 == 0x12u || op7 == 0x13u) {
                a.uses_clip_reader = true;
                a.vi_use_count[1] += w;
            } else if (op7 == 0x1Cu) {
                a.uses_clip_reader = true;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x15u) { // FSSET
                a.writes_fsset = true;
            } else if (op7 == 0x14u || op7 == 0x17u) { // FSEQ / FSOR (read full 12-bit STATUS incl sticky + U/US!)
                a.uses_mac_status      = true;
                a.needs_sticky_status  = true;
                a.needs_underflow_flag = true;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x16u) { // FSAND it, imm12
                const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                a.uses_mac_status = true;
                // Only bits 6..9 (ZS/SS/US/OS = 0x3C0) are FMAC sticky bits; I/D/IS/DS (0xC30) are written by FDIV!
                if (imm12 & 0x3C0u) a.needs_sticky_status = true;
                // Only bit 2 (U) and bit 8 (US) require hardware FZ=0 subnormal underflow detection!
                if (imm12 & 0x104u) a.needs_underflow_flag = true;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x18u || op7 == 0x1Bu) { // FMEQ / FMOR (read full 16-bit MAC incl U[11:8]!)
                a.uses_mac_status      = true;
                a.needs_underflow_flag = true;
                if (lis) a.vi_use_count[lis] += w;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x1Au) { // FMAND it, is (underflow check refined below via sound local def-use!)
                a.uses_mac_status = true;
                if (lis) a.vi_use_count[lis] += w;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x21u) {
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x24u) {
                if (lis) a.vi_use_count[lis] += w;
            } else if (op7 == 0x25u) {
                a.uses_jalr = true;
                if (lis) a.vi_use_count[lis] += w;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 == 0x28u || op7 == 0x29u) {
                if (lis) a.vi_use_count[lis] += w;
                if (lit) a.vi_use_count[lit] += w;
            } else if (op7 >= 0x2Cu && op7 <= 0x2Fu) {
                if (lis) a.vi_use_count[lis] += w;
            } else if (op7 == 0x40u) {
                const uint32_t lfunc = lo & 0x3Fu;
                if (lfunc < 0x3Cu) {
                    if (lfunc == 0x30u || lfunc == 0x31u || lfunc == 0x34u || lfunc == 0x35u) {
                        if (lis) a.vi_use_count[lis] += w;
                        if (lit) a.vi_use_count[lit] += w;
                        if (lid) a.vi_use_count[lid] += w;
                    } else if (lfunc == 0x32u) {
                        if (lis) a.vi_use_count[lis] += w;
                        if (lit) a.vi_use_count[lit] += w;
                    }
                } else {
                    const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                    if (sp2 == 0x30u || sp2 == 0x31u) {
                        if (lfs) { a.vf_use_count[lfs] += w; vf_non_fmac_use_mask |= (1u << lfs); }
                        if (lft) {
                            a.vf_use_count[lft] += w;
                            a.vf_written_mask |= (1u << lft);
                        }
                    } else if (sp2 == 0x34u || sp2 == 0x36u) {
                        if (lft) {
                            a.vf_use_count[lft] += w;
                            a.vf_written_mask |= (1u << lft);
                        }
                        if (lis) a.vi_use_count[lis] += 2u * w;
                    } else if (sp2 == 0x35u || sp2 == 0x37u) {
                        if (lfs) { a.vf_use_count[lfs] += w; vf_non_fmac_use_mask |= (1u << lfs); }
                        if (lit) a.vi_use_count[lit] += 2u * w;
                    } else if (sp2 == 0x3Du) {
                        if (lft) {
                            a.vf_use_count[lft] += w;
                            a.vf_written_mask |= (1u << lft);
                        }
                        if (lis) a.vi_use_count[lis] += w;
                    } else if (sp2 == 0x40u || sp2 == 0x41u || sp2 == 0x64u) {
                        if (lft) {
                            a.vf_use_count[lft] += w;
                            a.vf_written_mask |= (1u << lft);
                        }
                    } else if (sp2 == 0x3Cu) {
                        if (lfs) { a.vf_use_count[lfs] += w; vf_non_fmac_use_mask |= (1u << lfs); }
                        if (lit) a.vi_use_count[lit] += w;
                    } else if (sp2 == 0x3Eu || sp2 == 0x3Fu) {
                        if (lis) a.vi_use_count[lis] += w;
                        if (lit) a.vi_use_count[lit] += w;
                    } else if (sp2 == 0x68u || sp2 == 0x69u) {
                        if (lit) a.vi_use_count[lit] += w;
                    } else if (sp2 == 0x6Cu) {
                        if (lis) a.vi_use_count[lis] += w;
                    } else if (sp2 == 0x42u || sp2 == 0x43u) {
                        if (lfs) { a.vf_use_count[lfs] += w; vf_non_fmac_use_mask |= (1u << lfs); }
                    } else if (sp2 >= 0x38u && sp2 <= 0x3Bu) {
                        a.uses_q = true;
                        if (lfs) { a.vf_use_count[lfs] += w; vf_non_fmac_use_mask |= (1u << lfs); }
                        if (lft) { a.vf_use_count[lft] += w; vf_non_fmac_use_mask |= (1u << lft); }
                    } else if (sp2 >= 0x70u && sp2 <= 0x7Eu) {
                        a.uses_p = true;
                        if (lfs) { a.vf_use_count[lfs] += w; vf_non_fmac_use_mask |= (1u << lfs); }
                    }
                }
            }
        }
    };

    auto check_exotic_branch = [&](uint32_t idx) {
        const uint32_t d_idx = (idx + 1u) & (num_insns - 1u);
        uint32_t d_lo = 0u, d_up = 0u;
        std::memcpy(&d_lo, s.micro_mem + (d_idx << 3), 4);
        std::memcpy(&d_up, s.micro_mem + (d_idx << 3) + 4u, 4);
        if (is_branch_lower(d_up, d_lo) || (d_up & 0x40000000u)) {
            a.has_exotic = true;
        }
    };

    for (size_t qi = 0; qi < queue.size(); ++qi) {
        const uint32_t idx = queue[qi];
        uint32_t lo = 0u, up = 0u;
        std::memcpy(&lo, s.micro_mem + (idx << 3), 4);
        std::memcpy(&up, s.micro_mem + (idx << 3) + 4u, 4);

        const bool i_bit = (up & 0x80000000u) != 0u;
        const bool e_bit = (up & 0x40000000u) != 0u;

        inspect_insn_usage(idx);

        bool is_branch = false;
        if (!i_bit) {
            const uint32_t op7 = lo >> 25;
            switch (op7) {
                case 0x20u: case 0x21u: { // B / BAL
                    is_branch = true;
                    const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                    inspect_insn_usage(idx + 1u);
                    if (!e_bit) mark_pc(tgt);
                    break;
                }
                case 0x24u: case 0x25u: { // JR / JALR
                    is_branch       = true;
                    a.uses_indirect = true;
                    if (op7 == 0x25u) a.uses_jalr = true;
                    inspect_insn_usage(idx + 1u);
                    break;
                }
                case 0x28u: case 0x29u:
                case 0x2Cu: case 0x2Du: case 0x2Eu: case 0x2Fu: { // Conditional branches
                    is_branch = true;
                    const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                    inspect_insn_usage(idx + 1u);
                    if (!e_bit) {
                        mark_pc(tgt);
                        mark_pc(idx + 2u);
                    }
                    break;
                }
                default: break;
            }
        }

        if (is_branch) check_exotic_branch(idx);

        if (e_bit) {
            inspect_insn_usage(idx + 1u);
        } else if (!is_branch) {
            mark_pc(idx + 1u);
        }
    }

    if (a.uses_indirect) {
        uint32_t last_nonzero = start_idx;
        for (uint32_t i = 0; i < num_insns; ++i) {
            uint64_t w = 0;
            std::memcpy(&w, s.micro_mem + (i << 3), 8);
            if (w != 0ULL) last_nonzero = i;
        }
        const uint32_t lim = std::min<uint32_t>(num_insns, std::max<uint32_t>(last_nonzero + 2u, start_idx + 1u));
        for (uint32_t i = 0; i < lim; ++i) {
            if (!a.reachable[i]) {
                a.reachable[i] = 1u;
                inspect_insn_usage(i);
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                if (is_branch_lower(up, lo)) check_exotic_branch(i);
            }
        }
    }

    // ------------------------------------------------------------------------
    // Loop-Weighted VF/VI Usage Boost (16x per tight backward loop depth) +
    // Sound Loop-Interior Basic-Block Guard for uses_indirect (jmptbl=1) Banks:
    //   - Ensures inner-loop matrix/vertex VFs NEVER spill to memory.
    //   - Marks strictly loop-interior non-BB-head instructions in `no_ind_entry`
    //     (guarded by jump_table[i] = fz_bail_addr) so `pc_cycle_add_` coalescing,
    //     `pc_i_known`, and `pc_vf_fin` run at full strength inside COD3's hot
    //     whole-bank loops (PROG#00..#08 = 75% of VU1 cycles) with 100% soundness!
    // ------------------------------------------------------------------------
    std::vector<uint8_t> loop_depth(num_insns, 0u);
    {
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (!a.reachable[i]) continue;
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            if ((up & 0x80000000u) != 0u) continue;
            const uint32_t op7 = lo >> 25;
            if (op7 == 0x20u || op7 == 0x21u || op7 == 0x28u || op7 == 0x29u ||
                (op7 >= 0x2Cu && op7 <= 0x2Fu)) {
                const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                if (tgt <= i && (i - tgt) <= 128u) {
                    const uint32_t hi = std::min<uint32_t>(num_insns - 1u, i + 1u);
                    for (uint32_t k = tgt; k <= hi; ++k) {
                        if (loop_depth[k] < 4u) loop_depth[k]++;
                    }
                }
            }
        }
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (loop_depth[i] > 0u) {
                inspect_insn_usage(i, 16u * static_cast<uint32_t>(loop_depth[i]));
            }
        }
    }

    if (a.uses_indirect) {
        std::vector<uint8_t> is_bb_head(num_insns, 0u);
        std::vector<uint8_t> is_ctrl(num_insns, 0u);
        is_bb_head[0u] = 1u;
        is_bb_head[start_idx] = 1u;
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (!a.reachable[i]) continue;
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            const bool i_bit = (up & 0x80000000u) != 0u;
            const bool e_bit = (up & 0x40000000u) != 0u;
            const uint32_t op7 = i_bit ? 0xFFu : (lo >> 25);
            const bool is_br = (op7 == 0x20u || op7 == 0x21u || op7 == 0x24u || op7 == 0x25u ||
                                op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu));
            if (e_bit || is_br) {
                is_ctrl[i] = 1u;
                is_bb_head[(i + 1u) & (num_insns - 1u)] = 1u;
                is_bb_head[(i + 2u) & (num_insns - 1u)] = 1u;
                if (!e_bit && is_br && op7 != 0x24u && op7 != 0x25u) {
                    const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                    is_bb_head[tgt] = 1u;
                }
            } else if (!i_bit && op7 == 0x08u && ((lo >> 11) & 0xFu) == 0u) {
                // IADDIU viR, vi0, imm15: conservative indirect-jump table target!
                const uint32_t imm15 = (((lo >> 21) & 0xFu) << 11) | (lo & 0x7FFu);
                if (imm15 < num_insns) is_bb_head[imm15] = 1u;
            }
        }
        for (uint32_t i = 1u; i < num_insns; ++i) {
            if (loop_depth[i] > 0u && a.reachable[i] && !is_bb_head[i] && !is_ctrl[i] && !is_ctrl[i - 1u]) {
                a.no_ind_entry[i]  = 1u;
                a.has_no_ind_entry = true;
            }
        }
    }

    // ------------------------------------------------------------------------
    // Cycle-Level CFG (shared by MAC/STATUS, CLIP, Q/P, ACC dead-lane, I-const & Finite dataflow!)
    // ------------------------------------------------------------------------
    std::vector<uint8_t> is_ind_delay(num_insns, 0u);
    std::vector<uint8_t> is_ebit_delay(num_insns, 0u);
    bool has_ind_delay = false;
    std::vector<std::vector<uint32_t>> succs(num_insns);
    {
        std::vector<uint32_t> bal_returns;
        uint32_t bal_link_mask = 0u;
        auto add_edge = [&](uint32_t from, uint32_t to) {
            from &= (num_insns - 1u);
            to   &= (num_insns - 1u);
            succs[from].push_back(to);
        };

        for (uint32_t i = 0; i < num_insns; ++i) {
            if (!a.reachable[i]) continue;
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            if ((up & 0x80000000u) == 0u && ((lo >> 25) == 0x21u || (lo >> 25) == 0x25u)) {
                bal_returns.push_back((i + 2u) & (num_insns - 1u));
                bal_link_mask |= (1u << ((lo >> 16) & 0x1Fu));
            }
        }

        // Build cycle-level CFG (marking delay slots of JALR or unmatched JR for sound union-all edges!)
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (!a.reachable[i]) continue;
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            const bool i_bit = (up & 0x80000000u) != 0u;
            const bool e_bit = (up & 0x40000000u) != 0u;
            const uint32_t next  = (i + 1u) & (num_insns - 1u);
            const uint32_t after = (i + 2u) & (num_insns - 1u);
            const uint32_t op7   = i_bit ? 0xFFu : (lo >> 25);

            add_edge(i, next);
            if (e_bit) {
                is_ebit_delay[next] = 1u;
                continue;
            }

            if (op7 == 0x20u || op7 == 0x21u) { // B / BAL -> delay slot goes to tgt
                const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                add_edge(next, tgt);
            } else if (op7 == 0x24u || op7 == 0x25u) { // JR / JALR
                const uint32_t jr_reg = (lo >> 11) & 0x1Fu;
                if (op7 == 0x25u || bal_returns.empty() || ((bal_link_mask >> jr_reg) & 1u) == 0u) {
                    is_ind_delay[next] = 1u;
                    has_ind_delay      = true;
                } else {
                    for (uint32_t ret : bal_returns) add_edge(next, ret);
                }
            } else if (op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu)) {
                const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                add_edge(next, tgt);
                add_edge(next, after);
            }
        }
    }

    if (a.uses_mac_status || a.uses_clip_reader) {

        // 0) Sound FMAND underflow refinement: prove every FMAND it, is masks ONLY non-U bits!
        //    Works BOTH via straight-line local def-use AND CFG-independent global bank proof
        //    (sound even under arbitrary JR/JALR indirect jump tables — keeps FZ=1!).
        if (a.uses_mac_status && !a.needs_underflow_flag) {
            // Returns 0 if insn does NOT write mask_vi, 1 if it writes a safe no-U immediate, 2 if unsafe write.
            auto classify_vi_write = [](uint32_t plo, uint32_t pup, uint32_t mask_vi) -> int {
                if ((pup & 0x80000000u) != 0u) return 0; // I-bit: no lower VI write
                const uint32_t pop7 = plo >> 25;
                const uint32_t pit  = (plo >> 16) & 0xFu;
                const uint32_t pis  = (plo >> 11) & 0xFu;
                const uint32_t pid  = (plo >> 6)  & 0xFu;
                if (pop7 == 0x08u && pit == mask_vi) { // IADDIU
                    if (pis == 0u) {
                        const uint32_t imm15 = (((plo >> 21) & 0xFu) << 11) | (plo & 0x7FFu);
                        return ((imm15 & 0x0F00u) == 0u) ? 1 : 2;
                    }
                    return 2;
                }
                if (pop7 == 0x40u && (plo & 0x3Fu) == 0x32u && pit == mask_vi) { // IADDI
                    if (pis == 0u) {
                        return (sign_ext5(plo >> 6) >= 0) ? 1 : 2;
                    }
                    return 2;
                }
                if (pop7 == 0x04u || pop7 == 0x09u ||
                    pop7 == 0x14u || pop7 == 0x16u || pop7 == 0x17u ||
                    pop7 == 0x18u || pop7 == 0x1Au || pop7 == 0x1Bu ||
                    pop7 == 0x1Cu || pop7 == 0x21u || pop7 == 0x25u) {
                    return (pit == mask_vi) ? 2 : 0;
                }
                if (pop7 == 0x10u || pop7 == 0x12u || pop7 == 0x13u) {
                    return (mask_vi == 1u) ? 2 : 0;
                }
                if (pop7 == 0x40u) {
                    const uint32_t pfunc = plo & 0x3Fu;
                    if (pfunc < 0x3Cu) {
                        if (pfunc == 0x30u || pfunc == 0x31u || pfunc == 0x34u || pfunc == 0x35u) {
                            return (pid == mask_vi) ? 2 : 0;
                        }
                        return 0;
                    }
                    const uint32_t psp2 = (((plo >> 6) & 0x1Fu) << 2) | (pfunc & 3u);
                    if (psp2 == 0x34u || psp2 == 0x36u) return (pis == mask_vi) ? 2 : 0;
                    if (psp2 == 0x35u || psp2 == 0x37u || psp2 == 0x3Cu ||
                        psp2 == 0x3Eu || psp2 == 0x68u || psp2 == 0x69u) {
                        return (pit == mask_vi) ? 2 : 0;
                    }
                }
                return 0;
            };

            // Mark all reachable insns PLUS delay slots of reachable branches/E-bits for exhaustive global scan
            std::vector<uint8_t> in_prog(num_insns, 0u);
            std::vector<uint8_t> is_join(num_insns, 0u);
            is_join[start_idx] = 1u;
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (a.reachable[i]) {
                    in_prog[i] = 1u;
                    uint32_t ilo = 0u, iup = 0u;
                    std::memcpy(&ilo, s.micro_mem + (i << 3), 4);
                    std::memcpy(&iup, s.micro_mem + (i << 3) + 4u, 4);
                    if ((iup & 0x40000000u) != 0u || is_branch_lower(iup, ilo)) {
                        in_prog[(i + 1u) & (num_insns - 1u)] = 1u;
                    }
                }
                for (uint32_t sc : succs[i]) {
                    if (sc != ((i + 1u) & (num_insns - 1u))) is_join[sc] = 1u;
                }
            }

            // Pre-classify each VI[1..15] globally: 1 iff >=1 safe imm write and 0 unsafe writes!
            // When uses_indirect is true (bank_cache reused across arbitrary entry PCs), scan ALL
            // 0 .. num_insns - 1 for whole-bank soundness regardless of entry PC!
            uint8_t vi_global_no_u[16] = {};
            for (uint32_t r = 1u; r < 16u; ++r) {
                uint32_t safe_cnt = 0u, unsafe_cnt = 0u;
                for (uint32_t k = 0; k < num_insns; ++k) {
                    if (!a.uses_indirect && !in_prog[k]) continue;
                    uint32_t klo = 0u, kup = 0u;
                    std::memcpy(&klo, s.micro_mem + (k << 3), 4);
                    std::memcpy(&kup, s.micro_mem + (k << 3) + 4u, 4);
                    const int cls = classify_vi_write(klo, kup, r);
                    if (cls == 1) safe_cnt++;
                    else if (cls == 2) { unsafe_cnt++; break; }
                }
                if (safe_cnt > 0u && unsafe_cnt == 0u) vi_global_no_u[r] = 1u;
            }

            uint16_t global_livein_mask = 0u;
            for (uint32_t i = 0; i < num_insns && !a.needs_underflow_flag; ++i) {
                if (!a.uses_indirect && !in_prog[i]) continue;
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                if ((up & 0x80000000u) != 0u || (lo >> 25) != 0x1Au) continue;
                const uint32_t mask_vi = (lo >> 11) & 0xFu;
                if (mask_vi == 0u) continue; // FMAND it, vi0 -> mask == 0 (never tests U)

                // 1) Local straight-line dominator walk: works even with indirect jump tables
                //    (JR/JALR) by marking `(dom_idx .. i]` in `no_ind_entry` so any direct/JR entry
                //    into the dominator window interior bails safely to FZ=0 interpreter!
                bool proven_no_u = false;
                uint32_t dom_idx = i;
                uint32_t cur = i;
                for (uint32_t steps = 0; steps < 8u; ++steps) {
                    if (is_join[cur] || cur == 0u) break;
                    const uint32_t prev = cur - 1u;
                    uint32_t plo = 0u, pup = 0u;
                    std::memcpy(&plo, s.micro_mem + (prev << 3), 4);
                    std::memcpy(&pup, s.micro_mem + (prev << 3) + 4u, 4);
                    if ((pup & 0x40000000u) != 0u || is_branch_lower(pup, plo)) break;
                    const int cls = classify_vi_write(plo, pup, mask_vi);
                    if (cls == 1) {
                        proven_no_u = true;
                        dom_idx     = prev;
                        break;
                    }
                    if (cls == 2) break;
                    cur = prev;
                }
                if (proven_no_u) {
                    if (a.uses_indirect) {
                        for (uint32_t k = dom_idx + 1u; k <= i; ++k) {
                            a.no_ind_entry[k]  = 1u;
                            a.has_no_ind_entry = true;
                        }
                    }
                } else if (vi_global_no_u[mask_vi] != 0u) {
                    // 2) Fall back to whole-bank proof guarded by entry live-in (s.vi[mask_vi] & 0x0F00) == 0!
                    proven_no_u = true;
                    global_livein_mask |= static_cast<uint16_t>(1u << mask_vi);
                }
                if (!proven_no_u) {
                    a.needs_underflow_flag = true;
                }
            }
            if (a.needs_underflow_flag) {
                a.fz_livein_no_u_mask = 0u;
                // Preserve loop-interior no_ind_entry guards while clearing FMAND dominator guards only
                // (re-marking loop-interior is unnecessary since no_ind_entry stays sound regardless of FZ!).
            } else {
                a.fz_livein_no_u_mask = global_livein_mask;
            }
        }

        // 1) MAC / STATUS exact 4-stage backward dataflow (sound across ALL JR/JALR!)
        if (a.uses_mac_status) {
            std::vector<uint8_t> in_m(num_insns, 0u);
            std::vector<uint8_t> out_m(num_insns, 0u);
            std::vector<uint8_t> read_m(num_insns, 0u);
            for (uint32_t i = 0; i < num_insns; ++i) {
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                if ((up & 0x80000000u) == 0u) {
                    const uint32_t op7 = lo >> 25;
                    if (op7 == 0x14u || op7 == 0x16u || op7 == 0x17u ||
                        op7 == 0x18u || op7 == 0x1Au || op7 == 0x1Bu) {
                        read_m[i] = 1u;
                    }
                }
            }
            bool changed = true;
            while (changed) {
                changed = false;
                uint8_t union_all_in = 0u;
                if (has_ind_delay) {
                    for (uint32_t k = 0; k < num_insns; ++k) {
                        if (a.reachable[k]) union_all_in |= in_m[k];
                    }
                }
                for (int ii = static_cast<int>(num_insns) - 1; ii >= 0; --ii) {
                    const uint32_t i = static_cast<uint32_t>(ii);
                    uint32_t up = 0u;
                    std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);

                    uint8_t out = is_ind_delay[i] ? union_all_in : 0u;
                    for (uint32_t sc : succs[i]) out |= in_m[sc];
                    out_m[i] = out;

                    uint8_t in = read_m[i] ? 0x1u : 0u;
                    if (out & 0x1u) in |= 0x2u;
                    if (out & 0x2u) in |= 0x4u;
                    if (out & 0x4u) in |= 0x8u;
                    if (out & 0x8u) {
                        if (is_fmac_upper(up)) {
                            a.pc_mac_live[i] = 1u; // Overwrites pipe[0] -> kills bit 3 backward!
                        } else {
                            in |= 0x8u; // Non-FMAC passes pipe[0] unchanged
                        }
                    }

                    if (in != in_m[i]) {
                        in_m[i] = in;
                        changed = true;
                    }
                }
            }
            // Wave 3: Do NOT promote all FMACs to full pc_mac_live when needs_sticky_status is set!
            // Instructions with pc_mac_live[i] == 0 use the 0-ADDV fmac_sticky fastpath, reduced into
            // status_pipe[0] right before pc_mac_pipe shifts and on epilogue (100% bit-exact!).
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (read_m[i] || ((out_m[i] & 0x07u) != 0u)) {
                    a.pc_mac_pipe[i] = 1u;
                }
            }
        }

        // 2) CLIP 4-cycle shift pipe exact backward dataflow (sound across ALL JR/JALR!)
        if (a.uses_clip_reader) {
            std::vector<uint8_t> in_c(num_insns, 0u);
            std::vector<uint8_t> out_c(num_insns, 0u);
            std::vector<uint8_t> read_c(num_insns, 0u);
            for (uint32_t i = 0; i < num_insns; ++i) {
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                if ((up & 0x80000000u) == 0u) {
                    const uint32_t op7 = lo >> 25;
                    if (op7 == 0x10u || op7 == 0x12u || op7 == 0x13u || op7 == 0x1Cu) {
                        read_c[i] = 1u;
                    }
                }
            }
            bool changed = true;
            while (changed) {
                changed = false;
                uint8_t union_all_in = 0u;
                if (has_ind_delay) {
                    for (uint32_t k = 0; k < num_insns; ++k) {
                        if (a.reachable[k]) union_all_in |= in_c[k];
                    }
                }
                for (int ii = static_cast<int>(num_insns) - 1; ii >= 0; --ii) {
                    const uint32_t i = static_cast<uint32_t>(ii);
                    uint32_t lo = 0u, up = 0u;
                    std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                    std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);

                    uint8_t out = is_ind_delay[i] ? union_all_in : 0u;
                    for (uint32_t sc : succs[i]) out |= in_c[sc];
                    out_c[i] = out;

                    uint8_t in = read_c[i] ? 0x1u : 0u;
                    const bool i_bit = (up & 0x80000000u) != 0u;
                    const uint32_t op7 = i_bit ? 0xFFu : (lo >> 25);
                    if (op7 != 0x11u) { // FCSET kills all prior clip_pipe stages!
                        if (out & 0x1u) in |= 0x2u;
                        if (out & 0x2u) in |= 0x4u;
                        if (out & 0x4u) in |= 0x8u;
                        if (out & 0x8u) in |= 0x8u; // CLIP shifts into clip_pipe[0] (preserves prior bits!)
                    }
                    if (in != in_c[i]) {
                        in_c[i] = in;
                        changed = true;
                    }
                }
            }
            // shift_clip NEVER touches clip_pipe[0], so shifting is ONLY required on the
            // 4-cycle window feeding a CLIP reader!
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (read_c[i] || ((out_c[i] & 0x07u) != 0u)) {
                    a.pc_clip_pipe[i] = 1u;
                }
            }
        }
    }

    // 3) Exact PS2 VU FMAC 4-cycle RAW stall analysis for FDIV (Q) / EFU (P) advancement
    //    (e.g. COD3 VU1 0x07B8..0x07E0 ITOF0 vf17 -> 2-cycle stall on MULx vf22, vf17 -> DIV ready at T+7!)
    if (a.uses_q || a.uses_p) {
        std::vector<std::vector<uint32_t>> preds(num_insns);
        std::vector<uint8_t> in_prog_f(num_insns, 0u);
        // Mark delay slots of E-bit and unconditional jumps (B/BAL/JR/JALR): they NEVER fall through!
        std::vector<uint8_t> no_fallthrough_delay(num_insns, 0u);
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (!a.reachable[i]) continue;
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            const bool i_bit = (up & 0x80000000u) != 0u;
            const bool e_bit = (up & 0x40000000u) != 0u;
            const uint32_t op7 = i_bit ? 0xFFu : (lo >> 25);
            const bool is_uncond_br = (op7 == 0x20u || op7 == 0x21u || op7 == 0x24u || op7 == 0x25u);
            if (e_bit || is_uncond_br) {
                no_fallthrough_delay[(i + 1u) & (num_insns - 1u)] = 1u;
            }
        }
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (!a.reachable[i]) continue;
            in_prog_f[i] = 1u;
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            const uint32_t next  = (i + 1u) & (num_insns - 1u);
            const uint32_t after = (i + 2u) & (num_insns - 1u);
            const bool i_bit = (up & 0x80000000u) != 0u;
            const bool e_bit = (up & 0x40000000u) != 0u;
            auto add_p = [&](uint32_t from, uint32_t to) {
                auto& pv = preds[to];
                if (std::find(pv.begin(), pv.end(), from) == pv.end()) pv.push_back(from);
            };
            if (e_bit) {
                in_prog_f[next] = 1u;
                add_p(i, next);
                continue;
            }
            const uint32_t op7 = i_bit ? 0xFFu : (lo >> 25);
            if (!is_branch_lower(up, lo)) {
                if (!no_fallthrough_delay[i]) add_p(i, next);
                continue;
            }
            in_prog_f[next] = 1u;
            add_p(i, next);
            if (op7 == 0x20u || op7 == 0x21u) {
                const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                add_p(next, tgt);
            } else if (op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu)) {
                const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns - 1u);
                add_p(next, tgt);
                add_p(next, after);
            }
        }
        std::vector<VuFmacPipe3> out_pipe(num_insns);
        std::vector<uint8_t>     computed(num_insns, 0u);
        for (int pass = 0; pass < 4; ++pass) {
            bool any_changed = false;
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (!in_prog_f[i]) continue;
                VuFmacPipe3 pipe{};
                if (i != start_idx && preds[i].size() == 1u && computed[preds[i][0]]) {
                    pipe = out_pipe[preds[i][0]];
                } else if (i != start_idx && preds[i].size() > 1u) {
                    bool first = true;
                    for (uint32_t pr : preds[i]) {
                        if (!computed[pr]) { pipe.reset(); first = false; break; }
                        if (first) {
                            pipe = out_pipe[pr];
                            first = false;
                        } else {
                            for (int k = 0; k < 3; ++k) {
                                if (pipe.dst[k] != out_pipe[pr].dst[k]) {
                                    pipe.dst[k] = 0u; pipe.mask[k] = 0u;
                                } else {
                                    pipe.mask[k] &= out_pipe[pr].mask[k];
                                    if (pipe.mask[k] == 0u) pipe.dst[k] = 0u;
                                }
                            }
                        }
                    }
                }
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                const uint8_t st = static_cast<uint8_t>(pipe.step(up, lo));
                if (!computed[i] || a.pc_fmac_stall[i] != st ||
                    std::memcmp(&out_pipe[i], &pipe, sizeof(pipe)) != 0) {
                    a.pc_fmac_stall[i] = st;
                    out_pipe[i]        = pipe;
                    computed[i]        = 1u;
                    any_changed        = true;
                }
            }
            if (!any_changed) break;
        }
    }

    // 4) Forward CFG max_q_delay (0..13) dataflow: prunes ~94.4% of dead REG_QDELAY checks!
    //    (Entry guard in run_micro() handles synthetic s.q_delay > 0 on entry!)
    if (a.uses_q) {
        std::vector<uint8_t> q_in(num_insns, 0u);
        std::vector<uint8_t> fdiv_lat(num_insns, 0u); // 7=DIV/SQRT, 13=RSQRT, 255=WAITQ
        for (uint32_t i = 0; i < num_insns; ++i) {
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            if ((up & 0x80000000u) == 0u && (lo >> 25) == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
                const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                if (sp2 == 0x38u || sp2 == 0x39u) fdiv_lat[i] = 7u;
                else if (sp2 == 0x3Au)            fdiv_lat[i] = 13u;
                else if (sp2 == 0x3Bu)            fdiv_lat[i] = 255u;
            }
        }
        bool changed = true;
        while (changed) {
            changed = false;
            for (uint32_t i = 0; i < num_insns; ++i) {
                const uint8_t lat = fdiv_lat[i];
                const uint8_t qi  = q_in[i];
                uint8_t q_out = 0u;
                if (lat == 7u || lat == 13u) {
                    q_out = lat;
                } else if (lat == 255u) {
                    q_out = 0u;
                } else if (qi > 0u) {
                    const uint8_t step = static_cast<uint8_t>(1u + a.pc_fmac_stall[i]);
                    q_out = (qi > step) ? static_cast<uint8_t>(qi - step) : 0u;
                }
                if (q_out == 0u) continue;
                for (uint32_t sc : succs[i]) {
                    if (q_out > q_in[sc]) {
                        q_in[sc] = q_out;
                        changed  = true;
                    }
                }
                if (is_ind_delay[i]) {
                    for (uint32_t k = 0; k < num_insns; ++k) {
                        if (a.reachable[k] && q_out > q_in[k]) {
                            q_in[k] = q_out;
                            changed = true;
                        }
                    }
                }
            }
        }
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (q_in[i] > 0u) a.pc_q_live[i] = 1u;
        }
    }

    // 4b) Forward CFG max_p_delay (0..54) dataflow: prunes dead REG_PDELAY checks when EFU is used!
    if (a.uses_p) {
        std::vector<uint8_t> p_in(num_insns, 0u);
        std::vector<uint8_t> efu_lat(num_insns, 0u); // 11..54=EFU, 255=WAITP
        for (uint32_t i = 0; i < num_insns; ++i) {
            uint32_t lo = 0u, up = 0u;
            std::memcpy(&lo, s.micro_mem + (i << 3), 4);
            std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
            if ((up & 0x80000000u) == 0u && (lo >> 25) == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
                const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                if (sp2 == 0x7Bu) efu_lat[i] = 255u;
                else if (sp2 >= 0x70u && sp2 <= 0x7Eu) efu_lat[i] = 54u;
            }
        }
        bool changed = true;
        while (changed) {
            changed = false;
            for (uint32_t i = 0; i < num_insns; ++i) {
                const uint8_t lat = efu_lat[i];
                const uint8_t pi  = p_in[i];
                uint8_t p_out = 0u;
                if (lat > 0u && lat != 255u) {
                    p_out = lat;
                } else if (lat == 255u) {
                    p_out = 0u;
                } else if (pi > 0u) {
                    const uint8_t step = static_cast<uint8_t>(1u + a.pc_fmac_stall[i]);
                    p_out = (pi > step) ? static_cast<uint8_t>(pi - step) : 0u;
                }
                if (p_out == 0u) continue;
                for (uint32_t sc : succs[i]) {
                    if (p_out > p_in[sc]) { p_in[sc] = p_out; changed = true; }
                }
                if (is_ind_delay[i]) {
                    for (uint32_t k = 0; k < num_insns; ++k) {
                        if (a.reachable[k] && p_out > p_in[k]) { p_in[k] = p_out; changed = true; }
                    }
                }
            }
        }
        for (uint32_t i = 0; i < num_insns; ++i) {
            if (p_in[i] > 0u) a.pc_p_live[i] = 1u;
        }
    }

    // 5) 4-bit Backward ACC Lane-Liveness: eliminates partial-mask LDR+BIT on .xyz MULAx/MADDAy when ACC.w is dead!
    if (a.acc_written) {
        std::vector<uint8_t> in_acc(num_insns, 0u);
        std::vector<uint8_t> out_acc(num_insns, 0u);
        auto classify_acc_rw = [](uint32_t up, uint8_t& rmask, uint8_t& wmask) noexcept {
            rmask = 0u; wmask = 0u;
            const uint32_t d  = (up >> 21) & 0xFu;
            const uint32_t fn = up & 0x3Fu;
            if (fn < 0x3Cu) {
                if ((fn >= 0x08u && fn <= 0x0Fu) || fn == 0x21u || fn == 0x23u ||
                    fn == 0x25u || fn == 0x27u || fn == 0x29u || fn == 0x2Du) {
                    rmask = static_cast<uint8_t>(d);
                } else if (fn == 0x2Eu) { // OPMSUB reads ACC.xyz
                    rmask = 0xEu;
                }
            } else {
                const uint32_t sp2 = (((up >> 6) & 0x1Fu) << 2) | (fn & 3u);
                if (sp2 <= 0x07u || (sp2 >= 0x18u && sp2 <= 0x1Cu) || sp2 == 0x1Eu ||
                    sp2 == 0x20u || sp2 == 0x22u || sp2 == 0x24u || sp2 == 0x26u ||
                    sp2 == 0x28u || sp2 == 0x2Au || sp2 == 0x2Cu) {
                    wmask = static_cast<uint8_t>(d); // ADDA/SUBA/MULA overwrite ACC[d]
                } else if ((sp2 >= 0x08u && sp2 <= 0x0Fu) || sp2 == 0x21u || sp2 == 0x23u ||
                           sp2 == 0x25u || sp2 == 0x27u || sp2 == 0x29u || sp2 == 0x2Du) {
                    rmask = static_cast<uint8_t>(d);
                    wmask = static_cast<uint8_t>(d); // MADDA/MSUBA read+write ACC[d]
                } else if (sp2 == 0x2Eu) { // OPMULA overwrites ACC.xyz
                    wmask = 0xEu;
                }
            }
        };
        bool changed = true;
        while (changed) {
            changed = false;
            for (int ii = static_cast<int>(num_insns) - 1; ii >= 0; --ii) {
                const uint32_t i = static_cast<uint32_t>(ii);
                uint32_t up = 0u;
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                uint8_t out = (is_ebit_delay[i] || is_ind_delay[i] || succs[i].empty()) ? 0xFu : 0u;
                for (uint32_t sc : succs[i]) out |= in_acc[sc];
                out_acc[i] = out;
                uint8_t rm = 0u, wm = 0u;
                classify_acc_rw(up, rm, wm);
                const uint8_t in = static_cast<uint8_t>(rm | (out & ~wm));
                if (in != in_acc[i]) {
                    in_acc[i] = in;
                    changed   = true;
                }
            }
        }
        a.pc_acc_live_out = std::move(out_acc);
    }

    // 6) Straight-line compile-time VuState::i constant propagation (BOTH jr=0 AND jr=1 loop interiors!):
    //    Eliminates VuState::i loads & unlocks 1-insn SMAX/SMIN on MINIi/MAXi with non-negative I!
    {
        std::vector<uint8_t> pred_cnt(num_insns, 0u);
        pred_cnt[start_idx] = 2u; // Entry PC may inherit caller VuState::i
        for (uint32_t i = 0; i < num_insns; ++i) {
            for (uint32_t sc : succs[i]) {
                if (pred_cnt[sc] < 2u) pred_cnt[sc]++;
            }
        }
        bool changed = true;
        while (changed) {
            changed = false;
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (!a.reachable[i]) continue;
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);
                const bool has_out_i = ((up & 0x80000000u) != 0u) || (a.pc_i_known[i] != 0u);
                if (!has_out_i) continue;
                const uint32_t out_val = ((up & 0x80000000u) != 0u) ? lo : a.pc_i_val[i];
                for (uint32_t sc : succs[i]) {
                    const bool sc_safe = (!a.uses_indirect) || (a.no_ind_entry[sc] != 0u);
                    if (sc_safe && pred_cnt[sc] == 1u && (!a.pc_i_known[sc] || a.pc_i_val[sc] != out_val)) {
                        a.pc_i_known[sc] = 1u;
                        a.pc_i_val[sc]   = out_val;
                        changed          = true;
                    }
                }
            }
        }
    }

    // Assign top 24 most-used VF[1..31] registers directly to ARM64 NEON v0..v23!
    std::vector<uint8_t> candidates;
    candidates.reserve(31);
    for (uint8_t r = 1; r < 32; ++r) {
        if (a.vf_use_count[r] > 0u) candidates.push_back(r);
    }
    std::sort(candidates.begin(), candidates.end(), [&](uint8_t lhs, uint8_t rhs) {
        return a.vf_use_count[lhs] > a.vf_use_count[rhs];
    });
    const size_t max_cached = std::min<size_t>(candidates.size(), 24u);
    a.mapped_vfs.assign(candidates.begin(), candidates.begin() + static_cast<ptrdiff_t>(max_cached));
    // Sort ascending by guest VF index so reload/spill pair adjacent VuState::vf[k,k+1] via ldp_q/stp_q!
    std::sort(a.mapped_vfs.begin(), a.mapped_vfs.end());
    for (size_t i = 0; i < a.mapped_vfs.size(); ++i) {
        const uint8_t r = a.mapped_vfs[i];
        a.vf_to_vreg[r] = static_cast<int8_t>(i);
        // Read-only cached VF read exclusively by FMAC float ops: clamping its private host vreg once
        // in prologue never mutates VuState::vf[r] and proves it finite for all inner-loop FMACs!
        if (((a.vf_written_mask >> r) & 1u) == 0u && ((vf_non_fmac_use_mask >> r) & 1u) == 0u) {
            a.vf_ro_float_mask |= (1u << r);
        }
    }

    // 7) Sound Forward 2-Zone Finite-Value Dataflow (XYZ & W, under FPCR = FZ=1 | RZ):
    //    IEEE-754 RZ guarantees finite +/-/* finite stays finite (<= +-FMAX, never Inf/NaN),
    //    eliminating redundant fminnm/fmaxnm clamps on proven-finite FMAC chains (100% bit-exact!).
    if (!a.needs_underflow_flag) {
        const uint32_t seed_fin = 1u | a.vf_ro_float_mask;
        std::vector<uint8_t>  visited(num_insns, 0u);
        std::vector<uint32_t> f_xyz(num_insns, seed_fin);
        std::vector<uint32_t> f_w(num_insns, seed_fin);
        std::vector<uint8_t>  fa_xyz(num_insns, 0u);
        std::vector<uint8_t>  fa_w(num_insns, 0u);
        std::vector<uint8_t>  fq(num_insns, 0u);

        if (a.uses_indirect) {
            // Whole-bank program can enter at any PC NOT guarded by no_ind_entry -> seed only those conservatively!
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (a.reachable[i] && a.no_ind_entry[i] == 0u) visited[i] = 1u;
            }
        } else {
            visited[start_idx] = 1u;
        }

        bool changed = true;
        while (changed) {
            changed = false;
            for (uint32_t i = 0; i < num_insns; ++i) {
                if (!visited[i]) continue;
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, s.micro_mem + (i << 3), 4);
                std::memcpy(&up, s.micro_mem + (i << 3) + 4u, 4);

                uint32_t ox = f_xyz[i] | seed_fin;
                uint32_t ow = f_w[i]   | seed_fin;
                uint8_t  ax = fa_xyz[i];
                uint8_t  aw = fa_w[i];
                uint8_t  oq = fq[i];

                // Upper write effect (FMAC / ITOF always outputs finite lanes; FTOI outputs integer bits -> non-finite)
                const uint32_t ud  = (up >> 21) & 0xFu;
                const uint32_t uft = (up >> 16) & 0x1Fu;
                const uint32_t ufs = (up >> 11) & 0x1Fu;
                const uint32_t ufd = (up >> 6)  & 0x1Fu;
                const uint32_t ufn = up & 0x3Fu;
                const bool wr_xyz  = (ud & 0xEu) == 0xEu;
                const bool wr_part_xyz = ((ud & 0xEu) != 0u) && !wr_xyz;
                const bool wr_w    = (ud & 1u) != 0u;

                if (ufn < 0x3Cu) {
                    if (ufd != 0u) {
                        const bool is_mm = (ufn >= 0x10u && ufn <= 0x17u) ||
                                           ufn == 0x1Du || ufn == 0x1Fu || ufn == 0x2Bu || ufn == 0x2Fu;
                        if (!is_mm && ufn <= 0x2Eu) {
                            const bool out_xyz_fin = (ufn == 0x2Eu) || wr_xyz;
                            const bool out_w_fin   = (ufn != 0x2Eu) && wr_w;
                            if (out_xyz_fin) ox |= (1u << ufd);
                            if (out_w_fin)   ow |= (1u << ufd);
                        } else if (is_mm) {
                            // MAX/MIN preserves finiteness iff both inputs are proven finite!
                            const bool fs_x = ((f_xyz[i] >> ufs) & 1u) != 0u;
                            const bool fs_w = ((f_w[i]   >> ufs) & 1u) != 0u;
                            bool b_x = false, b_w = false;
                            if (ufn >= 0x10u && ufn <= 0x17u) {
                                const uint32_t bc = ufn & 3u;
                                const bool t_ok = (bc < 3u) ? (((f_xyz[i] >> uft) & 1u) != 0u) : (((f_w[i] >> uft) & 1u) != 0u);
                                b_x = b_w = t_ok;
                            } else if (ufn == 0x1Du || ufn == 0x1Fu) {
                                const bool i_ok = (a.pc_i_known[i] != 0u) && ((a.pc_i_val[i] & 0x7F800000u) != 0x7F800000u);
                                b_x = b_w = i_ok;
                            } else {
                                b_x = ((f_xyz[i] >> uft) & 1u) != 0u;
                                b_w = ((f_w[i]   >> uft) & 1u) != 0u;
                            }
                            if (wr_xyz) { if (fs_x && b_x) ox |= (1u << ufd); else ox &= ~(1u << ufd); }
                            else if (wr_part_xyz && !(fs_x && b_x)) ox &= ~(1u << ufd);
                            if (wr_w)   { if (fs_w && b_w) ow |= (1u << ufd); else ow &= ~(1u << ufd); }
                        }
                    }
                } else {
                    const uint32_t sp2 = (ufd << 2) | (ufn & 3u);
                    if (sp2 >= 0x10u && sp2 <= 0x13u) { // ITOF0/4/12/15 -> always finite!
                        if (uft != 0u) {
                            if (wr_xyz) ox |= (1u << uft);
                            if (wr_w)   ow |= (1u << uft);
                        }
                    } else if (sp2 >= 0x14u && sp2 <= 0x17u) { // FTOI -> raw integer bits (not finite float!)
                        if (uft != 0u) {
                            if (wr_xyz || wr_part_xyz) ox &= ~(1u << uft);
                            if (wr_w)                  ow &= ~(1u << uft);
                        }
                    } else if (sp2 == 0x1Du) { // ABS -> preserves finiteness of fs
                        if (uft != 0u) {
                            if (wr_xyz) { if ((f_xyz[i] >> ufs) & 1u) ox |= (1u << uft); else ox &= ~(1u << uft); }
                            else if (wr_part_xyz && !((f_xyz[i] >> ufs) & 1u)) ox &= ~(1u << uft);
                            if (wr_w)   { if ((f_w[i] >> ufs) & 1u)   ow |= (1u << uft); else ow &= ~(1u << uft); }
                        }
                    } else if (sp2 != 0x1Fu && sp2 != 0x2Fu) { // ACC FMAC (ADDA/SUBA/MULA/MADDA/MSUBA/OPMULA)
                        if (sp2 == 0x2Eu || wr_xyz) ax = 1u;
                        if (sp2 != 0x2Eu && wr_w)   aw = 1u;
                    }
                }

                // Lower VF/Q write effect
                if ((up & 0x80000000u) == 0u) {
                    const uint32_t op7 = lo >> 25;
                    const uint32_t ld  = (lo >> 21) & 0xFu;
                    const uint32_t lft = (lo >> 16) & 0x1Fu;
                    const uint32_t lfs = (lo >> 11) & 0x1Fu;
                    if (op7 == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
                        const uint32_t lsp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                        if (lsp2 == 0x3Bu) {
                            oq = 1u; // WAITQ guarantees q = clamped finite q_pending!
                        }
                    }
                    if (lft != 0u) {
                        if (op7 == 0x00u) { // LQ: raw DMEM bits -> unknown
                            if (ld & 0xEu) ox &= ~(1u << lft);
                            if (ld & 1u)   ow &= ~(1u << lft);
                        } else if (op7 == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
                            const uint32_t lsp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                            if (lsp2 == 0x30u) { // MOVE
                                const bool src_x = ((f_xyz[i] >> lfs) & 1u) != 0u;
                                const bool src_w = ((f_w[i]   >> lfs) & 1u) != 0u;
                                if ((ld & 0xEu) == 0xEu) { if (src_x) ox |= (1u << lft); else ox &= ~(1u << lft); }
                                else if ((ld & 0xEu) && !src_x) ox &= ~(1u << lft);
                                if (ld & 1u) { if (src_w) ow |= (1u << lft); else ow &= ~(1u << lft); }
                            } else if (lsp2 == 0x31u) { // MR32 (rotates lanes: needs both xyz & w finite)
                                const bool src_all = (((f_xyz[i] & f_w[i]) >> lfs) & 1u) != 0u;
                                if ((ld & 0xEu) == 0xEu) { if (src_all) ox |= (1u << lft); else ox &= ~(1u << lft); }
                                else if ((ld & 0xEu) && !src_all) ox &= ~(1u << lft);
                                if (ld & 1u) { if (src_all) ow |= (1u << lft); else ow &= ~(1u << lft); }
                            } else if (lsp2 == 0x34u || lsp2 == 0x36u || lsp2 == 0x3Du) { // LQI/LQD/MFIR
                                if (ld & 0xEu) ox &= ~(1u << lft);
                                if (ld & 1u)   ow &= ~(1u << lft);
                            } else if (lsp2 == 0x40u || lsp2 == 0x41u || lsp2 == 0x64u) { // RNEXT/RGET/MFP -> always finite!
                                if ((ld & 0xEu) == 0xEu) ox |= (1u << lft);
                                if (ld & 1u)             ow |= (1u << lft);
                            }
                        }
                    }
                }
                ox |= seed_fin;
                ow |= seed_fin;

                for (uint32_t sc : succs[i]) {
                    if (!visited[sc]) {
                        visited[sc] = 1u;
                        f_xyz[sc]   = ox;
                        f_w[sc]     = ow;
                        fa_xyz[sc]  = ax;
                        fa_w[sc]    = aw;
                        fq[sc]      = oq;
                        changed     = true;
                    } else {
                        const uint32_t nx = (f_xyz[sc] & ox) | seed_fin;
                        const uint32_t nw = (f_w[sc]   & ow) | seed_fin;
                        const uint8_t  nax = static_cast<uint8_t>(fa_xyz[sc] & ax);
                        const uint8_t  naw = static_cast<uint8_t>(fa_w[sc]   & aw);
                        const uint8_t  nq  = static_cast<uint8_t>(fq[sc]     & oq);
                        if (nx != f_xyz[sc] || nw != f_w[sc] || nax != fa_xyz[sc] || naw != fa_w[sc] || nq != fq[sc]) {
                            f_xyz[sc]  = nx;
                            f_w[sc]    = nw;
                            fa_xyz[sc] = nax;
                            fa_w[sc]   = naw;
                            fq[sc]     = nq;
                            changed    = true;
                        }
                    }
                }
            }
        }
        a.pc_vf_fin_xyz  = std::move(f_xyz);
        a.pc_vf_fin_w    = std::move(f_w);
        a.pc_acc_fin_xyz = std::move(fa_xyz);
        a.pc_acc_fin_w   = std::move(fa_w);
        a.pc_q_fin       = std::move(fq);
    }

    // Pin up to ALL 15 VI[1..15] integer registers directly in free ARM64 GPRs!
    // Pool order: w3..w8 (6), w21 (freed via 1-insn ubfiz DMEM mask), w28/w27/w26 (when !uses_p/q/indirect),
    //             w0..w2, w15..w17 (all preserved across fmac_*, fdiv_*, flush_sticky, and xgkick_mtgs_fast!).
    std::vector<uint8_t> vi_pool = {3, 4, 5, 6, 7, 8, 21};
    if (!a.uses_p)        vi_pool.push_back(28);
    if (!a.uses_q)        vi_pool.push_back(27);
    if (!a.uses_indirect) vi_pool.push_back(26);
    vi_pool.push_back(0);
    vi_pool.push_back(1);
    vi_pool.push_back(2);
    vi_pool.push_back(15);
    vi_pool.push_back(16);
    vi_pool.push_back(17);

    std::vector<uint8_t> vi_cands;
    vi_cands.reserve(15);
    for (uint8_t r = 1; r < 16; ++r) {
        if (a.vi_use_count[r] > 0u) vi_cands.push_back(r);
    }
    std::sort(vi_cands.begin(), vi_cands.end(), [&](uint8_t lhs, uint8_t rhs) {
        return a.vi_use_count[lhs] > a.vi_use_count[rhs];
    });
    const size_t max_vi = std::min<size_t>(vi_cands.size(), vi_pool.size());
    for (size_t i = 0; i < max_vi; ++i) {
        const uint8_t vi = vi_cands[i];
        a.vi_to_wreg[vi] = static_cast<int8_t>(vi_pool[i]);
        a.mapped_vis.push_back(vi);
    }

    return a;
}

// ============================================================================
// Direct ARM64 NEON Microprogram Compiler
// ============================================================================

class VuArm64Compiler {
public:
    VuArm64Compiler(Arm64Asm& a, const VuState& s, const ProgramAnalysis& an,
                    const SharedArenaStubs& stubs, uint32_t start_pc)
        : asm_(a), state_(s), an_(an), stubs_(stubs), start_pc_(start_pc),
          num_insns_(s.micro_size >> 3),
          vu0_peer_check_(!s.is_vu1 && s.vu1_peer != nullptr) {}

    bool compile(std::vector<size_t>& pc_word_offsets) {
        pc_word_offsets.assign(num_insns_, SIZE_MAX);

        // Compute cycle-exact per-PC REG_CYCLES increment:
        //   - Branch+delay / E-bit+delay pairs coalesce +2/+0 universally (even with uses_indirect).
        //   - Straight-line basic blocks coalesce +N at block entry!
        //   - When uses_indirect is true, coalescing extends ONLY across `no_ind_entry` loop-interior
        //     instructions (soundly guarded by jump_table[k] = fz_bail_addr!).
        pc_cycle_add_.assign(num_insns_, 1u);
        {
            std::vector<uint8_t> is_target(num_insns_, 0u);
            std::vector<uint8_t> is_ctrl(num_insns_, 0u);
            is_target[(start_pc_ & state_.micro_mask) >> 3] = 1u;
            for (uint32_t i = 0; i < num_insns_; ++i) {
                if (!an_.reachable[i]) continue;
                uint32_t lo = 0u, up = 0u;
                std::memcpy(&lo, state_.micro_mem + (i << 3), 4);
                std::memcpy(&up, state_.micro_mem + (i << 3) + 4u, 4);
                const bool i_bit = (up & 0x80000000u) != 0u;
                const bool e_bit = (up & 0x40000000u) != 0u;
                const uint32_t op7 = i_bit ? 0xFFu : (lo >> 25);
                const bool is_br = (op7 == 0x20u || op7 == 0x21u || op7 == 0x24u || op7 == 0x25u ||
                                    op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu));
                if (e_bit || is_br) {
                    is_ctrl[i] = 1u;
                    if (!e_bit && is_br && op7 != 0x24u && op7 != 0x25u) {
                        const uint32_t tgt = static_cast<uint32_t>(static_cast<int32_t>(i + 1u) + sign_ext11(lo)) & (num_insns_ - 1u);
                        is_target[tgt] = 1u;
                        if (op7 >= 0x28u) {
                            is_target[(i + 2u) & (num_insns_ - 1u)] = 1u;
                        }
                    }
                } else if (i + 1u == num_insns_) {
                    is_ctrl[i] = 1u;
                    is_target[0u] = 1u;
                }
            }
            uint32_t i = 0;
            while (i < num_insns_) {
                if (!an_.reachable[i] || is_ctrl[i]) {
                    ++i;
                    continue;
                }
                uint32_t run = 1u;
                while (i + run < num_insns_ && run < 255u &&
                       an_.reachable[i + run] && !is_ctrl[i + run] && !is_target[i + run] &&
                       (!an_.uses_indirect || an_.no_ind_entry[i + run] != 0u)) {
                    ++run;
                }
                pc_cycle_add_[i] = static_cast<uint8_t>(run);
                for (uint32_t k = 1u; k < run; ++k) {
                    pc_cycle_add_[i + k] = 0u;
                }
                i += run;
            }
        }

        emit_prologue();

        if (an_.uses_indirect) {
            asm_.lsr_w(9, REG_NEXTPC, 3);
            asm_.ldr_x_idx_lsl3(10, REG_JMPTBL, 9);
            asm_.br(10);
        } else {
            const uint32_t start_idx = (start_pc_ & state_.micro_mask) >> 3;
            add_pc_fixup(asm_.pos(), start_idx, FixupKind::B);
            asm_.nop();
        }

        for (uint32_t idx = 0; idx < num_insns_; ++idx) {
            if (!an_.reachable[idx]) continue;
            pc_word_offsets[idx] = asm_.pos();
            emit_pc_block(idx);
            if (asm_.overflowed()) return false;
        }

        // Bail label for indirect JR targeting an FMAND no_ind_entry PC: sets bit 31 on return cycles
        // and falls straight into emit_epilogue() so run_micro() resumes cleanly in FZ=0 interpreter!
        fz_bail_word_off_ = asm_.pos();
        asm_.movz_w(9, 0x8000u, 1);
        asm_.orr_w(REG_CYCLES, REG_CYCLES, 9);

        exit_word_off_ = asm_.pos();
        emit_epilogue();

        // Single shared out-of-line cold fallback trampoline for ALL XGKICK callsites in this program!
        // Saves ~20 KiB of dead inline spill/reload bloat per COD3 overlay (L1I cache win!).
        if (has_xgkick_cold_) {
            xgkick_cold_word_off_ = asm_.pos();
            emit_xgkick_cold_stub();
        }

        for (const auto& f : fixups_) {
            size_t target_pos = 0;
            if (f.kind == FixupKind::BL_XGKICK_COLD) {
                target_pos = xgkick_cold_word_off_;
            } else if (f.to_exit) {
                target_pos = exit_word_off_;
            } else {
                target_pos = pc_word_offsets[f.target_pc_idx];
                if (target_pos == SIZE_MAX) return false;
            }
            const int32_t rel = static_cast<int32_t>(target_pos) - static_cast<int32_t>(f.emit_pos);
            switch (f.kind) {
                case FixupKind::B:
                    asm_.patch(f.emit_pos, 0x14000000u | (static_cast<uint32_t>(rel) & 0x03FFFFFFu));
                    break;
                case FixupKind::B_HS:
                    asm_.patch(f.emit_pos, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_HS);
                    break;
                case FixupKind::B_LO:
                    asm_.patch(f.emit_pos, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_LO);
                    break;
                case FixupKind::CBZ_W14:
                    asm_.patch(f.emit_pos, 0x34000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 14u);
                    break;
                case FixupKind::CBNZ_W14:
                    asm_.patch(f.emit_pos, 0x35000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | 14u);
                    break;
                case FixupKind::BL_XGKICK_COLD:
                    asm_.patch(f.emit_pos, 0x94000000u | (static_cast<uint32_t>(rel) & 0x03FFFFFFu));
                    break;
            }
        }

        return !asm_.overflowed();
    }

    size_t jmptbl_imm_patch_pos() const noexcept { return jmptbl_patch_pos_; }
    bool   uses_jmptbl() const noexcept { return jmptbl_patch_pos_ != SIZE_MAX; }
    size_t exit_word_offset() const noexcept { return exit_word_off_; }
    size_t fz_bail_word_offset() const noexcept { return fz_bail_word_off_; }

private:
    enum class FixupKind : uint8_t { B, B_HS, B_LO, CBZ_W14, CBNZ_W14, BL_XGKICK_COLD };

    struct Fixup {
        size_t    emit_pos      = 0;
        uint32_t  target_pc_idx = 0;
        bool      to_exit       = false;
        FixupKind kind          = FixupKind::B;
    };

    void add_pc_fixup(size_t pos, uint32_t pc_idx, FixupKind k) {
        fixups_.push_back(Fixup{pos, pc_idx & (num_insns_ - 1u), false, k});
    }
    void add_exit_fixup(size_t pos, FixupKind k) {
        fixups_.push_back(Fixup{pos, 0u, true, k});
    }
    void add_xgkick_cold_fixup(size_t pos) {
        has_xgkick_cold_ = true;
        fixups_.push_back(Fixup{pos, 0u, false, FixupKind::BL_XGKICK_COLD});
    }

    // Write-only paired stp_q spill: read-only matrix/light constant VFs skip store completely!
    void spill_cached_vfs() {
        const size_t n = an_.mapped_vfs.size();
        for (size_t i = 0; i < n; ) {
            const uint8_t vf0 = an_.mapped_vfs[i];
            if (((an_.vf_written_mask >> vf0) & 1u) == 0u) {
                ++i;
                continue;
            }
            const uint32_t vr0 = static_cast<uint32_t>(an_.vf_to_vreg[vf0]);
            if (i + 1u < n && an_.mapped_vfs[i + 1u] == vf0 + 1u &&
                (((an_.vf_written_mask >> (vf0 + 1u)) & 1u) != 0u)) {
                const uint32_t vr1 = static_cast<uint32_t>(an_.vf_to_vreg[vf0 + 1u]);
                asm_.stp_q(vr0, vr1, REG_STATE, static_cast<int32_t>(offsetof(VuState, vf) + vf0 * 16u));
                i += 2u;
            } else {
                asm_.str_q(vr0, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vf)) + vf0 * 16u);
                i += 1u;
            }
        }
        if (an_.acc_written) {
            asm_.str_q(VREG_ACC, REG_STATE, static_cast<uint32_t>(offsetof(VuState, acc)));
        }
    }

    // Ascending paired ldp_q reload: cuts prologue/C-call VF loads ~2x!
    void reload_cached_vfs() {
        const size_t n = an_.mapped_vfs.size();
        for (size_t i = 0; i < n; ) {
            const uint8_t vf0 = an_.mapped_vfs[i];
            const uint32_t vr0 = static_cast<uint32_t>(an_.vf_to_vreg[vf0]);
            if (i + 1u < n && an_.mapped_vfs[i + 1u] == vf0 + 1u) {
                const uint32_t vr1 = static_cast<uint32_t>(an_.vf_to_vreg[vf0 + 1u]);
                asm_.ldp_q(vr0, vr1, REG_STATE, static_cast<int32_t>(offsetof(VuState, vf) + vf0 * 16u));
                i += 2u;
            } else {
                asm_.ldr_q(vr0, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vf)) + vf0 * 16u);
                i += 1u;
            }
        }
        asm_.ldr_q(VREG_VF0, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vf)));
        asm_.ldr_q(VREG_ACC, REG_STATE, static_cast<uint32_t>(offsetof(VuState, acc)));
        asm_.ldp_q(VREG_FMAX, VREG_NFMAX, REG_MASKTBL, static_cast<int32_t>(kTblOffFmax));
        // Clamp read-only float-only cached VFs once in private host vregs (never spilled back to VuState::vf!)
        if (!an_.needs_underflow_flag && an_.vf_ro_float_mask != 0u) {
            uint32_t m = an_.vf_ro_float_mask;
            while (m) {
                const uint32_t r = static_cast<uint32_t>(__builtin_ctz(m));
                m &= (m - 1u);
                const int8_t vr = an_.vf_to_vreg[r];
                if (vr >= 0) emit_clamp_4s(static_cast<uint32_t>(vr));
            }
        }
    }

    void spill_cached_vis() {
        for (uint8_t vi : an_.mapped_vis) {
            const uint32_t wr = static_cast<uint32_t>(an_.vi_to_wreg[vi]);
            asm_.strh(wr, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vi)) + vi * 2u);
        }
    }

    void reload_cached_vis() {
        for (uint8_t vi : an_.mapped_vis) {
            const uint32_t wr = static_cast<uint32_t>(an_.vi_to_wreg[vi]);
            asm_.ldrh(wr, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vi)) + vi * 2u);
        }
    }

    // Elide serializing MSR FPCR whenever current FPCR already matches target (0 MSRs under ScopedVuFpcr!)
    // Keep FZ=1 | RZ unless program actually observes Underflow (U/US), eliminating 6,000/frame FPCR flushes & denormal traps!
    void emit_enter_vu_fpcr(bool save_to_stack, uint32_t t0 = 9, uint32_t t1 = 10) {
        asm_.mrs_fpcr(t0);
        if (save_to_stack) asm_.str_x(t0, 31, kOffSavedFpcr);
        if (an_.needs_underflow_flag) {
            asm_.and_x_clear_fz(t1, t0);  // FZ=0 ONLY when U/US underflow flag is observed
            asm_.orr_x_set_rz(t1, t1);    // RMode = RZ
        } else {
            asm_.orr_x_set_fz_rz(t1, t0); // FZ=1 | RMode = RZ
        }
        asm_.cmp_x(t1, t0);
        asm_.b_cond(Arm64Asm::COND_EQ, 2);
        asm_.msr_fpcr(t1);
    }

    void emit_restore_host_fpcr(uint32_t t0 = 9, uint32_t t1 = 10) {
        asm_.ldr_x(t0, 31, kOffSavedFpcr);
        asm_.mrs_fpcr(t1);
        asm_.cmp_x(t0, t1);
        asm_.b_cond(Arm64Asm::COND_EQ, 2);
        asm_.msr_fpcr(t0);
    }

    void emit_c_call(uint64_t fn_addr, bool spill_reload_vfs, int ret_dst_wreg = -1) {
        if (spill_reload_vfs) spill_cached_vfs();
        emit_restore_host_fpcr(16, 17);
        if (an_.uses_q) asm_.str_w(REG_QDELAY, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_delay)));
        if (an_.uses_p) asm_.str_w(REG_PDELAY, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p_delay)));

        asm_.mov_imm64(16, fn_addr);
        asm_.blr(16);
        if (ret_dst_wreg >= 0) {
            asm_.mov_w(static_cast<uint32_t>(ret_dst_wreg), 0);
        }

        emit_enter_vu_fpcr(false, 16, 17);
        if (spill_reload_vfs) reload_cached_vfs();
        reload_cached_vis();
    }

    // Pure-GPR MTGS ring fastpath for XGKICK: 3-insn inline callsite (12B instead of 328B!)
    // Cold fallback jumps to ONE shared out-of-line xgkick_cold_stub at the end of the function.
    void emit_xgkick_call() {
        asm_.bl_to(stubs_.xgkick_mtgs_fast);
        asm_.cbz_w(9, 2);
        add_xgkick_cold_fixup(asm_.pos());
        asm_.nop(); // BL xgkick_cold_stub
    }

    void emit_xgkick_cold_stub() {
        asm_.str_x(30, 31, static_cast<uint32_t>(kOffXgkickLr));
        const uint32_t n_mapped = static_cast<uint32_t>(an_.mapped_vfs.size());
        for (uint32_t r = 0; r < n_mapped; r += 2u) {
            if (r + 1u < n_mapped) {
                asm_.stp_q(r, r + 1u, 31, kOffXgkickSave + static_cast<int32_t>(r * 16u));
            } else {
                asm_.str_q(r, 31, static_cast<uint32_t>(kOffXgkickSave) + r * 16u);
            }
        }
        asm_.stp_q(VREG_VF0, VREG_ACC, 31, kOffXgkickSave + 24 * 16);
        asm_.stp_q(VREG_FMAX, VREG_NFMAX, 31, kOffXgkickSave + 26 * 16);
        spill_cached_vis();

        emit_restore_host_fpcr(16, 17);

        asm_.cmp_w_imm(9, 2u);
        const size_t wake_br = asm_.pos();
        asm_.nop(); // B.EQ do_wake

        // w9 == 1: cold fallback to C++ jit_helper_xgkick(REG_STATE, w13)
        asm_.mov_x(0, REG_STATE);
        asm_.mov_w(1, 13);
        asm_.mov_imm64(16, reinterpret_cast<uint64_t>(&jit_helper_xgkick));
        asm_.blr(16);
        const size_t restore_br = asm_.pos();
        asm_.nop(); // B cold_restore

        // w9 == 2: packet already enqueued & published; wake sleeping MTGS consumer ONLY
        {
            const int32_t rel = static_cast<int32_t>(asm_.pos() - wake_br);
            asm_.patch(wake_br, 0x54000000u | ((static_cast<uint32_t>(rel) & 0x7FFFFu) << 5) | Arm64Asm::COND_EQ);
        }
        asm_.mov_x(0, 10); // wake_ctx
        asm_.blr(11);      // wake_fn(wake_ctx)

        {
            const int32_t rel = static_cast<int32_t>(asm_.pos() - restore_br);
            asm_.patch(restore_br, 0x14000000u | (static_cast<uint32_t>(rel) & 0x03FFFFFFu));
        }
        emit_enter_vu_fpcr(false, 16, 17);
        reload_cached_vis();

        for (uint32_t r = 0; r < n_mapped; r += 2u) {
            if (r + 1u < n_mapped) {
                asm_.ldp_q(r, r + 1u, 31, kOffXgkickSave + static_cast<int32_t>(r * 16u));
            } else {
                asm_.ldr_q(r, 31, static_cast<uint32_t>(kOffXgkickSave) + r * 16u);
            }
        }
        asm_.ldp_q(VREG_VF0, VREG_ACC, 31, kOffXgkickSave + 24 * 16);
        asm_.ldp_q(VREG_FMAX, VREG_NFMAX, 31, kOffXgkickSave + 26 * 16);
        asm_.ldr_x(30, 31, static_cast<uint32_t>(kOffXgkickLr));
        asm_.ret();
    }

    void emit_prologue() {
        asm_.sub_x_imm(31, 31, static_cast<uint32_t>(kFrameSize));
        asm_.stp_x(29, 30, 31, 0);
        asm_.add_x_imm(29, 31, 0);
        asm_.stp_x(19, 20, 31, 16);
        asm_.stp_x(21, 22, 31, 32);
        asm_.stp_x(23, 24, 31, 48);
        asm_.stp_x(25, 26, 31, 64);
        asm_.stp_x(27, 28, 31, 80);
        asm_.stp_d(8,  9,  31, 96);
        asm_.stp_d(10, 11, 31, 112);
        asm_.stp_d(12, 13, 31, 128);
        asm_.stp_d(14, 15, 31, 144);

        emit_enter_vu_fpcr(true, 9, 10);

        asm_.mov_x(REG_STATE, 0);
        asm_.mov_w(REG_NEXTPC, 1);
        asm_.mov_w(REG_MAXCYC, 2);
        asm_.mov_x(REG_MASKTBL, 3);
        asm_.movz_w(REG_CYCLES, 0);

        asm_.ldr_x(REG_DMEM, REG_STATE, static_cast<uint32_t>(offsetof(VuState, data_mem)));
        if (an_.uses_q) asm_.ldr_w(REG_QDELAY, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_delay)));
        if (an_.uses_p) asm_.ldr_w(REG_PDELAY, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p_delay)));

        if (an_.needs_sticky_status) {
            asm_.movz_x(9, 0u);
            asm_.stp_x(9, 9, 31, kOffStickyVec);
        }

        if (an_.uses_indirect) {
            jmptbl_patch_pos_ = asm_.pos();
            asm_.movz_x(REG_JMPTBL, 0, 0);
            asm_.movk_x(REG_JMPTBL, 0, 1);
            asm_.movk_x(REG_JMPTBL, 0, 2);
            asm_.movk_x(REG_JMPTBL, 0, 3);
        }

        reload_cached_vfs();
        reload_cached_vis();
    }

    void emit_epilogue() {
        if (an_.needs_sticky_status) {
            asm_.bl_to(stubs_.flush_sticky);
        }
        if (state_.is_vu1 && an_.acc_written && !an_.needs_underflow_flag && !an_.needs_sticky_status) {
            emit_clamp_4s(VREG_ACC);
        }
        spill_cached_vfs();
        spill_cached_vis();

        asm_.str_w(REG_NEXTPC, REG_STATE, static_cast<uint32_t>(offsetof(VuState, pc)));
        asm_.lsr_w(9, REG_NEXTPC, 3);
        asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, tpc)));
        if (an_.uses_q) asm_.str_w(REG_QDELAY, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_delay)));
        if (an_.uses_p) asm_.str_w(REG_PDELAY, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p_delay)));

        asm_.mov_w(0, REG_CYCLES);

        emit_restore_host_fpcr(9, 10);

        asm_.ldp_d(8,  9,  31, 96);
        asm_.ldp_d(10, 11, 31, 112);
        asm_.ldp_d(12, 13, 31, 128);
        asm_.ldp_d(14, 15, 31, 144);
        asm_.ldp_x(19, 20, 31, 16);
        asm_.ldp_x(21, 22, 31, 32);
        asm_.ldp_x(23, 24, 31, 48);
        asm_.ldp_x(25, 26, 31, 64);
        asm_.ldp_x(27, 28, 31, 80);
        asm_.ldp_x(29, 30, 31, 0);
        asm_.add_x_imm(31, 31, static_cast<uint32_t>(kFrameSize));
        asm_.ret();
    }

    uint32_t get_vf(uint32_t vf, uint32_t scratch_vreg) {
        if (vf == 0u) return VREG_VF0;
        const int8_t mapped = an_.vf_to_vreg[vf];
        if (mapped >= 0) return static_cast<uint32_t>(mapped);
        asm_.ldr_q(scratch_vreg, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vf)) + vf * 16u);
        return scratch_vreg;
    }

    void store_vf_masked(uint32_t dst_vf, bool to_acc, uint32_t src_vreg, uint32_t dest) {
        if (dest == 0u) return;
        if (!to_acc && dst_vf == 0u) return;

        uint32_t target_vr = 0;
        bool is_cached = true;
        if (to_acc) {
            target_vr = VREG_ACC;
        } else if (an_.vf_to_vreg[dst_vf] >= 0) {
            target_vr = static_cast<uint32_t>(an_.vf_to_vreg[dst_vf]);
        } else {
            is_cached = false;
            target_vr = VREG_SCR0;
            if (dest != 0xFu) {
                asm_.ldr_q(target_vr, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vf)) + dst_vf * 16u);
            }
        }

        if (dest == 0xFu) {
            asm_.mov_v(target_vr, src_vreg);
        } else if (dest == 8u) {
            asm_.ins_s_elem(target_vr, 0, src_vreg, 0);
        } else if (dest == 4u) {
            asm_.ins_s_elem(target_vr, 1, src_vreg, 1);
        } else if (dest == 2u) {
            asm_.ins_s_elem(target_vr, 2, src_vreg, 2);
        } else if (dest == 1u) {
            asm_.ins_s_elem(target_vr, 3, src_vreg, 3);
        } else if (dest == 0xCu) { // .xy: single 1-cycle 64-bit lane insert (0 memory load!)
            asm_.ins_d_elem(target_vr, 0, src_vreg, 0);
        } else if (dest == 0x3u) { // .zw: single 1-cycle 64-bit lane insert (0 memory load!)
            asm_.ins_d_elem(target_vr, 1, src_vreg, 1);
        } else if ((dest == 0xEu || dest == 0x7u || dest == 0xBu || dest == 0xDu) &&
                   (src_vreg == VREG_UP || src_vreg == VREG_LO) && src_vreg != target_vr) {
            // 3-lane write (.xyz / .yzw / .xzw / .xyw): preserve 1 lane into scratch + mov (0 kDestMaskTable load!)
            const uint32_t keep = (dest == 0xEu) ? 3u : ((dest == 0x7u) ? 0u : ((dest == 0xBu) ? 1u : 2u));
            asm_.ins_s_elem(src_vreg, keep, target_vr, keep);
            asm_.mov_v(target_vr, src_vreg);
        } else {
            asm_.ldr_q(VREG_SCR1, REG_MASKTBL, dest * 16u);
            asm_.bit_v(target_vr, src_vreg, VREG_SCR1);
        }

        if (!is_cached) {
            asm_.str_q(target_vr, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vf)) + dst_vf * 16u);
        }
    }

    void emit_clamp_4s(uint32_t vr) {
        asm_.fminnm_4s(vr, vr, VREG_FMAX);
        asm_.fmaxnm_4s(vr, vr, VREG_NFMAX);
    }

    uint32_t get_vi(uint32_t vi_reg, uint32_t scratch_w) {
        if (vi_reg == 0u) {
            asm_.movz_w(scratch_w, 0);
            return scratch_w;
        }
        const int8_t mapped = an_.vi_to_wreg[vi_reg];
        if (mapped >= 0) return static_cast<uint32_t>(mapped);
        asm_.ldrh(scratch_w, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vi)) + vi_reg * 2u);
        return scratch_w;
    }

    void load_vi(uint32_t wd, uint32_t vi_reg) {
        if (vi_reg == 0u) {
            asm_.movz_w(wd, 0);
            return;
        }
        const int8_t mapped = an_.vi_to_wreg[vi_reg];
        if (mapped >= 0) {
            const uint32_t wr = static_cast<uint32_t>(mapped);
            if (wd != wr) asm_.mov_w(wd, wr);
            return;
        }
        asm_.ldrh(wd, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vi)) + vi_reg * 2u);
    }

    void store_vi(uint32_t wd, uint32_t vi_reg) {
        if (vi_reg == 0u) return;
        const int8_t mapped = an_.vi_to_wreg[vi_reg];
        if (mapped >= 0) {
            asm_.uxth_w(static_cast<uint32_t>(mapped), wd);
            return;
        }
        asm_.strh(wd, REG_STATE, static_cast<uint32_t>(offsetof(VuState, vi)) + vi_reg * 2u);
    }

    void compute_qaddr(uint32_t reg_out, uint32_t base_vi, int32_t imm11) {
        if (imm11 == 0) {
            load_vi(reg_out, base_vi);
            return;
        }
        const uint32_t src = get_vi(base_vi, reg_out);
        if (imm11 > 0) asm_.add_w_imm(reg_out, src, static_cast<uint32_t>(imm11));
        else           asm_.sub_w_imm(reg_out, src, static_cast<uint32_t>(-imm11));
    }

    void qaddr_to_dmem_off(uint32_t reg_out) {
        // Single-instruction ARM64 bitfield shift+mask: (qaddr << 4) & data_mask (10 bits VU1, 8 bits VU0)
        asm_.ubfiz_w(reg_out, reg_out, 4u, state_.is_vu1 ? 10u : 8u);
    }

    // Fused DMEM byte-offset helper (when !vu0_peer_check_): eliminates `mov w9, wX` before `ubfiz`!
    void compute_dmem_off(uint32_t reg_out, uint32_t base_vi, int32_t imm11) {
        const uint32_t bits = state_.is_vu1 ? 10u : 8u;
        const uint32_t mask = (1u << bits) - 1u;
        if (base_vi == 0u) {
            const uint32_t off = (static_cast<uint32_t>(imm11) & mask) << 4;
            asm_.movz_w(reg_out, static_cast<uint16_t>(off));
            return;
        }
        const uint32_t src = get_vi(base_vi, reg_out);
        if (imm11 == 0) {
            asm_.ubfiz_w(reg_out, src, 4u, bits);
            return;
        }
        if (imm11 > 0) asm_.add_w_imm(reg_out, src, static_cast<uint32_t>(imm11));
        else           asm_.sub_w_imm(reg_out, src, static_cast<uint32_t>(-imm11));
        asm_.ubfiz_w(reg_out, reg_out, 4u, bits);
    }

    void emit_cycle_pipe_begin(uint32_t idx, uint32_t up, uint32_t lo) {
        const bool i_bit = (up & 0x80000000u) != 0u;
        bool is_waitq = false, is_fdiv = false, is_waitp = false, is_efu = false;
        if (!i_bit && (lo >> 25) == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
            const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
            is_waitq = (sp2 == 0x3Bu);
            is_fdiv  = (sp2 == 0x38u || sp2 == 0x39u || sp2 == 0x3Au);
            is_waitp = (sp2 == 0x7Bu);
            is_efu   = (sp2 >= 0x70u && sp2 <= 0x7Eu && sp2 != 0x7Bu);
        }

        const uint32_t step_cyc = 1u + static_cast<uint32_t>(an_.pc_fmac_stall[idx]);

        if (an_.uses_q && an_.pc_q_live[idx] != 0u) {
            if (is_waitq || is_fdiv) {
                asm_.cbz_w(REG_QDELAY, 4);
                asm_.movz_w(REG_QDELAY, 0);
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_pending)));
                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
            } else if (step_cyc == 1u) {
                asm_.cbz_w(REG_QDELAY, 5);
                asm_.subs_w_imm(REG_QDELAY, REG_QDELAY, 1);
                asm_.cbnz_w(REG_QDELAY, 3);
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_pending)));
                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
            } else {
                asm_.cbz_w(REG_QDELAY, 6);
                asm_.subs_w_imm(REG_QDELAY, REG_QDELAY, step_cyc);
                asm_.b_cond(Arm64Asm::COND_GT, 4);
                asm_.movz_w(REG_QDELAY, 0);
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q_pending)));
                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
            }
        }

        if (an_.uses_p && an_.pc_p_live[idx] != 0u) {
            if (is_waitp || is_efu) {
                asm_.cbz_w(REG_PDELAY, 4);
                asm_.movz_w(REG_PDELAY, 0);
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p_pending)));
                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p)));
            } else if (step_cyc == 1u) {
                asm_.cbz_w(REG_PDELAY, 5);
                asm_.subs_w_imm(REG_PDELAY, REG_PDELAY, 1);
                asm_.cbnz_w(REG_PDELAY, 3);
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p_pending)));
                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p)));
            } else {
                asm_.cbz_w(REG_PDELAY, 6);
                asm_.subs_w_imm(REG_PDELAY, REG_PDELAY, step_cyc);
                asm_.b_cond(Arm64Asm::COND_GT, 4);
                asm_.movz_w(REG_PDELAY, 0);
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p_pending)));
                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p)));
            }
        }

        // Inline 6-insn NEON flag pipe shifts directly at live cycles (0 BL/RET bounces!)
        const bool shift_mac  = (an_.pc_mac_pipe[idx] != 0u);
        const bool shift_clip = (an_.pc_clip_pipe[idx] != 0u);
        auto emit_shift_pipe_inline = [&](uint32_t pipe_off, uint32_t vis_off) {
            asm_.ldr_q(30, REG_STATE, pipe_off);     // v30 = [p0, p1, p2, p3]
            asm_.umov_w_s(9, 30, 3);                 // w9  = p3
            asm_.str_w(9, REG_STATE, vis_off);       // vis = p3
            asm_.ext_16b(31, 30, 30, 12);            // v31 = [p3, p0, p1, p2]
            asm_.ins_s_elem(31, 0, 30, 0);           // v31 = [p0, p0, p1, p2]
            asm_.str_q(31, REG_STATE, pipe_off);     // pipe = [p0, p0, p1, p2]
        };
        if (shift_mac) {
            if (an_.needs_sticky_status) {
                asm_.bl_to(stubs_.flush_sticky);
            }
            emit_shift_pipe_inline(static_cast<uint32_t>(offsetof(VuState, mac_pipe)),
                                   static_cast<uint32_t>(offsetof(VuState, mac)));
            emit_shift_pipe_inline(static_cast<uint32_t>(offsetof(VuState, status_pipe)),
                                   static_cast<uint32_t>(offsetof(VuState, status)));
        }
        if (shift_clip) {
            emit_shift_pipe_inline(static_cast<uint32_t>(offsetof(VuState, clip_pipe)),
                                   static_cast<uint32_t>(offsetof(VuState, clip)));
        }
    }

    void emit_single_cycle(uint32_t idx, bool eval_branch_cond_into_w14, uint32_t add_cycles = 1u) {
        uint32_t lo = 0u, up = 0u;
        std::memcpy(&lo, state_.micro_mem + (idx << 3), 4);
        std::memcpy(&up, state_.micro_mem + (idx << 3) + 4u, 4);

        const bool i_bit = (up & 0x80000000u) != 0u;

        if (add_cycles > 0u) {
            asm_.add_w_imm(REG_CYCLES, REG_CYCLES, add_cycles);
        }
        emit_cycle_pipe_begin(idx, up, lo);

        // --------------------------------------------------------------------
        // 1. Evaluate UPPER instruction into VREG_UP (reading OLD state!)
        // --------------------------------------------------------------------
        const uint32_t u_dest = (up >> 21) & 0xFu;
        const uint32_t u_ft   = (up >> 16) & 0x1Fu;
        const uint32_t u_fs   = (up >> 11) & 0x1Fu;
        const uint32_t u_fd   = (up >> 6)  & 0x1Fu;
        const uint32_t u_func = up & 0x3Fu;

        bool     up_writes_vf  = false;
        bool     up_writes_acc = false;
        uint32_t up_dst_reg    = 0;
        uint32_t up_dest_mask  = u_dest;
        bool     up_is_fmac    = false;

        const bool mac_live_here = (an_.pc_mac_live[idx] != 0u);

        auto emit_fmac_finish = [&](uint32_t mask) {
            if (mac_live_here) {
                asm_.movz_w(10, static_cast<uint16_t>(mask));
                asm_.bl_to(stubs_.fmac_flags);
            } else if (an_.needs_sticky_status) {
                asm_.movz_w(10, static_cast<uint16_t>(mask));
                asm_.bl_to(an_.needs_underflow_flag ? stubs_.fmac_sticky : stubs_.fmac_sticky_fz);
            } else {
                emit_clamp_4s(VREG_UP);
            }
        };

        // Under IEEE-754 RZ + FZ=1, finite fmul saturates to +-FMAX in hardware;
        // skipping redundant intermediate clamp on VU1 non-flag MADD/MSUB cuts matrix transform latency ~2x!
        const bool need_madd_mid_clamp = !(state_.is_vu1 && !mac_live_here && !an_.needs_sticky_status);

        // Direct-destination upper write: when full xyzw (OR to_acc with all unwritten ACC lanes dead!),
        // no MAC/sticky flags, and lower does not read dst_vf (or target is ACC), write straight into target VREG!
        auto can_direct_write_upper = [&](uint32_t dst_vf, bool to_acc) -> int {
            if (mac_live_here || an_.needs_sticky_status || vu0_peer_check_) return -1;
            const bool acc_dead_ok = to_acc && ((an_.pc_acc_live_out[idx] & ~up_dest_mask) == 0u);
            if (up_dest_mask != 0xFu && !acc_dead_ok) return -1;
            if (to_acc) return static_cast<int>(VREG_ACC);
            if (dst_vf == 0u || an_.vf_to_vreg[dst_vf] < 0) return -1;
            if (!i_bit) {
                const uint32_t lop7 = lo >> 25;
                if (lop7 == 0x01u) {
                    if (((lo >> 11) & 0x1Fu) == dst_vf) return -1;
                } else if (lop7 == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
                    const uint32_t lsp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                    if (lsp2 >= 0x70u && lsp2 <= 0x7Eu && lsp2 != 0x7Bu) return -1;
                    const uint32_t lfs = (lo >> 11) & 0x1Fu;
                    const uint32_t lft = (lo >> 16) & 0x1Fu;
                    if (lfs == dst_vf || lft == dst_vf) return -1;
                }
            }
            return static_cast<int>(an_.vf_to_vreg[dst_vf]);
        };

        // Helper: load VuState::i (compile-time immediate when pc_i_known[idx], else LDR from VuState::i)
        auto emit_load_i_w9 = [&]() {
            if (an_.pc_i_known[idx]) {
                asm_.mov_imm32(9, an_.pc_i_val[idx]);
            } else {
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, i)));
            }
        };

        auto emit_upper_arith = [&](uint32_t op_code, bool to_acc) {
            const uint32_t vfs = get_vf(u_fs, VREG_SCR0);
            up_is_fmac    = true;
            up_writes_acc = to_acc;
            up_writes_vf  = !to_acc && (u_fd != 0u);
            up_dst_reg    = u_fd;
            const int dir_vr = (op_code != 0x2Eu) ? can_direct_write_upper(u_fd, to_acc) : -1;
            const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;

            // Prove whether all active lanes of this FMAC have strictly finite inputs under FPCR = FZ=1 | RZ:
            //   1) On VU1 non-flag ACC writes (ADDA/SUBA/MULA/MADDA/MSUBA/OPMULA), ACC can ONLY feed
            //      downstream FMACs (which clamp their VF outputs) or epilogue (which clamps VREG_ACC once);
            //      deferring intermediate ACC clamps cuts 4x4 matrix-multiply serial latency from 28 -> 12 cyc!
            //   2) For VF writes, IEEE-754 RZ guarantees finite +/-/* finite stays <= +-FMAX (0 Inf/NaN).
            bool skip_clamp = false;
            if (!an_.needs_underflow_flag && !mac_live_here && !an_.needs_sticky_status) {
                if (to_acc && state_.is_vu1) {
                    skip_clamp = true;
                } else {
                const uint32_t eff_m  = (op_code == 0x2Eu) ? 0xEu : up_dest_mask;
                const bool need_xyz   = (eff_m & 0xEu) != 0u;
                const bool need_w     = (eff_m & 1u) != 0u;
                const uint32_t fx     = an_.pc_vf_fin_xyz[idx];
                const uint32_t fw     = an_.pc_vf_fin_w[idx];
                const bool fs_ok      = (!need_xyz || ((fx >> u_fs) & 1u) != 0u) &&
                                        (!need_w   || ((fw >> u_fs) & 1u) != 0u);
                const bool acc_ok     = (!need_xyz || an_.pc_acc_fin_xyz[idx] != 0u) &&
                                        (!need_w   || an_.pc_acc_fin_w[idx] != 0u);
                const bool i_ok       = (an_.pc_i_known[idx] != 0u) &&
                                        ((an_.pc_i_val[idx] & 0x7F800000u) != 0x7F800000u);
                if (fs_ok) {
                    if (op_code <= 0x07u || (op_code >= 0x18u && op_code <= 0x1Bu)) {
                        const uint32_t bc = op_code & 3u;
                        const bool ft_ok  = (bc < 3u) ? (((fx >> u_ft) & 1u) != 0u) : (((fw >> u_ft) & 1u) != 0u);
                        skip_clamp = ft_ok;
                    } else if (op_code <= 0x0Fu) {
                        const uint32_t bc = op_code & 3u;
                        const bool ft_ok  = (bc < 3u) ? (((fx >> u_ft) & 1u) != 0u) : (((fw >> u_ft) & 1u) != 0u);
                        skip_clamp = ft_ok && acc_ok;
                    } else if (op_code == 0x1Cu || op_code == 0x20u || op_code == 0x24u) {
                        skip_clamp = (an_.pc_q_fin[idx] != 0u);
                    } else if (op_code == 0x21u || op_code == 0x25u) {
                        skip_clamp = (an_.pc_q_fin[idx] != 0u) && acc_ok;
                    } else if (op_code == 0x1Eu || op_code == 0x22u || op_code == 0x26u) {
                        skip_clamp = i_ok;
                    } else if (op_code == 0x23u || op_code == 0x27u) {
                        skip_clamp = i_ok && acc_ok;
                    } else if (op_code == 0x28u || op_code == 0x2Au || op_code == 0x2Cu) {
                        const bool ft_ok = (!need_xyz || ((fx >> u_ft) & 1u) != 0u) &&
                                           (!need_w   || ((fw >> u_ft) & 1u) != 0u);
                        skip_clamp = ft_ok;
                    } else if (op_code == 0x29u || op_code == 0x2Du) {
                        const bool ft_ok = (!need_xyz || ((fx >> u_ft) & 1u) != 0u) &&
                                           (!need_w   || ((fw >> u_ft) & 1u) != 0u);
                        skip_clamp = ft_ok && acc_ok;
                    } else if (op_code == 0x2Eu) {
                        const bool ft_ok = (((fx >> u_ft) & 1u) != 0u);
                        skip_clamp = ft_ok && (to_acc || acc_ok);
                    }
                }
                }
            }

            if (op_code <= 0x03u) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.dup_4s_elem(VREG_SCR1, vft, op_code & 3u);
                asm_.fadd_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code <= 0x07u) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.dup_4s_elem(VREG_SCR1, vft, op_code & 3u);
                asm_.fsub_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code <= 0x0Bu) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fmul_4s_elem(VREG_UP, vfs, vft, op_code & 3u);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fadd_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code <= 0x0Fu) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fmul_4s_elem(VREG_UP, vfs, vft, op_code & 3u);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fsub_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code >= 0x18u && op_code <= 0x1Bu) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fmul_4s_elem(out_vr, vfs, vft, op_code & 3u);
            } else if (op_code == 0x1Cu) {
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fmul_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code == 0x1Eu) {
                emit_load_i_w9();
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fmul_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code == 0x20u) {
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fadd_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code == 0x21u) {
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fmul_4s(VREG_UP, vfs, VREG_SCR1);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fadd_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code == 0x22u) {
                emit_load_i_w9();
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fadd_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code == 0x23u) {
                emit_load_i_w9();
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fmul_4s(VREG_UP, vfs, VREG_SCR1);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fadd_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code == 0x24u) {
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fsub_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code == 0x25u) {
                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, q)));
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fmul_4s(VREG_UP, vfs, VREG_SCR1);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fsub_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code == 0x26u) {
                emit_load_i_w9();
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fsub_4s(out_vr, vfs, VREG_SCR1);
            } else if (op_code == 0x27u) {
                emit_load_i_w9();
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                asm_.fmul_4s(VREG_UP, vfs, VREG_SCR1);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fsub_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code == 0x28u) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fadd_4s(out_vr, vfs, vft);
            } else if (op_code == 0x29u) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fmul_4s(VREG_UP, vfs, vft);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fadd_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code == 0x2Au) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fmul_4s(out_vr, vfs, vft);
            } else if (op_code == 0x2Cu) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fsub_4s(out_vr, vfs, vft);
            } else if (op_code == 0x2Du) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.fmul_4s(VREG_UP, vfs, vft);
                if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                asm_.fsub_4s(out_vr, VREG_ACC, VREG_UP);
            } else if (op_code == 0x2Eu) {
                const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                asm_.ext_16b(VREG_UP, vfs, vfs, 4);
                asm_.ins_s_elem(VREG_UP, 2, vfs, 0);
                asm_.ins_s_elem(VREG_LO, 0, vft, 2);
                asm_.ins_s_elem(VREG_LO, 1, vft, 0);
                asm_.ins_s_elem(VREG_LO, 2, vft, 1);
                asm_.fmul_4s(VREG_UP, VREG_UP, VREG_LO);
                if (!to_acc) {
                    if (need_madd_mid_clamp && !skip_clamp) emit_clamp_4s(VREG_UP);
                    asm_.fsub_4s(VREG_UP, VREG_ACC, VREG_UP);
                }
                up_dest_mask = 0xEu;
            } else {
                up_is_fmac    = false;
                up_writes_acc = false;
                up_writes_vf  = false;
                return;
            }

            if (up_is_fmac) {
                if (dir_vr >= 0) {
                    if (!skip_clamp) emit_clamp_4s(out_vr);
                    up_writes_acc = false;
                    up_writes_vf  = false;
                } else if (skip_clamp) {
                    // Finite inputs under RZ|FZ -> 0 clamps, 0 MAC/sticky flags needed!
                } else {
                    emit_fmac_finish(up_dest_mask);
                }
            }
        };

        auto emit_ps2_max_min = [&](uint32_t va, uint32_t vb, bool is_max, uint32_t dst_vr) {
            asm_.sshr_4s_31(VREG_LO, va);
            asm_.ushr_4s_1(VREG_LO, VREG_LO);
            asm_.eor_v(dst_vr, va, VREG_LO);

            asm_.sshr_4s_31(VREG_LO, vb);
            asm_.ushr_4s_1(VREG_LO, VREG_LO);
            asm_.eor_v(VREG_SCR1, vb, VREG_LO);

            if (is_max) asm_.smax_4s(dst_vr, dst_vr, VREG_SCR1);
            else        asm_.smin_4s(dst_vr, dst_vr, VREG_SCR1);

            asm_.sshr_4s_31(VREG_LO, dst_vr);
            asm_.ushr_4s_1(VREG_LO, VREG_LO);
            asm_.eor_v(dst_vr, dst_vr, VREG_LO);
        };

        if (u_func < 0x3Cu) {
            if (u_func >= 0x10u && u_func <= 0x17u) { // MAXbc / MINIbc
                const bool     is_max = (u_func <= 0x13u);
                const uint32_t bc     = u_func & 3u;
                const uint32_t vfs    = get_vf(u_fs, VREG_SCR0);
                const int      dir_vr = can_direct_write_upper(u_fd, false);
                const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;
                if (u_ft == 0u) {
                    if (bc < 3u) {
                        // MAX/MINI against vf0.x/y/z (+0.0f): 2-insn exact bit-op!
                        asm_.sshr_4s_31(VREG_SCR1, vfs);
                        if (is_max) asm_.bic_v(out_vr, vfs, VREG_SCR1);
                        else        asm_.and_v(out_vr, vfs, VREG_SCR1);
                    } else {
                        // MAX/MINI against vf0.w (+1.0f, sign==0): 1-insn exact SMAX/SMIN!
                        asm_.dup_4s_elem(VREG_SCR1, VREG_VF0, 3u);
                        if (is_max) asm_.smax_4s(out_vr, vfs, VREG_SCR1);
                        else        asm_.smin_4s(out_vr, vfs, VREG_SCR1);
                    }
                } else {
                    const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                    asm_.dup_4s_elem(VREG_SCR1, vft, bc);
                    if (u_fs == 0u) {
                        if (is_max) asm_.smax_4s(out_vr, VREG_VF0, VREG_SCR1);
                        else        asm_.smin_4s(out_vr, VREG_VF0, VREG_SCR1);
                    } else {
                        emit_ps2_max_min(vfs, VREG_SCR1, is_max, out_vr);
                    }
                }
                up_writes_vf = (dir_vr < 0) && (u_fd != 0u);
                up_dst_reg   = u_fd;
            } else if (u_func == 0x1Du || u_func == 0x1Fu) { // MAXi / MINIi
                const bool     is_max = (u_func == 0x1Du);
                const uint32_t vfs    = get_vf(u_fs, VREG_SCR0);
                const int      dir_vr = can_direct_write_upper(u_fd, false);
                const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;
                emit_load_i_w9();
                asm_.dup_4s_gpr(VREG_SCR1, 9);
                const bool nonneg_known = (u_fs == 0u) ||
                                          (an_.pc_i_known[idx] != 0u && (an_.pc_i_val[idx] & 0x80000000u) == 0u);
                if (nonneg_known) {
                    // Exact 1-insn SMAX/SMIN whenever either operand is non-negative (vf0 or +I)!
                    if (is_max) asm_.smax_4s(out_vr, vfs, VREG_SCR1);
                    else        asm_.smin_4s(out_vr, vfs, VREG_SCR1);
                } else {
                    emit_ps2_max_min(vfs, VREG_SCR1, is_max, out_vr);
                }
                up_writes_vf = (dir_vr < 0) && (u_fd != 0u);
                up_dst_reg   = u_fd;
            } else if (u_func == 0x2Bu || u_func == 0x2Fu) { // MAX / MINI
                const bool     is_max = (u_func == 0x2Bu);
                const uint32_t vfs    = get_vf(u_fs, VREG_SCR0);
                const int      dir_vr = can_direct_write_upper(u_fd, false);
                const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;
                if (u_fs == u_ft) {
                    // Self MAX/MINI (COD3 move idiom): 0 math!
                    asm_.mov_v(out_vr, vfs);
                } else {
                    const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                    if (u_fs == 0u || u_ft == 0u) {
                        if (is_max) asm_.smax_4s(out_vr, vfs, vft);
                        else        asm_.smin_4s(out_vr, vfs, vft);
                    } else {
                        const uint32_t mm_dst = (out_vr == vft) ? VREG_UP : out_vr;
                        emit_ps2_max_min(vfs, vft, is_max, mm_dst);
                        if (mm_dst != out_vr) asm_.mov_v(out_vr, mm_dst);
                    }
                }
                up_writes_vf = (dir_vr < 0) && (u_fd != 0u);
                up_dst_reg   = u_fd;
            } else {
                emit_upper_arith(u_func, false);
            }
        } else {
            const uint32_t sp2 = (u_fd << 2) | (u_func & 3u);
            if (sp2 >= 0x10u && sp2 <= 0x13u) {
                static constexpr uint32_t kItofScaleBits[4] = {
                    0x3F800000u, 0x3D800000u, 0x39800000u, 0x38000000u
                };
                const uint32_t vfs    = get_vf(u_fs, VREG_SCR0);
                const int      dir_vr = can_direct_write_upper(u_ft, false);
                const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;
                asm_.scvtf_4s(out_vr, vfs);
                if (sp2 != 0x10u) {
                    asm_.mov_imm32(9, kItofScaleBits[sp2 & 3u]);
                    asm_.dup_4s_gpr(VREG_SCR1, 9);
                    asm_.fmul_4s(out_vr, out_vr, VREG_SCR1);
                }
                up_writes_vf = (dir_vr < 0) && (u_ft != 0u);
                up_dst_reg   = u_ft;
            } else if (sp2 >= 0x14u && sp2 <= 0x17u) {
                static constexpr uint32_t kFtoiScaleBits[4] = {
                    0x3F800000u, 0x41800000u, 0x45800000u, 0x47000000u
                };
                const uint32_t vfs    = get_vf(u_fs, VREG_SCR0);
                const int      dir_vr = can_direct_write_upper(u_ft, false);
                const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;
                uint32_t v_in = vfs;
                if (sp2 != 0x14u) {
                    asm_.mov_imm32(9, kFtoiScaleBits[sp2 & 3u]);
                    asm_.dup_4s_gpr(VREG_SCR1, 9);
                    asm_.fmul_4s(VREG_SCR0, vfs, VREG_SCR1);
                    v_in = VREG_SCR0;
                }
                // PS2-accurate FTOI0/4/12/15 overflow (matches vu_interp.cpp:144-150, zero branches):
                // ARM64 fcvtzs already maps <= -2^31 and -Inf to 0x80000000; catch >= +2^31, +Inf,
                // and NaN via (+2^31 > v_in) mask and select 0x80000000 for out-of-range lanes.
                asm_.ldr_q(VREG_SCR1, REG_MASKTBL, kTblOffFtoiLimit);
                asm_.fcmgt_4s(VREG_SCR1, VREG_SCR1, v_in);        // VREG_SCR1 = (+2^31 > v_in) ? ~0 : 0
                asm_.fcvtzs_4s(VREG_SCR0, v_in);                  // VREG_SCR0 = trunc(v_in)
                asm_.ldr_q(out_vr, REG_MASKTBL, kTblOffSignMask); // out_vr    = 0x80000000
                asm_.bit_v(out_vr, VREG_SCR0, VREG_SCR1);         // out_vr    = in_range ? VREG_SCR0 : 0x80000000
                up_writes_vf = (dir_vr < 0) && (u_ft != 0u);
                up_dst_reg   = u_ft;
            } else if (sp2 == 0x1Du) { // ABS — ARMv8 FABS is pure bitwise sign-clear (preserves denormals & NaNs!)
                const uint32_t vfs    = get_vf(u_fs, VREG_SCR0);
                const int      dir_vr = can_direct_write_upper(u_ft, false);
                const uint32_t out_vr = (dir_vr >= 0) ? static_cast<uint32_t>(dir_vr) : VREG_UP;
                asm_.fabs_4s(out_vr, vfs);
                up_writes_vf = (dir_vr < 0) && (u_ft != 0u);
                up_dst_reg   = u_ft;
            } else if (sp2 == 0x1Fu) { // CLIPw.xyz — inline packed-4-lane branchless NEON (0 branches, 0 BL/RET!)
                const uint32_t vfs = get_vf(u_fs, VREG_SCR0);
                asm_.mov_v(VREG_SCR0, vfs);
                if (u_ft != u_fs) {
                    const uint32_t vft = get_vf(u_ft, VREG_SCR1);
                    asm_.ins_s_elem(VREG_SCR0, 3, vft, 3); // v30 = [fs.x, fs.y, fs.z, ft.w]
                }
                // Single-pass 4-lane IEEE-754 sanitize (flush subnormals -> signed zero, clamp Inf/NaN -> sign|FMAX)
                asm_.ldr_q(31, REG_MASKTBL, kTblOffExpMask);
                asm_.ldr_q(29, REG_MASKTBL, kTblOffSignMask);
                asm_.and_v(28, 30, 31);          // exp
                asm_.and_v(29, 30, 29);          // sign
                asm_.cmeq_4s(31, 28, 31);        // is_inf
                asm_.cmeq_4s_zero(28, 28);       // is_sub
                asm_.bit_v(30, 29, 28);          // flush subnormals -> signed zero
                asm_.orr_v(29, 29, VREG_FMAX);   // sign | FMAX
                asm_.bit_v(30, 29, 31);          // clamp Inf/NaN -> sign | FMAX

                // Broadcast sanitized ft.w, compare fs.xyz against +-|w|, collapse 6-bit judgment
                asm_.dup_4s_elem(31, 30, 3);     // v31 = splat(w)
                asm_.fabs_4s(31, 31);            // v31 = +|w|
                asm_.fneg_4s(28, 31);            // v28 = -|w|
                asm_.fcmgt_4s(29, 30, 31);       // fs > +|w|
                asm_.fcmgt_4s(28, 28, 30);       // fs < -|w|
                asm_.ldr_q(31, REG_MASKTBL, kTblOffClipPosBits); // {1, 4, 16, 0}
                asm_.and_v(29, 29, 31);
                asm_.add_4s(31, 31, 31);                         // {2, 8, 32, 0}
                asm_.and_v(28, 28, 31);
                asm_.orr_v(29, 29, 28);
                asm_.addv_4s(29, 29);
                asm_.umov_w_s(9, 29, 0);

                const uint32_t c_off = static_cast<uint32_t>(offsetof(VuState, clip_pipe));
                asm_.ldr_w(10, REG_STATE, c_off);
                asm_.lsl_w(10, 10, 6);
                asm_.orr_w(10, 10, 9);
                asm_.and_w_mask_imm(10, 10, 24u);
                asm_.str_w(10, REG_STATE, c_off);
            } else if (sp2 == 0x2Fu) {
            } else {
                emit_upper_arith(sp2, true);
            }
        }

        // --------------------------------------------------------------------
        // 2. Evaluate LOWER instruction (or I-bit) reading OLD state!
        // --------------------------------------------------------------------
        bool     lo_writes_vf = false;
        uint32_t lo_dst_vf    = 0;
        uint32_t lo_dest_mask = 0;
        bool     lo_writes_vi = false;
        uint32_t lo_dst_vi    = 0;
        bool     lo_do_xgkick = false;

        auto call_lower_helper = [&](uint64_t fn_addr, bool save_w12 = false, int ret_dst_wreg = -1) {
            const bool save_up = up_writes_vf || up_writes_acc;
            if (save_up)  asm_.str_q(VREG_UP, 31, kOffUpSave);
            if (save_w12) asm_.str_w(12, 31, kOffViTmp);
            emit_c_call(fn_addr, true, ret_dst_wreg);
            if (save_w12) asm_.ldr_w(12, 31, kOffViTmp);
            if (save_up)  asm_.ldr_q(VREG_UP, 31, kOffUpSave);
        };

        auto emit_dmem_load_q = [&](bool save_w12_on_peer) {
            if (!vu0_peer_check_) {
                qaddr_to_dmem_off(9);
                asm_.ldr_q_reg(VREG_LO, REG_DMEM, 9);
                return;
            }
            const size_t slow_br = asm_.pos();
            asm_.nop();
            qaddr_to_dmem_off(9);
            asm_.ldr_q_reg(VREG_LO, REG_DMEM, 9);
            const size_t done_br = asm_.pos();
            asm_.nop();
            const int32_t slow_rel = static_cast<int32_t>(asm_.pos() - slow_br);
            asm_.patch(slow_br, 0x37000000u | (10u << 19) | ((static_cast<uint32_t>(slow_rel) & 0x3FFFu) << 5) | 9u);
            spill_cached_vis();
            asm_.mov_x(0, REG_STATE);
            asm_.mov_w(1, 9);
            asm_.add_x_imm(2, 31, kOffPeerTmp);
            call_lower_helper(reinterpret_cast<uint64_t>(&jit_helper_vu0_peer_load), save_w12_on_peer);
            asm_.ldr_q(VREG_LO, 31, kOffPeerTmp);
            const int32_t done_rel = static_cast<int32_t>(asm_.pos() - done_br);
            asm_.patch(done_br, 0x14000000u | (static_cast<uint32_t>(done_rel) & 0x03FFFFFFu));
        };

        // Zero-RMW DMEM store helper (expects byte offset in w9/x9, zero-extended):
        // Eliminates 128-bit read + kDestMaskTable load + BIT on .x/.y/.z/.w/.xy/.zw/.xyz partial SQ/SQI/SQD!
        auto emit_sq_fast = [&](uint32_t vfs, uint32_t dest) {
            if (dest == 0xFu) {
                asm_.str_q_reg(vfs, REG_DMEM, 9);
            } else if (dest == 0xCu) { // .xy: single 64-bit store (0 reads!)
                asm_.str_d_reg(vfs, REG_DMEM, 9);
            } else if (dest == 0x8u) { // .x: single 32-bit store (0 reads!)
                asm_.str_s_reg(vfs, REG_DMEM, 9);
            } else if (dest == 0x4u || dest == 0x2u || dest == 0x1u) { // .y / .z / .w: 0 DMEM reads!
                const uint32_t lane = (dest == 0x4u) ? 1u : ((dest == 0x2u) ? 2u : 3u);
                asm_.add_x(9, REG_DMEM, 9);
                asm_.dup_s_elem(VREG_SCR1, vfs, lane);
                asm_.str_s(VREG_SCR1, 9, lane * 4u);
            } else if (dest == 0x3u) { // .zw: single 64-bit store at +8 (0 reads!)
                asm_.add_x(9, REG_DMEM, 9);
                asm_.dup_d_elem(VREG_SCR1, vfs, 1u);
                asm_.str_d(VREG_SCR1, 9, 8u);
            } else if (dest == 0xEu) { // .xyz: 64-bit .xy + 32-bit .z (0 reads!)
                asm_.add_x(9, REG_DMEM, 9);
                asm_.str_d(vfs, 9, 0u);
                asm_.dup_s_elem(VREG_SCR1, vfs, 2u);
                asm_.str_s(VREG_SCR1, 9, 8u);
            } else {
                asm_.ldr_q_reg(VREG_LO, REG_DMEM, 9);
                asm_.ldr_q(VREG_SCR1, REG_MASKTBL, dest * 16u);
                asm_.bit_v(VREG_LO, vfs, VREG_SCR1);
                asm_.str_q_reg(VREG_LO, REG_DMEM, 9);
            }
        };

        auto emit_dmem_store_q = [&](uint32_t fs_reg, uint32_t dest, bool save_w12_on_peer) {
            if (dest == 0u) return;
            const uint32_t vfs = get_vf(fs_reg, VREG_SCR0);
            if (!vu0_peer_check_) {
                qaddr_to_dmem_off(9);
                emit_sq_fast(vfs, dest);
                return;
            }
            const size_t slow_br = asm_.pos();
            asm_.nop();
            qaddr_to_dmem_off(9);
            emit_sq_fast(vfs, dest);
            const size_t done_br = asm_.pos();
            asm_.nop();
            const int32_t slow_rel = static_cast<int32_t>(asm_.pos() - slow_br);
            asm_.patch(slow_br, 0x37000000u | (10u << 19) | ((static_cast<uint32_t>(slow_rel) & 0x3FFFu) << 5) | 9u);
            spill_cached_vis();
            asm_.str_q(vfs, 31, kOffPeerTmp);
            asm_.mov_x(0, REG_STATE);
            asm_.mov_w(1, 9);
            asm_.add_x_imm(2, 31, kOffPeerTmp);
            asm_.movz_w(3, static_cast<uint16_t>(dest));
            call_lower_helper(reinterpret_cast<uint64_t>(&jit_helper_vu0_peer_store), save_w12_on_peer);
            const int32_t done_rel = static_cast<int32_t>(asm_.pos() - done_br);
            asm_.patch(done_br, 0x14000000u | (static_cast<uint32_t>(done_rel) & 0x03FFFFFFu));
        };

        auto emit_dmem_ilw = [&](uint32_t dest) {
            uint32_t lane_off = 0u;
            if (dest & 8u) lane_off = 0u;
            else if (dest & 4u) lane_off = 4u;
            else if (dest & 2u) lane_off = 8u;
            else lane_off = 12u;

            if (!vu0_peer_check_) {
                qaddr_to_dmem_off(9);
                asm_.add_x(9, REG_DMEM, 9);
                asm_.ldrh(12, 9, lane_off);
                return;
            }
            const size_t slow_br = asm_.pos();
            asm_.nop();
            qaddr_to_dmem_off(9);
            asm_.add_x(9, REG_DMEM, 9);
            asm_.ldrh(12, 9, lane_off);
            const size_t done_br = asm_.pos();
            asm_.nop();
            const int32_t slow_rel = static_cast<int32_t>(asm_.pos() - slow_br);
            asm_.patch(slow_br, 0x37000000u | (10u << 19) | ((static_cast<uint32_t>(slow_rel) & 0x3FFFu) << 5) | 9u);
            spill_cached_vis();
            asm_.mov_x(0, REG_STATE);
            asm_.mov_w(1, 9);
            asm_.movz_w(2, static_cast<uint16_t>(dest));
            call_lower_helper(reinterpret_cast<uint64_t>(&jit_helper_vu0_peer_ilw), false, 12);
            const int32_t done_rel = static_cast<int32_t>(asm_.pos() - done_br);
            asm_.patch(done_br, 0x14000000u | (static_cast<uint32_t>(done_rel) & 0x03FFFFFFu));
        };

        auto emit_dmem_isw = [&](uint32_t it_reg, uint32_t dest) {
            if (dest == 0u) return;
            if (!vu0_peer_check_) {
                qaddr_to_dmem_off(9);
                asm_.add_x(9, REG_DMEM, 9);
                load_vi(10, it_reg);
                if (dest & 8u) asm_.str_w(10, 9, 0u);
                if (dest & 4u) asm_.str_w(10, 9, 4u);
                if (dest & 2u) asm_.str_w(10, 9, 8u);
                if (dest & 1u) asm_.str_w(10, 9, 12u);
                return;
            }
            const size_t slow_br = asm_.pos();
            asm_.nop();
            qaddr_to_dmem_off(9);
            asm_.add_x(9, REG_DMEM, 9);
            load_vi(10, it_reg);
            if (dest & 8u) asm_.str_w(10, 9, 0u);
            if (dest & 4u) asm_.str_w(10, 9, 4u);
            if (dest & 2u) asm_.str_w(10, 9, 8u);
            if (dest & 1u) asm_.str_w(10, 9, 12u);
            const size_t done_br = asm_.pos();
            asm_.nop();
            const int32_t slow_rel = static_cast<int32_t>(asm_.pos() - slow_br);
            asm_.patch(slow_br, 0x37000000u | (10u << 19) | ((static_cast<uint32_t>(slow_rel) & 0x3FFFu) << 5) | 9u);
            spill_cached_vis();
            load_vi(10, it_reg);
            asm_.mov_x(0, REG_STATE);
            asm_.mov_w(1, 9);
            asm_.movz_w(2, static_cast<uint16_t>(dest));
            asm_.mov_w(3, 10);
            call_lower_helper(reinterpret_cast<uint64_t>(&jit_helper_vu0_peer_isw), false);
            const int32_t done_rel = static_cast<int32_t>(asm_.pos() - done_br);
            asm_.patch(done_br, 0x14000000u | (static_cast<uint32_t>(done_rel) & 0x03FFFFFFu));
        };

        if (i_bit) {
            asm_.mov_imm32(9, lo);
            asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, i)));
        } else {
            const uint32_t op7  = lo >> 25;
            const uint32_t dest = (lo >> 21) & 0xFu;
            const uint32_t it   = (lo >> 16) & 0xFu;
            const uint32_t ft   = (lo >> 16) & 0x1Fu;
            const uint32_t is   = (lo >> 11) & 0xFu;
            const uint32_t fs   = (lo >> 11) & 0x1Fu;
            const uint32_t id   = (lo >> 6)  & 0xFu;
            const uint32_t fsf  = (lo >> 21) & 3u;
            const uint32_t ftf  = (lo >> 23) & 3u;

            switch (op7) {
                case 0x00u: { // LQ
                    if (!vu0_peer_check_) {
                        compute_dmem_off(9, is, sign_ext11(lo));
                        const bool direct_lq = (ft != 0u && ft != up_dst_reg && dest == 0xFu && an_.vf_to_vreg[ft] >= 0);
                        if (direct_lq) {
                            asm_.ldr_q_reg(static_cast<uint32_t>(an_.vf_to_vreg[ft]), REG_DMEM, 9);
                        } else {
                            asm_.ldr_q_reg(VREG_LO, REG_DMEM, 9);
                            lo_writes_vf = (ft != 0u);
                            lo_dst_vf    = ft;
                            lo_dest_mask = dest;
                        }
                    } else {
                        compute_qaddr(9, is, sign_ext11(lo));
                        emit_dmem_load_q(false);
                        lo_writes_vf = (ft != 0u);
                        lo_dst_vf    = ft;
                        lo_dest_mask = dest;
                    }
                    break;
                }
                case 0x01u: { // SQ (zero-RMW partial store helper!)
                    if (!vu0_peer_check_) {
                        if (dest != 0u) {
                            const uint32_t vfs = get_vf(fs, VREG_SCR0);
                            compute_dmem_off(9, it, sign_ext11(lo));
                            emit_sq_fast(vfs, dest);
                        }
                    } else {
                        compute_qaddr(9, it, sign_ext11(lo));
                        emit_dmem_store_q(fs, dest, false);
                    }
                    break;
                }
                case 0x04u: { // ILW (16-bit ldrh already zero-extended -> direct write, 0 uxth!)
                    if (it != 0u && dest != 0u) {
                        if (!vu0_peer_check_) {
                            uint32_t lane_off = 12u;
                            if (dest & 8u) lane_off = 0u;
                            else if (dest & 4u) lane_off = 4u;
                            else if (dest & 2u) lane_off = 8u;
                            compute_dmem_off(9, is, sign_ext11(lo));
                            asm_.add_x(9, REG_DMEM, 9);
                            const int8_t dst_m = an_.vi_to_wreg[it];
                            if (dst_m >= 0) {
                                asm_.ldrh(static_cast<uint32_t>(dst_m), 9, lane_off);
                            } else {
                                asm_.ldrh(12, 9, lane_off);
                                lo_writes_vi = true;
                                lo_dst_vi    = it;
                            }
                        } else {
                            compute_qaddr(9, is, sign_ext11(lo));
                            emit_dmem_ilw(dest);
                            lo_writes_vi = true;
                            lo_dst_vi    = it;
                        }
                    }
                    break;
                }
                case 0x05u: { // ISW
                    if (dest != 0u) {
                        if (!vu0_peer_check_) {
                            compute_dmem_off(9, is, sign_ext11(lo));
                            asm_.add_x(9, REG_DMEM, 9);
                            load_vi(10, it);
                            if (dest & 8u) asm_.str_w(10, 9, 0u);
                            if (dest & 4u) asm_.str_w(10, 9, 4u);
                            if (dest & 2u) asm_.str_w(10, 9, 8u);
                            if (dest & 1u) asm_.str_w(10, 9, 12u);
                        } else {
                            compute_qaddr(9, is, sign_ext11(lo));
                            emit_dmem_isw(it, dest);
                        }
                    }
                    break;
                }
                case 0x08u: { // IADDIU (1-insn direct movz when is==0; direct write + 1 uxth when cached!)
                    if (it != 0u) {
                        const uint32_t imm15 = (((lo >> 21) & 0xFu) << 11) | (lo & 0x7FFu);
                        const int8_t dst_m = an_.vi_to_wreg[it];
                        if (is == 0u) {
                            if (dst_m >= 0) {
                                asm_.movz_w(static_cast<uint32_t>(dst_m), static_cast<uint16_t>(imm15));
                            } else {
                                asm_.movz_w(12, static_cast<uint16_t>(imm15));
                                lo_writes_vi = true; lo_dst_vi = it;
                            }
                        } else {
                            const uint32_t rs = get_vi(is, 12);
                            const uint32_t wd = (dst_m >= 0) ? static_cast<uint32_t>(dst_m) : 12u;
                            if (imm15 < 4096u) {
                                asm_.add_w_imm(wd, rs, imm15);
                            } else {
                                asm_.movz_w(10, static_cast<uint16_t>(imm15));
                                asm_.add_w(wd, rs, 10);
                            }
                            if (dst_m >= 0) asm_.uxth_w(wd, wd);
                            else            { lo_writes_vi = true; lo_dst_vi = it; }
                        }
                    }
                    break;
                }
                case 0x09u: { // ISUBIU (direct write + 1 uxth when cached!)
                    if (it != 0u) {
                        const uint32_t imm15 = (((lo >> 21) & 0xFu) << 11) | (lo & 0x7FFu);
                        const int8_t dst_m = an_.vi_to_wreg[it];
                        const uint32_t rs = get_vi(is, 12);
                        const uint32_t wd = (dst_m >= 0) ? static_cast<uint32_t>(dst_m) : 12u;
                        if (imm15 < 4096u) {
                            asm_.sub_w_imm(wd, rs, imm15);
                        } else {
                            asm_.movz_w(10, static_cast<uint16_t>(imm15));
                            asm_.sub_w(wd, rs, 10);
                        }
                        if (dst_m >= 0) asm_.uxth_w(wd, wd);
                        else            { lo_writes_vi = true; lo_dst_vi = it; }
                    }
                    break;
                }
                case 0x10u: { // FCEQ
                    const uint32_t imm24 = lo & 0xFFFFFFu;
                    asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, clip)));
                    asm_.mov_imm32(10, 0xFFFFFFu);
                    asm_.and_w(9, 9, 10);
                    asm_.mov_imm32(10, imm24);
                    asm_.cmp_w(9, 10);
                    asm_.cset_w(12, Arm64Asm::COND_EQ);
                    lo_writes_vi = true;
                    lo_dst_vi    = 1u;
                    break;
                }
                case 0x11u: { // FCSET
                    const uint32_t imm24 = lo & 0xFFFFFFu;
                    asm_.mov_imm32(9, imm24);
                    asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, clip)));
                    const uint32_t c_off = static_cast<uint32_t>(offsetof(VuState, clip_pipe));
                    asm_.str_w(9, REG_STATE, c_off + 0u);
                    asm_.str_w(9, REG_STATE, c_off + 4u);
                    asm_.str_w(9, REG_STATE, c_off + 8u);
                    asm_.str_w(9, REG_STATE, c_off + 12u);
                    break;
                }
                case 0x12u: { // FCAND
                    const uint32_t imm24 = lo & 0xFFFFFFu;
                    asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, clip)));
                    asm_.mov_imm32(10, imm24);
                    asm_.and_w(9, 9, 10);
                    asm_.cmp_w_imm(9, 0u);
                    asm_.cset_w(12, Arm64Asm::COND_NE);
                    lo_writes_vi = true;
                    lo_dst_vi    = 1u;
                    break;
                }
                case 0x13u: { // FCOR
                    const uint32_t imm24 = lo & 0xFFFFFFu;
                    asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, clip)));
                    asm_.mov_imm32(10, imm24);
                    asm_.orr_w(9, 9, 10);
                    asm_.mov_imm32(10, 0xFFFFFFu);
                    asm_.and_w(9, 9, 10);
                    asm_.cmp_w(9, 10);
                    asm_.cset_w(12, Arm64Asm::COND_EQ);
                    lo_writes_vi = true;
                    lo_dst_vi    = 1u;
                    break;
                }
                case 0x14u: { // FSEQ
                    if (it != 0u) {
                        const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, status)));
                        asm_.mov_imm32(10, 0xFFFu);
                        asm_.and_w(9, 9, 10);
                        asm_.cmp_w_imm(9, imm12);
                        asm_.cset_w(12, Arm64Asm::COND_EQ);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x15u: { // FSSET
                    const uint32_t imm12 = ((((lo >> 21) & 1u) << 11) | (lo & 0x7FFu)) & 0xFC0u;
                    asm_.mov_imm32(10, 0x3Fu);
                    asm_.mov_imm32(11, imm12);
                    const uint32_t st_off = static_cast<uint32_t>(offsetof(VuState, status));
                    asm_.ldr_w(9, REG_STATE, st_off);
                    asm_.and_w(9, 9, 10);
                    asm_.orr_w(9, 9, 11);
                    asm_.str_w(9, REG_STATE, st_off);
                    const uint32_t sp_off = static_cast<uint32_t>(offsetof(VuState, status_pipe));
                    for (uint32_t k = 0; k < 4u; ++k) {
                        asm_.ldr_w(9, REG_STATE, sp_off + k * 4u);
                        asm_.and_w(9, 9, 10);
                        asm_.orr_w(9, 9, 11);
                        asm_.str_w(9, REG_STATE, sp_off + k * 4u);
                    }
                    if (an_.needs_sticky_status) {
                        asm_.movz_x(9, 0u);
                        asm_.stp_x(9, 9, 31, kOffStickyVec);
                    }
                    break;
                }
                case 0x16u: { // FSAND
                    if (it != 0u) {
                        const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, status)));
                        asm_.mov_imm32(10, imm12);
                        asm_.and_w(12, 9, 10);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x17u: { // FSOR
                    if (it != 0u) {
                        const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, status)));
                        asm_.mov_imm32(10, imm12);
                        asm_.orr_w(12, 9, 10);
                        asm_.mov_imm32(10, 0xFFFu);
                        asm_.and_w(12, 12, 10);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x18u: { // FMEQ
                    if (it != 0u) {
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, mac)));
                        asm_.uxth_w(9, 9);
                        const uint32_t rs = get_vi(is, 10);
                        asm_.cmp_w(9, rs);
                        asm_.cset_w(12, Arm64Asm::COND_EQ);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x1Au: { // FMAND
                    if (it != 0u) {
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, mac)));
                        const uint32_t rs = get_vi(is, 10);
                        asm_.and_w(12, 9, rs);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x1Bu: { // FMOR
                    if (it != 0u) {
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, mac)));
                        const uint32_t rs = get_vi(is, 10);
                        asm_.orr_w(12, 9, rs);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x1Cu: { // FCGET
                    if (it != 0u) {
                        asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, clip)));
                        asm_.mov_imm32(10, 0xFFFu);
                        asm_.and_w(12, 9, 10);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x20u:
                    break;
                case 0x21u: { // BAL
                    if (it != 0u) {
                        const uint16_t ret_idx = static_cast<uint16_t>((idx + 2u) & (num_insns_ - 1u));
                        asm_.movz_w(12, ret_idx);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x24u: { // JR
                    const uint32_t rs = get_vi(is, REG_NEXTPC);
                    asm_.lsl_w(REG_NEXTPC, rs, 3);
                    asm_.mov_imm32(10, state_.micro_mask);
                    asm_.and_w(REG_NEXTPC, REG_NEXTPC, 10);
                    break;
                }
                case 0x25u: { // JALR
                    const uint32_t rs = get_vi(is, REG_NEXTPC);
                    asm_.lsl_w(REG_NEXTPC, rs, 3);
                    asm_.mov_imm32(10, state_.micro_mask);
                    asm_.and_w(REG_NEXTPC, REG_NEXTPC, 10);
                    if (it != 0u) {
                        const uint16_t ret_idx = static_cast<uint16_t>((idx + 2u) & (num_insns_ - 1u));
                        asm_.movz_w(12, ret_idx);
                        lo_writes_vi = true;
                        lo_dst_vi    = it;
                    }
                    break;
                }
                case 0x28u: case 0x29u:
                case 0x2Cu: case 0x2Du: case 0x2Eu: case 0x2Fu: {
                    if (eval_branch_cond_into_w14) {
                        if (op7 == 0x28u || op7 == 0x29u) {
                            const uint32_t rt = get_vi(it, 9);
                            const uint32_t rs = get_vi(is, 10);
                            asm_.cmp_w(rt, rs);
                            asm_.cset_w(14, (op7 == 0x28u) ? Arm64Asm::COND_EQ : Arm64Asm::COND_NE);
                        } else {
                            const uint32_t rs = get_vi(is, 9);
                            asm_.sxth_w(9, rs);
                            asm_.cmp_w_imm(9, 0u);
                            uint32_t cc = Arm64Asm::COND_LT;
                            if (op7 == 0x2Du) cc = Arm64Asm::COND_GT;
                            else if (op7 == 0x2Eu) cc = Arm64Asm::COND_LE;
                            else if (op7 == 0x2Fu) cc = Arm64Asm::COND_GE;
                            asm_.cset_w(14, cc);
                        }
                    }
                    break;
                }
                case 0x40u: {
                    const uint32_t func = lo & 0x3Fu;
                    if (func < 0x3Cu) {
                        switch (func) {
                            case 0x30u: // IADD
                                if (id != 0u) {
                                    const uint32_t rs = get_vi(is, 12);
                                    const uint32_t rt = get_vi(it, 10);
                                    const int8_t dst_m = an_.vi_to_wreg[id];
                                    const uint32_t wd = (dst_m >= 0) ? static_cast<uint32_t>(dst_m) : 12u;
                                    asm_.add_w(wd, rs, rt);
                                    if (dst_m >= 0) asm_.uxth_w(wd, wd);
                                    else            { lo_writes_vi = true; lo_dst_vi = id; }
                                }
                                break;
                            case 0x31u: // ISUB
                                if (id != 0u) {
                                    const uint32_t rs = get_vi(is, 12);
                                    const uint32_t rt = get_vi(it, 10);
                                    const int8_t dst_m = an_.vi_to_wreg[id];
                                    const uint32_t wd = (dst_m >= 0) ? static_cast<uint32_t>(dst_m) : 12u;
                                    asm_.sub_w(wd, rs, rt);
                                    if (dst_m >= 0) asm_.uxth_w(wd, wd);
                                    else            { lo_writes_vi = true; lo_dst_vi = id; }
                                }
                                break;
                            case 0x32u: // IADDI
                                if (it != 0u) {
                                    const int32_t imm5 = sign_ext5(lo >> 6);
                                    const uint32_t rs = get_vi(is, 12);
                                    const int8_t dst_m = an_.vi_to_wreg[it];
                                    const uint32_t wd = (dst_m >= 0) ? static_cast<uint32_t>(dst_m) : 12u;
                                    if (imm5 >= 0) asm_.add_w_imm(wd, rs, static_cast<uint32_t>(imm5));
                                    else asm_.sub_w_imm(wd, rs, static_cast<uint32_t>(-imm5));
                                    if (dst_m >= 0) asm_.uxth_w(wd, wd);
                                    else            { lo_writes_vi = true; lo_dst_vi = it; }
                                }
                                break;
                            case 0x34u: // IAND (both inputs already 16-bit -> direct write, 0 uxth!)
                                if (id != 0u) {
                                    const uint32_t rs = get_vi(is, 12);
                                    const uint32_t rt = get_vi(it, 10);
                                    const int8_t dst_m = an_.vi_to_wreg[id];
                                    if (dst_m >= 0) {
                                        asm_.and_w(static_cast<uint32_t>(dst_m), rs, rt);
                                    } else {
                                        asm_.and_w(12, rs, rt);
                                        lo_writes_vi = true; lo_dst_vi = id;
                                    }
                                }
                                break;
                            case 0x35u: // IOR (both inputs already 16-bit -> direct write, 0 uxth!)
                                if (id != 0u) {
                                    const uint32_t rs = get_vi(is, 12);
                                    const uint32_t rt = get_vi(it, 10);
                                    const int8_t dst_m = an_.vi_to_wreg[id];
                                    if (dst_m >= 0) {
                                        asm_.orr_w(static_cast<uint32_t>(dst_m), rs, rt);
                                    } else {
                                        asm_.orr_w(12, rs, rt);
                                        lo_writes_vi = true; lo_dst_vi = id;
                                    }
                                }
                                break;
                            default: break;
                        }
                    } else {
                        const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (func & 3u);
                        switch (sp2) {
                            case 0x30u: { // MOVE (skip completely on PS2 lower NOP = MOVE vf0, vf0!)
                                if (ft != 0u && dest != 0u) {
                                    const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                    if (ft != up_dst_reg && dest == 0xFu && an_.vf_to_vreg[ft] >= 0) {
                                        const uint32_t vd = static_cast<uint32_t>(an_.vf_to_vreg[ft]);
                                        if (vd != vfs) asm_.mov_v(vd, vfs);
                                    } else {
                                        asm_.mov_v(VREG_LO, vfs);
                                        lo_writes_vf = true; lo_dst_vf = ft; lo_dest_mask = dest;
                                    }
                                }
                                break;
                            }
                            case 0x31u: { // MR32 (skip dead writes to vf0 / dest==0)
                                if (ft != 0u && dest != 0u) {
                                    const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                    if (ft != up_dst_reg && dest == 0xFu && an_.vf_to_vreg[ft] >= 0) {
                                        asm_.ext_16b(static_cast<uint32_t>(an_.vf_to_vreg[ft]), vfs, vfs, 4);
                                    } else {
                                        asm_.ext_16b(VREG_LO, vfs, vfs, 4);
                                        lo_writes_vf = true; lo_dst_vf = ft; lo_dest_mask = dest;
                                    }
                                }
                                break;
                            }
                            case 0x34u: { // LQI
                                load_vi(9, is);
                                if (is != 0u) {
                                    asm_.add_w_imm(12, 9, 1u);
                                    lo_writes_vi = true; lo_dst_vi = is;
                                }
                                emit_dmem_load_q(is != 0u);
                                lo_writes_vf = (ft != 0u); lo_dst_vf = ft; lo_dest_mask = dest;
                                break;
                            }
                            case 0x35u: { // SQI
                                load_vi(9, it);
                                if (it != 0u) {
                                    asm_.add_w_imm(12, 9, 1u);
                                    lo_writes_vi = true; lo_dst_vi = it;
                                }
                                emit_dmem_store_q(fs, dest, it != 0u);
                                break;
                            }
                            case 0x36u: { // LQD
                                load_vi(12, is);
                                asm_.sub_w_imm(12, 12, 1u);
                                if (vu0_peer_check_) asm_.uxth_w(12, 12);
                                asm_.mov_w(9, 12);
                                emit_dmem_load_q(is != 0u);
                                lo_writes_vf = (ft != 0u); lo_dst_vf = ft; lo_dest_mask = dest;
                                if (is != 0u) { lo_writes_vi = true; lo_dst_vi = is; }
                                break;
                            }
                            case 0x37u: { // SQD
                                load_vi(12, it);
                                asm_.sub_w_imm(12, 12, 1u);
                                if (vu0_peer_check_) asm_.uxth_w(12, 12);
                                asm_.mov_w(9, 12);
                                emit_dmem_store_q(fs, dest, it != 0u);
                                if (it != 0u) { lo_writes_vi = true; lo_dst_vi = it; }
                                break;
                            }
                            case 0x38u: { // DIV — FP-domain zero-stack FZ=1|RZ fast stub (dedicated 1.0f/ub!)
                                const uint32_t vft = get_vf(ft, VREG_SCR1);
                                if (an_.needs_underflow_flag) {
                                    const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                    asm_.umov_w_s(11, vfs, fsf);
                                    asm_.umov_w_s(12, vft, ftf);
                                    asm_.bl_to(stubs_.fdiv_div);
                                } else if (fs == 0u && fsf == 3u) {
                                    asm_.dup_s_elem(31, vft, ftf);
                                    asm_.bl_to(an_.uses_mac_status ? stubs_.fdiv_inv_fz : stubs_.fdiv_inv_fz_nostat);
                                } else {
                                    const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                    asm_.dup_s_elem(30, vfs, fsf);
                                    asm_.dup_s_elem(31, vft, ftf);
                                    asm_.bl_to(an_.uses_mac_status ? stubs_.fdiv_div_fz : stubs_.fdiv_div_fz_nostat);
                                }
                                break;
                            }
                            case 0x39u: { // SQRT — FP-domain zero-stack FZ=1|RZ fast stub!
                                const uint32_t vft = get_vf(ft, VREG_SCR1);
                                if (an_.needs_underflow_flag) {
                                    asm_.umov_w_s(12, vft, ftf);
                                    asm_.bl_to(stubs_.fdiv_sqrt);
                                } else {
                                    asm_.dup_s_elem(31, vft, ftf);
                                    asm_.bl_to(an_.uses_mac_status ? stubs_.fdiv_sqrt_fz : stubs_.fdiv_sqrt_fz_nostat);
                                }
                                break;
                            }
                            case 0x3Au: { // RSQRT — FP-domain zero-stack FZ=1|RZ fast stub!
                                const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                const uint32_t vft = get_vf(ft, VREG_SCR1);
                                if (an_.needs_underflow_flag) {
                                    asm_.umov_w_s(11, vfs, fsf);
                                    asm_.umov_w_s(12, vft, ftf);
                                    asm_.bl_to(stubs_.fdiv_rsqrt);
                                } else {
                                    if (fs == 0u && fsf == 3u) asm_.fmov_s_1(30);
                                    else                       asm_.dup_s_elem(30, vfs, fsf);
                                    asm_.dup_s_elem(31, vft, ftf);
                                    asm_.bl_to(an_.uses_mac_status ? stubs_.fdiv_rsqrt_fz : stubs_.fdiv_rsqrt_fz_nostat);
                                }
                                break;
                            }
                            case 0x3Bu: // WAITQ
                                break;
                            case 0x3Cu: { // MFIR
                                if (it != 0u) {
                                    const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                    asm_.umov_w_s(12, vfs, fsf);
                                    lo_writes_vi = true; lo_dst_vi = it;
                                }
                                break;
                            }
                            case 0x3Du: {
                                const uint32_t rs = get_vi(is, 9);
                                asm_.sxth_w(9, rs);
                                asm_.dup_4s_gpr(VREG_LO, 9);
                                lo_writes_vf = (ft != 0u); lo_dst_vf = ft; lo_dest_mask = dest;
                                break;
                            }
                            case 0x3Eu: {
                                if (it != 0u && dest != 0u) {
                                    load_vi(9, is); emit_dmem_ilw(dest);
                                    lo_writes_vi = true; lo_dst_vi = it;
                                }
                                break;
                            }
                            case 0x3Fu: {
                                if (dest != 0u) {
                                    load_vi(9, is); emit_dmem_isw(it, dest);
                                }
                                break;
                            }
                            case 0x40u: {
                                const uint32_t r_off = static_cast<uint32_t>(offsetof(VuState, r));
                                asm_.ldr_w(9, REG_STATE, r_off);
                                asm_.lsr_w(10, 9, 4); asm_.lsr_w(11, 9, 22);
                                asm_.eor_w(10, 10, 11); asm_.movz_w(11, 1); asm_.and_w(10, 10, 11);
                                asm_.lsl_w(9, 9, 1); asm_.orr_w(9, 9, 10);
                                asm_.mov_imm32(10, 0x7FFFFFu); asm_.and_w(9, 9, 10);
                                asm_.mov_imm32(10, 0x3F800000u); asm_.orr_w(9, 9, 10);
                                asm_.str_w(9, REG_STATE, r_off);
                                asm_.dup_4s_gpr(VREG_LO, 9);
                                lo_writes_vf = (ft != 0u); lo_dst_vf = ft; lo_dest_mask = dest;
                                break;
                            }
                            case 0x41u: {
                                asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, r)));
                                asm_.dup_4s_gpr(VREG_LO, 9);
                                lo_writes_vf = (ft != 0u); lo_dst_vf = ft; lo_dest_mask = dest;
                                break;
                            }
                            case 0x42u: {
                                const uint32_t vfs = get_vf(fs, VREG_SCR0);
                                asm_.umov_w_s(9, vfs, fsf);
                                asm_.mov_imm32(10, 0x7FFFFFu); asm_.and_w(9, 9, 10);
                                asm_.mov_imm32(10, 0x3F800000u); asm_.orr_w(9, 9, 10);
                                asm_.str_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, r)));
                                break;
                            }
                            case 0x43u: {
                                const uint32_t r_off = static_cast<uint32_t>(offsetof(VuState, r));
                                const uint32_t vfs   = get_vf(fs, VREG_SCR0);
                                asm_.umov_w_s(9, vfs, fsf);
                                asm_.ldr_w(10, REG_STATE, r_off); asm_.eor_w(9, 9, 10);
                                asm_.mov_imm32(10, 0x7FFFFFu); asm_.and_w(9, 9, 10);
                                asm_.mov_imm32(10, 0x3F800000u); asm_.orr_w(9, 9, 10);
                                asm_.str_w(9, REG_STATE, r_off);
                                break;
                            }
                            case 0x64u: {
                                if (state_.is_vu1) {
                                    asm_.ldr_w(9, REG_STATE, static_cast<uint32_t>(offsetof(VuState, p)));
                                    asm_.dup_4s_gpr(VREG_LO, 9);
                                    lo_writes_vf = (ft != 0u); lo_dst_vf = ft; lo_dest_mask = dest;
                                }
                                break;
                            }
                            case 0x68u: {
                                if (state_.is_vu1 && it != 0u) {
                                    asm_.ldrh(12, REG_STATE, static_cast<uint32_t>(offsetof(VuState, top)));
                                    lo_writes_vi = true; lo_dst_vi = it;
                                }
                                break;
                            }
                            case 0x69u: {
                                if (it != 0u) {
                                    asm_.ldrh(12, REG_STATE, static_cast<uint32_t>(offsetof(VuState, itop)));
                                    lo_writes_vi = true; lo_dst_vi = it;
                                }
                                break;
                            }
                            case 0x6Cu: {
                                if (state_.is_vu1) {
                                    load_vi(13, is);
                                    lo_do_xgkick = true;
                                }
                                break;
                            }
                            case 0x70u: case 0x71u: case 0x72u: case 0x73u:
                            case 0x74u: case 0x75u: case 0x76u:
                            case 0x78u: case 0x79u: case 0x7Au:
                            case 0x7Cu: case 0x7Du: case 0x7Eu: {
                                if (state_.is_vu1) {
                                    spill_cached_vis();
                                    asm_.mov_x(0, REG_STATE);
                                    asm_.movz_w(1, static_cast<uint16_t>(sp2));
                                    asm_.movz_w(2, static_cast<uint16_t>(fs));
                                    asm_.movz_w(3, static_cast<uint16_t>(fsf));
                                    call_lower_helper(reinterpret_cast<uint64_t>(&jit_helper_efu), false,
                                                      static_cast<int>(REG_PDELAY));
                                }
                                break;
                            }
                            case 0x7Bu:
                                break;
                            default:
                                break;
                        }
                    }
                    break;
                }
                default:
                    break;
            }
        }

        // 3. Commit BOTH Upper and Lower writes simultaneously
        if (up_writes_acc) store_vf_masked(0, true, VREG_UP, up_dest_mask);
        if (up_writes_vf && up_dst_reg != 0u) store_vf_masked(up_dst_reg, false, VREG_UP, up_dest_mask);
        if (lo_writes_vf && lo_dst_vf != 0u) store_vf_masked(lo_dst_vf, false, VREG_LO, lo_dest_mask);
        if (lo_writes_vi && lo_dst_vi != 0u) store_vi(12, lo_dst_vi);

        // 4. Fire XGKICK if issued (pure-GPR MTGS ring fastpath; cold spill only on bail or wake!)
        if (lo_do_xgkick) {
            emit_xgkick_call();
        }
    }

    // Returns true iff delay slot at `d_idx` can overwrite caller-scratch w14 (only XGKICK/FDIV/EFU/VU0-peer).
    bool delay_slot_clobbers_w14(uint32_t d_idx) const noexcept {
        uint32_t dlo = 0u, dup = 0u;
        std::memcpy(&dlo, state_.micro_mem + (d_idx << 3), 4);
        std::memcpy(&dup, state_.micro_mem + (d_idx << 3) + 4u, 4);
        if ((dup & 0x80000000u) != 0u) return false;
        const uint32_t op7 = dlo >> 25;
        if (vu0_peer_check_ && (op7 == 0x00u || op7 == 0x01u || op7 == 0x04u || op7 == 0x05u)) return true;
        if (op7 == 0x40u && (dlo & 0x3Fu) >= 0x3Cu) {
            const uint32_t sp2 = (((dlo >> 6) & 0x1Fu) << 2) | (dlo & 3u);
            if (sp2 == 0x6Cu || (sp2 >= 0x38u && sp2 <= 0x3Au) || (sp2 >= 0x70u && sp2 <= 0x7Eu && sp2 != 0x7Bu)) {
                return true;
            }
            if (vu0_peer_check_ && (sp2 == 0x34u || sp2 == 0x35u || sp2 == 0x36u || sp2 == 0x37u ||
                                    sp2 == 0x3Eu || sp2 == 0x3Fu)) {
                return true;
            }
        }
        return false;
    }

    void emit_pc_block(uint32_t idx) {
        uint32_t lo = 0u, up = 0u;
        std::memcpy(&lo, state_.micro_mem + (idx << 3), 4);
        std::memcpy(&up, state_.micro_mem + (idx << 3) + 4u, 4);

        const bool i_bit = (up & 0x80000000u) != 0u;
        const bool e_bit = (up & 0x40000000u) != 0u;
        const uint32_t op7 = i_bit ? 0xFFu : (lo >> 25);

        const bool is_uncond_rel  = (op7 == 0x20u || op7 == 0x21u);
        const bool is_uncond_ind  = (op7 == 0x24u || op7 == 0x25u);
        const bool is_cond_branch = (op7 == 0x28u || op7 == 0x29u || (op7 >= 0x2Cu && op7 <= 0x2Fu));

        const uint32_t next_idx  = (idx + 1u) & (num_insns_ - 1u);
        const uint32_t after_idx = (idx + 2u) & (num_insns_ - 1u);

        if (e_bit) {
            const bool save_cond = is_cond_branch && delay_slot_clobbers_w14(next_idx);
            emit_single_cycle(idx, is_cond_branch, 2u);
            if (save_cond) asm_.str_w(14, 31, kOffBranchCond);
            emit_single_cycle(next_idx, false, 0u);
            if (is_uncond_rel) {
                const uint32_t tgt_idx = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns_ - 1u);
                asm_.mov_imm32(REG_NEXTPC, tgt_idx << 3);
            } else if (is_uncond_ind) {
            } else if (is_cond_branch) {
                const uint32_t tgt_idx = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns_ - 1u);
                if (save_cond) asm_.ldr_w(14, 31, kOffBranchCond);
                asm_.mov_imm32(REG_NEXTPC, after_idx << 3);
                const size_t skip_pos = asm_.pos();
                asm_.nop();
                asm_.mov_imm32(REG_NEXTPC, tgt_idx << 3);
                const int32_t skip_rel = static_cast<int32_t>(asm_.pos() - skip_pos);
                asm_.patch(skip_pos, 0x34000000u | ((static_cast<uint32_t>(skip_rel) & 0x7FFFFu) << 5) | 14u);
            } else {
                asm_.mov_imm32(REG_NEXTPC, after_idx << 3);
            }
            add_exit_fixup(asm_.pos(), FixupKind::B);
            asm_.nop();
            return;
        }

        if (is_uncond_rel) {
            const uint32_t tgt_idx = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns_ - 1u);
            emit_single_cycle(idx, false, 2u);
            emit_single_cycle(next_idx, false, 0u);
            if (tgt_idx <= idx) {
                // Hot path: cmp + b.lo tgt_idx (0 mov_imm32 on normal loop iterations!)
                asm_.cmp_w(REG_CYCLES, REG_MAXCYC);
                add_pc_fixup(asm_.pos(), tgt_idx, FixupKind::B_LO);
                asm_.nop();
                asm_.mov_imm32(REG_NEXTPC, tgt_idx << 3);
                add_exit_fixup(asm_.pos(), FixupKind::B);
                asm_.nop();
            } else {
                add_pc_fixup(asm_.pos(), tgt_idx, FixupKind::B);
                asm_.nop();
            }
            return;
        }

        if (is_uncond_ind) {
            emit_single_cycle(idx, false, 2u);
            emit_single_cycle(next_idx, false, 0u);
            asm_.cmp_w(REG_CYCLES, REG_MAXCYC);
            add_exit_fixup(asm_.pos(), FixupKind::B_HS);
            asm_.nop();
            asm_.lsr_w(9, REG_NEXTPC, 3);
            asm_.ldr_x_idx_lsl3(10, REG_JMPTBL, 9);
            asm_.br(10);
            return;
        }

        if (is_cond_branch) {
            const uint32_t tgt_idx = static_cast<uint32_t>(static_cast<int32_t>(idx + 1u) + sign_ext11(lo)) & (num_insns_ - 1u);
            const bool save_cond   = delay_slot_clobbers_w14(next_idx);
            emit_single_cycle(idx, true, 2u);
            if (save_cond) asm_.str_w(14, 31, kOffBranchCond);
            emit_single_cycle(next_idx, false, 0u);
            if (save_cond) asm_.ldr_w(14, 31, kOffBranchCond);

            if (tgt_idx <= idx && after_idx > idx) {
                // Lean hot loop backedge: CBZ w14, after_idx; CMP cycles, max; B.LO tgt_idx (3 insns, 0 stack, 0 mov!)
                add_pc_fixup(asm_.pos(), after_idx, FixupKind::CBZ_W14);
                asm_.nop();
                asm_.cmp_w(REG_CYCLES, REG_MAXCYC);
                add_pc_fixup(asm_.pos(), tgt_idx, FixupKind::B_LO);
                asm_.nop();
                asm_.mov_imm32(REG_NEXTPC, tgt_idx << 3);
                add_exit_fixup(asm_.pos(), FixupKind::B);
                asm_.nop();
            } else if (after_idx <= idx) {
                // Wrapping fallthrough (penultimate instruction): always enforce max_cycles on both successors!
                const size_t taken_fix = asm_.pos();
                asm_.nop(); // cbnz w14, taken
                asm_.cmp_w(REG_CYCLES, REG_MAXCYC);
                add_pc_fixup(asm_.pos(), after_idx, FixupKind::B_LO);
                asm_.nop();
                asm_.mov_imm32(REG_NEXTPC, after_idx << 3);
                add_exit_fixup(asm_.pos(), FixupKind::B);
                asm_.nop();
                const int32_t taken_rel = static_cast<int32_t>(asm_.pos() - taken_fix);
                asm_.patch(taken_fix, 0x35000000u | ((static_cast<uint32_t>(taken_rel) & 0x7FFFFu) << 5) | 14u);
                asm_.cmp_w(REG_CYCLES, REG_MAXCYC);
                add_pc_fixup(asm_.pos(), tgt_idx, FixupKind::B_LO);
                asm_.nop();
                asm_.mov_imm32(REG_NEXTPC, tgt_idx << 3);
                add_exit_fixup(asm_.pos(), FixupKind::B);
                asm_.nop();
            } else {
                add_pc_fixup(asm_.pos(), tgt_idx, FixupKind::CBNZ_W14);
                asm_.nop();
                add_pc_fixup(asm_.pos(), after_idx, FixupKind::B);
                asm_.nop();
            }
            return;
        }

        emit_single_cycle(idx, false, static_cast<uint32_t>(pc_cycle_add_[idx]));
        if (next_idx != idx + 1u) {
            asm_.mov_imm32(REG_NEXTPC, next_idx << 3);
            asm_.cmp_w(REG_CYCLES, REG_MAXCYC);
            add_exit_fixup(asm_.pos(), FixupKind::B_HS);
            asm_.nop();
            add_pc_fixup(asm_.pos(), next_idx, FixupKind::B);
            asm_.nop();
        }
    }

    Arm64Asm&               asm_;
    const VuState&          state_;
    const ProgramAnalysis&  an_;
    const SharedArenaStubs& stubs_;
    uint32_t                start_pc_;
    uint32_t                num_insns_;
    bool                    vu0_peer_check_       = false;
    bool                    has_xgkick_cold_      = false;
    size_t                  exit_word_off_        = 0;
    size_t                  fz_bail_word_off_     = 0;
    size_t                  xgkick_cold_word_off_ = 0;
    size_t                  jmptbl_patch_pos_     = SIZE_MAX;
    std::vector<uint8_t>    pc_cycle_add_;
    std::vector<Fixup>      fixups_;
};

} // namespace

// ============================================================================
// VuJitArm64::Impl
// ============================================================================

struct VuJitArm64::Impl {
    struct CachedBankHash {
        const uint8_t* micro_mem   = nullptr;
        uint64_t       micro_gen   = UINT64_MAX;
        uint64_t       word0       = 0;
        bool           has_peer    = false;
        uint64_t       bank_hash   = 0;
    };
    struct HashCacheSlot {
        uint64_t       entry_hash          = 0;
        bool           valid               = false;
        VuJitEntryFn   fn                  = nullptr;
        bool           is_interp_fallback  = false;
        bool           track_mac_status    = true;
        bool           track_clip          = true;
        bool           uses_q              = true;
        bool           uses_p              = true;
        uint16_t       fz_livein_no_u_mask = 0u;
        const uint8_t* no_ind_entry_ptr    = nullptr;
        uint32_t       no_ind_entry_len    = 0u;
    };

    uint8_t*         code_base = nullptr;
    size_t           code_cap  = 0;
    size_t           code_used = 0;
    SharedArenaStubs stubs{};

    CachedBankHash                   bank_hash_vu0{};
    CachedBankHash                   bank_hash_vu1{};
    std::array<FastCacheSlot, 512>   pc_fast_vu0{};
    std::array<FastCacheSlot, 2048>  pc_fast_vu1{};
    std::array<HashCacheSlot, 128>   hash_fast_vu0{};
    std::array<HashCacheSlot, 512>   hash_fast_vu1{};

    std::unordered_map<uint64_t, CompiledProgram> bank_cache;
    std::unordered_map<uint64_t, CompiledProgram> entry_cache;

    ~Impl() {
        release();
    }

    bool allocate(size_t bytes, uint64_t* xgkicks_ptr) {
        release();
        const size_t cap = std::max<size_t>(bytes, 4u * 1024u * 1024u);
        void* p = ::mmap(nullptr, cap, PROT_READ | PROT_WRITE | PROT_EXEC,
                         MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
        if (p == MAP_FAILED || !p) {
            return false;
        }
        code_base = static_cast<uint8_t*>(p);
        code_cap  = cap;

        bool stubs_ok = false;
        {
            JitWriteGuard wguard;
            stubs_ok = emit_shared_arena_stubs(code_base, code_cap, xgkicks_ptr, stubs);
        }
        if (!stubs_ok) {
            release();
            return false;
        }
        sys_icache_invalidate(code_base, stubs.reserved_bytes);

        clear_cache();
        return true;
    }

    void release() {
        clear_cache();
        if (code_base) {
            ::munmap(code_base, code_cap);
            code_base = nullptr;
            code_cap  = 0;
            code_used = 0;
            stubs     = SharedArenaStubs{};
        }
    }

    void clear_cache() {
        bank_hash_vu0 = CachedBankHash{};
        bank_hash_vu1 = CachedBankHash{};
        for (auto& s : pc_fast_vu0) s = FastCacheSlot{};
        for (auto& s : pc_fast_vu1) s = FastCacheSlot{};
        for (auto& s : hash_fast_vu0) s = HashCacheSlot{};
        for (auto& s : hash_fast_vu1) s = HashCacheSlot{};
        bank_cache.clear();
        entry_cache.clear();
        code_used = code_base ? stubs.reserved_bytes : 0u;
    }
};

VuJitArm64::VuJitArm64() : impl_(std::make_unique<Impl>()) {}

VuJitArm64::~VuJitArm64() {
    shutdown();
}

bool VuJitArm64::init(size_t code_buffer_bytes) {
    stats_ = VuStats{};
    return impl_->allocate(code_buffer_bytes, &stats_.xgkicks);
}

void VuJitArm64::shutdown() {
    if (impl_) impl_->release();
}

void VuJitArm64::reset() {
    stats_ = VuStats{};
    if (impl_) impl_->clear_cache();
}

void VuJitArm64::invalidate_all() {
    if (impl_) impl_->clear_cache();
}

uint32_t VuJitArm64::run_micro(VuState& s, uint32_t start_pc_bytes, uint32_t max_cycles) {
    stats_.micro_runs++;

    auto run_interp_fallback = [&](uint32_t pc_bytes) -> uint32_t {
        stats_.interp_runs++;
        VuInterp fallback;
        VuInterp& interp = interp_ ? *interp_ : fallback;
        const uint32_t cyc = interp.run_micro(s, pc_bytes, max_cycles);
        stats_.total_cycles += cyc;
        return cyc;
    };

    if (!enabled_ || !impl_ || !impl_->code_base) {
        return run_interp_fallback(start_pc_bytes);
    }

    const uint32_t pc     = start_pc_bytes & s.micro_mask & ~7u;
    const uint32_t pc_idx = pc >> 3;
    const bool     is_vu1 = (s.is_vu1 != 0u);

    if (__builtin_expect((s.vf[0].u[0] | s.vf[0].u[1] | s.vf[0].u[2] | s.vi[0]) != 0u ||
                         s.vf[0].u[3] != 0x3F800000u, 0)) {
        s.vf[0].u[0] = 0u;
        s.vf[0].u[1] = 0u;
        s.vf[0].u[2] = 0u;
        s.vf[0].u[3] = 0x3F800000u;
        s.vi[0]      = 0u;
    }
    s.pc         = pc;
    s.running    = 1u;
    s.vpu_stat  |= is_vu1 ? 0x100u : 0x1u;

    // Single direct per-PC L1 fast-cache lookup (jr=0 entries stay specialized micro-kernels;
    // jr=1 entries also populate pc_slot pointing to shared bank_cache -> zero bank_fast hijack!)
    FastCacheSlot& pc_slot = is_vu1 ? impl_->pc_fast_vu1[pc_idx & 2047u]
                                    : impl_->pc_fast_vu0[pc_idx & 511u];
    uint64_t pc_entry_word = 0ULL;
    std::memcpy(&pc_entry_word, s.micro_mem + pc, 8);

    VuJitEntryFn   fn                  = nullptr;
    bool           track_mac_status    = true;
    bool           track_clip          = true;
    bool           slot_uses_q         = true;
    bool           slot_uses_p         = true;
    uint16_t       fz_livein_no_u_mask = 0u;
    const uint8_t* no_ind_entry_ptr    = nullptr;
    uint32_t       no_ind_entry_len    = 0u;

    if (__builtin_expect(s.micro_gen != 0u && pc_slot.micro_gen == s.micro_gen &&
                         pc_slot.micro_mem == s.micro_mem && pc_slot.entry_word == pc_entry_word &&
                         (pc_slot.fn || pc_slot.is_interp_fallback), 1)) {
        if (__builtin_expect(pc_slot.is_interp_fallback, 0)) return run_interp_fallback(pc);
        fn                  = pc_slot.fn;
        track_mac_status    = pc_slot.track_mac_status;
        track_clip          = pc_slot.track_clip;
        slot_uses_q         = pc_slot.uses_q;
        slot_uses_p         = pc_slot.uses_p;
        fz_livein_no_u_mask = pc_slot.fz_livein_no_u_mask;
        no_ind_entry_ptr    = pc_slot.no_ind_entry_ptr;
        no_ind_entry_len    = pc_slot.no_ind_entry_len;
        stats_.jit_hits++;
    } else {
        const bool has_vu0_peer = (!is_vu1 && s.vu1_peer != nullptr);
        Impl::CachedBankHash& bh = is_vu1 ? impl_->bank_hash_vu1 : impl_->bank_hash_vu0;
        uint64_t word0 = 0ULL;
        std::memcpy(&word0, s.micro_mem, 8);
        uint64_t bank_hash = 0ULL;
        if (__builtin_expect(s.micro_gen > 1u && bh.micro_gen == s.micro_gen &&
                             bh.micro_mem == s.micro_mem && bh.word0 == word0 &&
                             bh.has_peer == has_vu0_peer, 1)) {
            bank_hash = bh.bank_hash;
        } else {
            bank_hash = hash_micro_bank(s.micro_mem, s.micro_size, is_vu1, has_vu0_peer);
            if (s.micro_gen > 1u) {
                bh = Impl::CachedBankHash{s.micro_mem, s.micro_gen, word0, has_vu0_peer, bank_hash};
            }
        }
        const uint64_t entry_hash = mix_entry_hash(bank_hash, pc);

        // L1.5 direct-mapped (bank_hash, pc) cache: O(1) hit across recurring COD3 MPG overlays
        // with ZERO unordered_map::find() and ZERO entry_reaches_indirect()!
        Impl::HashCacheSlot& hs = is_vu1 ? impl_->hash_fast_vu1[entry_hash & 511u]
                                         : impl_->hash_fast_vu0[entry_hash & 127u];
        if (__builtin_expect(hs.valid && hs.entry_hash == entry_hash, 1)) {
            pc_slot = FastCacheSlot{s.micro_mem, s.micro_gen, pc_entry_word, hs.fn,
                                    hs.is_interp_fallback, hs.track_mac_status, hs.track_clip,
                                    hs.uses_q, hs.uses_p, hs.fz_livein_no_u_mask,
                                    hs.no_ind_entry_ptr, hs.no_ind_entry_len};
            if (__builtin_expect(hs.is_interp_fallback, 0)) return run_interp_fallback(pc);
            fn                  = hs.fn;
            track_mac_status    = hs.track_mac_status;
            track_clip          = hs.track_clip;
            slot_uses_q         = hs.uses_q;
            slot_uses_p         = hs.uses_p;
            fz_livein_no_u_mask = hs.fz_livein_no_u_mask;
            no_ind_entry_ptr    = hs.no_ind_entry_ptr;
            no_ind_entry_len    = hs.no_ind_entry_len;
            stats_.jit_hits++;
        } else {
            auto eit = impl_->entry_cache.find(entry_hash);
            if (eit != impl_->entry_cache.end()) {
                const CompiledProgram& cp = eit->second;
                hs = Impl::HashCacheSlot{entry_hash, true, cp.fn, cp.is_interp_fallback,
                                         cp.track_mac_status, cp.track_clip, cp.uses_q, cp.uses_p,
                                         cp.fz_livein_no_u_mask, nullptr, 0u};
                pc_slot = FastCacheSlot{s.micro_mem, s.micro_gen, pc_entry_word, cp.fn,
                                        cp.is_interp_fallback, cp.track_mac_status, cp.track_clip,
                                        cp.uses_q, cp.uses_p, cp.fz_livein_no_u_mask, nullptr, 0u};
                if (cp.is_interp_fallback) return run_interp_fallback(pc);
                fn                  = cp.fn;
                track_mac_status    = cp.track_mac_status;
                track_clip          = cp.track_clip;
                slot_uses_q         = cp.uses_q;
                slot_uses_p         = cp.uses_p;
                fz_livein_no_u_mask = cp.fz_livein_no_u_mask;
                stats_.jit_hits++;
            } else {
                // Only reuse whole-bank bank_cache if THIS entry PC actually reaches JR/JALR!
                const bool needs_bank = entry_reaches_indirect(s, pc);
                auto bit = needs_bank ? impl_->bank_cache.find(bank_hash) : impl_->bank_cache.end();
                if (bit != impl_->bank_cache.end()) {
                    const CompiledProgram& cp = bit->second;
                    const uint8_t* nie_ptr = cp.no_ind_entry.empty() ? nullptr : cp.no_ind_entry.data();
                    const uint32_t nie_len = static_cast<uint32_t>(cp.no_ind_entry.size());
                    hs = Impl::HashCacheSlot{entry_hash, true, cp.fn, cp.is_interp_fallback,
                                             cp.track_mac_status, cp.track_clip, cp.uses_q, cp.uses_p,
                                             cp.fz_livein_no_u_mask, nie_ptr, nie_len};
                    pc_slot = FastCacheSlot{s.micro_mem, s.micro_gen, pc_entry_word, cp.fn,
                                            cp.is_interp_fallback, cp.track_mac_status, cp.track_clip,
                                            cp.uses_q, cp.uses_p, cp.fz_livein_no_u_mask, nie_ptr, nie_len};
                    if (cp.is_interp_fallback) return run_interp_fallback(pc);
                    fn                  = cp.fn;
                    track_mac_status    = cp.track_mac_status;
                    track_clip          = cp.track_clip;
                    slot_uses_q         = cp.uses_q;
                    slot_uses_p         = cp.uses_p;
                    fz_livein_no_u_mask = cp.fz_livein_no_u_mask;
                    no_ind_entry_ptr    = nie_ptr;
                    no_ind_entry_len    = nie_len;
                    stats_.jit_hits++;
                } else {
                    const auto t0 = std::chrono::steady_clock::now();

                    ProgramAnalysis analysis = analyze_program(s, pc);

                    if (analysis.has_exotic) {
                        CompiledProgram fb{};
                        fb.is_interp_fallback = true;
                        if (analysis.uses_indirect) {
                            impl_->bank_cache.emplace(bank_hash, std::move(fb));
                        } else {
                            impl_->entry_cache.emplace(entry_hash, std::move(fb));
                        }
                        hs = Impl::HashCacheSlot{entry_hash, true, nullptr, true, true, true, true, true, 0u, nullptr, 0u};
                        pc_slot = FastCacheSlot{s.micro_mem, s.micro_gen, pc_entry_word, nullptr, true, true, true, true, true, 0u, nullptr, 0u};
                        return run_interp_fallback(pc);
                    }

                    if (impl_->code_cap - impl_->code_used < 512u * 1024u) {
                        impl_->clear_cache();
                    }

                    impl_->code_used         = (impl_->code_used + 15u) & ~15u;
                    uint32_t* code_ptr       = reinterpret_cast<uint32_t*>(impl_->code_base + impl_->code_used);
                    const size_t avail_words = (impl_->code_cap - impl_->code_used) / 4u;

                    Arm64Asm assembler(code_ptr, avail_words);
                    VuArm64Compiler compiler(assembler, s, analysis, impl_->stubs, pc);
                    std::vector<size_t> pc_offsets;
                    bool ok = false;
                    {
                        JitWriteGuard wguard;
                        ok = compiler.compile(pc_offsets);
                    }

                    CompiledProgram prog{};
                    if (ok) {
                        const size_t emitted_bytes = assembler.pos() * 4u;
                        prog.fn                  = reinterpret_cast<VuJitEntryFn>(code_ptr);
                        prog.code_bytes          = emitted_bytes;
                        prog.track_mac_status    = analysis.uses_mac_status || analysis.uses_q || analysis.writes_fsset;
                        prog.track_clip          = analysis.uses_clip_reader || analysis.writes_clip;
                        prog.uses_q              = analysis.uses_q;
                        prog.uses_p              = analysis.uses_p;
                        prog.fz_livein_no_u_mask = analysis.fz_livein_no_u_mask;
                        track_mac_status         = prog.track_mac_status;
                        track_clip               = prog.track_clip;
                        slot_uses_q              = prog.uses_q;
                        slot_uses_p              = prog.uses_p;
                        fz_livein_no_u_mask      = prog.fz_livein_no_u_mask;

                        if (compiler.uses_jmptbl()) {
                            const uint32_t num_insns = s.micro_size >> 3;
                            void* exit_addr          = code_ptr + compiler.exit_word_offset();
                            void* fz_bail_addr       = code_ptr + compiler.fz_bail_word_offset();
                            prog.jump_table.resize(num_insns, exit_addr);
                            if (analysis.has_no_ind_entry) {
                                prog.no_ind_entry = std::move(analysis.no_ind_entry);
                            }
                            for (uint32_t i = 0; i < num_insns; ++i) {
                                if (!prog.no_ind_entry.empty() && prog.no_ind_entry[i] != 0u) {
                                    prog.jump_table[i] = fz_bail_addr;
                                } else if (pc_offsets[i] != SIZE_MAX) {
                                    prog.jump_table[i] = code_ptr + pc_offsets[i];
                                }
                            }
                            auto [ins_it, inserted] = impl_->bank_cache.emplace(bank_hash, std::move(prog));
                            const uint64_t tbl_addr = reinterpret_cast<uint64_t>(ins_it->second.jump_table.data());
                            const size_t ppos       = compiler.jmptbl_imm_patch_pos();
                            {
                                JitWriteGuard wguard;
                                assembler.patch(ppos + 0, 0xD2800000u | (0u << 21) | (static_cast<uint32_t>((tbl_addr >> 0)  & 0xFFFFu) << 5) | REG_JMPTBL);
                                assembler.patch(ppos + 1, 0xF2800000u | (1u << 21) | (static_cast<uint32_t>((tbl_addr >> 16) & 0xFFFFu) << 5) | REG_JMPTBL);
                                assembler.patch(ppos + 2, 0xF2800000u | (2u << 21) | (static_cast<uint32_t>((tbl_addr >> 32) & 0xFFFFu) << 5) | REG_JMPTBL);
                                assembler.patch(ppos + 3, 0xF2800000u | (3u << 21) | (static_cast<uint32_t>((tbl_addr >> 48) & 0xFFFFu) << 5) | REG_JMPTBL);
                            }
                            fn               = ins_it->second.fn;
                            no_ind_entry_ptr = ins_it->second.no_ind_entry.empty() ? nullptr : ins_it->second.no_ind_entry.data();
                            no_ind_entry_len = static_cast<uint32_t>(ins_it->second.no_ind_entry.size());
                            hs = Impl::HashCacheSlot{entry_hash, true, fn, false,
                                                     track_mac_status, track_clip, slot_uses_q, slot_uses_p,
                                                     fz_livein_no_u_mask, no_ind_entry_ptr, no_ind_entry_len};
                            pc_slot = FastCacheSlot{s.micro_mem, s.micro_gen, pc_entry_word, fn, false,
                                                    track_mac_status, track_clip, slot_uses_q, slot_uses_p,
                                                    fz_livein_no_u_mask, no_ind_entry_ptr, no_ind_entry_len};
                        } else {
                            fn = prog.fn;
                            impl_->entry_cache.emplace(entry_hash, std::move(prog));
                            hs = Impl::HashCacheSlot{entry_hash, true, fn, false,
                                                     track_mac_status, track_clip, slot_uses_q, slot_uses_p,
                                                     fz_livein_no_u_mask, nullptr, 0u};
                            pc_slot = FastCacheSlot{s.micro_mem, s.micro_gen, pc_entry_word, fn, false,
                                                    track_mac_status, track_clip, slot_uses_q, slot_uses_p,
                                                    fz_livein_no_u_mask, nullptr, 0u};
                        }

                        impl_->code_used     += emitted_bytes;
                        stats_.jit_code_bytes = impl_->code_used;
                        stats_.jit_compiles++;

                        sys_icache_invalidate(code_ptr, emitted_bytes);
                    }

                    const auto t1 = std::chrono::steady_clock::now();
                    stats_.compile_us += static_cast<uint64_t>(
                        std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count());

                    if (!ok || !fn) {
                        return run_interp_fallback(pc);
                    }
                }
            }
        }
    }

    // Sound entry guards:
    //  1) Pre-seeded Q delay (> 0) on entry -> interpreter (pc_q_live assumes q_delay == 0 on entry).
    //  2) Direct entry into interior of a local FMAND FZ=1 dominator window -> FZ=0 interpreter.
    //  3) Whole-bank global FMAND proof live-in VI carrying U bits [11:8] -> FZ=0 interpreter.
    if (__builtin_expect(slot_uses_q && s.q_delay > 0, 0)) {
        return run_interp_fallback(pc);
    }
    if (__builtin_expect(no_ind_entry_ptr != nullptr && (pc >> 3) < no_ind_entry_len &&
                         no_ind_entry_ptr[pc >> 3] != 0u, 0)) {
        return run_interp_fallback(pc);
    }
    if (__builtin_expect(fz_livein_no_u_mask != 0u, 0)) {
        uint32_t m = fz_livein_no_u_mask;
        while (m) {
            const uint32_t r = static_cast<uint32_t>(__builtin_ctz(m));
            m &= (m - 1u);
            if ((s.vi[r] & 0x0F00u) != 0u) {
                return run_interp_fallback(pc);
            }
        }
    }

    // Only populate/drain flag pipes actually used or written by this program!
    if (track_mac_status) {
        const uint32_t mac0 = s.mac, st0 = s.status;
        s.mac_pipe[0] = s.mac_pipe[1] = s.mac_pipe[2] = s.mac_pipe[3] = mac0;
        s.status_pipe[0] = s.status_pipe[1] = s.status_pipe[2] = s.status_pipe[3] = st0;
    }
    if (track_clip) {
        const uint32_t cl0 = s.clip;
        s.clip_pipe[0] = s.clip_pipe[1] = s.clip_pipe[2] = s.clip_pipe[3] = cl0;
    }

    uint32_t cycles = 0u;
    if (is_vu1) {
        uint64_t* prev_xgkick_counter = tl_jit_xgkick_counter;
        tl_jit_xgkick_counter         = &stats_.xgkicks;
        cycles                        = fn(&s, pc, max_cycles, &kDestMaskTable[0][0]);
        tl_jit_xgkick_counter         = prev_xgkick_counter;
    } else {
        cycles = fn(&s, pc, max_cycles, &kDestMaskTable[0][0]);
    }

    // Check indirect-jump FZ=0 bail bit (bit 31): resume seamlessly in interpreter from s.pc!
    if (__builtin_expect((cycles & 0x80000000u) != 0u, 0)) {
        const uint32_t done_cyc = cycles & 0x7FFFFFFFu;
        stats_.total_cycles += done_cyc;
        if (track_mac_status) {
            s.mac    = s.mac_pipe[0];
            s.status = s.status_pipe[0];
        }
        if (track_clip) {
            s.clip = s.clip_pipe[0];
        }
        if (done_cyc >= max_cycles) {
            s.running  = 0u;
            s.vpu_stat &= is_vu1 ? ~0x100u : ~0x1u;
            return done_cyc;
        }
        stats_.interp_runs++;
        VuInterp fallback;
        VuInterp& interp = interp_ ? *interp_ : fallback;
        const uint32_t rem_cyc = interp.run_micro(s, s.pc, max_cycles - done_cyc);
        stats_.total_cycles += rem_cyc;
        return done_cyc + rem_cyc;
    }

    s.running  = 0u;
    s.vpu_stat &= is_vu1 ? ~0x100u : ~0x1u;
    if (slot_uses_q && s.q_delay > 0) {
        s.q       = s.q_pending;
        s.q_delay = 0;
    }
    if (slot_uses_p && s.p_delay > 0) {
        s.p       = s.p_pending;
        s.p_delay = 0;
    }
    if (track_mac_status) {
        const uint32_t mac0 = s.mac_pipe[0], st0 = s.status_pipe[0];
        s.mac    = mac0;
        s.status = st0;
        s.mac_pipe[1] = s.mac_pipe[2] = s.mac_pipe[3] = mac0;
        s.status_pipe[1] = s.status_pipe[2] = s.status_pipe[3] = st0;
    }
    if (track_clip) {
        const uint32_t cl0 = s.clip_pipe[0];
        s.clip = cl0;
        s.clip_pipe[1] = s.clip_pipe[2] = s.clip_pipe[3] = cl0;
    }

    stats_.total_cycles += cycles;
    return cycles;
}

} // namespace cod3
