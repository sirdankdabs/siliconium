#include "cod3/dmac_vif_gif.hpp"
#include "cod3/gs.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/memory.hpp"
#include "cod3/savestate.hpp"
#include "cod3/types.hpp"
#include "cod3/vu.hpp"

#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <vector>

// Minimal base stubs for cod3::Ipu & cod3::Kernel (only for standalone test_vu_bus, which does not link ipu.o/kernel.o)
namespace cod3 {
struct Ipu::Impl {};
Ipu::Ipu(Machine* m) : machine_(m) {}
Ipu::~Ipu() = default;
void Ipu::reset() { (void)machine_; }
uint64_t Ipu::read_reg(uint32_t) { return 0ULL; }
void Ipu::write_reg(uint32_t, uint64_t) {}
void Ipu::write_in_fifo(const uint8_t*, size_t) {}
size_t Ipu::read_out_fifo(uint8_t*, size_t) { return 0; }
size_t Ipu::out_fifo_qwc() const { return 0; }
size_t Ipu::in_fifo_free_qwc() const { return 0; }
bool Ipu::has_irq() const { return false; }

struct Kernel::Impl {};
Kernel::Kernel(Machine& m) : machine_(m) {}
Kernel::~Kernel() = default;
void Kernel::reset() { (void)machine_; }
void Kernel::init_main_thread(uint32_t, uint32_t, uint32_t, uint32_t) {}
void Kernel::handle_syscall(EeState&) {}
void Kernel::handle_syscall_num(EeState&, int32_t) {}
void Kernel::tick_timers(uint64_t) {}
void Kernel::on_vblank_start() {}
void Kernel::on_vblank_end() {}
void Kernel::raise_intc(uint32_t) {}
void Kernel::raise_dmac(uint32_t) {}
void Kernel::dispatch_interrupts(EeState&) {}
bool Kernel::schedule(EeState&) { return false; }
uint32_t Kernel::read_timer_reg(uint32_t) { return 0u; }
void Kernel::write_timer_reg(uint32_t, uint32_t) {}
uint32_t Kernel::read_intc_reg(uint32_t) { return 0u; }
void Kernel::write_intc_reg(uint32_t, uint32_t) {}
bool Kernel::all_threads_waiting() const { return false; }
uint64_t Kernel::cycles_until_next_event() const { return 0ULL; }
uint64_t Kernel::vblank_count() const { return 0ULL; }
int32_t Kernel::current_thread_id() const { return 0; }
uint32_t Kernel::gs_imr() const { return 0u; }
void Kernel::set_gs_imr(uint32_t) {}

struct IopSif::Impl {};
IopSif::IopSif(Machine& m) : machine_(m) {}
IopSif::~IopSif() = default;
void IopSif::reset() { (void)machine_; }
bool IopSif::open_iso(const std::string&) { return false; }
void IopSif::set_memcard_dir(const std::string&, const std::string&) {}
void IopSif::set_host_dir(const std::string&) {}
void IopSif::set_input_provider(InputProviderFn) {}
uint32_t IopSif::read_sif_reg(uint32_t) { return 0u; }
void IopSif::write_sif_reg(uint32_t, uint32_t) {}
uint32_t IopSif::sif_get_reg(uint32_t) const { return 0u; }
void IopSif::sif_set_reg(uint32_t, uint32_t) {}
int32_t IopSif::sif_set_dma(uint32_t, uint32_t, uint32_t, uint32_t) { return 0; }
int32_t IopSif::sif_set_dma_list(uint32_t, int32_t) { return 0; }
int32_t IopSif::sif_dma_stat(int32_t) { return 0; }
void IopSif::on_sif1_dma(const uint8_t*, size_t) {}
size_t IopSif::pull_sif0_dma(uint8_t*, size_t) { return 0; }
bool IopSif::has_sif0_data() const { return false; }
void IopSif::tick(uint64_t) {}
void IopSif::on_vblank() {}
} // namespace cod3

using namespace cod3;

namespace {

int g_tests_run    = 0;
int g_tests_failed = 0;

#define CHECK(cond)                                                                              \
    do {                                                                                         \
        if (!(cond)) {                                                                           \
            std::fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, #cond);               \
            g_tests_failed++;                                                                    \
            return;                                                                              \
        }                                                                                        \
    } while (0)

#define RUN_TEST(fn)                                                                             \
    do {                                                                                         \
        const int before = g_tests_failed;                                                       \
        g_tests_run++;                                                                           \
        fn();                                                                                    \
        if (g_tests_failed == before) {                                                          \
            std::printf("  [PASS] %s\n", #fn);                                                   \
        } else {                                                                                 \
            std::printf("  [FAIL] %s\n", #fn);                                                   \
        }                                                                                        \
    } while (0)

inline Vec4f vec4(float x, float y, float z, float w) noexcept {
    Vec4f v{};
    v.x = x;
    v.y = y;
    v.z = z;
    v.w = w;
    return v;
}

// ============================================================================
// Mock GS Sink for GIF / XGKICK / VIF DIRECT Verification
// ============================================================================

struct MockGsRegWrite {
    uint8_t  reg;
    uint64_t val;
};

struct MockGsSink : public GsSink {
    std::vector<MockGsRegWrite> regs;
    std::vector<uint64_t>       hwregs;
    std::vector<uint64_t>       read_queue;
    size_t                      read_pos = 0;

    void clear() {
        regs.clear();
        hwregs.clear();
        read_queue.clear();
        read_pos = 0;
    }

    void write_reg(uint8_t reg, uint64_t val) override {
        regs.push_back({reg, val});
    }
    void write_hwreg(uint64_t val) override {
        hwregs.push_back(val);
    }
    void write_hwreg_bulk(const uint64_t* words_64bit, size_t count) override {
        hwregs.insert(hwregs.end(), words_64bit, words_64bit + count);
    }
    uint64_t read_hwreg() override {
        if (read_pos < read_queue.size()) return read_queue[read_pos++];
        return 0ULL;
    }
};

// ============================================================================
// Clean VU Microinstruction Encoders
// ============================================================================

inline constexpr uint32_t VU_I_BIT = 0x80000000u;
inline constexpr uint32_t VU_E_BIT = 0x40000000u;

inline uint32_t vu_up(uint32_t dest, uint32_t ft, uint32_t fs, uint32_t fd, uint32_t func, uint32_t flags = 0u) {
    return flags | ((dest & 0xFu) << 21) | ((ft & 0x1Fu) << 16) | ((fs & 0x1Fu) << 11) |
           ((fd & 0x1Fu) << 6) | (func & 0x3Fu);
}

inline uint32_t vu_up_sp2(uint32_t dest, uint32_t ft, uint32_t fs, uint32_t sp2, uint32_t flags = 0u) {
    const uint32_t fd   = (sp2 >> 2) & 0x1Fu;
    const uint32_t func = 0x3Cu | (sp2 & 3u);
    return vu_up(dest, ft, fs, fd, func, flags);
}

inline uint32_t vu_nop(uint32_t flags = 0u) {
    return vu_up_sp2(0, 0, 0, 0x2Fu, flags);
}

inline uint32_t vu_lo_op7(uint32_t op7, uint32_t dest, uint32_t t, uint32_t s, int32_t imm11) {
    return ((op7 & 0x7Fu) << 25) | ((dest & 0xFu) << 21) | ((t & 0x1Fu) << 16) |
           ((s & 0x1Fu) << 11) | (static_cast<uint32_t>(imm11) & 0x7FFu);
}

inline uint32_t vu_lo_imm15(uint32_t op7, uint32_t it, uint32_t is, uint32_t imm15) {
    return ((op7 & 0x7Fu) << 25) | (((imm15 >> 11) & 0xFu) << 21) |
           ((it & 0xFu) << 16) | ((is & 0xFu) << 11) | (imm15 & 0x7FFu);
}

inline uint32_t vu_lo_imm24(uint32_t op7, uint32_t imm24) {
    return ((op7 & 0x7Fu) << 25) | (imm24 & 0xFFFFFFu);
}

inline uint32_t vu_lo_imm12(uint32_t op7, uint32_t it, uint32_t imm12) {
    return ((op7 & 0x7Fu) << 25) | (((imm12 >> 11) & 1u) << 21) |
           ((it & 0xFu) << 16) | (imm12 & 0x7FFu);
}

inline uint32_t vu_lo_sp1(uint32_t it, uint32_t is, uint32_t id_or_imm5, uint32_t func) {
    return (0x40u << 25) | ((it & 0xFu) << 16) | ((is & 0xFu) << 11) |
           ((id_or_imm5 & 0x1Fu) << 6) | (func & 0x3Fu);
}

inline uint32_t vu_lo_sp2(uint32_t dest_or_ftf_fsf, uint32_t ft, uint32_t fs, uint32_t sp2) {
    const uint32_t fd   = (sp2 >> 2) & 0x1Fu;
    const uint32_t func = 0x3Cu | (sp2 & 3u);
    return (0x40u << 25) | ((dest_or_ftf_fsf & 0xFu) << 21) | ((ft & 0x1Fu) << 16) |
           ((fs & 0x1Fu) << 11) | (fd << 6) | func;
}

inline uint32_t vu_lo_nop() {
    return vu_lo_sp1(0, 0, 0, 0x35u);
}

struct VuPair {
    uint32_t lo;
    uint32_t up;
};

static void load_vu_prog(VuState& s, const std::vector<VuPair>& prog, uint32_t base_pc = 0u) {
    std::memset(s.micro_mem, 0, s.micro_size);
    for (size_t i = 0; i < prog.size(); ++i) {
        const uint32_t off = (base_pc + static_cast<uint32_t>(i * 8u)) & s.micro_mask;
        std::memcpy(s.micro_mem + off + 0u, &prog[i].lo, 4);
        std::memcpy(s.micro_mem + off + 4u, &prog[i].up, 4);
    }
    s.micro_gen++;
}

static bool compare_vu_states(const VuState& a, const VuState& b, bool check_mac_status) {
    for (int r = 0; r < 32; ++r) {
        for (int k = 0; k < 4; ++k) {
            if (a.vf[r].u[k] != b.vf[r].u[k]) {
                std::fprintf(stderr, "  DIFF VF[%d].%c: interp=0x%08X (%g) jit=0x%08X (%g)\n",
                             r, "xyzw"[k], a.vf[r].u[k], a.vf[r].f[k], b.vf[r].u[k], b.vf[r].f[k]);
                return false;
            }
        }
    }
    for (int k = 0; k < 4; ++k) {
        if (a.acc.u[k] != b.acc.u[k]) {
            std::fprintf(stderr, "  DIFF ACC.%c: interp=0x%08X jit=0x%08X\n",
                         "xyzw"[k], a.acc.u[k], b.acc.u[k]);
            return false;
        }
    }
    for (int i = 0; i < 16; ++i) {
        if (a.vi[i] != b.vi[i]) {
            std::fprintf(stderr, "  DIFF VI[%d]: interp=0x%04X jit=0x%04X\n", i, a.vi[i], b.vi[i]);
            return false;
        }
    }
    if (a.q != b.q) {
        std::fprintf(stderr, "  DIFF Q: interp=0x%08X jit=0x%08X\n", a.q, b.q);
        return false;
    }
    if (a.p != b.p) {
        std::fprintf(stderr, "  DIFF P: interp=0x%08X jit=0x%08X\n", a.p, b.p);
        return false;
    }
    if (a.i != b.i) {
        std::fprintf(stderr, "  DIFF I: interp=0x%08X jit=0x%08X\n", a.i, b.i);
        return false;
    }
    if (a.r != b.r) {
        std::fprintf(stderr, "  DIFF R: interp=0x%08X jit=0x%08X\n", a.r, b.r);
        return false;
    }
    if (a.clip != b.clip) {
        std::fprintf(stderr, "  DIFF CLIP: interp=0x%06X jit=0x%06X\n", a.clip, b.clip);
        return false;
    }
    if (a.tpc != b.tpc) {
        std::fprintf(stderr, "  DIFF TPC: interp=0x%X jit=0x%X\n", a.tpc, b.tpc);
        return false;
    }
    if (check_mac_status) {
        if (a.mac != b.mac) {
            std::fprintf(stderr, "  DIFF MAC: interp=0x%04X jit=0x%04X\n", a.mac, b.mac);
            return false;
        }
        if (a.status != b.status) {
            std::fprintf(stderr, "  DIFF STATUS: interp=0x%03X jit=0x%03X\n", a.status, b.status);
            return false;
        }
    }
    if (std::memcmp(a.data_mem, b.data_mem, a.data_size) != 0) {
        for (uint32_t off = 0; off < a.data_size; off += 4) {
            uint32_t wa = 0, wb = 0;
            std::memcpy(&wa, a.data_mem + off, 4);
            std::memcpy(&wb, b.data_mem + off, 4);
            if (wa != wb) {
                std::fprintf(stderr, "  DIFF DMEM[0x%04X]: interp=0x%08X jit=0x%08X\n", off, wa, wb);
                break;
            }
        }
        return false;
    }
    return true;
}

// ============================================================================
// TEST 1: VU Upper Vector Ops, VF0 Invariant, Write-Masking, PS2 Float Clamping
// ============================================================================

void test_vu_upper_ops_and_clamping() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto setup = [&](VuState& s) {
        s.vf[1] = vec4(1.5f, -2.5f, 3.0f, 4.0f);
        s.vf[2] = vec4(0.5f,  4.0f, -1.0f, 2.0f);
        s.vf[3] = vec4(3.0e38f, -3.0e38f, 10.0f, -0.25f);
        s.vf[4] = vec4(2.0f,  2.0f,  0.5f, 4.0f);
        s.vf[5] = vec4(1.0f,  2.0f,  3.0f, 1.0f);
        s.vf[6] = vec4(4.0f,  5.0f,  6.0f, 1.0f);
        s.vf[9] = vec4(-12.75f, 33.25f, -0.5f, 100.0f);
    };
    setup(s_i);
    setup(s_j);

    std::vector<VuPair> prog = {
        {f32_to_u32(2.5f), vu_up(0xF, 2, 1, 10, 0x28u, VU_I_BIT)},
        {vu_lo_nop(), vu_up(0xE, 2, 1, 11, 0x2Cu)},
        {vu_lo_nop(), vu_up(0xF, 2, 1, 12, 0x18u)},
        {vu_lo_nop(), vu_up_sp2(0xF, 2, 1, 0x2Au)},
        {vu_lo_nop(), vu_up(0xF, 2, 1, 13, 0x09u)},
        {vu_lo_nop(), vu_up(0xF, 0, 2, 14, 0x27u)},
        {vu_lo_nop(), vu_up(0xF, 4, 3, 15, 0x2Au)},
        {vu_lo_nop(), vu_up(0xF, 2, 1, 0, 0x28u)},
        {vu_lo_nop(), vu_up_sp2(0xE, 6, 5, 0x2Eu)},
        {vu_lo_nop(), vu_up(0xE, 5, 6, 16, 0x2Eu)},
        {vu_lo_nop(), vu_up_sp2(0xF, 17, 9, 0x1Du)},
        {vu_lo_nop(), vu_up_sp2(0xF, 18, 9, 0x15u)},
        {vu_lo_nop(), vu_up_sp2(0xF, 19, 18, 0x11u)},
        {vu_lo_nop(), vu_up(0xF, 2, 1, 20, 0x2Bu)},
        {vu_lo_nop(), vu_up(0xF, 2, 1, 21, 0x2Fu, VU_E_BIT)},
        {vu_lo_nop(), vu_up(0x8, 0, 1, 22, 0x22u)},
    };
    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    const uint32_t ci = interp.run_micro(s_i, 0u);
    const uint32_t cj = jit.run_micro(s_j, 0u);
    CHECK(ci == cj && ci == 16u);
    CHECK(compare_vu_states(s_i, s_j, false));

    CHECK(s_j.vf[0].x == 0.0f && s_j.vf[0].y == 0.0f && s_j.vf[0].z == 0.0f && s_j.vf[0].w == 1.0f);
    CHECK(s_j.vf[15].u[0] == 0x7F7FFFFFu);
    CHECK(s_j.vf[15].u[1] == 0xFF7FFFFFu);
    CHECK(s_j.vf[16].x == -3.0f && s_j.vf[16].y == 6.0f && s_j.vf[16].z == -3.0f);
    CHECK(s_j.vf[18].i[0] == -204 && s_j.vf[18].i[1] == 532);
    CHECK(s_j.vf[19].x == -12.75f && s_j.vf[19].y == 33.25f);
    CHECK(s_j.vf[22].x == 4.0f && s_j.vf[22].y == 0.0f);
}

// ============================================================================
// TEST 2: Dual-Issue Simultaneous Read Hazards + Q/P Pipelines + EFU
// ============================================================================

void test_vu_dual_issue_hazards_and_qp_pipelines() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto setup = [&](VuState& s) {
        s.vf[1] = vec4(10.0f, 20.0f, 30.0f, 40.0f);
        s.vf[2] = vec4(1.0f,  2.0f,  3.0f,  4.0f);
        s.vf[3] = vec4(3.0f,  4.0f,  0.0f,  2.0f);
        s.vf[4] = vec4(100.0f, 200.0f, 300.0f, 400.0f);
        s.q     = f32_to_u32(0.5f);
        s.i     = f32_to_u32(7.0f);
        s.vi[2] = 10u;
        Vec4f mem_q = vec4(5.0f, 6.0f, 7.0f, 8.0f);
        std::memcpy(s.data_mem + 10u * 16u, &mem_q, 16);
    };
    setup(s_i);
    setup(s_j);

    std::vector<VuPair> prog = {
        {vu_lo_op7(0x01u, 0xF, 0, 1, 0), vu_up(0xF, 2, 1, 1, 0x28u)},
        {vu_lo_op7(0x00u, 0xF, 4, 2, 0), vu_up(0xF, 2, 4, 5, 0x28u)},
        {f32_to_u32(3.0f), vu_up(0xF, 0, 2, 6, 0x22u, VU_I_BIT)},
        {vu_lo_sp2((3u << 2) | 3u, 2, 0, 0x38u), vu_up(0xF, 0, 2, 7, 0x1Cu)},
        {vu_lo_nop(), vu_up(0xF, 0, 2, 8, 0x1Cu)},
        {vu_lo_nop(), vu_up(0xF, 0, 2, 9, 0x1Cu)},
        {vu_lo_nop(), vu_up(0xF, 0, 2, 10, 0x1Cu)},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_up(0xF, 0, 2, 11, 0x1Cu)},
        {vu_lo_sp2((3u << 2) | 3u, 2, 0, 0x3Au), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_up(0xF, 0, 1, 12, 0x1Cu)},
        {vu_lo_sp2(0, 0, 3, 0x72u), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x7Bu), vu_nop()},
        {vu_lo_sp2(0xF, 13, 0, 0x64u), vu_nop()},
        {vu_lo_sp2((0u << 2) | 3u, 0, 0, 0x7Cu), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x7Bu), vu_nop()},
        {vu_lo_sp2(0xF, 14, 0, 0x64u), vu_nop()},
        {vu_lo_sp2((0u << 2) | 3u, 0, 0, 0x7Eu), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x7Bu), vu_nop(VU_E_BIT)},
        {vu_lo_sp2(0xF, 15, 0, 0x64u), vu_nop()},
    };
    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    const uint32_t ci = interp.run_micro(s_i, 0u);
    const uint32_t cj = jit.run_micro(s_j, 0u);
    CHECK(ci == cj);
    CHECK(compare_vu_states(s_i, s_j, false));

    Vec4f stored{};
    std::memcpy(&stored, s_j.data_mem, 16);
    CHECK(stored.x == 10.0f && stored.w == 40.0f);
    CHECK(s_j.vf[5].x == 101.0f && s_j.vf[5].w == 404.0f);
    CHECK(s_j.vf[4].x == 5.0f && s_j.vf[4].w == 8.0f);
    CHECK(s_j.vf[6].x == 8.0f);
    CHECK(s_j.vf[10].w == 2.0f);
    CHECK(s_j.vf[11].w == 1.0f);
    CHECK(s_j.vf[13].x == 5.0f);
    CHECK(std::fabs(s_j.vf[14].x - std::sin(1.0f)) < 1e-4f);
    CHECK(std::fabs(s_j.vf[15].x - std::exp(-1.0f)) < 1e-3f);
}

// ============================================================================
// TEST 3: CLIP 4-Cycle Pipeline, MAC/STATUS Flags, Branches, Delay Slots, E-bit
// ============================================================================

void test_vu_clip_mac_status_and_branches() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto setup = [&](VuState& s) {
        s.vf[1] = vec4( 2.0f,  0.5f, -3.0f, 1.0f);
        s.vf[2] = vec4(-5.0f,  5.0f,  0.0f, 2.0f);
        s.vf[3] = vec4( 0.0f, -1.0f,  0.0f, 1.0f);
        s.vi[3] = 5u;
        s.vi[4] = 0u;
    };
    setup(s_i);
    setup(s_j);

    std::vector<VuPair> prog = {
        {vu_lo_imm24(0x11u, 0x000000u), vu_nop()},
        {vu_lo_nop(), vu_up_sp2(0xE, 1, 1, 0x1Fu)},
        {vu_lo_nop(), vu_up_sp2(0xE, 2, 2, 0x1Fu)},
        {vu_lo_nop(), vu_up(0xF, 3, 3, 0, 0x2Cu)},
        {vu_lo_op7(0x1Cu, 0, 5, 0, 0), vu_nop()},
        {vu_lo_op7(0x1Cu, 0, 6, 0, 0), vu_nop()},
        {vu_lo_op7(0x1Cu, 0, 7, 0, 0), vu_nop()},
        {vu_lo_imm12(0x16u, 8, 0xFFFu), vu_nop()},
        {vu_lo_imm24(0x12u, 0x000006u), vu_nop()},
        {vu_lo_sp1(3, 4, 4, 0x30u), vu_nop()},
        {vu_lo_sp1(3, 3, 0x1Fu, 0x32u), vu_nop()},
        {vu_lo_op7(0x2Du, 0, 0, 3, -3), vu_nop()},
        {vu_lo_imm15(0x08u, 9, 9, 1u), vu_nop()},
        {vu_lo_op7(0x21u, 0, 11, 0, 2), vu_nop()},
        {vu_lo_imm15(0x08u, 12, 0, 77u), vu_nop()},
        {vu_lo_nop(), vu_nop(VU_E_BIT)},
        {vu_lo_op7(0x24u, 0, 0, 11, 0), vu_nop()},
        {vu_lo_imm15(0x08u, 13, 0, 99u), vu_nop()},
    };
    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    const uint32_t ci = interp.run_micro(s_i, 0u);
    const uint32_t cj = jit.run_micro(s_j, 0u);
    CHECK(ci == cj);
    CHECK(compare_vu_states(s_i, s_j, true));

    CHECK(s_j.vi[5] == 0x000u);
    CHECK(s_j.vi[6] == 0x021u);
    CHECK(s_j.vi[7] == 0x846u);
    CHECK(s_j.vi[1] == 1u);
    CHECK((s_j.vi[8] & 0x01u) != 0u);
    CHECK(s_j.vi[4] == 15u);
    CHECK(s_j.vi[9] == 5u);
    CHECK(s_j.vi[11] == 15u);
    CHECK(s_j.vi[12] == 77u);
    CHECK(s_j.vi[13] == 99u);
}

// ============================================================================
// TEST 4: Branch Delay-Slot Mutation, JALR/JR, E-bit+Branch MSCNT, RNG, ILW/ISW, FDIV Edge Cases
// ============================================================================

void test_vu_edge_cases_rng_mem_fdiv_and_mscnt() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto setup = [&](VuState& s) {
        s.vf[1] = vec4(0.0f, -9.0f, 5.0f, 0.0f);
        s.vf[2] = vec4(1.0f, 2.0f, 3.0f, 4.0f);
        s.vi[1] = 0xFFFEu; // -2 (signed)
        s.vi[2] = 0xFFFEu; // -2
        s.vi[3] = 20u;     // Stack pointer for LQD/SQD
        s.vi[4] = 15u;     // JALR target idx = 15
    };
    setup(s_i);
    setup(s_j);

    std::vector<VuPair> prog = {
        // 0: IBEQ vi1, vi2, +2 (taken! target = 0+1+2 = 3)
        {vu_lo_op7(0x28u, 0, 1, 2, 2), vu_nop()},
        // 1: Delay slot mutates vi1 -> MUST NOT cancel already-evaluated IBEQ!
        {vu_lo_imm15(0x08u, 1, 1, 5u), vu_nop()}, // vi1 = 3
        // 2: Skipped! (would corrupt vi5 if branch not taken)
        {vu_lo_imm15(0x08u, 5, 0, 0xBEEFu), vu_nop()},
        // 3: IBLTZ vi2 (-2 < 0 -> taken to 6) + MFIR vf5, vi2 (sign-extends 0xFFFE -> 0xFFFFFFFE!)
        {vu_lo_op7(0x2Cu, 0, 0, 2, 2), vu_nop()},
        // 4: Delay slot: MFIR.xyzw vf5, vi2
        {vu_lo_sp2(0xF, 5, 2, 0x3Du), vu_nop()},
        // 5: Skipped!
        {vu_lo_imm15(0x08u, 5, 0, 0xDEADu), vu_nop()},
        // 6: SQD vf5, (--vi3) -> stores at qw 19, vi3=19
        {vu_lo_sp2(0xF, 3, 5, 0x37u), vu_nop()},
        // 7: ILWR.x vi6, (vi3) -> reads 0xFFFE back from qw 19
        {vu_lo_sp2(0x8, 6, 3, 0x3Eu), vu_nop()},
        // 8: ISW.y vi1, 1(vi3) -> stores vi1=3 into qw 20 lane Y
        {vu_lo_op7(0x05u, 0x4, 1, 3, 1), vu_nop()},
        // 9: RINIT R, vf2.x + RNEXT vf6 + RXOR vf2.y + RGET vf7
        {vu_lo_sp2(0u, 0, 2, 0x42u), vu_nop()},
        {vu_lo_sp2(0xF, 6, 0, 0x40u), vu_nop()},
        {vu_lo_sp2(1u, 0, 2, 0x43u), vu_nop()},
        {vu_lo_sp2(0xF, 7, 0, 0x41u), vu_nop()},
        // 13: JALR vi7, vi4 (jumps to 15, vi7 = 15)
        {vu_lo_op7(0x25u, 0, 7, 4, 0), vu_nop()},
        // 14: Delay slot: DIV Q, vf1.z (5.0), vf1.x (0.0) -> +FMAX, sets D & DS status bits!
        {vu_lo_sp2((0u << 2) | 2u, 1, 1, 0x38u), vu_nop()},
        // 15: Subroutine: WAITQ + SQRT Q, vf1.y (-9.0 -> 3.0, sets I & IS!)
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_up(0xF, 0, 0, 8, 0x20u)}, // ADDq vf8, vf0, Q (sees +FMAX!)
        // 16: SQRT Q, vf1.y (-9.0)
        {vu_lo_sp2((1u << 2) | 0u, 1, 0, 0x39u), vu_nop()},
        // 17: WAITQ + FSAND vi8, 0xFFF (reads status) [E-bit + B +2 -> TPC = 20 for MSCNT!]
        {vu_lo_op7(0x20u, 0, 0, 0, 2), vu_nop(VU_E_BIT)},
        // 18: E-bit delay slot: WAITQ
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_up(0xF, 0, 0, 9, 0x20u)}, // ADDq vf9, vf0, Q (sees 3.0!)
        // 19: Skipped
        {vu_lo_nop(), vu_nop()},
        // 20: MSCNT entry point! Reads FSAND vi9, 0xFFF and halts
        {vu_lo_imm12(0x16u, 9, 0xFFFu), vu_nop(VU_E_BIT)},
        // 21: E-bit delay slot: IADDIU vi10, vi0, 1234
        {vu_lo_imm15(0x08u, 10, 0, 1234u), vu_nop()},
    };
    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    const uint32_t ci1 = interp.run_micro(s_i, 0u);
    const uint32_t cj1 = jit.run_micro(s_j, 0u);
    CHECK(ci1 == cj1);
    CHECK(compare_vu_states(s_i, s_j, true));
    CHECK(s_j.tpc == 20u);
    CHECK(s_j.vi[5] == 0u);
    CHECK(s_j.vf[5].u[0] == 0xFFFFFFFEu);
    CHECK(s_j.vi[6] == 0xFFFEu);
    CHECK(s_j.vf[8].u[0] == 0x7F7FFFFFu); // 5.0 / 0.0 -> +FMAX
    CHECK(s_j.vf[9].x == 3.0f);           // sqrt(|-9.0|) = 3.0

    // Resume via MSCNT from tpc (20 * 8 = 160)!
    const uint32_t ci2 = interp.run_micro(s_i, s_i.tpc << 3);
    const uint32_t cj2 = jit.run_micro(s_j, s_j.tpc << 3);
    CHECK(ci2 == cj2);
    CHECK(compare_vu_states(s_i, s_j, true));
    CHECK(s_j.vi[10] == 1234u);
    CHECK((s_j.vi[9] & (0x10u << 6)) != 0u); // IS sticky bit set from sqrt(-9)
    CHECK((s_j.vi[9] & (0x20u << 6)) != 0u); // DS sticky bit set from 5/0
}

// ============================================================================
// TEST 5: COD3-Style VU1 Vertex Transform + XGKICK -> GIF PATH1 -> Mock GS
// ============================================================================

void test_vu1_cod3_vertex_pipeline_and_xgkick() {
    Machine m_i{}, m_j{};
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    MockGsSink gs_i, gs_j;
    Gif gif_i(m_i), gif_j(m_j);
    VuState vu_i{}, vu_j{};
    interp.reset(vu_i, true);
    interp.reset(vu_j, true);

    m_i.gs_sink = &gs_i; m_i.gif = &gif_i; m_i.vu1_state = &vu_i;
    m_j.gs_sink = &gs_j; m_j.gif = &gif_j; m_j.vu1_state = &vu_j;
    vu_i.machine_ptr = &m_i; vu_i.gif_ptr = &gif_i;
    vu_j.machine_ptr = &m_j; vu_j.gif_ptr = &gif_j;

    constexpr uint32_t kNumVerts = 32;

    auto init_data = [&](VuState& s) {
        s.top  = 0u;
        s.itop = kNumVerts;
        Vec4f mvp[4] = {
            vec4( 2.0f,  0.0f,  0.0f, 0.0f),
            vec4( 0.0f, -2.0f,  0.0f, 0.0f),
            vec4( 0.0f,  0.0f,  1.0f, 0.0f),
            vec4(2048.0f, 2048.0f, 100.0f, 1.0f),
        };
        std::memcpy(s.data_mem + 0, mvp, sizeof(mvp));

        uint64_t gtag_lo = (kNumVerts & 0x7FFFu) | (1ULL << 15) | (1ULL << 46) | (4ULL << 47) | (1ULL << 60);
        uint64_t gtag_hi = 0x5ULL;
        std::memcpy(s.data_mem + 4 * 16 + 0, &gtag_lo, 8);
        std::memcpy(s.data_mem + 4 * 16 + 8, &gtag_hi, 8);

        for (uint32_t i = 0; i < kNumVerts; ++i) {
            Vec4f v = vec4(static_cast<float>(i) * 4.0f - 64.0f,
                           static_cast<float>(i % 7) * 3.0f,
                           static_cast<float>(i) * 10.0f + 1.0f,
                           1.0f);
            std::memcpy(s.data_mem + (16 + i) * 16, &v, 16);
        }
    };
    init_data(vu_i);
    init_data(vu_j);

    std::vector<VuPair> prog = {
        {vu_lo_op7(0x00u, 0xF, 1, 0, 0), vu_nop()},
        {vu_lo_op7(0x00u, 0xF, 2, 0, 1), vu_nop()},
        {vu_lo_op7(0x00u, 0xF, 3, 0, 2), vu_nop()},
        {vu_lo_op7(0x00u, 0xF, 4, 0, 3), vu_nop()},
        {vu_lo_op7(0x00u, 0xF, 5, 0, 4), vu_nop()},
        {vu_lo_op7(0x01u, 0xF, 0, 5, 64), vu_nop()},
        {vu_lo_imm15(0x08u, 1, 0, 16u), vu_nop()},
        {vu_lo_imm15(0x08u, 2, 0, 65u), vu_nop()},
        {vu_lo_sp2(0, 3, 0, 0x69u), vu_nop()},
        {vu_lo_imm15(0x08u, 4, 0, 64u), vu_nop()},
        {vu_lo_sp2(0xF, 10, 1, 0x34u), vu_nop()},
        {vu_lo_nop(), vu_up_sp2(0xF, 10, 1, 0x18u)},
        {vu_lo_nop(), vu_up_sp2(0xF, 10, 2, 0x09u)},
        {vu_lo_nop(), vu_up_sp2(0xF, 10, 3, 0x0Au)},
        {vu_lo_nop(), vu_up(0xF, 10, 4, 11, 0x0Bu)},
        {vu_lo_sp1(3, 3, 0x1Fu, 0x32u), vu_up_sp2(0xF, 12, 11, 0x15u)},
        {vu_lo_op7(0x2Du, 0, 0, 3, -7), vu_nop()},
        {vu_lo_sp2(0xF, 2, 12, 0x35u), vu_nop()},
        {vu_lo_sp2(0, 0, 4, 0x6Cu), vu_nop(VU_E_BIT)},
        {vu_lo_nop(), vu_nop()},
    };
    load_vu_prog(vu_i, prog);
    load_vu_prog(vu_j, prog);

    const uint32_t ci = interp.run_micro(vu_i, 0u);
    const uint32_t cj = jit.run_micro(vu_j, 0u);
    CHECK(ci == cj);
    CHECK(compare_vu_states(vu_i, vu_j, false));

    CHECK(gs_i.regs.size() == 1u + kNumVerts);
    CHECK(gs_j.regs.size() == gs_i.regs.size());
    for (size_t k = 0; k < gs_i.regs.size(); ++k) {
        CHECK(gs_i.regs[k].reg == gs_j.regs[k].reg);
        CHECK(gs_i.regs[k].val == gs_j.regs[k].val);
    }
    CHECK(gs_j.regs[0].reg == GsReg::PRIM && gs_j.regs[0].val == 4ULL);
    CHECK(gs_j.regs[1].reg == GsReg::XYZ2);
    CHECK(jit.stats().xgkicks == 1u);
}

// ============================================================================
// TEST 6: VU0 COP2 Macro Mode + VU0->VU1 Peer Register Mapping
// ============================================================================

void test_vu0_cop2_macro_mode() {
    VuInterp interp;
    VuState vu0{}, vu1{};
    interp.reset(vu0, false);
    interp.reset(vu1, true);
    vu0.vu1_peer = &vu1;

    vu0.vf[1] = vec4(1.0f, 2.0f, 3.0f, 1.0f);
    vu0.vf[2] = vec4(4.0f, 5.0f, 6.0f, 2.0f);
    vu1.vf[7] = vec4(9.0f, 8.0f, 7.0f, 6.0f);

    const uint32_t cop2_base = (0x12u << 26) | (1u << 25);
    interp.exec_cop2_macro(vu0, cop2_base | vu_up(0xF, 2, 1, 3, 0x28u));
    CHECK(vu0.vf[3].x == 5.0f && vu0.vf[3].y == 7.0f && vu0.vf[3].z == 9.0f && vu0.vf[3].w == 3.0f);

    interp.exec_cop2_macro(vu0, cop2_base | (0x3u << 23) | (0x3u << 21) | (2u << 16) | (0u << 11) | (0x0Eu << 6) | 0x3Cu);
    CHECK(interp.read_vi(vu0, 22u) == f32_to_u32(0.5f));

    interp.exec_cop2_macro(vu0, cop2_base | vu_up(0xF, 0, 3, 4, 0x1Cu));
    CHECK(vu0.vf[4].x == 2.5f && vu0.vf[4].w == 1.5f);

    interp.write_vi(vu0, 1u, 0x407u);
    interp.exec_cop2_macro(vu0, cop2_base | (0xFu << 21) | (5u << 16) | (1u << 11) | (0x0Du << 6) | 0x3Cu);
    CHECK(vu0.vf[5].x == 9.0f && vu0.vf[5].y == 8.0f && vu0.vf[5].z == 7.0f && vu0.vf[5].w == 6.0f);
    CHECK(vu0.vi[1] == 0x408u);
}

// ============================================================================
// TEST 7: Direct ARM64 MAP_JIT Compilation Speed (200 DISTINCT VU1 Programs < 50 ms!)
// ============================================================================

void test_vu_jit_compile_speed_200_programs() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init(16u * 1024u * 1024u));
    jit.attach_interp(&interp);

    VuState vu{};
    interp.reset(vu, true);
    vu.vf[1] = vec4(1.0f, 2.0f, 3.0f, 4.0f);
    vu.vf[2] = vec4(0.5f, 0.5f, 0.5f, 0.5f);

    const auto t0 = std::chrono::steady_clock::now();
    for (uint32_t p = 0; p < 200u; ++p) {
        // Build 200 genuinely DISTINCT 80-instruction COD3-sized VU1 microprograms
        std::vector<VuPair> prog;
        prog.reserve(80);
        // Unique immediate `p + 1` in vi2 guarantees 200 distinct hashes!
        prog.push_back({vu_lo_imm15(0x08u, 2, 0, p + 1u), vu_nop()});
        prog.push_back({vu_lo_imm15(0x08u, 1, 0, (p % 6u) + 1u), vu_nop()});
        for (uint32_t k = 0; k < 72u; ++k) {
            const uint32_t dst = ((k + p) % 20u) + 3u;
            const uint32_t op  = (k & 1u) ? 0x28u : 0x2Au;
            prog.push_back({vu_lo_nop(), vu_up(0xF, 2, 1, dst, op)});
        }
        prog.push_back({vu_lo_sp1(1, 1, 0x1Fu, 0x32u), vu_nop()});
        prog.push_back({vu_lo_op7(0x2Du, 0, 0, 1, -74), vu_nop()});
        prog.push_back({vu_lo_nop(), vu_nop()});
        prog.push_back({vu_lo_nop(), vu_nop(VU_E_BIT)});
        prog.push_back({vu_lo_nop(), vu_nop()});

        load_vu_prog(vu, prog);
        const uint32_t cyc = jit.run_micro(vu, 0u);
        CHECK(cyc > 70u);
        CHECK(vu.vi[2] == p + 1u);
    }
    const auto t1 = std::chrono::steady_clock::now();
    const double total_ms   = std::chrono::duration<double, std::milli>(t1 - t0).count();
    const double compile_ms = static_cast<double>(jit.stats().compile_us) / 1000.0;
    std::printf("    [PERF] Compiled + ran 200 DISTINCT VU1 programs in %.2f ms total (compile=%.2f ms, %.3f ms/prog, %zu KiB ARM64)\n",
                total_ms, compile_ms, compile_ms / 200.0, jit.stats().jit_code_bytes / 1024u);
    CHECK(jit.stats().jit_compiles == 200u);
    CHECK(compile_ms < 50.0);

    // Re-running the same program hits L1 cache with zero recompiles!
    const uint64_t hits_before = jit.stats().jit_hits;
    jit.run_micro(vu, 0u);
    CHECK(jit.stats().jit_compiles == 200u);
    CHECK(jit.stats().jit_hits == hits_before + 1u);
}

// ============================================================================
// TEST 8: VIF1 UNPACK (All Formats + Skipping/Filling + STMOD + Mask + Double Buffer)
// ============================================================================

void test_vif1_unpack_and_double_buffering() {
    Machine m{};
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);
    VuState vu1{};
    interp.reset(vu1, true);
    MockGsSink gs;
    Gif gif(m);
    Vif vif1(1, m);

    m.vu1_state = &vu1;
    m.vu_interp = &interp;
    m.vu_jit    = &jit;
    m.gif       = &gif;
    m.gs_sink   = &gs;
    vu1.machine_ptr = &m;

    auto read_vu_qw = [&](uint32_t qw) -> Vec4f {
        Vec4f v{};
        std::memcpy(&v, vu1.data_mem + (qw & 0x3FFu) * 16u, 16);
        return v;
    };

    std::vector<uint32_t> stream;
    stream.push_back((0x01u << 24) | (1u << 8) | 1u);
    stream.push_back((0x6Cu << 24) | (1u << 16) | 0u);
    stream.push_back(0x11111111u);
    stream.push_back(0x22222222u);
    stream.push_back(0x33333333u);
    stream.push_back(0x44444444u);

    stream.push_back((0x69u << 24) | (2u << 16) | 1u);
    stream.push_back(0x0002FFFFu);
    stream.push_back(0x0004FFFDu);
    stream.push_back(0x0006FFFBu);

    stream.push_back((0x6Fu << 24) | (1u << 16) | 3u);
    stream.push_back(0x8000u | (1u << 10) | (15u << 5) | 31u);

    stream.push_back((0x62u << 24) | (2u << 16) | (1u << 14) | 4u);
    stream.push_back(0x0000FF80u);

    vif1.write_fifo(stream.data(), stream.size());

    CHECK(read_vu_qw(0).u[0] == 0x11111111u && read_vu_qw(0).u[3] == 0x44444444u);
    CHECK(read_vu_qw(1).i[0] == -1 && read_vu_qw(1).i[1] == 2 && read_vu_qw(1).i[2] == -3);
    CHECK(read_vu_qw(2).i[0] ==  4 && read_vu_qw(2).i[1] == -5 && read_vu_qw(2).i[2] == 6);
    CHECK(read_vu_qw(3).u[0] == (31u << 3) && read_vu_qw(3).u[1] == (15u << 3) &&
          read_vu_qw(3).u[2] == (1u << 3)  && read_vu_qw(3).u[3] == (1u << 7));
    CHECK(read_vu_qw(4).u[0] == 0x80u && read_vu_qw(4).u[3] == 0x80u);
    CHECK(read_vu_qw(5).u[0] == 0xFFu && read_vu_qw(5).u[3] == 0xFFu);

    stream.clear();
    stream.push_back((0x03u << 24) | 100u);
    stream.push_back((0x02u << 24) | 50u);
    stream.push_back(0x30u << 24);
    stream.push_back(10u); stream.push_back(20u); stream.push_back(30u); stream.push_back(40u);
    stream.push_back((0x05u << 24) | 2u);
    stream.push_back((0x01u << 24) | (1u << 8) | 3u);
    stream.push_back((0x6Cu << 24) | (2u << 16) | (1u << 15) | 0u);
    stream.push_back(1u); stream.push_back(2u); stream.push_back(3u); stream.push_back(4u);
    stream.push_back(5u); stream.push_back(6u); stream.push_back(7u); stream.push_back(8u);
    stream.push_back((0x05u << 24) | 0u);
    stream.push_back((0x01u << 24) | (2u << 8) | 1u);
    stream.push_back((0x60u << 24) | (4u << 16) | 200u);
    stream.push_back(0xAAu);
    stream.push_back(0xBBu);
    stream.push_back((0x4Au << 24) | (2u << 16) | 0u);
    stream.push_back(vu_lo_sp2(0, 1, 0, 0x68u));
    stream.push_back(vu_nop(VU_E_BIT));
    stream.push_back(vu_lo_sp2(0, 2, 0, 0x69u));
    stream.push_back(vu_nop());
    stream.push_back((0x04u << 24) | 42u);
    stream.push_back((0x14u << 24) | 0u);

    vif1.write_fifo(stream.data(), stream.size());

    CHECK(read_vu_qw(100).u[0] == 11u && read_vu_qw(100).u[3] == 44u);
    CHECK(read_vu_qw(103).u[0] == 16u && read_vu_qw(103).u[3] == 52u);
    CHECK(read_vu_qw(200).u[0] == 0xAAu);
    CHECK(read_vu_qw(201).u[0] == 16u && read_vu_qw(201).u[3] == 52u);
    CHECK(read_vu_qw(202).u[0] == 0xBBu);
    CHECK(read_vu_qw(203).u[0] == 16u && read_vu_qw(203).u[3] == 52u);
    CHECK(vu1.vi[1] == 100u);
    CHECK(vu1.vi[2] == 42u);
    CHECK(vif1.state().tops == 150u);
}

// ============================================================================
// TEST 9: DMAC Chain Tags (CNT/REF/CALL/RET/END/TTE/REFS Stall) + SPR + GIF PATH2/3
// ============================================================================

void test_dmac_chains_spr_and_gif_paths() {
    Machine m{};
    Memory mem;
    CHECK(mem.init());
    MockGsSink gs;
    VuInterp interp;
    VuState vu1{};
    interp.reset(vu1, true);
    Gif gif(m);
    Vif vif1(1, m);
    Dmac dmac(m);

    m.mem       = &mem;
    m.gs_sink   = &gs;
    m.vu1_state = &vu1;
    m.vu_interp = &interp;
    m.gif       = &gif;
    m.vif1      = &vif1;
    m.dmac      = &dmac;
    mem.attach(&m);

    dmac.write_reg(0x1000E010u, 1u << 18);
    CHECK((dmac.stat() & (1u << 18)) != 0u);
    dmac.write_reg(0x1000E010u, 1u << 18);
    CHECK((dmac.stat() & (1u << 18)) == 0u);
    dmac.write_reg(0x1000E010u, 1u << 18);

    uint8_t* ram = mem.ram();
    auto put_tag = [&](uint32_t addr, uint16_t qwc, uint32_t id, uint32_t next_addr, uint64_t tte_hi = 0ULL) {
        const uint32_t lo = qwc | ((id & 7u) << 28);
        std::memcpy(ram + addr + 0, &lo, 4);
        std::memcpy(ram + addr + 4, &next_addr, 4);
        std::memcpy(ram + addr + 8, &tte_hi, 8);
    };
    auto put_qw = [&](uint32_t addr, uint64_t lo, uint64_t hi) {
        std::memcpy(ram + addr + 0, &lo, 8);
        std::memcpy(ram + addr + 8, &hi, 8);
    };

    put_tag(0x10000u, 0u, 5u, 0x20000u);
    put_tag(0x10010u, 3u, 3u, 0x30000u);
    put_tag(0x10020u, 3u, 7u, 0u);
    put_qw(0x10030u, 2ULL | (1ULL << 15) | (2ULL << 58), 0ULL);
    put_qw(0x10040u, 0x1122334455667788ULL, 0x99AABBCCDDEEFF00ULL);
    put_qw(0x10050u, 0xCAFEBABEDEADBEEFULL, 0x0123456789ABCDEFULL);

    put_tag(0x20000u, 4u, 6u, 0u);
    put_qw(0x20010u, 1ULL | (1ULL << 15) | (1ULL << 46) | (3ULL << 47) | (3ULL << 60), 0x512ULL);
    put_qw(0x20020u,
           static_cast<uint64_t>(f32_to_u32(0.25f)) | (static_cast<uint64_t>(f32_to_u32(0.75f)) << 32),
           static_cast<uint64_t>(f32_to_u32(0.5f)));
    put_qw(0x20030u, 0x10ULL | (0x20ULL << 32), 0x30ULL | (0x80ULL << 32));
    put_qw(0x20040u, 0x0100ULL | (0x0200ULL << 32), 0x12345678ULL | (0x8000ULL << 32));

    put_qw(0x30000u, 1ULL | (1ULL << 15) | (1ULL << 58) | (3ULL << 60), 0x03AULL);
    put_qw(0x30010u, 0xAA00000000000000ULL, 0x000000200010ULL);
    put_qw(0x30020u, 0x0006ULL, 0xDEADBEEFULL);

    uint32_t msk_on = (0x06u << 24) | (1u << 15);
    vif1.write_fifo(&msk_on, 1);
    CHECK(gif.path3_masked());

    dmac.write_reg(0x1000A030u, 0x10000u);
    dmac.write_reg(0x1000A020u, 0u);
    dmac.write_reg(0x1000A000u, (1u << 2) | (1u << 8));
    CHECK(dmac.is_channel_active(DmaChannelId::GIF));
    CHECK(gs.regs.empty());

    uint32_t msk_off = (0x06u << 24);
    vif1.write_fifo(&msk_off, 1);
    CHECK(!dmac.is_channel_active(DmaChannelId::GIF));
    CHECK(dmac.has_irq());

    CHECK(gs.regs.size() == 7u);
    CHECK(gs.regs[0].reg == GsReg::PRIM  && gs.regs[0].val == 3ULL);
    CHECK(gs.regs[1].reg == GsReg::ST);
    CHECK(gs.regs[2].reg == GsReg::RGBAQ && (gs.regs[2].val >> 32) == f32_to_u32(0.5f));
    CHECK(gs.regs[2].val == (0x80302010ULL | (static_cast<uint64_t>(f32_to_u32(0.5f)) << 32)));
    CHECK(gs.regs[3].reg == GsReg::XYZ3  && gs.regs[3].val == (0x0100ULL | (0x0200ULL << 16) | (0x12345678ULL << 32)));
    CHECK(gs.regs[4].reg == GsReg::FOG   && gs.regs[4].val == 0xAA00000000000000ULL);
    CHECK(gs.regs[5].reg == GsReg::UV    && gs.regs[5].val == 0x000000200010ULL);
    CHECK(gs.regs[6].reg == GsReg::PRIM  && gs.regs[6].val == 6ULL);
    CHECK(gs.hwregs.size() == 4u);
    CHECK(gs.hwregs[0] == 0x1122334455667788ULL && gs.hwregs[3] == 0x0123456789ABCDEFULL);

    gs.clear();
    dmac.write_reg(0x1000E000u, 1u | (1u << 6));
    dmac.write_reg(0x1000E060u, 0x40000u);

    const uint64_t tte_direct2 = static_cast<uint64_t>(0x00000000u) |
                                 (static_cast<uint64_t>((0x50u << 24) | 2u) << 32);
    put_tag(0x45000u, 2u, 4u, 0x50000u, tte_direct2);
    put_tag(0x45010u, 0u, 7u, 0u, 0ULL);
    put_qw(0x50000u, 1ULL | (1ULL << 15) | (1ULL << 60), 0xEULL);
    put_qw(0x50010u, 0x123456789ABCDEF0ULL, GsReg::SIGNAL);

    dmac.write_reg(0x10009030u, 0x45000u);
    dmac.write_reg(0x10009020u, 0u);
    dmac.write_reg(0x10009000u, 1u | (1u << 2) | (1u << 6) | (1u << 8));
    CHECK(dmac.is_channel_active(DmaChannelId::VIF1));
    CHECK(gs.regs.empty());

    dmac.write_reg(0x1000E060u, 0x60000u);
    CHECK(!dmac.is_channel_active(DmaChannelId::VIF1));
    CHECK(gs.regs.size() == 1u);
    CHECK(gs.regs[0].reg == GsReg::SIGNAL && gs.regs[0].val == 0x123456789ABCDEF0ULL);

    dmac.write_reg(0x1000E000u, 1u);
    for (uint32_t i = 0; i < 8u; ++i) {
        put_qw(0x60000u + i * 16u, 0x1000ULL + i, 0x2000ULL + i);
    }
    dmac.write_reg(0x1000E030u, (1u << 16) | 1u);
    dmac.write_reg(0x1000D410u, 0x60000u);
    dmac.write_reg(0x1000D480u, 0x0000u);
    dmac.write_reg(0x1000D420u, 4u);
    dmac.write_reg(0x1000D400u, (2u << 2) | (1u << 8));
    CHECK(!dmac.is_channel_active(DmaChannelId::TO_SPR));

    dmac.write_reg(0x1000D010u, 0x70000u);
    dmac.write_reg(0x1000D080u, 0x0000u);
    dmac.write_reg(0x1000D020u, 4u);
    dmac.write_reg(0x1000D000u, (0u << 2) | (1u << 8));
    CHECK(!dmac.is_channel_active(DmaChannelId::FROM_SPR));

    for (uint32_t i = 0; i < 4u; ++i) {
        uint64_t lo = 0, hi = 0;
        std::memcpy(&lo, ram + 0x70000u + i * 16u, 8);
        std::memcpy(&hi, ram + 0x70000u + i * 16u + 8u, 8);
        CHECK(lo == 0x1000ULL + i * 2u && hi == 0x2000ULL + i * 2u);
    }
}

// ============================================================================
// TEST 10: VIF1 I-bit STAT.INT Stall & FBRST.STC (8) Step-by-Step Resume (COD3 WaitForVIF1Interrupt)
// ============================================================================

void test_vif1_ibit_stall_and_fbrst_stc_resume() {
    Machine m{};
    VuInterp interp;
    VuState vu1{};
    interp.reset(vu1, true);
    Vif vif1(1, m);

    m.vu1_state = &vu1;
    m.vu_interp = &interp;
    m.vif1      = &vif1;

    auto read_vu_w0 = [&](uint32_t qw) -> uint32_t {
        uint32_t w = 0u;
        std::memcpy(&w, vu1.data_mem + (qw & 0x3FFu) * 16u, 4);
        return w;
    };

    // Single VIF1 stream with 4 I-bit commands (matching COD3's 4-node VIF1 DMA chain):
    //   1. MARK(0x1111) [I]
    //   2. STCYCL(1,1) + UNPACK S-32 num=1 addr=0 [I] (data=0xAAAA0001)
    //   3. MARK(0x2222) + FLUSHA [I]
    //   4. UNPACK S-32 num=1 addr=1 (data=0xBBBB0002) + MARK(0x3333) [I]
    //   5. MARK(0x4444) (trailing command after 4th stall)
    std::vector<uint32_t> stream = {
        0x87001111u,                        // #1: MARK 0x1111 [I]
        (0x01u << 24) | (1u << 8) | 1u,     // STCYCL 1,1
        0x80000000u | (0x60u << 24) | (1u << 16) | 0u, // #2: UNPACK S-32 addr=0 [I]
        0xAAAA0001u,                        // payload for #2 (must complete BEFORE stalling!)
        0x07002222u,                        // MARK 0x2222 (no I)
        0x80000000u | (0x13u << 24),        // #3: FLUSHA [I]
        (0x60u << 24) | (1u << 16) | 1u,    // UNPACK S-32 addr=1 (no I)
        0xBBBB0002u,
        0x87003333u,                        // #4: MARK 0x3333 [I]
        0x07004444u,                        // trailing MARK 0x4444
    };

    vif1.write_fifo(stream.data(), stream.size());

    // Stall #1: MARK=0x1111 executed, STAT.INT (bit 11) set, UNPACK #2 NOT executed yet!
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) != 0u);
    CHECK(vif1.read_reg(0x10003C30u) == 0x1111u);
    CHECK(read_vu_w0(0) == 0u);

    // ISR #1 writes VIF1_FBRST = 8 (STC) -> resumes through UNPACK #2, then stalls at #2!
    vif1.write_reg(0x10003C10u, 8u);
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) != 0u);
    CHECK(read_vu_w0(0) == 0xAAAA0001u); // Multi-word UNPACK[I] completed before stall!
    CHECK(vif1.read_reg(0x10003C30u) == 0x1111u); // MARK 0x2222 has NOT run yet!

    // ISR #2 writes VIF1_FBRST = 8 (STC) -> executes MARK 0x2222 + FLUSHA[I], stalls at #3!
    vif1.write_reg(0x10003C10u, 8u);
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) != 0u);
    CHECK(vif1.read_reg(0x10003C30u) == 0x2222u);
    CHECK(read_vu_w0(1) == 0u); // UNPACK addr=1 has NOT run yet!

    // ISR #3 writes VIF1_FBRST = 8 (STC) -> executes UNPACK addr=1 + MARK 0x3333[I], stalls at #4!
    vif1.write_reg(0x10003C10u, 8u);
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) != 0u);
    CHECK(read_vu_w0(1) == 0xBBBB0002u);
    CHECK(vif1.read_reg(0x10003C30u) == 0x3333u);

    // ISR #4 writes VIF1_FBRST = 8 (STC) -> finishes trailing MARK 0x4444 and clears STAT.INT!
    vif1.write_reg(0x10003C10u, 8u);
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) == 0u);
    CHECK(vif1.read_reg(0x10003C30u) == 0x4444u);

    // Verify FBRST.RST (1) discards any buffered words cleanly
    std::vector<uint32_t> aborted = {0x87005555u, 0x07006666u};
    vif1.write_fifo(aborted.data(), aborted.size());
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) != 0u);
    CHECK(vif1.read_reg(0x10003C30u) == 0x5555u);
    vif1.write_reg(0x10003C10u, 1u); // RST
    CHECK((vif1.read_reg(0x10003C00u) & (1u << 11)) == 0u);
    CHECK(vif1.read_reg(0x10003C30u) == 0u);
    vif1.write_reg(0x10003C10u, 8u); // STC should NOT replay 0x6666!
    CHECK(vif1.read_reg(0x10003C30u) == 0u);
}

// ============================================================================
// TEST 11: MAX/MAXbc/MAXi/MINI/MINIbc/MINIi/ABS Preserve Denormal & Raw Integer GIFtag Bits!
// ============================================================================

void test_vu_max_min_abs_preserve_denormals_and_giftags() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto setup = [&](VuState& s) {
        // Raw PS2 GS A+D register addresses (exponent 0 = subnormals!) + NaN bit pattern + negative subnormal
        s.vf[1].u[0] = 0x0000004Eu; // ZBUF_1
        s.vf[1].u[1] = 0x0000003Fu; // TEXFLUSH
        s.vf[1].u[2] = 0x0000001Au; // PRMODECONT
        s.vf[1].u[3] = 0x7F800001u; // +NaN / raw integer payload

        s.vf[2].u[0] = 0x8000004Eu; // negative subnormal
        s.vf[2].u[1] = 0x80000000u; // -0.0f
        s.vf[2].u[2] = 0x00000000u; // +0.0f
        s.vf[2].u[3] = 0xFF800001u; // -NaN / raw negative integer payload

        s.vf[3].u[0] = 0x0000003Bu; // TEXA
        s.vf[3].u[1] = 0x00000001u; // RGBAQ
        s.vf[3].u[2] = 0xBF800000u; // -1.0f
        s.vf[3].u[3] = 0x3F800000u; // +1.0f

        s.i = 0x00000010u; // subnormal immediate
    };
    setup(s_i);
    setup(s_j);

    std::vector<VuPair> prog = {
        // 0: COD3 idiom: MAXx vf10, vf1, vf00 (copies raw positive integer GIFtag/A+D regs untouched!)
        {vu_lo_nop(), vu_up(0xF, 0, 1, 10, 0x10u)},
        // 1: MINIx vf11, vf2, vf00 (copies negative subnormals/-0/-NaN untouched!)
        {vu_lo_nop(), vu_up(0xF, 0, 2, 11, 0x14u)},
        // 2: MAX vf12, vf1, vf3 (compares raw subnormals & floats bit-accurately!)
        {vu_lo_nop(), vu_up(0xF, 3, 1, 12, 0x2Bu)},
        // 3: MINI vf13, vf1, vf3
        {vu_lo_nop(), vu_up(0xF, 3, 1, 13, 0x2Fu)},
        // 4: MAXi vf14, vf3, I (subnormal I = 0x10 vs 0x3B, 0x01, -1.0, +1.0)
        {vu_lo_nop(), vu_up(0xF, 0, 3, 14, 0x1Du)},
        // 5: MINIi vf15, vf3, I
        {vu_lo_nop(), vu_up(0xF, 0, 3, 15, 0x1Fu)},
        // 6: ABS vf16, vf2 (clears sign bit bitwise — MUST preserve 0x0000004E and 0x7F800001!) [E-bit]
        {vu_lo_nop(), vu_up_sp2(0xF, 16, 2, 0x1Du, VU_E_BIT)},
        // 7: Delay slot: MAXx vf17, vf2, vf00 (-0.0 vs +0.0 -> +0.0)
        {vu_lo_nop(), vu_up(0xF, 0, 2, 17, 0x10u)},
    };
    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    const uint32_t ci = interp.run_micro(s_i, 0u);
    const uint32_t cj = jit.run_micro(s_j, 0u);
    CHECK(ci == cj);
    CHECK(compare_vu_states(s_i, s_j, false));

    // Exact bit assertions for COD3 GIFtag / A+D addresses
    CHECK(s_j.vf[10].u[0] == 0x0000004Eu);
    CHECK(s_j.vf[10].u[1] == 0x0000003Fu);
    CHECK(s_j.vf[10].u[2] == 0x0000001Au);
    CHECK(s_j.vf[10].u[3] == 0x7F800001u);

    CHECK(s_j.vf[11].u[0] == 0x8000004Eu);
    CHECK(s_j.vf[11].u[1] == 0x80000000u);
    CHECK(s_j.vf[11].u[2] == 0x00000000u);
    CHECK(s_j.vf[11].u[3] == 0xFF800001u);

    CHECK(s_j.vf[16].u[0] == 0x0000004Eu);
    CHECK(s_j.vf[16].u[1] == 0x00000000u);
    CHECK(s_j.vf[16].u[3] == 0x7F800001u);
}

// ============================================================================
// TEST 12: Exact PS2 VU Round-Toward-Zero (FPCR.RMode=RZ) — COD3 vu1pc 0x3350 VQ FBP Packing
// ============================================================================

void test_vu_round_toward_zero_cod3_vq_fbp() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto setup = [&](VuState& s) {
        // Exact COD3 Profile Keyboard VQ texture end blocks from vu1pc 0x3350:
        //   X = 0x2D19 (key glow ring -> RZ fbp=0x167, RN would wrongly give 0x168!)
        //   Y = 0x2E15 (shift icon    -> RZ fbp=0x16F, RN would wrongly give 0x170!)
        //   Z = 0x2E99 (spacebar      -> RZ fbp=0x173, RN would wrongly give 0x174 & stomp font CLUT!)
        //   W = 0x2D00 (aligned       -> fbp=0x167)
        s.vf[7].f[0] = static_cast<float>(0x2D19);
        s.vf[7].f[1] = static_cast<float>(0x2E15);
        s.vf[7].f[2] = static_cast<float>(0x2E99);
        s.vf[7].f[3] = static_cast<float>(0x2D00);
        // vf6 = -2^-22 (0xB4800000) across all 4 lanes
        for (int k = 0; k < 4; ++k) s.vf[6].u[k] = 0xB4800000u;
    };
    setup(s_i);
    setup(s_j);

    // Exact COD3 vu1pc 0x3350 sequence (0x34d0..0x3580):
    //   I = 0x32000000 (2^-27)
    //   MULi.xyzw vf1, vf7, I
    //   I = 0x40200000 (2.5f, 1 ULP = 2^-22)
    //   ADDi.xyzw vf2, vf1, I
    //   ADD.xyzw  vf2, vf2, vf6 (-2^-22)
    std::vector<VuPair> prog = {
        // 0: I-bit loads 2^-27 (0x32000000)
        {0x32000000u, vu_nop(VU_I_BIT)},
        // 1: MULi.xyzw vf1, vf7, I | I-bit loads 2.5f (0x40200000) (uses OLD I = 2^-27!)
        {0x40200000u, vu_up(0xF, 0, 7, 1, 0x1Eu, VU_I_BIT)},
        // 2: ADDi.xyzw vf2, vf1, I (uses 2.5f)  [E-bit]
        {vu_lo_nop(), vu_up(0xF, 0, 1, 2, 0x22u, VU_E_BIT)},
        // 3: Delay slot: ADD.xyzw vf2, vf2, vf6 (-2^-22)
        {vu_lo_nop(), vu_up(0xF, 6, 2, 2, 0x28u)},
    };
    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    const uint32_t ci = interp.run_micro(s_i, 0u);
    const uint32_t cj = jit.run_micro(s_j, 0u);
    CHECK(ci == cj);
    CHECK(compare_vu_states(s_i, s_j, false));

    // Assert exact RZ packed FRAME_1 fbp bits (NOT RN +1!)
    CHECK(s_i.vf[2].u[0] == 0x40200167u);
    CHECK(s_j.vf[2].u[0] == 0x40200167u);
    CHECK(s_i.vf[2].u[1] == 0x4020016Fu);
    CHECK(s_j.vf[2].u[1] == 0x4020016Fu);
    CHECK(s_i.vf[2].u[2] == 0x40200173u);
    CHECK(s_j.vf[2].u[2] == 0x40200173u);
    CHECK(s_i.vf[2].u[3] == 0x40200167u);
    CHECK(s_j.vf[2].u[3] == 0x40200167u);

    // Also verify flag-tracking path (with FSAND reader!) preserves exact RZ too!
    setup(s_i);
    setup(s_j);
    std::vector<VuPair> prog_flags = {
        {0x32000000u, vu_nop(VU_I_BIT)},
        {0x40200000u, vu_up(0xF, 0, 7, 1, 0x1Eu, VU_I_BIT)},
        {vu_lo_imm12(0x16u, 1, 0xFFFu), vu_up(0xF, 0, 1, 2, 0x22u, VU_E_BIT)},
        {vu_lo_nop(), vu_up(0xF, 6, 2, 2, 0x28u)},
    };
    load_vu_prog(s_i, prog_flags);
    load_vu_prog(s_j, prog_flags);
    CHECK(interp.run_micro(s_i, 0u) == jit.run_micro(s_j, 0u));
    CHECK(compare_vu_states(s_i, s_j, true));
    CHECK(s_j.vf[2].u[0] == 0x40200167u);
    CHECK(s_j.vf[2].u[2] == 0x40200173u);

    // Verify host FPCR was cleanly restored to RN after both interp and jit!
#if defined(__aarch64__)
    uint64_t fpcr_after = 0;
    asm volatile("mrs %0, fpcr" : "=r"(fpcr_after));
    CHECK(((fpcr_after >> 22) & 3ULL) == 0ULL);
#endif
}

// ============================================================================
// TEST 13: DMAC CH4 TO_IPU 10-Qword FIFO Backpressure + sceIpuStopDMA/RestartDMA + Chain
// ============================================================================

struct MockThrottledIpu : public Ipu {
    static constexpr size_t kCapQwc = 10u;
    std::deque<QWord>       fifo;
    std::vector<QWord>      consumed;
    Dmac*                   dmac = nullptr;
    bool                    reentrant_kick = false;
    uint32_t                observed_qwc_during_write = 0;

    explicit MockThrottledIpu(Machine* m) : Ipu(m) {}

    void write_in_fifo(const uint8_t* qwords, size_t qwc) override {
        if (dmac) {
            observed_qwc_during_write = dmac->channel(DmaChannelId::TO_IPU).qwc;
        }
        for (size_t i = 0; i < qwc; ++i) {
            QWord q{};
            std::memcpy(&q, qwords + i * 16u, 16);
            fifo.push_back(q);
        }
        // Test re-entrancy guard: calling kick_to_ipu() inside write_in_fifo must be safe no-op!
        if (reentrant_kick && dmac) {
            dmac->kick_to_ipu();
        }
    }

    size_t in_fifo_free_qwc() const override {
        return (fifo.size() < kCapQwc) ? (kCapQwc - fifo.size()) : 0u;
    }

    void consume(size_t n) {
        for (size_t i = 0; i < n && !fifo.empty(); ++i) {
            consumed.push_back(fifo.front());
            fifo.pop_front();
        }
        if (dmac && in_fifo_free_qwc() > 0u) {
            dmac->kick_to_ipu();
        }
    }

    void bclr() {
        fifo.clear();
    }
};

void test_dmac_to_ipu_fifo_backpressure_and_stop_restart() {
    Machine m{};
    Memory mem;
    CHECK(mem.init());
    MockThrottledIpu ipu(&m);
    Dmac dmac(m);
    ipu.dmac           = &dmac;
    ipu.reentrant_kick = true;

    m.mem  = &mem;
    m.ipu  = &ipu;
    m.dmac = &dmac;
    mem.attach(&m);

    uint8_t* ram = mem.ram();
    // 1. Normal mode: 24-qword bitstream at 0x00080000 (exceeds 10-qword IPU FIFO!)
    constexpr uint32_t kStreamBase = 0x00080000u;
    for (uint32_t i = 0; i < 24u; ++i) {
        const uint64_t lo = 0xA000000000000000ULL | i;
        const uint64_t hi = 0xB000000000000000ULL | i;
        std::memcpy(ram + kStreamBase + i * 16u + 0u, &lo, 8);
        std::memcpy(ram + kStreamBase + i * 16u + 8u, &hi, 8);
    }
    // 4-qword IQ matrix at 0x00090000 (sent mid-stream during sceIpuStopDMA!)
    constexpr uint32_t kIqBase = 0x00090000u;
    for (uint32_t i = 0; i < 4u; ++i) {
        const uint64_t lo = 0x1010101010101010ULL + i;
        const uint64_t hi = 0x2020202020202020ULL + i;
        std::memcpy(ram + kIqBase + i * 16u + 0u, &lo, 8);
        std::memcpy(ram + kIqBase + i * 16u + 8u, &hi, 8);
    }

    // Start CH4 Normal mode with QWC=24
    dmac.write_reg(0x1000B410u, kStreamBase); // MADR
    dmac.write_reg(0x1000B420u, 24u);         // QWC
    dmac.write_reg(0x1000B400u, 1u | (1u << 8)); // DIR=1, MOD=0, STR=1

    // Must push ONLY 10 qwords, leave STR=1, MADR=+160, QWC=14, NO D4 CIS yet!
    CHECK(dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK(ipu.fifo.size() == 10u);
    CHECK(ipu.observed_qwc_during_write == 14u); // MADR/QWC updated BEFORE write_in_fifo!
    CHECK(dmac.channel(DmaChannelId::TO_IPU).madr == kStreamBase + 10u * 16u);
    CHECK(dmac.channel(DmaChannelId::TO_IPU).qwc == 14u);
    CHECK((dmac.stat() & (1u << 4)) == 0u);

    // Consume 3 qwords (simulating libmpeg reading sequence header) -> kick_to_ipu refills 3!
    ipu.consume(3u);
    CHECK(dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK(ipu.fifo.size() == 10u);
    CHECK(dmac.channel(DmaChannelId::TO_IPU).madr == kStreamBase + 13u * 16u);
    CHECK(dmac.channel(DmaChannelId::TO_IPU).qwc == 11u);

    // Simulate exact PS2 sceIpuStopDMA -> BCLR -> DMA 4-qword SETIQ -> sceIpuRestartDMA!
    const uint32_t saved_madr = dmac.channel(DmaChannelId::TO_IPU).madr;
    const uint32_t saved_qwc  = dmac.channel(DmaChannelId::TO_IPU).qwc;
    const uint32_t fp_plus_ifc = static_cast<uint32_t>(ipu.fifo.size()); // 10
    dmac.write_reg(0x1000B400u, 1u); // Pause CH4 (STR=0)
    CHECK(!dmac.is_channel_active(DmaChannelId::TO_IPU));

    ipu.bclr(); // Wipes only the 10 buffered qwords, NOT the remaining 11 qwords!
    dmac.write_reg(0x1000B410u, kIqBase);
    dmac.write_reg(0x1000B420u, 4u);
    dmac.write_reg(0x1000B400u, 1u | (1u << 8)); // 4 <= 10 -> finishes immediately!
    CHECK(!dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK(ipu.fifo.size() == 4u);
    CHECK(ipu.fifo[0].u64[0] == 0x1010101010101010ULL);

    // Clear D4 CIS, wipe IQ matrix, and sceIpuRestartDMA at exact rewind address!
    dmac.write_reg(0x1000E010u, 1u << 4);
    ipu.bclr();
    const uint32_t new_madr = saved_madr - fp_plus_ifc * 16u;
    const uint32_t new_qwc  = saved_qwc + fp_plus_ifc;
    CHECK(new_madr == kStreamBase + 3u * 16u); // Exact rewind to qword #3!
    CHECK(new_qwc == 21u);
    dmac.write_reg(0x1000B410u, new_madr);
    dmac.write_reg(0x1000B420u, new_qwc);
    dmac.write_reg(0x1000B400u, 1u | (1u << 8));
    CHECK(dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK(ipu.fifo.size() == 10u);

    // Drain remaining 21 qwords incrementally (6 + 6 + 6 + 3) and verify ZERO skipped/duplicated qwords!
    ipu.consume(6u);
    CHECK(dmac.is_channel_active(DmaChannelId::TO_IPU));
    ipu.consume(6u);
    CHECK(!dmac.is_channel_active(DmaChannelId::TO_IPU)); // All 21 pushed into FIFO!
    CHECK((dmac.stat() & (1u << 4)) != 0u);              // D4 CIS set only when final qword pushed!
    ipu.consume(9u);
    CHECK(ipu.fifo.empty());
    CHECK(ipu.consumed.size() == 24u);
    for (uint32_t i = 0; i < 24u; ++i) {
        CHECK(ipu.consumed[i].u64[0] == (0xA000000000000000ULL | i));
        CHECK(ipu.consumed[i].u64[1] == (0xB000000000000000ULL | i));
    }

    // 2. Source Chain mode (MOD=1): CNT(7) + END(8) = 15 qwords across FIFO backpressure!
    ipu.consumed.clear();
    dmac.write_reg(0x1000E010u, 1u << 4); // Clear D4 CIS
    constexpr uint32_t kChainBase = 0x000A0000u;
    const uint32_t tag0_lo = 7u | (1u << 28); // CNT, QWC=7
    const uint32_t tag1_lo = 8u | (7u << 28); // END, QWC=8
    std::memcpy(ram + kChainBase + 0u, &tag0_lo, 4);
    std::memset(ram + kChainBase + 4u, 0, 12);
    for (uint32_t i = 0; i < 7u; ++i) {
        const uint64_t v = 0xC000ULL + i;
        std::memcpy(ram + kChainBase + (1u + i) * 16u, &v, 8);
    }
    const uint32_t tag1_addr = kChainBase + 8u * 16u;
    std::memcpy(ram + tag1_addr + 0u, &tag1_lo, 4);
    std::memset(ram + tag1_addr + 4u, 0, 12);
    for (uint32_t i = 0; i < 8u; ++i) {
        const uint64_t v = 0xC000ULL + 7u + i;
        std::memcpy(ram + tag1_addr + (1u + i) * 16u, &v, 8);
    }

    dmac.write_reg(0x1000B430u, kChainBase); // TADR
    dmac.write_reg(0x1000B420u, 0u);
    dmac.write_reg(0x1000B400u, 1u | (1u << 2) | (1u << 8)); // DIR=1, MOD=1 Chain, STR=1

    // Should push 7 (tag0) + 3 (tag1) = 10 qwords, leaving 5 qwords in tag1 with STR=1!
    CHECK(dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK(ipu.fifo.size() == 10u);
    CHECK(dmac.channel(DmaChannelId::TO_IPU).qwc == 5u);
    CHECK((dmac.stat() & (1u << 4)) == 0u);

    // Consume 5 -> refills final 5 qwords and finishes END tag cleanly!
    ipu.consume(5u);
    CHECK(!dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK((dmac.stat() & (1u << 4)) != 0u);
    ipu.consume(10u);
    CHECK(ipu.consumed.size() == 15u);
    for (uint32_t i = 0; i < 15u; ++i) {
        CHECK(ipu.consumed[i].u64[0] == 0xC000ULL + i);
    }

    // 3. Synchronous D4 ISR restart test (AFMV 0x00357CE0 restarts D4_CHCR=0x101 inside raise_dmac(4)!)
    struct MockD4IsrKernel : public Kernel {
        Dmac*    dmac      = nullptr;
        uint32_t next_madr = 0;
        uint32_t next_qwc  = 0;
        int      d4_irqs   = 0;
        explicit MockD4IsrKernel(Machine& mm) : Kernel(mm) {}
        void raise_dmac(uint32_t ch) override {
            if (ch == 4u) {
                d4_irqs++;
                if (next_qwc > 0u && dmac) {
                    const uint32_t m_addr = next_madr;
                    const uint32_t m_qwc  = next_qwc;
                    next_qwc              = 0u;
                    dmac->write_reg(0x1000E010u, 1u << 4); // Clear CIS[4]
                    dmac->write_reg(0x1000B410u, m_addr);  // D4_MADR = chunk 2
                    dmac->write_reg(0x1000B420u, m_qwc);   // D4_QWC  = chunk 2
                    dmac->write_reg(0x1000B400u, 0x101u);  // D4_CHCR = DIR=1 | STR=1!
                }
            }
        }
    };

    ipu.fifo.clear();
    ipu.consumed.clear();
    dmac.write_reg(0x1000E010u, 1u << 4); // Clear CIS[4]
    // Enable CIM[4] in D_STAT (bit 20)
    if ((dmac.stat() & (1u << 20)) == 0u) {
        dmac.write_reg(0x1000E010u, 1u << 20);
    }

    constexpr uint32_t kChunk1 = 0x000B0000u;
    constexpr uint32_t kChunk2 = 0x000C0000u;
    for (uint32_t i = 0; i < 4u; ++i) {
        const uint64_t v1 = 0x11110000ULL + i;
        const uint64_t v2 = 0x22220000ULL + i;
        std::memcpy(ram + kChunk1 + i * 16u, &v1, 8);
        std::memcpy(ram + kChunk2 + i * 16u, &v2, 8);
    }

    MockD4IsrKernel mock_kernel(m);
    mock_kernel.dmac      = &dmac;
    mock_kernel.next_madr = kChunk2;
    mock_kernel.next_qwc  = 4u;
    m.kernel              = &mock_kernel;

    // Kick chunk 1 (4 qwords): finishes immediately -> fires raise_dmac(4) -> ISR immediately kicks chunk 2 (4 qwords)!
    // Both chunks (4 + 4 = 8 <= 10 capacity) MUST push cleanly with ZERO stall!
    dmac.write_reg(0x1000B410u, kChunk1);
    dmac.write_reg(0x1000B420u, 4u);
    dmac.write_reg(0x1000B400u, 0x101u);

    m.kernel = nullptr;
    CHECK(mock_kernel.d4_irqs == 2); // Both chunk 1 AND chunk 2 completed and raised D4!
    CHECK(!dmac.is_channel_active(DmaChannelId::TO_IPU));
    CHECK(dmac.channel(DmaChannelId::TO_IPU).qwc == 0u);
    CHECK(ipu.fifo.size() == 8u);
    for (uint32_t i = 0; i < 4u; ++i) {
        CHECK(ipu.fifo[i].u64[0] == 0x11110000ULL + i);
        CHECK(ipu.fifo[4u + i].u64[0] == 0x22220000ULL + i);
    }
}

// ============================================================================
// TEST 14: VU0 Native ARM64 JIT with VU1 Peer Mapping + Multi-Entry VU1 Indirect Bank Cache
// ============================================================================

void test_vu0_jit_with_peer_and_vu1_multientry_bank_cache() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    // 1. VU0 microprogram with vu1_peer != nullptr: mixes fast-path VU0 data_mem (addr < 256)
    //    AND slow-path VU0->VU1 peer reads/writes (0x400..0x43F: LQ/SQ/LQI/SQI/LQD/SQD/ILW/ISW)
    VuState vu0_i{}, vu1_i{}, vu0_j{}, vu1_j{};
    interp.reset(vu0_i, false); interp.reset(vu1_i, true); vu0_i.vu1_peer = &vu1_i;
    interp.reset(vu0_j, false); interp.reset(vu1_j, true); vu0_j.vu1_peer = &vu1_j;

    auto init_vu0 = [](VuState& v0, VuState& v1) {
        v1.vf[5] = vec4(11.0f, 22.0f, 33.0f, 44.0f);
        v1.vi[3] = 0x1234u;
        Vec4f local0 = vec4(1.0f, 2.0f, 3.0f, 4.0f);
        std::memcpy(v0.data_mem + 16u * 4u, &local0, 16); // local qw 4
        v0.vi[1] = 0x405u; // points to VU1.vf[5]
        v0.vi[2] = 0x406u; // points to VU1.vf[6]
        v0.vi[3] = 4u;     // local VU0 qw 4
        v0.vi[4] = 0x423u; // points to VU1.vi[3]
    };
    init_vu0(vu0_i, vu1_i);
    init_vu0(vu0_j, vu1_j);

    std::vector<VuPair> vu0_prog = {
        // 0: LQI vf1, (vi1++) -> loads VU1.vf[5] via peer slowpath, vi1 becomes 0x406
        {vu_lo_sp2(0xF, 1, 1, 0x34u), vu_nop()},
        // 1: LQ vf2, 0(vi3) -> loads local VU0 qw 4 via direct fastpath
        {vu_lo_op7(0x00u, 0xF, 2, 3, 0), vu_nop()},
        // 2: ADD vf3, vf1, vf2 -> (12, 24, 36, 48)
        {vu_lo_nop(), vu_up(0xF, 2, 1, 3, 0x28u)},
        // 3: SQI vf3, (vi2++) -> stores (12, 24, 36, 48) into VU1.vf[6], vi2 becomes 0x407
        {vu_lo_sp2(0xF, 2, 3, 0x35u), vu_nop()},
        // 4: SQ vf3, 1(vi3) -> stores into local VU0 qw 5
        {vu_lo_op7(0x01u, 0xF, 3, 3, 1), vu_nop()},
        // 5: ILWR.x vi5, (vi4) -> reads VU1.vi[3] = 0x1234
        {vu_lo_sp2(0x8, 5, 4, 0x3Eu), vu_nop()},
        // 6: IADDIU vi6, vi5, 1 -> 0x1235  [E-bit]
        {vu_lo_imm15(0x08u, 6, 5, 1u), vu_nop(VU_E_BIT)},
        // 7: Delay slot: ISW.x vi6, 1(vi4) -> writes 0x1235 into VU1.vi[4]!
        {vu_lo_op7(0x05u, 0x8, 6, 4, 1), vu_nop()},
    };
    load_vu_prog(vu0_i, vu0_prog);
    load_vu_prog(vu0_j, vu0_prog);

    const uint32_t ci0 = interp.run_micro(vu0_i, 0u);
    const uint32_t cj0 = jit.run_micro(vu0_j, 0u);
    CHECK(ci0 == cj0);
    CHECK(compare_vu_states(vu0_i, vu0_j, false));
    CHECK(compare_vu_states(vu1_i, vu1_j, false));
    CHECK(vu1_j.vf[6].x == 12.0f && vu1_j.vf[6].w == 48.0f);
    CHECK(vu1_j.vi[4] == 0x1235u);
    CHECK(jit.stats().interp_runs == 0u); // ZERO VU0 interpreter fallbacks!
    CHECK(jit.stats().jit_compiles == 1u);

    // Second call hits L1 cache with zero compiles and zero fallbacks!
    jit.run_micro(vu0_j, 0u);
    CHECK(jit.stats().jit_compiles == 1u);
    CHECK(jit.stats().interp_runs == 0u);

    // 2. Multi-entry VU1 shader bank with JR/JALR called at 4 different entry points ->
    //    MUST compile ONLY ONCE (bank_cache independent of start_pc!) and match VuInterp bit-for-bit!
    VuState bank_i{}, bank_j{};
    interp.reset(bank_i, true);
    interp.reset(bank_j, true);
    bank_i.vf[1] = bank_j.vf[1] = vec4(2.0f, 3.0f, 4.0f, 5.0f);
    bank_i.vf[2] = bank_j.vf[2] = vec4(10.0f, 20.0f, 30.0f, 40.0f);

    // Shared subroutine at idx 20: vf10 = vf1 + vf2; JR vi15
    // Entry 0 (idx 0):  BAL vi15, +19 (->20), ADD vf3, vf10, vf1 [E]
    // Entry 1 (idx 4):  BAL vi15, +15 (->20), SUB vf4, vf10, vf1 [E]
    // Entry 2 (idx 8):  BAL vi15, +11 (->20), MUL vf5, vf10, vf1 [E]
    // Entry 3 (idx 12): BAL vi15, +7  (->20), FSAND vi8, 0xFFF + ADD vf6, vf10, vf2 [E]
    std::vector<VuPair> bank(24, {vu_lo_nop(), vu_nop()});
    // Entry 0 (idx 0)
    bank[0] = {vu_lo_op7(0x21u, 0, 15, 0, 19), vu_nop()};
    bank[1] = {vu_lo_nop(), vu_nop()};
    bank[2] = {vu_lo_nop(), vu_up(0xF, 1, 10, 3, 0x28u, VU_E_BIT)};
    bank[3] = {vu_lo_nop(), vu_nop()};
    // Entry 1 (idx 4)
    bank[4] = {vu_lo_op7(0x21u, 0, 15, 0, 15), vu_nop()};
    bank[5] = {vu_lo_nop(), vu_nop()};
    bank[6] = {vu_lo_nop(), vu_up(0xF, 1, 10, 4, 0x2Cu, VU_E_BIT)};
    bank[7] = {vu_lo_nop(), vu_nop()};
    // Entry 2 (idx 8)
    bank[8] = {vu_lo_op7(0x21u, 0, 15, 0, 11), vu_nop()};
    bank[9] = {vu_lo_nop(), vu_nop()};
    bank[10] = {vu_lo_nop(), vu_up(0xF, 1, 10, 5, 0x2Au, VU_E_BIT)};
    bank[11] = {vu_lo_nop(), vu_nop()};
    // Entry 3 (idx 12) — also tests shared zero-spill fmac_flags_stub!
    bank[12] = {vu_lo_op7(0x21u, 0, 15, 0, 7), vu_nop()};
    bank[13] = {vu_lo_nop(), vu_nop()};
    bank[14] = {vu_lo_imm12(0x16u, 8, 0xFFFu), vu_up(0xF, 2, 10, 6, 0x28u, VU_E_BIT)};
    bank[15] = {vu_lo_nop(), vu_nop()};
    // Shared subroutine at idx 20: vf10 = vf1 + vf2; JR vi15
    bank[20] = {vu_lo_op7(0x24u, 0, 0, 15, 0), vu_up(0xF, 2, 1, 10, 0x28u)};
    bank[21] = {vu_lo_nop(), vu_nop()};

    load_vu_prog(bank_i, bank);
    load_vu_prog(bank_j, bank);

    const uint64_t compiles_before = jit.stats().jit_compiles;
    const uint32_t entries[4] = {0u, 4u * 8u, 8u * 8u, 12u * 8u};
    for (uint32_t ep : entries) {
        CHECK(interp.run_micro(bank_i, ep) == jit.run_micro(bank_j, ep));
        CHECK(compare_vu_states(bank_i, bank_j, true));
    }
    // ALL 4 entry points MUST share ONE single bank compilation!
    CHECK(jit.stats().jit_compiles == compiles_before + 1u);
    CHECK(jit.stats().interp_runs == 0u);
    CHECK(bank_j.vf[3].x == 14.0f && bank_j.vf[4].x == 10.0f &&
          bank_j.vf[5].x == 24.0f && bank_j.vf[6].x == 22.0f);
}

// ============================================================================
// TEST 15: Per-PC Dead-Flag Elimination (FSAND 0x2 / FMAND / Triangle-Strip CLIP Loop / BAL+JR)
//          + Zero-Spill Native ARM64 FP DIV/SQRT/RSQRT/CLIP Differential Verification
// ============================================================================

void test_vu_dead_flag_liveness_and_zero_spill_fdiv_clip() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    // 1. COD3-style bank with non-sticky FSAND 0x2 + FMAND + BAL/JR + triangle-strip CLIP loop
    //    (early FCGET 2 cycles after CLIP AND late FCAND 4 cycles after CLIP!)
    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto init_strip = [](VuState& s) {
        s.vf[1] = vec4( 2.0f,  0.2f, -0.1f, 1.0f); // +x clip (0x01)
        s.vf[2] = vec4(-3.0f,  4.0f,  0.0f, 2.0f); // -x,+y clip (0x06)
        s.vf[3] = vec4( 0.0f, -5.0f,  6.0f, 3.0f); // -y,+z clip (0x18)
        s.vf[4] = vec4( 1.5f, -2.5f,  3.5f, 4.0f);
        s.vf[5] = vec4(-0.5f,  2.5f, -3.5f, 1.0f);
        s.vi[2] = 0u;  // vertex ptr
        s.vi[3] = 3u;  // 3 loop iterations
        s.vi[4] = 16u; // output clip-result qw cursor
        s.vi[9] = 0xFFFFu;
        // Put 3 vertices into data_mem[0..2]
        std::memcpy(s.data_mem +  0, &s.vf[1], 16);
        std::memcpy(s.data_mem + 16, &s.vf[2], 16);
        std::memcpy(s.data_mem + 32, &s.vf[3], 16);
    };
    init_strip(s_i);
    init_strip(s_j);

    std::vector<VuPair> bank(40, {vu_lo_nop(), vu_nop()});
    // idx 0: FCSET 0
    bank[0]  = {vu_lo_imm24(0x11u, 0x000000u), vu_nop()};
    // idx 1..15: 3-vertex strip loop (15 insns, dead FMAC ops before/after CLIP, early FCGET + late FCAND!)
    // idx 1: LQI vf6, (vi2++) ; ADD vf7, vf4, vf5 (dead FMAC!)
    bank[1]  = {vu_lo_sp2(0xF, 6, 2, 0x34u), vu_up(0xF, 5, 4, 7, 0x28u)};
    // idx 2: NOP ; MUL vf7, vf7, vf4 (dead FMAC!)
    bank[2]  = {vu_lo_nop(), vu_up(0xF, 4, 7, 7, 0x2Au)};
    // idx 3: NOP ; CLIPw.xyz vf6, vf6w
    bank[3]  = {vu_lo_nop(), vu_up_sp2(0xE, 6, 6, 0x1Fu)};
    // idx 4: NOP ; ADD vf8, vf7, vf5 (1 cycle after CLIP)
    bank[4]  = {vu_lo_nop(), vu_up(0xF, 5, 7, 8, 0x28u)};
    // idx 5: FCGET vi5 (2 cycles after CLIP -> MUST see PREVIOUS iteration's clip bits, NOT current!)
    bank[5]  = {vu_lo_op7(0x1Cu, 0, 5, 0, 0), vu_nop()};
    // idx 6: ISW.x vi5, 0(vi4) (3 cycles after CLIP)
    bank[6]  = {vu_lo_op7(0x05u, 0x8, 5, 4, 0), vu_nop()};
    // idx 7: FCGET vi6 (4 cycles after CLIP -> MUST see CURRENT iteration's clip bits!)
    bank[7]  = {vu_lo_op7(0x1Cu, 0, 6, 0, 0), vu_nop()};
    // idx 8: ISW.y vi6, 0(vi4)
    bank[8]  = {vu_lo_op7(0x05u, 0x4, 6, 4, 0), vu_nop()};
    // idx 9: FCAND vi1, 0x0003FF
    bank[9]  = {vu_lo_imm24(0x12u, 0x0003FFu), vu_nop()};
    // idx 10: ISW.z vi1, 0(vi4)
    bank[10] = {vu_lo_op7(0x05u, 0x2, 1, 4, 0), vu_nop()};
    // idx 11: IADDI vi4, vi4, 1
    bank[11] = {vu_lo_sp1(4, 4, 1, 0x32u), vu_up(0xF, 5, 8, 8, 0x2Cu)}; // dead SUB
    // idx 12: IADDI vi3, vi3, -1
    bank[12] = {vu_lo_sp1(3, 3, 0x1Fu, 0x32u), vu_up(0xF, 4, 8, 8, 0x28u)}; // dead ADD
    // idx 13: IBGTZ vi3, -13 (-> idx 1)
    bank[13] = {vu_lo_op7(0x2Du, 0, 0, 3, -13), vu_nop()};
    // idx 14: delay slot NOP
    bank[14] = {vu_lo_nop(), vu_nop()};

    // idx 15: Call subroutine at idx 30 via BAL vi15; subroutine does SUB vf10, vf5, vf4 (sets negative sign!) + JR vi15
    bank[15] = {vu_lo_op7(0x21u, 0, 15, 0, 14), vu_nop()}; // 15+1+14 = 30
    bank[16] = {vu_lo_nop(), vu_nop()};
    // idx 17..20: 4 cycles after subroutine's SUB at idx 30 (idx 30 -> 31 delay -> 17 -> 18 -> 19 -> 20)
    // Wait: idx 30 (SUB), idx 31 (JR delay), idx 17, idx 18 -> at idx 19 (4 cycles after idx 30!) test FSAND 0x2 & FMAND!
    bank[17] = {vu_lo_nop(), vu_nop()};
    bank[18] = {vu_lo_nop(), vu_nop()};
    // idx 19: FSAND vi7, 0x2 (NON-STICKY sign bit ONLY — triggers exact 4-stage liveness, NOT conservative!)
    bank[19] = {vu_lo_imm12(0x16u, 7, 0x002u), vu_nop()};
    // idx 20: FMAND vi8, vi9 (non-sticky MAC mask!) [E-bit]
    bank[20] = {vu_lo_op7(0x1Au, 0, 8, 9, 0), vu_nop(VU_E_BIT)};
    bank[21] = {vu_lo_nop(), vu_nop()};

    // idx 30: Subroutine: SUB vf10, vf5, vf4 (x=-2.0<0, y=+5.0>0, z=-7.0<0, w=-3.0<0) + JR vi15!
    bank[30] = {vu_lo_op7(0x24u, 0, 0, 15, 0), vu_up(0xF, 4, 5, 10, 0x2Cu)};
    bank[31] = {vu_lo_nop(), vu_nop()};

    load_vu_prog(s_i, bank);
    load_vu_prog(s_j, bank);

    CHECK(interp.run_micro(s_i, 0u) == jit.run_micro(s_j, 0u));
    CHECK(compare_vu_states(s_i, s_j, false));
    CHECK(jit.stats().interp_runs == 0u);
    // Verify exact early/late CLIP values stored in data_mem[16..18]
    uint32_t row[4]{};
    std::memcpy(row, s_j.data_mem + 16u * 16u, 16);
    CHECK(row[0] == 0x000u && row[1] == 0x001u && row[2] == 1u);
    std::memcpy(row, s_j.data_mem + 17u * 16u, 16);
    CHECK(row[0] == 0x001u && row[1] == 0x046u && row[2] == 1u);
    std::memcpy(row, s_j.data_mem + 18u * 16u, 16);
    CHECK(row[0] == 0x046u && row[1] == 0x198u && row[2] == 1u);
    // Verify FSAND 0x2 (sign bit) and FMAND across BAL/JR boundary!
    CHECK(s_j.vi[7] == 0x002u);
    CHECK(s_j.vi[8] == s_i.vi[8]);
    CHECK((s_j.vi[8] & 0x00B0u) == 0x00B0u); // Sx(0x80), Sz(0x20), Sw(0x10) negative bits set!

    // 2. Zero-spill native ARM64 FP DIV/SQRT/RSQRT edge cases + exact STATUS I/D flags!
    VuState f_i{}, f_j{};
    interp.reset(f_i, true);
    interp.reset(f_j, true);
    auto init_fdiv = [](VuState& s) {
        s.vf[1] = vec4( 7.0f, -9.0f,  0.0f,  4.0f);
        s.vf[2] = vec4( 3.0f,  9.0f, -0.0f, -9.0f);
        s.vf[3] = vec4( 1.0f,  1.0f,  1.0f,  1.0f);
    };
    init_fdiv(f_i);
    init_fdiv(f_j);

    std::vector<VuPair> fprog = {
        // 0: DIV Q, vf1.x(7), vf2.x(3) -> 7/3 (RZ!)
        {vu_lo_sp2((0u << 2) | 0u, 2, 1, 0x38u), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()}, // WAITQ
        {vu_lo_nop(), vu_up(0x8, 0, 3, 10, 0x1Cu)}, // MULq.x vf10, vf3(1), Q
        // 3: DIV Q, vf1.z(0), vf2.z(-0) -> -0.0, I=1
        {vu_lo_sp2((2u << 2) | 2u, 2, 1, 0x38u), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()},
        {vu_lo_nop(), vu_up(0x4, 0, 3, 10, 0x1Cu)}, // MULq.y vf10, vf3(1), Q
        // 6: DIV Q, vf1.y(-9), vf1.z(0) -> -FMAX, D=1
        {vu_lo_sp2((2u << 2) | 1u, 1, 1, 0x38u), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()},
        {vu_lo_nop(), vu_up(0x2, 0, 3, 10, 0x1Cu)}, // MULq.z vf10, vf3(1), Q
        // 9: SQRT Q, vf2.w(-9) -> +3.0, I=1
        {vu_lo_sp2((3u << 2) | 0u, 2, 0, 0x39u), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()},
        {vu_lo_nop(), vu_up(0x1, 0, 3, 10, 0x1Cu)}, // MULq.w vf10, vf3(1), Q
        // 12: RSQRT Q, vf1.w(4), vf2.y(9) -> 4/3 (RZ!)
        {vu_lo_sp2((1u << 2) | 3u, 2, 1, 0x3Au), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()},
        {vu_lo_nop(), vu_up(0x8, 0, 3, 11, 0x1Cu)}, // MULq.x vf11, vf3(1), Q
        // 15: RSQRT Q, vf1.w(4), vf2.w(-9) -> 4/3, I=1
        {vu_lo_sp2((3u << 2) | 3u, 2, 1, 0x3Au), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()},
        {vu_lo_nop(), vu_up(0x4, 0, 3, 11, 0x1Cu)},
        // 18: RSQRT Q, vf1.x(7), vf1.z(0) -> +FMAX, D=1
        {vu_lo_sp2((2u << 2) | 0u, 1, 1, 0x3Au), vu_nop()},
        {vu_lo_sp2(0, 0, 0, 0x3Bu), vu_nop()},
        {vu_lo_nop(), vu_up(0x2, 0, 3, 11, 0x1Cu)},
        // 21: Read full sticky STATUS (FSAND vi1, 0xFFF) [E-bit]
        {vu_lo_imm12(0x16u, 1, 0xFFFu), vu_nop(VU_E_BIT)},
        {vu_lo_nop(), vu_nop()},
    };
    load_vu_prog(f_i, fprog);
    load_vu_prog(f_j, fprog);

    CHECK(interp.run_micro(f_i, 0u) == jit.run_micro(f_j, 0u));
    CHECK(compare_vu_states(f_i, f_j, true));
    CHECK(f_j.vf[10].u[1] == 0x80000000u); // 0 / -0 = -0.0f
    CHECK(f_j.vf[10].u[2] == 0xFF7FFFFFu); // -9 / 0 = -FMAX
    CHECK(f_j.vf[10].w == 3.0f);           // sqrt(|-9|) = 3.0f
    CHECK(f_j.vf[11].u[2] == 0x7F7FFFFFu); // rsqrt(7, 0) = +FMAX
    CHECK((f_j.vi[1] & 0x0C00u) == 0x0C00u); // Both IS and DS sticky bits set!
}

// ============================================================================
// TEST 16: VIF Bulk UNPACK (All 8 Fast-Paths + Skipping + STC Drain + STAT.MRK)
//          & GIF Burst Fast-Paths (A+D, COD3 3-reg ST->RGBAQ->XYZ2/XYZF2, REGLIST, IMAGE, Wrap)
// ============================================================================

void test_vif_bulk_unpack_and_gif_burst_fastpaths() {
    Machine m{};
    VuInterp interp;
    VuState vu1{};
    interp.reset(vu1, true);
    MockGsSink gs;
    Gif gif(m);
    Vif vif1(1, m);

    m.vu1_state = &vu1;
    m.vu_interp = &interp;
    m.gs_sink   = &gs;
    m.gif       = &gif;
    m.vif1      = &vif1;

    auto read_qw = [&](uint32_t qw) -> Vec4f {
        Vec4f v{};
        std::memcpy(&v, vu1.data_mem + (qw & 0x3FFu) * 16u, 16);
        return v;
    };

    // 1. Test ALL 8 VIF bulk_unpack_fast formats in one contiguous stream!
    std::vector<uint32_t> stream;
    stream.push_back((0x01u << 24) | (1u << 8) | 1u); // STCYCL CL=1, WL=1
    stream.push_back((0x05u << 24) | 0u);             // STMOD = 0

    // (a) V4-32 linear (2 qwords at qw 0..1)
    stream.push_back((0x6Cu << 24) | (2u << 16) | 0u);
    for (uint32_t i = 0; i < 8u; ++i) stream.push_back(0x100u + i);

    // (b) V3-32 (2 qwords at qw 10..11)
    stream.push_back((0x68u << 24) | (2u << 16) | 10u);
    stream.push_back(1u); stream.push_back(2u); stream.push_back(3u);
    stream.push_back(4u); stream.push_back(5u); stream.push_back(6u);

    // (c) V2-32 (2 qwords at qw 20..21)
    stream.push_back((0x64u << 24) | (2u << 16) | 20u);
    stream.push_back(11u); stream.push_back(22u);
    stream.push_back(33u); stream.push_back(44u);

    // (d) S-32 (2 qwords at qw 30..31)
    stream.push_back((0x60u << 24) | (2u << 16) | 30u);
    stream.push_back(0xCAFEBABEu);
    stream.push_back(0xDEADBEEFu);

    // (e) V4-16 signed (qw 40) & unsigned (qw 41)
    stream.push_back((0x6Du << 24) | (1u << 16) | 40u);
    stream.push_back(0x0002FFFFu); // -1, +2
    stream.push_back(0xFFFC0003u); // +3, -4
    stream.push_back((0x6Du << 24) | (1u << 16) | (1u << 14) | 41u);
    stream.push_back(0x8000FFFFu); // 65535, 32768
    stream.push_back(0x00010002u); // 2, 1

    // (f) V2-16 signed (qw 50) & unsigned (qw 51)
    stream.push_back((0x65u << 24) | (1u << 16) | 50u);
    stream.push_back(0xFFFE0005u); // +5, -2
    stream.push_back((0x65u << 24) | (1u << 16) | (1u << 14) | 51u);
    stream.push_back(0xFFFF8001u); // 32769, 65535

    // (g) V4-8 signed (qw 60) & unsigned (qw 61)
    stream.push_back((0x6Eu << 24) | (1u << 16) | 60u);
    stream.push_back(0x807F01FFu); // -1, +1, +127, -128
    stream.push_back((0x6Eu << 24) | (1u << 16) | (1u << 14) | 61u);
    stream.push_back(0xFF800201u); // 1, 2, 128, 255

    // (h) V3-16 ODD count (3 qwords = 5 words -> 2 via bulk + 1 via scalar tail!) signed at qw 70..72
    stream.push_back((0x69u << 24) | (3u << 16) | 70u);
    stream.push_back(0x0002FFFFu); // q0: x=-1, y=2
    stream.push_back(0x0004FFFDu); // q0: z=-3 | q1: x=4
    stream.push_back(0x0006FFFBu); // q1: y=-5, z=6
    stream.push_back(0x0008FFF9u); // q2: x=-7, y=8
    stream.push_back(0x0000FFF7u); // q2: z=-9 (plus pad)

    // (i) V4-32 with skipping write (CL=3, WL=1 -> writes qw 80, 83)
    stream.push_back((0x01u << 24) | (1u << 8) | 3u);
    stream.push_back((0x6Cu << 24) | (2u << 16) | 80u);
    stream.push_back(10u); stream.push_back(20u); stream.push_back(30u); stream.push_back(40u);
    stream.push_back(50u); stream.push_back(60u); stream.push_back(70u); stream.push_back(80u);

    // (j) I-bit stall followed by buffered bulk UNPACK V4-8 + MARK, resumed via FBRST.STC!
    stream.push_back((0x01u << 24) | (1u << 8) | 1u);
    stream.push_back(0x80000000u | (0x07u << 24) | 0x1234u); // MARK 0x1234 with I-bit -> stalls!
    stream.push_back((0x6Eu << 24) | (2u << 16) | (1u << 14) | 90u); // buffered bulk V4-8 unsigned!
    stream.push_back(0x04030201u);
    stream.push_back(0x08070605u);

    vif1.write_fifo(stream.data(), stream.size());

    // Before STC: stalled with STAT.INT (bit 11) and STAT.MRK (bit 6), qw 90 NOT written yet!
    CHECK((vif1.read_reg(0x00u) & (1u << 11)) != 0u);
    CHECK((vif1.read_reg(0x00u) & (1u << 6))  != 0u);
    CHECK(vif1.read_reg(0x30u) == 0x1234u);
    CHECK(read_qw(90).u[0] == 0u);

    // Resume via FBRST.STC (val = 8) -> drains buffered bulk V4-8 UNPACK!
    vif1.write_reg(0x10u, 8u);
    CHECK((vif1.read_reg(0x00u) & (1u << 11)) == 0u);

    CHECK(read_qw(0).u[0] == 0x100u && read_qw(1).u[3] == 0x107u);
    CHECK(read_qw(10).u[2] == 3u && read_qw(10).u[3] == 0u && read_qw(11).u[0] == 4u);
    CHECK(read_qw(20).u[1] == 22u && read_qw(20).u[2] == 0u && read_qw(21).u[1] == 44u);
    CHECK(read_qw(30).u[0] == 0xCAFEBABEu && read_qw(30).u[3] == 0xCAFEBABEu);
    CHECK(read_qw(31).u[2] == 0xDEADBEEFu);
    CHECK(read_qw(40).i[0] == -1 && read_qw(40).i[1] == 2 && read_qw(40).i[2] == 3 && read_qw(40).i[3] == -4);
    CHECK(read_qw(41).u[0] == 65535u && read_qw(41).u[1] == 32768u && read_qw(41).u[2] == 2u && read_qw(41).u[3] == 1u);
    CHECK(read_qw(50).i[0] == 5 && read_qw(50).i[1] == -2 && read_qw(50).u[2] == 0u);
    CHECK(read_qw(51).u[0] == 32769u && read_qw(51).u[1] == 65535u && read_qw(51).u[3] == 0u);
    CHECK(read_qw(60).i[0] == -1 && read_qw(60).i[1] == 1 && read_qw(60).i[2] == 127 && read_qw(60).i[3] == -128);
    CHECK(read_qw(61).u[0] == 1u && read_qw(61).u[1] == 2u && read_qw(61).u[2] == 128u && read_qw(61).u[3] == 255u);
    CHECK(read_qw(70).i[0] == -1 && read_qw(70).i[1] == 2 && read_qw(70).i[2] == -3);
    CHECK(read_qw(71).i[0] == 4  && read_qw(71).i[1] == -5 && read_qw(71).i[2] == 6);
    CHECK(read_qw(72).i[0] == -7 && read_qw(72).i[1] == 8  && read_qw(72).i[2] == -9);
    CHECK(read_qw(80).u[0] == 10u && read_qw(80).u[3] == 40u);
    CHECK(read_qw(83).u[0] == 50u && read_qw(83).u[3] == 80u);
    CHECK(read_qw(90).u[0] == 1u && read_qw(90).u[3] == 4u);
    CHECK(read_qw(91).u[0] == 5u && read_qw(91).u[3] == 8u);

    // 2. Test GIF burst fast-paths: PATH1 wrap-around + A+D + COD3 3-reg ST->RGBAQ->XYZ2 & XYZF2 (with ADC!) + REGLIST + unaligned IMAGE
    auto write_vu_q64 = [&](uint32_t qw, uint64_t lo, uint64_t hi) {
        uint8_t* p = vu1.data_mem + (qw & 0x3FFu) * 16u;
        std::memcpy(p + 0, &lo, 8);
        std::memcpy(p + 8, &hi, 8);
    };

    // Place a 2-tag packet straddling VU1 data_mem wrap boundary (qw 1022 -> 1023 -> 0 -> ...)
    // Tag 1 (qw 1022): A+D NLOOP=2, EOP=0 (TEXFLUSH + NOP filtered)
    write_vu_q64(1022, 2ULL | (1ULL << 60), 0xEULL);
    write_vu_q64(1023, 0x1122334455667788ULL, GsReg::TEXFLUSH);
    write_vu_q64(0,    0x9999999999999999ULL, GsReg::NOP);

    // Tag 2 (qw 1): COD3 3-reg ST(2) -> RGBAQ(1) -> XYZF2(4), NLOOP=2, PRE=1 (PRIM=4), EOP=1
    write_vu_q64(1, 2ULL | (1ULL << 15) | (1ULL << 46) | (4ULL << 47) | (3ULL << 60), 0x412ULL);
    // Vert 0 (qw 2..4): ST with Q=0x3F800000, RGBA=(10,20,30,40), XYZF2 (ADC=0, fog=0x55)
    write_vu_q64(2, 0x3F0000003E800000ULL, 0x000000003F800000ULL);
    write_vu_q64(3, (20ULL << 32) | 10ULL, (40ULL << 32) | 30ULL);
    write_vu_q64(4, (200ULL << 32) | 100ULL, ((0x55ULL << 4) << 32) | (0x12345ULL << 4));
    // Vert 1 (qw 5..7): ST with Q=0x40000000, RGBA=(1,2,3,4), XYZF3 (ADC=1 -> bit 15 of w3!)
    write_vu_q64(5, 0x3F8000003F800000ULL, 0x0000000040000000ULL);
    write_vu_q64(6, (2ULL << 32) | 1ULL, (4ULL << 32) | 3ULL);
    write_vu_q64(7, (400ULL << 32) | 300ULL, (((1ULL << 15) | (0xAAULL << 4)) << 32) | (0x54321ULL << 4));

    gs.regs.clear();
    gif.kick_path1(vu1.data_mem, 1022u);

    // Expected writes: TEXFLUSH, PRIM(4), ST, RGBAQ(Q=1.0), XYZF2, ST, RGBAQ(Q=2.0), XYZF3
    CHECK(gs.regs.size() == 8u);
    CHECK(gs.regs[0].reg == GsReg::TEXFLUSH && gs.regs[0].val == 0x1122334455667788ULL);
    CHECK(gs.regs[1].reg == GsReg::PRIM     && gs.regs[1].val == 4ULL);
    CHECK(gs.regs[2].reg == GsReg::ST       && gs.regs[2].val == 0x3F0000003E800000ULL);
    CHECK(gs.regs[3].reg == GsReg::RGBAQ    && gs.regs[3].val == ((0x3F800000ULL << 32) | (40ULL << 24) | (30ULL << 16) | (20ULL << 8) | 10ULL));
    CHECK(gs.regs[4].reg == GsReg::XYZF2    && gs.regs[4].val == ((0x55ULL << 56) | (0x12345ULL << 32) | (200ULL << 16) | 100ULL));
    CHECK(gs.regs[5].reg == GsReg::ST       && gs.regs[5].val == 0x3F8000003F800000ULL);
    CHECK(gs.regs[6].reg == GsReg::RGBAQ    && gs.regs[6].val == ((0x40000000ULL << 32) | (4ULL << 24) | (3ULL << 16) | (2ULL << 8) | 1ULL));
    CHECK(gs.regs[7].reg == GsReg::XYZF3    && gs.regs[7].val == ((0xAAULL << 56) | (0x54321ULL << 32) | (400ULL << 16) | 300ULL));

    // Also verify PATH2 4-byte-unaligned IMAGE upload (odd leading VIF NOP before DIRECT!)
    gs.hwregs.clear();
    std::vector<uint32_t> direct_stream = {
        0x00000000u,                        // 1 leading NOP -> shifts DIRECT payload by 4 bytes (not 8-byte aligned!)
        (0x50u << 24) | 3u,                 // DIRECT 3 qwords (1 GIFtag IMAGE NLOOP=2 + 2 data qwords)
        2u | (1u << 15), 0x08000000u, 0u, 0u, // GIFtag FLG=2 (IMAGE), NLOOP=2, EOP=1
        0xAAAAAAAAu, 0xBBBBBBBBu, 0xCCCCCCCCu, 0xDDDDDDDDu,
        0x11111111u, 0x22222222u, 0x33333333u, 0x44444444u,
    };
    vif1.write_fifo(direct_stream.data(), direct_stream.size());
    CHECK(gs.hwregs.size() == 4u);
    CHECK(gs.hwregs[0] == 0xBBBBBBBBAAAAAAAAULL);
    CHECK(gs.hwregs[1] == 0xDDDDDDDDCCCCCCCCULL);
    CHECK(gs.hwregs[2] == 0x2222222211111111ULL);
    CHECK(gs.hwregs[3] == 0x4444444433333333ULL);
}

// ============================================================================
// TEST 17: Unified NEON VIF UNPACK Exhaustive Differential & Chunk-Split Equivalence
//   Covers ALL 13 formats (incl. V3-8, S-16, S-8, V2-8, V4-5), M=1 uniform & multi-cycle
//   STMASK (ROW/COL/write-protect), STMOD=0/1/2, CL>WL skipping, CL<WL filling, & 1/2/3/5-word splits!
// ============================================================================

void test_vif_neon_masked_stmod_filling_and_split_equivalence() {
    auto build_complex_stream = []() -> std::vector<uint32_t> {
        std::vector<uint32_t> s;
        // Multiple NOPs (coalesced header fast-path)
        s.push_back(0x00000000u);
        s.push_back(0x00000000u);
        // STROW = {100, 200, 300, 0x3F800000}, STCOL = {0xAA, 0xBB, 0xCC, 0xDD}
        s.push_back(0x30u << 24);
        s.push_back(100u); s.push_back(200u); s.push_back(300u); s.push_back(0x3F800000u);
        s.push_back(0x31u << 24);
        s.push_back(0xAAu); s.push_back(0xBBu); s.push_back(0xCCu); s.push_back(0xDDu);

        // 1. Tier 2 (no write-prot): V3-8 signed (5 elements = 15 bytes = 4 words!), WL=1 CL=1,
        //    M=1 STMASK=0x40 (x,y,z=data, w=ROW[3]=0x3F800000), STMOD=0 -> qw 0..4
        s.push_back((0x01u << 24) | (1u << 8) | 1u);
        s.push_back(0x20u << 24);
        s.push_back(0x00000040u); // cycle 0: w=ROW, xyz=data
        s.push_back((0x05u << 24) | 0u);
        s.push_back((0x7Au << 24) | (5u << 16) | 0u); // V3-8 masked (0x6A | 0x10 = 0x7A)
        // 5 x 3 bytes = 15 bytes: (-1,2,-3), (4,-5,6), (-7,8,-9), (10,-11,12), (-13,14,-15)
        const int8_t v38[16] = {-1, 2, -3, 4, -5, 6, -7, 8, -9, 10, -11, 12, -13, 14, -15, 0};
        for (int i = 0; i < 4; ++i) {
            uint32_t w;
            std::memcpy(&w, v38 + i * 4, 4);
            s.push_back(w);
        }

        // 2. Tier 2 (WITH write-protect mk==3 + STMOD=1 offset + CL=3 WL=1 skipping!):
        //    V2-16 signed (3 elems -> qw 10, 13, 16), STMASK: x=data(+ROW[0]), y=COL[0], z=write-prot, w=ROW[3]
        s.push_back((0x01u << 24) | (1u << 8) | 3u);
        s.push_back(0x20u << 24);
        // c0: lane0=0(data), lane1=2(COL), lane2=3(write-prot), lane3=1(ROW) -> (1<<6)|(3<<4)|(2<<2)|0 = 0x78
        s.push_back(0x78787878u);
        s.push_back((0x05u << 24) | 1u); // STMOD = 1 (offset add on mk==0 lanes only!)
        s.push_back((0x75u << 24) | (3u << 16) | 10u); // V2-16 masked (0x65 | 0x10 = 0x75)
        s.push_back(0x0002FFFB); // x=-5 (+100=95), y=2 (overridden by COL[0]=0xAA)
        s.push_back(0x0000000Au); // x=10 (+100=110)
        s.push_back(0xFFFF0014u); // x=20 (+100=120)

        // 3. Remaining unmasked Tier-1 formats: S-16 (3 elems), S-8 (5 elems), V2-8 (3 elems), V4-5 (3 elems, ignores STMOD=1!)
        s.push_back((0x01u << 24) | (1u << 8) | 1u);
        s.push_back((0x05u << 24) | 0u);
        // S-16 signed (3 elems = 6 bytes = 2 words) at qw 20..22
        s.push_back((0x61u << 24) | (3u << 16) | 20u);
        s.push_back(0x0007FFFEu); // -2, +7
        s.push_back(0x0000FFF6u); // -10
        // S-8 unsigned (5 elems = 5 bytes = 2 words) at qw 25..29
        s.push_back((0x62u << 24) | (5u << 16) | (1u << 14) | 25u);
        s.push_back(0x80402010u); // 0x10, 0x20, 0x40, 0x80
        s.push_back(0x000000FFu); // 0xFF
        // V2-8 signed (3 elems = 6 bytes = 2 words) at qw 32..34
        s.push_back((0x66u << 24) | (3u << 16) | 32u);
        s.push_back(0x04FD02FFu); // (-1,2), (-3,4)
        s.push_back(0x000006FBu); // (-5,6)
        // V4-5 (3 elems = 6 bytes = 2 words) with STMOD=1 set (MUST ignore STMOD=1!) at qw 36..38
        s.push_back((0x05u << 24) | 1u);
        s.push_back((0x6Fu << 24) | (3u << 16) | 36u);
        s.push_back(0x001F83E0u); // e0=(0,31<<3,0,1<<7), e1=(31<<3,0,0,0)
        s.push_back(0x00007C00u); // e2=(0,0,31<<3,0)

        // 4. Tier 3: Multi-cycle STMASK (m0 != m1 != m2 != m3) + CL=2, WL=4 FILLING + STMOD=2 (difference!)
        //    7 output qwords at qw 50..56 (4 input V4-16 elems -> cyc 0,1 data, 2,3 fill, 0,1 data, 2 fill!)
        s.push_back((0x01u << 24) | (4u << 8) | 2u); // CL=2, WL=4
        s.push_back((0x05u << 24) | 2u);             // STMOD=2 (difference!)
        s.push_back(0x30u << 24);
        s.push_back(10u); s.push_back(20u); s.push_back(30u); s.push_back(40u); // reset ROW
        s.push_back(0x20u << 24);
        // mc0: all data (0x00)
        // mc1: x=data(0), y=ROW(1), z=COL[1](2), w=write-prot(3) -> (3<<6)|(2<<4)|(1<<2)|0 = 0xE4
        // mc2 (fill): x=ROW(0), y=COL[2](2), z=write-prot(3), w=ROW(1) -> (1<<6)|(3<<4)|(2<<2)|0 = 0x78
        // mc3 (fill): x=COL[3](2), y=ROW(1), z=ROW(0), w=write-prot(3) -> (3<<6)|(0<<4)|(1<<2)|2 = 0xC6
        s.push_back(0xC678E400u);
        s.push_back((0x7Du << 24) | (7u << 16) | 50u); // V4-16 masked (0x6D | 0x10 = 0x7D), count=7 (4 inputs = 8 words)
        // elem 0 (mc0, all data): +1,+2,+3,+4 -> ROW becomes (11,22,33,44), qw 50 = (11,22,33,44)
        s.push_back(0x00020001u); s.push_back(0x00040003u);
        // elem 1 (mc1, only x updates ROW!): +5,+99,+99,+99 -> ROW becomes (16,22,33,44), qw 51 = (16, 22, 0xBB, kept!)
        s.push_back(0x00630005u); s.push_back(0x00630063u);
        // elem 2 (mc0, all data): -6,+8,-3,+6 -> ROW becomes (10,30,30,50), qw 54 = (10,30,30,50)
        s.push_back(0x0008FFFAu); s.push_back(0x0006FFFDu);
        // elem 3 (mc1, only x updates ROW!): +10,... -> ROW becomes (20,30,30,50), qw 55 = (20, 30, 0xBB, kept!)
        s.push_back(0x0001000Au); s.push_back(0x00010001u);

        return s;
    };

    const std::vector<uint32_t> stream = build_complex_stream();

    // Run under 5 different DMA chunking granularities: bulk, 1-word, 2-word, 3-word, 5-word!
    const size_t chunk_sizes[5] = {stream.size(), 1u, 2u, 3u, 5u};
    std::vector<uint8_t> ref_dmem;
    uint32_t ref_row[4]{};

    for (size_t ci = 0; ci < 5u; ++ci) {
        Machine m{};
        VuInterp interp;
        VuState vu1{};
        interp.reset(vu1, true);
        // Pre-seed vu1.data_mem with recognizable pattern to verify write-protect (mk==3) preservation!
        for (uint32_t q = 0; q < 1024u; ++q) {
            uint32_t seed[4] = {0xDEAD0000u + q, 0xDEAD1000u + q, 0xDEAD2000u + q, 0xDEAD3000u + q};
            std::memcpy(vu1.data_mem + q * 16u, seed, 16);
        }
        Vif vif1(1, m);
        m.vu1_state = &vu1;
        m.vu_interp = &interp;
        m.vif1      = &vif1;

        const size_t step = chunk_sizes[ci];
        for (size_t off = 0; off < stream.size(); off += step) {
            const size_t n = std::min<size_t>(step, stream.size() - off);
            vif1.write_fifo(stream.data() + off, n);
        }

        auto read_qw = [&](uint32_t qw) -> Vec4f {
            Vec4f v{};
            std::memcpy(&v, vu1.data_mem + (qw & 0x3FFu) * 16u, 16);
            return v;
        };

        // Verify exact analytical oracle values on EVERY chunking mode!
        // 1. V3-8 masked (qw 0..4)
        CHECK(read_qw(0).i[0] == -1  && read_qw(0).i[1] == 2   && read_qw(0).i[2] == -3  && read_qw(0).u[3] == 0x3F800000u);
        CHECK(read_qw(4).i[0] == -13 && read_qw(4).i[1] == 14  && read_qw(4).i[2] == -15 && read_qw(4).u[3] == 0x3F800000u);

        // 2. V2-16 masked + write-protect + STMOD=1 + CL=3/WL=1 skipping (qw 10, 13, 16; qw 11 untouched!)
        CHECK(read_qw(10).u[0] == 95u  && read_qw(10).u[1] == 0xAAu && read_qw(10).u[2] == 0xDEAD2000u + 10u && read_qw(10).u[3] == 0x3F800000u);
        CHECK(read_qw(11).u[0] == 0xDEAD0000u + 11u); // skipped!
        CHECK(read_qw(13).u[0] == 110u && read_qw(13).u[1] == 0xAAu && read_qw(13).u[2] == 0xDEAD2000u + 13u && read_qw(13).u[3] == 0x3F800000u);
        CHECK(read_qw(16).u[0] == 120u && read_qw(16).u[1] == 0xAAu && read_qw(16).u[2] == 0xDEAD2000u + 16u && read_qw(16).u[3] == 0x3F800000u);

        // 3. S-16, S-8, V2-8, V4-5 (ignoring STMOD=1)
        CHECK(read_qw(20).i[0] == -2 && read_qw(20).i[3] == -2 && read_qw(22).i[0] == -10);
        CHECK(read_qw(25).u[0] == 0x10u && read_qw(28).u[0] == 0x80u && read_qw(29).u[3] == 0xFFu);
        CHECK(read_qw(32).i[0] == -1 && read_qw(32).i[1] == 2 && read_qw(34).i[0] == -5 && read_qw(34).i[1] == 6);
        CHECK(read_qw(36).u[1] == (31u << 3) && read_qw(36).u[3] == (1u << 7));
        CHECK(read_qw(37).u[0] == (31u << 3) && read_qw(37).u[3] == 0u);
        CHECK(read_qw(38).u[2] == (31u << 3));

        // 4. Multi-cycle STMASK + CL=2/WL=4 filling + STMOD=2 difference (qw 50..56)
        CHECK(read_qw(50).u[0] == 11u   && read_qw(50).u[1] == 22u   && read_qw(50).u[2] == 33u && read_qw(50).u[3] == 44u);
        CHECK(read_qw(51).u[0] == 16u   && read_qw(51).u[1] == 22u   && read_qw(51).u[2] == 0xBBu && read_qw(51).u[3] == 0xDEAD3000u + 51u);
        CHECK(read_qw(52).u[0] == 16u   && read_qw(52).u[1] == 0xCCu && read_qw(52).u[2] == 0xDEAD2000u + 52u && read_qw(52).u[3] == 44u);
        CHECK(read_qw(53).u[0] == 0xDDu && read_qw(53).u[1] == 22u   && read_qw(53).u[2] == 33u && read_qw(53).u[3] == 0xDEAD3000u + 53u);
        CHECK(read_qw(54).u[0] == 10u   && read_qw(54).u[1] == 30u   && read_qw(54).u[2] == 30u && read_qw(54).u[3] == 50u);
        CHECK(read_qw(55).u[0] == 20u   && read_qw(55).u[1] == 30u   && read_qw(55).u[2] == 0xBBu && read_qw(55).u[3] == 0xDEAD3000u + 55u);
        CHECK(read_qw(56).u[0] == 20u   && read_qw(56).u[1] == 0xCCu && read_qw(56).u[2] == 0xDEAD2000u + 56u && read_qw(56).u[3] == 50u);
        CHECK(vif1.read_reg(0x100u) == 20u && vif1.read_reg(0x110u) == 30u &&
              vif1.read_reg(0x120u) == 30u && vif1.read_reg(0x130u) == 50u);

        if (ci == 0u) {
            ref_dmem.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
            for (int c = 0; c < 4; ++c) ref_row[c] = vif1.state().row[c];
        } else {
            CHECK(std::memcmp(ref_dmem.data(), vu1.data_mem, VU1_DATA_SIZE) == 0);
            for (int c = 0; c < 4; ++c) CHECK(vif1.state().row[c] == ref_row[c]);
        }
    }
}

// ============================================================================
// TEST 18: Audit Hardening — MFIFO Mid-Payload Wrap, SIF0 Dest-Chain Stall Resume,
//          Multi-Instance Concurrent VIF Isolation & Reserved UNPACK Rejection
// ============================================================================

void test_audit_mfifo_wrap_sif0_stall_multi_vif_and_reserved_unpack() {
    Machine m{};
    Memory mem;
    CHECK(mem.init());
    MockGsSink gs;
    Gif gif(m);
    Dmac dmac(m);
    m.mem     = &mem;
    m.gs_sink = &gs;
    m.gif     = &gif;
    m.dmac    = &dmac;
    mem.attach(&m);

    uint8_t* ram = mem.ram();

    // 1. MFIFO Ring Wrap Mid-Payload (D_CTRL.MFD=3 -> GIF, RBOR=0x20000, RBSR=0x30 -> 64-byte = 4-qword ring!)
    //    Place CNT(qwc=3) at 0x20020 (qw 2 of ring): payload is qw 3 (0x20030), then WRAPS to qw 0 (0x20000) & qw 1 (0x20010)!
    //    Next tag after CNT wraps back to qw 2? Better: use 8-qword ring (RBSR=0x70 = 128 bytes):
    //      0x20060 (qw 6): CNT(qwc=3) -> payload at qw 7 (0x20070), WRAPS to qw 0 (0x20000), qw 1 (0x20010)!
    //      0x20020 (qw 2): REFE(qwc=2, addr=0x30000 OUTSIDE MFIFO!) -> must read regular EE RAM at 0x30000 without wrapping!
    constexpr uint32_t kRbor   = 0x00020000u;
    constexpr uint32_t kRbsr   = 0x00000070u; // 128-byte (8-qword) ring: [0x20000..0x20070]
    constexpr uint32_t kExtBuf = 0x00030000u;

    auto put_q64 = [&](uint32_t addr, uint64_t lo, uint64_t hi) {
        std::memcpy(ram + addr + 0u, &lo, 8);
        std::memcpy(ram + addr + 8u, &hi, 8);
    };
    auto put_tag = [&](uint32_t addr, uint32_t id, uint32_t qwc, uint32_t next_addr) {
        const uint32_t lo = (id << 28) | (qwc & 0xFFFFu);
        std::memcpy(ram + addr + 0u, &lo, 4);
        std::memcpy(ram + addr + 4u, &next_addr, 4);
        std::memset(ram + addr + 8u, 0, 8);
    };

    // Guard canary right AFTER MFIFO ring end (0x20080) — MUST NEVER be read!
    put_q64(0x20080u, 0xBAD0BAD0BAD0BAD0ULL, GsReg::TEXFLUSH);

    // Tag 0 at 0x20060: CNT qwc=3 (1 A+D GIFtag NLOOP=2 + 2 A+D entries straddling ring end!)
    put_tag(kRbor + 0x60u, 1u, 3u, 0u);
    put_q64(kRbor + 0x70u, 2ULL | (1ULL << 15) | (1ULL << 60), 0xEULL); // GIFtag A+D NLOOP=2
    put_q64(kRbor + 0x00u, 0x1111111111111111ULL, GsReg::TEXA);         // wrapped to ring base!
    put_q64(kRbor + 0x10u, 0x2222222222222222ULL, GsReg::TEXCLUT);      // ring + 0x10

    // Tag 1 at 0x20020: REFE qwc=2 at kExtBuf (OUTSIDE MFIFO!)
    put_tag(kRbor + 0x20u, 0u, 2u, kExtBuf);
    put_q64(kExtBuf + 0x00u, 1ULL | (1ULL << 15) | (1ULL << 60), 0xEULL);
    put_q64(kExtBuf + 0x10u, 0x3333333333333333ULL, GsReg::FOGCOL);

    dmac.write_reg(0x1000E000u, 1u | (3u << 2)); // D_CTRL: DMAE=1, MFD=3 (GIF MFIFO)
    dmac.write_reg(0x1000E040u, kRbsr);          // D_RBSR
    dmac.write_reg(0x1000E050u, kRbor);          // D_RBOR
    dmac.write_reg(0x1000A030u, kRbor + 0x60u);  // D2_TADR
    dmac.write_reg(0x1000A020u, 0u);             // D2_QWC
    dmac.write_reg(0x1000A000u, 1u | (1u << 2) | (1u << 8)); // DIR=1, MOD=1 (chain), STR=1

    CHECK(!dmac.is_channel_active(DmaChannelId::GIF));
    CHECK(gs.regs.size() == 3u);
    CHECK(gs.regs[0].reg == GsReg::TEXA    && gs.regs[0].val == 0x1111111111111111ULL);
    CHECK(gs.regs[1].reg == GsReg::TEXCLUT && gs.regs[1].val == 0x2222222222222222ULL);
    CHECK(gs.regs[2].reg == GsReg::FOGCOL  && gs.regs[2].val == 0x3333333333333333ULL);
    dmac.write_reg(0x1000E000u, 1u); // Clear MFD back to 0

    // 2. SIF0 Destination Chain Mid-Payload Stall & Resume (MUST preserve END flag in CHCR[31:28]!)
    struct MockChunkedIop : public IopSif {
        std::deque<uint8_t> bytes;
        explicit MockChunkedIop(Machine& mm) : IopSif(mm) {}
        void push(const void* p, size_t n) {
            const uint8_t* b = static_cast<const uint8_t*>(p);
            bytes.insert(bytes.end(), b, b + n);
        }
        bool has_sif0_data() const override { return !bytes.empty(); }
        size_t pull_sif0_dma(uint8_t* dst, size_t max_bytes) override {
            const size_t n = std::min(max_bytes, bytes.size()) & ~size_t(15u);
            for (size_t i = 0; i < n; ++i) {
                dst[i] = bytes.front();
                bytes.pop_front();
            }
            return n;
        }
    };

    MockChunkedIop iop(m);
    m.iop = &iop;

    constexpr uint32_t kSifDst = 0x00040000u;
    uint8_t sif_tag[16]{};
    const uint32_t sif_tag_lo = (7u << 28) | 4u; // ID=7 (END), QWC=4
    std::memcpy(sif_tag + 0, &sif_tag_lo, 4);
    std::memcpy(sif_tag + 4, &kSifDst, 4);
    iop.push(sif_tag, 16);
    uint64_t qdata[8] = {10, 11, 20, 21, 30, 31, 40, 41};
    iop.push(qdata, 32); // Push ONLY first 2 of 4 qwords -> stalls mid-payload!

    dmac.write_reg(0x1000C020u, 0u); // D5_QWC = 0
    dmac.write_reg(0x1000C000u, (1u << 2) | (1u << 8)); // MOD=1 (Dest Chain), STR=1

    CHECK(dmac.is_channel_active(DmaChannelId::SIF0));
    CHECK(dmac.channel(DmaChannelId::SIF0).qwc == 2u); // 2 qwords remaining!

    // Push remaining 2 qwords PLUS a decoy tag right behind it that MUST NOT be consumed!
    iop.push(qdata + 4, 32);
    uint8_t decoy_tag[16] = {0xFF, 0xFF, 0xFF, 0xFF};
    iop.push(decoy_tag, 16);

    dmac.kick_sif0();
    CHECK(!dmac.is_channel_active(DmaChannelId::SIF0)); // Saved END flag finished channel!
    CHECK(iop.bytes.size() == 16u);                     // Decoy tag untouched!
    uint64_t got_q[8]{};
    std::memcpy(got_q, ram + kSifDst, 64);
    for (int i = 0; i < 8; ++i) CHECK(got_q[i] == qdata[i]);
    m.iop = nullptr;

    // 3. Multi-Instance Concurrent VIF Isolation + Reserved UNPACK (vn=0, vl=3) Rejection
    Machine ma{}, mb{};
    VuInterp interp_a, interp_b;
    VuState vu_a{}, vu_b{};
    interp_a.reset(vu_a, true);
    interp_b.reset(vu_b, true);
    Vif vif_a(1, ma), vif_b(1, mb);
    ma.vu1_state = &vu_a; ma.vu_interp = &interp_a; ma.vif1 = &vif_a;
    mb.vu1_state = &vu_b; mb.vu_interp = &interp_b; mb.vif1 = &vif_b;

    // Seed vu_b qw 0 with 0x55555555 so we can verify reserved UNPACK (0x63) does NOT zero-fill it!
    const uint32_t sentinel[4] = {0x55555555u, 0x55555555u, 0x55555555u, 0x55555555u};
    std::memcpy(vu_b.data_mem, sentinel, 16);

    // Stall vif_a on I-bit MARK with pending UNPACK behind it
    std::vector<uint32_t> sa = {0x87001234u, (0x01u << 24) | 0x0101u, (0x60u << 24) | (1u << 16) | 0u, 0xCAFE0001u};
    vif_a.write_fifo(sa.data(), sa.size());
    CHECK((vif_a.read_reg(0x00u) & (1u << 11)) != 0u);

    // Concurrent vif_b (same id=1!) MUST NOT be stalled by vif_a and MUST reject reserved UNPACK 0x63 (vn=0,vl=3)!
    std::vector<uint32_t> sb = {
        (0x01u << 24) | 0x0101u,
        (0x63u << 24) | (4u << 16) | 0u, // Reserved (vn=0, vl=3) -> MUST NOT zero-fill qw 0!
        (0x60u << 24) | (1u << 16) | 1u, // Valid S-32 to qw 1
        0xBEEF0002u,
    };
    vif_b.write_fifo(sb.data(), sb.size());
    CHECK((vif_b.read_reg(0x00u) & (1u << 11)) == 0u);

    uint32_t qb0[4]{}, qb1[4]{}, qa0[4]{};
    std::memcpy(qb0, vu_b.data_mem +  0u, 16);
    std::memcpy(qb1, vu_b.data_mem + 16u, 16);
    std::memcpy(qa0, vu_a.data_mem +  0u, 16);
    CHECK(qb0[0] == 0x55555555u && qb0[3] == 0x55555555u); // Reserved 0x63 did NOT zero-fill!
    CHECK(qb1[0] == 0xBEEF0002u);                          // Concurrent vif_b ran freely!
    CHECK(qa0[0] == 0u);                                   // vif_a still cleanly stalled!

    // Resume vif_a via FBRST.STC -> completes buffered UNPACK without touching vif_b!
    vif_a.write_reg(0x10u, 8u);
    std::memcpy(qa0, vu_a.data_mem + 0u, 16);
    CHECK(qa0[0] == 0xCAFE0001u);
}

// ============================================================================
// TEST 19: Priority 1A (#179) — Sound JR/JALR is_ind_delay Liveness, FSAND 0xC30 (I/D),
//          Branchless NEON fmac_flags/clip_xyz/128-bit Pipe Shifts & Stack stp_q XGKICK
// ============================================================================

void test_vu_priority1a_neon_stubs_and_ind_delay_liveness() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    // 1. Computed JR (unmatched reg!) + JALR jumping directly into FSAND(0x2)/FMAND/FCGET/FSAND(0xC30)
    VuState s_i{}, s_j{};
    interp.reset(s_i, true);
    interp.reset(s_j, true);

    auto init_ind = [](VuState& s) {
        s.vf[1] = vec4( 3.0f, -2.0f,  0.0f,  1.0f);
        s.vf[2] = vec4( 5.0f, -2.0f,  4.0f,  0.0f);
        s.vf[3] = vec4(-2.0f,  5.0f, -0.5f,  1.5f);
        s.vi[2] = 20u; // Computed jump target A (NO BAL writes vi2!)
        s.vi[3] = 30u; // JALR target B
        s.vi[9] = 0xFFFFu;
    };
    init_ind(s_i);
    init_ind(s_j);

    std::vector<VuPair> prog(40, {vu_lo_nop(), vu_nop()});
    // idx 0: FCSET 0 ; DIV Q, vf1.x(3), vf2.w(0) -> D=1, DS=1!
    prog[0]  = {vu_lo_imm24(0x11u, 0x000000u), vu_nop()};
    prog[1]  = {vu_lo_sp2((3u << 2) | 0u, 2, 1, 0x38u), vu_nop()}; // DIV Q, vf1.x, vf2.w(0)
    // idx 2: CLIPw.xyz vf3, vf3w (-x,+y -> 0x06)
    prog[2]  = {vu_lo_nop(), vu_up_sp2(0xE, 3, 3, 0x1Fu)};
    // idx 3: SUB vf4, vf1, vf2 (x=-2 S, y=0 Z, z=-4 S, w=+1)
    prog[3]  = {vu_lo_nop(), vu_up(0xF, 2, 1, 4, 0x2Cu)};
    // idx 4: NOP
    prog[4]  = {vu_lo_nop(), vu_nop()};
    // idx 5: Unmatched computed JR vi2 (-> idx 20)! Delay slot idx 6 -> lands at idx 20 (4 cycles after idx 3!)
    prog[5]  = {vu_lo_op7(0x24u, 0, 0, 2, 0), vu_nop()};
    prog[6]  = {vu_lo_nop(), vu_nop()};

    // Target A (idx 20): immediate FSAND 0x2, FMAND, FCGET, FSAND 0xC30 (I/D bits only -> needs_sticky_status=false!), then JALR vi14, vi3 (->30)
    prog[20] = {vu_lo_imm12(0x16u, 5, 0x002u), vu_nop()};      // FSAND vi5, 0x2 (sign bit of SUB at idx 3!)
    prog[21] = {vu_lo_op7(0x1Au, 0, 6, 9, 0), vu_nop()};       // FMAND vi6, vi9 (MAC flags of SUB at idx 3!)
    prog[22] = {vu_lo_op7(0x1Cu, 0, 7, 0, 0), vu_nop()};       // FCGET vi7 (CLIP of idx 2 = 0x06!)
    prog[23] = {vu_lo_imm12(0x16u, 8, 0xC30u), vu_nop()};      // FSAND vi8, 0xC30 (D=0x20, DS=0x800 from DIV!)
    prog[24] = {vu_lo_op7(0x25u, 0, 14, 3, 0), vu_up_sp2(0xE, 1, 1, 0x1Fu)}; // JALR vi14, vi3 + CLIP vf1 (+x,-y -> 0x09)
    prog[25] = {vu_lo_nop(), vu_nop()};
    // Return from JALR (idx 26): wait 2 cycles then read FCGET vi10 [E-bit]
    prog[26] = {vu_lo_nop(), vu_nop()};
    prog[27] = {vu_lo_op7(0x1Cu, 0, 10, 0, 0), vu_nop(VU_E_BIT)};
    prog[28] = {vu_lo_nop(), vu_nop()};

    // Target B (idx 30): return via JR vi14
    prog[30] = {vu_lo_op7(0x24u, 0, 0, 14, 0), vu_nop()};
    prog[31] = {vu_lo_nop(), vu_nop()};

    load_vu_prog(s_i, prog);
    load_vu_prog(s_j, prog);

    CHECK(interp.run_micro(s_i, 0u) == jit.run_micro(s_j, 0u));
    CHECK(compare_vu_states(s_i, s_j, false));
    CHECK(jit.stats().interp_runs == 0u);
    CHECK(s_j.vi[5] == 0x002u);
    CHECK(s_j.vi[6] == s_i.vi[6] && (s_j.vi[6] & 0x00A4u) == 0x00A4u); // Sx(0x80)|Sz(0x20)|Zy(0x04)
    CHECK(s_j.vi[7] == 0x006u);
    CHECK((s_j.vi[8] & 0x0820u) == 0x0820u); // D(0x20) & DS(0x800) set without triggering sticky FMAC!
    CHECK(s_j.vi[10] == ((0x006u << 6) | 0x009u));

    // 2. Branchless NEON fmac_flags & clip_xyz IEEE-754 edge torture (subnormals, -0.0, Inf, NaN, partial dest masks, sticky FSEQ/FSOR)
    VuState e_i{}, e_j{};
    interp.reset(e_i, true);
    interp.reset(e_j, true);

    auto init_edge = [](VuState& s) {
        s.vf[1].u[0] = 0x7F7FFFFFu; // +FMAX
        s.vf[1].u[1] = 0xFF7FFFFFu; // -FMAX
        s.vf[1].u[2] = 0x00800000u; // min normal (~1.175e-38)
        s.vf[1].u[3] = 0x80800000u; // -min normal
        s.vf[2].u[0] = 0x7F7FFFFFu; // +FMAX -> +Inf (overflow + clamp!)
        s.vf[2].u[1] = 0xFF7FFFFFu; // -FMAX -> -Inf (overflow + clamp!)
        s.vf[2].u[2] = 0x3F000000u; // 0.5 -> subnormal when multiplied by min normal (underflow + flush!)
        s.vf[2].u[3] = 0x3F000000u; // 0.5 -> neg subnormal when multiplied by -min normal (S+Z+U + flush to -0.0!)
        // CLIP subnormals & Inf/NaN & exact boundary equality (val == +-|w|)
        s.vf[3].u[0] = 0x00000002u; // tiny subnormal -> flushes to 0.0
        s.vf[3].u[1] = 0x80000005u; // neg subnormal  -> flushes to -0.0
        s.vf[3].u[2] = 0x7F800000u; // +Inf -> clamps to +FMAX
        s.vf[3].u[3] = 0x00000001u; // subnormal w -> flushes to 0.0! (+FMAX > 0.0 -> +z clip only = 0x10!)
        s.vf[4] = vec4(2.0f, -2.0f, 2.0001f, -2.0f); // x==+|w| (no clip), y==-|w| (no clip), z>+|w| (+z = 0x10!)
        s.vi[9] = 0xFFFFu;
    };
    init_edge(e_i);
    init_edge(e_j);

    std::vector<VuPair> eprog = {
        {vu_lo_imm24(0x11u, 0u), vu_nop()},
        // 1: ADD.xy vf10, vf1, vf2 (partial mask 0xC: x=+Inf->+FMAX, y=-Inf->-FMAX; z,w disabled!)
        {vu_lo_nop(), vu_up(0xCu, 2, 1, 10, 0x28u)},
        // 2: MUL.zw vf11, vf1, vf2 (partial mask 0x3: z=subnormal->+0 (Z+U), w=neg subnormal->-0 (S+Z+U)!)
        {vu_lo_nop(), vu_up(0x3u, 2, 1, 11, 0x2Au)},
        // 3: CLIPw.xyz vf3, vf3w (subnormal vs subnormal + +Inf!)
        {vu_lo_nop(), vu_up_sp2(0xE, 3, 3, 0x1Fu)},
        // 4: CLIPw.xyz vf4, vf4w (exact equality boundary + negative w!)
        {vu_lo_nop(), vu_up_sp2(0xE, 4, 4, 0x1Fu)},
        // 5: FMAND vi1, vi9 (MAC of idx 1 ADD.xy: Ox|Oy|Sy = 0xC040)
        {vu_lo_op7(0x1Au, 0, 1, 9, 0), vu_nop()},
        // 6: FMAND vi2, vi9 (MAC of idx 2 MUL.zw: Uz|Uw|Sw|Zz|Zw = 0x0313)
        {vu_lo_op7(0x1Au, 0, 2, 9, 0), vu_nop()},
        // 7: FCGET vi3 (CLIP of idx 3 = 0x010)
        {vu_lo_op7(0x1Cu, 0, 3, 0, 0), vu_nop()},
        // 8: FCGET vi4 (CLIP of idx 4 = (0x010<<6)|0x010 = 0x410)
        {vu_lo_op7(0x1Cu, 0, 4, 0, 0), vu_nop()},
        // 9: FSOR vi5, 0x000 (reads full 12-bit sticky STATUS!) [E-bit]
        {vu_lo_imm12(0x17u, 5, 0x000u), vu_nop(VU_E_BIT)},
        {vu_lo_nop(), vu_nop()},
    };
    load_vu_prog(e_i, eprog);
    load_vu_prog(e_j, eprog);

    CHECK(interp.run_micro(e_i, 0u) == jit.run_micro(e_j, 0u));
    CHECK(compare_vu_states(e_i, e_j, true));
    CHECK(e_j.vf[10].u[0] == 0x7F7FFFFFu && e_j.vf[10].u[1] == 0xFF7FFFFFu);
    CHECK(e_j.vf[11].u[2] == 0x00000000u && e_j.vf[11].u[3] == 0x80000000u);
    CHECK(e_j.vi[1] == 0x0040u); // Under IEEE-754 RZ, +-FMAX + +-FMAX saturates cleanly to +-FMAX (Sy=0x40)!
    CHECK(e_j.vi[2] == 0x0313u); // Subnormal underflow on z,w -> Uz|Uw|Sw|Zz|Zw = 0x0313!
    CHECK(e_j.vi[3] == 0x010u);
    CHECK(e_j.vi[4] == 0x410u);
    CHECK((e_j.vi[5] & 0x01C0u) == 0x01C0u); // Sticky FMAC bits ZS|SS|US set!

    // 3. Fast stack stp_q/ldp_q XGKICK spill test: preserve ALL 24 mapped VF regs + ACC + VF0/FMAX across XGKICK!
    VuState x_i{}, x_j{};
    interp.reset(x_i, true);
    interp.reset(x_j, true);
    Machine xm{};
    MockGsSink xgs;
    Gif xgif(xm);
    xm.gs_sink = &xgs;
    xm.gif     = &xgif;
    x_i.gif_ptr = &xgif;
    x_j.gif_ptr = &xgif;

    auto init_xg = [](VuState& s) {
        for (int r = 1; r <= 24; ++r) {
            s.vf[r] = vec4(float(r), float(r * 2), float(-r), float(r) * 0.25f);
        }
        s.acc = vec4(100.0f, 200.0f, 300.0f, 400.0f);
        // Put a valid 1-qword A+D EOP GIFtag at data_mem qw 0
        uint64_t tag_lo = 1ULL | (1ULL << 15) | (1ULL << 60);
        uint64_t tag_hi = 0xEULL;
        uint64_t ad_lo  = 0x123456789ABCDEF0ULL;
        uint64_t ad_hi  = GsReg::TEXFLUSH;
        std::memcpy(s.data_mem +  0, &tag_lo, 8);
        std::memcpy(s.data_mem +  8, &tag_hi, 8);
        std::memcpy(s.data_mem + 16, &ad_lo,  8);
        std::memcpy(s.data_mem + 24, &ad_hi,  8);
    };
    init_xg(x_i);
    init_xg(x_j);

    std::vector<VuPair> xprog;
    // Touch all 24 VF regs before XGKICK so all 24 map to v0..v23
    for (uint32_t r = 1; r <= 24; ++r) {
        xprog.push_back({vu_lo_nop(), vu_up(0xF, 0, r, r, 0x28u)}); // ADD vf[r], vf[r], vf0
    }
    // Fire XGKICK 0 (vi0=0) -> triggers stack stp_q/ldp_q spill!
    xprog.push_back({vu_lo_sp2(0, 0, 0, 0x6Cu), vu_nop()});
    // Use ACC + ALL 24 VF regs AFTER XGKICK!
    xprog.push_back({vu_lo_nop(), vu_up(0xF, 1, 24, 25, 0x2Cu)}); // MADD/SUB using vf24, vf1
    for (uint32_t r = 1; r <= 23; ++r) {
        xprog.push_back({vu_lo_nop(), vu_up_sp2(0xF, r + 1, r, 0x28u)}); // ADDA ACC, vf[r], vf[r+1]
    }
    xprog.push_back({vu_lo_nop(), vu_up(0xF, 0, 24, 26, 0x08u, VU_E_BIT)}); // MADDx vf26, vf24, vf0x (reads ACC!)
    xprog.push_back({vu_lo_nop(), vu_nop()});

    load_vu_prog(x_i, xprog);
    load_vu_prog(x_j, xprog);

    xgs.clear();
    const uint32_t cxi = interp.run_micro(x_i, 0u);
    const size_t   rxi = xgs.regs.size();
    xgs.clear();
    const uint32_t cxj = jit.run_micro(x_j, 0u);
    const size_t   rxj = xgs.regs.size();
    CHECK(cxi == cxj);
    CHECK(rxi == 1u && rxj == 1u);
    CHECK(compare_vu_states(x_i, x_j, false));
}

// ============================================================================
// TEST 20: Wave 2 — Dmac::has_active_channel(), Vif Cached UnpackMaskTables &
//          POD VifStallBuf Growth, Pure-GPR xgkick_mtgs_fast (Wrap/A+D/STLR+LDARB
//          Wake/LDAR Refresh/Cold Bails), and Inline Packed-4-Lane NEON CLIPw.xyz
// ============================================================================

void test_wave2_dmac_active_vif_cache_xgkick_mtgs_fast_and_inline_clip() {
    // 1. Dmac::has_active_channel(): ignore idle armed SIF0, detect active SIF0/GIF/VIF1!
    {
        Machine m{};
        Memory mem;
        CHECK(mem.init());
        MockGsSink gs;
        Gif gif(m);
        Dmac dmac(m);
        m.mem     = &mem;
        m.gs_sink = &gs;
        m.gif     = &gif;
        m.dmac    = &dmac;
        mem.attach(&m);

        struct MockSifIop : public IopSif {
            std::deque<uint8_t> bytes;
            explicit MockSifIop(Machine& mm) : IopSif(mm) {}
            void push(const void* p, size_t n) {
                const auto* b = static_cast<const uint8_t*>(p);
                bytes.insert(bytes.end(), b, b + n);
            }
            bool has_sif0_data() const override { return !bytes.empty(); }
            size_t pull_sif0_dma(uint8_t* dst, size_t max_bytes) override {
                const size_t n = std::min(max_bytes, bytes.size()) & ~size_t(15u);
                for (size_t i = 0; i < n; ++i) {
                    dst[i] = bytes.front();
                    bytes.pop_front();
                }
                return n;
            }
        };
        MockSifIop iop(m);
        m.iop = &iop;

        CHECK(!dmac.has_active_channel());

        // Arm SIF0 (CH5) with empty IOP (standard PS2 kernel state during VBlank spin-wait!)
        dmac.write_reg(0x1000C020u, 0u);                  // D5_QWC = 0
        dmac.write_reg(0x1000C000u, (1u << 2) | (1u << 8)); // MOD=1, STR=1
        CHECK(dmac.is_channel_active(DmaChannelId::SIF0));
        CHECK(!dmac.has_active_channel()); // MUST be false so VBlank fast-forward is NOT blocked!

        // Push partial SIF0 packet (1 tag qword + 1 of 2 payload qwords) -> mid-payload stall!
        uint8_t pkt[32]{};
        const uint32_t tag_lo = (7u << 28) | 2u; // END, QWC=2
        const uint32_t dst_a  = 0x00050000u;
        std::memcpy(pkt + 0, &tag_lo, 4);
        std::memcpy(pkt + 4, &dst_a,  4);
        iop.push(pkt, 32);
        CHECK(dmac.has_active_channel()); // IOP has queued data for armed SIF0 -> true!
        dmac.kick_sif0();
        CHECK(dmac.is_channel_active(DmaChannelId::SIF0));
        CHECK(dmac.channel(DmaChannelId::SIF0).qwc == 1u);
        CHECK(dmac.has_active_channel()); // Mid-payload qwc > 0 -> true even with empty IOP!

        uint8_t rem[16]{};
        iop.push(rem, 16);
        dmac.kick_sif0();
        CHECK(!dmac.is_channel_active(DmaChannelId::SIF0));
        CHECK(!dmac.has_active_channel());

        // Mask GIF PATH3 and kick CH2 -> stalled active GIF channel must report true!
        gif.set_path3_mask(true);
        const uint64_t g_lo = 1ULL | (1ULL << 15) | (1ULL << 60);
        const uint64_t g_hi = 0xEULL;
        const uint64_t a_lo = 0xCAFEBABEULL;
        const uint64_t a_hi = GsReg::TEXFLUSH;
        std::memcpy(mem.ram() + 0x60000u,      &g_lo, 8);
        std::memcpy(mem.ram() + 0x60008u,      &g_hi, 8);
        std::memcpy(mem.ram() + 0x60010u,      &a_lo, 8);
        std::memcpy(mem.ram() + 0x60018u,      &a_hi, 8);
        dmac.write_reg(0x1000A010u, 0x60000u);
        dmac.write_reg(0x1000A020u, 2u);
        dmac.write_reg(0x1000A000u, 1u | (1u << 8)); // DIR=1, Normal, STR=1
        CHECK(dmac.has_active_channel());
        gif.set_path3_mask(false); // Unmask triggers CH2 drain
        CHECK(!dmac.has_active_channel());
        CHECK(gs.regs.size() == 1u && gs.regs[0].val == 0xCAFEBABEULL);
    }

    // 2. Vif cached UnpackMaskTables invalidation (STROW / STCOL / STMOD=2 / STMASK) + POD VifStallBuf realloc!
    {
        std::vector<uint32_t> s;
        s.push_back((0x01u << 24) | (1u << 8) | 1u); // STCYCL CL=1, WL=1
        s.push_back(0x20u << 24);
        // STMASK: x=data(0), y=ROW(1), z=COL[0](2), w=ROW(1) -> (1<<6)|(2<<4)|(1<<2)|0 = 0x64
        s.push_back(0x64646464u);
        s.push_back((0x05u << 24) | 1u); // STMOD=1 (offset)
        s.push_back(0x30u << 24); s.push_back(10u); s.push_back(20u); s.push_back(30u); s.push_back(40u);
        s.push_back(0x31u << 24); s.push_back(0x111u); s.push_back(0x222u); s.push_back(0x333u); s.push_back(0x444u);
        // UNPACK #1 (qw 0): x=5+10=15, y=20, z=0x111, w=40
        s.push_back((0x7Cu << 24) | (1u << 16) | 0u);
        s.push_back(5u); s.push_back(99u); s.push_back(99u); s.push_back(99u);
        // Change ONLY STROW (same STMASK/WL/STMOD!) -> must invalidate mask table cache!
        s.push_back(0x30u << 24); s.push_back(100u); s.push_back(200u); s.push_back(300u); s.push_back(400u);
        // UNPACK #2 (qw 1): x=5+100=105, y=200, z=0x111, w=400
        s.push_back((0x7Cu << 24) | (1u << 16) | 1u);
        s.push_back(5u); s.push_back(99u); s.push_back(99u); s.push_back(99u);
        // Change ONLY STCOL -> must invalidate mask table cache!
        s.push_back(0x31u << 24); s.push_back(0x999u); s.push_back(0x888u); s.push_back(0x777u); s.push_back(0x666u);
        // UNPACK #3 (qw 2): x=5+100=105, y=200, z=0x999, w=400
        s.push_back((0x7Cu << 24) | (1u << 16) | 2u);
        s.push_back(5u); s.push_back(99u); s.push_back(99u); s.push_back(99u);
        // STMOD=2 (difference): mutates ROW[0] from 100 -> 150! Then back to STMOD=1 without STROW!
        s.push_back((0x05u << 24) | 2u);
        s.push_back((0x7Cu << 24) | (1u << 16) | 3u);
        s.push_back(50u); s.push_back(99u); s.push_back(99u); s.push_back(99u);
        s.push_back((0x05u << 24) | 1u);
        s.push_back((0x7Cu << 24) | (1u << 16) | 4u); // Must see mutated ROW[0]=150 -> x=7+150=157!
        s.push_back(7u); s.push_back(99u); s.push_back(99u); s.push_back(99u);

        // Stall with I-bit MARK followed by 400 words (> 256-word POD stall cap to exercise realloc!)
        s.push_back(0x8700ABCDu);
        s.push_back((0x05u << 24) | 0u); // STMOD=0
        s.push_back((0x6Cu << 24) | (100u << 16) | 10u); // 100 qwords = 400 words V4-32
        for (uint32_t i = 0; i < 400u; ++i) s.push_back(0xA0000000u + i);

        // Compare bulk vs 1-word chunking bit-for-bit!
        std::vector<uint8_t> bulk_dmem, scalar_dmem;
        for (int pass = 0; pass < 2; ++pass) {
            Machine m{};
            VuInterp interp;
            VuState vu1{};
            interp.reset(vu1, true);
            Vif vif1(1, m);
            m.vu1_state = &vu1;
            m.vu_interp = &interp;
            m.vif1      = &vif1;
            if (pass == 0) {
                vif1.write_fifo(s.data(), s.size());
            } else {
                for (uint32_t w : s) vif1.write_fifo(&w, 1u);
            }
            CHECK((vif1.read_reg(0x00u) & (1u << 11)) != 0u);
            vif1.write_reg(0x10u, 8u); // FBRST.STC resume
            CHECK((vif1.read_reg(0x00u) & (1u << 11)) == 0u);

            auto qw = [&](uint32_t idx) -> Vec4f {
                Vec4f v{};
                std::memcpy(&v, vu1.data_mem + idx * 16u, 16);
                return v;
            };
            CHECK(qw(0).u[0] == 15u  && qw(0).u[1] == 20u  && qw(0).u[2] == 0x111u && qw(0).u[3] == 40u);
            CHECK(qw(1).u[0] == 105u && qw(1).u[1] == 200u && qw(1).u[2] == 0x111u && qw(1).u[3] == 400u);
            CHECK(qw(2).u[0] == 105u && qw(2).u[1] == 200u && qw(2).u[2] == 0x999u && qw(2).u[3] == 400u);
            CHECK(qw(3).u[0] == 150u && qw(3).u[1] == 200u && qw(3).u[2] == 0x999u && qw(3).u[3] == 400u);
            CHECK(qw(4).u[0] == 157u && qw(4).u[1] == 200u && qw(4).u[2] == 0x999u && qw(4).u[3] == 400u);
            CHECK(qw(10).u[0] == 0xA0000000u && qw(109).u[3] == 0xA0000000u + 399u);

            if (pass == 0) bulk_dmem.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
            else           scalar_dmem.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
        }
        CHECK(bulk_dmem == scalar_dmem);
    }

    // 3. Pure-GPR xgkick_mtgs_fast + Inline Packed-4-Lane NEON CLIPw.xyz!
    {
        VuInterp interp;
        VuJitArm64 jit;
        CHECK(jit.init());
        jit.attach_interp(&interp);

        constexpr size_t kTestRingSize = 8192u;
        alignas(64) std::vector<uint8_t> ring_buf(kTestRingSize, 0xCCu);
        uint64_t local_wpos = 0u;
        uint64_t cached_rpos = 0u;
        size_t   unflushed = 0u;
        std::atomic<uint64_t> rpos_atomic{0u};
        std::atomic<uint64_t> wpos_atomic{0u};
        std::atomic<bool>     sleeping_atomic{false};

        struct WakeTracker {
            uint32_t calls = 0;
            void*    last_ctx = nullptr;
        } wake_tracker{};
        auto wake_trampoline = [](void* ctx) {
            auto* wt = static_cast<WakeTracker*>(ctx);
            wt->calls++;
            wt->last_ctx = ctx;
        };

        VuMtgsRingView rv{};
        rv.ring            = ring_buf.data();
        rv.ring_size       = kTestRingSize;
        rv.ring_mask       = kTestRingSize - 1u;
        rv.local_wpos      = &local_wpos;
        rv.cached_rpos     = &cached_rpos;
        rv.unflushed_bytes = &unflushed;
        rv.rpos_atomic     = &rpos_atomic;
        rv.wpos_atomic     = &wpos_atomic;
        rv.sleeping_atomic = &sleeping_atomic;
        rv.flush_threshold = 512u;
        rv.wake_fn         = wake_trampoline;
        rv.wake_ctx        = &wake_tracker;
        rv.op_path1        = 1u;

        // Custom Gif subclass counting cold fallback kicks
        struct CountingGif final : public Gif {
            uint32_t cold_kicks = 0;
            uint32_t last_start = 0;
            explicit CountingGif(Machine& mm) : Gif(mm) {}
            void kick_path1(const uint8_t* vu1_data, uint32_t start_qword) override {
                cold_kicks++;
                last_start = start_qword & 0x3FFu;
                Gif::kick_path1(vu1_data, start_qword);
            }
        };

        auto write_q64 = [](VuState& s, uint32_t qw, uint64_t lo, uint64_t hi) {
            uint8_t* p = s.data_mem + (qw & 0x3FFu) * 16u;
            std::memcpy(p + 0, &lo, 8);
            std::memcpy(p + 8, &hi, 8);
        };

        // 3A. COD3 2-tag packet (single-reg A+D TEX0/ALPHA + 3-reg 0x412 vertex strip) straddling VU1 wrap (qw 1021->6)
        //     + all 24 mapped VF regs + ACC + uncached vf27 != vf28 inline packed-4-lane CLIPw.xyz!
        Machine mi{}, mj{};
        MockGsSink gsi, gsj_cold, gsj_ring;
        CountingGif gifi(mi), gifj(mj);
        Gif gif_ring_verify(mj);
        mi.gs_sink = &gsi;      mi.gif = &gifi;
        mj.gs_sink = &gsj_cold; mj.gif = &gifj;

        VuState si{}, sj{};
        interp.reset(si, true);
        interp.reset(sj, true);
        si.gif_ptr = &gifi;
        sj.gif_ptr = &gifj;
        sj.mtgs_ring = &rv;

        auto setup_3a = [&](VuState& s) {
            for (int r = 1; r <= 24; ++r) {
                s.vf[r] = vec4(float(r), float(-r) * 0.5f, float(r) * 1.25f, 1.0f);
            }
            // Uncached registers vf27 & vf28 (not in top 24) to test inline CLIPw.xyz with u_fs != u_ft!
            s.vf[27].u[0] = 0x7F800000u; // +Inf -> +FMAX (+x clip!)
            s.vf[27].u[1] = 0x80000003u; // neg subnormal -> -0.0 (no clip)
            s.vf[27].u[2] = 0xC0800000u; // -4.0 (-z clip against |w|=2.0!)
            s.vf[27].u[3] = 0x42C80000u; // 100.0 (ignored because ft=vf28!)
            s.vf[28] = vec4(99.0f, 99.0f, 99.0f, -2.0f); // ft.w = -2.0 -> |w| = 2.0!
            s.acc = vec4(11.0f, 22.0f, 33.0f, 44.0f);
            s.vi[2] = 1021u; // XGKICK start straddling 1024-qword wrap!

            // Tag 1 at qw 1021: A+D NLOOP=2, EOP=0 (TEX0_1 + ALPHA_1 — non-control regs!)
            write_q64(s, 1021u, 2ULL | (1ULL << 60), 0xEULL);
            write_q64(s, 1022u, 0x0102030405060708ULL, GsReg::TEX0_1);
            write_q64(s, 1023u, 0x0000000000000044ULL, GsReg::ALPHA_1);
            // Tag 2 at qw 0 (wrapped!): 3-reg 0x412 (ST, RGBAQ, XYZF2), NLOOP=2, PRE=1 (PRIM=4), EOP=1
            write_q64(s, 0u, 2ULL | (1ULL << 15) | (1ULL << 46) | (4ULL << 47) | (3ULL << 60), 0x412ULL);
            write_q64(s, 1u, 0x3F0000003E800000ULL, 0x000000003F800000ULL);
            write_q64(s, 2u, (20ULL << 32) | 10ULL, (40ULL << 32) | 30ULL);
            write_q64(s, 3u, (200ULL << 32) | 100ULL, ((0x55ULL << 4) << 32) | (0x12345ULL << 4));
            write_q64(s, 4u, 0x3F8000003F800000ULL, 0x000000003F800000ULL);
            write_q64(s, 5u, (60ULL << 32) | 50ULL, (80ULL << 32) | 70ULL);
            write_q64(s, 6u, (400ULL << 32) | 300ULL, ((0x66ULL << 4) << 32) | (0x23456ULL << 4));
        };
        setup_3a(si);
        setup_3a(sj);

        std::vector<VuPair> p3a;
        p3a.push_back({vu_lo_imm24(0x11u, 0u), vu_nop()}); // FCSET 0
        for (uint32_t r = 1; r <= 24; ++r) {
            p3a.push_back({vu_lo_nop(), vu_up(0xF, 0, r, r, 0x28u)}); // touch all 24 -> mapped v0..v23!
            p3a.push_back({vu_lo_nop(), vu_up(0xF, 0, r, r, 0x28u)});
        }
        // Uncached vf27 vs vf28 CLIPw.xyz (+x=0x01 | -z=0x20 -> 0x21!)
        p3a.push_back({vu_lo_nop(), vu_up_sp2(0xE, 28, 27, 0x1Fu)});
        // Pure-GPR XGKICK vi2 (1021) — ZERO NEON spill!
        p3a.push_back({vu_lo_sp2(0, 0, 2, 0x6Cu), vu_nop()});
        p3a.push_back({vu_lo_nop(), vu_nop()});
        p3a.push_back({vu_lo_nop(), vu_nop()});
        p3a.push_back({vu_lo_op7(0x1Cu, 0, 5, 0, 0), vu_nop()}); // FCGET vi5 (reads CLIP!)
        // Verify ALL 24 VF regs + ACC survived untouched!
        for (uint32_t r = 1; r <= 23; ++r) {
            p3a.push_back({vu_lo_nop(), vu_up_sp2(0xF, r + 1, r, 0x28u)});
        }
        p3a.push_back({vu_lo_nop(), vu_up(0xF, 0, 24, 26, 0x08u, VU_E_BIT)});
        p3a.push_back({vu_lo_nop(), vu_nop()});

        load_vu_prog(si, p3a);
        load_vu_prog(sj, p3a);

        CHECK(interp.run_micro(si, 0u) == jit.run_micro(sj, 0u));
        CHECK(compare_vu_states(si, sj, false));
        CHECK(sj.vi[5] == 0x21u);              // Inline packed-4-lane uncached CLIPw.xyz bit-exact!
        CHECK(sj.xgkick_addr == 1021u);
        CHECK(jit.stats().xgkicks == 1u);
        CHECK(gifj.cold_kicks == 0u);          // PROVES pure-GPR fastpath ran!
        CHECK(wake_tracker.calls == 0u);
        CHECK(local_wpos == 176u);             // 16B hdr + 10 qwords (160B)
        CHECK(unflushed == 176u);
        CHECK(wpos_atomic.load() == 0u);       // Below 512B flush_threshold!

        // Verify exact MtgsHeader + flattened payload matches VuInterp's GS output BIT-FOR-BIT!
        uint32_t hdr_w0 = 0, hdr_w1 = 0;
        uint64_t hdr_arg1 = 999;
        std::memcpy(&hdr_w0,   ring_buf.data() + 0, 4);
        std::memcpy(&hdr_w1,   ring_buf.data() + 4, 4);
        std::memcpy(&hdr_arg1, ring_buf.data() + 8, 8);
        CHECK(hdr_w0 == 1u && hdr_w1 == 160u && hdr_arg1 == 0ULL);

        mj.gs_sink = &gsj_ring;
        gif_ring_verify.kick_path1(ring_buf.data() + 16u, 0u);
        mj.gs_sink = &gsj_cold;
        CHECK(gsj_ring.regs.size() == gsi.regs.size() && gsi.regs.size() == 9u);
        for (size_t k = 0; k < gsi.regs.size(); ++k) {
            CHECK(gsj_ring.regs[k].reg == gsi.regs[k].reg && gsj_ring.regs[k].val == gsi.regs[k].val);
        }

        // 3B. Minimal XGKICK microprogram for testing REGLIST, IMAGE, nreg=0 (16 regs), cold bails & wake!
        VuState sk{};
        interp.reset(sk, true);
        sk.gif_ptr   = &gifj;
        sk.mtgs_ring = &rv;
        for (int r = 1; r <= 24; ++r) sk.vf[r] = vec4(float(r), float(r + 1), float(r + 2), float(r + 3));
        sk.acc = vec4(7.0f, 8.0f, 9.0f, 10.0f);
        std::vector<VuPair> pk;
        for (uint32_t r = 1; r <= 24; ++r) pk.push_back({vu_lo_nop(), vu_up(0xF, 0, r, r, 0x28u)});
        pk.push_back({vu_lo_sp2(0, 0, 2, 0x6Cu), vu_nop(VU_E_BIT)}); // XGKICK vi2 [E-bit]
        pk.push_back({vu_lo_nop(), vu_up(0xF, 1, 24, 25, 0x28u)});   // delay slot reads vf1 & vf24!
        load_vu_prog(sk, pk);

        // 3B-i: nloop=0(EOP=0) -> REGLIST(odd: nloop=3, nreg=1 -> 2 qwords) -> IMAGE(nloop=2, EOP=1): sent=7 qwords=112B, total=128B
        sk.vi[2] = 10u;
        write_q64(sk, 10u, 0ULL, 0ULL);                                              // nloop=0, EOP=0
        write_q64(sk, 11u, 3ULL | (1ULL << 58) | (1ULL << 60), 0x1ULL);              // REGLIST, nloop=3, nreg=1 -> 2 qw
        write_q64(sk, 12u, 0xAAULL, 0xBBULL);
        write_q64(sk, 13u, 0xCCULL, 0xDDULL);
        write_q64(sk, 14u, 2ULL | (1ULL << 15) | (2ULL << 58), 0ULL);                // IMAGE, nloop=2, EOP=1 -> 2 qw
        write_q64(sk, 15u, 1ULL, 2ULL);
        write_q64(sk, 16u, 3ULL, 4ULL);
        const uint64_t prev_wpos_3b = local_wpos;
        const uint64_t prev_xg_3b   = jit.stats().xgkicks;
        jit.run_micro(sk, 0u);
        CHECK(gifj.cold_kicks == 0u);
        CHECK(jit.stats().xgkicks == prev_xg_3b + 1u);
        CHECK(local_wpos == prev_wpos_3b + 128u); // 16 + 7*16 = 128B!

        // 3B-ii: nreg==0 (16 regs), non-A+D PACKED (nloop=1 -> 16 data qw, sent=17 qw = 272B, total=288B) -> crosses 512B threshold!
        //        unflushed was 176 + 128 = 304; 304 + 288 = 592 >= 512 -> STLR publishes wpos_atomic! sleeping==false -> wake_calls==0!
        sk.vi[2] = 40u;
        write_q64(sk, 40u, 1ULL | (1ULL << 15) | (0ULL << 60), 0x5555555555555555ULL); // nreg=0 (16 regs), none==0xE!
        jit.run_micro(sk, 0u);
        CHECK(gifj.cold_kicks == 0u);
        CHECK(unflushed == 0u);
        CHECK(wpos_atomic.load() == local_wpos && local_wpos == 592u);
        CHECK(wake_tracker.calls == 0u);

        // 3C: Cold bails — MUST NOT advance local_wpos, MUST call gifj.cold_kicks, MUST increment stats_.xgkicks by 1!
        auto check_cold_bail = [&](uint32_t start_qw) {
            sk.vi[2] = static_cast<uint16_t>(start_qw);
            const uint64_t wp0 = local_wpos;
            const uint32_t ck0 = gifj.cold_kicks;
            const uint64_t xg0 = jit.stats().xgkicks;
            jit.run_micro(sk, 0u);
            CHECK(local_wpos == wp0);
            CHECK(gifj.cold_kicks == ck0 + 1u);
            CHECK(jit.stats().xgkicks == xg0 + 1u);
        };

        // 3C-i: A+D SIGNAL (0x60) at wrapped qw 0 (start = 1023)
        write_q64(sk, 1023u, 1ULL | (1ULL << 15) | (1ULL << 60), 0xEULL);
        write_q64(sk, 0u,    0x1234ULL, GsReg::SIGNAL);
        check_cold_bail(1023u);
        // 3C-ii: A+D FINISH (0x61)
        write_q64(sk, 0u,    0x0ULL, GsReg::FINISH);
        check_cold_bail(1023u);
        // 3C-iii: A+D LABEL (0x62)
        write_q64(sk, 0u,    0x5678ULL, GsReg::LABEL);
        check_cold_bail(1023u);
        // 3C-iv: Multi-reg PACKED containing 0xE in top nibble (nreg=0 -> 16 regs, nibble 15 == 0xE!)
        write_q64(sk, 100u,  1ULL | (1ULL << 15) | (0ULL << 60), 0xE000000000000000ULL);
        check_cold_bail(100u);
        // 3C-v: Packet > 1024 qwords (nloop = 1024, nreg = 1 -> sent = 1025 > 1024!)
        write_q64(sk, 120u,  1024ULL | (1ULL << 15) | (1ULL << 60), 0x1ULL);
        check_cold_bail(120u);

        // 3C-vi: Custom xgkick_cb != nullptr -> must bail cold even with valid mtgs_ring!
        uint32_t cb_calls = 0;
        write_q64(sk, 200u, 1ULL | (1ULL << 15) | (1ULL << 60), 0xEULL);
        write_q64(sk, 201u, 0x0ULL, GsReg::TEXFLUSH);
        sk.xgkick_user = &cb_calls;
        sk.xgkick_cb   = [](VuState*, uint32_t, void* u) { (*static_cast<uint32_t*>(u))++; };
        sk.vi[2] = 200u;
        {
            const uint64_t wp0 = local_wpos;
            jit.run_micro(sk, 0u);
            CHECK(cb_calls == 1u && local_wpos == wp0);
        }
        sk.xgkick_cb   = nullptr;
        sk.xgkick_user = nullptr;

        // 3D: LDAR(rpos_atomic) refresh success vs ring-full bail vs ring-end wrap bail!
        // Put 2-qword valid packet at qw 200 (total = 16 + 32 = 48B)
        sk.vi[2] = 200u;
        // (a) Stale cached_rpos=0, local_wpos=8128 (used+48=8176 <= 8192? Make local_wpos=8160? No: 8160+48=8208>8192 wrap!
        //     Use local_wpos=8192 + 400 = 8592 (offset=400, offset+48=448<=8192), cached_rpos=448 (used=8144, +48=8192) -> set cached_rpos=400 (used=8192, +48=8240 > 8192!)
        //     and rpos_atomic=4096 -> LDAR refreshes cached_rpos to 4096 and SUCCEEDS!
        local_wpos  = 8592u;
        cached_rpos = 400u;
        rpos_atomic.store(4096u);
        unflushed   = 0u;
        {
            const uint32_t ck0 = gifj.cold_kicks;
            jit.run_micro(sk, 0u);
            CHECK(gifj.cold_kicks == ck0);        // Fastpath SUCCEEDED after LDAR refresh!
            CHECK(cached_rpos == 4096u);
            CHECK(local_wpos == 8592u + 48u);
        }
        // (b) Ring genuinely full (rpos_atomic == 400, local_wpos == 8592 -> used = 8192) -> MUST bail cold!
        local_wpos  = 8592u;
        cached_rpos = 400u;
        rpos_atomic.store(400u);
        check_cold_bail(200u);
        // (c) Ring end wrap (offset = 8160, total = 48 -> 8208 > 8192) -> MUST bail cold!
        local_wpos  = 8160u;
        cached_rpos = 8160u;
        rpos_atomic.store(8160u);
        check_cold_bail(200u);

        // 3E: Threshold publish with sleeping_atomic == true -> STLR publishes + cold wake_fn(wake_ctx) ONCE,
        //     ZERO duplicate packet (cold_kicks unchanged!), and ALL 24 mapped VF regs + ACC preserved!
        local_wpos  = 1024u;
        cached_rpos = 1024u;
        rpos_atomic.store(1024u);
        wpos_atomic.store(1024u);
        unflushed   = 480u; // 480 + 48 = 528 >= 512 -> triggers publish + cold wake (w0 == 2)!
        sleeping_atomic.store(true);
        wake_tracker = WakeTracker{};
        sk.vi[2] = 200u;
        // Compare state against VuInterp on the exact same program!
        VuState sk_ref = sk;
        sk_ref.mtgs_ring = nullptr;
        sk_ref.gif_ptr   = &gifi;
        {
            const uint32_t ck0 = gifj.cold_kicks;
            const uint64_t xg0 = jit.stats().xgkicks;
            const uint32_t cyc_i = interp.run_micro(sk_ref, 0u);
            const uint32_t cyc_j = jit.run_micro(sk, 0u);
            CHECK(cyc_i == cyc_j);
            CHECK(compare_vu_states(sk_ref, sk, false)); // ALL 24 VF regs + ACC survived cold_wake!
            CHECK(unflushed == 0u);
            CHECK(local_wpos == 1024u + 48u);
            CHECK(wpos_atomic.load() == 1024u + 48u);    // Published via STLR!
            CHECK(wake_tracker.calls == 1u && wake_tracker.last_ctx == &wake_tracker);
            CHECK(gifj.cold_kicks == ck0);               // ZERO duplicate packet!
            CHECK(jit.stats().xgkicks == xg0 + 1u);
        }
    }
}

// ============================================================================
// TEST 21: Wave 3 — Top-6 VI[1..15] GPR Cache (w3..w8), FPCR Elision + ScopedVuFpcr
//          + Inline MSCAL/MSCNT, 0-ADDV fmac_sticky + flush_sticky + FSSET,
//          4x Unrolled 64B xgkick_mtgs_fast Copy, & Exhaustive 256-Mask VIF LUT
// ============================================================================

void test_wave3_vi_cache_fpcr_elision_sticky_fastpath_64b_xgkick_and_vif_lut() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    // 1. A1 + A3: Top-6 VI[1..15] caching (w3..w8) across LQI/SQI/LQD/SQD/branches/EFU/XGKICK + 4x 64B wrap copy!
    {
        constexpr size_t kRingSz = 16384u;
        alignas(64) std::vector<uint8_t> ring_buf(kRingSz, 0u);
        uint64_t local_wpos = 0, cached_rpos = 0;
        size_t unflushed = 0;
        std::atomic<uint64_t> rpos_at{0}, wpos_at{0};
        std::atomic<bool> sleep_at{false};
        uint32_t wakes = 0;
        VuMtgsRingView rv{};
        rv.ring = ring_buf.data(); rv.ring_size = kRingSz; rv.ring_mask = kRingSz - 1u;
        rv.local_wpos = &local_wpos; rv.cached_rpos = &cached_rpos; rv.unflushed_bytes = &unflushed;
        rv.rpos_atomic = &rpos_at; rv.wpos_atomic = &wpos_at; rv.sleeping_atomic = &sleep_at;
        rv.flush_threshold = 4096u;
        rv.wake_fn = [](void* u) { (*static_cast<uint32_t*>(u))++; };
        rv.wake_ctx = &wakes;
        rv.op_path1 = 1u;

        Machine mi{}, mj{};
        MockGsSink gsi, gsj;
        Gif gifi(mi), gifj(mj);
        mi.gs_sink = &gsi; mi.gif = &gifi;
        mj.gs_sink = &gsj; mj.gif = &gifj;

        VuState si{}, sj{};
        interp.reset(si, true);
        interp.reset(sj, true);
        si.gif_ptr = &gifi;
        sj.gif_ptr = &gifj;
        sj.mtgs_ring = &rv;

        auto setup_vi_test = [](VuState& s) {
            // Seed 10 VI regs (top 6 cached in w3..w8, bottom 4 uncached!)
            s.vi[1] = 100u;  // LQI src ptr (heavily used)
            s.vi[2] = 200u;  // SQI dst ptr (heavily used)
            s.vi[3] = 6u;    // loop counter (heavily used)
            s.vi[4] = 1019u; // XGKICK start straddling 1024 wrap (first_qwc=5, rem_qwc=6 -> BOTH 64B loop + 16B tail!)
            s.vi[5] = 0x1234u;
            s.vi[6] = 0x00FFu;
            s.vi[7] = 50u;   // LQD/SQD ptr
            s.vi[8] = 3u;
            s.vi[9] = 7u;
            s.vi[10] = 9u;
            for (uint32_t k = 0; k < 8u; ++k) {
                Vec4f v = vec4(float(k + 1), float(k) * -2.0f, float(k) * 0.5f, 1.0f);
                std::memcpy(s.data_mem + (100u + k) * 16u, &v, 16);
                std::memcpy(s.data_mem + (44u + k) * 16u, &v, 16);
            }
            // Put an 11-qword EOP packet at qw 1019..1023 -> 0..5 (first_qwc=5, rem_qwc=6!)
            // Tag: IMAGE FLG=2, NLOOP=10, EOP=1 -> sent = 11 qwords = 176B!
            uint64_t tag_lo = 10ULL | (1ULL << 15) | (2ULL << 58);
            uint64_t tag_hi = 0ULL;
            std::memcpy(s.data_mem + 1019u * 16u + 0, &tag_lo, 8);
            std::memcpy(s.data_mem + 1019u * 16u + 8, &tag_hi, 8);
            for (uint32_t k = 0; k < 10u; ++k) {
                const uint32_t qw = (1020u + k) & 0x3FFu;
                const uint64_t lo = 0xA000000000000000ULL | k;
                const uint64_t hi = 0xB000000000000000ULL | (k * 17u);
                std::memcpy(s.data_mem + qw * 16u + 0, &lo, 8);
                std::memcpy(s.data_mem + qw * 16u + 8, &hi, 8);
            }
            s.vf[1] = vec4(16.0f, 25.0f, 36.0f, 49.0f);
        };
        setup_vi_test(si);
        setup_vi_test(sj);

        std::vector<VuPair> prog = {
            // 0: loop: LQI vf2, (vi1++)
            {vu_lo_sp2(0xF, 2, 1, 0x34u), vu_nop()},
            // 1: SQI vf2, (vi2++) ; ADD vf2, vf2, vf1
            {vu_lo_sp2(0xF, 2, 2, 0x35u), vu_up(0xF, 1, 2, 2, 0x28u)},
            // 2: IADDI vi3, vi3, -1
            {vu_lo_sp1(3, 3, 0x1Fu, 0x32u), vu_nop()},
            // 3: IAND vi5, vi5, vi6
            {vu_lo_sp1(6, 5, 5, 0x34u), vu_nop()},
            // 4: IOR vi5, vi5, vi8
            {vu_lo_sp1(8, 5, 5, 0x35u), vu_nop()},
            // 5: IADDIU vi6, vi6, 17
            {vu_lo_imm15(0x08u, 6, 6, 17u), vu_nop()},
            // 6: IBGTZ vi3, -7 (back to 0)
            {vu_lo_op7(0x2Du, 0, 0, 3, -7), vu_nop()},
            // 7: delay slot: ISUBIU vi6, vi6, 1
            {vu_lo_imm15(0x09u, 6, 6, 1u), vu_nop()},
            // 8: XGKICK vi4 (pure-GPR 4x 64B wrap copy: first_qwc=5, rem_qwc=6! MUST preserve w3..w8!)
            {vu_lo_sp2(0, 0, 4, 0x6Cu), vu_nop()},
            // 9: ESQRT P, vf1.x (EFU C-call! MUST spill/reload cached VIs w3..w8!)
            {vu_lo_sp2(0, 0, 1, 0x79u), vu_nop()},
            // 10: WAITP ; LQD vf3, (--vi7)
            {vu_lo_sp2(0xF, 3, 7, 0x36u), vu_nop()},
            // 11: MFIR vf4.x, vi5 ; SQD vf3, (--vi7) -> separate cycles
            {vu_lo_sp2(0x8, 4, 5, 0x3Du), vu_nop()},
            // 12: IADD vi9, vi1, vi2
            {vu_lo_sp1(2, 1, 9, 0x30u), vu_nop()},
            // 13: ISUB vi10, vi2, vi1 [E-bit]
            {vu_lo_sp1(1, 2, 10, 0x31u), vu_nop(VU_E_BIT)},
            // 14: delay slot: XGKICK vi4 (second kick -> crosses or tests repeat!)
            {vu_lo_sp2(0, 0, 4, 0x6Cu), vu_nop()},
        };
        load_vu_prog(si, prog);
        load_vu_prog(sj, prog);

        CHECK(interp.run_micro(si, 0u) == jit.run_micro(sj, 0u));
        CHECK(compare_vu_states(si, sj, false));
        CHECK(sj.vi[1] == 106u && sj.vi[2] == 206u && sj.vi[3] == 0u && sj.vi[4] == 1019u);
        CHECK(sj.vi[9] == 312u && sj.vi[10] == 100u && sj.vi[7] == 49u);
        CHECK(local_wpos == 2u * (16u + 11u * 16u)); // 2 kicks x 192B = 384B!

        // Verify EVERY SINGLE BYTE of the 11-qword 4x 64B wrapped copy in ring_buf!
        for (uint32_t k = 0; k < 11u; ++k) {
            const uint32_t qw = (1019u + k) & 0x3FFu;
            CHECK(std::memcmp(ring_buf.data() + 16u + k * 16u, sj.data_mem + qw * 16u, 16) == 0);
        }

        // Also test every tail length sent = 1, 3, 4, 5, 7, 8, 9, 16, 17 linear!
        for (uint32_t nloop : {0u, 2u, 3u, 4u, 6u, 7u, 8u, 15u, 16u}) {
            const uint32_t sent = 1u + nloop;
            const uint32_t start_qw = 300u;
            uint64_t tlo = static_cast<uint64_t>(nloop) | (1ULL << 15) | (2ULL << 58);
            uint64_t thi = 0xDEADBEEFCAFEBABEULL;
            std::memcpy(sj.data_mem + start_qw * 16u + 0, &tlo, 8);
            std::memcpy(sj.data_mem + start_qw * 16u + 8, &thi, 8);
            for (uint32_t k = 1; k < sent; ++k) {
                uint64_t a = 0x10000000ULL * sent + k;
                uint64_t b = ~a;
                std::memcpy(sj.data_mem + (start_qw + k) * 16u + 0, &a, 8);
                std::memcpy(sj.data_mem + (start_qw + k) * 16u + 8, &b, 8);
            }
            local_wpos = 0; cached_rpos = 0; unflushed = 0;
            sj.vi[4] = static_cast<uint16_t>(start_qw);
            sj.vi[3] = 1u;
            jit.run_micro(sj, 0u);
            CHECK(local_wpos == 2u * (16u + sent * 16u));
            CHECK(std::memcmp(ring_buf.data() + 16u, sj.data_mem + start_qw * 16u, sent * 16u) == 0);
        }
    }

    // 2. A3: 0-ADDV fmac_sticky + flush_sticky + exact 3-vs-4 cycle latency + FSSET + dual-issue FMAC+FSSET!
    {
        VuState si{}, sj{};
        interp.reset(si, true);
        interp.reset(sj, true);
        auto init_st = [](VuState& s) {
            s.vf[1] = vec4(1.0f, -1.0f, 0.0f, 2.0f);
            s.vf[2] = vec4(1.0f, -1.0f, 0.0f, 2.0f);
            s.vf[3].u[0] = 0x00800000u; // min normal
            s.vf[3].u[1] = 0x3F000000u; // 0.5
            s.vf[3].u[2] = 0x7F7FFFFFu; // +FMAX
            s.vf[3].u[3] = 0x40000000u; // 2.0
            s.vf[4] = vec4(0.5f, 0.5f, 2.0f, 2.0f);
            s.vf[5] = vec4(5.0f, 6.0f, 7.0f, 8.0f);
        };
        init_st(si);
        init_st(sj);

        std::vector<VuPair> st_prog = {
            // 0: FSSET 0 (clear all sticky!)
            {vu_lo_imm12(0x15u, 0, 0x000u), vu_nop()},
            // 1: Distant FMAC #1 (pc_mac_live==0 -> fmac_sticky!): MUL.x vf10, vf3, vf4 (min_norm * 0.5 -> subnormal U+Z!)
            {vu_lo_nop(), vu_up(0x8u, 4, 3, 10, 0x2Au)},
            // 2: Distant FMAC #2 (pc_mac_live==0 -> fmac_sticky!): MUL.z vf11, vf3, vf4 (+FMAX * 2.0 -> +Inf -> O!)
            {vu_lo_nop(), vu_up(0x2u, 4, 3, 11, 0x2Au)},
            // 3: Live FMAC #3 (4 cycles before FSOR at 7): SUB.y vf12, vf1, vf5 (-1 - 6 = -7 -> S!)
            {vu_lo_nop(), vu_up(0x4u, 5, 1, 12, 0x2Cu)},
            // 4: NOP
            {vu_lo_nop(), vu_nop()},
            // 5: NOP
            {vu_lo_nop(), vu_nop()},
            // 6: NOP
            {vu_lo_nop(), vu_nop()},
            // 7: FSOR vi1, 0 -> MUST see ZS|SS|US|OS (0x3C0) from fmac_sticky(1,2) + fmac_flags(3) AND S(0x02) from (3)!
            {vu_lo_imm12(0x17u, 1, 0x000u), vu_nop()},
            // 8: Dual-issue FMAC (sets S+Z) + FSSET 0 -> FSSET MUST clear deferred sticky AND status_pipe!
            {vu_lo_imm12(0x15u, 0, 0x000u), vu_up(0xFu, 1, 1, 13, 0x2Cu)},
            // 9: fmac_sticky sets S ONLY at T=9 (3 cycles before T=12, 4 cycles before T=13!)
            {vu_lo_nop(), vu_up(0x8u, 5, 1, 14, 0x2Cu)}, // 1 - 5 = -4 -> S!
            // 10: NOP
            {vu_lo_nop(), vu_nop()},
            // 11: NOP
            {vu_lo_nop(), vu_nop()},
            // 12: FSOR vi2, 0 (3 cycles after T=9 -> MUST NOT see T=9's SS yet!)
            {vu_lo_imm12(0x17u, 2, 0x000u), vu_nop()},
            // 13: FSOR vi3, 0 (4 cycles after T=9 -> MUST see T=9's SS=0x080!)
            {vu_lo_imm12(0x17u, 3, 0x000u), vu_nop()},
            // 14: Post-reader fmac_sticky (sets Z) before E-bit -> emit_epilogue MUST flush_sticky!
            {vu_lo_nop(), vu_up(0xFu, 1, 1, 15, 0x2Cu, VU_E_BIT)},
            // 15: delay slot NOP
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(si, st_prog);
        load_vu_prog(sj, st_prog);

        CHECK(interp.run_micro(si, 0u) == jit.run_micro(sj, 0u));
        CHECK(compare_vu_states(si, sj, false));
        CHECK(sj.vi[1] == si.vi[1] && (sj.vi[1] & 0x1C2u) == 0x1C2u); // ZS|SS|US from fmac_sticky(1) + fmac_flags(3) + current S!
        CHECK(sj.vf[11].u[2] == 0x7F7FFFFFu);                         // IEEE-754 RZ saturates +FMAX*2 -> +FMAX!
        CHECK((sj.vi[2] & 0x3C0u) == 0x000u); // 3 cycles after T=9: SS NOT visible yet!
        CHECK((sj.vi[3] & 0x3C0u) == 0x080u); // 4 cycles after T=9: SS visible!
        CHECK((sj.status & 0x0C0u) == 0x0C0u); // Epilogue flushed post-reader ZS|SS!
    }

    // 3. A2: ScopedVuFpcr in Dmac(VIF1) + Vif::write_fifo + inline MSCAL/MSCNT + uses_mac_status FZ=0 preservation!
    {
        uint64_t fpcr_before = 0, fpcr_after = 0;
#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(fpcr_before));
#endif
        Machine m{};
        Memory mem;
        CHECK(mem.init());
        VuState vu1{};
        interp.reset(vu1, true);
        MockGsSink gs;
        Gif gif(m);
        Vif vif1(1, m);
        Dmac dmac(m);

        alignas(64) std::vector<uint8_t> ring_buf(4096u, 0u);
        uint64_t lw = 0, cr = 0; size_t uf = 0;
        std::atomic<uint64_t> ra{0}, wa{0}; std::atomic<bool> sa{false};
        VuMtgsRingView rv{};
        rv.ring = ring_buf.data(); rv.ring_size = 4096u; rv.ring_mask = 4095u;
        rv.local_wpos = &lw; rv.cached_rpos = &cr; rv.unflushed_bytes = &uf;
        rv.rpos_atomic = &ra; rv.wpos_atomic = &wa; rv.sleeping_atomic = &sa;
        rv.flush_threshold = 2048u; rv.op_path1 = 1u;
        vu1.mtgs_ring = &rv;
        vu1.gif_ptr   = &gif;

        m.mem = &mem; m.vu1_state = &vu1; m.vu_interp = &interp; m.vu_jit = &jit;
        m.gs_sink = &gs; m.gif = &gif; m.vif1 = &vif1; m.dmac = &dmac;
        mem.attach(&m);

        // Load TWO VU1 programs:
        //   PC 0: !uses_mac_status (ADD + XGKICK + E-bit) — runs with 0 MSR FPCR under ScopedVuFpcr!
        //   PC 8 (byte 64): uses_mac_status (subnormal MUL -> FMAND vi1 -> E-bit) — MUST clear FZ=0 and detect U!
        std::vector<VuPair> p_both(16, {vu_lo_nop(), vu_nop()});
        p_both[0] = {vu_lo_sp2(0, 0, 0, 0x6Cu), vu_up(0xF, 1, 2, 3, 0x28u, VU_E_BIT)}; // XGKICK 0 + ADD vf3, vf2, vf1 [E]
        p_both[1] = {vu_lo_nop(), vu_nop()};
        // PC 8: MUL.x vf4, vf5, vf6 (min_norm * 0.5 -> subnormal -> U=0x0800|Z=0x0008!)
        p_both[8]  = {vu_lo_nop(), vu_up(0x8u, 6, 5, 4, 0x2Au)};
        p_both[9]  = {vu_lo_nop(), vu_nop()};
        p_both[10] = {vu_lo_nop(), vu_nop()};
        p_both[11] = {vu_lo_nop(), vu_nop()};
        p_both[12] = {vu_lo_op7(0x1Au, 0, 1, 2, 0), vu_nop(VU_E_BIT)}; // FMAND vi1, vi2
        p_both[13] = {vu_lo_nop(), vu_nop()};
        load_vu_prog(vu1, p_both);

        vu1.vf[1] = vec4(1.0f, 2.0f, 3.0f, 4.0f);
        vu1.vf[2] = vec4(10.0f, 20.0f, 30.0f, 40.0f);
        vu1.vf[5].u[0] = 0x00800000u; // min normal
        vu1.vf[6].u[0] = 0x3F000000u; // 0.5
        vu1.vi[2] = 0xFFFFu;
        uint64_t tlo = 1ULL | (1ULL << 15) | (2ULL << 58); // IMAGE nloop=1 EOP=1 at qw 0
        std::memcpy(vu1.data_mem, &tlo, 8);

        // Build a VIF1 DMA END chain at EE RAM 0x10000 calling MSCAL 0, MSCAL 0, MSCAL 8!
        std::vector<uint32_t> vif_cmds = {
            (0x14u << 24) | 0u, // MSCAL 0 (!uses_mac_status)
            (0x14u << 24) | 0u, // MSCAL 0 (2nd consecutive kick!)
            (0x14u << 24) | 8u, // MSCAL 8 (uses_mac_status -> subnormal underflow U!)
            0x00000000u,
        };
        const uint32_t dtag_lo = (7u << 28) | 1u; // END, QWC=1 (4 words)
        std::memcpy(mem.ram() + 0x10000u, &dtag_lo, 4);
        std::memset(mem.ram() + 0x10004u, 0, 12);
        std::memcpy(mem.ram() + 0x10010u, vif_cmds.data(), 16);

        dmac.write_reg(0x10009030u, 0x10000u); // D1_TADR
        dmac.write_reg(0x10009020u, 0u);       // D1_QWC
        dmac.write_reg(0x10009000u, 1u | (1u << 2) | (1u << 8)); // DIR=1, MOD=1, STR=1

#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(fpcr_after));
#endif
        CHECK(fpcr_before == fpcr_after);                 // Host FPCR 100% restored!
        CHECK(vu1.vf[3].x == 11.0f && vu1.vf[3].w == 44.0f);
        CHECK(lw == 2u * 48u);                            // Both MSCAL 0 XGKICKs hit pure-GPR MTGS ring!
        CHECK(vu1.vi[1] == 0x0808u);                      // Subnormal underflow Ux(0x0800)|Zx(0x0008) detected under ScopedVuFpcr!
    }

    // 4. A4: Exhaustive 256-entry constexpr byte-mask LUT verification (ALL m0 = 0..255 x STMOD=0/1, WL=1 & WL=2!)
    {
        for (uint32_t stmod = 0u; stmod <= 1u; ++stmod) {
            std::vector<uint32_t> stream;
            stream.push_back((0x01u << 24) | (1u << 8) | 1u); // WL=1, CL=1 (Tier-2 LUT!)
            stream.push_back((0x05u << 24) | stmod);
            for (uint32_t m = 0u; m < 256u; ++m) {
                // Change STROW & STCOL on EVERY SINGLE iteration (defeating old cache, exercising Tier-2 LUT!)
                stream.push_back(0x30u << 24);
                stream.push_back(1000u + m); stream.push_back(2000u + m);
                stream.push_back(3000u + m); stream.push_back(4000u + m);
                stream.push_back(0x31u << 24);
                stream.push_back(0xC000u + m); stream.push_back(0xD000u + m);
                stream.push_back(0xE000u + m); stream.push_back(0xF000u + m);
                stream.push_back(0x20u << 24);
                stream.push_back(m * 0x01010101u); // Uniform STMASK byte = m
                // Masked V4-32 (0x7C) writing 1 qword at qw m
                stream.push_back((0x7Cu << 24) | (1u << 16) | m);
                stream.push_back(10u + m); stream.push_back(20u + m);
                stream.push_back(30u + m); stream.push_back(40u + m);
            }
            // Also test WL=2 with m0==m1==m2==m3 and col[0]!=col[1] (must drop to Tier-3 when COL used, stay Tier-2 when not!)
            stream.push_back((0x01u << 24) | (2u << 8) | 2u);
            stream.push_back(0x31u << 24);
            stream.push_back(0x1111u); stream.push_back(0x2222u); stream.push_back(0x3333u); stream.push_back(0x4444u);
            // Mask 0x88 (mk=2 on y,w -> uses COL -> must use col[0] on cyc 0, col[1] on cyc 1!)
            stream.push_back(0x20u << 24); stream.push_back(0x88888888u);
            stream.push_back((0x7Cu << 24) | (2u << 16) | 300u);
            stream.push_back(1u); stream.push_back(2u); stream.push_back(3u); stream.push_back(4u);
            stream.push_back(5u); stream.push_back(6u); stream.push_back(7u); stream.push_back(8u);
            // Mask 0xCC (mk=3 write-protect on y,w -> does NOT use COL -> Tier-2 LUT handles cleanly!)
            stream.push_back(0x20u << 24); stream.push_back(0xCCCCCCCCu);
            stream.push_back((0x7Cu << 24) | (2u << 16) | 304u);
            stream.push_back(9u); stream.push_back(10u); stream.push_back(11u); stream.push_back(12u);
            stream.push_back(13u); stream.push_back(14u); stream.push_back(15u); stream.push_back(16u);

            std::vector<uint8_t> dmem_bulk, dmem_scalar;
            for (int pass = 0; pass < 2; ++pass) {
                Machine m{};
                VuState vu1{};
                interp.reset(vu1, true);
                for (uint32_t q = 0; q < 1024u; ++q) {
                    uint32_t seed[4] = {0x5A000000u + q, 0x5A010000u + q, 0x5A020000u + q, 0x5A030000u + q};
                    std::memcpy(vu1.data_mem + q * 16u, seed, 16);
                }
                Vif vif1(1, m);
                m.vu1_state = &vu1; m.vu_interp = &interp; m.vif1 = &vif1;
                if (pass == 0) {
                    vif1.write_fifo(stream.data(), stream.size());
                } else {
                    for (uint32_t w : stream) vif1.write_fifo(&w, 1u);
                }
                if (pass == 0) dmem_bulk.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
                else           dmem_scalar.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
            }
            CHECK(dmem_bulk == dmem_scalar);
        }
    }
}

// ============================================================================
// TEST 22: Wave 4 — needs_underflow_flag FZ=1 Preservation + fmac_sticky_fz +
//          Paired ldp_q/stp_q Write-Only VF Spill + Single-Clamp VU1 MADD/MSUB
//          + Lean run_micro + Zero-Stack NEON & 4x SIMD VIF UNPACK
// ============================================================================

void test_wave4_fz_underflow_liveness_paired_vfs_single_clamp_madd_and_4x_vif() {
    VuInterp interp;
    VuJitArm64 jit;
    jit.attach_interp(&interp);
    CHECK(jit.init(8u * 1024u * 1024u));

    // 22A. needs_underflow_flag liveness:
    //   Prog A (PC 0):  IADDIU vi2, vi0, 0x00F0 + FMAND vi1, vi2 -> non-U bits only -> stays FZ=1 (0 MSR FPCR!)
    //   Prog B (PC 16): FSAND vi3, 0x00C0 (ZS|SS sticky only)    -> exercises lean 21-insn fmac_sticky_fz + FZ=1!
    //   Prog C (PC 32): FSAND vi4, 0x0104 (U|US underflow) + FMAND vi5, vi9 -> clears FZ=0 & detects exact U/US!
    {
        uint64_t fpcr_before = 0, fpcr_after = 0;
#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(fpcr_before));
#endif
        Machine m{};
        Memory mem;
        CHECK(mem.init());
        VuState vu1_j{}, vu1_i{};
        interp.reset(vu1_j, true);
        interp.reset(vu1_i, true);
        MockGsSink gs;
        Gif gif(m);
        Vif vif1(1, m);
        Dmac dmac(m);

        alignas(64) std::vector<uint8_t> ring_buf(4096u, 0u);
        uint64_t lw = 0, cr = 0; size_t uf = 0;
        std::atomic<uint64_t> ra{0}, wa{0}; std::atomic<bool> sa{false};
        VuMtgsRingView rv{};
        rv.ring = ring_buf.data(); rv.ring_size = 4096u; rv.ring_mask = 4095u;
        rv.local_wpos = &lw; rv.cached_rpos = &cr; rv.unflushed_bytes = &uf;
        rv.rpos_atomic = &ra; rv.wpos_atomic = &wa; rv.sleeping_atomic = &sa;
        rv.flush_threshold = 2048u; rv.op_path1 = 1u;
        vu1_j.mtgs_ring = &rv;
        vu1_j.gif_ptr   = &gif;
        vu1_i.gif_ptr   = &gif;

        m.mem = &mem; m.vu1_state = &vu1_j; m.vu_interp = &interp; m.vu_jit = &jit;
        m.gs_sink = &gs; m.gif = &gif; m.vif1 = &vif1; m.dmac = &dmac;
        mem.attach(&m);

        std::vector<VuPair> progs(48, {vu_lo_nop(), vu_nop()});
        // Prog A (PC 0): non-U FMAND mask (0x00F0 = Sx|Sy|Sz|Sw) -> stays FZ=1!
        progs[0] = {vu_lo_nop(), vu_up(0xFu, 2, 1, 10, 0x2Cu)};        // SUB vf10, vf1, vf2 (-5, +3, 0, -1 -> Sx|Sw = 0x90)
        progs[1] = {vu_lo_nop(), vu_nop()};
        progs[2] = {vu_lo_nop(), vu_nop()};
        progs[3] = {vu_lo_imm15(0x08u, 2, 0, 0x00F0u), vu_nop()};      // IADDIU vi2, vi0, 0x00F0 (proven no U!)
        progs[4] = {vu_lo_op7(0x1Au, 0, 1, 2, 0), vu_nop(VU_E_BIT)};   // FMAND vi1, vi2 [E-bit]
        progs[5] = {vu_lo_nop(), vu_nop()};

        // Prog B (PC 16): FSAND 0x00C0 (ZS|SS only) with distant FMAC -> fmac_sticky_fz + flush_sticky + stays FZ=1!
        progs[16] = {vu_lo_imm12(0x15u, 0, 0x000u), vu_nop()};         // FSSET 0
        progs[17] = {vu_lo_nop(), vu_up(0x8u, 2, 1, 11, 0x2Cu)};       // distant fmac_sticky_fz: x = -5 (SS!)
        progs[18] = {vu_lo_nop(), vu_up(0x2u, 2, 1, 12, 0x2Cu)};       // distant fmac_sticky_fz: z = 0  (ZS!)
        progs[19] = {vu_lo_nop(), vu_nop()};
        progs[20] = {vu_lo_nop(), vu_nop()};
        progs[21] = {vu_lo_nop(), vu_nop()};
        progs[22] = {vu_lo_nop(), vu_nop()};
        progs[23] = {vu_lo_imm12(0x16u, 3, 0x00C0u), vu_nop(VU_E_BIT)}; // FSAND vi3, 0x00C0 (ZS|SS only -> FZ=1!)
        progs[24] = {vu_lo_nop(), vu_nop()};

        // Prog C (PC 32): subnormal underflow detected via FSAND 0x0104 (U|US) + live-in FMAND vi5, vi9 -> clears FZ=0!
        progs[32] = {vu_lo_imm12(0x15u, 0, 0x000u), vu_nop()};         // FSSET 0
        progs[33] = {vu_lo_nop(), vu_up(0xCu, 4, 3, 13, 0x2Au)};       // MUL.xy vf13, vf3, vf4 (min_norm*0.5 -> +sub, -sub -> Ux|Uy|Sy|Zx|Zy!)
        progs[34] = {vu_lo_nop(), vu_nop()};
        progs[35] = {vu_lo_nop(), vu_nop()};
        progs[36] = {vu_lo_nop(), vu_nop()};
        progs[37] = {vu_lo_imm12(0x16u, 4, 0x0104u), vu_nop()};        // FSAND vi4, 0x0104 (U=0x004 | US=0x100!)
        progs[38] = {vu_lo_op7(0x1Au, 0, 5, 9, 0), vu_nop(VU_E_BIT)};  // FMAND vi5, vi9 (live-in mask 0xFFFF -> 0x0C4C!)
        progs[39] = {vu_lo_nop(), vu_nop()};

        auto seed_22a = [&](VuState& s) {
            load_vu_prog(s, progs);
            s.vf[1]      = vec4(1.0f, 5.0f, 3.0f, 2.0f);
            s.vf[2]      = vec4(6.0f, 2.0f, 3.0f, 3.0f);
            s.vf[3].u[0] = 0x00800000u; // +min normal
            s.vf[3].u[1] = 0x80800000u; // -min normal
            s.vf[4]      = vec4(0.5f, 0.5f, 1.0f, 1.0f);
            s.vi[9]      = 0xFFFFu;
        };
        seed_22a(vu1_j);
        seed_22a(vu1_i);

        // Run all 3 via a single VIF1 DMA END chain (ScopedDmaVuFpcr active for entire chain!)
        std::vector<uint32_t> vif_cmds = {
            (0x14u << 24) | 0u,  // MSCAL 0  (Prog A: FZ=1!)
            (0x14u << 24) | 16u, // MSCAL 16 (Prog B: fmac_sticky_fz + FZ=1!)
            (0x14u << 24) | 32u, // MSCAL 32 (Prog C: FZ=0 underflow!)
            0x00000000u,
        };
        const uint32_t dtag_lo = (7u << 28) | 1u;
        std::memcpy(mem.ram() + 0x12000u, &dtag_lo, 4);
        std::memset(mem.ram() + 0x12004u, 0, 12);
        std::memcpy(mem.ram() + 0x12010u, vif_cmds.data(), 16);

        dmac.write_reg(0x10009030u, 0x12000u);
        dmac.write_reg(0x10009020u, 0u);
        dmac.write_reg(0x10009000u, 1u | (1u << 2) | (1u << 8));

#if defined(__aarch64__)
        asm volatile("mrs %0, fpcr" : "=r"(fpcr_after));
#endif
        CHECK(fpcr_before == fpcr_after);

        // Reference run via VuInterp
        interp.run_micro(vu1_i, 0u * 8u);
        interp.run_micro(vu1_i, 16u * 8u);
        interp.run_micro(vu1_i, 32u * 8u);

        CHECK(compare_vu_states(vu1_i, vu1_j, true));
        CHECK(vu1_j.vi[1] == 0x0090u);
        CHECK(vu1_j.vi[3] == 0x00C0u); // ZS|SS from fmac_sticky_fz!
        CHECK(vu1_j.vi[4] == 0x0104u); // U|US detected under ScopedDmaVuFpcr!
        CHECK(vu1_j.vi[5] == 0x0C4Cu); // Ux|Uy|Sy|Zx|Zy
        CHECK(vu1_j.vf[13].u[0] == 0x00000000u && vu1_j.vf[13].u[1] == 0x80000000u);
    }

    // 22B. Ascending paired ldp_q + write-only paired stp_q + lean run_micro + single-clamp VU1 MADD/MSUB/OPMSUB!
    {
        VuState si{}, sj{};
        interp.reset(si, true);
        interp.reset(sj, true);

        auto seed_22b = [](VuState& s) {
            // Read-only 4x4 matrix in vf1..vf4 (NEVER written -> skipped in spill_cached_vfs!)
            s.vf[1] = vec4(1.25f, -0.5f, 0.75f, 0.0f);
            s.vf[2] = vec4(0.5f, 1.5f, -0.25f, 0.0f);
            s.vf[3] = vec4(-0.75f, 0.25f, 1.125f, 0.0f);
            s.vf[4] = vec4(10.0f, -20.0f, 30.0f, 1.0f);
            // Vertex inputs + extreme finite saturation inputs in vf5..vf8 (also read-only!)
            s.vf[5] = vec4(3.0f, -4.0f, 5.0f, 1.0f);
            s.vf[6].u[0] = 0x7F7FFFFFu; // +FMAX
            s.vf[6].u[1] = 0xFF7FFFFFu; // -FMAX
            s.vf[6].u[2] = 0x60000000u; // large finite (~3.69e19)
            s.vf[6].u[3] = 0x20000000u; // tiny finite (~1.08e-19)
            s.vf[7] = vec4(2.0f, 2.0f, 1e20f, 1e-20f);
            s.vf[8] = vec4(-1e10f, 1e10f, -1e10f, 1.0f);
            s.q     = f32_to_u32(0.5f);
            s.i     = f32_to_u32(2.5f);
            // Pre-seed architectural flags to verify lean run_micro leaves them untouched when unused!
            s.mac    = 0x1234u;
            s.status = 0x0A5Au;
            s.clip   = 0x05A5A5u;
        };
        seed_22b(si);
        seed_22b(sj);

        // Program 1 (PC 0): pure VU1 transform + single-clamp MADD/MADDA/MSUB/MSUBA/OPMSUB, NO flags/CLIP/Q/P!
        //   vf1..vf8 read-only; vf9..vf18 written (paired adjacent stp_q)!
        std::vector<VuPair> prog = {
            // 4x4 matrix multiply -> vf9
            {vu_lo_nop(), vu_up_sp2(0xF, 5, 1, 0x18u)},          // MULAx ACC, vf1, vf5.x
            {vu_lo_nop(), vu_up_sp2(0xF, 5, 2, 0x09u)},          // MADDAy ACC, vf2, vf5.y
            {vu_lo_nop(), vu_up_sp2(0xF, 5, 3, 0x0Au)},          // MADDAz ACC, vf3, vf5.z
            {vu_lo_nop(), vu_up(0xF, 5, 4, 9, 0x0Bu)},           // MADDw vf9, vf4, vf5.w
            // Extreme finite saturation MADD/MSUB/MADDi/MSUBi/MADDq/MSUBq -> vf10..vf15
            {vu_lo_nop(), vu_up_sp2(0xF, 7, 6, 0x2Au)},          // MULA ACC, vf6, vf7 (saturates +-FMAX in RZ!)
            {vu_lo_nop(), vu_up(0xF, 7, 6, 10, 0x29u)},          // MADD vf10, vf6, vf7 (single-clamp!)
            {vu_lo_nop(), vu_up(0xF, 7, 6, 11, 0x2Du)},          // MSUB vf11, vf6, vf7 (single-clamp!)
            {vu_lo_nop(), vu_up(0xF, 0, 6, 12, 0x23u)},          // MADDi vf12, vf6, I  (single-clamp!)
            {vu_lo_nop(), vu_up(0xF, 0, 6, 13, 0x27u)},          // MSUBi vf13, vf6, I  (single-clamp!)
            {vu_lo_nop(), vu_up(0xF, 0, 6, 14, 0x21u)},          // MADDq vf14, vf6, Q  (single-clamp!)
            {vu_lo_nop(), vu_up(0xF, 0, 6, 15, 0x25u)},          // MSUBq vf15, vf6, Q  (single-clamp!)
            // Cross product OPMULA + OPMSUB -> vf16
            {vu_lo_nop(), vu_up_sp2(0xE, 2, 1, 0x2Eu)},          // OPMULA ACC, vf1, vf2
            {vu_lo_nop(), vu_up(0xE, 1, 2, 16, 0x2Eu)},          // OPMSUB vf16, vf2, vf1 (single-clamp!)
            // Also write vf17, vf18 (adjacent pair) & skip vf19 -> vf20 (odd single spill!)
            {vu_lo_nop(), vu_up(0xF, 8, 9, 17, 0x28u)},          // ADD vf17, vf9, vf8
            {vu_lo_nop(), vu_up(0xF, 8, 9, 18, 0x2Cu)},          // SUB vf18, vf9, vf8
            {vu_lo_nop(), vu_up(0xF, 5, 16, 20, 0x28u, VU_E_BIT)}, // ADD vf20, vf16, vf5 [E-bit]
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(si, prog);
        load_vu_prog(sj, prog);

        CHECK(interp.run_micro(si, 0u) == jit.run_micro(sj, 0u));
        CHECK(compare_vu_states(si, sj, false));
        // Read-only matrix vf1..vf4 intact & untouched; lean run_micro preserved pre-seeded flags!
        CHECK(sj.vf[1].x == 1.25f && sj.vf[4].w == 1.0f);
        CHECK(sj.mac == 0x1234u && sj.status == 0x0A5Au && sj.clip == 0x05A5A5u);

        // Program 2: CLIPw.xyz ONLY (no FCGET reader!) -> writes_clip forces track_clip=true so s.clip updates!
        VuState ci{}, cj{};
        interp.reset(ci, true);
        interp.reset(cj, true);
        ci.vf[1] = cj.vf[1] = vec4(5.0f, -6.0f, 1.0f, 2.0f); // +x (1) | -y (8) = 0x09!
        ci.clip  = cj.clip  = 0u;
        std::vector<VuPair> clip_only = {
            {vu_lo_nop(), vu_up_sp2(0xE, 1, 1, 0x1Fu, VU_E_BIT)},
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(ci, clip_only);
        load_vu_prog(cj, clip_only);
        CHECK(interp.run_micro(ci, 0u) == jit.run_micro(cj, 0u));
        CHECK(cj.clip == ci.clip && cj.clip == 0x09u);
    }

    // 22C. Zero-stack pure-register NEON decode_elem_neon (ALL 13 formats) +
    //      4x SIMD V4-8 / V4-16 / V2-8 unroll across Tier 1, Tier 2 no-WP, Tier 2 WP, AND 1024-qw wrap!
    {
        auto append_unpack = [](std::vector<uint32_t>& s, uint32_t vn, uint32_t vl, bool masked,
                                bool usn, uint32_t num, uint32_t addr_qw, const std::vector<uint8_t>& raw) {
            const uint32_t cmd = 0x60u | (masked ? 0x10u : 0u) | (vn << 2) | vl;
            const uint32_t imm = (usn ? 0x4000u : 0u) | (addr_qw & 0x3FFu);
            s.push_back((cmd << 24) | ((num & 0xFFu) << 16) | imm);
            const size_t nwords = (raw.size() + 3u) / 4u;
            for (size_t i = 0; i < nwords; ++i) {
                uint32_t w = 0u;
                for (size_t b = 0; b < 4u; ++b) {
                    const size_t idx = i * 4u + b;
                    if (idx < raw.size()) w |= static_cast<uint32_t>(raw[idx]) << (b * 8u);
                }
                s.push_back(w);
            }
        };

        auto run_and_compare = [&](const std::vector<uint32_t>& stream) {
            std::vector<uint8_t> dmem_bulk, dmem_scalar;
            for (int pass = 0; pass < 2; ++pass) {
                Machine m{};
                VuState vu1{};
                interp.reset(vu1, true);
                for (uint32_t q = 0; q < 1024u; ++q) {
                    uint32_t seed[4] = {0xA1000000u + q, 0xB2000000u + q, 0xC3000000u + q, 0xD4000000u + q};
                    std::memcpy(vu1.data_mem + q * 16u, seed, 16);
                }
                Vif vif1(1, m);
                m.vu1_state = &vu1; m.vu_interp = &interp; m.vif1 = &vif1;
                if (pass == 0) {
                    vif1.write_fifo(stream.data(), stream.size());
                } else {
                    for (uint32_t w : stream) vif1.write_fifo(&w, 1u);
                }
                if (pass == 0) dmem_bulk.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
                else           dmem_scalar.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
            }
            CHECK(dmem_bulk == dmem_scalar);
        };

        // (i) All zero-stack formats: V2-32/16/8, V3-32/16/8, V4-32/16/8/5 (signed & unsigned)
        {
            std::vector<uint32_t> s;
            s.push_back((0x01u << 24) | (1u << 8) | 1u); // CL=1, WL=1
            s.push_back((0x05u << 24) | 0u);             // STMOD=0
            const uint32_t fmts[][2] = {
                {1,0}, {1,1}, {1,2}, {2,0}, {2,1}, {2,2}, {3,0}, {3,1}, {3,2}, {3,3}
            };
            uint32_t dst_qw = 0u;
            uint32_t rng    = 0x13579BDFu;
            auto next_b = [&]() -> uint8_t {
                rng = rng * 1664525u + 1013904223u;
                return static_cast<uint8_t>(rng >> 24);
            };
            for (const auto& f : fmts) {
                const uint32_t vn = f[0], vl = f[1];
                const uint32_t eb = (vn == 3u && vl == 3u) ? 2u : ((vn + 1u) * (4u >> vl));
                for (bool usn : {false, true}) {
                    const uint32_t num = 9u;
                    std::vector<uint8_t> raw(num * eb);
                    if (vn == 3u && vl == 3u) {
                        const uint16_t v45[9] = {0x0000u, 0x001Fu, 0x03E0u, 0x7C00u, 0x8000u,
                                                 0x7FFFu, 0xFFFFu, 0xA55Au, 0x5AA5u};
                        std::memcpy(raw.data(), v45, sizeof(v45));
                    } else {
                        for (auto& b : raw) b = next_b();
                    }
                    append_unpack(s, vn, vl, false, usn, num, dst_qw, raw);
                    dst_qw = (dst_qw + num) & 0x3FFu;
                }
            }
            run_and_compare(s);
        }

        // (ii) 4x SIMD unroll torture for V4-8 (3,2), V4-16 (3,1), V2-8 (1,2):
        //      Tier 1 linear, Tier 2 masked no-WP (STMOD=0 & 1), Tier 2 masked with WP (STMOD=1),
        //      varying counts {1, 3, 4, 5, 7, 8, 13, 15, 16} AND 1024-qword wrap-straddling addr=1021/1022!
        const uint32_t simd_fmts[][2] = {{3, 2}, {3, 1}, {1, 2}};
        const uint32_t counts[]       = {1u, 3u, 4u, 5u, 7u, 8u, 13u, 15u, 16u};
        const uint32_t addrs[]        = {10u, 1021u, 1022u};
        struct TierCfg { bool masked; uint32_t stmod; uint32_t stmask; };
        const TierCfg tiers[] = {
            {false, 0u, 0x00000000u}, // Tier 1 linear
            {true,  0u, 0x44444444u}, // Tier 2 no-WP STMOD=0 (x=data, y=ROW, z=data, w=ROW)
            {true,  1u, 0x90909090u}, // Tier 2 no-WP STMOD=1 (x=data+ROW, y=data+ROW, z=ROW, w=COL)
            {true,  1u, 0xD4D4D4D4u}, // Tier 2 WP    STMOD=1 (x=data+ROW, y=ROW, z=COL, w=write-protect!)
        };
        for (const auto& t : tiers) {
            std::vector<uint32_t> s;
            s.push_back((0x01u << 24) | (1u << 8) | 1u); // CL=1, WL=1 (linear)
            s.push_back((0x05u << 24) | t.stmod);
            s.push_back(0x30u << 24);
            s.push_back(0x00010010u); s.push_back(0x00020020u);
            s.push_back(0x00030030u); s.push_back(0x00040040u);
            s.push_back(0x31u << 24);
            s.push_back(0x11112222u); s.push_back(0x33334444u);
            s.push_back(0x55556666u); s.push_back(0x77778888u);
            s.push_back(0x20u << 24);
            s.push_back(t.stmask);

            uint32_t seed = 0xCAFE1234u ^ t.stmask ^ (t.stmod << 3);
            for (const auto& f : simd_fmts) {
                const uint32_t vn = f[0], vl = f[1];
                const uint32_t eb = (vn + 1u) * (4u >> vl);
                for (bool usn : {false, true}) {
                    for (uint32_t addr : addrs) {
                        for (uint32_t num : counts) {
                            std::vector<uint8_t> raw(num * eb);
                            for (size_t k = 0; k < raw.size(); ++k) {
                                seed = seed * 1103515245u + 12345u;
                                raw[k] = static_cast<uint8_t>(seed >> 16);
                            }
                            append_unpack(s, vn, vl, t.masked, usn, num, addr, raw);
                        }
                    }
                }
            }
            run_and_compare(s);
        }
    }
}

// ============================================================================
// TEST 23: Wave 5 — VIF Decoupled Tier-3 Mask Cache + 4x NEON CL>WL Skipping &
//          V4-5 RGBA5551, VU1 128-bit NEON xgkick_mtgs_fast + Branchless SWAR
//          0xE Nibble Scan + Global has_ind_delay FMAND Proof + Inline Pipe
//          Shifts, and GIF Kind::Vert3 2x-Unrolled Bit-Exact Verification
// ============================================================================

void test_wave5_vif_skip_v45_neon_xgkick_swar_fmand_global_and_gif_vert3() {
    VuInterp interp;
    VuJitArm64 jit;
    jit.attach_interp(&interp);
    CHECK(jit.init(8u * 1024u * 1024u));

    // 23A. VIF B1: Decoupled Tier-3 cache (STROW/STCOL/STMOD changes under fixed STMASK) +
    //      4x NEON CL>WL (WL=1) skipping write + 4x NEON V4-5 RGBA5551!
    {
        auto append_unpack = [](std::vector<uint32_t>& s, uint32_t vn, uint32_t vl, bool masked,
                                bool usn, uint32_t num, uint32_t addr_qw, const std::vector<uint8_t>& raw) {
            const uint32_t cmd = 0x60u | (masked ? 0x10u : 0u) | (vn << 2) | vl;
            const uint32_t imm = (usn ? 0x4000u : 0u) | (addr_qw & 0x3FFu);
            s.push_back((cmd << 24) | ((num & 0xFFu) << 16) | imm);
            const size_t nwords = (raw.size() + 3u) / 4u;
            for (size_t i = 0; i < nwords; ++i) {
                uint32_t w = 0u;
                for (size_t b = 0; b < 4u; ++b) {
                    const size_t idx = i * 4u + b;
                    if (idx < raw.size()) w |= static_cast<uint32_t>(raw[idx]) << (b * 8u);
                }
                s.push_back(w);
            }
        };

        auto run_and_compare = [&](const std::vector<uint32_t>& stream) {
            std::vector<uint8_t> dmem_bulk, dmem_scalar;
            for (int pass = 0; pass < 2; ++pass) {
                Machine m{};
                VuState vu1{};
                interp.reset(vu1, true);
                for (uint32_t q = 0; q < 1024u; ++q) {
                    uint32_t seed[4] = {0x91000000u + q, 0x82000000u + q, 0x73000000u + q, 0x64000000u + q};
                    std::memcpy(vu1.data_mem + q * 16u, seed, 16);
                }
                Vif vif1(1, m);
                m.vu1_state = &vu1; m.vu_interp = &interp; m.vif1 = &vif1;
                if (pass == 0) {
                    vif1.write_fifo(stream.data(), stream.size());
                } else {
                    for (uint32_t w : stream) vif1.write_fifo(&w, 1u);
                }
                if (pass == 0) dmem_bulk.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
                else           dmem_scalar.assign(vu1.data_mem, vu1.data_mem + VU1_DATA_SIZE);
            }
            CHECK(dmem_bulk == dmem_scalar);
        };

        // (i) Decoupled Tier-3 cache: fixed multi-cycle STMASK, mutating STROW/STCOL/STMOD across fill & skip!
        {
            std::vector<uint32_t> s;
            s.push_back(0x20u << 24);
            s.push_back(0xD4906420u); // 4 distinct cycles mixing data, ROW, COL, and WP (mk==3)
            for (uint32_t iter = 0; iter < 5u; ++iter) {
                const uint32_t cl = (iter % 2u == 0u) ? 2u : 3u;
                const uint32_t wl = (iter % 2u == 0u) ? 4u : 2u; // alternates fill (CL<WL) & skip (CL>WL)
                const uint32_t md = iter % 3u;                   // cycles STMOD 0, 1, 2
                s.push_back((0x01u << 24) | (wl << 8) | cl);
                s.push_back((0x05u << 24) | md);
                s.push_back(0x30u << 24);
                s.push_back(100u * (iter + 1u)); s.push_back(200u * (iter + 1u));
                s.push_back(300u * (iter + 1u)); s.push_back(400u * (iter + 1u));
                s.push_back(0x31u << 24);
                s.push_back(0x1000u + iter); s.push_back(0x2000u + iter);
                s.push_back(0x3000u + iter); s.push_back(0x4000u + iter);
                // Input element count for fill (CL=2,WL=4,num=11 -> 6 in) or skip (num=9 -> 9 in)
                const uint32_t num   = (cl < wl) ? 11u : 9u;
                const uint32_t in_el = (cl < wl) ? 6u : 9u;
                std::vector<uint8_t> raw(in_el * 8u); // V4-16
                for (size_t k = 0; k < raw.size(); ++k) raw[k] = static_cast<uint8_t>(k * 37u + iter * 13u);
                append_unpack(s, 3u, 1u, true, (iter & 1u) != 0u, num, 20u + iter * 32u, raw);
            }
            run_and_compare(s);
        }

        // (ii) 4x NEON CL>WL (WL=1) skipping write + V4-5 4x NEON (linear & skipping) across all 3 tiers & wrap!
        const uint32_t simd4_fmts[][2] = {{1, 2}, {3, 1}, {3, 2}, {3, 3}}; // V2-8, V4-16, V4-8, V4-5
        const uint32_t cls[]           = {1u, 2u, 3u, 4u};                 // linear (CL=1) + skip (CL=2,3,4)
        const uint32_t counts[]        = {1u, 3u, 4u, 5u, 7u, 8u, 13u, 16u};
        const uint32_t addrs[]         = {16u, 1015u, 1020u, 1021u, 1023u};
        struct TierCfg { bool masked; uint32_t stmod; uint32_t stmask; };
        const TierCfg tiers[] = {
            {false, 0u, 0x00000000u}, // Tier 1
            {true,  0u, 0x44444444u}, // Tier 2 no-WP STMOD=0
            {true,  1u, 0x90909090u}, // Tier 2 no-WP STMOD=1
            {true,  1u, 0xD4D4D4D4u}, // Tier 2 WP    STMOD=1
        };
        for (const auto& t : tiers) {
            std::vector<uint32_t> s;
            s.push_back((0x05u << 24) | t.stmod);
            s.push_back(0x30u << 24);
            s.push_back(0x00100001u); s.push_back(0x00200002u);
            s.push_back(0x00300003u); s.push_back(0x00400004u);
            s.push_back(0x31u << 24);
            s.push_back(0xAA000011u); s.push_back(0xBB000022u);
            s.push_back(0xCC000033u); s.push_back(0xDD000044u);
            s.push_back(0x20u << 24);
            s.push_back(t.stmask);

            uint32_t seed = 0x51A7BEEFu ^ t.stmask ^ (t.stmod << 5);
            for (uint32_t cl : cls) {
                s.push_back((0x01u << 24) | (1u << 8) | cl); // WL=1, CL=cl
                for (const auto& f : simd4_fmts) {
                    const uint32_t vn = f[0], vl = f[1];
                    const uint32_t eb = (vn == 3u && vl == 3u) ? 2u : ((vn + 1u) * (4u >> vl));
                    for (bool usn : {false, true}) {
                        if (vn == 3u && vl == 3u && usn) continue; // V4-5 ignores USN
                        for (uint32_t addr : addrs) {
                            for (uint32_t num : counts) {
                                std::vector<uint8_t> raw(num * eb);
                                if (vn == 3u && vl == 3u) {
                                    static constexpr uint16_t kCorners[8] = {
                                        0x0000u, 0x001Fu, 0x03E0u, 0x7C00u,
                                        0x8000u, 0x7FFFu, 0xFFFFu, 0xA55Au
                                    };
                                    for (uint32_t k = 0; k < num; ++k) {
                                        seed = seed * 1664525u + 1013904223u;
                                        const uint16_t v = (k < 8u) ? kCorners[k] : static_cast<uint16_t>(seed >> 16);
                                        std::memcpy(raw.data() + k * 2u, &v, 2);
                                    }
                                } else {
                                    for (size_t k = 0; k < raw.size(); ++k) {
                                        seed = seed * 1664525u + 1013904223u;
                                        raw[k] = static_cast<uint8_t>(seed >> 24);
                                    }
                                }
                                append_unpack(s, vn, vl, t.masked, usn, num, addr, raw);
                            }
                        }
                    }
                }
            }
            run_and_compare(s);
        }
    }

    // 23B. VU1 B2: Branchless SWAR 0xE nibble scan + 128-bit NEON xgkick_mtgs_fast wrap/tail +
    //      Global has_ind_delay FMAND proof + inline shift_clip / shift_mac_status!
    {
        // (i) SWAR 0xE nibble scan & 128-bit NEON xgkick_mtgs_fast copy torture
        Machine m{};
        MockGsSink gs;
        Gif gif(m);
        m.gs_sink = &gs;
        m.gif     = &gif;

        alignas(64) std::vector<uint8_t> ring_buf(16384u, 0u);
        uint64_t lw = 0, cr = 0; size_t uf = 0;
        std::atomic<uint64_t> ra{0}, wa{0}; std::atomic<bool> sa{false};
        VuMtgsRingView rv{};
        rv.ring = ring_buf.data(); rv.ring_size = 16384u; rv.ring_mask = 16383u;
        rv.local_wpos = &lw; rv.cached_rpos = &cr; rv.unflushed_bytes = &uf;
        rv.rpos_atomic = &ra; rv.wpos_atomic = &wa; rv.sleeping_atomic = &sa;
        rv.flush_threshold = 8192u; rv.op_path1 = 1u;

        VuState sj{};
        interp.reset(sj, true);
        sj.mtgs_ring = &rv;
        sj.gif_ptr   = &gif;
        std::vector<VuPair> kick_prog = {
            {vu_lo_sp2(0, 0, 1, 0x6Cu), vu_nop(VU_E_BIT)}, // XGKICK vi1 [E-bit]
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(sj, kick_prog);

        // SWAR test across nreg = {2, 3, 4, 7, 15, 16}:
        //   (a) Non-0xE active nibbles (incl. 0xF, 0xD, 0xC, 0x7, 0x6) with 0xE in UNUSED upper nibbles -> MUST FAST-HIT!
        //   (b) Single 0xE placed at pos 0, mid, and nreg-1 -> MUST BAIL TO COLD!
        for (uint32_t nreg : {2u, 3u, 4u, 7u, 15u, 16u}) {
            const uint64_t nr_field = (nreg == 16u) ? 0ULL : static_cast<uint64_t>(nreg);
            // (a) Unused upper nibbles stuffed with 0xE, active nibbles use 0xF/0xD/0x5/0x1/0x2 (never 0xE!)
            uint64_t hi_safe = 0xEEEEEEEEEEEEEEEEULL;
            static constexpr uint64_t kNonE[5] = {0xFULL, 0xDULL, 0x5ULL, 0x1ULL, 0x2ULL};
            for (uint32_t k = 0; k < nreg; ++k) {
                hi_safe = (hi_safe & ~(0xFULL << (k * 4u))) | (kNonE[k % 5u] << (k * 4u));
            }
            const uint64_t lo_tag = 1ULL | (1ULL << 15) | (nr_field << 60); // PACKED, nloop=1, EOP=1
            std::memcpy(sj.data_mem + 0, &lo_tag, 8);
            std::memcpy(sj.data_mem + 8, &hi_safe, 8);
            std::memset(sj.data_mem + 16, 0x3C, nreg * 16u);
            lw = 0; cr = 0; uf = 0; gs.clear();
            sj.vi[1] = 0u;
            jit.run_micro(sj, 0u);
            CHECK(lw == 16u + (1u + nreg) * 16u); // Fastpath hit!
            CHECK(gs.regs.empty());

            // (b) Put a single 0xE at active nibble {0, nreg/2, nreg-1} -> MUST BAIL!
            for (uint32_t epos : {0u, nreg / 2u, nreg - 1u}) {
                uint64_t hi_ad = hi_safe;
                hi_ad = (hi_ad & ~(0xFULL << (epos * 4u))) | (0xEULL << (epos * 4u));
                std::memcpy(sj.data_mem + 0, &lo_tag, 8);
                std::memcpy(sj.data_mem + 8, &hi_ad, 8);
                std::memset(sj.data_mem + 16, 0, nreg * 16u);
                lw = 0; cr = 0; uf = 0; gs.clear();
                sj.vi[1] = 0u;
                jit.run_micro(sj, 0u);
                CHECK(lw == 0u); // Bailed cleanly to cold path!
            }
        }

        // 128-bit NEON copy length & wrap torture: start_qw = {100, 1021, 1022, 1023} x sent = {1..17}
        for (uint32_t start_qw : {100u, 1021u, 1022u, 1023u}) {
            for (uint32_t sent = 1u; sent <= 17u; ++sent) {
                const uint32_t nloop = sent - 1u;
                const uint64_t tlo   = static_cast<uint64_t>(nloop) | (1ULL << 15) | (2ULL << 58); // IMAGE EOP
                const uint64_t thi   = 0xF00DBABE12345678ULL ^ (start_qw * 17u + sent);
                std::memcpy(sj.data_mem + start_qw * 16u + 0, &tlo, 8);
                std::memcpy(sj.data_mem + start_qw * 16u + 8, &thi, 8);
                for (uint32_t k = 1u; k < sent; ++k) {
                    const uint32_t qw = (start_qw + k) & 0x3FFu;
                    const uint64_t a  = (static_cast<uint64_t>(start_qw) << 32) | (sent << 8) | k;
                    const uint64_t b  = a ^ 0xA5A5A5A55A5A5A5AULL;
                    std::memcpy(sj.data_mem + qw * 16u + 0, &a, 8);
                    std::memcpy(sj.data_mem + qw * 16u + 8, &b, 8);
                }
                lw = 0; cr = 0; uf = 0;
                std::memset(ring_buf.data(), 0xCC, 16u + sent * 16u);
                sj.vi[1] = static_cast<uint16_t>(start_qw);
                jit.run_micro(sj, 0u);
                CHECK(lw == 16u + sent * 16u);
                for (uint32_t k = 0; k < sent; ++k) {
                    const uint32_t qw = (start_qw + k) & 0x3FFu;
                    CHECK(std::memcmp(ring_buf.data() + 16u + k * 16u, sj.data_mem + qw * 16u, 16) == 0);
                }
            }
        }

        // (ii) Sound global FMAND proof under has_ind_delay (computed JR!) + inline shift_clip/shift_mac_status!
        //   Bank 1: vi2 ONLY written by IADDIU vi2, vi0, 0x00F0 -> proven_no_u=true even across JR vi14!
        //   Bank 2: vi2 written by safe IADDIU at PC 0 AND unsafe IADDIU vi2, vi0, 0x0F00 in branch delay slot -> MUST clear FZ=0!
        for (int bank_case = 0; bank_case < 2; ++bank_case) {
            jit.invalidate_all(); // Fresh stack-allocated VuState resets micro_gen=0
            VuState bi{}, bj{};
            interp.reset(bi, true);
            interp.reset(bj, true);
            auto seed_b = [&](VuState& s) {
                s.vf[1].u[0] = 0x00800000u; // min normal
                s.vf[1].u[1] = 0x80800000u; // -min normal
                s.vf[1].u[2] = f32_to_u32(10.0f);
                s.vf[1].u[3] = f32_to_u32(2.0f);
                s.vf[2]      = vec4(0.5f, 0.5f, 15.0f, 1.0f);
                s.vi[14]     = 12u; // computed JR target PC=12
                s.vi[15]     = 0u;  // zero -> IBEQ taken/not-taken
            };
            seed_b(bi);
            seed_b(bj);

            std::vector<VuPair> bprog(24, {vu_lo_nop(), vu_nop()});
            bprog[0]  = {vu_lo_imm15(0x08u, 2, 0, 0x00F0u), vu_nop()}; // safe IADDIU vi2, vi0, 0x00F0
            bprog[1]  = {vu_lo_imm24(0x11u, 0u), vu_nop()};            // FCSET 0
            bprog[2]  = {vu_lo_nop(), vu_up(0xFu, 2, 1, 5, 0x2Au)};    // MUL vf5, vf1, vf2 (x,y subnormal -> U+Z+Sy!)
            bprog[3]  = {vu_lo_nop(), vu_up_sp2(0xE, 1, 1, 0x1Fu)};    // CLIPw.xyz vf1 (+z=0x10!)
            bprog[4]  = {vu_lo_op7(0x24u, 0, 0, 14, 0), vu_nop()};     // JR vi14 (-> 12, sets has_ind_delay=true!)
            if (bank_case == 0) {
                bprog[5] = {vu_lo_nop(), vu_nop()};
            } else {
                // Delay slot writes unsafe 0x0F00 to vi2 -> global scan MUST catch it & clear FZ=0!
                bprog[5] = {vu_lo_imm15(0x08u, 2, 0, 0x0F00u), vu_nop()};
            }
            bprog[12] = {vu_lo_op7(0x1Au, 0, 3, 2, 0), vu_nop()};       // FMAND vi3, vi2 (4 cycles after MUL at 2!)
            bprog[13] = {vu_lo_op7(0x1Cu, 0, 4, 0, 0), vu_nop(VU_E_BIT)}; // FCGET vi4 (4 cycles after CLIP at 3!)
            bprog[14] = {vu_lo_nop(), vu_nop()};

            load_vu_prog(bi, bprog);
            load_vu_prog(bj, bprog);

            CHECK(interp.run_micro(bi, 0u) == jit.run_micro(bj, 0u));
            CHECK(compare_vu_states(bi, bj, false));
            CHECK(bj.vi[3] == bi.vi[3]);
            CHECK(bj.vi[4] == bi.vi[4] && bj.vi[4] == 0x10u);
            if (bank_case == 0) {
                CHECK(bj.vi[3] == 0x0040u); // Sy only (no U bits queried!)
            } else {
                CHECK(bj.vi[3] == 0x0C00u); // Ux|Uy = 0x0C00 detected because delay-slot unsafe write cleared FZ=0!
            }
        }

        // (iii) Live-in s.vi[5] = 0x0FFF BEFORE safe IADDIU vi5, vi0, 0x000F (#301 soundness guard!):
        //       Must catch (s.vi[5] & 0x0F00) != 0 on entry -> bit-exact underflow U=0x0800,
        //       while safe live-in s.vi[5] = 0x000F stays 100% JIT fastpath (0 interp_runs)!
        {
            jit.invalidate_all();
            VuState li{}, lj{};
            interp.reset(li, true);
            interp.reset(lj, true);
            std::vector<VuPair> lprog = {
                // 0: MUL.x vf5, vf1, vf2 (min_norm * 0.5 -> subnormal -> Ux=0x0800|Zx=0x0008!)
                {vu_lo_nop(), vu_up(0x8u, 2, 1, 5, 0x2Au)},
                {vu_lo_nop(), vu_nop()},
                {vu_lo_nop(), vu_nop()},
                {vu_lo_nop(), vu_nop()},
                // 4: FMAND vi2, vi5 (reads live-in vi5 BEFORE safe IADDIU at pc=5!)
                {vu_lo_op7(0x1Au, 0, 2, 5, 0), vu_nop()},
                // 5: Safe IADDIU vi5, vi0, 0x000F (gives safe_cnt==1, unsafe_cnt==0 globally!) [E-bit]
                {vu_lo_imm15(0x08u, 5, 0, 0x000Fu), vu_nop(VU_E_BIT)},
                {vu_lo_nop(), vu_nop()},
            };
            load_vu_prog(li, lprog);
            load_vu_prog(lj, lprog);
            auto run_livein = [&](uint16_t init_vi5, uint16_t expect_vi2, bool expect_jit) {
                li.vf[1].u[0] = lj.vf[1].u[0] = 0x00800000u; // min normal
                li.vf[2].u[0] = lj.vf[2].u[0] = 0x3F000000u; // 0.5
                li.vi[5] = lj.vi[5] = init_vi5;
                li.vi[2] = lj.vi[2] = 0u;
                const uint64_t prev_interp = jit.stats().interp_runs;
                CHECK(interp.run_micro(li, 0u) == jit.run_micro(lj, 0u));
                CHECK(compare_vu_states(li, lj, false));
                CHECK(lj.vi[2] == expect_vi2 && li.vi[2] == expect_vi2);
                if (expect_jit) {
                    CHECK(jit.stats().interp_runs == prev_interp);
                } else {
                    CHECK(jit.stats().interp_runs == prev_interp + 1u);
                }
            };
            // First call: safe live-in vi5 = 0x000F -> compiles & runs in JIT (0 interp_runs)
            run_livein(0x000Fu, 0x0008u, true);
            // Second call: unsafe live-in vi5 = 0x0FFF -> fz_livein_no_u_mask catches & detects Ux|Zx=0x0808!
            run_livein(0x0FFFu, 0x0808u, false);
            // Third call: back to safe live-in vi5 = 0x000F -> JIT fastpath again (0 interp_runs)!
            run_livein(0x000Fu, 0x0008u, true);
        }
    }

    // 23C. GIF B3: Kind::Vert3 (0x412 XYZF2/3 & 0x512 XYZ2/3) 2x-unrolled + odd tail + ADC + Q vs 1-qw scalar!
    {
        for (uint32_t regs12 : {0x412u, 0x512u}) {
            for (uint32_t nloop : {1u, 2u, 3u, 7u, 8u}) {
                std::vector<uint8_t> pkt((1u + nloop * 3u) * 16u, 0u);
                const uint64_t tag_lo = static_cast<uint64_t>(nloop) | (1ULL << 15) | (1ULL << 46) |
                                        (4ULL << 47) | (3ULL << 60); // PACKED, PRE=1, PRIM=4 (TRISTRIP), NREG=3
                const uint64_t tag_hi = static_cast<uint64_t>(regs12);
                std::memcpy(pkt.data() + 0, &tag_lo, 8);
                std::memcpy(pkt.data() + 8, &tag_hi, 8);

                uint32_t seed = 0xBEEF0000u ^ regs12 ^ (nloop << 4);
                for (uint32_t v = 0; v < nloop; ++v) {
                    uint8_t* vp = pkt.data() + (1u + v * 3u) * 16u;
                    // Qword 0: ST + Q (vary Q every vertex, including 1.0f and arbitrary float bits)
                    const uint32_t s_bits = 0x3F000000u + v * 0x00111111u;
                    const uint32_t t_bits = 0x3E800000u + v * 0x00222222u;
                    const uint32_t q_bits = (v & 1u) ? 0x3F800000u : (0x3F400000u + v * 0x1000u);
                    const uint32_t pad0   = 0xDEADBEEFu;
                    std::memcpy(vp +  0, &s_bits, 4);
                    std::memcpy(vp +  4, &t_bits, 4);
                    std::memcpy(vp +  8, &q_bits, 4);
                    std::memcpy(vp + 12, &pad0,   4);
                    // Qword 1: RGBAQ (upper 24 bits of each lane stuffed with junk to verify exact 0xFF masking!)
                    const uint32_t r = 0xABC00000u | ((v * 53u) & 0xFFu);
                    const uint32_t g = 0xDEF00000u | ((v * 97u + 0x7Fu) & 0xFFu);
                    const uint32_t b = 0x12300000u | ((v * 131u + 0x80u) & 0xFFu);
                    const uint32_t a = 0x45600000u | ((v == 0u) ? 0xFFu : ((v * 17u) & 0xFFu));
                    std::memcpy(vp + 16, &r, 4);
                    std::memcpy(vp + 20, &g, 4);
                    std::memcpy(vp + 24, &b, 4);
                    std::memcpy(vp + 28, &a, 4);
                    // Qword 2: XYZ2/XYZF2 (toggle ADC bit 15 of w3, exercise full 32-bit Z and 8-bit fog!)
                    seed = seed * 1664525u + 1013904223u;
                    const uint32_t x_w = 0xFFFF0000u | ((0x8000u + v * 0x123u) & 0xFFFFu);
                    const uint32_t y_w = 0xAAAA0000u | ((0x7000u + v * 0x456u) & 0xFFFFu);
                    const uint32_t z_w = seed;
                    const uint32_t f_w = ((v & 1u) ? 0x8000u : 0x0000u) | (((v * 29u + 7u) & 0xFFu) << 4) | 0xF000000Fu;
                    std::memcpy(vp + 32, &x_w, 4);
                    std::memcpy(vp + 36, &y_w, 4);
                    std::memcpy(vp + 40, &z_w, 4);
                    std::memcpy(vp + 44, &f_w, 4);
                }

                Machine mb{}, ms{};
                MockGsSink gsb, gss;
                Gif gifb(mb), gifs(ms);
                mb.gs_sink = &gsb; mb.gif = &gifb;
                ms.gs_sink = &gss; ms.gif = &gifs;

                const size_t total_qwc = 1u + nloop * 3u;
                gifb.write_path2(pkt.data(), total_qwc);
                for (size_t q = 0; q < total_qwc; ++q) {
                    gifs.write_path2(pkt.data() + q * 16u, 1u);
                }

                CHECK(gsb.regs.size() == gss.regs.size());
                CHECK(gsb.regs.size() == 1u + nloop * 3u);
                for (size_t i = 0; i < gsb.regs.size(); ++i) {
                    CHECK(gsb.regs[i].reg == gss.regs[i].reg);
                    CHECK(gsb.regs[i].val == gss.regs[i].val);
                }
            }
        }
    }
}

// ============================================================================
// TEST 24: Save/Load State Serialization for DMAC, VIF (incl. mid-UNPACK +
//          mid-I-bit stall VifStallBuf), and GIF (incl. mid-PACKED Vert3 tag)
// ============================================================================

void test_dmac_vif_gif_save_load_state() {
    // 24A. DMAC round-trip + corrupted/truncated atomic rejection
    {
        Machine m1{}, m2{};
        Memory mem1, mem2;
        CHECK(mem1.init() && mem2.init());
        Dmac d1(m1), d2(m2);
        m1.mem = &mem1; m1.dmac = &d1;
        m2.mem = &mem2; m2.dmac = &d2;

        // Populate DMAC global regs + non-running channel regs (disable DMAE during setup so STR won't execute)
        d1.write_reg(0x1000E000u, 0x00000A50u); // D_CTRL (DMAE=0, RELE/MFD/STS/STD/RCYC)
        d1.write_reg(0x1000E010u, 0x03FF0000u); // D_STAT CIM bits
        d1.write_reg(0x1000E020u, 0x000003FFu); // D_PCR
        d1.write_reg(0x1000E030u, 0x00100004u); // D_SQWC
        d1.write_reg(0x1000E040u, 0x0003FFF0u); // D_RBSR
        d1.write_reg(0x1000E050u, 0x00100000u); // D_RBOR
        d1.write_reg(0x1000E060u, 0x00200000u); // D_STADR
        d1.write_reg(0x1000F590u, 0x00010000u); // D_ENABLEW (CPND=1)
        const uint32_t ch_bases[10] = {
            0x10008000u, 0x10009000u, 0x1000A000u, 0x1000B000u, 0x1000B400u,
            0x1000C000u, 0x1000C400u, 0x1000C800u, 0x1000D000u, 0x1000D400u
        };
        for (uint32_t i = 0; i < 10u; ++i) {
            d1.write_reg(ch_bases[i] + 0x10u, 0x00010000u + i * 0x100u);
            d1.write_reg(ch_bases[i] + 0x20u, 10u + i);
            d1.write_reg(ch_bases[i] + 0x30u, 0x00020000u + i * 0x100u);
            d1.write_reg(ch_bases[i] + 0x40u, 0x00030000u + i * 0x10u);
            d1.write_reg(ch_bases[i] + 0x50u, 0x00040000u + i * 0x10u);
            if (i == 8u || i == 9u) d1.write_reg(ch_bases[i] + 0x80u, 0x0100u + i * 0x10u);
            d1.write_reg(ch_bases[i] + 0x00u, 0x00000185u | (i << 16));
        }

        StateWriter w;
        d1.save_state(w);
        StateReader r(w.buffer().data(), w.buffer().size());
        CHECK(d2.load_state(r));
        CHECK(r.remaining() == 0u);

        CHECK(d2.ctrl()  == d1.ctrl());
        CHECK(d2.stat()  == d1.stat());
        CHECK(d2.pcr()   == d1.pcr());
        CHECK(d2.stadr() == d1.stadr());
        CHECK(d2.read_reg(0x1000E030u) == d1.read_reg(0x1000E030u));
        CHECK(d2.read_reg(0x1000E040u) == d1.read_reg(0x1000E040u));
        CHECK(d2.read_reg(0x1000E050u) == d1.read_reg(0x1000E050u));
        CHECK(d2.read_reg(0x1000F520u) == d1.read_reg(0x1000F520u));
        for (uint32_t i = 0; i < 10u; ++i) {
            const auto id = static_cast<DmaChannelId>(i);
            CHECK(d2.channel(id).chcr == d1.channel(id).chcr);
            CHECK(d2.channel(id).madr == d1.channel(id).madr);
            CHECK(d2.channel(id).qwc  == d1.channel(id).qwc);
            CHECK(d2.channel(id).tadr == d1.channel(id).tadr);
            CHECK(d2.channel(id).asr0 == d1.channel(id).asr0);
            CHECK(d2.channel(id).asr1 == d1.channel(id).asr1);
            CHECK(d2.channel(id).sadr == d1.channel(id).sadr);
        }

        // Truncated / bad-version load MUST fail atomically without corrupting d2
        const uint32_t saved_ctrl = d2.ctrl();
        StateReader r_trunc(w.buffer().data(), w.buffer().size() - 5u);
        CHECK(!d2.load_state(r_trunc));
        CHECK(d2.ctrl() == saved_ctrl);
        StateWriter bad;
        bad.write_u32(99u);
        StateReader r_bad(bad.buffer().data(), bad.buffer().size());
        CHECK(!d2.load_state(r_bad));
        CHECK(d2.ctrl() == saved_ctrl);
    }

    // 24B. VIF1 round-trip mid-I-bit stall with queued VifStallBuf words + STMOD=2!
    {
        VuInterp interp;
        Machine m1{}, m2{};
        VuState vu1a{}, vu1b{};
        interp.reset(vu1a, true);
        interp.reset(vu1b, true);
        Vif vif1a(1, m1), vif1b(1, m2);
        m1.vu1_state = &vu1a; m1.vu_interp = &interp; m1.vif1 = &vif1a;
        m2.vu1_state = &vu1b; m2.vu_interp = &interp; m2.vif1 = &vif1b;

        std::vector<uint32_t> stream = {
            (0x01u << 24) | (1u << 8) | 1u,          // STCYCL CL=1, WL=1
            (0x03u << 24) | 0x040u,                  // BASE 0x40
            (0x02u << 24) | 0x100u,                  // OFFSET 0x100
            (0x04u << 24) | 0x025u,                  // ITOP 0x25
            (0x05u << 24) | 2u,                      // STMOD=2 (difference)
            0x20u << 24, 0x44444444u,                // STMASK
            0x30u << 24, 10u, 20u, 30u, 40u,         // STROW
            0x31u << 24, 0x111u, 0x222u, 0x333u, 0x444u, // STCOL
            0x8700CAFEu,                             // MARK 0xCAFE with I-bit -> stalls!
            // Queued behind stall inside VifStallBuf: masked V4-32 UNPACK (3 qwords)
            (0x7Cu << 24) | (3u << 16) | 0x8004u,    // FLG=1 (uses TOPS=0x40 -> qw 0x44!)
            1u, 2u, 3u, 4u,
            5u, 6u, 7u, 8u,
            9u, 10u, 11u, 12u,
        };
        vif1a.write_fifo(stream.data(), stream.size());
        CHECK((vif1a.read_reg(0x00u) & (1u << 11)) != 0u); // Stalled on I-bit!

        // Save VIF1 + VU1 DMEM while stalled with queued pending words!
        std::memcpy(vu1b.data_mem, vu1a.data_mem, VU1_DATA_SIZE);
        StateWriter w;
        vif1a.save_state(w);
        StateReader r(w.buffer().data(), w.buffer().size());
        CHECK(vif1b.load_state(r));
        CHECK(r.remaining() == 0u);

        // Resume BOTH via FBRST.STC -> both must drain identical VifStallBuf & produce identical VU1 DMEM!
        vif1a.write_reg(0x10u, 8u);
        vif1b.write_reg(0x10u, 8u);
        CHECK((vif1a.read_reg(0x00u) & (1u << 11)) == 0u);
        CHECK((vif1b.read_reg(0x00u) & (1u << 11)) == 0u);
        CHECK(std::memcmp(vu1a.data_mem, vu1b.data_mem, VU1_DATA_SIZE) == 0);
        CHECK(vif1a.state().row[0] == vif1b.state().row[0] && vif1a.state().row[0] == 25u);
        CHECK(vif1a.state().mark == 0xCAFEu && vif1b.state().mark == 0xCAFEu);
        CHECK(vif1a.state().tops == vif1b.state().tops && vif1b.state().tops == 0x040u);

        // Bounds check: truncated stream rejected cleanly!
        StateReader r_trunc(w.buffer().data(), 12u);
        CHECK(!vif1b.load_state(r_trunc));
        CHECK(vif1b.state().mark == 0xCAFEu);
    }

    // 24C. GIF round-trip mid-PACKED Vert3 tag (preserves latched stq_q, reg_idx, loop_remaining, path3_masked!)
    {
        Machine m1{}, m2{};
        MockGsSink gs1, gs2;
        Gif gif1(m1), gif2(m2);
        m1.gs_sink = &gs1; m1.gif = &gif1;
        m2.gs_sink = &gs2; m2.gif = &gif2;

        gif1.set_path3_mask(true);
        gif1.write_reg(0x10003010u, 1u); // GIF_MODE = IMT

        // Build a 3-vertex PACKED ST->RGBAQ->XYZF2 packet (1 + 9 = 10 qwords), split after 5 qwords!
        std::vector<uint8_t> pkt(10u * 16u, 0u);
        const uint64_t tag_lo = 3ULL | (1ULL << 15) | (1ULL << 46) | (4ULL << 47) | (3ULL << 60);
        const uint64_t tag_hi = 0x412ULL;
        std::memcpy(pkt.data() + 0, &tag_lo, 8);
        std::memcpy(pkt.data() + 8, &tag_hi, 8);
        for (uint32_t v = 0; v < 3u; ++v) {
            uint8_t* vp = pkt.data() + (1u + v * 3u) * 16u;
            const uint32_t s = 0x3F000000u + v * 0x10000u;
            const uint32_t t = 0x3E800000u + v * 0x20000u;
            const uint32_t q = 0x3F400000u + v * 0x01000u;
            std::memcpy(vp + 0, &s, 4); std::memcpy(vp + 4, &t, 4); std::memcpy(vp + 8, &q, 4);
            const uint32_t r = 0x10u + v, g = 0x20u + v, b = 0x30u + v, a = 0x80u;
            std::memcpy(vp + 16, &r, 4); std::memcpy(vp + 20, &g, 4);
            std::memcpy(vp + 24, &b, 4); std::memcpy(vp + 28, &a, 4);
            const uint32_t x = 0x8000u + v * 16u, y = 0x7000u + v * 16u, z = 0x1234560u, f = 0x400u;
            std::memcpy(vp + 32, &x, 4); std::memcpy(vp + 36, &y, 4);
            std::memcpy(vp + 40, &z, 4); std::memcpy(vp + 44, &f, 4);
        }

        // Feed tag + 1 vertex + Qword 0 (ST) of vertex 2 (5 qwords -> mid-vertex, stq_q latched!)
        gif1.write_path2(pkt.data(), 5u);

        StateWriter w;
        gif1.save_state(w);
        StateReader r(w.buffer().data(), w.buffer().size());
        CHECK(gif2.load_state(r));
        CHECK(r.remaining() == 0u);
        CHECK(gif2.path3_masked() == true);
        CHECK(gif2.total_qwords() == gif1.total_qwords());
        CHECK(gif2.total_tags() == gif1.total_tags());

        // Clear gs1 log before feeding the second half (5 qwords) to BOTH gif1 and gif2!
        gs1.clear();
        gs2.clear();
        gif1.write_path2(pkt.data() + 5u * 16u, 5u);
        gif2.write_path2(pkt.data() + 5u * 16u, 5u);

        CHECK(gs1.regs.size() == 5u && gs2.regs.size() == 5u);
        for (size_t i = 0; i < gs1.regs.size(); ++i) {
            CHECK(gs1.regs[i].reg == gs2.regs[i].reg);
            CHECK(gs1.regs[i].val == gs2.regs[i].val);
        }
        CHECK(gif2.total_qwords() == 10u);

        // Corrupt tag (active=true with nreg=0) MUST fail atomically!
        StateWriter bad;
        bad.write_u32(1u); // version
        bad.write_u16(1u); bad.write_bool(false); bad.write_bool(false); bad.write_u16(0u);
        bad.write_u8(0u);  bad.write_u8(0u); // nreg == 0!
        bad.write_u64(0u); bad.write_u16(1u); bad.write_u8(0u);
        bad.write_bool(true); // active == true!
        bad.write_bool(false); bad.write_u32(0x3F800000u);
        StateReader r_bad(bad.buffer().data(), bad.buffer().size());
        CHECK(!gif2.load_state(r_bad));
        CHECK(gif2.total_qwords() == 10u);
    }
}

// ============================================================================
// TEST 25: PS2 VU 4-Cycle FMAC RAW Stall Advancing Independent FDIV Q Pipeline
//   Reproduces COD3 SLUS_214.26 VU1 shader (0x07B8..0x07E0): DIV + ITOF0.xy vf17,
//   then MULx vf22, vf17 (2-cycle FMAC RAW stall!), then MULq 5 insns after DIV
//   must observe the completed Q = 1/vf20.w without WAITQ in both Interp & JIT.
// ============================================================================

void test_vu_fmac_raw_stall_advances_fdiv_q_pipeline() {
    VuInterp interp;
    VuJitArm64 jit;
    CHECK(jit.init());
    jit.attach_interp(&interp);

    // Case A: 5 instructions between DIV and MULq, WITH a 2-cycle FMAC RAW stall on vf17.xy
    // Total elapsed cycles before MULq = 5 + 2 = 7 -> FDIV (latency 7) MUST complete!
    {
        VuState s_i{}, s_j{};
        interp.reset(s_i, true);
        interp.reset(s_j, true);
        auto setup = [&](VuState& s) {
            s.vf[20] = vec4(10.0f, 20.0f, 30.0f, 4.0f);  // 1/W = 0.25
            s.vf[17] = vec4(0.0f, 0.0f, 0.0f, 0.0f);
            s.vf[17].i[0] = 8;
            s.vf[17].i[1] = 12;
            s.vf[21] = vec4(2.0f, 3.0f, 4.0f, 1.0f);
            s.vf[1]  = vec4(100.0f, 200.0f, 300.0f, 400.0f);
            s.q      = f32_to_u32(999.0f); // stale Q from previous object
        };
        setup(s_i);
        setup(s_j);

        std::vector<VuPair> prog = {
            // insn 0: DIV Q, vf0.w, vf20.w  |  ITOF0.xy vf17, vf17 (writes vf17.xy)
            {vu_lo_sp2((3u << 2) | 3u, 20, 0, 0x38u), vu_up_sp2(0xCu, 17, 17, 0x10u)},
            // insn 1: NOP | NOP (1 cycle after ITOF0)
            {vu_lo_nop(), vu_nop()},
            // insn 2: NOP | MULx.xy vf22, vf17, vf21 (reads vf17.xy -> 2-cycle FMAC RAW stall!)
            {vu_lo_nop(), vu_up(0xCu, 21, 17, 22, 0x18u)},
            // insn 3: NOP | NOP
            {vu_lo_nop(), vu_nop()},
            // insn 4: NOP | NOP
            {vu_lo_nop(), vu_nop()},
            // insn 5: NOP | MULq.xyz vf2, vf1, Q (5 insns + 2 stall = 7 cycles -> NEW Q=0.25!)
            {vu_lo_nop(), vu_up(0xEu, 0, 1, 2, 0x1Cu, VU_E_BIT)},
            // insn 6: delay slot NOP | NOP
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(s_i, prog);
        load_vu_prog(s_j, prog);

        const uint32_t ci = interp.run_micro(s_i, 0u);
        const uint32_t cj = jit.run_micro(s_j, 0u);
        CHECK(ci == cj);
        CHECK(compare_vu_states(s_i, s_j, false));
        CHECK(std::fabs(s_j.vf[2].x - 25.0f) < 1e-4f);
        CHECK(std::fabs(s_j.vf[2].y - 50.0f) < 1e-4f);
        CHECK(std::fabs(s_j.vf[2].z - 75.0f) < 1e-4f);
        CHECK(std::fabs(s_j.vf[22].x - 16.0f) < 1e-4f);
        CHECK(std::fabs(s_j.vf[22].y - 24.0f) < 1e-4f);
    }

    // Case B: Same 5 instructions between DIV and MULq, WITHOUT any FMAC RAW stall
    // Total elapsed cycles before MULq = 5 < 7 -> MUST still read stale Q = 999.0f!
    {
        VuState s_i{}, s_j{};
        interp.reset(s_i, true);
        interp.reset(s_j, true);
        auto setup = [&](VuState& s) {
            s.vf[20] = vec4(10.0f, 20.0f, 30.0f, 4.0f);
            s.vf[1]  = vec4(1.0f, 2.0f, 3.0f, 4.0f);
            s.q      = f32_to_u32(999.0f);
        };
        setup(s_i);
        setup(s_j);

        std::vector<VuPair> prog = {
            {vu_lo_sp2((3u << 2) | 3u, 20, 0, 0x38u), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            // insn 5: only 5 cycles -> stale Q = 999.0f
            {vu_lo_nop(), vu_up(0xEu, 0, 1, 2, 0x1Cu)},
            // insn 6: 6 cycles -> still stale Q = 999.0f
            {vu_lo_nop(), vu_up(0xEu, 0, 1, 3, 0x1Cu)},
            // insn 7: 7 cycles -> new Q = 0.25!
            {vu_lo_nop(), vu_up(0xEu, 0, 1, 4, 0x1Cu, VU_E_BIT)},
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(s_i, prog);
        load_vu_prog(s_j, prog);

        const uint32_t ci = interp.run_micro(s_i, 0u);
        const uint32_t cj = jit.run_micro(s_j, 0u);
        CHECK(ci == cj);
        CHECK(compare_vu_states(s_i, s_j, false));
        CHECK(std::fabs(s_j.vf[2].x - 999.0f) < 1e-3f);
        CHECK(std::fabs(s_j.vf[3].x - 999.0f) < 1e-3f);
        CHECK(std::fabs(s_j.vf[4].x - 0.25f) < 1e-4f);
    }

    // Case C: Multi-entry bank_cache (uses_indirect=true): [E-bit] delay slot writing vf17
    // at end of Subroutine A MUST NOT leak a phantom FMAC RAW stall into adjacent Subroutine B!
    {
        jit.invalidate_all();
        VuState s_i{}, s_j{};
        interp.reset(s_i, true);
        interp.reset(s_j, true);
        auto setup = [&](VuState& s) {
            s.vf[20] = vec4(10.0f, 20.0f, 30.0f, 4.0f); // 1/W = 0.25
            s.vf[17] = vec4(3.0f, 4.0f, 5.0f, 1.0f);
            s.vf[1]  = vec4(2.0f, 2.0f, 2.0f, 1.0f);
            s.q      = f32_to_u32(999.0f);
            s.vi[14] = 2u; // JR vi14 target inside Sub A
        };
        setup(s_i);
        setup(s_j);

        std::vector<VuPair> bank = {
            // Sub A (PC 0): JR vi14 -> 2 (makes bank use bank_cache!)
            {vu_lo_op7(0x24u, 0, 0, 14, 0), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            // PC 2: E-bit halt
            {vu_lo_nop(), vu_nop(VU_E_BIT)},
            // PC 3: E-bit delay slot writes vf17.xy via ADD vf17, vf17, vf1!
            {vu_lo_nop(), vu_up(0xCu, 1, 17, 17, 0x28u)},
            // Sub B (PC 4 = byte 32): DIV + reads vf17.xy at PC 5 (if Sub A's delay slot leaked
            // into PC 4, PC 5 would falsely get a 2-cycle stall making Q ready at PC 9 = 5 insns!)
            {vu_lo_sp2((3u << 2) | 3u, 20, 0, 0x38u), vu_nop()},
            {vu_lo_nop(), vu_up(0xCu, 1, 17, 22, 0x18u)}, // MULx.xy vf22, vf17, vf1 (NO stall on real entry!)
            {vu_lo_nop(), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            {vu_lo_nop(), vu_nop()},
            // PC 9 (5 insns after DIV -> MUST still see stale Q = 999.0f!)
            {vu_lo_nop(), vu_up(0xEu, 0, 1, 2, 0x1Cu, VU_E_BIT)},
            {vu_lo_nop(), vu_nop()},
        };
        load_vu_prog(s_i, bank);
        load_vu_prog(s_j, bank);

        // Compile whole bank via Sub A, then invoke Sub B at PC = 4*8 = 32!
        CHECK(interp.run_micro(s_i, 0u) == jit.run_micro(s_j, 0u));
        s_i.q = s_j.q = f32_to_u32(999.0f);
        CHECK(interp.run_micro(s_i, 4u * 8u) == jit.run_micro(s_j, 4u * 8u));
        CHECK(compare_vu_states(s_i, s_j, false));
        CHECK(std::fabs(s_j.vf[2].x - 1998.0f) < 1e-2f); // 2.0 * stale Q(999.0) — NO phantom stall!
    }
}

} // namespace

int main() {
    std::printf("=== Siliconium COD3 Native ARM64 VU0/VU1 + NEON JIT + DMAC/VIF/GIF Tests ===\n");
    RUN_TEST(test_vu_upper_ops_and_clamping);
    RUN_TEST(test_vu_dual_issue_hazards_and_qp_pipelines);
    RUN_TEST(test_vu_clip_mac_status_and_branches);
    RUN_TEST(test_vu_edge_cases_rng_mem_fdiv_and_mscnt);
    RUN_TEST(test_vu1_cod3_vertex_pipeline_and_xgkick);
    RUN_TEST(test_vu0_cop2_macro_mode);
    RUN_TEST(test_vu_jit_compile_speed_200_programs);
    RUN_TEST(test_vif1_unpack_and_double_buffering);
    RUN_TEST(test_dmac_chains_spr_and_gif_paths);
    RUN_TEST(test_vif1_ibit_stall_and_fbrst_stc_resume);
    RUN_TEST(test_vu_max_min_abs_preserve_denormals_and_giftags);
    RUN_TEST(test_vu_round_toward_zero_cod3_vq_fbp);
    RUN_TEST(test_dmac_to_ipu_fifo_backpressure_and_stop_restart);
    RUN_TEST(test_vu0_jit_with_peer_and_vu1_multientry_bank_cache);
    RUN_TEST(test_vu_dead_flag_liveness_and_zero_spill_fdiv_clip);
    RUN_TEST(test_vif_bulk_unpack_and_gif_burst_fastpaths);
    RUN_TEST(test_vif_neon_masked_stmod_filling_and_split_equivalence);
    RUN_TEST(test_audit_mfifo_wrap_sif0_stall_multi_vif_and_reserved_unpack);
    RUN_TEST(test_vu_priority1a_neon_stubs_and_ind_delay_liveness);
    RUN_TEST(test_wave2_dmac_active_vif_cache_xgkick_mtgs_fast_and_inline_clip);
    RUN_TEST(test_wave3_vi_cache_fpcr_elision_sticky_fastpath_64b_xgkick_and_vif_lut);
    RUN_TEST(test_wave4_fz_underflow_liveness_paired_vfs_single_clamp_madd_and_4x_vif);
    RUN_TEST(test_wave5_vif_skip_v45_neon_xgkick_swar_fmand_global_and_gif_vert3);
    RUN_TEST(test_dmac_vif_gif_save_load_state);
    RUN_TEST(test_vu_fmac_raw_stall_advances_fdiv_q_pipeline);

    std::printf("=== Result: %d/%d passed (%d failed) ===\n",
                g_tests_run - g_tests_failed, g_tests_run, g_tests_failed);
    return g_tests_failed == 0 ? 0 : 1;
}
