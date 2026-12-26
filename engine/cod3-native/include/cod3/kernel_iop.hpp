#pragma once

#include "cod3/ee_cpu.hpp"
#include "cod3/platform.hpp"
#include "cod3/types.hpp"

#include <cstddef>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace cod3 {

class StateWriter;
class StateReader;

// ============================================================================
// PS2 EE Kernel HLE, ISO9660 Reader, IOP/SIF RPC HLE, SPU2 Audio, IPU Video
// ============================================================================

namespace IntcCause {
    inline constexpr uint32_t GS           = 0;
    inline constexpr uint32_t SBUS         = 1;
    inline constexpr uint32_t VBLANK_START = 2;
    inline constexpr uint32_t VBLANK_END   = 3;
    inline constexpr uint32_t VIF0         = 4;
    inline constexpr uint32_t VIF1         = 5;
    inline constexpr uint32_t VU0          = 6;
    inline constexpr uint32_t VU1          = 7;
    inline constexpr uint32_t IPU          = 8;
    inline constexpr uint32_t TIM0         = 9;
    inline constexpr uint32_t TIM1         = 10;
    inline constexpr uint32_t TIM2         = 11;
    inline constexpr uint32_t TIM3         = 12;
    inline constexpr uint32_t SFIFO        = 13;
    inline constexpr uint32_t VU0WD        = 14;
} // namespace IntcCause

// Exact SIF RPC Server IDs bound by Call of Duty 3 (USA) SLUS_214.26
namespace SifSid {
    inline constexpr uint32_t FILEIO          = 0x80000001u;
    inline constexpr uint32_t IOPHEAP         = 0x80000003u;
    inline constexpr uint32_t LOADFILE        = 0x80000006u;
    inline constexpr uint32_t PADMAN_0        = 0x80000100u;
    inline constexpr uint32_t PADMAN_1        = 0x80000101u;
    inline constexpr uint32_t PADMAN_EX       = 0x8000010Fu;
    inline constexpr uint32_t MCSERV          = 0x80000400u;
    inline constexpr uint32_t CDVD_INIT       = 0x80000592u;
    inline constexpr uint32_t CDVD_SCMD       = 0x80000593u;
    inline constexpr uint32_t CDVD_NCMD       = 0x80000595u;
    inline constexpr uint32_t CDVD_SEARCHFILE = 0x8000059Au;
    inline constexpr uint32_t CDVD_DISKREADY  = 0x8000059Cu;
    inline constexpr uint32_t SDRDRV          = 0x80000701u;
    inline constexpr uint32_t LIQUID_F        = 0x4C495144u; // "LIQD" Treyarch NFL+NSL IRX
} // namespace SifSid

// ============================================================================
// EE Kernel HLE (Threads, Semaphores, INTC/DMAC Handlers, Alarms, Timers T0-3)
// ============================================================================

class Kernel {
public:
    explicit Kernel(Machine& m);
    virtual ~Kernel();

    Kernel(const Kernel&) = delete;
    Kernel& operator=(const Kernel&) = delete;

    virtual void reset();
    virtual void init_main_thread(uint32_t entry_pc, uint32_t sp, uint32_t gp, uint32_t heap_start);

    // Syscall dispatch (reads syscall number from $v1; supports SetSyscall table at 0x00008000)
    virtual void handle_syscall(EeState& s);
    virtual void handle_syscall_num(EeState& s, int32_t syscall_num);

    // Timers, VBlank, Interrupts & Thread Scheduling
    virtual void tick_timers(uint64_t ee_cycles);
    virtual void on_vblank_start();
    virtual void on_vblank_end();
    virtual void raise_intc(uint32_t cause);
    virtual void raise_dmac(uint32_t channel);
    virtual void dispatch_interrupts(EeState& s);
    virtual bool schedule(EeState& s);

    // EE Timer (0x10000000..0x10001830) & INTC (0x1000F000..0x1000F010) MMIO
    virtual uint32_t read_timer_reg(uint32_t addr);
    virtual void     write_timer_reg(uint32_t addr, uint32_t val);
    virtual uint32_t read_intc_reg(uint32_t addr);
    virtual void     write_intc_reg(uint32_t addr, uint32_t val);

    // Scheduler / telemetry helpers
    virtual bool     all_threads_waiting() const;
    bool             only_current_thread_ready() const;
    virtual uint64_t cycles_until_next_event() const;
    virtual uint64_t vblank_count() const;
    virtual int32_t  current_thread_id() const;
    virtual uint32_t gs_imr() const;
    virtual void     set_gs_imr(uint32_t imr);

    // Deterministic save-state serialization (non-virtual to preserve vtable ABI)
    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    struct Impl;
    Machine&              machine_;
    std::unique_ptr<Impl> impl_;
};

// ============================================================================
// ISO9660 Reader (Read-only pread-backed PS2 DVD/CD Image Reader)
// ============================================================================

struct IsoFileEntry {
    std::string path;   // Normalized uppercase path without leading slash or ;1
    uint32_t    lba     = 0;
    uint32_t    size    = 0;
    bool        is_dir  = false;
};

class Iso9660Reader {
public:
    Iso9660Reader();
    ~Iso9660Reader();

    Iso9660Reader(const Iso9660Reader&) = delete;
    Iso9660Reader& operator=(const Iso9660Reader&) = delete;

    bool     open(const std::string& iso_path);
    void     close();
    bool     is_open() const noexcept;
    uint32_t total_sectors() const noexcept;

    // Accepts PS2 paths like "cdrom0:\SLUS_214.26;1", "\IOP\PADMAN.IRX;1", or "SLUS_214.26"
    bool find_file(const std::string& ps2_path, IsoFileEntry& out) const;
    bool read_sectors(uint32_t lba, uint32_t sector_count, void* dst) const;
    bool read_bytes(uint64_t byte_offset, size_t byte_len, void* dst) const;
    bool read_file(const std::string& ps2_path, std::vector<uint8_t>& out) const;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

// ============================================================================
// IOP / SIF0 / SIF1 RPC HLE (CDVD, FILEIO, LOADFILE, IOPHEAP, PADMAN,
//                            MCSERV/MCMAN, SDRDRV, LIQUID_F "LIQD")
// ============================================================================

class IopSif {
public:
    using InputProviderFn = std::function<PadState(int port)>;

    explicit IopSif(Machine& m);
    virtual ~IopSif();

    IopSif(const IopSif&) = delete;
    IopSif& operator=(const IopSif&) = delete;

    virtual void reset();
    virtual bool open_iso(const std::string& iso_path);
    virtual void set_memcard_dir(const std::string& mc0_dir, const std::string& mc1_dir = "");
    virtual void set_host_dir(const std::string& host_dir);
    virtual void set_input_provider(InputProviderFn fn);

    Iso9660Reader&       iso();
    const Iso9660Reader& iso() const;

    // SBUS / SIF MMIO registers (0x1000F200..0x1000F260)
    virtual uint32_t read_sif_reg(uint32_t addr);
    virtual void     write_sif_reg(uint32_t addr, uint32_t val);

    // Kernel SifSetReg / SifGetReg helpers
    virtual uint32_t sif_get_reg(uint32_t reg_idx) const;
    virtual void     sif_set_reg(uint32_t reg_idx, uint32_t val);

    // Kernel SifSetDma / SifDmaStat
    virtual int32_t sif_set_dma(uint32_t ee_src, uint32_t iop_dst, uint32_t size, uint32_t attr);
    virtual int32_t sif_set_dma_list(uint32_t transfer_list_va, int32_t count);
    virtual int32_t sif_dma_stat(int32_t id);

    // DMAC SIF1 (EE -> IOP) & SIF0 (IOP -> EE) data paths
    virtual void   on_sif1_dma(const uint8_t* data, size_t bytes);
    virtual size_t pull_sif0_dma(uint8_t* dst, size_t max_bytes);
    virtual bool   has_sif0_data() const;

    // Per-cycle / per-VBlank / high-Hz progression (PADMAN buffer refresh, async CDVD/LIQD/MC)
    virtual void tick(uint64_t ee_cycles);
    virtual void on_vblank();
    void refresh_pads();

    // Deterministic save-state serialization (preserves host ISO/MC/input bindings)
    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    struct Impl;
    Machine&              machine_;
    std::unique_ptr<Impl> impl_;
};

// ============================================================================
// PS2 SPU2: 48-Voice ADPCM Synthesizer (Core 0 + Core 1, 2 MiB SPU2 RAM)
// ============================================================================

class Spu2 {
public:
    explicit Spu2(Machine* m = nullptr);
    virtual ~Spu2();

    Spu2(const Spu2&) = delete;
    Spu2& operator=(const Spu2&) = delete;

    virtual void     reset();
    virtual uint16_t read_reg(uint32_t addr);
    virtual void     write_reg(uint32_t addr, uint16_t val);

    // High-level libsd / SDRDRV / LIQUID_F NSL register & DMA API
    virtual void     set_param(uint16_t reg, uint16_t val);
    virtual uint16_t get_param(uint16_t reg) const;
    virtual void     set_switch(uint16_t reg, uint32_t val);
    virtual uint32_t get_switch(uint16_t reg) const;
    virtual void     set_addr(uint16_t reg, uint32_t val);
    virtual uint32_t get_addr(uint16_t reg) const;
    virtual void     set_core_attr(uint16_t entry, uint16_t val);
    virtual int32_t  voice_trans(int16_t ch, uint16_t mode, const uint8_t* iop_buf,
                                 uint32_t spu_addr, uint32_t size);

    // Direct SPU2 RAM access (2 MiB) & PS2 ADPCM block decoder
    virtual void write_ram(uint32_t byte_addr, const void* data, size_t bytes);
    virtual void read_ram(uint32_t byte_addr, void* dst, size_t bytes) const;
    static void  decode_adpcm_block(const uint8_t block[16], int16_t out28[28],
                                    int32_t& s1, int32_t& s2) noexcept;

    // Thread-safe 48 kHz stereo float mixing (called from CoreAudio audio thread or tests)
    virtual size_t   render_samples(float* stereo_out, size_t frames);
    virtual uint64_t total_frames_rendered() const;

    // Deterministic save-state serialization (lock-free CoreAudio RT safe)
    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    struct Impl;
    Machine*              machine_ = nullptr;
    std::unique_ptr<Impl> impl_;
};

// ============================================================================
// PS2 IPU: Image Processing Unit (MPEG-2 Video Decoder for /MOVIES/*.PSV)
// ============================================================================

class Ipu {
public:
    explicit Ipu(Machine* m = nullptr);
    virtual ~Ipu();

    Ipu(const Ipu&) = delete;
    Ipu& operator=(const Ipu&) = delete;

    virtual void     reset();
    virtual uint64_t read_reg(uint32_t addr);
    virtual void     write_reg(uint32_t addr, uint64_t val);

    // DMAC toIPU (ch4) & fromIPU (ch3) quadword FIFO interface
    virtual void   write_in_fifo(const uint8_t* qwords, size_t qwc);
    virtual size_t read_out_fifo(uint8_t* qwords, size_t max_qwc);
    virtual size_t out_fifo_qwc() const;
    virtual size_t in_fifo_free_qwc() const;
    virtual bool   has_irq() const;

    // Deterministic save-state serialization
    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    struct Impl;
    Machine*              machine_ = nullptr;
    std::unique_ptr<Impl> impl_;
};

} // namespace cod3
