#pragma once

#include "cod3/types.hpp"

#include <atomic>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <type_traits>

namespace cod3 {

// ============================================================================
// PS2 Vector Units (VU0 Macro/Micro & VU1 Micro)
//   - Standard-layout alignas(16) VuState with hot fields at low offsets so
//     both ARM64 NEON VuJitArm64 and EeJit COP2 inline code access registers
//     in a single LDR/STR instruction off a base pointer.
//   - VU0: 4 KiB micro + 4 KiB data (plus COP2 macro mode + VU1 peer view)
//   - VU1: 16 KiB micro + 16 KiB data + EFU P-register + XGKICK -> GIF PATH1
// ============================================================================

struct VuStats {
    uint64_t micro_runs     = 0;
    uint64_t jit_compiles   = 0;
    uint64_t jit_hits       = 0;
    uint64_t interp_runs    = 0;
    uint64_t xgkicks        = 0;
    uint64_t total_cycles   = 0;
    uint64_t compile_us     = 0;
    size_t   jit_code_bytes = 0;
};

// Standard-layout POD view of MtgsEngine's 32 MiB SPSC ring for pure-GPR
// ARM64 VU1 XGKICK fastpath (touches zero NEON/FP registers and zero FPCR).
struct alignas(8) VuMtgsRingView {
    uint8_t*                     ring;            // +0:  32 MiB SPSC ring buffer base
    uint64_t                     ring_size;       // +8:  kRingSize (32 MiB)
    uint64_t                     ring_mask;       // +16: kRingMask (32 MiB - 1)
    uint64_t*                    local_wpos;      // +24: Producer local_write_pos_
    uint64_t*                    cached_rpos;     // +32: Producer cached_read_pos_
    size_t*                      unflushed_bytes; // +40: Producer unflushed_bytes_
    const std::atomic<uint64_t>* rpos_atomic;     // +48: Consumer read_pos_ (LDAR)
    std::atomic<uint64_t>*       wpos_atomic;     // +56: Producer write_pos_ (STLR)
    const std::atomic<bool>*     sleeping_atomic; // +64: Consumer consumer_sleeping_ (LDARB)
    uint64_t                     flush_threshold; // +72: kFlushThreshold (8192)
    void (*wake_fn)(void* ctx);                   // +80: Cold consumer wake helper (when sleeping != 0)
    void*                        wake_ctx;        // +88: Argument passed to wake_fn
    uint32_t                     op_path1;        // +96: MtgsOp::Path1 (1)
    uint32_t                     pad_;            // +100
};
static_assert(std::is_standard_layout_v<VuMtgsRingView>, "VuMtgsRingView must be standard-layout");
static_assert(sizeof(std::atomic<uint64_t>) == sizeof(uint64_t), "atomic<uint64_t> must be 8 bytes");
static_assert(sizeof(std::atomic<bool>) == sizeof(uint8_t), "atomic<bool> must be 1 byte");

struct alignas(16) VuState {
    // Hot vector registers at offset 0 for 1-instruction ARM64 NEON loads/stores
    Vec4f    vf[32];        // VF0 is ALWAYS (0.0f, 0.0f, 0.0f, 1.0f)
    Vec4f    acc;           // Vector accumulator (offset 512)
    uint16_t vi[16];        // VI0 is ALWAYS 0 (offset 528)

    // Control & special registers (accessible via VI16..VI31 / CFC2 / CTC2)
    uint32_t status;        // VI16: VU Status flags (Z/S/U/O/I/D + sticky)
    uint32_t mac;           // VI17: MAC flags (4 lanes x Z/S/U/O)
    uint32_t clip;          // VI18: 24-bit CLIP judgment shift register
    uint32_t r;             // VI20: RNG register (0x3F800000 | 23-bit mantissa)
    uint32_t i;             // VI21: Immediate float register (I-bit)
    uint32_t q;             // VI22: Q register (DIV / SQRT / RSQRT)
    uint32_t p;             // VU1 EFU P register
    uint32_t tpc;           // VI26: Termination PC (in 8-byte instruction units)
    uint32_t cmsar0;        // VI27: VU0 Call Micro Start Address
    uint32_t fbrst;         // VI28: VU FBRST
    uint32_t vpu_stat;      // VI29: VPU-STAT
    uint32_t cmsar1;        // VI31: VU1 Call Micro Start Address

    // VIF1 double-buffer registers (read by XTOP / XITOP)
    uint16_t top;           // Current buffer base (qwords)
    uint16_t itop;          // Current VIF ITOP value

    // Execution state
    uint32_t pc;            // Microprogram PC in BYTES (multiple of 8, masked to micro_mask)
    uint32_t branch_target; // Pending branch target in BYTES
    uint8_t  running;       // Non-zero while microprogram is executing
    uint8_t  e_bit_delay;   // Non-zero after E-bit seen (1 delay slot remaining)
    uint8_t  branch_pending;// Non-zero when branch delay slot is active
    uint8_t  is_vu1;        // 0 = VU0, 1 = VU1

    // Pipeline delay tracking for Q, P, and flag latency
    uint32_t q_pending;
    int32_t  q_delay;
    uint32_t p_pending;
    int32_t  p_delay;
    uint32_t mac_pipe[4];
    uint32_t status_pipe[4];
    uint32_t clip_pipe[4];

    // XGKICK state (VU1 -> GIF PATH1)
    uint32_t xgkick_addr;   // Start qword address in VU1 data memory
    uint8_t  xgkick_pending;
    uint8_t  pad0_[3];

    // Microprogram memory generation (bumped on VIF MPG or EE MMIO write)
    uint64_t micro_gen;

    // Memory pointers & sizes
    uint8_t* data_mem;      // Points to data_storage (4 KiB VU0 / 16 KiB VU1)
    uint8_t* micro_mem;     // Points to micro_storage (4 KiB VU0 / 16 KiB VU1)
    uint32_t data_size;
    uint32_t data_mask;
    uint32_t micro_size;
    uint32_t micro_mask;

    // Cross-subsystem pointers
    VuState* vu1_peer;      // On VU0, points to VU1 state for 0x400..0x43F VU1-reg mapping
    Gif*     gif_ptr;       // On VU1, points to GIF for PATH1 XGKICK
    void (*xgkick_cb)(VuState* vu, uint32_t start_qword, void* user);
    void*    xgkick_user;
    Machine* machine_ptr;
    VuMtgsRingView* mtgs_ring; // Optional direct SPSC MTGS ring view for pure-GPR XGKICK fastpath

    // Runtime-only 4-cycle FMAC RAW stall pipe (reset on microprogram entry; NOT serialized before data_mem)
    uint8_t fmac_pipe_dst[3];
    uint8_t fmac_pipe_mask[3];
    uint8_t fmac_pipe_pad_[2];

    // Inline aligned storage at the end of VuState (keeps all hot registers at low offsets)
    alignas(16) uint8_t data_storage[VU1_DATA_SIZE];
    alignas(16) uint8_t micro_storage[VU1_CODE_SIZE];
};
static_assert(std::is_standard_layout_v<VuState>, "VuState must be standard-layout");
static_assert(offsetof(VuState, vf) == 0, "VuState::vf must be at offset 0");
static_assert(offsetof(VuState, data_storage) < 4096, "Hot VuState fields must fit in 4 KiB offset");

// ============================================================================
// VuInterp: Bit-Accurate VU0/VU1 Dual-Issue Interpreter & VU0 COP2 Macro Mode
// Virtual boundary methods avoid link-time coupling for independent unit tests.
// ============================================================================

class VuInterp {
public:
    VuInterp() = default;
    virtual ~VuInterp() = default;

    // Initializes storage pointers, sizes, masks, VF0=(0,0,0,1), R=0x3F800000, Q=1.0f
    virtual void reset(VuState& s, bool is_vu1);

    // Execute one dual-issue (upper + lower) microinstruction pair; returns cycles (1)
    virtual uint32_t step(VuState& s);

    // Run microprogram starting at start_pc_bytes until E-bit + delay slot or max_cycles
    virtual uint32_t run_micro(VuState& s, uint32_t start_pc_bytes, uint32_t max_cycles = 262144);

    // EE COP2 VU0 Macro Mode interface (called by EeInterp and EeJit)
    virtual void     exec_cop2_macro(VuState& s, uint32_t ee_insn);
    virtual uint32_t read_vi(const VuState& s, uint32_t reg);
    virtual void     write_vi(VuState& s, uint32_t reg, uint32_t val);
    virtual void     call_ms(VuState& s, uint32_t pc_bytes);
    virtual void     call_msr(VuState& s);

    // Helper for MMIO writes into VU micro/data RAM (bumps micro_gen on micro writes)
    virtual void write_micro(VuState& s, uint32_t byte_offset, const void* src, size_t len);
    virtual void write_data(VuState& s, uint32_t byte_offset, const void* src, size_t len);
};

// ============================================================================
// VuJitArm64: Direct In-Memory Apple Silicon ARM64 NEON MAP_JIT Recompiler
// ============================================================================

class VuJitArm64 {
public:
    VuJitArm64();
    virtual ~VuJitArm64();

    VuJitArm64(const VuJitArm64&) = delete;
    VuJitArm64& operator=(const VuJitArm64&) = delete;

    bool init(size_t code_buffer_bytes = 16u * 1024u * 1024u);
    void shutdown();
    void reset();
    virtual void invalidate_all();

    void attach_interp(VuInterp* interp) noexcept { interp_ = interp; }

    // Compiles (on hash miss) and executes microprogram natively via ARM64 NEON
    virtual uint32_t run_micro(VuState& s, uint32_t start_pc_bytes, uint32_t max_cycles = 262144);

    bool is_enabled() const noexcept { return enabled_; }
    void set_enabled(bool en) noexcept { enabled_ = en; }

    const VuStats& stats() const noexcept { return stats_; }

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    VuInterp*             interp_  = nullptr;
    bool                  enabled_ = true;
    VuStats               stats_{};
};

} // namespace cod3
