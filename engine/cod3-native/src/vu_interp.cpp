#include "cod3/vu.hpp"
#include "cod3/vu_pipeline.hpp"
#include "cod3/dmac_vif_gif.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace cod3 {

namespace {

// ============================================================================
// Exact PS2 VU Hardware Rounding Mode (ARM64 FPCR.RMode = 0b11 Round Toward Zero)
// ============================================================================

struct ScopedVuRoundZero {
    uint64_t saved_fpcr = 0;
    bool     changed    = false;

    ScopedVuRoundZero() noexcept {
#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(saved_fpcr) : : "memory");
        const uint64_t rz = saved_fpcr | (3ULL << 22); // RMode = 0b11 (RZ)
        if (rz != saved_fpcr) {
            asm volatile("msr fpcr, %0" : : "r"(rz) : "memory");
            changed = true;
        }
#endif
    }

    ~ScopedVuRoundZero() noexcept {
#if defined(__aarch64__)
        if (changed) {
            asm volatile("msr fpcr, %0" : : "r"(saved_fpcr) : "memory");
        }
#endif
    }
};

// Temporarily restore host RN rounding around external C++ callbacks (e.g. XGKICK -> GIF -> GS/Metal)
struct ScopedHostRoundNearest {
    uint64_t saved_fpcr = 0;
    bool     changed    = false;

    ScopedHostRoundNearest() noexcept {
#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(saved_fpcr) : : "memory");
        const uint64_t rn = saved_fpcr & ~(3ULL << 22);
        if (rn != saved_fpcr) {
            asm volatile("msr fpcr, %0" : : "r"(rn) : "memory");
            changed = true;
        }
#endif
    }

    ~ScopedHostRoundNearest() noexcept {
#if defined(__aarch64__)
        if (changed) {
            asm volatile("msr fpcr, %0" : : "r"(saved_fpcr) : "memory");
        }
#endif
    }
};

// ============================================================================
// Exact PS2 VU Float & Flag Helpers
// ============================================================================

inline constexpr uint32_t kFmaxBits = 0x7F7FFFFFu;

// PS2 VU exact sign-magnitude float comparison for MAX/MIN (no denormal flush, no NaN corruption!)
inline int32_t vu_float_to_ordered_i32(uint32_t u) noexcept {
    const uint32_t mask = static_cast<uint32_t>(static_cast<int32_t>(u) >> 31) & 0x7FFFFFFFu;
    return static_cast<int32_t>(u ^ mask);
}

inline uint32_t vu_max_u32(uint32_t a, uint32_t b) noexcept {
    return (vu_float_to_ordered_i32(a) >= vu_float_to_ordered_i32(b)) ? a : b;
}

inline uint32_t vu_min_u32(uint32_t a, uint32_t b) noexcept {
    return (vu_float_to_ordered_i32(a) <= vu_float_to_ordered_i32(b)) ? a : b;
}

inline float vu_sanitize_in(uint32_t u) noexcept {
    const uint32_t exp = u & 0x7F800000u;
    if (exp == 0u) {
        return u32_to_f32(u & 0x80000000u);
    }
    if (exp == 0x7F800000u) {
        return u32_to_f32((u & 0x80000000u) | kFmaxBits);
    }
    return u32_to_f32(u);
}

// Compute clamped PS2 VU float result + per-lane MAC flags (Z, S, U, O)
// Lane index k: 0=X (bit 3), 1=Y (bit 2), 2=Z (bit 1), 3=W (bit 0)
inline uint32_t vu_finish_lane(float val, int lane, uint32_t& mac_out) noexcept {
    uint32_t u = f32_to_u32(val);
    const uint32_t sign = u & 0x80000000u;
    const uint32_t exp  = u & 0x7F800000u;
    const uint32_t frac = u & 0x007FFFFFu;
    const uint32_t bit  = 1u << (3 - lane);

    if (exp == 0x7F800000u) {
        // Overflow -> clamp to +-FMAX and set O flag
        u = sign | kFmaxBits;
        mac_out |= (bit << 12); // O
        if (sign) mac_out |= (bit << 4); // S
        return u;
    }
    if (exp == 0u) {
        if (frac != 0u) {
            // Underflow (subnormal) -> flush to signed zero and set U + Z
            u = sign;
            mac_out |= (bit << 8); // U
        }
        mac_out |= bit; // Z
        if (sign) mac_out |= (bit << 4); // S
        return u;
    }
    if (sign) {
        mac_out |= (bit << 4); // S
    }
    return u;
}

inline uint32_t status_from_mac(uint32_t prev_status, uint32_t mac) noexcept {
    uint32_t cur = prev_status & 0xFC0u; // Preserve sticky bits [11:6], keep I/D? Wait: FMAC clears/preserves I/D
    // On PS2 VU, FMAC updates Z(0), S(1), U(2), O(3) and ORs them into sticky ZS(6), SS(7), US(8), OS(9).
    // Current I(4) and D(5) are preserved from FDIV unit.
    cur |= (prev_status & 0x30u);
    uint32_t flags = 0;
    if (mac & 0x000Fu) flags |= 0x01u; // Z
    if (mac & 0x00F0u) flags |= 0x02u; // S
    if (mac & 0x0F00u) flags |= 0x04u; // U
    if (mac & 0xF000u) flags |= 0x08u; // O
    cur |= flags;
    cur |= (flags << 6); // Update sticky ZS, SS, US, OS
    return cur & 0xFFFu;
}

inline int32_t vu_ftoi_lane(uint32_t u, float scale) noexcept {
    const float f = vu_sanitize_in(u) * scale;
    if (!(f > -2147483648.0f && f < 2147483648.0f)) {
        return static_cast<int32_t>(0x80000000u);
    }
    return static_cast<int32_t>(f);
}

inline uint32_t vu_itof_lane(uint32_t u, float scale) noexcept {
    const float f = static_cast<float>(static_cast<int32_t>(u)) * scale;
    return ps2_clamp_u32(f32_to_u32(f));
}

inline int32_t sign_ext11(uint32_t v) noexcept {
    const uint32_t x = v & 0x7FFu;
    return (x & 0x400u) ? static_cast<int32_t>(x | 0xFFFFF800u) : static_cast<int32_t>(x);
}

inline int32_t sign_ext5(uint32_t v) noexcept {
    const uint32_t x = v & 0x1Fu;
    return (x & 0x10u) ? static_cast<int32_t>(x | 0xFFFFFFE0u) : static_cast<int32_t>(x);
}

// VU0 can access VU1's registers at qword addresses 0x400..0x43F
inline Vec4f vu_mem_read_qword(const VuState& s, uint32_t qaddr) noexcept {
    if (!s.is_vu1 && (qaddr & 0x400u) && s.vu1_peer) {
        if (s.machine_ptr) s.machine_ptr->sync_mtvu();
        const uint32_t reg = qaddr & 0x3Fu;
        const VuState& v1  = *s.vu1_peer;
        Vec4f out{};
        if (reg < 32u) {
            return v1.vf[reg];
        }
        if (reg < 48u) {
            out.u[0] = v1.vi[reg - 32u];
            return out;
        }
        switch (reg) {
            case 48: out.u[0] = v1.status; break;
            case 49: out.u[0] = v1.mac; break;
            case 50: out.u[0] = v1.clip; break;
            case 52: out.u[0] = v1.r; break;
            case 53: out.u[0] = v1.i; break;
            case 54: out.u[0] = v1.q; break;
            case 55: out.u[0] = v1.p; break;
            case 58: out.u[0] = v1.tpc; break;
            default: break;
        }
        return out;
    }
    const uint32_t byte_off = (qaddr << 4) & s.data_mask;
    Vec4f v{};
    std::memcpy(&v, s.data_mem + byte_off, 16);
    return v;
}

inline void vu_mem_write_qword_masked(VuState& s, uint32_t qaddr, const Vec4f& val, uint32_t dest) noexcept {
    if (dest == 0u) return;
    if (!s.is_vu1 && (qaddr & 0x400u) && s.vu1_peer) {
        if (s.machine_ptr) s.machine_ptr->sync_mtvu();
        const uint32_t reg = qaddr & 0x3Fu;
        VuState& v1        = *s.vu1_peer;
        if (reg >= 1u && reg < 32u) {
            for (int k = 0; k < 4; ++k) {
                if (dest & (8u >> k)) v1.vf[reg].u[k] = val.u[k];
            }
        } else if (reg >= 33u && reg < 48u) {
            if (dest & 8u) v1.vi[reg - 32u] = static_cast<uint16_t>(val.u[0]);
        } else if (reg == 50u && (dest & 8u)) {
            v1.clip = val.u[0] & 0xFFFFFFu;
        } else if (reg == 52u && (dest & 8u)) {
            v1.r = 0x3F800000u | (val.u[0] & 0x7FFFFFu);
        } else if (reg == 53u && (dest & 8u)) {
            v1.i = val.u[0];
        } else if (reg == 54u && (dest & 8u)) {
            v1.q = val.u[0];
        }
        return;
    }
    const uint32_t byte_off = (qaddr << 4) & s.data_mask;
    if (dest == 0xFu) {
        std::memcpy(s.data_mem + byte_off, &val, 16);
    } else {
        uint32_t cur[4];
        std::memcpy(cur, s.data_mem + byte_off, 16);
        for (int k = 0; k < 4; ++k) {
            if (dest & (8u >> k)) cur[k] = val.u[k];
        }
        std::memcpy(s.data_mem + byte_off, cur, 16);
    }
}

inline uint16_t vu_mem_read_ilw(const VuState& s, uint32_t qaddr, uint32_t dest) noexcept {
    const Vec4f q = vu_mem_read_qword(s, qaddr);
    if (dest & 8u) return static_cast<uint16_t>(q.u[0]);
    if (dest & 4u) return static_cast<uint16_t>(q.u[1]);
    if (dest & 2u) return static_cast<uint16_t>(q.u[2]);
    if (dest & 1u) return static_cast<uint16_t>(q.u[3]);
    return 0u;
}

inline void vu_mem_write_isw(VuState& s, uint32_t qaddr, uint32_t dest, uint16_t val) noexcept {
    Vec4f v{};
    const uint32_t w = static_cast<uint32_t>(val);
    v.u[0] = w;
    v.u[1] = w;
    v.u[2] = w;
    v.u[3] = w;
    vu_mem_write_qword_masked(s, qaddr, v, dest);
}

inline uint32_t vu_rnext_val(uint32_t r) noexcept {
    const uint32_t x = ((r >> 4) ^ (r >> 22)) & 1u;
    return 0x3F800000u | (((r << 1) | x) & 0x7FFFFFu);
}

// Exact PS2 VU FDIV unit (DIV, SQRT, RSQRT) with status I/D flags
inline uint32_t vu_fdiv_div(uint32_t ua_in, uint32_t ub_in, uint32_t& status_id_out) noexcept {
    const uint32_t ua   = ps2_clamp_u32(ua_in);
    const uint32_t ub   = ps2_clamp_u32(ub_in);
    const uint32_t sign = (ua ^ ub) & 0x80000000u;
    const bool a_zero   = (ua & 0x7FFFFFFFu) == 0u;
    const bool b_zero   = (ub & 0x7FFFFFFFu) == 0u;
    status_id_out = 0u;
    if (b_zero) {
        if (a_zero) {
            status_id_out = 0x10u; // I (invalid)
            return sign;           // +-0.0f
        }
        status_id_out = 0x20u;     // D (divide by zero)
        return sign | kFmaxBits;
    }
    if (a_zero) {
        return sign;
    }
    const float res = u32_to_f32(ua) / u32_to_f32(ub);
    return ps2_clamp_u32(f32_to_u32(res));
}

inline uint32_t vu_fdiv_sqrt(uint32_t ub_in, uint32_t& status_id_out) noexcept {
    const uint32_t ub = ps2_clamp_u32(ub_in);
    status_id_out = 0u;
    if ((ub & 0x7FFFFFFFu) == 0u) {
        return 0u;
    }
    if (ub & 0x80000000u) {
        status_id_out = 0x10u; // I (sqrt of negative)
    }
    const float mag = u32_to_f32(ub & 0x7FFFFFFFu);
    return ps2_clamp_u32(f32_to_u32(std::sqrt(mag)));
}

inline uint32_t vu_fdiv_rsqrt(uint32_t ua_in, uint32_t ub_in, uint32_t& status_id_out) noexcept {
    const uint32_t ua   = ps2_clamp_u32(ua_in);
    const uint32_t ub   = ps2_clamp_u32(ub_in);
    const uint32_t sign = ua & 0x80000000u;
    const bool a_zero   = (ua & 0x7FFFFFFFu) == 0u;
    const bool b_zero   = (ub & 0x7FFFFFFFu) == 0u;
    status_id_out = 0u;
    if (b_zero) {
        if (a_zero) {
            status_id_out = 0x10u; // I
            return sign;
        }
        status_id_out = 0x20u; // D
        return sign | kFmaxBits;
    }
    if (ub & 0x80000000u) {
        status_id_out = 0x10u; // I (rsqrt of negative)
    }
    if (a_zero) {
        return sign;
    }
    const float s = std::sqrt(u32_to_f32(ub & 0x7FFFFFFFu));
    const float r = u32_to_f32(ua) / s;
    return ps2_clamp_u32(f32_to_u32(r));
}

// PS2 VU1 EFU polynomial / math helpers
inline float vu_efu_atan_poly(float t) noexcept {
    // PS2 VU1 EFU 8-term odd polynomial approximation of atan(x) around 1:
    // atan(x) = pi/4 + t * (c1 + t^2*(c3 + ...)) where t = (x - 1) / (x + 1)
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
}

inline uint32_t vu_efu_esin(uint32_t u) noexcept {
    const float x  = vu_sanitize_in(u);
    const float x2 = x * x;
    // PS2 VU1 5-term Taylor polynomial: x - x^3/3! + x^5/5! - x^7/7! + x^9/9!
    const float s = x * (1.0f + x2 * (-0.16666656732559204f + x2 * (0.008333025500178337f +
                    x2 * (-0.00019807413627859205f + x2 * 0.000002601886990305502f))));
    return ps2_clamp_u32(f32_to_u32(s));
}

inline uint32_t vu_efu_eexp(uint32_t u) noexcept {
    const float x = vu_sanitize_in(u);
    // PS2 VU1 EEXP computes e^(-x)
    const float p = 1.0f + x * (0.24999868869781494f + x * (0.03125758320093155f +
                    x * (0.002591371178627014f + x * (0.00017156200192403048f +
                    x * (0.000005430199962574989f + x * 0.0000006906000183371361f)))));
    const float p2 = p * p;
    const float p4 = p2 * p2;
    if (p4 == 0.0f) return kFmaxBits;
    return ps2_clamp_u32(f32_to_u32(1.0f / p4));
}

inline uint32_t vu_efu_eatan_ratio(float y, float x) noexcept {
    const float denom = y + x;
    if (denom == 0.0f) {
        return ps2_clamp_u32(f32_to_u32(std::atan2(y, x)));
    }
    const float t = (y - x) / denom;
    return ps2_clamp_u32(f32_to_u32(vu_efu_atan_poly(t)));
}

// ============================================================================
// Upper Instruction Staging Result (for simultaneous dual-issue commit!)
// ============================================================================

struct UpperResult {
    bool     write_vf   = false;
    bool     write_acc  = false;
    bool     update_mac = false;
    bool     do_clip    = false;
    uint8_t  dst_reg    = 0;
    uint8_t  dest_mask  = 0;
    Vec4f    val{};
    uint32_t new_mac    = 0;
    uint32_t clip_bits  = 0;
};

inline void eval_upper(const VuState& s, uint32_t up, uint32_t cur_q_bits, UpperResult& out) noexcept {
    const uint32_t dest = (up >> 21) & 0xFu;
    const uint32_t ft   = (up >> 16) & 0x1Fu;
    const uint32_t fs   = (up >> 11) & 0x1Fu;
    const uint32_t fd   = (up >> 6)  & 0x1Fu;
    const uint32_t func = up & 0x3Fu;

    const Vec4f& vfs = s.vf[fs];
    const Vec4f& vft = s.vf[ft];
    const Vec4f& acc = s.acc;

    auto do_fmac_vec = [&](uint8_t dst_r, bool to_acc, auto&& fn) noexcept {
        uint32_t mac = 0u;
        Vec4f res{};
        for (int k = 0; k < 4; ++k) {
            if (dest & (8u >> k)) {
                const float r = fn(k);
                res.u[k] = vu_finish_lane(r, k, mac);
            }
        }
        out.val        = res;
        out.dest_mask  = static_cast<uint8_t>(dest);
        out.write_acc  = to_acc;
        out.write_vf   = !to_acc && (dst_r != 0u);
        out.dst_reg    = dst_r;
        out.update_mac = true;
        out.new_mac    = mac;
    };

    if (func < 0x3Cu) {
        switch (func) {
            case 0x00: case 0x01: case 0x02: case 0x03: { // ADDbc
                const float bc = vu_sanitize_in(vft.u[func & 3u]);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) + bc; });
                return;
            }
            case 0x04: case 0x05: case 0x06: case 0x07: { // SUBbc
                const float bc = vu_sanitize_in(vft.u[func & 3u]);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) - bc; });
                return;
            }
            case 0x08: case 0x09: case 0x0A: case 0x0B: { // MADDbc
                const float bc = vu_sanitize_in(vft.u[func & 3u]);
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * bc);
                    return vu_sanitize_in(acc.u[k]) + prod;
                });
                return;
            }
            case 0x0C: case 0x0D: case 0x0E: case 0x0F: { // MSUBbc
                const float bc = vu_sanitize_in(vft.u[func & 3u]);
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * bc);
                    return vu_sanitize_in(acc.u[k]) - prod;
                });
                return;
            }
            case 0x10: case 0x11: case 0x12: case 0x13: { // MAXbc
                const uint32_t bc = vft.u[func & 3u];
                for (int k = 0; k < 4; ++k) out.val.u[k] = vu_max_u32(vfs.u[k], bc);
                out.write_vf  = (fd != 0u);
                out.dst_reg   = static_cast<uint8_t>(fd);
                out.dest_mask = static_cast<uint8_t>(dest);
                return;
            }
            case 0x14: case 0x15: case 0x16: case 0x17: { // MINIbc
                const uint32_t bc = vft.u[func & 3u];
                for (int k = 0; k < 4; ++k) out.val.u[k] = vu_min_u32(vfs.u[k], bc);
                out.write_vf  = (fd != 0u);
                out.dst_reg   = static_cast<uint8_t>(fd);
                out.dest_mask = static_cast<uint8_t>(dest);
                return;
            }
            case 0x18: case 0x19: case 0x1A: case 0x1B: { // MULbc
                const float bc = vu_sanitize_in(vft.u[func & 3u]);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) * bc; });
                return;
            }
            case 0x1C: { // MULq
                const float q = vu_sanitize_in(cur_q_bits);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) * q; });
                return;
            }
            case 0x1D: { // MAXi
                for (int k = 0; k < 4; ++k) out.val.u[k] = vu_max_u32(vfs.u[k], s.i);
                out.write_vf  = (fd != 0u);
                out.dst_reg   = static_cast<uint8_t>(fd);
                out.dest_mask = static_cast<uint8_t>(dest);
                return;
            }
            case 0x1E: { // MULi
                const float iv = vu_sanitize_in(s.i);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) * iv; });
                return;
            }
            case 0x1F: { // MINIi
                for (int k = 0; k < 4; ++k) out.val.u[k] = vu_min_u32(vfs.u[k], s.i);
                out.write_vf  = (fd != 0u);
                out.dst_reg   = static_cast<uint8_t>(fd);
                out.dest_mask = static_cast<uint8_t>(dest);
                return;
            }
            case 0x20: { // ADDq
                const float q = vu_sanitize_in(cur_q_bits);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) + q; });
                return;
            }
            case 0x21: { // MADDq
                const float q = vu_sanitize_in(cur_q_bits);
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * q);
                    return vu_sanitize_in(acc.u[k]) + prod;
                });
                return;
            }
            case 0x22: { // ADDi
                const float iv = vu_sanitize_in(s.i);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) + iv; });
                return;
            }
            case 0x23: { // MADDi
                const float iv = vu_sanitize_in(s.i);
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * iv);
                    return vu_sanitize_in(acc.u[k]) + prod;
                });
                return;
            }
            case 0x24: { // SUBq
                const float q = vu_sanitize_in(cur_q_bits);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) - q; });
                return;
            }
            case 0x25: { // MSUBq
                const float q = vu_sanitize_in(cur_q_bits);
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * q);
                    return vu_sanitize_in(acc.u[k]) - prod;
                });
                return;
            }
            case 0x26: { // SUBi
                const float iv = vu_sanitize_in(s.i);
                do_fmac_vec(fd, false, [&](int k) { return vu_sanitize_in(vfs.u[k]) - iv; });
                return;
            }
            case 0x27: { // MSUBi
                const float iv = vu_sanitize_in(s.i);
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * iv);
                    return vu_sanitize_in(acc.u[k]) - prod;
                });
                return;
            }
            case 0x28: { // ADD
                do_fmac_vec(fd, false, [&](int k) {
                    return vu_sanitize_in(vfs.u[k]) + vu_sanitize_in(vft.u[k]);
                });
                return;
            }
            case 0x29: { // MADD
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * vu_sanitize_in(vft.u[k]));
                    return vu_sanitize_in(acc.u[k]) + prod;
                });
                return;
            }
            case 0x2A: { // MUL
                do_fmac_vec(fd, false, [&](int k) {
                    return vu_sanitize_in(vfs.u[k]) * vu_sanitize_in(vft.u[k]);
                });
                return;
            }
            case 0x2B: { // MAX
                for (int k = 0; k < 4; ++k) out.val.u[k] = vu_max_u32(vfs.u[k], vft.u[k]);
                out.write_vf  = (fd != 0u);
                out.dst_reg   = static_cast<uint8_t>(fd);
                out.dest_mask = static_cast<uint8_t>(dest);
                return;
            }
            case 0x2C: { // SUB
                do_fmac_vec(fd, false, [&](int k) {
                    return vu_sanitize_in(vfs.u[k]) - vu_sanitize_in(vft.u[k]);
                });
                return;
            }
            case 0x2D: { // MSUB
                do_fmac_vec(fd, false, [&](int k) {
                    const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * vu_sanitize_in(vft.u[k]));
                    return vu_sanitize_in(acc.u[k]) - prod;
                });
                return;
            }
            case 0x2E: { // OPMSUB.xyz
                uint32_t mac = 0u;
                const float p0 = ps2_clamp_f32(vu_sanitize_in(vfs.u[1]) * vu_sanitize_in(vft.u[2]));
                const float p1 = ps2_clamp_f32(vu_sanitize_in(vfs.u[2]) * vu_sanitize_in(vft.u[0]));
                const float p2 = ps2_clamp_f32(vu_sanitize_in(vfs.u[0]) * vu_sanitize_in(vft.u[1]));
                out.val.u[0]   = vu_finish_lane(vu_sanitize_in(acc.u[0]) - p0, 0, mac);
                out.val.u[1]   = vu_finish_lane(vu_sanitize_in(acc.u[1]) - p1, 1, mac);
                out.val.u[2]   = vu_finish_lane(vu_sanitize_in(acc.u[2]) - p2, 2, mac);
                out.write_vf   = (fd != 0u);
                out.dst_reg    = static_cast<uint8_t>(fd);
                out.dest_mask  = 0xEu; // Always .xyz
                out.update_mac = true;
                out.new_mac    = mac;
                return;
            }
            case 0x2F: { // MINI
                for (int k = 0; k < 4; ++k) out.val.u[k] = vu_min_u32(vfs.u[k], vft.u[k]);
                out.write_vf  = (fd != 0u);
                out.dst_reg   = static_cast<uint8_t>(fd);
                out.dest_mask = static_cast<uint8_t>(dest);
                return;
            }
            default:
                return;
        }
    }

    // Special2: func in 0x3C..0x3F
    const uint32_t sp2 = (fd << 2) | (func & 3u);
    switch (sp2) {
        case 0x00: case 0x01: case 0x02: case 0x03: { // ADDAbc
            const float bc = vu_sanitize_in(vft.u[sp2 & 3u]);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) + bc; });
            return;
        }
        case 0x04: case 0x05: case 0x06: case 0x07: { // SUBAbc
            const float bc = vu_sanitize_in(vft.u[sp2 & 3u]);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) - bc; });
            return;
        }
        case 0x08: case 0x09: case 0x0A: case 0x0B: { // MADDAbc
            const float bc = vu_sanitize_in(vft.u[sp2 & 3u]);
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * bc);
                return vu_sanitize_in(acc.u[k]) + prod;
            });
            return;
        }
        case 0x0C: case 0x0D: case 0x0E: case 0x0F: { // MSUBAbc
            const float bc = vu_sanitize_in(vft.u[sp2 & 3u]);
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * bc);
                return vu_sanitize_in(acc.u[k]) - prod;
            });
            return;
        }
        case 0x10: case 0x11: case 0x12: case 0x13: { // ITOF0/4/12/15
            static constexpr float kScales[4] = {1.0f, 1.0f / 16.0f, 1.0f / 4096.0f, 1.0f / 32768.0f};
            const float sc = kScales[sp2 & 3u];
            for (int k = 0; k < 4; ++k) out.val.u[k] = vu_itof_lane(vfs.u[k], sc);
            out.write_vf  = (ft != 0u);
            out.dst_reg   = static_cast<uint8_t>(ft);
            out.dest_mask = static_cast<uint8_t>(dest);
            return;
        }
        case 0x14: case 0x15: case 0x16: case 0x17: { // FTOI0/4/12/15
            static constexpr float kScales[4] = {1.0f, 16.0f, 4096.0f, 32768.0f};
            const float sc = kScales[sp2 & 3u];
            for (int k = 0; k < 4; ++k) out.val.i[k] = vu_ftoi_lane(vfs.u[k], sc);
            out.write_vf  = (ft != 0u);
            out.dst_reg   = static_cast<uint8_t>(ft);
            out.dest_mask = static_cast<uint8_t>(dest);
            return;
        }
        case 0x18: case 0x19: case 0x1A: case 0x1B: { // MULAbc
            const float bc = vu_sanitize_in(vft.u[sp2 & 3u]);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) * bc; });
            return;
        }
        case 0x1C: { // MULAq
            const float q = vu_sanitize_in(cur_q_bits);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) * q; });
            return;
        }
        case 0x1D: { // ABS
            for (int k = 0; k < 4; ++k) out.val.u[k] = vfs.u[k] & 0x7FFFFFFFu;
            out.write_vf  = (ft != 0u);
            out.dst_reg   = static_cast<uint8_t>(ft);
            out.dest_mask = static_cast<uint8_t>(dest);
            return;
        }
        case 0x1E: { // MULAi
            const float iv = vu_sanitize_in(s.i);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) * iv; });
            return;
        }
        case 0x1F: { // CLIPw.xyz
            const float aw = std::fabs(vu_sanitize_in(vft.u[3]));
            const float x  = vu_sanitize_in(vfs.u[0]);
            const float y  = vu_sanitize_in(vfs.u[1]);
            const float z  = vu_sanitize_in(vfs.u[2]);
            uint32_t bits = 0u;
            if (x >  aw) bits |= 0x01u;
            if (x < -aw) bits |= 0x02u;
            if (y >  aw) bits |= 0x04u;
            if (y < -aw) bits |= 0x08u;
            if (z >  aw) bits |= 0x10u;
            if (z < -aw) bits |= 0x20u;
            out.do_clip   = true;
            out.clip_bits = bits;
            return;
        }
        case 0x20: { // ADDAq
            const float q = vu_sanitize_in(cur_q_bits);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) + q; });
            return;
        }
        case 0x21: { // MADDAq
            const float q = vu_sanitize_in(cur_q_bits);
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * q);
                return vu_sanitize_in(acc.u[k]) + prod;
            });
            return;
        }
        case 0x22: { // ADDAi
            const float iv = vu_sanitize_in(s.i);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) + iv; });
            return;
        }
        case 0x23: { // MADDAi
            const float iv = vu_sanitize_in(s.i);
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * iv);
                return vu_sanitize_in(acc.u[k]) + prod;
            });
            return;
        }
        case 0x24: { // SUBAq
            const float q = vu_sanitize_in(cur_q_bits);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) - q; });
            return;
        }
        case 0x25: { // MSUBAq
            const float q = vu_sanitize_in(cur_q_bits);
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * q);
                return vu_sanitize_in(acc.u[k]) - prod;
            });
            return;
        }
        case 0x26: { // SUBAi
            const float iv = vu_sanitize_in(s.i);
            do_fmac_vec(0, true, [&](int k) { return vu_sanitize_in(vfs.u[k]) - iv; });
            return;
        }
        case 0x27: { // MSUBAi
            const float iv = vu_sanitize_in(s.i);
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * iv);
                return vu_sanitize_in(acc.u[k]) - prod;
            });
            return;
        }
        case 0x28: { // ADDA
            do_fmac_vec(0, true, [&](int k) {
                return vu_sanitize_in(vfs.u[k]) + vu_sanitize_in(vft.u[k]);
            });
            return;
        }
        case 0x29: { // MADDA
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * vu_sanitize_in(vft.u[k]));
                return vu_sanitize_in(acc.u[k]) + prod;
            });
            return;
        }
        case 0x2A: { // MULA
            do_fmac_vec(0, true, [&](int k) {
                return vu_sanitize_in(vfs.u[k]) * vu_sanitize_in(vft.u[k]);
            });
            return;
        }
        case 0x2C: { // SUBA
            do_fmac_vec(0, true, [&](int k) {
                return vu_sanitize_in(vfs.u[k]) - vu_sanitize_in(vft.u[k]);
            });
            return;
        }
        case 0x2D: { // MSUBA
            do_fmac_vec(0, true, [&](int k) {
                const float prod = ps2_clamp_f32(vu_sanitize_in(vfs.u[k]) * vu_sanitize_in(vft.u[k]));
                return vu_sanitize_in(acc.u[k]) - prod;
            });
            return;
        }
        case 0x2E: { // OPMULA.xyz
            uint32_t mac = 0u;
            out.val.u[0]   = vu_finish_lane(vu_sanitize_in(vfs.u[1]) * vu_sanitize_in(vft.u[2]), 0, mac);
            out.val.u[1]   = vu_finish_lane(vu_sanitize_in(vfs.u[2]) * vu_sanitize_in(vft.u[0]), 1, mac);
            out.val.u[2]   = vu_finish_lane(vu_sanitize_in(vfs.u[0]) * vu_sanitize_in(vft.u[1]), 2, mac);
            out.write_acc  = true;
            out.dest_mask  = 0xEu; // Always .xyz
            out.update_mac = true;
            out.new_mac    = mac;
            return;
        }
        case 0x2F: // NOP
        default:
            return;
    }
}

inline void apply_vf_masked(Vec4f& dst, const Vec4f& src, uint32_t dest_mask) noexcept {
    if (dest_mask == 0xFu) {
        dst = src;
        return;
    }
    if (dest_mask & 8u) dst.u[0] = src.u[0];
    if (dest_mask & 4u) dst.u[1] = src.u[1];
    if (dest_mask & 2u) dst.u[2] = src.u[2];
    if (dest_mask & 1u) dst.u[3] = src.u[3];
}

inline void fire_xgkick(VuState& s, uint32_t start_qword) noexcept {
    ScopedHostRoundNearest host_fpcr;
    const uint32_t qw = start_qword & 0x3FFu;
    s.xgkick_addr = qw;
    if (s.xgkick_cb) {
        s.xgkick_cb(&s, qw, s.xgkick_user);
    } else if (s.gif_ptr) {
        s.gif_ptr->kick_path1(s.data_mem, qw);
    } else if (s.machine_ptr && s.machine_ptr->gif) {
        s.machine_ptr->gif->kick_path1(s.data_mem, qw);
    }
}

inline void flush_all_pipes(VuState& s) noexcept {
    if (s.q_delay > 0) {
        s.q       = s.q_pending;
        s.q_delay = 0;
    }
    if (s.p_delay > 0) {
        s.p       = s.p_pending;
        s.p_delay = 0;
    }
    // Commit latest queued MAC/STATUS/CLIP pipe values
    s.mac    = s.mac_pipe[0];
    s.status = s.status_pipe[0];
    s.clip   = s.clip_pipe[0];
    for (int i = 1; i < 4; ++i) {
        s.mac_pipe[i]    = s.mac;
        s.status_pipe[i] = s.status;
        s.clip_pipe[i]   = s.clip;
    }
}

inline bool is_waitq_lower(uint32_t up, uint32_t lo) noexcept {
    if (up & 0x80000000u) return false; // I-bit
    if ((lo >> 25) != 0x40u) return false;
    if ((lo & 0x3Fu) < 0x3Cu) return false;
    const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
    return sp2 == 0x3Bu; // WAITQ
}

inline bool is_fdiv_lower(uint32_t up, uint32_t lo) noexcept {
    if (up & 0x80000000u) return false;
    if ((lo >> 25) != 0x40u) return false;
    if ((lo & 0x3Fu) < 0x3Cu) return false;
    const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
    return sp2 == 0x38u || sp2 == 0x39u || sp2 == 0x3Au; // DIV / SQRT / RSQRT
}

inline bool is_waitp_lower(uint32_t up, uint32_t lo) noexcept {
    if (up & 0x80000000u) return false;
    if ((lo >> 25) != 0x40u) return false;
    if ((lo & 0x3Fu) < 0x3Cu) return false;
    const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
    return sp2 == 0x7Bu; // WAITP
}

inline bool is_efu_lower(uint32_t up, uint32_t lo) noexcept {
    if (up & 0x80000000u) return false;
    if ((lo >> 25) != 0x40u) return false;
    if ((lo & 0x3Fu) < 0x3Cu) return false;
    const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
    return (sp2 >= 0x70u && sp2 <= 0x7Eu && sp2 != 0x7Bu);
}

} // namespace

// ============================================================================
// VuInterp Public API
// ============================================================================

void VuInterp::reset(VuState& s, bool is_vu1) {
    VuState* peer      = s.vu1_peer;
    Gif* gif           = s.gif_ptr;
    auto xgkick_cb     = s.xgkick_cb;
    void* xgkick_user  = s.xgkick_user;
    Machine* machine   = s.machine_ptr;

    std::memset(&s, 0, sizeof(VuState));

    s.is_vu1      = is_vu1 ? 1u : 0u;
    s.data_mem    = s.data_storage;
    s.micro_mem   = s.micro_storage;
    s.data_size   = is_vu1 ? VU1_DATA_SIZE : VU0_DATA_SIZE;
    s.data_mask   = s.data_size - 1u;
    s.micro_size  = is_vu1 ? VU1_CODE_SIZE : VU0_CODE_SIZE;
    s.micro_mask  = s.micro_size - 1u;
    s.micro_gen   = 1u;

    s.vu1_peer    = peer;
    s.gif_ptr     = gif;
    s.xgkick_cb   = xgkick_cb;
    s.xgkick_user = xgkick_user;
    s.machine_ptr = machine;

    // VF0 = (0.0, 0.0, 0.0, 1.0)
    s.vf[0].x = 0.0f;
    s.vf[0].y = 0.0f;
    s.vf[0].z = 0.0f;
    s.vf[0].w = 1.0f;

    s.r = 0x3F800000u;
    s.q = 0x3F800000u;
    s.p = 0x3F800000u;
}

uint32_t VuInterp::step(VuState& s) {
    ScopedVuRoundZero rz_guard;

    // Ensure invariants
    s.vf[0].u[0] = 0u;
    s.vf[0].u[1] = 0u;
    s.vf[0].u[2] = 0u;
    s.vf[0].u[3] = 0x3F800000u;
    s.vi[0]      = 0u;

    const uint32_t cur_pc = s.pc & s.micro_mask & ~7u;
    uint32_t lo = 0u, up = 0u;
    std::memcpy(&lo, s.micro_mem + cur_pc, 4);
    std::memcpy(&up, s.micro_mem + cur_pc + 4u, 4);

    // Advance Q and P pipelines at the start of this cycle (including exact PS2 FMAC 4-cycle RAW stalls!):
    // When this cycle's upper or lower instruction reads a VF lane written by an FMAC 1/2/3 cycles earlier,
    // the VU stalls 3/2/1 cycles while the independent FDIV (Q) and EFU (P) units keep advancing.
    VuFmacPipe3 fmac_pipe{};
    for (int k = 0; k < 3; ++k) {
        fmac_pipe.dst[k]  = s.fmac_pipe_dst[k];
        fmac_pipe.mask[k] = s.fmac_pipe_mask[k];
    }
    const uint32_t fmac_stall = fmac_pipe.step(up, lo);
    for (int k = 0; k < 3; ++k) {
        s.fmac_pipe_dst[k]  = fmac_pipe.dst[k];
        s.fmac_pipe_mask[k] = fmac_pipe.mask[k];
    }
    const int32_t step_cyc = 1 + static_cast<int32_t>(fmac_stall);

    // If WAITQ (or a new FDIV op while busy), Q finishes BEFORE upper reads Q.
    if (s.q_delay > 0) {
        if (is_waitq_lower(up, lo) || is_fdiv_lower(up, lo) || s.q_delay <= step_cyc) {
            s.q       = s.q_pending;
            s.q_delay = 0;
        } else {
            s.q_delay -= step_cyc;
        }
    }
    if (s.p_delay > 0) {
        if (is_waitp_lower(up, lo) || is_efu_lower(up, lo) || s.p_delay <= step_cyc) {
            s.p       = s.p_pending;
            s.p_delay = 0;
        } else {
            s.p_delay -= step_cyc;
        }
    }

    // Advance 4-cycle MAC/STATUS/CLIP flag pipelines so cycle N sees flags from N-4
    s.mac    = s.mac_pipe[3];
    s.status = s.status_pipe[3];
    s.clip   = s.clip_pipe[3];

    // Capture current visible Q/P/flags before upper+lower simultaneously read old state
    const uint32_t visible_q = s.q;

    // 1. Evaluate UPPER instruction against OLD state (does NOT mutate s yet!)
    UpperResult ures{};
    eval_upper(s, up, visible_q, ures);

    // 2. Evaluate LOWER instruction (or I-bit immediate) against OLD state!
    bool     lo_write_vf    = false;
    uint8_t  lo_vf_dst      = 0;
    uint8_t  lo_vf_mask     = 0;
    Vec4f    lo_vf_val{};
    bool     lo_write_vi    = false;
    uint8_t  lo_vi_dst      = 0;
    uint16_t lo_vi_val      = 0;
    bool     lo_write_i     = false;
    uint32_t lo_i_val       = 0;
    bool     lo_set_clip    = false;
    uint32_t lo_clip_val    = 0;
    bool     lo_set_status  = false;
    uint32_t lo_status_val  = 0;
    bool     lo_branch_taken = false;
    uint32_t lo_branch_tgt   = 0;
    bool     lo_do_xgkick    = false;
    uint32_t lo_xgkick_qw    = 0;
    uint32_t fdiv_status_id  = 0;
    bool     fdiv_issued     = false;

    const bool i_bit = (up & 0x80000000u) != 0u;
    const bool e_bit = (up & 0x40000000u) != 0u;

    if (i_bit) {
        lo_write_i = true;
        lo_i_val   = lo;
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
            case 0x00: { // LQ ft, imm11(is)
                const uint32_t qaddr = static_cast<uint32_t>(static_cast<int32_t>(s.vi[is]) + sign_ext11(lo));
                lo_vf_val   = vu_mem_read_qword(s, qaddr);
                lo_write_vf = (ft != 0u);
                lo_vf_dst   = static_cast<uint8_t>(ft);
                lo_vf_mask  = static_cast<uint8_t>(dest);
                break;
            }
            case 0x01: { // SQ fs, imm11(it)
                const uint32_t qaddr = static_cast<uint32_t>(static_cast<int32_t>(s.vi[it]) + sign_ext11(lo));
                vu_mem_write_qword_masked(s, qaddr, s.vf[fs], dest);
                break;
            }
            case 0x04: { // ILW it, imm11(is)
                const uint32_t qaddr = static_cast<uint32_t>(static_cast<int32_t>(s.vi[is]) + sign_ext11(lo));
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = vu_mem_read_ilw(s, qaddr, dest);
                break;
            }
            case 0x05: { // ISW it, imm11(is)
                const uint32_t qaddr = static_cast<uint32_t>(static_cast<int32_t>(s.vi[is]) + sign_ext11(lo));
                vu_mem_write_isw(s, qaddr, dest, s.vi[it]);
                break;
            }
            case 0x08: { // IADDIU it, is, imm15
                const uint32_t imm15 = (((lo >> 21) & 0xFu) << 11) | (lo & 0x7FFu);
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>(s.vi[is] + imm15);
                break;
            }
            case 0x09: { // ISUBIU it, is, imm15
                const uint32_t imm15 = (((lo >> 21) & 0xFu) << 11) | (lo & 0x7FFu);
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>(s.vi[is] - imm15);
                break;
            }
            case 0x10: { // FCEQ imm24
                const uint32_t imm24 = lo & 0xFFFFFFu;
                lo_write_vi = true;
                lo_vi_dst   = 1u;
                lo_vi_val   = ((s.clip & 0xFFFFFFu) == imm24) ? 1u : 0u;
                break;
            }
            case 0x11: { // FCSET imm24
                lo_set_clip = true;
                lo_clip_val = lo & 0xFFFFFFu;
                break;
            }
            case 0x12: { // FCAND imm24
                const uint32_t imm24 = lo & 0xFFFFFFu;
                lo_write_vi = true;
                lo_vi_dst   = 1u;
                lo_vi_val   = ((s.clip & imm24) != 0u) ? 1u : 0u;
                break;
            }
            case 0x13: { // FCOR imm24
                const uint32_t imm24 = lo & 0xFFFFFFu;
                lo_write_vi = true;
                lo_vi_dst   = 1u;
                lo_vi_val   = (((s.clip | imm24) & 0xFFFFFFu) == 0xFFFFFFu) ? 1u : 0u;
                break;
            }
            case 0x14: { // FSEQ it, imm12
                const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = ((s.status & 0xFFFu) == imm12) ? 1u : 0u;
                break;
            }
            case 0x15: { // FSSET imm12
                const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                lo_set_status = true;
                lo_status_val = (s.status & 0x3Fu) | (imm12 & 0xFC0u);
                break;
            }
            case 0x16: { // FSAND it, imm12
                const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>(s.status & imm12);
                break;
            }
            case 0x17: { // FSOR it, imm12
                const uint32_t imm12 = (((lo >> 21) & 1u) << 11) | (lo & 0x7FFu);
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>((s.status | imm12) & 0xFFFu);
                break;
            }
            case 0x18: { // FMEQ it, is
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = ((s.mac & 0xFFFFu) == s.vi[is]) ? 1u : 0u;
                break;
            }
            case 0x1A: { // FMAND it, is
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>(s.mac & s.vi[is]);
                break;
            }
            case 0x1B: { // FMOR it, is
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>((s.mac | s.vi[is]) & 0xFFFFu);
                break;
            }
            case 0x1C: { // FCGET it
                lo_write_vi = (it != 0u);
                lo_vi_dst   = static_cast<uint8_t>(it);
                lo_vi_val   = static_cast<uint16_t>(s.clip & 0xFFFu);
                break;
            }
            case 0x20: { // B imm11
                lo_branch_taken = true;
                lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                break;
            }
            case 0x21: { // BAL it, imm11
                lo_write_vi     = (it != 0u);
                lo_vi_dst       = static_cast<uint8_t>(it);
                lo_vi_val       = static_cast<uint16_t>(((cur_pc + 16u) & s.micro_mask) >> 3);
                lo_branch_taken = true;
                lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                break;
            }
            case 0x24: { // JR is
                lo_branch_taken = true;
                lo_branch_tgt   = (static_cast<uint32_t>(s.vi[is]) << 3) & s.micro_mask;
                break;
            }
            case 0x25: { // JALR it, is
                lo_branch_taken = true;
                lo_branch_tgt   = (static_cast<uint32_t>(s.vi[is]) << 3) & s.micro_mask;
                lo_write_vi     = (it != 0u);
                lo_vi_dst       = static_cast<uint8_t>(it);
                lo_vi_val       = static_cast<uint16_t>(((cur_pc + 16u) & s.micro_mask) >> 3);
                break;
            }
            case 0x28: { // IBEQ it, is, imm11
                if (s.vi[it] == s.vi[is]) {
                    lo_branch_taken = true;
                    lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                }
                break;
            }
            case 0x29: { // IBNE it, is, imm11
                if (s.vi[it] != s.vi[is]) {
                    lo_branch_taken = true;
                    lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                }
                break;
            }
            case 0x2C: { // IBLTZ is, imm11
                if (static_cast<int16_t>(s.vi[is]) < 0) {
                    lo_branch_taken = true;
                    lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                }
                break;
            }
            case 0x2D: { // IBGTZ is, imm11
                if (static_cast<int16_t>(s.vi[is]) > 0) {
                    lo_branch_taken = true;
                    lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                }
                break;
            }
            case 0x2E: { // IBLEZ is, imm11
                if (static_cast<int16_t>(s.vi[is]) <= 0) {
                    lo_branch_taken = true;
                    lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                }
                break;
            }
            case 0x2F: { // IBGEZ is, imm11
                if (static_cast<int16_t>(s.vi[is]) >= 0) {
                    lo_branch_taken = true;
                    lo_branch_tgt   = static_cast<uint32_t>(static_cast<int32_t>(cur_pc + 8u) + sign_ext11(lo) * 8) & s.micro_mask;
                }
                break;
            }
            case 0x40: { // Lower Special1 / Special2
                const uint32_t func = lo & 0x3Fu;
                if (func < 0x3Cu) {
                    switch (func) {
                        case 0x30: // IADD id, is, it
                            lo_write_vi = (id != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(id);
                            lo_vi_val   = static_cast<uint16_t>(s.vi[is] + s.vi[it]);
                            break;
                        case 0x31: // ISUB id, is, it
                            lo_write_vi = (id != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(id);
                            lo_vi_val   = static_cast<uint16_t>(s.vi[is] - s.vi[it]);
                            break;
                        case 0x32: // IADDI it, is, imm5
                            lo_write_vi = (it != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(it);
                            lo_vi_val   = static_cast<uint16_t>(static_cast<int32_t>(s.vi[is]) + sign_ext5(lo >> 6));
                            break;
                        case 0x34: // IAND id, is, it
                            lo_write_vi = (id != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(id);
                            lo_vi_val   = static_cast<uint16_t>(s.vi[is] & s.vi[it]);
                            break;
                        case 0x35: // IOR id, is, it
                            lo_write_vi = (id != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(id);
                            lo_vi_val   = static_cast<uint16_t>(s.vi[is] | s.vi[it]);
                            break;
                        default:
                            break;
                    }
                } else {
                    const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (func & 3u);
                    switch (sp2) {
                        case 0x30: { // MOVE ft, fs
                            lo_vf_val   = s.vf[fs];
                            lo_write_vf = (ft != 0u);
                            lo_vf_dst   = static_cast<uint8_t>(ft);
                            lo_vf_mask  = static_cast<uint8_t>(dest);
                            break;
                        }
                        case 0x31: { // MR32 ft, fs
                            lo_vf_val.u[0] = s.vf[fs].u[1];
                            lo_vf_val.u[1] = s.vf[fs].u[2];
                            lo_vf_val.u[2] = s.vf[fs].u[3];
                            lo_vf_val.u[3] = s.vf[fs].u[0];
                            lo_write_vf    = (ft != 0u);
                            lo_vf_dst      = static_cast<uint8_t>(ft);
                            lo_vf_mask     = static_cast<uint8_t>(dest);
                            break;
                        }
                        case 0x34: { // LQI ft, (is++)
                            lo_vf_val   = vu_mem_read_qword(s, s.vi[is]);
                            lo_write_vf = (ft != 0u);
                            lo_vf_dst   = static_cast<uint8_t>(ft);
                            lo_vf_mask  = static_cast<uint8_t>(dest);
                            lo_write_vi = (is != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(is);
                            lo_vi_val   = static_cast<uint16_t>(s.vi[is] + 1u);
                            break;
                        }
                        case 0x35: { // SQI fs, (it++)
                            vu_mem_write_qword_masked(s, s.vi[it], s.vf[fs], dest);
                            lo_write_vi = (it != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(it);
                            lo_vi_val   = static_cast<uint16_t>(s.vi[it] + 1u);
                            break;
                        }
                        case 0x36: { // LQD ft, (--is)
                            const uint16_t addr = static_cast<uint16_t>(s.vi[is] - 1u);
                            lo_vf_val   = vu_mem_read_qword(s, addr);
                            lo_write_vf = (ft != 0u);
                            lo_vf_dst   = static_cast<uint8_t>(ft);
                            lo_vf_mask  = static_cast<uint8_t>(dest);
                            lo_write_vi = (is != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(is);
                            lo_vi_val   = addr;
                            break;
                        }
                        case 0x37: { // SQD fs, (--it)
                            const uint16_t addr = static_cast<uint16_t>(s.vi[it] - 1u);
                            vu_mem_write_qword_masked(s, addr, s.vf[fs], dest);
                            lo_write_vi = (it != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(it);
                            lo_vi_val   = addr;
                            break;
                        }
                        case 0x38: { // DIV Q, fs.fsf, ft.ftf
                            s.q_pending = vu_fdiv_div(s.vf[fs].u[fsf], s.vf[ft].u[ftf], fdiv_status_id);
                            s.q_delay   = 7;
                            fdiv_issued = true;
                            break;
                        }
                        case 0x39: { // SQRT Q, ft.ftf
                            s.q_pending = vu_fdiv_sqrt(s.vf[ft].u[ftf], fdiv_status_id);
                            s.q_delay   = 7;
                            fdiv_issued = true;
                            break;
                        }
                        case 0x3A: { // RSQRT Q, fs.fsf, ft.ftf
                            s.q_pending = vu_fdiv_rsqrt(s.vf[fs].u[fsf], s.vf[ft].u[ftf], fdiv_status_id);
                            s.q_delay   = 13;
                            fdiv_issued = true;
                            break;
                        }
                        case 0x3B: { // WAITQ (already flushed at cycle start)
                            break;
                        }
                        case 0x3C: { // MTIR it, fs.fsf
                            lo_write_vi = (it != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(it);
                            lo_vi_val   = static_cast<uint16_t>(s.vf[fs].u[fsf] & 0xFFFFu);
                            break;
                        }
                        case 0x3D: { // MFIR ft, is (sign-extended 16 -> 32)
                            const uint32_t sx = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(s.vi[is])));
                            lo_vf_val.u[0] = sx;
                            lo_vf_val.u[1] = sx;
                            lo_vf_val.u[2] = sx;
                            lo_vf_val.u[3] = sx;
                            lo_write_vf    = (ft != 0u);
                            lo_vf_dst      = static_cast<uint8_t>(ft);
                            lo_vf_mask     = static_cast<uint8_t>(dest);
                            break;
                        }
                        case 0x3E: { // ILWR it, (is)
                            lo_write_vi = (it != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(it);
                            lo_vi_val   = vu_mem_read_ilw(s, s.vi[is], dest);
                            break;
                        }
                        case 0x3F: { // ISWR it, (is)
                            vu_mem_write_isw(s, s.vi[is], dest, s.vi[it]);
                            break;
                        }
                        case 0x40: { // RNEXT ft, R
                            s.r = vu_rnext_val(s.r);
                            lo_vf_val.u[0] = s.r;
                            lo_vf_val.u[1] = s.r;
                            lo_vf_val.u[2] = s.r;
                            lo_vf_val.u[3] = s.r;
                            lo_write_vf    = (ft != 0u);
                            lo_vf_dst      = static_cast<uint8_t>(ft);
                            lo_vf_mask     = static_cast<uint8_t>(dest);
                            break;
                        }
                        case 0x41: { // RGET ft, R
                            lo_vf_val.u[0] = s.r;
                            lo_vf_val.u[1] = s.r;
                            lo_vf_val.u[2] = s.r;
                            lo_vf_val.u[3] = s.r;
                            lo_write_vf    = (ft != 0u);
                            lo_vf_dst      = static_cast<uint8_t>(ft);
                            lo_vf_mask     = static_cast<uint8_t>(dest);
                            break;
                        }
                        case 0x42: { // RINIT R, fs.fsf
                            s.r = 0x3F800000u | (s.vf[fs].u[fsf] & 0x7FFFFFu);
                            break;
                        }
                        case 0x43: { // RXOR R, fs.fsf
                            s.r = 0x3F800000u | ((s.r ^ s.vf[fs].u[fsf]) & 0x7FFFFFu);
                            break;
                        }
                        case 0x64: { // MFP ft, P (VU1)
                            if (s.is_vu1) {
                                lo_vf_val.u[0] = s.p;
                                lo_vf_val.u[1] = s.p;
                                lo_vf_val.u[2] = s.p;
                                lo_vf_val.u[3] = s.p;
                                lo_write_vf    = (ft != 0u);
                                lo_vf_dst      = static_cast<uint8_t>(ft);
                                lo_vf_mask     = static_cast<uint8_t>(dest);
                            }
                            break;
                        }
                        case 0x68: { // XTOP it (VU1)
                            if (s.is_vu1) {
                                lo_write_vi = (it != 0u);
                                lo_vi_dst   = static_cast<uint8_t>(it);
                                lo_vi_val   = s.top;
                            }
                            break;
                        }
                        case 0x69: { // XITOP it
                            lo_write_vi = (it != 0u);
                            lo_vi_dst   = static_cast<uint8_t>(it);
                            lo_vi_val   = s.itop;
                            break;
                        }
                        case 0x6C: { // XGKICK is (VU1)
                            if (s.is_vu1) {
                                lo_do_xgkick = true;
                                lo_xgkick_qw = s.vi[is] & 0x3FFu;
                            }
                            break;
                        }
                        case 0x70: { // ESADD P, fs
                            if (s.is_vu1) {
                                const float x = vu_sanitize_in(s.vf[fs].u[0]);
                                const float y = vu_sanitize_in(s.vf[fs].u[1]);
                                const float z = vu_sanitize_in(s.vf[fs].u[2]);
                                s.p_pending = ps2_clamp_u32(f32_to_u32(x * x + y * y + z * z));
                                s.p_delay   = 11;
                            }
                            break;
                        }
                        case 0x71: { // ERSADD P, fs
                            if (s.is_vu1) {
                                const float x = vu_sanitize_in(s.vf[fs].u[0]);
                                const float y = vu_sanitize_in(s.vf[fs].u[1]);
                                const float z = vu_sanitize_in(s.vf[fs].u[2]);
                                const float sum = x * x + y * y + z * z;
                                s.p_pending = (sum == 0.0f) ? kFmaxBits : ps2_clamp_u32(f32_to_u32(1.0f / sum));
                                s.p_delay   = 18;
                            }
                            break;
                        }
                        case 0x72: { // ELENG P, fs
                            if (s.is_vu1) {
                                const float x = vu_sanitize_in(s.vf[fs].u[0]);
                                const float y = vu_sanitize_in(s.vf[fs].u[1]);
                                const float z = vu_sanitize_in(s.vf[fs].u[2]);
                                s.p_pending = ps2_clamp_u32(f32_to_u32(std::sqrt(x * x + y * y + z * z)));
                                s.p_delay   = 18;
                            }
                            break;
                        }
                        case 0x73: { // ERLENG P, fs
                            if (s.is_vu1) {
                                const float x = vu_sanitize_in(s.vf[fs].u[0]);
                                const float y = vu_sanitize_in(s.vf[fs].u[1]);
                                const float z = vu_sanitize_in(s.vf[fs].u[2]);
                                const float len = std::sqrt(x * x + y * y + z * z);
                                s.p_pending = (len == 0.0f) ? kFmaxBits : ps2_clamp_u32(f32_to_u32(1.0f / len));
                                s.p_delay   = 24;
                            }
                            break;
                        }
                        case 0x74: { // EATANxy P, fs
                            if (s.is_vu1) {
                                s.p_pending = vu_efu_eatan_ratio(vu_sanitize_in(s.vf[fs].u[1]),
                                                                 vu_sanitize_in(s.vf[fs].u[0]));
                                s.p_delay   = 54;
                            }
                            break;
                        }
                        case 0x75: { // EATANxz P, fs
                            if (s.is_vu1) {
                                s.p_pending = vu_efu_eatan_ratio(vu_sanitize_in(s.vf[fs].u[2]),
                                                                 vu_sanitize_in(s.vf[fs].u[0]));
                                s.p_delay   = 54;
                            }
                            break;
                        }
                        case 0x76: { // ESUM P, fs
                            if (s.is_vu1) {
                                const float sum = vu_sanitize_in(s.vf[fs].u[0]) +
                                                  vu_sanitize_in(s.vf[fs].u[1]) +
                                                  vu_sanitize_in(s.vf[fs].u[2]) +
                                                  vu_sanitize_in(s.vf[fs].u[3]);
                                s.p_pending = ps2_clamp_u32(f32_to_u32(sum));
                                s.p_delay   = 12;
                            }
                            break;
                        }
                        case 0x78: { // ERCPR P, fs.fsf
                            if (s.is_vu1) {
                                uint32_t dummy_id = 0;
                                s.p_pending = vu_fdiv_div(0x3F800000u, s.vf[fs].u[fsf], dummy_id);
                                s.p_delay   = 12;
                            }
                            break;
                        }
                        case 0x79: { // ESQRT P, fs.fsf
                            if (s.is_vu1) {
                                uint32_t dummy_id = 0;
                                s.p_pending = vu_fdiv_sqrt(s.vf[fs].u[fsf], dummy_id);
                                s.p_delay   = 12;
                            }
                            break;
                        }
                        case 0x7A: { // ERSQRT P, fs.fsf
                            if (s.is_vu1) {
                                uint32_t dummy_id = 0;
                                s.p_pending = vu_fdiv_rsqrt(0x3F800000u, s.vf[fs].u[fsf], dummy_id);
                                s.p_delay   = 18;
                            }
                            break;
                        }
                        case 0x7B: { // WAITP (already flushed at cycle start)
                            break;
                        }
                        case 0x7C: { // ESIN P, fs.fsf
                            if (s.is_vu1) {
                                s.p_pending = vu_efu_esin(s.vf[fs].u[fsf]);
                                s.p_delay   = 29;
                            }
                            break;
                        }
                        case 0x7D: { // EATAN P, fs.fsf
                            if (s.is_vu1) {
                                s.p_pending = vu_efu_eatan_ratio(vu_sanitize_in(s.vf[fs].u[fsf]), 1.0f);
                                s.p_delay   = 54;
                            }
                            break;
                        }
                        case 0x7E: { // EEXP P, fs.fsf
                            if (s.is_vu1) {
                                s.p_pending = vu_efu_eexp(s.vf[fs].u[fsf]);
                                s.p_delay   = 44;
                            }
                            break;
                        }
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

    // 3. Commit UPPER and LOWER destinations simultaneously
    if (ures.write_acc) {
        apply_vf_masked(s.acc, ures.val, ures.dest_mask);
    }
    if (ures.write_vf && ures.dst_reg != 0u) {
        apply_vf_masked(s.vf[ures.dst_reg], ures.val, ures.dest_mask);
    }
    if (lo_write_vf && lo_vf_dst != 0u) {
        apply_vf_masked(s.vf[lo_vf_dst], lo_vf_val, lo_vf_mask);
    }
    if (lo_write_vi && lo_vi_dst != 0u) {
        s.vi[lo_vi_dst] = lo_vi_val;
    }
    if (lo_write_i) {
        s.i = lo_i_val;
    }

    // 4. Advance 4-cycle MAC / STATUS / CLIP pipelines
    // Shift pipe: [3] <- [2] <- [1] <- [0], new value enters [0]
    uint32_t next_mac    = s.mac_pipe[0];
    uint32_t next_status = s.status_pipe[0];
    uint32_t next_clip   = s.clip_pipe[0];

    if (ures.update_mac) {
        next_mac    = ures.new_mac;
        next_status = status_from_mac(next_status, next_mac);
    }
    if (fdiv_issued) {
        // FDIV updates I(4)/D(5) + sticky IS(10)/DS(11)
        next_status = (next_status & ~0x30u) | fdiv_status_id | (fdiv_status_id << 6);
        next_status &= 0xFFFu;
    }
    if (ures.do_clip) {
        next_clip = ((next_clip << 6) | ures.clip_bits) & 0xFFFFFFu;
    }

    for (int i = 3; i > 0; --i) {
        s.mac_pipe[i]    = s.mac_pipe[i - 1];
        s.status_pipe[i] = s.status_pipe[i - 1];
        s.clip_pipe[i]   = s.clip_pipe[i - 1];
    }
    s.mac_pipe[0]    = next_mac;
    s.status_pipe[0] = next_status;
    s.clip_pipe[0]   = next_clip;

    // FCSET / FSSET immediately override current and in-flight flag pipes
    if (lo_set_clip) {
        s.clip = lo_clip_val;
        for (int i = 0; i < 4; ++i) s.clip_pipe[i] = lo_clip_val;
    }
    if (lo_set_status) {
        s.status = lo_status_val;
        for (int i = 0; i < 4; ++i) {
            s.status_pipe[i] = (s.status_pipe[i] & 0x3Fu) | (lo_status_val & 0xFC0u);
        }
    }

    // Re-enforce VF0 / VI0 invariants
    s.vf[0].u[0] = 0u;
    s.vf[0].u[1] = 0u;
    s.vf[0].u[2] = 0u;
    s.vf[0].u[3] = 0x3F800000u;
    s.vi[0]      = 0u;

    // 5. Execute XGKICK if issued
    if (lo_do_xgkick) {
        fire_xgkick(s, lo_xgkick_qw);
    }

    // 6. Compute next PC (handling branch delay slot and E-bit delay slot)
    uint32_t next_pc = (cur_pc + 8u) & s.micro_mask;
    if (s.branch_pending) {
        next_pc          = s.branch_target & s.micro_mask;
        s.branch_pending = 0u;
    }
    if (lo_branch_taken) {
        s.branch_pending = 1u;
        s.branch_target  = lo_branch_tgt & s.micro_mask;
    }

    s.pc = next_pc;

    if (s.e_bit_delay) {
        // Just completed the E-bit delay slot -> halt!
        s.e_bit_delay = 0u;
        s.running     = 0u;
        s.tpc         = (next_pc >> 3);
        s.vpu_stat   &= s.is_vu1 ? ~0x100u : ~0x1u;
        flush_all_pipes(s);
    } else if (e_bit) {
        s.e_bit_delay = 1u;
    }

    return 1u;
}

uint32_t VuInterp::run_micro(VuState& s, uint32_t start_pc_bytes, uint32_t max_cycles) {
    ScopedVuRoundZero rz_guard;

    s.pc             = start_pc_bytes & s.micro_mask & ~7u;
    s.running        = 1u;
    s.e_bit_delay    = 0u;
    s.branch_pending = 0u;
    s.vpu_stat      |= s.is_vu1 ? 0x100u : 0x1u;

    // Initialize flag & FMAC stall pipes at microprogram start
    for (int i = 0; i < 4; ++i) {
        s.mac_pipe[i]    = s.mac;
        s.status_pipe[i] = s.status;
        s.clip_pipe[i]   = s.clip;
    }
    for (int i = 0; i < 3; ++i) {
        s.fmac_pipe_dst[i]  = 0u;
        s.fmac_pipe_mask[i] = 0u;
    }

    uint32_t cycles = 0u;
    while (s.running && cycles < max_cycles) {
        cycles += step(s);
    }
    if (s.running) {
        // Cycle cap hit -> stop cleanly
        s.running  = 0u;
        s.tpc      = (s.pc >> 3);
        s.vpu_stat &= s.is_vu1 ? ~0x100u : ~0x1u;
        flush_all_pipes(s);
    }
    return cycles;
}

// ============================================================================
// EE COP2 VU0 Macro Mode
// ============================================================================

void VuInterp::exec_cop2_macro(VuState& s, uint32_t ee_insn) {
    ScopedVuRoundZero rz_guard;

    // Ensure VF0 / VI0 invariants
    s.vf[0].u[0] = 0u;
    s.vf[0].u[1] = 0u;
    s.vf[0].u[2] = 0u;
    s.vf[0].u[3] = 0x3F800000u;
    s.vi[0]      = 0u;

    // Flush any pending Q/P from prior VU0 micro execution
    if (s.q_delay > 0) {
        s.q       = s.q_pending;
        s.q_delay = 0;
    }

    const uint32_t func = ee_insn & 0x3Fu;

    // VCALLMS (0x38) & VCALLMSR (0x39)
    if (func == 0x38u) {
        const uint32_t pc_bytes = ((ee_insn >> 6) & 0x7FFFu) << 3;
        call_ms(s, pc_bytes);
        return;
    }
    if (func == 0x39u) {
        call_msr(s);
        return;
    }

    const uint32_t dest = (ee_insn >> 21) & 0xFu;
    const uint32_t ft   = (ee_insn >> 16) & 0x1Fu;
    const uint32_t it   = ft & 0xFu;
    const uint32_t fs   = (ee_insn >> 11) & 0x1Fu;
    const uint32_t is   = fs & 0xFu;
    const uint32_t fd   = (ee_insn >> 6) & 0x1Fu;
    const uint32_t id   = fd & 0xFu;
    const uint32_t fsf  = (ee_insn >> 21) & 3u;
    const uint32_t ftf  = (ee_insn >> 23) & 3u;

    // Lower Special1 integer ops in COP2 macro mode (0x30..0x35)
    if (func >= 0x30u && func <= 0x35u) {
        switch (func) {
            case 0x30: if (id) s.vi[id] = static_cast<uint16_t>(s.vi[is] + s.vi[it]); break;
            case 0x31: if (id) s.vi[id] = static_cast<uint16_t>(s.vi[is] - s.vi[it]); break;
            case 0x32: if (it) s.vi[it] = static_cast<uint16_t>(static_cast<int32_t>(s.vi[is]) + sign_ext5(ee_insn >> 6)); break;
            case 0x34: if (id) s.vi[id] = static_cast<uint16_t>(s.vi[is] & s.vi[it]); break;
            case 0x35: if (id) s.vi[id] = static_cast<uint16_t>(s.vi[is] | s.vi[it]); break;
            default: break;
        }
        s.vi[0] = 0u;
        return;
    }

    // Lower Special2 ops in COP2 macro mode (sp2 >= 0x30)
    if (func >= 0x3Cu) {
        const uint32_t sp2 = (fd << 2) | (func & 3u);
        if (sp2 >= 0x30u) {
            uint32_t fdiv_id = 0u;
            switch (sp2) {
                case 0x30: // VMOVE
                    if (ft) apply_vf_masked(s.vf[ft], s.vf[fs], dest);
                    break;
                case 0x31: { // VMR32
                    Vec4f tmp{};
                    tmp.u[0] = s.vf[fs].u[1];
                    tmp.u[1] = s.vf[fs].u[2];
                    tmp.u[2] = s.vf[fs].u[3];
                    tmp.u[3] = s.vf[fs].u[0];
                    if (ft) apply_vf_masked(s.vf[ft], tmp, dest);
                    break;
                }
                case 0x34: { // VLQI
                    const Vec4f v = vu_mem_read_qword(s, s.vi[is]);
                    if (ft) apply_vf_masked(s.vf[ft], v, dest);
                    if (is) s.vi[is] = static_cast<uint16_t>(s.vi[is] + 1u);
                    break;
                }
                case 0x35: { // VSQI
                    vu_mem_write_qword_masked(s, s.vi[it], s.vf[fs], dest);
                    if (it) s.vi[it] = static_cast<uint16_t>(s.vi[it] + 1u);
                    break;
                }
                case 0x36: { // VLQD
                    const uint16_t addr = static_cast<uint16_t>(s.vi[is] - 1u);
                    if (is) s.vi[is] = addr;
                    const Vec4f v = vu_mem_read_qword(s, addr);
                    if (ft) apply_vf_masked(s.vf[ft], v, dest);
                    break;
                }
                case 0x37: { // VSQD
                    const uint16_t addr = static_cast<uint16_t>(s.vi[it] - 1u);
                    if (it) s.vi[it] = addr;
                    vu_mem_write_qword_masked(s, addr, s.vf[fs], dest);
                    break;
                }
                case 0x38: // VDIV
                    s.q      = vu_fdiv_div(s.vf[fs].u[fsf], s.vf[ft].u[ftf], fdiv_id);
                    s.status = ((s.status & ~0x30u) | fdiv_id | (fdiv_id << 6)) & 0xFFFu;
                    break;
                case 0x39: // VSQRT
                    s.q      = vu_fdiv_sqrt(s.vf[ft].u[ftf], fdiv_id);
                    s.status = ((s.status & ~0x30u) | fdiv_id | (fdiv_id << 6)) & 0xFFFu;
                    break;
                case 0x3A: // VRSQRT
                    s.q      = vu_fdiv_rsqrt(s.vf[fs].u[fsf], s.vf[ft].u[ftf], fdiv_id);
                    s.status = ((s.status & ~0x30u) | fdiv_id | (fdiv_id << 6)) & 0xFFFu;
                    break;
                case 0x3B: // VWAITQ
                    break;
                case 0x3C: // VMTIR
                    if (it) s.vi[it] = static_cast<uint16_t>(s.vf[fs].u[fsf] & 0xFFFFu);
                    break;
                case 0x3D: { // VMFIR
                    const uint32_t sx = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(s.vi[is])));
                    Vec4f tmp{};
                    tmp.u[0] = tmp.u[1] = tmp.u[2] = tmp.u[3] = sx;
                    if (ft) apply_vf_masked(s.vf[ft], tmp, dest);
                    break;
                }
                case 0x3E: // VILWR
                    if (it) s.vi[it] = vu_mem_read_ilw(s, s.vi[is], dest);
                    break;
                case 0x3F: // VISWR
                    vu_mem_write_isw(s, s.vi[is], dest, s.vi[it]);
                    break;
                case 0x40: { // VRNEXT
                    s.r = vu_rnext_val(s.r);
                    Vec4f tmp{};
                    tmp.u[0] = tmp.u[1] = tmp.u[2] = tmp.u[3] = s.r;
                    if (ft) apply_vf_masked(s.vf[ft], tmp, dest);
                    break;
                }
                case 0x41: { // VRGET
                    Vec4f tmp{};
                    tmp.u[0] = tmp.u[1] = tmp.u[2] = tmp.u[3] = s.r;
                    if (ft) apply_vf_masked(s.vf[ft], tmp, dest);
                    break;
                }
                case 0x42: // VRINIT
                    s.r = 0x3F800000u | (s.vf[fs].u[fsf] & 0x7FFFFFu);
                    break;
                case 0x43: // VRXOR
                    s.r = 0x3F800000u | ((s.r ^ s.vf[fs].u[fsf]) & 0x7FFFFFu);
                    break;
                default:
                    break;
            }
            s.vf[0].u[0] = 0u; s.vf[0].u[1] = 0u; s.vf[0].u[2] = 0u; s.vf[0].u[3] = 0x3F800000u;
            s.vi[0]      = 0u;
            return;
        }
    }

    // Upper FMAC / CLIP / FTOI / ITOF / ABS / MAX / MIN / NOP (immediate flag visibility in macro mode!)
    UpperResult ures{};
    eval_upper(s, ee_insn, s.q, ures);
    if (ures.write_acc) {
        apply_vf_masked(s.acc, ures.val, ures.dest_mask);
    }
    if (ures.write_vf && ures.dst_reg != 0u) {
        apply_vf_masked(s.vf[ures.dst_reg], ures.val, ures.dest_mask);
    }
    if (ures.update_mac) {
        s.mac    = ures.new_mac;
        s.status = status_from_mac(s.status, s.mac);
        for (int i = 0; i < 4; ++i) {
            s.mac_pipe[i]    = s.mac;
            s.status_pipe[i] = s.status;
        }
    }
    if (ures.do_clip) {
        s.clip = ((s.clip << 6) | ures.clip_bits) & 0xFFFFFFu;
        for (int i = 0; i < 4; ++i) s.clip_pipe[i] = s.clip;
    }

    s.vf[0].u[0] = 0u; s.vf[0].u[1] = 0u; s.vf[0].u[2] = 0u; s.vf[0].u[3] = 0x3F800000u;
    s.vi[0]      = 0u;
}

uint32_t VuInterp::read_vi(const VuState& s, uint32_t reg) {
    const uint32_t r = reg & 31u;
    if (r == 0u) return 0u;
    if (r < 16u) {
        // CFC2 sign-extends 16-bit VI registers to 32 bits on PS2 EE
        return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(s.vi[r])));
    }
    switch (r) {
        case 16: return s.status & 0xFFFu;
        case 17: return s.mac & 0xFFFFu;
        case 18: return s.clip & 0xFFFFFFu;
        case 20: return s.r;
        case 21: return s.i;
        case 22: return s.q;
        case 26: return s.tpc;
        case 27: return s.cmsar0;
        case 28: return s.fbrst;
        case 29: {
            uint32_t st = s.vpu_stat;
            if (!s.is_vu1 && s.vu1_peer) {
                if (s.machine_ptr) s.machine_ptr->sync_mtvu();
                st = (st & ~0x100u) | (s.vu1_peer->running ? 0x100u : 0u);
            }
            return st;
        }
        case 31: return s.cmsar1;
        default: return 0u;
    }
}

void VuInterp::write_vi(VuState& s, uint32_t reg, uint32_t val) {
    const uint32_t r = reg & 31u;
    if (r == 0u) return;
    if (r < 16u) {
        s.vi[r] = static_cast<uint16_t>(val);
        return;
    }
    switch (r) {
        case 16:
            s.status = val & 0xFFFu;
            for (int i = 0; i < 4; ++i) s.status_pipe[i] = s.status;
            break;
        case 17:
            // MAC is hardware read-only via CTC2
            break;
        case 18:
            s.clip = val & 0xFFFFFFu;
            for (int i = 0; i < 4; ++i) s.clip_pipe[i] = s.clip;
            break;
        case 20:
            s.r = 0x3F800000u | (val & 0x7FFFFFu);
            break;
        case 21:
            s.i = val;
            break;
        case 22:
            s.q       = val;
            s.q_delay = 0;
            break;
        case 27:
            s.cmsar0 = val & 0x1FFu;
            break;
        case 28:
            s.fbrst = val;
            if (val & 0x002u) {
                // Reset VU0 flags/exec state
                s.running = 0u;
                s.status = s.mac = s.clip = 0u;
                s.q_delay = 0;
                s.vpu_stat &= ~0x1u;
            }
            if ((val & 0x200u) && !s.is_vu1 && s.vu1_peer) {
                if (s.machine_ptr) s.machine_ptr->sync_mtvu();
                // Reset VU1 flags/exec state
                s.vu1_peer->running = 0u;
                s.vu1_peer->status = s.vu1_peer->mac = s.vu1_peer->clip = 0u;
                s.vu1_peer->q_delay = s.vu1_peer->p_delay = 0;
                s.vu1_peer->vpu_stat &= ~0x100u;
            }
            break;
        case 31:
            s.cmsar1 = val & 0x7FFu;
            break;
        default:
            break;
    }
}

void VuInterp::call_ms(VuState& s, uint32_t pc_bytes) {
    if (s.machine_ptr && s.machine_ptr->vu_jit && s.machine_ptr->vu_jit->is_enabled()) {
        s.machine_ptr->vu_jit->run_micro(s, pc_bytes);
    } else {
        run_micro(s, pc_bytes);
    }
}

void VuInterp::call_msr(VuState& s) {
    call_ms(s, s.cmsar0 << 3);
}

void VuInterp::write_micro(VuState& s, uint32_t byte_offset, const void* src, size_t len) {
    if (!src || len == 0 || !s.micro_mem) return;
    const uint8_t* p = static_cast<const uint8_t*>(src);
    for (size_t i = 0; i < len; ++i) {
        s.micro_mem[(byte_offset + i) & s.micro_mask] = p[i];
    }
    s.micro_gen++;
}

void VuInterp::write_data(VuState& s, uint32_t byte_offset, const void* src, size_t len) {
    if (!src || len == 0 || !s.data_mem) return;
    const uint8_t* p = static_cast<const uint8_t*>(src);
    for (size_t i = 0; i < len; ++i) {
        s.data_mem[(byte_offset + i) & s.data_mask] = p[i];
    }
}

} // namespace cod3
