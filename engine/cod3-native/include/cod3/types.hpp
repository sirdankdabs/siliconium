#pragma once

#include <atomic>
#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <type_traits>

namespace cod3 {

// ============================================================================
// PS2 Hardware Architectural Constants
// ============================================================================

inline constexpr uint32_t EE_RAM_SIZE          = 32u * 1024u * 1024u; // 32 MiB
inline constexpr uint32_t EE_RAM_MASK          = EE_RAM_SIZE - 1u;    // 0x01FFFFFF
inline constexpr uint32_t EE_SCRATCHPAD_BASE   = 0x70000000u;
inline constexpr uint32_t EE_SCRATCHPAD_SIZE   = 16u * 1024u;         // 16 KiB
inline constexpr uint32_t EE_SCRATCHPAD_MASK   = EE_SCRATCHPAD_SIZE - 1u;

inline constexpr uint32_t IOP_RAM_SIZE         = 2u * 1024u * 1024u;  // 2 MiB
inline constexpr uint32_t IOP_RAM_MASK         = IOP_RAM_SIZE - 1u;

inline constexpr uint32_t GS_VRAM_SIZE         = 4u * 1024u * 1024u;  // 4 MiB
inline constexpr uint32_t GS_VRAM_MASK         = GS_VRAM_SIZE - 1u;
inline constexpr uint32_t GS_PAGE_SIZE         = 8192u;               // 8 KiB GS page
inline constexpr uint32_t GS_NUM_PAGES         = GS_VRAM_SIZE / GS_PAGE_SIZE; // 512

inline constexpr uint32_t SPU2_RAM_SIZE        = 2u * 1024u * 1024u;  // 2 MiB
inline constexpr uint32_t SPU2_SAMPLE_RATE     = 48000u;

inline constexpr uint32_t VU0_CODE_SIZE        = 4u * 1024u;          // 4 KiB
inline constexpr uint32_t VU0_DATA_SIZE        = 4u * 1024u;          // 4 KiB
inline constexpr uint32_t VU1_CODE_SIZE        = 16u * 1024u;         // 16 KiB
inline constexpr uint32_t VU1_DATA_SIZE        = 16u * 1024u;         // 16 KiB

inline constexpr uint32_t CODE_PAGE_SHIFT      = 12u;                 // 4 KiB pages
inline constexpr uint32_t CODE_PAGE_SIZE       = 1u << CODE_PAGE_SHIFT;
inline constexpr uint32_t EE_CODE_PAGES        = EE_RAM_SIZE >> CODE_PAGE_SHIFT; // 8192

inline constexpr uint64_t EE_CLOCK_HZ          = 294912000ULL;        // 294.912 MHz
inline constexpr uint64_t BUS_CLOCK_HZ         = 147456000ULL;        // 147.456 MHz
inline constexpr double   NTSC_VBLANK_HZ       = 59.94005994005994;
inline constexpr uint32_t NTSC_SCANLINES       = 262u;
inline constexpr uint64_t EE_CYCLES_PER_FRAME  = 4920115ULL;          // EE_CLOCK_HZ / 59.94
inline constexpr uint64_t EE_CYCLES_PER_HBLANK = 18779ULL;            // EE_CYCLES_PER_FRAME / 262

// Call of Duty 3 (USA) SLUS_214.26 ELF identification
inline constexpr uint32_t COD3_USA_ELF_CRC32   = 0x19B0440Fu;
inline constexpr uint32_t COD3_USA_ENTRY_PC    = 0x00100008u;
inline constexpr uint32_t COD3_USA_GP_VALUE    = 0x005B4270u;
inline constexpr uint32_t COD3_USA_TEXT_START  = 0x00100000u;
inline constexpr uint32_t COD3_USA_TEXT_SIZE   = 0x00318620u;
inline constexpr uint32_t COD3_USA_LOAD_END    = 0x005FC79Cu;

// ============================================================================
// 128-bit Fundamental Vector / Quadword Types (Standard-Layout, ARM64-aligned)
// ============================================================================

struct alignas(16) QWord {
    union {
        uint8_t    u8[16];
        int8_t     i8[16];
        uint16_t   u16[8];
        int16_t    i16[8];
        uint32_t   u32[4];
        int32_t    i32[4];
        uint64_t   u64[2];
        int64_t    i64[2];
        float      f32[4];
        __uint128_t u128;
        __int128_t  i128;
    };

    static QWord zero() noexcept {
        QWord q{};
        q.u64[0] = 0;
        q.u64[1] = 0;
        return q;
    }
};
static_assert(sizeof(QWord) == 16, "QWord must be 16 bytes");
static_assert(alignof(QWord) == 16, "QWord must be 16-byte aligned");
static_assert(std::is_standard_layout_v<QWord>, "QWord must be standard-layout");

struct alignas(16) Vec4f {
    union {
        float    f[4];
        uint32_t u[4];
        int32_t  i[4];
        uint64_t u64[2];
        struct {
            float x;
            float y;
            float z;
            float w;
        };
    };
};
static_assert(sizeof(Vec4f) == 16, "Vec4f must be 16 bytes");
static_assert(alignof(Vec4f) == 16, "Vec4f must be 16-byte aligned");
static_assert(std::is_standard_layout_v<Vec4f>, "Vec4f must be standard-layout");

union FprReg {
    float    f;
    uint32_t u;
    int32_t  i;
};
static_assert(sizeof(FprReg) == 4, "FprReg must be 4 bytes");
static_assert(std::is_standard_layout_v<FprReg>, "FprReg must be standard-layout");

// ============================================================================
// Exact PS2 Single-Precision Float Semantics (R5900 COP1 + VU0/VU1)
// PS2 floats have NO NaN and NO Inf: exponent 255 clamps to +-0x7F7FFFFF
// (FMAX = +-3.40282347e+38f), and subnormals flush to signed zero.
// ============================================================================

inline uint32_t f32_to_u32(float v) noexcept {
    uint32_t u;
    std::memcpy(&u, &v, sizeof(u));
    return u;
}

inline float u32_to_f32(uint32_t u) noexcept {
    float v;
    std::memcpy(&v, &u, sizeof(v));
    return v;
}

inline uint32_t ps2_clamp_u32(uint32_t u) noexcept {
    const uint32_t exp = u & 0x7F800000u;
    if (exp == 0u) {
        return u & 0x80000000u; // Flush subnormals to signed zero
    }
    if (exp == 0x7F800000u) {
        return (u & 0x80000000u) | 0x7F7FFFFFu; // Clamp Inf/NaN to +-FMAX
    }
    return u;
}

inline float ps2_clamp_f32(float v) noexcept {
    return u32_to_f32(ps2_clamp_u32(f32_to_u32(v)));
}

inline float ps2_flush_subnormal_f32(float v) noexcept {
    uint32_t u = f32_to_u32(v);
    if ((u & 0x7F800000u) == 0u) {
        u &= 0x80000000u;
    }
    return u32_to_f32(u);
}

inline float ps2_add_f32(float a, float b) noexcept {
    return ps2_clamp_f32(ps2_clamp_f32(a) + ps2_clamp_f32(b));
}

inline float ps2_sub_f32(float a, float b) noexcept {
    return ps2_clamp_f32(ps2_clamp_f32(a) - ps2_clamp_f32(b));
}

inline float ps2_mul_f32(float a, float b) noexcept {
    return ps2_clamp_f32(ps2_clamp_f32(a) * ps2_clamp_f32(b));
}

inline float ps2_div_f32(float a, float b) noexcept {
    const uint32_t ua = ps2_clamp_u32(f32_to_u32(a));
    const uint32_t ub = ps2_clamp_u32(f32_to_u32(b));
    const uint32_t sign = (ua ^ ub) & 0x80000000u;
    if ((ub & 0x7FFFFFFFu) == 0u) {
        // Real PS2 R5900 COP1 has no Inf/NaN: exponent 0xFF is valid and
        // DIV.S by zero returns +-Fmax = sign | 0x7FFFFFFF (exp=0xFF, frac=0x7FFFFF).
        // COD3's .bro runtime computes its `undefined` float sentinel via `1.0f / 0.0f`
        // and checks `(bits & 0x7F800000) == 0x7F800000`; arithmetic ops still clamp
        // exp==0xFF inputs safely via ps2_clamp_u32 before host IEEE FPU ops.
        return u32_to_f32(sign | 0x7FFFFFFFu);
    }
    if ((ua & 0x7FFFFFFFu) == 0u) {
        return u32_to_f32(sign);
    }
    return ps2_clamp_f32(u32_to_f32(ua) / u32_to_f32(ub));
}

inline float ps2_sqrt_f32(float a) noexcept {
    const uint32_t ua = ps2_clamp_u32(f32_to_u32(a)) & 0x7FFFFFFFu; // PS2 takes |a|
    if (ua == 0u) return 0.0f;
    return ps2_clamp_f32(std::sqrt(u32_to_f32(ua)));
}

inline float ps2_rsqrt_f32(float num, float den) noexcept {
    const float s = ps2_sqrt_f32(den);
    return ps2_div_f32(num, s);
}

// ============================================================================
// Logging
// ============================================================================

enum class LogLevel : int {
    Error = 0,
    Warn  = 1,
    Info  = 2,
    Debug = 3,
    Trace = 4,
};

inline std::atomic<int>& global_log_level() noexcept {
    static std::atomic<int> lvl{static_cast<int>(LogLevel::Info)};
    return lvl;
}

inline void set_log_level(LogLevel lvl) noexcept {
    global_log_level().store(static_cast<int>(lvl), std::memory_order_relaxed);
}

inline void log_msg(LogLevel lvl, const char* tag, const char* fmt, ...) noexcept {
    if (static_cast<int>(lvl) > global_log_level().load(std::memory_order_relaxed)) {
        return;
    }
    static constexpr const char* kNames[] = {"ERR", "WRN", "INF", "DBG", "TRC"};
    const int idx = static_cast<int>(lvl);
    const char* name = (idx >= 0 && idx <= 4) ? kNames[idx] : "LOG";
    std::fprintf(stderr, "[%s][%s] ", name, tag ? tag : "cod3");
    va_list ap;
    va_start(ap, fmt);
    std::vfprintf(stderr, fmt, ap);
    va_end(ap);
    std::fputc('\n', stderr);
}

// ============================================================================
// Forward Declarations & Central Machine Wiring
// ============================================================================

class Memory;
struct EeState;
class EeInterp;
class EeJit;
struct VuState;
class VuInterp;
class VuJitArm64;
class Dmac;
class Vif;
class Gif;
struct GsSink;
class Gs;
class MetalRenderer;
class Kernel;
class IopSif;
class Spu2;
class Ipu;
class Platform;
class Cod3Patches;

struct Machine {
    Memory*        mem         = nullptr;
    EeState*       ee_state    = nullptr;
    EeInterp*      ee_interp   = nullptr;
    EeJit*         ee_jit      = nullptr;
    VuState*       vu0_state   = nullptr;
    VuState*       vu1_state   = nullptr;
    VuInterp*      vu_interp   = nullptr;
    VuJitArm64*    vu_jit      = nullptr;
    Dmac*          dmac        = nullptr;
    Vif*           vif0        = nullptr;
    Vif*           vif1        = nullptr;
    Gif*           gif         = nullptr;
    GsSink*        gs_sink     = nullptr; // Points to Gs (or mock in unit tests)
    Gs*            gs          = nullptr;
    MetalRenderer* renderer    = nullptr;
    Kernel*        kernel      = nullptr;
    IopSif*        iop         = nullptr;
    Spu2*          spu2        = nullptr;
    Ipu*           ipu         = nullptr;
    Platform*      platform    = nullptr;
    Cod3Patches*   patches     = nullptr;

    // Optional lightweight test hooks (used by standalone unit tests without linking sibling modules)
    void (*syscall_hook)(EeState& state, int32_t syscall_num, void* user) = nullptr;
    void* syscall_hook_user = nullptr;

    // Optional MTVU (Multi-Threaded VU1/VIF1) synchronization & IRQ hooks (nullptr when single-threaded)
    void (*mtvu_sync_fn)(void* ctx)  = nullptr;
    void* mtvu_sync_ctx              = nullptr;
    void (*vif1_irq_hook)(void* ctx) = nullptr;
    void* vif1_irq_ctx               = nullptr;

    inline void sync_mtvu() const noexcept {
        if (__builtin_expect(mtvu_sync_fn != nullptr, 0)) {
            mtvu_sync_fn(mtvu_sync_ctx);
        }
    }
};

} // namespace cod3
