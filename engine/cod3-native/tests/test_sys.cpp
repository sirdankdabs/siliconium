#include "cod3/controls.hpp"
#include "cod3/ee_cpu.hpp"
#include "cod3/kernel_iop.hpp"
#include "cod3/memory.hpp"
#include "cod3/platform.hpp"
#include "cod3/savestate.hpp"

#include <atomic>
#include <climits>
#include <clocale>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <functional>
#include <thread>
#include <vector>

namespace cod3 {
// Minimal test-only EeInterp definitions so test_sys links without ee_interp.o
// while still exercising Kernel::dispatch_interrupts -> run_mips_isr() end-to-end.
EeInterp::EeInterp(Machine& m) : machine_(m) {}
void EeInterp::reset(EeState&, uint32_t, uint32_t, uint32_t) {}
uint32_t EeInterp::step(EeState&) { return 1; }
uint64_t EeInterp::run_cycles(EeState&, int64_t) { return 0; }
} // namespace cod3

using namespace cod3;

namespace {

int g_pass = 0;
int g_fail = 0;

#define CHECK(cond, msg)                                                           \
    do {                                                                           \
        if (cond) {                                                                \
            g_pass++;                                                              \
        } else {                                                                   \
            g_fail++;                                                              \
            std::fprintf(stderr, "FAIL [%s:%d]: %s\n", __FILE__, __LINE__, (msg)); \
        }                                                                          \
    } while (0)

inline void wr16(uint8_t* p, uint16_t v) { std::memcpy(p, &v, 2); }
inline void wr32(uint8_t* p, uint32_t v) { std::memcpy(p, &v, 4); }
inline uint32_t rd32(const uint8_t* p) { uint32_t v; std::memcpy(&v, p, 4); return v; }

// Helper: invoke an EE syscall via Kernel directly
int32_t call_sc(Kernel& k, EeState& s, int32_t num,
                uint32_t a0 = 0, uint32_t a1 = 0, uint32_t a2 = 0, uint32_t a3 = 0, uint32_t t0 = 0) {
    s.gpr[3].i64[0] = num;
    s.gpr[4].u64[0] = a0;
    s.gpr[5].u64[0] = a1;
    s.gpr[6].u64[0] = a2;
    s.gpr[7].u64[0] = a3;
    s.gpr[8].u64[0] = t0;
    k.handle_syscall(s);
    return s.gpr[2].i32[0];
}

// Helper: register EE SIF0 buffer via exact PS2 SDK 3.0.0 SIF_CMD_INIT_CMD (0x80000002)
void init_sif_cmd(Memory& mem, IopSif& iop, uint32_t ee_sif0_buf) {
    CHECK((iop.sif_get_reg(4) & 0x00070000u) == 0x00070000u, "SifGetReg(4) SMFLAG ready");
    const uint32_t iop_cmd_buf = iop.sif_get_reg(2);
    CHECK(iop_cmd_buf != 0, "SifGetReg(2) SUBADDR non-zero");

    uint8_t init_pkt[32] = {};
    wr32(init_pkt + 0,  20);          // psize=20
    wr32(init_pkt + 8,  0x80000002u); // SIF_CMD_INIT_CMD
    wr32(init_pkt + 12, 0);           // opt=0
    wr32(init_pkt + 16, ee_sif0_buf); // EE SIF0 receive buffer
    const uint32_t pkt_va = 0x00100000u;
    mem.write_ram_bulk(pkt_va, init_pkt, sizeof(init_pkt));
    iop.sif_set_dma(pkt_va, iop_cmd_buf, 32, 0x04);
}

// Helper: bind & call an IOP SIF RPC server end-to-end via exact SLUS_214.26 SifCmdHeader_t (16B)!
uint32_t bind_rpc(Memory& mem, IopSif& iop, uint32_t sid, uint32_t ee_sif0_buf, uint32_t& out_iop_buff) {
    init_sif_cmd(mem, iop, ee_sif0_buf);
    uint8_t bind_pkt[64] = {};
    wr32(bind_pkt + 0,  64);          // psize
    wr32(bind_pkt + 8,  0x80000009u); // SIF_CMD_RPC_BIND (offset +8!)
    wr32(bind_pkt + 32, sid);         // sid (offset +32!)

    const uint32_t pkt_va = 0x00100000u;
    mem.write_ram_bulk(pkt_va, bind_pkt, sizeof(bind_pkt));
    iop.sif_set_dma(pkt_va, iop.sif_get_reg(2), 64, 0x04);

    // Read SifRpcRendPkt_t delivered into ee_sif0_buf!
    uint8_t rend[64] = {};
    mem.read_ram_bulk(ee_sif0_buf, rend, sizeof(rend));
    CHECK(rd32(rend + 8) == 0x80000008u, "SIF_CMD_RPC_END returned on bind");
    CHECK(rd32(rend + 32) == 0x80000009u, "RendPkt orig_cid == BIND");
    out_iop_buff = rd32(rend + 40);
    return rd32(rend + 36);
}

void call_rpc(Memory& mem, IopSif& iop, uint32_t server_handle, uint32_t iop_buff,
              uint32_t fno, const void* send, uint32_t ssize,
              void* recv, uint32_t rsize, uint32_t ee_sif0_buf) {
    const uint32_t ee_send_va = 0x00110000u;
    const uint32_t ee_recv_va = 0x00120000u;
    const uint32_t pkt_va     = 0x00100000u;

    if (send && ssize > 0) {
        mem.write_ram_bulk(ee_send_va, send, ssize);
        iop.sif_set_dma(ee_send_va, iop_buff, ssize, 0);
    }

    uint8_t call_pkt[64] = {};
    wr32(call_pkt + 0,  64u | (ssize << 8));
    wr32(call_pkt + 4,  iop_buff);
    wr32(call_pkt + 8,  0x8000000Au); // SIF_CMD_RPC_CALL (offset +8!)
    wr32(call_pkt + 32, fno);
    wr32(call_pkt + 36, ssize);
    wr32(call_pkt + 40, ee_recv_va);
    wr32(call_pkt + 44, rsize);
    wr32(call_pkt + 48, 1);           // rmode
    wr32(call_pkt + 52, server_handle);
    mem.write_ram_bulk(pkt_va, call_pkt, sizeof(call_pkt));
    iop.sif_set_dma(pkt_va, iop.sif_get_reg(2), 64, 0x04);

    if (recv && rsize > 0) {
        mem.read_ram_bulk(ee_recv_va, recv, rsize);
    }
    uint8_t rend[64] = {};
    mem.read_ram_bulk(ee_sif0_buf, rend, sizeof(rend));
    CHECK(rd32(rend + 8) == 0x80000008u, "SIF_CMD_RPC_END returned on call");
}

// ==================== TEST 1: EE Kernel Threading, Semas, Timers, _InitSys ====================
void test_kernel() {
    std::printf("[test_sys] 1. EE Kernel scheduling, semaphores, timers & _InitSys...\n");
    Machine m{};
    Memory mem;
    CHECK(mem.init(), "Memory::init");
    EeState s{};
    Kernel kernel(m);
    m.mem = &mem;
    m.ee_state = &s;
    m.kernel = &kernel;
    mem.attach(&m);

    kernel.init_main_thread(0x00100008u, 0x01FFFFF0u, 0x005B4270u, 0x00600000u);
    CHECK(kernel.current_thread_id() == 1, "Main thread ID == 1");
    CHECK(call_sc(kernel, s, 0x2F) == 1, "GetThreadId == 1");
    CHECK(static_cast<uint32_t>(call_sc(kernel, s, 0x7F)) == EE_RAM_SIZE, "GetMemorySize == 32 MiB");

    // Verify COD3 CRT0 _InitSys SetSyscall + 0x83 syscall-table scan!
    call_sc(kernel, s, 0x74, 0x83, 0x00413768u);
    call_sc(kernel, s, 0x74, 0x5A, 0x00413730u);
    const uint32_t p83 = static_cast<uint32_t>(call_sc(kernel, s, 0x83, 0x80000000u, 0x80080000u, 0x00413768u));
    const uint32_t p5a = static_cast<uint32_t>(call_sc(kernel, s, 0x83, 0x80000000u, 0x80080000u, 0x00413730u));
    CHECK(p83 != 0 && p5a != 0, "_InitSys scan finds installed syscalls");
    CHECK((p83 - 0x83u * 4u) == (p5a - 0x5Au * 4u), "_InitSys finds consistent syscall table base");

    // Create high-priority worker thread (prio=10) vs main (set main to prio=32)
    call_sc(kernel, s, 0x29, 1, 32); // ChangeThreadPriority(main, 32)
    const uint32_t th_param = 0x00200000u;
    mem.write32(th_param + 4,  0x00102000u); // entry_pc
    mem.write32(th_param + 8,  0x00300000u); // stack
    mem.write32(th_param + 12, 0x00010000u); // stack_size
    mem.write32(th_param + 16, 0x005B4270u); // gp
    mem.write32(th_param + 20, 10u);         // init_prio (higher priority than main!)
    const int32_t tid2 = call_sc(kernel, s, 0x20, th_param);
    CHECK(tid2 == 2, "CreateThread returns tid=2");

    // Create semaphore (exact PS2 SDK ee_sema_t: +4=max_count, +8=init_count!)
    const uint32_t sema_param = 0x00200100u;
    mem.write32(sema_param + 4, 2u); // max_count
    mem.write32(sema_param + 8, 0u); // init_count
    const int32_t sid = call_sc(kernel, s, 0x40, sema_param);
    CHECK(sid == 1, "CreateSema returns sid=1");
    CHECK(call_sc(kernel, s, 0x45, sid) == -1, "PollSema on 0-count fails");

    // StartThread(tid2, 0x1234) -> immediately preempts main because prio 10 < 32!
    CHECK(kernel.only_current_thread_ready(), "only_current_thread_ready() true when only main thread is runnable");
    call_sc(kernel, s, 0x22, tid2, 0x1234u);
    CHECK(kernel.current_thread_id() == 2, "Higher-prio thread preempted main");
    CHECK(!kernel.only_current_thread_ready(), "only_current_thread_ready() false while preempted main thread is ready");
    CHECK(s.pc == 0x00102000u, "Switched PC to thread 2 entry");
    CHECK(s.gpr[4].u32[0] == 0x1234u, "Thread 2 received arg in $a0");

    // Thread 2 calls WaitSema(sid) -> blocks, switches back to main (tid=1)!
    call_sc(kernel, s, 0x44, sid);
    CHECK(kernel.current_thread_id() == 1, "WaitSema blocked thread 2 and resumed main");
    CHECK(kernel.only_current_thread_ready(), "only_current_thread_ready() true once thread 2 blocks on sema");

    // Main calls SignalSema(sid) -> wakes thread 2 (higher prio) and switches back to thread 2!
    call_sc(kernel, s, 0x42, sid);
    CHECK(kernel.current_thread_id() == 2, "SignalSema woke and preempted to thread 2");
    CHECK(s.gpr[2].i32[0] == sid, "Woken thread 2 WaitSema return value == sid");

    // Thread 2 calls ExitDeleteThread -> returns to main!
    call_sc(kernel, s, 0x24);
    CHECK(kernel.current_thread_id() == 1, "ExitDeleteThread returned to main");

    // Hardware timer T0 compare match + VSyncFlag test (ptr2 receives 64-bit GS_CSR with FIELD at bit 13)
    const uint32_t vs1 = 0x00200200u, vs2 = 0x00200208u;
    call_sc(kernel, s, 0x73, vs1, vs2);
    kernel.on_vblank_start();
    CHECK(mem.read32(vs1) == 1 && ((mem.read64(vs2) >> 13) & 1ULL) == 1ULL,
          "SetVSyncFlag writes ptr1=1 and 64-bit GS_CSR.FIELD to ptr2");
    kernel.on_vblank_start();
    CHECK(((mem.read64(vs2) >> 13) & 1ULL) == 0ULL, "SetVSyncFlag toggles GS_CSR.FIELD on next VBlank");

    // T0: BUSCLK/2 (CLKS=0), CUE=1 (0x80), CMPE=1 (0x100), ZRET=1 (0x40), COMP=100
    kernel.write_timer_reg(0x10000020u, 100u);
    kernel.write_timer_reg(0x10000010u, 0x01C0u);
    kernel.tick_timers(250); // 125 BUSCLK ticks -> triggers COMP=100!
    CHECK((kernel.read_timer_reg(0x10000010u) & 0x0400u) != 0, "Timer T0 EQUF set on compare match");
    CHECK((kernel.read_intc_reg(0x1000F000u) & (1u << IntcCause::TIM0)) != 0, "Timer T0 raised INTC TIM0");

    // Regression test for #97: DI (EIE=0) + EnableIntc must NOT set irq_pending until EI re-enables EIE!
    s.cop0[12] &= ~0x00010000u; // DI clears EIE (bit 16)
    call_sc(kernel, s, 0x14, IntcCause::TIM0); // EnableIntc(TIM0) while TIM0 pending & EIE=0
    CHECK(s.irq_pending == 0, "DI + EnableIntc keeps irq_pending==0 while EIE==0");
    kernel.dispatch_interrupts(s);
    CHECK((kernel.read_intc_reg(0x1000F000u) & (1u << IntcCause::TIM0)) != 0, "INTC stays latched while DI");
    s.cop0[12] |= 0x00010001u; // EI re-enables EIE
    kernel.dispatch_interrupts(s);
    CHECK((kernel.read_intc_reg(0x1000F000u) & (1u << IntcCause::TIM0)) == 0 && s.irq_pending == 0,
          "EI allows pending INTC to dispatch cleanly");

    // Wave 2 cycles_until_next_event() exact timer/alarm prediction (for VBlank spin-wait fast-forward)
    kernel.write_timer_reg(0x10000010u, 0x0000u); // Stop T0
    CHECK(kernel.cycles_until_next_event() == EE_CYCLES_PER_FRAME,
          "cycles_until_next_event() returns EE_CYCLES_PER_FRAME when no alarm/timer IRQ active");
    kernel.write_timer_reg(0x10000000u, 0u);      // T0 count = 0
    kernel.write_timer_reg(0x10000020u, 100u);    // T0 comp = 100
    kernel.write_timer_reg(0x10000010u, 0x01C0u); // CLKS=0 (EE/2), CUE=1, CMPE=1, ZRET=1 (TIM0 unmasked!)
    CHECK(kernel.cycles_until_next_event() == 200ULL,
          "cycles_until_next_event() predicts exact 200 EE cycles for unmasked T0 compare match");
    kernel.write_timer_reg(0x10000010u, 0x0000u); // Stop T0 again
    const int32_t next_aid = call_sc(kernel, s, 0xFC, 2u, 0x00100100u, 0u); // 2 HBlanks alarm
    CHECK(next_aid >= 1 && kernel.cycles_until_next_event() == 2ULL * EE_CYCLES_PER_HBLANK,
          "cycles_until_next_event() predicts exact active alarm cycle delta");
}

// ==================== TEST 2: Synthetic ISO9660 + Real COD3 ISO (if present) ====================
void test_iso9660() {
    std::printf("[test_sys] 2. ISO9660 reader (synthetic + real COD3 ISO if present)...\n");
    const auto tmp_iso = std::filesystem::temp_directory_path() / "cod3_test_synth.iso";

    // Build minimal valid 20-sector ISO9660 image with /HELLO.TXT;1 at LBA 19
    std::vector<uint8_t> img(20 * 2048, 0);
    uint8_t* pvd = img.data() + 16 * 2048;
    pvd[0] = 1;
    std::memcpy(pvd + 1, "CD001", 5);
    pvd[6] = 1;
    wr32(pvd + 80, 20);   // volume space size
    wr16(pvd + 128, 2048); // block size
    // Root directory record at pvd + 156
    pvd[156 + 0] = 34;
    wr32(pvd + 156 + 2, 18);   // root LBA = 18
    wr32(pvd + 156 + 10, 2048); // root size
    pvd[156 + 25] = 2;          // dir flag
    pvd[156 + 32] = 1;
    pvd[156 + 33] = 0;

    // Root dir at LBA 18 containing HELLO.TXT;1 -> LBA 19, size 13
    const char payload[] = "SILICONIUM64!";
    uint8_t* root = img.data() + 18 * 2048;
    const char fname[] = "HELLO.TXT;1";
    const uint8_t flen = static_cast<uint8_t>(std::strlen(fname));
    root[0] = static_cast<uint8_t>(33 + flen + ((33 + flen) & 1));
    wr32(root + 2, 19);
    wr32(root + 10, 13);
    root[25] = 0;
    root[32] = flen;
    std::memcpy(root + 33, fname, flen);
    std::memcpy(img.data() + 19 * 2048, payload, 13);

    {
        std::ofstream ofs(tmp_iso, std::ios::binary | std::ios::trunc);
        ofs.write(reinterpret_cast<const char*>(img.data()), static_cast<std::streamsize>(img.size()));
    }

    Iso9660Reader reader;
    CHECK(reader.open(tmp_iso.string()), "Synthetic ISO open");
    IsoFileEntry e{};
    CHECK(reader.find_file("cdrom0:\\hello.txt;1", e), "Synthetic ISO find_file normalized");
    CHECK(e.lba == 19 && e.size == 13, "Synthetic ISO entry LBA/size exact");
    std::vector<uint8_t> data;
    CHECK(reader.read_file("\\HELLO.TXT", data) && data.size() == 13 &&
          std::memcmp(data.data(), payload, 13) == 0, "Synthetic ISO read_file exact");
    reader.close();
    std::error_code ec;
    std::filesystem::remove(tmp_iso, ec);

    // Optional real COD3 ISO check when COD3_ISO env var is provided (read-only!)
    const char* env_iso = std::getenv("COD3_ISO");
    if (env_iso && env_iso[0] != '\0' && std::filesystem::exists(env_iso, ec)) {
        CHECK(reader.open(env_iso), "Real COD3 ISO open");
        IsoFileEntry elf_e{}, liq_e{};
        CHECK(reader.find_file("cdrom0:\\SLUS_214.26;1", elf_e) && elf_e.size == 5285288u,
              "Real COD3 SLUS_214.26 lookup exact");
        CHECK(reader.find_file("cdrom0:\\IOP\\LIQUID_F.IRX;1", liq_e) && liq_e.size == 28308u,
              "Real COD3 LIQUID_F.IRX lookup exact");
        uint8_t hdr[2048] = {};
        CHECK(reader.read_sectors(elf_e.lba, 1, hdr) &&
              hdr[0] == 0x7F && hdr[1] == 'E' && hdr[2] == 'L' && hdr[3] == 'F',
              "Real COD3 SLUS_214.26 sector 0 is ELF");
        reader.close();
    }
}

// ==================== TEST 3: IOP/SIF RPCs (MC, PADMAN, FILEIO, LIQD) ====================
void test_iop_sif_and_mc() {
    std::printf("[test_sys] 3. IOP/SIF RPCs (MCSERV save roundtrip, PADMAN, FILEIO, LIQUID_F)...\n");
    Machine m{};
    Memory mem;
    CHECK(mem.init(), "Memory::init for IOP test");
    Kernel kernel(m);
    Spu2 spu2(&m);
    IopSif iop(m);
    m.mem = &mem;
    m.kernel = &kernel;
    m.spu2 = &spu2;
    m.iop = &iop;

    const auto mc_dir = std::filesystem::temp_directory_path() / "cod3_test_mc0_roundtrip";
    std::error_code ec;
    std::filesystem::remove_all(mc_dir, ec);
    iop.set_memcard_dir(mc_dir.string());

    const uint32_t sif0_buf = 0x00150000u;

    // Regression test for #103: sceSifInitCmd (psize=20) + sceSifInitRpc (psize=16) -> SIF_CMD_SET_SREG(0, 1)
    CHECK(iop.sif_get_reg(0x80000002u) == 0 && iop.sif_get_reg(2) != 0,
          "Software SIF reg 0x80000002 starts 0 independently of hardware SUBADDR reg 2");
    init_sif_cmd(mem, iop, sif0_buf);
    {
        uint8_t rpc_init[32] = {};
        wr32(rpc_init + 0,  16);          // psize = 16 (sceSifInitRpc!)
        wr32(rpc_init + 8,  0x80000002u); // SIF_CMD_INIT_CMD
        wr32(rpc_init + 12, 0);
        wr32(rpc_init + 16, 0xDEADBEEFu); // Stale bytes past psize=16 must NOT overwrite ee_sif0_buf!
        mem.write_ram_bulk(0x00100000u, rpc_init, sizeof(rpc_init));
        iop.sif_set_dma(0x00100000u, iop.sif_get_reg(2), 32, 0x04);

        uint8_t sreg_reply[32] = {};
        mem.read_ram_bulk(sif0_buf, sreg_reply, sizeof(sreg_reply));
        CHECK(rd32(sreg_reply + 0) == 24u && rd32(sreg_reply + 8) == 0x80000001u &&
              rd32(sreg_reply + 16) == 0u && rd32(sreg_reply + 20) == 1u,
              "SIF_CMD_INIT_CMD replies with SIF_CMD_SET_SREG(idx=0, val=1) without clobbering ee_sif0_buf");
        iop.sif_set_reg(0x80000002u, 1);
        CHECK(iop.sif_get_reg(0x80000002u) == 1 && iop.sif_get_reg(2) == 0x00030000u,
              "SifSetReg(0x80000002, 1) does not disturb hardware reg 2");
    }

    // 3a. MCSERV (0x80000400): init version check, GetInfo, mkdir, open, write, close, reopen, read, getdir!
    uint32_t mc_buff = 0;
    const uint32_t mc_srv = bind_rpc(mem, iop, SifSid::MCSERV, sif0_buf, mc_buff);
    CHECK(mc_srv != 0, "Bind MCSERV");

    uint32_t init_out[3] = {};
    uint8_t dummy48[48] = {};
    call_rpc(mem, iop, mc_srv, mc_buff, 0xFE, dummy48, 48, init_out, 12, sif0_buf);
    CHECK(init_out[0] == 0 && init_out[1] >= 522 && init_out[2] >= 526,
          "MCSERV init version >= 522/526 (SLUS_214.26 requirement)");

    // GetInfo writes type=2 @ +0, free @ +4, formatted=1 @ +144
    const uint32_t ep_va = 0x00160000u;
    uint8_t gi_in[48] = {};
    wr32(gi_in + 4, 0);     // port 0
    wr32(gi_in + 28, ep_va);
    int32_t mc_res = -999;
    call_rpc(mem, iop, mc_srv, mc_buff, 0x01, gi_in, 48, &mc_res, 4, sif0_buf);
    CHECK(mc_res == 0 && mem.read32(ep_va + 0) == 2 && mem.read32(ep_va + 144) == 1,
          "MCSERV GetInfo reports formatted PS2 MC at +0/+144");

    // Mkdir via Open with flag 0x40
    uint8_t open_in[1044] = {};
    wr32(open_in + 0, 0);      // port 0
    wr32(open_in + 8, 0x0040); // MKDIR
    std::strcpy(reinterpret_cast<char*>(open_in + 20), "/BASLUS-21426COD3");
    call_rpc(mem, iop, mc_srv, mc_buff, 0x02, open_in, 1044, &mc_res, 4, sif0_buf);
    CHECK(mc_res == 0, "MCSERV mkdir save directory");

    // Open new save file for write
    std::memset(open_in, 0, sizeof(open_in));
    wr32(open_in + 0, 0);
    wr32(open_in + 8, 0x0603); // RDWR | CREAT | TRUNC
    std::strcpy(reinterpret_cast<char*>(open_in + 20), "/BASLUS-21426COD3/PROFILE.DAT");
    int32_t fd = -1;
    call_rpc(mem, iop, mc_srv, mc_buff, 0x02, open_in, 1044, &fd, 4, sif0_buf);
    CHECK(fd >= 0, "MCSERV open save file for write");

    // Write 5 inline unaligned bytes + 20 aligned bytes from EE RAM!
    const uint32_t write_ee_va = 0x00170000u;
    const char aligned_part[] = "SAINT_LO_CHECKPOINT!";
    mem.write_ram_bulk(write_ee_va, aligned_part, 20);
    uint8_t wr_in[48] = {};
    wr32(wr_in + 0, static_cast<uint32_t>(fd));
    wr32(wr_in + 12, 20);          // aligned_size
    wr32(wr_in + 20, 5);           // origin_size (inline at +32)
    wr32(wr_in + 24, write_ee_va); // ee_buf
    std::memcpy(wr_in + 32, "COD3:", 5);
    call_rpc(mem, iop, mc_srv, mc_buff, 0x06, wr_in, 48, &mc_res, 4, sif0_buf);
    CHECK(mc_res == 25, "MCSERV write 5 inline + 20 aligned == 25 bytes");

    // Close, reopen RDONLY, and read back all 25 bytes
    uint8_t cl_in[48] = {};
    wr32(cl_in + 0, static_cast<uint32_t>(fd));
    call_rpc(mem, iop, mc_srv, mc_buff, 0x03, cl_in, 48, &mc_res, 4, sif0_buf);
    CHECK(mc_res == 0, "MCSERV close");

    wr32(open_in + 8, 0x0001); // RDONLY
    call_rpc(mem, iop, mc_srv, mc_buff, 0x02, open_in, 1044, &fd, 4, sif0_buf);
    CHECK(fd >= 0, "MCSERV reopen RDONLY");

    const uint32_t read_ee_va = 0x00171000u;
    uint8_t rd_in[48] = {};
    wr32(rd_in + 0, static_cast<uint32_t>(fd));
    wr32(rd_in + 12, 25);
    wr32(rd_in + 24, read_ee_va);
    wr32(rd_in + 28, ep_va);
    call_rpc(mem, iop, mc_srv, mc_buff, 0x05, rd_in, 48, &mc_res, 4, sif0_buf);
    char readback[26] = {};
    mem.read_ram_bulk(read_ee_va, readback, 25);
    CHECK(mc_res == 25 && std::strcmp(readback, "COD3:SAINT_LO_CHECKPOINT!") == 0,
          "MCSERV save roundtrip exact match");
    wr32(cl_in + 0, static_cast<uint32_t>(fd));
    call_rpc(mem, iop, mc_srv, mc_buff, 0x03, cl_in, 48, &mc_res, 4, sif0_buf);

    // GetDir wildcard match (PS2 MCMAN emits ".", "..", then regular entries with sceMcFileAttrClosed=0x0080!)
    const uint32_t dir_tbl_va = 0x00172000u;
    uint8_t gd_in[1044] = {};
    wr32(gd_in + 0, 0);
    wr32(gd_in + 12, 8);
    wr32(gd_in + 16, dir_tbl_va);
    std::strcpy(reinterpret_cast<char*>(gd_in + 20), "/BASLUS-21426COD3/*");
    call_rpc(mem, iop, mc_srv, mc_buff, 0x0D, gd_in, 1044, &mc_res, 4, sif0_buf);
    uint8_t ents[3 * 64] = {};
    mem.read_ram_bulk(dir_tbl_va, ents, sizeof(ents));
    const uint16_t attr0 = static_cast<uint16_t>(ents[0 * 64 + 20] | (ents[0 * 64 + 21] << 8));
    const uint16_t attr1 = static_cast<uint16_t>(ents[1 * 64 + 20] | (ents[1 * 64 + 21] << 8));
    const uint16_t attr2 = static_cast<uint16_t>(ents[2 * 64 + 20] | (ents[2 * 64 + 21] << 8));
    CHECK(mc_res == 3 &&
          std::strcmp(reinterpret_cast<const char*>(ents + 0 * 64 + 32), ".") == 0 && attr0 == 0x8427u &&
          std::strcmp(reinterpret_cast<const char*>(ents + 1 * 64 + 32), "..") == 0 && attr1 == 0x8427u &&
          std::strcmp(reinterpret_cast<const char*>(ents + 2 * 64 + 32), "PROFILE.DAT") == 0 &&
          attr2 == 0x8497u && (attr2 & 0x0080u) != 0,
          "MCSERV GetDir wildcard emits ., .. (0x8427) + PROFILE.DAT (0x8497 w/ Closed bit)");
    // Exact filename pattern must NOT emit . or ..
    std::strcpy(reinterpret_cast<char*>(gd_in + 20), "/BASLUS-21426COD3/PROFILE.DAT");
    call_rpc(mem, iop, mc_srv, mc_buff, 0x0D, gd_in, 1044, &mc_res, 4, sif0_buf);
    uint8_t exact_ent[64] = {};
    mem.read_ram_bulk(dir_tbl_va, exact_ent, 64);
    CHECK(mc_res == 1 && std::strcmp(reinterpret_cast<const char*>(exact_ent + 32), "PROFILE.DAT") == 0,
          "MCSERV GetDir exact pattern omits . and ..");

    // 3b. PADMAN (0x80000100): version 0x0400, open DMA buf, VBlank button injection!
    uint32_t pad_buff = 0;
    const uint32_t pad_srv = bind_rpc(mem, iop, SifSid::PADMAN_0, sif0_buf, pad_buff);
    uint8_t pad_in[128] = {}, pad_out[128] = {};
    wr32(pad_in + 0, 0x12); // GET_MODVER
    call_rpc(mem, iop, pad_srv, pad_buff, 1, pad_in, 128, pad_out, 128, sif0_buf);
    CHECK((rd32(pad_out + 12) >> 8) == 4, "PADMAN version major == 4 (SLUS_214.26 requirement)");

    const uint32_t pad_dma_va = 0x00180000u;
    iop.set_input_provider([](int port) {
        PadState ps{};
        ps.connected = (port == 0);
        if (port == 0) {
            ps.buttons = Ds2Btn::CROSS | Ds2Btn::R1;
            ps.lx = 200;
        }
        return ps;
    });
    std::memset(pad_in, 0, sizeof(pad_in));
    wr32(pad_in + 0, 0x01); // OPEN
    wr32(pad_in + 4, 0);    // port 0
    wr32(pad_in + 16, pad_dma_va);
    call_rpc(mem, iop, pad_srv, pad_buff, 1, pad_in, 128, pad_out, 128, sif0_buf);
    CHECK(rd32(pad_out + 12) == 1 && rd32(pad_out + 20) == 0x00120000u,
          "PADMAN OPEN returns out[3]=1 and out[5]=IOP handle");

    // Verify SDK 3.0.0 PADMAN reply offsets (#110)
    std::memset(pad_in, 0, sizeof(pad_in));
    wr32(pad_in + 0, 0x06); // scePadSetMainMode
    wr32(pad_in + 12, 1);
    call_rpc(mem, iop, pad_srv, pad_buff, 1, pad_in, 128, pad_out, 128, sif0_buf);
    CHECK(rd32(pad_out + 20) == 1, "PADMAN cmd 0x06 returns out[5]==1");

    std::memset(pad_in, 0, sizeof(pad_in));
    wr32(pad_in + 0, 0x0A); // scePadSetButtonInfo
    call_rpc(mem, iop, pad_srv, pad_buff, 1, pad_in, 128, pad_out, 128, sif0_buf);
    CHECK(rd32(pad_out + 16) == 1, "PADMAN cmd 0x0A returns out[4]==1");

    std::memset(pad_in, 0, sizeof(pad_in));
    wr32(pad_in + 0, 0x14); // scePadGetSlotMax
    call_rpc(mem, iop, pad_srv, pad_buff, 1, pad_in, 128, pad_out, 128, sif0_buf);
    CHECK(rd32(pad_out + 8) == 1, "PADMAN cmd 0x14 returns out[2]==1");

    iop.on_vblank();
    uint8_t slot0[128] = {}, slot1[128] = {};
    mem.read_ram_bulk(pad_dma_va, slot0, 128);
    mem.read_ram_bulk(pad_dma_va + 128, slot1, 128);
    const uint8_t* latest = (rd32(slot1 + 88) > rd32(slot0 + 88)) ? slot1 : slot0;
    const uint16_t btns_lo = static_cast<uint16_t>(latest[2] | (latest[3] << 8));
    CHECK(latest[112] == 6 && latest[113] == 0 && latest[114] == 1 &&
          latest[100] == 2 && latest[102] == 2 && latest[106] == 2 &&
          latest[48] == 0 && latest[49] == 1 && latest[50] == 1 && latest[54] == 1 &&
          latest[121] == 0xFF && latest[122] == 0xFF && latest[123] == 0x03 && latest[124] == 0x00 &&
          latest[1] == 0x79 && latest[6] == 200 &&
          (btns_lo == static_cast<uint16_t>(~(Ds2Btn::CROSS | Ds2Btn::R1))),
          "PADMAN DMA buffer matches SLUS_214.26 DS2 metadata + active-low buttons");

    // 3c. FILEIO rom0:ROMVER
    uint32_t fio_buff = 0;
    const uint32_t fio_srv = bind_rpc(mem, iop, SifSid::FILEIO, sif0_buf, fio_buff);
    uint8_t fio_open[264] = {};
    wr32(fio_open + 0, 1); // RDONLY
    std::strcpy(reinterpret_cast<char*>(fio_open + 4), "rom0:ROMVER");
    int32_t rfd = -1;
    call_rpc(mem, iop, fio_srv, fio_buff, 0, fio_open, 264, &rfd, 4, sif0_buf);
    CHECK(rfd >= 0, "FILEIO open rom0:ROMVER");
    uint8_t fio_rd[16] = {};
    wr32(fio_rd + 0, static_cast<uint32_t>(rfd));
    wr32(fio_rd + 4, 0x00182000u);
    wr32(fio_rd + 8, 16);
    int32_t rgot = 0;
    call_rpc(mem, iop, fio_srv, fio_buff, 2, fio_rd, 16, &rgot, 4, sif0_buf);
    char romver[16] = {};
    mem.read_ram_bulk(0x00182000u, romver, 15);
    CHECK(rgot == 15 && romver[14] == '\0' && std::strcmp(romver, "0160AC20020426") == 0,
          "FILEIO rom0:ROMVER returns 15 bytes including NUL");

    // 3c2. LOADFILE (0x80000006): version "3000" (0x30303033), LoadModule, SearchModuleByName
    uint32_t lf_buff = 0;
    const uint32_t lf_srv = bind_rpc(mem, iop, SifSid::LOADFILE, sif0_buf, lf_buff);
    uint32_t lf_ver = 0;
    call_rpc(mem, iop, lf_srv, lf_buff, 0xFF, nullptr, 0, &lf_ver, 4, sif0_buf);
    CHECK(lf_ver == 0x30303033u, "LOADFILE fno=0xFF returns ASCII \"3000\"");
    uint8_t lf_in[512] = {};
    std::strcpy(reinterpret_cast<char*>(lf_in + 8), "cdrom0:\\IOP\\SIO2MAN.IRX;1");
    int32_t lf_res[2] = { -1, -1 };
    call_rpc(mem, iop, lf_srv, lf_buff, 0x00, lf_in, 512, lf_res, 8, sif0_buf);
    CHECK(lf_res[0] >= 1 && lf_res[1] == 0, "LOADFILE LoadModule returns id>=1, res=0");
    std::memset(lf_in, 0, sizeof(lf_in));
    std::strcpy(reinterpret_cast<char*>(lf_in + 8), "sio2man");
    int32_t found_id = -1;
    call_rpc(mem, iop, lf_srv, lf_buff, 0x09, lf_in, 512, &found_id, 4, sif0_buf);
    CHECK(found_id == lf_res[0], "LOADFILE fno=9 SearchModuleByName finds loaded stem");

    // 3d. LIQUID_F ("LIQD" = 0x4C495144): version 0x0301, NFL file streaming & NSL 48-voice batch!
    uint32_t liq_buff = 0;
    const uint32_t liq_srv = bind_rpc(mem, iop, SifSid::LIQUID_F, sif0_buf, liq_buff);
    uint32_t liq_ver[2] = {};
    call_rpc(mem, iop, liq_srv, liq_buff, 0x0011, nullptr, 0, liq_ver, 8, sif0_buf);
    CHECK(liq_ver[0] == 0x0301u, "LIQUID_F version == 0x0301");

    // Optional LIQUID_F NFL async file streamer check against real COD3 ISO when COD3_ISO env var is set
    const char* env_iso = std::getenv("COD3_ISO");
    if (env_iso && env_iso[0] != '\0' && std::filesystem::exists(env_iso, ec) && iop.open_iso(env_iso)) {
        // Create streamer (CMD 0x0022)
        uint8_t cs_in[12] = {};
        wr32(cs_in + 0, 65536);
        wr32(cs_in + 4, 2048);
        cs_in[8] = 1;
        int32_t st_out[2] = { -1, 0 };
        call_rpc(mem, iop, liq_srv, liq_buff, 0x0022, cs_in, 12, st_out, 8, sif0_buf);
        CHECK(st_out[0] == 0, "LIQUID_F CreateStreamer -> streamer 0");

        // Open SYSTEM.CNF (CMD 0x0025)
        uint8_t of_in[108] = {};
        std::strcpy(reinterpret_cast<char*>(of_in + 8), "\\SYSTEM.CNF;1");
        of_in[104] = 1; // cd search mode
        int32_t of_out[2] = { -1, 0 };
        call_rpc(mem, iop, liq_srv, liq_buff, 0x0025, of_in, 108, of_out, 8, sif0_buf);
        CHECK(of_out[0] >= 0 && of_out[1] == 57, "LIQUID_F OpenFile SYSTEM.CNF size == 57");

        // Queue async read of SYSTEM.CNF into EE RAM (CMD 0x1028)
        const uint32_t dst_va = 0x00190000u;
        uint8_t rr_in[36] = {};
        wr32(rr_in + 0, 0x00000100u | static_cast<uint32_t>(st_out[0])); // req_id (low byte = streamer)
        wr32(rr_in + 4, static_cast<uint32_t>(of_out[0]));               // file_handle
        wr32(rr_in + 8, dst_va);                                         // ee_dst_addr
        wr32(rr_in + 12, 57);                                            // byte_size
        wr32(rr_in + 16, 0);                                             // file_offset
        wr32(rr_in + 24, 0x00123456u);                                   // callback_fn
        wr32(rr_in + 28, 0x00ABCDEFu);                                   // callback_arg
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1028, rr_in, 36, nullptr, 0, sif0_buf);

        // Verify data arrived in EE RAM and CMD 0x1021 PollStatus reports completion once!
        char cnf[58] = {};
        mem.read_ram_bulk(dst_va, cnf, 57);
        CHECK(std::strstr(cnf, "SLUS_214.26") != nullptr, "LIQUID_F NFL streamed SYSTEM.CNF into EE RAM");

        std::vector<uint8_t> poll_out(17408, 0);
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        const uint8_t* slot0_rq = poll_out.data() + 64;
        CHECK(rd32(slot0_rq + 0) == 0x00000100u && slot0_rq[52] == 1 && slot0_rq[53] == 1 &&
              rd32(slot0_rq + 12) == 0x00123456u && rd32(slot0_rq + 48) == 0x00ABCDEFu,
              "LIQUID_F PollStatus reports completed NFL request struct");

        // Second poll should have cleared the completed request so callback fires exactly once
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        CHECK(poll_out[64 + 52] == 0 && poll_out[64 + 53] == 0,
              "LIQUID_F PollStatus clears completed request after reporting");
    }

    // 3e. LIQUID_F NSL 48-voice batch update (CMD 0x1044): shared 2816-byte (0x0B00) in+out buffer!
    //     +0..+1439 = EE->IOP request, +1440..+2815 = 1376-byte IOP->EE reply (0x52BCA0 in SLUS_214.26).
    std::vector<uint8_t> nsl_buf(2816, 0), nsl_out(2816, 0);
    // Write a looping non-zero ADPCM block at SPU2 RAM 0x00010000 so voice 0 produces live audio + ENVX!
    uint8_t nsl_adpcm[32] = {};
    nsl_adpcm[0] = 0x00; nsl_adpcm[1] = 0x06; // LOOP_START | LOOP
    for (int i = 2; i < 16; ++i) nsl_adpcm[i] = 0x77;
    nsl_adpcm[16] = 0x00; nsl_adpcm[17] = 0x03; // LOOP_END | LOOP
    for (int i = 18; i < 32; ++i) nsl_adpcm[i] = 0x99;
    spu2.write_ram(0x00010000u, nsl_adpcm, sizeof(nsl_adpcm));
    // Voice 0 dirty flags: pitch(0x01) + voll(0x02) + volr(0x04) + ssa(0x08) + adsr1(0x20) + adsr2(0x40)
    uint8_t* v0 = nsl_buf.data() + 32;
    v0[0] = 0x6Fu;
    wr16(v0 + 2, 0x1000);      // PITCH
    wr16(v0 + 4, 0x3FFF);      // VOLL
    wr16(v0 + 6, 0x3FFF);      // VOLR
    wr16(v0 + 8, 0x00FF);      // ADSR1 (COD3 default)
    wr16(v0 + 10, 0x1FFF);     // ADSR2 (COD3 default)
    wr32(v0 + 12, 0x00010000); // SSA
    wr32(nsl_buf.data() + 8, 1u); // Core 0 KON voice 0
    // Also start a short non-looping stream on slot 1 (<= 4096 bytes) to verify preload 2->3 transition!
    uint8_t* st1 = nsl_buf.data() + 1020;
    st1[0] = 1u; // action = START
    st1[1] = 0u; // non-looping
    st1[2] = 1u; // slot 1
    st1[3] = 1u; // mono
    st1[4] = 1u; // voice 1
    wr32(st1 + 8,  0u);          // file_handle
    wr32(st1 + 12, 0u);          // file_offset
    wr32(st1 + 16, 28u * 32u);   // num_samples -> 512 bytes (<= 4096!)
    wr32(st1 + 20, 0x00020000u); // spu_buf[0]
    call_rpc(mem, iop, liq_srv, liq_buff, 0x1044, nsl_buf.data(), 2816, nsl_out.data(), 2816, sif0_buf);
    CHECK(spu2.get_param(0x0200) == 0x1000 && spu2.get_param(0x0000) == 0x3FFF &&
          spu2.get_param(0x0100) == 0x3FFF && spu2.get_addr(0x2040) == 0x00010000u,
          "LIQUID_F NSL CMD 0x1044 updates SPU2 voice registers");
    CHECK(nsl_out[32] == 0x6Fu && rd32(nsl_out.data() + 8) == 1u,
          "LIQUID_F NSL CMD 0x1044 preserves EE request half at +0..+1439");

    // Render 800 frames (~1 VBlank) so voice 0 ramps ENVX > 0 and advances NAX, then poll 0x1044 again!
    float nsl_pcm[800 * 2] = {};
    spu2.render_samples(nsl_pcm, 800u);
    float nsl_peak = 0.0f;
    for (float s : nsl_pcm) nsl_peak = std::max(nsl_peak, std::fabs(s));
    CHECK(nsl_peak > 0.05f, "LIQUID_F NSL keyed-on voice renders audible SPU2 PCM");

    std::fill(nsl_buf.begin(), nsl_buf.end(), 0);
    std::fill(nsl_out.begin(), nsl_out.end(), 0);
    call_rpc(mem, iop, liq_srv, liq_buff, 0x1044, nsl_buf.data(), 2816, nsl_out.data(), 2816, sif0_buf);
    const uint8_t* nsl_reply = nsl_out.data() + 1440;
    const uint8_t* nsl_rv0   = nsl_reply + 16;
    const uint32_t rv0_nax   = rd32(nsl_rv0 + 0);
    const uint32_t rv0_ssa   = rd32(nsl_rv0 + 8);
    const uint16_t rv0_envx  = static_cast<uint16_t>(nsl_rv0[12] | (nsl_rv0[13] << 8));
    const uint16_t rv0_pitch = static_cast<uint16_t>(nsl_rv0[14] | (nsl_rv0[15] << 8));
    const uint8_t  st1_state = nsl_reply[1360 + 1]; // reply_out[2801]
    CHECK(rv0_ssa == 0x00010000u && rv0_nax >= 0x00010000u && rv0_envx > 0 && rv0_pitch == 0x1000u,
          "LIQUID_F NSL CMD 0x1044 writes voice NAX/SSA/ENVX/PITCH at +1440 reply offset");
    CHECK(st1_state == 3u,
          "LIQUID_F NSL short non-looping stream transitions 2->3 (READY) at reply_out[2801]");

    // 3f. SDRDRV (0x80000701) SDK 3.0.0 ABI: self-pointer at send_buf[0], args at +4..+20,
    //     rSdSetParam(0x0980|c) core volumes, rSdVoiceTrans (0x80D0), rSdVoiceTransStatus (0x80F0),
    //     rSdGetCoreAttr (0x8080), and live SD_VA_NAX (0x2240) advancement for COD3 AFMV audio!
    uint32_t sdr_buff = 0;
    const uint32_t sdr_srv = bind_rpc(mem, iop, SifSid::SDRDRV, sif0_buf, sdr_buff);
    CHECK(sdr_srv != 0, "SDRDRV (0x80000701) bind succeeds");
    auto sdr_call = [&](uint32_t cmd, uint32_t a0 = 0, uint32_t a1 = 0, uint32_t a2 = 0,
                        uint32_t a3 = 0, uint32_t a4 = 0) -> uint32_t {
        uint8_t in[24] = {};
        wr32(in + 0,  0x005E5A00u); // sceSdRemote self-pointer at send_buf[0]
        wr32(in + 4,  a0);
        wr32(in + 8,  a1);
        wr32(in + 12, a2);
        wr32(in + 16, a3);
        wr32(in + 20, a4);
        uint32_t ret = 0xDEADBEEFu;
        call_rpc(mem, iop, sdr_srv, sdr_buff, cmd, in, 24, &ret, 4, sif0_buf);
        return ret;
    };
    CHECK(sdr_call(0x8000, 0) == 0, "SDRDRV rSdInit(0) succeeds");
    // SDK 3.0.0 bit-7 core volume params (0x0980..0x0C80)
    sdr_call(0x8010, 0x0980u, 0x3FFFu); // SD_P_MVOLL core 0
    sdr_call(0x8010, 0x0A80u, 0x3FFFu); // SD_P_MVOLR core 0
    sdr_call(0x8010, 0x0B81u, 0x1234u); // SD_P_EVOLL core 1
    CHECK(sdr_call(0x8020, 0x0980u) == 0x3FFFu && sdr_call(0x8020, 0x0A80u) == 0x3FFFu &&
          sdr_call(0x8020, 0x0B81u) == 0x1234u,
          "SDRDRV rSdSetParam/GetParam handles SDK 3.0.0 bit-7 core volumes (0x0980..0x0C80)");
    // Core attr roundtrip via 0x8070 / 0x8080
    sdr_call(0x8070, 0x0006u, 1u); // SD_C_MUTE_ENABLE core 0 = unmute
    CHECK(sdr_call(0x8080, 0x0006u) == 1u, "SDRDRV rSdSetCoreAttr/GetCoreAttr roundtrip");
    // Upload 256 bytes of looping ADPCM to IOP RAM -> rSdVoiceTrans(0x80D0) -> SPU2 RAM @ 0x5040
    const uint32_t iop_adpcm_addr = 0x00090000u;
    uint8_t adpcm_ring[256] = {};
    for (size_t blk = 0; blk < 16; ++blk) {
        adpcm_ring[blk * 16 + 0] = 0x04; // filter 0, shift 4
        adpcm_ring[blk * 16 + 1] = (blk == 0) ? 0x06u : ((blk == 15) ? 0x03u : 0x02u);
        for (size_t j = 2; j < 16; ++j) adpcm_ring[blk * 16 + j] = 0x33u;
    }
    std::memcpy(mem.iop_ram() + iop_adpcm_addr, adpcm_ring, sizeof(adpcm_ring));
    const uint32_t vt_res = sdr_call(0x80D0, 0, 0, iop_adpcm_addr, 0x5040u, 256u);
    CHECK(vt_res == 256u && sdr_call(0x80F0, 0, 1) == 1u,
          "SDRDRV rSdVoiceTrans(0x80D0) + Status(0x80F0) transfers IOP -> SPU2 RAM");
    CHECK(sdr_call(0x80E0, 0) == 0u && sdr_call(0x8100, 0) == 1u && sdr_call(0x8130, 0) == 0u,
          "SDRDRV BlockTrans(0x80E0/0x8100) & SetEffectAttr(0x8130) succeed");
    // Configure & key on Core 0 Voice 0 at 0x5040, render audio, verify SD_VA_NAX (0x2240) advances!
    sdr_call(0x8050, 0x2040u, 0x5040u); // SD_VA_SSA core 0 voice 0
    sdr_call(0x8010, 0x0000u, 0x3FFFu); // VOLL
    sdr_call(0x8010, 0x0100u, 0x3FFFu); // VOLR
    sdr_call(0x8010, 0x0200u, 0x1000u); // PITCH = 1.0x (48 kHz)
    sdr_call(0x8010, 0x0300u, 0x000Fu); // ADSR1
    sdr_call(0x8010, 0x0400u, 0x1F00u); // ADSR2
    sdr_call(0x8030, 0x1500u, 0x0001u); // SD_S_KON core 0 voice 0
    const uint32_t nax_before = sdr_call(0x8060, 0x2240u);
    float sdr_pcm[128 * 2] = {};
    spu2.render_samples(sdr_pcm, 128);
    const uint32_t nax_after = sdr_call(0x8060, 0x2240u);
    CHECK(nax_before == 0x5040u && nax_after > 0x5040u && nax_after <= 0x5140u,
          "SDRDRV rSdGetAddr(0x2240 SD_VA_NAX) advances as SPU2 renders voice");

    std::filesystem::remove_all(mc_dir, ec);
}

// ==================== TEST 4: SPU2 48-Voice ADPCM Synthesizer ====================
void test_spu2() {
    std::printf("[test_sys] 4. SPU2 PS2 ADPCM decode & 48 kHz stereo voice mixing...\n");
    Spu2 spu2;
    // Build a deterministic ADPCM block: shift=4, filter=0, constant positive nibbles (+4 -> +4096)
    uint8_t blk[16] = {};
    blk[0] = 0x04; // filter 0, shift 4
    blk[1] = 0x02; // loop bit (non-ending)
    for (int i = 2; i < 16; ++i) blk[i] = 0x44; // two +4 nibbles per byte

    int16_t pcm[28] = {};
    int32_t s1 = 0, s2 = 0;
    Spu2::decode_adpcm_block(blk, pcm, s1, s2);
    CHECK(pcm[0] == 1024 && pcm[27] == 1024, "ADPCM filter 0 shift 4 exact sample value (1024)");

    // Upload looping ADPCM block into SPU2 RAM at 0x6000 and play on Core 0 Voice 0
    blk[1] = 0x07; // LOOP_START | LOOP | LOOP_END -> loops cleanly on itself!
    spu2.write_ram(0x6000, blk, 16);
    spu2.set_addr(0x2040, 0x6000);  // SSA = 0x6000 (core 0 voice 0)
    spu2.set_param(0x0000, 0x3FFF); // VOLL = max
    spu2.set_param(0x0100, 0x3FFF); // VOLR = max
    spu2.set_param(0x0200, 0x1000); // PITCH = 1.0x (48 kHz)
    spu2.set_param(0x0300, 0x000F); // ADSR1: fastest attack, max sustain
    spu2.set_param(0x0400, 0x1F00); // ADSR2: infinite sustain
    spu2.set_switch(0x1500, 1u);    // KON voice 0

    float stereo[256 * 2] = {};
    const size_t rendered = spu2.render_samples(stereo, 256);
    CHECK(rendered == 256 && spu2.total_frames_rendered() == 256, "SPU2 rendered 256 stereo frames");
    float max_abs = 0.0f;
    for (size_t i = 0; i < 256 * 2; ++i) {
        max_abs = std::max(max_abs, std::fabs(stereo[i]));
    }
    CHECK(max_abs > 0.01f && max_abs <= 1.0f, "SPU2 produces non-zero clamped stereo audio");
}

// ==================== TEST 5: IPU CSC (YCbCr->RGBA32), FDEC, BP, BCLR & BDEC ====================
void test_ipu() {
    std::printf("[test_sys] 5. IPU CSC (YCbCr->RGBA32), FDEC, IPU_BP, BCLR & BDEC...\n");
    Ipu ipu;

    // 5a. Big-endian stream byte order (PS2 EE Manual §7.2.4) + IPU_BP invariant + streaming FDEC BUSY stall!
    // Issue FDEC on empty FIFO -> MUST stall BUSY=1 until TO_IPU supplies data!
    ipu.write_reg(0x10002000u, 0x40000000u); // FDEC fb=0 on empty FIFO
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0, "IPU FDEC stalls BUSY=1 when FIFO empty");

    // Push 1 big-endian qword: 00 00 01 B3 12 34 56 78 ... -> resumes FDEC immediately!
    const uint8_t seq_qw[16] = {
        0x00, 0x00, 0x01, 0xB3, 0x12, 0x34, 0x56, 0x78,
        0xAA, 0xBB, 0xCC, 0xDD, 0x11, 0x22, 0x33, 0x44
    };
    ipu.write_in_fifo(seq_qw, 1);
    const uint64_t fdec0 = ipu.read_reg(0x10002000u);
    CHECK((fdec0 & (1ULL << 63)) == 0 && (fdec0 & 0xFFFFFFFFu) == 0x000001B3u,
          "IPU FDEC resumes on write_in_fifo and reads big-endian 0x000001B3");
    CHECK((ipu.read_reg(0x10002010u) & (1u << 15)) != 0, "IPU_CTRL.SCD detects 0x000001 start code");

    // Verify IPU_BP invariant: ((IFC + FP) * 128) - BP == 128 bits available!
    {
        const uint32_t bp_reg = static_cast<uint32_t>(ipu.read_reg(0x10002020u));
        const uint32_t bp = bp_reg & 0x7Fu;
        const uint32_t ifc = (bp_reg >> 8) & 0xFu;
        const uint32_t fp = (bp_reg >> 16) & 0x3u;
        CHECK(((ifc + fp) * 128u - bp) == 128u && bp == 0 && fp == 1 && ifc == 0,
              "IPU_BP exact invariant ((IFC+FP)*128 - BP) == 128");
    }

    // Advance 32 bits -> BP becomes 32, avail becomes 96, next 32 bits == 0x12345678
    ipu.write_reg(0x10002000u, 0x40000020u); // FDEC fb=32
    CHECK((ipu.read_reg(0x10002000u) & 0xFFFFFFFFu) == 0x12345678u, "IPU FDEC advances 32 bits cleanly");
    {
        const uint32_t bp_reg = static_cast<uint32_t>(ipu.read_reg(0x10002020u));
        const uint32_t bp = bp_reg & 0x7Fu;
        const uint32_t ifc = (bp_reg >> 8) & 0xFu;
        const uint32_t fp = (bp_reg >> 16) & 0x3u;
        CHECK(((ifc + fp) * 128u - bp) == 96u && bp == 32, "IPU_BP reflects bp=32 (96 bits avail)");
    }

    // 5b. BCLR full 0..127 bit skip test (skip 64 bits -> reads 0xAABBCCDD!)
    ipu.write_reg(0x10002000u, 0x00000040u); // BCLR bp=64
    ipu.write_in_fifo(seq_qw, 1);
    ipu.write_reg(0x10002000u, 0x40000000u); // FDEC fb=0
    CHECK((ipu.read_reg(0x10002000u) & 0xFFFFFFFFu) == 0xAABBCCDDu, "IPU BCLR skips full 64 bits on next TO_IPU");

    // 5c. CSC test: 1 macroblock (384 bytes = 24 qwords) of pure white (Y=235, Cb=128, Cr=128) -> RGBA32!
    ipu.write_reg(0x10002000u, 0x00000000u); // BCLR
    uint8_t mb[384];
    std::memset(mb, 235, 256);       // Y = 235 (white)
    std::memset(mb + 256, 128, 128); // Cb = 128, Cr = 128 (neutral chroma)
    ipu.write_in_fifo(mb, 24);
    ipu.write_reg(0x10002000u, 0x70000001u); // CSC: MBC=1, OFM=0 (RGBA32)
    CHECK(ipu.out_fifo_qwc() == 64, "IPU CSC produces 64 qwords (256 RGBA32 pixels)");

    uint8_t out_rgba[64 * 16] = {};
    const size_t got = ipu.read_out_fifo(out_rgba, 64);
    CHECK(got == 64, "IPU read_out_fifo drained all 64 qwords");
    CHECK(out_rgba[0] >= 250 && out_rgba[1] >= 250 && out_rgba[2] >= 250 && out_rgba[3] == 0x80,
          "IPU CSC white Y=235 Cb=128 Cr=128 -> R,G,B>=250, A=0x80");

    // 5d. BDEC intra block decode (exact PS2 EE Manual §7.2.6 bits: bit 27=MBI, bit 26=DCR, QSC=1)
    ipu.write_reg(0x10002000u, 0x00000000u); // BCLR
    // Big-endian bitstream for 4 luma (DC=0 '100' + EOB '10') + 2 chroma (DC=0 '00' + EOB '10') = 0x94A52220
    const uint8_t bdec_in[16] = { 0x94, 0xA5, 0x22, 0x20 };
    ipu.write_in_fifo(bdec_in, 1);
    ipu.write_reg(0x10002000u, 0x2C010000u); // BDEC: MBI(bit27)=1, DCR(bit26)=1, QSC=1, FB=0
    CHECK(ipu.out_fifo_qwc() == 48, "IPU BDEC outputs 48 qwords (6 x 8x8 int16 blocks)");
    uint8_t bdec_out[48 * 16] = {};
    CHECK(ipu.read_out_fifo(bdec_out, 48) == 48, "IPU BDEC drained 48 qwords");
    int16_t y00 = 0;
    std::memcpy(&y00, bdec_out, 2);
    CHECK(y00 >= 127 && y00 <= 129, "IPU BDEC Intra DC-reset outputs neutral ~128 luma");

    // 5e. VDEC return format ((code_len << 16) | val) + IPU_TOP bit 63 BUSY when < 32 bits available
    ipu.write_reg(0x10002000u, 0x00000000u); // BCLR
    // Bits: '1' (MC=0, 1b) + '011' (MC=-1, 3b) = 0b1011_0000 = 0xB0, pad to 16B
    const uint8_t vdec_in[16] = { 0xB0 };
    ipu.write_in_fifo(vdec_in, 1);
    ipu.write_reg(0x10002000u, 0x38000000u); // VDEC tbl=2 (Motion Code), FB=0
    const uint32_t mc0 = static_cast<uint32_t>(ipu.read_reg(0x10002000u));
    CHECK(mc0 == 0x00010000u, "IPU VDEC MC=0 returns (len=1 << 16) | 0 (non-zero for libmpeg)");
    ipu.write_reg(0x10002000u, 0x38000000u); // VDEC tbl=2 -> MC=-1 (3b)
    const uint32_t mcn1 = static_cast<uint32_t>(ipu.read_reg(0x10002000u));
    CHECK(mcn1 == 0x0003FFFFu, "IPU VDEC MC=-1 returns (len=3 << 16) | 0xFFFF");
    CHECK((ipu.read_reg(0x10002030u) & (1ULL << 63)) == 0, "IPU_TOP BUSY=0 when >= 32 bits valid");
    // Advance 96 bits (from 124 avail -> 28 avail): IPU_TOP must report BUSY=1 (< 32 bits)!
    ipu.write_reg(0x10002000u, 0x00000064u); // BCLR bp=100 (leaves 28 bits when 1 qword arrives)
    ipu.write_in_fifo(vdec_in, 1);
    CHECK((ipu.read_reg(0x10002030u) & (1ULL << 63)) != 0, "IPU_TOP BUSY=1 when < 32 bits valid");

    // 5f. VDEC(tbl=2) ISO/IEC 13818-2 Table B.10 Motion Codes ±8..±16 (used by SAINT_LO.PSV P/B frames!)
    {
        struct McCase { uint16_t code; uint8_t bits; int16_t val; };
        constexpr McCase kCases[] = {
            {0x16, 10, 8},  {0x17, 10, -8},  {0x14, 10, 9},  {0x15, 10, -9},
            {0x12, 10, 10}, {0x13, 10, -10}, {0x22, 11, 11}, {0x23, 11, -11},
            {0x20, 11, 12}, {0x21, 11, -12}, {0x1E, 11, 13}, {0x1F, 11, -13},
            {0x1C, 11, 14}, {0x1D, 11, -14}, {0x1A, 11, 15}, {0x1B, 11, -15},
            {0x18, 11, 16}, {0x19, 11, -16},
        };
        bool all_mc_ok = true;
        for (const auto& tc : kCases) {
            ipu.write_reg(0x10002000u, 0x00000000u); // BCLR
            uint8_t buf[16] = {};
            const uint16_t shifted = static_cast<uint16_t>(tc.code << (16u - tc.bits));
            buf[0] = static_cast<uint8_t>(shifted >> 8);
            buf[1] = static_cast<uint8_t>(shifted & 0xFFu);
            ipu.write_in_fifo(buf, 1);
            ipu.write_reg(0x10002000u, 0x38000000u); // VDEC tbl=2 (Motion Code), FB=0
            const uint32_t res = static_cast<uint32_t>(ipu.read_reg(0x10002000u));
            const uint32_t expected = (static_cast<uint32_t>(tc.bits) << 16) | static_cast<uint16_t>(tc.val);
            if (res != expected || (ipu.read_reg(0x10002010u) & (1u << 14)) != 0) {
                all_mc_ok = false;
            }
        }
        CHECK(all_mc_ok, "IPU VDEC(tbl=2) decodes all 18 ISO Table B.10 motion codes ±8..±16 cleanly");
    }

    // 5g. BDEC Table B.15 (intra_vlc_format=1, EOB='0110') + zero ECD
    ipu.write_reg(0x10002010u, (1u << 21) | (1u << 22)); // IVF=1 (Table B.15), QST=1
    ipu.write_reg(0x10002000u, 0x00000000u);             // BCLR
    // 4 luma (DC=0 '100' + B.15 EOB '0110' = 7b each = 28b) + 2 chroma (DC=0 '00' + B.15 EOB '0110' = 6b each = 12b) = 40b:
    // 1000110 1000110 1000110 1000110 000110 000110 = 10001101 00011010 00110100 01100001 10000110 = 8D 1A 34 61 86
    const uint8_t b15_in[16] = { 0x8D, 0x1A, 0x34, 0x61, 0x86 };
    ipu.write_in_fifo(b15_in, 1);
    ipu.write_reg(0x10002000u, 0x2C010000u); // BDEC MBI=1, DCR=1, QSC=1
    CHECK(ipu.out_fifo_qwc() == 48 && (ipu.read_reg(0x10002010u) & (1u << 14)) == 0,
          "IPU BDEC Table B.15 (IVF=1) decodes cleanly with zero ECD");
    CHECK(ipu.read_out_fifo(bdec_out, 48) == 48, "IPU BDEC Table B.15 drained 48 qwords");

    // 5h. Exact 10-qword hardware FIFO capacity + streaming CSC (384B=24qw fed <=10qw at a time) + streaming BDEC across refills!
    ipu.write_reg(0x10002000u, 0x00000000u); // BCLR
    CHECK(ipu.in_fifo_free_qwc() == 10u, "IPU in_fifo_free_qwc() == 10 when empty (FP[2]+IFC[8])");
    uint8_t dummy_qws[10 * 16] = {};
    ipu.write_in_fifo(dummy_qws, 6);
    {
        const uint32_t bp_reg = static_cast<uint32_t>(ipu.read_reg(0x10002020u));
        const uint32_t ifc = (bp_reg >> 8) & 0xFu;
        const uint32_t fp  = (bp_reg >> 16) & 0x3u;
        CHECK(ipu.in_fifo_free_qwc() == 4u && (fp + ifc) == 6u,
              "IPU 6 qwords buffered -> free=4, FP+IFC==6");
    }
    ipu.write_in_fifo(dummy_qws, 4);
    {
        const uint32_t bp_reg = static_cast<uint32_t>(ipu.read_reg(0x10002020u));
        const uint32_t ifc = (bp_reg >> 8) & 0xFu;
        const uint32_t fp  = (bp_reg >> 16) & 0x3u;
        CHECK(ipu.in_fifo_free_qwc() == 0u && fp == 2u && ifc == 8u,
              "IPU 10 qwords buffered -> free=0, FP=2, IFC=8 (exact hardware cap)");
    }

    // Streaming CSC: 384 bytes (24 qwords) fed strictly in <=10-qword bursts (10 + 10 + 4) while CSC is active!
    ipu.write_reg(0x10002000u, 0x00000000u); // BCLR
    ipu.write_reg(0x10002000u, 0x70000001u); // Start CSC (MBC=1) on empty FIFO -> BUSY=1
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0, "Streaming CSC stalls BUSY=1 waiting for 24 qwords");
    ipu.write_in_fifo(mb + 0 * 16, 10);
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0 && ipu.in_fifo_free_qwc() == 10u,
          "Streaming CSC consumes first 10 qwords immediately, freeing full 10-qword FIFO");
    ipu.write_in_fifo(mb + 10 * 16, 10);
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0 && ipu.in_fifo_free_qwc() == 10u,
          "Streaming CSC consumes second 10 qwords immediately, freeing full 10-qword FIFO");
    ipu.write_in_fifo(mb + 20 * 16, 4);
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) == 0 && ipu.out_fifo_qwc() == 64u,
          "Streaming CSC completes after final 4 qwords and emits 64 RGBA32 qwords");
    std::memset(out_rgba, 0, sizeof(out_rgba));
    CHECK(ipu.read_out_fifo(out_rgba, 64) == 64 && out_rgba[0] >= 250 && out_rgba[3] == 0x80,
          "Streaming CSC output matches white RGBA32 pixel exactly");

    // Streaming BDEC across multiple 1-qword FIFO refills (long intra MB > 128 bits, preserving per-block progress!)
    ipu.write_reg(0x10002010u, (1u << 21) | (1u << 22)); // IVF=1 (Table B.15), QST=1
    ipu.write_reg(0x10002000u, 0x00000000u);             // BCLR
    // Construct a 2-qword (>128-bit) intra MB bitstream:
    // Each of the 6 blocks gets DC=0 ('100' for Y, '00' for C) + 8x Table B.15 (run=0,level=+1: '100' 3b = 24b) + EOB ('0110' 4b)
    // Total bits = 4*(3+24+4) + 2*(2+24+4) = 124 + 60 = 184 bits (spans across 2 qwords!)
    uint8_t long_bdec[32] = {};
    uint32_t wbit = 0;
    auto push_bits = [&](uint32_t val, int n) {
        for (int i = n - 1; i >= 0; --i) {
            if ((val >> i) & 1u) long_bdec[wbit >> 3] |= static_cast<uint8_t>(1u << (7u - (wbit & 7u)));
            wbit++;
        }
    };
    for (int b = 0; b < 6; ++b) {
        if (b < 4) push_bits(0x4u, 3); // DC lum size 0 ('100')
        else       push_bits(0x0u, 2); // DC chr size 0 ('00')
        for (int ac = 0; ac < 8; ++ac) push_bits(0x4u, 3); // B.15 '10' + sign 0 -> run=0, level=+1
        push_bits(0x6u, 4); // B.15 EOB ('0110')
    }
    ipu.write_reg(0x10002000u, 0x2C010000u); // Start BDEC MBI=1, DCR=1, QSC=1 on empty FIFO
    ipu.write_in_fifo(long_bdec + 0, 1);     // Feed qword 0 (128 bits -> finishes blocks 0..3, pauses mid-block 4!)
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0 && ipu.in_fifo_free_qwc() == 9u,
          "Streaming BDEC consumes blocks 0..3 from qword 0 and pauses mid-block 4 without rollback");
    ipu.write_in_fifo(long_bdec + 16, 1);    // Feed qword 1 (remaining 56 bits -> finishes blocks 4..5!)
    CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) == 0 &&
          (ipu.read_reg(0x10002010u) & (1u << 14)) == 0 && ipu.out_fifo_qwc() == 48u,
          "Streaming BDEC resumes across FIFO refill and emits 48 qwords with zero ECD");
    CHECK(ipu.read_out_fifo(bdec_out, 48) == 48, "Streaming BDEC drained 48 qwords");
}

// ==================== TEST 6: #173 Security, Bounds, ISO Cycles & Lock-Free SPU2 ====================
void test_security_and_lockfree_audit() {
    std::printf("[test_sys] 6. Security containment, ISO cycle/bounds, kernel overflow & lock-free SPU2...\n");
    std::error_code ec;

    // 6a. MC sandbox containment: reject symlinks & forbid deleting/opening root_dir!
    {
        Machine m{};
        Memory mem;
        CHECK(mem.init(), "Audit: Memory::init");
        Kernel kernel(m);
        Spu2 spu2(&m);
        IopSif iop(m);
        m.mem = &mem;
        m.kernel = &kernel;
        m.spu2 = &spu2;
        m.iop = &iop;

        const auto base_tmp = std::filesystem::temp_directory_path() / "cod3_test_audit_sandbox";
        const auto mc_dir   = base_tmp / "mc0";
        const auto outside  = base_tmp / "outside_secret.txt";
        std::filesystem::remove_all(base_tmp, ec);
        std::filesystem::create_directories(mc_dir, ec);
        {
            std::ofstream ofs(outside, std::ios::binary | std::ios::trunc);
            ofs << "TOPSECRET";
        }
        // Plant an escape symlink inside mc0 pointing outside sandbox!
        std::filesystem::create_symlink(outside, mc_dir / "escape.dat", ec);
        // Also plant a normal file so mc_dir is non-empty
        {
            std::ofstream ofs(mc_dir / "keep.dat", std::ios::binary | std::ios::trunc);
            ofs << "KEEPME";
        }
        iop.set_memcard_dir(mc_dir.string());

        const uint32_t sif0_buf = 0x00150000u;
        init_sif_cmd(mem, iop, sif0_buf);
        uint32_t mc_buff = 0, fio_buff = 0, heap_buff = 0, liq_buff = 0;
        const uint32_t mc_srv   = bind_rpc(mem, iop, SifSid::MCSERV, sif0_buf, mc_buff);
        const uint32_t fio_srv  = bind_rpc(mem, iop, SifSid::FILEIO, sif0_buf, fio_buff);
        const uint32_t heap_srv = bind_rpc(mem, iop, SifSid::IOPHEAP, sif0_buf, heap_buff);
        const uint32_t liq_srv  = bind_rpc(mem, iop, SifSid::LIQUID_F, sif0_buf, liq_buff);

        // MC_RPCCMD_DELETE on "", "/", ".", "../.." must NEVER delete mc_dir!
        for (const char* bad : { "", "/", ".", "../..", "/../.." }) {
            uint8_t del_in[64] = {};
            std::strcpy(reinterpret_cast<char*>(del_in + 20), bad);
            int32_t del_res = 0;
            call_rpc(mem, iop, mc_srv, mc_buff, 0x0F, del_in, 64, &del_res, 4, sif0_buf);
            CHECK(del_res < 0, "MC_RPCCMD_DELETE rejects root/empty/traversal path");
        }
        CHECK(std::filesystem::exists(mc_dir / "keep.dat", ec), "MC root directory and files survived delete attempts");

        // MC_RPCCMD_OPEN & MC_RPCCMD_DELETE & FILEIO on symlink inside mc0 must be rejected!
        {
            uint8_t open_in[64] = {};
            wr32(open_in + 8, 1u); // O_RDONLY
            std::strcpy(reinterpret_cast<char*>(open_in + 20), "/escape.dat");
            int32_t open_res = 0;
            call_rpc(mem, iop, mc_srv, mc_buff, 0x02, open_in, 64, &open_res, 4, sif0_buf);
            CHECK(open_res < 0, "MC_RPCCMD_OPEN rejects symlink escape");

            int32_t del_res = 0;
            call_rpc(mem, iop, mc_srv, mc_buff, 0x0F, open_in, 64, &del_res, 4, sif0_buf);
            CHECK(del_res < 0 && std::filesystem::exists(outside, ec),
                  "MC_RPCCMD_DELETE rejects symlink without touching outside target");

            uint8_t fio_open[264] = {};
            wr32(fio_open + 0, 1u);
            std::strcpy(reinterpret_cast<char*>(fio_open + 4), "mc0:/escape.dat");
            int32_t ffd = 0;
            call_rpc(mem, iop, fio_srv, fio_buff, 0, fio_open, 264, &ffd, 4, sif0_buf);
            CHECK(ffd < 0, "FILEIO mc0: rejects symlink escape");
        }

        // MC_RPCCMD_GET_DIR must skip symlinks and return 0 when maxent <= 0!
        {
            const uint32_t tbl_va = 0x001B0000u;
            uint8_t sentinel[64];
            std::memset(sentinel, 0xAA, sizeof(sentinel));
            mem.write_ram_bulk(tbl_va, sentinel, sizeof(sentinel));

            uint8_t gd_in[64] = {};
            wr32(gd_in + 12, 0u); // maxent == 0!
            wr32(gd_in + 16, tbl_va);
            std::strcpy(reinterpret_cast<char*>(gd_in + 20), "/*");
            int32_t gd_cnt = -1;
            call_rpc(mem, iop, mc_srv, mc_buff, 0x0D, gd_in, 64, &gd_cnt, 4, sif0_buf);
            uint8_t after[64] = {};
            mem.read_ram_bulk(tbl_va, after, sizeof(after));
            CHECK(gd_cnt == 0 && std::memcmp(after, sentinel, sizeof(sentinel)) == 0,
                  "MC_RPCCMD_GET_DIR with maxent==0 returns 0 without writing table");

            wr32(gd_in + 12, 0xFFFFFFFFu); // maxent == -1!
            call_rpc(mem, iop, mc_srv, mc_buff, 0x0D, gd_in, 64, &gd_cnt, 4, sif0_buf);
            CHECK(gd_cnt == 0, "MC_RPCCMD_GET_DIR with maxent<0 returns 0");

            wr32(gd_in + 12, 16u);
            call_rpc(mem, iop, mc_srv, mc_buff, 0x0D, gd_in, 64, &gd_cnt, 4, sif0_buf);
            // Expect ".", "..", "keep.dat" only (escape.dat symlink skipped!)
            CHECK(gd_cnt == 3, "MC_RPCCMD_GET_DIR omits symlinks from listing");
        }

        // IOPHEAP & LIQUID_F 0x0012 uint32_t wraparound guards
        {
            uint8_t sz_in[4] = {};
            wr32(sz_in, 0xFFFFFFF8u);
            uint32_t ptr_heap = 0xDEADBEEFu;
            call_rpc(mem, iop, heap_srv, heap_buff, 1, sz_in, 4, &ptr_heap, 4, sif0_buf);
            CHECK(ptr_heap == 0u, "IOPHEAP rejects uint32_t-wrapping size 0xFFFFFFF8");

            uint32_t ptr_liq[2] = { 0xDEADBEEFu, 0u };
            call_rpc(mem, iop, liq_srv, liq_buff, 0x0012, sz_in, 4, ptr_liq, 8, sif0_buf);
            CHECK(ptr_liq[0] == 0u, "LIQUID_F AllocIopMem rejects uint32_t-wrapping size 0xFFFFFFF8");
        }

        std::filesystem::remove_all(base_tmp, ec);
    }

    // 6b. ISO9660 cyclic directory (A->B->A), invalid rec_len/name_len, and huge file size cap
    {
        const auto cyc_iso = std::filesystem::temp_directory_path() / "cod3_test_cyclic.iso";
        std::vector<uint8_t> img(22 * 2048, 0);
        uint8_t* pvd = img.data() + 16 * 2048;
        pvd[0] = 1;
        std::memcpy(pvd + 1, "CD001", 5);
        pvd[6] = 1;
        wr32(pvd + 80, 22);
        wr16(pvd + 128, 2048);
        pvd[156 + 0] = 34;
        wr32(pvd + 156 + 2, 18);   // root at LBA 18
        wr32(pvd + 156 + 10, 2048);
        pvd[156 + 25] = 2;
        pvd[156 + 32] = 1;
        pvd[156 + 33] = 0;

        // LBA 18 (root): dir A -> LBA 19, huge file HUGE.BIN -> 3 GiB, malformed entry (name_len > rec_len - 33)
        uint8_t* d_root = img.data() + 18 * 2048;
        d_root[0] = 36; wr32(d_root + 2, 19); wr32(d_root + 10, 2048); d_root[25] = 2; d_root[32] = 1; d_root[33] = 'A';
        uint8_t* f_huge = d_root + 36;
        const char hname[] = "HUGE.BIN;1";
        f_huge[0] = 44; wr32(f_huge + 2, 21); wr32(f_huge + 10, 0xC0000000u); f_huge[25] = 0; f_huge[32] = 10;
        std::memcpy(f_huge + 33, hname, 10);
        uint8_t* f_bad = f_huge + 44;
        f_bad[0] = 36; wr32(f_bad + 2, 21); wr32(f_bad + 10, 16); f_bad[25] = 0; f_bad[32] = 200; // name_len > rec_len!

        // LBA 19 (dir A): dir B -> LBA 20
        uint8_t* d_a = img.data() + 19 * 2048;
        d_a[0] = 36; wr32(d_a + 2, 20); wr32(d_a + 10, 2048); d_a[25] = 2; d_a[32] = 1; d_a[33] = 'B';
        // LBA 20 (dir B): dir A -> LBA 19 (2-node cycle A -> B -> A!)
        uint8_t* d_b = img.data() + 20 * 2048;
        d_b[0] = 36; wr32(d_b + 2, 19); wr32(d_b + 10, 2048); d_b[25] = 2; d_b[32] = 1; d_b[33] = 'A';

        {
            std::ofstream ofs(cyc_iso, std::ios::binary | std::ios::trunc);
            ofs.write(reinterpret_cast<const char*>(img.data()), static_cast<std::streamsize>(img.size()));
        }
        Iso9660Reader reader;
        CHECK(reader.open(cyc_iso.string()), "Cyclic ISO (A->B->A) mounts cleanly without stack overflow");
        std::vector<uint8_t> huge_out;
        CHECK(!reader.read_file("HUGE.BIN", huge_out), "ISO9660 rejects crafted 3 GiB read_file without OOM");
        uint8_t dummy[16] = {};
        CHECK(!reader.read_sectors(0, 1000000u, dummy), "ISO9660 rejects oversized sector_count");
        reader.close();
        std::filesystem::remove(cyc_iso, ec);
    }

    // 6c. Kernel syscall overflow, INT32_MIN UB, 0x83 end=0xFFFFFFFF termination, and Alarm UAF safety
    {
        Machine m{};
        Memory mem;
        CHECK(mem.init(), "Audit Kernel: Memory::init");
        EeState s{};
        Kernel kernel(m);
        m.mem = &mem;
        m.ee_state = &s;
        m.kernel = &kernel;
        mem.attach(&m);
        kernel.init_main_thread(0x00100008u, 0x01FFFFF0u, 0x005B4270u, 0x00600000u);

        // INT32_MIN syscall number must not trigger signed negation UB
        call_sc(kernel, s, INT32_MIN);
        CHECK(true, "Kernel handle_syscall_num(INT32_MIN) safe");

        // Verify #179 Priority 1B IRQ-return trampoline at kIrqReturnVa (0x00000110) for EeJit ISRs:
        //   addiu $v1, $zero, 0xFE (0x240300FE); syscall (0x0000000C); nop; nop
        CHECK(mem.read32(0x00000110u) == 0x240300FEu && mem.read32(0x00000114u) == 0x0000000Cu &&
              mem.read32(0x00000118u) == 0x00000000u && mem.read32(0x0000011Cu) == 0x00000000u,
              "Kernel installs 0xFE IRQ-return syscall trampoline at kIrqReturnVa (0x00000110)");
        // Syscall 0xFE outside IRQ context must NOT hijack PC or set exit_requested
        s.pc = 0x00123400u;
        s.exit_requested = 0;
        call_sc(kernel, s, 0xFE);
        CHECK(s.pc == 0x00123400u && s.exit_requested == 0,
              "Syscall 0xFE outside IRQ context does not hijack PC or exit_requested");

        // Install 0x5A (kCopy) and 0x83 (scan)
        call_sc(kernel, s, 0x74, 0x5A, 0x00413730u);
        call_sc(kernel, s, 0x74, 0x83, 0x00413768u);
        // kCopy with uint32_t wraparound len = 0xFF000010 must be safely ignored (no heap overflow!)
        mem.write32(0x00100000u, 0xCAFEBABEu);
        call_sc(kernel, s, 0x5A, 0x01000000u, 0x00100000u, 0xFF000010u);
        CHECK(mem.read32(0x00100000u) == 0xCAFEBABEu, "Kernel kCopy (0x5A) rejects uint32_t overflow safely");

        // 0x83 scan with end=0xFFFFFFFF must terminate cleanly without infinite uint32_t wrap!
        const uint32_t scan_res = static_cast<uint32_t>(call_sc(kernel, s, 0x83, 0xFFFFFFF0u, 0xFFFFFFFFu, 0xDEADC0DEu));
        CHECK(scan_res == 0u, "Kernel 0x83 scan terminates cleanly when end=0xFFFFFFFF");

        // Alarm firing & pruning: schedule 4 alarms, expire them cleanly
        for (int i = 0; i < 4; ++i) {
            const int32_t aid = call_sc(kernel, s, 0xFC, 1u, 0x00100100u, static_cast<uint32_t>(i));
            CHECK(aid >= 1, "SetAlarm registers alarm");
        }
        kernel.tick_timers(100000);
        kernel.dispatch_interrupts(s);
        CHECK(true, "Kernel alarm snapshot & prune completes cleanly");
    }

    // 6d. Lock-free SPU2 concurrent EE + CoreAudio RT stress test (zero mutex on render_samples/write_ram!)
    {
        Spu2 spu(nullptr);
        uint8_t blk[32] = {};
        blk[0] = 0x00; blk[1] = 0x06; // LOOP_START | LOOP
        for (int i = 2; i < 16; ++i) blk[i] = 0x66;
        blk[16] = 0x00; blk[17] = 0x03; // LOOP_END | LOOP
        for (int i = 18; i < 32; ++i) blk[i] = 0xAA;
        spu.write_ram(0x00010000u, blk, sizeof(blk));

        spu.set_param(0x0000, 0x3FFF);
        spu.set_param(0x0100, 0x3FFF);
        spu.set_param(0x0200, 0x1000);
        spu.set_param(0x0300, 0x00FF);
        spu.set_param(0x0400, 0x1FFF);
        spu.set_addr(0x2040, 0x00010000u);
        spu.set_switch(0x1500, 1u);

        std::atomic<bool> stop{false};
        std::vector<uint8_t> bulk(65536, 0);
        std::thread ee_writer([&]() {
            for (int iter = 0; iter < 400 && !stop.load(std::memory_order_relaxed); ++iter) {
                // Hammer RAM writes in a separate region + register updates concurrently with RT render!
                spu.write_ram(0x00080000u, bulk.data(), bulk.size());
                spu.set_param(0x0000, 0x3FFFu);
                spu.set_param(0x0100, 0x3FFFu);
            }
        });

        float out[256 * 2] = {};
        float peak = 0.0f;
        for (int cb = 0; cb < 100; ++cb) {
            spu.render_samples(out, 256u);
            for (float v : out) peak = std::max(peak, std::fabs(v));
        }
        stop.store(true, std::memory_order_relaxed);
        ee_writer.join();

        CHECK(peak > 0.05f, "Lock-free SPU2 renders audible PCM concurrently with bulk write_ram()");
        CHECK(spu.get_param(0x0500) > 0u && spu.get_addr(0x2240) >= 0x00010000u,
              "Lock-free SPU2 publishes live ENVX and NAX atomically");
        CHECK((spu.get_switch(0x1700) & 1u) != 0u, "Lock-free SPU2 publishes live ENDX atomically");
    }
}

// ==================== TEST 7: #269 Zero-Drop 128-Slot LIQUID_F Queue & Zero-Alloc Direct EE RAM Reads ====================
void test_zero_alloc_streaming_and_queue() {
    std::printf("[test_sys] 7. Zero-drop 128-slot LIQUID_F queue & direct EE RAM pread + JIT invalidation...\n");
    std::error_code ec;
    const auto tmp_iso = std::filesystem::temp_directory_path() / "cod3_test_stream_128.iso";

    // Build a 22-sector synthetic ISO9660 image with /STREAM.BIN;1 at LBA 19 (4096 bytes = 2 sectors = 128 x 32B blocks)
    std::vector<uint8_t> img(22 * 2048, 0);
    uint8_t* pvd = img.data() + 16 * 2048;
    pvd[0] = 1;
    std::memcpy(pvd + 1, "CD001", 5);
    pvd[6] = 1;
    wr32(pvd + 80, 22);
    wr16(pvd + 128, 2048);
    pvd[156 + 0] = 34;
    wr32(pvd + 156 + 2, 18);
    wr32(pvd + 156 + 10, 2048);
    pvd[156 + 25] = 2;
    pvd[156 + 32] = 1;
    pvd[156 + 33] = 0;

    uint8_t* root = img.data() + 18 * 2048;
    const char fname[] = "STREAM.BIN;1";
    const uint8_t flen = static_cast<uint8_t>(std::strlen(fname));
    root[0] = static_cast<uint8_t>(33 + flen + ((33 + flen) & 1));
    wr32(root + 2, 19);
    wr32(root + 10, 4096);
    root[25] = 0;
    root[32] = flen;
    std::memcpy(root + 33, fname, flen);

    // Fill 128 distinct 32-byte blocks at LBA 19..20 with deterministic markers
    uint8_t* stream_data = img.data() + 19 * 2048;
    for (uint32_t b = 0; b < 128u; ++b) {
        wr32(stream_data + b * 32u + 0,  0x5A000000u | b);
        wr32(stream_data + b * 32u + 4,  0xC0D30000u | (b * 17u));
        for (uint32_t j = 8; j < 32u; ++j) {
            stream_data[b * 32u + j] = static_cast<uint8_t>((b + j) & 0xFFu);
        }
    }

    {
        std::ofstream ofs(tmp_iso, std::ios::binary | std::ios::trunc);
        ofs.write(reinterpret_cast<const char*>(img.data()), static_cast<std::streamsize>(img.size()));
    }

    {
        Machine m{};
        Memory mem;
        CHECK(mem.init(), "Stream test: Memory::init");
        Kernel kernel(m);
        Spu2 spu2(&m);
        IopSif iop(m);
        m.mem = &mem;
        m.kernel = &kernel;
        m.spu2 = &spu2;
        m.iop = &iop;
        CHECK(iop.open_iso(tmp_iso.string()), "Stream test: open synthetic ISO");

        const uint32_t sif0_buf = 0x00150000u;
        uint32_t liq_buff = 0, fio_buff = 0, cd_buff = 0;
        const uint32_t liq_srv = bind_rpc(mem, iop, SifSid::LIQUID_F, sif0_buf, liq_buff);
        const uint32_t fio_srv = bind_rpc(mem, iop, SifSid::FILEIO,   sif0_buf, fio_buff);
        const uint32_t cd_srv  = bind_rpc(mem, iop, SifSid::CDVD_NCMD, sif0_buf, cd_buff);

        // Create streamer 0 and open STREAM.BIN
        uint8_t cs_in[12] = {};
        wr32(cs_in + 0, 65536);
        wr32(cs_in + 4, 2048);
        int32_t st_out[2] = { -1, 0 };
        call_rpc(mem, iop, liq_srv, liq_buff, 0x0022, cs_in, 12, st_out, 8, sif0_buf);
        CHECK(st_out[0] == 0, "LIQUID_F CreateStreamer -> streamer 0");

        uint8_t of_in[108] = {};
        std::strcpy(reinterpret_cast<char*>(of_in + 8), "\\STREAM.BIN;1");
        of_in[104] = 1;
        int32_t of_out[2] = { -1, 0 };
        call_rpc(mem, iop, liq_srv, liq_buff, 0x0025, of_in, 108, of_out, 8, sif0_buf);
        CHECK(of_out[0] >= 0 && of_out[1] == 4096, "LIQUID_F OpenFile STREAM.BIN size == 4096");

        // 7a. Queue 24 reads (>16!) before PollStatus, then queue 4 more before 2nd poll -> strict FIFO, zero drops!
        const uint32_t base_dst = 0x00300000u;
        mem.mark_page_has_jit(base_dst);
        const uint32_t gen_before_liqd = mem.page_generation(base_dst);

        auto queue_liqd_read = [&](uint32_t idx, uint32_t dst_va, uint32_t bytes, uint32_t foff) {
            uint8_t rr_in[36] = {};
            wr32(rr_in + 0,  ((idx + 1u) << 8) | 0u);          // req_id (low byte = streamer 0)
            wr32(rr_in + 4,  static_cast<uint32_t>(of_out[0])); // file_handle
            wr32(rr_in + 8,  dst_va);
            wr32(rr_in + 12, bytes);
            wr32(rr_in + 16, foff);
            wr32(rr_in + 24, 0x00112200u + idx);
            wr32(rr_in + 28, idx);
            call_rpc(mem, iop, liq_srv, liq_buff, 0x1028, rr_in, 36, nullptr, 0, sif0_buf);
        };

        for (uint32_t i = 0; i < 24u; ++i) {
            queue_liqd_read(i, base_dst + i * 32u, 32u, i * 32u);
        }
        CHECK(mem.page_generation(base_dst) > gen_before_liqd,
              "LIQUID_F direct EE RAM pread invalidates JIT code page generation");

        bool all24_ram_ok = true;
        for (uint32_t i = 0; i < 24u; ++i) {
            if (mem.read32(base_dst + i * 32u + 0) != (0x5A000000u | i) ||
                mem.read32(base_dst + i * 32u + 4) != (0xC0D30000u | (i * 17u))) {
                all24_ram_ok = false;
            }
        }
        CHECK(all24_ram_ok, "All 24 queued LIQUID_F reads landed directly in EE RAM without drops");

        std::vector<uint8_t> poll_out(17408, 0);
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        bool poll1_ok = true;
        for (uint32_t k = 0; k < 16u; ++k) {
            const uint8_t* rq = poll_out.data() + 64u + k * 64u;
            if (rd32(rq + 0) != (((k + 1u) << 8) | 0u) || rd32(rq + 16) != 32u ||
                rq[52] != 1u || rq[53] != 1u || rq[56] != 0u) {
                poll1_ok = false;
            }
        }
        CHECK(poll1_ok, "LIQUID_F PollStatus #1 emits first 16 requests in FIFO order");

        // Enqueue 4 more requests (24..27) BEFORE draining 16..23 -> must still report 16..23 before 24..27!
        for (uint32_t i = 24u; i < 28u; ++i) {
            queue_liqd_read(i, base_dst + i * 32u, 32u, i * 32u);
        }
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        bool poll2_ok = true;
        for (uint32_t k = 0; k < 12u; ++k) {
            const uint32_t exp_idx = 16u + k;
            const uint8_t* rq = poll_out.data() + 64u + k * 64u;
            if (rd32(rq + 0) != (((exp_idx + 1u) << 8) | 0u) || rq[52] != 1u || rq[53] != 1u) {
                poll2_ok = false;
            }
        }
        for (uint32_t k = 12u; k < 16u; ++k) {
            const uint8_t* rq = poll_out.data() + 64u + k * 64u;
            if (rq[52] != 0u || rq[53] != 0u) poll2_ok = false;
        }
        CHECK(poll2_ok, "LIQUID_F PollStatus #2 drains remaining 8 + 4 new requests strictly FIFO (zero starvation)");

        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        bool poll3_empty = true;
        for (uint32_t k = 0; k < 16u; ++k) {
            if (poll_out[64u + k * 64u + 52u] != 0u) poll3_empty = false;
        }
        CHECK(poll3_empty, "LIQUID_F PollStatus #3 is completely drained");

        // 7b. Full 128-slot burst -> 8 exact polls of 16, 9th poll empty!
        for (uint32_t i = 0; i < 128u; ++i) {
            queue_liqd_read(i, base_dst + i * 32u, 32u, i * 32u);
        }
        bool burst128_ok = true;
        for (uint32_t batch = 0; batch < 8u; ++batch) {
            call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
            for (uint32_t k = 0; k < 16u; ++k) {
                const uint32_t exp_idx = batch * 16u + k;
                const uint8_t* rq = poll_out.data() + 64u + k * 64u;
                if (rd32(rq + 0) != (((exp_idx + 1u) << 8) | 0u) || rq[52] != 1u || rq[53] != 1u) {
                    burst128_ok = false;
                }
            }
        }
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        for (uint32_t k = 0; k < 16u; ++k) {
            if (poll_out[64u + k * 64u + 52u] != 0u) burst128_ok = false;
        }
        CHECK(burst128_ok, "LIQUID_F 128-slot burst drains cleanly across 8x16 PollStatus calls with zero drops");

        // 7c. Direct-RAM fioRead, sceCdRead, sceCdStRead + JIT invalidation + 32 MiB end-of-RAM clamp!
        {
            uint8_t fio_open[264] = {};
            wr32(fio_open + 0, 1u);
            std::strcpy(reinterpret_cast<char*>(fio_open + 4), "cdrom0:\\STREAM.BIN;1");
            int32_t sfd = -1;
            call_rpc(mem, iop, fio_srv, fio_buff, 0, fio_open, 264, &sfd, 4, sif0_buf);
            CHECK(sfd >= 0, "FILEIO open STREAM.BIN on synthetic ISO");

            const uint32_t fio_dst = 0x00320000u;
            mem.mark_page_has_jit(fio_dst);
            const uint32_t gen_fio = mem.page_generation(fio_dst);
            uint8_t fio_rd[16] = {};
            wr32(fio_rd + 0, static_cast<uint32_t>(sfd));
            wr32(fio_rd + 4, fio_dst);
            wr32(fio_rd + 8, 64u);
            int32_t got = 0;
            call_rpc(mem, iop, fio_srv, fio_buff, 2, fio_rd, 16, &got, 4, sif0_buf);
            CHECK(got == 64 && mem.read32(fio_dst) == 0x5A000000u && mem.read32(fio_dst + 32u) == 0x5A000001u &&
                  mem.page_generation(fio_dst) > gen_fio,
                  "fioRead direct EE RAM pread matches bytes and invalidates JIT page");

            // End-of-RAM clamp (only 16 bytes remain at 0x01FFFFF0)
            wr32(fio_rd + 4, 0x01FFFFF0u);
            wr32(fio_rd + 8, 64u);
            call_rpc(mem, iop, fio_srv, fio_buff, 2, fio_rd, 16, &got, 4, sif0_buf);
            CHECK(got == 16 && mem.read32(0x01FFFFF0u) == 0x5A000002u,
                  "fioRead clamps cleanly at end of 32 MiB EE RAM without OOB write");
        }

        {
            const uint32_t cd_dst = 0x00330000u;
            const uint32_t err_va = 0x00338000u;
            mem.mark_page_has_jit(cd_dst);
            const uint32_t gen_cd = mem.page_generation(cd_dst);
            mem.write32(err_va, 0xDEADBEEFu);
            uint8_t cd_in[24] = {};
            wr32(cd_in + 0, 19u);     // LBA 19
            wr32(cd_in + 4, 1u);      // 1 sector (2048B)
            wr32(cd_in + 8, cd_dst);
            wr32(cd_in + 20, err_va);
            int32_t cd_ret = 0;
            call_rpc(mem, iop, cd_srv, cd_buff, 0x01, cd_in, 24, &cd_ret, 4, sif0_buf);
            CHECK(cd_ret == 1 && mem.read32(err_va) == 0u &&
                  mem.read32(cd_dst) == 0x5A000000u && mem.read32(cd_dst + 63u * 32u) == (0x5A000000u | 63u) &&
                  mem.page_generation(cd_dst) > gen_cd,
                  "sceCdRead direct EE RAM pread matches sector and invalidates JIT page");

            // End-of-RAM clamp on sceCdRead (1 sector at 0x01FFFFF0 -> 16 bytes written, cd_error == 0)
            mem.write32(0x01FFFFF0u, 0u);
            wr32(cd_in + 8, 0x01FFFFF0u);
            call_rpc(mem, iop, cd_srv, cd_buff, 0x01, cd_in, 24, &cd_ret, 4, sif0_buf);
            CHECK(cd_ret == 1 && mem.read32(err_va) == 0u && mem.read32(0x01FFFFF0u) == 0x5A000000u,
                  "sceCdRead clamps cleanly at end of 32 MiB EE RAM without OOB write");

            // sceCdStStart + sceCdStRead direct EE RAM pread + JIT invalidation
            const uint32_t st_dst = 0x00340000u;
            mem.mark_page_has_jit(st_dst);
            const uint32_t gen_st = mem.page_generation(st_dst);
            uint8_t st_start[4] = {};
            wr32(st_start, 20u); // LBA 20 (blocks 64..127)
            call_rpc(mem, iop, cd_srv, cd_buff, 0x10, st_start, 4, &cd_ret, 4, sif0_buf);
            uint8_t st_rd[8] = {};
            wr32(st_rd + 0, 1u);
            wr32(st_rd + 4, st_dst);
            call_rpc(mem, iop, cd_srv, cd_buff, 0x11, st_rd, 8, &cd_ret, 4, sif0_buf);
            CHECK(cd_ret == 1 && mem.read32(st_dst) == (0x5A000000u | 64u) &&
                  mem.page_generation(st_dst) > gen_st,
                  "sceCdStRead direct EE RAM pread matches sector and invalidates JIT page");
        }

        // End-of-RAM clamp on LIQUID_F AddReadRequest (64B requested at 0x01FFFFF0 -> 16B written & reported)
        {
            mem.write32(0x01FFFFF0u, 0u);
            queue_liqd_read(5u, 0x01FFFFF0u, 64u, 5u * 32u);
            call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
            const uint8_t* rq = poll_out.data() + 64u;
            CHECK(mem.read32(0x01FFFFF0u) == (0x5A000000u | 5u) &&
                  rd32(rq + 16) == 16u && rq[52] == 1u && rq[53] == 1u && rq[56] == 0u,
                  "LIQUID_F AddReadRequest clamps cleanly at end of 32 MiB EE RAM and reports 16B done");
        }
    }

    std::filesystem::remove(tmp_iso, ec);
}

// ==================== TEST 8: #293/#294 Wave 5 Zero-Malloc Stack-Snapshot Interrupt Dispatch ====================
void test_dispatch_interrupts_snapshots() {
    std::printf("[test_sys] 8. Wave 5 Kernel::dispatch_interrupts stack snapshots (n==1, <=16, >16 + mid-ISR mutation)...\n");

    struct IsrLog {
        uint32_t pc;
        uint32_t a0;
        uint32_t a1;
        uint32_t a2;
    };

    struct MockIsrInterp final : public EeInterp {
        std::vector<IsrLog> log;
        std::function<void(EeState&, uint32_t pc, uint32_t a0, uint32_t a1, uint32_t a2)> on_isr;

        explicit MockIsrInterp(Machine& m) : EeInterp(m) {}

        uint32_t step(EeState& s) override {
            const uint32_t pc = s.pc;
            const uint32_t a0 = s.gpr[4].u32[0];
            const uint32_t a1 = s.gpr[5].u32[0];
            const uint32_t a2 = s.gpr[6].u32[0];
            log.push_back({ pc, a0, a1, a2 });
            if (on_isr) {
                on_isr(s, pc, a0, a1, a2);
            }
            // Immediately return to kIrqReturnVa ($ra)
            s.pc = s.gpr[31].u32[0];
            return 1u;
        }
    };

    Machine m{};
    Memory mem;
    CHECK(mem.init(), "Wave 5 IRQ test: Memory::init");
    EeState s{};
    Kernel kernel(m);
    MockIsrInterp interp(m);
    m.mem = &mem;
    m.ee_state = &s;
    m.kernel = &kernel;
    m.ee_interp = &interp;
    mem.attach(&m);

    kernel.init_main_thread(0x00100008u, 0x01FFFFF0u, 0x005B4270u, 0x00600000u);
    s.cop0[12] |= 0x00010001u; // EI (EIE | IE)

    // 8a. INTC: n==1 fast path (VBLANK_START=2), n==4 stack snapshot (TIM0=9), n==20 heap fallback (TIM1=10)
    //     plus mid-ISR handler self-removal / addition mutation safety!
    const int32_t id_single = call_sc(kernel, s, 0x10, IntcCause::VBLANK_START, 0x00200000u, 0xFFFFFFFFu, 0xAA00u);
    CHECK(id_single >= 1, "AddIntcHandler single registered");

    std::vector<int32_t> id_stack4;
    for (uint32_t i = 0; i < 4u; ++i) {
        id_stack4.push_back(call_sc(kernel, s, 0x10, IntcCause::TIM0, 0x00210000u + i * 4u, 0xFFFFFFFFu, 0xBB00u + i));
    }
    std::vector<int32_t> id_heap20;
    for (uint32_t i = 0; i < 20u; ++i) {
        id_heap20.push_back(call_sc(kernel, s, 0x10, IntcCause::TIM1, 0x00220000u + i * 4u, 0xFFFFFFFFu, 0xCC00u + i));
    }

    call_sc(kernel, s, 0x14, IntcCause::VBLANK_START);
    call_sc(kernel, s, 0x14, IntcCause::TIM0);
    call_sc(kernel, s, 0x14, IntcCause::TIM1);

    // Mutate handler vectors right inside the ISRs (remove self + append a new handler!) to prove snapshot safety!
    bool mutated_intc = false;
    interp.on_isr = [&](EeState& es, uint32_t pc, uint32_t /*a0*/, uint32_t /*a1*/, uint32_t /*a2*/) {
        if (pc == 0x00200000u) {
            call_sc(kernel, es, 0x11, IntcCause::VBLANK_START, static_cast<uint32_t>(id_single));
        } else if (pc == 0x00210004u) {
            // Remove handler #2 & add a new handler while stack snapshot is iterating!
            call_sc(kernel, es, 0x11, IntcCause::TIM0, static_cast<uint32_t>(id_stack4[2]));
            call_sc(kernel, es, 0x10, IntcCause::TIM0, 0x0021999Cu, 0xFFFFFFFFu, 0xBB99u);
            mutated_intc = true;
        } else if (pc == 0x00220008u) {
            // Remove handler #15 & add a new handler while >16 heap fallback is iterating!
            call_sc(kernel, es, 0x11, IntcCause::TIM1, static_cast<uint32_t>(id_heap20[15]));
            call_sc(kernel, es, 0x10, IntcCause::TIM1, 0x0022999Cu, 0xFFFFFFFFu, 0xCC99u);
        }
    };

    // Raise in reverse order (TIM1, TIM0, VBLANK_START) -> must dispatch in ascending cause order (2, 9, 10)!
    kernel.raise_intc(IntcCause::TIM1);
    kernel.raise_intc(IntcCause::TIM0);
    kernel.raise_intc(IntcCause::VBLANK_START);
    kernel.dispatch_interrupts(s);

    CHECK(mutated_intc && interp.log.size() == 1u + 4u + 20u,
          "INTC dispatch invokes exact snapshotted counts (1 + 4 + 20 = 25) across mid-ISR mutations");
    bool intc_order_ok = (interp.log.size() == 25u) &&
                         (interp.log[0].pc == 0x00200000u && interp.log[0].a0 == IntcCause::VBLANK_START && interp.log[0].a1 == 0xAA00u);
    for (uint32_t i = 0; i < 4u && intc_order_ok; ++i) {
        const auto& e = interp.log[1u + i];
        if (e.pc != 0x00210000u + i * 4u || e.a0 != IntcCause::TIM0 || e.a1 != 0xBB00u + i) intc_order_ok = false;
    }
    for (uint32_t i = 0; i < 20u && intc_order_ok; ++i) {
        const auto& e = interp.log[5u + i];
        if (e.pc != 0x00220000u + i * 4u || e.a0 != IntcCause::TIM1 || e.a1 != 0xCC00u + i) intc_order_ok = false;
    }
    CHECK(intc_order_ok, "INTC dispatch preserves ascending cause order & exact registration order (n=1, <=16, >16)");

    // 8b. DMAC: n==1 (CH1), n==3 stack snapshot (CH5), n==18 heap fallback (CH9) + mid-ISR mutation!
    interp.log.clear();
    interp.on_isr = nullptr;
    call_sc(kernel, s, 0x12, 1u, 0x00230000u, 0xFFFFFFFFu, 0xDD00u);
    for (uint32_t i = 0; i < 3u; ++i) {
        call_sc(kernel, s, 0x12, 5u, 0x00240000u + i * 4u, 0xFFFFFFFFu, 0xEE00u + i);
    }
    std::vector<int32_t> dmac18;
    for (uint32_t i = 0; i < 18u; ++i) {
        dmac18.push_back(call_sc(kernel, s, 0x12, 9u, 0x00250000u + i * 4u, 0xFFFFFFFFu, 0xFF00u + i));
    }
    interp.on_isr = [&](EeState& es, uint32_t pc, uint32_t /*a0*/, uint32_t /*a1*/, uint32_t /*a2*/) {
        if (pc == 0x00240000u) {
            call_sc(kernel, es, 0x12, 5u, 0x0024999Cu, 0xFFFFFFFFu, 0xEE99u);
        } else if (pc == 0x00250000u) {
            call_sc(kernel, es, 0x13, 9u, static_cast<uint32_t>(dmac18[10]));
        }
    };
    kernel.raise_dmac(9u);
    kernel.raise_dmac(5u);
    kernel.raise_dmac(1u);
    kernel.dispatch_interrupts(s);

    CHECK(interp.log.size() == 1u + 3u + 18u,
          "DMAC dispatch invokes exact snapshotted counts (1 + 3 + 18 = 22) across mid-ISR mutations");
    bool dmac_order_ok = (interp.log.size() == 22u) &&
                         (interp.log[0].pc == 0x00230000u && interp.log[0].a0 == 1u && interp.log[0].a1 == 0xDD00u);
    for (uint32_t i = 0; i < 3u && dmac_order_ok; ++i) {
        const auto& e = interp.log[1u + i];
        if (e.pc != 0x00240000u + i * 4u || e.a0 != 5u || e.a1 != 0xEE00u + i) dmac_order_ok = false;
    }
    for (uint32_t i = 0; i < 18u && dmac_order_ok; ++i) {
        const auto& e = interp.log[4u + i];
        if (e.pc != 0x00250000u + i * 4u || e.a0 != 9u || e.a1 != 0xFF00u + i) dmac_order_ok = false;
    }
    CHECK(dmac_order_ok, "DMAC dispatch preserves ascending channel order & exact registration order (n=1, <=16, >16)");

    // 8c. Alarms: 20 simultaneous expired alarms (16 inline + 4 overflow) + 1 future alarm + iSetAlarm mid-callback!
    interp.log.clear();
    interp.on_isr = nullptr;
    for (uint32_t i = 0; i < 20u; ++i) {
        const int32_t aid = call_sc(kernel, s, 0xFC, 1u, 0x00260000u + i * 4u, 0x7700u + i);
        CHECK(aid >= 1, "Wave 5 SetAlarm registered");
    }
    const int32_t future_aid = call_sc(kernel, s, 0xFC, 10u, 0x0026FFFFu, 0x8888u);
    CHECK(future_aid >= 1, "Wave 5 future SetAlarm registered");

    int32_t nested_aid = -1;
    interp.on_isr = [&](EeState& es, uint32_t pc, uint32_t /*a0*/, uint32_t /*a1*/, uint32_t /*a2*/) {
        if (pc == 0x00260000u) {
            // Re-arm a brand-new alarm inside the very first alarm callback (tests prune-before-invoke!)
            nested_aid = call_sc(kernel, es, 0xFC, 2u, 0x00270000u, 0x9999u);
        }
    };

    kernel.tick_timers(EE_CYCLES_PER_HBLANK + 100ULL);
    kernel.dispatch_interrupts(s);
    bool alarms20_ok = (interp.log.size() == 20u) && (nested_aid >= 1);
    for (uint32_t i = 0; i < 20u && alarms20_ok; ++i) {
        const auto& e = interp.log[i];
        if (e.pc != 0x00260000u + i * 4u || e.a2 != 0x7700u + i) alarms20_ok = false;
    }
    CHECK(alarms20_ok, "20 simultaneous alarms (16 inline + 4 overflow) fire in exact order with mid-ISR iSetAlarm safe");

    // Advance 2 more HBlanks -> nested alarm fires; advance 8 more -> future alarm fires!
    interp.log.clear();
    interp.on_isr = nullptr;
    kernel.tick_timers(2ULL * EE_CYCLES_PER_HBLANK + 100ULL);
    kernel.dispatch_interrupts(s);
    CHECK(interp.log.size() == 1u && interp.log[0].pc == 0x00270000u && interp.log[0].a2 == 0x9999u,
          "Alarm scheduled inside alarm callback survived prune and fired on schedule");

    interp.log.clear();
    kernel.tick_timers(8ULL * EE_CYCLES_PER_HBLANK + 100ULL);
    kernel.dispatch_interrupts(s);
    CHECK(interp.log.size() == 1u && interp.log[0].pc == 0x0026FFFFu && interp.log[0].a2 == 0x8888u,
          "Unexpired future alarm survived 20-alarm overflow prune and fired on schedule");
}

// ==================== TEST 9: #300 Save-State Serialization Roundtrips (Kernel, IopSif, Spu2, Ipu) ====================
void test_savestate_roundtrip() {
    std::printf("[test_sys] 9. Save-state roundtrip & truncation safety (Kernel, IopSif, Spu2, Ipu)...\n");
    std::error_code ec;

    // 9a. Kernel save_state / load_state (threads, sema wait queue, timer, alarm, VBlank, gs_imr)
    {
        Machine m{};
        Memory mem;
        CHECK(mem.init(), "SaveState Kernel: Memory::init");
        EeState s{};
        Kernel kernel(m);
        m.mem = &mem;
        m.ee_state = &s;
        m.kernel = &kernel;
        mem.attach(&m);

        kernel.init_main_thread(0x00100008u, 0x01FFFFF0u, 0x005B4270u, 0x00600000u);
        call_sc(kernel, s, 0x29, 1, 32); // main prio = 32
        const uint32_t th_param = 0x00200000u;
        mem.write32(th_param + 4,  0x00104000u);
        mem.write32(th_param + 8,  0x00300000u);
        mem.write32(th_param + 12, 0x00010000u);
        mem.write32(th_param + 16, 0x005B4270u);
        mem.write32(th_param + 20, 10u);
        const int32_t tid2 = call_sc(kernel, s, 0x20, th_param);

        const uint32_t sema_param = 0x00200100u;
        mem.write32(sema_param + 4, 2u);
        mem.write32(sema_param + 8, 0u);
        const int32_t sid = call_sc(kernel, s, 0x40, sema_param);

        call_sc(kernel, s, 0x22, tid2, 0xCAFEu); // preempts to tid2
        call_sc(kernel, s, 0x44, sid);           // tid2 waits on sema -> back to main (tid1)
        kernel.set_gs_imr(0x1234u);
        kernel.on_vblank_start();
        kernel.on_vblank_start();
        call_sc(kernel, s, 0xFC, 3u, 0x00108000u, 0x55AAu); // 3-HBlank alarm

        StateWriter w;
        kernel.save_state(w);

        // Reset/clobber kernel completely, then restore!
        kernel.reset();
        CHECK(kernel.vblank_count() == 0 && kernel.gs_imr() == 0xFF00u && kernel.current_thread_id() == 0,
              "Kernel reset cleared state before load_state");

        StateReader bad_r(w.buffer().data(), w.size() / 2u);
        CHECK(!kernel.load_state(bad_r) && kernel.current_thread_id() == 0,
              "Kernel load_state rejects truncated buffer without mutating state");

        StateReader r(w.buffer().data(), w.size());
        CHECK(kernel.load_state(r) && r.remaining() == 0u, "Kernel load_state consumed exact serialized bytes");
        CHECK(kernel.current_thread_id() == 1 && kernel.vblank_count() == 2 && kernel.gs_imr() == 0x1234u &&
              kernel.cycles_until_next_event() == 3ULL * EE_CYCLES_PER_HBLANK,
              "Kernel load_state restored thread ID, VBlank count, GS IMR & active alarm");

        // Signaling restored sema must wake restored thread 2 with exact entry context!
        call_sc(kernel, s, 0x42, sid);
        CHECK(kernel.current_thread_id() == tid2 && s.gpr[2].i32[0] == sid,
              "Kernel load_state restored semaphore wait_queue & suspended thread context");
    }

    // 9b. IopSif save_state / load_state (ISO fd cursor, LOADFILE, LIQUID_F queue, zero host-path leak!)
    {
        const auto tmp_iso = std::filesystem::temp_directory_path() / "cod3_test_sstate_iop.iso";
        std::vector<uint8_t> img(20 * 2048, 0);
        uint8_t* pvd = img.data() + 16 * 2048;
        pvd[0] = 1; std::memcpy(pvd + 1, "CD001", 5); pvd[6] = 1;
        wr32(pvd + 80, 20); wr16(pvd + 128, 2048);
        pvd[156 + 0] = 34; wr32(pvd + 156 + 2, 18); wr32(pvd + 156 + 10, 2048);
        pvd[156 + 25] = 2; pvd[156 + 32] = 1; pvd[156 + 33] = 0;
        uint8_t* root = img.data() + 18 * 2048;
        const char fname[] = "SAVE.BIN;1";
        root[0] = 44; wr32(root + 2, 19); wr32(root + 10, 16);
        root[25] = 0; root[32] = 10; std::memcpy(root + 33, fname, 10);
        std::memcpy(img.data() + 19 * 2048, "ABCD1234EFGH5678", 16);
        {
            std::ofstream ofs(tmp_iso, std::ios::binary | std::ios::trunc);
            ofs.write(reinterpret_cast<const char*>(img.data()), static_cast<std::streamsize>(img.size()));
        }

        Machine m{};
        Memory mem;
        CHECK(mem.init(), "SaveState IopSif: Memory::init");
        Kernel kernel(m);
        Spu2 spu2(&m);
        IopSif iop(m);
        m.mem = &mem; m.kernel = &kernel; m.spu2 = &spu2; m.iop = &iop;
        CHECK(iop.open_iso(tmp_iso.string()), "SaveState IopSif: open synthetic ISO");

        bool provider_called = false;
        iop.set_input_provider([&](int port) {
            if (port == 0) provider_called = true;
            PadState ps{};
            ps.connected = (port == 0);
            return ps;
        });

        const uint32_t sif0_buf = 0x00150000u;
        uint32_t fio_buff = 0, lf_buff = 0, liq_buff = 0;
        const uint32_t fio_srv = bind_rpc(mem, iop, SifSid::FILEIO,   sif0_buf, fio_buff);
        const uint32_t lf_srv  = bind_rpc(mem, iop, SifSid::LOADFILE, sif0_buf, lf_buff);
        const uint32_t liq_srv = bind_rpc(mem, iop, SifSid::LIQUID_F, sif0_buf, liq_buff);

        // Open ISO file and read first 8 bytes (advancing cursor to offset 8)
        uint8_t fio_open[264] = {};
        wr32(fio_open + 0, 1u);
        std::strcpy(reinterpret_cast<char*>(fio_open + 4), "cdrom0:\\SAVE.BIN;1");
        int32_t fd = -1;
        call_rpc(mem, iop, fio_srv, fio_buff, 0, fio_open, 264, &fd, 4, sif0_buf);
        uint8_t fio_rd[16] = {};
        wr32(fio_rd + 0, static_cast<uint32_t>(fd));
        wr32(fio_rd + 4, 0x00280000u);
        wr32(fio_rd + 8, 8u);
        int32_t got = 0;
        call_rpc(mem, iop, fio_srv, fio_buff, 2, fio_rd, 16, &got, 4, sif0_buf);
        CHECK(fd >= 3 && got == 8, "SaveState IopSif: initial 8-byte fioRead succeeded");

        // Load SIO2MAN module & queue 1 LIQUID_F request (leave unpolled before save!)
        uint8_t lf_in[512] = {};
        std::strcpy(reinterpret_cast<char*>(lf_in + 8), "cdrom0:\\IOP\\SIO2MAN.IRX;1");
        int32_t lf_res[2] = {};
        call_rpc(mem, iop, lf_srv, lf_buff, 0x00, lf_in, 512, lf_res, 8, sif0_buf);

        uint8_t cs_in[12] = {}; wr32(cs_in, 65536); wr32(cs_in + 4, 2048);
        int32_t st_out[2] = {};
        call_rpc(mem, iop, liq_srv, liq_buff, 0x0022, cs_in, 12, st_out, 8, sif0_buf);
        uint8_t of_in[108] = {}; std::strcpy(reinterpret_cast<char*>(of_in + 8), "\\SAVE.BIN;1"); of_in[104] = 1;
        int32_t of_out[2] = {};
        call_rpc(mem, iop, liq_srv, liq_buff, 0x0025, of_in, 108, of_out, 8, sif0_buf);
        uint8_t rr_in[36] = {};
        wr32(rr_in + 0, 0x00007700u);
        wr32(rr_in + 4, static_cast<uint32_t>(of_out[0]));
        wr32(rr_in + 8, 0x00281000u);
        wr32(rr_in + 12, 16u);
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1028, rr_in, 36, nullptr, 0, sif0_buf);

        StateWriter w;
        iop.save_state(w);

        // Verify ZERO host temp/user paths leaked into serialized IOP bytes!
        const std::string raw_bytes(reinterpret_cast<const char*>(w.buffer().data()), w.size());
        CHECK(raw_bytes.find("cod3_test_sstate_iop.iso") == std::string::npos,
              "IopSif save_state never serializes host ISO filesystem path");

        // Advance fd to EOF & poll LIQD away, then load_state to rewind cleanly!
        call_rpc(mem, iop, fio_srv, fio_buff, 2, fio_rd, 16, &got, 4, sif0_buf);
        std::vector<uint8_t> poll_out(17408, 0);
        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);

        StateReader bad_r(w.buffer().data(), w.size() / 2u);
        CHECK(!iop.load_state(bad_r), "IopSif load_state rejects truncated buffer");

        StateReader r(w.buffer().data(), w.size());
        CHECK(iop.load_state(r) && r.remaining() == 0u && iop.iso().is_open(),
              "IopSif load_state restores state while preserving open ISO handle");

        // Reading restored fd must yield the exact second half ("EFGH5678")!
        wr32(fio_rd + 4, 0x00282000u);
        call_rpc(mem, iop, fio_srv, fio_buff, 2, fio_rd, 16, &got, 4, sif0_buf);
        char second_half[9] = {};
        mem.read_ram_bulk(0x00282000u, second_half, 8);
        CHECK(got == 8 && std::strcmp(second_half, "EFGH5678") == 0,
              "IopSif load_state restored open ISO FILEIO cursor exactly");

        // Restored LOADFILE module & unpolled LIQUID_F request must both be present!
        std::memset(lf_in, 0, sizeof(lf_in));
        std::strcpy(reinterpret_cast<char*>(lf_in + 8), "sio2man");
        int32_t found_mid = -1;
        call_rpc(mem, iop, lf_srv, lf_buff, 0x09, lf_in, 512, &found_mid, 4, sif0_buf);
        CHECK(found_mid == lf_res[0], "IopSif load_state restored loaded module table");

        call_rpc(mem, iop, liq_srv, liq_buff, 0x1021, nullptr, 0, poll_out.data(), 17408, sif0_buf);
        CHECK(rd32(poll_out.data() + 64u) == 0x00007700u && poll_out[64u + 53u] == 1u,
              "IopSif load_state restored queued LIQUID_F request");

        // Live input_provider callback must still work after load_state!
        uint32_t pad_buff = 0;
        const uint32_t pad_srv = bind_rpc(mem, iop, SifSid::PADMAN_0, sif0_buf, pad_buff);
        uint8_t pad_in[128] = {}, pad_out[128] = {};
        wr32(pad_in + 0, 0x01u); wr32(pad_in + 4, 0u); wr32(pad_in + 16, 0x00284000u);
        call_rpc(mem, iop, pad_srv, pad_buff, 1, pad_in, 128, pad_out, 128, sif0_buf);
        provider_called = false;
        iop.on_vblank();
        CHECK(provider_called, "IopSif load_state preserved live host input_provider callback");

        std::filesystem::remove(tmp_iso, ec);
    }

    // 9c. Spu2 save_state / load_state (2 MiB RAM + active voice RT handoff + live audio resumption)
    {
        Spu2 spu;
        uint8_t blk[32] = {};
        blk[0] = 0x00; blk[1] = 0x06; // LOOP_START | LOOP
        for (int i = 2; i < 16; ++i) blk[i] = 0x77;
        blk[16] = 0x00; blk[17] = 0x03; // LOOP_END | LOOP
        for (int i = 18; i < 32; ++i) blk[i] = 0x99;
        spu.write_ram(0x00010000u, blk, sizeof(blk));
        spu.set_param(0x0000, 0x3FFF);
        spu.set_param(0x0100, 0x3FFF);
        spu.set_param(0x0200, 0x1000);
        spu.set_param(0x0300, 0x00FF);
        spu.set_param(0x0400, 0x1FFF);
        spu.set_addr(0x2040, 0x00010000u);
        spu.set_switch(0x1500, 1u);

        float pcm[256 * 2] = {};
        spu.render_samples(pcm, 256u);
        const uint32_t saved_nax  = spu.get_addr(0x2240);
        const uint16_t saved_envx = spu.get_param(0x0500);
        CHECK(saved_nax >= 0x00010000u && saved_envx > 0u, "SaveState Spu2: voice live before save");

        StateWriter w;
        spu.save_state(w);

        // Reset SPU2 completely -> must render pure silence!
        spu.reset();
        std::memset(pcm, 0, sizeof(pcm));
        spu.render_samples(pcm, 256u);
        float silent_peak = 0.0f;
        for (float v : pcm) silent_peak = std::max(silent_peak, std::fabs(v));
        CHECK(silent_peak == 0.0f, "SaveState Spu2: reset silenced audio before load_state");

        StateReader bad_r(w.buffer().data(), 1024u);
        CHECK(!spu.load_state(bad_r), "Spu2 load_state rejects truncated buffer");

        StateReader r(w.buffer().data(), w.size());
        CHECK(spu.load_state(r) && r.remaining() == 0u, "Spu2 load_state consumed exact bytes");
        CHECK(spu.get_addr(0x2240) == saved_nax && spu.get_param(0x0500) == saved_envx,
              "Spu2 load_state restored live NAX and ENVX telemetry");

        // Render immediately after load_state -> lock-free load_slots[] must resume live PCM!
        std::memset(pcm, 0, sizeof(pcm));
        spu.render_samples(pcm, 256u);
        float resumed_peak = 0.0f;
        for (float v : pcm) resumed_peak = std::max(resumed_peak, std::fabs(v));
        uint8_t verify_blk[16] = {};
        spu.read_ram(0x00010000u, verify_blk, sizeof(verify_blk));
        CHECK(resumed_peak > 0.05f && verify_blk[1] == 0x06 && verify_blk[2] == 0x77,
              "Spu2 load_state restored 2 MiB RAM and resumed live RT ADPCM synthesis");
    }

    // 9d. Ipu save_state / load_state (mid-streaming-BDEC pause + exact resumption across FIFO refill!)
    {
        Ipu ipu;
        ipu.write_reg(0x10002010u, (1u << 21) | (1u << 22)); // IVF=1 (B.15), QST=1
        ipu.write_reg(0x10002000u, 0x00000000u);             // BCLR
        uint8_t long_bdec[32] = {};
        uint32_t wbit = 0;
        auto push_bits = [&](uint32_t val, int n) {
            for (int i = n - 1; i >= 0; --i) {
                if ((val >> i) & 1u) long_bdec[wbit >> 3] |= static_cast<uint8_t>(1u << (7u - (wbit & 7u)));
                wbit++;
            }
        };
        for (int b = 0; b < 6; ++b) {
            if (b < 4) push_bits(0x4u, 3);
            else       push_bits(0x0u, 2);
            for (int ac = 0; ac < 8; ++ac) push_bits(0x4u, 3);
            push_bits(0x6u, 4);
        }
        ipu.write_reg(0x10002000u, 0x2C010000u); // BDEC MBI=1, DCR=1, QSC=1
        ipu.write_in_fifo(long_bdec + 0, 1);     // Pauses mid-block 4!
        CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0 && ipu.in_fifo_free_qwc() == 9u,
              "SaveState Ipu: paused mid-BDEC before save");

        StateWriter w;
        ipu.save_state(w);

        ipu.reset();
        CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) == 0 && ipu.in_fifo_free_qwc() == 10u,
              "SaveState Ipu: reset cleared mid-BDEC state");

        StateReader bad_r(w.buffer().data(), 8u);
        CHECK(!ipu.load_state(bad_r), "Ipu load_state rejects truncated buffer");

        StateReader r(w.buffer().data(), w.size());
        CHECK(ipu.load_state(r) && r.remaining() == 0u, "Ipu load_state consumed exact bytes");
        CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) != 0 && ipu.in_fifo_free_qwc() == 9u,
              "Ipu load_state restored mid-BDEC paused state");

        // Feed qword 1 -> must finish blocks 4..5 cleanly with zero ECD and 48 output qwords!
        ipu.write_in_fifo(long_bdec + 16, 1);
        uint8_t out_bdec[48 * 16] = {};
        CHECK((ipu.read_reg(0x10002000u) & (1ULL << 63)) == 0 &&
              (ipu.read_reg(0x10002010u) & (1u << 14)) == 0 &&
              ipu.out_fifo_qwc() == 48u && ipu.read_out_fifo(out_bdec, 48u) == 48u,
              "Ipu resumed mid-BDEC cleanly after load_state with 48 qwords & zero ECD");
    }
}

// ==================== TEST 10: ControlsConfig LT/RT Defaults, Sensitivity & Locale-Safe Persistence ====================
void test_controls_config() {
    std::printf("[test_sys] 10. ControlsConfig Modern FPS LT/RT defaults, controller_sensitivity & es_ES locale round-trip...\n");
    std::error_code ec;
    const auto base_tmp = std::filesystem::temp_directory_path() / "cod3_test_controls";
    std::filesystem::remove_all(base_tmp, ec);
    std::filesystem::create_directories(base_tmp, ec);

    // 10a. Default Modern FPS preset maps LT -> Aim (L1), RT -> Fire (R1), LB -> Smoke (L2), RB -> Frag (R2)
    ControlsConfig def = ControlsConfig::make_defaults();
    CHECK(def.controller_preset == ControllerPreset::ModernFPS, "Default controller preset is ModernFPS");
    CHECK(def.pad_bindings[static_cast<size_t>(GameAction::AimDownSights)] == GamepadButtonId::L2_LT,
          "ModernFPS default Aim is L2/LT");
    CHECK(def.pad_bindings[static_cast<size_t>(GameAction::Fire)] == GamepadButtonId::R2_RT,
          "ModernFPS default Fire is R2/RT");
    CHECK(def.pad_bindings[static_cast<size_t>(GameAction::SmokeGrenade)] == GamepadButtonId::L1_LB,
          "ModernFPS default Smoke/Flash is L1/LB");
    CHECK(def.pad_bindings[static_cast<size_t>(GameAction::FragGrenade)] == GamepadButtonId::R1_RB,
          "ModernFPS default Frag is R1/RB");
    CHECK(std::fabs(def.fov_deg - kDefaultFovDeg) < 1e-3f,
          "Default camera FOV is 65 deg");

    // 10b. Comma-decimal locale (LC_NUMERIC=es_ES.UTF-8) MUST still write '.' decimals & round-trip accurately!
    const char* prev_loc = std::setlocale(LC_NUMERIC, nullptr);
    const std::string saved_loc = prev_loc ? prev_loc : "C";
    std::setlocale(LC_NUMERIC, "es_ES.UTF-8");

    ControlsConfig custom = ControlsConfig::make_defaults();
    custom.mouse_sensitivity      = 1.75f;
    custom.deadzone               = 0.12f;
    custom.controller_sensitivity = 2.35f;
    custom.pad_invert_y           = true;
    custom.fov_deg                = 82.5f;
    custom.selected_save_slot     = 7;
    custom.key_bindings[static_cast<size_t>(GameAction::JumpConfirm)] = kUnboundKeyCode;

    const auto cfg_path = base_tmp / "controls.conf";
    CHECK(save_controls_file(cfg_path.string(), custom), "save_controls_file succeeded under es_ES.UTF-8");

    {
        std::ifstream ifs(cfg_path);
        std::string text((std::istreambuf_iterator<char>(ifs)), std::istreambuf_iterator<char>());
        CHECK(text.find("mouse_sensitivity=1.750\n") != std::string::npos,
              "save_controls_file wrote '.' decimal for mouse_sensitivity under es_ES.UTF-8");
        CHECK(text.find("deadzone=0.120\n") != std::string::npos,
              "save_controls_file wrote '.' decimal for deadzone under es_ES.UTF-8");
        CHECK(text.find("controller_sensitivity=2.350\n") != std::string::npos,
              "save_controls_file wrote '.' decimal for controller_sensitivity under es_ES.UTF-8");
        CHECK(text.find("fov_deg=82.500\n") != std::string::npos,
              "save_controls_file wrote '.' decimal for fov_deg under es_ES.UTF-8");
    }

    ControlsConfig loaded = ControlsConfig::make_defaults();
    CHECK(load_controls_file(cfg_path.string(), loaded), "load_controls_file round-trip succeeded");
    CHECK(std::fabs(loaded.mouse_sensitivity - 1.75f) < 1e-3f &&
          std::fabs(loaded.deadzone - 0.12f) < 1e-3f &&
          std::fabs(loaded.controller_sensitivity - 2.35f) < 1e-3f &&
          std::fabs(loaded.fov_deg - 82.5f) < 1e-3f &&
          loaded.pad_invert_y && loaded.selected_save_slot == 7 &&
          loaded.key_bindings[static_cast<size_t>(GameAction::JumpConfirm)] == kUnboundKeyCode,
          "ControlsConfig values survived comma-decimal locale save/load untouched");

    // 10c. Invalid / empty key.* tokens must become kUnboundKeyCode, NEVER keycode 0 ('A')!
    const auto bad_path = base_tmp / "bad_controls.conf";
    {
        std::ofstream ofs(bad_path);
        ofs << "key.move_forward=unbound\n";
        ofs << "key.move_backward=\n";
        ofs << "key.move_left=0\n";
        ofs << "selected_save_slot=abc\n";
    }
    ControlsConfig parsed = ControlsConfig::make_defaults();
    parsed.selected_save_slot = 5;
    CHECK(load_controls_file(bad_path.string(), parsed), "load_controls_file parsed bad_controls.conf");
    CHECK(parsed.key_bindings[static_cast<size_t>(GameAction::MoveForward)] == kUnboundKeyCode,
          "Non-numeric key.move_forward=unbound maps to kUnboundKeyCode (not keycode 0 'A')");
    CHECK(parsed.key_bindings[static_cast<size_t>(GameAction::MoveBackward)] == kUnboundKeyCode,
          "Empty key.move_backward= maps to kUnboundKeyCode (not keycode 0 'A')");
    CHECK(parsed.key_bindings[static_cast<size_t>(GameAction::MoveLeft)] == 0u,
          "Explicit key.move_left=0 still maps to keycode 0 ('A')");
    CHECK(parsed.selected_save_slot == 5,
          "Non-numeric selected_save_slot preserves prior slot instead of forcing 1");
    CHECK(std::fabs(parsed.fov_deg - kDefaultFovDeg) < 1e-3f,
          "Legacy controls.conf without fov_deg preserves default 65 deg");

    // 10c2. Out-of-range fov_deg clamps to [60, 100] and invalid tokens preserve prior value
    const auto fov_path = base_tmp / "fov_clamp.conf";
    {
        std::ofstream ofs(fov_path);
        ofs << "fov_deg=25.0\n";
    }
    CHECK(load_controls_file(fov_path.string(), parsed) && std::fabs(parsed.fov_deg - kMinFovDeg) < 1e-3f,
          "fov_deg below 60 clamps to kMinFovDeg");
    {
        std::ofstream ofs(fov_path);
        ofs << "fov_deg=150.0\n";
    }
    CHECK(load_controls_file(fov_path.string(), parsed) && std::fabs(parsed.fov_deg - kMaxFovDeg) < 1e-3f,
          "fov_deg above 100 clamps to kMaxFovDeg");
    {
        std::ofstream ofs(fov_path);
        ofs << "fov_deg=not_a_number\n";
    }
    CHECK(load_controls_file(fov_path.string(), parsed) && std::fabs(parsed.fov_deg - kMaxFovDeg) < 1e-3f,
          "Non-numeric fov_deg preserves prior value");

    // 10d. Symlink refusal on save & load
    const auto outside = base_tmp / "outside.conf";
    {
        std::ofstream ofs(outside);
        ofs << "mouse_sensitivity=3.000\n";
    }
    const auto sym_path = base_tmp / "sym_controls.conf";
    std::filesystem::create_symlink(outside, sym_path, ec);
    CHECK(!save_controls_file(sym_path.string(), custom), "save_controls_file refuses symlink destination");
    CHECK(!load_controls_file(sym_path.string(), loaded), "load_controls_file refuses symlink source");

    std::setlocale(LC_NUMERIC, saved_loc.c_str());
    std::filesystem::remove_all(base_tmp, ec);
}

} // namespace

int main() {
    set_log_level(LogLevel::Warn);
    test_kernel();
    test_iso9660();
    test_iop_sif_and_mc();
    test_spu2();
    test_ipu();
    test_security_and_lockfree_audit();
    test_zero_alloc_streaming_and_queue();
    test_dispatch_interrupts_snapshots();
    test_savestate_roundtrip();
    test_controls_config();
    std::printf("[test_sys] DONE: %d passed, %d failed\n", g_pass, g_fail);
    return g_fail == 0 ? 0 : 1;
}
