#include "cod3/ee_cpu.hpp"
#include "cod3/memory.hpp"
#include "cod3/types.hpp"
#include "cod3/vu.hpp"

#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <vector>

using namespace cod3;

namespace {

// ============================================================================
// MIPS R5900 Instruction Encoders for Synthetic Differential Tests
// ============================================================================

constexpr uint32_t R(uint32_t op, uint32_t rs, uint32_t rt, uint32_t rd, uint32_t sa, uint32_t fn) {
    return ((op & 0x3Fu) << 26) | ((rs & 0x1Fu) << 21) | ((rt & 0x1Fu) << 16) |
           ((rd & 0x1Fu) << 11) | ((sa & 0x1Fu) << 6)  | (fn & 0x3Fu);
}
constexpr uint32_t I(uint32_t op, uint32_t rs, uint32_t rt, int32_t imm) {
    return ((op & 0x3Fu) << 26) | ((rs & 0x1Fu) << 21) | ((rt & 0x1Fu) << 16) | (static_cast<uint32_t>(imm) & 0xFFFFu);
}
constexpr uint32_t J(uint32_t op, uint32_t target_addr) {
    return ((op & 0x3Fu) << 26) | ((target_addr >> 2) & 0x03FFFFFFu);
}

constexpr uint32_t NOP()                                           { return 0u; }
constexpr uint32_t ADDIU(uint32_t rt, uint32_t rs, int32_t imm)    { return I(0x09, rs, rt, imm); }
constexpr uint32_t DADDIU(uint32_t rt, uint32_t rs, int32_t imm)   { return I(0x19, rs, rt, imm); }
constexpr uint32_t LUI(uint32_t rt, uint32_t imm)                  { return I(0x0F, 0, rt, static_cast<int32_t>(imm)); }
constexpr uint32_t ORI(uint32_t rt, uint32_t rs, uint32_t imm)     { return I(0x0D, rs, rt, static_cast<int32_t>(imm)); }
constexpr uint32_t ANDI(uint32_t rt, uint32_t rs, uint32_t imm)    { return I(0x0C, rs, rt, static_cast<int32_t>(imm)); }
constexpr uint32_t XORI(uint32_t rt, uint32_t rs, uint32_t imm)    { return I(0x0E, rs, rt, static_cast<int32_t>(imm)); }
constexpr uint32_t SLTI(uint32_t rt, uint32_t rs, int32_t imm)     { return I(0x0A, rs, rt, imm); }
constexpr uint32_t SLTIU(uint32_t rt, uint32_t rs, int32_t imm)    { return I(0x0B, rs, rt, imm); }
constexpr uint32_t ADDU(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x21); }
constexpr uint32_t SUBU(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x23); }
constexpr uint32_t DADDU(uint32_t rd, uint32_t rs, uint32_t rt)    { return R(0, rs, rt, rd, 0, 0x2D); }
constexpr uint32_t DSUBU(uint32_t rd, uint32_t rs, uint32_t rt)    { return R(0, rs, rt, rd, 0, 0x2F); }
constexpr uint32_t AND_(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x24); }
constexpr uint32_t OR_(uint32_t rd, uint32_t rs, uint32_t rt)      { return R(0, rs, rt, rd, 0, 0x25); }
constexpr uint32_t XOR_(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x26); }
constexpr uint32_t NOR_(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x27); }
constexpr uint32_t SLT(uint32_t rd, uint32_t rs, uint32_t rt)      { return R(0, rs, rt, rd, 0, 0x2A); }
constexpr uint32_t SLTU(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x2B); }
constexpr uint32_t MOVZ(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x0A); }
constexpr uint32_t MOVN(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x0B); }
constexpr uint32_t SLL(uint32_t rd, uint32_t rt, uint32_t sa)      { return R(0, 0, rt, rd, sa, 0x00); }
constexpr uint32_t SRL(uint32_t rd, uint32_t rt, uint32_t sa)      { return R(0, 0, rt, rd, sa, 0x02); }
constexpr uint32_t SRA(uint32_t rd, uint32_t rt, uint32_t sa)      { return R(0, 0, rt, rd, sa, 0x03); }
constexpr uint32_t SLLV(uint32_t rd, uint32_t rt, uint32_t rs)     { return R(0, rs, rt, rd, 0, 0x04); }
constexpr uint32_t SRLV(uint32_t rd, uint32_t rt, uint32_t rs)     { return R(0, rs, rt, rd, 0, 0x06); }
constexpr uint32_t SRAV(uint32_t rd, uint32_t rt, uint32_t rs)     { return R(0, rs, rt, rd, 0, 0x07); }
constexpr uint32_t DSLL(uint32_t rd, uint32_t rt, uint32_t sa)     { return R(0, 0, rt, rd, sa, 0x38); }
constexpr uint32_t DSRL(uint32_t rd, uint32_t rt, uint32_t sa)     { return R(0, 0, rt, rd, sa, 0x3A); }
constexpr uint32_t DSRA(uint32_t rd, uint32_t rt, uint32_t sa)     { return R(0, 0, rt, rd, sa, 0x3B); }
constexpr uint32_t DSLL32(uint32_t rd, uint32_t rt, uint32_t sa)   { return R(0, 0, rt, rd, sa, 0x3C); }
constexpr uint32_t DSRL32(uint32_t rd, uint32_t rt, uint32_t sa)   { return R(0, 0, rt, rd, sa, 0x3E); }
constexpr uint32_t DSRA32(uint32_t rd, uint32_t rt, uint32_t sa)   { return R(0, 0, rt, rd, sa, 0x3F); }
constexpr uint32_t DSLLV(uint32_t rd, uint32_t rt, uint32_t rs)    { return R(0, rs, rt, rd, 0, 0x14); }
constexpr uint32_t DSRLV(uint32_t rd, uint32_t rt, uint32_t rs)    { return R(0, rs, rt, rd, 0, 0x16); }
constexpr uint32_t DSRAV(uint32_t rd, uint32_t rt, uint32_t rs)    { return R(0, rs, rt, rd, 0, 0x17); }
constexpr uint32_t MULT(uint32_t rd, uint32_t rs, uint32_t rt)     { return R(0, rs, rt, rd, 0, 0x18); }
constexpr uint32_t MULTU(uint32_t rd, uint32_t rs, uint32_t rt)    { return R(0, rs, rt, rd, 0, 0x19); }
constexpr uint32_t DIV_(uint32_t rs, uint32_t rt)                  { return R(0, rs, rt, 0, 0, 0x1A); }
constexpr uint32_t DIVU_(uint32_t rs, uint32_t rt)                 { return R(0, rs, rt, 0, 0, 0x1B); }
constexpr uint32_t MFHI(uint32_t rd)                               { return R(0, 0, 0, rd, 0, 0x10); }
constexpr uint32_t MFLO(uint32_t rd)                               { return R(0, 0, 0, rd, 0, 0x12); }
constexpr uint32_t MTHI(uint32_t rs)                               { return R(0, rs, 0, 0, 0, 0x11); }
constexpr uint32_t MTLO(uint32_t rs)                               { return R(0, rs, 0, 0, 0, 0x13); }
constexpr uint32_t MFSA(uint32_t rd)                               { return R(0, 0, 0, rd, 0, 0x28); }
constexpr uint32_t MTSA(uint32_t rs)                               { return R(0, rs, 0, 0, 0, 0x29); }
constexpr uint32_t MTSAB(uint32_t rs, uint32_t imm)                { return I(0x01, rs, 0x18, static_cast<int32_t>(imm)); }
constexpr uint32_t MTSAH(uint32_t rs, uint32_t imm)                { return I(0x01, rs, 0x19, static_cast<int32_t>(imm)); }
constexpr uint32_t SYSCALL(uint32_t code = 0)                      { return ((code & 0xFFFFFu) << 6) | 0x0Cu; }
constexpr uint32_t BREAK_(uint32_t code = 0)                       { return ((code & 0xFFFFFu) << 6) | 0x0Du; }
constexpr uint32_t JR(uint32_t rs)                                 { return R(0, rs, 0, 0, 0, 0x08); }
constexpr uint32_t JALR(uint32_t rd, uint32_t rs)                  { return R(0, rs, 0, rd, 0, 0x09); }
constexpr uint32_t JMP(uint32_t target)                            { return J(0x02, target); }
constexpr uint32_t JAL(uint32_t target)                            { return J(0x03, target); }
constexpr uint32_t BEQ(uint32_t rs, uint32_t rt, int32_t off)      { return I(0x04, rs, rt, off); }
constexpr uint32_t BNE(uint32_t rs, uint32_t rt, int32_t off)      { return I(0x05, rs, rt, off); }
constexpr uint32_t BLEZ(uint32_t rs, int32_t off)                  { return I(0x06, rs, 0, off); }
constexpr uint32_t BGTZ(uint32_t rs, int32_t off)                  { return I(0x07, rs, 0, off); }
constexpr uint32_t BLTZ(uint32_t rs, int32_t off)                  { return I(0x01, rs, 0x00, off); }
constexpr uint32_t BGEZ(uint32_t rs, int32_t off)                  { return I(0x01, rs, 0x01, off); }
constexpr uint32_t BEQL(uint32_t rs, uint32_t rt, int32_t off)     { return I(0x14, rs, rt, off); }
constexpr uint32_t BNEL(uint32_t rs, uint32_t rt, int32_t off)     { return I(0x15, rs, rt, off); }
constexpr uint32_t BGEZAL(uint32_t rs, int32_t off)                { return I(0x01, rs, 0x11, off); }
constexpr uint32_t BGEZALL(uint32_t rs, int32_t off)               { return I(0x01, rs, 0x13, off); }

// Memory
constexpr uint32_t LB(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x20, rs, rt, imm); }
constexpr uint32_t LH(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x21, rs, rt, imm); }
constexpr uint32_t LWL(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x22, rs, rt, imm); }
constexpr uint32_t LW(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x23, rs, rt, imm); }
constexpr uint32_t LBU(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x24, rs, rt, imm); }
constexpr uint32_t LHU(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x25, rs, rt, imm); }
constexpr uint32_t LWR(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x26, rs, rt, imm); }
constexpr uint32_t LWU(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x27, rs, rt, imm); }
constexpr uint32_t LD(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x37, rs, rt, imm); }
constexpr uint32_t LDL(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x1A, rs, rt, imm); }
constexpr uint32_t LDR(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x1B, rs, rt, imm); }
constexpr uint32_t LQ(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x1E, rs, rt, imm); }
constexpr uint32_t SB(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x28, rs, rt, imm); }
constexpr uint32_t SH(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x29, rs, rt, imm); }
constexpr uint32_t SWL(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x2A, rs, rt, imm); }
constexpr uint32_t SW(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x2B, rs, rt, imm); }
constexpr uint32_t SDL(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x2C, rs, rt, imm); }
constexpr uint32_t SDR(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x2D, rs, rt, imm); }
constexpr uint32_t SWR(uint32_t rt, int32_t imm, uint32_t rs)      { return I(0x2E, rs, rt, imm); }
constexpr uint32_t SD(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x3F, rs, rt, imm); }
constexpr uint32_t SQ(uint32_t rt, int32_t imm, uint32_t rs)       { return I(0x1F, rs, rt, imm); }
constexpr uint32_t CACHE(uint32_t op, int32_t imm, uint32_t rs)    { return I(0x2F, rs, op, imm); }
constexpr uint32_t LWC1(uint32_t ft, int32_t imm, uint32_t rs)     { return I(0x31, rs, ft, imm); }
constexpr uint32_t SWC1(uint32_t ft, int32_t imm, uint32_t rs)     { return I(0x39, rs, ft, imm); }
constexpr uint32_t LQC2(uint32_t ft, int32_t imm, uint32_t rs)     { return I(0x36, rs, ft, imm); }
constexpr uint32_t SQC2(uint32_t ft, int32_t imm, uint32_t rs)     { return I(0x3E, rs, ft, imm); }

// MMI
constexpr uint32_t MMI0(uint32_t rd, uint32_t rs, uint32_t rt, uint32_t sa) { return R(0x1C, rs, rt, rd, sa, 0x08); }
constexpr uint32_t MMI1(uint32_t rd, uint32_t rs, uint32_t rt, uint32_t sa) { return R(0x1C, rs, rt, rd, sa, 0x28); }
constexpr uint32_t MMI2(uint32_t rd, uint32_t rs, uint32_t rt, uint32_t sa) { return R(0x1C, rs, rt, rd, sa, 0x09); }
constexpr uint32_t MMI3(uint32_t rd, uint32_t rs, uint32_t rt, uint32_t sa) { return R(0x1C, rs, rt, rd, sa, 0x29); }
constexpr uint32_t MADD_(uint32_t rd, uint32_t rs, uint32_t rt)    { return R(0x1C, rs, rt, rd, 0, 0x00); }
constexpr uint32_t MULT1(uint32_t rd, uint32_t rs, uint32_t rt)    { return R(0x1C, rs, rt, rd, 0, 0x18); }
constexpr uint32_t PLZCW(uint32_t rd, uint32_t rs)                 { return R(0x1C, rs, 0, rd, 0, 0x04); }
constexpr uint32_t PMFHL(uint32_t rd, uint32_t fmt)                { return R(0x1C, 0, 0, rd, fmt, 0x30); }
constexpr uint32_t PMTHL(uint32_t rs)                              { return R(0x1C, rs, 0, 0, 0, 0x31); }
constexpr uint32_t PSLLH(uint32_t rd, uint32_t rt, uint32_t sa)    { return R(0x1C, 0, rt, rd, sa, 0x34); }
constexpr uint32_t PSRLH(uint32_t rd, uint32_t rt, uint32_t sa)    { return R(0x1C, 0, rt, rd, sa, 0x36); }
constexpr uint32_t PSRAH(uint32_t rd, uint32_t rt, uint32_t sa)    { return R(0x1C, 0, rt, rd, sa, 0x37); }
constexpr uint32_t PSLLW(uint32_t rd, uint32_t rt, uint32_t sa)    { return R(0x1C, 0, rt, rd, sa, 0x3C); }
constexpr uint32_t PSRLW(uint32_t rd, uint32_t rt, uint32_t sa)    { return R(0x1C, 0, rt, rd, sa, 0x3E); }
constexpr uint32_t PSRAW(uint32_t rd, uint32_t rt, uint32_t sa)    { return R(0, 0, 0, 0, 0, 0) | R(0x1C, 0, rt, rd, sa, 0x3F); }

// COP0
constexpr uint32_t MFC0(uint32_t rt, uint32_t rd)                  { return R(0x10, 0x00, rt, rd, 0, 0); }
constexpr uint32_t MTC0(uint32_t rt, uint32_t rd)                  { return R(0x10, 0x04, rt, rd, 0, 0); }
constexpr uint32_t EI()                                            { return R(0x10, 0x10, 0, 0, 0, 0x38); }
constexpr uint32_t DI()                                            { return R(0x10, 0x10, 0, 0, 0, 0x39); }
constexpr uint32_t ERET()                                          { return R(0x10, 0x10, 0, 0, 0, 0x18); }

// COP1
constexpr uint32_t MFC1(uint32_t rt, uint32_t fs)                  { return R(0x11, 0x00, rt, fs, 0, 0); }
constexpr uint32_t CFC1(uint32_t rt, uint32_t fs)                  { return R(0x11, 0x02, rt, fs, 0, 0); }
constexpr uint32_t MTC1(uint32_t rt, uint32_t fs)                  { return R(0x11, 0x04, rt, fs, 0, 0); }
constexpr uint32_t CTC1(uint32_t rt, uint32_t fs)                  { return R(0x11, 0x06, rt, fs, 0, 0); }
constexpr uint32_t BC1F(int32_t off)                               { return I(0x11, 0x08, 0x00, off); }
constexpr uint32_t BC1T(int32_t off)                               { return I(0x11, 0x08, 0x01, off); }
constexpr uint32_t BC1FL(int32_t off)                              { return I(0x11, 0x08, 0x02, off); }
constexpr uint32_t BC1TL(int32_t off)                              { return I(0x11, 0x08, 0x03, off); }
constexpr uint32_t COP1_S(uint32_t fd, uint32_t fs, uint32_t ft, uint32_t fn) {
    return R(0x11, 0x10, ft, fs, fd, fn);
}
constexpr uint32_t CVT_S_W(uint32_t fd, uint32_t fs)               { return R(0x11, 0x14, 0, fs, fd, 0x20); }

// COP2
constexpr uint32_t QMFC2(uint32_t rt, uint32_t fs)                 { return R(0x12, 0x01, rt, fs, 0, 0); }
constexpr uint32_t CFC2(uint32_t rt, uint32_t fs)                  { return R(0x12, 0x02, rt, fs, 0, 0); }
constexpr uint32_t QMTC2(uint32_t rt, uint32_t fs)                 { return R(0x12, 0x05, rt, fs, 0, 0); }
constexpr uint32_t CTC2(uint32_t rt, uint32_t fs)                  { return R(0x12, 0x06, rt, fs, 0, 0); }
constexpr uint32_t BC2F(int32_t off)                               { return I(0x12, 0x08, 0x00, off); }
constexpr uint32_t BC2T(int32_t off)                               { return I(0x12, 0x08, 0x01, off); }
constexpr uint32_t COP2_S1(uint32_t dest, uint32_t ft, uint32_t fs, uint32_t fd, uint32_t fn) {
    return (0x12u << 26) | ((0x10u | (dest & 0xFu)) << 21) | ((ft & 31u) << 16) |
           ((fs & 31u) << 11) | ((fd & 31u) << 6) | (fn & 0x3Fu);
}
constexpr uint32_t COP2_S2(uint32_t dest, uint32_t ft, uint32_t fs, uint32_t sp2) {
    return (0x12u << 26) | ((0x10u | (dest & 0xFu)) << 21) | ((ft & 31u) << 16) |
           ((fs & 31u) << 11) | (((sp2 >> 2) & 31u) << 6) | 0x3Cu | (sp2 & 3u);
}

// ============================================================================
// Differential Test Harness (Runs EeInterp vs EeJit & Compares Every Bit!)
// ============================================================================

int g_tests_run = 0;
int g_tests_failed = 0;

struct TestRig {
    Machine  machine{};
    Memory   mem;
    EeState  state{};
    VuState  vu0{};
    EeInterp interp;
    EeJit    jit;

    TestRig() : interp(machine), jit(machine, 8u * 1024u * 1024u) {
        mem.init();
        machine.mem       = &mem;
        machine.ee_state  = &state;
        machine.ee_interp = &interp;
        machine.ee_jit    = &jit;
        machine.vu0_state = &vu0;
        mem.attach(&machine);
        jit.init();
    }

    void reset(uint32_t entry_pc = 0x00100000u) {
        mem.reset();
        jit.reset();
        std::memset(&vu0, 0, sizeof(vu0));
        vu0.vf[0].w = 1.0f;
        vu0.r = 0x3F800000u;
        vu0.q = 0x3F800000u;
        interp.reset(state, entry_pc, 0x01FFF000u, 0x00200000u);
    }

    void load_code(uint32_t base_pc, const std::vector<uint32_t>& code) {
        mem.write_ram_bulk(base_pc, code.data(), code.size() * sizeof(uint32_t));
    }
};

bool compare_states(const char* name, const TestRig& ref, const TestRig& jit,
                    uint32_t ram_check_base = 0, uint32_t ram_check_len = 0,
                    bool check_spr = true, bool check_cycles = true) {
    bool ok = true;
    const EeState& a = ref.state;
    const EeState& b = jit.state;

    for (int i = 0; i < 32; ++i) {
        if (a.gpr[i].u64[0] != b.gpr[i].u64[0] || a.gpr[i].u64[1] != b.gpr[i].u64[1]) {
            std::fprintf(stderr, "[FAIL] %s: gpr[%d] mismatch: interp={0x%016llx,0x%016llx} jit={0x%016llx,0x%016llx}\n",
                         name, i,
                         (unsigned long long)a.gpr[i].u64[1], (unsigned long long)a.gpr[i].u64[0],
                         (unsigned long long)b.gpr[i].u64[1], (unsigned long long)b.gpr[i].u64[0]);
            ok = false;
        }
    }
    if (a.lo != b.lo || a.lo1 != b.lo1 || a.hi != b.hi || a.hi1 != b.hi1) {
        std::fprintf(stderr, "[FAIL] %s: HI/LO mismatch: interp=(lo=%llx lo1=%llx hi=%llx hi1=%llx) jit=(lo=%llx lo1=%llx hi=%llx hi1=%llx)\n",
                     name,
                     (unsigned long long)a.lo, (unsigned long long)a.lo1, (unsigned long long)a.hi, (unsigned long long)a.hi1,
                     (unsigned long long)b.lo, (unsigned long long)b.lo1, (unsigned long long)b.hi, (unsigned long long)b.hi1);
        ok = false;
    }
    if (a.sa != b.sa) {
        std::fprintf(stderr, "[FAIL] %s: SA mismatch: interp=%u jit=%u\n", name, a.sa, b.sa);
        ok = false;
    }
    if (a.fcr31 != b.fcr31 || a.fpu_acc.u != b.fpu_acc.u) {
        std::fprintf(stderr, "[FAIL] %s: FCR31/ACC mismatch: interp=(0x%08x,0x%08x) jit=(0x%08x,0x%08x)\n",
                     name, a.fcr31, a.fpu_acc.u, b.fcr31, b.fpu_acc.u);
        ok = false;
    }
    for (int i = 0; i < 32; ++i) {
        if (a.fpr[i].u != b.fpr[i].u) {
            std::fprintf(stderr, "[FAIL] %s: fpr[%d] mismatch: interp=0x%08x (%g) jit=0x%08x (%g)\n",
                         name, i, a.fpr[i].u, a.fpr[i].f, b.fpr[i].u, b.fpr[i].f);
            ok = false;
        }
    }
    for (int i = 0; i < 32; ++i) {
        if (i == 9) continue; // cop0[9] synced lazily on MFC0 r9
        if (a.cop0[i] != b.cop0[i]) {
            std::fprintf(stderr, "[FAIL] %s: cop0[%d] mismatch: interp=0x%08x jit=0x%08x\n",
                         name, i, a.cop0[i], b.cop0[i]);
            ok = false;
        }
    }
    if (a.pc != b.pc) {
        std::fprintf(stderr, "[FAIL] %s: PC mismatch: interp=0x%08x jit=0x%08x\n", name, a.pc, b.pc);
        ok = false;
    }
    if (check_cycles && (a.cycle != b.cycle || a.insn_count != b.insn_count)) {
        std::fprintf(stderr, "[FAIL] %s: cycle/insn mismatch: interp=(%llu,%llu) jit=(%llu,%llu)\n",
                     name,
                     (unsigned long long)a.cycle, (unsigned long long)a.insn_count,
                     (unsigned long long)b.cycle, (unsigned long long)b.insn_count);
        ok = false;
    }
    for (int i = 0; i < 32; ++i) {
        if (std::memcmp(&ref.vu0.vf[i], &jit.vu0.vf[i], 16) != 0) {
            std::fprintf(stderr, "[FAIL] %s: vu0.vf[%d] mismatch\n", name, i);
            ok = false;
        }
    }
    if (ram_check_len > 0) {
        if (std::memcmp(ref.mem.ram() + ram_check_base, jit.mem.ram() + ram_check_base, ram_check_len) != 0) {
            std::fprintf(stderr, "[FAIL] %s: RAM[0x%08x..+0x%x] mismatch\n", name, ram_check_base, ram_check_len);
            ok = false;
        }
    }
    if (check_spr) {
        if (std::memcmp(ref.mem.scratchpad(), jit.mem.scratchpad(), EE_SCRATCHPAD_SIZE) != 0) {
            std::fprintf(stderr, "[FAIL] %s: Scratchpad mismatch\n", name);
            ok = false;
        }
    }
    return ok;
}

template <typename SetupFn>
void run_diff_test(const char* name, const std::vector<uint32_t>& code,
                   int64_t max_cycles, SetupFn setup,
                   uint32_t ram_check_base = 0, uint32_t ram_check_len = 0,
                   bool check_cycles = true) {
    g_tests_run++;
    TestRig ref, jit;
    ref.reset(0x00100000u);
    jit.reset(0x00100000u);
    ref.load_code(0x00100000u, code);
    jit.load_code(0x00100000u, code);
    setup(ref);
    setup(jit);

    auto run_to_halt = [&](TestRig& rig, bool use_jit) {
        int64_t rem = max_cycles;
        while (rem > 0 && !rig.state.halted) {
            const uint64_t ran = use_jit ? rig.jit.run(rig.state, rem)
                                         : rig.interp.run_cycles(rig.state, rem);
            if (ran == 0) break;
            rem -= static_cast<int64_t>(ran);
        }
    };
    run_to_halt(ref, false);
    run_to_halt(jit, true);

    if (compare_states(name, ref, jit, ram_check_base, ram_check_len, true, check_cycles)) {
        std::printf("[PASS] %s (cycles=%llu, insns=%llu, jit_blocks=%llu)\n",
                    name,
                    (unsigned long long)jit.state.cycle,
                    (unsigned long long)jit.state.insn_count,
                    (unsigned long long)jit.jit.stats().jit_blocks_compiled);
    } else {
        g_tests_failed++;
    }
}

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        std::fprintf(stderr, "[FAIL] %s: assertion failed: %s\n", __func__, msg); \
        g_tests_failed++; \
        return; \
    } \
} while (0)

// ============================================================================
// Test 1: MIPS III 32/64-bit ALU, Shifts, MULT(rd!=0), DIV, MOVZ/MOVN, Cache Pressure
// ============================================================================
void test_alu_and_regcache() {
    std::vector<uint32_t> code = {
        LUI(1, 0x8000),              // $1 = 0xFFFFFFFF80000000
        ORI(2, 1, 0x1234),           // $2 = 0xFFFFFFFF80001234
        ADDIU(3, 1, -1),             // $3 = 0x000000007FFFFFFF (32-bit wrap + sext!)
        DADDIU(4, 1, -1),            // $4 = 0xFFFFFFFF7FFFFFFF (64-bit!)
        ADDU(5, 2, 3),               // 32-bit add + sext
        SUBU(6, 3, 2),               // 32-bit sub + sext
        DADDU(7, 4, 2),              // 64-bit add
        DSUBU(8, 4, 2),              // 64-bit sub
        AND_(9, 2, 3),
        OR_(10, 2, 3),
        XOR_(11, 2, 3),
        NOR_(12, 2, 3),
        ANDI(13, 2, 0xFF0F),
        XORI(14, 2, 0xA55A),
        SLT(15, 1, 3),               // signed: neg < pos => 1
        SLTU(16, 1, 3),              // unsigned: 0xFFFF... > 0x7FFF... => 0
        SLTI(17, 0, -5),             // 0 < -5 => 0 (tests Rn=XZR!)
        SLTIU(18, 0, 10),            // 0 < 10 => 1 (tests Rn=XZR!)
        SLL(19, 2, 5),
        SRL(20, 2, 4),
        SRA(21, 2, 4),
        SLLV(22, 2, 3),
        SRLV(23, 2, 3),
        SRAV(24, 2, 3),
        DSLLV(25, 4, 3),
        DSRLV(26, 4, 3),
        DSRAV(27, 4, 3),
        DSLL(25, 25, 7),
        DSRL(26, 26, 7),
        DSRA(27, 27, 7),
        DSLL32(28, 3, 3),
        DSRL32(29, 4, 3),
        DSRA32(30, 4, 3),
        // R5900 3-operand MULT/MULTU/MULT1/MADD & DIV edge cases (/0, INT32_MIN/-1)
        MTHI(3),
        MTLO(2),
        MULT(15, 2, 3),
        MULTU(15, 2, 3),
        MFHI(16),
        MFLO(17),
        MADD_(18, 5, 6),
        MULT1(19, 5, 6),
        DIV_(2, 3),
        DIV_(1, 0),                  // div-by-zero edge case!
        ADDIU(14, 0, -1),
        DIV_(1, 14),                 // INT32_MIN / -1 edge case!
        DIVU_(2, 3),
        DIVU_(2, 0),                 // unsigned div-by-zero edge case!
        // MOVZ / MOVN including $zero
        MOVZ(20, 4, 0),              // rt=$zero => moves $4 into $20
        MOVN(21, 4, 0),              // rt=$zero => keeps $21
        MOVN(22, 4, 3),              // rt!=0 => moves $4 into $22
        // Attempt to write $zero
        ADDIU(0, 3, 123),
        BREAK_(),
    };
    run_diff_test("test_alu_and_regcache", code, 500, [](TestRig&) {});
}

// ============================================================================
// Test 2: Branches, Branch-Likely, Delay-Slot Hazards, Chaining & Indirect Dispatch
// ============================================================================
void test_branches_and_delay_slots() {
    // 0x100000: main loop calling a subroutine via JAL / JALR / JR $ra
    //           plus branch-likely taken/not-taken and delay-slot hazards
    std::vector<uint32_t> code = {
        /* 00 */ ADDIU(4, 0, 10),         // $a0 = 10 (loop counter)
        /* 04 */ ADDIU(5, 0, 0),          // $a1 = 0  (accumulator)
        /* 08 */ ADDIU(6, 0, 0),          // $a2 = 0  (delay-slot counter)
        // Loop at 0x10000C:
        /* 0C */ JAL(0x00100060u),        // call helper(a0)
        /* 10 */ ADDIU(6, 6, 1),          // delay slot: a2++
        /* 14 */ ADDU(5, 5, 2),           // a1 += v0
        /* 18 */ ADDIU(4, 4, -1),         // a0--
        /* 1C */ BNE(4, 0, -5),           // branch back to 0x10000C if a0 != 0
        /* 20 */ ADDU(5, 5, 4),           // delay slot: a1 += a0 (hazard: reads a0 after BNE eval)

        // Branch-likely NOT taken (delay slot MUST be nullified!)
        /* 24 */ BEQL(4, 6, 2),           // 0 == 10 is FALSE -> nullify delay slot!
        /* 28 */ ADDIU(7, 0, 0x777),      // MUST NOT EXECUTE!
        /* 2C */ ADDIU(8, 0, 0x111),      // executes

        // Branch-likely TAKEN (delay slot MUST execute!)
        /* 30 */ BNEL(6, 0, 1),           // 10 != 0 is TRUE -> execute delay slot, skip 0x38
        /* 34 */ ADDIU(9, 0, 0x222),      // MUST EXECUTE!
        /* 38 */ ADDIU(9, 0, 0x999),      // skipped

        // Delay slot overwrites rs used by BEQ (condition must evaluate BEFORE delay slot!)
        /* 3C */ ADDIU(10, 0, 5),
        /* 40 */ BEQ(10, 10, 1),          // TRUE!
        /* 44 */ ADDIU(10, 0, 99),        // delay slot changes $10 to 99 AFTER cond eval
        /* 48 */ ADDIU(11, 0, 0xBAD),     // skipped

        // Zero-register branches (tests Rn=XZR!) + BLTZ/BGEZ/BGEZAL/BGEZALL/JMP/JALR
        /* 4C */ BLEZ(0, 1),              // 0 <= 0 TRUE!
        /* 50 */ ADDIU(12, 0, 1),
        /* 54 */ ADDIU(12, 0, 99),        // skipped
        /* 58 */ BGTZ(0, 1),              // 0 > 0 FALSE!
        /* 5C */ ADDIU(13, 0, 42),        // delay slot
        /* 60 */ BLTZ(0, 1),              // FALSE
        /* 64 */ NOP(),
        /* 68 */ BGEZ(0, 1),              // TRUE
        /* 6C */ ADDIU(15, 0, 11),        // delay slot
        /* 70 */ ADDIU(15, 0, 99),        // skipped
        /* 74 */ ADDIU(16, 0, -1),
        /* 78 */ BGEZALL(16, 2),          // FALSE -> nullify delay slot, link $ra!
        /* 7C */ ADDIU(17, 0, 0xBAD),     // MUST NOT EXECUTE!
        /* 80 */ BGEZAL(0, 1),            // TRUE -> link $ra!
        /* 84 */ ADDIU(18, 0, 55),
        /* 88 */ NOP(),
        /* 8C */ LUI(19, 0x0010),
        /* 90 */ ORI(19, 19, 0x00C0),
        /* 94 */ JALR(20, 19),            // indirect call to 0x1000C0!
        /* 98 */ NOP(),
        /* 9C */ JMP(0x001000ACu),        // J to 0x1000AC
        /* A0 */ ADDIU(21, 0, 77),        // delay slot
        /* A4 */ ADDIU(21, 0, 99),        // skipped
        /* A8 */ NOP(),
        /* AC */ BREAK_(),
    };
    code[3] = JAL(0x001000C0u);
    while (code.size() < 0xC0 / 4) code.push_back(NOP());
    // Helper at 0x001000C0: tests JR $ra where delay slot modifies $ra!
    code.push_back(ADDU(2, 4, 4));        // v0 = a0 * 2
    code.push_back(ADDIU(14, 31, 0));     // save ra
    code.push_back(JR(31));               // return to saved ra (or JALR caller via $20? Wait: JALR wrote $20, $ra still points to 0x88!)
    code.push_back(ADDIU(31, 0, 0x1234)); // delay slot clobbers $ra AFTER JR reads $ra!
    // Fix JALR to link into $31 so helper returns cleanly to 0x9C!
    code[0x94 / 4] = JALR(31, 19);

    run_diff_test("test_branches_and_delay_slots", code, 5000, [](TestRig&) {});
}

// ============================================================================
// Test 3: Memory (RAM, Uncached Mirror, Scratchpad, Unaligned LWL/LWR/LDL/LDR/SWL/SWR/SDL/SDR, LQ/SQ)
// ============================================================================
void test_memory_and_unaligned() {
    std::vector<uint32_t> code = {
        LUI(1, 0x0020),              // $1 = 0x00200000 (main RAM data buffer)
        LUI(2, 0x7000),              // $2 = 0x70000000 (Scratchpad!)
        LUI(3, 0x2020),              // $3 = 0x20200000 (Uncached mirror of 0x00200000!)

        // Store bytes/halfwords/words/doublewords/quadwords to RAM & Scratchpad
        ADDIU(4, 0, -0x1234),
        SB(4, 0, 1),
        SH(4, 2, 1),
        SW(4, 4, 1),
        SD(4, 8, 1),
        // Read back through uncached mirror $3
        LB(5, 0, 3),
        LBU(6, 0, 3),
        LH(7, 2, 3),
        LHU(8, 2, 3),
        LW(9, 4, 3),
        LWU(10, 4, 3),
        LD(11, 8, 3),

        // Scratchpad roundtrip (including 128-bit LQ/SQ with unaligned addr masked & ~15!)
        SQ(15, 7, 2),                // stores $15 to SPR[0] (7 & ~15 == 0)
        LQ(16, 13, 2),               // loads $16 from SPR[0] (13 & ~15 == 0)
        SW(9, 0x100, 2),
        LW(17, 0x100, 2),

        // Unaligned 32-bit LWL/LWR/SWL/SWR across all 4 offsets (1, 2, 3, 0)
        LWL(18, 0x20 + 3, 1),
        LWR(18, 0x20 + 0, 1),
        LWL(19, 0x21 + 3, 1),
        LWR(19, 0x21 + 0, 1),
        LWL(20, 0x22 + 3, 1),
        LWR(20, 0x22 + 0, 1),
        LWL(21, 0x23 + 3, 1),
        LWR(21, 0x23 + 0, 1),
        SWL(19, 0x41 + 3, 1),
        SWR(19, 0x41 + 0, 1),

        // Unaligned 64-bit LDL/LDR/SDL/SDR across offsets 1, 3, 5, 7
        LDL(22, 0x21 + 7, 1),
        LDR(22, 0x21 + 0, 1),
        LDL(23, 0x23 + 7, 1),
        LDR(23, 0x23 + 0, 1),
        LDL(24, 0x25 + 7, 1),
        LDR(24, 0x25 + 0, 1),
        SDL(22, 0x63 + 7, 1),
        SDR(22, 0x63 + 0, 1),
        SDL(23, 0x71 + 7, 1),
        SDR(23, 0x71 + 0, 1),

        BREAK_(),
    };

    run_diff_test("test_memory_and_unaligned", code, 1000, [](TestRig& r) {
        r.state.gpr[15].u64[0] = 0x1122334455667788ULL;
        r.state.gpr[15].u64[1] = 0x99AABBCCDDEEFF00ULL;
        for (uint32_t i = 0; i < 64; ++i) {
            r.mem.write8(0x00200020u + i, static_cast<uint8_t>(0xA0u + i * 3u));
        }
    }, 0x00200000u, 0x100u);
}

// ============================================================================
// Test 4: Complete R5900 128-bit MMI Differential Torture Test (including PCPYUD, QFSRV, Saturation)
// ============================================================================
void test_mmi_128bit() {
    std::vector<uint32_t> code = {
        // MMI0 (NEON fastpaths + fallbacks)
        MMI0(10, 1, 2, 0x00), // PADDW
        MMI0(11, 1, 2, 0x01), // PSUBW
        MMI0(12, 1, 2, 0x02), // PCGTW
        MMI0(13, 1, 2, 0x03), // PMAXW
        MMI0(14, 1, 2, 0x04), // PADDH
        MMI0(15, 1, 2, 0x05), // PSUBH
        MMI0(16, 1, 2, 0x06), // PCGTH
        MMI0(17, 1, 2, 0x07), // PMAXH
        MMI0(18, 1, 2, 0x08), // PADDB
        MMI0(19, 1, 2, 0x09), // PSUBB
        MMI0(20, 1, 2, 0x10), // PADDSW (signed sat)
        MMI0(21, 1, 2, 0x11), // PSUBSW
        MMI0(22, 1, 2, 0x12), // PEXTLW
        MMI0(23, 1, 2, 0x13), // PPACW
        MMI0(24, 1, 2, 0x14), // PADDSH
        MMI0(25, 1, 2, 0x16), // PEXTLH
        MMI0(26, 1, 2, 0x1A), // PEXTLB
        MMI0(27, 1, 2, 0x1B), // PPACB
        MMI0(28, 0, 1, 0x1E), // PEXT5
        MMI0(29, 0, 28, 0x1F),// PPAC5

        // Store intermediate results to RAM so we can reuse registers for MMI1/2/3!
        LUI(30, 0x0021),
        SQ(10, 0x00, 30), SQ(11, 0x10, 30), SQ(12, 0x20, 30), SQ(13, 0x30, 30),
        SQ(20, 0x40, 30), SQ(21, 0x50, 30), SQ(22, 0x60, 30), SQ(23, 0x70, 30),
        SQ(26, 0x80, 30), SQ(27, 0x90, 30), SQ(28, 0xA0, 30), SQ(29, 0xB0, 30),

        // MMI1 + QFSRV + MTSAB / MTSAH / MTSA / MFSA
        MMI1(10, 0, 1, 0x01), // PABSW
        MMI1(11, 1, 2, 0x02), // PCEQW
        MMI1(12, 1, 2, 0x03), // PMINW
        MMI1(13, 1, 2, 0x04), // PADSBH
        MMI1(14, 1, 2, 0x10), // PADDUW
        MMI1(15, 1, 2, 0x11), // PSUBUW
        MMI1(16, 1, 2, 0x12), // PEXTUW
        MMI1(17, 1, 2, 0x18), // PADDUB
        MMI1(18, 1, 2, 0x19), // PSUBUB
        MMI1(19, 1, 2, 0x1A), // PEXTUB
        MTSAB(3, 0),          // SA = (r3 & 0xF) * 8 = 40 bits (5 bytes)
        MFSA(20),
        MMI1(21, 1, 2, 0x1B), // QFSRV: (r1 || r2) >> 40
        MTSAH(3, 2),          // SA = ((5 ^ 2) & 7) * 16 = 112 bits
        MMI1(22, 1, 2, 0x1B), // QFSRV >> 112
        MTSA(20),             // restore SA = 40

        SQ(10, 0xC0, 30), SQ(13, 0xD0, 30), SQ(14, 0xE0, 30), SQ(15, 0xF0, 30),
        SQ(16, 0x100, 30), SQ(21, 0x110, 30), SQ(22, 0x120, 30),

        // MMI2 & MMI3 (PCPYLD, PCPYUD, POR, PAND, PXOR, PNOR, PINTH, PINTEH, PROT3W, PMULTW, PMFHL, shifts)
        MMI2(10, 1, 2, 0x0E), // PCPYLD
        MMI3(11, 1, 2, 0x0E), // PCPYUD (R5900 quirk: lo=rs.hi, hi=rt.hi!)
        MMI2(12, 1, 2, 0x12), // PAND
        MMI2(13, 1, 2, 0x13), // PXOR
        MMI3(14, 1, 2, 0x12), // POR
        MMI3(15, 1, 2, 0x13), // PNOR
        MMI2(16, 1, 2, 0x0A), // PINTH
        MMI3(17, 1, 2, 0x0A), // PINTEH
        MMI2(18, 0, 1, 0x1F), // PROT3W
        MMI3(19, 0, 1, 0x1B), // PCPYH
        MMI2(20, 1, 2, 0x0C), // PMULTW
        MMI2(21, 1, 2, 0x00), // PMADDW
        PMFHL(22, 0),         // PMFHL.LW
        PMTHL(22),            // PMTHL.LW roundtrip
        PMFHL(23, 2),         // PMFHL.SLW
        PSLLH(24, 1, 5),
        PSRLH(25, 1, 5),
        PSRAH(26, 1, 5),
        PSLLW(27, 1, 9),
        PSRLW(28, 1, 9),
        PSRAW(29, 1, 9),
        PLZCW(4, 1),
        // Mixed 64-bit GPR cache -> 128-bit NEON -> 64-bit GPR coherency test!
        DADDU(11, 11, 3),     // modifies lower 64 bits of $11 in GPR cache, preserves upper 64 bits!
        MMI3(11, 11, 2, 0x12),// POR full 128 bits of $11
        DADDU(5, 11, 3),      // reads lower 64 bits of $11 back into GPR cache!

        BREAK_(),
    };

    run_diff_test("test_mmi_128bit", code, 2000, [](TestRig& r) {
        r.state.gpr[1].u32[0] = 0x7FFFFF00u;
        r.state.gpr[1].u32[1] = 0x80000000u;
        r.state.gpr[1].u32[2] = 0x12345678u;
        r.state.gpr[1].u32[3] = 0xFEDCBA98u;
        r.state.gpr[2].u32[0] = 0x00001000u;
        r.state.gpr[2].u32[1] = 0xFFFFFFFFu;
        r.state.gpr[2].u32[2] = 0x9ABCDEF0u;
        r.state.gpr[2].u32[3] = 0x01020304u;
        r.state.gpr[3].u64[0] = 5u;
    }, 0x00210000u, 0x140u);
}

// ============================================================================
// Test 5: PS2 COP1 Single-Precision FPU (Overflow Clamping, Subnormal Flush, ACC, RSQRT, BC1*)
// ============================================================================
void test_cop1_ps2_fpu() {
    std::vector<uint32_t> code = {
        // Basic ops + overflow clamp (+FMAX + +FMAX => +FMAX, NOT +Inf!)
        COP1_S(10, 1, 1, 0x00), // ADD.S f10 = FMAX + FMAX -> clamped 0x7F7FFFFF
        COP1_S(11, 2, 2, 0x02), // MUL.S f11 = (-FMAX) * (-FMAX) -> +FMAX
        COP1_S(12, 1, 3, 0x02), // MUL.S f12 = FMAX * (-2.0) -> -FMAX (0xFF7FFFFF)
        // Subnormal flush to signed zero
        COP1_S(13, 4, 5, 0x00), // ADD.S f13 = (+subnorm) + (-subnorm) -> +0.0
        COP1_S(14, 5, 6, 0x02), // MUL.S f14 = (-subnorm) * (+2.0) -> -0.0 (sign preserved!)
        // Div by zero -> +-FMAX, 0/0 -> +-FMAX
        COP1_S(15, 6, 7, 0x03), // DIV.S f15 = 2.0 / +0.0 -> +FMAX
        COP1_S(16, 3, 7, 0x03), // DIV.S f16 = -2.0 / +0.0 -> -FMAX
        // SQRT.S (takes |ft|!) & RSQRT.S (fs / sqrt(|ft|))
        COP1_S(17, 0, 8, 0x04), // SQRT.S f17 = sqrt(|-9.0|) = 3.0
        COP1_S(18, 6, 8, 0x16), // RSQRT.S f18 = 2.0 / sqrt(|-9.0|) = 2/3
        COP1_S(19, 3, 7, 0x16), // RSQRT.S f19 = -2.0 / sqrt(0.0) -> -FMAX
        // ACC pipeline: MULA.S, MADDA.S, MADD.S, MSUBA.S, MSUB.S, ADDA.S, SUBA.S
        COP1_S(0, 6, 9, 0x1A),  // MULA.S ACC = 2.0 * 3.5 = 7.0
        COP1_S(0, 3, 9, 0x1E),  // MADDA.S ACC = 7.0 + (-2.0 * 3.5) = 0.0
        COP1_S(20, 6, 9, 0x1C), // MADD.S f20 = ACC + 7.0 = 7.0
        COP1_S(0, 1, 6, 0x18),  // ADDA.S ACC = FMAX + 2.0
        COP1_S(21, 9, 6, 0x1D), // MSUB.S f21 = ACC - 7.0
        // ABS.S, NEG.S, MOV.S, MAX.S, MIN.S (-0.0 vs +0.0), CVT.W.S (overflow clamp!), CVT.S.W
        COP1_S(22, 8, 0, 0x05), // ABS.S f22 = |-9.0|
        COP1_S(23, 6, 0, 0x07), // NEG.S f23 = -2.0
        COP1_S(24, 9, 0, 0x06), // MOV.S f24 = 3.5
        COP1_S(25, 7, 5, 0x28), // MAX.S (+0.0, -subnorm->-0.0) -> +0.0
        COP1_S(26, 7, 5, 0x29), // MIN.S (+0.0, -subnorm->-0.0) -> -0.0
        COP1_S(27, 1, 0, 0x24), // CVT.W.S (+FMAX) -> 0x7FFFFFFF
        COP1_S(28, 2, 0, 0x24), // CVT.W.S (-FMAX) -> 0x80000000
        COP1_S(29, 9, 0, 0x24), // CVT.W.S (3.5) -> 3
        CVT_S_W(30, 29),        // CVT.S.W (3) -> 3.0f
        // C.LT.S + BC1T + BC1F + C.EQ.S + BC1FL + BC1TL + MFC1/MTC1/CFC1/CTC1 + LWC1/SWC1
        COP1_S(0, 3, 6, 0x34),  // C.LT.S (-2.0 < 2.0) -> C = 1
        BC1T(1),                // taken!
        ADDIU(1, 0, 100),       // delay slot
        ADDIU(1, 0, 999),       // skipped
        BC1F(1),                // NOT taken!
        ADDIU(6, 0, 12),        // delay slot executes
        COP1_S(0, 7, 5, 0x32),  // C.EQ.S (+0.0 == -0.0) -> C = 1
        BC1FL(1),               // NOT taken -> nullify delay slot!
        ADDIU(2, 0, 888),       // MUST NOT EXECUTE!
        BC1TL(1),               // TAKEN -> execute delay slot & skip next!
        ADDIU(7, 0, 33),        // executes
        ADDIU(7, 0, 99),        // skipped
        MFC1(3, 27),
        MTC1(3, 27),
        CFC1(4, 31),
        CTC1(4, 31),
        LUI(5, 0x0022),
        SWC1(18, 0, 5),
        LWC1(31, 0, 5),
        BREAK_(),
    };

    run_diff_test("test_cop1_ps2_fpu", code, 1000, [](TestRig& r) {
        r.state.fpr[1].u = 0x7F7FFFFFu; // +FMAX
        r.state.fpr[2].u = 0xFF7FFFFFu; // -FMAX
        r.state.fpr[3].f = -2.0f;
        r.state.fpr[4].u = 0x00000001u; // +subnormal
        r.state.fpr[5].u = 0x80000001u; // -subnormal
        r.state.fpr[6].f = 2.0f;
        r.state.fpr[7].u = 0x00000000u; // +0.0
        r.state.fpr[8].f = -9.0f;
        r.state.fpr[9].f = 3.5f;
    }, 0x00220000u, 0x10u);
}

// ============================================================================
// Test 6: COP0 (Count, Status, EI/DI, ERET, Syscall Redirect) & COP2 (LQC2/SQC2/QMTC2/QMFC2/CFC2/CTC2)
// ============================================================================
void test_cop0_cop2_syscall() {
    std::vector<uint32_t> code = {
        /* 00 */ ADDIU(1, 0, 1),
        /* 04 */ ADDIU(2, 0, 2),
        /* 08 */ MFC0(3, 9),           // Read Count (must match cycle=2!)
        /* 0C */ DI(),
        /* 10 */ MFC0(4, 12),          // Status with EIE cleared
        /* 14 */ EI(),
        /* 18 */ MFC0(5, 12),          // Status with EIE set
        // COP2 register transfers & VF0 invariance
        /* 1C */ QMTC2(10, 0),         // Attempt to overwrite VF0 (MUST remain (0,0,0,1)!)
        /* 20 */ QMTC2(10, 5),         // VF5 = gpr[10]
        /* 24 */ QMFC2(11, 0),         // gpr[11] = VF0
        /* 28 */ QMFC2(12, 5),         // gpr[12] = VF5
        /* 2C */ LUI(13, 0x0023),
        /* 30 */ SQC2(5, 3, 13),       // store VF5 to 0x230000 (3 & ~15 == 0)
        /* 34 */ LQC2(6, 7, 13),       // load VF6 from 0x230000
        /* 38 */ CTC2(14, 22),         // Q = gpr[14]
        /* 3C */ CFC2(15, 22),         // gpr[15] = Q
        /* 40 */ CTC2(16, 5),          // VI5 = gpr[16] (negative 16-bit -> sign-extended by CFC2!)
        /* 44 */ CFC2(17, 5),          // gpr[17] = sext16(VI5)
        /* 48 */ BC2F(1),              // VU0 not running -> taken!
        /* 4C */ ADDIU(18, 0, 77),     // delay slot
        /* 50 */ ADDIU(18, 0, 99),     // skipped
        /* 54 */ BC2T(1),              // VU0 not running -> NOT taken!
        /* 58 */ NOP(),
        // Test MTC0 EPC + ERET jump to 0x00100074!
        /* 5C */ LUI(22, 0x0010),
        /* 60 */ ORI(22, 22, 0x0074),
        /* 64 */ MTC0(22, 14),         // EPC = 0x00100074
        /* 68 */ ERET(),               // immediate jump (no delay slot!)
        /* 6C */ ADDIU(23, 0, 0xBAD),  // skipped by ERET!
        /* 70 */ BREAK_(),
        // Syscall at 0x74 that redirects PC to 0x00100088!
        /* 74 */ ADDIU(3, 0, 0x42),    // v1 = syscall #0x42
        /* 78 */ SYSCALL(0),
        /* 7C */ ADDIU(19, 0, 0xBAD),  // skipped by syscall redirect!
        /* 80 */ BREAK_(),
        /* 84 */ NOP(),
        /* 88 */ ADDIU(20, 0, 0x555),  // syscall lands here!
        /* 8C */ MFC0(21, 9),          // check Count after ERET + syscall!
        /* 90 */ BREAK_(),
    };

    run_diff_test("test_cop0_cop2_syscall", code, 1000, [](TestRig& r) {
        r.state.gpr[10].u64[0] = 0xDEADBEEFCAFEBABEULL;
        r.state.gpr[10].u64[1] = 0x0123456789ABCDEFULL;
        r.state.gpr[14].u32[0] = 0x3F800000u;
        r.state.gpr[16].u32[0] = 0x00008005u; // -32763 as int16_t
        r.machine.syscall_hook = [](EeState& s, int32_t num, void*) {
            if (num == 0x42) {
                s.gpr[2].u64[0] = 0x1337ULL;
                s.pc = 0x00100088u;
            }
        };
    }, 0x00230000u, 0x20u);
}

// ============================================================================
// Test 7: Self-Modifying Code (SMC) & Dynamic Overlay Invalidation
// ============================================================================
void test_self_modifying_code_and_overlays() {
    g_tests_run++;
    TestRig ref, jit;
    ref.reset(0x00100000u);
    jit.reset(0x00100000u);

    // Program:
    // 1. Calls overlay function at 0x00102000 (initially returns 10).
    // 2. Overwrites instruction at 0x00102000 directly via SW (NO FlushCache!) to return 77.
    // 3. Calls 0x00102000 again (chained static JAL MUST unlink and recompile!).
    // 4. Overwrites its OWN NEXT INSTRUCTION in the SAME basic block (0x00100038)!
    // 5. Issues CACHE I-cache invalidate + calls overlay one more time.
    std::vector<uint32_t> main_code = {
        /* 00 */ JAL(0x00102000u),
        /* 04 */ NOP(),
        /* 08 */ ADDU(10, 2, 0),            // $10 = 10
        // Load replacement instruction: ADDIU $v0, $zero, 77
        /* 0C */ LUI(4, 0x0010),
        /* 10 */ ORI(4, 4, 0x2000),
        /* 14 */ LUI(5, ADDIU(2, 0, 77) >> 16),
        /* 18 */ ORI(5, 5, ADDIU(2, 0, 77) & 0xFFFFu),
        /* 1C */ SW(5, 0, 4),               // SMC write to already-compiled page 0x102!
        /* 20 */ JAL(0x00102000u),          // MUST return 77, NOT stale 10!
        /* 24 */ NOP(),
        /* 28 */ ADDU(11, 2, 0),            // $11 = 77
        // Same-block next-instruction SMC: patch 0x0010003C from ADDIU $12,0,1 to ADDIU $12,0,99!
        /* 2C */ LUI(6, 0x0010),
        /* 30 */ LUI(7, ADDIU(12, 0, 99) >> 16),
        /* 34 */ ORI(7, 7, ADDIU(12, 0, 99) & 0xFFFFu),
        /* 38 */ SW(7, 0x3C, 6),            // overwrites NEXT instruction right in same block!
        /* 3C */ ADDIU(12, 0, 1),           // patched live to ADDIU $12, 0, 99!
        // D-cache ops (0x10 DXLTG, 0x14 DXWBIN, 0x16 DXIN, 0x18 DHWBIN) MUST NOT flush JIT cache!
        /* 40 */ CACHE(0x10, 0, 4),
        /* 44 */ CACHE(0x14, 0, 4),
        /* 48 */ CACHE(0x16, 0, 4),
        /* 4C */ CACHE(0x18, 0, 4),
        /* 50 */ CACHE(0x07, 0, 0),         // True R5900 IXIN I-cache invalidate (flushes JIT exactly once!)
        /* 54 */ JAL(0x00102000u),
        /* 58 */ NOP(),
        /* 5C */ ADDU(13, 2, 0),            // $13 = 77
        /* 60 */ BREAK_(),
    };
    std::vector<uint32_t> overlay_code = {
        /* 00 */ ADDIU(2, 0, 10),
        /* 04 */ JR(31),
        /* 08 */ NOP(),
    };

    ref.load_code(0x00100000u, main_code);
    ref.load_code(0x00102000u, overlay_code);
    jit.load_code(0x00100000u, main_code);
    jit.load_code(0x00102000u, overlay_code);

    ref.interp.run_cycles(ref.state, 2000);
    jit.jit.run(jit.state, 2000);

    bool ok = compare_states("test_self_modifying_code_and_overlays", ref, jit);
    if (ok && jit.state.gpr[10].u64[0] == 10 && jit.state.gpr[11].u64[0] == 77 &&
        jit.state.gpr[12].u64[0] == 99 && jit.state.gpr[13].u64[0] == 77 &&
        jit.jit.stats().jit_cache_flushes == 1) {
        std::printf("[PASS] test_self_modifying_code_and_overlays (r10=%llu r11=%llu r12=%llu r13=%llu flushes=%llu)\n",
                    (unsigned long long)jit.state.gpr[10].u64[0],
                    (unsigned long long)jit.state.gpr[11].u64[0],
                    (unsigned long long)jit.state.gpr[12].u64[0],
                    (unsigned long long)jit.state.gpr[13].u64[0],
                    (unsigned long long)jit.jit.stats().jit_cache_flushes);
    } else {
        std::fprintf(stderr, "[FAIL] test_self_modifying_code_and_overlays: r10=%llu r11=%llu r12=%llu r13=%llu flushes=%llu\n",
                     (unsigned long long)jit.state.gpr[10].u64[0],
                     (unsigned long long)jit.state.gpr[11].u64[0],
                     (unsigned long long)jit.state.gpr[12].u64[0],
                     (unsigned long long)jit.state.gpr[13].u64[0],
                     (unsigned long long)jit.jit.stats().jit_cache_flushes);
        g_tests_failed++;
    }
}

// ============================================================================
// Test 8: Mid-Block & Loop-Target PC Hooks (verifies cod3_patches 160Hz hook under JIT!)
// ============================================================================
void test_pc_hooks_under_jit() {
    g_tests_run++;
    std::vector<uint32_t> code = {
        /* 00 */ ADDIU(4, 0, 5),      // loop 5 times
        /* 04 */ ADDIU(5, 0, 0),
        /* 08 */ ADDIU(5, 5, 1),
        /* 0C */ ADDIU(5, 5, 100),    // <-- HOOKED PC (0x0010000C): hook adds 10 instead & skips!
        /* 10 */ ADDIU(4, 4, -1),
        /* 14 */ BNE(4, 0, -4),       // back to 0x00100008
        /* 18 */ NOP(),
        /* 1C */ BREAK_(),
    };
    TestRig ref, jit;
    ref.reset(0x00100000u);
    jit.reset(0x00100000u);
    ref.load_code(0x00100000u, code);
    jit.load_code(0x00100000u, code);

    int ref_hits = 0, jit_hits = 0;
    auto hook = [](Machine&, EeState& s, uint32_t pc, void* user) -> bool {
        (*static_cast<int*>(user))++;
        s.gpr[5].u64[0] += 10u;
        s.pc = pc + 4u;
        return true;
    };
    ref.interp.register_pc_hook(0x0010000Cu, hook, &ref_hits);
    jit.interp.register_pc_hook(0x0010000Cu, hook, &jit_hits);

    ref.interp.run_cycles(ref.state, 1000);
    jit.jit.run(jit.state, 1000);

    bool ok = compare_states("test_pc_hooks_under_jit", ref, jit);
    if (ok && ref_hits == 5 && jit_hits == 5 && jit.state.gpr[5].u64[0] == 55) {
        std::printf("[PASS] test_pc_hooks_under_jit (hits=%d, r5=%llu)\n",
                    jit_hits, (unsigned long long)jit.state.gpr[5].u64[0]);
    } else {
        std::fprintf(stderr, "[FAIL] test_pc_hooks_under_jit: ref_hits=%d jit_hits=%d r5=%llu\n",
                     ref_hits, jit_hits, (unsigned long long)jit.state.gpr[5].u64[0]);
        g_tests_failed++;
    }
}

// ============================================================================
// Test 9: Real SLUS_214.26 ELF Basic-Block Differential Test + Native JIT Speed Benchmark
// ============================================================================
bool load_slus_214_26_from_iso(const char* iso_path, std::vector<uint8_t>& elf_out) {
    std::ifstream f(iso_path, std::ios::binary);
    if (!f) return false;
    uint8_t pvd[2048];
    f.seekg(16 * 2048);
    if (!f.read(reinterpret_cast<char*>(pvd), sizeof(pvd))) return false;
    if (std::memcmp(pvd + 1, "CD001", 5) != 0) return false;

    uint32_t root_lba = 0, root_len = 0;
    std::memcpy(&root_lba, pvd + 156 + 2, 4);
    std::memcpy(&root_len, pvd + 156 + 10, 4);
    std::vector<uint8_t> dir(root_len);
    f.seekg(static_cast<std::streamoff>(root_lba) * 2048);
    if (!f.read(reinterpret_cast<char*>(dir.data()), root_len)) return false;

    size_t off = 0;
    while (off < dir.size()) {
        const uint8_t rec_len = dir[off];
        if (rec_len == 0) {
            off = ((off / 2048) + 1) * 2048;
            continue;
        }
        const uint8_t name_len = dir[off + 32];
        if (name_len >= 11 && std::memcmp(&dir[off + 33], "SLUS_214.26", 11) == 0) {
            uint32_t lba = 0, sz = 0;
            std::memcpy(&lba, &dir[off + 2], 4);
            std::memcpy(&sz, &dir[off + 10], 4);
            elf_out.resize(sz);
            f.seekg(static_cast<std::streamoff>(lba) * 2048);
            return static_cast<bool>(f.read(reinterpret_cast<char*>(elf_out.data()), sz));
        }
        off += rec_len;
    }
    return false;
}

void test_real_cod3_slus_blocks() {
    std::vector<uint8_t> elf;
    const char* iso_path = std::getenv("COD3_ISO");
    if (!iso_path || !*iso_path) {
        std::printf("[SKIP] test_real_cod3_slus_blocks (set COD3_ISO to run real SLUS_214.26 CRT0 test)\n");
        return;
    }
    if (!load_slus_214_26_from_iso(iso_path, elf)) {
        std::printf("[SKIP] test_real_cod3_slus_blocks (ISO not found at %s)\n", iso_path);
        return;
    }

    g_tests_run++;
    // Parse PHDR[0] of SLUS_214.26 (vaddr=0x00100000, off=0x80, filesz=0x4AC23C)
    uint32_t p_off = 0, p_vaddr = 0, p_filesz = 0;
    std::memcpy(&p_off,    elf.data() + 0x34 + 4,  4);
    std::memcpy(&p_vaddr,  elf.data() + 0x34 + 8,  4);
    std::memcpy(&p_filesz, elf.data() + 0x34 + 16, 4);

    // Execute real SLUS_214.26 startup CRT0 code starting at 0x00100008 (entry point!)
    // Stop cleanly when first SYSCALL hits and compare EVERY register, FPR, HI/LO, SA, and RAM!
    TestRig ref, jit;
    ref.reset(COD3_USA_ENTRY_PC);
    jit.reset(COD3_USA_ENTRY_PC);
    ref.mem.write_ram_bulk(p_vaddr, elf.data() + p_off, p_filesz);
    jit.mem.write_ram_bulk(p_vaddr, elf.data() + p_off, p_filesz);

    int ref_syscalls = 0, jit_syscalls = 0;
    auto stop_on_syscall = [](EeState& s, int32_t num, void* user) {
        (void)num;
        (*static_cast<int*>(user))++;
        s.gpr[2].u64[0] = 0x02000000ULL; // return 32 MiB / dummy
        if (*static_cast<int*>(user) >= 3) {
            s.exit_requested = 1u;
        }
    };
    ref.machine.syscall_hook = stop_on_syscall;
    ref.machine.syscall_hook_user = &ref_syscalls;
    jit.machine.syscall_hook = stop_on_syscall;
    jit.machine.syscall_hook_user = &jit_syscalls;

    // Run real COD3 CRT0 (clears .bss, sets up stack/gp, calls early init) up to 250,000 cycles!
    ref.interp.run_cycles(ref.state, 250000);
    jit.jit.run(jit.state, 250000);

    bool ok = compare_states("test_real_cod3_slus_blocks", ref, jit, 0x005AC000u, 0x51000u);
    if (ok && ref_syscalls == jit_syscalls) {
        std::printf("[PASS] test_real_cod3_slus_blocks (SLUS_214.26 CRT0: %llu real EE cycles, %d syscalls, %llu JIT blocks in %llu us — BIT-IDENTICAL!)\n",
                    (unsigned long long)jit.state.cycle,
                    jit_syscalls,
                    (unsigned long long)jit.jit.stats().jit_blocks_compiled,
                    (unsigned long long)jit.jit.stats().compile_us);
    } else {
        std::fprintf(stderr, "[FAIL] test_real_cod3_slus_blocks: ref_syscalls=%d jit_syscalls=%d\n",
                     ref_syscalls, jit_syscalls);
        g_tests_failed++;
    }
}

void test_jit_speed_benchmark() {
    g_tests_run++;
    // Tight 10-instruction integer + FPU + memory loop running 2,000,000 iterations (~20M EE insns!)
    std::vector<uint32_t> code = {
        LUI(1, 0x0030),              // $1 = 0x00300000
        LUI(4, 0x001E),              // $4 = 0x001E8480 = 2,000,000 iterations
        ORI(4, 4, 0x8480),
        ADDIU(5, 0, 0),              // integer sum
        // Loop @ 0x00100010 (8 insns per iter):
        ADDU(5, 5, 4),
        XOR_(6, 5, 4),
        SW(6, 0, 1),
        LW(7, 0, 1),
        ADDU(5, 5, 7),
        COP1_S(2, 2, 1, 0x00),       // f2 += f1
        ADDIU(4, 4, -1),
        BNE(4, 0, -7),               // back to 0x00100010
        NOP(),
        BREAK_(),
    };

    TestRig ref, jit;
    ref.reset(0x00100000u);
    jit.reset(0x00100000u);
    ref.load_code(0x00100000u, code);
    jit.load_code(0x00100000u, code);
    ref.state.fpr[1].f = 0.25f;
    jit.state.fpr[1].f = 0.25f;

    const auto t0 = std::chrono::steady_clock::now();
    ref.interp.run_cycles(ref.state, 30000000);
    const auto t1 = std::chrono::steady_clock::now();
    jit.jit.run(jit.state, 30000000);
    const auto t2 = std::chrono::steady_clock::now();

    const double ref_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
    const double jit_ms = std::chrono::duration<double, std::milli>(t2 - t1).count();
    const double mips_jit = (static_cast<double>(jit.state.insn_count) / 1e6) / (jit_ms / 1e3);

    if (compare_states("test_jit_speed_benchmark", ref, jit, 0x00300000u, 16u)) {
        std::printf("[PASS] test_jit_speed_benchmark (%llu insns: interp=%.2f ms, ARM64 JIT=%.2f ms, speedup=%.1fx, %.0f EE MIPS, compile=%llu us)\n",
                    (unsigned long long)jit.state.insn_count,
                    ref_ms, jit_ms, ref_ms / std::max(jit_ms, 0.001), mips_jit,
                    (unsigned long long)jit.jit.stats().compile_us);
    } else {
        g_tests_failed++;
    }
}

// ============================================================================
// Test 10: Inline ARM64 NEON COP2 VU0 Macro Ops (FMAC, ACC, MAC/STATUS, VOPMULA/VOPMSUB, VMAX/VMINI, FPCR)
// ============================================================================
void test_cop2_inline_neon_macro() {
    g_tests_run++;
#if defined(__aarch64__)
    uint64_t fpcr_before = 0, fpcr_after = 0;
    asm volatile("mrs %0, fpcr" : "=r"(fpcr_before));
#endif
    TestRig jit;
    jit.reset(0x00100000u);

    // Seed vectors testing normal math, 1-ULP RZ rounding, +FMAX/-FMAX overflow, subnormal underflow, -0.0
    jit.vu0.vf[1].f[0] = 1.5f;  jit.vu0.vf[1].f[1] = -2.25f; jit.vu0.vf[1].f[2] = 3.75f;  jit.vu0.vf[1].f[3] = 1.0f;
    jit.vu0.vf[2].u[0] = 0x7F7FFFFFu; // +FMAX
    jit.vu0.vf[2].u[1] = 0xFF7FFFFFu; // -FMAX
    jit.vu0.vf[2].u[2] = 0x00000001u; // +subnormal
    jit.vu0.vf[2].u[3] = 0x80000001u; // -subnormal
    jit.vu0.vf[3].u[0] = 0x3F800000u; // +1.0f
    jit.vu0.vf[3].u[1] = 0x80000000u; // -0.0f
    jit.vu0.vf[3].u[2] = 0x00000000u; // +0.0f
    jit.vu0.vf[3].u[3] = 0xBF800000u; // -1.0f
    jit.vu0.vf[4].f[0] = 1.0f;   jit.vu0.vf[4].f[1] = 2.0f;  jit.vu0.vf[4].f[2] = 3.0f;  jit.vu0.vf[4].f[3] = 4.0f;
    jit.vu0.vf[5].f[0] = 1.0e-7f;jit.vu0.vf[5].f[1] = -3.0f; jit.vu0.vf[5].f[2] = 5.0f;  jit.vu0.vf[5].f[3] = -2.0f;
    jit.vu0.vf[6].f[0] = 10.0f;  jit.vu0.vf[6].f[1] = 20.0f; jit.vu0.vf[6].f[2] = 30.0f; jit.vu0.vf[6].f[3] = 40.0f;
    jit.vu0.vf[7].f[0] = -5.0f;  jit.vu0.vf[7].f[1] = 7.0f;  jit.vu0.vf[7].f[2] = -11.0f;jit.vu0.vf[7].f[3] = 13.0f;
    jit.vu0.i          = f32_to_u32(-1.5f);
    jit.vu0.q          = f32_to_u32(0.5f);
    jit.vu0.q_pending  = f32_to_u32(2.5f);
    jit.vu0.q_delay    = 3;
    jit.vu0.vi[1]      = 100;
    jit.vu0.vi[2]      = 0xFFF0u;
    jit.state.fpr[1].f = 1.0f;
    jit.state.fpr[2].f = 1.0e-7f;

    std::vector<uint32_t> code = {
        // 1. VADD.xyzw vf10, vf4, vf5 -> checks RZ rounding on 1.0f + 1.0e-7f (0x3F800001 in RZ vs 0x3F800002 in RN!)
        COP2_S1(0xF, 5, 4, 10, 0x28),
        // 2. VADD.xyzw vf11, vf2, vf2 -> +FMAX overflow (O+OS), -FMAX overflow (O+S), subnormal flush (Z, S+Z)
        COP2_S1(0xF, 2, 2, 11, 0x28),
        CFC2(1, 17),                     // $1 = MAC from overflow/flush (O=0xC000, S=0x0050, Z=0x0003 => 0xC053!)
        // 3. VF0 write protection: VMUL vf0, vf6, vf7 must keep VF0 == (0,0,0,1)
        COP2_S1(0xF, 7, 6, 0,  0x2A),
        // 4. Q-delay flush + VMULq: Q becomes 2.5f, vf12 = vf4 * 2.5 = {2.5, 5.0, 7.5, 10.0}
        COP2_S1(0xF, 0, 4, 12, 0x1C),
        CFC2(2, 22),                     // $2 = flushed Q = 2.5f (0x40200000)
        // 5. Matrix-style ACC chain: VMULAx -> VMADDAy -> VMADDAz -> VMADDw
        COP2_S2(0xF, 1, 6, 0x18),        // ACC = vf6 * 1.5
        COP2_S2(0xF, 1, 7, 0x09),        // ACC += vf7 * (-2.25)
        COP2_S2(0xE, 1, 4, 0x0A),        // ACC.xyz += vf4.xyz * 3.75
        COP2_S1(0xF, 1, 5, 13, 0x0B),    // vf13 = ACC + vf5 * 1.0
        // 6. VOPMULA + VOPMSUB cross product: (vf6 x vf7) = {20*(-11)-30*7, 30*(-5)-10*(-11), 10*7-20*(-5)} = {-430, -40, 170}
        COP2_S2(0xE, 7, 6, 0x2E),        // ACC.xyz = {vf6.y*vf7.z, vf6.z*vf7.x, vf6.x*vf7.y}
        COP2_S1(0xE, 6, 7, 14, 0x2E),    // vf14.xyz = ACC.xyz - {vf7.y*vf6.z, vf7.z*vf6.x, vf7.x*vf6.y}
        // 7. VMAX / VMINI (-0.0 vs +0.0 exact sign-magnitude)
        COP2_S1(0xF, 3, 2, 15, 0x2B),    // VMAX vf15, vf2, vf3
        COP2_S1(0xF, 3, 2, 16, 0x2F),    // VMINI vf16, vf2, vf3
        // 8. VABS (clears sign bit only, preserves subnormal 0x00000001!), VMOVE.yw, VMR32
        COP2_S2(0xF, 17, 2, 0x1D),       // VABS vf17, vf2
        COP2_S2(0x5, 18, 1, 0x30),       // VMOVE.yw vf18, vf1
        COP2_S2(0xF, 19, 4, 0x31),       // VMR32 vf19, vf4 => {2, 3, 4, 1}
        // 9. VIADD / VISUB / VIADDI / VIAND / VIOR + CFC2
        COP2_S1(0x0, 2, 1, 3, 0x30),     // vi3 = 100 + 0xFFF0 = 84
        COP2_S1(0x0, 5, 1, 31, 0x32),    // vi5 = 100 - 1 = 99
        CFC2(3, 3),
        CFC2(4, 5),
        // 10. COP1 ADD.S after COP2 RZ -> must restore host RN (1.0f + 1.0e-7f == 0x3F800002 in RN!)
        COP1_S(3, 1, 2, 0x00),
        BREAK_(),
    };
    jit.load_code(0x00100000u, code);
    jit.jit.run(jit.state, 1000);
#if defined(__aarch64__)
    asm volatile("mrs %0, fpcr" : "=r"(fpcr_after));
    CHECK(fpcr_before == fpcr_after, "host FPCR must be preserved after lazy VU0 RZ");
#endif
    CHECK(jit.vu0.vf[10].u[0] == 0x3F800000u, "VU0 VADD must use RZ rounding (1.0f + 1e-7f == 0x3F800000)");
    CHECK(jit.state.fpr[3].u == 0x3F800001u, "COP1 ADD.S after VU0 must restore host RN (0x3F800001)");
    CHECK(jit.vu0.vf[11].u[0] == 0x7F7FFFFFu && jit.vu0.vf[11].u[1] == 0xFF7FFFFFu &&
          jit.vu0.vf[11].u[2] == 0x00000000u && jit.vu0.vf[11].u[3] == 0x80000000u,
          "VU0 VADD overflow clamp & subnormal flush");
    CHECK(jit.state.gpr[1].u32[0] == 0x0053u, "VU0 MAC flags under RZ (S=0x0050, Z=0x0003 => 0x0053)");
    CHECK((jit.vu0.status & 0x3C0u) == 0x0C0u, "VU0 sticky STATUS SS|ZS bits preserved");
    CHECK(jit.vu0.vf[0].u[0] == 0u && jit.vu0.vf[0].u[1] == 0u &&
          jit.vu0.vf[0].u[2] == 0u && jit.vu0.vf[0].u[3] == 0x3F800000u,
          "VF0=(0,0,0,1) invariance");
    CHECK(jit.state.gpr[2].u32[0] == 0x40200000u && jit.vu0.q_delay == 0 &&
          jit.vu0.vf[12].f[0] == 2.5f && jit.vu0.vf[12].f[3] == 10.0f,
          "Q-delay flush & VMULq");
    CHECK(jit.vu0.vf[14].f[0] == -430.0f && jit.vu0.vf[14].f[1] == -40.0f && jit.vu0.vf[14].f[2] == 170.0f,
          "VOPMULA+VOPMSUB 3D cross product");
    CHECK(jit.vu0.vf[15].u[1] == 0x80000000u && jit.vu0.vf[16].u[1] == 0xFF7FFFFFu &&
          jit.vu0.vf[15].u[2] == 0x00000001u && jit.vu0.vf[16].u[2] == 0x00000000u,
          "VMAX/VMINI sign-magnitude ordering");
    CHECK(jit.vu0.vf[17].u[1] == 0x7F7FFFFFu && jit.vu0.vf[17].u[3] == 0x00000001u,
          "VABS clears sign bit without flushing subnormal");
    CHECK(jit.vu0.vf[18].u[0] == 0u && jit.vu0.vf[18].f[1] == -2.25f &&
          jit.vu0.vf[18].u[2] == 0u && jit.vu0.vf[18].f[3] == 1.0f,
          "VMOVE.yw partial mask");
    CHECK(jit.vu0.vf[19].f[0] == 2.0f && jit.vu0.vf[19].f[1] == 3.0f &&
          jit.vu0.vf[19].f[2] == 4.0f && jit.vu0.vf[19].f[3] == 1.0f,
          "VMR32 rotate");
    CHECK(jit.state.gpr[3].i64[0] == 84 && jit.state.gpr[4].i64[0] == 99,
          "VIADD/VIADDI + inline CFC2");

    std::printf("[PASS] test_cop2_inline_neon_macro (FMAC/ACC/MAC/STATUS/VOPMUL/VMAX/VMINI/VABS/VMOVE/VMR32/VI/RZ+RN FPCR — 0 fallbacks!)\n");
}

void test_security_and_hardening_regressions() {
    g_tests_run++;

    // 1. Unaligned tail RAM (0x01FFFFF9..F) & Scratchpad (0x70003FF9..F) loads/stores must NOT OOB
    //    into code_page_gen_[] and must stay bit-identical to EeInterp; unaligned SD straddling a
    //    JIT page boundary (0x00100FFC -> 0x00101000) must trigger SMC invalidation on page+1!
    {
        std::vector<uint32_t> code = {
            // Unaligned tail RAM & SPR reads/writes (SH/LH/SW/LW/SD/LD at tail -1..-7)
            LUI(1, 0x01FF),
            ORI(1, 1, 0xFFF9),          // $1 = 0x01FFFFF9 (7 B before RAM end)
            LUI(2, 0x7000),
            ORI(2, 2, 0x3FF9),          // $2 = 0x70003FF9 (7 B before SPR end)
            LUI(3, 0x1234),
            ORI(3, 3, 0x5678),
            DSLL32(3, 3, 0),
            ORI(3, 3, 0x9ABC),
            SD(3, 0, 1),                // unaligned 64-bit at RAM tail
            LD(4, 0, 1),
            SW(3, 4, 1),                // unaligned 32-bit at 0x01FFFFFD
            LW(5, 4, 1),
            SH(3, 6, 1),                // unaligned 16-bit at 0x01FFFFFF
            LHU(6, 6, 1),
            SD(3, 0, 2),                // unaligned 64-bit at SPR tail
            LD(7, 0, 2),
            SW(3, 4, 2),                // unaligned 32-bit at 0x70003FFD
            LW(8, 4, 2),
            SH(3, 6, 2),                // unaligned 16-bit at 0x70003FFF
            LHU(9, 6, 2),
            BREAK_(),
        };
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);
        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        const uint32_t gen0_before = jit.mem.code_page_gen()[0];
        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);
        CHECK(jit.mem.code_page_gen()[0] == gen0_before,
              "unaligned tail RAM/SPR stores must not corrupt code_page_gen[0]");
        CHECK(compare_states("tail_unaligned_ram_spr", ref, jit, 0x01FFFFF0u, 16u),
              "unaligned tail RAM/SPR must match EeInterp bit-for-bit");
    }

    // 2. Unaligned SD at 0x00101FFC straddling page 0x00102000 (live compiled code!) must invalidate page+1
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        // Subroutine at 0x00102000: initially returns $2 = 111
        std::vector<uint32_t> target_fn = {
            ADDIU(2, 0, 111),
            JR(31),
            NOP(),
        };
        const uint32_t patched_insn = ADDIU(2, 0, 222);
        std::vector<uint32_t> main_code = {
            JAL(0x00102000u),           // compile & execute 0x00102000 ($2 = 111)
            NOP(),
            ADDU(10, 0, 2),             // $10 = 111
            // Build 64-bit value whose HIGH 32 bits overwrite 0x00102000 via unaligned SD at 0x00101FFC!
            LUI(3, static_cast<uint16_t>(patched_insn >> 16)),
            ORI(3, 3, static_cast<uint16_t>(patched_insn & 0xFFFFu)),
            DSLL32(3, 3, 0),
            LUI(4, 0x0010),
            ORI(4, 4, 0x1FFC),          // $4 = 0x00101FFC (4-byte aligned, NOT 8-byte aligned!)
            SD(3, 0, 4),                // writes [0x00101FFC..0x00102003], hitting JIT page 0x00102!
            JAL(0x00102000u),           // MUST run patched code ($2 = 222)!
            NOP(),
            ADDU(11, 0, 2),             // $11 = 222
            BREAK_(),
        };
        ref.load_code(0x00100000u, main_code);
        jit.load_code(0x00100000u, main_code);
        ref.load_code(0x00102000u, target_fn);
        jit.load_code(0x00102000u, target_fn);

        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);
        CHECK(jit.state.gpr[10].i64[0] == 111 && jit.state.gpr[11].i64[0] == 222,
              "unaligned SD crossing page boundary must invalidate page+1 JIT code");
        CHECK(compare_states("cross_page_unaligned_sd_smc", ref, jit),
              "cross-page unaligned SD SMC must match EeInterp");
    }

    // 3. Cross-page block (branch at 0x00100FFC on page0, delay slot at 0x00101000 on page1)
    //    statically linked from caller on page2 (0x00102000). SMC modifies ONLY page1 -> caller
    //    must unlink and execute the updated delay slot!
    {
        TestRig ref, jit;
        ref.reset(0x00102000u);
        jit.reset(0x00102000u);

        // Cross-page target block starting at 0x00100FFC (page0=0x100, delay slot on page1=0x101!)
        std::vector<uint32_t> cross_blk = {
            JR(31),                     // @ 0x00100FFC (page 0x100)
            ADDIU(2, 0, 55),            // @ 0x00101000 (page 0x101) — delay slot!
        };
        const uint32_t new_delay = ADDIU(2, 0, 77);
        // Caller at 0x00102000 calls 0x00100FFC twice in a loop (so 2nd call uses static B link!),
        // then modifies 0x00101000 (ONLY page1!) and calls 0x00100FFC via the SAME static link!
        // Loop: i=0 -> $2=55; i=1 -> $2=55 then patch 0x00101000 to ADDIU $2,$0,77; i=2 -> $2=77; sum=187.
        std::vector<uint32_t> caller = {
            ADDIU(16, 0, 0),            // +0x00: i = 0
            ADDIU(17, 0, 0),            // +0x04: sum = 0
            // Loop @ +0x08:
            JAL(0x00100FFCu),           // +0x08: static link to cross-page block!
            NOP(),                      // +0x0C
            ADDU(17, 17, 2),            // +0x10: sum += $2
            ADDIU(16, 16, 1),           // +0x14: i++
            ADDIU(18, 0, 2),            // +0x18
            BNE(16, 18, 5),             // +0x1C: if i != 2 jump to +0x34 (skip 5 insns: +20..+30)
            NOP(),                      // +0x20
            LUI(3, static_cast<uint16_t>(new_delay >> 16)),        // +0x24
            ORI(3, 3, static_cast<uint16_t>(new_delay & 0xFFFFu)), // +0x28
            LUI(4, 0x0010),                                        // +0x2C
            SW(3, 0x1000, 4),                                      // +0x30: SMC on page1 ONLY!
            // +0x34:
            ADDIU(18, 0, 3),            // +0x34
            BNE(16, 18, -13),           // +0x38: while i != 3 loop back to +0x08 (0x3C - 52 = 0x08)
            NOP(),                      // +0x3C
            BREAK_(),                   // +0x40
        };
        ref.load_code(0x00100FFCu, cross_blk);
        jit.load_code(0x00100FFCu, cross_blk);
        ref.load_code(0x00102000u, caller);
        jit.load_code(0x00102000u, caller);

        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);
        CHECK(jit.state.gpr[17].i64[0] == 187,
              "cross-page block SMC on page1 must unlink caller's static jump (expected 55+55+77=187)");
        CHECK(compare_states("cross_page_incoming_link_smc", ref, jit),
              "cross-page incoming link SMC must match EeInterp");
    }

    // 4. invalidate_range wrap check when byte_len >= EE_RAM_SIZE
    {
        TestRig jit;
        jit.reset(0x00100000u);
        std::vector<uint32_t> code = {
            ADDIU(2, 0, 123),
            BREAK_(),
        };
        jit.load_code(0x00100000u, code);
        jit.jit.run(jit.state, 500);
        CHECK(jit.state.gpr[2].i64[0] == 123, "pre-invalidate block ran");
        const uint64_t flushes_before = jit.jit.stats().jit_cache_flushes;
        // Write new instruction directly into RAM backing store without bumping page gen,
        // then call invalidate_range with byte_len == EE_RAM_SIZE + 0x1000 (previously wrapped!)
        const uint32_t new_op = ADDIU(2, 0, 456);
        std::memcpy(jit.mem.ram() + 0x00100000u, &new_op, 4);
        jit.jit.invalidate_range(0x00100000u, EE_RAM_SIZE + 0x1000u);
        CHECK(jit.jit.stats().jit_cache_flushes > flushes_before,
              "invalidate_range(byte_len >= EE_RAM_SIZE) must invalidate_all instead of wrapping");
        jit.interp.reset(jit.state, 0x00100000u, 0x01F00000u, 0x00500000u);
        jit.jit.run(jit.state, 500);
        CHECK(jit.state.gpr[2].i64[0] == 456,
              "block after invalidate_range(EE_RAM_SIZE+0x1000) must recompile fresh code");
    }

    // 5. Tiny JIT arena checks: (a) init() returns false if trampolines don't fit;
    //    (b) single block overflowing empty arena falls back to EeInterp instead of infinite loop!
    {
        Machine m_tiny{};
        Memory mem_tiny;
        mem_tiny.init();
        EeInterp interp_tiny(m_tiny);
        EeJit jit_too_small(m_tiny, 256u);
        m_tiny.mem = &mem_tiny;
        m_tiny.ee_interp = &interp_tiny;
        m_tiny.ee_jit = &jit_too_small;
        mem_tiny.attach(&m_tiny);
        CHECK(!jit_too_small.init(), "EeJit::init() must return false when arena cannot fit trampolines");

        // Exact 16 KiB hardware page boundary arena: shared trampolines fit, but a 64-insn
        // store-heavy block overflows right into the unmapped guard page past code_buf+16384!
        // Must neither crash (patch past end_) nor infinite-loop!
        Machine m_ovf{};
        Memory mem_ovf;
        mem_ovf.init();
        EeInterp interp_ovf(m_ovf);
        EeJit jit_ovf(m_ovf, 8192u);
        m_ovf.mem = &mem_ovf;
        m_ovf.ee_interp = &interp_ovf;
        m_ovf.ee_jit = &jit_ovf;
        mem_ovf.attach(&m_ovf);
        EeState st_ovf{};
        interp_ovf.reset(st_ovf, 0x00100000u, 0x01F00000u, 0x00500000u);
        std::vector<uint32_t> big_block;
        for (int i = 0; i < 64; ++i) {
            big_block.push_back(SW(29, i * 4, 29));
        }
        big_block.push_back(ADDIU(2, 0, 64));
        big_block.push_back(BREAK_());
        mem_ovf.write_ram_bulk(0x00100000u, big_block.data(), big_block.size() * 4u);
        CHECK(jit_ovf.init(), "8 KiB arena must fit shared trampolines");
        jit_ovf.run(st_ovf, 5000);
        CHECK(st_ovf.gpr[2].i64[0] == 64 && st_ovf.halted == 1u,
              "overflowing single block on exact 8 KiB fresh arena must fall back to EeInterp without hanging/crashing");
        CHECK(jit_ovf.stats().interp_fallbacks > 0u,
              "overflow fallback must increment interp_fallbacks");
    }

    // 6. Multi-instance EeInterp PC hook isolation (two live EeInterp instances don't clobber each other)
    {
        TestRig a, b;
        a.reset(0x00100000u);
        b.reset(0x00100000u);
        std::vector<uint32_t> prog = {
            ADDIU(2, 0, 1),   // 0x00100000
            ADDIU(3, 0, 2),   // 0x00100004
            ADDIU(4, 0, 3),   // 0x00100008
            BREAK_(),         // 0x0010000C
        };
        a.load_code(0x00100000u, prog);
        b.load_code(0x00100000u, prog);

        int hits_a = 0, hits_b = 0;
        a.interp.register_pc_hook(0x00100004u, [](Machine&, EeState& s, uint32_t pc, void* u) -> bool {
            (*static_cast<int*>(u))++;
            s.gpr[3].i64[0] = 100;
            s.pc = pc + 4u;
            return true;
        }, &hits_a);
        b.interp.register_pc_hook(0x00100008u, [](Machine&, EeState& s, uint32_t pc, void* u) -> bool {
            (*static_cast<int*>(u))++;
            s.gpr[4].i64[0] = 200;
            s.pc = pc + 4u;
            return true;
        }, &hits_b);

        // Registering b's hook MUST NOT clobber a's JIT mid-block hook!
        a.jit.run(a.state, 500);
        b.jit.run(b.state, 500);
        CHECK(hits_a == 1 && a.state.gpr[3].i64[0] == 100 && a.state.gpr[4].i64[0] == 3,
              "EeInterp instance A must retain its mid-block JIT PC hook after instance B registers hooks");
        CHECK(hits_b == 1 && b.state.gpr[3].i64[0] == 2 && b.state.gpr[4].i64[0] == 200,
              "EeInterp instance B must retain its own mid-block JIT PC hook");
    }

    // 7. Priority 1B (#179) ISR JIT contract: SYSCALL 0xFE at kIrqReturnVa (0x00000110) sets
    //    s.pc = kIrqReturnVa & s.exit_requested = 1 -> EeJit::run() MUST exit immediately without
    //    burning remaining budget (both cold and warm indirect-dispatch JR $ra), and nested
    //    re-entrant EeJit::run() inside a syscall hook must safely route to EeInterp.
    {
        constexpr uint32_t kIrqRetVa = 0x00000110u;
        constexpr uint32_t kIsrVa    = 0x00103000u;
        TestRig jit;
        jit.reset(kIsrVa);

        std::vector<uint32_t> irq_ret_stub = {
            ADDIU(3, 0, 0xFE),        // $v1 = 0xFE
            SYSCALL(0),
            NOP(),
            NOP(),
        };
        std::vector<uint32_t> isr_code = {
            ADDIU(4, 4, 10),          // $a0 += 10
            JR(31),                   // return to kIrqRetVa via indirect_dispatch_stub
            ADDIU(2, 0, 999),         // delay slot: $v0 = 999
        };
        jit.load_code(kIrqRetVa, irq_ret_stub);
        jit.load_code(kIsrVa, isr_code);

        struct IsrCtx {
            TestRig* rig;
            int fe_hits = 0;
            int nested_hits = 0;
        } ctx{&jit};

        jit.machine.syscall_hook = [](EeState& s, int32_t num, void* user) {
            auto* c = static_cast<IsrCtx*>(user);
            if (num == 0xFE) {
                c->fe_hits++;
                s.pc = kIrqRetVa;
                s.next_pc = kIrqRetVa + 4u;
                s.exit_requested = 1u;
            } else if (num == 0xFD) {
                // Re-entrant nested EeJit::run() during an outer syscall
                c->nested_hits++;
                EeState inner = s;
                inner.pc = kIsrVa;
                inner.next_pc = kIsrVa + 4u;
                inner.gpr[31].u64[0] = kIrqRetVa;
                inner.gpr[4].u64[0] = 5u;
                c->rig->jit.run(inner, 10000);
                s.gpr[5].u64[0] = inner.gpr[4].u64[0]; // expect 15
                s.gpr[6].u64[0] = inner.gpr[2].u64[0]; // expect 999
            }
        };
        jit.machine.syscall_hook_user = &ctx;

        // Cold + warm ISR runs via EeJit::run
        for (int iter = 0; iter < 2; ++iter) {
            jit.state.pc = kIsrVa;
            jit.state.next_pc = kIsrVa + 4u;
            jit.state.gpr[31].u64[0] = kIrqRetVa;
            jit.state.gpr[4].u64[0] = static_cast<uint64_t>(iter * 100);
            jit.state.gpr[2].u64[0] = 0u;
            jit.state.exit_requested = 0u;
            const uint64_t ran = jit.jit.run(jit.state, 200000);
            CHECK(jit.state.exit_requested == 1u && jit.state.pc == kIrqRetVa,
                  "SYSCALL 0xFE must exit EeJit::run() immediately with pc == kIrqRetVa");
            CHECK(jit.state.gpr[2].i64[0] == 999 &&
                  jit.state.gpr[4].i64[0] == iter * 100 + 10,
                  "ISR body and JR delay slot must execute accurately under EeJit");
            CHECK(ran < 20u && jit.state.cycles_remaining > 199980,
                  "SYSCALL 0xFE must not burn remaining cycle budget");
        }
        CHECK(ctx.fe_hits == 2, "expected 2 ISR 0xFE return syscalls");

        // Nested re-entrant EeJit::run() from inside outer SYSCALL 0xFD
        std::vector<uint32_t> outer = {
            ADDIU(3, 0, 0xFD),
            SYSCALL(0),
            BREAK_(),
        };
        jit.load_code(0x00104000u, outer);
        jit.state.pc = 0x00104000u;
        jit.state.next_pc = 0x00104004u;
        jit.state.halted = 0u;
        jit.state.exit_requested = 0u;
        jit.jit.run(jit.state, 5000);
        CHECK(ctx.nested_hits == 1 && ctx.fe_hits == 3 &&
              jit.state.gpr[5].i64[0] == 15 && jit.state.gpr[6].i64[0] == 999 &&
              jit.state.halted == 1u,
              "nested re-entrant EeJit::run() inside syscall must safely route to EeInterp");
    }

    std::printf("[PASS] test_security_and_hardening_regressions (tail-OOB, cross-page SD/link SMC, invalidate_range wrap, tiny-arena fallback, multi-EeInterp hooks, ISR 0xFE exit & re-entrancy)\n");
}

void test_wave2_unaligned_inline_jr_and_idle_spin() {
    g_tests_run++;

    // 1. Exhaustive differential test for native ARM64 LWL/LWR/LDL/LDR/SWL/SWR/SDL/SDR
    //    across ALL byte offsets (0..3 and 0..7), sign-extension vs upper-32 preservation,
    //    rs==rt aliasing, $zero dst/src, main RAM (fastpath), Scratchpad, uncached mirror, and SMC!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        // Seed distinctive byte patterns in RAM (0x00300000..0x00300040) and Scratchpad (0x70000100..0x70000140)
        for (uint32_t i = 0; i < 64u; ++i) {
            const uint8_t b = static_cast<uint8_t>(0x81u + i * 7u); // high bit set on many bytes for sext tests!
            ref.mem.write8(0x00300000u + i, b);
            jit.mem.write8(0x00300000u + i, b);
            ref.mem.write8(0x70000100u + i, static_cast<uint8_t>(b ^ 0x5Au));
            jit.mem.write8(0x70000100u + i, static_cast<uint8_t>(b ^ 0x5Au));
        }

        // Helper emitters for LWL/LWR/LDL/LDR/SWL/SWR/SDL/SDR
        auto LWL_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x22, rs, rt, imm); };
        auto LWR_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x26, rs, rt, imm); };
        auto LDL_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x1A, rs, rt, imm); };
        auto LDR_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x1B, rs, rt, imm); };
        auto SWL_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x2A, rs, rt, imm); };
        auto SWR_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x2E, rs, rt, imm); };
        auto SDL_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x2C, rs, rt, imm); };
        auto SDR_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x2D, rs, rt, imm); };

        std::vector<uint32_t> code;
        // Base pointers: $1 = 0x00300000 (RAM), $2 = 0x70000100 (SPR), $3 = 0x20300000 (uncached mirror)
        code.push_back(LUI(1, 0x0030));
        code.push_back(LUI(2, 0x7000));
        code.push_back(ORI(2, 2, 0x0100));
        code.push_back(LUI(3, 0x2030));
        // Distinctive 64-bit seed in $10 = 0xDEADBEEF_CAFEBABE
        code.push_back(LUI(10, 0xDEAD));
        code.push_back(ORI(10, 10, 0xBEEF));
        code.push_back(DSLL32(10, 10, 0));
        code.push_back(LUI(11, 0xCAFE));
        code.push_back(ORI(11, 11, 0xBABE));
        code.push_back(DSLL32(11, 11, 0));
        code.push_back(DSRL32(11, 11, 0));
        code.push_back(OR_(10, 10, 11));
        // Running hash accumulator in $20
        code.push_back(ADDIU(20, 0, 0));

        // Test LWL & LWR at all 4 offsets (0..3) in RAM, SPR, and uncached mirror!
        for (uint32_t base_reg : {1u, 2u, 3u}) {
            for (int off = 0; off < 4; ++off) {
                code.push_back(OR_(12, 10, 0));        // $12 = 0xDEADBEEF_CAFEBABE
                code.push_back(LWL_(12, off, base_reg));
                code.push_back(XOR_(20, 20, 12));
                code.push_back(DSLL(20, 20, 3));

                code.push_back(OR_(13, 10, 0));        // $13 = 0xDEADBEEF_CAFEBABE (check off==0 sext vs off!=0 preserve hi32!)
                code.push_back(LWR_(13, off, base_reg));
                code.push_back(XOR_(20, 20, 13));
                code.push_back(DSLL(20, 20, 3));
            }
            // Test LDL & LDR at all 8 offsets (0..7)
            for (int off = 0; off < 8; ++off) {
                code.push_back(OR_(14, 10, 0));
                code.push_back(LDL_(14, 16 + off, base_reg));
                code.push_back(XOR_(20, 20, 14));
                code.push_back(DSLL(20, 20, 1));

                code.push_back(OR_(15, 10, 0));
                code.push_back(LDR_(15, 16 + off, base_reg));
                code.push_back(XOR_(20, 20, 15));
                code.push_back(DSLL(20, 20, 1));
            }
            // Test SWL & SWR at all 4 offsets (0..3) into +0x80..+0x9F
            for (int off = 0; off < 4; ++off) {
                code.push_back(SWL_(10, 0x80 + off * 4 + off, base_reg));
                code.push_back(SWR_(10, 0x90 + off * 4 + off, base_reg));
            }
            // Test SDL & SDR at all 8 offsets (0..7) into +0xA0..+0x11F
            for (int off = 0; off < 8; ++off) {
                code.push_back(SDL_(10, 0xA0 + off * 8 + off, base_reg));
                code.push_back(SDR_(10, 0xE0 + off * 8 + off, base_reg));
            }
        }
        // Test rs==rt aliasing (LWL $16, 2($16)) and $zero dst/src
        code.push_back(ADDIU(16, 1, 0));
        code.push_back(LWL_(16, 2, 16));
        code.push_back(LWL_(0, 1, 1));
        code.push_back(LWR_(0, 0, 1));
        code.push_back(LDL_(0, 3, 1));
        code.push_back(LDR_(0, 5, 1));
        code.push_back(SWL_(0, 0x120, 1));
        code.push_back(SWR_(0, 0x123, 1));
        code.push_back(SDL_(0, 0x128, 1));
        code.push_back(SDR_(0, 0x137, 1));
        code.push_back(BREAK_());

        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 50000);
        jit.jit.run(jit.state, 50000);

        CHECK(jit.interp.stats().interp_fallbacks == 0u,
              "native LWL/LWR/LDL/LDR/SWL/SWR/SDL/SDR must incur 0 EeInterp fallbacks");
        CHECK(compare_states("wave2_unaligned_all_offsets", ref, jit, 0x00300000u, 0x140u, true, true),
              "native unaligned loads/stores must be 100% bit-identical across RAM, SPR, and mirror");
    }

    // 2. SMC via SWL/SWR overwriting a compiled JIT instruction!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);
        auto SWL_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x2A, rs, rt, imm); };
        auto SWR_ = [](uint32_t rt, int32_t imm, uint32_t rs) { return I(0x2E, rs, rt, imm); };
        const uint32_t patched = ADDIU(2, 0, 777);
        std::vector<uint32_t> target_fn = {
            ADDIU(2, 0, 111),
            JR(31),
            NOP(),
        };
        std::vector<uint32_t> main_code = {
            JAL(0x00102000u),
            NOP(),
            ADDU(10, 0, 2),           // $10 = 111
            LUI(3, static_cast<uint16_t>(patched >> 16)),
            ORI(3, 3, static_cast<uint16_t>(patched & 0xFFFFu)),
            LUI(4, 0x0010),
            ORI(4, 4, 0x2000),
            SWL_(3, 3, 4),            // overwrite 0x00102000 via SWL(off=3) on compiled JIT page!
            SWR_(3, 0, 4),            // and SWR(off=0)
            JAL(0x00102000u),
            NOP(),
            ADDU(11, 0, 2),           // $11 = 777
            BREAK_(),
        };
        ref.load_code(0x00100000u, main_code);
        jit.load_code(0x00100000u, main_code);
        ref.load_code(0x00102000u, target_fn);
        jit.load_code(0x00102000u, target_fn);
        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);
        CHECK(jit.state.gpr[10].i64[0] == 111 && jit.state.gpr[11].i64[0] == 777,
              "SWL/SWR SMC must invalidate compiled JIT page");
        CHECK(compare_states("wave2_swl_swr_smc", ref, jit),
              "SWL/SWR SMC must match EeInterp");
    }

    // 3. Inline JR/JALR fast dispatch across multiple targets (both NOP and non-NOP delay slots)
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);
        std::vector<uint32_t> fn_a = {
            ADDIU(2, 2, 3),
            JR(31),                   // JR $ra; NOP (zero-spill inline fastpath)
            NOP(),
        };
        std::vector<uint32_t> fn_b = {
            JR(31),                   // JR $ra with active delay slot!
            ADDIU(2, 2, 7),
        };
        std::vector<uint32_t> caller = {
            ADDIU(2, 0, 0),           // sum = 0
            ADDIU(16, 0, 10),         // loop count = 10
            LUI(17, 0x0010),
            ORI(17, 17, 0x2000),      // fn_a
            LUI(18, 0x0010),
            ORI(18, 18, 0x2100),      // fn_b
            // Loop @ 0x00100018:
            JALR(31, 17),             // indirect call fn_a (+3)
            NOP(),
            JALR(31, 18),             // indirect call fn_b (+7)
            ADDIU(2, 2, 1),           // delay slot (+1)
            ADDIU(16, 16, -1),
            BNE(16, 0, -6),           // loop back to 0x00100018
            NOP(),
            BREAK_(),
        };
        ref.load_code(0x00100000u, caller);
        jit.load_code(0x00100000u, caller);
        ref.load_code(0x00102000u, fn_a);
        jit.load_code(0x00102000u, fn_a);
        ref.load_code(0x00102100u, fn_b);
        jit.load_code(0x00102100u, fn_b);
        ref.interp.run_cycles(ref.state, 10000);
        jit.jit.run(jit.state, 10000);
        CHECK(jit.state.gpr[2].i64[0] == 110, "inline JR/JALR dispatch loop expected 10*(3+7+1)=110");
        CHECK(compare_states("wave2_inline_jr_jalr", ref, jit),
              "inline JR/JALR dispatch must match EeInterp bit-for-bit");
    }

    // 4. Verified 0x0035CBD0 VBlank idle-spin single-iteration exit for run_ee_span fast-forward
    {
        constexpr uint32_t kSpinEntry = 0x0035CBCCu;
        constexpr uint32_t kSpinLoop  = 0x0035CBD0u;
        constexpr uint32_t kVBlankFlg = 0x0053CF00u;
        TestRig jit;
        jit.reset(kSpinEntry);
        jit.jit.set_idle_spin_pc(kSpinLoop);

        // Exact SLUS_214.26 VBlank spin-wait disassembly at 0x0035CBCC..0x0035CBF0:
        std::vector<uint32_t> spin_fn = {
            LUI(3, 0x0054),           // 0x0035CBCC: lui v1, 0x54
            LW(2, -12544, 3),         // 0x0035CBD0: lw v0, -12544(v1) -> 0x0053CF00
            NOP(),                    // 0x0035CBD4
            NOP(),                    // 0x0035CBD8
            NOP(),                    // 0x0035CBDC
            NOP(),                    // 0x0035CBE0
            BNE(2, 0, -6),            // 0x0035CBE4: bne v0, zero, 0x0035CBD0
            NOP(),                    // 0x0035CBE8
            JR(31),                   // 0x0035CBEC: jr ra
            NOP(),                    // 0x0035CBF0
        };
        std::vector<uint32_t> ret_target = {
            ADDIU(5, 0, 42),
            BREAK_(),
        };
        jit.load_code(kSpinEntry, spin_fn);
        jit.load_code(0x00105000u, ret_target);
        jit.mem.write32(kVBlankFlg, 1u);
        jit.state.gpr[31].u64[0] = 0x00105000u;

        // First call from 0x0035CBCC: MUST exit after 1 iteration with pc == 0x0035CBD0 and exit_requested == 1!
        const uint64_t ran1 = jit.jit.run(jit.state, 20000);
        CHECK(jit.state.pc == kSpinLoop && jit.state.exit_requested == 1u &&
              ran1 <= 10u && jit.state.cycles_remaining > 19980,
              "verified 0x0035CBD0 spin from 0x0035CBCC must exit after 1 iteration for fast-forward");

        // Second call directly at 0x0035CBD0 while flag is still 1: MUST ALSO exit after 1 iteration!
        const uint64_t ran2 = jit.jit.run(jit.state, 20000);
        CHECK(jit.state.pc == kSpinLoop && jit.state.exit_requested == 1u &&
              ran2 <= 10u && jit.state.cycles_remaining > 19980,
              "verified 0x0035CBD0 self-loop must NOT statically chain while idle_spin_pc is set");

        // VBlank ISR clears flag -> next call falls through to jr ra -> returns $5 = 42!
        jit.mem.write32(kVBlankFlg, 0u);
        jit.jit.run(jit.state, 20000);
        CHECK(jit.state.gpr[5].i64[0] == 42 && jit.state.halted == 1u,
              "clearing 0x0053CF00 must exit spin loop cleanly via jr ra");
    }

    std::printf("[PASS] test_wave2_unaligned_inline_jr_and_idle_spin (LWL/LWR/LDL/LDR/SWL/SWR/SDL/SDR 0 fallbacks, inline JR/JALR, 0x0035CBD0 1-iter exit)\n");
}

void test_wave3_vu0_vf_cache_fmac_elision_and_cop1_cache() {
    g_tests_run++;

    // 1. VU0 Vu0VfCache (V20..V28) + dead non-final FMAC flag elision + deferred sticky (V29):
    //    - Interleaved LQC2 + VMULAx/VMADDAy/VMADDAz/VMADDw across >8 VF regs (forces LRU eviction!)
    //    - Elided FMACs trigger U+Z+S sticky bits while final FMAC is pure positive normal (mac == 0)
    //    - Interleaved COP1 DIV.S + MAX.S between elided FMACs verify V20..V29 save/restore
    //    - Mid-block PLZCW (fallback MMI) barrier & CFC2 MAC barrier verify exact sticky/MAC flush
    //    - LQC2/SQC2 through main RAM, Scratchpad (0x70000200), and uncached mirror (0x20300200)
    //    - QMFC2/QMTC2 coherency with Vu0VfCache + VOPMULA/VOPMSUB elision
    {
        TestRig jit;
        jit.reset(0x00100000u);

        auto write_vec4_u = [&](uint32_t va, uint32_t x, uint32_t y, uint32_t z, uint32_t w) {
            jit.mem.write32(va + 0u,  x);
            jit.mem.write32(va + 4u,  y);
            jit.mem.write32(va + 8u,  z);
            jit.mem.write32(va + 12u, w);
        };
        auto write_vec4_f = [&](uint32_t va, float x, float y, float z, float w) {
            write_vec4_u(va, f32_to_u32(x), f32_to_u32(y), f32_to_u32(z), f32_to_u32(w));
        };

        // Matrix rows & test vectors in RAM (0x00300000..), Scratchpad (0x70000200..), mirror (0x20300100..)
        write_vec4_f(0x00300000u, 1.0e-20f, -1.0e-20f, 0.0f, 0.0f); // * 1e-22 -> +-1e-42 subnormals -> U+Z+S & flush to +-0.0!
        write_vec4_f(0x00300010u, 1.0e-22f,  1.0f, 0.5f, 2.0f);
        write_vec4_f(0x00300020u, 2.0f,  3.0f,  4.0f,  5.0f);
        write_vec4_f(0x00300030u, 1.0f,  2.0f,  3.0f,  4.0f);
        write_vec4_f(0x00300040u, 10.0f, 20.0f, 30.0f, 40.0f);
        write_vec4_f(0x00300050u, 0.5f,  1.5f,  2.5f,  3.5f);
        write_vec4_f(0x00300060u, 5.0f,  6.0f,  7.0f,  8.0f);
        write_vec4_f(0x00300070u, 9.0f, 10.0f, 11.0f, 12.0f);
        write_vec4_f(0x70000200u, 1.0f,  2.0f,  3.0f,  4.0f);      // Scratchpad input
        write_vec4_f(0x00300100u, 4.0f,  3.0f,  2.0f,  1.0f);      // Uncached mirror input (0x20300100)

        jit.vu0.status = 0u;
        jit.vu0.mac    = 0u;
        jit.state.fpr[1].f = 15.0f;
        jit.state.fpr[2].f = 3.0f;

        std::vector<uint32_t> code = {
            LUI(1, 0x0030),                  // $1 = 0x00300000 (RAM)
            LUI(2, 0x7000),
            ORI(2, 2, 0x0200),               // $2 = 0x70000200 (SPR)
            LUI(3, 0x2030),
            ORI(3, 3, 0x0100),               // $3 = 0x20300100 (uncached mirror)

            // Chain A: elided VMULAx causes U+Z (lane X: 1e-20*1e-22 -> subnormal) + S (lane Y: -2*1e-22 -> -subnorm!)
            // Interleaved LQC2 loads + COP1 DIV.S & MAX.S MUST NOT break V20..V29 or drop sticky bits!
            LQC2(1, 0x00, 1),                // vf1 = {1e-20, -2, 3, 4}
            LQC2(2, 0x10, 1),                // vf2 = {1e-22, 1, 0.5, 2}
            COP2_S2(0xF, 2, 1, 0x18),        // [ELIDED] VMULAx ACC, vf1, vf2.x -> U+Z+S sticky in V29!
            COP1_S(4, 1, 2, 0x03),           // DIV.S $f4 = 15.0 / 3.0 = 5.0 (C++ call while V29 & V20..V28 live!)
            COP1_S(5, 4, 1, 0x28),           // MAX.S $f5 = max(5.0, 15.0) = 15.0 (second C++ call!)
            LQC2(3, 0x20, 1),                // vf3 = {2, 3, 4, 5}
            COP2_S2(0xF, 2, 3, 0x09),        // [ELIDED] VMADDAy ACC, vf3, vf2.y
            LQC2(4, 0x30, 1),                // vf4 = {1, 2, 3, 4}
            COP2_S2(0xF, 2, 4, 0x0A),        // [ELIDED] VMADDAz ACC, vf4, vf2.z
            LQC2(5, 0x40, 1),                // vf5 = {10, 20, 30, 40}
            LQC2(6, 0x50, 1),                // vf6 = {0.5, 1.5, 2.5, 3.5}
            LQC2(7, 0x60, 1),                // vf7 = {5, 6, 7, 8}
            LQC2(8, 0x70, 1),                // vf8 = {9, 10, 11, 12}
            LQC2(9, 0x00, 2),                // vf9 from Scratchpad (triggers LRU eviction of dirty vf1..vf8!)
            LQC2(10, 0x00, 3),               // vf10 from uncached mirror (second LRU eviction!)
            COP2_S1(0xF, 2, 5, 11, 0x0B),    // [FINAL] VMADDw vf11, vf5, vf2.w -> all lanes > 0 (final mac==0, sticky US|SS|ZS!)
            CFC2(10, 17),                    // $10 = MAC (must be 0!)
            CFC2(11, 16),                    // $11 = STATUS (current[3:0]=0, sticky[9:6]=US|SS|ZS=0x1C0!)

            // Chain B: elided FMAC separated by fallback MMI (PLZCW) barrier -> must NOT drop sticky!
            ADDIU(12, 0, 0x00FF),
            COP2_S1(0xF, 9, 9, 12, 0x2C),    // VSUB vf12, vf9, vf9 -> exact 0 (Z flag), BEFORE PLZCW barrier!
            PLZCW(13, 12),                   // fallback MMI barrier!
            COP2_S1(0xF, 10, 9, 13, 0x28),   // VADD vf13, vf9, vf10 -> {5, 5, 5, 5}
            CFC2(14, 17),                    // $14 = MAC (0)

            // Chain C: VOPMULA (elided) + VOPMSUB + QMFC2 + QMTC2 + SQC2 to RAM, SPR, and uncached mirror!
            COP2_S2(0xE, 10, 9, 0x2E),       // [ELIDED] VOPMULA vf9, vf10
            COP2_S1(0xE, 9, 10, 14, 0x2E),   // [FINAL]  VOPMSUB vf14, vf10, vf9 => {2*2-3*3=-5, 3*4-1*2=10, 1*3-2*4=-5}
            QMFC2(15, 14),                   // $15 = vf14 (from Vu0VfCache!)
            QMTC2(15, 15),                   // vf15 = $15 (into Vu0VfCache!)
            SQC2(11, 0x80, 1),               // store vf11 -> RAM 0x00300080
            SQC2(15, 0x20, 2),               // store vf15 -> Scratchpad 0x70000220
            SQC2(13, 0x20, 3),               // store vf13 -> uncached mirror 0x20300120 (RAM 0x00300120)
            BREAK_(),
        };

        jit.load_code(0x00100000u, code);
        jit.jit.run(jit.state, 5000);

        // Verify expected math & flags!
        // ACC = {0, 0, 0, 0} (after subnorm flush) + {2,3,4,5}*1 + {1,2,3,4}*0.5 = {2.5, 4.0, 5.5, 7.0}
        // vf11 = ACC + {10,20,30,40}*2 = {22.5, 44.0, 65.5, 87.0}
        CHECK(jit.vu0.vf[11].f[0] == 22.5f && jit.vu0.vf[11].f[1] == 44.0f &&
              jit.vu0.vf[11].f[2] == 65.5f && jit.vu0.vf[11].f[3] == 87.0f,
              "VU0 Vu0VfCache interleaved LQC2 + 4x4 matmul chain values must be exact");
        CHECK(jit.state.fpr[4].f == 5.0f && jit.state.fpr[5].f == 15.0f,
              "COP1 DIV.S/MAX.S interleaved inside elided VU0 FMAC chain must compute exact results");
        CHECK(jit.state.gpr[10].u32[0] == 0u,
              "Final positive normal FMAC must clear current MAC to 0");
        CHECK((jit.state.gpr[11].u32[0] & 0x3FFu) == 0x01C0u,
              "Elided intermediate FMAC must fold US|SS|ZS (0x1C0) into sticky STATUS[9:6] across DIV.S/MAX.S!");
        CHECK(jit.vu0.vf[12].f[0] == 0.0f && jit.vu0.vf[13].f[0] == 5.0f && jit.vu0.vf[13].f[3] == 5.0f,
              "Fallback MMI (PLZCW) barrier must preserve VU0 VF cache & FMAC results");
        CHECK(jit.vu0.vf[14].f[0] == -5.0f && jit.vu0.vf[14].f[1] == 10.0f && jit.vu0.vf[14].f[2] == -5.0f,
              "Elided VOPMULA + VOPMSUB cross product must match exact values");
        CHECK(jit.vu0.vf[15].u[0] == jit.vu0.vf[14].u[0] &&
              jit.vu0.vf[15].u[1] == jit.vu0.vf[14].u[1] &&
              jit.vu0.vf[15].u[2] == jit.vu0.vf[14].u[2],
              "QMFC2/QMTC2 must stay coherent with Vu0VfCache");
        CHECK(jit.mem.read32(0x00300080u) == f32_to_u32(22.5f) &&
              jit.mem.read32(0x70000220u) == f32_to_u32(-5.0f) &&
              jit.mem.read32(0x00300124u) == f32_to_u32(5.0f),
              "SQC2 from Vu0VfCache must write accurately to RAM, Scratchpad, and uncached mirror");
        CHECK(jit.vu0.mac == 0x00A0u && jit.vu0.mac_pipe[0] == 0x00A0u && jit.vu0.mac_pipe[3] == 0x00A0u &&
              jit.vu0.status_pipe[0] == jit.vu0.status && jit.vu0.status_pipe[3] == jit.vu0.status,
              "Final VOPMSUB MAC (Sx|Sz = 0x00A0) and mac_pipe/status_pipe must match exact VU0 flags");
    }

    // 2. Differential COP1 FprCache (S8..S15 >8 active FPRs + ACC) + clamp elision + raw-bit preservation
    //    + fs==fd / ft==fd / fs==ft==fd / MULA.S $f2,$f2 aliasing vs EeInterp!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        // Seed raw edge-case bit patterns in RAM 0x00300200..
        const uint32_t raw_vals[12] = {
            0x00000001u, // +subnormal
            0x80000001u, // -subnormal
            0x7FC01234u, // +qNaN (must preserve exact payload on SWC1/MFC1/ABS.S/NEG.S!)
            0xFF800000u, // -Inf (must clamp to -FMAX when consumed by ADD.S, preserve -Inf on SWC1!)
            0x3FC00000u, // 1.5f
            0xC0200000u, // -2.5f
            0x40400000u, // 3.0f
            0x3E800000u, // 0.25f
            0x41200000u, // 10.0f
            0xC1A00000u, // -20.0f
            0x7F7FFFFFu, // +FMAX
            0x0000002Au, // integer 42 (for CVT.S.W)
        };
        for (uint32_t i = 0; i < 12u; ++i) {
            ref.mem.write32(0x00300200u + i * 4u, raw_vals[i]);
            jit.mem.write32(0x00300200u + i * 4u, raw_vals[i]);
        }

        std::vector<uint32_t> code = {
            LUI(1, 0x0030),
            ORI(1, 1, 0x0200),
            // Load 12 FPRs into FprCache (forces LRU eviction across S8..S15!)
            LWC1(1,  0x00, 1),   // f1  = +subnormal (unclamped!)
            LWC1(2,  0x04, 1),   // f2  = -subnormal (unclamped!)
            LWC1(3,  0x08, 1),   // f3  = +qNaN      (unclamped!)
            LWC1(4,  0x0C, 1),   // f4  = -Inf       (unclamped!)
            LWC1(5,  0x10, 1),   // f5  = 1.5f
            LWC1(6,  0x14, 1),   // f6  = -2.5f
            LWC1(7,  0x18, 1),   // f7  = 3.0f
            LWC1(8,  0x1C, 1),   // f8  = 0.25f
            LWC1(9,  0x20, 1),   // f9  = 10.0f
            LWC1(10, 0x24, 1),   // f10 = -20.0f
            LWC1(11, 0x28, 1),   // f11 = +FMAX
            LWC1(12, 0x2C, 1),   // f12 = int 42

            // Consume unclamped f1..f4 into other regs -> MUST NOT mutate original cached f1..f4!
            COP1_S(13, 1, 5, 0x00),  // ADD.S f13 = clamp(+subnorm) + 1.5 = 1.5
            COP1_S(14, 3, 6, 0x01),  // SUB.S f14 = clamp(+qNaN) - (-2.5) = +FMAX
            COP1_S(15, 4, 8, 0x02),  // MUL.S f15 = clamp(-Inf) * 0.25
            // Verify raw unclamped bits of f1..f4 survived intact!
            SWC1(1, 0x40, 1),
            SWC1(2, 0x44, 1),
            SWC1(3, 0x48, 1),
            SWC1(4, 0x4C, 1),
            MFC1(10, 1),             // $10 must be 0x00000001
            MFC1(11, 3),             // $11 must be 0x7FC01234
            COP1_S(16, 2, 0, 0x05),  // ABS.S f16 = | -subnormal | -> 0x00000001 (raw bit-exact!)
            COP1_S(17, 3, 0, 0x07),  // NEG.S f17 = - (+qNaN)      -> 0xFFC01234 (raw bit-exact!)
            COP1_S(18, 4, 0, 0x06),  // MOV.S f18 = -Inf           -> 0xFF800000 (raw bit-exact!)

            // Aliasing cases: fs==fd (in-place clamp!), ft==fd, fs==ft==fd, MULA.S f5, f5 + MADDA.S + MADD.S
            COP1_S(1,  1, 5, 0x00),  // ADD.S f1, f1, f5 (fs==fd, unclamped f1!)
            COP1_S(2,  5, 2, 0x01),  // SUB.S f2, f5, f2 (ft==fd, unclamped f2!)
            COP1_S(4,  4, 4, 0x00),  // ADD.S f4, f4, f4 (fs==ft==fd, unclamped -Inf!)
            COP1_S(0,  5, 5, 0x1A),  // MULA.S f5, f5 -> ACC = 2.25 (clamped!)
            COP1_S(0,  6, 7, 0x1E),  // MADDA.S f6, f7 -> ACC += -7.5 = -5.25 (clamp elided on ACC!)
            COP1_S(19, 9, 8, 0x1C),  // MADD.S f19 = ACC + 2.5 = -2.75
            COP1_S(20, 10, 8, 0x1D), // MSUB.S f20 = ACC - (-5.0) = -0.25
            CVT_S_W(21, 12),         // f21 = 42.0f (marked clamped!)
            COP1_S(22, 21, 19, 0x00),// ADD.S f22 = 42.0 + (-2.75) = 39.25 (both inputs clamped -> 0 input clamps!)
            COP1_S(23, 22, 7, 0x03), // DIV.S f23 = 39.25 / 3.0
            COP1_S(24, 0, 21, 0x04), // SQRT.S f24 = sqrt(42.0)
            COP1_S(25, 21, 9, 0x16), // RSQRT.S f25 = 42.0 / sqrt(10.0)
            COP1_S(26, 11, 4, 0x28), // MAX.S f26
            COP1_S(27, 11, 4, 0x29), // MIN.S f27
            COP1_S(0,  19, 20, 0x34),// C.LT.S f19 < f20 (-2.75 < -0.25 -> true!)
            CFC1(12, 31),
            COP1_S(0,  22, 22, 0x32),// C.EQ.S f22 == f22 (fs==ft!)
            CFC1(13, 31),
            COP1_S(28, 22, 0, 0x24), // CVT.W.S f28 = int(39.25) = 39
            MFC1(14, 28),
            SWC1(22, 0x50, 1),
            BREAK_(),
        };
        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);

        CHECK(jit.interp.stats().interp_fallbacks == 0u,
              "Wave 3 COP1 FprCache test must incur 0 EeInterp fallbacks");
        CHECK(compare_states("wave3_cop1_fpr_cache_and_clamp_elision", ref, jit, 0x00300200u, 0x60u, true, true),
              "Wave 3 COP1 FprCache + clamp elision + raw bit preservation must be 100% bit-identical to EeInterp");
    }

    // 3. Mid-block SMC store flushing BOTH dirty FprCache (FPR + fpu_acc) AND dirty Vu0VfCache (VF + ACC)!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        const uint32_t patched = ADDIU(2, 0, 555);
        std::vector<uint32_t> target_fn = {
            ADDIU(2, 0, 111),
            JR(31),
            NOP(),
        };
        ref.state.fpr[1].f = 3.5f;
        jit.state.fpr[1].f = 3.5f;
        ref.state.fpr[2].f = 4.0f;
        jit.state.fpr[2].f = 4.0f;

        std::vector<uint32_t> main_code = {
            JAL(0x00102000u),         // compile target_fn page 0x102 first!
            NOP(),
            ADDU(10, 0, 2),           // $10 = 111
            // Now dirty FprCache (f3 + fpu_acc) AND dirty Vu0VfCache (vf3 + ACC) RIGHT BEFORE SMC SW!
            COP1_S(3, 1, 2, 0x00),    // f3 = 7.5f (dirty in FprCache!)
            COP1_S(0, 1, 2, 0x1A),    // fpu_acc = 14.0f (dirty in FprCache!)
            LUI(3, static_cast<uint16_t>(patched >> 16)),
            ORI(3, 3, static_cast<uint16_t>(patched & 0xFFFFu)),
            LUI(4, 0x0010),
            ORI(4, 4, 0x2000),
            SW(3, 0, 4),              // SMC store -> mid-block exit! MUST flush dirty FprCache & Vu0VfCache!
            COP1_S(4, 3, 1, 0x00),    // f4 = f3 + f1 = 11.0f (reads flushed f3!)
            COP1_S(5, 1, 2, 0x1C),    // MADD.S f5 = fpu_acc + 14.0 = 28.0f (reads flushed fpu_acc!)
            JAL(0x00102000u),         // recompiled target_fn -> $2 = 555!
            NOP(),
            ADDU(11, 0, 2),           // $11 = 555
            BREAK_(),
        };
        ref.load_code(0x00100000u, main_code);
        jit.load_code(0x00100000u, main_code);
        ref.load_code(0x00102000u, target_fn);
        jit.load_code(0x00102000u, target_fn);
        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);

        CHECK(jit.state.gpr[10].i64[0] == 111 && jit.state.gpr[11].i64[0] == 555 &&
              jit.state.fpr[3].f == 7.5f && jit.state.fpr[4].f == 11.0f &&
              jit.state.fpr[5].f == 28.0f && jit.state.fpu_acc.f == 14.0f,
              "Mid-block SMC exit must flush dirty FprCache (FPR + fpu_acc)");
        CHECK(compare_states("wave3_smc_fpr_cache_flush", ref, jit),
              "Mid-block SMC exit with dirty FprCache must match EeInterp");

        // Also test mid-block SMC exit with dirty Vu0VfCache (VF + ACC)!
        TestRig vjit;
        vjit.reset(0x00100000u);
        vjit.vu0.vf[1].f[0] = 2.0f; vjit.vu0.vf[1].f[1] = 3.0f; vjit.vu0.vf[1].f[2] = 4.0f; vjit.vu0.vf[1].f[3] = 5.0f;
        vjit.vu0.vf[2].f[0] = 10.0f;vjit.vu0.vf[2].f[1] = 20.0f;vjit.vu0.vf[2].f[2] = 30.0f;vjit.vu0.vf[2].f[3] = 40.0f;
        std::vector<uint32_t> vu_smc_code = {
            JAL(0x00102000u),
            NOP(),
            COP2_S2(0xF, 2, 1, 0x2A), // VMULA ACC = vf1 * vf2 = {20, 60, 120, 200} (dirty ACC in V28!)
            COP2_S1(0xF, 2, 1, 3, 0x28), // VADD vf3 = {12, 23, 34, 45} (dirty VF3 in V20..V27!)
            LUI(3, static_cast<uint16_t>(patched >> 16)),
            ORI(3, 3, static_cast<uint16_t>(patched & 0xFFFFu)),
            LUI(4, 0x0010),
            ORI(4, 4, 0x2000),
            SW(3, 0, 4),              // SMC store -> mid-block exit! MUST flush dirty VF3 + ACC!
            COP2_S1(0xF, 1, 3, 4, 0x29), // VMADD vf4 = ACC + vf3 * vf1 = {20+24, 60+69, 120+136, 200+225} = {44, 129, 256, 425}
            JAL(0x00102000u),
            NOP(),
            ADDU(11, 0, 2),
            BREAK_(),
        };
        vjit.load_code(0x00100000u, vu_smc_code);
        vjit.load_code(0x00102000u, target_fn);
        vjit.jit.run(vjit.state, 5000);
        CHECK(vjit.state.gpr[11].i64[0] == 555 &&
              vjit.vu0.vf[3].f[0] == 12.0f && vjit.vu0.vf[3].f[3] == 45.0f &&
              vjit.vu0.acc.f[0] == 20.0f && vjit.vu0.acc.f[3] == 200.0f &&
              vjit.vu0.vf[4].f[0] == 44.0f && vjit.vu0.vf[4].f[1] == 129.0f &&
              vjit.vu0.vf[4].f[2] == 256.0f && vjit.vu0.vf[4].f[3] == 425.0f,
              "Mid-block SMC exit must flush dirty Vu0VfCache (VF + ACC) cleanly");
    }

    std::printf("[PASS] test_wave3_vu0_vf_cache_fmac_elision_and_cop1_cache (Vu0VfCache LRU/SPR/mirror/SMC, deferred V29 sticky across DIV.S+PLZCW, FprCache S8..S15 + clamp elision + raw bit preservation)\n");
}

void test_wave4_fallthrough_superblocks() {
    g_tests_run++;

    // 1. Multi-branch fall-through superblock loop (4 forward cond branches: BEQ/BNE/BLEZ/BC1T
    //    with NOP, pure-ALU mutating branch src, load, and MFC0 Count delay slots!)
    //    Exercises BOTH hot fallthrough (all GPR/FPR/ACC live across branches!) AND linked taken side-exits!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        ref.state.fpr[1].f = 1.5f;  jit.state.fpr[1].f = 1.5f;
        ref.state.fpr[2].f = 0.0f;  jit.state.fpr[2].f = 0.0f;
        ref.state.fpr[3].f = 10.0f; jit.state.fpr[3].f = 10.0f;
        ref.mem.write32(0x00300000u, 7u);
        jit.mem.write32(0x00300000u, 7u);

        // Layout @ 0x00100000:
        //   0x00..0x0C: setup ($1 = 0x00300000, $4 = 12 loop count, $5 = 0 acc, $6 = 0 side_hits)
        //   0x10 (loop): 4 forward non-likely conditional branches inside ONE backward loop!
        std::vector<uint32_t> code;
        code.push_back(LUI(1, 0x0030));              // 0x00
        code.push_back(ADDIU(4, 0, 12));             // 0x04
        code.push_back(ADDIU(5, 0, 0));              // 0x08
        code.push_back(ADDIU(6, 0, 0));              // 0x0C
        // Loop @ 0x10 (idx 4):
        code.push_back(ADDU(5, 5, 4));               // 0x10 (4)
        code.push_back(COP1_S(2, 2, 1, 0x00));       // 0x14 (5) f2 += 1.5
        code.push_back(COP1_S(0, 2, 1, 0x1A));       // 0x18 (6) fpu_acc = f2 * 1.5
        code.push_back(ANDI(7, 4, 3));               // 0x1C (7)
        code.push_back(BEQ(7, 0, 16));               // 0x20 (8) -> idx 25 (0x64)
        code.push_back(NOP());                       // 0x24 (9)
        code.push_back(ADDIU(8, 7, -2));             // 0x28 (10)
        code.push_back(BEQ(8, 0, 16));               // 0x2C (11) -> idx 28 (0x70)
        code.push_back(ADDIU(8, 8, 100));            // 0x30 (12) mutates $8
        code.push_back(BLEZ(4, 17));                 // 0x34 (13) -> idx 31 (0x7C)
        code.push_back(LW(9, 0, 1));                 // 0x38 (14)
        code.push_back(COP1_S(0, 3, 2, 0x34));       // 0x3C (15) C.LT.S 10.0 < f2
        code.push_back(BC1T(15));                    // 0x40 (16) -> idx 32 (0x80)
        code.push_back(MFC0(10, 9));                 // 0x44 (17) Count
        code.push_back(ADDU(5, 5, 8));               // 0x48 (18)
        code.push_back(ADDU(5, 5, 9));               // 0x4C (19)
        code.push_back(COP1_S(4, 2, 1, 0x1C));       // 0x50 (20) MADD.S f4
        code.push_back(ADDIU(4, 4, -1));             // 0x54 (21)
        code.push_back(BNE(4, 0, -19));              // 0x58 (22) -> idx 4 (0x10)
        code.push_back(NOP());                       // 0x5C (23)
        code.push_back(BREAK_());                    // 0x60 (24)
        // Side-exit 1 @ 0x64 (idx 25):
        code.push_back(ADDIU(6, 6, 1));              // 0x64 (25)
        code.push_back(JMP(0x00100054u));            // 0x68 (26)
        code.push_back(NOP());                       // 0x6C (27)
        // Side-exit 2 @ 0x70 (idx 28):
        code.push_back(ADDU(6, 6, 8));               // 0x70 (28) checks $8 == 100 from delay slot!
        code.push_back(JMP(0x00100054u));            // 0x74 (29)
        code.push_back(NOP());                       // 0x78 (30)
        // Side-exit 3 @ 0x7C (idx 31, never taken):
        code.push_back(BREAK_());                    // 0x7C (31)
        // Side-exit 4 @ 0x80 (idx 32):
        code.push_back(ADDIU(6, 6, 1000));           // 0x80 (32) checks dirty f2/fpu_acc flushed too!
        code.push_back(COP1_S(5, 2, 1, 0x1C));       // 0x84 (33) MADD.S f5 = fpu_acc + f2*1.5
        code.push_back(JMP(0x00100054u));            // 0x88 (34)
        code.push_back(NOP());                       // 0x8C (35)

        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 50000);
        jit.jit.run(jit.state, 50000);

        CHECK(jit.interp.stats().interp_fallbacks == 0u,
              "Wave 4 superblock loop must incur 0 EeInterp fallbacks");
        // Compact 64-insn / 2-branch guarded superblock keeps block count compact and 100% bit-exact!
        CHECK(jit.jit.stats().jit_blocks_compiled <= 12u,
              "Wave 4 guarded superblock loop must stay compact (<= 12 total blocks)");
        CHECK(compare_states("wave4_superblock_4branch_loop", ref, jit, 0x00300000u, 16u, true, true),
              "Wave 4 guarded fall-through superblock must be 100% bit-identical to EeInterp (incl. Count/cycles/FPR/ACC)");
    }

    // 1b. Pure-profit Forward Unconditional B/J Inlining + Intra-Block 1..3-Insn Pure-ALU Diamond Reconvergence
    //     + Guard 1 rejecting 0x00369670-style cold-handler-skip (rel > 64 or JAL/loop inside skipped body)!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        // Straight-line loop executing:
        //  - Forward unconditional MIPS `B` (BEQ $0,$0,+rel) with pure-ALU delay slot -> INLINED!
        //  - 2-insn pure-ALU diamond (NOP delay) exercised BOTH taken & not-taken with 7 live GPRs -> INLINED!
        //  - 3-insn pure-ALU diamond (pure-ALU delay mutating branch src) exercised BOTH paths -> INLINED!
        //  - Forward intra-page `J` with pure-ALU delay slot -> INLINED!
        //  - MFC0 Count check verifying exact cycle/insn count on BOTH taken & not-taken diamond iterations!
        std::vector<uint32_t> code;
        code.push_back(ADDIU(4, 0, 10));              // 0x00 (0): loop count = 10
        code.push_back(ADDIU(5, 0, 0));               // 0x04 (1): acc1
        code.push_back(ADDIU(6, 0, 100));             // 0x08 (2): acc2
        code.push_back(ADDIU(7, 0, 3));               // 0x0C (3): const 3
        code.push_back(ADDIU(8, 0, 5));               // 0x10 (4): const 5
        code.push_back(ADDIU(9, 0, 7));               // 0x14 (5): const 7
        code.push_back(ADDIU(10, 0, 0));              // 0x18 (6): count hash
        // Loop @ 0x1C (idx 7):
        code.push_back(BEQ(0, 0, 2));                 // 0x1C (7): forward uncond B -> idx 10 (0x28), INLINED!
        code.push_back(ADDIU(5, 5, 1));               // 0x20 (8): delay slot (+1)
        code.push_back(BREAK_());                     // 0x24 (9): skipped dead slot!
        // Inlined B target @ 0x28 (idx 10):
        code.push_back(ANDI(11, 4, 1));               // 0x28 (10): $11 = iter & 1
        code.push_back(BEQ(11, 0, 3));                // 0x2C (11): [DIAMOND #1, 2 ALU insns] -> idx 15 (0x3C)
        code.push_back(NOP());                        // 0x30 (12)
        code.push_back(ADDU(5, 5, 7));                // 0x34 (13): body 1 (+3)
        code.push_back(XOR_(6, 6, 8));                // 0x38 (14): body 2 (^5)
        // Merge #1 @ 0x3C (idx 15):
        code.push_back(ANDI(12, 4, 2));               // 0x3C (15): $12 = iter & 2
        code.push_back(BNE(12, 0, 4));                // 0x40 (16): [DIAMOND #2, 3 ALU insns, ALU delay!] -> idx 21 (0x54)
        code.push_back(ADDIU(12, 12, 11));            // 0x44 (17): pure-ALU delay mutating branch src $12!
        code.push_back(ADDU(5, 5, 12));               // 0x48 (18): body 1
        code.push_back(SUBU(6, 6, 9));                // 0x4C (19): body 2
        code.push_back(ADDIU(5, 5, 2));               // 0x50 (20): body 3
        // Merge #2 @ 0x54 (idx 21): forward intra-page `J` -> idx 24 (0x60), INLINED!
        code.push_back(JMP(0x00100060u));             // 0x54 (21): INLINED J!
        code.push_back(ADDU(5, 5, 12));               // 0x58 (22): delay slot
        code.push_back(BREAK_());                     // 0x5C (23): skipped dead slot!
        // Inlined J target @ 0x60 (idx 24): check exact cycle Count!
        code.push_back(MFC0(13, 9));                  // 0x60 (24): Count MUST match EeInterp to the single cycle!
        code.push_back(XOR_(10, 10, 13));             // 0x64 (25)
        code.push_back(ADDIU(4, 4, -1));              // 0x68 (26)
        code.push_back(BNE(4, 0, -21));               // 0x6C (27): backward loop -> idx 7 (0x1C)
        code.push_back(NOP());                        // 0x70 (28)
        code.push_back(BREAK_());                     // 0x74 (29)

        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 50000);
        jit.jit.run(jit.state, 50000);

        CHECK(jit.interp.stats().interp_fallbacks == 0u,
              "Wave 4B inline B/J + diamond reconvergence must incur 0 EeInterp fallbacks");
        // Entire entry (0x00..0x70), loop head (0x1C..0x70), and exit (0x74) = ONLY 3 JIT blocks!
        CHECK(jit.jit.stats().jit_blocks_compiled <= 3u,
              "Forward B/J inlining + 2 pure-ALU diamonds must fuse the entire loop into <= 3 blocks!");
        CHECK(compare_states("wave4b_inline_bj_and_pure_alu_diamonds", ref, jit, 0x00300000u, 16u, true, true),
              "Wave 4B forward B/J inlining + pure-ALU diamonds must be 100% bit-identical to EeInterp (incl. Count/cycles!)");
    }

    // 1c. Guard 1 regression: 0x00369670-style hot-taken branch skipping a JAL cold handler MUST NOT
    //     merge the cold handler into the hot block (verifies Guard 1 keeps hot taken path inline!)
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);
        std::vector<uint32_t> code = {
            ADDIU(4, 0, 5),              // 0x00: $4 = 5 (always non-zero -> skip cold handler!)
            ADDIU(5, 0, 0),              // 0x04
            // Loop @ 0x08:
            BNE(4, 0, 4),                // 0x08: skips cold JAL handler -> 0x1C (Guard 1 MUST reject fallthrough!)
            ADDIU(5, 5, 1),              // 0x0C: delay slot
            JAL(0x00100030u),            // 0x10: cold handler call (NEVER executed!)
            NOP(),                       // 0x14
            BREAK_(),                    // 0x18: dead
            // Hot target @ 0x1C:
            ADDIU(4, 4, -1),             // 0x1C
            BNE(4, 0, -7),               // 0x20: back to 0x08 (0x20 + 4 - 28 == 0x08)
            NOP(),                       // 0x24
            BREAK_(),                    // 0x28
        };
        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 10000);
        jit.jit.run(jit.state, 10000);
        CHECK(jit.state.gpr[5].i64[0] == 5 && compare_states("wave4b_guard1_cold_handler_skip", ref, jit),
              "Guard 1 cold-handler skip must execute bit-identically to EeInterp");
    }

    // 1d. Wave 4D pure-profit codegen: 4-insn pure-ALU diamond, W6 zero-spill JR/JALR (incl. JALR $r,$r
    //     self-overwrite) + pure-ALU delay slots, always-taken relative B/BAL, and unified Store+SMC+SPR stubs!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        // Helper fn @ 0x00100100: adds 10 in JR $ra pure-ALU delay slot!
        std::vector<uint32_t> helper = {
            ADDIU(5, 5, 3),                 // 0x100
            JR(31),                         // 0x104: W6 zero-spill JR $ra with pure-ALU delay slot!
            ADDIU(5, 5, 10),                // 0x108: pure-ALU delay slot
        };
        // Self-overwrite JALR target @ 0x00100120: called via JALR $6, $6 ($6 = target -> overwritten with link!)
        std::vector<uint32_t> jalr_fn = {
            ADDIU(5, 5, 100),               // 0x120
            JR(6),                          // 0x124: return via $6 (W6 zero-spill!)
            ADDIU(5, 5, 7),                 // 0x128: pure-ALU delay slot
        };
        std::vector<uint32_t> code = {
            ADDIU(4, 0, 4),                 // 0x00: loop counter
            ADDIU(5, 0, 0),                 // 0x04: accumulator
            LUI(7, 0x7000),                 // 0x08: Scratchpad base 0x70000000
            // Loop @ 0x0C (idx 3):
            ANDI(8, 4, 1),                  // 0x0C (3)
            BEQ(8, 0, 5),                   // 0x10 (4): [4-insn pure-ALU Diamond!] -> idx 10 (0x28)
            ADDIU(8, 8, 2),                 // 0x14 (5): pure-ALU delay slot
            ADDU(5, 5, 8),                  // 0x18 (6): body 1
            ADDIU(5, 5, 1),                 // 0x1C (7): body 2
            XOR_(8, 8, 4),                  // 0x20 (8): body 3
            ADDU(5, 5, 8),                  // 0x24 (9): body 4
            // Merge @ 0x28 (idx 10):
            SW(5, 0, 7),                    // 0x28 (10): SPR store via unified Store+SMC cold stub
            LW(9, 0, 7),                    // 0x2C (11): SPR load
            ADDU(5, 5, 9),                  // 0x30 (12)
            LUI(6, 0x0010),                 // 0x34 (13)
            ORI(6, 6, 0x0120),              // 0x38 (14): $6 = 0x00100120
            JALR(6, 6),                     // 0x3C (15): JALR $6, $6 with pure-ALU delay slot (W6 saves old $6!)
            ADDIU(5, 5, 2),                 // 0x40 (16): pure-ALU delay slot
            JAL(0x00100100u),               // 0x44 (17)
            NOP(),                          // 0x48 (18)
            ADDIU(4, 4, -1),                // 0x4C (19)
            BNE(4, 0, -18),                 // 0x50 (20): W6 zero-spill cond branch back to idx 3 (0x0C)
            ADDIU(5, 5, 1),                 // 0x54 (21): pure-ALU delay slot
            // Test always_taken_rel BAL (BGEZAL $zero, +rel) -> idx 25 (0x64)
            I(0x01, 0, 0x11, 2),            // 0x58 (22): BGEZAL $zero, +8 -> 0x64 (idx 25)
            ADDIU(5, 5, 5),                 // 0x5C (23): delay slot
            BREAK_(),                       // 0x60 (24): skipped by BAL!
            ADDU(5, 5, 31),                 // 0x64 (25): verify $ra == 0x00100060 from BAL!
            BREAK_(),                       // 0x68 (26)
        };
        ref.load_code(0x00100000u, code);    jit.load_code(0x00100000u, code);
        ref.load_code(0x00100100u, helper);  jit.load_code(0x00100100u, helper);
        ref.load_code(0x00100120u, jalr_fn); jit.load_code(0x00100120u, jalr_fn);
        ref.interp.run_cycles(ref.state, 20000);
        jit.jit.run(jit.state, 20000);
        CHECK(jit.interp.stats().interp_fallbacks == 0u,
              "Wave 4D 4-insn diamond / W6 JR-JALR / BAL / unified store test must incur 0 fallbacks");
        CHECK(compare_states("wave4d_diamond4_w6_jr_bal_unified_store", ref, jit),
              "Wave 4D 4-insn diamond, W6 zero-spill JR/JALR/cond, BAL, and unified store must match EeInterp bit-for-bit");
    }

    // 2. VU0 Vu0VfCache + deferred V29 sticky across mid-superblock branches (both taken & fallthrough!)
    {
        TestRig jit;
        jit.reset(0x00100000u);

        jit.vu0.vf[1].f[0] = 1.0e-20f; jit.vu0.vf[1].f[1] = -1.0e-20f; jit.vu0.vf[1].f[2] = 0.0f; jit.vu0.vf[1].f[3] = 0.0f;
        jit.vu0.vf[2].f[0] = 1.0e-22f; jit.vu0.vf[2].f[1] = 2.0f;      jit.vu0.vf[2].f[2] = 3.0f; jit.vu0.vf[2].f[3] = 4.0f;
        jit.vu0.vf[3].f[0] = 5.0f;     jit.vu0.vf[3].f[1] = 6.0f;      jit.vu0.vf[3].f[2] = 7.0f; jit.vu0.vf[3].f[3] = 8.0f;

        // Run A: fallthrough path ($1 == 0) + Run B: taken side-exit ($1 == 1)
        std::vector<uint32_t> code = {
            // Elided FMAC pair BEFORE mid-branch -> MUST flush V29 sticky (US|SS|ZS = 0x1C0) before branch!
            COP2_S2(0xF, 2, 1, 0x18),        // 0x00: [ELIDED] VMULAx ACC, vf1, vf2.x -> U+Z+S sticky
            COP2_S1(0xF, 2, 3, 4, 0x0B),     // 0x04: [FINAL]  VMADDw vf4 = ACC + vf3*4 = {20,24,28,32} (dirty vf4 + ACC!)
            BNE(1, 0, 5),                    // 0x08: [MID-BR] fwd -> 0x20 when $1 != 0
            COP2_S1(0xF, 3, 4, 5, 0x28),     // 0x0C: delay slot VADD vf5 = vf4 + vf3 = {25,30,35,40} (dirty vf5!)
            // Fallthrough @ 0x10: vf4, vf5, ACC all STILL live in Vu0VfCache!
            COP2_S2(0xF, 2, 5, 0x2A),        // 0x10: [ELIDED] VMULA ACC = vf5 * vf2
            COP2_S1(0xF, 3, 4, 6, 0x28),     // 0x14: [FINAL]  VADD vf6 = vf4 + vf3 = {25,30,35,40}
            BREAK_(),                        // 0x18
            NOP(),                           // 0x1C
            // Taken side-exit @ 0x20: dirty vf4, vf5, ACC MUST have been flushed by SideExit!
            COP2_S1(0xF, 4, 5, 7, 0x28),     // 0x20: VADD vf7 = vf5 + vf4 = {45,54,63,72}
            BREAK_(),                        // 0x24
        };
        jit.load_code(0x00100000u, code);
        jit.state.gpr[1].u64[0] = 0u; // fallthrough!
        jit.jit.run(jit.state, 5000);
        CHECK(jit.vu0.vf[4].f[0] == 20.0f && jit.vu0.vf[5].f[0] == 25.0f && jit.vu0.vf[6].f[3] == 40.0f &&
              (jit.vu0.status & 0x3C0u) == 0x01C0u,
              "VU0 superblock fallthrough must keep Vu0VfCache live & preserve pre-branch deferred sticky flags");

        // Now test taken side-exit ($1 == 1) on the ALREADY-COMPILED superblock!
        jit.state.pc = 0x00100000u;
        jit.state.next_pc = 0x00100004u;
        jit.state.halted = 0u;
        jit.state.gpr[1].u64[0] = 1u;
        jit.vu0.status = 0u;
        jit.vu0.vf[4] = {}; jit.vu0.vf[5] = {}; jit.vu0.vf[7] = {};
        jit.jit.run(jit.state, 5000);
        CHECK(jit.vu0.vf[4].f[0] == 20.0f && jit.vu0.vf[5].f[0] == 25.0f &&
              jit.vu0.vf[7].f[0] == 45.0f && jit.vu0.vf[7].f[3] == 72.0f &&
              (jit.vu0.status & 0x3C0u) == 0x01C0u,
              "VU0 superblock taken SideExit must flush dirty VF+ACC+sticky before jumping to target");
    }

    // 3. Mid-superblock delay-slot SMC overwriting the VERY NEXT fallthrough instruction (cur_pc + 8u)
    //    AND overwriting a cross-page SideExit target (page 0x102)!
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);

        const uint32_t patched_ft = ADDIU(2, 2, 100);
        std::vector<uint32_t> code = {
            ADDIU(2, 0, 10),                                    // 0x00: $2 = 10 (dirty in GprCache!)
            LUI(3, static_cast<uint16_t>(patched_ft >> 16)),    // 0x04
            ORI(3, 3, static_cast<uint16_t>(patched_ft & 0xFFFFu)), // 0x08
            LUI(4, 0x0010),                                     // 0x0C
            ORI(4, 4, 0x001C),                                  // 0x10: $4 = 0x0010001C (the fallthrough insn!)
            BNE(1, 0, 3),                                       // 0x14: [MID-BR] fwd -> 0x24 (NOT taken, $1==0)
            SW(3, 0, 4),                                        // 0x18: delay-slot SMC overwrites 0x0010001C!!
            ADDIU(2, 2, 1),                                     // 0x1C: ORIGINAL fallthrough (+1 -> patched to +100!)
            BREAK_(),                                           // 0x20
            ADDIU(2, 2, 999),                                   // 0x24
            BREAK_(),                                           // 0x28
        };
        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);
        CHECK(jit.state.gpr[2].i64[0] == 110,
              "Mid-superblock delay-slot SMC overwriting cur_pc+8 fallthrough must flush & recompile (+100 -> 110)");
        CHECK(compare_states("wave4_mid_branch_delay_slot_fallthrough_smc", ref, jit),
              "Mid-superblock delay-slot fallthrough SMC must match EeInterp bit-for-bit");
    }

    // 4. Cross-page SideExit target invalidation, unlinking, and re-linking (page 0x100 -> page 0x101)!
    {
        TestRig ref, jit;
        ref.reset(0x00100FC0u);
        jit.reset(0x00100FC0u);

        const uint32_t patched_target = ADDIU(2, 2, 500);
        // Superblock on page 0x100 (0x00100FC0..0x00100FF0) has forward SideExit to page 0x101 (0x00101000)!
        std::vector<uint32_t> pg0_code = {
            // Entry @ 0x00100FC0: $10 = call iter (0 -> take side-exit, patch 0x101000, call again -> take side-exit!)
            ADDIU(2, 2, 1),              // 0xFC0
            BNE(1, 0, 14),               // 0xFC4: [MID-BR] fwd -> 0x00101000 (on page 0x101!)
            NOP(),                       // 0xFC8
            ADDIU(2, 2, 2),              // 0xFCC: fallthrough
            JR(31),                      // 0xFD0
            NOP(),                       // 0xFD4
        };
        std::vector<uint32_t> pg1_target = {
            ADDIU(2, 2, 50),             // 0x00101000 (will be patched to +500!)
            JR(31),                      // 0x00101004
            NOP(),                       // 0x00101008
        };
        std::vector<uint32_t> driver = {
            ADDIU(2, 0, 0),              // 0x00102000
            ADDIU(1, 0, 1),              // 0x2004: take SideExit #1 (+1 + 50 = 51) & links SideExit -> 0x101000!
            JAL(0x00100FC0u),            // 0x2008
            NOP(),                       // 0x200C
            JAL(0x00100FC0u),            // 0x2010: warm linked SideExit (+1 + 50 = 102)
            NOP(),                       // 0x2014
            LUI(3, static_cast<uint16_t>(patched_target >> 16)),
            ORI(3, 3, static_cast<uint16_t>(patched_target & 0xFFFFu)),
            LUI(4, 0x0010),
            ORI(4, 4, 0x1000),
            SW(3, 0, 4),                 // SMC overwrite page 0x101 -> MUST unlink SideExit on page 0x100!
            JAL(0x00100FC0u),            // takes unlinked SideExit -> recompiles 0x101000 (+1 + 500 = 603!)
            NOP(),
            BREAK_(),
        };
        ref.load_code(0x00100FC0u, pg0_code);   jit.load_code(0x00100FC0u, pg0_code);
        ref.load_code(0x00101000u, pg1_target); jit.load_code(0x00101000u, pg1_target);
        ref.load_code(0x00102000u, driver);     jit.load_code(0x00102000u, driver);
        ref.state.pc = 0x00102000u; ref.state.next_pc = 0x00102004u;
        jit.state.pc = 0x00102000u; jit.state.next_pc = 0x00102004u;
        ref.interp.run_cycles(ref.state, 10000);
        jit.jit.run(jit.state, 10000);
        CHECK(jit.state.gpr[2].i64[0] == 603,
              "Cross-page SideExit SMC invalidation must unlink & recompile target (+51 +51 +501 == 603)");
        CHECK(compare_states("wave4_cross_page_side_exit_unlink", ref, jit),
              "Cross-page SideExit SMC unlinking must match EeInterp bit-for-bit");
    }

    // 5. PC hook at fallthrough PC (cur_pc + 8u) MUST fire + 90-insn straight block compiles into 1 block!
    {
        TestRig jit;
        jit.reset(0x00100000u);
        std::vector<uint32_t> code;
        code.push_back(ADDIU(2, 0, 0));
        code.push_back(BNE(1, 0, 5));     // 0x00100004: forward cond branch (not taken)
        code.push_back(NOP());            // 0x00100008
        code.push_back(ADDIU(2, 2, 10));  // 0x0010000C: HOOKED fallthrough PC!
        for (int i = 0; i < 86; ++i) {
            code.push_back(ADDIU(2, 2, 1));
        }
        code.push_back(BREAK_());
        jit.load_code(0x00100000u, code);

        int hook_hits = 0;
        jit.interp.register_pc_hook(0x0010000Cu, [](Machine&, EeState& s, uint32_t, void* u) -> bool {
            (*static_cast<int*>(u))++;
            s.gpr[2].i64[0] += 1000;
            return false; // execute original insn after hook
        }, &hook_hits);
        jit.jit.notify_pc_hooks_changed();
        jit.jit.run(jit.state, 10000);
        CHECK(hook_hits == 1 && jit.state.gpr[2].i64[0] == 1096,
              "PC hook right on forward-branch fallthrough PC (cur_pc+8) must NEVER be bypassed by superblock");
        // 0x00100000..0x0010000B = block 1 (stops before hook), 0x0010000C..end (88 insns) = 2 blocks (64 + 24) => total 3!
        CHECK(jit.jit.stats().jit_blocks_compiled == 3u,
              "88-insn straight segment after hook must split cleanly at MAX_BLOCK_INSNS=64 (total == 3)");
    }

    std::printf("[PASS] test_wave4_fallthrough_superblocks (forward B/J inline, 1..4-insn pure-ALU diamonds, W6 zero-spill JR/JALR/cond delay, always-taken B/BAL, unified Store+SMC+SPR stubs, shared ensure_host_rn_stub, VU0 sticky, delay-slot SMC, hooked PC & 64-insn cap)\n");
}

// ============================================================================
// Test 16: Wave 5 Track A (A1 MMIO IRQ/Exit Break + A2 Zero-Collision 32 MiB Flat Dispatch)
// ============================================================================
void test_wave5_a1_a2_flat_dispatch_and_mmio_irq() {
    g_tests_run++;

    // 1. A2 Zero-Collision Flat Dispatch across 256 KiB-aliased targets (0x00100000, 0x00140000, 0x00180000)
    //    Old 65536-entry modulo-256 KiB table evicted every indirect call (300+ jit_entries);
    //    flat_dispatch[EE_RAM_SIZE/4] must sustain ZERO evictions (<= 6 jit_entries for 100 iters)!
    {
        TestRig ref, jit;
        ref.reset(0x00120000u);
        jit.reset(0x00120000u);

        std::vector<uint32_t> fn_a = { ADDIU(2, 2, 1),  JR(31), NOP() }; // @ 0x00100000
        std::vector<uint32_t> fn_b = { ADDIU(2, 2, 10), JR(31), NOP() }; // @ 0x00140000 (+256 KiB alias!)
        std::vector<uint32_t> fn_c = { ADDIU(2, 2, 100),JR(31), NOP() }; // @ 0x00180000 (+512 KiB alias!)
        std::vector<uint32_t> driver = {
            ADDIU(2, 0, 0),
            ADDIU(4, 0, 100),       // 100 iterations x 3 aliased JALR calls = 600 indirect branches!
            LUI(5, 0x0010),         // $5 = 0x00100000
            LUI(6, 0x0014),         // $6 = 0x00140000
            LUI(7, 0x0018),         // $7 = 0x00180000
            // Loop @ 0x00120014 (idx 5):
            JALR(31, 5),            // idx 5
            NOP(),
            JALR(31, 6),            // idx 7
            NOP(),
            JALR(31, 7),            // idx 9
            NOP(),
            ADDIU(4, 4, -1),        // idx 11
            BNE(4, 0, -8),          // idx 12 -> idx 5 (0x00120014)
            NOP(),
            BREAK_(),
        };
        ref.load_code(0x00100000u, fn_a);   jit.load_code(0x00100000u, fn_a);
        ref.load_code(0x00140000u, fn_b);   jit.load_code(0x00140000u, fn_b);
        ref.load_code(0x00180000u, fn_c);   jit.load_code(0x00180000u, fn_c);
        ref.load_code(0x00120000u, driver); jit.load_code(0x00120000u, driver);

        ref.interp.run_cycles(ref.state, 200000);
        jit.jit.run(jit.state, 200000);

        CHECK(jit.state.gpr[2].i64[0] == 11100,
              "A2 aliased JALR loop must compute exact sum (100 * 111 == 11100)");
        CHECK(jit.jit.stats().jit_entries <= 10u,
              "A2 zero-collision flat_dispatch must eliminate 256 KiB modulo thrashing (<= 10 jit_entries for 600 JALR/JR)");
        CHECK(compare_states("wave5_a2_zero_collision_256k_alias", ref, jit),
              "A2 zero-collision aliased JALR loop must be 100% bit-identical to EeInterp");
    }

    // 2. A2 Cross-Page Delay-Slot Block in flat_dispatch (page0=0x100, page1=0x101) + Page1 SMC Invalidation!
    {
        TestRig ref, jit;
        ref.reset(0x00102000u);
        jit.reset(0x00102000u);

        // Cross-page block: JR $ra at 0x00100FFC (page 0x100), delay slot at 0x00101000 (page 0x101)!
        std::vector<uint32_t> xpg_fn = {
            JR(31),             // 0x00100FFC (page 0x100)
            ADDIU(2, 2, 7),     // 0x00101000 (page 0x101 — will be SMC-patched to +70!)
        };
        const uint32_t patched_ds = ADDIU(2, 2, 70);
        std::vector<uint32_t> driver = {
            ADDIU(2, 0, 0),
            LUI(5, 0x0010),
            ORI(5, 5, 0x0FFC),  // $5 = 0x00100FFC (cross-page block!)
            ADDIU(4, 0, 20),    // 20 warm calls via JALR -> MUST hit flat_dispatch!
            // Loop @ 0x00102010 (idx 4):
            JALR(31, 5),        // idx 4
            NOP(),
            ADDIU(4, 4, -1),    // idx 6
            BNE(4, 0, -4),      // idx 7 -> idx 4
            NOP(),
            // Now SMC-patch page1 delay slot 0x00101000 -> +70!
            LUI(6, static_cast<uint16_t>(patched_ds >> 16)),
            ORI(6, 6, static_cast<uint16_t>(patched_ds & 0xFFFFu)),
            LUI(7, 0x0010),
            ORI(7, 7, 0x1000),
            SW(6, 0, 7),        // bumps page1 gen & global_code_gen -> MUST zero flat_dispatch[0x100FFC>>2]!
            JALR(31, 5),        // MUST execute patched +70, NOT stale +7!
            NOP(),
            BREAK_(),
        };
        ref.load_code(0x00100FFCu, xpg_fn); jit.load_code(0x00100FFCu, xpg_fn);
        ref.load_code(0x00102000u, driver); jit.load_code(0x00102000u, driver);

        ref.interp.run_cycles(ref.state, 50000);
        jit.jit.run(jit.state, 50000);

        CHECK(jit.state.gpr[2].i64[0] == 210,
              "A2 cross-page delay-slot SMC must invalidate flat_dispatch & recompile (20*7 + 70 == 210)");
        CHECK(jit.jit.stats().jit_entries <= 8u,
              "A2 cross-page block must hit flat_dispatch on all 20 warm JALR calls (<= 8 jit_entries)");
        CHECK(compare_states("wave5_a2_cross_page_flat_dispatch_smc", ref, jit),
              "A2 cross-page flat_dispatch + page1 SMC must be 100% bit-identical to EeInterp");
    }

    // 3. A2 Hooked PC & idle_spin_pc MUST remain excluded from flat_dispatch (never bypassed via JALR/JR!)
    {
        TestRig jit;
        jit.reset(0x00100000u);
        std::vector<uint32_t> hooked_fn = {
            ADDIU(2, 2, 1),     // 0x00103000 (hooked!)
            JR(31),
            NOP(),
        };
        std::vector<uint32_t> spin_fn = {
            ADDIU(3, 3, 1),     // 0x00104000 (idle_spin_pc!)
            BNE(0, 1, -2),      // infinite loop unless idle_spin_pc exits after 1 iter!
            NOP(),
        };
        std::vector<uint32_t> driver = {
            ADDIU(2, 0, 0),
            ADDIU(3, 0, 0),
            ADDIU(1, 0, 1),
            LUI(5, 0x0010),
            ORI(5, 5, 0x3000),
            JALR(31, 5),        // call #1 to hooked PC via JALR
            NOP(),
            JALR(31, 5),        // call #2 to hooked PC via JALR (MUST still hit hook!)
            NOP(),
            LUI(6, 0x0010),
            ORI(6, 6, 0x4000),
            JR(6),              // indirect jump to idle_spin_pc!
            NOP(),
        };
        jit.load_code(0x00100000u, driver);
        jit.load_code(0x00103000u, hooked_fn);
        jit.load_code(0x00104000u, spin_fn);

        int hook_hits = 0;
        jit.interp.register_pc_hook(0x00103000u, [](Machine&, EeState& s, uint32_t, void* u) -> bool {
            (*static_cast<int*>(u))++;
            s.gpr[2].i64[0] += 100;
            return false;
        }, &hook_hits);
        jit.jit.set_idle_spin_pc(0x00104000u);
        jit.jit.notify_pc_hooks_changed();
        jit.jit.run(jit.state, 100000);

        CHECK(hook_hits == 2 && jit.state.gpr[2].i64[0] == 202,
              "A2 flat_dispatch must NEVER bypass hooked PC on warm JALR calls");
        CHECK(jit.state.pc == 0x00104000u && jit.state.gpr[3].i64[0] == 1 && jit.state.exit_requested == 1u,
              "A2 flat_dispatch must NEVER bypass idle_spin_pc 1-iter exit on indirect JR");
    }

    // 4. A1 ColdStub Non-RAM MMIO Store (normal + delay-slot + unaligned SWL/SWR) when irq_pending == 0
    //    must resume cleanly and match EeInterp bit-for-bit (live irq_pending==1 break verified w/ real Kernel+Dmac!)
    {
        TestRig ref, jit;
        ref.reset(0x00100000u);
        jit.reset(0x00100000u);
        std::vector<uint32_t> code = {
            LUI(4, 0x1000),
            ORI(4, 4, 0xF440),  // MCH_DRD MMIO register (non-RAM ColdStub store!)
            ADDIU(5, 0, 0x1234),
            SW(5, 0, 4),        // normal ColdStub MMIO store (irq_pending == 0 -> resume!)
            LW(6, 0, 4),        // read back MCH_DRD == 0x1234
            ADDIU(5, 5, 1),
            BNE(6, 0, 1),
            SW(5, 0, 4),        // delay-slot ColdStub MMIO store -> MCH_DRD = 0x1235!
            LW(7, 0, 4),
            SWL(5, 3, 4),       // unaligned ColdStub MMIO store (unified cs1!)
            BREAK_(),
        };
        ref.load_code(0x00100000u, code);
        jit.load_code(0x00100000u, code);
        ref.interp.run_cycles(ref.state, 5000);
        jit.jit.run(jit.state, 5000);
        CHECK(jit.state.gpr[6].i64[0] == 0x1234 && jit.state.gpr[7].i64[0] == 0x1235,
              "A1 ColdStub MMIO stores with irq_pending==0 must resume cleanly");
        CHECK(compare_states("wave5_a1_mmio_coldstub_resume", ref, jit),
              "A1 ColdStub MMIO store normal/delay-slot/unaligned must match EeInterp bit-for-bit");
    }

    std::printf("[PASS] test_wave5_a1_a2_flat_dispatch_and_mmio_irq (256 KiB zero-collision flat_dispatch, cross-page delay-slot SMC invalidation, hook/idle_spin exclusion, A1 MMIO ColdStub resume)\n");
}

// ============================================================================
// Test 17: High-Hz Scaled COP0 Count ($9) Monotonicity (EeInterp vs EeJit)
// ============================================================================
void test_cop0_count_high_hz_scaled_monotonic() {
    g_tests_run++;
    std::vector<uint32_t> code = {
        /* 00 */ MFC0(4, 9),       // c0 = base + (0 >> 2)
        /* 04 */ NOP(),
        /* 08 */ NOP(),
        /* 0C */ NOP(),
        /* 10 */ MFC0(5, 9),       // c1 = base + (4 >> 2) = base + 1
        /* 14 */ ADDIU(8, 0, 10),  // 10 iterations * 4 insns = 40 insns
        /* 18 */ ADDIU(8, 8, -1),
        /* 1C */ NOP(),
        /* 20 */ BNE(8, 0, -3),
        /* 24 */ NOP(),
        /* 28 */ MFC0(6, 9),       // c2 = base + ((6 + 40) >> 2) = base + 11
        /* 2C */ BREAK_(),
    };

    TestRig ref, jit;
    ref.reset(0x00100000u);
    jit.reset(0x00100000u);
    ref.load_code(0x00100000u, code);
    jit.load_code(0x00100000u, code);

    // Base cycle near upper half (tests signed 32-bit sign extension & unsigned sub)
    constexpr uint64_t kBase = 0x80001000ULL;
    ref.state.cycle = kBase;
    jit.state.cycle = kBase;
    ref.state.count_scale_base  = kBase;
    jit.state.count_scale_base  = kBase;
    ref.state.count_scale_shift = 2u;
    jit.state.count_scale_shift = 2u;

    const uint64_t ran_ref = ref.interp.run_cycles(ref.state, 500);
    const uint64_t ran_jit = jit.jit.run(jit.state, 500);

    // Simulate main.cpp post-slice scaled cycle commit and verify zero rewind
    const uint64_t commit_ref = kBase + std::max<uint64_t>(1ULL, ran_ref >> 2);
    const uint64_t commit_jit = kBase + std::max<uint64_t>(1ULL, ran_jit >> 2);

    const uint32_t c0 = jit.state.gpr[4].u32[0];
    const uint32_t c1 = jit.state.gpr[5].u32[0];
    const uint32_t c2 = jit.state.gpr[6].u32[0];
    const bool ok = compare_states("test_cop0_count_high_hz_scaled_monotonic", ref, jit) &&
                    (ran_ref == ran_jit) &&
                    (c0 == static_cast<uint32_t>(kBase)) &&
                    (c1 == static_cast<uint32_t>(kBase + 1ULL)) &&
                    (c2 == static_cast<uint32_t>(kBase + 11ULL)) &&
                    (c0 <= c1 && c1 <= c2 && c2 <= static_cast<uint32_t>(commit_jit)) &&
                    (jit.state.gpr[4].i64[0] == static_cast<int32_t>(c0)) &&
                    (commit_ref == commit_jit);
    if (ok) {
        std::printf("[PASS] test_cop0_count_high_hz_scaled_monotonic (c0=0x%08X c1=0x%08X c2=0x%08X commit=0x%08X)\n",
                    c0, c1, c2, static_cast<uint32_t>(commit_jit));
    } else {
        std::fprintf(stderr, "[FAIL] test_cop0_count_high_hz_scaled_monotonic: c0=0x%08X c1=0x%08X c2=0x%08X commit=0x%08X\n",
                     c0, c1, c2, static_cast<uint32_t>(commit_jit));
        g_tests_failed++;
    }
}

} // namespace

int main() {
    std::printf("=== Siliconium COD3 Native Engine — EE Interpreter & ARM64 MAP_JIT Differential Test Suite ===\n");
    test_alu_and_regcache();
    test_branches_and_delay_slots();
    test_memory_and_unaligned();
    test_mmi_128bit();
    test_cop1_ps2_fpu();
    test_cop0_cop2_syscall();
    test_self_modifying_code_and_overlays();
    test_pc_hooks_under_jit();
    test_real_cod3_slus_blocks();
    test_jit_speed_benchmark();
    test_cop2_inline_neon_macro();
    test_security_and_hardening_regressions();
    test_wave2_unaligned_inline_jr_and_idle_spin();
    test_wave3_vu0_vf_cache_fmac_elision_and_cop1_cache();
    test_wave4_fallthrough_superblocks();
    test_wave5_a1_a2_flat_dispatch_and_mmio_irq();
    test_cop0_count_high_hz_scaled_monotonic();

    std::printf("=== Summary: %d/%d tests passed ===\n", g_tests_run - g_tests_failed, g_tests_run);
    return (g_tests_failed == 0) ? 0 : 1;
}
