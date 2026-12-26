#include "cod3/ee_cpu.hpp"
#include "cod3/memory.hpp"
#include "cod3/vu.hpp"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <unordered_map>
#include <vector>

#if defined(__APPLE__) && defined(__aarch64__)
#include <libkern/OSCacheControl.h>
#include <pthread.h>
#include <sys/mman.h>
#define COD3_ARM64_JIT_SUPPORTED 1
#else
#define COD3_ARM64_JIT_SUPPORTED 0
#endif

namespace cod3 {

// Internal PC-hook query helpers provided by ee_interp.cpp
bool ee_interp_has_any_pc_hooks(const EeInterp* interp) noexcept;
bool ee_interp_has_pc_hook(const EeInterp* interp, uint32_t pc) noexcept;

namespace {

static_assert(offsetof(EeState, irq_pending) == offsetof(EeState, in_delay_slot) + 1,
              "EeState flags must be contiguous for single-word JIT check");
static_assert(offsetof(EeState, halted) == offsetof(EeState, in_delay_slot) + 2,
              "EeState flags must be contiguous for single-word JIT check");
static_assert(offsetof(EeState, exit_requested) == offsetof(EeState, in_delay_slot) + 3,
              "EeState flags must be contiguous for single-word JIT check");
static_assert((offsetof(EeState, in_delay_slot) & 3u) == 0u,
              "EeState flags word must be 4-byte aligned");
static_assert((offsetof(EeState, lo) & 15u) == 0u, "EeState::lo must be 16-byte aligned");
static_assert((offsetof(EeState, hi) & 15u) == 0u, "EeState::hi must be 16-byte aligned");
static_assert((offsetof(VuState, vf) & 15u) == 0u, "VuState::vf must be 16-byte aligned");
static_assert((offsetof(VuState, acc) & 15u) == 0u, "VuState::acc must be 16-byte aligned");

// ============================================================================
// Apple Silicon W^X RAII Guard
// ============================================================================

struct JitWriteGuard {
    JitWriteGuard() noexcept {
#if COD3_ARM64_JIT_SUPPORTED
        pthread_jit_write_protect_np(0);
#endif
    }
    ~JitWriteGuard() noexcept {
#if COD3_ARM64_JIT_SUPPORTED
        pthread_jit_write_protect_np(1);
#endif
    }
    JitWriteGuard(const JitWriteGuard&) = delete;
    JitWriteGuard& operator=(const JitWriteGuard&) = delete;
};

inline void flush_icache(void* start, size_t len) noexcept {
#if COD3_ARM64_JIT_SUPPORTED
    if (len > 0) {
        sys_icache_invalidate(start, len);
    }
#else
    (void)start;
    (void)len;
#endif
}

// ============================================================================
// Direct In-Memory ARM64 + NEON Machine Code Emitter
// ============================================================================

enum Cond : uint32_t {
    COND_EQ = 0x0,
    COND_NE = 0x1,
    COND_CS = 0x2, // HS / >= unsigned
    COND_CC = 0x3, // LO / < unsigned
    COND_MI = 0x4,
    COND_PL = 0x5,
    COND_VS = 0x6,
    COND_VC = 0x7,
    COND_HI = 0x8, // > unsigned
    COND_LS = 0x9, // <= unsigned
    COND_GE = 0xA, // >= signed
    COND_LT = 0xB, // < signed
    COND_GT = 0xC, // > signed
    COND_LE = 0xD, // <= signed
    COND_AL = 0xE,
};

constexpr uint32_t XZR = 31u;
constexpr uint32_t SP  = 31u;

// Pinned ARM64 callee-saved registers across all compiled JIT blocks
constexpr uint32_t REG_STATE    = 19u; // X19 = EeState*
constexpr uint32_t REG_RAM      = 20u; // X20 = uint8_t* ram_ptr
constexpr uint32_t REG_BUDGET   = 21u; // X21 = int64_t cycles_remaining
constexpr uint32_t REG_DISPATCH = 22u; // X22 = const uint32_t* flat_dispatch (32 MiB zero-collision!)
constexpr uint32_t REG_CODEBUF  = 23u; // X23 = uint8_t* code_buf (JIT arena base for 1-insn flat lookup)
constexpr uint32_t REG_SPR      = 24u; // X24 = uint8_t* spr_ptr
constexpr uint32_t REG_VU0      = 25u; // X25 = VuState* vu0_ptr
constexpr uint32_t REG_CYCLE    = 26u; // X26 = uint64_t cycle
constexpr uint32_t REG_INSNS    = 27u; // X27 = uint64_t insn_count
constexpr uint32_t REG_HASJIT   = 28u; // X28 = uint8_t* page_has_jit

// Stack scratch layout inside the 64-byte local frame (SP+0..SP+63, total frame 224B)
constexpr uint32_t STACK_OFF_TAKEN     = 0u;  // uint32_t branch taken flag
constexpr uint32_t STACK_OFF_TARGET    = 8u;  // uint32_t indirect branch target PC
constexpr uint32_t STACK_OFF_QWORD     = 16u; // 16-byte scratch QWord for slowpath 128-bit I/O
constexpr uint32_t STACK_OFF_FPCR      = 32u; // uint64_t saved host FPCR
constexpr uint32_t STACK_OFF_FPCR_MODE = 40u; // uint32_t 0 = host RN, 1 = VU0 RZ
constexpr uint32_t STACK_OFF_GLOBALGEN = 48u; // uint64_t global_code_gen snapshot on JIT entry

// Encodes ARM64 logical bitmask immediate (N, immr, imms). Returns false if not representable.
bool encode_bitmask_imm(uint64_t val, bool is64, uint32_t& out_n, uint32_t& out_immr, uint32_t& out_imms) noexcept {
    if (!is64) {
        val &= 0xFFFFFFFFULL;
        if (val == 0ULL || val == 0xFFFFFFFFULL) return false;
        val |= (val << 32);
    } else {
        if (val == 0ULL || val == ~0ULL) return false;
    }

    // Find smallest repeating element size: 2, 4, 8, 16, 32, 64
    uint32_t size = 64u;
    while (size > 2u) {
        const uint32_t half = size >> 1;
        const uint64_t mask = (1ULL << half) - 1ULL;
        if ((val & mask) == ((val >> half) & mask)) {
            size = half;
        } else {
            break;
        }
    }
    if (!is64 && size == 64u) return false;

    const uint64_t elem_mask = (size == 64u) ? ~0ULL : ((1ULL << size) - 1ULL);
    const uint64_t elem = val & elem_mask;

    // Check if elem is a rotated run of contiguous 1-bits
    uint64_t rotated = elem;
    uint32_t rot = 0u;
    if ((rotated & 1ULL) && (rotated & (1ULL << (size - 1u)))) {
        // Wraps around bit 0 / bit size-1: rotate right until MSB is 0 and LSB is 1
        while (rot < size && ((rotated & (1ULL << (size - 1u))) != 0ULL)) {
            rotated = ((rotated >> 1) | ((rotated & 1ULL) << (size - 1u))) & elem_mask;
            rot++;
        }
        // Now rotate right until LSB is 1 (if needed)
        while (rot < size && ((rotated & 1ULL) == 0ULL)) {
            rotated = ((rotated >> 1) | ((rotated & 1ULL) << (size - 1u))) & elem_mask;
            rot++;
        }
    } else {
        // Does not wrap: shift right until LSB is 1
        while (rot < size && ((rotated & 1ULL) == 0ULL)) {
            rotated = ((rotated >> 1) | ((rotated & 1ULL) << (size - 1u))) & elem_mask;
            rot++;
        }
    }

    // Now rotated must be (1 << ones) - 1
    if (rotated == 0ULL || (rotated & (rotated + 1ULL)) != 0ULL) {
        return false;
    }
    uint32_t ones = 0u;
    uint64_t tmp = rotated;
    while (tmp & 1ULL) {
        ones++;
        tmp >>= 1;
    }
    if (ones == 0u || ones >= size) return false;

    // Right-rotation amount from normalized (ones low bits) to original elem is (size - rot) % size
    const uint32_t immr = (size - (rot % size)) % size;
    const uint32_t n = (size == 64u) ? 1u : 0u;
    uint32_t imms = ones - 1u;
    if (size < 64u) {
        // Exact ARM64 imms encoding:
        // size=32: 0xxxxx, size=16: 10xxxx, size=8: 110xxx, size=4: 1110xx, size=2: 11110x
        const uint32_t prefix = (~(2u * size - 1u)) & 0x3Fu;
        imms = prefix | (ones - 1u);
    }

    out_n = n;
    out_immr = immr & 0x3Fu;
    out_imms = imms & 0x3Fu;
    return true;
}

class Arm64Emitter {
public:
    Arm64Emitter(uint32_t* cur, uint32_t* end) noexcept : cur_(cur), end_(end) {}

    uint32_t* cursor() const noexcept { return cur_; }
    bool      overflow() const noexcept { return overflow_; }
    size_t    remaining_insns() const noexcept { return (cur_ < end_) ? static_cast<size_t>(end_ - cur_) : 0u; }

    inline void emit(uint32_t insn) noexcept {
        if (cur_ < end_) {
            *cur_++ = insn;
        } else {
            overflow_ = true;
        }
    }

    static inline void patch_b(uint32_t* at, const uint32_t* target) noexcept {
        if (!at || !target) return;
        const int64_t diff = target - at;
        *at = 0x14000000u | (static_cast<uint32_t>(diff) & 0x03FFFFFFu);
    }

    static inline void patch_bl(uint32_t* at, const uint32_t* target) noexcept {
        if (!at || !target) return;
        const int64_t diff = target - at;
        *at = 0x94000000u | (static_cast<uint32_t>(diff) & 0x03FFFFFFu);
    }

    static inline void patch_b_cond(uint32_t* at, const uint32_t* target) noexcept {
        if (!at || !target) return;
        const int64_t diff = target - at;
        const uint32_t cond = *at & 0xFu;
        *at = 0x54000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | cond;
    }

    static inline void patch_cbz_cbnz(uint32_t* at, const uint32_t* target) noexcept {
        if (!at || !target) return;
        const int64_t diff = target - at;
        *at = (*at & 0xFF00001Fu) | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5);
    }

    // Branches & Calls (return nullptr on buffer overflow so patch_* can never write past end_)
    uint32_t* b(const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0x14000000u | (static_cast<uint32_t>(diff) & 0x03FFFFFFu));
        return at;
    }
    uint32_t* bl(const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0x94000000u | (static_cast<uint32_t>(diff) & 0x03FFFFFFu));
        return at;
    }
    uint32_t* b_cond(Cond c, const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0x54000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | static_cast<uint32_t>(c));
        return at;
    }
    uint32_t* cbz_w(uint32_t rt, const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0x34000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | rt);
        return at;
    }
    uint32_t* cbnz_w(uint32_t rt, const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0x35000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | rt);
        return at;
    }
    uint32_t* cbz_x(uint32_t rt, const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0xB4000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | rt);
        return at;
    }
    uint32_t* cbnz_x(uint32_t rt, const uint32_t* target = nullptr) noexcept {
        if (cur_ >= end_) { overflow_ = true; return nullptr; }
        uint32_t* at = cur_;
        const int64_t diff = target ? (target - at) : 0;
        emit(0xB5000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | rt);
        return at;
    }
    void br(uint32_t rn) noexcept  { emit(0xD61F0000u | (rn << 5)); }
    void blr(uint32_t rn) noexcept { emit(0xD63F0000u | (rn << 5)); }
    void ret() noexcept            { emit(0xD65F03C0u); }
    void nop() noexcept            { emit(0xD503201Fu); }

    // Moves & Immediates
    void mov_x(uint32_t rd, uint32_t rm) noexcept { emit(0xAA0003E0u | (rm << 16) | rd); }
    void mov_w(uint32_t rd, uint32_t rm) noexcept { emit(0x2A0003E0u | (rm << 16) | rd); }
    void movz_x(uint32_t rd, uint16_t imm, uint32_t hw = 0u) noexcept { emit(0xD2800000u | (hw << 21) | (uint32_t(imm) << 5) | rd); }
    void movn_x(uint32_t rd, uint16_t imm, uint32_t hw = 0u) noexcept { emit(0x92800000u | (hw << 21) | (uint32_t(imm) << 5) | rd); }
    void movk_x(uint32_t rd, uint16_t imm, uint32_t hw) noexcept      { emit(0xF2800000u | (hw << 21) | (uint32_t(imm) << 5) | rd); }
    void movz_w(uint32_t rd, uint16_t imm, uint32_t hw = 0u) noexcept { emit(0x52800000u | (hw << 21) | (uint32_t(imm) << 5) | rd); }
    void movn_w(uint32_t rd, uint16_t imm, uint32_t hw = 0u) noexcept { emit(0x12800000u | (hw << 21) | (uint32_t(imm) << 5) | rd); }
    void movk_w(uint32_t rd, uint16_t imm, uint32_t hw) noexcept      { emit(0x72800000u | (hw << 21) | (uint32_t(imm) << 5) | rd); }

    void mov_imm32(uint32_t rd, uint32_t val) noexcept {
        const uint16_t lo = static_cast<uint16_t>(val & 0xFFFFu);
        const uint16_t hi = static_cast<uint16_t>(val >> 16);
        if (hi == 0u) {
            movz_w(rd, lo, 0u);
        } else if (hi == 0xFFFFu) {
            movn_w(rd, static_cast<uint16_t>(~lo), 0u);
        } else if (lo == 0u) {
            movz_w(rd, hi, 1u);
        } else {
            movz_w(rd, lo, 0u);
            movk_w(rd, hi, 1u);
        }
    }

    void mov_imm64(uint32_t rd, uint64_t val) noexcept {
        if ((val >> 32) == 0ULL) {
            mov_imm32(rd, static_cast<uint32_t>(val));
            return;
        }
        if ((val >> 16) == 0xFFFFFFFFFFFFULL) {
            movn_x(rd, static_cast<uint16_t>(~val), 0u);
            return;
        }
        if (static_cast<int64_t>(val) < 0 && (val >> 32) == 0xFFFFFFFFULL) {
            const uint32_t inv = ~static_cast<uint32_t>(val);
            if ((inv >> 16) == 0u) {
                movn_x(rd, static_cast<uint16_t>(inv), 0u);
                return;
            }
            movn_x(rd, static_cast<uint16_t>(inv >> 16), 1u);
            if ((val & 0xFFFFu) != 0xFFFFu) {
                movk_x(rd, static_cast<uint16_t>(val & 0xFFFFu), 0u);
            }
            return;
        }
        bool first = true;
        for (uint32_t hw = 0; hw < 4u; ++hw) {
            const uint16_t chunk = static_cast<uint16_t>((val >> (hw * 16u)) & 0xFFFFu);
            if (chunk != 0u || (hw == 3u && first)) {
                if (first) {
                    movz_x(rd, chunk, hw);
                    first = false;
                } else {
                    movk_x(rd, chunk, hw);
                }
            }
        }
    }

    // Integer Arithmetic
    void add_x(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t lsl = 0u) noexcept  { emit(0x8B000000u | (rm << 16) | (lsl << 10) | (rn << 5) | rd); }
    void add_x_lsr(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t lsr) noexcept   { emit(0x8B400000u | (rm << 16) | ((lsr & 63u) << 10) | (rn << 5) | rd); }
    void sub_x(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t lsl = 0u) noexcept  { emit(0xCB000000u | (rm << 16) | (lsl << 10) | (rn << 5) | rd); }
    void subs_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept                    { emit(0xEB000000u | (rm << 16) | (rn << 5) | rd); }
    void add_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept                     { emit(0x0B000000u | (rm << 16) | (rn << 5) | rd); }
    void sub_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept                     { emit(0x4B000000u | (rm << 16) | (rn << 5) | rd); }
    void cmp_x(uint32_t rn, uint32_t rm) noexcept                                  { subs_x(XZR, rn, rm); }
    void cmp_w(uint32_t rn, uint32_t rm) noexcept                                  { emit(0x6B00001Fu | (rm << 16) | (rn << 5)); }

    void add_x_imm(uint32_t rd, uint32_t rn, uint32_t imm12, bool sh12 = false) noexcept {
        emit(0x91000000u | (sh12 ? (1u << 22) : 0u) | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void sub_x_imm(uint32_t rd, uint32_t rn, uint32_t imm12, bool sh12 = false) noexcept {
        emit(0xD1000000u | (sh12 ? (1u << 22) : 0u) | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void subs_x_imm(uint32_t rd, uint32_t rn, uint32_t imm12, bool sh12 = false) noexcept {
        emit(0xF1000000u | (sh12 ? (1u << 22) : 0u) | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void add_w_imm(uint32_t rd, uint32_t rn, uint32_t imm12, bool sh12 = false) noexcept {
        emit(0x11000000u | (sh12 ? (1u << 22) : 0u) | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void sub_w_imm(uint32_t rd, uint32_t rn, uint32_t imm12, bool sh12 = false) noexcept {
        emit(0x51000000u | (sh12 ? (1u << 22) : 0u) | ((imm12 & 0xFFFu) << 10) | (rn << 5) | rd);
    }
    void cmp_x_imm(uint32_t rn, uint32_t imm12) noexcept { subs_x_imm(XZR, rn, imm12); }
    void cmp_w_imm(uint32_t rn, uint32_t imm12) noexcept { emit(0x7100001Fu | ((imm12 & 0xFFFu) << 10) | (rn << 5)); }

    void add_w_simm(uint32_t rd, uint32_t rn, int32_t imm, uint32_t tmp) noexcept {
        if (rn == XZR) { mov_imm32(rd, static_cast<uint32_t>(imm)); return; }
        if (imm == 0) { if (rd != rn) mov_w(rd, rn); return; }
        if (imm > 0 && imm < 4096) { add_w_imm(rd, rn, static_cast<uint32_t>(imm)); return; }
        if (imm < 0 && imm > -4096) { sub_w_imm(rd, rn, static_cast<uint32_t>(-imm)); return; }
        mov_imm32(tmp, static_cast<uint32_t>(imm));
        add_w(rd, rn, tmp);
    }

    void add_x_simm(uint32_t rd, uint32_t rn, int64_t imm, uint32_t tmp) noexcept {
        if (rn == XZR) { mov_imm64(rd, static_cast<uint64_t>(imm)); return; }
        if (imm == 0) { if (rd != rn) mov_x(rd, rn); return; }
        if (imm > 0 && imm < 4096) { add_x_imm(rd, rn, static_cast<uint32_t>(imm)); return; }
        if (imm < 0 && imm > -4096) { sub_x_imm(rd, rn, static_cast<uint32_t>(-imm)); return; }
        mov_imm64(tmp, static_cast<uint64_t>(imm));
        add_x(rd, rn, tmp);
    }

    // Logical
    void and_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x8A000000u | (rm << 16) | (rn << 5) | rd); }
    void orr_x(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t lsl = 0u) noexcept { emit(0xAA000000u | (rm << 16) | (lsl << 10) | (rn << 5) | rd); }
    void eor_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0xCA000000u | (rm << 16) | (rn << 5) | rd); }
    void mvn_x(uint32_t rd, uint32_t rm) noexcept              { emit(0xAA2003E0u | (rm << 16) | rd); }
    void orr_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x2A000000u | (rm << 16) | (rn << 5) | rd); }
    void orr_w_lsl(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t lsl) noexcept {
        emit(0x2A000000u | (rm << 16) | ((lsl & 31u) << 10) | (rn << 5) | rd);
    }
    void and_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x0A000000u | (rm << 16) | (rn << 5) | rd); }
    void eor_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x4A000000u | (rm << 16) | (rn << 5) | rd); }
    void bic_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x0A200000u | (rm << 16) | (rn << 5) | rd); }

    void and_x_imm(uint32_t rd, uint32_t rn, uint64_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, true, n, immr, imms)) {
            emit(0x92000000u | (n << 22) | (immr << 16) | (imms << 10) | (rn << 5) | rd);
        } else {
            mov_imm64(tmp, imm);
            and_x(rd, rn, tmp);
        }
    }
    void orr_x_imm(uint32_t rd, uint32_t rn, uint64_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, true, n, immr, imms)) {
            emit(0xB2000000u | (n << 22) | (immr << 16) | (imms << 10) | (rn << 5) | rd);
        } else {
            mov_imm64(tmp, imm);
            orr_x(rd, rn, tmp);
        }
    }
    void eor_x_imm(uint32_t rd, uint32_t rn, uint64_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, true, n, immr, imms)) {
            emit(0xD2000000u | (n << 22) | (immr << 16) | (imms << 10) | (rn << 5) | rd);
        } else {
            mov_imm64(tmp, imm);
            eor_x(rd, rn, tmp);
        }
    }
    void and_w_imm(uint32_t rd, uint32_t rn, uint32_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, false, n, immr, imms)) {
            emit(0x12000000u | (immr << 16) | (imms << 10) | (rn << 5) | rd);
        } else {
            mov_imm32(tmp, imm);
            and_w(rd, rn, tmp);
        }
    }
    void orr_w_imm(uint32_t rd, uint32_t rn, uint32_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, false, n, immr, imms)) {
            emit(0x32000000u | (immr << 16) | (imms << 10) | (rn << 5) | rd);
        } else {
            mov_imm32(tmp, imm);
            orr_w(rd, rn, tmp);
        }
    }
    void eor_w_imm(uint32_t rd, uint32_t rn, uint32_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, false, n, immr, imms)) {
            emit(0x52000000u | (immr << 16) | (imms << 10) | (rn << 5) | rd);
        } else {
            mov_imm32(tmp, imm);
            eor_w(rd, rn, tmp);
        }
    }
    void tst_w_imm(uint32_t rn, uint32_t imm, uint32_t tmp) noexcept {
        uint32_t n, immr, imms;
        if (encode_bitmask_imm(imm, false, n, immr, imms)) {
            emit(0x7200001Fu | (immr << 16) | (imms << 10) | (rn << 5));
        } else {
            mov_imm32(tmp, imm);
            emit(0x6A00001Fu | (tmp << 16) | (rn << 5));
        }
    }

    // Sign-extend & Shifts
    void sxtw(uint32_t rd, uint32_t rn) noexcept { emit(0x93407C00u | (rn << 5) | rd); }
    void sxth(uint32_t rd, uint32_t rn) noexcept { emit(0x93403C00u | (rn << 5) | rd); }
    void sxtb(uint32_t rd, uint32_t rn) noexcept { emit(0x93401C00u | (rn << 5) | rd); }

    void lsl_w_imm(uint32_t rd, uint32_t rn, uint32_t s) noexcept {
        s &= 31u;
        if (s == 0u) { if (rd != rn) mov_w(rd, rn); return; }
        emit(0x53000000u | (((32u - s) & 31u) << 16) | ((31u - s) << 10) | (rn << 5) | rd);
    }
    void lsr_w_imm(uint32_t rd, uint32_t rn, uint32_t s) noexcept {
        s &= 31u;
        if (s == 0u) { if (rd != rn) mov_w(rd, rn); return; }
        emit(0x53007C00u | (s << 16) | (rn << 5) | rd);
    }
    void asr_w_imm(uint32_t rd, uint32_t rn, uint32_t s) noexcept {
        s &= 31u;
        if (s == 0u) { if (rd != rn) mov_w(rd, rn); return; }
        emit(0x13007C00u | (s << 16) | (rn << 5) | rd);
    }
    void lsl_x_imm(uint32_t rd, uint32_t rn, uint32_t s) noexcept {
        s &= 63u;
        if (s == 0u) { if (rd != rn) mov_x(rd, rn); return; }
        emit(0xD3400000u | (((64u - s) & 63u) << 16) | ((63u - s) << 10) | (rn << 5) | rd);
    }
    void lsr_x_imm(uint32_t rd, uint32_t rn, uint32_t s) noexcept {
        s &= 63u;
        if (s == 0u) { if (rd != rn) mov_x(rd, rn); return; }
        emit(0xD340FC00u | (s << 16) | (rn << 5) | rd);
    }
    void asr_x_imm(uint32_t rd, uint32_t rn, uint32_t s) noexcept {
        s &= 63u;
        if (s == 0u) { if (rd != rn) mov_x(rd, rn); return; }
        emit(0x9340FC00u | (s << 16) | (rn << 5) | rd);
    }
    void ubfx_w(uint32_t rd, uint32_t rn, uint32_t lsb, uint32_t width) noexcept {
        emit(0x53000000u | (lsb << 16) | ((lsb + width - 1u) << 10) | (rn << 5) | rd);
    }
    void lslv_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x1AC02000u | (rm << 16) | (rn << 5) | rd); }
    void lsrv_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x1AC02400u | (rm << 16) | (rn << 5) | rd); }
    void asrv_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x1AC02800u | (rm << 16) | (rn << 5) | rd); }
    void lslv_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x9AC02000u | (rm << 16) | (rn << 5) | rd); }
    void lsrv_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x9AC02400u | (rm << 16) | (rn << 5) | rd); }
    void asrv_x(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x9AC02800u | (rm << 16) | (rn << 5) | rd); }

    // Multiply / Divide / Conditional Select
    void smull(uint32_t rd, uint32_t rn, uint32_t rm) noexcept  { emit(0x9B207C00u | (rm << 16) | (rn << 5) | rd); }
    void umull(uint32_t rd, uint32_t rn, uint32_t rm) noexcept  { emit(0x9BA07C00u | (rm << 16) | (rn << 5) | rd); }
    void sdiv_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x1AC00C00u | (rm << 16) | (rn << 5) | rd); }
    void udiv_w(uint32_t rd, uint32_t rn, uint32_t rm) noexcept { emit(0x1AC00800u | (rm << 16) | (rn << 5) | rd); }
    void msub_w(uint32_t rd, uint32_t rn, uint32_t rm, uint32_t ra) noexcept {
        emit(0x1B008000u | (rm << 16) | (ra << 10) | (rn << 5) | rd);
    }
    void csel_x(uint32_t rd, uint32_t rn, uint32_t rm, Cond c) noexcept {
        emit(0x9A800000u | (rm << 16) | (static_cast<uint32_t>(c) << 12) | (rn << 5) | rd);
    }
    void csel_w(uint32_t rd, uint32_t rn, uint32_t rm, Cond c) noexcept {
        emit(0x1A800000u | (rm << 16) | (static_cast<uint32_t>(c) << 12) | (rn << 5) | rd);
    }
    void cset_x(uint32_t rd, Cond c) noexcept {
        emit(0x9A9F07E0u | ((static_cast<uint32_t>(c) ^ 1u) << 12) | rd);
    }
    void cset_w(uint32_t rd, Cond c) noexcept {
        emit(0x1A9F07E0u | ((static_cast<uint32_t>(c) ^ 1u) << 12) | rd);
    }

    // Loads & Stores (unsigned scaled offset)
    void ldrb_imm(uint32_t rt, uint32_t rn, uint32_t off) noexcept    { emit(0x39400000u | ((off & 0xFFFu) << 10) | (rn << 5) | rt); }
    void strb_imm(uint32_t rt, uint32_t rn, uint32_t off) noexcept    { emit(0x39000000u | ((off & 0xFFFu) << 10) | (rn << 5) | rt); }
    void ldrh_imm(uint32_t rt, uint32_t rn, uint32_t off) noexcept    { emit(0x79400000u | ((off >> 1) << 10) | (rn << 5) | rt); }
    void ldrsh_x_imm(uint32_t rt, uint32_t rn, uint32_t off) noexcept { emit(0x79800000u | ((off >> 1) << 10) | (rn << 5) | rt); }
    void strh_imm(uint32_t rt, uint32_t rn, uint32_t off) noexcept    { emit(0x79000000u | ((off >> 1) << 10) | (rn << 5) | rt); }
    void ldr_x(uint32_t rt, uint32_t rn, uint32_t off) noexcept       { emit(0xF9400000u | ((off >> 3) << 10) | (rn << 5) | rt); }
    void str_x(uint32_t rt, uint32_t rn, uint32_t off) noexcept       { emit(0xF9000000u | ((off >> 3) << 10) | (rn << 5) | rt); }
    void ldr_w(uint32_t rt, uint32_t rn, uint32_t off) noexcept       { emit(0xB9400000u | ((off >> 2) << 10) | (rn << 5) | rt); }
    void str_w(uint32_t rt, uint32_t rn, uint32_t off) noexcept       { emit(0xB9000000u | ((off >> 2) << 10) | (rn << 5) | rt); }
    void ldrsw(uint32_t rt, uint32_t rn, uint32_t off) noexcept       { emit(0xB9800000u | ((off >> 2) << 10) | (rn << 5) | rt); }
    void ldr_s(uint32_t vt, uint32_t rn, uint32_t off) noexcept       { emit(0xBD400000u | ((off >> 2) << 10) | (rn << 5) | vt); }
    void str_s(uint32_t vt, uint32_t rn, uint32_t off) noexcept       { emit(0xBD000000u | ((off >> 2) << 10) | (rn << 5) | vt); }
    void ldr_q(uint32_t vt, uint32_t rn, uint32_t off) noexcept       { emit(0x3DC00000u | ((off >> 4) << 10) | (rn << 5) | vt); }
    void str_q(uint32_t vt, uint32_t rn, uint32_t off) noexcept       { emit(0x3D800000u | ((off >> 4) << 10) | (rn << 5) | vt); }
    void ldr_q_pc(uint32_t vt, const uint32_t* target) noexcept {
        const int64_t diff = target - cur_;
        emit(0x9C000000u | ((static_cast<uint32_t>(diff) & 0x7FFFFu) << 5) | vt);
    }
    void mrs_fpcr(uint32_t rt) noexcept { emit(0xD53B4400u | rt); }
    void msr_fpcr(uint32_t rt) noexcept { emit(0xD51B4400u | rt); }

    // Loads & Stores (register offset [Xn, Xm])
    void adr(uint32_t rd, const void* target) noexcept {
        const int64_t diff = reinterpret_cast<const uint8_t*>(target) - reinterpret_cast<const uint8_t*>(cur_);
        const uint32_t immlo = static_cast<uint32_t>(diff) & 3u;
        const uint32_t immhi = static_cast<uint32_t>(diff >> 2) & 0x7FFFFu;
        emit(0x10000000u | (immlo << 29) | (immhi << 5) | rd);
    }
    void stp_d(uint32_t vt1, uint32_t vt2, uint32_t rn, int32_t off) noexcept {
        emit(0x6D000000u | ((static_cast<uint32_t>(off >> 3) & 0x7Fu) << 15) | (vt2 << 10) | (rn << 5) | vt1);
    }
    void ldp_d(uint32_t vt1, uint32_t vt2, uint32_t rn, int32_t off) noexcept {
        emit(0x6D400000u | ((static_cast<uint32_t>(off >> 3) & 0x7Fu) << 15) | (vt2 << 10) | (rn << 5) | vt1);
    }
    void stp_q(uint32_t vt1, uint32_t vt2, uint32_t rn, int32_t off) noexcept {
        emit(0xAD000000u | ((static_cast<uint32_t>(off >> 4) & 0x7Fu) << 15) | (vt2 << 10) | (rn << 5) | vt1);
    }
    void ldp_q(uint32_t vt1, uint32_t vt2, uint32_t rn, int32_t off) noexcept {
        emit(0xAD400000u | ((static_cast<uint32_t>(off >> 4) & 0x7Fu) << 15) | (vt2 << 10) | (rn << 5) | vt1);
    }
    void ldrb_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept  { emit(0x38606800u | (rm << 16) | (rn << 5) | rt); }
    void ldrsb_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept { emit(0x38A06800u | (rm << 16) | (rn << 5) | rt); }
    void ldrh_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept  { emit(0x78606800u | (rm << 16) | (rn << 5) | rt); }
    void ldrsh_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept { emit(0x78A06800u | (rm << 16) | (rn << 5) | rt); }
    void ldr_w_reg(uint32_t rt, uint32_t rn, uint32_t rm, bool lsl2 = false) noexcept {
        emit(0xB8606800u | (lsl2 ? (1u << 12) : 0u) | (rm << 16) | (rn << 5) | rt);
    }
    void ldrsw_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept { emit(0xB8A06800u | (rm << 16) | (rn << 5) | rt); }
    void ldr_x_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept { emit(0xF8606800u | (rm << 16) | (rn << 5) | rt); }
    void ldr_s_reg(uint32_t vt, uint32_t rn, uint32_t rm) noexcept { emit(0xBC606800u | (rm << 16) | (rn << 5) | vt); }
    void ldr_q_reg(uint32_t vt, uint32_t rn, uint32_t rm) noexcept { emit(0x3CE06800u | (rm << 16) | (rn << 5) | vt); }
    void strb_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept  { emit(0x38206800u | (rm << 16) | (rn << 5) | rt); }
    void strh_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept  { emit(0x78206800u | (rm << 16) | (rn << 5) | rt); }
    void str_w_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept { emit(0xB8206800u | (rm << 16) | (rn << 5) | rt); }
    void str_x_reg(uint32_t rt, uint32_t rn, uint32_t rm) noexcept { emit(0xF8206800u | (rm << 16) | (rn << 5) | rt); }
    void str_s_reg(uint32_t vt, uint32_t rn, uint32_t rm) noexcept { emit(0xBC206800u | (rm << 16) | (rn << 5) | vt); }
    void str_q_reg(uint32_t vt, uint32_t rn, uint32_t rm) noexcept { emit(0x3CA06800u | (rm << 16) | (rn << 5) | vt); }

    // Pair loads/stores
    void stp_x(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t off) noexcept {
        emit(0xA9000000u | ((static_cast<uint32_t>(off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }
    void ldp_x(uint32_t rt1, uint32_t rt2, uint32_t rn, int32_t off) noexcept {
        emit(0xA9400000u | ((static_cast<uint32_t>(off >> 3) & 0x7Fu) << 15) | (rt2 << 10) | (rn << 5) | rt1);
    }

    // Scalar single-precision FP
    void fmov_w_s(uint32_t wd, uint32_t sn) noexcept   { emit(0x1E260000u | (sn << 5) | wd); }
    void fmov_s_w(uint32_t sd, uint32_t wn) noexcept   { emit(0x1E270000u | (wn << 5) | sd); }
    void fmov_s(uint32_t sd, uint32_t sn) noexcept     { emit(0x1E204000u | (sn << 5) | sd); }
    void fabs_s(uint32_t sd, uint32_t sn) noexcept     { emit(0x1E20C000u | (sn << 5) | sd); }
    void fneg_s(uint32_t sd, uint32_t sn) noexcept     { emit(0x1E214000u | (sn << 5) | sd); }
    void fsqrt_s(uint32_t sd, uint32_t sn) noexcept    { emit(0x1E21C000u | (sn << 5) | sd); }
    void fadd_s(uint32_t sd, uint32_t sn, uint32_t sm) noexcept { emit(0x1E202800u | (sm << 16) | (sn << 5) | sd); }
    void fsub_s(uint32_t sd, uint32_t sn, uint32_t sm) noexcept { emit(0x1E203800u | (sm << 16) | (sn << 5) | sd); }
    void fmul_s(uint32_t sd, uint32_t sn, uint32_t sm) noexcept { emit(0x1E200800u | (sm << 16) | (sn << 5) | sd); }
    void fdiv_s(uint32_t sd, uint32_t sn, uint32_t sm) noexcept { emit(0x1E201800u | (sm << 16) | (sn << 5) | sd); }
    void fcmp_s(uint32_t sn, uint32_t sm) noexcept     { emit(0x1E202000u | (sm << 16) | (sn << 5)); }
    void scvtf_s_w(uint32_t sd, uint32_t wn) noexcept  { emit(0x1E220000u | (wn << 5) | sd); }
    void fcvtzs_w_s(uint32_t wd, uint32_t sn) noexcept { emit(0x1E380000u | (sn << 5) | wd); }

    // 128-bit NEON SIMD (for R5900 MMI)
    void orr_16b(uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4EA01C00u | (vm << 16) | (vn << 5) | vd); }
    void and_16b(uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4E201C00u | (vm << 16) | (vn << 5) | vd); }
    void eor_16b(uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x6E201C00u | (vm << 16) | (vn << 5) | vd); }
    void mvn_16b(uint32_t vd, uint32_t vn) noexcept               { emit(0x6E205800u | (vn << 5) | vd); }
    void zip1(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4E003800u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void zip2(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4E007800u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void add_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept { emit(0x4E208400u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void sub_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept { emit(0x6E208400u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void sqadd_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept { emit(0x4E200C00u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void uqadd_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept { emit(0x6E200C00u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void sqsub_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept { emit(0x4E202C00u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void uqsub_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept { emit(0x6E202C00u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void smax_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4E206400u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void smin_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4E206C00u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void cmgt_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x4E203400u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void cmeq_v(uint32_t sz, uint32_t vd, uint32_t vn, uint32_t vm) noexcept  { emit(0x6E208C00u | (sz << 22) | (vm << 16) | (vn << 5) | vd); }
    void shl_v_imm(uint32_t imm7, uint32_t vd, uint32_t vn) noexcept          { emit(0x4F005400u | (imm7 << 16) | (vn << 5) | vd); }
    void ushr_v_imm(uint32_t imm7, uint32_t vd, uint32_t vn) noexcept         { emit(0x6F000400u | (imm7 << 16) | (vn << 5) | vd); }
    void sshr_v_imm(uint32_t imm7, uint32_t vd, uint32_t vn) noexcept         { emit(0x4F000400u | (imm7 << 16) | (vn << 5) | vd); }
    void fadd_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept              { emit(0x4E20D400u | (vm << 16) | (vn << 5) | vd); }
    void fsub_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept              { emit(0x4EA0D400u | (vm << 16) | (vn << 5) | vd); }
    void fmul_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept              { emit(0x6E20DC00u | (vm << 16) | (vn << 5) | vd); }
    void dup_4s_elem(uint32_t vd, uint32_t vn, uint32_t lane) noexcept        { emit(0x4E040400u | ((lane & 3u) << 19) | (vn << 5) | vd); }
    void dup_4s_w(uint32_t vd, uint32_t wn) noexcept                          { emit(0x4E040C00u | (wn << 5) | vd); }
    void ins_s(uint32_t vd, uint32_t dst_lane, uint32_t vn, uint32_t src_lane) noexcept {
        emit(0x6E040400u | ((dst_lane & 3u) << 19) | ((src_lane & 3u) << 13) | (vn << 5) | vd);
    }
    void ext_16b(uint32_t vd, uint32_t vn, uint32_t vm, uint32_t imm4) noexcept {
        emit(0x6E000000u | (vm << 16) | ((imm4 & 15u) << 11) | (vn << 5) | vd);
    }
    void bsl_16b(uint32_t vd, uint32_t vn, uint32_t vm) noexcept              { emit(0x6E601C00u | (vm << 16) | (vn << 5) | vd); }
    void cmeq_4s_zero(uint32_t vd, uint32_t vn) noexcept                      { emit(0x4EA09800u | (vn << 5) | vd); }
    void cmlt_4s_zero(uint32_t vd, uint32_t vn) noexcept                      { emit(0x4EA0A800u | (vn << 5) | vd); }
    void cmge_4s(uint32_t vd, uint32_t vn, uint32_t vm) noexcept              { emit(0x4EA03C00u | (vm << 16) | (vn << 5) | vd); }
    void addv_4s(uint32_t sd, uint32_t vn) noexcept                           { emit(0x4EB1B800u | (vn << 5) | sd); }

    // Fast PS2 single-precision float clamp on Sd (bit-exact with cod3::ps2_clamp_u32!).
    // Normal floats (1 <= exp <= 254, 99.99% of game math) skip the INT->FP writeback completely,
    // eliminating the Apple Silicon FP<->INT cross-domain stall on the hot path!
    void emit_ps2_clamp_s(uint32_t sd) noexcept {
        fmov_w_s(0u, sd);
        ubfx_w(1u, 0u, 23u, 8u);           // W1 = exponent (0..255)
        sub_w_imm(1u, 1u, 1u);             // normal: 0..253; Inf/NaN: 254; zero/subnorm: 0xFFFFFFFF
        cmp_w_imm(1u, 254u);
        uint32_t* br_normal = b_cond(COND_CC); // unsigned < 254 -> normal float, untouched!
        // Cold clamp path (only hit for zero, subnormal, Inf, or NaN):
        and_w_imm(2u, 0u, 0x80000000u, 3u); // W2 = sign bit
        mov_imm32(3u, 0x7F7FFFFFu);
        orr_w(3u, 2u, 3u);                  // W3 = sign | 0x7F7FFFFF
        cmp_w_imm(1u, 254u);
        csel_w(0u, 3u, 2u, COND_EQ);        // exp==255 -> +-FMAX, else exp==0 -> +-0.0
        fmov_s_w(sd, 0u);
        patch_b_cond(br_normal, cursor());
    }

private:
    uint32_t* cur_;
    uint32_t* end_;
    bool      overflow_ = false;
};

// ============================================================================
// Per-Block 64-bit Local Write-Back GPR Cache (X9 .. X15)
// ============================================================================

class GprCache {
public:
    static constexpr size_t NUM_SLOTS = 7;
    static constexpr uint32_t HOST_REGS[NUM_SLOTS] = {9u, 10u, 11u, 12u, 13u, 14u, 15u};

    explicit GprCache(Arm64Emitter& a) noexcept : a_(a) { reset_tracking(); }

    void reset_tracking() noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            slots_[i] = Slot{-1, false, 0u};
        }
        clock_ = 1u;
    }

    uint32_t read(uint32_t gpr) noexcept {
        if (gpr == 0u) return XZR;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(gpr)) {
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(gpr);
        slots_[idx] = Slot{static_cast<int8_t>(gpr), false, ++clock_};
        a_.ldr_x(HOST_REGS[idx], REG_STATE, gpr * 16u);
        return HOST_REGS[idx];
    }

    uint32_t write(uint32_t gpr) noexcept {
        if (gpr == 0u) return XZR;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(gpr)) {
                slots_[i].dirty = true;
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(gpr);
        slots_[idx] = Slot{static_cast<int8_t>(gpr), true, ++clock_};
        return HOST_REGS[idx];
    }

    uint32_t read_write(uint32_t gpr) noexcept {
        if (gpr == 0u) return XZR;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(gpr)) {
                slots_[i].dirty = true;
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(gpr);
        slots_[idx] = Slot{static_cast<int8_t>(gpr), true, ++clock_};
        a_.ldr_x(HOST_REGS[idx], REG_STATE, gpr * 16u);
        return HOST_REGS[idx];
    }

    void flush_reg(uint32_t gpr) noexcept {
        if (gpr == 0u) return;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(gpr) && slots_[i].dirty) {
                a_.str_x(HOST_REGS[i], REG_STATE, gpr * 16u);
                slots_[i].dirty = false;
            }
        }
    }

    void evict_reg(uint32_t gpr, bool writeback = true) noexcept {
        if (gpr == 0u) return;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(gpr)) {
                if (writeback && slots_[i].dirty) {
                    a_.str_x(HOST_REGS[i], REG_STATE, gpr * 16u);
                }
                slots_[i] = Slot{-1, false, 0u};
            }
        }
    }

    void flush_all(bool clear_slots) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest > 0 && slots_[i].dirty) {
                a_.str_x(HOST_REGS[i], REG_STATE, static_cast<uint32_t>(slots_[i].guest) * 16u);
                slots_[i].dirty = false;
            }
            if (clear_slots) {
                slots_[i] = Slot{-1, false, 0u};
            }
        }
    }

    // Snapshot of currently live host regs (for saving/restoring in cold C++ stubs)
    uint32_t live_mask() const noexcept {
        uint32_t m = 0u;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest > 0) m |= (1u << i);
        }
        return m;
    }

    uint8_t fill_dirty_snapshot(std::array<std::pair<uint8_t, uint8_t>, NUM_SLOTS>& out) const noexcept {
        uint8_t cnt = 0;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest > 0 && slots_[i].dirty) {
                out[cnt++] = {static_cast<uint8_t>(slots_[i].guest), static_cast<uint8_t>(HOST_REGS[i])};
            }
        }
        return cnt;
    }

    // Emit flush of all dirty regs WITHOUT altering tracking state (used inside cold exit stubs!)
    void emit_flush_dirty_non_mutating() const noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest > 0 && slots_[i].dirty) {
                a_.str_x(HOST_REGS[i], REG_STATE, static_cast<uint32_t>(slots_[i].guest) * 16u);
            }
        }
    }

private:
    struct Slot {
        int8_t   guest;
        bool     dirty;
        uint32_t lru;
    };

    size_t alloc_slot(uint32_t avoid_guest) noexcept {
        (void)avoid_guest;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest < 0) return i;
        }
        size_t best = 0;
        for (size_t i = 1; i < NUM_SLOTS; ++i) {
            if (slots_[i].lru < slots_[best].lru) best = i;
        }
        if (slots_[best].dirty && slots_[best].guest > 0) {
            a_.str_x(HOST_REGS[best], REG_STATE, static_cast<uint32_t>(slots_[best].guest) * 16u);
        }
        slots_[best] = Slot{-1, false, 0u};
        return best;
    }

    Arm64Emitter& a_;
    Slot          slots_[NUM_SLOTS];
    uint32_t      clock_ = 1u;
};

// ============================================================================
// Per-Block COP1 Single-Precision FPR + ACC Write-Back Cache (S8 .. S15)
//   - S8..S15 lie in AAPCS64 callee-saved D8..D15 (saved once in entry_trampoline),
//     so cached FPRs survive cold C++ calls with ZERO spilling!
//   - Guest IDs 0..31 = EeState::fpr[0..31], Guest ID 32 = EeState::fpu_acc.
// ============================================================================

constexpr uint32_t FPU_ACC_GUEST_ID = 32u;

class FprCache {
public:
    static constexpr size_t NUM_SLOTS = 8;
    static constexpr uint32_t HOST_REGS[NUM_SLOTS] = {8u, 9u, 10u, 11u, 12u, 13u, 14u, 15u};

    explicit FprCache(Arm64Emitter& a) noexcept : a_(a) { reset_tracking(); }

    static inline uint32_t guest_offset(uint32_t g) noexcept {
        return (g == FPU_ACC_GUEST_ID) ? static_cast<uint32_t>(offsetof(EeState, fpu_acc))
                                       : static_cast<uint32_t>(offsetof(EeState, fpr) + g * 4u);
    }

    void reset_tracking() noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            slots_[i] = Slot{-1, false, 0u};
        }
        clock_ = 1u;
    }

    int find(uint32_t g) const noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(g)) return static_cast<int>(HOST_REGS[i]);
        }
        return -1;
    }

    uint32_t read(uint32_t g, uint32_t avoid1 = 0xFFu, uint32_t avoid2 = 0xFFu) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(g)) {
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(avoid1, avoid2);
        slots_[idx] = Slot{static_cast<int8_t>(g), false, ++clock_};
        a_.ldr_s(HOST_REGS[idx], REG_STATE, guest_offset(g));
        return HOST_REGS[idx];
    }

    uint32_t write(uint32_t g, uint32_t avoid1 = 0xFFu, uint32_t avoid2 = 0xFFu) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(g)) {
                slots_[i].dirty = true;
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(avoid1, avoid2);
        slots_[idx] = Slot{static_cast<int8_t>(g), true, ++clock_};
        return HOST_REGS[idx];
    }

    void flush_all(bool clear_slots) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest >= 0 && slots_[i].dirty) {
                a_.str_s(HOST_REGS[i], REG_STATE, guest_offset(static_cast<uint32_t>(slots_[i].guest)));
                slots_[i].dirty = false;
            }
            if (clear_slots) {
                slots_[i] = Slot{-1, false, 0u};
            }
        }
    }

    uint8_t fill_dirty_snapshot(std::array<std::pair<uint8_t, uint8_t>, NUM_SLOTS>& out) const noexcept {
        uint8_t cnt = 0;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest >= 0 && slots_[i].dirty) {
                out[cnt++] = {static_cast<uint8_t>(slots_[i].guest), static_cast<uint8_t>(HOST_REGS[i])};
            }
        }
        return cnt;
    }

private:
    struct Slot {
        int8_t   guest;
        bool     dirty;
        uint32_t lru;
    };

    size_t alloc_slot(uint32_t avoid1, uint32_t avoid2) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest < 0) return i;
        }
        size_t best = NUM_SLOTS;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            const uint32_t g = static_cast<uint32_t>(slots_[i].guest);
            if (g == avoid1 || g == avoid2) continue;
            if (best == NUM_SLOTS || slots_[i].lru < slots_[best].lru) best = i;
        }
        if (best == NUM_SLOTS) best = 0;
        if (slots_[best].dirty && slots_[best].guest >= 0) {
            a_.str_s(HOST_REGS[best], REG_STATE, guest_offset(static_cast<uint32_t>(slots_[best].guest)));
        }
        slots_[best] = Slot{-1, false, 0u};
        return best;
    }

    Arm64Emitter& a_;
    Slot          slots_[NUM_SLOTS];
    uint32_t      clock_ = 1u;
};

// ============================================================================
// Per-Block COP2 VU0 128-bit VF + ACC Write-Back Cache (V20..V27 + V28=ACC)
//   - Caller-saved NEON registers (100% disjoint from V0..V7 scratch, S8..S15
//     FprCache, V16..V19 vu0_finish_fmac_stub, and V29 deferred sticky flags).
//   - Preserved across cold C++ calls via vu0_save_mask in emit_save_live_regs.
// ============================================================================

class Vu0VfCache {
public:
    static constexpr size_t NUM_SLOTS = 8;
    static constexpr uint32_t HOST_REGS[NUM_SLOTS] = {20u, 21u, 22u, 23u, 24u, 25u, 26u, 27u};
    static constexpr uint32_t ACC_HOST_REG = 28u;

    explicit Vu0VfCache(Arm64Emitter& a) noexcept : a_(a) { reset_tracking(); }

    void reset_tracking() noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            slots_[i] = Slot{-1, false, 0u};
        }
        acc_loaded_ = false;
        acc_dirty_  = false;
        clock_      = 1u;
    }

    int find_vf(uint32_t vf) const noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(vf)) return static_cast<int>(HOST_REGS[i]);
        }
        return -1;
    }

    // Read VF[0..31] into V20..V27 (caller guarantees REG_VU0 != nullptr or guards flush)
    uint32_t read_vf(uint32_t vf, uint32_t avoid = 0xFFu) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(vf)) {
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(avoid, false);
        slots_[idx] = Slot{static_cast<int8_t>(vf), false, ++clock_};
        a_.ldr_q(HOST_REGS[idx], REG_VU0, offsetof(VuState, vf) + vf * 16u);
        return HOST_REGS[idx];
    }

    // Full 4-lane overwrite of VF[1..31] (no prior VuState load; safe even outside REG_VU0 check)
    uint32_t write_vf_full(uint32_t vf, bool guard_evict_null = true) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(vf)) {
                slots_[i].dirty = true;
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(0xFFu, guard_evict_null);
        slots_[idx] = Slot{static_cast<int8_t>(vf), true, ++clock_};
        return HOST_REGS[idx];
    }

    // Partial-lane update of VF[1..31] (loads old value if not cached; caller guarantees REG_VU0 != null)
    uint32_t read_write_vf(uint32_t vf) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest == static_cast<int8_t>(vf)) {
                slots_[i].dirty = true;
                slots_[i].lru = ++clock_;
                return HOST_REGS[i];
            }
        }
        const size_t idx = alloc_slot(0xFFu, false);
        slots_[idx] = Slot{static_cast<int8_t>(vf), true, ++clock_};
        a_.ldr_q(HOST_REGS[idx], REG_VU0, offsetof(VuState, vf) + vf * 16u);
        return HOST_REGS[idx];
    }

    // Read ACC into V28 (caller guarantees REG_VU0 != nullptr)
    uint32_t read_acc() noexcept {
        if (!acc_loaded_) {
            a_.ldr_q(ACC_HOST_REG, REG_VU0, offsetof(VuState, acc));
            acc_loaded_ = true;
        }
        return ACC_HOST_REG;
    }

    uint32_t write_acc_full() noexcept {
        acc_loaded_ = true;
        acc_dirty_  = true;
        return ACC_HOST_REG;
    }

    uint32_t read_write_acc() noexcept {
        if (!acc_loaded_) {
            a_.ldr_q(ACC_HOST_REG, REG_VU0, offsetof(VuState, acc));
            acc_loaded_ = true;
        }
        acc_dirty_ = true;
        return ACC_HOST_REG;
    }

    // Bitmask of live caller-saved V20..V29 (bits 0..7 = V20..V27, bit 8 = V28 ACC, bit 9 = V29 sticky)
    uint16_t live_mask(bool sticky_active) const noexcept {
        uint16_t m = 0u;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest >= 0) m |= static_cast<uint16_t>(1u << i);
        }
        if (acc_loaded_) m |= static_cast<uint16_t>(1u << 8);
        if (sticky_active) m |= static_cast<uint16_t>(1u << 9);
        return m;
    }

    void flush_all(bool clear_slots) noexcept {
        bool any_dirty = acc_dirty_;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest > 0 && slots_[i].dirty) { any_dirty = true; break; }
        }
        if (any_dirty) {
            uint32_t* skip_null = a_.cbz_x(REG_VU0);
            for (size_t i = 0; i < NUM_SLOTS; ++i) {
                if (slots_[i].guest > 0 && slots_[i].dirty) {
                    a_.str_q(HOST_REGS[i], REG_VU0, offsetof(VuState, vf) + static_cast<uint32_t>(slots_[i].guest) * 16u);
                    slots_[i].dirty = false;
                }
            }
            if (acc_dirty_) {
                a_.str_q(ACC_HOST_REG, REG_VU0, offsetof(VuState, acc));
                acc_dirty_ = false;
            }
            Arm64Emitter::patch_cbz_cbnz(skip_null, a_.cursor());
        }
        if (clear_slots) {
            reset_tracking();
        }
    }

    uint8_t fill_dirty_snapshot(std::array<std::pair<uint8_t, uint8_t>, NUM_SLOTS>& out,
                                bool& out_acc_dirty) const noexcept {
        uint8_t cnt = 0;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest > 0 && slots_[i].dirty) {
                out[cnt++] = {static_cast<uint8_t>(slots_[i].guest), static_cast<uint8_t>(HOST_REGS[i])};
            }
        }
        out_acc_dirty = acc_dirty_;
        return cnt;
    }

private:
    struct Slot {
        int8_t   guest;
        bool     dirty;
        uint32_t lru;
    };

    size_t alloc_slot(uint32_t avoid, bool guard_null) noexcept {
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (slots_[i].guest < 0) return i;
        }
        size_t best = NUM_SLOTS;
        for (size_t i = 0; i < NUM_SLOTS; ++i) {
            if (static_cast<uint32_t>(slots_[i].guest) == avoid) continue;
            if (best == NUM_SLOTS || slots_[i].lru < slots_[best].lru) best = i;
        }
        if (best == NUM_SLOTS) best = 0;
        if (slots_[best].dirty && slots_[best].guest > 0) {
            uint32_t* sn = guard_null ? a_.cbz_x(REG_VU0) : nullptr;
            a_.str_q(HOST_REGS[best], REG_VU0, offsetof(VuState, vf) + static_cast<uint32_t>(slots_[best].guest) * 16u);
            if (sn) Arm64Emitter::patch_cbz_cbnz(sn, a_.cursor());
        }
        slots_[best] = Slot{-1, false, 0u};
        return best;
    }

    Arm64Emitter& a_;
    Slot          slots_[NUM_SLOTS];
    bool          acc_loaded_ = false;
    bool          acc_dirty_  = false;
    uint32_t      clock_      = 1u;
};

// ============================================================================
// Zero-Collision 32 MiB Flat Arena-Offset Dispatch Table & Compiled Block Metadata
// ============================================================================

constexpr size_t FLAT_DISPATCH_ENTRIES = EE_RAM_SIZE / 4u;                  // 8,388,608 slots (1 per 4B RAM PC)
constexpr size_t FLAT_DISPATCH_BYTES   = FLAT_DISPATCH_ENTRIES * sizeof(uint32_t); // 32 MiB demand-zero VM

struct LinkSite {
    uint32_t* patch_addr        = nullptr;
    uint32_t* unlinked_stub     = nullptr;
    uint32_t* target_code_start = nullptr;
    uint32_t* source_code_start = nullptr;
    uint32_t  source_pc         = 0u;
    uint32_t  target_pc         = 0u;
    uint32_t  target_page       = 0u;
};

struct CompiledBlock {
    uint32_t  start_pc   = 0u;
    uint32_t  end_pc     = 0u; // exclusive
    uint32_t  page0      = 0u;
    uint32_t  page1      = 0u;
    uint32_t  gen0       = 0u;
    uint32_t  gen1       = 0u;
    uint32_t* code_start = nullptr;
    size_t    code_bytes = 0u;
};

// Cold-path deferred stubs emitted after the hot block body
enum class ColdKind : uint8_t {
    Load8S, Load8U, Load16S, Load16U, Load32S, Load32U, Load64, Load128Gpr, LoadF32, Load128Vu0, LoadUnaligned,
    Store8, Store16, Store32, Store64, Store128Gpr, StoreF32, Store128Vu0, StoreUnaligned,
    UnlinkedExit,
    SmcStoreExit,
};

// Alignment bits folded into RAM (0xFE000000) / SPR (0xFFFFC000) fastpath TST masks so
// unaligned 16/32/64/128-bit accesses (including last 1..7 B of RAM/SPR or cross-page SD)
// ALWAYS take the Memory::jit_read*/write* slowpath with zero extra hot-path instructions.
inline uint32_t fastpath_align_mask(ColdKind kind) noexcept {
    switch (kind) {
        case ColdKind::Load8S:
        case ColdKind::Load8U:
        case ColdKind::Store8:
            return 0u;
        case ColdKind::Load16S:
        case ColdKind::Load16U:
        case ColdKind::Store16:
            return 1u;
        case ColdKind::Load32S:
        case ColdKind::Load32U:
        case ColdKind::LoadF32:
        case ColdKind::Store32:
        case ColdKind::StoreF32:
            return 3u;
        case ColdKind::Load64:
        case ColdKind::Store64:
            return 7u;
        case ColdKind::Load128Gpr:
        case ColdKind::Load128Vu0:
        case ColdKind::Store128Gpr:
        case ColdKind::Store128Vu0:
            return 15u;
        default:
            return 0u;
    }
}

struct ColdStub {
    ColdKind  kind;
    uint32_t* branch_in;             // conditional/unconditional branch jumping to this stub
    uint32_t* smc_branch_in = nullptr; // optional CBNZ branch jumping directly to post-SPR C++ store path
    uint32_t* resume_addr;           // where hot path resumes (nullptr for exit stubs)
    uint32_t  dst_or_val_reg;        // host X/W/V reg or guest reg index
    uint32_t  addr_reg;              // host reg holding VA (usually W0)
    uint32_t  live_mask;             // live GprCache slots to preserve across C++ call
    uint32_t  guest_pc_next;         // for exit stubs / SMC exit
    uint32_t  cycles_so_far;
    uint32_t  insns_so_far;
    bool      is_b_cond;             // true if branch_in is B.cond, false if B / CBNZ / CBZ
    bool      is_cbz_cbnz;
    bool      is_smc_stub;           // true for aligned RAM SMC store stub (skip SPR check)
    bool      smc_exit_on_hit;       // unconditionally exit block after SMC RAM store
    bool      check_global_gen_smc;  // non-RAM/unaligned store: exit block if global_code_gen changed
    bool      delay_slot_smc_bounce; // delay-slot store: set in_delay_slot=1 on SMC to break static chain
    uint8_t   unaligned_op = 0u;     // MIPS opcode for unaligned stubs OR guest VF idx for Store128Vu0
    uint16_t  vu0_save_mask = 0u;    // live V20..V29 bitmask to preserve across cold C++ call
    std::array<std::pair<uint8_t, uint8_t>, GprCache::NUM_SLOTS> dirty_snapshot{};
    uint8_t   dirty_count = 0;
    std::array<std::pair<uint8_t, uint8_t>, FprCache::NUM_SLOTS> fpr_dirty_snapshot{};
    uint8_t   fpr_dirty_count = 0;
    std::array<std::pair<uint8_t, uint8_t>, Vu0VfCache::NUM_SLOTS> vu0_dirty_snapshot{};
    uint8_t   vu0_dirty_count = 0;
    bool      vu0_acc_dirty = false;
};

// Helper: branch check
inline bool is_branch_insn(uint32_t insn) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    switch (op) {
        case 0x00: return (insn & 0x3Fu) == 0x08u || (insn & 0x3Fu) == 0x09u;
        case 0x01: {
            const uint32_t rt = (insn >> 16) & 0x1Fu;
            return rt <= 0x03u || (rt >= 0x10u && rt <= 0x13u);
        }
        case 0x02: case 0x03:
        case 0x04: case 0x05: case 0x06: case 0x07:
        case 0x14: case 0x15: case 0x16: case 0x17:
            return true;
        case 0x10: case 0x11: case 0x12:
            return ((insn >> 21) & 0x1Fu) == 0x08u;
        default:
            return false;
    }
}

inline bool is_block_terminating_non_branch(uint32_t insn) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    if (op == 0x00u) {
        const uint32_t fn = insn & 0x3Fu;
        if (fn == 0x0Cu || fn == 0x0Du) return true; // SYSCALL, BREAK
        if (fn >= 0x30u && fn <= 0x36u && fn != 0x35u) return true; // TGE/TLT/TEQ/TNE
    }
    if (op == 0x01u) {
        const uint32_t rt = (insn >> 16) & 0x1Fu;
        if (rt >= 0x08u && rt <= 0x0Eu) return true; // TGEI..TNEI
    }
    if (op == 0x10u) {
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rd = (insn >> 11) & 0x1Fu;
        const uint32_t fn = insn & 0x3Fu;
        if (rs == 0x04u && rd == 12u) return true; // MTC0 Status
        if (rs >= 0x10u && (fn == 0x18u || fn == 0x38u || fn == 0x39u)) return true; // ERET, EI, DI
    }
    if (op == 0x2Fu) { // CACHE: only I-cache ops (0x07 IXIN, 0x0B IHIN, 0x0C BFH) terminate a block
        const uint32_t rt = (insn >> 16) & 0x1Fu;
        return rt == 0x07u || rt == 0x0Bu || rt == 0x0Cu;
    }
    return false;
}

// Helper: returns true iff insn is a forward non-likely genuine conditional branch eligible for
// fall-through superblock merging (excludes backward loop edges, branch-likely, link, and always-taken idioms).
inline bool is_forward_cond_non_likely_branch(uint32_t insn) noexcept {
    const int32_t rel = static_cast<int32_t>(static_cast<int16_t>(insn & 0xFFFFu)) << 2;
    if (rel <= 0) return false;
    const uint32_t op = (insn >> 26) & 0x3Fu;
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    switch (op) {
        case 0x04: return rs != rt; // BEQ (exclude MIPS unconditional B: BEQ $r, $r)
        case 0x05: return true;     // BNE
        case 0x06: return rs != 0u; // BLEZ (exclude always-taken BLEZ $zero)
        case 0x07: return true;     // BGTZ
        case 0x01:                  // REGIMM: BLTZ / BGEZ only (exclude likely, link, BGEZ $zero)
            if (rt == 0x00u) return true;
            if (rt == 0x01u) return rs != 0u;
            return false;
        case 0x11:                  // BC1F / BC1T (non-likely)
        case 0x12:                  // BC2F / BC2T (non-likely)
            return rs == 0x08u && (rt == 0x00u || rt == 0x01u);
        default:
            return false;
    }
}

// Helper: returns true iff insn is a pure inline integer ALU/shift/immediate op guaranteed
// not to call C++, emit cold stubs, or clobber W6 (lets mid-branch delay slots skip stack spill!).
inline bool is_pure_int_alu_no_w6(uint32_t insn) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    if (op == 0x00u) {
        const uint32_t fn = insn & 0x3Fu;
        switch (fn) {
            case 0x00: case 0x02: case 0x03: case 0x04: case 0x06: case 0x07:
            case 0x0A: case 0x0B: case 0x14: case 0x16: case 0x17:
            case 0x20: case 0x21: case 0x22: case 0x23: case 0x24: case 0x25:
            case 0x26: case 0x27: case 0x2A: case 0x2B: case 0x2C: case 0x2D:
            case 0x2E: case 0x2F: case 0x38: case 0x3A: case 0x3B: case 0x3C:
            case 0x3E: case 0x3F:
                return true;
            default:
                return false;
        }
    }
    return (op >= 0x08u && op <= 0x0Fu) || op == 0x18u || op == 0x19u;
}

// Helper: collect non-zero GPR bitmasks (read_mask, write_mask) for a pure integer ALU insn
inline void pure_int_alu_gpr_masks(uint32_t insn, uint32_t& read_mask, uint32_t& write_mask) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    const uint32_t rd = (insn >> 11) & 0x1Fu;
    if (op == 0x00u) {
        if (rs != 0u) read_mask |= (1u << rs);
        if (rt != 0u) read_mask |= (1u << rt);
        if (rd != 0u) write_mask |= (1u << rd);
    } else {
        if (rs != 0u) read_mask |= (1u << rs);
        if (rt != 0u) write_mask |= (1u << rt);
    }
}

// Helper: returns true iff insn is an unconditional forward branch/jump (MIPS B, J, BLEZ/BGEZ $zero)
// eligible for zero-branch, zero-SideExit intra-page inlining.
inline bool is_forward_uncond_jump(uint32_t insn, uint32_t pc, uint32_t& out_target) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    const uint32_t rt = (insn >> 16) & 0x1Fu;
    if (op == 0x02u) { // J
        const uint32_t target = ((pc + 4u) & 0xF0000000u) | ((insn & 0x03FFFFFFu) << 2);
        if (target > pc + 4u) {
            out_target = target;
            return true;
        }
        return false;
    }
    const int32_t rel = static_cast<int32_t>(static_cast<int16_t>(insn & 0xFFFFu)) << 2;
    if (rel <= 0) return false;
    if ((op == 0x04u && rs == rt) ||            // BEQ $r, $r, +rel (MIPS B)
        (op == 0x06u && rs == 0u) ||            // BLEZ $zero, +rel
        (op == 0x01u && rt == 0x01u && rs == 0u)) { // BGEZ $zero, +rel
        out_target = pc + 4u + static_cast<uint32_t>(rel);
        return true;
    }
    return false;
}

// Helper: returns true iff insn writes to EE memory (used to guard inline jump delay-slot SMC).
inline bool is_store_insn(uint32_t insn) noexcept {
    const uint32_t op = (insn >> 26) & 0x3Fu;
    switch (op) {
        case 0x1F: // SQ
        case 0x28: case 0x29: case 0x2A: case 0x2B: // SB, SH, SWL, SW
        case 0x2C: case 0x2D: case 0x2E:            // SDL, SDR, SWR
        case 0x39: case 0x3E: case 0x3F:            // SWC1, SQC2, SD
            return true;
        default:
            return false;
    }
}

// Helper: returns true iff insn is an inline COP2 FMAC op updating VuState::{mac,status}
inline bool is_inline_cop2_fmac(uint32_t insn) noexcept {
    if (((insn >> 26) & 0x3Fu) != 0x12u) return false;
    const uint32_t rs = (insn >> 21) & 0x1Fu;
    if (rs < 0x10u) return false;
    const uint32_t fn = insn & 0x3Fu;
    if (fn < 0x30u) {
        return (fn <= 0x0Fu) ||
               (fn >= 0x18u && fn <= 0x1Cu) ||
               (fn == 0x1Eu) ||
               (fn >= 0x20u && fn <= 0x2Au) ||
               (fn >= 0x2Cu && fn <= 0x2Eu);
    }
    if (fn >= 0x3Cu) {
        const uint32_t fd = (insn >> 6) & 0x1Fu;
        const uint32_t sp2 = (fd << 2) | (fn & 3u);
        return (sp2 <= 0x0Fu) ||
               (sp2 >= 0x18u && sp2 <= 0x1Cu) ||
               (sp2 == 0x1Eu) ||
               (sp2 >= 0x20u && sp2 <= 0x2Au) ||
               (sp2 >= 0x2Cu && sp2 <= 0x2Eu);
    }
    return false;
}

// Helper: returns true if insn could observe/modify VU0 mac/status, call C++ fallback, or exit block.
// Strict whitelist: only instructions proven inline, non-exiting, and non-flag-observing return false.
inline bool is_cop2_fmac_barrier(uint32_t insn) noexcept {
    if (insn == 0u) return false; // NOP
    if (is_branch_insn(insn) || is_block_terminating_non_branch(insn)) return true;
    const uint32_t op = (insn >> 26) & 0x3Fu;
    switch (op) {
        case 0x00: { // SPECIAL (only inline non-fallback ops)
            const uint32_t fn = insn & 0x3Fu;
            switch (fn) {
                case 0x00: case 0x02: case 0x03: case 0x04: case 0x06: case 0x07:
                case 0x0A: case 0x0B: case 0x0F: case 0x10: case 0x11: case 0x12:
                case 0x13: case 0x14: case 0x16: case 0x17: case 0x18: case 0x19:
                case 0x1A: case 0x1B: case 0x20: case 0x21: case 0x22: case 0x23:
                case 0x24: case 0x25: case 0x26: case 0x27: case 0x28: case 0x29:
                case 0x2A: case 0x2B: case 0x2C: case 0x2D: case 0x2E: case 0x2F:
                case 0x38: case 0x3A: case 0x3B: case 0x3C: case 0x3E: case 0x3F:
                    return false;
                default:
                    return true;
            }
        }
        case 0x01: { // REGIMM (only inline MTSAB/MTSAH)
            const uint32_t rt = (insn >> 16) & 0x1Fu;
            return rt != 0x18u && rt != 0x19u;
        }
        case 0x08: case 0x09: case 0x0A: case 0x0B: // ADDI..SLTIU
        case 0x0C: case 0x0D: case 0x0E: case 0x0F: // ANDI..LUI
        case 0x18: case 0x19:                       // DADDI/DADDIU
        case 0x1A: case 0x1B:                       // LDL/LDR
        case 0x1E:                                  // LQ
        case 0x20: case 0x21: case 0x22: case 0x23: // LB/LH/LWL/LW
        case 0x24: case 0x25: case 0x26: case 0x27: // LBU/LHU/LWR/LWU
        case 0x31: case 0x33: case 0x36: case 0x37: // LWC1/PREF/LQC2/LD
            return false;
        case 0x2F: { // CACHE (only non-I-cache no-ops)
            const uint32_t rt = (insn >> 16) & 0x1Fu;
            return rt == 0x07u || rt == 0x0Bu || rt == 0x0Cu;
        }
        case 0x10: { // COP0 (only inline MFC0/MTC0 non-Status/non-Perf)
            const uint32_t rs = (insn >> 21) & 0x1Fu;
            const uint32_t rd = (insn >> 11) & 0x1Fu;
            if (rs == 0x00u && rd != 25u) return false;
            if (rs == 0x04u && rd != 25u && rd != 15u && rd != 12u) return false;
            return true;
        }
        case 0x11: { // COP1 (only inline non-fallback ops; V29 saved across DIV/MAX/etc.)
            const uint32_t fmt = (insn >> 21) & 0x1Fu;
            const uint32_t fn  = insn & 0x3Fu;
            if (fmt == 0x00u || fmt == 0x02u || fmt == 0x04u || fmt == 0x06u) return false;
            if (fmt == 0x14u && fn == 0x20u) return false;
            if (fmt == 0x10u) {
                switch (fn) {
                    case 0x00: case 0x01: case 0x02: case 0x03: case 0x04: case 0x05:
                    case 0x06: case 0x07: case 0x16: case 0x18: case 0x19: case 0x1A:
                    case 0x1C: case 0x1D: case 0x1E: case 0x1F: case 0x24: case 0x28:
                    case 0x29: case 0x30: case 0x32: case 0x34: case 0x36:
                        return false;
                    default:
                        return true;
                }
            }
            return true;
        }
        case 0x12: { // COP2 (only inline non-CFC2/CTC2/non-fallback ops)
            const uint32_t rs = (insn >> 21) & 0x1Fu;
            if (rs == 0x01u || rs == 0x05u) return false; // QMFC2 / QMTC2
            if (rs < 0x10u) return true;                  // CFC2 / CTC2 / unknown
            if (is_inline_cop2_fmac(insn)) return false;
            const uint32_t fn = insn & 0x3Fu;
            if (fn >= 0x30u && fn <= 0x35u && fn != 0x33u) return false; // VIADD..VIOR
            if (fn < 0x30u) {
                return !((fn >= 0x10u && fn <= 0x17u) || fn == 0x1Du || fn == 0x1Fu || fn == 0x2Bu || fn == 0x2Fu);
            }
            if (fn >= 0x3Cu) {
                const uint32_t fd = (insn >> 6) & 0x1Fu;
                const uint32_t sp2 = (fd << 2) | (fn & 3u);
                return !(sp2 == 0x1Du || sp2 == 0x2Fu || sp2 == 0x30u || sp2 == 0x31u || sp2 == 0x3Bu);
            }
            return true; // fallback COP2 (VDIV/VSQRT/VRSQRT/VCLIPw/VCALLMS/etc.)
        }
        case 0x1C: { // MMI (only inline NEON/ALU ops; fallback MMI ops are barriers!)
            const uint32_t sa = (insn >> 6) & 0x1Fu;
            const uint32_t fn = insn & 0x3Fu;
            switch (fn) {
                case 0x00: case 0x01: case 0x10: case 0x11: case 0x12: case 0x13:
                case 0x18: case 0x19: case 0x20: case 0x21:
                case 0x34: case 0x36: case 0x37: case 0x3C: case 0x3E: case 0x3F:
                    return false;
                case 0x08: // MMI0
                    return !((sa <= 0x0Au) || sa == 0x10u || sa == 0x11u || sa == 0x12u ||
                             sa == 0x14u || sa == 0x15u || sa == 0x16u ||
                             sa == 0x18u || sa == 0x19u || sa == 0x1Au);
                case 0x28: // MMI1
                    return !(sa == 0x02u || sa == 0x03u || sa == 0x06u || sa == 0x07u || sa == 0x0Au ||
                             sa == 0x10u || sa == 0x11u || sa == 0x12u ||
                             sa == 0x14u || sa == 0x15u || sa == 0x16u ||
                             sa == 0x18u || sa == 0x19u || sa == 0x1Au);
                case 0x09: // MMI2
                case 0x29: // MMI3
                    return !(sa == 0x08u || sa == 0x09u || sa == 0x0Eu || sa == 0x12u || sa == 0x13u);
                default:
                    return true;
            }
        }
        default:
            return true; // all stores and any unknown/fallback ops are barriers!
    }
}

// Static FPU helpers for rare complex ops (DIV.S, SQRT.S, RSQRT.S, MAX.S, MIN.S)
float jit_ps2_div_s(float a, float b) noexcept  { return ps2_div_f32(a, b); }
float jit_ps2_sqrt_s(float a) noexcept          { return ps2_sqrt_f32(a); }
float jit_ps2_rsqrt_s(float a, float b) noexcept{ return ps2_rsqrt_f32(a, b); }
uint32_t jit_ps2_max_s(uint32_t ua, uint32_t ub) noexcept {
    ua = ps2_clamp_u32(ua);
    ub = ps2_clamp_u32(ub);
    const int32_t ka = (ua & 0x80000000u) ? -static_cast<int32_t>(ua & 0x7FFFFFFFu) : static_cast<int32_t>(ua);
    const int32_t kb = (ub & 0x80000000u) ? -static_cast<int32_t>(ub & 0x7FFFFFFFu) : static_cast<int32_t>(ub);
    return (ka >= kb) ? ua : ub;
}
uint32_t jit_ps2_min_s(uint32_t ua, uint32_t ub) noexcept {
    ua = ps2_clamp_u32(ua);
    ub = ps2_clamp_u32(ub);
    const int32_t ka = (ua & 0x80000000u) ? -static_cast<int32_t>(ua & 0x7FFFFFFFu) : static_cast<int32_t>(ua);
    const int32_t kb = (ub & 0x80000000u) ? -static_cast<int32_t>(ub & 0x7FFFFFFFu) : static_cast<int32_t>(ub);
    return (ka <= kb) ? ua : ub;
}

// Cold-path C++ helpers for non-RAM / Scratchpad / mirror / SMC unaligned loads & stores
// (zero GprCache flush on hot path; 100% bit-identical to EeInterp!)
uint64_t jit_unaligned_load(Memory* mem, uint32_t va, uint64_t cur, uint32_t op) noexcept {
    if (!mem) return cur;
    switch (op) {
        case 0x1A: { // LDL
            const uint32_t off = va & 7u;
            const uint64_t mem64 = mem->read64(va & ~7u);
            const uint32_t shift = (7u - off) * 8u;
            const uint64_t mask = (shift == 0u) ? 0ULL : ((1ULL << shift) - 1ULL);
            return (cur & mask) | (mem64 << shift);
        }
        case 0x1B: { // LDR
            const uint32_t off = va & 7u;
            const uint64_t mem64 = mem->read64(va & ~7u);
            const uint32_t shift = off * 8u;
            const uint64_t mask = (shift == 0u) ? 0ULL : (~0ULL << (64u - shift));
            return (cur & mask) | (mem64 >> shift);
        }
        case 0x22: { // LWL
            const uint32_t off = va & 3u;
            const uint32_t mem32 = mem->read32(va & ~3u);
            const uint32_t cur32 = static_cast<uint32_t>(cur);
            uint32_t res = 0u;
            switch (off) {
                case 0: res = (cur32 & 0x00FFFFFFu) | (mem32 << 24); break;
                case 1: res = (cur32 & 0x0000FFFFu) | (mem32 << 16); break;
                case 2: res = (cur32 & 0x000000FFu) | (mem32 << 8);  break;
                case 3: res = mem32; break;
            }
            return static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(res)));
        }
        case 0x26: { // LWR
            const uint32_t off = va & 3u;
            const uint32_t mem32 = mem->read32(va & ~3u);
            if (off == 0u) {
                return static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(mem32)));
            }
            switch (off) {
                case 1: return (cur & 0xFFFFFFFFFF000000ULL) | static_cast<uint64_t>(mem32 >> 8);
                case 2: return (cur & 0xFFFFFFFFFFFF0000ULL) | static_cast<uint64_t>(mem32 >> 16);
                case 3: return (cur & 0xFFFFFFFFFFFFFF00ULL) | static_cast<uint64_t>(mem32 >> 24);
                default: return cur;
            }
        }
        default:
            return cur;
    }
}

void jit_unaligned_store(Memory* mem, uint32_t va, uint64_t val, uint32_t op) noexcept {
    if (!mem) return;
    switch (op) {
        case 0x2A: { // SWL
            const uint32_t aligned = va & ~3u;
            const uint32_t off = va & 3u;
            const uint32_t cur = mem->read32(aligned);
            const uint32_t v = static_cast<uint32_t>(val);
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
        case 0x2E: { // SWR
            const uint32_t aligned = va & ~3u;
            const uint32_t off = va & 3u;
            const uint32_t cur = mem->read32(aligned);
            const uint32_t v = static_cast<uint32_t>(val);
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
        case 0x2C: { // SDL
            const uint32_t aligned = va & ~7u;
            const uint32_t off = va & 7u;
            const uint64_t cur = mem->read64(aligned);
            const uint32_t shift = (7u - off) * 8u;
            const uint64_t mask = (off == 7u) ? 0ULL : (~0ULL << ((off + 1u) * 8u));
            mem->write64(aligned, (cur & mask) | (val >> shift));
            return;
        }
        case 0x2D: { // SDR
            const uint32_t aligned = va & ~7u;
            const uint32_t off = va & 7u;
            const uint64_t cur = mem->read64(aligned);
            const uint32_t shift = off * 8u;
            const uint64_t mask = (off == 0u) ? 0ULL : ((1ULL << shift) - 1ULL);
            mem->write64(aligned, (cur & mask) | (val << shift));
            return;
        }
        default:
            return;
    }
}

using JitEntryFn = uint32_t (*)(EeState* s, void* first_block,
                                const uint32_t* flat_dispatch, uint8_t* page_has_jit);

} // namespace

// ============================================================================
// EeJit::Impl
// ============================================================================

struct EeJit::Impl {
    uint8_t*  code_buf      = nullptr;
    size_t    code_cap      = 0u;
    uint32_t* code_cur      = nullptr;
    uint32_t* code_end      = nullptr;

    JitEntryFn entry_fn               = nullptr;
    uint32_t*  exit_trampoline        = nullptr;
    uint32_t*  indirect_dispatch_stub = nullptr;
    uint32_t*  ensure_host_rn_stub    = nullptr;

    // Shared zero-spill ARM64 NEON leaf stubs for inline VU0 COP2 macro execution
    uint32_t*  vu0_sanitize_v0_stub          = nullptr;
    uint32_t*  vu0_sanitize_v1_stub          = nullptr;
    uint32_t*  vu0_clamp_sticky_stub         = nullptr;
    uint32_t*  vu0_finish_fmac_stub          = nullptr;
    uint32_t*  vu0_finish_fmac_sticky_stub   = nullptr;
    uint32_t*  vu0_max_stub                  = nullptr;
    uint32_t*  vu0_min_stub                  = nullptr;
    uint32_t*  vu0_const_abs_mask            = nullptr;

    uint32_t* flat_dispatch = nullptr; // 32 MiB demand-zero mmap (code_off from code_buf, 0 = miss/hook/idle)
    std::unordered_map<uint32_t, CompiledBlock> blocks;
    std::array<std::vector<uint32_t>, EE_CODE_PAGES> page_blocks;
    std::array<std::vector<LinkSite>, EE_CODE_PAGES> incoming_links;
    std::unordered_map<uint32_t, std::vector<LinkSite>> pending_links;

    static constexpr uint32_t kIndCacheSlots   = 3072u; // Slot 0 = indirect_dispatch_stub; 1..3071 = per-site JR/JALR
    static constexpr uint32_t kIndCacheByteOff = EE_CODE_PAGES;
    static constexpr uint64_t kIndCacheEmpty   = 0x00000000FFFFFFFFULL; // Unaligned & >32 MiB: impossible after tst 0xFE000003
    struct alignas(64) DispatchTables {
        uint8_t  page_has_jit[EE_CODE_PAGES] = {};
        uint64_t ind_cache[kIndCacheSlots]   = {}; // low32 = cached_pc, high32 = code_off from code_buf
    };
    static_assert(offsetof(DispatchTables, ind_cache) == kIndCacheByteOff,
                  "ind_cache must immediately follow page_has_jit");
    static_assert(kIndCacheByteOff + (kIndCacheSlots - 1u) * 8u <= 32760u,
                  "ind_cache must be addressable by single ldr_x/str_x from REG_HASJIT");

    DispatchTables       tables{};
    uint32_t             next_ind_slot                  = 1u;
    alignas(64) uint32_t synced_page_gen[EE_CODE_PAGES] = {};
    uint64_t             synced_global_gen              = 0u;
    uint32_t             run_depth                      = 0u;
    uint32_t             idle_spin_pc                   = 0u;

    void clear_ind_cache(uint32_t count = kIndCacheSlots) noexcept {
        const uint32_t n = std::min<uint32_t>(count, kIndCacheSlots);
        for (uint32_t i = 0u; i < n; ++i) {
            tables.ind_cache[i] = kIndCacheEmpty;
        }
    }

    bool emit_shared_trampolines() {
        JitWriteGuard wg;
        code_cur = reinterpret_cast<uint32_t*>(code_buf);
        code_end = reinterpret_cast<uint32_t*>(code_buf + code_cap);
        Arm64Emitter a(code_cur, code_end);

        // 0. 16-byte aligned NEON constant pool at offset 0 of the JIT buffer
        auto emit_const_q = [&](uint32_t w0, uint32_t w1, uint32_t w2, uint32_t w3) -> uint32_t* {
            while ((reinterpret_cast<uintptr_t>(a.cursor()) & 15u) != 0u) a.nop();
            uint32_t* p = a.cursor();
            a.emit(w0); a.emit(w1); a.emit(w2); a.emit(w3);
            return p;
        };
        uint32_t* c_exp_mask  = emit_const_q(0x7F800000u, 0x7F800000u, 0x7F800000u, 0x7F800000u);
        uint32_t* c_sign_mask = emit_const_q(0x80000000u, 0x80000000u, 0x80000000u, 0x80000000u);
        uint32_t* c_fmax      = emit_const_q(0x7F7FFFFFu, 0x7F7FFFFFu, 0x7F7FFFFFu, 0x7F7FFFFFu);
        uint32_t* c_abs_mask  = emit_const_q(0x7FFFFFFFu, 0x7FFFFFFFu, 0x7FFFFFFFu, 0x7FFFFFFFu);
        uint32_t* c_frac_mask = emit_const_q(0x007FFFFFu, 0x007FFFFFu, 0x007FFFFFu, 0x007FFFFFu);
        uint32_t* c_mac_w     = emit_const_q(0x00000008u, 0x00000004u, 0x00000002u, 0x00000001u);
        uint32_t* c_sticky_z  = emit_const_q(0x00000001u, 0x00000001u, 0x00000001u, 0x00000001u);
        uint32_t* c_sticky_s  = emit_const_q(0x00000002u, 0x00000002u, 0x00000002u, 0x00000002u);
        uint32_t* c_sticky_u  = emit_const_q(0x00000004u, 0x00000004u, 0x00000004u, 0x00000004u);
        uint32_t* c_sticky_o  = emit_const_q(0x00000008u, 0x00000008u, 0x00000008u, 0x00000008u);
        uint32_t* c_dest_masks = nullptr;
        for (uint32_t d = 0u; d < 16u; ++d) {
            uint32_t* p = emit_const_q((d & 8u) ? 0xFFFFFFFFu : 0u,
                                       (d & 4u) ? 0xFFFFFFFFu : 0u,
                                       (d & 2u) ? 0xFFFFFFFFu : 0u,
                                       (d & 1u) ? 0xFFFFFFFFu : 0u);
            if (d == 0u) c_dest_masks = p;
        }
        vu0_const_abs_mask    = c_abs_mask;

        // 1. entry_trampoline(X0=EeState*, X1=first_block, X2=flat_dispatch, X3=page_has_jit)
        //    Frame (224 B): [0..63] scratch locals, [64..159] X19..X30, [160..223] D8..D15 (for FprCache!)
        entry_fn = reinterpret_cast<JitEntryFn>(a.cursor());
        a.sub_x_imm(SP, SP, 224u);
        a.stp_x(19u, 20u, SP, 64);
        a.stp_x(21u, 22u, SP, 80);
        a.stp_x(23u, 24u, SP, 96);
        a.stp_x(25u, 26u, SP, 112);
        a.stp_x(27u, 28u, SP, 128);
        a.stp_x(29u, 30u, SP, 144);
        a.stp_d(8u,  9u,  SP, 160);
        a.stp_d(10u, 11u, SP, 176);
        a.stp_d(12u, 13u, SP, 192);
        a.stp_d(14u, 15u, SP, 208);

        a.mov_x(REG_STATE,    0u);
        a.mov_x(REG_DISPATCH, 2u);
        a.mov_x(REG_HASJIT,   3u);

        // Save host FPCR & snapshot global_code_gen once on JIT entry (mid-chain DMA/SMC check for A2!)
        a.mrs_fpcr(4u);
        a.str_x(4u,  SP, STACK_OFF_FPCR);
        a.str_w(XZR, SP, STACK_OFF_FPCR_MODE);
        a.ldr_x(4u,  REG_STATE, offsetof(EeState, global_code_gen_ptr));
        a.ldr_x(4u,  4u, 0u);
        a.str_x(4u,  SP, STACK_OFF_GLOBALGEN);

        // Pin JIT arena base in REG_CODEBUF (entry_fn is <2 KiB from code_buf -> 1-insn ADR!)
        a.adr(REG_CODEBUF, code_buf);

        a.ldr_x(REG_RAM,     REG_STATE, offsetof(EeState, ram_ptr));
        a.ldr_x(REG_BUDGET,  REG_STATE, offsetof(EeState, cycles_remaining));
        a.ldr_x(REG_SPR,     REG_STATE, offsetof(EeState, spr_ptr));
        a.ldr_x(REG_VU0,     REG_STATE, offsetof(EeState, vu0_ptr));
        a.ldr_x(REG_CYCLE,   REG_STATE, offsetof(EeState, cycle));
        a.ldr_x(REG_INSNS,   REG_STATE, offsetof(EeState, insn_count));
        a.br(1u);

        // 2. exit_trampoline (expects next guest PC in W0)
        exit_trampoline = a.cursor();
        // Restore host FPCR if lazy VU0 RZ mode was active
        a.ldr_w(1u, SP, STACK_OFF_FPCR_MODE);
        uint32_t* br_fpcr_ok = a.cbz_w(1u);
        a.ldr_x(1u, SP, STACK_OFF_FPCR);
        a.msr_fpcr(1u);
        Arm64Emitter::patch_cbz_cbnz(br_fpcr_ok, a.cursor());

        a.str_w(0u,          REG_STATE, offsetof(EeState, pc));
        a.str_x(REG_BUDGET,  REG_STATE, offsetof(EeState, cycles_remaining));
        a.str_x(REG_CYCLE,   REG_STATE, offsetof(EeState, cycle));
        a.str_x(REG_INSNS,   REG_STATE, offsetof(EeState, insn_count));

        a.ldp_d(14u, 15u, SP, 208);
        a.ldp_d(12u, 13u, SP, 192);
        a.ldp_d(10u, 11u, SP, 176);
        a.ldp_d(8u,  9u,  SP, 160);
        a.ldp_x(29u, 30u, SP, 144);
        a.ldp_x(27u, 28u, SP, 128);
        a.ldp_x(25u, 26u, SP, 112);
        a.ldp_x(23u, 24u, SP, 96);
        a.ldp_x(21u, 22u, SP, 80);
        a.ldp_x(19u, 20u, SP, 64);
        a.add_x_imm(SP, SP, 224u);
        a.ret();

        // 3. indirect_dispatch_stub (expects next guest PC in W0, upper 32 bits clear)
        //    Uses L1-resident 1-entry inline target cache at REG_HASJIT + kIndCacheByteOff (slot 0).
        indirect_dispatch_stub = a.cursor();
        a.cmp_x_imm(REG_BUDGET, 0u);
        a.b_cond(COND_LE, exit_trampoline);
        a.ldr_w(1u, REG_STATE, offsetof(EeState, in_delay_slot));
        a.ldr_w(2u, REG_STATE, offsetof(EeState, async_exit_requested));
        a.orr_w(1u, 1u, 2u);
        a.cbnz_w(1u, exit_trampoline);
        a.tst_w_imm(0u, 0xFE000003u, 1u);
        a.b_cond(COND_NE, exit_trampoline);
        a.ldr_x(1u, REG_STATE, offsetof(EeState, global_code_gen_ptr));
        a.ldr_x(1u, 1u, 0u);
        a.ldr_x(2u, SP, STACK_OFF_GLOBALGEN);
        a.cmp_x(1u, 2u);
        a.b_cond(COND_NE, exit_trampoline);
        // 1-entry inline cache hit avoids 32 MiB flat_dispatch D-cache/TLB probe
        a.ldr_x(3u, REG_HASJIT, kIndCacheByteOff);
        a.cmp_w(0u, 3u);
        uint32_t* br_stub_ic_miss = a.b_cond(COND_NE);
        a.add_x_lsr(4u, REG_CODEBUF, 3u, 32u);
        a.br(4u);
        Arm64Emitter::patch_b_cond(br_stub_ic_miss, a.cursor());
        a.mov_w(0u, 0u); // guarantee zero-extension of W0 into X0
        a.ldr_w_reg(4u, REG_DISPATCH, 0u, false); // W4 = flat_dispatch[pc >> 2] (zero-extended into X4!)
        a.cbz_w(4u, exit_trampoline);
        a.orr_x(3u, 0u, 4u, 32u);
        a.str_x(3u, REG_HASJIT, kIndCacheByteOff);
        a.add_x(4u, REG_CODEBUF, 4u);
        a.br(4u);

        // 3b. ensure_host_rn_stub (zero-spill leaf helper: restores host RN FPCR if VU0 RZ active, uses X3 only)
        ensure_host_rn_stub = a.cursor();
        a.ldr_w(3u, SP, STACK_OFF_FPCR_MODE);
        uint32_t* rn_stub_ok = a.cbz_w(3u);
        a.ldr_x(3u, SP, STACK_OFF_FPCR);
        a.msr_fpcr(3u);
        a.str_w(XZR, SP, STACK_OFF_FPCR_MODE);
        Arm64Emitter::patch_cbz_cbnz(rn_stub_ok, a.cursor());
        a.ret();

        // 4. vu0_sanitize_v0_stub / vu0_sanitize_v1_stub (zero-spill, exact 4-lane vu_sanitize_in!)
        auto emit_sanitize_stub = [&](uint32_t vreg) -> uint32_t* {
            uint32_t* start = a.cursor();
            a.ldr_q_pc(4u, c_exp_mask);
            a.ldr_q_pc(5u, c_sign_mask);
            a.and_16b(3u, vreg, 4u);            // V3 = exp
            a.and_16b(2u, vreg, 5u);            // V2 = sign
            a.cmeq_4s_zero(6u, 3u);             // V6 = (exp == 0)
            a.bsl_16b(6u, 2u, vreg);            // V6 = (exp == 0) ? sign : vreg
            a.cmeq_v(2u, 7u, 3u, 4u);           // V7 = (exp == 0x7F800000)
            a.ldr_q_pc(4u, c_fmax);
            a.orr_16b(4u, 2u, 4u);              // V4 = sign | 0x7F7FFFFF
            a.bsl_16b(7u, 4u, 6u);              // V7 = (exp == 255) ? +-FMAX : V6
            a.orr_16b(vreg, 7u, 7u);            // vreg = sanitized
            a.ret();
            return start;
        };
        vu0_sanitize_v0_stub = emit_sanitize_stub(0u);
        vu0_sanitize_v1_stub = emit_sanitize_stub(1u);

        // 5a. vu0_clamp_sticky_stub (V0=raw 4-lane float, W0=dest*16, V29=running sticky mask)
        //     Clamps V0 in-place and ORs active-lane {O<<3|U<<2|S<<1|Z} into V29.
        //     ZERO ADDV.4S, ZERO FP->INT transfer, ZERO VuState flag stores!
        vu0_clamp_sticky_stub = a.cursor();
        a.ldr_q_pc(4u, c_exp_mask);
        a.ldr_q_pc(5u, c_sign_mask);
        a.and_16b(3u, 0u, 4u);                  // V3 = exp
        a.and_16b(2u, 0u, 5u);                  // V2 = sign
        a.cmeq_4s_zero(16u, 3u);                // V16 = Z_mask
        a.cmeq_v(2u, 17u, 3u, 4u);              // V17 = O_mask
        a.cmlt_4s_zero(18u, 0u);                // V18 = S_mask
        a.ldr_q_pc(6u, c_frac_mask);
        a.and_16b(7u, 0u, 6u);
        a.cmeq_4s_zero(7u, 7u);
        a.mvn_16b(7u, 7u);
        a.and_16b(19u, 7u, 16u);                // V19 = U_mask
        // Clamp V0 -> V0
        a.orr_16b(6u, 16u, 16u);
        a.bsl_16b(6u, 2u, 0u);                  // V6 = (exp == 0) ? sign : V0
        a.ldr_q_pc(7u, c_fmax);
        a.orr_16b(7u, 2u, 7u);                  // V7 = sign | 0x7F7FFFFF
        a.orr_16b(0u, 17u, 17u);
        a.bsl_16b(0u, 7u, 6u);                  // V0 = clamped 4-lane PS2 float!
        // Accumulate active-lane sticky flags into V29 (independent loads -> parallel issue)
        a.ldr_q_pc(1u, c_sticky_z);
        a.ldr_q_pc(2u, c_sticky_s);
        a.ldr_q_pc(3u, c_sticky_u);
        a.ldr_q_pc(4u, c_sticky_o);
        a.and_16b(16u, 16u, 1u);
        a.and_16b(18u, 18u, 2u);
        a.and_16b(19u, 19u, 3u);
        a.and_16b(17u, 17u, 4u);
        a.orr_16b(16u, 16u, 18u);
        a.orr_16b(19u, 19u, 17u);
        a.orr_16b(16u, 16u, 19u);
        a.adr(4u, c_dest_masks);
        a.ldr_q_reg(1u, 4u, 0u);                // V1 = c_dest_masks[dest]
        a.and_16b(16u, 16u, 1u);
        a.orr_16b(29u, 29u, 16u);
        a.ret();

        // 5b. vu0_finish_fmac_sticky_stub / vu0_finish_fmac_stub
        //     (V0=raw 4-lane float, W0=dest_mask*0x1111, X25=VuState*, optional V29 sticky)
        //     Clamps V0 in-place and updates mac, status (incl. sticky), mac_pipe[4], status_pipe[4].
        //     Zero GPR/FPR/VF cache spills (uses only V0..V7, V16..V19, W0..W4).
        vu0_finish_fmac_sticky_stub = a.cursor();
        a.ext_16b(1u, 29u, 29u, 8u);
        a.orr_16b(1u, 29u, 1u);
        a.ext_16b(2u, 1u, 1u, 4u);
        a.orr_16b(1u, 1u, 2u);
        a.fmov_w_s(4u, 1u);                     // W4 = deferred sticky {O<<3|U<<2|S<<1|Z}
        uint32_t* br_fmac_common = a.b();

        vu0_finish_fmac_stub = a.cursor();
        a.movz_w(4u, 0u);
        Arm64Emitter::patch_b(br_fmac_common, a.cursor());

        a.ldr_q_pc(4u, c_exp_mask);
        a.ldr_q_pc(5u, c_sign_mask);
        a.and_16b(3u, 0u, 4u);                  // V3 = exp
        a.and_16b(2u, 0u, 5u);                  // V2 = sign
        a.cmeq_4s_zero(16u, 3u);                // V16 = Z_mask (exp == 0)
        a.cmeq_v(2u, 17u, 3u, 4u);              // V17 = O_mask (exp == 255)
        a.cmlt_4s_zero(18u, 0u);                // V18 = S_mask (bit31 == 1)
        a.ldr_q_pc(6u, c_frac_mask);
        a.and_16b(7u, 0u, 6u);                  // V7 = frac
        a.cmeq_4s_zero(7u, 7u);                 // V7 = (frac == 0)
        a.mvn_16b(7u, 7u);                      // V7 = (frac != 0)
        a.and_16b(19u, 7u, 16u);                // V19 = U_mask (exp == 0 && frac != 0)
        // Clamp V0 -> V0
        a.orr_16b(6u, 16u, 16u);
        a.bsl_16b(6u, 2u, 0u);                  // V6 = (exp == 0) ? sign : V0
        a.ldr_q_pc(7u, c_fmax);
        a.orr_16b(7u, 2u, 7u);                  // V7 = sign | 0x7F7FFFFF
        a.orr_16b(0u, 17u, 17u);
        a.bsl_16b(0u, 7u, 6u);                  // V0 = clamped 4-lane PS2 float!
        // Pack 16-bit MAC = Z[3:0] | S[7:4] | U[11:8] | O[15:12] with single ADDV
        a.ldr_q_pc(1u, c_mac_w);                // V1 = {8, 4, 2, 1}
        a.and_16b(16u, 16u, 1u);                // Z
        a.and_16b(18u, 18u, 1u);
        a.shl_v_imm(32u + 4u, 18u, 18u);
        a.orr_16b(16u, 16u, 18u);               // | (S << 4)
        a.and_16b(19u, 19u, 1u);
        a.shl_v_imm(32u + 8u, 19u, 19u);
        a.orr_16b(16u, 16u, 19u);               // | (U << 8)
        a.and_16b(17u, 17u, 1u);
        a.shl_v_imm(32u + 12u, 17u, 17u);
        a.orr_16b(16u, 16u, 17u);               // | (O << 12)
        a.addv_4s(16u, 16u);
        a.fmov_w_s(1u, 16u);
        a.and_w(1u, 1u, 0u);                    // W1 = new_mac (active lanes only)
        // Compute status_from_mac(prev_status, new_mac) in W3 (folding W4 deferred sticky!)
        a.tst_w_imm(1u, 0x000Fu, 2u);
        a.cset_w(2u, COND_NE);                  // Z (bit 0)
        a.tst_w_imm(1u, 0x00F0u, 3u);
        a.cset_w(3u, COND_NE);
        a.orr_w_lsl(2u, 2u, 3u, 1u);            // S (bit 1)
        a.tst_w_imm(1u, 0x0F00u, 3u);
        a.cset_w(3u, COND_NE);
        a.orr_w_lsl(2u, 2u, 3u, 2u);            // U (bit 2)
        a.tst_w_imm(1u, 0xF000u, 3u);
        a.cset_w(3u, COND_NE);
        a.orr_w_lsl(2u, 2u, 3u, 3u);            // O (bit 3)
        a.ldr_w(3u, REG_VU0, offsetof(VuState, status));
        a.and_w_imm(3u, 3u, 0xFF0u, 2u);        // keep sticky [11:6] + I/D [5:4]
        a.orr_w(3u, 3u, 2u);                    // current Z/S/U/O [3:0]
        a.orr_w(2u, 2u, 4u);                    // merge deferred sticky from elided FMACs!
        a.orr_w_lsl(3u, 3u, 2u, 6u);            // sticky ZS/SS/US/OS [9:6]
        a.and_w_imm(3u, 3u, 0xFFFu, 2u);
        a.str_w(1u, REG_VU0, offsetof(VuState, mac));
        a.str_w(3u, REG_VU0, offsetof(VuState, status));
        a.dup_4s_w(16u, 1u);
        a.add_x_imm(4u, REG_VU0, offsetof(VuState, mac_pipe));
        a.str_q(16u, 4u, 0u);
        a.dup_4s_w(16u, 3u);
        a.add_x_imm(4u, REG_VU0, offsetof(VuState, status_pipe));
        a.str_q(16u, 4u, 0u);
        a.ret();

        // 6. vu0_max_stub / vu0_min_stub (exact PS2 VU sign-magnitude 4-lane compare, zero spills)
        auto emit_minmax_stub = [&](bool is_max) -> uint32_t* {
            uint32_t* start = a.cursor();
            a.ldr_q_pc(4u, c_abs_mask);
            a.sshr_v_imm(64u - 31u, 2u, 0u);    // V2 = (int32)V0 >> 31
            a.and_16b(2u, 2u, 4u);              // mask & 0x7FFFFFFF
            a.eor_16b(2u, 0u, 2u);              // ordA
            a.sshr_v_imm(64u - 31u, 3u, 1u);    // V3 = (int32)V1 >> 31
            a.and_16b(3u, 3u, 4u);
            a.eor_16b(3u, 1u, 3u);              // ordB
            if (is_max) a.cmge_4s(5u, 2u, 3u);  // ordA >= ordB
            else        a.cmge_4s(5u, 3u, 2u);  // ordB >= ordA (ordA <= ordB)
            a.bsl_16b(5u, 0u, 1u);
            a.orr_16b(0u, 5u, 5u);
            a.ret();
            return start;
        };
        vu0_max_stub = emit_minmax_stub(true);
        vu0_min_stub = emit_minmax_stub(false);

        if (a.overflow()) return false;
        const size_t bytes = static_cast<size_t>(reinterpret_cast<uint8_t*>(a.cursor()) - code_buf);
        code_cur = a.cursor();
        flush_icache(code_buf, bytes);
        return true;
    }

    bool reset_cache(Memory* mem) {
        if (flat_dispatch) {
            // Only zero populated slots so untouched 32 MiB VM pages remain demand-zero!
            for (const auto& kv : blocks) {
                if (kv.first < EE_RAM_SIZE) {
                    flat_dispatch[kv.first >> 2] = 0u;
                }
            }
        }
        blocks.clear();
        pending_links.clear();
        for (size_t i = 0; i < EE_CODE_PAGES; ++i) {
            page_blocks[i].clear();
            incoming_links[i].clear();
            tables.page_has_jit[i] = 0u;
        }
        clear_ind_cache();
        next_ind_slot = 1u;
        if (mem) {
            mem->clear_all_jit_marks();
            std::memcpy(synced_page_gen, mem->code_page_gen(), sizeof(synced_page_gen));
            synced_global_gen = mem->global_code_gen();
        }
        return emit_shared_trampolines();
    }

    bool is_link_source_alive(const LinkSite& ls) const noexcept {
        auto it = blocks.find(ls.source_pc);
        return it != blocks.end() && it->second.code_start == ls.source_code_start;
    }

    void register_incoming_link(const CompiledBlock& target, const LinkSite& ls) {
        incoming_links[target.page0].push_back(ls);
        if (target.page1 != target.page0) {
            incoming_links[target.page1].push_back(ls);
        }
    }

    void invalidate_page_internal(uint32_t page, Memory* mem) {
        if (page >= EE_CODE_PAGES) return;
        if (mem) {
            synced_page_gen[page] = mem->code_page_gen()[page];
        }
        if (page_blocks[page].empty() && incoming_links[page].empty()) {
            tables.page_has_jit[page] = 0u;
            return;
        }

        // First remove all blocks touching this page so same-page / cross-page source blocks
        // are recognized as dead before unlinking incoming jumps.
        auto pcs = std::move(page_blocks[page]);
        page_blocks[page].clear();
        for (uint32_t pc : pcs) {
            auto it = blocks.find(pc);
            if (it != blocks.end() && (it->second.page0 == page || it->second.page1 == page)) {
                if (flat_dispatch && pc < EE_RAM_SIZE) {
                    flat_dispatch[pc >> 2] = 0u;
                }
                blocks.erase(it);
            }
        }

        // Unlink all live incoming static jumps still pointing at blocks removed from this page
        if (!incoming_links[page].empty()) {
            auto links = std::move(incoming_links[page]);
            incoming_links[page].clear();
            JitWriteGuard wg;
            for (const LinkSite& ls : links) {
                if (!is_link_source_alive(ls)) continue;
                if (ls.target_code_start != nullptr) {
                    const int64_t diff = ls.target_code_start - ls.patch_addr;
                    const uint32_t expected_b =
                        0x14000000u | (static_cast<uint32_t>(diff) & 0x03FFFFFFu);
                    if (*ls.patch_addr != expected_b) continue;
                }
                Arm64Emitter::patch_b(ls.patch_addr, ls.unlinked_stub);
                flush_icache(ls.patch_addr, 4u);
                LinkSite pending = ls;
                pending.target_code_start = nullptr;
                pending_links[pending.target_pc].push_back(pending);
            }
        }

        tables.page_has_jit[page] = 0u;
        clear_ind_cache(next_ind_slot);
    }

    void sync_dirty_pages(Memory* mem) {
        if (!mem) return;
        const uint64_t g = mem->global_code_gen();
        if (g == synced_global_gen) return;
        const uint32_t* live = mem->code_page_gen();
        for (uint32_t p = 0; p < EE_CODE_PAGES; ++p) {
            if (live[p] != synced_page_gen[p]) {
                invalidate_page_internal(p, mem);
                synced_page_gen[p] = live[p];
            }
        }
        synced_global_gen = g;
    }

    struct BlockCompiler;
};

// ============================================================================
// Block Compiler
// ============================================================================

namespace {

// Save/restore live X9..X15 GPR slots and live caller-saved V20..V29 VU0 slots around C++ calls.
// Returns total stack bytes pushed (always a multiple of 32 for 16-byte SP alignment).
uint32_t emit_save_live_regs(Arm64Emitter& a, uint32_t gpr_mask, uint16_t vu0_mask = 0u) noexcept {
    const uint32_t gpr_bytes = (gpr_mask != 0u) ? 64u : 0u;
    uint32_t pair_mask = 0u;
    for (uint32_t p = 0u; p < 5u; ++p) {
        if ((vu0_mask & (3u << (p * 2u))) != 0u) pair_mask |= (1u << p);
    }
    const uint32_t vu0_bytes = static_cast<uint32_t>(__builtin_popcount(pair_mask)) * 32u;
    const uint32_t total = gpr_bytes + vu0_bytes;
    if (total == 0u) return 0u;
    a.sub_x_imm(SP, SP, total);
    if (gpr_mask != 0u) {
        a.stp_x(9u,  10u, SP, 0);
        a.stp_x(11u, 12u, SP, 16);
        a.stp_x(13u, 14u, SP, 32);
        a.str_x(15u, SP, 48u);
    }
    int32_t off = static_cast<int32_t>(gpr_bytes);
    for (uint32_t p = 0u; p < 5u; ++p) {
        if (pair_mask & (1u << p)) {
            a.stp_q(20u + p * 2u, 21u + p * 2u, SP, off);
            off += 32;
        }
    }
    return total;
}

void emit_restore_live_regs(Arm64Emitter& a, uint32_t gpr_mask, uint16_t vu0_mask = 0u) noexcept {
    const uint32_t gpr_bytes = (gpr_mask != 0u) ? 64u : 0u;
    uint32_t pair_mask = 0u;
    for (uint32_t p = 0u; p < 5u; ++p) {
        if ((vu0_mask & (3u << (p * 2u))) != 0u) pair_mask |= (1u << p);
    }
    const uint32_t vu0_bytes = static_cast<uint32_t>(__builtin_popcount(pair_mask)) * 32u;
    const uint32_t total = gpr_bytes + vu0_bytes;
    if (total == 0u) return;
    int32_t off = static_cast<int32_t>(gpr_bytes);
    for (uint32_t p = 0u; p < 5u; ++p) {
        if (pair_mask & (1u << p)) {
            a.ldp_q(20u + p * 2u, 21u + p * 2u, SP, off);
            off += 32;
        }
    }
    if (gpr_mask != 0u) {
        a.ldp_x(9u,  10u, SP, 0);
        a.ldp_x(11u, 12u, SP, 16);
        a.ldp_x(13u, 14u, SP, 32);
        a.ldr_x(15u, SP, 48u);
    }
    a.add_x_imm(SP, SP, total);
}

} // namespace

struct EeJit::Impl::BlockCompiler {
    Machine&       machine;
    EeJit::Impl&   impl;
    Arm64Emitter&  a;
    GprCache       gpr;
    FprCache       fpr;
    Vu0VfCache     vu0;
    std::vector<ColdStub> cold;
    std::vector<LinkSite> new_links;
    uint32_t       cycles = 0u;
    uint32_t       insns  = 0u;
    bool           in_delay_slot     = false;
    bool           block_known_rz    = false;
    bool           block_known_rn    = false;
    bool           q_delay_flushed   = false;
    uint32_t       vf_sanitized_mask = 1u; // VF0=(0,0,0,1) is always sanitized
    bool           acc_sanitized     = false;
    bool           vu0_sticky_active = false;
    uint32_t       fpr_clamped_mask  = 0u;
    bool           fpu_acc_clamped   = false;
    uint8_t        fpr_uses[33]      = {};

    BlockCompiler(Machine& m, EeJit::Impl& im, Arm64Emitter& em) noexcept
        : machine(m), impl(im), a(em), gpr(em), fpr(em), vu0(em) {}

    void flush_all_caches(bool clear_slots) noexcept {
        gpr.flush_all(clear_slots);
        fpr.flush_all(clear_slots);
        vu0.flush_all(clear_slots);
    }

    void snapshot_all_dirty(ColdStub& cs) noexcept {
        cs.dirty_count     = gpr.fill_dirty_snapshot(cs.dirty_snapshot);
        cs.fpr_dirty_count = fpr.fill_dirty_snapshot(cs.fpr_dirty_snapshot);
        cs.vu0_dirty_count = vu0.fill_dirty_snapshot(cs.vu0_dirty_snapshot, cs.vu0_acc_dirty);
    }

    // Lazy cross-block switch to ARM64 Round-Toward-Zero (FPCR.RMode=0b11).
    // Zero MSR FPCR flushes when chained blocks stay in VU0 COP2 mode!
    void ensure_vu0_rz() noexcept {
        if (!block_known_rz) {
            a.ldr_w(0u, SP, STACK_OFF_FPCR_MODE);
            uint32_t* already = a.cbnz_w(0u);
            a.ldr_x(0u, SP, STACK_OFF_FPCR);
            a.orr_x_imm(0u, 0u, 3ULL << 22, 1u);
            a.msr_fpcr(0u);
            a.movz_w(0u, 1u);
            a.str_w(0u, SP, STACK_OFF_FPCR_MODE);
            Arm64Emitter::patch_cbz_cbnz(already, a.cursor());
            block_known_rz = true;
            block_known_rn = false;
        }
        if (!q_delay_flushed) {
            uint32_t* skip_null = a.cbz_x(REG_VU0);
            emit_vu0_flush_q_delay();
            Arm64Emitter::patch_cbz_cbnz(skip_null, a.cursor());
            q_delay_flushed = true;
        }
    }

    // Lazy restore to host RN FPCR before COP1 or C++ calls (preserves X0..X2, uses X3 only)
    void ensure_host_rn() noexcept {
        if (!block_known_rn) {
            a.ldr_w(3u, SP, STACK_OFF_FPCR_MODE);
            uint32_t* already = a.cbz_w(3u);
            a.ldr_x(3u, SP, STACK_OFF_FPCR);
            a.msr_fpcr(3u);
            a.str_w(XZR, SP, STACK_OFF_FPCR_MODE);
            Arm64Emitter::patch_cbz_cbnz(already, a.cursor());
            block_known_rn = true;
            block_known_rz = false;
        }
    }

    void reset_vu0_tracking_on_call() noexcept {
        vf_sanitized_mask = 1u;
        acc_sanitized     = false;
        q_delay_flushed   = false;
        vu0_sticky_active = false;
    }

    // Flush cycle/insn/budget to EeState before a C++ callback that inspects EeState
    void sync_counters_to_state(uint32_t add_cycles, uint32_t add_insns) noexcept {
        if (add_cycles > 0u) {
            a.add_x_imm(REG_CYCLE, REG_CYCLE, add_cycles);
            a.sub_x_imm(REG_BUDGET, REG_BUDGET, add_cycles);
        }
        if (add_insns > 0u) {
            a.add_x_imm(REG_INSNS, REG_INSNS, add_insns);
        }
        a.str_x(REG_CYCLE,  REG_STATE, offsetof(EeState, cycle));
        a.str_x(REG_BUDGET, REG_STATE, offsetof(EeState, cycles_remaining));
        a.str_x(REG_INSNS,  REG_STATE, offsetof(EeState, insn_count));
    }

    void reload_counters_from_state() noexcept {
        a.ldr_x(REG_CYCLE,  REG_STATE, offsetof(EeState, cycle));
        a.ldr_x(REG_BUDGET, REG_STATE, offsetof(EeState, cycles_remaining));
        a.ldr_x(REG_INSNS,  REG_STATE, offsetof(EeState, insn_count));
    }

    // Call C++ function pointer cleanly
    template <typename FnPtr>
    void emit_call(FnPtr fn) noexcept {
        a.mov_imm64(8u, reinterpret_cast<uint64_t>(fn));
        a.blr(8u);
    }

    void snapshot_dirty(ColdStub& cs) noexcept {
        cs.dirty_count = 0;
        // We flush dirty GPRs directly on SMC exit; save live_mask for normal cold stubs
        cs.live_mask = gpr.live_mask();
    }

    // Emit inline RAM fastpath load; misses branch to cold stub (Scratchpad + Memory::jit_read*)
    void emit_load(ColdKind kind, uint32_t base_gpr, int32_t imm, uint32_t dst_guest, bool align16 = false) noexcept {
        const uint32_t rbase = gpr.read(base_gpr);
        // Compute effective VA in W0 (upper 32 bits cleared automatically)
        if (rbase == XZR) {
            a.mov_imm32(0u, static_cast<uint32_t>(imm));
        } else {
            a.add_w_simm(0u, rbase, imm, 1u);
        }
        if (align16) {
            a.and_w_imm(0u, 0u, ~15u, 1u);
        }

        uint32_t dst_host = 0u;
        uint8_t  guest_idx = 0u;
        if (kind == ColdKind::Load128Gpr) {
            gpr.evict_reg(dst_guest, false);
            dst_host = dst_guest; // guest reg idx
        } else if (kind == ColdKind::LoadF32) {
            fpr_clamped_mask &= ~(1u << dst_guest);
            dst_host = fpr.write(dst_guest); // host S8..S15!
        } else if (kind == ColdKind::Load128Vu0) {
            guest_idx = static_cast<uint8_t>(dst_guest);
            if (dst_guest != 0u) {
                vf_sanitized_mask &= ~(1u << dst_guest);
                dst_host = vu0.write_vf_full(dst_guest, true); // host V20..V27!
            } else {
                dst_host = 0u; // VF0 is immutable
            }
        } else {
            dst_host = (dst_guest != 0u) ? gpr.write(dst_guest) : 2u; // W2 throwaway for $zero
        }

        // Fastpath check: va < 0x02000000 AND naturally aligned (prevents tail OOB & cross-page reads)
        a.tst_w_imm(0u, 0xFE000000u | fastpath_align_mask(kind), 1u);
        uint32_t* br_slow = a.b_cond(COND_NE);

        // Hot RAM load (W0 is zero-extended into X0)
        // Note: if cold C++ slowpath runs, it restores host RN, so clear compile-time block_known_rz
        block_known_rz = false;
        switch (kind) {
            case ColdKind::Load8S:     a.ldrsb_reg(dst_host, REG_RAM, 0u); break;
            case ColdKind::Load8U:     a.ldrb_reg(dst_host,  REG_RAM, 0u); break;
            case ColdKind::Load16S:    a.ldrsh_reg(dst_host, REG_RAM, 0u); break;
            case ColdKind::Load16U:    a.ldrh_reg(dst_host,  REG_RAM, 0u); break;
            case ColdKind::Load32S:    a.ldrsw_reg(dst_host, REG_RAM, 0u); break;
            case ColdKind::Load32U:    a.ldr_w_reg(dst_host, REG_RAM, 0u); break;
            case ColdKind::Load64:     a.ldr_x_reg(dst_host, REG_RAM, 0u); break;
            case ColdKind::LoadF32:    a.ldr_s_reg(dst_host, REG_RAM, 0u); break;
            case ColdKind::Load128Gpr:
                if (dst_guest != 0u) {
                    a.ldr_q_reg(0u, REG_RAM, 0u);
                    a.str_q(0u, REG_STATE, dst_guest * 16u);
                }
                break;
            case ColdKind::Load128Vu0:
                if (dst_guest != 0u) {
                    a.ldr_q_reg(dst_host, REG_RAM, 0u);
                }
                break;
            default: break;
        }
        uint32_t* resume = a.cursor();

        ColdStub cs{};
        cs.kind           = kind;
        cs.branch_in      = br_slow;
        cs.resume_addr    = resume;
        cs.dst_or_val_reg = dst_host;
        cs.addr_reg       = 0u;
        cs.live_mask      = gpr.live_mask();
        cs.vu0_save_mask  = vu0.live_mask(vu0_sticky_active);
        cs.unaligned_op   = guest_idx;
        cs.is_b_cond      = true;
        cold.push_back(cs);
    }

    // Emit inline RAM fastpath store with 3-instruction SMC guard!
    void emit_store(ColdKind kind, uint32_t base_gpr, int32_t imm, uint32_t src_guest,
                    uint32_t cur_pc, bool align16 = false) noexcept {
        const uint32_t rbase = gpr.read(base_gpr);
        if (rbase == XZR) {
            a.mov_imm32(0u, static_cast<uint32_t>(imm));
        } else {
            a.add_w_simm(0u, rbase, imm, 1u);
        }
        if (align16) {
            a.and_w_imm(0u, 0u, ~15u, 1u);
        }

        uint32_t src_host = 0u;
        uint8_t  guest_idx = 0u;
        if (kind == ColdKind::Store128Gpr) {
            gpr.flush_reg(src_guest);
            src_host = src_guest;
        } else if (kind == ColdKind::StoreF32) {
            src_host = fpr.read(src_guest); // host S8..S15!
        } else if (kind == ColdKind::Store128Vu0) {
            guest_idx = static_cast<uint8_t>(src_guest);
            const int cached_v = vu0.find_vf(src_guest);
            src_host = (cached_v >= 0) ? static_cast<uint32_t>(cached_v) : 0u; // 20..27 if cached, 0 = read from VuState
        } else {
            src_host = gpr.read(src_guest);
        }

        // Fastpath check 1: va < 0x02000000 AND naturally aligned (prevents tail OOB & cross-page SMC miss)
        a.tst_w_imm(0u, 0xFE000000u | fastpath_align_mask(kind), 1u);
        uint32_t* br_slow1 = a.b_cond(COND_NE);

        // Fastpath check 2 (SMC guard): page_has_jit[va >> 12] == 0
        a.lsr_w_imm(1u, 0u, CODE_PAGE_SHIFT);
        a.ldrb_reg(1u, REG_HASJIT, 1u);
        uint32_t* br_smc = a.cbnz_w(1u);

        // Hot RAM store
        block_known_rz = false;
        switch (kind) {
            case ColdKind::Store8:   a.strb_reg(src_host,  REG_RAM, 0u); break;
            case ColdKind::Store16:  a.strh_reg(src_host,  REG_RAM, 0u); break;
            case ColdKind::Store32:  a.str_w_reg(src_host, REG_RAM, 0u); break;
            case ColdKind::Store64:  a.str_x_reg(src_host, REG_RAM, 0u); break;
            case ColdKind::StoreF32: a.str_s_reg(src_host, REG_RAM, 0u); break;
            case ColdKind::Store128Gpr:
                a.ldr_q(0u, REG_STATE, src_guest * 16u);
                a.str_q_reg(0u, REG_RAM, 0u);
                break;
            case ColdKind::Store128Vu0: {
                uint32_t* skip_null = a.cbz_x(REG_VU0);
                if (src_host >= 20u && src_host <= 27u) {
                    a.str_q_reg(src_host, REG_RAM, 0u);
                } else {
                    a.ldr_q(0u, REG_VU0, offsetof(VuState, vf) + src_guest * 16u);
                    a.str_q_reg(0u, REG_RAM, 0u);
                }
                Arm64Emitter::patch_cbz_cbnz(skip_null, a.cursor());
                break;
            }
            default: break;
        }
        uint32_t* resume = a.cursor();

        // Unified slowpath stub (Scratchpad fastpath for non-RAM; C++ Memory::jit_write* + global_code_gen SMC check
        // shared directly by both non-RAM/unaligned/mirror stores AND RAM SMC br_smc -> cuts ~8 MiB cold-stub bloat!)
        ColdStub cs1{};
        cs1.kind                  = kind;
        cs1.branch_in             = br_slow1;
        cs1.smc_branch_in         = br_smc;
        cs1.resume_addr           = resume;
        cs1.dst_or_val_reg        = src_host;
        cs1.addr_reg              = 0u;
        cs1.live_mask             = gpr.live_mask();
        cs1.vu0_save_mask         = vu0.live_mask(vu0_sticky_active);
        cs1.unaligned_op          = guest_idx;
        cs1.is_b_cond             = true;
        cs1.is_smc_stub           = false;
        cs1.smc_exit_on_hit       = false;
        cs1.check_global_gen_smc  = !in_delay_slot;
        cs1.delay_slot_smc_bounce = in_delay_slot;
        cs1.guest_pc_next         = cur_pc + 4u;
        cs1.cycles_so_far         = cycles + 1u;
        cs1.insns_so_far          = insns + 1u;
        snapshot_all_dirty(cs1);
        cold.push_back(cs1);
    }

    // Native branchless ARM64 RAM fastpath for LWL(0x22)/LWR(0x26)/LDL(0x1A)/LDR(0x1B)
    void emit_load_unaligned(uint32_t op, uint32_t base_gpr, int32_t imm, uint32_t rt) noexcept {
        const uint32_t rbase = gpr.read(base_gpr);
        if (rbase == XZR) {
            a.mov_imm32(0u, static_cast<uint32_t>(imm));
        } else {
            a.add_w_simm(0u, rbase, imm, 1u);
        }
        const uint32_t hrt = (rt != 0u) ? gpr.read_write(rt) : XZR;

        // Fastpath check: va < 0x02000000 (va & ~3u / va & ~7u strictly stays in main RAM & 1 page)
        a.tst_w_imm(0u, 0xFE000000u, 1u);
        uint32_t* br_slow = a.b_cond(COND_NE);

        block_known_rz = false;
        if (rt != 0u) {
            switch (op) {
                case 0x22: // LWL: (cur32 & (0x00FFFFFF >> off*8)) | (mem32 << (24 - off*8)), sext32
                    a.and_w_imm(1u, 0u, ~3u, 5u);
                    a.ldr_w_reg(3u, REG_RAM, 1u);
                    a.and_w_imm(2u, 0u, 3u, 5u);
                    a.lsl_w_imm(2u, 2u, 3u);
                    a.movz_w(4u, 24u);
                    a.sub_w(4u, 4u, 2u);
                    a.lslv_w(3u, 3u, 4u);
                    a.mov_imm32(4u, 0x00FFFFFFu);
                    a.lsrv_w(4u, 4u, 2u);
                    a.and_w(4u, hrt, 4u);
                    a.orr_w(3u, 4u, 3u);
                    a.sxtw(hrt, 3u);
                    break;
                case 0x26: // LWR: off==0 ? sext32(mem32) : (cur64 & (~0ULL << (32-off*8))) | (mem32 >> off*8)
                    a.and_w_imm(1u, 0u, ~3u, 5u);
                    a.ldr_w_reg(3u, REG_RAM, 1u);
                    a.and_w_imm(2u, 0u, 3u, 5u);
                    a.lsl_w_imm(2u, 2u, 3u);
                    a.lsrv_w(3u, 3u, 2u);
                    a.movz_w(5u, 32u);
                    a.sub_w(5u, 5u, 2u);
                    a.movn_x(4u, 0u);
                    a.lslv_x(4u, 4u, 5u);
                    a.and_x(4u, hrt, 4u);
                    a.orr_x(4u, 4u, 3u);
                    a.sxtw(3u, 3u);
                    a.cmp_w_imm(2u, 0u);
                    a.csel_x(hrt, 3u, 4u, COND_EQ);
                    break;
                case 0x1A: // LDL: (cur64 & (0x00FFFFFFFFFFFFFF >> off*8)) | (mem64 << (56 - off*8))
                    a.and_w_imm(1u, 0u, ~7u, 5u);
                    a.ldr_x_reg(3u, REG_RAM, 1u);
                    a.and_w_imm(2u, 0u, 7u, 5u);
                    a.lsl_w_imm(2u, 2u, 3u);
                    a.movz_w(4u, 56u);
                    a.sub_w(4u, 4u, 2u);
                    a.lslv_x(3u, 3u, 4u);
                    a.movn_x(4u, 0xFF00u, 3u);
                    a.lsrv_x(4u, 4u, 2u);
                    a.and_x(4u, hrt, 4u);
                    a.orr_x(hrt, 4u, 3u);
                    break;
                case 0x1B: // LDR: (cur64 & (0xFFFFFFFFFFFFFF00 << (56 - off*8))) | (mem64 >> off*8)
                    a.and_w_imm(1u, 0u, ~7u, 5u);
                    a.ldr_x_reg(3u, REG_RAM, 1u);
                    a.and_w_imm(2u, 0u, 7u, 5u);
                    a.lsl_w_imm(2u, 2u, 3u);
                    a.lsrv_x(3u, 3u, 2u);
                    a.movz_w(5u, 56u);
                    a.sub_w(5u, 5u, 2u);
                    a.movn_x(4u, 0x00FFu, 0u);
                    a.lslv_x(4u, 4u, 5u);
                    a.and_x(4u, hrt, 4u);
                    a.orr_x(hrt, 4u, 3u);
                    break;
                default: break;
            }
        }
        uint32_t* resume = a.cursor();

        ColdStub cs{};
        cs.kind           = ColdKind::LoadUnaligned;
        cs.branch_in      = br_slow;
        cs.resume_addr    = resume;
        cs.dst_or_val_reg = hrt;
        cs.addr_reg       = 0u;
        cs.live_mask      = gpr.live_mask();
        cs.vu0_save_mask  = vu0.live_mask(vu0_sticky_active);
        cs.is_b_cond      = true;
        cs.unaligned_op   = static_cast<uint8_t>(op);
        cold.push_back(cs);
    }

    // Native branchless ARM64 RAM fastpath for SWL(0x2A)/SWR(0x2E)/SDL(0x2C)/SDR(0x2D) with SMC guard
    void emit_store_unaligned(uint32_t op, uint32_t base_gpr, int32_t imm, uint32_t rt,
                              uint32_t cur_pc) noexcept {
        const uint32_t rbase = gpr.read(base_gpr);
        if (rbase == XZR) {
            a.mov_imm32(0u, static_cast<uint32_t>(imm));
        } else {
            a.add_w_simm(0u, rbase, imm, 1u);
        }
        const uint32_t src_host = gpr.read(rt);

        // Fastpath check 1: va < 0x02000000 (va & ~3u / va & ~7u strictly stays in main RAM & 1 page)
        a.tst_w_imm(0u, 0xFE000000u, 1u);
        uint32_t* br_slow1 = a.b_cond(COND_NE);

        // Fastpath check 2 (SMC guard): page_has_jit[va >> 12] == 0
        a.lsr_w_imm(1u, 0u, CODE_PAGE_SHIFT);
        a.ldrb_reg(1u, REG_HASJIT, 1u);
        uint32_t* br_smc = a.cbnz_w(1u);

        block_known_rz = false;
        switch (op) {
            case 0x2A: // SWL: (cur & (0xFFFFFF00 << off*8)) | (v >> (24 - off*8))
                a.and_w_imm(1u, 0u, ~3u, 5u);
                a.ldr_w_reg(3u, REG_RAM, 1u);
                a.and_w_imm(2u, 0u, 3u, 5u);
                a.lsl_w_imm(2u, 2u, 3u);
                a.movz_w(4u, 24u);
                a.sub_w(4u, 4u, 2u);
                a.movn_w(5u, 0x00FFu, 0u);
                a.lslv_w(5u, 5u, 2u);
                a.and_w(3u, 3u, 5u);
                a.lsrv_w(4u, src_host, 4u);
                a.orr_w(3u, 3u, 4u);
                a.str_w_reg(3u, REG_RAM, 1u);
                break;
            case 0x2E: // SWR: (cur & (0x00FFFFFF >> (24 - off*8))) | (v << off*8)
                a.and_w_imm(1u, 0u, ~3u, 5u);
                a.ldr_w_reg(3u, REG_RAM, 1u);
                a.and_w_imm(2u, 0u, 3u, 5u);
                a.lsl_w_imm(2u, 2u, 3u);
                a.movz_w(4u, 24u);
                a.sub_w(4u, 4u, 2u);
                a.mov_imm32(5u, 0x00FFFFFFu);
                a.lsrv_w(5u, 5u, 4u);
                a.and_w(3u, 3u, 5u);
                a.lslv_w(4u, src_host, 2u);
                a.orr_w(3u, 3u, 4u);
                a.str_w_reg(3u, REG_RAM, 1u);
                break;
            case 0x2C: // SDL: (cur64 & (0xFFFFFFFFFFFFFF00 << off*8)) | (v >> (56 - off*8))
                a.and_w_imm(1u, 0u, ~7u, 5u);
                a.ldr_x_reg(3u, REG_RAM, 1u);
                a.and_w_imm(2u, 0u, 7u, 5u);
                a.lsl_w_imm(2u, 2u, 3u);
                a.movz_w(4u, 56u);
                a.sub_w(4u, 4u, 2u);
                a.movn_x(5u, 0x00FFu, 0u);
                a.lslv_x(5u, 5u, 2u);
                a.and_x(3u, 3u, 5u);
                a.lsrv_x(4u, src_host, 4u);
                a.orr_x(3u, 3u, 4u);
                a.str_x_reg(3u, REG_RAM, 1u);
                break;
            case 0x2D: // SDR: (cur64 & (0x00FFFFFFFFFFFFFF >> (56 - off*8))) | (v << off*8)
                a.and_w_imm(1u, 0u, ~7u, 5u);
                a.ldr_x_reg(3u, REG_RAM, 1u);
                a.and_w_imm(2u, 0u, 7u, 5u);
                a.lsl_w_imm(2u, 2u, 3u);
                a.movz_w(4u, 56u);
                a.sub_w(4u, 4u, 2u);
                a.movn_x(5u, 0xFF00u, 3u);
                a.lsrv_x(5u, 5u, 4u);
                a.and_x(3u, 3u, 5u);
                a.lslv_x(4u, src_host, 2u);
                a.orr_x(3u, 3u, 4u);
                a.str_x_reg(3u, REG_RAM, 1u);
                break;
            default: break;
        }
        uint32_t* resume = a.cursor();

        // Unified slowpath stub for unaligned store (non-RAM + SMC share 1 stub!)
        ColdStub cs1{};
        cs1.kind                  = ColdKind::StoreUnaligned;
        cs1.branch_in             = br_slow1;
        cs1.smc_branch_in         = br_smc;
        cs1.resume_addr           = resume;
        cs1.dst_or_val_reg        = src_host;
        cs1.addr_reg              = 0u;
        cs1.live_mask             = gpr.live_mask();
        cs1.vu0_save_mask         = vu0.live_mask(vu0_sticky_active);
        cs1.is_b_cond             = true;
        cs1.is_smc_stub           = false;
        cs1.smc_exit_on_hit       = false;
        cs1.check_global_gen_smc  = !in_delay_slot;
        cs1.delay_slot_smc_bounce = in_delay_slot;
        cs1.guest_pc_next         = cur_pc + 4u;
        cs1.cycles_so_far         = cycles + 1u;
        cs1.insns_so_far          = insns + 1u;
        cs1.unaligned_op          = static_cast<uint8_t>(op);
        snapshot_all_dirty(cs1);
        cold.push_back(cs1);
    }

    // Fallback single non-branch instruction to EeInterp::jit_fallback_insn
    void emit_fallback(uint32_t insn, uint32_t pc) noexcept {
        ensure_host_rn();
        reset_vu0_tracking_on_call();
        fpr_clamped_mask = 0u;
        fpu_acc_clamped  = false;
        flush_all_caches(true);
        sync_counters_to_state(cycles, insns);
        cycles = 0u;
        insns  = 0u;
        a.mov_x(0u, REG_STATE);
        a.mov_imm32(1u, insn);
        a.mov_imm32(2u, pc);
        emit_call(&EeInterp::jit_fallback_insn);
        reload_counters_from_state();
    }

    // Compile a single non-branch R5900 instruction. Returns true if it ended the block (exited).
    bool compile_non_branch(uint32_t insn, uint32_t pc, bool fmac_killed = false) noexcept {
        if (insn == 0u) return false; // NOP

        const uint32_t op  = (insn >> 26) & 0x3Fu;
        const uint32_t rs  = (insn >> 21) & 0x1Fu;
        const uint32_t rt  = (insn >> 16) & 0x1Fu;
        const uint32_t rd  = (insn >> 11) & 0x1Fu;
        const uint32_t sa  = (insn >> 6) & 0x1Fu;
        const uint32_t fn  = insn & 0x3Fu;
        const uint32_t imm = insn & 0xFFFFu;
        const int32_t  simm = static_cast<int32_t>(static_cast<int16_t>(imm));

        switch (op) {
            case 0x00: { // SPECIAL
                switch (fn) {
                    case 0x00: // SLL
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.lsl_w_imm(hrd, hrt, sa);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x02: // SRL
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.lsr_w_imm(hrd, hrt, sa);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x03: // SRA
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.asr_w_imm(hrd, hrt, sa);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x04: // SLLV
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.lslv_w(hrd, hrt, hrs);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x06: // SRLV
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.lsrv_w(hrd, hrt, hrs);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x07: // SRAV
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.asrv_w(hrd, hrt, hrs);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x0A: // MOVZ
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.read_write(rd);
                            a.cmp_x(hrt, XZR);
                            a.csel_x(hrd, hrs, hrd, COND_EQ);
                        }
                        return false;
                    case 0x0B: // MOVN
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.read_write(rd);
                            a.cmp_x(hrt, XZR);
                            a.csel_x(hrd, hrs, hrd, COND_NE);
                        }
                        return false;
                    case 0x0C: { // SYSCALL
                        ensure_host_rn();
                        flush_all_caches(true);
                        // Sync counters BEFORE syscall (matching EeInterp), advance pc = pc + 4
                        sync_counters_to_state(cycles, insns);
                        a.mov_imm32(0u, pc + 4u);
                        a.str_w(0u, REG_STATE, offsetof(EeState, pc));
                        a.mov_x(0u, REG_STATE);
                        a.mov_imm32(1u, (insn >> 6) & 0xFFFFFu);
                        emit_call(&EeInterp::jit_syscall);
                        reload_counters_from_state();
                        // Advance by 1 cycle/insn for the SYSCALL itself
                        a.add_x_imm(REG_CYCLE, REG_CYCLE, 1u);
                        a.sub_x_imm(REG_BUDGET, REG_BUDGET, 1u);
                        a.add_x_imm(REG_INSNS, REG_INSNS, 1u);
                        a.ldr_w(0u, REG_STATE, offsetof(EeState, pc));
                        a.b(impl.exit_trampoline);
                        return true;
                    }
                    case 0x0D: { // BREAK
                        ensure_host_rn();
                        flush_all_caches(true);
                        sync_counters_to_state(cycles + 1u, insns + 1u);
                        a.mov_imm32(0u, pc);
                        a.str_w(0u, REG_STATE, offsetof(EeState, pc));
                        a.mov_x(0u, REG_STATE);
                        a.mov_imm32(1u, (insn >> 6) & 0xFFFFFu);
                        emit_call(&EeInterp::jit_break);
                        a.mov_imm32(0u, pc + 4u);
                        a.b(impl.exit_trampoline);
                        return true;
                    }
                    case 0x0F: // SYNC
                        return false;
                    case 0x10: // MFHI
                        if (rd != 0u) a.ldr_x(gpr.write(rd), REG_STATE, offsetof(EeState, hi));
                        return false;
                    case 0x11: // MTHI
                        a.str_x(gpr.read(rs), REG_STATE, offsetof(EeState, hi));
                        return false;
                    case 0x12: // MFLO
                        if (rd != 0u) a.ldr_x(gpr.write(rd), REG_STATE, offsetof(EeState, lo));
                        return false;
                    case 0x13: // MTLO
                        a.str_x(gpr.read(rs), REG_STATE, offsetof(EeState, lo));
                        return false;
                    case 0x14: // DSLLV
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.lslv_x(gpr.write(rd), hrt, hrs);
                        }
                        return false;
                    case 0x16: // DSRLV
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.lsrv_x(gpr.write(rd), hrt, hrs);
                        }
                        return false;
                    case 0x17: // DSRAV
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.asrv_x(gpr.write(rd), hrt, hrs);
                        }
                        return false;
                    case 0x18: // MULT (R5900 3-operand!)
                    case 0x19: { // MULTU
                        const uint32_t hrs = gpr.read(rs);
                        const uint32_t hrt = gpr.read(rt);
                        if (fn == 0x18u) a.smull(0u, hrs, hrt);
                        else             a.umull(0u, hrs, hrt);
                        a.sxtw(1u, 0u);          // X1 = sext32(lo)
                        a.asr_x_imm(2u, 0u, 32u); // X2 = sext32(hi)
                        a.str_x(1u, REG_STATE, offsetof(EeState, lo));
                        a.str_x(2u, REG_STATE, offsetof(EeState, hi));
                        if (rd != 0u) a.mov_x(gpr.write(rd), 1u);
                        return false;
                    }
                    case 0x1A: { // DIV (native ARM64 with /0 and INT32_MIN/-1 guards!)
                        const uint32_t hrs = gpr.read(rs);
                        const uint32_t hrt = gpr.read(rt);
                        a.mov_w(0u, hrs); // num
                        a.mov_w(1u, hrt); // den
                        uint32_t* br_zero = a.cbz_w(1u);
                        // Check INT32_MIN / -1
                        a.mov_imm32(2u, 0x80000000u);
                        a.cmp_w(0u, 2u);
                        uint32_t* br_norm1 = a.b_cond(COND_NE);
                        a.mov_imm32(3u, 0xFFFFFFFFu);
                        a.cmp_w(1u, 3u);
                        uint32_t* br_norm2 = a.b_cond(COND_NE);
                        // INT32_MIN / -1 => lo = sext(INT32_MIN), hi = 0
                        a.sxtw(2u, 2u);
                        a.movz_x(3u, 0u);
                        uint32_t* br_done1 = a.b();
                        // Normal signed divide
                        Arm64Emitter::patch_b_cond(br_norm1, a.cursor());
                        Arm64Emitter::patch_b_cond(br_norm2, a.cursor());
                        a.sdiv_w(2u, 0u, 1u);     // q = num / den
                        a.msub_w(3u, 2u, 1u, 0u); // r = num - q * den
                        a.sxtw(2u, 2u);
                        a.sxtw(3u, 3u);
                        uint32_t* br_done2 = a.b();
                        // den == 0 => lo = (num >= 0) ? -1 : 1, hi = sext(num)
                        Arm64Emitter::patch_cbz_cbnz(br_zero, a.cursor());
                        a.cmp_w_imm(0u, 0u);
                        a.mov_imm64(2u, static_cast<uint64_t>(-1LL));
                        a.movz_x(4u, 1u);
                        a.csel_x(2u, 2u, 4u, COND_GE);
                        a.sxtw(3u, 0u);
                        Arm64Emitter::patch_b(br_done1, a.cursor());
                        Arm64Emitter::patch_b(br_done2, a.cursor());
                        a.str_x(2u, REG_STATE, offsetof(EeState, lo));
                        a.str_x(3u, REG_STATE, offsetof(EeState, hi));
                        return false;
                    }
                    case 0x1B: { // DIVU (native ARM64 with /0 guard!)
                        const uint32_t hrs = gpr.read(rs);
                        const uint32_t hrt = gpr.read(rt);
                        a.mov_w(0u, hrs);
                        a.mov_w(1u, hrt);
                        uint32_t* br_zero = a.cbz_w(1u);
                        a.udiv_w(2u, 0u, 1u);
                        a.msub_w(3u, 2u, 1u, 0u);
                        a.sxtw(2u, 2u);
                        a.sxtw(3u, 3u);
                        uint32_t* br_done = a.b();
                        Arm64Emitter::patch_cbz_cbnz(br_zero, a.cursor());
                        a.mov_imm64(2u, static_cast<uint64_t>(-1LL));
                        a.sxtw(3u, 0u);
                        Arm64Emitter::patch_b(br_done, a.cursor());
                        a.str_x(2u, REG_STATE, offsetof(EeState, lo));
                        a.str_x(3u, REG_STATE, offsetof(EeState, hi));
                        return false;
                    }
                    case 0x20: // ADD
                    case 0x21: // ADDU
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.add_w(hrd, hrs, hrt);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x22: // SUB
                    case 0x23: // SUBU
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.sub_w(hrd, hrs, hrt);
                            a.sxtw(hrd, hrd);
                        }
                        return false;
                    case 0x24: // AND
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.and_x(gpr.write(rd), hrs, hrt);
                        }
                        return false;
                    case 0x25: // OR
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.orr_x(gpr.write(rd), hrs, hrt);
                        }
                        return false;
                    case 0x26: // XOR
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.eor_x(gpr.write(rd), hrs, hrt);
                        }
                        return false;
                    case 0x27: // NOR
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            const uint32_t hrd = gpr.write(rd);
                            a.orr_x(hrd, hrs, hrt);
                            a.mvn_x(hrd, hrd);
                        }
                        return false;
                    case 0x28: // MFSA
                        if (rd != 0u) a.ldr_w(gpr.write(rd), REG_STATE, offsetof(EeState, sa));
                        return false;
                    case 0x29: { // MTSA
                        const uint32_t hrs = gpr.read(rs);
                        a.and_w_imm(0u, hrs, 0x7Fu, 1u);
                        a.str_w(0u, REG_STATE, offsetof(EeState, sa));
                        return false;
                    }
                    case 0x2A: // SLT
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.cmp_x(hrs, hrt);
                            a.cset_x(gpr.write(rd), COND_LT);
                        }
                        return false;
                    case 0x2B: // SLTU
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.cmp_x(hrs, hrt);
                            a.cset_x(gpr.write(rd), COND_CC);
                        }
                        return false;
                    case 0x2C: // DADD
                    case 0x2D: // DADDU
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.add_x(gpr.write(rd), hrs, hrt);
                        }
                        return false;
                    case 0x2E: // DSUB
                    case 0x2F: // DSUBU
                        if (rd != 0u) {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.sub_x(gpr.write(rd), hrs, hrt);
                        }
                        return false;
                    case 0x38: // DSLL
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            a.lsl_x_imm(gpr.write(rd), hrt, sa);
                        }
                        return false;
                    case 0x3A: // DSRL
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            a.lsr_x_imm(gpr.write(rd), hrt, sa);
                        }
                        return false;
                    case 0x3B: // DSRA
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            a.asr_x_imm(gpr.write(rd), hrt, sa);
                        }
                        return false;
                    case 0x3C: // DSLL32
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            a.lsl_x_imm(gpr.write(rd), hrt, sa + 32u);
                        }
                        return false;
                    case 0x3E: // DSRL32
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            a.lsr_x_imm(gpr.write(rd), hrt, sa + 32u);
                        }
                        return false;
                    case 0x3F: // DSRA32
                        if (rd != 0u) {
                            const uint32_t hrt = gpr.read(rt);
                            a.asr_x_imm(gpr.write(rd), hrt, sa + 32u);
                        }
                        return false;
                    default:
                        emit_fallback(insn, pc);
                        return false;
                }
            }
            case 0x01: { // REGIMM non-branch
                if (rt == 0x18u) { // MTSAB
                    const uint32_t hrs = gpr.read(rs);
                    a.eor_w_imm(0u, hrs, imm, 1u);
                    a.and_w_imm(0u, 0u, 0xFu, 1u);
                    a.lsl_w_imm(0u, 0u, 3u);
                    a.str_w(0u, REG_STATE, offsetof(EeState, sa));
                    return false;
                }
                if (rt == 0x19u) { // MTSAH
                    const uint32_t hrs = gpr.read(rs);
                    a.eor_w_imm(0u, hrs, imm, 1u);
                    a.and_w_imm(0u, 0u, 0x7u, 1u);
                    a.lsl_w_imm(0u, 0u, 4u);
                    a.str_w(0u, REG_STATE, offsetof(EeState, sa));
                    return false;
                }
                emit_fallback(insn, pc);
                return false;
            }
            case 0x08: // ADDI
            case 0x09: // ADDIU
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    const uint32_t hrt = gpr.write(rt);
                    if (rs == 0u) {
                        a.mov_imm64(hrt, static_cast<uint64_t>(static_cast<int64_t>(simm)));
                    } else {
                        a.add_w_simm(hrt, hrs, simm, 0u);
                        a.sxtw(hrt, hrt);
                    }
                }
                return false;
            case 0x0A: // SLTI
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    if (rs != 0u && simm >= 0 && simm < 4096) {
                        a.cmp_x_imm(hrs, static_cast<uint32_t>(simm));
                    } else {
                        a.mov_imm64(0u, static_cast<uint64_t>(static_cast<int64_t>(simm)));
                        a.cmp_x(hrs, 0u);
                    }
                    a.cset_x(gpr.write(rt), COND_LT);
                }
                return false;
            case 0x0B: // SLTIU
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    if (rs != 0u && simm >= 0 && simm < 4096) {
                        a.cmp_x_imm(hrs, static_cast<uint32_t>(simm));
                    } else {
                        a.mov_imm64(0u, static_cast<uint64_t>(static_cast<int64_t>(simm)));
                        a.cmp_x(hrs, 0u);
                    }
                    a.cset_x(gpr.write(rt), COND_CC);
                }
                return false;
            case 0x0C: // ANDI
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    const uint32_t hrt = gpr.write(rt);
                    if (imm == 0u) a.movz_x(hrt, 0u);
                    else a.and_x_imm(hrt, hrs, static_cast<uint64_t>(imm), 0u);
                }
                return false;
            case 0x0D: // ORI
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    const uint32_t hrt = gpr.write(rt);
                    if (rs == 0u) a.movz_x(hrt, static_cast<uint16_t>(imm));
                    else if (imm == 0u) a.mov_x(hrt, hrs);
                    else a.orr_x_imm(hrt, hrs, static_cast<uint64_t>(imm), 0u);
                }
                return false;
            case 0x0E: // XORI
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    const uint32_t hrt = gpr.write(rt);
                    if (imm == 0u) a.mov_x(hrt, hrs);
                    else a.eor_x_imm(hrt, hrs, static_cast<uint64_t>(imm), 0u);
                }
                return false;
            case 0x0F: // LUI
                if (rt != 0u) {
                    const int64_t v = static_cast<int64_t>(static_cast<int32_t>(imm << 16));
                    a.mov_imm64(gpr.write(rt), static_cast<uint64_t>(v));
                }
                return false;
            case 0x10: // COP0
                return compile_cop0(insn, pc);
            case 0x11: // COP1
                compile_cop1(insn, pc);
                return false;
            case 0x12: // COP2
                compile_cop2(insn, pc, fmac_killed);
                return false;
            case 0x18: // DADDI
            case 0x19: // DADDIU
                if (rt != 0u) {
                    const uint32_t hrs = gpr.read(rs);
                    const uint32_t hrt = gpr.write(rt);
                    if (rs == 0u) a.mov_imm64(hrt, static_cast<uint64_t>(static_cast<int64_t>(simm)));
                    else a.add_x_simm(hrt, hrs, static_cast<int64_t>(simm), 0u);
                }
                return false;
            case 0x1C: // MMI
                compile_mmi(insn, pc);
                return false;
            case 0x1E: emit_load(ColdKind::Load128Gpr, rs, simm, rt, true); return false; // LQ
            case 0x1F: emit_store(ColdKind::Store128Gpr, rs, simm, rt, pc, true); return false; // SQ
            case 0x20: emit_load(ColdKind::Load8S,  rs, simm, rt); return false; // LB
            case 0x21: emit_load(ColdKind::Load16S, rs, simm, rt); return false; // LH
            case 0x23: emit_load(ColdKind::Load32S, rs, simm, rt); return false; // LW
            case 0x24: emit_load(ColdKind::Load8U,  rs, simm, rt); return false; // LBU
            case 0x25: emit_load(ColdKind::Load16U, rs, simm, rt); return false; // LHU
            case 0x27: emit_load(ColdKind::Load32U, rs, simm, rt); return false; // LWU
            case 0x28: emit_store(ColdKind::Store8,  rs, simm, rt, pc); return false; // SB
            case 0x29: emit_store(ColdKind::Store16, rs, simm, rt, pc); return false; // SH
            case 0x2B: emit_store(ColdKind::Store32, rs, simm, rt, pc); return false; // SW
            case 0x2F: { // CACHE
                // D-cache ops (0x10 DXLTG, 0x14 DXWBIN, 0x16 DXIN, 0x18 DHWBIN, 0x1A DHIN, 0x1C DHWOIN)
                // are zero-cost inline no-ops so SyncDCache/InvalidDCache loops stay 100% inside JIT!
                if (rt != 0x07u && rt != 0x0Bu && rt != 0x0Cu) {
                    return false;
                }
                ensure_host_rn();
                const uint32_t hrs = gpr.read(rs);
                a.add_w_simm(2u, hrs, simm, 1u); // W2 = addr
                flush_all_caches(true);
                sync_counters_to_state(cycles + 1u, insns + 1u);
                a.mov_x(0u, REG_STATE);
                a.mov_imm32(1u, rt);
                emit_call(&EeInterp::jit_cache_op);
                a.mov_imm32(0u, pc + 4u);
                a.b(impl.exit_trampoline);
                return true;
            }
            case 0x31: emit_load(ColdKind::LoadF32,    rs, simm, rt); return false; // LWC1
            case 0x33: return false; // PREF
            case 0x36: emit_load(ColdKind::Load128Vu0, rs, simm, rt, true); return false; // LQC2
            case 0x37: emit_load(ColdKind::Load64,     rs, simm, rt); return false; // LD
            case 0x39: emit_store(ColdKind::StoreF32,  rs, simm, rt, pc); return false; // SWC1
            case 0x3E: emit_store(ColdKind::Store128Vu0, rs, simm, rt, pc, true); return false; // SQC2
            case 0x3F: emit_store(ColdKind::Store64,   rs, simm, rt, pc); return false; // SD
            case 0x1A: case 0x1B: // LDL, LDR
            case 0x22: case 0x26: // LWL, LWR
                emit_load_unaligned(op, rs, simm, rt);
                return false;
            case 0x2A: case 0x2E: // SWL, SWR
            case 0x2C: case 0x2D: // SDL, SDR
                emit_store_unaligned(op, rs, simm, rt, pc);
                return false;
            default:
                emit_fallback(insn, pc);
                return false;
        }
    }

    bool compile_cop0(uint32_t insn, uint32_t pc) noexcept {
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rt = (insn >> 16) & 0x1Fu;
        const uint32_t rd = (insn >> 11) & 0x1Fu;

        if (rs == 0x00u) { // MFC0
            if (rd == 9u) { // Count = live (optionally high-Hz scaled) EE cycle counter!
                if (rt != 0u) {
                    const uint32_t hrt = gpr.write(rt);
                    if (cycles > 0u) a.add_x_imm(0u, REG_CYCLE, cycles);
                    else a.mov_x(0u, REG_CYCLE);
                    a.ldr_w(1u, REG_STATE, offsetof(EeState, count_scale_shift));
                    uint32_t* skip_scale = a.cbz_w(1u);
                    a.ldr_x(2u, REG_STATE, offsetof(EeState, count_scale_base));
                    a.subs_x(3u, 0u, 2u);
                    uint32_t* skip_underflow = a.b_cond(COND_CC);
                    a.lsrv_x(3u, 3u, 1u);
                    a.add_x(0u, 2u, 3u);
                    Arm64Emitter::patch_b_cond(skip_underflow, a.cursor());
                    Arm64Emitter::patch_cbz_cbnz(skip_scale, a.cursor());
                    a.sxtw(hrt, 0u);
                }
                return false;
            }
            if (rd != 25u) {
                if (rt != 0u) a.ldrsw(gpr.write(rt), REG_STATE, offsetof(EeState, cop0) + rd * 4u);
                return false;
            }
        }
        if (rs == 0x04u && rd != 25u && rd != 15u && rd != 12u) { // MTC0 (non-Status)
            a.str_w(gpr.read(rt), REG_STATE, offsetof(EeState, cop0) + rd * 4u);
            return false;
        }
        // ERET / EI / DI / MTC0 Status / MFPS / MTPS -> fallback + exit on Status/control change
        if (rs >= 0x10u && (insn & 0x3Fu) == 0x18u) { // ERET
            ensure_host_rn();
            flush_all_caches(true);
            sync_counters_to_state(cycles + 1u, insns + 1u);
            a.mov_x(0u, REG_STATE);
            a.mov_imm32(1u, insn);
            a.mov_imm32(2u, pc);
            emit_call(&EeInterp::jit_fallback_insn); // returns jump target PC in W0!
            a.b(impl.exit_trampoline);
            return true;
        }
        emit_fallback(insn, pc);
        if ((rs == 0x04u && rd == 12u) ||
            (rs >= 0x10u && ((insn & 0x3Fu) == 0x38u || (insn & 0x3Fu) == 0x39u))) { // MTC0 Status / EI / DI
            a.add_x_imm(REG_CYCLE, REG_CYCLE, 1u);
            a.sub_x_imm(REG_BUDGET, REG_BUDGET, 1u);
            a.add_x_imm(REG_INSNS, REG_INSNS, 1u);
            a.mov_imm32(0u, pc + 4u);
            a.b(impl.exit_trampoline);
            return true;
        }
        return false;
    }

    void compile_cop1(uint32_t insn, uint32_t pc) noexcept {
        const uint32_t fmt = (insn >> 21) & 0x1Fu;
        const uint32_t ft  = (insn >> 16) & 0x1Fu;
        const uint32_t fs  = (insn >> 11) & 0x1Fu;
        const uint32_t fd  = (insn >> 6) & 0x1Fu;
        const uint32_t fn  = insn & 0x3Fu;

        if (fmt == 0x00u) { // MFC1
            if (ft != 0u) {
                const int cached = fpr.find(fs);
                const uint32_t hrt = gpr.write(ft);
                if (cached >= 0) {
                    a.fmov_w_s(0u, static_cast<uint32_t>(cached));
                    a.sxtw(hrt, 0u);
                } else {
                    a.ldrsw(hrt, REG_STATE, FprCache::guest_offset(fs));
                }
            }
            return;
        }
        if (fmt == 0x04u) { // MTC1
            fpr_clamped_mask &= ~(1u << fs);
            const uint32_t hrt = gpr.read(ft);
            const uint32_t sfs = fpr.write(fs);
            a.fmov_s_w(sfs, hrt);
            return;
        }
        if (fmt == 0x02u) { // CFC1
            if (ft != 0u) {
                if (fs == 0u) a.ldrsw(gpr.write(ft), REG_STATE, offsetof(EeState, fcr0));
                else if (fs == 31u) a.ldrsw(gpr.write(ft), REG_STATE, offsetof(EeState, fcr31));
                else a.movz_x(gpr.write(ft), 0u);
            }
            return;
        }
        if (fmt == 0x06u) { // CTC1
            if (fs == 31u) {
                a.and_w_imm(0u, gpr.read(ft), 0x0183C07Fu, 1u);
                a.str_w(0u, REG_STATE, offsetof(EeState, fcr31));
            }
            return;
        }
        if (fmt == 0x14u && fn == 0x20u) { // CVT.S.W (int32 -> float is always a valid clamped PS2 float!)
            ensure_host_rn();
            const uint32_t sfs = fpr.read(fs);
            a.fmov_w_s(0u, sfs);
            const uint32_t sfd = fpr.write(fd);
            a.scvtf_s_w(sfd, 0u);
            fpr_clamped_mask |= (1u << fd);
            return;
        }
        if (fmt != 0x10u) {
            emit_fallback(insn, pc);
            return;
        }
        ensure_host_rn();

        auto read_clamped_src = [&](uint32_t g, uint32_t scratch_s, uint32_t avoid1, uint32_t avoid2,
                                    bool can_clobber_reg = false) noexcept -> uint32_t {
            const bool is_clean = (g == FPU_ACC_GUEST_ID) ? fpu_acc_clamped
                                                          : ((fpr_clamped_mask & (1u << g)) != 0u);
            const int existing = fpr.find(g);
            if (existing < 0 && !is_clean && fpr_uses[g] <= 1u) {
                // Single-use unclamped FPR in this block: load directly into scratch (0 fmov, 0 cache pollution!)
                a.ldr_s(scratch_s, REG_STATE, FprCache::guest_offset(g));
                a.emit_ps2_clamp_s(scratch_s);
                return scratch_s;
            }
            const uint32_t sr = fpr.read(g, avoid1, avoid2);
            if (is_clean) return sr;
            if (can_clobber_reg) {
                // Target register is about to be overwritten by this instruction -> clamp in-place (0 fmov!)
                a.emit_ps2_clamp_s(sr);
                return sr;
            }
            a.fmov_s(scratch_s, sr);
            a.emit_ps2_clamp_s(scratch_s);
            return scratch_s;
        };

        switch (fn) {
            case 0x00: // ADD.S
            case 0x01: // SUB.S
            case 0x02: // MUL.S
            case 0x18: // ADDA.S
            case 0x19: // SUBA.S
            case 0x1A: { // MULA.S
                const bool to_acc = (fn >= 0x18u);
                const uint32_t dst = to_acc ? FPU_ACC_GUEST_ID : fd;
                const uint32_t op_fs = read_clamped_src(fs, 0u, ft, dst, !to_acc && fs == fd);
                const uint32_t op_ft = (ft == fs)
                                           ? op_fs
                                           : read_clamped_src(ft, 1u, fs, dst, !to_acc && ft == fd);
                if (to_acc || fpr.find(dst) >= 0 || fpr_uses[dst] >= 2u) {
                    const uint32_t sdst = fpr.write(dst, fs, ft);
                    if (fn == 0x00u || fn == 0x18u)      a.fadd_s(sdst, op_fs, op_ft);
                    else if (fn == 0x01u || fn == 0x19u) a.fsub_s(sdst, op_fs, op_ft);
                    else                                  a.fmul_s(sdst, op_fs, op_ft);
                    a.emit_ps2_clamp_s(sdst);
                } else {
                    if (fn == 0x00u)      a.fadd_s(0u, op_fs, op_ft);
                    else if (fn == 0x01u) a.fsub_s(0u, op_fs, op_ft);
                    else                  a.fmul_s(0u, op_fs, op_ft);
                    a.emit_ps2_clamp_s(0u);
                    a.str_s(0u, REG_STATE, FprCache::guest_offset(dst));
                }
                if (to_acc) fpu_acc_clamped = true;
                else        fpr_clamped_mask |= (1u << fd);
                return;
            }
            case 0x1C: // MADD.S
            case 0x1D: // MSUB.S
            case 0x1E: // MADDA.S
            case 0x1F: { // MSUBA.S
                const bool to_acc = (fn >= 0x1Eu);
                const uint32_t dst = to_acc ? FPU_ACC_GUEST_ID : fd;
                const uint32_t op_fs = read_clamped_src(fs, 0u, ft, FPU_ACC_GUEST_ID, false);
                const uint32_t op_ft = (ft == fs)
                                           ? op_fs
                                           : read_clamped_src(ft, 1u, fs, FPU_ACC_GUEST_ID, false);
                a.fmul_s(0u, op_fs, op_ft);
                a.emit_ps2_clamp_s(0u);
                const uint32_t op_acc = read_clamped_src(FPU_ACC_GUEST_ID, 1u, dst, 0xFFu, to_acc);
                if (to_acc || fpr.find(dst) >= 0 || fpr_uses[dst] >= 2u) {
                    const uint32_t sdst = fpr.write(dst, FPU_ACC_GUEST_ID, 0xFFu);
                    if (fn == 0x1Cu || fn == 0x1Eu) a.fadd_s(sdst, op_acc, 0u);
                    else                            a.fsub_s(sdst, op_acc, 0u);
                    a.emit_ps2_clamp_s(sdst);
                } else {
                    if (fn == 0x1Cu) a.fadd_s(0u, op_acc, 0u);
                    else             a.fsub_s(0u, op_acc, 0u);
                    a.emit_ps2_clamp_s(0u);
                    a.str_s(0u, REG_STATE, FprCache::guest_offset(dst));
                }
                if (to_acc) fpu_acc_clamped = true;
                else        fpr_clamped_mask |= (1u << fd);
                return;
            }
            case 0x03: // DIV.S
            case 0x16: { // RSQRT.S
                const uint32_t sfs = fpr.read(fs, ft);
                const uint32_t sft = fpr.read(ft, fs);
                const uint32_t lm = gpr.live_mask();
                const uint16_t vm = vu0.live_mask(vu0_sticky_active);
                emit_save_live_regs(a, lm, vm);
                a.fmov_s(0u, sfs);
                a.fmov_s(1u, sft);
                if (fn == 0x03u) emit_call(&jit_ps2_div_s);
                else             emit_call(&jit_ps2_rsqrt_s);
                emit_restore_live_regs(a, lm, vm);
                a.fmov_s(fpr.write(fd), 0u);
                fpr_clamped_mask |= (1u << fd);
                return;
            }
            case 0x04: { // SQRT.S (source is ft on R5900!)
                const uint32_t sft = fpr.read(ft);
                const uint32_t lm = gpr.live_mask();
                const uint16_t vm = vu0.live_mask(vu0_sticky_active);
                emit_save_live_regs(a, lm, vm);
                a.fmov_s(0u, sft);
                emit_call(&jit_ps2_sqrt_s);
                emit_restore_live_regs(a, lm, vm);
                a.fmov_s(fpr.write(fd), 0u);
                fpr_clamped_mask |= (1u << fd);
                return;
            }
            case 0x05: { // ABS.S (bitwise bit-31 clear; preserves NaN/subnormal bits & clamped flag)
                const uint32_t sfs = fpr.read(fs);
                const uint32_t sfd = fpr.write(fd, fs);
                a.fabs_s(sfd, sfs);
                if (fpr_clamped_mask & (1u << fs)) fpr_clamped_mask |= (1u << fd);
                else                               fpr_clamped_mask &= ~(1u << fd);
                return;
            }
            case 0x06: { // MOV.S
                const uint32_t sfs = fpr.read(fs);
                const uint32_t sfd = fpr.write(fd, fs);
                if (sfd != sfs) a.fmov_s(sfd, sfs);
                if (fpr_clamped_mask & (1u << fs)) fpr_clamped_mask |= (1u << fd);
                else                               fpr_clamped_mask &= ~(1u << fd);
                return;
            }
            case 0x07: { // NEG.S (bitwise bit-31 flip; preserves NaN/subnormal bits & clamped flag)
                const uint32_t sfs = fpr.read(fs);
                const uint32_t sfd = fpr.write(fd, fs);
                a.fneg_s(sfd, sfs);
                if (fpr_clamped_mask & (1u << fs)) fpr_clamped_mask |= (1u << fd);
                else                               fpr_clamped_mask &= ~(1u << fd);
                return;
            }
            case 0x24: { // CVT.W.S
                const uint32_t op_fs = read_clamped_src(fs, 0u, 0xFFu, 0xFFu);
                a.fcvtzs_w_s(0u, op_fs);
                const uint32_t sfd = fpr.write(fd);
                a.fmov_s_w(sfd, 0u);
                fpr_clamped_mask &= ~(1u << fd);
                return;
            }
            case 0x28: // MAX.S
            case 0x29: { // MIN.S
                const uint32_t sfs = fpr.read(fs, ft);
                const uint32_t sft = fpr.read(ft, fs);
                const uint32_t lm = gpr.live_mask();
                const uint16_t vm = vu0.live_mask(vu0_sticky_active);
                emit_save_live_regs(a, lm, vm);
                a.fmov_w_s(0u, sfs);
                a.fmov_w_s(1u, sft);
                if (fn == 0x28u) emit_call(&jit_ps2_max_s);
                else             emit_call(&jit_ps2_min_s);
                emit_restore_live_regs(a, lm, vm);
                a.fmov_s_w(fpr.write(fd), 0u);
                fpr_clamped_mask |= (1u << fd);
                return;
            }
            case 0x30: // C.F.S
                a.ldr_w(0u, REG_STATE, offsetof(EeState, fcr31));
                a.and_w_imm(0u, 0u, ~0x00800000u, 1u);
                a.str_w(0u, REG_STATE, offsetof(EeState, fcr31));
                return;
            case 0x32: // C.EQ.S
            case 0x34: // C.LT.S
            case 0x36: { // C.LE.S
                const uint32_t op_fs = read_clamped_src(fs, 0u, ft, 0xFFu);
                const uint32_t op_ft = (ft == fs) ? op_fs : read_clamped_src(ft, 1u, fs, 0xFFu);
                a.fcmp_s(op_fs, op_ft);
                const Cond c = (fn == 0x32u) ? COND_EQ : ((fn == 0x34u) ? COND_MI : COND_LS);
                a.ldr_w(0u, REG_STATE, offsetof(EeState, fcr31));
                a.and_w_imm(1u, 0u, ~0x00800000u, 2u);
                a.orr_w_imm(2u, 0u, 0x00800000u, 3u);
                a.csel_w(0u, 2u, 1u, c);
                a.str_w(0u, REG_STATE, offsetof(EeState, fcr31));
                return;
            }
            default:
                emit_fallback(insn, pc);
                return;
        }
    }

    void emit_vu0_flush_q_delay() noexcept {
        a.ldr_w(0u, REG_VU0, offsetof(VuState, q_delay));
        a.cmp_w_imm(0u, 0u);
        uint32_t* br_qok = a.b_cond(COND_LE);
        a.ldr_w(1u, REG_VU0, offsetof(VuState, q_pending));
        a.str_w(1u, REG_VU0, offsetof(VuState, q));
        a.str_w(XZR, REG_VU0, offsetof(VuState, q_delay));
        Arm64Emitter::patch_b_cond(br_qok, a.cursor());
    }

    // Masked store of V0.4S into cached Vu0VfCache VF[fd] or V28(ACC) under PS2 dest mask
    // (bit3=X, bit2=Y, bit1=Z, bit0=W). Caller guarantees REG_VU0 != nullptr!
    void emit_vu0_store_result(bool to_acc, uint32_t fd, uint32_t dest_mask) noexcept {
        if (dest_mask == 0u) return;
        if (!to_acc && fd == 0u) return;
        if (dest_mask == 0xFu) {
            const uint32_t dst_v = to_acc ? vu0.write_acc_full() : vu0.write_vf_full(fd, false);
            a.orr_16b(dst_v, 0u, 0u);
            return;
        }
        const uint32_t dst_v = to_acc ? vu0.read_write_acc() : vu0.read_write_vf(fd);
        for (uint32_t k = 0u; k < 4u; ++k) {
            if (dest_mask & (8u >> k)) a.ins_s(dst_v, k, 0u, k);
        }
    }

    // Inline 4-lane ARM64 NEON VU0 COP2 FMAC op using Vu0VfCache (V20..V28) + dead-FMAC elision:
    // op_kind:   0=ADD, 1=SUB, 2=MUL, 3=MADD, 4=MSUB
    // src2_kind: 0=vf[ft], 1=vf[ft][bc], 2=Q, 3=I
    void emit_vu0_fmac(uint32_t op_kind, uint32_t src2_kind, uint32_t bc, bool to_acc,
                       uint32_t fs, uint32_t ft, uint32_t fd, uint32_t dest, bool fmac_killed) noexcept {
        ensure_vu0_rz();
        uint32_t* skip_null = a.cbz_x(REG_VU0);
        const uint32_t vfs = vu0.read_vf(fs, (src2_kind <= 1u) ? ft : 0xFFu);
        uint32_t op_v0 = vfs;
        if ((vf_sanitized_mask & (1u << fs)) == 0u) {
            a.orr_16b(0u, vfs, vfs);
            a.bl(impl.vu0_sanitize_v0_stub);
            op_v0 = 0u;
        }
        uint32_t op_v1 = 1u;
        bool src2_clean = false;
        if (src2_kind == 0u) {
            if (ft == fs) {
                op_v1 = op_v0;
                src2_clean = true;
            } else {
                const uint32_t vft = vu0.read_vf(ft, fs);
                src2_clean = ((vf_sanitized_mask & (1u << ft)) != 0u);
                if (src2_clean) {
                    op_v1 = vft;
                } else {
                    a.orr_16b(1u, vft, vft);
                }
            }
        } else if (src2_kind == 1u) {
            if (ft == fs) {
                a.dup_4s_elem(1u, op_v0, bc);
                src2_clean = true;
            } else {
                const uint32_t vft = vu0.read_vf(ft, fs);
                a.dup_4s_elem(1u, vft, bc);
                src2_clean = ((vf_sanitized_mask & (1u << ft)) != 0u);
            }
        } else if (src2_kind == 2u) {
            a.ldr_w(0u, REG_VU0, offsetof(VuState, q));
            a.dup_4s_w(1u, 0u);
        } else {
            a.ldr_w(0u, REG_VU0, offsetof(VuState, i));
            a.dup_4s_w(1u, 0u);
        }
        if (!src2_clean) {
            a.bl(impl.vu0_sanitize_v1_stub);
        }

        switch (op_kind) {
            case 0u: a.fadd_4s(0u, op_v0, op_v1); break;
            case 1u: a.fsub_4s(0u, op_v0, op_v1); break;
            case 2u: a.fmul_4s(0u, op_v0, op_v1); break;
            case 3u: // MADD / MADDA: acc + clamp(fs * src2)
            case 4u: { // MSUB / MSUBA: acc - clamp(fs * src2)
                a.fmul_4s(0u, op_v0, op_v1);
                a.bl(impl.vu0_sanitize_v0_stub);
                const uint32_t vacc = vu0.read_acc();
                uint32_t acc_op = vacc;
                if (!acc_sanitized) {
                    a.orr_16b(1u, vacc, vacc);
                    a.bl(impl.vu0_sanitize_v1_stub);
                    acc_op = 1u;
                }
                if (op_kind == 3u) a.fadd_4s(0u, acc_op, 0u);
                else               a.fsub_4s(0u, acc_op, 0u);
                break;
            }
            default: break;
        }

        if (fmac_killed) {
            if (!vu0_sticky_active) {
                a.eor_16b(29u, 29u, 29u);
                vu0_sticky_active = true;
            }
            a.movz_w(0u, static_cast<uint16_t>(dest * 16u));
            a.bl(impl.vu0_clamp_sticky_stub);
        } else {
            a.movz_w(0u, static_cast<uint16_t>(dest * 0x1111u));
            if (vu0_sticky_active) {
                a.bl(impl.vu0_finish_fmac_sticky_stub);
                vu0_sticky_active = false;
            } else {
                a.bl(impl.vu0_finish_fmac_stub);
            }
        }
        if (to_acc) {
            emit_vu0_store_result(true, 0u, dest);
            if (dest == 0xFu) acc_sanitized = true;
        } else if (fd != 0u) {
            emit_vu0_store_result(false, fd, dest);
            if (dest == 0xFu) vf_sanitized_mask |= (1u << fd);
        }
        Arm64Emitter::patch_cbz_cbnz(skip_null, a.cursor());
    }

    // Inline 4-lane ARM64 NEON VU0 COP2 VMAX / VMINI (exact sign-magnitude, no MAC/STATUS/FPCR touch)
    void emit_vu0_minmax(bool is_max, uint32_t src2_kind, uint32_t bc,
                         uint32_t fs, uint32_t ft, uint32_t fd, uint32_t dest) noexcept {
        if (fd == 0u || dest == 0u) return;
        vf_sanitized_mask &= ~(1u << fd);
        uint32_t* skip_null = a.cbz_x(REG_VU0);
        const uint32_t vfs = vu0.read_vf(fs, (src2_kind <= 1u) ? ft : 0xFFu);
        a.orr_16b(0u, vfs, vfs);
        if (src2_kind == 0u) {
            const uint32_t vft = vu0.read_vf(ft, fs);
            a.orr_16b(1u, vft, vft);
        } else if (src2_kind == 1u) {
            const uint32_t vft = vu0.read_vf(ft, fs);
            a.dup_4s_elem(1u, vft, bc);
        } else {
            a.ldr_w(0u, REG_VU0, offsetof(VuState, i));
            a.dup_4s_w(1u, 0u);
        }
        a.bl(is_max ? impl.vu0_max_stub : impl.vu0_min_stub);
        emit_vu0_store_result(false, fd, dest);
        Arm64Emitter::patch_cbz_cbnz(skip_null, a.cursor());
    }

    // Inline 4-lane ARM64 NEON VU0 COP2 VOPMULA / VOPMSUB (.xyz cross-product)
    void emit_vu0_opmul(bool is_sub, uint32_t fs, uint32_t ft, uint32_t fd, bool fmac_killed) noexcept {
        ensure_vu0_rz();
        uint32_t* skip_null = a.cbz_x(REG_VU0);
        const uint32_t vfs = vu0.read_vf(fs, ft);
        const uint32_t vft = vu0.read_vf(ft, fs);
        // V0 = {fs.y, fs.z, fs.x, fs.w}, V1 = {ft.z, ft.x, ft.y, ft.w}
        a.ins_s(0u, 0u, vfs, 1u);
        a.ins_s(0u, 1u, vfs, 2u);
        a.ins_s(0u, 2u, vfs, 0u);
        a.ins_s(0u, 3u, vfs, 3u);
        a.ins_s(1u, 0u, vft, 2u);
        a.ins_s(1u, 1u, vft, 0u);
        a.ins_s(1u, 2u, vft, 1u);
        a.ins_s(1u, 3u, vft, 3u);
        if ((vf_sanitized_mask & (1u << fs)) == 0u) a.bl(impl.vu0_sanitize_v0_stub);
        if ((vf_sanitized_mask & (1u << ft)) == 0u) a.bl(impl.vu0_sanitize_v1_stub);
        a.fmul_4s(0u, 0u, 1u);
        if (is_sub) {
            a.bl(impl.vu0_sanitize_v0_stub);
            const uint32_t vacc = vu0.read_acc();
            uint32_t acc_op = vacc;
            if (!acc_sanitized) {
                a.orr_16b(1u, vacc, vacc);
                a.bl(impl.vu0_sanitize_v1_stub);
                acc_op = 1u;
            }
            a.fsub_4s(0u, acc_op, 0u);
        }
        if (fmac_killed) {
            if (!vu0_sticky_active) {
                a.eor_16b(29u, 29u, 29u);
                vu0_sticky_active = true;
            }
            a.movz_w(0u, static_cast<uint16_t>(0xEu * 16u));
            a.bl(impl.vu0_clamp_sticky_stub);
        } else {
            a.movz_w(0u, static_cast<uint16_t>(0xEu * 0x1111u));
            if (vu0_sticky_active) {
                a.bl(impl.vu0_finish_fmac_sticky_stub);
                vu0_sticky_active = false;
            } else {
                a.bl(impl.vu0_finish_fmac_stub);
            }
        }
        if (!is_sub) {
            emit_vu0_store_result(true, 0u, 0xEu);
        } else if (fd != 0u) {
            emit_vu0_store_result(false, fd, 0xEu);
        }
        Arm64Emitter::patch_cbz_cbnz(skip_null, a.cursor());
    }

    void compile_cop2(uint32_t insn, uint32_t pc, bool fmac_killed = false) noexcept {
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rt = (insn >> 16) & 0x1Fu;
        const uint32_t rd = (insn >> 11) & 0x1Fu;
        const uint32_t fn = insn & 0x3Fu;

        if (rs == 0x01u) { // QMFC2 rt, fs (128-bit NEON VU0 -> GPR!)
            if (rt != 0u) {
                gpr.evict_reg(rt, false);
                uint32_t* skip = a.cbz_x(REG_VU0);
                const int cached = vu0.find_vf(rd);
                if (cached >= 0) {
                    a.str_q(static_cast<uint32_t>(cached), REG_STATE, rt * 16u);
                } else {
                    a.ldr_q(0u, REG_VU0, offsetof(VuState, vf) + rd * 16u);
                    a.str_q(0u, REG_STATE, rt * 16u);
                }
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
            }
            return;
        }
        if (rs == 0x05u) { // QMTC2 rt, fs (128-bit NEON GPR -> VU0!)
            if (rd != 0u) {
                vf_sanitized_mask &= ~(1u << rd);
                gpr.flush_reg(rt);
                const uint32_t dst_v = vu0.write_vf_full(rd, true);
                a.ldr_q(dst_v, REG_STATE, rt * 16u);
            }
            return;
        }
        if (rs == 0x02u) { // CFC2 (inline fastpaths for VI0..15, MAC=17, Q=22!)
            if (rt == 0u) return;
            if (rd == 0u) {
                a.movz_x(gpr.write(rt), 0u);
                return;
            }
            if (rd < 16u) {
                const uint32_t hrt = gpr.write(rt);
                a.movz_x(hrt, 0u);
                uint32_t* skip = a.cbz_x(REG_VU0);
                a.ldrsh_x_imm(hrt, REG_VU0, offsetof(VuState, vi) + rd * 2u);
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                return;
            }
            if (rd == 17u) { // MAC (16-bit unsigned, sign-extended == zero-extended)
                const uint32_t hrt = gpr.write(rt);
                a.movz_x(hrt, 0u);
                uint32_t* skip = a.cbz_x(REG_VU0);
                a.ldr_w(hrt, REG_VU0, offsetof(VuState, mac));
                a.and_w_imm(hrt, hrt, 0xFFFFu, 0u);
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                return;
            }
            if (rd == 22u) { // Q (32-bit sign-extended; flush any pending VU0 micro q_delay first)
                const uint32_t hrt = gpr.write(rt);
                a.movz_x(hrt, 0u);
                uint32_t* skip = a.cbz_x(REG_VU0);
                emit_vu0_flush_q_delay();
                a.ldrsw(hrt, REG_VU0, offsetof(VuState, q));
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                return;
            }
            ensure_host_rn();
            vu0.flush_all(true);
            reset_vu0_tracking_on_call();
            const uint32_t lm = gpr.live_mask();
            emit_save_live_regs(a, lm);
            a.mov_x(0u, REG_STATE);
            a.mov_imm32(1u, rd);
            emit_call(&EeInterp::jit_cop2_cfc2);
            emit_restore_live_regs(a, lm);
            const uint32_t hrt = gpr.write(rt);
            a.sxtw(hrt, 0u);
            return;
        }
        if (rs == 0x06u) { // CTC2 (inline fastpaths for VI1..15, Q=22!)
            if (rd == 0u || rd == 17u) return;
            if (rd < 16u) {
                const uint32_t hrt = gpr.read(rt);
                uint32_t* skip = a.cbz_x(REG_VU0);
                a.strh_imm(hrt, REG_VU0, offsetof(VuState, vi) + rd * 2u);
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                return;
            }
            if (rd == 22u) {
                const uint32_t hrt = gpr.read(rt);
                uint32_t* skip = a.cbz_x(REG_VU0);
                a.str_w(hrt, REG_VU0, offsetof(VuState, q));
                a.str_w(XZR, REG_VU0, offsetof(VuState, q_delay));
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                return;
            }
            ensure_host_rn();
            vu0.flush_all(true);
            reset_vu0_tracking_on_call();
            const uint32_t hrt = gpr.read(rt);
            a.mov_w(2u, hrt);
            const uint32_t lm = gpr.live_mask();
            emit_save_live_regs(a, lm);
            a.mov_x(0u, REG_STATE);
            a.mov_imm32(1u, rd);
            emit_call(&EeInterp::jit_cop2_ctc2);
            emit_restore_live_regs(a, lm);
            return;
        }
        if (rs >= 0x10u) {
            const uint32_t dest = (insn >> 21) & 0xFu;
            const uint32_t ft   = rt;
            const uint32_t fs   = rd;
            const uint32_t fd   = (insn >> 6) & 0x1Fu;

            // 1. Lower Special1 integer ops (0x30..0x35: VIADD/VISUB/VIADDI/VIAND/VIOR)
            if (fn >= 0x30u && fn <= 0x35u && fn != 0x33u) {
                const uint32_t is = fs & 0xFu;
                const uint32_t it = ft & 0xFu;
                const uint32_t id = fd & 0xFu;
                const uint32_t dst_vi = (fn == 0x32u) ? it : id;
                if (dst_vi == 0u) return;
                uint32_t* skip = a.cbz_x(REG_VU0);
                if (is == 0u) a.movz_w(0u, 0u);
                else a.ldrh_imm(0u, REG_VU0, offsetof(VuState, vi) + is * 2u);
                if (fn == 0x32u) {
                    const uint32_t raw5 = fd & 0x1Fu;
                    const int32_t imm5 = (raw5 & 0x10u) ? static_cast<int32_t>(raw5 | 0xFFFFFFE0u)
                                                        : static_cast<int32_t>(raw5);
                    a.add_w_simm(0u, 0u, imm5, 1u);
                } else {
                    if (it == 0u) a.movz_w(1u, 0u);
                    else a.ldrh_imm(1u, REG_VU0, offsetof(VuState, vi) + it * 2u);
                    switch (fn) {
                        case 0x30u: a.add_w(0u, 0u, 1u); break;
                        case 0x31u: a.sub_w(0u, 0u, 1u); break;
                        case 0x34u: a.and_w(0u, 0u, 1u); break;
                        case 0x35u: a.orr_w(0u, 0u, 1u); break;
                        default: break;
                    }
                }
                a.strh_imm(0u, REG_VU0, offsetof(VuState, vi) + dst_vi * 2u);
                Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                return;
            }

            // 2. Special1 upper ops (fn < 0x30)
            if (fn < 0x30u) {
                switch (fn) {
                    case 0x00: case 0x01: case 0x02: case 0x03: emit_vu0_fmac(0u, 1u, fn & 3u, false, fs, ft, fd, dest, fmac_killed); return; // VADDbc
                    case 0x04: case 0x05: case 0x06: case 0x07: emit_vu0_fmac(1u, 1u, fn & 3u, false, fs, ft, fd, dest, fmac_killed); return; // VSUBbc
                    case 0x08: case 0x09: case 0x0A: case 0x0B: emit_vu0_fmac(3u, 1u, fn & 3u, false, fs, ft, fd, dest, fmac_killed); return; // VMADDbc
                    case 0x0C: case 0x0D: case 0x0E: case 0x0F: emit_vu0_fmac(4u, 1u, fn & 3u, false, fs, ft, fd, dest, fmac_killed); return; // VMSUBbc
                    case 0x10: case 0x11: case 0x12: case 0x13: emit_vu0_minmax(true,  1u, fn & 3u, fs, ft, fd, dest); return; // VMAXbc
                    case 0x14: case 0x15: case 0x16: case 0x17: emit_vu0_minmax(false, 1u, fn & 3u, fs, ft, fd, dest); return; // VMINIbc
                    case 0x18: case 0x19: case 0x1A: case 0x1B: emit_vu0_fmac(2u, 1u, fn & 3u, false, fs, ft, fd, dest, fmac_killed); return; // VMULbc
                    case 0x1C: emit_vu0_fmac(2u, 2u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMULq
                    case 0x1D: emit_vu0_minmax(true,  2u, 0u, fs, ft, fd, dest); return;   // VMAXi
                    case 0x1E: emit_vu0_fmac(2u, 3u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMULi
                    case 0x1F: emit_vu0_minmax(false, 2u, 0u, fs, ft, fd, dest); return;   // VMINIi
                    case 0x20: emit_vu0_fmac(0u, 2u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VADDq
                    case 0x21: emit_vu0_fmac(3u, 2u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMADDq
                    case 0x22: emit_vu0_fmac(0u, 3u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VADDi
                    case 0x23: emit_vu0_fmac(3u, 3u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMADDi
                    case 0x24: emit_vu0_fmac(1u, 2u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VSUBq
                    case 0x25: emit_vu0_fmac(4u, 2u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMSUBq
                    case 0x26: emit_vu0_fmac(1u, 3u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VSUBi
                    case 0x27: emit_vu0_fmac(4u, 3u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMSUBi
                    case 0x28: emit_vu0_fmac(0u, 0u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VADD
                    case 0x29: emit_vu0_fmac(3u, 0u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMADD
                    case 0x2A: emit_vu0_fmac(2u, 0u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMUL
                    case 0x2B: emit_vu0_minmax(true,  0u, 0u, fs, ft, fd, dest); return;   // VMAX
                    case 0x2C: emit_vu0_fmac(1u, 0u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VSUB
                    case 0x2D: emit_vu0_fmac(4u, 0u, 0u, false, fs, ft, fd, dest, fmac_killed); return; // VMSUB
                    case 0x2E: emit_vu0_opmul(true, fs, ft, fd, fmac_killed); return;      // VOPMSUB
                    case 0x2F: emit_vu0_minmax(false, 0u, 0u, fs, ft, fd, dest); return;   // VMINI
                    default: break;
                }
            }

            // 3. Special2 ops (fn >= 0x3C)
            if (fn >= 0x3Cu) {
                const uint32_t sp2 = (fd << 2) | (fn & 3u);
                switch (sp2) {
                    case 0x00: case 0x01: case 0x02: case 0x03: emit_vu0_fmac(0u, 1u, sp2 & 3u, true, fs, ft, 0u, dest, fmac_killed); return; // VADDAbc
                    case 0x04: case 0x05: case 0x06: case 0x07: emit_vu0_fmac(1u, 1u, sp2 & 3u, true, fs, ft, 0u, dest, fmac_killed); return; // VSUBAbc
                    case 0x08: case 0x09: case 0x0A: case 0x0B: emit_vu0_fmac(3u, 1u, sp2 & 3u, true, fs, ft, 0u, dest, fmac_killed); return; // VMADDAbc
                    case 0x0C: case 0x0D: case 0x0E: case 0x0F: emit_vu0_fmac(4u, 1u, sp2 & 3u, true, fs, ft, 0u, dest, fmac_killed); return; // VMSUBAbc
                    case 0x18: case 0x19: case 0x1A: case 0x1B: emit_vu0_fmac(2u, 1u, sp2 & 3u, true, fs, ft, 0u, dest, fmac_killed); return; // VMULAbc
                    case 0x1C: emit_vu0_fmac(2u, 2u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMULAq
                    case 0x1D: { // VABS (bit-exact & 0x7FFFFFFF, no subnormal flush, no MAC/STATUS)
                        if (ft == 0u || dest == 0u) return;
                        vf_sanitized_mask &= ~(1u << ft);
                        uint32_t* skip = a.cbz_x(REG_VU0);
                        const uint32_t vfs = vu0.read_vf(fs);
                        a.mov_imm32(0u, 0x7FFFFFFFu);
                        a.dup_4s_w(1u, 0u);
                        a.and_16b(0u, vfs, 1u);
                        emit_vu0_store_result(false, ft, dest);
                        Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                        return;
                    }
                    case 0x1E: emit_vu0_fmac(2u, 3u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMULAi
                    case 0x20: emit_vu0_fmac(0u, 2u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VADDAq
                    case 0x21: emit_vu0_fmac(3u, 2u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMADDAq
                    case 0x22: emit_vu0_fmac(0u, 3u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VADDAi
                    case 0x23: emit_vu0_fmac(3u, 3u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMADDAi
                    case 0x24: emit_vu0_fmac(1u, 2u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VSUBAq
                    case 0x25: emit_vu0_fmac(4u, 2u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMSUBAq
                    case 0x26: emit_vu0_fmac(1u, 3u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VSUBAi
                    case 0x27: emit_vu0_fmac(4u, 3u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMSUBAi
                    case 0x28: emit_vu0_fmac(0u, 0u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VADDA
                    case 0x29: emit_vu0_fmac(3u, 0u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMADDA
                    case 0x2A: emit_vu0_fmac(2u, 0u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMULA
                    case 0x2C: emit_vu0_fmac(1u, 0u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VSUBA
                    case 0x2D: emit_vu0_fmac(4u, 0u, 0u, true, fs, ft, 0u, dest, fmac_killed); return; // VMSUBA
                    case 0x2E: emit_vu0_opmul(false, fs, ft, 0u, fmac_killed); return;         // VOPMULA
                    case 0x2F: return;                                                         // VNOP
                    case 0x30: { // VMOVE
                        if (ft == 0u || dest == 0u) return;
                        if (dest == 0xFu && (vf_sanitized_mask & (1u << fs))) vf_sanitized_mask |= (1u << ft);
                        else vf_sanitized_mask &= ~(1u << ft);
                        uint32_t* skip = a.cbz_x(REG_VU0);
                        const uint32_t vfs = vu0.read_vf(fs);
                        a.orr_16b(0u, vfs, vfs);
                        emit_vu0_store_result(false, ft, dest);
                        Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                        return;
                    }
                    case 0x31: { // VMR32
                        if (ft == 0u || dest == 0u) return;
                        if (dest == 0xFu && (vf_sanitized_mask & (1u << fs))) vf_sanitized_mask |= (1u << ft);
                        else vf_sanitized_mask &= ~(1u << ft);
                        uint32_t* skip = a.cbz_x(REG_VU0);
                        const uint32_t vfs = vu0.read_vf(fs);
                        a.ext_16b(0u, vfs, vfs, 4u);
                        emit_vu0_store_result(false, ft, dest);
                        Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                        return;
                    }
                    case 0x3B: { // VWAITQ
                        uint32_t* skip = a.cbz_x(REG_VU0);
                        emit_vu0_flush_q_delay();
                        Arm64Emitter::patch_cbz_cbnz(skip, a.cursor());
                        q_delay_flushed = true;
                        return;
                    }
                    default: break;
                }
            }

            // Rare COP2 ops (VCALLMS/VCALLMSR/VDIV/VSQRT/VRSQRT/VCLIPw/VITOF/VFTOI/VLQI/VSQI/VR*)
            ensure_host_rn();
            vu0.flush_all(true);
            reset_vu0_tracking_on_call();
            const uint32_t lm = gpr.live_mask();
            emit_save_live_regs(a, lm);
            a.mov_x(0u, REG_STATE);
            a.mov_imm32(1u, insn);
            emit_call(&EeInterp::jit_cop2_macro);
            emit_restore_live_regs(a, lm);
            return;
        }
        emit_fallback(insn, pc);
    }

    void compile_mmi(uint32_t insn, uint32_t pc) noexcept {
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rt = (insn >> 16) & 0x1Fu;
        const uint32_t rd = (insn >> 11) & 0x1Fu;
        const uint32_t sa = (insn >> 6) & 0x1Fu;
        const uint32_t fn = insn & 0x3Fu;

        auto prep_neon_bin = [&]() {
            gpr.flush_reg(rs);
            gpr.flush_reg(rt);
            gpr.evict_reg(rd, false);
            a.ldr_q(0u, REG_STATE, rs * 16u);
            a.ldr_q(1u, REG_STATE, rt * 16u);
        };
        auto finish_neon = [&]() {
            if (rd != 0u) a.str_q(0u, REG_STATE, rd * 16u);
        };

        switch (fn) {
            case 0x00: // MADD
            case 0x01: // MADDU
            case 0x20: // MADD1
            case 0x21: { // MADDU1
                const bool is1 = (fn >= 0x20u);
                const bool is_signed = ((fn & 1u) == 0u);
                const uint32_t off_lo = is1 ? offsetof(EeState, lo1) : offsetof(EeState, lo);
                const uint32_t off_hi = is1 ? offsetof(EeState, hi1) : offsetof(EeState, hi);
                const uint32_t hrs = gpr.read(rs);
                const uint32_t hrt = gpr.read(rt);
                if (is_signed) a.smull(0u, hrs, hrt);
                else           a.umull(0u, hrs, hrt);
                a.ldr_w(1u, REG_STATE, off_lo);
                a.ldr_w(2u, REG_STATE, off_hi);
                a.orr_x(1u, 1u, 2u, 32u); // X1 = (hi[31:0] << 32) | lo[31:0]
                a.add_x(0u, 1u, 0u);
                a.sxtw(1u, 0u);
                a.asr_x_imm(2u, 0u, 32u);
                a.str_x(1u, REG_STATE, off_lo);
                a.str_x(2u, REG_STATE, off_hi);
                if (rd != 0u) a.mov_x(gpr.write(rd), 1u);
                return;
            }
            case 0x10: // MFHI1
                if (rd != 0u) a.ldr_x(gpr.write(rd), REG_STATE, offsetof(EeState, hi1));
                return;
            case 0x11: // MTHI1
                a.str_x(gpr.read(rs), REG_STATE, offsetof(EeState, hi1));
                return;
            case 0x12: // MFLO1
                if (rd != 0u) a.ldr_x(gpr.write(rd), REG_STATE, offsetof(EeState, lo1));
                return;
            case 0x13: // MTLO1
                a.str_x(gpr.read(rs), REG_STATE, offsetof(EeState, lo1));
                return;
            case 0x18: // MULT1
            case 0x19: { // MULTU1
                const uint32_t hrs = gpr.read(rs);
                const uint32_t hrt = gpr.read(rt);
                if (fn == 0x18u) a.smull(0u, hrs, hrt);
                else             a.umull(0u, hrs, hrt);
                a.sxtw(1u, 0u);
                a.asr_x_imm(2u, 0u, 32u);
                a.str_x(1u, REG_STATE, offsetof(EeState, lo1));
                a.str_x(2u, REG_STATE, offsetof(EeState, hi1));
                if (rd != 0u) a.mov_x(gpr.write(rd), 1u);
                return;
            }
            case 0x08: { // MMI0 (NEON)
                switch (sa) {
                    case 0x00: prep_neon_bin(); a.add_v(2u, 0u, 0u, 1u); finish_neon(); return;   // PADDW
                    case 0x01: prep_neon_bin(); a.sub_v(2u, 0u, 0u, 1u); finish_neon(); return;   // PSUBW
                    case 0x02: prep_neon_bin(); a.cmgt_v(2u, 0u, 0u, 1u); finish_neon(); return;  // PCGTW
                    case 0x03: prep_neon_bin(); a.smax_v(2u, 0u, 0u, 1u); finish_neon(); return;  // PMAXW
                    case 0x04: prep_neon_bin(); a.add_v(1u, 0u, 0u, 1u); finish_neon(); return;   // PADDH
                    case 0x05: prep_neon_bin(); a.sub_v(1u, 0u, 0u, 1u); finish_neon(); return;   // PSUBH
                    case 0x06: prep_neon_bin(); a.cmgt_v(1u, 0u, 0u, 1u); finish_neon(); return;  // PCGTH
                    case 0x07: prep_neon_bin(); a.smax_v(1u, 0u, 0u, 1u); finish_neon(); return;  // PMAXH
                    case 0x08: prep_neon_bin(); a.add_v(0u, 0u, 0u, 1u); finish_neon(); return;   // PADDB
                    case 0x09: prep_neon_bin(); a.sub_v(0u, 0u, 0u, 1u); finish_neon(); return;   // PSUBB
                    case 0x0A: prep_neon_bin(); a.cmgt_v(0u, 0u, 0u, 1u); finish_neon(); return;  // PCGTB
                    case 0x10: prep_neon_bin(); a.sqadd_v(2u, 0u, 0u, 1u); finish_neon(); return; // PADDSW
                    case 0x11: prep_neon_bin(); a.sqsub_v(2u, 0u, 0u, 1u); finish_neon(); return; // PSUBSW
                    case 0x12: prep_neon_bin(); a.zip1(2u, 0u, 1u, 0u); finish_neon(); return;    // PEXTLW [rt, rs]
                    case 0x14: prep_neon_bin(); a.sqadd_v(1u, 0u, 0u, 1u); finish_neon(); return; // PADDSH
                    case 0x15: prep_neon_bin(); a.sqsub_v(1u, 0u, 0u, 1u); finish_neon(); return; // PSUBSH
                    case 0x16: prep_neon_bin(); a.zip1(1u, 0u, 1u, 0u); finish_neon(); return;    // PEXTLH
                    case 0x18: prep_neon_bin(); a.sqadd_v(0u, 0u, 0u, 1u); finish_neon(); return; // PADDSB
                    case 0x19: prep_neon_bin(); a.sqsub_v(0u, 0u, 0u, 1u); finish_neon(); return; // PSUBSB
                    case 0x1A: prep_neon_bin(); a.zip1(0u, 0u, 1u, 0u); finish_neon(); return;    // PEXTLB
                    default: emit_fallback(insn, pc); return;
                }
            }
            case 0x28: { // MMI1 (NEON)
                switch (sa) {
                    case 0x02: prep_neon_bin(); a.cmeq_v(2u, 0u, 0u, 1u); finish_neon(); return;  // PCEQW
                    case 0x03: prep_neon_bin(); a.smin_v(2u, 0u, 0u, 1u); finish_neon(); return;  // PMINW
                    case 0x06: prep_neon_bin(); a.cmeq_v(1u, 0u, 0u, 1u); finish_neon(); return;  // PCEQH
                    case 0x07: prep_neon_bin(); a.smin_v(1u, 0u, 0u, 1u); finish_neon(); return;  // PMINH
                    case 0x0A: prep_neon_bin(); a.cmeq_v(0u, 0u, 0u, 1u); finish_neon(); return;  // PCEQB
                    case 0x10: prep_neon_bin(); a.uqadd_v(2u, 0u, 0u, 1u); finish_neon(); return; // PADDUW
                    case 0x11: prep_neon_bin(); a.uqsub_v(2u, 0u, 0u, 1u); finish_neon(); return; // PSUBUW
                    case 0x12: prep_neon_bin(); a.zip2(2u, 0u, 1u, 0u); finish_neon(); return;    // PEXTUW [rt, rs]
                    case 0x14: prep_neon_bin(); a.uqadd_v(1u, 0u, 0u, 1u); finish_neon(); return; // PADDUH
                    case 0x15: prep_neon_bin(); a.uqsub_v(1u, 0u, 0u, 1u); finish_neon(); return; // PSUBUH
                    case 0x16: prep_neon_bin(); a.zip2(1u, 0u, 1u, 0u); finish_neon(); return;    // PEXTUH
                    case 0x18: prep_neon_bin(); a.uqadd_v(0u, 0u, 0u, 1u); finish_neon(); return; // PADDUB
                    case 0x19: prep_neon_bin(); a.uqsub_v(0u, 0u, 0u, 1u); finish_neon(); return; // PSUBUB
                    case 0x1A: prep_neon_bin(); a.zip2(0u, 0u, 1u, 0u); finish_neon(); return;    // PEXTUB
                    default: emit_fallback(insn, pc); return;
                }
            }
            case 0x09: { // MMI2 (NEON)
                switch (sa) {
                    case 0x08: // PMFHI (hi, hi1 are contiguous!)
                        if (rd != 0u) {
                            gpr.evict_reg(rd, false);
                            a.ldr_q(0u, REG_STATE, offsetof(EeState, hi));
                            a.str_q(0u, REG_STATE, rd * 16u);
                        }
                        return;
                    case 0x09: // PMFLO (lo, lo1 are contiguous!)
                        if (rd != 0u) {
                            gpr.evict_reg(rd, false);
                            a.ldr_q(0u, REG_STATE, offsetof(EeState, lo));
                            a.str_q(0u, REG_STATE, rd * 16u);
                        }
                        return;
                    case 0x0E: prep_neon_bin(); a.zip1(3u, 0u, 1u, 0u); finish_neon(); return; // PCPYLD: {rt.lo, rs.lo}
                    case 0x12: prep_neon_bin(); a.and_16b(0u, 0u, 1u); finish_neon(); return;  // PAND
                    case 0x13: prep_neon_bin(); a.eor_16b(0u, 0u, 1u); finish_neon(); return;  // PXOR
                    default: emit_fallback(insn, pc); return;
                }
            }
            case 0x29: { // MMI3 (NEON)
                switch (sa) {
                    case 0x08: // PMTHI
                        gpr.flush_reg(rs);
                        a.ldr_q(0u, REG_STATE, rs * 16u);
                        a.str_q(0u, REG_STATE, offsetof(EeState, hi));
                        return;
                    case 0x09: // PMTLO
                        gpr.flush_reg(rs);
                        a.ldr_q(0u, REG_STATE, rs * 16u);
                        a.str_q(0u, REG_STATE, offsetof(EeState, lo));
                        return;
                    case 0x0E: prep_neon_bin(); a.zip2(3u, 0u, 0u, 1u); finish_neon(); return; // PCPYUD: {rs.hi, rt.hi} !!
                    case 0x12: prep_neon_bin(); a.orr_16b(0u, 0u, 1u); finish_neon(); return;  // POR
                    case 0x13: prep_neon_bin(); a.orr_16b(0u, 0u, 1u); a.mvn_16b(0u, 0u); finish_neon(); return; // PNOR
                    default: emit_fallback(insn, pc); return;
                }
            }
            case 0x34: case 0x36: case 0x37: { // PSLLH, PSRLH, PSRAH
                const uint32_t sh = sa & 15u;
                gpr.flush_reg(rt);
                gpr.evict_reg(rd, false);
                a.ldr_q(0u, REG_STATE, rt * 16u);
                if (sh != 0u) {
                    if (fn == 0x34u)      a.shl_v_imm(16u + sh, 0u, 0u);
                    else if (fn == 0x36u) a.ushr_v_imm(32u - sh, 0u, 0u);
                    else                  a.sshr_v_imm(32u - sh, 0u, 0u);
                }
                finish_neon();
                return;
            }
            case 0x3C: case 0x3E: case 0x3F: { // PSLLW, PSRLW, PSRAW
                const uint32_t sh = sa & 31u;
                gpr.flush_reg(rt);
                gpr.evict_reg(rd, false);
                a.ldr_q(0u, REG_STATE, rt * 16u);
                if (sh != 0u) {
                    if (fn == 0x3Cu)      a.shl_v_imm(32u + sh, 0u, 0u);
                    else if (fn == 0x3Eu) a.ushr_v_imm(64u - sh, 0u, 0u);
                    else                  a.sshr_v_imm(64u - sh, 0u, 0u);
                }
                finish_neon();
                return;
            }
            default:
                emit_fallback(insn, pc);
                return;
        }
    }

    // Emit static exit with direct block chaining!
    void emit_static_exit(uint32_t target_pc, uint32_t add_cycles, uint32_t add_insns) noexcept {
        if (add_cycles > 0u) {
            a.add_x_imm(REG_CYCLE, REG_CYCLE, add_cycles);
            a.subs_x_imm(REG_BUDGET, REG_BUDGET, add_cycles);
        } else {
            a.cmp_x_imm(REG_BUDGET, 0u);
        }
        if (add_insns > 0u) {
            a.add_x_imm(REG_INSNS, REG_INSNS, add_insns);
        }

        // Verified idle-spin exit (e.g. SLUS_214.26 VBlank spin at 0x0035CBD0):
        // return to run_ee_span immediately after 1 iteration for deterministic cycle fast-forward!
        if (impl.idle_spin_pc != 0u && target_pc == impl.idle_spin_pc) {
            a.movz_w(0u, 1u);
            a.strb_imm(0u, REG_STATE, offsetof(EeState, exit_requested));
            a.mov_imm32(0u, target_pc);
            a.b(impl.exit_trampoline);
            return;
        }

        // If budget <= 0 -> exit via unlinked stub (sets W0=target_pc -> exit_trampoline)
        uint32_t* br_budget = a.b_cond(COND_LE);
        // Check flags word (in_delay_slot|irq_pending|halted|exit_requested)
        // OR'd with host-side atomic async_exit_requested (written by MTVU/VIF1/GS).
        a.ldr_w(1u, REG_STATE, offsetof(EeState, in_delay_slot));
        a.ldr_w(2u, REG_STATE, offsetof(EeState, async_exit_requested));
        a.orr_w(1u, 1u, 2u);
        uint32_t* br_flags = a.cbnz_w(1u);

        // Patchable static link slot
        const bool can_link = Memory::is_main_ram_va(target_pc) && target_pc < EE_RAM_SIZE && ((target_pc & 3u) == 0u);
        uint32_t* link_slot = a.b(); // patched to target_block if linked, or unlinked_stub

        // Defer unlinked exit stub
        ColdStub cs{};
        cs.kind          = ColdKind::UnlinkedExit;
        cs.branch_in     = br_budget;
        cs.resume_addr   = br_flags; // reuse field to patch second branch to same stub!
        cs.dst_or_val_reg = can_link ? 1u : 0u;
        cs.addr_reg      = 0u;
        cs.guest_pc_next = target_pc;
        // Store link_slot pointer via new_links (patched once cold stub is emitted)
        cs.cycles_so_far = static_cast<uint32_t>(new_links.size());
        new_links.push_back(LinkSite{
            link_slot, nullptr, nullptr, nullptr, 0u, target_pc,
            (target_pc & EE_RAM_MASK) >> CODE_PAGE_SHIFT
        });
        cold.push_back(cs);
    }

    // Emit inline per-site fast indirect dispatch (target PC in W0, upper 32 bits zero)
    // with L1-resident 1-entry target cache (avoids 32 MiB flat_dispatch D-cache/TLB misses
    // on monomorphic JALR and hot JR $ra returns while keeping per-site ARM64 BR X4 prediction!).
    void emit_indirect_exit(uint32_t add_cycles, uint32_t add_insns) noexcept {
        if (add_cycles > 0u) {
            a.add_x_imm(REG_CYCLE, REG_CYCLE, add_cycles);
            a.subs_x_imm(REG_BUDGET, REG_BUDGET, add_cycles);
        } else {
            a.cmp_x_imm(REG_BUDGET, 0u);
        }
        if (add_insns > 0u) {
            a.add_x_imm(REG_INSNS, REG_INSNS, add_insns);
        }
        uint32_t* br_budget = a.b_cond(COND_LE);
        a.ldr_w(1u, REG_STATE, offsetof(EeState, in_delay_slot));
        a.ldr_w(2u, REG_STATE, offsetof(EeState, async_exit_requested));
        a.orr_w(1u, 1u, 2u);
        uint32_t* br_flags  = a.cbnz_w(1u);
        a.tst_w_imm(0u, 0xFE000003u, 1u);
        uint32_t* br_range  = a.b_cond(COND_NE);
        a.ldr_x(1u, REG_STATE, offsetof(EeState, global_code_gen_ptr));
        a.ldr_x(1u, 1u, 0u);
        a.ldr_x(2u, SP, STACK_OFF_GLOBALGEN);
        a.cmp_x(1u, 2u);
        uint32_t* br_gen    = a.b_cond(COND_NE);

        uint32_t* br_miss   = nullptr;
        if (impl.next_ind_slot < EeJit::Impl::kIndCacheSlots) {
            const uint32_t slot     = impl.next_ind_slot++;
            const uint32_t slot_off = EeJit::Impl::kIndCacheByteOff + slot * 8u;
            impl.tables.ind_cache[slot] = EeJit::Impl::kIndCacheEmpty;

            // Fast 1-entry per-site cache hit (single L1 load via REG_HASJIT, zero flat_dispatch probe)
            a.ldr_x(3u, REG_HASJIT, slot_off);
            a.cmp_w(0u, 3u);
            uint32_t* br_ic_miss = a.b_cond(COND_NE);
            a.add_x_lsr(4u, REG_CODEBUF, 3u, 32u);
            a.br(4u);

            // Cache miss: probe flat_dispatch and update RW cache slot (zero W^X toggle)
            Arm64Emitter::patch_b_cond(br_ic_miss, a.cursor());
            a.mov_w(0u, 0u); // guarantee zero-extension of W0 into X0
            a.ldr_w_reg(4u, REG_DISPATCH, 0u, false); // W4 = flat_dispatch[pc >> 2] (0 = miss/hook/idle)
            br_miss = a.cbz_w(4u);
            a.orr_x(3u, 0u, 4u, 32u);
            a.str_x(3u, REG_HASJIT, slot_off);
            a.add_x(4u, REG_CODEBUF, 4u);
            a.br(4u);
        } else {
            a.ldr_w_reg(4u, REG_DISPATCH, 0u, false); // W4 = flat_dispatch[pc >> 2] (0 = miss/hook/idle)
            br_miss = a.cbz_w(4u);
            a.add_x(4u, REG_CODEBUF, 4u);
            a.br(4u);
        }

        // Local 1-insn miss trampoline (B has ±128 MiB range across entire 64 MiB JIT arena!)
        uint32_t* miss_pad = a.cursor();
        Arm64Emitter::patch_b_cond(br_budget, miss_pad);
        Arm64Emitter::patch_cbz_cbnz(br_flags, miss_pad);
        Arm64Emitter::patch_b_cond(br_range, miss_pad);
        Arm64Emitter::patch_b_cond(br_gen, miss_pad);
        Arm64Emitter::patch_cbz_cbnz(br_miss, miss_pad);
        a.b(impl.exit_trampoline);
    }

    // Emit conditional evaluation into W0 (1 = taken, 0 = not taken).
    void emit_branch_cond_to_w0(uint32_t insn) noexcept {
        const uint32_t op = (insn >> 26) & 0x3Fu;
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rt = (insn >> 16) & 0x1Fu;

        switch (op) {
            case 0x04: case 0x14: { // BEQ / BEQL
                const uint32_t hrs = gpr.read(rs);
                const uint32_t hrt = gpr.read(rt);
                a.cmp_x(hrs, hrt);
                a.cset_w(0u, COND_EQ);
                return;
            }
            case 0x05: case 0x15: { // BNE / BNEL
                const uint32_t hrs = gpr.read(rs);
                const uint32_t hrt = gpr.read(rt);
                a.cmp_x(hrs, hrt);
                a.cset_w(0u, COND_NE);
                return;
            }
            case 0x06: case 0x16: { // BLEZ / BLEZL
                const uint32_t hrs = gpr.read(rs);
                a.cmp_x(hrs, XZR);
                a.cset_w(0u, COND_LE);
                return;
            }
            case 0x07: case 0x17: { // BGTZ / BGTZL
                const uint32_t hrs = gpr.read(rs);
                a.cmp_x(hrs, XZR);
                a.cset_w(0u, COND_GT);
                return;
            }
            case 0x01: { // BLTZ/BGEZ (+L/+AL/+ALL)
                const uint32_t hrs = gpr.read(rs);
                a.cmp_x(hrs, XZR);
                a.cset_w(0u, (rt & 1u) ? COND_GE : COND_LT);
                return;
            }
            case 0x10: { // BC0*
                a.mov_imm32(0u, (rt & 1u) ? 1u : 0u);
                return;
            }
            case 0x11: { // BC1*
                a.ldr_w(1u, REG_STATE, offsetof(EeState, fcr31));
                a.tst_w_imm(1u, 0x00800000u, 2u);
                a.cset_w(0u, (rt & 1u) ? COND_NE : COND_EQ);
                return;
            }
            case 0x12: { // BC2*
                a.movz_w(0u, 0u);
                uint32_t* null_skip = a.cbz_x(REG_VU0);
                a.ldr_w(1u, REG_VU0, offsetof(VuState, vpu_stat));
                a.and_w_imm(1u, 1u, 1u, 2u);
                a.ldrb_imm(2u, REG_VU0, offsetof(VuState, running));
                a.orr_w(0u, 1u, 2u);
                Arm64Emitter::patch_cbz_cbnz(null_skip, a.cursor());
                a.cmp_w_imm(0u, 0u);
                a.cset_w(0u, (rt & 1u) ? COND_NE : COND_EQ);
                return;
            }
            default:
                a.movz_w(0u, 0u);
                return;
        }
    }

    // Compile branch + delay slot at block end
    void compile_branch_and_delay(uint32_t insn, uint32_t pc, uint32_t delay_insn) noexcept {
        const uint32_t op = (insn >> 26) & 0x3Fu;
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rt = (insn >> 16) & 0x1Fu;
        const uint32_t rd = (insn >> 11) & 0x1Fu;
        const uint32_t fn = insn & 0x3Fu;
        const int32_t  rel = static_cast<int32_t>(static_cast<int16_t>(insn & 0xFFFFu)) << 2;
        const uint32_t rel_target = pc + 4u + static_cast<uint32_t>(rel);
        const uint32_t fallthrough = pc + 8u;

        // 1. Unconditional static jump: J / JAL
        if (op == 0x02u || op == 0x03u) {
            const uint32_t target = ((pc + 4u) & 0xF0000000u) | ((insn & 0x03FFFFFFu) << 2);
            if (op == 0x03u) { // JAL
                a.mov_imm64(gpr.write(31u), static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(fallthrough))));
            }
            in_delay_slot = true;
            if (delay_insn != 0u && !is_branch_insn(delay_insn) && !is_block_terminating_non_branch(delay_insn)) {
                compile_non_branch(delay_insn, pc + 4u);
            } else if (delay_insn != 0u) {
                emit_fallback(delay_insn, pc + 4u);
            }
            in_delay_slot = false;
            flush_all_caches(true);
            emit_static_exit(target, cycles + 2u, insns + 2u);
            return;
        }

        // 2. Unconditional indirect jump: JR / JALR
        if (op == 0x00u && (fn == 0x08u || fn == 0x09u)) {
            const uint32_t hrs = gpr.read(rs);
            if (fn == 0x08u && delay_insn == 0u) {
                // Fast path for JR $ra; NOP — keep target in W0 across flush_all (zero stack spill!)
                a.mov_w(0u, hrs);
                flush_all_caches(true);
            } else if (delay_insn == 0u || is_pure_int_alu_no_w6(delay_insn)) {
                // Keep target in W6 across link write + pure-ALU delay slot (zero stack spill/load stall!)
                a.mov_w(6u, hrs);
                if (fn == 0x09u && rd != 0u) {
                    a.mov_imm64(gpr.write(rd), static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(fallthrough))));
                }
                if (delay_insn != 0u) {
                    in_delay_slot = true;
                    compile_non_branch(delay_insn, pc + 4u);
                    in_delay_slot = false;
                }
                flush_all_caches(true);
                a.mov_w(0u, 6u);
            } else {
                a.str_w(hrs, SP, STACK_OFF_TARGET); // save target BEFORE delay slot or link write!
                if (fn == 0x09u && rd != 0u) {
                    a.mov_imm64(gpr.write(rd), static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(fallthrough))));
                }
                in_delay_slot = true;
                if (delay_insn != 0u && !is_branch_insn(delay_insn) && !is_block_terminating_non_branch(delay_insn)) {
                    compile_non_branch(delay_insn, pc + 4u);
                } else if (delay_insn != 0u) {
                    emit_fallback(delay_insn, pc + 4u);
                }
                in_delay_slot = false;
                flush_all_caches(true);
                a.ldr_w(0u, SP, STACK_OFF_TARGET);
            }
            emit_indirect_exit(cycles + 2u, insns + 2u);
            return;
        }

        // 3. Always-taken unconditional relative branches: B (BEQ $r,$r), BEQL $r,$r,
        //    BLEZ/BLEZL $zero, BGEZ/BGEZL/BGEZAL/BGEZALL $zero — single static exit, zero stack spill!
        const bool always_taken_rel =
            ((op == 0x04u || op == 0x14u) && rs == rt) ||
            ((op == 0x06u || op == 0x16u) && rs == 0u) ||
            (op == 0x01u && rs == 0u && (rt == 0x01u || rt == 0x03u || rt == 0x11u || rt == 0x13u));
        if (always_taken_rel) {
            if (op == 0x01u && (rt == 0x11u || rt == 0x13u)) { // BAL / BGEZALL $zero
                a.mov_imm64(gpr.write(31u), static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(fallthrough))));
            }
            in_delay_slot = true;
            if (delay_insn != 0u && !is_branch_insn(delay_insn) && !is_block_terminating_non_branch(delay_insn)) {
                compile_non_branch(delay_insn, pc + 4u);
            } else if (delay_insn != 0u) {
                emit_fallback(delay_insn, pc + 4u);
            }
            in_delay_slot = false;
            flush_all_caches(true);
            emit_static_exit(rel_target, cycles + 2u, insns + 2u);
            return;
        }

        // 4. Conditional branches (normal & branch-likely)
        bool is_likely = false;
        bool has_link  = false;
        if (op == 0x14u || op == 0x15u || op == 0x16u || op == 0x17u) is_likely = true;
        if (op == 0x01u) {
            if (rt == 0x02u || rt == 0x03u || rt == 0x12u || rt == 0x13u) is_likely = true;
            if (rt >= 0x10u && rt <= 0x13u) has_link = true;
        }
        if ((op == 0x10u || op == 0x11u || op == 0x12u) && (rt & 2u)) is_likely = true;

        // Evaluate condition FIRST (before link write or delay slot!)
        emit_branch_cond_to_w0(insn);
        if (has_link) {
            a.mov_imm64(gpr.write(31u), static_cast<uint64_t>(static_cast<int64_t>(static_cast<int32_t>(fallthrough))));
        }

        if (is_likely) {
            // Flush all caches BEFORE splitting taken/not-taken paths so both see identical state!
            flush_all_caches(true);
            uint32_t* br_not_taken = a.cbz_w(0u);
            // Taken path: execute delay slot, then exit to rel_target
            in_delay_slot = true;
            if (delay_insn != 0u && !is_branch_insn(delay_insn) && !is_block_terminating_non_branch(delay_insn)) {
                compile_non_branch(delay_insn, pc + 4u);
            } else if (delay_insn != 0u) {
                emit_fallback(delay_insn, pc + 4u);
            }
            in_delay_slot = false;
            flush_all_caches(true);
            emit_static_exit(rel_target, cycles + 2u, insns + 2u);

            // Not-taken path: nullify delay slot (cycles += 2, insns += 1!)
            Arm64Emitter::patch_cbz_cbnz(br_not_taken, a.cursor());
            emit_static_exit(fallthrough, cycles + 2u, insns + 1u);
            return;
        }

        // Normal conditional branch:
        uint32_t cond_reg = 0u;
        if (delay_insn == 0u) {
            // Delay slot is NOP: zero stack traffic!
            flush_all_caches(true);
            cond_reg = 0u;
        } else if (is_pure_int_alu_no_w6(delay_insn)) {
            // Pure-ALU delay slot: keep taken flag in W6 (zero stack spill/load forwarding stall!)
            a.mov_w(6u, 0u);
            in_delay_slot = true;
            compile_non_branch(delay_insn, pc + 4u);
            in_delay_slot = false;
            flush_all_caches(true);
            cond_reg = 6u;
        } else {
            // Save condition across arbitrary delay slot (even C++ calls!)
            a.str_w(0u, SP, STACK_OFF_TAKEN);
            in_delay_slot = true;
            if (!is_branch_insn(delay_insn) && !is_block_terminating_non_branch(delay_insn)) {
                compile_non_branch(delay_insn, pc + 4u);
            } else {
                emit_fallback(delay_insn, pc + 4u);
            }
            in_delay_slot = false;
            flush_all_caches(true);
            a.ldr_w(0u, SP, STACK_OFF_TAKEN);
            cond_reg = 0u;
        }

        // Keep separated static exits so Apple Silicon's BTB never sees >2 branches per 16-byte fetch group!
        uint32_t* br_not_taken = a.cbz_w(cond_reg);
        emit_static_exit(rel_target, cycles + 2u, insns + 2u);
        Arm64Emitter::patch_cbz_cbnz(br_not_taken, a.cursor());
        emit_static_exit(fallthrough, cycles + 2u, insns + 2u);
    }

    // Compile an intra-block 1..3-insn pure-ALU diamond (`if (c) { 1..3 ALU ops }`) with ZERO
    // SideExit, ZERO EeState flush/reload, ZERO duplicate block at rel_target, and 100% exact cycles!
    // Caller guarantees delay_insn is 0 or pure-ALU, all body[0..skip_count-1] are pure-ALU, and
    // unique GPRs touched fit inside GprCache::NUM_SLOTS so GprCache state at merge is identical on both paths!
    void compile_diamond(uint32_t insn, uint32_t pc, uint32_t delay_insn,
                         const uint32_t* body_insns, uint32_t skip_count) noexcept {
        const uint32_t op = (insn >> 26) & 0x3Fu;
        const uint32_t rs = (insn >> 21) & 0x1Fu;
        const uint32_t rt = (insn >> 16) & 0x1Fu;

        uint32_t body_read_mask = 0u, body_write_mask = 0u;
        for (uint32_t k = 0u; k < skip_count; ++k) {
            pure_int_alu_gpr_masks(body_insns[k], body_read_mask, body_write_mask);
        }
        auto prewarm_body_gprs = [&]() {
            for (uint32_t r = 1u; r < 32u; ++r) {
                if (body_write_mask & (1u << r))      gpr.read_write(r);
                else if (body_read_mask & (1u << r))  gpr.read(r);
            }
        };

        uint32_t* br_skip = nullptr;
        bool is_b_cond = false;
        bool is_cbz_cbnz = false;

        if (delay_insn == 0u) {
            // Pre-warm all body GPRs BEFORE the branch so zero evictions/loads occur inside the body!
            prewarm_body_gprs();
            switch (op) {
                case 0x04: // BEQ
                    if (rt == 0u)      { br_skip = a.cbz_x(gpr.read(rs)); is_cbz_cbnz = true; }
                    else if (rs == 0u) { br_skip = a.cbz_x(gpr.read(rt)); is_cbz_cbnz = true; }
                    else {
                        const uint32_t hrs = gpr.read(rs);
                        const uint32_t hrt = gpr.read(rt);
                        a.cmp_x(hrs, hrt);
                        br_skip = a.b_cond(COND_EQ);
                        is_b_cond = true;
                    }
                    break;
                case 0x05: // BNE
                    if (rs != rt) {
                        if (rt == 0u)      { br_skip = a.cbnz_x(gpr.read(rs)); is_cbz_cbnz = true; }
                        else if (rs == 0u) { br_skip = a.cbnz_x(gpr.read(rt)); is_cbz_cbnz = true; }
                        else {
                            const uint32_t hrs = gpr.read(rs);
                            const uint32_t hrt = gpr.read(rt);
                            a.cmp_x(hrs, hrt);
                            br_skip = a.b_cond(COND_NE);
                            is_b_cond = true;
                        }
                    }
                    break;
                case 0x06: { // BLEZ
                    const uint32_t hrs = gpr.read(rs);
                    a.cmp_x(hrs, XZR);
                    br_skip = a.b_cond(COND_LE);
                    is_b_cond = true;
                    break;
                }
                case 0x07: { // BGTZ
                    if (rs != 0u) {
                        const uint32_t hrs = gpr.read(rs);
                        a.cmp_x(hrs, XZR);
                        br_skip = a.b_cond(COND_GT);
                        is_b_cond = true;
                    }
                    break;
                }
                case 0x01: { // BLTZ / BGEZ
                    if (!(rt == 0u && rs == 0u)) {
                        const uint32_t hrs = gpr.read(rs);
                        a.cmp_x(hrs, XZR);
                        br_skip = a.b_cond((rt & 1u) ? COND_GE : COND_LT);
                        is_b_cond = true;
                    }
                    break;
                }
                case 0x11: { // BC1F / BC1T
                    a.ldr_w(1u, REG_STATE, offsetof(EeState, fcr31));
                    a.tst_w_imm(1u, 0x00800000u, 2u);
                    br_skip = a.b_cond((rt & 1u) ? COND_NE : COND_EQ);
                    is_b_cond = true;
                    break;
                }
                default: break;
            }
        } else {
            // Pure-ALU delay slot runs BEFORE branch (on both paths), stashing condition in W6
            emit_branch_cond_to_w0(insn);
            a.mov_w(6u, 0u);
            in_delay_slot = true;
            compile_non_branch(delay_insn, pc + 4u, false);
            in_delay_slot = false;
            // Pre-warm all body GPRs right before the skip branch (guaranteed <= 7 unique GPRs -> fits X9..X15!)
            prewarm_body_gprs();
            br_skip = a.cbnz_w(6u);
            is_cbz_cbnz = true;
        }

        // Emit the 1..3 conditional pure-ALU body insns (zero GprCache slot changes!)
        for (uint32_t k = 0u; k < skip_count; ++k) {
            compile_non_branch(body_insns[k], pc + 8u + k * 4u, false);
        }
        if (br_skip != nullptr) {
            // Account for the skipped body's cycles/insns ONLY when body actually executes!
            a.add_x_imm(REG_CYCLE, REG_CYCLE, skip_count);
            a.sub_x_imm(REG_BUDGET, REG_BUDGET, skip_count);
            a.add_x_imm(REG_INSNS, REG_INSNS, skip_count);
            if (is_b_cond)        Arm64Emitter::patch_b_cond(br_skip, a.cursor());
            else if (is_cbz_cbnz) Arm64Emitter::patch_cbz_cbnz(br_skip, a.cursor());
            cycles += 2u;
            insns  += 2u;
        } else {
            // Always-fallthrough branch (e.g. BNE $r,$r): body always executes
            cycles += 2u + skip_count;
            insns  += 2u + skip_count;
        }
    }

    // Emit all deferred cold stubs after the main block body
    void emit_cold_stubs() noexcept {
        auto emit_dirty_flush = [&](const ColdStub& cs) {
            for (uint8_t k = 0; k < cs.dirty_count; ++k) {
                a.str_x(cs.dirty_snapshot[k].second, REG_STATE,
                        static_cast<uint32_t>(cs.dirty_snapshot[k].first) * 16u);
            }
            for (uint8_t k = 0; k < cs.fpr_dirty_count; ++k) {
                a.str_s(cs.fpr_dirty_snapshot[k].second, REG_STATE,
                        FprCache::guest_offset(cs.fpr_dirty_snapshot[k].first));
            }
            if (cs.vu0_dirty_count > 0 || cs.vu0_acc_dirty) {
                uint32_t* sn = a.cbz_x(REG_VU0);
                for (uint8_t k = 0; k < cs.vu0_dirty_count; ++k) {
                    a.str_q(cs.vu0_dirty_snapshot[k].second, REG_VU0,
                            offsetof(VuState, vf) + static_cast<uint32_t>(cs.vu0_dirty_snapshot[k].first) * 16u);
                }
                if (cs.vu0_acc_dirty) {
                    a.str_q(Vu0VfCache::ACC_HOST_REG, REG_VU0, offsetof(VuState, acc));
                }
                Arm64Emitter::patch_cbz_cbnz(sn, a.cursor());
            }
        };

        for (size_t ci = 0; ci < cold.size(); ++ci) {
            const ColdStub& cs = cold[ci];
            if (a.overflow()) return;
            uint32_t* stub_start = a.cursor();
            if (cs.kind == ColdKind::UnlinkedExit) {
                Arm64Emitter::patch_b_cond(cs.branch_in, stub_start);
                Arm64Emitter::patch_cbz_cbnz(cs.resume_addr, stub_start);
                LinkSite& ls = new_links[cs.cycles_so_far];
                ls.unlinked_stub = stub_start;
                Arm64Emitter::patch_b(ls.patch_addr, stub_start);
                a.mov_imm32(0u, cs.guest_pc_next);
                a.b(impl.exit_trampoline);
                continue;
            }

            if (cs.is_b_cond)      Arm64Emitter::patch_b_cond(cs.branch_in, stub_start);
            else if (cs.is_cbz_cbnz) Arm64Emitter::patch_cbz_cbnz(cs.branch_in, stub_start);
            else                   Arm64Emitter::patch_b(cs.branch_in, stub_start);

            const bool is_load = (cs.kind <= ColdKind::LoadUnaligned);

            if (is_load) {
                if (cs.kind == ColdKind::LoadUnaligned) {
                    // Cold C++ helper for non-RAM / Scratchpad / I/O LWL/LWR/LDL/LDR
                    if (cs.dst_or_val_reg != XZR) a.mov_x(2u, cs.dst_or_val_reg);
                    else                          a.movz_x(2u, 0u);
                    a.bl(impl.ensure_host_rn_stub);
                    emit_save_live_regs(a, cs.live_mask, cs.vu0_save_mask);
                    a.mov_w(1u, 0u); // W1 = va
                    a.ldr_x(0u, REG_STATE, offsetof(EeState, mem_ptr));
                    a.mov_imm32(3u, cs.unaligned_op);
                    emit_call(&jit_unaligned_load);
                    emit_restore_live_regs(a, cs.live_mask, cs.vu0_save_mask);
                    if (cs.dst_or_val_reg != XZR) {
                        a.mov_x(cs.dst_or_val_reg, 0u);
                    }
                    a.b(cs.resume_addr);
                    continue;
                }

                // Scratchpad fastpath inside cold stub (0x70000000..0x70003FFF, naturally aligned)
                a.eor_w_imm(1u, 0u, EE_SCRATCHPAD_BASE, 2u);
                a.tst_w_imm(1u, 0xFFFFC000u | fastpath_align_mask(cs.kind), 2u);
                uint32_t* not_spr = a.b_cond(COND_NE);
                switch (cs.kind) {
                    case ColdKind::Load8S:  a.ldrsb_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                    case ColdKind::Load8U:  a.ldrb_reg(cs.dst_or_val_reg,  REG_SPR, 1u); break;
                    case ColdKind::Load16S: a.ldrsh_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                    case ColdKind::Load16U: a.ldrh_reg(cs.dst_or_val_reg,  REG_SPR, 1u); break;
                    case ColdKind::Load32S: a.ldrsw_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                    case ColdKind::Load32U: a.ldr_w_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                    case ColdKind::Load64:  a.ldr_x_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                    case ColdKind::LoadF32: a.ldr_s_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                    case ColdKind::Load128Gpr:
                        if (cs.dst_or_val_reg != 0u) {
                            a.ldr_q_reg(0u, REG_SPR, 1u);
                            a.str_q(0u, REG_STATE, cs.dst_or_val_reg * 16u);
                        }
                        break;
                    case ColdKind::Load128Vu0:
                        if (cs.dst_or_val_reg >= 20u && cs.dst_or_val_reg <= 27u) {
                            a.ldr_q_reg(cs.dst_or_val_reg, REG_SPR, 1u);
                        }
                        break;
                    default: break;
                }
                a.b(cs.resume_addr);

                // Full Memory::jit_read* C++ slowpath (mirrors + I/O)
                Arm64Emitter::patch_b_cond(not_spr, a.cursor());
                a.bl(impl.ensure_host_rn_stub);
                const uint32_t save_bytes = emit_save_live_regs(a, cs.live_mask, cs.vu0_save_mask);
                a.mov_w(1u, 0u); // W1 = va
                a.ldr_x(0u, REG_STATE, offsetof(EeState, mem_ptr)); // X0 = Memory*
                switch (cs.kind) {
                    case ColdKind::Load8S:
                        emit_call(&Memory::jit_read8);
                        a.sxtb(0u, 0u);
                        break;
                    case ColdKind::Load8U:
                        emit_call(&Memory::jit_read8);
                        break;
                    case ColdKind::Load16S:
                        emit_call(&Memory::jit_read16);
                        a.sxth(0u, 0u);
                        break;
                    case ColdKind::Load16U:
                        emit_call(&Memory::jit_read16);
                        break;
                    case ColdKind::Load32S:
                        emit_call(&Memory::jit_read32);
                        a.sxtw(0u, 0u);
                        break;
                    case ColdKind::Load32U:
                    case ColdKind::LoadF32:
                        emit_call(&Memory::jit_read32);
                        break;
                    case ColdKind::Load64:
                        emit_call(&Memory::jit_read64);
                        break;
                    case ColdKind::Load128Gpr:
                    case ColdKind::Load128Vu0:
                        a.add_x_imm(2u, SP, STACK_OFF_QWORD + save_bytes);
                        emit_call(&Memory::jit_read128);
                        break;
                    default: break;
                }
                emit_restore_live_regs(a, cs.live_mask, cs.vu0_save_mask);
                if (cs.kind == ColdKind::LoadF32) {
                    a.fmov_s_w(cs.dst_or_val_reg, 0u);
                } else if (cs.kind == ColdKind::Load128Gpr) {
                    if (cs.dst_or_val_reg != 0u) {
                        a.ldr_q(0u, SP, STACK_OFF_QWORD);
                        a.str_q(0u, REG_STATE, cs.dst_or_val_reg * 16u);
                    }
                } else if (cs.kind == ColdKind::Load128Vu0) {
                    if (cs.dst_or_val_reg >= 20u && cs.dst_or_val_reg <= 27u) {
                        a.ldr_q(cs.dst_or_val_reg, SP, STACK_OFF_QWORD);
                    }
                } else {
                    if (cs.dst_or_val_reg != 0u) a.mov_x(cs.dst_or_val_reg, 0u);
                }
                a.b(cs.resume_addr);
            } else {
                // Store cold stub: either non-RAM/unaligned (Scratchpad + I/O + mirror SMC) or SMC RAM store
                uint32_t* not_spr = nullptr;
                if (!cs.is_smc_stub && cs.kind != ColdKind::StoreUnaligned) {
                    a.eor_w_imm(1u, 0u, EE_SCRATCHPAD_BASE, 2u);
                    a.tst_w_imm(1u, 0xFFFFC000u | fastpath_align_mask(cs.kind), 2u);
                    not_spr = a.b_cond(COND_NE);
                    switch (cs.kind) {
                        case ColdKind::Store8:   a.strb_reg(cs.dst_or_val_reg,  REG_SPR, 1u); break;
                        case ColdKind::Store16:  a.strh_reg(cs.dst_or_val_reg,  REG_SPR, 1u); break;
                        case ColdKind::Store32:  a.str_w_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                        case ColdKind::Store64:  a.str_x_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                        case ColdKind::StoreF32: a.str_s_reg(cs.dst_or_val_reg, REG_SPR, 1u); break;
                        case ColdKind::Store128Gpr:
                            a.ldr_q(0u, REG_STATE, cs.dst_or_val_reg * 16u);
                            a.str_q_reg(0u, REG_SPR, 1u);
                            break;
                        case ColdKind::Store128Vu0: {
                            uint32_t* sn = a.cbz_x(REG_VU0);
                            if (cs.dst_or_val_reg >= 20u && cs.dst_or_val_reg <= 27u) {
                                a.str_q_reg(cs.dst_or_val_reg, REG_SPR, 1u);
                            } else {
                                a.ldr_q(0u, REG_VU0, offsetof(VuState, vf) + cs.unaligned_op * 16u);
                                a.str_q_reg(0u, REG_SPR, 1u);
                            }
                            Arm64Emitter::patch_cbz_cbnz(sn, a.cursor());
                            break;
                        }
                        default: break;
                    }
                    a.b(cs.resume_addr);
                    Arm64Emitter::patch_b_cond(not_spr, a.cursor());
                }
                if (cs.smc_branch_in != nullptr) {
                    Arm64Emitter::patch_cbz_cbnz(cs.smc_branch_in, a.cursor());
                }

                // Prepare value argument in X2 BEFORE saving live regs!
                // Narrow stores must zero-extend to 8/16 bits so the C++ ABI
                // callee (uint8_t/uint16_t) never observes dirty upper bits in W2.
                switch (cs.kind) {
                    case ColdKind::Store8:
                        a.and_w_imm(2u, cs.dst_or_val_reg, 0xFFu, 3u);
                        break;
                    case ColdKind::Store16:
                        a.and_w_imm(2u, cs.dst_or_val_reg, 0xFFFFu, 3u);
                        break;
                    case ColdKind::Store32:
                        a.mov_w(2u, cs.dst_or_val_reg);
                        break;
                    case ColdKind::Store64:
                    case ColdKind::StoreUnaligned:
                        a.mov_x(2u, cs.dst_or_val_reg);
                        break;
                    case ColdKind::StoreF32:
                        a.fmov_w_s(2u, cs.dst_or_val_reg);
                        break;
                    case ColdKind::Store128Gpr:
                        a.add_x_imm(2u, REG_STATE, cs.dst_or_val_reg * 16u);
                        break;
                    case ColdKind::Store128Vu0: {
                        // Safe null check for REG_VU0 (fall back to zeroed QWord at gpr[0])
                        a.add_x_imm(2u, REG_STATE, 0u); // &gpr[0] (always 0)
                        uint32_t* sn = a.cbz_x(REG_VU0);
                        if (cs.unaligned_op != 0u && cs.dst_or_val_reg >= 20u && cs.dst_or_val_reg <= 27u) {
                            a.str_q(cs.dst_or_val_reg, REG_VU0, offsetof(VuState, vf) + cs.unaligned_op * 16u);
                        }
                        a.add_x_imm(2u, REG_VU0, offsetof(VuState, vf) + cs.unaligned_op * 16u);
                        Arm64Emitter::patch_cbz_cbnz(sn, a.cursor());
                        break;
                    }
                    default: break;
                }

                // Snapshot global_code_gen before non-RAM/unaligned C++ store to catch mirror/cross-page SMC
                if (!cs.is_smc_stub && (cs.check_global_gen_smc || cs.delay_slot_smc_bounce)) {
                    a.ldr_x(3u, REG_STATE, offsetof(EeState, global_code_gen_ptr));
                    a.ldr_x(3u, 3u, 0u);
                    a.str_x(3u, SP, STACK_OFF_QWORD);
                }

                // Ensure host RN FPCR before calling C++ (shared leaf helper, saves 16 B/stub)
                a.bl(impl.ensure_host_rn_stub);
                emit_save_live_regs(a, cs.live_mask, cs.vu0_save_mask);
                a.mov_w(1u, 0u); // W1 = va
                a.ldr_x(0u, REG_STATE, offsetof(EeState, mem_ptr));
                switch (cs.kind) {
                    case ColdKind::Store8:  emit_call(&Memory::jit_write8);  break;
                    case ColdKind::Store16: emit_call(&Memory::jit_write16); break;
                    case ColdKind::Store32:
                    case ColdKind::StoreF32: emit_call(&Memory::jit_write32); break;
                    case ColdKind::Store64: emit_call(&Memory::jit_write64); break;
                    case ColdKind::Store128Gpr:
                    case ColdKind::Store128Vu0: emit_call(&Memory::jit_write128); break;
                    case ColdKind::StoreUnaligned:
                        a.mov_imm32(3u, cs.unaligned_op);
                        emit_call(&jit_unaligned_store);
                        break;
                    default: break;
                }
                emit_restore_live_regs(a, cs.live_mask, cs.vu0_save_mask);

                if (cs.smc_exit_on_hit) {
                    // Self-modifying code store wrote to a compiled code page: flush dirty caches & exit cleanly
                    emit_dirty_flush(cs);
                    a.add_x_imm(REG_CYCLE, REG_CYCLE, cs.cycles_so_far);
                    a.sub_x_imm(REG_BUDGET, REG_BUDGET, cs.cycles_so_far);
                    a.add_x_imm(REG_INSNS, REG_INSNS, cs.insns_so_far);
                    a.mov_imm32(0u, cs.guest_pc_next);
                    a.b(impl.exit_trampoline);
                } else if (cs.check_global_gen_smc) {
                    // Non-RAM / mirror / unaligned / SMC store: exit immediately if global_code_gen bumped
                    // OR if an MMIO write raised irq_pending / halted / exit_requested (Track A1)!
                    a.ldr_x(0u, REG_STATE, offsetof(EeState, global_code_gen_ptr));
                    a.ldr_x(0u, 0u, 0u);
                    a.ldr_x(1u, SP, STACK_OFF_QWORD);
                    a.cmp_x(0u, 1u);
                    uint32_t* br_smc_hit = a.b_cond(COND_NE);
                    a.ldr_w(0u, REG_STATE, offsetof(EeState, in_delay_slot));
                    a.cbz_w(0u, cs.resume_addr);
                    Arm64Emitter::patch_b_cond(br_smc_hit, a.cursor());
                    emit_dirty_flush(cs);
                    a.add_x_imm(REG_CYCLE, REG_CYCLE, cs.cycles_so_far);
                    a.sub_x_imm(REG_BUDGET, REG_BUDGET, cs.cycles_so_far);
                    a.add_x_imm(REG_INSNS, REG_INSNS, cs.insns_so_far);
                    a.mov_imm32(0u, cs.guest_pc_next);
                    a.b(impl.exit_trampoline);
                } else if (cs.delay_slot_smc_bounce) {
                    if (!cs.is_smc_stub) {
                        a.ldr_x(0u, REG_STATE, offsetof(EeState, global_code_gen_ptr));
                        a.ldr_x(0u, 0u, 0u);
                        a.ldr_x(1u, SP, STACK_OFF_QWORD);
                        a.cmp_x(0u, 1u);
                        uint32_t* br_smc_ds = a.b_cond(COND_NE);
                        a.ldr_w(0u, REG_STATE, offsetof(EeState, in_delay_slot));
                        a.cbz_w(0u, cs.resume_addr);
                        Arm64Emitter::patch_b_cond(br_smc_ds, a.cursor());
                    }
                    // Break static/indirect chaining at end of delay slot so EeJit::run() syncs dirty pages & IRQs!
                    a.movz_w(0u, 1u);
                    a.strb_imm(0u, REG_STATE, offsetof(EeState, in_delay_slot));
                    a.b(cs.resume_addr);
                } else {
                    a.b(cs.resume_addr);
                }
            }
        }
    }
};

// ============================================================================
// EeJit Public Methods
// ============================================================================

EeJit::EeJit(Machine& m, size_t code_buffer_bytes)
    : machine_(m), code_buffer_bytes_(code_buffer_bytes), impl_(std::make_unique<Impl>()) {}

EeJit::~EeJit() {
    shutdown();
}

bool EeJit::init() {
#if !COD3_ARM64_JIT_SUPPORTED
    enabled_ = false;
    return false;
#else
    if (impl_->code_buf) return true;
    void* mem = mmap(nullptr, code_buffer_bytes_,
                     PROT_READ | PROT_WRITE | PROT_EXEC,
                     MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
    if (mem == MAP_FAILED) {
        log_msg(LogLevel::Error, "ee_jit", "mmap(MAP_JIT, %zu bytes) failed", code_buffer_bytes_);
        enabled_ = false;
        return false;
    }
    impl_->code_buf = static_cast<uint8_t*>(mem);
    impl_->code_cap = code_buffer_bytes_;
    impl_->idle_spin_pc = idle_spin_pc_;
    void* dmem = mmap(nullptr, FLAT_DISPATCH_BYTES,
                      PROT_READ | PROT_WRITE,
                      MAP_PRIVATE | MAP_ANON, -1, 0);
    if (dmem == MAP_FAILED) {
        log_msg(LogLevel::Error, "ee_jit", "mmap(flat_dispatch, %zu bytes) failed", FLAT_DISPATCH_BYTES);
        shutdown();
        enabled_ = false;
        return false;
    }
    impl_->flat_dispatch = static_cast<uint32_t*>(dmem);
    if (!impl_->reset_cache(machine_.mem)) {
        log_msg(LogLevel::Error, "ee_jit",
                "Code buffer (%zu bytes) too small for JIT trampolines", code_buffer_bytes_);
        shutdown();
        enabled_ = false;
        return false;
    }
    stats_ = EeStats{};
    return true;
#endif
}

void EeJit::shutdown() {
#if COD3_ARM64_JIT_SUPPORTED
    if (impl_ && impl_->code_buf) {
        munmap(impl_->code_buf, impl_->code_cap);
        impl_->code_buf = nullptr;
        impl_->code_cap = 0u;
    }
    if (impl_ && impl_->flat_dispatch) {
        munmap(impl_->flat_dispatch, FLAT_DISPATCH_BYTES);
        impl_->flat_dispatch = nullptr;
    }
#endif
    if (impl_) {
        impl_->blocks.clear();
        impl_->pending_links.clear();
    }
}

void EeJit::reset() {
    stats_ = EeStats{};
    if (impl_ && impl_->code_buf) {
        if (!impl_->reset_cache(machine_.mem)) {
            enabled_ = false;
        }
    }
}

void EeJit::invalidate_page(uint32_t paddr) {
    if (!impl_ || !impl_->code_buf) return;
    const uint32_t page = (paddr & EE_RAM_MASK) >> CODE_PAGE_SHIFT;
    impl_->invalidate_page_internal(page, machine_.mem);
}

void EeJit::invalidate_range(uint32_t paddr, uint32_t byte_len) {
    if (!impl_ || !impl_->code_buf || byte_len == 0u) return;
    if (byte_len >= EE_RAM_SIZE) {
        invalidate_all();
        return;
    }
    const uint64_t start_off  = static_cast<uint64_t>(paddr & EE_RAM_MASK);
    const uint64_t end_off    = start_off + static_cast<uint64_t>(byte_len) - 1ULL;
    const uint64_t first_page = start_off >> CODE_PAGE_SHIFT;
    const uint64_t last_page  = end_off >> CODE_PAGE_SHIFT;
    if (last_page < EE_CODE_PAGES && (last_page - first_page) < 256ULL) {
        for (uint32_t p = static_cast<uint32_t>(first_page);
             p <= static_cast<uint32_t>(last_page); ++p) {
            impl_->invalidate_page_internal(p, machine_.mem);
        }
    } else {
        invalidate_all();
    }
}

void EeJit::invalidate_all() {
    if (!impl_ || !impl_->code_buf) return;
    if (!impl_->reset_cache(machine_.mem)) {
        enabled_ = false;
    }
    stats_.jit_cache_flushes++;
    stats_.jit_code_bytes = static_cast<size_t>(reinterpret_cast<uint8_t*>(impl_->code_cur) - impl_->code_buf);
}

void EeJit::notify_pc_hooks_changed() {
    invalidate_all();
}

void EeJit::set_idle_spin_pc(uint32_t pc) {
    if (idle_spin_pc_ == pc && (!impl_ || impl_->idle_spin_pc == pc)) return;
    idle_spin_pc_ = pc;
    if (impl_) impl_->idle_spin_pc = pc;
    invalidate_all();
}

uint64_t EeJit::run(EeState& s, int64_t max_cycles) {
    if (max_cycles <= 0 || s.halted) return 0u;
    if (!enabled_ || !impl_ || !impl_->code_buf || impl_->run_depth > 0u) {
        if (machine_.ee_interp) {
            return machine_.ee_interp->run_cycles(s, max_cycles);
        }
        return 0u;
    }

    struct RunDepthGuard {
        uint32_t& depth;
        explicit RunDepthGuard(uint32_t& d) noexcept : depth(d) { ++depth; }
        ~RunDepthGuard() noexcept { --depth; }
    } depth_guard(impl_->run_depth);

    Memory* mem = s.mem_ptr ? s.mem_ptr : machine_.mem;
    if (!mem) {
        s.halted = 1u;
        return 0u;
    }
    s.mem_ptr = mem;
    s.ram_ptr = mem->ram();
    s.spr_ptr = mem->scratchpad();
    s.code_page_gen_ptr = mem->code_page_gen();
    s.global_code_gen_ptr = mem->global_code_gen_ptr();
    s.vu0_ptr = machine_.vu0_state;
    s.machine_ptr = &machine_;

    s.cycles_remaining = max_cycles;
    s.exit_requested = 0u;
    const uint64_t start_cycle = s.cycle;

    while (s.cycles_remaining > 0 && !s.halted && !s.exit_requested && !s.irq_pending) {
        if (__atomic_exchange_n(&s.async_exit_requested, 0u, __ATOMIC_ACQ_REL) != 0u) {
            break;
        }
        // Sync any SMC / FlushCache page invalidations before entering JIT
        impl_->sync_dirty_pages(mem);

        const uint32_t start_pc = s.pc;

        // Check PC hook before entering block
        if (machine_.ee_interp && machine_.ee_interp->check_pc_hook(s, start_pc)) {
            s.cycle += 1u;
            s.cycles_remaining -= 1;
            continue;
        }

        // Only JIT aligned addresses inside 32 MiB main RAM
        if (start_pc >= EE_RAM_SIZE || (start_pc & 3u) != 0u) {
            if (machine_.ee_interp) {
                machine_.ee_interp->step(s);
            } else {
                s.halted = 1u;
            }
            continue;
        }

        // O(1) zero-collision flat_dispatch lookup (after sync_dirty_pages, non-zero slot is guaranteed live!)
        void* block_code = nullptr;
        const uint32_t fast_off = impl_->flat_dispatch[start_pc >> 2];
        if (fast_off != 0u) {
            block_code = impl_->code_buf + fast_off;
        } else {
            auto it = impl_->blocks.find(start_pc);
            if (it != impl_->blocks.end()) {
                const uint32_t* gens = mem->code_page_gen();
                if (gens[it->second.page0] == it->second.gen0 &&
                    gens[it->second.page1] == it->second.gen1) {
                    block_code = it->second.code_start;
                } else {
                    const uint32_t stale_p0 = it->second.page0;
                    const uint32_t stale_p1 = it->second.page1;
                    impl_->invalidate_page_internal(stale_p0, mem);
                    if (stale_p1 != stale_p0) {
                        impl_->invalidate_page_internal(stale_p1, mem);
                    }
                }
            }
        }

        // Compile new block on miss
        if (!block_code) {
            const auto t0 = std::chrono::steady_clock::now();

            // Flush code buffer if nearly full (< 128 KiB remaining) and non-empty
            if (static_cast<size_t>(impl_->code_end - impl_->code_cur) < 32768u &&
                !impl_->blocks.empty()) {
                invalidate_all();
            }
            const bool arena_was_fresh = impl_->blocks.empty();

            CompiledBlock cb{};
            cb.start_pc = start_pc;
            cb.page0    = start_pc >> CODE_PAGE_SHIFT;
            bool overflowed = false;

            {
                JitWriteGuard wg;
                Arm64Emitter a(impl_->code_cur, impl_->code_end);
                cb.code_start = a.cursor();

                EeJit::Impl::BlockCompiler bc(machine_, *impl_, a);

                constexpr uint32_t MAX_BLOCK_INSNS = 64u;
                constexpr uint32_t MAX_UNCOND_HOPS = 2u;
                constexpr uint32_t MAX_DIAMONDS    = 3u;
                const bool any_hooks = ee_interp_has_any_pc_hooks(machine_.ee_interp);

                enum class ScanKind : uint8_t { Normal = 0, InlineJump = 1, Diamond = 2 };

                // Pre-scan compact superblock (<= 64 insns, <= 2 inlined forward unconditional B/J hops,
                // <= 3 intra-block 1..4-insn pure-ALU diamonds on cb.page0 — zero speculative SideExit bloat!)
                uint32_t blk_insns[MAX_BLOCK_INSNS + 2u];
                uint32_t blk_pcs[MAX_BLOCK_INSNS + 2u];
                ScanKind blk_kind[MAX_BLOCK_INSNS + 2u] = {};
                uint32_t blk_aux[MAX_BLOCK_INSNS + 2u]  = {}; // jump target (InlineJump) or skip_count (Diamond)
                bool     fmac_killed[MAX_BLOCK_INSNS + 2u] = {};
                uint32_t blk_len = 0u;
                uint32_t uncond_hops = 0u;
                uint32_t diamonds = 0u;
                bool     blk_ends_with_branch = false;
                uint32_t scan_pc = start_pc;

                while (blk_len < MAX_BLOCK_INSNS) {
                    if (scan_pc >= EE_RAM_SIZE) break;
                    // Don't cross into a different 4 KiB page for normal non-branch instructions
                    if (blk_len > 0u && (scan_pc >> CODE_PAGE_SHIFT) != cb.page0) break;
                    // Break right before any hooked PC or idle-spin target so hooks & fast-forward ALWAYS fire!
                    if (blk_len > 0u && any_hooks && ee_interp_has_pc_hook(machine_.ee_interp, scan_pc)) break;
                    if (blk_len > 0u && impl_->idle_spin_pc != 0u && scan_pc == impl_->idle_spin_pc) break;

                    const uint32_t insn = mem->read32(scan_pc);
                    if (is_branch_insn(insn)) {
                        const uint32_t delay_pc = scan_pc + 4u;
                        const uint32_t delay_insn = (delay_pc < EE_RAM_SIZE) ? mem->read32(delay_pc) : 0u;
                        const uint32_t fallthrough = scan_pc + 8u;

                        // 1. Pure-profit intra-page forward unconditional B / J inlining (0 branches, 0 SideExits!)
                        uint32_t jmp_target = 0u;
                        if (uncond_hops < MAX_UNCOND_HOPS &&
                            (blk_len + 2u) < MAX_BLOCK_INSNS &&
                            is_forward_uncond_jump(insn, scan_pc, jmp_target) &&
                            delay_pc < EE_RAM_SIZE && jmp_target < EE_RAM_SIZE &&
                            (delay_pc >> CODE_PAGE_SHIFT) == cb.page0 &&
                            (jmp_target >> CODE_PAGE_SHIFT) == cb.page0 &&
                            !is_branch_insn(delay_insn) &&
                            !is_block_terminating_non_branch(delay_insn) &&
                            !is_store_insn(delay_insn) &&
                            !(any_hooks && (ee_interp_has_pc_hook(machine_.ee_interp, delay_pc) ||
                                            ee_interp_has_pc_hook(machine_.ee_interp, jmp_target))) &&
                            (impl_->idle_spin_pc == 0u || (delay_pc != impl_->idle_spin_pc && jmp_target != impl_->idle_spin_pc)) &&
                            impl_->blocks.find(jmp_target) == impl_->blocks.end()) {
                            blk_insns[blk_len] = insn;
                            blk_pcs[blk_len]   = scan_pc;
                            blk_kind[blk_len]  = ScanKind::InlineJump;
                            blk_aux[blk_len]   = jmp_target;
                            blk_len++;
                            blk_insns[blk_len] = delay_insn;
                            blk_pcs[blk_len]   = delay_pc;
                            blk_len++;
                            uncond_hops++;
                            scan_pc = jmp_target;
                            continue;
                        }

                        const int32_t  rel = static_cast<int32_t>(static_cast<int16_t>(insn & 0xFFFFu)) << 2;
                        const uint32_t rel_target = scan_pc + 4u + static_cast<uint32_t>(rel);

                        // 2. Pure-profit intra-block 1..4-insn pure-ALU diamond reconvergence (0 SideExit, 0 flush!)
                        const uint32_t br_op = (insn >> 26) & 0x3Fu;
                        if (diamonds < MAX_DIAMONDS &&
                            br_op != 0x12u &&
                            is_forward_cond_non_likely_branch(insn) &&
                            rel_target > fallthrough && (rel_target - fallthrough) <= 16u &&
                            delay_pc < EE_RAM_SIZE && rel_target < EE_RAM_SIZE &&
                            (delay_pc >> CODE_PAGE_SHIFT) == cb.page0 &&
                            (rel_target >> CODE_PAGE_SHIFT) == cb.page0 &&
                            (delay_insn == 0u || is_pure_int_alu_no_w6(delay_insn))) {
                            const uint32_t skip_count = (rel_target - fallthrough) >> 2;
                            if ((blk_len + 2u + skip_count) < MAX_BLOCK_INSNS) {
                                bool diamond_ok = true;
                                uint32_t gpr_mask = 0u;
                                if (delay_insn == 0u && br_op != 0x11u) {
                                    const uint32_t br_rs = (insn >> 21) & 0x1Fu;
                                    const uint32_t br_rt = (insn >> 16) & 0x1Fu;
                                    if (br_rs != 0u) gpr_mask |= (1u << br_rs);
                                    if ((br_op == 0x04u || br_op == 0x05u) && br_rt != 0u) gpr_mask |= (1u << br_rt);
                                }
                                if (any_hooks && (ee_interp_has_pc_hook(machine_.ee_interp, delay_pc) ||
                                                  ee_interp_has_pc_hook(machine_.ee_interp, rel_target))) {
                                    diamond_ok = false;
                                }
                                if (impl_->idle_spin_pc != 0u &&
                                    (delay_pc == impl_->idle_spin_pc || rel_target == impl_->idle_spin_pc)) {
                                    diamond_ok = false;
                                }
                                uint32_t body_w[4] = {};
                                for (uint32_t k = 0u; k < skip_count && diamond_ok; ++k) {
                                    const uint32_t bpc = fallthrough + k * 4u;
                                    if ((any_hooks && ee_interp_has_pc_hook(machine_.ee_interp, bpc)) ||
                                        (impl_->idle_spin_pc != 0u && bpc == impl_->idle_spin_pc)) {
                                        diamond_ok = false;
                                        break;
                                    }
                                    body_w[k] = mem->read32(bpc);
                                    if (!is_pure_int_alu_no_w6(body_w[k])) {
                                        diamond_ok = false;
                                        break;
                                    }
                                    uint32_t rm = 0u, wm = 0u;
                                    pure_int_alu_gpr_masks(body_w[k], rm, wm);
                                    gpr_mask |= (rm | wm);
                                }
                                if (diamond_ok && static_cast<size_t>(__builtin_popcount(gpr_mask)) <= GprCache::NUM_SLOTS) {
                                    blk_insns[blk_len] = insn;
                                    blk_pcs[blk_len]   = scan_pc;
                                    blk_kind[blk_len]  = ScanKind::Diamond;
                                    blk_aux[blk_len]   = skip_count;
                                    blk_len++;
                                    blk_insns[blk_len] = delay_insn;
                                    blk_pcs[blk_len]   = delay_pc;
                                    blk_len++;
                                    for (uint32_t k = 0u; k < skip_count; ++k) {
                                        blk_insns[blk_len] = body_w[k];
                                        blk_pcs[blk_len]   = fallthrough + k * 4u;
                                        blk_len++;
                                    }
                                    diamonds++;
                                    scan_pc = rel_target;
                                    continue;
                                }
                            }
                        }

                        blk_insns[blk_len] = insn;
                        blk_pcs[blk_len]   = scan_pc;
                        blk_len++;
                        blk_insns[blk_len] = delay_insn;
                        blk_pcs[blk_len]   = delay_pc;
                        blk_ends_with_branch = true;
                        break;
                    }

                    blk_insns[blk_len] = insn;
                    blk_pcs[blk_len]   = scan_pc;
                    blk_len++;
                    scan_pc += 4u;
                    if (is_block_terminating_non_branch(insn)) break;
                }

                // Backward liveness over straight-line segments of the superblock:
                // (a) Mark COP2 FMAC op i as fmac_killed[i] whenever a later inline FMAC j > i runs before any barrier/branch.
                // (b) Count COP1 FPR references so single-use unclamped FPRs bypass FprCache without fmov overhead!
                const uint32_t straight_end = blk_ends_with_branch ? (blk_len - 1u) : blk_len;
                const uint32_t total_scan = blk_ends_with_branch ? (blk_len + 1u) : blk_len;
                for (uint32_t i = 0u; i < total_scan; ++i) {
                    const uint32_t w = blk_insns[i];
                    const uint32_t op = (w >> 26) & 0x3Fu;
                    if (op == 0x31u || op == 0x39u) { // LWC1 / SWC1
                        const uint32_t ft = (w >> 16) & 0x1Fu;
                        if (bc.fpr_uses[ft] < 255u) bc.fpr_uses[ft]++;
                    } else if (op == 0x11u) { // COP1
                        const uint32_t fmt = (w >> 21) & 0x1Fu;
                        const uint32_t ft  = (w >> 16) & 0x1Fu;
                        const uint32_t fs  = (w >> 11) & 0x1Fu;
                        const uint32_t fd  = (w >> 6) & 0x1Fu;
                        const uint32_t fn  = w & 0x3Fu;
                        if (fmt == 0x00u || fmt == 0x04u) {
                            if (bc.fpr_uses[fs] < 255u) bc.fpr_uses[fs]++;
                        } else if (fmt == 0x14u && fn == 0x20u) {
                            if (bc.fpr_uses[fs] < 255u) bc.fpr_uses[fs]++;
                            if (bc.fpr_uses[fd] < 255u) bc.fpr_uses[fd]++;
                        } else if (fmt == 0x10u) {
                            if (bc.fpr_uses[fs] < 255u) bc.fpr_uses[fs]++;
                            if (bc.fpr_uses[ft] < 255u) bc.fpr_uses[ft]++;
                            if (fn >= 0x18u && fn <= 0x1Fu) {
                                if (bc.fpr_uses[FPU_ACC_GUEST_ID] < 255u) bc.fpr_uses[FPU_ACC_GUEST_ID]++;
                                if (fn == 0x1Cu || fn == 0x1Du) {
                                    if (bc.fpr_uses[fd] < 255u) bc.fpr_uses[fd]++;
                                }
                            } else if (fn < 0x30u) {
                                if (bc.fpr_uses[fd] < 255u) bc.fpr_uses[fd]++;
                            }
                        }
                    }
                }
                bool seen_fmac = false;
                for (int i = static_cast<int>(straight_end) - 1; i >= 0; --i) {
                    const uint32_t w = blk_insns[i];
                    const bool is_ctrl = (blk_kind[i] != ScanKind::Normal);
                    const bool is_ctrl_delay = (i > 0 && blk_kind[i - 1] != ScanKind::Normal);
                    if (is_ctrl || is_ctrl_delay || is_cop2_fmac_barrier(w)) {
                        seen_fmac = false;
                        fmac_killed[i] = false;
                    } else if (is_inline_cop2_fmac(w)) {
                        fmac_killed[i] = seen_fmac;
                        seen_fmac = true;
                    }
                }

                uint32_t cur_pc = start_pc;
                bool terminated = false;

                for (uint32_t n = 0; n < blk_len; ++n) {
                    const uint32_t insn = blk_insns[n];
                    cur_pc = blk_pcs[n];

                    if (blk_kind[n] == ScanKind::InlineJump) {
                        const uint32_t delay_insn = blk_insns[n + 1u];
                        if (delay_insn != 0u) {
                            bc.in_delay_slot = true;
                            bc.compile_non_branch(delay_insn, cur_pc + 4u, false);
                            bc.in_delay_slot = false;
                        }
                        bc.cycles += 2u;
                        bc.insns  += 2u;
                        cur_pc = blk_aux[n];
                        n += 1u;
                        continue;
                    }

                    if (blk_kind[n] == ScanKind::Diamond) {
                        const uint32_t skip_count = blk_aux[n];
                        bc.compile_diamond(insn, cur_pc, blk_insns[n + 1u], &blk_insns[n + 2u], skip_count);
                        cur_pc += 8u + skip_count * 4u;
                        n += 1u + skip_count;
                        continue;
                    }

                    if (blk_ends_with_branch && n == blk_len - 1u) {
                        bc.compile_branch_and_delay(insn, cur_pc, blk_insns[n + 1u]);
                        cur_pc += 8u;
                        terminated = true;
                        break;
                    }

                    const bool ended = bc.compile_non_branch(insn, cur_pc, fmac_killed[n]);
                    bc.cycles += 1u;
                    bc.insns  += 1u;
                    cur_pc    += 4u;
                    if (ended) {
                        terminated = true;
                        break;
                    }
                }

                if (!terminated) {
                    bc.flush_all_caches(true);
                    bc.emit_static_exit(cur_pc, bc.cycles, bc.insns);
                }

                bc.emit_cold_stubs();

                if (a.overflow()) {
                    overflowed = true;
                } else {
                    cb.end_pc     = cur_pc;
                    cb.page1      = ((cur_pc > start_pc ? cur_pc - 4u : start_pc) & EE_RAM_MASK) >> CODE_PAGE_SHIFT;
                    cb.gen0       = mem->code_page_gen()[cb.page0];
                    cb.gen1       = mem->code_page_gen()[cb.page1];
                    cb.code_bytes = static_cast<size_t>(reinterpret_cast<uint8_t*>(a.cursor()) -
                                                        reinterpret_cast<uint8_t*>(cb.code_start));
                    impl_->code_cur = a.cursor();

                    // Patch any newly emitted static exits whose targets are ALREADY compiled!
                    for (LinkSite& ls : bc.new_links) {
                        ls.source_pc         = cb.start_pc;
                        ls.source_code_start = cb.code_start;
                        if (!Memory::is_main_ram_va(ls.target_pc) || ls.target_pc >= EE_RAM_SIZE || (ls.target_pc & 3u) != 0u) {
                            continue;
                        }
                        // Never bypass a registered PC hook via static block chaining!
                        if (any_hooks && ee_interp_has_pc_hook(machine_.ee_interp, ls.target_pc)) {
                            continue;
                        }
                        auto tit = impl_->blocks.find(ls.target_pc);
                        if (tit != impl_->blocks.end() &&
                            mem->code_page_gen()[tit->second.page0] == tit->second.gen0 &&
                            mem->code_page_gen()[tit->second.page1] == tit->second.gen1) {
                            Arm64Emitter::patch_b(ls.patch_addr, tit->second.code_start);
                            ls.target_code_start = tit->second.code_start;
                            impl_->register_incoming_link(tit->second, ls);
                        } else if (ls.target_pc == cb.start_pc) {
                            // Tight self-loop! Direct 1-instruction back-edge!
                            Arm64Emitter::patch_b(ls.patch_addr, cb.code_start);
                            ls.target_code_start = cb.code_start;
                            impl_->register_incoming_link(cb, ls);
                        } else {
                            ls.target_code_start = nullptr;
                            impl_->pending_links[ls.target_pc].push_back(ls);
                        }
                    }

                    // Patch any previously compiled live blocks waiting to link to this new block!
                    if (!any_hooks || !ee_interp_has_pc_hook(machine_.ee_interp, cb.start_pc)) {
                        auto pit = impl_->pending_links.find(cb.start_pc);
                        if (pit != impl_->pending_links.end()) {
                            for (const LinkSite& ls : pit->second) {
                                if (!impl_->is_link_source_alive(ls)) continue;
                                Arm64Emitter::patch_b(ls.patch_addr, cb.code_start);
                                flush_icache(ls.patch_addr, 4u);
                                LinkSite linked = ls;
                                linked.target_code_start = cb.code_start;
                                impl_->register_incoming_link(cb, linked);
                            }
                            impl_->pending_links.erase(pit);
                        }
                    }

                    flush_icache(cb.code_start, cb.code_bytes);
                }
            }

            if (overflowed) {
                if (!arena_was_fresh) {
                    invalidate_all();
                    if (enabled_) continue;
                }
                // Single block overflowed even an empty JIT arena: step safely in interpreter
                stats_.interp_fallbacks++;
                if (machine_.ee_interp) {
                    machine_.ee_interp->step(s);
                    continue;
                }
                s.halted = 1u;
                break;
            }

            // Mark pages as containing JIT code
            mem->mark_page_has_jit(cb.page0 << CODE_PAGE_SHIFT);
            impl_->tables.page_has_jit[cb.page0] = 1u;
            impl_->page_blocks[cb.page0].push_back(cb.start_pc);
            if (cb.page1 != cb.page0) {
                mem->mark_page_has_jit(cb.page1 << CODE_PAGE_SHIFT);
                impl_->tables.page_has_jit[cb.page1] = 1u;
                impl_->page_blocks[cb.page1].push_back(cb.start_pc);
            }
            impl_->synced_page_gen[cb.page0] = cb.gen0;
            impl_->synced_page_gen[cb.page1] = cb.gen1;
            impl_->synced_global_gen = mem->global_code_gen();

            // Register in zero-collision 32 MiB flat arena-offset dispatch table (incl. cross-page delay-slot blocks;
            // exclude idle_spin_pc and hooked PCs so idle fast-forward & hooks NEVER get bypassed!)
            if (cb.start_pc != impl_->idle_spin_pc &&
                !ee_interp_has_pc_hook(machine_.ee_interp, cb.start_pc)) {
                const uint32_t code_off = static_cast<uint32_t>(
                    reinterpret_cast<uint8_t*>(cb.code_start) - impl_->code_buf);
                impl_->flat_dispatch[cb.start_pc >> 2] = code_off;
            }

            auto [ins_it, _] = impl_->blocks.emplace(cb.start_pc, cb);
            block_code = ins_it->second.code_start;

            const auto t1 = std::chrono::steady_clock::now();
            stats_.jit_blocks_compiled++;
            stats_.compile_us += static_cast<uint64_t>(
                std::chrono::duration_cast<std::chrono::microseconds>(t1 - t0).count());
            stats_.jit_code_bytes = static_cast<size_t>(
                reinterpret_cast<uint8_t*>(impl_->code_cur) - impl_->code_buf);
        }

        // Execute native ARM64 block chain!
        stats_.jit_entries++;
        const uint32_t next_pc = impl_->entry_fn(&s, block_code,
                                                 impl_->flat_dispatch,
                                                 impl_->tables.page_has_jit);
        s.in_delay_slot = 0u; // clear any JIT delay-slot SMC chain-break flag
        s.pc = next_pc;
        s.next_pc = next_pc + 4u;
        s.gpr[0].u64[0] = 0u;
        s.gpr[0].u64[1] = 0u;
    }

    return s.cycle - start_cycle;
}

} // namespace cod3
