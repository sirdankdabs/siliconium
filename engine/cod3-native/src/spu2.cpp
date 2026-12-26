#include "cod3/kernel_iop.hpp"
#include "cod3/savestate.hpp"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <mutex>

namespace cod3 {

namespace {

// Standard PS2 / PSX ADPCM 5-filter prediction coefficients (fixed-point / 64)
constexpr int32_t kAdpcmF0[5] = { 0,  60,  115,  98, 122 };
constexpr int32_t kAdpcmF1[5] = { 0,   0,  -52, -55, -60 };

inline int16_t clamp_i16(int32_t v) noexcept {
    if (v > 32767) return 32767;
    if (v < -32768) return -32768;
    return static_cast<int16_t>(v);
}

// Convert PS2 15-bit voice/master volume register to normalized signed float [-1, 1]
inline float ps2_vol_to_float(uint16_t reg) noexcept {
    // Bit 15 = 0: fixed 15-bit signed volume (bits 0..14, shifted left 1 to 16-bit signed)
    // Bit 15 = 1: sweep mode (approximate using target/full scale if non-zero)
    if (reg & 0x8000u) {
        return (reg & 0x7FFFu) ? 0.75f : 0.0f;
    }
    const int16_t s = static_cast<int16_t>(reg << 1);
    return static_cast<float>(s) / 32768.0f;
}

enum class AdsrPhase : uint8_t {
    Off     = 0,
    Attack  = 1,
    Decay   = 2,
    Sustain = 3,
    Release = 4,
};

struct Spu2Voice {
    // Registers
    uint16_t voll   = 0x3FFF;
    uint16_t volr   = 0x3FFF;
    uint16_t pitch  = 0x1000;
    uint16_t adsr1  = 0x000F;
    uint16_t adsr2  = 0x0000;
    uint16_t envx   = 0;
    uint16_t volxl  = 0;
    uint16_t volxr  = 0;

    // Byte addresses in 2 MiB SPU2 RAM (PS2 addresses are 16-bit halfword aligned, stored as byte offsets)
    uint32_t ssa    = 0x5010;
    uint32_t lsax   = 0x5010;
    uint32_t nax    = 0x5010;

    // Runtime playback state (owned by RT audio path)
    bool      active        = false;
    bool      lsax_override = false;
    AdsrPhase adsr_phase    = AdsrPhase::Off;
    int32_t   env_level     = 0;      // 0 .. 0x7FFF << 16 (31-bit fixed point)
    uint32_t  phase_frac    = 0;      // 12-bit fractional sample index within 28-sample block
    int32_t   sample_idx    = 28;     // 0..27; >=28 triggers next ADPCM block decode
    int32_t   s1            = 0;      // ADPCM history t-1
    int32_t   s2            = 0;      // ADPCM history t-2
    int16_t   prev_sample   = 0;      // Last decoded sample for linear interpolation
    int16_t   pcm[28]       = {};     // Decoded samples of current 16-byte ADPCM block
    uint8_t   cur_flags     = 0;      // Flag byte of current ADPCM block
    uint32_t  kon_seq       = 0;      // Matches ee_voice_kon_seq to avoid stale telemetry overwrite
};

struct Spu2Core {
    Spu2Voice voices[24] = {};

    // Core registers
    uint16_t mvoll   = 0x3FFF;
    uint16_t mvolr   = 0x3FFF;
    uint16_t evoll   = 0;
    uint16_t evolr   = 0;
    uint16_t avoll   = 0;
    uint16_t avolr   = 0;
    uint16_t bvoll   = 0;
    uint16_t bvolr   = 0;
    uint16_t attr    = 0xC000; // Core enabled + unmuted by default
    uint16_t pmon    = 0;
    uint32_t kon     = 0;
    uint32_t koff    = 0;
    uint32_t endx    = 0x00FFFFFFu;
    uint32_t vmixl   = 0x00FFFFFFu;
    uint32_t vmixr   = 0x00FFFFFFu;
    uint32_t vmixel  = 0;
    uint32_t vmixer  = 0;
    uint32_t tsa     = 0x5010; // Transfer start address (bytes)
    uint32_t esa     = 0;      // Effect start address
    uint32_t eea     = 0;      // Effect end address
    uint32_t irqa    = 0;      // IRQ address
    uint16_t adma_stat = 0;
};

// Approximate ADSR delta per 48 kHz sample in 15.16 fixed point (max = 0x7FFF0000)
inline int32_t adsr_rate_step(uint32_t rate_shift, uint32_t rate_step) noexcept {
    // Hardware step is proportional to (7 - step) << max(0, 11 - shift)
    const uint32_t base = (7u - (rate_step & 3u));
    if (rate_shift <= 11u) {
        const uint32_t s = 11u - rate_shift;
        return static_cast<int32_t>(std::min<uint64_t>(0x7FFF0000ULL, static_cast<uint64_t>(base) << (s + 16u)));
    }
    const uint32_t shift_down = rate_shift - 11u;
    if (shift_down >= 20u) return 1;
    const uint32_t step = (base << 16u) >> shift_down;
    return static_cast<int32_t>(step ? step : 1u);
}

inline void step_adsr(Spu2Voice& v) noexcept {
    constexpr int64_t kMaxEnv = static_cast<int64_t>(0x7FFF) << 16;

    const uint32_t ar_exp   = (v.adsr1 >> 15) & 1u;
    const uint32_t ar_shift = (v.adsr1 >> 10) & 0x1Fu;
    const uint32_t ar_step  = (v.adsr1 >> 8) & 0x3u;
    const uint32_t dr_shift = (v.adsr1 >> 4) & 0xFu;
    const uint32_t sl_nib   = (v.adsr1) & 0xFu;
    const int64_t  sustain_level = static_cast<int64_t>((sl_nib + 1u) * 0x0800u - 1u) << 16;

    const uint32_t sr_exp   = (v.adsr2 >> 15) & 1u;
    const uint32_t sr_dec   = (v.adsr2 >> 14) & 1u;
    const uint32_t sr_shift = (v.adsr2 >> 8) & 0x1Fu;
    const uint32_t sr_step  = (v.adsr2 >> 6) & 0x3u;
    const uint32_t rr_exp   = (v.adsr2 >> 5) & 1u;
    const uint32_t rr_shift = (v.adsr2) & 0x1Fu;

    switch (v.adsr_phase) {
        case AdsrPhase::Off:
            v.env_level = 0;
            v.active = false;
            break;

        case AdsrPhase::Attack: {
            int64_t delta = adsr_rate_step(ar_shift, ar_step);
            if (ar_exp && v.env_level > (0x6000 << 16)) {
                delta = std::max<int64_t>(1, delta >> 2);
            }
            // Use 64-bit arithmetic: ar_shift==0 yields delta=0x38000000 which would overflow int32_t!
            const int64_t next = static_cast<int64_t>(v.env_level) + delta;
            if (next >= kMaxEnv) {
                v.env_level = static_cast<int32_t>(kMaxEnv);
                v.adsr_phase = AdsrPhase::Decay;
            } else {
                v.env_level = static_cast<int32_t>(next);
            }
            break;
        }

        case AdsrPhase::Decay: {
            const int64_t delta = adsr_rate_step(dr_shift, 0);
            // Exponential decay slows down as envelope approaches zero
            const int64_t scaled = (delta * std::max<int64_t>(1, v.env_level >> 16)) >> 15;
            const int64_t next = static_cast<int64_t>(v.env_level) - std::max<int64_t>(1, scaled);
            if (next <= sustain_level) {
                v.env_level = static_cast<int32_t>(sustain_level);
                v.adsr_phase = AdsrPhase::Sustain;
            } else {
                v.env_level = static_cast<int32_t>(next);
            }
            break;
        }

        case AdsrPhase::Sustain: {
            if (sr_shift == 0x1Fu) {
                // Infinite sustain (rate = 0)
                break;
            }
            int64_t delta = adsr_rate_step(sr_shift, sr_step);
            if (sr_dec) {
                if (sr_exp) {
                    delta = (delta * std::max<int64_t>(1, v.env_level >> 16)) >> 15;
                }
                const int64_t next = static_cast<int64_t>(v.env_level) - std::max<int64_t>(1, delta);
                v.env_level = static_cast<int32_t>(std::max<int64_t>(0, next));
            } else {
                if (sr_exp && v.env_level > (0x6000 << 16)) {
                    delta = std::max<int64_t>(1, delta >> 2);
                }
                const int64_t next = static_cast<int64_t>(v.env_level) + delta;
                v.env_level = static_cast<int32_t>(std::min<int64_t>(kMaxEnv, next));
            }
            break;
        }

        case AdsrPhase::Release: {
            if (rr_shift == 0x1Fu) {
                v.env_level = 0;
                v.adsr_phase = AdsrPhase::Off;
                v.active = false;
                break;
            }
            int64_t delta = adsr_rate_step(rr_shift, 0);
            if (rr_exp) {
                delta = (delta * std::max<int64_t>(1, v.env_level >> 16)) >> 15;
            }
            const int64_t next = static_cast<int64_t>(v.env_level) - std::max<int64_t>(1, delta);
            if (next <= 0) {
                v.env_level = 0;
                v.adsr_phase = AdsrPhase::Off;
                v.active = false;
            } else {
                v.env_level = static_cast<int32_t>(next);
            }
            break;
        }
    }

    v.envx = static_cast<uint16_t>((v.env_level >> 16) & 0x7FFFu);
}

// Lock-free SPSC command ring delivered from EE thread to CoreAudio RT render thread.
// Zero locks, zero allocations, zero blocking during render_samples() or write_ram().
constexpr uint32_t kCmdRingSize = 16384u; // Power of 2 (~340 full frames of 48-voice updates)
constexpr uint32_t kCmdRingMask = kCmdRingSize - 1u;

enum class Spu2CmdKind : uint8_t {
    Reset       = 0,
    SetParam    = 1,
    SetSwitch   = 2,
    SetAddr     = 3,
    SetCoreAttr = 4,
    WriteReg    = 5,
};

struct Spu2Cmd {
    Spu2CmdKind kind  = Spu2CmdKind::Reset;
    uint16_t    reg   = 0;
    uint32_t    val   = 0;
    uint32_t    epoch = 0;
    uint32_t    seq   = 0;
};

void apply_param_to_cores(Spu2Core cores[2], uint16_t reg, uint16_t val) noexcept {
    const int c = reg & 1;
    const int v = (reg >> 1) & 0x1F;
    const uint16_t type = reg & 0xFF00u;
    Spu2Core& core = cores[c];

    if (v < 24) {
        Spu2Voice& voice = core.voices[v];
        switch (type) {
            case 0x0000: voice.voll  = val; voice.volxl = val; return; // SD_VP_VOLL
            case 0x0100: voice.volr  = val; voice.volxr = val; return; // SD_VP_VOLR
            case 0x0200: voice.pitch = val; return;                    // SD_VP_PITCH
            case 0x0300: voice.adsr1 = val; return;                    // SD_VP_ADSR1
            case 0x0400: voice.adsr2 = val; return;                    // SD_VP_ADSR2
            case 0x0500: voice.envx  = val; return;                    // SD_VP_ENVX
            case 0x0600: voice.volxl = val; return;                    // SD_VP_VOLXL
            case 0x0700: voice.volxr = val; return;                    // SD_VP_VOLXR
            default: break;
        }
    }

    // Switch on `type` (reg & 0xFF00u) so SDK 3.0.0 bit-7 core regs (0x0980..0x1080) and legacy 0x0900..0x1000 both match!
    switch (type) {
        case 0x0900: core.mvoll = val; break; // SD_P_MVOLL (0x0980|c)
        case 0x0A00: core.mvolr = val; break; // SD_P_MVOLR (0x0A80|c)
        case 0x0B00: core.evoll = val; break; // SD_P_EVOLL (0x0B80|c)
        case 0x0C00: core.evolr = val; break; // SD_P_EVOLR (0x0C80|c)
        case 0x0D00: core.avoll = val; break; // SD_P_AVOLL (0x0D80|c)
        case 0x0E00: core.avolr = val; break; // SD_P_AVOLR (0x0E80|c)
        case 0x0F00: core.bvoll = val; break; // SD_P_BVOLL (0x0F80|c)
        case 0x1000: core.bvolr = val; break; // SD_P_BVOLR (0x1080|c)
        default: break;
    }
}

void apply_addr_to_cores(Spu2Core cores[2], uint16_t reg, uint32_t val) noexcept {
    const int c = reg & 1;
    const int v = (reg >> 1) & 0x1F;
    Spu2Core& core = cores[c];
    const uint32_t masked = val & (SPU2_RAM_SIZE - 2u);

    switch (reg & 0xFF40u) {
        case 0x2040: // SD_VA_SSA
            if (v < 24) {
                core.voices[v].ssa = masked;
                core.voices[v].lsax_override = false;
            }
            return;
        case 0x2140: // SD_VA_LSAX
            if (v < 24) {
                core.voices[v].lsax = masked;
                core.voices[v].lsax_override = true;
            }
            return;
        case 0x2240: // SD_VA_NAX
            if (v < 24) {
                core.voices[v].nax = masked;
            }
            return;
        default: break;
    }

    switch (reg & 0xFF00u) {
        case 0x1C00: core.esa  = masked; break; // SD_A_ESA
        case 0x1D00: core.eea  = masked; break; // SD_A_EEA
        case 0x1E00: core.tsa  = masked; break; // SD_A_TSA
        case 0x1F00: core.irqa = masked; break; // SD_A_IRQA
        default: break;
    }
}

void apply_core_attr_to_cores(Spu2Core cores[2], uint16_t& spdif_mode, uint16_t entry, uint16_t val) noexcept {
    const int c = entry & 1;
    Spu2Core& core = cores[c];
    switch (entry & 0xFFFEu) {
        case 0x0002: // SD_C_EFFECT_ENABLE
            if (val) core.attr |= 0x0080u; else core.attr &= ~0x0080u;
            break;
        case 0x0004: // SD_C_IRQ_ENABLE
            if (val) core.attr |= 0x0040u; else core.attr &= ~0x0040u;
            break;
        case 0x0006: // SD_C_MUTE_ENABLE (1 = unmute, 0 = mute in PS2 libsd!)
            if (val) core.attr |= 0x4000u; else core.attr &= ~0x4000u;
            break;
        case 0x0008: // SD_C_NOISE_CLK
            core.attr = static_cast<uint16_t>((core.attr & ~0x3F00u) | ((val & 0x3Fu) << 8));
            break;
        case 0x000A: // SD_C_SPDIF_MODE
            spdif_mode = val;
            break;
        default:
            break;
    }
}

void key_on_core(Spu2Core& core, uint32_t mask, uint32_t kon_seq) noexcept {
    mask &= 0x00FFFFFFu;
    core.kon = mask;
    for (int i = 0; i < 24; ++i) {
        if (!(mask & (1u << i))) continue;
        Spu2Voice& v = core.voices[i];
        v.nax = v.ssa & (SPU2_RAM_SIZE - 16u);
        if (!v.lsax_override) {
            v.lsax = v.nax;
        }
        v.s1 = 0;
        v.s2 = 0;
        v.prev_sample = 0;
        v.phase_frac = 0;
        v.sample_idx = 28; // Force decode of first block at SSA
        v.cur_flags = 0;
        v.env_level = 0;
        v.envx = 0;
        v.adsr_phase = AdsrPhase::Attack;
        v.active = true;
        v.kon_seq = kon_seq;
        core.endx &= ~(1u << i);
    }
}

void key_off_core(Spu2Core& core, uint32_t mask) noexcept {
    mask &= 0x00FFFFFFu;
    core.koff = mask;
    for (int i = 0; i < 24; ++i) {
        if (!(mask & (1u << i))) continue;
        Spu2Voice& v = core.voices[i];
        if (v.active && v.adsr_phase != AdsrPhase::Off) {
            v.adsr_phase = AdsrPhase::Release;
        }
    }
}

void apply_switch_to_cores(Spu2Core cores[2], uint16_t reg, uint32_t val, uint32_t kon_seq) noexcept {
    const int c = reg & 1;
    Spu2Core& core = cores[c];
    const uint16_t type = reg & 0xFF00u;

    switch (type) {
        case 0x1400: core.pmon = static_cast<uint16_t>(val); break;           // SD_S_PMON
        case 0x1500: key_on_core(core, val, kon_seq); break;                  // SD_S_KON
        case 0x1600: key_off_core(core, val); break;                          // SD_S_KOFF
        case 0x1700: core.endx &= ~(val & 0x00FFFFFFu); break;                // SD_S_ENDX (clear)
        case 0x1800: core.vmixl = val & 0x00FFFFFFu; break;                   // SD_S_VMIXL
        case 0x1900: core.vmixel = val & 0x00FFFFFFu; break;                  // SD_S_VMIXEL
        case 0x1A00: core.vmixr = val & 0x00FFFFFFu; break;                   // SD_S_VMIXR
        case 0x1B00: core.vmixer = val & 0x00FFFFFFu; break;                  // SD_S_VMIXER
        default: break;
    }
}

void apply_mmio_write_to_cores(Spu2Core cores[2], uint16_t& spdif_out, uint16_t& spdif_irq,
                               uint16_t& spdif_mode, uint16_t& spdif_media,
                               uint16_t off, uint16_t val, uint32_t kon_seq) noexcept {
    if (off >= 0x7C0u) {
        switch (off) {
            case 0x7C0: spdif_out = val; break;
            case 0x7C2: spdif_irq = val; break;
            case 0x7C6: spdif_mode = val; break;
            case 0x7C8: spdif_media = val; break;
            default: break;
        }
        return;
    }

    const int c = (off >= 0x400u) ? 1 : 0;
    const uint32_t r = off & 0x3FFu;
    Spu2Core& core = cores[c];

    if (r < 0x180u) {
        const int v = static_cast<int>(r >> 4);
        const uint32_t vr = r & 0xFu;
        Spu2Voice& voice = core.voices[v];
        switch (vr) {
            case 0x0: voice.voll = val; voice.volxl = val; break;
            case 0x2: voice.volr = val; voice.volxr = val; break;
            case 0x4: voice.pitch = val; break;
            case 0x6: voice.adsr1 = val; break;
            case 0x8: voice.adsr2 = val; break;
            case 0xA: voice.envx = val; break;
            case 0xC: voice.volxl = val; break;
            case 0xE: voice.volxr = val; break;
            default: break;
        }
        return;
    }

    if (r >= 0x1C0u && r < 0x2E0u) {
        const int v = static_cast<int>((r - 0x1C0u) / 12u);
        const uint32_t vr = (r - 0x1C0u) % 12u;
        if (v < 24) {
            Spu2Voice& voice = core.voices[v];
            switch (vr) {
                case 0x0: voice.ssa = (voice.ssa & 0x1FFFEu) | ((static_cast<uint32_t>(val) & 0x3Fu) << 17); break;
                case 0x2: voice.ssa = (voice.ssa & ~0x1FFFEu) | (static_cast<uint32_t>(val) << 1); break;
                case 0x4: voice.lsax = (voice.lsax & 0x1FFFEu) | ((static_cast<uint32_t>(val) & 0x3Fu) << 17); voice.lsax_override = true; break;
                case 0x6: voice.lsax = (voice.lsax & ~0x1FFFEu) | (static_cast<uint32_t>(val) << 1); voice.lsax_override = true; break;
                default: break;
            }
        }
        return;
    }

    switch (r) {
        case 0x19A: core.attr = val; break;
        case 0x1A0: key_on_core(core, (core.kon & 0x00FF0000u) | val, kon_seq); break;
        case 0x1A2: key_on_core(core, (core.kon & 0x0000FFFFu) | ((static_cast<uint32_t>(val) & 0xFFu) << 16), kon_seq); break;
        case 0x1A4: key_off_core(core, (core.koff & 0x00FF0000u) | val); break;
        case 0x1A6: key_off_core(core, (core.koff & 0x0000FFFFu) | ((static_cast<uint32_t>(val) & 0xFFu) << 16)); break;
        case 0x1A8: core.tsa = (core.tsa & 0x1FFFEu) | ((static_cast<uint32_t>(val) & 0x3Fu) << 17); break;
        case 0x1AA: core.tsa = (core.tsa & ~0x1FFFEu) | (static_cast<uint32_t>(val) << 1); break;
        case 0x1B0: core.adma_stat = val; break;
        case 0x340: core.endx &= ~static_cast<uint32_t>(val); break;
        case 0x342: core.endx &= ~(static_cast<uint32_t>(val) << 16); break;
        default: break;
    }
}

} // namespace

struct Spu2::Impl {
    // 2 MiB flat SPU2 RAM: accessed lock-free via relaxed atomics paired with
    // release/acquire fences so EE DMA/load_state and CoreAudio RT decode never race.
    // Matches real PS2 hardware DMA double-buffering — NEVER blocks CoreAudio RT thread!
    std::array<std::atomic<uint8_t>, SPU2_RAM_SIZE> ram{};

    void ram_clear() noexcept {
        for (size_t i = 0; i < SPU2_RAM_SIZE; ++i) {
            ram[i].store(0u, std::memory_order_relaxed);
        }
    }

    void ram_write(uint32_t byte_addr, const uint8_t* src, size_t len) noexcept {
        if (!src || len == 0u) return;
        const size_t n = std::min<size_t>(len, SPU2_RAM_SIZE);
        uint32_t pos = byte_addr & (SPU2_RAM_SIZE - 1u);
        for (size_t i = 0; i < n; ++i) {
            ram[pos].store(src[i], std::memory_order_relaxed);
            pos = (pos + 1u) & (SPU2_RAM_SIZE - 1u);
        }
    }

    void ram_read(uint32_t byte_addr, uint8_t* dst, size_t len) const noexcept {
        if (!dst || len == 0u) return;
        const size_t n = std::min<size_t>(len, SPU2_RAM_SIZE);
        uint32_t pos = byte_addr & (SPU2_RAM_SIZE - 1u);
        for (size_t i = 0; i < n; ++i) {
            dst[i] = ram[pos].load(std::memory_order_relaxed);
            pos = (pos + 1u) & (SPU2_RAM_SIZE - 1u);
        }
    }

    // EE-side shadow registers (protected only between non-RT EE callers; NEVER touched by render_samples!)
    std::mutex ee_mutex;
    Spu2Core   ee_cores[2]{};
    uint16_t   ee_spdif_out   = 0;
    uint16_t   ee_spdif_irq   = 0;
    uint16_t   ee_spdif_mode  = 0;
    uint16_t   ee_spdif_media = 0;
    uint32_t   ee_kon_counter = 0;

    // Audio-RT-private voice/core state (touched EXCLUSIVELY by render_samples() — ZERO locks!)
    Spu2Core   rt_cores[2]{};
    uint16_t   rt_spdif_out   = 0;
    uint16_t   rt_spdif_irq   = 0;
    uint16_t   rt_spdif_mode  = 0;
    uint16_t   rt_spdif_media = 0;
    uint32_t   rt_reset_epoch = 0;

    // Lock-free 4-slot RT state handoff for save-state load (0 mutexes in render_samples!)
    struct RtSnapshot {
        uint32_t epoch          = 0;
        Spu2Core cores[2]{};
        uint16_t spdif_out      = 0;
        uint16_t spdif_irq      = 0;
        uint16_t spdif_mode     = 0;
        uint16_t spdif_media    = 0;
    };
    RtSnapshot                  load_slots[4]{};
    alignas(64) std::atomic<uint32_t> load_epoch{0};
    uint32_t                    ee_load_seq = 0;

    // Lock-free SPSC command ring (EE producer -> Audio RT consumer)
    std::array<Spu2Cmd, kCmdRingSize> cmd_ring{};
    alignas(64) std::atomic<uint32_t> cmd_write{0};
    alignas(64) std::atomic<uint32_t> cmd_read{0};
    alignas(64) std::atomic<uint32_t> reset_epoch{0};

    // Lock-free live playback telemetry published by Audio RT thread and read by EE thread
    std::array<std::array<std::atomic<uint32_t>, 24>, 2> pub_nax{};
    std::array<std::array<std::atomic<uint32_t>, 24>, 2> pub_lsax{};
    std::array<std::array<std::atomic<uint16_t>, 24>, 2> pub_envx{};
    std::array<std::array<std::atomic<uint8_t>,  24>, 2> pub_flags{};
    std::array<std::array<std::atomic<uint8_t>,  24>, 2> pub_adsr_phase{};
    std::array<std::atomic<uint32_t>, 2>                 pub_endx{};
    std::array<std::atomic<uint32_t>, 2>                 ee_endx_clear_gen{};
    std::array<std::array<std::atomic<uint32_t>, 24>, 2> ee_voice_kon_seq{};

    std::atomic<uint64_t> total_frames{0};

    void reset_published_telemetry() noexcept {
        for (int c = 0; c < 2; ++c) {
            pub_endx[c].store(0x00FFFFFFu, std::memory_order_release);
            for (int v = 0; v < 24; ++v) {
                pub_nax[c][v].store(0x5010u, std::memory_order_relaxed);
                pub_lsax[c][v].store(0x5010u, std::memory_order_relaxed);
                pub_envx[c][v].store(0u, std::memory_order_relaxed);
                pub_flags[c][v].store(0u, std::memory_order_relaxed);
                pub_adsr_phase[c][v].store(static_cast<uint8_t>(AdsrPhase::Off), std::memory_order_relaxed);
                ee_voice_kon_seq[c][v].store(0u, std::memory_order_release);
            }
        }
    }

    // Must be called under ee_mutex
    void push_cmd_locked(Spu2CmdKind kind, uint16_t reg, uint32_t val, uint32_t seq = 0) noexcept {
        const uint32_t w = cmd_write.load(std::memory_order_relaxed);
        const uint32_t r = cmd_read.load(std::memory_order_acquire);
        if ((w - r) >= kCmdRingSize) {
            // Ring full (only possible if >16,384 register writes occur without render_samples draining)
            return;
        }
        Spu2Cmd cmd{};
        cmd.kind  = kind;
        cmd.reg   = reg;
        cmd.val   = val;
        cmd.epoch = reset_epoch.load(std::memory_order_relaxed);
        cmd.seq   = seq;
        cmd_ring[w & kCmdRingMask] = cmd;
        cmd_write.store(w + 1u, std::memory_order_release);
    }

    // Must be called under ee_mutex after ee_cores is updated for a KON mask
    void publish_ee_kon_locked(int c, uint32_t mask, uint32_t kon_seq) noexcept {
        mask &= 0x00FFFFFFu;
        const Spu2Core& core = ee_cores[c & 1];
        for (int i = 0; i < 24; ++i) {
            if (!(mask & (1u << i))) continue;
            const Spu2Voice& v = core.voices[i];
            ee_voice_kon_seq[c & 1][i].store(kon_seq, std::memory_order_release);
            pub_nax[c & 1][i].store(v.nax, std::memory_order_relaxed);
            pub_lsax[c & 1][i].store(v.lsax, std::memory_order_relaxed);
            pub_envx[c & 1][i].store(0u, std::memory_order_relaxed);
            pub_flags[c & 1][i].store(0u, std::memory_order_relaxed);
            pub_adsr_phase[c & 1][i].store(static_cast<uint8_t>(AdsrPhase::Attack), std::memory_order_relaxed);
        }
        pub_endx[c & 1].fetch_and(~mask, std::memory_order_release);
    }

    // Audio-RT-only helper: drain all queued commands lock-free before rendering samples
    void drain_cmds_rt() noexcept {
        const uint32_t target_epoch = reset_epoch.load(std::memory_order_acquire);
        if (target_epoch != rt_reset_epoch) {
            const uint32_t le = load_epoch.load(std::memory_order_acquire);
            const RtSnapshot& snap = load_slots[le & 3u];
            if (le != 0u && snap.epoch == target_epoch) {
                rt_cores[0]    = snap.cores[0];
                rt_cores[1]    = snap.cores[1];
                rt_spdif_out   = snap.spdif_out;
                rt_spdif_irq   = snap.spdif_irq;
                rt_spdif_mode  = snap.spdif_mode;
                rt_spdif_media = snap.spdif_media;
            } else {
                rt_cores[0] = Spu2Core{};
                rt_cores[1] = Spu2Core{};
                rt_spdif_out = 0;
                rt_spdif_irq = 0;
                rt_spdif_mode = 0;
                rt_spdif_media = 0;
            }
            rt_reset_epoch = target_epoch;
        }

        uint32_t r = cmd_read.load(std::memory_order_relaxed);
        const uint32_t w = cmd_write.load(std::memory_order_acquire);
        while (r != w) {
            const Spu2Cmd cmd = cmd_ring[r & kCmdRingMask];
            ++r;
            if (cmd.epoch < rt_reset_epoch) {
                continue; // Discard stale pre-reset commands
            }
            switch (cmd.kind) {
                case Spu2CmdKind::Reset:
                    rt_cores[0] = Spu2Core{};
                    rt_cores[1] = Spu2Core{};
                    rt_spdif_out = 0;
                    rt_spdif_irq = 0;
                    rt_spdif_mode = 0;
                    rt_spdif_media = 0;
                    break;
                case Spu2CmdKind::SetParam:
                    apply_param_to_cores(rt_cores, cmd.reg, static_cast<uint16_t>(cmd.val));
                    break;
                case Spu2CmdKind::SetSwitch:
                    apply_switch_to_cores(rt_cores, cmd.reg, cmd.val, cmd.seq);
                    break;
                case Spu2CmdKind::SetAddr:
                    apply_addr_to_cores(rt_cores, cmd.reg, cmd.val);
                    break;
                case Spu2CmdKind::SetCoreAttr:
                    apply_core_attr_to_cores(rt_cores, rt_spdif_mode, cmd.reg, static_cast<uint16_t>(cmd.val));
                    break;
                case Spu2CmdKind::WriteReg:
                    apply_mmio_write_to_cores(rt_cores, rt_spdif_out, rt_spdif_irq,
                                              rt_spdif_mode, rt_spdif_media,
                                              cmd.reg, static_cast<uint16_t>(cmd.val), cmd.seq);
                    break;
            }
        }
        cmd_read.store(r, std::memory_order_release);
    }

    // Audio-RT-only helper: decode next 16-byte ADPCM block for voice vi on core c
    bool decode_next_block_rt(int c, int vi, Spu2Voice& v) noexcept {
        bool hit_endx = false;
        // Handle loop/end flags of the block we just finished (if not first block)
        if (v.cur_flags & 0x01u) {
            // LOOP_END
            rt_cores[c].endx |= (1u << vi);
            hit_endx = true;
            if (v.cur_flags & 0x02u) {
                // LOOP flag set: jump to LSAX
                v.nax = v.lsax & (SPU2_RAM_SIZE - 16u);
            } else {
                // One-shot sample finished
                v.active = false;
                v.adsr_phase = AdsrPhase::Off;
                v.env_level = 0;
                v.envx = 0;
                std::memset(v.pcm, 0, sizeof(v.pcm));
                return true;
            }
        }

        const uint32_t addr = v.nax & (SPU2_RAM_SIZE - 16u);
        uint8_t blk[16];
        ram_read(addr, blk, sizeof(blk));
        v.cur_flags = blk[1];

        // Bit 2 = LOOP_START: latch current block address as LSAX unless overridden
        if (v.cur_flags & 0x04u) {
            v.lsax = addr;
        }

        Spu2::decode_adpcm_block(blk, v.pcm, v.s1, v.s2);
        v.nax = (addr + 16u) & (SPU2_RAM_SIZE - 16u);
        return hit_endx;
    }
};

Spu2::Spu2(Machine* m) : machine_(m), impl_(std::make_unique<Impl>()) {
    (void)machine_;
    reset();
}

Spu2::~Spu2() = default;

void Spu2::reset() {
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    impl_->ram_clear();
    std::atomic_thread_fence(std::memory_order_release);
    impl_->ee_cores[0] = Spu2Core{};
    impl_->ee_cores[1] = Spu2Core{};
    impl_->ee_spdif_out = 0;
    impl_->ee_spdif_irq = 0;
    impl_->ee_spdif_mode = 0;
    impl_->ee_spdif_media = 0;
    impl_->ee_kon_counter = 0;
    impl_->reset_published_telemetry();
    impl_->reset_epoch.fetch_add(1u, std::memory_order_release);
    impl_->push_cmd_locked(Spu2CmdKind::Reset, 0, 0);
    impl_->total_frames.store(0, std::memory_order_relaxed);
}

void Spu2::decode_adpcm_block(const uint8_t block[16], int16_t out28[28],
                              int32_t& s1, int32_t& s2) noexcept {
    const uint8_t header = block[0];
    uint32_t shift = header & 0x0Fu;
    if (shift > 12u) shift = 9u; // PS2/PSX hardware behavior for invalid shift > 12
    uint32_t filter = (header >> 4) & 0x07u;
    if (filter > 4u) filter = 4u;

    const int32_t f0 = kAdpcmF0[filter];
    const int32_t f1 = kAdpcmF1[filter];

    int32_t old1 = s1;
    int32_t old2 = s2;

    for (int i = 0; i < 14; ++i) {
        const uint8_t byte = block[2 + i];
        for (int n = 0; n < 2; ++n) {
            const int32_t nib = static_cast<int32_t>(static_cast<int16_t>((n == 0 ? (byte & 0x0Fu) : (byte >> 4)) << 12));
            const int32_t sample_in = nib >> shift;
            const int32_t pred = (old1 * f0 + old2 * f1 + 32) >> 6;
            const int16_t clamped = clamp_i16(sample_in + pred);
            out28[i * 2 + n] = clamped;
            old2 = old1;
            old1 = clamped;
        }
    }

    s1 = old1;
    s2 = old2;
}

void Spu2::write_ram(uint32_t byte_addr, const void* data, size_t bytes) {
    if (!data || bytes == 0) return;
    // Lock-free direct RAM write (matches PS2 SPU2 hardware DMA): never blocks CoreAudio RT thread!
    impl_->ram_write(byte_addr, static_cast<const uint8_t*>(data), bytes);
    std::atomic_thread_fence(std::memory_order_release);
}

void Spu2::read_ram(uint32_t byte_addr, void* dst, size_t bytes) const {
    if (!dst || bytes == 0) return;
    std::atomic_thread_fence(std::memory_order_acquire);
    impl_->ram_read(byte_addr, static_cast<uint8_t*>(dst), bytes);
}

void Spu2::set_param(uint16_t reg, uint16_t val) {
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    apply_param_to_cores(impl_->ee_cores, reg, val);
    const int c = reg & 1;
    const int v = (reg >> 1) & 0x1F;
    if (v < 24 && (reg & 0xFF00u) == 0x0500u) {
        impl_->pub_envx[c][v].store(val, std::memory_order_relaxed);
    }
    impl_->push_cmd_locked(Spu2CmdKind::SetParam, reg, val);
}

uint16_t Spu2::get_param(uint16_t reg) const {
    const int c = reg & 1;
    const int v = (reg >> 1) & 0x1F;
    const uint16_t type = reg & 0xFF00u;
    if (v < 24 && type == 0x0500u) {
        return impl_->pub_envx[c][v].load(std::memory_order_relaxed);
    }

    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    const Spu2Core& core = impl_->ee_cores[c];
    if (v < 24) {
        const Spu2Voice& voice = core.voices[v];
        switch (type) {
            case 0x0000: return voice.voll;
            case 0x0100: return voice.volr;
            case 0x0200: return voice.pitch;
            case 0x0300: return voice.adsr1;
            case 0x0400: return voice.adsr2;
            case 0x0600: return voice.volxl;
            case 0x0700: return voice.volxr;
            default: break;
        }
    }

    switch (type) {
        case 0x0900: return core.mvoll;
        case 0x0A00: return core.mvolr;
        case 0x0B00: return core.evoll;
        case 0x0C00: return core.evolr;
        case 0x0D00: return core.avoll;
        case 0x0E00: return core.avolr;
        case 0x0F00: return core.bvoll;
        case 0x1000: return core.bvolr;
        default: return 0;
    }
}

void Spu2::set_switch(uint16_t reg, uint32_t val) {
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    const int c = reg & 1;
    const uint16_t type = reg & 0xFF00u;
    uint32_t kon_seq = 0;
    if (type == 0x1500u) {
        kon_seq = ++impl_->ee_kon_counter;
    }
    apply_switch_to_cores(impl_->ee_cores, reg, val, kon_seq);
    if (type == 0x1500u) {
        impl_->publish_ee_kon_locked(c, val, kon_seq);
    } else if (type == 0x1700u) {
        impl_->ee_endx_clear_gen[c].fetch_add(1u, std::memory_order_release);
        impl_->pub_endx[c].fetch_and(~(val & 0x00FFFFFFu), std::memory_order_release);
    }
    impl_->push_cmd_locked(Spu2CmdKind::SetSwitch, reg, val, kon_seq);
}

uint32_t Spu2::get_switch(uint16_t reg) const {
    const int c = reg & 1;
    const uint16_t type = reg & 0xFF00u;
    if (type == 0x1700u) {
        return impl_->pub_endx[c].load(std::memory_order_acquire);
    }

    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    const Spu2Core& core = impl_->ee_cores[c];
    switch (type) {
        case 0x1400: return core.pmon;
        case 0x1500: return core.kon;
        case 0x1600: return core.koff;
        case 0x1800: return core.vmixl;
        case 0x1900: return core.vmixel;
        case 0x1A00: return core.vmixr;
        case 0x1B00: return core.vmixer;
        default: return 0;
    }
}

void Spu2::set_addr(uint16_t reg, uint32_t val) {
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    apply_addr_to_cores(impl_->ee_cores, reg, val);
    const int c = reg & 1;
    const int v = (reg >> 1) & 0x1F;
    const uint32_t masked = val & (SPU2_RAM_SIZE - 2u);
    if (v < 24) {
        const uint16_t vt = reg & 0xFF40u;
        if (vt == 0x2140u) {
            impl_->pub_lsax[c][v].store(masked, std::memory_order_relaxed);
        } else if (vt == 0x2240u) {
            impl_->pub_nax[c][v].store(masked, std::memory_order_relaxed);
        }
    }
    impl_->push_cmd_locked(Spu2CmdKind::SetAddr, reg, val);
}

uint32_t Spu2::get_addr(uint16_t reg) const {
    const int c = reg & 1;
    const int v = (reg >> 1) & 0x1F;
    switch (reg & 0xFF40u) {
        case 0x2140: return (v < 24) ? impl_->pub_lsax[c][v].load(std::memory_order_relaxed) : 0u;
        case 0x2240: return (v < 24) ? impl_->pub_nax[c][v].load(std::memory_order_relaxed) : 0u;
        default: break;
    }

    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    const Spu2Core& core = impl_->ee_cores[c];
    if ((reg & 0xFF40u) == 0x2040u) {
        return (v < 24) ? core.voices[v].ssa : 0u;
    }

    switch (reg & 0xFF00u) {
        case 0x1C00: return core.esa;
        case 0x1D00: return core.eea;
        case 0x1E00: return core.tsa;
        case 0x1F00: return core.irqa;
        default: return 0;
    }
}

void Spu2::set_core_attr(uint16_t entry, uint16_t val) {
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    apply_core_attr_to_cores(impl_->ee_cores, impl_->ee_spdif_mode, entry, val);
    impl_->push_cmd_locked(Spu2CmdKind::SetCoreAttr, entry, val);
}

int32_t Spu2::voice_trans(int16_t ch, uint16_t mode, const uint8_t* iop_buf,
                          uint32_t spu_addr, uint32_t size) {
    if (!iop_buf || size == 0) return 0;
    const int c = ch & 1;
    // mode bit 0: 0 = WRITE (IOP->SPU2), 1 = READ (SPU2->IOP)
    if ((mode & 1u) == 0u) {
        write_ram(spu_addr, iop_buf, size);
        std::lock_guard<std::mutex> lock(impl_->ee_mutex);
        impl_->ee_cores[c].tsa = (spu_addr + size) & (SPU2_RAM_SIZE - 2u);
    }
    return static_cast<int32_t>(size);
}

uint16_t Spu2::read_reg(uint32_t addr) {
    const uint32_t off = addr & 0x7FFu;

    // Core 0: 0x000..0x3FF, Core 1: 0x400..0x7FF
    if (off >= 0x7C0u) {
        std::lock_guard<std::mutex> lock(impl_->ee_mutex);
        switch (off) {
            case 0x7C0: return impl_->ee_spdif_out;
            case 0x7C2: return impl_->ee_spdif_irq;
            case 0x7C6: return impl_->ee_spdif_mode;
            case 0x7C8: return impl_->ee_spdif_media;
            default: return 0;
        }
    }

    const int c = (off >= 0x400u) ? 1 : 0;
    const uint32_t r = off & 0x3FFu;

    if (r == 0x340u) return static_cast<uint16_t>(impl_->pub_endx[c].load(std::memory_order_acquire) & 0xFFFFu);
    if (r == 0x342u) return static_cast<uint16_t>((impl_->pub_endx[c].load(std::memory_order_acquire) >> 16) & 0xFFu);

    if (r < 0x180u) {
        const int v = static_cast<int>(r >> 4);
        const uint32_t vr = r & 0xFu;
        if (vr == 0xAu) return impl_->pub_envx[c][v].load(std::memory_order_relaxed);
    }
    if (r >= 0x1C0u && r < 0x2E0u) {
        const int v = static_cast<int>((r - 0x1C0u) / 12u);
        const uint32_t vr = (r - 0x1C0u) % 12u;
        if (v < 24) {
            if (vr == 0x4u) return static_cast<uint16_t>((impl_->pub_lsax[c][v].load(std::memory_order_relaxed) >> 17) & 0x3Fu);
            if (vr == 0x6u) return static_cast<uint16_t>((impl_->pub_lsax[c][v].load(std::memory_order_relaxed) >> 1) & 0xFFFFu);
            if (vr == 0x8u) return static_cast<uint16_t>((impl_->pub_nax[c][v].load(std::memory_order_relaxed) >> 17) & 0x3Fu);
            if (vr == 0xAu) return static_cast<uint16_t>((impl_->pub_nax[c][v].load(std::memory_order_relaxed) >> 1) & 0xFFFFu);
        }
    }

    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    const Spu2Core& core = impl_->ee_cores[c];

    if (r < 0x180u) {
        const int v = static_cast<int>(r >> 4);
        const uint32_t vr = r & 0xFu;
        const Spu2Voice& voice = core.voices[v];
        switch (vr) {
            case 0x0: return voice.voll;
            case 0x2: return voice.volr;
            case 0x4: return voice.pitch;
            case 0x6: return voice.adsr1;
            case 0x8: return voice.adsr2;
            case 0xC: return voice.volxl;
            case 0xE: return voice.volxr;
            default: return 0;
        }
    }
    if (r >= 0x1C0u && r < 0x2E0u) {
        const int v = static_cast<int>((r - 0x1C0u) / 12u);
        const uint32_t vr = (r - 0x1C0u) % 12u;
        if (v < 24) {
            const Spu2Voice& voice = core.voices[v];
            switch (vr) {
                case 0x0: return static_cast<uint16_t>((voice.ssa >> 17) & 0x3Fu);
                case 0x2: return static_cast<uint16_t>((voice.ssa >> 1) & 0xFFFFu);
                default: return 0;
            }
        }
    }

    switch (r) {
        case 0x19A: return core.attr;
        case 0x1A8: return static_cast<uint16_t>((core.tsa >> 17) & 0x3Fu);
        case 0x1AA: return static_cast<uint16_t>((core.tsa >> 1) & 0xFFFFu);
        case 0x1B0: return core.adma_stat;
        case 0x344: return static_cast<uint16_t>(core.attr & 0x003Fu); // STATX (DMA ready!)
        default: return 0;
    }
}

void Spu2::write_reg(uint32_t addr, uint16_t val) {
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    const uint16_t off = static_cast<uint16_t>(addr & 0x7FFu);
    const int c = (off >= 0x400u && off < 0x7C0u) ? 1 : 0;
    const uint32_t r = off & 0x3FFu;

    if (off < 0x7C0u && r == 0x1ACu) {
        // Manual PIO data write to SPU2 RAM at TSA
        Spu2Core& core = impl_->ee_cores[c];
        const uint32_t a = core.tsa & (SPU2_RAM_SIZE - 2u);
        impl_->ram[a].store(static_cast<uint8_t>(val & 0xFFu), std::memory_order_relaxed);
        impl_->ram[a + 1].store(static_cast<uint8_t>(val >> 8), std::memory_order_relaxed);
        std::atomic_thread_fence(std::memory_order_release);
        core.tsa = (a + 2u) & (SPU2_RAM_SIZE - 2u);
        return;
    }

    uint32_t kon_seq = 0;
    if (off < 0x7C0u && (r == 0x1A0u || r == 0x1A2u)) {
        kon_seq = ++impl_->ee_kon_counter;
    }
    apply_mmio_write_to_cores(impl_->ee_cores, impl_->ee_spdif_out, impl_->ee_spdif_irq,
                              impl_->ee_spdif_mode, impl_->ee_spdif_media,
                              off, val, kon_seq);
    if (off < 0x7C0u) {
        if (r == 0x1A0u || r == 0x1A2u) {
            impl_->publish_ee_kon_locked(c, impl_->ee_cores[c].kon, kon_seq);
        } else if (r == 0x340u) {
            impl_->pub_endx[c].fetch_and(~static_cast<uint32_t>(val), std::memory_order_release);
        } else if (r == 0x342u) {
            impl_->pub_endx[c].fetch_and(~(static_cast<uint32_t>(val) << 16), std::memory_order_release);
        } else if (r < 0x180u && (r & 0xFu) == 0xAu) {
            impl_->pub_envx[c][r >> 4].store(val, std::memory_order_relaxed);
        } else if (r >= 0x1C0u && r < 0x2E0u) {
            const int v = static_cast<int>((r - 0x1C0u) / 12u);
            const uint32_t vr = (r - 0x1C0u) % 12u;
            if (v < 24 && (vr == 0x4u || vr == 0x6u)) {
                impl_->pub_lsax[c][v].store(impl_->ee_cores[c].voices[v].lsax, std::memory_order_relaxed);
            }
        }
    }
    impl_->push_cmd_locked(Spu2CmdKind::WriteReg, off, val, kon_seq);
}

// 100% LOCK-FREE, ALLOCATION-FREE CoreAudio realtime render callback!
size_t Spu2::render_samples(float* stereo_out, size_t frames) {
    if (!stereo_out || frames == 0) return 0;

    // Acquire any RAM writes from write_ram() and drain pending EE register commands lock-free
    std::atomic_thread_fence(std::memory_order_acquire);
    impl_->drain_cmds_rt();

    uint32_t touched_mask[2] = { 0u, 0u };
    uint32_t endx_set[2]     = { 0u, 0u };
    const uint32_t endx_gen_before[2] = {
        impl_->ee_endx_clear_gen[0].load(std::memory_order_acquire),
        impl_->ee_endx_clear_gen[1].load(std::memory_order_acquire),
    };

    for (size_t f = 0; f < frames; ++f) {
        float mix_l = 0.0f;
        float mix_r = 0.0f;

        for (int c = 0; c < 2; ++c) {
            Spu2Core& core = impl_->rt_cores[c];
            const bool unmuted = (core.attr & 0x4000u) != 0;
            const float mvol_l = unmuted ? ps2_vol_to_float(core.mvoll) : 0.0f;
            const float mvol_r = unmuted ? ps2_vol_to_float(core.mvolr) : 0.0f;

            float core_l = 0.0f;
            float core_r = 0.0f;

            for (int vi = 0; vi < 24; ++vi) {
                Spu2Voice& v = core.voices[vi];
                if (!v.active) continue;

                const uint32_t vbit = 1u << vi;
                touched_mask[c] |= vbit;

                // Ensure current block is decoded
                if (v.sample_idx >= 28) {
                    if (impl_->decode_next_block_rt(c, vi, v)) {
                        endx_set[c] |= vbit;
                    }
                    if (!v.active) continue;
                    v.sample_idx = 0;
                }

                // Linear interpolation between previous sample and current sample
                const float frac = static_cast<float>(v.phase_frac & 0xFFFu) * (1.0f / 4096.0f);
                const float s_cur = static_cast<float>(v.pcm[v.sample_idx]);
                const float s_prev = static_cast<float>(v.prev_sample);
                const float interp = (s_prev + (s_cur - s_prev) * frac) * (1.0f / 32768.0f);

                // Step ADSR envelope
                step_adsr(v);
                const float env = static_cast<float>(v.envx) * (1.0f / 32767.0f);
                const float voice_sig = interp * env;

                const bool to_l = ((core.vmixl | core.vmixel) & vbit) != 0 || (core.vmixl == 0 && core.vmixr == 0);
                const bool to_r = ((core.vmixr | core.vmixer) & vbit) != 0 || (core.vmixl == 0 && core.vmixr == 0);

                if (to_l) core_l += voice_sig * ps2_vol_to_float(v.voll);
                if (to_r) core_r += voice_sig * ps2_vol_to_float(v.volr);

                // Advance pitch (0x1000 = 1.0x at 48 kHz; clamp pitch to max 0x3FFF per hardware)
                const uint32_t step = std::min<uint32_t>(v.pitch, 0x3FFFu);
                v.phase_frac += step;
                while (v.phase_frac >= 0x1000u) {
                    v.phase_frac -= 0x1000u;
                    v.prev_sample = v.pcm[v.sample_idx];
                    v.sample_idx++;
                    if (v.sample_idx >= 28) {
                        if (impl_->decode_next_block_rt(c, vi, v)) {
                            endx_set[c] |= vbit;
                        }
                        if (!v.active) break;
                        v.sample_idx = 0;
                    }
                }
            }

            mix_l += core_l * mvol_l;
            mix_r += core_r * mvol_r;
        }

        // Gentle headroom & hard clamp to [-1, 1]
        stereo_out[f * 2 + 0] = std::clamp(mix_l * 0.5f, -1.0f, 1.0f);
        stereo_out[f * 2 + 1] = std::clamp(mix_r * 0.5f, -1.0f, 1.0f);
    }

    // Publish live voice telemetry once per callback (lock-free, guarded against concurrent EE KON & ENDX clears)
    for (int c = 0; c < 2; ++c) {
        uint32_t safe_endx = 0u;
        uint32_t mask = touched_mask[c];
        while (mask != 0u) {
            const int vi = __builtin_ctz(mask);
            mask &= mask - 1u;
            const Spu2Voice& v = impl_->rt_cores[c].voices[vi];
            if (v.kon_seq == impl_->ee_voice_kon_seq[c][vi].load(std::memory_order_acquire)) {
                impl_->pub_nax[c][vi].store(v.nax, std::memory_order_relaxed);
                impl_->pub_lsax[c][vi].store(v.lsax, std::memory_order_relaxed);
                impl_->pub_envx[c][vi].store(v.envx, std::memory_order_relaxed);
                impl_->pub_flags[c][vi].store(v.cur_flags, std::memory_order_relaxed);
                impl_->pub_adsr_phase[c][vi].store(static_cast<uint8_t>(v.adsr_phase), std::memory_order_relaxed);
                if ((endx_set[c] & (1u << vi)) != 0u) {
                    safe_endx |= (1u << vi);
                }
            }
        }
        if (safe_endx != 0u &&
            impl_->ee_endx_clear_gen[c].load(std::memory_order_acquire) == endx_gen_before[c]) {
            impl_->pub_endx[c].fetch_or(safe_endx, std::memory_order_release);
        }
    }

    impl_->total_frames.fetch_add(frames, std::memory_order_relaxed);
    return frames;
}

uint64_t Spu2::total_frames_rendered() const {
    return impl_->total_frames.load(std::memory_order_relaxed);
}

void Spu2::save_state(StateWriter& w) const {
    static_assert(std::is_trivially_copyable_v<Spu2Voice>, "Spu2Voice must be trivially copyable");
    static_assert(std::is_trivially_copyable_v<Spu2Core>, "Spu2Core must be trivially copyable");

    constexpr uint32_t kSpu2StateVer = 1u;
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);

    // Build a race-free snapshot by merging EE shadow registers with live atomic RT voice telemetry
    Spu2Core snap_cores[2] = { impl_->ee_cores[0], impl_->ee_cores[1] };
    for (int c = 0; c < 2; ++c) {
        const uint32_t endx = impl_->pub_endx[c].load(std::memory_order_acquire);
        snap_cores[c].endx = endx;
        for (int vi = 0; vi < 24; ++vi) {
            Spu2Voice& v = snap_cores[c].voices[vi];
            v.nax  = impl_->pub_nax[c][vi].load(std::memory_order_relaxed) & (SPU2_RAM_SIZE - 16u);
            v.lsax = impl_->pub_lsax[c][vi].load(std::memory_order_relaxed) & (SPU2_RAM_SIZE - 16u);
            v.envx = impl_->pub_envx[c][vi].load(std::memory_order_relaxed);
            v.cur_flags = impl_->pub_flags[c][vi].load(std::memory_order_relaxed);
            const uint8_t ph = impl_->pub_adsr_phase[c][vi].load(std::memory_order_relaxed);
            v.adsr_phase = (ph <= static_cast<uint8_t>(AdsrPhase::Release))
                               ? static_cast<AdsrPhase>(ph) : AdsrPhase::Off;
            v.kon_seq = impl_->ee_voice_kon_seq[c][vi].load(std::memory_order_relaxed);
            if (v.adsr_phase == AdsrPhase::Off || (((endx & (1u << vi)) != 0u) && v.envx == 0u)) {
                v.active     = false;
                v.adsr_phase = AdsrPhase::Off;
                v.env_level  = 0;
            } else if (v.active) {
                v.env_level   = static_cast<int32_t>(v.envx) << 16;
                v.sample_idx  = 28; // Re-decode next block cleanly using saved NAX + cur_flags (preserves LOOP_END -> LSAX!)
                v.phase_frac  = 0;
                v.s1          = 0;
                v.s2          = 0;
                v.prev_sample = 0;
                std::memset(v.pcm, 0, sizeof(v.pcm));
            }
        }
    }

    w.write_u32(kSpu2StateVer);
    w.write_u32(static_cast<uint32_t>(SPU2_RAM_SIZE));
    std::atomic_thread_fence(std::memory_order_acquire);
    std::vector<uint8_t> ram_snap(SPU2_RAM_SIZE);
    impl_->ram_read(0u, ram_snap.data(), SPU2_RAM_SIZE);
    w.write_bytes(ram_snap.data(), ram_snap.size());
    w.write_pod(snap_cores[0]);
    w.write_pod(snap_cores[1]);
    w.write_u16(impl_->ee_spdif_out);
    w.write_u16(impl_->ee_spdif_irq);
    w.write_u16(impl_->ee_spdif_mode);
    w.write_u16(impl_->ee_spdif_media);
    w.write_u32(impl_->ee_kon_counter);
    w.write_u64(impl_->total_frames.load(std::memory_order_relaxed));
}

bool Spu2::load_state(StateReader& r) {
    constexpr uint32_t kSpu2StateVer = 1u;
    const uint32_t ver    = r.read_u32();
    const uint32_t ram_sz = r.read_u32();
    if (!r.ok() || ver != kSpu2StateVer || ram_sz != SPU2_RAM_SIZE) return false;

    std::vector<uint8_t> new_ram(SPU2_RAM_SIZE);
    if (!r.read_bytes(new_ram.data(), SPU2_RAM_SIZE)) return false;

    Spu2Core cores[2]{};
    if (!r.read_pod(cores[0]) || !r.read_pod(cores[1])) return false;

    const uint16_t spdif_out   = r.read_u16();
    const uint16_t spdif_irq   = r.read_u16();
    const uint16_t spdif_mode  = r.read_u16();
    const uint16_t spdif_media = r.read_u16();
    const uint32_t kon_counter = r.read_u32();
    const uint64_t total_fr    = r.read_u64();
    if (!r.ok()) return false;

    // Sanitize restored voice fields so a corrupted state can never OOB ram[] or pcm[] in RT audio
    for (int c = 0; c < 2; ++c) {
        cores[c].endx &= 0x00FFFFFFu;
        cores[c].tsa  &= (SPU2_RAM_SIZE - 2u);
        for (int vi = 0; vi < 24; ++vi) {
            Spu2Voice& v = cores[c].voices[vi];
            v.ssa        &= (SPU2_RAM_SIZE - 16u);
            v.lsax       &= (SPU2_RAM_SIZE - 16u);
            v.nax        &= (SPU2_RAM_SIZE - 16u);
            v.sample_idx  = std::clamp<int32_t>(v.sample_idx, 0, 28);
            if (static_cast<uint8_t>(v.adsr_phase) > static_cast<uint8_t>(AdsrPhase::Release)) {
                v.adsr_phase = AdsrPhase::Off;
                v.active     = false;
            }
            v.env_level = std::clamp<int32_t>(v.env_level, 0, 0x7FFF << 16);
        }
    }

    // Commit atomically under ee_mutex and hand off lock-free to CoreAudio RT thread via load_slots[]!
    std::lock_guard<std::mutex> lock(impl_->ee_mutex);
    impl_->ram_write(0u, new_ram.data(), SPU2_RAM_SIZE);
    std::atomic_thread_fence(std::memory_order_release);

    impl_->ee_cores[0]    = cores[0];
    impl_->ee_cores[1]    = cores[1];
    impl_->ee_spdif_out   = spdif_out;
    impl_->ee_spdif_irq   = spdif_irq;
    impl_->ee_spdif_mode  = spdif_mode;
    impl_->ee_spdif_media = spdif_media;
    impl_->ee_kon_counter = kon_counter;
    impl_->total_frames.store(total_fr, std::memory_order_relaxed);

    for (int c = 0; c < 2; ++c) {
        impl_->pub_endx[c].store(cores[c].endx, std::memory_order_release);
        for (int vi = 0; vi < 24; ++vi) {
            const Spu2Voice& v = cores[c].voices[vi];
            impl_->ee_voice_kon_seq[c][vi].store(v.kon_seq, std::memory_order_release);
            impl_->pub_nax[c][vi].store(v.nax, std::memory_order_relaxed);
            impl_->pub_lsax[c][vi].store(v.lsax, std::memory_order_relaxed);
            impl_->pub_envx[c][vi].store(v.envx, std::memory_order_relaxed);
            impl_->pub_flags[c][vi].store(v.cur_flags, std::memory_order_relaxed);
            impl_->pub_adsr_phase[c][vi].store(static_cast<uint8_t>(v.adsr_phase), std::memory_order_relaxed);
        }
    }

    const uint32_t new_epoch = impl_->reset_epoch.load(std::memory_order_relaxed) + 1u;
    const uint32_t seq       = ++impl_->ee_load_seq;
    const uint32_t slot_idx  = seq & 3u;
    auto& slot = impl_->load_slots[slot_idx];
    slot.epoch       = new_epoch;
    slot.cores[0]    = cores[0];
    slot.cores[1]    = cores[1];
    slot.spdif_out   = spdif_out;
    slot.spdif_irq   = spdif_irq;
    slot.spdif_mode  = spdif_mode;
    slot.spdif_media = spdif_media;
    // Publish load_epoch BEFORE reset_epoch so drain_cmds_rt() observing target_epoch always sees snap!
    impl_->load_epoch.store((seq << 2) | slot_idx, std::memory_order_release);
    impl_->reset_epoch.store(new_epoch, std::memory_order_release);
    return true;
}

} // namespace cod3
