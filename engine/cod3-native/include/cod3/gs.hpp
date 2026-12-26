#pragma once

#include "cod3/types.hpp"

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <limits>
#include <memory>
#include <type_traits>
#include <vector>

namespace cod3 {

struct GsExtras;
class StateWriter;
class StateReader;

// Uninitialized POD dynamic buffer eliminating std::vector<GsVertex>::resize zero-fill on every primitive!
template <typename T>
class GsPodBuffer {
    static_assert(std::is_trivially_copyable_v<T>, "GsPodBuffer requires trivially copyable T");
public:
    GsPodBuffer() noexcept = default;
    ~GsPodBuffer() noexcept { std::free(ptr_); }
    GsPodBuffer(const GsPodBuffer&) = delete;
    GsPodBuffer& operator=(const GsPodBuffer&) = delete;

    T*       data() noexcept { return ptr_; }
    const T* data() const noexcept { return ptr_; }
    size_t   size() const noexcept { return size_; }
    bool     empty() const noexcept { return size_ == 0; }
    void     clear() noexcept { size_ = 0; }

    bool reserve(size_t new_cap) noexcept {
        if (new_cap <= cap_) return true;
        size_t grow = std::max(new_cap, cap_ ? (cap_ + (cap_ >> 1)) : size_t(4096u));
        if (grow > (std::numeric_limits<size_t>::max() / sizeof(T))) return false;
        void* p = std::realloc(ptr_, grow * sizeof(T));
        if (!p) return false;
        ptr_ = static_cast<T*>(p);
        cap_ = grow;
        return true;
    }

    bool append(const T* src, size_t count) noexcept {
        const size_t new_size = size_ + count;
        if (__builtin_expect(new_size > cap_, 0)) {
            if (!reserve(new_size)) return false;
        }
        std::memcpy(ptr_ + size_, src, count * sizeof(T));
        size_ = new_size;
        return true;
    }

    T* alloc_uninit(size_t count) noexcept {
        const size_t new_size = size_ + count;
        if (__builtin_expect(new_size > cap_, 0)) {
            if (!reserve(new_size)) return nullptr;
        }
        T* out = ptr_ + size_;
        size_ = new_size;
        return out;
    }

    void shrink_to(size_t new_size) noexcept {
        if (new_size <= size_) size_ = new_size;
    }

private:
    T*     ptr_  = nullptr;
    size_t size_ = 0;
    size_t cap_  = 0;
};

// ============================================================================
// PS2 Graphics Synthesizer (GS): 4 MiB VRAM, Swizzle, CLUT, Registers, Draws
//   - Designed immune to COD3's in-place VQ codebook decompression hazard via
//     explicit TEXFLUSH epoch tracking + per-8 KiB page dirty generation table.
// ============================================================================

enum class GsPsm : uint8_t {
    PSMCT32  = 0x00,
    PSMCT24  = 0x01,
    PSMCT16  = 0x02,
    PSMCT16S = 0x0A,
    PSMT8    = 0x13,
    PSMT4    = 0x14,
    PSMT8H   = 0x1B,
    PSMT4HL  = 0x24,
    PSMT4HH  = 0x2C,
    PSMZ32   = 0x30,
    PSMZ24   = 0x31,
    PSMZ16   = 0x32,
    PSMZ16S  = 0x3A,
};

namespace GsReg {
    inline constexpr uint8_t PRIM       = 0x00;
    inline constexpr uint8_t RGBAQ      = 0x01;
    inline constexpr uint8_t ST         = 0x02;
    inline constexpr uint8_t UV         = 0x03;
    inline constexpr uint8_t XYZF2      = 0x04;
    inline constexpr uint8_t XYZ2       = 0x05;
    inline constexpr uint8_t TEX0_1     = 0x06;
    inline constexpr uint8_t TEX0_2     = 0x07;
    inline constexpr uint8_t CLAMP_1    = 0x08;
    inline constexpr uint8_t CLAMP_2    = 0x09;
    inline constexpr uint8_t FOG        = 0x0A;
    inline constexpr uint8_t XYZF3      = 0x0C;
    inline constexpr uint8_t XYZ3       = 0x0D;
    inline constexpr uint8_t TEX1_1     = 0x14;
    inline constexpr uint8_t TEX1_2     = 0x15;
    inline constexpr uint8_t TEX2_1     = 0x16;
    inline constexpr uint8_t TEX2_2     = 0x17;
    inline constexpr uint8_t XYOFFSET_1 = 0x18;
    inline constexpr uint8_t XYOFFSET_2 = 0x19;
    inline constexpr uint8_t PRMODECONT = 0x1A;
    inline constexpr uint8_t PRMODE     = 0x1B;
    inline constexpr uint8_t TEXCLUT    = 0x1C;
    inline constexpr uint8_t SCANMSK    = 0x22;
    inline constexpr uint8_t MIPTBP1_1  = 0x34;
    inline constexpr uint8_t MIPTBP1_2  = 0x35;
    inline constexpr uint8_t MIPTBP2_1  = 0x36;
    inline constexpr uint8_t MIPTBP2_2  = 0x37;
    inline constexpr uint8_t TEXA       = 0x3B;
    inline constexpr uint8_t FOGCOL     = 0x3D;
    inline constexpr uint8_t TEXFLUSH   = 0x3F;
    inline constexpr uint8_t SCISSOR_1  = 0x40;
    inline constexpr uint8_t SCISSOR_2  = 0x41;
    inline constexpr uint8_t ALPHA_1    = 0x42;
    inline constexpr uint8_t ALPHA_2    = 0x43;
    inline constexpr uint8_t DIMX       = 0x44;
    inline constexpr uint8_t DTHE       = 0x45;
    inline constexpr uint8_t COLCLAMP   = 0x46;
    inline constexpr uint8_t TEST_1     = 0x47;
    inline constexpr uint8_t TEST_2     = 0x48;
    inline constexpr uint8_t PABE       = 0x49;
    inline constexpr uint8_t FBA_1      = 0x4A;
    inline constexpr uint8_t FBA_2      = 0x4B;
    inline constexpr uint8_t FRAME_1    = 0x4C;
    inline constexpr uint8_t FRAME_2    = 0x4D;
    inline constexpr uint8_t ZBUF_1     = 0x4E;
    inline constexpr uint8_t ZBUF_2     = 0x4F;
    inline constexpr uint8_t BITBLTBUF  = 0x50;
    inline constexpr uint8_t TRXPOS     = 0x51;
    inline constexpr uint8_t TRXREG     = 0x52;
    inline constexpr uint8_t TRXDIR     = 0x53;
    inline constexpr uint8_t HWREG      = 0x54;
    inline constexpr uint8_t SIGNAL     = 0x60;
    inline constexpr uint8_t FINISH     = 0x61;
    inline constexpr uint8_t LABEL      = 0x62;
    inline constexpr uint8_t NOP        = 0x7F;
} // namespace GsReg

namespace GsPriv {
    inline constexpr uint32_t PMODE    = 0x0000;
    inline constexpr uint32_t SMODE1   = 0x0010;
    inline constexpr uint32_t SMODE2   = 0x0020;
    inline constexpr uint32_t SRFSH    = 0x0030;
    inline constexpr uint32_t SYNCH1   = 0x0040;
    inline constexpr uint32_t SYNCH2   = 0x0050;
    inline constexpr uint32_t SYNCV    = 0x0060;
    inline constexpr uint32_t DISPFB1  = 0x0070;
    inline constexpr uint32_t DISPLAY1 = 0x0080;
    inline constexpr uint32_t DISPFB2  = 0x0090;
    inline constexpr uint32_t DISPLAY2 = 0x00A0;
    inline constexpr uint32_t EXTBUF   = 0x00B0;
    inline constexpr uint32_t EXTDATA  = 0x00C0;
    inline constexpr uint32_t EXTWRITE = 0x00D0;
    inline constexpr uint32_t BGCOLOR  = 0x00E0;
    inline constexpr uint32_t CSR      = 0x1000;
    inline constexpr uint32_t IMR      = 0x1010;
    inline constexpr uint32_t BUSDIR   = 0x1040;
    inline constexpr uint32_t SIGLBLID = 0x1080;
} // namespace GsPriv

enum class GsPrimType : uint8_t {
    POINT          = 0,
    LINE           = 1,
    LINE_STRIP     = 2,
    TRIANGLE       = 3,
    TRIANGLE_STRIP = 4,
    TRIANGLE_FAN   = 5,
    SPRITE         = 6,
};

enum class GsIrqEvent : uint8_t {
    SIGNAL = 0,
    FINISH = 1,
    HSINT  = 2,
    VSINT  = 3,
    EDWINT = 4,
};

struct GsContext {
    uint64_t tex0     = 0;
    uint64_t tex1     = 0;
    uint64_t clamp    = 0;
    uint64_t xyoffset = 0;
    uint64_t miptbp1  = 0;
    uint64_t miptbp2  = 0;
    uint64_t scissor  = 0;
    uint64_t alpha    = 0;
    uint64_t test     = 0;
    uint64_t fba      = 0;
    uint64_t frame    = 0;
    uint64_t zbuf     = 0;
};

struct GsVertex {
    int32_t  ix   = 0;    // 1/16th pixel fixed point (after XYOFFSET subtraction)
    int32_t  iy   = 0;    // 1/16th pixel fixed point (after XYOFFSET subtraction)
    uint32_t z    = 0;    // 32-bit unsigned Z
    float    s    = 0.0f; // Perspective-correct S
    float    t    = 0.0f; // Perspective-correct T
    float    q    = 1.0f; // Perspective-correct Q
    uint16_t u    = 0;    // 1/16th texel fixed point (FST=1)
    uint16_t v    = 0;    // 1/16th texel fixed point (FST=1)
    uint8_t  r    = 0;
    uint8_t  g    = 0;
    uint8_t  b    = 0;
    uint8_t  a    = 0;
    uint8_t  fog  = 0;
    uint8_t  pad_[3] = {}; // pad_[0]: 1 if unwrapped 32-bit PACKED XYZ2/XYZF2 exceeded [0..0xFFFF]
};

struct GsDrawCall {
    uint64_t  prim           = 0;
    GsContext ctx            = {};
    uint64_t  texa           = 0;
    uint64_t  fogcol         = 0;
    uint64_t  texclut        = 0;
    uint64_t  scanmsk        = 0;
    uint64_t  dimx           = 0;
    uint64_t  texflush_epoch = 0; // Guarantees TEXFLUSH-delimited texture cache snapshots!
    uint32_t  first_vertex   = 0;
    uint32_t  vertex_count   = 0;
    uint8_t   ctx_idx        = 0; // 0 or 1
    uint8_t   dthe           = 0;
    uint8_t   colclamp       = 1;
    uint8_t   pabe           = 0;
    uint16_t  clut_snap_id   = 0xFFFFu; // 0..255 index into Gs 256-slot ClutSnap ring (0xFFFF = active clut_[])
};

struct GsDisplayInfo {
    uint64_t pmode       = 0;
    uint64_t smode2      = 0;
    uint64_t dispfb1     = 0;
    uint64_t display1    = 0;
    uint64_t dispfb2     = 0;
    uint64_t display2    = 0;
    uint64_t bgcolor     = 0;
    uint32_t fbp         = 0; // Active display buffer base (in 2048-word / 8 KiB units)
    uint32_t fbw         = 0; // Active display buffer width (in 64-pixel units)
    GsPsm    psm         = GsPsm::PSMCT32;
    uint32_t width       = 640;
    uint32_t height      = 448;
    bool     interlaced  = true;
    bool     odd_field   = false;
    uint64_t frame_index = 0;
};

// Lightweight sink interface so GIF / test_vu_bus can talk to GS or a mock without linking Metal
struct GsSink {
    virtual ~GsSink() = default;
    virtual void     write_reg(uint8_t reg, uint64_t val) = 0;
    virtual void     write_hwreg(uint64_t val) = 0;
    // words_64bit_count = number of 64-bit uint64_t HWREG elements (2 per 128-bit GIF IMAGE qword)
    virtual void     write_hwreg_bulk(const uint64_t* words_64bit, size_t words_64bit_count) = 0;
    virtual uint64_t read_hwreg() = 0;

    // Fast-path packed 3-reg (ST + RGBAQ + XYZF2/XYZ2) vertex burst from GIF PATH1/2/3.
    // Default implementation delegates to write_reg() so lightweight mocks need no override.
    virtual void     submit_packed_3reg_burst(const uint8_t* ptr, size_t vert_count, bool is_xyzf, uint32_t& stq_q) {
        for (size_t v = 0; v < vert_count; ++v, ptr += 48u) {
            uint64_t st_lo, c_lo, c_hi, p_lo, p_hi;
            uint32_t q_bits;
            std::memcpy(&st_lo,  ptr +  0u, 8);
            std::memcpy(&q_bits, ptr +  8u, 4);
            std::memcpy(&c_lo,   ptr + 16u, 8);
            std::memcpy(&c_hi,   ptr + 24u, 8);
            std::memcpy(&p_lo,   ptr + 32u, 8);
            std::memcpy(&p_hi,   ptr + 40u, 8);
            stq_q = q_bits;
            write_reg(GsReg::ST, st_lo);
            const uint64_t rgbaq =
                (c_lo & 0xFFULL) |
                ((c_lo >> 24) & 0xFF00ULL) |
                ((c_hi & 0xFFULL) << 16) |
                ((c_hi >> 8) & 0xFF000000ULL) |
                (static_cast<uint64_t>(q_bits) << 32);
            write_reg(GsReg::RGBAQ, rgbaq);
            if (is_xyzf) {
                const uint64_t xyzf =
                    (p_lo & 0xFFFFULL) |
                    ((p_lo >> 16) & 0xFFFF0000ULL) |
                    ((p_hi << 28) & 0x00FFFFFF00000000ULL) |
                    ((p_hi << 20) & 0xFF00000000000000ULL);
                const uint8_t reg = static_cast<uint8_t>(GsReg::XYZF2 | ((p_hi >> 44) & 8u));
                write_reg(reg, xyzf);
            } else {
                const uint64_t xyz =
                    (p_lo & 0xFFFFULL) |
                    ((p_lo >> 16) & 0xFFFF0000ULL) |
                    (p_hi << 32);
                const uint8_t reg = static_cast<uint8_t>(GsReg::XYZ2 | ((p_hi >> 44) & 8u));
                write_reg(reg, xyz);
            }
        }
    }

    // Fast-path packed 2-reg (UV + XYZ2/XYZF2) burst (COD3 VQ 8x8 sprites & 2D quads).
    virtual void     submit_packed_2reg_uv_xyz_burst(const uint8_t* ptr, size_t vert_count, bool is_xyzf) {
        for (size_t v = 0; v < vert_count; ++v, ptr += 32u) {
            uint64_t uv_lo, p_lo, p_hi;
            std::memcpy(&uv_lo, ptr +  0u, 8);
            std::memcpy(&p_lo,  ptr + 16u, 8);
            std::memcpy(&p_hi,  ptr + 24u, 8);
            write_reg(GsReg::UV, (uv_lo & 0x3FFFULL) | (((uv_lo >> 32) & 0x3FFFULL) << 16));
            if (is_xyzf) {
                const uint64_t xyzf =
                    (p_lo & 0xFFFFULL) |
                    ((p_lo >> 16) & 0xFFFF0000ULL) |
                    ((p_hi << 28) & 0x00FFFFFF00000000ULL) |
                    ((p_hi << 20) & 0xFF00000000000000ULL);
                const uint8_t reg = static_cast<uint8_t>(GsReg::XYZF2 | ((p_hi >> 44) & 8u));
                write_reg(reg, xyzf);
            } else {
                const uint64_t xyz =
                    (p_lo & 0xFFFFULL) |
                    ((p_lo >> 16) & 0xFFFF0000ULL) |
                    (p_hi << 32);
                const uint8_t reg = static_cast<uint8_t>(GsReg::XYZ2 | ((p_hi >> 44) & 8u));
                write_reg(reg, xyz);
            }
        }
    }

    // Unwrapped 32-bit PACKED XYZ2/XYZF2/XYZ3/XYZF3 vertex from GIF PATH1/2/3.
    // Preserves full signed 32-bit VU1 FTOI4 coordinates so wide-FOV near-camera geometry
    // never wraps modulo 4096 px back into the viewport.
    // Default implementation truncates to 16-bit write_reg() so lightweight mocks need no override.
    virtual void     submit_packed_xyz(bool kick, bool has_fog, int32_t raw_x, int32_t raw_y, uint32_t z, uint8_t fog) {
        if (has_fog) {
            const uint64_t val = static_cast<uint64_t>(static_cast<uint32_t>(raw_x) & 0xFFFFu) |
                                 (static_cast<uint64_t>(static_cast<uint32_t>(raw_y) & 0xFFFFu) << 16) |
                                 (static_cast<uint64_t>(z & 0xFFFFFFu) << 32) |
                                 (static_cast<uint64_t>(fog) << 56);
            write_reg(kick ? GsReg::XYZF2 : GsReg::XYZF3, val);
        } else {
            const uint64_t val = static_cast<uint64_t>(static_cast<uint32_t>(raw_x) & 0xFFFFu) |
                                 (static_cast<uint64_t>(static_cast<uint32_t>(raw_y) & 0xFFFFu) << 16) |
                                 (static_cast<uint64_t>(z) << 32);
            write_reg(kick ? GsReg::XYZ2 : GsReg::XYZ3, val);
        }
    }
};

class Gs : public GsSink {
public:
    explicit Gs(Machine* m = nullptr);
    ~Gs() override;

    Gs(const Gs&) = delete;
    Gs& operator=(const Gs&) = delete;

    void reset();
    void attach_renderer(MetalRenderer* renderer) noexcept { renderer_ = renderer; }

    // Callbacks (display flip on DISPFB/VBlank, CSR/IMR IRQ signaling)
    std::function<void(const GsDisplayInfo&)>     on_display_flip;
    std::function<void(GsIrqEvent, uint32_t)>     on_irq;

    // GIF internal register & HWREG entry points
    void     write_reg(uint8_t reg, uint64_t val) override;
    void     write_hwreg(uint64_t val) override;
    void     write_hwreg_bulk(const uint64_t* qwords, size_t qword_count) override;
    uint64_t read_hwreg() override;
    void     submit_packed_3reg_burst(const uint8_t* ptr, size_t vert_count, bool is_xyzf, uint32_t& stq_q) override;
    void     submit_packed_2reg_uv_xyz_burst(const uint8_t* ptr, size_t vert_count, bool is_xyzf) override;
    void     submit_packed_xyz(bool kick, bool has_fog, int32_t raw_x, int32_t raw_y, uint32_t z, uint8_t fog) override;

    // EE privileged GS register access (0x12000000 .. 0x12001FFF)
    virtual void     write_priv(uint32_t addr, uint64_t val);
    virtual uint64_t read_priv(uint32_t addr);

    // VBlank trigger (flushes queued draws, updates CSR.FIELD/VSINT, notifies display flip)
    virtual void vblank(bool odd_field);

    // Flush queued draws into attached MetalRenderer immediately
    virtual void flush_draws();

    // Direct accessors for MetalRenderer & verification tests
    uint8_t*        vram() noexcept { return vram_; }
    const uint8_t*  vram() const noexcept { return vram_; }
    const uint64_t* page_generations() const noexcept { return page_gen_; }
    uint64_t        vram_gen() const noexcept { return vram_gen_; }
    uint64_t        clut_gen() const noexcept { return clut_gen_; }
    uint64_t        texflush_epoch() const noexcept { return texflush_epoch_; }
    const uint32_t* clut_cache() const noexcept { return clut_; }
    const uint32_t* clut_snap_data(uint16_t snap_id) const noexcept;
    uint64_t        clut_snap_gen(uint16_t snap_id) const noexcept;
    const GsContext& context(int idx) const noexcept { return ctx_[idx & 1]; }

    // Exact PS2 VRAM block/column swizzle & unswizzle helpers
    static uint32_t swizzle_addr_ct32(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;
    static uint32_t swizzle_addr_ct16(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;
    static uint32_t swizzle_addr_ct16s(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;
    static uint32_t swizzle_addr_t8(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;
    static uint32_t swizzle_addr_t4(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y, uint32_t& nibble_shift) noexcept;
    static uint32_t swizzle_addr_z32(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;
    static uint32_t swizzle_addr_z16(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;
    static uint32_t swizzle_addr_z16s(uint32_t bp, uint32_t bw, uint32_t x, uint32_t y) noexcept;

    uint32_t read_pixel32(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y) const noexcept;
    void     write_pixel32(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y, uint32_t rgba) noexcept;
    uint8_t  read_texel8(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y) const noexcept;
    void     write_texel8(uint32_t bp, uint32_t bw, GsPsm psm, uint32_t x, uint32_t y, uint8_t idx) noexcept;

    // Decode texture (any PSM + CSM1/CSM2 CLUT) into linear RGBA8 (for Metal texture cache & tests)
    void decode_texture_rgba8(uint32_t tbp, uint32_t tbw, GsPsm psm,
                              uint32_t width, uint32_t height,
                              uint32_t cbp, GsPsm cpsm, uint32_t csm, uint32_t csa,
                              uint64_t texa, uint32_t* out_rgba) const;

    // Decode texture using an explicit 2 KiB CLUT snapshot (explicit_clut == nullptr uses active clut_[]/VRAM)
    void decode_texture_rgba8_clut(uint32_t tbp, uint32_t tbw, GsPsm psm,
                                   uint32_t width, uint32_t height,
                                   uint32_t cbp, GsPsm cpsm, uint32_t csm, uint32_t csa,
                                   uint64_t texa, uint32_t* out_rgba,
                                   const uint32_t* explicit_clut) const;

    // Decode framebuffer (PSMCT32/24/16/16S) into linear RGBA8
    void decode_framebuffer_rgba8(uint32_t fbp, uint32_t fbw, GsPsm psm,
                                  uint32_t width, uint32_t height,
                                  uint32_t* out_rgba) const;

    // Reload CLUT cache from VRAM according to TEX0 / TEXCLUT
    void load_clut(uint64_t tex0);

    GsDisplayInfo current_display_info() const noexcept;
    uint64_t      draw_count() const noexcept { return draw_count_; }
    uint64_t      transfer_count() const noexcept { return transfer_count_; }

    // Deterministic save-state serialization (VRAM, CLUT, contexts, regs, transfer & priv state)
    void save_state(StateWriter& w) const;
    bool load_state(StateReader& r);

private:
    void execute_local_to_local();
    void submit_vertex(bool kick, bool has_fog, uint64_t val);
    void submit_vertex_decoded(bool kick, const GsVertex& v);
    void flush_primitive();
    void mark_page_dirty(uint32_t byte_addr) noexcept;
    void signal_irq(GsIrqEvent ev, uint32_t csr_bit, uint32_t imr_bit);

    Machine*       machine_  = nullptr;
    MetalRenderer* renderer_ = nullptr;
    std::unique_ptr<GsExtras> extras_;
    uint32_t       state_dirty_gen_ = 1;
    uint32_t       last_call_gen_   = 0;
    uint8_t        last_norm_type_  = 0xFF;

    // 4 MiB GS VRAM & 2 KiB CLUT cache
    uint8_t*       vram_     = nullptr;
    alignas(64) uint32_t clut_[256] = {};
    alignas(64) uint64_t page_gen_[GS_NUM_PAGES] = {};
    uint64_t       vram_gen_       = 1;
    uint64_t       clut_gen_       = 1;
    uint64_t       texflush_epoch_ = 1;

    // Internal GS registers
    GsContext ctx_[2]     = {};
    uint64_t  prim_       = 0;
    uint64_t  prmode_     = 0;
    uint64_t  prmodecont_ = 1;
    uint64_t  eff_prim_   = 0;
    uint64_t  texclut_    = 0;
    uint64_t  scanmsk_    = 0;
    uint64_t  texa_       = 0;
    uint64_t  fogcol_     = 0;
    uint64_t  dimx_       = 0;
    uint64_t  dthe_       = 0;
    uint64_t  colclamp_   = 1;
    uint64_t  pabe_       = 0;

    // Current vertex attribute latches
    uint8_t   cur_r_ = 0, cur_g_ = 0, cur_b_ = 0, cur_a_ = 0x80, cur_fog_ = 0;
    float     cur_s_ = 0.0f, cur_t_ = 0.0f, cur_q_ = 1.0f;
    uint16_t  cur_u_ = 0, cur_v_ = 0;

    // Vertex queue for primitive assembly
    GsVertex  vqueue_[4] = {};
    uint32_t  vqueue_len_ = 0;

    // Batched draw list flushed to MetalRenderer
    std::vector<GsDrawCall> pending_calls_;
    GsPodBuffer<GsVertex>   pending_verts_;

    // Transfer state (BITBLTBUF / TRXPOS / TRXREG / TRXDIR / HWREG)
    uint64_t  bitbltbuf_ = 0;
    uint64_t  trxpos_    = 0;
    uint64_t  trxreg_    = 0;
    uint32_t  trxdir_    = 3; // 0=H->L, 1=L->H, 2=L->L, 3=disabled
    uint32_t  trx_x_     = 0;
    uint32_t  trx_y_     = 0;
    uint32_t  trx_w_     = 0;
    uint32_t  trx_h_     = 0;
    uint32_t  trx_dbp_   = 0, trx_dbw_ = 0, trx_dsax_ = 0, trx_dsay_ = 0;
    uint32_t  trx_sbp_   = 0, trx_sbw_ = 0, trx_ssax_ = 0, trx_ssay_ = 0;
    GsPsm     trx_dpsm_  = GsPsm::PSMCT32;
    GsPsm     trx_spsm_  = GsPsm::PSMCT32;

    // Privileged registers (0x12000000..0x12001080)
    uint64_t  pmode_    = 0;
    uint64_t  smode1_   = 0;
    uint64_t  smode2_   = 0;
    uint64_t  srfsh_    = 0;
    uint64_t  synch1_   = 0;
    uint64_t  synch2_   = 0;
    uint64_t  syncv_    = 0;
    uint64_t  dispfb1_  = 0;
    uint64_t  display1_ = 0;
    uint64_t  dispfb2_  = 0;
    uint64_t  display2_ = 0;
    uint64_t  extbuf_   = 0;
    uint64_t  extdata_  = 0;
    uint64_t  extwrite_ = 0;
    uint64_t  bgcolor_  = 0;
    uint64_t  csr_      = 0;
    uint64_t  imr_      = 0xFF00u; // All IRQs masked at reset
    uint64_t  busdir_   = 0;
    uint64_t  siglblid_ = 0;

    bool      odd_field_      = false;
    uint64_t  frame_index_    = 0;
    uint64_t  draw_count_     = 0;
    uint64_t  transfer_count_ = 0;
};

} // namespace cod3
