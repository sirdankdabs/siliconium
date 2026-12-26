#pragma once

#include <algorithm>
#include <cstdint>

namespace cod3 {

// ============================================================================
// Exact PS2 VU FMAC 4-Cycle RAW Stall Tracker (shared by VuInterp & VuJitArm64)
//   On PS2 VU0/VU1 hardware, upper FMAC instructions have 4-cycle register
//   latency (result available at T+4). When an upper or lower instruction reads
//   a VF lane written by an FMAC 1/2/3 cycles earlier, the VU issue stage stalls
//   3/2/1 cycles while the independent FDIV (Q) and EFU (P) pipelines continue
//   advancing! COD3's VU1 vertex shaders (e.g. 0x07B8..0x07E0, 0x1640..0x1670)
//   rely directly on these stall cycles to complete DIV -> MULq without WAITQ.
// ============================================================================

struct VuFmacPipe3 {
    uint8_t dst[3]  = {0, 0, 0}; // VF reg written 1, 2, 3 cycles ago (0 = none)
    uint8_t mask[3] = {0, 0, 0}; // Lane mask (bit3=X, bit2=Y, bit1=Z, bit0=W)

    void reset() noexcept {
        dst[0] = dst[1] = dst[2] = 0u;
        mask[0] = mask[1] = mask[2] = 0u;
    }

    static inline bool decode_fmac_write(uint32_t up, uint8_t& out_vf, uint8_t& out_mask) noexcept {
        const uint32_t dest = (up >> 21) & 0xFu;
        const uint32_t ft   = (up >> 16) & 0x1Fu;
        const uint32_t fd   = (up >> 6)  & 0x1Fu;
        const uint32_t func = up & 0x3Fu;
        if (func < 0x3Cu) {
            const uint32_t m = (func == 0x2Eu) ? 0xEu : dest;
            if (fd != 0u && m != 0u) {
                out_vf   = static_cast<uint8_t>(fd);
                out_mask = static_cast<uint8_t>(m);
                return true;
            }
            return false;
        }
        const uint32_t sp2 = (fd << 2) | (func & 3u);
        if (((sp2 >= 0x10u && sp2 <= 0x17u) || sp2 == 0x1Du) && ft != 0u && dest != 0u) {
            out_vf   = static_cast<uint8_t>(ft);
            out_mask = static_cast<uint8_t>(dest);
            return true;
        }
        return false;
    }

    static inline bool decode_lower_vf_write(uint32_t up, uint32_t lo, uint8_t& out_vf, uint8_t& out_mask) noexcept {
        if ((up & 0x80000000u) != 0u) return false; // I-bit
        const uint32_t op7  = lo >> 25;
        const uint32_t dest = (lo >> 21) & 0xFu;
        const uint32_t ft   = (lo >> 16) & 0x1Fu;
        if (ft == 0u || dest == 0u) return false;
        if (op7 == 0x00u) { // LQ
            out_vf = static_cast<uint8_t>(ft); out_mask = static_cast<uint8_t>(dest);
            return true;
        }
        if (op7 == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
            const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
            if (sp2 == 0x30u || sp2 == 0x31u || sp2 == 0x34u || sp2 == 0x36u ||
                sp2 == 0x3Du || sp2 == 0x40u || sp2 == 0x41u || sp2 == 0x64u) {
                out_vf = static_cast<uint8_t>(ft); out_mask = static_cast<uint8_t>(dest);
                return true;
            }
        }
        return false;
    }

    uint32_t compute_stall(uint32_t up, uint32_t lo) const noexcept {
        uint32_t stall = 0u;
        auto check_read = [&](uint32_t reg, uint32_t m) noexcept {
            if (reg == 0u || m == 0u) return;
            if (dst[0] == reg && (mask[0] & m) != 0u) {
                stall = 3u;
            } else if (stall < 2u && dst[1] == reg && (mask[1] & m) != 0u) {
                stall = 2u;
            } else if (stall < 1u && dst[2] == reg && (mask[2] & m) != 0u) {
                stall = 1u;
            }
        };

        // 1. Upper VF source reads
        const uint32_t u_dest = (up >> 21) & 0xFu;
        const uint32_t u_ft   = (up >> 16) & 0x1Fu;
        const uint32_t u_fs   = (up >> 11) & 0x1Fu;
        const uint32_t u_fd   = (up >> 6)  & 0x1Fu;
        const uint32_t u_func = up & 0x3Fu;
        if (u_func < 0x3Cu) {
            if (u_func <= 0x1Bu) { // *bc
                check_read(u_fs, u_dest);
                check_read(u_ft, 8u >> (u_func & 3u));
            } else if (u_func <= 0x27u) { // *q / *i
                check_read(u_fs, u_dest);
            } else if (u_func == 0x2Eu) { // OPMSUB.xyz
                check_read(u_fs, 0xEu);
                check_read(u_ft, 0xEu);
            } else { // ADD/MADD/MUL/MAX/SUB/MSUB/MINI
                check_read(u_fs, u_dest);
                check_read(u_ft, u_dest);
            }
        } else {
            const uint32_t sp2 = (u_fd << 2) | (u_func & 3u);
            if (sp2 <= 0x0Fu || (sp2 >= 0x18u && sp2 <= 0x1Bu)) { // *Abc
                check_read(u_fs, u_dest);
                check_read(u_ft, 8u >> (sp2 & 3u));
            } else if ((sp2 >= 0x10u && sp2 <= 0x17u) || sp2 == 0x1Cu || sp2 == 0x1Du ||
                       sp2 == 0x1Eu || (sp2 >= 0x20u && sp2 <= 0x27u)) {
                check_read(u_fs, u_dest);
            } else if (sp2 == 0x1Fu) { // CLIPw.xyz
                check_read(u_fs, 0xEu);
                check_read(u_ft, 0x1u);
            } else if (sp2 >= 0x28u && sp2 <= 0x2Du) {
                check_read(u_fs, u_dest);
                check_read(u_ft, u_dest);
            } else if (sp2 == 0x2Eu) { // OPMULA.xyz
                check_read(u_fs, 0xEu);
                check_read(u_ft, 0xEu);
            }
        }

        // 2. Lower VF source reads (skip when I-bit set)
        if ((up & 0x80000000u) == 0u) {
            const uint32_t op7  = lo >> 25;
            const uint32_t dest = (lo >> 21) & 0xFu;
            const uint32_t ft   = (lo >> 16) & 0x1Fu;
            const uint32_t fs   = (lo >> 11) & 0x1Fu;
            const uint32_t fsf  = (lo >> 21) & 3u;
            const uint32_t ftf  = (lo >> 23) & 3u;
            if (op7 == 0x01u) { // SQ
                check_read(fs, dest);
            } else if (op7 == 0x40u && (lo & 0x3Fu) >= 0x3Cu) {
                const uint32_t sp2 = (((lo >> 6) & 0x1Fu) << 2) | (lo & 3u);
                switch (sp2) {
                    case 0x30u: // MOVE
                    case 0x35u: // SQI
                    case 0x37u: // SQD
                        check_read(fs, dest);
                        break;
                    case 0x31u: { // MR32 (dst[k] = src[(k+1)&3]; bit3=X, bit2=Y, bit1=Z, bit0=W)
                        const uint32_t rmask = (dest >> 1) | ((dest & 1u) << 3);
                        check_read(fs, rmask);
                        break;
                    }
                    case 0x38u: // DIV
                    case 0x3Au: // RSQRT
                        check_read(fs, 8u >> fsf);
                        check_read(ft, 8u >> ftf);
                        break;
                    case 0x39u: // SQRT
                        check_read(ft, 8u >> ftf);
                        break;
                    case 0x3Cu: // MTIR
                    case 0x42u: // RINIT
                    case 0x43u: // RXOR
                    case 0x78u: // ERCPR
                    case 0x79u: // ESQRT
                    case 0x7Au: // ERSQRT
                    case 0x7Cu: // ESIN
                    case 0x7Du: // EATAN
                    case 0x7Eu: // EEXP
                        check_read(fs, 8u >> fsf);
                        break;
                    case 0x70u: case 0x71u: case 0x72u: case 0x73u: // ESADD/ERSADD/ELENG/ERLENG
                        check_read(fs, 0xEu);
                        break;
                    case 0x74u: // EATANxy
                        check_read(fs, 0xCu);
                        break;
                    case 0x75u: // EATANxz
                        check_read(fs, 0xAu);
                        break;
                    case 0x76u: // ESUM
                        check_read(fs, 0xFu);
                        break;
                    default:
                        break;
                }
            }
        }
        return stall;
    }

    // Returns stall cycles (0..3) and advances pipe by (1 + stall), recording this cycle's FMAC write.
    uint32_t step(uint32_t up, uint32_t lo) noexcept {
        const uint32_t stall = compute_stall(up, lo);
        const uint32_t adv   = 1u + stall;
        if (adv >= 3u) {
            dst[2] = dst[1] = 0u;
            mask[2] = mask[1] = 0u;
        } else if (adv == 2u) {
            dst[2]  = dst[0];
            mask[2] = mask[0];
            dst[1]  = 0u;
            mask[1] = 0u;
        } else {
            dst[2]  = dst[1];
            mask[2] = mask[1];
            dst[1]  = dst[0];
            mask[1] = mask[0];
        }
        dst[0] = 0u;
        mask[0] = 0u;

        // Lower VF write (1-cycle LSU/IALU) clears shadowed FMAC lanes
        uint8_t lvf = 0u, lmask = 0u;
        if (decode_lower_vf_write(up, lo, lvf, lmask)) {
            for (int k = 1; k < 3; ++k) {
                if (dst[k] == lvf) {
                    mask[k] = static_cast<uint8_t>(mask[k] & ~lmask);
                    if (mask[k] == 0u) dst[k] = 0u;
                }
            }
        }

        uint8_t uvf = 0u, umask = 0u;
        if (decode_fmac_write(up, uvf, umask)) {
            dst[0]  = uvf;
            mask[0] = umask;
        }
        return stall;
    }
};

} // namespace cod3
