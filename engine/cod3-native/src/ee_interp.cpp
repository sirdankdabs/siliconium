#include "cod3/ee_cpu.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/memory.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <mutex>
#include <unordered_map>
#include <vector>

namespace cod3 {

namespace {

// ============================================================================
// Bit-exact R5900 Helper Utilities
// ============================================================================

inline int64_t sext32(uint32_t v) noexcept {
    return static_cast<int64_t>(static_cast<int32_t>(v));
}

inline int64_t sext16(uint32_t v) noexcept {
    return static_cast<int64_t>(static_cast<int16_t>(static_cast<uint16_t>(v)));
}

inline int32_t sat_add_i32(int32_t a, int32_t b) noexcept {
    const int64_t s = static_cast<int64_t>(a) + static_cast<int64_t>(b);
    if (s > INT32_MAX) return INT32_MAX;
    if (s < INT32_MIN) return INT32_MIN;
    return static_cast<int32_t>(s);
}

inline int32_t sat_sub_i32(int32_t a, int32_t b) noexcept {
    const int64_t s = static_cast<int64_t>(a) - static_cast<int64_t>(b);
    if (s > INT32_MAX) return INT32_MAX;
    if (s < INT32_MIN) return INT32_MIN;
    return static_cast<int32_t>(s);
}

inline int16_t sat_add_i16(int16_t a, int16_t b) noexcept {
    const int32_t s = static_cast<int32_t>(a) + static_cast<int32_t>(b);
    if (s > INT16_MAX) return INT16_MAX;
    if (s < INT16_MIN) return INT16_MIN;
    return static_cast<int16_t>(s);
}

inline int16_t sat_sub_i16(int16_t a, int16_t b) noexcept {
    const int32_t s = static_cast<int32_t>(a) - static_cast<int32_t>(b);
    if (s > INT16_MAX) return INT16_MAX;
    if (s < INT16_MIN) return INT16_MIN;
    return static_cast<int16_t>(s);
}

inline int8_t sat_add_i8(int8_t a, int8_t b) noexcept {
    const int32_t s = static_cast<int32_t>(a) + static_cast<int32_t>(b);
    if (s > INT8_MAX) return INT8_MAX;
    if (s < INT8_MIN) return INT8_MIN;
    return static_cast<int8_t>(s);
}

inline int8_t sat_sub_i8(int8_t a, int8_t b) noexcept {
    const int32_t s = static_cast<int32_t>(a) - static_cast<int32_t>(b);
    if (s > INT8_MAX) return INT8_MAX;
    if (s < INT8_MIN) return INT8_MIN;
    return static_cast<int8_t>(s);
}

inline uint32_t sat_add_u32(uint32_t a, uint32_t b) noexcept {
    const uint64_t s = static_cast<uint64_t>(a) + static_cast<uint64_t>(b);
    return (s > UINT32_MAX) ? UINT32_MAX : static_cast<uint32_t>(s);
}

inline uint32_t sat_sub_u32(uint32_t a, uint32_t b) noexcept {
    return (a > b) ? (a - b) : 0u;
}

inline uint16_t sat_add_u16(uint16_t a, uint16_t b) noexcept {
    const uint32_t s = static_cast<uint32_t>(a) + static_cast<uint32_t>(b);
    return (s > UINT16_MAX) ? UINT16_MAX : static_cast<uint16_t>(s);
}

inline uint16_t sat_sub_u16(uint16_t a, uint16_t b) noexcept {
    return (a > b) ? static_cast<uint16_t>(a - b) : 0u;
}

inline uint8_t sat_add_u8(uint8_t a, uint8_t b) noexcept {
    const uint32_t s = static_cast<uint32_t>(a) + static_cast<uint32_t>(b);
    return (s > UINT8_MAX) ? UINT8_MAX : static_cast<uint8_t>(s);
}

inline uint8_t sat_sub_u8(uint8_t a, uint8_t b) noexcept {
    return (a > b) ? static_cast<uint8_t>(a - b) : 0u;
}

inline int32_t clamp_i64_to_i32(int64_t v) noexcept {
    if (v > INT32_MAX) return INT32_MAX;
    if (v < INT32_MIN) return INT32_MIN;
    return static_cast<int32_t>(v);
}

inline int16_t clamp_i32_to_i16(int32_t v) noexcept {
    if (v > INT16_MAX) return INT16_MAX;
    if (v < INT16_MIN) return INT16_MIN;
    return static_cast<int16_t>(v);
}

inline uint32_t r5900_plzcw_word(uint32_t v) noexcept {
    // Count leading bits matching MSB, minus 1 (range 0..31)
    if (v & 0x80000000u) {
        v = ~v;
    }
    if (v == 0u) return 31u;
    return static_cast<uint32_t>(__builtin_clz(v)) - 1u;
}

// PS2 COP1 sign-magnitude ordering for MAX.S / MIN.S (treats -0.0 < +0.0)
inline int32_t ps2_f32_ordered_key(uint32_t u) noexcept {
    const uint32_t c = ps2_clamp_u32(u);
    if (c & 0x80000000u) {
        return -static_cast<int32_t>(c & 0x7FFFFFFFu);
    }
    return static_cast<int32_t>(c);
}

inline int32_t ps2_cvt_w_s(uint32_t u) noexcept {
    const uint32_t c = ps2_clamp_u32(u);
    const float f = u32_to_f32(c);
    if (f >= 2147483648.0f) return INT32_MAX;
    if (f <= -2147483648.0f) return INT32_MIN;
    return static_cast<int32_t>(f);
}

inline uint32_t vu0_fallback_read_vi(const VuState& vu, uint32_t reg) noexcept {
    reg &= 31u;
    if (reg == 0u) return 0u;
    if (reg < 16u) return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(vu.vi[reg])));
    switch (reg) {
        case 16: return vu.status;
        case 17: return vu.mac;
        case 18: return vu.clip;
        case 20: return vu.r;
        case 21: return vu.i;
        case 22: return vu.q;
        case 26: return vu.tpc;
        case 27: return vu.cmsar0;
        case 28: return vu.fbrst;
        case 29: return vu.vpu_stat;
        case 31: return vu.cmsar1;
        default: return 0u;
    }
}

inline void vu0_fallback_write_vi(VuState& vu, uint32_t reg, uint32_t val) noexcept {
    reg &= 31u;
    if (reg == 0u) return;
    if (reg < 16u) {
        vu.vi[reg] = static_cast<uint16_t>(val);
        return;
    }
    switch (reg) {
        case 16: vu.status = val & 0xFFFu; break;
        case 17: vu.mac = val & 0xFFFFu; break;
        case 18: vu.clip = val & 0xFFFFFFu; break;
        case 20: vu.r = 0x3F800000u | (val & 0x007FFFFFu); break;
        case 21: vu.i = val; break;
        case 22: vu.q = val; break;
        case 26: vu.tpc = val; break;
        case 27: vu.cmsar0 = val & 0xFFFFu; break;
        case 28: vu.fbrst = val; break;
        case 31: vu.cmsar1 = val & 0xFFFFu; break;
        default: break;
    }
}

inline void write_gpr64(EeState& s, uint32_t reg, uint64_t val) noexcept {
    if (reg != 0u) {
        s.gpr[reg].u64[0] = val;
    }
}

inline void write_gpr32_sext(EeState& s, uint32_t reg, uint32_t val) noexcept {
    if (reg != 0u) {
        s.gpr[reg].i64[0] = sext32(val);
    }
}

inline void write_gpr128(EeState& s, uint32_t reg, const QWord& q) noexcept {
    if (reg != 0u) {
        s.gpr[reg] = q;
    }
}

// Returns true if insn is a branch or jump with a delay slot (or ERET/SYSCALL/BREAK handled specially)
inline bool is_branch_or_jump(uint32_t insn) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    switch (op) {
        case 0x00: {
            const uint32_t fn = insn & 0x3Fu;
            return fn == 0x08u || fn == 0x09u; // JR, JALR
        }
        case 0x01: {
            const uint32_t rt = (insn >> 16) & 0x1Fu;
            return rt <= 0x03u || (rt >= 0x10u && rt <= 0x13u); // BLTZ/BGEZ (+L/+AL/+ALL)
        }
        case 0x02: case 0x03: // J, JAL
        case 0x04: case 0x05: case 0x06: case 0x07: // BEQ, BNE, BLEZ, BGTZ
        case 0x14: case 0x15: case 0x16: case 0x17: // BEQL, BNEL, BLEZL, BGTZL
            return true;
        case 0x10: case 0x11: case 0x12: { // BC0*, BC1*, BC2*
            const uint32_t rs = (insn >> 21) & 0x1Fu;
            return rs == 0x08u;
        }
        default:
            return false;
    }
}

// ============================================================================
// MMI (Opcode 0x1C) Execution
// ============================================================================

void exec_mmi0(EeState& s, uint32_t insn) noexcept {
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t sa = (insn >> 6) & 0x1Fu;
    const QWord a = s.gpr[rs];
    const QWord b = s.gpr[rt];
    QWord r{};

    switch (sa) {
        case 0x00: // PADDW
            for (int i = 0; i < 4; ++i) r.u32[i] = a.u32[i] + b.u32[i];
            break;
        case 0x01: // PSUBW
            for (int i = 0; i < 4; ++i) r.u32[i] = a.u32[i] - b.u32[i];
            break;
        case 0x02: // PCGTW
            for (int i = 0; i < 4; ++i) r.u32[i] = (a.i32[i] > b.i32[i]) ? 0xFFFFFFFFu : 0u;
            break;
        case 0x03: // PMAXW
            for (int i = 0; i < 4; ++i) r.i32[i] = (a.i32[i] > b.i32[i]) ? a.i32[i] : b.i32[i];
            break;
        case 0x04: // PADDH
            for (int i = 0; i < 8; ++i) r.u16[i] = static_cast<uint16_t>(a.u16[i] + b.u16[i]);
            break;
        case 0x05: // PSUBH
            for (int i = 0; i < 8; ++i) r.u16[i] = static_cast<uint16_t>(a.u16[i] - b.u16[i]);
            break;
        case 0x06: // PCGTH
            for (int i = 0; i < 8; ++i) r.u16[i] = (a.i16[i] > b.i16[i]) ? 0xFFFFu : 0u;
            break;
        case 0x07: // PMAXH
            for (int i = 0; i < 8; ++i) r.i16[i] = (a.i16[i] > b.i16[i]) ? a.i16[i] : b.i16[i];
            break;
        case 0x08: // PADDB
            for (int i = 0; i < 16; ++i) r.u8[i] = static_cast<uint8_t>(a.u8[i] + b.u8[i]);
            break;
        case 0x09: // PSUBB
            for (int i = 0; i < 16; ++i) r.u8[i] = static_cast<uint8_t>(a.u8[i] - b.u8[i]);
            break;
        case 0x0A: // PCGTB
            for (int i = 0; i < 16; ++i) r.u8[i] = (a.i8[i] > b.i8[i]) ? 0xFFu : 0u;
            break;
        case 0x10: // PADDSW
            for (int i = 0; i < 4; ++i) r.i32[i] = sat_add_i32(a.i32[i], b.i32[i]);
            break;
        case 0x11: // PSUBSW
            for (int i = 0; i < 4; ++i) r.i32[i] = sat_sub_i32(a.i32[i], b.i32[i]);
            break;
        case 0x12: // PEXTLW: [rt0, rs0, rt1, rs1]
            r.u32[0] = b.u32[0]; r.u32[1] = a.u32[0];
            r.u32[2] = b.u32[1]; r.u32[3] = a.u32[1];
            break;
        case 0x13: // PPACW
            r.u32[0] = b.u32[0]; r.u32[1] = b.u32[2];
            r.u32[2] = a.u32[0]; r.u32[3] = a.u32[2];
            break;
        case 0x14: // PADDSH
            for (int i = 0; i < 8; ++i) r.i16[i] = sat_add_i16(a.i16[i], b.i16[i]);
            break;
        case 0x15: // PSUBSH
            for (int i = 0; i < 8; ++i) r.i16[i] = sat_sub_i16(a.i16[i], b.i16[i]);
            break;
        case 0x16: // PEXTLH
            for (int i = 0; i < 4; ++i) {
                r.u16[2 * i]     = b.u16[i];
                r.u16[2 * i + 1] = a.u16[i];
            }
            break;
        case 0x17: // PPACH
            for (int i = 0; i < 4; ++i) {
                r.u16[i]     = b.u16[2 * i];
                r.u16[i + 4] = a.u16[2 * i];
            }
            break;
        case 0x18: // PADDSB
            for (int i = 0; i < 16; ++i) r.i8[i] = sat_add_i8(a.i8[i], b.i8[i]);
            break;
        case 0x19: // PSUBSB
            for (int i = 0; i < 16; ++i) r.i8[i] = sat_sub_i8(a.i8[i], b.i8[i]);
            break;
        case 0x1A: // PEXTLB
            for (int i = 0; i < 8; ++i) {
                r.u8[2 * i]     = b.u8[i];
                r.u8[2 * i + 1] = a.u8[i];
            }
            break;
        case 0x1B: // PPACB
            for (int i = 0; i < 8; ++i) {
                r.u8[i]     = b.u8[2 * i];
                r.u8[i + 8] = a.u8[2 * i];
            }
            break;
        case 0x1E: // PEXT5 (16-bit RGBA5551 -> 32-bit RGBA8888 across 4 words from rt)
            for (int i = 0; i < 4; ++i) {
                const uint32_t v = b.u32[i];
                const uint32_t c0 = ((v >> 0) & 0x1Fu) << 3;
                const uint32_t c1 = ((v >> 5) & 0x1Fu) << 11;
                const uint32_t c2 = ((v >> 10) & 0x1Fu) << 19;
                const uint32_t c3 = ((v >> 15) & 0x01u) << 31;
                r.u32[i] = c0 | c1 | c2 | c3;
            }
            break;
        case 0x1F: // PPAC5 (32-bit RGBA8888 -> 16-bit RGBA5551 across 4 words from rt)
            for (int i = 0; i < 4; ++i) {
                const uint32_t v = b.u32[i];
                const uint32_t c0 = (v >> 3) & 0x1Fu;
                const uint32_t c1 = ((v >> 11) & 0x1Fu) << 5;
                const uint32_t c2 = ((v >> 19) & 0x1Fu) << 10;
                const uint32_t c3 = ((v >> 31) & 0x01u) << 15;
                r.u32[i] = c0 | c1 | c2 | c3;
            }
            break;
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown MMI0 sa=0x%02x insn=0x%08x", sa, insn);
            return;
    }
    write_gpr128(s, rd, r);
}

void exec_mmi1(EeState& s, uint32_t insn) noexcept {
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t sa = (insn >> 6) & 0x1Fu;
    const QWord a = s.gpr[rs];
    const QWord b = s.gpr[rt];
    QWord r{};

    switch (sa) {
        case 0x01: // PABSW (uses rt)
            for (int i = 0; i < 4; ++i) {
                if (b.i32[i] == INT32_MIN) r.i32[i] = INT32_MAX;
                else r.i32[i] = (b.i32[i] < 0) ? -b.i32[i] : b.i32[i];
            }
            break;
        case 0x02: // PCEQW
            for (int i = 0; i < 4; ++i) r.u32[i] = (a.u32[i] == b.u32[i]) ? 0xFFFFFFFFu : 0u;
            break;
        case 0x03: // PMINW
            for (int i = 0; i < 4; ++i) r.i32[i] = (a.i32[i] < b.i32[i]) ? a.i32[i] : b.i32[i];
            break;
        case 0x04: // PADSBH (lo 4 halfwords = sub, hi 4 halfwords = add)
            for (int i = 0; i < 4; ++i) r.u16[i]     = static_cast<uint16_t>(a.u16[i] - b.u16[i]);
            for (int i = 4; i < 8; ++i) r.u16[i]     = static_cast<uint16_t>(a.u16[i] + b.u16[i]);
            break;
        case 0x05: // PABSH (uses rt)
            for (int i = 0; i < 8; ++i) {
                if (b.i16[i] == INT16_MIN) r.i16[i] = INT16_MAX;
                else r.i16[i] = (b.i16[i] < 0) ? static_cast<int16_t>(-b.i16[i]) : b.i16[i];
            }
            break;
        case 0x06: // PCEQH
            for (int i = 0; i < 8; ++i) r.u16[i] = (a.u16[i] == b.u16[i]) ? 0xFFFFu : 0u;
            break;
        case 0x07: // PMINH
            for (int i = 0; i < 8; ++i) r.i16[i] = (a.i16[i] < b.i16[i]) ? a.i16[i] : b.i16[i];
            break;
        case 0x0A: // PCEQB
            for (int i = 0; i < 16; ++i) r.u8[i] = (a.u8[i] == b.u8[i]) ? 0xFFu : 0u;
            break;
        case 0x10: // PADDUW
            for (int i = 0; i < 4; ++i) r.u32[i] = sat_add_u32(a.u32[i], b.u32[i]);
            break;
        case 0x11: // PSUBUW
            for (int i = 0; i < 4; ++i) r.u32[i] = sat_sub_u32(a.u32[i], b.u32[i]);
            break;
        case 0x12: // PEXTUW: [rt2, rs2, rt3, rs3]
            r.u32[0] = b.u32[2]; r.u32[1] = a.u32[2];
            r.u32[2] = b.u32[3]; r.u32[3] = a.u32[3];
            break;
        case 0x14: // PADDUH
            for (int i = 0; i < 8; ++i) r.u16[i] = sat_add_u16(a.u16[i], b.u16[i]);
            break;
        case 0x15: // PSUBUH
            for (int i = 0; i < 8; ++i) r.u16[i] = sat_sub_u16(a.u16[i], b.u16[i]);
            break;
        case 0x16: // PEXTUH
            for (int i = 0; i < 4; ++i) {
                r.u16[2 * i]     = b.u16[i + 4];
                r.u16[2 * i + 1] = a.u16[i + 4];
            }
            break;
        case 0x18: // PADDUB
            for (int i = 0; i < 16; ++i) r.u8[i] = sat_add_u8(a.u8[i], b.u8[i]);
            break;
        case 0x19: // PSUBUB
            for (int i = 0; i < 16; ++i) r.u8[i] = sat_sub_u8(a.u8[i], b.u8[i]);
            break;
        case 0x1A: // PEXTUB
            for (int i = 0; i < 8; ++i) {
                r.u8[2 * i]     = b.u8[i + 8];
                r.u8[2 * i + 1] = a.u8[i + 8];
            }
            break;
        case 0x1B: { // QFSRV: (rs || rt) >> SA (rs is upper 128 bits, rt is lower 128 bits)
            const uint32_t shift = s.sa & 0x7Fu;
            if (shift == 0u) {
                r.u128 = b.u128;
            } else {
                r.u128 = (b.u128 >> shift) | (a.u128 << (128u - shift));
            }
            break;
        }
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown MMI1 sa=0x%02x insn=0x%08x", sa, insn);
            return;
    }
    write_gpr128(s, rd, r);
}

void exec_mmi2(EeState& s, uint32_t insn) noexcept {
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t sa = (insn >> 6) & 0x1Fu;
    const QWord a = s.gpr[rs];
    const QWord b = s.gpr[rt];
    QWord r{};

    switch (sa) {
        case 0x00: { // PMADDW
            const int64_t acc0 = (static_cast<int64_t>(static_cast<int32_t>(s.hi)) << 32) | static_cast<uint32_t>(s.lo);
            const int64_t acc1 = (static_cast<int64_t>(static_cast<int32_t>(s.hi1)) << 32) | static_cast<uint32_t>(s.lo1);
            const int64_t r0 = acc0 + static_cast<int64_t>(a.i32[0]) * static_cast<int64_t>(b.i32[0]);
            const int64_t r1 = acc1 + static_cast<int64_t>(a.i32[2]) * static_cast<int64_t>(b.i32[2]);
            s.lo  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0)));
            s.hi  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(r0) >> 32)));
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(r1) >> 32)));
            r.i64[0] = r0;
            r.i64[1] = r1;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x02: { // PSLLVW
            const uint32_t s0 = a.u32[0] & 31u;
            const uint32_t s1 = a.u32[2] & 31u;
            r.i64[0] = sext32(b.u32[0] << s0);
            r.i64[1] = sext32(b.u32[2] << s1);
            write_gpr128(s, rd, r);
            return;
        }
        case 0x03: { // PSRLVW
            const uint32_t s0 = a.u32[0] & 31u;
            const uint32_t s1 = a.u32[2] & 31u;
            r.i64[0] = sext32(b.u32[0] >> s0);
            r.i64[1] = sext32(b.u32[2] >> s1);
            write_gpr128(s, rd, r);
            return;
        }
        case 0x04: { // PMSUBW
            const int64_t acc0 = (static_cast<int64_t>(static_cast<int32_t>(s.hi)) << 32) | static_cast<uint32_t>(s.lo);
            const int64_t acc1 = (static_cast<int64_t>(static_cast<int32_t>(s.hi1)) << 32) | static_cast<uint32_t>(s.lo1);
            const int64_t r0 = acc0 - static_cast<int64_t>(a.i32[0]) * static_cast<int64_t>(b.i32[0]);
            const int64_t r1 = acc1 - static_cast<int64_t>(a.i32[2]) * static_cast<int64_t>(b.i32[2]);
            s.lo  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0)));
            s.hi  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(r0) >> 32)));
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(r1) >> 32)));
            r.i64[0] = r0;
            r.i64[1] = r1;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x08: // PMFHI
            r.u64[0] = s.hi;
            r.u64[1] = s.hi1;
            write_gpr128(s, rd, r);
            return;
        case 0x09: // PMFLO
            r.u64[0] = s.lo;
            r.u64[1] = s.lo1;
            write_gpr128(s, rd, r);
            return;
        case 0x0A: // PINTH: interleave upper 4 halfwords of rs with lower 4 halfwords of rt
            for (int i = 0; i < 4; ++i) {
                r.u16[2 * i]     = b.u16[i];
                r.u16[2 * i + 1] = a.u16[i + 4];
            }
            write_gpr128(s, rd, r);
            return;
        case 0x0C: { // PMULTW
            const int64_t r0 = static_cast<int64_t>(a.i32[0]) * static_cast<int64_t>(b.i32[0]);
            const int64_t r1 = static_cast<int64_t>(a.i32[2]) * static_cast<int64_t>(b.i32[2]);
            s.lo  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0)));
            s.hi  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(r0) >> 32)));
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(r1) >> 32)));
            r.i64[0] = r0;
            r.i64[1] = r1;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x0D: { // PDIVW
            auto do_div = [](int32_t num, int32_t den, uint64_t& lo_out, uint64_t& hi_out) {
                if (den == 0) {
                    lo_out = static_cast<uint64_t>(num >= 0 ? -1LL : 1LL);
                    hi_out = static_cast<uint64_t>(static_cast<int64_t>(num));
                } else if (num == INT32_MIN && den == -1) {
                    lo_out = static_cast<uint64_t>(static_cast<int64_t>(INT32_MIN));
                    hi_out = 0;
                } else {
                    lo_out = static_cast<uint64_t>(static_cast<int64_t>(num / den));
                    hi_out = static_cast<uint64_t>(static_cast<int64_t>(num % den));
                }
            };
            do_div(a.i32[0], b.i32[0], s.lo, s.hi);
            do_div(a.i32[2], b.i32[2], s.lo1, s.hi1);
            return;
        }
        case 0x0E: // PCPYLD: lo = rt.u64[0], hi = rs.u64[0]
            r.u64[0] = b.u64[0];
            r.u64[1] = a.u64[0];
            write_gpr128(s, rd, r);
            return;
        case 0x10: { // PMADDH
            int32_t p[8];
            for (int i = 0; i < 8; ++i) p[i] = static_cast<int32_t>(a.i16[i]) * static_cast<int32_t>(b.i16[i]);
            uint32_t lo_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.lo & 0xFFFFFFFFu) + p[0]);
            uint32_t lo_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.lo >> 32) + p[1]);
            uint32_t hi_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.hi & 0xFFFFFFFFu) + p[2]);
            uint32_t hi_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.hi >> 32) + p[3]);
            uint32_t lo1_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.lo1 & 0xFFFFFFFFu) + p[4]);
            uint32_t lo1_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.lo1 >> 32) + p[5]);
            uint32_t hi1_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.hi1 & 0xFFFFFFFFu) + p[6]);
            uint32_t hi1_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.hi1 >> 32) + p[7]);
            s.lo  = (static_cast<uint64_t>(lo_w1) << 32) | lo_w0;
            s.hi  = (static_cast<uint64_t>(hi_w1) << 32) | hi_w0;
            s.lo1 = (static_cast<uint64_t>(lo1_w1) << 32) | lo1_w0;
            s.hi1 = (static_cast<uint64_t>(hi1_w1) << 32) | hi1_w0;
            r.u32[0] = lo_w0; r.u32[1] = hi_w0; r.u32[2] = lo1_w0; r.u32[3] = hi1_w0;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x11: { // PHMADH
            int32_t p[8];
            for (int i = 0; i < 8; ++i) p[i] = static_cast<int32_t>(a.i16[i]) * static_cast<int32_t>(b.i16[i]);
            uint32_t d0 = static_cast<uint32_t>(p[0] + p[1]);
            uint32_t d1 = static_cast<uint32_t>(p[2] + p[3]);
            uint32_t d2 = static_cast<uint32_t>(p[4] + p[5]);
            uint32_t d3 = static_cast<uint32_t>(p[6] + p[7]);
            s.lo  = (static_cast<uint64_t>(static_cast<uint32_t>(p[1])) << 32) | d0;
            s.hi  = (static_cast<uint64_t>(static_cast<uint32_t>(p[3])) << 32) | d1;
            s.lo1 = (static_cast<uint64_t>(static_cast<uint32_t>(p[5])) << 32) | d2;
            s.hi1 = (static_cast<uint64_t>(static_cast<uint32_t>(p[7])) << 32) | d3;
            r.u32[0] = d0; r.u32[1] = d1; r.u32[2] = d2; r.u32[3] = d3;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x12: // PAND
            r.u64[0] = a.u64[0] & b.u64[0];
            r.u64[1] = a.u64[1] & b.u64[1];
            write_gpr128(s, rd, r);
            return;
        case 0x13: // PXOR
            r.u64[0] = a.u64[0] ^ b.u64[0];
            r.u64[1] = a.u64[1] ^ b.u64[1];
            write_gpr128(s, rd, r);
            return;
        case 0x14: { // PMSUBH
            int32_t p[8];
            for (int i = 0; i < 8; ++i) p[i] = static_cast<int32_t>(a.i16[i]) * static_cast<int32_t>(b.i16[i]);
            uint32_t lo_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.lo & 0xFFFFFFFFu) - p[0]);
            uint32_t lo_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.lo >> 32) - p[1]);
            uint32_t hi_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.hi & 0xFFFFFFFFu) - p[2]);
            uint32_t hi_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.hi >> 32) - p[3]);
            uint32_t lo1_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.lo1 & 0xFFFFFFFFu) - p[4]);
            uint32_t lo1_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.lo1 >> 32) - p[5]);
            uint32_t hi1_w0 = static_cast<uint32_t>(static_cast<int32_t>(s.hi1 & 0xFFFFFFFFu) - p[6]);
            uint32_t hi1_w1 = static_cast<uint32_t>(static_cast<int32_t>(s.hi1 >> 32) - p[7]);
            s.lo  = (static_cast<uint64_t>(lo_w1) << 32) | lo_w0;
            s.hi  = (static_cast<uint64_t>(hi_w1) << 32) | hi_w0;
            s.lo1 = (static_cast<uint64_t>(lo1_w1) << 32) | lo1_w0;
            s.hi1 = (static_cast<uint64_t>(hi1_w1) << 32) | hi1_w0;
            r.u32[0] = lo_w0; r.u32[1] = hi_w0; r.u32[2] = lo1_w0; r.u32[3] = hi1_w0;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x15: { // PHMSBH
            int32_t p[8];
            for (int i = 0; i < 8; ++i) p[i] = static_cast<int32_t>(a.i16[i]) * static_cast<int32_t>(b.i16[i]);
            uint32_t d0 = static_cast<uint32_t>(p[1] - p[0]);
            uint32_t d1 = static_cast<uint32_t>(p[3] - p[2]);
            uint32_t d2 = static_cast<uint32_t>(p[5] - p[4]);
            uint32_t d3 = static_cast<uint32_t>(p[7] - p[6]);
            s.lo  = (static_cast<uint64_t>(static_cast<uint32_t>(p[1])) << 32) | d0;
            s.hi  = (static_cast<uint64_t>(static_cast<uint32_t>(p[3])) << 32) | d1;
            s.lo1 = (static_cast<uint64_t>(static_cast<uint32_t>(p[5])) << 32) | d2;
            s.hi1 = (static_cast<uint64_t>(static_cast<uint32_t>(p[7])) << 32) | d3;
            r.u32[0] = d0; r.u32[1] = d1; r.u32[2] = d2; r.u32[3] = d3;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x1A: // PEXEH (rt)
            r.u16[0] = b.u16[2]; r.u16[1] = b.u16[1]; r.u16[2] = b.u16[0]; r.u16[3] = b.u16[3];
            r.u16[4] = b.u16[6]; r.u16[5] = b.u16[5]; r.u16[6] = b.u16[4]; r.u16[7] = b.u16[7];
            write_gpr128(s, rd, r);
            return;
        case 0x1B: // PREVH (rt)
            r.u16[0] = b.u16[3]; r.u16[1] = b.u16[2]; r.u16[2] = b.u16[1]; r.u16[3] = b.u16[0];
            r.u16[4] = b.u16[7]; r.u16[5] = b.u16[6]; r.u16[6] = b.u16[5]; r.u16[7] = b.u16[4];
            write_gpr128(s, rd, r);
            return;
        case 0x1C: { // PMULTH
            int32_t p[8];
            for (int i = 0; i < 8; ++i) p[i] = static_cast<int32_t>(a.i16[i]) * static_cast<int32_t>(b.i16[i]);
            s.lo  = (static_cast<uint64_t>(static_cast<uint32_t>(p[1])) << 32) | static_cast<uint32_t>(p[0]);
            s.hi  = (static_cast<uint64_t>(static_cast<uint32_t>(p[3])) << 32) | static_cast<uint32_t>(p[2]);
            s.lo1 = (static_cast<uint64_t>(static_cast<uint32_t>(p[5])) << 32) | static_cast<uint32_t>(p[4]);
            s.hi1 = (static_cast<uint64_t>(static_cast<uint32_t>(p[7])) << 32) | static_cast<uint32_t>(p[6]);
            r.i32[0] = p[0]; r.i32[1] = p[2]; r.i32[2] = p[4]; r.i32[3] = p[6];
            write_gpr128(s, rd, r);
            return;
        }
        case 0x1D: { // PDIVBW: 4 words of rs divided by sign-extended rt.i16[0]
            const int32_t den = static_cast<int32_t>(b.i16[0]);
            uint32_t q[4], rem[4];
            for (int i = 0; i < 4; ++i) {
                const int32_t num = a.i32[i];
                if (den == 0) {
                    q[i] = static_cast<uint32_t>(num >= 0 ? -1 : 1);
                    rem[i] = static_cast<uint32_t>(num);
                } else if (num == INT32_MIN && den == -1) {
                    q[i] = static_cast<uint32_t>(INT32_MIN);
                    rem[i] = 0u;
                } else {
                    q[i] = static_cast<uint32_t>(num / den);
                    rem[i] = static_cast<uint32_t>(num % den);
                }
            }
            s.lo  = (static_cast<uint64_t>(q[1]) << 32) | q[0];
            s.lo1 = (static_cast<uint64_t>(q[3]) << 32) | q[2];
            s.hi  = (static_cast<uint64_t>(rem[1]) << 32) | rem[0];
            s.hi1 = (static_cast<uint64_t>(rem[3]) << 32) | rem[2];
            return;
        }
        case 0x1E: // PEXEW (rt)
            r.u32[0] = b.u32[2]; r.u32[1] = b.u32[1]; r.u32[2] = b.u32[0]; r.u32[3] = b.u32[3];
            write_gpr128(s, rd, r);
            return;
        case 0x1F: // PROT3W (rt)
            r.u32[0] = b.u32[1]; r.u32[1] = b.u32[2]; r.u32[2] = b.u32[0]; r.u32[3] = b.u32[3];
            write_gpr128(s, rd, r);
            return;
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown MMI2 sa=0x%02x insn=0x%08x", sa, insn);
            return;
    }
}

void exec_mmi3(EeState& s, uint32_t insn) noexcept {
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t sa = (insn >> 6) & 0x1Fu;
    const QWord a = s.gpr[rs];
    const QWord b = s.gpr[rt];
    QWord r{};

    switch (sa) {
        case 0x00: { // PMADDUW
            const uint64_t acc0 = (static_cast<uint64_t>(static_cast<uint32_t>(s.hi)) << 32) | static_cast<uint32_t>(s.lo);
            const uint64_t acc1 = (static_cast<uint64_t>(static_cast<uint32_t>(s.hi1)) << 32) | static_cast<uint32_t>(s.lo1);
            const uint64_t r0 = acc0 + static_cast<uint64_t>(a.u32[0]) * static_cast<uint64_t>(b.u32[0]);
            const uint64_t r1 = acc1 + static_cast<uint64_t>(a.u32[2]) * static_cast<uint64_t>(b.u32[2]);
            s.lo  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0)));
            s.hi  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0 >> 32)));
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1 >> 32)));
            r.u64[0] = r0;
            r.u64[1] = r1;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x03: { // PSRAVW
            const uint32_t s0 = a.u32[0] & 31u;
            const uint32_t s1 = a.u32[2] & 31u;
            r.i64[0] = static_cast<int64_t>(b.i32[0] >> s0);
            r.i64[1] = static_cast<int64_t>(b.i32[2] >> s1);
            write_gpr128(s, rd, r);
            return;
        }
        case 0x08: // PMTHI
            s.hi  = a.u64[0];
            s.hi1 = a.u64[1];
            return;
        case 0x09: // PMTLO
            s.lo  = a.u64[0];
            s.lo1 = a.u64[1];
            return;
        case 0x0A: // PINTEH: even halfwords [rt0, rs0, rt2, rs2, rt4, rs4, rt6, rs6]
            for (int i = 0; i < 4; ++i) {
                r.u16[2 * i]     = b.u16[2 * i];
                r.u16[2 * i + 1] = a.u16[2 * i];
            }
            write_gpr128(s, rd, r);
            return;
        case 0x0C: { // PMULTUW
            const uint64_t r0 = static_cast<uint64_t>(a.u32[0]) * static_cast<uint64_t>(b.u32[0]);
            const uint64_t r1 = static_cast<uint64_t>(a.u32[2]) * static_cast<uint64_t>(b.u32[2]);
            s.lo  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0)));
            s.hi  = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r0 >> 32)));
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(r1 >> 32)));
            r.u64[0] = r0;
            r.u64[1] = r1;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x0D: { // PDIVUW
            auto do_divu = [](uint32_t num, uint32_t den, uint64_t& lo_out, uint64_t& hi_out) {
                if (den == 0u) {
                    lo_out = static_cast<uint64_t>(-1LL);
                    hi_out = static_cast<uint64_t>(sext32(num));
                } else {
                    lo_out = static_cast<uint64_t>(sext32(num / den));
                    hi_out = static_cast<uint64_t>(sext32(num % den));
                }
            };
            do_divu(a.u32[0], b.u32[0], s.lo, s.hi);
            do_divu(a.u32[2], b.u32[2], s.lo1, s.hi1);
            return;
        }
        case 0x0E: // PCPYUD: lo = rs.u64[1], hi = rt.u64[1] (R5900 quirk!)
            r.u64[0] = a.u64[1];
            r.u64[1] = b.u64[1];
            write_gpr128(s, rd, r);
            return;
        case 0x12: // POR
            r.u64[0] = a.u64[0] | b.u64[0];
            r.u64[1] = a.u64[1] | b.u64[1];
            write_gpr128(s, rd, r);
            return;
        case 0x13: // PNOR
            r.u64[0] = ~(a.u64[0] | b.u64[0]);
            r.u64[1] = ~(a.u64[1] | b.u64[1]);
            write_gpr128(s, rd, r);
            return;
        case 0x1A: // PEXCH (rt)
            r.u16[0] = b.u16[0]; r.u16[1] = b.u16[2]; r.u16[2] = b.u16[1]; r.u16[3] = b.u16[3];
            r.u16[4] = b.u16[4]; r.u16[5] = b.u16[6]; r.u16[6] = b.u16[5]; r.u16[7] = b.u16[7];
            write_gpr128(s, rd, r);
            return;
        case 0x1B: // PCPYH (rt)
            for (int i = 0; i < 4; ++i) r.u16[i]     = b.u16[0];
            for (int i = 4; i < 8; ++i) r.u16[i]     = b.u16[4];
            write_gpr128(s, rd, r);
            return;
        case 0x1E: // PEXCW (rt)
            r.u32[0] = b.u32[0]; r.u32[1] = b.u32[2]; r.u32[2] = b.u32[1]; r.u32[3] = b.u32[3];
            write_gpr128(s, rd, r);
            return;
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown MMI3 sa=0x%02x insn=0x%08x", sa, insn);
            return;
    }
}

void exec_mmi(EeState& s, uint32_t insn) noexcept {
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t sa = (insn >> 6) & 0x1Fu;
    const uint32_t fn = insn & 0x3Fu;

    switch (fn) {
        case 0x00: { // MADD
            const int64_t acc = (static_cast<int64_t>(static_cast<int32_t>(s.hi)) << 32) | static_cast<uint32_t>(s.lo);
            const int64_t res = acc + static_cast<int64_t>(s.gpr[rs].i32[0]) * static_cast<int64_t>(s.gpr[rt].i32[0]);
            s.lo = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
            s.hi = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(res) >> 32)));
            write_gpr64(s, rd, s.lo);
            return;
        }
        case 0x01: { // MADDU
            const uint64_t acc = (static_cast<uint64_t>(static_cast<uint32_t>(s.hi)) << 32) | static_cast<uint32_t>(s.lo);
            const uint64_t res = acc + static_cast<uint64_t>(s.gpr[rs].u32[0]) * static_cast<uint64_t>(s.gpr[rt].u32[0]);
            s.lo = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
            s.hi = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res >> 32)));
            write_gpr64(s, rd, s.lo);
            return;
        }
        case 0x04: { // PLZCW (writes lower 64 bits only: 2x 32-bit counts)
            if (rd != 0u) {
                const uint32_t c0 = r5900_plzcw_word(s.gpr[rs].u32[0]);
                const uint32_t c1 = r5900_plzcw_word(s.gpr[rs].u32[1]);
                s.gpr[rd].u32[0] = c0;
                s.gpr[rd].u32[1] = c1;
            }
            return;
        }
        case 0x08: exec_mmi0(s, insn); return;
        case 0x09: exec_mmi2(s, insn); return;
        case 0x10: write_gpr64(s, rd, s.hi1); return; // MFHI1
        case 0x11: s.hi1 = s.gpr[rs].u64[0]; return;  // MTHI1
        case 0x12: write_gpr64(s, rd, s.lo1); return; // MFLO1
        case 0x13: s.lo1 = s.gpr[rs].u64[0]; return;  // MTLO1
        case 0x18: { // MULT1
            const int64_t res = static_cast<int64_t>(s.gpr[rs].i32[0]) * static_cast<int64_t>(s.gpr[rt].i32[0]);
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(res) >> 32)));
            write_gpr64(s, rd, s.lo1);
            return;
        }
        case 0x19: { // MULTU1
            const uint64_t res = static_cast<uint64_t>(s.gpr[rs].u32[0]) * static_cast<uint64_t>(s.gpr[rt].u32[0]);
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res >> 32)));
            write_gpr64(s, rd, s.lo1);
            return;
        }
        case 0x1A: { // DIV1
            const int32_t num = s.gpr[rs].i32[0];
            const int32_t den = s.gpr[rt].i32[0];
            if (den == 0) {
                s.lo1 = static_cast<uint64_t>(num >= 0 ? -1LL : 1LL);
                s.hi1 = static_cast<uint64_t>(static_cast<int64_t>(num));
            } else if (num == INT32_MIN && den == -1) {
                s.lo1 = static_cast<uint64_t>(static_cast<int64_t>(INT32_MIN));
                s.hi1 = 0;
            } else {
                s.lo1 = static_cast<uint64_t>(static_cast<int64_t>(num / den));
                s.hi1 = static_cast<uint64_t>(static_cast<int64_t>(num % den));
            }
            return;
        }
        case 0x1B: { // DIVU1
            const uint32_t num = s.gpr[rs].u32[0];
            const uint32_t den = s.gpr[rt].u32[0];
            if (den == 0u) {
                s.lo1 = static_cast<uint64_t>(-1LL);
                s.hi1 = static_cast<uint64_t>(sext32(num));
            } else {
                s.lo1 = static_cast<uint64_t>(sext32(num / den));
                s.hi1 = static_cast<uint64_t>(sext32(num % den));
            }
            return;
        }
        case 0x20: { // MADD1
            const int64_t acc = (static_cast<int64_t>(static_cast<int32_t>(s.hi1)) << 32) | static_cast<uint32_t>(s.lo1);
            const int64_t res = acc + static_cast<int64_t>(s.gpr[rs].i32[0]) * static_cast<int64_t>(s.gpr[rt].i32[0]);
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(res) >> 32)));
            write_gpr64(s, rd, s.lo1);
            return;
        }
        case 0x21: { // MADDU1
            const uint64_t acc = (static_cast<uint64_t>(static_cast<uint32_t>(s.hi1)) << 32) | static_cast<uint32_t>(s.lo1);
            const uint64_t res = acc + static_cast<uint64_t>(s.gpr[rs].u32[0]) * static_cast<uint64_t>(s.gpr[rt].u32[0]);
            s.lo1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
            s.hi1 = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res >> 32)));
            write_gpr64(s, rd, s.lo1);
            return;
        }
        case 0x28: exec_mmi1(s, insn); return;
        case 0x29: exec_mmi3(s, insn); return;
        case 0x30: { // PMFHL
            QWord r{};
            switch (sa) {
                case 0: // PMFHL.LW
                    r.u32[0] = static_cast<uint32_t>(s.lo);
                    r.u32[1] = static_cast<uint32_t>(s.hi);
                    r.u32[2] = static_cast<uint32_t>(s.lo1);
                    r.u32[3] = static_cast<uint32_t>(s.hi1);
                    break;
                case 1: // PMFHL.UW
                    r.u32[0] = static_cast<uint32_t>(s.lo >> 32);
                    r.u32[1] = static_cast<uint32_t>(s.hi >> 32);
                    r.u32[2] = static_cast<uint32_t>(s.lo1 >> 32);
                    r.u32[3] = static_cast<uint32_t>(s.hi1 >> 32);
                    break;
                case 2: { // PMFHL.SLW
                    const int64_t v0 = (static_cast<int64_t>(static_cast<int32_t>(s.hi)) << 32) | static_cast<uint32_t>(s.lo);
                    const int64_t v1 = (static_cast<int64_t>(static_cast<int32_t>(s.hi1)) << 32) | static_cast<uint32_t>(s.lo1);
                    r.i64[0] = static_cast<int64_t>(clamp_i64_to_i32(v0));
                    r.i64[1] = static_cast<int64_t>(clamp_i64_to_i32(v1));
                    break;
                }
                case 3: // PMFHL.LH
                    r.u16[0] = static_cast<uint16_t>(s.lo);
                    r.u16[1] = static_cast<uint16_t>(s.lo >> 32);
                    r.u16[2] = static_cast<uint16_t>(s.hi);
                    r.u16[3] = static_cast<uint16_t>(s.hi >> 32);
                    r.u16[4] = static_cast<uint16_t>(s.lo1);
                    r.u16[5] = static_cast<uint16_t>(s.lo1 >> 32);
                    r.u16[6] = static_cast<uint16_t>(s.hi1);
                    r.u16[7] = static_cast<uint16_t>(s.hi1 >> 32);
                    break;
                case 4: // PMFHL.SH
                    r.i16[0] = clamp_i32_to_i16(static_cast<int32_t>(s.lo));
                    r.i16[1] = clamp_i32_to_i16(static_cast<int32_t>(s.lo >> 32));
                    r.i16[2] = clamp_i32_to_i16(static_cast<int32_t>(s.hi));
                    r.i16[3] = clamp_i32_to_i16(static_cast<int32_t>(s.hi >> 32));
                    r.i16[4] = clamp_i32_to_i16(static_cast<int32_t>(s.lo1));
                    r.i16[5] = clamp_i32_to_i16(static_cast<int32_t>(s.lo1 >> 32));
                    r.i16[6] = clamp_i32_to_i16(static_cast<int32_t>(s.hi1));
                    r.i16[7] = clamp_i32_to_i16(static_cast<int32_t>(s.hi1 >> 32));
                    break;
                default:
                    return;
            }
            write_gpr128(s, rd, r);
            return;
        }
        case 0x31: { // PMTHL.LW (sa == 0)
            if (sa == 0u) {
                s.lo  = (s.lo  & 0xFFFFFFFF00000000ULL) | s.gpr[rs].u32[0];
                s.hi  = (s.hi  & 0xFFFFFFFF00000000ULL) | s.gpr[rs].u32[1];
                s.lo1 = (s.lo1 & 0xFFFFFFFF00000000ULL) | s.gpr[rs].u32[2];
                s.hi1 = (s.hi1 & 0xFFFFFFFF00000000ULL) | s.gpr[rs].u32[3];
            }
            return;
        }
        case 0x34: { // PSLLH
            const uint32_t sh = sa & 15u;
            QWord r{};
            for (int i = 0; i < 8; ++i) r.u16[i] = static_cast<uint16_t>(s.gpr[rt].u16[i] << sh);
            write_gpr128(s, rd, r);
            return;
        }
        case 0x36: { // PSRLH
            const uint32_t sh = sa & 15u;
            QWord r{};
            for (int i = 0; i < 8; ++i) r.u16[i] = static_cast<uint16_t>(s.gpr[rt].u16[i] >> sh);
            write_gpr128(s, rd, r);
            return;
        }
        case 0x37: { // PSRAH
            const uint32_t sh = sa & 15u;
            QWord r{};
            for (int i = 0; i < 8; ++i) r.i16[i] = static_cast<int16_t>(s.gpr[rt].i16[i] >> sh);
            write_gpr128(s, rd, r);
            return;
        }
        case 0x3C: { // PSLLW
            const uint32_t sh = sa & 31u;
            QWord r{};
            for (int i = 0; i < 4; ++i) r.u32[i] = s.gpr[rt].u32[i] << sh;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x3E: { // PSRLW
            const uint32_t sh = sa & 31u;
            QWord r{};
            for (int i = 0; i < 4; ++i) r.u32[i] = s.gpr[rt].u32[i] >> sh;
            write_gpr128(s, rd, r);
            return;
        }
        case 0x3F: { // PSRAW
            const uint32_t sh = sa & 31u;
            QWord r{};
            for (int i = 0; i < 4; ++i) r.i32[i] = s.gpr[rt].i32[i] >> sh;
            write_gpr128(s, rd, r);
            return;
        }
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown MMI fn=0x%02x insn=0x%08x", fn, insn);
            return;
    }
}

// ============================================================================
// COP1 (PS2 FPU) Non-Branch Execution
// ============================================================================

void exec_cop1(EeState& s, uint32_t insn) noexcept {
    const uint32_t fmt = (insn >> 21) & 0x1Fu;
    const uint32_t ft  = (insn >> 16) & 0x1Fu;
    const uint32_t fs  = (insn >> 11) & 0x1Fu;
    const uint32_t fd  = (insn >> 6) & 0x1Fu;
    const uint32_t fn  = insn & 0x3Fu;

    switch (fmt) {
        case 0x00: // MFC1 rt, fs
            write_gpr32_sext(s, ft, s.fpr[fs].u);
            return;
        case 0x02: { // CFC1 rt, fs
            uint32_t v = 0u;
            if (fs == 0u) v = s.fcr0;
            else if (fs == 31u) v = s.fcr31;
            write_gpr32_sext(s, ft, v);
            return;
        }
        case 0x04: // MTC1 rt, fs
            s.fpr[fs].u = s.gpr[ft].u32[0];
            return;
        case 0x06: // CTC1 rt, fs
            if (fs == 31u) {
                s.fcr31 = s.gpr[ft].u32[0] & 0x0183C07Fu;
            }
            return;
        case 0x10: { // S-format
            switch (fn) {
                case 0x00: // ADD.S
                    s.fpr[fd].f = ps2_add_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x01: // SUB.S
                    s.fpr[fd].f = ps2_sub_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x02: // MUL.S
                    s.fpr[fd].f = ps2_mul_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x03: // DIV.S
                    s.fpr[fd].f = ps2_div_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x04: // SQRT.S
                    s.fpr[fd].f = ps2_sqrt_f32(s.fpr[ft].f);
                    return;
                case 0x05: // ABS.S
                    s.fpr[fd].u = s.fpr[fs].u & 0x7FFFFFFFu;
                    return;
                case 0x06: // MOV.S
                    s.fpr[fd].u = s.fpr[fs].u;
                    return;
                case 0x07: // NEG.S
                    s.fpr[fd].u = s.fpr[fs].u ^ 0x80000000u;
                    return;
                case 0x16: // RSQRT.S fd, fs, ft -> fs / sqrt(|ft|)
                    s.fpr[fd].f = ps2_rsqrt_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x18: // ADDA.S
                    s.fpu_acc.f = ps2_add_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x19: // SUBA.S
                    s.fpu_acc.f = ps2_sub_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x1A: // MULA.S
                    s.fpu_acc.f = ps2_mul_f32(s.fpr[fs].f, s.fpr[ft].f);
                    return;
                case 0x1C: { // MADD.S
                    const float prod = ps2_mul_f32(s.fpr[fs].f, s.fpr[ft].f);
                    s.fpr[fd].f = ps2_add_f32(s.fpu_acc.f, prod);
                    return;
                }
                case 0x1D: { // MSUB.S
                    const float prod = ps2_mul_f32(s.fpr[fs].f, s.fpr[ft].f);
                    s.fpr[fd].f = ps2_sub_f32(s.fpu_acc.f, prod);
                    return;
                }
                case 0x1E: { // MADDA.S
                    const float prod = ps2_mul_f32(s.fpr[fs].f, s.fpr[ft].f);
                    s.fpu_acc.f = ps2_add_f32(s.fpu_acc.f, prod);
                    return;
                }
                case 0x1F: { // MSUBA.S
                    const float prod = ps2_mul_f32(s.fpr[fs].f, s.fpr[ft].f);
                    s.fpu_acc.f = ps2_sub_f32(s.fpu_acc.f, prod);
                    return;
                }
                case 0x24: // CVT.W.S
                    s.fpr[fd].i = ps2_cvt_w_s(s.fpr[fs].u);
                    return;
                case 0x28: { // MAX.S
                    const uint32_t ua = ps2_clamp_u32(s.fpr[fs].u);
                    const uint32_t ub = ps2_clamp_u32(s.fpr[ft].u);
                    s.fpr[fd].u = (ps2_f32_ordered_key(ua) >= ps2_f32_ordered_key(ub)) ? ua : ub;
                    return;
                }
                case 0x29: { // MIN.S
                    const uint32_t ua = ps2_clamp_u32(s.fpr[fs].u);
                    const uint32_t ub = ps2_clamp_u32(s.fpr[ft].u);
                    s.fpr[fd].u = (ps2_f32_ordered_key(ua) <= ps2_f32_ordered_key(ub)) ? ua : ub;
                    return;
                }
                case 0x30: // C.F.S
                    s.fcr31 &= ~0x00800000u;
                    return;
                case 0x32: { // C.EQ.S
                    const float a = ps2_clamp_f32(s.fpr[fs].f);
                    const float b = ps2_clamp_f32(s.fpr[ft].f);
                    if (a == b) s.fcr31 |= 0x00800000u;
                    else s.fcr31 &= ~0x00800000u;
                    return;
                }
                case 0x34: { // C.LT.S
                    const float a = ps2_clamp_f32(s.fpr[fs].f);
                    const float b = ps2_clamp_f32(s.fpr[ft].f);
                    if (a < b) s.fcr31 |= 0x00800000u;
                    else s.fcr31 &= ~0x00800000u;
                    return;
                }
                case 0x36: { // C.LE.S
                    const float a = ps2_clamp_f32(s.fpr[fs].f);
                    const float b = ps2_clamp_f32(s.fpr[ft].f);
                    if (a <= b) s.fcr31 |= 0x00800000u;
                    else s.fcr31 &= ~0x00800000u;
                    return;
                }
                default:
                    log_msg(LogLevel::Warn, "ee_interp", "Unknown COP1.S fn=0x%02x insn=0x%08x", fn, insn);
                    return;
            }
        }
        case 0x14: { // W-format
            if (fn == 0x20u) { // CVT.S.W
                s.fpr[fd].f = static_cast<float>(s.fpr[fs].i);
            }
            return;
        }
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown COP1 fmt=0x%02x insn=0x%08x", fmt, insn);
            return;
    }
}

// ============================================================================
// COP0 Non-Branch Execution
// ============================================================================

inline bool cop0_irqs_enabled(uint32_t status) noexcept {
    return ((status & 0x00010001u) == 0x00010001u) && ((status & 0x6u) == 0u);
}

inline void handle_cop0_status_change(EeState& s, uint32_t old_status) noexcept {
    const bool was_en = cop0_irqs_enabled(old_status);
    const bool now_en = cop0_irqs_enabled(s.cop0[12]);
    if (!was_en && now_en) {
        // Exit current CPU run slice immediately so kernel dispatches any waiting IRQ
        s.exit_requested = 1u;
    } else if (!now_en) {
        // Never remain stuck with irq_pending=1 while COP0 Status masks interrupts
        s.irq_pending = 0u;
    }
}

void exec_cop0(EeState& s, uint32_t insn, bool& jumped_out, uint32_t& jump_pc) noexcept {
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t fn = insn & 0x3Fu;

    if (rs == 0x00u) { // MFC0 / MFPS / MFPC
        uint32_t val = 0u;
        if (rd == 9u) {
            uint64_t cyc = s.cycle;
            if (s.count_scale_shift != 0u && cyc >= s.count_scale_base) {
                cyc = s.count_scale_base + ((cyc - s.count_scale_base) >> (s.count_scale_shift & 31u));
            }
            s.cop0[9] = static_cast<uint32_t>(cyc);
            val = s.cop0[9];
        } else if (rd == 25u) {
            if ((insn & 1u) == 0u) {
                val = s.cop0[25];
            } else {
                const uint32_t sel = (insn >> 1) & 1u;
                val = s.pcr[sel];
            }
        } else {
            val = s.cop0[rd];
        }
        write_gpr32_sext(s, rt, val);
        return;
    }
    if (rs == 0x04u) { // MTC0 / MTPS / MTPC
        const uint32_t val = s.gpr[rt].u32[0];
        if (rd == 25u) {
            if ((insn & 1u) == 0u) {
                s.cop0[25] = val;
            } else {
                const uint32_t sel = (insn >> 1) & 1u;
                s.pcr[sel] = val;
            }
        } else if (rd == 12u) {
            const uint32_t old_st = s.cop0[12];
            s.cop0[12] = val;
            handle_cop0_status_change(s, old_st);
        } else if (rd != 15u) { // PRId is read-only
            s.cop0[rd] = val;
        }
        return;
    }
    if (rs >= 0x10u) {
        switch (fn) {
            case 0x01: // TLBR
            case 0x02: // TLBWI
            case 0x06: // TLBWR
            case 0x08: // TLBP
                return;
            case 0x18: { // ERET (immediate jump, no delay slot)
                const uint32_t old_st = s.cop0[12];
                if (s.cop0[12] & 0x4u) { // ERL
                    jump_pc = s.cop0[30]; // ErrorEPC
                    s.cop0[12] &= ~0x4u;
                } else {
                    jump_pc = s.cop0[14]; // EPC
                    s.cop0[12] &= ~0x2u;  // EXL
                }
                handle_cop0_status_change(s, old_st);
                jumped_out = true;
                return;
            }
            case 0x38: { // EI
                const uint32_t old_st = s.cop0[12];
                if ((s.cop0[12] & 0x20006u) != 0u || ((s.cop0[12] >> 3) & 3u) == 0u) {
                    s.cop0[12] |= 0x10000u; // EIE
                }
                handle_cop0_status_change(s, old_st);
                return;
            }
            case 0x39: { // DI
                const uint32_t old_st = s.cop0[12];
                if ((s.cop0[12] & 0x20006u) != 0u || ((s.cop0[12] >> 3) & 3u) == 0u) {
                    s.cop0[12] &= ~0x10000u; // EIE
                }
                handle_cop0_status_change(s, old_st);
                return;
            }
            default:
                log_msg(LogLevel::Warn, "ee_interp", "Unknown COP0 fn=0x%02x insn=0x%08x", fn, insn);
                return;
        }
    }
}

// ============================================================================
// COP2 (VU0 Macro Mode) Non-Branch Execution
// ============================================================================

void exec_cop2(EeState& s, uint32_t insn, EeStats* stats) {
    if (stats) stats->cop2_ops++;
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    const uint32_t fn = insn & 0x3Fu;

    VuState* vu0 = s.vu0_ptr;
    VuInterp* vui = s.machine_ptr ? s.machine_ptr->vu_interp : nullptr;

    switch (rs) {
        case 0x01: // QMFC2 rt, fs
            if (rt != 0u && vu0) {
                std::memcpy(&s.gpr[rt], &vu0->vf[rd], 16);
            }
            return;
        case 0x02: { // CFC2 rt, fs
            if (rt != 0u && vu0) {
                const uint32_t raw = vui ? vui->read_vi(*vu0, rd) : vu0_fallback_read_vi(*vu0, rd);
                if (rd < 16u) {
                    s.gpr[rt].i64[0] = sext16(raw);
                } else {
                    s.gpr[rt].i64[0] = sext32(raw);
                }
            }
            return;
        }
        case 0x05: // QMTC2 rt, fs
            if (rd != 0u && vu0) {
                std::memcpy(&vu0->vf[rd], &s.gpr[rt], 16);
            }
            return;
        case 0x06: // CTC2 rt, fs
            if (vu0) {
                const uint32_t val = s.gpr[rt].u32[0];
                if (vui) vui->write_vi(*vu0, rd, val);
                else vu0_fallback_write_vi(*vu0, rd, val);
            }
            return;
        default:
            if (rs >= 0x10u && vu0) {
                if (fn == 0x38u) { // VCALLMS
                    const uint32_t addr_bytes = ((insn >> 6) & 0x7FFFu) * 8u;
                    if (vui) vui->call_ms(*vu0, addr_bytes);
                    return;
                }
                if (fn == 0x39u) { // VCALLMSR
                    if (vui) vui->call_msr(*vu0);
                    return;
                }
                if (vui) {
                    vui->exec_cop2_macro(*vu0, insn);
                }
            }
            return;
    }
}

// ============================================================================
// Single Non-Branch Instruction Execution (shared by normal step, delay slot,
// and EeJit fallback trampoline!)
// ============================================================================

void exec_non_branch(EeState& s, uint32_t insn, uint32_t pc,
                     bool& jumped_out, uint32_t& jump_pc, EeStats* stats) {
    if (insn == 0u) return; // NOP fastpath

    Memory* mem = s.mem_ptr;
    const uint32_t op  = (insn >> 26) & 0x3Fu;
    const uint32_t rs  = (insn >> 21) & 0x1Fu;
    const uint32_t rt  = (insn >> 16) & 0x1Fu;
    const uint32_t rd  = (insn >> 11) & 0x1Fu;
    const uint32_t sa  = (insn >> 6) & 0x1Fu;
    const uint32_t fn  = insn & 0x3Fu;
    const uint32_t imm = insn & 0xFFFFu;

    switch (op) {
        case 0x00: { // SPECIAL
            switch (fn) {
                case 0x00: // SLL
                    write_gpr32_sext(s, rd, s.gpr[rt].u32[0] << sa);
                    return;
                case 0x02: // SRL
                    write_gpr32_sext(s, rd, s.gpr[rt].u32[0] >> sa);
                    return;
                case 0x03: // SRA
                    write_gpr32_sext(s, rd, static_cast<uint32_t>(s.gpr[rt].i32[0] >> sa));
                    return;
                case 0x04: // SLLV
                    write_gpr32_sext(s, rd, s.gpr[rt].u32[0] << (s.gpr[rs].u32[0] & 31u));
                    return;
                case 0x06: // SRLV
                    write_gpr32_sext(s, rd, s.gpr[rt].u32[0] >> (s.gpr[rs].u32[0] & 31u));
                    return;
                case 0x07: // SRAV
                    write_gpr32_sext(s, rd, static_cast<uint32_t>(s.gpr[rt].i32[0] >> (s.gpr[rs].u32[0] & 31u)));
                    return;
                case 0x0A: // MOVZ
                    if (s.gpr[rt].u64[0] == 0u) write_gpr64(s, rd, s.gpr[rs].u64[0]);
                    return;
                case 0x0B: // MOVN
                    if (s.gpr[rt].u64[0] != 0u) write_gpr64(s, rd, s.gpr[rs].u64[0]);
                    return;
                case 0x0C: { // SYSCALL
                    if (stats) stats->syscalls++;
                    // Advance PC past SYSCALL before handler so thread switches keep new PC
                    s.pc = pc + 4u;
                    s.next_pc = pc + 8u;
                    const uint32_t pre_pc = s.pc;
                    if (s.machine_ptr) {
                        if (s.machine_ptr->syscall_hook) {
                            s.machine_ptr->syscall_hook(s, s.gpr[3].i32[0], s.machine_ptr->syscall_hook_user);
                        } else if (s.machine_ptr->kernel) {
                            s.machine_ptr->kernel->handle_syscall(s);
                        }
                    }
                    jumped_out = true;
                    jump_pc = (s.pc != pre_pc) ? s.pc : pre_pc;
                    return;
                }
                case 0x0D: { // BREAK
                    const uint32_t code = (insn >> 6) & 0xFFFFFu;
                    log_msg(LogLevel::Warn, "ee_interp", "BREAK code=0x%05x at pc=0x%08x", code, pc);
                    s.last_exception = 9u;
                    s.halted = 1u;
                    s.exit_requested = 1u;
                    return;
                }
                case 0x0F: // SYNC
                    return;
                case 0x10: write_gpr64(s, rd, s.hi); return; // MFHI
                case 0x11: s.hi = s.gpr[rs].u64[0]; return;  // MTHI
                case 0x12: write_gpr64(s, rd, s.lo); return; // MFLO
                case 0x13: s.lo = s.gpr[rs].u64[0]; return;  // MTLO
                case 0x14: // DSLLV
                    write_gpr64(s, rd, s.gpr[rt].u64[0] << (s.gpr[rs].u32[0] & 63u));
                    return;
                case 0x16: // DSRLV
                    write_gpr64(s, rd, s.gpr[rt].u64[0] >> (s.gpr[rs].u32[0] & 63u));
                    return;
                case 0x17: // DSRAV
                    write_gpr64(s, rd, static_cast<uint64_t>(s.gpr[rt].i64[0] >> (s.gpr[rs].u32[0] & 63u)));
                    return;
                case 0x18: { // MULT (R5900 3-operand: writes LO to rd if rd != 0!)
                    const int64_t res = static_cast<int64_t>(s.gpr[rs].i32[0]) * static_cast<int64_t>(s.gpr[rt].i32[0]);
                    s.lo = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
                    s.hi = static_cast<uint64_t>(sext32(static_cast<uint32_t>(static_cast<uint64_t>(res) >> 32)));
                    write_gpr64(s, rd, s.lo);
                    return;
                }
                case 0x19: { // MULTU
                    const uint64_t res = static_cast<uint64_t>(s.gpr[rs].u32[0]) * static_cast<uint64_t>(s.gpr[rt].u32[0]);
                    s.lo = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res)));
                    s.hi = static_cast<uint64_t>(sext32(static_cast<uint32_t>(res >> 32)));
                    write_gpr64(s, rd, s.lo);
                    return;
                }
                case 0x1A: { // DIV
                    const int32_t num = s.gpr[rs].i32[0];
                    const int32_t den = s.gpr[rt].i32[0];
                    if (den == 0) {
                        s.lo = static_cast<uint64_t>(num >= 0 ? -1LL : 1LL);
                        s.hi = static_cast<uint64_t>(static_cast<int64_t>(num));
                    } else if (num == INT32_MIN && den == -1) {
                        s.lo = static_cast<uint64_t>(static_cast<int64_t>(INT32_MIN));
                        s.hi = 0;
                    } else {
                        s.lo = static_cast<uint64_t>(static_cast<int64_t>(num / den));
                        s.hi = static_cast<uint64_t>(static_cast<int64_t>(num % den));
                    }
                    return;
                }
                case 0x1B: { // DIVU
                    const uint32_t num = s.gpr[rs].u32[0];
                    const uint32_t den = s.gpr[rt].u32[0];
                    if (den == 0u) {
                        s.lo = static_cast<uint64_t>(-1LL);
                        s.hi = static_cast<uint64_t>(sext32(num));
                    } else {
                        s.lo = static_cast<uint64_t>(sext32(num / den));
                        s.hi = static_cast<uint64_t>(sext32(num % den));
                    }
                    return;
                }
                case 0x20: // ADD
                case 0x21: // ADDU
                    write_gpr32_sext(s, rd, s.gpr[rs].u32[0] + s.gpr[rt].u32[0]);
                    return;
                case 0x22: // SUB
                case 0x23: // SUBU
                    write_gpr32_sext(s, rd, s.gpr[rs].u32[0] - s.gpr[rt].u32[0]);
                    return;
                case 0x24: // AND
                    write_gpr64(s, rd, s.gpr[rs].u64[0] & s.gpr[rt].u64[0]);
                    return;
                case 0x25: // OR
                    write_gpr64(s, rd, s.gpr[rs].u64[0] | s.gpr[rt].u64[0]);
                    return;
                case 0x26: // XOR
                    write_gpr64(s, rd, s.gpr[rs].u64[0] ^ s.gpr[rt].u64[0]);
                    return;
                case 0x27: // NOR
                    write_gpr64(s, rd, ~(s.gpr[rs].u64[0] | s.gpr[rt].u64[0]));
                    return;
                case 0x28: // MFSA
                    write_gpr64(s, rd, static_cast<uint64_t>(s.sa));
                    return;
                case 0x29: // MTSA
                    s.sa = s.gpr[rs].u32[0] & 0x7Fu;
                    return;
                case 0x2A: // SLT
                    write_gpr64(s, rd, (s.gpr[rs].i64[0] < s.gpr[rt].i64[0]) ? 1ULL : 0ULL);
                    return;
                case 0x2B: // SLTU
                    write_gpr64(s, rd, (s.gpr[rs].u64[0] < s.gpr[rt].u64[0]) ? 1ULL : 0ULL);
                    return;
                case 0x2C: // DADD
                case 0x2D: // DADDU
                    write_gpr64(s, rd, s.gpr[rs].u64[0] + s.gpr[rt].u64[0]);
                    return;
                case 0x2E: // DSUB
                case 0x2F: // DSUBU
                    write_gpr64(s, rd, s.gpr[rs].u64[0] - s.gpr[rt].u64[0]);
                    return;
                case 0x30: // TGE
                    if (s.gpr[rs].i64[0] >= s.gpr[rt].i64[0]) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; }
                    return;
                case 0x31: // TGEU
                    if (s.gpr[rs].u64[0] >= s.gpr[rt].u64[0]) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; }
                    return;
                case 0x32: // TLT
                    if (s.gpr[rs].i64[0] < s.gpr[rt].i64[0]) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; }
                    return;
                case 0x33: // TLTU
                    if (s.gpr[rs].u64[0] < s.gpr[rt].u64[0]) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; }
                    return;
                case 0x34: // TEQ
                    if (s.gpr[rs].u64[0] == s.gpr[rt].u64[0]) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; }
                    return;
                case 0x36: // TNE
                    if (s.gpr[rs].u64[0] != s.gpr[rt].u64[0]) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; }
                    return;
                case 0x38: // DSLL
                    write_gpr64(s, rd, s.gpr[rt].u64[0] << sa);
                    return;
                case 0x3A: // DSRL
                    write_gpr64(s, rd, s.gpr[rt].u64[0] >> sa);
                    return;
                case 0x3B: // DSRA
                    write_gpr64(s, rd, static_cast<uint64_t>(s.gpr[rt].i64[0] >> sa));
                    return;
                case 0x3C: // DSLL32
                    write_gpr64(s, rd, s.gpr[rt].u64[0] << (sa + 32u));
                    return;
                case 0x3E: // DSRL32
                    write_gpr64(s, rd, s.gpr[rt].u64[0] >> (sa + 32u));
                    return;
                case 0x3F: // DSRA32
                    write_gpr64(s, rd, static_cast<uint64_t>(s.gpr[rt].i64[0] >> (sa + 32u)));
                    return;
                default:
                    log_msg(LogLevel::Warn, "ee_interp", "Unknown SPECIAL fn=0x%02x pc=0x%08x insn=0x%08x", fn, pc, insn);
                    return;
            }
        }
        case 0x01: { // REGIMM (non-branch ops: traps, MTSAB, MTSAH)
            switch (rt) {
                case 0x08: if (s.gpr[rs].i64[0] >= sext16(imm)) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; } return; // TGEI
                case 0x09: if (s.gpr[rs].u64[0] >= static_cast<uint64_t>(sext16(imm))) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; } return; // TGEIU
                case 0x0A: if (s.gpr[rs].i64[0] <  sext16(imm)) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; } return; // TLTI
                case 0x0B: if (s.gpr[rs].u64[0] <  static_cast<uint64_t>(sext16(imm))) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; } return; // TLTIU
                case 0x0C: if (s.gpr[rs].i64[0] == sext16(imm)) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; } return; // TEQI
                case 0x0E: if (s.gpr[rs].i64[0] != sext16(imm)) { s.last_exception = 13u; s.halted = 1u; s.exit_requested = 1u; } return; // TNEI
                case 0x18: // MTSAB
                    s.sa = ((s.gpr[rs].u32[0] ^ imm) & 0xFu) * 8u;
                    return;
                case 0x19: // MTSAH
                    s.sa = ((s.gpr[rs].u32[0] ^ imm) & 0x7u) * 16u;
                    return;
                default:
                    log_msg(LogLevel::Warn, "ee_interp", "Unknown REGIMM rt=0x%02x pc=0x%08x", rt, pc);
                    return;
            }
        }
        case 0x08: // ADDI
        case 0x09: // ADDIU
            write_gpr32_sext(s, rt, s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm))));
            return;
        case 0x0A: // SLTI
            write_gpr64(s, rt, (s.gpr[rs].i64[0] < sext16(imm)) ? 1ULL : 0ULL);
            return;
        case 0x0B: // SLTIU
            write_gpr64(s, rt, (s.gpr[rs].u64[0] < static_cast<uint64_t>(sext16(imm))) ? 1ULL : 0ULL);
            return;
        case 0x0C: // ANDI
            write_gpr64(s, rt, s.gpr[rs].u64[0] & static_cast<uint64_t>(imm));
            return;
        case 0x0D: // ORI
            write_gpr64(s, rt, s.gpr[rs].u64[0] | static_cast<uint64_t>(imm));
            return;
        case 0x0E: // XORI
            write_gpr64(s, rt, s.gpr[rs].u64[0] ^ static_cast<uint64_t>(imm));
            return;
        case 0x0F: // LUI
            write_gpr32_sext(s, rt, imm << 16);
            return;
        case 0x10: // COP0
            exec_cop0(s, insn, jumped_out, jump_pc);
            return;
        case 0x11: // COP1
            exec_cop1(s, insn);
            return;
        case 0x12: // COP2
            exec_cop2(s, insn, stats);
            return;
        case 0x18: // DADDI
        case 0x19: // DADDIU
            write_gpr64(s, rt, s.gpr[rs].u64[0] + static_cast<uint64_t>(sext16(imm)));
            return;
        case 0x1A: { // LDL
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t off = va & 7u;
            const uint64_t mem64 = mem->read64(va & ~7u);
            const uint32_t shift = (7u - off) * 8u;
            const uint64_t mask = (shift == 0u) ? 0ULL : ((1ULL << shift) - 1ULL);
            write_gpr64(s, rt, (s.gpr[rt].u64[0] & mask) | (mem64 << shift));
            return;
        }
        case 0x1B: { // LDR
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t off = va & 7u;
            const uint64_t mem64 = mem->read64(va & ~7u);
            const uint32_t shift = off * 8u;
            const uint64_t mask = (shift == 0u) ? 0ULL : (~0ULL << (64u - shift));
            write_gpr64(s, rt, (s.gpr[rt].u64[0] & mask) | (mem64 >> shift));
            return;
        }
        case 0x1C: // MMI
            exec_mmi(s, insn);
            return;
        case 0x1E: { // LQ (16-byte aligned forced by R5900)
            const uint32_t va = (s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)))) & ~15u;
            const QWord q = mem->read128(va);
            write_gpr128(s, rt, q);
            return;
        }
        case 0x1F: { // SQ (16-byte aligned forced by R5900)
            const uint32_t va = (s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)))) & ~15u;
            mem->write128(va, s.gpr[rt]);
            return;
        }
        case 0x20: { // LB
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr64(s, rt, static_cast<uint64_t>(static_cast<int64_t>(static_cast<int8_t>(mem->read8(va)))));
            return;
        }
        case 0x21: { // LH
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr64(s, rt, static_cast<uint64_t>(static_cast<int64_t>(static_cast<int16_t>(mem->read16(va)))));
            return;
        }
        case 0x22: { // LWL
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t off = va & 3u;
            const uint32_t mem32 = mem->read32(va & ~3u);
            const uint32_t cur = s.gpr[rt].u32[0];
            uint32_t res = 0u;
            switch (off) {
                case 0: res = (cur & 0x00FFFFFFu) | (mem32 << 24); break;
                case 1: res = (cur & 0x0000FFFFu) | (mem32 << 16); break;
                case 2: res = (cur & 0x000000FFu) | (mem32 << 8);  break;
                case 3: res = mem32; break;
            }
            write_gpr32_sext(s, rt, res);
            return;
        }
        case 0x23: { // LW
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr32_sext(s, rt, mem->read32(va));
            return;
        }
        case 0x24: { // LBU
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr64(s, rt, static_cast<uint64_t>(mem->read8(va)));
            return;
        }
        case 0x25: { // LHU
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr64(s, rt, static_cast<uint64_t>(mem->read16(va)));
            return;
        }
        case 0x26: { // LWR
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t off = va & 3u;
            const uint32_t mem32 = mem->read32(va & ~3u);
            if (off == 0u) {
                write_gpr32_sext(s, rt, mem32);
            } else {
                const uint64_t cur = s.gpr[rt].u64[0];
                uint64_t res = cur;
                switch (off) {
                    case 1: res = (cur & 0xFFFFFFFFFF000000ULL) | static_cast<uint64_t>(mem32 >> 8);  break;
                    case 2: res = (cur & 0xFFFFFFFFFFFF0000ULL) | static_cast<uint64_t>(mem32 >> 16); break;
                    case 3: res = (cur & 0xFFFFFFFFFFFFFF00ULL) | static_cast<uint64_t>(mem32 >> 24); break;
                }
                write_gpr64(s, rt, res);
            }
            return;
        }
        case 0x27: { // LWU
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr64(s, rt, static_cast<uint64_t>(mem->read32(va)));
            return;
        }
        case 0x28: { // SB
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            mem->write8(va, s.gpr[rt].u8[0]);
            return;
        }
        case 0x29: { // SH
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            mem->write16(va, s.gpr[rt].u16[0]);
            return;
        }
        case 0x2A: { // SWL
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t aligned = va & ~3u;
            const uint32_t off = va & 3u;
            const uint32_t cur = mem->read32(aligned);
            const uint32_t v = s.gpr[rt].u32[0];
            uint32_t out = cur;
            switch (off) {
                case 0: out = (cur & 0xFFFFFF00u) | (v >> 24); break;
                case 1: out = (cur & 0xFFFF0000u) | (v >> 16); break;
                case 2: out = (cur & 0xFF000000u) | (v >> 8);  break;
                case 3: out = v; break;
            }
            mem->write32(aligned, out);
            return;
        }
        case 0x2B: { // SW
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            mem->write32(va, s.gpr[rt].u32[0]);
            return;
        }
        case 0x2C: { // SDL
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t aligned = va & ~7u;
            const uint32_t off = va & 7u;
            const uint64_t cur = mem->read64(aligned);
            const uint32_t shift = (7u - off) * 8u;
            const uint64_t mask = (off == 7u) ? 0ULL : (~0ULL << ((off + 1u) * 8u));
            mem->write64(aligned, (cur & mask) | (s.gpr[rt].u64[0] >> shift));
            return;
        }
        case 0x2D: { // SDR
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t aligned = va & ~7u;
            const uint32_t off = va & 7u;
            const uint64_t cur = mem->read64(aligned);
            const uint32_t shift = off * 8u;
            const uint64_t mask = (off == 0u) ? 0ULL : ((1ULL << shift) - 1ULL);
            mem->write64(aligned, (cur & mask) | (s.gpr[rt].u64[0] << shift));
            return;
        }
        case 0x2E: { // SWR
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            const uint32_t aligned = va & ~3u;
            const uint32_t off = va & 3u;
            const uint32_t cur = mem->read32(aligned);
            const uint32_t v = s.gpr[rt].u32[0];
            uint32_t out = cur;
            switch (off) {
                case 0: out = v; break;
                case 1: out = (cur & 0x000000FFu) | (v << 8);  break;
                case 2: out = (cur & 0x0000FFFFu) | (v << 16); break;
                case 3: out = (cur & 0x00FFFFFFu) | (v << 24); break;
            }
            mem->write32(aligned, out);
            return;
        }
        case 0x2F: { // CACHE
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            EeInterp::jit_cache_op(&s, rt, va);
            return;
        }
        case 0x31: { // LWC1
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            s.fpr[rt].u = mem->read32(va);
            return;
        }
        case 0x33: // PREF
            return;
        case 0x36: { // LQC2
            const uint32_t va = (s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)))) & ~15u;
            const QWord q = mem->read128(va);
            if (rt != 0u && s.vu0_ptr) {
                std::memcpy(&s.vu0_ptr->vf[rt], &q, 16);
            }
            return;
        }
        case 0x37: { // LD
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            write_gpr64(s, rt, mem->read64(va));
            return;
        }
        case 0x39: { // SWC1
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            mem->write32(va, s.fpr[rt].u);
            return;
        }
        case 0x3E: { // SQC2
            const uint32_t va = (s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)))) & ~15u;
            QWord q{};
            if (s.vu0_ptr) {
                std::memcpy(&q, &s.vu0_ptr->vf[rt], 16);
            }
            mem->write128(va, q);
            return;
        }
        case 0x3F: { // SD
            const uint32_t va = s.gpr[rs].u32[0] + static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(imm)));
            mem->write64(va, s.gpr[rt].u64[0]);
            return;
        }
        default:
            log_msg(LogLevel::Warn, "ee_interp", "Unknown opcode 0x%02x at pc=0x%08x insn=0x%08x", op, pc, insn);
            return;
    }
}

struct BranchEval {
    bool     taken = false;
    bool     likely = false;
    uint32_t target = 0u;
};

BranchEval eval_branch(EeState& s, uint32_t insn, uint32_t pc) noexcept {
    BranchEval ev{};
    const uint32_t op  = (insn >> 26) & 0x3Fu;
    const uint32_t rs  = (insn >> 21) & 0x1Fu;
    const uint32_t rt  = (insn >> 16) & 0x1Fu;
    const uint32_t rd  = (insn >> 11) & 0x1Fu;
    const uint32_t fn  = insn & 0x3Fu;
    const int32_t  rel = static_cast<int32_t>(static_cast<int16_t>(insn & 0xFFFFu)) << 2;
    const uint32_t rel_target = pc + 4u + static_cast<uint32_t>(rel);

    switch (op) {
        case 0x00: { // JR / JALR
            ev.taken = true;
            ev.target = s.gpr[rs].u32[0];
            if (fn == 0x09u) { // JALR
                write_gpr32_sext(s, rd, pc + 8u);
            }
            return ev;
        }
        case 0x01: { // REGIMM branches
            const int64_t v = s.gpr[rs].i64[0];
            ev.target = rel_target;
            switch (rt) {
                case 0x00: ev.taken = (v < 0);  return ev; // BLTZ
                case 0x01: ev.taken = (v >= 0); return ev; // BGEZ
                case 0x02: ev.taken = (v < 0);  ev.likely = true; return ev; // BLTZL
                case 0x03: ev.taken = (v >= 0); ev.likely = true; return ev; // BGEZL
                case 0x10: write_gpr32_sext(s, 31u, pc + 8u); ev.taken = (v < 0);  return ev; // BLTZAL
                case 0x11: write_gpr32_sext(s, 31u, pc + 8u); ev.taken = (v >= 0); return ev; // BGEZAL
                case 0x12: write_gpr32_sext(s, 31u, pc + 8u); ev.taken = (v < 0);  ev.likely = true; return ev; // BLTZALL
                case 0x13: write_gpr32_sext(s, 31u, pc + 8u); ev.taken = (v >= 0); ev.likely = true; return ev; // BGEZALL
                default: return ev;
            }
        }
        case 0x02: // J
            ev.taken = true;
            ev.target = ((pc + 4u) & 0xF0000000u) | ((insn & 0x03FFFFFFu) << 2);
            return ev;
        case 0x03: // JAL
            write_gpr32_sext(s, 31u, pc + 8u);
            ev.taken = true;
            ev.target = ((pc + 4u) & 0xF0000000u) | ((insn & 0x03FFFFFFu) << 2);
            return ev;
        case 0x04: ev.target = rel_target; ev.taken = (s.gpr[rs].u64[0] == s.gpr[rt].u64[0]); return ev; // BEQ
        case 0x05: ev.target = rel_target; ev.taken = (s.gpr[rs].u64[0] != s.gpr[rt].u64[0]); return ev; // BNE
        case 0x06: ev.target = rel_target; ev.taken = (s.gpr[rs].i64[0] <= 0); return ev; // BLEZ
        case 0x07: ev.target = rel_target; ev.taken = (s.gpr[rs].i64[0] >  0); return ev; // BGTZ
        case 0x14: ev.target = rel_target; ev.taken = (s.gpr[rs].u64[0] == s.gpr[rt].u64[0]); ev.likely = true; return ev; // BEQL
        case 0x15: ev.target = rel_target; ev.taken = (s.gpr[rs].u64[0] != s.gpr[rt].u64[0]); ev.likely = true; return ev; // BNEL
        case 0x16: ev.target = rel_target; ev.taken = (s.gpr[rs].i64[0] <= 0); ev.likely = true; return ev; // BLEZL
        case 0x17: ev.target = rel_target; ev.taken = (s.gpr[rs].i64[0] >  0); ev.likely = true; return ev; // BGTZL
        case 0x10: { // BC0F / BC0T / BC0FL / BC0TL (CP0 cond = DMAC CPCOND0, default true)
            const bool cond = true;
            ev.target = rel_target;
            ev.taken = (rt & 1u) ? cond : !cond;
            ev.likely = (rt & 2u) != 0u;
            return ev;
        }
        case 0x11: { // BC1F / BC1T / BC1FL / BC1TL
            const bool cond = (s.fcr31 & 0x00800000u) != 0u;
            ev.target = rel_target;
            ev.taken = (rt & 1u) ? cond : !cond;
            ev.likely = (rt & 2u) != 0u;
            return ev;
        }
        case 0x12: { // BC2F / BC2T / BC2FL / BC2TL (VU0 running state)
            const bool cond = s.vu0_ptr ? ((s.vu0_ptr->vpu_stat & 1u) != 0u || s.vu0_ptr->running != 0u) : false;
            ev.target = rel_target;
            ev.taken = (rt & 1u) ? cond : !cond;
            ev.likely = (rt & 2u) != 0u;
            return ev;
        }
        default:
            return ev;
    }
}

} // namespace

// ============================================================================
// EeInterp Public Implementation
// ============================================================================

// Internal per-instance hook registry mirror for ee_jit_arm64.cpp (avoids touching frozen ee_cpu.hpp)
namespace detail {
struct HookRegistryTable {
    std::mutex mtx;
    std::atomic<uint32_t> active_instances{0u};
    std::unordered_map<const EeInterp*, std::vector<uint32_t>> by_interp;
};

HookRegistryTable& hook_table() noexcept {
    static HookRegistryTable tbl;
    return tbl;
}

void hook_table_erase(const EeInterp* interp) {
    auto& tbl = hook_table();
    std::lock_guard<std::mutex> lock(tbl.mtx);
    tbl.by_interp.erase(interp);
    tbl.active_instances.store(static_cast<uint32_t>(tbl.by_interp.size()), std::memory_order_release);
}

void hook_table_sync(const EeInterp* interp, const uint32_t* pcs, size_t count) {
    auto& tbl = hook_table();
    std::lock_guard<std::mutex> lock(tbl.mtx);
    if (count == 0u) {
        tbl.by_interp.erase(interp);
    } else {
        auto& vec = tbl.by_interp[interp];
        vec.assign(pcs, pcs + count);
    }
    tbl.active_instances.store(static_cast<uint32_t>(tbl.by_interp.size()), std::memory_order_release);
}
} // namespace detail

EeInterp::EeInterp(Machine& m) : machine_(m) {
    detail::hook_table_erase(this);
}

void EeInterp::reset(EeState& s, uint32_t entry_pc, uint32_t sp, uint32_t gp) {
    std::memset(&s, 0, sizeof(EeState));
    s.pc = entry_pc;
    s.next_pc = entry_pc + 4u;
    s.gpr[29].i64[0] = sext32(sp);
    s.gpr[28].i64[0] = sext32(gp);

    s.fcr0  = 0x00002E00u; // R5900 FPU implementation
    s.fcr31 = 0x01000000u; // FS=1, RM=0, C=0

    s.cop0[12] = 0x70030C01u; // CU0|CU1|CU2, EDI=1, EIE=1, IM2|IM3, IE=1
    s.cop0[15] = 0x00002E20u; // PRId = R5900 rev 2.0
    s.cop0[16] = 0x00000440u; // Config (16 KiB I$, 8 KiB D$)

    s.machine_ptr = &machine_;
    s.mem_ptr     = machine_.mem;
    s.vu0_ptr     = machine_.vu0_state;
    if (machine_.mem) {
        s.ram_ptr             = machine_.mem->ram();
        s.spr_ptr             = machine_.mem->scratchpad();
        s.code_page_gen_ptr   = machine_.mem->code_page_gen();
        s.global_code_gen_ptr = machine_.mem->global_code_gen_ptr();
    }
    stats_ = EeStats{};
}

bool ee_interp_has_any_pc_hooks(const EeInterp* interp) noexcept {
    if (!interp) return false;
    auto& tbl = detail::hook_table();
    if (tbl.active_instances.load(std::memory_order_acquire) == 0u) return false;
    std::lock_guard<std::mutex> lock(tbl.mtx);
    auto it = tbl.by_interp.find(interp);
    return it != tbl.by_interp.end() && !it->second.empty();
}

bool ee_interp_has_pc_hook(const EeInterp* interp, uint32_t pc) noexcept {
    if (!interp) return false;
    auto& tbl = detail::hook_table();
    if (tbl.active_instances.load(std::memory_order_acquire) == 0u) return false;
    std::lock_guard<std::mutex> lock(tbl.mtx);
    auto it = tbl.by_interp.find(interp);
    if (it == tbl.by_interp.end()) return false;
    for (uint32_t hpc : it->second) {
        if (hpc == pc) return true;
    }
    return false;
}

void EeInterp::register_pc_hook(uint32_t pc, EePcHookFn fn, void* user) {
    auto sync_mirror = [&]() {
        uint32_t pcs[MAX_PC_HOOKS] = {};
        for (size_t i = 0; i < hook_count_; ++i) pcs[i] = hooks_[i].pc;
        detail::hook_table_sync(this, pcs, hook_count_);
    };
    for (size_t i = 0; i < hook_count_; ++i) {
        if (hooks_[i].pc == pc) {
            hooks_[i].fn = fn;
            hooks_[i].user = user;
            sync_mirror();
            if (machine_.ee_jit) machine_.ee_jit->notify_pc_hooks_changed();
            return;
        }
    }
    if (hook_count_ < MAX_PC_HOOKS) {
        hooks_[hook_count_++] = HookEntry{pc, fn, user};
        sync_mirror();
        if (machine_.ee_jit) machine_.ee_jit->notify_pc_hooks_changed();
    } else {
        log_msg(LogLevel::Error, "ee_interp", "MAX_PC_HOOKS (%zu) exceeded for pc=0x%08x", MAX_PC_HOOKS, pc);
    }
}

void EeInterp::clear_pc_hooks() {
    hook_count_ = 0;
    detail::hook_table_erase(this);
    if (machine_.ee_jit) machine_.ee_jit->notify_pc_hooks_changed();
}

bool EeInterp::check_pc_hook(EeState& s, uint32_t pc) {
    for (size_t i = 0; i < hook_count_; ++i) {
        if (hooks_[i].pc == pc && hooks_[i].fn) {
            return hooks_[i].fn(machine_, s, pc, hooks_[i].user);
        }
    }
    return false;
}

uint32_t EeInterp::step(EeState& s) {
    if (s.halted) return 0u;

    const uint32_t pc = s.pc;
    if (hook_count_ > 0 && check_pc_hook(s, pc)) {
        s.cycle += 1u;
        s.cycles_remaining -= 1;
        return 1u;
    }

    Memory* mem = s.mem_ptr ? s.mem_ptr : machine_.mem;
    if (!mem) {
        s.halted = 1u;
        return 0u;
    }
    s.mem_ptr = mem;

    const uint32_t insn = mem->read32(pc);

    if (!is_branch_or_jump(insn)) {
        bool jumped = false;
        uint32_t jump_pc = pc + 4u;
        exec_non_branch(s, insn, pc, jumped, jump_pc, &stats_);
        s.gpr[0].u64[0] = 0u;
        s.gpr[0].u64[1] = 0u;
        s.pc = jumped ? jump_pc : (pc + 4u);
        s.next_pc = s.pc + 4u;
        s.cycle += 1u;
        s.insn_count += 1u;
        s.cycles_remaining -= 1;
        return 1u;
    }

    // Branch or jump with delay slot
    const BranchEval ev = eval_branch(s, insn, pc);
    if (ev.likely && !ev.taken) {
        // Branch-likely not taken: nullify delay slot
        s.gpr[0].u64[0] = 0u;
        s.gpr[0].u64[1] = 0u;
        s.pc = pc + 8u;
        s.next_pc = s.pc + 4u;
        s.cycle += 2u;
        s.insn_count += 1u;
        s.cycles_remaining -= 2;
        return 2u;
    }

    // Execute delay slot instruction at pc + 4
    const uint32_t delay_pc = pc + 4u;
    const uint32_t delay_insn = mem->read32(delay_pc);
    bool delay_jumped = false;
    uint32_t delay_jump_pc = 0u;
    s.in_delay_slot = 1u;
    if (!is_branch_or_jump(delay_insn)) {
        exec_non_branch(s, delay_insn, delay_pc, delay_jumped, delay_jump_pc, &stats_);
    } else {
        // Rare nested branch in delay slot
        const BranchEval inner = eval_branch(s, delay_insn, delay_pc);
        if (inner.taken) {
            delay_jumped = true;
            delay_jump_pc = inner.target;
        }
    }
    s.in_delay_slot = 0u;
    s.gpr[0].u64[0] = 0u;
    s.gpr[0].u64[1] = 0u;

    if (delay_jumped) {
        s.pc = delay_jump_pc;
    } else {
        s.pc = ev.taken ? ev.target : (pc + 8u);
    }
    s.next_pc = s.pc + 4u;
    s.cycle += 2u;
    s.insn_count += 2u;
    s.cycles_remaining -= 2;
    return 2u;
}

uint64_t EeInterp::run_cycles(EeState& s, int64_t max_cycles) {
    if (max_cycles <= 0 || s.halted) return 0u;
    s.cycles_remaining = max_cycles;
    s.exit_requested = 0u;
    const uint64_t start_cycle = s.cycle;
    while (s.cycles_remaining > 0 && !s.halted && !s.exit_requested && !s.irq_pending) {
        if (__atomic_exchange_n(&s.async_exit_requested, 0u, __ATOMIC_ACQ_REL) != 0u) {
            break;
        }
        step(s);
    }
    return s.cycle - start_cycle;
}

// ============================================================================
// Static Trampolines Callable Directly from EeJit Generated ARM64 Code
// ============================================================================

uint32_t EeInterp::jit_fallback_insn(EeState* s, uint32_t insn, uint32_t pc) {
    if (!s) return pc + 4u;
    EeStats* stats = (s->machine_ptr && s->machine_ptr->ee_interp)
                         ? &s->machine_ptr->ee_interp->stats_
                         : nullptr;
    if (stats) stats->interp_fallbacks++;
    bool jumped = false;
    uint32_t jump_pc = pc + 4u;
    exec_non_branch(*s, insn, pc, jumped, jump_pc, stats);
    s->gpr[0].u64[0] = 0u;
    s->gpr[0].u64[1] = 0u;
    return jumped ? jump_pc : (pc + 4u);
}

void EeInterp::jit_syscall(EeState* s, uint32_t code) {
    (void)code;
    if (!s || !s->machine_ptr) return;
    if (s->machine_ptr->ee_interp) {
        s->machine_ptr->ee_interp->stats_.syscalls++;
    }
    if (s->machine_ptr->syscall_hook) {
        s->machine_ptr->syscall_hook(*s, s->gpr[3].i32[0], s->machine_ptr->syscall_hook_user);
    } else if (s->machine_ptr->kernel) {
        s->machine_ptr->kernel->handle_syscall(*s);
    }
    s->gpr[0].u64[0] = 0u;
    s->gpr[0].u64[1] = 0u;
}

void EeInterp::jit_cache_op(EeState* s, uint32_t op, uint32_t addr) {
    if (!s) return;
    // True R5900 I-cache invalidation ops ONLY: 0x07 (IXIN), 0x0B (IHIN), 0x0C (BFH).
    // 0x10..0x1C (DXLTG/DXWBIN/DXIN/DHWBIN/DHIN/DHWOIN) are D-cache ops and MUST NOT flush JIT!
    if (op == 0x07u || op == 0x0Bu || op == 0x0Cu) {
        if (s->mem_ptr) {
            if (op == 0x0Bu) {
                s->mem_ptr->invalidate_code_page(addr);
            } else {
                s->mem_ptr->invalidate_all_code();
            }
        }
        if (s->machine_ptr && s->machine_ptr->ee_jit) {
            if (op == 0x0Bu) {
                s->machine_ptr->ee_jit->invalidate_page(addr);
            } else {
                s->machine_ptr->ee_jit->invalidate_all();
            }
        }
    }
}

void EeInterp::jit_break(EeState* s, uint32_t code) {
    if (!s) return;
    log_msg(LogLevel::Warn, "ee_jit", "BREAK code=0x%05x at pc=0x%08x", code, s->pc);
    s->last_exception = 9u;
    s->halted = 1u;
    s->exit_requested = 1u;
}

void EeInterp::jit_cop2_macro(EeState* s, uint32_t insn) {
    if (!s || !s->vu0_ptr) return;
    if (s->machine_ptr && s->machine_ptr->ee_interp) {
        s->machine_ptr->ee_interp->stats_.cop2_ops++;
    }
    VuInterp* vui = s->machine_ptr ? s->machine_ptr->vu_interp : nullptr;
    if (!vui) return;
    const uint32_t fn = insn & 0x3Fu;
    if (fn == 0x38u) {
        vui->call_ms(*s->vu0_ptr, ((insn >> 6) & 0x7FFFu) * 8u);
    } else if (fn == 0x39u) {
        vui->call_msr(*s->vu0_ptr);
    } else {
        vui->exec_cop2_macro(*s->vu0_ptr, insn);
    }
}

uint32_t EeInterp::jit_cop2_cfc2(EeState* s, uint32_t reg) {
    if (!s || !s->vu0_ptr) return 0u;
    VuInterp* vui = s->machine_ptr ? s->machine_ptr->vu_interp : nullptr;
    return vui ? vui->read_vi(*s->vu0_ptr, reg) : vu0_fallback_read_vi(*s->vu0_ptr, reg);
}

void EeInterp::jit_cop2_ctc2(EeState* s, uint32_t reg, uint32_t val) {
    if (!s || !s->vu0_ptr) return;
    VuInterp* vui = s->machine_ptr ? s->machine_ptr->vu_interp : nullptr;
    if (vui) vui->write_vi(*s->vu0_ptr, reg, val);
    else vu0_fallback_write_vi(*s->vu0_ptr, reg, val);
}

bool EeInterp::jit_pc_hook(EeState* s, uint32_t pc) {
    if (!s || !s->machine_ptr || !s->machine_ptr->ee_interp) return false;
    return s->machine_ptr->ee_interp->check_pc_hook(*s, pc);
}

} // namespace cod3
