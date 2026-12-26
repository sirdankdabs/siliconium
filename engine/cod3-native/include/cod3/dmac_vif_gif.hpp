#pragma once

#include "cod3/types.hpp"

#include <cstddef>
#include <cstdint>

namespace cod3 {

class StateWriter;
class StateReader;

// ============================================================================
// PS2 EE Bus Subsystems: DMAC (10 Channels), VIF0/VIF1, GIF (PATH1/2/3)
// ============================================================================

enum class DmaChannelId : uint8_t {
    VIF0     = 0,
    VIF1     = 1,
    GIF      = 2,
    FROM_IPU = 3,
    TO_IPU   = 4,
    SIF0     = 5,
    SIF1     = 6,
    SIF2     = 7,
    FROM_SPR = 8,
    TO_SPR   = 9,
    COUNT    = 10,
};

struct DmaChannel {
    uint32_t chcr = 0; // +0x00 Channel Control (DIR, MOD, ASP, TTE, TIE, STR, TAG)
    uint32_t madr = 0; // +0x10 Memory Address (bit 31 = SPR)
    uint32_t qwc  = 0; // +0x20 Quadword Count
    uint32_t tadr = 0; // +0x30 Tag Address (bit 31 = SPR)
    uint32_t asr0 = 0; // +0x40 Address Stack 0
    uint32_t asr1 = 0; // +0x50 Address Stack 1
    uint32_t sadr = 0; // +0x80 Scratchpad Address (fromSPR / toSPR)
};

class Dmac {
public:
    explicit Dmac(Machine& m);
    virtual ~Dmac() = default;

    virtual void     reset();
    virtual uint32_t read_reg(uint32_t addr);
    virtual void     write_reg(uint32_t addr, uint32_t val);
    virtual void     run_channel(DmaChannelId ch);
    virtual void     poll_stall();

    // Asynchronous readiness kicks from IOP/SIF and IPU
    virtual void kick_sif0();
    virtual void kick_from_ipu();
    virtual void kick_to_ipu();

    bool has_irq() const noexcept;
    bool is_channel_active(DmaChannelId ch) const noexcept;
    bool has_active_channel() const noexcept;

    const DmaChannel& channel(DmaChannelId ch) const noexcept {
        return ch_[static_cast<size_t>(ch)];
    }
    uint32_t ctrl() const noexcept { return d_ctrl_; }
    uint32_t stat() const noexcept { return d_stat_; }
    uint32_t pcr()  const noexcept { return d_pcr_; }
    uint32_t stadr() const noexcept { return d_stadr_; }

    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    Machine&   machine_;
    DmaChannel ch_[static_cast<size_t>(DmaChannelId::COUNT)] = {};
    uint32_t   d_ctrl_    = 0;
    uint32_t   d_stat_    = 0;
    uint32_t   d_pcr_     = 0;
    uint32_t   d_sqwc_    = 0;
    uint32_t   d_rbsr_    = 0;
    uint32_t   d_rbor_    = 0;
    uint32_t   d_stadr_   = 0;
    uint32_t   d_enable_  = 0; // bit 16 = CPND (DMA disable when 1)
    bool       to_ipu_chain_end_ = false;
    bool       in_to_ipu_        = false;
};

// ============================================================================
// VIF0 / VIF1 Command Processor & UNPACK Engine
// ============================================================================

struct VifState {
    int      id       = 0; // 0 = VIF0, 1 = VIF1
    uint32_t stat     = 0;
    uint32_t fbrst    = 0;
    uint32_t err      = 0;
    uint32_t mark     = 0;
    uint32_t cycle    = 0; // CL = cycle & 0xFF, WL = (cycle >> 8) & 0xFF
    uint32_t mode     = 0; // 0 = normal, 1 = offset, 2 = difference
    uint32_t num      = 0;
    uint32_t mask     = 0;
    uint32_t code     = 0;
    uint32_t itops    = 0;
    uint32_t base     = 0; // VIF1 double buffering
    uint32_t ofst     = 0; // VIF1 double buffering
    uint32_t tops     = 0; // VIF1 current unpack buffer top
    uint32_t itop     = 0; // Latched ITOP for VU XITOP
    uint32_t top      = 0; // Latched TOP for VU XTOP
    uint32_t row[4]   = {};
    uint32_t col[4]   = {};
    bool     dbf      = false; // VIF1 double buffer flag
    bool     mskpath3 = false;

    // Multi-word command streaming state (handles split DMA chains / TTE seamlessly)
    uint8_t  active_cmd      = 0;
    uint32_t words_remaining = 0;
    uint32_t cmd_words_done  = 0;

    // MPG streaming state
    uint32_t mpg_addr        = 0; // byte address in VU micro_mem
    uint32_t mpg_half_word   = 0;
    bool     mpg_has_lo      = false;

    // DIRECT / DIRECTHL streaming buffer (4 words = 1 qword)
    uint32_t direct_qword[4] = {};
    uint32_t direct_word_idx = 0;

    // UNPACK streaming state
    uint32_t unpack_cmd      = 0;
    uint32_t unpack_imm      = 0;
    uint32_t unpack_addr_qw  = 0; // destination qword address in VU data_mem
    uint32_t unpack_count    = 0; // total output qwords requested (num==0 -> 256)
    uint32_t unpack_done     = 0; // output qwords written so far
    uint32_t unpack_cycle_pos= 0; // current position within cycle (CL/WL)
    uint32_t unpack_byte_pos = 0;
    uint8_t  unpack_buf[16]  = {};
    uint32_t unpack_buf_len  = 0;
    uint32_t unpack_prev[4]  = {}; // running accumulator for STMOD=2 (difference mode)
};

class Vif {
public:
    Vif(int id, Machine& m);
    virtual ~Vif() = default;

    virtual void     reset();
    virtual uint32_t read_reg(uint32_t addr);
    virtual void     write_reg(uint32_t addr, uint32_t val);

    // Streams 32-bit words into VIF command/UNPACK/MPG/DIRECT engine (supports split transfers)
    virtual void write_fifo(const uint32_t* words, size_t word_count);
    virtual void write_fifo128(const QWord& q);

    // Ensures any active VU microprogram finishes cleanly (FLUSHE / FLUSH / FLUSHA)
    virtual void flush_vu();

    const VifState& state() const noexcept { return st_; }
    bool mskpath3() const noexcept { return st_.mskpath3; }

    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    void process_word(uint32_t w);
    void begin_command(uint32_t vifcode);
    void begin_unpack(uint32_t vifcode);
    void feed_unpack_word(uint32_t w);
    void write_unpack_qword(const uint32_t raw_xyzw[4], bool masked);
    void execute_mscal(uint32_t byte_pc, bool is_mscnt);

    Machine& machine_;
    VifState st_{};
};

// ============================================================================
// GIF: Graphics Interface (PATH1 VU1 XGKICK, PATH2 VIF1 DIRECT, PATH3 DMAC)
// ============================================================================

enum class GifPath : uint8_t {
    PATH1 = 1,
    PATH2 = 2,
    PATH3 = 3,
};

struct GifTagState {
    uint16_t nloop          = 0;
    bool     eop            = false;
    bool     pre            = false;
    uint16_t prim           = 0;
    uint8_t  flg            = 0; // 0=PACKED, 1=REGLIST, 2=IMAGE, 3=IMAGE(disable)
    uint8_t  nreg           = 0; // 1..16 (encoded 0 -> 16)
    uint64_t regs           = 0; // 16 x 4-bit register descriptors
    uint16_t loop_remaining = 0;
    uint8_t  reg_idx        = 0;
    bool     active         = false;
    bool     reglist_odd    = false;
    uint32_t stq_q          = 0x3F800000u; // Latched Q from ST register (0x02) for RGBAQ (0x01)
};

class Gif {
public:
    explicit Gif(Machine& m);
    virtual ~Gif() = default;

    virtual void     reset();
    virtual uint32_t read_reg(uint32_t addr);
    virtual void     write_reg(uint32_t addr, uint32_t val);

    // PATH1: VU1 XGKICK (reads GIF packets from VU1 data_mem wrapping at 16 KiB until EOP)
    virtual void kick_path1(const uint8_t* vu1_data, uint32_t start_qword);

    // PATH2: VIF1 DIRECT / DIRECTHL
    virtual void write_path2(const uint8_t* qwords, size_t qwc);

    // PATH3: DMAC GIF channel or EE direct FIFO writes (0x10006000)
    virtual void write_path3(const uint8_t* qwords, size_t qwc);
    virtual void write_fifo128(const QWord& q);

    virtual void set_path3_mask(bool masked);

    uint64_t total_qwords() const noexcept { return total_qwords_; }
    uint64_t total_tags()   const noexcept { return total_tags_; }
    bool     path3_masked() const noexcept { return path3_masked_; }

    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    void feed_qword(GifPath path, GifTagState& tag, const uint64_t lo, const uint64_t hi);
    void dispatch_packed(GifTagState& tag, uint8_t reg_desc, uint64_t lo, uint64_t hi);
    void dispatch_reglist(uint8_t reg_desc, uint64_t val);

    Machine&    machine_;
    GifTagState path_tag_[3]  = {}; // 0=PATH1, 1=PATH2, 2=PATH3
    uint32_t    ctrl_         = 0;
    uint32_t    mode_         = 0;
    uint32_t    stat_         = 0;
    bool        path3_masked_ = false;
    uint64_t    total_qwords_ = 0;
    uint64_t    total_tags_   = 0;
};

} // namespace cod3
